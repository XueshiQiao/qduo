import Foundation

/// How the command line talks to a running copy of the app, over
/// `DistributedNotificationCenter`.
///
/// The running app is the only one that writes the config while it runs. The
/// command line hands it the new config and prints the answer:
///
///     CLI sends ping          → every running app that reads this config file answers pong
///     CLI sends change        → to ONE of them, by pid: the whole new config
///     that app                → checks it, shows what would change, asks the user;
///                               on "Change": backs up, writes, brings itself in
///                               line with it (no restart), sends `changed`
///     that app sends result   → applied / cancelled / invalid / unchanged / busy / failed
///     any other running app   → on `changed`, reads the file again
///     CLI sends stopped-waiting → its time was up. The window STAYS: it is the
///                               user's to answer, however long that takes. The
///                               app keeps the answer for whoever asks next.
///     CLI sends wait          → `cli wait`: wait for the window that is still
///                               open, or get the answer nobody was there to hear
///     CLI sends reload        → every app reads a file edited in place, answers reloaded
///
/// Release and Debug builds read the same config file, so both answer a ping.
/// Every message carries the config file's resolved path, and an app whose
/// file is a different one ignores it.
///
/// A distributed notification is a broadcast any process can post, which is
/// why the app asks the user before changing anything, however the request
/// looks. See `docs/agent-config-flow.html`.
enum AgentIPC {

    /// What a running app understands. 2: it takes a whole config in a
    /// `change` message. A copy that reports nothing is from before that (it
    /// expected the command line to write the file and then restarted).
    /// 3: it also answers `plugin` requests.
    static let protocolVersion = 3

    /// How long the command line waits for the user to answer the app's
    /// window, unless `--wait` says otherwise. Under two minutes, the usual
    /// limit an agent puts on one command. Only the command line stops
    /// waiting then; the window stays until the user answers it.
    static let defaultWait: TimeInterval = 100

    enum Wire {
        static var ping: Notification.Name { name("ping") }
        static var pong: Notification.Name { name("pong") }
        static var change: Notification.Name { name("change") }
        static var changeResult: Notification.Name { name("change-result") }
        static var stoppedWaiting: Notification.Name { name("stopped-waiting") }
        static var wait: Notification.Name { name("wait") }
        static var reload: Notification.Name { name("reload") }
        static var reloaded: Notification.Name { name("reloaded") }
        static var changed: Notification.Name { name("changed") }
        /// `cli plugin install | dev | uninstall | list` and the answer.
        static var plugin: Notification.Name { name("plugin") }
        static var pluginResult: Notification.Name { name("plugin-result") }
        /// One running copy installed or removed a plugin; the others load again.
        static var pluginsChanged: Notification.Name { name("plugins-changed") }

        private static func name(_ suffix: String) -> Notification.Name {
            Notification.Name("\(Brand.baseID).agent.\(suffix)")
        }
    }

    /// `ping`, `reload`, `stopped-waiting`.
    struct Request: Codable, Equatable {
        let requestID: String
        let configPath: String
    }

    /// A running copy of the app, as it describes itself.
    struct Instance: Codable, Equatable {
        let pid: Int32
        let bundleID: String
        let name: String
        let version: String
        let build: String
        let executable: String
        let configPath: String
        /// The settings window is open.
        let windowVisible: Bool
        /// `AgentIPC.protocolVersion` of that copy; nil from one before it.
        var protocolVersion: Int? = nil
        /// `asking`: its window about a config change is open, unanswered.
        /// `answered`: the user answered one after the command line that asked
        /// had stopped waiting, and nobody has collected the answer.
        /// `cli wait` goes to the copy that reports either.
        var openRequest: String? = nil

        /// Whether this copy takes a whole config in a `change` message.
        var takesChanges: Bool { (protocolVersion ?? 1) >= 2 }
    }

    /// `change`: a whole new config for one running copy to put in place.
    struct ChangeRequest: Codable, Equatable {
        var requestID: String
        let configPath: String
        /// The copy that is to handle it; the others ignore the message.
        let targetPID: Int32
        /// The command line process waiting for the answer. When it is gone
        /// by the time the user answers, the app keeps the answer for `cli wait`.
        var clientPID: Int32
        /// `apply` or `rollback`, for the wording of the window.
        let action: String
        /// Where the config came from (a file path), shown to the user.
        let source: String
        /// The whole config file, as text.
        let config: String
        /// Refuse warnings too.
        var strict = false
        /// Put it in place even with errors (a rollback to a backup that no
        /// longer passes).
        var force = false
    }

    /// `wait`: wait for the answer to the window one running copy still has
    /// open, or collect an answer nobody was there to hear.
    struct WaitRequest: Codable, Equatable {
        let requestID: String
        let configPath: String
        let targetPID: Int32
        let clientPID: Int32
    }

