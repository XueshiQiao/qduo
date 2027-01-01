import Foundation
import PluginModel

/// Method names (docs/plugin-system.html, section 8).
public enum Method {
    // QDuo → plugin
    public static let initialize = "initialize"
    public static let actionRun = "action.run"
    public static let translate = "translator.translate"
    public static let callCancel = "call.cancel"
    public static let preferencesChanged = "preferences.changed"
    public static let shutdown = "shutdown"
    public static let aiDelta = "ai.delta"

    // Condition host only (QDuo → QDuoConditionHost)
    public static let conditionsLoad = "conditions.load"
    public static let conditionsEvaluate = "conditions.evaluate"
}

/// A call's id: chosen by QDuo, unique across every plugin QDuo runs.
public struct CallID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
}

// MARK: - QDuo → plugin

public struct InitializeParams: Equatable, Sendable {
    public var apiVersion: Int
    public var qduoVersion: String
    public var locale: String
    public var pluginID: PluginID
    public var pluginVersion: String
    /// The GRANTED permissions (from the install record), never the manifest's.
    public var grants: Permissions
    /// Non-secret preference values.
    public var preferences: [String: JSONValue]
    /// JS host only: the bytes of main.js that QDuo hashed (docs section 12).
    public var source: String?

    public init(apiVersion: Int, qduoVersion: String, locale: String, pluginID: PluginID, pluginVersion: String,
                grants: Permissions, preferences: [String: JSONValue], source: String?) {
        self.apiVersion = apiVersion; self.qduoVersion = qduoVersion; self.locale = locale
        self.pluginID = pluginID; self.pluginVersion = pluginVersion; self.grants = grants
        self.preferences = preferences; self.source = source
    }

    public var json: JSONValue {
        var o: [String: JSONValue] = [
            "apiVersion": .number(Double(apiVersion)), "qduoVersion": .string(qduoVersion), "locale": .string(locale),
            "plugin": ["id": .string(pluginID.rawValue), "version": .string(pluginVersion)],
            "grants": grants.json, "preferences": .object(preferences),
        ]
        if let source { o["source"] = .string(source) }
        return .object(o)
    }

    /// The host side reads it back.
    public static func parse(_ params: JSONValue?) -> Result<InitializeParams, RPCError> {
        reading {
            let f = try Fields(params)
            let plugin = Fields(object: try f.dictionary("plugin"))
            let (grants, issues) = Permissions.read(try f.value("grants"), path: "grants", ownURLSchemes: [])
            if issues.hasErrors { throw RPCError.invalidParams("grants: \(issues.map(\.message).joined(separator: "; "))") }
            return InitializeParams(apiVersion: try f.int("apiVersion"), qduoVersion: try f.string("qduoVersion"),
                                    locale: try f.string("locale"), pluginID: try plugin.pluginID("id"),
                                    pluginVersion: try plugin.string("version"), grants: grants,
                                    preferences: try f.dictionary("preferences"), source: try f.optionalString("source"))
        }
    }
}

public struct InitializeResult: Equatable, Sendable {
    public var apiVersion: Int
    public var actions: [String]
    public var translators: [String]
    /// Things the host noticed while loading main.js that will fail later (a
    /// top-level fetch or timer, which is refused because no call is running).
    /// `plugin validate` shows them as warnings. Omitted when empty.
    public var loadWarnings: [String]

    public init(apiVersion: Int, actions: [String], translators: [String], loadWarnings: [String] = []) {
        self.apiVersion = apiVersion; self.actions = actions; self.translators = translators
        self.loadWarnings = loadWarnings
    }

    public var json: JSONValue {
        var o: [String: JSONValue] = [
            "apiVersion": .number(Double(apiVersion)),
            "exports": ["actions": .array(actions.map(JSONValue.string)), "translators": .array(translators.map(JSONValue.string))],
        ]
        if !loadWarnings.isEmpty { o["loadWarnings"] = .array(loadWarnings.map(JSONValue.string)) }
        return .object(o)
    }

