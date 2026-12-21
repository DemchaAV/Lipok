// Run by tests/guard.sh: node test.mjs <register.js> <work dir> <python>
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { host, statusLines } from './host.mjs'

const [module, work, python] = process.argv.slice(2)
const hooks = path.dirname(module)
const scripts = path.join(hooks, '../../lipok/scripts')
const fixtures = path.join(path.dirname(fileURLToPath(import.meta.url)), '../fixtures')

// the helpers alone; the package.json makes Node read them as the engine does, as ES modules
fs.cpSync(hooks, `${work}/lib`, { recursive: true })
fs.writeFileSync(`${work}/lib/package.json`, '{"type":"module"}')
const lib = (name) => import(pathToFileURL(`${work}/lib/${name}`))
const { readGate, accountId } = await lib('gate.js')
const { isSessionId, runningSession } = await lib('session.js')
const { fromApp, fromUsage } = await lib('readings.js')
const { parseAnswer } = await lib('command.js')

let pass = 0, fail = 0
async function t(name, f) {
  let timer   // a test that waits for what never comes must fail, not hang the run
  const late = new Promise((_, reject) => { timer = setTimeout(() => reject(new Error('took over a minute')), 60_000) })
  const began = Date.now()
  try { await Promise.race([f(), late]); pass += 1; if (process.env.TIMES) console.log(Date.now() - began, name) } catch (e) { fail += 1; console.log(`FAIL ${name}: ${e.stack}`) }
  clearTimeout(timer)
}
const read = (p) => fs.readFileSync(`${fixtures}/${p}`, 'utf8')
/** Runs `code` with the module `name` of lipok's scripts as `m`. */
const py = (name, code, ...args) => execFileSync(python, ['-I', '-c', `
import importlib.util, sys
sys.dont_write_bytecode = True
s = importlib.util.spec_from_file_location("${name}", sys.argv[1])
m = importlib.util.module_from_spec(s); sys.modules["${name}"] = m; s.loader.exec_module(m)
${code}`, `${scripts}/${name}.py`, ...args], { encoding: 'utf8' }).trim().split(/\r?\n/)

const MIN = 60_000
const T0 = Date.parse('2026-03-01T10:00:00Z')
const iso = (ms) => new Date(ms).toISOString()
const RAW = 'raw-account-5d0c'
const R5 = iso(T0 + 60 * MIN), R7 = iso(T0 + 4320 * MIN)
const five = (percentUsed) => ({ kind: 'five_hour', percentUsed, resetsAt: R5 })
const seven = (percentUsed) => ({ kind: 'seven_day', percentUsed, resetsAt: R7 })
const app5 = (percentUsed, resetsAt = R5) => ({ label: '5-hour limit', percentUsed, resetsAt, resetsIn: '1h' })
const app7 = (percentUsed) => ({ label: 'Weekly · all models', percentUsed, resetsAt: R7, resetsIn: '3d' })
const appAnswer = (...windows) => ({
  isError: false, content: [{ type: 'text', text: JSON.stringify({ plan: { status: 'ok', email: 'who@example.com', windows } }) }],
})
const line = (o) => ({ exitCode: o.ok ? 0 : o.reason === 'failed' ? 1 : 4, stdout: `${JSON.stringify(o)}\n`, stderr: '' })
const says = (why) => `Lipok usage guard cannot act: ${why}`

const session = (opts = {}) => host({
  hooks, scripts, work, now: T0, names: { python }, env: { CLAUDE_CODE_HOST_SESSION_ID: 'local_a' }, ...opts,
})
const WITH_ACCOUNT = { env: { CLAUDE_CODE_HOST_SESSION_ID: 'local_a', CLAUDE_CODE_ACCOUNT_UUID: RAW } }
/** A session Lipok runs, started, with the guard on; past the timer's first tick, or before it. */
async function lipok({ isEarly = false, ...opts } = {}) {
  const h = await session(opts)
  h.settings({ enabled: true, five_hour_limit: 90, weekly_limit: 95 })
  h.register('local_a')
  h.rates = [five(41), seven(23)]
  await h.start()
  if (!isEarly) await h.advance(10_000)
  return h
}
/** Until the command that the test answers itself has begun: Python is looked for first, in real time. */
const started = async (free) => {
  for (let i = 0; free() === undefined; i++) {
    assert.ok(i < 3000, 'no command has started')
    await new Promise((resolve) => { setTimeout(resolve, 10) })
  }
}
/** One response, and what the mod does after it. */
const respond = async (h, opts) => { await h.step(opts); await h.advance(1) }

// ---- the gate

const EXPECTED = {   // block, launch
  NORMAL: [false, true], WARNING: [false, true], DRAINING: [false, false], PAUSED_USAGE: [true, false],
  WAITING_RESET: [true, false], UNKNOWN: [false, true], DISABLED: [false, true], RESUME_PENDING: [false, true],
}
const NAMES = fs.readdirSync(`${fixtures}/usage/states`)
await t('every example has an expectation', () => assert.deepEqual([...NAMES].sort(), Object.keys(EXPECTED).sort()))
for (const name of NAMES) {
  const text = read(`usage/states/${name}/gate.json`), gate = JSON.parse(text), written = Date.parse(gate.updated_at)
  const holds = gate.suspension !== null || gate.state === 'DISABLED'
  await t(`gate ${name}: what it says`, () => {
    const g = readGate(text, written)
    assert.deepEqual([g.block, g.launch], EXPECTED[name])
    assert.equal(g.state, name === 'RESUME_PENDING' ? 'NORMAL' : name)
    assert.equal(g.reason, gate.reason)
    assert.deepEqual(g.gate, gate)
  })
  await t(`gate ${name}: written ahead of the clock`, () => {
    assert.equal(readGate(text, written - 60_000).reason, gate.reason)
    assert.equal(readGate(text, written - 61_000).reason === gate.reason, holds)
  })
  await t(`gate ${name}: past its last second`, () => {
    if (gate.fresh_until === null) {
      assert.equal(readGate(text, written + 1e10).reason, gate.reason)
      return
    }
    const end = Date.parse(gate.fresh_until)
    assert.equal(readGate(text, end + 999).state, gate.state)
    const old = readGate(text, end + 1000)
    assert.deepEqual([old.state, old.block, old.launch], ['UNKNOWN', false, true])
    assert.deepEqual(old.gate, gate)   // what it says of the sessions to resume still counts
  })
}
await t('gate: a suspension and a guard that is off hold however old', () => {
  for (const name of ['PAUSED_USAGE', 'DISABLED']) {
    const gate = JSON.parse(read(`usage/states/${name}/gate.json`))
    gate.fresh_until = gate.updated_at
    assert.equal(readGate(JSON.stringify(gate), T0 + 1e10).state, name)
  }
})
await t('gate: missing, broken or of another schema is UNKNOWN and blocks nothing', () => {
  const gate = JSON.parse(read('usage/states/PAUSED_USAGE/gate.json'))
  const { block, ...noBlock } = gate
  const damaged = [{ ...gate, schema: 2 }, { ...gate, schema: '1' }, { ...gate, schema: true }, noBlock,
    { ...gate, block: 'yes' }, { ...gate, launch: 0 }, { ...gate, state: null }]
  for (const text of [undefined, '', '{', 'null', '[]', '3', '{}', ...damaged.map((g) => JSON.stringify(g))]) {
    const g = readGate(text, T0)
    assert.deepEqual([g.state, g.block, g.launch, g.gate], ['UNKNOWN', false, true, null], text)
    assert.ok(g.reason)
  }
})
await t('gate: a time that is none is not fresh; a byte order mark is no damage', () => {
  const gate = JSON.parse(read('usage/states/NORMAL/gate.json'))
  for (const change of [{ updated_at: 'soon' }, { updated_at: null }, { fresh_until: 'late' }]) {
    assert.equal(readGate(JSON.stringify({ ...gate, ...change }), T0).state, 'UNKNOWN')
  }
  assert.equal(readGate(`\uFEFF${JSON.stringify(gate)}`, T0).state, 'NORMAL')
})
await t('account ids are the core\'s', async () => {
  const raws = ['example-account', RAW, '  spaced ', 'é-ü', ' ']
  const mine = await Promise.all(raws.map((raw) => accountId(raw)))
  assert.deepEqual(mine, py('lipok_usage', 'for a in sys.argv[2:]: print(m.account_id(a))', ...raws))
  assert.equal(mine[0], '49ef96505961')
  assert.equal(await accountId(undefined), 'default')
})

// ---- whose session