    enum ChangeStatus: String, Codable {
        /// The user agreed; the config is in place and in effect.
        case applied
        /// The config already is exactly this.
        case unchanged
        /// The user said no.
        case cancelled
        /// The app's own check refused the config; nothing was shown.
        case invalid
        /// The app's window about a DIFFERENT change is still open.
        case busy
        /// `wait` only: no window is open and no answer is waiting.
        case nothing
        /// The user agreed, but the backup or the write failed.
        case failed
    }

    /// `change-result`.
    struct ChangeReply: Codable, Equatable {
        var requestID: String
        let instance: Instance
        let status: ChangeStatus
        /// The copy kept of the config that was replaced.
        var backup: String? = nil
        /// `invalid`: what the app's check found. `failed`: nil.
        var issues: [ConfigIssue]? = nil
        /// `failed`: what went wrong.
        var message: String? = nil
        /// What was asked (`apply` or `rollback`) and from which file, so that
        /// `cli wait`, which did not send the request, can say what was answered.
        var action: String? = nil
        var source: String? = nil
    }

    /// `changed`: a running copy replaced the config; the others read it again.
    struct Changed: Codable, Equatable {
        let configPath: String
        let pid: Int32
    }

    /// `pong`, `reloaded`.
    struct Reply: Codable {
        let requestID: String
        let instance: Instance
        /// `reloaded` only: false when the file could not be read as a config
        /// and the app kept what it had.
        var readable: Bool? = nil
    }

    /// A plugin request from the command line (docs/plugin-system.html,
    /// section 13). `op`: install, dev, dev-stop, dev-restart, uninstall, list,
    /// log-path. `argument`: the path or the plugin id.
    struct PluginRequest: Codable, Equatable {
        let requestID: String
        let configPath: String
        let targetPID: Int32
        let op: String
        let argument: String
    }

    struct PluginListingWire: Codable, Equatable {
        let id: String
        let version: String
        let mode: String
        let state: String
    }

    /// `outcome`: done, declined, failed.
    struct PluginReply: Codable, Equatable {
        let requestID: String
        let outcome: String
        let message: String
        var listings: [PluginListingWire]? = nil
    }

    // MARK: - Encoding

    static func userInfo<T: Encodable>(_ payload: T) -> [String: Any] {
        let json = (try? JSONEncoder().encode(payload)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return ["payload": json]
    }

    static func decode<T: Decodable>(_ type: T.Type, _ note: Notification) -> T? {
        guard let json = note.userInfo?["payload"] as? String, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func canonicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func post(_ name: Notification.Name, _ info: [String: Any]) {
        // Where a sandbox forbids the notification service, posting can kill
        // the process (`AgentSandbox`); the command line does not get here
        // then, and this keeps it that way.
        guard AgentSandbox.canReachNotificationService else { return }
        DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: info,
                                                                     deliverImmediately: true)
    }
}

/// The command line's side. A protocol so the CLI tests can stand in for the
/// running app.
protocol AgentIPCClient {
    /// Every running copy of the app that reads `configPath`.
    func ping(configPath: String) -> [AgentIPC.Instance]
    /// Hand a whole config to one running copy and wait for its answer.
    func change(_ request: AgentIPC.ChangeRequest, wait: TimeInterval) -> AgentIPC.ChangeOutcome
    /// Wait for the answer to a window that is still open in one running copy,
    /// or collect an answer nobody was there to hear.
    func wait(_ request: AgentIPC.WaitRequest, wait: TimeInterval) -> AgentIPC.ChangeOutcome
    /// Ask every running copy to read the config file again. Returns those
    /// that answered.
    func reload(configPath: String) -> [AgentIPC.Reply]
    /// Hand a plugin request to one running copy and wait for its answer. nil:
    /// no answer in time (a window may still be open) or the app quit.
    func plugin(_ request: AgentIPC.PluginRequest, wait: TimeInterval) -> AgentIPC.PluginReply?
    /// Whether a process is still alive.
    func isRunning(pid: Int32) -> Bool
    /// Every copy of the app the system sees running, Release and Debug,
    /// whether or not it answers — an older version cannot.
    func runningProcesses() -> [AgentIPC.Process]
}

extension AgentIPC {
    struct Process: Codable, Equatable {
        let pid: Int32
        let bundleID: String
    }

    enum ChangeOutcome: Equatable {
        case answered(ChangeReply)
        /// The user has not answered the window yet. The command line stops
        /// waiting; the window stays open, and `cli wait` picks it up again.
        case noAnswer
        /// The app quit while its window was open.
        case appQuit
    }
}

struct LiveAgentIPCClient: AgentIPCClient {

    /// How long to collect answers. Both builds answer within a few
    /// milliseconds when they are running; a quiet window means none is.
    var window: TimeInterval = 0.6