    /// A missing `exports` list is empty: a plugin may offer only actions.
    public static func parse(_ result: JSONValue) -> Result<InitializeResult, RPCError> {
        reading {
            let f = try Fields(result)
            let exports = Fields(object: f.optionalValue("exports") == nil ? [:] : try f.dictionary("exports"))
            return InitializeResult(apiVersion: try f.int("apiVersion"), actions: try exports.optionalStrings("actions"),
                                    translators: try exports.optionalStrings("translators"),
                                    loadWarnings: try f.optionalStrings("loadWarnings"))
        }
    }
}

public struct ActionRunParams: Equatable, Sendable {
    public var call: CallID
    public var action: String
    public var context: PluginContext
    /// The button's `data` when the call comes from a result-panel button.
    public var data: JSONValue?

    public init(call: CallID, action: String, context: PluginContext, data: JSONValue?) {
        self.call = call; self.action = action; self.context = context; self.data = data
    }

    public var json: JSONValue {
        var o: [String: JSONValue] = ["call": .string(call.rawValue), "action": .string(action), "context": context.json]
        if let data { o["data"] = data }
        return .object(o)
    }

    /// The host side reads it back; the context arrives as JSON.
    public static func parse(_ params: JSONValue?) -> Result<(call: CallID, action: String, context: JSONValue, data: JSONValue?), RPCError> {
        reading {
            let f = try Fields(params)
            return (try f.call(), try f.string("action", nonEmpty: true), .object(try f.dictionary("context")),
                    f.optionalValue("data"))
        }
    }
}

public struct TranslateParams: Equatable, Sendable {
    public var call: CallID
    public var translator: String
    public var text: String
    public var from: String?
    public var to: String

    public init(call: CallID, translator: String, text: String, from: String?, to: String) {
        self.call = call; self.translator = translator; self.text = text; self.from = from; self.to = to
    }

    /// `from` is written as null when unknown (the plugin must handle it).
    public var json: JSONValue {
        ["call": .string(call.rawValue), "translator": .string(translator), "text": .string(text),
         "from": from.map(JSONValue.string) ?? .null, "to": .string(to)]
    }

    public static func parse(_ params: JSONValue?) -> Result<TranslateParams, RPCError> {
        reading {
            let f = try Fields(params)
            return TranslateParams(call: try f.call(), translator: try f.string("translator", nonEmpty: true),
                                   text: try f.string("text"), from: try f.optionalString("from"),
                                   to: try f.string("to", nonEmpty: true))
        }
    }
}

/// What a call returned (docs section 8, "调用结果").
public enum CallResult: Equatable, Sendable {
    case nothing
    case text(String)
    case markdown(String)
    case image(base64: String, mime: String, alt: String?)
    case keep

    public enum Problem: Equatable, Sendable, Error {
        case unknownType(String)
        case missingField(String)
        case wrongType(String)
        case unsupportedImageType(String)
        case imageTooLarge(bytes: Int)
        /// The header declares a canvas past `PluginLimits.maxImageResultEdge`.
        case imageDimensionsTooLarge(width: Int, height: Int)
        /// Not base64, not an image, or not the format `mime` says.
        case imageUnreadable
    }

    /// `null` → nothing; an object with `type`. A bare string is NOT accepted
    /// here (the JS host turns a returned string into `{type:"text"}` itself).
    /// Images are checked from their header only (`ImageHeader`), never decoded.
    public static func parse(_ value: JSONValue) -> Result<CallResult, Problem> {
        guard case .object(let o) = value else {
            return value == .null ? .success(.nothing) : .failure(.wrongType("result"))
        }
        func string(_ key: String) -> Result<String, Problem> {
            switch o[key] {
            case nil: return .failure(.missingField(key))
            case .string(let s)?: return .success(s)
            case _?: return .failure(.wrongType(key))
            }
        }
        return string("type").flatMap { type in
            switch type {
            case "text": return string("text").map(CallResult.text)
            case "markdown": return string("text").map(CallResult.markdown)
            case "keep": return .success(.keep)
            case "image":
                return string("mime").flatMap { mime in
                    string("data").flatMap { data in
                        var alt: String?
                        if case .string(let s)? = o["alt"] { alt = s }
                        return checkImage(base64: data, mime: mime).map { .image(base64: data, mime: mime, alt: alt) }
                    }
                }
            default: return .failure(.unknownType(type))
            }
        }
    }