await t('a session is running exactly when lipok_state.py says so', () => {
  const ok = { schema: 1, id: 's', role: 'worker', project: 'a/b', task: null, lane: null, folder: 'f', registered: 'x', last_seen: 'x', ended: null }
  const without = Object.keys(ok).map((k) => Object.fromEntries(Object.entries(ok).filter(([key]) => key !== k)))
  const records = [ok, { ...ok, more: 1 }, { ...ok, task: 't1', lane: '2' }, { ...ok, ended: 'x' }, { ...ok, ended: '' }, { ...ok, id: 'other' },
    { ...ok, schema: 2 }, { ...ok, schema: true }, { ...ok, role: '' }, { ...ok, project: null }, { ...ok, lane: 1 }, ...without, [], null]
  const files = [...records.map((r) => JSON.stringify(r)), '{', ''].map((text, i) => {
    fs.mkdirSync(`${work}/records/${i}`, { recursive: true })
    fs.writeFileSync(`${work}/records/${i}/s.json`, text)
    return `${work}/records/${i}/s.json`
  })
  const examples = `${fixtures}/state/home/sessions`
  files.push(...fs.readdirSync(examples).map((f) => `${examples}/${f}`))
  const mine = files.map((f) => String(runningSession(fs.readFileSync(f, 'utf8'), path.basename(f, '.json')) !== null))
  assert.deepEqual(mine, py('lipok_state', `
for p in sys.argv[2:]:
    rec, why = m.read_session(p)
    print("true" if rec and rec["ended"] is None else "false")`, ...files))
  assert.deepEqual(mine.slice(0, 4), ['true', 'true', 'true', 'false'])
})
await t('only what can be a file\'s name is a session id', () => {
  for (const id of ['local_1-a.b', 'x', 'console']) assert.ok(isSessionId(id), id)
  for (const id of ['', '../a', 'a/b', 'a\\b', '.a', 'a.', 'CON', 'nul.x', 'a b', 'x'.repeat(201), undefined, 5]) assert.ok(!isSessionId(id), String(id))
})

// ---- readings and answers

await t('usage(): the windows as they are, nothing when there are none', () => {
  const { raw } = JSON.parse(read('usage/readings/usage.json'))
  assert.deepEqual(fromUsage({ ...raw, cost: 1 }), raw)
  for (const u of [undefined, {}, { rateLimits: [] }]) assert.equal(fromUsage(u), null)
})
await t('get_usage: only windows with a reset time, and only what the core needs', () => {
  const { raw } = JSON.parse(read('usage/readings/get-usage.json'))
  const wrap = (body) => ({ isError: false, content: [{ type: 'image' }, { type: 'text', text: 'hello' }, { type: 'text', text: JSON.stringify(body) }] })
  assert.deepEqual(fromApp(wrap(raw)).plan.windows.map((w) => w.label), ['5-hour limit', 'Weekly · all models', 'Weekly · Model X'])
  raw.plan.windows[0].resetsAt = null
  delete raw.plan.windows[1].resetsAt
  assert.deepEqual(fromApp(wrap({ ...raw, email: 'x' })),
    { plan: { status: 'ok', windows: [{ label: 'Weekly · Model X', percentUsed: 7, resetsAt: '2026-03-04T10:00:00Z' }] } })
  raw.plan.windows.pop()
  for (const r of [wrap(raw), wrap({ plan: { status: 'unavailable', windows: [app5(1)] } }), wrap({}), { ...appAnswer(app5(1)), isError: true }, {}, undefined]) {
    assert.equal(fromApp(r), null)
  }
})
await t('an answer is one whole line of JSON', () => {
  assert.deepEqual(parseAnswer(0, '{"ok": true}\r\n'), { ok: true })
  assert.deepEqual(parseAnswer(4, '{"ok": false, "reason": "locked"}\n'), { ok: false, reason: 'locked' })
  for (const [code, out] of [[0, ''], [0, '{"ok": true}'], [0, '{"ok": tr'], [1, '{"ok": true}\n'], [0, 'x\n{"ok": true}\n'],
    [0, 'null\n'], [2, 'USAGE\n'], [4, '{"ok": false}\n']]) assert.equal(parseAnswer(code, out), null, out)
})

// ---- the module in the fake host, with the real lipok.py

await t('a response is published once, outside the hook, with the time it began', async () => {
  const h = await lipok(WITH_ACCOUNT)
  const began = h.now + 7000
  assert.deepEqual(await h.step({ before: () => { h.now += 7000 }, during: () => { h.now += 90_000 } }), { isSame: true, seen: ['a', 'b'] })
  await h.settle()
  assert.equal(h.commands.length, 0)
  await h.advance(1)
  assert.equal(h.commands.length, 1)
  assert.deepEqual(h.commands[0].stdin, {
    provider: 'claude', source: 'usage', measured_at: iso(began), raw: { rateLimits: [five(41), seven(23)] },
    session: 'local_a', account: RAW, worked_at: iso(began),
  })
  const { stdin, ...init } = h.commands[0].init   // nothing else goes to the command
  assert.deepEqual([typeof stdin, init], ['string', { cwd: h.home, timeoutMs: 600_000 }])
  const gate = h.gate(await accountId(RAW))
  assert.equal(gate.state, 'NORMAL')
  assert.equal(Date.parse(gate.restore.worked.local_a), Math.floor(began / 1000) * 1000)
  await h.advance(2 * MIN)
  assert.equal(h.commands.length, 1)
  assert.deepEqual(h.shown, [])
})
await t('a request that is tried again: the time is that of the attempt that answered', async () => {
  const h = await lipok()
  const began = h.now + 16 * MIN
  await respond(h, { chunks: [null, null, 'a', null, 'b'], during: () => { h.now += 16 * MIN } })
  assert.equal(h.commands[0].stdin.measured_at, iso(began))
  assert.deepEqual(h.shown, [])
})
await t('a reading goes out under the account it was taken with', async () => {
  const h = await lipok(WITH_ACCOUNT)
  await h.step()
  h.env.CLAUDE_CODE_ACCOUNT_UUID = 'another'
  await h.advance(1)
  assert.equal(h.commands[0].stdin.account, RAW)
  assert.deepEqual(h.shown, [])   // the gate is that account's too
  await respond(h)
  assert.equal(h.commands[1]?.stdin.account, 'another')   // the same numbers, but news there
})
await t('usage() that fails leaves the response as it is', async () => {
  const h = await lipok()
  h.rates = null
  assert.deepEqual(await h.step(), { isSame: true, seen: ['a', 'b'] })
  h.usageFails = true
  assert.deepEqual(await h.step(), { isSame: true, seen: ['a', 'b'] })
})
await t('after a sleep the app is asked too, and what is old is not said to be all there is', async () => {
  const h = await lipok()
  h.app = () => appAnswer(app5(3, iso(h.now + 300 * MIN)), app7(24))
  await respond(h)
  h.now += 10_000
  await respond(h)
  h.now += 120 * MIN
  await h.advance(1)
  assert.deepEqual(h.commands.slice(0, 3).map((c) => c.stdin.source), ['usage', 'usage', 'get_usage'])
  assert.deepEqual(h.shown, [])
  assert.equal(h.gate().state, 'NORMAL')
})
await t('a registry that cannot be read for a while loses no reading', async () => {
  const h = await lipok()
  await h.step()
  const began = h.now
  h.refuseReads = 5
  await h.advance(1)
  assert.equal(h.commands.length, 0)
  await h.advance(40_000)
  assert.deepEqual(h.commands.map((c) => c.stdin.worked_at), [iso(began)])
})
await t('a line left by the copy before a reload is taken off once; a session that ends takes its own', async () => {
  const h = await lipok()
  for (let i = 0; i < 2; i++) { h.now += MIN; await respond(h) }
  assert.equal(h.cleared, 1)
  h.rates = [five(41)]
  h.settings({ enabled: true, five_hour_limit: 900 })
  await respond(h)
  h.register('local_a', { ended: '2026-03-01T10:00:00Z' })
  await h.advance(5 * MIN)
  assert.equal(h.shown.length, 2)
  assert.equal(h.shown[1], undefined)
})
await t('the same values again go out at most once a minute, new ones at once', async () => {
  const h = await lipok()
  await respond(h)
  h.now += 10_000
  await respond(h)
  assert.equal(h.commands.length, 1)
  h.rates = [five(42), seven(23)]
  h.now += 10_000
  await respond(h)
  assert.equal(h.commands.length, 2)
  h.now += 60_000
  await respond(h)
  assert.equal(h.commands.length, 3)
})
await t('a response that was held back goes out with the timer, under its own time', async () => {
  const h = await lipok()
  h.app = () => appAnswer(app5(50))
  await respond(h)
  h.now += 10_000
  const began = h.now
  await respond(h)
  await h.advance(4 * MIN)
  assert.deepEqual(h.commands.map((c) => c.stdin.source), ['usage', 'usage'])
  assert.deepEqual([h.commands[1].stdin.measured_at, h.commands[1].stdin.worked_at], [iso(began), iso(began)])
})
await t('a subagent\'s response is work of the session', async () => {
  const h = await lipok()
  const began = h.now
  await respond(h, { agentId: 'agent-1' })
  assert.deepEqual([h.commands[0].stdin.session, h.commands[0].stdin.worked_at], ['local_a', iso(began)])
})
await t('no response of the model, no reading: a failed request, an answer of another mod', async () => {
  const h = await lipok()
  assert.ok((await h.step({ usage: null })).isSame)
  assert.ok((await h.step({ usage: null, chunks: [] })).isSame)
  await assert.rejects(h.step({ fail: true }), /the request failed/)
  await h.advance(1)
  assert.equal(h.commands.length, 0)
  const began = h.now
  await respond(h, { during: async () => { h.now += 20_000; await h.step({ usage: null }) } })
  assert.equal(h.commands[0].stdin.worked_at, iso(began))   // not the time of the one that failed
})
await t('two responses at once: the time is that of the one that began last', async () => {
  const h = await lipok()
  let second
  await respond(h, { during: async () => { h.now += 30_000; second = h.now; await h.step(); h.now += 30_000 } })
  assert.deepEqual(h.commands.map((c) => c.stdin.measured_at), [iso(second)])
})
await t('no percentages: nothing is published or said', async () => {
  const h = await lipok()
  h.rates = []
  await respond(h)
  assert.equal(h.commands.length, 0)
  assert.deepEqual(h.shown, [])
})
await t('idle: the app is asked from the timer; its reading has the time before the call and no work', async () => {
  const h = await lipok({ isEarly: true })
  h.app = (...args) => {
    assert.deepEqual(args, ['ccd_session_mgmt', 'get_usage', {}])
    h.now += 400
    return appAnswer(app5(42), app7(24), { ...app5(99, null), label: 'Weekly · Model X' })
  }
  await h.advance(10_000)
  assert.equal(h.commands.length, 1)
  const { stdin } = h.commands[0]
  assert.deepEqual([stdin.source, stdin.measured_at, 'worked_at' in stdin], ['get_usage', iso(T0 + 10_000), false])
  assert.deepEqual(stdin.raw.plan.windows.map((w) => w.label), ['5-hour limit', 'Weekly · all models'])
  assert.ok(!JSON.stringify(stdin).includes('example.com'))
  assert.equal(h.gate().state, 'NORMAL')
  assert.deepEqual(h.gate().restore.worked, {})
  await h.advance(16 * MIN)
  assert.equal(h.commands.length, 5)
  assert.equal(readGate(JSON.stringify(h.gate()), h.now).state, 'NORMAL')   // never stale between two
})
await t('busy: the app is not asked while responses come', async () => {
  const h = await lipok({ isEarly: true })
  h.app = () => appAnswer(app5(42))
  await respond(h)
  await h.advance(3 * MIN)
  await respond(h)
  await h.advance(2 * MIN)
  assert.equal(h.count('mcp.call'), 0)
})
await t('the app\'s tool absent, failing or without reset times: no command and no notice', async () => {
  const h = await lipok()
  await h.advance(4 * MIN)
  h.app = () => ({ isError: true, content: [] })
  await h.advance(4 * MIN)
  h.app = () => appAnswer(app5(42, null))
  await h.advance(4 * MIN)
  assert.equal(h.count('mcp.call'), 4)
  assert.equal(h.commands.length, 0)
  assert.deepEqual(h.shown, [])
})

