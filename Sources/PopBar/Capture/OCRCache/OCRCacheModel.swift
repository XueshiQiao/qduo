import Foundation
import CryptoKit

/// The pure part of the Vision compile-cache experiment (see docs/ocr-cache-monitor-plan.md):
/// reading the cache directory, and turning measurements into verdicts. No timers, no
/// Vision, no AppKit — so the unit tests can run all of it against a temporary folder.
///
/// Background: before Vision recognizes text for the first time, macOS compiles the
/// recognizer's networks for the Neural Engine. What it keeps afterwards lives at
/// `~/Library/Caches/<bundle id>/com.apple.e5rt.e5bundlecache/<macOS build>/<model hash>/<x>.bundle/…`.
/// When that is gone, the next recognition pays the compile again (12–25 s on macOS 27).
enum OCRCacheModel {

    // MARK: - File check

    /// What the file check concluded about the cache directory.
    enum FileState: String, Codable {
        /// Every model of the baseline is there and none of its files is empty.
        case complete
        /// The directory is there but a model of the baseline is missing or has no files.
        case missingModels
        /// There is no directory for the current macOS build at all.
        case noBuildDirectory
        /// Some file in the directory has zero bytes (reported elsewhere to make Vision fail).
        case emptyFiles
        /// There are models, but no recognition has succeeded yet to say which ones are expected.
        case noBaseline

        /// Whether the file check claims the cache is usable. `nil` = cannot say.
        var claimsUsable: Bool? {
            switch self {
            case .complete: return true
            case .missingModels, .noBuildDirectory, .emptyFiles: return false
            case .noBaseline: return nil
            }
        }
    }

    /// One model directory (`<model hash>/`) as found on disk.
    struct ModelEntry: Codable, Equatable {
        /// The model directory's name (a hash).
        let model: String
        /// Names of the `.bundle` directories inside it.
        let bundles: [String]
        /// Regular files under it, and how many of them are empty.
        let files: Int
        let emptyFiles: Int
        let bytes: Int
        /// When the oldest `.bundle` inside it was created — i.e. when this model was last compiled.
        let compiledAt: Date?
        /// A short digest of the `model.anehash` files' contents, to see whether a recompile changes them.
        let anehashDigest: String?

        /// A model counts as present only if it has at least one non-empty file.
        var hasContent: Bool { files - emptyFiles > 0 }
    }

    struct Snapshot: Codable, Equatable {
        let state: FileState
        let osBuild: String
        /// Whether `com.apple.e5rt.e5bundlecache` itself exists, and the per-build folder inside it.
        let cacheRootExists: Bool
        let buildDirExists: Bool
        let entries: [ModelEntry]
        /// Baseline models that are missing or empty, and models present that the baseline does not list.
        let missing: [String]
        let extra: [String]

        var models: Int { entries.filter(\.hasContent).count }
        var bundles: Int { entries.reduce(0) { $0 + $1.bundles.count } }
        var bytes: Int { entries.reduce(0) { $0 + $1.bytes } }
        var emptyFiles: Int { entries.reduce(0) { $0 + $1.emptyFiles } }
        /// The model hashes that have content — what becomes the baseline after a warm probe.
        var contentModels: [String] { entries.filter(\.hasContent).map(\.model).sorted() }
        /// Changes whenever anything about the files changes; used to avoid re-alarming on the same state.
        var signature: String {
            entries.map { "\($0.model):\($0.files):\($0.emptyFiles):\($0.bytes):\($0.anehashDigest ?? "")" }
                .joined(separator: "|") + "#\(state.rawValue)"
        }
    }

    static let cacheFolderName = "com.apple.e5rt.e5bundlecache"

    /// Read the cache folder for `osBuild` under `cacheRoot` (…/Caches/<bundle id>/com.apple.e5rt.e5bundlecache)
    /// and compare it with `baseline` (model hashes expected after a successful recognition).
    static func inspect(cacheRoot: URL, osBuild: String, baseline: [String]?) -> Snapshot {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let rootExists = fm.fileExists(atPath: cacheRoot.path, isDirectory: &isDir) && isDir.boolValue
        let buildDir = cacheRoot.appendingPathComponent(osBuild, isDirectory: true)
        let buildExists = fm.fileExists(atPath: buildDir.path, isDirectory: &isDir) && isDir.boolValue

        var entries: [ModelEntry] = []
        if buildExists, let names = try? fm.contentsOfDirectory(atPath: buildDir.path) {
            for name in names.sorted() where !name.hasPrefix(".") {
                let dir = buildDir.appendingPathComponent(name, isDirectory: true)
                guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
                entries.append(readModel(dir, name: name))
            }
        }

        let present = Set(entries.filter(\.hasContent).map(\.model))
        let missing = (baseline ?? []).filter { !present.contains($0) }.sorted()
        let extra = baseline.map { b in present.subtracting(b).sorted() } ?? []

        let state: FileState
        if !buildExists {
            state = .noBuildDirectory
        } else if entries.contains(where: { $0.emptyFiles > 0 }) {
            // A healthy cache has no empty files at all (checked on this machine, 2026-11-27).
            state = .emptyFiles
        } else if baseline == nil || baseline?.isEmpty == true {
            state = present.isEmpty ? .missingModels : .noBaseline
        } else if !missing.isEmpty {
            state = .missingModels
        } else {
            state = .complete
        }
        return Snapshot(state: state, osBuild: osBuild, cacheRootExists: rootExists, buildDirExists: buildExists,
                        entries: entries, missing: missing, extra: extra)
    }

