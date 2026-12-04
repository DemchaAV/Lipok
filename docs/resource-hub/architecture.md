# Lipok Resource Hub — architecture

Status: **approved with changes (2026-12-04), not implemented.** Nothing here changes how Lipok
runs today. Plan: [plan.md](plan.md). Spike results: [spikes.md](spikes.md).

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
   │ run / reserve / release / status / sample / why / report / config-check / reap
   │
   ├─ Scheduler ─────── admission under one lock: budget + exclusive locks + live headroom
   │                    queue/ (waiters), ledger/ (running reservations)
   ├─ Lifecycle ─────── the job's process tree (Windows Job Object / process group),
   │                    PID + start time, heartbeat, timeout, cleanup on any exit
   ├─ Backends ──────── windows · wsl · docker · gha (defer to cloud CI)
   ├─ Result ────────── exit code + expected last line + commit SHA + tree check
   │                    → history record, optional GitHub commit status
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
5. Take every exclusive resource the job needs, **all or nothing**, in sorted order, through the
   same code as `lipok.py lock acquire`. If any is held, release what was taken in this step.
6. Write the reservation to `ledger/<job>.json`, then release the admission lock.

A job that does not fit writes `queue/<job>.json` (priority, enqueued, its vector, and the reason
it waits) and sleeps in its own process. It retries every 15–30 s with a little jitter.

**Crash at any point of admission or release.** Every step leaves something a later admission
can finish or undo:

| Crash after | Left behind | Recovery |
|---|---|---|
| taking some exclusive locks, before the ledger entry | locks whose `meta.json` names the job and its PID | the reaper sees the PID dead (or reused) and releases exactly those locks |
| writing the ledger entry, before the child started | an entry with the hub's PID and no child | reaped when that PID is dead |
| the child started; hub killed | the Job Object kills the tree; entry, locks and labelled containers remain | reaped by PID; containers stopped by label |
| the child finished, before the release | entry and locks with a dead PID | reaped; the history line is written from what the entry knew, marked `recovered` |

The admission lock itself is a lock file that Lipok's `file_lock` takes over when it is older than
120 s. Nothing that can take that long runs inside admission: no subprocess, no network call. A
test holds the lock for 121 s and shows that the takeover cannot interleave with a live admission.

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
  fires while the lock is free.
- In phase 4 a profile may require the hub: `verify-pr` then accepts a gate result only from a
  hub record.

**Fairness.** Order is priority first, then the time a job was queued. A smaller job may pass a
blocked bigger one (backfill) only while the bigger one has waited less than `starvation_min`.
After that, nothing of lower or equal priority is admitted until the head fits. A heavy job
cannot be starved by a stream of small ones.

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

`bench` takes a reserved resource `machine`. It is admitted only when the ledger is empty and
holds the scheduler closed while it runs, so its numbers are not noise.

### 2. Process Lifecycle Manager

`lipok.py hub run` is the **parent** of the job, for the job's whole life.

- **Process tree.** On Windows the child is created **suspended**, assigned to a new Job Object
  with `KILL_ON_JOB_CLOSE` and without any breakaway permission, and only then resumed. A process
  assigned after it started has already forked children that escape (spike 0.1c). Every
  descendant the job's processes create joins the job: a build tool's daemon, a test fork, an
  emulator. When the hub process exits, even when it is killed, Windows closes the last handle and
  kills the tree. Elsewhere the child gets its own process group (`setsid`); where systemd is
  available it runs in a `systemd-run --user --scope` unit.
- **What the Job Object does not hold** (measured in spike 0.1). The hub does not assume it
  controls anything outside its own process tree:

  | Outside the job | Why | What the hub does |
  |---|---|---|
  | a daemon the job *connected to* but did not start | it runs in another process tree | jobs use an isolated daemon (their own tool home, or incompatible JVM args) or none; `hub status --unmanaged` lists foreign daemons |
  | containers | `docker run` is only a client; the container lives in the Docker VM and survived the job in both attached and `-d` modes | `--label lipok.job=<id>`; stop by label on exit; reap by label after a crash |
  | daemonised processes in WSL (`setsid`, `nohup`, services) | they survive `wsl.exe`'s death | the WSL backend records a process group inside the VM and kills it on exit |
  | shared machine services a job may start on first use (a device-bridge server, a language server) | if started inside the job, closing the job kills them for every other user | declared as `machine_services` and started *outside* any job before the job runs; a job never owns them |
  | a process that demands breakaway | without `BREAKAWAY_OK` its creation fails | the job fails with a named reason; the hub never grants breakaway |
  | everything already running before the job | not its descendants | never touched |
