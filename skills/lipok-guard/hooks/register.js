// Lipok's usage guard inside Claude Code: tells the guard's core how much of the plan's usage limits
// is spent, and does what the core says: while the account is suspended it answers the session's
// requests itself, so none is sent, starts no subagent, reports that the session stopped, and wakes
// it when the suspension has ended. It shows when it cannot act. A session that Lipok does not run is
// left alone: its registry file is looked for, and that is all, but for the command `/lipok-usage`,
// which only reads. The contract is docs/usage-guard/core.md, the user's text ../README.md.
//
// Readings cost no model request: `$.session.usage()` after a response of this session's own, and,
// when there has been none for a while, the app's `get_usage` tool from a timer.
//
// The raw account goes into the message of `publish` and nowhere else.
import { accountId, readGate } from './gate.js'
import { fromApp, fromUsage } from './readings.js'
import { isSessionId, runningSession } from './session.js'
import { usageGuard } from './command.js'
import { addPrompt, takePrompt } from './prompts.js'
import { HALTED, NOT_WOKEN, denyText, resumeText, stopText, usageText } from './texts.js'

const TICK_MS = 4 * 60_000      // the timer; a reading counts for 15 minutes
const FIRST_TICK_MS = 10_000    // the first one, when the app's tools have had time to connect
const SAME_MS = 60_000          // how often readings that say the same are published
const LOOK_MS = 30_000          // how often gate.json is looked at for a resume of this session
const RETRY_MS = 20_000
const RETRIES = 3               // failures in a row before it is said, and left to the timer
const REREAD_MS = 30
const SOON_MS = 1
// One name for the mods of all sessions: a claim belongs to its holder, and `take` marks each session
// by itself. With a name of its own each would keep the others waiting.
const HOLDER = 'lipok-guard'
const COMMAND = 'lipok-usage'

const REASONS = {
  'no-lipok': 'the lipok skill is not beside lipok-guard',
  'no-python': 'Python 3 was not found',
  'no-answer': 'lipok.py usage-guard gives no answer',
  locked: 'its files stay locked by another process',
  failed: 'lipok.py usage-guard cannot read or write its files',
}

let us = null           // this session's record when Lipok ran it at the last look, else null
let last = null         // the gate as it was last read before a request or a subagent
let turn = null         // the id of the main turn that runs
let worked = null       // the last main turn that had an answer of the model
let passing = null      // { turn, suspension }: the turn the user started during this suspension
const prompts = []      // those submitted whose turn has not started
let origin = null       // where the last one came from
let resumeAt = 0        // no claim before this time
let submitting = null   // the message on its way into the conversation
// What must outlive this copy of the mod, in the engine's store. `report`: { account, suspension }, a
// stop the core has not heard of yet. `stoppedOn`: the account of the last one it has heard of, until
// nothing waits there: after a switch of accounts it is not this session's any more. `isHalted`: the
// last main turn was stopped, and not by the guard. `isTaking`: `take` was asked, and
// the message has not entered the conversation: it may be used up. Until the user writes, that is said.
let kept = {}
let keptFor = null      // the id of the session they belong to
let isRecalled = false  // the store has been read
let isSaved = true
let saving = Promise.resolve()
let responseAt = 0      // when the newest model response of this session began
let latest = null       // the newest response reading, { source, at, raw, account, worked }
let published = null    // the last response reading the core answered
let guard               // the core's word for its switch: on, off, unset, unusable
const waiting = new Map()   // source -> the reading to publish next
let running = false     // a command of this session runs, or is about to
let failures = 0
let retry = null
let problem             // why the guard cannot act
let notice = null       // what the user has to know or do; it goes first
let isFailing = false   // the problem shown is that of a command
let shown = null        // the text of the status line; null: not known, a copy before a reload may have set it
let ticker = null
let looker = null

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

/** This session's record when Lipok runs it now, null when not, undefined when that cannot be read now
 *  (`us` stays as it was). The Manager registers a worker after its
 *  first line, and a session can end, so it is looked up again every time. */
