import AppKit

/// The running app's side of `AgentIPC`: answers `cli info`, and is the one
/// that puts a config from `cli apply` in place — after asking the user.
///
///     ping    → answer pong (pid, version, config path, what this copy understands)
///     change  → addressed to this copy:
///               already asking about another one → answer busy
///               the config does not pass the check → answer invalid, show nothing
///               write out any change still waiting to be saved
///               nothing would change → answer unchanged
///               show what would change (`ConfigChangeWindow`) and wait:
///                   "Replace" → back up the file, write the new one, bring the app
///                               in line with it (`AppState.syncFromConfig`, no
///                               restart), tell the other running copies, answer applied
///                   "Cancel"  → answer cancelled
///                   the command line gave up (`cancel`) or is gone → close the window
///     reload  → read the file again (edited in place), bring the app in line
///               with it, answer reloaded
///     changed → another running copy replaced the file: read it again
///
/// Every request names the config file it is about; one for a different file
/// (a CLI run with `--config`) is ignored. A distributed notification can be
/// posted by any process, so nothing is replaced without the user's answer.
/// See `docs/agent-config-flow.html`.
final class AgentIPCServer {

    private static let log = FileLog("AgentIPC")

    private let appState: AppState
    private var observers: [NSObjectProtocol] = []

    /// The change the user is being asked about, and the timer that notices
    /// when the command line waiting for the answer is gone.
    private var pending: (request: AgentIPC.ChangeRequest, data: Data, window: ConfigChangeWindow, watch: Timer)?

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
        on(AgentIPC.Wire.cancel, AgentIPC.Request.self) { [weak self] in self?.cancel($0) }
        on(AgentIPC.Wire.reload, AgentIPC.Request.self) { [weak self] in self?.reload($0) }
        on(AgentIPC.Wire.changed, AgentIPC.Changed.self) { [weak self] in self?.changedElsewhere($0) }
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
                          protocolVersion: AgentIPC.protocolVersion)
    }

    // MARK: - ping

    private func ping(_ request: AgentIPC.Request) {
        guard request.configPath == configPath else { return }
        AgentIPC.post(AgentIPC.Wire.pong,
                      AgentIPC.userInfo(AgentIPC.Reply(requestID: request.requestID, instance: instance())))
    }

    // MARK: - change

    private func answer(_ request: AgentIPC.ChangeRequest, _ status: AgentIPC.ChangeStatus,
                        backup: String? = nil, issues: [ConfigIssue]? = nil, message: String? = nil) {
        Self.log.info("\(request.action) from the command line (pid \(request.clientPID)): \(status.rawValue)")
        AgentIPC.post(AgentIPC.Wire.changeResult,
                      AgentIPC.userInfo(AgentIPC.ChangeReply(requestID: request.requestID, instance: instance(),
                                                             status: status, backup: backup, issues: issues,
                                                             message: message)))
    }

    private func change(_ request: AgentIPC.ChangeRequest) {
        guard request.configPath == configPath, request.targetPID == pid else { return }
        guard pending == nil else { return answer(request, .busy) }

        let data = Data(request.config.utf8)
        let report = ConfigValidator.validate(data: data, env: .live)
        guard let new = try? JSONDecoder().decode(JSONValue.self, from: data), new.objectValue != nil,
              request.force || report.passes(strict: request.strict) else {
            return answer(request, .invalid, issues: report.issues)
        }

        // A change made in the settings window a moment ago may still be
        // waiting to be saved. Written now, it is in the file the backup is
        // made from and in what the window compares the new config against.
        ConfigStore.shared.flush()
        let summary = ConfigChangeSummary.between(ConfigStore.shared.document, new)
        guard !summary.isEmpty else { return answer(request, .unchanged) }

        let window = ConfigChangeWindow(summary: summary, action: request.action, source: request.source) { [weak self] replace in
            self?.decided(replace: replace)
        }
        // The window is only worth answering while a command line waits for
        // the answer. One that was killed (an agent's time limit) cannot send
        // `cancel`, so its process is watched.
        let client = request.clientPID
        let watch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard kill(client, 0) != 0, errno != EPERM else { return }
            self?.dismiss(why: "the command line that asked (pid \(client)) is gone")
        }
        pending = (request, data, window, watch)
        Self.log.info("\(request.action) from the command line (pid \(client)): asking the user about \(summary.lines.count) change(s)")
        window.show()
    }

    private func decided(replace: Bool) {
        guard let pending else { return }
        pending.watch.invalidate()
        self.pending = nil
        let request = pending.request
        guard replace else { return answer(request, .cancelled) }
        do {
            // Again: a setting changed while the window was open belongs in the backup.
            ConfigStore.shared.flush()
            let backup = try ConfigFiles.backUpCurrent(.live)
            try ConfigStore.shared.replaceDocument(with: pending.data)
            appState.syncFromConfig()
            AgentIPC.post(AgentIPC.Wire.changed,
                          AgentIPC.userInfo(AgentIPC.Changed(configPath: configPath, pid: pid)))
            answer(request, .applied, backup: backup?.path)
        } catch {
            Self.log.error("could not put the new config in place: \(error)")
            answer(request, .failed, message: error.localizedDescription)
        }
    }

    /// Close the window without an answer: nobody is waiting for one.
    private func dismiss(why: String) {
        guard let pending else { return }
        pending.watch.invalidate()
        self.pending = nil
        pending.window.close()
        Self.log.info("closed the config change window without an answer: \(why)")
    }

    private func cancel(_ request: AgentIPC.Request) {
        guard let pending, pending.request.requestID == request.requestID else { return }
        dismiss(why: "the command line stopped waiting")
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

    private func changedElsewhere(_ message: AgentIPC.Changed) {
        guard message.configPath == configPath, message.pid != pid else { return }
        Self.log.info("another running copy (pid \(message.pid)) replaced the config — reading it again")
        readAgain()
    }
}