    /// Set by the live environment, which has AppKit (`NSRunningApplication`).
    var processes: () -> [AgentIPC.Process] = { [] }

    func runningProcesses() -> [AgentIPC.Process] { processes() }

    func ping(configPath: String) -> [AgentIPC.Instance] {
        let request = AgentIPC.Request(requestID: UUID().uuidString, configPath: configPath)
        return exchange(send: AgentIPC.Wire.ping, reply: AgentIPC.Wire.pong, request: request)
            .map(\.instance).sorted { $0.pid < $1.pid }
    }

    func reload(configPath: String) -> [AgentIPC.Reply] {
        let request = AgentIPC.Request(requestID: UUID().uuidString, configPath: configPath)
        return exchange(send: AgentIPC.Wire.reload, reply: AgentIPC.Wire.reloaded, request: request)
            .sorted { $0.instance.pid < $1.instance.pid }
    }

    func change(_ request: AgentIPC.ChangeRequest, wait: TimeInterval) -> AgentIPC.ChangeOutcome {
        answer(to: request.requestID, from: request.targetPID, configPath: request.configPath, wait: wait) {
            AgentIPC.post(AgentIPC.Wire.change, AgentIPC.userInfo(request))
        }
    }

    func wait(_ request: AgentIPC.WaitRequest, wait: TimeInterval) -> AgentIPC.ChangeOutcome {
        answer(to: request.requestID, from: request.targetPID, configPath: request.configPath, wait: wait) {
            AgentIPC.post(AgentIPC.Wire.wait, AgentIPC.userInfo(request))
        }
    }

    /// Send a request and wait for the `change-result` that carries its id.
    /// When the time is up the app is told this process stopped waiting, so
    /// that it keeps the user's answer for whoever asks next. Its window stays.
    private func answer(to requestID: String, from targetPID: Int32, configPath: String, wait: TimeInterval,
                        send: () -> Void) -> AgentIPC.ChangeOutcome {
        let center = DistributedNotificationCenter.default()
        var answer: AgentIPC.ChangeReply?
        let observer = center.addObserver(forName: AgentIPC.Wire.changeResult, object: nil, queue: nil) { note in
            guard let reply = AgentIPC.decode(AgentIPC.ChangeReply.self, note),
                  reply.requestID == requestID else { return }
            answer = reply
        }
        defer { center.removeObserver(observer) }
        send()
        let deadline = Date().addingTimeInterval(wait)
        var nextAliveCheck = Date().addingTimeInterval(1)
        while answer == nil, Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.05)))
            if answer == nil, Date() >= nextAliveCheck {
                if !isRunning(pid: targetPID) { return .appQuit }
                nextAliveCheck = Date().addingTimeInterval(1)
            }
        }
        if let answer { return .answered(answer) }
        AgentIPC.post(AgentIPC.Wire.stoppedWaiting,
                      AgentIPC.userInfo(AgentIPC.Request(requestID: requestID, configPath: configPath)))
        return .noAnswer
    }

    func isRunning(pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    func plugin(_ request: AgentIPC.PluginRequest, wait: TimeInterval) -> AgentIPC.PluginReply? {
        let center = DistributedNotificationCenter.default()
        var answer: AgentIPC.PluginReply?
        let observer = center.addObserver(forName: AgentIPC.Wire.pluginResult, object: nil, queue: nil) { note in
            guard let reply = AgentIPC.decode(AgentIPC.PluginReply.self, note),
                  reply.requestID == request.requestID else { return }
            answer = reply
        }
        defer { center.removeObserver(observer) }
        AgentIPC.post(AgentIPC.Wire.plugin, AgentIPC.userInfo(request))
        let deadline = Date().addingTimeInterval(wait)
        var nextAliveCheck = Date().addingTimeInterval(1)
        while answer == nil, Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.05)))
            if answer == nil, Date() >= nextAliveCheck {
                if !isRunning(pid: request.targetPID) { return nil }
                nextAliveCheck = Date().addingTimeInterval(1)
            }
        }
        return answer
    }

    private func exchange(send: Notification.Name, reply: Notification.Name,
                          request: AgentIPC.Request) -> [AgentIPC.Reply] {
        let center = DistributedNotificationCenter.default()
        var found: [AgentIPC.Reply] = []
        let observer = center.addObserver(forName: reply, object: nil, queue: nil) { note in
            guard let answer = AgentIPC.decode(AgentIPC.Reply.self, note),
                  answer.requestID == request.requestID,
                  !found.contains(where: { $0.instance.pid == answer.instance.pid }) else { return }
            found.append(answer)
        }
        defer { center.removeObserver(observer) }
        AgentIPC.post(send, AgentIPC.userInfo(request))
        let deadline = Date().addingTimeInterval(window)
        while Date() < deadline {
            _ = RunLoop.current.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.03)))
        }
        return found
    }
}
