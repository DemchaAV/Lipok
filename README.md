# Lipok 🍃

![Lipok — Manager, workers in their own worktrees, executors per item, PRs verified and merged by a human](assets/banner.jpg)

**A multi-agent development harness for Claude Code.** Give it a plan or a task; a Manager session
splits it into chunks that never touch the same files, runs each chunk in its own git worktree
with a worker session, and brings you only what needs a human: the cut to approve, decisions to
answer, and pull requests to merge. Nothing is merged without you.

> **Status — 1.4.0.** This release adds the usage guard: one set of usage limits for every project
> and session, which stops new work near a limit and the sessions at it, and resumes them after the
> reset. It is off until you set a limit. The resource hub is off for a repository until its
> `hub.json` turns it on. Developed on Windows with Git Bash; CI runs on Ubuntu and Windows; macOS
> and Node 18 are untested.

Lipok is a set of Claude Code skills plus a few scripts. There is no daemon, and no server but the
optional dashboard: sessions talk to each other with one-line messages, and the state lives in
plain files under `~/.lipok`.

![The dashboard's Now view: what awaits a decision and the execution timeline, lanes merging into main](assets/dashboard/overview.png)

## Why Lipok

One Claude Code session works through a large plan one step at a time, and its context fills up
long before the plan ends. Several sessions started by hand go faster, until two of them edit the
same file, one stalls and nobody notices, or a pull request goes in with red CI. Lipok is the
coordination layer that makes parallel sessions safe:

- **Parallel without conflicts.** The plan is cut into chunks whose files never overlap, and a
  script checks the cut before anything starts. Each chunk runs in its own git worktree.
- **A fresh context for every item.** Each plan item goes to a new executor subagent, so the
  fortieth item gets the same attention as the first.
- **Nothing unchecked reaches your main branch.** Every pull request is verified against GitHub
  (CI, conflicts, review threads, files outside its chunk) before it is called ready.
- **You do only the human part.** Approve the cut, answer decisions, merge. The dashboard shows
  what every agent is doing, what waits on you, and what it all costs the machine.
- **Nothing to host.** Skills and Python scripts with no dependencies; the state is plain files.

It pays off for a plan of ten items or more: a feature across several modules, a migration, a
refactor, a round of fixes from an audit. For one small change, a single session is simpler.

## Requirements

- The **Claude Code desktop app** — the Manager starts worker sessions and messages them, which the
  CLI alone cannot do.
- A project that is a **GitHub repository**, with the GitHub CLI `gh` installed and signed in.
- `git`, Python 3.10+ (`python`, or `python3` where there is no `python`), and bash (Git Bash on
  Windows).
- Node.js 18+, for the installer only.

## Install

```bash
npx github:DemchaAV/Lipok install
```

It checks the requirements above, then copies three folders into `~/.claude/skills` and replaces
only those: the skills `lipok` and `lipok-task`, and `lipok-guard`. Run the same command again to
update. If a folder named `lipok-guard` is already there and is not Lipok's (or has lost its
manifest), install and uninstall stop before they change anything and say what to do. On Windows an
update or an uninstall is refused while a bash script of the installed skill runs or a program's
current folder is inside it: stop that program and run the command again. While the repository is
private, npm fetches it with your git credentials; if it cannot, run `gh auth setup-git` once.

