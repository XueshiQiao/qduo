// QDuo 自带的「提取」插件：从选中的一堆文字里，把路径、网址或 JSON 单独拿出来。
// 找到几个就每行一个。
//
// 路径和网址由 QDuo 先找好再交过来（input.paths、input.links）：插件在沙盒里，
// 读不到文件，也就不知道一个路径到哪里结束、存不存在。
//
// 试一下：<QDuo> cli plugin run . json --text '返回 {"a":1} 这样的'

// 终端里的框线。
const BORDER = /^[\s│┃║▏▕|╎┆┊]+|[\s│┃║▏▕|╎┆┊]+$/g

function t(locale, zh, en) {
  return String(locale || "").startsWith("zh") ? zh : en
}

function withoutBorders(text) {
  return text.split(/\r?\n/).map((line) => line.replace(BORDER, "")).join("\n")
}

// 磁盘上一个都没有时（比如是另一台电脑上的路径），按空格、引号和中文标点截出来。
function guessedPaths(text) {
  const found = []
  const pattern = /(?:^|[^A-Za-z0-9/._~-])((?:~\/|\/[^\s/]+\/|file:\/\/\/)(?:\\ |[^\s"'`<>|()\[\]{}，。；：、！？（）「」『』《》“”‘’│┃║])+)/gm
  for (const match of withoutBorders(text).matchAll(pattern)) {
    // 末尾的标点和行号（main.swift:12:5）不是路径的一部分。
    const path = match[1].replace(/\\ /g, " ").replace(/(?::\d+){1,2}:?$/, "").replace(/[.,;:!?]+$/, "")
    if (!found.includes(path)) found.push(path)
  }
  return found
}

// 从 start 处的括号找到和它配对的那个；字符串里的括号不算。
function closing(text, start) {
  let depth = 0
  for (let i = start; i < text.length; i++) {
    const c = text[i]
    if (c === '"') {
      for (i++; i < text.length && text[i] !== '"'; i++) if (text[i] === "\\") i++
    } else if (c === "{" || c === "[") {
      depth++
    } else if (c === "}" || c === "]") {
      if (--depth === 0) return i
    }
  }
  return -1
}

// 「[1]」这种脚注也能当成 JSON 解析，不算。
function isWorthIt(value) {
  if (Array.isArray(value)) return value.length > 3 || value.some((x) => x !== null && typeof x !== "number")
  return value !== null && typeof value === "object" && Object.keys(value).length > 0
}

// 只动空白，不经过 JSON.parse 再写出来：那样 19 位的编号会变，键的顺序也可能变。
function pretty(source) {
  let out = "", depth = 0
  const newLine = () => "\n" + "  ".repeat(depth)
  for (let i = 0; i < source.length; i++) {
    const c = source[i]
    if (/\s/.test(c)) continue
    if (c === '"') {
      const from = i
      for (i++; source[i] !== '"'; i++) if (source[i] === "\\") i++
      out += source.slice(from, i + 1)
    } else if (c === "{" || c === "[") {
      const next = source.slice(i + 1).search(/\S/) + i + 1
      if (source[next] === "}" || source[next] === "]") { out += c + source[next]; i = next; continue }
      depth++
      out += c + newLine()
    } else if (c === "}" || c === "]") {
      depth--
      out += newLine() + c
    } else {
      out += c === "," ? "," + newLine() : c === ":" ? ": " : c
    }
  }
  return out
}

function findJSON(raw) {
  const text = withoutBorders(raw)
  const found = []
  let tries = 0
  for (let i = 0; i < text.length && tries < 500; i++) {
    if (text[i] !== "{" && text[i] !== "[") continue
    tries++
    const end = closing(text, i)
    if (end < 0) continue
    const part = text.slice(i, end + 1)
    try {
      if (!isWorthIt(JSON.parse(part))) continue
    } catch { continue }
    found.push(pretty(part))
    i = end
  }
  return found
}

function result(found, locale, zh, en) {
  if (found.length === 0) throw new Error(t(locale, zh, en))
  return found
}

/** @type {import("./qduo").Plugin} */
module.exports = {
  actions: {
    path: async (input) => {
      const known = input.paths || []
      return result(known.length ? known : guessedPaths(input.text), input.locale,
        "这段文字里没有找到路径", "There is no path in this text").join("\n")
    },
    url: async (input) => result((input.links && input.links.inText) || [], input.locale,
      "这段文字里没有找到网址", "There is no web address in this text").join("\n"),
    json: async (input) => result(findJSON(input.text), input.locale,
      "这段文字里没有找到 JSON", "There is no JSON in this text").join("\n\n"),
  },
}
