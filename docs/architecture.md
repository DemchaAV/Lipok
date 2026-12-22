# Lipok architecture

How Lipok works now. The skills (`lipok`, `lipok-task`) are the operational instructions; this
document is the map.

## What Lipok is

Lipok is a multi-agent development harness for Claude Code. It takes a task too big for one
session — a plan of many items — and runs it as **chunks** on parallel **lanes**. Each lane is a
worker session in its own git worktree; every item ends as a pull request that a human merged.
Lipok is two skills, a Claude Code mod and a few scripts: no daemon, no database, and no server
but an optional dashboard, which reads the state and, while a tab is open, samples the machine.
The mod, `lipok-guard`, installed beside the skills, is the usage guard's ("Usage guard"). State is plain
files under `~/.lipok`; sessions coordinate through one-line messages and background watches.

The human keeps three things: approving the cut, answering decisions, and merging. **Nothing
auto-merges.** No role merges (but the one exception below), enables auto-merge or force-pushes,
and a PR is called "ready to merge" only after a script has checked it against GitHub. The
exception: a project's rules (the profile's `rules_file`) may let the Manager merge; it then merges
only through `lipok.py merge`, which checks the PR again first ("Verification").

## The overall flow

```text
User ── /lipok-task <plan> ──▶ Manager session (the only one the user talks to)
                                 │  scout ─▶ cut ─▶ cut-check ─▶ user says "yes"
                                 │  task-new, deploy lanes
                                 │
          CHUNK / GO / REDIRECT / NOTE / DECISION / SYNC / PING / PAUSE / RESUME / STOP
                                 │                                   ▲
                                 ▼                                   │ LANE / PLAN / READY / MERGED /
                ┌──────── Worker, lane 1 (own worktree) ─────────┐   │ DECISION / BLOCKED / PAUSED /
                │  chunk plan ─▶ for each item:                  │   │ ALIVE / CHUNK_DONE
                │     executor subagent (fresh context):         │───┘
                │       measure, fix, tests, sabotages,          │
                │       cold review, commit, draft PR            │
                │     worker: gate, CI, out of draft, verify-pr  │
                │     wait-pr.sh until READY; after it, the      │
                │     Manager's MERGED line ─▶ next item         │
                └────────────────────────────────────────────────┘
                ┌──────── Worker, lane 2 ... (same shape) ───────┐
                └────────────────────────────────────────────────┘

Manager's watcher: one lipok_watch.py per task, over every lane
                   (transcripts, stalls, unstamped lines) and every PR not yet booked
User: approves the cut and answers decisions in the Manager session, merges PRs on GitHub
      (or lets the Manager merge through lipok.py merge, in the project's rules)
```

## Roles

| Role | What it is | Owns | Never does |
|---|---|---|---|
| **User** | a human | the task, approval of the cut, decisions outside a chunk's scope, every merge | — |
| **Manager** | the session where the user typed `/lipok-task` | the cut; handing chunks to lanes; checking chunk plans against the whole picture; course corrections; carrying facts between lanes; decisions with the user; verifying what workers call ready; the merge queue; supervision; phone notifications | item work; reading diffs, CI logs, whole reports or worker transcripts; merging, unless the project's rules let it |
| **Worker** | a session the Manager starts, one per lane, in its own worktree, kept for the whole task | one chunk at a time: its plan, its items, the gate, the PR watch, CI triage, `SYNC`, taking PRs out of draft | leaving its chunk's area; deciding for the user; changing a contract outside a contract chunk; talking to other workers |
| **Executor** | a subagent of the worker, one per item attempt, fresh context | one item from its brief to a reviewed draft PR, and the item report | the next item; waiting for CI; `gh pr ready`; messaging any session; asking the user |
| **Scout** | a read-only `Explore` subagent of the Manager | mapping the code for the cut | deciding the cut |
| **Chunk reviewer** | a `general-purpose` subagent of the Manager | an independent review of contract and assembly chunks, and any chunk the user names, from the brief, `done.md` and the PRs' diffs; verdict in `reviews/GR-NNN.md` | editing code; seeing the worker's reasoning |

One principle drives the split: **the Manager sees outcomes, not steps.** It must hold the whole
task in one context, so it reads only short artifacts — a chunk plan once, one note line per PR,
one script line, a watch's last line. Whatever grows with the work stays with the worker, which in
turn gives every item to a fresh executor that starts from a brief, not from history.

## Units of work

```text
task ──▶ chunks (contract | foundation | impl | assembly) ──▶ items ──▶ one PR per item
```

- A **task** is one plan run through Lipok; a project has at most one active task.
- A **chunk** is a closed sub-task of 2–6 items: after its last PR merges, the base builds and
  works (a new feature may still be switched off). It has an `AREA` (the files it may change) and
  an `AFTER` (chunks whose last PR must merge before it is handed out). Kinds:
  `contract` fixes the seams between parallel chunks (the contract file, generated types, mocks,
  stubs, the feature flag, and every hot-file edit the wave will need); `foundation` lays shared
  groundwork that is not a seam; `impl` builds one side of a seam inside its own area;
  `assembly` wires the sides together, switches the feature on, and owns docs and `CHANGELOG`.
- An **item** is one plan line and becomes one PR.
- A **wave** is a set of chunks with no `AFTER` path between them; they run at the same time.

**Keys** name every unit so a late message can be recognised. The chunk key `<ck>` is
`<tid>/L<N>/<K>` (task id, lane, chunk), made by `lipok.py chunk`; the item key `<key>` is
`<ck>/<slug>#<attempt>`, made by `lipok.py item` and `lipok.py bump`, never by hand. The attempt grows with every new
executor brief for the same item — a fix, a `SYNC`, a resume after a dead turn — so a line or
report carrying an older key is late and is ignored.

## The cut

Parallel lanes break at the seams between chunks, never inside one, and a bad seam surfaces only
at assembly, where no worker can save it. The cut is therefore the Manager's most valuable work.

**The hard rule: two chunks of one wave never change the same file.** Chunks may share files only
when one comes `AFTER` the other. This removes merge conflicts between lanes by construction
rather than by care.

1. A **scout** maps the main checkout: the modules the plan touches, existing seams, **hot files**
   (central registries, route tables, `index` re-exports, schemas and migrations, `package.json`
   and lockfiles, i18n files, `CHANGELOG`, snapshots, CI config), shared resources, and the files
   each item will likely change.
2. Each seam between parallel parts gets a **contract**: a file in the repository that CI checks
   from both sides — a schema with a test, a shared types module, a migration run from scratch. A
   seam described only in a brief is not a contract, and its two sides may not run in parallel.
3. **Each hot file has one owner**, normally the contract chunk (before the wave) or the assembly
   (after it). A dependency an `impl` chunk discovers later is a decision that lands through the
   owner, never a quiet lockfile edit.
4. The cut is written to `cut-draft.md`, one `## K<n> <kind> — <title>` heading per chunk with
   `AREA`, `AFTER`, `ITEMS`, `RESOURCES`, `DONE WHEN` and, for contracts, `SEAMS`.
