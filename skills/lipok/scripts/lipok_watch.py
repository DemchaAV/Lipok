"""lipok_watch.py - one watcher per Manager and task, and the registry of running watchers.
Run with `python -I`.

  python -I lipok_watch.py watch --repo R --task T --session S [--lanes 1,2] [--adopt]
                                 [--every S] [--hours H] [--record-every S] [--once]
  python -I lipok_watch.py list
  python -I lipok_watch.py stop --repo R --task T [--grace S]

(R the repository owner/name, T the task t<n>, S the Manager's session id, under LIPOK_HOME.)

`watch` is meant to run in the background (the harness's run_in_background): it is no daemon and
opens no port. It registers itself, polls its sources every `--every` seconds (default 30, at least 0.1), and
exits on the first poll that finds something the Manager must act on, printing ONE line:

  WATCH <seq> <subject>:<EVENT> <ref> · <subject>:<EVENT> <ref> ...      exit 0

`<seq>` is a whole number above the seq of the record the watcher replaced (`--adopt`, or a dead
record of the same session and task); a watcher that started on an empty registry counts from 1,
so seq alone does not yet tell two runs apart (a durable per-session cursor is not part of this
module yet). `<subject>` and `<EVENT>` are letters, digits, `_` and `-`; `<subject>` names what
changed (`lane<N>`, `pr<N>`), `<EVENT>` what happened, `<ref>` (no space, no "·") an item key or a
PR number. It also exits, with nothing to act on, as

  WATCH END stopped | WATCH END hours <H> | WATCH END once              exit 0

(a stop request or a signal; `--hours` passed, default 12; `--once` after one poll). A second token
that is not a number marks an end line, never a batch. An error is

  ERROR <named reason>                                                   exit 2

and the duplicate guard's refusal is one: `ERROR duplicate <id> pid=<pid> ...`. Notes for a person
(an adopted or reclaimed record) go to stderr; stdout holds only the one line.

The registry is <LIPOK_HOME>/watchers/<id>.json, one record per running watcher, written with
lipok_state's write_atomic under its file_lock on <LIPOK_HOME>/watchers/registry (the lock file
`registry.lock`): schema 1, id, pid, pid_start (lipok_runner.process_start - the process's
creation time, so a reused PID never passes for the watcher), pid_space, session, project, task,
lanes, started, last_tick, every_s, hours, seq, took_over (the ids of the records it replaced),
rss_bytes, rss_peak_bytes, cpu_s (the watcher's own memory and CPU time, measured with the
standard library: GetProcessMemoryInfo and GetProcessTimes on Windows, /proc/self/statm and
resource.getrusage elsewhere; "n/a" where the facility is missing), and counters (ticks, polls,
events, batches, record_writes). The record is written at start, then at most once per
`--record-every` seconds (default 60, at least 1), and removed by the watcher on every exit it gets to run.

A record is judged by identity, never by name: `live` when its pid runs with the recorded start
time in this pid space, `dead` when the pid is gone or runs with another start time (reused),
`unknown` when it was written in another pid space (another machine or container sharing the
folder), `broken` when the file cannot be read as a record.

Duplicate guard: `watch` refuses to start while a live watcher holds the same project, task and
Manager session (`ERROR duplicate ...`, exit 2); with `--adopt` it stops that watcher (by
identity, as `stop` does) and starts in its place, carrying its seq on. A dead record is
reclaimed: removed, nothing killed, its seq carried on.

`stop` stops the task's watchers: for each record of the project and task, a live one is asked to
stop (the file <id>.stop beside its record, and SIGTERM where there is one), given `--grace`
seconds (default 10), then ended (TerminateProcess on a handle whose creation time was checked on
that same handle; SIGKILL after a fresh identity check, through a pidfd where the OS has one). A
dead record is removed and nothing is killed. It prints `STOPPED <id> pid=<pid>`, `RECLAIMED <id>
pid=<pid>` or `FAILED <id> pid=<pid>: <why>` per record, then `STOPPED <n> reclaimed=<m>`; exit 0,
or 4 when one could not be stopped. `list` prints one line per record, then
`WATCHERS <n> live=<a> dead=<d>`.

For other modules: list_watchers(home=None) and stop_task_watchers(repo, task, home=None,
grace=STOP_GRACE_S). The seams for what later work adds: a source is any object with
`poll(now) -> list of (subject, event, ref)`, polled once per poll (watch(..., sources=[...])); a
non-empty poll becomes one batch, and notify(record, seq, line) runs before the line is printed.

Importing this module is safe on every OS and under `python -I`: it imports only the standard
library modules every platform has. lipok_state.py and lipok_runner.py are loaded by absolute path
from this file's folder on first use; ctypes and resource only inside the functions that measure.
"""
import argparse
import datetime
import json
import os
import pathlib
import re
import signal
import sys
import time

