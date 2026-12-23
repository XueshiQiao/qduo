import AppKit
import PluginModel
import PluginStore
import PluginSupervisor
import AppAdapters

/// What a confirmation window asks about (docs/plugin-system.html, section 13).
struct PluginApproval {
    enum Kind: Equatable {
        case install(InstallPlan)
        case development(InstallPlan)
        /// `runningCalls`: calls that will be cancelled. `actions`: ring actions
        /// that use the plugin. `development`: the folder is the author's and stays.
        case uninstall(runningCalls: Int, actions: Int, development: Bool)
    }
    var kind: Kind
    var id: String
    var name: String
    var author: String?
    var version: String
    /// Where it comes from, as a path.
    var source: String
    /// A process plugin: the command it runs, as written in the manifest.
    var command: String?
    var permissions: [String]
    /// An update: the permissions the installed version did not have.
    var added: [String]
    var warnings: [String]
    var quarantined: Bool
    /// A process plugin being replaced while it has calls running.
    var runningCalls: Int = 0
}

struct PluginApprovalAnswer {
    var approved: Bool
    var removeData = false
    var removeActions = false
    /// A process plugin update with calls running: cancel them now (true) or
    /// wait for them (false).
    var cancelRunning = false
}

/// Install, development mode, uninstall, list. Requests arrive from the command
/// line (`AgentIPCServer`) or the settings page, on main; the work runs on the
/// runtime's queue; `reply` comes back on main.
extension PluginRuntime {

    private func onMain(_ reply: @escaping (AppReplyText) -> Void, _ value: AppReplyText) {
        DispatchQueue.main.async { reply(value) }
    }

    private var stager: PluginStager {
        PluginStager(fileSystem: fs, reader: Self.manifestReader, pluginsDirectory: PluginPaths.pluginsDirectory.path,
                     randomName: { UUID().uuidString })
    }

    private var installer: PluginInstaller {
        PluginInstaller(fileSystem: fs, records: records, pluginsDirectory: PluginPaths.pluginsDirectory.path, now: Date.init)
    }

    /// The record as it is now. A tampered record or an unreadable key stops
    /// every change: writing over it would hide what happened.
    private func currentRecord() -> Result<InstallRecord, RecordProblem> {
        switch records.load() {
        case .empty: return .success(InstallRecord())
        case .loaded(let record): return .success(record)
        case .keyUnavailable(let why): return .failure(RecordProblem(message: String(format: L("plugins.manage.keyUnavailable"), why)))
        case .tampered(let reason):
            return .failure(RecordProblem(message: String(format: L("plugins.manage.tampered"), "\(reason)")))
        }
    }

    // MARK: Built-in plugins

    func readBuiltinRecord() -> [String: String] {
        guard let data = try? fs.contents(of: PluginPaths.builtinRecord.path),
              case .object(let o)? = try? PluginModel.JSONValue.parse(data) else { return [:] }
        return o.compactMapValues(\.stringValue)
    }

    /// Installs (or updates) the plugins QDuo ships, without a window: they
    /// are QDuo's own code, signed with it. One the user uninstalled is not
    /// installed again. On the queue, before the first load.
    func installBuiltins() {
        guard let directory = PluginPaths.builtinDirectory,
              let folders = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        var record = readBuiltinRecord()
        let before = record
        for name in folders.sorted() where !name.hasPrefix(".") {
            let folder = directory.appendingPathComponent(name).path
            let stager = self.stager
            guard case .success(let staged) = stager.stage(.folder(folder)) else {
                log.error("plugins: the built-in plugin \(name) does not pass its checks")
                continue
            }
            let id = staged.manifest.id.rawValue
            guard case .success(let installedRecord) = currentRecord() else { stager.discard(staged); return }
            let existing = installedRecord.plugins[staged.manifest.id]
            let ours = record[id] != nil
            let install: Bool
            switch existing {
            case nil: install = !ours                               // never installed, or the user removed it
            case let e?: install = ours && e.mode == .installed && e.version < staged.manifest.version
            }
            guard install else { stager.discard(staged); continue }
            do {
                _ = try installer.commit(staged, granted: staged.manifest.permissions, record: installedRecord)
                record[id] = staged.manifest.version.description
                log.info("plugins: installed the built-in \(id) \(staged.manifest.version)")
            } catch {
                stager.discard(staged)
                log.error("plugins: could not install the built-in \(id): \(error)")
            }
        }
        if record != before {
            let json = PluginModel.JSONValue.object(record.mapValues { .string($0) })
            try? fs.write(json.serialized(), to: PluginPaths.builtinRecord.path)
        }
    }

