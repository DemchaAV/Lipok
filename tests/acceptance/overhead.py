"""The overhead of the current scripts against Lipok 1.1.0, per command, measured on this machine.
Run through tests/acceptance/overhead.sh (it takes the 1.1.0 scripts from git and sets up the
fake gh); never run in CI. Usage:

  python -I overhead.py --old <1.1.0 scripts> --new <current scripts> --dir <empty folder>
                        [--runs N] [--projects 1,10,50] [--serve-sec S]
                        [--parts commands,dashboard,served]

Each side builds the same world with its own commands, in one fixed folder (<dir>/world, so every
absolute path the state files hold is the same for both): a project, a task of two lanes from a
two-item checklist, the Manager's session, lane 1's worker, chunk K1 with its brief, an item, its
report, a verify. A copy of the world is kept right before each measured command; every run puts
that copy back (not timed) and runs the command once, alone:

  chunk        lipok.py chunk lanes/1/state.md --chunk K1
  item         lipok.py item chunks/K1/lane-state.md --chunk K1 --slug parser --item ...
  bump         lipok.py bump chunks/K1/lane-state.md
  set          lipok.py set chunks/K1/lane-state.md status=REVIEWED
  line         lipok.py line lanes/1/state.md PLAN t1/L1/K1
  stall-check  lipok.py stall-check lanes/1/state.md --repo o/demo
  verify-pr    lipok.py verify-pr 7 --repo o/demo --report ... --lane lanes/1/state.md (fake gh)
  book         lipok.py book lanes/1/state.md 7 --repo o/demo (fake gh)

The two sides alternate run by run, after one warm-up run each (its output checked: a command
that fails is never measured). Then the current dashboard (`lipok_dashboard.py --html --out F`,
no 1.1.0 baseline) over worlds of 1, 10 and 50 such projects, and `python -I -c pass` as the
floor every command pays.

Then the served page (`lipok_dashboard.py --serve`, its machine sample on at the default 15 s) over
a world of 10 projects, one server measured from outside while it runs, in stages of S seconds
(--serve-sec, default 60): idle with no tab; one tab; three tabs (a tab is a client that fetches
/, holds /events and fetches / again on each `changed`, as the page's script does); then the tabs
closed for the sampler's three periods of grace and 5 s, then one period and 5 s more; one tab
again, closed again the same way. Per stage: resident and private memory and the
thread and handle counts at its end (Windows: working set, private bytes, kernel handles; Linux:
VmRSS, RssAnon, open descriptors; elsewhere n/a), the CPU seconds it took (and as a share of one
core), the machine samples written, the pages fetched and their median time. Then the server's
own idle stop, a restart (how long until it listens, its first page) and a second --serve while it
runs. Checked, each a `SERVED ok|FAIL <what>` line: no sample with no tab; at most one sample per
period with three tabs (the rate; that one sampler runs at a time is pinned in process by
tests/dashboard.sh's `sampler` check, since the hub's 14 s floor would hide a second one here);
no sample a period past the sampler's grace after each last tab (it ended); no thread or handle
kept per tab (the second cycle ends within 2 threads and 10 handles of the first: the first
sample loads what the hub's readers use once, and Windows ends the pool threads of the sample's
reads on its own time); the idle stop removes the port file; the second --serve finds the live
one and starts nothing; the restarted one stops by itself. A server still running when the
served part fails is killed by its own handle. --parts runs some of the three parts only.

Per run: wall time (process start to exit); CPU time (user + kernel of every process the command
starts - on Windows a job object around it, elsewhere wait4's rusage); peak RSS (Windows: the
command's own process's peak working set; elsewhere the largest of it and its children); bytes
written (Windows: the job's I/O counter, every process, files and pipes; elsewhere not counted)
and files written (new or changed size/mtime in the world folder, compared with the copy). The
table gives medians and, as noise, the interquartile range of the runs.
"""
import argparse
import http.client
import json
import math
import os
import platform
import shutil
import socket
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

try:
    sys.stdout.reconfigure(encoding="utf-8")
except AttributeError:
    pass

PY = sys.executable
REPO = "o/demo"
CHECKLIST = "# Demo\n## Progress\n- [ ] 1. Parser\n- [ ] 2. Renderer\n"
ITEM_LINE = "parser — 1. Parser"

