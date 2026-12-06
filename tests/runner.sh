#!/usr/bin/env bash
# Tests for lipok_runner.py: the interface, gate-result schema 1, and the runner's behaviour.
# Usage: bash tests/runner.sh <path to lipok_runner.py> <empty test dir>
set -u
PY="$1"; T="$2"
export LIPOK_HOME="$T/home"; mkdir -p "$LIPOK_HOME" "$T/alone"   # never the real ~/.lipok
PASS=0; FAIL=0; SKIP=0
t() { # t <name> <expected exit> <expected substring> -- cmd...
  local name="$1" ex="$2" sub="$3"; shift 4
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" = "$ex" ] && { [ -z "$sub" ] || printf '%s' "$out" | grep -qF -- "$sub"; }; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $name: rc=$rc out=$out"; fi
}
tb() { # tb <check>: one behaviour check of behave.py, run in its own folder
  local name="$1"; mkdir -p "$T/b-$name"
  out=$(cd "$T/b-$name" && python -I "$T/behave.py" "$PY" "$name" 2>&1); rc=$?
  if [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -qx -- "SKIP $name: .*"; then SKIP=$((SKIP+1)); echo "$out"
  elif [ "$rc" = 0 ] && printf '%s\n' "$out" | grep -qx -- "OK $name"; then PASS=$((PASS+1))
  else FAIL=$((FAIL+1)); echo "FAIL $name: rc=$rc out=$out"; fi
}
cp "$PY" "$T/alone/lipok_runner.py"

# probe.py <module path> <check>: loads the module by path, prints "OK <check>" or raises.
cat > "$T/probe.py" <<'PYEOF'
import importlib.util, inspect, json, os, sys
path, check = sys.argv[1], sys.argv[2]
if check == "top-imports":
    # Windows-only modules and lipok.py may be imported only inside a function body, so the
    # module loads on every OS and under -I. Portable stdlib (subprocess, shutil) is allowed.
    import ast
    bad = {"_winapi", "msvcrt", "winreg", "ctypes", "nt", "_overlapped", "winsound", "_ctypes",
           "lipok", "lipok_runner", "lipok_hub"}
    mine = os.path.splitext(os.path.basename(path))[0]
    def walk(node):
        for child in ast.iter_child_nodes(node):
            if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)):
                continue
            if isinstance(child, ast.Import):
                names = [a.name for a in child.names]
            elif isinstance(child, ast.ImportFrom):
                names = [child.module or ""]
            else:
                names = []
            for n in names:
                top = n.split(".")[0]
                assert top == mine or top not in bad, "import of %s at import time (line %d)" % (n, child.lineno)
            walk(child)
    walk(ast.parse(open(path, encoding="utf-8").read()))
    print("OK " + check)
    raise SystemExit(0)
if check == "no-lipok":
    sys.path.insert(0, os.path.dirname(os.path.abspath(path)))
spec = importlib.util.spec_from_file_location("lipok_runner", path)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

def ok():
    print("OK " + check)

if check == "import-alone":
    ok()
elif check == "no-lipok":
    assert "lipok" not in sys.modules, "lipok.py was imported at import time"
    assert not any(k.startswith("lipok") and k != "lipok_runner" for k in sys.modules), sorted(sys.modules)
    ok()
elif check == "interface":
    assert m.INTERFACE == ("spawn", "alive", "wait", "usage", "kill_tree", "cleanup",
                           "process_start", "memory_limit_skip", "memory_limit_hit", "members"), m.INTERFACE
    sig = inspect.signature(m.spawn).parameters
    assert list(sig) == ["cmd", "cwd", "env", "limits", "job", "output"], list(sig)
    assert [p.kind for p in sig.values()][4:] == [inspect.Parameter.KEYWORD_ONLY] * 2
    for name in ("alive", "usage", "kill_tree", "memory_limit_hit", "members"):
        assert list(inspect.signature(getattr(m, name)).parameters) == ["handle"], name
    sig = inspect.signature(m.wait).parameters
    assert list(sig) == ["handle", "timeout"] and sig["timeout"].default is None, list(sig)
    assert list(inspect.signature(m.cleanup).parameters) == ["job"]
    assert list(inspect.signature(m.process_start).parameters) == ["pid"]
    assert list(inspect.signature(m.memory_limit_skip).parameters) == []
    assert m.LIMIT_KEYS == ("memory_bytes",), m.LIMIT_KEYS
    t = m.CLEANUP_TIMEOUT_SECONDS
    assert type(t) is int and t > 0, t
    ok()
elif check == "contract-text":
    # The gate-result schema comment is prose until gate-run writes the record; the runner's own
    # rules are held by the behaviour checks of behave.py.
    src = open(path, encoding="utf-8").read()
    for phrase in ("untracked, not-ignored", "<sha256 hex of its bytes>", "stdout and stderr together",
                   "--untracked-files=all` prints nothing", "in any run",
                   "taken before anything is written to <out>",
                   "received a stop request and called kill_tree itself",
                   "Another process never kills a live",
                   "`git diff --cached --binary --no-ext-diff --no-textconv`",
                   "`git diff HEAD --binary --no-ext-diff --no-textconv`",
                   "then \"index\" for", "HEAD, or the \"index\"",
                   "only\n# then is <out> replaced inside each word",
                   "SIGKILL to the process group",
                   "regular file", "before <out> is filled", "or \"diff\" entry of the manifest",
                   "`tree.after` is taken after kill_tree and cleanup",
                   "the first of KILLED, TIMEOUT, INVALID wins"):
        assert phrase in src, "the schema comment lost: " + phrase
    assert ".err" not in src and "stdout only" not in src, "a separate stderr file is back"
    ok()
