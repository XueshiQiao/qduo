// QDuo 自带的计算器插件：把选中的算式算出来，结果显示在面板里。
// 不用 eval，自己解析算式，所以选中的文字不会被当成代码运行。
//
// 支持：+ - * / ^（或 **）、% 取余、50% 百分数、n! 阶乘、括号、√2、2π 这种省略乘号的写法，
//       × ÷ − 和全角字符，千分位逗号（1,234.5），末尾的「=」「=?」。
// 函数：sqrt cbrt abs sin cos tan asin acos atan ln log log2 log10 exp floor ceil round min max pow
// 常数：pi π e
//
// 试一下：<QDuo> cli plugin run . calculate --text "(1+2)*3^2 - 10%"

const FUNCTIONS = {
  sqrt: [1, Math.sqrt], cbrt: [1, Math.cbrt], abs: [1, Math.abs],
  sin: [1, Math.sin], cos: [1, Math.cos], tan: [1, Math.tan],
  asin: [1, Math.asin], acos: [1, Math.acos], atan: [1, Math.atan],
  ln: [1, Math.log], log: [[1, 2], (x, b) => (b === undefined ? Math.log10(x) : Math.log(x) / Math.log(b))],
  log2: [1, Math.log2], log10: [1, Math.log10], exp: [1, Math.exp],
  floor: [1, Math.floor], ceil: [1, Math.ceil], round: [1, Math.round],
  min: [[1, Infinity], Math.min], max: [[1, Infinity], Math.max], pow: [2, Math.pow],
}
const CONSTANTS = { pi: Math.PI, "π": Math.PI, e: Math.E }

class CalcError extends Error {}

function t(locale, zh, en) {
  return String(locale || "").startsWith("zh") ? zh : en
}