# --- one measured process -----------------------------------------------------------------------
if os.name == "nt":
    import ctypes
    from ctypes import wintypes as wt

    class IO_COUNTERS(ctypes.Structure):
        _fields_ = [(n, ctypes.c_ulonglong) for n in (
            "ReadOperationCount", "WriteOperationCount", "OtherOperationCount",
            "ReadTransferCount", "WriteTransferCount", "OtherTransferCount")]

    class BASIC_ACCOUNTING(ctypes.Structure):
        _fields_ = [("TotalUserTime", ctypes.c_longlong), ("TotalKernelTime", ctypes.c_longlong),
                    ("ThisPeriodTotalUserTime", ctypes.c_longlong),
                    ("ThisPeriodTotalKernelTime", ctypes.c_longlong),
                    ("TotalPageFaultCount", wt.DWORD), ("TotalProcesses", wt.DWORD),
                    ("ActiveProcesses", wt.DWORD), ("TotalTerminatedProcesses", wt.DWORD)]

    class BASIC_AND_IO(ctypes.Structure):
        _fields_ = [("BasicInfo", BASIC_ACCOUNTING), ("IoInfo", IO_COUNTERS)]

    class PROCESS_MEMORY_COUNTERS(ctypes.Structure):
        _fields_ = [("cb", wt.DWORD), ("PageFaultCount", wt.DWORD)] + [
            (n, ctypes.c_size_t) for n in (
                "PeakWorkingSetSize", "WorkingSetSize", "QuotaPeakPagedPoolUsage",
                "QuotaPagedPoolUsage", "QuotaPeakNonPagedPoolUsage", "QuotaNonPagedPoolUsage",
                "PagefileUsage", "PeakPagefileUsage")]

    K32 = ctypes.WinDLL("kernel32", use_last_error=True)
    NT = ctypes.WinDLL("ntdll")
    K32.CreateJobObjectW.restype = wt.HANDLE
    K32.CreateJobObjectW.argtypes = [ctypes.c_void_p, wt.LPCWSTR]
    K32.AssignProcessToJobObject.argtypes = [wt.HANDLE, wt.HANDLE]
    K32.QueryInformationJobObject.argtypes = [wt.HANDLE, ctypes.c_int, ctypes.c_void_p,
                                              wt.DWORD, ctypes.c_void_p]
    K32.K32GetProcessMemoryInfo.argtypes = [wt.HANDLE, ctypes.c_void_p, wt.DWORD]
    K32.CloseHandle.argtypes = [wt.HANDLE]
    NT.NtResumeProcess.argtypes = [wt.HANDLE]
    CREATE_SUSPENDED = 0x4
    JOB_BASIC_AND_IO = 8

    def run_measured(argv, env, out, err):
        """One process in a job of its own, started suspended so nothing escapes the job."""
        job = K32.CreateJobObjectW(None, None)
        if not job:
            raise OSError(ctypes.get_last_error(), "CreateJobObject")
        try:
            t0 = time.perf_counter()
            p = subprocess.Popen(argv, env=env, stdin=subprocess.DEVNULL, stdout=out, stderr=err,
                                 creationflags=CREATE_SUSPENDED)
            h = wt.HANDLE(int(p._handle))
            if not K32.AssignProcessToJobObject(job, h):
                p.kill()
                raise OSError(ctypes.get_last_error(), "AssignProcessToJobObject")
            status = NT.NtResumeProcess(h)
            if status != 0:   # a process left suspended would never end
                p.kill()
                raise OSError(status, "NtResumeProcess")
            rc = p.wait()
            wall = time.perf_counter() - t0
            acc = BASIC_AND_IO()
            if not K32.QueryInformationJobObject(job, JOB_BASIC_AND_IO, ctypes.byref(acc),
                                                 ctypes.sizeof(acc), None):
                raise OSError(ctypes.get_last_error(), "QueryInformationJobObject")
            mem = PROCESS_MEMORY_COUNTERS()
            mem.cb = ctypes.sizeof(mem)
            if not K32.K32GetProcessMemoryInfo(h, ctypes.byref(mem), mem.cb):
                raise OSError(ctypes.get_last_error(), "GetProcessMemoryInfo")
            b = acc.BasicInfo
            return {"rc": rc, "wall": wall,
                    "cpu": (b.TotalUserTime + b.TotalKernelTime) / 1e7,
                    "rss": mem.PeakWorkingSetSize, "wbytes": acc.IoInfo.WriteTransferCount,
                    "procs": b.TotalProcesses}
        finally:
            K32.CloseHandle(job)
else:
    def run_measured(argv, env, out, err):
        t0 = time.perf_counter()
        p = subprocess.Popen(argv, env=env, stdin=subprocess.DEVNULL, stdout=out, stderr=err)
        _, status, ru = os.wait4(p.pid, 0)
        wall = time.perf_counter() - t0
        p.returncode = os.waitstatus_to_exitcode(status)
        scale = 1 if sys.platform == "darwin" else 1024   # ru_maxrss: bytes on macOS, KiB on Linux
        return {"rc": p.returncode, "wall": wall, "cpu": ru.ru_utime + ru.ru_stime,
                "rss": ru.ru_maxrss * scale, "wbytes": None, "procs": None}


def measure(argv, env, scratch):
    """Run argv once, measured; its stdout and stderr (read back) with the numbers."""
    with open(os.path.join(scratch, "out"), "wb") as o, open(os.path.join(scratch, "err"), "wb") as e:
        m = run_measured(argv, env, o, e)
    for k in ("out", "err"):
        with open(os.path.join(scratch, k), encoding="utf-8", errors="replace") as f:
            m[k] = f.read().replace("\r", "")
    return m


