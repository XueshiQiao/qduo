import Foundation

/// Asks Jev (TypeSafe's decision model) yes-or-no questions about a text. The
/// only place that knows the service: another one would replace this file.
actor JevClient {

    static let shared = JevClient()

    /// A fixed version: `jev-latest` would change the recommendations one day
    /// without a word.
    static let model = "jev-1.16.0"
    static let keyName = "typesafe"
    private static let address = URL(string: "https://api.typesafe.ai/v1/systemone")!

    enum Failure: LocalizedError, Equatable {
        case status(Int)
        case unreadable
        var errorDescription: String? {
            switch self {
            case .status(401), .status(403): return L("suggest.jev.badKey")
            case .status(let code): return String(format: L("suggest.jev.status"), code)
            case .unreadable: return L("suggest.jev.unreadable")
            }
        }
    }

    private let session: URLSession
    private var lastContact: Date?
    /// The last answers, so that the same selection is not sent twice.
    private var answers: [(key: String, value: [String: Double])] = []

    init() {
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 5
        setup.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: setup)
    }

    /// Opens the connection, with no text in it, so that a question asked a
    /// moment later does not wait for one. An idle one lasts about a minute.
    func warmUp() async {
        if let lastContact, Date().timeIntervalSince(lastContact) < 50 { return }
        lastContact = Date()
        var request = URLRequest(url: Self.address)
        request.httpMethod = "HEAD"
        _ = try? await session.data(for: request)
    }

    /// How likely each condition holds for `text`, 0 to 1, by the same keys.
    func ask(_ text: String, conditions: [String: String], key: String) async throws -> [String: Double] {
        guard !conditions.isEmpty else { return [:] }
        // Two actions with one condition are one question.
        let groups = Dictionary(grouping: conditions.keys, by: { conditions[$0]! })
        if groups.count < conditions.count {
            let asked = Dictionary(uniqueKeysWithValues: groups.map { ($0.value.min()!, $0.key) })
            let found = try await ask(text, conditions: asked, key: key)
            return conditions.reduce(into: [:]) { $0[$1.key] = found[groups[$1.value]!.min()!] }
        }
        let sent = String(text.prefix(SuggestPrivacy.sentLength))
        let question = sent + "\u{1F}" + conditions.sorted { $0.key < $1.key }.map { $0.key + "\u{1E}" + $0.value }.joined(separator: "\u{1F}")
        if let known = answers.first(where: { $0.key == question }) { return known.value }
        var request = URLRequest(url: Self.address)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try Self.body(sent, conditions: conditions)
        let (data, response) = try await session.data(for: request)
        lastContact = Date()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure.status(status) }
        let found = try Self.read(data, ids: Array(conditions.keys))
        answers.append((question, found))
        if answers.count > 40 { answers.removeFirst() }
        return found
    }

    /// The questions are numbered: an action's id is nobody's business there.
    static func body(_ text: String, conditions: [String: String]) throws -> Data {
        var questions: [String: Any] = [:]
        for (index, id) in conditions.keys.sorted().enumerated() {
            questions["q\(index)"] = ["type": "noul", "instructions": conditions[id]!]
        }
        return try JSONSerialization.data(withJSONObject: [
            "model": model, "state": ["选中的文字": text], "questions": questions,
        ])
    }

    static func read(_ data: Data, ids: [String]) throws -> [String: Double] {
        guard let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let found = reply["answers"] as? [String: [String: Any]] else { throw Failure.unreadable }
        var out: [String: Double] = [:]
        for (index, id) in ids.sorted().enumerated() {
            if let number = found["q\(index)"]?["noul"] as? NSNumber { out[id] = number.doubleValue }
        }
        guard !out.isEmpty else { throw Failure.unreadable }
        return out
    }
}