SCHEMA = 1
DEFAULT_EVERY_S = 30.0      # seconds between polls
DEFAULT_HOURS = 12.0        # the longest one watch runs before `WATCH END hours`
RECORD_EVERY_S = 60.0       # the record is rewritten at most this often (a tick is not a write)
STOP_GRACE_S = 10.0         # how long stop waits for a watcher to end itself before ending it
KILL_WAIT_S = 5.0           # how long it waits for an ended process to be gone
SLICE_S = 1.0               # the loop's sleep: a stop request is seen within this long
LOCK_TIMEOUT_S = 10

REPO_RE = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
TASK_RE = re.compile(r"t[0-9]+")
SESSION_RE = re.compile(r"[A-Za-z0-9_.:-]{1,128}")
NAME_RE = re.compile(r"[A-Za-z0-9_-]+")   # a batch's subject and event
TOKEN_RE = re.compile(r"[^\s·]+")         # a batch's ref
MIN_EVERY_S = 0.1           # the floor of --every
MIN_RECORD_EVERY_S = 1.0    # the floor of --record-every
NA = "n/a"


class Broken(Exception):
    """An error with a named reason: the CLI prints "ERROR <reason>" and exits 2."""


# --- the modules this one uses, loaded by path ---------------------------------------------------

def _load(name):
    """lipok_state / lipok_runner from this file's folder, loaded by path on first use (`python
    -I` leaves the folder off sys.path) and registered in sys.modules, as lipok_hub loads them;
    no bytecode is written beside them."""
    import importlib.util
    if name in sys.modules:
        return sys.modules[name]
    path = pathlib.Path(__file__).resolve().parent / f"{name}.py"
    keep = sys.dont_write_bytecode
    try:
        sys.dont_write_bytecode = True
        spec = importlib.util.spec_from_file_location(name, path)
        mod = importlib.util.module_from_spec(spec)
        sys.modules[name] = mod
        spec.loader.exec_module(mod)
        return mod
    except (Exception, SystemExit) as e:   # missing, or any failure of its module code
        sys.modules.pop(name, None)
        raise Broken(f"cannot load {path.as_posix()}: {type(e).__name__}: {e}")
    finally:
        sys.dont_write_bytecode = keep


def _state():
    return _load("lipok_state")


def _runner():
    return _load("lipok_runner")


def lipok_home(home=None):
    """<LIPOK_HOME>: `home` when given, else the variable, else ~/.lipok (read at each call)."""
    if home is not None:
        return pathlib.Path(home)
    return pathlib.Path(os.environ.get("LIPOK_HOME", pathlib.Path.home() / ".lipok"))


def registry_dir(home=None):
    return lipok_home(home) / "watchers"


def _now_iso(t=None):
    t = time.time() if t is None else t
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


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


# --- self-measured memory and CPU ----------------------------------------------------------------

_WIN_USAGE = None


