import AppKit
import PluginModel
import PluginProtocol
import PluginSupervisor

/// One popup window plus ALL the per-window state that drives it: the captured
/// selection text and the streaming/cancellation generations for the action
/// running inside THIS window. (Issue #13.) The window's on-screen placement is
/// owned by its `PopBarPanel` (the single source of truth for position).
///
/// Before #13 this state lived on `PopBarController` as controller-global fields,
/// so there could only ever be one popup and a new selection cancelled whatever
/// was streaming. By moving it onto a per-window session, multiple windows each
/// own their own panel + in-flight stream: pinning a window "graduates" its
/// session into the pinned set, and a new selection recycles a *fresh* transient
/// session without touching any pinned session's stream.
///
/// Main-thread only by convention (NSEvent monitor callbacks, SwiftUI callbacks,
/// and `activate()` all arrive on main; the resolver `Task` hops back to main
/// before touching a session). The only off-main work is the action `Task`, which
/// hops to `MainActor` before mutating the panel.
final class PopBarSession {

    private static let log = FileLog("PopBar.Session")

    let panel = PopBarPanel()

    private let llm: LLMService

    /// The text the visible capsule is acting on (this window's selection).
    private(set) var text = ""
    /// The link associated with this window's selection, resolved at trigger time by
    /// `LinkResolver` (nil if none / no web-preview action on the wheel). Consumed by
    /// the web-preview action when tapped.
    private(set) var url: URL?
    /// The selection with the links it had on the page, when it was copied out
    /// of a browser. An AI action whose result shows in the panel is sent this
    /// instead of `text`, so the result can keep the links.
    private(set) var linked: LinkedText?
    /// Where this window's selection came from — what a result is put back into
    /// by Replace. nil for the settings preview's sample text.
    private(set) var source: SelectionSource?
    /// The focused element when the selection was made, for the Inspect action.
    /// Unlike `source.element`, captured whatever strategy read the text.
    private(set) var element: AXUIElement?
    private var elementPID: pid_t?

    /// Bumped on every show/recycle of THIS window so a slow AI action can't apply
    /// its result onto a capsule that has since been replaced or dismissed.
    private var panelGeneration = 0
    /// Bumped on every action run within THIS window. A second action tapped on the
    /// SAME visible capsule (so `panelGeneration` is unchanged) must not have the
    /// prior stream's already-enqueued MainActor delta tasks overwrite the new
    /// result — they check this token too and bail.
    private var actionGeneration = 0
    /// The in-flight AI action (streaming) for THIS window. Cancelled when a new
    /// action is tapped in this window or this window is dismissed — never by a new
    /// selection elsewhere, so a pinned window keeps streaming undisturbed.
    private var actionTask: Task<Void, Never>?

    /// How this popup was opened and over which app, for the history. Nil for
    /// the onboarding sample and the preview, which are not recorded.
    private var origin: HistoryOrigin?
    /// The history record of the action whose result is showing, so what
    /// becomes of that result (replaced, copied) can be added to it.
    private var historyTicket: HistoryTicket?

    /// The plugin call running in this window (docs/plugin-system.html, section 9).
    /// When the window goes, a long-running one keeps going in the background;
    /// any other is cancelled.
    private var pluginCall: PluginRuntime.Call?
    private var pluginCallIsLong = false

    init(llm: LLMService) {
        self.llm = llm
        let model = panel.model
        model.onNext = { [weak self] action in self?.goOn(with: action) }
        model.onNextChoice = { [weak self] choice in self?.offer(choice) }
        model.onNextEngage = { [weak self] in self?.askJevAboutResult() }
        model.onBack = { [weak self] in self?.goBack() }
    }

    var isVisible: Bool { panel.isVisible }
    var isPinned: Bool { panel.isPinned }
    var isShowingActions: Bool { panel.isShowingActions }
    /// The window's actual current on-screen bottom-center (tracks user drags),
    /// used for stacking/overlap decisions.
    var currentBottomCenter: CGPoint { panel.frameBottomCenter }

    // MARK: - Show / recycle (transient window)

    /// Update the captured selection text in place WITHOUT a hide/reposition —
    /// used for an in-place refresh (double→triple-click growing the same
    /// selection). The window doesn't move, so its placement is untouched.
    func refreshSelection(text: String, url: URL?, source: SelectionSource?, element: AXUIElement? = nil,
                          origin: HistoryOrigin? = nil, linked: LinkedText? = nil, all: [PopBarActionConfig] = []) {
        self.text = text
        allActions = all
        self.linked = linked
        self.origin = origin
        self.url = url
        self.source = source
        self.element = element
        self.elementPID = element.flatMap { var pid: pid_t = 0; return AXUIElementGetPid($0, &pid) == .success ? pid : nil }
        panel.model.canReplace = source?.canReplace ?? false
        panel.model.readVia = source?.via
    }

    /// The actions for a selection that grew under an open popup. The same ones
    /// most of the time, and then nothing is redrawn.
    func refreshActions(_ actions: [PopBarActionConfig], worked: SuggestWorked?) {
        setWorked(worked)
        guard panel.model.actions != actions else { return }
        panel.refreshActions(actions)
    }

    // MARK: - Recommendations

    /// What this popup's recommendations came from.
    private var worked: SuggestWorked?
    private var jevTask: Task<Void, Never>?
    /// When Jev was asked for this popup: how long before the click tells
    /// whether that is early enough.
    private var askedAt: TimeInterval?

    private func setWorked(_ new: SuggestWorked?) {
        worked = new
        jevTask?.cancel()
        jevTask = nil
        panel.model.isPointingAtSuggestions = false
        panel.model.opensSuggestions = new?.suggestion.isClear ?? false
        askedAt = nil
        if let new, SuggestEngine.shared.canAskJev, !new.questions.isEmpty { askJev(about: new) }
    }

