// QDuoConditionHost: runs every plugin's conditions.js (docs/plugin-system.html,
// section 9). Sandboxed with NO entitlements beyond the sandbox itself (no
// network), started disclaimed by QDuo. Wiring only; excluded from coverage.
import Foundation
import PluginJSRuntime
import HostAdapters

let inherited = InheritedPermissionCheck.inherited()
guard inherited.isEmpty else {
    let names = inherited.joined(separator: " and ")
    FileHandle.standardError.write(Data("QDuoConditionHost: this process can use \(names); refusing to run\n".utf8))
    exit(78)
}
let queue = DispatchQueue(label: "qduo.conditions.js")
let scheduler = DispatchQueueScheduler(queue: queue)
let stdio = StdioHost(scheduler: scheduler)
let runtime = ConditionHostRuntime(transport: stdio.transport,
                                   limiter: SPIExecutionLimiter(lookup: { dlsym(UnsafeMutableRawPointer(bitPattern: -2), $0) }))
stdio.run(receive: { runtime.receive($0) }, isFinished: { runtime.isFinished })