// 把各种写法统一成解析器认识的 ASCII 写法。
function normalize(text) {
  let s = text.normalize("NFKC")                 // 全角数字、（）、＋ 等变成半角
  s = s.replace(/[¥$€£₹₩]/g, "")                 // 「¥399 + ¥58」按数字算
  s = s.replace(/(\d)_(?=\d{3})/g, "$1")          // 1_000_000
  s = s.replace(/[×✕✖·⋅]/g, "*").replace(/÷/g, "/").replace(/[−–—]/g, "-")
  s = s.replace(/\*\*/g, "^")
  s = s.replace(/\s+/g, " ").trim()
  s = s.replace(/\s*=\s*\??\s*$/, "")            // 去掉末尾的「=」或「=?」
  // 千分位逗号：只在没有函数调用（不会用逗号分隔参数）时去掉
  if (!/[a-z]\s*\(/i.test(s)) s = s.replace(/(\d),(?=\d{3}(?!\d))/g, "$1")
  return s
}

function tokenize(s, locale) {
  const tokens = []
  let i = 0
  while (i < s.length) {
    const c = s[i]
    if (c === " ") { i++; continue }
    const num = /^(\d+\.?\d*|\.\d+)(e[+-]?\d+)?/i.exec(s.slice(i))
    if (num) { tokens.push({ type: "num", value: parseFloat(num[0]) }); i += num[0].length; continue }
    const id = /^([a-z][a-z0-9]*|π)/i.exec(s.slice(i))
    if (id) { tokens.push({ type: "id", value: id[0].toLowerCase() }); i += id[0].length; continue }
    if ("+-*/^%()!,√".includes(c)) { tokens.push({ type: "op", value: c }); i++; continue }
    throw new CalcError(t(locale, `看不懂的字符「${c}」`, `Unexpected character "${c}"`))
  }
  return tokens
}

function parse(tokens, locale) {
  let pos = 0
  const peek = () => tokens[pos]
  const isOp = (v) => peek() && peek().type === "op" && peek().value === v
  const expect = (v) => {
    if (!isOp(v)) throw new CalcError(t(locale, `这里缺一个「${v}」`, `Expected "${v}"`))
    pos++
  }

  // expr := term (('+' | '-') term)*
  function expr() {
    let v = term()
    while (isOp("+") || isOp("-")) {
      const op = tokens[pos++].value
      const r = term()
      v = op === "+" ? v + r : v - r
    }
    return v
  }

  // term := unary (('*' | '/' | '%') unary | 省略乘号的 unary)*
  function term() {
    let v = unary()
    for (;;) {
      if (isOp("*")) { pos++; v *= unary() }
      else if (isOp("/")) {
        pos++
        const r = unary()
        if (r === 0) throw new CalcError(t(locale, "不能除以 0", "Division by zero"))
        v /= r
      } else if (isOp("%")) {
        pos++
        const r = unary()
        if (r === 0) throw new CalcError(t(locale, "不能对 0 取余", "Modulo by zero"))
        v %= r
      } else if (peek() && (peek().type === "id" || isOp("(") || isOp("√"))) {
        v *= unary()                               // 2π、2(3+4)、(1+2)(3+4)、2√2
      } else return v
    }
  }

  // unary := ('+' | '-' | '√') unary | power      （所以 -2^2 = -4）
  function unary() {
    if (isOp("-")) { pos++; return -unary() }
    if (isOp("+")) { pos++; return unary() }
    if (isOp("√")) { pos++; return Math.sqrt(unary()) }
    return power()
  }

  // power := postfix ('^' unary)?                  （右结合：2^3^2 = 2^9）
  function power() {
    const base = postfix()
    if (isOp("^")) { pos++; return Math.pow(base, unary()) }
    return base
  }

  // postfix := primary ('!' | 百分号)*
  // 「%」后面跟着数字、括号、函数名时是取余，交给 term；否则是百分号。
  function postfix() {
    let v = primary()
    for (;;) {
      if (isOp("!")) { pos++; v = factorial(v) }
      else if (isOp("%")) {
        const next = tokens[pos + 1]
        const startsOperand = next && (next.type === "num" || next.type === "id" ||
          (next.type === "op" && (next.value === "(" || next.value === "√")))
        if (startsOperand) return v
        pos++
        v /= 100
      } else return v
    }
  }

  function primary() {
    const tok = peek()
    if (!tok) throw new CalcError(t(locale, "算式不完整", "The expression is incomplete"))
    if (tok.type === "num") { pos++; return tok.value }
    if (isOp("(")) { pos++; const v = expr(); expect(")"); return v }
    if (tok.type === "id") {
      pos++
      if (tok.value in FUNCTIONS) {
        const [arity, fn] = FUNCTIONS[tok.value]
        const [lo, hi] = Array.isArray(arity) ? arity : [arity, arity]
        const args = []
        if (isOp("(")) {
          pos++
          args.push(expr())
          while (isOp(",")) { pos++; args.push(expr()) }
          expect(")")
        } else {
          args.push(unary())                       // sqrt 2、sin pi 这种不带括号的写法
        }
        if (args.length < lo || args.length > hi) {
          throw new CalcError(t(locale, `${tok.value} 的参数个数不对`, `Wrong number of arguments for ${tok.value}`))
        }
        return fn(...args)
      }
      if (tok.value in CONSTANTS) return CONSTANTS[tok.value]
      throw new CalcError(t(locale, `不认识「${tok.value}」`, `Unknown name "${tok.value}"`))
    }
    throw new CalcError(t(locale, `这里不应该出现「${tok.value}」`, `Unexpected "${tok.value}"`))
  }

  function factorial(n) {
    if (!Number.isInteger(n) || n < 0) throw new CalcError(t(locale, "阶乘只能算非负整数", "Factorial needs a non-negative integer"))
    if (n > 170) return Infinity
    let r = 1
    for (let k = 2; k <= n; k++) r *= k
    return r
  }

  if (tokens.length === 0) throw new CalcError(t(locale, "没有选中算式", "No expression selected"))
  const value = expr()
  if (pos < tokens.length) {
    throw new CalcError(t(locale, `算式在「${tokens[pos].value}」这里接不上`, `Unexpected "${tokens[pos].value}"`))
  }
  return value
}

// 去掉浮点误差（0.1+0.2 显示 0.3），太大或太小的数用科学计数法。
function format(v) {
  if (Object.is(v, -0)) v = 0
  const rounded = parseFloat(v.toPrecision(12))
  const abs = Math.abs(rounded)
  if (abs !== 0 && (abs >= 1e15 || abs < 1e-9)) {
    return rounded.toExponential().replace(/\.?0+e/, "e")
  }
  return String(rounded)
}

function calculate(text, locale) {
  if (text.length > 2000) throw new CalcError(t(locale, "选中的文字太长了，不像一个算式", "The selection is too long for an expression"))
  const value = parse(tokenize(normalize(text), locale), locale)
  if (Number.isNaN(value)) throw new CalcError(t(locale, "算不出结果（结果不是一个数）", "The result is not a number"))
  if (!Number.isFinite(value)) throw new CalcError(t(locale, "结果太大，超出了能表示的范围", "The result is too large"))
  return format(value)
}

/** @type {import("./qduo").Plugin} */
module.exports = {
  actions: {
    /** @type {import("./qduo").ActionFunction} */
    calculate: async (input) => {
      try {
        return calculate(input.text, input.locale)
      } catch (e) {
        if (e instanceof CalcError) throw new Error(e.message)
        throw e
      }
    },
  },
}
