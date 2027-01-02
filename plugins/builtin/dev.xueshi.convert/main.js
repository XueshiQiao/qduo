// QDuo 自带的「换算」插件：数字求和、颜色、表格、cron、单位、时区、日期、数字换写法。全在本机完成。
//
// 试一下：<QDuo> cli plugin run . cron --text "0 9 * * 1"

function isChinese(locale) {
  return String(locale || "").startsWith("zh")
}

function t(locale, zh, en) {
  return isChinese(locale) ? zh : en
}

const two = (n) => String(n).padStart(2, "0")

/** 最多保留几位小数，末尾的 0 去掉。 */
function tidy(number, digits = 2) {
  return String(Number(number.toFixed(digits)))
}

// ---- 一列数字 ----

// 用整数相加，不然 0.1 + 0.2 会多出一串尾数。
function statistics(text, locale) {
  const cells = text.split(/\r?\n/).map((line) => line.trim()).filter(Boolean)
    .map((line) => line.normalize("NFKC").replace(/[¥$€£₩%\s,]/g, ""))
  if (cells.length < 2 || cells.some((cell) => !/^[+-]?(\d+\.?\d*|\.\d+)$/.test(cell))) {
    throw new Error(t(locale, "每行要正好是一个数字", "Every line has to be one number"))
  }
  const decimals = Math.max(...cells.map((cell) => (cell.split(".")[1] || "").length))
  const whole = cells.map((cell) => {
    const [front, back = ""] = cell.replace("+", "").split(".")
    return BigInt((front === "" || front === "-" ? front + "0" : front) + back.padEnd(decimals, "0"))
  })
  const shown = (value) => {
    const digits = (value < 0n ? -value : value).toString().padStart(decimals + 1, "0")
    const front = digits.slice(0, digits.length - decimals).replace(/\B(?=(\d{3})+(?!\d))/g, ",")
    return (value < 0n ? "-" : "") + front + (decimals ? "." + digits.slice(-decimals) : "")
  }
  const sum = whole.reduce((a, b) => a + b, 0n)
  const sorted = [...whole].sort((a, b) => (a < b ? -1 : a > b ? 1 : 0))
  const average = Number(sum) / 10 ** decimals / cells.length
  const rows = [
    [t(locale, "合计", "Sum"), shown(sum)], [t(locale, "平均", "Average"), tidy(average, Math.max(decimals, 2))],
    [t(locale, "最大", "Largest"), shown(sorted[sorted.length - 1])], [t(locale, "最小", "Smallest"), shown(sorted[0])],
    [t(locale, "个数", "Count"), String(cells.length)],
  ]
  return rows.map(([name, value]) => name + t(locale, "：", ": ") + value).join("\n")
}

// ---- 颜色 ----

function readColor(text) {
  const s = text.trim().toLowerCase()
  const hex = /^#?([0-9a-f]{6})([0-9a-f]{2})?$/.exec(s)
  if (hex) {
    const [r, g, b] = [0, 2, 4].map((at) => parseInt(hex[1].slice(at, at + 2), 16))
    return { r, g, b, a: hex[2] ? parseInt(hex[2], 16) / 255 : 1 }
  }
  const call = /^(rgb|hsl)a?\(\s*([\d.]+)(?:deg)?[\s,]+([\d.]+)%?[\s,]+([\d.]+)%?(?:[\s,/]+([\d.]+)(%)?)?\s*\)$/.exec(s)
  if (!call) return null
  const [x, y, z] = [call[2], call[3], call[4]].map(Number)
  const a = call[5] === undefined ? 1 : Number(call[5]) / (call[6] ? 100 : 1)
  if (call[1] === "rgb") return x <= 255 && y <= 255 && z <= 255 ? { r: x, g: y, b: z, a } : null
  const light = z / 100, chroma = (y / 100) * Math.min(light, 1 - light)
  const part = (n) => {
    const k = (n + x / 30) % 12
    return Math.round(255 * (light - chroma * Math.max(-1, Math.min(k - 3, 9 - k, 1))))
  }
  return { r: part(0), g: part(8), b: part(4), a }
}

