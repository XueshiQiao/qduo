import Foundation

/// What must not be sent to a decision model, whatever the settings say:
/// passwords, keys, and the numbers of cards and papers. Checked on this Mac,
/// before anything leaves it. Better one text too many kept back than one sent.
enum SuggestPrivacy {

    /// As much of a selection as is ever sent.
    static let sentLength = 500

    /// A single character or a row of marks is nothing to ask about; Jev took
    /// "。" for an error message.
    static func saysNothing(_ text: String) -> Bool {
        text.lazy.filter { $0.isLetter || $0.isNumber }.prefix(2).count < 2
    }

    static func looksSecret(_ text: String) -> Bool {
        patterns.contains { $0.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
            || text.split(whereSeparator: { $0.isWhitespace || "\"'`,;:=（）()".contains($0) }).contains { isKeyLike($0) }
    }

    private static let patterns: [NSRegularExpression] = [
        #"-----BEGIN [A-Z ]*(?:PRIVATE KEY|CERTIFICATE)"#,
        // The marks services put in front of their keys.
        #"\b(?:sk|pk|rk|ghp|gho|ghs|ghu|glpat|xox[abpors]|AKIA|ASIA|AIza|hf|npm|eyJ)[-_A-Za-z0-9]{12,}"#,
        #"(?i)(?:pass(?:word|wd|code)?|pwd|secret|token|api[-_ ]?key|验证码|密码|口令|密钥|暗証番号|パスワード)\s*(?:is|是|为|[:=：])\s*\S{3,}"#,
        #"(?i)(?:bearer|basic)\s+[A-Za-z0-9+/._=-]{16,}"#,
        #"://[^/\s:@]+:[^/\s@]+@"#,
        // A Chinese identity number; a card number, with or without spaces.
        #"(?<!\d)\d{17}[\dXx](?!\d)"#,
        #"(?<!\d)(?:\d[ -]?){13,19}(?!\d)"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// Long, without a space, letters and digits mixed: made by a machine. Not
    /// an address or a path, whose parts can be read.
    private static func isKeyLike(_ word: Substring) -> Bool {
        guard word.count >= 24, !word.contains("/"), !word.contains(".") else { return false }
        let plain = word.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        guard plain.count * 10 >= word.count * 9 else { return false }
        return plain.filter(\.isNumber).count >= 4 && plain.contains(where: \.isLetter)
    }
}
