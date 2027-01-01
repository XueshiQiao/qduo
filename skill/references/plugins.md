# QDuo plugins

A plugin adds **actions** (buttons on the ring) and **translators** (engines
for `systemTranslate` actions) to QDuo. Plugins are always code. They run in a
process of their own and never inside QDuo, so a plugin that hangs or crashes
does not affect the popup.

Two kinds:

| | JS plugin (`"runtime": "js"`) | Process plugin (`"runtime": "process"`) |
| --- | --- | --- |
| Code | one CommonJS file, `main.js` | any executable: Python, a shell script, a compiled program |
| Runs in | QDuo's plugin host: sandboxed, no files, network only to the hosts it lists | its own process with **the user's full rights** |
| Can | `fetch`, the `qduo.*` API below | anything a program can, plus the same `qduo.*` requests over JSON-RPC |
| Use for | web APIs, AI prompts, text work | command-line tools, local files, other agents (`claude -p`) |

Prefer a JS plugin. Write a process plugin only when the work needs the Mac
itself; its install window warns the user that it runs with their rights.

## Commands

`<QDuo>` is the executable (see SKILL.md). Every command takes `--json`.

| Command | What it does |
| --- | --- |
| `cli plugin new <id> [--runtime js\|process] [--typescript] [--dir <folder>]` | Writes a working plugin from a template (manifest, code, `qduo.d.ts` types, README) into `./<id>`, or into `--dir` (which must be empty or new). |
| `cli plugin validate <folder>` | Checks the manifest, the files, and that the code exports what the manifest names. Prints every problem at once. |
| `cli plugin run <folder> <action> --text <text\|->` | Runs one action the way QDuo would and prints every message between QDuo and the plugin, then the result. Options below. |
| `cli plugin run <folder> --translate <translator> --to <lang> [--from <lang>] --text <text>` | Runs a translator. |
| `cli plugin run <folder> <action> --when --text <text>` | Prints whether the action would show for this text, leaf by leaf. |
| `cli plugin install <folder\|file.qduoplugin>` | Asks the running QDuo to install it. **QDuo shows the user a window**; nothing is installed until they agree. |
| `cli plugin dev <folder>` | Development mode: QDuo loads the folder in place (after the user agrees once) and reloads it 300 ms after a file changes. `--restart <id>` starts a process plugin again after its code changed; `--stop <id>` ends development mode. |
| `cli plugin list` | Installed plugins, their mode and state. |
| `cli plugin logs <id> [--follow]` | The plugin's log: `console.log` / standard error, and why calls failed. |
| `cli plugin uninstall <id>` | Asks QDuo to remove it (the user confirms). |
| `cli plugin pack <folder> [--output <file>]` | Makes a `.qduoplugin` file to share. |

Options of `plugin run`: `--context '<json>'` (links, app, browser… as QDuo
would send them; `"locale": "zh-Hans"` or `"en"` to try a language — by
default it is the user's QDuo language, as in the app), `--data '<json>'` (a button's data), `--choose <index>` and
`--input <text>` (answers to `ui.choose` / `ui.input`, in order, repeatable), `--pick <menu>=<index>` (a menu of `ui.input`),
`--ai-reply <text>` (what the model answers; repeatable) or `--ai-live` (the
user's real model, see below), `--fake-secret <id>=<value>`, `--timeout <s>`.

Exit status of `cli plugin`: 0 done, 1 the plugin failed (error, timeout,
crash), 2 the checks failed, 3 the command was wrong, 4 the environment (QDuo
not running, the sandbox, the keychain), 5 the user declined in QDuo.

**Real secrets and models.** `plugin run` gives the plugin fake secrets
(`--fake-secret`) and scripted AI answers unless the folder is the one QDuo has
installed or in development mode: then it uses the user's saved secrets, and
`--ai-live` is allowed if the user approved the `ai` permission. Ask the user
to type secrets into Settings › Plugins; never ask for them in the chat.

**Inside an agent's sandbox**, `run` and `validate` work (JS runs inside the
command-line process). `install`, `dev`, `list` and `uninstall` talk to the
running QDuo and need the sandbox off, like `cli apply`.

## Workflow

```bash
BIN="/Applications/QDuo.app/Contents/MacOS/QDuo"
mkdir -p ~/qduo-plugins && cd ~/qduo-plugins
"$BIN" cli plugin new com.yourname.word-count     # writes ./com.yourname.word-count
cd com.yourname.word-count
# edit qduo-plugin.json and main.js
"$BIN" cli plugin validate .
"$BIN" cli plugin run . run --text "some words to count"
"$BIN" cli plugin dev .            # the user confirms once; the plugin's actions appear on the ring
```