    /// Once per popup, as it opens. Waiting for the pointer saved money that is
    /// not worth saving: 50,000 questions cost a dollar.
    private func askJev(about asked: SuggestWorked) {
        let text = self.text
        let generation = panelGeneration
        let started = ProcessInfo.processInfo.systemUptime
        askedAt = started
        jevTask = Task { @MainActor [weak self] in
            guard let answers = await SuggestEngine.shared.askJev(about: text, for: asked), !Task.isCancelled, let self,
                  generation == self.panelGeneration, self.isShowingActions, self.text == text,
                  ProcessInfo.processInfo.systemUptime - started <= SuggestEngine.patience else { return }
            self.add(answers, to: asked)
        }
    }

    /// Puts what Jev found into the open popup.
    ///
    ///     it found nothing new                    → nothing changes
    ///     the pointer is on the recommendations   → nothing changes: one of them
    ///                                               is about to be clicked
    ///     nothing was recommended yet             → the button lights up, and opens
    ///                                               as it would have for a rule
    ///     something was                           → it stays in place, the new one
    ///                                               comes behind it
    func add(_ answers: [String: Double], to asked: SuggestWorked) {
        let answered = asked.answered(answers), model = panel.model
        guard answered.suggestion != asked.suggestion, !model.isPointingAtSuggestions, !panel.isSuggestionListOpen else { return }
        PopupCounter.add(recommended: answered.fittingIDs.filter { !asked.fittingIDs.contains($0) }, origin: origin)
        worked = answered
        model.opensSuggestions = answered.suggestion.isClear
        panel.replaceSuggestions(SuggestRing.button(answered.suggestion))
    }

    /// Show (or recycle) this window's capsule in its `.actions` phase, anchored at
    /// `anchor`, acting on `text`. Bumps the panel generation and cancels any prior
    /// in-flight action in THIS window so its stale tokens can't bleed into the new
    /// popup.
    func show(text: String, url: URL?, source: SelectionSource?, element: AXUIElement? = nil, anchor: CGPoint,
              actions: [PopBarActionConfig], origin: HistoryOrigin? = nil, linked: LinkedText? = nil,
              worked: SuggestWorked? = nil, all: [PopBarActionConfig] = []) {
        self.text = text
        allActions = all
        forgetSteps()
        self.linked = linked
        self.origin = origin
        historyTicket = nil
        self.url = url
        self.source = source
        self.element = element
        self.elementPID = element.flatMap { var pid: pid_t = 0; return AXUIElementGetPid($0, &pid) == .success ? pid : nil }
        panel.model.canReplace = source?.canReplace ?? false
        panel.model.readVia = source?.via
        stopReading()
        stopPluginCall()
        panelGeneration &+= 1
        actionTask?.cancel()
        actionTask = nil
        panel.model.actions = actions
        setWorked(worked)
        panel.model.comparison = nil
        panel.model.compareView = PopBarPreferences.compareView
        panel.show(at: anchor)
    }

    // MARK: - Going on from a result (issue #42)

    /// A result another action was run on, as it was showing, for Back.
    private struct Step {
        let input: String?
        let action: PopBarActionConfig?
        let text: String
        let form: ResultForm
        let isFinal: Bool
        let comparison: TextDiff.Comparison?
        let image: NSImage?
        let buttons: [PluginPanelButton]
        let ticket: HistoryTicket?
        let offer: NextOffer?
        let worked: SuggestWorked?
        let given: Given
    }
    private var steps: [Step] = []

    /// What the action of the showing result was given (`PartFinder`).
    private struct Given {
        var text = ""
        /// The selection around it, when it is a part of one. Replace puts the
        /// result between them, so that it never takes what the action did not see.
        var before = "", after = ""
        var isPart = false

        init() {}
        /// `part` of `whole`, or all of it; `outer`: what is around `whole`.
        init(_ part: SelectionPart?, of whole: String, in outer: Given) {
            text = part?.text ?? whole
            before = outer.before + (part?.before ?? "")
            after = (part?.after ?? "") + outer.after
            isPart = part != nil
        }

        func replaced(by output: String) -> String { before + output + after }
    }
    private var given = Given()
    #if DEBUG
    func writtenForSelfTest(_ output: String) -> String { given.replaced(by: output) }
    #endif
    /// The text the showing result was made from, when that was a result itself.
    /// Nil: the selection. Replace always writes to the selection.
    private var stepInput: String?
    /// The action the showing result came from.
    private var stepAction: PopBarActionConfig?
    /// Every action, also the ones not shown for the selection.
    private var allActions: [PopBarActionConfig] = []
    private let nextGate = WhenGate()
    private var nextWorked: SuggestWorked?

    private func forgetSteps() {
        steps = []
        stepInput = nil
        stepAction = nil
        clearOffer()
        panel.model.canGoBack = false
    }

    private func clearOffer() {
        nextGate.invalidate()
        nextWorked = nil
        panel.model.next = nil
    }

    /// `output` is showing, and is somebody's input from here on.
    private func offerNext(_ output: String) {
        guard SuggestPreferences.offersNext, !allActions.isEmpty, case .result = panel.model.phase else { return }
        // As Copy and Replace take it: without the marks the panel does not show.
        let isMarkdown = panel.model.resultForm == .markdown && panel.model.comparison == nil && stepAction?.outputMode != .compare
        let text = (isMarkdown ? ResultExport(markdown: output).plain : output).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let choices = NextSteps.choices(in: text)
        offer(choices.first ?? text, choices: choices)
    }

