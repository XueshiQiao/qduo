import XCTest
import PluginModel
import Conditions

/// The standard questions (issue #41, section 10, step 1): selections as people
/// make them, each marked with the actions it suits. Written by somebody who did
/// not see the rules, in three parts.
///
/// Improve the rules on the two OPEN parts only. The third is the exam: this
/// test prints its score and never which question went wrong, so that nobody can
/// teach to it. Do not open that file while working on a rule. An exam that was
/// looked at becomes another open part, and a new one is written (`open2` was the
/// first exam).
final class SuggestBankTests: XCTestCase {

    struct Question: Decodable {
        let id: String
        let text: String
        let suits: [String]
        let acceptable: [String]
    }

    struct Score {
        var wanted = 0, recommended = 0
        var quiet = 0, keptQuiet = 0
        var wrong = 0
        var missed: [String] = [], noisy: [String] = []
    }

    /// What only meaning tells; a decision model answers these, not a rule.
    static let needMeaning: Set<String> = ["addToCalendar", "searchTitle", "openMap"]

    static func catalog() throws -> (actions: [String: PopBarActionConfig], manifests: [String: PluginManifest]) {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("plugins/builtin/dev.xueshi.calc/qduo-plugin.json"))
        let calculator = try XCTUnwrap(ManifestReader(qduoVersion: XCTUnwrap(SemanticVersion("99.0.0")), ownURLSchemes: []).read(data).manifest)
        typealias D = DefaultActions
        var preview = PopBarActionConfig(title: "Preview", iconSymbol: "eye", kind: .quickLook)
        preview.id = "preview"
        return ([
            "lookupWord": D.openURL("Dictionary", "book", "dict://{text}"),
            "translateToChinese": D.ai("Translate", "character.bubble", D.translatePrompt(languages: ["zh-Hans"])),
            "calculate": D.calculatorAction(),
            "formatJSON": D.transform("JSON", "curlybraces", .jsonPretty),
            "explainCode": D.ai("Code", "chevron.left", ActionTemplates.Prompts.explainCode),
            "explainError": D.ai("Error", "ladybug", ActionTemplates.Prompts.explainError(languages: ["zh-Hans"])),
            "openLink": D.openURL("Open", "link", "{text}"),
            "cleanURL": D.transform("Clean", "link", .cleanURL),
            "urlDecode": D.transform("Decode", "percent", .urlDecode),
            "writeEmail": D.openURL("Mail", "envelope", "mailto:{text}"),
            "openMap": D.openURL("Maps", "map", "maps://?q={text}"),
            "openPath": preview,
            "searchTitle": D.openURL("Douban", "film", "https://movie.douban.com/subject_search?search_text={text}"),
            "toSimplified": D.transform("Simplified", "character", .toSimplified),
            "summarize": D.ai("Summarize", "text.quote", ActionTemplates.Prompts.summarize),
        ], [calculator.id.rawValue: calculator])
    }

    private func questions(_ half: String) throws -> [Question] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/suggest-bank-\(half).json")
        return try JSONDecoder().decode([Question].self, from: Data(contentsOf: file))
    }

    private func score(_ half: String) throws -> Score {
        let (actions, manifests) = try Self.catalog()
        let clock = { ProcessInfo.processInfo.systemUptime }
        let evaluator = ConditionEvaluator(now: clock, regex: TimedRegexMatcher(now: clock, onFirstTimeout: { _ in }))
        var score = Score()
        for question in try questions(half) {
            let facts = AppSelectionFacts(text: question.text, appBundleID: nil, linkHint: false, isEditable: false)
            let offered = Set(actions.filter { _, action in
                SuggestJudge.verdict(BuiltinSuggest.setting(for: action, manifests: manifests, languages: ["zh-Hans"]),
                                     taking: BuiltinSuggest.takes(action, manifests: manifests), facts: facts,
                                     evaluator: evaluator, deadline: clock() + 1) == .fits
            }.keys)
            let fine = Set(question.suits).union(question.acceptable)
            let extra = offered.subtracting(fine)
            if question.suits.isEmpty {
                score.quiet += 1
                if extra.isEmpty { score.keptQuiet += 1 } else { score.noisy.append("\(question.id): \(extra.sorted())") }
            } else if !Self.needMeaning.contains(question.suits[0]) {
                score.wanted += 1
                // Three are shown, so the best one has to be among three.
                if offered.contains(question.suits[0]), offered.count <= 3 { score.recommended += 1 } else {
                    score.missed.append("\(question.id): wanted \(question.suits[0]), got \(offered.sorted())")
                }
                if !extra.isEmpty { score.wrong += 1 }
            }
        }
        print("bank \(half): recommended \(score.recommended)/\(score.wanted), quiet \(score.keptQuiet)/\(score.quiet), with a wrong extra \(score.wrong)")
        return score
    }

    func testTheOpenParts() throws { for part in ["open", "open2"] { try checkOpen(part) } }

    private func checkOpen(_ part: String) throws {
        let score = try score(part)
        print("missed:\n" + score.missed.joined(separator: "\n"))
        print("noisy:\n" + score.noisy.joined(separator: "\n"))
        XCTAssertGreaterThanOrEqual(Double(score.recommended) / Double(score.wanted), 0.8)
        XCTAssertGreaterThanOrEqual(Double(score.keptQuiet) / Double(score.quiet), 0.9)
    }

    /// Says how many, never which.
    func testTheExam() throws {
        let score = try score("exam")
        XCTAssertGreaterThanOrEqual(Double(score.recommended) / Double(score.wanted), 0.8)
        XCTAssertGreaterThanOrEqual(Double(score.keptQuiet) / Double(score.quiet), 0.9)
    }
}
