import Foundation
import PluginModel
import PluginProtocol
import PluginStore
import PluginSupervisor

/// `<QDuo executable> cli plugin …` (docs/plugin-system.html, section 14).
/// The app's `AgentCLI` hands every `plugin` subcommand to `PluginCLI.execute`.

public enum ExitCode: Int32, Sendable {
    case success = 0
    /// The plugin ran and failed (error, timeout, crash).
    case pluginError = 1
    /// The manifest or the code did not pass the checks.
    case validationFailed = 2
    /// The command line itself is wrong.
    case usage = 3
    /// QDuo is not running, the agent sandbox forbids this, the keychain is
    /// unreadable…
    case environment = 4
    /// The user said no in QDuo's confirmation dialog.
    case userDeclined = 5
}

public enum PluginCommand: Equatable, Sendable {
    case new(id: String, runtime: NewRuntime, typescript: Bool, directory: String?)
    case validate(folder: String)
    case run(RunOptions)
    case install(path: String)
    case dev(folder: String)
    case devStop(id: String)
    case devRestart(id: String)
    case list
    case logs(id: String, follow: Bool)
    case uninstall(id: String)
    case pack(folder: String, output: String?)

    public enum NewRuntime: String, Sendable { case js, process }

    /// Parses the words after `plugin`. `--json` and `--config <path>` are global
    /// options and may appear anywhere; they are returned separately.
    public static func parse(_ arguments: [String]) -> Result<ParsedCommand, UsageError> {
        var words: [String] = []
        var json = false
        var config: String?
        var i = 0
        while i < arguments.count {
            switch arguments[i] {
            case "--json": json = true
            case "--config":
                guard i + 1 < arguments.count else { return .failure(UsageError("--config needs a path")) }
                config = arguments[i + 1]
                i += 1
            default: words.append(arguments[i])
            }
            i += 1
        }
        do {
            return .success(ParsedCommand(command: try command(words), json: json, configPath: config))
        } catch {
            return .failure(error as! UsageError)
        }
    }

    /// The command from its words (global options already removed).
    private static func command(_ words: [String]) throws -> PluginCommand {
        guard let name = words.first else { throw UsageError("no command given") }
        var args = Arguments(Array(words.dropFirst()), command: name)
        let result: PluginCommand
        switch name {
        case "new":
            let id = try args.positional("an id, like com.example.tool")
            let runtimeText = try args.option("--runtime") ?? "js"
            guard let runtime = NewRuntime(rawValue: runtimeText) else { throw UsageError("--runtime must be js or process") }
            result = .new(id: id, runtime: runtime, typescript: args.flag("--typescript"), directory: try args.option("--dir"))
        case "validate":
            result = .validate(folder: try args.positional("a plugin folder"))
        case "run":
            result = .run(try runOptions(&args))
        case "install":
            result = .install(path: try args.positional("a folder or a .qduoplugin file"))
        case "dev":
            if let id = try args.option("--stop") { result = .devStop(id: id) }
            else if let id = try args.option("--restart") { result = .devRestart(id: id) }
            else { result = .dev(folder: try args.positional("a plugin folder")) }
        case "list":
            result = .list
        case "logs":
            result = .logs(id: try args.positional("a plugin id"), follow: args.flag("--follow"))
        case "uninstall":
            result = .uninstall(id: try args.positional("a plugin id"))
        case "pack":
            result = .pack(folder: try args.positional("a plugin folder"), output: try args.option("--output"))
        default:
            throw UsageError("unknown command \"\(name)\"")
        }
        try args.finish()
        return result
    }