    // MARK: Install

    /// Installs a folder or a `.qduoplugin` file after the user agrees.
    func install(path: String, reply: @escaping (AppReplyText) -> Void) {
        queue.async { [self] in
            guard started else { return onMain(reply, .failed(L("plugins.manage.notReady"))) }
            guard !approvalOpen else { return onMain(reply, .failed(L("plugins.manage.busy"))) }
            let resolved = fs.resolvingSymlinks(path)
            guard let type = fs.itemType(at: resolved) else {
                return onMain(reply, .failed(String(format: L("plugins.manage.notFound"), path)))
            }
            let stager = self.stager
            let staged: StagedPlugin
            switch stager.stage(type == .directory ? .folder(resolved) : .archive(resolved)) {
            case .failure(.invalid(let issues)):
                return onMain(reply, .failed(issues.map(\.message).joined(separator: "\n")))
            case .failure(.io(let message)):
                return onMain(reply, .failed(message))
            case .success(let s):
                staged = s
            }
            let record: InstallRecord
            switch currentRecord() {
            case .failure(let problem):
                stager.discard(staged)
                return onMain(reply, .failed(problem.message))
            case .success(let r): record = r
            }
            let id = staged.manifest.id
            let existing = record.plugins[id]
            if existing?.mode == .development {
                stager.discard(staged)
                return onMain(reply, .failed(String(format: L("plugins.manage.inDevelopment"), id.rawValue)))
            }
            let plan = InstallPlan.make(existing: existing, new: staged.manifest, allowReservedIDs: false)
            if case .refusedReservedID(let prefix) = plan {
                stager.discard(staged)
                return onMain(reply, .failed(String(format: L("plugins.manage.reserved"), prefix)))
            }
            var approval = Self.approval(.install(plan), manifest: staged.manifest, source: path,
                                         existing: existing, warnings: staged.warnings.map(\.message),
                                         quarantined: staged.quarantined)
            if staged.manifest.runtime.isProcess || existing.map({ isProcess($0.id) }) == true {
                approval.runningCalls = supervisor.runningCalls(id).count
            }
            ask(approval, reply: reply) { [self] answer in
                guard answer.approved else {
                    stager.discard(staged)
                    return onMain(reply, .declined)
                }
                let replacesProcess = existing != nil && isProcess(id)
                if replacesProcess && !answer.cancelRunning && supervisor.hasRunningCalls(id) {
                    // Python and the like load files lazily: the old process
                    // must be gone before its folder is replaced.
                    waitForCalls(of: id) { [self] in commitInstall(staged, existing: existing, reply: reply) }
                } else {
                    commitInstall(staged, existing: existing, reply: reply)
                }
            }
        }
    }

    private func isProcess(_ id: PluginID) -> Bool {
        loaded[id]?.manifest?.runtime.isProcess ?? registered[id].map { !$0.isJSHost } ?? false
    }

    /// Checks every half second until the plugin has no call running.
    private func waitForCalls(of id: PluginID, then: @escaping () -> Void) {
        guard supervisor.hasRunningCalls(id) else { return then() }
        queue.asyncAfter(deadline: .now() + 0.5) { [self] in waitForCalls(of: id, then: then) }
    }