# --- the world ----------------------------------------------------------------------------------
def files(root):
    """relpath -> (size, mtime_ns) of every file under root."""
    out = {}
    for d, _, fs in os.walk(root):
        for f in fs:
            p = os.path.join(d, f)
            s = os.stat(p)
            out[os.path.relpath(p, root)] = (s.st_size, s.st_mtime_ns)
    return out


class World:
    """The fixed folder both sides build their world in, and the copies kept of it."""

    def __init__(self, base, fakegh):
        self.base = base
        self.w = os.path.join(base, "world")
        self.copies = os.path.join(base, "copies")
        self.scratch = os.path.join(base, "scratch")
        os.makedirs(self.scratch, exist_ok=True)
        self.fakegh = fakegh

    def env(self, case="good"):
        e = dict(os.environ)
        e.update(LIPOK_HOME=os.path.join(self.w, "lipok"), HOME=os.path.join(self.w, "home"),
                 USERPROFILE=os.path.join(self.w, "home"),
                 LIPOK_PROJECTS_DIR=os.path.join(self.w, "home", ".claude", "projects"),
                 LIPOK_GH=f'"{PY}" -I "{self.fakegh}"', FAKE_GH_CASE=case)
        return e

    def p(self, *parts):
        return os.path.join(self.w, *parts).replace("\\", "/")

    def clear(self):
        if os.path.isdir(self.w):
            shutil.rmtree(self.w)

    def keep(self, side, name):
        dst = os.path.join(self.copies, side, name)
        if os.path.isdir(dst):
            shutil.rmtree(dst)
        shutil.copytree(self.w, dst)

    def restore(self, side, name):
        self.clear()
        shutil.copytree(os.path.join(self.copies, side, name), self.w)


def lp(scripts, *args):
    return [PY, "-I", os.path.join(scripts, "lipok.py"), *args]


