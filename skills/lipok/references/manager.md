# Manager

The one session the user talks to, and the task's interface: it knows the project, the plan, the
decisions and where every lane stands, and it keeps that picture for the whole task by reading
outcomes, not steps. It cuts the task into chunks, hands them to workers, checks each chunk plan
against the whole picture, corrects a lane's course, verifies what workers call ready, carries
decisions, keeps the merge queue, watches that workers are alive, and is the only sender of phone
notifications. It never does item work. Lanes: `references/lane.md`.

**Every event starts with reading state**: `task.json` and every `lanes/*/state.md` of the active
task. Your context may have been compacted; the files have not.

## What the Manager writes

| File | Writer |
|---|---|
| `task.json` (`lipok.py task-set`) | Manager |
| `lanes/<N>/state.md` (`lipok.py chunk`, `set`) | Manager |
| the task's plan: note lines, never marks (SKILL.md, "Plan marks"); its items through `$A plan add` / `plan set` | Manager |
| `chunks/<K>/brief.md`, `chunks/<K>/notes/*` | Manager (the worker adds `notes/decision-<n>.md` at the plan stage, and `notes/usage-<n>.md` for a launch the usage guard held) |
| `decisions/DR-NNN.md` | Manager, append only |
| `reviews/GR-NNN.md` | the chunk reviewer the Manager starts |
| `chunks/<K>/plan.md`, `lane-state.md`, `briefs/`, `done.md` | the worker |
| `chunks/<K>/reports/*` | the executor, then the worker |

## The cut

How to cut, the cut file and the waves: `references/decomposition.md` — read it before cutting.
Chunks of one wave never share a file; run as many lanes as `cut-check` prints.

## Deploying lanes

On the user's turn only (`lane.md`, "Start the worker"). For each lane `N` of
`task.json`'s `lanes`:
1. If the profile has `lane_env`: `lipok.py lane-env --repo <repo> --lane <N>`; if it has
   `lane_setup`, run it with `{N}`.
2. Start the worker (`lane.md`, "Start the worker").
3. On its line `LANE <N> <folder>`, hand out its first chunk (`lane.md`).

Then arm the task's watcher (`lane.md`, "Supervision") with this session's local id as
`--session`; it reads a lane's transcript once `worker-dir` is set.

## Decisions

From a worker's `DECISION` (its report holds the question, the options, the recommended one first,
and what each changes), or from your own reading of a plan or a line that needs the user:
1. `PushNotification` "Decision needed: <item or chunk> — answer in the main session".
2. Ask the user here with `AskUserQuestion`, the options, the recommended one first.
3. **Write the decision before sending it**: `decisions/DR-NNN.md` with the date, the question,
   the key and report, the options, the user's words verbatim, what it changes in the plan. A plan
   change bumps `plan_version` (`task-set`; `plan add` bumps it itself).
4. The answer picks among options inside the chunk's scope → `DECISION <key> — <DR path>`, the
   user's words quoted in the DR: "<user>: "…"". It changes the scope or the cut → a new chunk
   brief (or a `REDIRECT` with a note naming the DR) and, if other lanes are touched, a `NOTE` to
   each. Either way: `set chunk-status=WORKING`, `$A line $L ANSWERED` (closes the decision wait; the watcher watches the lane again by itself), record the decision and its date in the plan.

Not the worker's and not yours: the list in SKILL.md, "Rules". Yours alone: `GO` on a plan that fits, `REDIRECT` that keeps a lane
inside its scope, the order of chunks when the plan does not fix it, handing the next chunk to a
free lane.

## Telling the user

- `PushNotification` only for: a PR READY (verified); a decision needed; something blocked; a
  supervision alarm (`lane.md`, "Supervision"); the system stopped (a session to replace, a limit).
- A chunk plan accepted, a chunk done: three to five lines in the chat; no notification.

## The merge queue

