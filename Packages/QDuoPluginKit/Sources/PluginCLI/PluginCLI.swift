import Foundation
import PluginModel
import PluginStore
import PluginProtocol

/// What the commands that change QDuo need from the running app. The app
/// implements it on top of its existing CLI ↔ app channel (AgentIPC): the CLI only
/// relays, the app shows the dialog and does the work (docs section 13).
public protocol AppChannel: AnyObject {
    /// False when no QDuo is running (install refuses rather than writing files).
    var isAppRunning: Bool { get }
    func install(path: String) -> AppReply
    func startDevelopment(folder: String) -> AppReply
    func stopDevelopment(id: String) -> AppReply
    func restartDevelopment(id: String) -> AppReply
    func uninstall(id: String) -> AppReply
    func listPlugins() -> Result<[PluginListing], AppChannelError>
    /// The plugin's log file, read by the CLI itself.
    func logPath(id: String) -> String?
}

public enum AppReply: Equatable, Sendable {
    case done(String)
    case declined
    case failed(String)
    case unreachable
}

public enum AppChannelError: Error, Equatable, Sendable { case unreachable, failed(String) }

public struct PluginListing: Equatable, Sendable {
    public var id: String
    public var version: String
    public var mode: String
    /// "ready", "disabled", "files changed", "files missing", "needs confirmation"…
    public var state: String
    public init(id: String, version: String, mode: String, state: String) {
        self.id = id; self.version = version; self.mode = mode; self.state = state
    }
}

public struct CLIEnvironment {
    public var app: AppChannel
    public var run: RunEnvironment
    public var fileSystem: FileSystem
    public var reader: ManifestReader
    public var sandboxed: Bool
    public var currentDirectory: String
    /// For `--text -`.
    public var readStandardInput: () -> String
    public init(app: AppChannel, run: RunEnvironment, fileSystem: FileSystem, reader: ManifestReader,
                sandboxed: Bool, currentDirectory: String, readStandardInput: @escaping () -> String) {
        self.app = app; self.run = run; self.fileSystem = fileSystem; self.reader = reader
        self.sandboxed = sandboxed; self.currentDirectory = currentDirectory; self.readStandardInput = readStandardInput
    }
}

public enum PluginCLI {
    /// `arguments` are the words after `plugin`. Returns the exit code; output goes
    /// to `out` / `err` (JSON lines on `out` with `--json`). `run` and `validate`
    /// drive `RunEnvironment.loop` until they finish: the CLI is a short-lived
    /// process with no UI to protect. `validate` gets a JS plugin's exports from a
    /// real QDuoPluginHost (`initialize`) outside an agent's sandbox, and from
    /// `JSExportInspector` inside one; a host that cannot start is `.environment`.
    /// The app's AgentCLI must pass `--config` through to here (it parses it too).
    public static func execute(_ arguments: [String], environment: CLIEnvironment,
                               out: @escaping (String) -> Void, err: @escaping (String) -> Void) -> ExitCode {
        if arguments.isEmpty {
            out(usage + "\n")
            return .success
        }
        let parsed: ParsedCommand
        switch PluginCommand.parse(arguments) {
        case .failure(let e):
            err("plugin: \(e.message)\n\(usage)\n")
            return .usage
        case .success(let p): parsed = p
        }
        // Every piece of output is a line, ending with its newline.
        let line: (String) -> Void = { out($0.hasSuffix("\n") ? $0 : $0 + "\n") }
        let session = Session(env: environment, json: parsed.json, configPath: parsed.configPath, out: line,
                              err: { err($0.hasSuffix("\n") ? $0 : $0 + "\n") })
        if parsed.command.needsRunningApp {
            if environment.sandboxed {
                err("plugin: this command talks to the running QDuo, which an agent's sandbox does not allow; nothing was done. Run the same command again outside the sandbox (in Codex: request escalated permissions)\n")
                return .environment
            }
            if !environment.app.isAppRunning {
                err("plugin: QDuo is not running. Open QDuo first; plugins are only installed and changed by QDuo itself.\n")
                return .environment
            }
        }
        return session.perform(parsed.command)
    }