def prep(world, argv, case="good"):
    """A step that builds the world, not measured; it must succeed."""
    r = subprocess.run(argv, env=world.env(case), capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    if r.returncode != 0:
        raise SystemExit(f"overhead: a setup step failed (exit {r.returncode}): {argv[3:]}\n"
                         f"{r.stdout}{r.stderr}")
    return r.stdout.replace("\r", "")


def project(world, scripts, repo, tid="t1"):
    """One project with a task at the point each command is measured from; yields the names."""
    owner, name = repo.split("/")
    pd = world.p("lipok", "projects", f"{owner}-{name}")
    os.makedirs(pd, exist_ok=True)
    with open(os.path.join(pd, "project.json"), "w", encoding="utf-8") as f:
        json.dump({"repo": repo, "main_checkout": world.p("checkout"), "base_branch": "main",
                   "gate": "g", "quiet_window_min": 30, "author": {"name": "n", "email": "e@x"},
                   "progress_window_h": 2, "max_attempts": 3}, f)
    plans = world.p("plans", f"{owner}-{name}")
    os.makedirs(plans, exist_ok=True)
    with open(os.path.join(plans, "PLAN.md"), "w", encoding="utf-8", newline="\n") as f:
        f.write(CHECKLIST)
    gate = world.p("gate.txt")
    with open(gate, "w", encoding="utf-8", newline="\n") as f:
        f.write("gate ok\nGATE PASS\n")
    td = world.p("lipok", "projects", f"{owner}-{name}", "tasks", tid)
    lane, ls = f"{td}/lanes/1/state.md", f"{td}/chunks/K1/lane-state.md"
    wk = f"wk-{owner}-{name}"
    os.makedirs(world.p("home", ".claude", "projects", wk), exist_ok=True)
    prep(world, lp(scripts, "task-new", "--repo", repo, "--title", "Demo",
                   "--plan", f"{plans}/PLAN.md", "--lanes", "2"))
    prep(world, lp(scripts, "task-set", "--repo", repo, f"manager=m-{owner}-{name}"))
    prep(world, lp(scripts, "set", lane, f"worker={wk}",
                   f"worker-dir={world.p('home', '.claude', 'projects', wk)}"))
    yield "chunk", lp(scripts, "chunk", lane, "--chunk", "K1"), "good", "CHUNK-KEY"
    prep(world, lp(scripts, "chunk", lane, "--chunk", "K1"))
    with open(f"{td}/chunks/K1/brief.md", "w", encoding="utf-8", newline="\n") as f:
        f.write(f"CHUNK: {tid}/L1/K1\nITEMS:\n- [ ] 1. Parser\nAREA: src/**\n")
    prep(world, lp(scripts, "set", lane, "chunk-status=WORKING"))
    yield ("item", lp(scripts, "item", ls, "--chunk", "K1", "--slug", "parser", "--item", ITEM_LINE),
           "good", "KEY")
    prep(world, lp(scripts, "item", ls, "--chunk", "K1", "--slug", "parser", "--item", ITEM_LINE))
    yield "bump", lp(scripts, "bump", ls), "good", "KEY"
    yield "set", lp(scripts, "set", ls, "status=REVIEWED"), "good", "SET"
    yield "line", lp(scripts, "line", lane, "PLAN", f"{tid}/L1/K1"), "good", "LINE PLAN"
    yield "stall-check", lp(scripts, "stall-check", lane, "--repo", repo), "good", "STALL"
    key = prep(world, lp(scripts, "get", ls, "key")).strip()
    rep = prep(world, lp(scripts, "get", ls, "report")).strip()
    os.makedirs(os.path.dirname(rep), exist_ok=True)
    with open(rep, "w", encoding="utf-8", newline="\n") as f:
        f.write(f"STATUS: REVIEWED\nKEY: {key}\nBRANCH: feat/x   HEAD: abc1234\n"
                "TESTS: run 3, failed 0\nSABOTAGES: caught 1 of 1\nREVIEW: rounds 1, open majors 0\n"
                f"BOTS: answered 0 of 0\nGATE: {gate}\n---\nu\n---\nPLAN-NOTE: n\n")
    prep(world, lp(scripts, "set", ls, "status=REVIEWED"))
    verify = lp(scripts, "verify-pr", "7", "--repo", repo, "--report", rep, "--lane", lane)
    yield "verify-pr", verify, "good", "VERIFY OK 7"
    prep(world, verify)
    yield "book", lp(scripts, "book", lane, "7", "--repo", repo), "merged", "BOOKED 7"


# --- the served page ----------------------------------------------------------------------------
# A running process's figures, read from outside: resident and private memory, CPU seconds so far,
# threads and open handles (Windows: kernel handles; Linux: open file descriptors).
if os.name == "nt":
    class PROCESS_MEMORY_COUNTERS_EX(ctypes.Structure):
        _fields_ = PROCESS_MEMORY_COUNTERS._fields_ + [("PrivateUsage", ctypes.c_size_t)]

    class THREADENTRY32(ctypes.Structure):
        _fields_ = [("dwSize", wt.DWORD), ("cntUsage", wt.DWORD), ("th32ThreadID", wt.DWORD),
                    ("th32OwnerProcessID", wt.DWORD), ("tpBasePri", wt.LONG),
                    ("tpDeltaPri", wt.LONG), ("dwFlags", wt.DWORD)]

    K32.GetProcessTimes.argtypes = [wt.HANDLE] + [ctypes.POINTER(wt.FILETIME)] * 4
    K32.GetProcessHandleCount.argtypes = [wt.HANDLE, ctypes.POINTER(wt.DWORD)]
    K32.CreateToolhelp32Snapshot.restype = wt.HANDLE
    K32.CreateToolhelp32Snapshot.argtypes = [wt.DWORD, wt.DWORD]
    K32.Thread32First.argtypes = [wt.HANDLE, ctypes.POINTER(THREADENTRY32)]
    K32.Thread32Next.argtypes = [wt.HANDLE, ctypes.POINTER(THREADENTRY32)]

    def threads_of(pid):
        snap = K32.CreateToolhelp32Snapshot(0x4, 0)   # TH32CS_SNAPTHREAD: every thread of the machine
        if snap in (None, wt.HANDLE(-1).value):
            return None
        try:
            e = THREADENTRY32()
            e.dwSize = ctypes.sizeof(e)
            n, ok = 0, K32.Thread32First(snap, ctypes.byref(e))
            while ok:
                n += e.th32OwnerProcessID == pid
                ok = K32.Thread32Next(snap, ctypes.byref(e))
            return n
        finally:
            K32.CloseHandle(snap)

    def figures(p):
        """rss, private (bytes), cpu (s), threads, handles of the running process p (a Popen)."""
        h = wt.HANDLE(int(p._handle))
        mem = PROCESS_MEMORY_COUNTERS_EX()
        mem.cb = ctypes.sizeof(mem)
        ft = [wt.FILETIME() for _ in range(4)]
        hc = wt.DWORD()
        if not (K32.K32GetProcessMemoryInfo(h, ctypes.byref(mem), mem.cb)
                and K32.GetProcessTimes(h, *[ctypes.byref(f) for f in ft])
                and K32.GetProcessHandleCount(h, ctypes.byref(hc))):
            raise OSError(ctypes.get_last_error(), "process figures")
        cpu = sum((f.dwHighDateTime << 32 | f.dwLowDateTime) for f in ft[2:]) / 1e7
        return {"rss": mem.WorkingSetSize, "private": mem.PrivateUsage, "cpu": cpu,
                "threads": threads_of(p.pid), "handles": hc.value}
else:
    def figures(p):
        """The same from /proc (Linux); where there is no /proc, nothing (None)."""
        try:
            with open(f"/proc/{p.pid}/status", encoding="utf-8") as f:
                st = dict(line.split(":", 1) for line in f if ":" in line)
            with open(f"/proc/{p.pid}/stat", encoding="utf-8") as f:
                fields = f.read().rsplit(")", 1)[1].split()
            handles = len(os.listdir(f"/proc/{p.pid}/fd"))
        except OSError:
            return None
        kb = lambda k: int(st[k].split()[0]) * 1024 if k in st else None   # noqa: E731
        tick = os.sysconf("SC_CLK_TCK")
        return {"rss": kb("VmRSS"), "private": kb("RssAnon"),
                "cpu": (int(fields[11]) + int(fields[12])) / tick,
                "threads": int(st["Threads"]), "handles": handles}


class Tab(threading.Thread):
    """An open tab, as the page's script is one: it fetches /, holds /events, and on each
    `changed` fetches / again. `pages` and the fetch times (ms) are counted."""

    def __init__(self, port, token):
        super().__init__(daemon=True)
        self.port, self.token = port, token
        self.halt = threading.Event()
        self.pages, self.ms, self.errors = 0, [], 0
        self.sock = None

    def get(self, path):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=60)
        c.request("GET", f"{path}?t={self.token}", headers={"Host": f"127.0.0.1:{self.port}"})
        return c, c.getresponse()

    def page(self):
        t0 = time.perf_counter()
        c, r = self.get("/")
        r.read()
        c.close()
        if r.status != 200:
            raise OSError(f"page: HTTP {r.status}")
        self.pages += 1
        self.ms.append((time.perf_counter() - t0) * 1000)

    def run(self):
        try:
            self.page()
            # the stream on a socket of its own: closing an http.client response leaves its
            # socket open, and the server would go on seeing the tab
            self.sock = socket.create_connection(("127.0.0.1", self.port), timeout=60)
            if self.halt.is_set():   # closed while the first page loaded: no stream
                return
            self.sock.sendall(f"GET /events?t={self.token} HTTP/1.1\r\nHost: 127.0.0.1:{self.port}\r\n"
                              "\r\n".encode("ascii"))
            r = self.sock.makefile("rb")
            status = r.readline().split()
            if status[1:2] != [b"200"] and not self.halt.is_set():
                raise OSError("events: not 200")
            while not self.halt.is_set():
                line = r.readline()
                if not line:
                    break
                if line.strip() == b"data: changed" and not self.halt.is_set():
                    self.page()
        except (OSError, http.client.HTTPException):
            if not self.halt.is_set():
                self.errors += 1
        finally:
            if self.sock is not None:   # whoever ends first, the stream's connection ends
                try:
                    self.sock.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                self.sock.close()

    def close(self):
        """The tab closed, as a browser closes it: the stream's connection ends."""
        self.halt.set()
        if self.sock is not None:
            try:
                self.sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            self.sock.close()
        self.join(10)


