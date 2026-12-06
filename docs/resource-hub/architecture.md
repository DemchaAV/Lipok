# Lipok Resource Hub — architecture

Status: **approved with changes (2026-12-04); v1 built (P0 and phases 1–3).** `hub run` is
off for a repository until its `hub.json` turns it on, and scheduling until that file says
`"schedule": true`; `hub reserve` needs only `machine.json`, and the observation commands are
machine-wide and report only. Nothing else changes how Lipok runs. What this document designs but v1 does
not build is marked **not built in v1**. The command-line contract in full is the docstring of
`skills/lipok/scripts/lipok_hub.py` (`lipok.py hub` alone prints it); the runner's is the
docstring of `lipok_runner.py`. Plan: [plan.md](plan.md). Spike results: [spikes.md](spikes.md).

## Why

Lipok already keeps lanes from colliding *inside one repository*: the cut gives parallel chunks
disjoint files, and `lipok.py lock` serialises indivisible resources. On a developer machine that
runs several Lipok tasks, other projects' gates, an Android emulator, Docker stacks and a dozen
agent sessions at once, three things are still missing:

1. **A machine budget.** Locks say "one at a time" for a resource. Nothing says "this machine has
   12 threads and 32 GB; this job needs 7 of them". Two gates that share no lock still start
   together and push the machine into paging.
2. **Ownership of processes.** A lock holder is a name and a time. There is no PID, no heartbeat
   and no way to tell a dead holder from a slow one except by a human's judgement.
3. **Proof that a local result belongs to a commit.** A gate output file is accepted when its last
   line is `GATE PASS` and it is newer than the PR's last commit. The file does not say which tree
   it ran on.

The Resource Hub adds these on top of Lipok. It is **not a CI engine**: it does not parse
workflows, does not run steps and does not replace GitHub Actions. It wraps the commands
repositories already have (`gate.sh`, `mvn`, `gradlew`) and decides *when* they may start, *what
they may use*, and *what their result is worth*.

## Principles

- **Universal.** Nothing in the hub names a language, a build tool, a repository or an AI
  provider. A job is a command with a class, a backend, resources, a success rule and a cleanup.
  Gradle, Maven, npm, emulators and containers appear only in a repository's own `hub.json` and in
  examples. Any agent or a human uses the same CLI.
- **Reuse Lipok.** State is files under `~/.lipok`, written atomically under a lock, through
  `lipok.py`. Exclusive resources are Lipok's existing locks. Results reach GitHub as commit
  statuses, which Lipok's `required_checks`, `verify-pr` and `wait-pr.sh` already read.
- **No daemon in v1.** Every hub process is short-lived or is the parent of the job it runs. A
  waiting job waits in its own process. Nothing has to be running for the hub to be correct.
- **Python standard library only** (plus `ctypes` on Windows). No new runtime dependency.
- **Observe before enforcing.** Every rule first runs in record-only mode. Weights come from
  measured history, not from guesses.
- **Never touch what the hub did not start.** The hub kills only processes inside its own job.
  It reports foreign processes, foreign locks and orphan containers. It never stops or deletes
  them.
- **Last line wins, exit codes count.** Hub commands print their result on the last line and
  use Lipok's exit codes (0 done, 1 unreadable, 2 usage, 3 not found, 4 refused).

## Components

```text
               Claude Code · Codex · Gemini · Lipok workers · a human in a shell
                                        │  (CLI; JSON with --json)
                                        ▼
  lipok.py hub  ──────────────────────────────────────────────────────────────────────
   │ run / reserve / release / heartbeat / status / why / sample / mcp / reap / config-check
   │ (report: not built in v1)
   │
   ├─ Scheduler ─────── admission under one lock: budget + exclusive locks + live headroom
   │                    queue/ (waiters), ledger/ (running reservations)
   ├─ Lifecycle ─────── the job's process tree (Windows Job Object / process group),
   │                    PID + start time, heartbeat, timeout, cleanup on any exit
   ├─ Backends ──────── windows · posix · docker · wsl (gha: not built in v1)
   ├─ Result ────────── exit code + expected last line + commit SHA
   │                    → history record (gate-run adds the tree check and gate-result.json;
   │                      a GitHub commit status is not built in v1)
   ├─ Observability ─── machine samples, per-job accounting, history/*.jsonl, why-blocked
   └─ MCP audit ─────── which sessions run which MCP servers; duplicates; orphans (report only)

  existing Lipok: locks/<resource>/ · projects/<o>-<r>/project.json · verify-pr · wait-pr.sh
```

### 1. Resource Scheduler

**Resources.** A job asks for a *vector*, not a single number:

