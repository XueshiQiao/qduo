// 选中的是不是 Base64：光看字符不够，很多普通单词也只有字母。
// 真的解开，得到的是正常的文字才算。
const ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

module.exports = {
  isBase64(sel) {
    if (sel.length > 20000) return false
    const trimmed = sel.text.trim()
    if (/[ \t]/.test(trimmed)) return false
    const s = trimmed.replace(/\s+/g, "").replace(/-/g, "+").replace(/_/g, "/")
    if (!/^[A-Za-z0-9+/]+={0,2}$/.test(s)) return false
    const body = s.replace(/=+$/, "")
    // 短的要有「=」结尾才算，不然太容易碰巧。
    if (body.length % 4 === 1 || body.length < (s.length > body.length ? 6 : 12)) return false
    let escaped = "", buffer = 0, bits = 0
    for (const c of body) {
      buffer = (buffer << 6) | ALPHABET.indexOf(c)
      bits += 6
      if (bits >= 8) {
        bits -= 8
        const byte = (buffer >> bits) & 0xff
        buffer &= (1 << bits) - 1
        if (byte === 127 || (byte < 32 && byte !== 9 && byte !== 10 && byte !== 13)) return false
        escaped += "%" + byte.toString(16).padStart(2, "0")
      }
    }
    try {
      return decodeURIComponent(escaped).length > 0
    } catch {
      return false    // 不是 UTF-8：图片、加密过的内容，或者碰巧像 Base64 的单词
    }
  },
}
