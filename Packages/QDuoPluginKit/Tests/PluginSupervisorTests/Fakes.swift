import Foundation
import XCTest
import PluginModel
import PluginProtocol
@testable import PluginSupervisor
import PluginTestSupport

final class FakeProcess: RunningProcess {
    let pid: Int32
    weak var events: ProcessEvents?
    var written = Data()
    var stdinClosed = false
    var signals: [ProcessSignal] = []
    var acceptWrites = true
    var queuedWriteBytes = 0

    init(pid: Int32, events: ProcessEvents) { self.pid = pid; self.events = events }

    func enqueueWrite(_ data: Data) -> Bool {
        guard acceptWrites, !stdinClosed else { return false }
        written.append(data)
        return true
    }
    func closeStdin() { stdinClosed = true }
    func send(_ signal: ProcessSignal) { signals.append(signal) }

    /// Every message QDuo wrote, decoded.
    var messages: [RPCMessage] {
        written.split(separator: 0x0A).compactMap {
            if case .message(let m) = RPCMessage.decode(Data($0)) { return m }
            XCTFail("QDuo wrote a line that is not a message: \(String(decoding: $0, as: UTF8.self))")
            return nil
        }
    }

    func requests(_ method: String) -> [(RPCID, JSONValue?)] {
        messages.compactMap { if case .request(let id, method, let p) = $0 { return (id, p) } else { return nil } }
    }
    func notifications(_ method: String) -> [JSONValue?] {
        messages.compactMap { if case .notification(method, let p) = $0 { return p } else { return nil } }
    }
    func responses() -> [RPCMessage] {
        messages.filter { if case .response = $0 { return true }; if case .error = $0 { return true }; return false }
    }

    // The plugin's side.
    func say(_ message: RPCMessage) { events?.processWroteStdout(message.encodedLine()) }
    func sayRaw(_ text: String) { events?.processWroteStdout(Data(text.utf8)) }
    func stderr(_ text: String) { events?.processWroteStderr(Data(text.utf8)) }
    func exit(_ status: ExitStatus = .exited(code: 0)) { events?.processExited(status) }

    /// Answers the pending `initialize`.
    func answerInitialize(actions: [String] = ["go"], translators: [String] = [], apiVersion: Int = 1) {
        guard let (id, _) = requests(Method.initialize).last else { return XCTFail("no initialize sent") }
        say(.response(id: id, result: InitializeResult(apiVersion: apiVersion, actions: actions, translators: translators).json))
    }

    /// The last `action.run` request's id and call id.
    func lastRun() -> (RPCID, CallID)? {
        guard let (id, p) = requests(Method.actionRun).last, let call = p?.objectValue?["call"]?.stringValue else { return nil }
        return (id, CallID(call))
    }
}

final class FakeLauncher: ProcessLauncher {
    var specs: [LaunchSpec] = []
    var processes: [FakeProcess] = []
    var failNext: LaunchError?
    private var nextPID: Int32 = 500

    func launch(_ spec: LaunchSpec, events: ProcessEvents) throws -> RunningProcess {
        if let f = failNext { failNext = nil; throw f }
        specs.append(spec)
        nextPID += 1
        let p = FakeProcess(pid: nextPID, events: events)
        processes.append(p)
        return p
    }
    var last: FakeProcess { processes.last! }
}

final class FakeMemory: MemoryProbe {
    var footprints: [Int32: UInt64] = [:]
    func footprint(of pid: Int32) -> UInt64? { footprints[pid] }
}

final class FakeCancellable: Cancellable {
    var cancelled = false
    func cancel() { cancelled = true }
}

/// Answers at once, on the caller's (the supervisor's) queue, as the contract allows.
final class FakeStorage: PluginStorage {
    var values: [String: JSONValue] = [:]
    func get(_ key: String, reply: @escaping (Result<JSONValue?, RPCError>) -> Void) { reply(.success(values[key])) }
    func set(_ key: String, _ value: JSONValue, reply: @escaping (Result<Void, RPCError>) -> Void) { values[key] = value; reply(.success(())) }
    func delete(_ key: String, reply: @escaping (Result<Void, RPCError>) -> Void) { values[key] = nil; reply(.success(())) }
    func keys(reply: @escaping (Result<[String], RPCError>) -> Void) { reply(.success(values.keys.sorted())) }
    func storedSizes(reply: @escaping ([String: Int]) -> Void) { reply(values.mapValues { $0.serialized().count }) }
}

