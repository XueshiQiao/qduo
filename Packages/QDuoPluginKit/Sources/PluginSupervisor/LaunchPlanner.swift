import Foundation
import PluginModel
import PluginStore

/// Builds what the supervisor needs to start an installed (or development)
/// plugin, so the app's wiring code holds no decisions (docs section 16).
public enum LaunchPlanner {
    public struct Inputs: Sendable {
        public var installed: InstalledPlugin
        public var manifest: PluginManifest
        /// Bytes `LaunchVerifier` returned (installed), or the files the app read
        /// itself (development). Must contain the JS plugin's main file.
        public var files: [String: Data]
        public var preferences: [String: JSONValue]
        /// Absolute path of QDuoPluginHost inside the app bundle.
        public var hostExecutable: String
        /// `<plugin-data>/<id>`; created by the app beforehand.
        public var dataDirectory: String
        /// QDuo's own environment, filtered by `ProcessPluginEnvironment`.
        public var baseEnvironment: [String: String]
        /// From `LoginShellPath`, or `ProcessPluginEnvironment.fallbackPath`.
        public var loginPath: String

        public init(installed: InstalledPlugin, manifest: PluginManifest, files: [String: Data],
                    preferences: [String: JSONValue], hostExecutable: String, dataDirectory: String,
                    baseEnvironment: [String: String], loginPath: String) {
            self.installed = installed; self.manifest = manifest; self.files = files
            self.preferences = preferences; self.hostExecutable = hostExecutable
            self.dataDirectory = dataDirectory; self.baseEnvironment = baseEnvironment; self.loginPath = loginPath
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        /// `LaunchGate` says the manifest now asks for more than the user approved
        /// (development mode): show the confirmation again, do not start.
        case needsConfirmation([LaunchGate.Reason])
        /// The JS main file is missing from `files`, or is not UTF-8.
        case sourceUnavailable(String)
        /// A `requires` tool is not on the login PATH.
        case toolMissing(String)
    }

    /// First runs `LaunchGate.decide(installed:current:)`; anything but `.launch`
    /// is `.needsConfirmation`, so the wiring cannot forget the check.
    /// JS: the host executable, no arguments, an empty environment except LANG,
    /// the main file's text as `source`, `isJSHost` true. Process: `command[0]`
    /// resolved inside the plugin folder, the rest as arguments,
    /// `ProcessPluginEnvironment.build`, the plugin folder as working directory.
    /// Always disclaimed. Grants come from `installed`, never the manifest.
    /// `isExecutable` checks `requires` tools on `loginPath`.
    public static func plan(_ inputs: Inputs, isExecutable: (String) -> Bool) -> Result<RegisteredPlugin, Failure> {
        if case .needsConfirmation(let reasons) = LaunchGate.decide(installed: inputs.installed, current: inputs.manifest) {
            return .failure(.needsConfirmation(reasons))
        }
        let installed = inputs.installed
        let launch: LaunchSpec
        var source: String?
        switch installed.runtime {
        case .js(let main):
            guard let data = inputs.files[ManifestPath.normalized(main)], let text = String(data: data, encoding: .utf8) else {
                return .failure(.sourceUnavailable(main))
            }
            source = text
            // The JS host gets nothing from QDuo's environment but the language.
            let environment = inputs.baseEnvironment["LANG"].map { ["LANG": $0] } ?? [:]
            launch = LaunchSpec(executable: inputs.hostExecutable, arguments: [], environment: environment,
                                workingDirectory: "/")
        case .process(let command, let requires):
            if let missing = requires.first(where: { LoginShellPath.find($0, on: inputs.loginPath, isExecutable: isExecutable) == nil }) {
                return .failure(.toolMissing(missing))
            }
            let executable = (installed.location as NSString).appendingPathComponent(ManifestPath.normalized(command[0]))
            let environment = ProcessPluginEnvironment.build(
                base: inputs.baseEnvironment, path: inputs.loginPath, plugin: installed.id,
                dataDirectory: inputs.dataDirectory, apiVersion: inputs.manifest.apiVersion)
            launch = LaunchSpec(executable: executable, arguments: Array(command.dropFirst()), environment: environment,
                                workingDirectory: installed.location)
        }
        return .success(RegisteredPlugin(manifest: inputs.manifest, grants: installed.granted, launch: launch,
                                         source: source, preferences: inputs.preferences, isJSHost: source != nil))
    }
}
