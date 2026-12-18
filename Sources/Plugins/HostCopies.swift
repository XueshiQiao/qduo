import Foundation
import Security

/// The plugin hosts run from a copy outside QDuo.app (docs/plugin-system.html,
/// section 11). macOS gives any program inside QDuo.app QDuo's Screen Recording
/// grant, even when it is started with responsibility disclaimed and even when
/// it is an app bundle of its own (checked 2026-12-18 on macOS 26); the same
/// signed file outside the bundle has no grants, as a plugin host must.
///
///     prepare(host):
///         read the host inside QDuo.app (the trusted original)
///         如果 the copy in <support>/plugin-hosts/ is missing or has other bytes (QDuo was updated):
///             write the original's bytes next to it, then rename over it (atomic)
///         check the COPY's code signature against the original's designated
///             requirement: same identifier, same signing certificate
///             and its signature must carry the sandbox entitlement and the hardened runtime
///         不通过 → delete the copy; the host is not run (plugins show "could not start")
///
/// File and Security calls: never on the main thread.
enum HostCopies {
    struct Problem: Error, CustomStringConvertible {
        let description: String
    }

    static var directory: URL { Brand.supportDirectory.appendingPathComponent("plugin-hosts", isDirectory: true) }

    /// The copy's path, ready to run.
    static func prepare(_ name: String) -> Result<String, Problem> {
        let source = PluginPaths.helpers.appendingPathComponent(name)
        let target = directory.appendingPathComponent(name)
        guard let original = try? Data(contentsOf: source) else {
            return .failure(Problem(description: "\(name) is missing from the app"))
        }
        if (try? Data(contentsOf: target)) != original {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let temporary = directory.appendingPathComponent(".\(name).\(UUID().uuidString)")
                try original.write(to: temporary)
                guard chmod(temporary.path, 0o755) == 0, rename(temporary.path, target.path) == 0 else {
                    let why = String(cString: strerror(errno))
                    try? FileManager.default.removeItem(at: temporary)
                    return .failure(Problem(description: "could not put \(name) in place: \(why)"))
                }
            } catch {
                return .failure(Problem(description: "could not copy \(name): \(error.localizedDescription)"))
            }
        }
        if let problem = signatureProblem(copy: target, original: source) {
            // Nothing is left at the path QDuo starts: the launch fails instead.
            try? FileManager.default.removeItem(at: target)
            return .failure(problem)
        }
        return .success(target.path)
    }

    private static func signatureProblem(copy: URL, original: URL) -> Problem? {
        var originalCode: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(original as CFURL, [], &originalCode) == errSecSuccess, let originalCode,
              SecCodeCopyDesignatedRequirement(originalCode, [], &requirement) == errSecSuccess, let requirement else {
            return Problem(description: "the app's own \(original.lastPathComponent) is not signed")
        }
        var copyCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(copy as CFURL, [], &copyCode) == errSecSuccess, let copyCode else {
            return Problem(description: "\(copy.lastPathComponent) cannot be read")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        let status = SecStaticCodeCheckValidity(copyCode, flags, requirement)
        guard status == errSecSuccess else {
            return Problem(description: "the copy of \(copy.lastPathComponent) failed its signature check (\(status))")
        }
        return isolationProblem(copyCode, name: copy.lastPathComponent)
    }

    /// A host must be signed with the sandbox entitlement and the hardened
    /// runtime: a build without signing (`CODE_SIGNING_ALLOWED=NO`) would
    /// otherwise run plugin code with the user's full access to files.
    private static func isolationProblem(_ code: SecStaticCode, name: String) -> Problem? {
        var information: CFDictionary?
        let wanted = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
        guard SecCodeCopySigningInformation(code, wanted, &information) == errSecSuccess,
              let info = information as? [String: Any] else {
            return Problem(description: "\(name)'s signature cannot be read")
        }
        let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        guard entitlements?["com.apple.security.app-sandbox"] as? Bool == true else {
            return Problem(description: "\(name) is not signed with the sandbox entitlement (an unsigned build?); plugins do not run")
        }
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        guard flags & SecCodeSignatureFlags.runtime.rawValue != 0 else {
            return Problem(description: "\(name) is not signed with the hardened runtime; plugins do not run")
        }
        return nil
    }
}
