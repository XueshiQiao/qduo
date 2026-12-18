import Foundation
import PluginModel
import PluginProtocol
import Conditions

/// The app's side of QDuoConditionHost (docs/plugin-system.html, section 9).
///
/// Single-threaded like `PluginSupervisor` (its own serial queue). Evaluations run
/// one at a time, so when the process has to be stopped it is known whose
/// function was running. Rules:
///  - Process-level limit per request: `timeLimit × functions.count +
///    processMargin`. Past it: the process is ended and restarted, the plugin gets
///    a kill in `JSConditionHealth`, the request's functions are
///    `unknown(.timedOut)`.
///  - A plugin switched off by `JSConditionHealth` is answered
///    `unknown(.disabled)` without asking the process.
///  - Not running yet / restarting: `unknown(.hostUnavailable)` at once, never a
///    wait (the popup does not wait for a process to start).
///  - Memory over `PluginLimits.conditionHostMemoryLimit`: ended and restarted.
///  - After a restart every loaded source is loaded again. Restarts back off (1,
///    2, 4 … 30 s) while the process keeps dying at start.
public final class ConditionHostClient {
    public static let processMargin: TimeInterval = 0.05

    private let launcher: ProcessLauncher
    private let clock: MonotonicClock
    private let scheduler: Scheduler
    private let memory: MemoryProbe
    private let launchSpec: LaunchSpec
    private let log: (String) -> Void

    /// Every loaded source, loaded again after a restart.
    private var sources: [PluginID: String] = [:]
    private var process: HostProcess?
    private var backoff: TimeInterval = 1
    private var restartTimer: Cancellable?
    private var restartAt: TimeInterval?
    private var stopping: (() -> Void)?
    private var wanted = false
    public private(set) var health = JSConditionHealth()

    private struct Evaluation {
        var plugin: PluginID
        var functions: [String]
        var selection: ConditionSelection
        var timeLimit: TimeInterval
        var deadline: TimeInterval
        var completion: ([String: Tri]) -> Void
    }
    private var queue: [Evaluation] = []

    /// One run of the host process.
    private final class HostProcess: ProcessEvents {
        weak var client: ConditionHostClient?
        var running: RunningProcess?
        var ready = false
        var framer = LineFramer()
        var pending = PendingRequests()
        var loads: [RPCID: (Result<[String], RPCError>) -> Void] = [:]
        var inFlight: (id: RPCID, evaluation: Evaluation, timer: Cancellable)?
        var memoryTimer: Cancellable?
        var killedForTime = false
        var exited = false

        init(client: ConditionHostClient) { self.client = client }

        func processWroteStdout(_ data: Data) { client?.received(data, from: self) }
        func processWroteStderr(_ data: Data) { client?.log("condition host: " + String(decoding: data, as: UTF8.self)) }
        /// Without its output the host is useless: end it (it is restarted).
        func processClosedStdout() { if !exited { running?.send(.kill) } }
        func processExited(_ status: ExitStatus) { client?.exited(self, status) }

        func send(_ message: RPCMessage) { _ = running?.enqueueWrite(message.encodedLine()) }
    }

    public init(launcher: ProcessLauncher, clock: MonotonicClock, scheduler: Scheduler, memory: MemoryProbe,
                launch: LaunchSpec, log: @escaping (String) -> Void) {
        self.launcher = launcher
        self.clock = clock
        self.scheduler = scheduler
        self.memory = memory
        self.launchSpec = launch
        self.log = log
    }

    public func start() {
        wanted = true
        guard process == nil, restartTimer == nil else { return }
        launchProcess()
    }

    private func launchProcess() {
        restartTimer = nil
        restartAt = nil
        let host = HostProcess(client: self)
        do {
            host.running = try launcher.launch(launchSpec, events: host)
        } catch {
            log("condition host could not start: \(error)")
            scheduleRestart()
            return
        }
        process = host
        checkMemory(host)
        for (plugin, source) in sources.sorted(by: { $0.key < $1.key }) { sendLoad(plugin, source, to: host, completion: nil) }
    }

    private func scheduleRestart() {
        let delay = backoff
        backoff = min(backoff * 2, 30)
        restartAt = delay
        restartTimer = scheduler.schedule(after: delay) { [weak self] in
            guard let self, self.wanted else { return }
            self.launchProcess()
        }
    }