| Dimension | Unit | What it means | Source of the number |
|---|---|---|---|
| `cpu` | logical threads | sustained CPU use while the job runs | measured CPU-seconds ÷ wall time, p90 over history |
| `ws_gb` | GB of physical memory | the job tree's peak private working set | sampled from the job's processes |
| `commit_gb` | GB of commit charge | the job tree's peak commit (Private Bytes) | the Job Object's peak, exact on Windows |
| `pool` | named pool | a shared VM the job runs in (`wsl-vm`) | the backend |
| `resources` | names | exclusive, indivisible things: Lipok locks | the repo config |

Commit is **not** physical memory. Commit is a promise backed by RAM *or* the pagefile. Physical
pressure comes from working sets. The two are budgeted separately. A JVM's `-Xmx` caps its heap,
not its process: metaspace, code cache, thread stacks, direct buffers, GC structures and forked
test JVMs come on top. A weight is therefore the **measured peak of the whole process tree**, never
a heap flag.

**The budget** lives in `~/.lipok/hub/machine.json`:

```json
{
  "cpu": 9, "ws_gb": 16, "commit_gb": 30,
  "guard": { "min_available_gb": 3, "max_commit_pct": 85 },
  "pools": { "wsl-vm": { "ws_gb": 10 } },
  "priorities": ["interactive", "release", "gate", "preflight", "bench"],
  "starvation_min": 20
}
```

The budget is what jobs may reserve *on top of* the machine's idle load (the OS, agent sessions,
Docker, editors). It is set from observation-mode data, not up front.

