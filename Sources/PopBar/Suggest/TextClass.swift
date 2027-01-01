import Foundation
import Conditions

/// What sort of text a selection is, in one word: "math", "url", "en-word",
/// "ja-text". Habits are counted by it ("for a Japanese paragraph this person
/// picks…"), and it is all that is kept about a popup in which nothing was
/// clicked: never the text.
enum TextClass {

    /// The first kind that fits, else the language and how long it is.
    static func name(of facts: SelectionFacts) -> String {
        for kind in [TextKind.math, .json, .url, .email, .path, .number, .code]
        where facts.matches(kind, whole: true, deadline: .infinity) == true {
            return kind.rawValue
        }
        let language = facts.primaryLanguage(deadline: .infinity) ?? "other"
        return language + "-" + size(facts.text, characters: facts.characterCount)
    }

    private static func size(_ text: String, characters: Int) -> String {
        // Chinese and Japanese put no spaces between words, so a word there is
        // told by its length.
        let words = text.split(whereSeparator: \.isWhitespace).count
        let isSpaced = text.unicodeScalars.prefix(200).contains { (0x41...0x24F).contains($0.value) }
        if isSpaced ? words <= 2 && characters <= 40 : characters <= 6 { return "word" }
        return characters <= 400 ? "text" : "long"
    }
}
