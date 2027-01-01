// 圆环上什么时候显示「计算」：选中的文字看起来像一个算式时才显示。
const NAMES = /\b(sqrt|cbrt|abs|asin|acos|atan|sin|cos|tan|ln|log2|log10|log|exp|floor|ceil|round|min|max|pow|pi)\b/gi

module.exports = {
  looksLikeMath(sel) {
    if (sel.length > 500) return false
    let s = sel.text.normalize("NFKC").replace(/[¥$€£₹₩]/g, "").replace(/(\d)_(?=\d{3})/g, "$1").trim()
    const hadFunction = NAMES.test(s)
    NAMES.lastIndex = 0
    s = s.replace(NAMES, " ").replace(/(?<![a-z])e(?![a-z])/gi, " ")
    // 只能剩下数字、运算符、括号、空格、等号
    if (!/^[\s\d.,+\-*/×÷^%!√−–—()=?π·✕]+$/.test(s)) return false
    if (!/\d|π/.test(s)) return false
    // 日期（2026-12-23、2026/12/23）不算
    if (/^\d{4}[-/.]\d{1,2}[-/.]\d{1,2}$/.test(s)) return false
    // 电话号码（138-1234-5678、+86 138 1234 5678）不算：几组数字只用「-」或空格隔开
    if (/^\+?\d{1,4}([\s-]\d{2,5}){2,}$/.test(s)) return false
    // 至少要有一个运算：函数、√、!、%，或者两个数之间有运算符
    return hadFunction || /[√!%π]/.test(s) || /[\d)]\s*[+\-*/×÷^−–—·✕]\s*[\d(.√π-]/.test(s)
  },
}
