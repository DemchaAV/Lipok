"""The watcher bench: the 1.1.0 watchers against `lipok_watch.py watch`, on a synthetic machine.
Run with `python -I` through tests/bench/run.sh (it passes the Git Bash to use on Windows).

  bash tests/bench/run.sh [--out DIR] [--projects P] [--lanes N] [--minutes M] [--factor F]
                          [--configs baseline,watch | watch | baseline] [--baseline-ref REF]
                          [--smoke | --self-test]

It builds, in a temporary folder, P projects (default 10) with one task of N lanes each (default
5) - a worker per lane, so P x N workers (50 by default) - with generated lane states, item
reports, worker transcripts and a fake GitHub (fakegh.py beside this file, on PATH as `gh` and in LIPOK_GH; it counts every
call). Beside each worker's transcript is one executor's (`<worker stem>/subagents/agent-<id>.jsonl`,
where both watchers look for a worker's subagents), written whenever its worker writes, so the
machine holds 2 x P x N agents. Lanes 1-5 carry the scripted events below; lanes 6..N are working
lanes with no event, so anything notified on them is false. The baseline runs the tree's own
scripts, or with --baseline-ref REF those of REF (`git archive REF skills/lipok/scripts` into the
bench's run folder; never an installed copy); `watch` always runs the tree's.
--configs runs one configuration alone (both by default).
LIPOK_HOME, HOME and the transcripts' root (LIPOK_PROJECTS_DIR) point into that folder;
nothing reads ~/.lipok, the real gh or GitHub. Every process it starts is its own: on Windows each
configuration's processes run in a job object of the bench (killed with the job), elsewhere each
in a new session the bench ends by the process group of a child it has not reaped.

The configurations, over the same world:
  baseline  the 1.1.0 watchers: per lane watch-session.sh on the worker's transcript and
            `lipok.py stall-check --watch` on the lane state, and wait-pr.sh per open PR (the
            worker's; a READY PR whose CI is green is watched with --skip "<head> CI-GREEN")
  watch     `lipok_watch.py watch`, one per Manager and task: P projects -> P watchers; and the
            worker's own wait-pr.sh for each open PR that is not READY yet, which watch does not
            replace (it reports CI for READY PRs only) - shown as its own row

Two phases:
  steady    real scale, every default, M minutes (default 5), nothing scripted (the baseline's
            stall-check exits at once on the two lanes whose READY PR waits on the merge -
            STALL IDLE, a wake at the start): memory (peak and
            average of the summed RSS - the working set on Windows), CPU seconds (the job's
            total on Windows, the reaped processes' rusage elsewhere), processes (peak at once,
            and started - every fork - where the OS counts them), GitHub calls, wakes.
  timeline  scripted events, compressed by F (default 10): every window of the watchers that
            can be compressed is divided by F (lipok_watch's test-only LIPOK_WATCH_*_S - its
            machine sample's 300 s period included, so the bench pays for the samples a watcher
            takes -, --every; wait-pr.sh --every; stall-check --every and --window-h), and latencies
            are multiplied back by F. watch-session.sh cannot be compressed (its 60 s poll and
            2-minute error rule are fixed): it runs at real scale with --quiet-min round(20/F),
            and its latencies are real seconds. Per project:
              lane 1  a READY PR (green, verified) is merged         -> merge
              lane 2  a READY PR's pending CI fails                  -> ci
              lane 3  the worker's turn dies on an API error (odd projects) or a usage limit
                      (even ones)                                    -> error
              lane 4  the worker's transcript goes still             -> quiet
              lane 5  the worker's lane-state turns REVIEWED and the
                      Manager stamps nothing                         -> unseen
            Lanes 1 and 2 wait on the merge: their workers are still (a quiet transcript is no
            news there). A wake is an exit of a watcher (the Manager's turn); the bench re-arms
            as the Manager would: watch with --resume --ack <seq>; watch-session.sh after a
            QUIET that is no news; wait-pr.sh after a CI event with --skip; never after an
            expected event; stall-check never (an idle lane would wake it at once again).
            A false notification is a part of a wake that is no scripted event, or one that
            was already notified.

Asserted for watch (GO targets, in real-equivalent seconds, measured <= target / F + 2 s - the 2 s
being the costs that do not shrink with F: process start, the loop's 1-s slice, the call): each
scripted event notified exactly once, nothing else notified, and
  error/limit  <= 2 min still rule + 1 poll + coalescing   (155 s from the error record)
  quiet        <= the quiet window + 1 poll + coalescing   (35 s past the window)
  ci           <= 3 min from the change (a READY PR)
  merge        <= 3 min from the merge (a READY PR)
  unseen       <= the unseen window + 1 poll + coalescing  (35 s past the window)
and, as a check of the harness, that the baseline sees its own events (merge, ci, error, quiet).

--smoke: the timeline of the watch configuration alone (watch and the kept wait-pr.sh), 1 project, F 30 (about a minute; the CI step).
--self-test: the bench's own tests (seconds; the CI step too): the classification of wakes and the
latencies, the Manager's re-arm, the GO checks at and past their limits, the fake gh read by wait-pr.sh --once
and as graphql, the process groups' CPU, memory, counts and their end, and the stop, in either
configuration, when `gh` is not the fake; the lanes past 5, the executors' transcripts, and the
baseline's source (the tree's, a ref's archive, a ref that does not exist).
The report goes to stdout; with --out it is kept there with results.json. The last line is
`watch bench: PASS=<n> FAIL=<m>`; exit 0 when FAIL is 0.
"""
import argparse
import contextlib
import datetime
import io
import json
import os
import pathlib
import re
import shlex
import shutil
import signal
import statistics
import subprocess
import sys
import tarfile
import tempfile
import time

HERE = pathlib.Path(__file__).resolve().parent
SCRIPTS = HERE.parent.parent / "skills" / "lipok" / "scripts"
TASK = "t1"
LANES = 5                # the scripted lanes; --lanes adds working lanes past them
CONFIGS = {"baseline,watch": ("baseline", "watch"), "watch": ("watch",), "baseline": ("baseline",)}
# the defaults of the scripts measured (seconds unless named)
QUIET_MIN, ERROR_STILL, UNSEEN, SLACK, COALESCE, EVERY = 20, 120, 600, 120, 5, 30
GH_FAST, GH_SLOW, GH_SETTLE, GH_MISSING, GH_BACKOFF = 60, 300, 60, 1200, 900
PROGRESS_H, STALL_EVERY, WAITPR_EVERY, WAIT_DIR = 3, 300, 180, 1800
WATCH_SAMPLE = 300       # lipok_watch's machine sample period (SAMPLE_EVERY_S)
# GO targets, real-equivalent seconds: (measured from, limit)
TARGETS = {"error": ("raw", ERROR_STILL + EVERY + COALESCE), "quiet": ("past", EVERY + COALESCE),
           "ci": ("raw", 180), "merge": ("raw", 180), "unseen": ("past", EVERY + COALESCE)}
TOL_S = 2.0
LANE_OF = {"merge": 1, "ci": 2, "error": 3, "quiet": 4, "unseen": 5}
AT_EQ = {"error": 300, "unseen": 400, "ci": 500, "merge": 600}   # real-equivalent s after the start
KINDS = ("error", "quiet", "ci", "merge", "unseen")
REARM_S = 0.5            # the Manager's turn between a wake and the re-arm (real seconds)
SAMPLE_S = 1.0


def stamp(t=None):
    t = time.time() if t is None else t
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _replace(tmp, path):
    for _ in range(100):   # Windows: a reader holding the file refuses the swap for a moment
        try:
            os.replace(tmp, path)
            return
        except PermissionError:
            time.sleep(0.02)
    os.replace(tmp, path)


def write_text(path, text):
    path = pathlib.Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text, encoding="utf-8", newline="\n")
    _replace(tmp, path)


def write_fields(path, fields):
    write_text(path, "".join(f"{k}: {v}\n" for k, v in fields.items()))


# --- process groups: the bench's own processes, measured -----------------------------------------

class _Win:
    """kernel32 for job objects, built once."""
    api = None

    @classmethod
    def get(cls):
        if cls.api is None:
            import ctypes
            from ctypes import wintypes as w
            k = ctypes.WinDLL("kernel32", use_last_error=True)

            class Basic(ctypes.Structure):
                _fields_ = [("PerProcessUserTimeLimit", ctypes.c_longlong),
                            ("PerJobUserTimeLimit", ctypes.c_longlong), ("LimitFlags", w.DWORD),
                            ("MinimumWorkingSetSize", ctypes.c_size_t),
                            ("MaximumWorkingSetSize", ctypes.c_size_t), ("ActiveProcessLimit", w.DWORD),
                            ("Affinity", ctypes.c_size_t), ("PriorityClass", w.DWORD),
                            ("SchedulingClass", w.DWORD)]

            class Ext(ctypes.Structure):
                _fields_ = [("Basic", Basic), ("Io", ctypes.c_ulonglong * 6),
                            ("ProcessMemoryLimit", ctypes.c_size_t), ("JobMemoryLimit", ctypes.c_size_t),
                            ("PeakProcessMemoryUsed", ctypes.c_size_t), ("PeakJobMemoryUsed", ctypes.c_size_t)]

            class Acct(ctypes.Structure):
                _fields_ = [("TotalUserTime", ctypes.c_longlong), ("TotalKernelTime", ctypes.c_longlong),
                            ("ThisPeriodTotalUserTime", ctypes.c_longlong),
                            ("ThisPeriodTotalKernelTime", ctypes.c_longlong),
                            ("TotalPageFaultCount", w.DWORD), ("TotalProcesses", w.DWORD),
                            ("ActiveProcesses", w.DWORD), ("TotalTerminatedProcesses", w.DWORD)]

            class Pids(ctypes.Structure):
                _fields_ = [("Assigned", w.DWORD), ("InList", w.DWORD), ("Ids", ctypes.c_size_t * 4096)]

            class Pmc(ctypes.Structure):
                _fields_ = [("cb", w.DWORD), ("PageFaultCount", w.DWORD)] + [
                    (n, ctypes.c_size_t) for n in (
                        "PeakWorkingSetSize", "WorkingSetSize", "QuotaPeakPagedPoolUsage",
                        "QuotaPagedPoolUsage", "QuotaPeakNonPagedPoolUsage", "QuotaNonPagedPoolUsage",
                        "PagefileUsage", "PeakPagefileUsage")]

            class Thread(ctypes.Structure):
                _fields_ = [("dwSize", w.DWORD), ("cntUsage", w.DWORD), ("th32ThreadID", w.DWORD),
                            ("th32OwnerProcessID", w.DWORD), ("tpBasePri", w.LONG),
                            ("tpDeltaPri", w.LONG), ("dwFlags", w.DWORD)]

            k.CreateJobObjectW.restype = w.HANDLE
            k.CreateJobObjectW.argtypes = [ctypes.c_void_p, w.LPCWSTR]
            k.SetInformationJobObject.argtypes = [w.HANDLE, ctypes.c_int, ctypes.c_void_p, w.DWORD]
            k.QueryInformationJobObject.argtypes = [w.HANDLE, ctypes.c_int, ctypes.c_void_p, w.DWORD,
                                                    ctypes.c_void_p]
            k.AssignProcessToJobObject.argtypes = [w.HANDLE, w.HANDLE]
            k.TerminateJobObject.argtypes = [w.HANDLE, ctypes.c_uint]
            k.OpenProcess.restype = w.HANDLE
            k.OpenProcess.argtypes = [w.DWORD, w.BOOL, w.DWORD]
            k.K32GetProcessMemoryInfo.argtypes = [w.HANDLE, ctypes.c_void_p, w.DWORD]
            k.CloseHandle.argtypes = [w.HANDLE]
            k.CreateToolhelp32Snapshot.restype = w.HANDLE
            k.CreateToolhelp32Snapshot.argtypes = [w.DWORD, w.DWORD]
            k.Thread32First.argtypes = [w.HANDLE, ctypes.c_void_p]
            k.Thread32Next.argtypes = [w.HANDLE, ctypes.c_void_p]
            k.OpenThread.restype = w.HANDLE
            k.OpenThread.argtypes = [w.DWORD, w.BOOL, w.DWORD]
            k.ResumeThread.restype = w.DWORD
            k.ResumeThread.argtypes = [w.HANDLE]
            cls.api = (ctypes, k, Ext, Acct, Pids, Pmc, Thread)
        return cls.api


