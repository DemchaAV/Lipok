// A fake of the engine around the mod, built from its type file: `$`, the hooks, and timers on a clock
// that only moves when told to. Files and lipok.py are real, under the test's own folder.
import { spawn } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { pathToFileURL } from 'node:url'

let hosts = 0
/** Every status line that any session here was shown. */
export const statusLines = new Set()
// the one thing the mod waits for that is no call on `$`: settle() has to know of it
let hashing = 0
const digest = crypto.subtle.digest.bind(crypto.subtle)
Object.defineProperty(crypto.subtle, 'digest', { value: async (...args) => {
  hashing += 1
  try { return await digest(...args) } finally { hashing -= 1 }
} })

/** A session with the mod loaded. `opts`: hooks (the module's folder), scripts (lipok's, null for
 *  none), work, now, env, id (the engine's session id), names (the interpreters there are: what each
 *  name starts, or 'stub'), home (another session's `.lipok`, to share it). */
export async function host(opts) {
  const base = path.posix.join(opts.work, `host ${++hosts}`)
  const root = `${base}/skills/lipok-guard`
  fs.cpSync(opts.hooks, `${root}/hooks`, { recursive: true })
  fs.writeFileSync(`${base}/package.json`, '{"type":"module"}')
  if (opts.scripts) {
    fs.mkdirSync(`${base}/skills/lipok/scripts`, { recursive: true })
    for (const f of ['lipok.py', 'lipok_usage.py', 'lipok_state.py']) {
      fs.copyFileSync(`${opts.scripts}/${f}`, `${base}/skills/lipok/scripts/${f}`)
    }
  }
  const home = opts.home ?? `${base}/home/.lipok`
  fs.mkdirSync(`${home}/sessions`, { recursive: true })

  const h = {
    base, home, now: opts.now, env: { LIPOK_HOME: home, ...opts.env }, id: opts.id ?? 'engine-id',
    names: opts.names, platform: 'linux', rates: [],
    app: () => { throw new Error('no such server') },
    calls: [], commands: [], shown: [], cleared: 0, most: 0, onCommand: null, refuseReads: 0,
    store: new Map(), storeFails: false, clockFails: 0, turnId: null, queue: [], woken: [], onWake: null, registered: [],
  }
  const timers = []
  let flying = 0, open = 0
  const call = (name, fn) => async (...args) => {   // every call on `$`: counted, noted, asynchronous
    flying += 1
    h.calls.push([name, name === 'process.run' ? args[0] : args])
    try { await null; return await fn(...args) } finally { flying -= 1 }
  }
  const timer = (ms, fn, every) => {
    const t = { due: h.now + ms, fn, every }
    timers.push(t)
    return { cancel: () => { const i = timers.indexOf(t); if (i >= 0) timers.splice(i, 1) } }
  }

  const start = (exe, args, { stdin, cwd }) => new Promise((resolve, reject) => {
    const child = spawn(exe, args, { cwd, timeout: 60_000, env: { ...process.env, LIPOK_HOME: home } })
    let stdout = '', stderr = ''
    child.stdout.setEncoding('utf8').on('data', (d) => { stdout += d })
    child.stderr.setEncoding('utf8').on('data', (d) => { stderr += d })
    child.on('error', reject)
    child.on('close', (exitCode) => resolve({ exitCode, stdout, stderr }))
    child.stdin.end(stdin ?? '')
  })
  const run = async (argv, init = {}) => {
    const exe = h.names[argv[0]]
    if (exe === undefined) throw new Error(`cannot start ${argv[0]}`)
    if (exe === 'stub') return { exitCode: 9009, stdout: '', stderr: 'get it from the Store' }
    if (!argv.includes('usage-guard')) return start(exe, argv.slice(1), init)
    const command = { argv, init, stdin: JSON.parse(init.stdin) }
    h.commands.push(command)
    h.most = Math.max(h.most, ++open)
    try {
      const made = await h.onCommand?.(command, h.commands.length)   // an answer of the test's own
      if (made instanceof Error) throw made
      // the core's clock is the test's
      const done = made ?? await start(exe, [...argv.slice(1), '--now', new Date(h.now).toISOString()], init)
      command.stdout = done.stdout
      return done
    } finally { open -= 1 }
  }

  const $ = {
    plugin: { name: 'lipok-guard', root },
    env: { get: call('env.get', (name) => h.env[name]) },
    session: {
      id: call('session.id', () => h.id),
      info: call('session.info', () => ({ platform: h.platform })),
      usage: call('session.usage', () => {
        if (h.usageFails) throw new Error('no usage')
        return { startedAt: 0, context: {}, rateLimits: h.rates }
      }),
    },
    fs: {
      read: call('fs.read', (p) => {
        if (h.refuses && p.endsWith(h.refuses)) throw new Error('EPERM')
        if (h.refuseReads > 0) { h.refuseReads -= 1; throw new Error('EPERM') }
        return fs.readFileSync(p, 'utf8')
      }),
      exists: call('fs.exists', (p) => fs.existsSync(p)),
    },
    mcp: { call: call('mcp.call', (...args) => h.app(...args)) },
    process: { run: call('process.run', run) },
    clock: {
      now: () => {   // the time of the call
        const at = h.now
        return call('clock.now', () => {
          if (h.clockFails > 0) { h.clockFails -= 1; throw new Error('no clock') }
          return at
        })()
      },
      sleep: call('clock.sleep', () => {}),
      after: (ms, fn) => timer(ms, fn, 0),
      every: (ms, fn) => timer(ms, fn, ms),
    },
    // taking off a line that this copy of the mod never set is counted apart
    ui: { status: (text) => {
      if (text !== undefined) statusLines.add(text)
      if (text === undefined && h.shown.length === 0) h.cleared += 1; else h.shown.push(text)
    } },
  }

  const stored = (name, fn) => call(name, (...args) => {
    if (h.storeFails) throw new Error('the store is locked')
    return fn(...args)
  })
  $.store = {
    get: stored('store.get', (key) => (h.store.has(key) ? JSON.parse(h.store.get(key)) : undefined)),
    set: stored('store.set', (key, value) => { h.store.set(key, JSON.stringify(value)) }),
    delete: stored('store.delete', (key) => { h.store.delete(key) }),
  }
  $.command = { register: call('command.register', (spec) => { h.registered.push(spec.name); return { command: spec.name } }) }
  // A mod's own prompt: its own hooks do not hear it, and it waits for the session to be idle.
  $.prompt = { submit: call('prompt.submit', async ({ text }) => {
    h.woken.push(text)
    const made = await h.onWake?.()
    if (made === 'waits') {   // for good: not a call that settle() should wait for
      flying -= 1
      return new Promise(() => {})
    }
    if (made) return made
    const framed = `The lipok-guard plugin sent a message: ${text}`
    if (h.turnId === null) await h.begin(framed); else h.queue.push(framed)
    return { text }
  }) }

  let hooks, copies = 0
  /** Loads the module afresh, as a start of the process or a reload does: what it held is gone. */
  h.load = async () => {
    timers.length = 0
    hooks = {}
    const { register } = await import(`${pathToFileURL(`${root}/hooks/register.js`)}?${++copies}`)
    register((event, ...rest) => {
      const entry = { hook: rest.at(-1), matcher: rest.length > 1 ? rest[0] : null, handler: null }
      hooks[event] = entry
      return { catch: (handler) => { entry.handler = handler } }
    })
  }
  await h.load()

  /** Runs the hook on `event`; one that fails is replaced by its `.catch`, else by what is beneath. */
  const raise = async (event, e, beneath) => {
    const { hook, handler } = hooks[event]
    let below
    const next = (input) => { below = Promise.resolve(beneath(input)); return below }
    try { return await hook($, e, next) } catch (error) {
      const again = Object.assign((input) => below ?? beneath(input), { error, called: below !== undefined })
      return handler ? handler($, e, again) : again(e)
    }
  }
  /** The same for a hook that streams. */
  const stream = async function* (event, e, beneath) {
    const { hook, handler } = hooks[event]
    let below
    const next = (input) => { below = beneath(input); return below }
    try { return yield* hook($, e, next) } catch (error) {
      const again = (input) => (below === undefined ? beneath(input) : (async function* () { return below.result })())
      return yield* handler($, e, Object.assign(again, { error, called: below !== undefined }))
    }
  }

  /** Lets what is under way run on a little, without waiting for its end. */
  h.turn = async () => { for (let i = 0; i < 20; i++) await new Promise((resolve) => { setImmediate(resolve) }) }
  /** Until no call on `$`, and no hash, is under way. */
  h.settle = async () => { do { await h.turn() } while (flying > 0 || hashing > 0) }
  /** Moves the clock on, each timer at its time; what one starts ends before the next, unless
   *  `wait` is another way to wait. */
  h.advance = async (ms, wait = h.settle) => {
    const end = h.now + ms
    for (;;) {
      const next = timers.filter((t) => t.due <= end).sort((a, b) => a.due - b.due)[0]
      if (next === undefined) break
      h.now = Math.max(h.now, next.due)
      // after a sleep one that repeats fires once, not once for each time it missed
      if (next.every) next.due += next.every * Math.max(1, Math.ceil((h.now - next.due) / next.every)); else timers.splice(timers.indexOf(next), 1)
      next.fn()
      await wait()
    }
    h.now = Math.max(h.now, end)
  }
  /** The session's start, and what the mod does at once. */
  h.start = async () => {
    const result = await raise('session.start', { cwd: base, surface: null, isInteractive: false }, (e) => ({ cwd: e.cwd }))
    await h.advance(1)
    return result
  }
  /** One model request. `before` runs before the response's first chunk, `during` between its first and
   *  its second; a chunk is a text, or null for one of the engine's own. */
  h.step = async ({ usage = { output_tokens: 1 }, chunks = ['a', 'b'], before, during, agentId, fail } = {}) => {
    const e = { turnId: agentId ? `turn of ${agentId}` : h.turnId ?? 't', index: 0, model: 'm', messageCount: 1, ...(agentId ? { agentId } : {}) }
    const result = { turnId: e.turnId, index: 0, answer: 'ab', toolUses: [], stopReason: usage ? 'end_turn' : null, usage }
    let passed
    const beneath = (input) => {
      passed = input
      let settled, broke
      const stream = (async function* () {
        try {
          await before?.()
          for (const [i, text] of chunks.entries()) {
            if (i === 1) await during?.()
            yield text === null ? { kind: 'engine', ref: i } : { kind: 'text', index: 0, text }
          }
          if (fail) throw new Error('the request failed')
          settled(result)
          return result
        } catch (error) { broke(error); throw error } finally { broke(new Error('closed')) }
      })()
      stream.result = new Promise((resolve, reject) => { settled = resolve; broke = reject })
      stream.result.catch(() => {})
      return stream
    }
    const out = stream('turn.step', e, beneath)
    const seen = []
    let s
    const kinds = []
    while (!(s = await out.next()).done) { seen.push(s.value.text); kinds.push(s.value.kind) }
    h.last = { response: s.value, kinds, isSent: passed !== undefined }
    return { isSame: s.value === result && passed === e, seen }
  }
  /** Whether a request made now is sent to the model. */
  h.isSent = async (opts) => { await h.step(opts); return h.last.isSent }
  /** The start of a main turn, or of the subagent's `agentId`. */
  h.begin = async (text, agentId) => {
    const turnId = `turn ${++h.turns}`
    if (!agentId) h.turnId = turnId
    await raise('turn.start', { text, turnId, ...(agentId ? { agentId } : {}) }, (e) => ({ turnId: e.turnId }))
  }
  h.turns = 0
  /** The end of the main turn; the next prompt in the queue starts its own. */
  h.end = async (reason = 'answer', agentId) => {
    const turnId = agentId ? `turn of ${agentId}` : h.turnId
    if (!agentId) h.turnId = null
    await raise('turn.complete', { answer: '', durationMs: 1, reason, isAborted: reason === 'aborted', turnId, ...(agentId ? { agentId } : {}) },
      () => ({ text: '' }))
    if (!agentId && h.queue.length > 0) await h.begin(h.queue.shift())
  }
  /** A prompt from `kind`: it starts a turn, or waits behind the one that runs. `drop`: it is refused beneath;
   *  `begins`: the text its turn starts with, where that is another, null for no turn. */
  h.prompt = (text, kind, { drop, begins, ...more } = {}) => raise('prompt.submit',
    { text, wait: false, origin: { kind }, ...(h.turnId ? { turnId: h.turnId } : {}), ...more }, async (e) => {
      if (drop instanceof Error) throw drop
      if (drop) return { drop }
      if (begins === null) return { text: e.text }
      if (h.turnId === null) await h.begin(begins ?? e.text); else h.queue.push(e.text)
      return { text: e.text, origin: e.origin }
    })
  /** A turn that the user stops. */
  h.stop = async () => { if (h.turnId === null) await h.begin(''); await h.end('aborted') }
  h.compact = (trigger, agentId) => raise('session.compact', { trigger, messages: [], ...(agentId ? { agentId } : {}) }, () => ({ messages: [] }))
  h.spawn = () => raise('agent.spawn', { tool_use_id: 'x', prompt: 'p', description: 'd', subagentType: 'general-purpose' }, () => ({ model: 'm', agentId: 'agent-1' }))
  h.command = (name) => {
    if (hooks['command.run'].matcher.command !== name || !h.registered.includes(name)) throw new Error('no such command')
    return raise('command.run', { command: name, args: '', origin: { kind: 'composer' } }, () => ({}))
  }
  /** Writes the registry's record of session `id`, valid but for `changes`. */
  h.register = (id, changes = {}) => {
    const at = new Date(h.now).toISOString().replace(/\.\d+Z/, 'Z')
    fs.writeFileSync(`${home}/sessions/${id}.json`, JSON.stringify({
      schema: 1, id, role: 'worker', project: 'acme/widgets', task: 't1', lane: '1', folder: '/work',
      registered: at, last_seen: at, ended: null, ...changes,
    }))
  }
  h.settings = (guard) => fs.writeFileSync(`${home}/config.json`, JSON.stringify({ usage_guard: guard }))
  h.gate = (account = 'default') => JSON.parse(fs.readFileSync(`${home}/usage/claude/${account}/gate.json`, 'utf8'))
  h.count = (name) => h.calls.filter(([n]) => n === name).length
  return h
}
