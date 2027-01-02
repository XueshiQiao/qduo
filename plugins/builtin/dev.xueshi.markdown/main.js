// QDuo 自带的 Markdown 插件：把 Markdown 转成带格式的文字或 HTML 源码。全在本机完成。
//
// 试一下：<QDuo> cli plugin run . markdownToRichText --text "# 标题\n\n这是**加粗**和[链接](https://example.com)。"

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
  },
}
