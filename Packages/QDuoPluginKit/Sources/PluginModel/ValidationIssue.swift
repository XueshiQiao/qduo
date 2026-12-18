/// One problem found while checking a manifest, a condition tree or a package.
///
/// Checks never stop at the first problem: an AI author fixes everything in one
/// round only if it sees everything in one round. `path` says where, in the same
/// form a person would point at it ("actions[2].when.all[0].regex"); `code` says
/// what, as a stable identifier the app and the CLI turn into text (`message` is
/// the English fallback, used by `--json` output and logs).
public struct ValidationIssue: Equatable, Sendable, CustomStringConvertible {
    public enum Severity: String, Sendable { case error, warning }

    public var severity: Severity
    /// Where: "" for the document itself, otherwise a dotted path with array
    /// indexes, e.g. `actions[0].id`.
    public var path: String
    public var code: IssueCode
    /// Values the message needs (the offending value, the allowed range…).
    public var arguments: [String]

    public init(_ severity: Severity, _ path: String, _ code: IssueCode, _ arguments: [String] = []) {
        self.severity = severity
        self.path = path
        self.code = code
        self.arguments = arguments
    }

    /// English text for the CLI and logs, including the path.
    public var message: String {
        let text = code.text(arguments)
        return path.isEmpty ? text : "\(path): \(text)"
    }
    public var description: String { message }
}

/// Every kind of problem the checks can report. Raw values are stable: they
/// appear in `cli plugin validate --json` output that agents parse.
public enum IssueCode: String, Sendable, CaseIterable {
    // Documents
    case notUTF8 = "not-utf8"
    case invalidJSON = "invalid-json"
    case wrongType = "wrong-type"                 // args: expected type, found type
    case missingField = "missing-field"
    case unknownField = "unknown-field"           // warning
    case emptyValue = "empty-value"

    // Identity
    case invalidPluginID = "invalid-plugin-id"     // args: id, reason
    case reservedPluginID = "reserved-plugin-id"   // args: id, reserved prefix
    case invalidVersion = "invalid-version"        // args: text
    case unsupportedAPIVersion = "unsupported-api-version" // args: found, supported
    case requiresNewerQDuo = "requires-newer-qduo" // args: needed, running

    // Files and paths
    case pathOutsidePlugin = "path-outside-plugin" // args: path
    case reservedFileName = "reserved-file-name"   // args: name
    case fileMissing = "file-missing"              // args: path
    case notExecutable = "not-executable"          // args: path
    case moduleSyntax = "module-syntax"            // main.js uses import/export
    case topLevelCapabilityUse = "top-level-capability-use" // warning: fetch/timer at load time
    case exportMissing = "export-missing"          // args: kind, id
    case iconInvalid = "icon-invalid"              // args: path, reason
    case toolNotFound = "tool-not-found"           // args: tool name
    case fileTooLarge = "file-too-large"           // args: path, limit
    case scriptError = "script-error"              // args: the JavaScript error message

    // Runtime choice
    case invalidRuntime = "invalid-runtime"
    case runtimeFieldMismatch = "runtime-field-mismatch" // main with process, command with js
    case nothingProvided = "nothing-provided"      // no actions and no translators

    // Identifiers inside the manifest
    case invalidIdentifier = "invalid-identifier"  // args: value
    case duplicateIdentifier = "duplicate-identifier" // args: value

    // Permissions
    case invalidHostPattern = "invalid-host-pattern"     // args: pattern, suggestion
    case invalidURLScheme = "invalid-url-scheme"         // args: scheme
    case forbiddenURLScheme = "forbidden-url-scheme"     // args: scheme
    case invalidClipboardAccess = "invalid-clipboard-access"
    case invalidContextField = "invalid-context-field"   // args: field

    // Preferences
    case invalidPreferenceType = "invalid-preference-type"
    case choiceWithoutValues = "choice-without-values"
    case defaultNotInChoices = "default-not-in-choices"
    case secretWithDefault = "secret-with-default"
    case defaultWrongType = "default-wrong-type"

    // Actions and services
    case timeoutOutOfRange = "timeout-out-of-range"      // args: value, min, max
    case invalidLanguageCode = "invalid-language-code"   // args: code

    // Conditions
    case invalidCondition = "invalid-condition"          // args: reason
    case invalidRegex = "invalid-regex"                  // args: pattern
    case jsConditionNotAllowed = "js-condition-not-allowed" // js leaf on an ordinary action
    case jsConditionUnknownFunction = "js-condition-unknown-function" // args: name
    case asyncCondition = "async-condition"              // warning; args: name (returns a Promise, always "unknown")

    // Packages
    case archiveInvalid = "archive-invalid"              // args: reason
    case archiveUnsupported = "archive-unsupported"      // args: feature (encryption, zip64…)
    case archiveTooLarge = "archive-too-large"           // args: limit
    case archiveTooManyFiles = "archive-too-many-files"  // args: limit
    case archiveUnsafePath = "archive-unsafe-path"       // args: path
    case archiveSymlink = "archive-symlink"              // args: path
    case archiveCaseCollision = "archive-case-collision" // args: path, other
    case manifestNotFound = "manifest-not-found"
}

