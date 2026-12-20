# Usage guard: the core

`skills/lipok/scripts/lipok_usage.py` keeps one picture of how much of a provider's usage limit is
spent, shared by every project and session, and says what may be done now. It measures nothing and
stops nothing itself: something outside publishes readings, and callers ask for the gate. Nothing
calls it yet. This file is its contract; the measurements behind it are in [spike.md](spike.md).

Examples that the code writes and reads exactly (`tests/usage.sh` proves it):
[`tests/fixtures/usage/`](../../tests/fixtures/usage): `config/`, `readings/` (messages to publish),
`states/<STATE>/state.json` and `gate.json`, and `states/RESUME_PENDING/`, a NORMAL account with a
session still to resume.

## Files

Under `~/.lipok` (`LIPOK_HOME`). Only this module writes them, whole and under a lock.

| File | Holds |
|---|---|
| `config.json` | the user's settings, in its `usage_guard` object |
| `usage/<provider>/<account>/state.json` | readings, state, suspension, sessions to resume (fields: `new_state`) |
| `usage/<provider>/<account>/gate.json` | what a caller may do, derived from `state.json` and written after it |
| `usage/<provider>/<account>/history.jsonl` | changes, never one line for each reading; the newest 1000 lines; a line that cannot be written is dropped |

`<account>` is a short hash of the raw account, or `default` when none is given. The raw value is
never written or printed.

### Settings