    /// Size from the base64 length first (no decoding of something too big),
    /// then the header: format must match `mime`, edges within the limit.
    static func checkImage(base64: String, mime: String) -> Result<Void, Problem> {
        let format: ImageHeader.Format
        switch mime {
        case "image/png": format = .png
        case "image/jpeg": format = .jpeg
        default: return .failure(.unsupportedImageType(mime))
        }
        let estimatedBytes = base64.utf8.count / 4 * 3
        guard estimatedBytes <= PluginLimits.maxImageResultBytes else { return .failure(.imageTooLarge(bytes: estimatedBytes)) }
        guard let bytes = Data(base64Encoded: base64), let header = ImageHeader.dimensions(of: bytes),
              header.format == format else { return .failure(.imageUnreadable) }
        let limit = PluginLimits.maxImageResultEdge
        guard header.width <= limit, header.height <= limit else {
            return .failure(.imageDimensionsTooLarge(width: header.width, height: header.height))
        }
        return .success(())
    }

    public var json: JSONValue {
        switch self {
        case .nothing: return .null
        case .text(let t): return ["type": "text", "text": .string(t)]
        case .markdown(let t): return ["type": "markdown", "text": .string(t)]
        case .keep: return ["type": "keep"]
        case .image(let data, let mime, let alt):
            var o: [String: JSONValue] = ["type": "image", "data": .string(data), "mime": .string(mime)]
            if let alt { o["alt"] = .string(alt) }
            return .object(o)
        }
    }
}

// MARK: - Plugin → QDuo

/// Every request or notification a plugin may send, read and checked for shape.
/// Permission and call-state checks happen later (`PluginSupervisor.PermissionGate`).
public enum PluginRequest: Equatable, Sendable {
    case uiAppend(call: CallID, text: String)
    case uiSet(call: CallID, markdown: String)
    case uiProgress(call: CallID, message: String?, fraction: Double?)
    case uiAddButton(call: CallID, title: String, action: String, data: JSONValue?)
    case uiNotify(call: CallID, title: String, body: String?)
    case uiChoose(call: CallID, title: String?, items: [ChooseItem], multiple: Bool)
    case uiInput(call: CallID, title: String?, placeholder: String?, multiline: Bool, menus: [InputMenu])

    case effectCopy(call: CallID, text: String)
    case effectOpenURL(call: CallID, url: String, inPreview: Bool)
    case effectQuickLook(call: CallID, path: String)
    case effectRevealInFinder(call: CallID, path: String)
    case effectSpeak(call: CallID, text: String)

    case aiComplete(call: CallID, request: AIRequest)
    case aiStream(call: CallID, request: AIRequest)

    case storageGet(key: String)
    case storageSet(key: String, value: JSONValue)
    case storageDelete(key: String)
    case storageKeys

    case secretsGet(call: CallID, id: String)

    case log(level: LogLevel, message: String)

