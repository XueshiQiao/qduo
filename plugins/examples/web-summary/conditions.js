// When the "Summarize page" action shows up. Runs in a separate, empty
// JavaScript world: no network, no timers, no memory between calls.

/** @type {import("../../../sdk/typescript/qduo").Conditions} */
module.exports = {
  isWebAddress: (sel) => /^https?:\/\/\S+$/i.test(sel.text.trim())
}
