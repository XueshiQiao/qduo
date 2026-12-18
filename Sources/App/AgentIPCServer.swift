import AppKit
import PluginModel

/// The running app's side of `AgentIPC`: answers `cli info`, and is the one
/// that puts a config from `cli apply` in place — after asking the user.
///
///     ping    → answer pong (pid, version, config path, what this copy understands)
///     change  → addressed to this copy:
///               the window is open about this very change (the agent ran the
///                   command again) → that command line waits for the answer now
///               the window is open about another change → answer busy
///               the config does not pass the check → answer invalid, show nothing
///               write out any change still waiting to be saved
///               nothing would change → answer unchanged
///               show what would change (`ConfigChangeWindow`) and wait:
///                   "Change" → back up the file, write the new one, bring the app
///                              in line with it (`AppState.syncFromConfig`, no
///                              restart), tell the other running copies, answer applied
///                   "Cancel" → answer cancelled
///     stopped-waiting → the command line's time was up. The window stays.
///     wait    → `cli wait`: the window is still open → that command line waits now
///               the user answered when nobody was waiting → that answer
///               neither → answer nothing
///     reload  → read the file again (edited in place), bring the app in line
///               with it, answer reloaded
///     changed → another running copy replaced the file: read it again
///
/// The window is the user's to answer and stays until they do: it is not
/// closed when the command line stops waiting or is killed (an agent puts a
/// time limit on a command; the user may be away for longer). An answer given
/// when no command line was waiting takes effect all the same, and is kept
/// here, in memory, for `cli wait`.
///
/// Every request names the config file it is about; one for a different file
/// (a CLI run with `--config`) is ignored. A distributed notification can be
/// posted by any process, so nothing is changed without the user's answer.
/// See `docs/agent-config-flow.html`.
final class AgentIPCServer {

    private static let log = FileLog("AgentIPC")

    private let appState: AppState
    private var observers: [NSObjectProtocol] = []

    /// The change the user is being asked about. `waiting`: a command line
    /// said it waits for the answer and has not said it stopped.
    private var pending: (request: AgentIPC.ChangeRequest, data: Data, window: ConfigChangeWindow, waiting: Bool)?

    /// The user's answer to the last window, and whether a command line was
    /// there to hear it. One that nobody heard is what `cli wait` collects.
    private var lastAnswer: (reply: AgentIPC.ChangeReply, heard: Bool)?

    init(appState: AppState) {
        self.appState = appState
    }