/** 一条纯色的小图（12×1），面板会把它拉到一整行宽。PNG 自己拼，不用压缩。 */
function swatch(c) {
  const pixel = [c.r, c.g, c.b, c.a * 255].map(Math.round)
  const row = [0].concat(...Array(12).fill(pixel))
  let low = 1, high = 0
  for (const byte of row) { low = (low + byte) % 65521; high = (high + low) % 65521 }
  const big = (n) => [n >>> 24, (n >>> 16) & 255, (n >>> 8) & 255, n & 255]
  const part = (name, data) => {
    const body = [...name].map((letter) => letter.charCodeAt(0)).concat(data)
    let crc = 0xffffffff
    for (const byte of body) {
      crc ^= byte
      for (let i = 0; i < 8; i++) crc = crc & 1 ? (crc >>> 1) ^ 0xedb88320 : crc >>> 1
    }
    return [...big(data.length), ...body, ...big((crc ^ 0xffffffff) >>> 0)]
  }
  const data = [0x78, 1, 1, row.length, 0, 255 - row.length, 255, ...row, high >> 8, high & 255, low >> 8, low & 255]
  const bytes = [137, 80, 78, 71, 13, 10, 26, 10, ...part("IHDR", [...big(12), ...big(1), 8, 6, 0, 0, 0]), ...part("IDAT", data), ...part("IEND", [])]
  return btoa(String.fromCharCode(...bytes))
}

function color(text, locale) {
  const c = readColor(text)
  if (!c) throw new Error(t(locale, "看不懂这个颜色", "This is not a colour I know"))
  const [r, g, b] = [c.r, c.g, c.b].map((v) => v / 255)
  const high = Math.max(r, g, b), low = Math.min(r, g, b), light = (high + low) / 2, span = high - low
  const saturation = span === 0 ? 0 : span / (1 - Math.abs(2 * light - 1))
  const hue = span === 0 ? 0 : high === r ? ((g - b) / span + 6) % 6 : high === g ? (b - r) / span + 2 : (r - g) / span + 4
  const hex = [c.r, c.g, c.b].map((v) => Math.round(v).toString(16).padStart(2, "0")).join("").toUpperCase()
  const isClear = c.a < 1, alpha = tidy(c.a)
  const hsl = `${Math.round(hue * 60)}, ${Math.round(saturation * 100)}%, ${Math.round(light * 100)}%`
  const units = [r, g, b].map((v) => tidy(v, 3))
  const alt = [
    `HEX　#${hex}${isClear ? Math.round(c.a * 255).toString(16).padStart(2, "0").toUpperCase() : ""}`,
    `RGB　${isClear ? "rgba" : "rgb"}(${[c.r, c.g, c.b].map(Math.round).join(", ")}${isClear ? ", " + alpha : ""})`,
    `HSL　${isClear ? "hsla" : "hsl"}(${hsl}${isClear ? ", " + alpha : ""})`,
    `SwiftUI　Color(red: ${units[0]}, green: ${units[1]}, blue: ${units[2]}${isClear ? `, opacity: ${alpha}` : ""})`,
  ].join("\n")
  return { type: "image", data: swatch(c), mime: "image/png", alt }
}

// ---- 表格 ----

function cellsOf(text) {
  const rows = text.replace(/\s+$/, "").split(/\r?\n/).filter((line) => line.trim()).map((line) => line.split("\t").map((cell) => cell.trim()))
  const width = Math.max(...rows.map((row) => row.length))
  return rows.map((row) => row.concat(Array(width - row.length).fill("")))
}

function markdownTable(text) {
  const [head, ...rest] = cellsOf(text).map((row) => row.map((cell) => cell.replace(/\|/g, "\\|")))
  const line = (row) => "| " + row.join(" | ") + " |"
  return [line(head), line(head.map(() => "---")), ...rest.map(line)].join("\n")
}

