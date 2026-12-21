// Runs `lipok.py usage-guard <command>` (docs/usage-guard/core.md, "Commands").

const PROBE = 'print("lipok-guard")'
// The longest the engine lets a command run. One that is killed while it holds the account's lock
// blocks every command of that account for 120 seconds, so this must never be what ends it.
const COMMAND_MS = 600_000

let python   // the interpreter that answered the probe

/** The first of `python` and `python3` that runs: Windows may have a `python3` that is only a stub. */
async function findPython($, cwd) {
  for (const name of ['python', 'python3']) {
    try {
      const { stdout } = await $.process.run([name, '-I', '-c', PROBE], { cwd })
      if (stdout.trim() === 'lipok-guard') return name
    } catch { /* it cannot start: the next one */ }
  }
  return undefined
}

/** The answer in `stdout`, one whole line of JSON; null for anything else. */
export function parseAnswer(exitCode, stdout) {
  const line = /^([^\r\n]+)\r?\n$/.exec(stdout)
  if (line === null) return null
  let out
  try { out = JSON.parse(line[1]) } catch { return null }
  if (out?.ok === true && exitCode === 0) return out
  return out?.ok === false && typeof out.reason === 'string' ? out : null
}

/**
 * Runs one command in the folder `cwd` (not the session's own, which can be a worktree that is gone)
 * with `message` on its stdin, and resolves its answer (`ok` true or false), or
 * `{ ok: false, reason }` with a reason of the mod's own: `no-lipok`, `no-python`, or `no-answer`
 * for a command that gave no whole answer. No text of an error is passed on: it could quote the
 * message, which holds the raw account.
 *
 * Call it from a timer's callback, not from a hook: a hook's end or interruption must not reach the
 * command. What can still end it: 10 minutes, and perhaps the session's exit or the mod's unload (the
 * engine's types do not say). A detached process would outlive those, but its answer would be lost.
 */
export async function usageGuard($, command, message, cwd) {
  const script = `${$.plugin.root}/../lipok/scripts/lipok.py`
  if (!(await $.fs.exists(script).catch(() => false))) return { ok: false, reason: 'no-lipok' }
  python ??= await findPython($, cwd)
  if (python === undefined) return { ok: false, reason: 'no-python' }
  try {
    const { exitCode, stdout } = await $.process.run([python, '-I', script, 'usage-guard', command],
      { cwd, stdin: JSON.stringify(message), timeoutMs: COMMAND_MS })
    return parseAnswer(exitCode, stdout) ?? { ok: false, reason: 'no-answer' }
  } catch {
    python = undefined   // perhaps it is gone: look for one again
    return { ok: false, reason: 'no-answer' }
  }
}