    /// Read a message's method and params. Unknown method → `methodNotFound`;
    /// wrong shape → `invalidParams` naming the field. For methods without
    /// parameters (`storage.keys`), absent params and `null` are both accepted.
    public static func parse(method: String, params: JSONValue?) -> Result<PluginRequest, RPCError> {
        reading {
            switch method {
            case "ui.append":
                let f = try Fields(params)
                return .uiAppend(call: try f.call(), text: try f.string("text"))
            case "ui.set":
                let f = try Fields(params)
                return .uiSet(call: try f.call(), markdown: try f.string("markdown"))
            case "ui.progress":
                let f = try Fields(params)
                let fraction = try f.optionalNumber("fraction")
                if let fraction, !(0...1).contains(fraction) { throw f.bad("fraction", "between 0 and 1") }
                return .uiProgress(call: try f.call(), message: try f.optionalString("message"), fraction: fraction)
            case "ui.addButton":
                let f = try Fields(params)
                return .uiAddButton(call: try f.call(), title: try f.string("title", nonEmpty: true),
                                    action: try f.string("action", nonEmpty: true), data: f.optionalValue("data"))
            case "ui.notify":
                let f = try Fields(params)
                return .uiNotify(call: try f.call(), title: try f.string("title", nonEmpty: true), body: try f.optionalString("body"))
            case "ui.choose":
                let f = try Fields(params)
                let call = try f.call()
                let raw = try f.array("items")
                if raw.isEmpty { throw f.bad("items", "a non-empty array") }
                if raw.count > PluginLimits.maxChooseItems {
                    throw RPCError(.limitExceeded, "items: at most \(PluginLimits.maxChooseItems)")
                }
                let items = try raw.map { item -> ChooseItem in
                    let i = try Fields(item)
                    return ChooseItem(title: try i.string("title"), subtitle: try i.optionalString("subtitle"),
                                      value: try i.value("value"))
                }
                return .uiChoose(call: call, title: try f.optionalString("title"), items: items,
                                 multiple: try f.optionalBool("multiple") ?? false)
            case "ui.input":
                let f = try Fields(params)
                return .uiInput(call: try f.call(), title: try f.optionalString("title"),
                                placeholder: try f.optionalString("placeholder"), multiline: try f.optionalBool("multiline") ?? false,
                                menus: try InputMenu.readAll(f))
            case "effect.copy":
                let f = try Fields(params)
                return .effectCopy(call: try f.call(), text: try f.string("text"))
            case "effect.openURL":
                let f = try Fields(params)
                let place = try f.optionalString("in")
                guard place == nil || place == "browser" || place == "preview" else { throw f.bad("in", "\"browser\" or \"preview\"") }
                return .effectOpenURL(call: try f.call(), url: try f.string("url", nonEmpty: true), inPreview: place == "preview")
            case "effect.quickLook":
                let f = try Fields(params)
                return .effectQuickLook(call: try f.call(), path: try f.string("path", nonEmpty: true))
            case "effect.revealInFinder":
                let f = try Fields(params)
                return .effectRevealInFinder(call: try f.call(), path: try f.string("path", nonEmpty: true))
            case "effect.speak":
                let f = try Fields(params)
                return .effectSpeak(call: try f.call(), text: try f.string("text"))
            case "ai.complete", "ai.stream":
                let f = try Fields(params)
                let call = try f.call()
                let request = try AIRequest.read(f)
                return method == "ai.complete" ? .aiComplete(call: call, request: request) : .aiStream(call: call, request: request)
            case "storage.get":
                return .storageGet(key: try storageKey(try Fields(params)))
            case "storage.set":
                let f = try Fields(params)
                return .storageSet(key: try storageKey(f), value: try f.value("value"))
            case "storage.delete":
                return .storageDelete(key: try storageKey(try Fields(params)))
            case "storage.keys":
                _ = try Fields(params, allowAbsent: true)
                return .storageKeys
            case "secrets.get":
                let f = try Fields(params)
                return .secretsGet(call: try f.call(), id: try f.string("id", nonEmpty: true))
            case "log":
                let f = try Fields(params)
                guard let level = LogLevel(rawValue: try f.string("level")) else { throw f.bad("level", "debug, info, warn or error") }
                return .log(level: level, message: try f.string("message"))
            default:
                throw RPCError.methodNotFound(method)
            }
        }
    }

    private static func storageKey(_ f: Fields) throws -> String {
        let key = try f.string("key", nonEmpty: true)
        if key.utf8.count > PluginLimits.maxStorageKeyLength {
            throw RPCError(.limitExceeded, "key: at most \(PluginLimits.maxStorageKeyLength) bytes")
        }
        return key
    }

    /// The call the message belongs to; nil for storage and log.
    public var call: CallID? {
        switch self {
        case .uiAppend(let c, _), .uiSet(let c, _), .uiProgress(let c, _, _), .uiAddButton(let c, _, _, _),
             .uiNotify(let c, _, _), .uiChoose(let c, _, _, _), .uiInput(let c, _, _, _, _),
             .effectCopy(let c, _), .effectOpenURL(let c, _, _), .effectQuickLook(let c, _),
             .effectRevealInFinder(let c, _), .effectSpeak(let c, _), .aiComplete(let c, _), .aiStream(let c, _),
             .secretsGet(let c, _):
            return c
        case .storageGet, .storageSet, .storageDelete, .storageKeys, .log:
            return nil
        }
    }

