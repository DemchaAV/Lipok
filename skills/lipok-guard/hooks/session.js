// Which session this is, and whether Lipok runs it: its record in the registry, sessions/<id>.json,
// checked as lipok_state.py's session_path and read_session check it.

const NAME = /^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,199}$/
const RESERVED = /^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)/i
const TEXT = ['id', 'role', 'project', 'folder', 'registered', 'last_seen']
const TEXT_OR_NULL = ['task', 'lane', 'ended']

const isText = (v) => typeof v === 'string' && v !== ''

/** Whether `id` can be the name of a session's file. */
export const isSessionId = (id) => typeof id === 'string' && NAME.test(id) && !id.endsWith('.') && !RESERVED.test(id)

/** The record in `text` when it is a valid one of session `id` that has not ended, else null. */
export function runningSession(text, id) {
  let rec
  try { rec = JSON.parse(text) } catch { return null }
  if (typeof rec !== 'object' || rec === null || rec.schema !== 1 || rec.id !== id) return null
  if (!TEXT.every((k) => isText(rec[k]))) return null
  if (!TEXT_OR_NULL.every((k) => rec[k] === null || isText(rec[k]))) return null
  return rec.ended === null ? rec : null
}