    /// The usage text (also checked by the skill test: every command must be
    /// documented in skill/references/plugins.md).
    public static var usage: String {
        """
        usage: <QDuo> cli plugin <command> [--json] [--config <path>]

          new <id> [--runtime js|process] [--typescript] [--dir <folder>]
                                    write a new plugin from a template
          validate <folder>         check the manifest, the files and the exports
          run <folder> <action> --text <text|->
              [--context <json>] [--data <json>] [--choose <index>]… [--input <text>]…
              [--pick <menu>=<index>]…
              [--ai-reply <text>]… | [--ai-live]  [--fake-secret <id=value>]… [--timeout <s>]
          run <folder> --translate <id> --to <lang> [--from <lang>] --text <text>
          run <folder> <action> --when --text <text>
                                    run the plugin as QDuo would, printing every message
          install <folder|file.qduoplugin>
                                    ask QDuo to install it (QDuo shows a confirmation)
          dev <folder> | dev --stop <id> | dev --restart <id>
                                    use a folder in QDuo while you work on it
          list                      installed plugins and their state
          logs <id> [--follow]      the plugin's log
          uninstall <id>            ask QDuo to remove it
          pack <folder> [--output <file>]
                                    make a .qduoplugin file

        exit codes: 0 ok, 1 the plugin failed, 2 checks failed, 3 usage, 4 environment, 5 declined in QDuo
        """
    }

    /// Every subcommand name, for that check.
    public static let commandNames = ["new", "validate", "run", "install", "dev", "list", "logs", "uninstall", "pack"]
}

/// One command's run: the environment, the output and the options that apply
/// to every command.
struct Session {
    let env: CLIEnvironment
    let json: Bool
    let configPath: String?
    let out: (String) -> Void
    let err: (String) -> Void

    /// A path from the command line: `~` expanded, relative to the current folder.
    func absolute(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        return expanded.hasPrefix("/") ? expanded : (env.currentDirectory as NSString).appendingPathComponent(expanded)
    }

    func perform(_ command: PluginCommand) -> ExitCode {
        switch command {
        case .new(let id, let runtime, let typescript, let directory): return new(id, runtime, typescript, directory)
        case .validate(let folder): return validate(absolute(folder))
        case .run(var options):
            options.folder = absolute(options.folder)
            if options.text == "-" { options.text = env.readStandardInput() }
            return run(options)
        case .install(let path): return relay(env.app.install(path: absolute(path)))
        case .dev(let folder): return relay(env.app.startDevelopment(folder: absolute(folder)))
        case .devStop(let id): return relay(env.app.stopDevelopment(id: id))
        case .devRestart(let id): return relay(env.app.restartDevelopment(id: id))
        case .uninstall(let id): return relay(env.app.uninstall(id: id))
        case .list: return list()
        case .logs(let id, let follow): return logs(id, follow: follow)
        case .pack(let folder, let output): return pack(absolute(folder), output.map(absolute))
        }
    }

    // MARK: Commands

    private func new(_ text: String, _ runtime: PluginCommand.NewRuntime, _ typescript: Bool, _ directory: String?) -> ExitCode {
        guard case .success(let id) = PluginID.parse(text) else {
            err("plugin new: \"\(text)\" is not a plugin id; use reverse-DNS like com.example.tool")
            return .usage
        }
        let folder = absolute(directory ?? id.rawValue)
        if let entries = try? env.fileSystem.entries(in: folder), !entries.isEmpty {
            err("plugin new: \(folder) is not empty")
            return .usage
        }
        do {
            for (path, file) in Templates.files(id: id, runtime: runtime, typescript: typescript).sorted(by: { $0.key < $1.key }) {
                let target = (folder as NSString).appendingPathComponent(path)
                try env.fileSystem.createDirectory((target as NSString).deletingLastPathComponent)
                try env.fileSystem.write(Data(file.content.utf8), to: target)
                if file.executable { try env.fileSystem.setPermissions(target, posix: 0o755) }
            }
        } catch {
            err("plugin new: \(error)")
            return .environment
        }
        out(json ? String(decoding: JSONValue.object(["created": .string(folder)]).serialized(), as: UTF8.self) : "created \(folder)")
        return .success
    }

    private func validate(_ folder: String) -> ExitCode {
        let check = FolderCheck.run(folder: env.run.resolve(folder), environment: env.run)
        report(check.issues, manifest: check.manifest, exports: check.exports)
        if check.hostUnavailable { return .environment }
        return check.issues.hasErrors ? .validationFailed : .success
    }