    /// Work out what suits `input`, and show it under the result.
    private func offer(_ input: String, choices: [String]? = nil) {
        let generation = panelGeneration, current = actionGeneration
        let shownBefore = panel.model.next
        let request = SuggestEngine.shared.requestForResult(madeBy: stepAction?.id ?? "", actions: allActions)
        // The tools one does not have, as a group of their own.
        var more = PopBarActionConfig(id: ActionCatalog.moreID, title: L("next.more"), iconSymbol: "ellipsis.circle", kind: .group)
        more.children = ActionCatalog.tools(SuggestEngine.shared.missing(besides: allActions))
        nextGate.resolve(allActions, text: input, appBundleID: origin?.appBundleID, linkHint: false, isEditable: nil,
                         request: request) { [weak self] shown, worked in
            guard let self, generation == self.panelGeneration, current == self.actionGeneration,
                  case .result = self.panel.model.phase else { return }
            self.nextWorked = worked
            self.hasAskedAboutResult = false
            self.panel.model.next = NextOffer(input: input, choices: choices ?? shownBefore?.choices ?? [],
                                              suggested: worked?.suggestion.actions ?? [], all: NextSteps.usable(shown + [more]),
                                              showsAll: shownBefore?.showsAll ?? false, openGroupID: shownBefore?.openGroupID)
            self.panel.model.onRefit?()
        }
    }

    private var hasAskedAboutResult = false

    /// The pointer came to the row: what a rule cannot tell about this result is
    /// asked once, under the same rules as for a selection. What comes of it
    /// goes behind what is there.
    private func askJevAboutResult() {
        guard !hasAskedAboutResult, let asked = nextWorked, let input = panel.model.next?.input,
              (panel.model.next?.suggested.count ?? 0) < SuggestRanker.limit else { return }
        hasAskedAboutResult = true
        let generation = panelGeneration, current = actionGeneration
        Task { @MainActor [weak self] in
            guard let answers = await SuggestEngine.shared.askJev(about: input, for: asked), let self,
                  generation == self.panelGeneration, current == self.actionGeneration, var next = self.panel.model.next,
                  next.input == input else { return }
            next.suggested = NextSteps.adding(asked.answered(answers).suggestion.actions, to: next.suggested)
            self.panel.model.next = next
        }
    }

    /// Run `action` on the showing result.
    func goOn(with action: PopBarActionConfig) {
        guard let offer = panel.model.next else { return }
        let model = panel.model
        steps.append(Step(input: stepInput, action: stepAction, text: model.streamingText, form: model.resultForm,
                          isFinal: model.resultIsFinalOutput, comparison: model.comparison, image: model.pluginImage,
                          buttons: model.pluginButtons, ticket: historyTicket, offer: offer, worked: nextWorked, given: given))
        runAction(action, on: offer.input)
    }

    /// The result before this one, with everything that was under it.
    func goBack() {
        guard let step = steps.popLast() else { return }
        actionTask?.cancel()
        actionGeneration &+= 1
        stopReading()
        stopPluginCall()
        clearOffer()
        let model = panel.model
        model.notice = nil
        model.userScrolledResult = true   // read from where it was left, not followed to its end
        model.resultForm = step.form
        model.comparison = step.comparison
        model.resultIsFinalOutput = step.isFinal
        model.pluginImage = step.image
        model.pluginButtons = step.buttons
        historyTicket = step.ticket
        stepInput = step.input
        stepAction = step.action
        nextWorked = step.worked
        given = step.given
        model.next = step.offer
        model.canGoBack = !steps.isEmpty
        panel.applyPhase(.result(step.text))
    }

    /// The step went somewhere else (a browser, Finder, the clipboard). A pinned
    /// window stays, and shows the result it went from.
    private func stayOnResult() -> Bool {
        guard isPinned, !steps.isEmpty else { return false }
        goBack()
        return true
    }

    /// Hide & tear down this window's content. Bumps the panel generation so any
    /// in-flight action result is discarded rather than re-showing a dismissed
    /// popup, and cancels this window's stream.
    func hide() {
        stopReading()
        stopPluginCall()
        panelGeneration &+= 1
        actionTask?.cancel()
        actionTask = nil
        panel.hide()
    }

    /// Cancel any in-flight stream and bump generations so nothing can apply onto
    /// this window after it's released. Used when a pinned window closes.
    func teardown() {
        stopReading()
        stopPluginCall()
        panelGeneration &+= 1
        actionGeneration &+= 1
        actionTask?.cancel()
        actionTask = nil
    }

    /// Stop this window's read-aloud, if it has one, and drop it from the panel.
    private func stopReading() {
        guard let reading = panel.model.reading else { return }
        SpeechCenter.shared.stop(reading)
        panel.model.reading = nil
    }

    func setAutoExpandHeight(_ on: Bool) {
        panel.setAutoExpandHeight(on)
    }

    func setResultFontSize(_ size: Double) {
        panel.setResultFontSize(size)
    }

    func setWheelLayout(_ layout: WheelLayout) {
        panel.setWheelLayout(layout)
    }

    func setCapsuleSizes(icon: Double, label: Double) {
        panel.setCapsuleSizes(icon: icon, label: label)
    }

    // MARK: - Actions (self-contained per window)

