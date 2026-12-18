import Foundation

/// A model provider as `cli providers` reports it.
struct ProviderInfo: Codable, Equatable {
    let id: String
    let name: String
    let format: String
    let defaultURL: String
    let defaultModel: String
    let needsKey: Bool
    /// nil when the Keychain could not be asked.
    let hasKey: Bool?
    /// The values `models.thinking` / `modelOverride.effort` accept.
    let thinking: [String]
}

/// Everything the command line touches outside itself, so the tests can give
/// it a temporary config file, a fake running app and a fake home folder.
struct AgentCLIEnvironment {
    var location: ConfigLocation = .live
    var ipc: AgentIPCClient = LiveAgentIPCClient()
    var validation: ValidationEnvironment = .fileOnly
    var providers: () -> [ProviderInfo] = { [] }
    /// This executable, as an agent should call it.
    var cliPath: String = Bundle.main.executableURL?.path ?? CommandLine.arguments.first ?? ""
    var skillDirectory: URL = BundledSkill.directory()
    var home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    /// How long `apply` waits for the user to answer the running app's window.
    var confirmWait: TimeInterval = AgentIPC.defaultWait
    var now: () -> Date = Date.init
    /// This process, which the running app watches while its window is open.
    var pid: Int32 = getpid()
    /// Running inside an agent's sandbox (`AgentSandbox.isActive`): what the
    /// command line asks about this Mac (installed apps, saved keys) is not
    /// answered truthfully there, so it does not ask.
    var sandboxed: Bool = false
    /// Whether the running app can be talked to. False where a sandbox forbids
    /// the notification service (`AgentSandbox.canReachNotificationService`).
    var canReachApp: Bool = true
    /// `cli plugin …`: the plugin package's command line (AgentCLI+Plugin.swift),
    /// given every word but `plugin`, `--json` and `--config` included. nil
    /// where it is not linked (the unit tests).
    var plugin: ((_ arguments: [String], _ env: AgentCLIEnvironment,
                  _ out: @escaping (String) -> Void, _ err: @escaping (String) -> Void) -> Int32)?
}

/// `<App> cli <command>`: the command line an AI agent (or a person) uses to
/// inspect, check and change the app's config without the settings window.
///
/// It runs inside the app's own executable, before `NSApplication` exists
/// (`main.swift`), so it has the app's Keychain access and always matches the
/// app's version. Nothing here opens a window or starts a monitor.
///
/// Exit status: 0 done, 1 refused or failed (the message says why), 2 the
/// command itself was wrong.
enum AgentCLI {

    static func shouldHandle(_ arguments: [String]) -> Bool {
        arguments.count > 1 && arguments[1] == "cli"
    }

    /// Runs the command and returns the exit status. Output goes to stdout,
    /// problems with the command to stderr.
    static func run(_ arguments: [String], env: AgentCLIEnvironment) -> Int32 {
        let code = execute(Array(arguments.dropFirst(2)), env: env,
                           out: { FileHandle.standardOutput.write(Data($0.utf8)) },
                           err: { FileHandle.standardError.write(Data($0.utf8)) })
        FileLog.waitForPendingWrites()
        return code
    }

    private static let log = FileLog("CLI")

    // MARK: - Dispatch

    static func execute(_ arguments: [String], env: AgentCLIEnvironment,
                        out: @escaping (String) -> Void, err: @escaping (String) -> Void) -> Int32 {
        if let index = pluginCommandIndex(arguments) {
            // The plugin command line parses its own words, `--config` and
            // `--json` included, and has its own exit codes (0–4).
            var rest = arguments
            rest.remove(at: index)
            guard let plugin = env.plugin else {
                err("`cli plugin` is not available here.\n")
                return 1
            }
            return plugin(rest, env, out, err)
        }
        var env = env
        var args = Arguments(arguments)
        let json = args.flag("--json")
        if let custom = args.value("--config") {
            let url = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath).standardizedFileURL
            env.location = ConfigLocation(configURL: url, backupDirectory: env.location.backupDirectory)
        }
        let io = Output(json: json, out: out, err: err)
        guard let command = args.next() else {
            out(usage)
            return 0
        }
        if args.flag("--help") || args.flag("-h") || ["help", "-h"].contains(command) {
            out(usage)
            return 0
        }

