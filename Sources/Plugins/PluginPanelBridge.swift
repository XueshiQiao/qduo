import AppKit
import ImageIO
import PluginModel
import PluginProtocol
import PluginSupervisor

/// Routes one plugin call's panel traffic into the window that started it,
/// while that window still shows this call. Called on main.
final class PluginPanelBridge: PluginCallUI {
    private weak var session: PopBarSession?
    private let action: PopBarActionConfig
    private let isCurrent: (PopBarSession) -> Bool
    var call: PluginRuntime.Call?

    init(session: PopBarSession, action: PopBarActionConfig, isCurrent: @escaping (PopBarSession) -> Bool) {
        self.session = session
        self.action = action
        self.isCurrent = isCurrent
    }

    /// A long task whose window moved on: its question goes to `PluginLongTasks`.
    private func askLater(_ prompt: PluginPrompt, closed: @escaping () -> Void) -> Bool {
        guard let call, PluginLongTasks.shared.contains(call) else { return false }
        PluginLongTasks.shared.ask(call, prompt, timedOut: { prompt.dismissWith(closed) })
        return true
    }

    /// The window, if it still shows this call.
    private var current: PopBarSession? {
        guard let session, isCurrent(session) else { return nil }
        return session
    }

    func pluginPanel(_ snapshot: PanelSnapshot) {
        guard let session = current else { return }
        session.showPluginPanel()
        let start = CACurrentMediaTime()
        session.panel.updateResultText(snapshot.markdown)
        session.panel.model.notice = snapshot.truncated ? L("plugins.panel.truncated") : session.panel.model.notice
        // Reported once the run loop has drawn it, so refreshes keep pace with
        // what the main thread can afford.
        DispatchQueue.main.async { [call] in
            if let call { PluginRuntime.shared.panelDidRender(call, duration: CACurrentMediaTime() - start) }
        }
    }

    func pluginProgress(message: String?, fraction: Double?) {
        guard let session = current else { return }
        session.showPluginPanel()
        let percent = fraction.map { " \(Int(($0 * 100).rounded()))%" } ?? ""
        session.panel.model.notice = (message ?? "") + percent
    }

    func pluginButton(title: String, action buttonAction: String, data: PluginModel.JSONValue?) {
        guard let session = current else { return }
        let base = action
        session.panel.model.pluginButtons.append(PluginPanelButton(title: title) { [weak session] in
            session?.runPluginButton(base, action: buttonAction, data: data)
        })
    }

    func pluginNotify(title: String, body: String?) {
        PluginNotifications.post(title: title, body: body)
    }

    func pluginChoose(title: String?, items: [ChooseItem], multiple: Bool,
                      reply: @escaping (Result<[PluginModel.JSONValue], RPCError>) -> Void) {
        let prompt = PluginPrompt(
            kind: .choose(title: title, items: items.map { ($0.title, $0.subtitle) }, multiple: multiple),
            choose: { indexes in reply(.success(indexes.map { items[$0].value })) },
            cancel: { reply(.failure(RPCError(.userCancelled, "closed"))) })
        guard let session = current else {
            if askLater(prompt, closed: { reply(.failure(RPCError(.interfaceClosed, "nobody answered for 5 minutes"))) }) { return }
            return prompt.dismissWith { reply(.failure(RPCError(.interfaceClosed, "the panel is closed"))) }
        }
        session.showPluginPanel()
        session.panel.model.pluginPrompt?.dismiss()
        session.panel.model.pluginPrompt = prompt
        session.panel.applyPhase(.result(session.panel.model.streamingText))
    }

    func pluginInput(title: String?, placeholder: String?, multiline: Bool, menus: [InputMenu],
                     reply: @escaping (Result<InputAnswer, RPCError>) -> Void) {
        let prompt = PluginPrompt(
            kind: .input(title: title, placeholder: placeholder, multiline: multiline),
            menus: menus.map { menu in
                PluginPrompt.Menu(title: menu.title, items: menu.items.map { ($0.title, $0.subtitle) }, picked: menu.selected)
            },
            input: { reply(.success(InputAnswer(text: $0, picked: $1))) },
            cancel: { reply(.failure(RPCError(.userCancelled, "closed"))) })
        guard let session = current else {
            if askLater(prompt, closed: { reply(.failure(RPCError(.interfaceClosed, "nobody answered for 5 minutes"))) }) { return }
            return prompt.dismissWith { reply(.failure(RPCError(.interfaceClosed, "the panel is closed"))) }
        }
        session.showPluginPanel()
        session.panel.model.pluginPrompt?.dismiss()
        session.panel.model.pluginPrompt = prompt
        session.panel.applyPhase(.result(session.panel.model.streamingText))
    }

    func pluginPerform(_ effect: Effect, reply: @escaping (Result<Void, RPCError>) -> Void) {
        guard let session = current else { return reply(.failure(RPCError(.interfaceClosed, "the panel is closed"))) }
        session.performPluginEffect(effect)
        reply(.success(()))
    }
}

/// The words the user sees about plugin calls.
enum PluginText {
    static func failure(_ failure: CallFailure) -> String {
        switch failure {
        case .pluginError(let e): return e.message
        case .timedOut: return L("plugins.failure.timedOut")
        case .cancelled: return L("plugins.failure.cancelled")
        case .processExited(_, let tail):
            return tail.isEmpty ? L("plugins.failure.exited") : L("plugins.failure.exited") + "\n\n```\n\(tail)\n```"
        case .couldNotStart(let reason): return L("plugins.failure.couldNotStart") + " (\(reason))"
        case .busy: return L("plugins.failure.busy")
        case .tooManyLongTasks: return L("plugins.failure.tooManyLongTasks")
        case .pluginDisabled: return L("plugins.failure.disabled")
        case .pluginNotRegistered: return L("plugins.failure.notRegistered")
        case .notExported(let name): return String(format: L("plugins.failure.notExported"), name)
        case .invalidResult: return L("plugins.failure.invalidResult")
        case .memoryLimit: return L("plugins.failure.memory")
        case .protocolViolation: return L("plugins.failure.protocol")
        case .pluginRemoved: return L("plugins.failure.removed")
        }
    }

    /// One line about a finished long task, for its notification.
    static func summary(_ presentation: PopBarPresentation) -> String? {
        switch presentation {
        case .output(let t), .result(let t), .error(let t): return String(t.prefix(120))
        default: return nil
        }
    }
}

/// Image results: read through the thumbnail API with the edge limit, never a
/// full decode of whatever the header claims (docs section 5).
enum PluginImages {
    static func decode(base64: String) -> NSImage? {
        guard let data = Data(base64Encoded: base64), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: PluginLimits.maxImageResultEdge,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}