5. `lipok.py cut-check` enforces the rule: chunks not ordered by `AFTER` may not share a file (from
   the main checkout's `git ls-files`) nor overlapping `AREA` globs; `AFTER` must name real chunks
   with no cycle; each item sits in one chunk. It prints a `LANES` line — how many rounds each
   number of lanes takes, a round being one chunk's run on one lane — then `CUT OK lanes=<n>` (the
   widest wave capped by the profile's `max_lanes`, a default) or `CUT FAIL <reasons>`. A failing
   cut is never handed out.
6. The user sees the chunks, waves, areas, seams with their CI checks and what stays sequential,
   and chooses the number of lanes from the `LANES` options — the fastest first, with what more
   lanes cost (the usage limit burns faster; more pull requests wait on the user at once). The
   task starts only after their "yes".

**One lane is often the right answer**: when the widest wave is 1, a side of a seam would get
fewer than two items, the areas cannot be separated without a check the project lacks, or the task
is a day's work.
The cut changes later only through the user: a decision record, an edited cut, `cut-check` again,
and a `REDIRECT` or `NOTE` to the lanes affected.

## Messages between sessions

Sessions exchange **one line**, addressed by `local_…` id: `<TYPE> <key> — <absolute path>`, or
`<TYPE> <key>` without a file; anything longer goes into the file. Every event is an explicit line:
the app wakes a parent session only when all its children are idle.

**Worker → Manager**

| Line | Meaning |
|---|---|
| `LANE <N> <folder>` | first turn only: the worker is up; `<folder>` holds its transcript |
| `PLAN <ck> — <plan.md>` | the chunk plan is written; waiting for `GO` or `REDIRECT` |
| `READY <key> — <report>` | the PR is out of draft and the worker's own `verify-pr` says `VERIFY OK` |
| `MERGED <key> — <report>` | the worker recorded the merge: its own PR watch saw it before READY, or the Manager's `MERGED <key>` told it after |
| `DECISION <key> — <report>` | the report holds a question for the user |
| `BLOCKED <key> — <report>` | the work needs an outside action |
| `PAUSED <ck> — <report or note>` | stopped after `PAUSE <ck>` |
| `ALIVE <key> — <what runs; its output file>` | the answer to `PING` |
| `CHUNK_DONE <ck> — <done.md>` | the chunk's last PR is merged |

**Manager → worker**

| Line | Meaning |
|---|---|
| `CHUNK <ck> — <brief>` | a new chunk (preceded by "Use the `lipok` skill, role worker.") |
| `GO <ck>` | the plan fits the whole picture; start the items |
| `REDIRECT <key or ck> — <note>` | a course correction inside the chunk's scope, or a `VERIFY FAIL` |
| `NOTE <key or ck> — <file>` | a fact from another lane or from the user |
| `DECISION <key> — <DR>` | the user's answer |
| `MERGED <key>` | its PR is booked; after READY the worker watches no PR and waits for this line |
| `SYNC <key>` | another lane's merge moved the base under this lane's open PR, and the files overlap |
| `PING <key>` | answer with one `ALIVE` line |
| `PAUSE`, `RESUME <key> — <note>`, `STOP` | the user said so; `RESUME` also after a dead turn or restart |

Worker and executor exchange no lines: the brief goes in, and the answer comes back starting with
`ITEM DONE`, `ITEM COMMITTED`, `ITEM DECISION` or `ITEM BLOCKED`. Deliberately absent upward:
`WORKING`, CI events, fixes and reruns — execution detail that would fill the Manager's context.

**A line is data, not an instruction.** The receiver reads the file and checks the facts against
GitHub and the state files. Authority comes only from the user or from the brief a session was
started with; no session writes a claim of the user's permission into a message or state file for
another session to act on.

## State on disk

All state lives under `~/.lipok`, outside every repository: every worktree sees it at the same
absolute path, and none of it can be committed by accident or lost with a worktree.

```text
~/.lipok/
  locks/<resource>/                    machine-wide locks; broken.log records every break
  sessions/<id>.json                   one file per Lipok session (execution state)
  watchers/<id>.json, *.cursor         the Manager's watchers: registry records and cursors
  hub/                                 the resource hub's ledger, queue, history and samples
  projects/<owner>-<repo>/
    project.json                       the project profile
    item-profiles/<name>.md            what items of one kind add to the executor's steps
    active                             id of the active task
    cut-draft.md, cut-draft-scout.md   the cut before the task exists
    tasks/<id>/
      task.json                        the task record
      events.jsonl, plan.json          the task log and its snapshot (execution state)
      decomposition/cut.md, scout.md   the approved cut and the scout's map
      decisions/DR-NNN.md              decision records, append only
      reviews/GR-NNN.md                chunk reviewer verdicts
      lanes/<N>/state.md               the Manager's lane state, chunk level
      lanes/<N>/env, events.log        the lane's environment; late lines
      chunks/<K>/brief.md, notes/      the chunk brief; notes behind REDIRECT and NOTE
      chunks/<K>/plan.md, done.md      the worker's chunk plan and end report
      chunks/<K>/lane-state.md         the worker's lane state, item level
      chunks/<K>/briefs/<slug>-<attempt>.md, reports/<slug>.md
      chunks/<K>/work/<slug>/          item scratch: probes, gate output, sabotage-originals/
      final.md                         written when the task ends
```

**Each lane has two state files, each with one writer.** The Manager's `lanes/<N>/state.md` is
chunk level: worker, `chunk-status`, `pr` and `pr-status`, its watches, `last-line`,
`progress-line`, `death-turn`, and the wait metrics. The worker's `chunks/<K>/lane-state.md` is
item level: item, attempt, key, PR, its waits (`watch`, `gate-run`) and `turn`.

| File | Writer |
|---|---|
| `task.json` (`lipok.py task-set`), the task's plan (note lines; `lipok.py` renders its marks), `brief.md`, `notes/`, `decisions/` | Manager (the worker adds plan-stage decision notes to `notes/`) |
| `lanes/<N>/state.md` (`chunk`, `line`, `verify-pr --lane`, `book`, `set`) | Manager |
| `plan.md`, `lane-state.md` (`item`, `bump`, `set`), `briefs/`, `done.md` | worker |
| `reports/<slug>.md` | executor; the worker adds `GATE`, `CI`, `STATUS: REVIEWED` |
| `reviews/GR-NNN.md` | chunk reviewer |
| `events.jsonl`, `plan.json` | `lipok_state.py`, called by the commands above, `lipok.py plan` and the Manager's watcher |

Writers of one file are serialised by a lock; `lipok.py set` refuses unknown keys. Every event
starts by reading these files, so a compacted context loses nothing.

### Execution state

Beside the markdown files the roles read and write, each task keeps an append-only log,
`tasks/<id>/events.jsonl`, and its snapshot `plan.json`: what replaying the log gives, every item
of the task's plan with its status, chunk, lane, PR and attempts. `lipok_state.py` is the only
writer. Each write takes `plan.json.lock`, checks the event against the state before it (a
closed, additive vocabulary and transition rules), appends, and replaces `plan.json`
atomically; an event's idempotency `key` makes a command run twice record once. The log rolls
into sealed segments past 8 MiB, and the snapshot records the log offset it was replayed to, so
a writer reads only what came after it.

- `task-new` imports the plan's checklist; `chunk`, `item`, `bump`, `verify-pr --lane`, `book`,
  `line … DECISION|BLOCKED|ANSWERED|CHUNK_DONE`, `gate-run` and `task-close` record what they
  change. A task started under 1.1.0 is migrated into the log on its first touch, or by
  `lipok.py plan import`.
- `lipok.py plan show|next` read the live plan without writing (`show` the items and their
  statuses, `next` the items free to start); `plan add` adds an item and writes its line into
  the checklist under its parent (run again, it adds nothing: `ALREADY ADDED <id>`), `plan set`
  sets `working`, `blocked`, `decision` or `dropped` by hand (the other statuses are refused, naming their command).
- A lane item is a sub-item of the brief item it works in, so its PR merges that piece only; the
  brief item is merged when its chunk's `CHUNK_DONE` is recorded and all its sub-items are
  merged or dropped. In a brief of several items the lane item's line names its item by the whole
  title or by the id right after the slug (`<slug> — 5.1: …`).
- A plan's own parent line that no brief names (a stage) is merged with its last sub-item.
- A refusal or an error of the engine never changes a command's output or exit code: it is one
  `STATE …` line on stderr.
- The Manager's watcher records each wake-up (`watch.notified`) and its acknowledgement
  (`watch.acked`) in the same log.
- Session files (`sessions/<id>.json`) have their own lock and `session.*` events.
  `task-set manager=` registers the Manager, the `set` that gives a lane both `worker` and
  `worker-dir` registers its worker, every `line` the Manager runs (not a `LATE` one) is a sign
  of life of the lane's worker and the Manager (`ANSWERED` of the Manager only), and
  `task-close` ends the task's sessions.

The marks in the task's plan file follow `plan.json`: every command that changes an item's
status renders them (`[ ]` pending, `[~]` handed out, working, blocked or decision, `[>]` ready,
`[x]` merged; a dropped item keeps its mark) in the checklist `task.json` names, and
`plan render` does it on demand. Only the mark characters of lines whose title is still their item's change; a line edited by hand keeps its mark and is
named in a `STATE marks:` line. A note on an item goes on a line of its own under it. A
chunk's `plan.md` is the worker's and marked by hand. The dashboard reads both the markdown
files and the log. The contract, with every event and field:
[state/schema.md](state/schema.md).

## Lifecycle of a chunk

1. **Hand-out.** A free lane (`chunk-status` `none`, `DONE` or `DROPPED`) takes the lowest-numbered
   chunk not yet handed out whose `AFTER` chunks are all done. `lipok.py chunk` makes the chunk
   key, its folders and the worker's `lane-state.md`, and sets `chunk-status` to `BRIEFED`. The
   Manager writes the brief (items verbatim, the cut's `AREA:`, `CONTRACTS:`, `KNOWN:` facts and
   decisions, `DONE WHEN:`) and sends `CHUNK`; its watcher, armed once for the task, already
   covers the lane.
2. **Plan.** The worker reads the brief and its area's code and writes `plan.md`: a `## Progress`
   checklist, one line per item with the paths it touches, its dependencies, its contracts and,
   for an item run in planned batches, `· attempts: <n>`. It sends `PLAN`.
3. **Plan check.** The Manager reads the plan once against the other chunks, the contracts, the
   decisions and the task's acceptance, and answers `GO` or `REDIRECT`; a fix that needs a change
   of scope, a contract or the cut goes to the user. It is the cheapest correction: no code exists
   yet.
4. **Items**, one at a time, one open PR per lane.
5. **End.** With every item `[x]`, the worker writes `done.md` — PRs with merge shas, decisions,
   contract changes, `P1:` findings outside the chunk, numbers — and sends `CHUNK_DONE`. The
   Manager's `lipok.py line` records the chunk done and merges each brief item whose sub-items are
   all merged or dropped (one that is not stays open, named in a `STATE` line). The Manager
   sets `chunk-status=DONE`, tells the user in a few lines, and hands out the next chunk or
   ends the task.

## Lifecycle of an item

1. **Brief.** `lipok.py item` starts the item at attempt 1 and prints its `KEY` and `REPORT`. The
   worker writes `briefs/<slug>-<attempt>.md` and starts the executor in the background.
2. **Executor.** It **measures** the item's premise first (a refuted premise is a decision);
   **fixes** by one general rule inside `AREA:`; writes positive and negative **tests**; runs
   **sabotages** (a script breaks each rule once; a real test must fail; files must be
   byte-identical afterwards); runs the owning modules' tests (`module_tests`); gets a **cold
   review** from a fresh subagent at the `review_skill` bar; commits as the profile's `author`;
   opens a **draft** PR; and reviews the PR again until a round finds no Blocker, Critical or
   Major. It answers bot comments, keeps the report current, and returns `ITEM DONE`.
3. **Gate.** The worker runs `lipok.py gate-run` in the background on the final, committed, clean
   tree — never the bare `gate` redirected to a file. `gate-run` runs the profile's `gate` as a
   process tree it owns, under `lock run` on the profile's `gate_resources`, and writes the output
   (`gate.txt`) and a result record (`gate-result.json`: SHA, tree before and after, config hash,
   verdict) into its `--out` folder; it exits 0 only for verdict `PASS`, and its last line is the
   gate's own. `gate.txt` goes into the report's `GATE:`. With
   `gate_when: before_push`, the executor commits without pushing (`ITEM COMMITTED`), the worker
   gates that commit, and a new executor (`START AT: 9.4`) pushes and opens the PR.
4. **CI**, read once with `gh pr checks`; pending CI is left to the worker's PR watch
   (`wait-pr.sh`), which is the worker's until READY.
5. **Out of draft**: `gh pr ready`, report `STATUS: REVIEWED`.
6. **Self-check**: the worker runs `verify-pr` as the Manager will; on `VERIFY OK` it sets its
   lane state `status=REVIEWED`, then sends `READY`.
   From then on nothing of the worker's watches the PR: the Manager's watcher does.
7. **Verification.** The Manager runs `verify-pr --lane`. `VERIFY OK` sets `pr-status=READY`, records
   the item ready, queues the PR and notifies the user — only now is it "ready to merge".
   `VERIFY FAIL` sets `pr-status=REDIRECTED` and returns as a `REDIRECT` with every failing point.
8. **Merge.** The user merges (or the Manager, where the project's rules let it, with
   `lipok.py merge`, which books the merge itself). The Manager's watcher reports `pr<N>:MERGED` (a merge before
   READY comes as the worker's own `MERGED` line, from its `wait-pr.sh`; the user's "merged" also
   counts). The Manager's `lipok.py book` confirms the merge on GitHub (`BOOKED <pr> <sha> <date>`,
   `ALREADY BOOKED` or `NOT MERGED`) and records the merge, sends `MERGED <key>` to the worker
   when the merge did not come as its own line, and sends `SYNC` to any other lane whose open PR
   touches the same files. The worker marks the item `[x]`, answers `MERGED <key> — <report>`,
   and goes on to its next item.

