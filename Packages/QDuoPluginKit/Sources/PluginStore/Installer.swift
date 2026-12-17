import Foundation
import PluginModel

/// Where a plugin is installed from.
public enum InstallSource: Equatable, Sendable {
    case folder(String)
    case archive(String)
}

/// A plugin copied into the staging directory and checked. Everything that will
/// be pinned was read into memory ONCE, here; the hashes recorded on approval are
/// these, never a second read of the disk (docs section 13).
public struct StagedPlugin: Equatable, Sendable {
    public var stagingPath: String
    public var manifest: PluginManifest
    /// Relative path → bytes, for every pinned file (see `InstalledPlugin.pinnedFiles`).
    public var pinnedContents: [String: Data]
    /// Relative path → SHA-256 hex of `pinnedContents`.
    public var hashes: [String: String]
    /// Warnings (errors make staging fail).
    public var warnings: [ValidationIssue]
    public var source: InstalledPlugin.Source
    /// The archive carried a quarantine attribute, now also on the staged files.
    public var quarantined: Bool
}

public enum StageFailure: Error, Equatable, Sendable {
    /// The package is wrong; every problem found.
    case invalid([ValidationIssue])
    case io(String)
}

/// Copies or unpacks a plugin into `<plugins>/.staging/<random>/` and checks it.
public final class PluginStager {
    /// `maxArchiveBytes`: an archive larger than this is refused by its size, before
    /// it is read into memory.
    public init(fileSystem: FileSystem, reader: ManifestReader, pluginsDirectory: String,
                randomName: @escaping () -> String, maxArchiveBytes: UInt64 = PluginLimits.maxPackageBytes) {
        unimplemented()
    }

    /// Checks beyond the manifest: referenced files exist inside the folder (after
    /// resolving symlinks), `command[0]` is executable, conditions.js ≤ 256 KB
    /// (`fileTooLarge`), icons are PNG ≤ 512 KB and ≤ 1024 px (`ImageHeader`), no
    /// reserved `_` names at the top, and NO symbolic link anywhere in the folder
    /// points outside it (referenced or not). Quarantine attributes are kept,
    /// from an archive and from a folder alike. A folder whose manifest sits in
    /// its only subfolder is used from there.
    public func stage(_ source: InstallSource) -> Result<StagedPlugin, StageFailure> { unimplemented() }

    /// Deletes staging folders left behind (QDuo quit while a dialog was open).
    public func removeLeftoverStaging() { unimplemented() }

    public func discard(_ staged: StagedPlugin) { unimplemented() }
}

/// What installing `staged` over the current state means (docs section 13).
public enum InstallPlan: Equatable, Sendable {
    case fresh
    case update(from: SemanticVersion, added: PermissionAdditions, runtimeChanged: Bool)
    case sameVersion(added: PermissionAdditions, runtimeChanged: Bool)
    case downgrade(from: SemanticVersion, added: PermissionAdditions, runtimeChanged: Bool)
    /// Official prefixes are refused for anything that is not an official plugin.
    case refusedReservedID(prefix: String)

    public static func make(existing: InstalledPlugin?, new manifest: PluginManifest,
                            allowReservedIDs: Bool) -> InstallPlan {
        unimplemented()
    }
}

/// Moves a staged plugin into place and keeps the record in step.
public final class PluginInstaller {
    public init(fileSystem: FileSystem, records: InstallRecordStore, pluginsDirectory: String,
                now: @escaping () -> Date) {
        unimplemented()
    }

    /// After the user approved. Replaces any older folder (old one moved aside,
    /// new one renamed in), writes the record with the staged hashes and the
    /// granted permissions, and only then deletes the old folder. If the rename or
    /// the record write fails, the old folder is moved back, so folder and record
    /// never disagree.
    public func commit(_ staged: StagedPlugin, granted: Permissions, record: InstallRecord) throws -> InstallRecord {
        unimplemented()
    }

    /// Records a development-mode plugin (no copy, no hashes).
    public func registerDevelopment(manifest: PluginManifest, folder: String, granted: Permissions,
                                    record: InstallRecord) throws -> InstallRecord {
        unimplemented()
    }

    /// Removes the folder (not a development folder, which is the author's) and
    /// the record entry; `removeData` also deletes `<plugin-data>/<id>`.
    public func uninstall(_ id: PluginID, removeData: Bool, dataDirectory: String,
                          record: InstallRecord) throws -> InstallRecord {
        unimplemented()
    }
}

/// Before a plugin process starts: read the pinned files into memory, compare
/// with the record, hand back the bytes that were compared (docs section 12).
public struct LaunchVerifier: Sendable {
    public init() {}

    public enum Failure: Error, Equatable, Sendable {
        case folderMissing
        case fileMissing(String)
        case changed([String])
        case extraFile(String)
        case io(String)
    }

    /// JS plugins: every file is pinned, so an added file fails too (the folder
    /// must be what the user approved). Process plugins: only the pinned files are
    /// compared. `__MACOSX/` and `.DS_Store` are ignored everywhere.
    public func verify(_ plugin: InstalledPlugin, fileSystem: FileSystem) -> Result<[String: Data], Failure> {
        unimplemented()
    }
}

/// Which files development mode watches: the manifest and what it references
/// for JS plugins, the manifest only for process plugins (docs section 13).
public enum DevelopmentWatch {
    public static func files(for manifest: PluginManifest) -> [String] { unimplemented() }
}

/// Carries preference values across an update (docs section 13): same-id values
/// whose type still fits are kept, new ids get their default, removed ids are
/// dropped. Returns the secret ids that no longer exist (to delete from the
/// keychain).
public enum PreferenceMigration {
    public static func migrate(_ old: [String: JSONValue], to manifest: PluginManifest,
                               previousSecretIDs: Set<String>) -> (values: [String: JSONValue], removedSecrets: Set<String>) {
        unimplemented()
    }
}

public enum SHA256Hex {
    public static func digest(_ data: Data) -> String { unimplemented() }
}

/// Before starting a plugin, especially one in development mode whose files are
/// not pinned: compares what the user approved (the record) with the manifest on
/// disk now (docs section 13). Anything that widens what the plugin can do needs
/// a new confirmation; a sandboxed agent must not be able to turn a JS plugin into
/// a process plugin by editing qduo-plugin.json.
public enum LaunchGate {
    public enum Reason: Equatable, Sendable {
        case idChanged(PluginID)
        case runtimeChanged
        case commandChanged
        case permissionsAdded(PermissionAdditions)
    }
    public enum Decision: Equatable, Sendable {
        case launch
        case needsConfirmation([Reason])
    }
    public static func decide(installed: InstalledPlugin, current manifest: PluginManifest) -> Decision { unimplemented() }
}