class WinGroup:
    """One job object: every process started here, and every process those start, is in it from
    its first instruction (started suspended, assigned, then resumed). CPU and the count of
    processes are the job's totals (exited processes included); the job is closed with
    kill-on-close, so a bench that dies takes its processes with it."""

    def __init__(self):
        ctypes, k, Ext, *_ = _Win.get()
        self.job = k.CreateJobObjectW(None, None)
        if not self.job:
            raise OSError(f"CreateJobObject failed: {ctypes.get_last_error()}")
        info = Ext()
        info.Basic.LimitFlags = 0x2000   # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        if not k.SetInformationJobObject(self.job, 9, ctypes.byref(info), ctypes.sizeof(info)):
            raise OSError(f"SetInformationJobObject failed: {ctypes.get_last_error()}")
        self.procs = []
        self.closed = None

    def _resume(self, pid):
        ctypes, k, *_rest, Thread = _Win.get()
        snap = k.CreateToolhelp32Snapshot(0x4, 0)   # TH32CS_SNAPTHREAD
        if not snap or snap == ctypes.c_void_p(-1).value:
            raise OSError(f"CreateToolhelp32Snapshot failed: {ctypes.get_last_error()}")
        n = 0
        try:
            te = Thread()
            te.dwSize = ctypes.sizeof(te)
            ok = k.Thread32First(snap, ctypes.byref(te))
            while ok:
                if te.th32OwnerProcessID == pid:
                    h = k.OpenThread(0x2, False, te.th32ThreadID)   # THREAD_SUSPEND_RESUME
                    if h:
                        k.ResumeThread(h)
                        k.CloseHandle(h)
                        n += 1
                ok = k.Thread32Next(snap, ctypes.byref(te))
        finally:
            k.CloseHandle(snap)
        if not n:
            raise OSError(f"no thread of pid {pid} to resume")

    def start(self, argv, env, out):
        ctypes, k, *_ = _Win.get()
        with open(out, "wb") as f:
            # CREATE_SUSPENDED | CREATE_NEW_PROCESS_GROUP | CREATE_NO_WINDOW
            p = subprocess.Popen(argv, env=env, stdout=f, stderr=subprocess.STDOUT,
                                 stdin=subprocess.DEVNULL, creationflags=0x4 | 0x200 | 0x08000000)
        ok = k.AssignProcessToJobObject(self.job, int(p._handle))
        err = ctypes.get_last_error()
        if not ok:
            p.kill()   # still suspended, never ran: TerminateProcess on our own handle
            p.wait()
            raise OSError(f"AssignProcessToJobObject failed: {err}")
        self._resume(p.pid)
        self.procs.append(p)
        return p

    @staticmethod
    def poll(p):
        return p.poll()

    def _acct(self):
        ctypes, k, _Ext, Acct, *_ = _Win.get()
        a = Acct()
        if not k.QueryInformationJobObject(self.job, 1, ctypes.byref(a), ctypes.sizeof(a), None):
            raise OSError(f"QueryInformationJobObject failed: {ctypes.get_last_error()}")
        return a

    def sample(self):
        """(summed working set in bytes, processes alive)."""
        ctypes, k, _Ext, _Acct, Pids, Pmc, _T = _Win.get()
        ids = Pids()
        if not k.QueryInformationJobObject(self.job, 3, ctypes.byref(ids), ctypes.sizeof(ids), None):
            return None, self._acct().ActiveProcesses
        rss = 0
        for i in range(ids.InList):
            h = k.OpenProcess(0x1000 | 0x10, False, int(ids.Ids[i]))   # QUERY_LIMITED | VM_READ
            if not h:
                continue
            try:
                m = Pmc()
                m.cb = ctypes.sizeof(m)
                if k.K32GetProcessMemoryInfo(h, ctypes.byref(m), m.cb):
                    rss += m.WorkingSetSize
            finally:
                k.CloseHandle(h)
        return rss, int(ids.InList)

    def close(self):
        """End every process of the job; (CPU seconds, processes ever in the job)."""
        if self.closed is None:
            _c, k, *_ = _Win.get()
            a = self._acct()
            self.closed = ((a.TotalUserTime + a.TotalKernelTime) / 1e7, int(a.TotalProcesses))
            k.TerminateJobObject(self.job, 1)
            for p in self.procs:
                try:
                    p.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    pass
            k.CloseHandle(self.job)
        return self.closed


class PosixGroup:
    """Each process in a new session (its pid is the session and group id); CPU is the rusage
    wait4 returns when the bench reaps it (its own and its reaped children's); the memory and the
    processes alive are read from /proc by session (n/a without /proc). Processes started by them
    are not counted on these systems (None)."""

    def __init__(self):
        self.live, self.cpu, self.closed = {}, 0.0, None

    def start(self, argv, env, out):
        with open(out, "wb") as f:
            p = subprocess.Popen(argv, env=env, stdout=f, stderr=subprocess.STDOUT,
                                 stdin=subprocess.DEVNULL, start_new_session=True)
        self.live[p.pid] = p
        return p

    def _reap(self, p, flags):
        pid, status, ru = os.wait4(p.pid, flags)
        if pid == 0:
            return None
        self.cpu += ru.ru_utime + ru.ru_stime
        p.returncode = os.waitstatus_to_exitcode(status)
        self.live.pop(p.pid, None)
        return p.returncode

    def poll(self, p):
        if p.pid not in self.live:
            return p.returncode
        return self._reap(p, os.WNOHANG)

    def sample(self):
        if not os.path.isdir("/proc/self"):
            return None, len(self.live)
        page, rss, n = os.sysconf("SC_PAGE_SIZE"), 0, 0
        sids = set(self.live)
        for e in os.scandir("/proc"):
            if not e.name.isdigit():
                continue
            try:
                with open(f"/proc/{e.name}/stat", "rb") as f:
                    st = f.read().rsplit(b")", 1)[1].split()
                if int(st[3]) not in sids:
                    continue
                with open(f"/proc/{e.name}/statm", "rb") as f:
                    rss += int(f.read().split()[1]) * page
                n += 1
            except (OSError, ValueError, IndexError):
                continue
        return rss, n

    def close(self):
        if self.closed is None:
            for sig in (signal.SIGTERM, signal.SIGKILL):
                for pid in list(self.live):   # not reaped yet: the group id is still ours
                    try:
                        os.killpg(pid, sig)
                    except OSError:
                        pass
                end = time.time() + 3
                while self.live and time.time() < end:
                    for p in list(self.live.values()):
                        self._reap(p, os.WNOHANG)
                    time.sleep(0.05)
            for p in list(self.live.values()):
                self._reap(p, 0)
            self.closed = (self.cpu, None)
        return self.closed


def new_group():
    return WinGroup() if os.name == "nt" else PosixGroup()


# --- the baseline's scripts ----------------------------------------------------------------------

BASELINE_NEEDS = ("lipok.py", "wait-pr.sh", "watch-session.sh")


def baseline_scripts(ref, dest):
    """skills/lipok/scripts as they are at `ref` of this repository (`git archive`, read with
    tarfile) under `dest`; the folder holding them. A ref git does not know, or an archive without
    the baseline's three scripts, stops the bench (SystemExit) before anything starts."""
    repo = HERE.parent.parent
    git = shutil.which("git")
    if not git:
        raise SystemExit("bench: --baseline-ref needs git on PATH: stopped")
    p = subprocess.run([git, "-C", str(repo), "archive", "--format=tar", f"{ref}^{{commit}}",
                        "skills/lipok/scripts"], capture_output=True, stdin=subprocess.DEVNULL)
    if p.returncode != 0:
        err = p.stderr.decode("utf-8", "replace").strip().splitlines()
        raise SystemExit(f"bench: --baseline-ref {ref}: git archive failed: "
                         f"{err[-1] if err else p.returncode}: stopped")
    dest = pathlib.Path(dest)
    dest.mkdir(parents=True, exist_ok=True)
    with tarfile.open(fileobj=io.BytesIO(p.stdout)) as tf:
        if hasattr(tarfile, "data_filter"):
            tf.extractall(dest, filter="data")
        else:
            tf.extractall(dest)   # before 3.12: no filter; the archive is this repository's own
    out = dest / "skills" / "lipok" / "scripts"
    missing = [n for n in BASELINE_NEEDS if not (out / n).is_file()]
    if missing:
        raise SystemExit(f"bench: --baseline-ref {ref} has no {', '.join(missing)}: stopped")
    return out


# --- the world -----------------------------------------------------------------------------------