elif check == "handle":
    import dataclasses
    assert [f.name for f in dataclasses.fields(m.Handle)] == ["job", "pid", "pid_start", "native"]
    # A handle rebuilt from a ledger by another process has no `native`.
    h = m.Handle(job="j-1", pid=1, pid_start=2)
    assert h.native is None, h.native
    try:
        h.pid = 3
    except dataclasses.FrozenInstanceError:
        pass
    else:
        raise AssertionError("Handle is not frozen")
    # `native` is a mutable owner: it must not make the handle unhashable or change equality.
    a, b = m.Handle("j-1", 1, 2, native=[1]), m.Handle("j-1", 1, 2, native=[2])
    assert hash(a) == hash(b) and a == b
    ok()
elif check == "schema":
    assert m.GATE_RESULT_SCHEMA == 1
    f = m.GATE_RESULT_FIELDS
    assert list(f) == ["schema", "job", "repo", "job_name", "sha", "tree", "config", "env",
                       "exit_code", "last_line", "verdict", "started", "ended", "output",
                       "output_sha256"], list(f)
    assert f["exit_code"] == (int, type(None)), f["exit_code"]
    assert all(f[k] is str for k in f if k not in ("schema", "tree", "config", "env", "exit_code")), f
    assert f["tree"] == {"before": str, "after": str}, f["tree"]
    assert f["config"] == {"cmd": str, "sha256": str}, f["config"]
    assert f["env"] == {"os": str, "runner": str, "probes": dict, "vars": dict}, f["env"]
    assert m.GATE_RESULT_VERDICTS == ("PASS", "FAIL", "RESULT MISMATCH", "INVALID", "KILLED",
                                      "TIMEOUT"), m.GATE_RESULT_VERDICTS
    ok()
elif check == "example":
    # A copy of the example record of docs/resource-hub/architecture.md section 9, with its
    # placeholders filled in, fits the fields exactly; so does a record with no exit code.
    rec = json.loads("""{
      "schema": 1, "job": "j-20261204-201500-ab12", "repo": "owner/name", "job_name": "gate",
      "sha": "0123456789abcdef0123456789abcdef01234567", "tree": {"before": "clean", "after": "clean"},
      "config": {"cmd": "bash scripts/gate.sh <out>", "sha256": "ab"},
      "env": {"os": "os", "runner": "lipok 1.1.0", "probes": {"tool": "1"}, "vars": {"OPTS": "x"}},
      "exit_code": 0, "last_line": "GATE PASS", "verdict": "PASS",
      "started": "2026-12-04T20:15:00Z", "ended": "2026-12-04T20:16:00Z",
      "output": "gate.txt", "output_sha256": "cd"}""")
    def fits(spec, value, where):
        if isinstance(spec, dict):
            assert isinstance(value, dict) and set(value) == set(spec), (where, value)
            for k in spec:
                fits(spec[k], value[k], where + "." + k)
        elif isinstance(spec, tuple):
            assert type(value) in spec, (where, value)
        else:
            assert type(value) is spec, (where, value)
    fits(m.GATE_RESULT_FIELDS, rec, "record")
    fits(m.GATE_RESULT_FIELDS, dict(rec, exit_code=None, verdict="FAIL"), "record without exit")
    for wrong in ({"exit_code": "0"}, {"exit_code": True}, {"sha": None}):
        try:
            fits(m.GATE_RESULT_FIELDS, dict(rec, **wrong), "wrong")
        except AssertionError:
            pass
        else:
            raise AssertionError("accepted a wrong record: %r" % wrong)
    assert rec["schema"] == m.GATE_RESULT_SCHEMA and rec["verdict"] in m.GATE_RESULT_VERDICTS
    ok()
else:
    raise SystemExit("unknown check " + check)
PYEOF

# behave.py <module path> <check>: runs the runner for real and prints "OK <check>", or
# "SKIP <check>: <why>" when the check does not apply here, or raises. Every process it starts
# is its own, and it kills only by its own PID or label.
cat > "$T/behave.py" <<'PYEOF'
import importlib.util, os, subprocess, sys, time, uuid
path, check = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("lipok_runner", path)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
WIN = os.name == "nt"
PY = sys.executable
here = os.getcwd()

def ok():
    print("OK " + check)

def skip(why):
    print("SKIP %s: %s" % (check, why))
    raise SystemExit(0)

def py(code):
    return [PY, "-I", "-c", code]

def read(name):
    with open(name, "rb") as f:
        return f.read().decode("utf-8", "replace")

def until(cond, seconds=10.0):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if cond():
            return True
        time.sleep(0.05)
    return cond()

def own_kill(pid):   # only a process this test started, by its own PID
    if WIN:
        subprocess.run(["taskkill", "/f", "/pid", str(pid)], capture_output=True)
    else:
        try:
            os.kill(pid, 9)
        except ProcessLookupError:
            pass

# A root that starts `n` children sleeping 60 s, prints "<pid> <start>" for each, and then
# sleeps `rest` seconds (0: exits at once with code 0, leaving the children behind).
def tree(n, rest):
    return py("import subprocess, sys, time\n"
              "ps = [subprocess.Popen([sys.executable, '-I', '-c', 'import time; time.sleep(60)'])"
              " for _ in range(%d)]\n"
              "print(' '.join(str(p.pid) for p in ps), flush=True)\n"
              "time.sleep(%d)\n" % (n, rest))

