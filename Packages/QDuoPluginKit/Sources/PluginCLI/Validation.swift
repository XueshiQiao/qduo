import Foundation
import PluginModel
import PluginProtocol
import PluginStore
import PluginSupervisor
import PluginJSRuntime
import Conditions

/// The checks `plugin validate` and `plugin run` make on a folder: the
/// manifest, the files it points at, conditions.js, the icons and — for JS
/// plugins — that main.js exports what the manifest lists (asked from a real
/// QDuoPluginHost, or from `JSExportInspector` inside an agent's sandbox).
struct FolderCheck {
    var manifest: PluginManifest?
    var issues: [ValidationIssue] = []
    var mainSource: String?
    var exports: InitializeResult?
    /// QDuoPluginHost could not be started: an environment problem, not the plugin's.
    var hostUnavailable = false

    static func run(folder: String, environment env: RunEnvironment) -> FolderCheck {
        var check = FolderCheck()
        func full(_ relative: String) -> String { (folder as NSString).appendingPathComponent(relative) }
        guard let data = try? env.fileSystemRead(full(PluginManifest.fileName)) else {
            check.issues.append(ValidationIssue(.error, "", .manifestNotFound))
            return check
        }
        var version = SemanticVersion("0.0.0")!
        if let running = SemanticVersion(env.qduoVersion) { version = running }
        let reader = ManifestReader(qduoVersion: version, ownURLSchemes: env.ownURLSchemes)
        let outcome = reader.read(data)
        check.issues = outcome.issues
        guard let manifest = outcome.manifest else {
            // Still report missing files, so one round fixes everything.
            for file in FolderCheck.rawReferencedFiles(data) where (try? env.fileSystemRead(full(file))) == nil {
                check.issues.append(ValidationIssue(.error, "", .fileMissing, [file]))
            }
            return check
        }
        check.manifest = manifest

        var files: [String: Data] = [:]
        for file in manifest.referencedFiles {
            let resolved = env.resolve(full(file))
            if resolved != folder && !resolved.hasPrefix(folder + "/") {
                check.issues.append(ValidationIssue(.error, "", .pathOutsidePlugin, [file]))
            } else if let bytes = try? env.fileSystemRead(full(file)) {
                files[file] = bytes
            } else {
                check.issues.append(ValidationIssue(.error, "", .fileMissing, [file]))
            }
        }
        guard !check.issues.hasErrors else { return check }

        for action in manifest.actions {
            if case .file(let icon) = action.icon, let problem = PackageFiles.iconProblem(files[ManifestPath.normalized(icon)]!) {
                check.issues.append(ValidationIssue(.error, "", .iconInvalid, [icon, problem]))
            }
        }
        if case .process(_, let requires) = manifest.runtime {
            for (i, tool) in requires.enumerated() where LoginShellPath.find(tool, on: env.toolPath, isExecutable: env.isExecutable) == nil {
                check.issues.append(ValidationIssue(.error, "requires[\(i)]", .toolNotFound, [tool]))
            }
        }
        check.checkConditions(manifest, files: files, limiter: env.limiter)
        if case .js(let main) = manifest.runtime {
            check.checkExports(manifest, source: files[ManifestPath.normalized(main)]!, path: main, environment: env)
        }
        return check
    }

    /// The files a manifest that did not pass its checks points at: the safe
    /// relative paths among main, command[0], conditions and icon files.
    static func rawReferencedFiles(_ data: Data) -> [String] {
        guard case .object(let o)? = try? JSONValue.parse(data) else { return [] }
        var paths = [o["main"]?.stringValue, o["command"]?.arrayValue?.first?.stringValue, o["conditions"]?.stringValue]
        for action in o["actions"]?.arrayValue ?? [] {
            if let icon = action.objectValue?["icon"]?.stringValue, !icon.hasPrefix("symbol:") { paths.append(icon) }
        }
        return paths.compactMap { $0 }.filter(ManifestPath.isSafeRelative).map(ManifestPath.normalized)
    }