class World:
    """P projects, task t1, N lanes each (5 by default), in <root>: home/ (LIPOK_HOME), projects/
    (the transcripts: each worker's, and its executor's under <stem>/subagents/), userhome/ (HOME),
    bin/gh (the fake on PATH), gh-world.json, gh-calls/. Lanes past 5 are working lanes with no PR
    and no scripted event."""

    def __init__(self, root, projects, timeline, lanes=LANES):
        self.root = pathlib.Path(root)
        self.home, self.tr = self.root / "home", self.root / "projects"
        self.calls, self.gh_world = self.root / "gh-calls", self.root / "gh-world.json"
        self.projects, self.timeline, self.lanes = projects, timeline, lanes
        self.gh = {}
        self.last_write = {}   # (i, n) -> monotonic time of the transcript's last write

    @staticmethod
    def repo(i):
        return f"bench/p{i:02d}"

    @staticmethod
    def session(i):
        return f"bench-mgr-{i:02d}"

    @staticmethod
    def pr(i, n):
        return 1000 * i + n

    @staticmethod
    def head(i, n):
        return f"{i:04x}{n:04x}" + "c" * 32

    def tdir(self, i):
        return self.home / "projects" / self.repo(i).replace("/", "-") / "tasks" / TASK

    def state(self, i, n):
        return self.tdir(i) / "lanes" / str(n) / "state.md"

    def lane_state(self, i, n):
        return self.tdir(i) / "chunks" / f"K{n}" / "lane-state.md"

    def folder(self, i, n):
        return f"bench-p{i:02d}-lane{n}"

    def transcript(self, i, n):
        return self.tr / self.folder(i, n) / f"{i:02d}{n}00000-0000-4000-8000-000000000000.jsonl"

    def executor(self, i, n):
        """The executor's transcript beside the worker's: <worker stem>/subagents/agent-<id>.jsonl."""
        return self.transcript(i, n).with_suffix("") / "subagents" / f"agent-a{i:02d}{n:03d}.jsonl"

    def agents(self):
        """Workers and executors: one of each per lane."""
        return 2 * self.projects * self.lanes

    def ready(self, n):
        return n in (1, 2)

    def has_pr(self, n):
        return n <= 4

    def green(self, i, n):
        s = self.gh[self.repo(i)].get(str(self.pr(i, n)))
        return bool(s) and all(c[1] == "COMPLETED" and c[2] == "SUCCESS" for c in s["checks"])

    def build(self):
        for d in (self.home, self.tr, self.calls, self.root / "userhome", self.root / "bin"):
            d.mkdir(parents=True, exist_ok=True)
        now = stamp()
        for i in range(1, self.projects + 1):
            repo = self.repo(i)
            write_text(self.home / "projects" / repo.replace("/", "-") / "project.json", json.dumps({
                "repo": repo, "base_branch": "main", "required_checks": ["test"],
                "quiet_window_min": QUIET_MIN, "progress_window_h": PROGRESS_H, "max_attempts": 3},
                indent=2))
            self.gh[repo] = {}
            for n in range(1, self.lanes + 1):
                pr = self.pr(i, n) if self.has_pr(n) else None
                key = f"{TASK}/L{n}/K{n}/x#1"
                report = self.tdir(i) / "chunks" / f"K{n}" / "reports" / "x.md"
                if pr:
                    pending = n >= 3 or (n == 2 and self.timeline)
                    self.gh[repo][str(pr)] = {
                        "state": "OPEN", "head": self.head(i, n), "merge": None, "merged_at": None,
                        "checks": [["test", "IN_PROGRESS" if pending else "COMPLETED",
                                    None if pending else "SUCCESS", 9000000 + pr]]}
                if self.ready(n):
                    write_text(report, f"STATUS: WORKING\nKEY: {key}\nTURN: {now}\nITEM: x\n"
                                       f"PR: #{pr}\nBRANCH: b{n}   HEAD: {self.head(i, n)}\n---\n"
                                       f"synthetic\n---\nPLAN-NOTE: x\n")
                write_fields(self.lane_state(i, n), {
                    "task": TASK, "lane": n, "repo": repo, "chunk": f"K{n}", "item": "x", "slug": "x",
                    "attempt": 1, "key": key, "status": "REVIEWED" if self.ready(n) else "WORKING",
                    "report": report.as_posix(), "pr": pr or "none", "watch": "none",
                    "gate-run": "none", "rerun": "none", "last-turn": "none", "turn": "none",
                    "booked": "none", "paused": "no", "planned-attempts": "none"})
                write_fields(self.state(i, n), {
                    "task": TASK, "lane": n, "repo": repo, "worker": f"w{n}",
                    "worker-dir": self.folder(i, n), "branch-name": f"b{n}", "chunk": f"K{n}",
                    "chunk-key": f"{TASK}/L{n}/K{n}", "chunk-status": "WORKING",
                    "lane-state": self.lane_state(i, n).as_posix(),
                    "pr": pr if self.ready(n) else "none",
                    "pr-status": "READY" if self.ready(n) else "none", "booked": "none",
                    "worker-watch": "none", "stall-watch": "none", "pending": "none",
                    "last-line": now, "progress-line": now, "loop-ack": "none",
                    "death-turn": "none", "paused": "no", "wait-since": "none", "wait-kind": "none",
                    "merge-wait-min": "0", "decision-wait-min": "0"})
                t = self.transcript(i, n)
                t.parent.mkdir(parents=True, exist_ok=True)
                t.write_text(json.dumps({"type": "summary", "summary": "a synthetic session"}) + "\n" +
                             json.dumps({"type": "user", "message": {"role": "user",
                                                                     "content": "Start the item."}}) + "\n",
                             encoding="utf-8", newline="\n")
                x = self.executor(i, n)
                x.parent.mkdir(parents=True, exist_ok=True)
                x.write_text(json.dumps({"type": "user", "isSidechain": True, "message": {
                    "role": "user", "content": "Use the item brief."}}) + "\n",
                    encoding="utf-8", newline="\n")
                self.append(i, n)
        self.write_gh()

    def write_gh(self):
        write_text(self.gh_world, json.dumps(self.gh))

    def append(self, i, n, records=None):
        """The worker writes; a working write (no records given) is its executor's too - a
        scripted record (an event) is the worker's alone."""
        working = not records
        records = records or [{"type": "assistant", "message": {"role": "assistant", "content": [
            {"type": "text", "text": "working on the item"}]}}]
        with open(self.transcript(i, n), "a", encoding="utf-8", newline="\n") as f:
            for r in records:
                f.write(json.dumps(r) + "\n")
        if working:
            with open(self.executor(i, n), "a", encoding="utf-8", newline="\n") as f:
                f.write(json.dumps({"type": "assistant", "isSidechain": True, "message": {
                    "role": "assistant", "content": [{"type": "text", "text": "running the tests"}]}}) + "\n")
        self.last_write[(i, n)] = time.monotonic()

    # the scripted events
    def ev_error(self, i):
        text = "You've hit your session limit · resets 5pm" if i % 2 == 0 else "API Error: 529 Overloaded"
        self.append(i, LANE_OF["error"], [
            {"type": "user", "message": {"role": "user", "content": "Go on."}},
            {"type": "assistant", "isApiErrorMessage": True,
             "message": {"role": "assistant", "content": [{"type": "text", "text": text}]}}])

    def ev_unseen(self, i):
        p = self.lane_state(i, LANE_OF["unseen"])
        text = p.read_text(encoding="utf-8").replace("status: WORKING", "status: REVIEWED")
        write_text(p, text)

    def ev_ci(self, i):
        s = self.gh[self.repo(i)][str(self.pr(i, LANE_OF["ci"]))]
        s["checks"] = [[c[0], "COMPLETED", "FAILURE", c[3]] for c in s["checks"]]
        self.write_gh()

    def ev_merge(self, i):
        s = self.gh[self.repo(i)][str(self.pr(i, LANE_OF["merge"]))]
        s.update(state="MERGED", merge="d" * 40, merged_at=time.time())
        self.write_gh()


# --- one configuration in one phase --------------------------------------------------------------

class Watcher:
    def __init__(self, kind, i, n, argv, env):
        self.kind, self.i, self.n, self.argv, self.env = kind, i, n, argv, env
        self.proc, self.started, self.first_start, self.runs = None, None, None, 0


def canon(word):
    """The scripted event a watcher's word names; any other word is `other:<word>`."""
    return {"SESSION-ERROR": "error", "SESSION-LIMIT": "error", "SESSION-QUIET": "quiet",
            "UNSEEN-READY": "unseen", "MERGED": "merge", "CI-FAIL": "ci"}.get(word, f"other:{word}")