def kids(out, n):
    assert until(lambda: len(read(out).split()) >= n), read(out)
    pids = [int(x) for x in read(out).split()[:n]]
    starts = [m.process_start(p) for p in pids]
    assert all(s is not None for s in starts), (pids, starts)
    return list(zip(pids, starts))

def gone(procs):
    return until(lambda: all(m.process_start(p) != s for p, s in procs))

if check == "output":
    # stdout and stderr interleaved in one file; `output` is relative to the caller's working
    # directory, not to `cwd`; an existing file is truncated first; the exit code comes back.
    os.makedirs("sub", exist_ok=True)
    with open("merged.txt", "w") as f:
        f.write("stale\n" * 100)
    h = m.spawn(py("import sys\nfor i in range(3):\n"
                   "    print('out', i, flush=True); print('err', i, file=sys.stderr, flush=True)\n"
                   "open('made-here', 'w').close()\nsys.exit(3)"),
                "sub", None, None, job="j-out", output="merged.txt")
    assert m.wait(h, 30) == 3
    m.kill_tree(h)
    lines = read("merged.txt").split()
    assert " ".join(lines) == "out 0 err 0 out 1 err 1 out 2 err 2", lines
    assert os.path.exists(os.path.join("sub", "made-here")) and not os.path.exists("sub/merged.txt")
    ok()
elif check == "env":
    # env is laid over the caller's environment, never replaces it; LIPOK_JOB is the runner's.
    os.environ["LIPOK_T_PARENT"] = "from-parent"
    code = ("import os\nfor k in ('LIPOK_T_PARENT', 'LIPOK_T_ADDED', 'LIPOK_JOB', 'PATH'):\n"
            "    print(k, '=' + str(bool(os.environ.get(k))) if k == 'PATH' else os.environ.get(k))")
    h = m.spawn(py(code), ".", {"LIPOK_T_ADDED": "added", "LIPOK_JOB": "spoofed"}, None,
                job="j-env", output="env.txt")
    assert m.wait(h, 30) == 0
    m.kill_tree(h)
    got = read("env.txt").split()
    assert got == ["LIPOK_T_PARENT", "from-parent", "LIPOK_T_ADDED", "added", "LIPOK_JOB",
                   "j-env", "PATH", "=True"], got
    h = m.spawn(py(code), ".", None, None, job="j-none", output="env2.txt")
    assert m.wait(h, 30) == 0
    m.kill_tree(h)
    got = read("env2.txt").split()
    assert got[:2] == ["LIPOK_T_PARENT", "from-parent"] and got[5] == "j-none", got
    if WIN:   # names are compared without case: "Path" replaces "PATH", "lipok_job" loses,
        os.environ["LIPOK_JOB"] = "outer"   # also to an inherited LIPOK_JOB (a nested run)
        h = m.spawn(py("import nt; print([(k, v) for k, v in sorted(nt.environ.items())"
                       " if k.upper() in ('PATH', 'LIPOK_JOB')])"),
                    ".", {"Path": "lipok-added", "lipok_job": "spoofed"}, None,
                    job="j-path", output="env3.txt")
        assert m.wait(h, 30) == 0
        m.kill_tree(h)
        text = read("env3.txt").strip()
        assert text == "[('LIPOK_JOB', 'j-path'), ('Path', 'lipok-added')]", text
    ok()
elif check == "refusals":
    # limits take only LIMIT_KEYS, memory_bytes only a whole number above 0, refused before
    # anything starts; a root that cannot start raises OSError; a rebuilt handle has no exit
    # code, usage or memory reading to give.
    for limits, word in (({"cpu": 1}, "cpu"), ({"memory_bytes": 1, "cpu": 1}, "cpu"),
                         ({"memory_bytes": 0}, "memory_bytes"), ({"memory_bytes": -1}, "memory_bytes"),
                         ({"memory_bytes": True}, "memory_bytes"), ({"memory_bytes": 1.5}, "memory_bytes"),
                         ({"memory_bytes": "64"}, "memory_bytes"), ({"memory_bytes": None}, "memory_bytes"),
                         ({"memory_bytes": sys.maxsize + 1}, "memory_bytes"), (["memory_bytes"], "dict")):
        try:
            m.spawn(py("open('started.txt', 'w').close()"), ".", None, limits, job="j-lim", output="lim.txt")
        except ValueError as e:
            assert word in str(e), (limits, e)
        else:
            raise AssertionError("limits accepted: %r" % (limits,))
    time.sleep(0.5)
    assert not os.path.exists("started.txt"), "a refused spawn started its command"
    h = m.spawn(py("pass"), ".", None, {}, job="j-lim", output="lim.txt")
    assert m.wait(h, 30) == 0
    m.kill_tree(h)
    try:
        m.spawn(["lipok-no-such-program-" + uuid.uuid4().hex], ".", None, None,
                job="j-missing", output="missing.txt")
    except OSError:
        pass
    else:
        raise AssertionError("a missing program started")
    assert read("missing.txt") == ""
    rebuilt = m.Handle("j-x", os.getpid(), m.process_start(os.getpid()))
    for fn in (lambda: m.wait(rebuilt, 0), lambda: m.usage(rebuilt), lambda: m.memory_limit_hit(rebuilt)):
        try:
            fn()
        except ValueError:
            pass
        else:
            raise AssertionError("a rebuilt handle was not refused")
    ok()