const files = (h) => fs.readdirSync(h.home, { recursive: true }).sort()
for (const [name, prepare] of Object.entries({
  'not registered': () => {},
  ended: (h) => h.register('local_a', { ended: '2026-03-01T09:00:00Z' }),
  'a broken record': (h) => fs.writeFileSync(`${h.home}/sessions/local_a.json`, '{'),
  'registered under the engine\'s id, though it has the app\'s': (h) => h.register('engine-id'),
  'an id that is a path': (h) => { h.env.CLAUDE_CODE_HOST_SESSION_ID = '../sessions/local_b'; h.register('local_b', { id: '../sessions/local_b' }) },
})) {
  await t(`not Lipok's, ${name}: its responses pass and nothing else happens`, async () => {
    const h = await session(WITH_ACCOUNT)
    h.settings({ enabled: true, five_hour_limit: 90, weekly_limit: 95 })
    prepare(h)
    h.rates = [five(99)]
    h.app = () => appAnswer(app5(99))
    const before = files(h)
    assert.deepEqual(await h.start(), { cwd: h.base })
    for (let i = 0; i < 3; i++) {
      assert.deepEqual(await h.step(), { isSame: true, seen: ['a', 'b'] })
      await h.advance(5 * MIN)
    }
    await assert.rejects(h.step({ fail: true }), /the request failed/)
    for (const call of ['process.run', 'mcp.call', 'session.usage']) assert.equal(h.count(call), 0, call)
    assert.deepEqual([h.shown, h.cleared], [[], 0])
    assert.deepEqual(files(h), before)
  })
}
await t('a Claude started by a tool of a Lipok session is not that session', async () => {
  const inherited = { CLAUDE_CODE_CHILD_SESSION: '1', CLAUDE_CODE_SESSION_ID: 'engine-id-of-the-parent' }
  const h = await lipok({ env: { CLAUDE_CODE_HOST_SESSION_ID: 'local_a', ...inherited } })
  await respond(h)
  await h.advance(5 * MIN)
  assert.equal(h.commands.length, 0)
  const own = await lipok({ env: { CLAUDE_CODE_HOST_SESSION_ID: 'local_a', ...inherited, CLAUDE_CODE_SESSION_ID: 'engine-id' } })
  await respond(own)
  assert.equal(own.commands.length, 1)
})
await t('a worker registered during its first turn is taken up, one that has ended is left', async () => {
  const h = await session()
  h.settings({ enabled: true, five_hour_limit: 90, weekly_limit: 95 })
  h.rates = [five(41), seven(23)]
  await h.start()
  await respond(h, { during: () => h.register('local_a') })
  assert.equal(h.commands.length, 0)
  await respond(h)
  assert.equal(h.commands.length, 1)
  h.register('local_a', { ended: '2026-03-01T10:00:00Z' })
  h.rates = [five(60), seven(23)]
  await respond(h)
  await h.advance(10 * MIN)
  assert.equal(h.commands.length, 1)
})
await t('a terminal session goes by the engine\'s id, in the user\'s .lipok', async () => {
  for (const [platform, mine, other] of [['windows', 'USERPROFILE', 'HOME'], ['linux', 'HOME', 'USERPROFILE']]) {
    const h = await session({ env: {} })
    h.platform = platform
    h.env = { [mine]: path.posix.dirname(h.home), [other]: '/nowhere' }
    h.settings({ enabled: true, five_hour_limit: 90, weekly_limit: 95 })
    h.register('engine-id')
    h.rates = [five(41), seven(23)]
    await h.start()
    await respond(h)
    assert.equal(h.commands[0]?.stdin.session, 'engine-id', platform)
    assert.ok(!('account' in h.commands[0].stdin))
    assert.deepEqual(h.shown, [])   // so gate.json was found there too
  }
})
await t('a file that is refused for an instant is read again', async () => {
  const h = await lipok()
  await h.step()
  h.refuseReads = 2
  await h.advance(1)
  assert.equal(h.commands.length, 1)
  assert.deepEqual(h.shown, [])
})

for (const [name, answer] of Object.entries({
  locked: () => line({ ok: false, reason: 'locked', detail: 'x' }),
  failed: () => line({ ok: false, reason: 'failed', detail: 'x' }),
  'no output': () => ({ exitCode: 0, stdout: '', stderr: '' }),
  'half a line': () => ({ exitCode: 0, stdout: '{"ok": true, "gu', stderr: '' }),
  killed: () => new Error('timed out'),
})) {
  await t(`${name}: tried again until it is answered`, async () => {
    const h = await lipok()
    h.onCommand = (c, n) => (n <= 2 ? answer() : undefined)
    await respond(h)
    h.now += 1000
    await respond(h)
    assert.equal(h.commands.length, 1)   // a response does not hurry the next try
    await h.advance(20_000)
    assert.equal(h.commands.length, 2)
    await h.advance(20_000)
    assert.equal(h.commands.length, 3)
    assert.equal(h.gate().state, 'NORMAL')
    await h.advance(MIN)
    assert.equal(h.commands.length, 3)
    assert.deepEqual(h.shown, [])
  })
}
await t('three failures in a row are said once, left to the timer, and taken back when it works', async () => {
  const h = await lipok()
  let works = false
  h.onCommand = () => (works ? undefined : new Error('killed'))
  await h.step()
  await h.advance(MIN)
  assert.equal(h.commands.length, 3)
  assert.deepEqual(h.shown, [says('lipok.py usage-guard gives no answer')])
  await h.advance(4 * MIN)
  assert.equal(h.commands.length, 6)
  assert.equal(h.shown.length, 1)
  works = true
  await h.advance(4 * MIN)
  assert.equal(h.gate().state, 'NORMAL')
  assert.deepEqual(h.shown.slice(1), [undefined])
})
await t('a refused reading is said, not sent again', async () => {
  const h = await lipok()
  h.onCommand = () => line({ ok: false, reason: 'bad-reading', detail: 'x' })
  await h.step()
  await h.advance(5 * MIN)
  assert.equal(h.commands.length, 1)
  assert.deepEqual(h.shown, [says('a reading was refused (bad-reading)')])
})
await t('one command at a time; of what comes meanwhile the newest follows', async () => {
  const h = await lipok()
  let free
  h.onCommand = (c, n) => (n > 1 ? undefined : new Promise((resolve) => { free = () => resolve(line({ ok: false, reason: 'bad-reading' })) }))
  const first = respond(h)
  await started(() => free)
  for (const used of [50, 60]) {
    h.rates = [five(used), seven(23)]
    await h.advance(1000, h.turn)
    await h.step()
    await h.advance(1, h.turn)   // its command is asked for while the first runs
  }
  assert.equal(h.commands.length, 1)
  free()
  await first
  await h.advance(1)
  assert.equal(h.most, 1)
  assert.deepEqual(h.commands.map((c) => c.stdin.raw.rateLimits[0].percentUsed), [41, 60])
})

