import Foundation
import PluginModel

/// How plugins' actions sit on the ring (docs/plugin-system.html, section 9).
/// There is no "add to the ring" step: the plugin's switch decides.
///
///     plugin installed and switched on:
///         each of its actions (not button-only) that was never on the ring
///             → added at the end of the ring, and remembered as placed
///         actions already on the ring stay where they are (a group, too)
///         a placed action the user deleted from the ring is not added again
///     a plugin that comes with QDuo is not put on the ring: nobody asked for
///         it. Its actions are recommended when the text calls for them
///         (`ActionCatalog`), and can be added like any other
///     plugin switched off:
///         its actions stay in the action list where they are, but the ring
///         does not show them; switched on again, they come back in place
enum PluginRing {

    /// The ring actions (groups included) that run this action of this plugin.
    static func actions(running action: String, of plugin: String, in list: [PopBarActionConfig]) -> [PopBarActionConfig] {
        list.flatMap { item -> [PopBarActionConfig] in
            let own = item.kind == .plugin && item.plugin == plugin && item.pluginAction == action ? [item] : []
            return own + actions(running: action, of: plugin, in: item.children)
        }
    }

    /// The calculator is not among them: it has been on the ring since 26.12.40.
    static let comesWithQDuo: Set<String> = [
        "dev.xueshi.convert",
        "dev.xueshi.currency",
        "dev.xueshi.decode",
        "dev.xueshi.extract",
        "dev.xueshi.markdown",
        "dev.xueshi.text",
    ]

    /// For a switched-on plugin: which of its actions to add to the ring now,
    /// and the action ids to remember as placed (`plugins.<id>.placed`).
    static func toAdd(plugin: String, actions declared: [PluginManifest.Action], ring: [PopBarActionConfig],
                      placed: Set<String>) -> (add: [PluginManifest.Action], placed: Set<String>) {
        if comesWithQDuo.contains(plugin) { return ([], placed) }
        var placed = placed
        var add: [PluginManifest.Action] = []
        for action in declared where !action.buttonOnly {
            if !actions(running: action.id, of: plugin, in: ring).isEmpty {
                placed.insert(action.id)
            } else if !placed.contains(action.id) {
                add.append(action)
                placed.insert(action.id)
            }
        }
        return (add, placed)
    }

    /// What the ring shows of the user's actions: without the actions of
    /// switched-off plugins and without button-only actions, groups included;
    /// a group left with nothing that runs nothing itself goes too.
    static func shown(_ actions: [PopBarActionConfig], manifests: [String: PluginManifest],
                      switchedOff: Set<String>) -> [PopBarActionConfig] {
        actions.compactMap { action in
            if action.kind == .plugin, let id = action.plugin {
                if switchedOff.contains(id) { return nil }
                if manifests[id]?.actions.first(where: { $0.id == action.pluginAction })?.buttonOnly == true { return nil }
            }
            guard !action.children.isEmpty else { return action }
            var kept = action
            kept.children = shown(action.children, manifests: manifests, switchedOff: switchedOff)
            if kept.children.isEmpty, action.kind == .group { return nil }
            return kept
        }
    }
}
