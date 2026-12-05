"""lipok_runner.py - the job runner shared by `gate-run` and the resource hub. Run with `python -I`.

The names, arguments and return values documented here are the contract; tests/runner.sh holds
each rule as a behaviour test on the OS it applies to.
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
import calendar
import hashlib
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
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


_WINDOWS = os.name == "nt"
_HAS_WAITID = hasattr(os, "waitid")
_POLL = 0.2          # seconds between checks while waiting with a timeout
_REAP_SECONDS = 10   # how long kill_tree waits for a terminated Windows root to be signalled


class _Native:
    """The OS objects behind a Handle; private to this module.

    Windows: `job` (the Job Object handle, None once kill_tree closed it) and `process` (the
    root's process handle, closed when this object is dropped). Dropping it also closes a job
    handle kill_tree never closed, and KILL_ON_JOB_CLOSE then ends the tree, as it would when
    the owner exits. Elsewhere: `pgid` (the group id, the root's PID), `popen` (the root's
    Popen) and, once known, `status` (its exit status) and `reaped`. `final` is the usage
    reading kill_tree took; `closed` is True once kill_tree ran.
    """

    def __init__(self, **values):
        self.closed = False
        self.final = None
        self.status = None
        self.reaped = False
        self.job = None
        self.process = None
        self.__dict__.update(values)

    def __del__(self):
        if not _WINDOWS:
            return
        try:
            w = _win()
            if self.job:
                w.k32.CloseHandle(self.job)
                self.job = None
            if self.process:
                w.k32.CloseHandle(self.process)
                self.process = None
        except Exception:
            pass


# --- Windows ---------------------------------------------------------------------------------

_W = None


def _win():
    """kernel32 functions and job structures, built on first use (Windows only)."""
    global _W
    if _W is not None:
        return _W
    import ctypes
    from ctypes import wintypes as w
    from types import SimpleNamespace

    k32 = ctypes.WinDLL("kernel32", use_last_error=True)

    def fn(name, res, *args):
        f = getattr(k32, name)
        f.restype, f.argtypes = res, list(args)

    H, D, B, P = w.HANDLE, w.DWORD, w.BOOL, ctypes.c_void_p
    fn("CreateJobObjectW", H, P, w.LPCWSTR)
    fn("SetInformationJobObject", B, H, ctypes.c_int, P, D)
    fn("QueryInformationJobObject", B, H, ctypes.c_int, P, D, P)
    fn("AssignProcessToJobObject", B, H, H)
    fn("TerminateJobObject", B, H, ctypes.c_uint)
    fn("TerminateProcess", B, H, ctypes.c_uint)
    fn("ResumeThread", D, H)
    fn("CloseHandle", B, H)
    fn("OpenProcess", H, D, B, D)
    fn("WaitForSingleObject", D, H, D)
    fn("GetProcessTimes", B, H, P, P, P, P)

    class Io(ctypes.Structure):
        _fields_ = [(n, ctypes.c_ulonglong) for n in ("ReadOps", "WriteOps", "OtherOps",
                                                       "ReadBytes", "WriteBytes", "OtherBytes")]

    class BasicLimit(ctypes.Structure):
        _fields_ = [("PerProcessUserTimeLimit", ctypes.c_longlong),
                    ("PerJobUserTimeLimit", ctypes.c_longlong), ("LimitFlags", D),
                    ("MinimumWorkingSetSize", ctypes.c_size_t),
                    ("MaximumWorkingSetSize", ctypes.c_size_t), ("ActiveProcessLimit", D),
                    ("Affinity", ctypes.c_size_t), ("PriorityClass", D), ("SchedulingClass", D)]

    class ExtendedLimit(ctypes.Structure):
        _fields_ = [("BasicLimitInformation", BasicLimit), ("IoInfo", Io),
                    ("ProcessMemoryLimit", ctypes.c_size_t), ("JobMemoryLimit", ctypes.c_size_t),
                    ("PeakProcessMemoryUsed", ctypes.c_size_t),
                    ("PeakJobMemoryUsed", ctypes.c_size_t)]

    class BasicAccounting(ctypes.Structure):
        _fields_ = [("TotalUserTime", ctypes.c_longlong), ("TotalKernelTime", ctypes.c_longlong),
                    ("ThisPeriodTotalUserTime", ctypes.c_longlong),
                    ("ThisPeriodTotalKernelTime", ctypes.c_longlong),
                    ("TotalPageFaultCount", D), ("TotalProcesses", D), ("ActiveProcesses", D),
                    ("TotalTerminatedProcesses", D)]

    _W = SimpleNamespace(
        ctypes=ctypes, w=w, k32=k32, ExtendedLimit=ExtendedLimit, BasicAccounting=BasicAccounting,
        BASIC_ACCOUNTING=1, EXTENDED_LIMIT=9, KILL_ON_JOB_CLOSE=0x2000,
        CREATE_SUSPENDED=0x4, CREATE_NEW_PROCESS_GROUP=0x200,
        QUERY_LIMITED=0x1000, SYNCHRONIZE=0x100000, WAIT_OBJECT_0=0, KILLED_EXIT_CODE=1)
    return _W


def _win_error(what):
    w = _win()
    err = w.ctypes.get_last_error()
    return OSError(None, "%s failed: %s" % (what, w.ctypes.FormatError(err).strip()), None, err)


def _win_created(process):
    """The creation FILETIME of an open process handle, as an int."""
    w = _win()
    times = [w.w.FILETIME() for _ in range(4)]
    if not w.k32.GetProcessTimes(process, *[w.ctypes.byref(t) for t in times]):
        return None
    return (times[0].dwHighDateTime << 32) | times[0].dwLowDateTime


def _spawn_windows(argv, cwd, merged, job, output):
    import _winapi
    import msvcrt
    w = _win()
    out = open(output, "wb")
    nul = open(os.devnull, "rb")
    inherited = []
    job_handle = process = thread = None
    try:
        me = _winapi.GetCurrentProcess()
        for f in (nul, out):
            inherited.append(_winapi.DuplicateHandle(me, msvcrt.get_osfhandle(f.fileno()), me, 0,
                                                     True, _winapi.DUPLICATE_SAME_ACCESS))
        info = subprocess.STARTUPINFO()
        info.dwFlags |= _winapi.STARTF_USESTDHANDLES
        info.hStdInput, info.hStdOutput, info.hStdError = inherited[0], inherited[1], inherited[1]
        info.lpAttributeList = {"handle_list": list(inherited)}

        job_handle = w.k32.CreateJobObjectW(None, None)
        if not job_handle:
            raise _win_error("CreateJobObject")
        limit = w.ExtendedLimit()
        limit.BasicLimitInformation.LimitFlags = w.KILL_ON_JOB_CLOSE   # never a breakaway flag
        if not w.k32.SetInformationJobObject(job_handle, w.EXTENDED_LIMIT, w.ctypes.byref(limit),
                                             w.ctypes.sizeof(limit)):
            raise _win_error("SetInformationJobObject")

        process, thread, pid, _tid = _winapi.CreateProcess(
            None, subprocess.list2cmdline(argv), None, None, True,
            w.CREATE_SUSPENDED | w.CREATE_NEW_PROCESS_GROUP, merged, cwd, info)
        if not w.k32.AssignProcessToJobObject(job_handle, process):
            raise _win_error("AssignProcessToJobObject")
        start = _win_created(process)
        if start is None:
            raise _win_error("GetProcessTimes")
        if w.k32.ResumeThread(thread) == 0xFFFFFFFF:
            raise _win_error("ResumeThread")
        native = _Native(job=job_handle, process=process)
        job_handle = process = None   # owned by `native` from here
        return Handle(job=job, pid=pid, pid_start=start, native=native)
    finally:
        if process:   # the root never ran: end it, so nothing is left behind
            w.k32.TerminateProcess(process, w.KILLED_EXIT_CODE)
            w.k32.WaitForSingleObject(process, 5000)
            w.k32.CloseHandle(process)
        if thread:
            w.k32.CloseHandle(thread)
        if job_handle:
            w.k32.CloseHandle(job_handle)
        for h in inherited:
            _winapi.CloseHandle(h)
        nul.close()
        out.close()


def _usage_windows(native):
    w = _win()
    acct, ext = w.BasicAccounting(), w.ExtendedLimit()
    for cls, buf in ((w.BASIC_ACCOUNTING, acct), (w.EXTENDED_LIMIT, ext)):
        if not w.k32.QueryInformationJobObject(native.job, cls, w.ctypes.byref(buf),
                                               w.ctypes.sizeof(buf), None):
            raise _win_error("QueryInformationJobObject")
    return {"cpu_seconds": (acct.TotalUserTime + acct.TotalKernelTime) / 1e7,
            "peak_commit_bytes": int(ext.PeakJobMemoryUsed),
            "processes": int(acct.ActiveProcesses)}


def _process_start_windows(pid):
    w = _win()
    process = w.k32.OpenProcess(w.QUERY_LIMITED | w.SYNCHRONIZE, False, pid)
    if not process:
        # Access denied as well: the process belongs to another account (services, System), so
        # it cannot be one this user's runner started, and a recorded identity on that PID is gone.
        return None
    try:
        if w.k32.WaitForSingleObject(process, 0) == w.WAIT_OBJECT_0:
            return None   # exited; the object lives on only while someone holds a handle
        return _win_created(process)
    finally:
        w.k32.CloseHandle(process)


# --- POSIX -----------------------------------------------------------------------------------

def _stat_fields(pid):
    """Fields 3.. of /proc/<pid>/stat (after the last ")"), or None."""
    try:
        with open("/proc/%d/stat" % pid, "rb") as f:
            raw = f.read().decode("ascii", "replace")
    except OSError:
        return None
    return raw[raw.rindex(")") + 2:].split()


def _ps(*args):
    env = dict(os.environ, LC_ALL="C", TZ="UTC0")
    r = subprocess.run(["ps", *args], capture_output=True, text=True, env=env)
    return r.stdout if r.returncode == 0 else ""


def _start_posix(pid, zombie_ok):
    """The start time of `pid`; a zombie counts only with `zombie_ok`."""
    if os.path.isdir("/proc/self"):
        fields = _stat_fields(pid)
        if not fields or (fields[0] == "Z" and not zombie_ok):
            return None
        return int(fields[19])   # field 22, starttime
    stat = _ps("-o", "stat=", "-p", str(pid)).strip()
    if not stat or (stat.startswith("Z") and not zombie_ok):
        return None
    started = _ps("-o", "lstart=", "-p", str(pid)).strip()
    try:
        return calendar.timegm(time.strptime(" ".join(started.split()), "%a %b %d %H:%M:%S %Y"))
    except ValueError:
        return None


def _cpu_text_seconds(text):
    """`ps -o time=` ([[dd-]hh:]mm:ss[.ff]) as seconds."""
    days, _, rest = text.strip().rpartition("-")
    total = 0.0
    for part in rest.split(":"):
        total = total * 60 + float(part)
    return total + (int(days) * 86400 if days else 0)


def _usage_posix(pgid):
    cpu, count = 0.0, 0
    if os.path.isdir("/proc/self"):
        ticks = os.sysconf("SC_CLK_TCK")
        for name in os.listdir("/proc"):
            if not name.isdigit():
                continue
            fields = _stat_fields(int(name))
            # field 5, pgrp; a zombie (the root `wait` keeps with WNOWAIT) is not live
            if fields and fields[0] != "Z" and int(fields[2]) == pgid:
                cpu += (int(fields[11]) + int(fields[12])) / ticks   # utime + stime
                count += 1
    else:
        for line in _ps("-A", "-o", "pgid=,stat=,time=").splitlines():
            parts = line.split()
            if len(parts) == 3 and parts[0] == str(pgid) and not parts[1].startswith("Z"):
                cpu += _cpu_text_seconds(parts[2])
                count += 1
    return {"cpu_seconds": cpu, "peak_commit_bytes": None, "processes": count}


def _group_listed(pgid):
    return str(pgid) in _ps("-A", "-o", "pgid=").split()


def _waitid_code(pid, block):
    flags = os.WEXITED | os.WNOWAIT | (0 if block else os.WNOHANG)
    r = os.waitid(os.P_PID, pid, flags)
    if r is None or r.si_pid == 0:
        return None
    return r.si_status if r.si_code == os.CLD_EXITED else -r.si_status


# --- the interface ---------------------------------------------------------------------------

def _need_native(handle, name):
    if handle.native is None:
        raise ValueError("%s needs the handle spawn returned (this one has no native part)" % name)
    return handle.native


def spawn(cmd, cwd, env, limits, *, job, output):
    """Start `cmd` as a new owned process tree; see the module docstring."""
    if limits:
        bad = sorted(k for k in limits if k not in LIMIT_KEYS)
        if bad:
            raise ValueError("unknown limit %s (accepted: %s)" % (", ".join(bad),
                                                                 ", ".join(LIMIT_KEYS) or "none"))
    argv = [os.fspath(a) for a in cmd]
    if not argv:
        raise ValueError("spawn needs a command")
    if not isinstance(job, str) or not job:
        raise ValueError("spawn needs a job id")
    for name, value in (env or {}).items():
        if not isinstance(name, str) or not isinstance(value, str):
            raise TypeError("env names and values are strings: %r=%r" % (name, value))
    output = os.path.abspath(output)   # against the caller's working directory, not `cwd`
    cwd = os.fspath(cwd)
    # Laid over the caller's environment; on Windows _winapi.CreateProcess drops names that
    # differ only in case and keeps the last, so an overlay "Path" replaces "PATH".
    merged = dict(os.environ)
    merged.update(env or {})
    merged.pop("LIPOK_JOB", None)   # re-added last, so no other spelling stands after it
    merged["LIPOK_JOB"] = job
    if _WINDOWS:
        return _spawn_windows(argv, cwd, merged, job, output)
    with open(output, "wb") as out:
        popen = subprocess.Popen(argv, cwd=cwd, env=merged, stdin=subprocess.DEVNULL, stdout=out,
                                 stderr=subprocess.STDOUT, start_new_session=True)
    start = _start_posix(popen.pid, zombie_ok=True)
    if start is None:   # no /proc entry and no `ps` answer: never record a guessed identity
        os.killpg(popen.pid, signal.SIGKILL)
        popen.wait()
        raise OSError("no start time for the root process %d" % popen.pid)
    return Handle(job=job, pid=popen.pid, pid_start=start,
                  native=_Native(pgid=popen.pid, popen=popen))


def alive(handle):
    """True while the root has not exited and has the recorded creation time."""
    start = process_start(handle.pid)
    return start is not None and start == handle.pid_start


def wait(handle, timeout=None):
    """The root's exit code, or None when `timeout` seconds pass first; never kills."""
    native = _need_native(handle, "wait")
    deadline = None if timeout is None else time.monotonic() + timeout
    if _WINDOWS:
        import _winapi
        while True:
            left = None if deadline is None else max(0.0, deadline - time.monotonic())
            step = _POLL if left is None else min(_POLL, left)
            if _winapi.WaitForSingleObject(native.process, int(step * 1000)) == 0:
                return _winapi.GetExitCodeProcess(native.process)
            if left is not None and left <= step:
                return None
    if native.status is not None:
        return native.status
    if not _HAS_WAITID:
        try:
            native.status = native.popen.wait(timeout)
        except subprocess.TimeoutExpired:
            return None
        native.reaped = True
        return native.status
    if deadline is None:
        return _waitid_code(handle.pid, block=True)
    while True:
        code = _waitid_code(handle.pid, block=False)
        if code is not None:
            return code
        left = deadline - time.monotonic()
        if left <= 0:
            return None
        time.sleep(min(_POLL / 4, left))


def usage(handle):
    """CPU seconds, peak commit and process count of the whole tree."""
    native = _need_native(handle, "usage")
    if native.closed:
        return dict(native.final)
    return _usage_windows(native) if _WINDOWS else _usage_posix(native.pgid)


def kill_tree(handle):
    """Kill the whole tree and nothing else; idempotent."""
    native = handle.native
    if native is None:
        if _WINDOWS:
            raise ValueError("kill_tree on Windows needs the handle spawn returned; the job "
                             "ended with its owner's last handle (KILL_ON_JOB_CLOSE)")
        if alive(handle):
            try:
                os.killpg(handle.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        else:
            sys.stderr.write("kill_tree: job %s: root %d has exited; group %d left alone\n"
                             % (handle.job, handle.pid, handle.pid))
        return
    if native.closed:
        return
    if _WINDOWS:
        w = _win()
        native.final = _usage_windows(native)
        native.closed = True
        try:
            if not w.k32.TerminateJobObject(native.job, w.KILLED_EXIT_CODE):
                raise _win_error("TerminateJobObject")
            w.k32.WaitForSingleObject(native.process, _REAP_SECONDS * 1000)
        finally:
            job_handle, native.job = native.job, None
            w.k32.CloseHandle(job_handle)
        return
    native.final = _usage_posix(native.pgid)
    native.closed = True
    if not native.reaped or _group_listed(native.pgid):
        try:
            os.killpg(native.pgid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):   # some systems: EPERM on a zombie-only group
            pass
    if not native.reaped:
        native.status = native.popen.wait()
        native.reaped = True


_CONTAINER_ID = re.compile(r"[0-9a-f]{64}")   # full ids only: `docker stop` also takes prefixes


def _boxed(argv, action, job_id):
    """Run one cleanup action as its own tree, time-boxed; one report line."""
    folder = handle = None
    try:
        folder = tempfile.mkdtemp(prefix="lipok-cleanup-")
        out = os.path.join(folder, "output.txt")
        handle = spawn(argv, os.getcwd(), None, None, job=job_id, output=out)
        code = wait(handle, CLEANUP_TIMEOUT_SECONDS)
        kill_tree(handle)
        if code is None:
            return "TIMEOUT " + action, ""
        with open(out, "rb") as f:
            text = f.read().decode("utf-8", "replace")
        if code != 0:
            last = [l.strip() for l in text.splitlines() if l.strip()]
            return "FAILED %s: exit %d%s" % (action, code, ": " + last[-1] if last else ""), text
        return "OK " + action, text
    except Exception as e:   # an action that cannot run is reported, never raised
        if handle is not None:
            try:
                kill_tree(handle)
            except Exception:
                pass
        return "FAILED %s: %s" % (action, e), ""
    finally:
        handle = None
        if folder:
            shutil.rmtree(folder, ignore_errors=True)


def cleanup(job):
    """Stop the job's labelled containers and run its cleanup commands; reports, never raises."""
    job_id = job.get("id") if isinstance(job, dict) else None
    if not isinstance(job_id, str) or not job_id:
        raise ValueError("cleanup needs the job record {\"id\": ..., \"cleanup\": [...]}")
    lines = []
    docker = shutil.which("docker")
    if docker:
        label = "lipok.job=" + job_id
        line, text = _boxed([docker, "ps", "-q", "--no-trunc", "--filter", "label=" + label],
                            "list containers " + label, job_id)
        if not line.startswith("OK "):
            lines.append(line)
        else:
            # The output file holds stderr too: only words shaped like container ids are ids.
            for cid in [w for w in text.split() if _CONTAINER_ID.fullmatch(w)]:
                lines.append(_boxed([docker, "stop", cid], "stop container " + cid, job_id)[0])
    for cmd in job.get("cleanup") or []:
        argv = [str(a) for a in cmd]
        lines.append(_boxed(argv, "command " + subprocess.list2cmdline(argv), job_id)[0])
    return lines


def process_start(pid):
    """The creation time of process `pid` in the OS's own unit, or None when it does not exist."""
    pid = int(pid)
    if pid <= 0:
        return None
    return _process_start_windows(pid) if _WINDOWS else _start_posix(pid, zombie_ok=False)


# --- the tree state of gate-result.json (the manifest in the schema comment above) ------------

def _git(cwd, *args):
    # A read never takes the index lock a concurrent git command in the same tree may need.
    return subprocess.run(["git", *args], cwd=cwd, capture_output=True, check=True,
                          env=dict(os.environ, GIT_OPTIONAL_LOCKS="0")).stdout


def _tree_manifest(cwd):
    """[(name, sha256 hex)] for the worktree at `cwd`, in manifest order."""
    sha = lambda b: hashlib.sha256(b).hexdigest()
    status = _git(cwd, "status", "--porcelain=v1", "-z", "--untracked-files=all")
    entries = [("status", sha(status)),
               ("index", sha(_git(cwd, "diff", "--cached", "--binary", "--no-ext-diff",
                                  "--no-textconv"))),
               ("diff", sha(_git(cwd, "diff", "HEAD", "--binary", "--no-ext-diff",
                                 "--no-textconv")))]
    top = _git(cwd, "rev-parse", "--show-toplevel").decode("utf-8").strip()
    untracked, words, i = [], status.split(b"\0"), 0
    while i < len(words):
        word = words[i]
        if word[:3] == b"?? ":
            untracked.append(word[3:])
        elif b"R" in word[:2] or b"C" in word[:2]:
            i += 1   # a rename or copy carries its source path as the next word
        i += 1
    for path in sorted(untracked):
        full = os.path.join(top, os.fsdecode(path))
        if os.path.islink(full):
            data = os.fsencode(os.readlink(full))
        elif os.path.isfile(full):
            with open(full, "rb") as f:
                data = f.read()
        else:
            data = b""   # a nested repository git lists as a folder
        entries.append((os.fsdecode(path), sha(data)))
    return entries


def _tree_state(cwd):
    """`tree.before` / `tree.after`: "clean", or "dirty:<sha256 of the manifest>"."""
    if not _git(cwd, "status", "--porcelain=v1", "--untracked-files=all"):
        return "clean"
    manifest = b"".join(name.encode("utf-8", "surrogateescape") + b"\0" + digest.encode() + b"\0"
                        for name, digest in _tree_manifest(cwd))
    return "dirty:" + hashlib.sha256(manifest).hexdigest()


INTERFACE = ("spawn", "alive", "wait", "usage", "kill_tree", "cleanup", "process_start")
