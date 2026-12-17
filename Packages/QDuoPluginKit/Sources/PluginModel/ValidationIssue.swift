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
    public var message: String { unimplemented() }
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

extension Array where Element == ValidationIssue {
    public var hasErrors: Bool { contains { $0.severity == .error } }
}