        switch command {
        case "info":          return info(&args, env, io)
        case "schema":        return schema(&args, env, io)
        case "validate":      return validate(&args, env, io)
        case "apply":         return apply(&args, env, io)
        case "reload", "restart": return reload(&args, env, io, command: command)
        case "backups":       return backups(&args, env, io)
        case "rollback":      return rollback(&args, env, io)
        case "wait":          return wait(&args, env, io)
        case "providers":     return providers(&args, env, io)
        case "languages":     return languages(&args, env, io)
        case "install-skill": return installSkill(&args, env, io)
        case "prompt":        return prompt(&args, env, io)
        default:
            return io.usageError("unknown command \"\(command)\". Run `cli help` for the list.")
        }
    }

    /// Where `plugin` is the command: the first word that is not a global
    /// option (`--json`, `--config <path>`).
    static func pluginCommandIndex(_ arguments: [String]) -> Int? {
        var i = 0
        while i < arguments.count {
            switch arguments[i] {
            case "--json": i += 1
            case "--config": i += 2
            case "plugin": return i
            default: return nil
            }
        }
        return nil
    }

    /// What a command that needs the running app says where a sandbox forbids
    /// talking to it. Agents act on this text, so it says what to do: run the
    /// same command again, outside the sandbox. Codex calls that "escalated
    /// permissions".
    static func cannotReachApp(_ command: String) -> String {
        "`cli \(command)` hands its work to the running \(Brand.name) over macOS distributed notifications, and the sandbox this command runs in does not allow reaching that service (\(AgentSandbox.notificationService)). "
            + "Nothing was changed. Run the same command again with the sandbox turned off for it "
            + "(in Codex: request escalated permissions; in other agents: ask the user to approve running it outside the sandbox)."
    }

    static var usage: String {
        """
        \(Brand.name) command line — inspect, check and change the config without the settings window.

        Usage: "<\(Brand.name) executable>" cli <command> [options] [--json] [--config <file>]

          info                       Paths, versions, the running app, a check of the current config
          schema                     Print the JSON Schema of the config file
          validate [<file>]          Check a config file (default: the current one) [--strict]
          apply <file>               Check <file> and hand it to the running app, which shows the user
                                     what changes and, when the user agrees, backs up the current
                                     config and puts <file> in place. The app does not restart.
                                     Waits for the user's answer [--strict] [--wait <seconds>]
          wait                       apply or rollback stopped waiting before the user answered:
                                     wait for the answer to the window that is still open, or get
                                     the answer the user gave meanwhile [--wait <seconds>]
          reload                     Have the running app read a config edited in place. No restart.
                                     (`restart` is the old name and does the same.) [--force]
          backups                    List the versions apply and rollback kept, newest first
          rollback [<backup>]        Put a backup back (default: the newest), the way apply does
                                     [--force] [--wait <seconds>]
          providers                  Model providers: ids, default models, thinking values, key saved?
          languages                  Target languages of the Bilibili translation engine
          install-skill [--agent <name>]...
                                     Install the bundled Agent Skill for local AI agents
                                     (\(SkillAgent.allCases.map(\.rawValue).joined(separator: ", ")))
          prompt [--lang zh|en] [--request <text>]
                                     Print the prompt that sets an AI agent up to configure the app
          plugin <command>           Make, check, run, install and remove plugins. `cli plugin` alone
                                     prints its commands; its exit codes are its own (0–4)

          --json      Machine-readable output
          --config    Work on another file instead of \(ConfigLocation.live.configURL.path)

        Exit status: 0 done, 1 refused or failed, 2 the command was wrong.

        apply and rollback wait until the user answers the window the app shows, \(Int(AgentIPC.defaultWait)) s
        unless --wait says otherwise; give the command a longer time limit than that. When the
        time is up only the command stops waiting: the window stays open until the user answers
        it, and what they answer takes effect. `cli wait` gets that answer.
        Inside an AI agent's sandbox, apply, rollback and reload work when the sandbox lets this
        process reach the notification service the running app listens on; when it does not,
        they change nothing and say to run them outside the sandbox.

        """
    }

    // MARK: - info

    struct InfoOutput: Codable {
        struct App: Codable { let name, version, build, bundleID, cliPath: String }
        struct Config: Codable {
            let path, resolvedPath, schemaPath, backupDirectory: String
            let exists: Bool
            let actions: Int
            let actionsIncludingGroups: Int
            let backups: Int
            let check: String
            let errors: Int
            let warnings: Int
        }
        struct Model: Codable { let provider, model: String; let hasKey: Bool? }
        struct Skill: Codable {
            let bundledDirectory, skillFile, installedDirectory: String
            let installed, current: Bool
            let linkedAgents: [String]
        }
        let app: App
        /// The command ran in a sandbox.
        let sandboxed: Bool
        /// False where the sandbox forbids talking to the running app; then
        /// `running` is unknown, not empty.
        let canReachApp: Bool
        let config: Config
        let model: Model?
        let skill: Skill
        let running: [AgentIPC.Instance]
    }

    private static func info(_ args: inout Arguments, _ env: AgentCLIEnvironment, _ io: Output) -> Int32 {
        if let extra = args.leftover() { return io.usageError("info takes no \(extra)") }
        let location = env.location
        let data = ConfigFiles.read(location)
        let document = data.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        let actions = document?[path: "actions"]?.arrayValue ?? []
        let total = actions.reduce(0) { $0 + 1 + ($1[path: "children"]?.arrayValue?.count ?? 0) }
        let report = data.map { ConfigValidator.validate(data: $0, env: env.validation) }
        let check: String = {
            guard let report else { return "missing" }
            if !report.errors.isEmpty { return "errors" }
            return report.warnings.isEmpty ? "ok" : "warnings"
        }()
        let provider = document?[path: "models.provider"]?.stringValue
        let skillName = BundledSkill.name(of: env.skillDirectory)
        let installed = SkillInstaller.installedDirectory(home: env.home, name: skillName)
        let output = InfoOutput(
            app: .init(name: Brand.name, version: Brand.version, build: Brand.build, bundleID: Brand.bundleID, cliPath: env.cliPath),
            sandboxed: env.sandboxed,
            canReachApp: env.canReachApp,
            config: .init(path: location.configURL.path, resolvedPath: location.resolvedURL.path,
                          schemaPath: location.schemaURL.path, backupDirectory: location.backupDirectory.path,
                          exists: data != nil, actions: actions.count, actionsIncludingGroups: total,
                          backups: ConfigFiles.backups(location).count, check: check,
                          errors: report?.errors.count ?? 0, warnings: report?.warnings.count ?? 0),
            model: provider.map { .init(provider: $0, model: document?[path: "models.model"]?.stringValue ?? "",
                                        hasKey: env.validation.hasAPIKey($0)) },
            skill: .init(bundledDirectory: env.skillDirectory.path,
                         skillFile: env.skillDirectory.appendingPathComponent("SKILL.md").path,
                         installedDirectory: installed.path,
                         installed: FileManager.default.fileExists(atPath: installed.appendingPathComponent("SKILL.md").path),
                         current: SkillInstaller.installedCopyIsCurrent(source: env.skillDirectory, home: env.home),
                         linkedAgents: SkillInstaller.linkedAgents(home: env.home, name: skillName).map(\.rawValue)),
            running: env.canReachApp ? env.ipc.ping(configPath: AgentIPC.canonicalPath(location.resolvedURL)) : [])

        if io.json { return io.emit(output) }
        var lines = ["\(output.app.name) \(output.app.version) (build \(output.app.build)) — \(output.app.bundleID)",
                     "Command line:  \"\(env.cliPath)\" cli",
                     "Config file:   \(location.configURL.path)" + (location.isSymlink ? "  → \(location.resolvedURL.path)" : "")
                        + (data == nil ? "  (does not exist yet)" : ""),
                     "Schema:        \(location.schemaURL.path)",
                     "Actions:       \(actions.count) in the ring, \(total) counting those inside groups"]
        if let model = output.model {
            let key = model.hasKey.map { $0 ? "API key saved" : "NO API key saved" } ?? "no key needed or unknown"
            lines.append("Default model: \(model.provider) / \(model.model.isEmpty ? "(provider default)" : model.model)  [\(key)]")
        }
        let checkText: String = {
            switch check {
            case "ok":       return "OK"
            case "missing":  return "no config file yet (the app writes one when it starts)"
            default:         return "\(output.config.errors) error(s), \(output.config.warnings) warning(s) — run `cli validate` for details"
            }
        }()
        lines.append("Config check:  \(checkText)")
        lines.append("Backups:       \(output.config.backups) in \(location.backupDirectory.path)")
        lines.append("Skill:         \(output.skill.skillFile)")
        let installedText = output.skill.installed ? (output.skill.current ? "installed, current" : "installed, OUTDATED — run `cli install-skill`") : "not installed"
        let agents = SkillInstaller.linkedAgents(home: env.home, name: skillName).map(\.displayName)
        lines.append("               \(installedText)" + (agents.isEmpty ? "" : "; linked into \(agents.joined(separator: ", "))"))
        let silent = env.canReachApp ? env.ipc.runningProcesses().filter { p in !output.running.contains { $0.pid == p.pid } } : []
        let outdated = output.running.filter { !$0.takesChanges }
        if !env.canReachApp {
            lines.append("Running:       unknown — the sandbox this command runs in does not allow talking to the running app;")
            lines.append("               apply, rollback and reload have to run outside it")
        } else if !silent.isEmpty {
            lines.append("Running:       " + silent.map { "\($0.bundleID) (pid \($0.pid))" }.joined(separator: ", ")
                         + " — NOT answering (an older version?); apply refuses until it is quit")
        } else if !outdated.isEmpty {
            lines.append("Running:       " + outdated.map { "\($0.name) \($0.version) (pid \($0.pid))" }.joined(separator: ", ")
                         + " — an older version that cannot take a config from this command line; apply refuses until it is updated or quit")
        } else if output.running.isEmpty {
            lines.append("Running:       no — a new config is read the next time the app starts")
        } else {
            lines.append("Running:       " + output.running.map { "\($0.name) \($0.version) (pid \($0.pid))" }.joined(separator: ", "))
            if output.running.contains(where: { $0.openRequest == "asking" }) {
                lines.append("               its window about a config change is open, not answered yet — `cli wait` waits for the answer")
            } else if output.running.contains(where: { $0.openRequest == "answered" }) {
                lines.append("               the user answered its window when no command was waiting — `cli wait` gets the answer")
            }
        }
        if env.sandboxed {
            lines.append("Sandbox:       this command runs inside one" + (env.canReachApp ? "; talking to the running app is allowed" : ""))
        }
        io.out(lines.joined(separator: "\n") + "\n")
        return 0
    }

    // MARK: - schema

    private static func schema(_ args: inout Arguments, _ env: AgentCLIEnvironment, _ io: Output) -> Int32 {
        if let extra = args.leftover() { return io.usageError("schema takes no \(extra)") }
        io.out(ConfigSchema.json + "\n")
        return 0
    }

    // MARK: - validate

    struct ValidateOutput: Codable {
        let file: String
        let ok: Bool
        let strict: Bool
        let errors: [ConfigIssue]
        let warnings: [ConfigIssue]
        let notes: [ConfigIssue]
    }

    private static func validate(_ args: inout Arguments, _ env: AgentCLIEnvironment, _ io: Output) -> Int32 {
        let strict = args.flag("--strict")
        let file = args.next()
        if let extra = args.leftover() { return io.usageError("validate does not take \(extra)") }
        let url = file.map(fileURL) ?? env.location.resolvedURL
        guard let data = try? Data(contentsOf: url) else { return io.failure("cannot read \(url.path)") }
        let report = ConfigValidator.validate(data: data, env: env.validation)
        let ok = report.passes(strict: strict)
        if io.json {
            _ = io.emit(ValidateOutput(file: url.path, ok: ok, strict: strict, errors: report.errors,
                                       warnings: report.warnings, notes: report.notes))
        } else {
            io.out(describe(report, file: url.path, strict: strict))
        }
        return ok ? 0 : 1
    }

    static func describe(_ report: ConfigValidator.Report, file: String, strict: Bool) -> String {
        var lines: [String] = []
        for issue in report.errors { lines.append("error    \(issue.path): \(issue.message)") }
        for issue in report.warnings { lines.append("warning  \(issue.path): \(issue.message)") }
        for issue in report.notes { lines.append("note     \(issue.path): \(issue.message)") }
        let passes = report.passes(strict: strict)
        let counts = "\(report.errors.count) error(s), \(report.warnings.count) warning(s)"
        lines.append(passes ? "\(file): OK (\(counts))" : "\(file): NOT OK (\(counts)\(strict && report.errors.isEmpty ? ", --strict refuses warnings" : ""))")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - apply / rollback / reload

    struct ChangeOutput: Codable {
        let ok: Bool
        let action: String
        let config: String
        let source: String?
        let backup: String?
        let changed: Bool
        /// The running copies that are using the config now. They did not restart.
        var reloaded: [AgentIPC.Instance] = []
        /// Always empty: the app no longer restarts to read a config. Kept so
        /// a script written against the earlier output still finds the keys.
        var restarted: [AgentIPC.Instance] = []
        var notRestarted: [AgentIPC.Instance] = []
        let running: Bool
        let undo: String?
        /// Only what this change brought in; issues the replaced config already
        /// had are counted in `alreadyThere` and not repeated.
        let warnings: [ConfigIssue]
        let notes: [ConfigIssue]
        var alreadyThere: Int = 0
        let message: String
    }

    private static func apply(_ args: inout Arguments, _ env: AgentCLIEnvironment, _ io: Output) -> Int32 {
        let strict = args.flag("--strict")
        guard let wait = waitOption(&args, env) else { return io.usageError("--wait takes a number of seconds, 5 or more") }
        guard let file = args.next() else { return io.usageError("apply needs the file to put in place: cli apply <file>") }
        if let extra = args.leftover() { return io.usageError("apply does not take \(extra)") }
        let url = fileURL(file)
        if AgentIPC.canonicalPath(url) == AgentIPC.canonicalPath(env.location.resolvedURL) {
            return io.failure("\(url.path) IS the config file. Write the edit to a temporary file and apply that, or, having edited the config in place, run `cli reload`.")
        }
        guard let data = try? Data(contentsOf: url) else { return io.failure("cannot read \(url.path)") }
        return replace(with: data, source: url.path, action: "apply", strict: strict, force: false, wait: wait, env, io)
    }

    private static func rollback(_ args: inout Arguments, _ env: AgentCLIEnvironment, _ io: Output) -> Int32 {
        let force = args.flag("--force")
        _ = args.flag("--latest")
        guard let wait = waitOption(&args, env) else { return io.usageError("--wait takes a number of seconds, 5 or more") }
        let name = args.next()
        if let extra = args.leftover() { return io.usageError("rollback does not take \(extra)") }
        let url: URL
        if let name {
            guard let found = ConfigFiles.backup(named: name, in: env.location) else {
                return io.failure("no backup named \(name); `cli backups` lists them")
            }
            url = found
        } else {
            guard let newest = ConfigFiles.backups(env.location).first else {
                return io.failure("there are no backups yet in \(env.location.backupDirectory.path)")
            }
            url = URL(fileURLWithPath: newest.path)
        }
        guard let data = try? Data(contentsOf: url) else { return io.failure("cannot read \(url.path)") }
        return replace(with: data, source: url.path, action: "rollback", strict: false, force: force, wait: wait, env, io)
    }

    /// `--wait <seconds>`: how long to wait for the user's answer. nil when
    /// what follows `--wait` is not a usable number.
    private static func waitOption(_ args: inout Arguments, _ env: AgentCLIEnvironment) -> TimeInterval? {
        guard let text = args.value("--wait") else { return env.confirmWait }
        guard let seconds = TimeInterval(text), seconds >= 5 else { return nil }
        return seconds
    }

    /// What `apply` and `rollback` share. The command line checks the file and
    /// hands it over; the running app is the one that changes anything.
    ///
    ///     check the new file → errors (and, with strict, warnings) → refuse, change nothing
    ///     the new file is the current one → nothing to do
    ///     the sandbox forbids talking to the app → change nothing, say to run outside it
    ///     ask which copies of the app are running
    ///         one is running but silent, or too old to take a config → refuse
    ///         none → the command line writes the file itself (nobody else is
    ///                writing it); the app reads it when it starts
    ///         else → send the config to one of them and wait: the app shows the
    ///                user what changes, and on "Change" backs up, writes and
    ///                brings itself in line with it, without restarting
    ///                (`reportAnswer` turns the app's answer into this command's output)
    private static func replace(with data: Data, source: String, action: String, strict: Bool, force: Bool,
                                wait: TimeInterval, _ env: AgentCLIEnvironment, _ io: Output) -> Int32 {
        let location = env.location
        let report = ConfigValidator.validate(data: data, env: env.validation)
        if !force, !report.passes(strict: strict) {
            if io.json {
                _ = io.emit(ValidateOutput(file: source, ok: false, strict: strict, errors: report.errors,
                                           warnings: report.warnings, notes: report.notes))
            } else {
                io.out(describe(report, file: source, strict: strict))
                io.out("Nothing was changed.\(action == "rollback" ? " Add --force to restore this backup anyway." : "")\n")
            }
            return 1
        }

        let before = ConfigFiles.read(location)
        let configPath = AgentIPC.canonicalPath(location.resolvedURL)
        let baseline = before.map { ConfigValidator.validate(data: $0, env: env.validation).issues } ?? []
        func isNew(_ issue: ConfigIssue) -> Bool { !baseline.contains(issue) }
        let newWarnings = report.warnings.filter(isNew)
        let newNotes = report.notes.filter(isNew)
        let alreadyThere = report.warnings.count + report.notes.count - newWarnings.count - newNotes.count
        if sameSettings(before, data) {
            return finish(ChangeOutput(ok: true, action: action, config: location.configURL.path, source: source,
                                       backup: nil, changed: false,
                                       running: env.canReachApp && !env.ipc.ping(configPath: configPath).isEmpty, undo: nil,
                                       warnings: report.warnings, notes: report.notes,
                                       message: "The config is already exactly this; nothing to do."), io)
        }

        guard env.canReachApp else { return io.failure(cannotReachApp(action)) }
        let instances = env.ipc.ping(configPath: configPath)
        if let refusal = unusableCopies(answered: instances, env) { return io.failure(refusal) }

        func undo(_ backup: String?) -> String? {
            backup.map { "\"\(env.cliPath)\" cli rollback \(URL(fileURLWithPath: $0).lastPathComponent)" }
        }
        let verb = action == "rollback" ? "Restored" : "Applied"

        guard let target = instances.first(where: { $0.executable == env.cliPath }) ?? instances.first else {
            // Nobody is running, so nobody else writes the file and there is
            // nobody to ask: the command line puts it in place itself.
            let backup: URL?
            do {
                backup = try ConfigFiles.backUpCurrent(location, now: env.now())
                try ConfigFiles.write(data, to: location)
            } catch {
                return io.failure("\(Brand.name) is not running, so the command line has to write \(location.resolvedURL.path) itself, and could not: \(error.localizedDescription) Nothing was changed. If this command runs inside a sandbox, ask the user to open \(Brand.name) and run the command again — the running app takes the config and writes it.")
            }
            log.info("\(action): wrote \(location.resolvedURL.path) from \(source)" + (backup.map { ", previous version kept as \($0.lastPathComponent)" } ?? ""))
            var message = "\(verb) \(source) to \(location.configURL.path)."
            if let backup { message += "\nThe previous version is kept as \(backup.path)." }
            message += "\n\(Brand.name) is not running; it reads the new config the next time it starts."
            if let undo = undo(backup?.path) { message += "\nTo undo: \(undo)" }
            return finish(ChangeOutput(ok: true, action: action, config: location.configURL.path, source: source,
                                       backup: backup?.path, changed: true, running: false, undo: undo(backup?.path),
                                       warnings: newWarnings, notes: newNotes, alreadyThere: alreadyThere,
                                       message: message), io)
        }

        guard let text = String(data: data, encoding: .utf8) else { return io.failure("\(source) is not UTF-8 text") }
        if !io.json {
            io.err("Waiting for the user to answer the window \(target.name) is showing (up to \(Int(wait)) s)…\n")
        }
        let request = AgentIPC.ChangeRequest(requestID: UUID().uuidString, configPath: configPath, targetPID: target.pid,
                                             clientPID: env.pid, action: action, source: source, config: text,
                                             strict: strict, force: force)
        return reportAnswer(env.ipc.change(request, wait: wait), target: target, action: action, source: source, wait: wait,
                            strict: strict,
                            checked: Checked(warnings: report.warnings, notes: report.notes, newWarnings: newWarnings,
                                             newNotes: newNotes, alreadyThere: alreadyThere), env, io)
    }

    /// What the command line's own check of the file found, for the output.
    /// `cli wait` did not check anything and has none.
    private struct Checked {
        var warnings: [ConfigIssue] = []
        var notes: [ConfigIssue] = []
        /// Only what this change brought in.
        var newWarnings: [ConfigIssue] = []
        var newNotes: [ConfigIssue] = []
        var alreadyThere = 0
    }

    /// The running app's answer to a config handed to it, as the command's
    /// output. Shared by `apply`, `rollback` and `wait`.
    ///
    ///     no answer in time → exit 1. The window stays open in the app; say so,
    ///                         and that `cli wait` gets the answer.
    ///     the app quit      → exit 1
    ///     applied           → exit 0, with the backup and how to undo
    ///     unchanged         → exit 0
    ///     cancelled, busy, invalid, failed, nothing → exit 1, saying which
    private static func reportAnswer(_ outcome: AgentIPC.ChangeOutcome, target: AgentIPC.Instance, action: String,
                                     source: String, wait: TimeInterval, strict: Bool, checked: Checked,
                                     _ env: AgentCLIEnvironment, _ io: Output) -> Int32 {
        let location = env.location
        let waitCommand = "\"\(env.cliPath)\" cli wait"
        switch outcome {
        case .noAnswer:
            return io.failure("the user has not answered the window \(target.name) is showing (waited \(Int(wait)) s). Nothing was changed so far. The window stays open until the user answers it, and what they answer then takes effect. Tell the user to look for \(target.name)'s window and click Change or Cancel, then run \(waitCommand) to get their answer. Do not run apply or rollback again for this.")
        case .appQuit:
            return io.failure("\(target.name) quit before the user answered. Nothing was changed.")
        case .answered(let reply):
            // `wait` learns from the answer what had been asked.
            let action = reply.action ?? action
            let source = reply.source ?? source
            let verb = action == "rollback" ? "Restored" : "Applied"
            switch reply.status {
            case .applied:
                log.info("\(action): \(target.name) (pid \(target.pid)) put \(source) in place" + (reply.backup.map { ", previous version kept as \(URL(fileURLWithPath: $0).lastPathComponent)" } ?? ""))
                let undo = reply.backup.map { "\"\(env.cliPath)\" cli rollback \(URL(fileURLWithPath: $0).lastPathComponent)" }
                var message = "\(verb) \(source) to \(location.configURL.path): the user agreed in \(target.name)'s window."
                if let backup = reply.backup { message += "\nThe previous version is kept as \(backup)." }
                message += "\n\(target.name) (pid \(target.pid)) is using the new config now. It did not restart."
                if let undo { message += "\nTo undo: \(undo)" }
                return finish(ChangeOutput(ok: true, action: action, config: location.configURL.path, source: source,
                                           backup: reply.backup, changed: true, reloaded: [reply.instance], running: true,
                                           undo: undo, warnings: checked.newWarnings, notes: checked.newNotes,
                                           alreadyThere: checked.alreadyThere, message: message), io)
            case .unchanged:
                return finish(ChangeOutput(ok: true, action: action, config: location.configURL.path, source: source,
                                           backup: nil, changed: false, running: true, undo: nil,
                                           warnings: checked.warnings, notes: checked.notes,
                                           message: "The config is already exactly this; nothing to do."), io)
            case .cancelled:
                return io.failure("the user declined the change in \(target.name)'s window. Nothing was changed. Ask the user what they want before trying again.")
            case .busy:
                return io.failure("\(target.name) is still showing its window about an earlier, different config change, and the user has not answered it. Nothing was changed. Ask the user to answer that window (\(waitCommand) waits for the answer), then run this command again.")
            case .nothing:
                return io.failure("there is nothing to wait for: \(target.name) is not showing a window about a config change, and no answer is waiting to be collected. `cli info` shows the config in use.")
            case .invalid:
                let issues = reply.issues ?? []
                let appReport = ConfigValidator.Report(issues: issues)
                if io.json {
                    _ = io.emit(ValidateOutput(file: source, ok: false, strict: strict, errors: appReport.errors,
                                               warnings: appReport.warnings, notes: appReport.notes))
                } else {
                    io.out(describe(appReport, file: source, strict: strict))
                    io.out("\(target.name) checked the file again and refused it. Nothing was changed.\n")
                }
                return 1
            case .failed:
                return io.failure("the user agreed, but \(target.name) could not put the config in place: \(reply.message ?? "unknown error"). Check the config with `cli info`.")
            }
        }
    }

    /// `wait`: an `apply` or `rollback` stopped waiting before the user
    /// answered. The app's window is still open, or the user has answered it
    /// meanwhile; either way the answer is in the running app, and this gets it.
    ///
    ///     ask which copies of the app are running
    ///         one has its window open → wait for the answer, as apply does
    ///         one has an answer nobody collected → print it
    ///         neither → nothing to wait for
    private static func wait(_ args: inout Arguments, _ env: AgentCLIEnvironment, _ io: Output) -> Int32 {
        guard let wait = waitOption(&args, env) else { return io.usageError("--wait takes a number of seconds, 5 or more") }
        if let extra = args.leftover() { return io.usageError("wait does not take \(extra)") }
        guard env.canReachApp else { return io.failure(cannotReachApp("wait")) }
        let configPath = AgentIPC.canonicalPath(env.location.resolvedURL)
        let instances = env.ipc.ping(configPath: configPath)
        if let refusal = unusableCopies(answered: instances, env) { return io.failure(refusal) }
        guard let target = instances.first(where: { $0.openRequest != nil }) else {
            return io.failure("there is nothing to wait for: " + (instances.isEmpty ? "\(Brand.name) is not running." : "\(Brand.name) is not showing a window about a config change, and no answer is waiting to be collected.") + " `cli info` shows the config in use.")
        }
        if target.openRequest == "asking", !io.json {
            io.err("Waiting for the user to answer the window \(target.name) is showing (up to \(Int(wait)) s)…\n")
        }
        let request = AgentIPC.WaitRequest(requestID: UUID().uuidString, configPath: configPath,
                                           targetPID: target.pid, clientPID: env.pid)
        return reportAnswer(env.ipc.wait(request, wait: wait), target: target, action: "apply",
                            source: "the config that was handed over", wait: wait, strict: false, checked: Checked(), env, io)
    }

    /// `reload` (and its old name, `restart`): the config file was edited in
    /// place; have every running copy read it again. Nothing restarts.
    private static func reload(_ args: inout Arguments, _ env: AgentCLIEnvironment, _ io: Output, command: String) -> Int32 {
        let force = args.flag("--force")
        if let extra = args.leftover() { return io.usageError("\(command) does not take \(extra)") }
        let location = env.location
        guard let data = ConfigFiles.read(location) else { return io.failure("there is no config file at \(location.resolvedURL.path)") }
        let report = ConfigValidator.validate(data: data, env: env.validation)
        if !force, !report.errors.isEmpty {
            io.out(describe(report, file: location.resolvedURL.path, strict: false))
            io.out("Not reloaded: fix the errors first (or add --force).\n")
            return 1
        }
        guard env.canReachApp else { return io.failure(cannotReachApp(command)) }
        let configPath = AgentIPC.canonicalPath(location.resolvedURL)
        let replies = env.ipc.reload(configPath: configPath)
        if let refusal = unusableCopies(answered: replies.map(\.instance), env) { return io.failure(refusal) }
        guard !replies.isEmpty else {
            return finish(ChangeOutput(ok: true, action: command, config: location.configURL.path, source: nil, backup: nil,
                                       changed: false, running: false, undo: nil,
                                       warnings: report.warnings, notes: report.notes,
                                       message: "\(Brand.name) is not running; it reads the config the next time it starts."), io)
        }
        let done = replies.filter { $0.readable != false }.map(\.instance)
        let refused = replies.filter { $0.readable == false }.map(\.instance)
        var lines: [String] = []
        if !done.isEmpty {
            lines.append(done.map { "\($0.name) (pid \($0.pid))" }.joined(separator: ", ")
                         + " read the config again and is using it now. Nothing restarted.")
        }
        if !refused.isEmpty {
            lines.append(refused.map { "\($0.name) (pid \($0.pid))" }.joined(separator: ", ")
                         + " could not read the file as a config and kept the settings it had.")
        }
        return finish(ChangeOutput(ok: refused.isEmpty, action: command, config: location.configURL.path, source: nil,
                                   backup: nil, changed: false, reloaded: done, running: true, undo: nil,
                                   warnings: report.warnings, notes: report.notes,
                                   message: lines.joined(separator: "\n")), io)
    }

    /// The same JSON document, however it is laid out. Two missing files are
    /// the same; a file that cannot be read as JSON is compared byte for byte.
    static func sameSettings(_ a: Data?, _ b: Data?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        if a == b { return true }
        guard let x = try? JSONDecoder().decode(JSONValue.self, from: a),
              let y = try? JSONDecoder().decode(JSONValue.self, from: b) else { return false }
        return x == y
    }

    /// A copy of the app that cannot take a config from this command line:
    /// one that is running but did not answer (from before there was a command
    /// line), or one that answers but expects the command line to write the
    /// file itself (from before the app did that). Writing the file under
    /// either is not safe: it would write its old settings back on its next save.
    private static func unusableCopies(answered: [AgentIPC.Instance], _ env: AgentCLIEnvironment) -> String? {
        let silent = env.ipc.runningProcesses().filter { p in !answered.contains { $0.pid == p.pid } }
            .map { "\($0.bundleID) (pid \($0.pid))" }
        let outdated = answered.filter { !$0.takesChanges }.map { "\($0.name) \($0.version) (pid \($0.pid))" }
        guard !silent.isEmpty || !outdated.isEmpty else { return nil }
        let list = (silent + outdated).joined(separator: ", ")
        return "\(list) is running, and is an older version that cannot take a config from this command line. Nothing was changed. Ask the user to quit it (or update it) and run the command again."
    }

    private static func finish(_ output: ChangeOutput, _ io: Output) -> Int32 {
        if io.json {
            _ = io.emit(output)
        } else {
            var text = output.message + "\n"
            for issue in output.warnings { text += "warning  \(issue.path): \(issue.message)\n" }
            for issue in output.notes { text += "note     \(issue.path): \(issue.message)\n" }
            if output.alreadyThere > 0 {
                text += "(\(output.alreadyThere) warning(s)/note(s) the previous config already had are not repeated; `cli validate` lists every one.)\n"
            }
            io.out(text)
        }
        return output.ok ? 0 : 1
    }

    // MARK: - backups

    private static func backups(_ args: inout Arguments, _ env: AgentCLIEnvironment, _ io: Output) -> Int32 {
        if let extra = args.leftover() { return io.usageError("backups takes no \(extra)") }
        let list = ConfigFiles.backups(env.location)
        if io.json { return io.emit(list) }
        if list.isEmpty {
            io.out("No backups yet. `cli apply` keeps one each time it replaces the config.\n")
        } else {
            io.out("Newest first, in \(env.location.backupDirectory.path):\n"
                   + list.map { "  \($0.file)  \($0.created)  \($0.bytes) bytes" }.joined(separator: "\n")
                   + "\nRestore one with: cli rollback <file>  (no file = the newest)\n")
        }
        return 0
    }

    // MARK: - providers / languages

    private static func providers(_ args: inout Arguments, _ env: AgentCLIEnvironment, _ io: Output) -> Int32 {
        if let extra = args.leftover() { return io.usageError("providers takes no \(extra)") }
        let list = env.providers()
        if io.json { return io.emit(list) }
        var lines: [String] = []
        for p in list {
            let key = !p.needsKey ? "no key needed" : (p.hasKey.map { $0 ? "key saved" : "no key saved" } ?? "key unknown")
            lines.append("\(p.id)  —  \(p.name), \(p.format) format, \(key)")
            lines.append("    default model: \(p.defaultModel.isEmpty ? "(none)" : p.defaultModel)   address: \(p.defaultURL.isEmpty ? "(set custom.apiURL)" : p.defaultURL)")
            lines.append("    thinking: \(p.thinking.map { $0.isEmpty ? "\"\"" : $0 }.joined(separator: ", "))")
        }
        io.out(lines.joined(separator: "\n") + "\n")
        return 0
    }

    private struct LanguageInfo: Codable { let id: String; let name: String }

    private static func languages(_ args: inout Arguments, _ env: AgentCLIEnvironment, _ io: Output) -> Int32 {
        if let extra = args.leftover() { return io.usageError("languages takes no \(extra)") }
        let english = Locale(identifier: "en")
        let list = BilibiliTranslator.languages.map {
            LanguageInfo(id: $0.id, name: english.localizedString(forIdentifier: $0.id) ?? $0.id)
        }
        if io.json { return io.emit(list) }
        io.out("Target languages of the Bilibili engine (\"engine\": \"bilibili\"):\n"
               + list.map { "  \($0.id)\t\($0.name)" }.joined(separator: "\n")
               + "\nWithout an engine, systemTranslate uses macOS's own translator (macOS 15+), which takes the same kind of ids (zh, zh-TW, en, en-GB, ja, fr…).\n")
        return 0
    }

    // MARK: - install-skill

    private static func installSkill(_ args: inout Arguments, _ env: AgentCLIEnvironment, _ io: Output) -> Int32 {
        var agents: [SkillAgent] = []
        while let name = args.value("--agent") {
            guard let agent = SkillAgent(rawValue: name.lowercased()) else {
                return io.usageError("unknown agent \"\(name)\"; one of \(SkillAgent.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            agents.append(agent)
        }
        if let extra = args.leftover() { return io.usageError("install-skill does not take \(extra)") }
        do {
            let result = try SkillInstaller.install(agents: agents.isEmpty ? nil : agents,
                                                    source: env.skillDirectory, home: env.home)
            if io.json { return io.emit(result) }
            var lines = ["Installed the skill at \(result.installedDirectory)"]
            for link in result.links where link.status != .notDetected {
                switch link.status {
                case .linked:       lines.append("  linked for \(link.agent.displayName): \(link.path)")
                case .keptExisting: lines.append("  left alone for \(link.agent.displayName): \(link.path) is a folder that is not a link to it")
                case .notDetected:  break
                }
            }
            if result.linkedAgents.isEmpty { lines.append("  no agent's skills folder was found; agents that read ~/.agents/skills see it there") }
            io.out(lines.joined(separator: "\n") + "\n")
            return 0
        } catch {
            return io.failure(error.localizedDescription
                              + (env.sandboxed ? " This command runs inside a sandbox, which may be what stopped it: run it again outside the sandbox." : ""))
        }
    }

    // MARK: - prompt

    private struct PromptOutput: Codable { let language: String; let prompt: String }

    private static func prompt(_ args: inout Arguments, _ env: AgentCLIEnvironment, _ io: Output) -> Int32 {
        let lang = args.value("--lang")
        let request = args.value("--request")
        if let extra = args.leftover() { return io.usageError("prompt does not take \(extra)") }
        let language: AgentPrompt.Language
        switch lang?.lowercased() {
        case nil:
            let configured = ConfigFiles.read(env.location)
                .flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }?[path: "general.language"]?.stringValue
            language = .current(configLanguage: configured)
        case "zh", "zh-hans", "zh-cn": language = .zh
        case "en": language = .en
        default: return io.usageError("--lang is zh or en")
        }
        let text = AgentPrompt.build(language, paths: paths(env), request: request)
        if io.json { return io.emit(PromptOutput(language: language.rawValue, prompt: text)) }
        io.out(text + "\n")
        return 0
    }

    static func paths(_ env: AgentCLIEnvironment) -> AgentPrompt.Paths {
        AgentPrompt.Paths(skillFile: env.skillDirectory.appendingPathComponent("SKILL.md").path,
                          cli: env.cliPath, config: env.location.configURL.path)
    }

    // MARK: - Plumbing

    private static func fileURL(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    /// The arguments left to read. Options may come anywhere.
    struct Arguments {
        private var items: [String]
        init(_ items: [String]) { self.items = items }

        mutating func flag(_ name: String) -> Bool {
            guard let i = items.firstIndex(of: name) else { return false }
            items.remove(at: i)
            return true
        }

        /// `--name value` or `--name=value`.
        mutating func value(_ name: String) -> String? {
            if let i = items.firstIndex(of: name), i + 1 < items.count {
                let value = items[i + 1]
                items.removeSubrange(i...(i + 1))
                return value
            }
            if let i = items.firstIndex(where: { $0.hasPrefix(name + "=") }) {
                let value = String(items[i].dropFirst(name.count + 1))
                items.remove(at: i)
                return value
            }
            return nil
        }

        /// The next positional argument.
        mutating func next() -> String? {
            guard let i = items.firstIndex(where: { !$0.hasPrefix("--") }) else { return nil }
            return items.remove(at: i)
        }

        /// Whatever was not read, as a phrase for an error message.
        func leftover() -> String? {
            items.isEmpty ? nil : items.map { "\"\($0)\"" }.joined(separator: " ")
        }
    }

    struct Output {
        let json: Bool
        let out: (String) -> Void
        let err: (String) -> Void

        func emit<T: Encodable>(_ value: T) -> Int32 {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let text = (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            out(text + "\n")
            return 0
        }

        private struct Failure: Codable { let ok: Bool; let error: String }

        func failure(_ message: String) -> Int32 {
            if json { _ = emit(Failure(ok: false, error: message)) } else { err("error: \(message)\n") }
            return 1
        }

        func usageError(_ message: String) -> Int32 {
            if json { _ = emit(Failure(ok: false, error: message)) } else { err("error: \(message)\n") }
            return 2
        }
    }
}
