import Foundation
import PluginModel
import Conditions
import AppAdapters

/// Works out the popup's actions off the main thread; the answer comes back
/// on main. One evaluation at a time; a newer selection makes an older answer
/// stale (`generation`).
final class WhenGate {
    static let shared = WhenGate()
    static let budget: TimeInterval = 0.030

    /// One for all gates: what a condition is worked out with is not made for two
    /// threads. Each gate has its own `generation`: working out what suits a
    /// result must not make a popup that is just coming up stale.
    private static let queue = DispatchQueue(label: "qduo.when", qos: .userInteractive)
    private static let regex = TimedRegexMatcher(now: { ProcessInfo.processInfo.systemUptime }, onFirstTimeout: { pattern in
        FileLog("When").warn("a when regex hit its time limit: \(pattern)")
    })
    /// Main only.
    private(set) var generation = 0

    /// Main only: makes any answer still on its way stale.
    func invalidate() { generation &+= 1 }

    /// Main only. `show` runs on main with the actions to show, unless a newer
    /// call or `invalidate` came first. Without any condition it runs at once.
    func resolve(_ actions: [PopBarActionConfig], text: String, appBundleID: String?, linkHint: Bool,
                 isEditable: Bool? = nil, show: @escaping ([PopBarActionConfig]) -> Void) {
        resolve(actions, text: text, appBundleID: appBundleID, linkHint: linkHint, isEditable: isEditable,
                request: nil) { shown, _ in show(shown) }
    }

    /// The same, with the "Recommended" button put in and what it holds worked
    /// out. That comes after every `when`, with time of its own, so it can never
    /// cost an action its place. Nil when nothing is to be recommended.
    func resolve(_ actions: [PopBarActionConfig], text: String, appBundleID: String?, linkHint: Bool, isEditable: Bool?,
                 request: SuggestEngine.Request?, show: @escaping ([PopBarActionConfig], SuggestWorked?) -> Void) {
        invalidate()
        let manifests = PluginRuntime.shared.model.manifestsByID
        let actions = PluginRing.shown(actions, manifests: manifests, switchedOff: PluginSettings.switchedOff())
        guard request != nil || WhenFilter.needsEvaluation(actions, manifests: manifests) else { return show(actions, nil) }
        let mine = generation
        let deadline = ProcessInfo.processInfo.systemUptime + Self.budget
        let regex = Self.regex
        let runtime = PluginRuntime.shared
        Self.queue.async { [weak self] in
            let facts = AppSelectionFacts(text: text, appBundleID: appBundleID, linkHint: linkHint, isEditable: isEditable)
            let evaluator = ConditionEvaluator(now: { ProcessInfo.processInfo.systemUptime }, regex: regex)
            let runner = { (raw: String) -> JSConditionRunner? in
                guard let client = runtime.conditions, case .success(let id) = PluginID.parse(raw) else { return nil }
                return BlockingConditionRunner(client: client, plugin: id, clientQueue: runtime.queue, timeLimit: Self.budget)
            }
            let allowed = WhenFilter.filter(actions, manifests: manifests, facts: facts, evaluator: evaluator, runner: runner, deadline: deadline)
            // The path in a sentence, where there is one.
            let file = SelectedFile(facts.part(.kind(.path))?.part.text ?? text)
            let shown = file.dressing(allowed)
            let worked = request.map { request -> SuggestWorked in
                // What is not in the list has a `when` all the same.
                let offered = WhenFilter.filter(request.offered, manifests: manifests, facts: facts, evaluator: evaluator, runner: runner,
                                                deadline: ProcessInfo.processInfo.systemUptime + Self.budget)
                return SuggestEngine.work(request, shown: shown, offered: file.dressing(offered), manifests: manifests, file: file, facts: facts, evaluator: evaluator,
                                          deadline: ProcessInfo.processInfo.systemUptime + Self.budget)
            }
            DispatchQueue.main.async {
                guard let self, self.generation == mine else { return }
                guard let worked, let request, !request.isForResult else { return show(shown, worked) }
                show(SuggestRing.placing(worked.suggestion, in: shown, isLast: request.isLast, keepsEmpty: request.keepsEmpty,
                                         manifests: manifests), worked)
            }
        }
    }
}

extension PluginsModel {
    /// Main only.
    var manifestsByID: WhenFilter.Manifests {
        var out: WhenFilter.Manifests = [:]
        for plugin in plugins { if let manifest = plugin.manifest { out[plugin.id.rawValue] = manifest } }
        return out
    }
}