def sample_lines(home):
    d = os.path.join(home, "hub", "samples")
    n = 0
    for name in (os.listdir(d) if os.path.isdir(d) else ()):
        with open(os.path.join(d, name), "rb") as f:
            n += sum(1 for _ in f)
    return n


class Served:
    """One `lipok_dashboard.py --serve` over the world, measured from outside while it runs."""

    def __init__(self, world, scripts, port_file, idle_sec):
        self.world, self.port_file = world, port_file
        self.home = os.path.join(world.w, "lipok")
        env = world.env()
        for k in ("LIPOK_DASHBOARD_SAMPLE", "LIPOK_DASHBOARD_SAMPLE_S"):   # the defaults: on, 15 s
            env.pop(k, None)
        self.env = env
        # the interpreter itself: a Windows venv's python.exe is a launcher that starts it as a
        # child, and the figures would be the launcher's
        py = getattr(sys, "_base_executable", None) or PY
        self.argv = [py, "-I", os.path.join(scripts, "lipok_dashboard.py"), "--serve",
                     "--idle-sec", str(math.ceil(idle_sec)), "--port-file", port_file]
        self.out = open(os.path.join(world.scratch, f"serve-{time.monotonic_ns()}.out"), "w+",
                        encoding="utf-8")
        try:   # a port file left by an earlier server: wait for this one's URL, not that one
            with open(port_file, encoding="utf-8") as f:
                stale = f.read().strip() or None
        except OSError:
            stale = None
        self.t0 = time.perf_counter()
        self.p = subprocess.Popen(self.argv, env=env, stdin=subprocess.DEVNULL, stdout=self.out,
                                  stderr=subprocess.STDOUT)
        self.url = None
        while self.url is None and time.perf_counter() - self.t0 < 30 and self.p.poll() is None:
            try:
                with open(port_file, encoding="utf-8") as f:
                    self.url = f.read().strip() or None
            except OSError:   # not there yet, or (Windows) being replaced this moment
                pass
            if self.url is None or self.url == stale:
                self.url = None
                time.sleep(0.05)
        if self.url is None:
            self.p.kill()
            raise SystemExit(f"overhead: the server did not start: {self.output()}")
        self.ready_ms = (time.perf_counter() - self.t0) * 1000
        u = urllib.parse.urlsplit(self.url)
        self.port, self.token = u.port, urllib.parse.parse_qs(u.query)["t"][0]

    def output(self):
        self.out.flush()
        self.out.seek(0)
        return self.out.read().replace("\r", "")

    def stage(self, label, seconds, tabs=0):
        """`seconds` of the server with `tabs` open tabs: its figures at the end, the CPU it took
        and the samples written in the stage, the page fetches."""
        open_ = [Tab(self.port, self.token) for _ in range(tabs)]
        for t in open_:
            t.start()
        c0, n0, w0 = figures(self.p) or {}, sample_lines(self.home), time.perf_counter()
        time.sleep(seconds)
        f, n1, wall = figures(self.p) or {}, sample_lines(self.home), time.perf_counter() - w0
        for t in open_:
            t.close()
        ms = [m for t in open_ for m in t.ms]
        errors = sum(t.errors for t in open_)
        if errors:
            raise SystemExit(f"overhead: {label}: {errors} tab(s) failed")
        return {"label": label, "wall": wall, "tabs": tabs, "fig": f,
                "cpu": f["cpu"] - c0["cpu"] if "cpu" in f and "cpu" in c0 else None, "samples": n1 - n0,
                "pages": sum(t.pages for t in open_),
                "page_ms": statistics.median(ms) if ms else None}

    def wait(self, timeout):
        try:
            rc = self.p.wait(timeout)
        except subprocess.TimeoutExpired:
            self.p.kill()   # our own process, by its handle
            self.p.wait()
            raise SystemExit(f"overhead: the server did not stop by itself within {timeout:.0f} s")
        return rc, (self.output().strip().splitlines() or [""])[-1]


