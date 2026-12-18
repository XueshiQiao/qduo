import Foundation
import PluginModel

/// JSON-RPC 2.0, one message per line (docs/plugin-system.html, section 8).

public enum RPCID: Hashable, Sendable, CustomStringConvertible {
    case number(Int)
    case string(String)

    public var json: JSONValue {
        switch self {
        case .number(let n): return .number(Double(n))
        case .string(let s): return .string(s)
        }
    }

    public var description: String {
        switch self {
        case .number(let n): return String(n)
        case .string(let s): return "\"\(s)\""
        }
    }

    /// An id read from a message: an integer or a string. Nil for anything else.
    init?(json: JSONValue) {
        switch json {
        case .string(let s): self = .string(s)
        default:
            guard let n = json.intValue else { return nil }
            self = .number(n)
        }
    }
}

public struct RPCError: Error, Equatable, Sendable {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public init(_ code: PluginErrorCode, _ message: String) {
        self.init(code: code.rawValue, message: message)
    }

    public static func parseError(_ m: String) -> RPCError { RPCError(code: -32700, message: m) }
    public static func invalidRequest(_ m: String) -> RPCError { RPCError(code: -32600, message: m) }
    public static func methodNotFound(_ method: String) -> RPCError { RPCError(code: -32601, message: "method not found: \(method)") }
    public static func invalidParams(_ m: String) -> RPCError { RPCError(code: -32602, message: m) }
    public static func internalError(_ m: String) -> RPCError { RPCError(code: -32603, message: m) }

    /// The QDuo-specific code, if this is one.
    public var pluginCode: PluginErrorCode? { PluginErrorCode(rawValue: code) }
}

public enum RPCMessage: Equatable, Sendable {
    case request(id: RPCID, method: String, params: JSONValue?)
    case notification(method: String, params: JSONValue?)
    case response(id: RPCID, result: JSONValue)
    /// `id` is nil only when the request it answers could not be read at all.
    case error(id: RPCID?, RPCError)

    /// The message as one line of JSON followed by `\n`. `params` must be an
    /// object or absent (QDuo never sends positional params).
    public func encodedLine() -> Data {
        var o: [String: JSONValue] = ["jsonrpc": "2.0"]
        switch self {
        case .request(let id, let method, let params):
            o["id"] = id.json
            o["method"] = .string(method)
            if let params { o["params"] = params }
        case .notification(let method, let params):
            o["method"] = .string(method)
            if let params { o["params"] = params }
        case .response(let id, let result):
            o["id"] = id.json
            o["result"] = result
        case .error(let id, let error):
            o["id"] = id?.json ?? .null
            var e: [String: JSONValue] = ["code": .number(Double(error.code)), "message": .string(error.message)]
            if let data = error.data { e["data"] = data }
            o["error"] = .object(e)
        }
        var data = JSONValue.object(o).serialized()
        data.append(0x0A)
        return data
    }

    /// Read one line (without its `\n`; a trailing `\r` is ignored). `params`
    /// may be an object, an array (positional, refused later by
    /// `PluginRequest.parse`) or `null` (kept as `.null`); a scalar is invalid.
    public static func decode(_ line: Data) -> LineContent {
        var bytes = line
        if bytes.last == 0x0D { bytes.removeLast() }
        guard let text = String(data: bytes, encoding: .utf8) else { return .notUTF8 }
        guard let value = try? JSONValue.parse(bytes) else { return .notJSON(text) }
        guard case .object(let o) = value else { return .invalid(reason: "not an object (batches are not supported)") }
        guard o["jsonrpc"] == "2.0" else { return .invalid(reason: "jsonrpc must be \"2.0\"") }

        var id: RPCID?
        let idIsNull = o["id"] == .null
        if let raw = o["id"], !idIsNull {
            guard let parsed = RPCID(json: raw) else { return .invalid(reason: "id must be an integer or a string") }
            id = parsed
        }

        if let method = o["method"] {
            guard case .string(let name) = method else { return .invalid(reason: "method must be a string") }
            guard o["result"] == nil, o["error"] == nil else { return .invalid(reason: "a request cannot carry result or error") }
            let params = o["params"]
            switch params {
            case nil, .object?, .array?, .null?: break
            default: return .invalid(reason: "params must be an object or an array")
            }
            if idIsNull { return .invalid(reason: "a request id cannot be null") }
            if let id { return .message(.request(id: id, method: name, params: params)) }
            return .message(.notification(method: name, params: params))
        }

        switch (o["result"], o["error"]) {
        case (let result?, nil):
            guard let id else { return .invalid(reason: "a response needs an id") }
            return .message(.response(id: id, result: result))
        case (nil, let error?):
            guard case .object(let e) = error, let code = e["code"]?.intValue, case .string(let message)? = e["message"] else {
                return .invalid(reason: "error must be an object with an integer code and a message")
            }
            if id == nil && !idIsNull { return .invalid(reason: "an error response needs an id (null when unknown)") }
            return .message(.error(id: id, RPCError(code: code, message: message, data: e["data"])))
        case (nil, nil):
            return .invalid(reason: "neither a request nor a response")
        case (_?, _?):
            return .invalid(reason: "a response cannot carry both result and error")
        }
    }
}

