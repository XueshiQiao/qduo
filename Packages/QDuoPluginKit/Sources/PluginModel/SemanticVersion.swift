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
        unimplemented()
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        unimplemented()
    }

    public var description: String { unimplemented() }
}
