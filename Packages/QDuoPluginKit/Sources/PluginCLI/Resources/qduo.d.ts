// Type definitions for QDuo JS plugins, API version 1.
// Design: docs/plugin-system.html in the QDuo repository.
//
// Use from a plain main.js (no build step):
//     /** @type {import("./qduo").Plugin} */
//     module.exports = { actions: { go: (input, qduo) => input.text.toUpperCase() } }
//
// main.js must be ONE CommonJS file: JavaScriptCore has no import/export and no
// require(). Bundle dependencies with esbuild --bundle --format=cjs.

// ─────────────────────────────────────────────────────────────── The plugin ──

/** What main.js assigns to `module.exports`. */
export interface Plugin {
  /** Keyed by the action ids in qduo-plugin.json. Button callbacks live here too. */
  actions?: Record<string, ActionFunction>
  services?: {
    /** Keyed by the translator ids in qduo-plugin.json. */
    translators?: Record<string, TranslatorFunction>
  }
}

export type ActionFunction = (input: Input, qduo: QDuo, data?: JSONValue) => CallResult | void | Promise<CallResult | void>

/** Return a string for text QDuo routes by the action's output setting (panel,
 *  compare, replace, append, copy). Return `undefined` after writing to the panel
 *  with `qduo.ui.append` / `set` to keep what is there; otherwise `undefined` and
 *  `null` show nothing. Throw to fail: an `Error`'s message is shown (other error
 *  types as "Name: message"). */
export type CallResult =
  | string
  | null
  | undefined
  | { type: "text"; text: string }
  | { type: "markdown"; text: string }
  | { type: "image"; data: string /* base64 */; mime: "image/png" | "image/jpeg"; alt?: string }
  | { type: "keep" }

export type TranslatorFunction = (request: TranslateRequest, qduo: QDuo) => string | Promise<string>

export interface TranslateRequest {
  text: string
  /** System language code ("en", "zh", "zh-TW"); null when QDuo does not know. */
  from: string | null
  to: string
  signal: AbortSignal
}

// ──────────────────────────────────────────────────────────────── The input ──

export interface Input {
  /** The selected text (cut at 1 MB; see textTruncated). */
  text: string
  textTruncated: boolean
  trigger: "selection" | "hotkey" | "ocr" | "url" | "button" | "cli"
  /** Modifier keys held when the action was clicked: "command", "option", "shift", "control". */
  modifiers: string[]
  /** QDuo's interface language, e.g. "zh-Hans". */
  locale: string
  /** Aborted when the user closes the panel, cancels, or the call times out. */
  signal: AbortSignal

  // Present only when granted in permissions.context:
  /** "richText" */ html?: string
  /** "richText" */ rtf?: string
  /** "links" */ links?: { inText: string[]; associated?: string }
  /** "app" */ app?: { bundleID: string; name: string; windowTitle?: string }
  /** "browser" */ browser?: { url: string; title?: string }
  /** "paths": the files and folders the text names, complete; only ones that exist. */ paths?: string[]
  /** "screenshot": PNG, base64, long edge ≤ 2048 px. */ screenshot?: string
}

// ───────────────────────────────────────────────────────────────── qduo.* ──

export interface QDuo {
  ui: UI
  ai: AI
  storage: Storage
  secrets: Secrets
  /** Current values of the manifest's non-secret preferences. */
  readonly preferences: Readonly<Record<string, JSONValue>>

  /** Needs permissions.clipboard: "write". */
  copy(text: string): Promise<void>
  /** The scheme must be listed in permissions.openURL ("https", "obsidian"…).
   *  "preview" opens web pages in QDuo's own mini browser. At most 3 per call. */
  openURL(url: string, options?: { in?: "browser" | "preview" }): Promise<void>
  /** Paths from input.paths only. */
  quickLook(path: string): Promise<void>
  revealInFinder(path: string): Promise<void>
  /** Reads aloud with the user's chosen voice. */
  speak(text: string): Promise<void>
}

export interface UI {
  /** Adds text to the result panel (Markdown). */
  append(text: string): void
  /** Replaces the panel's content (Markdown). */
  set(markdown: string): void
  progress(message?: string, fraction?: number /* 0…1 */): void
  /** Shows a list; resolves with the chosen item's value (an array with
   *  `multiple`). Rejects with code -32002 when the user closes the panel.
   *  1 to 500 items. The call's time limit is paused while the user decides. */
  choose<T extends JSONValue>(items: ChooseItem<T>[], options?: { title?: string; multiple?: false }): Promise<T>
  choose<T extends JSONValue>(items: ChooseItem<T>[], options: { title?: string; multiple: true }): Promise<T[]>
  /** Shows a text field; resolves with what the user typed, which may be empty.
   *  Rejects with code -32002 when the user presses Esc or closes the panel. */
  input(options?: { title?: string; placeholder?: string; multiline?: boolean }): Promise<string>
  /** The same with up to 4 pop-up menus under the field. `menus` of the answer
   *  has the picked item's value under each menu's id. */
  input(options: { title?: string; placeholder?: string; multiline?: boolean; menus: InputMenu[] }):
    Promise<{ text: string; menus: Record<string, JSONValue> }>
  /** A button under the result. Clicking it calls `actions[action](input, qduo, data)`
   *  as a NEW call (trigger "button"); the current one may be long gone. */
  addButton(button: { title: string; action: string; data?: JSONValue }): void
  /** A system notification. At most 3 per call. */
  notify(title: string, body?: string): void
}