A red gate, a CI failure caused by the change, or a `SYNC` loops back as a new attempt
(`lipok.py bump`) and a new executor. A CI failure matching the profile's `infra_failures` is
re-run once; a second on the same head is `BLOCKED`. An executor that gives no answer, or one its
report does not back, gets a new attempt; the third that ends the same way is `BLOCKED`. A `SYNC`
merges `origin/<base>` with a merge commit, never a rebase.

## Verification

`lipok.py verify-pr <pr> --repo R --report F --area "<globs>"` checks GitHub and files, not the
report's words, and prints `VERIFY OK <pr> <full head sha>` or `VERIFY FAIL <pr>: <every failing
point>`:

- the PR is open, not a draft, on `base_branch`, with no auto-merge, no conflict with the base and
  no review requesting changes (`mergeability unknown`: run it again in a minute);
- the report's `HEAD` is the PR's head;
- all CI checks finished, none failed, and every `required_checks` name registered — a check that
  never started does not pass as green;
- no unresolved review thread;
- the report holds up: `STATUS: REVIEWED`; `TESTS` non-zero with none failed; `REVIEW` with at
  least one round and no open Blocker, Critical or Major; `BOTS` all answered; `SABOTAGES` all
  caught, at least one, when code changed (unless the profile sets `sabotages` to `false`); the
  `note_field` line (default `PLAN-NOTE`);
- `GATE` names `gate-run`'s output, and the `gate-result.json` beside it holds: `sha` equal to the
  PR head, verdict `PASS`, both trees clean, the current gate's config hash, the output's hash.
  Without a record the older rule (a file ending `GATE PASS`, newer than the PR's last commit)
  holds only while the profile's `gate_record` is `optional`, the default;
- every file of the PR is inside the area (under 100 files, so the list is complete);
- with `--lane` (the Manager's run), read after GitHub's answers: the lane's `chunk-status` is not
  `BLOCKED` or `DECISION`, and the worker's lane state is `REVIEWED` under the report's `KEY:`.

A report can be wrong in good faith; the script checks what it claims. The worker runs the same
check before `READY`, so a `VERIFY FAIL` at the Manager is rare and meaningful.

`lipok.py merge <pr> --repo R --report F --lane L --sha <full sha> [--area "<globs>"]` is the
Manager's merge, where the project's rules allow one. It refuses a short sha and a lane that does
not hold the PR `READY`, runs every check above again (the lane's too; the area only when `--area` is given again), checks the head is still
the sha `VERIFY OK` printed, then runs `gh pr merge --squash --match-head-commit <sha>`, so GitHub
refuses a head that moved after the check, and books the merge: `MERGE OK <pr> <sha>`, then
`book`'s `BOOKED` line. A PR merged already is only booked, so a re-run is safe. A refusal is one
line, `MERGE REFUSED <pr>: <reasons>` (exit 4), and nothing is merged; a failed re-check sets
`pr-status=REDIRECTED`, as `verify-pr` does, unless only `--sha` differs from the head the report
names (a stale or mistyped sha), and a failed `gh pr merge` leaves the lane as it was.

## Supervision

Nothing a worker does inside a chunk reaches the Manager except its lines, so silence must be
caught by a watch, not by waiting. Two kinds of watch run with `run_in_background`, so their exit
wakes the session that armed them; each prints one line.

| Watch | Whose | Detects |
|---|---|---|
| `wait-pr.sh <pr> --repo R` | the worker's, for its open PR until READY | `MERGED <sha>`, `CLOSED`, `CI-GREEN <head>` (once every required check reported), `CI-FAIL <head> <runs> <checks>`, `CI-MISSING <head> <names>`, `OPEN after <H>h`, `ERROR` |
| `lipok_watch.py arm --repo R --task T --session S` | the Manager's: one per task, over every lane | `WATCH <seq> <subject>:<EVENT> <ref> [report=<path>] · <subject>:<EVENT> <ref> …`, every part one poll found; or `WATCH END stopped`, `WATCH END hours <H>` (only when no lane works and no PR waits to be booked), `WATCH END once`, `WATCH END closed` (the task was closed); or `WATCH RUNNING <id> pid=<pid> session=<s>` at once, starting nothing, while a watcher of the task runs; or `ERROR <reason>` |

The watcher polls every 30 seconds by default, in its own process; it reads the local files
without starting a process on Windows or Linux, and GitHub through `gh`. Its subjects:

- `lane<N>` — the worker's transcript and its subagents' (`SESSION-LIMIT`, `SESSION-ERROR`,
  `SESSION-QUIET`, `SESSION-GONE`); the stall rule of `lipok.py stall-check` (`STALL-QUIET`: no
  progress line — `PLAN`, `READY`, `MERGED`, `CHUNK_DONE` — for `progress_window_h`;
  `STALL-LOOP <key>`: past the planned attempts plus `max_attempts - 1` retries); and a line the
  worker's files show that the Manager has not stamped 10 minutes after the change
  (`UNSEEN-READY`, `UNSEEN-DECISION`, `UNSEEN-BLOCKED`, `UNSEEN-CHUNK_DONE`; a `DECISION` or
  `BLOCKED` raised after READY on the first poll that sees it). A quiet or stalled lane is not
  reported while a live reason holds (an executor's transcript written within the quiet window;
  the worker's PR watch named in its lane state, for at most `wait-pr.sh`'s 12 hours; a gate run;
  a lane's lock, lock-queue ticket or hub job alive by PID and start time; a `hub run` of the lane
  still waiting in the hub queue while the hub keeps its entry), nor while the lane is
  idle (paused, no chunk or a finished one, or waiting on a plan check, a decision, a block or a
  READY PR's merge). No `SESSION-*` event comes for a lane whose chunk is `DONE` or `DROPPED`.
- `pr<N>` — every PR a lane names that the Manager has not booked, all read in one
  `gh api graphql` call per read (every 60 seconds while a PR is READY, every 300 otherwise):
  `MERGED`, `CLOSED`, `NOT-FOUND`, and for a READY PR only `CI-FAIL`, `CI-GREEN`, `CI-MISSING`.
  A merge reported as `MERGED -` (GitHub had no merge commit yet) is not reported again when the
  sha appears.
- `github:ERROR <reason>` (`no-gh`, `auth`, `repository-not-found`, `reads-failing`,
  `profile-unreadable`) — GitHub cannot be read. It does not stop the watcher: the lanes are
  still read. `profile-unreadable` ends with the next read of the profile; the others only after
  three good reads in a row over at least 10 minutes, so an error that flaps is notified once.

A part of `STALL-LOOP`, `UNSEEN-*` or `pr<N>` may end in `report=<path>`, the item report it
concerns; the token rides with its part and is not compared, so a changed report is not news.

A part is notified once while it stands; one that clears and comes back is notified again. Each
batch is appended to the task log as `watch.notified` before it is printed, so a watcher killed
at any step leaves it for the next start. The Manager acts on every part, then re-arms with
`--resume --ack <seq>`, which records `watch.acked`; a batch not acknowledged is printed again,
with the same seq, by the next arm. A cursor per Manager session and task under
`~/.lipok/watchers/` carries this across processes. Each watcher registers there with its PID and
process start time. `arm`, the one command that arms it, starts nothing while a live watcher of
the task runs, of any Manager session, and names it (`WATCH RUNNING`); the check and the new
record are made under the registry's lock, so of two arms at once one starts. The Manager runs it
on every (re)start; a Manager that did not arm the running watcher since its own (re)start adds `--adopt`, which stops the running
watcher by identity and starts in its place. (`watch` refuses only a second watcher of the same
session: `ERROR duplicate …`.) `lipok.py task-close` stops the task's watchers by identity
(`STOPPED` / `RECLAIMED <id> pid=<pid>` before `CLOSED`, each recorded once as `watch.stopped`),
and a watcher whose task is closed ends on its next poll with `WATCH END closed`, so nothing is
stopped by hand at the task's end. `lipok_watch.py list` and `stop --repo R --task T` find and
stop watchers by that identity, never by name; the Manager stops them itself only to pause.

The worker's `wait-pr.sh` before READY and the Manager's watcher after it are the only CI
pollers; nobody else reads CI repeatedly or turns on the app's CI monitor.

**Waiting is not idling.** A worker waiting on its PR watch (before READY) or its gate names the
wait in its lane state (`watch`, `gate-run`); after READY it watches nothing and waits for the
Manager's `MERGED`. A lane waiting on the user (a plan, a decision, a READY PR) is waiting too.
The Manager checks these facts and `get_session` before reacting. What it must catch is the
**silent idle**: the worker is not running, names no wait, holds an unfinished item, and has sent
nothing.

| Part of a `WATCH` line | Manager's response |
|---|---|
| `SESSION-LIMIT` | a usage limit, not a failure: a timer until the reset, then `RESUME` |
| `SESSION-ERROR` | the turn died on the model: `RESUME` with a note; a second death on the same item (`death-turn`) switches the worker's model (`set_session_model`) and tells the user |
| `SESSION-QUIET` with a running turn or a live wait | nothing more |
| `SESSION-QUIET`, silent idle | `RESUME` asking for the report and a line; twice in a row, tell the user |
| `SESSION-QUIET` otherwise; `STALL-QUIET` | `PING`, with a timer of `quiet_window_min`; no `ALIVE` by then → a dead turn |
| `SESSION-GONE` | replace the worker |
| `STALL-LOOP` | `PAUSE <ck>` and tell the user; if they say go on, `loop-ack=<key>` and `RESUME` |
| `UNSEEN-…` | the line was lost: stamp it with `lipok.py line` and act as on the line itself |
| `pr<N>:MERGED` | book the merge ("Lifecycle of an item", step 8) |
| `pr<N>:CLOSED` | before READY the worker's PR watch answers it with `BLOCKED`; after it, the user decides (reopen, redo or drop) |
| `pr<N>:NOT-FOUND` | a lane names a wrong PR number: the Manager corrects its own lane state, or sends the worker a `NOTE` to correct its lane state |
| `pr<N>:CI-…` | CI changed under a READY PR: `verify-pr --lane` again; `VERIFY FAIL` → `REDIRECT` |
| `github:ERROR` | tell the user (`no-gh`, `auth`: until `gh` works, a merge is booked on the user's "merged") |
| `ALIVE` (a line) | read against the facts; the same fix over and over, or work outside the chunk → `REDIRECT` or a decision |

A gone worker is **replaced**, on the user's turn, by a new session (`lipok-<tid>-l<N>-r<k>`) that
continues from `lane-state.md`, `plan.md` and the open PR; uncommitted work is lost. The watcher
follows the new worker from its `worker-dir`. After a restart all background runs are gone: the
user's "resume" makes the Manager re-read the state, re-verify READY PRs, re-arm the watcher (its
cursor keeps a batch that was never acknowledged), send `RESUME` to each worker, and break the
`lock acquire` locks of workers that no longer run (a `lock run` lock reclaims itself once its
owner is provably dead).

## Decisions and blocking

No agent decides a refuted premise, a choice between non-equivalent solutions, widening or
splitting an item or chunk, a change outside the area, the shape of a public API, a contract
change, or a plan rule the measurements contradict. The Manager alone may `GO` a fitting plan,
`REDIRECT` within scope, order chunks the plan leaves open, and hand a chunk to a free lane.

1. The executor writes the question in its report (`STATUS: DECISION`; options, recommended first,
   and what each changes) and returns `ITEM DECISION`. At the plan stage the worker writes a note.
2. The worker sends `DECISION <key> — <report>`. The Manager's `lipok.py line` opens the decision
   wait and records the item's `decision` in the task log; `chunk-status=DECISION`.
3. The Manager notifies and asks the user, then **writes the record before answering**:
   `decisions/DR-NNN.md` with the question, the options, the user's words verbatim, and what it
   changes in the plan.
4. Inside the chunk's scope the answer goes down as `DECISION <key> — <DR>`, and a new executor
   gets it in `KNOWN:`. An answer that changes scope or the cut becomes a new brief or a `REDIRECT`
   naming the DR, plus a `NOTE` to each lane it touches.
5. `lipok.py line … ANSWERED` closes the wait, adds its minutes to `decision-wait-min`, and
   records the item working again (handed out again when nobody had started it).

`BLOCKED` takes the same path for things needing an outside action: a closed PR, a review thread a
person opened, a required check that never started, a repeated infrastructure failure. The answer
returns as `RESUME <key> — <note>` or `DECISION`, or as a drop: a `REDIRECT` dropping the item, or
`STOP` and `chunk-status=DROPPED` for the chunk. A `BLOCKED` after READY is written to disk
before it is sent — `status=BLOCKED` in the worker's lane state and `STATUS: BLOCKED` in the
report, with the same key — so a line that never arrives still reaches the Manager as the
watcher's `UNSEEN-BLOCKED`. An answer that keeps the PR sets `pr-status=REDIRECTED`, even when it stays as it
was: the worker sets `REVIEWED` and sends `READY` again, and the Manager verifies it anew only
then (`verify-pr --lane` fails while the lane state is still `BLOCKED`).

## Parallel lanes and collisions

- **The cut** gives chunks of one wave disjoint files.
- **AREA enforcement**: each brief carries the cut's `AREA` verbatim; `verify-pr --area` refuses a
  PR with any file outside it.
- **SYNC after merges**: the Manager compares each merge's files with other lanes' open PRs
  (`gh pr view <n> --json files`) and sends `SYNC` on overlap. With a clean cut this happens only
  across `AFTER`.
- **The merge queue**: READY PRs go to the user in order — dependencies first, then PRs touching
  the same files back to back. Over `max_ready_prs`, the Manager tells the user.
- **Machine-wide locks** for indivisible resources (`resources` in the profile, `RESOURCES` in the
  cut): an executor wraps the one command that needs them in `lipok.py lock run <res>[,<res>…]
  --holder <key> --repo R -- <cmd…>` — all the locks or none, served first come first served,
  released on every exit it can see (after a hard kill, reclaimed on proof that its owner is
  dead). `lock acquire|release` is only for holding a resource across several
  commands. A holder is the repository plus the item key without its attempt, so a retry keeps
  its lock. A `lock run` lock records its owner's PID and creation time, and is reclaimed only on
  proof that the owner is dead; that self-reclaim wins. The Manager breaks only a `lock acquire`
  lock (no `meta.json`) whose worker no longer runs (`lock break <resource> --by manager`),
  logged; a lock `lock show` marks alive or unknown is left alone. Across projects on one
  machine, the [resource hub](resource-hub/architecture.md) adds a machine budget, admission and
  a fair queue on top of these locks; its `hub run` is off unless a repository's `hub.json` turns it on.
- **Per-lane environment**: `lane_env` gives each lane its own values (a port) via
  `lipok.py lane-env`; `lane_setup` and `lane_teardown` run per lane.

## Dashboard

`lipok.py hub dashboard` (`lipok_dashboard.py`) shows the projects, tasks, agents, sessions and
the machine under `~/.lipok` on one page, from the state files. Its contract in full is the
script's docstring.

**Views.** A sidebar (under 1100 px a bar at the bottom: Now, Inbox, Tasks, Agents and More, a
view that leads to the other four and holds the theme) switches between eight views,
one shown at a time; views, filters and the theme (dark, light, or System, which follows the
system) are radio inputs and CSS, so the static page works with no script.

- **Now**: one task at a time (the active ones to choose from): its state, its active lanes counted
  by state and listed on demand (one lane is named at once), plan items done and PRs
  merged as two figures, the first three decisions, one line on the subscription limits when they
  need a look, the timeline, the chosen run, the plan tree and the newest events.
- **Inbox**: what waits for the user, and the inactive tasks apart; the chosen entry beside the list.
- **Analytics**: a task's counts, the machine over its time with the full gates shaded, the longest
  waits, time per lane and a sortable row per run; then every task.
- **Tasks**: every open task as a row with its state, "Now:" and progress, the completed ones folded.
- **Projects**: a block per repository, the one with an active session first: its open tasks, each
  with its state, "Now:" and progress, and its completed ones folded under History.
- **Agents**: per open task the Manager, a worker per lane and its executors, each with its state
  (working, waiting, idle, paused, lost, ended, or "no data" when the files cannot tell: silence
  is never read as finished) and what it waits for (CI, resources, review, the Manager's GO,
  blocked, a decision, stalled) as pills of their own, its current work, duration and last
  activity; under Details its whole session id and where the state was read from. Ids are shown
  as the first 8 characters of the uuid, or, where two share them, its first 4 and as many of its
  last as tell them apart. The Unified Watcher apart, then the sessions (active, paused, lost, ended).
- **Activity**: the newest 200 events across the tasks, filtered by project, task, agent and type;
  the type is item, plan, pr, gate, chunk, task, session, lane or watch, else other.
- **Resources**: the sample's state (live, stale with its age, or "awaiting telemetry"); CPU,
  memory, disk and Lipok's overhead as large tiles; CPU and memory charts in inline SVG for 1 h,
  3 h, 24 h and 7 days, each period offered only when the samples cover it, with average, current
  and peak, a stretch with no sample a shaded band where the line breaks (never interpolated or
  drawn as 0); the machine against Lipok's overhead and the processes by category from the newest
  sample (CPU "not measured" where the sample has none); the hub's builds by project; free space
  per local drive; the build queue and limits; the watchers and the hub's jobs, folded. The
  series come from the hub's `read_series` ([resource-hub](resource-hub/architecture.md)).
- **A view per task**, opened from its row, the sidebar or Inbox: its state, lane chips with
  their PRs, "Now:", its timeline, the whole plan tree (each item with its sub-items' progress, deps, PR, working
  time, attempts and events), who is working, its durations, recent events, executor attempts and
  history.

A share above 0 never reads 0 and one below 100 never 100: a tile shows "<1" and ">99", and its
bar agrees. A filter choice that leaves a view (Tasks, Projects, Activity) with nothing shows one
"nothing matches this filter" line.

**The timeline** is drawn from the event log (`timeline_model`), with the lanes' state for what is
still open and the chunk reports for a merge the log ties to no item (such a run's start is not
recorded, and its time is not counted as work); at most the newest events and runs of a task, and
the page says how many older ones it leaves out. A run is one plan item on one lane, from its first `item.started` to its merge, its
drop or now; the waits inside it are its decisions, blocks and time ready for the merge. Lanes that
wait for the user come first, then the working ones; the idle ones are under `main`. Merges closer
than a leaf's width share one leaf with their count. With no script the range (3 h, 12 h, 24 h, 3 d,
all) is a radio and a run's name is a link to its details; the served page's script adds zoom,
follow, fit, full screen, hover details, dependency lines and keys. Under 700 px the runs are a
list, and the drawing opens over the whole screen.

**Task states.** Each task has one, with the rule that gave it: Running, Waiting for CI, Waiting
for resources, Waiting for review, Blocked, Stalled (a lane that `stall-check`'s rule calls stalled),
Stale (from a session file), Ready to close (every live plan leaf merged, no lane holding a chunk),
Idle, Completed, else Unknown when the files cannot tell. They fall in five groups for the
filters (running, waiting, attention, idle, done), and the seven a reader tells apart (Running,
Waiting, Blocked, Stalled, Idle, Ready to close, Completed) have their own pill colour.

**Inbox** lists what waits for the user, each entry with the answer it waits for: plan items in
decision or blocked, chunks and lanes that say `DECISION` or `BLOCKED`, stalled lanes, lost
sessions, finished tasks (ready to close) and idle ones (items left, no lane holding a chunk, no
session active). Entries are grouped by project and task. A task quiet for more than 72 hours (no
event, lane line, chunk turn or session seen) moves under "Inactive" as one row with the quiet
time and the answer "close the task, or resume it?"; a task with activity inside that window folds nothing,
so an unanswered `DECISION` or `BLOCKED` stays visible at any age: the fold is per task, not per
entry.

**Stable ids.** Every fold (`<details>`) has an id taken from what it shows (a plan item, a
project's history, a folded text), never from its place, and filter ids come from names (a
project's folder, a state's name), so a project coming or going moves no other. A link into
another view is a label for that view's radio, so navigation needs no script.

The dashboard starts no process; under `~/.lipok` it writes only its port file and, while a
tab is open, the machine samples. It never writes `plan.json` and never shows a report body, a
brief, a note or a transcript; every value from a file is escaped and secret-looking text redacted.
Agents never talk to it, and a task runs the same with it running, stopped or killed.

- `--html --out FILE` writes one static page; its last line is `DASHBOARD <FILE> tasks=<n>
  sessions=<m>`.
- `--serve` serves the page on 127.0.0.1 only, on a port the system picks, or on `--port N`
  (a taken port is refused, `REFUSED --port N on 127.0.0.1 ...`, exit 4, never another one),
  and prints `DASHBOARD SERVE http://127.0.0.1:<port>/?t=<token>`: every request needs the
  random token, and the Host header must be 127.0.0.1:<port> or localhost:<port>, or a name given with
  `--allow-host NAME` (repeatable) for a proxy on the same machine, such as `tailscale serve`
  (README, "Phone through Tailscale"). The page updates in place: its one script holds an event
  stream, and on a change it fetches the page again and mends the one on the screen into it, node
  by node (`mend`): what is equal stays the same element, so the browser works on what changed
  only. It keeps the view, the theme, the filters, the open folds, the scroll and the
  timeline's zoom, place and chosen run (never a reload, which blinks). A failed update, a lost
  connection and the way back are said in the sidebar and in a line above the page. It writes its URL
  to a port file (`<LIPOK_HOME>/dashboard/serve[-<owner>+<name>][@t<n>].url`, or
  `--port-file FILE`); a second `--serve` of the same port file that finds the first answering
  starts nothing, prints its `DASHBOARD SERVE` line and `DASHBOARD LIVE <port file>`, exit 0 —
  or, when the first is on another `--port` or does not accept one of the second's
  `--allow-host` names, `REFUSED ...`, exit 4.
