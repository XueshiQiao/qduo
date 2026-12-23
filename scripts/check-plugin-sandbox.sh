#!/bin/bash
# Checks the plugin hosts of a built QDuo.app (docs/plugin-system.html, sections 11 and 12):
#
#   each host in Contents/Helpers:
#       signature valid; hardened runtime
#       entitlements: app-sandbox on; QDuoPluginHost has network.client, QDuoConditionHost has no network
#   a copy outside the bundle (as QDuo runs it), started with responsibility disclaimed:
#       the kernel says it is sandboxed
#       it does not exit 78 (no inherited Accessibility or Screen Recording)
#   (that QDuoConditionHost has no network is checked on its entitlements: sandbox_check's
#   "network-outbound" answers "denied" for both hosts, so it cannot tell them apart)
#
# Usage: scripts/check-plugin-sandbox.sh <path to QDuo.app>
set -euo pipefail
APP="${1:?usage: $0 <QDuo.app>}"
HELPERS="$APP/Contents/Helpers"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail=0
say() { printf '%s\n' "$*"; }
bad() { say "FAIL: $*"; fail=1; }

cat > "$WORK/probe.swift" <<'SWIFT'
import Foundation
// Starts a program disclaimed with stdin on a pipe, asks the kernel about its
// sandbox, then closes stdin and reports the exit code.
typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
typealias SandboxCheck = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32, UnsafePointer<CChar>?) -> Int32
let handle = UnsafeMutableRawPointer(bitPattern: -2)
let disclaim = unsafeBitCast(dlsym(handle, "responsibility_spawnattrs_setdisclaim")!, to: Disclaim.self)
let check = unsafeBitCast(dlsym(handle, "sandbox_check")!, to: SandboxCheck.self)
let path = CommandLine.arguments[1]
var fds: [Int32] = [0, 0]
pipe(&fds)
var attr: posix_spawnattr_t?
posix_spawnattr_init(&attr)
_ = disclaim(&attr, 1)
var actions: posix_spawn_file_actions_t?
posix_spawn_file_actions_init(&actions)
posix_spawn_file_actions_adddup2(&actions, fds[0], 0)
posix_spawn_file_actions_addclose(&actions, fds[1])
var pid: pid_t = 0
let argv: [UnsafeMutablePointer<CChar>?] = [strdup(path), nil]
guard posix_spawn(&pid, path, &actions, &attr, argv, environ) == 0 else { print("spawn-failed"); exit(1) }
close(fds[0])
// The first start after a build is slow (macOS makes the sandbox container):
// ask every 0.1 s, for up to 3 s.
var sandboxed = false
for _ in 0..<30 {
    usleep(100_000)
    if check(pid, nil, 0, nil) != 0 { sandboxed = true; break }
}
close(fds[1])
var status: Int32 = 0
waitpid(pid, &status, 0)
print("sandboxed=\(sandboxed) exit=\((status >> 8) & 0xff)")
SWIFT
swiftc -O "$WORK/probe.swift" -o "$WORK/probe" 2>/dev/null

for host in QDuoPluginHost QDuoConditionHost; do
    bin="$HELPERS/$host"
    [ -x "$bin" ] || { bad "$host is missing"; continue; }
    codesign --verify --strict "$bin" 2>/dev/null || bad "$host: signature does not verify"
    flags=$(codesign -dv "$bin" 2>&1 | grep -o 'flags=[^ ]*' || true)
    [[ "$flags" == *runtime* ]] || bad "$host: no hardened runtime"
    ents=$(codesign -d --entitlements :- "$bin" 2>/dev/null || true)
    grep -q 'com.apple.security.app-sandbox' <<<"$ents" || bad "$host: no app-sandbox entitlement"
    if [ "$host" = QDuoPluginHost ]; then
        grep -q 'com.apple.security.network.client' <<<"$ents" || bad "$host: no network.client entitlement"
    else
        grep -q 'com.apple.security.network' <<<"$ents" && bad "$host: has a network entitlement"
    fi
    cp "$bin" "$WORK/$host"
    result=$("$WORK/probe" "$WORK/$host")
    say "$host: $result"
    [[ "$result" == *sandboxed=true* ]] || bad "$host: not sandboxed when started"
    [[ "$result" == *exit=78* ]] && bad "$host: refused to run (it found an inherited permission)"
done

[ $fail = 0 ] && say "plugin hosts: ok" || exit 1
