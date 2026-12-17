import Foundation
import PluginModel

/// JSON-RPC 2.0, one message per line (docs/plugin-system.html, section 8).

public enum RPCID: Hashable, Sendable, CustomStringConvertible {
    case number(Int)
    case string(String)

    public var json: JSONValue { unimplemented() }
    public var description: String { unimplemented() }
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
    public func encodedLine() -> Data { unimplemented() }

    /// Read one line (without its `\n`; a trailing `\r` is ignored). `params`
    /// may be an object, an array (positional, refused later by
    /// `PluginRequest.parse`) or `null` (kept as `.null`); a scalar is invalid.
    public static func decode(_ line: Data) -> LineContent { unimplemented() }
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

    public init(maxLineBytes: Int = PluginLimits.maxMessageBytes) { unimplemented() }

    public mutating func append(_ chunk: Data) -> [Output] { unimplemented() }

    /// End of stream: whatever was buffered without a newline. Nil if nothing.
    public mutating func finish() -> Data? { unimplemented() }

    /// Bytes waiting for a newline.
    public var bufferedByteCount: Int { unimplemented() }
}

/// Request ids this side allocated and is waiting on.
public struct PendingRequests: Sendable {
    public enum Resolution: Equatable, Sendable {
        /// A reply to a request we sent; returns the method it was for.
        case matched(method: String)
        /// No request with this id is waiting (never sent, or already answered).
        case unknown
    }

    public init() {}

    /// A fresh id (1, 2, 3…) recorded as waiting for `method`.
    public mutating func register(method: String) -> RPCID { unimplemented() }

    /// A reply arrived for `id`.
    public mutating func resolve(_ id: RPCID) -> Resolution { unimplemented() }

    /// Stop waiting for `id` without a reply (timed out, cancelled). True if it
    /// was waiting.
    @discardableResult
    public mutating func abandon(_ id: RPCID) -> Bool { unimplemented() }

    /// The process is gone: every waiting id, with its method, oldest first.
    public mutating func drain() -> [(RPCID, String)] { unimplemented() }

    public var count: Int { unimplemented() }
}