    private func checkMemory(_ host: HostProcess) {
        host.memoryTimer = scheduler.schedule(after: PluginLimits.memoryCheckInterval) { [weak self, weak host] in
            guard let self, let host, !host.exited, let pid = host.running?.pid else { return }
            if case .overLimit(let bytes) = MemoryWatch(limit: PluginLimits.conditionHostMemoryLimit).verdict(footprint: self.memory.footprint(of: pid)) {
                self.log("condition host used \(bytes) bytes; restarting it")
                host.running?.send(.kill)
                return
            }
            self.checkMemory(host)
        }
    }

    /// `completion`: the exported function names, or the load error.
    public func load(_ plugin: PluginID, source: String, completion: @escaping (Result<[String], RPCError>) -> Void) {
        sources[plugin] = source
        guard let host = process else {
            completion(.failure(RPCError(code: -32603, message: "the condition host is not running")))
            return
        }
        sendLoad(plugin, source, to: host, completion: completion)
    }

    private func sendLoad(_ plugin: PluginID, _ source: String, to host: HostProcess,
                          completion: ((Result<[String], RPCError>) -> Void)?) {
        let id = host.pending.register(method: Method.conditionsLoad)
        host.loads[id] = completion ?? { [weak self] result in
            if case .failure(let e) = result { self?.log("reloading conditions of \(plugin) failed: \(e.message)") }
        }
        host.send(.request(id: id, method: Method.conditionsLoad, params: ConditionMessages.loadParams(plugin: plugin, source: source)))
    }

    public func unload(_ plugin: PluginID) {
        sources[plugin] = nil
        process?.send(.notification(method: ConditionMessages.unload, params: ["plugin": .string(plugin.rawValue)]))
    }

    /// `completion` runs exactly once, on the client's queue, with a verdict for
    /// every requested function. `deadline` (monotonic) is when the popup stops
    /// waiting: a request still queued then is answered `unknown(.timedOut)`
    /// without being sent, so the selection never goes out for nothing.
    public func evaluate(_ plugin: PluginID, functions: [String], selection: ConditionSelection,
                         timeLimit: TimeInterval, deadline: TimeInterval, completion: @escaping ([String: Tri]) -> Void) {
        if health.isDisabled(plugin, at: clock.now) { return completion(ConditionHostClient.all(functions, .unknown(.disabled))) }
        guard let host = process, host.ready else { return completion(ConditionHostClient.all(functions, .unknown(.hostUnavailable))) }
        queue.append(Evaluation(plugin: plugin, functions: functions, selection: selection, timeLimit: timeLimit,
                                deadline: deadline, completion: completion))
        sendNext(host)
    }

    private static func all(_ functions: [String], _ verdict: Tri) -> [String: Tri] {
        var out: [String: Tri] = [:]
        for name in functions { out[name] = verdict }
        return out
    }

    private func sendNext(_ host: HostProcess) {
        while host.inFlight == nil, !queue.isEmpty {
            let next = queue.removeFirst()
            if clock.now >= next.deadline {
                next.completion(ConditionHostClient.all(next.functions, .unknown(.timedOut)))
                continue
            }
            let id = host.pending.register(method: Method.conditionsEvaluate)
            let limit = next.timeLimit * Double(next.functions.count) + ConditionHostClient.processMargin
            let timer = scheduler.schedule(after: limit) { [weak self, weak host] in
                guard let self, let host else { return }
                self.overran(host)
            }
            host.inFlight = (id, next, timer)
            host.send(.request(id: id, method: Method.conditionsEvaluate, params: ConditionMessages.evaluateParams(
                plugin: next.plugin, functions: next.functions, selection: next.selection.json, timeLimit: next.timeLimit)))
        }
    }

    /// The process-level limit passed: blame the plugin, answer, end the process.
    private func overran(_ host: HostProcess) {
        guard let (_, evaluation, _) = host.inFlight else { return }
        host.inFlight = nil
        health.recordKill(plugin: evaluation.plugin, at: clock.now)
        log("conditions of \(evaluation.plugin) ran past their time limit; restarting the condition host")
        evaluation.completion(ConditionHostClient.all(evaluation.functions, .unknown(.timedOut)))
        host.killedForTime = true
        host.running?.send(.kill)
    }