    /// True for the methods that are requests (need a reply); false for the
    /// notification-only ones (ui.append, ui.set, ui.progress, ui.addButton,
    /// ui.notify, log). A request-only method sent as a notification is logged
    /// and dropped; a notification-only method sent WITH an id is answered with
    /// `invalidRequest` and not carried out (the plugin is waiting for a reply
    /// that would otherwise never come).
    public var expectsReply: Bool {
        switch self {
        case .uiAppend, .uiSet, .uiProgress, .uiAddButton, .uiNotify, .log: return false
        default: return true
        }
    }

    /// The method name, for logs.
    public var method: String {
        switch self {
        case .uiAppend: return "ui.append"
        case .uiSet: return "ui.set"
        case .uiProgress: return "ui.progress"
        case .uiAddButton: return "ui.addButton"
        case .uiNotify: return "ui.notify"
        case .uiChoose: return "ui.choose"
        case .uiInput: return "ui.input"
        case .effectCopy: return "effect.copy"
        case .effectOpenURL: return "effect.openURL"
        case .effectQuickLook: return "effect.quickLook"
        case .effectRevealInFinder: return "effect.revealInFinder"
        case .effectSpeak: return "effect.speak"
        case .aiComplete: return "ai.complete"
        case .aiStream: return "ai.stream"
        case .storageGet: return "storage.get"
        case .storageSet: return "storage.set"
        case .storageDelete: return "storage.delete"
        case .storageKeys: return "storage.keys"
        case .secretsGet: return "secrets.get"
        case .log: return "log"
        }
    }
}

public struct ChooseItem: Equatable, Sendable {
    public var title: String
    public var subtitle: String?
    public var value: JSONValue
    public init(title: String, subtitle: String?, value: JSONValue) {
        self.title = title; self.subtitle = subtitle; self.value = value
    }
}

/// A pop-up menu under the text field of `ui.input`: something to settle with
/// the text, like where it goes. One item is always picked.
public struct InputMenu: Equatable, Sendable {
    /// The name its picked value has in the answer.
    public var id: String
    public var title: String
    public var items: [ChooseItem]
    /// The item picked to begin with.
    public var selected: Int
    public init(id: String, title: String, items: [ChooseItem], selected: Int = 0) {
        self.id = id; self.title = title; self.items = items; self.selected = selected
    }

    static func readAll(_ f: Fields) throws -> [InputMenu] {
        guard let given = f.optionalValue("menus"), given != .null else { return [] }
        guard case .array(let raw) = given else { throw f.bad("menus", "an array") }
        if raw.count > PluginLimits.maxInputMenus { throw RPCError(.limitExceeded, "menus: at most \(PluginLimits.maxInputMenus)") }
        var menus: [InputMenu] = []
        for one in raw {
            let m = try Fields(one)
            let id = try m.string("id", nonEmpty: true)
            if menus.contains(where: { $0.id == id }) { throw f.bad("menus", "menus with different ids") }
            let items = try m.array("items")
            if items.isEmpty { throw m.bad("items", "a non-empty array") }
            if items.count > PluginLimits.maxChooseItems { throw RPCError(.limitExceeded, "items: at most \(PluginLimits.maxChooseItems)") }
            // `exactly`: a plugin can send 1e300, which would be a crash.
            guard let selected = Int(exactly: try m.optionalNumber("selected") ?? 0), items.indices.contains(selected) else { throw m.bad("selected", "the index of an item") }
            menus.append(InputMenu(id: id, title: try m.string("title"), items: try items.map { item in
                let i = try Fields(item)
                return ChooseItem(title: try i.string("title"), subtitle: try i.optionalString("subtitle"), value: try i.value("value"))
            }, selected: selected))
        }
        return menus
    }
}

/// What the user typed, and the item picked in each menu, in their order.
public struct InputAnswer: Equatable, Sendable {
    public var text: String
    public var picked: [Int]
    public init(text: String, picked: [Int] = []) { self.text = text; self.picked = picked }

    /// The text alone when there were no menus, as before there could be any.
    public func json(for menus: [InputMenu]) -> JSONValue {
        if menus.isEmpty { return .string(text) }
        var values: [String: JSONValue] = [:]
        for (index, menu) in menus.enumerated() {
            let item = picked.indices.contains(index) && menu.items.indices.contains(picked[index]) ? picked[index] : menu.selected
            values[menu.id] = menu.items[item].value
        }
        return ["text": .string(text), "menus": .object(values)]
    }
}