    /// Run a tapped action inside THIS window, streaming into THIS window's panel.
    /// All generation/cancellation is local to the session, so a stream here is
    /// never cancelled by a selection or action in another window.
    ///
    /// `result`: run on this, a result, instead of the selection.
    /// `again`: on the very text the showing result was made from.
    func runAction(_ picked: PopBarActionConfig, on result: String? = nil, again: Bool = false, pluginData: PluginModel.JSONValue? = nil,
                   pluginTrigger: PluginContext.Trigger? = nil) {
        let action = picked.toRun
        if let worked {
            let place = worked.suggestion.actions.firstIndex { $0.id == action.id }.map { "\($0 + 1)" } ?? "none"
            Self.log.info("picked from \(action.isSuggested ? "recommended" : "the list"); recommended \(worked.suggestion.actions.count), this one: \(place), opened by itself: \(worked.suggestion.isClear), text \(worked.context.textClass)"
                + (self.askedAt.map { ", jev asked \(Int((ProcessInfo.processInfo.systemUptime - $0) * 1000)) ms before" } ?? ""))
        }
        if result == nil { steps = [] }
        if again { return run(action, on: given, result: result, pluginData: pluginData, pluginTrigger: pluginTrigger) }
        // A result stands for what it was made from: around it is what was around that.
        let whole = result ?? text, outer = result == nil ? Given() : given
        let taken = BuiltinSuggest.takes(action, manifests: PluginRuntime.shared.model.manifestsByID)
        guard let taken, PartFinder.asksDisk(taken) else {
            let given = Given(taken.flatMap { PartFinder.part($0, in: whole) }, of: whole, in: outer)
            return run(action, on: given, result: result, pluginData: pluginData, pluginTrigger: pluginTrigger)
        }
        // The main thread does not wait for the disk.
        actionTask?.cancel()
        actionGeneration &+= 1
        let popup = panelGeneration, current = actionGeneration
        actionTask = Task { [weak self] in
            let part = await Task.detached { PartFinder.part(taken, in: whole) }.value
            await MainActor.run {
                guard let self, popup == self.panelGeneration, current == self.actionGeneration else { return }
                self.run(action, on: Given(part, of: whole, in: outer), result: result, pluginData: pluginData, pluginTrigger: pluginTrigger)
            }
        }
    }

    /// `given`: the text the action gets, which is the selection (or `result`) or
    /// the one part of it that the action takes.
    private func run(_ action: PopBarActionConfig, on given: Given, result: String?, pluginData: PluginModel.JSONValue?,
                     pluginTrigger: PluginContext.Trigger?) {
        self.given = given
        if given.isPart { Self.log.info("\(action.kind.rawValue) action gets a part: \(given.text.count) chars") }
        let text = given.text
        // What was found out about the selection is about all of it.
        let isSelection = result == nil && !given.isPart
        let url = isSelection ? self.url : URLTemplate.webAddress(in: text)
        let after = steps.last.map { HistoryStep(ticket: $0.ticket, title: $0.action?.title ?? "") }
        stepInput = result
        stepAction = action
        clearOffer()
        panel.model.canGoBack = !steps.isEmpty
        // The app the text was selected in. Nil for OCR, a URL run, a sample
        // and the preview — a keystroke action refuses those rather than guessing.
        let sourcePID = self.source?.pid
        let generation = panelGeneration
        actionTask?.cancel()   // a tap replaces any prior in-flight action in THIS window
        actionGeneration &+= 1
        let action0 = actionGeneration
        // A run is current only if BOTH the panel hasn't been replaced/dismissed
        // AND no newer action was tapped on this same capsule.
        func isCurrent(_ session: PopBarSession) -> Bool {
            generation == session.panelGeneration && action0 == session.actionGeneration
        }
        panel.model.resultIsFinalOutput = false
        panel.model.resultForm = .markdown
        panel.model.notice = nil
        panel.model.comparison = nil
        panel.model.userScrolledResult = false   // a new result is followed again
        stopReading()
        stopPluginCall()
        historyTicket = nil
        let origin = self.origin
        let startedAt = Date()

        if action.kind == .plugin {
            runPlugin(action, text: text, url: url, linked: isSelection ? self.linked : nil, data: pluginData, trigger: pluginTrigger,
                      isCurrent: isCurrent, startedAt: startedAt, origin: origin, after: after)
            return
        }

        guard action.isAI else {
            // Local actions (copy / web preview) have no loading/result chrome — run
            // and present. Web preview opens the mini-browser window (via `present`).
            // One that produces text for the panel and may take a moment (a
            // Shortcut, a script) shows the panel straight away, with its spinner.
            if action.hasOutput, [.panel, .compare].contains(action.outputMode), action.kind != .transform {
                panel.applyPhase(.result(""))
            }
            actionTask = Task { [weak self] in
                let outcome = await ActionRegistry.run(action, on: text, url: url, service: nil, config: nil,
                                                        sourcePID: sourcePID)
                let cancelled = Task.isCancelled
                await MainActor.run {
                    // Recorded before the staleness check: a run that finished
                    // after its popup closed still happened.
                    let ticket = HistoryRecorder.record(action, input: text, origin: origin, presentation: outcome,
                                                        partial: nil, cancelled: cancelled, startedAt: startedAt, config: nil,
                                                        after: after)
                    guard let self, isCurrent(self) else { return }
                    self.historyTicket = ticket
                    self.present(outcome, for: action, input: text)
                }
            }
            return
        }

        // AI: show the result chrome IMMEDIATELY (empty → placeholder), then stream
        // tokens into it. No `.loading` blocking state; the window is up at once.
        // Resolve the config (default or per-action override) from the shared service.
        let config = resolveConfig(for: action.modelOverride)
        let service = self.llm
        panel.applyPhase(.result(""))
        let streamed = StreamedText()
        // Only a result read in the panel keeps the selection's links: one that is
        // written into a document, copied or compared gets the plain text, as before.
        let linked = action.outputMode == .panel && isSelection ? self.linked : nil
        var sent = action
        if let linked, !linked.urls.isEmpty { sent.prompt += LinkedText.promptNote }
        let sentText = linked?.markdown ?? text
        actionTask = Task { [weak self] in
            let raw = await ActionRegistry.runStreaming(sent, on: sentText, url: url, service: service, config: config,
                                                        sourcePID: sourcePID) { reply in
                let displayed = linked?.resolve(reply) ?? reply
                streamed.text = displayed
                // Every delta hops to main and bails if a newer popup OR a newer
                // action on this same capsule took over, so stale tokens never leak.
                Task { @MainActor [weak self] in
                    guard let self, isCurrent(self) else { return }
                    self.panel.updateResultText(displayed)
                }
            }
            var outcome = raw
            if let linked, case .output(let reply) = raw { outcome = .output(linked.resolve(reply)) }
            let cancelled = Task.isCancelled
            await MainActor.run {
                // Recorded before the staleness check: a stopped stream keeps
                // what had arrived, and a finished one whose popup closed is kept.
                let ticket = HistoryRecorder.record(action, input: text, origin: origin, presentation: outcome,
                                                    partial: streamed.text, cancelled: cancelled,
                                                    startedAt: startedAt, config: config, after: after)
                guard let self, isCurrent(self) else { return }
                self.historyTicket = ticket
                // The per-delta `Task { @MainActor }` updates above aren't ordered
                // relative to this final apply, so a straggler could otherwise land
                // AFTER it and revert the text to an earlier partial. Bump the token
                // FIRST: any delta still queued now fails `isCurrent` and is dropped,
                // then apply the canonical final outcome.
                self.actionGeneration &+= 1
                self.present(outcome, for: action, input: text)
            }
        }
    }

