// QDuo 自带的 Markdown 插件：
// - 把 Markdown 转成带格式的文字或 HTML 源码（A01）
// - 把 HTML 转成 Markdown 或只留纯文字（A02；htmlToMarkdown 也会给后续网页富文本转 Markdown 复用）
// 全在本机完成，不联网，不依赖 DOMParser。
//
// 试一下：
//   <QDuo> cli plugin run . markdownToRichText --text "# 标题\n\n这是**加粗**和[链接](https://example.com)。"
//   <QDuo> cli plugin run . htmlToMarkdown --text "<p>这是<strong>加粗</strong>和<a href='https://example.com'>链接</a></p>"

function isChineseLocale(locale) {
  return String(locale || "").startsWith("zh")
}

function localizedText(locale, zhText, enText) {
  return isChineseLocale(locale) ? zhText : enText
}

// ---- Markdown 转 HTML ----

function escapeHTMLText(rawText) {
  return String(rawText)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;")
}

function sanitizeHrefURL(rawURL) {
  const cleanedURL = String(rawURL || "").trim().replace(/^<|>$/g, "")
  if (!cleanedURL) return ""
  const lowerURL = cleanedURL.replace(/[\u0000-\u0020]+/g, "").toLowerCase()
  if (lowerURL.startsWith("javascript:") || lowerURL.startsWith("vbscript:") || lowerURL.startsWith("data:")) {
    return ""
  }
  return cleanedURL
}