def _win_usage_api():
    """kernel32's GetCurrentProcess, K32GetProcessMemoryInfo and GetProcessTimes (Windows only),
    built on first use."""
    global _WIN_USAGE
    if _WIN_USAGE is None:
        import ctypes
        from ctypes import wintypes as w

        class Counters(ctypes.Structure):
            _fields_ = [("cb", w.DWORD), ("PageFaultCount", w.DWORD)] + [
                (n, ctypes.c_size_t) for n in (
                    "PeakWorkingSetSize", "WorkingSetSize", "QuotaPeakPagedPoolUsage",
                    "QuotaPagedPoolUsage", "QuotaPeakNonPagedPoolUsage", "QuotaNonPagedPoolUsage",
                    "PagefileUsage", "PeakPagefileUsage")]

        k32 = ctypes.WinDLL("kernel32", use_last_error=True)
        k32.GetCurrentProcess.restype = w.HANDLE
        k32.GetCurrentProcess.argtypes = []
        k32.K32GetProcessMemoryInfo.restype = w.BOOL
        k32.K32GetProcessMemoryInfo.argtypes = [w.HANDLE, ctypes.c_void_p, w.DWORD]
        k32.GetProcessTimes.restype = w.BOOL
        k32.GetProcessTimes.argtypes = [w.HANDLE] + [ctypes.c_void_p] * 4
        _WIN_USAGE = (ctypes, w, k32, Counters)
    return _WIN_USAGE


def _native_usage():
    """(rss_bytes, rss_peak_bytes, cpu_s) of this process; a value the OS cannot give is NA.
    Raises OSError (or ImportError, AttributeError) when the facility itself is missing."""
    if os.name == "nt":
        ctypes, w, k32, Counters = _win_usage_api()
        me = k32.GetCurrentProcess()
        pmc = Counters()
        pmc.cb = ctypes.sizeof(pmc)
        if not k32.K32GetProcessMemoryInfo(me, ctypes.byref(pmc), pmc.cb):
            raise OSError("K32GetProcessMemoryInfo failed")
        times = [w.FILETIME() for _ in range(4)]
        if not k32.GetProcessTimes(me, *[ctypes.byref(t) for t in times]):
            raise OSError("GetProcessTimes failed")
        ticks = sum((t.dwHighDateTime << 32) | t.dwLowDateTime for t in times[2:])   # kernel + user
        return int(pmc.WorkingSetSize), int(pmc.PeakWorkingSetSize), round(ticks / 1e7, 3)
    import resource
    ru = resource.getrusage(resource.RUSAGE_SELF)
    peak = int(ru.ru_maxrss) * (1 if sys.platform == "darwin" else 1024)   # bytes on macOS, KiB else
    rss = NA
    try:
        with open("/proc/self/statm", "rb") as f:
            rss = int(f.read().split()[1]) * os.sysconf("SC_PAGE_SIZE")
    except (OSError, ValueError, IndexError):
        pass
    return rss, peak, round(ru.ru_utime + ru.ru_stime, 3)


def self_usage():
    """{"rss_bytes", "rss_peak_bytes", "cpu_s"}: numbers, or "n/a" where they cannot be measured."""
    try:
        rss, peak, cpu = _native_usage()
    except (OSError, ImportError, AttributeError, ValueError):
        rss = peak = cpu = NA
    return {"rss_bytes": rss, "rss_peak_bytes": peak, "cpu_s": cpu}


# --- identity ------------------------------------------------------------------------------------

def _identity_ok(rec):
    pid, start = rec.get("pid"), rec.get("pid_start")
    return type(pid) is int and pid > 0 and type(start) is int


def judge(rec, runner=None, space=None):
    """"live", "dead", "unknown" or "broken" for one record (see the module text)."""
    if not isinstance(rec, dict) or not _identity_ok(rec):
        return "broken"
    if rec.get("pid_space") != (space if space is not None else pid_space()):
        return "unknown"
    runner = runner or _runner()
    try:
        started = runner.process_start(rec["pid"])
    except (OSError, ValueError, OverflowError):
        return "unknown"
    # None: no such process, or one this account may not open - which cannot be a watcher this
    # account started, so the recorded process is gone either way.
    return "live" if started is not None and started == rec["pid_start"] else "dead"


