// Run by tests/guard.sh: node test.mjs <register.js> <work dir> <python>
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { host } from './host.mjs'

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
  try { await Promise.race([f(), late]); pass += 1 } catch (e) { fail += 1; console.log(`FAIL ${name}: ${e.stack}`) }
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
await t('at the limit the core suspends; this module stops nothing', async () => {
  const h = await lipok()
  h.rates = [five(91), seven(23)]
  await respond(h)
  assert.deepEqual([h.gate().state, h.gate().block], ['PAUSED_USAGE', true])
  assert.deepEqual(h.shown, [])
  assert.ok((await h.step()).isSame)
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
    assert.doesNotMatch(fs.readFileSync(`${hooks}/${f}`, 'utf8'), /import\s*\(|require\s*\(|node:|\$\.(http|model|prompt)\b|\bfetch\s*\(/, f)
  }
  assert.deepEqual(JSON.parse(fs.readFileSync(`${hooks}/hooks.json`, 'utf8')), { modules: ['./register.js'] })
  assert.equal(JSON.parse(fs.readFileSync(`${hooks}/../.claude-plugin/plugin.json`, 'utf8')).name, 'lipok-guard')
})

console.log(`PASS=${pass} FAIL=${fail}`)
process.exit(fail === 0 ? 0 : 1)
