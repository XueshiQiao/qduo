import XCTest
import PluginModel
import Conditions

/// Asks what is recommended for a text, with the plugins that come with QDuo and
/// nothing of the user's own. Tests of a group of actions go in a file of their
/// own, as a subclass of this.
class CatalogTestCase: XCTestCase {

    static let manifests: [String: PluginManifest] = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var found: [String: PluginManifest] = [:]
        for name in PluginRing.comesWithQDuo.union([DefaultActions.calculatorPlugin]) {
            guard let data = try? Data(contentsOf: root.appendingPathComponent("plugins/builtin/\(name)/qduo-plugin.json")),
                  let version = SemanticVersion("99.0.0"),
                  let manifest = ManifestReader(qduoVersion: version, ownURLSchemes: []).read(data).manifest else { continue }
            found[name] = manifest
        }
        return found
    }()
    let chinese = ["zh-Hans"]

    func missing(_ own: [PopBarActionConfig] = [], switchedOff: Set<String> = [], hasModel: Bool = true) -> [PopBarActionConfig] {
        ActionCatalog.missing(from: own, manifests: Self.manifests, switchedOff: switchedOff, languages: chinese, hasModel: hasModel)
    }

    /// What kind of thing an action does, to name it in a test.
    func name(_ action: PopBarActionConfig) -> String {
        action.pluginAction ?? action.op ?? URLTemplate.writtenScheme(of: action.url ?? "") ?? (action.kind == .ai ? "ai" : action.kind.rawValue)
    }

    func recommended(_ text: String, own: [PopBarActionConfig] = [], hasModel: Bool = true, languages: [String] = ["zh-Hans"],
                             isEditable: Bool? = nil) -> [String] {
        let clock = { ProcessInfo.processInfo.systemUptime }
        let evaluator = ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in }))
        let facts = AppSelectionFacts(text: text, appBundleID: nil, linkHint: false, isEditable: isEditable)
        let offered = WhenFilter.filter(ActionCatalog.recommendable(missing(own, hasModel: hasModel), manifests: Self.manifests, languages: languages),
                                        manifests: Self.manifests, facts: facts, evaluator: evaluator, runner: { _ in nil }, deadline: clock() + 2)
        let found = SuggestRing.candidates(in: own, offered: offered, manifests: Self.manifests, languages: languages, facts: facts,
                                           evaluator: evaluator, deadline: clock() + 2)
        return SuggestRanker.suggestion(from: found, in: .init(textClass: TextClass.name(of: facts))).actions.map(name)
    }
}
