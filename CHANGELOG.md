# Changelog

## 1.5.0 — 2026-12-22

The dashboard redesigned around the work in progress: an execution timeline where every lane runs
beside `main` and each merge is a leaf on it. Design: [docs/architecture.md](docs/architecture.md),
"Dashboard".

### Dashboard
- Eight views: Now, Inbox, Analytics, Tasks, Agents, Activity, Projects and Resources, plus a view
  per task. Overview's parts are in Now (the working task and the first decisions), Inbox (all that
  waits for you, inactive tasks apart), Tasks (every open task) and the sidebar (the machine and the
  subscription limits).
- The execution timeline: runs with their waits, full gates and merges, CPU and memory under them.
  The served page zooms, follows the present, fits the window, fills the screen, shows a run's
  details on hover and draws what a chosen run needs and unblocks; keys do the same. Readable from
  one lane to fifty; on a phone it is a list of runs that opens to the full drawing.
- Plan items done and PRs merged are two figures.
- An update mends the page in place: what did not change stays the same element, and the timeline's
  zoom, place and chosen run are kept besides the view, filters, folds and scroll. A failed update, a lost connection and the
  way back are said on the page.
- Session ids are short in Agents and Activity, longer where two would look alike; the whole one is
  one click away, with a copy button on the served page.
- On a phone the bar is Now, Inbox, Tasks, Agents and More, with nothing to scroll sideways.
- Now's head counts the active lanes by state and lists them on demand; where an agent's state was
  read from is under Details.
- A new look in both themes, with text contrast of WCAG AA, 44 px targets on a phone and no motion
  when the system asks for less.
- No absolute path of the computer on the page or in the saved file: the user's folder is written
  `~`, of another path the last name stays. The page's note says when it was built and that it is
  read-only.
- Unchanged: `--html` is one file with no script and no request; `--serve` listens on 127.0.0.1 with
  a token and only reads; no dependency.

### Tests
- `tests/dashboard_browser.cjs` checks every view in Chromium, Firefox and WebKit at six window sizes and both themes on
  homes of 1 to 50 lanes, and the live page through an error and a lost connection; it needs
  Playwright, which only the tests use. `tests/dashboard_home.py` makes the homes and
  `tests/bench/dashboard.cjs` compares two versions of the page; `tests/bench/timeline.cjs` measures
  the timeline on 1 to 50 lanes: frames, zoom, updates, long tasks and memory.

## 1.4.0 — 2026-12-22

The usage guard: one set of usage limits for every Lipok project and session, kept in
`~/.lipok/config.json`. Near a limit Lipok starts no new work; at the limit the sessions it runs make
no new model requests; after a reset that a newer reading confirms, each stopped session is told once
to go on, but for a lane paused by hand, a session whose last turn you stopped (Stop, Esc), which
its mod does not wake (you write in it, or a task's watcher has the Manager tell it 10 minutes
later), and, with `auto_resume` off, every session until `usage-guard resume`.
**It is off until you set a limit**, and an install or an update never turns it on.
Watching the usage calls no model. **It is not strict:** a request already sent when a limit is
reached is still finished, so the use can pass a limit a little. Contract:
[docs/usage-guard/core.md](docs/usage-guard/core.md); the commands:
[docs/usage-guard/commands.md](docs/usage-guard/commands.md); the mod:
[skills/lipok-guard/README.md](skills/lipok-guard/README.md).

### Usage guard: the core and its commands
- `lipok_usage.py` (standard library only), provider-neutral: settings in `config.json`'s
  `usage_guard` object (no file is off; unknown fields are kept; a file that cannot be used is an
  error, never "off"), readings per provider account under `~/.lipok/usage/<provider>/<account>/`
  (the account only as a hash), seven states (NORMAL, WARNING, DRAINING, PAUSED_USAGE,
  WAITING_RESET, UNKNOWN, DISABLED) and `gate.json`, what a caller may do now. Providers are
  declared records: `claude`, and `simulated` for tests; any other is "not supported" and never a
  number. A new one is one file beside the module.
- Readings: the newest of each source, never summed, the highest fresh one counts; a later reset
  starts a new window. A suspension ends by a reset that a newer reading confirms (after
  `resume_delay_minutes`, 5 by default), a raised or removed limit, `disable`, or a resume by hand;
  never by time, stale data or a broken file. One caller at a time hands out the resumes
  (`resume_claim`, `resume_take`); a session whose lane is paused by hand is left alone.
- `lipok.py config show|set` and `lipok.py usage-guard set|enable|disable|status [--json]|resume`
  for people: `usage-guard set --5h 90 --weekly 95` sets the limits and, the first time, turns the
  guard on (not after an explicit `disable`); `status` only reads and never shows an old figure as
  today's; `resume` ends a suspension by hand and is refused while a fresh reading is at a limit.
- `lipok.py usage-guard publish|stopped|claim|take` for callers outside Python: one JSON object in,
  one JSON line out; a busy lock is waited for 2 seconds, then refused `locked`.

### Usage guard: the mod
- `skills/lipok-guard`, a Claude Code mod (plain JavaScript, no npm): in the sessions Lipok runs it
  publishes readings after the model's answers and from an idle timer (the desktop app's
  `get_usage`), starts no new subagent from DRAINING on, and at a limit answers each request of the
  session and of its subagents itself, so none is sent. Only a turn the user starts in the
  Manager's session passes. It reports the session stopped and wakes it once after the reset.
  `/lipok-usage` shows the state from files alone. Sessions Lipok does not run are never touched.
- Tried live once, in a Manager's session in the desktop app on Windows; the README lists what was
  seen and what was not.

### Launch gates and the Manager's watcher
- `lipok.py chunk`, `item` and `bump` ask for the gate of the account the lane's worker runs on and
  refuse new work from DRAINING on: one `REFUSED usage-guard: …` line, exit code 5, nothing
  written; `--force` does not pass it. Usage not known, or a fault of the guard: one `WARNING
  usage-guard: …` line on stderr, and the command goes on. No other command asks, so finished work
  is still reported and merged.
- `lipok_watch.py` holds its batches while the Manager's account is suspended, then sends one batch,
  with `USAGE-RESUME <session>` for each session of the task that nobody resumed within 10 minutes
  of the end. The quiet and stall clocks start again at the end of a suspension.

### Installer
- `install`, an update, `doctor` and `uninstall` handle the third folder, `lipok-guard`: copied
  last, removed first, each folder recognized by its own mark. A `lipok-guard` folder that is not
  Lipok's stops them before they change anything. `doctor` says whether the `claude` command is new
  enough for mods, whether the mod is installed and its files are there, and that an open session
  loads it after a restart or `/reload-plugins`. No command writes the user's settings, hooks,
  plugins, status line or `CLAUDE_CODE_PLUGIN_DIRS`, and `config.json` and `usage/` are kept.
