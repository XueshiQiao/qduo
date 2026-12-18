// Summarize a web page: the selected address, or the page the browser shows.
// Shows: `when` with conditions.js, the browser context, fetch, ai.stream into
// the panel, and a button under the result that starts a new call.

function pageAddress(input) {
  const selected = input.text.trim()
  if (/^https?:\/\/\S+$/i.test(selected)) return selected
  if (input.browser && input.browser.url) return input.browser.url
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

function language(input, qduo) {
  const chosen = qduo.preferences.language
  return chosen && chosen !== 'auto' ? chosen : input.locale
}

/** @type {import("../../../sdk/typescript/qduo").Plugin} */
module.exports = {
  actions: {
    summarize: async (input, qduo) => {
      const address = pageAddress(input)
      if (!address) throw new Error('Select a web address, or select text on a page in your browser')
      qduo.ui.progress('Reading ' + address)
      const response = await fetch(address, { headers: { Accept: 'text/html' }, signal: input.signal })
      if (!response.ok) throw new Error('The page answered ' + response.status)
      const text = htmlToText(await response.text()).slice(0, 20000)
      if (!text) throw new Error('The page has no readable text')

      let summary = ''
      const stream = qduo.ai.stream({
        system: 'Summarize the web page for a busy reader: a one-line gist, then up to five short bullet points. Answer in ' + language(input, qduo) + '.',
        text: 'Page: ' + address + '\n\n' + text
      })
      for await (const chunk of stream) {
        summary = chunk.text
        qduo.ui.set(summary)
      }
      qduo.ui.addButton({ title: 'Copy summary', action: 'copySummary', data: { summary } })
      return undefined // keep what the panel shows
    },

    /** The button's call: a new call with the summary as its data. */
    copySummary: async (input, qduo, data) => {
      await qduo.copy(data.summary)
      qduo.ui.notify('Summary copied')
      return null
    }
  }
}
