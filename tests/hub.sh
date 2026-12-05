#!/usr/bin/env bash
# Tests for lipok_hub.py: the command table, the stubs of the commands not built yet, and
# `hub sample` (live on the running OS, plus fixtures for the parts CI cannot reach).
# Usage: bash tests/hub.sh <path to lipok_hub.py> <empty test dir>
set -u
PY="$1"; T="$2"
export LIPOK_HOME="$T/home"; mkdir -p "$LIPOK_HOME" "$T/alone"   # never the real ~/.lipok
PASS=0; FAIL=0
t() { # t <name> <expected exit> <expected last line> -- cmd...
  local name="$1" ex="$2" last="$3"; shift 4
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" = "$ex" ] && [ "$(printf '%s\n' "$out" | tail -1 | tr -d '\r')" = "$last" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $name: rc=$rc out=$out"; fi
}
cp "$PY" "$T/alone/lipok_hub.py"
# The commands run on a copy in a folder whose name has a space; H is an array, so that path
# stays one argument.
mkdir -p "$T/a b"; cp "$PY" "$T/a b/lipok_hub.py"
H=(python -I "$T/a b/lipok_hub.py")

# The table of docs/resource-hub/architecture.md, "CLI".
CMDS="run reserve release heartbeat status why sample report mcp reap config-check"
STUBS="run reserve release heartbeat status why report mcp reap config-check"
for c in $STUBS; do
  t "stub-$c" 2 "NOT IMPLEMENTED hub $c" -- "${H[@]}" "$c"
  t "stub-$c-args" 2 "NOT IMPLEMENTED hub $c" -- "${H[@]}" "$c" --repo o/r --json
done
t no-command 2 "USAGE lipok_hub.py <command> ..." -- "${H[@]}"
t unknown 2 "USAGE unknown hub command: frob" -- "${H[@]}" frob
t prefix-is-unknown 2 "USAGE unknown hub command: config" -- "${H[@]}" config
t case-is-unknown 2 "USAGE unknown hub command: RUN" -- "${H[@]}" RUN
t alone 2 "NOT IMPLEMENTED hub status" -- python -I "$T/alone/lipok_hub.py" status
# probe.py <module path> <check>: loads the module by path, prints "OK <check>" or raises.
cat > "$T/probe.py" <<'PYEOF'
import importlib.util, os, sys
path, check, expected = sys.argv[1], sys.argv[2], sys.argv[3:]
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
sys.path.insert(0, os.path.dirname(os.path.abspath(path)))
spec = importlib.util.spec_from_file_location("lipok_hub", path)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
if check == "import":
    assert not any(k.startswith("lipok") and k != "lipok_hub" for k in sys.modules), sorted(sys.modules)
elif check == "table":
    assert list(m.COMMANDS) == expected, (list(m.COMMANDS), expected)
    for c in expected:
        assert ("\n  " + c + " ") in m.__doc__, "the docstring does not list " + c
    status = [l for l in m.__doc__.splitlines() if l.startswith("  status ")]
    assert status and "--orphans" in status[0] and "--unmanaged" in status[0], status