There is no separate "add to the ring" step: once a plugin is installed (or
loaded with `dev`) and switched on, each of its actions that was never on the
ring is put at the end of the ring, and QDuo remembers it (`plugins.<id>.placed`).
The user can move it or put it into a group in Settings › Actions; one the user
deletes is not put back. Switching the plugin off (Settings › Plugins, or
`plugins.<id>.enabled: false`) takes its actions off the ring but keeps their
place; switching it on brings them back there. Actions marked `buttonOnly` are
never put on the ring. Keep development folders out of Documents, Desktop and
Downloads: macOS asks the user before QDuo may read those.

## The manifest: `qduo-plugin.json`

```json
{
  "id": "com.yourname.deepl",
  "name": { "en": "DeepL", "zh-Hans": "DeepL 翻译" },
  "version": "1.0.0",
  "description": { "en": "Translate with DeepL." },
  "author": "Your Name",
  "runtime": "js",
  "main": "main.js",
  "conditions": "conditions.js",
  "apiVersion": 1,
  "permissions": {
    "network": ["api.deepl.com", "api-free.deepl.com"],
    "ai": false,
    "clipboard": "write",
    "openURL": ["https"],
    "context": ["links", "app"]
  },
  "preferences": [
    { "id": "apiKey", "type": "secret", "title": "API key", "required": true },
    { "id": "formality", "type": "choice", "title": "Formality", "default": "default",
      "values": [ { "value": "default", "title": "Default" }, { "value": "prefer_more", "title": "More formal" } ] }
  ],
  "actions": [
    { "id": "translate", "title": "DeepL", "icon": "symbol:character.bubble",
      "when": { "length": { "min": 1, "max": 20000 } }, "timeoutSeconds": 30 }
  ],
  "services": {
    "translators": [ { "id": "deepl", "title": "DeepL", "languages": ["en", "zh", "zh-TW", "ja", "de"] } ]
  }
}
```

- `id`: reverse-DNS, lower case, at least two parts (`com.yourname.tool`).
  Ids starting with `app.qduo.` are kept for official plugins and refused.
- `version`: `1.2.0` or `1.2.0-beta.1` (not `1.2`, not `v1.2.0`). An update
  needs a higher version; installing the same version again asks to replace.
- `name`, `description`, titles: a string, or `{ "en": …, "zh-Hans": … }`.
- `runtime: "js"` needs `main`. `runtime: "process"` needs `command`
  (`["./main.py"]`, relative to the folder, executable) and may list
  `requires` (tools that must be on the user's login PATH, e.g.
  `["python3", "claude"]`).
- `permissions` (ask only for what the code uses; the install window lists them):
  - `network`: hosts `fetch` may reach: `"api.example.com"`, `"*.example.com"`,
    `"localhost:8080"`, or `"*"` (any public host; the window says so). https
    only, except a listed localhost / 127.0.0.1 / [::1].
  - `ai: true`: `qduo.ai.*` with the user's models (the plugin never sees a key).
  - `clipboard: "write"`: `qduo.copy`.
  - `openURL`: schemes `qduo.openURL` may open (`"https"`, `"obsidian"`).
  - `context`: more than the text: `richText`, `links`, `app`, `browser`,
    `paths` (the files and folders the text names, in full, only ones that
    exist), `screenshot`.
  Process plugins can do anything; their `permissions` only decide what QDuo
  hands them (`context`) and which `qduo.*` requests it answers.
- `preferences`: settings QDuo draws in Settings › Plugins. Types `string`,
  `text`, `number`, `boolean`, `choice` (`values`), `secret` (stored in the
  keychain, read with `qduo.secrets.get(id)`; no `default`).
- `actions`: `id` (letters, digits, `_`, `-`), `title`, `icon`
  (`"symbol:<SF Symbol>"` or a PNG in the folder, ≤ 512 KB, ≤ 1024 px),
  `when` (below), `timeoutSeconds` (1–300, default 60), `longRunning: true`
  (keeps running after the panel closes; up to 7200 s; the menu bar lists it).
  `buttonOnly: true` marks an action that only a `qduo.ui.addButton` button
  runs (a "Copy summary" button): QDuo does not offer it for the ring.
- `services.translators`: `id`, `title`, `languages` (system codes: `zh`,
  `zh-TW`, `en-GB`…).