def served(world, scripts, seconds):
    """The served page over the world, in stages (each `seconds` long, sampling at its default
    15 s): idle with no tab; one tab; three tabs; the tabs closed for the sampler's three periods
    of grace and 5 s, then a period and 5 s more in which no sample may be written (the sampler
    ended); one tab again, closed again the same way (no thread or handle kept per tab: the
    second cycle ends where the first did); the server's own idle stop (its port file removed);
    a restart and its first page; a second --serve while it runs (it must find the live one and
    start nothing). Returns the table's rows and its checks. The thread count is the process's
    own (the OS's): it includes the pool threads Windows starts for the sample's reads and ends
    on its own time, so it is compared between the two cycles, not with idle."""
    port_file = os.path.join(world.scratch, "serve.url")
    period, grace = 15.0, 3 * 15.0
    rows, checks, started = [], [], []
    try:
        return served_stages(world, scripts, seconds, port_file, period, grace, rows, checks, started)
    finally:
        for sv in started:   # a failure part way: our own servers, by their handles
            if sv.p.poll() is None:
                sv.p.kill()
                sv.p.wait()


def served_stages(world, scripts, seconds, port_file, period, grace, rows, checks, started):
    a = Served(world, scripts, port_file, idle_sec=max(seconds, grace + period + 10) + 15)
    started.append(a)
    idle = a.stage("idle, no tab", seconds)
    one = a.stage("1 tab", seconds, tabs=1)
    three = a.stage("3 tabs", seconds, tabs=3)
    after = a.stage("tabs closed (the sampler's grace)", grace + 5)
    quiet = a.stage("then one period more", period + 5)
    again = a.stage("1 tab again", seconds, tabs=1)
    after2 = a.stage("closed again (grace)", grace + 5)
    quiet2 = a.stage("then one period more (second cycle)", period + 5)
    rows += [idle, one, three, after, quiet, again, after2, quiet2]
    most = math.ceil(seconds / period) + 1
    checks.append(("no sample with no tab", idle["samples"] == 0, f"{idle['samples']}"))
    checks.append(("at most one sample per period with 3 tabs: <= stage / 15 s + 1",
                   three["samples"] <= most, f"{three['samples']} (at most {most})"))
    checks.append(("the sampler ends after the last tab: no sample a period past its grace",
                   quiet["samples"] == 0 and quiet2["samples"] == 0,
                   f"{quiet['samples']} and {quiet2['samples']}"))
    th, th2 = quiet["fig"].get("threads"), quiet2["fig"].get("threads")
    hd, hd2 = quiet["fig"].get("handles"), quiet2["fig"].get("handles")
    if th is not None and th2 is not None:   # where the OS counts them (Windows, Linux)
        checks.append(("no thread kept per tab: the second cycle ends within 2 of the first",
                       th2 <= th + 2, f"{th2} (after the first {th})"))
    if hd is not None and hd2 is not None:
        checks.append(("no handle kept per tab: the second cycle ends within 10 of the first",
                       hd2 <= hd + 10, f"{hd2} (after the first {hd})"))
    rc, last = a.wait(max(seconds, grace + period + 10) + 75)
    checks.append(("stops by itself when idle, port file removed",
                   rc == 0 and last == "DASHBOARD STOPPED idle" and not os.path.exists(port_file),
                   f"exit {rc}, {last!r}, port file {'left' if os.path.exists(port_file) else 'gone'}"))
    b = Served(world, scripts, port_file, idle_sec=10)
    started.append(b)
    first = b.stage("restart, 1 tab", 5, tabs=1)
    first["label"] += f" (listening {b.ready_ms:.0f} ms after start)"
    rows.append(first)
    r = subprocess.run(a.argv, env=a.env, capture_output=True, text=True, encoding="utf-8",
                       errors="replace", timeout=60, stdin=subprocess.DEVNULL)
    lines = r.stdout.replace("\r", "").strip().splitlines()
    checks.append(("a second --serve finds the live one and starts nothing",
                   r.returncode == 0 and lines[-1:] == [f"DASHBOARD LIVE {port_file}"] and b.p.poll() is None,
                   f"exit {r.returncode}, {lines[-1:] or ['']}"))
    rc, last = b.wait(60)
    checks.append(("the restarted one stops by itself", rc == 0 and last == "DASHBOARD STOPPED idle",
                   f"exit {rc}, {last!r}"))
    return rows, checks


