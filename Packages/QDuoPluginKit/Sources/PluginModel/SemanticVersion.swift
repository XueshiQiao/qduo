/// A semantic version, `MAJOR.MINOR.PATCH` with an optional pre-release
/// (`1.2.0-beta.1`) and ignored build metadata (`+build.5`), compared by the
/// semver 2.0 rules. Used for plugin versions (upgrade / downgrade / same) and for
/// `minQDuoVersion` (QDuo's CalVer `26.12.40` is a valid semantic version).
public struct SemanticVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public enum PrereleaseIdentifier: Hashable, Sendable {
        case numeric(Int)
        case text(String)
    }

    public var major: Int
    public var minor: Int
    public var patch: Int
    public var prerelease: [PrereleaseIdentifier]

    /// Nil for anything that is not exactly semver: "1.2", "v1.2.0", "01.2.3"
    /// (leading zero), "1.2.3-" (empty pre-release), components past Int range.
    public init?(_ text: String) {
        var rest = Substring(text)
        // Build metadata: checked for shape, then dropped.
        if let plus = rest.firstIndex(of: "+") {
            let metadata = rest[rest.index(after: plus)...]
            guard SemanticVersion.identifiersAreWellFormed(metadata) else { return nil }
            rest = rest[..<plus]
        }
        var prerelease: [PrereleaseIdentifier] = []
        if let dash = rest.firstIndex(of: "-") {
            let tail = rest[rest.index(after: dash)...]
            guard SemanticVersion.identifiersAreWellFormed(tail) else { return nil }
            for part in tail.split(separator: ".", omittingEmptySubsequences: false) {
                if part.allSatisfy(\.isASCIIDigit) {
                    guard let n = SemanticVersion.numericComponent(part) else { return nil }
                    prerelease.append(.numeric(n))
                } else {
                    prerelease.append(.text(String(part)))
                }
            }
            rest = rest[..<dash]
        }
        let core = rest.split(separator: ".", omittingEmptySubsequences: false)
        guard core.count == 3,
              let major = SemanticVersion.numericComponent(core[0]),
              let minor = SemanticVersion.numericComponent(core[1]),
              let patch = SemanticVersion.numericComponent(core[2]) else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    /// Dot-separated, each non-empty and made of ASCII letters, digits and `-`.
    private static func identifiersAreWellFormed(_ text: Substring) -> Bool {
        text.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCIIDigit || $0.isASCIILetter || $0 == "-" }
        }
    }

    /// Digits only, no leading zero (except "0" itself), fits in Int.
    private static func numericComponent(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.allSatisfy(\.isASCIIDigit), text == "0" || text.first != "0" else { return nil }
        return Int(text)
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        // A version without a pre-release ranks above any pre-release of it.
        switch (lhs.prerelease.isEmpty, rhs.prerelease.isEmpty) {
        case (true, _): return false
        case (false, true): return true
        case (false, false): break
        }
        for (a, b) in zip(lhs.prerelease, rhs.prerelease) where a != b {
            switch (a, b) {
            case (.numeric(let x), .numeric(let y)): return x < y
            case (.numeric, .text): return true
            case (.text, .numeric): return false
            case (.text(let x), .text(let y)): return Array(x.utf8).lexicographicallyPrecedes(Array(y.utf8))
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    public var description: String {
        let core = "\(major).\(minor).\(patch)"
        guard !prerelease.isEmpty else { return core }
        return core + "-" + prerelease.map { id -> String in
            switch id {
            case .numeric(let n): return String(n)
            case .text(let s): return s
            }
        }.joined(separator: ".")
    }
}

extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
    var isASCIILetter: Bool { isASCII && isLetter }
}
