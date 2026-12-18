import PluginModel

/// Reads the fields of a message's `params` (or a reply's `result`), throwing an
/// `invalidParams` error that names the field. `null` counts as absent for
/// optional fields: a JS host sends `null` where the plugin passed `undefined`.
struct Fields {
    let object: [String: JSONValue]

    init(object: [String: JSONValue]) { self.object = object }

    /// `params` must be an object. With `allowAbsent`, a missing or `null`
    /// params reads as an empty object (methods without parameters).
    init(_ params: JSONValue?, allowAbsent: Bool = false) throws {
        switch params {
        case .object(let o)?:
            object = o
        case nil, .null?:
            guard allowAbsent else { throw RPCError.invalidParams("params must be an object") }
            object = [:]
        default:
            throw RPCError.invalidParams("params must be an object")
        }
    }

    func bad(_ key: String, _ expected: String) -> RPCError {
        RPCError.invalidParams("\(key) must be \(expected)")
    }

    /// A value that must be present; `null` is a value here.
    func value(_ key: String) throws -> JSONValue {
        guard let v = object[key] else { throw RPCError.invalidParams("\(key) is missing") }
        return v
    }

    func optionalValue(_ key: String) -> JSONValue? {
        object[key] == .null ? nil : object[key]
    }

    func string(_ key: String, nonEmpty: Bool = false) throws -> String {
        guard case .string(let s)? = object[key], !(nonEmpty && s.isEmpty) else {
            throw bad(key, nonEmpty ? "a non-empty string" : "a string")
        }
        return s
    }

    func optionalString(_ key: String) throws -> String? {
        guard let v = optionalValue(key) else { return nil }
        guard case .string(let s) = v else { throw bad(key, "a string") }
        return s
    }

    func optionalBool(_ key: String) throws -> Bool? {
        guard let v = optionalValue(key) else { return nil }
        guard case .bool(let b) = v else { throw bad(key, "a boolean") }
        return b
    }

    func optionalNumber(_ key: String) throws -> Double? {
        guard let v = optionalValue(key) else { return nil }
        guard case .number(let n) = v else { throw bad(key, "a number") }
        return n
    }

    func int(_ key: String) throws -> Int {
        guard let n = object[key]?.intValue else { throw bad(key, "an integer") }
        return n
    }

    func array(_ key: String) throws -> [JSONValue] {
        guard case .array(let a)? = object[key] else { throw bad(key, "an array") }
        return a
    }

    func optionalArray(_ key: String) throws -> [JSONValue]? {
        guard let v = optionalValue(key) else { return nil }
        guard case .array(let a) = v else { throw bad(key, "an array") }
        return a
    }

    func strings(_ key: String) throws -> [String] {
        try array(key).map { item in
            guard case .string(let s) = item else { throw bad(key, "an array of strings") }
            return s
        }
    }

    func optionalStrings(_ key: String) throws -> [String] {
        guard optionalValue(key) != nil else { return [] }
        return try strings(key)
    }

    func dictionary(_ key: String) throws -> [String: JSONValue] {
        guard case .object(let o)? = object[key] else { throw bad(key, "an object") }
        return o
    }

    func call() throws -> CallID {
        CallID(try string("call", nonEmpty: true))
    }

    func pluginID(_ key: String) throws -> PluginID {
        let text = try string(key, nonEmpty: true)
        guard case .success(let id) = PluginID.parse(text) else { throw bad(key, "a plugin id") }
        return id
    }
}

/// Runs a reader that throws `RPCError`, as a `Result`.
func reading<T>(_ body: () throws -> T) -> Result<T, RPCError> {
    do {
        return .success(try body())
    } catch {
        // Only RPCError is ever thrown by the readers in this module.
        return .failure(error as! RPCError)
    }
}