def _signal_identity(pid, start, sig, runner):
    """POSIX: send `sig` to `pid` only while it runs with creation time `start`. Through a pidfd
    where the OS has one (the check and the signal then name the same process); True when sent."""
    fd = None
    if hasattr(os, "pidfd_open"):
        try:
            fd = os.pidfd_open(pid)
        except ProcessLookupError:
            return False
        except OSError:
            fd = None
    try:
        if runner.process_start(pid) != start:
            return False
        if fd is not None:
            signal.pidfd_send_signal(fd, sig)
        else:
            os.kill(pid, sig)
        return True
    except (ProcessLookupError, PermissionError):
        return False
    finally:
        if fd is not None:
            os.close(fd)


def _terminate_identity(pid, start, runner):
    """End `pid` only while it runs with creation time `start`; True when it was ended here.
    Windows: one handle opened with PROCESS_TERMINATE, its creation time read on that same handle
    (lipok_runner's), then TerminateProcess - the runner's own way of ending a process. POSIX:
    SIGKILL after a fresh identity check."""
    if os.name != "nt":
        return _signal_identity(pid, start, signal.SIGKILL, runner)
    w = runner._win()
    terminate = 0x0001
    handle = w.k32.OpenProcess(terminate | w.QUERY_LIMITED | w.SYNCHRONIZE, False, pid)
    if not handle:
        return False
    try:
        if w.k32.WaitForSingleObject(handle, 0) == w.WAIT_OBJECT_0:
            return False   # exited already
        if runner._win_created(handle) != start:
            return False   # another process now holds the pid
        if not w.k32.TerminateProcess(handle, w.KILLED_EXIT_CODE):
            return False
        w.k32.WaitForSingleObject(handle, int(KILL_WAIT_S * 1000))
        return True
    finally:
        w.k32.CloseHandle(handle)


def _gone(rec, runner, wait_s):
    """True once the recorded process no longer runs with its identity (waits up to wait_s)."""
    end = time.monotonic() + wait_s
    while True:
        if runner.process_start(rec["pid"]) != rec["pid_start"]:
            return True
        if time.monotonic() >= end:
            return False
        time.sleep(0.1)


# --- the registry --------------------------------------------------------------------------------

def _lock(home):
    return _state().file_lock(registry_dir(home) / "registry", timeout=LOCK_TIMEOUT_S)


def _retry(fn):
    """fn(), retried for 5 s while Windows refuses it because another process has the file open
    (write_atomic's rule); the last PermissionError is raised."""
    for i in range(100):
        try:
            return fn()
        except PermissionError:
            if i == 99:
                raise
            time.sleep(0.05)


def _read(path):
    try:
        rec = json.loads(_retry(lambda: pathlib.Path(path).read_text(encoding="utf-8")))
    except (OSError, ValueError):
        return None
    return rec if isinstance(rec, dict) else None


def _records(home):
    """[(path, record or None)] for every <id>.json in the registry, sorted by name."""
    folder = registry_dir(home)
    try:
        paths = sorted(p for p in folder.iterdir() if p.suffix == ".json" and p.is_file())
    except FileNotFoundError:
        return []
    out = []
    for p in paths:
        rec = _read(p)
        if rec is not None or p.exists():   # one removed since the listing is left out
            out.append((p, rec))
    return out


def _same(a, b):
    return isinstance(a, dict) and isinstance(b, dict) and a.get("pid") == b.get("pid") \
        and a.get("pid_start") == b.get("pid_start") and a.get("id") == b.get("id")