await t('the same values that come while a command runs do not follow it', async () => {
  const h = await lipok()
  let free
  h.onCommand = (c, n) => (n > 1 ? undefined : new Promise((resolve) => { free = () => resolve(undefined) }))
  const first = respond(h)
  await started(() => free)
  await h.advance(500, h.turn)
  await h.step()
  await h.advance(1, h.turn)
  free()
  await first
  await h.advance(MIN)
  assert.equal(h.commands.length, 1)
})

await t('no lipok.py beside the mod: said once, nothing else', async () => {
  const h = await lipok({ scripts: null })
  for (let i = 0; i < 3; i++) { await h.step(); await h.advance(5 * MIN) }
  assert.deepEqual(h.shown, [says('the lipok skill is not beside lipok-guard')])
  assert.equal(h.count('process.run'), 0)
})
await t('no Python: said once, nothing else', async () => {
  const h = await lipok({ names: { python3: 'stub' } })
  for (let i = 0; i < 3; i++) { await h.step(); await h.advance(5 * MIN) }
  assert.deepEqual(h.shown, [says('Python 3 was not found')])
  assert.equal(h.commands.length, 0)
})
await t('python3 where there is no python, or only a stub of it', async () => {
  for (const names of [{ python3: python }, { python: 'stub', python3: python }]) {
    const h = await lipok({ names })
    await respond(h)
    assert.equal(h.commands[0]?.argv[0], 'python3')
    assert.equal(h.gate().state, 'NORMAL')
  }
})

await t('the guard not set up: no notice, nothing written, commands only from the timer', async () => {
  const h = await lipok()
  fs.rmSync(`${h.home}/config.json`)
  for (let i = 0; i < 5; i++) { h.rates = [five(41 + i), seven(23)]; h.now += 1000; await respond(h) }
  assert.equal(h.commands.length, 1)
  assert.deepEqual(files(h), ['sessions', path.join('sessions', 'local_a.json')])
  await h.advance(4 * MIN)
  assert.equal(h.commands.length, 2)
  assert.deepEqual(h.shown, [])
  const off = await lipok({ isEarly: true })
  fs.rmSync(`${off.home}/config.json`)
  off.app = () => appAnswer(app5(42))
  await off.advance(10_000)
  await respond(off)
  assert.equal(off.commands.length, 1)   // the timer has learned it already
})
await t('a limited window without a reading is said, and taken back when it comes', async () => {
  const h = await lipok()
  h.rates = [five(41)]
  await respond(h)
  assert.deepEqual(h.shown, [says('Weekly limit: no reading yet')])
  h.rates = [five(41), seven(23)]
  h.now += 1000
  await respond(h)
  assert.deepEqual(h.shown.slice(1), [undefined])
})
await t('settings that cannot be used are said', async () => {
  const h = await lipok()
  h.settings({ enabled: true, five_hour_limit: 900 })
  await respond(h)
  assert.equal(h.shown.length, 1)
  assert.match(h.shown[0], /^Lipok usage guard cannot act: .*five_hour_limit/)
})
await t('a gate.json that the mod cannot find is said, whatever the command answered', async () => {
  const h = await lipok()
  h.onCommand = () => line({ ok: true, guard: 'on', account: 'default', gate: { state: 'NORMAL' } })
  await respond(h)
  assert.deepEqual(h.shown, [says('there is no gate.json for this account')])
})

// ---- stopping, waking, the command

const { addPrompt, takePrompt } = await lib('prompts.js')
const { resumeText, stopText, denyText, usageText } = await lib('texts.js')
const NEXT5 = iso(T0 + 360 * MIN)
const names = (h) => h.commands.map((c) => c.argv.at(-1))
const only = (h, name) => h.commands.filter((c) => c.argv.at(-1) === name)
const stops = (h) => h.gate(h.account).suspension?.sessions
/** A Lipok session whose own reading has just reached the limit, in a turn that still runs. */
async function suspended({ role = 'worker', ...opts } = {}) {
  const h = await lipok(opts)
  h.account = h.env.CLAUDE_CODE_ACCOUNT_UUID ? await accountId(RAW) : 'default'
  h.register('local_a', { role })
  h.rates = [five(91), seven(23)]
  await h.begin('work')
  await respond(h)
  assert.equal(h.gate(h.account).block, true)
  return h
}
/** The same, after its next request was blocked and the turn ended: the core knows that it stopped. */
async function stopped(opts) {
  const h = await suspended(opts)
  await respond(h)
  await h.end()
  assert.equal(stops(h).local_a, 'stopped')
  return h
}
/** To where the app shows the next window, past the reset and its delay. */
async function reset(h, ms = 70 * MIN) {
  h.app = () => appAnswer(app5(3, NEXT5), app7(24))
  h.now = Math.max(h.now, T0 + ms - 5 * MIN)
  await h.advance(5 * MIN)
}

for (const role of ['worker', 'manager']) {
  await t(`${role}: at the limit the running turn is stopped at its next step, with no request`, async () => {
    const h = await lipok()
    h.register('local_a', { role })
    h.rates = [five(91), seven(23)]
    await h.prompt('go on', 'composer')   // the user's own turn, begun before the suspension
    assert.ok((await h.step()).isSame)
    await h.advance(1)
    for (let i = 0; i < 4; i++) assert.equal(await h.isSent(), false)   // each time it is asked
    assert.deepEqual(names(h), ['publish'])   // the report waits for the hook to end
    const { response, kinds } = h.last
    assert.deepEqual(kinds, ['text', 'stop'])
    assert.deepEqual({ ...response, answer: '' }, { turnId: h.turnId, index: 0, answer: '', toolUses: [], stopReason: 'end_turn', usage: null })
    assert.match(response.answer, /5-hour limit, reset time 2026-03-01 11:00 UTC/)
    assert.doesNotMatch(response.answer, /%/)   // the core's figures are of then, not of now
    await h.advance(1)
    assert.deepEqual(names(h), ['publish', 'stopped'])
    assert.deepEqual(h.commands[1].stdin, { provider: 'claude', session: 'local_a', account: 'default' })
    assert.equal(h.gate().state, 'WAITING_RESET')
    assert.equal(await h.isSent(), false)
    await h.advance(MIN)
    assert.equal(only(h, 'stopped').length, 1)   // one report for a stop
    assert.ok(!('local_a' in h.gate().restore.worked) || Date.parse(h.gate().restore.worked.local_a) < h.now - MIN)
  })
}
await t('a running subagent is stopped each time it asks, and that is no stop of the session', async () => {
  const h = await suspended()
  for (let i = 0; i < 4; i++) assert.equal(await h.isSent({ agentId: 'agent-1' }), false)
  assert.match(h.last.response.answer, /subagent was stopped and its work is not finished/)
  await h.advance(MIN)
  assert.equal(only(h, 'stopped').length, 0)
  await h.end()
  await h.prompt('a subagent ended', 'task-notification')   // the main turn its end starts
  assert.equal(await h.isSent(), false)
  await h.advance(1)
  assert.equal(only(h, 'stopped').length, 1)
})
await t('subagents are denied from DRAINING on, when requests still pass', async () => {
  const h = await lipok()
  assert.deepEqual(await h.spawn(), { model: 'm', agentId: 'agent-1' })
  h.rates = [five(88), seven(23)]
  await respond(h)
  assert.equal(h.gate().state, 'DRAINING')
  const { deny, ...rest } = await h.spawn()
  assert.match(deny, /5-hour limit: 88% used, limit 90%/)
  assert.deepEqual(rest, {})
  assert.equal(await h.isSent(), true)
  assert.equal(await h.isSent({ agentId: 'agent-1' }), true)
  await h.advance(MIN)
  assert.equal(only(h, 'stopped').length, 0)   // a denied subagent alone is no stop
  await h.advance(20 * MIN)
  assert.ok(!('deny' in await h.spawn()))   // the reading is too old: UNKNOWN stops nothing
})
await t('UNKNOWN blocks nothing: a broken or a missing gate.json', async () => {
  const h = await suspended()
  for (const text of ['{', null]) {
    const file = `${h.home}/usage/claude/default/gate.json`
    if (text === null) fs.rmSync(file); else fs.writeFileSync(file, text)
    assert.equal(await h.isSent(), true)
    assert.ok(!('deny' in await h.spawn()))
  }
})
await t('a gate.json that is refused for a while: the last one read decides', async () => {
  const h = await suspended()
  assert.equal(await h.isSent(), false)
  h.refuses = 'gate.json'
  assert.equal(await h.isSent(), false)
  assert.ok('deny' in await h.spawn())
})
await t('a hook that fails: the last gate read decides', async () => {
  const h = await suspended()
  h.clockFails = 1
  assert.equal(await h.isSent(), false)
  assert.match(h.last.response.answer, /5-hour limit, reset time/)
  assert.equal(h.clockFails, 0)
  h.clockFails = 1
  assert.ok('deny' in await h.spawn())
  assert.equal(h.clockFails, 0)
  const free = await lipok()
  await respond(free)
  free.clockFails = 1
  assert.equal(await free.isSent(), true)
  free.clockFails = 1
  assert.ok(!('deny' in await free.spawn()))
})
await t('a session\'s first request after a start is judged, before any timer has run', async () => {
  const h = await stopped()
  await h.load()
  assert.equal(await h.isSent(), false)
  await h.load()
  assert.ok('deny' in await h.spawn())
})
await t('not Lipok\'s, on the same suspended account: nothing is stopped, denied, kept or reported', async () => {
  const h = await stopped()
  const other = await session({ home: h.home, env: { CLAUDE_CODE_HOST_SESSION_ID: 'local_other' } })
  await other.start()
  const before = files(h)
  await other.prompt('hello', 'composer')
  assert.deepEqual(await other.step(), { isSame: true, seen: ['a', 'b'] })
  assert.deepEqual(await other.spawn(), { model: 'm', agentId: 'agent-1' })
  await other.end('aborted')
  await other.advance(10 * MIN)
  assert.deepEqual([other.commands.length, other.store.size, other.shown, other.count('process.run')], [0, 0, [], 0])
  assert.deepEqual(files(h), before)
  assert.match((await other.command('lipok-usage')).text, /Lipok does not run this session/)
  assert.deepEqual(files(h), before)
})