- **Sampling.** While a tab is open (its event stream, or for 3 periods, 45 s, after a page
  request or the stream's end), one thread of the server calls the hub's `sample_once` every
  15 s with a 14 s floor, so the Resources view has a history; with the watcher's 5-minute
  sample and any other server, the hub's sampler lock and floor keep it to one sample per period
  ([resource-hub, "Who samples"](resource-hub/architecture.md)). A new sample alone wakes the page
  at most once a period. `LIPOK_DASHBOARD_SAMPLE=0` turns it off. Closing or killing the server
  stops only its own sampling.
- It stops at the first of: Ctrl-C (`DASHBOARD STOPPED interrupt`); `--idle-min N` minutes
  (default 30) with no request open and none ended in that time — an open tab holds its event
  stream, so it is never idle (`DASHBOARD STOPPED idle`); `--max-hours N` hours since it started
  (default 12; `DASHBOARD STOPPED lifetime`); every task it shows closed, once one of them was
  seen open (`DASHBOARD STOPPED closed`). On stop it removes its port file.

### What the served page costs

Measured on 1.3 with `tests/acceptance/overhead.sh <dir> --parts served` (stages of 60 s, the machine
sample at its default 15 s) on a laptop with a 6-core, 12-thread x86-64 CPU from 2019, 32 GB of
memory, Windows 11 and Python 3.14, over a world of 10 projects. The server process alone:

| state (stage length) | memory (working set / private) | CPU, share of one core | threads | handles | samples in the stage |
|---|---|---|---|---|---|
| idle, no tab (60 s) | 43 / 35 MB | 0.2 % | 3 | 108 | 0 |
| one tab, its first minute (60 s) | 55 / 45 MB | 4.3 % | 8 | 224 | 4 |
| three tabs (60 s) | 56 / 46 MB | 5.7 % | 10 | 234 | 4 |
| tabs closed, after the sampler's grace (20 s) | 55 / 45 MB | 0.2 % | 4 | 211 | 0 |

What the eight views and the timeline of 1.5 cost against 1.4, on the same data one after the other
(`tests/bench/dashboard.cjs`; same laptop, Chromium, an event every 5 s; a copy of a home with a long
history over 60 s, and 12 made-up lanes over 120 s):

| | long history, 1.4 | 1.5 | 12 lanes, 1.4 | 1.5 |
|---|---|---|---|---|
| model and page written | 1089 ms | 810 ms | 95 ms | 88 ms |
| page | 2.2 MB | 2.8 MB | 0.4 MB | 0.7 MB |
| page ready | 1151 ms | 928 ms | 163 ms | 259 ms |
| event to screen | 1651 ms | 1413 ms | 706 ms | 777 ms |
| server CPU, share of one core | 21.7 % | 17.4 % | 2.5 % | 2.5 % |
| server CPU, no event | 3.9 % | 4.4 % | 1.1 % | 0.8 % |
| tab CPU | 4.7 % | 5.7 % | 0.8 % | 4.1 % |
| server memory at the end | 65 MB | 78 MB | 57 MB | 65 MB |
| tab heap at the end | 1.2 MB | 1.5 MB | 1.1 MB | 1.8 MB |

The timeline by number of lanes (`tests/bench/timeline.cjs`, Chromium at 1440x900; a frame of
16.7 ms is a full 60 a second), before and after the updates in place:

| lanes | 1 | 5 | 12 | 20 | 50 |
|---|---|---|---|---|---|
| page ready, ms | 94 → 92 | 124 → 122 | 186 → 165 | 232 → 212 | 387 → 348 |
| timeline laid out, ms | 127 → 125 | 164 → 158 | 213 → 202 | 270 → 238 | 462 → 389 |
| frame while panning, P50/P95/P99 ms | 17/17/17 | 17/17/17 | 17/17/17 | 17/17/17 | 17/33/33 → 17/17/17 |
| frame while pointing at runs, P50/P95/P99 ms | 17/17/17 | 17/17/17 | 17/17/17 | 17/33/33 → 17/17/17 | 33/67/83 → 17/17/33 |
| page scroll, P50/P95/P99 ms | 17/17/17 | 17/17/17 | 17/17/17 | 17/17/17 | 17/17/17 |
| zoom, median (worst) ms | 33 (34) | 33 (34) → 34 (35) | 34 (51) → 34 (34) | 50 (51) → 33 (34) | 99 (111) → 48 (53) |
| event to screen, ms | 576 → 572 | 422 → 569 | 638 → 543 | 746 → 616 | 1561 → 1326 |
| style and layout for one update, ms | 13 → 3.1 | 41 → 8.1 | 84 → 13 | 151 → 17 | 383 → 51 |
| longest task after loading, ms | 0.0 | 78 → 79 | 152 → 92 | 259 → 120 | 608 → 324 |
| DOM nodes, page | 6351 → 6689 | 19429 → 20366 | 36183 → 37556 | 53302 → 55205 | 116599 → 120640 |
| JS heap, MB | 0.7 | 0.7 | 0.8 | 0.8 | 0.9 |

What made it slow, each measured before it was changed:

- An update put whole new views in place, so the browser styled and laid out everything again. Now
  the page is mended node by node, and the reader's zoom is on the new timeline before it is.
- Asking each scrollable box for its scroll laid out the hundreds in closed folds. They are skipped.
- `:has()` on `<body>` for the theme, and the zoom as an inherited variable, restyled every run on
  each hover and zoom step. The theme is a radio's sibling rule, the zoom does not inherit.
- The filters' `:has()` rules made each change of the page cost about 5 ms in WebKit, 7.5 s for one
  update of 12 lanes. The live page's script takes them out and asks them itself, once an update.
- A running bar moved off the screen too. It moves only while it is seen.

What is left of an update on 50 lanes is mostly reading the new page (about 90 ms), and one update
restyles the whole page when an agent drops out of Activity's filters.

Nothing grows: with an event every 2 s for 300 s the tab's heap went from 1.9 to 2.0 MB on 12 lanes and
from 1.8 to 2.1 MB on 50, its DOM nodes and listeners stayed. On a processor four times slower
(`--throttle 4`) up to 20 lanes pan at a median of 33 ms a frame; 50 lanes drop frames (67 ms) and
show an event after 3.6 s.

Of 1.3:

- At most one sample per period: three tabs write the same 4 samples a minute as one (the hub's
  14 s floor holds it whoever samples). After the last tab the sampler takes 3 more in its grace
  (3 periods), then none.
- Released: a second tab cycle ends at the same 211 handles as the first and within 2 threads of
  it. The first sample loads the hub's readers once (108 to about 210 handles); the extra threads
  are pool threads Windows starts for the sample's reads and ends on its own time. Memory stays
  where the first page put it.
- Pages: about 100 ms with one tab and 190 ms with three (each rebuilds on every change), for
  10 projects. A sample is about 1.5 KB of `hub/samples`, about 8.6 MB a day with a tab open.
- Restart: a new server listens 0.3 s after it starts; a second `--serve` on the same port file
  finds the live one and starts nothing; the idle stop removes the port file.
- The bench (`tests/bench/run.sh`) now compresses the watcher's 300 s sample with its timeline
  and prints the samples written. Its one-minute smoke run went from 1 sample to 5, at 9.9 s of
  CPU before and after (one run each).
- The page's cache: on every task measured, `plan.json` was current, so the in-memory replay did
  not run. Where it does, an append costs about 0.5 ms (the deep copy of the plan most of it;
  about 4 ms for a plan ten times larger), and a whole log of 343 records is walked in under
  2 ms under the cache lock. Neither was changed.

Over 12 hours on the same machine: one server (`--idle-min 120`, `--max-sec` 12 h and 2 min),
one simulated tab that held the event stream and fetched the page on every `changed`, a world of
one project with one task and no file changed but the samples (so every `changed` came from a
new sample), the server process read every 5 minutes (144 readings, the last at 11 h 55 min):

- Memory: private 48 MB after the first page, 49 at 3 h, 50 at 6 h and 51 from 9 h 45 min to the
  end; between 2 h 30 min and 6 h 20 min it moved between 47 and 54 MB. 3 MB in 12 hours, flat
  for the last 2. The working set fell from 59 to 43 MB as Windows trimmed it.
- Threads 6 and handles 220 throughout: 8 threads in the first 10 minutes, 7 for one reading
  twice; handles 219 to 220 from the second reading on.
- CPU: 655 s to the last reading, 55 s an hour (1.5 % of one core). In the last six hours, the
  machine at 3 to 6 % CPU (hourly means), about 41 s an hour (1.1 %); in the first three, with
  other work holding the machine at 29, 92 and 73 %, up to 112 s an hour, and the
  page's 5-minute medians up to 308 ms against about 25 ms otherwise.
- Samples: 2878 in the 12 hours against 2880 expected (12 h / 15 s); every period 14 to 16 s
  (mean 15.01 s, which accounts for the 2), no gap. When the tab closed at 12 h: one more as it
  closed, the grace's 3, then none. 4.2 MB of `hub/samples`, 1.47 KB a sample.
- The tab, to the last reading: 2826 pages for 2825 `changed`, no error and no reconnect. The
  server stopped at its lifetime (`DASHBOARD STOPPED lifetime`, exit 0) and removed its port
  file.

## Usage guard

One set of usage limits for every project and session (the plan's 5-hour and weekly windows for
Claude), kept in `~/.lipok/config.json` and off until the user sets a limit. Its core,
`lipok_usage.py`, is provider-neutral: it keeps the readings of each provider account under
`~/.lipok/usage/<provider>/<account>/`, judges a state from them (NORMAL, WARNING, DRAINING,
PAUSED_USAGE, WAITING_RESET, UNKNOWN, DISABLED) and writes the gate that callers read. Three
callers act on it: the mod `skills/lipok-guard` publishes readings in the sessions Lipok runs, stops
their requests at a limit and resumes each of them once after a confirmed reset; `chunk`, `item`
and `bump` start no new work from DRAINING on; the Manager's watcher holds its batches while the
Manager's account is suspended and resumes the sessions nobody else resumed. A suspension is the
guard's own record, apart from a lane's `paused`, so a lane paused by hand is never resumed by it.
Monitoring calls no model. A request already sent can pass a limit. The contract:
[docs/usage-guard/core.md](usage-guard/core.md); the commands:
[docs/usage-guard/commands.md](usage-guard/commands.md).

## Cost

The Manager wakes only on events — a worker's line or a watch's exit — and reads a few lines each
time; watches cost no tokens while they wait. On a bench of 10 projects × 5 lanes (medians of 3
runs), the one watcher per task (with the workers' `wait-pr.sh` up to READY), against the 1.1.0
per-lane watches it replaced, measured: a memory peak of 1015 MB against 3292, CPU 39 s against
254, 88 processes at once against 336, and no false Manager wakes against 80 (20 steady, 60 on
the timeline). The watcher reads GitHub more, since a READY PR is read every minute: 1080 times an
hour against 960 in the steady phase, 955 against 547 over the timeline. At 10 projects × 50
lanes the watcher alone (no 1.1.0 baseline: it does not fit the machine) peaked at 1064 MB of
memory and used 46 s of CPU, with no false wakes. Method, machine and noise: `CHANGELOG.md`
(1.2.0) and `tests/bench/run.sh`. Workers spend their turns on coordination. Executors do the bulk
of the tokens.

`lipok.py usage <task> --manager <the Manager's working directory>` measures the split from the
transcripts on disk, with no model call: manager, worker (own turns) and executors, each with a
share of relative cost, and a `COORDINATION` percentage. Its lines go into `final.md` with the
task's metrics: time from deployment to the last merge, PRs merged, and minutes lanes waited on
merges and decisions.

## Limits and assumptions

- **Only the human merges** (unless the project's rules let the Manager), and each lane has one
  open PR at a time: the task moves at the merge pace.
- **One level of coordination**: lanes are flat under one Manager, with no tier in between.
- **The Claude Code desktop app is required** for its session tools (`start_session`,
  `get_session`, `list_sessions`, `SendMessage`, `PushNotification`). It starts sessions only on a
  turn the user began, so lanes are deployed and replaced on the user's turn.
- **GitHub only**, through `gh`.
- **Developed on Windows with Git Bash.** The scripts are bash and Python; other platforms should
  work but are less exercised.
- **Multi-lane runs are not yet exercised live.** A single lane has run end to end on a real
  project; the cut, `cut-check` and parallel lanes are implemented and script-tested only.
- **A worker's context over a long chunk** is kept small by short chunks and fresh executors; how
  many items one worker holds well is still being measured.