- Both installers recognize the package's own folder through links, junctions, short names and
  letter case, before they create or remove anything, and `uninstall` refuses it too. An update
  makes the new copy first and puts the old skill back when a step fails; on Windows it is refused
  while a bash script of the installed skill runs (#113).

### Role texts
- SKILL.md: exit code 5 of `chunk`, `item` and `bump` (`hub run`'s own 5 stays `TIMEOUT`), the
  usage guard's commands, `USAGE-RESUME`; a lane item's line names its plan item by whole title or
  by id right after the slug, and a stage no brief names is merged with its last sub-item.
- manager.md, "Usage limits": the user's limits go in as numbers; a held launch waits in the
  background with no model call; "pause" writes `paused=yes` before `PAUSE`, and the guard never
  resumes such a lane; when no live mod publishes after a reset, only `usage-guard resume` ends the
  suspension, which the Manager tells the user. After a restart a held lane's wait starts again
  only once `paused` is cleared, never as a second wait, and a free lane among them gets the next
  chunk on its exit.
- lane.md and manager.md, "Resume": a lane paused by hand gets no `RESUME` when a limit timer, a
  stall timer or a `USAGE-RESUME` comes; the user's "resume" acts on what they left.
- lane.md, worker.md, item.md, lipok-task: what each role does on a refusal, on `USAGE-RESUME` and
  during the watcher's silence; the phrases for limits ("set the limits to 90/95", "usage status").

### Dashboard
- A Subscription usage section on the Resources view: one panel per account with its state and
  reason, each window's use, limit, thresholds and reset countdown (a figure only from a fresh
  reading), the suspension and the sessions still to resume; one Overview line while an account is
  not NORMAL or DISABLED (#106).
- The sessions and projects a suspension affects, each session's state from the registry, and the
  history of suspensions and resumes (#107).
- The turn-on hint (`usage-guard set …` when never set, `enable` after a `disable`), a passed reset
  time read as passed, sessions to resume also on a normal or disabled account, and ended sessions
  not counted (#110).

### Fixes
- `wait-pr.sh` reports CI events again with gh 2.106.0: gh's stderr hint no longer becomes the PR's
  state (#116).
- A lane item led by its plan item's id (`5.1: …`) now links to it, so its PR merges it in the plan;
  `item` and `CHUNK_DONE` say what would link and what stays unmerged; a stage no brief names is
  merged with its last sub-item (#117).

### Known limits
- **The guard is off until you set a limit.** Upgrading leaves it off.
- **Requests already in flight** when a limit is reached are finished, so the use can pass a limit
  a little. Do not set a limit at 100.
- **A turn that fails at the provider's own limit** before the guard has a reading was not stopped
  by the guard, so nothing wakes it.
- **Not every stopped session is told to go on:** a lane paused by hand stays paused; a session
  whose last turn you stopped (Stop, Esc) is not woken by its mod: it waits until you write in it, or
  in a task until the Manager tells it 10 minutes later; with `auto_resume` off nothing goes on after
  a reset until `lipok.py usage-guard resume`.
- **No live mod after a reset** (a terminal, a switch of accounts): the suspension does not end by
  itself; `lipok.py usage-guard resume` ends it.
- **A `lipok-guard` folder that is not Lipok's, or one that is empty,** in the skills folder stops an
  update and an uninstall of the two skills as well. Move it out of the skills folder, or delete it
  if you do not need it, then run the command again.
- **Untested:** macOS, Node 18, and a live session that loads the mod after an install.

### Documentation
- `docs/usage-guard/`: `core.md` (the contract, its callers in Lipok, known limits),
  `commands.md` (the commands people type) and `spike.md` (what a live session showed of the mod
  API).
- README: the usage guard's status line, "Usage limits", the Install section for the mod, and the
  Layout with `skills/lipok-guard`, `lipok_usage.py` and `docs/usage-guard/`. CONTRIBUTING:
  `usage.sh`, `guard.sh` and the acceptance cases in the test list. `docs/architecture.md`: two
  skills and a mod, and a "Usage guard" section. `docs/state/schema.md`: a session record's optional
  `provider`.

### Tests
- `tests/usage.sh`: the core, the commands for callers and for people, with the examples in
  `tests/fixtures/usage/`. `tests/guard.sh`: the mod in a stand-in of Claude Code.
- `tests/acceptance/cases/usage-guard.sh`: the whole flow with the simulated provider, from the
  limits set as numbers to the launches allowed again after one resume per session; and in homes
  of their own, the delay after a reset, no reading after it, `auto_resume` off, `disable` and a
  provider with no adapter. `install-links.sh` and `install-guard.sh`: the installers.
- `tests/run.sh`: the launch gates, and phrase checks of the role texts and the guard's docs.
  `tests/watch.sh`: the watcher's hold and resume on a simulated clock.

## 1.3.0 — 2026-12-14

The dashboard rebuilt as five views with themes, a phone layout and a page that updates in place,
on a machine history the resource hub now keeps: samples split by category, kept 31 days, read
back as bounded series and written by one sampler per machine, which the Manager's watcher and the
dashboard's server feed. Design: [docs/architecture.md](docs/architecture.md), "Dashboard"; the
hub's side: [docs/resource-hub/architecture.md](docs/resource-hub/architecture.md).

### Resource hub
- `hub sample --categories` (and `take_sample(categories=True, home=…)` in process) adds a
  categories block: every process in exactly one of `hub-builds`, `docker`, `lipok-dashboard`,
  `lipok-watchers`, `lipok-hub`, `claude-desktop`, `claude-code`, `java-gradle`, `wsl` and `other`,
  with its count, working set, private working set and commit, and CPU percent of the machine
  where measured (a category with nothing measured has no `cpu`); a `lipok` object sums Lipok's
  own three.
- Samples are kept 31 UTC days (`LIPOK_HUB_SAMPLE_DAYS`, 1 to 3650; a bad value keeps 31 and says
  so in a `NOTE` line); only `YYYY-MM-DD.jsonl` files of `hub/samples` are pruned.
- `read_series(home, since, fields, points, agg="max", now=None)` reads dotted fields back as
  thinned series with their gaps marked, reading only the day files of the window.
- `sample_once(home, min_interval_s=10, …)` takes, appends and prunes one sample under the
  machine's sampler lock (`hub/sampler.lock`) and a rate floor; it never waits, never starts a
  process and is safe from threads, so several callers give one sample per period. `hub sample`
  takes the same lock with no floor and ends `REFUSED another sampler holds …` (exit 4) while
  another sampler holds it.

### The Manager's watcher
- A running watcher samples the machine through `sample_once`: after its first poll, then every
  300 s, with a 290 s floor. Its registry record gains `sampling` (`on`, `every_s`, the
  `written` / `locked` / `rate` / `error` counters, `last`, `last_at`, `last_ms`, `last_error`).
  `watch --once` and an `arm` that finds a running watcher take none; `LIPOK_WATCH_SAMPLE=0`
  turns it off (`LIPOK_WATCH_SAMPLE_S` sets the period, for tests).

### Dashboard
- Five views in a sidebar (a bar across the top on a phone): Overview, Projects, Agents, Activity
  and Resources, plus a view per task; dark, light and System themes; views, filters and the theme
  on radio inputs and CSS, so the static page still needs no script. Every fold has an id from
  what it shows and every filter an id from a name, and a link into another view is a label for
  its radio.
- Overview: the counts, "Needs you", a machine strip and a tile per open task. "Needs you" is
  grouped by project and task, and a task quiet for more than 72 hours folds into one "abandoned
  task?" line; in a task with recent activity nothing folds.
- Task states: Running, Waiting for CI, Waiting for resources, Waiting for review, Blocked,
  Stalled (`stall-check`'s rule from the files), Stale, Ready to close, Idle, Completed, else
  Unknown, in seven pill colours (the three Waiting states share one).
- Projects by repository with completed tasks under History; a view per task with its whole plan
  tree, per-item working time and attempts (from the status events), who is working, its events
  and history.
- Agents: per task the Manager, its workers and their executors, each with its state and what it
  waits for, "no data" where the files cannot tell; the watcher apart.
- Activity: the newest 200 events across the tasks, filtered by project, task, agent and type
  (`lane.*` and `watch.*` events have types of their own).
- Resources, in place of the machine panel: CPU, memory, disk and Lipok's overhead as tiles, CPU
  and memory charts for 1 h, 3 h, 24 h and 7 days where the samples cover them (a stretch with no
  sample a gap, never 0), the processes by category, the hub's builds and free space per drive.
- A share above 0 shows "<1" and one below 100 ">99", the bar agreeing; a filter that leaves a
  view empty shows "nothing matches this filter".
- The served page no longer reloads: on a change its script fetches the page and swaps the content
  in place, keeping the view, theme, filters, open folds and scroll.
- While a tab is open, `--serve` samples the machine every 15 s (a 14 s floor) through
  `sample_once`, and stops 45 s after the last tab; `LIPOK_DASHBOARD_SAMPLE=0` turns it off
  (`LIPOK_DASHBOARD_SAMPLE_S` sets the period, for tests). An open tab is never idle for
  `--idle-min`; a tab that only held its event stream used to count as idle.
- One server per port file: a second `--serve` that finds the first answering starts nothing,
  prints its `DASHBOARD SERVE` line and `DASHBOARD LIVE <port file>`, exit 0; when the first is on
  another `--port`, or does not accept one of the second's `--allow-host` names, `REFUSED`, exit 4.
- `--port N` serves on a fixed port (taken: `REFUSED`, exit 4, never another port) and
  `--allow-host NAME` (repeatable) accepts NAME in the Host header besides 127.0.0.1 and
  localhost, the token still required and the bind still 127.0.0.1 only: for a proxy on the same
  machine such as `tailscale serve`.
- The served page's cache walks and replays only the records appended to a log, and reads a
  samples file again only when it changed (a week of 15 s samples: the static page 5.9 → 1.9 s).

### Documentation
- README: a "Why Lipok" section for a first visit, and screenshots of the dashboard (Overview,
  a task view, Resources, a phone) taken on a made-up project, under `assets/dashboard/`.
- README: the five views, the task states, server sampling, and "Phone through Tailscale" with
  the exact `tailscale serve` commands.
- `docs/architecture.md`, "Dashboard": the views, states, "Needs you" and its fold, stable ids,
  the in-place update, sampling and the stops; "What the served page costs" with the measured
  figures and a 12-hour run (memory, threads, handles, CPU and samples over the whole run).
  `docs/resource-hub/architecture.md`: the categories block, retention, `read_series`,
  `sample_once` and its lock, and who samples.

### Tests
- `tests/hub.sh`: the categories rules, retention and pruning, `read_series`' bounds, thinning and
  gaps, and `sample_once`'s lock, floor, takeovers and threads, with an audit hook that records
  every process start.
- `tests/hub.sh`'s `dashboard-help` check pins the help's idle clause (an open tab is never idle)
  and fails if the old wording comes back.
- `tests/watch.sh`: the watcher's sampling, its record and `LIPOK_WATCH_SAMPLE`.
- `tests/dashboard.sh`: the views, filters, the in-place swap (its script run in Node against a
  small DOM), the sampler, one server per port file, `--port` and `--allow-host`.
- `tests/acceptance/overhead.sh <dir> --parts served` measures the served page from outside: idle,
  one and three tabs, after the tabs close, the idle stop, a restart and a second `--serve`. The
  bench compresses the watcher's sample period with its timeline and prints the samples written.
- The dashboard checks that read a stalled lane's quiet time from a fixture stamped at the
  script's start match it to the hour, so a loaded machine no longer fails them.

## 1.2.0 — 2026-12-11

An execution state for every task, a dashboard that reads it, and one watcher per task in place of
the Manager's per-lane watches. The commands that change a task now also record it in an
append-only task log; their output and exit codes are unchanged. The protocol changes for the
Manager and the worker are in `skills/lipok`; a task started under 1.1.0 is migrated into the log
on its first touch. Design: [docs/architecture.md](docs/architecture.md); the log's contract:
[docs/state/schema.md](docs/state/schema.md).

### Execution state
- `lipok_state.py`: each task's append-only `events.jsonl` (schema 1, a closed and additive event
  vocabulary) and the `plan.json` snapshot replaying it gives, plus one `sessions/<id>.json` per
  Lipok session. The read side skips and counts torn, invalid and other-schema lines; replay is
  deterministic and byte-stable.
- The write side (`emit`, `import_plan`, `add`, `set_status`, `rebuild`, `migrate`) works under
  `plan.json.lock` and replaces `plan.json` atomically; `emit`, `add` and `set_status` check each
  event against the state before it (the transition rules) before they append. An event's optional `key` makes a second write of the same
  command append nothing (`DUPLICATE`). `plan.json` records the log offset it was replayed to, so
  a writer reads only the bytes after it; a snapshot that does not match falls back to a full
  replay. Past 8 MiB the live log is sealed as `events.<n>.jsonl`, and readers read the segments in
  order as one file.
- Checklist import: numbered sub-items whose parents are missing get them made up (named in
  `plan.imported`'s `synthesized`); a checklist whose numbers repeat is read in file order
  (`ids: "file-order"`).
- `migrate R T` builds the log and `plan.json` of a task that ran under 1.1.0 from its plan,
  briefs, chunk plans, lane states, reports and booked PRs, each record keyed `migrate:…`; the
  1.1.0 files are only read. A task whose plan file is gone is migrated from its briefs.
- `session_register`, `session_seen` and `session_ended` write a session file under its own lock
  and append `session.registered`, `session.seen` (only after an hour's silence) and
  `session.ended`.
- `lipok.py` keeps the session files: `task-set manager=<id>` registers the Manager (in the
  folder it runs in), the `set` that gives a lane both `worker` and `worker-dir` registers its
  worker, every `line` the Manager stamps marks the lane's worker and the Manager seen (`ANSWERED`
  the Manager only; a `LATE` line nothing), and `task-close` ends every session of the task. An
  ended session stays ended; a replaced worker or Manager is ended at `task-close`.
- `line DECISION|BLOCKED` records `item.decision` / `item.blocked` for the lane's item (an item
  key) or for the brief's items that are out (a chunk key or none), and `line ANSWERED` puts each
  waiting item of the lane's chunk back in work (`item.answered`, or `item.handed_out` for one
  nobody started). A `verify-pr --lane` on the same head after an answered `BLOCKED` records the
  item ready again (`ready:<pr>:<sha>#<n>`).
- History events `watch.notified` and `watch.acked` record the watcher's wake-ups and their
  acknowledgements; replay counts them and changes nothing else.
- `lipok.py` records its changes in the task log: `task-new` (`task.created` and the plan's
  import; the plan path stored absolute), `task-close`, `chunk`, `item`, `bump`,
  `verify-pr --lane` (`pr.verified`, `item.ready`), `book` (`pr.merged`, `item.merged`),
  `gate-run` (`gate.passed` / `gate.failed`) and `line … CHUNK_DONE` (`chunk.done`), each with an
  idempotency key. A refusal or an error of the engine is one `STATE <what>: <reason>` line on
  stderr; stdout and exit codes are unchanged. `task.json` is written under `lipok_state`'s lock.
- A lane item is a sub-item of the brief item it works in (`item-added:<chunk key>/<slug>`), so
  its PR readies and merges that piece only. `line … CHUNK_DONE` merges each brief item whose
  sub-items are all merged or dropped, with the PR of its highest-numbered merged sub-item; one
  that is not finished stays, and a `STATE` line names it. A lane item dropped through its lane
  state drops its sub-item.
- `book` of a PR that several unfinished items carry (a migrated 1.1.0 checklist line annotated
  with the PR its chunk's line carries too) merges the lane's item of them (when its lane state
  names the PR), else the one that is a sub-item of all the others; the other carriers stay as they
  were, and two unrelated carriers stay unmerged, with a `STATE` line naming them.

### The live plan
- `lipok.py plan show [--item ID | --chunk K<n>] [--json]` and `plan next [--json]` read the
  task's plan (`PLAN <task> … version=<n>`, `NEXT <task> <n>[: <ids>]`) and write nothing; on a
  current `plan.json` they do not load `lipok_state.py`.
- `plan add --parent <ID|-> "title" [--deps a,b] [--key K]` adds an item (`ADDED <id>
  version=<n>`); the same command again adds nothing (`ALREADY ADDED <id>`), and a title added
  again on purpose takes its own `--key`. `plan set <ID> working|blocked|decision|dropped` sets
  one of those statuses by hand (`SET`, or `ALREADY <STATUS>`); `pending`, `handed_out`, `ready`
  and `merged` are refused, naming the command that sets each. `plan import [--plan FILE]` gives a task its log: a 1.1.0 task is migrated, a
  log with no plan imports the checklist (`MIGRATED`, `IMPORTED`, `ALREADY IMPORTED`). `add`,
  `set` and `import` take `--role` and `--session`.
- The marks of the checklist `task.json` names (the one the task imported) follow `plan.json`: `[ ]` pending, `[~]` handed out,
  working, blocked or decision, `[>]` ready, `[x]` merged; a dropped item keeps its mark. Every
  command that records a status change renders them, and `plan render` does it on demand
  (`MARKS <task> <file> set=<n> kept=<n> left=<n>`). Only mark characters change (line ends, a
  BOM and every other byte stay); the file is written atomically, only when a mark changes, and
  never created; a line whose title is no longer its item's keeps its mark and is named in a
  `STATE marks:` line. A failure to render never changes the command's result.
- `plan add` writes the new item's line into that checklist (under its parent, in its siblings'
  form; only that line is added, line ends and a BOM kept, written only when it reads back as the
  item), so it is marked like any other; the same add again writes nothing, or the missing line.
- `crlf-replace.py`'s exactly-once edit is also a function `lipok.py` calls; its command line
  and output are unchanged.

### The Manager's watcher
- `lipok_watch.py watch --repo R --task T --session S [--lanes 1,2] [--resume [--ack <seq>]]
  [--adopt] [--every S] [--hours H] [--record-every S] [--once]`: one watcher per Manager session
  and task, run in the background. It ends on the first poll with something to act on, with one line
  `WATCH <seq> <subject>:<EVENT> <ref> · …` (exit 0), or `WATCH END stopped | hours <H> | once`,
  or `ERROR <reason>` (exit 2).
- Subjects: `lane<N>` — the worker's transcript and its subagents' (`SESSION-LIMIT`,
  `SESSION-ERROR`, `SESSION-QUIET`, `SESSION-GONE`, `watch-session.sh`'s rules), the stall rule
  (`STALL-QUIET`, `STALL-LOOP`, `stall-check`'s), and lines the worker's files show but the
  Manager never stamped (`UNSEEN-READY`, `UNSEEN-DECISION`, `UNSEEN-BLOCKED`,
  `UNSEEN-CHUNK_DONE`), with no report while a live executor, gate run, lock or hub job explains a
  quiet lane; `pr<N>` — every PR a lane names that is not booked, all read in one
  `gh api graphql` call per read (every 60 s while one is READY, 300 s otherwise, with backoff and
  rate-limit waits): `MERGED`, `CLOSED`, `NOT-FOUND`, and `CI-FAIL`, `CI-GREEN`, `CI-MISSING` for a
  READY PR; `github:ERROR <reason>` while GitHub cannot be read, the lanes still watched.
- Quiet when nothing is wrong: no quiet or stall report while the worker waits on its PR watch (the
  lane-state's `watch`, for at most `wait-pr.sh`'s 12 hours), on a lock run of the lane still in a
  lock's queue, or on a gate run that prints nothing while its `gate-run/<job>` lock run lives; no
  `SESSION-*` event for a lane whose chunk is `DONE` or `DROPPED`; and `WATCH END hours` only when
  no lane works and no PR waits to be booked (otherwise the clock starts again).
- Each notification once, on time, with its report: a part may end in `report=<path>` (the item
  report of `STALL-LOOP`, `UNSEEN-*` and `pr<N>` events; parts without it still parse); a
  `pr<N>:MERGED -` stays `-` when the merge commit appears later; a `github:ERROR` ends only after
  3 good reads over 10 minutes, so one that flaps is notified once; an `UNSEEN-DECISION` or
  `UNSEEN-BLOCKED` raised after READY comes on the first poll, not 10 minutes later.
- A durable cursor per Manager session and task: each batch is appended to the task log as
  `watch.notified` before it is printed, `--resume --ack <seq>` appends `watch.acked` and re-arms,
  a batch not acknowledged is printed again with the same seq, and a state is notified once while
  it stands. A watcher killed at any step loses no notification and logs none twice; one it
  never saw acknowledged is printed again, with the same seq.
- A registry under `<LIPOK_HOME>/watchers/` (PID, process start time, memory, CPU, counters):
  `ERROR duplicate …` for a second watcher of the same session and task (`--adopt` takes it over),
  `list` (`WATCHERS <n> live=<a> dead=<d>`) and `stop --repo R --task T` (`STOPPED <n>
  reclaimed=<m>`), always by identity, never by name.
- The watcher's life follows the task's: `lipok_watch.py arm` (the options of `watch`) starts one
  unless a live watcher of the task runs, and then only names it (`WATCH RUNNING <id> pid=<pid>
  session=<s>`, exit 0); `lipok.py task-close` stops the task's watchers by identity (`STOPPED` /
  `RECLAIMED <id> pid=<pid>` before `CLOSED`, each recorded once in the task log as the history
  event `watch.stopped`; a failure one `STATE watch:` line); a watcher whose task is closed ends
  on its next poll with `WATCH END closed`.
- A `hub run` still waiting for admission keeps its lane from being reported quiet: its hub queue
  entry now carries `output` (the job's output path, as the ledger entry has it once admitted),
  and the watcher counts an entry whose `output` lies in the lane's chunk folder while the hub
  itself would keep it (`lipok_hub.waiter_kept`: owner alive, or not provably dead with a
  heartbeat within 300 s). An entry without the field is read as before and ties no lane.
- `tests/bench/`: the watcher against the 1.1.0 watches on a synthetic machine with a fake `gh`: one
  worker and one executor transcript per lane, `--lanes N` working lanes past the 5 scripted ones,
  `--baseline-ref` to run the baseline from a tag's own scripts (`git archive`), `--configs` to run
  one configuration alone. CI runs the bench's `--self-test` and `--smoke`; the full run is by hand.
- Measured with `tests/bench/run.sh` on Windows 11 (build 26300), a 6-core / 12-thread Intel Core
  i7-9750H, 32 GB RAM, Python 3.14: 5 steady minutes at real scale, then the scripted timeline
  compressed ×10; each run 3 times, the median given with the min–max of the 3 as noise.
  - 10 projects × 5 lanes (100 agents), the v1.1.0 watches (`--baseline-ref v1.1.0`) against the
    watcher with the workers' `wait-pr.sh` up to READY: memory peak 1015 MB (1007–1064) against 3292
    MB (3288–3294), average 903 MB (903–904) against 3244 MB (3242–3245); CPU 39 s (38–43) against
    254 s (245–280); processes at once 88 (87–94) against 336 (335–337), started 850 (849–850)
    against 9247 (9242–9250); Manager wakes in the steady phase 0 against 20, all false. On the
    timeline 50 wakes, all news, against 100 with 60 false and every unseen line missed. Detection,
    real-equivalent seconds, worst of the run (median of 3): error 152 against 151 (within noise),
    quiet 14 s past the window against 3, CI 59 against 172, merge 88 against 168, unseen 33 past
    the window (one run 36, over its 35-s target) against never; the 1.1.0 session watch cannot be
    compressed, so its error and quiet figures are real seconds on a 2-minute quiet window. GitHub
    reads stay higher: 1080 an hour (1068–1080) against 960 steady, 955 (954–965) against 547 over
    the timeline, since a READY PR is read every 60 s.
  - 10 projects × 50 lanes (1000 agents), the watcher alone: no 1.1.0 baseline (does not fit the
    machine). It counts false notifications and cost, not detection of events beyond lanes 1–5
    (lanes 6–50 work and carry no event). Memory peak 1064 MB (1056–1073), average 906 MB (905–906);
    CPU 46 s (46–48), of it the watchers' own 16 s (14–16) against 9 s (9–11) at 5 lanes; processes
    at once 92 (91–92); GitHub 1020 reads an hour (972–1044); 0 steady wakes, and on the timeline 50
    wakes, all news, 0 false. Detection: error 151, CI 60, merge 94 (88–94), unseen 34 past the
    window (one run 37, over its 35-s target), quiet 32 past the window (20–39; one run over its
    35-s target).

### Protocol
- The Manager arms ONE watcher for the task (`W` beside `A` in the scripts' variables) instead of
  `watch-session.sh` and `stall-check --watch` per lane, with `lipok_watch.py arm` on every
  (re)start (`WATCH RUNNING`: one runs already; a Manager that did not arm it since its own (re)start adds `--adopt`),
  acts on every part of a `WATCH` line, then re-arms with `--resume --ack <seq>`. `task-close`
  stops it at the task's end; the Manager stops it itself only to pause.
- The worker keeps `wait-pr.sh` for its PR until READY. After READY it watches nothing: the
  Manager books the merge from its watcher's `pr<N>:MERGED` and sends `MERGED <key>`; the worker
  records it and answers `MERGED <key> — <report>`. CI news on a READY PR is the Manager's, who
  runs `verify-pr --lane` again.
- A `BLOCKED` after READY is written to the worker's lane state (`status=BLOCKED`) and the report's
  `STATUS` before the line is sent, so the watcher reports it as `UNSEEN-BLOCKED` if the line is
  lost.
- `watch-session.sh` and `stall-check --watch` still ship; the protocol no longer arms them.
- `verify-pr --lane` refuses a lane whose chunk is BLOCKED or DECISION, or whose lane-state is not
  REVIEWED under the report's `KEY:`, and `VERIFY OK` prints the full head sha; the new `merge`
  command re-checks all of it, merges with `gh pr merge --squash --match-head-commit <sha>`, then
  books. Where a project's rules let the Manager merge, it merges only with `merge`, never with
  `gh pr merge` by hand.
- An answer to a `BLOCKED` after READY that keeps the PR sets `pr-status=REDIRECTED`; the worker
  sets `REVIEWED` and sends `READY` again, also when the PR stays as it was, and the Manager
  verifies it anew then.
- Nobody marks the task's plan by hand: the commands render the marks, items are added with
  `plan add` and statuses no command sets go through `plan set`, and a note on an item is a line
  of its own under it. A chunk's own `plan.md` stays the worker's, marked by hand.
- The Manager's status reads the last line of `plan show` instead of the optional `plan-status`
  skill.
- What to do when `CHUNK_DONE` leaves a brief item open, and how a replaced worker's lane state is
  set in one `set`. The watcher's text matches its current rules (above).
- A PR branch behind its base merges `origin/<base>` in with a merge commit, never a rebase.
- The worker records `status=REVIEWED` before it sends `READY`, so the watcher sees a lost
  `READY`.

### Locks
- A `lock run` waiting behind a release no longer dies with `ERROR FileNotFoundError` when the
  holder file is removed between its check and its read: a holder file gone mid-read counts as
  no holder (`? (no holder file)`), and the waiter takes the lock or waits on. In that race
  `lock show` prints `? (no holder file)`, and `lock acquire` / `lock release` answer `HELD` /
  `REFUSED … ? (no holder file)` (exit 4) instead of `ERROR FileNotFoundError` (exit 1).

### Hub sessions
- `hub sessions [--all] [--stale-min N] [--json]` lists the Lipok sessions under
  `<LIPOK_HOME>/sessions`: active, stale (`last_seen` older than 360 minutes by default) or ended;
  unusable files as `SKIPPED` with the reason. Last line `SESSIONS shown=<n> active=<a>
  stale=<s> ended=<e> skipped=<k> stale_after=<m>m`. `hub status` gains a line
  `sessions: active=<a> stale=<s> ended=<e> stale_after=<m>m` and a `sessions` key in `--json`.

### Dashboard
- `lipok_dashboard.py`, reached as `lipok.py hub dashboard`: `--html --out FILE [--repo R]
  [--task T]` writes one self-contained page of the projects, their tasks and plans, the
  sessions and the machine (`DASHBOARD <FILE> tasks=<n> sessions=<m>`). It reads only: no process
  started, nothing written under `<LIPOK_HOME>`, `plan.json` never written.
- "Needs you" first: plan items in decision or blocked, chunks and lanes that say `DECISION` or
  `BLOCKED`, stalled lanes (`stall-check`'s rule from the files), lost sessions, finished and idle
  tasks, each with the answer it waits for. Each task has a state (Running, Waiting for CI,
  Waiting for resources, Waiting for review, Idle, Blocked, Stale, Completed, else Unknown) with
  the rule that gave it, a "Now:" line, a chip per lane, progress over the plan's leaves, the plan
  tree with each item's events, and who is working (Manager, workers, executors, the watcher).
  Sessions are grouped active, paused, lost and ended. The machine panel shows the hub's jobs,
  the newest sample, the watchers' own memory and CPU, and a table of the watchers. Every value
  shown goes through a redaction filter for secret-looking text.
- The page: a summary bar, filters by project and state, task cards that open into their plan
  tree, completed tasks one line each, light and dark, nothing loaded from outside.
- `--serve [--idle-min N] [--max-hours N] [--port-file FILE] [--repo R] [--task T]` serves the
  page on 127.0.0.1 with a random token (`DASHBOARD SERVE http://127.0.0.1:<port>/?t=<token>`; 403 without it, 400 for
  another Host, 405 for another method) and reloads it when the files it reads change. It stops on
  Ctrl-C, after `--idle-min` minutes (default 30) with no page request — an open tab that only
  holds its event stream is idle —, after `--max-hours` (default 12), or once every task it shows
  is closed, after one of them was seen open: `DASHBOARD STOPPED interrupt | idle | lifetime |
  closed`.

### Tests
- `tests/state.sh`, `tests/dashboard.sh` and `tests/watch.sh`, each a CI step on Ubuntu and
  Windows, and the watcher bench's `--self-test` and `--smoke`. The dashboard's serve checks
  rewrite `task.json` as the commands do (a temporary file, then a replace), which removes a flaky
  closed-task check on Windows.
- `tests/run.sh` covers the session registration and wait lines, the lock holder race (a release
  made to land between the look and the read), the `plan` commands and the marks; its
  instruction-phrase checks pin the protocol's new sentences to the scripts' own text.
- `tests/acceptance/run.sh`, a CI step on Ubuntu and Windows: whole flows of the roles through the
  public commands, starting with two repositories at once and `plan add` while lanes hold items.
- Acceptance cases `kill-recover` and `restart`: the roles and the watcher killed by pid mid-item,
  then recovered and resumed after a restart only through the protocol's own commands.
- Acceptance case `migrate`: an anonymised 1.1.0 task (`tests/fixtures/acceptance/migrate-1.1.0`,
  its CRLF files stored as they are) migrated by `plan import` and on its first touch, then driven
  by the 1.1.0 `lipok.py` kept beside it.
- `tests/acceptance/overhead.sh <test dir> [--runs N] [--projects 1,10,50]`: the cost of each
  command against 1.1.0, whose scripts it takes with `git archive v1.1.0`; both sides build the
  same temporary world with their own commands, `gh` is the fake one. By hand, never in CI.
- Measured with `bash tests/acceptance/overhead.sh <dir> --runs 15` on the bench's machine (Windows
  11 build 26300, i7-9750H 6-core / 12-thread, Python 3.14): the median of 15 runs per command and
  side, the sides alternating after a warm-up. Noise: a command's interquartile range is 11–34 ms
  (the dashboard's up to 48 ms), in a second full run up to 54 ms (106); that run was faster
  throughout (each command's median by 18–91 ms, the dashboard's by 67–123 ms: the machine's own
  load), while each difference moved by up to 27 ms (in brackets). So `set` (+26, +17) is within
  the noise, and `stall-check`, `line` and `book` are near its edge in the second run.
  `python -I -c pass` alone takes 53 ms.

  | command | wall ms, 1.1.0 → 1.2.0 | difference | files written |
  |---|---|---|---|
  | `chunk` | 189 → 255 | +66 (+50) | 2 → 4 |
  | `item` | 188 → 280 | +91 (+87) | 1 → 5 |
  | `bump` | 177 → 240 | +63 (+71) | 1 → 3 |
  | `set` | 185 → 211 | +26 (+17) | 1 → 1 |
  | `line` | 189 → 239 | +50 (+43) | 1 → 3 |
  | `stall-check` | 178 → 220 | +42 (+26) | 0 → 0 |
  | `verify-pr` (fake `gh`) | 441 → 509 | +68 (+41) | 1 → 3 |
  | `book` (fake `gh`) | 264 → 334 | +70 (+49) | 1 → 3 |

  CPU (counted in 15.6 ms ticks) grows with the wall time (+16 to +94 ms); the peak RSS of the
  command's process from 27.5–28 MB to 35.7–37.2 MB; bytes written (every process, the OS counter)
  from 0.5–1.4 KB to 0.5–8.3 KB (`stall-check` writes nothing on either side).
  Where it goes: `lipok.py`, run as the script, is compiled on every call and grew from 2823 to
  4656 lines (compiling it alone: 38 → 70 ms); the commands that change the plan append to
  `events.jsonl` and replace `plan.json`, `item` marks the checklist and `task.json` too, and
  `line` writes the session files of the Manager and the lane's worker. The dashboard page
  (`lipok_dashboard.py --html`, no 1.1.0 baseline) over 1, 10 and 50 projects: 308, 383 and 625
  ms, 36.8, 38.1 and 42.9 MB, a page of about 24, 128 and 590 KB.

## 1.1.0 — 2026-12-07

A machine-wide resource hub, and the correctness fixes in Lipok it builds on. `hub run` is off for
a repository until its `hub.json` turns it on (observation is machine-wide and report only); the lock, gate and instruction changes apply to
every task. Design: [docs/resource-hub/](docs/resource-hub/architecture.md).

### Locks
- `lipok.py lock run <res>[,<res>…] --holder H --repo R [--wait-min N] -- <cmd…>` takes every
  named lock or none, serves waiting runs first come first served through per-resource tickets,
  and releases on every exit it can see (signals, console close). It exits with the command's
  code. Its `meta.json` records the owner's PID and creation time, so a lock whose owner is
  provably dead is reclaimed and reported `STALE`; `lock acquire` locks keep the Manager's rule.
  The `holder` file keeps its format.

### Job runner
- `lipok_runner.py`: one interface (`spawn`, `alive`, `wait`, `usage`, `kill_tree`, `cleanup`,
  `process_start`) for owned process trees. On Windows the root starts suspended in a Job Object
  with `KILL_ON_JOB_CLOSE` and no breakaway; elsewhere in a new session and process group. Output
  goes to one file; cleanup stops containers labelled with the job and runs cleanup commands,
  each time-boxed.

### Gate results
- `lipok.py gate-run --repo R --out DIR [--dirty]` runs the profile's gate as an owned job, under
  `lock run` on `gate_resources`, and writes `gate.txt` and `gate-result.json` (schema 1: SHA,
  tree before and after, config hash, environment, verdict `PASS`, `FAIL`, `RESULT MISMATCH`,
  `INVALID`, `KILLED` or `TIMEOUT`). Exit 0 only for `PASS`; the last line is the gate's own. New
  profile fields: `gate_resources`, `gate_timeout_min`, `gate_probes`, `gate_vars`,
  `gate_cleanup`.
- `verify-pr` checks that record: SHA equal to the PR head, verdict `PASS`, clean trees, the
  current gate's config hash, the output's hash. `gate_record: optional` (default) keeps the older
  last-line rule when no record exists; `required` refuses it.

### Resource hub — observation
- `lipok_hub.py`, reached as `lipok.py hub <command> …`. `hub sample` appends one machine sample
  (CPU, memory, commit, pagefile, paging; top processes with `--processes`; GPU with `--gpu` on
  Windows). `hub mcp` maps agent sessions to their MCP servers, with duplicates and orphan
  containers. `hub status --unmanaged | --orphans` lists heavy processes, daemons, emulators and
  containers no hub job owns. `hub why <lock>` explains a lock: holder, age, owner liveness,
  queue. All report only.

### Resource hub — accounting
- `hub config-check --repo R` validates a repository's `hub.json` (classes, backends, resources,
  success rule, cleanup, probes, daemon policy, no secrets) and `machine.json`.
- `hub run --repo R --job J` runs a job as the parent of its process tree and records it: a
  ledger entry with a heartbeat while it runs, a timeout, and a history line (wait, duration, CPU
  seconds, peak commit and working set, exit, verdict, SHA). Without `"schedule": true` it never
  waits for the machine.

### Resource hub — scheduling
- With `"schedule": true` in `hub.json` and a `machine.json` budget, `hub run` waits for
  admission under one lock: budget, pools, an optional live memory guard, its locks all or none,
  and crash recovery at every step with proof of death (PID and creation time).
- A fair queue: priority (`--priority`), then age, with backfill and a starvation rule;
  `hub reserve` / `release` / `heartbeat` for commands the hub does not spawn; `hub reap
  [--dry-run]` ends what a dead owner left; `hub status` and `hub why` show running jobs,
  reservations and why each waiter waits.

### Resource hub — enforcement
- `mem_limit` on a job (`"auto"`: its `commit_gb` plus hub.json's `mem_limit_margin_gb`, default
  2; or GB) limits its whole tree: the Job Object's job memory limit on Windows, a cgroup v2
  child on Linux where the runner can create one (otherwise `HUB RUN memory limit skipped:
  <reason>` and the job runs as before). At the limit `hub run` ends the job's tree: verdict
  `KILLED`, reason `memory-limit`, in the ledger, the history (`mem_limit`) and `hub why`. The
  runner gains `memory_bytes`, `memory_limit_skip()` and `memory_limit_hit()`.
- The `docker` and `wsl` backends. A `docker` job's own `docker run` gets `--label
  lipok.job=<id>`, `--memory` and `--cpus` from the hub (its own memory, CPU or label options are
  refused), and only the containers with that label are stopped after it. A `wsl` job runs as
  `wsl.exe -d <distro> --exec …` (`distro` is required), inside a `systemd-run --user --scope`
  unit with `MemoryMax` and `CPUQuota` where `systemctl --user` answers in the distro, else after a
  `HUB RUN wsl limit skipped: <reason>` line. Both record `backend_limit`; an OOM inside them is
  not read back. `gha` is still refused.
- hub.json's `gate_daemon_default: "idle:<min>"` gives that daemon policy to every job of a gate
  class (`heavy-emulator`, `build-gate`, `vm-gate`) without one of its own. Processes that outlive
  a job's root are reported (`HUB RUN survivor …`, history `survivors`, `hub why`): those in the
  job's tree end with it, the others are never signalled (on Linux a
  job in its own cgroup ends them with it, where the kernel has `cgroup.kill`); `daemon_policy: keep` does not keep the
  job's own processes. The runner gains `members()`.

### Resource hub — CI routing
- `ci.mode` (`cloud-first`, `hybrid`, `local-only`) and a `ci_role` per job (`preflight`,
  `platform`, `portable` by default) route each check: `hub ci plan --repo R` prints the routes;
  `hub run --repo R --preflight` runs the preflight jobs in name order and stops at the first that
  does not pass (`PREFLIGHT PASS <n>`, `PREFLIGHT FAIL <job> <verdict>`, `PREFLIGHT STOPPED <job>
  <verdict>`); a `hub run --job` routed to the cloud still runs, after a `HUB RUN ci:` line.
- `hub publish-status <job> --repo R --record <record> [--publish]` sets a passed `gate-run`
  record as the commit status `<prefix><job>` (`local/` by default) on the record's own SHA. It
  trusts the record only through `verify-pr`'s record check with the Lipok profile's gate hash at
  that SHA, and only for a job with `publish_status: true` whose name is the record's `job_name`.
  A dry run unless `--publish`; it does not consult the job's ci route.
- With `ci` in hub.json, a run that fails by its own exit and whose output matches one of the
  Lipok profile's `infra_failures` runs once more (with `--out`, the first output kept as
  `<job>.attempt1.txt`); a code failure is never re-run. History `retry` records which.
- `ci.defer_after_min`: for a `hybrid` repository, a queued `portable` job under admission gets a
  wait estimate from the median durations of the classes running and waiting ahead of it, and
  past the threshold one `HUB RUN OFFER` line (once more past twice it). The job keeps waiting;
  the queue entry records `wait_estimate`, the queue, ledger and history record `offer`, and
  `hub why` shows them.
- Moving a repository to `cloud-first` is its owner's decision, with the template
  `docs/resource-hub/cloud-first-decision.md`; the hub never switches a mode.

### Resource hub — report
- `lipok_hub_report.py`, reached as `hub report --html --out FILE [--days N] [--json]`: one
  static, self-contained page from the ledger, history and samples (jobs and runs by repo and
  class, waits and durations per class, failures by reason, weight drift, the MCP footprint,
  machine pressure), each section with a "no data" state. With `--html` the last line is
  `REPORT <path>`; exits 0, 1 (not written), 2 (usage), 3 (nothing to report), 4 (refused:
  `--out` a folder or inside the hub folder). It reads the hub's files and writes only the page.

### Spikes
- Recorded in `docs/resource-hub/spikes.md`: daemon idle timeouts set from outside a project
  (0.5), per-client settings that keep an MCP server out of one project or worktree (0.3), and the
  method for measuring an emulator's GPU use, not yet observed (0.2).

### Instructions
- One lock policy in the role instructions: the worker runs the gate through `gate-run`; an
  executor wraps a command that needs a shared resource in `lock run` (the `lock acquire` sleep
  loop is gone); a `lock run` lock reclaims itself once its owner is provably dead, and the
  Manager breaks only `lock acquire` locks of workers that no longer run.
- `SKILL.md` lists `lipok.py hub`, and the docs describe what is built: `docs/architecture.md`,
  `docs/resource-hub/`, README, CONTRIBUTING.
- Long builds go through the hub: when a repository has a `hub.json`, an executor runs a long
  build or test run as `hub run --repo <repo> --job <job> --out … [-- <cmd…>]`, never inside a
  `lock run` or `lock acquire` hold on the job's resources (`item.md`, "Long builds through the
  hub"). The worker's gate is never wrapped in `hub run`; a profile gate that calls `hub run`
  must share no lock with `gate_resources` and no `--out` with `gate-run`, or the worker stops
  `BLOCKED` (`worker.md`, step 4.1).

### Tests
- `tests/run.sh` marks its folder with `.lipok-tests`, clears only the paths it creates on a
  rerun, and refuses an unmarked non-empty folder. `tests/runner.sh` and `tests/hub.sh` test the
  job runner and the hub, `tests/hub_report.sh` the report page; CI runs all four on Ubuntu and
  Windows. `tests/run.sh` checks that `lipok.py hub` and `lipok_hub.py` give the same output and
  exit code, and pins the long-build and gate-nesting rules' phrases.

## 1.0.0 — 2026-11-15

First release: the `lipok` and `lipok-task` skills (Manager, worker, executor roles; cutting a task
into parallel chunks), `lipok.py` (state, `verify-pr`, `stall-check`, `cut-check`, `usage`, locks),
`wait-pr.sh`, `watch-session.sh`, and the `npx github:DemchaAV/Lipok install` installer.

Changes made while preparing the release:

### Added
- MIT license.
- The user chooses the number of lanes before a task starts: `cut-check` prints a `LANES` line
  with the rounds each number of lanes takes, and the Manager asks with the fastest option first.
- `lipok.py profile-set` and the `profile` phrase: change the project profile after the first run.
- `/lipok-task status | pause | resume | stop | profile` act on the active task instead of being
  read as a new task.

### Fixed
- `cut-check` no longer passes overlapping chunks: repeated or wrapped `AREA` lines are added,
  unknown headings and lines inside a chunk are refused, brace/`./`/trailing-slash globs are
  refused, and overlap is compared without case.
- `verify-pr` fails a PR that conflicts with the base, has changes requested, has 100+ files, or a
  file outside the area by case; a PR with no checks is `VERIFY FAIL`, not an error.
- `wait-pr.sh` reports `ERROR` instead of `CI-GREEN` when the profile's required checks cannot be
  read; numbers with leading zeros are decimal; `--require none`.
- `watch-session.sh` waits for the first transcript and works with BSD `stat` and `python3`.
- `book` refuses when the lane holds another PR; lock holders carry their repository (`--repo`);
  `set --expect` checks every pair; stamps without a time zone are UTC.
- Windows: reads and lock files retry while another process replaces them.
- Installers refuse to install into the package itself and copy before replacing.
- Instructions: `BLOCKED` has a way back to work; a later executor attempt keeps its report; a
  waiting lane is not reported as quiet; the `before_push` gate path is complete.

### Changed
- One pull request per item (the unused `pr-with:` grouping is gone).
- Reports to the user are in the user's language; `max_lanes` defaults to 1 and says so.
- Shorter instructions without duplicated rules; standalone `docs/architecture.md`, the old design
  notes moved to `docs/design-history.md`; CI on Ubuntu and Windows.