- A plugin needs at least one action or translator.

## A JS plugin

```js
// main.js — ONE CommonJS file. No import/export, no require():
// bundle dependencies with esbuild --bundle --format=cjs.
/** @type {import("./qduo").Plugin} */
module.exports = {
  actions: {
    async translate(input, qduo) {
      const key = await qduo.secrets.get("apiKey")
      if (!key) throw new Error("Set the DeepL API key in Settings › Plugins.")
      const response = await fetch("https://api-free.deepl.com/v2/translate", {
        method: "POST",
        headers: { "Authorization": "DeepL-Auth-Key " + key, "Content-Type": "application/json" },
        body: JSON.stringify({ text: [input.text], target_lang: "EN" }),
        signal: input.signal,
      })
      if (!response.ok) throw new Error("DeepL answered " + response.status)
      return (await response.json()).translations[0].text   // a string: goes where the action's output says
    },
  },
  services: {
    translators: {
      async deepl({ text, from, to, signal }, qduo) { /* return the translation */ },
    },
  },
}
```

What an action returns: a string (text, routed by the ring action's `output`:
panel, replace, copy…), `{ type: "markdown", text }`, `{ type: "image", data:
<base64>, mime: "image/png", alt }`, `{ type: "keep" }` (keep what it wrote
with `qduo.ui.append` / `set`), or nothing. Throw an `Error` to fail: its
message is shown to the user, so write it for them.

`qduo.d.ts` (written by `plugin new`) documents everything; the short version:

- `input`: `text` (≤ 1 MB, `textTruncated`), `trigger`, `modifiers`, `locale`,
  `signal` (aborted on cancel/close/timeout), and the `context` fields granted.
- `qduo.ui`: `append(md)`, `set(md)`, `progress(message, fraction)`,
  `choose(items, {title, multiple})`, `input({title, placeholder, multiline})`
  (Return sends, and with `multiline` Shift-Return starts a new line; the answer may be empty). With `menus: [{id, title, items, selected}]`, up to 4 pop-up
  menus under the field (items as for `choose`), it gives `{text, menus: {<id>: <value>}}`
  instead of the text; QDuo 26.12.44 and older ignore them and give the text,
  `addButton({title, action, data})` (a new call of `actions[action]` with
  `data` as the third argument), `notify(title, body)` (≤ 3 per call).
- `qduo.ai.complete({ system, text })` → `{ text, model }`;
  `for await (const chunk of qduo.ai.stream({ system, text })) qduo.ui.set(chunk.text)`.
  At most 20 requests per call.
- `qduo.copy`, `qduo.openURL(url, { in: "browser" | "preview" })` (≤ 3 per
  call), `qduo.quickLook(path)` / `qduo.revealInFinder(path)` (paths from
  `input.paths` only), `qduo.speak(text)`.
- `qduo.storage.get/set/delete/keys` (JSON, ≤ 5 MB per plugin),
  `qduo.secrets.get(id)`, `qduo.preferences`.
- Globals: `fetch` (+ Request/Response/Headers, streaming bodies,
  AbortController), timers, `URL`, `URLSearchParams`, `TextEncoder/Decoder`,
  `atob/btoa`, `crypto.randomUUID/getRandomValues/subtle.digest`, HMAC, and
  `console.*` (to the log). Not available: `require`, the file system,
  WebSocket, XMLHttpRequest, WebAssembly. Everything works only while a call
  is in progress.
- Errors from `qduo.*` have `name` and `code`: PermissionDenied -32001,
  UserCancelled -32002 (the user closed the panel), TimedOut -32003,
  InterfaceClosed -32004, CallEnded -32005, LimitExceeded -32006, NotNow -32007.

## A process plugin

QDuo starts `command` in the plugin folder and talks JSON-RPC 2.0 over
standard input and output, **one JSON object per line**. Standard error is
the log; never print anything else to standard output. Exit when standard
input ends.

QDuo → plugin:
- `initialize` `{apiVersion, plugin, qduoVersion, locale, grants, preferences}`
  → reply `{"apiVersion": 1, "exports": {"actions": [...], "translators": [...]}}`.
- `action.run` `{call, action, context, data}` → reply with a typed result:
  `{"type": "text", "text": …}`, `{"type": "markdown", "text": …}`,
  `{"type": "image", "data": <base64>, "mime": "image/png", "alt": …}`,
  `{"type": "keep"}`, or `null` (nothing). A bare string is not a valid
  result here. To fail, reply with a JSON-RPC error
  `{"code": -32000, "message": "<shown to the user>"}`.
