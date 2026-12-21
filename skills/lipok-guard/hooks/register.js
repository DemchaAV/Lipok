// Lipok's usage guard inside Claude Code: tells the guard's core how much of the plan's usage limits
// is spent, reads what the core says may be done, and shows when it cannot do either. It stops
// nothing. A session that Lipok does not run is left alone: its registry file is looked for, and
// that is all. The contract is docs/usage-guard/core.md.
//
// Readings cost no model request: `$.session.usage()` after a response of this session's own, and,
// when there has been none for a while, the app's `get_usage` tool from a timer.
//
// The raw account goes into the message of `publish` and nowhere else.
import { accountId, readGate } from './gate.js'
import { fromApp, fromUsage } from './readings.js'
import { isSessionId, runningSession } from './session.js'
import { usageGuard } from './command.js'

const TICK_MS = 4 * 60_000      // the timer; a reading counts for 15 minutes
const FIRST_TICK_MS = 10_000    // the first one, when the app's tools have had time to connect
const SAME_MS = 60_000          // how often readings that say the same are published
const RETRY_MS = 20_000
const RETRIES = 3               // failures in a row before it is said, and left to the timer
const REREAD_MS = 30
const SOON_MS = 1

const REASONS = {
  'no-lipok': 'the lipok skill is not beside lipok-guard',
  'no-python': 'Python 3 was not found',
  'no-answer': 'lipok.py usage-guard gives no answer',
  locked: 'its files stay locked by another process',
  failed: 'lipok.py usage-guard cannot read or write its files',
}

let ours = false        // whether Lipok ran this session when it was last looked up
let responseAt = 0      // when the newest model response of this session began
let latest = null       // the newest response reading, { source, at, raw, account, worked }
let published = null    // the last response reading the core answered
let guard               // the core's word for its switch: on, off, unset, unusable
const waiting = new Map()   // source -> the reading to publish next
let running = false     // a command of this session runs, or is about to
let failures = 0
let retry = null
let shown = null        // the text of the status line; null: not known, a copy before a reload may have set it
let ticker = null

/** A file's text, undefined when there is none. A file being replaced can be refused for an instant:
 *  it is read again, and one that stays refused is an error, not a missing file. */
async function readText($, path) {
  for (let i = 0; i < 3; i++) {
    try { return await $.fs.read(path) } catch { /* missing, or refused for now */ }
    if (!(await $.fs.exists(path).catch(() => true))) return undefined
    await $.clock.sleep(REREAD_MS)
  }
  throw new Error('refused')
}

async function lipokHome($) {
  const home = await $.env.get('LIPOK_HOME')
  if (home !== undefined) return home
  // as Python finds it: Git Bash sets HOME on Windows too, in a form of its own
  const { platform } = await $.session.info()
  const user = platform === 'windows' ? await $.env.get('USERPROFILE') : await $.env.get('HOME')
  return `${user}/.lipok`
}

/** The id the registry would have this session under: the desktop app's, else the engine's. */
async function ownId($) {
  const own = await $.session.id()
  const host = await $.env.get('CLAUDE_CODE_HOST_SESSION_ID')
  if (!host) return own
  // A Claude that a session's tool started inherits its variables, and is not that session.
  const parent = (await $.env.get('CLAUDE_CODE_CHILD_SESSION')) && (await $.env.get('CLAUDE_CODE_SESSION_ID'))
  return parent && parent !== own ? own : host
}

/** This session's id when Lipok runs it now, null when not, undefined when that cannot be read now
 *  (`ours` stays as it was). The Manager registers a worker after its
 *  first line, and a session can end, so it is looked up again every time. */
async function lipokSession($) {
  try {
    const own = await ownId($)
    const text = isSessionId(own) ? await readText($, `${await lipokHome($)}/sessions/${own}.json`) : undefined
    ours = text !== undefined && runningSession(text, own) !== null
    return ours ? own : null
  } catch {
    return undefined
  }
}

/** The gate now of `account`, an id, else of the one this session runs on: readGate's answer, never
 *  an exception. */
async function currentGate($, account) {
  const now = await $.clock.now()
  try {
    const id = account ?? await accountId(await $.env.get('CLAUDE_CODE_ACCOUNT_UUID'))
    return readGate(await readText($, `${await lipokHome($)}/usage/claude/${id}/gate.json`), now)
  } catch {
    return readGate(undefined, now)
  }
}

/** The one visible sign: a status line that says why the guard cannot act; undefined takes it off. */
function show($, why) {
  const text = why === undefined ? undefined : `Lipok usage guard cannot act: ${why}`
  if (text === shown) return
  shown = text
  $.ui.status(text)
}

const saysTheSame = (a, b) => a.account === b.account && JSON.stringify(a.raw) === JSON.stringify(b.raw)

/** Whether `latest` is worth a command now, and not only at the next tick. */
function isDue() {
  if (guard === 'off' || guard === 'unset') return false
  if (published === null) return true
  return !saysTheSame(latest, published) || latest.at - published.at >= SAME_MS
}

