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
| `cli plugin run <folder> <action> --text <text\|->` | Runs one action the way QDuo would and prints every message between QDuo and the plugin, then the result. Nothing is really copied, opened or spoken. Options below. |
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
Indexes count from 0. A question with no answer left counts as closed by the user.

In what it prints, `→` is QDuo to the plugin, `←` the plugin to QDuo, `↩` what
the question was answered with. A button or an effect is printed twice, as it
was sent and as QDuo carried it out; `← panel` is what the panel then shows.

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

## The panel: what a plugin can ask and show

A plugin never draws. It says what it wants, and QDuo draws it in the popup's
panel, always in this order and 450 points wide. The result grows with its
content or has a fixed height, as the user set it, and scrolls when it is longer:

```text
┌──────────────────────────────────────────────┐
│ pin                                copy   ✕  │  QDuo's own
│ progress message                             │  ui.progress
│ Title                                        │ ┐
│ ┌──────────────────────────────────────────┐ │ │
│ │ text box                                 │ │ │ ui.input
│ └──────────────────────────────────────────┘ │ │   (or the list of ui.choose)
│ Tone [Formal ⌄]   Length [The same ⌄]        │ │   menus, up to 4
│ ↩ to send, ⇧↩ for a new line    Cancel   OK  │ ┘
│ Result, in Markdown, or an image             │  ui.set, ui.append, the returned result
│ [Ask again] [Copy]                           │  ui.addButton
└──────────────────────────────────────────────┘
```

A part that is not used takes no room. The question goes when it is answered.

### A text box with pop-up menus: `ui.input`

```js
const answer = await qduo.ui.input({
  title: "How should it be rewritten?",       // over the box
  placeholder: "For a customer…",             // in the box while it is empty
  multiline: true,                            // three lines high; false: one line
  menus: [                                    // optional, up to 4, drawn in this order
    { id: "tone", title: "Tone", selected: 1, // index picked to begin with; 0 when left out
      items: [                                // 1 to 500; `value` is any JSON value
        { title: "As it is", value: "same" },
        { title: "Formal", subtitle: "for customers", value: "formal" },  // the subtitle shows in the open menu
      ] },
  ],
})
// with menus:    { text: "mention the new date", menus: { tone: "formal" } }
// without menus: "mention the new date"
```

The box has the keyboard from the start. Return sends; with `multiline`,
Shift-Return starts a new line. The text may come back empty: say in the title
what an empty one does, or ask again. Something is always picked in every menu.

### A list to pick from: `ui.choose`

```js
const file = await qduo.ui.choose(
  [{ title: "Inbox", subtitle: "sorted later", value: "inbox.md" }, { title: "Ideas", value: "ideas.md" }],
  { title: "Save to" })                       // → "ideas.md"; with multiple: true → an array
```

One click answers it. Use it when picking is the whole question; use a menu of
`ui.input` when something is settled along with a text.

**When the user does not answer** (Cancel, ✕, and in the text box Esc), both
reject with code -32002. Catch it and return nothing; not caught, the call has
failed and its message is shown as an error. Closing the popup some other way
ends the whole call: an open question is answered with the same error, and the
plugin is told to stop (`input.signal`, `call.cancel`). Waiting for the user does not count against `timeoutSeconds`.
While the box holds typed text, a click elsewhere does not close the popup.

### What is there when the call ends

