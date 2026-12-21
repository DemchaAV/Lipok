// Which turn is the user's own. The engine names where a prompt came from when it is submitted, but
// not when its turn starts, and a prompt can wait behind a running turn. So the prompts are kept, and
// a turn that starts is matched with them by its text. A match in doubt is nobody's.

/** Origins (`prompt.submit`'s `e.origin.kind`) of what a person sent: `composer` is Enter at the
 *  terminal, `bridge` a phone or the web. `sdk` is a program that hosts the session: what the desktop
 *  app may use for typed text, and for prompts of its own: those open with a tag, such as
 *  <system-reminder>, or are the sentence it sends after a reset. */
const PERSON = ['composer', 'bridge', 'sdk']
const HOST_PROMPT = /^\s*(<[a-z][a-z-]*[\s>]|I hit my usage limit while you were working)/
const KEPT = 50

/** Whether a person sent the prompt `e` of a `prompt.submit`. */
export const isPerson = (e) => PERSON.includes(e.origin?.kind) && e.isMeta !== true
  && !(e.origin.kind === 'sdk' && HOST_PROMPT.test(e.text))

/** Notes the prompt `e` in `prompts`, and returns the note. */
export function addPrompt(prompts, e) {
  const prompt = { text: e.text.trim(), isPerson: isPerson(e), suspension: null, isEntering: false,
    hasOtherText: e.command !== undefined || (e.attachments?.length ?? 0) > 0 }
  prompts.push(prompt)
  if (prompts.length > KEPT) prompts.shift()
  return prompt
}

/** The person's prompt that a turn with `text` starts with, taken out of `prompts`; null when there is
 *  none, or when another sender's prompt says the same. A prompt sent while nothing ran starts its turn
 *  before its `next` resolves (`isEntering`): when no other sender's does so too, that is enough for a slash
 *  command, whose turn may have another text, and for an image, which has none. */
export function takePrompt(prompts, text) {
  const said = text.trim()
  let same = said === '' ? [] : prompts.filter((p) => p.text === said)
  if (same.length === 0) {
    same = prompts.filter((p) => p.isEntering)
    if (same.length === 0 || same.some((p) => p.isPerson && !p.hasOtherText)
      || (said === '' && same.some((p) => p.text !== ''))) return null
  }
  const isClear = same.every((p) => p.isPerson)
  for (const p of isClear ? [same.at(-1)] : same) prompts.splice(prompts.indexOf(p), 1)
  return isClear ? same.at(-1) : null
}
