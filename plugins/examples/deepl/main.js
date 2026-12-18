// DeepL: an action ("translate the selection") and a translation engine for
// QDuo's system translation. Shows: a secret preference, fetch to a listed
// host, an abort signal, and errors the user can act on.

/** @type {Record<string, string>} QDuo's language codes → DeepL's. */
const DEEPL = {
  zh: 'ZH', 'zh-Hans': 'ZH-HANS', 'zh-Hant': 'ZH-HANT', 'zh-TW': 'ZH-HANT',
  en: 'EN-US', 'en-US': 'EN-US', 'en-GB': 'EN-GB', ja: 'JA', ko: 'KO', de: 'DE',
  fr: 'FR', es: 'ES', it: 'IT', pt: 'PT-PT', 'pt-BR': 'PT-BR', ru: 'RU'
}

/** Chinese text goes to English, everything else to Chinese. */
function autoTarget(text) {
  return /[\u3400-\u9fff]/.test(text) ? 'en' : 'zh-Hans'
}

async function translate(qduo, text, to, from, signal) {
  const key = await qduo.secrets.get('apiKey')
  if (!key) throw new Error('Add your DeepL API key in the plugin settings')
  const base = qduo.preferences.endpoint || (key.endsWith(':fx') ? 'https://api-free.deepl.com' : 'https://api.deepl.com')
  const body = { text: [text], target_lang: DEEPL[to] || to.toUpperCase() }
  if (from) body.source_lang = (DEEPL[from] || from).split('-')[0]
  if (qduo.preferences.formality && qduo.preferences.formality !== 'default') body.formality = qduo.preferences.formality

  const response = await fetch(base + '/v2/translate', {
    method: 'POST',
    headers: { Authorization: 'DeepL-Auth-Key ' + key, 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
    signal
  })
  if (response.status === 403) throw new Error('DeepL refused the API key (403): check it in the plugin settings')
  if (response.status === 456) throw new Error('The DeepL quota for this month is used up (456)')
  if (!response.ok) throw new Error('DeepL answered ' + response.status)
  const data = await response.json()
  return data.translations.map(t => t.text).join('\n')
}

/** @type {import("../../../sdk/typescript/qduo").Plugin} */
module.exports = {
  actions: {
    translate: (input, qduo) => translate(qduo, input.text, autoTarget(input.text), null, input.signal)
  },
  services: {
    translators: {
      deepl: (request, qduo) => translate(qduo, request.text, request.to, request.from, request.signal)
    }
  }
}
