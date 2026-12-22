# Usage guard: the core

`skills/lipok/scripts/lipok_usage.py` keeps one picture of how much of a provider's usage limit is
spent, shared by every project and session, and says what may be done now. It measures nothing and
stops nothing itself: something outside publishes readings, and callers ask for the gate. This file is
its contract; the measurements behind it are in [spike.md](spike.md). What a person types is in
[commands.md](commands.md).

**Its callers in Lipok.**

- The mod `skills/lipok-guard` ([its README](../../skills/lipok-guard/README.md)), in each session that
  Lipok runs: it publishes readings, reads `gate.json` before the session's requests, reports `stopped`,
  and resumes its own session with `claim` and `take` under the holder `lipok-guard`.
- `lipok.py chunk`, `item` and `bump` ask `session_gate` for the account of the lane's worker before
  they write anything, and refuse new work from DRAINING on (exit 5; `lipok.py` help, "launch rules").
- The Manager's watcher, `lipok_watch.py`, holds its batches while the Manager's account is suspended.
  It also resumes this task's sessions that are still pending 10 minutes after their suspension ended,
  with `claim` and `take` under the holder `lipok-watch <watcher id>`, and prints `USAGE-RESUME
  <session>` for each one the core gives out.

**Two ways in.** Python code calls the functions ("Functions for callers"). Everything else, such as a
mod in JavaScript, runs `lipok.py usage-guard` ("Commands") and may read `gate.json` itself. The
module's own command line is for its tests.

Examples that the code writes and reads exactly (`tests/usage.sh` proves it):
[`tests/fixtures/usage/`](../../tests/fixtures/usage): `config/`, `readings/` (messages to publish),
`states/<STATE>/state.json` and `gate.json`, `states/RESUME_PENDING/`, a NORMAL account with a
session still to resume, and `commands.json`, the commands from a limit reached to one resume: what
goes in, the exit code and what comes out.

## Files

Under `~/.lipok` (`LIPOK_HOME`). Only this module writes them, whole and under a lock.

| File | Holds |
|---|---|
| `config.json` | the user's settings, in its `usage_guard` object |
| `usage/<provider>/<account>/state.json` | readings, state, suspension, sessions to resume (fields: `new_state`) |
| `usage/<provider>/<account>/gate.json` | what a caller may do, derived from `state.json` and written after it |
| `usage/<provider>/<account>/history.jsonl` | changes, never one line for each reading; the newest 1000 lines; a line that cannot be written is dropped |

`<account>`, the account's **id**, is the first 12 hex digits of the SHA-256 of the raw account without
the white space around it, in UTF-8 (`example-account` is `49ef96505961`), or `default` when none is
given or it is blank. Publishing answers it. The raw value is never written or printed.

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

No file means the guard is off, and so does a file whose `usage_guard` object is missing or empty, `{}`
included: it counts as no settings (the commands answer `guard: unset`). Unknown fields are kept. A file that cannot be used is an error
(`ConfigError`), never "off". `set_config` judges every account again at once and returns in
`missed` those it could not reach; each of these follows at its next publish, or when `set_config` is
called again, also with no change. An edit by hand takes effect at each account's next publish.
`guard_switch` tells an `enabled` that was never set (`None`) from one set to `false`.

### gate.json

| Field | Meaning |
|---|---|
| `schema`, `provider`, `account` | `1`, and whose gate it is |
| `state`, `reason` | below; the reason is one line of English |
| `block` | make no model request |
| `launch` | new work may start |
| `windows` | the exhausted windows: `id`, `label`, `used_percent`, `limit`, `resets_at`, `confirmed` (when the reading that showed its reset was measured, or null). The suspension can go on after one is confirmed: count down only to a `resets_at` whose `confirmed` is null |
| `suspension` | null, or `id`, `since`, `ready` (only a resume by hand is missing), `sessions` {id: `stopping` or `stopped`} |
| `resume` | null, or `suspension`, `by`, `ended_at` (when the suspension ended, perhaps long ago; in a file written before it was added, its `updated_at`, a little later) and `pending`, the sessions still to resume |
| `restore` | not for callers: what a lost `state.json` is restored from |
| `updated_at`, `fresh_until` | when it was written, and the last second it holds |