    private func received(_ data: Data, from host: HostProcess) {
        for output in host.framer.append(data) {
            guard case .line(let line) = output else {
                log("condition host wrote an over-long line; restarting it")
                host.running?.send(.kill)
                return
            }
            guard case .message(let message) = RPCMessage.decode(line) else {
                log("condition host wrote something that is not a message")
                continue
            }
            handle(message, from: host)
        }
    }

    private func handle(_ message: RPCMessage, from host: HostProcess) {
        let (id, result): (RPCID, Result<JSONValue, RPCError>)
        switch message {
        case .response(let i, let r): (id, result) = (i, .success(r))
        case .error(let i?, let e): (id, result) = (i, .failure(e))
        default:
            log("condition host sent an unexpected message")
            return
        }
        guard host.pending.resolve(id) != .unknown else { return log("condition host answered an unknown request") }
        host.ready = true
        backoff = 1
        if let completion = host.loads.removeValue(forKey: id) {
            completion(result.flatMap { value in
                ConditionMessages.parseLoadResult(value).map { .success($0) }
                    ?? .failure(RPCError(code: -32603, message: "the condition host answered a load with something else"))
            })
            return
        }
        guard let (flightID, evaluation, timer) = host.inFlight, flightID == id else { return }
        timer.cancel()
        host.inFlight = nil
        var verdicts = ConditionHostClient.all(evaluation.functions, .unknown(.hostUnavailable))
        if case .success(let value) = result, let parsed = ConditionMessages.parseEvaluateResult(value) {
            for name in evaluation.functions {
                switch parsed[name] {
                case .yes?: verdicts[name] = .yes
                case .no?: verdicts[name] = .no
                case .unknown(let reason)?: verdicts[name] = .unknown(UnknownReason(reason))
                case nil: break
                }
            }
        }
        evaluation.completion(verdicts)
        sendNext(host)
    }

    private func exited(_ host: HostProcess, _ status: ExitStatus) {
        host.exited = true
        host.memoryTimer?.cancel()
        if let (_, evaluation, timer) = host.inFlight {
            timer.cancel()
            evaluation.completion(ConditionHostClient.all(evaluation.functions, .unknown(.hostUnavailable)))
        }
        host.inFlight = nil
        for completion in host.loads.values {
            completion(.failure(RPCError(code: -32603, message: "the condition host stopped")))
        }
        host.loads = [:]
        let waiting = queue
        queue = []
        for evaluation in waiting { evaluation.completion(ConditionHostClient.all(evaluation.functions, .unknown(.hostUnavailable))) }
        guard process === host else { return }
        process = nil
        if let done = stopping {
            stopping = nil
            done()
            return
        }
        if !host.killedForTime { log("condition host exited (\(status)); restarting it") }
        scheduleRestart()
    }


    /// The plugin was updated or the user re-enabled it.
    public func resetHealth(_ plugin: PluginID) { health.reset(plugin) }

    public enum State: Equatable, Sendable { case notRunning, starting, ready, restartingAfter(TimeInterval) }
    public var state: State {
        if let process { return process.ready ? .ready : .starting }
        if let restartAt { return .restartingAfter(restartAt) }
        return .notRunning
    }

    public func stop(completion: @escaping () -> Void) {
        wanted = false
        restartTimer?.cancel()
        restartTimer = nil
        restartAt = nil
        guard let host = process else { return completion() }
        stopping = completion
        host.send(.request(id: host.pending.register(method: Method.shutdown), method: Method.shutdown, params: nil))
        host.running?.closeStdin()
        scheduler.schedule(after: PluginLimits.shutdownGrace) { [weak host] in
            guard let host, !host.exited else { return }
            host.running?.send(.kill)
        }
    }
}

extension UnknownReason {
    init(_ reason: ConditionMessages.Verdict.Reason) {
        switch reason {
        case .timedOut: self = .timedOut
        case .threw: self = .threw
        case .notBoolean: self = .notBoolean
        case .functionMissing: self = .functionMissing
        }
    }
}
