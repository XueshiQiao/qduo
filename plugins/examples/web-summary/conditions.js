// When the "Summarize page" action shows up. Runs in a separate, empty
// JavaScript world: no network, no timers, no memory between calls.

/** @type {import("../../../sdk/typescript/qduo").Conditions} */
module.exports = {
  // "https://example.com/page", or just "example.com".
  isWebAddress: (sel) => /^(https?:\/\/\S+|[a-z0-9-]+(\.[a-z0-9-]+)+(:\d+)?(\/\S*)?)$/i.test(sel.text.trim())
}