While suspended, `reason` says of each exhausted window when it resets, that its reset is confirmed, or
that its reset time had passed and no reading had confirmed it yet; and when only another limited
window without a fresh reading holds the suspension, it names that window. Its figures, and
`used_percent` and `limit` in `windows`, are those of the last reading that was at the limit and the
limit of then. `updated_at` is not their time, since a change of settings or a report renews it: do not
show them as the use or the limit of now.

`restore` names every session that published in the last 30 days, so the file grows with them: about
55 KB at 400 sessions that also reported work.

**A reader of the file alone** applies these rules, the first that fits:

| The file | Read it as |
|---|---|
| is missing, is not JSON, or its `schema` is not `1` | UNKNOWN |
| `suspension` is not null, or `state` is DISABLED | what it says, however old |
| `updated_at` is more than 60 seconds ahead of the clock | UNKNOWN: written under a wrong clock |
| `fresh_until` is not null and has passed | UNKNOWN |
| anything else | what it says |

UNKNOWN here is `block` false and `launch` true. `read_gate` does all this, and where the file is
missing or broken it answers from `state.json`, which may hold a suspension: a reader of the file alone
gets the same by publishing a reading, whose answer holds the gate and which writes the file again. If a
writer dies between the two files, the gate is as it was before until the account's next publish or
`set_config`.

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
optionally `account` (raw), `session` and `worked_at`.

- `measured_at` is when the answer was true: for a value kept from the last API response
  (`$.session.usage()`), the time of that response. Where the age of an answer is not known (the app's
  `get_usage`), it is the time of the call, taken before it. An old answer that names its reset time
  cannot end a suspension that way: by then that time has passed, and the reading does not count. An
  answer with no reset time has no such guard: an old one that shows the window under its limit can
  end a suspension. How old a `get_usage` answer can be has not been measured; a caller measures that
  before it publishes such answers.
- `worked_at` is when the `session` last had an answer of the model to a request of its own; leave it out
  when that is not known. A turn that the guard itself answered is none. It is the only proof that a
  session went on by itself ("Resuming").

The rules:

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
Nor is one `stopping` that has been quiet for 6 hours, neither seen by the registry (`last_seen`) nor
publishing: it may be dead. It may be idle too, so this changes only who is waited for: when it reports
that it stopped it is among the stopped ones, and a stopped session stays there however quiet it is.
A session that is idle but publishes, from a timer, is not quiet: it stays `stopping`, and the account
PAUSED_USAGE, until it reports that it stopped or ends. So `stopping` includes idle sessions that have
not been blocked yet.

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

## Commands

For callers outside Python: `lipok.py usage-guard <command>`, one JSON object on stdin (UTF-8) and one
line of JSON on stdout, also for a refusal or an error. They do what the function of the same row does
("Functions for callers"). `lipok.py usage` is another command, which reads transcripts.

`lipok.py config` and `usage-guard set|status|enable|disable|resume` are for people and print text
([commands.md](commands.md)), but for `status --json`; they wait 10 seconds for a lock.

- **Run** `python -I`, or `python3 -I` where there is no `python` (as
  `$(command -v python || command -v python3) -I <path of lipok.py> usage-guard <command>`). Many Linux
  systems have no `python`; on Windows `python3` can be the Store's stub, which prints no JSON.
- **Write the message and close stdin**: the command reads it to its end, and waits while it is open.
- **The answer** is one line of JSON on stdout, ending in `\n` (`\r\n` on Windows); nothing goes to
  stderr. Anything else, such as no output, a part of a line or text, is a failure: try again.
- **How long.** A command waits 2 seconds for each lock it needs and is then refused `locked`. `publish`,
  `stopped` and `claim` take one lock, the account's (`state.json.lock`); `take` two, first the one of
  the provider's resumes (`usage/<provider>/resume.lock`), then the account's, so it can wait 4 seconds.
  The work itself usually takes about 0.3 seconds with Python's start. On Windows a file that another
  process has open cannot be read, replaced or deleted for that while: each read, replace or delete of
  `config.json`, of an account's files (`state.json`, `gate.json`, `history.jsonl`; `claim` and `take`
  also read the other accounts') or of a lock file can then add up to 5 seconds, and each session file
  up to 1 second. So there is no short upper bound; 10 seconds is an estimate of what is ample, not a
  measurement. A reader of `gate.json` keeps it open as briefly as it
  can.
