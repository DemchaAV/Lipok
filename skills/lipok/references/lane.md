# Lane — the Manager's side

The Manager's work on each lane, at the level of **chunks**: start the worker, hand it a chunk,
check its plan, verify what it calls ready, carry decisions, watch that it is alive and moving.
The items inside the chunk are the worker's (`references/worker.md`).

## Names

Start every Bash call that needs them with

```bash
SK="$HOME/.claude/skills/lipok/scripts"; A="$(command -v python || command -v python3) -I $SK/lipok.py"; W="$(command -v python || command -v python3) -I $SK/lipok_watch.py"; L=<task>/lanes/<N>/state.md
```

- `<task>` — the task folder (`$A task-active --repo <repo>`); `<tid>` its id; `<N>` the lane;
  `<ck>`, `<key>` — SKILL.md, "Keys".
- `$L` — **your** lane state, chunk level: `worker`, `worker-dir`, `branch-name`, `chunk`,
  `chunk-key`, `chunk-status` (SKILL.md, "Statuses"), `lane-state` (the worker's file), `pr`, `pr-status`, `booked`,
  `worker-watch` and `stall-watch` (`none`; an older lane may still name a watch: `manager.md`,
  "Resume"), `pending`, `last-line`
  (any line from the worker), `progress-line` (the last `PLAN`, `READY`, `MERGED` or
  `CHUNK_DONE` — what the stall rule measures), `loop-ack` (`<item key>` whose loop the user let go on), `death-turn` (the item key
  of the last dead turn), `paused`, `wait-since` / `wait-kind` (`merge` from `VERIFY OK` to the
  merge, `decision` from a `DECISION`/`BLOCKED` to your answer), `merge-wait-min`,
  `decision-wait-min` (the minutes the lane has waited, summed — the task's metrics). Write it
  only with `$A chunk`, `$A line`, `$A verify-pr --lane`, `$A merge`, `$A book` and `$A set`, with `--expect`
  where another event could have moved the field. Never stamp `last-line` or `progress-line` by
  hand: `$A line` does it — a forgotten stamp raises a false `STALL QUIET` (the watcher's `STALL-QUIET`).
- The worker's `lane-state.md` is **its** file: you read fields from it (`$A get`), never write it.
- **Timer** — a background `sleep <seconds>` (`run_in_background`) whose exit wakes you.

## What you read — and what you don't

| Read | Don't |
|---|---|
| chunk brief and `done.md`; the chunk `plan.md` once per `PLAN`; a report's `<note_field>` line; one line of `verify-pr`; the last line of a watch; the report's `DECISION:` block | diffs, CI logs, whole reports (unless a line raises a doubt or the item is `DECISION`/`BLOCKED`), the worker's transcript |

## Lines to the worker

A note goes into `<task>/chunks/<K>/notes/<name>.md`, and the line points at it.

| Type | When | Path |
|---|---|---|
| `CHUNK <ck>` | a new chunk (preceded by "Use the `lipok` skill, role worker.") | the chunk brief |
| `GO <ck>` | the plan fits the whole picture | — |
| `REDIRECT <key or ck>` | the plan or an item goes the wrong way; a `VERIFY FAIL` | a note: what is wrong against the whole picture, how it should go |
| `NOTE <key or ck>` | a fact from another lane or from the user that touches this chunk | a note |
| `DECISION <key>` | the user's answer inside the chunk's scope | the DR |
| `MERGED <key>` | its PR is booked ("When a PR is merged"); the worker watches no PR after READY | — |
| `SYNC <key>` | the base moved under its open PR and the files overlap (another lane's merge) | — |
| `PING <key>` | quiet or stalled: one line `ALIVE`, please | — |
| `PAUSE`, `RESUME`, `STOP` | the user said so; after a dead turn (`RESUME`) | a note for `RESUME` |

## Start the worker (deployment only — on a turn the user began)

The app refuses to start a session on a turn an automated event began, so workers are started
when the task is deployed and kept for the whole task. A worker missing later can only be
replaced on the user's turn: propose a card and send a `PushNotification`.

`start_session` with:
- `initiation: "user_asked"`, `context: "fresh"`, `use_worktree: true`,
  `source_branch: <base_branch>`;
- `branch_name: lipok-<tid>-l<N>` (a replacement: `lipok-<tid>-l<N>-r<k>`) — the worktree
  folder becomes `<branch_name>-<6 hex>`, known only after the worker's first turn;
- `cwd` only when the project is not this session's folder: Windows form; the app may show a
  **Trust repository** button the user must click;
- `name` = the branch name, `title: "<task title> — lane <N>"`;
- `prompt`: "You are the worker of lane <N> of Lipok task <tid> (project <repo>). Use the
  `lipok` skill, role worker. The Manager is `<Manager local id>`. First turn: send the Manager
  the line `LANE <N> <folder>`, where folder is `(pwd -W 2>/dev/null || pwd) | sed 's/[^A-Za-z0-9]/-/g'` (check that
  `~/.claude/projects/<folder>` exists), and end the turn. Chunks then arrive as messages
  `CHUNK <key> — <brief path>`.";
- `background`: the task's goal in two sentences and the decisions it rests on, with dates.

Do not pass a permission mode: the worker inherits yours, and sessions in one mode get each
other's messages without approval. Then `$A set $L worker=<id> branch-name=<branch_name>`; on
`LANE <N> <folder>`, check `ls -d ~/.claude/projects/<folder>` and `$A set $L worker-dir=<folder>`.
Both set, lipok.py registers the worker's session (`task-set manager=` registered yours;
`task-close` ends them).

## Hand out a chunk

1. **Pick it** from the task's cut (`<task>/decomposition/cut.md`) as `decomposition.md`, "Handing out by waves", says. A chunk is handed out when `<task>/chunks/<K>/brief.md` exists, and `DONE` when `<task>/chunks/<K>/done.md` exists. `paused: yes` — hand nothing out.
2. `$A chunk $L --chunk K<n>` → `BRIEF`, `PLAN`, `LANE-STATE`, `CHUNK-KEY`; exit 5
   (`REFUSED usage-guard: …`) → `manager.md`, "Usage limits".
3. **The dashboard**: rebuild it if the profile has one. The plan's marks are not yours
   (SKILL.md, "Plan marks"); the chunk's items turn `[~]` at the worker's first `item`.
4. **The brief** to `BRIEF` (a quoted heredoc):

   ```text
   Use the `lipok` skill, role worker.
   CHUNK: <ck>
   TITLE: <what the chunk delivers, one line>
   ITEMS:
   <the plan lines, verbatim, one per line>
   AREA: <the cut's AREA for this chunk, verbatim>
   CONTRACTS: <ids and paths it reads; or none>
   LANE-STATE: <LANE-STATE path>
   MANAGER: <your local id>
   PROFILE: <project.json, absolute>   RULES: <rules_file or none>
   ITEM PROFILE: <path or none>        ENV: <task>/lanes/<N>/env (or none)
   PLAN: <the task's plan> — read: <the sections that hold these items>
   MEMORY: <memory_file or none>
   REPO: <owner/repo>   BASE: <base_branch>   MAIN CHECKOUT: <main_checkout>
   PREVIOUS PR: #<n> (or none)
   KNOWN: <decisions with dates; facts from other chunks; what the plan records>
   DONE WHEN: <the chunk's acceptance, from the plan>
   ```

   The brief is the worker's authority for the chunk.
5. **A fresh context for a later chunk** (not for the first: the session is new). Optional: the
   worker keeps its state in files and its items run in fresh executors. To clear it anyway,
   `clear_session`; the watcher follows the newest transcript in the worker's folder, so nothing
   is stopped first. A reply "classifier gave no verdict … a hook
   changed this call's input" is not a refusal: repeat the call once with exactly the quoted input,
   alone in that response. Refused after that — go on without the clear and add to the brief, before `CHUNK:`, "The previous chunk
   is closed; work only on this one."
6. **Send** "Use the `lipok` skill, role worker. CHUNK <ck> — <brief path>" (`$A chunk` has
   already stamped `last-line` and `progress-line`).
7. **The watcher** ("Supervision" below) watches every lane already; if in doubt, arm it as
   there — it starts nothing while one runs (while acting on a `WATCH <seq>`, that arm is the
   re-arm with `--resume --ack <seq>`).

## When the worker sends a line

Every line, first: `$A line $L <TYPE> <key or ck>`. It stamps `last-line` (and `progress-line` for
a `PLAN`, `READY`, `MERGED` or `CHUNK_DONE`), clears `death-turn`, opens the decision wait on a
`DECISION` or `BLOCKED`, and does the late check. `LATE …` (exit 4) — the line is already in
`<task>/lanes/<N>/events.log`; do nothing else with it. The late check it does:
- a chunk line (`PLAN`, `CHUNK_DONE`, a `DECISION` or `BLOCKED` with a chunk key): its key must be
  `chunk-key`;
- `MERGED`: its chunk must be `chunk-key` only — the worker moves to the next item in the same turn, so the lane-state's `key` has already changed; `$A book` then confirms the merge on GitHub;
- any other item line (`READY`, `DECISION`, `BLOCKED`, `ALIVE`, or a `PAUSED` with an item key): its key must be the
  lane-state's `key`.

- **`LANE <N> <folder>`** — "Start the worker".
- **`PLAN <ck> — <plan.md>`** — `$A set $L chunk-status=PLAN`; read the plan once. Check it against the whole picture: the other
  chunks' areas and plans, the contracts, the DRs, the task's acceptance, what the plan records.
  - It fits → `GO <ck>`; `$A set $L chunk-status=WORKING`; tell the user in two or three lines
    what the chunk will do, in what order.
  - It goes the wrong way and the fix stays inside the chunk's scope → a note, `REDIRECT <ck> —
    <note>`. It needs a change of scope, a contract or the cut → `manager.md`, "Decisions".
- **`READY <key> — <report>`** — `$A verify-pr <n> --repo <repo> --report <report> --area
  "<the brief's AREA>" --lane $L` (it sets `pr`, `pr-status` and the merge wait itself; a `FAIL`
  sets `pr-status=REDIRECTED`). `mergeability unknown` means GitHub is still computing it: run
  `verify-pr` again in a minute.
  - `VERIFY OK` → under the item in the task's plan, a note line `#<n> OPEN \`<sha>\` — <the
    report's <note_field> line>`; read that line against the whole picture (a
    name another chunk expects, a contract, a DR) and send `NOTE`/`REDIRECT` where it clashes (a `REDIRECT` puts the worker back on the PR: it
    carries the item key, and also `$A set $L pr-status=REDIRECTED`);
    the merge queue (`manager.md`); chat: the `<note_field>` line and the PR link;
    `PushNotification` "PR #<n> ready to merge: <one line>; CI green". The project's rules
    (SKILL.md) let you merge → "When the Manager merges", in the queue's order.
  - `VERIFY FAIL` → a note with every failing point; `REDIRECT <key> — <note>`. Never "ready to
    merge" on a `FAIL`. A `required check not registered` point is CI that never started (the
    worker's watch says `CI-MISSING`): the note says so, not "fix the code". A point naming
    `BLOCKED` or `DECISION` (the lane guard) is no `REDIRECT`: act on that line (the worker's, or
    the watcher's `UNSEEN-*`).
- **`MERGED <key> — <report>`**, the watcher's `pr<N>:MERGED` or the user's "merged" — "When a
  PR is merged".
- **`DECISION <key> — <report>`** — read the report's `DECISION:` block (a chunk-level
  `DECISION <ck> — <note>` from the plan stage: the note holds it); `$A set $L
  chunk-status=DECISION`; `manager.md`, "Decisions".
- **`BLOCKED <key> — <report>`** — read the report's user block (or the chunk note); `$A set $L chunk-status=BLOCKED`. One held by the usage guard (it quotes `REFUSED usage-guard`, or a subagent the guard did not start) → `manager.md`, "Usage limits", and nothing more here. Otherwise post it; `PushNotification` "Blocked: <item>"; ask the user. **The answer** goes back the way a decision does (`manager.md`, "Decisions", steps 3–4; a DR only when it decides something), as `RESUME <key> — <note with the answer>` (or `DECISION <key> — <DR>`). The answer is to drop it: for an item, `REDIRECT <key> — <note: drop this item, mark it dropped in plan.md, go on with the next>`; for the chunk, `STOP <ck>` and `$A set $L chunk-status=DROPPED`, and each of its items no later chunk will take, open sub-items first, deepest first: `$A plan set --repo <repo> <id> dropped` (an item another live item depends on is refused: re-plan that one first) (`$A plan show --repo <repo> --chunk K<n>` lists the chunk's items and sub-items).
  A `BLOCKED` after READY (`pr-status: READY`, or `REDIRECTED` by a lane-guard point): before the line, the worker wrote
  `status=BLOCKED` into its lane-state and `STATUS: BLOCKED` into the report, with the same key —
  so a line that never arrives still reaches you as the watcher's `UNSEEN-BLOCKED`. The PR stays
  open; do not call it ready to merge until the answer. Every answer that keeps the PR also sets
  `$A set $L pr-status=REDIRECTED`: the PR comes back as `READY`, also when the answer leaves it
  as it was; verify it only on that line. Meanwhile the stall rule applies again (and the worker's own PR watch, when the
  answer puts it back on the PR). The watcher
  takes `REDIRECTED` as an answer to the next `READY` of that PR, so a lost second `READY` shows
  only as `SESSION-QUIET` (the lane's `STALL-QUIET` may have been sent already and stand, or come
  later), and the `RESUME` in that row recovers it.
- **`PAUSED`** — one chat line with what it stopped.
- **`ALIVE <key> — <text>`** — the answer to `PING`: "Supervision".
- **`CHUNK_DONE <ck> — <done.md>`** — read `done.md`; `$A set $L chunk-status=DONE` (the
  watcher keeps the lane, but reports no session event and no stall for a done chunk). `$A line`
  merged in the plan each brief item whose sub-items are all merged or dropped; a `STATE
  item.merged: <id> stays …` line names one that is not, and its end, `UNMERGED in the plan: …`,
  lists them: act on each. Sub-items open → once they are finished
  (one the user drops: `$A plan set --repo <repo> <sub> dropped`), `$A line $L CHUNK_DONE <ck>`
  again, before the lane's next `chunk`; no merged sub-item with a PR → ask the user: drop it or
  hand it out again. Tell the user in three to five lines (what was done, PRs, decisions, `P1:` found);
  a chunk the user asked to review: the chunk reviewer (`manager.md`; contract and assembly PRs were reviewed at their `READY`); then the next chunk, or the task's end.

## When the Manager merges

Only a READY PR, and never with `gh pr merge` by hand:

```bash
$A merge <n> --repo <repo> --report <report> --lane $L --sha <the full sha VERIFY OK printed> --area "<the brief's AREA>"
```

It runs `verify-pr --lane`'s checks again, checks the head is still `<sha>`, merges with
`--squash --match-head-commit <sha>` and books.

- Last line `BOOKED <pr> <sha> <date>` (after `MERGE OK <pr> <sha>`, or alone for a PR merged
  already) → "When a PR is merged", from step 2. `ALREADY BOOKED` → nothing more.
- `MERGE REFUSED <pr>: <reasons>` (exit 4) — nothing merged. `… not #<pr> READY` → nothing more.
  `… merged but not booked …` → `$A book` it once `$L` no longer holds the other PR. `pr-status`
  now `REDIRECTED` (a check failed) → as a `VERIFY FAIL`. Still `READY` (a stale `--sha`, or GitHub refused the merge) → `verify-pr …
  --lane $L` again (no new note or notification) and merge with the sha it prints; refused again → tell the user.
- `MERGE OK`, then `NOT MERGED <pr> <state>` (exit 4) — GitHub has not finished the merge (a merge
  queue): book it on the watcher's `pr<N>:MERGED`.

## When a PR is merged

On the watcher's `pr<N>:MERGED`, the worker's `MERGED` line (a merge its own PR watch saw before
READY), or the user's "merged". The lane is the one that sent the line, or whose `$L` or lane-state names `pr` `<N>`.

1. `$A book $L <n> --repo <repo>` — it confirms the merge on GitHub and books it in `$L` (`booked`,
   `pr=none`, `pr-status=none`, the merge wait). The line reads `BOOKED <pr> <sha> <date>`;
   `booked` lists every PR booked on the lane. `ALREADY BOOKED` → stop. `NOT MERGED` → the line
   was wrong; check GitHub, tell the user, stop. `REFUSED the lane holds PR #<m>` (exit 4): `$L`
   names another PR.
2. Plan: the PR's note line under the item (a new one if it has none) becomes `#<n> MERGED <date> \`<merge
   sha>\`` from the `BOOKED` line.
3. Memory: the `memory_file` and its line in `MEMORY.md` beside it.
4. Dashboard: rebuild and send; one chat line "#<n> merged".
5. The worker: when the merge did not come as its own `MERGED` line and its lane-state's `pr` is
   `<n>`, send `MERGED <key>` (the lane-state's `key`, which is then that PR's item) — after READY
   it watches nothing and waits for this line. It records the merge and answers `MERGED <key> —
   <report>`: stamp it with `$A line` (its `progress-line` restarts the stall rule's clock); `$A
   book` then says `ALREADY BOOKED`. If the worker is gone (after a restart), `RESUME <key>` with
   a note "#<n> merged".
6. Other lanes with an open PR whose files overlap this one's (`gh pr view <m> --json files`) →
   `SYNC <their key>` to each; on a lane whose `pr-status` is `READY`, also `$A set $L
   pr-status=REDIRECTED` (the worker is on its PR again; it comes back as `READY`).

## Supervision

Nothing the worker does inside a chunk reaches you except its lines, so you watch that it is alive
and moving, and, after READY, its PR. **One watcher** for the task, over every lane (SKILL.md,
"Watches and background runs"), armed with `run_in_background` on every (re)start of yours:

```bash
$W arm --repo <repo> --task <tid> --session <your local id>                        # arm
$W arm --repo <repo> --task <tid> --session <your local id> --resume --ack <seq>   # after acting on WATCH <seq>
```

`arm` starts nothing while a live watcher of the task runs (`WATCH RUNNING`, below), so arming
again is safe. It watches every
`lanes/<N>` of the task, a lane added later included (`--lanes 1,2` only to watch fewer). Per lane
it reads the worker's transcript and its subagents' (an executor at work is not quiet), both lane
states, the item report and `done.md`, the lane's locks and hub jobs; on GitHub, in one call per
read, every PR a lane's `pr` names that `booked` does not list. A change to the profile's
`quiet_window_min`, `progress_window_h`, `max_attempts` or `required_checks` counts from the next
poll.

It ends on the first poll that finds something to act on, with one line,
`WATCH <seq> <subject>:<EVENT> <ref> [report=<path>] · …` — `<subject>` is `lane<N>`, `pr<N>`,
`github` or `usage`; `report=` names the item report a part concerns (`STALL-LOOP`, `UNSEEN-*`,
`pr<N>`), spaces in it written as `-`. Act on every part, then re-arm with `--resume --ack <seq>`; nothing is watched
until you do. A part that stands is not notified again while it stands; one that clears and comes
back is. A batch that ends in `· +<K> more` gives the rest in the next one. A batch not acknowledged
is printed again, the same seq, by the next arm (`--resume` alone re-arms without acknowledging).

While the account of your session is suspended by the usage guard, the watcher prints nothing and
does not end by itself (no `WATCH END hours`): that silence is no fault. After the suspension comes one batch, if it held anything
back or resumed a session: those, and the `USAGE-RESUME` parts. Its stderr lines that start with `WATCH usage-guard:` name a fault of
the guard; the watch goes on.

Check the worker (`get_session`) and its `lane-state.md` before saying anything.

**Waiting is not idling.** The watcher reports no stall or quiet while the lane waits on you or the user
(`chunk-status` `PLAN`, `DECISION`, `BLOCKED`, or `pr-status: READY`), and no quiet
(`SESSION-QUIET`, `STALL-QUIET`) while a live reason holds: an executor writing; the lane-state's
`watch` (the worker's PR watch, CI before READY; counted while the lane-state is younger than
12 h); its `gate-run` while `gate.txt` grows or the gate's lock lives; a live lock, lock-queue
ticket or hub job of the lane, running or waiting in the hub queue while the hub keeps its entry. After READY the worker watches nothing: its `status` is `REVIEWED` until your `MERGED`. A worker that is not running, names no wait, holds an item that is not `MERGED`/`REVIEWED`, while its chunk is `WORKING`, has stopped without telling anyone: that is the **silent idle**.

| Part of a `WATCH` line | What to do |
|---|---|
| `lane<N>:USAGE-RESUME <session>`, `usage:USAGE-RESUME <session>` | a usage guard's suspension has ended and this session was not woken within 10 minutes; the watcher has already claimed and taken its one message, so no `usage-guard claim` or `take` of yours. Tell it to go on, once: a lane → `RESUME <key>` with a note "usage limit lifted, continue" (a lane with `paused: yes` by now gets none: the user's "resume" sends it); `usage` with your own session → look at your lanes (`manager.md`, "Usage limits"); `usage` with another session (one without a numbered lane) → send it one message to go on |
| `lane<N>:SESSION-LIMIT <transcript>@…` | the provider's own limit: the usage guard did not stop this turn, so it does not wake it either. A usage limit, not a dead turn; you are limited too. A **timer** until the reset plus 5 minutes (60 minutes if no reset is known — the last record of that transcript, that line only, or `get_session` may name it), `$A set $L pending="limit <timer id>"`, one `PushNotification` with the reset time. On the timer, while `pending` still names it: a lane with `paused: yes` gets no `RESUME`, its `pending` stays for the user's "resume"; any other `RESUME <key>` with a note "limit lifted, continue"; `pending=none` |
| `lane<N>:SESSION-ERROR <transcript>@…` | the turn died on the model. `death-turn` equals the lane-state's `key` (it died on this item before, with no line from the worker since — every line resets `death-turn`) → the second death: switch the worker's model (`set_session_model`) and tell the user. Otherwise `$A set $L death-turn=<key>`; `RESUME <key>` with a note: what killed the turn, that it was the model, not the content; one chat line |
| `lane<N>:SESSION-QUIET <transcript>@…` | nothing written for `quiet_window_min`. Facts, not words. `get_session` running → nothing more. The lane-state says `REVIEWED` while `pr-status` is `REDIRECTED` (a second `READY` lost, or the line that sent the PR back never arrived) → `RESUME <key>` with a note naming that line — the latest line that put the worker back on the PR (a `REDIRECT`, a `SYNC`, or a `RESUME`/`DECISION` answering a `BLOCKED` or a closed PR), with its type, key and note: "if your READY answers this line, send READY again; if you never got it, act on it now"; the second in a row for the same line → tell the user. A **silent idle** (above) → `RESUME <key>` "report and a line up, please"; the second in a row → tell the user the worker is losing the protocol. Anything else → `PING <key>` |
| `lane<N>:SESSION-GONE <transcript or folder>` | `get_session`. Gone → "Replace a worker". There → `RESUME` with a note asking for one line `LANE <N> <folder>`, set `worker-dir` from the answer |
| `lane<N>:STALL-QUIET <stamp>` | no progress line (`PLAN`, `READY`, `MERGED`, `CHUNK_DONE`; an `ALIVE` answer is not progress) for `progress_window_h`. Right after you booked a merge, sent a `SYNC` or `REDIRECT` on a READY PR, answered a `BLOCKED` after READY, or answered a closed PR (each leaves `progress-line` at the old `READY`; `$A book` stamps no progress) → a **timer** of `quiet_window_min`; a line from the worker by then → nothing more; none → for a booking send `MERGED <key>` once more with a new timer, and when that one runs out too, `PING <key>` as below; otherwise `PING <key>` as below. Otherwise `PING <key>` and a **timer** of `quiet_window_min`; no `ALIVE` by the timer → as a dead turn (`RESUME`; none to a lane with `paused: yes` by then: the user's "resume" sends it), and tell the user |
| `ALIVE` answer | read it against the facts above. Moving → nothing more. Waiting on a PR `$L`'s `booked` already lists → send `MERGED <key>` again (its key: the lane-state's) with a timer of `quiet_window_min`; no `MERGED` answer by then → tell the user. Waiting after a `READY` while `pr-status` is `REDIRECTED` → as in the `SESSION-QUIET` row. The same fix again and again, or work outside the chunk → `REDIRECT` or a decision for the user |
| `lane<N>:STALL-LOOP <key>` | the item goes round in circles — past its planned attempts plus `max_attempts - 1` retries, or past `max_attempts` above `loop-ack` (planned attempts are the batches the chunk plan declares with `· attempts: <n>`; check them at `PLAN`): `PAUSE <ck>`, read the report, tell the user what was tried, `PushNotification`; the next step is the user's. If they say go on: `$A set $L loop-ack=<key>` (the key with its attempt), `RESUME` — the next alarm comes `max_attempts` attempts later |
| `lane<N>:UNSEEN-READY <key>`, `UNSEEN-DECISION <key>`, `UNSEEN-BLOCKED <key>`, `UNSEEN-CHUNK_DONE <ck>` | the worker's files show that line (its lane-state or report; `done.md`) and `$L` has not stamped it — 10 minutes after the change; a `DECISION` or `BLOCKED` after READY at once: the line was lost or never sent. Already acted on (the line came meanwhile) → nothing more. Otherwise `$A line $L <TYPE> <key or ck>`, then act as on `<TYPE> <key> — <the lane-state's report>` (`CHUNK_DONE <ck> — <done.md>`), as "When the worker sends a line" says |
| `pr<N>:MERGED <merge sha or ->` | "When a PR is merged" |
| `pr<N>:CLOSED <N>` | closed without a merge. The lane-state's `watch` names a PR watch → it answers with `BLOCKED`; nothing more. Otherwise (after READY, or no watch armed): tell the user, `PushNotification` "PR #<n> closed", ask: reopen, redo or drop. The answer goes as a `BLOCKED` answer does (`RESUME <key>` or `REDIRECT <key>` with a note); on redo or drop, `$A set $L pr=none pr-status=none` |
| `pr<N>:NOT-FOUND <N>` | GitHub has no such PR: compare `$L`'s `pr` and the lane-state's with `gh pr list --repo <repo>`. A wrong number in `$L` → `$A set $L pr=<right>`; in the lane-state → `NOTE <key>` asking the worker to correct it |
| `pr<N>:CI-FAIL <head>`, `CI-GREEN <head>`, `CI-MISSING <head>` (only while `pr-status` is `READY`: after a `SYNC`, a `REDIRECT` or a `VERIFY FAIL` it is not, and the worker's own PR watch answers) | `chunk-status` is `BLOCKED` or `DECISION` → nothing more: the answer decides. Otherwise CI changed after READY: `$A verify-pr <n> --repo <repo> --report <report> --area "<the brief's AREA>" --lane $L` and act as on `READY` — `VERIFY OK` (a new head, green) as there; `VERIFY FAIL` → a note with the failing checks (`CI-MISSING`: CI never started, not the code's fault) and `REDIRECT <key> — <note>` |
| `github:ERROR <reason>` | GitHub is not read; the lanes still are. It stands, notified once, until good reads end it silently: three in a row over at least 10 minutes (`profile-unreadable`: the next read of the profile). `no-gh`, `auth` → tell the user `gh` must be installed and signed in; until then a merge is booked on the user's "merged". `repository-not-found` → check `--repo` against `task.json`'s `repo`; tell the user. `reads-failing` → GitHub fails or cannot be reached; the watcher keeps reading, backing off; tell the user once. `profile-unreadable` → `$A profile --repo <repo>`, show the user what it prints; the CI of READY PRs is not judged until the profile reads |

The watcher's other lines:

| Line | What to do |
|---|---|
| `WATCH END stopped`, `WATCH END hours <H>`, `WATCH END once` | nothing to act on: re-arm (`--resume`), unless the task is paused or closed |
| `WATCH END closed` | the task is closed: nothing; never re-arm |
| `WATCH RUNNING <id> pid=<pid> session=<s>` | a watcher of the task runs already; nothing was started. `<s>` is your own id and you armed it since your last (re)start → nothing more: it wakes you. Otherwise (left from before a restart of yours, or the watcher is an earlier Manager's) → check the `--session` you passed is your own, then arm again with the same flags plus `--adopt` |
| `ERROR ack-old <seq>: …`, `ERROR ack-unknown <seq>: …` | a wrong seq: re-arm with `--resume` alone; a pending batch is printed again |
| `ERROR unreadable <path>: …` | a lane file could not be read: re-arm once; again → tell the user with the path |
| `ERROR cursor-broken <path>: …` | tell the user; on their yes remove that one file and re-arm — the next start rebuilds it from the task log |
| any other `ERROR …` | tell the user the line; nothing is watched until it is armed again |

`PushNotification` from supervision only for: a worker gone; a second death at one step; a usage
limit; a loop; a worker that does not answer `PING`; a PR closed after READY.

## Stopping the watcher

Stop it only to pause; at the task's end `task-close` stops it. `$W stop --repo <repo> --task <tid>` stops
the task's watchers by identity: `STOPPED <n> reclaimed=<m>`, and the watcher's own last line
`WATCH END stopped`. Exit 4 names a `FAILED` one: tell the user the line.

## Replace a worker

When the worker session is gone, or was archived. On the user's turn only.

1. `start_session` as in "Start the worker", with `branch_name: lipok-<tid>-l<N>-r<k>`.
2. On its `LANE` line, not before: `$A set $L worker=… worker-dir=… branch-name=…` in one `set`
   (a `worker=` set while `worker-dir` names the old folder registers the new worker with it).
3. Send the chunk's brief again with a line before `CHUNK:` — "You replace a worker that is gone.
   The chunk's state is in LANE-STATE and plan.md; the open PR is #<n> on branch <b> (or: none).
   Continue from there." The worker's open item continues with `$A bump` and an executor with
   `CONTINUE`. Uncommitted work in the old worktree is lost: tell the user.
4. The watcher follows the new worker from its `worker-dir`; nothing to arm. Offer to archive
   the old worker; archive only on the user's yes.