// ---- who passes

for (const kind of ['composer', 'bridge', 'sdk']) {
  await t(`Manager: a turn the user starts while suspended passes, all of it (${kind})`, async () => {
    const h = await stopped({ role: 'manager' })
    await h.prompt('what is the state?', kind)
    for (let i = 0; i < 3; i++) assert.equal(await h.isSent(), true)
    assert.ok('deny' in await h.spawn())
    assert.equal(await h.isSent({ agentId: 'agent-1' }), false)
    const { turnId } = h
    h.turnId = 'a turn whose start was not heard'
    assert.equal(await h.isSent(), false)
    h.turnId = turnId
    await h.end()
    await h.prompt('a worker says', 'peer')
    assert.equal(await h.isSent(), false)
    await h.end()
    await h.begin('')   // a turn that goes on by itself
    assert.equal(await h.isSent(), false)
  })
}
await t('worker: a turn the user starts while suspended does not pass', async () => {
  const h = await stopped()
  await h.prompt('go on', 'composer')
  assert.equal(await h.isSent(), false)
})
await t('Manager: no prompt of another origin passes', async () => {
  const h = await stopped({ role: 'manager' })
  for (const kind of ['peer', 'peer-send-message', 'task-notification', 'scheduled-trigger', 'plugin', 'unclassified', 'coordinator',
    'channel', 'auto-continuation', 'slack-ping', 'projects-relay']) {
    await h.prompt(`from ${kind}`, kind)
    assert.equal(await h.isSent(), false, kind)
    await h.end()
  }
  await h.prompt('<system-reminder>\nThe session "x" finished a turn.\n</system-reminder>', 'sdk')
  assert.equal(await h.isSent(), false)
  await h.end()
  for (const text of ['I hit my usage limit while you were working, but it has reset now. Please continue', '<ci-monitor-event>\nx', '<task-notification>x']) {
    await h.prompt(text, 'sdk')
    assert.equal(await h.isSent(), false, text)
    await h.end()
  }
  await h.prompt('not typed', 'composer', { isMeta: true })
  assert.equal(await h.isSent(), false)
})
await t('Manager: a prompt behind a running turn passes with its own turn, not with that one', async () => {
  const h = await suspended({ role: 'manager' })
  await h.prompt('stop, what is left?', 'composer')
  await h.prompt('a worker says', 'peer')
  assert.equal(await h.isSent(), false)
  await h.end()
  assert.equal(await h.isSent(), true)
  await h.end()
  assert.equal(await h.isSent(), false)
})
await t('Manager: typed before the suspension, begun after it: does not pass', async () => {
  const h = await lipok()
  h.register('local_a', { role: 'manager' })
  h.rates = [five(91), seven(23)]
  await h.begin('work')
  await h.prompt('then go on', 'composer')
  await respond(h)
  await h.end()
  assert.equal(await h.isSent(), false)
})
await t('Manager: a turn let through in one suspension is stopped in the next', async () => {
  const h = await stopped({ role: 'manager' })
  await h.prompt('hello', 'composer')
  assert.equal(await h.isSent(), true)
  const file = `${h.home}/usage/claude/default/gate.json`, gate = h.gate()
  gate.suspension.id = '20260301T120000Z'
  fs.writeFileSync(file, JSON.stringify(gate))
  assert.equal(await h.isSent(), false)
})
await t('a prompt and its turn: only a match without doubt is the user\'s', () => {
  const typed = (text, kind = 'composer') => ({ text, origin: { kind } })
  const list = []
  addPrompt(list, typed(' hi \n'))
  assert.equal(takePrompt(list, 'other'), null)
  assert.equal(takePrompt(list, ''), null)
  assert.equal(takePrompt(list, 'hi')?.isPerson, true)
  assert.deepEqual(list, [])
  addPrompt(list, typed('hi')); addPrompt(list, typed('hi', 'peer'))
  assert.equal(takePrompt(list, 'hi'), null)   // whose of the two it is, is not known
  assert.equal(takePrompt(list, 'hi'), null)
  addPrompt(list, typed('')); assert.equal(takePrompt(list, ''), null)
  const command = { ...typed('/x'), command: { name: 'x', args: '' } }
  addPrompt(list, command).isEntering = true
  assert.equal(takePrompt(list, ''), null)   // a turn that goes on by itself
  addPrompt(list, typed('news', 'peer')).isEntering = true
  assert.equal(takePrompt(list, 'the text of x'), null)   // which of the two, is not known
  list.length = 0
  addPrompt(list, typed('news', 'peer')).isEntering = true
  assert.equal(takePrompt(list, 'the text of x'), null)
  for (let i = 0; i < 200; i++) addPrompt(list, typed(`n${i}`))
  assert.equal(list.length, 50)
})
await t('Manager: a slash command and an image pass too, whose turn has another text or none', async () => {
  const h = await stopped({ role: 'manager' })
  await h.prompt('/status now', 'composer', { command: { name: 'status', args: 'now' }, begins: 'the text of the skill' })
  assert.equal(await h.isSent(), true)
  await h.end()
  await h.prompt('', 'bridge', { attachments: [{ type: 'image' }] })
  assert.equal(await h.isSent(), true)
  await h.end()
  await h.prompt('/waits', 'composer', { command: { name: 'waits', args: '' }, begins: null })
  await h.begin('the text of another')   // that prompt is no longer on its way
  assert.equal(await h.isSent(), false)
})
await t('a compaction is a request too', async () => {
  const w = await stopped()
  for (const trigger of ['auto', 'precompute', 'manual', 'plugin']) assert.ok((await w.compact(trigger)).skip, trigger)
  w.clockFails = 1
  assert.ok((await w.compact('auto')).skip)
  const h = await stopped({ role: 'manager' })
  assert.ok((await h.compact('auto')).skip)
  assert.deepEqual(await h.compact('manual'), { messages: [] })
  assert.ok((await h.compact('manual', 'agent-1')).skip)
  await h.prompt('hello', 'composer')
  assert.deepEqual(await h.compact('auto'), { messages: [] })
  const free = await lipok()
  assert.deepEqual(await free.compact('auto'), { messages: [] })
})
await t('a prompt that was dropped leaves no pass behind', async () => {
  const h = await stopped({ role: 'manager' })
  assert.deepEqual(await h.prompt('hello', 'composer', { drop: 'no' }), { drop: 'no' })
  await h.begin('hello')
  assert.equal(await h.isSent(), false)
  await h.end()
  await h.prompt('/x', 'composer', { command: { name: 'x', args: '' }, drop: new Error('failed beneath') }).catch(() => {})
  await h.begin('/x')
  assert.equal(await h.isSent(), false)
  await h.end()
  await h.prompt('hello', 'composer', { begins: 'changed on the way' })
  assert.equal(await h.isSent(), false)
})

// ---- the report

