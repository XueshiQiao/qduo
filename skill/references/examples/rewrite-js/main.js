// Everything a plugin can put in the panel, in one action: a text box with two
// pop-up menus, a result that grows as it arrives, and buttons under it.

const USER_CANCELLED = -32002

/** The box and its menus; null when the user pressed Esc, Cancel or ✕. */
async function askHow(qduo) {
  try {
    return await qduo.ui.input({
      title: 'How should it be rewritten?',
      placeholder: 'For a customer, mention the new date…',
      multiline: true,
      menus: [
        { id: 'tone', title: 'Tone', items: [
          { title: 'As it is', value: 'the tone it has' },
          { title: 'Formal', value: 'a formal tone' },
          { title: 'Friendly', value: 'a warm, friendly tone' },
        ] },
        { id: 'length', title: 'Length', selected: 1, items: [
          { title: 'Shorter', subtitle: 'about half', value: 'about half as long' },
          { title: 'The same', value: 'about as long' },
        ] },
      ],
    })
  } catch (error) {
    if (error.code === USER_CANCELLED) return null
    throw error
  }
}

async function writeAnswer(text, wishes, qduo) {
  let rewritten = ''
  const stream = qduo.ai.stream({
    system: `Rewrite the user's text in ${wishes.tone}, ${wishes.length}. ${wishes.extra}\nAnswer with the text alone.`,
    text,
  })
  for await (const chunk of stream) {
    rewritten = chunk.text
    qduo.ui.set(rewritten)
  }
  qduo.ui.addButton({ title: 'Ask again', action: 'rewrite' })
  qduo.ui.addButton({ title: 'Copy', action: 'copyText', data: { rewritten } })
}

/** @type {import("./qduo").Plugin} */
module.exports = {
  actions: {
    async rewrite(input, qduo) {
      const answer = await askHow(qduo)
      if (!answer) return null // nothing to show: the popup closes
      await writeAnswer(input.text, { ...answer.menus, extra: answer.text.trim() }, qduo)
      return { type: 'keep' } // what qduo.ui.set wrote stays
    },

    /** A button's call is a new one: what it needs comes in `data`. */
    async copyText(input, qduo, data) {
      await qduo.copy(data.rewritten)
      return null
    },
  },
}