function csvTable(text) {
  return cellsOf(text).map((row) => row.map((cell) => (/[",\n]/.test(cell) ? '"' + cell.replace(/"/g, '""') + '"' : cell)).join(",")).join("\n")
}

// ---- cron ----

const MONTHS = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
const DAYS = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]
const DAY_WORDS = { zh: ["日", "一", "二", "三", "四", "五", "六"], en: ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"] }

/** 一格：符合的数字；`step`：「每隔几」，只有 * 开头时才有。 */
function cronField(text, low, high, names, first) {
  const value = (word) => {
    const at = names ? names.indexOf(word.toUpperCase()) : -1
    const number = at >= 0 ? at + first : /^\d+$/.test(word) ? Number(word) : NaN
    if (!(number >= low && number <= high)) throw new Error("range")
    return number
  }
  const found = new Set()
  for (const part of text.split(",")) {
    const [range, every] = part.split("/")
    const step = every === undefined ? 1 : Number(every)
    if (!(step >= 1)) throw new Error("step")
    let [from, to] = range === "*" ? [low, high] : range.split("-").map(value)
    if (to === undefined) to = every === undefined ? from : high
    for (let n = from; n <= to; n += step) found.add(n)
  }
  const star = /^\*(?:\/(\d+))?$/.exec(text)
  return { any: text === "*", step: star && star[1] ? Number(star[1]) : 0, values: [...found].sort((a, b) => a - b) }
}

function readCron(text) {
  const parts = text.trim().split(/\s+/)
  if (parts.length !== 5) throw new Error("parts")
  const week = cronField(parts[4], 0, 7, DAYS, 0)
  week.values = [...new Set(week.values.map((d) => d % 7))].sort((a, b) => a - b)
  return { minute: cronField(parts[0], 0, 59), hour: cronField(parts[1], 0, 23), day: cronField(parts[2], 1, 31), month: cronField(parts[3], 1, 12, MONTHS, 1), week }
}

function nextRuns(cron, count, from = new Date()) {
  const runs = [], day = new Date(from.getFullYear(), from.getMonth(), from.getDate())
  for (let i = 0; i < 366 * 5 && runs.length < count; i++, day.setDate(day.getDate() + 1)) {
    if (!cron.month.values.includes(day.getMonth() + 1)) continue
    const byDay = cron.day.values.includes(day.getDate()), byWeek = cron.week.values.includes(day.getDay())
    // 「几号」和「星期几」都写了，符合一个就算：cron 就是这样规定的。
    if (!(cron.day.any ? byWeek : cron.week.any ? byDay : byDay || byWeek)) continue
    for (const hour of cron.hour.values) for (const minute of cron.minute.values) {
      const at = new Date(day.getFullYear(), day.getMonth(), day.getDate(), hour, minute)
      if (at > from && runs.length < count) runs.push(at)
    }
  }
  return runs
}

function cronWords(cron, zh) {
  const { minute, hour, day, month, week } = cron
  const list = (items) => zh ? items.join("、") : items.length > 1 ? items.slice(0, -1).join(", ") + " and " + items[items.length - 1] : items[0]
  let when
  if (minute.any && hour.any) when = zh ? "每分钟" : "every minute"
  else if (minute.step && hour.any) when = zh ? `每 ${minute.step} 分钟` : `every ${minute.step} minutes`
  else if (minute.values.length === 1 && hour.any) when = zh ? `每小时的第 ${minute.values[0]} 分钟` : `at minute ${minute.values[0]} of every hour`
  else if (minute.values.length === 1 && hour.step) when = zh ? `每 ${hour.step} 小时（第 ${minute.values[0]} 分钟）` : `every ${hour.step} hours, at minute ${minute.values[0]}`
  else if (minute.values.length * hour.values.length <= 6) when = (zh ? "" : "at ") + list(hour.values.flatMap((h) => minute.values.map((m) => `${two(h)}:${two(m)}`)))
  else {
    const hours = hour.any ? (zh ? "每小时" : "every hour") : zh ? list(hour.values) + " 点" : "hours " + list(hour.values)
    const minutes = minute.any ? (zh ? "每分钟" : "every minute") : minute.step ? (zh ? `每 ${minute.step} 分钟` : `every ${minute.step} minutes`) : zh ? `第 ${list(minute.values)} 分钟` : "minutes " + list(minute.values)
    when = zh ? `${hours}的${minutes}` : `${minutes} of ${hours}`
  }
  const dayWords = () => zh ? "每月 " + list(day.values.map((d) => d + " 号")) : "on day " + list(day.values) + " of the month"
  const weekWords = () => {
    const names = DAY_WORDS[zh ? "zh" : "en"]
    if (week.values.join() === "1,2,3,4,5") return zh ? "每周一到周五" : "Monday to Friday"
    return zh ? "每周" + list(week.values.map((d) => names[d])) : "every " + list(week.values.map((d) => names[d]))
  }
  let days = day.any && week.any ? "" : day.any ? weekWords() : week.any ? dayWords() : dayWords() + (zh ? "，以及" : " and ") + weekWords()
  if (!days && /^(?:at )?\d\d:/.test(when)) days = zh ? "每天" : "every day"
  const months = month.any ? "" : zh ? list(month.values) + " 月" : "in " + list(month.values.map((m) => MONTHS[m - 1][0] + MONTHS[m - 1].slice(1).toLowerCase()))
  const words = zh ? [months, days.replace(/^每月 /, months ? "" : "每月 "), when] : [when, days, months]
  return words.filter(Boolean).join(" ")
}

function explainCron(text, locale) {
  const zh = isChinese(locale)
  let cron
  try { cron = readCron(text) } catch { throw new Error(t(locale, "这不是一条完整的 cron 表达式", "This is not a complete cron expression")) }
  const words = cronWords(cron, zh)
  const runs = nextRuns(cron, 3).map((at) => `${at.getFullYear()}-${two(at.getMonth() + 1)}-${two(at.getDate())} ${zh ? "周" + DAY_WORDS.zh[at.getDay()] : DAY_WORDS.en[at.getDay()].slice(0, 3)} ${two(at.getHours())}:${two(at.getMinutes())}`)
  return words[0].toUpperCase() + words.slice(1) + "\n\n" + (runs.length ? t(locale, "接下来三次：", "Next three:") + "\n" + runs.join("\n") : t(locale, "以后不会再运行", "It never runs again"))
}

// ---- 单位 ----

// [写法, 换成什么, 怎么算]
const UNITS = [
  [/^(?:miles?|mi|英里)$/i, "km", (v) => v * 1.609344], [/^(?:yards?|yds?|码)$/i, "m", (v) => v * 0.9144],
  [/^(?:feet|foot|ft|英尺)$/i, "m", (v) => v * 0.3048], [/^(?:inch(?:es)?|in|英寸|吋)$/i, "cm", (v) => v * 2.54],
  [/^(?:pounds?|lbs?|磅)$/i, "kg", (v) => v * 0.45359237], [/^(?:ounces?|oz|盎司)$/i, "g", (v) => v * 28.349523125],
  [/^(?:fl\.? ?oz|液体盎司)$/i, "ml", (v) => v * 29.5735295625], [/^(?:gallons?|gal|加仑)$/i, "L", (v) => v * 3.785411784],
  [/^(?:°f|℉|华氏度)$/i, "°C", (v) => (v - 32) / 1.8], [/^mph$/i, "km/h", (v) => v * 1.609344],
  [/^(?:acres?|英亩)$/i, "m²", (v) => v * 4046.8564224], [/^(?:sq\.? ?(?:ft|feet)|ft²|平方英尺)$/i, "m²", (v) => v * 0.09290304],
  [/^(?:km|kilomet(?:er|re)s?|公里|千米)$/i, "mi", (v) => v / 1.609344], [/^(?:m|met(?:er|re)s?|米)$/, "ft", (v) => v / 0.3048],
  [/^(?:cm|厘米)$/i, "in", (v) => v / 2.54], [/^(?:kg|公斤|千克)$/i, "lb", (v) => v / 0.45359237],
  [/^(?:°c|℃|摄氏度)$/i, "°F", (v) => v * 1.8 + 32], [/^(?:km\/h)$/i, "mph", (v) => v / 1.609344],
]

function convertUnits(text, locale) {
  const s = text.normalize("NFKC").trim().replace(/,(?=\d{3})/g, "").replace(/[’′]/g, "'").replace(/[”″]/g, '"')
  const height = /^(\d+)\s*(?:'|ft|feet|foot|英尺)\s*(\d+(?:\.\d+)?)?\s*(?:"|in(?:ch(?:es)?)?|英寸)?$/i.exec(s)
  if (height && (height[2] || /'/.test(s))) {
    const cm = (Number(height[1]) * 12 + Number(height[2] || 0)) * 2.54
    return `${height[1]}′${height[2] || 0}″ = ${tidy(cm, 1)} cm = ${tidy(cm / 100)} m`
  }
  // NFKC 把 ℉ 变成 °F。
  const plain = /^(-?\d+(?:\.\d+)?)\s*(\S.*)$/.exec(s)
  const unit = plain && UNITS.find(([pattern]) => pattern.test(plain[2].trim()))
  if (!unit) throw new Error(t(locale, "不认识这个单位", "I do not know this unit"))
  return `${plain[1]} ${plain[2].trim()} = ${tidy(unit[2](Number(plain[1])))} ${unit[1]}`
}

// ---- 时区 ----

// 和 UTC 差几小时。CST 不在里面：中国和美国中部都这么写。
const ZONES = {
  UTC: 0, GMT: 0, Z: 0, WET: 0, BST: 1, CET: 1, CEST: 2, EET: 2, EEST: 3, MSK: 3, IST: 5.5, SGT: 8, HKT: 8, JST: 9, KST: 9, AEST: 10, AEDT: 11, NZST: 12, NZDT: 13,
  EST: -5, EDT: -4, CDT: -5, MST: -7, MDT: -6, PST: -8, PDT: -7, AKST: -9, HST: -10,
}
// 只写 ET、PT 时，看那一天美国是不是夏令时。
const AMERICAN = { ET: -5, CT: -6, MT: -7, PT: -8 }

function isAmericanSummer(year, month, day) {
  const sunday = (m, nth) => 1 + ((7 - new Date(Date.UTC(year, m - 1, 1)).getUTCDay()) % 7) + (nth - 1) * 7
  const date = month * 100 + day
  return date >= 300 + sunday(3, 2) && date < 1100 + sunday(11, 1)
}

function convertTime(text, locale) {
  const wrong = () => new Error(t(locale, "看不懂这个时间", "I cannot read this time"))
  const m = /^\s*(?:(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})[\sT,]+)?(\d{1,2})(?::(\d{2}))?(?::\d{2})?\s*([ap])?\.?(?:m\.?)?\s*\(?([A-Z]{1,4})?\s*([+-]\d{1,2}(?::?\d{2})?)?\)?\s*$/i.exec(text.normalize("NFKC"))
  if (!m || !(m[7] || m[8])) throw wrong()
  let hour = Number(m[4])
  if (m[6]) hour = (hour % 12) + (m[6].toLowerCase() === "p" ? 12 : 0)
  if (hour > 24 || Number(m[5] || 0) > 59) throw wrong()
  const name = (m[7] || "UTC").toUpperCase()
  const extra = m[8] ? /^([+-])(\d{1,2}):?(\d{2})?$/.exec(m[8]) : null
  const base = (y, mo, d) => name in ZONES ? ZONES[name] : name in AMERICAN ? AMERICAN[name] + (isAmericanSummer(y, mo, d) ? 1 : 0) : NaN
  let [year, month, day] = [Number(m[1]), Number(m[2]), Number(m[3])]
  if (!m[1]) {
    // 没写日期：那个地方的今天。
    const now = new Date(), there = new Date(now.getTime() + (base(now.getFullYear(), now.getMonth() + 1, now.getDate()) || 0) * 3600e3)
    ;[year, month, day] = [there.getUTCFullYear(), there.getUTCMonth() + 1, there.getUTCDate()]
  }
  const offset = base(year, month, day) + (extra ? (extra[1] === "-" ? -1 : 1) * (Number(extra[2]) + Number(extra[3] || 0) / 60) : 0)
  if (Number.isNaN(offset)) throw wrong()
  const at = new Date(Date.UTC(year, month - 1, day, hour, Number(m[5] || 0)) - offset * 3600e3)
  const zh = isChinese(locale)
  if (!m[1]) {
    // 没写日期，就不说是哪一天，只说是不是同一天：「周四 3pm PST」里的周四，这里看不到。
    const days = Math.round((Date.UTC(at.getFullYear(), at.getMonth(), at.getDate()) - Date.UTC(year, month - 1, day)) / 86400e3)
    const other = days > 0 ? t(locale, "（第二天）", " (the next day)") : days < 0 ? t(locale, "（前一天）", " (the day before)") : ""
    return t(locale, "这里的时间：", "Your time: ") + `${two(at.getHours())}:${two(at.getMinutes())}${other}\nUTC: ` + at.toISOString().slice(11, 16)
  }
  const weekday = zh ? "周" + DAY_WORDS.zh[at.getDay()] : DAY_WORDS.en[at.getDay()].slice(0, 3)
  return [
    t(locale, "这里的时间：", "Your time: ") + `${at.getFullYear()}-${two(at.getMonth() + 1)}-${two(at.getDate())} ${weekday} ${two(at.getHours())}:${two(at.getMinutes())}`,
    "UTC: " + at.toISOString().slice(0, 16).replace("T", " "),
  ].join("\n")
}

// ---- 日期 ----

const MONTH_SHORT_NAMES = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
const ENGLISH_MONTH_PATTERN = "Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?"

function validCalendarDate(yearNum, monthNum, dayNum) {
  if (!(yearNum >= 1000 && yearNum <= 2999 && monthNum >= 1 && monthNum <= 12 && dayNum >= 1 && dayNum <= 31)) return false
  const checkDate = new Date(Date.UTC(yearNum, monthNum - 1, dayNum))
  return checkDate.getUTCFullYear() === yearNum && checkDate.getUTCMonth() === monthNum - 1 && checkDate.getUTCDate() === dayNum
}

function monthIndexOfWord(monthWord) {
  const shortKey = monthWord.slice(0, 3).toUpperCase()
  const foundIndex = MONTHS.indexOf(shortKey)
  return foundIndex >= 0 ? foundIndex + 1 : 0
}

function parseDateCandidates(rawText) {
  const cleanText = rawText.normalize("NFKC").trim()
  const ymdMatch = /^([12]\d{3})([-/.])(\d{1,2})\2(\d{1,2})$/.exec(cleanText)
  if (ymdMatch) {
    const [yearNum, monthNum, dayNum] = [Number(ymdMatch[1]), Number(ymdMatch[3]), Number(ymdMatch[4])]
    return validCalendarDate(yearNum, monthNum, dayNum) ? [{ year: yearNum, month: monthNum, day: dayNum }] : null
  }
  const zhMatch = /^([12]\d{3})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*[日号號]$/.exec(cleanText)
  if (zhMatch) {
    const [yearNum, monthNum, dayNum] = [Number(zhMatch[1]), Number(zhMatch[2]), Number(zhMatch[3])]
    return validCalendarDate(yearNum, monthNum, dayNum) ? [{ year: yearNum, month: monthNum, day: dayNum }] : null
  }
  const slashMatch = /^(\d{1,2})([/.-])(\d{1,2})\2([12]\d{3})$/.exec(cleanText)
  if (slashMatch) {
    const [firstNum, secondNum, yearNum] = [Number(slashMatch[1]), Number(slashMatch[3]), Number(slashMatch[4])]
    const mdyValid = validCalendarDate(yearNum, firstNum, secondNum)
    const dmyValid = validCalendarDate(yearNum, secondNum, firstNum)
    if (!mdyValid && !dmyValid) return null
    if (mdyValid && dmyValid && firstNum !== secondNum) {
      return [
        {
          year: yearNum, month: firstNum, day: secondNum,
          labelZh: `按 月/日/年（${firstNum} 月 ${secondNum} 日）`,
          labelEn: `As MM/DD/YYYY (${MONTH_SHORT_NAMES[firstNum - 1]} ${secondNum})`,
        },
        {
          year: yearNum, month: secondNum, day: firstNum,
          labelZh: `按 日/月/年（${secondNum} 月 ${firstNum} 日）`,
          labelEn: `As DD/MM/YYYY (${MONTH_SHORT_NAMES[secondNum - 1]} ${firstNum})`,
        },
      ]
    }
    return mdyValid
      ? [{ year: yearNum, month: firstNum, day: secondNum }]
      : [{ year: yearNum, month: secondNum, day: firstNum }]
  }
  const mdyWordMatch = new RegExp(`^(${ENGLISH_MONTH_PATTERN})\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?(?:,\\s*|\\s+)([12]\\d{3})$`, "i").exec(cleanText)
  if (mdyWordMatch) {
    const [monthNum, dayNum, yearNum] = [monthIndexOfWord(mdyWordMatch[1]), Number(mdyWordMatch[2]), Number(mdyWordMatch[3])]
    return validCalendarDate(yearNum, monthNum, dayNum) ? [{ year: yearNum, month: monthNum, day: dayNum }] : null
  }
  const dmyWordMatch = new RegExp(`^(\\d{1,2})(?:st|nd|rd|th)?\\s+(${ENGLISH_MONTH_PATTERN})\\.?(?:,\\s*|\\s+)([12]\\d{3})$`, "i").exec(cleanText)
  if (dmyWordMatch) {
    const [dayNum, monthNum, yearNum] = [Number(dmyWordMatch[1]), monthIndexOfWord(dmyWordMatch[2]), Number(dmyWordMatch[3])]
    return validCalendarDate(yearNum, monthNum, dayNum) ? [{ year: yearNum, month: monthNum, day: dayNum }] : null
  }
  return null
}

function isoWeekOf(yearNum, monthNum, dayNum) {
  const targetUtc = new Date(Date.UTC(yearNum, monthNum - 1, dayNum))
  const isoWeekday = targetUtc.getUTCDay() || 7
  targetUtc.setUTCDate(targetUtc.getUTCDate() + 4 - isoWeekday)
  const isoYear = targetUtc.getUTCFullYear()
  const yearStart = new Date(Date.UTC(isoYear, 0, 1))
  const weekNumber = Math.ceil(((targetUtc - yearStart) / 86400e3 + 1) / 7)
  return { isoYear, weekNumber }
}

function dayOffsetLabel(dayDiff, locale) {
  if (dayDiff === 0) return t(locale, "今天", "Today")
  if (dayDiff === 1) return t(locale, "1 天后（明天）", "In 1 day (tomorrow)")
  if (dayDiff === -1) return t(locale, "1 天前（昨天）", "1 day ago (yesterday)")
  return dayDiff > 0 ? t(locale, `${dayDiff} 天后`, `In ${dayDiff} days`) : t(locale, `${-dayDiff} 天前`, `${-dayDiff} days ago`)
}

function formatDateCandidate(dateItem, locale, referenceNow) {
  const zhMode = isChinese(locale)
  const targetUtc = Date.UTC(dateItem.year, dateItem.month - 1, dateItem.day)
  const todayUtc = Date.UTC(referenceNow.getFullYear(), referenceNow.getMonth(), referenceNow.getDate())
  const dayDiff = Math.round((targetUtc - todayUtc) / 86400e3)
  const dayIndex = new Date(targetUtc).getUTCDay()
  const weekdayLabel = zhMode ? "星期" + DAY_WORDS.zh[dayIndex] : DAY_WORDS.en[dayIndex]
  const offsetLabel = dayOffsetLabel(dayDiff, locale)
  const { isoYear, weekNumber } = isoWeekOf(dateItem.year, dateItem.month, dateItem.day)
  const weekLabel = isoYear === dateItem.year
    ? t(locale, `第 ${weekNumber} 周`, `Week ${weekNumber}`)
    : t(locale, `${isoYear} 年第 ${weekNumber} 周`, `Week ${weekNumber} of ${isoYear}`)
  const outputLines = []
  if (dateItem.labelZh) outputLines.push(zhMode ? dateItem.labelZh + "：" : dateItem.labelEn + ":")
  outputLines.push(`${weekdayLabel} · ${offsetLabel} · ${weekLabel}`)
  outputLines.push(`${dateItem.year}-${two(dateItem.month)}-${two(dateItem.day)}`)
  outputLines.push(`${dateItem.year}年${dateItem.month}月${dateItem.day}日`)
  outputLines.push(`${MONTH_SHORT_NAMES[dateItem.month - 1]} ${dateItem.day}, ${dateItem.year}`)
  return outputLines.join("\n")
}

function convertDate(rawText, locale, referenceNow = new Date()) {
  const candidates = parseDateCandidates(rawText)
  if (!candidates) throw new Error(t(locale, "看不懂这个日期", "This is not a valid date"))
  return candidates.map((dateItem) => formatDateCandidate(dateItem, locale, referenceNow)).join("\n\n")
}

// ---- 数字换写法 ----

const UPPER_DIGITS = "零壹贰叁肆伍陆柒捌玖"
const UPPER_UNITS = ["", "拾", "佰", "仟"]

function groupWithCommas(digitText) {
  return digitText.replace(/\B(?=(\d{3})+(?!\d))/g, ",")
}

function readFourUpper(fourText) {
  const paddedText = fourText.padStart(4, "0")
  let builtText = ""
  let needZero = false
  for (let idx = 0; idx < 4; idx++) {
    const digitVal = Number(paddedText[idx])
    if (digitVal === 0) {
      if (builtText) needZero = true
    } else {
      if (needZero) {
        builtText += "零"
        needZero = false
      }
      builtText += UPPER_DIGITS[digitVal] + UPPER_UNITS[3 - idx]
    }
  }
  return builtText
}

function readEightUpper(eightText) {
  const paddedText = eightText.padStart(8, "0")
  const wanText = paddedText.slice(0, 4)
  const lowText = paddedText.slice(4)
  const wanUpper = readFourUpper(wanText)
  const lowUpper = readFourUpper(lowText)
  if (!wanUpper) return lowUpper
  if (!lowUpper) return wanUpper + "万"
  return wanUpper + "万" + (lowText.startsWith("0") ? "零" : "") + lowUpper
}

function chineseUpperInteger(intDigits) {
  if (/^0+$/.test(intDigits)) return ""
  if (intDigits.length <= 8) return readEightUpper(intDigits)
  const splitPos = intDigits.length - 8
  const yiText = intDigits.slice(0, splitPos)
  const lowText = intDigits.slice(splitPos)
  const yiUpper = readEightUpper(yiText)
  const lowUpper = readEightUpper(lowText)
  if (!lowUpper) return yiUpper + "亿"
  return yiUpper + "亿" + (lowText.startsWith("0") ? "零" : "") + lowUpper
}

function formatChineseCurrency(isNegative, intDigits, fracDigits) {
  const trimmedFrac = fracDigits.replace(/0+$/, "")
  const wasRounded = trimmedFrac.length > 2
  const paddedFrac = (fracDigits + "000").slice(0, 3)
  let totalCents = BigInt(intDigits) * 100n + BigInt(paddedFrac.slice(0, 2))
  if (Number(paddedFrac[2]) >= 5) totalCents += 1n
  const roundedInt = (totalCents / 100n).toString()
  if (roundedInt.length > 16) return null
  const jiaoDigit = Number((totalCents % 100n) / 10n)
  const fenDigit = Number(totalCents % 10n)
  if (totalCents === 0n) return { text: "零元整", rounded: wasRounded }
  const signPrefix = isNegative ? "负" : ""
  const intUpper = chineseUpperInteger(roundedInt)
  let resultText = ""
  if (jiaoDigit === 0 && fenDigit === 0) {
    resultText = `${signPrefix}${intUpper}元整`
  } else if (jiaoDigit > 0 && fenDigit === 0) {
    resultText = `${signPrefix}${intUpper ? intUpper + "元" : ""}${UPPER_DIGITS[jiaoDigit]}角整`
  } else if (jiaoDigit === 0 && fenDigit > 0) {
    resultText = `${signPrefix}${intUpper ? intUpper + "元零" : ""}${UPPER_DIGITS[fenDigit]}分`
  } else {
    resultText = `${signPrefix}${intUpper ? intUpper + "元" : ""}${UPPER_DIGITS[jiaoDigit]}角${UPPER_DIGITS[fenDigit]}分`
  }
  return { text: resultText, rounded: wasRounded }
}

function readEightPlain(eightText) {
  const paddedText = eightText.padStart(8, "0")
  const wanText = paddedText.slice(0, 4)
  const lowText = paddedText.slice(4)
  const wanNum = wanText.replace(/^0+/, "")
  const lowNum = lowText.replace(/^0+/, "")
  if (!wanNum) return lowNum
  if (!lowNum) return wanNum + "万"
  return wanNum + "万" + (lowText.startsWith("0") ? "零" : "") + lowNum
}

function exactSegmentedWanYi(isNegative, intDigits, fracDigits) {
  let builtText = ""
  if (intDigits.length <= 8) {
    builtText = readEightPlain(intDigits)
  } else {
    const splitPos = intDigits.length - 8
    const yiText = intDigits.slice(0, splitPos)
    const lowText = intDigits.slice(splitPos)
    const yiPlain = readEightPlain(yiText)
    const lowPlain = readEightPlain(lowText)
    builtText = !lowPlain ? yiPlain + "亿" : yiPlain + "亿" + (lowText.startsWith("0") ? "零" : "") + lowPlain
  }
  const cleanFrac = fracDigits.replace(/0+$/, "")
  const lowFour = intDigits.slice(-4)
  if (cleanFrac) {
    if (/^0+$/.test(lowFour)) return null
    builtText += "." + cleanFrac
  }
  return (isNegative ? "-" : "") + builtText
}

function formatWanYiReading(isNegative, intDigits, fracDigits, locale) {
  let shiftDigits = 0
  let unitLabel = ""
  if (intDigits.length >= 13) {
    shiftDigits = 12
    unitLabel = "万亿"
  } else if (intDigits.length >= 9) {
    shiftDigits = 8
    unitLabel = "亿"
  } else if (intDigits.length >= 5) {
    shiftDigits = 4
    unitLabel = "万"
  } else {
    return (isNegative ? "-" : "") + groupWithCommas(intDigits) + (fracDigits ? "." + fracDigits : "")
  }
  const scaledInt = intDigits.slice(0, intDigits.length - shiftDigits)
  const scaledFrac = (intDigits.slice(intDigits.length - shiftDigits) + fracDigits).replace(/0+$/, "")
  const signPrefix = isNegative ? "-" : ""
  if (scaledFrac.length <= 2) {
    return `${signPrefix}${groupWithCommas(scaledInt)}${scaledFrac ? "." + scaledFrac : ""} ${unitLabel}`
  }
  const hundredths = BigInt(scaledInt) * 100n + BigInt(scaledFrac.slice(0, 2)) + (Number(scaledFrac[2]) >= 5 ? 1n : 0n)
  const approxInt = (hundredths / 100n).toString()
  const approxFrac = (hundredths % 100n).toString().padStart(2, "0").replace(/0+$/, "")
  const approxText = `${signPrefix}${groupWithCommas(approxInt)}${approxFrac ? "." + approxFrac : ""} ${unitLabel}`
  const exactPart = exactSegmentedWanYi(isNegative, intDigits, fracDigits)
    || `${signPrefix}${groupWithCommas(scaledInt)}.${scaledFrac} ${unitLabel}`
  return isChinese(locale) ? `约 ${approxText}（${exactPart}）` : `≈ ${approxText} (${exactPart})`
}

function convertNumber(rawText, locale) {
  const cleanText = rawText.normalize("NFKC").trim().replace(/,/g, "")
  const numMatch = /^(-)?(\d+)(?:\.(\d+))?$/.exec(cleanText)
  if (!numMatch) throw new Error(t(locale, "这不是一个有效的数字", "This is not a valid number"))
  const isNegative = Boolean(numMatch[1])
  const intDigits = numMatch[2].replace(/^0+(?=\d)/, "")
  const fracDigits = numMatch[3] || ""
  const commaText = (isNegative ? "-" : "") + groupWithCommas(intDigits) + (fracDigits ? "." + fracDigits : "")
  const wanYiText = formatWanYiReading(isNegative, intDigits, fracDigits, locale)
  const currencyResult = formatChineseCurrency(isNegative, intDigits, fracDigits)
  const outputRows = [
    [t(locale, "千分位", "Commas"), commaText],
    [t(locale, "按万/亿", "Wan / Yi"), wanYiText],
  ]
  if (currencyResult) {
    const roundedNote = currencyResult.rounded ? t(locale, "（四舍五入到分）", " (rounded to fen)") : ""
    outputRows.push([t(locale, "大写金额", "Chinese RMB"), currencyResult.text + roundedNote])
  }
  return outputRows.map(([labelText, valueText]) => labelText + t(locale, "：", ": ") + valueText).join("\n")
}

/** @type {import("./qduo").Plugin} */
module.exports = {
  actions: {
    sum: async (input) => statistics(input.text, input.locale),
    color: async (input) => color(input.text, input.locale),
    tableMarkdown: async (input) => markdownTable(input.text),
    tableCSV: async (input) => csvTable(input.text),
    cron: async (input) => explainCron(input.text, input.locale),
    units: async (input) => convertUnits(input.text, input.locale),
    timezone: async (input) => convertTime(input.text, input.locale),
    date: async (input) => convertDate(input.text, input.locale),
    number: async (input) => convertNumber(input.text, input.locale),
  },
}