/// What one line of a plugin's standard output turned out to be.
public enum LineContent: Equatable, Sendable {
    case message(RPCMessage)
    /// Valid UTF-8 that is not JSON at all: something the plugin (or a library
    /// it uses) printed. Logged, not an error.
    case notJSON(String)
    /// JSON, but not a valid JSON-RPC 2.0 message (wrong `jsonrpc`, `id` of the
    /// wrong type, both `result` and `error`, `params` that is a scalar…).
    case invalid(reason: String)
    /// Not UTF-8. The plugin process is ended (docs section 11).
    case notUTF8
}

/// Splits a byte stream into lines.
///
/// Lines end at `\n`; a `\r` before it is dropped; empty lines are skipped. A
/// line longer than `maxLineBytes` (counted before its newline arrives) is an
/// overflow: the framer stops producing lines, because the stream can no longer
/// be trusted (the plugin is ended, docs section 11).
public struct LineFramer: Sendable {
    public enum Output: Equatable, Sendable {
        case line(Data)
        case overflow
    }

    private let maxLineBytes: Int
    private var buffer = Data()
    private var overflowed = false

    public init(maxLineBytes: Int = PluginLimits.maxMessageBytes) {
        self.maxLineBytes = maxLineBytes
    }

    public mutating func append(_ chunk: Data) -> [Output] {
        guard !overflowed else { return [] }
        var outputs: [Output] = []
        var start = chunk.startIndex
        while let newline = chunk[start...].firstIndex(of: 0x0A) {
            let piece = chunk[start..<newline]
            guard buffer.count + piece.count <= maxLineBytes else { return outputs + [overflow()] }
            var line = buffer + piece
            buffer = Data()
            if line.last == 0x0D { line.removeLast() }
            if !line.isEmpty { outputs.append(.line(Data(line))) }
            start = chunk.index(after: newline)
        }
        let rest = chunk[start...]
        guard buffer.count + rest.count <= maxLineBytes else { return outputs + [overflow()] }
        buffer.append(contentsOf: rest)
        return outputs
    }

    private mutating func overflow() -> Output {
        overflowed = true
        buffer = Data()
        return .overflow
    }

    /// End of stream: whatever was buffered without a newline. Nil if nothing.
    public mutating func finish() -> Data? {
        defer { buffer = Data() }
        return buffer.isEmpty ? nil : Data(buffer)
    }

    /// Bytes waiting for a newline.
    public var bufferedByteCount: Int { buffer.count }
}

/// Request ids this side allocated and is waiting on.
public struct PendingRequests: Sendable {
    public enum Resolution: Equatable, Sendable {
        /// A reply to a request we sent; returns the method it was for.
        case matched(method: String)
        /// No request with this id is waiting (never sent, or already answered).
        case unknown
    }

    private var nextID = 1
    private var waiting: [Int: String] = [:]

    public init() {}

    /// A fresh id (1, 2, 3…) recorded as waiting for `method`.
    public mutating func register(method: String) -> RPCID {
        let id = nextID
        nextID += 1
        waiting[id] = method
        return .number(id)
    }

    /// A reply arrived for `id`.
    public mutating func resolve(_ id: RPCID) -> Resolution {
        guard case .number(let n) = id, let method = waiting.removeValue(forKey: n) else { return .unknown }
        return .matched(method: method)
    }

    /// Stop waiting for `id` without a reply (timed out, cancelled). True if it
    /// was waiting.
    @discardableResult
    public mutating func abandon(_ id: RPCID) -> Bool {
        resolve(id) != .unknown
    }

    /// The process is gone: every waiting id, with its method, oldest first.
    public mutating func drain() -> [(RPCID, String)] {
        defer { waiting = [:] }
        return waiting.keys.sorted().map { (.number($0), waiting[$0]!) }
    }

    public var count: Int { waiting.count }
}
