import Foundation

/// Which links `qduo.openURL` may open (docs/plugin-system.html, section 5).
public struct URLOpenPolicy: Equatable, Sendable {
    /// Schemes the plugin was granted, lowercased.
    public var grantedSchemes: [String]
    /// QDuo's own schemes (Release and Debug), always refused.
    public var ownSchemes: [String]

    public init(grantedSchemes: [String], ownSchemes: [String]) {
        self.grantedSchemes = grantedSchemes
        self.ownSchemes = ownSchemes
    }

    /// Schemes no plugin may ever be granted, whatever it declares.
    public static let alwaysForbidden = ["file", "javascript", "data"]

    public enum Decision: Equatable, Sendable {
        case allowed
        case denied(Reason)
    }
    public enum Reason: String, Equatable, Sendable {
        case malformed, schemeNotGranted, forbiddenScheme, ownScheme
    }

    public func decision(for url: URL) -> Decision { unimplemented() }
}
