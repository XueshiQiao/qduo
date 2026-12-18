import SwiftUI
import AppKit
import UserNotifications

/// Long tasks (`longRunning: true`, docs/plugin-system.html section 9): they
/// keep running when their panel goes. The menu bar lists them, each can be
/// stopped; a question one asks after its panel is gone is announced with a
/// notification and answered in a small window; nobody answering for 5
/// minutes answers "interface closed". Main thread only.
final class PluginLongTasks {
    static let shared = PluginLongTasks()

    struct Task {
        let call: PluginRuntime.Call
        let title: String
        let started: Date
        var question: PluginPrompt?
        var questionTimer: Timer?
    }

    private(set) var tasks: [Task] = []
    private var window: NSWindow?

    func add(_ call: PluginRuntime.Call, title: String) {
        tasks.append(Task(call: call, title: title, started: Date()))
    }

    func remove(_ call: PluginRuntime.Call) {
        guard let index = tasks.firstIndex(where: { $0.call === call }) else { return }
        tasks[index].questionTimer?.invalidate()
        tasks[index].question?.dismiss()
        tasks.remove(at: index)
    }

    func contains(_ call: PluginRuntime.Call) -> Bool { tasks.contains { $0.call === call } }

    func stop(_ call: PluginRuntime.Call) {
        PluginRuntime.shared.cancel(call)
    }

    /// The task's panel is gone and it asks something: keep the question,
    /// tell the user, and give up after 5 minutes.
    func ask(_ call: PluginRuntime.Call, _ prompt: PluginPrompt, timedOut: @escaping () -> Void) {
        guard let index = tasks.firstIndex(where: { $0.call === call }) else { return timedOut() }
        tasks[index].question?.dismiss()
        tasks[index].questionTimer?.invalidate()
        tasks[index].question = prompt
        tasks[index].questionTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: false) { [weak self] _ in
            guard let self, let i = self.tasks.firstIndex(where: { $0.call === call }) else { return }
            self.tasks[i].question = nil
            self.closeWindow()
            timedOut()
        }
        PluginNotifications.post(title: tasks[index].title, body: L("plugins.long.needsAnswer"),
                                 userInfo: [PluginNotifications.questionKey: "\(ObjectIdentifier(call).hashValue)"])
    }

    /// Opens the question of the task (from the menu or the notification).
    func answer(_ call: PluginRuntime.Call) {
        guard let index = tasks.firstIndex(where: { $0.call === call }), let prompt = tasks[index].question else { return }
        closeWindow()
        let title = tasks[index].title
        let view = VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            PluginPromptView(prompt: prompt, width: 360) { [weak self] in
                guard let self else { return }
                if let i = self.tasks.firstIndex(where: { $0.call === call }) {
                    self.tasks[i].questionTimer?.invalidate()
                    self.tasks[i].question = nil
                }
                self.closeWindow()
            }
        }
        .padding(16)
        .frame(width: 392)
        let window = NSPanel(contentViewController: NSHostingController(rootView: view))
        window.title = Brand.name
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.level = PopBarPanel.level
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.center()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// From a notification's identifier.
    func answer(key: String) {
        if let task = tasks.first(where: { "\(ObjectIdentifier($0.call).hashValue)" == key }) { answer(task.call) }
    }

    private func closeWindow() {
        window?.close()
        window = nil
    }

    // MARK: The menu bar

    /// Menu items for the running long tasks: one per task (stop it, or
    /// answer its question). Empty when none runs.
    func menuItems(target: AnyObject, stop: Selector, answer: Selector) -> [NSMenuItem] {
        guard !tasks.isEmpty else { return [] }
        let header = NSMenuItem(title: L("plugins.long.header"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        var items = [header]
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        for (index, task) in tasks.enumerated() {
            let waiting = task.question != nil
            let item = NSMenuItem(title: task.title, action: waiting ? answer : stop, keyEquivalent: "")
            item.target = target
            item.tag = index
            if #available(macOS 14.4, *) {
                item.subtitle = waiting ? L("plugins.long.answer")
                    : String(format: L("plugins.long.stop"), formatter.localizedString(for: task.started, relativeTo: Date()))
            } else {
                item.title = task.title + " — " + (waiting ? L("plugins.long.answer") : L("plugins.long.stopShort"))
            }
            items.append(item)
        }
        return items
    }

    func task(at index: Int) -> Task? { tasks.indices.contains(index) ? tasks[index] : nil }
}