function renderInlineMarkdown(sourceText) {
  const codeSpans = []
  let workingText = String(sourceText).replace(/(`+)([\s\S]*?)\1/g, (_, _ticks, innerCode) => {
    const tokenKey = `\u0000CODE${codeSpans.length}\u0000`
    const trimmedCode = innerCode.length >= 2 && innerCode.startsWith(" ") && innerCode.endsWith(" ") && innerCode.trim()
      ? innerCode.slice(1, -1)
      : innerCode
    codeSpans.push(`<code>${escapeHTMLText(trimmedCode)}</code>`)
    return tokenKey
  })

  const htmlFragments = []
  const stashFragment = (htmlString) => {
    const tokenKey = `\u0000HTML${htmlFragments.length}\u0000`
    htmlFragments.push(htmlString)
    return tokenKey
  }

  // 图片：![说明](网址 "标题")
  workingText = workingText.replace(/!\[([^\]]*)\]\(\s*(<[^>]+>|[^\s)]+)(?:\s+"([^"]*)")?\s*\)/g, (_, altText, urlPart, titlePart) => {
    const safeURL = sanitizeHrefURL(urlPart)
    if (!safeURL) return escapeHTMLText(altText)
    const titleAttr = titlePart ? ` title="${escapeHTMLText(titlePart)}"` : ""
    return stashFragment(`<img src="${escapeHTMLText(safeURL)}" alt="${escapeHTMLText(altText)}"${titleAttr}>`)
  })

  // 链接：[文字](网址 "标题")
  workingText = workingText.replace(/\[([^\]]+)\]\(\s*(<[^>]+>|[^\s)]+)(?:\s+"([^"]*)")?\s*\)/g, (_, labelText, urlPart, titlePart) => {
    const safeURL = sanitizeHrefURL(urlPart)
    const innerHTML = renderInlineEmphasis(escapeHTMLText(labelText), codeSpans)
    if (!safeURL) return innerHTML
    const titleAttr = titlePart ? ` title="${escapeHTMLText(titlePart)}"` : ""
    return stashFragment(`<a href="${escapeHTMLText(safeURL)}"${titleAttr}>${innerHTML}</a>`)
  })

  // 自动链接：<https://...>
  workingText = workingText.replace(/<(https?:\/\/[^\s<>]+)>/g, (_, urlPart) => {
    const safeURL = sanitizeHrefURL(urlPart)
    if (!safeURL) return escapeHTMLText(urlPart)
    return stashFragment(`<a href="${escapeHTMLText(safeURL)}">${escapeHTMLText(safeURL)}</a>`)
  })

  let escapedText = escapeHTMLText(workingText)
  escapedText = renderInlineEmphasis(escapedText, codeSpans)
  escapedText = escapedText.replace(/\u0000HTML(\d+)\u0000/g, (_, idx) => htmlFragments[Number(idx)] || "")
  escapedText = escapedText.replace(/\u0000CODE(\d+)\u0000/g, (_, idx) => codeSpans[Number(idx)] || "")
  return escapedText
}

function renderInlineEmphasis(escapedText, codeSpans) {
  let resultText = escapedText
  resultText = resultText.replace(/~~(?!\s)([^~\n]+?)(?<!\s)~~/g, "<del>$1</del>")
  resultText = resultText.replace(/\*\*\*(?!\s)([^*\n]+?)(?<!\s)\*\*\*/g, "<strong><em>$1</em></strong>")
  resultText = resultText.replace(/(?<![A-Za-z0-9_*])\*\*(?!\s)([^*\n]+?)(?<!\s)\*\*(?![A-Za-z0-9_*])/g, "<strong>$1</strong>")
  resultText = resultText.replace(/(?<![A-Za-z0-9_])__(?!\s)([^_\n]+?)(?<!\s)__(?![A-Za-z0-9_])/g, "<strong>$1</strong>")
  resultText = resultText.replace(/(?<![A-Za-z0-9_*])\*(?!\s)([^*\n]+?)(?<!\s)\*(?![A-Za-z0-9_*])/g, "<em>$1</em>")
  resultText = resultText.replace(/(?<![A-Za-z0-9_])_(?!\s)([^_\n]+?)(?<!\s)_(?![A-Za-z0-9_])/g, "<em>$1</em>")
  if (codeSpans) {
    resultText = resultText.replace(/\u0000CODE(\d+)\u0000/g, (_, idx) => codeSpans[Number(idx)] || "")
  }
  return resultText
}

function splitTableRow(rowLine) {
  let cleanedLine = rowLine.trim()
  if (cleanedLine.startsWith("|")) cleanedLine = cleanedLine.slice(1)
  if (cleanedLine.endsWith("|") && !cleanedLine.endsWith("\\|")) cleanedLine = cleanedLine.slice(0, -1)
  const rowCells = []
  let currentCell = ""
  for (let charIndex = 0; charIndex < cleanedLine.length; charIndex++) {
    if (cleanedLine[charIndex] === "\\" && cleanedLine[charIndex + 1] === "|") {
      currentCell += "|"
      charIndex++
    } else if (cleanedLine[charIndex] === "|") {
      rowCells.push(currentCell.trim())
      currentCell = ""
    } else {
      currentCell += cleanedLine[charIndex]
    }
  }
  rowCells.push(currentCell.trim())
  return rowCells
}

function parseTableAlignments(separatorLine) {
  const trimmedLine = separatorLine.trim()
  if (!trimmedLine.includes("|")) return null
  const rawCells = splitTableRow(trimmedLine)
  if (rawCells.length < 2) return null
  const columnAlignments = []
  for (const rawCell of rawCells) {
    if (!/^:?-{2,}:?$/.test(rawCell)) return null
    if (rawCell.startsWith(":") && rawCell.endsWith(":")) columnAlignments.push("center")
    else if (rawCell.endsWith(":")) columnAlignments.push("right")
    else if (rawCell.startsWith(":")) columnAlignments.push("left")
    else columnAlignments.push("")
  }
  return columnAlignments
}

function isHorizontalRule(lineText) {
  return /^[ \t]{0,3}(?:(\*[ \t]*){3,}|(-[ \t]*){3,}|(_[ \t]*){3,})$/.test(lineText)
}

function matchListItem(lineText) {
  const listMatch = /^([ \t]*)([-*+]|(\d+)\.)[ \t]+(.*)$/.exec(lineText)
  if (!listMatch) return null
  const indentWidth = listMatch[1].replace(/\t/g, "  ").length
  const isOrdered = Boolean(listMatch[3])
  return {
    indent: indentWidth,
    ordered: isOrdered,
    startNumber: isOrdered ? Number(listMatch[3]) : 1,
    bodyText: listMatch[4],
  }
}

function renderListBlock(sourceLines, startIndex) {
  const firstItem = matchListItem(sourceLines[startIndex])
  const listTag = firstItem.ordered ? "ol" : "ul"
  const startAttr = firstItem.ordered && firstItem.startNumber !== 1 ? ` start="${firstItem.startNumber}"` : ""
  const baseIndent = firstItem.indent
  const listItems = []
  let lineIndex = startIndex

  while (lineIndex < sourceLines.length) {
    const currentLine = sourceLines[lineIndex]
    if (!currentLine.trim()) {
      const nextIndex = lineIndex + 1
      if (nextIndex < sourceLines.length) {
        const nextItem = matchListItem(sourceLines[nextIndex])
        if (nextItem && nextItem.indent === baseIndent && nextItem.ordered === firstItem.ordered) {
          lineIndex = nextIndex
          continue
        }
      }
      break
    }
    const itemInfo = matchListItem(currentLine)
    if (!itemInfo || itemInfo.indent < baseIndent || (itemInfo.indent === baseIndent && itemInfo.ordered !== firstItem.ordered)) {
      break
    }
    if (itemInfo.indent > baseIndent) {
      const nestedResult = renderListBlock(sourceLines, lineIndex)
      if (listItems.length > 0) {
        listItems[listItems.length - 1] += "\n" + nestedResult.html
      } else {
        listItems.push(nestedResult.html)
      }
      lineIndex = nestedResult.nextIndex
      continue
    }

    let itemContent = itemInfo.bodyText
    lineIndex++
    while (lineIndex < sourceLines.length) {
      const followLine = sourceLines[lineIndex]
      if (!followLine.trim()) break
      const followItem = matchListItem(followLine)
      if (followItem) {
        if (followItem.indent > baseIndent) {
          const nestedResult = renderListBlock(sourceLines, lineIndex)
          itemContent += "\n\u0000NESTED\u0000" + nestedResult.html
          lineIndex = nestedResult.nextIndex
          continue
        }
        break
      }
      if (/^[ \t]{2,}\S/.test(followLine)) {
        itemContent += "\n" + followLine.trim()
        lineIndex++
      } else {
        break
      }
    }

    const nestedParts = itemContent.split("\n\u0000NESTED\u0000")
    let mainText = nestedParts[0]
    let taskPrefix = ""
    const taskMatch = /^\[( |x|X)\][ \t]+(.*)$/s.exec(mainText)
    if (taskMatch) {
      const isChecked = taskMatch[1].toLowerCase() === "x"
      taskPrefix = `<input type="checkbox" disabled${isChecked ? " checked" : ""}> `
      mainText = taskMatch[2]
    }
    const renderedMain = mainText.split("\n").map(renderInlineMarkdown).join("<br>\n")
    const nestedHTML = nestedParts.slice(1).join("\n")
    listItems.push(taskPrefix + renderedMain + (nestedHTML ? "\n" + nestedHTML : ""))
  }

  const itemsHTML = listItems.map((itemHTML) => `<li>${itemHTML}</li>`).join("\n")
  return { html: `<${listTag}${startAttr}>\n${itemsHTML}\n</${listTag}>`, nextIndex: lineIndex }
}

/**
 * 把 Markdown 文本转换成干净的 HTML 片段。
 */
function markdownToHTML(markdownText) {
  const sourceLines = String(markdownText || "").replace(/\r\n?/g, "\n").split("\n")
  const htmlBlocks = []
  let lineIndex = 0

  while (lineIndex < sourceLines.length) {
    const currentLine = sourceLines[lineIndex]
    if (!currentLine.trim()) {
      lineIndex++
      continue
    }

    // 围栏代码块
    const fenceMatch = /^[ \t]{0,3}(`{3,}|~{3,})[ \t]*([A-Za-z0-9_+#.-]*)[ \t]*$/.exec(currentLine)
    if (fenceMatch) {
      const fenceMarker = fenceMatch[1]
      const fenceChar = fenceMarker[0]
      const fenceLength = fenceMarker.length
      const languageName = fenceMatch[2]
      const codeLines = []
      lineIndex++
      while (lineIndex < sourceLines.length) {
        const closeRegex = new RegExp(`^[ \\t]{0,3}${fenceChar}{${fenceLength},}[ \\t]*$`)
        if (closeRegex.test(sourceLines[lineIndex])) {
          lineIndex++
          break
        }
        codeLines.push(sourceLines[lineIndex])
        lineIndex++
      }
      const classAttr = languageName ? ` class="language-${escapeHTMLText(languageName)}"` : ""
      htmlBlocks.push(`<pre><code${classAttr}>${escapeHTMLText(codeLines.join("\n"))}</code></pre>`)
      continue
    }

    // ATX 标题
    const headingMatch = /^[ \t]{0,3}(#{1,6})[ \t]+(.+?)(?:[ \t]+#+[ \t]*)?$/.exec(currentLine)
    if (headingMatch) {
      const headingLevel = headingMatch[1].length
      htmlBlocks.push(`<h${headingLevel}>${renderInlineMarkdown(headingMatch[2].trim())}</h${headingLevel}>`)
      lineIndex++
      continue
    }

    // 分隔线
    if (isHorizontalRule(currentLine)) {
      htmlBlocks.push("<hr>")
      lineIndex++
      continue
    }

    // 引用块
    if (/^[ \t]{0,3}>/.test(currentLine)) {
      const quoteLines = []
      while (lineIndex < sourceLines.length && /^[ \t]{0,3}>/.test(sourceLines[lineIndex])) {
        quoteLines.push(sourceLines[lineIndex].replace(/^[ \t]{0,3}>[ \t]?/, ""))
        lineIndex++
      }
      htmlBlocks.push(`<blockquote>\n${markdownToHTML(quoteLines.join("\n"))}\n</blockquote>`)
      continue
    }

    // GFM 表格
    if (lineIndex + 1 < sourceLines.length && currentLine.includes("|")) {
      const alignments = parseTableAlignments(sourceLines[lineIndex + 1])
      if (alignments) {
        const headerCells = splitTableRow(currentLine)
        const columnCount = Math.max(headerCells.length, alignments.length)
        const alignAttr = (colIndex) => (alignments[colIndex] ? ` style="text-align:${alignments[colIndex]}"` : "")
        const headHTML = Array.from({ length: columnCount }, (_, colIndex) =>
          `<th${alignAttr(colIndex)}>${renderInlineMarkdown(headerCells[colIndex] || "")}</th>`
        ).join("")
        lineIndex += 2
        const bodyRows = []
        while (lineIndex < sourceLines.length && sourceLines[lineIndex].trim() && sourceLines[lineIndex].includes("|")) {
          const rowCells = splitTableRow(sourceLines[lineIndex])
          const cellsHTML = Array.from({ length: columnCount }, (_, colIndex) =>
            `<td${alignAttr(colIndex)}>${renderInlineMarkdown(rowCells[colIndex] || "")}</td>`
          ).join("")
          bodyRows.push(`<tr>${cellsHTML}</tr>`)
          lineIndex++
        }
        const bodySection = bodyRows.length ? `\n<tbody>\n${bodyRows.join("\n")}\n</tbody>` : ""
        htmlBlocks.push(`<table>\n<thead>\n<tr>${headHTML}</tr>\n</thead>${bodySection}\n</table>`)
        continue
      }
    }

    // 列表
    if (matchListItem(currentLine)) {
      const listResult = renderListBlock(sourceLines, lineIndex)
      htmlBlocks.push(listResult.html)
      lineIndex = listResult.nextIndex
      continue
    }

    // 普通段落
    const paragraphLines = []
    while (lineIndex < sourceLines.length) {
      const lineText = sourceLines[lineIndex]
      if (!lineText.trim()) break
      if (paragraphLines.length > 0 && (
        /^[ \t]{0,3}(`{3,}|~{3,})/.test(lineText) ||
        /^[ \t]{0,3}#{1,6}[ \t]+/.test(lineText) ||
        /^[ \t]{0,3}>/.test(lineText) ||
        isHorizontalRule(lineText) ||
        matchListItem(lineText)
      )) {
        break
      }
      paragraphLines.push(lineText)
      lineIndex++
    }
    htmlBlocks.push(`<p>${paragraphLines.map(renderInlineMarkdown).join("<br>\n")}</p>`)
  }

  return htmlBlocks.join("\n")
}

// ---- HTML 解析与转 Markdown / 纯文字 ----

const HTML_NAMED_ENTITIES = {
  amp: "&", lt: "<", gt: ">", quot: '"', apos: "'",
  nbsp: " ", ensp: " ", emsp: " ", thinsp: " ", shy: "",
  hellip: "…", mdash: "—", ndash: "–",
  lsquo: "‘", rsquo: "’", ldquo: "“", rdquo: "”", laquo: "«", raquo: "»",
  copy: "©", reg: "®", trade: "™",
  times: "×", divide: "÷", plusmn: "±", bull: "•", middot: "·", deg: "°",
  yen: "¥", euro: "€", pound: "£", cent: "¢", sect: "§", para: "¶",
  larr: "←", rarr: "→", uarr: "↑", darr: "↓", harr: "↔",
  le: "≤", ge: "≥", ne: "≠", asymp: "≈", infin: "∞",
  zwj: "\u200d", zwnj: "\u200c",
}

const WIN1252_EXTRA = {
  128: "€", 130: "‚", 131: "ƒ", 132: "„", 133: "…", 134: "†", 135: "‡",
  136: "ˆ", 137: "‰", 138: "Š", 139: "‹", 140: "Œ", 142: "Ž",
  145: "‘", 146: "’", 147: "“", 148: "”", 149: "•", 150: "–", 151: "—",
  152: "˜", 153: "™", 154: "š", 155: "›", 156: "œ", 158: "ž", 159: "Ÿ",
}

const HTML_VOID_TAGS = new Set([
  "area", "base", "br", "col", "embed", "hr", "img", "input",
  "link", "meta", "param", "source", "track", "wbr",
])

const HTML_SKIP_CONTENT_TAGS = new Set([
  "script", "style", "noscript", "template", "svg", "title", "head",
])

const HTML_BLOCK_BREAK_P = new Set([
  "address", "article", "aside", "blockquote", "details", "dialog", "div",
  "dl", "fieldset", "figcaption", "figure", "footer", "form",
  "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main",
  "nav", "ol", "p", "pre", "section", "table", "ul",
])

const HTML_HEADING_LEVELS = { h1: 1, h2: 2, h3: 3, h4: 4, h5: 5, h6: 6 }
const MAX_DOM_DEPTH = 200

function decodeHTMLEntities(rawText) {
  if (!rawText || !rawText.includes("&")) return String(rawText || "")
  return String(rawText).replace(/&(?:#(\d{1,7})|#[xX]([0-9a-fA-F]{1,6})|([a-zA-Z][a-zA-Z0-9]{1,15}));/g, (wholeMatch, decPart, hexPart, namePart) => {
    if (decPart || hexPart) {
      const codePoint = decPart ? parseInt(decPart, 10) : parseInt(hexPart, 16)
      if (codePoint in WIN1252_EXTRA) return WIN1252_EXTRA[codePoint]
      if (codePoint === 160) return " "
      if (codePoint > 0 && codePoint <= 0x10ffff) return String.fromCodePoint(codePoint)
      return wholeMatch
    }
    const lowerName = namePart.toLowerCase()
    if (lowerName in HTML_NAMED_ENTITIES) return HTML_NAMED_ENTITIES[lowerName]
    return wholeMatch
  })
}

function parseTagAttributes(sourceText, startIndex) {
  const attributes = {}
  const textLength = sourceText.length
  let cursor = startIndex
  let isSelfClosing = false

  while (cursor < textLength) {
    while (cursor < textLength && /\s/.test(sourceText[cursor])) cursor++
    if (cursor >= textLength) break
    if (sourceText[cursor] === ">") {
      cursor++
      break
    }
    if (sourceText[cursor] === "/" && sourceText[cursor + 1] === ">") {
      isSelfClosing = true
      cursor += 2
      break
    }

    const nameStart = cursor
    while (cursor < textLength && !/[\s=/>]/.test(sourceText[cursor])) cursor++
    const attrName = sourceText.slice(nameStart, cursor).toLowerCase()
    if (!attrName) {
      cursor++
      continue
    }

    while (cursor < textLength && /\s/.test(sourceText[cursor])) cursor++
    let attrValue = ""
    if (sourceText[cursor] === "=") {
      cursor++
      while (cursor < textLength && /\s/.test(sourceText[cursor])) cursor++
      const quoteChar = sourceText[cursor]
      if (quoteChar === '"' || quoteChar === "'") {
        cursor++
        const valueStart = cursor
        while (cursor < textLength && sourceText[cursor] !== quoteChar) cursor++
        attrValue = decodeHTMLEntities(sourceText.slice(valueStart, cursor))
        if (sourceText[cursor] === quoteChar) cursor++
      } else {
        const valueStart = cursor
        while (cursor < textLength && !/[\s>]/.test(sourceText[cursor])) {
          if (sourceText[cursor] === "/" && sourceText[cursor + 1] === ">") break
          cursor++
        }
        attrValue = decodeHTMLEntities(sourceText.slice(valueStart, cursor))
      }
    } else {
      attrValue = attrName
    }
    attributes[attrName] = attrValue
  }

  return { attrs: attributes, selfClosing: isSelfClosing, nextIndex: cursor }
}

function tokenizeHTML(rawHTML) {
  const sourceText = String(rawHTML || "").replace(/\r\n?/g, "\n")
  const tokens = []
  const textLength = sourceText.length
  let cursor = 0

  const pushText = (chunkText) => {
    if (!chunkText) return
    const decodedText = decodeHTMLEntities(chunkText)
    if (!decodedText) return
    const prevToken = tokens[tokens.length - 1]
    if (prevToken && prevToken.type === "text") prevToken.value += decodedText
    else tokens.push({ type: "text", value: decodedText })
  }

  while (cursor < textLength) {
    const ltIndex = sourceText.indexOf("<", cursor)
    if (ltIndex < 0) {
      pushText(sourceText.slice(cursor))
      break
    }
    if (ltIndex > cursor) {
      pushText(sourceText.slice(cursor, ltIndex))
    }

    // 注释：<!-- ... -->
    if (sourceText.startsWith("<!--", ltIndex)) {
      const commentEnd = sourceText.indexOf("-->", ltIndex + 4)
      cursor = commentEnd < 0 ? textLength : commentEnd + 3
      continue
    }

    // CDATA：<![CDATA[ ... ]]>
    if (sourceText.startsWith("<![CDATA[", ltIndex)) {
      const cdataEnd = sourceText.indexOf("]]>", ltIndex + 9)
      if (cdataEnd < 0) {
        pushText(sourceText.slice(ltIndex + 9))
        cursor = textLength
      } else {
        pushText(sourceText.slice(ltIndex + 9, cdataEnd))
        cursor = cdataEnd + 3
      }
      continue
    }

    // 声明或处理指令：<!DOCTYPE ...>、<?xml ...?>
    const nextChar = sourceText[ltIndex + 1]
    if (nextChar === "!" || nextChar === "?") {
      const closeIndex = sourceText.indexOf(">", ltIndex + 2)
      cursor = closeIndex < 0 ? textLength : closeIndex + 1
      continue
    }

    // 闭合标签：</tag>
    if (nextChar === "/") {
      const closeMatch = /^<\/([A-Za-z][A-Za-z0-9:-]*)\s*[^>]*>/.exec(sourceText.slice(ltIndex))
      if (closeMatch) {
        tokens.push({ type: "close", tag: closeMatch[1].toLowerCase() })
        cursor = ltIndex + closeMatch[0].length
        continue
      }
      pushText("<")
      cursor = ltIndex + 1
      continue
    }

    // 开始标签：<tag ...>
    if (nextChar && /[A-Za-z]/.test(nextChar)) {
      let nameEnd = ltIndex + 1
      while (nameEnd < textLength && /[A-Za-z0-9:-]/.test(sourceText[nameEnd])) nameEnd++
      const tagName = sourceText.slice(ltIndex + 1, nameEnd).toLowerCase()
      const boundaryChar = sourceText[nameEnd]
      if (boundaryChar && !/[\s/>]/.test(boundaryChar)) {
        pushText("<")
        cursor = ltIndex + 1
        continue
      }
      const parsedTag = parseTagAttributes(sourceText, nameEnd)
      cursor = parsedTag.nextIndex

      // script / style / svg 等整块丢弃，不让里面的代码或样式混进正文
      if (HTML_SKIP_CONTENT_TAGS.has(tagName)) {
        if (!parsedTag.selfClosing) {
          const closePattern = new RegExp(`</${tagName}\\s*>`, "i")
          const restSlice = sourceText.slice(cursor)
          const endMatch = closePattern.exec(restSlice)
          cursor = endMatch ? cursor + endMatch.index + endMatch[0].length : textLength
        }
        continue
      }

      tokens.push({
        type: "open",
        tag: tagName,
        attrs: parsedTag.attrs,
        selfClosing: parsedTag.selfClosing || HTML_VOID_TAGS.has(tagName),
      })
      continue
    }

    // 散落的 <，当作普通文字保留（比如 <p>a < b</p>）
    pushText("<")
    cursor = ltIndex + 1
  }

  return tokens
}

function autoCloseBeforeOpen(openStack, incomingTag) {
  const topTag = () => openStack[openStack.length - 1].tag
  if (HTML_BLOCK_BREAK_P.has(incomingTag) && topTag() === "p") {
    openStack.pop()
  }
  if (incomingTag === "li") {
    for (let idx = openStack.length - 1; idx >= 1; idx--) {
      const currentTag = openStack[idx].tag
      if (currentTag === "ul" || currentTag === "ol") break
      if (currentTag === "li") {
        openStack.length = idx
        break
      }
    }
  } else if (incomingTag === "dt" || incomingTag === "dd") {
    for (let idx = openStack.length - 1; idx >= 1; idx--) {
      const currentTag = openStack[idx].tag
      if (currentTag === "dl") break
      if (currentTag === "dt" || currentTag === "dd") {
        openStack.length = idx
        break
      }
    }
  } else if (incomingTag === "td" || incomingTag === "th") {
    for (let idx = openStack.length - 1; idx >= 1; idx--) {
      const currentTag = openStack[idx].tag
      if (currentTag === "tr" || currentTag === "table") break
      if (currentTag === "td" || currentTag === "th") {
        openStack.length = idx
        break
      }
    }
  } else if (incomingTag === "tr") {
    for (let idx = openStack.length - 1; idx >= 1; idx--) {
      const currentTag = openStack[idx].tag
      if (currentTag === "table" || currentTag === "thead" || currentTag === "tbody" || currentTag === "tfoot") break
      if (currentTag === "tr") {
        openStack.length = idx
        break
      }
    }
  } else if (incomingTag === "thead" || incomingTag === "tbody" || incomingTag === "tfoot") {
    for (let idx = openStack.length - 1; idx >= 1; idx--) {
      const currentTag = openStack[idx].tag
      if (currentTag === "table") break
      if (currentTag === "thead" || currentTag === "tbody" || currentTag === "tfoot") {
        openStack.length = idx
        break
      }
    }
  }
}

function parseHTMLTree(rawHTML) {
  const rootNode = { type: "element", tag: "root", attrs: {}, children: [] }
  const openStack = [rootNode]
  const tokens = tokenizeHTML(rawHTML)

  for (const token of tokens) {
    if (token.type === "text") {
      openStack[openStack.length - 1].children.push({ type: "text", value: token.value })
    } else if (token.type === "open") {
      autoCloseBeforeOpen(openStack, token.tag)
      const elementNode = { type: "element", tag: token.tag, attrs: token.attrs, children: [] }
      openStack[openStack.length - 1].children.push(elementNode)
      if (!token.selfClosing && openStack.length < MAX_DOM_DEPTH) {
        openStack.push(elementNode)
      }
    } else if (token.type === "close") {
      for (let idx = openStack.length - 1; idx >= 1; idx--) {
        if (openStack[idx].tag === token.tag) {
          openStack.length = idx
          break
        }
      }
    }
  }

  return rootNode
}

function isHiddenElement(elementNode) {
  const attrs = elementNode.attrs || {}
  if ("hidden" in attrs) return true
  const styleText = String(attrs.style || "").toLowerCase()
  if (!styleText) return false
  return /(?:^|;)\s*(?:display\s*:\s*none|visibility\s*:\s*hidden)\b/.test(styleText)
}

function readInlineStyleFlags(elementNode) {
  const styleText = String((elementNode.attrs && elementNode.attrs.style) || "").toLowerCase()
  if (!styleText) return { bold: false, notBold: false, italic: false, strike: false }
  const notBold = /(?:^|;)\s*font-weight\s*:\s*(?:normal|[1-4]00)\b/.test(styleText)
  const bold = !notBold && /(?:^|;)\s*font-weight\s*:\s*(?:bold|bolder|[6-9]00)\b/.test(styleText)
  const italic = /(?:^|;)\s*font-style\s*:\s*(?:italic|oblique)\b/.test(styleText)
  const strike = /(?:^|;)\s*text-decoration(?:-line)?\s*:[^;]*\bline-through\b/.test(styleText)
  return { bold, notBold, italic, strike }
}

function extractRawPreText(node) {
  if (node.type === "text") return node.value
  if (isHiddenElement(node)) return ""
  if (node.tag === "br") return "\n"
  const childText = node.children.map(extractRawPreText).join("")
  if (node.tag === "div" || node.tag === "p" || node.tag === "li") {
    return childText.endsWith("\n") ? childText : childText + "\n"
  }
  return childText
}

function detectCodeLanguage(preNode, codeNode) {
  const candidates = [
    codeNode && codeNode.attrs && codeNode.attrs.class,
    preNode && preNode.attrs && preNode.attrs.class,
    codeNode && codeNode.attrs && codeNode.attrs["data-language"],
    preNode && preNode.attrs && preNode.attrs["data-language"],
  ]
  for (const rawValue of candidates) {
    if (!rawValue) continue
    const langMatch = /(?:^|\s)(?:language|lang|highlight-source)-([A-Za-z0-9_+#.-]+)/i.exec(rawValue)
    if (langMatch) return langMatch[1]
    if (/^[A-Za-z0-9_+#.-]+$/.test(rawValue.trim()) && rawValue === (codeNode && codeNode.attrs && codeNode.attrs["data-language"])) {
      return rawValue.trim()
    }
  }
  return ""
}

function formatCodeFence(codeContent, languageName) {
  const normalizedCode = codeContent.replace(/^\n/, "").replace(/\n$/, "")
  const tickRuns = normalizedCode.match(/`+/g) || []
  const maxTicks = tickRuns.reduce((longest, run) => Math.max(longest, run.length), 0)
  const fenceMarker = "`".repeat(Math.max(3, maxTicks + 1))
  return `${fenceMarker}${languageName || ""}\n${normalizedCode}\n${fenceMarker}`
}

function formatInlineCode(rawCode) {
  const collapsedCode = rawCode.replace(/\n+/g, " ")
  if (!collapsedCode) return ""
  const tickRuns = collapsedCode.match(/`+/g) || []
  const maxTicks = tickRuns.reduce((longest, run) => Math.max(longest, run.length), 0)
  const delimiter = "`".repeat(maxTicks + 1)
  const needsPadding = collapsedCode.startsWith("`") || collapsedCode.endsWith("`")
    || (collapsedCode.startsWith(" ") && collapsedCode.endsWith(" ") && collapsedCode.trim())
  return needsPadding ? `${delimiter} ${collapsedCode} ${delimiter}` : `${delimiter}${collapsedCode}${delimiter}`
}

function wrapInlineMark(rawContent, markerText) {
  if (!rawContent || !rawContent.trim()) return rawContent || ""
  const leadMatch = /^(\s*)([\s\S]*?)(\s*)$/.exec(rawContent)
  const leadSpace = leadMatch[1]
  const coreText = leadMatch[2]
  const trailSpace = leadMatch[3]
  if (!coreText) return rawContent
  return `${leadSpace}${markerText}${coreText}${markerText}${trailSpace}`
}

function formatMarkdownURL(rawURL) {
  const safeURL = sanitizeHrefURL(rawURL)
  if (!safeURL) return ""
  if (/[\s()]/.test(safeURL)) return `<${safeURL}>`
  return safeURL
}

function collectTableRows(tableNode) {
  const collectedRows = []
  const walkTable = (node, inHeadSection) => {
    for (const child of node.children) {
      if (child.type !== "element" || isHiddenElement(child)) continue
      if (child.tag === "table") continue
      if (child.tag === "thead") walkTable(child, true)
      else if (child.tag === "tbody" || child.tag === "tfoot") walkTable(child, false)
      else if (child.tag === "tr") {
        const rowCells = child.children.filter((c) => c.type === "element" && (c.tag === "td" || c.tag === "th") && !isHiddenElement(c))
        if (rowCells.length > 0) {
          collectedRows.push({
            isHeader: inHeadSection || rowCells.every((c) => c.tag === "th"),
            cells: rowCells,
          })
        }
      }
    }
  }
  walkTable(tableNode, false)
  return collectedRows
}

function renderTableToMarkdown(tableNode, renderState) {
  const tableRows = collectTableRows(tableNode)
  if (tableRows.length === 0) return ""
  const cellState = { ...renderState, inTableCell: true }
  const renderedRows = tableRows.map((rowInfo) =>
    rowInfo.cells.map((cellNode) =>
      renderChildrenToMarkdown(cellNode, cellState)
        .replace(/\n+/g, " ")
        .replace(/[ \t]+/g, " ")
        .trim()
        .replace(/\|/g, "\\|")
    )
  )
  const columnCount = Math.max(...renderedRows.map((r) => r.length))
  if (columnCount === 0) return ""
  const padRow = (rowCells) => rowCells.concat(Array(columnCount - rowCells.length).fill(""))
  const headerCells = padRow(renderedRows[0])
  const bodyRows = renderedRows.slice(1).map(padRow)
  const formatLine = (rowCells) => "| " + rowCells.join(" | ") + " |"
  const separatorLine = "| " + Array(columnCount).fill("---").join(" | ") + " |"
  return [formatLine(headerCells), separatorLine, ...bodyRows.map(formatLine)].join("\n")
}

function renderListToMarkdown(listNode, renderState) {
  const isOrdered = listNode.tag === "ol"
  let itemNumber = isOrdered ? (parseInt(listNode.attrs.start, 10) || 1) : 1
  const indentPrefix = "  ".repeat(renderState.listDepth)
  const itemLines = []

  for (const childNode of listNode.children) {
    if (childNode.type !== "element" || isHiddenElement(childNode)) continue
    if (childNode.tag === "ul" || childNode.tag === "ol") {
      const nestedList = renderListToMarkdown(childNode, { ...renderState, listDepth: renderState.listDepth + 1 })
      if (nestedList) itemLines.push(nestedList)
      continue
    }
    if (childNode.tag !== "li") continue

    let taskPrefix = ""
    const itemChildren = []
    let checkedInput = false
    for (const liChild of childNode.children) {
      if (!checkedInput && liChild.type === "text" && !liChild.value.trim()) continue
      if (!checkedInput && liChild.type === "element" && liChild.tag === "input" && String(liChild.attrs.type || "").toLowerCase() === "checkbox") {
        taskPrefix = "checked" in liChild.attrs ? "[x] " : "[ ] "
        checkedInput = true
        continue
      }
      checkedInput = true
      itemChildren.push(liChild)
    }

    const nestedLists = []
    const inlineParts = []
    for (const liChild of itemChildren) {
      if (liChild.type === "element" && (liChild.tag === "ul" || liChild.tag === "ol")) {
        const subText = renderListToMarkdown(liChild, { ...renderState, listDepth: renderState.listDepth + 1 })
        if (subText) nestedLists.push(subText)
      } else {
        inlineParts.push(renderNodeToMarkdown(liChild, { ...renderState, listDepth: renderState.listDepth + 1 }))
      }
    }

    const bodyText = inlineParts.join("").replace(/\n{3,}/g, "\n\n").trim()
    const itemMarker = isOrdered ? `${itemNumber++}. ` : "- "
    const continuationIndent = indentPrefix + " ".repeat(itemMarker.length)
    const formattedBody = bodyText
      .split("\n")
      .map((lineText, idx) => (idx === 0 ? lineText : lineText ? continuationIndent + lineText : ""))
      .join("\n")

    const firstLine = `${indentPrefix}${itemMarker}${taskPrefix}${formattedBody}`.replace(/[ \t]+$/, "")
    if (nestedLists.length > 0) {
      itemLines.push(firstLine + "\n" + nestedLists.join("\n"))
    } else if (formattedBody || taskPrefix) {
      itemLines.push(firstLine)
    }
  }

  return itemLines.join("\n")
}

function renderChildrenToMarkdown(elementNode, renderState) {
  return elementNode.children.map((childNode) => renderNodeToMarkdown(childNode, renderState)).join("")
}

function renderNodeToMarkdown(node, renderState) {
  if (node.type === "text") {
    return node.value.replace(/[ \t\n\f\r]+/g, " ")
  }
  if (isHiddenElement(node)) return ""

  const tagName = node.tag
  const styleFlags = readInlineStyleFlags(node)

  if (tagName === "br") {
    return renderState.inTableCell ? " " : "\n"
  }
  if (tagName === "hr") {
    return "\n\n---\n\n"
  }
  if (tagName === "img") {
    const rawSrc = String(node.attrs.src || "").trim()
    const altText = String(node.attrs.alt || "").replace(/[\[\]\n\r]+/g, " ").trim()
    if (!rawSrc || /^data:/i.test(rawSrc)) return altText
    const safeURL = formatMarkdownURL(rawSrc)
    if (!safeURL) return altText
    return `![${altText}](${safeURL})`
  }
  if (tagName === "input") {
    return ""
  }

  if (tagName in HTML_HEADING_LEVELS) {
    const headingText = renderChildrenToMarkdown(node, { ...renderState, inHeading: true })
      .replace(/\s*\n\s*/g, " ")
      .replace(/[ \t]+/g, " ")
      .trim()
    if (!headingText) return ""
    return `\n\n${"#".repeat(HTML_HEADING_LEVELS[tagName])} ${headingText}\n\n`
  }

  if (tagName === "pre") {
    const codeChild = node.children.find((c) => c.type === "element" && c.tag === "code")
    const languageName = detectCodeLanguage(node, codeChild)
    const rawCode = extractRawPreText(codeChild || node)
    return `\n\n${formatCodeFence(rawCode, languageName)}\n\n`
  }

  if (tagName === "code" || tagName === "kbd" || tagName === "samp") {
    const rawCode = extractRawPreText(node)
    return formatInlineCode(rawCode)
  }

  if (tagName === "blockquote") {
    const innerText = renderChildrenToMarkdown(node, renderState).replace(/\n{3,}/g, "\n\n").trim()
    if (!innerText) return ""
    const quotedLines = innerText.split("\n").map((lineText) => (lineText.trim() ? `> ${lineText}` : ">")).join("\n")
    return `\n\n${quotedLines}\n\n`
  }

  if (tagName === "ul" || tagName === "ol") {
    const listMarkdown = renderListToMarkdown(node, renderState)
    if (!listMarkdown) return ""
    return renderState.listDepth === 0 ? `\n\n${listMarkdown}\n\n` : `\n${listMarkdown}\n`
  }

  if (tagName === "table") {
    const tableMarkdown = renderTableToMarkdown(node, renderState)
    return tableMarkdown ? `\n\n${tableMarkdown}\n\n` : ""
  }

  if (tagName === "a") {
    const safeURL = formatMarkdownURL(node.attrs.href)
    const innerContent = renderChildrenToMarkdown(node, { ...renderState, inLink: true })
    if (!safeURL || safeURL === "#") return innerContent
    const leadMatch = /^(\s*)([\s\S]*?)(\s*)$/.exec(innerContent)
    const labelText = leadMatch[2].replace(/\s*\n\s*/g, " ").replace(/[ \t]+/g, " ").trim()
    if (!labelText) return ""
    return `${leadMatch[1]}[${labelText}](${safeURL})${leadMatch[3]}`
  }

  if (tagName === "strong" || tagName === "b") {
    const wantsBold = !styleFlags.notBold && !renderState.isBold
    const nextState = { ...renderState, isBold: renderState.isBold || wantsBold }
    let innerText = renderChildrenToMarkdown(node, nextState)
    if (styleFlags.italic && !renderState.isItalic) innerText = wrapInlineMark(innerText, "*")
    if (styleFlags.strike && !renderState.isStrike) innerText = wrapInlineMark(innerText, "~~")
    return wantsBold ? wrapInlineMark(innerText, "**") : innerText
  }

  if (tagName === "em" || tagName === "i") {
    const wantsItalic = !renderState.isItalic
    const nextState = { ...renderState, isItalic: true }
    const innerText = renderChildrenToMarkdown(node, nextState)
    return wantsItalic ? wrapInlineMark(innerText, "*") : innerText
  }

  if (tagName === "del" || tagName === "s" || tagName === "strike") {
    const wantsStrike = !renderState.isStrike
    const nextState = { ...renderState, isStrike: true }
    const innerText = renderChildrenToMarkdown(node, nextState)
    return wantsStrike ? wrapInlineMark(innerText, "~~") : innerText
  }

  if (tagName === "p" || tagName === "figcaption" || tagName === "dt" || tagName === "dd") {
    const blockText = renderChildrenToMarkdown(node, renderState).trim()
    return blockText ? `\n\n${blockText}\n\n` : ""
  }

  if (tagName === "div" || tagName === "section" || tagName === "article" || tagName === "main"
    || tagName === "header" || tagName === "footer" || tagName === "aside" || tagName === "nav"
    || tagName === "figure" || tagName === "details" || tagName === "summary" || tagName === "dl"
    || tagName === "address" || tagName === "center") {
    const blockText = renderChildrenToMarkdown(node, renderState).trim()
    return blockText ? `\n\n${blockText}\n\n` : ""
  }

  // span、font、mark 等其余行内标签：保留文字，顺带识别常见行内粗体/斜体/删除线样式
  const wantsBold = styleFlags.bold && !renderState.isBold
  const wantsItalic = styleFlags.italic && !renderState.isItalic
  const wantsStrike = styleFlags.strike && !renderState.isStrike
  const nextState = {
    ...renderState,
    isBold: renderState.isBold || wantsBold,
    isItalic: renderState.isItalic || wantsItalic,
    isStrike: renderState.isStrike || wantsStrike,
  }
  let innerText = renderChildrenToMarkdown(node, nextState)
  if (wantsItalic) innerText = wrapInlineMark(innerText, "*")
  if (wantsBold) innerText = wrapInlineMark(innerText, "**")
  if (wantsStrike) innerText = wrapInlineMark(innerText, "~~")
  return innerText
}

function cleanMarkdownLines(rawOutput) {
  const outputLines = rawOutput.split("\n")
  let insideFence = false
  let fenceChar = ""
  let fenceLength = 0
  const cleanedLines = []

  for (const rawLine of outputLines) {
    const fenceMatch = /^(`{3,}|~{3,})/.exec(rawLine)
    if (!insideFence && fenceMatch) {
      insideFence = true
      fenceChar = fenceMatch[1][0]
      fenceLength = fenceMatch[1].length
      cleanedLines.push(rawLine)
      continue
    }
    if (insideFence) {
      cleanedLines.push(rawLine)
      const closePattern = new RegExp(`^${fenceChar}{${fenceLength},}[ \\t]*$`)
      if (closePattern.test(rawLine)) insideFence = false
      continue
    }
    const trimmedLine = rawLine.replace(/[ \t]+$/g, "")
    const normalizedLine = /^(?: {2,}|> )/.test(trimmedLine) ? trimmedLine : trimmedLine.replace(/^[ \t]+/, "")
    cleanedLines.push(normalizedLine)
  }

  return cleanedLines.join("\n").replace(/\n{3,}/g, "\n\n").trim()
}

/**
 * 把 HTML（含浏览器复制出的不规范片段）转换成干净的 Markdown。
 * 供 A02 和后续 A03 共用。
 */
function htmlToMarkdown(rawHTML) {
  const domTree = parseHTMLTree(rawHTML)
  const initialState = {
    inHeading: false,
    inLink: false,
    inTableCell: false,
    listDepth: 0,
    isBold: false,
    isItalic: false,
    isStrike: false,
  }
  const rawMarkdown = renderChildrenToMarkdown(domTree, initialState)
  return cleanMarkdownLines(rawMarkdown)
}

function renderNodeToPlainText(node, listDepth) {
  if (node.type === "text") {
    return node.value.replace(/[ \t\n\f\r]+/g, " ")
  }
  if (isHiddenElement(node)) return ""

  const tagName = node.tag
  if (tagName === "br") return "\n"
  if (tagName === "hr") return "\n\n---\n\n"
  if (tagName === "img") return String(node.attrs.alt || "").trim()
  if (tagName === "input") return ""

  if (tagName === "pre") {
    const codeChild = node.children.find((c) => c.type === "element" && c.tag === "code")
    const rawCode = extractRawPreText(codeChild || node).replace(/^\n/, "").replace(/\n$/, "")
    return rawCode ? `\n\n${rawCode}\n\n` : ""
  }

  if (tagName === "table") {
    const tableRows = collectTableRows(node)
    if (tableRows.length === 0) return ""
    const lines = tableRows.map((rowInfo) =>
      rowInfo.cells
        .map((cellNode) => cellNode.children.map((c) => renderNodeToPlainText(c, listDepth)).join("").replace(/\s+/g, " ").trim())
        .join("\t")
    )
    return `\n\n${lines.join("\n")}\n\n`
  }

  if (tagName === "ul" || tagName === "ol") {
    const isOrdered = tagName === "ol"
    let itemNumber = isOrdered ? (parseInt(node.attrs.start, 10) || 1) : 1
    const indentPrefix = "  ".repeat(listDepth)
    const lines = []
    for (const childNode of node.children) {
      if (childNode.type !== "element" || isHiddenElement(childNode)) continue
      if (childNode.tag === "ul" || childNode.tag === "ol") {
        const subText = renderNodeToPlainText(childNode, listDepth + 1).trim()
        if (subText) lines.push(subText)
        continue
      }
      if (childNode.tag !== "li") continue
      const nestedParts = []
      const mainParts = []
      for (const liChild of childNode.children) {
        if (liChild.type === "element" && (liChild.tag === "ul" || liChild.tag === "ol")) {
          const subText = renderNodeToPlainText(liChild, listDepth + 1).trim()
          if (subText) nestedParts.push(subText)
        } else {
          mainParts.push(renderNodeToPlainText(liChild, listDepth + 1))
        }
      }
      const itemBody = mainParts.join("").replace(/\n{3,}/g, "\n\n").trim()
      const marker = isOrdered ? `${itemNumber++}. ` : "- "
      if (itemBody) lines.push(`${indentPrefix}${marker}${itemBody}`)
      if (nestedParts.length > 0) lines.push(nestedParts.join("\n"))
    }
    return lines.length ? `\n\n${lines.join("\n")}\n\n` : ""
  }

  const innerText = node.children.map((childNode) => renderNodeToPlainText(childNode, listDepth)).join("")
  if (tagName in HTML_HEADING_LEVELS || tagName === "p" || tagName === "blockquote" || tagName === "div"
    || tagName === "section" || tagName === "article" || tagName === "main" || tagName === "header"
    || tagName === "footer" || tagName === "aside" || tagName === "figcaption" || tagName === "dt" || tagName === "dd") {
    const trimmedBlock = innerText.trim()
    return trimmedBlock ? `\n\n${trimmedBlock}\n\n` : ""
  }
  return innerText
}

/**
 * 去掉 HTML 标签只留文字，保留段落、换行、列表和表格的基本结构。
 */
function htmlToPlainText(rawHTML) {
  const domTree = parseHTMLTree(rawHTML)
  const rawText = domTree.children.map((childNode) => renderNodeToPlainText(childNode, 0)).join("")
  return rawText
    .split("\n")
    .map((lineText) => (/^ {2,}/.test(lineText) ? lineText.replace(/[ \t]+$/, "") : lineText.trim()))
    .join("\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim()
}

/** @type {import("./qduo").Plugin} */
module.exports = {
  actions: {
    async markdownToRichText(input, qduo) {
      const sourceText = String(input.text || "")
      if (!sourceText.trim()) {
        throw new Error(localizedText(input.locale, "选中的文字是空的", "The selection is empty"))
      }
      qduo.ui.addButton({
        title: localizedText(input.locale, "复制 HTML", "Copy HTML"),
        action: "copyHTML",
      })
      return { type: "markdown", text: sourceText }
    },

    async copyHTML(input, qduo, data) {
      const htmlSource = (data && typeof data.html === "string")
        ? data.html
        : markdownToHTML(input.text)
      await qduo.copy(htmlSource)
      return null
    },

    async htmlToMarkdown(input, qduo) {
      const convertedText = htmlToMarkdown(input.text)
      if (!convertedText) {
        throw new Error(localizedText(input.locale, "这段 HTML 里没有可转换的文字", "There is no text to convert in this HTML"))
      }
      qduo.ui.addButton({
        title: localizedText(input.locale, "去掉标签", "Plain Text"),
        action: "htmlToText",
      })
      return convertedText
    },

    async htmlToText(input) {
      const plainText = htmlToPlainText(input.text)
      if (!plainText) {
        throw new Error(localizedText(input.locale, "这段 HTML 里没有文字", "There is no text in this HTML"))
      }
      return plainText
    },
  },
}