`lipok-guard` is a [Claude Code mod](https://code.claude.com/docs/en/plugins/mods/overview.md) for
Lipok's usage guard: in the sessions Lipok runs, it reports how much of your plan's usage limits is
spent and reads whether new work may start. It holds nothing back until the usage guard is turned
on, and installing does not turn it on. Sessions that are already open load it after a restart, or
after `/reload-plugins` typed in them; a session that already has the mod may take an updated copy
by itself. Mods need Claude Code 2.1.287 or newer in the terminal, or 2.1.286 or newer in the
desktop app, which has its own copy (`/status` in a session shows its version). They do not run in
the app's WSL sessions, in its SSH sessions when installed only on your computer, or with `--bare`,
`--safe-mode` or the `disableAllHooks` setting. Everything else in Lipok works without the mod.

```bash
npx github:DemchaAV/Lipok doctor
```

```bash
npx github:DemchaAV/Lipok uninstall
```

`doctor` only checks; it also says whether the mod is installed and its files are there, and whether
the `claude` command is new enough for it. `uninstall` removes the three folders and keeps
`~/.lipok`. From a clone, `bash install.sh` does the same copy without Node. For another skills
folder, pass `--dir <folder>` to any of the three commands or set `CLAUDE_SKILLS_DIR`.

**Check it worked:** open any project in the Claude Code app and type `/lipok-task`. With no task
yet, it answers that there is none and how to start one.

## Use

In the project's folder, in the Claude Code app:

```text
/lipok-task docs/plans/my-plan.md        a plan with a "## Progress" checklist
/lipok-task add CSV export to reports    free text: the Manager drafts the plan first
/lipok-task                              the active task's status, or resume after a restart
/lipok-task status | pause | resume | stop    control the active task
/lipok-task profile                      show or change the project profile
```

1. **First run in a project:** the Manager drafts the project profile
   (`~/.lipok/projects/<owner>-<repo>/project.json`: the gate command, base branch, commit author,
   required CI checks, `max_lanes`, …) and writes it after your "yes". Fields:
   [`project-profile.md`](skills/lipok/references/project-profile.md); change them later with
   `/lipok-task profile`.
2. **The cut and the lanes:** the Manager shows the chunks, their waves and file areas, and what
   each number of lanes buys — for example *1 lane: 7 rounds · 3 lanes: 4 rounds · 5 lanes: 3
   rounds (fastest)*. You pick the number; the workers start after your "yes". More lanes finish
   sooner and spend about the same tokens in total, but use your plan's limit faster and bring more
   pull requests for you to merge at once.
3. **While it runs:** approve chunk plans when asked, answer decisions, merge the pull requests it
   calls ready. In the Manager's session you can say "status", "merged", "pause", "resume",
   "stop task" or "profile" — in any language.

Everything a task keeps is under `~/.lipok`: project profiles, task state, briefs, reports,
decisions and machine-wide locks. It is safe to delete when no task is active.

## How it works

```text
you ── /lipok-task <plan> ──► Manager (the session you talk to)
                                │  cuts the task into chunks, checks the cut (cut-check)
                                │  starts one worker session per lane
                ┌───────────────┼───────────────┐
             worker 1        worker 2        worker 3     each in its own git worktree
                │                │                │
         an executor per item (a fresh subagent: change → test → review → pull request)
                │
         READY ──► the Manager verifies the PR against GitHub (verify-pr) ──► you merge
```

- **Manager** — the task's interface. Cuts the task, checks each chunk plan against the whole
  picture, corrects course, verifies what a worker calls ready, carries decisions to you, keeps the
  merge queue, and watches that every worker is alive and moving. It never writes code and never
  reads diffs or CI logs, only plans, notes and script verdicts.
- **Worker** — leads one chunk in its own worktree: writes the chunk plan, gives every item to a
  fresh executor, checks the report, runs the gate, watches CI until the PR is ready.
- **Executor** — one item, one fresh context, one pull request.

### No collisions between lanes

- Chunks run in **waves**. Two chunks of one wave never change the same file. Files every part
  needs (router, registries, lockfiles, migrations, `CHANGELOG`) have one owner: a **contract**
  chunk before the wave or an **assembly** chunk after it.
- `lipok.py cut-check` refuses a cut where two parallel chunks may touch one file, checked against
  the repository's files and against each other's globs, and prints how many lanes it can use.
- `lipok.py verify-pr` refuses a PR that is a draft, conflicts with the base, has changes requested,
  red or missing required CI checks, unresolved review threads, a stale gate run, or a file outside
  its chunk's area.
- After a merge, a lane whose open PR overlaps the merged files gets a `SYNC` (merge, never rebase
  or force-push). Shared machine resources (a database, an emulator) are taken through locks:
  `lipok.py lock run` takes all of them or none, serves waiters in turn and releases on every
  exit it can see (after a hard kill the lock reclaims itself once its owner is provably dead).
- The worker's gate runs through `lipok.py gate-run`, which owns the gate's process tree and
  writes a result record bound to the commit; `verify-pr` checks that record.

### Supervision

Background scripts cost nothing while they wait and end with one line that wakes their session:

| Script | Run by | Fires on |
|---|---|---|
| `wait-pr.sh` | the worker, for its PR until it is ready | `MERGED`, `CLOSED`, `CI-GREEN`, `CI-FAIL`, `CI-MISSING` (a required check never started) |
| `lipok_watch.py watch` | the Manager: one watcher per task, over every lane | a worker's turn died, went quiet, hit the usage limit, or vanished; no progress for too long, or an item looping past its attempts; a line the worker's files show but that never arrived; a PR merged or closed; CI changed on a ready PR |

The watcher reads every lane's PRs from GitHub in one call, records each wake-up in the task log
and prints it again if the Manager never acknowledged it. `watch-session.sh` and
`lipok.py stall-check --watch`, the per-lane watches it replaces, still ship and still work, but
the protocol no longer arms them.

### Task state and the dashboard

Each task keeps an append-only event log beside its files, and a `plan.json` snapshot replayed
from it: every plan item's status, chunk, lane, PR and attempts. The `lipok.py` commands record
what they change through `lipok_state.py`, register the Manager and worker sessions, and render
the progress marks of your plan's checklist from it (only the mark characters change); a task
started under 1.1.0 is migrated on first touch. `lipok.py plan show|next|add|set|import|render`
reads the live plan, adds items, sets an item `working`, `blocked`, `decision` or `dropped` by
hand, gives an older task its log, and renders the marks on demand.

`lipok.py hub dashboard --html --out FILE` writes one page of every project's tasks, plans,
agents and the machine; `--serve` serves it live on 127.0.0.1 with a token. The page has eight
views in a sidebar (on a phone a bar at the bottom: Now, Inbox, Tasks, Agents and More, which leads
to the rest), a dark, a light and a System theme, and works with no script:

- **Now** — the working task: its state, the active lanes counted by state with the list one click
  away, plan items done and, apart, PRs merged; the first
  decisions that wait for you; the execution timeline, where every lane runs beside `main` and each
  merge is a leaf on it, with waits, full gates and the machine's CPU and memory; the chosen run
  with what it needs and unblocks; the plan and the newest events.
- **Inbox** — everything that waits for you: PRs to review, decisions, blocks, stalled lanes, lost
  sessions, finished and idle tasks, each with the answer it waits for. A task quiet for more than
  72 hours moves under Inactive; in a live task every entry stays, whatever its age.
- **Analytics** — run times, waits, gates and time per lane of a task, then every task in a table.
- **Tasks** and **Projects** — every task, open ones first, as one list or by repository, with
  filters by project and state. Every task opens its own view: its plan tree with sub-items, deps, PR links, durations and
  attempts, who is working, its events and history.
- **Agents** — per open task the Manager, its workers and their executors, each with its state
  and what it waits for; "no data" where the files cannot tell, never shown as finished. The
  whole session id, with a copy button on the served page, and where the state was read from are
  under Details. The watcher apart, then the sessions.
- **Activity** — the newest events across the tasks, filtered by project, task, agent and type.
- **Resources** — CPU, memory, disk and Lipok's own overhead, CPU and memory charts for 1 h, 3 h,
  24 h and 7 days (only the periods the samples cover; a stretch with no sample is a gap, never
  0), the processes by category, the hub's builds and the free space per drive.

| A task's own view: the plan tree and who is working | Resources: the machine over 24 hours |
| --- | --- |
| ![A task view with its plan tree, lanes and agents](assets/dashboard/task.png) | ![The Resources view with CPU and memory charts](assets/dashboard/resources.png) |

<img src="assets/dashboard/mobile.png" alt="The Now view on a phone" width="260" align="right">

To open it now, run the dashboard from the installed skill and open the link it prints:

```bash
python -I ~/.claude/skills/lipok/scripts/lipok_dashboard.py --serve
```

On a phone the sidebar becomes a bar of five at the bottom (right); "Phone through Tailscale" below
shows how to reach it from one. The screenshots show a made-up project.

<br clear="right">

A task's state is one of Running, Waiting for CI, Waiting for resources, Waiting for review,
Blocked, Stalled, Stale, Ready to close, Idle, Completed, else Unknown, with the rule that gave it.
A filter that leaves Tasks, Projects or Activity empty says "nothing matches this filter".

The served page updates in place when a file it reads changes, keeping the view, the filters, the
open folds, the scroll and the timeline's zoom and chosen run. On it the timeline zooms (buttons,
Ctrl and the wheel, a drag over its overview, `+` `-` `0`), follows the present (`L`), fits the
window, fills the screen (`F`) and moves between runs with the arrow keys. When the connection is
lost the page says so, with the time of what it shows, and reconnects by itself. While a tab is open, the server also samples the machine every 15
seconds through the resource hub, so the charts have a history; the Manager's watcher samples
every 5 minutes while it runs, and the two together still write one sample per period. A second
`--serve` for the same projects and task finds the running one and prints its link. The server
stops on Ctrl-C, after 30 minutes with no tab open, after 12 hours, or once every task it shows
is closed (after one of them was seen open). Apart from the samples and its own port file it writes nothing, and agents
never talk to it: closing it changes nothing for a task.