/** Runs `work` outside the hook that asks for it. */
const soon = ($) => { $.clock.after(SOON_MS, () => void work($)) }

const retryLater = ($) => { retry ??= $.clock.after(RETRY_MS, () => { retry = null; void work($) }) }

/** Publishes what waits, one command at a time; what comes meanwhile is published after it. */
async function work($) {
  if (running) return
  running = true
  try {
    for (;;) {
      const session = await lipokSession($)
      if (session === undefined) {
        if (ours) retryLater($)
        return
      }
      if (session === null) {
        waiting.clear()
        latest = null
        if (shown !== null) show($, undefined)
        return
      }
      const [reading] = waiting.values()
      if (reading === undefined) return
      if (!(await publish($, session, reading))) return
    }
  } catch { /* the next response or tick tries again */ } finally {
    running = false
  }
}

/** Publishes one reading; whether to go on with the next. */
async function publish($, session, reading) {
  const { account } = reading
  const at = new Date(reading.at).toISOString()
  const answer = await usageGuard($, 'publish', {
    provider: 'claude', source: reading.source, measured_at: at, raw: reading.raw, session,
    ...(account === undefined ? {} : { account }),
    ...(reading.worked ? { worked_at: at } : {}),
  }, await lipokHome($))
  const isMissing = answer.reason === 'no-lipok' || answer.reason === 'no-python'
  if (isMissing || ['locked', 'failed', 'no-answer'].includes(answer.reason)) {
    failures += 1
    if (isMissing || failures >= RETRIES) show($, REASONS[answer.reason])
    else retryLater($)
    return false
  }
  failures = 0
  if (waiting.get(reading.source) === reading) waiting.delete(reading.source)
  if (reading.source === 'usage') published = reading
  if (answer.ok) guard = answer.guard
  // what came meanwhile may say the same: then the timer is soon enough
  if (waiting.has('usage') && !isDue()) waiting.delete('usage')
  if (!answer.ok) {
    show($, `a reading was refused (${answer.reason})`)
    return true
  }
  if (waiting.size > 0) return true   // judged after the last one
  if (guard === 'off' || guard === 'unset') {
    show($, undefined)
  } else {
    const gate = await currentGate($, answer.account)
    show($, gate.state === 'UNKNOWN' ? gate.reason : undefined)
  }
  return true
}

/** The timer: a response reading not published yet, and the app's when the session has been idle. */
async function tick($) {
  if (!running && (await lipokSession($))) {
    failures = 0
    const now = await $.clock.now()
    if (latest !== null && latest !== published) waiting.set('usage', latest)
    if (now - responseAt >= TICK_MS) {
      const account = await $.env.get('CLAUDE_CODE_ACCOUNT_UUID')
      const raw = await $.mcp.call('ccd_session_mgmt', 'get_usage', {}).then(fromApp, () => null)
      if (raw !== null) waiting.set('get_usage', { source: 'get_usage', at: now, raw, account, worked: false })
    }
  }
  await work($)
}

/** After a response to a request of this session's own, a subagent's too: what it said of the limits.
 *  `began` is when it began, which is when the limits come. Of two at once, `usage()` holds what the
 *  one that began last said; if that one has not ended yet, the time given here is too early, which
 *  does less harm than one too late. */
async function responded($, began) {
  responseAt = Math.max(responseAt, began ?? 0)
  const at = responseAt
  const raw = fromUsage(await $.session.usage())
  if (raw === null || at === 0) return
  const account = await $.env.get('CLAUDE_CODE_ACCOUNT_UUID')
  latest = { source: 'usage', at, raw, account, worked: true }
  if (!isDue()) return
  waiting.set('usage', latest)
  if (failures === 0) soon($)   // else the retry or the timer takes it along
}

export function register(on) {
  on('session.start', ($, e, next) => {
    ticker?.cancel()
    ticker = $.clock.every(TICK_MS, () => void tick($).catch(() => {}))
    $.clock.after(FIRST_TICK_MS, () => void tick($).catch(() => {}))
    soon($)
    return next(e)
  })

  on('turn.step', async function* ($, e, next) {
    // A step the guard answers by itself belongs here, before `next`: it is no response of the model.
    if (!ours) {
      const response = yield* next(e)
      soon($)   // Lipok may have registered the session meanwhile
      return response
    }
    const stream = next(e)
    let began = null
    let isAnswering = false
    for await (const chunk of stream) {
      // chunks of the engine's own come first, and may be of attempts that failed and are tried again;
      // after an attempt that failed in the middle of its answer the time is that of the attempt
      if (!isAnswering) began = $.clock.now().catch(() => 0)
      isAnswering ||= chunk.kind !== 'engine'
      yield chunk
    }
    const response = await stream.result
    // without usage it was no answer of the model: a failed request, or one another mod answered
    if (response.usage) await responded($, await began).catch(() => {})
    return response
  })
}