for (const [name, answer] of Object.entries({
  locked: () => line({ ok: false, reason: 'locked', detail: 'x' }), 'no answer': () => new Error('killed'),
})) {
  await t(`stopped, ${name}: kept and sent again, also by a fresh copy of the mod`, async () => {
    const h = await suspended(WITH_ACCOUNT)
    let works = false
    h.onCommand = () => (works ? undefined : answer())
    await respond(h)
    await respond(h)
    assert.equal(only(h, 'stopped').length, 1)   // a blocked step does not hurry the next try
    await h.advance(20_000)
    assert.equal(only(h, 'stopped').length, 2)
    assert.deepEqual([...h.store.keys()], ['session local_a'])
    assert.ok(![...h.store.values()].join().includes(RAW))
    await h.load()   // a restart
    works = true
    h.env.CLAUDE_CODE_ACCOUNT_UUID = 'another'
    await h.start()
    assert.equal(only(h, 'stopped').length, 3)
    assert.equal(only(h, 'stopped')[2].stdin.account, h.account)
    assert.equal(stops(h).local_a, 'stopped')
    assert.match(h.store.get('session local_a'), /"report":null/)
  })
}
await t('a report that is still kept when the model answers again is dropped: no message is needed', async () => {
  const h = await suspended()
  h.onCommand = () => line({ ok: false, reason: 'locked', detail: 'x' })
  await respond(h)
  await h.end()
  h.settings({ enabled: false })
  h.onCommand = (c) => (c.argv.at(-1) === 'stopped' ? line({ ok: false, reason: 'locked', detail: 'x' }) : undefined)
  const file = `${h.home}/usage/claude/default/gate.json`
  fs.writeFileSync(file, JSON.stringify({ ...h.gate(), state: 'DISABLED', block: false, launch: true, suspension: null }))
  await h.prompt('go on', 'composer')
  assert.equal(await h.isSent(), true)
  const n = only(h, 'stopped').length
  await h.advance(5 * MIN)
  assert.equal(only(h, 'stopped').length, n)
})
await t('stopped, refused for another reason: not sent again', async () => {
  const h = await suspended()
  h.onCommand = () => line({ ok: false, reason: 'no-suspension', detail: 'x' })
  await h.step()
  await h.advance(5 * MIN)
  assert.equal(only(h, 'stopped').length, 1)
  assert.match(h.store.get('session local_a'), /"report":null/)
})
await t('a report that is still kept when the user\'s own turn passes in the Manager\'s session goes out later', async () => {
  const h = await suspended({ role: 'manager' })
  h.onCommand = (c) => (c.argv.at(-1) === 'stopped' ? line({ ok: false, reason: 'locked', detail: 'x' }) : undefined)
  assert.equal(await h.isSent(), false)
  await h.end()
  await h.prompt('status?', 'composer')
  assert.match(h.store.get('session local_a'), /"report":\{/)
  assert.equal(await h.isSent(), true)
  await h.settle()
  assert.match(h.store.get('session local_a'), /"report":\{/)
  await h.end()
  h.onCommand = undefined
  await h.advance(5 * MIN)
  assert.equal(h.gate().suspension.sessions.local_a, 'stopped')
})
await t('a store that is locked: the request is still not sent, the report goes out, and is written later', async () => {
  const h = await suspended()
  h.storeFails = true
  let works = false
  h.onCommand = () => (works ? undefined : new Error('killed'))
  assert.equal(await h.isSent(), false)
  await h.advance(1)
  assert.equal(only(h, 'stopped').length, 1)
  h.storeFails = false
  await h.advance(20_000)
  assert.match(h.store.get('session local_a'), /"report":{/)
  works = true
  await h.advance(20_000)
  assert.equal(stops(h).local_a, 'stopped')
  assert.match(h.store.get('session local_a'), /"report":null/)
})

// ---- waking

for (const [role, words] of [['worker', /make the tree safe/], ['manager', /Leave a task or a lane that is paused as it is/]]) {
  await t(`${role}: after the reset the session wakes itself, once`, async () => {
    const h = await stopped({ role })
    await h.advance(30 * MIN)
    assert.equal(only(h, 'claim').length, 0)
    await reset(h)
    assert.deepEqual(names(h).filter((name) => name !== 'publish'), ['stopped', 'claim', 'take'])
    assert.deepEqual(only(h, 'claim')[0].stdin, { provider: 'claude', account: 'default', holder: 'lipok-guard' })
    assert.deepEqual(only(h, 'take')[0].stdin, { provider: 'claude', account: 'default', holder: 'lipok-guard', session: 'local_a' })
    assert.equal(h.woken.length, 1)
    assert.match(h.woken[0], words)
    assert.match(h.woken[0], /automatic message, not the user/)
    assert.equal(await h.isSent(), true)
    await h.advance(1)
    await h.end()
    await h.advance(20 * MIN)
    assert.equal(h.woken.length, 1)
    assert.equal(only(h, 'claim').length, 1)
    assert.equal(h.shown.filter(Boolean).length, 0)
  })
}
/** Two stopped sessions of one account; `b`, at its next tick, ends the suspension and wakes. */
async function pair() {
  const a = await stopped()
  const b = await session({ home: a.home, now: a.now, env: { CLAUDE_CODE_HOST_SESSION_ID: 'local_b' } })
  a.register('local_b')
  b.rates = [five(91), seven(23)]
  await b.start()
  await b.begin('work')
  await respond(b)
  await b.end()
  assert.equal(stops(a).local_b, 'stopped')
  a.now = T0 + 68.5 * MIN
  await a.advance(1)   // the timers of `a` that are due: the next look is at most 30 seconds away, the next tick more
  await reset(b)
  return [a, b]
}
await t('a session wakes within half a minute of the suspension\'s end, whoever ended it; only itself', async () => {
  const [a, b] = await pair()
  assert.deepEqual([a.woken.length, b.woken.length], [0, 1])
  assert.deepEqual(a.gate().resume.pending, ['local_a'])
  a.now = b.now
  await a.advance(30_000)
  assert.deepEqual([a.woken.length, b.woken.length], [1, 1])
  assert.equal(names(a).at(-3), 'stopped')   // it published nothing: the look at the file was enough
  assert.ok([a, b].every((h) => only(h, 'take').every((c) => c.stdin.session === h.env.CLAUDE_CODE_HOST_SESSION_ID)))
})
await t('a session that is not among those waiting claims nothing', async () => {
  const [a, b] = await pair()
  await b.end()
  await b.advance(8 * MIN)
  assert.deepEqual([a.gate().resume.pending, only(b, 'claim').length], [['local_a'], 1])
})
await t('a response the core has not heard of goes to it before the claim: then no message comes', async () => {
  const h = await stopped({ role: 'manager' })
  h.now = T0 + 65 * MIN + 5000
  h.rates = [{ ...five(3), resetsAt: NEXT5 }, seven(23)]
  await h.prompt('hello', 'composer')
  await respond(h)   // it ends the suspension
  assert.deepEqual(h.gate().resume.pending, ['local_a'])
  await h.end()
  h.now += 5000
  await h.prompt('go on', 'composer')
  await respond(h)   // the same values: held back
  await h.end()
  await h.advance(MIN)
  assert.deepEqual([h.woken.length, only(h, 'take').length], [0, 0])
})
await t('after a switch of accounts: woken when the first one\'s suspension ends, not while its own blocks', async () => {
  const h = await stopped(WITH_ACCOUNT)
  await h.load()
  h.env.CLAUDE_CODE_ACCOUNT_UUID = 'another'
  h.rates = []
  await h.start()
  await h.advance(5 * MIN)
  assert.match((await h.command('lipok-usage')).text, /stopped on another account/)
  const mine = `${h.home}/usage/claude/${await accountId('another')}`
  const blocks = { ...h.gate(h.account), account: await accountId('another') }
  h.settings({ enabled: false })   // any end will do: the core judges the first account again at its next reading
  py('lipok_usage', 'm.set_config({"usage_guard.enabled": False}, float(sys.argv[3]) / 1000, sys.argv[2])', h.home, String(h.now))
  assert.deepEqual(h.gate(h.account).resume.pending, ['local_a'])
  fs.mkdirSync(mine, { recursive: true })
  fs.writeFileSync(`${mine}/gate.json`, JSON.stringify(blocks))
  await h.advance(MIN)
  assert.equal(only(h, 'claim').length, 0)
  fs.rmSync(`${mine}/gate.json`)
  await h.advance(30_000)
  assert.equal(only(h, 'claim')[0].stdin.account, h.account)
  assert.equal(h.woken.length, 1)
  await h.end()
  await h.advance(MIN)
  assert.deepEqual([h.woken.length, h.store.size], [1, 0])
})
for (const [steps, agentId] of [[1], [3], [3, 'agent-1']]) {
  await t(`Manager: the user's own turn during the suspension is not its work, ${steps} steps${agentId ? ' and a subagent' : ''}: woken after it`, async () => {
    const h = await stopped({ role: 'manager' })
    await h.prompt('status?', 'composer')
    h.now = T0 + 66 * MIN
    for (let i = 0; i < steps; i++) {
      h.rates = [{ ...five(3 + i), resetsAt: NEXT5 }, seven(23)]
      await respond(h, i > 0 ? { agentId } : {})
      h.now += 20_000
    }
    await h.end()
    assert.equal(h.gate().block, false)
    await h.advance(MIN)
    assert.equal(h.woken.length, 1)
  })
}
for (const [name, lost] of Object.entries({ 'no answer': () => new Error('killed'), failed: () => line({ ok: false, reason: 'failed', detail: 'x' }) })) {
  await t(`take marked the message, but ${name}: no second message, and the user is told; also after a restart`, async () => {
    for (const [isRestarted, isWritten] of [[false], [true], [false, true]]) {
      const h = await stopped()
      h.onCommand = (c) => {
        if (c.argv.at(-1) !== 'take' || only(h, 'take').length > 1) return undefined
        py('lipok_usage', 'm.resume_take("claude", "default", "lipok-guard", "local_a", float(sys.argv[3]) / 1000, lambda r: False, sys.argv[2])', h.home, String(h.now))
        return lost()
      }
      h.app = () => appAnswer(app5(3, NEXT5), app7(24))
      h.now = T0 + 66 * MIN
      await h.advance(1)
      for (let i = 0; i < 9 && only(h, 'take').length === 0; i++) await h.advance(30_000)
      assert.equal(only(h, 'take').length, 1)
      if (isRestarted) { await h.load(); await h.start() }
      if (isWritten) { await h.prompt('go on', 'composer'); await respond(h); await h.end() }
      await h.advance(MIN)
      assert.equal(h.woken.length, 0)
      if (isWritten) assert.doesNotMatch(h.shown.at(-1) ?? '', /was not taken/)
      else assert.match(h.shown.at(-1), /^Write here to go on: .*was not taken/)
      assert.equal(JSON.parse(h.store.get('session local_a') ?? '{}').isTaking ?? false, !isWritten)
    }
  })
}
await t('a process that starts after the end wakes its session', async () => {
  const h = await stopped()
  await h.load()
  h.app = () => appAnswer(app5(3, NEXT5), app7(24))
  h.now = T0 + 70 * MIN
  await h.start()
  await h.advance(10_000)
  assert.equal(h.woken.length, 1)
})
for (const [command, reason] of [['claim', 'claimed'], ['claim', 'locked'], ['take', 'locked'], ['take', 'not-claimed']]) {
  await t(`${command} answered ${reason}: tried again, and woken once`, async () => {
    const h = await stopped()
    let n = 0
    h.onCommand = (c) => (c.argv.at(-1) === command && ++n < 3 ? line({ ok: false, reason, detail: 'x' }) : undefined)
    await reset(h)
    await h.advance(10 * MIN)
    assert.deepEqual([h.woken.length, n], [1, 3])
  })
}
await t('take answers false, or claim has nobody: nothing is sent, and it is not asked all the time', async () => {
  for (const [command, answer, asked] of [['take', { send: false }, 3], ['claim', { claim: null }, 3]]) {
    const h = await stopped()
    h.onCommand = (c) => (c.argv.at(-1) === command ? line({ ok: true, guard: 'on', ...answer }) : undefined)
    await reset(h)
    const before = only(h, command).length
    await h.advance(8 * MIN)
    assert.equal(h.woken.length, 0, command)
    if (command === 'claim') assert.equal(only(h, 'take').length, 0)
    assert.ok(before >= 1 && only(h, command).length <= asked + 1, `${command} ${only(h, command).length}`)
  }
})
await t('a new suspension between take and the message: no message, but a report again', async () => {
  const h = await stopped()
  h.onCommand = (c) => {
    if (c.argv.at(-1) !== 'take' || only(h, 'take').length > 1) return undefined
    fs.writeFileSync(`${h.home}/usage/claude/default/gate.json`, JSON.stringify({
      ...h.gate(), state: 'PAUSED_USAGE', block: true, launch: false, resume: null, suspension: { id: 'later', since: iso(h.now), ready: false, sessions: {} },
    }))
    return line({ ok: true, guard: 'on', send: true })
  }
  await reset(h)
  assert.deepEqual([only(h, 'stopped').length, names(h)[names(h).indexOf('take') + 1]], [2, 'stopped'])
  assert.equal(h.woken.length, 1)   // by the second take
})
for (const [name, made] of Object.entries({ dropped: () => ({ drop: 'a Stop stands' }), refused: () => { throw new Error('no') } })) {
  await t(`the message is ${name}: the user is told, until they write`, async () => {
    const h = await stopped()
    h.onWake = made
    await reset(h)
    assert.equal(h.woken.length, 1)
    assert.match(h.shown.at(-1), /^Write here to go on: /)
    await h.advance(10 * MIN)
    assert.equal(h.woken.length, 1)
    assert.match(h.shown.at(-1), /^Write here to go on: /)
    h.shown.length = 0
    await h.load()
    await h.start()
    await h.advance(MIN)
    assert.equal(h.woken.length, 1)
    assert.match(h.shown.at(-1), /^Write here to go on: /)
    await h.prompt('go on', 'composer')
    await h.settle()
    assert.equal(h.shown.at(-1), undefined)
    assert.equal(h.store.has('session local_a'), false)
  })
}
await t('a turn that runs when the suspension has ended: no message comes on top of it', async () => {
  const h = await stopped()
  h.app = () => appAnswer(app5(3, NEXT5), app7(24))
  h.now = T0 + 66 * MIN
  await h.prompt('are you there?', 'composer')
  await h.advance(5 * MIN)
  assert.equal(h.gate().block, false)
  assert.deepEqual([h.woken.length, only(h, 'claim').length], [0, 0])
  h.rates = [{ ...five(4), resetsAt: NEXT5 }, seven(24)]
  await h.step()
  await h.end()
  await h.advance(5 * MIN)
  assert.deepEqual([h.woken.length, only(h, 'take').length], [0, 0])   // it has worked by itself
})

await t('the message waits for the session to be idle: nothing is said meanwhile, but after a restart', async () => {
  const h = await stopped()
  h.onWake = () => 'waits'
  await reset(h)
  await h.advance(5 * MIN)
  assert.deepEqual([h.woken.length, h.shown.filter(Boolean).length], [1, 0])
  await h.load()
  await h.start()
  await h.advance(MIN)
  assert.equal(h.woken.length, 1)
  assert.match(h.shown.at(-1), /^Write here to go on: /)
})

// ---- the user's Stop

await t('a turn that ended as aborted: neither claim nor take, a notice, and the message stays; also after a restart', async () => {
  const h = await suspended()
  await respond(h)
  await h.end('aborted')
  await h.settle()
  await h.load()
  await h.start()
  await reset(h)
  await h.advance(10 * MIN)
  assert.deepEqual([only(h, 'claim').length, only(h, 'take').length, h.woken.length], [0, 0, 0])
  assert.deepEqual(h.gate().resume.pending, ['local_a'])
  assert.match(h.shown.at(-1), /^Write here to go on: .*stopped before that/)
  assert.match((await h.command('lipok-usage')).text, /stopped before that/)
  await h.prompt('go on', 'composer')
  assert.equal(h.shown.at(-1), undefined)
  h.rates = [{ ...five(4), resetsAt: NEXT5 }, seven(24)]
  assert.equal(await h.isSent(), true)
  await h.advance(1)
  await h.end()
  await h.advance(5 * MIN)
  assert.equal(h.woken.length, 0)
  assert.equal(h.store.size, 0)
})
await t('after a Stop: a turn the guard answered does not lift it, one the model answered does', async () => {
  const h = await suspended()
  await respond(h)
  await h.end('aborted')
  await h.prompt('a subagent ended', 'task-notification')
  await respond(h)
  await h.end()
  assert.match(h.store.get('session local_a'), /"isHalted":true/)
  const free = await lipok()
  await free.begin('work')
  await free.end('aborted')
  await free.settle()
  assert.equal(free.store.size, 1)
  await free.prompt('a subagent ended', 'task-notification')
  await respond(free)
  await free.end()
  await free.settle()
  assert.equal(free.store.size, 0)
})
await t('after a Stop the user writes: the session wakes later, also when that turn is stopped and has no text', async () => {
  const h = await suspended()
  await respond(h)
  await h.end('aborted')
  await h.prompt('a subagent ended', 'task-notification')
  await h.prompt('', 'bridge', { attachments: [{ type: 'image' }] })
  for (let i = 0; i < 2; i++) { await respond(h); await h.end() }
  await reset(h)
  assert.equal(h.woken.length, 1)
})
await t('a message sent in place of the running turn is no Stop; asking /lipok-usage does not lift one', async () => {
  const h = await suspended()
  await h.prompt('do this instead', 'composer')
  await h.end('aborted')
  await respond(h)
  await h.end()
  await reset(h)
  assert.equal(h.woken.length, 1)
  const other = await stopped()
  await other.stop()
  await other.prompt('/lipok-usage', 'composer', { command: { name: 'lipok-usage', args: '' }, drop: 'it starts no turn' })
  await reset(other)
  assert.equal(other.woken.length, 0)
})
await t('after a Stop: the notice goes when the core has nothing for the session any more', async () => {
  const h = await stopped()
  await h.stop()
  await reset(h)
  assert.match(h.shown.at(-1), /was stopped before that/)
  fs.writeFileSync(`${h.home}/usage/claude/default/gate.json`, JSON.stringify({ ...h.gate(), resume: null }))
  h.onCommand = () => line({ ok: true, guard: 'on' })
  await h.advance(5 * MIN)
  assert.equal(h.shown.at(-1), undefined)
})
await t('the notice goes when the session has ended', async () => {
  const h = await stopped()
  await h.stop()
  await reset(h)
  assert.match(h.shown.at(-1), /^Write here to go on: /)
  h.register('local_a', { ended: '2026-03-01T11:00:00Z' })
  await h.advance(5 * MIN)
  assert.equal(h.shown.at(-1), undefined)
})
await t('another conversation in the same process keeps nothing of the one before', async () => {
  const late = await lipok()
  await respond(late)
  late.now += 5000
  await respond(late)   // held back: it is of this conversation
  late.env.CLAUDE_CODE_HOST_SESSION_ID = 'local_c'
  late.register('local_c')
  await late.advance(5 * MIN)
  assert.ok(late.commands.every((c) => c.stdin.session !== 'local_c' || !c.stdin.worked_at))
  const h = await stopped()
  await h.stop()
  await h.settle()
  h.env.CLAUDE_CODE_HOST_SESSION_ID = 'local_c'
  h.register('local_c')
  await h.begin('Another Claude session sent a message: x')
  await h.step()
  await h.advance(1)
  await h.end()
  await reset(h)
  assert.equal(only(h, 'take')[0]?.stdin.session, 'local_c')
  assert.match(h.store.get('session local_a'), /"isHalted":true/)
})
await t('an aborted subagent is no Stop', async () => {
  const h = await stopped()
  await h.end('aborted', 'agent-1')
  await reset(h)
  assert.equal(h.woken.length, 1)
})
await t('what the store holds cannot be read: no claim, so nothing is used up', async () => {
  const h = await stopped()
  await h.load()
  h.storeFails = true
  await h.start()
  await reset(h)
  assert.equal(only(h, 'claim').length, 0)
  assert.match(h.shown.at(-1), /cannot act: the store/)
  h.storeFails = false
  await h.advance(5 * MIN)
  assert.equal(h.woken.length, 1)
})

// ---- the command

await t('/lipok-usage: from files alone, also while suspended', async () => {
  const h = await stopped()
  await h.advance(3 * MIN)
  await h.prompt('hello', 'bridge')
  const [ran, calls] = [h.commands.length, h.calls.length]
  const { text, ...rest } = await h.command('lipok-usage')
  assert.deepEqual(rest, { isTextDisplayOnly: true })
  assert.deepEqual(text.split('\n'), [
    'Lipok usage guard: WAITING_RESET. A usage limit was reached: 5-hour limit, reset time 2026-03-01 11:00 UTC',
    '- 5-hour limit: 91% used, resets 2026-03-01 11:00 UTC (read 3 min ago)',
    '- Weekly limit: 23% used, resets 2026-03-04 10:00 UTC (read 3 min ago)',
    'This session is stopped. Once the reset is confirmed the work goes on by itself, unless automatic resuming is switched off.',
    'The last prompt came from: bridge',
  ])
  assert.equal(h.commands.length, ran)
  assert.ok(h.calls.slice(calls).every(([name]) => !/process|mcp|usage|prompt/.test(name)))
})
await t('/lipok-usage: old readings, no files, files it does not know', async () => {
  const state = read('usage/states/PAUSED_USAGE/state.json')
  const now = Date.parse('2026-03-01T11:30:00Z')
  const gate = readGate(read('usage/states/PAUSED_USAGE/gate.json'), now)
  const about = { stoppedOn: null, gate, state, us: { id: 'session-b', role: 'worker' }, isHalted: false, origin: null, at: now }
  assert.match(usageText(about), /91% used, its reset was due 2026-03-01 11:00 UTC \(read 90 min ago, too old to count\)/)
  assert.match(usageText(about), /stopped at its next request/)
  const two = JSON.parse(state), at = Date.parse('2026-03-01T10:01:00Z')
  two.windows.five_hour.readings.get_usage = { used_percent: 90, measured_at: '2026-03-01T10:00:30Z', resets_at: '2026-03-01T11:00:00Z' }
  assert.match(usageText({ ...about, state: JSON.stringify(two), at }), /- 5-hour limit: 91% used/)   // the highest, as the core counts
  for (const odd of [undefined, '{', '{"windows": {"x": {}}}', '{"windows": {"x": {"label": "l", "readings": {}}}}']) {
    assert.match(usageText({ ...about, state: odd }), /No percentages can be read/)
  }
  const h = await lipok()
  assert.match((await h.command('lipok-usage')).text, /UNKNOWN.*\nNo percentages can be read for this account\.\nThis session is not stopped\./)
  h.clockFails = 1
  assert.match((await h.command('lipok-usage')).text, /cannot be read now/)
})
await t('no time is made up when the core gives none', () => {
  const gate = JSON.parse(read('usage/states/PAUSED_USAGE/gate.json'))
  gate.reason = '5-hour limit: 91% used, limit 90%'
  gate.windows[0].resets_at = null
  const g = readGate(JSON.stringify(gate), T0)
  for (const text of [stopText(g, false), stopText(g, true), denyText(g)]) assert.doesNotMatch(text, /\d\d:\d\d|minute|\d%/)
  gate.suspension.ready = true
  assert.match(stopText(readGate(JSON.stringify(gate), T0), false), /its reset is confirmed\. It goes on when you resume it/)
  gate.suspension.ready = false
  for (const windows of ['x', [null], [{ label: 'l', confirmed: null, resets_at: 'soon' }]]) {
    assert.doesNotMatch(stopText({ ...g, gate: { ...gate, windows } }, false), /\d/)
  }
  for (const role of ['worker', 'manager']) assert.match(resumeText(role), /already at work.*change nothing/)
})

await t('the raw account is on the command\'s stdin and nowhere else', async () => {
  const h = await lipok(WITH_ACCOUNT)
  h.app = () => appAnswer(app5(42), app7(24))
  h.onCommand = (c, n) => (n === 2 ? new Error(RAW) : n < 6 ? undefined : line({ ok: false, reason: 'failed', detail: RAW }))
  const logged = [], { log, warn, error } = console
  const note = (...args) => { logged.push(args) }
  Object.assign(console, { log: note, warn: note, error: note })
  try { await respond(h); await h.advance(25 * MIN) } finally { Object.assign(console, { log, warn, error }) }
  assert.ok(h.commands.length >= 8)
  assert.ok(h.commands.every((c) => c.stdin.account === RAW))
  assert.deepEqual(h.shown, [says('lipok.py usage-guard cannot read or write its files')])
  assert.ok(!JSON.stringify([h.calls, h.shown, logged]).includes(RAW))
  const all = fs.readdirSync(h.base, { recursive: true }).map((f) => path.join(h.base, f))
  assert.ok(all.some((f) => f.endsWith('history.jsonl') || f.endsWith('state.json')))
  for (const f of all) assert.ok(!f.includes(RAW) && !(fs.statSync(f).isFile() && fs.readFileSync(f, 'utf8').includes(RAW)), f)
})
await t('a second start does not double the timer', async () => {
  const h = await lipok()
  h.app = () => appAnswer(app5(42), app7(24))
  await h.start()
  await h.advance(20_000)
  const asked = h.count('mcp.call')
  await h.advance(4 * MIN)
  assert.equal(h.count('mcp.call'), asked + 1)
})
await t('the module loads by the engine\'s rules and calls no network and no model', () => {
  for (const f of fs.readdirSync(hooks).filter((name) => name.endsWith('.js'))) {
    assert.doesNotMatch(fs.readFileSync(`${hooks}/${f}`, 'utf8'), /import\s*\(|require\s*\(|node:|\$\.(http|model|agent)\b|\bfetch\s*\(/, f)
  }
  assert.deepEqual(JSON.parse(fs.readFileSync(`${hooks}/hooks.json`, 'utf8')), { modules: ['./register.js'] })
  assert.equal(JSON.parse(fs.readFileSync(`${hooks}/../.claude-plugin/plugin.json`, 'utf8')).name, 'lipok-guard')
})
// last, since it reads what every test above was shown
await t('each status line says what matters in its first 40 characters: the desktop app cuts it there', () => {
  const lines = [...statusLines]
  const kinds = [/^Write here to go on: .*stopped before that/, /^Write here to go on: .*was not taken/, /^Lipok usage guard cannot act: /]
  for (const kind of kinds) assert.ok(lines.some((text) => kind.test(text)), `${kind} was never shown`)
  for (const text of lines) {
    assert.match(text.slice(0, 40), /^(Write here to go on: usage is back\.|Lipok usage guard cannot act:)/)
    assert.match(text, /Lipok usage guard/)
  }
})

console.log(`PASS=${pass} FAIL=${fail}`)
process.exit(fail === 0 ? 0 : 1)
