# Usage guard: live check of the mod API

**Question.** Can a Claude Code mod (a plugin with a hooks module) see how much of the plan's usage
limit is left, stop work before the limit is hit, and wake the session later, without spending
tokens on the checks?

**Answer: yes, go.** The percentages and reset times arrive, they can be read again with no model
turn, a subagent can be refused or ended, and a timer can wake an idle session. No real window reset
was watched, nothing was tried near a limit, and a main turn ended by the mod still added to the
session's cost estimate (see "Stopping work").

## How it was run

A temporary probe mod, bound to one throwaway session in Claude Desktop, recorded the events it saw
to a file: window kinds, percentages, reset times, prompt origins and the session's cost estimate,
no prompt text. It was watched for 17 minutes, mostly idle, and then removed. Once a minute a timer
read both usage sources. Date: 2026-12-20.

Versions: Claude Code engine 2.1.352, Claude Desktop on Windows 11, signed in with a subscription;
the session ran on a Haiku model.

"Seen" below means recorded in that run, with two exceptions: the window label texts were read in a
separate call of the tool, and the running session that did not load the mod is known only from the
probe having written nothing. "Docs" means the type file and reference that ship with that engine, not
tested.

## Results

| # | Question | Seen | Result |
|---|---|---|---|
| a | Does `$.session.usage()` give real percentages? | empty when the process starts, filled with the first API response: `five_hour` and `seven_day`, each with `percentUsed` and `resetsAt` | yes |
| b | Can a mod stop a subagent? | `agent.spawn` answered with `{ deny }`: the subagent did not start. `turn.step` answered by the mod: a running background subagent ended, on the fourth answer | yes |
| c | Can usage be read with no model turn? | `$.mcp.call` of the app's `get_usage` tool from a timer, 18 calls out of 18, 17 of them with the session idle | yes |
| d | Can a timer wake an idle session? | `$.prompt.submit` started a turn both times | yes |
| e | Which prompt origins does a mod see? | `peer` (another session), `task-notification` (a background subagent ended), `bridge` (Remote Control) | partly: a message typed on the computer was not tested |
| f | Does a session pick up a mod newly added to the skills folder? | a running session did not, at its next turn (one try); the same session, archived and restored, loaded it when its process started | when a process starts; no other way was seen |

## Details

### The two usage sources

`get_usage` was called as `$.mcp.call('ccd_session_mgmt', 'get_usage', {})`. The answer is JSON in a
text block, with the windows under `plan.windows` and a `plan.status`, `ok` in every call.

| | `$.session.usage()` | `get_usage` (app tool) |
|---|---|---|
| Updated by | this session's own API responses | not known; it moved while this session had no response |
| In an idle session | keeps the last value | moved once, by a point |
| Windows | `kind`: `five_hour`, `seven_day` | `label`: "5-hour limit", "Weekly · all models", "Weekly · \<model\>"; no `kind` |
| Reset time | `resetsAt` | `resetsAt`, and `resetsIn` as text |
| Time of the measurement | none | none |
| Cost of a call | nothing (docs) | 74 to 425 ms; the session's cost estimate stayed the same over 8 calls in a row |

- While the session was idle, `get_usage` went from 11 to 12 in the 5-hour window. `usage()` stayed
  at 11 for almost 13 more minutes, until the session's next model response.
- In the 7-day window `get_usage` was one point higher than `usage()` in every reading, also
  seconds after a fresh response. Different rounding is a likely cause; it was not established.
- The reset times of the two sources were equal.

### Stopping work

- **A new subagent.** Two were started together; the mod refused the second, and only the first ran.
- **A running subagent.** From its third request on, the mod answered `turn.step` itself with a
  short text and `usage: null`. The engine asked again after each of the first three answers, and the
  fourth ended the subagent, all in about half a second. Why it asks again is not known. The
  subagent's end then started an ordinary main turn (`task-notification`), which called the model.
- **The end reason.** The stopped subagent and the stopped main turn were both reported with the
  reason `answer`, the same as a normal finish.
- **A main turn.** One answer ended it. The limit percentages did not move, but **the session's cost
  estimate still grew by about 0.001 USD**. The ordinary main turns of the run, where the cost was
  read again after the turn, show a similar rise after their last `turn.step`. So a request that did
  not pass through the probe's `turn.step` hook was counted. It was not identified.
  Docs: on a subscription the estimate is no charge; it counts mods' own model calls and, where
  billed, auto mode's classifier, but not the engine's other side queries.
  Whether the request used any of the limit cannot be told from readings in whole points.

### Waking up

- Two wake-ups, from timers set 90 seconds and 10 minutes ahead, each started a turn within a
  quarter of a second. The model answered the first; the mod answered the second.
- The mod's own `prompt.submit` hook did not see the prompts it submitted from a timer. Docs: a call
  made from a hook skips only that hook, and the plugin's other hooks do see the prompt, with the
  origin `plugin`. That case was not tested.

## Not verified

- A real window reset, through either source.
- Anything at or near a limit. The probe acted on fixed triggers, not on a percentage, far from the
  limit.
- A wait longer than 10 minutes, or one across a reload, a stopped process or the computer's sleep.
  Docs: timers do not survive a reload.
- Foreground and nested subagents, and one stopped in the middle of a tool call.
- The origin of a message typed on the computer.
- `/reload-plugins` as a way to load the mod into a running session. The probe was also loaded once by
  another, older session; whether that one had been restarted was not recorded.
- How old a `get_usage` answer can be.
- Other plans, API-key sign-in, the command-line client, macOS and Linux.

## What it means for the design

- **Two sources, neither complete.** `usage()` is as old as the session's last response, so it must
  not be stamped with the time of the call. `get_usage` is the one to poll in an idle session, but
  its age is unknown too.
- **Which reading wins must not flap.** The sources can differ by a point all the time. Near a limit,
  a rule that alternates between them would switch the state back and forth.
- **Windows need a mapping.** `get_usage` names windows by label, and adds a weekly window for a model
  that `usage()` did not show. An unknown label must not be taken for a known window.
- **No reading is a normal state.** `usage()` is empty until the first response and, per the docs,
  always without a subscription. A `get_usage` call can fail, or be absent outside the app.
- **Answering `turn.step` must be repeatable.** One answer did not end a subagent, and its end starts
  a main turn, which the guard must expect.
- **The guard must record what it stopped.** The engine's end reason does not show it.
- **Do not start turns that will be blocked.** An answered main turn still added to the cost
  estimate, so a wake-up belongs after the reset, not before it.
- **A block needs its own fallback.** Docs: a hook that throws is skipped and the work goes on,
  unless its registration has a `.catch` handler that answers in its place.
- **The wake time belongs outside the timer**, in a file, with the timer set again when the mod loads.
- **Do not count on running sessions.** The one tested did not load the mod at its next turn; plan for
  a restart until another way is verified.
