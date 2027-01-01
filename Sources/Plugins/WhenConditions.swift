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

    private let queue = DispatchQueue(label: "qduo.when", qos: .userInteractive)
    private let regex = TimedRegexMatcher(now: { ProcessInfo.processInfo.systemUptime }, onFirstTimeout: { pattern in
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
        let regex = self.regex
        let runtime = PluginRuntime.shared
        queue.async { [weak self] in
            let facts = AppSelectionFacts(text: text, appBundleID: appBundleID, linkHint: linkHint, isEditable: isEditable)
            let evaluator = ConditionEvaluator(now: { ProcessInfo.processInfo.systemUptime }, regex: regex)
            let shown = WhenFilter.filter(actions, manifests: manifests, facts: facts, evaluator: evaluator,
                                          runner: { raw in
                                              guard let client = runtime.conditions,
                                                    case .success(let id) = PluginID.parse(raw) else { return nil }
                                              return BlockingConditionRunner(client: client, plugin: id, clientQueue: runtime.queue,
                                                                             timeLimit: Self.budget)
                                          }, deadline: deadline)
            let worked = request.map {
                SuggestEngine.work($0, shown: shown, manifests: manifests, facts: facts, evaluator: evaluator,
                                   deadline: ProcessInfo.processInfo.systemUptime + Self.budget)
            }
            DispatchQueue.main.async {
                guard let self, self.generation == mine else { return }
                guard let worked, let request else { return show(shown, nil) }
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
