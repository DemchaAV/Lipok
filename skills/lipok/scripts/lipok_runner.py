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
      Start `cmd` (a list of arguments, no shell) in `cwd` with the environment `env` (a dict;
      None inherits the caller's) plus LIPOK_JOB (the runner's value wins), as the root of a new process tree that the
      runner owns. `job` is the job id: the handle carries it, and the runner puts it in the child's
      environment as LIPOK_JOB so the job can pass `--label lipok.job=<job>` to the containers
      it starts (the runner cannot label them itself). The child's stdout goes to the file
      `output` and its stderr to `<output>.err`, kept apart so that a late warning on stderr
      never becomes the record's `last_line`. Both files are evidence: a reader looking for the
      failing step reads both.
      Windows: the child is created suspended (`_winapi.CreateProcess`, which returns the thread
      handle), assigned to a new Job Object with KILL_ON_JOB_CLOSE and without BREAKAWAY_OK or
      SILENT_BREAKAWAY_OK, then resumed; a process assigned after it started has already let
      its forked children escape (spike 0.1c). Elsewhere: a new session and process group;
      running it in a `systemd-run --user --scope` unit where systemd is available
      (architecture section 2) is deferred until a memory limit needs it.
      `limits` is a dict or None for limits the OS enforces on the tree. v1 accepts no key yet
      (LIMIT_KEYS) and refuses any with ValueError; a memory limit comes later and opt-in. The
      job's timeout is not a limit: its caller (`gate-run`, `hub run`) waits and calls
      kill_tree when the timeout passes. Machine services (a shared server the job uses) are
      also the caller's: it starts them before spawn, outside any job, and the runner never
      starts or stops them.
      A tool that demands breakaway fails to start its child; that failure is reported, never
      worked around by granting breakaway.

  alive(handle) -> bool
      True while the root process exists AND its creation time equals `handle.pid_start`.
      A reused PID is not the same owner.

  usage(handle) -> dict
      {"cpu_seconds": float, "peak_commit_bytes": int or None, "processes": int}
      for the whole tree. Windows reads the Job Object (peak commit is exact); elsewhere
      `peak_commit_bytes` is None. Working set is not here: it needs sampling by the caller.

  kill_tree(handle) -> None
      Kill every process in the tree: TerminateJobObject, then close the job handle exactly
      once, on Windows; signal the process group elsewhere. Idempotent: `handle.native` (always
      set by spawn; a handle without one is refused with ValueError) records that it is closed,
      so a second call never closes a handle value the OS may have reused. Never touches a
      process outside the tree.

  cleanup(job) -> list[str]
      `job` here is the job's record, a dict: {"id": <the job id given to spawn>,
      "cleanup": [<argument list>, ...]} ("cleanup" may be absent). What the process tree cannot
      hold (spike 0.1h/j): stop containers labelled `lipok.job=<job["id"]>` and run the
      `job["cleanup"]` commands (for example a process-group kill inside a WSL distro), in
      order. Returns one line per action
      taken. Called on every exit path after kill_tree. Never stops anything without that label,
      and never stops a machine service (a shared server started outside any job).

The gate result record (architecture section 9) is GATE_RESULT_FIELDS below, schema 1.
"""
from dataclasses import dataclass, field

# --- gate-result.json, schema 1 ---------------------------------------------------------------
# Written by the runner into <out>/gate-result.json, never by the gate. Timestamps are UTC in
# `date -u +%FT%TZ` form. `output` is the gate's stdout file name inside <out> (stderr is in
# `<output>.err` and is not hashed); `output_sha256` is its hash, and `last_line` is the last
# non-blank line of that stdout, stripped ("" when there is none). `tree.before` and `tree.after` are "clean", or
# "dirty:<sha256 of `git diff HEAD`>" for an explicit --dirty preflight, which is never accepted
# as a result. `config.sha256` hashes the command and every file path in it that exists.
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

# PASS: exit code and success line agree on success. FAIL: they agree on failure, or the
# command could not start.
# RESULT MISMATCH: they disagree (exit 0 with a fail line, or the reverse); counts as a failure.
# INVALID: HEAD or the tracked files changed during the run. KILLED / TIMEOUT: the run was stopped.
GATE_RESULT_VERDICTS = ("PASS", "FAIL", "RESULT MISMATCH", "INVALID", "KILLED", "TIMEOUT")

# Keys spawn() accepts in `limits`: none in v1 (see the module docstring).
LIMIT_KEYS = ()


@dataclass(frozen=True)
class Handle:
    """What spawn() returns: enough to find, measure and kill the tree again.

    job        the job id passed to spawn()
    pid        the root process id
    pid_start  the root process's creation time (an opaque, OS-specific number); with `pid` it
               is the process's identity
    native     a mutable owner of the OS object that holds the tree (the Job Object handle on
               Windows, the process group id elsewhere) and whether it is closed; private to
               this module. The handle itself is frozen; only `native` changes, on kill_tree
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
    """True while the root process exists with the recorded creation time."""
    raise _not_yet("alive")


def usage(handle):
    """CPU seconds, peak commit and process count of the whole tree."""
    raise _not_yet("usage")


def kill_tree(handle):
    """Kill the whole tree and nothing else; idempotent."""
    raise _not_yet("kill_tree")


def cleanup(job):
    """Stop the job's labelled containers and run its cleanup commands."""
    raise _not_yet("cleanup")


INTERFACE = ("spawn", "alive", "usage", "kill_tree", "cleanup")
