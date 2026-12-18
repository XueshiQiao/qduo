// QDuoPluginHost: runs ONE JS plugin (docs/plugin-system.html, sections 3 and 6).
// Sandboxed (network.client only), started disclaimed by QDuo. Wiring only; the
// logic is in PluginJSRuntime. Excluded from the coverage rule.
import Foundation
import PluginJSRuntime
import HostAdapters

let inherited = InheritedPermissionCheck.inherited()
guard inherited.isEmpty else {
    let names = inherited.joined(separator: " and ")
    FileHandle.standardError.write(Data("QDuoPluginHost: this process can use \(names); refusing to run plugin code\n".utf8))
    exit(78)
}
let queue = DispatchQueue(label: "qduo.plugin.js")
let scheduler = DispatchQueueScheduler(queue: queue)
let stdio = StdioHost(scheduler: scheduler)
let runtime = PluginHostRuntime(transport: stdio.transport, network: URLSessionNetworkClient(scheduler: scheduler),
                                scheduler: scheduler)
stdio.run(receive: { runtime.receive($0) }, isFinished: { runtime.isFinished })
