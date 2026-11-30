import Foundation

/// What an AI agent's sandbox lets the command line do. Agents often run the
/// commands they are given inside a macOS sandbox: Codex runs every command in
/// one unless the user approves running it outside, WorkBuddy runs every
/// command in one and has no way out, and Cursor and Claude Code can do the
/// same.
///
/// The sandboxes differ in what they stop, so the command line asks about the
/// one thing it needs instead of refusing wherever there is a sandbox:
///
///     `cli apply`, `rollback`, `reload` hand their work to the running app
///     over distributed notifications → `canReachNotificationService`
///         WorkBuddy's sandbox allows that; Codex's default one does not
///
///     `cli info` asks Launch Services and the Keychain about this Mac, and
///     some sandboxes answer those wrongly ("not installed", an error) or
///     kill the process (drawing an SF Symbol connects to the window server)
///         → `isActive`: inside any sandbox those questions are skipped
///
/// See `docs/agent-config-flow.html`.
enum AgentSandbox {

    /// `sandbox_check(getpid(), NULL, 0)` from libsystem_sandbox: non-zero when
    /// this process runs under any sandbox profile. Looked up at run time, as
    /// the function has no public header.
    static let isActive: Bool = {
        typealias Check = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32) -> Int32
        guard let handle = dlopen(nil, RTLD_NOW), let symbol = dlsym(handle, "sandbox_check") else { return false }
        return unsafeBitCast(symbol, to: Check.self)(getpid(), nil, 0) != 0
    }()

    /// The service every distributed notification goes through.
    static let notificationService = "com.apple.distributed_notifications@Uv3"

    /// Whether this process may reach the distributed-notification service —
    /// the lookup that posting a notification makes first. A sandbox that
    /// forbids it makes the lookup fail (`BOOTSTRAP_NOT_PRIVILEGED`); the
    /// process is not killed for asking, which it can be for posting.
    ///
    /// `bootstrap_look_up` is declared in a public header (servers/bootstrap.h)
    /// that Swift does not import, so it is looked up at run time. When it
    /// cannot be found, or the bootstrap port cannot be read, the answer is
    /// "yes": posting is then tried as it would be outside any sandbox.
    static let canReachNotificationService: Bool = {
        typealias LookUp = @convention(c) (mach_port_t, UnsafePointer<CChar>, UnsafeMutablePointer<mach_port_t>) -> kern_return_t
        guard let handle = dlopen(nil, RTLD_NOW), let symbol = dlsym(handle, "bootstrap_look_up") else { return true }
        var bootstrap: mach_port_t = 0
        guard task_get_special_port(mach_task_self_, TASK_BOOTSTRAP_PORT, &bootstrap) == KERN_SUCCESS else { return true }
        var port: mach_port_t = 0
        let result = unsafeBitCast(symbol, to: LookUp.self)(bootstrap, notificationService, &port)
        if result == KERN_SUCCESS { mach_port_deallocate(mach_task_self_, port) }
        return result == KERN_SUCCESS
    }()
}