- **Identity.** A reservation records `pid` and the process **creation time**. "Alive" means both
  match: a reused PID is not the same owner.
- **Heartbeat.** The parent rewrites `heartbeat` in its ledger entry every 30 s. It also records
  the job's CPU seconds and the size of its output.
- **Hung detection.** A job is `HUNG?` when its output has not grown *and* its CPU time has not
  moved for `hung_min`. The hub reports this. It kills only on the job's own `timeout_min`, and
  only its own job.
- **Cleanup on every exit path.** `finally`, a console-control handler, and the Job Object as a
  last resort. Locks and the reservation are released. Containers the job labelled are stopped
  (below). The end is written to history with the reason: `exit`, `timeout`, `killed`, or
  `parent-died` when found later by reaping.
- **Daemons.** A gate that must not leave a Gradle or Kotlin daemon behind runs with the repo's
  `daemon_policy`:
  - `none` (`--no-daemon`, or the daemon dies with the Job Object);
  - `idle:<min>` (an idle timeout passed through the repo's own Gradle properties);
  - `keep` (allowed, but then the daemon's memory is counted in the job's class weight).

  Daemons the hub did not start are listed by `hub status --orphans`. The hub never stops them.
- **Containers.** A job that starts containers passes `--label lipok.job=<id>`. On exit the hub
  stops containers carrying its own label. Long-lived service containers (an office converter)
  are started on demand and stopped when the last job that needs them ends (a reference count in
  the ledger).

**Reaping.** Before admission, a ledger entry is reaped when its PID is gone or its creation time
differs, *and* its heartbeat is older than 2 minutes. Its locks are released only if their
`meta.json` names that job. Each reap is appended to `locks/broken.log`. A lock without hub
metadata (taken directly through `lipok.py lock`) is never released by the hub: `hub why` names
it and its age, and breaking it stays the Manager's or the user's act, as today.

**Lock metadata, additively.** A hub-taken lock gets `locks/<resource>/meta.json`
(`job`, `pid`, `pid_start`, `heartbeat`). The `holder` file keeps its exact current format, so
older `lipok.py` versions and running sessions read it unchanged.

### 3. MCP Lifecycle

Most agent clients start each stdio MCP server once **per session**. A server packaged as
`docker run -i --rm <image>` becomes one container per session. Ten idle sessions mean ten
containers and ten Node processes, doing nothing.

The hub does not manage MCP servers. Clients own them. Phase 1 gives facts. Changes are config the
user approves.

1. **Audit (report only).** `hub mcp` maps each running agent session to its MCP children
   (process tree, container labels or names). It lists duplicates per server, the memory and
   commit each one costs, and containers whose client process is gone (orphans).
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

One interface: `spawn(cmd, cwd, env, limits) → handle`, `alive(handle)`, `usage(handle)`,
`kill_tree(handle)`, `cleanup(job)`.

| Backend | Runs | Tree control | Accounting | Enforcement |
|---|---|---|---|---|
| `windows` | native processes; Git Bash scripts | Job Object | exact per job (CPU, peak commit); working set sampled | Job memory limit (phase 4, opt-in) |
| `wsl` | `wsl.exe -d <distro> -- setsid …`; PID file inside the distro | process group in the VM; `wsl.exe` in the host Job Object | counted against the `wsl-vm` pool; per-job only with cgroups | `systemd-run` scope `MemoryMax` where systemd is on |
| `docker` | `docker run --label lipok.job=<id>` | the label | `docker stats` by label | `--memory`, `--cpus` |
| `gha` | nothing local: defers to cloud CI | — | the run's duration from `gh` | — |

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
| machine samples (CPU, available memory, commit and limit, pagefile use and peak, paging rate, VM memory, GPU by process) | `hub/samples/YYYY-MM-DD.jsonl` | `hub sample` (one shot; a scheduled task or a Lipok watch may call it) |
| per-job accounting (wait, duration, CPU seconds, peak commit, peak working set, exit, result, SHA, reason) | `hub/history/YYYY-MM.jsonl` | `hub run` at the end of each job |
| running and waiting jobs, with *why* each one waits | `hub/ledger/`, `hub/queue/` | scheduler |
| locks, their holder, age, PID liveness | `locks/` + `meta.json` | Lipok + hub |
| MCP footprint | printed | `hub mcp` |

- `hub status` gives one screen: budget used and free, running jobs, the queue, blocked reasons.
- `hub why <job>` names exactly what a job waits for, for example `cpu 7/9 reserved, needs 4` or
  `lock word held by <holder> for 14m, pid alive`.
- `hub report [--html <file>]` writes a static page from the history and samples: durations per
  repo and job, waits, failures by reason, weight drift (measured peak against the class weight).
  It is a file, not a server, like `plan_status.py --html`.
- GPU use is **measured, not assumed**. Samples include per-process GPU engine utilisation and
  dedicated/shared GPU memory, so it shows whether an emulator renders on the GPU or in software
  on the CPU.

### 7. Repository Integration

A repository joins with one file, `~/.lipok/projects/<owner>-<repo>/hub.json`. It sits beside
the optional Lipok profile, so a repository can use the hub without running Lipok tasks:

```json
{
  "repo": "owner/name",
  "checkout": "C:/path/to/main/checkout",
  "ci": { "mode": "hybrid", "status_context_prefix": "local/" },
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

- `hub config-check --repo R` validates the file: known classes and backends, resources that are
  real lock names, a `cmd` without secrets, numbers in range.
- A Lipok profile adopts the hub without any change to the protocol. Its `gate` becomes
  `lipok.py hub run --repo R --job gate --out <out>`. The worker still captures the output, and
  the output's last line is still the gate's own `GATE PASS` / `GATE FAIL`.
- Machine-specific numbers (budget, pools) stay in `machine.json`. Repository files hold only
  what the repository needs.

### 8. Safety

| Threat | Guard |
|---|---|
| Interfering with another active task | the hub signals only processes inside its own Job Object or process group, and stops only containers with its own label; everything else is reported |
| A lock left by a dead job | reaped only with proof (PID gone or creation time differs, *and* a stale heartbeat), only if `meta.json` names the job; logged to `broken.log` |
| A lock left by a non-hub holder | never released by the hub; `hub why` shows it; the Manager or the user breaks it, as today |
| Race at admission | one admission lock around read-sum-check-acquire-write; no subprocess inside it |
| Deadlock | all-or-nothing acquisition in sorted order; no hold-and-wait |
| Starvation | priority + age; backfill stops after `starvation_min` |
| PID reuse | PID + creation time |
| Hub killed mid-job | Job Object kills the tree; the next admission reaps the reservation |
| Wrong result accepted | exit code *and* expected last line *and* SHA *and* an unchanged tree (§9) |
| Silent policy change | enforcement and CI mode are per repository and off by default; turning them on is the user's choice |
| Destructive cleanup | the hub deletes no data: no volume prune, no image purge, no cache wipe. Disk cleanup is a report with commands for the user to run |

### 9. Quality Gates

The stdout of a gate is evidence, not the verdict. The verdict is a **result record**,
`<out>/gate-result.json`, written by the runner, not by the gate:

```json
{
  "schema": 1, "job": "j-20261204-201500-ab12", "repo": "owner/name", "job_name": "gate",
  "sha": "<40 hex>", "tree": { "before": "clean", "after": "clean" },
  "config": { "cmd": "bash scripts/gate.sh <out>", "sha256": "<hash of cmd + the files it names>" },
  "env": { "os": "Windows 10.0.26300", "runner": "lipok 1.1.0", "probes": { "java": "21.0.5" },
           "vars": { "MAVEN_OPTS": "-Xmx2g" } },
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
   description carries the job id and the config hash prefix.

## CLI

One entry point, usable by any agent that can run a shell command. A machine-readable result
comes with `--json`.

```text
lipok.py hub run      --repo R --job J [--out DIR] [--priority P] [--sha-check|--dirty] [-- cmd…]
lipok.py hub reserve  --repo R --class C [--resources a,b] --holder H   # for runs the hub does not spawn
lipok.py hub release  --reservation ID
lipok.py hub status   [--json] [--orphans]
lipok.py hub why      <job|reservation>
lipok.py hub sample   [--processes] [--gpu]
lipok.py hub report   [--since T] [--html FILE]
lipok.py hub mcp
lipok.py hub reap     [--dry-run]
lipok.py hub config-check --repo R
```

`reserve` / `release` exist for clients that must run a command themselves (an agent that streams
output in its own tool). A reservation without a hub parent has no Job Object, so it carries a
`heartbeat` the caller refreshes (`hub heartbeat ID`). It is reaped when the heartbeat stops.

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
later. v1 is one new module beside `lipok.py`, with no daemon, no server and no new dependency.
Every existing gate keeps running exactly as before unless a repository opts in.