#### Phone through Tailscale

The server listens on 127.0.0.1 only, and no option changes that. To open the dashboard on your
phone, let [Tailscale](https://tailscale.com) on the same computer proxy to it: Tailscale on the
computer and on the phone, both in your tailnet, with MagicDNS and HTTPS certificates turned on
for the tailnet. Use `tailscale serve` (your tailnet only), never `tailscale funnel`, which would
put the page on the public internet with the token as its only guard.
The commands are Tailscale's CLI syntax since version 1.52; `<machine>.<tailnet>.ts.net` stands
for your computer's name in the tailnet (`tailscale serve status` prints it once serving).

```sh
# 1. the dashboard on a fixed port, accepting the tailnet name in the Host header
lipok.py hub dashboard --serve --port 8765 --allow-host <machine>.<tailnet>.ts.net
# 2. in another terminal: HTTPS on the tailnet, proxied to that port, in the background
tailscale serve --bg --https=443 http://127.0.0.1:8765
```

The dashboard prints `DASHBOARD SERVE http://127.0.0.1:8765/?t=<token>`. On the phone, open the
same link with the tailnet name in front: `https://<machine>.<tailnet>.ts.net/?t=<token>`. The
token is new on every start of the server and is still required: without it every request is
refused, the phone's included.

- `--port N` (1 to 65535) is a fixed port. When something already listens on N (on 127.0.0.1,
  [::1] or every address), or N lies in a range the system reserves, the server refuses to start
  (`REFUSED --port N on 127.0.0.1 ...`, exit 4) and never picks another one: choose a free port
  and point `tailscale serve` at it. A second `--serve` while the first lives reports the
  live server's link, or refuses when the live one is on another port or does not accept one of
  its `--allow-host` names.
- `--allow-host NAME` (repeatable) lets the Host header be NAME or NAME:<port> besides
  127.0.0.1 and localhost; any other name is refused. NAME is a bare host name: no scheme, path or
  port. Allow only names you control, such as your machine's tailnet name: a page on a name whose
  DNS someone else controls could otherwise reach the server, with only the token in its way.
- To stop: Ctrl-C (or the idle, lifetime and closed-tasks stops) ends the dashboard;
  the command that started the proxy with `off` at its end stops it:
  `tailscale serve --bg --https=443 http://127.0.0.1:8765 off` (`tailscale serve reset` clears
  every Serve rule of the machine).

### Only the human merges (unless the project's rules let the Manager)

Lipok opens pull requests and leaves the merge to you, unless the project's rules (the profile's
`rules_file`) let the Manager merge — then only through `lipok.py merge`. No auto-merge, no
force-push, no pushes to the base branch. Commits carry the project's author, with no assistant
attribution.