    // MARK: - Plugin actions

    /// A plugin asks for text in this window.
    var asksForText: Bool { panel.model.pluginPrompt?.asksForText ?? false }
    /// The user has typed an answer that is not sent yet.
    var holdsTypedText: Bool { panel.model.pluginPrompt?.holdsTypedText ?? false }

    /// Ends what a plugin call put in this window: a question still open is
    /// answered as cancelled, and the call is cancelled unless it is a long task.
    private func stopPluginCall() {
        panel.model.pluginPrompt?.dismiss()
        panel.model.pluginPrompt = nil
        panel.model.pluginButtons = []
        panel.model.pluginImage = nil
        if let call = pluginCall, !pluginCallIsLong {
            PluginRuntime.shared.cancel(call)
            PluginRuntime.shared.detach(call)
        }
        // A long task keeps its handlers: its questions and its end still
        // arrive, and go to `PluginLongTasks` and a notification.
        pluginCall = nil
    }

    /// Runs a plugin's action in this window. The context is gathered off the
    /// main thread (resolving a path asks the file system); the call itself
    /// runs on the plugin runtime's queue, and its panel updates come back here.
    private func runPlugin(_ action: PopBarActionConfig, text: String, url: URL?, linked: LinkedText?, data: PluginModel.JSONValue?, trigger: PluginContext.Trigger?,
                           isCurrent: @escaping (PopBarSession) -> Bool, startedAt: Date, origin: HistoryOrigin?, after: HistoryStep?) {
        guard let pluginID = action.plugin.flatMap({ try? PluginID.parse($0).get() }), let pluginAction = action.pluginAction else {
            present(.error(L("plugins.run.misconfigured")), for: action, input: text)
            return
        }
        let runtime = PluginRuntime.shared
        let declared = runtime.model.plugins.first { $0.id == pluginID }?.manifest?.actions.first { $0.id == pluginAction }
        pluginCallIsLong = declared?.longRunning ?? false
        if [.panel, .compare].contains(action.outputMode) { panel.applyPhase(.result("")) }
        let element = self.element
        let locale = PluginLanguage.code
        let triggerValue = trigger ?? origin.flatMap { PluginContext.Trigger(rawValue: $0.trigger.rawValue) } ?? .selection
        let bridge = PluginPanelBridge(session: self, action: action, isCurrent: isCurrent)
        Task.detached { [weak self] in
            var context = PluginContext(text: text, trigger: triggerValue, locale: locale)
            if let bundleID = origin?.appBundleID {
                context.app = .init(bundleID: bundleID, name: origin?.appName ?? bundleID, windowTitle: nil)
            }
            // Complete addresses, so a plugin never has to recognise
            // "example.com" itself; and, in a browser, the page shown.
            let links = PluginContextFacts.webAddresses(in: text, linked: linked?.urls ?? [])
            if !links.isEmpty || url != nil { context.links = .init(inText: links, associated: url?.absoluteString) }
            if let element, let page = BrowserPageReader.page(around: element) {
                context.browser = .init(url: page.url, title: page.title)
            }
            // The selection itself when it is a path, else those inside it.
            let paths = PathResolver.resolve(text).map { [$0.url.path] } ?? PathFinder.paths(in: text)
            if !paths.isEmpty { context.paths = paths }
            await MainActor.run { [weak self] in
                guard let self, isCurrent(self) else { return }
                let isLong = self.pluginCallIsLong
                let call = runtime.runAction(pluginID, action: pluginAction, context: context, data: data, ui: bridge) { [weak self, weak bridge] outcome in
                    guard let call = bridge?.call else { return }
                    PluginRuntime.shared.detach(call)
                    PluginLongTasks.shared.remove(call)
                    if let self {
                        self.finishPlugin(outcome, call: call, isLong: isLong, action: action, input: text, isCurrent: isCurrent,
                                          startedAt: startedAt, origin: origin, after: after)
                    } else {
                        PopBarSession.recordDetached(outcome, isLong: isLong, action: action, input: text, startedAt: startedAt, origin: origin, after: after)
                    }
                }
                bridge.call = call
                if isLong { PluginLongTasks.shared.add(call, title: action.title) }
                self.pluginCall = call
            }
        }
    }