public struct AIRequest: Equatable, Sendable {
    public enum Model: Equatable, Sendable {
        case `default`
        case specific(provider: String, model: String)
    }
    public struct Message: Equatable, Sendable {
        public enum Role: String, Sendable { case user, assistant }
        public var role: Role
        public var content: String
        public init(role: Role, content: String) { self.role = role; self.content = content }
    }
    public var system: String?
    /// Either one text, or a conversation.
    public var messages: [Message]
    public var model: Model
    public init(system: String?, messages: [Message], model: Model) {
        self.system = system; self.messages = messages; self.model = model
    }

    /// `{system?, text | messages, model?}`: exactly one of `text` and
    /// `messages`; a conversation is user/assistant turns ending with the user;
    /// `model` is absent, "default", or `{provider, model}`.
    static func read(_ f: Fields) throws -> AIRequest {
        let system = try f.optionalString("system")
        let text = try f.optionalString("text")
        let list = try f.optionalArray("messages")
        var messages: [Message]
        switch (text, list) {
        case (let text?, nil):
            messages = [Message(role: .user, content: text)]
        case (nil, let list?):
            messages = try list.map { item in
                let m = try Fields(item)
                guard let role = Message.Role(rawValue: try m.string("role")) else { throw m.bad("role", "user or assistant") }
                return Message(role: role, content: try m.string("content"))
            }
            guard messages.last?.role == .user else { throw f.bad("messages", "a non-empty list ending with a user message") }
        default:
            throw f.bad("text or messages", "given, but not both")
        }
        var model = Model.default
        switch f.optionalValue("model") {
        case nil, "default"?: break
        case .object(let o)?:
            let m = Fields(object: o)
            model = .specific(provider: try m.string("provider", nonEmpty: true), model: try m.string("model", nonEmpty: true))
        default:
            throw f.bad("model", "\"default\" or {provider, model}")
        }
        return AIRequest(system: system, messages: messages, model: model)
    }
}

public enum LogLevel: String, Sendable, CaseIterable { case debug, info, warn, error }

/// `ai.delta` notification from QDuo to the plugin: `text` is the NEW part only.
/// `reset` is true when the model rewrote what it had sent so far: the plugin
/// throws away the earlier deltas and starts again from `text`. Written only when
/// true.
public struct AIDelta: Equatable, Sendable {
    public var request: RPCID
    public var text: String
    public var reset: Bool
    public init(request: RPCID, text: String, reset: Bool = false) {
        self.request = request; self.text = text; self.reset = reset
    }
    public var json: JSONValue {
        var o: [String: JSONValue] = ["request": request.json, "text": .string(text)]
        if reset { o["reset"] = true }
        return .object(o)
    }

    public static func parse(_ params: JSONValue?) -> Result<AIDelta, RPCError> {
        reading {
            let f = try Fields(params)
            guard let request = RPCID(json: try f.value("request")) else { throw f.bad("request", "an id") }
            return AIDelta(request: request, text: try f.string("text"), reset: try f.optionalBool("reset") ?? false)
        }
    }
}

/// Turns the cumulative text `LLMService.stream` reports into the increments
/// `ai.delta` carries. The prefix is compared by UNICODE SCALARS, not characters:
/// streamed text routinely extends the last character (a skin-tone modifier after
/// an emoji, a Thai vowel sign, a combining accent, "\r" then "\n"), and that is
/// a continuation, not a rewrite. Only when the scalars themselves disagree (a
/// provider rewrote its output) is the whole new text sent with `restarted`.
public struct DeltaTracker: Sendable {
    private var previous = ""

    public init() {}

    /// A prefix in UTF-8 bytes is the same as a prefix in scalars: the earlier
    /// text ends on a scalar boundary, so the rest decodes cleanly.
    public mutating func delta(forCumulative text: String) -> (delta: String, restarted: Bool) {
        defer { previous = text }
        guard text.utf8.starts(with: previous.utf8) else { return (text, true) }
        return (String(decoding: text.utf8.dropFirst(previous.utf8.count), as: UTF8.self), false)
    }
}