- **Do not kill a command.** One killed while it holds a lock leaves the lock file behind (so, rarely, does
  one that could not delete it on Windows within 5 seconds): every command of that account (for `resume.lock`, every `take` of the provider) is then refused `locked` until the
  file is 120 seconds old, when the next command takes it over. A caller whose own time is shorter, such
  as a hook, starts `publish` or `stopped` detached from its own process, not in a process group or job
  that ends with the hook, which would end the command too, and lets it run to its end; an answer it did not wait for
  counts as none (below). Sending a reading or a report again does no harm.
- **Try again** after `locked`, `failed` (exit 1) or no answer. Above all `stopped`: a session whose
  report is lost is never resumed. Keep the report and send it again until it is answered `ok`, or
  refused for another reason.
- **`take` is the exception: call it only where its answer can be waited for.** It marks the session's
  message as sent before it answers, so a `take` that was answered `send: true` but whose answer was
  lost has used that message up: asked again, it answers `send: false`, and the session is not resumed.
  After `locked` nothing was marked, and `take` may be asked again. After `failed` it may have been
  marked: asked again, it answers `send: false` then, and that message is lost, never doubled.

| Command | In | Out, with `ok: true` and `guard` | Function |
|---|---|---|---|
| `publish` | a message ("Readings") | `account` (the id), `kept` [window ids], `ignored` and `refused` [[id, why]], `gate` | `publish_message` |
| `stopped` | `provider`, `session`, optionally `account` | `gate` | `session_stopped` |
| `claim` | `provider`, `account`, `holder` | `claim`: null when nobody can be given out now (`gate.resume` may still name some that wait), or `suspension`, `by`, `ended_at`, `expires`, `sessions` [{`id`, `project`, `task`, `lane`}] | `resume_claim` |
| `take` | `provider`, `account`, `holder`, `session` | `send`: whether to send this session its message now | `resume_take` |

- **`account` is the raw value only in `publish`.** The others take the id that `publish` answers and
  `gate.json` holds, and refuse anything else (`bad-account`).