    /// A plugin call that ended after its window itself was released (a pinned
    /// window closed): still recorded, a long task still announced.
    static func recordDetached(_ outcome: CallOutcome, isLong: Bool, action: PopBarActionConfig, input: String,
                               startedAt: Date, origin: HistoryOrigin?, after: HistoryStep?) {
        let presentation = Self.presentation(of: outcome, shownMarkdown: nil)
        let cancelled: Bool
        if case .failed(.cancelled) = outcome { cancelled = true } else { cancelled = false }
        _ = HistoryRecorder.record(action, input: input, origin: origin, presentation: presentation,
                                   partial: nil, cancelled: cancelled, startedAt: startedAt, config: nil, after: after)
        if isLong, !cancelled {
            PluginNotifications.post(title: action.title, body: PluginText.summary(presentation),
                                     userInfo: [PluginNotifications.historyKey: "1"])
        }
    }

    /// What a finished call shows (without the image, decoded separately).
    static func presentation(of outcome: CallOutcome, shownMarkdown: String?) -> PopBarPresentation {
        switch outcome {
        case .finished(.text(let t), _): return .output(t)
        case .finished(.markdown(let t), _): return .result(t)
        case .finished(.keep, let shown): return .result(shown?.markdown ?? shownMarkdown ?? "")
        case .finished(.nothing, let shown): return shown.map { .result($0.markdown) } ?? .none
        case .finished(.image(_, _, let alt), _): return .result(alt ?? "")
        case .failed(.cancelled): return .none
        case .failed(let failure): return .error(PluginText.failure(failure))
        }
    }

    private func finishPlugin(_ outcome: CallOutcome, call: PluginRuntime.Call, isLong: Bool, action: PopBarActionConfig,
                              input: String, isCurrent: @escaping (PopBarSession) -> Bool, startedAt: Date,
                              origin: HistoryOrigin?, after: HistoryStep?) {
        let stillHere = isCurrent(self) && pluginCall === call
        var image: (data: String, alt: String?)?
        if case .finished(.image(let data, _, let alt), _) = outcome { image = (data, alt) }
        var presentation = Self.presentation(of: outcome, shownMarkdown: stillHere ? panel.model.streamingText : nil)
        if case .failed(.tooManyLongTasks) = outcome {
            let running = PluginLongTasks.shared.tasks.map { "• " + $0.title }.joined(separator: "\n")
            presentation = .error(PluginText.failure(.tooManyLongTasks) + (running.isEmpty ? "" : "\n\n" + running))
        }
        let cancelled: Bool
        if case .failed(.cancelled) = outcome { cancelled = true } else { cancelled = false }
        let ticket = HistoryRecorder.record(action, input: input, origin: origin, presentation: presentation,
                                            partial: nil, cancelled: cancelled, startedAt: startedAt, config: nil, after: after)
        guard stillHere else {
            // The window moved on; a long task that finished still says so.
            if isLong, !cancelled {
                PluginNotifications.post(title: action.title, body: PluginText.summary(presentation),
                                         userInfo: [PluginNotifications.historyKey: "1"])
            }
            return
        }
        pluginCall = nil
        historyTicket = ticket
        if case .failed(.cancelled) = outcome { return }
        if let image {
            let generation = panelGeneration, current = actionGeneration
            Task.detached { [weak self] in
                let picture = PluginImages.decode(base64: image.data)
                await MainActor.run { [weak self] in
                    guard let self, generation == self.panelGeneration, current == self.actionGeneration else { return }
                    self.panel.model.pluginImage = picture
                    self.panel.applyPhase(.result(image.alt ?? ""))
                }
            }
        }
        present(presentation, for: action, input: input)
        // A page of Markdown is no input for Replace, but it is for the next action.
        if case .finished(.markdown(let page), _) = outcome { offerNext(page) }
    }

    /// A plugin button: a new call of the plugin's action with the button's data.
    func runPluginButton(_ base: PopBarActionConfig, action: String, data: PluginModel.JSONValue?) {
        var next = base
        next.pluginAction = action
        runAction(next, on: stepInput, again: true, pluginData: data, pluginTrigger: .button)
    }

    /// For a plugin effect that needs this window (preview, Quick Look, Finder).
    func performPluginEffect(_ effect: Effect) {
        switch effect {
        case .openURL(let url, _): onWebPreview?(url)
        case .quickLook(let path): onQuickLook?(URL(fileURLWithPath: path))
        case .revealInFinder(let path):
            var isDirectory: ObjCBool = false
            let url = URL(fileURLWithPath: path)
            _ = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            revealInFinder(url, isDirectory: isDirectory.boolValue)
        case .copy, .speak: break
        }
    }

    /// Makes sure the result panel is showing (a question or a panel update can
    /// arrive for an action whose result was going to go elsewhere).
    func showPluginPanel() {
        if case .result = panel.model.phase { return }
        panel.applyPhase(.result(panel.model.streamingText))
    }

    var pluginPanelGenerationIsCurrent: (Int, Int) { (panelGeneration, actionGeneration) }

    /// Resolve the LLM config for an action's optional override via the shared
    /// service: an override names provider/model/effort (key resolved per-provider);
    /// no override → the app-wide default. nil when the resolved provider has no key
    /// (and isn't Ollama), so the action shows a "set a key" message.
    private func resolveConfig(for override: ModelOverride?) -> LLMConfig? {
        if let o = override {
            return llm.config(forProvider: o.provider, model: o.model, effort: o.reasoningEffort)
        }
        return llm.defaultConfig()
    }