    private static func runOptions(_ args: inout Arguments) throws -> RunOptions {
        let folder = try args.positional("a plugin folder")
        let translator = try args.option("--translate")
        let action = translator == nil ? try args.positional("an action id (or --translate <id>)") : nil
        guard let text = try args.option("--text") else { throw UsageError("run needs --text (use --text - to read standard input)") }
        let mode: RunOptions.Mode
        if let translator {
            guard let to = try args.option("--to") else { throw UsageError("--translate needs --to <language>") }
            mode = .translate(translator: translator, from: try args.option("--from"), to: to)
        } else if args.flag("--when") {
            mode = .when(action: action!)
        } else {
            mode = .action(action!)
        }
        var o = RunOptions(folder: folder, mode: mode, text: text)
        if let context = try args.option("--context") {
            guard case .object? = try? JSONValue.parse(Data(context.utf8)) else { throw UsageError("--context must be a JSON object") }
            o.context = try JSONValue.parse(Data(context.utf8))
        }
        if let data = try args.option("--data") {
            guard let value = try? JSONValue.parse(Data(data.utf8)) else { throw UsageError("--data must be JSON") }
            o.data = value
        }
        for answer in try args.options("--choose") {
            guard let index = Int(answer), index >= 0 else { throw UsageError("--choose takes an item index (0, 1, 2…)") }
            o.chooseAnswers.append(index)
        }
        o.inputAnswers = try args.options("--input")
        for pick in try args.options("--pick") {
            guard let eq = pick.lastIndex(of: "="), eq != pick.startIndex, let index = Int(pick[pick.index(after: eq)...]), index >= 0 else {
                throw UsageError("--pick takes <menu>=<item index>")
            }
            o.menuPicks[String(pick[..<eq])] = index
        }
        o.aiReplies = try args.options("--ai-reply")
        o.aiLive = args.flag("--ai-live")
        if o.aiLive && !o.aiReplies.isEmpty { throw UsageError("use either --ai-live or --ai-reply, not both") }
        for pair in try args.options("--fake-secret") {
            guard let eq = pair.firstIndex(of: "="), eq != pair.startIndex else { throw UsageError("--fake-secret takes id=value") }
            o.fakeSecrets[String(pair[..<eq])] = String(pair[pair.index(after: eq)...])
        }
        if let timeout = try args.option("--timeout") {
            guard let seconds = TimeInterval(timeout), seconds > 0 else { throw UsageError("--timeout takes a number of seconds") }
            o.timeout = seconds
        }
        return o
    }

    /// Commands that must talk to the running QDuo (refused in an agent sandbox,
    /// exit code `.environment`).
    public var needsRunningApp: Bool {
        switch self {
        case .install, .dev, .devStop, .devRestart, .uninstall, .list: return true
        case .new, .validate, .run, .logs, .pack: return false
        }
    }
}

public struct ParsedCommand: Equatable, Sendable {
    public var command: PluginCommand
    public var json: Bool
    public var configPath: String?
}

public struct UsageError: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

/// `plugin run <folder> <action> --text …` and its variants.
public struct RunOptions: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        case action(String)
        case translate(translator: String, from: String?, to: String)
        /// Evaluates the action's `when` and prints every leaf's result.
        case when(action: String)
    }
    public var folder: String
    public var mode: Mode
    public var text: String
    /// Merged over a default context (trigger `cli`, QDuo's language);
    /// `locale` in it tries another language.
    public var context: JSONValue?
    /// `--data '{…}'`: passed as the third argument, as a button would.
    public var data: JSONValue?
    /// Answers for ui.choose, in order (item indexes).
    public var chooseAnswers: [Int]
    /// Answers for ui.input, in order.
    public var inputAnswers: [String]
    /// The item picked in a menu of ui.input, by the menu's id.
    public var menuPicks: [String: Int] = [:]
    /// What each ai.* request returns, in order; the last one repeats.
    public var aiReplies: [String]
    public var aiLive: Bool
    public var fakeSecrets: [String: String]
    /// Seconds before the whole run is abandoned (default 120).
    public var timeout: TimeInterval

    public init(folder: String, mode: Mode, text: String) {
        self.folder = folder; self.mode = mode; self.text = text
        context = nil; data = nil; chooseAnswers = []; inputAnswers = []; aiReplies = []
        aiLive = false; fakeSecrets = [:]; timeout = 120
    }
}

/// When `plugin run` may use real secrets and the real model (docs section 14,
/// "什么时候能用真的密钥和真的模型"). Only a DEVELOPMENT-mode plugin whose recorded
/// folder is this folder qualifies: an installed plugin's files are verified only
/// when QDuo starts it, and the CLI does not verify them, so an edited installed
/// main.js must not get real secrets this way.
public enum SecretAccessPolicy {
    public struct Decision: Equatable, Sendable {
        /// The permissions to run with: the record's granted copy for a known
        /// plugin, the manifest's for an unknown folder.
        public var useRecordedGrants: Permissions?
        public var realSecrets: Bool
        public var liveAI: LiveAI
    }
    public enum LiveAI: Equatable, Sendable {
        case allowed
        case refused(String)
        case notRequested
    }

