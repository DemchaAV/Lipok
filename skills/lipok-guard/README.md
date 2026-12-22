# lipok-guard

A Claude Code mod that keeps the sessions Lipok runs under the usage limits you set. When the plan's
usage reaches a limit it stops their requests, and when the limit has reset it wakes them again.
Sessions that Lipok does not run are never stopped.

The limits and every decision belong to the usage guard's core, `lipok_usage.py`
([docs/usage-guard/core.md](../../docs/usage-guard/core.md)). With no limits set, the mod stops nothing.
Lipok's installer copies this folder beside `lipok` and `lipok-task` (README, "Install"); a session that is
already open loads it after a restart or `/reload-plugins`.

> **Tried live once**, in a Manager's session in the desktop app on Windows. The tests run it in an imitation
> of Claude Code. [What was seen](#what-was-seen-live) is listed at the end; the rest is *unverified*.

## What it does

| When | What happens in a Lipok session |
|---|---|
| always | after an answer of the model, the same figures at most once a minute, and every 4 minutes while idle, it tells the core how much is spent |
| close to a limit (`DRAINING`) | no new subagent starts; work under way goes on |
| at a limit | the next request of the session, and of each running subagent, is not sent: the mod answers it with a short text that says why, and when the limit resets if that is known. Nor is the conversation compacted, which is a request too, unless you type `/compact` in the Manager's session |
| after the reset | the session gets one automatic message and goes on |
| it cannot act | a status line says so, and why (the desktop app may cut the reason off). What it does not know to be at a limit goes on |

What you or others send to a stopped session is kept in its conversation, so nothing has to be sent
again.

## Who passes at a limit

Only you, and only in the **Manager's** session: a turn that you start while the account is suspended
goes through, with all its steps, but it starts no subagents. It does use up your plan. Everything else
is stopped: a turn that was already running when the limit was reached, also one of yours, messages of
other sessions, notices, scheduled prompts, and every turn in a worker's session.

Claude Code says where a prompt came from when it is submitted, but not when its turn starts. The mod
matches the two by the text, also for a prompt that waited behind a running turn. A slash command or an image
sent while nothing ran is also known by the moment its turn starts. In doubt the turn does not pass: when
another sender's prompt has the same text, when yours was changed on the way or joined with others into one
turn, or when an image or a slash command waited. Then send it again.

Such a turn of yours is not the session's own work: a Manager that was stopped before it is still woken when the
limit has reset, to go on with that.

The origins that count as yours are `composer` (typed: seen in the desktop app, *unverified* in the terminal),
`bridge` (a phone or the web, *unverified* at a limit) and `sdk` (a program that hosts the session). The first
prompt of a session that another session starts is `sdk` too. *Unverified:* the origin of prompts that the
desktop app sends by itself: that a session finished a turn, that a check failed, that a limit has reset. An
`sdk` prompt that opens with a tag, as `<system-reminder>`, or with the app's sentence after a reset does not
count as yours. An automatic prompt of another form would pass.

## How a session wakes

1. The core ends the suspension once a reading confirms the reset, by default no sooner than 5 minutes
   after it. An idle session asks the app every 4 minutes.
2. Every session looks at the core's file each 30 seconds. One that is waiting asks the core for its message and
   submits it to itself. No session sends anything to another.
3. If many wake at once, those that find the files locked try again within half a minute.

All sessions ask under one name, `lipok-guard`. The core gives the right to resume to one name at a time,
and marks each session by itself, so with one name nobody waits for anybody and no session is woken twice.

The message says that it is automatic and not from you. A worker is told to make its tree safe and go on, a
Manager to look at its lanes; a paused task or lane stays paused.

**If you stopped the last turn** (Stop, Esc), the session is not woken: Claude Code takes no prompt from a
mod then. A status line tells you to write to the session, and its message stays unused. This is remembered
over a reload or a restart. It ends when you write, or when the model answers a later turn (that Claude Code
then takes a mod's prompt again is *unverified*). A Stop from another session or from the app counts the same,
and so does a turn that another plugin ended or that ended at a refused permission, which may look the same to
the mod. A message you send in place of the running turn is no such stop: your new turn lifts it. A Stop
pressed while no turn runs is not seen; if Claude Code then refuses the message, the status line says so.

## The command

`/lipok-usage` shows the state, the percentage and reset time of each window, whether this session is
stopped, and where the last prompt came from. It only reads files, so it works while everything is stopped
and costs nothing. In a session that is not Lipok's it shows the same and says that the guard never stops it.

## What it reads and runs

- `~/.lipok` (or `LIPOK_HOME`): the session's own record in `sessions/`, and the account's `gate.json` and
  `state.json`. It writes nothing there itself.
- `python -I <lipok>/scripts/lipok.py usage-guard publish | stopped | claim | take`, from the `lipok` folder
  beside this one.
- Claude Code's own usage figures, and the desktop app's `get_usage` tool. No request to a model, no network
  of its own.
- Claude Code's store for mods holds, for a session, a stop that the core has not heard of yet, the account it
  stopped on, that its last turn was stopped, and that its message was asked for and has not arrived.
- The account's id goes to `publish` on its standard input and nowhere else. Files hold only a hash of it.

## What is not covered

- **Requests already sent** are not called back, so a limit can be passed by a little.
- **Claude Code's own side requests.** After a main turn that the mod answered, the cost estimate still grew
  by about 0.001 USD ([spike.md](../../docs/usage-guard/spike.md)). Do not set a limit at 100.
- **Close to a limit that is never reached**, a session whose subagent was refused may end its turn. It did
  not stop because of a limit, so nothing wakes it.
- **Only a subagent was stopped.** A session counts as stopped once a request of its main conversation was not
  sent. If only a subagent's was, or a new subagent was refused in a turn of yours that passed, and nothing else
  came to the session until the reset, nothing wakes it.
- **Claude's own limit.** A turn that fails there, before the guard has seen a reading, was not stopped by the
  guard, so that alone wakes nothing.
- **A lost message.** If the command that hands out the message is cut off, or the process ends right after it,
  the message is not sent a second time. The status line asks you to write to the session.
- **Sessions with no running process** wake when their process starts again.
- **Where the app's `get_usage` is missing**, as in a terminal, an idle session learns nothing new. If no other
  session does, the suspension stays until you end it: `lipok.py usage-guard resume`
  ([commands.md](../../docs/usage-guard/commands.md)).
- **Where mods do not load** nothing is stopped: desktop sessions over WSL or SSH, `--bare`, `--safe-mode`,
  hooks switched off, old versions of Claude Code.
- **A switch of accounts.** Nobody may read the first account any more, so its sessions wait until you end its
  suspension with that command. Then they wake, unless the account they are on now is suspended.
- **A Stop within about 2 seconds**, before any output. The desktop app dropped the prompt and went on in a new
  conversation. Nothing woke the session after that; why is not known.
- **A reload of the mod** in the middle of a turn of yours that was let through: the rest of that turn is
  stopped.

## What was seen live

In a Manager's session in the desktop app on Windows, with a limit that was made up and later raised:

- A running turn was stopped at its next step.
- After the limit was raised, a stopped session got one message, and no second one.
- During the suspension a typed message was answered, a message of another session was not, and `/lipok-usage`
  showed the state without a request to a model.
- After a Stop in the middle of an answer no message came in the 70 seconds watched, and the status line was
  shown. The app cut it at about 40 characters. Its text was changed after that, to begin with what you have to
  do; the new text has not been seen live.
- At a real 5-hour reset the readings went over to the new window. No suspension has ended by a real reset yet.

*Unverified:* a turn cut in the middle that is then woken, a phone at a limit, prompts the app sends by
itself, a worker's session, subagents at or close to a limit, `/compact`, a reload of the mod or a restart,
a switch of accounts, a `claude` started inside a session, the terminal, a Stop with no turn running, how
old an answer of `get_usage` is, and whether it names a reset time right after a reset (a window without one
is not used).
