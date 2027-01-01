// QDuo 自带的「解码」插件：把编码过的内容变成看得懂的文字。全在本机完成。
//
// 试一下：<QDuo> cli plugin run . base64 --text "5L2g5aW977yMUUR1bw=="

const ENTITIES = {
  amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " ", hellip: "…", mdash: "—", ndash: "–",
  lsquo: "‘", rsquo: "’", ldquo: "“", rdquo: "”", copy: "©",
}

function t(locale, zh, en) {
  return String(locale || "").startsWith("zh") ? zh : en
}

function fromBase64(text) {
  const plain = text.replace(/\s+/g, "").replace(/-/g, "+").replace(/_/g, "/").replace(/=+$/, "")
  let escaped = ""
  for (const c of atob(plain + "=".repeat((4 - (plain.length % 4)) % 4))) {
    escaped += "%" + c.charCodeAt(0).toString(16).padStart(2, "0")
  }
  return decodeURIComponent(escaped)    // 不是 UTF-8 时会报错
}

function toBase64(text) {
  let binary = ""
  for (const byte of new TextEncoder().encode(text)) binary += String.fromCharCode(byte)
  return btoa(binary)
}

function code(number) {
  return number > 0 && number <= 0x10ffff ? String.fromCodePoint(number) : ""
}

function dates(text, locale) {
  const number = Number(text.trim())
  const date = new Date(text.trim().length > 10 ? number : number * 1000)
  const two = (n) => String(n).padStart(2, "0")
  const local = `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())} `
    + `${two(date.getHours())}:${two(date.getMinutes())}:${two(date.getSeconds())}`
  return `${local}${t(locale, "（本地时间）", " (local time)")}\n${date.toISOString()}`
}

/** @type {import("./qduo").Plugin} */
module.exports = {
  actions: {
    base64: async (input) => {
      try {
        return fromBase64(input.text)
      } catch {
        throw new Error(t(input.locale, "这段 Base64 解开以后不是文字", "This does not decode to text"))
      }
    },
    jwt: async (input) => {
      const [header, payload] = input.text.trim().replace(/^Bearer\s+/, "").split(".")
      try {
        const whole = `{"header":${fromBase64(header)},"payload":${fromBase64(payload)}}`
        const value = JSON.parse(whole)
        // 太长的数字经过 JSON.parse 会变，这时原样给出。
        return /\d{16,}/.test(whole) ? whole : JSON.stringify(value, null, 2)
      } catch {
        throw new Error(t(input.locale, "这不是一个完整的 JWT", "This is not a complete JWT"))
      }
    },
    html: async (input) => input.text.replace(/&(?:#(\d{1,7})|#[xX]([0-9a-fA-F]{1,6})|([a-zA-Z]+));/g, (whole, decimal, hex, name) =>
      decimal ? code(parseInt(decimal, 10)) : hex ? code(parseInt(hex, 16)) : name in ENTITIES ? ENTITIES[name] : whole),
    unicode: async (input) => input.text.replace(/\\u\{([0-9a-fA-F]{1,6})\}|\\u([0-9a-fA-F]{4})/g, (_, long, short) =>
      long ? code(parseInt(long, 16)) : String.fromCharCode(parseInt(short, 16))),
    timestamp: async (input) => dates(input.text, input.locale),
    encodeBase64: async (input) => toBase64(input.text),
  },
}