elif check == "wait-alive":
    # wait with a timeout returns None and never kills; alive works on a rebuilt handle (pid and
    # creation time only), says no for another creation time, and no once the root has exited
    # though its object (Windows) or zombie (POSIX) still exists; an exit code of 259 (the
    # Windows STILL_ACTIVE value) does not fool it.
    h = m.spawn(py("import sys, time; time.sleep(1.5); sys.exit(259)"), ".", None, None,
                job="j-wa", output="wa.txt")
    rebuilt = m.Handle(h.job, h.pid, h.pid_start)
    t0 = time.monotonic()
    assert m.wait(h, 0.3) is None and time.monotonic() - t0 < 2
    assert m.alive(h) and m.alive(rebuilt)
    assert m.members(h) == [h.pid], m.members(h)   # a running root is a member of its tree
    try:
        m.members(rebuilt)
    except ValueError:
        pass
    else:
        raise AssertionError("members on a handle without native")
    assert not m.alive(m.Handle(h.job, h.pid, h.pid_start + 1))
    code = m.wait(h, 30)
    assert code == (259 if WIN else 259 % 256), code
    assert not m.alive(rebuilt) and not m.alive(h)
    assert m.process_start(h.pid) is None   # exited, still held by our handle / unreaped
    if os.path.isdir("/proc/self") and hasattr(os, "waitid"):
        # wait read the code without reaping: the zombie keeps the group id reserved
        with open("/proc/%d/stat" % h.pid) as f:
            assert f.read().rsplit(")", 1)[1].split()[0] == "Z", "wait reaped the root"
    m.kill_tree(h)
    assert m.wait(h) == code
    ok()
elif check == "pid-start":
    # process_start is in the OS's own unit, and spawn records it as pid_start.
    now = time.time()
    mine = m.process_start(os.getpid())
    assert type(mine) is int, mine
    if WIN:   # FILETIME: 100 ns since 1601-01-01 UTC
        age = (now + 11644473600) - mine / 1e7
    elif os.path.isdir("/proc/self"):   # clock ticks since boot
        with open("/proc/uptime") as f:
            age = float(f.read().split()[0]) - mine / os.sysconf("SC_CLK_TCK")
    else:   # seconds since the epoch
        age = now - mine
    assert -2 < age < 600, age
    h = m.spawn(py("import time; time.sleep(30)"), ".", None, None, job="j-ps", output="ps.txt")
    assert h.pid_start == m.process_start(h.pid) and h.pid_start >= mine
    m.kill_tree(h)
    assert m.process_start(h.pid) is None
    assert m.process_start(0) is None and m.process_start(-5) is None
    ok()
elif check == "tree-exit":
    # The root exits and leaves background children; kill_tree ends them; usage counts them;
    # members lists them (and not the exited root), and nothing after kill_tree.
    h = m.spawn(tree(2, 0), ".", None, None, job="j-te", output="te.txt")
    procs = kids("te.txt", 2)
    assert m.wait(h, 30) == 0
    time.sleep(0.3)
    assert all(m.process_start(p) == s for p, s in procs), "children died with the root"
    u = m.usage(h)   # the two children; the exited root is not live (a zombie on POSIX)
    assert u["processes"] == 2 and type(u["cpu_seconds"]) is float, u
    assert sorted(m.members(h)) == sorted(p for p, _ in procs), (m.members(h), procs)
    try:
        m.kill_tree(h)
        assert m.members(h) == [], m.members(h)
        m.kill_tree(h)   # idempotent
        assert gone(procs), "children outlived kill_tree"
        assert m.usage(h) == m.usage(h) and m.usage(h)["processes"] >= 2
        assert m.wait(h, 0) == 0
    finally:
        for p, s in procs:
            if m.process_start(p) == s:
                own_kill(p)
    ok()
elif check == "tree-kill":
    # kill_tree on a running root ends the root and its children; wait then gives the code at
    # once (Windows: the code TerminateJobObject set; POSIX: minus the signal).
    h = m.spawn(tree(2, 60), ".", None, None, job="j-tk", output="tk.txt")
    procs = kids("tk.txt", 2) + [(h.pid, h.pid_start)]
    try:
        m.kill_tree(h)
        assert gone(procs), "a process outlived kill_tree"
        t0 = time.monotonic()
        code = m.wait(h)
        assert time.monotonic() - t0 < 1 and code == (1 if WIN else -9), code
    finally:
        for p, s in procs:
            if m.process_start(p) == s:
                own_kill(p)
    ok()
elif check == "usage":
    # Windows reads the job: exited descendants count, peak commit is exact. Elsewhere peak is
    # None and only live members of the group count.
    code = ("import subprocess, sys, time\n"
            "subprocess.run([sys.executable, '-I', '-c',"
            " 'b = bytearray(96 << 20); t = __import__(\"time\").process_time()\\n"
            "while __import__(\"time\").process_time() - t < 0.3: pass'])\n"
            "print('done', flush=True); time.sleep(30)")
    h = m.spawn(py(code), ".", None, None, job="j-us", output="us.txt")
    try:
        assert until(lambda: "done" in read("us.txt"), 30), read("us.txt")
        u = m.usage(h)
        assert set(u) == {"cpu_seconds", "peak_commit_bytes", "processes"}, u
        assert u["processes"] == 1, u
        if WIN:
            assert u["peak_commit_bytes"] >= 96 << 20 and u["cpu_seconds"] >= 0.3, u
        else:
            assert u["peak_commit_bytes"] is None and u["cpu_seconds"] >= 0, u
    finally:
        m.kill_tree(h)
    final = m.usage(h)
    assert final == m.usage(h) and final["processes"] == 1, final
    ok()
