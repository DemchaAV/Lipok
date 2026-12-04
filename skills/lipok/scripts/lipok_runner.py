"""lipok_runner.py - the job runner shared by `gate-run` and the resource hub. Run with `python -I`.

Status: interface only. Every function below raises NotImplementedError until the runner is
built; the names, arguments and return values documented here are the contract that build fills.
Design: docs/resource-hub/architecture.md (section 2 "Process Lifecycle Manager", section 4
"Execution Backends", section 9 "Quality Gates") and docs/resource-hub/spikes.md (spike 0.1).

Importing this module is safe on every OS and under `python -I`:
  - nothing from lipok.py is imported (the script folder is not on sys.path under -I). A helper
    from lipok.py, when one is needed, is loaded by absolute path through importlib from
    Path(__file__).parent, inside the function that needs it;
  - Windows-only modules (`_winapi`, `ctypes.windll`) are imported only inside the functions that
    run on Windows, never at import time.

The interface (architecture section 4):

  spawn(cmd, cwd, env, limits, *, job, output) -> Handle
      Start `cmd` (a list of arguments, no shell) in `cwd` as the root of a new process tree
      that the runner owns. `env` is a dict of variables laid over the caller's environment
      (it never replaces it: a child started without SYSTEMROOT, PATH and the like breaks on
      Windows); None passes the caller's environment as it is. The runner then sets LIPOK_JOB
      to `job`, over any value in either. `job` is the job id: the handle carries it, and the
      child can pass `--label lipok.job=<job>` to the containers it starts (the runner cannot
      label them).
      The child's stdout and stderr go together, interleaved, into the one file `output`, as a
      gate run with `> file 2>&1` records them today; the record's `output_sha256` covers all
      of it and its `last_line` is read from it. `output` is an absolute path, or one relative
      to the caller's working directory (not to `cwd`); the runner creates the file, or
      truncates one that exists, before the child starts.
      Windows: the child is created suspended (`_winapi.CreateProcess`, which returns the thread
      handle), assigned to a new Job Object with KILL_ON_JOB_CLOSE and without BREAKAWAY_OK or
      SILENT_BREAKAWAY_OK, then resumed; a process assigned after it started has already let
      its forked children escape (spike 0.1c). No descendant can leave that job.
      Elsewhere: a new session and process group. A descendant that calls setsid() itself
      leaves the group, and kill_tree does not reach it; until the tree runs in a
      `systemd-run --user --scope` unit (architecture section 2, deferred until a memory limit
      needs it), "no descendant escapes" holds on Windows only.
      `limits` is a dict or None for limits the OS enforces on the tree. v1 accepts no key yet
      (LIMIT_KEYS) and refuses any with ValueError; a memory limit comes later and opt-in. The
      job's timeout is not a limit: its caller (`gate-run`, `hub run`) calls wait with it and
      calls kill_tree when it passes. Machine services (a shared server the job uses) are
      also the caller's: it starts them before spawn, outside any job, and the runner never
      starts or stops them.
      A tool that demands breakaway fails to start its child; that failure is reported, never
      worked around by granting breakaway.
      When the root itself cannot start, spawn raises OSError and leaves no process behind;
      `output` may exist, empty. The caller records that run with a null `exit_code`.

  alive(handle) -> bool
      True while process_start(handle.pid) equals `handle.pid_start`: the root has not exited
      (an exited process whose object or zombie entry still exists counts as gone, see
      process_start) and a reused PID is not the same owner. Works on a handle another process
      wrote down and rebuilt as Handle(job, pid, pid_start), with `native` None (a ledger
      reader, `hub reap`): it needs only the PID and the creation time.

  wait(handle, timeout=None) -> int or None
      Block until the root process exits, or until `timeout` seconds pass (None: no limit).
      Returns the root's exit code as the OS reports it (on Windows the process's exit code;
      elsewhere the return code, negative for a signal, as subprocess gives it), or None when
      the timeout passed first; it never kills. Only the process that spawned the tree can read
      its exit code: a handle without `native` is refused with ValueError. Where `os.waitid`
      exists (Linux; other POSIX systems from the Python version that exposes it) it reads the
      code without reaping the root (WNOWAIT) and kill_tree reaps it, so the group id cannot be
      freed and reused by another group while the handle can still signal it. Where it does
      not, wait reaps the root, keeps the status in `native`, and kill_tree then signals the
      group only while `ps -o pgid=` still lists a process in it.
      After kill_tree, wait returns at once the exit status kill_tree reaped and kept in
      `native` (on Windows the still-open process handle gives it), so a KILLED or TIMEOUT run
      records the code the OS reported, never a guessed 0.

  usage(handle) -> dict
      {"cpu_seconds": float, "peak_commit_bytes": int or None, "processes": int}
      for the whole tree. Windows reads the Job Object (exact, exited descendants included);
      elsewhere it is best effort, summed over the group's live processes (/proc on Linux,
      `ps` otherwise), so time spent by descendants that already exited is missed and
      `peak_commit_bytes` is None. Working set is not here: it needs sampling by the caller.
      A handle without `native` is refused with ValueError. After kill_tree it returns the
      final reading kill_tree took just before it ended the tree (kept in `native`), never a
      read of the closed job handle.

  kill_tree(handle) -> None
      Kill every process in the tree: on every OS take a final usage reading into `native`
      first; then TerminateJobObject and close the job handle exactly once, on Windows (the
      root's process handle stays open until the Handle is dropped, for wait); elsewhere send
      SIGKILL to the process group, then reap the root and keep its exit status in `native`.
      Idempotent: `handle.native` (always set by spawn) records that it is closed, so a
      second call never closes a handle value the OS may have reused. Never touches a process
      outside the tree.
      A handle rebuilt from a ledger (`native` None, `hub reap` after its owner died): on POSIX
      the group is signalled by its id, which is the root's PID (spawn makes the root a session
      leader), only while alive(handle) is true; once the root has exited, survivors of the
      group cannot be told from a reused id and are left alone (reported, not killed). On
      Windows it is refused with ValueError: KILL_ON_JOB_CLOSE already ended the tree when the
      owner's last job handle closed.

  cleanup(job) -> list[str]
      `job` here is the job's record, a dict: {"id": <the job id given to spawn>,
      "cleanup": [<argument list>, ...]} ("cleanup" may be absent). What the process tree cannot
      hold (spike 0.1h/j): stop containers labelled `lipok.job=<job["id"]>` and run the
      `job["cleanup"]` commands (for example a process-group kill inside a WSL distro), the
      containers first, then the commands in their order. Every action (the listing of the
      labelled containers, each container stop, each command) is given CLEANUP_TIMEOUT_SECONDS
      and is killed when it runs over. Returns one line per container stop and per command:
      "OK <action>", "FAILED <action>: <reason>" or "TIMEOUT <action>". The listing writes a
      line only when it fails or times out; no container CLI, or no labelled container, means
      no container line at all. A failing or hanging action is reported
      there and the next action still runs: cleanup never raises because an action failed, so
      the caller always reaches the release of its locks after it. Called on every exit path
      after kill_tree. Never stops anything without that label, and never stops a machine
      service (a shared server started outside any job).

  process_start(pid) -> int or None
      The creation time of process `pid`, None when there is no such process or it has exited
      (Windows: WaitForSingleObject(process, 0) is signalled, though its object lives on
      while a handle is open, and never GetExitCodeProcess against STILL_ACTIVE, which a
      process exiting with 259 fools; Linux: its state is Z, a zombie not yet reaped;
      other: `ps -o stat=` starts with Z). The
      unit is the OS's own, and values are compared only on the machine that took them:
        Windows  the creation FILETIME from GetProcessTimes (100 ns intervals since
                 1601-01-01 UTC);
        Linux    field 22 (`starttime`) of /proc/<pid>/stat, counted after the last ")" so
                 a process name with spaces or parentheses cannot shift it (clock ticks since
                 boot);
        other    the start time `ps -o lstart= -p <pid>` prints when run with LC_ALL=C and
                 TZ=UTC0, as whole seconds since the Unix epoch (a PID reused within the same
                 second is not told apart there).
      spawn records it as `Handle.pid_start`; the hub uses it the same way wherever a ledger
      entry names a process as its owner.

The gate result record (architecture section 9) is GATE_RESULT_FIELDS below, schema 1.
"""
from dataclasses import dataclass, field

