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

    public func decision(for url: URL) -> Decision {
        guard let scheme = url.scheme?.lowercased(), URLOpenPolicy.isValidScheme(scheme) else { return .denied(.malformed) }
        if URLOpenPolicy.alwaysForbidden.contains(scheme) { return .denied(.forbiddenScheme) }
        if ownSchemes.contains(where: { $0.lowercased() == scheme }) { return .denied(.ownScheme) }
        if grantedSchemes.contains(where: { $0.lowercased() == scheme }) { return .allowed }
        return .denied(.schemeNotGranted)
    }

    /// RFC 3986: a letter, then letters, digits, `+`, `-` or `.`. Lowercase only
    /// (callers lowercase first), so "obsidian://" and "Obsidian" are told apart.
    static func isValidScheme(_ scheme: String) -> Bool {
        let scalars = Array(scheme.unicodeScalars)
        guard let first = scalars.first, ("a"..."z").contains(first) else { return false }
        return scalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "+" || $0 == "-" || $0 == "." }
    }
}