async function lipokSession($) {
  try {
    const own = await ownId($)
    const text = isSessionId(own) ? await readText($, `${await lipokHome($)}/sessions/${own}.json`) : undefined
    us = text === undefined ? null : runningSession(text, own)
    if (us !== null && us.id !== keptFor) {   // another conversation in the same process
      if (keptFor !== null) {
        kept = {}
        isRecalled = false
        latest = published = worked = null
        waiting.clear()
        resumeAt = 0
        submitting = null
        say($, null)
      }
      keptFor = us.id
    }
    return us
  } catch {
    return undefined
  }
}

/** The text of a file of `account`, an id, else of the one this session runs on. */
async function accountFile($, name, account) {
  const id = account ?? await accountId(await $.env.get('CLAUDE_CODE_ACCOUNT_UUID'))
  return readText($, `${await lipokHome($)}/usage/claude/${id}/${name}`)
}

/** The gate now of `account`, or of this session's own: readGate's answer. One that is refused for now
 *  counts as missing. */
async function currentGate($, account) {
  const now = await $.clock.now()
  return readGate(await accountFile($, 'gate.json', account).catch(() => undefined), now)
}

/** The gate of this session's own account, for what is about to be asked; when its file is refused for
 *  now, as it was last read. */
async function ownGate($) {
  const now = await $.clock.now()
  try { last = readGate(await accountFile($, 'gate.json'), now) } catch { last ??= readGate(undefined, now) }
  return last
}

/** The one visible sign, a status line. The desktop app cuts it at about 40 characters. */
function draw($) {
  const text = notice ?? (problem === undefined ? undefined : `Lipok usage guard cannot act: ${problem}`)
  if (text === shown) return
  shown = text
  $.ui.status(text)
}

/** Says why the guard cannot act; undefined takes it off. */
function show($, why) {
  problem = why
  draw($)
}

/** Says what the user has to know or do; null takes it off. */
function say($, text) {
  if (text === notice) return
  notice = text
  draw($)
}

const storeKey = () => `session ${us.id}`

async function recall($) {
  if (isRecalled) return
  const stored = await $.store.get(storeKey())
  kept = { report: null, stoppedOn: null, isHalted: false, isTaking: false, ...stored, ...kept }   // what this copy has learned is newer
  isRecalled = true
}

async function save($) {
  await recall($)
  if (kept.report === null && kept.stoppedOn === null && !kept.isHalted && !kept.isTaking) await $.store.delete(storeKey())
  else await $.store.set(storeKey(), { ...kept })
  isSaved = true
}

/** Changes what is kept: at once here, then in the store, one write after the other. A write that fails
 *  is made again by work(). */