    private func commitInstall(_ staged: StagedPlugin, existing: InstalledPlugin?, reply: @escaping (AppReplyText) -> Void) {
        let id = staged.manifest.id
        guard case .success(let record) = currentRecord() else {
            stager.discard(staged)
            return onMain(reply, .failed(L("plugins.manage.recordChanged")))
        }
        let wasProcess = isProcess(id)
        if existing != nil && (wasProcess || staged.manifest.runtime.isProcess) { drop(id) }
        do {
            _ = try installer.commit(staged, granted: staged.manifest.permissions, record: record)
        } catch {
            stager.discard(staged)
            return onMain(reply, .failed(String(format: L("plugins.manage.writeFailed"), "\(error)")))
        }
        let previousSecrets = Set(loaded[id]?.manifest?.preferences.filter { $0.kind == .secret }.map(\.id) ?? [])
        let manifest = staged.manifest
        DispatchQueue.main.async { [self] in
            // Preferences: same-name values stay, new ones get their default,
            // removed ones go (with their secrets).
            let old = PluginSettings.current().preferences(id).mapValues(\.plugin)
            let (values, removedSecrets) = PreferenceMigration.migrate(old, to: manifest, previousSecretIDs: previousSecrets)
            PluginSettings.write(id) { entry in
                entry["preferences"] = .object(values.mapValues(JSONValue.init))
            }
            queue.async { [self] in
                let keychain = KeychainStore(service: PluginPaths.secretService(id))
                removedSecrets.forEach { keychain.remove($0) }
                reload()
                let name = manifest.name.resolved(preferredLanguages: PluginLanguage.preferred)
                onMain(reply, .done(String(format: L("plugins.manage.installed"), name, manifest.version.description, id.rawValue)))
            }
        }
    }

    // MARK: Development mode

    /// `cli plugin dev <folder>`: the first time (and when the manifest asks
    /// for more than was approved) the user confirms; QDuo then loads the
    /// folder in place, without hashes, and watches its files.
    func startDevelopment(folder: String, reply: @escaping (AppReplyText) -> Void) {
        queue.async { [self] in
            guard started else { return onMain(reply, .failed(L("plugins.manage.notReady"))) }
            guard !approvalOpen else { return onMain(reply, .failed(L("plugins.manage.busy"))) }
            let resolved = fs.resolvingSymlinks(folder)
            guard fs.itemType(at: (resolved as NSString).appendingPathComponent(PluginManifest.fileName)) == .file else {
                return onMain(reply, .failed(String(format: L("plugins.manage.noManifest"), folder, PluginManifest.fileName)))
            }
            // The same checks as an install: staged, checked, then thrown away.
            let stager = self.stager
            let staged: StagedPlugin
            switch stager.stage(.folder(resolved)) {
            case .failure(.invalid(let issues)): return onMain(reply, .failed(issues.map(\.message).joined(separator: "\n")))
            case .failure(.io(let message)): return onMain(reply, .failed(message))
            case .success(let s): staged = s
            }
            stager.discard(staged)
            let manifest = staged.manifest
            guard case .success(let record) = currentRecord() else {
                return onMain(reply, .failed(L("plugins.manage.recordChanged")))
            }
            let existing = record.plugins[manifest.id]
            if let existing, existing.mode != .development {
                return onMain(reply, .failed(String(format: L("plugins.manage.alreadyInstalled"), manifest.id.rawValue)))
            }
            if let existing, existing.location == resolved,
               LaunchGate.decide(installed: existing, current: manifest) == .launch {
                // Approved already and nothing new asked for: just load it again.
                registered[manifest.id] = nil
                reload()
                return onMain(reply, .done(String(format: L("plugins.manage.devReloaded"), manifest.id.rawValue)))
            }
            let plan = InstallPlan.make(existing: existing, new: manifest, allowReservedIDs: false)
            if case .refusedReservedID(let prefix) = plan {
                return onMain(reply, .failed(String(format: L("plugins.manage.reserved"), prefix)))
            }
            let approval = Self.approval(.development(plan), manifest: manifest, source: resolved, existing: existing,
                                         warnings: staged.warnings.map(\.message), quarantined: false)
            ask(approval, reply: reply) { [self] answer in
                guard answer.approved else { return onMain(reply, .declined) }
                guard case .success(let record) = currentRecord() else {
                    return onMain(reply, .failed(L("plugins.manage.recordChanged")))
                }
                do {
                    _ = try installer.registerDevelopment(manifest: manifest, folder: resolved,
                                                          granted: manifest.permissions, record: record)
                } catch {
                    return onMain(reply, .failed(String(format: L("plugins.manage.writeFailed"), "\(error)")))
                }
                registered[manifest.id] = nil
                reload()
                onMain(reply, .done(String(format: L("plugins.manage.devStarted"), manifest.id.rawValue, resolved)))
            }
        }
    }

