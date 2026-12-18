import CryptoKit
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
    private let fs: FileSystem
    private let reader: ManifestReader
    private let randomName: () -> String
    private let maxArchiveBytes: UInt64
    private let stagingRoot: String

    public init(fileSystem: FileSystem, reader: ManifestReader, pluginsDirectory: String,
                randomName: @escaping () -> String, maxArchiveBytes: UInt64 = PluginLimits.maxPackageBytes) {
        self.fs = fileSystem
        self.reader = reader
        self.randomName = randomName
        self.maxArchiveBytes = maxArchiveBytes
        self.stagingRoot = (pluginsDirectory as NSString).appendingPathComponent(".staging")
    }

    /// Checks beyond the manifest: referenced files exist inside the folder (after
    /// resolving symlinks), `command[0]` is executable, conditions.js ≤ 256 KB
    /// (`fileTooLarge`), icons are PNG ≤ 512 KB and ≤ 1024 px (`ImageHeader`), no
    /// reserved `_` names at the top, and NO symbolic link anywhere in the folder
    /// points outside it (referenced or not). Quarantine attributes are kept,
    /// from an archive and from a folder alike. A folder whose manifest sits in
    /// its only subfolder is used from there.
    public func stage(_ source: InstallSource) -> Result<StagedPlugin, StageFailure> {
        let staging = (stagingRoot as NSString).appendingPathComponent(randomName())
        do {
            try fs.createDirectory(stagingRoot)
            let recordedSource: InstalledPlugin.Source
            switch source {
            case .folder(let path):
                try copyFolder(path, to: staging)
                recordedSource = .folder(path: path)
            case .archive(let path):
                try unpack(path, to: staging)
                recordedSource = .archive(fileName: (path as NSString).lastPathComponent)
            }
            var staged = try check(staging)
            staged.source = recordedSource
            return .success(staged)
        } catch let failure as StageFailure {
            try? fs.removeItem(staging)
            return .failure(failure)
        } catch {
            try? fs.removeItem(staging)
            return .failure(.io("\(error)"))
        }
    }

    /// Deletes staging folders left behind (QDuo quit while a dialog was open).
    public func removeLeftoverStaging() {
        guard let entries = try? fs.entries(in: stagingRoot) else { return }
        for entry in entries where !entry.relativePath.contains("/") {
            try? fs.removeItem((stagingRoot as NSString).appendingPathComponent(entry.relativePath))
        }
    }

    public func discard(_ staged: StagedPlugin) {
        try? fs.removeItem(staged.stagingPath)
    }

    // MARK: Getting the files into staging

    private func invalid(_ code: IssueCode, _ arguments: [String] = []) -> StageFailure {
        .invalid([ValidationIssue(.error, "", code, arguments)])
    }

    /// The folder to use: the one given, or its only subfolder when the manifest
    /// sits there (a plugin folder inside a download folder).
    private func pluginRoot(of folder: String) throws -> String {
        if fs.itemType(at: (folder as NSString).appendingPathComponent(PluginManifest.fileName)) != nil { return folder }
        let top = try fs.entries(in: folder).filter {
            !$0.relativePath.contains("/") && !PackageFiles.isNoise($0.relativePath)
        }
        if top.count == 1, top[0].type == .directory {
            let inner = (folder as NSString).appendingPathComponent(top[0].relativePath)
            if fs.itemType(at: (inner as NSString).appendingPathComponent(PluginManifest.fileName)) != nil { return inner }
        }
        throw invalid(.manifestNotFound)
    }

    private func copyFolder(_ path: String, to staging: String) throws {
        let root = try pluginRoot(of: path)
        // The package limits apply to a folder too, before anything is copied.
        var count = 0
        var total: UInt64 = 0
        for entry in try fs.entries(in: root) where entry.type != .directory {
            count += 1
            total += entry.size
        }
        if count > PluginLimits.maxPackageFiles { throw invalid(.archiveTooManyFiles, [String(PluginLimits.maxPackageFiles)]) }
        if total > PluginLimits.maxPackageBytes { throw invalid(.archiveTooLarge, [String(PluginLimits.maxPackageBytes)]) }
        try fs.copyItem(from: root, to: staging)
    }

    private func unpack(_ path: String, to staging: String) throws {
        if try fs.size(of: path) > maxArchiveBytes { throw invalid(.archiveTooLarge, [String(maxArchiveBytes)]) }
        let data = try fs.contents(of: path)
        let zip: ZipArchive
        do { zip = try ZipArchive(data: data) } catch let problem as ZipProblem { throw StageFailure.invalid([problem.issue]) }
        // Finder and ditto put everything in one top folder: strip it when the
        // manifest is inside it.
        let prefix = ZipLayout.commonFolder(zip.entries.map(\.path))
        let quarantine = fs.quarantine(of: path)
        try fs.createDirectory(staging)
        var budget = ZipArchive.Limits().maxTotalBytes
        for entry in zip.entries {
            let relative = String(entry.path.dropFirst(prefix.count))
            if relative.isEmpty { continue }
            let target = (staging as NSString).appendingPathComponent(relative)
            if entry.isDirectory {
                try fs.createDirectory(target)
                continue
            }
            let bytes: Data
            do { bytes = try zip.extract(entry, from: data, budget: &budget) } catch let problem as ZipProblem {
                throw StageFailure.invalid([problem.issue])
            }
            try fs.createDirectory((target as NSString).deletingLastPathComponent)
            try fs.write(bytes, to: target)
            try fs.setPermissions(target, posix: ZipArchive.extractedMode(for: entry))
            if let quarantine { try fs.setQuarantine(quarantine, on: target) }
        }
    }

    // MARK: Checking what was staged

    private func check(_ staging: String) throws -> StagedPlugin {
        func full(_ relative: String) -> String { (staging as NSString).appendingPathComponent(relative) }
        let root = fs.resolvingSymlinks(staging)
        func isInside(_ path: String) -> Bool {
            let resolved = fs.resolvingSymlinks(path)
            return resolved == root || resolved.hasPrefix(root + "/")
        }

        guard let manifestData = try? fs.contents(of: full(PluginManifest.fileName)) else { throw invalid(.manifestNotFound) }
        let outcome = reader.read(manifestData)
        var issues = outcome.issues.filter { $0.severity == .error }
        let warnings = outcome.issues.filter { $0.severity == .warning }

        let entries = try fs.entries(in: staging).filter { !PackageFiles.isNoise($0.relativePath) }
        for entry in entries {
            if entry.type == .symlink && !isInside(full(entry.relativePath)) {
                issues.append(ValidationIssue(.error, "", .pathOutsidePlugin, [entry.relativePath]))
            }
            if !entry.relativePath.contains("/") && entry.relativePath.hasPrefix("_") {
                issues.append(ValidationIssue(.error, "", .reservedFileName, [entry.relativePath]))
            }
        }
        guard let manifest = outcome.manifest, !issues.hasErrors else { throw StageFailure.invalid(issues) }

        // Every symbolic link already stays inside, so a referenced path can only
        // leave the folder through one created since the scan; report it as such.
        for file in manifest.referencedFiles {
            let path = full(file)
            if !isInside(path) || fs.itemType(at: fs.resolvingSymlinks(path)) != .file {
                issues.append(ValidationIssue(.error, "", isInside(path) ? .fileMissing : .pathOutsidePlugin, [file]))
            }
        }
        guard !issues.hasErrors else { throw StageFailure.invalid(issues) }

        if case .process(let command, _) = manifest.runtime, !fs.isExecutable(full(command[0])) {
            issues.append(ValidationIssue(.error, "", .notExecutable, [command[0]]))
        }
        if let conditions = manifest.conditionsFile,
           try fs.size(of: full(conditions)) > UInt64(PluginLimits.maxConditionsFileBytes) {
            issues.append(ValidationIssue(.error, "", .fileTooLarge, [conditions, String(PluginLimits.maxConditionsFileBytes)]))
        }
        for action in manifest.actions {
            guard case .file(let icon) = action.icon else { continue }
            if let problem = PackageFiles.iconProblem(try fs.contents(of: full(icon))) {
                issues.append(ValidationIssue(.error, "", .iconInvalid, [icon, problem]))
            }
        }
        guard !issues.hasErrors else { throw StageFailure.invalid(issues) }

        // Read every pinned file once; these bytes are what gets hashed.
        let pinnedPaths: [String]
        if manifest.runtime.isProcess {
            pinnedPaths = [PluginManifest.fileName] + (manifest.conditionsFile.map { [ManifestPath.normalized($0)] } ?? [])
        } else {
            pinnedPaths = entries.filter { $0.type != .directory }.map(\.relativePath)
        }
        var contents: [String: Data] = [:]
        for path in pinnedPaths { contents[path] = try fs.contents(of: full(path)) }
        let quarantined = entries.contains { fs.quarantine(of: full($0.relativePath)) != nil }
        return StagedPlugin(stagingPath: staging, manifest: manifest, pinnedContents: contents,
                            hashes: contents.mapValues(SHA256Hex.digest), warnings: warnings,
                            source: .folder(path: ""), quarantined: quarantined)
    }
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
        if !allowReservedIDs, let prefix = manifest.id.reservedPrefix { return .refusedReservedID(prefix: prefix) }
        guard let existing else { return .fresh }
        let added = existing.granted.additions(in: manifest.permissions)
        let runtimeChanged = LaunchGate.runtimeReason(approved: existing.runtime, current: manifest.runtime) != nil
        if manifest.version > existing.version {
            return .update(from: existing.version, added: added, runtimeChanged: runtimeChanged)
        }
        if manifest.version == existing.version { return .sameVersion(added: added, runtimeChanged: runtimeChanged) }
        return .downgrade(from: existing.version, added: added, runtimeChanged: runtimeChanged)
    }
}

