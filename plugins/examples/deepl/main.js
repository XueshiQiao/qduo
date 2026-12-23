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

/** Messages in QDuo's interface language. Translator calls carry no
 *  language (the API gives it only to actions), so they are in English. */
function say(locale, english, chinese) {
  return /^zh/i.test(locale || '') ? chinese : english
}

async function translate(qduo, text, to, from, signal, locale) {
  const key = await qduo.secrets.get('apiKey')
  if (!key) throw new Error(say(locale, 'Add your DeepL API key in the plugin settings', '请在插件设置里填写 DeepL API Key'))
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
  if (response.status === 403) throw new Error(say(locale, 'DeepL refused the API key (403): check it in the plugin settings',
                                                         'DeepL 拒绝了这个 API Key（403），请在插件设置里检查'))
  if (response.status === 456) throw new Error(say(locale, 'The DeepL quota for this month is used up (456)', '这个月的 DeepL 额度用完了（456）'))
  if (!response.ok) throw new Error(say(locale, 'DeepL answered ', 'DeepL 返回了 ') + response.status)
  const data = await response.json()
  return data.translations.map(t => t.text).join('\n')
}

/** @type {import("../../../sdk/typescript/qduo").Plugin} */
module.exports = {
  actions: {
    translate: (input, qduo) => translate(qduo, input.text, autoTarget(input.text), null, input.signal, input.locale)
  },
  services: {
    translators: {
      deepl: (request, qduo) => translate(qduo, request.text, request.to, request.from, request.signal)
    }
  }
}
