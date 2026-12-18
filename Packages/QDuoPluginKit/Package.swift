// swift-tools-version:5.9
// QDuoPluginKit — the plugin system's logic, shared by the app, the two host
// executables and the command line. Design: docs/plugin-system.html (section 16).
//
// Every module except HostAdapters, AppAdapters and the two executables must reach
// 100% line coverage (scripts/plugin-coverage.sh). The adapters are thin layers over
// real system calls with no decisions in them; the integration tests cover them.
import PackageDescription

let package = Package(
    name: "QDuoPluginKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "PluginModel", targets: ["PluginModel"]),
        .library(name: "Conditions", targets: ["Conditions"]),
        .library(name: "PluginProtocol", targets: ["PluginProtocol"]),
        .library(name: "PluginSupervisor", targets: ["PluginSupervisor"]),
        .library(name: "PluginStore", targets: ["PluginStore"]),
        .library(name: "PluginJSRuntime", targets: ["PluginJSRuntime"]),
        .library(name: "PluginCLI", targets: ["PluginCLI"]),
        .library(name: "HostAdapters", targets: ["HostAdapters"]),
        .library(name: "AppAdapters", targets: ["AppAdapters"]),
        .executable(name: "QDuoPluginHost", targets: ["QDuoPluginHost"]),
        .executable(name: "QDuoConditionHost", targets: ["QDuoConditionHost"]),
    ],
    targets: [
        .target(name: "PluginModel"),
        .target(name: "Conditions", dependencies: ["PluginModel"]),
        .target(name: "PluginProtocol", dependencies: ["PluginModel"]),
        .target(name: "PluginSupervisor", dependencies: ["PluginModel", "PluginProtocol", "Conditions", "PluginStore"]),
        .target(name: "PluginStore", dependencies: ["PluginModel"]),
        .target(name: "PluginJSRuntime", dependencies: ["PluginModel", "PluginProtocol"]),
        .target(name: "PluginCLI", dependencies: ["PluginModel", "PluginProtocol", "PluginSupervisor",
                                                  "PluginStore", "PluginJSRuntime", "Conditions"],
                resources: [.copy("Resources/qduo.d.ts")]),
        .target(name: "HostAdapters", dependencies: ["PluginModel", "PluginProtocol", "PluginJSRuntime"]),
        .target(name: "AppAdapters", dependencies: ["PluginModel", "PluginProtocol", "PluginSupervisor", "PluginStore",
                                                    "PluginJSRuntime", "PluginCLI", "Conditions", "HostAdapters"]),
        .executableTarget(name: "QDuoPluginHost", dependencies: ["PluginJSRuntime", "HostAdapters"]),
        .executableTarget(name: "QDuoConditionHost", dependencies: ["PluginJSRuntime", "HostAdapters"]),

        .target(name: "PluginTestSupport", dependencies: ["PluginModel", "PluginStore", "PluginSupervisor",
                                                         "PluginJSRuntime", "PluginCLI"],
                path: "Tests/PluginTestSupport"),
        .testTarget(name: "PluginModelTests", dependencies: ["PluginModel"]),
        .testTarget(name: "ConditionsTests", dependencies: ["Conditions"]),
        .testTarget(name: "PluginProtocolTests", dependencies: ["PluginProtocol"]),
        .testTarget(name: "PluginSupervisorTests", dependencies: ["PluginSupervisor", "PluginTestSupport"]),
        .testTarget(name: "PluginStoreTests", dependencies: ["PluginStore", "PluginTestSupport"], resources: [.copy("Fixtures")]),
        .testTarget(name: "PluginJSRuntimeTests", dependencies: ["PluginJSRuntime"]),
        .testTarget(name: "PluginCLITests", dependencies: ["PluginCLI", "PluginStore", "PluginSupervisor", "PluginJSRuntime", "PluginTestSupport"]),
        // Real processes, real files, the real hosts (built by `swift build`
        // first; the tests skip when the binaries are missing). Covers the
        // adapters, which the line-coverage rule leaves out.
        .testTarget(name: "PluginIntegrationTests", dependencies: ["AppAdapters", "HostAdapters", "PluginSupervisor",
                                                                   "PluginStore", "PluginJSRuntime", "PluginProtocol",
                                                                   "PluginModel", "Conditions", "PluginCLI"]),
    ]
)