/// Moves a staged plugin into place and keeps the record in step.
public final class PluginInstaller {
    private let fs: FileSystem
    private let records: InstallRecordStore
    private let pluginsDirectory: String
    private let now: () -> Date

    public init(fileSystem: FileSystem, records: InstallRecordStore, pluginsDirectory: String,
                now: @escaping () -> Date) {
        self.fs = fileSystem
        self.records = records
        self.pluginsDirectory = pluginsDirectory
        self.now = now
    }

    /// After the user approved. Replaces any older folder (old one moved aside,
    /// new one renamed in), writes the record with the staged hashes and the
    /// granted permissions, and only then deletes the old folder. If the rename or
    /// the record write fails, the old folder is moved back, so folder and record
    /// never disagree.
    public func commit(_ staged: StagedPlugin, granted: Permissions, record: InstallRecord) throws -> InstallRecord {
        let id = staged.manifest.id
        let destination = (pluginsDirectory as NSString).appendingPathComponent(id.rawValue)
        let aside = (pluginsDirectory as NSString).appendingPathComponent(".\(id.rawValue).old")
        if fs.itemType(at: aside) != nil { try fs.removeItem(aside) }      // left by a crash
        let hadOld = fs.itemType(at: destination) != nil
        if hadOld { try fs.moveItem(from: destination, to: aside) }
        func restore() {
            if hadOld { try? fs.moveItem(from: aside, to: destination) }
        }
        do {
            try fs.moveItem(from: staged.stagingPath, to: destination)
        } catch {
            restore()
            throw error
        }
        var next = record
        next.plugins[id] = InstalledPlugin(
            id: id, version: staged.manifest.version, mode: .installed, location: destination, source: staged.source,
            runtime: staged.manifest.runtime, granted: granted, pinnedFiles: staged.hashes,
            installedAt: now().timeIntervalSince1970)
        let saved: InstallRecord
        do {
            saved = try records.save(next)
        } catch {
            try? fs.removeItem(destination)
            restore()
            throw error
        }
        if hadOld { try? fs.removeItem(aside) }
        return saved
    }