    /// conditions.js loads and every `js` leaf names one of its functions.
    private mutating func checkConditions(_ manifest: PluginManifest, files: [String: Data], limiter: ExecutionLimiter) {
        var known: Set<String> = []
        if let path = manifest.conditionsFile {
            let bytes = files[ManifestPath.normalized(path)]!
            if bytes.count > PluginLimits.maxConditionsFileBytes {
                issues.append(ValidationIssue(.error, "", .fileTooLarge, [path, String(PluginLimits.maxConditionsFileBytes)]))
                return
            }
            let (names, found) = JSExportInspector.conditionFunctions(source: String(decoding: bytes, as: UTF8.self), path: path, limiter: limiter)
            issues += found
            known = Set(names)
        }
        let parser = ConditionParser(allowJS: true, knownJSFunctions: known)
        for (i, action) in manifest.actions.enumerated() {
            if let when = action.when { issues += parser.parse(when, path: "actions[\(i)].when").1 }
            if let rule = action.suggest?.objectValue?["rule"] {
                issues += ConditionParser(allowJS: false).parse(rule, path: "actions[\(i)].suggest.rule").1
            }
            if let takes = action.takes { issues += TakenPart.parse(takes, path: "actions[\(i)].takes").1 }
        }
    }

    private mutating func checkExports(_ manifest: PluginManifest, source bytes: Data, path: String, environment env: RunEnvironment) {
        guard let source = String(data: bytes, encoding: .utf8) else {
            return issues.append(ValidationIssue(.error, path, .scriptError, ["\(path) is not UTF-8 text"]))
        }
        mainSource = source
        let actions: [String], translators: [String]
        if env.sandboxed {
            let report = JSExportInspector.inspect(source: source, path: path, limiter: env.limiter)
            issues += report.issues
            guard !report.issues.hasErrors else { return }
            (actions, translators) = (report.actions, report.translators)
        } else {
            switch ExportProbe.run(manifest: manifest, source: source, environment: env) {
            case .failure(.hostDidNotStart(let why)):
                hostUnavailable = true
                return issues.append(ValidationIssue(.error, "", .scriptError, ["QDuoPluginHost could not start (\(why)); nothing was checked"]))
            case .failure(.loadFailed(let message)):
                return issues.append(ValidationIssue(.error, path, .scriptError, [message]))
            case .success(let result):
                exports = result
                if !result.loadWarnings.isEmpty { issues.append(ValidationIssue(.warning, path, .topLevelCapabilityUse)) }
                (actions, translators) = (result.actions, result.translators)
            }
        }
        for (i, action) in manifest.actions.enumerated() where !actions.contains(action.id) {
            issues.append(ValidationIssue(.error, "actions[\(i)]", .exportMissing, ["action", action.id]))
        }
        for (i, translator) in manifest.translators.enumerated() where !translators.contains(translator.id) {
            issues.append(ValidationIssue(.error, "services.translators[\(i)]", .exportMissing, ["translator", translator.id]))
        }
    }
}

/// Starts a QDuoPluginHost, sends `initialize` with main.js and reads the
/// exports it reports; then lets the host go.
enum ExportProbe {
    enum Failure: Error, Equatable {
        case hostDidNotStart(String)
        case loadFailed(String)
    }

    static let timeout: TimeInterval = 10

    final class Sink: ProcessEvents {
        var framer = LineFramer()
        var reply: Result<InitializeResult, Failure>?
        func processWroteStdout(_ data: Data) {
            for piece in framer.append(data) {
                guard case .line(let line) = piece, case .message(let message) = RPCMessage.decode(line) else { continue }
                switch message {
                case .response(.number(1), let result):
                    reply = InitializeResult.parse(result).mapError { .loadFailed($0.message) }
                case .error(.number(1)?, let error):
                    reply = .failure(.loadFailed(error.message))
                default: break
                }
            }
        }
        func processWroteStderr(_ data: Data) {}
        func processClosedStdout() {}
        func processExited(_ status: ExitStatus) {
            if reply == nil { reply = .failure(.loadFailed("the host ended before answering (\(status))")) }
        }
    }

    static func run(manifest: PluginManifest, source: String, environment env: RunEnvironment) -> Result<InitializeResult, Failure> {
        let sink = Sink()
        let process: RunningProcess
        do {
            process = try env.launcher.launch(LaunchSpec(executable: env.hostExecutable, arguments: [], environment: [:],
                                                         workingDirectory: "/"), events: sink)
        } catch {
            return .failure(.hostDidNotStart("\(error)"))
        }
        let params = InitializeParams(apiVersion: PluginManifest.supportedAPIVersions.upperBound, qduoVersion: env.qduoVersion,
                                      locale: env.locale, pluginID: manifest.id, pluginVersion: manifest.version.description,
                                      grants: .none, preferences: [:], source: source)
        _ = process.enqueueWrite(RPCMessage.request(id: .number(1), method: Method.initialize, params: params.json).encodedLine())
        let answered = env.loop.run(until: { sink.reply != nil }, timeout: timeout)
        process.closeStdin()
        process.send(.kill)
        return answered ? sink.reply! : .failure(.loadFailed("main.js did not finish loading within \(Int(timeout)) s"))
    }
}