### Cost

The executors do most of the work and spend most of the tokens; on the single-lane pilot the
Manager and the worker's own turns took about 15%. `lipok.py usage` prints this split for any task,
read from the transcripts on disk.

### Usage limits

One set of limits for every project and session, for your plan's 5-hour and weekly usage. Tell the
Manager "set the limits to 90/95", or type `lipok.py usage-guard set --5h 90 --weekly 95`. Close
to a limit, `chunk`, `item` and `bump` start no new work; at the limit the mod `lipok-guard` stops
the requests of the sessions Lipok runs; after a reset that a reading confirms, each stopped session
is told once to go on, but for a lane you paused by hand, a session whose last turn you stopped
(Stop, Esc), which its mod does not wake (you write in it, or a task's watcher has the Manager tell
it 10 minutes later), and, with `auto_resume` off, every session until `usage-guard resume`.
Checking the usage calls no model. The Resources view of the dashboard shows each window, its
limit, the state and the sessions a suspension holds.

- **Off until you set a limit.** An install or an update never turns it on.
- **Not strict.** A request already sent when a limit is reached is still finished, so the use can
  pass the limit a little. Do not set a limit at 100.
- **Where no live session reports the usage** (a terminal, a switch of accounts), a suspension does
  not end by itself: `lipok.py usage-guard resume` ends it.

The commands: [docs/usage-guard/commands.md](docs/usage-guard/commands.md); the contract:
[docs/usage-guard/core.md](docs/usage-guard/core.md); the mod:
[skills/lipok-guard/README.md](skills/lipok-guard/README.md).

### Resource hub (optional)

On a machine that runs several projects' gates, emulators, containers and agent sessions at once,
the resource hub (`lipok.py hub …`) adds what per-repository locks cannot: a machine budget,
process ownership and a record of what each job used. Running jobs through it is **off by default**:
a repository opts in with one file, `~/.lipok/projects/<owner>-<repo>/hub.json`, and turns scheduling on with
`"schedule": true` there plus a machine budget in `~/.lipok/hub/machine.json`.