    /// Records a development-mode plugin (no copy, no hashes).
    public func registerDevelopment(manifest: PluginManifest, folder: String, granted: Permissions,
                                    record: InstallRecord) throws -> InstallRecord {
        var next = record
        next.plugins[manifest.id] = InstalledPlugin(
            id: manifest.id, version: manifest.version, mode: .development, location: folder,
            source: .development(path: folder), runtime: manifest.runtime, granted: granted, pinnedFiles: [:],
            installedAt: now().timeIntervalSince1970)
        return try records.save(next)
    }

    /// Removes the folder (not a development folder, which is the author's) and
    /// the record entry; `removeData` also deletes `<plugin-data>/<id>`.
    ///
    /// The record is saved first: a folder left behind by a failed delete is
    /// never loaded (nothing in the record points at it), while a record pointing
    /// at a deleted folder would look like a broken plugin.
    public func uninstall(_ id: PluginID, removeData: Bool, dataDirectory: String,
                          record: InstallRecord) throws -> InstallRecord {
        var next = record
        let entry = next.plugins.removeValue(forKey: id)
        let saved = try records.save(next)
        // Only folders inside the plugins directory are QDuo's to delete.
        if let location = entry?.location, entry?.mode != .development,
           location.hasPrefix(pluginsDirectory + "/"), fs.itemType(at: location) != nil {
            try? fs.removeItem(location)
        }
        let data = (dataDirectory as NSString).appendingPathComponent(id.rawValue)
        if removeData, fs.itemType(at: data) != nil { try? fs.removeItem(data) }
        return saved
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
    public func verify(_ plugin: InstalledPlugin, fileSystem fs: FileSystem) -> Result<[String: Data], Failure> {
        if plugin.mode == .development { return .success([:]) }
        guard fs.itemType(at: fs.resolvingSymlinks(plugin.location)) == .directory else { return .failure(.folderMissing) }
        func full(_ relative: String) -> String { (plugin.location as NSString).appendingPathComponent(relative) }
        var contents: [String: Data] = [:]
        for path in plugin.pinnedFiles.keys.sorted() {
            guard fs.itemType(at: full(path)) != nil else { return .failure(.fileMissing(path)) }
            do { contents[path] = try fs.contents(of: full(path)) } catch { return .failure(.io("\(error)")) }
        }
        let changed = plugin.pinnedFiles.keys.sorted().filter { SHA256Hex.digest(contents[$0]!) != plugin.pinnedFiles[$0] }
        if !changed.isEmpty { return .failure(.changed(changed)) }
        if !plugin.isProcessPlugin {
            let present: [FileEntry]
            do { present = try fs.entries(in: plugin.location) } catch { return .failure(.io("\(error)")) }
            let extra = present.filter {
                $0.type != .directory && !PackageFiles.isNoise($0.relativePath) && plugin.pinnedFiles[$0.relativePath] == nil
            }
            if let first = extra.map(\.relativePath).sorted().first { return .failure(.extraFile(first)) }
        }
        return .success(contents)
    }
}

/// Which files development mode watches: the manifest and what it references
/// for JS plugins, the manifest only for process plugins (docs section 13).
public enum DevelopmentWatch {
    public static func files(for manifest: PluginManifest) -> [String] {
        manifest.runtime.isProcess ? [PluginManifest.fileName] : [PluginManifest.fileName] + manifest.referencedFiles
    }
}

/// Carries preference values across an update (docs section 13): same-id values
/// whose type still fits are kept, new ids get their default, removed ids are
/// dropped. Returns the secret ids that no longer exist (to delete from the
/// keychain).
public enum PreferenceMigration {
    public static func migrate(_ old: [String: JSONValue], to manifest: PluginManifest,
                               previousSecretIDs: Set<String>) -> (values: [String: JSONValue], removedSecrets: Set<String>) {
        var values: [String: JSONValue] = [:]
        var secrets = Set<String>()
        for preference in manifest.preferences {
            if preference.kind == .secret {
                secrets.insert(preference.id)
                continue
            }
            if let value = old[preference.id], fits(value, preference) {
                values[preference.id] = value
            } else if let value = preference.defaultValue {
                values[preference.id] = value
            }
        }
        return (values, previousSecretIDs.subtracting(secrets))
    }

