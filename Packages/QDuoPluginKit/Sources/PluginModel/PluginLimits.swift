import Foundation

/// Every number the design fixes, in one place, so tests and code agree
/// (docs/plugin-system.html, sections 5, 8, 9, 11).
public enum PluginLimits {
    // Messages
    public static let maxMessageBytes = 16 * 1024 * 1024
    public static let maxWriteQueueBytes = 64 * 1024 * 1024

    // Context
    public static let maxTextBytes = 1024 * 1024
    public static let maxScreenshotBytes = 8 * 1024 * 1024
    public static let maxScreenshotEdge = 2048

    // Results
    public static let maxImageResultBytes = 8 * 1024 * 1024
    public static let maxImageResultEdge = 4096
    public static let maxPanelBytesWhileStreaming = 256 * 1024
    public static let maxPanelBytesFinal = 1024 * 1024
    public static let minPanelRefreshInterval: TimeInterval = 1.0 / 30

    // Per call
    public static let maxAIRequestsPerCall = 20
    public static let maxOpenURLPerCall = 3
    public static let maxNotificationsPerCall = 3
    public static let maxChooseItems = 500
    public static let maxInputMenus = 4
    public static let callWallClockLimit: TimeInterval = 30 * 60
    public static let cancelGrace: TimeInterval = 5

    // Per plugin
    public static let maxConcurrentCalls = 8
    public static let maxStorageBytes = 5 * 1024 * 1024
    public static let maxStorageValueBytes = 1024 * 1024
    public static let maxStorageKeyLength = 256
    public static let maxLogBytes = 2 * 1024 * 1024

    // Process lifecycle
    public static let initializeTimeout: TimeInterval = 5
    public static let shutdownGrace: TimeInterval = 2
    public static let terminateGrace: TimeInterval = 2
    public static let idleExit: TimeInterval = 5 * 60
    public static let jsHostMemoryLimit: UInt64 = 256 * 1024 * 1024
    public static let conditionHostMemoryLimit: UInt64 = 128 * 1024 * 1024
    public static let memoryCheckInterval: TimeInterval = 0.5
    public static let crashLimit = 3
    public static let crashWindow: TimeInterval = 10 * 60

    // App-wide
    public static let maxLongRunningTasks = 5

    // Conditions
    public static let conditionBudget: TimeInterval = 0.030
    public static let jsConditionTimeLimit: TimeInterval = 0.010
    public static let maxConditionTextBytes = 16 * 1024
    public static let maxConditionsFileBytes = 256 * 1024
    public static let conditionKillLimit = 3
    public static let conditionKillWindow: TimeInterval = 10 * 60

    // Icons
    public static let maxIconBytes = 512 * 1024
    public static let maxIconEdge = 1024

    // Packages
    public static let maxPackageBytes: UInt64 = 200 * 1024 * 1024
    public static let maxPackageFiles = 5000
}

/// The error codes QDuo adds to JSON-RPC's (docs section 8).
public enum PluginErrorCode: Int, Sendable, CaseIterable {
    case permissionDenied = -32001
    case userCancelled = -32002
    case timedOut = -32003
    case interfaceClosed = -32004
    case callEnded = -32005
    case limitExceeded = -32006
    case notNow = -32007
}