- `translator.translate` `{call, translator, text, from, to}` (`from` may be
  `null`) → reply `{"type": "text", "text": <the translation>}`.
- Notifications: `call.cancel {call}` (stop that call's work),
  `preferences.changed {preferences}`, then `shutdown` (reply `{}`, exit).

Plugin → QDuo, always with the `call` it belongs to: requests `ui.choose`,
`ui.input`, `ai.complete`, `ai.stream`, `storage.get` / `set` / `delete` /
`keys`, `secrets.get`, `effect.copy`, `effect.openURL`, `effect.quickLook`,
`effect.revealInFinder`, `effect.speak` (QDuo replies); notifications
`ui.append`, `ui.set`, `ui.progress`, `ui.addButton`, `ui.notify`, `log`. Handle calls concurrently (a thread per
call) if one can wait on the user. `cli plugin new --runtime process` writes a
working Python skeleton; `plugins/examples/claude-handoff` in the QDuo
repository is a complete long-task example.

The process gets a clean environment: `PATH` from the user's login shell,
`HOME`, `USER`, `SHELL`, `TMPDIR`, `LANG` and a few more passed through, and
`QDUO_PLUGIN_ID`, `QDUO_PLUGIN_DATA_DIR` (a folder of its own),
`QDUO_API_VERSION`. No API keys or tokens from QDuo's environment. It stops after a while with no calls and starts again when needed.

## When an action shows: `when` and `conditions.js`

A tree of tests on the selection. Several keys in one object = all of them.

```json
{ "lang": ["en", "ja"] }
{ "is": "url" }                                  // the whole selection is a URL
{ "has": "email" }                               // contains one; also url, phone, date, address, path, number, math, json, code
{ "length": { "min": 1, "max": 2000 }, "lines": { "max": 1 } }
{ "script": { "of": ["han"], "only": true } }
{ "regex": { "pattern": "^[A-Z]+-\\d+$", "flags": "i" } }
{ "app": ["com.apple.Safari", "com.google.Chrome"] }
{ "link": true }
{ "editable": true }                             // the selection is somewhere that can be typed into
{ "any": [ { "is": "url" }, { "app": "com.apple.Safari" } ] }
{ "not": { "lang": "zh" } }
{ "js": "isIssueNumber" }                        // a function in conditions.js
```

`conditions.js` exports synchronous functions `(sel) => boolean` that get
`{ text (first 16 KB), length, lines, lang, scripts, app, hasLink }`. They run
in a separate process with nothing else available (no fetch, no timers, no
memory between calls) and must answer within 10 ms. A test that cannot be
decided in time, or a function that throws, counts as unknown, and **unknown
shows the action**. Test with `cli plugin run . <action> --when --text …`.

An action may also have `"suggest": { "text": "…" or {"en": "…", "zh-Hans": "…"},
"rule": <a tree as above, without js> }`: when QDuo may recommend it. `rule` is
required; `"suggest": false` means never. The user's own `suggest` wins.

A ring action may carry its own `when` (any kind of action may); a plugin
action without one uses the manifest's.

## Using a plugin in the config

```json
{ "id": "…", "title": "DeepL", "iconSymbol": "character.bubble", "kind": "plugin",
  "plugin": "com.yourname.deepl", "action": "translate", "output": "replace" }

{ "id": "…", "title": "Translate", "iconSymbol": "globe", "kind": "systemTranslate",
  "targetLanguage": "zh", "engine": "plugin:com.yourname.deepl/deepl" }
```

`plugins.<id>` in the config holds `enabled` and the non-secret
`preferences`. Install plugins with `cli plugin install`, never by copying
folders: QDuo keeps a signed record of what the user approved and will not
load anything else. Changing a plugin's preferences with `cli apply` is
marked in the confirmation window, because a preference can change where the
plugin sends data.

## Rules

1. Ask only for the permissions the code uses. A narrower `network` list is
   better than `"*"`.
2. Never put secrets in the manifest, the code or `preferences` defaults. Use a
   `secret` preference; the user types it in Settings › Plugins.
3. Error messages are shown to the user: say what happened and what to do.
4. Respect `input.signal` / `call.cancel`: stop the work, do not keep spending
   the user's quota.
5. Validate and run before installing; install with `cli plugin install` or
   `dev` and let the user confirm. Never tell the user to skip the window.
