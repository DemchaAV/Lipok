"""lipok_hub.py - the resource hub's command line. Run with `python -I lipok_hub.py <command> ...`.

Status: every command is built (`run` without --sha-check and --dirty, which are a usage error);
`report` is lipok_hub_report.py beside this file (cmd_report), `dashboard` lipok_dashboard.py
(cmd_dashboard). The table is the contract of
docs/resource-hub/architecture.md, "CLI"; every command is also `lipok.py hub <command>`.

Commands (a machine-readable result comes with --json; the last line is the one to read):
  run      --repo R --job J [--out DIR] [--priority P] [--sha-check|--dirty] [-- cmd...]
                                   run a job as its parent, under admission (built:
                                   without --sha-check, --dirty)
           --repo R --preflight [--out DIR] [--priority P]
                                   run R's preflight jobs (ci_role), one hub run each
  reserve  --repo R --class C [--resources a,b] --holder H
                                   reserve for a run the hub does not spawn
  release  --reservation ID        end a reservation
  heartbeat ID                     refresh a reservation's heartbeat
  status   [--json] [--orphans] [--unmanaged [--ws-mb N] [--commit-mb N]]
                                   running jobs, reservations, the queue; --orphans lists
                                   daemons, emulators and containers that no running job
                                   owns, --unmanaged heavy processes that belong to no hub
                                   job (architecture sections 1 and 2)
  sessions [--all] [--stale-min N] [--json]
                                   the Lipok sessions under <LIPOK_HOME>/sessions and
                                   their state (active, stale, ended)
  why      <job|reservation>       why a job waits, or who holds what it needs (and <lock>)
  sample   [--processes] [--gpu] [--categories]
                                   one machine sample, under the machine's sampler lock
                                   (REFUSED, exit 4, while another sampler holds it;
                                   sample_once is the in-process entry point)
  report   --html --out FILE [--days N] [--json]
                                   the hub's report page from the ledger, history and samples
                                   (lipok_hub_report.py: its arguments, output, last line and
                                   exit code; at least one of --html and --json)
  dashboard --html --out FILE [--repo R] [--task T]
           --serve [--idle-min N] [--max-hours N] [--port-file FILE] [--repo R] [--task T]
                   [--port N] [--allow-host NAME]...
                                   one page of the Lipok projects, tasks, plans, agents,
                                   sessions and the machine, with what needs you first
                                   (decisions, blocks, stalls, lost sessions, finished and idle
                                   tasks), each task's state, and no secret or chat text,
                                   written to FILE or served on 127.0.0.1 with a token (--port:
                                   a fixed port; --allow-host: a Host name a proxy on this
                                   machine keeps), updating in place when the state files
                                   change and sampling the machine while a tab is open, until
                                   Ctrl-C, N idle minutes (default 30; an open tab is never
                                   idle, a closed one idle from its event stream's end), N hours
                                   (default 12) or every task it shows closed (lipok_dashboard.py:
                                   its arguments, output, last line and exit code)
  mcp      [--json]                agent sessions, their MCP servers, duplicates, orphans
  reap     [--dry-run] [--json]    end ledger entries whose owner is gone, with proof
  config-check --repo R [--json]   check a repository's hub.json, and machine.json when present
  ci       plan --repo R [--json]  where each job's check runs under R's ci.mode
  publish-status <job> --repo R --record <gate-result.json or its folder> [--publish] [--json]
                                   set a passed gate record as a commit status (dry-run
                                   unless --publish)

Exit codes (Lipok's): 0 done, 1 a file could not be read or written, or (publish-status) gh
failed, 2 usage, 3 not found, 4 refused.

run: `run --repo R --job J [--out DIR] [-- cmd...]` runs one job of R's hub.json (load_job,
below) in the current folder as its parent, and records it. Without `"schedule": true` in
hub.json it is record-only: no admission, no budget, no queue - it never waits for the machine
(only for the job's own locks, as lock run does). With it, the run waits for admission first
(schedule, below). A repository without hub.json is untouched: `NO HUB CONFIG <path>` (exit 3);
`NO JOB <job> ...` (exit 3); a hub.json that fails config-check is refused with its reasons,
last line `CONFIG FAIL <reasons>` (exit 4); a job whose backend this machine does not run is
REFUSED (exit 4): Windows runs windows, docker and wsl; elsewhere posix and docker (a wsl job:
`REFUSED job J runs on the wsl backend, which needs wsl.exe (Windows); this machine's is
posix`). --sha-check and --dirty are not built yet and
are a usage error. `--priority P` (a name: letters, digits, - and _) places a run under admission
in line (schedule, step 4): P must be one of machine.json's priorities, else `REFUSED priority P is
not one of machine.json priorities (...)` (exit 4); without it a run comes after every listed
priority. A record-only run never waits for the machine: there --priority is ignored, with a
WARNING on stderr.
  command  the job's cmd split as gate-run splits the profile gate (as lipok.py gate_words:
           shlex.split, POSIX rules, then <out> replaced by --out inside each word; a cmd naming
           <out> needs --out); on Windows the program is found as gate-run finds it (lipok.py
           gate_program). `-- cmd...` replaces the cmd for an ad-hoc run (its words as given,
           <out> replaced the same way). No shell: `$VAR` and `%VAR%` in cmd reach the program
           as text. env is laid over the caller's environment, which the job inherits; an env
           value holding a reference ($VAR, ${VAR}, %VAR%, ... as config-check reads them) is
           REFUSED (exit 4), since it would replace the inherited value with that text.
           LIPOK_JOB is the job id (lipok_runner.spawn).
  backends a docker or wsl job runs its client under the machine's own runner (Job Object or
           process group) with the hub's limits added (backend_argv); its memory number is its
           mem_limit when it has one ("auto" as below), else its ws_gb (none when null or 0),
           its cpu number the vector's cpu (none for bench's "all"). The runner gets no
           memory_bytes for them (the client's memory is not the job's) and no mem_limit record
           is written. env reaches the client: a docker job's container gets only what its
           own `-e` options give it; a wsl job's env and LIPOK_JOB are named in WSLENV (after
           the inherited one), so wsl.exe passes them into the distro. docker: the cmd (and an
           ad-hoc `-- cmd`) is `docker run ...` without -m/--memory, --cpus, --cpu-period,
           --cpu-quota or a lipok.job label, else REFUSED (exit 4: `REFUSED job J runs on the
           docker backend: <why>`; a --memory-swap below the hub's memory fails in docker); `--label
           lipok.job=<job id>`, `--memory <bytes>b` and `--cpus <cpu>` (as given: more than the
           Docker VM has fails in docker) are inserted after `run`; after the job the containers
           with that label, and only those, are stopped (lipok_runner.cleanup), whatever
           cleanup.container_label says. No prune, no volume or image removal. wsl: the words
           run as `wsl.exe -d <distro> --exec ...` (no shell in the distro: they reach the program
           as they are; not resolved on Windows, <out> replaced with the Windows path as given);
           when `systemctl --user show-environment` exits 0 inside the distro (WSL_PROBE_S = 30
           s, its output not read; a stop request waits for it), under `systemd-run --user --scope
           --quiet --unit=lipok-<job id> -p MemoryMax=<bytes> -p CPUQuota=<cpu*100>% --`, and
           after the job `systemctl --user stop lipok-<job id>.scope` stops that unit alone
           (WSL_STOP_S = 60 s; one CLEANUP line, `OK stop <unit>: ended already` when systemctl
           says it is not loaded); otherwise it runs unchanged after one line on stderr: `HUB
           RUN wsl limit skipped: <reason>`, and processes it daemonises outlive it. Never `wsl --shutdown`. The ledger
           entry and the history line carry "backend_limit": {backend, memory_bytes, cpus,
           enforced, and label (docker) | distro and unit (wsl) | distro and skipped (wsl,
           enforced false)}; a posix or windows job has no such key. "enforced" says the limits
           were handed to docker or systemd, which enforce them; an OOM inside them is not read
           back; a job that could not start records enforced false, skipped "the job could
           not start: <error>" (or "the job did not start", stopped before its spawn).
           Docker's swap is not capped: without a --memory-swap docker allows as much swap
           again as --memory, and a job's own --memory-swap stands.
  locks    a job whose resources are not empty re-enters itself under `lipok.py lock run
           <resources> --holder hub/<job id> --repo R`, as gate-run does: all or none, released
           by lock run on every exit; lock run's lines go to stderr. On Windows a run stopped
           while lock run was still waiting leaves its temporary control folder behind, as
           gate-run does (an inner run starting at that moment may still read it).
  output   the job's stdout and stderr together go to DIR/<job>.txt with --out (an
           infrastructure failure's first run is kept as DIR/<job>.attempt1.txt: retry, below),
           else to a temporary file removed afterwards; when the job ends the whole file is copied to
           stdout, after hub run's own lines (stderr), so `hub run ... > f 2>&1` ends with the
           job's last line.
  ledger   <LIPOK_HOME>/hub/ledger/<job id>.json while the job runs, written atomically before
           the spawn (a failure there ends the run, exit 1) and rewritten after it and every
           HEARTBEAT_S seconds (LIPOK_HUB_HEARTBEAT_S, a test knob; a failed rewrite is a
           WARNING on stderr and the job goes on): schema 1, job (the id,
           h-<UTC time>-<hex>), repo, job_name, class, vector, owner {pid, pid_start} (this
           process), pid and pid_start (the job's root, null until spawned; pid_start in
           lipok_runner.process_start's unit), started, heartbeat, output (its path) and
           output_size, cpu_s. Removed on every exit path.
  timeout  timeout_min (LIPOK_HUB_TIMEOUT_S, a test knob in seconds, replaces it) ends the job's
           own tree with lipok_runner.kill_tree: verdict TIMEOUT, reason timeout. SIGINT,
           SIGTERM, SIGHUP or Ctrl-Break to hub run does the same with verdict KILLED, reason
           killed; the history line is still written.
  memory   a job with mem_limit (config-check, below) spawns with lipok_runner's limit
           memory_bytes = the job's mem_limit_bytes, when lipok_runner.memory_limit_skip() is
           None. Otherwise it runs exactly as without the limit, after one line on stderr:
           `HUB RUN memory limit skipped: <reason>`. While the job runs, hub run reads
           lipok_runner.memory_limit_hit (the job's own report of a refused allocation on
           Windows, an OOM in its cgroup on Linux, never a guess from the exit code) at every
           wait step; once it is true hub run ends the job's own tree with kill_tree: verdict
           KILLED, reason memory-limit. A root that exits by itself after a violation (seen in
           the reading kill_tree took) keeps the verdict of its own result rule; its reason is
           memory-limit unless that verdict is PASS (a job that handled the refused allocation
           and passed is not failed for it). A stop request still wins (reason killed), and
           memory-limit wins over timeout. The ledger entry and the history line carry
           "mem_limit": {"bytes": N, "enforced": true}, plus "hit": true once a violation was
           seen, or {"bytes": N, "enforced": false, "skipped": "<reason>"} (also when the job
           could not start: "the job could not start: <error>"); a job without mem_limit has
           no such key, and spawns with limits None.
  history  one line per run appended to <LIPOK_HOME>/hub/history/YYYY-MM.jsonl (the month the
           run started, UTC): schema 1, job, repo, job_name, class, wait_s (whole seconds from
           hub run's start to the run's: waiting for its locks and starting lock run; 0
           without locks), started, ended, duration_s (from the spawn to the root's end, or
           its kill), cpu_s (lipok_runner.usage, read at every working-set sample and at the
           end: exact on Windows; on POSIX the group's live processes, plus on Linux the exited
           root's own and reaped children's time, so a descendant that exited unreaped before
           a reading is missed), peak_commit (bytes; null on POSIX), peak_ws (bytes: the
           private working set summed over the job's root, its descendants in the process
           table, and any process an earlier sample saw in the tree that still runs (a daemon
           whose launcher exited); sampled WS_FIRST_S after the spawn, then every WS_SAMPLE_S
           seconds and at every heartbeat; null when no sample saw the root), exit (the root's
           code; null when it could not start), verdict, sha (git HEAD of the current folder,
           or null), reason (exit, timeout, killed, memory-limit), mem_limit (only for a job
           with mem_limit, above), backend_limit (only for a docker or wsl job, backends
           above), survivors (only when some process outlived the root, survivors below),
           retry (only with ci in hub.json, retry below), offer (only for a run that was
           offered to cloud CI while it was queued, defer below).
           An ad-hoc run (`-- cmd...`) adds "adhoc": true
           and cmd_hash (sha256 hex of the JSON list of the words after --, as given), so a
           class's history is not read as the job's own cmd; a run of the job's cmd has neither
           key. Under admission the ledger entry carries the two keys too, so a recovered line
           keeps them.
  survivors when the job's root exits by itself (not when hub run ended the tree: timeout, a
           stop request, the memory limit), hub run lists, before kill_tree, the processes still
           running: those in the job's own tree (lipok_runner.members: its Job Object on Windows,
           its process group elsewhere), and any process an earlier working-set sample saw in the
           tree that still runs with the same start but is outside it now (a POSIX descendant
           that called setsid(); found only if a sample saw it). A process gone by then is left
           out. kill_tree then ends the tree, so exactly the first kind: they are provably the
           job's own (in its Job Object, which no descendant can leave without a breakaway right
           the runner never grants, or in its process group, an id the kernel does not reuse
           while any member lives). The hub never signals the second kind; only on Linux, for a
           job with its own cgroup (mem_limit enforced), does kill_tree's cgroup.kill end it too,
           since setsid() leaves the group but not the cgroup. Nothing else is signalled: a
           machine service started outside the job is outside its tree (a `machine_services`
           declaration does not exist in v1), and the hub kills by no name or pattern. One
           stderr line each: `HUB RUN survivor pid=<pid> name=<name> start=<start>: in the job's
           tree: killed with it` (or `...: still running after kill_tree` when it still runs
           with the same identity SURVIVOR_SETTLE_S = 3 s later), or `...: outside the job's
           tree: reported, not killed` (`...: ended with its cgroup` in the Linux case above,
           `...: no longer running (ended by itself)` when it exited meanwhile).
           The history line (and an admitted ledger entry, so a recovered line keeps it) carries
           "survivors": [{pid, name, start (ISO, as the process table reads it; null where
           unread), in_job, killed (no longer running with its identity after kill_tree)}]; a
           run where nothing outlived the root has no such key. daemon_policy keep does not keep
           them: a job's own processes end with its tree on every OS (Windows closes its Job
           Object with KILL_ON_JOB_CLOSE whatever the hub does; elsewhere kill_tree kills its
           group), and a keep job with survivors gets one more line saying so.
  verdict  KILLED, then TIMEOUT; a job that could not start is FAIL; otherwise each signal of
           the job's result rule (exit_code: the code is 0; last_line: the last non-blank output
           line equals it, both stripped): all pass PASS, all fail FAIL, a split RESULT
           MISMATCH.
  schedule with `"schedule": true` (off by default; false is record-only again) the run is
           admitted first (architecture section 1). machine.json must exist and pass
           config-check's file rules (else CONFIG FAIL, exit 4); a job that needs more than the budget or its
           pool has at all, or whose ws_gb plus guard.min_available_gb is more than the machine's
           physical memory (a guard that could never hold), is `REFUSED job J can never be
           admitted: ...` (exit 4). Each attempt
           reads the live counters (take_sample, no interval: memory and commit, only when
           machine.json has a guard) and the owners of the ledger, the hub locks and the queue
           (process_start may start `ps` where there is no /proc), then takes
           <LIPOK_HOME>/hub/admit.lock (file_lock's rule: O_EXCL, taken over when older than
           ADMIT_STALE_S = 120 s, LIPOK_HUB_ADMIT_STALE_S; with an owner token, so it is removed
           only by its holder) and, starting no process and touching no network inside it:
    1 reap  a ledger entry whose owner is provably dead - hub run's process and, once spawned,
           the job's root are gone or carry another creation time, in this pid_space - and
           whose heartbeat is older than REAP_STALE_S = 120 s (LIPOK_HUB_REAP_STALE_S); an owner
           that cannot be checked is never dead. Its locks are released when their meta.json
           names its job; a hub lock (meta.json with a job) whose job has no ledger entry is
           released on the same proof (its pid and child_pid, its heartbeat). A reservation
           (reserve, below) has no parent process to prove dead: its entry is reaped when its
           heartbeat is older than REAP_STALE_S alone, and so is a lock of a reservation that has
           no ledger entry. A lock taken by
           lock acquire or lock run is never released here. Every reap is a line in
           locks/broken.log. A reaped entry whose job was spawned gets its history line from
           what the entry knew, with "recovered": true (reason parent-died and verdict KILLED
           when the job had not ended), unless the month's history already has one (two
           holders racing through a takeover could both write it). A ledger file that cannot be
           read holds admission (`ledger entry <id>.json cannot be read`) until it is fixed.
    2 sum   the live reservations: the ledger entries with "admitted": true (a record-only run's
           entry is not counted and never reaped).
    3 fit   per cpu, ws_gb and commit_gb the reservations plus the job stay within machine.json's
           budget ("all" is the whole budget; null is 0), and within its pool's for a job in a
           pool; the guard holds with the job on top: physical_available minus its ws_gb at
           least guard.min_available_gb, commit total plus its commit_gb at most
           guard.max_commit_pct of the limit (a counter that cannot be read is not checked).
           bench (the resource `machine`) is admitted only when no admitted entry is live, and
           while it runs nothing else is admitted (record-only runs are not counted). A guard
           that can never hold for this job's memory is refused before it queues (above);
           config-check names a min_available_gb at or above the machine's memory. A
           max_commit_pct the job's commit_gb alone exceeds is not refused (a Windows commit
           limit grows with the paging file): it waits, and `hub why` names it. Linux under
           memory overcommit routinely commits past CommitLimit, so max_commit_pct there blocks
           every job.
    4 line  the order is priority (its index in machine.json priorities; none comes after every
           listed one), then the time it was first queued, then its job id. A live waiter
           before it in that order that has waited starvation_min (machine.json, 20 when
           absent; LIPOK_HUB_STARVATION_S in seconds, a test knob) or longer holds it back:
           `starvation hold: head job <id> (<name>) waited <age>; it waits for <its reason>` -
           nothing of lower or equal priority passes a starved head until the head fits. A head
           that can never be admitted (a commit guard its own commit_gb breaks, a queue entry
           without a usable vector) holds nobody. A head that waits only for a lock holds the
           others too, though they may not need that lock: the rule is the architecture's, and
           `hub why` names the lock. Otherwise it may pass the
           waiters before it that are blocked (backfill): it waits only behind one that would
           be admitted now (fits the budget, its pool and the guard, and none of its resources
           has a lock folder): `queued behind job <id> (<name>)`. A higher priority still comes
           first.
    5 locks the job's resources, sorted, all or none, as lock run takes them (lipok.py
           reclaim_if_dead, mkdir, meta.json before holder): like lock run, a lock whose owner is
           proven dead is reclaimed on that proof alone (no heartbeat rule), checked inside
           admit.lock with no process started; a resource a lock run waits for (a live ticket)
           is not taken. This holds for hub locks too: lipok.py's lock run reclaims any lock with
           a pid on proof alone, so a stricter rule here would protect nothing and only let a
           lock run overtake a waiting hub job; the heartbeat rule of step 1 is for ledger
           entries, which a lock run never touches. A reservation's lock names no pid and is
           never reclaimed this way. meta.json is {job, pid, pid_start, pid_space,
           heartbeat, since}, child_pid and child_start once the job runs ({job, reservation:
           true, pid_space, heartbeat, since} for a reservation); holder is
           `R:hub/<job id> since <time>`, lipok.py's format.
    6 enter the ledger entry: the record-only fields plus admitted (true), pid_space, locks,
           priority (--priority, or null), enqueued; then, if admit.lock was taken over meanwhile, the entry and the
           locks are removed again and the attempt fails.
           A job that does not fit writes queue/<job id>.json (schema 1, job, repo, job_name,
           class, priority, enqueued, vector, reason, pid, pid_start, pid_space, heartbeat,
           and output: the path the job's output will be written to, as the ledger entry has it
           once admitted - a reservation's entry has none; readers take an entry without it),
           says `HUB RUN queued job <id>: <reason>` on stderr when the reason changes, and tries
           again after ADMIT_POLL_S..2*ADMIT_POLL_S seconds (15..30; LIPOK_HUB_ADMIT_POLL_S
           sets the low end). A waiter that is provably dead, or not provably alive and quiet
           for QUEUE_QUIET_S = 300 s, is dropped from the queue. A stop request while queued:
           `HUB RUN job <id> did not start (stopped while queued)` (exit 4). Admitted, the run
           goes on as above with the entry admission wrote; it adds sha and wait_s at the
           start, spawned at the spawn, peak_ws at each heartbeat and, when the job ends, ended, duration_s, cpu_s,
           peak_commit, peak_ws, exit, verdict and reason, before the history line; the heartbeat
           is also written to its locks' meta.json, which are released before the entry is
           removed. Test knobs: LIPOK_HUB_TEST_CRASH=after-lock|after-ledger|after-start|after-end
           ends the process at once at that point (as a kill would); LIPOK_HUB_TEST_HOLD_S
           stalls an admission inside admit.lock before it writes its entry.
  preflight `run --repo R --preflight [--out DIR] [--priority P]` runs the jobs whose ci_role
           is preflight (config-check, below), in name order, one at a time, each exactly as
           `run --repo R --job <job> [--out DIR] [--priority P]` runs it (the same admission,
           locks, ledger and history; with --out each writes DIR/<job>.txt), and stops at the
           first that does not end PASS. It reads ci_role only: with or without hub.json's ci.
           Last line `PREFLIGHT PASS <n>` (exit 0), or `PREFLIGHT FAIL <job> <verdict>` with that
           run's exit code; the verdict is its history line's, or NOT RECORDED when it has none
           or the exit code says otherwise (refused before it started, stopped while waiting or
           as it started, an unwritable history, lock run failing after the run; its own lines
           above say which). A run that exits 0 without a PASS line ends the preflight with
           exit 1. Name order is sorted by code point. No job marked preflight: `NO PREFLIGHT JOBS <path>` (exit 3).
           A stop request (SIGINT, SIGTERM, SIGHUP, Ctrl-Break) during a job's run, after its
           job ended or between two runs ends the preflight there, whatever that run ended as:
           no further job starts, and the last line is `PREFLIGHT STOPPED <job> <verdict>` (exit
           6) for the job whose run it reached (one that came between two runs stops the next
           run before it spawns, so names it, KILLED or NOT RECORDED); the verdict is named as
           above.
           --preflight with --job, with `-- cmd...` or with an inner-run option, or given twice,
           is a usage error.
  ci       a run of one job (--job) whose route under hub.json's ci.mode is cloud (ci, below)
           still runs, since the caller chose it, after one line on stderr: `HUB RUN ci: job J
           is left to cloud CI in mode M`. Without ci in hub.json there is no route and no line.
  retry    only with ci in hub.json (architecture section 5, "Retries"). A run that ends FAIL or
           RESULT MISMATCH by its own exit (reason exit: never TIMEOUT, KILLED, a run ended at
           or after its memory limit, or PASS) has its output (stdout and stderr, as the output
           file holds them) searched for each of the repository's Lipok profile infra_failures,
           in the profile's order, as a plain substring of the file's UTF-8 bytes; only one-line,
           non-blank strings that encode as UTF-8 count. No profile (none, unreadable, another repository's), no
           list, or no match: a code failure, history `"retry": "none"`, never re-run (and never
           run again to "confirm" it). A match is an infrastructure failure: history `"retry":
           {"reason": "infra: <pattern>", "attempt": 1}` (the first pattern that matched), and
           after the stderr line `HUB RUN retry <job>: infrastructure failure "<pattern>"
           (attempt 2)` (with --out, after the kept line below) the job runs once more exactly as the first time (a new job id, the same
           admission, locks, ledger and output path; with --out the first run's DIR/<job>.txt is
           first moved to DIR/<job>.attempt1.txt, replacing an older one, after one stderr line
           `HUB RUN retry <job>: the output of job <id> is kept as <path>`, and the re-run writes
           DIR/<job>.txt; when it cannot be moved, `HUB RUN retry <job>: cannot keep the output
           of job <id> (<path>: <error>); no re-run` and the first run's exit code), and
           its history line carries `"retry": {"reason": "infra: <pattern>", "attempt": 2, "of":
           <the first job id>}` whatever it ends as (its ledger entry carries it too, so hub why
           finds a re-run that still runs and an admitted run's recovered line keeps it; a
           record-only entry is never recovered). The re-run is never re-run, even after a second infra
           failure. The last line and the exit code are the re-run's; run --preflight reads its
           history line for the verdict. A stop request while the first job runs ends it KILLED
           (no re-run); one after its job ended (while hub run records it or echoes its output)
           or between the two runs ends hub run with the first run's exit code after `HUB RUN
           retry <job>: stopped before the re-run of job <id>` (under run --preflight the
           preflight then stops: preflight, above). Any other end (and every run without ci in
           hub.json) carries no retry key and is not re-run.
  defer    queue-aware deferral (architecture section 5): only when all of these hold - hub.json's
           ci.mode is hybrid, the job's ci_role is portable (its route is cloud), ci.defer_after_min
           is set, and the run is under admission (schedule: true, not record-only). While such a
           run is queued, each try estimates its wait (wait_estimate) from what admission sees
           ahead of it: the running admitted jobs and reservations (the ledger less what step 1
           would reap) and the waiters before it in line (queue_ahead, the queue less what would
           be dropped). Each one's duration is the median duration_s of the last
           DEFER_HISTORY_N = 20 history lines of its class within the newest
           DEFER_HISTORY_MONTHS = 3 month files (a running one's elapsed time since it
           spawned, else since admission, subtracted, never below 0); recovered lines are not
           read. The class, not the job, is the unit because reservations and other repositories'
           jobs have no job history of their own and share the machine by class. The running
           jobs end, at the latest, after the longest of their remaining times, then the waiters
           ahead run one after another: wait = max(remaining) + sum(the medians ahead), in whole
           seconds (0 when nothing is ahead). It is an upper bound in one way and blind in
           another: a waiter that admission would let this run pass (backfill) is still counted,
           and work outside the hub (lock runs, other processes' memory) is not. A class with no
           such history gives no estimate - a running reservation of a class no job has run yet
           included: `HUB RUN no wait estimate for job <id>: no history of class <c>[, <c>...]`
           on stderr (when that text changes), and nothing is offered. When the estimate is
           above defer_after_min minutes, one stderr line `HUB RUN OFFER <job id>: estimated wait <m> min >
           defer_after_min <n>; this job is portable and can run in cloud CI instead` (m the
           estimate in whole minutes, rounded up); once per run, and once more only if the
           estimate later passes twice defer_after_min (at most two lines; one when the first
           estimate is already past twice). The job keeps waiting: the hub never cancels, re-routes
           or switches anything; acting on the offer is the caller's. The queue entry carries
           "wait_estimate": {wait_s, min, running, ahead, unknown (the classes without history),
           defer_after_min, at} (rewritten with every try) and, once offered, "offer":
           {estimate_min, defer_after_min, at, count}; the line is said only once the queue entry
           holds the offer (a try that lost admit.lock writes no entry; the next try offers
           again), and an offer due on the try that admits the run is neither said nor recorded.
           An offered run's ledger entry and history line carry the offer too (hub why shows it
           for a queued and an ended run, not a running one). A run without all four conditions
           computes no estimate, says no line and writes neither key.
  Exit code: 0 PASS, 4 FAIL or RESULT MISMATCH, 5 TIMEOUT, 6 KILLED, 1 when the history line
  could not be written. hub run's own summary on stderr is `HUB RUN <verdict> exit=<code>
  reason=<reason> job=<id> history=<file>` (lock run's RELEASED may follow it). A run stopped
  while still waiting for its locks prints `HUB RUN job <id> did not start (lock run exit
  <n>)` on stdout (exit 4); a code of lock run's own after the run started reads as KILLED
  when a stop was asked, else FAIL.

sample: reads the machine's counters over SAMPLE_INTERVAL seconds, appends the result as one
JSON line to <LIPOK_HOME>/hub/samples/YYYY-MM-DD.jsonl (UTC date; LIPOK_HOME is the environment
variable, else ~/.lipok) and prints it: a short summary ending in `SAMPLE <file>`, or with --json
the appended line itself. It starts no process and writes nothing else but that line and the
retention: after the write, day files older than LIPOK_HUB_SAMPLE_DAYS UTC days (1 to 3650; 31
when unset, the UTC dates hub report's default 30 days touch; today's counts) are deleted
(prune_samples: only regular files named exactly YYYY-MM-DD.jsonl in that folder); an invalid
value keeps 31, and it or a file that cannot be removed is a `NOTE ...` line on stderr, the
exit code unchanged. read_series reads the samples back as thinned time series (architecture section 6). Every section of the
record carries "available"; a section that cannot be read on this OS is
{"available": false, "reason": ...} and the command still exits 0. Sizes are bytes.
  schema (1), t, os, interval_s
  cpu        percent (all CPUs, over the interval), count
  memory     physical_total, physical_available
  commit     total, limit, peak (peak since boot; null on Linux). Commit is not physical memory:
             Windows commit charge; Linux Committed_AS and CommitLimit
  pagefile   total, used, peak (Windows paging files; Linux swap, peak null)
  paging     pages_per_s (Windows \\Memory\\Pages/sec; Linux pages swapped in and out per second)
  processes  (--processes) count, by_ws and by_commit: the top SAMPLE_TOP processes by private
             working set and by commit, each with pid, ppid, name, ws, private_ws, commit, start
  gpu        (--gpu, Windows PDH) engines (utilisation % per engine type: its busiest
             engine, every process on it added), dedicated, shared, by_util and by_dedicated: the top SAMPLE_TOP
             processes, each with pid, name, util, engines, dedicated, shared
  categories (--categories) every process of the table in one category (category_of's rules,
             in this order: hub-builds, docker for a container's processes, lipok-dashboard,
             lipok-watchers, lipok-hub, claude-desktop (the Claude desktop app), claude-code
             (the Claude Code CLI), java-gradle (every JVM), docker, wsl, other):
             count (the table's rows; the categories' counts add up to it), cpu_interval_s,
             cpu_count, then one object per CATEGORIES name and "lipok" (lipok-watchers +
             lipok-dashboard + lipok-hub), each with count; ws, private_ws and commit summed
             where the OS gave them (absent where no row had one); cpu (percent of the whole
             machine over the interval, from each process's CPU time read before and after it)
             and cpu_rows (the processes it covers) only where measured, never 0 for unknown;
             notes when the hub ledger could not be judged. Additive: still schema 1

mcp: maps agent sessions to their stdio MCP servers. Report only: it starts no process but
`docker ps -q --no-trunc` and `docker inspect` (when docker is on PATH), and writes nothing.
  A server launch is a command line that, once a shell wrapper (`cmd /c`, `sh -c`) is opened,
  runs a package runner (npx, pnpx, bunx, uvx, npm exec|x, pnpm dlx, yarn dlx, bun x, pipx run,
  uv tool run, `uv tool uvx`), runs a container on stdin (`docker|podman [container] run`
  with -i, without -d),
  or passes `--stdio`; a runner shown as its script (`node /usr/bin/npx`, `python3 .../pipx`)
  counts as the runner. A launch whose parents, up to the first process that is neither a launch
  nor a shell, hold another launch belongs to that one (the runner's own children). Processes
  under a container shim (containerd-shim*, conmon: native Linux docker and podman) are a
  container's own and launch nothing.
  An agent session is the parent of a launch, whatever the client: any process but a shell
  (sh, bash, zsh, cmd, powershell, ...), since a launch typed in a terminal serves no agent.
  No client and no server is named in the rule.
  Each server: pid, kind (runner, container, stdio), command (normalised: the program's bare name
  and its arguments, -y dropped; a container as `<client> run <image> <args>`, its run options
  left out; secret-looking option values, NAME=value secrets, headers and URL passwords ***),
  processes, ws and commit summed over its process tree.
  Parent links are kept only when the parent did not start after the child, and not when the
  parent's start is unknown while the child's is known (PID reuse).
  Duplicates: one command under two or more sessions, with the summed ws and commit.
  A container started with -i is matched to its client process: by --name, else one to one per
  image, the newest container to the newest client that started before it (CONTAINER_SKEW_S of
  clock skew allowed). Its memory is not counted (Docker Desktop keeps it in a VM). A stdin container
  with no live client is an orphan. Without docker the report says `docker: not available (...)`
  and orphans are unknown (null). Last line: `MCP sessions=<n> servers=<n> duplicates=<n>
  orphans=<n|?>`, or with --json the record (t, sessions, duplicates, docker, orphans).

status: reads <LIPOK_HOME>/hub/ledger and hub/queue and lists the running jobs (admitted, or
record-only), the reservations and the waiters in line order, each with its age; a job's owner
(hub run) is alive, dead or unknown by liveness, a reservation whose heartbeat is older than
REAP_STALE_S is marked stale, a waiter shows the reason it last wrote. A ledger file that cannot
be read is listed as unreadable (it holds admission); a queue file that cannot be read is skipped. `--unmanaged` lists processes at or above --ws-mb (WS_MB)
of working set or --commit-mb (COMMIT_MB) of commit, each with its parent chain; `--orphans`
lists build daemons and watchers (a java, javaw, node, bun or deno process whose command line has
a main class ending in `Daemon` or a `--daemon` argument; or a `--watch`, `--watch=...`,
`--watchAll` or `watch` argument), emulators (a process named qemu-system* or emulator*) and the
running containers (docker ps + inspect, read-only; a stdin container's MCP client pid where one
is found). For both, a process in the tree of a running job's owner or root, each proven alive
(pid and creation time), is managed and left out; a daemon whose launcher exited has left that
tree and is listed. The first line says how many jobs that is: `ledger: no hub job running:
every process counts as unmanaged`, or `ledger: <n> hub job(s) running: processes in their
trees are managed`. Report only (it starts no process; process_start may start `ps` where there
is no /proc). Last line: `STATUS running=<n> reservations=<n> queued=<n>` without a flag; with
flags `STATUS unmanaged=<n> processes=<n> containers=<n|?>` (the parts asked for), or with --json
the record (t, ledger {running, reservations, queue}, note, unmanaged, orphans).
Without a flag it also has one line before the last, `sessions: active=<a> stale=<s> ended=<e>
stale_after=<m>m` (the counts of `hub sessions` at SESSION_STALE_MIN), and its --json record a
"sessions" key {active, stale, ended, skipped, stale_after_min}. When lipok_state.py cannot be
loaded, the sessions folder cannot be read or the read fails in any other way, that line is
`sessions: unavailable (<why>)` and the key {"unavailable": <why>}: status still answers, exit 0.

sessions: `sessions [--all] [--stale-min N] [--json]` lists the Lipok sessions, one file each
under <LIPOK_HOME>/sessions, as lipok_state.py beside this file reads them (list_sessions; loaded
by path when the command runs, never at import). A session is ended when its file says so, else
stale when its last_seen is more than N minutes old or not a time (--stale-min, a whole number
of at least 1, at most nine digits; default SESSION_STALE_MIN, 360), else active
(session_state). Without --all the ended ones are counted but not listed. One line per session:
state, id, role, project, task, lane, how long ago it was last seen (`?` when last_seen is not a
time) and the stamp, then `ended <time>` for an ended session; then `SKIPPED <file>: <why>` for
each file that is not a usable session (another schema, not JSON, an id that is not its file
name, a missing field), which never stops the listing; any character that is not printable is
escaped. Report only: it writes nothing. A missing folder is no sessions (exit 0); a folder that
cannot be read, a lipok_state.py that cannot be loaded or a reader that fails is `ERROR ...`
(exit 1). Last line: `SESSIONS shown=<n> active=<a> stale=<s> ended=<e> skipped=<k>
stale_after=<m>m`, or with --json the record (t, all, stale_after_min, sessions [the file's
fields and state, last_seen_age_s], skipped [{file, why}], counts {shown, active, stale, ended,
skipped}).

why: `why <lock> [--json]` explains a lock under <LIPOK_HOME>/locks/<lock>/, the folder lipok.py
writes. Report only: it reads the lock and its queue and writes, reclaims or removes nothing.
  holder   the holder file (`<repo>:<key> since <time>`), and the age since then.
  owner    a lock taken by `lock run` has meta.json {pid, pid_start, pid_space, child_pid,
           child_start}. Each pid is `alive`, `dead` or `unknown` by lipok.py's rule (liveness):
           dead only on proof, in the same pid_space, when the pid is gone or now has another
           creation time (lipok_runner.process_start); anything unreadable is unknown. The owner
           is `STALE (owner dead)` only when the run and its command are both dead, as
           lipok.py's own reclaim decides. A lock without meta.json was taken by `lock acquire`:
           "no owner pid (lock acquire)"; only the Manager or the user breaks it. A meta.json
           without a pid reads the same way, as lipok.py's lock show reads it. Files are read
           as lipok.py reads them (UTF-8, a BOM allowed).
  queue    the tickets in locks/.queue/<lock>/ (lock runs waiting for it), oldest first, each
           with its holder, age and pid state; one that lipok.py drops on its next poll (owner
           dead; not provably alive and quiet for TICKET_QUIET_S plus ten of its polls;
           unreadable for more than a minute) is marked stale.
           A reservation's lock (meta.json with reservation: true) reads `owner    reservation
           <id>: released with it (...)`.
  A lock name is lipok.py's: lower-case letters, digits and dashes. A name with a path
  separator or `..` is a usage error (exit 2). A lock name with no lock folder is `NOT FOUND
  <name>` (exit 3); so is a name that is neither (exit 3).
  Last line: `WHY <lock> owner=<alive|STALE|unknown|none> queued=<n>`, or with --json the
  record (t, lock, holder, since, age_s, owner, queue).
  `why <job|reservation> [--json]`: a hub run job id (h-<UTC time>-<hex>) or a reservation id
  (r-...), looked up in hub/ledger, then hub/queue, then the history; a lock folder of that name
  is read only when none of them knows the id. Report only, as above.
  queued   the reason it waits now, computed from the files as admission would (the ledger
           without what step 1 would reap, the queue without what it would drop, machine.json,
           the live counters, the lock folders), in admission's order: an unreadable ledger
           entry; bench (`bench job <id> is running: admission is closed`, `bench needs an empty
           ledger: <n> job(s) running`); the budget (`cpu 7/9 reserved, needs 4`, the pool's
           likewise); the guard (`guard: <x> GB available, needs ...`, `guard: commit would be
           ...`, with `; it can never hold for this job` when the job's own share alone breaks
           it); the line (`starvation hold: head job <id> (<name>) waited <age>`, `queued behind
           job <id> (<name>)`); a lock (`lock <name> held by <holder> for <age>, pid <alive|dead|
           unknown>`, or `no owner pid (lock acquire)`, or `a lock run waits for it`). Also its
           place in line, how long it has waited, its priority, the reason it last wrote and the
           liveness of its process. A machine.json that is missing or fails config-check is the
           reason itself. A run that estimates its wait (run, defer) adds the estimate it last
           wrote (`estimate   <m> min (<n> running, <n> ahead; class medians), defer_after_min
           <n>, <age> ago`, or `estimate   none: no history of class <c>, <age> ago`) and, once
           offered, `offer      made <age> ago (offer <count>): estimated wait <m> min >
           defer_after_min <n>`; --json adds wait_estimate and offer as the queue entry holds
           them. Other waiters have neither line nor key.
  running  an admitted or record-only job: its class, vector, locks, age and owner liveness;
  reserved a reservation: holder, class, vector, locks, heartbeat age (stale past REAP_STALE_S);
  ended    a history line for the id: its verdict, its end and its reason (memory-limit for a
           run ended at its memory limit); for a job with mem_limit, the limit and whether it was
           enforced or skipped (with the reason); for a docker or wsl job, its backend limits
           and their label or unit, or why they were skipped; for a run that left survivors,
           how many, in and outside its tree, and how many were killed; for a run with a retry
           key (run, retry), `retry none: a code failure, never re-run`, `retry attempt 1:
           infra: <pattern>; re-run as job <id>` (the re-run's history line, or its ledger entry
           while it runs; `no re-run recorded (yet)` when neither exists, which stays so when
           the re-run was stopped or the first output could not be kept), or `retry attempt 2:
           the re-run of job <id> (infra: <pattern>)`; --json adds retry and, for attempt 1,
           rerun (the re-run's job id or null); for a run offered to cloud CI while queued
           (run, defer), `offer made while queued (offer <count>): estimated wait <m> min >
           defer_after_min <n>`, and --json adds offer.
  An id that none of them knows, and that is no lock folder, is `NOT FOUND <id>` (exit 3).
  Last line: `WHY <id> queued: <reason>` (`queued: may be admitted on its next try` when nothing
  holds it), `WHY <id> running`, `WHY <id> reserved`, `WHY <id> ended <verdict>`, or with --json
  the record (t, id, state, ...).

reserve: `reserve --repo R --class C [--resources a,b] --holder H` reserves the class's vector (its
preset, as config-check resolves a job of that class without overrides; --resources are added to the class's own, sorted, lock names
as config-check takes them, `machine` only for bench) for a command the hub does not spawn (an
agent that streams a build in its own tool). It needs machine.json only: R names the holder of
its locks, and no hub.json (nor its "schedule") is read, so a repository whose runs are
record-only can still reserve. It goes through the same admission as `hub run`
(schedule, steps 1-6: machine.json must exist and pass config-check, never_fits refuses, the line
with its starvation rule, the locks all or none) and waits in this process meanwhile, its queue
entry naming this process. H is the caller's name for it: one line, printable, at most 200
characters. Admitted, it writes ledger/<id>.json {schema, job (r-<UTC time>-<hex>), repo,
job_name and holder (H), class, vector, reservation: true, owner null, pid null, pid_start null,
started, heartbeat, admitted: true, pid_space, locks, priority null, enqueued} and prints
`RESERVED <id>` (exit 0). Nothing ends with this process: the reservation lasts until `release`,
or until its heartbeat is older than REAP_STALE_S (2 minutes), when the next admission or `hub
reap` ends it. A reservation has no Job Object and no parent the hub could prove dead, so the
heartbeat is the only proof: the caller runs `heartbeat <id>` well within 2 minutes (every 30 s,
as hub run does). A stop request while queued: `HUB RESERVE <id> not admitted (stopped while
queued)` (exit 4). machine.json missing or failing: CONFIG FAIL (exit 4).

release: `release --reservation ID` ends a reservation under admit.lock (taken over after
RESERVATION_ADMIT_STALE_S = 30 s, so a crashed holder's lock cannot outlast a beating
reservation; release and heartbeat only shrink or keep what is reserved): its locks whose meta.json
names it are removed (another holder's never), then its ledger entry; `RELEASED <id> locks=<the names removed,
or none>` (exit 0; a lock another reclaimer held at that moment is left, and reaped later). No entry: `NOT FOUND <id>` (exit 3: released, or reaped after its heartbeat
stopped); a hub run job's entry is REFUSED (exit 4: its parent ends it).

heartbeat: `heartbeat ID` rewrites a reservation's heartbeat to now, under admit.lock (as release
takes it), so a
reap that read the old text never removes the refreshed entry; `HEARTBEAT <id> <time>` (exit 0).
No entry: `NOT FOUND <id>` (exit 3: the caller must stop, its reservation is gone); a hub run
job is REFUSED (exit 4); an unreadable entry exits 1.

reap: `reap [--dry-run] [--json]` runs admission's step 1 on demand: the survey outside admit.lock
(the same proof: an owner and job root provably dead and a heartbeat older than REAP_STALE_S; a
reservation by its heartbeat alone; an orphan hub lock by its owner's proof; a waiter provably
dead, or not provably alive and quiet for QUEUE_QUIET_S), then under admit.lock the reap and the
drop of those waiters, each in locks/broken.log as admission writes it. `--dry-run` takes no
lock and changes nothing: it prints what would be reaped and why. Last line `REAP reaped=<n>
dropped=<n>` or `REAP dry-run reap=<n> drop=<n>`, or with --json the record (t, dry_run,
reaped [{kind job|reservation|lock|queue, id, why}], dropped).

config-check: `config-check --repo R [--json]` checks <LIPOK_HOME>/projects/<owner>-<repo>/hub.json
and, when present, <LIPOK_HOME>/hub/machine.json (architecture sections 1, 2 and 7). It reads
them and writes nothing. No hub.json: `NO HUB CONFIG <path>` (exit 3); one that exists but
cannot be read (a folder, no access): exit 1. Files are UTF-8 JSON, a
BOM allowed; an unknown key anywhere, or a key twice in one object, is refused (a misspelt key
would otherwise be ignored).
  hub.json   repo (equal to R), checkout and ci {mode: cloud-first|hybrid|local-only,
             status_context_prefix, defer_after_min} (checkout and the prefix without secrets;
             defer_after_min a whole number of minutes in 1..10080: the estimated wait above
             which a queued portable job is offered to cloud CI, run "defer"; accepted with any
             mode so a mode can change without it, and read only under hybrid),
             daemon_idle_env, schedule (true or
             false: run under admission; true needs machine.json), mem_limit_margin_gb (a
             number of GB in 0..4096, default MEM_MARGIN_GB = 2: what mem_limit "auto" adds to
             commit_gb), gate_daemon_default (idle:<min>, 1..1440; off when absent), jobs (at
             least one; a name is letters, digits, - and _). Each job:
    class          heavy-emulator, build-gate, build-quick, office, vm-gate or bench: a preset of
                   cpu, ws_gb, commit_gb, pool and resources (CLASSES; placeholder numbers until
                   history measures them). bench takes every CPU and the resource `machine`.
    backend        posix or windows (what lipok_runner.py spawns), docker or wsl (a client
                   spawned so, with the hub's limits: run, "backends"); gha is refused as not
                   built yet. A docker job's cmd is `docker run ...` (split as a POSIX shell
                   splits it) without -m/--memory, --cpus, --cpu-period, --cpu-quota or a
                   lipok.job label among its options (they are the hub's), and its memory number (mem_limit, else ws_gb) is 0 or at
                   least 6 MiB.
    distro         the WSL distribution a wsl job runs in (letters, digits, '.', '_', '-',
                   starting with a letter or digit); required for wsl, refused for any other
                   backend.
    cmd            one line (no line-break character at all), without secrets (below).
    resources      lock names, as lipok.py takes them (lower-case letters, digits, dashes), once
                   each; `machine` only for bench.
    env            NAME: one-line value, without secrets; no two names that differ only in case.
    timeout_min    a whole number in 1..10080.   publish_status  true or false.
    ci_role        preflight, platform or portable (default portable): what the job's check is
                   to CI routing (ci, below). Read only by `ci plan`, `run --preflight` and the
                   cloud note of `run`; it changes nothing else.
    result         {exit_code: true|false, last_line: one line}; at least one signal; default
                   {exit_code: true}.
    cleanup        {container_label: true|false}: stop the containers labelled with the job.
    probes         name: one-line command (a tool version), without secrets.
    cpu ws_gb commit_gb pool   override the class: cpu above 0 up to 1024, GB 0..4096, a pool
                   name or null.
    daemon_policy  none (default), keep, or idle:<min> (1..1440). idle needs a daemon_idle_env
                   table, the job's or the file's: NAME: template, where {min}, {s} and {ms}
                   become the idle time; a variable the job's env already has gets the
                   text after its value (a name that differs from it only in case is refused). The hub knows no tool: the variables and the text that
                   sets a tool's daemon idle timeout are the repository's data. A job of a gate
                   class (GATE_CLASSES: heavy-emulator, build-gate, vm-gate - the full local gate,
                   the emulator gate and the gate in the WSL VM of architecture section 1) that
                   declares no daemon_policy gets hub.json's gate_daemon_default when the file
                   has one, and then needs a daemon_idle_env table (the job's or the file's)
                   like any idle job; a file whose jobs have no table at all is refused with the
                   key. Without the key such a job keeps none, whatever daemon_idle_env says; a
                   job that declares daemon_policy (none included) keeps its own; build-quick,
                   office and bench never take the default.
    mem_limit      off when absent. "auto": the job's commit_gb (its own, else its class's)
                   plus mem_limit_margin_gb; a job whose commit_gb is null (bench) has no
                   "auto" and is refused. Or a number of GB. Either comes to at least 1 MiB
                   and at most 4096 GB. Resolved to mem_limit_bytes (whole bytes), the
                   memory_bytes limit hub run gives lipok_runner.spawn (run, "memory").
  A secret: a NAME=value, -Dname=value, --name=value or `--name value` (words split as a POSIX
  shell splits them) whose name ends in token, secret, password, api key, private key, access
  key, secret key or credential(s) after a start, `_`, `.` or `-`, or in pwd after `_`, `.` or
  `-` (GITHUB_TOKEN, db.password, MYSQL_PWD; not --token-file, --password-stdin,
  credential.helper, PWD), with a literal value; an env variable with such a name and a
  literal value; a value shaped like a known token kind, a private key, or a URL with a
  literal password. $VAR, ${VAR}, ${VAR:-x}, $(cmd), $env:VAR, %VAR% and
  <placeholder> are not literals and pass; whether they are expanded is the backend's business
  (the runner spawns without a shell). A pattern check: a literal secret under a neutral name
  passes, and a harmless value under a secret's name is refused. A reason quotes a value only
  when it is a number, a bool, null or a short string that is not secret-looking, and escapes
  every character that is not printable (a key with a line break cannot forge a last line).
  machine.json  cpu, ws_gb, commit_gb (above 0), guard {min_available_gb 0..4096,
             max_commit_pct above 0 up to 100}, pools {name: {cpu, ws_gb, commit_gb above 0}},
             priorities (distinct names), starvation_min (1..10080). Every pool a job resolves
             to must be one of its pools. A guard.min_available_gb at or above this machine's
             physical memory (read as `hub sample` reads it; not checked when it cannot be read)
             is refused: no job could ever be admitted.
  Last line: `CONFIG OK` (exit 0) or `CONFIG FAIL <reasons joined by "; ">` (exit 4), each
  reason also on its own line above; with --json the record (t, repo, hub, machine, jobs, ok,
  reasons), jobs mapping each job of a passing hub.json to its resolved form.
  load_job(repo, job, home=None), for `hub run`: the resolved job {repo, job, class, backend,
  cmd, checkout, vector {cpu, ws_gb, commit_gb, pool, resources}, env, timeout_min, result,
  cleanup, probes, daemon_policy, daemon_default (true when daemon_policy is hub.json's
  gate_daemon_default), publish_status, ci_role, ci_mode (null without ci in hub.json,
  local-only when ci has no mode), defer_after_min (ci's, null without it), schedule,
  mem_limit_bytes (null without
  mem_limit), distro (null without), backend_limits (null for posix and windows; for docker and
  wsl {memory_bytes, cpus}, either null)}: the class preset with the job's numbers
  over it, the class's and the job's resources sorted, and for idle:<min> the idle table added
  to env (after the job's own value of a variable). Raises ConfigNotFound (no hub.json or no
  such job), ConfigInvalid (.reasons: the file fails this check), Usage (a bad repo or job
  name), OSError (unreadable; a folder at once).

ci: `ci plan --repo R [--json]` says where each job of R's hub.json is to be checked under the
file's ci.mode (architecture section 5), from each job's ci_role (config-check, above). It reads
hub.json and writes nothing; it routes nothing by itself and never changes a repository's mode.
A mode absent inside ci is local-only. Routes (ci_route):
  local-only   preflight jobs preflight, every other job local (no cloud CI).
  hybrid       preflight jobs preflight, platform jobs local, portable jobs cloud.
  cloud-first  preflight jobs preflight, every other job cloud.
preflight is a local run before the push (`run --preflight`); local a local run; cloud left to
the repository's cloud CI. One line per job in name order, `<job> <local|cloud|preflight>
(<ci_role>)`, last line `CI PLAN mode=<mode> local=<n> cloud=<n> preflight=<n>` (exit 0); with
--json the record (t, repo, hub, mode, jobs [{job, ci_role, route}], local, cloud, preflight).
A hub.json without ci: `NO CI MODE <path>` (exit 3); no hub.json: `NO HUB CONFIG <path>` (exit
3); one that fails config-check: its reasons and `CONFIG FAIL <reasons>` (exit 4), as run.

publish-status: `publish-status <job> --repo R --record <gate-result.json or its folder>
[--publish] [--json]` sets one commit status on GitHub for a gate run that passed: the record
gate-run wrote (lipok_runner.GATE_RESULT_FIELDS, schema 1; --record names its folder, or a file
beside it, as verify-pr's GATE: does; a path that does not exist is refused as no record). It
needs hub.json's ci object and the job's publish_status: true; without either it is REFUSED
(exit 4) with the reason named, before any record is read. The record is trusted only as
verify-pr trusts it: lipok.py's gate_record_failures with the head taken from the record's own
sha (schema-1 shape, sha 40 hex, verdict PASS, tree.before and tree.after clean, config.sha256
equal to the hash the current Lipok profile's gate gets at that sha, gate_config_at, so the
commit must be in the profile's main_checkout; output a file beside the record with
output_sha256), and further its job_name equal to <job>, its repo equal to R, and its job id a
plain id (letters, digits, '.', '_', '-', up to 64); the record is read once, and the bytes
checked are the bytes the status is made from (a copy in a temporary folder, with its output
file, is what gate_record_failures checks). No Lipok profile for R (none, unreadable, or one for
another repository) is a refusal too. Each failure is a line `  - <reason>`, the last line
`REFUSED <reasons joined by "; ">` (exit 4). A record that holds gives the status: context
ci.status_context_prefix (STATUS_PREFIX = "local/" when absent) followed by <job>, as given;
state success (only a PASS gets here); description `<record job id> config <first 12 hex of
config.sha256>` (no path, no secret); target the record's sha exactly. Without --publish nothing
is sent: it prints the call, `gh api -X POST repos/R/statuses/<sha> -f state=success -f
context=<context> -f description=<description>` (quoted as a POSIX shell splits it), and last
`PUBLISH DRY-RUN <context> <sha12>` (exit 0). --publish runs that call (gh, or $LIPOK_GH as
verify-pr runs it; GH_TIMEOUT_S = 120 s): `PUBLISHED <context> <sha12>` (exit 0), or `PUBLISH
FAILED <context> <sha12> (gh exit <n>): <the last GH_TAIL = 300 characters of its stderr>` (exit
1), or `PUBLISH FAILED <context> <sha12>: cannot run <program>: <error>` when gh cannot start or
times out (exit 1). --json prints the record instead of the two lines (t, repo, job, sha,
context, state, description, argv, published); a refusal or a PUBLISH FAILED line is printed as
above, not as JSON. No hub.json: `NO HUB CONFIG <path>`; no such job: `NO JOB <job> in <path>`
(exit 3); a hub.json that fails config-check: `CONFIG FAIL <reasons>` (exit 4). It writes no
file but that temporary copy. The status vouches for the Lipok profile's gate at that sha
(gate-run's record, whose job_name is gate), not for hub.json's cmd of the job; the job's ci
route is not consulted.

Importing this module is safe on every OS and under `python -I`: it imports nothing from
lipok.py or lipok_runner.py at import time and no Windows-only module.
"""
import json
import os
import pathlib
import re
import shlex
import sys
import threading
import time
from datetime import datetime, timezone

COMMANDS = (
    "run",
    "reserve",
    "release",
    "heartbeat",
    "status",
    "sessions",
    "why",
    "sample",
    "report",
    "dashboard",
    "mcp",
    "reap",
    "config-check",
    "ci",
    "publish-status",
)

SAMPLE_INTERVAL = 0.5   # seconds over which CPU %, the paging rate and GPU utilisation are measured
SAMPLE_TOP = 10         # processes listed per ranking
# A process_table() row. The sample keeps every field but cmdline (it can hold secrets). A row
# also carries cpu_s, outside this tuple: the categories block reads it, the top lists do not.
PROCESS_FIELDS = ("pid", "ppid", "name", "cmdline", "ws", "private_ws", "commit", "start")


class Usage(Exception):
    pass


class Broken(Exception):
    pass


def lipok_home():
    """<LIPOK_HOME>, resolved as lipok.py resolves it."""
    return pathlib.Path(os.environ.get("LIPOK_HOME", pathlib.Path.home() / ".lipok"))


def _iso(epoch):
    return datetime.fromtimestamp(epoch, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _off(reason):
    return {"available": False, "reason": reason}


# --- the process table (shared: `hub mcp` and `hub status` build on it) -----------------------

def process_table(proc="/proc"):
    """Every process this user can see, as a list of dicts:
    pid, ppid, name, cmdline (str, or None where unreadable), ws (working set, bytes),
    private_ws (private working set, bytes), commit (private committed bytes), start (ISO UTC),
    cpu_s (kernel + user CPU seconds the process has used so far).
    A number that cannot be read is None. Windows: a Toolhelp snapshot plus, per process,
    GetProcessMemoryInfo, GetProcessTimes and the command line, with limited query rights.
    Linux (`proc` is the /proc root): stat, status and cmdline; private_ws is RssAnon and commit
    is RssAnon + VmSwap (anonymous memory, resident or swapped); cpu_s is stat's utime + stime.
    Raises RuntimeError elsewhere."""
    if sys.platform == "win32":
        return _win_process_table()
    if os.path.isdir(os.path.join(proc, "self")) or proc != "/proc":
        return _linux_process_table(proc)
    raise RuntimeError(f"no process table on {sys.platform}")


def _read(path, mode="r"):
    with open(path, mode) as f:
        return f.read()


def _linux_boot_time(proc):
    for line in _read(os.path.join(proc, "stat")).splitlines():
        if line.startswith("btime "):
            return int(line.split()[1])
    return None


def _linux_process_table(proc):
    sysconf = getattr(os, "sysconf", None)
    tick = sysconf("SC_CLK_TCK") if sysconf else 100
    btime = _linux_boot_time(proc)
    out = []
    for entry in os.listdir(proc):
        if not entry.isdigit():
            continue
        base = os.path.join(proc, entry)
        # Bytes, decoded with replacement: the kernel cuts comm to 15 bytes, which can split a
        # UTF-8 character. A row that still cannot be parsed is skipped, never the whole table.
        try:
            stat = _read(os.path.join(base, "stat"), "rb").decode("utf-8", "replace")
            rest = stat[stat.rfind(")") + 2:].split()
            row = dict(dict.fromkeys(PROCESS_FIELDS), pid=int(entry), ppid=int(rest[1]),
                       name=stat[stat.find("(") + 1:stat.rfind(")")], cpu_s=None)
            if btime is not None:
                row["start"] = _iso(btime + int(rest[19]) / tick)
        except (OSError, ValueError, IndexError):
            continue   # gone between listdir and read, or not a stat line
        try:
            row["cpu_s"] = (int(rest[11]) + int(rest[12])) / tick   # fields 14 and 15
        except (ValueError, IndexError):
            pass
        try:
            words = _read(os.path.join(base, "cmdline"), "rb").split(b"\0")
            text = " ".join(w.decode("utf-8", "replace") for w in words if w)
            row["cmdline"] = text or None
        except OSError:
            pass
        try:
            kb = {}
            for line in _read(os.path.join(base, "status"), "rb").decode("utf-8", "replace").splitlines():
                key, _, value = line.partition(":")
                if key in ("VmRSS", "RssAnon", "VmSwap"):
                    kb[key] = int(value.split()[0]) * 1024
            row["ws"] = kb.get("VmRSS")
            row["private_ws"] = kb.get("RssAnon")
            if "RssAnon" in kb:
                row["commit"] = kb["RssAnon"] + kb.get("VmSwap", 0)
        except (OSError, ValueError, IndexError):
            pass
        out.append(row)
    return out


def _win_api():
    """kernel32 / psapi / ntdll / pdh with the argument types this module calls them with."""
    import ctypes
    from ctypes import wintypes as w
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    psapi = ctypes.WinDLL("psapi", use_last_error=True)
    ntdll = ctypes.WinDLL("ntdll")
    H = w.HANDLE
    k32.CreateToolhelp32Snapshot.argtypes = [w.DWORD, w.DWORD]
    k32.CreateToolhelp32Snapshot.restype = H
    k32.Process32FirstW.argtypes = k32.Process32NextW.argtypes = [H, ctypes.c_void_p]
    k32.OpenProcess.argtypes = [w.DWORD, w.BOOL, w.DWORD]
    k32.OpenProcess.restype = H
    k32.CloseHandle.argtypes = [H]
    k32.GetProcessTimes.argtypes = [H] + [ctypes.c_void_p] * 4
    k32.GetSystemTimes.argtypes = [ctypes.c_void_p] * 3
    k32.GlobalMemoryStatusEx.argtypes = [ctypes.c_void_p]
    psapi.GetProcessMemoryInfo.argtypes = [H, ctypes.c_void_p, w.DWORD]
    psapi.GetPerformanceInfo.argtypes = [ctypes.c_void_p, w.DWORD]
    ntdll.NtQueryInformationProcess.argtypes = [H, ctypes.c_int, ctypes.c_void_p, w.ULONG,
                                                ctypes.POINTER(w.ULONG)]
    ntdll.NtQueryInformationProcess.restype = ctypes.c_long
    ntdll.NtQuerySystemInformation.argtypes = [ctypes.c_int, ctypes.c_void_p, w.ULONG,
                                               ctypes.POINTER(w.ULONG)]
    ntdll.NtQuerySystemInformation.restype = ctypes.c_long
    return ctypes, w, k32, psapi, ntdll


def _filetime(ft):
    return (ft.dwHighDateTime << 32) | ft.dwLowDateTime


def _win_snapshot():
    """{pid: (ppid, exe name)} from a Toolhelp process snapshot."""
    ctypes, w, k32, _, _ = _win_api()

    class PROCESSENTRY32W(ctypes.Structure):
        _fields_ = [("dwSize", w.DWORD), ("cntUsage", w.DWORD), ("th32ProcessID", w.DWORD),
                    ("th32DefaultHeapID", ctypes.c_size_t), ("th32ModuleID", w.DWORD),
                    ("cntThreads", w.DWORD), ("th32ParentProcessID", w.DWORD),
                    ("pcPriClassBase", w.LONG), ("dwFlags", w.DWORD),
                    ("szExeFile", w.WCHAR * 260)]

    snap = k32.CreateToolhelp32Snapshot(2, 0)   # TH32CS_SNAPPROCESS
    if not snap or snap == ctypes.c_void_p(-1).value:
        raise OSError(ctypes.get_last_error(), "CreateToolhelp32Snapshot failed")
    out = {}
    try:
        entry = PROCESSENTRY32W()
        entry.dwSize = ctypes.sizeof(entry)
        ok = k32.Process32FirstW(snap, ctypes.byref(entry))
        while ok:
            out[entry.th32ProcessID] = (entry.th32ParentProcessID, entry.szExeFile)
            ok = k32.Process32NextW(snap, ctypes.byref(entry))
    finally:
        k32.CloseHandle(snap)
    return out


def _win_process_table():
    ctypes, w, k32, psapi, ntdll = _win_api()

    class PMC(ctypes.Structure):   # PROCESS_MEMORY_COUNTERS_EX2
        _fields_ = [("cb", w.DWORD), ("PageFaultCount", w.DWORD)] + [
            (n, ctypes.c_size_t) for n in (
                "PeakWorkingSetSize", "WorkingSetSize", "QuotaPeakPagedPoolUsage",
                "QuotaPagedPoolUsage", "QuotaPeakNonPagedPoolUsage", "QuotaNonPagedPoolUsage",
                "PagefileUsage", "PeakPagefileUsage", "PrivateUsage", "PrivateWorkingSetSize")
        ] + [("SharedCommitUsage", ctypes.c_ulonglong)]

    ex_size = PMC.PrivateWorkingSetSize.offset   # PROCESS_MEMORY_COUNTERS_EX ends here

    class UNICODE_STRING(ctypes.Structure):
        _fields_ = [("Length", w.USHORT), ("MaximumLength", w.USHORT), ("Buffer", ctypes.c_void_p)]

    def cmdline(handle):
        size = w.ULONG(0)
        ntdll.NtQueryInformationProcess(handle, 60, None, 0, ctypes.byref(size))   # CommandLine
        if not size.value:
            return None
        buf = ctypes.create_string_buffer(size.value)
        if ntdll.NtQueryInformationProcess(handle, 60, buf, size, ctypes.byref(size)) != 0:
            return None
        us = UNICODE_STRING.from_buffer(buf)
        return ctypes.wstring_at(us.Buffer, us.Length // 2) if us.Buffer and us.Length else None

    out = []
    for pid, (ppid, name) in _win_snapshot().items():
        row = dict(dict.fromkeys(PROCESS_FIELDS), pid=pid, ppid=ppid, name=name, cpu_s=None)
        out.append(row)
        handle = k32.OpenProcess(0x1000, False, pid) if pid else None   # QUERY_LIMITED_INFORMATION
        if not handle:
            continue
        try:
            pmc = PMC()
            pmc.cb = ctypes.sizeof(pmc)
            if psapi.GetProcessMemoryInfo(handle, ctypes.byref(pmc), pmc.cb):
                row["private_ws"] = pmc.PrivateWorkingSetSize
            else:   # before Windows 10 1809 there is no EX2
                pmc.cb = ex_size
                if not psapi.GetProcessMemoryInfo(handle, ctypes.byref(pmc), ex_size):
                    pmc = None
            if pmc is not None:
                row["ws"], row["commit"] = pmc.WorkingSetSize, pmc.PrivateUsage
            times = [w.FILETIME() for _ in range(4)]
            if k32.GetProcessTimes(handle, *[ctypes.byref(t) for t in times]):
                created = _filetime(times[0])
                if created:
                    row["start"] = _iso((created - 116444736000000000) / 1e7)
                row["cpu_s"] = (_filetime(times[2]) + _filetime(times[3])) / 1e7   # kernel + user
            row["cmdline"] = cmdline(handle)
        finally:
            k32.CloseHandle(handle)
    return out


# --- machine counters -------------------------------------------------------------------------

def _linux_meminfo(proc):
    out = {}
    for line in _read(os.path.join(proc, "meminfo")).splitlines():
        key, _, value = line.partition(":")
        words = value.split()
        if words:
            out[key] = int(words[0]) * (1024 if len(words) > 1 and words[1] == "kB" else 1)
    return out


def _linux_cpu(proc):
    """(idle, total) jiffies over all CPUs from the `cpu` line of /proc/stat."""
    for line in _read(os.path.join(proc, "stat")).splitlines():
        if line.startswith("cpu "):
            v = [int(x) for x in line.split()[1:9]]   # user nice system idle iowait irq softirq steal
            v += [0] * (8 - len(v))
            return v[3] + v[4], sum(v)
    raise OSError(f"no cpu line in {proc}/stat")


def _linux_swapped(proc):
    v = {}
    for line in _read(os.path.join(proc, "vmstat")).splitlines():
        key, _, value = line.partition(" ")
        if key in ("pswpin", "pswpout"):
            v[key] = int(value)
    if len(v) < 2:
        raise OSError(f"no pswpin/pswpout in {proc}/vmstat")
    return v["pswpin"] + v["pswpout"]


def _cpu_percent(before, after):
    idle, total = after[0] - before[0], after[1] - before[1]
    if total <= 0:
        return None
    return round(max(0.0, min(100.0, 100.0 * (1 - idle / total))), 1)


def _guard(fn, *args):
    try:
        return fn(*args), None
    except (OSError, ValueError, IndexError, KeyError) as e:
        return None, f"{type(e).__name__}: {e}"


def _linux_counters(interval, proc="/proc"):
    """The cpu, memory, commit, pagefile and paging sections from a /proc root."""
    cpu0, cpu_err = _guard(_linux_cpu, proc)
    swp0, swp_err = _guard(_linux_swapped, proc)
    began = time.monotonic()
    time.sleep(interval)
    elapsed = time.monotonic() - began   # the rate is over the time that passed, not the one asked
    cpu1, cpu_err1 = _guard(_linux_cpu, proc) if cpu0 is not None else (None, cpu_err)
    swp1, swp_err1 = _guard(_linux_swapped, proc) if swp0 is not None else (None, swp_err)
    out = {}
    pct = _cpu_percent(cpu0, cpu1) if cpu1 is not None else None
    out["cpu"] = ({"available": True, "percent": pct, "count": os.cpu_count()}
                  if pct is not None else _off(cpu_err1 or "no CPU time passed"))
    mem, mem_err = _guard(_linux_meminfo, proc)
    if mem is None:
        out["memory"] = out["commit"] = out["pagefile"] = _off(mem_err)
    else:
        def section(**keys):
            missing = [k for k in keys.values() if k is not None and k not in mem]
            if missing:
                return _off("not in meminfo: " + ", ".join(missing))
            return dict({"available": True}, **{f: (mem[k] if k else None) for f, k in keys.items()})
        out["memory"] = section(physical_total="MemTotal", physical_available="MemAvailable")
        out["commit"] = section(total="Committed_AS", limit="CommitLimit", peak=None)
        out["pagefile"] = section(total="SwapTotal", used=None, peak=None)
        if out["pagefile"]["available"]:
            out["pagefile"]["used"] = mem["SwapTotal"] - mem.get("SwapFree", mem["SwapTotal"])
    if swp1 is None:
        out["paging"] = _off(swp_err1)
    elif interval <= 0:
        out["paging"] = _off("no interval to measure a rate over")
    else:
        out["paging"] = {"available": True, "pages_per_s": round((swp1 - swp0) / elapsed, 1)}
    return out


def _pdh():
    """A small PDH wrapper: add English counter paths to one query, collect, read values."""
    import ctypes
    from ctypes import wintypes as w
    pdh = ctypes.WinDLL("pdh")
    pdh.PdhOpenQueryW.argtypes = [w.LPCWSTR, ctypes.c_size_t, ctypes.POINTER(w.HANDLE)]
    pdh.PdhAddEnglishCounterW.argtypes = [w.HANDLE, w.LPCWSTR, ctypes.c_size_t,
                                          ctypes.POINTER(w.HANDLE)]
    pdh.PdhCollectQueryData.argtypes = [w.HANDLE]
    pdh.PdhCloseQuery.argtypes = [w.HANDLE]
    pdh.PdhGetFormattedCounterArrayW.argtypes = [w.HANDLE, w.DWORD, ctypes.POINTER(w.DWORD),
                                                 ctypes.POINTER(w.DWORD), ctypes.c_void_p]
    for f in ("PdhOpenQueryW", "PdhAddEnglishCounterW", "PdhCollectQueryData", "PdhCloseQuery",
              "PdhGetFormattedCounterArrayW"):
        getattr(pdh, f).restype = w.DWORD

    class VALUE(ctypes.Structure):   # PDH_FMT_COUNTERVALUE with the double member
        _fields_ = [("CStatus", w.DWORD), ("doubleValue", ctypes.c_double)]

    class ITEM(ctypes.Structure):    # PDH_FMT_COUNTERVALUE_ITEM_W
        _fields_ = [("szName", w.LPWSTR), ("FmtValue", VALUE)]

    class Query:
        def __init__(self):
            self.h = w.HANDLE()
            st = pdh.PdhOpenQueryW(None, 0, ctypes.byref(self.h))
            if st:
                raise OSError(f"PdhOpenQuery failed (0x{st:08X})")

        def add(self, path):
            """A counter handle, or a reason string when the counter set or counter is missing."""
            c = w.HANDLE()
            st = pdh.PdhAddEnglishCounterW(self.h, path, 0, ctypes.byref(c))
            if st:
                return f"counter {path} is not present (PDH 0x{st:08X})"
            return c

        def collect(self):
            pdh.PdhCollectQueryData(self.h)

        def values(self, counter):
            """{instance name: value} for a counter (one instance, or a wildcard)."""
            fmt = 0x200 | 0x8000   # PDH_FMT_DOUBLE | PDH_FMT_NOCAP100
            size, count, buf = w.DWORD(0), w.DWORD(0), None
            for _ in range(4):   # instances can appear between the size call and the fill call
                st = pdh.PdhGetFormattedCounterArrayW(counter, fmt, ctypes.byref(size),
                                                      ctypes.byref(count), buf)
                if st == 0x800007D2 and size.value:   # PDH_MORE_DATA: (re)size the buffer
                    buf = ctypes.create_string_buffer(size.value)
                    continue
                break
            if st or buf is None:
                return {}
            items = ctypes.cast(buf, ctypes.POINTER(ITEM))
            return {items[i].szName: items[i].FmtValue.doubleValue for i in range(count.value)
                    if items[i].FmtValue.CStatus in (0, 1)}   # VALID_DATA, NEW_DATA

        def close(self):
            pdh.PdhCloseQuery(self.h)

    return Query()


GPU_ENGINE = r"\GPU Engine(*)\Utilization Percentage"
GPU_DEDICATED = r"\GPU Process Memory(*)\Dedicated Usage"
GPU_SHARED = r"\GPU Process Memory(*)\Shared Usage"
PAGES_PER_SEC = r"\Memory\Pages/sec"


def gpu_section(engine, dedicated, shared, names):
    """The gpu section from PDH instance values. engine: {"pid_<n>_..._engtype_<T>": %},
    dedicated / shared: {"pid_<n>_...": bytes}, names: {pid: process name}."""
    per = {}

    def entry(pid):
        return per.setdefault(pid, {"pid": pid, "name": names.get(pid), "util": 0.0, "engines": {},
                                    "dedicated": 0, "shared": 0})
    # One instance is one process on one engine (luid, phys, eng). Utilisation is per engine, so
    # a type's figure is its busiest engine, never a sum over engines: that sum could pass 100.
    by_engine = {}
    for inst, value in engine.items():
        m = re.match(r"pid_(\d+)_(.*)_engtype_(.*)$", inst)
        if not m:
            continue
        e = entry(int(m.group(1)))
        kind = m.group(3) or "other"
        e["engines"][kind] = max(e["engines"].get(kind, 0.0), value)
        key = (kind, m.group(2))
        by_engine[key] = by_engine.get(key, 0.0) + value   # every process on that engine
    totals = {}
    for (kind, _), value in by_engine.items():
        totals[kind] = max(totals.get(kind, 0.0), value)
    for field, values in (("dedicated", dedicated), ("shared", shared)):
        for inst, value in values.items():
            m = re.match(r"pid_(\d+)_", inst)
            if m:
                entry(int(m.group(1)))[field] += int(value)
    for e in per.values():
        e["engines"] = {k: round(v, 1) for k, v in sorted(e["engines"].items())}
        e["util"] = max(e["engines"].values(), default=0.0)   # the process's busiest engine
    rows = [e for e in per.values() if e["util"] or e["dedicated"] or e["shared"]]
    return {"available": True,
            "engines": {k: round(v, 1) for k, v in sorted(totals.items())},
            "dedicated": sum(e["dedicated"] for e in rows),
            "shared": sum(e["shared"] for e in rows),
            "by_util": sorted(rows, key=lambda e: (-e["util"], -e["dedicated"], e["pid"]))[:SAMPLE_TOP],
            "by_dedicated": sorted(rows, key=lambda e: (-e["dedicated"], -e["util"], e["pid"]))[:SAMPLE_TOP]}


def _win_pagefile(ctypes, w, ntdll, page):
    """total, used, peak bytes over every paging file (SystemPageFileInformation)."""
    class PAGEFILE(ctypes.Structure):
        _fields_ = [("NextEntryOffset", w.ULONG), ("TotalSize", w.ULONG), ("TotalInUse", w.ULONG),
                    ("PeakUsage", w.ULONG), ("NameLength", w.USHORT), ("NameMax", w.USHORT),
                    ("NameBuffer", ctypes.c_void_p)]
    size = 4096
    while True:
        buf, got = ctypes.create_string_buffer(size), w.ULONG(0)
        st = ntdll.NtQuerySystemInformation(18, buf, size, ctypes.byref(got)) & 0xFFFFFFFF
        if st == 0xC0000004 and size < 1 << 20:   # STATUS_INFO_LENGTH_MISMATCH
            size *= 4
            continue
        if st:
            raise OSError(f"NtQuerySystemInformation(SystemPageFileInformation) 0x{st:08X}")
        break
    total = used = peak = 0
    offset = 0
    while got.value:
        e = PAGEFILE.from_buffer(buf, offset)
        total, used, peak = total + e.TotalSize, used + e.TotalInUse, peak + e.PeakUsage
        if not e.NextEntryOffset:
            break
        offset += e.NextEntryOffset
    return {"available": True, "total": total * page, "used": used * page, "peak": peak * page}


def _win_counters(interval, gpu):
    ctypes, w, k32, psapi, ntdll = _win_api()

    class PERF(ctypes.Structure):
        _fields_ = [("cb", w.DWORD)] + [(n, ctypes.c_size_t) for n in (
            "CommitTotal", "CommitLimit", "CommitPeak", "PhysicalTotal", "PhysicalAvailable",
            "SystemCache", "KernelTotal", "KernelPaged", "KernelNonpaged", "PageSize")] + [
            ("HandleCount", w.DWORD), ("ProcessCount", w.DWORD), ("ThreadCount", w.DWORD)]

    class MEMSTATUS(ctypes.Structure):
        _fields_ = [("dwLength", w.DWORD), ("dwMemoryLoad", w.DWORD)] + [
            (n, ctypes.c_ulonglong) for n in (
                "ullTotalPhys", "ullAvailPhys", "ullTotalPageFile", "ullAvailPageFile",
                "ullTotalVirtual", "ullAvailVirtual", "ullAvailExtendedVirtual")]

    def cpu_times():
        idle, kernel, user = w.FILETIME(), w.FILETIME(), w.FILETIME()
        if not k32.GetSystemTimes(ctypes.byref(idle), ctypes.byref(kernel), ctypes.byref(user)):
            raise OSError(ctypes.get_last_error(), "GetSystemTimes failed")
        return _filetime(idle), _filetime(kernel) + _filetime(user)   # kernel time includes idle

    out = {}
    query, pdh_err = _guard(_pdh)
    counters = {}
    if query is not None:
        wanted = [PAGES_PER_SEC] + ([GPU_ENGINE, GPU_DEDICATED, GPU_SHARED] if gpu else [])
        counters = {path: query.add(path) for path in wanted}
        query.collect()
    try:
        cpu0, cpu_err = _guard(cpu_times)
        time.sleep(interval)
        cpu1, cpu_err1 = _guard(cpu_times) if cpu0 is not None else (None, cpu_err)
        if query is not None:
            query.collect()
        pct = _cpu_percent(cpu0, cpu1) if cpu1 is not None else None
        out["cpu"] = ({"available": True, "percent": pct, "count": os.cpu_count()}
                      if pct is not None else _off(cpu_err1 or "no CPU time passed"))

        perf = PERF()
        perf.cb = ctypes.sizeof(perf)
        mem = MEMSTATUS()
        mem.dwLength = ctypes.sizeof(mem)
        if k32.GlobalMemoryStatusEx(ctypes.byref(mem)):
            out["memory"] = {"available": True, "physical_total": mem.ullTotalPhys,
                             "physical_available": mem.ullAvailPhys}
        else:
            out["memory"] = _off(f"GlobalMemoryStatusEx failed ({ctypes.get_last_error()})")
        if psapi.GetPerformanceInfo(ctypes.byref(perf), perf.cb):
            page = perf.PageSize
            out["commit"] = {"available": True, "total": perf.CommitTotal * page,
                             "limit": perf.CommitLimit * page, "peak": perf.CommitPeak * page}
            pf, pf_err = _guard(_win_pagefile, ctypes, w, ntdll, page)
            out["pagefile"] = pf if pf is not None else _off(pf_err)
        else:
            reason = f"GetPerformanceInfo failed ({ctypes.get_last_error()})"
            out["commit"] = out["pagefile"] = _off(reason)

        def read(path):
            c = counters.get(path)
            if query is None:
                return None, pdh_err
            if isinstance(c, str):
                return None, c
            return query.values(c), None

        pages, why = read(PAGES_PER_SEC)
        if pages:
            out["paging"] = {"available": True, "pages_per_s": round(next(iter(pages.values())), 1)}
        else:
            out["paging"] = _off(why or f"counter {PAGES_PER_SEC} gave no value")
        if gpu:
            engine, why = read(GPU_ENGINE)
            dedicated, why_d = read(GPU_DEDICATED)
            shared, _ = read(GPU_SHARED)
            if engine is None and dedicated is None:
                out["gpu"] = _off(why or why_d)
            elif not engine and not dedicated:
                out["gpu"] = _off("the GPU counter sets have no instances (no GPU adapter in use)")
            else:
                names, _ = _guard(_win_snapshot)
                out["gpu"] = gpu_section(engine or {}, dedicated or {}, shared or {},
                                         {p: n for p, (_, n) in (names or {}).items()})
    finally:
        if query is not None:
            query.close()
    return out


def _other_counters(interval):
    reason = f"not read on {sys.platform}"
    out = {k: _off(reason) for k in ("cpu", "commit", "pagefile", "paging")}
    sysconf = getattr(os, "sysconf", None)
    try:
        total = sysconf("SC_PHYS_PAGES") * sysconf("SC_PAGE_SIZE")
        out["memory"] = {"available": True, "physical_total": total, "physical_available": None}
    except (TypeError, ValueError, OSError):
        out["memory"] = _off(reason)
    time.sleep(interval)
    return out


def top_processes(table, n=SAMPLE_TOP):
    """The processes section: the top n by private working set and by commit, without cmdline."""
    keep = [f for f in PROCESS_FIELDS if f != "cmdline"]
    slim = [{k: p.get(k) for k in keep} for p in table]

    def size(p, key):   # by_ws ranks the private working set, or the working set where unread
        return p["ws"] if key == "private_ws" and p[key] is None else p[key]

    def rank(key):
        rows = [p for p in slim if size(p, key) is not None]
        return sorted(rows, key=lambda p: (-size(p, key), p["pid"]))[:n]
    return {"available": True, "count": len(slim), "by_ws": rank("private_ws"),
            "by_commit": rank("commit")}


def take_sample(processes=False, gpu=False, interval=SAMPLE_INTERVAL, categories=False, home=None):
    """One sample record (a dict); see the module docstring for its sections. categories=True adds
    the categories block: the process table is read before and after the counters' interval, so
    each process's CPU time is read twice; `home` is the LIPOK_HOME whose hub ledger names the
    running jobs (lipok_home() when None). Starts no process."""
    t = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    linux = sys.platform.startswith("linux") and os.path.isdir("/proc/self")
    rec = {"schema": 1, "t": t, "os": "windows" if sys.platform == "win32" else ("linux" if linux else sys.platform),
           "interval_s": interval}
    def read_table():   # (table, its middle on the monotonic clock, None) or (None, None, reason)
        t0 = time.monotonic()
        try:
            rows = process_table()
        except (OSError, RuntimeError, ValueError, IndexError) as e:
            return None, None, f"{type(e).__name__}: {e}"
        return rows, (t0 + time.monotonic()) / 2, None

    before = before_at = before_err = None
    if categories:
        before, before_at, before_err = read_table()
    if sys.platform == "win32":
        rec.update(_win_counters(interval, gpu))
    elif linux:
        rec.update(_linux_counters(interval))
    else:
        rec.update(_other_counters(interval))
    table = table_at = table_err = None
    if processes or (categories and before is not None):
        table, table_at, table_err = read_table()
    if processes:
        rec["processes"] = top_processes(table) if table is not None else _off(table_err)
    if categories:
        if before is None or table is None:
            rec["categories"] = _off(before_err or table_err)
        else:
            managed, notes = _managed_now(table, lipok_home() if home is None else home)
            rec["categories"] = category_block(table, before, table_at - before_at, managed=managed,
                                               self_pid=os.getpid(), notes=notes)
    if gpu and "gpu" not in rec:
        rec["gpu"] = _off("GPU counters are read through PDH, on Windows only")
    return rec


def _gb(n):
    return "?" if n is None else f"{n / 1024 ** 3:.2f}"


def _summary(rec):
    lines = []
    s = rec.get("cpu", {})
    lines.append(f"cpu {s['percent']}% of {s['count']}" if s.get("available") else f"cpu: {s.get('reason')}")
    s = rec.get("memory", {})
    lines.append(f"memory available {_gb(s.get('physical_available'))} of {_gb(s.get('physical_total'))} GB"
                 if s.get("available") else f"memory: {s.get('reason')}")
    s = rec.get("commit", {})
    lines.append(f"commit {_gb(s['total'])} of {_gb(s['limit'])} GB, peak {_gb(s['peak'])}"
                 if s.get("available") else f"commit: {s.get('reason')}")
    s = rec.get("pagefile", {})
    lines.append(f"pagefile used {_gb(s['used'])} of {_gb(s['total'])} GB, peak {_gb(s['peak'])}"
                 if s.get("available") else f"pagefile: {s.get('reason')}")
    s = rec.get("paging", {})
    lines.append(f"paging {s['pages_per_s']} pages/s" if s.get("available") else f"paging: {s.get('reason')}")
    s = rec.get("processes")
    if s is not None:
        if s.get("available"):
            lines.append(f"processes {s['count']}; top by private working set:")
            for p in s["by_ws"][:5]:
                ws = p["private_ws"] if p["private_ws"] is not None else p["ws"]
                lines.append(f"  {p['pid']:>7} {_gb(ws)} GB ws, {_gb(p['commit'])} GB commit  {p['name']}")
        else:
            lines.append(f"processes: {s.get('reason')}")
    s = rec.get("gpu")
    if s is not None:
        if s.get("available"):
            eng = ", ".join(f"{k} {v}%" for k, v in s["engines"].items()) or "idle"
            lines.append(f"gpu {eng}; dedicated {_gb(s['dedicated'])} GB, shared {_gb(s['shared'])} GB")
            for p in s["by_util"][:5]:
                lines.append(f"  {p['pid']:>7} {p['util']}% {_gb(p['dedicated'])} GB  {p['name']}")
        else:
            lines.append(f"gpu: {s.get('reason')}")
    s = rec.get("categories")
    if s is not None:
        if s.get("available"):
            lines.append(f"categories of {s['count']} processes:")
            for c in CATEGORIES + ("lipok",):
                g = s[c]
                ws = g.get("private_ws", g.get("ws"))
                cpu = f"{g['cpu']}% cpu" if "cpu" in g else "cpu ?"
                lines.append(f"  {c:<16}{g['count']:>5}  {_gb(ws)} GB ws, {_gb(g.get('commit'))} GB commit, {cpu}")
            lines.extend(f"  {n}" for n in s.get("notes", ()))
        else:
            lines.append(f"categories: {s.get('reason')}")
    return lines


def append_line(path, line):
    """Append `line` and a newline to `path` in one write that concurrent writers cannot split or
    overwrite. POSIX: one write(2) on an O_APPEND descriptor. Windows: the C runtime's O_APPEND
    seeks and then writes, two steps that race, so the file is opened with FILE_APPEND_DATA
    alone, and the kernel puts each WriteFile at the end of the file."""
    data = (line + "\n").encode("utf-8")
    if sys.platform != "win32":
        fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
        try:
            done = os.write(fd, data)
            if done != len(data):   # disk full or a file-size limit: say so, never exit 0
                raise OSError(f"short write: {done} of {len(data)} bytes")
        finally:
            os.close(fd)
        return
    import ctypes
    from ctypes import wintypes as w
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    k32.CreateFileW.argtypes = [w.LPCWSTR, w.DWORD, w.DWORD, ctypes.c_void_p, w.DWORD, w.DWORD,
                                w.HANDLE]
    k32.CreateFileW.restype = w.HANDLE
    k32.WriteFile.argtypes = [w.HANDLE, ctypes.c_char_p, w.DWORD, ctypes.POINTER(w.DWORD),
                              ctypes.c_void_p]
    k32.CloseHandle.argtypes = [w.HANDLE]
    # FILE_APPEND_DATA; share read, write and delete; OPEN_ALWAYS; FILE_ATTRIBUTE_NORMAL
    handle = k32.CreateFileW(str(path), 0x0004, 0x7, None, 4, 0x80, None)
    if handle is None or handle == ctypes.c_void_p(-1).value:
        err = ctypes.get_last_error()
        raise OSError(None, ctypes.FormatError(err).strip(), str(path), err)
    try:
        done = w.DWORD(0)
        if not k32.WriteFile(handle, data, len(data), ctypes.byref(done), None):
            err = ctypes.get_last_error()
            raise OSError(None, ctypes.FormatError(err).strip(), str(path), err)
        if done.value != len(data):
            raise OSError(f"short write: {done.value} of {len(data)} bytes")
    finally:
        k32.CloseHandle(handle)


def cmd_sample(args):
    flags = {"--processes": False, "--gpu": False, "--categories": False, "--json": False}
    for a in args:
        if a not in flags:
            raise Usage(f"hub sample [--processes] [--gpu] [--categories] [--json]: unknown argument {a}")
        flags[a] = True
    # A person's one shot: no rate floor, but the sampler lock as every sampler takes it.
    r = sample_once(lipok_home(), min_interval_s=0, processes=flags["--processes"],
                    gpu=flags["--gpu"], categories=flags["--categories"])
    if not r["written"]:
        if r["skip"] == "locked":
            h = r["holder"]
            print(f"REFUSED another sampler holds {lipok_home() / 'hub' / SAMPLER_LOCK}: pid "
                  f"{h['pid']} thread {h['thread']} since {h['since']} ({h['state']}); try again "
                  f"in a moment")
            return 4
        raise Broken(f"ERROR {r['error']}")
    # Retention notes on stderr, before stdout, so the last line stays the record or SAMPLE.
    for note in r["notes"]:
        print(f"NOTE {note}", file=sys.stderr, flush=True)
    if flags["--json"]:
        print(json.dumps(r["record"]))
    else:
        print("\n".join(_summary(r["record"])))
        print(f"SAMPLE {r['path']}")
    return 0


# --- sample history: retention (pruned on write) and read_series --------------------------------

SAMPLE_DAYS = 31          # UTC day files kept by default, today's included (LIPOK_HUB_SAMPLE_DAYS):
                          # hub report's default 30 x 24 h starts on the date 30 days back, so 31
                          # dates keep every sample a default report reads
SAMPLE_DAYS_MAX = 3650
SAMPLES_NAME = re.compile(r"([0-9]{4})-([0-9]{2})-([0-9]{2})\.jsonl")
SERIES_GAP_S = 900        # a hole is a gap past this when no neighbouring spacing is known
SERIES_GAP_MIN_S = 60     # ... else past max(this, 3 x the longer neighbouring spacing)
SERIES_SLACK_S = 120      # the bisection aims this much before since: lines may be a little out of order
SERIES_BLOCK = 16384      # the bisection of the oldest day file stops this close to the window
SERIES_PROBE = 4096       # bytes per read of a bisection probe (the file is opened unbuffered)
SERIES_LINE_MAX = 1 << 20  # a stretch this long without a newline is damage: the rest of that file is skipped
SERIES_AGG = ("max", "min", "last")


def sample_days(env=None):
    """(days, problem): the samples' retention in whole UTC days, LIPOK_HUB_SAMPLE_DAYS (1 to
    SAMPLE_DAYS_MAX) when set, else SAMPLE_DAYS. A value that is not such a number gives
    SAMPLE_DAYS and says so in `problem` (None otherwise): a typo never shortens the window."""
    v = (os.environ if env is None else env).get("LIPOK_HUB_SAMPLE_DAYS", "").strip()
    if v == "":
        return SAMPLE_DAYS, None
    if re.fullmatch(r"[0-9]{1,9}", v) and 1 <= int(v) <= SAMPLE_DAYS_MAX:
        return int(v), None
    return SAMPLE_DAYS, (f"LIPOK_HUB_SAMPLE_DAYS must be a whole number of days, 1 to "
                         f"{SAMPLE_DAYS_MAX}, not {v!r}: kept {SAMPLE_DAYS}")


def _sample_day(name):
    """The date of a samples file named exactly YYYY-MM-DD.jsonl (a real date), else None."""
    from datetime import date
    m = SAMPLES_NAME.fullmatch(name)
    try:
        return date(int(m[1]), int(m[2]), int(m[3])) if m else None
    except ValueError:
        return None


def prune_samples(home, days, now=None):
    """Delete <home>/hub/samples's day files older than `days` UTC days: the files of the last
    `days` dates up to the UTC date of `now` (epoch seconds, time.time() when None) are kept,
    that date's included. Only a regular file named exactly YYYY-MM-DD.jsonl with a real date is
    ever removed: another name, a folder or a link (not followed) is left alone, and nothing
    outside that folder is touched. {"removed": [names], "errors": [text]}; a file or folder that
    cannot be read or removed is an error line, never an exception."""
    from datetime import timedelta
    if isinstance(days, bool) or not isinstance(days, int) or not 1 <= days <= SAMPLE_DAYS_MAX:
        raise ValueError(f"days must be a whole number, 1 to {SAMPLE_DAYS_MAX}, not {days!r}")
    folder = pathlib.Path(home) / "hub" / "samples"
    today = datetime.fromtimestamp(time.time() if now is None else now, timezone.utc).date()
    first_kept = today - timedelta(days=days - 1)
    out = {"removed": [], "errors": []}
    try:
        entries = sorted(os.scandir(folder), key=lambda e: e.name)
    except FileNotFoundError:
        return out
    except OSError as e:
        out["errors"].append(f"hub/samples/ cannot be listed ({type(e).__name__}: {e})")
        return out
    for e in entries:
        day = _sample_day(e.name)
        if day is None or day >= first_kept:
            continue
        try:
            if not e.is_file(follow_symlinks=False):
                continue
            os.unlink(e.path)
            out["removed"].append(e.name)
        except FileNotFoundError:   # another writer pruned it first
            pass
        except OSError as err:      # Windows: open in a reader; the next write tries again
            out["errors"].append(f"hub/samples/{e.name} cannot be removed ({type(err).__name__}: {err})")
    return out


def _line_t(line):
    """The t of one samples line (bytes) in epoch seconds, or None when it cannot be read."""
    try:
        r = json.loads(line)
    except (ValueError, RecursionError):   # RecursionError: a line nested too deep
        return None
    return _epoch(r.get("t")) if isinstance(r, dict) and isinstance(r.get("t"), str) else None


def _line_at(f, pos):
    """The bytes of the unbuffered file `f` from `pos` through the next newline (or the end), read
    SERIES_PROBE bytes at a time: a probe costs its line and less than SERIES_PROBE more. A
    stretch without a newline stops at SERIES_LINE_MAX bytes (damage), returned without one: a
    probe never reads more than SERIES_LINE_MAX + SERIES_PROBE bytes."""
    f.seek(pos)
    out = bytearray()   # extended in place: a long line costs its length, not its square
    while len(out) < SERIES_LINE_MAX:
        chunk = f.read(SERIES_PROBE)
        if not chunk:
            break
        i = chunk.find(b"\n")
        if i >= 0:
            out += chunk[:i + 1]
            break
        out += chunk
    return bytes(out)


def _series_start(f, since):
    """A line start in the open day file `f` (unbuffered, binary) at most SERIES_BLOCK bytes and
    one line before its first line whose t is at or after `since`, every line before it earlier
    than `since`: a bisection on the line times, since lines are appended in time order (the
    caller aims SERIES_SLACK_S early, for a sample stamped at its start and appended after a
    later one). A line whose t cannot be read counts as in the window, so such damage costs bytes
    read, never samples. A probe inside a stretch with no newline (_line_at stops it at
    SERIES_LINE_MAX) counts as in the window too, so the bisection moves before it (each halving
    reads at most two probes of SERIES_LINE_MAX + SERIES_PROBE bytes), and read_series then stops
    that file at the stretch: such damage costs the file's samples after it, and when the stretch
    lies before `since` the bisection can stop before it, so up to the file's whole window."""
    hi = f.seek(0, os.SEEK_END)
    lo = 0
    while hi - lo > SERIES_BLOCK:
        mid = (lo + hi) // 2
        held = _line_at(f, mid - 1)    # the line that holds mid - 1
        start = mid - 1 + len(held)
        if start >= hi or not held.endswith(b"\n"):   # no line starts in [mid, hi), or damage
            hi = mid                   # (no newline in SERIES_LINE_MAX): in the window, unread
            continue
        line = _line_at(f, start)
        t = _line_t(line)
        if t is None or t >= since:
            hi = mid
        else:                          # this line and every one before it are earlier
            lo = start + len(line)
    return lo


def _series_value(rec, path):
    """The number at dotted `path` in `rec`, or None: a missing key, a section that is not an
    object, or a value that is not a finite number (a bool included) is None, never 0."""
    import math
    v = rec
    for part in path.split("."):
        if not isinstance(v, dict) or part not in v:
            return None
        v = v[part]
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return None
    try:
        return v if math.isfinite(v) else None
    except OverflowError:   # an int past a float's range: not a measurement
        return None


def read_series(home, since, fields, points, agg="max", now=None):
    """Time series of sample fields since `since`, from <home>/hub/samples, for a caller that
    loads this module by path (the watcher, the dashboard). Never raises for the files; a wrong
    argument is a ValueError.

    since   epoch seconds, or an ISO UTC time (YYYY-MM-DDTHH:MM:SS[Z])
    fields  dotted paths into a record: "memory.physical_available", "categories.docker.ws"
    points  the most points returned (a whole number above 0)
    agg     how a bucket's value is chosen when thinning: "max" (default: a peak of memory or CPU
            stays visible), "min" (the dip of a field such as memory.physical_available), "last"
    now     the end of the window for the trailing gap (time.time() when None)

    Reading: only the day files dated from since's UTC date on; in that oldest file, the start of
    the window is found by bisection (_series_start) aimed SERIES_SLACK_S before `since` (samples
    are appended in time order to within a few seconds: one is stamped when it starts and written
    when it ends), so the bytes read are the window's lines plus at most SERIES_BLOCK bytes, the
    slack's lines and a few probe reads, whatever the length of history. Lines are read one by
    one and only the asked fields are kept, so memory grows with samples x fields, not bytes. A
    line that is not a JSON object, has another schema or no readable t is skipped and counted;
    a file that cannot be read is a note; `skipped` counts the lines read, so a damaged line in
    the slack or the bisection's last block counts too. A stretch of SERIES_LINE_MAX bytes with no
    newline (a damaged file) ends the reading of that file: it counts as one skipped line and a
    note, the samples after it in that file are not read (a gap, when nothing else covers it;
    with the stretch before `since` in the oldest file, up to the whole window of that file), and the
    bytes read stay bounded, a probe reading at most SERIES_LINE_MAX + SERIES_PROBE. Points
    are in time order (sorted by t). A clock stepped back by more than the slack inside the
    oldest file can hide the lines stamped before the step from the bisection.

    Thinning: with more samples than `points`, the span from the first to the last sample is cut
    into `points` equal buckets; each non-empty bucket is one point at its last sample's t, each
    field's value the bucket's `agg` over its non-None values (None when it has none).

    Gaps: computed on the samples before thinning, never interpolated. A stretch with no sample
    is a gap [start, end] (epoch seconds) when longer than max(SERIES_GAP_MIN_S, 3 x the longer
    of the spacings beside it), SERIES_GAP_S when there is none (a lone sample): a 10-minute hole
    at the dashboard's 15 s is a gap, the switch from 15 s to the watcher's 5 minutes is not. The
    stretches from `since` to the first sample and from the last sample to `now` count too. A
    bucket may straddle a gap; the gaps list is what marks it.

    Returns {"since", "until", "t": [epoch s], "values": {field: [number or None]}, "gaps":
    [[start, end]], "agg", "samples" (lines in the window), "skipped", "notes"}."""
    import io, math
    if isinstance(since, bool):
        raise ValueError(f"since must be epoch seconds or an ISO UTC time, not {since!r}")
    if isinstance(since, (int, float)):
        since_s = float(since) if -1e15 < since < 1e15 else None   # inf and past a float: refused
    elif isinstance(since, str) and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z?", since):
        since_s = _epoch(since)
    else:
        since_s = None
    try:   # the oldest day file read: since's UTC date (every file for a since before 1970)
        if since_s != since_s:
            raise ValueError("NaN")
        aim = since_s - SERIES_SLACK_S
        first = datetime.fromtimestamp(aim, timezone.utc).date() if aim > 0 else None
    except (TypeError, OverflowError, OSError, ValueError):   # None, NaN, out of range
        raise ValueError(f"since must be epoch seconds or an ISO UTC time, not {since!r}") from None
    try:   # read once, a repeated path once: every values list stays aligned with t
        fields = [] if isinstance(fields, str) else list(dict.fromkeys(fields))
    except TypeError:   # not iterable, or a path that is not hashable
        fields = []
    if not fields or not all(isinstance(x, str) and x for x in fields):
        raise ValueError("fields must be a non-empty list of dotted paths")
    if isinstance(points, bool) or not isinstance(points, int) or points < 1:
        raise ValueError(f"points must be a whole number above 0, not {points!r}")
    if agg not in SERIES_AGG:
        raise ValueError(f"agg must be one of {', '.join(SERIES_AGG)}, not {agg!r}")
    now = time.time() if now is None else now
    if isinstance(now, bool) or not isinstance(now, (int, float)) or not -1e15 < now < 1e15:
        raise ValueError(f"now must be epoch seconds, not {now!r}")
    folder = pathlib.Path(home) / "hub" / "samples"
    notes, skipped, rows = [], 0, []   # rows: (t, [the fields' values])
    try:
        names = sorted(n for n in os.listdir(folder) if _sample_day(n))
    except FileNotFoundError:
        names = []
    except OSError as e:
        names = []
        notes.append(f"hub/samples/ cannot be listed ({type(e).__name__})")
    for n in names:
        day = _sample_day(n)
        if first is not None and day < first:
            continue
        try:
            with open(folder / n, "rb", buffering=0) as f:   # probes read only what they ask
                f.seek(_series_start(f, aim) if day == first else 0)
                lines = io.BufferedReader(f, SERIES_BLOCK)   # reads ahead at most a block
                while True:   # the rest, line by line, each at most SERIES_LINE_MAX bytes
                    pos = lines.tell()
                    raw = lines.readline(SERIES_LINE_MAX)
                    if not raw:
                        break
                    if len(raw) == SERIES_LINE_MAX and not raw.endswith(b"\n"):
                        skipped += 1
                        notes.append(f"hub/samples/{n}: no newline in {SERIES_LINE_MAX} bytes from "
                                     f"byte {pos}; the rest of the file is skipped")
                        break
                    if not raw.strip():
                        continue
                    try:
                        r = json.loads(raw)
                    except (ValueError, RecursionError):
                        skipped += 1
                        continue
                    t = _epoch(r.get("t")) if isinstance(r, dict) and isinstance(r.get("t"), str) else None
                    schema = r.get("schema", 1) if isinstance(r, dict) else None
                    if t is None or type(schema) is not int or schema != 1:
                        skipped += 1
                        continue
                    if t >= since_s:
                        rows.append((t, [_series_value(r, x) for x in fields]))
        except OSError as e:
            notes.append(f"hub/samples/{n} cannot be read ({type(e).__name__})")
            continue
    rows.sort(key=lambda x: x[0])
    ts = [t for t, _ in rows]
    edges = [since_s] + ts + ([now] if now > (ts[-1] if ts else since_s) else [])
    steps = [b - a for a, b in zip(ts, ts[1:])]   # steps[k]: ts[k] to ts[k+1]
    gaps = []
    for i, (a, b) in enumerate(zip(edges, edges[1:])):
        k = i - 1                      # the step a -> b is steps[k] when both are samples
        near = [steps[j] for j in (k - 1, k + 1) if 0 <= j < len(steps)]
        if not (0 <= k < len(steps)):  # an edge: the spacing inside it
            near = steps[:1] if i == 0 else steps[-1:]
        limit = max(SERIES_GAP_MIN_S, 3 * max(near)) if near else SERIES_GAP_S
        if b - a > limit:
            gaps.append([a, b])
    if len(rows) <= points:
        buckets = [[r] for r in rows]
    else:
        width = (ts[-1] - ts[0]) / points
        buckets = [[] for _ in range(points)]
        for t, r in rows:
            buckets[min(points - 1, int((t - ts[0]) / width)) if width > 0 else 0].append((t, r))
        buckets = [b for b in buckets if b]
    out_t, values = [], {f: [] for f in fields}
    for b in buckets:
        out_t.append(b[-1][0])
        for x, f in enumerate(fields):
            vs = [v[x] for _, v in b if v[x] is not None]
            values[f].append(None if not vs else max(vs) if agg == "max" else
                             min(vs) if agg == "min" else vs[-1])
    return {"since": since_s, "until": now, "t": out_t, "values": values, "gaps": gaps,
            "agg": agg, "samples": len(rows), "skipped": skipped, "notes": notes}



# --- one sampler per machine: sample_once, the sampler lock and the rate floor -----------------

SAMPLER_LOCK = "sampler.lock"   # <home>/hub/sampler.lock: held while one sample is taken and written
SAMPLER_STALE_S = 120     # a sampler lock older than this is taken over whoever holds it (admit.lock's rule)
SAMPLE_MIN_INTERVAL_S = 10   # sample_once's default rate floor, in seconds since the last written sample
SAMPLE_TAIL = 65536       # bytes read from the end of the newest day file for the last written t


def _sampler_runner():
    """lipok_runner (its process_start) where it reads a start time in process: Windows, or a
    /proc. Elsewhere it would run `ps`, so None, and a holder's liveness rests on its pid alone."""
    if sys.platform != "win32" and not os.path.isdir("/proc/self"):
        return None
    try:
        return _runner()
    except Broken:
        return None


def _self_start(runner):
    try:
        return runner.process_start(os.getpid()) if runner is not None else None
    except (OSError, ValueError, OverflowError):
        return None


def _holder_state(m, runner, space):
    """'alive', 'dead' or 'unknown' for a sampler lock's record: liveness() with lipok_runner's
    clock; without it, a pid that no running process has is dead and any other is unknown."""
    if not isinstance(m, dict):
        return "unknown"
    if runner is not None:
        return liveness(m, runner, space)
    pid = m.get("pid")
    if m.get("pid_space") != space or type(pid) is not int or pid <= 0:
        return "unknown"
    if pid == os.getpid():
        return "alive"
    return "unknown" if _pid_present(pid) else "dead"


def _sampler_holder(m, state):
    m = m if isinstance(m, dict) else {}
    return {"pid": m.get("pid"), "thread": m.get("thread"), "since": m.get("since"), "state": state}


def _read_lock(path):
    """(record or None, mtime or None) of a sampler lock file; a file being written reads as None."""
    try:
        mtime = path.stat().st_mtime
    except OSError:
        return None, None
    _, m = _record(path)
    return m, mtime


def _sampler_lock(path, now):
    """Take <home>/hub/sampler.lock without waiting for a holder: (token, None) when taken, or
    (None, skip) with skip a result dict: {"skip": "locked", "holder": …} while another sampler
    holds it, or {"skip": "error", …} when the file cannot be made or written (nothing is left
    behind then). A lock is taken over when its holder is proven dead (pid gone, or another start
    time in this pid space) or the file is older than SAMPLER_STALE_S. The takeover renames the
    file aside and checks it moved the file it judged (the same record and modification time);
    when another sampler replaced it in between, that file is put back without overwriting
    anything and the call skips."""
    runner = _sampler_runner()
    space = pid_space()
    token = os.urandom(8).hex()
    rec = {"pid": os.getpid(), "pid_start": _self_start(runner), "pid_space": space,
           "thread": threading.current_thread().name, "since": _iso(now), "token": token}
    data = (json.dumps(rec) + "\n").encode("utf-8")
    err = lambda e: (None, {"skip": "error", "error": f"cannot write {path}: {e}"})
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
    except OSError as e:
        return err(e)
    tries, attempt, takeovers = 4, 0, 0
    while attempt < tries:
        attempt += 1
        try:
            fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
        except FileExistsError:
            pass
        except PermissionError as e:
            # Windows, while another sampler deletes the file: try again a moment later. With no
            # file there the folder refuses it: an error, not a holder.
            if not path.exists():
                if attempt == tries:
                    return err(e)
                time.sleep(0.02)
                continue
        except OSError as e:
            return err(e)
        else:
            try:
                try:
                    done = os.write(fd, data)
                finally:
                    os.close(fd)
                if done != len(data):
                    raise OSError(f"short write: {done} of {len(data)} bytes")
            except OSError as e:
                _unlink_quiet(path)   # never leave a lock nobody holds
                return err(e)
            return token, None
        m, mtime = _read_lock(path)
        if mtime is None:   # gone meanwhile: try again
            continue
        state = _holder_state(m, runner, space) if m is not None else "unknown"
        stale = time.time() - mtime > SAMPLER_STALE_S
        if state != "dead" and not stale:
            return None, {"skip": "locked", "holder": _sampler_holder(m, state)}
        aside = path.with_name(f"{path.name}.{os.getpid()}.{token}.old")
        try:
            os.rename(path, aside)
        except FileNotFoundError:
            continue        # another sampler took it over first: try again
        except PermissionError:
            time.sleep(0.02)   # Windows: another sampler has it open for a moment
            continue
        except OSError as e:
            return err(e)
        moved, moved_at = _read_lock(aside)
        if (moved, moved_at) != (m, mtime):
            # Between the judging and the rename another sampler took it over: put its file back
            # (the file itself, so a write still under way lands in it), never over a newer one.
            try:
                if sys.platform == "win32":
                    os.rename(aside, path)   # fails when the path exists again
                else:
                    os.link(aside, path)     # likewise; the aside name goes below
            except OSError:
                pass
            _unlink_quiet(aside)
            holder = _holder_state(moved, runner, space) if moved is not None else "unknown"
            return None, {"skip": "locked",
                          "holder": _sampler_holder(moved, "unknown" if holder == "dead" else holder)}
        _unlink_quiet(aside)
        if takeovers < tries:   # the lock is free now: creating it does not spend an attempt
            takeovers += 1
            attempt -= 1
    m, mtime = _read_lock(path)
    if mtime is None:
        return err("the lock file kept changing")
    state = _holder_state(m, runner, space) if m is not None else "unknown"
    return None, {"skip": "locked", "holder": _sampler_holder(m, "unknown" if state == "dead" else state)}


def _unlink_quiet(path):
    try:
        _unlink(path)
    except OSError:
        pass


def _sampler_unlock(path, token):
    """Remove the sampler lock only while it still holds `token`: a holder that was taken over
    never removes its successor's lock. The read and the removal are two steps: a successor that
    takes the lock over between them (only once it is SAMPLER_STALE_S old) loses it."""
    m, _ = _read_lock(path)
    if isinstance(m, dict) and m.get("token") == token:
        _unlink_quiet(path)


def last_sample_t(home, now=None):
    """The t (epoch seconds) of the newest sample written under <home>/hub/samples: the largest t
    among the last SAMPLE_TAIL bytes of the newest day file dated on or before the UTC date of
    `now` (time.time() when None), and of the one before it when that has none (a new day).
    A tail with no readable line is read again up to SERIES_LINE_MAX bytes. None when there is
    no such sample or the files cannot be read: reads never raise."""
    folder = pathlib.Path(home) / "hub" / "samples"
    today = datetime.fromtimestamp(time.time() if now is None else now, timezone.utc).date()
    try:
        days = sorted(((d, e.name) for e in os.scandir(folder)
                       for d in [_sample_day(e.name)] if d is not None and d <= today), reverse=True)
    except OSError:
        return None
    for _, name in days[:2]:
        try:
            with open(folder / name, "rb") as f:
                size = f.seek(0, 2)
                for tail in (SAMPLE_TAIL, SERIES_LINE_MAX):
                    start = max(0, size - tail)
                    f.seek(start)
                    lines = f.read(size - start).split(b"\n")
                    if start > 0:
                        lines = lines[1:]   # the first piece is the end of a line cut at `start`
                    ts = [t for t in map(_line_t, lines) if t is not None]
                    if ts:
                        return max(ts)
                    if start == 0:
                        break
        except OSError:
            continue
    return None


def sample_once(home, min_interval_s=SAMPLE_MIN_INTERVAL_S, processes=False, gpu=False,
                categories=True, interval=SAMPLE_INTERVAL):
    """Take one machine sample and append it to <home>/hub/samples, unless another sampler is at
    it or one was written less than `min_interval_s` seconds ago: the in-process entry point for
    callers that load lipok_hub.py by path (the watcher, the dashboard) and for `hub sample`.
    Starts no process and is safe from any thread. Never waits: the machine-wide sampler lock
    (<home>/hub/sampler.lock) is taken or the call skips; the floor is checked under the lock,
    against the newest written sample's t (last_sample_t). The sample is take_sample(processes,
    gpu, interval, categories, home), written by append_line, then prune_samples. A plain
    JSON-serialisable dict:
      {"written": True, "path": <day file>, "record": <the record>, "notes": [...]}
      {"written": False, "skip": "locked", "holder": {"pid", "thread", "since", "state"}}
      {"written": False, "skip": "rate", "last_t": <ISO>, "age_s": <s>, "min_interval_s": <s>}
      {"written": False, "skip": "error", "error": "cannot write <path>: <reason>"}
    `notes` are retention problems (a bad LIPOK_HUB_SAMPLE_DAYS, a file prune could not delete).
    A bad min_interval_s (not a finite number >= 0) is a ValueError; the files never raise."""
    import math
    if (isinstance(min_interval_s, bool) or not isinstance(min_interval_s, (int, float))
            or not math.isfinite(min_interval_s) or min_interval_s < 0):
        raise ValueError(f"min_interval_s must be a finite number of seconds >= 0, not {min_interval_s!r}")
    home = pathlib.Path(home)
    lock = home / "hub" / SAMPLER_LOCK
    token, skip = _sampler_lock(lock, time.time())
    if token is None:
        return {"written": False, **skip}
    try:
        if min_interval_s > 0:
            now = time.time()
            last = last_sample_t(home, now)
            if last is not None and 0 <= now - last < min_interval_s:
                return {"written": False, "skip": "rate", "last_t": _iso(last),
                        "age_s": round(now - last, 3), "min_interval_s": min_interval_s}
        try:
            rec = take_sample(processes=processes, gpu=gpu, interval=interval,
                              categories=categories, home=home)
        except OSError as e:
            return {"written": False, "skip": "error", "error": f"cannot sample: {type(e).__name__}: {e}"}
        # ASCII escapes: a process name may hold an unpaired UTF-16 surrogate, which UTF-8 cannot carry.
        line = json.dumps(rec)
        path = home / "hub" / "samples" / f"{rec['t'][:10]}.jsonl"
        # Still ours? A sampler that lost the lock while sampling (a takeover of a lock thought
        # stale, or a put-back that failed) writes nothing: the holder now samples for the period.
        held, _ = _read_lock(lock)
        if not isinstance(held, dict) or held.get("token") != token:
            return {"written": False, "skip": "locked", "holder": _sampler_holder(held, "unknown")}
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            append_line(path, line)
        except OSError as e:
            return {"written": False, "skip": "error", "error": f"cannot write {path}: {e}"}
        # Retention, after the write: a failed prune never loses the sample.
        days, problem = sample_days()
        pruned = prune_samples(home, days, now=_epoch(rec["t"]))
        return {"written": True, "path": str(path), "record": rec,
                "notes": ([problem] if problem else []) + pruned["errors"]}
    finally:
        _sampler_unlock(lock, token)


# --- command lines: MCP server launches, daemons, emulators -------------------------------------

SHELLS = {"sh", "bash", "dash", "zsh", "ksh", "fish", "tcsh", "csh", "cmd", "powershell", "pwsh",
          "nu"}
RUNNERS = {"npx", "pnpx", "bunx", "uvx"}                        # run a package: `npx <pkg> ...`
SUB_RUNNERS = {"npm": ("exec", "x"), "pnpm": ("dlx",), "yarn": ("dlx",), "bun": ("x",),
               "pipx": ("run",)}                               # `npm exec <pkg> ...`, ...
CONTAINER_CLIENTS = {"docker", "podman"}
RUNTIMES = {"java", "javaw", "node", "bun", "deno"}            # hosts of build daemons and watchers
WATCH_WORDS = {"--watch", "--watchall", "watch"}
SECRET_WORD = re.compile(r"(?i)token|secret|pass|key|auth|cred")
CONTAINER_SHIMS = re.compile(r"^(?:containerd-shim.*|conmon)$")   # parents of a container's processes
AUTH_WORD = re.compile(r"(?i)^(authorization:?|bearer|basic)(\s+\S.*)?$")
AUTH_IN_URL = re.compile(r"([A-Za-z][\w+.-]*://)[^/@\s]+@")
HEADER_OPTS = {"--header", "-H"}
SCRIPT_HOSTS = re.compile(r"^(?:node|nodejs|bun|deno|python[\d.]*)$")   # run a runner's script
DAEMON_CLASS = re.compile(r"(?:^|\.)[A-Za-z_$][\w$]*Daemon$")  # a main class: ...GradleDaemon
EMULATOR = re.compile(r"^(?:qemu-system|emulator)")
CONTAINER_SKEW_S = 30   # a container is created up to this long before its client's start (clocks)
WS_MB, COMMIT_MB = 512, 1024   # `hub status --unmanaged` thresholds, MB
NO_JOB_NOTE = "ledger: no hub job running: every process counts as unmanaged"
# docker run options that take no value (every other option takes one)
_RUN_BOOL_LONG = {"--interactive", "--tty", "--detach", "--rm", "--init", "--privileged",
                  "--publish-all", "--read-only", "--no-healthcheck", "--oom-kill-disable",
                  "--quiet", "--help", "--sig-proxy", "--disable-content-trust",
                  "--use-api-socket",
                  # podman's own
                  "--replace", "--rmi", "--env-host", "--no-hosts", "--read-only-tmpfs",
                  "--tls-verify", "--http-proxy"}
_RUN_BOOL_SHORT = set("itdPq")


def prog(path):
    """A program's bare name: the last path part, lower-case, without .exe/.cmd/.bat/.com/.ps1."""
    base = re.split(r"[\\/]", path or "")[-1].lower()
    stem, dot, ext = base.rpartition(".")
    return stem if dot and ext in ("exe", "cmd", "bat", "com", "ps1") else base


def split_cmdline(cmd, caret=False, single=False):
    """Words of a command line: whitespace separates outside double quotes, quotes are removed.
    caret=True reads cmd.exe's `^` escape (the next character is literal, a space or a quote too);
    a word that is then wrapped in literal quotes loses them. single=True also reads single quotes,
    as a POSIX shell script does (inside them a double quote is literal, and the reverse)."""
    out, cur, quoted, have, i = [], [], None, False, 0
    while i < len(cmd):
        ch = cmd[i]
        if caret and ch == "^" and i + 1 < len(cmd):
            cur.append(cmd[i + 1])
            have, i = True, i + 2
            continue
        if (ch == '"' or (single and ch == "'")) and quoted in (None, ch):
            quoted, have = (None if quoted else ch), True
        elif ch.isspace() and not quoted:
            if have:
                out.append("".join(cur))
                cur, have = [], False
        else:
            cur.append(ch)
            have = True
        i += 1
    if single and quoted:   # an apostrophe in a word whose quotes are already gone: not a quote
        return split_cmdline(cmd, caret)
    if have:
        out.append("".join(cur))
    if caret:
        out = [w[1:-1] if len(w) >= 2 and w[0] == w[-1] == '"' else w for w in out]
    return out


def unwrap(cmd):
    """The words of the command a shell wrapper runs: `cmd /c "..."` and `sh -c "..."` (any
    sh-like shell) are opened, up to three deep; anything else is split as it is."""
    raw, words = cmd, split_cmdline(cmd)
    for _ in range(3):
        if not words:
            return words
        p = prog(words[0])
        if p == "cmd":
            m = re.search(r"(?is)\s/[ck]\s+(.*)$", raw)
            if not m:
                return words
            raw = m.group(1).strip()
            if len(raw) >= 2 and raw[0] == raw[-1] == '"':   # cmd /s: the outer quotes go
                raw = raw[1:-1]
            words = split_cmdline(raw, caret=True)
        elif p in SHELLS and p not in ("powershell", "pwsh", "nu"):
            at = next((i for i, w in enumerate(words[1:], 1)
                       if re.fullmatch(r"-[a-z]*c[a-z]*", w)), None)
            if at is None:
                return words
            raw = " ".join(words[at + 1:])
            words = split_cmdline(raw, single=True)
            if words[:1] == ["exec"]:
                words = words[1:]
        else:
            return words
    return words


def redact(words):
    """Words with secrets replaced by ***: the value of a secret-looking option (--token x,
    --api-key=x) or NAME=value pair, unless the next word is itself an option; after a --header /
    -H option (also --header=..., -HName:...) its first word and every further word up to the
    next option or URL (Linux shows `--header "X-Key: a b"` as several words); what follows an
    `Authorization:` / `Bearer` / `Basic` word; and the user and password of a URL
    (scheme://user:pass@host)."""
    # hide: None; "one" (a flag's value, unless the next word is an option); "value" (the word
    # after Authorization: / Bearer / Basic, always); "first" + "header" (a header's words)
    out, hide = [], None
    for w in words:
        w = AUTH_IN_URL.sub(r"\1***@", w)
        scheme = AUTH_WORD.match(w)
        if hide == "first" or (hide == "header" and not w.startswith("-") and "://" not in w):
            out.append("***")   # a header's first word, and the word after `Name:`, go even
            hide = "first" if w.endswith(":") else "header"   # when they start with `-`
            continue
        if hide == "header":
            hide = None
        if hide == "one" and w.startswith("-") and len(w) > 1:
            hide = None   # a flag (--no-auth) had no value: this word is an option
        if hide in ("one", "value"):
            out.append("***")
            hide = "value" if scheme and not scheme.group(2) else None   # `Authorization:` `Bearer` `abc`
            continue
        key, eq, _ = w.partition("=")
        if scheme:
            out.append(scheme.group(1) + " ***" if scheme.group(2) else w)
            hide = None if scheme.group(2) else "value"
        elif eq and (SECRET_WORD.search(key) or key in HEADER_OPTS):
            out.append(key + "=***")
            hide = ("first" if w.endswith(":") else "header") if key in HEADER_OPTS else None
        elif w.startswith("-H") and len(w) > 2:   # -HName:value
            out.append("-H***")
            hide = "first" if w.endswith(":") else "header"
        else:
            out.append(w)
            if w in HEADER_OPTS:
                hide = "first"
            elif w.startswith("-") and not eq and SECRET_WORD.search(w):
                hide = "one"
    return out


def _option_word(word):
    """True for a word that starts an option; a negative number (`--memory-swap -1`) is a value."""
    return word.startswith("-") and not re.match(r"-\d", word)


def _container_run(opts):
    """(interactive, detached, name, image, args) from the words after `docker run`."""
    inter = det = False
    name = None
    i = 0
    while i < len(opts):
        a = opts[i]
        if a == "--":
            i += 1
            break
        if a.startswith("--"):
            key, eq, val = a.partition("=")
            if key in _RUN_BOOL_LONG:
                on = val.lower() not in ("false", "0") if eq else True
                inter = on if key == "--interactive" else inter
                det = on if key == "--detach" else det
            else:
                if not eq:   # an option this list misses must not eat the next option (-i)
                    val = opts[i + 1] if i + 1 < len(opts) else None
                    if val is not None and _option_word(val):
                        val = None
                    else:
                        i += 1
                if key == "--name":
                    name = val
            i += 1
            continue
        if a.startswith("-") and len(a) > 1:
            for j, c in enumerate(a[1:], 1):
                if c in _RUN_BOOL_SHORT:
                    inter = inter or c == "i"
                    det = det or c == "d"
                    continue
                if not a[j + 1:]:   # the value is the next word
                    i += 1
                break
            i += 1
            continue
        break
    image = opts[i] if i < len(opts) else None
    return inter, det, name, image, opts[i + 1:]


def mcp_launch(cmdline):
    """What a command line launches, if it is a stdio MCP server launch, else None:
    {"kind", "command", "image", "name"}. The rule (no client or server is named):
      runner     a package runner (npx, pnpx, bunx, uvx, npm exec|x, pnpm dlx, yarn dlx, bun x,
                 pipx run, uv tool run, and `uv tool uvx`, which uvx execs into) runs a package;
      container  `docker|podman [container] run` with -i and without -d: a container on stdin;
      stdio      any other command with a `--stdio` argument.
    A shell wrapper (`cmd /c`, `sh -c`) is opened first. `command` is the normalised server
    command: the program's bare name and its arguments, -y/--yes dropped; for a container,
    `<client> run <image> <args>` without the run options (they carry mounts and environment);
    secret-looking values are ***."""
    if not cmdline:
        return None
    words = unwrap(cmdline)
    if not words:
        return None
    if SCRIPT_HOSTS.match(prog(words[0])):
        # A runner is often a script: the OS shows `node /usr/bin/npx ...`, `node .../npx-cli.js
        # ...` or `python3 /usr/bin/pipx run ...`. The script's name is then the program.
        at = next((i for i, w in enumerate(words[1:], 1) if not w.startswith("-")), None)
        if at is not None:
            script = re.sub(r"(?:-cli)?\.(?:js|mjs|cjs|py)$", "", prog(words[at]))
            if script in RUNNERS or script in SUB_RUNNERS or script == "uv":
                words = [script] + words[at + 1:]
    p, args = prog(words[0]), words[1:]
    head = None
    if p in RUNNERS:
        head = [p]
    elif p in SUB_RUNNERS and args[:1] and args[0] in SUB_RUNNERS[p]:
        head, args = [p, args[0]], args[1:]
    elif p == "uv" and args[:2] == ["tool", "run"]:
        head, args = ["uv", "tool", "run"], args[2:]
    elif p == "uv" and args[:2] == ["tool", "uvx"]:   # what uvx execs into on POSIX
        head, args = ["uvx"], args[2:]
    if head is not None:
        rest = [a for a in args if a not in ("-y", "--yes")]
        return {"kind": "runner", "command": " ".join(head + redact(rest)), "image": None, "name": None}
    if p in CONTAINER_CLIENTS:
        sub = args[2:] if args[:2] == ["container", "run"] else (args[1:] if args[:1] == ["run"] else None)
        if sub is not None:
            inter, det, name, image, rest = _container_run(sub)
            if inter and not det and image:
                return {"kind": "container", "command": " ".join([p, "run", image] + redact(rest)),
                        "image": image, "name": name}
        return None
    if "--stdio" in args:
        return {"kind": "stdio", "command": " ".join([p] + redact(args)), "image": None, "name": None}
    return None


# --- the process tree ---------------------------------------------------------------------------

class Tree:
    """Parent links of a process table, guarded against PID reuse: a row is the child of its ppid
    only when that process exists and did not start after it. A parent whose start is unknown
    (another account's process) is not trusted for a child whose start is known: that pid may have
    been reused. Two unknown starts keep the link."""

    def __init__(self, table):
        self.rows = {r["pid"]: r for r in table}
        self.children = {}
        for r in table:
            if self.parent(r) is not None:
                self.children.setdefault(r["ppid"], []).append(r)

    def parent(self, row):
        p = self.rows.get(row.get("ppid"))
        if p is None or p is row or p["pid"] == row["pid"]:
            return None
        if row.get("start") and (not p.get("start") or p["start"] > row["start"]):
            return None   # a reused pid: that process started after this one
        return p

    def ancestors(self, row, limit=64):
        out, seen = [], {row["pid"]}
        p = self.parent(row)
        while p is not None and p["pid"] not in seen and len(out) < limit:
            out.append(p)
            seen.add(p["pid"])
            p = self.parent(p)
        return out

    def subtree(self, row):
        out, todo, seen = [], [row], set()
        while todo:
            r = todo.pop()
            if r["pid"] in seen:
                continue
            seen.add(r["pid"])
            out.append(r)
            todo.extend(self.children.get(r["pid"], []))
        return out


def _sum(rows, key):
    vals = [r[key] for r in rows if r.get(key) is not None]
    return sum(vals) if vals else None


def _epoch(text):
    """Seconds since 1970 of an ISO UTC time (fractions and zone suffix ignored), or None."""
    try:
        return datetime.strptime(text[:19], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=timezone.utc).timestamp()
    except (TypeError, ValueError):
        return None


def docker_containers(timeout=20):
    """(running containers, None) or (None, the reason docker cannot be read). Read-only: only
    `docker ps -q --no-trunc` and `docker inspect <ids>`. Each container: id, name, image (as
    given to run), created, stdin (attached stdin, kept open, no TTY: how `docker run -i` starts
    one)."""
    import shutil
    import subprocess
    exe = shutil.which("docker")
    if not exe:
        return None, "docker: not available (not on PATH)"

    def run(*args):
        return subprocess.run([exe, *args], capture_output=True, text=True, encoding="utf-8",
                              errors="replace", timeout=timeout, stdin=subprocess.DEVNULL)
    try:
        ps = run("ps", "-q", "--no-trunc")
        if ps.returncode != 0:
            why = (ps.stderr.strip().splitlines() or [f"exit {ps.returncode}"])[0]
            return None, f"docker: not available (docker ps: {why})"
        ids = ps.stdout.split()
        if not ids:
            return [], None
        # A container that ends between ps and inspect makes inspect exit 1 with the others on stdout.
        ins = run("inspect", *ids)
        try:
            data = json.loads(ins.stdout or "null")
        except ValueError:
            data = None
        if not isinstance(data, list):
            why = (ins.stderr.strip().splitlines() or [f"exit {ins.returncode}"])[0]
            return None, f"docker: not available (docker inspect: {why})"
    except (OSError, subprocess.SubprocessError) as e:
        return None, f"docker: not available ({type(e).__name__}: {e})"
    out = []
    for c in data:
        if not isinstance(c, dict):
            continue
        cfg = c.get("Config") or {}
        out.append({"id": str(c.get("Id", "")), "name": str(c.get("Name") or "").lstrip("/"),
                    "image": cfg.get("Image"), "created": c.get("Created"),
                    "stdin": bool(cfg.get("AttachStdin") and cfg.get("OpenStdin") and not cfg.get("Tty"))})
    return out, None


def match_containers(clients, containers):
    """{container id: client pid}. clients: [(row, launch)] of container launches. A container is
    its client's when the client names it (--name); otherwise the stdin containers of one image
    are matched one to one, newest first, each to the newest unmatched client of that image that
    started no later than CONTAINER_SKEW_S after the container was created."""
    out, used = {}, set()
    for row, launch in clients:
        for c in containers:
            if launch["name"] and c["name"] == launch["name"] and c["id"] not in out:
                out[c["id"]] = row["pid"]
                used.add(row["pid"])
    rest = sorted((c for c in containers if c["stdin"] and c["id"] not in out),
                  key=lambda c: _epoch(c["created"]) or 0, reverse=True)
    for c in rest:
        made = _epoch(c["created"])
        if made is None:
            continue
        best = None
        for row, launch in clients:
            began = _epoch(row.get("start"))
            if (row["pid"] in used or launch["image"] != c["image"] or began is None
                    or began > made + CONTAINER_SKEW_S):
                continue
            if best is None or began > _epoch(best.get("start")):
                best = row
        if best is not None:
            out[c["id"]] = best["pid"]
            used.add(best["pid"])
    return out


def _launches(table, tree):
    """[(row, launch)] of the outermost MCP server launches: a launch whose ancestors, up to the
    first process that is neither a launch nor a shell, include another launch belongs to that
    one (the package runner's own children). A process that is neither stops the walk: an agent
    that was itself started through a runner keeps its own servers."""
    found = {r["pid"]: (r, mcp_launch(r.get("cmdline"))) for r in table}
    found = {pid: v for pid, v in found.items() if v[1] is not None}

    def nested(row):
        for a in tree.ancestors(row):
            if a["pid"] in found:
                return True
            if prog(a.get("name")) not in SHELLS:
                return False
        return False
    def in_container(row):   # native Linux docker/podman: the container's own processes
        return any(CONTAINER_SHIMS.match(prog(a.get("name"))) for a in tree.ancestors(row))
    return [v for v in found.values() if not nested(v[0]) and not in_container(v[0])]


def mcp_report(table, containers, docker_reason=None):
    """The `hub mcp` record from a process table and docker_containers()' result."""
    tree = Tree(table)
    launches = _launches(table, tree)
    clients = [(r, l) for r, l in launches if l["kind"] == "container"]
    owner = match_containers(clients, containers) if containers is not None else {}
    by_client = {pid: cid for cid, pid in owner.items()}
    cinfo = {c["id"]: c for c in containers or []}
    sessions = {}
    for row, launch in launches:
        parent = tree.parent(row)
        if parent is None or prog(parent.get("name")) in SHELLS:
            continue   # started from a shell, or its client is gone: not a session's server
        rows = tree.subtree(row)
        cid = by_client.get(row["pid"])
        server = {"pid": row["pid"], "kind": launch["kind"], "command": launch["command"],
                  "start": row.get("start"), "processes": len(rows),
                  "ws": _sum(rows, "ws"), "commit": _sum(rows, "commit"),
                  "container": ({"id": cid, "name": cinfo[cid]["name"], "image": cinfo[cid]["image"]}
                                if cid else None)}
        s = sessions.setdefault(parent["pid"], {
            "pid": parent["pid"], "name": parent.get("name"), "start": parent.get("start"),
            "ws": parent.get("ws"), "commit": parent.get("commit"), "servers": []})
        s["servers"].append(server)
    groups = {}
    for s in sessions.values():
        s["servers"].sort(key=lambda v: v["pid"])
        for v in s["servers"]:
            groups.setdefault(v["command"], []).append((s["pid"], v))
    dups = []
    for command, members in groups.items():
        if len({pid for pid, _ in members}) < 2:   # one session's own copies are not duplicates
            continue
        servers = [v for _, v in members]
        dups.append({"command": command, "count": len(members),
                     "sessions": sorted({pid for pid, _ in members}),
                     "servers": sorted(v["pid"] for v in servers),
                     "ws": _sum(servers, "ws"), "commit": _sum(servers, "commit")})
    dups.sort(key=lambda d: (-d["count"], d["command"]))
    orphans = None
    if containers is not None:
        orphans = [{"id": c["id"], "name": c["name"], "image": c["image"], "created": c["created"]}
                   for c in containers if c["stdin"] and c["id"] not in owner]
    return {"t": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "sessions": sorted(sessions.values(), key=lambda s: s["pid"]),
            "duplicates": dups,
            "docker": {"available": True} if containers is not None else _off(docker_reason),
            "orphans": orphans}


def _mb(n):
    return "?" if n is None else f"{n / 1024 ** 2:.0f} MB"


def _mcp_lines(rec):
    lines = []
    for s in rec["sessions"]:
        lines.append(f"session {s['pid']} {s['name'] or '?'}  ws {_mb(s['ws'])}, commit {_mb(s['commit'])}")
        for v in s["servers"]:
            c = v["container"]
            where = f"  container {c['id'][:12]} {c['name']}" if c else ""
            lines.append(f"  {v['pid']:>7} {v['command']}  [{v['processes']} proc, ws {_mb(v['ws'])},"
                         f" commit {_mb(v['commit'])}]{where}")
    if rec["duplicates"]:
        lines.append("duplicates (one server command under several sessions):")
        for d in rec["duplicates"]:
            lines.append(f"  {d['count']}x {d['command']}  ws {_mb(d['ws'])}, commit {_mb(d['commit'])}")
    if rec["orphans"] is None:
        lines.append(rec["docker"]["reason"])
    else:
        for o in rec["orphans"]:
            lines.append(f"orphan container {o['id'][:12]} {o['name']} {o['image']} created"
                         f" {(o['created'] or '?')[:19]}: no live client process")
    n = sum(len(s["servers"]) for s in rec["sessions"])
    orph = "?" if rec["orphans"] is None else len(rec["orphans"])
    lines.append(f"MCP sessions={len(rec['sessions'])} servers={n} duplicates={len(rec['duplicates'])}"
                 f" orphans={orph}")
    return lines


def _table():
    try:
        return process_table()
    except (OSError, RuntimeError, ValueError, IndexError) as e:
        raise Broken(f"ERROR cannot read the process table: {type(e).__name__}: {e}")


def help_text(command):
    """The module docstring's paragraph for `command` (the rule it applies), for --help."""
    m = re.search(rf"(?ms)^{re.escape(command)}: .*?(?=\n\n\S)", __doc__)
    return m.group(0) if m else command


def cmd_mcp(args):
    if args in (["--help"], ["-h"]):
        print(help_text("mcp"))
        return 0
    as_json = False
    for a in args:
        if a != "--json":
            raise Usage(f"hub mcp [--json]: unknown argument {a}")
        as_json = True
    table = _table()
    containers, why = docker_containers()
    rec = mcp_report(table, containers, why)
    print(json.dumps(rec) if as_json else "\n".join(_mcp_lines(rec)))
    return 0


def orphan_kind(row):
    """("daemon" | "watcher" | "emulator", the word that matched) or None. The rule:
      daemon    a runtime (java, javaw, node, bun, deno) whose command line has a main class
                ending in `Daemon` (GradleDaemon, KotlinCompileDaemon) or a `--daemon` argument;
      watcher   such a runtime with a `--watch`, `--watch=...`, `--watchAll` or `watch` argument;
      emulator  a process named qemu-system* or emulator*."""
    name = prog(row.get("name"))
    if EMULATOR.match(name):
        return "emulator", name
    if name not in RUNTIMES or not row.get("cmdline"):
        return None
    words = split_cmdline(row["cmdline"])
    for w in words[1:]:
        if w == "--daemon" or DAEMON_CLASS.search(w):
            return "daemon", w
    for w in words[1:]:
        if w.lower() in WATCH_WORDS or w.lower().startswith("--watch="):
            return "watcher", w
    return None


def ledger_view(home, now, runner=None, space=None):
    """`hub status`'s view of <home>/hub/ledger and hub/queue: {running, reservations, queue}.
    A running job carries owner_state and root_state (liveness of hub run and of the job's root,
    'unknown' without `runner`) and the pids proven alive; a reservation its heartbeat age and
    whether it is stale; the queue is in line order. Report only."""
    hub = home / "hub"
    view = {"running": [], "reservations": [], "queue": []}
    for p in sorted((hub / "ledger").glob("*.json")):
        _, m = _record(p)
        if m is None:
            view["running"].append({"job": p.name[:-5], "unreadable": True})
            continue
        e = {k: m.get(k) for k in ("job", "repo", "job_name", "class", "vector", "started",
                                   "heartbeat", "locks", "priority")}
        e["heartbeat_age_s"] = _age(m.get("heartbeat"), now)
        if is_reservation(m):
            e["holder"] = m.get("holder")
            e["stale"] = _stale(m.get("heartbeat"), now,
                                _env_seconds("LIPOK_HUB_REAP_STALE_S", REAP_STALE_S))
            view["reservations"].append(e)
            continue
        owner = m.get("owner") if isinstance(m.get("owner"), dict) else {}
        space_of = m.get("pid_space", space)   # a record-only entry names none: this machine's
        e["admitted"] = m.get("admitted") is True
        e["pid"], e["alive_pids"] = m.get("pid"), []
        for key, pid, start in (("owner_state", owner.get("pid"), owner.get("pid_start")),
                                ("root_state", m.get("pid"), m.get("pid_start"))):
            st = "unknown" if runner is None or pid is None else liveness(
                {"pid": pid, "pid_start": start, "pid_space": space_of}, runner, space)
            e[key] = st if pid is not None else None
            if st == "alive":
                e["alive_pids"].append(pid)
        view["running"].append(e)
    waiters = []
    for p in sorted((hub / "queue").glob("*.json")):
        _, q = _record(p)
        if q is None:
            continue
        waiters.append({k: q.get(k) for k in ("job", "repo", "job_name", "class", "priority",
                                              "enqueued", "reason", "reservation")})
    ranks = _priorities(home)
    view["queue"] = sorted(waiters, key=lambda q: queue_key(q, ranks))
    for q in view["queue"]:
        q["waited_s"] = _age(q.get("enqueued"), now)
    return view


def _priorities(home):
    """machine.json's priorities as far as they read, else the default; for ordering a view."""
    _, m = _record(home / "hub" / "machine.json")
    pr = (m or {}).get("priorities")
    return pr if isinstance(pr, list) and all(isinstance(x, str) for x in pr) else ["default"]


def managed_pids(table, view):
    """The pids in the trees of the running jobs' owners and roots that are proven alive."""
    tree = Tree(table)
    rows = {r["pid"]: r for r in table}
    out = set()
    for e in view["running"]:
        for pid in e.get("alive_pids") or []:
            if pid in rows:
                out.update(r["pid"] for r in tree.subtree(rows[pid]))
    return out


# --- the categories block of a sample -------------------------------------------------------------

# The block's categories, in the order its keys are written. A process lands in exactly one: the
# first rule of category_of() that matches it.
CATEGORIES = ("claude-code", "claude-desktop", "java-gradle", "docker", "wsl", "lipok-watchers",
              "lipok-dashboard", "lipok-hub", "hub-builds", "other")
LIPOK_OVERHEAD = ("lipok-watchers", "lipok-dashboard", "lipok-hub")   # summed as the block's "lipok"
LIPOK_WATCHERS = {"lipok_watch.py", "wait-pr.sh", "watch-session.sh"}
DOCKER_PROCESS = re.compile(r"^(?:docker|dockerd|docker-proxy|docker-init|containerd|containerd-shim.*"
                            r"|com\.docker\..+|docker desktop|vpnkit.*)$")
WSL_PROCESS = re.compile(r"^(?:vmmem.*|wsl|wslhost|wslservice|wslrelay)$")
CLAUDE_PACKAGE = re.compile(r"(?i)[\\/]@anthropic-ai[\\/]claude-code[\\/]")
# The Claude desktop app's folders: its MSIX install (WindowsApps\Claude_*) and package data
# (Packages\Claude_*, where its Chrome native host lives), its Squirrel install (AnthropicClaude),
# Claude.app on macOS, and a Linux build's claude-desktop or claude-desktop-bin folder. The Claude
# Code CLI the app downloads sits in a claude-code folder (CLAUDE_CLI): that one stays claude-code.
CLAUDE_DESKTOP = re.compile(r"(?i)[\\/](?:(?:WindowsApps|Packages)[\\/]Claude_[^\\/]*|AnthropicClaude"
                            r"|Claude\.app|claude-desktop(?:-bin)?)[\\/]")
# The --type= of an Electron helper process (the desktop app's own claude.exe helpers).
ELECTRON_HELPER = re.compile(r"--type=(?:renderer|utility|gpu-process|zygote|crashpad-handler|broker)$")
CLAUDE_CLI = re.compile(r"(?i)[\\/]claude-code[\\/]")
# Options that take the next word as their value: a shell's, and python's and node's (whose -O
# is a plain flag, so it is never theirs).
SHELL_VALUE_OPTIONS = {"-o", "-O"}
VALUE_OPTIONS = {"-X", "-W", "-r", "--require", "--import", "--loader"}
SIZE_KEYS = ("ws", "private_ws", "commit")


def _base(word):
    return re.split(r"[\\/]", word)[-1].lower()


def _script_words(cmdline):
    """The words of a command line from its script on: after an interpreter (a shell, node, bun,
    deno, python, py) its options are skipped (with the value of one in SHELL_VALUE_OPTIONS for a shell,
    VALUE_OPTIONS for the rest); any other
    program is its own script."""
    words = split_cmdline(cmdline or "")
    if not words:
        return []
    head = prog(words[0])
    if head in SHELLS or head in ("py", "pythonw") or SCRIPT_HOSTS.match(head):
        takes = SHELL_VALUE_OPTIONS if head in SHELLS else VALUE_OPTIONS
        rest = words[1:]
        while rest and rest[0].startswith("-"):
            rest = rest[2:] if rest[0] in takes else rest[1:]
        return rest
    return words


def category_of(row, self_pid=None, managed=(), in_container=False):
    """The category of one process_table() row. The rules, the first that matches:
      hub-builds       the row's pid is in `managed` (managed_pids: the tree of a running hub job)
      docker           in_container: the row runs under a container shim (containerd-shim*, conmon)
      lipok-dashboard  its script is lipok_dashboard.py, or `lipok_hub.py dashboard`, or
                       `lipok.py hub dashboard`
      lipok-watchers   its script is lipok_watch.py, wait-pr.sh or watch-session.sh
      lipok-hub        its script is lipok_hub.py or `lipok.py hub`, or its pid is `self_pid` (the
                       process taking the sample, when no rule above took it)
      claude-desktop   the Claude desktop app: a program (the command line's first word, never a
                       shell's -c text) in CLAUDE_DESKTOP's folders and not in a claude-code folder,
                       an electron whose command line names such a folder (a Linux build), or a
                       program named claude with an Electron helper's --type= (ELECTRON_HELPER)
      claude-code      the Claude Code CLI: any other program named claude, or node/bun/deno
                       running the @anthropic-ai/claude-code package or a script named claude
      java-gradle      java or javaw: every JVM (Gradle and Kotlin compile daemons, Gradle clients,
                       any other JVM a build starts)
      docker           dockerd, containerd, containerd-shim*, docker, docker-proxy, docker-init,
                       com.docker.*, Docker Desktop, vpnkit*
      wsl              vmmem* (the WSL 2 VM's memory, Docker Desktop's included under its WSL 2
                       backend), wsl, wslhost, wslservice, wslrelay
      other            anything else.
    The script of a command line is its first word, or after an interpreter (a shell, node, bun,
    deno, python, py) the first word that is not an option. Names compare as prog() gives them."""
    if row["pid"] in managed:
        return "hub-builds"
    if in_container:
        return "docker"
    words = _script_words(row.get("cmdline"))
    script, after = (_base(words[0]), [w.lower() for w in words[1:3]]) if words else ("", [])
    if script == "lipok_dashboard.py" or (script == "lipok_hub.py" and after[:1] == ["dashboard"]) \
            or (script == "lipok.py" and after == ["hub", "dashboard"]):
        return "lipok-dashboard"
    if script in LIPOK_WATCHERS:
        return "lipok-watchers"
    if script == "lipok_hub.py" or (script == "lipok.py" and after[:1] == ["hub"]) \
            or (self_pid is not None and row["pid"] == self_pid):
        return "lipok-hub"
    name = prog(row.get("name"))
    argv = split_cmdline(row.get("cmdline") or "")   # the program itself, not a shell's -c text
    if argv and ((CLAUDE_DESKTOP.search(argv[0]) and not CLAUDE_CLI.search(argv[0]))
                 or (name.startswith("electron") and any(CLAUDE_DESKTOP.search(w) for w in argv))
                 or (name == "claude" and any(ELECTRON_HELPER.match(w) for w in argv[1:]))):
        return "claude-desktop"
    if name == "claude" or (name in ("node", "nodejs", "bun", "deno") and words
                            and (CLAUDE_PACKAGE.search(words[0]) or prog(words[0]) == "claude")):
        return "claude-code"
    if name in ("java", "javaw"):
        return "java-gradle"
    if DOCKER_PROCESS.match(name):
        return "docker"
    if WSL_PROCESS.match(name):
        return "wsl"
    return "other"


def categorize(table, managed=(), self_pid=None):
    """{pid: category} for every row of a process table (category_of's rules)."""
    tree = Tree(table)
    out = {}
    for r in table:
        boxed = any(CONTAINER_SHIMS.match(prog(a.get("name"))) for a in tree.ancestors(r))
        out[r["pid"]] = category_of(r, self_pid, managed, boxed)
    return out


def category_block(table, before, elapsed, managed=(), self_pid=None, notes=(), cpu_count=None):
    """The sample's categories block from a process table (`table`, read at the end of the
    interval) and the same table read `elapsed` seconds earlier (`before`; None: no CPU at all).
    Every row lands in one category; each category holds count, and ws, private_ws and commit
    summed over its rows where the OS gave the number (a key no row had is absent). cpu is the
    percent of the whole machine (cpu_count logical CPUs, os.cpu_count() when None) the
    category's processes used over the interval, from the kernel + user CPU time of each process
    present in both tables with the same pid and start; cpu_rows says how many rows it covers.
    A category with no such row has no cpu key: never 0 for a value not measured. "lipok" sums
    LIPOK_OVERHEAD's categories."""
    cats = categorize(table, managed, self_pid)
    cpu_count = cpu_count or os.cpu_count()
    prev = {r["pid"]: r for r in before or ()}
    used = {}
    for r in table:
        p = prev.get(r["pid"])
        if p is None or r.get("start") is None or p.get("start") != r["start"]:
            continue   # began or ended within the interval, or the pid was reused
        if r.get("cpu_s") is None or p.get("cpu_s") is None or r["cpu_s"] < p["cpu_s"]:
            continue
        used[r["pid"]] = r["cpu_s"] - p["cpu_s"]

    def total(rows):
        out = {"count": len(rows)}
        for k in SIZE_KEYS:
            v = _sum(rows, k)
            if v is not None:
                out[k] = v
        got = [used[r["pid"]] for r in rows if r["pid"] in used]
        if got and elapsed > 0 and cpu_count:
            out["cpu"] = round(100.0 * sum(got) / (elapsed * cpu_count), 2)
            out["cpu_rows"] = len(got)
        return out

    groups = {c: [] for c in CATEGORIES}
    for r in table:
        groups[cats[r["pid"]]].append(r)
    block = {"available": True, "count": len(table), "cpu_interval_s": round(elapsed, 3),
             "cpu_count": cpu_count}
    for c in CATEGORIES:
        block[c] = total(groups[c])
    block["lipok"] = total([r for c in LIPOK_OVERHEAD for r in groups[c]])
    if notes:
        block["notes"] = list(notes)
    return block


def _managed_now(table, home):
    """(managed_pids of the jobs <home>'s hub ledger has running, notes). The runner is loaded
    only when a job runs; a ledger that cannot be judged leaves hub-builds empty and says why."""
    try:
        now = time.time()
        view = ledger_view(home, now)
        if not view["running"]:
            return set(), []
        return managed_pids(table, ledger_view(home, now, _runner(), pid_space())), []
    except (Broken, OSError, ValueError, TypeError, KeyError) as e:   # a corrupt record: a note
        return set(), [f"hub-builds not read: {type(e).__name__}: {e}"]


def status_report(table, containers, docker_reason=None, unmanaged=False, orphans=False,
                  ws_min=WS_MB << 20, commit_min=COMMIT_MB << 20, view=None):
    """The `hub status --unmanaged/--orphans` record. A process in the tree of a running job of
    `view` (ledger_view) whose owner or root is proven alive is managed and left out."""
    tree = Tree(table)
    view = view or {"running": [], "reservations": [], "queue": []}
    managed = managed_pids(table, view)
    live = [e for e in view["running"] if e.get("alive_pids")]
    note = (f"ledger: {len(live)} hub job(s) running: processes in their trees are managed"
            if live else NO_JOB_NOTE)
    rec = {"t": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "ledger": view,
           "note": note}

    def chain(row):
        return [{"pid": a["pid"], "name": a.get("name")} for a in tree.ancestors(row, limit=8)]
    if unmanaged:
        def over(r, key, least):   # an unread number is never heavy
            return r.get(key) is not None and r[key] >= least
        heavy = [r for r in table if (over(r, "ws", ws_min) or over(r, "commit", commit_min))
                 and r["pid"] not in managed]
        heavy.sort(key=lambda r: (-(r.get("commit") or 0), -(r.get("ws") or 0), r["pid"]))
        rec["unmanaged"] = {"ws_min": ws_min, "commit_min": commit_min, "processes": [
            {"pid": r["pid"], "ppid": r.get("ppid"), "name": r.get("name"), "ws": r.get("ws"),
             "commit": r.get("commit"), "start": r.get("start"), "parents": chain(r)} for r in heavy]}
    if orphans:
        procs = []
        for r in sorted(table, key=lambda r: r["pid"]):
            k = orphan_kind(r) if r["pid"] not in managed else None
            if k:
                procs.append({"pid": r["pid"], "kind": k[0], "marker": k[1], "name": r.get("name"),
                              "ws": r.get("ws"), "commit": r.get("commit"), "start": r.get("start"),
                              "parents": chain(r)})
        conts = None
        if containers is not None:
            clients = [(r, l) for r, l in _launches(table, tree) if l["kind"] == "container"]
            owner = match_containers(clients, containers)
            conts = [{"id": c["id"], "name": c["name"], "image": c["image"], "created": c["created"],
                      "mcp_client": owner.get(c["id"])} for c in containers]
        rec["orphans"] = {
            "processes": procs, "containers": conts,
            "docker": {"available": True} if containers is not None else _off(docker_reason)}
    return rec


def _gbs(v):
    return "-" if v is None else f"{v:g}" if isinstance(v, (int, float)) else str(v)


def _ledger_lines(view):
    """The running jobs, the reservations and the queue of a ledger_view, one line each."""
    lines = []
    for e in view["running"]:
        if e.get("unreadable"):
            lines.append(f"running   {e['job']}  ledger entry cannot be read (holds admission)")
            continue
        v = e.get("vector") or {}
        mode = "admitted" if e.get("admitted") else "record-only"
        lines.append(f"running   {e['job']} {e.get('repo')} {e.get('job_name')} ({e.get('class')}, "
                     f"{mode}) cpu {_gbs(v.get('cpu'))} ws {_gbs(v.get('ws_gb'))} commit "
                     f"{_gbs(v.get('commit_gb'))}, locks {','.join(e.get('locks') or []) or '-'}, "
                     f"since {e.get('started')}, owner {e.get('owner_state')}"
                     + (f", job pid {e['pid']} {e.get('root_state')}" if e.get("pid") is not None else ""))
    for e in view["reservations"]:
        v = e.get("vector") or {}
        lines.append(f"reserved  {e['job']} {e.get('repo')} by {e.get('holder')} ({e.get('class')}) "
                     f"cpu {_gbs(v.get('cpu'))} ws {_gbs(v.get('ws_gb'))} commit "
                     f"{_gbs(v.get('commit_gb'))}, locks {','.join(e.get('locks') or []) or '-'}, "
                     f"heartbeat {_ago(e.get('heartbeat_age_s'))} ago"
                     + ("  STALE: reaped on the next admission" if e.get("stale") else ""))
    for i, q in enumerate(view["queue"], 1):
        kind = "reservation" if q.get("reservation") else "job"
        lines.append(f"queued {i:>2} {kind} {q.get('job')} {q.get('repo')} {q.get('job_name')} "
                     f"({q.get('class')}, priority {q.get('priority') or 'none'}) waited "
                     f"{_ago(q.get('waited_s'))}: {q.get('reason')}")
    return lines


def _status_lines(rec):
    lines = [rec["note"]] + _ledger_lines(rec["ledger"])
    tail = ["STATUS"]
    u = rec.get("unmanaged")
    if u is not None:
        lines.append(f"unmanaged: ws >= {_mb(u['ws_min'])} or commit >= {_mb(u['commit_min'])}")
        for p in u["processes"]:
            via = " <- ".join(f"{a['name']} {a['pid']}" for a in p["parents"][:4])
            lines.append(f"  {p['pid']:>7} ws {_mb(p['ws'])}, commit {_mb(p['commit'])}  {p['name']}"
                         + (f"  <- {via}" if via else ""))
        tail.append(f"unmanaged={len(u['processes'])}")
    o = rec.get("orphans")
    if o is not None:
        lines.append("orphans: daemons, watchers, emulators and containers no hub job owns")
        for p in o["processes"]:
            lines.append(f"  {p['pid']:>7} {p['kind']} {p['marker']}  ws {_mb(p['ws'])},"
                         f" commit {_mb(p['commit'])}  {p['name']}")
        if o["containers"] is None:
            lines.append(o["docker"]["reason"])
        else:
            for c in o["containers"]:
                by = f"  (MCP server of {c['mcp_client']})" if c["mcp_client"] else ""
                lines.append(f"  container {c['id'][:12]} {c['name']} {c['image']}{by}")
        tail.append(f"processes={len(o['processes'])}")
        tail.append(f"containers={'?' if o['containers'] is None else len(o['containers'])}")
    lines.append(" ".join(tail))
    return lines


def cmd_status(args):
    if args in (["--help"], ["-h"]):
        print(help_text("status"))
        return 0
    use = "hub status [--json] [--orphans] [--unmanaged [--ws-mb N] [--commit-mb N]]"
    flags = {"--unmanaged": False, "--orphans": False, "--json": False}
    mb = {"--ws-mb": WS_MB, "--commit-mb": COMMIT_MB}
    i = 0
    while i < len(args):
        a = args[i]
        key, eq, val = a.partition("=")
        if a in flags:
            flags[a] = True
        elif key in mb:
            if not eq:
                if i + 1 >= len(args):
                    raise Usage(f"{use}: {a} needs a number")
                i += 1
                val = args[i]
            if not re.fullmatch(r"[0-9]+", val):
                raise Usage(f"{use}: {key} needs a whole number of MB, not {val}")
            mb[key] = int(val)
        else:
            raise Usage(f"{use}: unknown argument {a}")
        i += 1
    if not flags["--unmanaged"] and any(a.split("=")[0] in mb for a in args):
        raise Usage(f"{use}: --ws-mb and --commit-mb go with --unmanaged")
    home, now = lipok_home(), time.time()
    view0 = ledger_view(home, now)
    runner = _runner() if view0["running"] else None   # loaded only when a job is to be judged
    view = ledger_view(home, now, runner, pid_space()) if runner else view0
    if not flags["--unmanaged"] and not flags["--orphans"]:
        rec = {"t": _iso(now), "ledger": view,
               "note": (f"ledger: {len(view['running'])} hub job(s) running" if view["running"]
                        else "ledger: no hub job running"),
               "sessions": sessions_summary(home, now)}
        if flags["--json"]:
            print(json.dumps(rec))
        else:
            print("\n".join([rec["note"]] + _ledger_lines(view) + [
                _sessions_line(rec["sessions"]),
                f"STATUS running={len(view['running'])} reservations={len(view['reservations'])} "
                f"queued={len(view['queue'])}"]))
        return 0
    table = _table()
    containers, why = docker_containers() if flags["--orphans"] else (None, None)
    rec = status_report(table, containers, why, unmanaged=flags["--unmanaged"],
                        orphans=flags["--orphans"], ws_min=mb["--ws-mb"] << 20,
                        commit_min=mb["--commit-mb"] << 20, view=view)
    print(json.dumps(rec) if flags["--json"] else "\n".join(_status_lines(rec)))
    return 0


# --- hub sessions ------------------------------------------------------------------------------

SESSION_STALE_MIN = 360   # minutes since last_seen after which a session not ended is stale


def _state():
    """(lipok_state module, None), or (None, why) when it cannot be loaded: lipok_state.py from
    this file's folder, loaded by path on first use (`python -I` leaves the folder off sys.path)
    and registered in sys.modules, as _runner loads lipok_runner; no bytecode is written beside
    it. Importing this module never loads it."""
    import importlib.util
    if "lipok_state" in sys.modules:
        return sys.modules["lipok_state"], None
    path = pathlib.Path(__file__).resolve().parent / "lipok_state.py"
    keep = sys.dont_write_bytecode
    try:
        sys.dont_write_bytecode = True
        spec = importlib.util.spec_from_file_location("lipok_state", path)
        mod = importlib.util.module_from_spec(spec)
        sys.modules["lipok_state"] = mod
        spec.loader.exec_module(mod)
        return mod, None
    except (Exception, SystemExit) as e:   # missing, or any failure of its module code: not usable
        sys.modules.pop("lipok_state", None)
        return None, f"cannot load {path}: {type(e).__name__}: {e}"
    finally:
        sys.dont_write_bytecode = keep


def sessions_view(home, now, stale_min=SESSION_STALE_MIN):
    """The sessions under <home>/sessions, judged at `now` (seconds since the epoch) with a stale
    threshold of `stale_min` minutes: {stale_after_min, sessions [each file's fields but schema,
    its state and last_seen_age_s], skipped [{file, why}], counts {active, stale, ended,
    skipped}}. Every session is listed, ended ones included. A missing folder is no sessions.
    Broken (its message without "ERROR") when lipok_state.py cannot be loaded, the folder cannot
    be read, or the reader fails in any other way. Report only."""
    st, why = _state()
    if st is None:
        raise Broken(why)
    try:
        return _sessions_view(st, home, now, stale_min)
    except Broken:
        raise
    except (Exception, SystemExit) as e:   # a lipok_state.py that loads but fails
        raise Broken(f"{type(e).__name__}: {e}")


def _sessions_view(st, home, now, stale_min):
    try:
        records, skipped = st.list_sessions(home)
    except OSError as e:
        raise Broken(f"cannot read {st.sessions_dir(home)}: {type(e).__name__}: {e}")
    counts = {"active": 0, "stale": 0, "ended": 0}
    rows = []
    for rec in records:
        state = st.session_state(rec, now, stale_min * 60)
        counts[state] = counts.get(state, 0) + 1
        seen = st.parse_ts(rec.get("last_seen"))
        row = {k: rec.get(k) for k in st.SESSION_KEYS if k != "schema"}
        row["state"] = state
        row["last_seen_age_s"] = None if seen is None else max(0, int(now - seen))
        rows.append(row)
    counts["skipped"] = len(skipped)
    return {"stale_after_min": stale_min, "sessions": rows,
            "skipped": [{"file": name, "why": why} for name, why in skipped], "counts": counts}


def sessions_summary(home, now):
    """`hub status`'s sessions entry: {active, stale, ended, skipped, stale_after_min} at
    SESSION_STALE_MIN, or {"unavailable": why}. Never raises: status answers without it."""
    try:
        v = sessions_view(home, now)
    except Broken as e:
        return {"unavailable": str(e)}
    c = v["counts"]
    return {"active": c["active"], "stale": c["stale"], "ended": c["ended"],
            "skipped": c["skipped"], "stale_after_min": v["stale_after_min"]}


def _sessions_line(s):
    if "unavailable" in s:
        return _printable([f"sessions: unavailable ({s['unavailable']})"])[0]
    return (f"sessions: active={s['active']} stale={s['stale']} ended={s['ended']} "
            f"stale_after={s['stale_after_min']}m")


def _session_lines(view, shown):
    lines = []
    for r in shown:
        ago = _ago(r["last_seen_age_s"]) + " ago" if r["last_seen_age_s"] is not None else "?"
        lines.append(f"{r['state']:<6} {r['id']} {r['role']} {r['project']} task {r['task'] or '-'}"
                     f" lane {r['lane'] or '-'} seen {ago} ({r['last_seen']})"
                     + (f" ended {r['ended']}" if r["ended"] is not None else ""))
    lines += [f"SKIPPED {s['file']}: {s['why']}" for s in view["skipped"]]
    c = view["counts"]
    return _printable(lines) + [
        f"SESSIONS shown={len(shown)} active={c['active']} stale={c['stale']} ended={c['ended']} "
        f"skipped={c['skipped']} stale_after={view['stale_after_min']}m"]


def cmd_sessions(args):
    if args in (["--help"], ["-h"]):
        print(help_text("sessions"))
        return 0
    use = "hub sessions [--all] [--stale-min N] [--json]"
    o = _options(args, use, ("--stale-min",), ("--all", "--json"))
    stale_min = SESSION_STALE_MIN
    if "--stale-min" in o:
        v = o["--stale-min"]
        if not re.fullmatch(r"[0-9]{1,9}", v) or int(v) < 1:
            raise Usage(f"{use}: --stale-min needs a whole number of minutes, 1 to 999999999, not {v}")
        stale_min = int(v)
    now = time.time()
    try:
        view = sessions_view(lipok_home(), now, stale_min)
    except Broken as e:
        raise Broken(f"ERROR {e}")
    every = bool(o.get("--all"))
    shown = [r for r in view["sessions"] if every or r["state"] != "ended"]
    if o.get("--json"):
        print(json.dumps({"t": _iso(now), "all": every, "stale_after_min": stale_min,
                          "sessions": shown, "skipped": view["skipped"],
                          "counts": dict(view["counts"], shown=len(shown))}))
    else:
        print("\n".join(_session_lines(view, shown)))
    return 0


# --- hub why <lock> ----------------------------------------------------------------------------

# lipok.py's lock layout, read-only here: its RES_RE, TICKET_QUIET_S and UNKNOWN_START. tests/hub.sh
# checks these against lipok.py itself.
LOCK_NAME = re.compile(r"[a-z0-9][a-z0-9-]*")
TICKET_QUIET_S = 300
UNKNOWN_START = -1


_RUNNER_LOAD = threading.Lock()   # _runner(): one thread loads lipok_runner.py, the others wait


def _runner():
    """lipok_runner.py from this file's folder, loaded by path on first use, as lipok.py's
    load_runner() loads it (registered in sys.modules: its dataclasses look themselves up). Safe
    from threads: the module is registered before it has run, so a second thread waits for the
    first to finish loading it instead of taking a module still half made."""
    import importlib.util
    with _RUNNER_LOAD:
        if "lipok_runner" in sys.modules:
            return sys.modules["lipok_runner"]
        path = pathlib.Path(__file__).resolve().parent / "lipok_runner.py"
        try:
            spec = importlib.util.spec_from_file_location("lipok_runner", path)
            mod = importlib.util.module_from_spec(spec)
            sys.modules["lipok_runner"] = mod
            spec.loader.exec_module(mod)
            return mod
        except Exception as e:   # any failure of its module code: the file is not usable
            sys.modules.pop("lipok_runner", None)
            raise Broken(f"ERROR cannot load {path}: {type(e).__name__}: {e}")


def pid_space():
    """lipok.py's pid_space(), the same text: a pid recorded under another one proves nothing."""
    import socket
    host = socket.gethostname()
    if os.name == "nt":
        return f"nt {host}"
    try:
        return f"linux {host} " + os.readlink("/proc/self/ns/pid")
    except OSError:
        return f"{sys.platform} {host}"


def _pid_present(pid):
    """False only when no running process has `pid`: the proof process_start's None needs before
    it means dead. process_start also says None for a process it may not open (another account's,
    on Windows), where lipok.py's proc_start says UNKNOWN_START; this keeps the two agreeing."""
    if sys.platform == "win32":
        try:
            return pid in _win_snapshot()
        except OSError:
            return True
    if os.path.isdir("/proc/self"):
        try:
            with open(f"/proc/{pid}/stat", "rb") as f:
                state = f.read().decode("ascii", "replace").rsplit(")", 1)[1].split()[0]
        except FileNotFoundError:
            return False
        except (OSError, IndexError):
            return True
        return state not in ("Z", "X")   # a zombie has exited
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except OSError:
        return True
    return True


def liveness(m, runner, space):
    """'alive', 'dead' or 'unknown' for the pid a meta.json or a ticket names: lipok.py's
    liveness(), with lipok_runner.process_start as the clock."""
    if not isinstance(m, dict) or m.get("pid_space") != space:
        return "unknown"
    pid, start = m.get("pid"), m.get("pid_start")
    if type(pid) is not int or pid <= 0 or not (start is None or type(start) is int):
        return "unknown"
    try:
        s = runner.process_start(pid)
    except (OSError, ValueError, OverflowError):
        return "unknown"
    if s is None:
        return "unknown" if _pid_present(pid) else "dead"
    if start in (None, UNKNOWN_START):
        return "unknown"
    return "alive" if s == start else "dead"


def owner_state(m, runner, space):
    """lipok.py's owner_state(): the lock run and its command (child_pid); dead only when both
    are proven dead, alive when either is alive."""
    a = liveness(m, runner, space)
    if not isinstance(m, dict) or "child_pid" not in m:
        return a, None
    b = liveness({"pid": m.get("child_pid"), "pid_start": m.get("child_start"),
                  "pid_space": m.get("pid_space")}, runner, space)
    if a == b == "dead":
        return "dead", b
    return ("alive" if "alive" in (a, b) else "unknown"), b


def _text(path):
    """A file as lipok.py's read_text() reads it: UTF-8 with or without a BOM (ValueError when it
    is not UTF-8), PermissionError retried for a moment (Windows refuses a read while another
    process replaces the file)."""
    for i in range(100):
        try:
            return pathlib.Path(path).read_text(encoding="utf-8-sig")
        except PermissionError:
            if i == 99:
                raise
            time.sleep(0.05)


def _age(since, now):
    """Seconds from an ISO UTC `since` to `now`, or None when it does not parse."""
    t = _epoch(since) if isinstance(since, str) else None
    return None if t is None else max(0, int(now - t))


def _ago(s):
    if s is None:
        return "?"
    if s < 60:
        return f"{s}s"
    if s < 3600:
        return f"{s // 60}m"
    if s < 86400:
        return f"{s // 3600}h{s % 3600 // 60:02d}m"
    return f"{s // 86400}d{s % 86400 // 3600:02d}h"


def queue_tickets(qdir, clock, space, now):
    """The tickets in one lock queue, oldest first, as lipok.py's live_tickets() reads them, but
    without removing any: one it would remove is kept here with "stale" set. `clock()` gives
    lipok_runner, loaded only when a ticket names a pid (lipok.py leaves an empty queue folder
    behind every lock run)."""
    try:
        names = sorted(p.name for p in qdir.iterdir() if p.is_file() and not p.name.endswith(".tmp"))
    except (FileNotFoundError, NotADirectoryError):
        return []
    out = []
    for n in names:
        p = qdir / n
        try:
            quiet = max(0.0, now - p.stat().st_mtime)   # compared unrounded, as lipok.py does
        except OSError:
            continue
        try:
            t = json.loads(_text(p))
        except FileNotFoundError:
            continue
        except (OSError, ValueError):
            t = None
        stamp = n.split("-")[0]
        made = int(stamp) / 1e9 if stamp.isdigit() else None
        e = {"ticket": n, "holder": "? (unreadable ticket)", "pid": None, "since": None,
             "age_s": None if made is None else max(0, int(now - made)), "quiet_s": int(quiet),
             "state": "unknown", "stale": None}
        if not isinstance(t, dict):
            if quiet > 60:   # lipok.py drops a ticket unreadable for a minute
                e["stale"] = "unreadable for more than 60 s"
            out.append(e)
            continue
        poll = t.get("poll") if type(t.get("poll")) in (int, float) else 10
        e.update(holder=str(t.get("holder", "?")), pid=t.get("pid"), since=t.get("since"),
                 state=liveness(t, clock(), space))
        if isinstance(e["since"], str) and _age(e["since"], now) is not None:
            e["age_s"] = _age(e["since"], now)
        if e["state"] == "dead":
            e["stale"] = "owner dead"
        elif e["state"] != "alive" and quiet > TICKET_QUIET_S + 10 * poll:
            e["stale"] = f"not provably alive and quiet for {_ago(int(quiet))}"
        out.append(e)
    return out


def why_lock(locks, name, now=None):
    """The record `hub why <lock>` prints, or None when locks/<name>/ is not a lock folder."""
    now = time.time() if now is None else now
    d = locks / name
    runner = None
    space = pid_space()

    def clock():
        nonlocal runner
        runner = runner or _runner()
        return runner

    def tickets():
        q = locks / ".queue" / name
        return queue_tickets(q, clock, space, now) if q.is_dir() else []

    if not d.is_dir():
        return None, tickets()
    try:
        try:
            raw = _text(d / "holder").strip()
        except ValueError:   # not UTF-8: shown as far as it reads
            raw = (d / "holder").read_bytes().decode("utf-8", "replace").strip()
    except FileNotFoundError:
        raw = None
    except OSError as e:
        raise Broken(f"ERROR cannot read {d / 'holder'}: {e}")
    holder, _, since = (raw or "").partition(" since ")
    rec = {"t": _iso(now), "lock": name,
           "holder": holder.strip() if raw is not None else "? (no holder file)",
           "since": since.strip() or None, "age_s": None, "owner": None, "queue": None}
    if (d / "meta.json").exists():
        try:
            m = json.loads(_text(d / "meta.json"))
            m = m if isinstance(m, dict) else "unreadable"   # null, [], a number: not a record
        except FileNotFoundError:
            m = None
        except (OSError, ValueError):
            m = "unreadable"
        if isinstance(m, dict) and isinstance(m.get("since"), str):
            rec["since"] = rec["since"] or m["since"]
        if isinstance(m, dict) and m.get("reservation") is True and "pid" not in m:
            rec["owner"] = {"meta": True, "pid": None, "state": "none", "child_pid": None,
                            "child_state": None, "reservation": str(m.get("job"))}
        elif isinstance(m, dict) and "pid" not in m:
            # lipok.py (show_lock, run_owner) treats it as a lock with no owner pid
            rec["owner"] = {"meta": True, "pid": None, "state": "none", "child_pid": None,
                            "child_state": None, "reason": "meta.json names no pid"}
        elif isinstance(m, dict):
            state, child = owner_state(m, clock(), space)
            rec["owner"] = {"meta": True, "pid": m.get("pid"), "state": state,
                            "child_pid": m.get("child_pid"), "child_state": child}
        elif m is not None:
            rec["owner"] = {"meta": True, "pid": None, "state": "unknown", "child_pid": None,
                            "child_state": None, "reason": "meta.json unreadable"}
    if rec["owner"] is None:
        rec["owner"] = {"meta": False, "pid": None, "state": "none", "child_pid": None,
                        "child_state": None}
    rec["age_s"] = _age(rec["since"], now)
    rec["queue"] = tickets()
    return rec, rec["queue"]


OWNER_WORD = {"alive": "alive", "dead": "STALE", "unknown": "unknown", "none": "none"}


def _ticket_lines(queue):
    lines = [f"queue    {len(queue)} waiting" if queue else "queue    none waiting"]
    for e in queue:
        pid = "" if e["pid"] is None else f", pid {e['pid']} {e['state']}"
        mark = f"  stale: {e['stale']}, dropped on lipok.py's next poll" if e["stale"] else ""
        lines.append(f"  {e['holder']}  queued {_ago(e['age_s'])} ago{pid}{mark}")
    return lines


def _why_lines(rec):
    o = rec["owner"]
    lines = [f"lock {rec['lock']}", f"holder   {rec['holder']}",
             f"since    {rec['since'] or '?'} ({_ago(rec['age_s'])} ago)"]
    if not o["meta"]:
        lines.append("owner    no owner pid (lock acquire): only the Manager or the user breaks it")
    elif o.get("reservation"):
        lines.append(f"owner    reservation {o['reservation']}: released with it (release, or reaped "
                     f"when its heartbeat stops)")
    elif o["state"] == "none":
        lines.append(f"owner    no owner pid ({o['reason']}): only the Manager or the user breaks it")
    elif o.get("reason"):
        lines.append(f"owner    unknown ({o['reason']})")
    else:
        word = "STALE (owner dead)" if o["state"] == "dead" else o["state"]
        cmd = "" if o["child_pid"] is None else f", command pid {o['child_pid']} {o['child_state']}"
        pid = "?" if o["pid"] is None else o["pid"]
        lines.append(f"owner    pid {pid} {word}{cmd}")
    lines += _ticket_lines(rec["queue"])
    lines.append(f"WHY {rec['lock']} owner={OWNER_WORD[o['state']]} queued={len(rec['queue'])}")
    return lines


def lock_reason(locks, names, now):
    """The first of `names` that admission could not take now, as `hub why` names it: `lock <n>
    held by <holder> for <age>, <owner>`, or `lock <n>: a lock run waits for it (<holder>)`;
    None when every one is free. Read-only (why_lock)."""
    for n in names:
        if not (isinstance(n, str) and LOCK_NAME.fullmatch(n)):
            continue
        rec, tickets = why_lock(locks, n, now)
        if rec is not None:
            o = rec["owner"]
            if not o["meta"]:
                who = "no owner pid (lock acquire)"
            elif o.get("reservation"):
                who = f"reservation {o['reservation']}"
            elif o["state"] == "none" or o.get("reason"):
                who = f"owner {o.get('reason') or 'names no pid'}"
            elif o["state"] == "dead":
                who = "pid dead (reclaimed on the next try)"
            else:
                who = f"pid {o['state']}"
            return f"lock {n} held by {rec['holder']} for {_ago(rec['age_s'])}, {who}"
        waiting = [t for t in tickets if not t["stale"]]
        if waiting:
            return f"lock {n}: a lock run waits for it ({waiting[0]['holder']})"
    return None


def waiting_reason(home, q, now):
    """Why waiter `q` (its queue entry) waits now, computed from the files as admission would,
    without acting: the ledger less what step 1 would reap, the queue less what it would drop,
    machine.json, the live counters, the lock folders. A dict: reason (None when nothing holds
    it), place, waiting, pid_state."""
    hub, locks = home / "hub", home / "locks"
    runner, space = _runner(), pid_space()
    stale_s = _env_seconds("LIPOK_HUB_REAP_STALE_S", REAP_STALE_S)
    reapable, droppable = survey(home, now, runner, space, stale_s)
    live = []
    for p in sorted((hub / "ledger").glob("*.json")):
        text, m = _record(p)
        if m is None:
            live.append({"job": p.name[:-5], "admitted": True, "unreadable": True})
        elif text not in reapable and m.get("admitted") is True:
            live.append(m)
    others = []
    for p in sorted((hub / "queue").glob("*.json")):
        text, w = _record(p)
        if w is not None and w.get("job") != q.get("job") and text not in droppable:
            others.append(w)
    out = {"pid_state": liveness({"pid": q.get("pid"), "pid_start": q.get("pid_start"),
                                  "pid_space": q.get("pid_space")}, runner, space),
           "place": None, "waiting": len(others) + 1, "reason": None}
    mpath = hub / "machine.json"
    if not mpath.exists():
        out["reason"] = f"no {mpath.as_posix()} (the machine budget): admission cannot run"
        return out
    data, bad = _load_json(mpath, "machine.json")
    v = q.get("vector")
    pool = v.get("pool") if isinstance(v, dict) else None
    bad = [bad] if bad else check_machine(data, [pool] if isinstance(pool, str) else [])
    if bad:
        out["reason"] = "machine.json fails config-check: " + "; ".join(bad)
        return out
    out["place"] = 1 + len(queue_ahead(q, others, data.get("priorities", ["default"])))
    if not isinstance(v, dict) or not isinstance(v.get("resources"), list):
        out["reason"] = "its queue entry has no usable vector"
        return out
    counters = _live_counters(data)
    try:
        never = never_fits(v, data, counters)
        out["reason"] = (f"can never be admitted: {never}" if never else
                         fit_reason(v, live, data, counters)
                         or line_reason(q, others, live, data, counters, locks, now, starvation_s(data))
                         or lock_reason(locks, v["resources"], now))
    except (TypeError, ValueError, KeyError, AttributeError) as e:
        out["reason"] = f"its queue entry cannot be judged ({type(e).__name__}: {e})"
    return out


def _history_of(hub, jid):
    """The last history line of job `jid`, or None."""
    found = None
    for f in sorted((hub / "history").glob("*.jsonl")):
        try:
            text = _text(f)
        except (OSError, ValueError):
            continue
        for line in text.splitlines():
            if f'"job": "{jid}"' in line:
                try:
                    r = json.loads(line)
                except ValueError:
                    continue
                if isinstance(r, dict) and r.get("job") == jid:
                    found = r
    return found


def _rerun_of(hub, jid):
    """The job id of the re-run of job `jid` (retry.of): its history line's, or while it has none
    its ledger entry's (a re-run still running); None when neither has one."""
    found = None
    for f in sorted((hub / "history").glob("*.jsonl")):
        try:
            text = _text(f)
        except (OSError, ValueError):
            continue
        for line in text.splitlines():
            if f'"of": "{jid}"' in line:
                try:
                    r = json.loads(line)
                except ValueError:
                    continue
                if (isinstance(r, dict) and isinstance(r.get("retry"), dict)
                        and r["retry"].get("of") == jid and isinstance(r.get("job"), str)):
                    found = r["job"]
    if found is None:
        for f in sorted((hub / "ledger").glob("*.json")):
            _, r = _record(f)
            if (isinstance(r, dict) and isinstance(r.get("retry"), dict)
                    and r["retry"].get("of") == jid and isinstance(r.get("job"), str)):
                found = r["job"]
    return found


def why_job(home, jid, now=None):
    """The record `hub why <job|reservation>` prints, or None when neither the ledger, the queue
    nor the history knows `jid`."""
    now = time.time() if now is None else now
    hub = home / "hub"
    rec = {"t": _iso(now), "id": jid}
    lp = hub / "ledger" / f"{jid}.json"
    if lp.exists():
        _, m = _record(lp)
        view = ledger_view(home, now, _runner(), pid_space())
        e = next((x for x in view["running"] + view["reservations"] if x.get("job") == jid),
                 {"job": jid, "unreadable": True})
        rec.update(state="reserved" if m is not None and is_reservation(m) else "running", entry=e)
        return rec
    _, q = _record(hub / "queue" / f"{jid}.json")
    if q is not None:
        rec.update(state="queued", job_name=q.get("job_name"), repo=q.get("repo"),
                   class_=q.get("class"), priority=q.get("priority"), vector=q.get("vector"),
                   reservation=q.get("reservation") is True, pid=q.get("pid"),
                   waited_s=_age(q.get("enqueued"), now), said=q.get("reason"),
                   said_age_s=_age(q.get("heartbeat"), now), **waiting_reason(home, q, now))
        rec["class"] = rec.pop("class_")
        for k in ("wait_estimate", "offer"):   # only a run that estimates its wait (run, defer)
            if isinstance(q.get(k), dict):
                rec[k] = q[k]
        return rec
    h = _history_of(hub, jid)
    if h is not None:
        rec.update(state="ended", verdict=h.get("verdict"), ended=h.get("ended"), exit=h.get("exit"),
                   reason=h.get("reason"), job_name=h.get("job_name"), repo=h.get("repo"),
                   recovered=h.get("recovered") is True)
        for k in ("mem_limit", "backend_limit"):
            if isinstance(h.get(k), dict):
                rec[k] = h[k]
        if isinstance(h.get("survivors"), list) and h["survivors"]:
            rec["survivors"] = h["survivors"]
        if isinstance(h.get("retry"), dict) or h.get("retry") == "none":
            rec["retry"] = h["retry"]
            if isinstance(h["retry"], dict) and h["retry"].get("attempt") == 1:
                rec["rerun"] = _rerun_of(hub, jid)
        if isinstance(h.get("offer"), dict):
            rec["offer"] = h["offer"]
        return rec
    return None


def _backend_limit_line(bl):
    """`hub why`'s line for a docker or wsl run's backend_limit record."""
    n = bl.get("memory_bytes")
    size = f"{n / GB:g} GB" if isinstance(n, (int, float)) and not isinstance(n, bool) else "-"
    where = f"{bl.get('backend')}" + (f" ({bl.get('distro')})" if bl.get("distro") else "")
    tail = (f"skipped: {bl.get('skipped')}" if bl.get("enforced") is not True
            else f"label {bl.get('label')}" if bl.get("label") else f"unit {bl.get('unit')}")
    return f"{where} limits: memory {size}, cpus {bl.get('cpus') or '-'}, {tail}"


def _defer_lines(r, now):
    """`hub why`'s lines for a waiter's wait estimate and offer (run, defer); [] without them."""
    lines = []
    est = r.get("wait_estimate")
    if est:
        age = _ago(_age(est.get("at"), now)) if now is not None else "?"
        if est.get("wait_s") is None:
            lines.append(f"estimate   none: no history of class {', '.join(map(str, est.get('unknown') or []))}, "
                         f"{age} ago")
        else:
            lines.append(f"estimate   {est.get('min')} min ({est.get('running')} running, "
                         f"{est.get('ahead')} ahead; class medians), defer_after_min "
                         f"{est.get('defer_after_min')}, {age} ago")
    of = r.get("offer")
    if of:
        age = _ago(_age(of.get("at"), now)) if now is not None else "?"
        lines.append(f"offer      made {age} ago (offer {of.get('count')}): estimated wait "
                     f"{of.get('estimate_min')} min > defer_after_min {of.get('defer_after_min')}")
    return lines


def _why_job_lines(r):
    jid = r["id"]
    if r["state"] == "queued":
        kind = "reservation" if r["reservation"] else "job"
        place = "?" if r["place"] is None else r["place"]
        lines = [f"{kind} {jid} ({r['repo']} {r['job_name']}, {r['class']}, priority "
                 f"{r['priority'] or 'none'}) queued {_ago(r['waited_s'])} ago, {place} of "
                 f"{r['waiting']} in line, pid {r['pid']} {r['pid_state']}",
                 f"waits for  {r['reason'] or 'nothing: may be admitted on its next try'}",
                 f"last said  {r['said']} ({_ago(r['said_age_s'])} ago)"]
        lines += _defer_lines(r, now=_epoch(r["t"]))
        lines.append(f"WHY {jid} queued: {r['reason'] or 'may be admitted on its next try'}")
        return lines
    if r["state"] == "ended":
        rec = " (recovered)" if r["recovered"] else ""
        lines = [f"job {jid} ({r['repo']} {r['job_name']}) ended {r['ended']}: {r['verdict']}, exit "
                 f"{r['exit']}, reason {r['reason']}{rec}"]
        ml = r.get("mem_limit")
        if ml:
            n = ml.get("bytes")
            size = f"{n / GB:g} GB" if isinstance(n, (int, float)) and not isinstance(n, bool) else "?"
            lines.append(f"memory limit {size}, " + ("enforced" if ml.get("enforced") is True
                                                     else f"skipped: {ml.get('skipped')}"))
        bl = r.get("backend_limit")
        if bl:
            lines.append(_backend_limit_line(bl))
        sv = [x for x in r.get("survivors") or [] if isinstance(x, dict)]
        if sv:
            own = [x for x in sv if x.get("in_job") is True]
            out = [x for x in sv if x.get("in_job") is not True]
            killed = lambda xs: sum(1 for x in xs if x.get("killed") is True)
            lines.append(f"survivors {len(sv)} after the root exited: {len(own)} in the job's tree "
                         f"({killed(own)} killed), {len(out)} outside it ({killed(out)} ended)")
        rt = r.get("retry")
        if rt == "none":
            lines.append("retry none: a code failure, never re-run")
        elif isinstance(rt, dict) and rt.get("attempt") == 2:
            lines.append(f"retry attempt 2: the re-run of job {rt.get('of')} ({rt.get('reason')})")
        elif isinstance(rt, dict):
            again = f"re-run as job {r['rerun']}" if r.get("rerun") else "no re-run recorded (yet)"
            lines.append(f"retry attempt 1: {rt.get('reason')}; {again}")
        of = r.get("offer")
        if of:
            lines.append(f"offer made while queued (offer {of.get('count')}): estimated wait "
                         f"{of.get('estimate_min')} min > defer_after_min {of.get('defer_after_min')}")
        return lines + [f"WHY {jid} ended {r['verdict']}"]
    e = r["entry"]
    if e.get("unreadable"):
        return [f"{jid}: ledger entry cannot be read (it holds admission until it is fixed)",
                f"WHY {jid} {r['state']}"]
    return _ledger_lines({"running": [e] if r["state"] == "running" else [],
                          "reservations": [e] if r["state"] == "reserved" else [],
                          "queue": []}) + [f"WHY {jid} {r['state']}"]


def cmd_why(args):
    if args in (["--help"], ["-h"]):
        print(help_text("why"))
        return 0
    use = "hub why <lock|job|reservation> [--json]"
    as_json = False
    names = []
    for a in args:
        if a == "--json":
            as_json = True
        elif a.startswith("-"):
            raise Usage(f"{use}: unknown argument {a}")
        else:
            names.append(a)
    if len(names) != 1:
        raise Usage(f"{use}: one name, got {len(names)}")
    name = names[0]
    if not name or "\0" in name or "/" in name or "\\" in name or ".." in name or name in (".",):
        raise Usage(f"{use}: not a lock name: {name!r}")
    if RUN_JOB_ID.fullmatch(name) or RES_ID.fullmatch(name):
        try:
            r = why_job(lipok_home(), name)
        except OSError as e:
            raise Broken(f"ERROR {type(e).__name__}: {e}")
        if r is not None:
            print(json.dumps(r) if as_json else "\n".join(_why_job_lines(r)))
            return 0
    if not LOCK_NAME.fullmatch(name):
        print(f"{name} is not a lock name, a job id (h-...) or a reservation id (r-...)")
        print(f"NOT FOUND {name}")
        return 3
    rec, queue = why_lock(lipok_home() / "locks", name)
    if rec is None:
        if queue:
            lines = _ticket_lines(queue)
            print("\n".join([f"no lock folder {name}; its queue still holds tickets:"] + lines[1:]))
        print(f"NOT FOUND {name}")
        return 3
    print(json.dumps(rec) if as_json else "\n".join(_why_lines(rec)))
    return 0


# --- hub.json and machine.json: hub config-check, load_job ---------------------------------------

# Classes are named presets of a job's vector (architecture section 1). The numbers are
# placeholders until measured history replaces them; a job may override any of them. "all" takes
# every CPU: the class drains the machine, through the reserved resource `machine`.
CLASSES = {
    "heavy-emulator": {"cpu": 7, "ws_gb": 6, "commit_gb": 12, "pool": None, "resources": []},
    "build-gate": {"cpu": 4, "ws_gb": 3, "commit_gb": 5, "pool": None, "resources": []},
    "build-quick": {"cpu": 2, "ws_gb": 2, "commit_gb": 3, "pool": None, "resources": []},
    "office": {"cpu": 1, "ws_gb": 1, "commit_gb": 1, "pool": None, "resources": []},
    "vm-gate": {"cpu": 4, "ws_gb": 4, "commit_gb": 5, "pool": "wsl-vm", "resources": []},
    "bench": {"cpu": "all", "ws_gb": None, "commit_gb": None, "pool": None, "resources": ["machine"]},
}
# posix and windows: what lipok_runner.py spawns (a process group, a Job Object). docker and wsl:
# a client the runner spawns as on the machine's own backend, the hub adding the limits and the
# label (backend_argv). gha is refused until it is built.
BACKENDS = ("posix", "windows", "docker", "wsl")
LATER_BACKENDS = ("gha",)
# The backends each machine runs: wsl needs wsl.exe, which Windows has.
MACHINE_BACKENDS = {"windows": ("windows", "docker", "wsl"), "posix": ("posix", "docker")}
DISTRO_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
DOCKER_MEM_FLOOR = 6 * 2 ** 20   # docker refuses a --memory below 6 MiB
DOCKER_LABEL = "lipok.job"       # the label key the hub gives a docker job's container
WSL_PROBE_S = 30                 # the systemctl --user probe inside the distro gets this long
WSL_STOP_S = 60                  # stopping the job's own scope unit, as each cleanup action
REPO_NAME = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")   # lipok.py's project_dir rule
JOB_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]*")
ENV_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
PROBE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]*")
POOL_NAME = LOCK_NAME
CI_MODES = ("cloud-first", "hybrid", "local-only")
CI_ROLES = ("preflight", "platform", "portable")   # a job's ci_role; portable when absent
DAEMON_POLICY = re.compile(r"none|keep|idle:([0-9]{1,5})")
IDLE_POLICY = re.compile(r"idle:([0-9]{1,5})")   # gate_daemon_default: an idle policy only
# The gate classes of architecture section 1 (a full local gate, an emulator gate, a gate in the
# WSL VM): the jobs hub.json's gate_daemon_default applies to when they declare no daemon_policy.
GATE_CLASSES = ("heavy-emulator", "build-gate", "vm-gate")
IDLE_MARKS = {"{min}": 1, "{s}": 60, "{ms}": 60000}   # an idle template's placeholders, per minute
CPU_MAX = 1024          # logical threads
GB_MAX = 4096           # ws_gb, commit_gb
TIMEOUT_MAX = 10080     # timeout_min: a week
IDLE_MAX = 1440         # idle:<min>: a day
TOP_KEYS = ("repo", "checkout", "ci", "jobs", "daemon_idle_env", "schedule", "mem_limit_margin_gb",
            "gate_daemon_default")
JOB_KEYS = ("class", "backend", "cmd", "resources", "env", "timeout_min", "result", "cleanup",
            "probes", "daemon_policy", "daemon_idle_env", "publish_status", "cpu", "ws_gb",
            "commit_gb", "pool", "mem_limit", "distro", "ci_role")
MEM_MARGIN_GB = 2       # hub.json mem_limit_margin_gb when absent: what mem_limit "auto" adds
MEM_FLOOR = 2 ** 20     # the smallest mem_limit, in bytes (1 MiB)
MACHINE_KEYS = ("cpu", "ws_gb", "commit_gb", "guard", "pools", "priorities", "starvation_min")
# Secrets: a name that says so, with a literal value; a value shaped like a known token kind.
# A secret's name ends in one of these words, after a start, `_`, `.` or `-`: GITHUB_TOKEN,
# db.password, api-key, MYSQL_PWD; not TOKENIZERS_PARALLELISM, credential.helper, --token-file,
# --password-stdin, PWD.
SECRET_NAME = re.compile(r"(?i)(?:^|[_.-])(?:token|secret|passw(?:or)?d|passwd|api[_.-]?key|"
                         r"private[_.-]?key|access[_.-]?key|secret[_.-]?key|credentials?)$|[_.-]pwd$")
SECRET_SHAPE = re.compile(r"gh[pousr]_[A-Za-z0-9]{20,}|github_pat_\w{20,}|glpat-[\w-]{20,}|"
                          r"xox[abprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|sk-[A-Za-z0-9_-]{20,}|"
                          r"-----BEGIN [A-Z ]*PRIVATE KEY-----")
URL_PASSWORD = re.compile(r"[A-Za-z][\w+.-]*://[^/@\s:]+:([^/@\s]+)@")
# Not a literal: $VAR, ${VAR}, ${VAR:-default}, $(command), $env:VAR, %VAR%, <placeholder>.
REFERENCE = re.compile(r"\$[A-Za-z_]\w*|\$\{[A-Za-z_]\w*(?::?[-=?+][^}]*)?\}|\$\(.*\)|"
                       r"\$env:[A-Za-z_]\w*|%[A-Za-z_]\w*%|<[A-Za-z_][\w-]*>")


class ConfigNotFound(Exception):
    """hub.json is missing, or names no such job (exit 3)."""


class ConfigInvalid(Exception):
    """hub.json does not pass config-check; .reasons lists why (exit 4)."""

    def __init__(self, reasons):
        super().__init__("; ".join(reasons))
        self.reasons = reasons


def hub_paths(repo, home=None):
    """(hub.json, machine.json) for `repo` under `home` (default <LIPOK_HOME>)."""
    if not isinstance(repo, str) or not REPO_NAME.fullmatch(repo):
        raise Usage(f"--repo must be owner/name, got {_val(repo)}")
    home = lipok_home() if home is None else pathlib.Path(home)
    return home / "projects" / repo.replace("/", "-") / "hub.json", home / "hub" / "machine.json"


def _number(v, lo, hi, whole=False, above=False):
    """True when v is a JSON number (not a bool) in lo..hi; `above` makes lo exclusive, `whole`
    requires an integer. NaN and infinities fail the comparisons (json.loads accepts them)."""
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return False
    if whole and not (isinstance(v, int) or float(v).is_integer()):
        return False
    return (v > lo if above else v >= lo) and v <= hi


def _line(v):
    return isinstance(v, str) and v.strip() != "" and v.splitlines() == [v] and "\0" not in v


def _printable(reasons):
    """Reasons with every character that is not printable escaped: a key (a job, env or pool
    name) goes into a reason as it stands, and a line break in it must not forge a last line."""
    return ["".join(c if c.isprintable() else ascii(c)[1:-1] for c in r) for r in reasons]


def _val(v):
    """A value for a reason: the repr of a number, a bool, null or a short string that
    secret_findings does not flag; anything else (a long or secret-looking string, a list, an
    object) is described, so no reason prints a secret held in it."""
    if isinstance(v, str):
        if len(v) > 60 or secret_findings(v):
            return f"a string of {len(v)} characters"
        return repr(v)
    if v is None or isinstance(v, (bool, int, float)):
        return repr(v)
    return "a list" if isinstance(v, list) else "an object" if isinstance(v, dict) else f"a {type(v).__name__}"


def _shape(v):
    """What a refused value is, without its text (a cmd or an env value may hold a secret)."""
    if isinstance(v, str):
        return "an empty string" if not v.strip() else "a string with a line break or NUL"
    return "an empty object" if v == {} else ("null" if v is None else type(v).__name__)


def secret_findings(text):
    """Why `text` (a cmd, an env or probe value) looks like it holds a secret: a list of short
    reasons that never repeat the value. A NAME=value, -Dname=value or --name=value word, or
    `--name value`, whose name says token, secret, password, api key, private key, access key
    or credential (the last word of the name), with a literal value (REFERENCE: not a literal);
    or a value shaped like a known token kind or a URL with a literal password. Words are split as a POSIX
    shell splits them."""
    out = []
    if SECRET_SHAPE.search(text) or any(not REFERENCE.fullmatch(p) for p in URL_PASSWORD.findall(text)):
        out.append("a value shaped like a token, a private key or a URL password")
    try:
        words = shlex.split(text)
    except ValueError:   # an unclosed quote: words as they stand
        words = [w.strip("\"'") for w in text.split()]
    for i, w in enumerate(words):
        m = re.fullmatch(r"(?:-D|--?)?([A-Za-z0-9_.-]+)=(.*)", w, re.S)
        if m and SECRET_NAME.search(m.group(1)) and m.group(2) and not REFERENCE.fullmatch(m.group(2)):
            out.append(f"{m.group(1)} is given a literal value")
            continue
        m = re.fullmatch(r"--?([A-Za-z0-9_.-]+)", w)
        if m and SECRET_NAME.search(m.group(1)) and i + 1 < len(words):
            nxt = words[i + 1]
            if nxt and not nxt.startswith("-") and not REFERENCE.fullmatch(nxt):
                out.append(f"{w} is given a literal value")
    return out


def _idle_template(where, table, reasons):
    if not isinstance(table, dict) or not table:
        reasons.append(f"{where}: an object of NAME: template, not {_shape(table)}")
        return
    if len({k.upper() for k in table}) != len(table):
        reasons.append(f"{where}: two names differ only in case (one variable on Windows)")
    for name, tpl in table.items():
        if not ENV_NAME.fullmatch(name):
            reasons.append(f"{where}: {_val(name)} is not an environment variable name")
        if not _line(tpl):
            reasons.append(f"{where}.{name}: a one-line string, not {_shape(tpl)}")
            continue
        rest = tpl
        for mark in IDLE_MARKS:
            rest = rest.replace(mark, "")
        if "{" in rest or "}" in rest:
            reasons.append(f"{where}.{name}: placeholders are {{min}}, {{s}} and {{ms}} only")
        elif rest == tpl:
            reasons.append(f"{where}.{name}: names no placeholder ({{min}}, {{s}} or {{ms}})")
        for why in secret_findings(tpl):
            reasons.append(f"{where}.{name}: looks like a secret ({why})")


def _check_job(name, job, has_top_idle, reasons, top_table=None, margin=MEM_MARGIN_GB,
               gate_default=None):
    at = f"jobs.{name}"
    if not JOB_NAME.fullmatch(name):
        reasons.append(f"{at}: a job name is letters, digits, '-' and '_', starting with a letter or digit")
    if not isinstance(job, dict):
        reasons.append(f"{at}: an object, not {type(job).__name__}")
        return
    for k in job:
        if k not in JOB_KEYS:
            reasons.append(f"{at}: unknown key {_val(k)}")
    cls = job.get("class")
    if not isinstance(cls, str) or cls not in CLASSES:
        reasons.append(f"{at}.class: {_val(cls)} is not a class ({', '.join(CLASSES)})")
    backend = job.get("backend")
    if backend in LATER_BACKENDS:
        reasons.append(f"{at}.backend: {backend} is not built yet ({', '.join(BACKENDS)})")
    elif backend not in BACKENDS:
        reasons.append(f"{at}.backend: {_val(backend)} is not a backend ({', '.join(BACKENDS)})")
    cmd = job.get("cmd")
    if not _line(cmd):
        reasons.append(f"{at}.cmd: a one-line command, not {_shape(cmd)}")
    else:
        for why in secret_findings(cmd):
            reasons.append(f"{at}.cmd: looks like a secret ({why})")
    res = job.get("resources", [])
    if not isinstance(res, list):
        reasons.append(f"{at}.resources: a list of lock names, not {type(res).__name__}")
    else:
        for r in res:
            if not isinstance(r, str) or not LOCK_NAME.fullmatch(r):
                reasons.append(f"{at}.resources: {_val(r)} is not a lock name (lower-case letters, digits, dashes)")
        if len([r for r in res if isinstance(r, str)]) != len({r for r in res if isinstance(r, str)}):
            reasons.append(f"{at}.resources: a name is listed twice")
        if "machine" in res and cls != "bench":
            reasons.append(f"{at}.resources: machine is reserved for the bench class")
    env = job.get("env", {})
    if not isinstance(env, dict):
        reasons.append(f"{at}.env: an object of NAME: value, not {type(env).__name__}")
    else:
        if len({k.upper() for k in env}) != len(env):
            reasons.append(f"{at}.env: two names differ only in case (one variable on Windows)")
        for k, v in env.items():
            if not ENV_NAME.fullmatch(k):
                reasons.append(f"{at}.env: {_val(k)} is not an environment variable name")
            if not isinstance(v, str) or (v and v.splitlines() != [v]) or "\0" in v:
                reasons.append(f"{at}.env.{k}: a one-line string")
                continue
            if SECRET_NAME.search(k) and v and not REFERENCE.fullmatch(v):
                reasons.append(f"{at}.env.{k}: looks like a secret (a secret's name with a literal value)")
            for why in secret_findings(v):
                reasons.append(f"{at}.env.{k}: looks like a secret ({why})")
    if "timeout_min" in job and not _number(job["timeout_min"], 1, TIMEOUT_MAX, whole=True):
        reasons.append(f"{at}.timeout_min: a whole number of minutes in 1..{TIMEOUT_MAX}, not {_val(job['timeout_min'])}")
    result = job.get("result", {"exit_code": True})
    if not isinstance(result, dict):
        reasons.append(f"{at}.result: an object {{exit_code, last_line}}, not {type(result).__name__}")
    else:
        for k in result:
            if k not in ("exit_code", "last_line"):
                reasons.append(f"{at}.result: unknown key {_val(k)}")
        if not isinstance(result.get("exit_code", False), bool):
            reasons.append(f"{at}.result.exit_code: true or false, not {_val(result['exit_code'])}")
        if "last_line" in result and not _line(result["last_line"]):
            reasons.append(f"{at}.result.last_line: a one-line string, not {_val(result['last_line'])}")
        if result.get("exit_code", False) is False and "last_line" not in result:
            reasons.append(f"{at}.result: names no signal (exit_code true, or a last_line)")
    cleanup = job.get("cleanup", {})
    if not isinstance(cleanup, dict):
        reasons.append(f"{at}.cleanup: an object {{container_label}}, not {type(cleanup).__name__}")
    else:
        for k in cleanup:
            if k != "container_label":
                reasons.append(f"{at}.cleanup: unknown key {_val(k)}")
        if not isinstance(cleanup.get("container_label", False), bool):
            reasons.append(f"{at}.cleanup.container_label: true or false, not {_val(cleanup['container_label'])}")
    probes = job.get("probes", {})
    if not isinstance(probes, dict):
        reasons.append(f"{at}.probes: an object of name: command, not {type(probes).__name__}")
    else:
        for k, v in probes.items():
            if not PROBE_NAME.fullmatch(k):
                reasons.append(f"{at}.probes: {_val(k)} is not a probe name")
            if not _line(v):
                reasons.append(f"{at}.probes.{k}: a one-line command, not {_shape(v)}")
                continue
            for why in secret_findings(v):
                reasons.append(f"{at}.probes.{k}: looks like a secret ({why})")
    if "publish_status" in job and not isinstance(job["publish_status"], bool):
        reasons.append(f"{at}.publish_status: true or false, not {_val(job['publish_status'])}")
    if "ci_role" in job and job["ci_role"] not in CI_ROLES:
        reasons.append(f"{at}.ci_role: {_val(job['ci_role'])} is not one of {', '.join(CI_ROLES)}")
    for k in ("cpu", "ws_gb", "commit_gb"):
        hi = CPU_MAX if k == "cpu" else GB_MAX
        if k in job and not _number(job[k], 0, hi, above=(k == "cpu")):
            span = f"above 0, at most {hi}" if k == "cpu" else f"in 0..{hi}"
            reasons.append(f"{at}.{k}: a number {span}, not {_val(job[k])}")
    if "pool" in job and job["pool"] is not None and not (isinstance(job["pool"], str) and POOL_NAME.fullmatch(job["pool"])):
        reasons.append(f"{at}.pool: a pool name (lower-case letters, digits, dashes) or null, not {_val(job['pool'])}")
    if "daemon_idle_env" in job:
        _idle_template(f"{at}.daemon_idle_env", job["daemon_idle_env"], reasons)
    if "mem_limit" in job:
        limit = job["mem_limit"]
        if limit == "auto":
            commit = job.get("commit_gb", CLASSES[cls]["commit_gb"] if cls in CLASSES else None)
            if cls in CLASSES and commit is None:
                reasons.append(f"{at}.mem_limit: auto is the job's commit_gb plus mem_limit_margin_gb, "
                               f"and its commit_gb is null"
                               + ("" if "commit_gb" in job else f" (class {cls})") + ": give a number of GB")
            elif _number(commit, 0, GB_MAX) and _number(margin, 0, GB_MAX) \
                    and not MEM_FLOOR <= int(round((commit + margin) * GB)) <= GB_MAX * GB:
                reasons.append(f"{at}.mem_limit: auto comes to {commit + margin:g} GB (commit_gb plus "
                               f"mem_limit_margin_gb), not between 1 MiB and {GB_MAX} GB: give a number of GB")
        elif not _number(limit, 0, GB_MAX, above=True) or int(round(limit * GB)) < MEM_FLOOR:
            reasons.append(f"{at}.mem_limit: \"auto\" or a number of GB, at least 1 MiB and at most {GB_MAX}, not {_val(limit)}")
    _check_backend(at, job, backend, cls, margin, reasons)
    policy = job.get("daemon_policy", "none")
    m = DAEMON_POLICY.fullmatch(policy) if isinstance(policy, str) else None
    from_default = "daemon_policy" not in job and gate_default is not None and cls in GATE_CLASSES
    if from_default:   # checked once at the top; here only what this job adds to it
        policy, m = gate_default, IDLE_POLICY.fullmatch(gate_default)
    if not m:
        reasons.append(f"{at}.daemon_policy: none, keep or idle:<min>, not {_val(policy)}")
    elif m.group(1) is not None:
        if not from_default and not 1 <= int(m.group(1)) <= IDLE_MAX:
            reasons.append(f"{at}.daemon_policy: idle minutes in 1..{IDLE_MAX}, not {m.group(1)}")
        if "daemon_idle_env" not in job and not has_top_idle:
            reasons.append(f"{at}: gate_daemon_default {policy} applies to this {cls} job (it declares "
                           f"no daemon_policy) and needs a daemon_idle_env table (the job's or the file's)"
                           if from_default else
                           f"{at}.daemon_policy: {policy} needs a daemon_idle_env table (the job's or the file's)")
        table = job.get("daemon_idle_env", top_table)
        env = job.get("env", {})
        if isinstance(table, dict) and isinstance(env, dict):
            for var in table:
                for k in env:
                    if k != var and k.upper() == var.upper():
                        reasons.append(f"{at}.env.{k}: differs only in case from the idle table's {var}")


def docker_owned_options(words):
    """The options among the words of a `docker run ...` command, before its image, that the hub
    sets itself for a docker job: -m/--memory, --cpus and a lipok.job label (docker takes the last
    value of an option, so one of the job's own after the hub's would undo it), and --cpu-period
    and --cpu-quota, which docker refuses beside --cpus. Options are read as _container_run reads
    them."""
    opts = words[2:]
    _, _, _, image, args = _container_run(opts)
    end = len(opts) if image is None else len(opts) - len(args) - 1
    found, j = [], 0
    label = lambda v: v.split("=", 1)[0] == DOCKER_LABEL
    while j < end:
        a = opts[j]
        if a == "--":
            break
        if a.startswith("--"):
            key, eq, val = a.partition("=")
            nxt = opts[j + 1] if j + 1 < end else None
            eats = not eq and key not in _RUN_BOOL_LONG and nxt is not None and not _option_word(nxt)
            if key in ("--memory", "--cpus", "--cpu-period", "--cpu-quota"):
                found.append(key)
            elif key == "--label" and label(val if eq else (nxt if eats else "")):
                found.append(f"--label {DOCKER_LABEL}")
            j += 2 if eats else 1
            continue
        if a.startswith("-") and len(a) > 1:
            step = 1
            for k, c in enumerate(a[1:], 1):
                if c in _RUN_BOOL_SHORT:
                    continue
                rest = a[k + 1:]
                if not rest:
                    step = 2
                    rest = opts[j + 1] if j + 1 < end else ""
                if c == "m":
                    found.append("-m")
                elif c == "l" and label(rest):
                    found.append(f"-l {DOCKER_LABEL}")
                break
            j += step
            continue
        break
    return found


def docker_cmd_problems(words):
    """Why the words of a docker job's command cannot run as one ([] when they can): they must
    be `docker run ...` without an option the hub sets (docker_owned_options)."""
    if len(words) < 2 or prog(words[0]) != "docker" or words[1] != "run":
        return ["the docker backend runs `docker run ...`; this cmd does not start with it"]
    return [f"{opt} is set by the hub for a docker job (from the job's numbers and id); leave it out"
            for opt in docker_owned_options(words)]


def backend_memory(job, cls, margin):
    """The memory limit, in bytes, a docker or wsl job runs with: its mem_limit ("auto" being
    commit_gb plus the margin), else its ws_gb; None when that is null or 0. For a job whose
    numbers config-check accepts."""
    limit = job.get("mem_limit")
    if limit == "auto":
        limit = job.get("commit_gb", CLASSES[cls]["commit_gb"]) + margin
    elif limit is None:
        limit = job.get("ws_gb", CLASSES[cls]["ws_gb"])
    if limit is None:
        return None
    if isinstance(limit, bool) or not isinstance(limit, (int, float)):
        raise TypeError(f"not a number of GB: {type(limit).__name__}")
    return int(round(limit * GB)) if limit else None


def _check_backend(at, job, backend, cls, margin, reasons):
    """The docker and wsl rules of a job: wsl needs a distro (and only wsl takes one); a docker
    job's cmd is `docker run ...` without the options the hub sets, and its memory is at least
    docker's floor."""
    distro = job.get("distro")
    if backend == "wsl":
        if not (isinstance(distro, str) and DISTRO_NAME.fullmatch(distro)):
            reasons.append(f"{at}.distro: the wsl backend needs a distro name (letters, digits, "
                           f"'.', '_' and '-'), not {_val(distro)}")
    elif "distro" in job:
        reasons.append(f"{at}.distro: only a wsl job names a distro")
    if backend != "docker" or not _line(job.get("cmd")):
        return
    try:
        words = shlex.split(job["cmd"])
    except ValueError as e:
        reasons.append(f"{at}.cmd: cannot be split ({e})")
        return
    for why in docker_cmd_problems(words):
        reasons.append(f"{at}.cmd: {why}")
    try:
        mem = backend_memory(job, cls, margin)
    except (KeyError, TypeError, ValueError, OverflowError):   # refused above already
        return
    if mem is not None and 0 < mem < DOCKER_MEM_FLOOR:
        reasons.append(f"{at}: the docker memory limit comes to {mem} bytes (mem_limit, else "
                       f"ws_gb); docker takes at least 6 MiB")


def check_hub(data, repo):
    """The reasons the parsed hub.json `data` fails, for `repo`; [] when it passes."""
    if not isinstance(data, dict):
        return [f"hub.json: a JSON object, not {type(data).__name__}"]
    reasons = []
    for k in data:
        if k not in TOP_KEYS:
            reasons.append(f"unknown key {_val(k)}")
    if data.get("repo") != repo:
        reasons.append(f"repo: {_val(data.get('repo'))} is not {repo}")
    if "checkout" in data and not _line(data["checkout"]):
        reasons.append(f"checkout: a one-line path, not {_val(data['checkout'])}")
    elif "checkout" in data:
        for why in secret_findings(data["checkout"]):
            reasons.append(f"checkout: looks like a secret ({why})")
    ci = data.get("ci", {})
    if not isinstance(ci, dict):
        reasons.append(f"ci: an object {{mode, status_context_prefix, defer_after_min}}, not {type(ci).__name__}")
    else:
        for k in ci:
            if k not in ("mode", "status_context_prefix", "defer_after_min"):
                reasons.append(f"ci: unknown key {_val(k)}")
        if "defer_after_min" in ci and not _number(ci["defer_after_min"], 1, TIMEOUT_MAX, whole=True):
            reasons.append(f"ci.defer_after_min: a whole number of minutes in 1..{TIMEOUT_MAX}, "
                           f"not {_val(ci['defer_after_min'])}")
        if "mode" in ci and ci["mode"] not in CI_MODES:
            reasons.append(f"ci.mode: {_val(ci['mode'])} is not one of {', '.join(CI_MODES)}")
        if "status_context_prefix" in ci and not _line(ci["status_context_prefix"]):
            reasons.append(f"ci.status_context_prefix: a one-line string, not {_val(ci['status_context_prefix'])}")
        elif "status_context_prefix" in ci:
            for why in secret_findings(ci["status_context_prefix"]):
                reasons.append(f"ci.status_context_prefix: looks like a secret ({why})")
    if "schedule" in data and not isinstance(data["schedule"], bool):
        reasons.append(f"schedule: true or false, not {_val(data['schedule'])}")
    margin = data.get("mem_limit_margin_gb", MEM_MARGIN_GB)
    if not _number(margin, 0, GB_MAX):
        reasons.append(f"mem_limit_margin_gb: a number of GB in 0..{GB_MAX}, not {_val(margin)}")
    has_top_idle = "daemon_idle_env" in data   # a broken table is refused once, here
    if has_top_idle:
        _idle_template("daemon_idle_env", data["daemon_idle_env"], reasons)
    gate_default = data.get("gate_daemon_default")
    if "gate_daemon_default" in data:
        gm = IDLE_POLICY.fullmatch(gate_default) if isinstance(gate_default, str) else None
        if not gm or not 1 <= int(gm.group(1)) <= IDLE_MAX:
            reasons.append(f"gate_daemon_default: idle:<min> with minutes in 1..{IDLE_MAX}, not {_val(gate_default)}")
            gate_default = None   # refused once, here; the jobs are checked as without it
    jobs = data.get("jobs")
    if not isinstance(jobs, dict) or not jobs:
        reasons.append("jobs: an object with at least one job")
    else:
        for name, job in jobs.items():
            _check_job(name, job, has_top_idle, reasons, data.get("daemon_idle_env"), margin,
                       gate_default)
        takers = [n for n, j in jobs.items() if isinstance(j, dict) and "daemon_policy" not in j
                  and j.get("class") in GATE_CLASSES]
        if gate_default is not None and not takers and not has_top_idle:
            reasons.append(f"gate_daemon_default: {gate_default} needs a daemon_idle_env table: the "
                           f"file's, or the own table of each gate job that takes it (none does)")
    return _printable(reasons)


def check_machine(data, pools_used=()):
    """The reasons the parsed machine.json `data` fails; [] when it passes. `pools_used` are the
    pools hub.json's jobs resolve to: each must be one of machine.json's pools."""
    if not isinstance(data, dict):
        return [f"machine.json: a JSON object, not {type(data).__name__}"]
    reasons = []
    for k in data:
        if k not in MACHINE_KEYS:
            reasons.append(f"machine.json: unknown key {_val(k)}")
    for k in ("cpu", "ws_gb", "commit_gb"):
        hi = CPU_MAX if k == "cpu" else GB_MAX
        if not _number(data.get(k), 0, hi, above=True):
            reasons.append(f"machine.json {k}: a number above 0, at most {hi}, not {_val(data.get(k))}")
    guard = data.get("guard", {})
    if not isinstance(guard, dict):
        reasons.append(f"machine.json guard: an object, not {type(guard).__name__}")
    else:
        for k in guard:
            if k not in ("min_available_gb", "max_commit_pct"):
                reasons.append(f"machine.json guard: unknown key {_val(k)}")
        if "min_available_gb" in guard and not _number(guard["min_available_gb"], 0, GB_MAX):
            reasons.append(f"machine.json guard.min_available_gb: a number in 0..{GB_MAX}, not {_val(guard['min_available_gb'])}")
        if "max_commit_pct" in guard and not _number(guard["max_commit_pct"], 0, 100, above=True):
            reasons.append(f"machine.json guard.max_commit_pct: a number above 0, at most 100, not {_val(guard['max_commit_pct'])}")
    pools = data.get("pools", {})
    if not isinstance(pools, dict):
        reasons.append(f"machine.json pools: an object of name: budget, not {type(pools).__name__}")
        pools, pools_used = {}, ()   # no second reason for the same broken key
    for name, b in pools.items():
        if not POOL_NAME.fullmatch(name):
            reasons.append(f"machine.json pools: {_val(name)} is not a pool name")
        if not isinstance(b, dict) or not b:
            reasons.append(f"machine.json pools.{name}: an object of cpu, ws_gb, commit_gb")
            continue
        for k, v in b.items():
            hi = CPU_MAX if k == "cpu" else GB_MAX
            if k not in ("cpu", "ws_gb", "commit_gb"):
                reasons.append(f"machine.json pools.{name}: unknown key {_val(k)}")
            elif not _number(v, 0, hi, above=True):
                reasons.append(f"machine.json pools.{name}.{k}: a number above 0, at most {hi}, not {_val(v)}")
    for p in sorted(set(pools_used)):
        if p not in pools:
            reasons.append(f"machine.json pools: no pool {_val(p)}, which a job runs in")
    pr = data.get("priorities", ["default"])
    if (not isinstance(pr, list) or not pr or not all(isinstance(x, str) and JOB_NAME.fullmatch(x) for x in pr)
            or len(set(pr)) != len(pr)):
        reasons.append(f"machine.json priorities: a non-empty list of distinct names, not {_val(pr)}")
    if "starvation_min" in data and not _number(data["starvation_min"], 1, TIMEOUT_MAX, whole=True):
        reasons.append(f"machine.json starvation_min: a whole number of minutes in 1..{TIMEOUT_MAX}, not {_val(data['starvation_min'])}")
    return _printable(reasons)


def _no_duplicates(pairs):
    out = {}
    for k, v in pairs:
        if k in out:
            raise ValueError(f"duplicate key {k!r}")
        out[k] = v
    return out


def _load_json(path, label):
    """(data, None), or (None, reason) when the file is not UTF-8 JSON, repeats a key in one
    object, or nests too deep to parse. OSError propagates (IsADirectoryError at once for a
    folder: Windows would refuse its read as PermissionError, which _text retries)."""
    if path.is_dir():
        raise IsADirectoryError(f"{path.as_posix()} is a folder")
    try:
        return json.loads(_text(path), object_pairs_hook=_no_duplicates), None
    except (ValueError, RecursionError) as e:
        return None, f"{label}: not valid JSON ({type(e).__name__}: {e})"


def resolve_job(data, repo, name):
    """The job `name` of a hub.json that passed check_hub, resolved (see load_job)."""
    job = data["jobs"][name]
    cls = CLASSES[job["class"]]
    vector = {k: job.get(k, cls[k]) for k in ("cpu", "ws_gb", "commit_gb", "pool")}
    vector["resources"] = sorted(set(cls["resources"]) | set(job.get("resources", [])))
    env = dict(job.get("env", {}))
    policy = job.get("daemon_policy", "none")
    from_default = ("daemon_policy" not in job and "gate_daemon_default" in data
                    and job["class"] in GATE_CLASSES)
    if from_default:
        policy = data["gate_daemon_default"]
    if policy.startswith("idle:"):
        minutes = int(policy[5:])
        table = job.get("daemon_idle_env", data.get("daemon_idle_env"))
        for var, tpl in table.items():
            value = tpl
            for mark, per in IDLE_MARKS.items():
                value = value.replace(mark, str(minutes * per))
            # appended to the job's own value with a space, as options variables take it
            env[var] = f"{env[var]} {value}" if env.get(var) else value
    result = job.get("result", {"exit_code": True})
    limit = job.get("mem_limit")
    if limit == "auto":
        limit = vector["commit_gb"] + data.get("mem_limit_margin_gb", MEM_MARGIN_GB)
    return {
        "repo": repo, "job": name, "class": job["class"], "backend": job["backend"],
        "cmd": job["cmd"], "checkout": data.get("checkout"), "vector": vector, "env": env,
        "timeout_min": None if job.get("timeout_min") is None else int(job["timeout_min"]),
        "result": {"exit_code": result.get("exit_code", False), "last_line": result.get("last_line")},
        "cleanup": {"container_label": job.get("cleanup", {}).get("container_label", False)},
        "probes": dict(job.get("probes", {})), "daemon_policy": policy,
        "daemon_default": from_default,
        "publish_status": job.get("publish_status", False),
        "ci_role": job.get("ci_role", "portable"),
        "ci_mode": ci_mode(data),
        "defer_after_min": (int(data["ci"]["defer_after_min"])
                            if "defer_after_min" in data.get("ci", {}) else None),
        "schedule": data.get("schedule") is True,
        "mem_limit_bytes": None if limit is None else int(round(limit * GB)),
        "distro": job.get("distro"),
        "backend_limits": None if job["backend"] not in ("docker", "wsl") else {
            "memory_bytes": backend_memory(job, job["class"], data.get("mem_limit_margin_gb", MEM_MARGIN_GB)),
            "cpus": None if isinstance(vector["cpu"], str) else vector["cpu"]},
    }


def ci_mode(data):
    """hub.json's CI mode: None without ci (no routing), local-only when ci has no mode."""
    ci = data.get("ci")
    return None if ci is None else ci.get("mode", "local-only")


def ci_route(mode, role):
    """Where a job of ci_role `role` is checked under CI mode `mode`: preflight, local or cloud
    (the ci paragraph's table)."""
    if role == "preflight":
        return "preflight"
    if mode == "cloud-first" or (mode == "hybrid" and role == "portable"):
        return "cloud"
    return "local"


class NoCiMode(Exception):
    """hub.json has no ci object (exit 3)."""


def checked_hub(repo, home=None):
    """(path, data) of `repo`'s hub.json once it passes config-check's file rules. Raises Usage
    (bad repo), ConfigNotFound (no hub.json), ConfigInvalid, OSError (unreadable)."""
    path, _ = hub_paths(repo, home)
    if not path.exists():
        raise ConfigNotFound(f"NO HUB CONFIG {path.as_posix()}")
    data, bad = _load_json(path, "hub.json")
    reasons = [bad] if bad else check_hub(data, repo)
    if reasons:
        raise ConfigInvalid(reasons)
    return path, data


def ci_plan(repo, home=None):
    """The record `hub ci plan` prints: {t, repo, hub, mode, jobs [{job, ci_role, route}] in name
    order, local, cloud, preflight}. Raises as checked_hub, and NoCiMode without ci."""
    path, data = checked_hub(repo, home)
    mode = ci_mode(data)
    if mode is None:
        raise NoCiMode(f"NO CI MODE {path.as_posix()}")
    jobs = []
    for name in sorted(data["jobs"]):
        role = data["jobs"][name].get("ci_role", "portable")
        jobs.append({"job": name, "ci_role": role, "route": ci_route(mode, role)})
    rec = {"t": _iso(time.time()), "repo": repo, "hub": path.as_posix(), "mode": mode, "jobs": jobs}
    for route in ("local", "cloud", "preflight"):
        rec[route] = sum(1 for j in jobs if j["route"] == route)
    return rec


def preflight_jobs(repo, home=None):
    """(path, the names of `repo`'s jobs whose ci_role is preflight, in name order). Raises as
    checked_hub; ci itself is not required."""
    path, data = checked_hub(repo, home)
    return path, sorted(n for n, j in data["jobs"].items() if j.get("ci_role") == "preflight")


def _ci_plan_lines(rec):
    lines = [f"{j['job']} {j['route']} ({j['ci_role']})" for j in rec["jobs"]]
    lines.append(f"CI PLAN mode={rec['mode']} local={rec['local']} cloud={rec['cloud']} "
                 f"preflight={rec['preflight']}")
    return lines


def cmd_ci(args):
    if args in (["--help"], ["-h"], ["plan", "--help"], ["plan", "-h"]):
        print(help_text("ci"))
        return 0
    use = "hub ci plan --repo R [--json]"
    if not args or args[0] != "plan":
        raise Usage(f"{use}: {'a subcommand is required' if not args else 'unknown subcommand ' + args[0]}")
    opts = _options(args[1:], use, values=("--repo",), flags=("--json",))
    if not opts.get("--repo"):
        raise Usage(f"{use}: --repo is required")
    try:
        rec = ci_plan(opts["--repo"])
    except Usage as e:
        raise Usage(f"{use}: {e}")
    except (ConfigNotFound, NoCiMode) as e:
        print(str(e))
        return 3
    except ConfigInvalid as e:
        for r in e.reasons:
            print(f"  - {r}")
        print("CONFIG FAIL " + "; ".join(e.reasons))
        return 4
    except OSError as e:
        raise Broken(f"ERROR cannot read the hub configuration: {type(e).__name__}: {e}")
    print(json.dumps(rec) if "--json" in opts else "\n".join(_ci_plan_lines(rec)))
    return 0


PUBLISH_USE = "hub publish-status <job> --repo R --record <gate-result.json or its folder> [--publish] [--json]"
STATUS_PREFIX = "local/"          # ci.status_context_prefix when absent
STATUS_JOB_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}")   # a record's job id in a description
GH_TIMEOUT_S = 120                # one `gh api` call gets this long
GH_TAIL = 300                     # characters of gh's stderr kept in a failure line


def record_path(given):
    """The gate-result.json `--record` names: the file in a folder, or the one beside a file
    (verify-pr's rule: gate-result.json itself, gate.txt, or a redirect kept in that folder); a
    path that does not exist is returned as given, so the refusal names it."""
    p = pathlib.Path(given)
    if p.is_dir():
        return p / "gate-result.json"
    return p.parent / "gate-result.json" if p.is_file() else p


def lipok_profile(repo):
    """(the Lipok profile of `repo`, None, False) or (None, why it cannot be used, whether it is
    missing or unreadable): none, unreadable, not a JSON object, or one for another repository.
    publish-status refuses on the reason; the retry rule (run) reads no infra_failures then."""
    L = _lipok()
    try:
        _, prof = L.load_profile(repo)
    except (L.NotFound, L.Broken, OSError) as e:
        why = re.sub(r"^ERROR ", "", str(e))
        return None, f"no Lipok profile for {repo} ({why})", True
    if not isinstance(prof, dict):
        return None, f"the Lipok profile for {repo} is not a JSON object", False
    if prof.get("repo") not in (None, repo):
        return None, f"the Lipok profile is for {prof.get('repo')!r}, not {repo}", False
    return prof, None, False


def publish_refusals(repo, job, data, path):
    """Why `job` of `repo` (its passed hub.json `data`) may not publish the record at `path`:
    (reasons, record). The config gates first (ci, publish_status: no record is read without
    them), then the Lipok profile, then lipok.py's gate_record_failures with head = the record's
    own sha, then the record's job_name and repo, and a job id fit for a status description.
    The record is read once: its bytes (and the output file it names) are copied into a temporary
    folder, gate_record_failures checks that copy, and the returned record is parsed from the same
    bytes, so a file swapped during the check cannot be published in place of the one checked."""
    reasons = []
    if data.get("ci") is None:
        reasons.append("hub.json has no ci object: status publishing is off")
    if data["jobs"][job].get("publish_status") is not True:
        reasons.append(f"job {job} does not have publish_status: true")
    if reasons:
        return reasons, None
    L = _lipok()
    prof, why, missing = lipok_profile(repo)
    if prof is None:
        return _printable([why + (": the gate's current config hash cannot be checked"
                                  if missing else "")]), None
    if not path.is_file():
        return _printable([f"no gate record: {path.as_posix()} is not a file"]), None
    try:
        raw = path.read_bytes()
    except OSError as e:
        return _printable([f"gate record {path.as_posix()} cannot be read: {e}"]), None
    try:
        record = json.loads(raw.decode("utf-8-sig"))
    except (UnicodeDecodeError, ValueError, RecursionError):
        record = None   # gate_record_failures names it
    rec = record if isinstance(record, dict) else {}
    sha = rec.get("sha") if isinstance(rec.get("sha"), str) else ""
    import shutil
    import tempfile
    tmp = pathlib.Path(tempfile.mkdtemp(prefix="lipok-publish-"))
    try:
        (tmp / path.name).write_bytes(raw)
        out = rec.get("output")
        if isinstance(out, str) and out and os.path.basename(out) == out and out not in (".", ".."):
            if (path.parent / out).is_file():
                shutil.copyfile(path.parent / out, tmp / out)
        reasons = [r.replace(tmp.as_posix(), path.parent.as_posix())
                   for r in L.gate_record_failures(tmp / path.name, sha, prof)]
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    if isinstance(rec.get("job_name"), str) and rec["job_name"] != job:
        reasons.append(f"gate record job_name is {rec['job_name']!r}, not {job}")
    if isinstance(rec.get("repo"), str) and rec["repo"] != repo:
        reasons.append(f"gate record repo is {rec['repo']!r}, not {repo}")
    if isinstance(rec.get("job"), str) and not STATUS_JOB_ID.fullmatch(rec["job"]):
        reasons.append(f"gate record job id {rec['job'][:40]!r} is not a plain id (letters, "
                       f"digits, '.', '_', '-'; up to 64)")
    return _printable(reasons), rec


def status_argv(repo, sha, context, description):
    """The gh call that sets commit status `context` on `sha`: gh, or $LIPOK_GH as verify-pr
    runs it (tests)."""
    return shlex.split(os.environ.get("LIPOK_GH") or "gh") + [
        "api", "-X", "POST", f"repos/{repo}/statuses/{sha}", "-f", "state=success",
        "-f", f"context={context}", "-f", f"description={description}"]


def _shown(argv):
    """argv as one line a POSIX shell would split back into the same words."""
    return " ".join(shlex.quote(w) for w in argv)


def cmd_publish_status(args):
    if args in (["--help"], ["-h"]):
        print(help_text("publish-status"))
        return 0
    job, rest = None, []
    i = 0
    while i < len(args):   # the one positional, wherever it stands; values follow their option
        a = args[i]
        if a in ("--repo", "--record") and i + 1 < len(args):
            rest += [a, args[i + 1]]
            i += 2
            continue
        if not a.startswith("-") and job is None:
            job = a
        else:
            rest.append(a)
        i += 1
    opts = _options(rest, PUBLISH_USE, values=("--repo", "--record"), flags=("--publish", "--json"))
    if job is None:
        raise Usage(f"{PUBLISH_USE}: a job is required")
    if not JOB_NAME.fullmatch(job):
        raise Usage(f"{PUBLISH_USE}: job {job!r} is not a job name (letters, digits, - and _)")
    for k in ("--repo", "--record"):
        if not opts.get(k):
            raise Usage(f"{PUBLISH_USE}: {k} is required")
    repo = opts["--repo"]
    try:
        path, data = checked_hub(repo)
    except Usage as e:
        raise Usage(f"{PUBLISH_USE}: {e}")
    except ConfigNotFound as e:
        print(str(e))
        return 3
    except ConfigInvalid as e:
        for r in e.reasons:
            print(f"  - {r}")
        print("CONFIG FAIL " + "; ".join(e.reasons))
        return 4
    except OSError as e:
        raise Broken(f"ERROR cannot read the hub configuration: {type(e).__name__}: {e}")
    if job not in data["jobs"]:
        print(f"NO JOB {job} in {path.as_posix()}")
        return 3
    reasons, rec = publish_refusals(repo, job, data, record_path(opts["--record"]))
    if reasons:
        for r in reasons:
            print(f"  - {r}")
        print("REFUSED " + "; ".join(reasons))
        return 4
    sha = rec["sha"]
    context = data["ci"].get("status_context_prefix", STATUS_PREFIX) + job
    description = f"{rec['job']} config {rec['config']['sha256'][:12]}"
    argv = status_argv(repo, sha, context, description)
    out = {"t": _iso(time.time()), "repo": repo, "job": job, "sha": sha, "context": context,
           "state": "success", "description": description, "argv": argv,
           "published": False}
    if "--publish" in opts:
        import subprocess
        try:
            p = subprocess.run(argv, capture_output=True, text=True, encoding="utf-8",
                               errors="replace", timeout=GH_TIMEOUT_S)
        except (OSError, subprocess.TimeoutExpired) as e:
            print(_printable([f"PUBLISH FAILED {context} {sha[:12]}: cannot run {argv[0]}: "
                              f"{type(e).__name__}: {e}"])[0])
            return 1
        if p.returncode != 0:
            tail = _printable([" ".join((p.stderr or p.stdout or "").split())[-GH_TAIL:]])[0]
            print(f"PUBLISH FAILED {context} {sha[:12]} (gh exit {p.returncode}): {tail}")
            return 1
        out["published"] = True
    if "--json" in opts:
        print(json.dumps(out))
    else:
        print(_shown(argv))
        print(f"{'PUBLISHED' if out['published'] else 'PUBLISH DRY-RUN'} {context} {sha[:12]}")
    return 0


def load_job(repo, job, home=None):
    """The job `job` of `repo`'s hub.json under `home` (default <LIPOK_HOME>), resolved:
    {repo, job, class, backend, cmd, checkout, vector {cpu, ws_gb, commit_gb, pool, resources},
    env, timeout_min, result {exit_code, last_line}, cleanup {container_label}, probes,
    daemon_policy (the job's; else gate_daemon_default for a gate class; else none),
    daemon_default (true when it is gate_daemon_default), publish_status, schedule (hub.json's,
    false when absent), mem_limit_bytes
    (mem_limit in whole bytes, "auto" being commit_gb plus mem_limit_margin_gb; None without
    mem_limit), distro, backend_limits (docker and wsl: {memory_bytes, cpus}; else None)}. The vector is the class's preset with the job's own numbers
    over it; resources are the class's and the job's, sorted. daemon_policy idle:<min> adds the
    job's daemon_idle_env table (else the file's) to env, each template's {min}, {s} and {ms}
    filled in, after the job's own value of that variable when it has one. Raises Usage (bad
    repo, a job name that is not a string), ConfigNotFound (no hub.json, or no such job), ConfigInvalid (the file fails
    config-check), OSError (unreadable). machine.json is not read: pools and budgets are
    checked by config-check and by admission, not here."""
    if not isinstance(job, str):
        raise Usage(f"a job name is a string, not {type(job).__name__}")
    path, data = checked_hub(repo, home)
    if job not in data["jobs"]:
        raise ConfigNotFound(f"NO JOB {job} in {path.as_posix()}")
    return resolve_job(data, repo, job)


def config_check(repo, home=None):
    """The record `hub config-check` prints: {t, repo, hub, machine, jobs, ok, reasons}; jobs maps
    each job of a file that passes to its resolved form. Raises ConfigNotFound with no hub.json."""
    path, mpath = hub_paths(repo, home)
    if not path.exists():
        raise ConfigNotFound(f"NO HUB CONFIG {path.as_posix()}")
    data, bad = _load_json(path, "hub.json")
    reasons = [bad] if bad else check_hub(data, repo)
    jobs = {}
    if not reasons:
        jobs = {n: resolve_job(data, repo, n) for n in data["jobs"]}
    machine = None
    if mpath.exists():
        machine = mpath.as_posix()
        mdata, mbad = _load_json(mpath, "machine.json")
        pools = [j["vector"]["pool"] for j in jobs.values() if j["vector"]["pool"]]
        mreasons = [mbad] if mbad else check_machine(mdata, pools)
        reasons += mreasons or guard_reasons(mdata)
    elif not reasons and data.get("schedule") is True:
        reasons.append(f"schedule: true needs {mpath.as_posix()} (the machine budget)")
    return {"t": _iso(time.time()), "repo": repo, "hub": path.as_posix(), "machine": machine,
            "jobs": jobs, "ok": not reasons, "reasons": reasons}


def guard_reasons(machine):
    """A machine.json guard that no job could ever pass: min_available_gb at or above this
    machine's physical memory (read as `hub sample` reads it; [] when it cannot be read)."""
    floor = (machine.get("guard") or {}).get("min_available_gb")
    if floor is None:
        return []
    try:
        total = (take_sample(interval=0).get("memory") or {}).get("physical_total")
    except Exception:   # a counter API failing: not checked, as admission skips that guard
        return []
    if isinstance(total, (int, float)) and total > 0 and floor >= total / GB:
        return [f"machine.json guard.min_available_gb: {floor:g} is not below this machine's "
                f"physical memory ({total / GB:.1f} GB): no job could ever be admitted"]
    return []


def _config_lines(rec):
    lines = [f"hub.json      {rec['hub']}",
             f"machine.json  {rec['machine'] or 'none (not checked)'}"]
    for n, j in rec["jobs"].items():
        v = j["vector"]
        ws, commit = ("-" if x is None else x for x in (v["ws_gb"], v["commit_gb"]))
        lines.append(f"  {n}: {j['class']} on {j['backend']}, cpu {v['cpu']} ws {ws} GB "
                     f"commit {commit} GB, resources {','.join(v['resources']) or '-'}, "
                     f"timeout {j['timeout_min'] or '-'} min, daemon {j['daemon_policy']}"
                     + (" (gate_daemon_default)" if j.get("daemon_default") else "")
                     + (f", memory limit {j['mem_limit_bytes'] / GB:g} GB" if j.get("mem_limit_bytes") else "")
                     + (f", distro {j['distro']}" if j.get("distro") else ""))
    lines += [f"  - {r}" for r in rec["reasons"]]
    lines.append("CONFIG OK" if rec["ok"] else "CONFIG FAIL " + "; ".join(rec["reasons"]))
    return lines


def cmd_config_check(args):
    if args in (["--help"], ["-h"]):
        print(help_text("config-check"))
        return 0
    use = "hub config-check --repo R [--json]"
    repo, as_json = None, False
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--json":
            as_json = True
        elif a == "--repo" or a.startswith("--repo="):
            if repo is not None:
                raise Usage(f"{use}: --repo given twice")
            if a == "--repo":
                if i + 1 >= len(args):
                    raise Usage(f"{use}: --repo needs owner/name")
                i += 1
                repo = args[i]
            else:
                repo = a[len("--repo="):]
        else:
            raise Usage(f"{use}: unknown argument {a}")
        i += 1
    if repo is None:
        raise Usage(f"{use}: --repo is required")
    try:
        hub_paths(repo)
    except Usage as e:
        raise Usage(f"{use}: {e}")
    try:
        rec = config_check(repo)
    except ConfigNotFound as e:
        print(str(e))
        return 3
    except OSError as e:
        raise Broken(f"ERROR cannot read the hub configuration: {type(e).__name__}: {e}")
    print(json.dumps(rec) if as_json else "\n".join(_config_lines(rec)))
    return 0 if rec["ok"] else 4


# --- hub run: record-only (a repository without "schedule": true) -------------------------------

RUN_SCHEMA = 1          # the ledger entry and the history line
HEARTBEAT_S = 30        # the parent rewrites its ledger entry this often (LIPOK_HUB_HEARTBEAT_S)
WS_FIRST_S = 1          # the first working-set sample, after the spawn
WS_SAMPLE_S = 5         # then one every this many seconds, and one at every heartbeat
RUN_EXIT = {"PASS": 0, "FAIL": 4, "RESULT MISMATCH": 4, "TIMEOUT": 5, "KILLED": 6}
RUN_USE = "hub run --repo R --job J [--out DIR] [--priority P] [-- cmd...]"
PREFLIGHT_USE = "hub run --repo R --preflight [--out DIR] [--priority P]"
RUN_LATER = ("--sha-check", "--dirty")   # not built yet
RUN_INNER = ("--job-id", "--control", "--output", "--since")
RUN_RETRY = ("--retry-of", "--retry-reason")   # inner only: the re-run of an infra failure
RETRY_VERDICTS = ("FAIL", "RESULT MISMATCH")   # the verdicts an infra failure is looked for in
_loop_stop = None   # a loop's stop flag (_stop_loop) while it runs; each run's handlers pass a stop on
RUN_JOB_ID = re.compile(r"h-[0-9]{8}-[0-9]{6}-[0-9a-f]{6}")
RES_ID = re.compile(r"r-[0-9]{8}-[0-9]{6}-[0-9a-f]{6}")   # a reservation (reserve)


def _lipok():
    """lipok.py from this file's folder, loaded by path on first use (as _runner loads
    lipok_runner.py): hub run reuses gate-run's helpers rather than copying them."""
    import importlib.util
    if "lipok" in sys.modules:
        return sys.modules["lipok"]
    path = pathlib.Path(__file__).resolve().parent / "lipok.py"
    try:
        spec = importlib.util.spec_from_file_location("lipok", path)
        mod = importlib.util.module_from_spec(spec)
        sys.modules["lipok"] = mod
        spec.loader.exec_module(mod)
        return mod
    except Exception as e:
        sys.modules.pop("lipok", None)
        raise Broken(f"ERROR cannot load {path}: {type(e).__name__}: {e}")


def _env_seconds(name, default):
    """A test knob in seconds from the environment: unset or empty gives `default`."""
    import math
    v = os.environ.get(name, "")
    if v == "":
        return default
    try:
        s = float(v)
    except ValueError:
        s = float("nan")
    if not (math.isfinite(s) and s > 0):
        raise Usage(f"{name} must be a number of seconds above 0, got {v!r}")
    return s


def run_verdict(result, stopped, timed_out, code, last):
    """The verdict by the job's result rule: KILLED, then TIMEOUT; no exit code (the job could not
    start) is FAIL; otherwise each signal the rule names (exit_code: the code is 0; last_line:
    the last non-blank output line equals it) is checked: all pass PASS, all fail FAIL, a split
    RESULT MISMATCH (a failure)."""
    if stopped:
        return "KILLED"
    if timed_out:
        return "TIMEOUT"
    if code is None:
        return "FAIL"
    checks = []
    if result.get("exit_code") or result.get("last_line") is None:
        checks.append(code == 0)
    if result.get("last_line") is not None:
        checks.append(last == result["last_line"].strip())
    if all(checks):
        return "PASS"
    return "FAIL" if not any(checks) else "RESULT MISMATCH"


def infra_patterns(repo):
    """The Lipok profile's infra_failures for `repo`: its one-line, non-blank strings, in the
    profile's order (one that is not UTF-8, a lone surrogate, is left out too). No profile (none,
    unreadable, another repository's), no list, or anything else in its place gives []: nothing
    is an infrastructure failure then."""
    prof, _, _ = lipok_profile(repo)
    found = prof.get("infra_failures") if prof is not None else None
    return [p for p in found if _line(p) and _utf8(p)] if isinstance(found, list) else []


def _utf8(text):
    """Whether `text` encodes as UTF-8 (a lone surrogate, valid in JSON, does not)."""
    try:
        text.encode("utf-8")
        return True
    except UnicodeError:
        return False


def infra_match(output, patterns, chunk=1 << 20):
    """The first of `patterns` (profile order) that occurs in the file `output` as a plain
    substring of its UTF-8 bytes, or None (also when the file cannot be read). The file is read
    in chunks that overlap by the longest pattern, so no occurrence is missed at a boundary."""
    if not patterns:
        return None
    wanted = [(p, p.encode("utf-8")) for p in patterns]
    keep = max(len(b) for _, b in wanted) - 1
    seen = set()
    try:
        with open(output, "rb") as f:
            tail = b""
            while True:
                block = f.read(chunk)
                if not block:
                    break
                window = tail + block
                seen.update(p for p, b in wanted if b in window)
                tail = window[-keep:] if keep else b""
    except OSError:
        return None
    return next((p for p, _ in wanted if p in seen), None)


def retry_mark(job, verdict, reason, output, retry=None):
    """The history line's retry key (architecture section 5, "Retries"), as {"retry": ...} or {}.
    Only for a hub.json with ci: the re-run (`retry` = {reason, of}) is {reason, attempt: 2, of};
    a first run that ended FAIL or RESULT MISMATCH by its own exit (reason exit: not a timeout, a
    stop or the memory limit) is {reason: "infra: <pattern>", attempt: 1} when its output holds
    one of the profile's infra_failures, else "none" (a code failure: never re-run). Any other
    end, or no ci, has no key."""
    if job.get("ci_mode") is None:
        return {}
    if retry is not None:
        return {"retry": {"reason": retry["reason"], "attempt": 2, "of": retry["of"]}}
    if verdict not in RETRY_VERDICTS or reason != "exit":
        return {}
    p = infra_match(output, infra_patterns(job["repo"]))
    return {"retry": {"reason": f"infra: {p}", "attempt": 1} if p is not None else "none"}


def tree_working_set(table, pid, members=None):
    """The private working set (the working set where that is unread) summed over process `pid`,
    its descendants in `table` and, when `members` (a dict pid -> start the caller keeps between
    samples) is given, every process an earlier sample saw in the tree that still runs with the
    same start, and its descendants: a daemon whose launching parent exited is still counted.
    None when none of them is in `table` or nothing could be read."""
    tree = Tree(table)
    roots = [r for r in table if r["pid"] == pid]
    if members:
        roots += [r for r in table if r["pid"] in members and members[r["pid"]] == r.get("start")]
    rows, seen = [], set()
    for root in roots:
        for r in tree.subtree(root):
            if r["pid"] not in seen:
                seen.add(r["pid"])
                rows.append(r)
    if members is not None:
        members.update((r["pid"], r.get("start")) for r in rows)
    vals = [r["private_ws"] if r.get("private_ws") is not None else r.get("ws") for r in rows]
    vals = [v for v in vals if v is not None]
    return sum(vals) if vals else None


def _head_sha(cwd):
    """`git rev-parse HEAD` in `cwd`, or None outside a repository (or without git)."""
    import subprocess
    try:
        r = subprocess.run(["git", "rev-parse", "HEAD"], cwd=cwd, capture_output=True, timeout=30,
                           stdin=subprocess.DEVNULL, env=dict(os.environ, GIT_OPTIONAL_LOCKS="0"))
    except (OSError, subprocess.TimeoutExpired):
        return None
    sha = r.stdout.decode("utf-8", "replace").strip()
    return sha if r.returncode == 0 and re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", sha) else None


def _say(line):
    print(line, file=sys.stderr, flush=True)


def _run_args(args):
    """(options, inner, cmd) of `hub run`; Usage on anything else."""
    cmd = None
    if "--" in args:
        i = args.index("--")
        args, cmd = args[:i], args[i + 1:]
        if not cmd:
            raise Usage(f"{RUN_USE}: nothing after --")
    names = ("--repo", "--job", "--out", "--priority") + RUN_INNER + RUN_RETRY
    opts, inner, i = {}, False, 0
    while i < len(args):
        a = args[i]
        key, eq, val = a.partition("=")
        if a == "--inner":
            inner = True
        elif a == "--preflight":
            if a in opts:
                raise Usage(f"{PREFLIGHT_USE}: --preflight given twice")
            opts[a] = True
        elif key in names:
            if key in opts:
                raise Usage(f"{RUN_USE}: {key} given twice")
            if not eq:
                if i + 1 >= len(args):
                    raise Usage(f"{RUN_USE}: {key} needs a value")
                i += 1
                val = args[i]
            opts[key] = val
        elif key in RUN_LATER:
            raise Usage(f"{RUN_USE}: {key} is not built yet")
        else:
            raise Usage(f"{RUN_USE}: unknown argument {a}")
        i += 1
    if not opts.get("--repo"):
        raise Usage(f"{RUN_USE}: --repo is required")
    if opts.get("--preflight"):
        given = [k for k in RUN_INNER + RUN_RETRY if k in opts]
        clash = ("--job" if "--job" in opts else "-- cmd..." if cmd is not None
                 else "--inner" if inner else given[0] if given else None)
        if clash:
            raise Usage(f"{PREFLIGHT_USE}: --preflight takes no {clash}")
        try:
            hub_paths(opts["--repo"])
        except Usage as e:
            raise Usage(f"{PREFLIGHT_USE}: {e}")
        if "--out" in opts and not opts["--out"]:
            raise Usage(f"{PREFLIGHT_USE}: --out needs a folder")
        if "--priority" in opts and not JOB_NAME.fullmatch(opts["--priority"]):
            raise Usage(f"{PREFLIGHT_USE}: --priority is a name (letters, digits, - and _), got {_val(opts['--priority'])}")
        return opts, False, None
    if not opts.get("--job"):
        raise Usage(f"{RUN_USE}: --job is required")
    given = [k for k in RUN_INNER if opts.get(k)]
    if (inner and len(given) < len(RUN_INNER)) or (not inner and any(k in opts for k in RUN_INNER)):
        raise Usage(RUN_USE)
    retry = [k for k in RUN_RETRY if k in opts]
    if retry and (not inner or len(retry) < len(RUN_RETRY)
                  or not RUN_JOB_ID.fullmatch(opts["--retry-of"])
                  or not _line(opts["--retry-reason"])
                  or not opts["--retry-reason"].startswith("infra: ")):
        raise Usage(RUN_USE)
    try:
        hub_paths(opts["--repo"])
    except Usage as e:
        raise Usage(f"{RUN_USE}: {e}")
    if not JOB_NAME.fullmatch(opts["--job"]):
        raise Usage(f"{RUN_USE}: --job is letters, digits, - and _, got {_val(opts['--job'])}")
    if "--out" in opts and not opts["--out"]:
        raise Usage(f"{RUN_USE}: --out needs a folder")
    if "--priority" in opts and not JOB_NAME.fullmatch(opts["--priority"]):
        raise Usage(f"{RUN_USE}: --priority is a name (letters, digits, - and _), got {_val(opts['--priority'])}")
    if inner:
        try:
            since = float(opts["--since"])
        except ValueError:
            since = float("nan")
        if since != since or since in (float("inf"), float("-inf")) \
                or not RUN_JOB_ID.fullmatch(opts["--job-id"]):
            raise Usage(RUN_USE)
    return opts, inner, cmd


def cmd_run(args):
    if args in (["--help"], ["-h"]):
        print(help_text("run"))
        return 0
    opts, inner, cmd = _run_args(args)
    if opts.get("--preflight"):
        return run_preflight(opts)
    return _run_one(opts, inner, cmd)


def run_preflight(opts):
    """`hub run --repo R --preflight`: each preflight job in name order through _run_one, as
    `--job <job>` with the same --out and --priority; stops at the first run that is not PASS, or
    at the first stop request (during a run or between two), exit 6."""
    with _stop_loop() as stop:
        return _preflight(opts, stop)


def _preflight(opts, stop):
    repo = opts["--repo"]
    try:
        path, names = preflight_jobs(repo)
    except ConfigNotFound as e:
        print(str(e))
        return 3
    except ConfigInvalid as e:
        for r in e.reasons:
            print(f"  - {r}")
        print("CONFIG FAIL " + "; ".join(e.reasons))
        return 4
    except OSError as e:
        raise Broken(f"ERROR cannot read the hub configuration: {type(e).__name__}: {e}")
    if not names:
        print(f"NO PREFLIGHT JOBS {path.as_posix()}")
        return 3
    for name in names:
        one = {"--repo": repo, "--job": name}
        one.update({k: opts[k] for k in ("--out", "--priority") if k in opts})
        ids = []
        try:
            rc = _run_one(one, False, None, ids)
        except Usage as e:
            print(f"USAGE {e}")
            rc = 2
        except Broken as e:
            print(str(e))
            rc = 1
        sys.stdout.flush()
        rec = _history_of(lipok_home() / "hub", ids[-1]) if ids else None
        verdict = rec.get("verdict") if rec else None
        # a verdict is named only when the exit code says the same (lock run can fail after an
        # inner run wrote PASS); a run that exits 0 without a PASS line exits 1
        agrees = verdict is not None and RUN_EXIT.get(verdict) == rc
        if stop[0]:   # caught during this run (or by it, after its job ended): no next job
            print(f"PREFLIGHT STOPPED {name} {verdict if agrees else 'NOT RECORDED'}")
            return 6
        if rc != 0 or verdict != "PASS":
            print(f"PREFLIGHT FAIL {name} {verdict if agrees else 'NOT RECORDED'}")
            return rc if rc != 0 else 1
    print(f"PREFLIGHT PASS {len(names)}")
    return 0


def _run_one(opts, inner, cmd, ids=None):
    """One `hub run --job`: `ids`, when given, gets the job id the run takes (none when it is
    refused before it has one)."""
    repo, name = opts["--repo"], opts["--job"]
    try:
        job = load_job(repo, name)
    except ConfigNotFound as e:
        print(str(e))
        return 3
    except ConfigInvalid as e:
        for r in e.reasons:
            print(f"  - {r}")
        print("CONFIG FAIL " + "; ".join(e.reasons))
        return 4
    except OSError as e:
        raise Broken(f"ERROR cannot read the hub configuration: {type(e).__name__}: {e}")
    here = "windows" if os.name == "nt" else "posix"
    if job["backend"] == "wsl" and here != "windows":
        print(f"REFUSED job {name} runs on the wsl backend, which needs wsl.exe (Windows); "
              f"this machine's is {here}")
        return 4
    if job["backend"] not in MACHINE_BACKENDS[here]:
        print(f"REFUSED job {name} runs on the {job['backend']} backend; this machine's is {here}")
        return 4
    # Nothing is expanded (no shell), so `"GH_TOKEN": "$GH_TOKEN"` would replace the inherited
    # token with that text: refused. The caller's environment reaches the job anyway.
    refs = sorted(n for n, v in job["env"].items() if REFERENCE.search(v))
    if refs:
        print(f"REFUSED job {name} env {', '.join(refs)}: a reference ($VAR, %VAR%, ...) would "
              f"reach the job as literal text; hub run expands nothing, and the job inherits "
              f"the caller's environment")
        return 4
    out = os.path.abspath(opts["--out"]) if opts.get("--out") else None
    try:
        words = list(cmd) if cmd is not None else shlex.split(job["cmd"])
    except ValueError as e:
        print(f"REFUSED the cmd of job {name} cannot be split: {e}")
        return 4
    if not words:
        print(f"REFUSED the cmd of job {name} is empty")
        return 4
    problems = docker_cmd_problems(words) if job["backend"] == "docker" else []
    if problems:
        print(f"REFUSED job {name} runs on the docker backend: {'; '.join(problems)}")
        return 4
    if out is None and any("<out>" in w for w in words):
        raise Usage(f"{RUN_USE}: the command names <out>; give --out DIR")
    L, cwd = _lipok(), os.getcwd()
    # gate-run's rules: split first, then <out> inside each word; on Windows the program is
    # found as gate-run finds it (CreateProcess would take System32's bash, WSL's, first). A wsl
    # job's words are run inside the distro: backend_argv puts wsl.exe in front of them.
    argv = [w.replace("<out>", out) for w in words] if out else words
    if os.name == "nt" and job["backend"] != "wsl":
        argv[0] = L.gate_program(argv[0], cwd)
    timeout_s = None if job["timeout_min"] is None else job["timeout_min"] * 60
    timeout_s = _env_seconds("LIPOK_HUB_TIMEOUT_S", timeout_s)
    heartbeat_s = _env_seconds("LIPOK_HUB_HEARTBEAT_S", HEARTBEAT_S)
    machine, priority = None, opts.get("--priority")
    adhoc = None if cmd is None else hashlib_sha256(json.dumps(list(cmd)))
    if job["schedule"] and not inner:
        try:
            machine = load_machine(job)
        except ConfigInvalid as e:
            for r in e.reasons:
                print(f"  - {r}")
            print("CONFIG FAIL " + "; ".join(e.reasons))
            return 4
        except OSError as e:
            raise Broken(f"ERROR cannot read the hub configuration: {type(e).__name__}: {e}")
        ranks = machine.get("priorities", [])
        if priority is not None and priority not in ranks:
            print(f"REFUSED priority {priority} is not one of machine.json priorities "
                  f"({', '.join(ranks) or 'none listed'})")
            return 4
        never = never_fits(job["vector"], machine, _live_counters(machine))
        if never:
            print(f"REFUSED job {name} can never be admitted: {never}")
            return 4
    elif priority is not None and not inner:
        _say(f"WARNING --priority {priority} is ignored: a record-only run (no \"schedule\": true in "
             f"hub.json) never waits for the machine")
    if not inner and job["ci_mode"] is not None and ci_route(job["ci_mode"], job["ci_role"]) == "cloud":
        _say(f"HUB RUN ci: job {name} is left to cloud CI in mode {job['ci_mode']}")
    defer = defer_after(job, machine)
    try:
        if inner:
            retry = ({"reason": opts["--retry-reason"], "of": opts["--retry-of"]}
                     if "--retry-of" in opts else None)
            return run_job(job, argv, opts["--output"], opts["--job-id"], opts["--control"],
                           float(opts["--since"]), timeout_s, heartbeat_s, adhoc=adhoc,
                           retry=retry)
        ids = [] if ids is None else ids

        def attempt(retry=None):
            if machine is not None:
                return _run_scheduled(job, name, out, argv, timeout_s, heartbeat_s, machine,
                                      priority, adhoc, ids, retry, defer)
            return _run_new(job, name, repo, out, cmd, argv, timeout_s, heartbeat_s, adhoc, ids,
                            retry)
        if job["ci_mode"] is None:   # no ci: no classification and no re-run
            return attempt()
        return run_with_retry(name, ids, attempt, os.path.join(out, f"{name}.txt") if out else None)
    except OSError as e:
        raise Broken(f"ERROR {type(e).__name__}: {e}")


def _pass_stop(stop):
    """Hand a stop request that `stop` (a run's own flag, from its own signal handlers) caught on
    to the loop's flag (_stop_loop), when a loop runs: a request that came after the run had ended
    its job (while it wrote its history line or echoed its output) still prevents the re-run, and
    ends run --preflight."""
    if _loop_stop is not None and stop and stop[0]:
        _loop_stop[0] = _loop_stop[0] or stop[0]


def _seed_stop():
    """A run's first stop flag: what the loop's flag caught before the run set its own handlers
    (0 outside a loop), so that run is stopped before it spawns."""
    return _loop_stop[0] if _loop_stop is not None else 0


class _stop_loop:
    """`with _stop_loop() as stop:` the stop flag of a loop of runs (run --preflight,
    run_with_retry): SIGINT, SIGTERM, SIGHUP and Ctrl-Break set it instead of raising, between the
    runs too, and each run passes on what its own handlers caught (_pass_stop). Nested, the inner
    loop shares the outer one's flag and handlers."""

    def __enter__(self):
        global _loop_stop
        self.owner = _loop_stop is None
        if self.owner:
            self.L = _lipok()
            _loop_stop = [0]
            self.old = self.L.gate_stop_signals(_loop_stop)
        return _loop_stop

    def __exit__(self, *exc):
        global _loop_stop
        if self.owner:
            _loop_stop = None
            self.L.gate_restore_signals(self.old)
        return False


def keep_first_output(output):
    """Before the re-run of a run whose output is `output` (DIR/<job>.txt with --out): move it to
    DIR/<job>.attempt1.txt (replacing an older one), so the re-run does not overwrite it. Returns
    the kept path, or raises OSError."""
    root, ext = os.path.splitext(output)
    kept = f"{root}.attempt1{ext}"
    os.replace(output, kept)
    return kept


def run_with_retry(name, ids, attempt, output=None):
    """The retry rule of a hub.json with ci: `attempt(retry=None)` runs the job once (a new job id
    in `ids`); when that run's history line says {attempt: 1} (an infra failure, retry_mark), it
    runs once more as attempt({reason, of: the first job id}) after one stderr line, and the
    second run's exit code is the result. `output`, when given (--out), is the first run's
    output file: kept (keep_first_output) before the re-run; when it cannot be kept, no re-run.
    A code failure, any other verdict, a run with no history line, or a stop request (SIGINT,
    SIGTERM, SIGHUP, Ctrl-Break) that reached this process during or between the two runs: no
    re-run. A second infra failure is not run again."""
    with _stop_loop() as stop:
        rc = attempt()
        first = ids[-1] if ids else None
        rec = _history_of(lipok_home() / "hub", first) if first else None
        mark = rec.get("retry") if rec else None
        if not (isinstance(mark, dict) and mark.get("attempt") == 1
                and isinstance(mark.get("reason"), str) and mark["reason"].startswith("infra: ")):
            return rc
        if stop[0]:
            _say(f"HUB RUN retry {name}: stopped before the re-run of job {first}")
            return rc
        if output is not None and os.path.exists(output):
            try:
                kept = keep_first_output(output)
            except OSError as e:
                _say(f"HUB RUN retry {name}: cannot keep the output of job {first} "
                     f"({pathlib.Path(output).as_posix()}: {type(e).__name__}: {e}); no re-run")
                return rc
            _say(f"HUB RUN retry {name}: the output of job {first} is kept as "
                 f"{pathlib.Path(kept).as_posix()}")
        _say(f'HUB RUN retry {name}: infrastructure failure "{mark["reason"][len("infra: "):]}" '
             f'(attempt 2)')
        return attempt({"reason": mark["reason"], "of": first})


def hashlib_sha256(text):
    """The sha256 hex digest of `text` (UTF-8): the cmd_hash of an ad-hoc run."""
    import hashlib
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def _run_new(job, name, repo, out, cmd, argv, timeout_s, heartbeat_s, adhoc=None, ids=None,
             retry=None):
    """A new run: its job id (added to `ids` when given); under lock run when the job names
    resources. `retry` ({reason, of}) marks the re-run of an infra failure (run_with_retry)."""
    job_id = _new_id("h")
    if ids is not None:
        ids.append(job_id)
    if out:
        os.makedirs(out, exist_ok=True)
    if job["vector"]["resources"]:
        return _run_locked(repo, name, out, cmd, job_id, job["vector"]["resources"], retry)
    import shutil
    import tempfile
    control = tempfile.mkdtemp(prefix="lipok-hub-run-")
    try:
        output = os.path.join(out, f"{name}.txt") if out else os.path.join(control, "output.txt")
        return run_job(job, argv, output, job_id, None, time.time(), timeout_s, heartbeat_s,
                       adhoc=adhoc, retry=retry)
    finally:
        shutil.rmtree(control, ignore_errors=True)


def _run_locked(repo, name, out, cmd, job_id, res, retry=None):
    """Re-enter hub run under `lipok.py lock run <resources>`, as gate-run re-enters itself
    (lipok.py gate_run_locked): the locks are taken all or none and released by lock run on every
    exit; the inner run writes the ledger and the history while they are held. A stop request
    reaches the inner run as a file in `control`; the inner run's stdout (the job's output) is
    printed after lock run has exited, so the job's last line stays the last line."""
    import shutil
    import subprocess
    import tempfile
    L = _lipok()
    me = str(pathlib.Path(__file__).resolve())
    control = tempfile.mkdtemp(prefix="lipok-hub-run-")
    stop_file, started = os.path.join(control, "stop"), os.path.join(control, "started")
    output = os.path.join(out, f"{name}.txt") if out else os.path.join(control, "output.txt")
    inner = ([sys.executable, "-I", me, "run", "--repo", repo, "--job", name, "--inner",
              "--job-id", job_id, "--control", control, "--output", output,
              "--since", repr(time.time())] + (["--out", out] if out else [])
             + (["--retry-of", retry["of"], "--retry-reason", retry["reason"]] if retry else [])
             + (["--", *cmd] if cmd is not None else []))
    lock = [sys.executable, "-I", str(pathlib.Path(L.__file__).resolve()), "lock", "run",
            ",".join(res), "--holder", f"hub/{job_id}", "--repo", repo, "--"] + inner
    stop = [_seed_stop()]
    old = L.gate_stop_signals(stop)
    stop[0] = stop[0] or _seed_stop()   # one that reached the loop's handler meanwhile
    told = terminated = False
    try:
        with open(os.path.join(control, "stdout"), "wb") as so:
            # no terminal or console signal reaches lock run or the inner run: every stop request
            # comes through this process (a new session; on Windows a new group, no console)
            if os.name == "nt":
                p = subprocess.Popen(lock, stdout=so, stdin=subprocess.DEVNULL,
                                     creationflags=0x200 | 0x08000000)
            else:
                p = subprocess.Popen(lock, stdout=so, stdin=subprocess.DEVNULL,
                                     start_new_session=True)
        while True:
            try:
                rc = p.wait(timeout=0.2)
                break
            except subprocess.TimeoutExpired:
                if stop[0] and not told:
                    told = True
                    pathlib.Path(stop_file).write_text("stop\n", encoding="utf-8")
                    if not os.path.exists(started):   # still waiting for a lock: end the wait
                        p.terminate()
                        terminated = True
        ran = os.path.exists(started)
        if not (ran and terminated and os.name == "nt"):   # that inner run still runs
            sys.stdout.flush()
            with open(os.path.join(control, "stdout"), "rb") as f:
                shutil.copyfileobj(f, sys.stdout.buffer)
            sys.stdout.flush()
    finally:
        L.gate_restore_signals(old)
        _pass_stop(stop)
        if not (terminated and os.name == "nt"):   # gate-run's rule: an inner run may read it
            shutil.rmtree(control, ignore_errors=True)
    if not ran:
        print(f"HUB RUN job {job_id} did not start (lock run exit {rc})")
        return 4
    if terminated and os.name == "nt":   # started as lock run was ended: it reads the stop file
        _say(f"HUB RUN job {job_id} was stopped as it started; it records KILLED itself")
        return RUN_EXIT["KILLED"]
    if rc not in RUN_EXIT.values() and rc != 1:   # lock run's own code, or 128+N: the run was
        return RUN_EXIT["KILLED"] if told else RUN_EXIT["FAIL"]   # stopped as it started
    return rc


def _reaped_cpu(pid, pid_start):
    """Linux: CPU seconds of an exited root still kept as a zombie (lipok_runner's wait keeps it
    with WNOWAIT until kill_tree reaps it), its own time plus the time of the children it reaped
    (utime, stime, cutime, cstime of /proc/<pid>/stat). None elsewhere, or when the pid is not
    that zombie. lipok_runner.usage skips a zombie, so without this a job that exits between two
    readings would record the CPU of none of the processes that ended."""
    try:
        with open(f"/proc/{pid}/stat", "rb") as f:
            raw = f.read().decode("ascii", "replace")
        fields = raw[raw.rindex(")") + 2:].split()
        if fields[0] != "Z" or int(fields[19]) != pid_start:
            return None
        return sum(int(x) for x in fields[11:15]) / os.sysconf("SC_CLK_TCK")
    except (OSError, ValueError, IndexError, AttributeError):
        return None


def _last_line(path, tail=1 << 20):
    """The last non-blank line of the file at `path`, stripped, read from its last `tail` bytes."""
    with open(path, "rb") as f:
        f.seek(0, os.SEEK_END)
        size = f.tell()
        f.seek(max(0, size - tail))
        lines = [l.strip() for l in f.read().decode("utf-8", "replace").splitlines() if l.strip()]
    return lines[-1] if lines else ""


# --- hub run under admission (hub.json "schedule": true) -----------------------------------------

ADMIT_STALE_S = 120     # admit.lock older than this is taken over (lipok.py file_lock's rule)
REAP_STALE_S = 120      # a reservation or a hub lock is reaped only with a heartbeat this old
ADMIT_POLL_S = 15       # a waiting job tries again after ADMIT_POLL_S..2*ADMIT_POLL_S seconds
QUEUE_QUIET_S = 300     # a queue entry whose owner is not provably alive is dropped this stale
STARVATION_MIN = 20     # machine.json starvation_min when absent (architecture section 1)
DEFER_HISTORY_N = 20    # a wait estimate takes the median duration of a class's newest lines
DEFER_HISTORY_MONTHS = 3   # read from the newest this many month files of the history at most
CRASH_POINTS = ("after-lock", "after-ledger", "after-start", "after-end")   # LIPOK_HUB_TEST_CRASH
DIMENSIONS = ("cpu", "ws_gb", "commit_gb")
GB = 1024 ** 3


class _Stopped(Exception):
    """A stop request arrived while hub run waited for admit.lock."""


def _crash(point):
    """Test knob: LIPOK_HUB_TEST_CRASH=<point> ends this process at that point of admission or of
    the run at once (os._exit: no finally, no cleanup), as a kill would."""
    if os.environ.get("LIPOK_HUB_TEST_CRASH") == point:
        sys.stdout.flush()
        sys.stderr.flush()
        os._exit(70)


def admit_lock(path, stale_s, stopped=lambda: False):
    """lipok.py file_lock's rule for <LIPOK_HOME>/hub/admit.lock (created with O_EXCL, taken over
    when older than `stale_s`), with an owner token: the context yields (owned, took_over), where
    owned() says whether the file still holds this holder's token. The file is removed on exit only
    while it does, so a holder that was taken over never removes its successor's lock."""
    import contextlib

    @contextlib.contextmanager
    def held():
        token = f"{os.getpid()} {_iso(time.time())} {os.urandom(6).hex()}\n"
        path.parent.mkdir(parents=True, exist_ok=True)
        took_over, refused = False, None
        while True:
            if stopped():
                raise _Stopped()
            try:
                fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
                try:
                    os.write(fd, token.encode("utf-8"))
                finally:
                    os.close(fd)
                break
            except (FileExistsError, PermissionError) as e:
                # PermissionError: Windows, while another process is deleting the file; for a
                # minute with no file there at all, the folder refuses it (read-only): give up
                if isinstance(e, PermissionError) and not path.exists():
                    refused = refused or time.time()
                    if time.time() - refused > 60:
                        raise
                else:
                    refused = None
                try:
                    if time.time() - path.stat().st_mtime > stale_s:
                        path.unlink()
                        took_over = True
                        continue
                except (FileNotFoundError, PermissionError):
                    pass
                time.sleep(0.02)

        def owned():
            try:
                return _text(path) == token
            except (OSError, ValueError):
                return False
        try:
            yield owned, took_over
        finally:
            if owned():
                for _ in range(100):
                    try:
                        path.unlink()
                        break
                    except FileNotFoundError:
                        break
                    except PermissionError:
                        time.sleep(0.05)
    return held()


def _unlink(path):
    """Remove a file, retrying for a moment while Windows refuses it (another process, a survey
    or a reader, has it open), as run_job removes its ledger entry; FileNotFoundError is done."""
    for i in range(100):
        try:
            path.unlink()
            return
        except FileNotFoundError:
            return
        except PermissionError:
            if i == 99:
                raise
            time.sleep(0.05)


def _record(path):
    """(text, dict) of a JSON record file, or (None, None) when it is missing, unreadable or not
    a JSON object."""
    try:
        text = _text(path)
        data = json.loads(text)
    except (OSError, ValueError):
        return None, None
    return (text, data) if isinstance(data, dict) else (None, None)


def _stale(stamp, now, limit):
    t = _epoch(stamp) if isinstance(stamp, str) else None
    return t is not None and now - t > limit


def entry_dead(m, runner, space):
    """True only on proof that a ledger entry's owner is gone: hub run's process (owner) is dead
    and, once the job was spawned, so is its root (pid). Dead means the pid is gone or carries
    another creation time, in this pid_space (liveness); unknown is never dead."""
    owner = m.get("owner") if isinstance(m.get("owner"), dict) else {}
    a = liveness({"pid": owner.get("pid"), "pid_start": owner.get("pid_start"),
                  "pid_space": m.get("pid_space")}, runner, space)
    if a != "dead":
        return False
    if m.get("pid") is None:
        return True
    return liveness({"pid": m.get("pid"), "pid_start": m.get("pid_start"),
                     "pid_space": m.get("pid_space")}, runner, space) == "dead"


def _lock_dirs(locks):
    try:
        return sorted(d for d in locks.iterdir() if d.is_dir() and not d.name.startswith("."))
    except OSError:
        return []


def survey(home, now, runner, space, stale_s):
    """Read before admit.lock is taken, since process_start may start `ps` on a POSIX without
    /proc: (reapable, droppable), the exact texts of the ledger entries and hub lock meta.json files
    whose owner is provably dead (entry_dead; owner_state for a lock) with a heartbeat older than
    `stale_s`, and of the queue entries whose owner is provably dead, or not provably alive and
    quiet for QUEUE_QUIET_S. A reservation, and a reservation's lock, needs only the stale
    heartbeat: it has no process to prove dead. A dead identity never comes back, and a file whose
    text is unchanged has the same heartbeat, so admission acts on a file only while its text is
    still one of these."""
    hub = home / "hub"
    reapable, droppable = set(), set()
    for p in sorted((hub / "ledger").glob("*.json")):
        text, m = _record(p)
        if m is None or not _stale(m.get("heartbeat"), now, stale_s):
            continue
        if is_reservation(m) or entry_dead(m, runner, space):
            reapable.add(text)
    for d in _lock_dirs(home / "locks"):
        text, m = _record(d / "meta.json")
        if m is None or not isinstance(m.get("job"), str) or not _stale(m.get("heartbeat"), now, stale_s):
            continue
        if m.get("reservation") is True or owner_state(m, runner, space)[0] == "dead":
            reapable.add(text)
    for p in sorted((hub / "queue").glob("*.json")):
        text, q = _record(p)
        if q is not None and not waiter_kept(q, runner, space, now):
            droppable.add(text)
    return reapable, droppable


def waiter_kept(q, runner, space, now):
    """False when admission drops queue entry `q`: its owner (pid, pid_start, pid_space) is
    provably dead, or not provably alive and its heartbeat is missing or older than QUEUE_QUIET_S.
    True while the entry waits. Report only; lipok_watch reads a lane's queued job by this rule."""
    state = liveness({"pid": q.get("pid"), "pid_start": q.get("pid_start"),
                      "pid_space": q.get("pid_space")}, runner, space)
    quiet = not isinstance(q.get("heartbeat"), str) or _stale(q["heartbeat"], now, QUEUE_QUIET_S)
    return not (state == "dead" or (state != "alive" and quiet))


def is_reservation(m):
    """True for a ledger entry `reserve` wrote: admitted, reservation true, a reservation id."""
    return (m.get("reservation") is True and m.get("admitted") is True
            and isinstance(m.get("job"), str) and RES_ID.fullmatch(m["job"]) is not None)


def recover_history(hub, m):
    """The history line of a reaped entry whose job was spawned, written from what the entry knew
    and marked "recovered": true; None (nothing written) when it was never spawned, when its id is
    not a job id, or when the month's history already has a line for it."""
    if m.get("pid") is None or not RUN_JOB_ID.fullmatch(str(m.get("job"))):
        return None
    started = m.get("started") if isinstance(m.get("started"), str) else _iso(time.time())
    path = hub / "history" / f"{started[:7]}.jsonl"
    try:
        if f'"job": "{m["job"]}"' in _text(path):
            return None
    except FileNotFoundError:
        pass
    except (OSError, ValueError):   # unreadable: whether it has the line is unknown, so none
        return None
    ended = m.get("ended") or m.get("heartbeat") or started
    t0, t1 = _epoch(m.get("spawned") or started), _epoch(ended)
    duration = m.get("duration_s")
    if duration is None:
        duration = float(max(0, t1 - t0)) if t0 is not None and t1 is not None else 0.0
    rec = {"schema": RUN_SCHEMA, "job": m["job"], "repo": m.get("repo"), "job_name": m.get("job_name"),
           "class": m.get("class"), "wait_s": m.get("wait_s", 0), "started": started, "ended": ended,
           "duration_s": duration, "cpu_s": m.get("cpu_s", 0.0), "peak_commit": m.get("peak_commit"),
           "peak_ws": m.get("peak_ws"), "exit": m.get("exit"), "verdict": m.get("verdict") or "KILLED",
           "sha": m.get("sha"), "reason": m.get("reason") or "parent-died", "recovered": True}
    if m.get("adhoc") is True:
        rec.update(adhoc=True, cmd_hash=m.get("cmd_hash"))
    for k in ("mem_limit", "backend_limit", "retry", "offer"):
        if isinstance(m.get(k), dict):
            rec[k] = m[k]
    if m.get("retry") == "none":
        rec["retry"] = "none"
    if isinstance(m.get("survivors"), list) and m["survivors"]:
        rec["survivors"] = m["survivors"]
    path.parent.mkdir(parents=True, exist_ok=True)
    append_line(path, json.dumps(rec))
    return rec


def release_hub_locks(L, locks, names, job_id, pid=None):
    """Remove the locks in `names` whose meta.json names job `job_id` (and `pid`, when given); a
    lock without hub metadata, or another job's, is left alone. Returns the names removed."""
    out = []
    for n in names:
        if isinstance(n, str) and LOCK_NAME.fullmatch(n):
            if _remove_hub_lock(L, locks, n, lambda m: m.get("job") == job_id
                                and (pid is None or m.get("pid") == pid)):
                out.append(n)
    return out


def _remove_hub_lock(L, locks, n, check):
    """Remove lock `n` when its meta.json passes check(meta), under lipok.py's per-resource reclaim
    lock (locks/.queue/<n>.reclaim) and read again inside it, so a lock run that has just
    reclaimed and retaken the resource never loses its new lock. True when removed; a reclaim
    lock held by another reclaimer for a second leaves it to the next admission."""
    d = locks / n
    try:
        with L.file_lock(locks / ".queue" / f"{n}.reclaim", timeout=1):
            m = L.read_meta(d) if d.is_dir() else None
            return m is not None and check(m) and L.remove_lock(d)
    except L.Refused:
        return False


def reap(L, home, reapable, say, done=None):
    """Admission step 1, under admit.lock: end every ledger entry and every hub lock whose text is
    in `reapable` (survey). A reaped entry's locks are released when their meta.json names its job;
    a hub lock with no ledger entry for its job (an admission that died before writing one) is
    released by itself. Each reap is a line in locks/broken.log, and a record {kind, id, why}
    appended to `done` when given. Returns the ledger entries left."""
    done = [] if done is None else done
    hub, locks = home / "hub", home / "locks"
    stamp = _iso(time.time())
    left = []

    def log(line):
        locks.mkdir(parents=True, exist_ok=True)
        append_line(locks / "broken.log", f"{stamp} {line}")

    for p in sorted((hub / "ledger").glob("*.json")):
        text, m = _record(p)
        if m is None:   # unknown reservation: counted as the whole machine until someone looks
            left.append({"job": p.name[:-5], "admitted": True, "unreadable": True})
            continue
        if text not in reapable:
            left.append(m)
            continue
        job = str(m.get("job"))
        owner = m.get("owner") if isinstance(m.get("owner"), dict) else {}
        res = is_reservation(m)
        rec = None if res else recover_history(hub, m)
        names = m.get("locks") if isinstance(m.get("locks"), list) else []
        release_hub_locks(L, locks, names, m.get("job"))
        try:
            _unlink(p)
        except OSError as e:   # left for the next admission: same text, and its history is there
            say(f"WARNING cannot remove {p.as_posix()}: {e}")
            continue
        why = (f"heartbeat {m.get('heartbeat')} stopped (a reservation has no process to prove dead)"
               if res else f"owner pid {owner.get('pid')} and job pid {m.get('pid')} dead, "
               f"heartbeat {m.get('heartbeat')}")
        log(f"{'reservation' if res else 'ledger'} {job} reaped by hub: {why}; locks "
            f"{','.join(map(str, names)) or 'none'}" + (" (history recovered)" if rec else ""))
        if res:
            say(f"HUB reaped reservation {job} (heartbeat stopped)")
        else:
            say(f"HUB RUN reaped job {job} (owner dead)" + (", history recovered" if rec else ""))
        done.append({"kind": "reservation" if res else "job", "id": job, "why": why,
                     "locks": [n for n in names if isinstance(n, str)]})
    jobs = {m.get("job") for m in left}
    for d in _lock_dirs(locks):
        text, m = _record(d / "meta.json")
        if m is None or text not in reapable or m.get("job") in jobs:
            continue
        try:
            was = L.read_holder(d)
        except (OSError, L.Broken):
            was = "? (holder unreadable)"
        if _remove_hub_lock(L, locks, d.name, lambda cur: cur == m):
            why = (f"reservation {m.get('job')} has no ledger entry, heartbeat {m.get('heartbeat')}"
                   if m.get("reservation") is True else
                   f"job {m.get('job')} pid {m.get('pid')} dead, heartbeat {m.get('heartbeat')}")
            log(f"{d.name} held by [{was}] reaped by hub: {why}")
            say(f"HUB RUN reaped lock {d.name} of job {m.get('job')} "
                + ("(reservation gone)" if m.get("reservation") is True else "(owner dead)"))
            done.append({"kind": "lock", "id": d.name, "why": why})
    return left


def drop_waiters(hub, droppable, me=None):
    """The live waiters in queue/ (records), after removing every entry whose text is in
    `droppable` (survey) and skipping `me` (a job id). Returns (waiters, dropped ids)."""
    others, dropped = [], []
    for p in sorted((hub / "queue").glob("*.json")):
        text, q = _record(p)
        if q is None or q.get("job") == me:
            continue
        if text in droppable:
            try:
                p.unlink()
                dropped.append(str(q.get("job")))
            except OSError:
                pass
            continue
        others.append(q)
    return others, dropped


def _amount(vector, dim, machine):
    """What a vector reserves of one dimension: "all" is the machine's whole budget; null, or
    anything that is not a number, is 0."""
    x = (vector or {}).get(dim)
    if x == "all":
        return machine[dim]
    return x if isinstance(x, (int, float)) and not isinstance(x, bool) else 0


def never_fits(vector, machine, counters=None):
    """Why a job could never be admitted on this budget (it needs more than the machine or its
    pool has at all, or its ws_gb plus guard.min_available_gb is more than the physical memory in
    `counters`, a take_sample reading), or None."""
    total = ((counters or {}).get("memory") or {}).get("physical_total")
    floor = (machine.get("guard") or {}).get("min_available_gb")
    if floor is not None and isinstance(total, (int, float)) and total > 0:
        need = _amount(vector, "ws_gb", machine)
        if need + floor > total / GB:
            return (f"guard.min_available_gb {floor:g} plus ws_gb {need:g} is more than this "
                    f"machine's physical memory {total / GB:.1f} GB")
    for dim in DIMENSIONS:
        need = _amount(vector, dim, machine)
        if need > machine[dim]:
            return f"{dim} {need:g} is more than the machine budget {machine[dim]:g}"
    pool = vector.get("pool")
    for dim, cap in ((machine.get("pools") or {}).get(pool) or {}).items():
        need = _amount(vector, dim, machine)
        if need > cap:
            return f"{dim} {need:g} is more than pool {pool}'s budget {cap:g}"
    return None


def fit_reason(vector, live, machine, counters):
    """Why `vector` does not fit now, or None: bench closes admission while it runs and needs an
    empty ledger itself; the sum of the live reservations plus the job stays within the budget,
    and within its pool's; the live guard holds with the job's own working set and commit on top
    (counters from take_sample; a counter that could not be read is not checked)."""
    broken = [m for m in live if m.get("unreadable")]
    if broken:
        return f"ledger entry {broken[0]['job']}.json cannot be read: admission waits until it is fixed"
    closing = [m for m in live if "machine" in ((m.get("vector") or {}).get("resources") or [])]
    if closing:
        return f"bench job {closing[0].get('job')} is running: admission is closed"
    if "machine" in vector["resources"] and live:
        return f"bench needs an empty ledger: {len(live)} job(s) running"
    for dim in DIMENSIONS:
        used = sum(_amount(m.get("vector"), dim, machine) for m in live)
        need = _amount(vector, dim, machine)
        if used + need > machine[dim] + 1e-9:
            return f"{dim} {used:g}/{machine[dim]:g} reserved, needs {need:g}"
    pool = vector.get("pool")
    for dim, cap in ((machine.get("pools") or {}).get(pool) or {}).items():
        used = sum(_amount(m.get("vector"), dim, machine) for m in live
                   if (m.get("vector") or {}).get("pool") == pool)
        need = _amount(vector, dim, machine)
        if used + need > cap + 1e-9:
            return f"pool {pool} {dim} {used:g}/{cap:g} reserved, needs {need:g}"
    guard = machine.get("guard") or {}
    mem, com = counters.get("memory") or {}, counters.get("commit") or {}
    if "min_available_gb" in guard and mem.get("available") and mem.get("physical_available") is not None:
        avail, need = mem["physical_available"] / GB, _amount(vector, "ws_gb", machine)
        if avail - need < guard["min_available_gb"]:
            return (f"guard: {avail:.1f} GB available, needs {need:g} GB plus "
                    f"{guard['min_available_gb']:g} GB headroom")
    if "max_commit_pct" in guard and com.get("available") and com.get("limit"):
        need = _amount(vector, "commit_gb", machine) * GB
        pct = (com["total"] + need) * 100 / com["limit"]
        if pct > guard["max_commit_pct"]:
            never = "; it can never hold for this job" if need * 100 / com["limit"] > guard["max_commit_pct"] else ""
            return f"guard: commit would be {pct:.0f}% of its limit, at most {guard['max_commit_pct']:g}%{never}"
    return None


def queue_key(q, priorities):
    """A waiter's place in line: its priority's index in machine.json priorities (none, or one not
    listed, comes after every listed one), then the time it was queued, then its job id."""
    ranks = {p: i for i, p in enumerate(priorities)}
    return (ranks.get(q.get("priority"), len(ranks)), str(q.get("enqueued")), str(q.get("job")))


def queue_ahead(me, others, priorities):
    """The waiters in `others` that come before `me` in line, in line order."""
    mine = queue_key(me, priorities)
    return sorted((q for q in others if queue_key(q, priorities) < mine),
                  key=lambda q: queue_key(q, priorities))


def starvation_s(machine):
    """How long a waiter may be passed: machine.json starvation_min (STARVATION_MIN when absent),
    in seconds; LIPOK_HUB_STARVATION_S (seconds) replaces it, a test knob."""
    return _env_seconds("LIPOK_HUB_STARVATION_S", machine.get("starvation_min", STARVATION_MIN) * 60)


def waiter_fits(q, live, machine, counters, locks):
    """True when waiter `q` would be admitted now on its own: its vector fits the budget, its pool
    and the guard, and none of its resources has a lock folder. A queue entry without a usable
    vector is blocked (it can be passed)."""
    v = q.get("vector")
    if not isinstance(v, dict) or not isinstance(v.get("resources"), list):
        return False
    try:
        if fit_reason(v, live, machine, counters) is not None:
            return False
    except (TypeError, ValueError, KeyError, AttributeError):
        return False
    return not any(isinstance(n, str) and LOCK_NAME.fullmatch(n) and (locks / n).is_dir()
                   for n in v["resources"])


def commit_never(vector, machine, counters):
    """The guard reason when the job's own commit_gb alone is above max_commit_pct of the commit
    limit in `counters` (it can never hold at this limit, whatever runs), else None."""
    guard, com = machine.get("guard") or {}, (counters or {}).get("commit") or {}
    if "max_commit_pct" not in guard or not com.get("available") or not com.get("limit"):
        return None
    need = _amount(vector, "commit_gb", machine) * GB
    if need * 100 / com["limit"] <= guard["max_commit_pct"]:
        return None
    return (f"guard: its own commit is {need * 100 / com['limit']:.0f}% of the limit, at most "
            f"{guard['max_commit_pct']:g}%; it can never hold for this job")


def head_reason(q, live, machine, counters, locks):
    """What waiter `q` waits for now on its own (fit_reason, else the first of its resources with
    a lock folder), None when it would be admitted, or "can never hold" for an entry without a
    usable vector (it can never be admitted from that entry)."""
    v = q.get("vector")
    if not isinstance(v, dict) or not isinstance(v.get("resources"), list):
        return "a queue entry without a usable vector: it can never hold"
    try:
        never = commit_never(v, machine, counters)
        if never:   # checked first: fit_reason reaches the guard only once the budget fits
            return never
        r = fit_reason(v, live, machine, counters)
    except (TypeError, ValueError, KeyError, AttributeError):
        return "a queue entry without a usable vector: it can never hold"
    if r is not None:
        return r
    held = [n for n in v["resources"] if isinstance(n, str) and LOCK_NAME.fullmatch(n) and (locks / n).is_dir()]
    return f"lock {held[0]}" if held else None


def line_reason(me, others, live, machine, counters, locks, now, starve_s):
    """Admission step 4: None when `me` may go, else why not. Line order is queue_key. A waiter
    before `me` that has waited `starve_s` or longer (from its enqueued time to `now`) holds it
    back (nothing of lower or equal priority passes a starved head), unless that head can never be
    admitted (head_reason says "can never hold"); otherwise `me` may pass the
    waiters before it that are blocked (backfill), and waits only behind one that would be
    admitted now (waiter_fits)."""
    ahead = queue_ahead(me, others, machine.get("priorities", ["default"]))
    for q in ahead:
        t = _epoch(q.get("enqueued")) if isinstance(q.get("enqueued"), str) else None
        if t is None or now - t < starve_s:
            continue
        waits = head_reason(q, live, machine, counters, locks)
        if waits is not None and "can never hold" in waits:
            continue   # it would hold the line forever: hub why names it on the head itself
        return (f"starvation hold: head job {q.get('job')} ({q.get('job_name')}) waited "
                f"{_ago(int(now - t))}" + (f"; it waits for {waits}" if waits else ""))
    for q in ahead:
        if waiter_fits(q, live, machine, counters, locks):
            return f"queued behind job {q.get('job')} ({q.get('job_name')})"
    return None


def take_locks(L, locks, names, meta, holder):
    """Admission step 5: every lock in `names` (sorted), all or none, as lipok.py's lock run takes
    them: a lock whose owner is proven dead is reclaimed (reclaim_if_dead: lock run's own rule,
    on proof alone, without the heartbeat rule of reap), a resource with a live
    lock run ticket waiting for it is not taken over it, the folder is created with mkdir, meta.json
    is written before holder. Returns (taken, None) or ([], (name, holder)) after releasing what
    this call took."""
    import shutil
    taken = []
    try:
        for n in names:
            d = locks / n
            if d.is_dir():
                line = L.reclaim_if_dead(locks, n)
                if line:
                    _say(line)
            head = L.live_tickets(locks / ".queue" / n)
            if head:
                blocker = (n, f"{head[0][1].get('holder', '?')} (a lock run waits for it)")
            else:
                try:
                    d.mkdir(parents=True)
                    blocker = None
                except FileExistsError:
                    try:
                        blocker = (n, L.read_holder(d))
                    except (OSError, L.Broken):   # gone or unreadable as it was read
                        blocker = (n, "? (holder unreadable)")
            if blocker:
                release_hub_locks(L, locks, taken, meta["job"], meta.get("pid"))
                return [], blocker
            try:
                L.write_atomic(d / "meta.json", json.dumps(dict(meta, since=L.now())) + "\n")
            except BaseException:
                shutil.rmtree(d, ignore_errors=True)   # nothing names an owner yet
                raise
            taken.append(n)
            L.write_atomic(d / "holder", f"{holder} since {L.now()}\n")
            _crash("after-lock")
    except BaseException:
        release_hub_locks(L, locks, taken, meta["job"], meta.get("pid"))
        raise
    return taken, None


def admit(job, job_id, ident, machine, counters, surveyed, enqueued, output, say, priority=None,
          holder=None, extra=None):
    """One admission attempt (architecture section 1) under admit.lock: reap, sum the live
    reservations, fit (budget, pool, live guard), the line, the locks, the ledger entry. Returns
    (entry, None) when admitted, or (None, reason) after writing queue/<job>.json with the reason.
    Nothing in here starts a process or touches the network. The entry is written and then
    admit.lock's ownership is checked: a holder taken over meanwhile (it held the lock past
    LIPOK_HUB_ADMIT_STALE_S) removes its entry and its locks and tries again, so a successor that
    read the ledger before the entry existed never shares the budget with it. With `holder` the
    attempt is a reservation's (reserve): its entry and its locks name no process. `extra` (the
    wait estimate and the offer: run, defer) is added to the queue entry, never to the ledger."""
    L = _lipok()
    res = holder is not None
    home = lipok_home()
    hub, locks = home / "hub", home / "locks"
    reapable, droppable = surveyed
    stale_s = _env_seconds("LIPOK_HUB_ADMIT_STALE_S", ADMIT_STALE_S)
    hold = _env_seconds("LIPOK_HUB_TEST_HOLD_S", None)
    ledger = hub / "ledger" / f"{job_id}.json"
    qfile = hub / "queue" / f"{job_id}.json"
    with admit_lock(hub / "admit.lock", stale_s, ident["stopped"]) as (owned, took_over):
        if took_over:
            say(f"HUB RUN took over admit.lock (older than {stale_s:g}s)")
        live = [m for m in reap(L, home, reapable, say) if m.get("admitted") is True]
        others, _ = drop_waiters(hub, droppable, job_id)
        me = {"job": job_id, "priority": priority, "enqueued": enqueued}
        reason = fit_reason(job["vector"], live, machine, counters)
        if reason is None:
            reason = line_reason(me, others, live, machine, counters, locks, time.time(),
                                 starvation_s(machine))
        if reason is None:
            if res:
                meta = {"job": job_id, "reservation": True, "pid_space": ident["pid_space"],
                        "heartbeat": _iso(time.time())}
            else:
                meta = {"job": job_id, "pid": ident["pid"], "pid_start": ident["pid_start"],
                        "pid_space": ident["pid_space"], "heartbeat": _iso(time.time())}
            taken, blocker = take_locks(L, locks, job["vector"]["resources"], meta,
                                        f"{job['repo']}:hub/{job_id}")
            if blocker is not None:
                reason = f"lock {blocker[0]} held by {blocker[1]}"
        if reason is None:
            try:
                if hold:
                    time.sleep(hold)   # test knob: a holder that stalls inside admission
                now = _iso(time.time())
                if res:
                    entry = {"schema": RUN_SCHEMA, "job": job_id, "repo": job["repo"],
                             "job_name": holder, "holder": holder, "class": job["class"],
                             "vector": job["vector"], "reservation": True, "owner": None,
                             "pid": None, "pid_start": None, "started": now, "heartbeat": now,
                             "admitted": True, "pid_space": ident["pid_space"], "locks": taken,
                             "priority": priority, "enqueued": enqueued}
                else:
                    entry = {"schema": RUN_SCHEMA, "job": job_id, "repo": job["repo"],
                             "job_name": job["job"], "class": job["class"], "vector": job["vector"],
                             "owner": {"pid": ident["pid"], "pid_start": ident["pid_start"]},
                             "pid": None, "pid_start": None, "started": now, "heartbeat": now,
                             "output": pathlib.Path(output).as_posix(), "output_size": 0,
                             "cpu_s": 0.0, "admitted": True, "pid_space": ident["pid_space"],
                             "locks": taken, "priority": priority, "enqueued": enqueued}
                L.write_atomic(ledger, json.dumps(entry, indent=2) + "\n")
                if not owned():
                    _unlink(ledger)
                    release_hub_locks(L, locks, taken, job_id, meta.get("pid"))
                    return None, "admit.lock was taken over during this admission; trying again"
            except BaseException:
                try:
                    _unlink(ledger)
                except OSError:
                    pass
                release_hub_locks(L, locks, taken, job_id, meta.get("pid"))
                raise
            try:   # best effort: _run_scheduled removes it again at the end
                _unlink(qfile)
            except OSError:
                pass
            return entry, None
        L.write_atomic(qfile, json.dumps({
            "schema": RUN_SCHEMA, "job": job_id, "repo": job["repo"],
            "job_name": holder if res else job["job"], **({"reservation": True} if res else {}),
            "class": job["class"], "priority": priority, "enqueued": enqueued, "vector": job["vector"],
            "reason": reason, "pid": ident["pid"], "pid_start": ident["pid_start"],
            "pid_space": ident["pid_space"], "heartbeat": _iso(time.time()),
            **({} if res else {"output": pathlib.Path(output).as_posix()}), **(extra or {})},
            indent=2) + "\n")
        return None, reason


def load_machine(job, home=None):
    """machine.json for a job under admission: its data, checked by config-check's rules with the
    job's pool. Raises ConfigInvalid when it is missing or fails, OSError when unreadable."""
    _, mpath = hub_paths(job["repo"], home)
    if not mpath.exists():
        raise ConfigInvalid([f"schedule: true needs {mpath.as_posix()} (the machine budget)"])
    data, bad = _load_json(mpath, "machine.json")
    pool = job["vector"]["pool"]
    reasons = [bad] if bad else check_machine(data, [pool] if pool else [])
    if reasons:
        raise ConfigInvalid(reasons)
    return data


def _live_counters(machine):
    """The memory and commit sections of a `hub sample` reading (take_sample, no interval), read
    before admit.lock is taken; {} when machine.json has no guard or the reading fails."""
    if not (machine.get("guard") or {}):
        return {}
    try:
        return take_sample(interval=0)
    except Exception as e:   # a counter API failing must not end the run: the guard is skipped
        _say(f"WARNING live counters not read ({type(e).__name__}: {e}); the guard is not checked")
        return {}


def _new_id(prefix):
    """A job id (h-...) or a reservation id (r-...): the UTC time and six hex digits."""
    return f"{prefix}-{datetime.now(timezone.utc):%Y%m%d-%H%M%S}-{os.urandom(3).hex()}"


def _enqueued(since):
    return _iso(since)[:-1] + f".{int(since * 1000) % 1000:03d}Z"   # FIFO within a second


def defer_after(job, machine):
    """defer_after_min when a run of the resolved `job` makes the wait estimate and the cloud offer
    (run, defer): ci.mode hybrid, ci_role portable, ci.defer_after_min set, and under admission
    (`machine` loaded: schedule true, not an inner run). None otherwise."""
    if (machine is None or job.get("ci_mode") != "hybrid" or job.get("ci_role") != "portable"
            or not isinstance(job.get("defer_after_min"), int)):
        return None
    return job["defer_after_min"]


def class_durations(hub, classes, per_class=DEFER_HISTORY_N, months=DEFER_HISTORY_MONTHS):
    """{class: [duration_s, ...]} for each class in `classes`: the duration_s of its newest
    `per_class` history lines, newest first. The newest `months` month files are read, newest
    first, and reading stops once every class has `per_class`; a recovered line, one without a
    finite duration_s of 0 or more, and an unreadable file or line are skipped."""
    want = {c for c in classes if isinstance(c, str)}
    found = {c: [] for c in want}
    for f in sorted((hub / "history").glob("*.jsonl"), reverse=True)[:months]:
        if all(len(v) >= per_class for v in found.values()):
            break
        try:
            text = _text(f)
        except (OSError, ValueError):
            continue
        for line in reversed(text.splitlines()):
            try:
                r = json.loads(line)
            except ValueError:
                continue
            if not isinstance(r, dict) or r.get("recovered") is True:
                continue
            c, d = r.get("class"), r.get("duration_s")
            if not isinstance(c, str) or c not in want or len(found[c]) >= per_class:
                continue
            if isinstance(d, bool) or not isinstance(d, (int, float)) or not 0 <= d < float("inf"):
                continue
            found[c].append(float(d))
            if len(found[c]) >= per_class and all(len(v) >= per_class for v in found.values()):
                break
    return found


def wait_estimate(running, ahead, durations, now):
    """The wait of a queued run (run, defer): `running` the live admitted ledger entries, `ahead`
    the queue entries before it in line, `durations` class_durations' map. Each one's duration is
    the median of its class's; a running one's elapsed time (since spawned, else started) is
    subtracted, never below 0. wait = the longest remaining time + the sum of the medians ahead,
    in whole seconds rounded up. {wait_s (None when a class has no history), running, ahead,
    unknown (the sorted classes without history; an entry without a class string counts as
    "?")}."""
    import math
    import statistics
    unknown = set()

    def median(e):
        c = e.get("class") if isinstance(e, dict) else None
        d = durations.get(c) if isinstance(c, str) else None
        if not d:
            unknown.add(c if isinstance(c, str) else "?")
            return None
        return statistics.median(d)

    remaining = [0.0]
    for e in running:
        m = median(e)
        if m is None:
            continue
        t0 = e.get("spawned") or e.get("started")
        t0 = _epoch(t0) if isinstance(t0, str) else None
        # below 0 (ran past its median) never wins: the max starts at 0
        remaining.append(m - (max(0.0, now - t0) if t0 is not None else 0.0))
    queued = [median(q) for q in ahead]
    rec = {"wait_s": None, "running": len(running), "ahead": len(ahead), "unknown": sorted(unknown)}
    if not unknown:
        rec["wait_s"] = int(math.ceil(max(remaining) + sum(queued)))
    return rec


def offer_level(wait_s, after_min):
    """0, 1 (the estimate is above defer_after_min minutes) or 2 (above twice that)."""
    if wait_s is None:
        return 0
    return 2 if wait_s > 2 * after_min * 60 else 1 if wait_s > after_min * 60 else 0


def queued_estimate(home, job_id, priority, enqueued, machine, surveyed, now):
    """wait_estimate for queued run `job_id` from the files, as admission sees them: the admitted
    ledger entries less what step 1 would reap, the waiters before it in line less what would be
    dropped (`surveyed`, survey's result for this try). Reads the history once."""
    hub = home / "hub"
    reapable, droppable = surveyed
    running, others = [], []
    for p in sorted((hub / "ledger").glob("*.json")):
        text, m = _record(p)
        if m is not None and text not in reapable and m.get("admitted") is True:
            running.append(m)
    for p in sorted((hub / "queue").glob("*.json")):
        text, w = _record(p)
        if w is not None and w.get("job") != job_id and text not in droppable:
            others.append(w)
    me = {"job": job_id, "priority": priority, "enqueued": enqueued}
    ahead = queue_ahead(me, others, machine.get("priorities", ["default"]))
    durations = class_durations(hub, [e.get("class") for e in running + ahead])
    return wait_estimate(running, ahead, durations, now)


def await_admission(job, job_id, machine, since, output, stop, priority=None, holder=None,
                    tag="HUB RUN", defer=None):
    """Wait in this process until admit() takes the job (or the reservation, with `holder`):
    the admitted ledger entry, or None when a stop request came first. The queue entry is removed
    on every exit; the ledger entry is the caller's. With `defer` (defer_after_min; run, defer)
    each try first estimates the wait (queued_estimate) and writes it into the queue entry; an
    estimate above `defer` minutes is offered to cloud CI on stderr (once, and once more past
    twice it), and the offer goes into the queue entry and the admitted ledger entry. The job
    waits all the same."""
    import random
    runner = _runner()
    home = lipok_home()
    poll = _env_seconds("LIPOK_HUB_ADMIT_POLL_S", ADMIT_POLL_S)
    stale_s = _env_seconds("LIPOK_HUB_REAP_STALE_S", REAP_STALE_S)
    space = pid_space()
    ident = {"pid": os.getpid(), "pid_start": runner.process_start(os.getpid()), "pid_space": space,
             "stopped": lambda: bool(stop[0])}
    enqueued = _enqueued(since)
    told, told_none, said_level, offered = None, None, 0, None
    qfile = home / "hub" / "queue" / f"{job_id}.json"
    try:
        while True:
            if stop[0]:
                return None
            counters = _live_counters(machine)
            surveyed = survey(home, time.time(), runner, space, stale_s)
            extra, est, offer, level = None, None, None, 0
            if defer is not None:
                now = time.time()
                est = queued_estimate(home, job_id, priority, enqueued, machine, surveyed, now)
                mins = None if est["wait_s"] is None else -(-est["wait_s"] // 60)
                at = _iso(now)
                extra = {"wait_estimate": dict(est, min=mins, defer_after_min=defer, at=at)}
                level = offer_level(est["wait_s"], defer)
                if level > said_level:   # said only if this try queues it again
                    offer = {"estimate_min": mins, "defer_after_min": defer, "at": at,
                             "count": (offered or {}).get("count", 0) + 1}
                if offer or offered:
                    extra["offer"] = offer or offered
            try:
                entry, reason = admit(job, job_id, ident, machine, counters, surveyed, enqueued,
                                      output, _say, priority, holder, extra)
            except _Stopped:
                continue
            if entry is not None:
                if offered:   # run_job writes it into the ledger entry and the history line
                    entry["offer"] = offered
                return entry
            if reason != told:
                _say(f"{tag} queued {'reservation' if holder is not None else 'job'} {job_id}: {reason}")
                told = reason
            if est is not None and est["wait_s"] is None:
                why = "no history of class " + ", ".join(est["unknown"])
                if why != told_none:
                    _say(f"{tag} no wait estimate for job {job_id}: {why}")
                    told_none = why
            elif est is not None:
                told_none = None
            # said only once the queue entry holds it (a try that lost admit.lock writes none:
            # the next try offers again)
            written = _record(qfile)[1] if offer else None
            if offer and isinstance(written, dict) and written.get("offer") == offer:
                _say(f"{tag} OFFER {job_id}: estimated wait {offer['estimate_min']} min > "
                     f"defer_after_min {defer}; this job is portable and can run in cloud CI "
                     f"instead")
                said_level, offered = level, offer
            end = time.time() + random.uniform(poll, 2 * poll)
            while not stop[0] and time.time() < end:
                time.sleep(min(0.2, max(0.0, end - time.time())))
    finally:
        try:
            qfile.unlink()
        except OSError:
            pass


def _run_scheduled(job, name, out, argv, timeout_s, heartbeat_s, machine, priority=None,
                   adhoc=None, ids=None, retry=None, defer=None):
    """A run under admission: wait in this process until admit() takes the job, then run it
    (run_job) with the admitted ledger entry and the locks admission took. The job id is added
    to `ids` when given. `defer` (defer_after: defer_after_min, or None) makes the wait estimate
    and the cloud offer while queued."""
    import shutil
    import tempfile
    L = _lipok()
    job_id = _new_id("h")
    if ids is not None:
        ids.append(job_id)
    since = time.time()
    home = lipok_home()
    if out:
        os.makedirs(out, exist_ok=True)
    stop = [_seed_stop()]
    old = L.gate_stop_signals(stop)
    stop[0] = stop[0] or _seed_stop()   # one that reached the loop's handler meanwhile
    control = tempfile.mkdtemp(prefix="lipok-hub-run-")
    output = os.path.join(out, f"{name}.txt") if out else os.path.join(control, "output.txt")
    entry = None
    try:
        entry = await_admission(job, job_id, machine, since, output, stop, priority, defer=defer)
        if entry is None:
            print(f"HUB RUN job {job_id} did not start (stopped while queued)")
            return 4
        _say(f"HUB RUN admitted job {job_id} after {int(time.time() - since)}s")
        _crash("after-ledger")
        return run_job(job, argv, output, job_id, None, since, timeout_s, heartbeat_s,
                       admission=entry, stop=stop, adhoc=adhoc, retry=retry)
    finally:
        if entry is not None:   # run_job removes the entry itself; it is left only by an error before
            try:
                (home / "hub" / "ledger" / f"{job_id}.json").unlink()
            except OSError:
                pass
            release_hub_locks(L, home / "locks", entry.get("locks") or [], job_id, os.getpid())
        L.gate_restore_signals(old)
        _pass_stop(stop)
        shutil.rmtree(control, ignore_errors=True)


def wsl_program():
    """The wsl.exe to run: on Windows found as gate_program finds a bare name (PATH, so the
    launcher in System32 unless PATH names another first); elsewhere wsl.exe on PATH."""
    import shutil
    return (shutil.which("wsl") if os.name == "nt" else shutil.which("wsl.exe")) or "wsl.exe"


def _wsl_call(head, words, timeout):
    """The exit code of `wsl.exe -d D --exec words`, or None after `timeout` seconds; its output
    is not read (systemctl show-environment prints the user's environment)."""
    import subprocess
    try:
        return subprocess.run(head + words, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=timeout).returncode
    except subprocess.TimeoutExpired:
        return None


def wsl_scope_skip(head, distro):
    """None when `systemctl --user` answers inside the distro (a user manager runs, so
    systemd-run --user --scope can hold the job); otherwise the reason the limit is skipped."""
    try:
        rc = _wsl_call(head, ["systemctl", "--user", "show-environment"], WSL_PROBE_S)
    except OSError as e:
        return f"wsl.exe cannot start: {e}"
    if rc is None:
        return f"systemctl --user did not answer in {distro} within {WSL_PROBE_S} s"
    return None if rc == 0 else f"systemctl --user does not answer in {distro} (exit {rc})"


def wsl_stop_unit(head, unit):
    """Stop the job's own scope unit inside the distro (what its processes left there); one
    cleanup line. Only this unit, by its name: nothing else in the distro is touched."""
    try:
        rc = _wsl_call(head, ["systemctl", "--user", "stop", unit], WSL_STOP_S)
    except OSError as e:
        return f"FAILED stop {unit}: {e}"
    if rc is None:
        return f"TIMEOUT stop {unit}"
    if rc == 5:   # systemctl: the unit is not loaded, its processes have all ended
        return f"OK stop {unit}: ended already"
    return f"OK stop {unit}" if rc == 0 else f"FAILED stop {unit}: systemctl exit {rc}"


def backend_env(job):
    """The env the client of a job is spawned with: the job's env, and for a wsl job WSLENV
    naming each of its variables and LIPOK_JOB (after the inherited WSLENV, or the job's own), so
    wsl.exe passes them into the distro. A docker job's env reaches the docker client only."""
    env = dict(job["env"])
    if job["backend"] != "wsl":
        return env or None
    have = env.get("WSLENV", os.environ.get("WSLENV", ""))
    names = [n for n in list(job["env"]) + ["LIPOK_JOB"] if n != "WSLENV"]
    env["WSLENV"] = ":".join([w for w in have.split(":") if w] + names)
    return env


def backend_argv(job, argv, job_id):
    """(argv, record, skip) for the job's backend. posix and windows: argv as it is, no record.
    docker: `--label lipok.job=<id>`, `--memory <bytes>b` and `--cpus <cpu>` inserted after
    `docker run` (memory and cpus only when the job has them). wsl: `wsl.exe -d <distro> --exec`
    in front (--exec: the words reach the program as they are, no shell in the distro); when systemctl --user answers inside the distro, the words run under `systemd-run
    --user --scope --quiet --unit=lipok-<id> -p MemoryMax=<bytes> -p CPUQuota=<cpu*100>% --`,
    otherwise unchanged with `skip`, the reason. The record is what the ledger entry and the
    history line carry as backend_limit."""
    lim = job.get("backend_limits") or {}
    mem, cpus = lim.get("memory_bytes"), lim.get("cpus")
    if job["backend"] == "docker":
        label = f"{DOCKER_LABEL}={job_id}"
        flags = ["--label", label] + (["--memory", f"{mem}b"] if mem else []) \
            + (["--cpus", f"{cpus:g}"] if cpus else [])
        rec = {"backend": "docker", "label": label, "memory_bytes": mem, "cpus": cpus,
               "enforced": True}
        return argv[:2] + flags + argv[2:], rec, None
    if job["backend"] != "wsl":
        return argv, None, None
    distro = job["distro"]
    head = [wsl_program(), "-d", distro, "--exec"]
    rec = {"backend": "wsl", "distro": distro, "memory_bytes": mem, "cpus": cpus}
    skip = wsl_scope_skip(head, distro) if (mem or cpus) else "the job has no memory or cpu number"
    if skip:
        rec.update(enforced=False, skipped=skip)
        return head + argv, rec, skip
    unit = f"lipok-{job_id}"
    props = (["-p", f"MemoryMax={mem}"] if mem else []) \
        + (["-p", f"CPUQuota={max(1, round(cpus * 100))}%"] if cpus else [])
    rec.update(enforced=True, unit=f"{unit}.scope")
    return (head + ["systemd-run", "--user", "--scope", "--quiet", f"--unit={unit}"] + props
            + ["--"] + argv), rec, None


SURVIVOR_SETTLE_S = 3   # how long hub run waits to see a killed survivor gone


def job_survivors(runner, handle, seen):
    """The processes still running once the job's root has exited by itself, before kill_tree:
    each {pid, name, start, in_job, and "identity" (process_start's, kept to check the kill)}.
    in_job true: in the job's own tree, as runner.members lists it (its Job Object; its process
    group elsewhere), so kill_tree ends it. in_job false: a process an earlier working-set sample
    saw in the tree (`seen`, pid -> start) that still runs with that start but is no longer in it
    (a POSIX descendant that called setsid()): reported, never signalled by the hub. A process
    already gone (no identity) is left out. name and start are the process table's (None where
    it cannot be read)."""
    try:
        pids = [p for p in runner.members(handle) if p != handle.pid]
    except (OSError, ValueError) as e:   # unknown membership: nothing can be told apart
        _say(f"HUB RUN cannot list the job's processes: {e}")
        return []
    if not pids and not any(p != handle.pid for p in seen):
        return []   # nothing to look up
    try:
        table = {r["pid"]: r for r in process_table()}
    except (OSError, RuntimeError, ValueError, IndexError):
        table = {}
    found = [{"pid": p, "name": table.get(p, {}).get("name"), "start": table.get(p, {}).get("start"),
              "in_job": True, "identity": runner.process_start(p)} for p in pids]
    for p, start in sorted(seen.items()):
        r = table.get(p)
        if p != handle.pid and p not in pids and r is not None and start and r.get("start") == start:
            found.append({"pid": p, "name": r.get("name"), "start": start, "in_job": False,
                          "identity": runner.process_start(p)})
    return [f for f in found if f["identity"] is not None]   # None: gone already, nothing to report


def settle_survivors(runner, found):
    """After kill_tree: the history records of `found`, each {pid, name, start, in_job, killed};
    killed is true when the process no longer runs with the identity it had before kill_tree (it
    waits up to SURVIVOR_SETTLE_S for the job's own tree to go). One outside the tree is normally
    still running; on Linux a tree with its own cgroup (mem_limit) is ended through cgroup.kill,
    which also reaches a descendant that left the process group, and the record says so."""
    own = [s for s in found if s["in_job"]]

    def running(s):
        return s["identity"] is not None and runner.process_start(s["pid"]) == s["identity"]

    end = time.monotonic() + SURVIVOR_SETTLE_S
    while any(running(s) for s in own) and time.monotonic() < end:
        time.sleep(0.05)
    return [{"pid": s["pid"], "name": s["name"], "start": s["start"], "in_job": s["in_job"],
             "killed": not running(s)} for s in found]


def _survivor_line(s, cgroup=False):
    """One stderr line; `cgroup`: the tree had its own cgroup (Linux, mem_limit enforced)."""
    where = (("in the job's tree: killed with it" if s["killed"]
              else "in the job's tree: still running after kill_tree") if s["in_job"]
             else "outside the job's tree: reported, not killed" if not s["killed"]
             else "outside the job's tree: ended with its cgroup" if cgroup
             else "outside the job's tree: no longer running (ended by itself)")
    return f"HUB RUN survivor pid={s['pid']} name={s['name'] or '?'} start={s['start'] or '?'}: {where}"


def run_job(job, argv, output, job_id, control, since, timeout_s, heartbeat_s, admission=None,
            stop=None, adhoc=None, retry=None):
    """Run the job once as its parent: the ledger entry, the spawn, the heartbeat, the timeout,
    the working-set samples, the history line; the job's output echoed to stdout last. Under
    admission, `admission` is the ledger entry admit() wrote and `stop` the stop flag the caller's
    signal handlers set: the entry gets the additive fields, the locks admission took get the
    job's root and every heartbeat in their meta.json, and they are released at the end. `adhoc`,
    the cmd_hash of an ad-hoc run (`-- cmd`), marks its history line (and an admitted entry);
    `retry` ({reason, of}) marks the re-run of an infra failure, and retry_mark gives the line's
    retry key."""
    import shutil
    L, runner = _lipok(), _runner()
    marks = {} if adhoc is None else {"adhoc": True, "cmd_hash": adhoc}
    cwd = os.getcwd()
    hub = lipok_home() / "hub"
    locks = lipok_home() / "locks"
    ledger = hub / "ledger" / f"{job_id}.json"
    own_signals = stop is None
    if own_signals:
        stop = [_seed_stop()]
        old = L.gate_stop_signals(stop)
        stop[0] = stop[0] or _seed_stop()   # one that reached the loop's handler meanwhile
    held = list(admission.get("locks") or []) if admission else []
    stop_file = os.path.join(control, "stop") if control else None
    seen = {}   # pid -> start of every process a working-set sample saw in the tree

    def stopped():
        return bool(stop[0]) or (stop_file is not None and os.path.exists(stop_file))

    def sample_ws(pid, peak):
        try:
            ws = tree_working_set(process_table(), pid, seen)
        except (OSError, RuntimeError, ValueError, IndexError):
            return peak
        return ws if peak is None or (ws is not None and ws > peak) else peak

    def output_size():
        try:
            return os.path.getsize(output)
        except OSError:
            return 0

    def note(entry):
        """Rewrite the ledger entry; a failed rewrite is reported and never ends the job."""
        try:
            L.write_atomic(ledger, json.dumps(entry, indent=2) + "\n")
        except OSError as e:
            _say(f"WARNING cannot rewrite {ledger.as_posix()}: {e}")

    def touch_locks(**fields):
        """Rewrite the meta.json of each lock admission took for this job; a failure is reported."""
        for n in held:
            d = locks / n
            m = L.read_meta(d)
            if m is not None and m.get("job") == job_id and m.get("pid") == os.getpid():
                try:
                    L.write_atomic(d / "meta.json", json.dumps(dict(m, **fields)) + "\n")
                except OSError as e:
                    _say(f"WARNING cannot rewrite {(d / 'meta.json').as_posix()}: {e}")

    def cpu_now(handle, cpu):
        try:
            return max(cpu, runner.usage(handle)["cpu_seconds"])
        except (OSError, ValueError, KeyError):
            return cpu

    limits, mem = None, {}
    # a docker or wsl job's memory number goes to its backend (backend_argv), not to the client
    if job.get("mem_limit_bytes") and job["backend"] in ("posix", "windows"):
        skip = runner.memory_limit_skip()
        if skip:
            _say(f"HUB RUN memory limit skipped: {skip}")
            mem = {"mem_limit": {"bytes": job["mem_limit_bytes"], "enforced": False, "skipped": skip}}
        else:
            limits = {"memory_bytes": job["mem_limit_bytes"]}
            mem = {"mem_limit": {"bytes": job["mem_limit_bytes"], "enforced": True}}

    def memory_hit(handle):
        try:
            return limits is not None and runner.memory_limit_hit(handle)
        except (OSError, ValueError) as e:
            _say(f"HUB RUN cannot read the memory limit: {e}")
            return False

    handle, code, was_stopped, timed_out, mem_hit, mem_seen = None, None, False, False, False, False
    ended_by_hub, survivors = False, []
    cpu, peak_commit, peak_ws, duration = 0.0, None, None, 0.0
    began = time.time()
    rc = 1
    try:
        if control:
            pathlib.Path(control, "started").write_text("started\n", encoding="utf-8")
        sha = _head_sha(cwd)
        os.makedirs(os.path.dirname(os.path.abspath(output)), exist_ok=True)
        argv, blim, skip = backend_argv(job, argv, job_id)
        if skip:
            _say(f"HUB RUN wsl limit skipped: {skip}")
        if blim is not None:
            mem["backend_limit"] = blim   # carried in the entry and the line as mem_limit is
        if admission is None:
            entry = {"schema": RUN_SCHEMA, "job": job_id, "repo": job["repo"],
                     "job_name": job["job"], "class": job["class"], "vector": job["vector"],
                     "owner": {"pid": os.getpid(), "pid_start": runner.process_start(os.getpid())},
                     "pid": None, "pid_start": None, "started": _iso(began),
                     "heartbeat": _iso(began), "output": pathlib.Path(output).as_posix(),
                     "output_size": 0, "cpu_s": 0.0, **mem,
                     **retry_mark(job, None, None, None, retry)}   # a re-run's link only
        else:   # what a recovered history line needs, should this process die
            entry = dict(admission, started=_iso(began), heartbeat=_iso(began), sha=sha,
                         wait_s=max(0, int(began - since)), **marks, **mem,
                         **retry_mark(job, None, None, None, retry))   # a re-run's link only
        L.write_atomic(ledger, json.dumps(entry, indent=2) + "\n")   # the reservation: must exist
        try:
            try:
                if stopped():
                    was_stopped = True
                else:
                    handle = runner.spawn(argv, cwd, backend_env(job), limits, job=job_id,
                                          output=output)
            except OSError as e:
                _say(f"HUB RUN the job could not start: {e}")
                if limits is not None:   # never recorded as enforced on a job that never ran
                    mem["mem_limit"] = {"bytes": limits["memory_bytes"], "enforced": False,
                                        "skipped": f"the job could not start: {e}"}
                    entry["mem_limit"] = mem["mem_limit"]
                if blim is not None and blim["enforced"]:
                    for k in ("label", "unit"):
                        blim.pop(k, None)
                    blim.update(enforced=False, skipped=f"the job could not start: {e}")
                    entry["backend_limit"] = blim
                if limits is not None or blim is not None:
                    note(entry)
            if handle is None and blim is not None and blim["enforced"]:   # stopped first
                for k in ("label", "unit"):
                    blim.pop(k, None)
                blim.update(enforced=False, skipped="the job did not start")
                entry["backend_limit"] = blim
                note(entry)
            start = time.monotonic()
            if handle is not None:
                entry.update(pid=handle.pid, pid_start=handle.pid_start)
                if admission is not None:
                    entry["spawned"] = _iso(time.time())
                note(entry)
                if admission is not None:   # the job's root owns the locks too, as in lock run
                    touch_locks(child_pid=handle.pid, child_start=handle.pid_start)
                    _crash("after-start")
            next_ws, next_hb = start + WS_FIRST_S, start + heartbeat_s
            while handle is not None:
                code = runner.wait(handle, 0.2)
                if code is not None:
                    was_stopped = stopped()   # the job may die of the same event first
                    break
                now = time.monotonic()
                if not stopped() and memory_hit(handle):   # the job's own report; before the
                    mem_hit = True                          # timeout, which it wins over
                    ended_by_hub = True
                    runner.kill_tree(handle)
                    code = runner.wait(handle)
                    break
                if stopped() or (timeout_s is not None and now - start >= timeout_s):
                    was_stopped = stopped()
                    timed_out = not was_stopped
                    ended_by_hub = True
                    runner.kill_tree(handle)   # its own tree only
                    code = runner.wait(handle)
                    break
                beat = now >= next_hb
                if beat or now >= next_ws:
                    peak_ws = sample_ws(handle.pid, peak_ws)
                    cpu = cpu_now(handle, cpu)
                    next_ws = now + WS_SAMPLE_S
                if beat:
                    entry.update(heartbeat=_iso(time.time()), output_size=output_size(),
                                 cpu_s=round(cpu, 3))
                    if admission is not None:
                        entry["peak_ws"] = peak_ws
                        touch_locks(heartbeat=entry["heartbeat"])
                    note(entry)
                    next_hb = now + heartbeat_s
            duration = time.monotonic() - start
        finally:
            if handle is not None:
                reaped = _reaped_cpu(handle.pid, handle.pid_start)   # before kill_tree reaps it
                found = []
                if code is not None and not ended_by_hub:   # the root exited by itself
                    found = job_survivors(runner, handle, seen)
                runner.kill_tree(handle)   # descendants that outlived the root; idempotent
                if found:
                    survivors = settle_survivors(runner, found)
                    for s in survivors:
                        _say(_survivor_line(s, limits is not None and os.name != "nt"))
                    if job.get("daemon_policy") == "keep" and any(s["in_job"] for s in survivors):
                        _say("HUB RUN daemon_policy keep: the job's own processes still end with its "
                             "tree (Windows: its Job Object is closed, KILL_ON_JOB_CLOSE; elsewhere "
                             "its process group is killed)")
                mem_seen = mem_hit or memory_hit(handle)   # the reading kill_tree took
                try:
                    u = runner.usage(handle)   # the reading kill_tree took
                    cpu = max(cpu, u["cpu_seconds"] + (reaped or 0.0))
                    peak_commit = u["peak_commit_bytes"]
                except (OSError, ValueError, KeyError) as e:
                    _say(f"HUB RUN no usage reading: {e}")
                if job["cleanup"]["container_label"] or job["backend"] == "docker":
                    try:
                        lines = runner.cleanup({"id": job_id, "cleanup": []})
                    except Exception as e:
                        lines = [f"FAILED cleanup: {type(e).__name__}: {e}"]
                    for line in lines:
                        _say(f"CLEANUP {line}")
                if blim is not None and blim.get("unit"):
                    _say(f"CLEANUP {wsl_stop_unit(argv[:4], blim['unit'])}")
        if not os.path.exists(output):
            pathlib.Path(output).write_bytes(b"")
        last = _last_line(output)
        verdict = run_verdict(job["result"], was_stopped or mem_hit, timed_out, code, last)
        if mem_seen:
            mem["mem_limit"]["hit"] = True
            entry["mem_limit"] = mem["mem_limit"]   # a recovered line keeps it
        reason = ("killed" if was_stopped else "memory-limit" if mem_hit
                  else "timeout" if timed_out else "memory-limit" if mem_seen and verdict != "PASS"
                  else "exit")
        rec = {"schema": RUN_SCHEMA, "job": job_id, "repo": job["repo"], "job_name": job["job"],
               "class": job["class"], "wait_s": max(0, int(began - since)), "started": _iso(began),
               "ended": _iso(time.time()), "duration_s": round(duration, 3),
               "cpu_s": round(cpu, 3), "peak_commit": peak_commit, "peak_ws": peak_ws,
               "exit": code, "verdict": verdict, "sha": sha, "reason": reason, **marks, **mem,
               **retry_mark(job, verdict, reason, output, retry)}
        if survivors:
            rec["survivors"] = survivors
        if admission is not None and isinstance(admission.get("offer"), dict):
            rec["offer"] = admission["offer"]   # offered to cloud CI while queued (defer)
        path = hub / "history" / f"{rec['started'][:7]}.jsonl"
        rc = RUN_EXIT[verdict]
        if admission is not None:   # the end, kept until the history line is written
            entry.update({k: rec[k] for k in ("ended", "duration_s", "cpu_s", "peak_commit",
                                              "peak_ws", "exit", "verdict", "reason")})
            if survivors:   # a recovered line keeps them
                entry["survivors"] = survivors
            if "retry" in rec:   # and the retry mark
                entry["retry"] = rec["retry"]
            note(entry)
            _crash("after-end")   # admission only, as every crash point
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            append_line(path, json.dumps(rec))
        except OSError as e:
            _say(f"ERROR cannot write {path.as_posix()}: {e}")
            rc = 1
        _say(f"HUB RUN {verdict} exit={code} reason={reason} job={job_id} "
             f"history={path.as_posix()}")
        try:
            sys.stdout.flush()
            with open(output, "rb") as f:   # the job's own output, so its last line stays last
                shutil.copyfileobj(f, sys.stdout.buffer)
            sys.stdout.flush()
        except BrokenPipeError:   # the reader left (`hub run | head`); the run is recorded
            pass
        return rc
    finally:
        if held:
            release_hub_locks(L, locks, held, job_id, os.getpid())
        # Windows refuses the unlink while a reader has the entry open: retry briefly, as
        # write_atomic retries its replace.
        for i in range(100):
            try:
                ledger.unlink()
                break
            except FileNotFoundError:
                break
            except PermissionError as e:
                if i == 99:
                    _say(f"ERROR cannot remove {ledger.as_posix()}: {e}")
                time.sleep(0.05)
            except OSError as e:
                _say(f"ERROR cannot remove {ledger.as_posix()}: {e}")
                break
        if own_signals:
            L.gate_restore_signals(old)
            _pass_stop(stop)


# --- reserve, release, heartbeat, reap ----------------------------------------------------------

RESERVE_USE = "hub reserve --repo R --class C [--resources a,b] --holder H"
# release and heartbeat take over an admit.lock older than this (a crashed holder's), well before a
# reservation that kept beating would go stale (REAP_STALE_S); they only shrink what is reserved
RESERVATION_ADMIT_STALE_S = 30
HOLDER_MAX = 200


def _options(args, use, values=(), flags=()):
    """{name: value or True} of `args`: each of `values` once, as `--x v` or `--x=v`; each of
    `flags` alone. Usage on anything else."""
    opts, i = {}, 0
    while i < len(args):
        a = args[i]
        key, eq, val = a.partition("=")
        if a in flags:
            opts[a] = True
        elif key in values:
            if key in opts:
                raise Usage(f"{use}: {key} given twice")
            if not eq:
                if i + 1 >= len(args):
                    raise Usage(f"{use}: {key} needs a value")
                i += 1
                val = args[i]
            opts[key] = val
        else:
            raise Usage(f"{use}: unknown argument {a}")
        i += 1
    return opts


def reservation_job(repo, cls, resources):
    """The job-shaped record admission takes for a reservation: the class preset (CLASSES), with
    `resources` added to the class's own, sorted."""
    c = CLASSES[cls]
    vector = {k: c[k] for k in ("cpu", "ws_gb", "commit_gb", "pool")}
    vector["resources"] = sorted(set(c["resources"]) | set(resources))
    return {"repo": repo, "job": cls, "class": cls, "vector": vector}


def cmd_reserve(args):
    if args in (["--help"], ["-h"]):
        print(help_text("reserve"))
        return 0
    use = RESERVE_USE
    o = _options(args, use, ("--repo", "--class", "--resources", "--holder"))
    for k in ("--repo", "--class", "--holder"):
        if not o.get(k):
            raise Usage(f"{use}: {k} is required")
    try:
        hub_paths(o["--repo"])
    except Usage as e:
        raise Usage(f"{use}: {e}")
    cls = o["--class"]
    if cls not in CLASSES:
        raise Usage(f"{use}: --class {_val(cls)} is not a class ({', '.join(CLASSES)})")
    holder = o["--holder"]
    if not _line(holder) or not holder.isprintable() or len(holder) > HOLDER_MAX:
        raise Usage(f"{use}: --holder is one printable line of at most {HOLDER_MAX} characters")
    res = [r for r in o.get("--resources", "").split(",") if r] if "--resources" in o else []
    if "--resources" in o and not res:
        raise Usage(f"{use}: --resources needs lock names")
    for r in res:
        if not LOCK_NAME.fullmatch(r):
            raise Usage(f"{use}: --resources {_val(r)} is not a lock name (lower-case letters, digits, dashes)")
    if len(set(res)) != len(res):
        raise Usage(f"{use}: --resources names a lock twice")
    if "machine" in res and cls != "bench":
        raise Usage(f"{use}: --resources machine is reserved for the bench class")
    job = reservation_job(o["--repo"], cls, res)
    try:
        machine = load_machine(job)
    except ConfigInvalid as e:
        for r in e.reasons:
            print(f"  - {r}")
        print("CONFIG FAIL " + "; ".join(e.reasons))
        return 4
    except OSError as e:
        raise Broken(f"ERROR cannot read the hub configuration: {type(e).__name__}: {e}")
    never = never_fits(job["vector"], machine, _live_counters(machine))
    if never:
        print(f"REFUSED class {cls} can never be admitted: {never}")
        return 4
    L = _lipok()
    rid = _new_id("r")
    stop = [0]
    old = L.gate_stop_signals(stop)
    since = time.time()
    try:
        entry = await_admission(job, rid, machine, since, None, stop, holder=holder,
                                tag="HUB RESERVE")
    except OSError as e:
        raise Broken(f"ERROR {type(e).__name__}: {e}")
    finally:
        L.gate_restore_signals(old)
    if entry is None:
        print(f"HUB RESERVE {rid} not admitted (stopped while queued)")
        return 4
    _say(f"HUB RESERVE admitted {rid} after {int(time.time() - since)}s: class {cls}, locks "
         f"{','.join(entry['locks']) or 'none'}; run `heartbeat {rid}` within "
         f"{int(REAP_STALE_S)}s, and `release --reservation {rid}` at the end")
    print(f"RESERVED {rid}")
    return 0


def _reservation_entry(rid, verb):
    """(path, text, entry) of reservation `rid` for release/heartbeat, read under admit.lock by
    the caller; (path, None, None) when there is none. Refused for a hub run's entry; Broken when
    the entry cannot be read."""
    path = lipok_home() / "hub" / "ledger" / f"{rid}.json"
    try:
        text = _text(path)
    except FileNotFoundError:
        return path, None, None
    except (OSError, ValueError) as e:
        raise Broken(f"ERROR cannot read {path.as_posix()}: {e}")
    try:
        m = json.loads(text)
    except ValueError as e:
        raise Broken(f"ERROR cannot read {path.as_posix()}: {e}")
    if not isinstance(m, dict) or not is_reservation(m):
        raise _Refused(f"REFUSED {rid} is not a reservation (a hub run's parent keeps its entry; "
                       f"it cannot {verb} it)")
    return path, text, m


class _Refused(Exception):
    """A refusal with its line (exit 4)."""


def _reservation_cmd(rid, verb, act):
    """Run act(path, entry) on reservation `rid` under admit.lock: 0, 3 (no such reservation) or
    4 (not a reservation)."""
    home = lipok_home()
    stale_s = min(_env_seconds("LIPOK_HUB_ADMIT_STALE_S", ADMIT_STALE_S), RESERVATION_ADMIT_STALE_S)
    try:
        with admit_lock(home / "hub" / "admit.lock", stale_s) as (owned, took_over):
            path, _, m = _reservation_entry(rid, verb)
            if m is None:
                print(f"NOT FOUND {rid} (no such reservation: released, or reaped after its "
                      f"heartbeat stopped)")
                return 3
            print(act(path, m))
            return 0
    except _Refused as e:
        print(str(e))
        return 4
    except OSError as e:
        raise Broken(f"ERROR {type(e).__name__}: {e}")


def _id_arg(name, use):
    if not RES_ID.fullmatch(name):
        raise Usage(f"{use}: not a reservation id (r-<UTC time>-<hex>): {_val(name)}")
    return name


def cmd_release(args):
    if args in (["--help"], ["-h"]):
        print(help_text("release"))
        return 0
    use = "hub release --reservation ID"
    o = _options(args, use, ("--reservation",))
    if not o.get("--reservation"):
        raise Usage(f"{use}: --reservation is required")
    rid = _id_arg(o["--reservation"], use)
    L = _lipok()

    def act(path, m):
        names = [n for n in (m.get("locks") or []) if isinstance(n, str)]
        gone = release_hub_locks(L, lipok_home() / "locks", names, rid)
        _unlink(path)
        return f"RELEASED {rid} locks={','.join(gone) or 'none'}"
    return _reservation_cmd(rid, "release", act)


def cmd_heartbeat(args):
    if args in (["--help"], ["-h"]):
        print(help_text("heartbeat"))
        return 0
    use = "hub heartbeat ID"
    if len(args) != 1 or args[0].startswith("-"):
        raise Usage(f"{use}: one reservation id")
    rid = _id_arg(args[0], use)
    L = _lipok()

    def act(path, m):
        m["heartbeat"] = _iso(time.time())
        L.write_atomic(path, json.dumps(m, indent=2) + "\n")
        return f"HEARTBEAT {rid} {m['heartbeat']}"
    return _reservation_cmd(rid, "heartbeat", act)


def reap_plan(home, reapable, droppable, now):
    """What reap() and the queue drop would do with these survey sets, without doing it:
    [{kind, id, why}] for the reaps and for the drops."""
    hub, locks = home / "hub", home / "locks"
    reaps, drops, kept = [], [], set()
    for p in sorted((hub / "ledger").glob("*.json")):
        text, m = _record(p)
        if m is None or text not in reapable:
            kept.add(p.name[:-5] if m is None else m.get("job"))
            continue
        hb = m.get("heartbeat")
        if is_reservation(m):
            why = f"heartbeat {hb} ({_ago(_age(hb, now))} ago) stopped; a reservation has no process to prove dead"
        else:
            owner = m.get("owner") if isinstance(m.get("owner"), dict) else {}
            why = (f"owner pid {owner.get('pid')} and job pid {m.get('pid')} dead, heartbeat {hb} "
                   f"({_ago(_age(hb, now))} ago)")
        names = [n for n in (m.get("locks") or []) if isinstance(n, str)]
        reaps.append({"kind": "reservation" if is_reservation(m) else "job", "id": m.get("job"),
                      "why": why, "locks": names})
    with_entry = {(r["id"], n) for r in reaps for n in r["locks"]}   # released with their entry
    for d in _lock_dirs(locks):
        text, m = _record(d / "meta.json")
        if (m is None or text not in reapable or m.get("job") in kept
                or (m.get("job"), d.name) in with_entry):
            continue
        why = (f"reservation {m.get('job')} has no ledger entry, heartbeat {m.get('heartbeat')}"
               if m.get("reservation") is True else
               f"job {m.get('job')} pid {m.get('pid')} dead, heartbeat {m.get('heartbeat')}")
        reaps.append({"kind": "lock", "id": d.name, "why": why})
    for p in sorted((hub / "queue").glob("*.json")):
        text, q = _record(p)
        if q is not None and text in droppable:
            drops.append({"kind": "queue", "id": q.get("job"),
                          "why": f"waiter pid {q.get('pid')} provably dead, or not provably alive "
                                 f"and quiet for {_ago(int(QUEUE_QUIET_S))}"})
    return reaps, drops


def cmd_reap(args):
    if args in (["--help"], ["-h"]):
        print(help_text("reap"))
        return 0
    use = "hub reap [--dry-run] [--json]"
    o = _options(args, use, (), ("--dry-run", "--json"))
    home = lipok_home()
    runner, space, now = _runner(), pid_space(), time.time()
    stale_s = _env_seconds("LIPOK_HUB_REAP_STALE_S", REAP_STALE_S)
    try:
        reapable, droppable = survey(home, now, runner, space, stale_s)
        if o.get("--dry-run"):
            reaps, drops = reap_plan(home, reapable, droppable, now)
            lines = [f"would reap {r['kind']} {r['id']}: {r['why']}" for r in reaps]
            lines += [f"would drop waiter {d['id']}: {d['why']}" for d in drops]
            lines.append(f"REAP dry-run reap={len(reaps)} drop={len(drops)}")
        else:
            L = _lipok()
            reaps, said = [], []
            stale_admit = _env_seconds("LIPOK_HUB_ADMIT_STALE_S", ADMIT_STALE_S)
            with admit_lock(home / "hub" / "admit.lock", stale_admit) as (owned, took_over):
                reap(L, home, reapable, said.append, reaps)
                _, dropped = drop_waiters(home / "hub", droppable)
            drops = [{"kind": "queue", "id": j, "why": "dropped"} for j in dropped]
            lines = said + [f"dropped waiter {j}" for j in dropped]
            lines.append(f"REAP reaped={len(reaps)} dropped={len(drops)}")
    except OSError as e:
        raise Broken(f"ERROR {type(e).__name__}: {e}")
    if o.get("--json"):
        print(json.dumps({"t": _iso(now), "dry_run": bool(o.get("--dry-run")), "reaped": reaps,
                          "dropped": drops}))
    else:
        print("\n".join(lines))
    return 0


def cmd_report(args):
    """`hub report ...` is `lipok_hub_report.py ...`: the module beside this file, loaded by
    absolute path (`python -I` leaves this folder off sys.path), gets the arguments unchanged,
    and its main's result is returned as it is - its output, last line and exit code are the
    report's own. In process, not a child: nothing to quote and no second interpreter. The report
    loads its own copy of this file for CLASSES (its load_hub, under the name lipok_hub, never
    registered), so this file's main does not run again and nothing recurses. No bytecode is
    written beside it, as the report's load_hub writes none for this file."""
    import importlib.util
    path = pathlib.Path(__file__).resolve().parent / "lipok_hub_report.py"
    keep = sys.dont_write_bytecode
    try:
        sys.dont_write_bytecode = True
        spec = importlib.util.spec_from_file_location("lipok_hub_report", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
    except Exception as e:   # missing, or any failure of its module code: the file is not usable
        raise Broken(f"ERROR cannot load {path}: {type(e).__name__}: {e}")
    finally:
        sys.dont_write_bytecode = keep
    return mod.main(["lipok_hub_report.py", *args])


def cmd_dashboard(args):
    """`hub dashboard ...` is `lipok_dashboard.py ...`: the module beside this file, loaded by
    absolute path as cmd_report loads the report, gets the arguments unchanged and this module
    (for ledger_view and SESSION_STALE_MIN, so it does not load a second copy); its main's
    output, last line and exit code are the command's own. No bytecode is written beside it."""
    import importlib.util
    path = pathlib.Path(__file__).resolve().parent / "lipok_dashboard.py"
    keep = sys.dont_write_bytecode
    try:
        sys.dont_write_bytecode = True
        spec = importlib.util.spec_from_file_location("lipok_dashboard", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
    except Exception as e:   # missing, or any failure of its module code: the file is not usable
        raise Broken(f"ERROR cannot load {path}: {type(e).__name__}: {e}")
    finally:
        sys.dont_write_bytecode = keep
    return mod.main(["lipok_dashboard.py", *args], hub=sys.modules.get(__name__))


IMPLEMENTED = {"ci": cmd_ci, "run": cmd_run, "sample": cmd_sample, "mcp": cmd_mcp, "status": cmd_status,
               "why": cmd_why, "config-check": cmd_config_check, "reserve": cmd_reserve,
               "release": cmd_release, "heartbeat": cmd_heartbeat, "reap": cmd_reap,
               "publish-status": cmd_publish_status, "report": cmd_report,
               "sessions": cmd_sessions, "dashboard": cmd_dashboard}


def main(argv):
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except (AttributeError, OSError):
        pass
    if len(argv) < 2:
        print(__doc__)
        print("USAGE lipok_hub.py <command> ...")
        return 2
    if argv[1] not in COMMANDS:
        print(__doc__)
        print(f"USAGE unknown hub command: {argv[1]}")
        return 2
    try:
        return IMPLEMENTED[argv[1]](list(argv[2:]))
    except Usage as e:
        print(f"USAGE {e}")
        return 2
    except Broken as e:
        print(str(e))
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
