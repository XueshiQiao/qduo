import Foundation
import CryptoKit

/// When an action is worth recommending for a selection (issue #41, section 7).
/// Stored on the action under `suggest`.
///
/// Not the same thing as `when`, which decides whether the action is SHOWN. A
/// wrong `suggest` recommends once too often or once too rarely; a wrong `when`
/// makes an action vanish. That is why a model may write this one by itself and
/// never the other.
struct ActionSuggest: Equatable {

    enum Source: String {
        /// Written by the user's model, and checked against its own examples.
        case ai
        /// Written or changed by the user. Never replaced without asking.
        case user
        /// Comes with QDuo (`BuiltinSuggest`); never stored in the config.
        case builtin
        /// From a plugin's manifest; never stored in the config.
        case plugin
    }

    /// One plain sentence: what the user reads and edits, and what a decision
    /// model is asked.
    var text = ""
    /// The same thing as a condition (the form `when` has). Nil when a rule
    /// cannot express it ("the name of a film").
    var rule: JSONValue?
    /// Texts the rule must say yes to, and no to. They check the rule whenever
    /// it is written, and show a reader what is meant.
    var fitting: [String] = []
    var unfitting: [String] = []
    /// A `Source` raw value; the raw string, so a newer build's survives.
    var source: String?
    /// `fingerprint` of the action at the moment this was written.
    var madeFrom: String?
    /// What Jev is asked instead of `text`. Only for QDuo's own conditions, in
    /// memory: measured wording, which the sentence people read is not tied to.
    var question: String?
    /// Keys a newer build put here.
    private var extra: [String: JSONValue] = [:]

    init(text: String = "", rule: JSONValue? = nil, fitting: [String] = [], unfitting: [String] = [],
         source: Source? = nil, madeFrom: String? = nil) {
        self.text = text
        self.rule = rule
        self.fitting = fitting
        self.unfitting = unfitting
        self.source = source?.rawValue
        self.madeFrom = madeFrom
    }

    private static let knownKeys: Set<String> = ["text", "rule", "examples", "source", "madeFrom"]

    init(_ object: [String: JSONValue]) {
        text = object["text"]?.stringValue ?? ""
        rule = object["rule"].flatMap { $0.isNull ? nil : $0 }
        let examples = object["examples"]?.objectValue
        fitting = examples?["yes"]?.arrayValue?.compactMap(\.stringValue) ?? []
        unfitting = examples?["no"]?.arrayValue?.compactMap(\.stringValue) ?? []
        source = object["source"]?.stringValue
        madeFrom = object["madeFrom"]?.stringValue
        extra = object.filter { !Self.knownKeys.contains($0.key) }
    }

    var json: JSONValue {
        var object = extra
        if !text.isEmpty { object["text"] = .string(text) }
        object["rule"] = rule
        if !fitting.isEmpty || !unfitting.isEmpty {
            object["examples"] = .object(["yes": .array(fitting.map(JSONValue.string)),
                                          "no": .array(unfitting.map(JSONValue.string))])
        }
        object["source"] = source.map(JSONValue.string)
        object["madeFrom"] = madeFrom.map(JSONValue.string)
        return .object(object)
    }

    /// Says nothing at all: the same as having no `suggest`.
    var isEmpty: Bool { rule == nil && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// The three things `suggest` can say.
enum SuggestSetting: Equatable {
    /// Nothing about the text: only the user's habits decide. No `suggest` key.
    case general
    /// `"suggest": false`: never recommended (Pause, Settings).
    case never
    case fits(ActionSuggest)

    init(_ json: JSONValue?) {
        switch json {
        case .bool(false)?:
            self = .never
        case .object(let object)?:
            let suggest = ActionSuggest(object)
            self = suggest.isEmpty ? .general : .fits(suggest)
        default:
            self = .general
        }
    }

    /// What is stored: nil removes the key.
    var json: JSONValue? {
        switch self {
        case .general: return nil
        case .never: return .bool(false)
        case .fits(let suggest): return suggest.isEmpty ? nil : suggest.json
        }
    }
}

extension PopBarActionConfig {

    /// A short mark of what the action does, to notice that it changed after
    /// its `suggest` was written. The title counts only where nothing else says
    /// what the action is for.
    var suggestFingerprint: String {
        var parts = [kind.rawValue, prompt, url ?? "", op ?? "", shortcut ?? "", script ?? "", keys ?? "",
                     targetLanguage ?? "", plugin ?? "", pluginAction ?? ""]
        if [.shortcut, .script, .keystroke].contains(kind) { parts.append(title) }
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{1F}").utf8))
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// The action was changed after its `suggest` was written.
    var suggestIsStale: Bool {
        guard case .fits(let suggest) = SuggestSetting(suggest), let madeFrom = suggest.madeFrom else { return false }
        return madeFrom != suggestFingerprint
    }
}