function keep($, fields) {
  Object.assign(kept, fields)
  isSaved = false
  saving = saving.then(() => save($)).catch(() => {})
  return saving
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

/** Does what waits, one command at a time: the report of a stop, readings, the resume of this session.
 *  What comes meanwhile is done after it. */
async function work($) {
  if (running) return
  running = true
  try {
    for (;;) {
      const session = await lipokSession($)
      if (session === undefined) {
        if (us !== null) retryLater($)
        return
      }
      if (session === null) {
        waiting.clear()
        latest = null
        if (shown !== null) {
          say($, null)
          show($, undefined)
        }
        return
      }
      await recall($).catch(() => {})
      if (!isSaved) await keep($, {})
      const [reading] = waiting.values()
      let hasMore
      if (kept.report) hasMore = await report($, session)
      else if (reading !== undefined) hasMore = await publish($, session, reading)
      else hasMore = await resume($, session)
      if (!hasMore) return
    }
  } catch { /* the next response or tick tries again */ } finally {
    running = false
  }
}

/** Whether a command was answered. One that was not is tried again, and after some failures said. */
function isAnswered($, answer) {
  const isMissing = answer.reason === 'no-lipok' || answer.reason === 'no-python'
  if (isMissing || ['locked', 'failed', 'no-answer'].includes(answer.reason)) {
    failures += 1
    if (isMissing || failures >= RETRIES) {
      isFailing = true
      show($, REASONS[answer.reason])
    } else retryLater($)
    return false
  }
  failures = 0
  if (isFailing) show($, undefined)
  isFailing = false
  return true
}

/** Tells the core that this session stopped: only then is it resumed. */
async function report($, session) {
  const sent = kept.report
  const answer = await usageGuard($, 'stopped',
    { provider: 'claude', session: session.id, account: sent.account }, await lipokHome($))
  if (!isAnswered($, answer)) return false
  if (kept.report === sent) await keep($, { report: null, stoppedOn: sent.account })
  return true
}

const isPending = ({ block, gate }) => !block && Array.isArray(gate?.resume?.pending) && gate.resume.pending.includes(us.id)

/** The gate that says this session waits to be woken, or null: of the account it is on, else of the one
 *  it last stopped on. While its own account blocks, it is not woken for another. */
async function pendingGate($) {
  const own = await ownGate($)
  if (own.block) return null
  if (isPending(own)) return own
  if (!kept.stoppedOn) return null
  const there = kept.stoppedOn === own.gate?.account ? own : await currentGate($, kept.stoppedOn)
  if (isPending(there)) return there
  if (there.gate !== null && !there.gate.suspension) await keep($, { stoppedOn: null })
  return null
}

/** Wakes this session, and no other, when it waits for that; whether there is more to do. */
async function resume($, session) {
  const now = await pendingGate($)
  if (now === null) {
    say($, kept.isTaking && submitting === null && !last.block ? NOT_WOKEN : null)
    return false
  }
  // A running turn may be the user's own: when it ends, its reading tells the core that no message is
  // needed. And after a stop by hand the engine takes no prompt of a mod: `take` would use it up.
  if (turn !== null) return false
  if (!isRecalled) {
    isFailing = true
    show($, 'the store Claude Code gives its mods cannot be read')
    return false
  }
  if (kept.isHalted) {
    say($, HALTED)
    return false
  }
  if (await $.clock.now() < resumeAt) return false
  if (latest !== null && latest !== published) {
    waiting.set('usage', latest)
    return true
  }
  const who = { provider: 'claude', account: now.gate.account, holder: HOLDER }
  const home = await lipokHome($)
  const claimed = await usageGuard($, 'claim', who, home)
  if (!isAnswered($, claimed)) return false
  if (claimed.reason === 'claimed') {
    retryLater($)
    return false
  }
  if (!claimed.claim?.sessions.some(({ id }) => id === session.id)) return notNow($)
  if (turn !== null || kept.isHalted) return false   // since it was asked
  const isAgain = kept.isTaking
  if (!isAgain) await keep($, { isTaking: true })
  const taken = await usageGuard($, 'take', { ...who, session: session.id }, home)
  if (taken.reason === 'locked' && !isAgain) await keep($, { isTaking: false })   // nothing was marked
  if (!isAnswered($, taken)) return false
  if (taken.send !== true) {
    if (!isAgain) await keep($, { isTaking: false })
    return notNow($)
  }
  // The message is used up now. A new suspension would only stop it: then this is a stop again.
  const after = await ownGate($)
  if (after.block) {
    await keep($, { report: stopOf(after), isTaking: false })
    return true
  }
  // not awaited: it waits for the session to be idle
  const mine = submitting = {}
  $.prompt.submit({ text: resumeText(session.role) }).then((result) => result?.drop === undefined, () => false)
    .then((hasEntered) => {
      if (submitting !== mine) return   // another conversation since
      submitting = null
      if (hasEntered) void keep($, { isTaking: false })
      else say($, NOT_WOKEN)
    })
  return false
}

/** The core has no message for this session now, though it is named as waiting: asked again later. */
async function notNow($) {
  resumeAt = await $.clock.now() + TICK_MS
  return false
}

/** The timer that finds the end of a suspension. It reads one file. */
async function look($) {
  if (us !== null && !running && (await pendingGate($)) !== null) await work($)
}

const stopOf = ({ gate }) => ({ account: gate.account, suspension: gate.suspension.id })

/** Whether the request `e` belongs to the turn the user started in the Manager's session during this
 *  same suspension. */
const isPassing = (e, { gate }) => us.role === 'manager' && e.agentId === undefined && passing !== null
  && passing.turn === e.turnId && passing.suspension === gate.suspension?.id

/** Whether a compaction, which is a request too but no `turn.step`, may go: one that belongs to the
 *  turn that passes, or that the user asked for in the Manager's session. */
const isOwnCompact = (e, now) => isPassing({ turnId: turn, agentId: e.agentId }, now)
  || (us.role === 'manager' && e.agentId === undefined && e.trigger === 'manual')

/** The text to answer the request `e` with in place of the model, or null when it may be sent. */
async function refusal($, e) {
  await lipokSession($)
  if (us === null) return null
  const now = await ownGate($)
  if (!now.block || isPassing(e, now)) return null
  if (e.agentId === undefined && now.gate.suspension && now.gate.suspension.sessions?.[us.id] !== 'stopped') {
    const stop = stopOf(now)
    if (kept.report?.suspension !== stop.suspension || kept.report.account !== stop.account) {
      await keep($, { report: stop })
    }
    if (failures === 0) soon($)
  }
  return stopText(now, e.agentId !== undefined)
}

/** A whole response with `text`, with no request sent. */
async function* answered(e, text) {
  yield { kind: 'text', index: 0, text }
  yield { kind: 'stop', stopReason: 'end_turn', usage: null }
  return { turnId: e.turnId, index: e.index, answer: text, toolUses: [], stopReason: 'end_turn', usage: null }
}

/** The last main turn was stopped, and the engine may take no prompt of a mod now. Who stopped it does
 *  not matter for that: the user, another session, the app; and in `turn.complete` another plugin's stop
 *  or a refused permission may look the same. */
function halt($) {
  if (us !== null && kept.isHalted !== true) void keep($, { isHalted: true })
}

/** The user has written, or the model has answered: that stop is over, and a lost message is not missed. */
function workGoesOn($) {
  say($, null)
  if (us !== null && (kept.isHalted !== false || kept.isTaking !== false)) void keep($, { isHalted: false, isTaking: false })
}

/** Publishes one reading; whether to go on with the next. */
async function publish($, session, reading) {
  const { account } = reading
  const at = new Date(reading.at).toISOString()
  const answer = await usageGuard($, 'publish', {
    provider: 'claude', source: reading.source, measured_at: at, raw: reading.raw, session: session.id,
    ...(account === undefined ? {} : { account }),
    ...(reading.worked ? { worked_at: at } : {}),
  }, await lipokHome($))
  if (!isAnswered($, answer)) return false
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
 *  does less harm than one too late. `isWork`: false in the turn that passes for the user during a
 *  suspension. The session's own work still waits then, and must not count as gone on. */
async function responded($, began, isWork) {
  responseAt = Math.max(responseAt, began ?? 0)
  const at = responseAt
  const raw = fromUsage(await $.session.usage())
  if (raw === null || at === 0) return
  const account = await $.env.get('CLAUDE_CODE_ACCOUNT_UUID')
  latest = { source: 'usage', at, raw, account, worked: isWork }
  if (!isDue()) return
  waiting.set('usage', latest)
  if (failures === 0) soon($)   // else the retry or the timer takes it along
}

/** What the user asked with `/lipok-usage`: from files alone. */
async function usage($) {
  const session = await lipokSession($)
  if (session) await recall($).catch(() => {})
  return usageText({
    gate: await currentGate($), state: await accountFile($, 'state.json').catch(() => undefined),
    us, isHalted: kept.isHalted === true, stoppedOn: kept.stoppedOn ?? null, origin, at: await $.clock.now(),
  })
}

export function register(on) {
  on('session.start', async ($, e, next) => {
    ticker?.cancel()
    looker?.cancel()
    ticker = $.clock.every(TICK_MS, () => void tick($).catch(() => {}))
    looker = $.clock.every(LOOK_MS, () => void look($).catch(() => {}))
    $.clock.after(FIRST_TICK_MS, () => void tick($).catch(() => {}))
    soon($)
    await $.command.register({
      name: COMMAND, description: 'Shows how much of the plan\'s usage limits is spent, and whether Lipok\'s usage guard stopped this session',
      immediate: true,
    }).catch(() => {})
    return next(e)
  })

  // the text is for the person alone: it goes into no request
  on('command.run', { command: COMMAND }, async ($) => ({ text: await usage($), isTextDisplayOnly: true }))
    .catch(() => ({ text: 'Lipok usage guard: its files cannot be read now.', isTextDisplayOnly: true }))

  on('prompt.submit', async ($, e, next) => {
    const prompt = addPrompt(prompts, e)
    origin = e.origin.kind
    if (prompt.isPerson && (await lipokSession($))) {
      const { block, gate } = await ownGate($)
      if (block) prompt.suspension = gate.suspension?.id ?? null
    }
    if (prompt.isPerson && e.command?.name !== COMMAND) workGoesOn($)
    prompt.isEntering = e.turnId === undefined
    let hasEntered = false
    try {
      const result = await next(e)
      hasEntered = result.drop === undefined
      return result
    } finally {
      prompt.isEntering = false
      if (!hasEntered && prompts.includes(prompt)) prompts.splice(prompts.indexOf(prompt), 1)
    }
  })

  on('turn.start', ($, e, next) => {
    if (e.agentId === undefined) {
      turn = e.turnId
      const prompt = takePrompt(prompts, e.text)
      passing = prompt?.suspension ? { turn, suspension: prompt.suspension } : null
      if (prompt !== null) workGoesOn($)
    }
    return next(e)
  })

  on('turn.complete', ($, e, next) => {
    if (e.agentId === undefined) {
      if (turn === e.turnId) turn = null
      if (e.isAborted) halt($)
      else if (worked === e.turnId) workGoesOn($)
    }
    return next(e)
  })

  on('agent.spawn', async ($, e, next) => {
    await lipokSession($)
    if (us !== null) {
      const now = await ownGate($)
      if (!now.launch) return { deny: denyText(now) }
    }
    return next(e)
  }).catch(($, e, next) => (!next.called && us !== null && last?.launch === false ? { deny: denyText(last) } : next(e)))

  on('session.compact', async ($, e, next) => {
    await lipokSession($)
    if (us !== null) {
      const now = await ownGate($)
      if (now.block && !isOwnCompact(e, now)) return { skip: stopText(now, e.agentId !== undefined) }
    }
    return next(e)
  }).catch(($, e, next) => (!next.called && us !== null && last?.block && !isOwnCompact(e, last)
    ? { skip: stopText(last, e.agentId !== undefined) } : next(e)))

  on('turn.step', async function* ($, e, next) {
    const text = await refusal($, e)
    if (text !== null) return yield* answered(e, text)
    if (us === null) return yield* next(e)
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
    if (response.usage) {
      // a subagent in the Manager's session may be of the turn that passes, or outlive it
      const isWork = us.role !== 'manager' || (e.agentId === undefined && passing?.turn !== e.turnId)
      if (e.agentId === undefined) {
        worked = e.turnId
        // at work again, and not only for the user during a suspension: no message is needed
        if (kept.report && isWork) await keep($, { report: null })
      }
      await responded($, await began, isWork).catch(() => {})
    }
    return response
  }).catch(async function* ($, e, next) {
    // a hook that fails is skipped and the request sent: here the last gate read decides
    if (!next.called && us !== null && last?.block && !isPassing(e, last)) {
      return yield* answered(e, stopText(last, e.agentId !== undefined))
    }
    return yield* next(e)
  })
}
