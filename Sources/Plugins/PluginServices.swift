import AppKit
import UserNotifications
import PluginModel
import PluginProtocol
import PluginSupervisor

/// What QDuo gives plugins (docs/plugin-system.html, sections 5 and 8), for the
/// supervisor. Called on the runtime's queue; anything that touches the UI hops
/// to main, anything slow (keychain, disk, AI) runs elsewhere, and every reply
/// comes back on the runtime's queue.
final class AppPluginServices: HostServices, SupervisorDelegate {
    private unowned let runtime: PluginRuntime
    private let llm: LLMService
    private let keychainQueue = DispatchQueue(label: "qduo.plugins.keychain")
    private let logs = PluginLogs()
    private var uis: [CallID: PluginCallUI] = [:]
    private var storages: [PluginID: FilePluginStorage] = [:]

    init(runtime: PluginRuntime, llm: LLMService) {
        self.runtime = runtime
        self.llm = llm
    }

    func register(manifest: PluginManifest) {}

    func attach(_ ui: PluginCallUI, to call: CallID) { uis[call] = ui }
    func detach(_ call: CallID) { uis[call] = nil }

    private var queue: DispatchQueue { runtime.queue }

    /// Runs `work` on main with the call's panel, if it still has one.
    private func onPanel(_ call: CallID, _ work: @escaping (PluginCallUI) -> Void) {
        guard let ui = uis[call] else { return }
        DispatchQueue.main.async { work(ui) }
    }

    /// A reply made on main, delivered back on the runtime's queue.
    private func back<T>(_ reply: @escaping (T) -> Void) -> (T) -> Void {
        { [queue] value in queue.async { reply(value) } }
    }

    // MARK: Panel

    func showPanel(_ call: CallID, _ snapshot: PanelSnapshot) { onPanel(call) { $0.pluginPanel(snapshot) } }

    func showProgress(_ call: CallID, message: String?, fraction: Double?) {
        onPanel(call) { $0.pluginProgress(message: message, fraction: fraction) }
    }

    func addButton(_ call: CallID, title: String, action: String, data: PluginModel.JSONValue?) {
        onPanel(call) { $0.pluginButton(title: title, action: action, data: data) }
    }

    func notify(_ call: CallID, title: String, body: String?) {
        // A notification is wanted most when the panel is gone (a long task).
        let ui = uis[call]
        DispatchQueue.main.async {
            if let ui { ui.pluginNotify(title: title, body: body) } else { PluginNotifications.post(title: title, body: body) }
        }
    }

    func choose(_ call: CallID, title: String?, items: [ChooseItem], multiple: Bool,
                reply: @escaping (Result<[PluginModel.JSONValue], RPCError>) -> Void) {
        guard let ui = uis[call] else { return reply(.failure(RPCError(.interfaceClosed, "the panel is closed"))) }
        let answer = back(reply)
        DispatchQueue.main.async { ui.pluginChoose(title: title, items: items, multiple: multiple, reply: answer) }
    }

    func input(_ call: CallID, title: String?, placeholder: String?, multiline: Bool, menus: [InputMenu],
               reply: @escaping (Result<InputAnswer, RPCError>) -> Void) {
        guard let ui = uis[call] else { return reply(.failure(RPCError(.interfaceClosed, "the panel is closed"))) }
        let answer = back(reply)
        DispatchQueue.main.async { ui.pluginInput(title: title, placeholder: placeholder, multiline: multiline, menus: menus, reply: answer) }
    }

    // MARK: Effects

    func perform(_ effect: Effect, for call: CallID, reply: @escaping (Result<Void, RPCError>) -> Void) {
        let answer = back(reply)
        let ui = uis[call]
        DispatchQueue.main.async {
            switch effect {
            case .copy(let text):
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                answer(.success(()))
            case .openURL(let url, false):
                NSWorkspace.shared.open(url)
                answer(.success(()))
            case .speak(let text):
                PluginNotifications.speech = SpeechCenter.shared.read(text, with: SpeechSettingsStore.shared.resolve(nil))
                answer(.success(()))
            default:
                // Preview, Quick Look and Finder need the window that started the call.
                guard let ui else { return answer(.failure(RPCError(.interfaceClosed, "the panel is closed"))) }
                ui.pluginPerform(effect, reply: answer)
            }
        }
    }

