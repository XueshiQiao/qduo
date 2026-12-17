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

    public var json: JSONValue { unimplemented() }
    /// The host side reads it back.
    public static func parse(_ params: JSONValue?) -> Result<InitializeParams, RPCError> { unimplemented() }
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

    public var json: JSONValue { unimplemented() }
    public static func parse(_ result: JSONValue) -> Result<InitializeResult, RPCError> { unimplemented() }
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

    public var json: JSONValue { unimplemented() }
    /// The host side reads it back; the context arrives as JSON.
    public static func parse(_ params: JSONValue?) -> Result<(call: CallID, action: String, context: JSONValue, data: JSONValue?), RPCError> {
        unimplemented()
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
    public var json: JSONValue { unimplemented() }
    public static func parse(_ params: JSONValue?) -> Result<TranslateParams, RPCError> { unimplemented() }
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
    public static func parse(_ value: JSONValue) -> Result<CallResult, Problem> { unimplemented() }
    public var json: JSONValue { unimplemented() }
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
    case uiInput(call: CallID, title: String?, placeholder: String?, multiline: Bool)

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
        unimplemented()
    }

    /// The call the message belongs to; nil for storage and log.
    public var call: CallID? { unimplemented() }

    /// True for the methods that are requests (need a reply); false for the
    /// notification-only ones (ui.append, ui.set, ui.progress, ui.addButton,
    /// ui.notify, log). A request-only method sent as a notification is logged
    /// and dropped; a notification-only method sent WITH an id is answered with
    /// `invalidRequest` and not carried out (the plugin is waiting for a reply
    /// that would otherwise never come).
    public var expectsReply: Bool { unimplemented() }

    /// The method name, for logs.
    public var method: String { unimplemented() }
}

public struct ChooseItem: Equatable, Sendable {
    public var title: String
    public var subtitle: String?
    public var value: JSONValue
    public init(title: String, subtitle: String?, value: JSONValue) {
        self.title = title; self.subtitle = subtitle; self.value = value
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
    public var json: JSONValue { unimplemented() }
    public static func parse(_ params: JSONValue?) -> Result<AIDelta, RPCError> { unimplemented() }
}

/// Turns the cumulative text `LLMService.stream` reports into the increments
/// `ai.delta` carries. The prefix is compared by UNICODE SCALARS, not characters:
/// streamed text routinely extends the last character (a skin-tone modifier after
/// an emoji, a Thai vowel sign, a combining accent, "\r" then "\n"), and that is
/// a continuation, not a rewrite. Only when the scalars themselves disagree (a
/// provider rewrote its output) is the whole new text sent with `restarted`.
public struct DeltaTracker: Sendable {
    public init() {}
    public mutating func delta(forCumulative text: String) -> (delta: String, restarted: Bool) { unimplemented() }
}
