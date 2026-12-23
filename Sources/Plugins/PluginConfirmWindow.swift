import SwiftUI
import AppKit
import PluginStore

/// The window that asks before a plugin is installed, updated, loaded in
/// development mode or uninstalled (docs/plugin-system.html, section 13). Like
/// `ConfigChangeWindow`: a panel on every Space, never modal, so the popup keeps
/// working; closing it is Cancel. There is no way to skip it.
final class PluginConfirmWindow: NSObject, NSWindowDelegate {

    private static var current: PluginConfirmWindow?

    private var onDecision: ((PluginApprovalAnswer) -> Void)?
    private var window: NSWindow?

    /// `decided` runs once, on main.
    #if DEBUG
    /// The self-test (PluginSelfTest, Debug builds only) answers instead of
    /// the user, and sees what the window would have said.
    static var selfTestAnswer: ((PluginApproval) -> PluginApprovalAnswer)?
    #endif

    static func show(_ approval: PluginApproval, decided: @escaping (PluginApprovalAnswer) -> Void) {
        #if DEBUG
        if let answer = selfTestAnswer { return decided(answer(approval)) }
        #endif
        let controller = PluginConfirmWindow()
        controller.onDecision = decided
        current = controller
        controller.open(approval)
    }

    private func open(_ approval: PluginApproval) {
        let view = PluginConfirmView(approval: approval) { [weak self] answer in self?.decide(answer) }
        let window = NSPanel(contentViewController: NSHostingController(rootView: view))
        window.title = Brand.name
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.level = PopBarPanel.level
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.delegate = self
        window.center()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func decide(_ answer: PluginApprovalAnswer) {
        let decision = onDecision
        onDecision = nil
        window?.close()
        window = nil
        Self.current = nil
        decision?(answer)
    }

    func windowWillClose(_ notification: Notification) {
        guard let decision = onDecision else { return }
        onDecision = nil
        window = nil
        Self.current = nil
        decision(PluginApprovalAnswer(approved: false))
    }
}

/// What the window says, worked out from the approval (kept apart from the
/// view so the tests can read it).
struct PluginConfirmText {
    let title: String
    let primary: String
    /// Said under the title: what happens to settings, the folder, running calls.
    let notes: [String]

    init(_ a: PluginApproval) {
        func f(_ key: String, _ args: CVarArg...) -> String { String(format: L(key), arguments: args) }
        var notes: [String] = []
        let title: String, primary: String
        switch a.kind {
        case .install(let plan), .development(let plan):
            let development: Bool
            if case .development = a.kind { development = true } else { development = false }
            switch plan {
            case .fresh, .refusedReservedID:
                title = f(development ? "plugins.confirm.title.dev" : "plugins.confirm.title.install", a.name)
                primary = L(development ? "plugins.confirm.button.dev" : "plugins.confirm.button.install")
            case .update(let from, _, let runtimeChanged):
                title = f("plugins.confirm.title.update", a.name, from.description, a.version)
                primary = L("plugins.confirm.button.update")
                notes.append(L("plugins.confirm.keepsSettings"))
                if runtimeChanged { notes.append(L("plugins.confirm.runtimeChanged")) }
            case .sameVersion(_, let runtimeChanged):
                title = f(development ? "plugins.confirm.title.devAgain" : "plugins.confirm.title.replace", a.name, a.version)
                primary = L(development ? "plugins.confirm.button.dev" : "plugins.confirm.button.replace")
                notes.append(L("plugins.confirm.keepsSettings"))
                if runtimeChanged { notes.append(L("plugins.confirm.runtimeChanged")) }
            case .downgrade(let from, _, let runtimeChanged):
                title = f("plugins.confirm.title.downgrade", a.name, from.description, a.version)
                primary = L("plugins.confirm.button.downgrade")
                notes.append(L("plugins.confirm.keepsSettings"))
                if runtimeChanged { notes.append(L("plugins.confirm.runtimeChanged")) }
            }
            if development { notes.append(L("plugins.confirm.devNote")) }
            if a.quarantined { notes.append(L("plugins.confirm.quarantined")) }
            if a.runningCalls > 0 { notes.append(f("plugins.confirm.runningUpdate", a.runningCalls)) }
        case .uninstall(let running, _, let development):
            title = f("plugins.confirm.title.uninstall", a.name)
            primary = L("plugins.confirm.button.uninstall")
            notes.append(L(development ? "plugins.confirm.uninstallDev" : "plugins.confirm.uninstallNote"))
            if running > 0 { notes.append(f("plugins.confirm.runningUninstall", running)) }
        }
        self.title = title
        self.primary = primary
        self.notes = notes
    }
}

private struct PluginConfirmView: View {
    let approval: PluginApproval
    let decide: (PluginApprovalAnswer) -> Void
    @State private var removeData = false
    @State private var removeActions = false