# --- gate-result.json, schema 1 ---------------------------------------------------------------
# Written by the runner into <out>/gate-result.json, never by the gate. Timestamps are UTC in
# `date -u +%FT%TZ` form. `output` is the name, inside <out>, of the file holding the gate's
# stdout and stderr together; `output_sha256` is the hash of the whole file, and `last_line` is
# its last non-blank line, stripped ("" when there is none). `tree.before` and `tree.after` are
# "clean" when `git status --porcelain=v1 --untracked-files=all` prints nothing, and otherwise,
# in any run, "dirty:<sha256>" (a run that starts dirty needs an explicit --dirty preflight and
# is never accepted as a result). `tree.before` is taken before anything is written to <out>,
# and <out> lies outside the worktree or under an ignored path, so the record and the output
# never make a tree dirty. `tree.after` is taken after kill_tree and cleanup, so a descendant
# that outlived the root cannot change the tree unseen. The hash is over a manifest of entries,
# each "<name>\0<sha256 hex of its bytes>\0": first "status" for
# `git status --porcelain=v1 -z --untracked-files=all`, then "index" for
# `git diff --cached --binary --no-ext-diff --no-textconv`, then "diff" for
# `git diff HEAD --binary --no-ext-diff --no-textconv` (no user diff driver can hide a change),
# then
# every untracked, not-ignored file by its path, in the byte order of the paths as git prints
# them (a path never holds NUL and every hash is 64 characters, so the manifest reads back one
# way, and two trees that differ in the index, the worktree or an untracked file never share a
# hash).
# `config.cmd` is the gate command string from the profile as written, before <out> is filled
# in, so the same gate hashes the same in every run. The string is split first, with
# `shlex.split(config.cmd)` (POSIX rules: profile gate strings use forward slashes), and only
# then is <out> replaced inside each word, so a Windows <out> path with backslashes or spaces
# stays one argument; spawn gets that list. `config.sha256` is the sha256 of a manifest of the
# same form: "cmd" for `config.cmd` (UTF-8), then every word of `shlex.split(config.cmd)` that
# names an existing regular file, resolved against the job's `cwd`, by that word as written, in
# the command's order.
# `env.probes` maps a declared probe to its output, `env.vars` a declared variable to its value.
# A tuple of types means any of them: `exit_code` is null when no process exit was observed (the
# command could not start, verdict FAIL, last_line ""); a KILLED or TIMEOUT run keeps the exit
# code the OS reported.
GATE_RESULT_SCHEMA = 1