elif check == "fork-at-once":
    # Windows: a child the root starts as its very first act is inside the job (the root is
    # created suspended and assigned before it runs), so it dies with the job.
    if not WIN:
        skip("Windows only")
    h = m.spawn(tree(1, 60), ".", None, None, job="j-fa", output="fa.txt")
    procs = kids("fa.txt", 1)
    try:
        m.kill_tree(h)
        assert gone(procs), "the first child escaped the job"
    finally:
        for p, s in procs:
            if m.process_start(p) == s:
                own_kill(p)
    ok()
elif check == "owner-dies":
    # Windows: when the owner dies without kill_tree (hard kill), KILL_ON_JOB_CLOSE ends the tree.
    if not WIN:
        skip("Windows only")
    owner = ("import importlib.util, sys, time\n"
             "s = importlib.util.spec_from_file_location('r', sys.argv[1]); m = importlib.util.module_from_spec(s)\n"
             "s.loader.exec_module(m)\n"
             "h = m.spawn(sys.argv[2:], '.', None, None, job='j-od', output='od.txt')\n"
             "print(h.pid, h.pid_start, flush=True); time.sleep(60)\n")
    o = subprocess.Popen([PY, "-I", "-c", owner, path] + tree(2, 60), stdout=subprocess.PIPE, text=True)
    procs = []
    try:
        root = tuple(int(x) for x in o.stdout.readline().split())
        procs = kids("od.txt", 2) + [root]
        o.kill()   # TerminateProcess on our own owner, by its PID
        o.wait()
        assert gone(procs), "the tree outlived its owner"
    finally:
        o.kill()
        for p, s in procs:
            if m.process_start(p) == s:
                own_kill(p)
    ok()
elif check == "breakaway":
    # Windows: a process in the job that asks to break away is refused (Access denied); the
    # runner never grants it, and nothing escapes.
    if not WIN:
        skip("Windows only")
    code = ("import _winapi, sys\n"
            "try:\n"
            "    r = _winapi.CreateProcess(None, 'cmd /c exit 0', None, None, False, 0x01000000,"
            " None, None, None)\n"
            "except OSError as e:\n"
            "    print('BREAKAWAY REFUSED winerror=%s' % e.winerror, flush=True); sys.exit(7)\n"
            "print('ESCAPED', r[2], flush=True)\n")
    h = m.spawn(py(code), ".", None, None, job="j-ba", output="ba.txt")
    rc = m.wait(h, 30)
    m.kill_tree(h)
    text = read("ba.txt")
    if "ESCAPED" in text:
        own_kill(int(text.split()[1]))
    assert rc == 7 and "BREAKAWAY REFUSED winerror=5" in text, (rc, text)
    ok()
elif check == "rebuilt-kill":
    # A handle rebuilt from a ledger: on Windows kill_tree refuses it; on POSIX it signals the
    # group while the root is alive, and leaves survivors alone once the root has exited.
    if WIN:
        h = m.spawn(py("import time; time.sleep(30)"), ".", None, None, job="j-rk", output="rk.txt")
        try:
            m.kill_tree(m.Handle(h.job, h.pid, h.pid_start))
        except ValueError:
            pass
        else:
            raise AssertionError("a rebuilt handle was accepted on Windows")
        finally:
            m.kill_tree(h)
        ok()
        raise SystemExit(0)
    h = m.spawn(tree(1, 60), ".", None, None, job="j-rk", output="rk.txt")
    procs = kids("rk.txt", 1) + [(h.pid, h.pid_start)]
    m.kill_tree(m.Handle(h.job, h.pid, h.pid_start))
    assert gone(procs), "the group outlived a rebuilt kill_tree"
    m.kill_tree(h)
    h = m.spawn(tree(1, 0), ".", None, None, job="j-rk2", output="rk2.txt")
    procs = kids("rk2.txt", 1)
    assert m.wait(h, 30) == 0
    m.kill_tree(m.Handle(h.job, h.pid, h.pid_start))
    time.sleep(0.3)
    assert all(m.process_start(p) == s for p, s in procs), "a survivor of an exited root was killed"
    m.kill_tree(h)
    assert gone(procs)
    ok()
elif check == "setsid":
    # POSIX caveat: a descendant that calls setsid() leaves the group and kill_tree misses it.
    if WIN:
        skip("POSIX only")
    code = ("import subprocess, sys, time\n"
            "p = subprocess.Popen([sys.executable, '-I', '-c', 'import time; time.sleep(60)'],"
            " start_new_session=True)\n"
            "print(p.pid, flush=True); time.sleep(60)\n")
    h = m.spawn(py(code), ".", None, None, job="j-ss", output="ss.txt")
    procs = kids("ss.txt", 1)
    try:
        m.kill_tree(h)
        time.sleep(0.3)
        assert all(m.process_start(p) == s for p, s in procs), "setsid child was killed"
    finally:
        for p, s in procs:
            own_kill(p)
    ok()