    /// `cli plugin dev --stop <id>`: forgets the development plugin. Its folder
    /// is the author's and stays; so do its data and secrets, for the next round.
    func stopDevelopment(id raw: String, reply: @escaping (AppReplyText) -> Void) {
        queue.async { [self] in
            guard started else { return onMain(reply, .failed(L("plugins.manage.notReady"))) }
            guard case .success(let id) = PluginID.parse(raw),
                  case .success(let record) = currentRecord(), let entry = record.plugins[id] else {
                return onMain(reply, .failed(String(format: L("plugins.manage.unknown"), raw)))
            }
            guard entry.mode == .development else {
                return onMain(reply, .failed(String(format: L("plugins.manage.notDevelopment"), raw)))
            }
            drop(id)
            do {
                _ = try installer.uninstall(id, removeData: false, dataDirectory: PluginPaths.dataDirectory.path, record: record)
            } catch {
                return onMain(reply, .failed(String(format: L("plugins.manage.writeFailed"), "\(error)")))
            }
            reload()
            onMain(reply, .done(String(format: L("plugins.manage.devStopped"), raw)))
        }
    }

    /// `cli plugin dev --restart <id>`: the next call starts a new process (a
    /// process plugin's code is not watched).
    func restartDevelopment(id raw: String, reply: @escaping (AppReplyText) -> Void) {
        queue.async { [self] in
            guard case .success(let id) = PluginID.parse(raw), let info = loaded[id] else {
                return onMain(reply, .failed(String(format: L("plugins.manage.unknown"), raw)))
            }
            guard info.installed.mode == .development else {
                return onMain(reply, .failed(String(format: L("plugins.manage.notDevelopment"), raw)))
            }
            registered[id] = nil
            reload()
            onMain(reply, .done(String(format: L("plugins.manage.devRestarted"), raw)))
        }
    }

    /// Settings: switch a plugin that was switched off for crashing on again.
    func switchOnAgain(_ id: PluginID) {
        queue.async { [self] in
            registered[id] = nil
            reload()
        }
    }

    // MARK: Uninstall

    func uninstall(id raw: String, reply: @escaping (AppReplyText) -> Void) {
        queue.async { [self] in
            guard started else { return onMain(reply, .failed(L("plugins.manage.notReady"))) }
            guard !approvalOpen else { return onMain(reply, .failed(L("plugins.manage.busy"))) }
            guard case .success(let id) = PluginID.parse(raw),
                  case .success(let record) = currentRecord(), let entry = record.plugins[id] else {
                return onMain(reply, .failed(String(format: L("plugins.manage.unknown"), raw)))
            }
            let manifest = loaded[id]?.manifest
            let running = supervisor.runningCalls(id).count
            DispatchQueue.main.async { [self] in
                let using = actions.map { Self.actionIDs(using: id, in: $0.actions).count } ?? 0
                queue.async { [self] in
                    var approval = PluginApproval(
                        kind: .uninstall(runningCalls: running, actions: using, development: entry.mode == .development),
                        id: id.rawValue, name: loaded[id]?.name ?? id.rawValue, author: manifest?.author,
                        version: entry.version.description, source: entry.location, command: nil,
                        permissions: [], added: [], warnings: [], quarantined: false)
                    approval.runningCalls = running
                    ask(approval, reply: reply) { [self] answer in
                        guard answer.approved else { return onMain(reply, .declined) }
                        finishUninstall(id, manifest: manifest, answer: answer, reply: reply)
                    }
                }
            }
        }
    }