final class FakeServices: HostServices {
    var panels: [(CallID, PanelSnapshot)] = []
    var progress: [(CallID, String?, Double?)] = []
    var buttons: [(CallID, String, String, JSONValue?)] = []
    var notifications: [(CallID, String, String?)] = []
    var chooseReplies: [(Result<[JSONValue], RPCError>) -> Void] = []
    var inputReplies: [(Result<InputAnswer, RPCError>) -> Void] = []
    var effects: [(Effect, CallID)] = []
    var effectResult: Result<Void, RPCError> = .success(())
    var aiRequests: [(AIRequest, Bool, CallID)] = []
    var aiCumulative: [(String) -> Void] = []
    var aiReplies: [(Result<AIAnswer, RPCError>) -> Void] = []
    var aiCancellables: [FakeCancellable] = []
    var storages: [PluginID: FakeStorage] = [:]
    var secrets: [String: String] = [:]
    var secretReads: [String] = []

    func showPanel(_ call: CallID, _ snapshot: PanelSnapshot) { panels.append((call, snapshot)) }
    func showProgress(_ call: CallID, message: String?, fraction: Double?) { progress.append((call, message, fraction)) }
    func addButton(_ call: CallID, title: String, action: String, data: JSONValue?) { buttons.append((call, title, action, data)) }
    func notify(_ call: CallID, title: String, body: String?) { notifications.append((call, title, body)) }
    func choose(_ call: CallID, title: String?, items: [ChooseItem], multiple: Bool,
                reply: @escaping (Result<[JSONValue], RPCError>) -> Void) { chooseReplies.append(reply) }
    func input(_ call: CallID, title: String?, placeholder: String?, multiline: Bool, menus: [InputMenu],
               reply: @escaping (Result<InputAnswer, RPCError>) -> Void) { inputReplies.append(reply) }
    func perform(_ effect: Effect, for call: CallID, reply: @escaping (Result<Void, RPCError>) -> Void) {
        effects.append((effect, call)); reply(effectResult)
    }
    func runAI(_ request: AIRequest, stream: Bool, for call: CallID, onCumulative: @escaping (String) -> Void,
               reply: @escaping (Result<AIAnswer, RPCError>) -> Void) -> Cancellable {
        aiRequests.append((request, stream, call)); aiCumulative.append(onCumulative); aiReplies.append(reply)
        let c = FakeCancellable(); aiCancellables.append(c); return c
    }
    func storage(_ plugin: PluginID) -> PluginStorage {
        if let s = storages[plugin] { return s }
        let s = FakeStorage(); storages[plugin] = s; return s
    }
    /// Set to hold secret replies (a slow keychain) instead of answering at once.
    var holdSecrets = false
    var heldSecretReplies: [() -> Void] = []
    func secret(_ plugin: PluginID, id: String, reply: @escaping (Result<String?, RPCError>) -> Void) {
        secretReads.append(id)
        let value = secrets[id]
        if holdSecrets { heldSecretReplies.append { reply(.success(value)) } } else { reply(.success(value)) }
    }
}

final class FakeDelegate: SupervisorDelegate {
    var logs: [(PluginID, LogLevel, String)] = []
    var disabled: [(PluginID, DisableReason)] = []
    var problems: [(PluginID, String)] = []
    func plugin(_ plugin: PluginID, didLog level: LogLevel, _ message: String) { logs.append((plugin, level, message)) }
    func pluginWasDisabled(_ plugin: PluginID, reason: DisableReason) { disabled.append((plugin, reason)) }
    func plugin(_ plugin: PluginID, protocolProblem: String) { problems.append((plugin, protocolProblem)) }
}

/// A manifest for tests, built through the real reader.
func testManifest(id: String = "com.example.p", runtime: String = "js",
                  actions: [JSONValue] = [["id": "go", "title": "Go"]],
                  translators: [JSONValue] = [],
                  preferences: [JSONValue] = [],
                  permissions: JSONValue = [:]) -> PluginManifest {
    var doc: [String: JSONValue] = ["id": .string(id), "name": "P", "version": "1.0.0", "runtime": .string(runtime),
                                    "apiVersion": 1, "actions": .array(actions), "permissions": permissions,
                                    "preferences": .array(preferences)]
    if runtime == "js" { doc["main"] = "main.js" } else { doc["command"] = ["./main.py"] }
    if !translators.isEmpty { doc["services"] = ["translators": .array(translators)] }
    let outcome = ManifestReader(qduoVersion: SemanticVersion("26.12.40")!, ownURLSchemes: ["qduo"]).read(.object(doc))
    guard let m = outcome.manifest else { fatalError("test manifest invalid: \(outcome.issues)") }
    return m
}