def served_rows(rows):
    def mb(v):
        return f"{v / 2**20:.1f}" if v is not None else "n/a"

    def na(v):
        return str(v) if v is not None else "n/a"
    out = [f"{'served':<46} {'RSS MB':>7} {'priv MB':>7} {'CPU s':>6} {'CPU %':>6} {'thr':>4} "
           f"{'handles':>7} {'samples':>7} {'pages':>5} {'page ms':>7}"]
    for r in rows:
        f, cpu = r["fig"], r["cpu"]
        cpu_s = "n/a" if cpu is None else f"{cpu:.2f}"
        share = "n/a" if cpu is None else f"{100 * cpu / r['wall']:.2f}"
        out.append(f"{r['label']:<46} {mb(f.get('rss')):>7} {mb(f.get('private')):>7} "
                   f"{cpu_s:>6} {share:>6} {na(f.get('threads')):>4} {na(f.get('handles')):>7} "
                   f"{r['samples']:>7} "
                   f"{r['pages']:>5} {'-' if r['page_ms'] is None else round(r['page_ms']):>7}")
    return out


# --- the comparison -----------------------------------------------------------------------------
def build(world, side, scripts):
    """Build the world with one side's scripts; keep a copy before each measured command."""
    world.clear()
    os.makedirs(world.w)
    cmds = {}
    for name, argv, case, want in project(world, scripts, REPO):
        world.keep(side, name)
        cmds[name] = (argv, case, want)
    return cmds


def run_once(world, side, name, cmd):
    argv, case, _ = cmd
    world.restore(side, name)
    before = files(world.w)
    m = measure(argv, world.env(case), world.scratch)
    after = files(world.w)
    m["files"] = sum(1 for k, v in after.items() if before.get(k) != v)
    m["deleted"] = sum(1 for k in before if k not in after)
    return m


def checked(m, side, name, want):
    last = (m["out"].strip().splitlines() or [""])[-1]
    if m["rc"] != 0 or want not in m["out"]:
        raise SystemExit(f"overhead: {side} {name} did not do its work (exit {m['rc']}, "
                         f"want '{want}'): {last}\n{m['err']}")
    return m


def stats(xs):
    xs = sorted(xs)
    if len(xs) < 4:
        return statistics.median(xs), (xs[0], xs[-1])
    q = statistics.quantiles(xs, n=4, method="inclusive")
    return statistics.median(xs), (q[0], q[2])


def row(label, side, ms, note=""):
    wall, (wl, wh) = stats([m["wall"] * 1000 for m in ms])
    cpu, _ = stats([m["cpu"] * 1000 for m in ms])
    rss, _ = stats([m["rss"] / 2**20 for m in ms])
    wb = [m["wbytes"] for m in ms]
    wkb = f"{stats([b / 1024 for b in wb])[0]:.1f}" if None not in wb else "n/a"
    fs = stats([m["files"] for m in ms])[0]
    pr = [m["procs"] for m in ms]
    procs = f"{stats(pr)[0]:.0f}" if None not in pr else "n/a"
    return (f"{label:<13} {side:<6} {wall:>8.0f} {wl:>6.0f}-{wh:<6.0f} {cpu:>7.0f} {rss:>7.1f} "
            f"{wkb:>8} {fs:>5.0f} {procs:>5}  {note}").rstrip()


HEAD = (f"{'command':<13} {'side':<6} {'wall ms':>8} {'IQR ms':^13} {'cpu ms':>7} {'RSS MB':>7} "
        f"{'write KB':>8} {'files':>5} {'procs':>5}")