- `gate` is the object of `gate.json`. `holder` is a name the caller makes up for itself and keeps.
- `claim` and `take` leave alone a session whose lane is paused by hand: `paused: yes` in the Manager's
  record of the lane, `<task>/lanes/<N>/state.md`, the only file of a pause they read (not the
  worker's `lane-state.md`). A pause by hand counts only once `paused: yes` is written there; until
  then the session is resumed like any other. While that file cannot be read, the session stays pending.

| Exit | Meaning | Out |
|---|---|---|
| 0 | done | as above |
| 1 | an error: a file cannot be read or written, or something else failed | `ok: false`, `reason: "failed"`, `detail` |
| 2 | the command line is wrong | `ok: false`, `reason: "usage"`, `detail`; for an unknown command a line of text |
| 4 | refused | `ok: false`, `reason`, a short fixed name, and `detail`, one line for people |

Reasons: `bad-message` (not a JSON object of these keys), `not-supported` and `bad-adapter` (the
provider), `bad-account`, `bad-session`, `bad-source`, `bad-time`, `future-reading`, `bad-reading`,
`no-reading`, `bad-holder`, `not-registered`, `no-account`, `no-suspension`, `claimed`, `not-claimed`,
`newer-schema`, and `locked`: another process held a lock for longer than the command waits; try
again.

`guard` is `on`, `off`, `unset` (nobody has set `enabled`) or `unusable` (the settings cannot be used; the
gate's `reason` says why). **While it is `unset`, nothing is written** for an account without a folder: the
gate is DISABLED, `claim` null and `send` false. Only the shape of the message, the provider's name and
the form of `account` (in `publish` a string, elsewhere an id) are checked then, and in the other
commands that their strings are not empty; not the other values. An account that has one is served
as with `off`, so that a suspension ends when the settings file is removed.

## Functions for callers

`now` is seconds since the epoch; `home` defaults to `~/.lipok`. `Refused` carries a short `reason`.

| Function | For |
|---|---|
| `publish_message(text, now, home)`, `publish(...)` | a reading in; the result has the account's id and its new `gate` |
| `answer(command, data, now, paused, home)` | what the commands run |
| `session_gate(session, now, home)` | the gate of a session's account |
| `read_gate(provider, now, account, session, home)` | the same by account id, by session, or of the only account |
| `session_stopped(provider, session, now, account, home)` | a session reports that it stopped because of the gate |
| `resume(provider, account, now, home)` | the resume by hand |
| `resume_claim(provider, account, holder, now, paused, home)` | the sessions to resume, for one caller at a time |
| `resume_take(provider, account, holder, session, now, paused, home)` | whether to send this session its message now |
| `load_config(home)`, `guard_switch(home)`, `set_config(changes, now, home, turn_on, report)` | settings; `turn_on` sets `enabled` where it was never set, `report` is a list that gets what changed for each account |
| `people(command, args, now, paused, home)` | the commands people type: the exit code and the text |
| `overview(now, paused, home)` | what `usage-guard status --json` answers |
| `read_state`, `window_view`, `read_history`, `all_accounts` | what a display needs |

`read_gate` and `session_gate` write nothing and raise nothing for what is missing, broken or not
supported: that is UNKNOWN with the reason, or DISABLED when the guard is off.

**Stopping.** Only a session that reported that it stopped (`session_stopped`, the command `stopped`) is
resumed, so a session that is blocked must report it. A report that comes after the suspension ended
still counts: the session joins those to resume.

**Resuming.** When `gate.resume` is not null, one caller takes `resume_claim`, then for each session
calls `resume_take` and sends the message only on `True`. The session is marked before the message goes
out, so a crash can lose one message and never doubles one. A claim is free again 120 seconds after its
holder's last call, and at once when it expires more than 180 seconds from now (120, and the 60 a clock
may be ahead): it was made under a clock that was ahead. Both calls can be refused with `locked`: try
again. `paused(record)` gets the session's registry record and says whether its lane
is paused by hand: that session, like one that has ended, is left alone. Both calls ask it, under a lock,
so it must be quick and must not call this module; `None` means that it cannot tell now. Such a session,
one whose record cannot be read at that moment, or one that now runs on another account that is
suspended, stays pending.

**Nobody may be there when a suspension ends**, and the sessions stay pending until somebody claims them;
`ended_at` says since when. One that has worked by itself since, on any account, is left alone: it must
have published a `worked_at` later than `ended_at` and than its own report that it stopped. A publish
without one proves nothing, since a stopped session may publish from a timer, so that session gets its
message.

A session that stopped on several accounts is resumed once: by the first of them to end while the one it
is on now is not suspended. The one it is on now is where it last published or stopped: a stopped
session that goes back to an earlier account has to publish there, with its `session`; until it does, it
waits for the later account's suspension to end. The message can still reach a session at work, one that
did not report it, so it must be one that does no harm there. When a new suspension starts first, the
sessions not yet resumed go into it as stopped, but for those that have reported work since on this
account.

**After a switch of accounts** nobody may publish for the first account any more. Its reset is then never
confirmed, and the sessions that stopped on it and wait for it are not woken, although the account they
are on now blocks nothing. The way out is the resume by hand, `resume()` or `lipok.py usage-guard
resume`, for the first account; `usage-guard status` names such an account.

## Adding a provider

Put `lipok_usage_<name>.py` beside the module, with `PROVIDER`, a dict of `make_provider`'s arguments; no
other file changes. Its docstring describes each one: how usage is measured, what can be blocked, whether
a reset can be confirmed, whether it may resume by itself, how long a reading counts, the windows (each
with its `option` for `usage-guard set`, by default its id), and `normalize(raw)`, which turns the
provider's answer into windows. A name without such a file is "not supported" and never has a number.
`simulated` reads scripted readings from a file (`simulated_readings`), for tests.

## Known limits

- A request already sent when a limit is reached is not called back, so the use can pass the limit a
  little.
- A DRAINING gate holds only while its reading is fresh (`fresh_until`). Once that reading is too old,
  the gate reads UNKNOWN, and the next launch goes on with only a warning, on a usage nobody knows. A
  suspension holds however old its reading is.
- A watcher first armed during a suspension with settings that cannot be used does not hold.
- A held account whose files are deleted keeps the watcher's hold until they are back or the guard is
  off; the watcher's stderr says so.
- The core cannot give a claim back. While sessions of other tasks stay pending, the watcher's claim
  keeps other callers out for up to 120 seconds.
