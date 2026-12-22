# Usage guard: the commands you type

The usage guard holds one set of limits for how much of a provider's usage allowance Lipok may spend,
for every project and session. These commands set the limits and show where things stand. They call no
model and spend nothing.

**What holds the work.** In the sessions Lipok runs, the mod `skills/lipok-guard`, which the installer
copies beside the skills, reports the usage after the model's answers and stops the session's requests
at a limit ([its README](../../skills/lipok-guard/README.md)). `lipok.py chunk`, `item` and `bump` start
no new work from DRAINING on. After a reset that a reading confirms, each stopped session is told once
to go on, but for a lane paused by hand, a session whose last turn you stopped (Stop, Esc), which
its mod does not wake (you write in it, or a task's watcher has the Manager tell it 10 minutes
later), and, with `auto_resume` off, every session until `usage-guard resume`.
Where nothing reports the usage, the limits are kept and `status` says "no reading yet". A
request already on its way when a limit is reached is still finished, so the use can go a little over
the limit.

The guard is off until you set a limit or turn it on, and an upgrade does not turn it on.

`lipok.py` stands for `python -I <path of lipok.py>` (`python3` where there is no `python`).

## Limits

```
lipok.py usage-guard set --5h 90 --weekly 95     both limits, in percent of the provider's allowance
lipok.py usage-guard set --weekly 85             one of them; the other stays
lipok.py usage-guard set --5h none               no limit for that window
```

A limit is a number from 1 to 100; 100 keeps nothing in reserve. The first limit set this way also turns
the guard on. After `usage-guard disable` it does not: the limits change, the guard stays off, and the
last line says so.

`--5h` and `--weekly` are the windows of `claude`. Another provider has its own:
`usage-guard set --provider NAME --WINDOW PERCENT`; with a wrong window the command names the right ones.

## On and off

```
lipok.py usage-guard enable
lipok.py usage-guard disable
```

`disable` keeps the limits. It also ends a suspension, and says which, with the sessions left to resume.
`enable` with no limits set says that nothing is limited yet.

A limit holds only while something measures the use. Where the guard is on and a limited provider has no
fresh reading, the last line says so: `GUARD on, but claude has no fresh reading: no limit is enforced
now`.

## Where things stand

```
lipok.py usage-guard status
lipok.py usage-guard status --json
```

`status` only reads. For each account it shows its state and why, each window's use, limit and reset time
and how old the reading is, and the sessions still stopping, stopped, or waiting to be resumed. A figure
too old to count is shown as "not known now", with what it was and when; the limit shown is always the
one in the settings now. "As judged ... ago" is when the account was last written, which a change of settings
does too: it is not the age of a figure. It also says when:

- the settings file cannot be used, and why;
- the settings name a provider that nothing supports, or something that is not a setting;
- an account is still suspended although the guard is not on;
- the settings changed, by an edit of the file, and an account does not follow that yet;
- a suspension may need you: the reading it waits for has not come (as after a switch to another
  account), its reset time is not known yet, or it does not resume by itself. The line ends with the
  command to type. It is not shown while that command would be refused: a fresh reading is at a
  limit, or the settings cannot be used;
- a stopped session was last heard on another account, as after a switch of accounts. That says where it
  is, not that it works. The command to type is then shown at once, with the time from which it is not
  refused.

An account is shown as `claude/default` or `claude/` and 12 characters made from its id, never the id
itself.

| State | Meaning |
|---|---|
| NORMAL | below every limit, or no limit is set |
| WARNING | near a limit: `warning_margin` points or less below it (5) |
| DRAINING | nearer: `stop_new_agents_margin` points or less (2); no new work should start |
| PAUSED_USAGE | a limit was reached; some sessions are still stopping |
| WAITING_RESET | a limit was reached, no session is still stopping; waits for the reset to be confirmed |
| UNKNOWN | a limited window has no fresh reading, or the settings cannot be used: work goes on |
| DISABLED | the guard is off |

## Going on by hand

```
lipok.py usage-guard resume
lipok.py usage-guard resume claude/default
```

This ends a suspension at once, for when nothing else will. If a reset is still ahead or its time is not
known, and its limit is in force, it says so: the next reading at the limit suspends the account again.
With one suspended account it needs no name; with several it lists them and asks for one.

It is refused while a fresh reading is at or over a limit: raise the limit or turn the guard off instead.
After a switch of accounts neither is needed: the answer names the time from which the old account's last
reading is too old to count (`claude`: 15 minutes after it), and the command works then. It ends the
suspension for every session, so also for one that is still on the old account.

It lists the sessions that wait to be resumed and sends them no message. A live session's mod resumes
it within about 30 seconds; the task's watcher takes those still waiting 10 minutes after the end and
has the Manager tell them (`USAGE-RESUME`). Where neither runs, as with no live session, tell them
yourself to go on. A session whose lane you paused by hand is marked as such, and the guard does not
resume it, also once you resume the lane: the Manager's `RESUME` does that.

## All settings

```
lipok.py config show
lipok.py config set usage_guard.five_hour_limit 90
lipok.py config set usage_guard.weekly_limit 95
lipok.py config set usage_guard.warning_margin 1 usage_guard.stop_new_agents_margin 1
```

`show` prints each setting in force and whether it is set, the default, or not set. The settings and their
ranges are listed in [core.md](core.md#settings). `set` takes one or more pairs of a path and a value and
changes all of them or none. The value `none` (or `null`) removes a limit. `config set` never turns the
guard on by itself: only `config set usage_guard.enabled true` does, which is `usage-guard enable`.

The file is `~/.lipok/config.json`. Fields that Lipok does not know are kept when a command changes it, but
a path that is no setting is refused. A file that cannot be read is never overwritten: correct it, or
remove it, which leaves the guard off. A limit on a window that its provider does not have makes the
others of that provider unusable too; `config set` with its path and `none` removes it.

## What a command answers

Every command that changes something prints what changed for each account and which are still suspended,
then the settings now in force. The last line of a command that was done is the guard: `GUARD on`, `off`,
`unset` (nobody has turned it on or off) or `unusable`, with a few words where there is something to do
or to know. A command waits up to 10 seconds for each file that another one holds. An account whose files
were busy for longer is named as `NOT APPLIED YET`; for the settings file the answer is `REFUSED locked`.

| Exit | Meaning | Last line |
|---|---|---|
| 0 | done | `GUARD ...` |
| 1 | a file cannot be read or written, or the settings as a whole cannot be used; see below | `ERROR ...` |
| 2 | the command line is wrong | `USAGE ...` |
| 4 | refused, and nothing was changed | `REFUSED reason: ...` |

Exit 1 does not say that nothing was changed. When the settings were written, or the suspension had
ended, before the failure, the line says so and names what is in force, so the guard can be on after it;
`status` shows where things stand.

`status` answers 0 also when the settings cannot be used, and says so. `status --json` prints one line:
`ok`, `guard`, `config` (the file), `problem`, `settings` (null when they cannot be used), `unused`,
`unsupported`, `broken`, `not_read` (the limits not enforced for want of a reading) and `accounts`; the
fields are listed at `overview` and `_read_settings` in `skills/lipok/scripts/lipok_usage.py`. A
window's `used_percent` is null unless its reading is fresh; `last` is the newest reading, however old,
with its `measured_at`. An account's `reason` holds no figure, and its `judged_at` is not the time of
any. On an error it prints `ok: false` with `reason` and `detail`.