| `usage_guard.` | Default | Range |
|---|---|---|
| `enabled` | `false` | |
| `five_hour_limit`, `weekly_limit` (claude's) | no limit | 1 to 100 |
| `providers.<name>.limits.<window>` (any other provider) | no limit | 1 to 100 |
| `warning_margin` | 5 | 0 to 99 |
| `stop_new_agents_margin` | 2 | 0 to 99, not above `warning_margin` |
| `auto_resume` | `true` | |
| `resume_delay_minutes` | 5 | 0 to 1440 |
| `notifications` | `true` | for callers; the core sends nothing |

No file means the guard is off. Unknown fields are kept. A file that cannot be used is an error
(`ConfigError`), never "off". `set_config` judges every account again at once and returns in
`missed` those it could not reach; each of these follows at its next publish, or when `set_config` is
called again, also with no change. An edit by hand takes effect at each account's next publish.

### gate.json

| Field | Meaning |
|---|---|
| `schema`, `provider`, `account` | `1`, and whose gate it is |
| `state`, `reason` | below; the reason is one line of English |
| `block` | make no model request |
| `launch` | new work may start |
| `windows` | the exhausted windows: `id`, `label`, `used_percent`, `limit`, `resets_at` |
| `suspension` | null, or `id`, `since`, `ready` (only a resume by hand is missing), `sessions` {id: `stopping` or `stopped`} |
| `resume` | null, or `suspension`, `by` and `pending`, the sessions still to resume |
| `restore` | not for callers: what a lost `state.json` is restored from |
| `updated_at`, `fresh_until` | when it was written, and the last second it holds |

**A reader of the file applies `fresh_until` itself**: when it is not null and has passed, the gate
reads as UNKNOWN with `block` false and `launch` true. A suspension has none and holds until it is
ended. `read_gate` does this. If a writer dies between the two files, the gate is as it was before
until the account's next publish or `set_config`.

## States

Each account has one. Every limited window gives one by its highest fresh reading, and the strongest
decides: PAUSED_USAGE, DRAINING, WARNING, UNKNOWN, NORMAL.

| State | When | `block` | `launch` |
|---|---|---|---|
| NORMAL | every limited window is below its warning threshold, or no limit is set | | yes |
| WARNING | at `limit - warning_margin` | | yes |
| DRAINING | at `limit - stop_new_agents_margin` | | no |
| PAUSED_USAGE | suspended, a session is still `stopping` | yes | no |
| WAITING_RESET | suspended, no session is `stopping` (or there was none) | yes | no |
| UNKNOWN | a limited window has no fresh reading, or the settings cannot be used | | yes |
| DISABLED | the guard is off | | yes |

"At" includes equality; no threshold is below 1. For a provider whose `block` is `launch-only`,
`block` stays false; with `none`, `launch` stays true as well.

## Readings

A message is a JSON object: `provider`, `source`, `measured_at`, `raw` (the provider's own answer) and
optionally `account` (raw) and `session`. `measured_at` is when the answer was true: for a value kept
from the last API response, the time of that response.

- The newest reading of each source in the current window is kept, whatever order they arrive in (only
  around a moved reset, below, can the order matter, until each source reads again). They are never
  summed.
- A later reset time starts a new window and drops the old readings. An earlier one is an old reading,
  unless the same source measured it later than its own last kept reading and than those of the current
  window, and that reset was still ahead then: the provider moved the reset, and this is a new window
  too. If another source still names the later reset, the window changes with each of the two.
- A reading counts until it is older than the provider's `stale_seconds` (claude: 15 minutes) or its
  window's reset has passed.
- A window the provider's record does not declare is kept and shown, and has no limit.

## Suspension

A fresh reading at or over a limit starts one. It notes each exhausted window, also those exhausted
later, and the account's sessions: the running ones in the registry (`sessions/<id>.json`) whose
`provider` is this one (none given: `claude`) and whose newest reading was published for this account.
A session that never published belongs to the only account there is; with several it is not counted.

It ends only in these ways (`by`):

| `by` | When |
|---|---|
| `reset` | for every exhausted window, a reading of a later window under its limit, measured at least `resume_delay_minutes` after the noted reset time |
| `limits` | the limit of every exhausted window was raised or removed |
| `disable` | the guard was turned off |
| `manual` | `resume()`: refused while a fresh reading is at or over a limit |

- `reset` and `limits` mix by window (it is then `reset`), and both also need a fresh reading under the
  limit of **every** limited window. Time alone, readings that grow old, a lower reading of the same
  window, a moved reset and broken settings end nothing.
- With `auto_resume` off, or a provider with `confirm_reset: no` or `resume: manual`, a confirmed reset
  sets `ready` and waits for `resume()`.
- A window whose reset time nobody ever gave cannot be confirmed: `limits`, `disable` or `manual`.
- A broken or lost `state.json` does not end it: it goes on from `gate.json`, which also names its
  sessions. A broken file is kept as `state.json.broken-<time>`.

## Functions for callers

`now` is seconds since the epoch; `home` defaults to `~/.lipok`. `Refused` carries a short `reason`.

| Function | For |
|---|---|
| `publish_message(text, now, home)`, `publish(...)` | a reading in; the result has the account's id and its new `gate` |
| `session_gate(session, now, home)` | the gate of a session's account |
| `read_gate(provider, now, account, session, home)` | the same by account id, by session, or of the only account |
| `session_stopped(provider, session, now, account, home)` | a session reports that it stopped because of the gate |
| `resume(provider, account, now, home)` | the resume by hand |
| `resume_claim(provider, account, holder, now, paused, home)` | the sessions to resume, for one caller at a time |
| `resume_take(provider, account, holder, session, now, paused, home)` | whether to send this session its message now |
| `load_config(home)`, `set_config(changes, now, home)` | settings |
| `read_state`, `window_view`, `read_history`, `all_accounts` | what a display needs |

`read_gate` and `session_gate` write nothing and raise nothing for what is missing, broken or not
supported: that is UNKNOWN with the reason, or DISABLED when the guard is off.

**Stopping.** Only a session that reported `session_stopped` is resumed, so a session that is blocked
must report it. A report that comes after the suspension ended still counts: the session joins those
to resume.

**Resuming.** When `gate.resume` is not null, one caller takes `resume_claim`, then for each session
calls `resume_take` and sends the message only on `True`. The session is marked before the message goes
out, so a crash can lose one message and never doubles one. A claim is free again 120 seconds after its
holder's last call. Both calls can be refused with `locked`: try again. `paused(record)` gets the
session's registry record and says whether its lane is paused by hand: that session, like one that has
ended, is left alone. Both calls ask it, under a lock, so it must be quick and must not call this
module. A session whose record cannot be read at that moment, or that now runs on another account that
is suspended, stays pending.

A session that stopped on several accounts is resumed once: by the first of them to end while the one it
is on now is not suspended. The one it is on now is where it last published or stopped: a stopped
session that goes back to an earlier account has to publish there, with its `session`; until it does, it
waits for the later account's suspension to end. A session that went on by itself, on another account,
gets its message all the same, so it must be one that does no harm to a session at work. When a new
suspension starts first, the sessions not yet resumed go into it as stopped.

## Adding a provider

Put `lipok_usage_<name>.py` beside the module, with `PROVIDER`, a dict of `make_provider`'s arguments;
no other file changes. Its docstring describes each one: how usage is measured, what can be blocked,
whether a reset can be confirmed, whether it may resume by itself, how long a reading counts, the
windows, and `normalize(raw)`, which turns the provider's answer into windows. A name without such a
file is "not supported" and never has a number. `simulated` reads scripted readings from a file
(`simulated_readings`), for tests.