class Run:
    def __init__(self, a, phase, config, root):
        self.a, self.phase, self.config = a, phase, config
        self.timeline = phase == "timeline"
        self.f = a.factor if self.timeline else 1.0
        self.world = World(root, a.projects, self.timeline, a.lanes)
        # the baseline's scripts: the tree's, or those of --baseline-ref; watch always the tree's
        self.scripts = (a.baseline_dir or SCRIPTS) if config == "baseline" else SCRIPTS
        self.py = sys.executable
        self.bash = a.bash
        # watch-session.sh's quiet window is whole minutes; watch gets the same real window
        self.ws_quiet_min = max(1, round(QUIET_MIN / self.f)) if self.timeline else QUIET_MIN
        if self.timeline and a.smoke:
            self.quiet_s = QUIET_MIN * 60 / self.f
        else:
            self.quiet_s = self.ws_quiet_min * 60
        self.watchers, self.groups, self.wakes = [], {}, []
        self.ticks = []     # one per sample: {group: (rss bytes or None, processes alive)}
        self.pending = []   # (due, watcher, extra argv)

    # env and commands
    def env(self):
        w = self.world
        e = {k: v for k, v in os.environ.items()
             if not k.startswith(("LIPOK_", "FAKE_GH", "BENCH_GH", "GH_", "GITHUB_TOKEN"))}
        e.update(LIPOK_HOME=w.home.as_posix(), LIPOK_PROJECTS_DIR=w.tr.as_posix(),
                 HOME=(w.root / "userhome").as_posix(),
                 LIPOK_GH=" ".join(shlex.quote(x) for x in (pathlib.Path(self.py).as_posix(), "-I",
                                                            (HERE / "fakegh.py").as_posix())),
                 BENCH_GH_WORLD=w.gh_world.as_posix(), BENCH_GH_CALLS=w.calls.as_posix(),
                 PATH=str(w.root / "bin") + os.pathsep + os.environ.get("PATH", ""))
        if self.timeline and self.config == "watch":
            f = self.f
            e.update({"LIPOK_WATCH_ERROR_STILL_S": ERROR_STILL / f, "LIPOK_WATCH_QUIET_S": self.quiet_s,
                      "LIPOK_WATCH_UNSEEN_S": UNSEEN / f, "LIPOK_WATCH_SEEN_SLACK_S": SLACK / f,
                      "LIPOK_WATCH_COALESCE_S": COALESCE / f, "LIPOK_WATCH_PROGRESS_S": PROGRESS_H * 3600 / f,
                      "LIPOK_WATCH_WAIT_DIR_S": WAIT_DIR / f, "LIPOK_WATCH_GH_FAST_S": GH_FAST / f,
                      "LIPOK_WATCH_GH_SLOW_S": GH_SLOW / f, "LIPOK_WATCH_GH_SETTLE_S": GH_SETTLE / f,
                      "LIPOK_WATCH_GH_MISSING_S": GH_MISSING / f,
                      "LIPOK_WATCH_GH_BACKOFF_MAX_S": GH_BACKOFF / f,
                      "LIPOK_WATCH_SAMPLE_S": WATCH_SAMPLE / f})
            e = {k: str(v) for k, v in e.items()}
        return e

    def shim(self):
        """bin/gh: the fake, for wait-pr.sh (a POSIX shell script; Git Bash runs it on Windows)."""
        p = self.world.root / "bin" / "gh"
        p.write_text(f'#!/bin/sh\nexec "{pathlib.Path(self.py).as_posix()}" -I '
                     f'"{(HERE / "fakegh.py").as_posix()}" "$@"\n', encoding="utf-8", newline="\n")
        p.chmod(0o755)

    def preflight(self, env):
        """The `gh` wait-pr.sh finds (both configurations run it) must be the fake: never the real one."""
        want = (self.world.root / "bin" / "gh").as_posix()
        p = subprocess.run([self.bash, "-c", 'g=$(command -v gh) && [ "$g" -ef "$1" ] && echo fake || echo "$g"',
                            "_", want], env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL)
        if p.stdout.strip() != "fake":
            raise SystemExit(f"bench: `gh` in the shell is {p.stdout.strip()!r}, not the fake {want}: stopped")

    def plan(self, env):
        w, f = self.world, self.f
        out = []
        for i in range(1, w.projects + 1):
            repo = w.repo(i)
            if self.config == "watch":
                argv = [self.py, "-I", str(SCRIPTS / "lipok_watch.py"), "watch", "--repo", repo,
                        "--task", TASK, "--session", w.session(i)]
                if self.timeline:
                    argv += ["--every", f"{EVERY / f:g}"]
                out.append(Watcher("watch", i, None, argv, env))
                # watch reports CI for READY PRs only: the worker's own wait-pr.sh still watches
                # its PR until then (lipok_watch.py, "The GitHub source"), so it stays here
                for n in range(1, w.lanes + 1):
                    if w.has_pr(n) and not w.ready(n):
                        out.append(self.wait_pr(i, n, env))
                continue
            for n in range(1, w.lanes + 1):
                argv = [self.bash, (self.scripts / "watch-session.sh").as_posix(), w.folder(i, n),
                        "--quiet-min", str(self.ws_quiet_min)]
                out.append(Watcher("watch-session", i, n, argv, env))
                argv = [self.py, "-I", str(self.scripts / "lipok.py"), "stall-check", str(w.state(i, n)),
                        "--repo", repo, "--watch"]
                if self.timeline:
                    argv += ["--every", str(max(1, round(STALL_EVERY / f))),
                             "--window-h", f"{PROGRESS_H / f:g}"]
                out.append(Watcher("stall-check", i, n, argv, env))
                if w.has_pr(n):
                    out.append(self.wait_pr(i, n, env))
        return out

    def wait_pr(self, i, n, env):
        """The worker's wait-pr.sh on lane n's PR (re-armed with --skip after a green it acted on)."""
        w = self.world
        argv = [self.bash, (self.scripts / "wait-pr.sh").as_posix(), str(w.pr(i, n)), "--repo", w.repo(i)]
        if self.timeline:
            argv += ["--every", str(max(1, round(WAITPR_EVERY / self.f)))]
        if w.ready(n) and w.green(i, n):
            argv += ["--skip", f"{w.head(i, n)} CI-GREEN"]
        return Watcher("wait-pr", i, n, argv, env)

    def start(self, wt, extra=()):
        g = self.groups.get(wt.kind)
        if g is None:   # one group per kind of watcher, made at its first start
            g = self.groups[wt.kind] = new_group()
        wt.runs += 1
        log = self.world.root / "out" / f"{wt.kind}-p{wt.i:02d}-l{wt.n or 0}-{wt.runs}.txt"
        log.parent.mkdir(parents=True, exist_ok=True)
        wt.proc = g.start(list(wt.argv) + list(extra), wt.env, log)
        wt.log, wt.started = log, time.monotonic()
        wt.first_start = wt.first_start or wt.started

    # the Manager's answer to a wake: re-arm or not
    def rearm(self, wt, line):
        if wt.kind == "watch":
            m = re.match(r"WATCH (\d+) ", line)
            return ["--resume", "--ack", m.group(1)] if m else None
        if wt.kind == "watch-session":
            ev = self.parts(wt, line)
            return [] if ev and ev[0][1] == "quiet" and not self.expected(wt.i, ev[0][0], "quiet") else None
        if wt.kind == "wait-pr":
            m = re.match(r"(CI-FAIL|CI-GREEN) ([0-9a-f]+)", line)
            if m and not self.expected(wt.i, wt.n, canon(m.group(1))):
                argv = list(wt.argv)
                if "--skip" in argv:
                    k = argv.index("--skip")
                    del argv[k:k + 2]
                wt.argv = argv
                return ["--skip", f"{m.group(2)} {m.group(1)}"]
        return None

    def expected(self, i, n, kind):
        return self.timeline and kind in LANE_OF and LANE_OF[kind] == n

    def parts(self, wt, line):
        """[(lane, kind, word)] a wake line names."""
        if wt.kind == "watch":
            m = re.match(r"WATCH (\d+) (.+)$", line)
            if not m:
                return [(0, "end" if line.startswith("WATCH END") else "fail", line)]
            out = []
            for part in m.group(2).split(" · "):
                pm = re.match(r"([A-Za-z0-9_-]+):([A-Za-z0-9_-]+) ", part + " ")
                if not pm:
                    out.append((0, "more", part))
                    continue
                subj, word = pm.groups()
                lane = 0
                if subj.startswith("lane") and subj[4:].isdigit():
                    lane = int(subj[4:])
                elif subj.startswith("pr") and subj[2:].isdigit():
                    lane = int(subj[2:]) - 1000 * wt.i
                out.append((lane, canon(word), f"{subj}:{word}"))
            return out
        words = line.split()
        if not words:
            return [(wt.n, "empty", "")]
        word = words[0]
        if word in ("SESSION", "STALL") and len(words) > 1:
            word = f"{word}-{words[1]}"
        return [(wt.n, canon(word), word)]

    # the run
    def go(self):
        w = self.world
        w.build()
        self.shim()
        env = self.env()
        self.preflight(env)
        self.watchers = self.plan(env)
        for wt in self.watchers:
            self.start(wt)
        self.t0 = time.monotonic()
        self.wall0 = time.time()
        if self.timeline:
            if self.a.smoke or self.config == "watch":
                end = max(self.quiet_s, (AT_EQ["unseen"] + UNSEEN) / self.f) + 15
            else:
                end = 0
            if self.config == "baseline":
                # watch-session.sh at real scale: its quiet window and a 60-s poll; the error
                # rule's 2 minutes and a poll after the error
                end = max(end, self.quiet_s + 150, AT_EQ["error"] / self.f + ERROR_STILL + 150)
            if self.config == "watch" and not self.a.smoke:
                end = max(end, self.a.timeline_s or 0)
            self.duration = end
        else:
            self.duration = self.a.minutes * 60
        self.ev_t, self.done = {}, set()
        writer_every = 60 / self.f if self.timeline else 30
        next_write, next_sample = self.t0, self.t0
        try:
            while True:
                now = time.monotonic()
                el = now - self.t0
                if el >= self.duration:
                    break
                if now >= next_write:
                    for i in range(1, w.projects + 1):
                        for n in self.active(i, el):
                            w.append(i, n)
                    next_write = now + writer_every
                if self.timeline:
                    for kind, at in AT_EQ.items():
                        if kind not in self.done and el >= at / self.f:
                            for i in range(1, w.projects + 1):
                                getattr(w, f"ev_{kind}")(i)
                                self.ev_t[(i, kind)] = time.monotonic()
                            self.done.add(kind)
                for wt in self.watchers:
                    if wt.proc is None:
                        continue
                    g = self.groups[wt.kind]
                    rc = g.poll(wt.proc)
                    if rc is None:
                        continue
                    t = time.monotonic()
                    line = ""
                    for _ in range(20):
                        try:
                            text = wt.log.read_text(encoding="utf-8", errors="replace")
                            lines = [x for x in text.replace("\r", "").split("\n")
                                     if x.strip() and not x.startswith(("note:", "WATCH cannot"))]
                            line = lines[-1] if lines else ""
                            break
                        except OSError:
                            time.sleep(0.01)
                    self.wakes.append({"t": t - self.t0, "kind": wt.kind, "i": wt.i, "n": wt.n, "rc": rc,
                                       "line": line, "parts": self.parts(wt, line), "_t": t})
                    wt.proc = None
                    extra = self.rearm(wt, line)
                    if extra is not None:
                        self.pending.append((t + REARM_S, wt, extra))
                for item in [p for p in self.pending if p[0] <= now]:
                    self.pending.remove(item)
                    self.start(item[1], item[2])
                if now >= next_sample:
                    self.ticks.append({kind: g.sample() for kind, g in self.groups.items()})
                    next_sample = now + SAMPLE_S
                time.sleep(0.05)
        finally:
            self.t_end = time.monotonic()
            self.totals = {k: g.close() for k, g in self.groups.items()}
        return self.result()

    def active(self, i, el):
        """The lanes whose worker (and its executor) writes now: lanes 1-2 wait on the merge, lane
        4 goes quiet in the timeline, lane 3 dies at its error; lanes past 5 always work."""
        more = list(range(LANES + 1, self.world.lanes + 1))
        out = [5]
        if not self.timeline:
            return [3, 4, 5] + more
        if (i, "error") not in self.ev_t:
            out.append(3)
        return out + more

    def watch_armed(self, i, n):
        """When watch first watched lane n's transcript (the cursor's `armed`, epoch seconds),
        on the bench's monotonic clock; None when the cursor does not say."""
        w = self.world
        p = w.home / "watchers" / f"{w.repo(i).replace('/', '-')}.{TASK}.{w.session(i)}.cursor"
        try:
            t = json.loads(p.read_text(encoding="utf-8"))["sources"]["local"]["transcripts"][str(n)]["armed"]
            return self.t0 + (float(t) - self.wall0)
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            return None

    def source(self):
        """Whose scripts the watchers of this run are: the ref's, or `tree`."""
        return self.a.baseline_ref if self.scripts != SCRIPTS else "tree"

    # the numbers
    def result(self):
        w, dur = self.world, self.t_end - self.t0
        calls = {"graphql": 0, "pr-view": 0, "refused": 0}
        for p in w.calls.iterdir():
            try:
                t, kind = p.read_text(encoding="utf-8").split()[:2]
            except (OSError, ValueError):
                continue
            calls[kind] = calls.get(kind, 0) + 1
        res = {"phase": self.phase, "config": self.config, "factor": self.f, "seconds": round(dur, 1),
               "projects": w.projects, "lanes": w.lanes, "agents": w.agents(),
               "scripts": self.source(),
               "watchers": len(self.watchers), "gh_calls": calls,
               "ws_quiet_min": self.ws_quiet_min, "quiet_s": self.quiet_s,
               "groups": {}, "wakes": len(self.wakes), "samples": self.samples()}

        def usage(kinds, n_watchers):
            # the groups are sampled at the same moments: the peak of the sum, not a sum of peaks
            rss = [sum(t[k][0] for k in kinds) for t in self.ticks
                   if all(k in t and t[k][0] is not None for k in kinds)]
            cpu = [self.totals[k][0] for k in kinds]
            started = [self.totals[k][1] for k in kinds]
            return {"watchers": n_watchers,
                    "rss_peak_mb": round(max(rss) / 2 ** 20, 1) if rss else None,
                    "rss_avg_mb": round(statistics.mean(rss) / 2 ** 20, 1) if rss else None,
                    "procs_peak": max((sum(t[k][1] for k in kinds if k in t) for t in self.ticks), default=0),
                    "procs_started": None if None in started else sum(started),
                    "cpu_s": round(sum(cpu), 2)}
        for kind in self.groups:
            res["groups"][kind] = usage([kind], sum(1 for x in self.watchers if x.kind == kind))
        res["total"] = usage(list(self.groups), len(self.watchers))
        res["classes"] = self.classify()
        res["wake_log"] = [{k: wk.get(k) for k in ("t", "kind", "i", "n", "rc", "line", "false")}
                           for wk in self.wakes]
        return res

    def samples(self):
        """The machine samples written in this run's world (hub/samples, one line each): the
        watchers' sampling, one per period machine-wide."""
        d = self.world.home / "hub" / "samples"
        n = 0
        for p in (d.glob("*.jsonl") if d.is_dir() else ()):
            try:
                n += len(p.read_bytes().splitlines())
            except OSError:
                pass
        return n

    def classify(self):
        """Each wake's parts: news (a scripted event's first notice, after it happened) or false
        (anything else, or a repeat); latencies of the news."""
        first, false, news_wakes, false_by = {}, 0, 0, {}
        lat = {k: [] for k in KINDS}
        for wk in self.wakes:
            useful = False
            for lane, kind, word in wk["parts"]:
                key = (wk["i"], lane, kind)
                ok = self.expected(wk["i"], lane, kind) and key not in first
                if ok and kind in AT_EQ and wk["_t"] < self.ev_t.get((wk["i"], kind), float("inf")):
                    ok = False   # seen before it happened
                if not ok:
                    false += 1
                    wk.setdefault("false", []).append(word)
                    false_by[word.split(":")[-1]] = false_by.get(word.split(":")[-1], 0) + 1
                    continue
                first[key] = wk["_t"]
                useful = True
                lat[kind].append(self.latency(wk, kind))
            news_wakes += useful
        missed = []
        if self.timeline:
            for i in range(1, self.world.projects + 1):
                for kind in KINDS:
                    if (i, LANE_OF[kind], kind) not in first:
                        missed.append(f"p{i:02d}:{kind}")
        for wk in self.wakes:
            wk.pop("_t", None)
        return {"wakes": len(self.wakes), "news_wakes": news_wakes, "false_parts": false, "false_by": false_by,
                "missed": missed, "latency": lat}

    def latency(self, wk, kind):
        """{raw, past, scale}: real seconds from the event (raw) and past the rule's own window
        (past); scale multiplies them to real-equivalent seconds."""
        i, t = wk["i"], wk["_t"]
        by = wk["kind"]
        scale = 1.0 if by == "watch-session" else self.f
        if kind == "quiet":
            armed = min(x.first_start for x in self.watchers if x.i == i and x.kind == by
                        and (by == "watch" or x.n == LANE_OF["quiet"]))
            if by == "watch":   # its own arming of the lane (after its start-up), from its cursor
                armed = self.watch_armed(i, LANE_OF["quiet"]) or armed
            ev = max(self.world.last_write[(i, LANE_OF["quiet"])], armed)
            window = self.quiet_s
        else:
            ev = self.ev_t[(i, kind)]
            window = {"error": ERROR_STILL / scale,
                      "unseen": UNSEEN / self.f}.get(kind, 0.0)
        return {"raw": round(t - ev, 2), "past": round(t - ev - window, 2), "scale": scale, "by": by}


