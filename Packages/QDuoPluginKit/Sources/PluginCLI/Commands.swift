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
    public static func parse(_ arguments: [String]) -> Result<ParsedCommand, UsageError> { unimplemented() }

    /// Commands that must talk to the running QDuo (refused in an agent sandbox,
    /// exit code `.environment`).
    public var needsRunningApp: Bool { unimplemented() }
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
    /// Merged over a default context (trigger `cli`, locale of the CLI).
    public var context: JSONValue?
    /// `--data '{…}'`: passed as the third argument, as a button would.
    public var data: JSONValue?
    /// Answers for ui.choose, in order (item indexes).
    public var chooseAnswers: [Int]
    /// Answers for ui.input, in order.
    public var inputAnswers: [String]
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
        unimplemented()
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
        unimplemented()
    }

    /// The type definitions shipped with the app (sdk/typescript/qduo.d.ts).
    public static var typeDefinitions: String { unimplemented() }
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

    public func text() -> String { unimplemented() }
    public var json: JSONValue { unimplemented() }
}

/// The exit code for how a run ended: `.success` for `.finished`, `.pluginError`
/// for every failure except start failures caused by the environment
/// (`.couldNotStart(.launch)` → `.environment`).
public enum RunExit {
    public static func code(for outcome: CallOutcome) -> ExitCode { unimplemented() }
}