elif check in ("plain", "json", "utc", "processes", "gpu", "unwritable"):
    # <check> <stdout file> [<copy of the samples file before the run>]: `hub sample` output.
    import json
    from datetime import datetime, timedelta, timezone
    out = open(expected[0], encoding="utf-8").read()
    last = out.splitlines()[-1]
    folder = os.path.join(os.environ["LIPOK_HOME"], "hub", "samples")
    lines = lambda f: open(f, encoding="utf-8").read().splitlines()
    file_for = lambda rec: os.path.join(folder, rec["t"][:10] + ".jsonl")
    def sane(rec):
        assert set(rec) >= {"t", "os", "interval_s", "cpu", "memory", "commit", "pagefile", "paging"}, sorted(rec)
        t = datetime.strptime(rec["t"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        assert abs(datetime.now(timezone.utc) - t) < timedelta(minutes=5), "t is not UTC now: " + rec["t"]
        sections = ("cpu", "memory", "commit", "pagefile", "paging")
        for k in sections:
            assert isinstance(rec[k].get("available"), bool), (k, rec[k])
        if rec["os"] not in ("windows", "linux"):
            return
        for k in sections:
            assert rec[k]["available"], (k, rec[k])
        cpu, mem, com, pf = rec["cpu"], rec["memory"], rec["commit"], rec["pagefile"]
        assert 0 <= cpu["percent"] <= 100 and cpu["count"] >= 1, cpu
        assert mem["physical_total"] > 2 ** 28, mem   # bytes, not pages or kB
        assert 0 < mem["physical_available"] <= mem["physical_total"], mem
        assert com["total"] > 2 ** 28 and com["limit"] > 2 ** 28, com
        assert 0 <= pf["used"] <= pf["total"], pf
        assert rec["paging"]["pages_per_s"] >= 0, rec["paging"]
        if rec["os"] == "windows":   # Linux may commit past its limit; Windows never does
            assert com["total"] <= com["limit"] and com["total"] <= com["peak"], com
            assert pf["used"] <= pf["peak"], pf
        else:
            assert com["peak"] is None and pf["peak"] is None, (com, pf)
    if check == "utc":   # <offset>: the probe runs under the same TZ, which must have taken effect
        import time
        assert time.timezone == int(expected[1]), ("TZ not in effect", time.timezone, expected[1])
    if check == "unwritable":
        assert last.startswith("ERROR cannot write ") and "Traceback" not in out, out
    elif check == "plain":
        assert last.startswith("SAMPLE "), out
        files = os.listdir(folder)
        assert len(files) == 1, files
        f = os.path.join(folder, files[0])
        assert os.path.samefile(last[len("SAMPLE "):], f), (last, f)
        recs = lines(f)
        assert len(recs) == 1, recs
        rec = json.loads(recs[0])
        sane(rec)
        assert os.path.normcase(file_for(rec)) == os.path.normcase(f), (rec["t"], f)
        assert "processes" not in rec and "gpu" not in rec, sorted(rec)
        assert any(l.startswith("cpu ") for l in out.splitlines()), out
        assert any(l.startswith("commit ") for l in out.splitlines()), out
    else:
        rec = json.loads(last)   # --json: the last line is the record
        sane(rec)
        recs = lines(file_for(rec))
        assert recs[-1] == last, "stdout is not the appended line"
        if check == "json":   # appended, not rewritten
            before = lines(expected[1])
            if os.path.basename(expected[1]) == os.path.basename(file_for(rec)):
                assert recs == before + [last], (len(before), len(recs))
        elif check == "processes":
            p = rec["processes"]
            assert isinstance(p.get("available"), bool), p
            if rec["os"] in ("windows", "linux"):
                assert p["available"] and p["count"] > 1, p
                for key, rank in (("private_ws", "by_ws"), ("commit", "by_commit")):
                    rows = p[rank]
                    assert 1 <= len(rows) <= 10, (rank, len(rows))
                    for r in rows:
                        assert set(r) == {"pid", "ppid", "name", "ws", "private_ws", "commit", "start"}, r
                    sizes = [r[key] if r[key] is not None else r["ws"] for r in rows]
                    assert sizes == sorted(sizes, reverse=True) and sizes[0] > 0, (rank, sizes)
        elif check == "gpu":
            g = rec["gpu"]
            assert isinstance(g.get("available"), bool), g
            if not g["available"]:
                assert isinstance(g.get("reason"), str) and g["reason"], g
            else:
                assert isinstance(g["engines"], dict) and len(g["by_util"]) <= 10, g
                for e in g["by_util"] + g["by_dedicated"]:
                    assert set(e) == {"pid", "name", "util", "engines", "dedicated", "shared"}, e
            if rec["os"] != "windows":
                assert not g["available"], g
elif check == "own-process":
    # The shared process table lists this probe, with its parent, command line and memory.
    from datetime import datetime, timedelta, timezone
    if sys.platform != "win32" and not os.path.isdir("/proc/self"):
        try:
            m.process_table()
        except RuntimeError:
            print("OK " + check)
            raise SystemExit(0)
        raise AssertionError("no RuntimeError without /proc")
    me = [r for r in m.process_table() if r["pid"] == os.getpid()]
    assert len(me) == 1, me
    me = me[0]
    assert me["ppid"] == os.getppid(), (me, os.getppid())
    assert "python" in me["name"].lower(), me
    assert me["cmdline"] and "own-process" in me["cmdline"], me
    assert me["ws"] > 0 and me["commit"] > 0 and me["private_ws"] > 0, me
    start = datetime.strptime(me["start"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    assert abs(datetime.now(timezone.utc) - start) < timedelta(minutes=2), me
elif check == "linux-fixture":
    # A fake /proc root: the Linux counters and process table, on any OS.
    import types
    from datetime import datetime, timezone
    proc = os.path.join(expected[0], "proc")
    def put(rel, data):
        full = os.path.join(proc, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "wb") as f:
            f.write(data if isinstance(data, bytes) else data.encode())
    mem = ("MemTotal: 1000 kB\nMemFree: 100 kB\nMemAvailable: 400 kB\nSwapTotal: 300 kB\n"
           "SwapFree: 200 kB\nCommitLimit: 800 kB\nCommitted_AS: 900 kB\nHugePages_Total: 0\n")
    put("meminfo", mem)
    # cpu columns: user nice system idle iowait irq softirq steal guest guest_nice
    put("stat", "cpu  10 0 10 100 20 0 0 0 0 0\ncpu0 10 0 10 100 20 0 0 0 0 0\nbtime 1700000000\n")
    put("vmstat", "pgpgin 5\npswpin 100\npswpout 50\n")
    def tick(seconds):   # the interval passes: 200 jiffies, 50 of them idle; 50 pages swapped
        put("stat", "cpu  85 0 85 140 30 0 0 0 999 999\nbtime 1700000000\n")
        put("vmstat", "pgpgin 9\npswpin 130\npswpout 70\n")
    real_time = m.time
    clock = iter([10.0, 10.25])   # the sleep took 0.25 s, not the 0.5 asked: the rate uses 0.25
    m.time = types.SimpleNamespace(sleep=tick, monotonic=lambda: next(clock))
    try:
        out = m._linux_counters(0.5, proc)
    finally:
        m.time = real_time
    assert out["cpu"] == {"available": True, "percent": 75.0, "count": os.cpu_count()}, out["cpu"]
    assert out["memory"] == {"available": True, "physical_total": 1024000, "physical_available": 409600}, out
    assert out["commit"] == {"available": True, "total": 921600, "limit": 819200, "peak": None}, out
    assert out["pagefile"] == {"available": True, "total": 307200, "used": 102400, "peak": None}, out
    assert out["paging"] == {"available": True, "pages_per_s": 200.0}, out
    put("meminfo", mem.replace("Committed_AS: 900 kB\n", ""))
    put("vmstat", "pgpgin 9\n")
    out = m._linux_counters(0.0, proc)
    assert out["commit"]["available"] is False and "Committed_AS" in out["commit"]["reason"], out
    assert out["memory"]["available"] and out["paging"]["available"] is False, out
    assert out["cpu"]["available"] is False, out   # no CPU time passed
    put("vmstat", "pswpin 130\npswpout 70\n")
    out = m._linux_counters(0.0, proc)
    assert out["paging"] == {"available": False, "reason": "no interval to measure a rate over"}, out
    def stat(pid, comm, ppid, start):   # field 22 (starttime) is the 20th word after ")"
        return f"{pid} ({comm}) S {ppid} " + " ".join(["7"] * 17) + f" {start} 0 0\n"
    put("42/stat", stat(42, "a) (b", 1, 250))
    put("42/cmdline", b"python\0-c\0x y\0")
    put("42/status", "Name:\ta) (b\nVmRSS:\t    2048 kB\nRssAnon:\t    1024 kB\nVmSwap:\t     512 kB\n")
    put("2/stat", stat(2, "kthreadd", 0, 3))
    put("2/cmdline", b"")
    put("2/status", "Name:\tkthreadd\nState:\tS (sleeping)\n")
    put("77/stat", stat(77, "gone", 42, 9))
    # The kernel cuts comm to 15 bytes, which can split a UTF-8 character: the row stays.
    word = "".join(map(chr, (0x442, 0x435, 0x441, 0x442, 0x43E, 0x432, 0x44B, 0x439)))   # 16 bytes
    cut = word.encode("utf-8")[:15]
    put("55/stat", b"55 (" + cut + b") S 1 " + b" ".join([b"7"] * 17) + b" 4 0 0\n")
    put("55/status", b"Name:\t" + cut + b"\nVmRSS:\t 8 kB\nRssAnon:\t 4 kB\n")
    put("66/stat", "66 (short)\n")   # not a stat line: that row is skipped, not the table
    put("self/stat", "not a process\n")
    os.makedirs(os.path.join(proc, "net"), exist_ok=True)
    hz = os.sysconf("SC_CLK_TCK") if hasattr(os, "sysconf") else 100
    iso = lambda s: datetime.fromtimestamp(1700000000 + s / hz, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    rows = {r["pid"]: r for r in m._linux_process_table(proc)}
    assert sorted(rows) == [2, 42, 55, 77], sorted(rows)
    assert rows[55]["name"].startswith(word[:7]) and rows[55]["ws"] == 8192, rows[55]
    assert rows[42] == {"pid": 42, "ppid": 1, "name": "a) (b", "cmdline": "python -c x y",
                        "ws": 2097152, "private_ws": 1048576, "commit": 1572864, "start": iso(250)}, rows[42]
    assert rows[2] == {"pid": 2, "ppid": 0, "name": "kthreadd", "cmdline": None, "ws": None,
                       "private_ws": None, "commit": None, "start": iso(3)}, rows[2]
    assert rows[77]["ppid"] == 42 and rows[77]["cmdline"] is None and rows[77]["ws"] is None, rows[77]
elif check == "gpu-fixture":
    # Utilisation is per engine: a process's type figure is its busiest engine of that type (30,
    # not 30 + 20); the machine's is the busiest engine with every process on it added (30 + 15).
    engine = {"pid_10_luid_0x0_0x1_phys_0_eng_0_engtype_3D": 30.0,
              "pid_10_luid_0x0_0x1_phys_0_eng_1_engtype_3D": 20.0,
              "pid_10_luid_0x0_0x1_phys_0_eng_2_engtype_Copy": 5.0,
              "pid_20_luid_0x0_0x1_phys_0_eng_3_engtype_VideoDecode": 10.0,
              "pid_40_luid_0x0_0x1_phys_0_eng_0_engtype_3D": 0.0,
              "pid_50_luid_0x0_0x1_phys_0_eng_0_engtype_3D": 15.0,
              "not an instance": 99.0}
    dedicated = {"pid_20_luid_0x0_0x1_phys_0": 1000.0, "pid_10_luid_0x0_0x1_phys_0": 10.0}
    shared = {"pid_30_luid_0x0_0x1_phys_0": 5.0}
    g = m.gpu_section(engine, dedicated, shared, {10: "game.exe", 20: "player.exe"})
    assert g["available"] is True and g["engines"] == {"3D": 45.0, "Copy": 5.0, "VideoDecode": 10.0}, g
    assert g["dedicated"] == 1010 and g["shared"] == 5, g
    assert [e["pid"] for e in g["by_util"]] == [10, 50, 20, 30], g["by_util"]
    assert g["by_util"][0] == {"pid": 10, "name": "game.exe", "util": 30.0,
                               "engines": {"3D": 30.0, "Copy": 5.0}, "dedicated": 10, "shared": 0}, g
    assert g["by_util"][3]["name"] is None, g
    assert [e["pid"] for e in g["by_dedicated"]] == [20, 10, 50, 30], g["by_dedicated"]
    many = {f"pid_{p}_luid_0x0_0x1_phys_0_eng_0_engtype_3D": float(p) for p in range(1, 16)}
    g = m.gpu_section(many, {}, {}, {})
    assert [e["pid"] for e in g["by_util"]] == list(range(15, 5, -1)), g["by_util"]
elif check == "top-fixture":
    table = [{"pid": 1, "ppid": 0, "name": "a", "cmdline": "tool --token x", "ws": 100,
              "private_ws": None, "commit": 50, "start": "s"},
             {"pid": 2, "ppid": 1, "name": "b", "cmdline": None, "ws": 300, "private_ws": 80,
              "commit": None, "start": None},
             {"pid": 3, "ppid": 1, "name": "c", "cmdline": "c", "ws": 90, "private_ws": 90,
              "commit": 500, "start": None},
             {"pid": 4, "ppid": 1, "name": "d", "cmdline": None, "ws": None, "private_ws": None,
              "commit": None, "start": None}]
    p = m.top_processes(table)
    assert p["available"] is True and p["count"] == 4, p
    assert [r["pid"] for r in p["by_ws"]] == [1, 3, 2], p["by_ws"]
    assert [r["pid"] for r in p["by_commit"]] == [3, 1], p["by_commit"]
    assert all("cmdline" not in r for r in p["by_ws"] + p["by_commit"]), p
    assert [r["pid"] for r in m.top_processes(table, n=2)["by_ws"]] == [1, 3]
elif check == "append-writer":   # <file> <tag> <n>: one of the concurrent writers below
    import json
    for i in range(int(expected[2])):
        m.append_line(expected[0], json.dumps({"w": expected[1], "i": i, "pad": "x" * 9000}))
elif check == "append-concurrent":
    # Four processes append 9 KB lines to one file at once: every line arrives whole, none lost.
    import json, subprocess
    f, n = os.path.join(expected[0], "concurrent.jsonl"), 300
    if os.path.exists(f):
        os.remove(f)
    procs = [subprocess.Popen([sys.executable, "-I", os.path.abspath(__file__), path, "append-writer",
                               f, str(w), str(n)], stdout=subprocess.DEVNULL) for w in range(4)]
    assert all(p.wait() == 0 for p in procs)
    got = {}
    for line in open(f, encoding="utf-8").read().splitlines():
        rec = json.loads(line)
        got.setdefault(rec["w"], set()).add(rec["i"])
    assert {w: len(v) for w, v in got.items()} == {str(w): n for w in range(4)}, {w: len(v) for w, v in got.items()}
elif check == "short-write":
    # POSIX: a write(2) that stores fewer bytes than the line (disk full) is an error, not exit 0.
    if sys.platform != "win32":
        m.os.write = lambda fd, data: 5
        try:
            m.append_line(os.path.join(expected[0], "short.jsonl"), "x" * 100)
        except OSError as e:
            assert "short write: 5 of 101" in str(e), e
        else:
            raise AssertionError("a short write passed")
elif check == "surrogate":
    # A process name with an unpaired surrogate (Windows allows it in file names) is still written.
    import io, json
    from datetime import datetime, timezone
    name = "a" + chr(0xDC80) + "b"
    t = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    m.take_sample = lambda **k: {"t": t, "os": "test", "interval_s": 0, "processes": {"available": True,
                                 "count": 1, "by_ws": [{"name": name}], "by_commit": []}}
    real, sys.stdout = sys.stdout, io.StringIO()
    try:
        rc = m.main(["lipok_hub.py", "sample", "--json"])
    finally:
        out, sys.stdout = sys.stdout.getvalue(), real
    assert rc == 0, out
    f = os.path.join(os.environ["LIPOK_HOME"], "hub", "samples", t[:10] + ".jsonl")
    last = open(f, encoding="utf-8").read().splitlines()[-1]
    assert json.loads(last)["processes"]["by_ws"][0]["name"] == name, last
elif check == "gpu-missing":
    # A missing GPU counter set is a clean skip with a reason, and the rest of the sample stays.
    m.GPU_ENGINE = r"\No Such GPU Set(*)\Utilization Percentage"
    m.GPU_DEDICATED = r"\No Such GPU Memory(*)\Dedicated Usage"
    m.GPU_SHARED = r"\No Such GPU Memory(*)\Shared Usage"
    rec = m.take_sample(gpu=True, interval=0.1)
    g = rec["gpu"]
    assert g["available"] is False and isinstance(g["reason"], str), g
    if sys.platform == "win32":
        assert "not present" in g["reason"], g
        assert rec["cpu"]["available"] and rec["commit"]["available"], rec
    else:
        assert "Windows" in g["reason"], g
else:
    raise SystemExit("unknown check " + check)
print("OK " + check)
PYEOF

t compile 0 "" -- python -I -m py_compile "$PY"
t import 0 "OK import" -- python -I "$T/probe.py" "$PY" import
t top-imports 0 "OK top-imports" -- python -I "$T/probe.py" "$PY" top-imports
t table 0 "OK table" -- python -I "$T/probe.py" "$PY" table $CMDS
t probe-unknown 1 "unknown check nothing" -- python -I "$T/probe.py" "$PY" nothing

# hub sample, live on the running OS, into the temp LIPOK_HOME. s <name> <expected exit> cmd...
# keeps the output in $T/<name>.out for the probe check that follows.
s() {
  local name="$1" ex="$2"; shift 2
  "$@" > "$T/$name.out" 2>&1; rc=$?
  if [ "$rc" = "$ex" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $name: rc=$rc out=$(cat "$T/$name.out")"; fi
}
P=(python -I "$T/probe.py" "$PY")
s sample 0 "${H[@]}" sample
t sample-out 0 "OK plain" -- "${P[@]}" plain "$T/sample.out"
first=$(ls "$LIPOK_HOME/hub/samples" | head -1)
cp "$LIPOK_HOME/hub/samples/$first" "$T/$first" 2>/dev/null   # the file before the next run
s sample-json 0 "${H[@]}" sample --json
t sample-json-out 0 "OK json" -- "${P[@]}" json "$T/sample-json.out" "$T/$first"
s sample-processes 0 "${H[@]}" sample --processes --json
t sample-processes-out 0 "OK processes" -- "${P[@]}" processes "$T/sample-processes.out"
s sample-gpu 0 "${H[@]}" sample --gpu --json
t sample-gpu-out 0 "OK gpu" -- "${P[@]}" gpu "$T/sample-gpu.out"
# The file is named for the UTC date whatever the local zone: one of +14 and -12 is another day.
s sample-tz-east 0 env TZ=XXX-14 "${H[@]}" sample --json
t sample-tz-east-out 0 "OK utc" -- env TZ=XXX-14 "${P[@]}" utc "$T/sample-tz-east.out" -50400
s sample-tz-west 0 env TZ=XXX+12 "${H[@]}" sample --json
t sample-tz-west-out 0 "OK utc" -- env TZ=XXX+12 "${P[@]}" utc "$T/sample-tz-west.out" 43200
U="USAGE hub sample [--processes] [--gpu] [--json]: unknown argument"
t sample-bad-flag 2 "$U --frob" -- "${H[@]}" sample --frob
t sample-positional 2 "$U now" -- "${H[@]}" sample now
t sample-stub-args 2 "$U --repo" -- "${H[@]}" sample --repo o/r --json
printf 'a file, not a folder\n' > "$T/afile"
s sample-unwritable 1 env LIPOK_HOME="$T/afile" "${H[@]}" sample
t sample-unwritable-out 0 "OK unwritable" -- "${P[@]}" unwritable "$T/sample-unwritable.out"
t own-process 0 "OK own-process" -- "${P[@]}" own-process
t linux-fixture 0 "OK linux-fixture" -- "${P[@]}" linux-fixture "$T/fixture"
t gpu-fixture 0 "OK gpu-fixture" -- "${P[@]}" gpu-fixture
t top-fixture 0 "OK top-fixture" -- "${P[@]}" top-fixture
t gpu-missing 0 "OK gpu-missing" -- "${P[@]}" gpu-missing
t append-concurrent 0 "OK append-concurrent" -- "${P[@]}" append-concurrent "$T"
t surrogate 0 "OK surrogate" -- "${P[@]}" surrogate
t short-write 0 "OK short-write" -- "${P[@]}" short-write "$T"
echo "PASS=$PASS FAIL=$FAIL"
