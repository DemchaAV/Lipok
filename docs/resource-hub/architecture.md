# Lipok Resource Hub — architecture

Status: **approved with changes (2026-12-04); v1 built (P0 and phases 1–3); phases 4–6 built
(enforcement, CI routing, the report page), each opt-in.** `hub run` is off for a repository
until its `hub.json` turns it on, and scheduling until that file says `"schedule": true`; a
memory limit, a `docker` or `wsl` backend, a gate daemon default and every CI rule are switched
on by their own keys in that file. `hub reserve` needs only `machine.json`, and the observation
commands and `hub report` are machine-wide and report only. Nothing else changes how Lipok runs.
What this document designs but the code does not build is marked **not built**. The
command-line contract in full is the docstring of `skills/lipok/scripts/lipok_hub.py`
(`lipok.py hub` alone prints it); the report page's is the docstring of `lipok_hub_report.py`,
the runner's that of `lipok_runner.py`. Plan: [plan.md](plan.md). Spike results:
[spikes.md](spikes.md).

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
  statuses, which Lipok's `required_checks`, `verify-pr`, `wait-pr.sh` and the Manager's watcher
  already read.
- **No daemon.** Every hub process is short-lived or is the parent of the job it runs. A
  waiting job waits in its own process. Nothing has to be running for the hub to be correct.
