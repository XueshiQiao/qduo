// QDuo 自带的「文字处理」插件：中文标点替换、全角转半角。全在本机完成。
//
// 试一下：<QDuo> cli plugin run . punctuation --text '你好,世界.'
// 试一下：<QDuo> cli plugin run . halfwidth --text 'ＡＢＣ１２３'

const PUNCTUATION_MAP = {
  ",": "，",
  ".": "。",
  "?": "？",
  "!": "！",
  ":": "：",
  ";": "；",
}

const HAN_PATTERN = /\p{Script=Han}/u
const WORD_OR_CLOSER = /[\p{L}\p{N})）"”'’%]/u
const ASCII_ALNUM = /[A-Za-z0-9]/
const ASCII_ALNUM_OR_DOT = /[A-Za-z0-9.]/
const NON_SPACE = /\S/

/** 保护网址、HTML 实体、Markdown 链接地址和连续省略号，换完标点后再放回原位。 */
function protectUntouchedSpans(sourceText) {
  const savedSpans = []
  const stashSpan = (matchedText) => {
    const tokenIndex = savedSpans.length
    savedSpans.push(matchedText)
    return `\uE000${tokenIndex}\uE001`
  }

  let protectedText = sourceText
  // Markdown 链接的括号目标：](...)，先于网址保护，避免嵌套占位符。
  protectedText = protectedText.replace(/\]\([^()\r\n]*\)/g, stashSpan)
  // 网址：末尾的英文标点留给外层处理，网址内部不动。
  protectedText = protectedText.replace(/https?:\/\/[^\s<>"'()（），。？！：；\uE000\uE001]+/g, (rawUrl) => {
    const trailingMatch = /[,.?!:;]+$/.exec(rawUrl)
    if (!trailingMatch) return stashSpan(rawUrl)
    const cleanUrl = rawUrl.slice(0, rawUrl.length - trailingMatch[0].length)
    return cleanUrl ? stashSpan(cleanUrl) + trailingMatch[0] : rawUrl
  })
  // HTML 实体：&amp;、&#39;、&#x27;
  protectedText = protectedText.replace(/&(?:#\d{1,6}|#[xX][0-9a-fA-F]{1,5}|[A-Za-z]{2,10});/g, stashSpan)
  // 连续两个以上的点：..、...
  protectedText = protectedText.replace(/\.{2,}/g, stashSpan)

  return {
    protectedText,
    savedSpans,
    restoreSpans(convertedText) {
      let restoredText = convertedText
      while (/\uE000\d+\uE001/.test(restoredText)) {
        restoredText = restoredText.replace(/\uE000(\d+)\uE001/g, (_, indexText) => savedSpans[Number(indexText)])
      }
      return restoredText
    },
  }
}

/** 还原某个字符位置前的真实字符（若前面是占位符，取它所代表原文的最后一个字符）。 */
function previousRealChar(chars, charIndex, savedSpans) {
  if (charIndex <= 0) return ""
  const prevChar = chars[charIndex - 1]
  if (prevChar !== "\uE001") return prevChar
  let startIndex = charIndex - 2
  while (startIndex >= 0 && chars[startIndex] !== "\uE000") startIndex--
  if (startIndex < 0) return ""
  const tokenIndex = Number(chars.slice(startIndex + 1, charIndex - 1).join(""))
  const originalSpan = savedSpans[tokenIndex]
  return originalSpan ? originalSpan[originalSpan.length - 1] : ""
}

/** 逐行配对引号，只替换括住汉字的一对，避免跨对错配或误伤英文撇号。 */
function replaceQuotesInLine(lineText, quoteChar, openChinese, closeChinese) {
  const resultChars = [...lineText]
  const closedQuoteIndices = new Set()
  let openIndex = -1

  for (let charIndex = 0; charIndex < resultChars.length; charIndex++) {
    if (resultChars[charIndex] !== quoteChar) continue
    const prevChar = charIndex > 0 ? resultChars[charIndex - 1] : ""
    const nextChar = charIndex + 1 < resultChars.length ? resultChars[charIndex + 1] : ""

    // 跳过转义引号 \" 或 \'
    if (prevChar === "\\") continue

    if (openIndex === -1) {
      // 跳过英文撇号（如 Don't）、属性值（如 title="你好"）或紧贴字母数字的引号
      if (prevChar && (ASCII_ALNUM.test(prevChar) || prevChar === "=")) continue
      openIndex = charIndex
    } else {
      // 英文缩写里的撇号不算闭引号
      if (quoteChar === "'" && ASCII_ALNUM.test(prevChar) && ASCII_ALNUM.test(nextChar)) continue
      const innerText = resultChars.slice(openIndex + 1, charIndex).join("")
      const startsClean = innerText.length > 0 && NON_SPACE.test(innerText[0])
      const endsClean = innerText.length > 0 && NON_SPACE.test(innerText[innerText.length - 1])
      const afterCloseClean = !nextChar || !ASCII_ALNUM.test(nextChar)

      if (startsClean && endsClean && afterCloseClean && HAN_PATTERN.test(innerText)) {
        resultChars[openIndex] = openChinese
        resultChars[charIndex] = closeChinese
        closedQuoteIndices.add(charIndex)
      }
      openIndex = -1
    }
  }

  return { lineResult: resultChars.join(""), closedQuoteIndices }
}

/** 找出原本就成对且括住汉字的中文引号闭合位置，供后面的句末标点判断。 */
function findChineseCloserIndices(lineText, openChinese, closeChinese, targetSet) {
  const chars = [...lineText]
  let openIndex = -1
  for (let charIndex = 0; charIndex < chars.length; charIndex++) {
    if (chars[charIndex] === openChinese) {
      openIndex = charIndex
    } else if (chars[charIndex] === closeChinese && openIndex !== -1) {
      const innerText = chars.slice(openIndex + 1, charIndex).join("")
      if (HAN_PATTERN.test(innerText)) targetSet.add(charIndex)
      openIndex = -1
    }
  }
}

/** 把一行里紧挨汉字的英文标点和括住汉字的括号、引号换成中文标点。 */
function convertPunctuationLine(lineText, savedSpans) {
  // 1. 括住汉字的括号，由内向外替换以支持嵌套。
  let currentLine = lineText
  const parenPattern = /\(([^()\r\n]*\p{Script=Han}[^()\r\n]*)\)/gu
  while (parenPattern.test(currentLine)) {
    parenPattern.lastIndex = 0
    currentLine = currentLine.replace(parenPattern, "（$1）")
  }

  // 2. 括住汉字的双引号和单引号。
  const doubleStep = replaceQuotesInLine(currentLine, '"', "“", "”")
  const singleStep = replaceQuotesInLine(doubleStep.lineResult, "'", "‘", "’")
  currentLine = singleStep.lineResult

  const chineseQuoteClosers = new Set([...doubleStep.closedQuoteIndices, ...singleStep.closedQuoteIndices])
  findChineseCloserIndices(currentLine, "“", "”", chineseQuoteClosers)
  findChineseCloserIndices(currentLine, "‘", "’", chineseQuoteClosers)

  // 3. 紧挨着汉字的 , . ? ! : ;
  const chars = [...currentLine]
  const outputChars = [...chars]
  for (let charIndex = 0; charIndex < chars.length; charIndex++) {
    const currentChar = chars[charIndex]
    const replacementChar = PUNCTUATION_MAP[currentChar]
    if (!replacementChar) continue

    const prevOrig = charIndex > 0 ? chars[charIndex - 1] : ""
    const prevReal = previousRealChar(chars, charIndex, savedSpans)
    const prevOut = charIndex > 0 ? outputChars[charIndex - 1] : ""
    const nextChar = charIndex + 1 < chars.length ? chars[charIndex + 1] : ""
    const nextTwo = charIndex + 2 < chars.length ? chars[charIndex + 1] + chars[charIndex + 2] : ""

    if (currentChar === ":" && nextTwo === "//") continue

    const afterHanOrCloser =
      (prevOrig && (HAN_PATTERN.test(prevOrig) || "）》】".includes(prevOrig))) ||
      chineseQuoteClosers.has(charIndex - 1) ||
      ((currentChar === "?" || currentChar === "!") && (prevOut === "？" || prevOut === "！"))

    if (afterHanOrCloser) {
      if (currentChar === "." && nextChar && ASCII_ALNUM_OR_DOT.test(nextChar)) continue
      outputChars[charIndex] = replacementChar
      continue
    }

    // 标点在汉字前面：不换句号（保留 1.第一项、a.中文），其余标点前有词或数字时转换。
    if (currentChar !== "." && nextChar && HAN_PATTERN.test(nextChar) && prevReal && WORD_OR_CLOSER.test(prevReal)) {
      outputChars[charIndex] = replacementChar
    }
  }

  return outputChars.join("")
}

function toChinesePunctuation(sourceText) {
  const { protectedText, savedSpans, restoreSpans } = protectUntouchedSpans(sourceText)
  const convertedText = protectedText
    .split(/(\r?\n)/)
    .map((segment) => (segment === "\n" || segment === "\r\n" ? segment : convertPunctuationLine(segment, savedSpans)))
    .join("")
  return restoreSpans(convertedText)
}

function toHalfwidthAlphanumeric(sourceText) {
  return sourceText.replace(/[\uFF10-\uFF19\uFF21-\uFF3A\uFF41-\uFF5A]/g, (fullwidthChar) =>
    String.fromCharCode(fullwidthChar.charCodeAt(0) - 0xfee0)
  )
}

/** @type {import("./qduo").Plugin} */
module.exports = {
  actions: {
    punctuation: async (input) => toChinesePunctuation(input.text),
    halfwidth: async (input) => toHalfwidthAlphanumeric(input.text),
  },
}
