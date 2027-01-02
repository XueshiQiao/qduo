import AppKit

/// What a selection names on this Mac, looked at once per popup, on the
/// background queue that judges the conditions.
///
///     not a path, or one on a network volume → unknown: the disk is not asked,
///         since a server that is gone can keep a caller waiting for a minute
///     nothing is there, or it is /home/… out
///         of a server's log                  → missing: no path action is recommended
///     a plain folder                         → folder: opening it IS showing it in Finder
///     a file, or a folder that is a document → file, with the app that opens it
enum SelectedFile: Equatable {
    case unknown, missing, folder
    /// Nil: no app opens it, or opening it would run it.
    case file(FileOpener?)

    init(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") || trimmed.hasPrefix("~/"), trimmed.utf8.count <= 1100, !trimmed.contains("\n"),
              !Volumes().isOnNetwork((trimmed as NSString).expandingTildeInPath) else { self = .unknown; return }
        guard !Volumes.isAutomounted(trimmed), let target = PathResolver.resolve(trimmed) else { self = .missing; return }
        self = FileOpener.isPlainFolder(target) ? .folder : .file(FileOpener(for: target.url, at: target.place))
    }

    /// Whether `action` has something to do here; says nothing about its condition.
    func allows(_ action: PopBarActionConfig) -> Bool {
        switch self {
        case .unknown: return true
        case .missing: return !action.isPathAction
        case .folder: return action.kind != .openFile
        case .file(let opener): return action.kind != .openFile || opener != nil
        }
    }

    /// "Open File" says which app that is: its icon, and its name unless the
    /// user gave the action a name or a picture of their own.
    func dressing(_ actions: [PopBarActionConfig]) -> [PopBarActionConfig] {
        guard case .file(let opener?) = self else { return actions }
        return actions.map { action in
            var dressed = action
            dressed.children = dressing(action.children)
            guard action.kind == .openFile else { return dressed }
            if action.iconImage == nil { dressed.iconImage = AppIconStore.prefix + opener.appPath }
            if action.title == L("catalog.openFile") { dressed.title = opener.title }
            return dressed
        }
    }
}

/// Which paths are on this Mac, without asking any of them. Read from the list of
/// mounts the kernel keeps, which never waits for a server.
struct Volumes {
    private let points: [(path: String, isLocal: Bool)]

    init() {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { points = []; return }
        var mounts = Array<statfs>(repeating: statfs(), count: Int(count))
        let filled = getfsstat(&mounts, Int32(MemoryLayout<statfs>.stride * mounts.count), MNT_NOWAIT)
        points = mounts.prefix(Int(max(filled, 0))).map { mount in
            (withUnsafeBytes(of: mount.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }, mount.f_flags & UInt32(MNT_LOCAL) != 0)
        }
    }

    func isOnNetwork(_ path: String) -> Bool {
        let holding = points.filter { path == $0.path || path.hasPrefix($0.path == "/" ? "/" : $0.path + "/") }
        return holding.max { $0.path.count < $1.path.count }?.isLocal == false
    }

    /// /home and /net belong to macOS's automounter, which goes looking for a
    /// server when asked (24 ms for a /home/… that is not there, 2027-01-02).
    static func isAutomounted(_ path: String) -> Bool { path.hasPrefix("/home/") || path.hasPrefix("/net/") }

    func mayKeepWaiting(_ path: String) -> Bool { Self.isAutomounted(path) || isOnNetwork(path) }
}

/// The app a double click in Finder would open a file with.
struct FileOpener: Equatable {
    let appPath: String
    let appName: String
    /// The file is an app itself.
    var isItself = false
    /// The line it opens at; nil when none was given or the app cannot be told.
    var line: Int?

    var title: String {
        if let line { return String(format: L("openFile.atLine"), appName, line) }
        return String(format: L(isItself ? "openFile.launch" : "openFile.with"), appName)
    }

    /// Nil when nothing opens the file, or what opens it would run it.
    init?(for url: URL, at place: PathResolver.Place? = nil) {
        isItself = url.pathExtension.lowercased() == "app"
        guard let app = isItself ? url : NSWorkspace.shared.urlForApplication(toOpen: url), !Self.runsFiles(app) || isItself else { return nil }
        appPath = app.path
        let shown = FileManager.default.displayName(atPath: app.path)
        appName = shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
        if let place, !isItself, Bundle(url: app)?.bundleIdentifier.map({ $0 == Self.xcode || Self.address(of: url, at: place, in: $0) != nil }) == true {
            line = place.line
        }
        AppIconStore.load(app.path)
    }