    /// `folder` must already have its symlinks resolved; record locations are
    /// resolved here before comparing.
    public static func decide(folder: String, manifestID: PluginID, record: InstallRecordStore.LoadResult,
                              wantsLiveAI: Bool, hasConfigOverride: Bool,
                              resolve: (String) -> String) -> Decision {
        var entry: InstalledPlugin?
        if case .loaded(let r) = record, let e = r.plugins[manifestID], e.mode == .development, resolve(e.location) == folder {
            entry = e
        }
        let live: LiveAI
        if !wantsLiveAI {
            live = .notRequested
        } else if hasConfigOverride {
            live = .refused("--ai-live cannot be combined with --config: the real models belong to QDuo's own configuration")
        } else if entry == nil {
            live = .refused("--ai-live needs this folder to be registered in development mode: run `plugin dev <folder>` first")
        } else if entry?.granted.ai != true {
            live = .refused("--ai-live needs permissions.ai, granted when the plugin was registered")
        } else {
            live = .allowed
        }
        return Decision(useRecordedGrants: entry?.granted, realSecrets: entry != nil, liveAI: live)
    }
}

/// Files `plugin new` writes (docs section 14).
public enum Templates {
    /// Relative path → content. JS: qduo-plugin.json, main.js (no build step,
    /// JSDoc-typed), qduo.d.ts, README.md; with `typescript`: src/main.ts,
    /// package.json, tsconfig.json and an esbuild script instead of the plain
    /// main.js. Process: qduo-plugin.json, main.py (executable, ~60 lines, reads
    /// stdin until EOF and exits), README.md.
    public static func files(id: PluginID, runtime: PluginCommand.NewRuntime, typescript: Bool) -> [String: TemplateFile] {
        func text(_ s: String) -> TemplateFile { TemplateFile(content: s, executable: false) }
        let name = String(id.rawValue.split(separator: ".").last!)    // an id has at least two segments
        var manifest: [String: JSONValue] = [
            "$schema": "https://qduo.app/schema/plugin-1.json", "id": .string(id.rawValue), "name": .string(name),
            "version": "0.1.0", "apiVersion": 1, "description": "What this plugin does, in one sentence.",
            "actions": [["id": "run", "title": .string(name), "icon": "symbol:sparkles"]],
        ]
        if runtime == .process {
            manifest["runtime"] = "process"
            manifest["command"] = ["./main.py"]
            manifest["requires"] = ["python3"]
            return ["qduo-plugin.json": text(TemplateText.pretty(.object(manifest))),
                    "main.py": TemplateFile(content: TemplateText.python, executable: true),
                    "README.md": text(TemplateText.readme(id: id, runtime: runtime))]
        }
        manifest["runtime"] = "js"
        manifest["main"] = "main.js"
        var files: [String: TemplateFile] = ["qduo-plugin.json": text(TemplateText.pretty(.object(manifest))),
                                             "qduo.d.ts": text(typeDefinitions),
                                             "README.md": text(TemplateText.readme(id: id, runtime: runtime))]
        if typescript {
            files["src/main.ts"] = text(TemplateText.typescript)
            files["package.json"] = text(TemplateText.packageJSON(name: name))
            files["tsconfig.json"] = text(TemplateText.tsconfig)
        } else {
            files["main.js"] = text(TemplateText.javascript)
        }
        return files
    }

    /// The type definitions shipped with the app (sdk/typescript/qduo.d.ts).
    public static var typeDefinitions: String {
        let url = Bundle.module.url(forResource: "qduo", withExtension: "d.ts")!
        return try! String(contentsOf: url, encoding: .utf8)
    }
}

public struct TemplateFile: Equatable, Sendable {
    public var content: String
    public var executable: Bool
}

/// What `plugin run` prints, event by event (text for people, JSON lines with
/// `--json`).
public enum TranscriptEvent: Equatable, Sendable {
    case sent(method: String, params: JSONValue?)
    case received(method: String, params: JSONValue?)
    case answered(method: String, with: JSONValue)
    case dropped(method: String, reason: String)
    case log(level: LogLevel, message: String)
    case stderr(String)
    case note(String)
    case outcome(CallOutcome)
    case pending(fetches: Int, timers: Int)

    /// One line for people. Text from the plugin has its line breaks shown as ⏎.
    public func text() -> String {
        func one(_ s: String) -> String { s.replacingOccurrences(of: "\r\n", with: "⏎").replacingOccurrences(of: "\n", with: "⏎") }
        func show(_ v: JSONValue?) -> String { v.map { String(decoding: $0.serialized(), as: UTF8.self) } ?? "" }
        switch self {
        case .sent(let method, let params): return "→ \(method) \(show(params))"
        case .received(let method, let params): return "← \(method) \(show(params))"
        case .answered(let method, let value): return "↩ \(method): \(show(value))"
        case .dropped(let method, let reason): return "✗ dropped \(method): \(one(reason))"
        case .log(let level, let message): return "[\(level.rawValue)] \(one(message))"
        case .stderr(let line): return "stderr: \(one(line))"
        case .note(let note): return "note: \(one(note))"
        case .outcome(.finished(let result, let panel)):
            let p = panel.map { " (panel: \(show(.string($0.markdown)))\($0.truncated ? ", cut" : ""))" } ?? ""
            return "result: \(show(result.json))\(p)"
        case .outcome(.failed(let failure)): return "failed: \(one(TranscriptEvent.describe(failure)))"
        case .pending(let fetches, let timers): return "still running at the end: \(fetches) fetches, \(timers) timers"
        }
    }