# --- the report ----------------------------------------------------------------------------------

def fmt(v, nd=1):
    if v is None:
        return "n/a"
    return f"{v:.{nd}f}" if isinstance(v, float) else str(v)


def steady_rows(results):
    rows = ["| config | watchers | RSS peak MB | RSS avg MB | CPU s | CPU s/h | procs peak | "
            "procs started (/min) | GitHub calls (/h) | wakes (false) |",
            "|---|---|---|---|---|---|---|---|---|---|"]
    for r in results:
        h = r["seconds"] / 3600
        gs = r["groups"]
        calls = sum(r["gh_calls"].values())
        tot = r["total"]
        c = r["classes"]
        lines = [(r["config"] + (" (total)" if len(gs) > 1 else ""), tot, True)]
        if len(gs) > 1:
            lines += [(f"  {k}", g, False) for k, g in gs.items()]
        for name, g, top in lines:
            st = g["procs_started"]
            per_min = f"{st} ({st / (r['seconds'] / 60):.0f})" if st is not None else "n/a"
            gh = f"{calls} ({calls / h:.0f})" if top else ""
            wk = f"{c['wakes']} ({c['false_parts']})" if top else ""
            rows.append(f"| {name} | {g['watchers']} | {fmt(g['rss_peak_mb'])} | {fmt(g['rss_avg_mb'])} | "
                        f"{fmt(g['cpu_s'], 1)} | {g['cpu_s'] / h:.0f} | {g['procs_peak']} | {per_min} | "
                        f"{gh} | {wk} |")
    return rows


def samples_line(results):
    """The machine samples each configuration's watchers wrote."""
    return "Machine samples written (hub/samples; watch samples every 300 s real-equivalent, one " \
           "per period machine-wide): " + "; ".join(f"{r['config']}: {r.get('samples', 0)}" for r in results)


def false_line(results):
    """What the false notifications were, per configuration: the watcher's word and how often."""
    parts = []
    for r in results:
        fb = r["classes"]["false_by"]
        parts.append(f"{r['config']}: " + (", ".join(f"{k} x{v}" for k, v in sorted(fb.items())) or "none"))
        nb = sum(1 for wk in r["wake_log"] if wk["t"] is not None and wk["t"] < 5 and wk.get("false"))
        if nb:
            parts[-1] += f" ({nb} of them in the first 5 s)"
    return "False notifications by word - " + "; ".join(parts) + "."


def timeline_rows(results):
    rows = ["| config | wakes | with news | false notifications | missed | GitHub calls (/h eq) |",
            "|---|---|---|---|---|---|"]
    for r in results:
        c = r["classes"]
        calls = sum(r["gh_calls"].values())
        h_eq = r["seconds"] * r["factor"] / 3600
        missed = ", ".join(sorted({m.split(":")[1] for m in c["missed"]})) or "none"
        rows.append(f"| {r['config']} | {c['wakes']} | {c['news_wakes']} | {c['false_parts']} | "
                    f"{len(c['missed'])} ({missed}) | {calls} ({calls / h_eq:.0f}) |")
    return rows


def latency_rows(results):
    """Per event and configuration: real-equivalent seconds (measured x the scale), and for watch
    the asserted figures: the worst measured real seconds and what the check allows."""
    rows = ["| event | config (watcher) | n | measured from | median s eq | max s eq | target s eq | "
            "watch: max s real / allowed |", "|---|---|---|---|---|---|---|---|"]
    for kind in KINDS:
        base, limit = TARGETS[kind]
        for r in results:
            got = r["classes"]["latency"][kind]
            mine = r["config"] == "watch"
            if not got:
                rows.append(f"| {kind} | {r['config']} | 0 | - | - | - | {limit if mine else '-'} | - |")
                continue
            by = sorted({g["by"] for g in got})
            vals = [g[base] * g["scale"] for g in got]
            frm = {"raw": "the event", "past": "the window's end"}[base]
            real = f"{max(g[base] for g in got):.1f} / {limit / r['factor'] + TOL_S:.1f}" if mine else "-"
            rows.append(f"| {kind} | {r['config']} ({', '.join(by)}) | {len(got)} | {frm} | "
                        f"{statistics.median(vals):.0f} | {max(vals):.0f} | {limit if mine else '-'} | {real} |")
    return rows


# --- the checks ----------------------------------------------------------------------------------

class Checks:
    def __init__(self):
        self.passed, self.failed = 0, []

    def check(self, name, ok, detail=""):
        if ok:
            self.passed += 1
        else:
            self.failed.append(f"{name}: {detail}")


def check_watch(ch, r, factor):
    c = r["classes"]
    if r["phase"] == "steady":
        ch.check("steady: watch wakes nobody", c["wakes"] == 0, f"{c['wakes']} wakes")
        return
    ch.check("timeline: watch misses nothing", not c["missed"], ", ".join(c["missed"]))
    ch.check("timeline: watch notifies nothing false", c["false_parts"] == 0, f"{c['false_parts']} parts")
    for kind in KINDS:
        base, limit = TARGETS[kind]
        got = c["latency"][kind]
        worst = max((g[base] for g in got), default=None)
        allowed = limit / factor + TOL_S
        ch.check(f"timeline: watch {kind} latency", worst is not None and worst <= allowed,
                 f"worst {worst} s real (x{factor:g} = {worst * factor if worst is not None else 0:.0f} s eq), "
                 f"allowed {allowed:.1f} s real (target {limit} s eq / {factor:g} + {TOL_S} s)")