    // MARK: AI

    func runAI(_ request: AIRequest, stream: Bool, for call: CallID, onCumulative: @escaping (String) -> Void,
               reply: @escaping (Result<AIAnswer, RPCError>) -> Void) -> Cancellable {
        Self.runAI(llm: llm, request, stream: stream, onCumulative: back(onCumulative), reply: back(reply))
    }

    /// The model call itself, on the main actor. `onCumulative` and `reply` are
    /// called on main: the caller wraps them to hop to its own thread.
    static func runAI(llm: LLMService, _ request: AIRequest, stream: Bool, onCumulative partial: @escaping (String) -> Void,
                      reply answer: @escaping (Result<AIAnswer, RPCError>) -> Void) -> Cancellable {
        let task = Task { @MainActor in
            let config: LLMConfig?
            switch request.model {
            case .default: config = llm.defaultConfig()
            case .specific(let provider, let model): config = llm.config(forProvider: provider, model: model, effort: "")
            }
            guard let config else {
                return answer(.failure(RPCError(code: -32603, message: "no AI model is set up in QDuo for this request")))
            }
            let (system, user) = AppPluginServices.prompt(request)
            do {
                let text: String
                if stream {
                    text = try await llm.stream(config, system: system, user: user) { partial($0) }
                } else {
                    text = try await llm.complete(config, system: system, user: user)
                }
                answer(.success(AIAnswer(text: text, model: "\(config.provider)/\(config.model)")))
            } catch is CancellationError {
                answer(.failure(RPCError(.userCancelled, "cancelled")))
            } catch {
                answer(.failure(RPCError(code: -32603, message: error.localizedDescription)))
            }
        }
        return TaskCancellable(task)
    }

    /// QDuo's model service takes one system prompt and one user text; a
    /// conversation is written out as turns in that text.
    static func prompt(_ request: AIRequest) -> (system: String, user: String) {
        if request.messages.count == 1 { return (request.system ?? "", request.messages[0].content) }
        let turns = request.messages.map { "\($0.role == .user ? "User" : "Assistant"): \($0.content)" }
        return (request.system ?? "", turns.joined(separator: "\n\n"))
    }

    // MARK: Storage and secrets

    func storage(_ plugin: PluginID) -> PluginStorage {
        if let s = storages[plugin] { return s }
        let s = FilePluginStorage(file: PluginPaths.data(plugin).appendingPathComponent("storage.json"), replyQueue: queue)
        storages[plugin] = s
        return s
    }

    func secret(_ plugin: PluginID, id: String, reply: @escaping (Result<String?, RPCError>) -> Void) {
        let answer = back(reply)
        keychainQueue.async {
            answer(.success(KeychainStore(service: PluginPaths.secretService(plugin)).get(id)))
        }
    }

    // MARK: SupervisorDelegate

    func plugin(_ plugin: PluginID, didLog level: LogLevel, _ message: String) { logs.write(plugin, level.rawValue, message) }

    func pluginWasDisabled(_ plugin: PluginID, reason: DisableReason) {
        logs.write(plugin, "error", "switched off after repeated crashes")
        DispatchQueue.main.async {
            PluginNotifications.post(title: plugin.rawValue, body: L("plugins.crashed.body"))
        }
        runtime.reload()
    }

    func plugin(_ plugin: PluginID, protocolProblem: String) { logs.write(plugin, "warn", "protocol: \(protocolProblem)") }
}

final class TaskCancellable: Cancellable {
    private let task: Task<Void, Never>
    init(_ task: Task<Void, Never>) { self.task = task }
    func cancel() { task.cancel() }
}

/// A plugin's key-value storage: one JSON file, read once, written after each
/// change, all on its own queue (docs section 5).
final class FilePluginStorage: PluginStorage {
    private let file: URL
    private let io = DispatchQueue(label: "qduo.plugins.storage")
    private let replyQueue: DispatchQueue
    private var values: [String: PluginModel.JSONValue]?