    /// What the session does when an action finishes with `.none` (e.g. Copy) or opens
    /// a web preview. Reported to the owner (the manager) so a transient window
    /// auto-closes while a pinned window's close is driven only by its own close button.
    var onDismissOutcome: (() -> Void)?
    /// Open the resolved link in the shared mini-browser. Wired by the manager.
    var onWebPreview: ((URL) -> Void)?
    /// Open the resolved local file in the shared Quick Look window. Wired by the
    /// manager (which owns that window); Finder needs no such hand-off, since it
    /// isn't a window we own.
    var onQuickLook: ((URL) -> Void)?
    /// Pause the popup (the Pause action). Wired by the manager up to the store,
    /// which owns the paused state the menu bar and the sidebar show.
    var onPause: (() -> Void)?
    /// Open the settings window (the Settings action). Wired by the manager up
    /// to the menu bar controller, which owns that window.
    var onOpenSettings: (() -> Void)?

    /// Route a presentation to its surface — the single place output types map to UI.
    /// Adding a new `PopBarPresentation` case means adding one branch here.
    /// `input` is the text the action ran on — the selection when it was tapped,
    /// which a comparison is made against even if the selection has grown since.
    private func present(_ presentation: PopBarPresentation, for action: PopBarActionConfig, input: String) {
        switch presentation {
        case .none:
            if !stayOnResult() { onDismissOutcome?() }
        case .result(let output), .error(let output):
            panel.model.resultIsFinalOutput = false
            panel.applyPhase(.result(output))
        case .output(let output):
            panel.model.resultForm = ResultForm(of: action, text: output)
            deliver(output, as: action.outputMode, input: input)
        case .openExternal(let url):
            // Dismiss first, as for Finder: the other app comes forward.
            if !isPinned { onDismissOutcome?() }
            NSWorkspace.shared.open(url)
        case .openFile(let url, let place):
            // Dismiss first, as for Finder.
            if !isPinned { onDismissOutcome?() }
            FileOpener.open(url, at: place)
        case .event(let file, _):
            if !isPinned { onDismissOutcome?() }
            FileOpener.open(file, at: nil)
        case .qrCode(let address):
            panel.model.resultIsFinalOutput = false
            panel.applyPhase(.result(""))
            let panelGen = panelGeneration, actionGen = actionGeneration
            Task.detached { [weak self] in
                let picture = QRCode.image(of: address)
                await MainActor.run {
                    guard let self, panelGen == self.panelGeneration, actionGen == self.actionGeneration else { return }
                    self.panel.model.pluginImage = picture
                    self.panel.applyPhase(.result(picture == nil ? "⚠️ \(L("popbar.error.qrCode"))" : address))
                }
            }
        case .speak(let text):
            // The reading window takes the result panel's place; closing it
            // (or anything else replacing it) stops the read.
            let reader = SpeechSettingsStore.shared.resolve(action.reader)
            panel.model.reading = SpeechCenter.shared.read(text, with: reader)
            panel.applyPhase(.result(""))
        case .inspect:
            // Dozens of calls into the other app: off the main thread, so a slow
            // or hung app cannot freeze ours.
            panel.model.resultIsFinalOutput = false
            panel.applyPhase(.result(""))
            let element = self.element ?? source?.element
            let pid = elementPID ?? source?.pid
            let rules = PopBarPreferences.activeIgnoreRules
            let panelGen = panelGeneration, actionGen = actionGeneration
            Task.detached { [weak self] in
                let report = AXInspector.report(element: element, pid: pid, rules: rules)
                await MainActor.run {
                    guard let self, panelGen == self.panelGeneration, actionGen == self.actionGeneration else { return }
                    self.panel.applyPhase(.result(report))
                }
            }
        case .pause:
            // Pausing closes every popup window, this one included, so there is
            // nothing to dismiss here first.
            onPause?()
        case .openSettings:
            // Attention moves to the settings window: close a transient popup,
            // leave a pinned one where it is.
            onOpenSettings?()
            if !isPinned { onDismissOutcome?() }
        case .webPreview(let url):
            // Open the mini-browser, then dismiss this popup (the user's attention
            // moves to the preview window, same one-shot feel as Copy) — but NEVER a
            // pinned window: only transients auto-dismiss, so a pinned popup keeps its
            // content when its web-preview action is used.
            onWebPreview?(url)
            if !isPinned { onDismissOutcome?() }
        case .quickLook(let url):
            // Same one-shot feel as the web preview: attention moves to the preview
            // window, so a transient popup steps aside and a pinned one stays put.
            onQuickLook?(url)
            if !isPinned { onDismissOutcome?() }
        case .revealInFinder(let url, let isDirectory):
            // Dismiss FIRST, then hand off to Finder: ordering our panel out after
            // Finder came forward can pull the focus straight back to us.
            if !isPinned { onDismissOutcome?() }
            revealInFinder(url, isDirectory: isDirectory)
        }
        switch presentation {
        case .openExternal, .openFile, .event, .webPreview, .quickLook, .revealInFinder: _ = stayOnResult()
        default: break
        }
    }

