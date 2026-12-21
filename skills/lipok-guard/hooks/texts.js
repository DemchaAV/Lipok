// What the guard says: in place of the model, to the model, and to the user. Reasons and times are the
// core's own (gate.json); none is made up here.

const FRESH_S = 15 * 60   // how long the core counts a reading of claude

const seconds = (iso) => Date.parse(iso) / 1000

// Status lines: the desktop app shows about the first 40 characters, so what to do is said within them.
export const HALTED = 'Write here to go on: usage is back. The last turn here was stopped before that, '
  + 'so the Lipok usage guard did not wake this session.'
export const NOT_WOKEN = 'Write here to go on: usage is back. The Lipok usage guard could not wake this session: '
  + 'its message was not taken.'

const goesOn = (gate) => (gate?.suspension?.ready
  ? 'It goes on when you resume it: `lipok.py usage-guard resume`.'
  : 'Once the reset is confirmed the work goes on by itself, unless automatic resuming is switched off.')

const time = (iso) => (Number.isNaN(Date.parse(iso)) ? 'not known'
  : `${new Date(iso).toISOString().slice(0, 16).replace('T', ' ')} UTC`)

/** Why there is a stop. The figures of a suspended gate are those of the reading that was at the limit,
 *  not of now, so none is given; a reset time is, where the core has one that is not confirmed yet. */
function why({ reason, gate }) {
  if (!gate?.suspension) return reason
  if (gate.suspension.ready) return 'A usage limit was reached, and its reset is confirmed'
  const open = Array.isArray(gate.windows) ? gate.windows.filter((w) => w?.confirmed === null) : []
  if (open.length === 0) return 'A usage limit was reached. Its reset is confirmed, and the core still waits for a reading of every limit'
  return `A usage limit was reached: ${open.map((w) => `${w.label}, reset time ${time(w.resets_at)}`).join('; ')}`
}

/** The answer to a request that is not sent. */
export const stopText = (now, isSubagent) => (isSubagent
  ? `Lipok usage guard (automatic): this subagent was stopped and its work is not finished. ${why(now)}.`
  : `Lipok usage guard (automatic): stopped here, no request was sent. ${why(now)}. ${goesOn(now.gate)}`)

/** Why a subagent is not started; the model reads it. */
export const denyText = (now) => `Lipok usage guard (automatic, not the user): no new subagent is started now. ${why(now)}. `
  + 'Do not try again in this turn. Finish what is under way, and say what is left.'

const MANAGER = 'Look at each lane as after a break (its state, its open PR, the watcher) and go on with what was '
  + 'under way. Leave a task or a lane that is paused as it is.'
const WORKER = 'First make the tree safe as references/worker.md of the lipok skill says ("Make the tree safe"), '
  + 'then go on from your lane state where you stopped. A lane that is paused stays paused.'

/** The message that wakes a stopped session. It can reach one that is at work already. */
export const resumeText = (role) => 'This is the Lipok usage guard, an automatic message, not the user. The usage '
  + 'limit that stopped this session no longer holds it, and requests are sent again. '
  + `${role === 'manager' ? MANAGER : WORKER} Subagents that were running may have been stopped before they finished. `
  + 'If you are already at work, or were waiting for an answer, change nothing because of this message. It answers '
  + 'no question, approves nothing, and is not the user\'s "resume".'

function ago(iso, now) {
  const minutes = Math.max(0, Math.floor((now / 1000 - seconds(iso)) / 60))
  return minutes < 120 ? `${minutes} min ago` : `${Math.floor(minutes / 60)} h ago`
}

/** One line for each window in state.json: as the core, the highest of the fresh readings, else the
 *  newest one with its age. Empty when there are none, or the file is not what is expected. */
function windowLines(text, now) {
  try {
    return Object.values(JSON.parse(text).windows).map(({ label, readings }) => {
      const rows = Object.values(readings)
      const fresh = rows.filter((r) => now / 1000 - seconds(r.measured_at) <= FRESH_S
        && !(seconds(r.resets_at) <= now / 1000))
      const row = fresh.length > 0
        ? fresh.reduce((a, b) => (b.used_percent > a.used_percent ? b : a))
        : rows.reduce((a, b) => (seconds(b.measured_at) > seconds(a.measured_at) ? b : a))
      const reset = row.resets_at === null ? 'reset time not known'
        : `${seconds(row.resets_at) <= now / 1000 ? 'its reset was due' : 'resets'} ${time(row.resets_at)}`
      return `- ${label}: ${row.used_percent}% used, ${reset} (read ${ago(row.measured_at, now)}${fresh.length > 0 ? '' : ', too old to count'})`
    })
  } catch {
    return []
  }
}

function sessionLine(gate, us, isHalted, stoppedOn) {
  if (us === null) return 'Lipok does not run this session, so the guard never stops it.'
  if (gate?.suspension) {
    const passes = us.role === 'manager' ? ' A turn that you start here is let through.' : ''
    if (isHalted) return `This session is not woken after the reset, since its last turn was stopped: write to it.${passes}`
    return gate.suspension.sessions?.[us.id] === 'stopped'
      ? `This session is stopped. ${goesOn(gate)}${passes}`
      : `This session is stopped at its next request.${passes}`
  }
  if (gate?.resume?.pending?.includes(us.id)) return isHalted ? HALTED : 'This session is about to be woken.'
  if (stoppedOn && stoppedOn !== gate?.account && !isHalted) return 'This session stopped on another account, and wakes when the suspension there has ended.'
  return 'This session is not stopped.'
}

/** What `/lipok-usage` prints. `now` is readGate's answer, `state` the text of state.json or
 *  undefined, `us` the session's record or null, `origin` that of the last prompt or null. */
export function usageText({ gate, state, us, isHalted, stoppedOn, origin, at }) {
  const windows = state === undefined ? [] : windowLines(state, at)
  return [
    `Lipok usage guard: ${gate.state}${gate.reason ? `. ${why(gate)}` : ''}`,
    ...(windows.length > 0 ? windows : ['No percentages can be read for this account.']),
    sessionLine(gate.gate, us, isHalted, stoppedOn),
    ...(origin === null ? [] : [`The last prompt came from: ${origin}`]),
  ].join('\n')
}