def check_baseline(ch, r):
    if r["phase"] != "timeline":
        return
    c = r["classes"]
    for kind in ("merge", "ci", "error", "quiet"):
        miss = [m for m in c["missed"] if m.endswith(":" + kind)]
        ch.check(f"timeline: baseline sees {kind}", not miss, ", ".join(miss))


# --- the bench's own tests (--self-test) ---------------------------------------------------------

def _wake(t, kind, i, parts):
    return {"_t": t, "t": t, "kind": kind, "i": i, "n": None, "rc": 0, "line": "", "parts": parts}


def _t_classify(ch, root, a):
    """News, false parts, repeats, a notice before its event, the missed list, and latencies."""
    r = Run(a, "timeline", "watch", root / "classify")
    wt = Watcher("watch", 1, None, [], {})
    wt.first_start = 100.0
    r.watchers = [wt]
    r.world.last_write[(1, 4)] = 90.0
    r.ev_t = {(1, "error"): 110.0, (1, "ci"): 120.0, (1, "unseen"): 115.0, (1, "merge"): 130.0}
    r.wakes = [_wake(125.0, "watch", 1, [(3, "error", "lane3:SESSION-ERROR")]),
               _wake(126.0, "watch", 1, [(3, "error", "lane3:SESSION-ERROR"), (2, "ci", "pr1002:CI-FAIL")]),
               _wake(128.0, "watch", 1, [(1, "merge", "pr1001:MERGED")]),
               _wake(140.0, "watch", 1, [(1, "quiet", "lane1:SESSION-QUIET")]),
               _wake(176.0, "watch", 1, [(5, "unseen", "lane5:UNSEEN-READY")]),
               _wake(222.0, "watch", 1, [(4, "quiet", "lane4:SESSION-QUIET")])]
    c = r.classify()
    ch.check("classify: wakes", c["wakes"] == 6, c)
    ch.check("classify: wakes with news", c["news_wakes"] == 4, c)
    ch.check("classify: a repeat, an unscripted part and a notice before its event are false",
             c["false_parts"] == 3, c)
    ch.check("classify: a merge notified only before the merge is missed", c["missed"] == ["p01:merge"],
             c["missed"])
    lat = c["latency"]
    ch.check("latency: error from the record, past the still rule, scaled by F",
             lat["error"] == [{"raw": 15.0, "past": 3.0, "scale": 10.0, "by": "watch"}], lat["error"])
    ch.check("latency: quiet from the later of the last write and the arming",
             lat["quiet"] == [{"raw": 122.0, "past": 2.0, "scale": 10.0, "by": "watch"}], lat["quiet"])
    ch.check("latency: unseen past its window", lat["unseen"][0]["past"] == 1.0, lat["unseen"])
    b = Run(a, "timeline", "baseline", root / "classify-b")
    ws, pr = Watcher("watch-session", 1, 3, [], {}), Watcher("wait-pr", 1, 2, [], {})
    ws.first_start = pr.first_start = 100.0
    b.watchers, b.ev_t = [ws, pr], {(1, "error"): 110.0, (1, "ci"): 120.0}
    b.wakes = [_wake(240.0, "watch-session", 1, [(3, "error", "SESSION-ERROR")]),
               _wake(130.0, "wait-pr", 1, [(2, "ci", "CI-FAIL")])]
    lat = b.classify()["latency"]
    ch.check("latency: watch-session.sh at real scale, its 2-minute rule real",
             lat["error"] == [{"raw": 130.0, "past": 10.0, "scale": 1.0, "by": "watch-session"}], lat["error"])
    ch.check("latency: wait-pr.sh compressed, scaled by F", lat["ci"][0]["scale"] == 10.0, lat["ci"])


def _t_rearm(ch, root, a):
    """The Manager's re-arm: never after the lane's scripted event; after a quiet that is no news,
    and a CI event that is not the lane's, with --skip; watch always, acknowledging its seq."""
    b = Run(a, "timeline", "baseline", root / "rearm")
    h = "ab" * 20
    ws1, ws4 = Watcher("watch-session", 1, 1, ["x"], {}), Watcher("watch-session", 1, 4, ["x"], {})
    pr2, pr3 = Watcher("wait-pr", 1, 2, ["x"], {}), Watcher("wait-pr", 1, 3, ["x", "--skip", "y"], {})
    ch.check("re-armed: not after the lane's scripted CI event", b.rearm(pr2, f"CI-FAIL {h} 1 test") is None)
    ch.check("re-armed: after another CI event, with --skip",
             b.rearm(pr3, f"CI-GREEN {h}") == ["--skip", f"{h} CI-GREEN"] and pr3.argv == ["x"], pr3.argv)
    ch.check("re-armed: not after the lane's scripted quiet", b.rearm(ws4, "SESSION QUIET 2m f") is None)
    ch.check("re-armed: after a quiet that is no news", b.rearm(ws1, "SESSION QUIET 2m f") == [])
    ch.check("re-armed: watch with --resume --ack",
             Run(a, "timeline", "watch", root / "rearm-w").rearm(Watcher("watch", 1, None, [], {}),
                                                                   "WATCH 3 lane3:SESSION-ERROR x")
             == ["--resume", "--ack", "3"])


def _t_checks(ch):
    """The GO targets: at the limit passes, past it fails; a miss, a false part, an empty kind and
    a steady wake fail."""
    def result(**kw):
        lat = {k: [{"raw": 1.0, "past": 1.0, "scale": 10.0, "by": "watch"}] for k in KINDS}
        lat.update(kw.pop("lat", {}))
        c = {"wakes": 5, "missed": [], "false_parts": 0, "latency": lat}
        c.update(kw)
        return {"phase": "timeline", "classes": c}

    def fails(r, phase=None):
        sub = Checks()
        if phase:
            r["phase"] = phase
        check_watch(sub, r, 10.0)
        return sub.failed
    edge = TARGETS["error"][1] / 10.0 + TOL_S
    ch.check("targets: all within", fails(result()) == [], fails(result()))
    ch.check("targets: at the limit", fails(result(lat={"error": [{"raw": edge, "past": 0, "scale": 10.0, "by": "watch"}]})) == [])
    over = fails(result(lat={"error": [{"raw": edge + 0.01, "past": 0, "scale": 10.0, "by": "watch"}]}))
    ch.check("targets: past the limit", len(over) == 1 and "error latency" in over[0], over)
    q = TARGETS["quiet"][1] / 10.0 + TOL_S
    over = fails(result(lat={"quiet": [{"raw": 0.0, "past": q + 0.01, "scale": 10.0, "by": "watch"}]}))
    ch.check("targets: quiet counts past the window", len(over) == 1 and "quiet latency" in over[0], over)
    ch.check("targets: a kind never seen", len(fails(result(lat={"ci": []}))) == 1)
    ch.check("targets: a miss", len(fails(result(missed=["p01:merge"]))) == 1)
    ch.check("targets: a false part", len(fails(result(false_parts=1))) == 1)
    ch.check("targets: a steady wake", len(fails(result(wakes=1), "steady")) == 1)
    ch.check("targets: a quiet steady state", fails(result(wakes=0), "steady") == [])


