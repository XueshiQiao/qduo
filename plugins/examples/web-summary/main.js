// Summarize a web page: the selected address, or the page the browser shows.
// Shows: `when` with conditions.js, the browser context, fetch, ai.stream into
// the panel, and a button under the result that starts a new call.

/** The page to summarize. QDuo hands over complete addresses: the selection
 *  if it is one (a bare "example.com" already made "http://example.com"),
 *  addresses found in the text, and in a browser the page being shown. The
 *  text itself is only looked at when QDuo gave nothing (`cli plugin run`). */
function pageAddress(input) {
  const links = (input.links && input.links.inText) || []
  if (links.length > 0) return links[0]
  if (input.browser && input.browser.url) return input.browser.url
  const selected = input.text.trim()
  const full = selected.match(/https?:\/\/[^\s<>"'）)】」]+/i)
  if (full) return full[0]
  if (/^[a-z0-9-]+(\.[a-z0-9-]+)+(:\d+)?(\/\S*)?$/i.test(selected)) return 'https://' + selected
  return null
}

/** The readable text of an HTML page: no scripts, styles or tags. */
function htmlToText(html) {
  return html
    .replace(/<(script|style|noscript|svg)[\s\S]*?<\/\1>/gi, ' ')
    .replace(/<br\s*\/?>|<\/(p|div|li|h[1-6]|tr)>/gi, '\n')
    .replace(/<[^>]+>/g, ' ')
    .replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;/g, "'")
    .split('\n')
    .map(line => line.replace(/[ \t]+/g, ' ').trim())
    .filter(line => line.length > 0)
    .join('\n')
}

/** Messages in QDuo's interface language (`input.locale`), Chinese or English. */
function say(input, english, chinese) {
  return /^zh/i.test(input.locale || '') ? chinese : english
}

function language(input, qduo) {
  const chosen = qduo.preferences.language
  return chosen && chosen !== 'auto' ? chosen : input.locale
}

/** @type {import("../../../sdk/typescript/qduo").Plugin} */
module.exports = {
  actions: {
    summarize: async (input, qduo) => {
      const address = pageAddress(input)
      if (!address) throw new Error(say(input, 'Select a web address, or select text on a page in your browser',
                                        '请选中一个网址，或者在浏览器里选中网页上的文字'))
      qduo.ui.progress(say(input, 'Reading ', '正在读取 ') + address)
      const response = await fetch(address, { headers: { Accept: 'text/html' }, signal: input.signal })
      if (!response.ok) throw new Error(say(input, 'The page answered ', '网页返回了 ') + response.status)
      const text = htmlToText(await response.text()).slice(0, 20000)
      if (!text) throw new Error(say(input, 'The page has no readable text', '这个网页没有可读的文字'))

      let summary = ''
      const stream = qduo.ai.stream({
        system: 'Summarize the web page for a busy reader: a one-line gist, then up to five short bullet points. Answer in ' + language(input, qduo) + '.',
        text: 'Page: ' + address + '\n\n' + text
      })
      for await (const chunk of stream) {
        summary = chunk.text
        qduo.ui.set(summary)
      }
      qduo.ui.addButton({ title: say(input, 'Copy summary', '复制总结'), action: 'copySummary', data: { summary } })
      return undefined // keep what the panel shows
    },

    /** The button's call: a new call with the summary as its data. */
    copySummary: async (input, qduo, data) => {
      await qduo.copy(data.summary)
      qduo.ui.notify(say(input, 'Summary copied', '总结已复制'))
      return null
    }
  }
}