elif check == "ps-fallback":
    # POSIX without /proc: start times from `ps -o lstart=` in epoch seconds, usage summed from
    # `ps` over the group. Run on Linux by hiding /proc from the module.
    if WIN:
        skip("POSIX only")
    real = m.os.path.isdir
    m.os.path.isdir = lambda p: False if p == "/proc/self" else real(p)
    mine = m.process_start(os.getpid())
    assert type(mine) is int and -2 < time.time() - mine < 600, mine
    h = m.spawn(tree(1, 60), ".", None, None, job="j-pf", output="pf.txt")
    procs = kids("pf.txt", 1)
    try:
        assert m.alive(h) and type(h.pid_start) is int and abs(h.pid_start - time.time()) < 60
        u = m.usage(h)
        assert u["processes"] == 2 and u["peak_commit_bytes"] is None, u
        assert m._cpu_text_seconds("1-02:03:04") == 93784 and m._cpu_text_seconds("0:01.50") == 1.5
    finally:
        m.kill_tree(h)
    assert gone(procs) and m.process_start(h.pid) is None
    h = m.spawn(tree(1, 0), ".", None, None, job="j-pf2", output="pf2.txt")
    procs = kids("pf2.txt", 1)
    try:
        assert m.wait(h, 30) == 0
        u = m.usage(h)   # the child only: `ps` lists the zombie root as <defunct>
        assert u["processes"] == 1, u
    finally:
        m.kill_tree(h)
    assert gone(procs)
    ok()
elif check == "no-waitid":
    # POSIX without os.waitid: wait reaps the root and keeps its status; kill_tree still ends the
    # group while `ps` lists a member of it.
    if WIN:
        skip("POSIX only")
    m._HAS_WAITID = False
    h = m.spawn(tree(1, 0), ".", None, None, job="j-nw", output="nw.txt")
    procs = kids("nw.txt", 1)
    try:
        assert m.wait(h, 30) == 0 and m.wait(h, 0) == 0
        m.kill_tree(h)
        assert gone(procs), "the group outlived kill_tree after wait reaped the root"
        assert m.wait(h) == 0
    finally:
        for p, s in procs:
            if m.process_start(p) == s:
                own_kill(p)
    ok()
elif check == "cleanup":
    # Each command is time-boxed and killed with its tree; a failure or a hang is reported and
    # the next action still runs; nothing raises. Without a container CLI there is no
    # container line at all.
    m.CLEANUP_TIMEOUT_SECONDS = 2
    os.makedirs("empty-path")
    os.environ["PATH"] = os.path.abspath("empty-path")   # no container CLI on this PATH
    hang = ("import subprocess, sys, time\n"
            "p = subprocess.Popen([sys.executable, '-I', '-c', 'import time; time.sleep(60)'])\n"
            "open('grandchild.txt', 'w').write('%d' % p.pid); time.sleep(60)\n")
    job = {"id": "j-cl", "cleanup": [
        [PY, "-I", "-c", "import os; print(os.environ['LIPOK_JOB'])"],
        [PY, "-I", "-c", "import sys; print('first'); print('it broke'); sys.exit(4)"],
        [PY, "-I", "-c", hang],
        ["lipok-no-such-program-" + uuid.uuid4().hex],
        [PY, "-I", "-c", "pass"]]}
    t0 = time.monotonic()
    lines = m.cleanup(job)
    took = time.monotonic() - t0
    assert len(lines) == 5, lines
    assert lines[0].startswith("OK command ") and lines[4].startswith("OK command "), lines
    assert lines[1].startswith("FAILED command ") and lines[1].endswith(": exit 4: it broke"), lines
    assert lines[2].startswith("TIMEOUT command "), lines
    assert lines[3].startswith("FAILED command lipok-no-such-program-"), lines
    assert took < 2 + 15, took
    grand = int(read("grandchild.txt"))
    assert until(lambda: m.process_start(grand) is None), "the hung command's child survived"
    assert m.cleanup({"id": "j-cl"}) == [] and m.cleanup({"id": "j-cl", "cleanup": []}) == []
    ok()
elif check == "docker-cli":
    # Against a stand-in `docker` on PATH: only full ids of the listing are stopped (its stderr
    # shares the output file, and `docker stop` would take a short hex word as an id prefix);
    # a failed stop, a failed listing and a hung listing are each one report line; no raise.
    m.CLEANUP_TIMEOUT_SECONDS = 2
    os.makedirs("bin")
    A, B = "a" * 64, "b" * 64
    with open("fake.py", "w") as f:
        f.write("""import os, sys, time
mode = open(os.environ['LIPOK_T_MODE']).read().strip()
if sys.argv[1] == 'ps':
    if mode == 'hang': time.sleep(60)
    print('WARNING: deadbeefcafe odd config', file=sys.stderr, flush=True)
    if mode == 'fail': print('cannot connect', file=sys.stderr); sys.exit(1)
    n = 64 if '--no-trunc' in sys.argv else 12
    print('a' * n); print('b' * n)
elif sys.argv[1] == 'stop':
    print(sys.argv[2], file=open(os.environ['LIPOK_T_STOPS'], 'a'))
    if sys.argv[2] == 'b' * 64: print('no such container'); sys.exit(1)
""")
    fake = os.path.abspath("fake.py")
    if WIN:
        with open(os.path.join("bin", "docker.cmd"), "w") as f:
            f.write("""@"%s" -I "%s" %%*
@exit /b %%errorlevel%%
""" % (PY, fake))
    else:
        with open(os.path.join("bin", "docker"), "w") as f:
            f.write("""#!/bin/sh
exec "%s" -I "%s" "$@"
""" % (PY, fake))
        os.chmod(os.path.join("bin", "docker"), 0o755)
    os.environ["PATH"] = os.path.abspath("bin") + os.pathsep + os.environ["PATH"]
    os.environ["LIPOK_T_MODE"], os.environ["LIPOK_T_STOPS"] = (os.path.abspath("mode.txt"),
                                                               os.path.abspath("stops.txt"))
    def run(mode):
        with open("mode.txt", "w") as f:
            f.write(mode)
        return m.cleanup({"id": "j-d"})
    lines = run("ok")
    assert lines == ["OK stop container " + A,
                     "FAILED stop container %s: exit 1: no such container" % B], lines
    assert read("stops.txt").split() == [A, B], read("stops.txt")
    assert run("fail") == ["FAILED list containers lipok.job=j-d: exit 1: cannot connect"]
    assert run("hang") == ["TIMEOUT list containers lipok.job=j-d"]
    ok()