    static func fits(_ value: JSONValue, _ preference: PluginManifest.Preference) -> Bool {
        switch (preference.kind, value) {
        case (.string, .string), (.text, .string), (.number, .number), (.boolean, .bool): return true
        case (.choice, .string(let s)): return preference.choices.contains { $0.value == s }
        default: return false
        }
    }
}

public enum SHA256Hex {
    public static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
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
    public static func decide(installed: InstalledPlugin, current manifest: PluginManifest) -> Decision {
        var reasons: [Reason] = []
        if manifest.id != installed.id { reasons.append(.idChanged(manifest.id)) }
        if let reason = runtimeReason(approved: installed.runtime, current: manifest.runtime) { reasons.append(reason) }
        let added = installed.granted.additions(in: manifest.permissions)
        if !added.isEmpty { reasons.append(.permissionsAdded(added)) }
        return reasons.isEmpty ? .launch : .needsConfirmation(reasons)
    }

    /// A different kind of plugin, or a process plugin that now runs a
    /// different command. `requires` and the JS main file are not widenings.
    static func runtimeReason(approved: PluginManifest.Runtime, current: PluginManifest.Runtime) -> Reason? {
        switch (approved, current) {
        case (.js, .js): return nil
        case (.process(let a, _), .process(let b, _)): return a == b ? nil : .commandChanged
        default: return .runtimeChanged
        }
    }
}

/// Rules shared by staging, verification and archives.
public enum PackageFiles {
    /// `__MACOSX/` and `.DS_Store` anywhere: ignored, never pinned.
    public static func isNoise(_ relativePath: String) -> Bool { ZipArchive.isMacNoise(relativePath) }

    /// Why an icon cannot be used, or nil: PNG, at most 512 KB and 1024 px a side.
    public static func iconProblem(_ data: Data) -> String? {
        if data.count > PluginLimits.maxIconBytes { return "larger than \(PluginLimits.maxIconBytes) bytes" }
        guard let header = ImageHeader.dimensions(of: data), header.format == .png else { return "not a PNG file" }
        let edge = PluginLimits.maxIconEdge
        if header.width > edge || header.height > edge { return "larger than \(edge) × \(edge) pixels" }
        return nil
    }
}

enum ZipLayout {
    /// "folder/" when every entry is inside that one top folder and the
    /// manifest is directly in it; "" otherwise.
    static func commonFolder(_ paths: [String]) -> String {
        if paths.contains(PluginManifest.fileName) { return "" }
        let tops = Set(paths.map { String($0.prefix { $0 != "/" }) })
        guard tops.count == 1, let top = tops.first, paths.contains("\(top)/\(PluginManifest.fileName)") else { return "" }
        return top + "/"
    }
}