def _remove(path, expect=None):
    """Remove a record and its stop file when the record still is `expect` (None: whatever it
    is); a record already gone leaves nothing behind either. False when another record is there."""
    path = pathlib.Path(path)
    current = _read(path)
    if expect is not None and current is not None and not _same(current, expect):
        return False
    for p in (path, path.with_suffix(".stop")):
        try:
            _retry(p.unlink)
        except FileNotFoundError:
            pass
    return True


def list_watchers(home=None):
    """Every record in the registry, each a dict of its fields plus "state" (live, dead, unknown,
    broken) and "file" (the record's path); a broken one has only those two and "id" (the file
    name without .json). Read only: nothing is reclaimed or written."""
    runner, space = _runner(), pid_space()
    out = []
    for path, rec in _records(home):
        state = judge(rec, runner, space)
        item = dict(rec) if state != "broken" else {"id": path.stem}
        item.update(state=state, file=path.as_posix())
        out.append(item)
    return out


def _stop_one(path, rec, grace, runner):
    """Ask one live watcher to stop, then end it by identity; "stopped" or "failed: <why>"."""
    try:
        path.with_suffix(".stop").write_text("stop\n", encoding="utf-8")
    except OSError:
        pass   # the signal and the kill below still reach it
    if os.name != "nt":
        _signal_identity(rec["pid"], rec["pid_start"], signal.SIGTERM, runner)
    if not _gone(rec, runner, grace):
        _terminate_identity(rec["pid"], rec["pid_start"], runner)
        if not _gone(rec, runner, KILL_WAIT_S):
            return "failed: still running"
    try:
        with _lock(path.parent.parent):
            _remove(path, rec)
    except _state().Refused:
        # a lock left by the process just ended (it is stale only after 120 s): the record is
        # ended either way, and removed only while it still names that process
        _remove(path, rec)
    return "stopped"


def stop_task_watchers(repo, task, home=None, grace=STOP_GRACE_S):
    """Stop the watchers of project `repo` and task `task`, each by identity: {"stopped": [records],
    "reclaimed": [records], "failed": [(record, why)]}. A live one is asked to stop and given `grace`
    seconds, then ended - only while its pid still runs with the recorded start time. A dead one
    (pid gone or reused) is removed and nothing is killed. One from another pid space is left."""
    runner, space = _runner(), pid_space()
    result = {"stopped": [], "reclaimed": [], "failed": []}
    live = []
    with _lock(home):
        for path, rec in _records(home):
            if not isinstance(rec, dict) or rec.get("project") != repo or rec.get("task") != task:
                continue
            state = judge(rec, runner, space)
            if state == "dead":
                _remove(path, rec)
                result["reclaimed"].append(rec)
            elif state == "live":
                live.append((path, rec))
    for path, rec in live:   # outside the lock: the watcher takes it to remove its own record
        done = _stop_one(path, rec, grace, runner)
        if done == "stopped":
            result["stopped"].append(rec)
        else:
            result["failed"].append((rec, done.split(": ", 1)[1]))
    return result


# --- one watch -----------------------------------------------------------------------------------

def format_batch(seq, events):
    """`WATCH <seq> <subject>:<EVENT> <ref> · ...`; a subject or event other than letters, digits,
    _ and -, or a ref with a space or a "·", is refused (ValueError): the line is parsed by
    splitting."""
    parts = []
    for subject, event, ref in events:
        for tok, rule in ((subject, NAME_RE), (event, NAME_RE), (ref, TOKEN_RE)):
            if not isinstance(tok, str) or not rule.fullmatch(tok):
                raise ValueError(f"bad batch token {tok!r}")
        parts.append(f"{subject}:{event} {ref}")
    if not parts:
        raise ValueError("an empty batch")
    return f"WATCH {seq} " + " · ".join(parts)


def notify(rec, seq, line):
    """The step between a batch and its line: nothing yet. Later it records the batch durably
    before the line is printed and the watcher exits."""