elif check == "docker":
    # Containers labelled lipok.job=<id> are stopped; a container with another label is not.
    # Skips without a running Docker or a local image; never pulls.
    import shutil
    docker = shutil.which("docker")
    if not docker:
        skip("no docker CLI")
    try:
        if subprocess.run([docker, "info"], capture_output=True, timeout=60).returncode != 0:
            skip("docker is not running")
    except subprocess.TimeoutExpired:
        skip("docker did not answer")
    image = next((i for i in ("busybox:latest", "alpine:latest", "ubuntu:24.04", "ubuntu:22.04",
                              "debian:bookworm-slim", "debian:latest")
                  if subprocess.run([docker, "image", "inspect", i], capture_output=True).returncode == 0), None)
    if not image:
        skip("no small local image (tests never pull)")
    mine, other = "lipok-test-" + uuid.uuid4().hex, "lipok-test-" + uuid.uuid4().hex
    try:
        cids = {}
        for label in (mine, other):
            r = subprocess.run([docker, "run", "-d", "--rm", "--init", "--pull", "never", "--label",
                                "lipok.job=" + label, image, "sleep", "120"],
                               capture_output=True, text=True, timeout=120)
            assert r.returncode == 0, r.stderr
            cids[label] = r.stdout.strip()
        lines = m.cleanup({"id": mine})
        assert lines == ["OK stop container " + cids[mine]], lines
        running = lambda label: subprocess.run([docker, "ps", "-q", "--no-trunc", "--filter",
                                                "label=lipok.job=" + label],
                                               capture_output=True, text=True).stdout.split()
        assert running(mine) == [] and running(other) == [cids[other]], (running(mine), running(other))
    finally:
        for label in (mine, other):
            for cid in subprocess.run([docker, "ps", "-q", "--filter", "label=lipok.job=" + label],
                                      capture_output=True, text=True).stdout.split():
                subprocess.run([docker, "stop", "-t", "1", cid], capture_output=True)
    ok()
elif check == "memory-limit":
    # memory_bytes holds the whole tree (here a grandchild allocates): Windows refuses the
    # allocation past it and memory_limit_hit reports it from the job's own message, before and
    # after kill_tree (and from kill_tree's reading when nobody asked before); a tree under its
    # limit, and one without a limit, report False. Where the limit cannot be enforced,
    # memory_limit_skip names why and spawn refuses the limit instead of running without it.
    grab = ("import sys\n"
            "a = []\n"
            "try:\n"
            "    while len(a) < 64: a.append(bytearray(8 << 20))\n"
            "except MemoryError:\n"
            "    print('MEMERR', len(a), flush=True); sys.exit(3)\n"
            "print('HELD', len(a), flush=True)\n")
    root = ("import subprocess, sys\n"
            "r = subprocess.run([sys.executable, '-I', '-c', sys.argv[1]])\n"
            "print('CHILD', r.returncode, flush=True); sys.exit(r.returncode)\n")
    limit = 64 << 20
    skip_why = m.memory_limit_skip()
    if skip_why is not None:
        assert not WIN, "Windows always enforces memory_bytes: " + skip_why
        assert isinstance(skip_why, str) and skip_why.strip() and "\n" not in skip_why, repr(skip_why)
        try:
            m.spawn(py("open('started.txt', 'w').close()"), ".", None, {"memory_bytes": limit},
                    job="j-mem", output="mem.txt")
        except OSError as e:
            assert skip_why in str(e), (e, skip_why)
        else:
            raise AssertionError("memory_bytes accepted where it cannot be enforced")
        time.sleep(0.5)
        assert not os.path.exists("started.txt"), "a refused spawn started its command"
        h = m.spawn(py("pass"), ".", None, None, job="j-mem0", output="mem0.txt")
        assert m.wait(h, 30) == 0 and m.memory_limit_hit(h) is False
        m.kill_tree(h)
        skip("memory limit not enforceable here (named): " + skip_why)
    h = m.spawn(py(root) + [grab], ".", None, {"memory_bytes": limit}, job="j-mem", output="mem.txt")
    rc = m.wait(h, 60)
    assert rc is not None, "the tree did not end"
    assert until(lambda: m.memory_limit_hit(h)), (rc, read("mem.txt"))
    m.kill_tree(h)
    assert m.memory_limit_hit(h) is True
    text = read("mem.txt")
    if WIN:
        assert rc == 3 and "MEMERR" in text and "CHILD 3" in text, (rc, text)
    else:   # the kernel OOM-killed the grandchild inside the tree's own cgroup
        assert "HELD" not in text, (rc, text)
    # nobody asked before kill_tree: kill_tree's reading still has it
    h = m.spawn(py(root) + [grab], ".", None, {"memory_bytes": limit}, job="j-mem2", output="mem2.txt")
    assert m.wait(h, 60) is not None
    time.sleep(0.3)
    m.kill_tree(h)
    assert m.memory_limit_hit(h) is True, read("mem2.txt")
    # under the limit, and without one: False
    small = grab.replace("len(a) < 64", "len(a) < 1")
    for limits, out in (({"memory_bytes": 256 << 20}, "mem3.txt"), (None, "mem4.txt"), ({}, "mem5.txt")):
        h = m.spawn(py(root) + [small], ".", None, limits, job="j-mem3", output=out)
        assert m.wait(h, 60) == 0, read(out)
        assert m.memory_limit_hit(h) is False, (limits, read(out))
        m.kill_tree(h)
        assert m.memory_limit_hit(h) is False and "HELD 1" in read(out), (limits, read(out))
    if not WIN:   # the cgroup the runner made is gone with the tree
        own = m._cgroup_parent()[0]
        assert not [n for n in os.listdir(own) if n.startswith("lipok-j-mem")], os.listdir(own)
    ok()