**Admission is atomic.** One admission lock (`~/.lipok/hub/admit.lock`, Lipok's `file_lock`)
covers this sequence, which takes milliseconds and calls no subprocess:

1. Reap reservations whose owner is provably dead (below).
2. Sum the live reservations.
3. Check that the job fits the budget, its pool fits the pool's budget, and the live guard holds
   (available memory and commit read from the OS at that instant).
4. Check that this job is first in line among waiters it could delay (fairness, below).
5. Take every exclusive resource the job needs, **all or nothing**, in sorted order, as
   `lipok.py lock run` takes them: a lock whose owner is proven dead is reclaimed on that proof
   alone, and a resource a waiting `lock run` holds a live ticket for is not taken. If any is
   held, release what was taken in this step.
6. Write the reservation to `ledger/<job>.json`, then release the admission lock. If the
   admission lock was taken over meanwhile, the entry and the locks are removed again and the
   attempt fails.

A job that does not fit writes `queue/<job>.json` (priority, enqueued, its vector, the reason it
waits, its process and heartbeat) and sleeps in its own process. It retries every 15–30 s with a
little jitter. A waiter that is provably dead, or not provably alive and quiet for 5 minutes, is
dropped from the queue.

`"schedule": true` in a repository's `hub.json` turns admission on for that repository's runs and
needs `machine.json`. Without it `hub run` is record-only: it records the run and never waits for
the machine, only for the job's own locks.

**Crash at any point of admission or release.** Every step leaves something a later admission
can finish or undo:

| Crash after | Left behind | Recovery |
|---|---|---|
| taking some exclusive locks, before the ledger entry | locks whose `meta.json` names the job and its PID | the reaper sees the PID dead (or reused) and releases exactly those locks |
| writing the ledger entry, before the child started | an entry with the hub's PID and no child | reaped when that PID is dead |
| the child started; hub killed | on Windows the Job Object kills the tree; on `posix` the group keeps running, and the entry is not reaped while its root lives; entry, locks and labelled containers remain | reaped by PID once owner and root are dead; stopping the containers by label after a crash is not built in v1 (a job stops its own at its exit) |
| the child finished, before the release | entry and locks with a dead PID | reaped; the history line is written from what the entry knew, marked `recovered` |

The admission lock itself is a lock file that Lipok's `file_lock` takes over when it is older than
120 s. Nothing that can take that long runs inside admission: no subprocess, no network call. The
lock carries an owner token, so a holder that was taken over never removes its successor's lock.
A test stalls an admission inside the lock past the takeover time (a shortened threshold by
default; the real 121 s with `LIPOK_HUB_SLOW_TESTS=1`) and shows that the two jobs never run at
once.

**PID reuse.** A PID alone never proves liveness. The ledger and lock metadata store PID +
process creation time. A PID that exists with another creation time is a different process, and
the owner is dead.

**Bypass.** A job that does not go through the hub cannot be stopped from starting. It can be
seen and counted:
- Admission compares the reservations with **live** machine usage. Load nobody reserved
  (unmanaged load) shrinks what is admitted, because the live guard uses real available memory,
  commit and CPU.
- `hub status --unmanaged` lists heavy processes that belong to no hub job (by Job Object
  membership on Windows), with their parent chain.
- An exclusive resource used without its lock is detected where it can be: the class declares a
  probe (for example "an emulator process on this port exists") and the hub reports a probe that
  fires while the lock is free. **Not built in v1.**
- In phase 4 a profile may require the hub: `verify-pr` then accepts a gate result only from a
  hub record.

**Fairness.** Order is priority first (its place in `machine.json` `priorities`; a run without
`--priority` comes after every listed one), then the time a job was first queued, then its id.
A job may pass waiters before it that are blocked (backfill); it waits only behind one that
would be admitted now. Once a waiter before it has waited `starvation_min` (20 when absent),
nothing of lower or equal priority passes that head until it fits. A head that can never be
admitted (a commit guard its own `commit_gb` breaks, a queue entry without a usable vector) holds
nobody. A head that waits only for a lock holds the others too, though they may not need that
lock; `hub why` names the lock. A heavy job cannot be starved by a stream of small ones.

**Deadlock freedom.** Hub jobs never hold one resource while waiting for another: they take all
of them or none. Lipok executors that take locks one by one through `lipok.py lock` can still
wait on each other, as today. The hub cannot add a cycle, because it holds nothing while it waits.

**Classes** are named presets of weights and policy. Repositories pick one and may override the
numbers. The weights below are placeholders until phase 2 measures them:

| Class | cpu | ws_gb | commit_gb | Exclusive | Notes |
|---|---|---|---|---|---|
| `heavy-emulator` | 7 | 6 | 12 | the emulator lock | cold boot each run, killed at the end |
| `build-gate` | 4 | 3 | 5 | the repo's install lock, if any | full local gate |
| `build-quick` | 2 | 2 | 3 | — | preflight: touched modules |
| `office` | 1 | 1 | 1 | `word` / an office container | one document converter at a time |
| `vm-gate` | 4 | 4 | 5 | the repo's gate lock | runs in `wsl-vm` |
| `bench` | all | — | — | `machine` | drains the machine: nothing else is admitted while it runs |

`bench` takes a reserved resource `machine`. It is admitted only when no admitted job or
reservation is live, and holds the scheduler closed while it runs, so its numbers are not noise
(record-only runs are not counted).

### 2. Process Lifecycle Manager

`lipok.py hub run` is the **parent** of the job, for the job's whole life.

- **Process tree.** On Windows the child is created **suspended**, assigned to a new Job Object
  with `KILL_ON_JOB_CLOSE` and without any breakaway permission, and only then resumed. A process
  assigned after it started has already forked children that escape (spike 0.1c). Every
  descendant the job's processes create joins the job: a build tool's daemon, a test fork, an
  emulator. When the hub process exits, even when it is killed, Windows closes the last handle and
  kills the tree. Elsewhere the child gets its own session and process group (`setsid`); a
  descendant that calls `setsid()` itself leaves the group, so "no descendant escapes" holds on
  Windows only. A `systemd-run --user --scope` unit where systemd is available is **not built in
  v1** (deferred until a memory limit needs it).
- **What the Job Object does not hold** (measured in spike 0.1). The hub does not assume it
  controls anything outside its own process tree:

  | Outside the job | Why | What the hub does |
  |---|---|---|
  | a daemon the job *connected to* but did not start | it runs in another process tree | jobs use an isolated daemon (their own tool home, or incompatible JVM args) or none; `hub status --unmanaged` lists foreign daemons |
  | containers | `docker run` is only a client; the container lives in the Docker VM and survived the job in both attached and `-d` modes | `--label lipok.job=<id>`; stop by label on exit; reap by label after a crash (not built in v1) |
  | daemonised processes in WSL (`setsid`, `nohup`, services) | they survive `wsl.exe`'s death | where systemd is on, the job runs in its own `systemd-run --user` scope, stopped by its unit name on exit; elsewhere they outlive it (a process group or PID file inside the VM is not built in v1) |
  | shared machine services a job may start on first use (a device-bridge server, a language server) | if started inside the job, closing the job kills them for every other user | started by the job's caller *outside* any job before the job runs; the runner never starts or stops them, and a job never owns them (a `machine_services` declaration that starts them is not built in v1) |
  | a process that demands breakaway | without `BREAKAWAY_OK` its creation fails | the job fails with a named reason; the hub never grants breakaway |
  | everything already running before the job | not its descendants | never touched |
- **Identity.** A reservation records `pid` and the process **creation time**. "Alive" means both
  match: a reused PID is not the same owner.
- **Heartbeat.** The parent rewrites `heartbeat` in its ledger entry every 30 s. It also records
  the job's CPU seconds and the size of its output, and under admission writes the heartbeat to
  its locks' `meta.json` too.
- **Hung detection.** A job is `HUNG?` when its output has not grown *and* its CPU time has not
  moved for `hung_min`. The hub reports this. **Not built in v1.** The hub kills only on the
  job's own `timeout_min`, and only its own job.
- **Cleanup on every exit path.** `finally`, a console-control handler, and the Job Object as a
  last resort. Locks and the reservation are released. Containers the job labelled are stopped
  when its `cleanup.container_label` is true (below). Each cleanup action has 60 seconds. The end
  is written to history with the reason: `exit`, `timeout`, `killed`, or `parent-died` when found
  later by reaping.
- **Daemons.** A gate that must not leave a build-tool daemon behind runs with the repo's
  `daemon_policy`:
  - `none` (the default: the hub adds nothing; the job's own command keeps the daemon off, or on
    Windows the daemon dies with the Job Object);
  - `idle:<min>` (an idle timeout passed through the environment: the repository's
    `daemon_idle_env` table names the variables and their text, with `{min}`, `{s}` and `{ms}`
    filled in. The hub knows no tool, so which variable sets which tool's timeout is the
    repository's data);
  - `keep` (allowed; counting the daemon's memory in the job's class weight is **not built in
    v1**).

  Daemons the hub did not start are listed by `hub status --orphans`. The hub never stops them.
- **Containers.** A job that starts containers passes `--label lipok.job=<id>` (the hub sets
  `LIPOK_JOB` to the job id; it cannot label them itself). On exit the hub stops containers
  carrying its own label. Long-lived service containers (an office converter) started on demand
  and stopped when the last job that needs them ends (a reference count in the ledger) are **not
  built in v1**.

**Reaping.** Before admission, and on demand with `hub reap`, a ledger entry is reaped only with
proof: its owner (the `hub run` process) and, once spawned, the job's root are both provably
dead (gone, or the PID now carries another creation time, in the same `pid_space`), *and* its
heartbeat is older than 2 minutes. An owner that cannot be checked is never dead. A reservation
has no parent process, so it is reaped when its heartbeat alone is older than 2 minutes. Its
locks are released only if their `meta.json` names that job. A reaped job that was spawned gets
its history line from what the entry knew, marked `"recovered": true`. Each reap is appended to
`locks/broken.log`. The reaper never releases a lock without hub metadata. A lock taken by
`lipok.py lock acquire` (no `meta.json`) is never released by the hub at all: `hub why` names it
and its age, and breaking it stays the Manager's or the user's act, as today. A `lock run` lock
whose owner is proven dead is reclaimed only in admission step 5, exactly as `lock run` itself
reclaims it.

**Lock metadata, additively.** A hub-taken lock gets `locks/<resource>/meta.json`
`{job, pid, pid_start, pid_space, heartbeat, since}`, plus `child_pid` and `child_start` once the
job runs (`{job, reservation: true, pid_space, heartbeat, since}` for a reservation). The
`holder` file keeps its exact current format (`<repo>:hub/<job id> since <time>`), so older
`lipok.py` versions and running sessions read it unchanged.

**Ledger and history fields added by scheduling.** Under admission the ledger entry adds
`admitted`, `pid_space`, `locks`, `priority` and `enqueued`; a history line written by reaping
carries `recovered`; an ad-hoc run (`hub run … -- cmd…`) carries `"adhoc": true` and `cmd_hash`,
so a class's history is not read as the job's own command. `hub status --json` reports the ledger
as an object, `{running, reservations, queue}`.

### 3. MCP Lifecycle

Most agent clients start each stdio MCP server once **per session**. A server packaged as
`docker run -i --rm <image>` becomes one container per session. Ten idle sessions mean ten
containers and ten Node processes, doing nothing.

The hub does not manage MCP servers. Clients own them. Phase 1 gives facts. Changes are config the
user approves.

1. **Audit (report only).** `hub mcp` maps each running agent session to its MCP children
   (process tree, container labels or names). It lists duplicates per server, the working set
   and commit each one costs (a container's own memory sits in the Docker VM and is not counted),
   and containers whose client process is gone (orphans). No client and no server is named in
   its rule.
2. **Scope servers to the projects that need them.** A server goes into project scope instead of
   user scope. For Lipok lanes, the profile's `lane_setup` can write the worktree's local agent
   settings and leave out servers and plugins a lane does not need. Which settings keys disable
   which kind of server differs by client and must be confirmed per client before it is relied on.
3. **Share a server only when it is safe.** One shared instance (HTTP / streamable-HTTP transport,
   one container) replaces N stdio copies only if all of these hold:
   - the server supports a network transport and many clients at once;
   - it keeps no per-connection mutable state ("the current document") that another client could
     see or change;
   - concurrent writes are transactional or serialised;
   - it has no per-client identity or permission context, or it maps each client to its own;
   - a crash affects every client, so restart is automatic.

   A server that fails any of these stays per-session and is scoped, not shared.

### 4. Execution Backends

One interface, `lipok_runner.py`, shared by `gate-run` and `hub run`. Its docstring is the
contract; `tests/runner.sh` holds each rule as a behaviour test on the OS it applies to.

| Call | Returns | Contract |
|---|---|---|
| `spawn(cmd, cwd, env, limits, *, job, output)` | `Handle` | `cmd` is an argument list (no shell); `job` and `output` are keyword-only. `env` is laid over the caller's environment, never replaces it (`None` passes it as it is); `LIPOK_JOB` is set to `job`. The child's stdout and stderr go together, interleaved, into the one file `output`. `limits` accepts no key in v1 (any is a `ValueError`). A root that cannot start raises `OSError` and leaves no process. |
| `alive(handle)` | `bool` | the root's creation time still equals `handle.pid_start`. Works on a `Handle(job, pid, pid_start)` rebuilt from a ledger, with `native` `None`. |
| `wait(handle, timeout=None)` | exit code, or `None` when the timeout passed | never kills; only the spawning process can read the code (a rebuilt handle is a `ValueError`). |
| `usage(handle)` | `{cpu_seconds, peak_commit_bytes, processes}` | exact from the Job Object on Windows; best effort over the live group elsewhere (`peak_commit_bytes` `None`). Working set is sampled by the caller. |
| `kill_tree(handle)` | — | takes a final usage reading, then ends the tree once (idempotent); never touches a process outside it. |
| `cleanup(job)` | lines `OK` / `FAILED` / `TIMEOUT <action>` | stops containers labelled `lipok.job=<id>`, then runs the job's cleanup commands; each action is time-boxed (60 s) and a failing one never stops the next, so the caller always reaches its lock release. |
| `process_start(pid)` | creation time, or `None` | the OS's own unit, compared only on the machine that took it; an exited process counts as gone. |

The job's timeout is not a limit: the caller waits with it and calls `kill_tree` when it passes.
Machine services (a shared server a job uses) are the caller's too: started before `spawn`,
outside any job.

| Backend | Runs | Tree control | Accounting | Enforcement |
|---|---|---|---|---|
| `windows` | native processes; Git Bash scripts | Job Object | exact per job (CPU, peak commit); working set sampled | Job memory limit (phase 4, opt-in) |
| `posix` | native processes on Linux and other POSIX systems | new session and process group | best effort over the live group; working set sampled | — |
| `wsl` | `wsl.exe -d <distro> --exec …` (the job's env named in `WSLENV`) | its scope unit where systemd is on; `wsl.exe` in the host Job Object | counted against the `wsl-vm` pool; per-job only with cgroups | `systemd-run` scope `MemoryMax` where systemd is on |
| `docker` | `docker run --label lipok.job=<id>` | the label | `docker stats` by label (not built in v1) | `--memory`, `--cpus` |
| `gha` | nothing local: defers to cloud CI | — | the run's duration from `gh` | — |

`windows`, `posix`, `docker` and `wsl` are built; `gha` is **not built in v1**, and
`hub config-check` refuses it. A `docker` or `wsl` job opts in by its backend: the hub adds the
label and the limits to its client's command (`hub run`'s docstring, "backends"); an OOM inside
them is not read back, and the wsl backend's PID file and `docker stats` accounting are not built
in v1. Windows runs `windows`, `docker` and `wsl` jobs; elsewhere `posix` and `docker`.

**Placement follows the project, not the other way round.** A project runs where its tools
already live. The hub never moves a project into WSL or Docker on its own.
- Office COM automation, PowerShell tooling, a hardware-accelerated emulator: Windows.
- A Linux service stack: WSL.
- Builds on files that sit on the Windows drive stay on Windows. Crossing the VM file-system
  boundary makes them slower.

WSL and Docker Desktop share **one VM**. Its memory is a pool of the host budget, and a job in it
reserves from both.

**`act` is not a backend in v1.** It runs a workflow's Linux jobs in Docker containers. It has no
queue and no resource limits, and it does not cover the cases that need a local run at all:
Windows-only tools, emulators, exact benchmarks. Its default images are knowingly incomplete, and
several workflow keys are ignored (`concurrency`, `timeout-minutes`, `continue-on-error`). A
result from it is therefore not the cloud CI result. It may come back later as an opt-in `act`
backend for one narrow case: a private repository with no cloud minutes whose CI job is
Linux-only and runs cheaply in a container. Even then it runs as a hub job like any other.

### 5. CI Policy

**Not built in v1** (phase 5). `hub config-check` already checks `ci.mode` and
`publish_status`, but nothing routes a check or publishes a status yet.

Each repository declares one mode:

| Mode | When | Local | Cloud |
|---|---|---|---|
| `cloud-first` | the repository has cloud CI that runs | `preflight` only: fast checks, touched modules | the full gate is the required CI checks |
| `hybrid` | cloud CI runs, but some checks need this machine (office automation, emulator, exact benchmarks) | `preflight` + only the platform-bound jobs, through the queue | everything portable |
| `local-only` | no cloud CI or no minutes | the full gate, through the queue | — |

- A local result that matters is **published as a commit status** (`local/<job>`) on the exact
  SHA it ran on. Lipok's `required_checks` then make `verify-pr` and `wait-pr.sh` treat it like
  any other check, with no change to the protocol.
- **Retries.** A cloud failure that matches the profile's `infra_failures` is re-run once, as
  Lipok does today. A failure caused by the code is **never** re-run automatically, in the cloud
  or locally, and never "confirmed" by a second run elsewhere. It goes back to the item as a
  failure.
- Moving a repository from a full local gate to `cloud-first` changes Lipok's gate rule for that
  repository. That is the user's decision, recorded as a decision record. The hub provides the
  mode; it never switches a repository by itself.
- **Queue-aware deferral** (phase 5). For a `cloud-first` repository the full gate is cloud CI by
  definition. For a `hybrid` one, when the local queue for a portable job is longer than
  `defer_after_min`, the hub says so and offers the cloud run. It never decides silently.

### 6. Observability

All of it is files. Nothing has to be running.

| What | Where | Written by |
|---|---|---|
| machine samples, `"schema": 1` (CPU, physical memory total and available, commit total, limit and peak, pagefile use and peak, paging rate; top processes by working set and commit with `--processes`; GPU engines, memory and top processes with `--gpu`, Windows only) | `hub/samples/YYYY-MM-DD.jsonl` | `hub sample` (one shot; a scheduled task or a Lipok watch may call it) |
| per-job accounting, `"schema": 1` (wait, duration, CPU seconds, peak commit, peak working set, exit, verdict, SHA, reason; `adhoc` and `cmd_hash` for an ad-hoc command, `recovered` for a line written by reaping) | `hub/history/YYYY-MM.jsonl` | `hub run` at the end of each job, or the reaper |
| running and waiting jobs and reservations, with *why* each one waits | `hub/ledger/`, `hub/queue/` | `hub run`, `hub reserve`, admission |
| locks, their holder, age, PID liveness | `locks/` + `meta.json` | Lipok + hub |
| MCP footprint | printed | `hub mcp` |

VM memory (the WSL / Docker VM's share) is not in a sample: **not built in v1**. A section that
cannot be read on this OS is `{"available": false, "reason": …}`, and the command still exits 0.

- `hub status` gives one screen: running jobs (admitted or record-only) with their owner's
  liveness, the reservations, the queue in line order with the reason each waiter last wrote.
  `--unmanaged [--ws-mb N] [--commit-mb N]` lists heavy processes in no hub job's tree, and
  `--orphans` build daemons, watchers, emulators and containers no running job owns. Showing the
  budget used and free there is not built in v1.
- `hub why <job|reservation|lock>` names exactly what a job waits for, for example
  `cpu 7/9 reserved, needs 4` or `lock word held by <holder> for 14m, pid alive`, computed from
  the files as admission would.
- `hub report [--html <file>]` writes a static page from the history and samples: durations per
  repo and job, waits, failures by reason, weight drift (measured peak against the class weight).
  It is a file, not a server, like `plan_status.py --html`. **Not built in v1**: it prints
  `NOT IMPLEMENTED hub report` and exits 2.
- GPU use is **measured, not assumed**. `--gpu` samples include per-engine GPU utilisation and
  dedicated/shared GPU memory per process, so it shows whether an emulator renders on the GPU or
  in software on the CPU.

### 7. Repository Integration

A repository joins with one file, `~/.lipok/projects/<owner>-<repo>/hub.json`. It sits beside
the optional Lipok profile, so a repository can use the hub without running Lipok tasks:

```json
{
  "repo": "owner/name",
  "checkout": "C:/path/to/main/checkout",
  "ci": { "mode": "hybrid", "status_context_prefix": "local/" },
  "schedule": true,
  "daemon_idle_env": { "TOOL_DAEMON_OPTS": "-Didle.timeout={ms}" },
  "jobs": {
    "gate": {
      "class": "build-gate",
      "backend": "windows",
      "cmd": "bash scripts/gate.sh <out>",
      "resources": ["build-install"],
      "env": { "MAVEN_OPTS": "-Xmx2g" },
      "timeout_min": 45,
      "result": { "exit_code": true, "last_line": "GATE PASS" },
      "publish_status": true,
      "daemon_policy": "none"
    },
    "preflight": { "class": "build-quick", "backend": "windows", "cmd": "bash scripts/preflight.sh" }
  }
}
```

- `hub config-check --repo R [--json]` validates the file, and `machine.json` when present: known
  classes and backends, resources that are real lock names, a `cmd`, `env` and probes without
  secrets, numbers in range, no unknown or repeated key. `"schedule": true` needs `machine.json`.
  It reads and writes nothing else; a repository without `hub.json` is `NO HUB CONFIG <path>`
  (exit 3), and `hub run` refuses it the same way; only `hub reserve` (which needs `machine.json`)
  takes locks for a repository without one.
- A Lipok profile adopts the hub without any change to the protocol: its `gate` runs
  `lipok.py hub run --repo R --job gate`, and the output's last line is still the gate's own
  `GATE PASS` / `GATE FAIL`. **Not exercised in v1**, and two things stand in the way as built:
  the worker runs the gate through `gate-run`, which writes `<out>/gate.txt`, the same file
  `hub run --out <out>` writes for a job named `gate` (so the hub's `--out` must be another
  folder); and a lock in both the profile's `gate_resources` and the job's `resources` would make
  the hub's inner `lock run` wait on `gate-run`'s own lock forever (a `lock run` lock is not
  shared). `verify-pr` reads `gate-run`'s record either way, never the hub's history.
- `checkout` and a job's `probes` are checked by `config-check` but not used by `hub run` in v1:
  it runs in the current folder and runs no probes.
- Machine-specific numbers (budget, pools) stay in `machine.json`. Repository files hold only
  what the repository needs.

### 8. Safety

| Threat | Guard |
|---|---|
| Interfering with another active task | the hub signals only processes inside its own Job Object or process group, and stops only containers with its own label; everything else is reported |
| A lock left by a dead job | released only with proof (PID gone or creation time differs): by the reaper together with its ledger entry (which also needs a stale heartbeat), or reclaimed in admission step 5 on the proof alone, as `lock run` reclaims; only if `meta.json` names the job; logged to `broken.log` |
| A lock left by a non-hub holder | never released by the hub; `hub why` shows it; the Manager or the user breaks it, as today |
| Race at admission | one admission lock around read-sum-check-acquire-write; no subprocess inside it |
| Deadlock | all-or-nothing acquisition in sorted order; no hold-and-wait |
| Starvation | priority + age; backfill stops after `starvation_min` |
| PID reuse | PID + creation time |
| Hub killed mid-job | on Windows the Job Object kills the tree; on `posix` the job's group runs on until it ends; the next admission or `hub reap` then reaps the entry |
| Wrong result accepted | `gate-run`: exit code *and* expected last line *and* SHA *and* an unchanged tree (§9); `hub run` records exit code, last-line verdict and SHA, with no tree check in v1 |
| Silent policy change | enforcement and CI mode are per repository and off by default; turning them on is the user's choice |
| Destructive cleanup | the hub deletes no data: no volume prune, no image purge, no cache wipe. Disk cleanup is a report with commands for the user to run (**not built in v1**) |

### 9. Quality Gates

The stdout of a gate is evidence, not the verdict. The verdict is a **result record**,
`<out>/gate-result.json`, written by `lipok.py gate-run` (through the runner), not by the gate.
Its schema is `GATE_RESULT_FIELDS` in `lipok_runner.py`. `hub run` writes no such record in v1:
its result is the history line.

```json
{
  "schema": 1, "job": "j-20261204-201500-ab12", "repo": "owner/name", "job_name": "gate",
  "sha": "<40 hex>", "tree": { "before": "clean", "after": "clean" },
  "config": { "cmd": "bash scripts/gate.sh <out>", "sha256": "<hash of cmd + the files it names>" },
  "env": { "os": "Windows 10.0.26300", "runner": "lipok_runner <12 hex of its sha256>",
           "probes": { "java": "21.0.5" }, "vars": { "MAVEN_OPTS": "-Xmx2g" } },
  "exit_code": 0, "last_line": "GATE PASS", "verdict": "PASS",
  "started": "…", "ended": "…", "output": "gate.txt", "output_sha256": "<hash>"
}
```

A local result is accepted only when all of these hold:

1. **Exit code and success line agree.** With `exit_code: true` and `last_line: "GATE PASS"`,
   exit 0 together with a `GATE FAIL` line is `RESULT MISMATCH`. That counts as a failure and is
   recorded as a defect of the gate script. A gate with only one signal declares which one.
2. **Bound to a commit.** The runner records `HEAD` before the run and requires a clean tree (an
   explicit `--dirty` preflight records the hash of the diff and is never published or accepted
   by `verify-pr`). After the run it checks that `HEAD` and the tracked files are unchanged. A
   change makes the result `INVALID`.
3. **Bound to the gate's configuration.** `config.sha256` hashes the command and every file
   path in it that exists (the gate script). A result made by another version of the gate does
   not count for the current one.
4. **Bound to an environment.** `env` records the OS, the runner's version, the repository's
   declared probes (tool versions, one command each) and the declared variables that change the
   result. The record does not decide equality of environments. It makes a difference visible
   when two results disagree.
5. **Checked by `verify-pr`.** It reads the record, not the last line. The record's `sha` must
   equal the PR head, `verdict` must be `PASS`, both trees `clean`, `config.sha256` equal to the
   current gate's hash, and `output_sha256` must match the output file. A profile turns this on
   with `gate_record: required`; until then a record, when present, is checked, and today's rule
   applies when it is absent.
6. **Published on that SHA.** With `publish_status`, the runner sets the commit status
   `local/<job>` on the recorded SHA, not on whatever the branch points to by then. The status
   description carries the job id and the config hash prefix. **Not built in v1** (phase 5).

## CLI

One entry point, usable by any agent that can run a shell command. `lipok.py hub <command> …`
hands its arguments unchanged to `lipok_hub.py` beside it, so the output, the last line and the
exit code are that script's own; `python -I lipok_hub.py <command> …` is the same command. A
machine-readable result comes with `--json`; `lipok.py hub` alone prints the whole contract (the
script's docstring), and every built command but `sample` also prints its own part with `--help`.

```text
lipok.py hub run      --repo R --job J [--out DIR] [--priority P] [-- cmd…]
lipok.py hub reserve  --repo R --class C [--resources a,b] --holder H   # for runs the hub does not spawn
lipok.py hub release  --reservation ID
lipok.py hub heartbeat ID
lipok.py hub status   [--json] [--orphans] [--unmanaged [--ws-mb N] [--commit-mb N]]
lipok.py hub why      <job|reservation|lock> [--json]
lipok.py hub sample   [--processes] [--gpu] [--json]
lipok.py hub mcp      [--json]
lipok.py hub reap     [--dry-run] [--json]
lipok.py hub config-check --repo R [--json]
```

Not built in v1: `hub run --sha-check` and `--dirty` (a usage error, exit 2), and
`hub report [--since T] [--html FILE]` (`NOT IMPLEMENTED hub report`, exit 2).

Besides the refusals the docstring lists (2 usage, 3 `NO HUB CONFIG` / `NO JOB`, 4 `CONFIG FAIL`
/ `REFUSED` / did not start, 1 an unwritable ledger), `hub run` exits 0 for `PASS`, 4 for `FAIL`
or `RESULT MISMATCH`, 5 for `TIMEOUT`, 6 for `KILLED`, and 1 when the history line could not be
written; its own lines go to stderr, so
`hub run … > f 2>&1` ends with the job's last line. `--priority` names one of `machine.json`'s
priorities and matters only under admission (a record-only run ignores it with a warning).

`reserve` / `release` exist for clients that must run a command themselves (an agent that streams
output in its own tool). `reserve` needs `machine.json` only and goes through the same admission
as `hub run`. A reservation without a hub parent has no Job Object, so it carries a `heartbeat`
the caller refreshes (`hub heartbeat ID`, well within 2 minutes). It is reaped when the
heartbeat stops.

Codex, Gemini and other agents use the same commands. A small `AGENTS.md`-style snippet tells them
to wrap long builds in `hub run`. Nothing in the hub depends on Claude Code's session tools.

## What v1 is

v1 is the P0 package followed by phases 1–3 of the plan:
- the P0 package (exact-SHA results, honest exit codes, guaranteed lock release and tree stop,
  one lock policy for workers and executors);
- observation;
- accounting;
- **scheduling with admission and the queue**.

Observation alone does not stop the machine from being overloaded, so admission control is part
of v1. Enforcement of limits (phase 4), CI routing (phase 5) and the dashboard (phase 6) come
later. v1 is two new modules beside `lipok.py` — `lipok_runner.py` (the job runner, §4) and
`lipok_hub.py` (the hub's commands) — plus `lipok.py`'s `lock run`, `gate-run` and `hub`
commands, with no daemon, no server and no new dependency. Every existing gate keeps running
exactly as before unless a repository opts in.

Open questions recorded, not decided in v1: whether a starved head that waits only for a lock
should hold back waiters that do not need that lock; and whether the runner should expose a
public accessor for the tree state that `gate-run` now reads through private helpers.