    private func finishUninstall(_ id: PluginID, manifest: PluginManifest?, answer: PluginApprovalAnswer,
                                 reply: @escaping (AppReplyText) -> Void) {
        drop(id)
        guard case .success(let record) = currentRecord() else {
            return onMain(reply, .failed(L("plugins.manage.recordChanged")))
        }
        do {
            _ = try installer.uninstall(id, removeData: answer.removeData, dataDirectory: PluginPaths.dataDirectory.path,
                                        record: record)
        } catch {
            return onMain(reply, .failed(String(format: L("plugins.manage.writeFailed"), "\(error)")))
        }
        let keychain = KeychainStore(service: PluginPaths.secretService(id))
        for preference in manifest?.preferences ?? [] where preference.kind == .secret { keychain.remove(preference.id) }
        DispatchQueue.main.async { [self] in
            PluginSettings.remove(id)
            if answer.removeActions, let actions {
                for actionID in Self.actionIDs(using: id, in: actions.actions) { actions.delete(id: actionID) }
            }
            reload()
            reply(.done(String(format: L("plugins.manage.uninstalled"), id.rawValue)))
        }
    }

    /// Puts a plugin's action at the end of the ring, with the plugin's own
    /// symbol (a picture icon falls back to the puzzle piece). Main only.
    /// Returns the new ring action.
    @discardableResult
    static func addToRing(_ plugin: PluginID, _ action: PluginManifest.Action, in store: ActionStore) -> PopBarActionConfig {
        var symbol = "puzzlepiece.extension"
        if case .symbol(let name)? = action.icon { symbol = name }
        var config = PopBarActionConfig(title: action.title.resolved(preferredLanguages: PluginLanguage.preferred),
                                        iconSymbol: symbol, kind: .plugin)
        config.plugin = plugin.rawValue
        config.pluginAction = action.id
        store.add(config)
        return config
    }

    /// The ring actions (groups included) that run this action of this plugin.
    static func ringActions(running action: String, of plugin: PluginID, in list: [PopBarActionConfig]) -> [PopBarActionConfig] {
        PluginRing.actions(running: action, of: plugin.rawValue, in: list)
    }

    /// Puts the actions of switched-on plugins on the ring once (PluginRing).
    /// Runs on main after every load: install, update, switch on, development.
    func placeOnRing() {
        guard let store = actions else { return }
        let settings = PluginSettings.current()
        for plugin in model.plugins {
            guard settings.enabled(plugin.id), let manifest = plugin.manifest else { continue }
            let before = settings.placed(plugin.id)
            let (add, placed) = PluginRing.toAdd(plugin: plugin.id.rawValue, actions: manifest.actions,
                                                 ring: store.actions, placed: before)
            for action in add { Self.addToRing(plugin.id, action, in: store) }
            if placed != before {
                PluginSettings.write(plugin.id) { $0["placed"] = .array(placed.sorted().map(JSONValue.string)) }
            }
        }
    }

    /// The ids of the ring actions that run one of the plugin's actions, groups included.
    static func actionIDs(using plugin: PluginID, in list: [PopBarActionConfig]) -> [String] {
        list.flatMap { action -> [String] in
            let own = action.kind == .plugin && action.plugin == plugin.rawValue ? [action.id] : []
            return own + actionIDs(using: plugin, in: action.children)
        }
    }

    // MARK: List and logs

    func list(reply: @escaping ([PluginInfo]) -> Void) {
        queue.async { [self] in
            let infos = loaded.values.sorted { $0.id < $1.id }
            DispatchQueue.main.async { reply(infos) }
        }
    }

    // MARK: The window

    /// Shows the window on main; `decided` runs on the queue.
    private func ask(_ approval: PluginApproval, reply: @escaping (AppReplyText) -> Void,
                     decided: @escaping (PluginApprovalAnswer) -> Void) {
        approvalOpen = true
        DispatchQueue.main.async { [self] in
            PluginConfirmWindow.show(approval) { [self] answer in
                queue.async { [self] in
                    approvalOpen = false
                    decided(answer)
                }
            }
        }
    }

