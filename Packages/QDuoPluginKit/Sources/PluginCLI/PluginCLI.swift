import Foundation
import PluginModel
import PluginStore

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
        unimplemented()
    }

    /// The usage text (also checked by the skill test: every command must be
    /// documented in skill/references/plugins.md).
    public static var usage: String { unimplemented() }

    /// Every subcommand name, for that check.
    public static let commandNames = ["new", "validate", "run", "install", "dev", "list", "logs", "uninstall", "pack"]
}