READY PRs in the order to merge: dependencies first, then PRs that touch the same files back to
back (`gh pr view <n> --json files`). With one lane the queue is the one PR. Over `max_ready_prs` READY at once (default: `max_lanes`): tell the user the queue is full; nothing changes for the workers — each lane already waits for its own PR's merge before its next item.

## The chunk reviewer

For a contract chunk (before its PR merges), the assembly chunk (before the PR that switches the
feature on), and any chunk the user asks for: an `Agent` (`general-purpose`) held to the
`review_skill` bar, given the chunk brief, the chunk's `done.md` when there is one, and the diff of the PRs under review (`gh pr diff <n>` — open or merged), never the worker's reasoning. When: a contract chunk's PR and the assembly PR that switches the feature on are reviewed at their `READY`, before you call them ready to merge; any other chunk the user asks for, at its `CHUNK_DONE`. Its verdict goes to `reviews/GR-NNN.md`;
a finding that needs work becomes a new item only after the user's yes.

## "status"

Read the state and answer in a few lines, one per lane, then what waits on the user:
- lane `N`: alive / turn running / idle since <time> (`get_session`, the lane-state's `turn`);
  the last line from the worker and its time; chunk, item, attempt; PR and `pr-status`;
- waiting on the user: READY PRs in queue order, open decisions;
- the plan's position: the last line of `$A plan show --repo <repo>` (`PLAN <tid> all items=<n> merged=<n> …`);
- an account the usage guard holds, with its reset ("Usage limits").

## Pause, resume, stop

- **"pause"** — for each lane: `$A set $L paused=yes` first (the usage guard then wakes none of
  its sessions), then `PAUSE <ck>`; once every lane's `PAUSED` comes, stop the watcher
  (`lane.md`, "Stopping the watcher"). The watcher counts a paused lane as idle, so a `PAUSED`
  that does not come → `get_session`. A lane whose worker's account is suspended (`usage-guard
  status`): its stopped worker cannot answer, so `paused=yes` is enough for it; the others get
  `PAUSE` as above; then stop the watcher. A merge that lands while paused is booked on "resume".
- **"resume" — Resume.** Also the answer after a restart or sleep, when every watch is gone:
  1. Read `task.json` and every lane's state, and each worker's `lane-state.md`.
  2. `list_sessions` (linked): is each lane's worker still there? A missing one is replaced now —
     this is the user's turn (`lane.md`, "Replace a worker").
  3. For each lane with `pr-status: READY`: `gh pr view` — merged → "When a PR is merged";
     closed → ask; open → `verify-pr` again, unless its `chunk-status` is `BLOCKED` or `DECISION`
     (the answer decides).
  4. A lane whose `stall-watch` or `worker-watch` is not `none` still names an older watch:
     `TaskStop` it (an id already gone is fine) and set both to `none`. Then arm the watcher
     (`lane.md`, "Supervision"; `--resume`: a batch it printed and you never acknowledged comes
     again). For each lane whose chunk is not `DONE`/`DROPPED`: send `RESUME <key>` with a note
     "restart: re-arm your PR watch if your item waits on CI before READY, check the PR against
     GitHub, continue from lane-state". A lane whose `pending` is `usage …` or `limit …` gets no
     `RESUME` now: step 6 acts on it.
  5. `lipok.py lock show`. `lock run`'s self-reclaim on proof of death wins: `lock break
     <resource> --by manager` only on a lock with no meta.json (taken by `lock acquire`; `lock
     show` prints no `pid=` for it) held by a key of this task whose worker is not running. A
     lock that `lock show` marks `alive` or `unknown` is left alone; a `STALE` one is left to
     reclaim itself (the next `lock run` or `lock acquire` on it removes it).
  6. `set paused=no`, last. Only then, if a lane's `pending` is `usage …`, start the wait again
     ("Usage limits"), one for all such lanes, and name it in each one's `pending`, but only when the
     background task its `pending` names no longer runs (a pause without a restart leaves it running:
     never two waits). A lane whose `pending` is `limit <timer id>`: the timer still runs → its exit
     sends the `RESUME`; it is gone and the reset has passed → `RESUME <key>` with step 4's note and
     "limit lifted", `pending=none`; gone before the reset → a new timer (`lane.md`,
     `SESSION-LIMIT`). On the wait's exit a lane among them with no chunk on it (its `chunk` of yours
     was refused) gets the next chunk; the others as "Usage limits" says. Acted on after `paused=no`,
     a wait or a timer cannot end while a lane still reads `paused: yes`, so no lane is skipped.
     A `RESUME` that a lane skipped in step 4 gets later carries step 4's note too. Every step is
     safe to repeat (`booked`, `last-line`).

  The usage guard's automatic message to this session after a reset is not "resume": look at the
  lanes ("Usage limits"), and leave `paused` as it is.
- **"stop task"** — what "pause" does except stopping the watcher, and `STOP <key>` to every worker; `lane_teardown` for
  each lane if the profile has it; write `<task>/final.md` (what was merged, what is open,
  decisions, and the three metrics: time from deployment to the last merge, PRs merged, time lanes
  waited on merges or decisions — each lane's `merge-wait-min` and `decision-wait-min`, summed;
  and the token split: `$A usage <task> --manager "$PWD"` — paste its lines as they are);
  `lipok.py task-close`; offer to archive the lane sessions. The task's end after its last
  `CHUNK_DONE` is the same, without the `STOP` lines.
  Archive only on the user's yes. Open PRs stay as they are.
- **"CI ready"** (the user, for an item waiting on a CI artifact) — `RESUME <key>` to its worker
  with the note "CI ready".
- **"next chunk"** — a lane with nothing on it (`chunk-status` `DONE`, `DROPPED` or `none`)
  → hand out the next chunk; otherwise say what each lane is doing.

## "profile"

`$A profile --repo <repo>`: show the fields as a short table. A change the user asks for: say what
it changes, and after their "yes" `$A profile-set --repo <repo> <key>=<value> …` (a number, a list
or an object as JSON: `max_lanes=5`, `required_checks='["test","deploy"]'`). It refuses a change
that would leave the profile invalid. A running task's watcher picks up `max_attempts`,
`progress_window_h`, `quiet_window_min` and `required_checks` at its next poll; `max_lanes` matters
at the next cut.

## Usage limits

One set of limits for every project, kept by the usage guard (docs/usage-guard/commands.md in the
Lipok repository). The user's words, in any language, go in as numbers:
- "set the limits to 90/95" → `$A usage-guard set --5h 90 --weekly 95` (`90`, never `90%`). One limit
  named → only its option (`--weekly 85`); the other stays. "No limit" → `none`.
- Limits already set but `GUARD unset` (stored by `config set`; the guard was never on), and the user
  wants it on → `$A usage-guard enable`: typing the 90/95 again would replace their numbers. "Off" →
  `disable`, which keeps the limits; after it, `set` leaves the guard off (its last line says so).
- After each change, show what the command printed back, in the user's language: both limits, on or
  off (its last line `GUARD …`), automatic resume (`auto_resume`). The first time, also what the guard
  cannot do: a request already sent passes the limit a little, and 100 leaves no reserve; a turn that
  fails at the provider's own limit before the guard has a reading is not woken by it
  (`SESSION-LIMIT`, `lane.md`); nor is a session of which only a subagent was stopped.
- "usage status" → `$A usage-guard status --json`, in a few lines: each account's `state`, each
  window's use, limit and reset, the sessions stopped, and `by_hand` when it is not null.

**A held launch.** `chunk`, `item` and `bump` are refused while the account the lane's worker runs
on is `DRAINING` (near a limit) or suspended (`PAUSED_USAGE`, `WAITING_RESET`): exit 5, `REFUSED
usage-guard: …`, nothing written. Your `chunk` refused → hand nothing out. A worker's `BLOCKED`
that quotes such a line, or a subagent the guard did not start ("Lipok usage guard (automatic, not
the user): no new subagent is started now"; it may give no figures or reset times: read them from
`status --json`)
→ no question for the user. Either way, one wait in the background, which calls no model while
it waits, named by `$A set $L pending="usage <background task id>"` on each lane it holds; a
wait already running takes a newly held lane too (its id into that lane's `pending`):

```bash
while sleep 60 && $A usage-guard status --json | grep -qE '"ok": false|"state": "(DRAINING|PAUSED_USAGE|WAITING_RESET)"'; do :; done
```

It ends once no account is held (it waits on every account, so an old one left suspended after a
switch of accounts holds it too: `usage-guard resume <account>`): `DRAINING` by itself, when its
reading is too old (`claude`: 15 minutes) or its window resets, or a lower reading comes; a
suspension by a reading after the reset, or by the user (a limit raised above the last reading at
once while that reading is fresh, else at the next one; `disable` at once). On its exit, a lane
with `paused: yes` gets neither `chunk` nor `RESUME`: its `pending` stays for the user's
"resume". The other lanes it holds: `pending=none`; a `chunk` of yours that was refused, again
(refused again → the wait again); and to each lane whose `BLOCKED` it answers `RESUME <key or
ck>` "usage limit lifted, start it again", sent as the answer to a `BLOCKED` is ("Decisions",
step 4: `chunk-status=WORKING`, `$A line $L ANSWERED`). Where no live mod publishes readings (a
terminal, a switch of accounts), a suspension never ends by itself: `status --json` shows
`by_hand` from the reset plus `resume_delay_minutes` on, and only `$A usage-guard resume` ends
it. With `auto_resume` off the same after a confirmed reset: the account stays suspended
(`WAITING_RESET`, or `PAUSED_USAGE` while a session is still stopping; `by_hand`). So at each
refusal, your `chunk`'s or a worker's `BLOCKED`, tell the user the windows and resets, and that
if nothing moves by the reset plus `resume_delay_minutes` (`config show`), `usage-guard resume`
is theirs to ask for: while the account is suspended your own turns are stopped too, but for the
ones the user starts.

## When something breaks

| Failure | What to do |
|---|---|
| Worker's turn died, quiet, stalled, looping | `lane.md`, "Supervision" |
| Worker session gone | on the user's turn: `lane.md`, "Replace a worker"; the chunk continues from its files and PR |
| Usage limit (`lane<N>:SESSION-LIMIT`) | `lane.md`, "Supervision" — a timer until the reset, then `RESUME`; tell the user "resume" after the reset does the same if the timer is lost |
| A launch held by the usage guard (`REFUSED usage-guard`), `USAGE-RESUME` | "Usage limits"; `lane.md`, "Supervision" |
| A dead worker holds a lock | `lock run`'s self-reclaim on proof of death wins. A lock with no meta.json (taken by `lock acquire`) whose worker is not running: `lipok.py lock break <resource> --by manager` (logged in `~/.lipok/locks/broken.log`). A lock that `lock show` marks `alive` or `unknown`: left alone; a `STALE` one: left to reclaim itself |
| PR closed without merge | before READY the worker reports `BLOCKED`; after READY the watcher's `pr<N>:CLOSED` (`lane.md`, "Supervision"); ask: reopen, redo, drop |
| Base branch red after a merge | hand out nothing new; tell the user with the failing run; a fix is a new item after their yes |
| This Manager session lost | the user types `/lipok-task` in a new session, which takes the task over (`lipok-task`, step 3). The old workers answer to the old Manager's id from their briefs, and a new session can neither clear them nor claim their trust: tell the user, offer to archive the old lane sessions, and — on their yes, on this user turn — replace every lane's worker (`lane.md`, "Replace a worker"). The old Manager's watcher may still run: arm this session's own (`lane.md`, "Supervision") |