    static func approval(_ kind: PluginApproval.Kind, manifest: PluginManifest, source: String,
                         existing: InstalledPlugin?, warnings: [String], quarantined: Bool) -> PluginApproval {
        var command: String?
        if case .process(let words, _) = manifest.runtime { command = words.joined(separator: " ") }
        let added = existing.map { PermissionWording.lines(for: $0.granted.additions(in: manifest.permissions)) } ?? []
        return PluginApproval(kind: kind, id: manifest.id.rawValue,
                              name: manifest.name.resolved(preferredLanguages: PluginLanguage.preferred),
                              author: manifest.author, version: manifest.version.description, source: source,
                              command: command, permissions: PermissionWording.lines(for: manifest.permissions),
                              added: added, warnings: warnings, quarantined: quarantined)
    }
}

struct RecordProblem: Error { let message: String }

/// What a request from the command line or the settings page comes to.
enum AppReplyText: Equatable {
    case done(String)
    case declined
    case failed(String)
}

/// Permissions in the words the confirmation window and the settings page use.
enum PermissionWording {
    static func lines(for p: Permissions) -> [String] {
        var additions = PermissionAdditions()
        additions.networkAny = p.network.allowsAnyPublicHost
        additions.networkPatterns = p.network.patterns.filter { $0 != .anyPublicHost }
        additions.ai = p.ai
        additions.clipboardWrite = p.clipboard == .write
        additions.openURLSchemes = p.openURLSchemes
        additions.context = p.context
        let lines = Self.lines(for: additions)
        return lines.isEmpty ? [L("plugins.perm.none")] : lines
    }

    static func lines(for a: PermissionAdditions) -> [String] { items(for: a).map(\.text) }

    /// Each permission with the SF Symbol the settings page shows beside it.
    static func items(for a: PermissionAdditions) -> [(symbol: String, text: String)] {
        var items: [(symbol: String, text: String)] = []
        if a.networkAny { items.append(("globe", L("plugins.perm.networkAny"))) }
        if !a.networkPatterns.isEmpty {
            items.append(("network", String(format: L("plugins.perm.network"),
                                             a.networkPatterns.map(\.description).joined(separator: ", "))))
        }
        if a.ai { items.append(("sparkles", L("plugins.perm.ai"))) }
        if a.clipboardWrite { items.append(("doc.on.clipboard", L("plugins.perm.clipboard"))) }
        if !a.openURLSchemes.isEmpty {
            items.append(("link", String(format: L("plugins.perm.openURL"), a.openURLSchemes.joined(separator: ", "))))
        }
        if !a.context.isEmpty {
            let order: [ContextField] = [.richText, .links, .app, .browser, .paths, .screenshot]
            let words = order.filter(a.context.contains).map { L("plugins.perm.context.\($0.rawValue)") }
            items.append(("eye", String(format: L("plugins.perm.context"), words.joined(separator: L("plugins.perm.separator")))))
        }
        return items
    }

    static func items(for p: Permissions) -> [(symbol: String, text: String)] {
        var additions = PermissionAdditions()
        additions.networkAny = p.network.allowsAnyPublicHost
        additions.networkPatterns = p.network.patterns.filter { $0 != .anyPublicHost }
        additions.ai = p.ai
        additions.clipboardWrite = p.clipboard == .write
        additions.openURLSchemes = p.openURLSchemes
        additions.context = p.context
        let items = Self.items(for: additions)
        return items.isEmpty ? [("checkmark.shield", L("plugins.perm.none"))] : items
    }
}

extension PluginSettings {
    /// Changes one plugin's entry in the config's `plugins` object. Main only.
    static func write(_ id: PluginID, _ change: (inout [String: JSONValue]) -> Void) {
        var all = ConfigStore.shared.value("plugins")?.objectValue ?? [:]
        var entry = all[id.rawValue]?.objectValue ?? [:]
        change(&entry)
        all[id.rawValue] = .object(entry)
        ConfigStore.shared.set("plugins", .object(all))
    }

    static func remove(_ id: PluginID) {
        var all = ConfigStore.shared.value("plugins")?.objectValue ?? [:]
        guard all.removeValue(forKey: id.rawValue) != nil else { return }
        ConfigStore.shared.set("plugins", .object(all))
    }
}