GATE_RESULT_FIELDS = {
    "schema": int,
    "job": str,
    "repo": str,
    "job_name": str,
    "sha": str,
    "tree": {"before": str, "after": str},
    "config": {"cmd": str, "sha256": str},
    "env": {"os": str, "runner": str, "probes": dict, "vars": dict},
    "exit_code": (int, type(None)),
    "last_line": str,
    "verdict": str,
    "started": str,
    "ended": str,
    "output": str,
    "output_sha256": str,
}

# When several apply, the first of KILLED, TIMEOUT, INVALID wins; otherwise the exit code and
# the last line decide between PASS, FAIL and RESULT MISMATCH.
# PASS: exit code and success line agree on success. FAIL: they agree on failure, or the
# command could not start.
# RESULT MISMATCH: they disagree (exit 0 with a fail line, or the reverse); counts as a failure.
# INVALID: HEAD or the tracked files changed during the run (section 9): HEAD, or the "index"
# or "diff" entry of the manifest, differs between before and after. A run that only leaves
# untracked files keeps its verdict and records them in a dirty `tree.after`; whether that is
# accepted is verify-pr's rule, not the runner's. KILLED: the owner (the process that spawned the
# job) received a stop request and called kill_tree itself. Another process never kills a live
# owner's tree: it asks the owner (a stop flag in the ledger, or a console-control / SIGTERM
# the owner handles), so the owner still writes the record. TIMEOUT: the owner's timeout passed
# and it called kill_tree. A child that dies of a signal with no stop request is not KILLED: its
# exit code (negative on POSIX) and last line decide, as for any run.
GATE_RESULT_VERDICTS = ("PASS", "FAIL", "RESULT MISMATCH", "INVALID", "KILLED", "TIMEOUT")

# Keys spawn() accepts in `limits`: none in v1 (see the module docstring).
LIMIT_KEYS = ()

# Seconds each cleanup action (the container listing, a container stop, a cleanup command) may
# run before it is killed and reported as TIMEOUT.
CLEANUP_TIMEOUT_SECONDS = 60


@dataclass(frozen=True)
class Handle:
    """What spawn() returns: enough to find, measure and kill the tree again.

    job        the job id passed to spawn()
    pid        the root process id
    pid_start  the root process's creation time, as process_start() gives it (its unit is the
               OS's own); with `pid` it is the process's identity
    native     a mutable owner of the OS objects that hold the tree and its root (the Job
               Object handle and the root's process handle on Windows; the process group id
               and the root's Popen elsewhere, which wait() needs for the exit code) and whether
               they are closed; private to this module. The handle itself is frozen; only
               `native` changes, on kill_tree. None in a handle rebuilt from a ledger by
               another process: alive() works on it, wait() and usage() refuse it, kill_tree()
               treats it as its docstring says
    """
    job: str
    pid: int
    pid_start: int
    native: object = field(default=None, compare=False)


def _not_yet(name):
    return NotImplementedError(f"NOT IMPLEMENTED runner {name}")


def spawn(cmd, cwd, env, limits, *, job, output):
    """Start `cmd` as a new owned process tree; see the module docstring."""
    raise _not_yet("spawn")


def alive(handle):
    """True while the root has not exited and has the recorded creation time."""
    raise _not_yet("alive")


def wait(handle, timeout=None):
    """The root's exit code, or None when `timeout` seconds pass first; never kills."""
    raise _not_yet("wait")


def usage(handle):
    """CPU seconds, peak commit and process count of the whole tree."""
    raise _not_yet("usage")


def kill_tree(handle):
    """Kill the whole tree and nothing else; idempotent."""
    raise _not_yet("kill_tree")


def cleanup(job):
    """Stop the job's labelled containers and run its cleanup commands; reports, never raises."""
    raise _not_yet("cleanup")


def process_start(pid):
    """The creation time of process `pid` in the OS's own unit, or None when it does not exist."""
    raise _not_yet("process_start")


INTERFACE = ("spawn", "alive", "wait", "usage", "kill_tree", "cleanup", "process_start")