- **Observe** — `hub sample` (CPU, memory, commit, paging, GPU; `--categories` splits memory and
  CPU by who uses them: the Claude app and Claude Code, Java and Gradle, Docker, WSL, Lipok
  itself, the hub's builds and the rest), kept 31 days by default, one sampler per machine at a
  time; `hub mcp` (agent sessions and their MCP servers, duplicates, orphans), `hub status` (running jobs, the queue, unmanaged and orphan
  load), `hub why` (what a job or a lock waits for). Report only: they stop nothing.
- **Account** — `hub run` runs a job of `hub.json` as the parent of its process tree and records
  it: a ledger entry with a heartbeat while it runs, a timeout, and a history line (wait,
  duration, CPU, peak memory, exit, verdict, commit).
- **Schedule** — with `"schedule": true`, `hub run` waits for admission: the budget, an optional
  live memory guard and its locks, all or none; a fair queue by priority and age, with backfill and a
  starvation rule; `hub reserve` for commands the hub does not spawn; `hub reap` ends what a dead
  owner left, only with proof (a reservation: once its heartbeat stops).
- **Enforce** — each opt-in per job or per file: a memory limit on the job's whole tree
  (`mem_limit`), killed with the named reason `memory-limit` where the OS can enforce it; `docker`
  and `wsl` backends that get the limits (docker a job label, wsl its own scope unit); `gate_daemon_default` for gate jobs; a
  report of processes that outlive a job's root. Lipok executors run long builds through
  `hub run` when the repository has a `hub.json`.
- **Route CI** — with `ci` in `hub.json`: `ci.mode` (`cloud-first`, `hybrid`, `local-only`) and
  each job's `ci_role` say where its check runs (`hub ci plan`); `hub run --preflight` runs the
  local checks before a push; `hub publish-status` turns a passed `gate-run` record into a commit
  status (a dry run without `--publish`); an infrastructure failure is re-run once, a code failure
  never; in a `hybrid` repository a long-queued portable job is offered to cloud CI, never moved. The hub never switches a
  mode: the repository's owner does, with a
  [decision record](docs/resource-hub/cloud-first-decision.md).
- **Report** — `hub report --html --out FILE [--days N]` writes one static page from the ledger,
  history and samples: jobs, waits and durations, failures, weight drift, the MCP footprint and
  machine pressure.

The design and what is not built yet: [docs/resource-hub/](docs/resource-hub/architecture.md).

The full design: [docs/architecture.md](docs/architecture.md).

## Layout

```text
skills/lipok/                    the core: SKILL.md, a reference per role, scripts
  references/manager.md          the Manager
  references/decomposition.md    the cut into parallel chunks
  references/lane.md             the Manager's side of a lane: briefs, lines, supervision
  references/worker.md           the worker
  references/item.md             the executor
  references/project-profile.md  the project profile's fields
  scripts/lipok.py               state, keys, verify-pr, stall-check, cut-check, usage, locks,
                                 lock run, gate-run, the live plan (`plan`), the usage guard's
                                 commands (`config`, `usage-guard`), and the `hub` entry
  scripts/lipok_state.py         the task log, its plan.json snapshot, session files
  scripts/lipok_usage.py         the usage guard's core: settings, readings, states, the gate
  scripts/lipok_watch.py         the Manager's watcher: lanes, PRs, its registry
  scripts/lipok_dashboard.py     the dashboard page (`hub dashboard`)
  scripts/lipok_runner.py        the job runner: owned process trees, the gate result record
  scripts/lipok_hub.py           the resource hub's commands, `hub sessions`
  scripts/lipok_hub_report.py    the hub's report page (`hub report`)
  scripts/wait-pr.sh             the worker's PR and CI watch, until READY
  scripts/watch-session.sh       the 1.1.0 worker liveness watch (no longer armed)
  scripts/crlf-replace.py        exact edits to files with CRLF line ends
skills/lipok-task/               the /lipok-task command
skills/lipok-guard/              the Claude Code mod of the usage guard
bin/lipok.js, install.sh         installers
tests/run.sh                     script tests (runner.sh: the job runner; hub.sh: the hub;
                                 hub_report.sh: the report page; state.sh: the task log;
                                 watch.sh: the watcher; dashboard.sh: the dashboard;
                                 usage.sh: the usage guard's core; guard.sh: the mod)
tests/acceptance/                whole flows of the roles, one case per file
tests/bench/                     the watcher against the 1.1.0 watches
docs/architecture.md             how Lipok works
docs/state/schema.md             the task log, plan.json and session files
docs/usage-guard/                the usage guard: its contract, the commands, the live spike
docs/resource-hub/               the resource hub: architecture, plan, spikes, the cloud-first
                                 decision record
docs/design-history.md           how it got there
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Changes: [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE).

Lipok was called Archon until 2026-11-15.