    private var text: PluginConfirmText { PluginConfirmText(approval) }
    private var isUninstall: Bool { if case .uninstall = approval.kind { return true }; return false }
    private var actionsUsingIt: Int { if case .uninstall(_, let n, _) = approval.kind { return n }; return 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text.title).font(.headline).fixedSize(horizontal: false, vertical: true)
            facts
            if let command = approval.command, !isUninstall {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("plugins.confirm.process")).fixedSize(horizontal: false, vertical: true)
                    Text(command).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.15)))
            }
            if !isUninstall { permissions }
            ForEach(text.notes, id: \.self) { note in
                Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !approval.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("plugins.confirm.warnings")).font(.callout.bold())
                    ForEach(approval.warnings, id: \.self) { Text("• " + $0).font(.callout) }
                }
            }
            if isUninstall {
                Toggle(L("plugins.confirm.removeData"), isOn: $removeData)
                if actionsUsingIt > 0 {
                    Toggle(String(format: L("plugins.confirm.removeActions"), actionsUsingIt), isOn: $removeActions)
                }
            }
            buttons
        }
        .padding(20)
        .frame(width: 460)
    }

    private var facts: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
            row(L("plugins.confirm.id"), approval.id)
            row(L("plugins.confirm.version"), approval.version)
            if let author = approval.author { row(L("plugins.confirm.author"), author) }
            row(L("plugins.confirm.source"), approval.source)
        }
        .font(.callout)
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 3) {
            // A process plugin can do anything; its list only says what QDuo
            // hands it on top of the text.
            Text(L(approval.command == nil ? "plugins.confirm.permissions" : "plugins.confirm.permissions.process"))
                .font(.callout.bold())
            ForEach(approval.permissions, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•")
                    Text(line).fixedSize(horizontal: false, vertical: true)
                    if approval.added.contains(line) {
                        Text(L("plugins.confirm.new")).font(.caption.bold()).foregroundStyle(.orange)
                    }
                }
                .font(.callout)
            }
            ForEach(approval.added.filter { !approval.permissions.contains($0) }, id: \.self) { line in
                // An addition worded differently from the full list (a narrower host).
                HStack(spacing: 6) {
                    Text("•")
                    Text(line)
                    Text(L("plugins.confirm.new")).font(.caption.bold()).foregroundStyle(.orange)
                }
                .font(.callout)
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack {
            Spacer()
            Button(L("plugins.prompt.cancel")) { decide(PluginApprovalAnswer(approved: false)) }
                .keyboardShortcut(.cancelAction)
            if approval.runningCalls > 0, !isUninstall {
                Button(L("plugins.confirm.button.wait")) {
                    decide(PluginApprovalAnswer(approved: true, cancelRunning: false))
                }
                Button(L("plugins.confirm.button.cancelRunning")) {
                    decide(PluginApprovalAnswer(approved: true, cancelRunning: true))
                }
            } else {
                Button(text.primary) {
                    decide(PluginApprovalAnswer(approved: true, removeData: removeData, removeActions: removeActions,
                                                cancelRunning: true))
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}
