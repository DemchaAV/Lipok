# Changelog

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
