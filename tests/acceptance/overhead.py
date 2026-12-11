"""The overhead of the current scripts against Lipok 1.1.0, per command, measured on this machine.
Run through tests/acceptance/overhead.sh (it takes the 1.1.0 scripts from git and sets up the
fake gh); never run in CI. Usage:

  python -I overhead.py --old <1.1.0 scripts> --new <current scripts> --dir <empty folder>
                        [--runs N] [--projects 1,10,50]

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

Per run: wall time (process start to exit); CPU time (user + kernel of every process the command
starts - on Windows a job object around it, elsewhere wait4's rusage); peak RSS (Windows: the
command's own process's peak working set; elsewhere the largest of it and its children); bytes
written (Windows: the job's I/O counter, every process, files and pipes; elsewhere not counted)
and files written (new or changed size/mtime in the world folder, compared with the copy). The
table gives medians and, as noise, the interquartile range of the runs.
"""
import argparse
import json
import os
import platform
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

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
    a = ap.parse_args()
    if a.runs < 1:
        ap.error("--runs must be 1 or more")
    sides = {"1.1.0": os.path.abspath(a.old), "tree": os.path.abspath(a.new)}
    world = World(os.path.abspath(a.dir), os.path.abspath(a.fakegh))

    cmds = {s: build(world, s, d) for s, d in sides.items()}
    names = list(cmds["tree"])
    res = {(s, n): [] for s in sides for n in names}
    for n in names:   # one warm-up run each (bytecode, disk cache), its output checked
        for s in sides:
            checked(run_once(world, s, n, cmds[s][n]), s, n, cmds[s][n][2])
    for _ in range(a.runs):
        for n in names:
            for s in (sides if _ % 2 == 0 else reversed(list(sides))):
                res[(s, n)].append(checked(run_once(world, s, n, cmds[s][n]), s, n, cmds[s][n][2]))

    floor = []
    for i in range(a.runs + 1):
        m = measure([PY, "-I", "-c", "pass"], world.env(), world.scratch)
        m["files"] = 0
        if i:
            floor.append(m)

    dash = {}
    for count in [int(x) for x in a.projects.split(",") if x.strip()]:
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
    print(f"OVERHEAD runs={a.runs}")


if __name__ == "__main__":
    main()
