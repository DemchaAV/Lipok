# Lipok Resource Hub — implementation plan

Status: **approved with changes (2026-12-04). v1 built: P0.1–P0.5 and phases 1–3. Phases 4–6
built (#20–#29), except 5.5 (a decision per repository; none made) and the optional `act`
backend (5.6). Open: spikes 0.1b,
0.2's measurement and 0.6, and the exit checks that need weeks of real use.** Phase 2's to phase
5's exit checks run on real data once a repository opts in.
Architecture: [architecture.md](architecture.md). Spikes: [spikes.md](spikes.md).

Every phase can be switched off without breaking the phases before it. Each phase ends when its
exit check is met on real data, not when the code is written. Each item is one small PR in the
Lipok repository, from its own branch cut from `origin/main`, with tests in `tests/run.sh`
(`FAIL=0` on Ubuntu and Windows) and a `CHANGELOG` entry. Running Lipok sessions use the
installed copy under `~/.claude/skills/lipok`, so nothing in this repository changes them until
the user installs a release.

**v1 = P0 + phases 1–3.** Measurement (spike 0.6) runs in the background from day one and never
blocks development. Its numbers set the budget before phase 3 is switched on, not before it is
built.

## Progress

- [ ] Phase 0 — spikes (0.1, 0.3, 0.4, 0.5 answered; 0.2 method ready, not observed; 0.1b and 0.6 open)
- [x] P0 — correctness fixes in Lipok itself
  - [x] P0.1 `lock run`: all-or-nothing, fair, guaranteed release (#3)
  - [x] P0.2 the job runner: suspended start, Job Object / process group, labelled cleanup (#2, #4)
  - [x] P0.3 `gate-run` and the result record (#7)
  - [x] P0.4 `verify-pr` checks the record: exact SHA, config, verdict (#9)
  - [x] P0.5 one lock policy for workers and executors (instructions) (#18)
  - [x] P0.6 gate scripts with honest exit codes (machine config, outside this repository; done with the user's permission 2026-12-06)
- [x] Phase 1 — observation mode (#6, #8, #13)
- [x] Phase 2 — resource accounting (#14, #15)
- [x] Phase 3 — scheduling (end of v1) (#16, #17)
- [ ] Phase 4 — enforcement (built; exit open: limits stable for two weeks)
  - [x] 4.1 job memory limit, `mem_limit` (#21)
  - [x] 4.2 `docker` and `wsl` backends with limits and a job label (#22)
  - [x] 4.3 `gate_daemon_default` for gate classes; survivors reported (#23)
  - [x] 4.4 long builds through `hub run` in the executor's instructions; the gate never nests in it (#29)
- [ ] Phase 5 — CI routing (built; exit open: a month of local/cloud agreement per switched repository)
  - [x] 5.1 `ci.mode`, `ci_role`, `hub ci plan`, `hub run --preflight` (#24)
  - [x] 5.2 `hub publish-status` (#25); adding the context to `required_checks` is each profile owner's edit
  - [x] 5.3 infra-only retry, history `retry` (#26)
  - [x] 5.4 the deferral offer, `ci.defer_after_min` (#27)
  - [ ] 5.5 switching a repository to `cloud-first` — the template is [cloud-first-decision.md](cloud-first-decision.md); no repository switched
  - [ ] 5.6 `act` backend (optional) — not built
- [x] Phase 6 — dashboard: `lipok_hub_report.py` (#20), reached as `hub report` (#28)

## Phase 0 — spikes (read-only, throwaway scripts)

Each spike ends with a short written answer in [spikes.md](spikes.md). None changes system
settings.

| # | Question | Status | Decides |
|---|---|---|---|
| 0.1 | What a Job Object holds: nested jobs, start-before-assign, breakaway, daemons, Docker, WSL | **done**: holds its own descendants only when created suspended; not containers, not daemonised WSL processes, not foreign daemons | the runner (P0.2) |
| 0.1b | A real emulator gate in a job, and the shared device-bridge server | waits for a time when no emulator gate runs; the user's OK first | `machine_services` |
| 0.2 | Does the emulator use the GPU headless with `-gpu auto`? | **not observed**: no emulator ran in the window; the method (`hub sample --gpu --processes`) works. The flag comparison waits for an idle machine and the user's OK | the emulator class weight |
| 0.3 | Which client settings keep an MCP server or plugin out of one project or worktree, per client | **done**: each client has a per-project block that needs no global change; on Windows each worktree needs its own local settings file | MCP scoping |
| 0.4 | Can the most-duplicated container MCP server be shared? | answered: no, it is stdio-only; scope it instead | MCP scoping |
| 0.5 | Daemon idle timeouts set from outside the project | **done**: the idle timeouts can be set from outside the project (the tool's user-home properties, a command-line `-D`, an environment variable) for a daemon the build starts fresh; whether a reused daemon takes a new one is untested | `daemon_policy` (idle through env) |
| 0.6 | Idle load, peak commit, disk use over a week | **running**: a read-only `hub sample` every 5 min into `~/.lipok/hub/samples/`; results go into spikes.md | the budget; any pagefile sizing |

## P0 — correctness fixes in Lipok itself

These fix defects that exist today, with or without the hub. They come first because every later
phase builds on them. Order: P0.1 → P0.2 → P0.3 → P0.4 → P0.5. P0.6 runs in parallel and is
the user's decision.

### P0.1 `lipok.py lock run` — guaranteed release, no hold-and-wait, fair

`lock run <res>[,<res>…] --holder H --repo R [--wait-min N] -- <cmd…>`
- Takes **all** the named locks or none, in sorted order. If one is held, it releases what it took
  and waits.
- Waiters take a ticket (`locks/.queue/<resource>/<time>-<holder>`). A lock is taken only by the
  oldest live ticket for it, so waiters are served first-come and nobody starves.
- Writes `locks/<res>/meta.json` (holder, PID, creation time, start). The `holder` file keeps its
  current format.
- Releases in `finally`, on console-control events and on signals. After a hard kill the next
  `lock run`/`lock show` finds the dead PID and reports `STALE <res>`. The lock is released
  automatically only when its `meta.json` proves the owner dead (PID gone or creation time
  differs). Locks without `meta.json` keep today's rule: the Manager breaks them.
- Tests: concurrent `lock run` on overlapping sets never deadlock; FIFO order; kill -9 of the
  holder → `STALE`, then reclaimed; the `holder` file is byte-compatible with today's.

### P0.2 The job runner

A module beside `lipok.py` that P0.3 and the hub share:
- Windows: create suspended (`_winapi.CreateProcess`), assign to a Job Object with
  `KILL_ON_JOB_CLOSE` and no breakaway, resume. POSIX: new session/process group.
- `machine_services` from the profile are started before the job and outside it (a shared
  device-bridge server).
- On exit, every path: kill the tree (close the job / signal the group), stop containers labelled
  `lipok.job=<id>`, run the profile's `cleanup` commands (for WSL process groups).
- Records peak commit and CPU seconds from the job.
- Tests: a tree with background children is gone after the runner exits or is killed; a child
  forked at once does not escape; a breakaway attempt fails with a clear reason; Windows-only
  checks are skipped on Ubuntu.

### P0.3 `lipok.py gate-run`

`gate-run --repo R --out DIR [--dirty]` runs the profile's `gate` through `lock run` (the profile's
`gate_resources`) and the job runner. It writes `DIR/gate.txt` and `DIR/gate-result.json`
(architecture §9). Its exit code is 0 only for verdict `PASS`. Its last stdout line is the
gate's own last line, so today's workers and `verify-pr` keep working.
- Verdicts: `PASS`, `FAIL`, `RESULT MISMATCH` (exit 0 with a fail line, or the reverse),
  `INVALID` (the tree or `HEAD` changed during the run), `KILLED`, `TIMEOUT`.
- Tests: each verdict; the record's `sha`, `config.sha256` and `output_sha256`; a tree change
  during the run gives `INVALID`.

### P0.4 `verify-pr` reads the record

- When the report's `GATE:` points at a folder or file with a `gate-result.json`: `sha` equals
  the PR head; `verdict` is `PASS`; both trees are clean; `config.sha256` equals the hash of the
  current profile gate; `output_sha256` matches.
- New profile field `gate_record`: `optional` (default; check the record if present, else today's
  rule) or `required`.
- Tests: a record for another SHA fails; a stale config fails; a missing record passes only under
  `optional`.

### P0.5 One lock policy

- `worker.md`: the gate runs as `gate-run`, never as the bare `gate` command.
- `item.md`: an executor's runs that need a resource use `lock run`; the
  `until lock acquire …; sleep 60` loop is removed.
- `project-profile.md`: `gate_resources`, `gate_record`, `machine_services`, `cleanup`.
- A check in `tests/run.sh`: no `.md` file mentions the old loop; every command named in the
  instructions exists.

### P0.6 Honest exit codes in existing gate scripts

Gate scripts live in each project's machine config, outside this repository, and running tasks
use them. A fix is a prepared patch shown to the user and applied only with the user's permission,
at a moment when no gate of that project runs. `gate-run` catches the mismatch either way.

## Phase 1 — observation mode

Goal: facts, with no effect on any job.

1. `hub sample`: machine counters through `ctypes` (`GlobalMemoryStatusEx`, `GetPerformanceInfo`,
   `GetSystemTimes`); `--processes` for the top processes by working set and commit; `--gpu`.
   Appends to `samples/`.
2. `hub mcp`: agent sessions → MCP children → containers, with duplicates and orphans.
3. `hub status --orphans`: daemons, emulators and containers that no running job owns.
4. Lock `meta.json` (written only by the hub; `holder` untouched) and `hub why` for locks.
5. A scheduled `hub sample` every hour and every 5 minutes while any gate runs. A Windows
   scheduled task is the user's to create; the plan only supplies the command.

Exit: one week of samples; the idle load, peak commit and paging per hour are known; the GPU and
MCP questions of phase 0 are answered.

Rollback: delete `~/.lipok/hub/`.

## Phase 2 — resource accounting (record-only `hub run`)

Goal: every adopted job is measured, and nothing waits yet.

1. `hub run`: the P0.2 runner plus a ledger entry, heartbeat, timeout and history record. In this
   phase it **never waits**: it reserves, records, runs.
2. Working-set sampling of the job's process list (the job gives only peak commit).
3. `hub.json` and `hub config-check` (generic: classes, backends, resources, success rule,
   cleanup, probes).
4. Adopt one repository's gate (opt-in through its profile), then the others one by one.

Exit: two weeks of history for every adopted gate. Each class weight is set to the measured p90
of its jobs. Any `RESULT MISMATCH` found is fixed in that repository's gate script by its own PR.

Rollback: restore the profile's old `gate` value.

## Phase 3 — scheduling (end of v1)

Goal: jobs wait instead of overloading the machine. Built during the measurement week, switched on
per repository once the week's numbers set the budget.

1. Admission (architecture §1): budget, pools, live guard, all-or-nothing exclusive resources
   through P0.1, crash recovery at every step, PID + creation time.
2. Queue with priority, age and the starvation rule; `hub why` names the reason a job waits.
3. Reaping with proof.
4. `reserve` / `release` / `heartbeat` for runs the hub does not spawn.
5. Turn it on per repository (`"schedule": true` in `hub.json`), the heaviest class first.

Exit: across a week, no paging storm while hub jobs run (compared with phase-1 samples); queue
waits recorded; no lock reaped wrongly (every reap read by a human).

Rollback: `"schedule": false` makes `hub run` record-only again.

## Phase 4 — enforcement

Goal: a job cannot take more than it reserved.

1. Job Object memory limit at a margin above the class weight, opt-in per job. Exceeding it
   kills the job with a named reason, never a silent OOM.
2. Container `--memory` / `--cpus` for the docker backend; a cgroup scope for the wsl backend
   where systemd is on.
3. `daemon_policy` enforced for gates.
4. Lipok's worker and item instructions say to wrap long builds in `hub run` (a change to
   `worker.md` / `item.md`, with a test or check behind every rule).

Exit: no job killed for its limit that would have passed (each kill reviewed); limits stable for
two weeks. **Open** (needs real use).

Built: 1 as `mem_limit` (`"auto"` = the job's `commit_gb` + hub.json's `mem_limit_margin_gb`,
default 2; or GB): the Windows Job Object limit, a cgroup v2 child on Linux only where the runner
can create one (otherwise a named skip line), the kill recorded as verdict `KILLED`, reason
`memory-limit` (#21). 2 as the `docker` backend (`--label lipok.job=<id>`, `--memory`, `--cpus`
added to the job's `docker run`) and the `wsl` backend (`distro`; a `systemd-run --user --scope`
unit with `MemoryMax` and `CPUQuota` where systemd answers, else a named skip), recorded as
`backend_limit` (#22). 3 as hub.json's `gate_daemon_default` for jobs of the gate classes that
declare no `daemon_policy`, plus a report of the processes that outlive a job's root
(`survivors`) (#23). 4 in `references/item.md`, "Long builds through the hub", and
`references/worker.md`, step 4.1 (#29). Not built: a memory limit for a job in a delegated Linux
session; reading an OOM back from docker or systemd; a sweep of cgroups or labelled containers
left by a crashed run.

## Phase 5 — CI routing

Goal: run each check where it is cheapest and still trusted.

1. `ci.mode` per repository; `preflight` jobs.
2. Commit status publishing (`local/<job>`) and adding that context to the profile's
   `required_checks`.
3. Retry rules: infra-only re-run once; code failures never re-run automatically.
4. Queue-aware deferral offer for `hybrid` repositories.
5. Switching a repository from a full local gate to `cloud-first` is a decision record for its
   owner, one repository at a time.
6. Later, optional: an `act` backend for Linux-only workflow jobs of repositories without cloud
   minutes. It runs as an ordinary hub job, and its result is recorded as `act`, never as the cloud
   CI result.

Exit: for each switched repository, a month in which no PR merged green locally and red in the
cloud, or the other way round, without a known cause. **Open**: no repository has switched; the
record of that month is part of [cloud-first-decision.md](cloud-first-decision.md).

Built: 1 as `ci.mode` with each job's `ci_role` (`preflight`, `platform`, `portable`), `hub ci
plan` and `hub run --preflight` (#24). 2 as `hub publish-status <job> --repo R --record …
[--publish]`: dry-run by default, it trusts a `gate-run` record only through `verify-pr`'s own
record check with the Lipok profile's gate hash at the record's commit, and the record's
`job_name` must be the job (#25). 3 as an infra-only re-run, matched against the Lipok profile's
`infra_failures`, recorded as history `retry` (#26). 4 as `ci.defer_after_min`: a `HUB RUN
OFFER` line for a queued portable job of a `hybrid` repository, recorded as `offer`
(the queue entry also as `wait_estimate`); the job keeps waiting (#27). 5 is a decision record per repository:
[cloud-first-decision.md](cloud-first-decision.md); the hub never switches a mode by itself. 6 is
not built.

## Phase 6 — dashboard

`hub report --html`: a static page with jobs, waits, durations, failures by reason, weight drift,
the MCP footprint and machine pressure over time. No server; regenerated by `hub report` or by the
hourly sample.

Built: `lipok_hub_report.py` (#20), reached as `hub report --html --out FILE [--days N] [--json]`
(#28). The page groups runs by repo and class, waits and durations per class, and drift per class
and job. Regenerating it from the hourly sample is not built: run `hub report` (by hand or from
the same scheduled task). History lines carry no vector, so drift for a job without a ledger
entry compares against the class preset.

## Risks found while preparing this plan

| Risk | Where | Effect | Handled in |
|---|---|---|---|
| A gate result is accepted by time, not by commit | `verify-pr`'s gate check compares the output file's mtime with the PR's last commit | a gate run on another tree passes | P0.3–P0.4: fixed (the record binds the SHA) |
| The worker's gate takes no lock | `worker.md` runs the profile's `gate` directly; only executors take locks (`item.md`) | gates of different lanes and projects start together unless each gate script locks itself | P0.3, P0.5: fixed (`gate-run` under `gate_resources`) |
| Lock holders carry no PID | `lock acquire` writes `holder since time` | a dead holder is told from a slow one only by judgement | P0.1: fixed for `lock run` (meta.json); `lock acquire` locks keep the Manager's rule |
| Waiting on a lock is a sleep loop | `item.md`: `until lock acquire …; do sleep 60; done` | no order, no priority: a waiter may wait forever | P0.1 (FIFO), phase 3 (priorities): fixed; P0.5 removed the loop |
| `file_lock` takes over a lock file older than 120 s | `lipok.py` `file_lock` | a critical section longer than 120 s could be entered twice | admission must stay short, no subprocess inside; a test proves it: done, with an owner token on the admission lock |
| A gate script that exits 0 on failure | a gate that prints `GATE FAIL` and exits 0; an inline gate ending in `… && echo GATE PASS \|\| echo GATE FAIL` | any caller that trusts the exit code reads a pass | P0.3 detects it (built); P0.6 fixes the scripts (open) |
| Gate scripts and lock wrappers without a `trap` | a gate that boots an emulator in the background and kills it on its last line; a wrapper that acquires a lock, runs the gate, releases | killed mid-run, the emulator stays up and the lock leaks | P0.1 + P0.2: fixed for runs through `gate-run`, `lock run` and `hub run` |
| Hand-written lock wrappers per session | ad-hoc scripts in a session's scratchpad that take a Lipok lock around a gate | invisible to every other session; hard-coded worktrees and lanes | `gate-run` replaces them (P0.3): built |
| Stdio-only MCP servers registered at user scope | a container MCP server started with `docker run --rm -i` for every session on the machine | one idle container per session; it cannot be shared without adding a network transport to the server | scope it to the projects that use it (phase 1, after spike 0.3): the settings are known; applying them is the user's |

Each of these was found by reading code and configuration on a real machine. None is fixed by
this plan before its phase. The machine-specific evidence is kept out of the public repository,
in `docs/private/` (ignored by git).

## Corrections to the original infrastructure audit

The plan deliberately departs from these recommendations of the audit it started from:

| Audit said | Why it is unsafe | Instead |
|---|---|---|
| Budget memory by commit | commit is RAM + pagefile, not physical memory | separate `ws_gb` and `commit_gb` |
| JVM weight from `-Xmx` | `-Xmx` caps the heap only | the measured peak of the whole tree |
| Fixed 16–24 GB pagefile | the commit limit is RAM + pagefile. With a measured peak commit near the current limit, a smaller pagefile makes commits fail and applications crash | size the pagefile only after phase 1 has measured a week's peak commit, and only after the idle commit was reduced; keep the limit above that peak with a margin |
| `docker volume prune` | "dangling" means "no container references it", including a database's anonymous volume after `compose down` | list the volumes with their creation time and the labels left; the user decides one by one; the hub never prunes |
| Docker Desktop "Clean / Purge data" to shrink the disk | it deletes every image, container and volume | compacting the VHDX is a separate step: stop the VM, compact the disk image with the OS tool; done by the user |
| Move projects to WSL | Windows-only tools stop working there; builds across the VM file boundary are slower | placement follows the project's tools (architecture §4) |
| "The emulator renders in software" | assumed, not measured | spike 0.2 |
| Fall back to the cloud when local is busy | a re-run must never hide a code failure | only infra failures are re-run, once; deferral is offered, not done silently |