    init(file: URL, replyQueue: DispatchQueue) {
        self.file = file
        self.replyQueue = replyQueue
    }

    private func withValues<T>(_ change: Bool, _ work: @escaping (inout [String: PluginModel.JSONValue]) -> T,
                               reply: @escaping (T) -> Void) {
        io.async { [self] in
            if values == nil {
                values = (try? Data(contentsOf: file)).flatMap { try? PluginModel.JSONValue.parse($0) }?.objectValue ?? [:]
            }
            let result = work(&values!)
            if change {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? PluginModel.JSONValue.object(values!).serialized().write(to: file, options: .atomic)
            }
            replyQueue.async { reply(result) }
        }
    }

    func get(_ key: String, reply: @escaping (Result<PluginModel.JSONValue?, RPCError>) -> Void) {
        withValues(false, { $0[key] }) { reply(.success($0)) }
    }

    func set(_ key: String, _ value: PluginModel.JSONValue, reply: @escaping (Result<Void, RPCError>) -> Void) {
        withValues(true, { $0[key] = value }) { reply(.success($0)) }
    }

    func delete(_ key: String, reply: @escaping (Result<Void, RPCError>) -> Void) {
        withValues(true, { $0[key] = nil }) { reply(.success($0)) }
    }

    func keys(reply: @escaping (Result<[String], RPCError>) -> Void) {
        withValues(false, { $0.keys.sorted() }) { reply(.success($0)) }
    }

    func storedSizes(reply: @escaping ([String: Int]) -> Void) {
        withValues(false, { $0.mapValues { $0.serialized().count } }, reply: reply)
    }
}

/// One log file per plugin, at most `PluginLimits.maxLogBytes` (the older half
/// is dropped when it grows past that). Written on its own queue.
final class PluginLogs {
    private let io = DispatchQueue(label: "qduo.plugins.logs")
    private let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    func write(_ plugin: PluginID, _ level: String, _ message: String) {
        let line = "\(stamp.string(from: Date())) [\(level)] \(message)\n"
        io.async {
            let url = PluginPaths.log(plugin)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let handle = try? FileHandle(forWritingTo: url) else {
                try? Data(line.utf8).write(to: url)
                return
            }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            if size > UInt64(PluginLimits.maxLogBytes), let all = try? Data(contentsOf: url) {
                let kept = all.suffix(all.count / 2)
                try? (kept + Data(line.utf8)).write(to: url, options: .atomic)
                return
            }
            try? handle.write(contentsOf: Data(line.utf8))
        }
    }
}

/// System notifications for plugins (a long task finishing, a crash loop).
/// Permission is asked the first time one is needed.
enum PluginNotifications {
    /// The read-aloud a plugin started outside any panel, kept so it plays on.
    static var speech: SpeechPlayback?

    /// userInfo keys: a long task's question to open; the history to open.
    static let questionKey = "plugin-question"
    static let historyKey = "plugin-history"
    /// Set by the app delegate: opens Settings › History.
    static var openHistory: (() -> Void)?

    private static let delegate = Delegate()

    static func post(title: String, body: String?, userInfo: [String: String] = [:]) {
        let center = UNUserNotificationCenter.current()
        if center.delegate == nil { center.delegate = delegate }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else {
                FileLog("Plugins").warn("a plugin notification was dropped: notifications are not allowed")
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            if let body { content.body = body }
            content.userInfo = userInfo
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    /// Clicking a plugin notification: a question opens its window, a finished
    /// long task opens the history. Shown even while QDuo is in front.
    private final class Delegate: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler([.banner, .sound])
        }

        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                    withCompletionHandler completionHandler: @escaping () -> Void) {
            let info = response.notification.request.content.userInfo
            DispatchQueue.main.async {
                if let key = info[PluginNotifications.questionKey] as? String {
                    PluginLongTasks.shared.answer(key: key)
                } else if info[PluginNotifications.historyKey] != nil {
                    PluginNotifications.openHistory?()
                }
            }
            completionHandler()
        }
    }
}
