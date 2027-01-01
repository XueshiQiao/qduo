/// The JavaScript that builds a plugin's world inside QDuoPluginHost
/// (docs/plugin-system.html, section 6): the Web APIs a plugin may use, `qduo.*`
/// for each call, and the hooks the Swift side drives.
///
/// It is evaluated once per JSContext, before main.js, as a function of one
/// argument: `native`, the Swift functions it may call. It returns the hooks and
/// keeps `native` in its closure, so plugin code can neither reach the Swift
/// functions directly nor replace the hooks QDuo calls.
///
/// Everything that is a security decision (which hosts fetch may reach, whether
/// a timer or a request may start at all) is made in Swift; this file only shapes
/// values.
enum JSPrelude {
    static let host = #"""
(function (native) {
'use strict';
const G = globalThis;
delete G.WebAssembly;
delete G.console;

// ---- Bytes and text ----
function bytesOf(source) {
  if (source instanceof ArrayBuffer) return new Uint8Array(source);
  if (ArrayBuffer.isView(source)) return new Uint8Array(source.buffer, source.byteOffset, source.byteLength);
  throw new TypeError('expected an ArrayBuffer or a typed array');
}
function utf8Encode(str) {
  const out = [];
  for (let i = 0; i < str.length; i++) {
    let c = str.charCodeAt(i);
    if (c >= 0xD800 && c <= 0xDBFF && i + 1 < str.length) {
      const d = str.charCodeAt(i + 1);
      if (d >= 0xDC00 && d <= 0xDFFF) { c = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00); i++; }
      else c = 0xFFFD;
    } else if (c >= 0xD800 && c <= 0xDFFF) c = 0xFFFD;
    if (c < 0x80) out.push(c);
    else if (c < 0x800) out.push(0xC0 | (c >> 6), 0x80 | (c & 63));
    else if (c < 0x10000) out.push(0xE0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
    else out.push(0xF0 | (c >> 18), 0x80 | ((c >> 12) & 63), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
  }
  return new Uint8Array(out);
}
function utf8Decode(bytes) {
  let out = '';
  for (let i = 0; i < bytes.length;) {
    const b = bytes[i];
    let c = 0xFFFD, n = 1;
    if (b < 0x80) c = b;
    else if (b >= 0xC2 && b < 0xE0 && i + 1 < bytes.length && (bytes[i + 1] & 0xC0) === 0x80) { c = ((b & 31) << 6) | (bytes[i + 1] & 63); n = 2; }
    else if (b >= 0xE0 && b < 0xF0 && i + 2 < bytes.length && (bytes[i + 1] & 0xC0) === 0x80 && (bytes[i + 2] & 0xC0) === 0x80) {
      c = ((b & 15) << 12) | ((bytes[i + 1] & 63) << 6) | (bytes[i + 2] & 63); n = 3;
      if (c < 0x800 || (c >= 0xD800 && c <= 0xDFFF)) c = 0xFFFD;
    } else if (b >= 0xF0 && b < 0xF5 && i + 3 < bytes.length && (bytes[i + 1] & 0xC0) === 0x80 && (bytes[i + 2] & 0xC0) === 0x80 && (bytes[i + 3] & 0xC0) === 0x80) {
      c = ((b & 7) << 18) | ((bytes[i + 1] & 63) << 12) | ((bytes[i + 2] & 63) << 6) | (bytes[i + 3] & 63); n = 4;
      if (c < 0x10000 || c > 0x10FFFF) c = 0xFFFD;
    }
    out += String.fromCodePoint(c);
    i += n;
  }
  return out;
}
const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
function toBase64(bytes) {
  let out = '';
  for (let i = 0; i < bytes.length; i += 3) {
    const a = bytes[i], b = bytes[i + 1], c = bytes[i + 2];
    out += B64[a >> 2] + B64[((a & 3) << 4) | ((b === undefined ? 0 : b) >> 4)];
    out += b === undefined ? '=' : B64[((b & 15) << 2) | ((c === undefined ? 0 : c) >> 6)];
    out += c === undefined ? '=' : B64[c & 63];
  }
  return out;
}
function fromBase64(text) {
  const clean = String(text).replace(/[\t\n\f\r ]/g, '');
  if (clean.length % 4 === 1 || /[^A-Za-z0-9+/=]/.test(clean) || /=[^=]/.test(clean)) {
    throw new DOMException('The string is not valid base64', 'InvalidCharacterError');
  }
  const out = [];
  let buffer = 0, bits = 0;
  for (const ch of clean.replace(/=+$/, '')) {
    buffer = (buffer << 6) | B64.indexOf(ch); bits += 6;
    if (bits >= 8) { bits -= 8; out.push((buffer >> bits) & 255); }
  }
  return new Uint8Array(out);
}
class DOMException extends Error {
  constructor(message, name) { super(message === undefined ? '' : String(message)); this.name = name === undefined ? 'Error' : String(name); }
}
G.DOMException = DOMException;
G.TextEncoder = class TextEncoder {
  get encoding() { return 'utf-8'; }
  encode(input) { return utf8Encode(input === undefined ? '' : String(input)); }
};
G.TextDecoder = class TextDecoder {
  constructor(label) {
    const l = label === undefined ? 'utf-8' : String(label).toLowerCase();
    if (l !== 'utf-8' && l !== 'utf8') throw new RangeError('only utf-8 is supported');
  }
  get encoding() { return 'utf-8'; }
  decode(input) { return input === undefined ? '' : utf8Decode(bytesOf(input)); }
};
G.btoa = function (text) {
  const s = String(text), bytes = [];
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c > 255) throw new DOMException('btoa takes Latin-1 text only', 'InvalidCharacterError');
    bytes.push(c);
  }
  return toBase64(bytes);
};
G.atob = function (text) { return String.fromCharCode(...fromBase64(text)); };
G.queueMicrotask = function (fn) { Promise.resolve().then(fn); };

// ---- Events and cancellation ----
class EventTarget {
  constructor() { Object.defineProperty(this, '_listeners', { value: new Map() }); }
  addEventListener(type, fn) {
    if (typeof fn !== 'function') return;
    if (!this._listeners.has(type)) this._listeners.set(type, []);
    this._listeners.get(type).push(fn);
  }
  removeEventListener(type, fn) {
    const list = this._listeners.get(type);
    if (list) this._listeners.set(type, list.filter(f => f !== fn));
  }
  dispatchEvent(event) {
    const handler = this['on' + event.type];
    if (typeof handler === 'function') handler.call(this, event);
    for (const fn of (this._listeners.get(event.type) || []).slice()) fn.call(this, event);
    return true;
  }
}
G.EventTarget = EventTarget;
class AbortSignal extends EventTarget {
  constructor() { super(); this.aborted = false; this.reason = undefined; this.onabort = null; }
  throwIfAborted() { if (this.aborted) throw this.reason; }
  static abort(reason) { const c = new AbortController(); c.abort(reason); return c.signal; }
}
G.AbortSignal = AbortSignal;
G.AbortController = class AbortController {
  constructor() { this.signal = new AbortSignal(); }
  abort(reason) {
    const s = this.signal;
    if (s.aborted) return;
    s.aborted = true;
    s.reason = reason === undefined ? new DOMException('The operation was aborted.', 'AbortError') : reason;
    s.dispatchEvent({ type: 'abort', target: s });
  }
};

// ---- URLs ----
function formEncode(s) {
  return encodeURIComponent(s).replace(/[!'()~]/g, c => '%' + c.charCodeAt(0).toString(16).toUpperCase()).replace(/%20/g, '+');
}
function formDecode(s) {
  const t = s.replace(/\+/g, ' ');
  try { return decodeURIComponent(t); } catch (e) { return t; }
}
class URLSearchParams {
  constructor(init) {
    this._list = [];
    this._url = null;
    if (init === undefined || init === null) return;
    if (init instanceof URLSearchParams) { this._list = init._list.map(p => p.slice()); return; }
    if (typeof init === 'object') {
      const pairs = typeof init[Symbol.iterator] === 'function' ? Array.from(init) : Object.keys(init).map(k => [k, init[k]]);
      for (const pair of pairs) {
        if (pair.length !== 2) throw new TypeError('each pair needs a name and a value');
        this._list.push([String(pair[0]), String(pair[1])]);
      }
      return;
    }
    const text = String(init).replace(/^\?/, '');
    for (const part of text.split('&')) {
      if (part === '') continue;
      const eq = part.indexOf('=');
      this._list.push(eq < 0 ? [formDecode(part), ''] : [formDecode(part.slice(0, eq)), formDecode(part.slice(eq + 1))]);
    }
  }
  _changed() { if (this._url) this._url._query = this.toString(); }
  append(name, value) { this._list.push([String(name), String(value)]); this._changed(); }
  delete(name) { this._list = this._list.filter(p => p[0] !== String(name)); this._changed(); }
  get(name) { const p = this._list.find(p => p[0] === String(name)); return p ? p[1] : null; }
  getAll(name) { return this._list.filter(p => p[0] === String(name)).map(p => p[1]); }
  has(name) { return this._list.some(p => p[0] === String(name)); }
  set(name, value) {
    const n = String(name), i = this._list.findIndex(p => p[0] === n);
    if (i < 0) this._list.push([n, String(value)]);
    else { this._list[i][1] = String(value); this._list = this._list.filter((p, j) => j <= i || p[0] !== n); }
    this._changed();
  }
  sort() { this._list.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0)); this._changed(); }
  forEach(fn, self) { for (const [k, v] of this._list) fn.call(self, v, k, this); }
  keys() { return this._list.map(p => p[0])[Symbol.iterator](); }
  values() { return this._list.map(p => p[1])[Symbol.iterator](); }
  entries() { return this._list.map(p => p.slice())[Symbol.iterator](); }
  [Symbol.iterator]() { return this.entries(); }
  get size() { return this._list.length; }
  toString() { return this._list.map(([k, v]) => formEncode(k) + '=' + formEncode(v)).join('&'); }
}
G.URLSearchParams = URLSearchParams;
class URL {
  constructor(url, base) {
    const parsed = native.urlParse(String(url), base === undefined ? '' : String(base));
    if (!parsed) throw new TypeError('Invalid URL: ' + url);
    const p = JSON.parse(parsed);
    Object.assign(this, { protocol: p.protocol, username: p.username, password: p.password, hostname: p.hostname,
                          port: p.port, pathname: p.pathname, hash: p.hash, _query: p.query, _slashes: p.slashes });
    this.searchParams = new URLSearchParams(p.query);
    this.searchParams._url = this;
  }
  get search() { return this._query ? '?' + this._query : ''; }
  set search(value) {
    this._query = String(value).replace(/^\?/, '');
    const fresh = new URLSearchParams(this._query);
    this.searchParams._list = fresh._list;
  }
  get host() { return this.hostname + (this.port ? ':' + this.port : ''); }
  get origin() { return this._slashes ? this.protocol + '//' + this.host : 'null'; }
  get href() {
    const auth = this.username ? this.username + (this.password ? ':' + this.password : '') + '@' : '';
    return this.protocol + (this._slashes ? '//' + auth + this.host : '') + this.pathname + this.search + this.hash;
  }
  toString() { return this.href; }
  toJSON() { return this.href; }
}
G.URL = URL;

// ---- Hashing and random numbers ----
function algorithmName(a) { return String(typeof a === 'object' && a !== null ? a.name : a).toUpperCase(); }
G.crypto = Object.freeze({
  randomUUID() { return native.uuid(); },
  getRandomValues(array) {
    if (!ArrayBuffer.isView(array) || array instanceof Float32Array || array instanceof Float64Array) {
      throw new TypeError('getRandomValues needs an integer typed array');
    }
    if (array.byteLength > 65536) throw new DOMException('at most 65536 bytes', 'QuotaExceededError');
    bytesOf(array).set(fromBase64(native.random(array.byteLength)));
    return array;
  },
  subtle: Object.freeze({
    async digest(algorithm, data) {
      const out = native.digest(algorithmName(algorithm), toBase64(bytesOf(data)));
      if (!out) throw new DOMException('unsupported digest ' + algorithmName(algorithm), 'NotSupportedError');
      return fromBase64(out).buffer;
    },
    async importKey(format, keyData, algorithm, extractable, usages) {
      if (format !== 'raw' || algorithmName(algorithm) !== 'HMAC') {
        throw new DOMException('only raw HMAC keys are supported', 'NotSupportedError');
      }
      return Object.freeze({ type: 'secret', extractable: !!extractable, usages: Array.from(usages || []),
                             algorithm: { name: 'HMAC', hash: { name: algorithmName(algorithm.hash) } },
                             _raw: toBase64(bytesOf(keyData)) });
    },
    async sign(algorithm, key, data) {
      if (algorithmName(algorithm) !== 'HMAC' || !key || !key._raw) throw new DOMException('only HMAC signing is supported', 'NotSupportedError');
      const out = native.hmac(key.algorithm.hash.name, key._raw, toBase64(bytesOf(data)));
      if (!out) throw new DOMException('unsupported hash ' + key.algorithm.hash.name, 'NotSupportedError');
      return fromBase64(out).buffer;
    },
    async verify(algorithm, key, signature, data) {
      const expected = new Uint8Array(await G.crypto.subtle.sign(algorithm, key, data)), given = bytesOf(signature);
      if (expected.length !== given.length) return false;
      let diff = 0;
      for (let i = 0; i < given.length; i++) diff |= expected[i] ^ given[i];
      return diff === 0;
    }
  })
});

// ---- Console ----
function show(value) {
  if (typeof value === 'string') return value;
  if (value instanceof Error) return value.name + ': ' + value.message;
  if (value === undefined || typeof value === 'function' || typeof value === 'symbol') return String(value);
  try { const json = JSON.stringify(value); return json === undefined ? String(value) : json; } catch (e) { return String(value); }
}
function logAt(level) { return function (...args) { native.log(level, args.map(show).join(' ')); }; }
G.console = Object.freeze({ log: logAt('info'), info: logAt('info'), debug: logAt('debug'), warn: logAt('warn'), error: logAt('error') });

// ---- Timers ----
const timers = new Map();
let nextTimer = 1;
function startTimer(fn, ms, args, repeat, kind) {
  if (typeof fn !== 'function') throw new TypeError(kind + ' needs a function');
  const id = nextTimer++;
  const delay = Math.max(repeat ? 4 : 0, Number(ms) || 0);
  if (!native.timerStart(id, delay / 1000, repeat, kind)) return 0;
  timers.set(id, { fn, args });
  return id;
}
function stopTimer(id) { if (timers.delete(id)) native.timerCancel(id); }
G.setTimeout = function (fn, ms, ...args) { return startTimer(fn, ms, args, false, 'setTimeout'); };
G.setInterval = function (fn, ms, ...args) { return startTimer(fn, ms, args, true, 'setInterval'); };
G.clearTimeout = stopTimer;
G.clearInterval = stopTimer;

// ---- fetch ----
class Headers {
  constructor(init) {
    this._map = new Map();
    if (init === undefined || init === null) return;
    const pairs = init instanceof Headers ? Array.from(init) :
      typeof init[Symbol.iterator] === 'function' ? Array.from(init) : Object.keys(init).map(k => [k, init[k]]);
    for (const [k, v] of pairs) this.append(k, v);
  }
  append(name, value) {
    const n = String(name).toLowerCase(), v = String(value);
    this._map.set(n, this._map.has(n) ? this._map.get(n) + ', ' + v : v);
  }
  set(name, value) { this._map.set(String(name).toLowerCase(), String(value)); }
  get(name) { const v = this._map.get(String(name).toLowerCase()); return v === undefined ? null : v; }
  has(name) { return this._map.has(String(name).toLowerCase()); }
  delete(name) { this._map.delete(String(name).toLowerCase()); }
  forEach(fn, self) { for (const [k, v] of this._map) fn.call(self, v, k, this); }
  keys() { return this._map.keys(); }
  values() { return this._map.values(); }
  entries() { return this._map.entries(); }
  [Symbol.iterator]() { return this._map.entries(); }
}
G.Headers = Headers;
const fetches = new Map();
let nextFetch = 1;
function abortError() { return new DOMException('The operation was aborted.', 'AbortError'); }
function wake(state) {
  while (state.readers.length && (state.chunks.length || state.done || state.error)) {
    const r = state.readers.shift();
    if (state.chunks.length) r.resolve({ done: false, value: state.chunks.shift() });
    else if (state.error) r.reject(state.error);
    else r.resolve({ done: true, value: undefined });
  }
}
class Response {
  constructor(state, meta) {
    this.status = meta.status;
    this.statusText = meta.statusText;
    this.ok = meta.status >= 200 && meta.status < 300;
    this.headers = new Headers(meta.headers);
    this.url = meta.url;
    this.redirected = meta.redirected;
    this.bodyUsed = false;
    const reader = Object.freeze({
      read: () => new Promise((resolve, reject) => { state.readers.push({ resolve, reject }); wake(state); }),
      cancel: () => { native.fetchCancel(state.id); fetches.delete(state.id); state.done = true; wake(state); return Promise.resolve(); },
      releaseLock() {}
    });
    this.body = Object.freeze({ getReader: () => { this.bodyUsed = true; return reader; } });
  }
  async arrayBuffer() {
    const reader = this.body.getReader(), parts = [];
    let length = 0;
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      parts.push(value);
      length += value.length;
    }
    const all = new Uint8Array(length);
    let at = 0;
    for (const p of parts) { all.set(p, at); at += p.length; }
    return all.buffer;
  }
  async text() { return utf8Decode(new Uint8Array(await this.arrayBuffer())); }
  async json() { return JSON.parse(await this.text()); }
}
G.Response = Response;
G.fetch = function (input, init) {
  init = init || {};
  return new Promise((resolve, reject) => {
    const url = String(typeof input === 'object' && input !== null && !(input instanceof URL) && input.url !== undefined ? input.url : input);
    const method = String(init.method || 'GET').toUpperCase();
    const headers = new Headers(init.headers);
    let body = null;
    const b = init.body;
    if (b !== undefined && b !== null) {
      if (b instanceof URLSearchParams) {
        if (!headers.has('content-type')) headers.set('content-type', 'application/x-www-form-urlencoded;charset=UTF-8');
        body = toBase64(utf8Encode(b.toString()));
      } else if (typeof b === 'string') {
        if (!headers.has('content-type')) headers.set('content-type', 'text/plain;charset=UTF-8');
        body = toBase64(utf8Encode(b));
      } else body = toBase64(bytesOf(b));
    }
    const signal = init.signal;
    if (signal && signal.aborted) return reject(abortError());
    const id = nextFetch++;
    const refusal = native.fetchStart(id, url, method, JSON.stringify(Array.from(headers)), body);
    if (refusal) return reject(new TypeError(refusal));
    const state = { id, resolve, reject, chunks: [], readers: [], done: false, error: null, response: false };
    fetches.set(id, state);
    if (signal) signal.addEventListener('abort', () => {
      if (!fetches.has(id)) return;
      native.fetchCancel(id);
      fetches.delete(id);
      state.error = abortError();
      if (!state.response) reject(state.error); else wake(state);
    });
  });
};

// ---- qduo.* ----
const pending = new Map();
const streams = new Map();
const calls = new Map();
let preferences = Object.freeze({});
const errorNames = { '-32001': 'PermissionDenied', '-32002': 'UserCancelled', '-32003': 'TimedOut', '-32004': 'InterfaceClosed',
                     '-32005': 'CallEnded', '-32006': 'LimitExceeded', '-32007': 'NotNow' };
function qduoError(code, message) {
  const e = new Error(message);
  e.name = errorNames[String(code)] || 'QDuoError';
  e.code = code;
  return e;
}
function request(method, params) {
  return new Promise((resolve, reject) => {
    pending.set(native.send(method, JSON.stringify(params), true), { resolve, reject });
  });
}
function notify(method, params) { native.send(method, JSON.stringify(params), false); }
function pick(source, names, into) {
  for (const k of names) if (source && source[k] !== undefined) into[k] = source[k];
  return into;
}
function makeQduo(call) {
  const state = calls.get(call);
  const effect = (method, params) => request(method, Object.assign({ call }, params)).then(() => undefined);
  const stream = (req) => {
    const s = { chunks: [], readers: [], done: false, error: null, text: '' };
    const result = new Promise((resolve, reject) => {
      const id = native.send('ai.stream', JSON.stringify(Object.assign({}, req, { call })), true);
      streams.set(id, s);
      pending.set(id, {
        resolve: (v) => { streams.delete(id); s.done = true; wake(s); resolve(v); },
        reject: (e) => { streams.delete(id); s.error = e; wake(s); reject(e); }
      });
    });
    result.catch(() => {});
    return Object.freeze({
      result,
      [Symbol.asyncIterator]() {
        return { next: () => new Promise((resolve, reject) => { s.readers.push({ resolve, reject }); wake(s); }),
                 return: () => Promise.resolve({ done: true, value: undefined }) };
      }
    });
  };
  return Object.freeze({
    ui: Object.freeze({
      append(text) { state.wrote = true; notify('ui.append', { call, text: String(text) }); },
      set(markdown) { state.wrote = true; notify('ui.set', { call, markdown: String(markdown) }); },
      progress(message, fraction) { notify('ui.progress', pick({ message, fraction }, ['message', 'fraction'], { call })); },
      choose(items, options) {
        const o = options || {};
        return request('ui.choose', pick(o, ['title', 'multiple'], { call, items })).then(v => (o.multiple ? v : v[0]));
      },
      input(options) { return request('ui.input', pick(options, ['title', 'placeholder', 'multiline', 'menus'], { call })); },
      addButton(button) { notify('ui.addButton', pick(button, ['data'], { call, title: button.title, action: button.action })); },
      notify(title, body) { notify('ui.notify', pick({ body }, ['body'], { call, title: String(title) })); }
    }),
    ai: Object.freeze({
      complete(req) { return request('ai.complete', Object.assign({}, req, { call })); },
      stream
    }),
    storage: Object.freeze({
      get(key) { return request('storage.get', { key }).then(v => (v === null ? undefined : v)); },
      set(key, value) { return request('storage.set', { key, value }).then(() => undefined); },
      delete(key) { return request('storage.delete', { key }).then(() => undefined); },
      keys() { return request('storage.keys', {}); }
    }),
    secrets: Object.freeze({ get(id) { return request('secrets.get', { call, id }).then(v => (v === null ? undefined : v)); } }),
    get preferences() { return preferences; },
    copy(text) { return effect('effect.copy', { text: String(text) }); },
    openURL(url, options) { return effect('effect.openURL', pick(options, ['in'], { url: String(url) })); },
    quickLook(path) { return effect('effect.quickLook', { path: String(path) }); },
    revealInFinder(path) { return effect('effect.revealInFinder', { path: String(path) }); },
    speak(text) { return effect('effect.speak', { text: String(text) }); }
  });
}
function ownFunction(table, name) {
  if (table === null || (typeof table !== 'object' && typeof table !== 'function')) return null;
  if (!Object.prototype.hasOwnProperty.call(table, name)) return null;
  return typeof table[name] === 'function' ? table[name] : null;
}
function functionNames(table) {
  if (table === null || (typeof table !== 'object' && typeof table !== 'function')) return [];
  return Object.keys(table).filter(k => typeof table[k] === 'function');
}
function errorInfo(e) {
  if (e instanceof Error) {
    const info = { message: !e.name || e.name === 'Error' ? String(e.message) : e.name + ': ' + e.message };
    if (Number.isInteger(e.code)) info.code = e.code;
    return info;
  }
  return { message: String(e) };
}
function describe(value) { return Array.isArray(value) ? 'an array' : typeof value; }
/** A wrong return value is QDuo's "internal error" (-32603), not the plugin's own error. */
function resultError(message) { const e = new TypeError(message); e.code = -32603; return e; }
let module = { exports: {} };

return Object.freeze({
  module() { module = { exports: {} }; return module; },
  exportsList() {
    const e = module.exports;
    const services = e !== null && typeof e === 'object' ? e.services : undefined;
    return { actions: functionNames(e !== null && typeof e === 'object' ? e.actions : null),
             translators: functionNames(services !== null && typeof services === 'object' ? services.translators : null) };
  },
  setPreferences(json) { preferences = Object.freeze(JSON.parse(json)); },
  run(call, kind, name, inputJSON, dataJSON) {
    const e = module.exports;
    const table = e === null || typeof e !== 'object' ? null
      : kind === 'action' ? e.actions : (e.services !== null && typeof e.services === 'object' ? e.services.translators : null);
    const fn = ownFunction(table, name);
    if (!fn) return false;
    const controller = new G.AbortController();
    calls.set(call, { controller, wrote: false });
    const input = JSON.parse(inputJSON);
    input.signal = controller.signal;
    const qduo = makeQduo(call);
    new Promise(resolve => resolve(kind === 'action' ? fn(input, qduo, dataJSON === '' ? undefined : JSON.parse(dataJSON)) : fn(input, qduo)))
      .then(value => {
        const state = calls.get(call);
        let result;
        if (kind === 'translator') {
          if (typeof value !== 'string') throw resultError('a translator must return a string; it returned ' + describe(value));
          result = { type: 'text', text: value };
        } else if (typeof value === 'string') result = { type: 'text', text: value };
        else if (value === undefined) result = state && state.wrote ? { type: 'keep' } : null;
        else if (value === null) result = null;
        else if (typeof value === 'object' && !Array.isArray(value)) result = value;
        else throw resultError('an action must return a string, a result object, null or undefined; it returned ' + describe(value));
        native.settle(call, true, JSON.stringify(result));
      })
      .catch(error => native.settle(call, false, JSON.stringify(errorInfo(error))));
    return true;
  },
  cancel(call) { const state = calls.get(call); if (state) state.controller.abort(); },
  forget(call) { calls.delete(call); },
  deliver(id, ok, payload) {
    const p = pending.get(id);
    if (!p) return;
    pending.delete(id);
    if (ok) p.resolve(JSON.parse(payload));
    else { const e = JSON.parse(payload); p.reject(qduoError(e.code, e.message)); }
  },
  aiDelta(id, text, reset) {
    const s = streams.get(id);
    if (!s) return;
    s.text = reset ? text : s.text + text;
    s.chunks.push(Object.freeze({ delta: text, text: s.text, restarted: !!reset }));
    wake(s);
  },
  fetchEvent(id, type, payload) {
    const state = fetches.get(id);
    if (!state) return;
    if (type === 'response') {
      state.response = true;
      state.resolve(new Response(state, JSON.parse(payload)));
    } else if (type === 'data') {
      state.chunks.push(fromBase64(payload));
      wake(state);
    } else {
      fetches.delete(id);
      if (payload) {
        state.error = new TypeError(payload);
        if (!state.response) state.reject(state.error);
      } else state.done = true;
      wake(state);
    }
  },
  timerFire(id, repeat) {
    const t = timers.get(id);
    if (!t) return;
    if (!repeat) timers.delete(id);
    t.fn(...t.args);
  },
  dropAll() { timers.clear(); fetches.clear(); }
});
})
"""#

    /// The world of conditions.js: nothing at all. Only removes what JavaScriptCore
    /// itself provides that is not needed.
    static let bare = "delete globalThis.WebAssembly; delete globalThis.console;"
}
