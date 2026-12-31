import Foundation

/// Decides whose answer is used: Live Text first, Vision when Live Text fails, takes too
/// long, or finds nothing. The two readers are passed in, so tests can replace them.
enum RecognitionChain {

    /// What became of the Live Text attempt.
    enum FirstOutcome: Equatable {
        case text(String)
        case empty
        case failed(String)
        case timedOut
    }

    /// `completion` runs once, on the main thread. `vision` is only called when it is
    /// needed; `note` gets the outcome of the Live Text attempt, for the log.
    static func recognize(timeout: TimeInterval,
                          liveText: @escaping () async throws -> String,
                          vision: @escaping (@escaping (String) -> Void) -> Void,
                          note: @escaping (FirstOutcome) -> Void = { _ in },
                          completion: @escaping (String) -> Void) {
        firstOutcome(timeout: timeout, liveText: liveText) { outcome in
            note(outcome)
            if case .text(let text) = outcome {
                DispatchQueue.main.async { completion(text) }
            } else {
                vision { text in DispatchQueue.main.async { completion(text) } }
            }
        }
    }

    /// Reports exactly one outcome: an answer that arrives after the timeout is dropped.
    private static func firstOutcome(timeout: TimeInterval, liveText: @escaping () async throws -> String,
                                     report: @escaping (FirstOutcome) -> Void) {
        let gate = OnceGate()
        let attempt = Task.detached(priority: .userInitiated) {
            let outcome: FirstOutcome
            do {
                let text = try await liveText().trimmingCharacters(in: .whitespacesAndNewlines)
                outcome = text.isEmpty ? .empty : .text(text)
            } catch {
                outcome = .failed(String(describing: error))
            }
            if gate.pass() { report(outcome) }
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
            guard gate.pass() else { return }
            attempt.cancel()
            report(.timedOut)
        }
    }

    /// Lets only the first caller through.
    private final class OnceGate: @unchecked Sendable {
        private let lock = NSLock()
        private var isUsed = false

        func pass() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if isUsed { return false }
            isUsed = true
            return true
        }
    }
}