    private static func readModel(_ dir: URL, name: String) -> ModelEntry {
        let fm = FileManager.default
        let bundles = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".bundle") }.sorted()
        var files = 0, empty = 0, bytes = 0
        var anehash = Data()
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        if let walker = fm.enumerator(at: dir, includingPropertiesForKeys: keys) {
            for case let url as URL in walker {
                guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
                files += 1
                let size = v.fileSize ?? 0
                bytes += size
                if size == 0 { empty += 1 }
                if url.lastPathComponent == "model.anehash", let d = try? Data(contentsOf: url) { anehash.append(d) }
            }
        }
        let created = bundles.compactMap { b -> Date? in
            (try? fm.attributesOfItem(atPath: dir.appendingPathComponent(b).path))?[.creationDate] as? Date
        }.min()
        let digest = anehash.isEmpty ? nil
            : SHA256.hash(data: anehash).prefix(6).map { String(format: "%02x", $0) }.joined()
        return ModelEntry(model: name, bundles: bundles, files: files, emptyFiles: empty, bytes: bytes,
                          compiledAt: created, anehashDigest: digest)
    }

    // MARK: - Probe

    /// What one probe recognition of the built-in image showed.
    enum ProbeResult: String, Codable {
        /// The text came back right, fast: the compiled models were usable.
        case warm
        /// The text came back right, but slowly: this probe recompiled the models.
        case cold
        /// Empty, wrong text, or an error.
        case abnormal
    }

    /// The lines drawn on the built-in probe (and warm-up) image. Chinese and Latin on
    /// SEPARATE lines: with automatic language detection on macOS 27, a line mixing the two
    /// ("Hello 你好 12345") comes back as "Hello 1737 12345" — the line goes to the Latin
    /// model. Two lines still compile all three models (25 s cold, measured 2026-11-27).
    static let probeLines = ["你好世界 今天天气不错", "Hello World 12345"]
    static var probeText: String { probeLines.joined(separator: "\n") }
    /// Recognition itself (not counting the wait in the queue) at or above this is "cold".
    static let coldThresholdMs = 1000

    /// Compare recognized text with the probe image's text, ignoring whitespace and case.
    static func textMatches(_ recognized: String) -> Bool {
        func norm(_ s: String) -> String { s.filter { !$0.isWhitespace }.lowercased() }
        return norm(recognized) == norm(probeText)
    }

    static func classify(recognizeMs: Int, text: String, error: String?) -> ProbeResult {
        guard error == nil, textMatches(text) else { return .abnormal }
        return recognizeMs >= coldThresholdMs ? .cold : .warm
    }

    // MARK: - Round verdict

    /// What happened before this round, to tell a first compile from an invalidation.
    struct History: Codable, Equatable {
        /// No probe of this app (this bundle id) has ever come back warm.
        var neverWarm: Bool
        /// The executable is not the one that last came back warm (a new build or version).
        var buildChanged: Bool
        /// The macOS build is not the one that last came back warm.
        var osChanged: Bool
    }

    enum Verdict: String, Codable {
        /// The first probe was warm.
        case normal
        /// Cold, but nothing had ever been compiled for this app yet.
        case coldFirstEver
        /// Cold on the first round after the macOS build changed.
        case coldAfterOSUpdate
        /// Cold on the first round after the executable changed (new build / new version).
        case coldAfterNewBuild
        /// Cold or abnormal for no known reason, and the second probe was warm.
        case invalidatedFixed
        /// The second probe was still not warm.
        case invalidatedNotFixed
    }

    static func verdict(first: ProbeResult, second: ProbeResult?, history: History) -> Verdict {
        if first == .warm { return .normal }
        guard second == .warm else { return .invalidatedNotFixed }
        if history.neverWarm { return .coldFirstEver }
        if history.osChanged { return .coldAfterOSUpdate }
        if history.buildChanged { return .coldAfterNewBuild }
        return .invalidatedFixed
    }

    /// Whether the file check BEFORE the probe told the truth about the cache.
    enum FileCheckAccuracy: String, Codable {
        case correct
        /// The files looked complete, but the probe was cold or abnormal.
        case missed
        /// The files looked incomplete, but the probe was warm.
        case falseAlarm
        /// The file check could not say (no baseline yet).
        case unknown
    }

    static func accuracy(before: FileState, first: ProbeResult) -> FileCheckAccuracy {
        guard let usable = before.claimsUsable else { return .unknown }
        let warm = first == .warm
        if usable == warm { return .correct }
        return usable ? .missed : .falseAlarm
    }
}