def _t_fakegh(ch, root, a):
    """The fake answers wait-pr.sh's read as its jq query would, and lipok_watch's graphql read;
    each call is counted."""
    r = Run(a, "timeline", "baseline", root / "gh")
    w = r.world
    w.build()
    r.shim()
    env = r.env()

    def once(n, *extra):
        """wait-pr.sh in a group of its own: one that does not end in 30 s is ended, its children
        with it, and answers (None, "timeout")."""
        g, out = new_group(), root / f"waitpr-{time.monotonic_ns()}.txt"
        try:
            p = g.start([a.bash, (SCRIPTS / "wait-pr.sh").as_posix(), str(n), "--repo", w.repo(1)] +
                        list(extra), env, out)
            end = time.time() + 30
            while g.poll(p) is None and time.time() < end:
                time.sleep(0.1)
            rc = g.poll(p)
        finally:
            g.close()
        if rc is None:
            return None, "timeout"
        return rc, out.read_text(encoding="utf-8", errors="replace").strip().replace("\r", "")
    h = w.head(1, 1)[:9]
    got = once(1001, "--once", "--require", "test")
    ch.check("fakegh: a green PR", got ==
             (0, f"state=OPEN head={h} checks=1 pending=0 failed=[] runs=[-] missing=[]"), got)
    ch.check("fakegh: a missing required check", once(1001, "--once", "--require", "test;deploy")[1]
             .endswith("missing=[deploy]"))
    ch.check("fakegh: pending CI", " pending=1 " in once(1002, "--once", "--require", "test")[1])
    w.ev_ci(1)
    got = once(1002, "--once", "--require", "test")[1]
    ch.check("fakegh: failed CI and its run", "pending=0 failed=[test] runs=[9001002]" in got, got)
    ch.check("fakegh: wait-pr.sh reads CI-FAIL", once(1002, "--every", "1", "--require", "test") ==
             (0, f"CI-FAIL {w.head(1, 2)[:9]} 9001002 test"))
    w.ev_merge(1)
    ch.check("fakegh: wait-pr.sh reads MERGED", once(1001, "--every", "1", "--require", "test") ==
             (0, "MERGED " + "d" * 40))
    q = "query{p1001: pullRequest(number:1001){x} p1003: pullRequest(number:1003){x}}"
    p = subprocess.run([sys.executable, "-I", str(HERE / "fakegh.py"), "api", "graphql", "-f", f"query={q}",
                        "-f", "owner=bench", "-f", "name=p01"], env=env, capture_output=True, text=True)
    try:
        d = json.loads(p.stdout)["data"]["repository"]
        ok = d["p1001"]["state"] == "MERGED" and d["p1001"]["mergedAt"] and \
            d["p1001"]["mergeCommit"]["oid"] == "d" * 40 and \
            d["p1003"]["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["contexts"]["nodes"][0]["status"] \
            == "IN_PROGRESS"
    except (ValueError, KeyError, TypeError, IndexError):
        ok = False
    ch.check("fakegh: the graphql read of two PRs", p.returncode == 0 and ok, p.stdout[:300] + p.stderr[:300])
    bad = subprocess.run([sys.executable, "-I", str(HERE / "fakegh.py"), "pr", "merge", "1"], env=env,
                         capture_output=True, text=True)
    ch.check("fakegh: any other call is refused", bad.returncode == 2)
    raw = subprocess.run([sys.executable, "-I", str(HERE / "fakegh.py"), "pr", "view", "1003", "--repo",
                          w.repo(1), "--json", "x", "-q", "x"], env=env, capture_output=True).stdout
    ch.check("fakegh: the pr view line ends in LF alone, as gh's",
             raw.endswith(bytes([10])) and bytes([13]) not in raw, raw)
    kinds = sorted(x.read_text(encoding="utf-8").split()[1] for x in w.calls.iterdir())
    ch.check("fakegh: every call counted, by kind", kinds == ["graphql"] + ["pr-view"] * 7 + ["refused"], kinds)


def _t_group(ch, root):
    """A group measures its processes - CPU of exited ones, the memory of live ones, every process
    started (Windows) - and ends the ones still running."""
    g = new_group()
    burn = ("import subprocess, sys, time\nt = time.process_time()\n"
            "while time.process_time() - t < 0.4: pass\n"
            "subprocess.run([sys.executable, '-c', 'pass'])\ntime.sleep(2)\n")
    p = g.start([sys.executable, "-I", "-c", burn], dict(os.environ), root / "burn.txt")
    sleeper = g.start([sys.executable, "-I", "-c", "import time; time.sleep(60)"], dict(os.environ),
                      root / "sleep.txt")
    time.sleep(1.0)
    rss, n = g.sample()
    ch.check("group: memory of the live processes", rss is None or rss > 2 ** 20, rss)
    ch.check("group: processes alive", n >= 2, n)
    end = time.time() + 30
    while g.poll(p) is None and time.time() < end:
        time.sleep(0.1)
    cpu, started = g.close()
    ch.check("group: CPU of an exited process and its child", cpu >= 0.35, cpu)
    ch.check("group: every process started", started is None or started >= 3, started)
    ch.check("group: a running process is ended at close", g.poll(sleeper) is not None)


def _t_preflight(ch, root, a):
    """Neither configuration starts without the fake gh first on PATH (both run wait-pr.sh)."""
    for config in ("baseline", "watch"):
        r = Run(a, "timeline", config, root / f"pre-{config}")
        r.world.build()
        env = r.env()
        try:
            r.preflight(env)
            ch.check(f"preflight: no fake gh stops the bench ({config})", False)
        except SystemExit:
            ch.check(f"preflight: no fake gh stops the bench ({config})", True)
        r.shim()
        try:
            r.preflight(env)
            ch.check(f"preflight: the fake gh passes ({config})", True)
        except SystemExit as e:
            ch.check(f"preflight: the fake gh passes ({config})", False, e)


def _t_sampling(ch, root, a):
    """watch's machine sample is on in both phases and compressed with the timeline (300 s / F),
    and the samples written are counted from hub/samples."""
    tl = Run(a, "timeline", "watch", root / "sampling-tl")
    st = Run(a, "steady", "watch", root / "sampling-st")
    e, s = tl.env(), st.env()
    ch.check("sampling: the timeline compresses the watcher's sample period",
             e.get("LIPOK_WATCH_SAMPLE_S") == str(WATCH_SAMPLE / tl.f), e.get("LIPOK_WATCH_SAMPLE_S"))
    ch.check("sampling: on in both phases, the steady one at its default period",
             "LIPOK_WATCH_SAMPLE" not in e and "LIPOK_WATCH_SAMPLE" not in s and "LIPOK_WATCH_SAMPLE_S" not in s,
             sorted(k for k in {**e, **s} if k.startswith("LIPOK_WATCH_SAMPLE")))
    d = st.world.home / "hub" / "samples"
    ch.check("sampling: none counted before any is written", st.samples() == 0)
    d.mkdir(parents=True, exist_ok=True)
    (d / "2026-01-01.jsonl").write_text('{"t": 1}\n{"t": 2}\n', encoding="utf-8")
    (d / "2026-01-02.jsonl").write_text('{"t": 3}\n', encoding="utf-8")
    ch.check("sampling: the lines of every day file counted", st.samples() == 3, st.samples())


def _t_lanes(ch, root, a):
    """--lanes: lanes past 5 are built, work in either phase, get every watcher of the baseline
    and no PR, and anything notified on them is false - never news, never a miss."""
    a7 = argparse.Namespace(**{**vars(a), "lanes": 7})
    for config in ("baseline", "watch"):
        r = Run(a7, "steady", config, root / f"lanes-{config}")
        w = r.world
        w.build()
        ch.check(f"lanes: 7 built ({config})", all(w.state(1, n).is_file() and w.lane_state(1, n).is_file()
                                                    and w.transcript(1, n).is_file() for n in range(1, 8))
                 and not w.state(1, 8).exists())
        ch.check(f"lanes: past 5 no PR ({config})", sorted(w.gh[w.repo(1)]) == [str(w.pr(1, n)) for n in (1, 2, 3, 4)],
                 sorted(w.gh[w.repo(1)]))
        kinds = sorted((x.kind, x.n) for x in r.plan({}))
        if config == "baseline":
            want = sorted([("watch-session", n) for n in range(1, 8)] + [("stall-check", n) for n in range(1, 8)]
                          + [("wait-pr", n) for n in (1, 2, 3, 4)])
        else:
            want = sorted([("watch", None)] + [("wait-pr", n) for n in (3, 4)])
        ch.check(f"lanes: the watchers of 7 lanes ({config})", kinds == want, kinds)
    r = Run(a7, "timeline", "watch", root / "lanes-tl")
    r.ev_t = {}
    ch.check("lanes: past 5 work in the steady phase", Run(a7, "steady", "watch", root / "lanes-st").active(1, 0)
             == [3, 4, 5, 6, 7])
    ch.check("lanes: past 5 work in the timeline", r.active(1, 0) == [5, 3, 6, 7], r.active(1, 0))
    r.ev_t = {(1, "error"): 1.0}
    ch.check("lanes: past 5 work after lane 3's error", r.active(1, 9) == [5, 6, 7], r.active(1, 9))
    wt = Watcher("watch", 1, None, [], {})
    wt.first_start = 100.0
    r.watchers, r.ev_t = [wt], {(1, k): 110.0 for k in AT_EQ}
    r.world.last_write[(1, 4)] = 90.0
    r.wakes = [_wake(120.0, "watch", 1, [(6, "quiet", "lane6:SESSION-QUIET"), (7, "error", "lane7:SESSION-ERROR")]),
               _wake(125.0, "watch", 1, [(3, "error", "lane3:SESSION-ERROR")])]
    c = r.classify()
    ch.check("lanes: a notice on lanes past 5 is false", c["false_parts"] == 2 and c["news_wakes"] == 1, c)
    ch.check("lanes: misses only on the scripted lanes", sorted(m.split(":")[1] for m in c["missed"]) ==
             sorted(k for k in KINDS if k != "error"), c["missed"])
    try:
        with contextlib.redirect_stderr(io.StringIO()):
            parse(["--lanes", "4", "--bash", a.bash])
        ch.check("lanes: fewer than 5 refused", False)
    except SystemExit as e:
        ch.check("lanes: fewer than 5 refused", e.code == 2, e.code)


def _t_executors(ch, root, a):
    """Each worker's transcript has one executor's beside it, under <stem>/subagents/ (where both
    watchers look); a working write is both's, an event the worker's alone; agents = 2 x P x N."""
    a2 = argparse.Namespace(**{**vars(a), "projects": 2, "lanes": 6})
    r = Run(a2, "timeline", "watch", root / "exec")
    w = r.world
    w.build()
    subs = [sorted(p.name for p in (w.transcript(i, n).with_suffix("") / "subagents").glob("*.jsonl"))
            for i in (1, 2) for n in range(1, 7)]
    ch.check("executors: one per worker, agent-*.jsonl under <stem>/subagents",
             all(len(x) == 1 and x[0].startswith("agent-") for x in subs) and
             len({x[0] for x in subs}) == 12, subs)
    want = w.tr / "bench-p02-lane6" / "02600000-0000-4000-8000-000000000000" / "subagents" / "agent-a02006.jsonl"
    ch.check("executors: under the worker's own stem", w.executor(2, 6) == want and want.is_file(), w.executor(2, 6))
    ch.check("executors: agents are workers and executors", w.agents() == 24, w.agents())
    ex, tr = w.executor(1, 6), w.transcript(1, 6)
    n_ex, n_tr = len(ex.read_text(encoding="utf-8").splitlines()), len(tr.read_text(encoding="utf-8").splitlines())
    w.append(1, 6)
    ch.check("executors: a working write is the worker's and its executor's",
             len(ex.read_text(encoding="utf-8").splitlines()) == n_ex + 1 and
             len(tr.read_text(encoding="utf-8").splitlines()) == n_tr + 1)
    ex3 = w.executor(1, LANE_OF["error"])
    before = ex3.read_bytes()
    w.ev_error(1)
    ch.check("executors: the error is the worker's alone (its executor stops with it)",
             ex3.read_bytes() == before and "isApiErrorMessage" in
             w.transcript(1, LANE_OF["error"]).read_text(encoding="utf-8").splitlines()[-1])
    recs = [json.loads(x) for x in ex.read_text(encoding="utf-8").splitlines()]
    ch.check("executors: whole JSON records, marked as a sidechain", all(x.get("isSidechain") for x in recs), recs)


def _t_configs(ch, a):
    """--configs: both by default, or one alone; --smoke the watch timeline; --baseline-ref only
    with the baseline."""
    ch.check("configs: both by default", phases(CONFIGS["baseline,watch"]) == [
        ("steady", "baseline"), ("steady", "watch"), ("timeline", "baseline"), ("timeline", "watch")])
    ch.check("configs: watch alone", phases(CONFIGS["watch"]) == [("steady", "watch"), ("timeline", "watch")])
    ch.check("configs: smoke", phases(CONFIGS["baseline,watch"], smoke=True) == [("timeline", "watch")])
    try:
        with contextlib.redirect_stderr(io.StringIO()):
            parse(["--configs", "watch", "--baseline-ref", "HEAD", "--bash", a.bash])
        ch.check("configs: --baseline-ref without the baseline refused", False)
    except SystemExit as e:
        ch.check("configs: --baseline-ref without the baseline refused", e.code == 2, e.code)
    _ap, ok, cf = parse(["--configs", "baseline", "--baseline-ref", "HEAD", "--lanes", "6", "--bash", a.bash])
    ch.check("configs: --baseline-ref with the baseline, --lanes past 5 taken",
             cf == ("baseline",) and ok.baseline_ref == "HEAD" and ok.lanes == 6, (cf, vars(ok)))


def _t_baseline_src(ch, root, a):
    """The baseline runs the tree's scripts, or a ref's as git archives them; watch the tree's
    always; a ref git does not know stops the bench before anything starts."""
    r = Run(a, "steady", "baseline", root / "src-tree")
    r.world.build()
    argv = [x.argv for x in r.plan({})]
    tree = SCRIPTS.as_posix()
    ch.check("baseline source: the tree's by default",
             all(any(tree in pathlib.Path(p).as_posix() for p in v if p.endswith((".sh", ".py"))) for v in argv), argv[:3])
    dest = root / "src-ref"
    got = baseline_scripts("HEAD", dest)
    same = []
    for name in BASELINE_NEEDS:
        blob = subprocess.run(["git", "-C", str(HERE.parent.parent), "show", f"HEAD:skills/lipok/scripts/{name}"],
                              capture_output=True).stdout
        same.append(blob and (got / name).read_bytes() == blob)
    ch.check("baseline source: a ref's scripts, byte for byte as git holds them", all(same), same)
    ch.check("baseline source: shell scripts with LF line ends",
             all(b"\r" not in (got / n).read_bytes() for n in ("wait-pr.sh", "watch-session.sh")))
    ab = argparse.Namespace(**{**vars(a), "baseline_dir": got, "baseline_ref": "HEAD"})
    rb = Run(ab, "steady", "baseline", root / "src-b")
    rb.world.build()
    scripts = [p for x in rb.plan({}) for p in x.argv if p.endswith((".sh", ".py"))]
    ch.check("baseline source: the baseline runs the ref's scripts",
             scripts and all(pathlib.Path(p).resolve().is_relative_to(dest.resolve()) for p in scripts), scripts[:3])
    rw = Run(ab, "steady", "watch", root / "src-w")
    rw.world.build()
    scripts = [p for x in rw.plan({}) for p in x.argv if p.endswith((".sh", ".py"))]
    ch.check("baseline source: watch runs the tree's scripts",
             scripts and all(pathlib.Path(p).resolve().is_relative_to(SCRIPTS.resolve()) for p in scripts), scripts[:3])
    ch.check("baseline source: results name the source", rb.source() == "HEAD" and rw.source() == "tree" and
             r.source() == "tree", (rb.source(), rw.source(), r.source()))
    bad = root / "src-bad"
    try:
        baseline_scripts("no-such-ref-for-the-bench", bad)
        ch.check("baseline source: a bad ref stops the bench", False)
    except SystemExit as e:
        ch.check("baseline source: a bad ref stops the bench",
                 str(e).startswith("bench: --baseline-ref no-such-ref-for-the-bench: ") and
                 not (bad / "skills").exists(), str(e))


def self_test(a):
    ch = Checks()
    root = pathlib.Path(tempfile.mkdtemp(prefix="lipok-bench-selftest-"))
    try:
        for name, test in (("classify", lambda: _t_classify(ch, root, a)), ("rearm", lambda: _t_rearm(ch, root, a)),
                           ("checks", lambda: _t_checks(ch)),
                           ("fakegh", lambda: _t_fakegh(ch, root, a)), ("group", lambda: _t_group(ch, root)),
                           ("preflight", lambda: _t_preflight(ch, root, a)),
                           ("sampling", lambda: _t_sampling(ch, root, a)),
                           ("lanes", lambda: _t_lanes(ch, root, a)), ("configs", lambda: _t_configs(ch, a)),
                           ("executors", lambda: _t_executors(ch, root, a)),
                           ("baseline-src", lambda: _t_baseline_src(ch, root, a))):
            try:
                test()
            except Exception as e:   # a block that breaks is a failure, and the others still run
                ch.check(f"{name}: raised", False, repr(e))
    finally:
        shutil.rmtree(root, ignore_errors=True)
    for fl in ch.failed:
        print(f"FAIL {fl}")
    print(f"watch bench self-test: PASS={ch.passed} FAIL={len(ch.failed)}")
    return 0 if not ch.failed else 1


def phases(configs, smoke=False):
    """The (phase, configuration) runs, in order: --smoke is the watch timeline alone."""
    if smoke:
        return [("timeline", "watch")]
    return [(phase, config) for phase in ("steady", "timeline") for config in configs]


def parse(argv=None):
    """(parser, arguments, configurations), checked; a bad combination exits 2 (argparse)."""
    ap = argparse.ArgumentParser(prog="bench.py", description=__doc__.split("\n")[0])
    ap.add_argument("--out", help="keep the run here (an empty or new folder)")
    ap.add_argument("--projects", type=int, default=10)
    ap.add_argument("--lanes", type=int, default=LANES,
                    help="lanes per project (>= 5): lanes 1-5 carry the scripted events, the rest work")
    ap.add_argument("--configs", default="baseline,watch", choices=CONFIGS, metavar="|".join(CONFIGS),
                    help="the configurations to run (both by default)")
    ap.add_argument("--baseline-ref", help="run the baseline from the scripts of this git ref "
                    "(git archive into the bench's folder; default: the tree's own)")
    ap.add_argument("--minutes", type=float, default=5.0, help="the steady phase, per configuration")
    ap.add_argument("--factor", type=float, default=10.0, help="the timeline's compression")
    ap.add_argument("--smoke", action="store_true",
                    help="the timeline of the watch configuration alone, 1 project, F 30")
    ap.add_argument("--self-test", action="store_true", help="the bench's own tests (seconds)")
    ap.add_argument("--bash", default=os.environ.get("BENCH_BASH"))
    a = ap.parse_args(argv)
    if a.smoke:
        a.projects, a.factor = 1, 30.0
    if a.projects < 1 or a.minutes <= 0 or a.factor < 1 or a.lanes < LANES:
        ap.error(f"--projects >= 1, --lanes >= {LANES}, --minutes > 0, --factor >= 1")
    configs = CONFIGS[a.configs]
    if a.smoke:
        configs = ("watch",)
    if a.smoke and (a.configs != "baseline,watch" or a.baseline_ref):
        ap.error("--smoke is the watch timeline alone: no --configs, no --baseline-ref")
    if a.baseline_ref and "baseline" not in configs:
        ap.error("--baseline-ref names the baseline's scripts: run the baseline too (--configs)")
    a.baseline_dir = None
    if not a.bash:
        if os.name == "nt":
            ap.error("run it through tests/bench/run.sh (it names the Git Bash; never WSL's bash)")
        a.bash = shutil.which("bash")
    a.timeline_s = None
    return ap, a, configs


def main(argv=None):
    ap, a, configs = parse(argv)
    if a.self_test:
        a.projects, a.factor, a.smoke, a.lanes, a.baseline_ref = 1, 10.0, False, LANES, None
        return self_test(a)
    root = pathlib.Path(a.out) if a.out else pathlib.Path(tempfile.mkdtemp(prefix="lipok-bench-"))
    if a.out:
        root.mkdir(parents=True, exist_ok=True)
        if any(root.iterdir()):
            ap.error(f"--out {a.out} is not empty")
    plan = phases(configs, a.smoke)
    if a.baseline_ref:
        try:
            a.baseline_dir = baseline_scripts(a.baseline_ref, root / "baseline-src")
        except BaseException:   # a stop or a broken archive leaves no partial copy behind
            shutil.rmtree(root / "baseline-src", ignore_errors=True)
            if not a.out:
                shutil.rmtree(root, ignore_errors=True)
            raise
    results, ch = [], Checks()
    workers = a.projects * a.lanes
    print(f"watch bench: {a.projects} projects x {a.lanes} lanes = {workers} workers + {workers} executors "
          f"= {2 * workers} agents" + (f"; watch runs one watcher per Manager and task: {a.projects} watchers"
                                        if "watch" in configs else ""))
    if configs == ("watch",) and not a.smoke:
        print("  watch alone: its timeline is its own length (no baseline run to match), so its /h eq "
              "figures compare with another run's only roughly")
    if "baseline" in configs:
        print(f"  baseline: the scripts of {a.baseline_ref} (git archive)" if a.baseline_ref
              else "  baseline: the tree's own scripts")
    try:
        for phase, config in plan:
            run = Run(a, phase, config, root / f"{phase}-{config}")
            print(f"  {phase} {config}: running ...", flush=True)
            r = run.go()
            if phase == "timeline" and config == "baseline":
                a.timeline_s = r["seconds"]   # watch gets the same timeline length
            results.append(r)
            ch.check(f"{phase} {config}: no call the fake gh refused", r["gh_calls"]["refused"] == 0,
                     f"{r['gh_calls']['refused']} refused")
            if config == "watch":
                check_watch(ch, r, r["factor"])
            else:
                check_baseline(ch, r)
            for wk in run.wakes:
                if config == "watch" and wk["parts"] and wk["parts"][0][1] in ("fail", "end"):
                    ch.check(f"{phase}: watch exit", False, wk["line"])
            print(f"  {phase} {config}: {r['seconds']:.0f} s, {r['classes']['wakes']} wakes", flush=True)
    finally:
        if a.out:
            (root / "results.json").write_text(json.dumps(results, indent=2), encoding="utf-8")
    steady = [r for r in results if r["phase"] == "steady"]
    tl = [r for r in results if r["phase"] == "timeline"]
    out = [""]
    if steady:
        out += [f"Steady state: real scale, every default, {steady[0]['seconds'] / 60:.1f} min per configuration, "
                "nothing scripted. RSS = working set on Windows, summed over the processes at each "
                "sample (1 s); CPU s = user + system, exited processes included; procs started = every "
                "process the job held (forks, and the console host Windows starts beside each watcher "
                "process), n/a where the OS does not count them. GitHub calls include the read each "
                "watcher makes when it starts; a longer --minutes brings the /h figures nearer the "
                "steady rate.", ""]
        out += steady_rows(steady) + ["", false_line(steady), samples_line(steady), ""]
    if tl:
        f = tl[0]["factor"]
        ws = (" except watch-session.sh's (real scale, not compressible: its 60-s poll and 2-minute "
              f"error rule are fixed; its quiet window --quiet-min {tl[0]['ws_quiet_min']}, and watch's "
              "the same)") if any(r["config"] == "baseline" for r in tl) else ""
        out += [f"Timeline: scripted events compressed x{f:g}; latencies x{f:g} back to real-equivalent "
                f"seconds{ws}. GitHub calls per hour: of the compressed timeline, in real-equivalent "
                "hours.", ""]
        out += timeline_rows(tl) + ["", false_line(tl), samples_line(tl), ""] + latency_rows(tl) + [""]
    out += ["The bench runs the processes the watchers are; the harness's own shell wrappers around "
            "a background command (one or more per armed watcher) are not counted. The fake gh is a "
            "Python script: its start costs are not the real gh's, the count of calls is."]
    print("\n".join(out))
    for fl in ch.failed:
        print(f"FAIL {fl}")
    if not a.out:
        shutil.rmtree(root, ignore_errors=True)
    print(f"watch bench: PASS={ch.passed} FAIL={len(ch.failed)}")
    return 0 if not ch.failed else 1


if __name__ == "__main__":
    sys.exit(main())