extension IssueCode {
    /// The English sentence for this code. Missing arguments read as "?".
    public func text(_ arguments: [String]) -> String {
        func a(_ i: Int) -> String { i < arguments.count ? arguments[i] : "?" }
        switch self {
        case .notUTF8: return "the file is not UTF-8 text"
        case .invalidJSON: return arguments.isEmpty ? "not valid JSON" : "not valid JSON (near byte \(a(0)))"
        case .wrongType: return "expected \(a(0)), found \(a(1))"
        case .missingField: return "required field is missing"
        case .unknownField: return "unknown field \"\(a(0))\" (misspelled?); it is ignored"
        case .emptyValue: return "must not be empty"
        case .invalidPluginID: return "\"\(a(0))\" is not a valid plugin id (\(a(1))); use reverse-DNS like com.example.tool"
        case .reservedPluginID: return "\"\(a(0))\" uses the prefix \(a(1)), which is reserved for official plugins"
        case .invalidVersion: return "\"\(a(0))\" is not a semantic version like 1.2.0"
        case .unsupportedAPIVersion: return "apiVersion \(a(0)) is not supported; this QDuo supports \(a(1))"
        case .requiresNewerQDuo: return "needs QDuo \(a(0)) or newer; this is \(a(1))"
        case .pathOutsidePlugin: return "\"\(a(0))\" must be a relative path inside the plugin folder"
        case .reservedFileName: return "\"\(a(0))\" starts with _, which is reserved for QDuo"
        case .fileMissing: return "file \"\(a(0))\" does not exist"
        case .notExecutable: return "file \"\(a(0))\" is not executable (chmod +x, and start it with a #! line)"
        case .moduleSyntax: return "main.js must be a single CommonJS file: use module.exports, not import/export"
        case .topLevelCapabilityUse: return "fetch, timers and qduo calls only work during a call; move them into a function"
        case .exportMissing: return "main.js does not export a function for \(a(0)) \"\(a(1))\""
        case .iconInvalid: return "icon \"\(a(0))\" cannot be used (\(a(1)))"
        case .toolNotFound: return "command-line tool \"\(a(0))\" was not found on the plugin's PATH"
        case .fileTooLarge: return "file \"\(a(0))\" is larger than \(a(1)) bytes"
        case .scriptError: return "the code failed to load: \(a(0))"
        case .invalidRuntime: return "runtime must be \"js\" or \"process\", not \"\(a(0))\""
        case .runtimeFieldMismatch: return "this field is not used with runtime \"\(a(0))\""
        case .nothingProvided: return "the plugin provides no actions and no translators"
        case .invalidIdentifier: return "\"\(a(0))\" is not a valid identifier (letters, digits, _ and -, starting with a letter, at most 64)"
        case .duplicateIdentifier: return "\"\(a(0))\" is used twice"
        case .invalidHostPattern:
            let base = "\"\(a(0))\" is not a host name pattern"
            return arguments.count > 1 ? base + "; did you mean \"\(a(1))\"?" : base
        case .invalidURLScheme: return "\"\(a(0))\" is not a URL scheme; write only the scheme, like https"
        case .forbiddenURLScheme: return "plugins may not open \"\(a(0))\" links"
        case .invalidClipboardAccess: return "clipboard must be \"none\" or \"write\", not \"\(a(0))\""
        case .invalidContextField: return "\"\(a(0))\" is not a context field (richText, links, app, browser, paths, screenshot)"
        case .invalidPreferenceType: return "\"\(a(0))\" is not a preference type (string, text, number, boolean, choice, secret)"
        case .choiceWithoutValues: return "a choice preference needs a non-empty values list"
        case .defaultNotInChoices: return "default \"\(a(0))\" is not one of the values"
        case .secretWithDefault: return "a secret preference cannot have a default"
        case .defaultWrongType: return "default must be a \(a(0)), found \(a(1))"
        case .timeoutOutOfRange: return "\(a(0)) is outside the allowed range \(a(1))…\(a(2)) seconds"
        case .invalidLanguageCode: return "\"\(a(0))\" is not a language code like zh, en or zh-TW"
        case .invalidCondition: return "invalid condition: \(a(0))"
        case .invalidRegex: return "\"\(a(0))\" is not a valid regular expression"
        case .jsConditionNotAllowed: return "code conditions (js) are only available to plugin actions"
        case .jsConditionUnknownFunction: return "conditions file has no function \"\(a(0))\""
        case .asyncCondition: return "condition function \"\(a(0))\" returns a Promise, so its answer is always unknown; make it synchronous"
        case .archiveInvalid: return "the package is not a valid zip file (\(a(0)))"
        case .archiveUnsupported: return "the package uses \(a(0)), which is not supported"
        case .archiveTooLarge: return "the package is larger than \(a(0)) bytes"
        case .archiveTooManyFiles: return "the package has more than \(a(0)) files"
        case .archiveUnsafePath: return "the package contains an unsafe path \"\(a(0))\""
        case .archiveSymlink: return "the package contains a symbolic link \"\(a(0))\""
        case .archiveCaseCollision: return "\"\(a(0))\" and \"\(a(1))\" differ only in letter case"
        case .manifestNotFound: return "qduo-plugin.json was not found"
        }
    }
}

extension Array where Element == ValidationIssue {
    public var hasErrors: Bool { contains { $0.severity == .error } }
}
