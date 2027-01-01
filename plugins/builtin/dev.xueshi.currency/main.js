// QDuo 自带的「汇率」插件。只把币种（比如 USD）发给 open.er-api.com，金额和选中的文字都不发。
// 汇率每天更新一次，和银行实际成交价会差一点。
//
// 试一下：<QDuo> cli plugin run . currency --text '$2,399'

const SIGNS = [
  [/^(?:US\$|USD|美元|美金|dollars?)$/i, "USD"], [/^(?:HK\$|HKD|港币|港元)$/i, "HKD"], [/^(?:NT\$|TWD|新台币|台币)$/i, "TWD"],
  [/^(?:S\$|SGD|新加坡元|新币)$/i, "SGD"], [/^(?:A\$|AUD|澳元)$/i, "AUD"], [/^(?:C\$|CAD|加元)$/i, "CAD"], [/^\$$/, "USD"],
  [/^(?:€|EUR|欧元|euros?)$/i, "EUR"], [/^(?:£|GBP|英镑)$/i, "GBP"], [/^(?:JPY|日元|日圆|円|yen)$/i, "JPY"], [/^(?:₩|KRW|韩元|韩币)$/i, "KRW"],
  [/^(?:CNY|RMB|人民币|元)$/i, "CNY"], [/^(?:CHF|瑞士法郎)$/i, "CHF"], [/^(?:₹|INR|印度卢比)$/i, "INR"], [/^(?:THB|฿|泰铢)$/i, "THB"],
]
const SIZES = { 百: 1e2, 千: 1e3, 万: 1e4, 百万: 1e6, 千万: 1e7, 亿: 1e8, k: 1e3, m: 1e6, million: 1e6, b: 1e9, bn: 1e9, billion: 1e9 }

function t(locale, zh, en) {
  return String(locale || "").startsWith("zh") ? zh : en
}

function read(text) {
  const s = text.normalize("NFKC").trim()
  const m = /^(?:([^\d\s.,+-][^\d.,+-]*?)\s*)?(\d[\d,]*(?:\.\d+)?)\s*(百万|千万|[百千万亿]|million|billion|bn|[kmb](?![a-z]))?\s*([^\d\s.,]+)?$/i.exec(s)
  if (!m) return null
  const word = (m[1] || m[4] || "").trim()
  const found = SIGNS.find(([pattern]) => pattern.test(word))
  return found && { amount: Number(m[2].replace(/,/g, "")) * (m[3] ? SIZES[m[3].toLowerCase()] : 1), code: found[1] }
}

/** 选了目标货币就只换成它；「自动」时先列用户自己的货币，再列几种常用的。 */
function targets(locale, preferred, from) {
  if (preferred && preferred !== "auto" && preferred !== from) return [preferred]
  const own = { "zh-Hans": "CNY", "zh-Hant": "TWD", ja: "JPY", ko: "KRW", en: "USD", de: "EUR", fr: "EUR", es: "EUR", it: "EUR" }
  const first = own[String(locale)] || own[String(locale).split("-")[0]] || (String(locale).startsWith("zh") ? "CNY" : "USD")
  return [...new Set([first, "CNY", "USD", "EUR", "JPY", "GBP"])].filter((code) => code !== from).slice(0, 4)
}

/** @type {import("./qduo").Plugin} */
module.exports = {
  actions: {
    currency: async (input) => {
      const money = read(input.text)
      if (!money) throw new Error(t(input.locale, "没看出是哪种货币", "I cannot tell the currency"))
      const response = await fetch("https://open.er-api.com/v6/latest/" + money.code)
      const body = response.ok ? await response.json() : {}
      if (body.result !== "success") throw new Error(t(input.locale, "现在查不到汇率，稍后再试", "No rates right now, try again later"))
      const shown = (value, code) => value.toFixed(["JPY", "KRW"].includes(code) ? 0 : 2).replace(/\B(?=(\d{3})+(?!\d))/g, ",") + " " + code
      const lines = targets(input.locale, (input.preferences || {}).target, money.code).filter((code) => body.rates[code])
        .map((code) => "≈ " + shown(money.amount * body.rates[code], code))
      const day = new Date(body.time_last_update_unix * 1000).toISOString().slice(0, 10)
      return [shown(money.amount, money.code), ...lines, "", t(input.locale, `汇率日期：${day}`, `Rates of ${day}`)].join("\n")
    },
  },
}