| The action returns | The popup |
| --- | --- |
| text, Markdown, an image | shows it (text goes where the ring action's `output` says) |
| `{ type: "keep" }` | keeps what `ui.set` / `ui.append` wrote |
| nothing (`null`), after writing to the panel | keeps it too |
| nothing, and nothing was written | closes, pinned or not; a pinned one that went on from an earlier result goes back to it |

This goes for a button's call as well: a "Copy" that copies and returns nothing
closes the popup. To leave it open, return the text again.

### How far the layout goes

| To get | Do |
| --- | --- |
| other words, another order of menus, another item picked first | the fields above |
| several steps | one `ui.input` / `ui.choose` after another; the later may depend on the answer to the earlier |
| a menu that changes with another menu | not in one box: ask for the first with `ui.choose`, then show the box |
| headings, lists, tables, quotes, code, bold, web links in the result | GitHub's Markdown in `ui.set`; a single line break stays a line break; pictures linked in Markdown are not loaded |
| a picture | return `{ type: "image", … }` |
| something to click after the result | `ui.addButton`: a row of short titles that does not wrap, so three or so |
| a checkbox | a menu with two items |
| other colours, fonts, sizes, positions, a slider, a date picker, HTML | not possible in the panel |

For an interface the panel cannot draw, a process plugin is an ordinary program
and can open a window of its own, or a page in the browser.

### Two complete plugins to start from

Next to this file, both run by QDuo's tests:

- [`examples/rewrite-js`](examples/rewrite-js/main.js): the box with two menus,
  an AI answer that grows in the panel, two buttons under it.
- [`examples/save-note-python`](examples/save-note-python/main.py): the box with
  a menu from Python: threads, waiting for a reply, cancelling, a button.

Copy the folder, change the `id`, and try it without QDuo's window:

```bash
"$BIN" cli plugin run examples/rewrite-js rewrite --text "We ship late." --input "say sorry" --pick tone=1 --ai-reply "We apologise."
```

`--input` is what is typed, `--pick <menu id>=<index>` an item of a menu (else
the one picked to begin with); with no `--input` the user closed the box.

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
- `qduo.ui`: what the user sees and is asked; "The panel" above has all of it:
  `input({title, placeholder, multiline, menus})`, `choose(items, {title, multiple})`,
  `append(md)`, `set(md)`, `progress(message, fraction)`,
  `addButton({title, action, data})`, `notify(title, body)` (≤ 3 per call).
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
- Notifications: `call.cancel {call}` (stop that call's work; its open requests
  have just been answered with an error. Still reply to its `action.run`, with
  anything, within 5 seconds, or QDuo ends the process),
  `preferences.changed {preferences}`, then `shutdown` (reply `{}`, exit).

Plugin → QDuo. `call` is the one from `action.run`. Notifications have no `id`
and no reply:

| Method | Params (`?`: may be left out) |
| --- | --- |
| `ui.set` | `call, markdown` |
| `ui.append` | `call, text` |
| `ui.progress` | `call, message?, fraction?` (0 to 1) |
| `ui.addButton` | `call, title, action, data?` |
| `ui.notify` | `call, title, body?` |
| `log` | `level` (`debug`, `info`, `warn`, `error`), `message` |

Requests carry an `id` of the plugin's choosing; QDuo replies with that `id` and
a `result`, or an `error` with a `code` (below):

| Method | Params | `result` |
| --- | --- | --- |
| `ui.input` | `call, title?, placeholder?, multiline?, menus?` | the text; with `menus`, `{"text": …, "menus": {"<id>": <value>}}` |
| `ui.choose` | `call, items, title?, multiple?` | always an array of the picked values |
| `ai.complete` | `call, system?, text` or `messages, model?` | `{"text", "model"}` |
| `ai.stream` | the same | the same at the end; before it, notifications `ai.delta` `{request, text, reset}` with each new part (`reset`: start over) |
| `effect.copy`, `effect.speak` | `call, text` | `null` |
| `effect.openURL` | `call, url, in?` (`browser`, `preview`) | `null` |
| `effect.quickLook`, `effect.revealInFinder` | `call, path` | `null` |
| `storage.get`, `storage.delete` | `key` | the value or `null`; `null` |
| `storage.set` | `key, value` | `null` |
| `storage.keys` | | an array |
| `secrets.get` | `call, id` | the secret or `null` |

Asking with the box and one menu, on the wire:

```text
→ {"jsonrpc":"2.0","id":7,"method":"action.run","params":{"call":"c1","action":"save","context":{"text":"a line","locale":"en",…},"data":null}}
← {"jsonrpc":"2.0","id":1,"method":"ui.input","params":{"call":"c1","title":"Anything to add?","multiline":true,"menus":[{"id":"file","title":"Save to","items":[{"title":"Inbox","value":"inbox.md"},{"title":"Ideas","value":"ideas.md"}]}]}}
→ {"jsonrpc":"2.0","id":1,"result":{"text":"try this","menus":{"file":"ideas.md"}}}      (Esc: "error":{"code":-32002,…} instead)
← {"jsonrpc":"2.0","method":"ui.set","params":{"call":"c1","markdown":"Saved to **ideas.md**."}}
← {"jsonrpc":"2.0","id":7,"result":{"type":"keep"}}
```

The plugin waits for QDuo's reply in the middle of a call, so it has to go on
reading standard input meanwhile: a thread per call, as in
[`examples/save-note-python`](examples/save-note-python/main.py). The skeleton
`cli plugin new --runtime process` writes has one thread, which is enough only
for a plugin that asks nothing.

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

An action may also have `"takes"`: the part of the selection it works on, when
people are likely to select more than it needs. `"url"`, `"email"`, `"phone"`,
`"date"`, `"address"`, `"path"`, `"json"`, or `{ "regex": … }` (with a group in
it: what the first group holds). When the selection is not that itself and has exactly one,
`context.text` is that part, and `when` and `suggest` are asked about it too; what
a regex found needs no other condition. So a timestamp action with

```json
"takes": { "regex": "(?<!\\d)1\\d{9}(?!\\d)" }
```

is recommended for `created at 1767225600 by me` and gets `1767225600`. A plugin
that wants the text around it must not use `takes`. `cli plugin run` passes
`--text` as it is: give it the part. The user's own `takes` on the action wins.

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