- **Python standard library only** (plus `ctypes` on Windows). No new runtime dependency.
- **Observe before enforcing.** Every rule is opt-in, and measurement comes first: `hub run` is record-only until `"schedule": true`. Weights come from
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
   │ ci plan / publish-status / report
   │
   ├─ Scheduler ─────── admission under one lock: budget + exclusive locks + live headroom
   │                    queue/ (waiters), ledger/ (running reservations)
   ├─ Lifecycle ─────── the job's process tree (Windows Job Object / process group),
   │                    PID + start time, heartbeat, timeout, memory limit, cleanup on any exit
   ├─ Backends ──────── windows · posix · docker · wsl (gha: not built)
   ├─ Result ────────── exit code + expected last line + commit SHA
   │                    → history record (gate-run adds the tree check and gate-result.json;
   │                      hub publish-status turns a passed gate-run record into a commit status)
   ├─ CI policy ─────── ci.mode routes each job (preflight / local / cloud); infra-only retry;
   │                    a cloud offer for a long-queued portable job
   ├─ Observability ─── machine samples, per-job accounting, history/*.jsonl, why-blocked,
   │                    the report page (lipok_hub_report.py)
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
waits, its process and heartbeat, and `output`: the path its output will be written to, as the
ledger entry has it once admitted; a reservation's entry has none) and sleeps in its own process.
It retries every 15–30 s with a little jitter. A waiter that is provably dead, or not provably
alive and quiet for 5 minutes, is dropped from the queue.

`"schedule": true` in a repository's `hub.json` turns admission on for that repository's runs and
needs `machine.json`. Without it `hub run` is record-only: it records the run and never waits for
the machine, only for the job's own locks.

**Crash at any point of admission or release.** Every step leaves something a later admission
can finish or undo:

| Crash after | Left behind | Recovery |
|---|---|---|
| taking some exclusive locks, before the ledger entry | locks whose `meta.json` names the job and its PID | the reaper sees the PID dead (or reused) and releases exactly those locks |
| writing the ledger entry, before the child started | an entry with the hub's PID and no child | reaped when that PID is dead |
| the child started; hub killed | on Windows the Job Object kills the tree; on `posix` the group keeps running, and the entry is not reaped while its root lives; entry, locks and labelled containers remain | reaped by PID once owner and root are dead; stopping the containers by label after a crash is not built (a job stops its own at its exit) |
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
  fires while the lock is free. **Not built.**
- A profile that requires the hub (`verify-pr` accepting a gate result only from a hub record)
  is **not built**: `hub run` writes no gate record, and `verify-pr` reads `gate-run`'s.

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
  Windows only, and on Linux for a job in its own cgroup (memory limit, below), which `setsid()`
  does not leave, where the kernel has `cgroup.kill`. A `wsl` job runs in its own `systemd-run --user --scope` unit where systemd
  answers inside the distro (backends, §4); a `systemd-run` scope for a `posix` job is **not
  built**.
- **What the Job Object does not hold** (measured in spike 0.1). The hub does not assume it
  controls anything outside its own process tree:

  | Outside the job | Why | What the hub does |
  |---|---|---|
  | a daemon the job *connected to* but did not start | it runs in another process tree | jobs use an isolated daemon (their own tool home, or incompatible JVM args) or none; `hub status --unmanaged` lists foreign daemons |
  | containers | `docker run` is only a client; the container lives in the Docker VM and survived the job in both attached and `-d` modes | `--label lipok.job=<id>` (added by the hub to a `docker` job's own `docker run`); stop by label on exit; reap by label after a crash (not built) |
  | daemonised processes in WSL (`setsid`, `nohup`, services) | they survive `wsl.exe`'s death | where `systemctl --user` answers inside the distro, a `wsl` job runs in its own `systemd-run --user --scope` unit `lipok-<job id>`, stopped by that unit name on exit; elsewhere they outlive it, after a `HUB RUN wsl limit skipped: <reason>` line (a process group or PID file inside the VM is not built) |
  | shared machine services a job may start on first use (a device-bridge server, a language server) | if started inside the job, closing the job kills them for every other user | started by the job's caller *outside* any job before the job runs; the runner never starts or stops them, and a job never owns them (a `machine_services` declaration that starts them is not built) |
  | a process that demands breakaway | without `BREAKAWAY_OK` its creation fails | the job fails with a named reason; the hub never grants breakaway |
  | everything already running before the job | not its descendants | never touched |
- **Identity.** A reservation records `pid` and the process **creation time**. "Alive" means both
  match: a reused PID is not the same owner.
- **Heartbeat.** The parent rewrites `heartbeat` in its ledger entry every 30 s. It also records
  the job's CPU seconds and the size of its output, and under admission writes the heartbeat to
  its locks' `meta.json` too.
- **Hung detection.** A job is `HUNG?` when its output has not grown *and* its CPU time has not
  moved for `hung_min`. The hub reports this. **Not built.** The hub kills only its own job: on
  the job's own `timeout_min`, on a stop request, and at its memory limit (below).
- **Memory limit** (opt-in per job). A job with `mem_limit` gets a limit on its whole tree:
  `"auto"` is the job's `commit_gb` (its own, else its class's) plus hub.json's
  `mem_limit_margin_gb` (2 when absent), or `mem_limit` is a number of GB. The runner enforces it
  as each OS measures memory: on Windows the Job Object's job memory limit (commit charge; an
  allocation past it fails in the process that asked, and the job reports it); on Linux a
  cgroup v2 child with `memory.max`, only where the runner can create one (in practice a caller in
  the host's real root cgroup; a delegated user session, a systemd unit or a CI service gives a
  reason). Where it cannot, the job runs exactly as without the limit after one line,
  `HUB RUN memory limit skipped: <reason>`. Once the runner reports a refused allocation (an OOM
  in the cgroup on Linux), `hub run` ends the job's own tree: verdict `KILLED`, reason
  `memory-limit`, never a guess from the exit code. A root that exits by itself after a
  violation keeps its own verdict, with reason `memory-limit` unless it passed. The ledger entry
  and the history line carry `mem_limit` `{bytes, enforced, [hit], [skipped]}`; `hub why` shows it.
  A `docker` or `wsl` job does not take this route: its limit goes to docker or systemd (§4).
  A memory limit for a job in a delegated Linux session (a `systemd-run --user --scope` route) is
  **not built**.
- **Cleanup on every exit path.** `finally`, a console-control handler, and the Job Object as a
  last resort. Locks and the reservation are released. Containers the job labelled are stopped
  when its `cleanup.container_label` is true (below), and always for a `docker` job. Each cleanup
  action has 60 seconds. The end is written to history with the reason: `exit`, `timeout`,
  `killed`, `memory-limit`, or `parent-died` when found later by reaping.
- **Survivors.** When a job's root exits by itself, `hub run` lists the processes still running
  before it ends the tree: those in the job's own tree (its Job Object, or its process group) are
  provably the job's and end with it; one an earlier sample saw in the tree that has left it (a
  POSIX descendant that called `setsid()`) is reported, never signalled (on Linux, a job in its own cgroup ends it with that cgroup, where the kernel has
  `cgroup.kill`). One `HUB RUN survivor …`
  line each on stderr, and the history line carries `survivors` `[{pid, name, start, in_job,
  killed}]`; `hub why` counts them.
- **Daemons.** A gate that must not leave a build-tool daemon behind runs with a `daemon_policy`:
  - `none` (the default: the hub adds nothing; the job's own command keeps the daemon off, or on
    Windows the daemon dies with the Job Object);
  - `idle:<min>` (an idle timeout passed through the environment: the repository's
    `daemon_idle_env` table names the variables and their text, with `{min}`, `{s}` and `{ms}`
    filled in. The hub knows no tool, so which variable sets which tool's timeout is the
    repository's data);
  - `keep` (allowed; it does not keep the job's own processes, which end with its tree on every
    OS, and a `keep` job with survivors gets one more line saying so; counting the daemon's
    memory in the job's class weight is **not built**).

  hub.json's `gate_daemon_default: "idle:<min>"` gives that policy to every job of a gate class
  (`heavy-emulator`, `build-gate`, `vm-gate`) that declares no `daemon_policy` of its own, and
  then needs a `daemon_idle_env` table like any idle job; the resolved job says
  `daemon_default: true`. A job that declares a policy (`none` included) keeps its own;
  `build-quick`, `office` and `bench` never take the default; without the key nothing changes.
  Daemons the hub did not start are listed by `hub status --orphans`. The hub never stops them.
- **Containers.** A job that starts containers passes `--label lipok.job=<id>` (the hub sets
  `LIPOK_JOB` to the job id). A `docker` job's own `docker run` gets the label from the hub
  (§4); a container started any other way is labelled only by the job. On exit the hub stops
  containers carrying its own label, and only those. Long-lived service containers (an office
  converter) started on demand and stopped when the last job that needs them ends (a reference
  count in the ledger) are **not built**.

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
| `spawn(cmd, cwd, env, limits, *, job, output)` | `Handle` | `cmd` is an argument list (no shell); `job` and `output` are keyword-only. `env` is laid over the caller's environment, never replaces it (`None` passes it as it is); `LIPOK_JOB` is set to `job`. The child's stdout and stderr go together, interleaved, into the one file `output`. `limits` accepts one key, `memory_bytes` (the whole tree's memory, enforced by the OS: the Job Object's job memory limit on Windows, a cgroup v2 child's `memory.max` on Linux); any other key is a `ValueError`, and `None` or `{}` is no limit. A root that cannot start raises `OSError` and leaves no process. |
| `alive(handle)` | `bool` | the root's creation time still equals `handle.pid_start`. Works on a `Handle(job, pid, pid_start)` rebuilt from a ledger, with `native` `None`. |
| `wait(handle, timeout=None)` | exit code, or `None` when the timeout passed | never kills; only the spawning process can read the code (a rebuilt handle is a `ValueError`). |
| `usage(handle)` | `{cpu_seconds, peak_commit_bytes, processes}` | exact from the Job Object on Windows; best effort over the live group elsewhere (`peak_commit_bytes` `None`). Working set is sampled by the caller. |
| `members(handle)` | PIDs | the tree's live processes now (the Job Object's on Windows, the process group's elsewhere): exactly the processes `kill_tree` ends; `[]` after it. |
| `memory_limit_skip()` | reason, or `None` | `None` where `spawn` can enforce `memory_bytes` on this machine (always on Windows; on Linux only with a writable cgroup v2 parent that hands down `memory`); otherwise the one-line reason the caller prints before it spawns without the limit. |
| `memory_limit_hit(handle)` | `bool` | true once the tree was held at its `memory_bytes` limit (a refused allocation on Windows, an `oom` in the cgroup on Linux); the caller decides what follows. |
| `kill_tree(handle)` | — | takes a final usage reading, then ends the tree once (idempotent); never touches a process outside it. |
| `cleanup(job)` | lines `OK` / `FAILED` / `TIMEOUT <action>` | stops containers labelled `lipok.job=<id>`, then runs the job's cleanup commands; each action is time-boxed (60 s) and a failing one never stops the next, so the caller always reaches its lock release. |
| `process_start(pid)` | creation time, or `None` | the OS's own unit, compared only on the machine that took it; an exited process counts as gone. |

The job's timeout is not a limit: the caller waits with it and calls `kill_tree` when it passes.
Machine services (a shared server a job uses) are the caller's too: started before `spawn`,
outside any job.

| Backend | Runs | Tree control | Accounting | Enforcement |
|---|---|---|---|---|
| `windows` | native processes; Git Bash scripts | Job Object | exact per job (CPU, peak commit); working set sampled | the job memory limit, with `mem_limit` (§2) |
| `posix` | native processes on Linux and other POSIX systems | new session and process group (and its own cgroup under a memory limit) | best effort over the live group; working set sampled | a cgroup v2 `memory.max`, with `mem_limit`, only where `memory_limit_skip()` is `None`; otherwise a named skip |
| `wsl` | `wsl.exe -d <distro> --exec …` (the job's `distro`; its env and `LIPOK_JOB` named in `WSLENV`) | the scope unit `lipok-<job id>` where systemd answers in the distro; `wsl.exe` in the host Job Object | the `wsl.exe` client's tree only; the VM's own use is not read (not built) | `systemd-run --user --scope -p MemoryMax=… -p CPUQuota=…` where `systemctl --user` answers in the distro; else `HUB RUN wsl limit skipped: <reason>` |
| `docker` | the job's own `docker run …`, with `--label lipok.job=<id>`, `--memory` and `--cpus` inserted after `run` | the label | the client's tree only; `docker stats` by label is not built | `--memory`, `--cpus` |
| `gha` | nothing local: defers to cloud CI | — | the run's duration from `gh` | — |

`windows`, `posix`, `docker` and `wsl` are built; `gha` is **not built**, and
`hub config-check` refuses it. A `docker` or `wsl` job opts in by its backend: the hub adds the
label and the limits to its client's command (`hub run`'s docstring, "backends"). Their memory
number is the job's `mem_limit` when it has one, else its `ws_gb`; their CPU number is the
vector's `cpu`. A `docker` job's `cmd` is a `docker run …` without its own `-m`/`--memory`,
`--cpus`, `--cpu-period`, `--cpu-quota` or `lipok.job` label (those are the hub's: a hub.json `cmd` with any
of them fails `config-check`, `CONFIG FAIL`, and an ad-hoc `-- cmd` is `REFUSED`). A `wsl` job needs `distro` (refused for any other backend). The ledger entry and the
history line of either carry `backend_limit` `{backend, memory_bytes, cpus, enforced, …}`
(`label` for docker; `distro` and `unit`, or `distro` and `skipped`, for wsl); `enforced` says
the limits were handed to docker or systemd. An OOM inside them is not read back, docker's swap
is not capped (a job's own `--memory-swap` stands), and the wsl backend's PID file and
`docker stats` accounting are not built. Windows runs `windows`, `docker` and `wsl` jobs;
elsewhere `posix` and `docker`.

**Placement follows the project, not the other way round.** A project runs where its tools
already live. The hub never moves a project into WSL or Docker on its own.
- Office COM automation, PowerShell tooling, a hardware-accelerated emulator: Windows.
- A Linux service stack: WSL.
- Builds on files that sit on the Windows drive stay on Windows. Crossing the VM file-system
  boundary makes them slower.

WSL and Docker Desktop share **one VM**. Its memory is a pool of the host budget, and a job in it
reserves from both.

**`act` is not a backend (not built).** It runs a workflow's Linux jobs in Docker containers. It has no
queue and no resource limits, and it does not cover the cases that need a local run at all:
Windows-only tools, emulators, exact benchmarks. Its default images are knowingly incomplete, and
several workflow keys are ignored (`concurrency`, `timeout-minutes`, `continue-on-error`). A
result from it is therefore not the cloud CI result. It may come back later as an opt-in `act`
backend for one narrow case: a private repository with no cloud minutes whose CI job is
Linux-only and runs cheaply in a container. Even then it runs as a hub job like any other.

### 5. CI Policy

Built, opt-in through hub.json's `ci` object: a hub.json without `ci` routes nothing, re-runs
nothing and offers nothing, and its runs behave as before. The hub routes by *saying* where each
check belongs; it never cancels, re-routes or switches anything by itself.

Each repository declares one mode, `ci.mode` (a `ci` object without a mode is `local-only`), and
each job a `ci_role`: `preflight` (fast checks before the push), `platform` (needs this machine:
office automation, an emulator, exact benchmarks) or `portable` (the default: could run anywhere).
The route of a job follows from the two:

| Mode | When | `preflight` job | `platform` job | `portable` job |
|---|---|---|---|---|
| `cloud-first` | the repository has cloud CI that runs | preflight | cloud | cloud |
| `hybrid` | cloud CI runs, but some checks need this machine | preflight | local | cloud |
| `local-only` | no cloud CI or no minutes | preflight | local | local |

- **`hub ci plan --repo R [--json]`** prints each job's route, `<job> <local|cloud|preflight>
  (<ci_role>)`, and last `CI PLAN mode=<mode> local=<n> cloud=<n> preflight=<n>`. It reads hub.json
  and writes nothing. Without `ci`: `NO CI MODE <path>` (exit 3).
- **`hub run --repo R --preflight [--out DIR] [--priority P]`** runs every `preflight` job in name
  order, one `hub run` each (the same admission, locks, ledger and history), and stops at the
  first that does not pass: last line `PREFLIGHT PASS <n>` (exit 0), `PREFLIGHT FAIL <job>
  <verdict>` (the verdict may be `NOT RECORDED`) with that run's exit code, or `PREFLIGHT STOPPED <job> <verdict>` (exit 6) after a stop
  request; a run that exits 0 without a PASS line ends it with exit 1. It reads `ci_role` only, with or without `ci`; no job marked preflight is
  `NO PREFLIGHT JOBS <path>` (exit 3). A `hub run --job J` whose route is cloud still runs, since
  the caller chose it, after one stderr line `HUB RUN ci: job J is left to cloud CI in mode M`.
- **Commit status.** `hub publish-status <job> --repo R --record <gate-result.json or its folder>
  [--publish] [--json]` sets one commit status for a gate run that passed. It needs hub.json's
  `ci` and the job's `publish_status: true` (else `REFUSED`, before any record is read). It trusts
  the record only as `verify-pr` trusts it, through `lipok.py`'s own record check with the
  record's `sha` as the head: schema 1, verdict `PASS`, both trees clean, `config.sha256` equal to
  the hash the repository's **Lipok profile** gate gets at that commit (so no profile is a
  refusal too), the output's hash; and further the record's `job_name` equal to `<job>` and its
  `repo` equal to R. The status is `success` on the record's exact `sha`, context
  `ci.status_context_prefix` (`local/` when absent) plus `<job>`, description `<record job id>
  config <first 12 hex of config.sha256>`. **Dry-run by default**: without `--publish` it prints
  the `gh api` call and `PUBLISH DRY-RUN <context> <sha12>`; with it, `PUBLISHED <context> <sha12>`
  or `PUBLISH FAILED …` (exit 1). The status vouches for the Lipok profile's gate at that commit,
  not for the hub.json job's `cmd`, and the job's ci route is not consulted. Only `gate-run`
  writes such a record (its `job_name` is `gate`); `hub run` writes none. Adding the context to
  the profile's `required_checks` makes `verify-pr`, `wait-pr.sh` and the Manager's watcher treat
  it like any other check; that edit is the profile owner's.
- **Retries.** Only with `ci` in hub.json. A run that ends `FAIL` or `RESULT MISMATCH` by its own
  exit (never `TIMEOUT`, `KILLED` or a run at its memory limit) has its output searched for each of
  the Lipok profile's `infra_failures`, as a plain substring. A match is an infrastructure
  failure: the job runs once more exactly as the first time (a new job id; with `--out` the
  first output is kept as `DIR/<job>.attempt1.txt`), and the re-run is never re-run. No profile,
  no list or no match is a code failure: **never** re-run, locally or in the cloud, and never
  "confirmed" by a second run elsewhere. The history line's `retry` records it: `"none"`,
  `{reason: "infra: <pattern>", attempt: 1}`, or `{reason, attempt: 2, of: <first job id>}`;
  `hub why` links the two runs.
- **Queue-aware deferral.** Only for a `hybrid` repository with `ci.defer_after_min` set, a
  `portable` job, and a run under admission. While it is queued, each try estimates its wait from
  the class medians in history (the last 20 runs of each class, within three month files) of
  what runs and waits ahead of it (`wait_estimate` in the queue entry). Above `defer_after_min`
  minutes it says once on stderr `HUB RUN OFFER <job id>: estimated wait <m> min >
  defer_after_min <n>; this job is portable and can run in cloud CI instead`, and once more past
  twice that. The job keeps waiting: acting on the offer is the caller's. The queue entry, the
  ledger entry and the history line carry `offer`; `hub why` shows it. A class with no history
  gives no estimate and no offer.
- **Moving a repository to `cloud-first`** changes Lipok's gate rule for that repository. That
  is its owner's decision, recorded with the template
  [cloud-first-decision.md](cloud-first-decision.md), one repository at a time. **The hub never
  switches a mode by itself**: that record and the owner's own edit of hub.json do.

### 6. Observability

All of it is files. Nothing has to be running.

| What | Where | Written by |
|---|---|---|
| machine samples, `"schema": 1` (CPU, physical memory total and available, commit total, limit and peak, pagefile use and peak, paging rate; top processes by working set and commit with `--processes`; GPU engines, memory and top processes with `--gpu`, Windows only; memory and CPU per process category with `--categories`, below) | `hub/samples/YYYY-MM-DD.jsonl`, kept 31 days (below) | `sample_once`, one sampler at a time per machine (below): `hub sample` (one shot; a scheduled task may call it) and callers that load `lipok_hub.py` by path; read back by `read_series` |
| per-job accounting, `"schema": 1` (wait, duration, CPU seconds, peak commit, peak working set, exit, verdict, SHA, reason (`exit`, `timeout`, `killed`, `memory-limit`, `parent-died`); `adhoc` and `cmd_hash` for an ad-hoc command, `recovered` for a line written by reaping; `mem_limit`, `backend_limit`, `survivors`, `retry` and `offer` only where they apply (§2, §4, §5)) | `hub/history/YYYY-MM.jsonl` | `hub run` at the end of each job, or the reaper |
| running and waiting jobs and reservations, with *why* each one waits (a queue entry under deferral adds `wait_estimate` and, once offered, `offer`) | `hub/ledger/`, `hub/queue/` | `hub run`, `hub reserve`, admission |
| locks, their holder, age, PID liveness | `locks/` + `meta.json` | Lipok + hub |
| MCP footprint | printed | `hub mcp` |
| the report page | the `--out` file (never inside `hub/`) | `hub report` |

VM memory (the WSL / Docker VM's share) is not in a sample: **not built**. A section that
cannot be read on this OS is `{"available": false, "reason": …}`, and the command still exits 0.

**The categories block** (`hub sample --categories`; `take_sample(categories=True, home=…)` for a
caller that loads `lipok_hub.py` by path) puts every
process of the process table into exactly one category, the first rule that matches:

| Category | The rule |
|---|---|
| `hub-builds` | in the tree of a running hub job whose owner or root is proven alive (`ledger_view`, `managed_pids`): a Gradle daemon inside a job counts here |
| `docker` | under a container shim (`containerd-shim*`, `conmon`): a container's own processes |
| `lipok-dashboard` | its script is `lipok_dashboard.py`, `lipok_hub.py dashboard` or `lipok.py hub dashboard` |
| `lipok-watchers` | its script is `lipok_watch.py`, `wait-pr.sh` or `watch-session.sh` |
| `lipok-hub` | its script is `lipok_hub.py` or `lipok.py hub`, or it is the process taking the sample |
| `claude-desktop` | the Claude desktop app: a program (the command line's first word, never the text a shell runs) in its folders — `WindowsApps\Claude_*`, `Packages\Claude_*` where its Chrome native host lives, `AnthropicClaude`, `Claude.app`, a Linux build's `claude-desktop` or `claude-desktop-bin` (this program rule only: not when its path also has a `claude-code` folder); an `electron` whose command line names such a folder; or a program named `claude` with an Electron helper's `--type=` (`renderer`, `utility`, `gpu-process`, `zygote`, `crashpad-handler`, `broker`). On Linux, a system `electron`'s helper whose command line names none of these folders is `other` |
| `claude-code` | the Claude Code CLI: any other program named `claude` (the one the desktop app downloads into a `claude-code` folder included), or node / bun / deno running the `@anthropic-ai/claude-code` package or a script named `claude` |
| `java-gradle` | Java / Gradle (all JVMs): `java` or `javaw`, Gradle and Kotlin compile daemons included |
| `docker` | `dockerd`, `containerd`, `containerd-shim*`, `docker`, `docker-proxy`, `docker-init`, `com.docker.*`, Docker Desktop, `vpnkit*` |
| `wsl` | `vmmem*` (the WSL 2 VM, Docker Desktop's under its WSL 2 backend included), `wsl`, `wslhost`, `wslservice`, `wslrelay` |
| `other` | anything else |

A script is the first word of the command line, or after an interpreter (a shell, node, bun,
deno, python, py) its first word that is not an option or the value of one (a shell's `-o` and `-O`; python's
and node's `-X`, `-W`, `-r`, `--require`, `--import`, `--loader`). A child is classified by its own command
line: a shell a Claude Code session started is `other`, unless it is in a hub job's tree.

```json
"categories": {"available": true, "count": 416, "cpu_interval_s": 1.35, "cpu_count": 12,
  "claude-code": {"count": 19, "ws": 4033470464, "private_ws": 1855356928, "commit": 3824066560,
                  "cpu": 0.39, "cpu_rows": 19},
  "wsl": {"count": 1},
  "lipok": {"count": 3, "ws": 130392064, "private_ws": 93536256, "commit": 108613632,
            "cpu": 5.31, "cpu_rows": 3},
  "...": "one object for each of the ten categories, always present"}
```

- `count` is the table's row count, and the categories' counts add up to it. The machine's
  totals stay in the `memory` and `commit` sections; `lipok` (the Lipok overhead: watchers,
  dashboard and the hub's own processes) sums three of the categories and is not one itself.
- `ws`, `private_ws` and `commit` are bytes summed over the rows where the OS gave the number. A
  key no row had is absent (`wsl` above: the `wslservice` service refuses a limited query).
- `cpu` is the percent of the whole machine (`cpu_count` logical CPUs) the category used over the
  sample's interval: the kernel + user CPU time of each process is read in process before and
  after it (`GetProcessTimes` on Windows, `utime` + `stime` of `/proc/<pid>/stat` on Linux), and
  only a process present at both reads with the same pid and start counts. `cpu_rows` says how
  many it covers. A category with no such process has no `cpu` key; `0` always means measured.
  `cpu_interval_s` is the time between the two reads, longer than `interval_s`. The
  categories' `cpu` need not add up to the `cpu` section's `percent`: a process this user cannot
  open (no start time) is not measured, and the windows differ. `lipok-hub` includes the sampling
  process itself, so the cost of the measurement shows in the `lipok` overhead.
- The block starts no process (no `docker`, `wsl`, `tasklist` or PowerShell): Docker and WSL
  are recognised by process names. A ledger that cannot be judged leaves `hub-builds` empty and
  adds `notes`. A process table that cannot be read makes the block
  `{"available": false, "reason": …}`.
- The block is additive: records stay `"schema": 1`, and a reader without it ignores the key.

**Sample storage and retention.** A sample is one line of `hub/samples/YYYY-MM-DD.jsonl`, the
UTC date of its `t`, appended in one write (`append_line`), so lines are in time order within a
file. Each write then prunes (`prune_samples(home, days, now)`): the day files of the last
`days` UTC dates up to the sample's are kept, its own date included, and older ones are deleted.
`days` is `LIPOK_HUB_SAMPLE_DAYS` (a whole number, 1 to 3650), 31 when unset. `hub report`'s
default window is the last 30 × 24 h, which starts on the UTC date 30 days back: keeping 31
dates, today's included, keeps every sample a default report reads. The variable is
used rather than a `machine.json` key because sampling must work on a machine with no
`machine.json` (it is needed only for admission). A value that is not such a number keeps 31:
a typo never deletes more. Only regular files whose name is exactly `YYYY-MM-DD.jsonl` (a real
date) in that folder are deleted. Other names, folders and links are left alone, and links are
not followed. `hub sample` prints a bad value, or a file it could not delete (on Windows, one a
reader holds open: the next write tries again), as a `NOTE …` line on stderr. The exit code
stays 0 and the sample stays written. `hub report --days N` shows only the days still kept, so
a value below 31 also shortens the default `hub report`.

**Reading samples back: `read_series(home, since, fields, points, agg="max", now=None)`**,
for a caller that loads `lipok_hub.py` by path (the dashboard's Resources view). It returns a plain
JSON-serialisable dict:

```json
{"since": 1765000000.0, "until": 1765086400.0, "t": [1765000300.0, "..."],
 "values": {"memory.physical_available": [8123456512, "..."], "categories.docker.ws": [null, "..."]},
 "gaps": [[1765010000.0, 1765020000.0]], "agg": "max",
 "samples": 288, "skipped": 0, "notes": []}
```

- `since` is epoch seconds or an ISO UTC time `YYYY-MM-DDTHH:MM:SS[Z]`. `fields` are dotted paths
  into a record (`cpu.percent`, `memory.physical_available`, `categories.docker.ws`). A missing
  key, a section that is `{"available": false, …}`, or a value that is not a finite number is
  `null` for that point, never 0. Bad arguments (`since`, empty `fields`, a `points` below 1,
  an unknown `agg`, a `now` that is not a finite number) are a `ValueError`. The files never cause an exception: a line that is not a JSON object, has
  another `schema` or has no readable `t` is skipped and counted in `skipped`, and a file that
  cannot be read is a line in `notes`.
- **Bounded reads.** Only the day files dated from the UTC date of `since` minus
  `SERIES_SLACK_S` (120 s) on are opened. In the oldest of them, the start is found by bisecting
  on the lines' `t`, aimed at that same point: lines are in time order only to within seconds,
  since a sample is stamped when it starts and appended when it ends. The probes read
  `SERIES_PROBE` (4 KiB) at a time on an unbuffered file, until the start is within
  `SERIES_BLOCK` (16 KiB). So the bytes read are the window's own lines plus the slack's, at most
  one block, one line and two probes per halving, however long the history is. Lines are parsed
  one by one and only the asked fields are kept, so memory grows with samples × fields. A clock
  stepped back by more than the slack inside the oldest file can hide lines stamped before the
  step. `skipped` counts damaged lines among those read, the slack and the last block included. A line whose `t` cannot be read counts as
  inside the window, so damage costs bytes read but never drops a sample. One kind of damage
  does drop samples, to keep the reads bounded: a stretch of `SERIES_LINE_MAX` (1 MiB) with no
  newline. A probe stops there (at most 1 MiB and one probe read), the bisection treats it as
  inside the window, and the reading of that file ends at the stretch: one `skipped` line, a
  `notes` line `hub/samples/<file>: no newline in 1048576 bytes from byte <n>; the rest of the
  file is skipped`, and the file's later samples are not read (a gap when nothing else covers
  them). When the stretch lies before `since` in the oldest file, the bisection can stop before
  it, so that can be up to the file's whole window. A damaged file of any length then costs at most two capped probes per halving plus
  one capped line and one `SERIES_BLOCK` of read-ahead, never a whole read: about 1 MiB per
  halving, some 20 MiB for a 32 MiB file, on every call while the file stays damaged. Each
  probe copies its bytes once, so the cost is linear in the bytes read. `tests/hub.sh` checks
  this on 7 days × 288 samples, counting every byte through a wrapped `open`.
- **Thinning.** With more samples than `points`, the span from the first to the last sample is
  cut into `points` equal buckets. Each non-empty bucket gives one point, at its last sample's
  `t`. Each field's value is the bucket's `agg` over its non-null values: `max` by default, so a
  memory or CPU peak stays visible; `min` for a field whose dip is the alarm, such as
  `memory.physical_available`; or `last`. The value is `null` when the bucket has no number.
  With `points` samples or fewer, every sample is a point.
- **Gaps, never interpolation.** On the samples before thinning, a stretch with no sample is a
  `[start, end]` gap in epoch seconds when it is longer than `max(SERIES_GAP_MIN_S (60 s), 3 ×
  the longer of the spacings beside it)`. With no spacing beside it (a lone sample, or none) the
  limit is `SERIES_GAP_S` (900 s). So a 10-minute hole in the dashboard's 15 s samples is a gap,
  and the change from 15 s to the watcher's 5 minutes is not. This includes the stretch from
  `since` to the first sample and from the last sample to `now`. A bucket can straddle a gap,
  and the `gaps` list is what marks that.

**One sampler per machine (per `LIPOK_HOME`, which is one per machine in normal use): `sample_once(home, min_interval_s=10, processes=False, gpu=False,
categories=True, interval=0.5)`**, for a caller that loads `lipok_hub.py` by path (the
watcher every 5 minutes while a task runs, the dashboard every 15 s while a tab is open) and for
`hub sample` itself. It takes one sample (`take_sample`, the categories block by default, with
`home`'s ledger), appends it (`append_line`) and prunes (`prune_samples`), all under the
sampler lock, unless another sampler is at it or a sample was written too recently. Several
callers together therefore give one sample per period, not one each.

- **No process, any thread.** Nothing on its path starts a process: no `docker`, `wsl`,
  `tasklist`, PowerShell or `ps`. Process times are read through the OS API or `/proc`, and on
  another OS a holder's liveness rests on its pid alone. It sets no signal handler, changes no
  folder and holds nothing between calls but the modules it loaded, so a server thread may call
  it while another thread does too (`lipok_runner.py` is loaded once, under a lock). `tests/hub.sh` checks this with an
  audit hook that records every process start, `ctypes` lookups of `CreateProcess*` included.
- **The sampler lock** is `<home>/hub/sampler.lock`, created exclusively. Its holder is never
  waited for: held, the call returns at once (reading or removing the file may retry for a few
  seconds while Windows refuses it to another process for a moment). It names its holder: `pid`, `pid_start` and `pid_space` (as a
  ledger entry does), `thread`, `since` and a token. A lock whose holder is proven dead (its pid
  gone, or alive with another start time, in this pid space) is taken over, and so is one older
  than `SAMPLER_STALE_S` (120 s, `admit.lock`'s rule) whoever holds it: a sample takes a second
  or two. A fresh lock with an unknown holder (another pid space, a file still being written) is
  respected. A takeover renames the old file aside and checks that it moved the file it judged
  (the same record and modification time). When a faster sampler replaced it in between, that
  file itself is put back (never over a newer one) and the call skips. A lock file that cannot be
  written is removed again and the call is an error, so no lock is left that nobody holds. A
  takeover does not spend one of the call's four tries. Before it appends, a sampler reads the
  lock again and writes nothing when it no longer holds it (a takeover of a lock thought stale,
  or a put-back that failed): it returns `locked`. The lock is removed at the end only while it
  still holds the caller's token, so a holder that was taken over never removes its
  successor's (the read and the removal are two steps, so after 120 s that is very likely but
  not certain). Two samples in one period are then left to a narrow case: three samplers on a
  dead or stale lock in the same moment, one of them losing the lock just after its check.
- **The rate floor** is checked under the lock: the call skips while the newest written sample's
  `t` is less than `min_interval_s` seconds old (`last_sample_t(home, now)`: the largest `t` in
  the last 64 KiB of the newest day file dated today or earlier, or of the one before it when
  that one has no readable `t`, as on a new day; up to 1 MiB when a tail holds no readable
  line). A `t` in the future (a clock set
  back) is no floor. `t` is whole seconds taken when the sample starts, so a caller passes a
  little less than its period. `0` turns the floor off. A `min_interval_s` that is not a finite
  number of at least 0 is a `ValueError`.
- **The result** is a plain JSON-serialisable dict, never an exception for the files:

```json
{"written": true, "path": ".../hub/samples/2026-12-11.jsonl", "record": {"schema": 1, "t": "...", "...": "..."}, "notes": []}
{"written": false, "skip": "locked", "holder": {"pid": 4242, "thread": "MainThread", "since": "2026-12-11T10:00:00Z", "state": "alive"}}
{"written": false, "skip": "rate", "last_t": "2026-12-11T10:00:00Z", "age_s": 4.2, "min_interval_s": 10}
{"written": false, "skip": "error", "error": "cannot write .../hub/sampler.lock: ..."}
```

  `state` is `alive` or `unknown`: a dead holder's lock is taken over, and one that could not be
  (Windows refused the rename every time) is reported as `unknown`. `notes` are the retention
  problems `hub sample` prints as `NOTE` lines. An error (the hub folder, the lock file or the
  samples folder cannot be written, the counters raise `OSError`) leaves no lock behind.
- **`hub sample`** goes through the same lock with the floor off: a person asking for a sample
  gets one unless another sampler is taking one at that moment. Then it writes nothing and ends
  `REFUSED another sampler holds <path>: pid <pid> thread <name> since <time> (<state>); try
  again in a moment`, exit 4, Lipok's code for a refusal. It is not exit 0, because the sample
  that was asked for was not taken, and a script reading 0 as done would be wrong. A scheduled
  task that runs `hub sample` while the dashboard or the watcher samples gets this 4 now and
  then: for it, 4 means skipped, not failed.

**Who samples.** Two callers keep the record without anyone running `hub sample`, both in their
own process through `sample_once` (no child process), each counting its outcomes (`written`,
`locked`, `rate`, `error`) and never failing on one:

| Caller | When | Period / floor | Off, test period |
|---|---|---|---|
| the Manager's watcher (`lipok_watch.py`) | while a watch runs: after its first poll, then every period from the start of the pass that took the last; not under `watch --once`, nor in an `arm` that finds a watcher already running | 300 s / 290 s (29/30 of the period) | `LIPOK_WATCH_SAMPLE=0`; `LIPOK_WATCH_SAMPLE_S=<seconds>` |
| the dashboard's server (`hub dashboard --serve`) | while a tab is open: its event stream is open, or for 3 periods (45 s) after a page request or the stream's end; the thread ends when no tab is open and starts again with the next | 15 s / 14 s | `LIPOK_DASHBOARD_SAMPLE=0`; `LIPOK_DASHBOARD_SAMPLE_S=<seconds>` |

The floor is a little under the period, so drift never skips one; whichever caller comes first
writes the period's sample, the others get `rate` or `locked`. The watcher's registry record
(`~/.lipok/watchers/<id>.json`) carries a `sampling` object: `on` (whether it samples), `every_s`,
the counters `written`, `locked`, `rate`, `error`, and `last` (the last outcome), `last_at`,
`last_ms` (its duration) and `last_error` (at most 300 characters). `LIPOK_WATCH_SAMPLE` and
`LIPOK_DASHBOARD_SAMPLE` accept `0` (off) or `1` (empty or unset: on); the test periods take
seconds, above 0 for the watcher and from 0.1 to below a day for the dashboard, the floor staying
the same share of the period. Anything else is a usage error (the watcher's `ERROR usage: …`, the
dashboard's exit 2). A dashboard whose `LIPOK_HOME` is not a folder takes no sample, since
`sample_once` would create it. With neither running, nothing samples.

- `hub status` gives one screen: running jobs (admitted or record-only) with their owner's
  liveness, the reservations, the queue in line order with the reason each waiter last wrote.
  `--unmanaged [--ws-mb N] [--commit-mb N]` lists heavy processes in no hub job's tree, and
  `--orphans` build daemons, watchers, emulators and containers no running job owns. Showing the
  budget used and free there is not built.
- `hub why <job|reservation|lock>` names exactly what a job waits for, for example
  `cpu 7/9 reserved, needs 4` or `lock word held by <holder> for 14m, pid alive`, computed from
  the files as admission would.
- `hub report --html --out FILE [--days N] [--json]` (`lipok_hub_report.py`, the arguments
  handed on unchanged) writes one static, self-contained page from the ledger, the history and
  the samples of the last N days (30 by default): the jobs running now, runs **by repo and
  class** and the recent runs; waits and durations **per class** (p50 and p90); failures by
  verdict and reason; weight drift **per class and job** (the measured peak working set and
  commit against the job's own ledger vector where one exists, else the class preset; ad-hoc runs
  left out); the MCP footprint from `--processes` samples; machine pressure over time. Each
  section says "no data" when its source is empty. It is a file, not a server, and it writes
  nothing else. `--json` prints the computed record. With `--html` the last line is `REPORT <path>` (exit
  0); nothing in
  range is `NOTHING TO REPORT …` (exit 3, no file); an `--out` that is a folder or lies inside the
  hub folder is `REFUSED` (exit 4). Drift for a job with no ledger entry compares against the
  class preset, since history lines carry no vector, so a hub.json override can read as drift.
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
  "ci": { "mode": "hybrid", "status_context_prefix": "local/", "defer_after_min": 30 },
  "schedule": true,
  "mem_limit_margin_gb": 2,
  "gate_daemon_default": "idle:10",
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
      "ci_role": "platform",
      "mem_limit": "auto",
      "publish_status": true
    },
    "unit": {
      "class": "build-quick",
      "backend": "docker",
      "cmd": "docker run --rm builder:1 ./run-tests.sh",
      "mem_limit": 4,
      "ci_role": "portable"
    },
    "linux-gate": {
      "class": "vm-gate",
      "backend": "wsl",
      "distro": "Ubuntu",
      "cmd": "bash scripts/gate.sh",
      "ci_role": "portable"
    },
    "preflight": {
      "class": "build-quick",
      "backend": "windows",
      "cmd": "bash scripts/preflight.sh",
      "ci_role": "preflight"
    }
  }
}
```

- `hub config-check --repo R [--json]` validates the file, and `machine.json` when present: known
  classes and backends, resources that are real lock names, a `cmd`, `env` and probes without
  secrets, numbers in range, no unknown or repeated key. `"schedule": true` needs `machine.json`.
  It reads and writes nothing else; a repository without `hub.json` is `NO HUB CONFIG <path>`
  (exit 3), and `hub run` refuses it the same way; only `hub reserve` (which needs `machine.json`)
  takes locks for a repository without one. With `--json` each job comes back resolved (its
  vector, `daemon_policy` and `daemon_default`, `mem_limit_bytes`, `distro`, `backend_limits`,
  `ci_role`, `ci_mode`, `defer_after_min`).
- The example's keys beyond phase 3, each off when absent: `ci` (§5: `mode`,
  `status_context_prefix`, `defer_after_min` in whole minutes) with each job's `ci_role`
  (`preflight`, `platform` or `portable`, the default); `mem_limit` (`"auto"` or GB) and the
  file's `mem_limit_margin_gb` (§2); `gate_daemon_default` (§2, "Daemons"; here the `gate` and
  `linux-gate` jobs take `idle:10`, the build-quick ones do not); the `docker` and `wsl`
  backends, the latter with its `distro` (§4).
- Lipok executors run their long builds through `hub run` when the repository has a hub.json:
  `references/item.md`, "Long builds through the hub", is that rule (the job that runs the build,
  `--out` in the item's own work folder, a refusal reported and the command run as before, never
  inside a `lock run` or `lock acquire` hold on the job's `resources`).
- The worker's gate is never wrapped in `hub run`: `gate-run` already holds the profile's
  `gate_resources` and writes the record `verify-pr` reads (`references/worker.md`, step 4.1). A
  profile's `gate` may itself call `lipok.py hub run --repo R --job <job> --out <folder>`, and the
  output's last line is still the gate's own `GATE PASS` / `GATE FAIL`, only when that job's
  `resources` share no lock with `gate_resources` (the hub's inner `lock run` would wait on
  `gate-run`'s own lock for ever: a `lock run` lock is not shared) and its `--out` is not
  `gate-run`'s `<out>` (a job named `gate` writes `<out>/gate.txt`, the file `gate-run` writes).
  The worker compares the two before the chunk's first gate and stops `BLOCKED` on an overlap.
  `verify-pr` reads `gate-run`'s record either way, never the hub's history.
- `checkout` and a job's `probes` are checked by `config-check` but not used by `hub run`: it runs
  in the current folder and runs no probes.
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
| Wrong result accepted | `gate-run`: exit code *and* expected last line *and* SHA *and* an unchanged tree (§9); `hub run` records exit code, last-line verdict and SHA, with no tree check |
| Silent policy change | enforcement and CI mode are per repository and off by default; turning them on is the user's choice; the hub never switches a CI mode, re-routes a job or publishes a status on its own (`publish-status` is a dry run without `--publish`) |
| Destructive cleanup | the hub deletes no data: no volume prune, no image purge, no cache wipe. Disk cleanup is a report with commands for the user to run (**not built**) |

### 9. Quality Gates

The stdout of a gate is evidence, not the verdict. The verdict is a **result record**,
`<out>/gate-result.json`, written by `lipok.py gate-run` (through the runner), not by the gate.
Its schema is `GATE_RESULT_FIELDS` in `lipok_runner.py`. `hub run` writes no such record:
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
6. **Published on that SHA.** `hub publish-status <job> --repo R --record <record> --publish`
   (§5) sets the commit status `<status_context_prefix><job>` (`local/<job>` by default) on the
   record's own `sha`, not on whatever the branch points to by then, only for a job with
   `publish_status: true` and only after `verify-pr`'s own record check (point 5) with that `sha`
   as the head and the profile gate's hash taken at that commit. The
   status description carries the job id and the first 12 hex of the config hash. Without
   `--publish` it is a dry run.

## CLI

One entry point, usable by any agent that can run a shell command. `lipok.py hub <command> …`
hands its arguments unchanged to `lipok_hub.py` beside it, so the output, the last line and the
exit code are that script's own; `python -I lipok_hub.py <command> …` is the same command. A
machine-readable result comes with `--json`; `lipok.py hub` alone prints the whole contract (the
script's docstring), and every built command but `sample` also prints its own part with `--help`.

```text
lipok.py hub run      --repo R --job J [--out DIR] [--priority P] [-- cmd…]
lipok.py hub run      --repo R --preflight [--out DIR] [--priority P]   # every ci_role preflight job
lipok.py hub reserve  --repo R --class C [--resources a,b] --holder H   # for runs the hub does not spawn
lipok.py hub release  --reservation ID
lipok.py hub heartbeat ID
lipok.py hub status   [--json] [--orphans] [--unmanaged [--ws-mb N] [--commit-mb N]]
lipok.py hub why      <job|reservation|lock> [--json]
lipok.py hub sample   [--processes] [--gpu] [--categories] [--json]
lipok.py hub mcp      [--json]
lipok.py hub reap     [--dry-run] [--json]
lipok.py hub config-check --repo R [--json]
lipok.py hub ci plan  --repo R [--json]
lipok.py hub publish-status <job> --repo R --record <gate-result.json or its folder> [--publish] [--json]
lipok.py hub report   --html --out FILE [--days N] [--json]   # at least one of --html and --json
lipok.py hub sessions [--all] [--stale-min N] [--json]         # the Lipok sessions and their state
lipok.py hub dashboard --html --out FILE [--repo R] [--task T]
lipok.py hub dashboard --serve [--idle-min N] [--max-hours N] [--port-file FILE] [--repo R] [--task T]
                       [--port N] [--allow-host NAME]...
```

Not built: `hub run --sha-check` and `--dirty` (a usage error, exit 2).

`hub report` is `lipok_hub_report.py` beside `lipok_hub.py`, given the arguments unchanged: its
output, last line (`REPORT <path>`) and exit code (0 done, 1 the page could not be written, 2
usage, 3 nothing to report, 4 refused) are the report's own.
`hub dashboard` is `lipok_dashboard.py` beside it, given the arguments unchanged in the same way
(last line `DASHBOARD <FILE> tasks=<n> sessions=<m>`, or with `--serve`
`DASHBOARD STOPPED interrupt|idle|lifetime|closed`, or `DASHBOARD LIVE <port file>` when a server
of the same port file already runs: it starts nothing, prints that server's `DASHBOARD SERVE <URL>`
and exits 0; `REFUSED`, exit 4, when that server is on another `--port` or does not accept one
of its `--allow-host` names). It reads the state files and writes only its port file and, while a tab is open,
the machine samples (above, "Who samples"); `--port N` and `--allow-host NAME` are for a proxy on
the same machine (README, "Phone through Tailscale"). `hub sessions` reads
`<LIPOK_HOME>/sessions` (last line `SESSIONS shown=<n> active=<a> stale=<s> ended=<e>
skipped=<k> stale_after=<m>m`).

Besides the refusals the docstring lists (2 usage, 3 `NO HUB CONFIG` / `NO JOB`, 4 `CONFIG FAIL`
/ `REFUSED` / did not start, 1 an unwritable ledger), `hub run` exits 0 for `PASS`, 4 for `FAIL`
or `RESULT MISMATCH`, 5 for `TIMEOUT`, 6 for `KILLED`, and 1 when the history line could not be
written; its own lines go to stderr, so
`hub run … > f 2>&1` ends with the job's last line. A code alone is not enough (4 is also a
refusal, 3 `NO HUB CONFIG` or `NO JOB`): the stderr line `HUB RUN <verdict> exit=<code> …`, or a
refusal's last line, names what happened. `hub run --preflight` ends `PREFLIGHT PASS <n>` (exit
0), `PREFLIGHT FAIL <job> <verdict|NOT RECORDED>` (that run's exit code), `PREFLIGHT STOPPED <job> <verdict>`
(exit 6) or `NO PREFLIGHT JOBS <path>` (exit 3). `--priority` names one of `machine.json`'s
priorities and matters only under admission (a record-only run ignores it with a warning).

`reserve` / `release` exist for clients that must run a command themselves (an agent that streams
output in its own tool). `reserve` needs `machine.json` only and goes through the same admission
as `hub run`. A reservation without a hub parent has no Job Object, so it carries a `heartbeat`
the caller refreshes (`hub heartbeat ID`, well within 2 minutes). It is reaped when the
heartbeat stops.

Codex, Gemini and other agents use the same commands. For Lipok executors the rule to wrap long
builds in `hub run` is `references/item.md`, "Long builds through the hub" (§7); for other
agents an instruction snippet is not shipped: their own instructions name the commands. Nothing
in the hub depends on Claude Code's session tools.

## What v1 is

v1 is the P0 package followed by phases 1–3 of the plan:
- the P0 package (exact-SHA results, honest exit codes, guaranteed lock release and tree stop,
  one lock policy for workers and executors);
- observation;
- accounting;
- **scheduling with admission and the queue**.

Observation alone does not stop the machine from being overloaded, so admission control is part
of v1. v1 is two new modules beside `lipok.py` — `lipok_runner.py` (the job runner, §4) and
`lipok_hub.py` (the hub's commands) — plus `lipok.py`'s `lock run`, `gate-run` and `hub`
commands, with no daemon, no server and no new dependency. Every existing gate keeps running
exactly as before unless a repository opts in.

After v1, phases 4–6 were built. Each hub.json key they add is off when absent, and a hub.json
without them runs exactly as before:
- **enforcement** (phase 4): the job memory limit (`mem_limit`), the `docker` and `wsl` backends
  with their limits and label, `gate_daemon_default` and the survivors report (§2, §4); and the
  rule that Lipok executors run long builds through `hub run` (§7);
- **CI routing** (phase 5): `ci.mode` and `ci_role`, `hub ci plan`, `hub run --preflight`,
  `hub publish-status`, infra-only retries and the deferral offer (§5);
- **the report page** (phase 6): `lipok_hub_report.py`, reached as `hub report` (§6).

Their exit checks need weeks of real use (phase 4: limits stable for two weeks; phase 5: a
month of local/cloud agreement for each switched repository) and are open in [plan.md](plan.md).

Open questions recorded, not decided in v1: whether a starved head that waits only for a lock
should hold back waiters that do not need that lock; and whether the runner should expose a
public accessor for the tree state that `gate-run` now reads through private helpers.