    func start() {
        let center = DistributedNotificationCenter.default()
        func on<T: Decodable>(_ name: Notification.Name, _ type: T.Type, _ handle: @escaping (T) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let message = AgentIPC.decode(type, note) else { return }
                handle(message)
            })
        }
        on(AgentIPC.Wire.ping, AgentIPC.Request.self) { [weak self] in self?.ping($0) }
        on(AgentIPC.Wire.change, AgentIPC.ChangeRequest.self) { [weak self] in self?.change($0) }
        on(AgentIPC.Wire.stoppedWaiting, AgentIPC.Request.self) { [weak self] in self?.stoppedWaiting($0) }
        on(AgentIPC.Wire.wait, AgentIPC.WaitRequest.self) { [weak self] in self?.wait($0) }
        on(AgentIPC.Wire.reload, AgentIPC.Request.self) { [weak self] in self?.reload($0) }
        on(AgentIPC.Wire.changed, AgentIPC.Changed.self) { [weak self] in self?.changedElsewhere($0) }
        on(AgentIPC.Wire.plugin, AgentIPC.PluginRequest.self) { [weak self] in self?.plugin($0) }
        on(AgentIPC.Wire.pluginsChanged, AgentIPC.Changed.self) { [weak self] in
            // Release and Debug share the plugins folder and its record.
            guard let self, $0.pid != self.pid else { return }
            PluginRuntime.shared.reload()
        }
    }

    deinit {
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
    }

    private var configPath: String { AgentIPC.canonicalPath(ConfigStore.shared.resolvedFileURL) }
    private var pid: Int32 { ProcessInfo.processInfo.processIdentifier }

    /// The settings window, not a popup panel or the onboarding guide.
    private var settingsWindowVisible: Bool {
        NSApp.windows.contains { $0.isVisible && $0.identifier?.rawValue == MainWindowController.windowIdentifier }
    }

    private func instance() -> AgentIPC.Instance {
        AgentIPC.Instance(pid: pid, bundleID: Brand.bundleID, name: Brand.name,
                          version: Brand.version, build: Brand.build,
                          executable: Bundle.main.executableURL?.path ?? "",
                          configPath: configPath, windowVisible: settingsWindowVisible,
                          protocolVersion: AgentIPC.protocolVersion,
                          openRequest: pending != nil ? "asking" : (lastAnswer?.heard == false ? "answered" : nil))
    }

    // MARK: - ping

    private func ping(_ request: AgentIPC.Request) {
        guard request.configPath == configPath else { return }
        AgentIPC.post(AgentIPC.Wire.pong,
                      AgentIPC.userInfo(AgentIPC.Reply(requestID: request.requestID, instance: instance())))
    }

    // MARK: - change

    @discardableResult
    private func answer(_ request: AgentIPC.ChangeRequest, _ status: AgentIPC.ChangeStatus,
                        backup: String? = nil, issues: [ConfigIssue]? = nil, message: String? = nil) -> AgentIPC.ChangeReply {
        Self.log.info("\(request.action) from the command line (pid \(request.clientPID)): \(status.rawValue)")
        let reply = AgentIPC.ChangeReply(requestID: request.requestID, instance: instance(), status: status,
                                         backup: backup, issues: issues, message: message,
                                         action: request.action, source: request.source)
        AgentIPC.post(AgentIPC.Wire.changeResult, AgentIPC.userInfo(reply))
        return reply
    }

    private func change(_ request: AgentIPC.ChangeRequest) {
        guard request.configPath == configPath, request.targetPID == pid else { return }
        if var open = pending {
            // The window is still open. The same request again (an agent ran
            // the command a second time): that command line waits for the
            // answer now. A different one has to wait its turn.
            guard open.request.action == request.action, open.request.config == request.config else {
                answer(request, .busy)
                return
            }
            open.request = request
            open.waiting = true
            pending = open
            Self.log.info("\(request.action) from the command line (pid \(request.clientPID)): the window about it is already open")
            open.window.show()
            return
        }

        let data = Data(request.config.utf8)
        let report = ConfigValidator.validate(data: data, env: .live)
        guard let new = try? JSONDecoder().decode(JSONValue.self, from: data), new.objectValue != nil,
              request.force || report.passes(strict: request.strict) else {
            answer(request, .invalid, issues: report.issues)
            return
        }

        // A change made in the settings window a moment ago may still be
        // waiting to be saved. Written now, it is in the file the backup is
        // made from and in what the window compares the new config against.
        ConfigStore.shared.flush()
        let summary = ConfigChangeSummary.between(ConfigStore.shared.document, new)
        guard !summary.isEmpty else {
            answer(request, .unchanged)
            return
        }

        let window = ConfigChangeWindow(summary: summary, action: request.action, source: request.source) { [weak self] change in
            self?.decided(change: change)
        }
        pending = (request, data, window, true)
        // An answer to an earlier window that nobody collected is about a
        // config this one is no longer compared against.
        lastAnswer = nil
        Self.log.info("\(request.action) from the command line (pid \(request.clientPID)): asking the user about \(summary.lines.count) change(s)")
        window.show()
    }

    private func decided(change: Bool) {
        guard let pending else { return }
        self.pending = nil
        let request = pending.request
        // A command line that was killed (an agent's time limit) could not say
        // it stopped waiting, so its process is looked at.
        let heard = pending.waiting && (kill(request.clientPID, 0) == 0 || errno == EPERM)
        let reply: AgentIPC.ChangeReply
        if !change {
            reply = answer(request, .cancelled)
        } else {
            do {
                // Again: a setting changed while the window was open belongs in the backup.
                ConfigStore.shared.flush()
                let backup = try ConfigFiles.backUpCurrent(.live)
                try ConfigStore.shared.replaceDocument(with: pending.data)
                appState.syncFromConfig()
                AgentIPC.post(AgentIPC.Wire.changed,
                              AgentIPC.userInfo(AgentIPC.Changed(configPath: configPath, pid: pid)))
                reply = answer(request, .applied, backup: backup?.path)
            } catch {
                Self.log.error("could not put the new config in place: \(error)")
                reply = answer(request, .failed, message: error.localizedDescription)
            }
        }
        lastAnswer = (reply, heard)
        if !heard { Self.log.info("no command line was waiting for that answer — kept for `cli wait`") }
    }

    /// The command line's time was up. The window stays; the answer, when it
    /// comes, is kept for `cli wait`.
    private func stoppedWaiting(_ request: AgentIPC.Request) {
        if var open = pending, open.request.requestID == request.requestID {
            open.waiting = false
            pending = open
            Self.log.info("the command line stopped waiting; the window stays open")
        } else if var last = lastAnswer, last.reply.requestID == request.requestID {
            // The answer and the command line's time limit crossed.
            last.heard = false
            lastAnswer = last
        }
    }

    // MARK: - wait

    private func wait(_ request: AgentIPC.WaitRequest) {
        guard request.configPath == configPath, request.targetPID == pid else { return }
        if var open = pending {
            open.request.requestID = request.requestID
            open.request.clientPID = request.clientPID
            open.waiting = true
            pending = open
            Self.log.info("wait from the command line (pid \(request.clientPID)): the window is still open")
            open.window.show()
        } else if var last = lastAnswer, !last.heard {
            last.reply.requestID = request.requestID
            last.heard = true
            lastAnswer = last
            Self.log.info("wait from the command line (pid \(request.clientPID)): handing over the answer nobody heard (\(last.reply.status.rawValue))")
            AgentIPC.post(AgentIPC.Wire.changeResult, AgentIPC.userInfo(last.reply))
        } else {
            AgentIPC.post(AgentIPC.Wire.changeResult,
                          AgentIPC.userInfo(AgentIPC.ChangeReply(requestID: request.requestID, instance: instance(),
                                                                 status: .nothing)))
        }
    }

    // MARK: - reload

    /// Read the file again and bring the app in line with it. Returns false
    /// when the file could not be read as a config.
    @discardableResult
    private func readAgain() -> Bool {
        switch ConfigStore.shared.reloadFromDisk() {
        case .unreadable: return false
        case .unchanged:  return true
        case .reloaded:
            appState.syncFromConfig()
            return true
        }
    }

    private func reload(_ request: AgentIPC.Request) {
        guard request.configPath == configPath else { return }
        let readable = readAgain()
        Self.log.info("reload from the command line: \(readable ? "read the config again" : "the file is not a readable config")")
        AgentIPC.post(AgentIPC.Wire.reloaded,
                      AgentIPC.userInfo(AgentIPC.Reply(requestID: request.requestID, instance: instance(), readable: readable)))
    }

    // MARK: Plugins

    /// `cli plugin …` (docs/plugin-system.html, section 13). Only this copy
    /// writes the plugins folder; install, development mode and uninstall always
    /// ask the user first (`PluginConfirmWindow`), with no way to skip it.
    private func plugin(_ request: AgentIPC.PluginRequest) {
        guard request.configPath == configPath, request.targetPID == pid else { return }
        Self.log.info("plugin \(request.op) requested")
        let runtime = PluginRuntime.shared
        let send: (AppReplyText) -> Void = { [weak self] result in
            guard let self else { return }
            let reply: AgentIPC.PluginReply
            switch result {
            case .done(let message):
                reply = AgentIPC.PluginReply(requestID: request.requestID, outcome: "done", message: message)
                if ["install", "dev", "dev-stop", "uninstall"].contains(request.op) {
                    AgentIPC.post(AgentIPC.Wire.pluginsChanged,
                                  AgentIPC.userInfo(AgentIPC.Changed(configPath: self.configPath, pid: self.pid)))
                }
            case .declined:
                reply = AgentIPC.PluginReply(requestID: request.requestID, outcome: "declined", message: "")
            case .failed(let message):
                reply = AgentIPC.PluginReply(requestID: request.requestID, outcome: "failed", message: message)
            }
            AgentIPC.post(AgentIPC.Wire.pluginResult, AgentIPC.userInfo(reply))
        }
        switch request.op {
        case "install":     runtime.install(path: request.argument, reply: send)
        case "dev":         runtime.startDevelopment(folder: request.argument, reply: send)
        case "dev-stop":    runtime.stopDevelopment(id: request.argument, reply: send)
        case "dev-restart": runtime.restartDevelopment(id: request.argument, reply: send)
        case "uninstall":   runtime.uninstall(id: request.argument, reply: send)
        case "list":
            runtime.list { infos in
                let listings = infos.map {
                    AgentIPC.PluginListingWire(id: $0.id.rawValue, version: $0.installed.version.description,
                                               mode: $0.installed.mode == .development ? "development" : "installed",
                                               state: $0.state.text)
                }
                AgentIPC.post(AgentIPC.Wire.pluginResult,
                              AgentIPC.userInfo(AgentIPC.PluginReply(requestID: request.requestID, outcome: "done",
                                                                     message: "", listings: listings)))
            }
        case "log-path":
            if case .success(let id) = PluginID.parse(request.argument) { send(.done(PluginPaths.log(id).path)) } else { send(.failed("not a plugin id")) }
        default:
            send(.failed("unknown plugin request \"\(request.op)\""))
        }
    }

    private func changedElsewhere(_ message: AgentIPC.Changed) {
        guard message.configPath == configPath, message.pid != pid else { return }
        Self.log.info("another running copy (pid \(message.pid)) replaced the config — reading it again")
        readAgain()
    }
}