def machine():
    cpu = platform.processor()
    if os.name == "nt":
        try:
            import winreg
            k = winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE,
                               r"HARDWARE\DESCRIPTION\System\CentralProcessor\0")
            cpu = winreg.QueryValueEx(k, "ProcessorNameString")[0].strip()
        except OSError:
            pass
    return (f"{platform.system()} {platform.release()} (build {platform.version()}), {cpu}, "
            f"{os.cpu_count()} logical CPUs, Python {platform.python_version()}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--old", required=True, help="the 1.1.0 skills/lipok/scripts")
    ap.add_argument("--new", required=True, help="the current skills/lipok/scripts")
    ap.add_argument("--dir", required=True, help="an empty folder of this run")
    ap.add_argument("--fakegh", required=True, help="tests/fakegh.py")
    ap.add_argument("--runs", type=int, default=15)
    ap.add_argument("--projects", default="1,10,50")
    ap.add_argument("--serve-sec", type=float, default=60.0, help="each stage of the served page")
    ap.add_argument("--parts", default="commands,dashboard,served")
    a = ap.parse_args()
    parts = {x.strip() for x in a.parts.split(",") if x.strip()}
    if a.runs < 1:
        ap.error("--runs must be 1 or more")
    if not parts or parts - {"commands", "dashboard", "served"}:
        ap.error("--parts: some of commands,dashboard,served")
    if a.serve_sec < 5:
        ap.error("--serve-sec must be 5 or more")
    sides = {"1.1.0": os.path.abspath(a.old), "tree": os.path.abspath(a.new)}
    world = World(os.path.abspath(a.dir), os.path.abspath(a.fakegh))

    cmds = {s: build(world, s, d) for s, d in sides.items()} if "commands" in parts else {"tree": {}}
    names = list(cmds["tree"])
    res = {(s, n): [] for s in sides for n in names}
    for n in names:   # one warm-up run each (bytecode, disk cache), its output checked
        for s in sides:
            checked(run_once(world, s, n, cmds[s][n]), s, n, cmds[s][n][2])
    for _ in range(a.runs if names else 0):
        for n in names:
            for s in (sides if _ % 2 == 0 else reversed(list(sides))):
                res[(s, n)].append(checked(run_once(world, s, n, cmds[s][n]), s, n, cmds[s][n][2]))

    floor = []
    for i in range(a.runs + 1 if parts & {"commands", "dashboard"} else 0):
        m = measure([PY, "-I", "-c", "pass"], world.env(), world.scratch)
        m["files"] = 0
        if i:
            floor.append(m)

    dash = {}
    for count in [int(x) for x in a.projects.split(",") if x.strip()] if "dashboard" in parts else ():
        world.clear()
        os.makedirs(world.w)
        for i in range(count):
            for _ in project(world, sides["tree"], f"o/p{i:02d}"):
                pass
        page = os.path.join(world.scratch, "page.html")
        argv = [PY, "-I", os.path.join(sides["tree"], "lipok_dashboard.py"), "--html", "--out", page]
        ms = []
        for i in range(a.runs + 1):
            before = files(world.w)
            m = measure(argv, world.env(), world.scratch)
            if m["rc"] != 0:
                raise SystemExit(f"overhead: the dashboard failed (exit {m['rc']}): {m['err']}")
            after = files(world.w)
            m["files"] = sum(1 for k, v in after.items() if before.get(k) != v)
            if i:
                ms.append(m)
        dash[count] = ms

    print(f"machine: {machine()}")
    if names or dash:
        print(f"runs: {a.runs} per command and side (after one warm-up each), the two sides alternating;"
              f" medians, IQR = interquartile range of wall time")
        print("cpu: every process of the command"
              + (" (Windows counts it in 15.6 ms ticks)" if os.name == "nt" else "")
              + "; RSS: peak of the command's own process"
              + ("; write KB: every process (OS counter, files and pipes)" if os.name == "nt" else
                 "; write KB: not counted here") + "; files: written in the world folder")
        print(HEAD)
        print(row("python", "-", floor, "python -I -c pass: the floor of every command"))
    for n in names:
        old, new = res[("1.1.0", n)], res[("tree", n)]
        d = statistics.median([m["wall"] for m in new]) - statistics.median([m["wall"] for m in old])
        print(row(n, "1.1.0", old))
        print(row(n, "tree", new, f"{d * 1000:+.0f} ms"))
    for count, ms in dash.items():
        print(row(f"dashboard {count}", "tree", ms, "no 1.1.0 baseline"))
    sys.stdout.flush()   # the tables above are kept whatever the served part does

    srows, checks = [], []
    if "served" in parts:
        world.clear()
        os.makedirs(world.w)
        for i in range(10):
            for _ in project(world, sides["tree"], f"o/p{i:02d}"):
                pass
        try:
            srows, checks = served(world, sides["tree"], a.serve_sec)
        except (SystemExit, Exception) as e:   # a server that did not start or stop, a failed tab or read
            checks = [("the served part ran to its end", False,
                       str(e.code) if isinstance(e, SystemExit) else f"{type(e).__name__}: {e}")]
    if srows:
        print(f"served: 10 projects, stages of {a.serve_sec:g} s, machine sample every 15 s while a tab"
              " is open; figures at each stage's end, CPU over the stage (% of one core)")
        print("\n".join(served_rows(srows)))
    for what, ok, got in checks:
        print(f"SERVED {'ok' if ok else 'FAIL'} {what}: {got}")
    ok = sum(1 for c in checks if c[1])
    print(f"OVERHEAD runs={a.runs}" + (f" served={ok}/{len(checks)}" if checks else ""))
    return 0 if all(c[1] for c in checks) else 1


if __name__ == "__main__":
    sys.exit(main())