export interface InputMenu {
  id: string
  title: string
  /** An item's subtitle is shown after its title while the menu is open. */
  items: ChooseItem[]
  /** Index of the item picked to begin with; the first when left out. */
  selected?: number
}

export interface ChooseItem<T extends JSONValue = JSONValue> {
  title: string
  subtitle?: string
  value: T
}

/** Needs permissions.ai: true. Uses the models the user configured in QDuo; the
 *  plugin never sees an API key. At most 20 requests per call. */
export interface AI {
  complete(request: AIRequest): Promise<AIAnswer>
  /** Iterate as the answer arrives. Each chunk carries the new part (`delta`)
   *  and the whole answer so far (`text`). If the model rewrites what it already
   *  sent, `text` starts over — so `qduo.ui.set(chunk.text)` is always right. */
  stream(request: AIRequest): AIStream
}

export type AIRequest =
  & { system?: string; model?: "default" | { provider: string; model: string } }
  & ({ text: string } | { messages: { role: "user" | "assistant"; content: string }[] })

export interface AIAnswer {
  text: string
  /** "provider/model" actually used. */
  model: string
}

export interface AIStream extends AsyncIterable<AIChunk> {
  readonly result: Promise<AIAnswer>
}

export interface AIChunk {
  /** The new part since the last chunk (after a rewrite: the whole new text). */
  delta: string
  /** The whole answer so far. */
  text: string
  /** True when the model rewrote what it had sent; `text` replaces it all. */
  restarted: boolean
}

/** Per-plugin key-value storage kept by QDuo: values are JSON, ≤ 1 MB each,
 *  ≤ 5 MB in total, keys ≤ 256 characters. */
export interface Storage {
  get<T extends JSONValue = JSONValue>(key: string): Promise<T | undefined>
  set(key: string, value: JSONValue): Promise<void>
  delete(key: string): Promise<void>
  keys(): Promise<string[]>
}

/** Values of the manifest's "secret" preferences, from the keychain. */
export interface Secrets {
  get(id: string): Promise<string | undefined>
}

/** Errors from qduo.* carry a fixed `name` and a numeric `code`, like the
 *  `AbortError` fetch throws:
 *  PermissionDenied -32001, UserCancelled -32002, TimedOut -32003,
 *  InterfaceClosed -32004, CallEnded -32005, LimitExceeded -32006, NotNow -32007. */
export interface QDuoError extends Error {
  name: "PermissionDenied" | "UserCancelled" | "TimedOut" | "InterfaceClosed" | "CallEnded" | "LimitExceeded" | "NotNow" | string
  code:
    | -32001 /* permission denied */
    | -32002 /* user cancelled */
    | -32003 /* timed out */
    | -32004 /* interface closed */
    | -32005 /* call ended */
    | -32006 /* limit exceeded */
    | -32007 /* not now: no call in progress */
    | number
}

export type JSONValue = null | boolean | number | string | JSONValue[] | { [key: string]: JSONValue }

// ──────────────────────────────────────────────────────────── conditions.js ──
// Optional file named by "conditions" in qduo-plugin.json. Runs in a separate
// process with NOTHING available — no fetch, timers, console or qduo — and a
// fresh context every time, so it cannot remember anything. Each function gets
// the selection and must return true or false SYNCHRONOUSLY within 10 ms;
// anything else (a Promise, a string, an exception, running too long) counts as
// "unknown", and the action is shown anyway.
//
//     /** @type {import("./qduo").Conditions} */
//     module.exports = { isIssueNumber: (sel) => /^[A-Z]{2,}-\d+$/.test(sel.text.trim()) }
//
// Used from the manifest: "when": { "js": "isIssueNumber" }

export type Conditions = Record<string, (sel: Selection) => boolean>

export interface Selection {
  /** The first 16 KB of the selected text. */
  readonly text: string
  /** Characters and lines of the WHOLE selection. */
  readonly length: number
  readonly lines: number
  /** Main language as a BCP-47 tag ("en", "ja", "zh-Hans"); absent if unknown. */
  readonly lang?: string
  readonly scripts: ReadonlyArray<"han" | "kana" | "hiragana" | "katakana" | "hangul" | "latin" | "cyrillic">
  /** Bundle id of the frontmost app. */
  readonly app?: string
  readonly hasLink: boolean
}

// ──────────────────────────────────────────────── Globals the host provides ──
// JavaScriptCore has only the language itself; QDuoPluginHost adds these. They
// work ONLY while a call is in progress: with no call running, fetch rejects and
// timers are cleared. Not available: WebSocket, XMLHttpRequest, require,
// WebAssembly, the file system.
//
// fetch reaches only hosts in permissions.network, https only (http only to a
// listed localhost / 127.0.0.1 / [::1]); every redirect is checked again.
// Supported: Request/Response/Headers; bodies as string, ArrayBuffer, typed
// arrays, URLSearchParams; response.text/json/arrayBuffer and response.body
// (getReader) for streams such as SSE; AbortController.
//
// Also: setTimeout/clearTimeout/setInterval/clearInterval/queueMicrotask, URL,
// URLSearchParams, TextEncoder/TextDecoder (UTF-8), atob/btoa,
// crypto.randomUUID, crypto.getRandomValues, crypto.subtle.digest (SHA-1/256/
// 384/512), crypto.subtle.importKey + sign for HMAC, console.log/info/warn/error
// (to the plugin's log: `cli plugin logs <id>`).
// For editor checking of fetch & co., use "lib": ["es2022", "dom"] in tsconfig /
// jsconfig (the dom types describe more than the host provides; the list above is
// what exists).