    /// Show a path in Finder — a folder opens in place, a file is revealed and
    /// selected in its parent — and make sure Finder actually comes to the FRONT.
    ///
    /// Neither `open(_:)` nor `activateFileViewerSelecting(_:)` promises to raise
    /// the app: they only ask Finder to open/scroll to a window. We are an
    /// `LSUIElement` app that has typically just called `NSApp.activate` for the
    /// popup, so without the explicit activation below Finder opens the window
    /// *behind* everything and the action looks like it silently did nothing.
    private func revealInFinder(_ url: URL, isDirectory: Bool) {
        // Raising Finder is done by NSWorkspace, NOT by `NSRunningApplication
        // .activate()`. That call is REFUSED here — it returns false and Finder
        // opens behind whatever is in front. Measured, not guessed: the identical
        // call in a stripped-down test app returns true and raises Finder when the
        // process is `.accessory`, and returns false when it is `.regular`. This app
        // is `.accessory`, so the direct call would likely be allowed here — but the
        // route below does not depend on the activation policy at all, and it is the
        // one that has been proven in the field, so it stays.
        //
        // `open(_:configuration:)` with `activates` goes through the system
        // instead of asking for the front slot ourselves, so the policy does not
        // gate it. The folder to show is the item itself, or the file's parent.
        let folder = isDirectory ? url : url.deletingLastPathComponent()
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(folder, configuration: config) { [weak self] app, error in
            guard let self else { return }
            if let error {
                Self.log.error("reveal: opening the folder failed — \(error.localizedDescription)")
                return
            }
            Self.log.info("reveal: Finder up (\(app?.bundleIdentifier ?? "nil")), isDirectory=\(isDirectory)")
            // Select the file only once Finder is frontmost, so the selection
            // lands in the window that was just brought forward.
            guard !isDirectory else { return }
            DispatchQueue.main.async {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    /// Send produced text where the action's `output` says.
    private func deliver(_ output: String, as mode: ActionOutput, input: String) {
        switch mode {
        case .panel:
            panel.model.resultIsFinalOutput = true
            panel.applyPhase(.result(output))
            offerNext(output)
        case .compare:
            // The result shows at once, as `.panel` would; the comparison takes
            // its place when ready. Off the main thread: two long, unrelated texts
            // take a noticeable moment to compare. Replace is offered only once
            // the comparison is in, so it is never offered for a result that
            // turns out to change nothing.
            panel.applyPhase(.result(output))
            offerNext(output)
            let panelGen = panelGeneration, actionGen = actionGeneration
            Task.detached { [weak self] in
                let comparison = TextDiff.compare(input, output)
                await MainActor.run {
                    guard let self, panelGen == self.panelGeneration, actionGen == self.actionGeneration else { return }
                    self.panel.model.comparison = comparison
                    self.panel.model.resultIsFinalOutput = true
                    if comparison.isUnchanged {
                        self.panel.model.notice = L("popbar.compare.unchanged")
                        // The notice sits above the text and adds to the window's
                        // height: re-fit, as showing a result does.
                        self.panel.applyPhase(.result(output))
                    }
                }
            }
        case .copy:
            copyResult(output)
            if isPinned { panel.applyPhase(.result(output)); offerNext(output) } else { onDismissOutcome?() }
        case .replace, .append:
            guard let source, source.canReplace else {
                // Nowhere to put it: show it, copied, and say why.
                copyResult(output)
                markDelivered(.failed)
                panel.applyPhase(.result(output))
                panel.model.notice = L("popbar.replace.unavailable")
                offerNext(output)
                return
            }
            write(output, mode: mode == .append ? .append : .replace, source: source)
        }
    }

    /// The Replace button on a result.
    /// `markdown`: the result was shown as Markdown — the plain text is written,
    /// without its marks (ResultExport).
    func replaceResult(_ output: String, markdown: Bool = false) {
        guard let source, source.canReplace else { return }
        write(markdown ? ResultExport(markdown: output).plain : output, mode: .replace, source: source)
    }

    private func write(_ output: String, mode: ReplaceWriter.Mode, source: SelectionSource) {
        let written = mode == .replace ? given.replaced(by: output) : output
        let result = ReplaceWriter.write(written, mode: mode, original: text, source: source)
        switch result {
        case .replaced: markDelivered(.replaced)
        case .pasted: markDelivered(.pasted)
        case .contextLost: markDelivered(.failed)
        }
        switch result {
        case .replaced, .pasted:
            // Done: a transient popup steps aside. A pinned one keeps showing the
            // result — and must be told it is final, or a streamed answer would
            // stay in its streaming state.
            if isPinned { panel.applyPhase(.result(output)) } else { onDismissOutcome?() }
        case .contextLost:
            // The place is gone for good (the source is fixed at trigger time),
            // so the button would only fail again.
            panel.model.resultIsFinalOutput = false
            panel.applyPhase(.result(output))
            panel.model.notice = L("popbar.replace.lost")
            offerNext(output)
        }
    }

    /// Add what became of the showing result to its history record.
    private func markDelivered(_ delivered: HistoryRecord.Delivered) {
        guard let historyTicket else { return }
        HistoryStore.shared.setDelivered(delivered, ticket: historyTicket)
    }

    /// Copy this window's current result to the pasteboard (the chrome copy button).
    /// `markdown`: the result was shown as Markdown. Then the pasteboard gets
    /// two versions — plain text without the marks, and HTML with the bold and
    /// the links — and the app it is pasted into picks one (ResultExport).
    func copyResult(_ text: String, markdown: Bool = false) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if markdown {
            let export = ResultExport(markdown: text)
            let item = NSPasteboardItem()
            item.setString(export.plain, forType: .string)
            if !export.html.isEmpty { item.setString(export.html, forType: .html) }
            pasteboard.writeObjects([item])
        } else {
            pasteboard.setString(text, forType: .string)
        }
        markDelivered(.copied)
    }
}

/// The text a stream has shown so far, kept for the history in case the stream
/// is stopped. Written and read on the task that runs the stream.
private final class StreamedText: @unchecked Sendable {
    var text: String?
}