    // MARK: - At a line

    private static let xcode = "com.apple.dt.Xcode"

    /// The address an editor opens a file at a line with, in its own scheme.
    static func address(of url: URL, at place: PathResolver.Place, in bundleID: String) -> URL? {
        let codeSchemes = ["com.microsoft.VSCode": "vscode", "com.microsoft.VSCodeInsiders": "vscode-insiders", "com.vscodium": "vscodium",
                           "com.todesktop.230313mzl4w4u92": "cursor", "com.exafunction.windsurf": "windsurf", "dev.zed.Zed": "zed"]
        let path = url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.path
        if let scheme = codeSchemes[bundleID] { return URL(string: "\(scheme)://file\(path):\(place.line)" + (place.column.map { ":\($0)" } ?? "")) }
        if bundleID == "com.macromates.TextMate" { return URL(string: "txmt://open?url=file://\(path)&line=\(place.line)") }
        return nil
    }

    /// Opens `url` as a double click in Finder would, at `place` where the app
    /// has a way to be told. Returns at once; what it starts is not waited for.
    static func open(_ url: URL, at place: PathResolver.Place?) {
        DispatchQueue.global(qos: .userInitiated).async {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            func openWhole() {
                NSWorkspace.shared.open(url, configuration: config) { _, error in
                    if let error { log.error("open file: \((error as NSError).domain) \((error as NSError).code)") }
                }
            }
            guard let place, let app = NSWorkspace.shared.urlForApplication(toOpen: url), let id = Bundle(url: app)?.bundleIdentifier else { return openWhole() }
            if id == xcode {
                let tool = Process()
                tool.executableURL = app.appendingPathComponent("Contents/Developer/usr/bin/xed")
                tool.arguments = ["--line", String(place.line), url.path]
                do { try tool.run() } catch { openWhole() }
            } else if let address = address(of: url, at: place, in: id) {
                NSWorkspace.shared.open([address], withApplicationAt: app, configuration: config) { _, error in
                    if error != nil { openWhole() }
                }
            } else {
                openWhole()
            }
        }
    }

    private static let log = FileLog("PopBar.Action")

    /// A document that is a folder on disk (an Xcode project, an app) is not one.
    static func isPlainFolder(_ target: PathResolver.Target) -> Bool {
        target.isDirectory && (try? target.url.resourceValues(forKeys: [.isPackageKey]))?.isPackage != true
    }

    /// A terminal "opens" a script by running it. One click on a path in some
    /// text must not do that: such a file is shown in Finder instead.
    private static func runsFiles(_ app: URL) -> Bool {
        guard let id = Bundle(url: app)?.bundleIdentifier else { return false }
        return ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
                "org.alacritty", "com.github.wez.wezterm", "org.python.PythonLauncher", "com.apple.JavaLauncher"].contains(id)
    }
}

/// Apps' own icons, in their own colours, for an action that stands for an app
/// (`iconImage` = "app:" and the app's path; set in memory, for one popup).
enum AppIconStore {
    static let prefix = "app:"
    private static let cache = NSCache<NSString, NSImage>()

    /// Off the main thread: the icon is read from the disk, and drawn here once
    /// so that the popup has only a small bitmap to show.
    static func load(_ appPath: String) {
        guard cache.object(forKey: appPath as NSString) == nil else { return }
        var box = CGRect(x: 0, y: 0, width: 64, height: 64)
        guard let drawn = NSWorkspace.shared.icon(forFile: appPath).cgImage(forProposedRect: &box, context: nil, hints: nil) else { return }
        cache.setObject(NSImage(cgImage: drawn, size: NSSize(width: 32, height: 32)), forKey: appPath as NSString)
    }

    /// Only what is loaded already; the caller draws the symbol otherwise.
    static func picture(named name: String?) -> NSImage? {
        guard let name, name.hasPrefix(prefix) else { return nil }
        return cache.object(forKey: String(name.dropFirst(prefix.count)) as NSString)
    }
}
