// gate.json, read as docs/usage-guard/core.md says a reader of the file alone must ("gate.json").

const CLOCK_SKEW = 60   // seconds the file may be ahead of the clock

const isObject = (v) => typeof v === 'object' && v !== null && !Array.isArray(v)

/** Whole seconds since the epoch of an ISO time, NaN for anything else. */
const seconds = (iso) => (typeof iso === 'string' ? Math.floor(Date.parse(iso) / 1000) : NaN)

const unknown = (reason, gate = null) => ({ state: 'UNKNOWN', block: false, launch: true, reason, gate })

/**
 * What a caller may do: `{ state, block, launch, reason, gate }`. `text` is the file's content,
 * undefined when there is no file; `now` is milliseconds since the epoch. `gate` is the file's own
 * object, also when it is too old to go by (its `resume` still counts), and null when there is none.
 */
export function readGate(text, now) {
  if (text === undefined) return unknown('there is no gate.json for this account')
  let gate
  try { gate = JSON.parse(text.replace(/^\uFEFF/, '')) } catch { return unknown('gate.json is not JSON') }
  if (!isObject(gate) || gate.schema !== 1) return unknown('gate.json has a schema this mod does not know')
  if (typeof gate.state !== 'string' || typeof gate.block !== 'boolean' || typeof gate.launch !== 'boolean') {
    return unknown('gate.json is damaged')
  }
  const { state, block, launch } = gate
  const reason = typeof gate.reason === 'string' ? gate.reason : ''
  const asWritten = { state, block, launch, reason, gate }
  if ((gate.suspension ?? null) !== null || state === 'DISABLED') return asWritten
  const at = Math.floor(now / 1000)
  if (!(seconds(gate.updated_at) <= at + CLOCK_SKEW)) {
    return unknown('gate.json was written under a clock that was ahead', gate)
  }
  if (gate.fresh_until !== null && !(at <= seconds(gate.fresh_until))) {
    return unknown('the last reading is too old', gate)
  }
  return asWritten
}

/** The id an account's folder has: the first 12 hex digits of the hash of the raw account. */
export async function accountId(raw) {
  const text = (raw ?? '').trim()
  if (text === '') return 'default'
  const hash = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text)))
  return Array.from(hash.slice(0, 6), (b) => b.toString(16).padStart(2, '0')).join('')
}