    public var json: JSONValue {
        switch self {
        case .sent(let method, let params): return ["event": "sent", "method": .string(method), "params": params ?? .null]
        case .received(let method, let params): return ["event": "received", "method": .string(method), "params": params ?? .null]
        case .answered(let method, let value): return ["event": "answered", "method": .string(method), "with": value]
        case .dropped(let method, let reason): return ["event": "dropped", "method": .string(method), "reason": .string(reason)]
        case .log(let level, let message): return ["event": "log", "level": .string(level.rawValue), "message": .string(message)]
        case .stderr(let line): return ["event": "stderr", "text": .string(line)]
        case .note(let note): return ["event": "note", "text": .string(note)]
        case .outcome(.finished(let result, let panel)):
            var o: [String: JSONValue] = ["event": "outcome", "ok": true, "result": result.json]
            if let panel { o["panel"] = ["markdown": .string(panel.markdown), "truncated": .bool(panel.truncated)] }
            return .object(o)
        case .outcome(.failed(let failure)):
            return ["event": "outcome", "ok": false, "failure": .string(TranscriptEvent.describe(failure))]
        case .pending(let fetches, let timers):
            return ["event": "pending", "fetches": .number(Double(fetches)), "timers": .number(Double(timers))]
        }
    }

    /// How a failure reads in the transcript.
    static func describe(_ failure: CallFailure) -> String {
        switch failure {
        case .pluginError(let e): return "the plugin threw: \(e.message) (code \(e.code))"
        case .timedOut(let expiry): return "timed out (\(expiry))"
        case .cancelled: return "cancelled"
        case .processExited(let status, let tail): return "the plugin process ended (\(status))" + (tail.isEmpty ? "" : ": \(tail)")
        case .couldNotStart(let reason): return "the plugin could not start: \(reason)"
        case .busy: return "too many calls are running in this plugin"
        case .tooManyLongTasks: return "too many long tasks are running"
        case .pluginDisabled: return "the plugin is switched off after repeated crashes"
        case .pluginNotRegistered: return "the plugin is not registered"
        case .notExported(let name): return "main.js does not export \(name)"
        case .invalidResult(let problem): return "the result is not valid: \(problem)"
        case .memoryLimit(let bytes): return "the plugin used too much memory (\(bytes) bytes)"
        case .protocolViolation(let what): return "the plugin broke the protocol: \(what)"
        case .pluginRemoved: return "the plugin was removed"
        }
    }
}

/// The exit code for how a run ended: `.success` for `.finished`, `.pluginError`
/// for every failure except start failures caused by the environment
/// (`.couldNotStart(.launch)` → `.environment`).
public enum RunExit {
    public static func code(for outcome: CallOutcome) -> ExitCode {
        switch outcome {
        case .finished: return .success
        case .failed(.couldNotStart(.launch)): return .environment
        case .failed: return .pluginError
        }
    }
}

/// The words of one command, consumed as they are read; `finish` refuses
/// anything left over.
struct Arguments {
    private var words: [String]
    private let command: String

    init(_ words: [String], command: String) {
        self.words = words
        self.command = command
    }

    /// The next word that is not an option.
    mutating func positional(_ what: String) throws -> String {
        guard let i = words.firstIndex(where: { !$0.hasPrefix("--") }) else { throw UsageError("\(command) needs \(what)") }
        return words.remove(at: i)
    }

    mutating func flag(_ name: String) -> Bool {
        guard let i = words.firstIndex(of: name) else { return false }
        words.remove(at: i)
        return true
    }

    /// The value after `name` (the last one when given twice).
    mutating func option(_ name: String) throws -> String? { try options(name).last }

    mutating func options(_ name: String) throws -> [String] {
        var values: [String] = []
        while let i = words.firstIndex(of: name) {
            guard i + 1 < words.count else { throw UsageError("\(name) needs a value") }
            values.append(words[i + 1])
            words.removeSubrange(i...(i + 1))
        }
        return values
    }

    func finish() throws {
        if let extra = words.first { throw UsageError("\(command): unexpected \"\(extra)\"") }
    }
}