class _Watch:
    def __init__(self, home, rec, runner, record_every, stop):
        self.home, self.rec, self.runner = home, rec, runner
        self.path = registry_dir(home) / f"{rec['id']}.json"
        self.record_every = record_every
        self.stop = stop

    def stop_requested(self):
        return bool(self.stop[0]) or self.path.with_suffix(".stop").exists()

    def write(self):
        """Rewrite the record when it is still ours; False when it is gone (stopped or reclaimed)."""
        st = _state()
        self.rec.update(last_tick=_now_iso(), **self_usage())
        try:
            with _lock(self.home):
                if not _same(_read(self.path), self.rec):
                    return False
                self.rec["counters"]["record_writes"] += 1
                st.write_atomic(self.path, json.dumps(self.rec, indent=1, sort_keys=True) + "\n")
        except (st.Refused, OSError):
            pass   # the registry is busy, or the file held open: the next write carries this one
        return True

    def remove(self):
        try:
            with _lock(self.home):
                _remove(self.path, self.rec)
        except _state().Refused:
            _remove(self.path, self.rec)


def _new_id(now):
    return time.strftime("%Y%m%dT%H%M%SZ", time.gmtime(now)) + f"-{os.getpid()}"


def register(home, repo, task, session, lanes, every, hours, adopt, runner=None):
    """Write this process's record after the duplicate guard; the record, or Broken."""
    st, runner = _state(), runner or _runner()
    space, me = pid_space(), os.getpid()
    start = runner.process_start(me)
    if type(start) is not int:
        raise Broken("no-identity: the OS gives no start time for this process")
    took, seq = [], 0
    for _ in range(3):
        rivals = []
        with _lock(home):
            for path, rec in _records(home):
                if not isinstance(rec, dict) or (rec.get("project"), rec.get("task"),
                                                 rec.get("session")) != (repo, task, session):
                    continue
                state = judge(rec, runner, space)
                if state == "dead":
                    _remove(path, rec)
                    took.append(rec.get("id"))
                    seq = max(seq, rec.get("seq") if type(rec.get("seq")) is int else 0)
                    print(f"WATCH reclaimed {rec.get('id')} pid={rec.get('pid')} (not running)",
                          file=sys.stderr)
                elif state == "live":
                    rivals.append((path, rec))
            if not rivals:
                now = time.time()
                rec = {"schema": SCHEMA, "id": _new_id(now), "pid": me, "pid_start": start,
                       "pid_space": space, "session": session, "project": repo, "task": task,
                       "lanes": lanes, "started": _now_iso(now), "last_tick": _now_iso(now),
                       "every_s": every, "hours": hours, "seq": seq, "took_over": took,
                       "counters": {"ticks": 0, "polls": 0, "events": 0, "batches": 0,
                                    "record_writes": 1}}
                rec.update(self_usage())
                st.write_atomic(registry_dir(home) / f"{rec['id']}.json",
                                json.dumps(rec, indent=1, sort_keys=True) + "\n")
                return rec
        path, rival = rivals[0]
        if not adopt:
            raise Broken(f"duplicate {rival.get('id')} pid={rival.get('pid')} (a live watcher "
                         f"holds session {session} task {task}; --adopt takes it over)")
        for path, rival in rivals:
            if _stop_one(path, rival, STOP_GRACE_S, runner) != "stopped":
                raise Broken(f"adopt-failed {rival.get('id')} pid={rival.get('pid')}: still running")
            took.append(rival.get("id"))
            seq = max(seq, rival.get("seq") if type(rival.get("seq")) is int else 0)
            print(f"WATCH adopted {rival.get('id')} pid={rival.get('pid')}", file=sys.stderr)
    raise Broken("duplicate: another watcher keeps starting for this session and task")


def _stop_signals(flag):
    """SIGINT, SIGTERM, SIGHUP (POSIX) and Ctrl-Break (Windows) set flag[0]; the old handlers."""
    def on(signum, frame):
        flag[0] = signum
    old = {}
    for name in ("SIGINT", "SIGTERM", "SIGHUP", "SIGBREAK"):
        sig = getattr(signal, name, None)
        if sig is not None:
            try:
                old[sig] = signal.signal(sig, on)
            except (OSError, ValueError):
                pass
    return old


