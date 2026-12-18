# Example plugins

Three complete plugins, each showing a different part of the plugin system
(docs/plugin-system.html). They are also run by the integration tests
(Packages/QDuoPluginKit/Tests/PluginIntegrationTests), against a local fake
server instead of the real services.

| Folder | Kind | Shows |
|---|---|---|
| `deepl/` | JS | a secret preference, fetch to listed hosts, errors the user can act on, an action plus a translation engine |
| `web-summary/` | JS | `when` with `conditions.js`, the browser context, `ai.stream` into the panel, a button that starts a new call |
| `claude-handoff/` | process (Python) | a long task, `ui.input`, output streamed as it arrives, a notification, `call.cancel` stopping the work |

Try one without QDuo's interface:

    <QDuo> cli plugin validate plugins/examples/deepl
    <QDuo> cli plugin run plugins/examples/deepl translate --text "Bonjour" --fake-secret apiKey=test

Use one in QDuo while you change it:

    <QDuo> cli plugin dev plugins/examples/web-summary