elif check == "tree-hash":
    # tree.before / tree.after: "clean", or a dirty hash over status, index, diff and every
    # untracked, not-ignored file; equal trees hash equal, different ones never do.
    import shutil
    if not shutil.which("git"):
        skip("no git")
    repo = os.path.join(here, "repo")
    os.makedirs(repo)
    g = lambda *a: subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *a],
                                  cwd=repo, capture_output=True, check=True)
    g("init", "-q")
    with open(os.path.join(repo, ".gitignore"), "w") as f:
        f.write("ignored.txt\n")
    with open(os.path.join(repo, "a.txt"), "w") as f:
        f.write("one\n")
    g("add", "."); g("commit", "-q", "-m", "c")
    state = lambda: m._tree_state(repo)
    assert state() == "clean"
    with open(os.path.join(repo, "ignored.txt"), "w") as f:
        f.write("x")
    assert state() == "clean", "an ignored file made the tree dirty"
    os.makedirs(os.path.join(repo, "d"))
    with open(os.path.join(repo, "d", "new.txt"), "w") as f:
        f.write("v1")
    s1 = state()
    assert s1.startswith("dirty:") and len(s1) == 6 + 64 and state() == s1, s1
    # The format, rebuilt here from git and the file: "<name>\0<sha256 hex>\0" per entry.
    import hashlib
    git = lambda *a: subprocess.run(["git", *a], cwd=repo, capture_output=True, check=True).stdout
    h256 = lambda b: hashlib.sha256(b).hexdigest()
    want = [("status", h256(git("status", "--porcelain=v1", "-z", "--untracked-files=all"))),
            ("index", h256(git("diff", "--cached", "--binary", "--no-ext-diff", "--no-textconv"))),
            ("diff", h256(git("diff", "HEAD", "--binary", "--no-ext-diff", "--no-textconv"))),
            ("d/new.txt", h256(b"v1"))]
    assert s1 == "dirty:" + h256(b"".join(n.encode() + b"\0" + d.encode() + b"\0" for n, d in want)), s1
    with open(os.path.join(repo, "d", "new.txt"), "w") as f:
        f.write("v2")
    s2 = state()
    assert s2.startswith("dirty:") and s2 != s1, "an untracked file's content is not in the hash"
    names = [n for n, _ in m._tree_manifest(repo)]
    assert names == ["status", "index", "diff", "d/new.txt"], names
    os.remove(os.path.join(repo, "d", "new.txt"))
    with open(os.path.join(repo, "a.txt"), "w") as f:
        f.write("two\n")
    worktree_only = state()
    g("add", "a.txt")
    staged = state()
    assert len({worktree_only, staged, s1, s2}) == 4, "index and worktree changes share a hash"
    ok()
else:
    raise SystemExit("unknown check " + check)
PYEOF

t compile 0 "" -- python -I -m py_compile "$PY"
t top-imports 0 "OK top-imports" -- python -I "$T/probe.py" "$PY" top-imports
t import-alone 0 "OK import-alone" -- python -I "$T/probe.py" "$T/alone/lipok_runner.py" import-alone
t no-lipok 0 "OK no-lipok" -- python -I "$T/probe.py" "$PY" no-lipok
t interface 0 "OK interface" -- python -I "$T/probe.py" "$PY" interface
t contract-text 0 "OK contract-text" -- python -I "$T/probe.py" "$PY" contract-text
t handle 0 "OK handle" -- python -I "$T/probe.py" "$PY" handle
t schema 0 "OK schema" -- python -I "$T/probe.py" "$PY" schema
t example 0 "OK example" -- python -I "$T/probe.py" "$PY" example
t probe-unknown 1 "unknown check" -- python -I "$T/probe.py" "$PY" nothing
for c in output env refusals wait-alive pid-start tree-exit tree-kill usage fork-at-once owner-dies \
         breakaway rebuilt-kill setsid ps-fallback no-waitid cleanup docker-cli docker memory-limit tree-hash; do tb "$c"; done
t behave-unknown 1 "unknown check" -- python -I "$T/behave.py" "$PY" nothing
echo "PASS=$PASS SKIP=$SKIP FAIL=$FAIL"