def watch(home, repo, task, session, lanes=(), every=DEFAULT_EVERY_S, hours=DEFAULT_HOURS,
          adopt=False, once=False, record_every=RECORD_EVERY_S, sources=None, emit=None):
    """One watch, as `watch` runs it: (exit code, the one line). `sources` are polled each poll.
    The stop signals are caught from before the record exists until after `emit(line)` ran (when
    given), so a stop that crosses the watcher's own exit neither leaves its record nor kills it
    before its line is out."""
    runner = _runner()
    stop = [0]
    old = _stop_signals(stop)
    try:
        rec = register(home, repo, task, session, list(lanes), every, hours, adopt, runner)
        w = _Watch(home, rec, runner, record_every, stop)
        try:
            code, line = _loop(w, rec, sources, every, hours, once, record_every)
        finally:
            try:
                w.remove()
            except OSError as e:   # never instead of the line: a record left is reclaimed later
                print(f"WATCH cannot remove {w.path.as_posix()}: {e}", file=sys.stderr)
        if emit is not None:
            emit(line)
        return code, line
    finally:
        for sig, handler in old.items():
            try:
                signal.signal(sig, handler)
            except (OSError, ValueError, TypeError):
                pass


def _loop(w, rec, sources, every, hours, once, record_every):
    sources = list(sources or [])
    t0 = time.monotonic()
    next_poll, next_write = t0, t0 + record_every
    while True:
        now = time.monotonic()
        if w.stop_requested():
            return 0, "WATCH END stopped"
        if now - t0 >= hours * 3600:
            return 0, f"WATCH END hours {hours:g}"
        if now >= next_poll:
            rec["counters"]["polls"] += 1
            events = []
            for s in sources:
                events.extend(s.poll(time.time()))
            if events:
                rec["seq"] += 1
                rec["counters"]["events"] += len(events)
                rec["counters"]["batches"] += 1
                line = format_batch(rec["seq"], events)
                notify(rec, rec["seq"], line)
                return 0, line
            if once:
                return 0, "WATCH END once"
            next_poll = now + every
        rec["counters"]["ticks"] += 1
        if now >= next_write:
            if not w.write():
                return 0, "WATCH END stopped"
            next_write = now + record_every
        time.sleep(max(0.0, min(SLICE_S, next_poll - time.monotonic(),
                                next_write - time.monotonic())) or 0.05)


# --- the command line ----------------------------------------------------------------------------

class _Parser(argparse.ArgumentParser):
    def error(self, message):
        raise Broken(f"usage: {message}")


def _at_least(floor):
    """An argparse type: a finite number above 0 and at least `floor`."""
    def check(text):
        try:
            v = float(text)
        except ValueError:
            raise argparse.ArgumentTypeError(f"not a number: {text}")
        if not (v > 0 and v >= floor) or v == float("inf"):
            raise argparse.ArgumentTypeError(f"below {floor:g}: {text}" if floor else f"not above 0: {text}")
        return v
    return check


_positive = _at_least(0)


def _lanes(text):
    try:
        lanes = [int(x) for x in text.split(",") if x.strip()]
    except ValueError:
        raise argparse.ArgumentTypeError(f"lanes are whole numbers separated by commas: {text}")
    if any(n <= 0 for n in lanes) or len(set(lanes)) != len(lanes):
        raise argparse.ArgumentTypeError(f"lanes are distinct numbers above 0: {text}")
    return lanes