    private func report(_ issues: [ValidationIssue], manifest: PluginManifest?, exports: InitializeResult?) {
        guard json else {
            for issue in issues { out("\(issue.severity.rawValue): \(issue.message)") }
            if !issues.hasErrors, let manifest { out("ok: \(manifest.id) \(manifest.version)") }
            return
        }
        var o: [String: JSONValue] = [
            "ok": .bool(!issues.hasErrors),
            "issues": .array(issues.map { issue in
                ["severity": .string(issue.severity.rawValue), "path": .string(issue.path), "code": .string(issue.code.rawValue),
                 "arguments": .array(issue.arguments.map(JSONValue.string)), "message": .string(issue.message)]
            }),
        ]
        if let manifest { o["plugin"] = ["id": .string(manifest.id.rawValue), "version": .string(manifest.version.description)] }
        out(String(decoding: JSONValue.object(o).serialized(), as: UTF8.self))
    }

    private func run(_ options: RunOptions) -> ExitCode {
        let (code, transcript) = RunHarness(environment: env.run).run(options, configPath: configPath)
        for event in transcript { out(json ? String(decoding: event.json.serialized(), as: UTF8.self) : event.text()) }
        if code == .environment || code == .validationFailed, case .note(let why)? = transcript.last { err("plugin run: \(why)") }
        return code
    }

    private func relay(_ reply: AppReply) -> ExitCode {
        switch reply {
        case .done(let message):
            out(message)
            return .success
        case .declined:
            err("plugin: declined in QDuo")
            return .userDeclined
        case .failed(let message):
            err("plugin: \(message)")
            return .validationFailed
        case .unreachable:
            err("plugin: QDuo did not answer")
            return .environment
        }
    }

    private func list() -> ExitCode {
        guard case .success(let plugins) = env.app.listPlugins() else {
            err("plugin list: QDuo did not answer")
            return .environment
        }
        if json {
            out(String(decoding: JSONValue.array(plugins.map {
                ["id": .string($0.id), "version": .string($0.version), "mode": .string($0.mode), "state": .string($0.state)]
            }).serialized(), as: UTF8.self))
        } else {
            for p in plugins { out("\(p.id) \(p.version) \(p.mode) \(p.state)") }
        }
        return .success
    }

    /// The log file; with `follow`, new lines as they arrive (for up to an hour).
    /// A plugin that has not logged anything yet has no file: that is said,
    /// and is not an error (`--follow` then waits for its first lines).
    private func logs(_ id: String, follow: Bool) -> ExitCode {
        guard let path = env.app.logPath(id: id) else {
            err("plugin logs: \(id) is not a plugin id")
            return .usage
        }
        let data = (try? env.fileSystem.contents(of: path)) ?? Data()
        if data.isEmpty {
            out("(\(id) has not written to its log yet)")
        } else {
            out(String(decoding: data, as: UTF8.self))
        }
        guard follow else { return .success }
        var shown = data.count
        let loop = env.run.loop
        func poll() {
            if let now = try? env.fileSystem.contents(of: path), now.count > shown {
                out(String(decoding: now.suffix(from: now.startIndex + shown), as: UTF8.self))
                shown = now.count
            }
            loop.schedule(after: 0.5, poll)
        }
        loop.schedule(after: 0.5, poll)
        _ = loop.run(until: { false }, timeout: 3600)
        return .success
    }

    private func pack(_ folder: String, _ output: String?) -> ExitCode {
        let resolved = env.run.resolve(folder)
        let outcome = (try? env.fileSystem.contents(of: (resolved as NSString).appendingPathComponent(PluginManifest.fileName)))
            .map { env.reader.read($0) }
        guard let manifest = outcome?.manifest else {
            report(outcome?.issues ?? [ValidationIssue(.error, "", .manifestNotFound)], manifest: nil, exports: nil)
            return .validationFailed
        }
        do {
            var files: [ZipWriter.File] = []
            for entry in try env.fileSystem.entries(in: resolved) where entry.type == .file && !PackageFiles.isNoise(entry.relativePath) {
                let path = (resolved as NSString).appendingPathComponent(entry.relativePath)
                files.append(ZipWriter.File(path: entry.relativePath, data: try env.fileSystem.contents(of: path),
                                            mode: env.fileSystem.isExecutable(path) ? 0o755 : 0o644))
            }
            let target = output ?? absolute("\(manifest.id.rawValue)-\(manifest.version).qduoplugin")
            try env.fileSystem.write(ZipWriter.archive(files), to: target)
            out(json ? String(decoding: JSONValue.object(["packed": .string(target)]).serialized(), as: UTF8.self) : "packed \(target)")
            return .success
        } catch {
            err("plugin pack: \(error)")
            return .environment
        }
    }
}