def _parser():
    p = _Parser(prog="lipok_watch.py", description=__doc__.split("\n\n")[0],
                formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", parser_class=_Parser)
    sub.required = True
    w = sub.add_parser("watch", help="watch one task for one Manager session until a batch")
    w.add_argument("--repo", required=True)
    w.add_argument("--task", required=True)
    w.add_argument("--session", required=True, help="the Manager's session id")
    w.add_argument("--lanes", type=_lanes, default=[], help="lane numbers, e.g. 1,2")
    w.add_argument("--adopt", action="store_true", help="take over a live watcher of this session and task")
    w.add_argument("--every", type=_at_least(MIN_EVERY_S), default=DEFAULT_EVERY_S, help="seconds between polls")
    w.add_argument("--hours", type=_positive, default=DEFAULT_HOURS, help="the longest it runs")
    w.add_argument("--record-every", type=_at_least(MIN_RECORD_EVERY_S), default=RECORD_EVERY_S,
                   help="seconds between record writes (at least this long apart)")
    w.add_argument("--once", action="store_true", help="poll once, then end")
    sub.add_parser("list", help="the registered watchers")
    s = sub.add_parser("stop", help="stop a task's watchers, by identity")
    s.add_argument("--repo", required=True)
    s.add_argument("--task", required=True)
    s.add_argument("--grace", type=_positive, default=STOP_GRACE_S,
                   help="seconds a watcher gets to end itself")
    return p


def _check_ids(a):
    if not REPO_RE.fullmatch(a.repo):
        raise Broken(f"bad --repo {a.repo!r}: owner/name")
    if not TASK_RE.fullmatch(a.task):
        raise Broken(f"bad --task {a.task!r}: t<n>")
    if getattr(a, "session", None) is not None and not SESSION_RE.fullmatch(a.session):
        raise Broken(f"bad --session {a.session!r}: letters, digits and . _ : - only")


def _fmt(v):
    return "-" if v in (None, "", []) else ",".join(map(str, v)) if isinstance(v, list) else str(v)


def main(argv=None, sources=None):
    try:
        a = _parser().parse_args(argv)
        if a.cmd == "watch":
            _check_ids(a)
            code, _ = watch(lipok_home(), a.repo, a.task, a.session, a.lanes, a.every, a.hours,
                            a.adopt, a.once, a.record_every, sources,
                            emit=lambda line: print(line, flush=True))
            return code
        if a.cmd == "list":
            items = list_watchers()
            for r in items:
                if r["state"] == "broken":
                    print(f"{r['id']} broken file={r['file']}")
                    continue
                print(f"{r.get('id')} {r['state']} pid={r.get('pid')} project={_fmt(r.get('project'))} "
                      f"task={_fmt(r.get('task'))} session={_fmt(r.get('session'))} "
                      f"lanes={_fmt(r.get('lanes'))} seq={_fmt(r.get('seq'))} "
                      f"last_tick={_fmt(r.get('last_tick'))} rss={_fmt(r.get('rss_bytes'))} "
                      f"cpu={_fmt(r.get('cpu_s'))}")
            live = sum(r["state"] == "live" for r in items)
            dead = sum(r["state"] == "dead" for r in items)
            print(f"WATCHERS {len(items)} live={live} dead={dead}")
            return 0
        _check_ids(a)
        res = stop_task_watchers(a.repo, a.task, grace=a.grace)
        for r in res["stopped"]:
            print(f"STOPPED {r.get('id')} pid={r.get('pid')}")
        for r in res["reclaimed"]:
            print(f"RECLAIMED {r.get('id')} pid={r.get('pid')}")
        for r, why in res["failed"]:
            print(f"FAILED {r.get('id')} pid={r.get('pid')}: {why}")
        print(f"STOPPED {len(res['stopped'])} reclaimed={len(res['reclaimed'])}")
        return 4 if res["failed"] else 0
    except Broken as e:
        print(f"ERROR {e}", flush=True)
        return 2
    except Exception as e:   # lipok_state's Refused (a lock held too long) and anything unforeseen
        print(f"ERROR {type(e).__name__.lower()}: {e}", flush=True)
        return 2


if __name__ == "__main__":
    sys.exit(main())
