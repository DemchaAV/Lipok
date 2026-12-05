#!/usr/bin/env bash
# Tests for lipok_hub.py: the command table, the stubs of the commands not built yet, `hub sample`,
# `hub mcp` and `hub status --unmanaged/--orphans` (live on the running OS, plus fixtures and a
# fake docker for the parts CI cannot reach), and `hub why <lock>` on lock folders in the temp
# LIPOK_HOME.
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
cp "$(dirname "$PY")/lipok_runner.py" "$T/a b/lipok_runner.py"   # hub why loads it from its own folder
H=(python -I "$T/a b/lipok_hub.py")

# The table of docs/resource-hub/architecture.md, "CLI".
CMDS="run reserve release heartbeat status why sample report mcp reap config-check"
STUBS="run reserve release heartbeat status report reap config-check"   # status: without --orphans/--unmanaged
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
elif check == "launch-fixture":
    # Which command lines are stdio MCP server launches, and their normalised command.
    cases = [
        ('C:\\WINDOWS\\system32\\cmd.exe /d /s /c "C:\\Program^ Files\\nodejs\\npx.cmd ^"-y^" ^"@scope/server-x^" ^"--stdio^""',
         "runner", "npx @scope/server-x --stdio"),
        ('cmd.exe /d /s /c "npx ^"-y^" ^"@scope/server-x^" ^"--stdio^""', "runner", "npx @scope/server-x --stdio"),
        ("/bin/sh -c npx -y @scope/server-x --stdio", "runner", "npx @scope/server-x --stdio"),
        ('bash -lc "exec npx --yes @scope/server-x --stdio"', "runner", "npx @scope/server-x --stdio"),
        ('"C:\\Program Files\\nodejs\\npx.cmd" -y srv', "runner", "npx srv"),
        ("npm exec -y @scope/server-x", "runner", "npm exec @scope/server-x"),
        ("pnpm dlx pkg", "runner", "pnpm dlx pkg"), ("pnpm install", None, None),
        ("uv tool run srv", "runner", "uv tool run srv"), ("uv run app.py", None, None),
        ("pipx run srv", "runner", "pipx run srv"), ("yarn dlx srv", "runner", "yarn dlx srv"),
        ("bun x srv", "runner", "bun x srv"), ("bunx srv", "runner", "bunx srv"), ("uvx srv a", "runner", "uvx srv a"),
        ("docker run --rm -i -v a:/b -e X=1 img:1 --flag", "container", "docker run img:1 --flag"),
        ("docker run -it img", "container", "docker run img"),
        ("docker run --rm -i --volume a:/b --env X=1 img:1 --flag", "container", "docker run img:1 --flag"),
        ("docker run -iv /a:/b img", "container", "docker run img"),
        ("docker run -d -i img", None, None), ("docker run -di img", None, None),
        ("docker run --detach=false -i img", "container", "docker run img"),
        ("podman container run -i img", "container", "podman run img"),
        ("docker run img", None, None), ("docker ps", None, None),
        ("docker run -i -e GITHUB_TOKEN=abc img serve --token xyz", "container", "docker run img serve --token ***"),
        ("node server.js --stdio", "stdio", "node server.js --stdio"),
        ("node server.js --stdio --api-key=abc PASSWORD=x", "stdio", "node server.js --stdio --api-key=*** PASSWORD=***"),
        ("agent --permission-prompt-tool=stdio --allowedTools=mcp__x", None, None),
        ('bash -c "source snap.sh && npx foo"', None, None),
        ("node index.js", None, None), ("", None, None), (None, None, None),
        # A runner that is a script, as Linux shows it.
        ("node /usr/bin/npx -y srv", "runner", "npx srv"),
        ("/opt/node/bin/node --no-warnings /opt/node/lib/npm/bin/npx-cli.js -y srv", "runner", "npx srv"),
        ("python3 /usr/bin/pipx run srv", "runner", "pipx run srv"),
        ("python3.12 server.py", None, None), ("node /usr/bin/npm install", None, None),
        # Docker options the boolean list misses do not eat -i.
        ("docker run --disable-content-trust -i img", "container", "docker run img"),
        ("docker run --some-new-flag -i img", "container", "docker run img"),
        # Headers and URL passwords.
        ("npx srv postgresql://u:hunter2@db/x", "runner", "npx srv postgresql://***@db/x"),
        ('npx remote https://h/x --header "Authorization: Bearer abc123"', "runner", "npx remote https://h/x --header ***"),
        ("npx remote https://h/x -H Authorization: Bearer abc123", "runner", "npx remote https://h/x -H *** *** ***"),
        ("npx remote --header=X-Key:abc", "runner", "npx remote --header=***"),
        ('node s.js --stdio "Authorization: Basic xyz"', "stdio", "node s.js --stdio Authorization: ***"),
        ("node s.js --stdio Bearer xyz", "stdio", "node s.js --stdio Bearer ***"),
        # A header split into words, as Linux shows --header "X-Api-Key: s3cret"; single quotes in sh -c.
        ("npx remote https://h/x --header X-Api-Key: s3cret", "runner", "npx remote https://h/x --header *** ***"),
        ("sh -c npx srv --header 'X-Key: s3cret'", "runner", "npx srv --header ***"),
        ("npx srv --pass x", "runner", "npx srv --pass ***"),
        # podman's own boolean run options do not take the image.
        ("podman run -i --rm --replace img", "container", "podman run img"),
        ("node s.js --stdio Authorization: Bearer xyz --x", "stdio", "node s.js --stdio Authorization: *** *** --x"),
        # A header value of several words goes up to the next option.
        ("npx srv --header X-Api-Key: abc def --flag", "runner", "npx srv --header *** *** *** --flag"),
        ("npx srv -H Cookie: a=1; sid=abc", "runner", "npx srv -H *** *** ***"),
        ("npx remote https://h/x --header=X-Api-Key: s3cret", "runner", "npx remote https://h/x --header=*** ***"),
        ("npx srv -HX-Key:s3cret", "runner", "npx srv -H***"),
        ("npx srv -H X-Key: -s3cret", "runner", "npx srv -H *** ***"),
        ("npx srv --header X: a https://one", "runner", "npx srv --header *** *** https://one"),
        ("npx srv -HX-Key: -s3cret", "runner", "npx srv -H*** ***"),
        ("npx srv --header=X-Key: -s3cret", "runner", "npx srv --header=*** ***"),
        ("node s.js --stdio Bearer -xyz", "stdio", "node s.js --stdio Bearer ***"),
        ("node s.js --stdio Authorization: Bearer -xyz", "stdio", "node s.js --stdio Authorization: *** ***"),
        # A flag that only looks secret (--skip-auth) does not take the next option as its value.
        ("npx srv --skip-auth --token s3cret", "runner", "npx srv --skip-auth --token ***"),
        ("npx srv --no-auth --header X-Api-Key: s3cret", "runner", "npx srv --no-auth --header *** ***"),
        # An apostrophe whose double quotes Linux already dropped does not open a quote in sh -c.
        ("sh -c npx srv --title it's --token abc", "runner", "npx srv --title it's --token ***"),
        # uvx on POSIX execs into `uv tool uvx`: the same server as `uvx`.
        ("/opt/uv/bin/uv tool uvx mcp-server-fetch", "runner", "uvx mcp-server-fetch"),
        ("uv tool uvx --from x y", "runner", "uvx --from x y"),
    ]
    for cmd, kind, command in cases:
        got = m.mcp_launch(cmd)
        if kind is None:
            assert got is None, (cmd, got)
        else:
            assert got and got["kind"] == kind and got["command"] == command, (cmd, got)
    assert m.mcp_launch("docker run --interactive --name srv1 img")["name"] == "srv1"
    assert m.mcp_launch("docker run --name=srv2 -i img")["name"] == "srv2"
    assert m.mcp_launch("docker run -i --rm img:1")["image"] == "img:1"
    assert m.split_cmdline('"C:\\Program Files\\x.exe"  "a b" c') == ["C:\\Program Files\\x.exe", "a b", "c"]
elif check in ("mcp-fixture", "status-fixture", "cli", "match-order"):
    import io, json
    MB = 1 << 20
    def row(pid, ppid, name, cmd=None, ws=None, commit=None, start=None):
        return {"pid": pid, "ppid": ppid, "name": name, "cmdline": cmd, "ws": ws, "private_ws": None,
                "commit": commit, "start": start}
    d = lambda hms: "2026-01-01T" + hms + "Z"
    TABLE = [
        row(1, 0, "init", None, None, None, d("09:00:00")),
        row(10, 1, "agent", "agent --serve", 100, 200, d("10:00:00")),
        row(11, 10, "cmd.exe", 'C:\\WINDOWS\\system32\\cmd.exe /d /s /c "npx ^"-y^" ^"@scope/server-x^" ^"--stdio^""', 1, 2, d("10:00:01")),
        row(12, 11, "node.exe", '"C:\\Program Files\\nodejs\\node.exe" "C:\\npm\\npx-cli.js" "-y" "@scope/server-x" "--stdio"', 10, 20, d("10:00:01")),
        row(13, 12, "cmd.exe", "C:\\WINDOWS\\system32\\cmd.exe /d /s /c server-x --stdio", None, None, d("10:00:02")),
        row(14, 13, "node.exe", '"node" "C:\\cache\\server-x\\index.js" --stdio', 30, 40, d("10:00:02")),
        row(15, 10, "docker.exe", "docker run --rm -i -v C:/data:/app/data -e API_TOKEN=s3cret img:1", 5, 6, d("10:00:05")),
        row(20, 1, "Agent Two.exe", "agent2", None, None, d("10:10:00")),
        row(21, 20, "node", "node /usr/bin/npx @scope/server-x --stdio", 7, 8, d("10:10:01")),
        row(22, 20, "docker", "docker run -i --rm img:1", 3, 4, d("10:10:02")),
        row(23, 20, "sh", "sh -c exec uvx tool-y --api-key abc", 1, 1, d("10:10:03")),
        row(24, 23, "uvx", "uvx tool-y --api-key abc", 2, 2, d("10:10:03")),
        row(30, 1, "bash", "bash", 4, 4, d("09:30:00")),
        row(31, 30, "npx", "npx some-dev-server", 1, 1, d("09:30:10")),
        row(32, 30, "docker", "docker run -i --name named-one img:2", 1, 1, d("09:31:00")),
        row(40, 99, "npx", "npx lost-server", 1, 1, d("10:00:00")),
        row(52, 1, "agent", "agent", 1, 1, d("11:00:00")),
        row(51, 52, "npx", "npx reused-parent", 1, 1, d("10:30:00")),   # its "parent" started later
        row(60, 1, "agent3", "agent3", 9, 9, d("10:20:00")),
        row(61, 60, "docker", "docker run -i img:1", 2, 2, d("10:20:00")),
        row(70, 1, "agent", "agent --permission-prompt-tool=stdio --allowedTools=mcp__x", 1, 1, d("10:00:00")),
        row(80, 1, None, None, None, None, None),
        # An agent that was itself started through a runner from a terminal keeps its servers;
        # its two copies of one server are not duplicates (one session).
        row(200, 1, "bash", "bash", 1, 1, d("10:30:00")),
        row(201, 200, "npx", "npx some-agent", 1, 1, d("10:30:01")),
        row(202, 201, "node", "node /opt/some-agent/cli.js", 1, 1, d("10:30:02")),
        row(203, 202, "npx", "npx srv-z", 1, 1, d("10:30:03")),
        row(204, 202, "npx", "npx srv-z", 1, 1, d("10:30:04")),
        # Native Linux docker: a container's own processes sit under its shim and launch nothing.
        row(300, 1, "containerd-shim-runc-v2", "containerd-shim-runc-v2 -namespace moby", 1, 1, d("10:40:00")),
        row(301, 300, "node", "node /usr/local/bin/npx -y @scope/in-container --stdio", 1, 1, d("10:40:01")),
    ]
    def cont(cid, name, image, created, stdin=True):
        return {"Id": cid, "Name": "/" + name, "Created": created,
                "Config": {"Image": image, "AttachStdin": stdin, "OpenStdin": stdin, "Tty": not stdin,
                           "Labels": None}}
    CONTAINERS = [cont("c1" * 32, "one", "img:1", d("10:00:06.123456789")),
                  cont("c2" * 32, "two", "img:1", d("10:10:03.5")),
                  cont("c3" * 32, "three", "img:1", d("10:20:01")),
                  cont("c4" * 32, "old", "img:1", d("09:50:00")),
                  cont("c5" * 32, "named-one", "img:2", d("09:31:01")),
                  cont("c6" * 32, "compose-db", "img:3", d("08:00:00"), stdin=False)]
    def parsed():   # docker_containers()' form of CONTAINERS
        return [{"id": c["Id"], "name": c["Name"][1:], "image": c["Config"]["Image"], "created": c["Created"],
                 "stdin": c["Config"]["AttachStdin"]} for c in CONTAINERS]
    def check_mcp(rec):
        s = {x["pid"]: x for x in rec["sessions"]}
        assert sorted(s) == [10, 20, 60, 202], sorted(s)
        assert [v["pid"] for v in s[202]["servers"]] == [203, 204], s[202]
        assert s[10]["name"] == "agent" and s[10]["ws"] == 100 and s[10]["commit"] == 200, s[10]
        assert s[20]["ws"] is None and s[20]["commit"] is None, s[20]
        v = {x["pid"]: x for x in s[10]["servers"]}
        assert sorted(v) == [11, 15], v
        assert v[11] == {"pid": 11, "kind": "runner", "command": "npx @scope/server-x --stdio", "start": d("10:00:01"),
                         "processes": 4, "ws": 41, "commit": 62, "container": None}, v[11]
        assert v[15]["kind"] == "container" and v[15]["command"] == "docker run img:1", v[15]
        assert v[15]["container"] == {"id": "c1" * 32, "name": "one", "image": "img:1"}, v[15]
        v = {x["pid"]: x for x in s[20]["servers"]}
        assert sorted(v) == [21, 22, 23], v
        assert v[22]["container"]["name"] == "two" and v[23]["command"] == "uvx tool-y --api-key ***", v
        assert v[23]["processes"] == 2 and v[23]["ws"] == 3, v[23]
        assert [x["container"]["name"] for x in s[60]["servers"]] == ["three"], s[60]
        dup = {x["command"]: x for x in rec["duplicates"]}
        assert sorted(dup) == ["docker run img:1", "npx @scope/server-x --stdio"], dup
        assert dup["npx @scope/server-x --stdio"] == {"command": "npx @scope/server-x --stdio", "count": 2,
            "sessions": [10, 20], "servers": [11, 21], "ws": 48, "commit": 70}, dup
        assert dup["docker run img:1"]["count"] == 3 and dup["docker run img:1"]["sessions"] == [10, 20, 60], dup
        assert [x["count"] for x in rec["duplicates"]] == [3, 2], rec["duplicates"]   # most copies first
        assert rec["docker"] == {"available": True}, rec["docker"]
        assert [o["name"] for o in rec["orphans"]] == ["old"], rec["orphans"]
        assert set(rec["orphans"][0]) == {"id", "name", "image", "created"}, rec["orphans"]
    def run_main(*args):
        real, sys.stdout = sys.stdout, io.StringIO()
        try:
            rc = m.main(["lipok_hub.py", *args])
        finally:
            out, sys.stdout = sys.stdout.getvalue(), real
        return rc, out
    if check == "mcp-fixture":
        check_mcp(m.mcp_report(TABLE, parsed()))
        rec = m.mcp_report(TABLE, None, "docker: not available (not on PATH)")
        assert rec["orphans"] is None and rec["docker"] == {"available": False, "reason": "docker: not available (not on PATH)"}, rec
        assert all(v["container"] is None for x in rec["sessions"] for v in x["servers"]), rec
        assert len(rec["sessions"]) == 4, rec
        # PID reuse: 51's ppid is a process that started after it, so 52 is not its parent.
        t = m.Tree(TABLE)
        assert t.parent(t.rows[51]) is None and t.parent(t.rows[12])["pid"] == 11
        assert [a["pid"] for a in t.ancestors(t.rows[14])] == [13, 12, 11, 10, 1]
        # A parent of unknown start (another account) is not trusted for a child of known start.
        u = m.Tree([row(90, 1, "svc", start=None), row(91, 90, "x", start=d("10:00:00")),
                    row(92, 90, "y", start=None)])
        assert u.parent(u.rows[91]) is None and u.parent(u.rows[92])["pid"] == 90
        cyc = m.Tree([row(5, 6, "a"), row(6, 5, "b")])   # a parent loop ends, never hangs
        assert len(cyc.ancestors(cyc.rows[5])) == 1 and len(cyc.subtree(cyc.rows[5])) == 2
        assert m.Tree([row(7, 7, "self")]).parent(row(7, 7, "self")) is None
    elif check == "match-order":
        # A container is the newest client's that started before it (skew allowed), newest first.
        cl = lambda pid, start, image="img", name=None: (row(pid, 1, "docker", start=start),
                                                         {"image": image, "name": name})
        c = lambda cid, created, image="img", stdin=True: {"id": cid, "name": cid, "image": image,
                                                           "created": created, "stdin": stdin}
        got = m.match_containers([cl(2, d("10:05:00"))], [c("A", d("10:00:01")), c("B", d("10:05:01"))])
        assert got == {"B": 2}, got   # A's client is gone: A is not taken by B's client
        got = m.match_containers([cl(2, d("10:00:20"))], [c("A", d("10:00:01")), c("B", d("10:00:21"))])
        assert got == {"B": 2}, got   # also when B's client started within A's skew: newest first
        got = m.match_containers([cl(2, d("10:00:00")), cl(3, d("10:00:10"))], [c("B", d("10:00:11"))])
        assert got == {"B": 3}, got   # the newest client that started before it
        got = m.match_containers([cl(2, d("10:05:20"))], [c("B", d("10:05:00"))])
        assert got == {"B": 2}, got   # 20 s of clock skew
        got = m.match_containers([cl(2, d("10:05:40"))], [c("B", d("10:05:00"))])
        assert got == {}, got         # 40 s: another client
        got = m.match_containers([cl(2, d("10:00:00"), image="other")], [c("B", d("10:00:01"))])
        assert got == {}, got
        got = m.match_containers([cl(2, None)], [c("B", d("10:00:01"))])
        assert got == {}, got         # no start: no time match
        got = m.match_containers([cl(2, None, name="B")], [c("B", d("10:00:01"), stdin=False)])
        assert got == {"B": 2}, got   # --name matches whatever the times
        got = m.match_containers([cl(2, d("10:00:00")), cl(3, d("10:00:00"))], [c("B", d("10:00:01"), stdin=False)])
        assert got == {}, got         # not a stdin container: never matched by time
    elif check == "status-fixture":
        S = [row(1, 0, "init", None, None, None, d("09:00:00")),
             row(100, 1, "java.exe", '"C:\\jdk\\bin\\java.exe" -Xmx2g -cp gradle.jar org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.10', 600 * MB, 900 * MB, d("10:00:00")),
             row(101, 1, "java", "java -cp k.jar org.jetbrains.kotlin.daemon.KotlinCompileDaemon --daemon-runFilesPath /tmp", 1, 1, d("10:00:00")),
             row(102, 1, "java", "java -Dkotlin.daemon.enabled=true -jar app.jar", 1, 1, d("10:00:00")),
             row(103, 1, "node", "node /x/tsc.js --watch", 1, 1, d("10:00:00")),
             row(104, 1, "node.exe", "node npm-cli.js run watch", 1, 1, d("10:00:00")),
             row(105, 1, "python3", "python3 tool.py --watch", 1, 1, d("10:00:00")),
             row(106, 1, "gpg-agent", "gpg-agent --daemon", 1, 1, d("10:00:00")),
             row(107, 1, "emulator.exe", None, None, None, None),
             row(108, 107, "qemu-system-x86_64-headless.exe", None, 2, 3, None),
             row(109, 1, "node", "node --daemon srv.js", 1, 1, d("10:00:00")),
             row(110, 1, "big", None, None, 1024 * MB, d("10:00:00")),
             row(111, 1, "mid", None, 511 * MB, 1023 * MB, d("10:00:00")),
             row(112, 1, None, None, None, None, None),
             row(113, 100, "reused", None, 1, 1, d("09:59:00")),
             row(114, 100, "ws-exact", None, 512 * MB, None, d("10:01:00")),
             row(120, 1, "docker", "docker run -i img:1", 1, 1, d("10:00:00"))]
        C = [{"id": "s1", "name": "srv", "image": "img:1", "created": d("10:00:01"), "stdin": True},
             {"id": "s2", "name": "db", "image": "db:1", "created": d("08:00:00"), "stdin": False}]
        rec = m.status_report(S, C, unmanaged=True, orphans=True)
        assert rec["ledger"] is False and rec["note"] == "no hub ledger yet: every process counts as unmanaged", rec
        u = rec["unmanaged"]
        assert u["ws_min"] == 512 * MB and u["commit_min"] == 1024 * MB, u
        assert [p["pid"] for p in u["processes"]] == [110, 100, 114], u["processes"]
        p114 = u["processes"][2]
        assert p114["parents"] == [{"pid": 100, "name": "java.exe"}, {"pid": 1, "name": "init"}], p114
        assert set(p114) == {"pid", "ppid", "name", "ws", "commit", "start", "parents"}, p114
        o = rec["orphans"]
        kinds = {p["pid"]: (p["kind"], p["marker"]) for p in o["processes"]}
        assert kinds == {100: ("daemon", "org.gradle.launcher.daemon.bootstrap.GradleDaemon"),
                         101: ("daemon", "org.jetbrains.kotlin.daemon.KotlinCompileDaemon"),
                         103: ("watcher", "--watch"), 104: ("watcher", "watch"),
                         107: ("emulator", "emulator"), 108: ("emulator", "qemu-system-x86_64-headless"),
                         109: ("daemon", "--daemon")}, kinds
        assert o["containers"] == [{"id": "s1", "name": "srv", "image": "img:1", "created": d("10:00:01"), "mcp_client": 120},
                                   {"id": "s2", "name": "db", "image": "db:1", "created": d("08:00:00"), "mcp_client": None}], o
        assert m.status_report(S, None, "docker: not available (x)", orphans=True)["orphans"]["containers"] is None
        rec = m.status_report(S, None, unmanaged=True, ws_min=1, commit_min=1 << 40)
        assert "orphans" not in rec and 112 not in [p["pid"] for p in rec["unmanaged"]["processes"]], rec
        assert [p["pid"] for p in m.status_report(S, None, unmanaged=True, ws_min=1 << 40, commit_min=1024 * MB)["unmanaged"]["processes"]] == [110]
        assert "unmanaged" not in m.status_report(S, C, orphans=True)
    else:   # cli: the commands with this table and a fake docker on PATH (only ps and inspect allowed)
        fb = os.path.join(expected[0], "fakebin")
        nob = os.path.join(expected[0], "nodocker")
        os.makedirs(fb, exist_ok=True)
        os.makedirs(nob, exist_ok=True)
        fake = os.path.join(fb, "fake_docker.py")
        open(os.path.join(fb, "containers.json"), "w").write(json.dumps(CONTAINERS))
        open(fake, "w").write(
            "import json, os, sys\n"
            "d = os.path.dirname(os.path.abspath(__file__))\n"
            "mode = os.environ.get('FAKE_DOCKER_MODE', 'ok')\n"
            "open(os.path.join(d, 'calls.log'), 'a').write(json.dumps(sys.argv[1:]) + '\\n')\n"
            "data = json.load(open(os.path.join(d, 'containers.json')))\n"
            "if sys.argv[1:] == ['ps', '-q', '--no-trunc']:\n"
            "    if mode == 'fail':\n"
            "        sys.stderr.write('Cannot connect to the Docker daemon\\n'); sys.exit(1)\n"
            "    if mode != 'empty':\n"
            "        print('\\n'.join(c['Id'] for c in data))\n"
            "    sys.exit(0)\n"
            "if sys.argv[1:2] == ['inspect']:\n"
            "    if mode == 'garbage':\n"
            "        print('not json'); sys.stderr.write('boom\\n'); sys.exit(1)\n"
            "    found = [c for c in data if c['Id'] in sys.argv[2:] and not (mode == 'vanish' and c is data[0])]\n"
            "    print(json.dumps(found))\n"
            "    if len(found) < len(sys.argv) - 2:\n"
            "        sys.stderr.write('Error: No such object\\n'); sys.exit(1)\n"
            "    sys.exit(0)\n"
            "sys.exit(9)\n")
        if sys.platform == "win32":
            open(os.path.join(fb, "docker.bat"), "w").write('@"%s" -I "%s" %%*\n' % (sys.executable, fake))
        else:
            sh = os.path.join(fb, "docker")
            open(sh, "w").write('#!/bin/sh\nexec "%s" -I "%s" "$@"\n' % (sys.executable, fake))
            os.chmod(sh, 0o755)
        log = os.path.join(fb, "calls.log")
        def calls():
            got = [json.loads(l) for l in open(log).read().splitlines()] if os.path.exists(log) else []
            if os.path.exists(log):
                os.remove(log)
            return got
        m.process_table = lambda: [dict(r) for r in TABLE]
        ids = [c["Id"] for c in CONTAINERS]
        os.environ["PATH"] = fb
        calls()
        rc, out = run_main("mcp", "--json")
        assert rc == 0, out
        check_mcp(json.loads(out.splitlines()[-1]))
        assert calls() == [["ps", "-q", "--no-trunc"], ["inspect"] + ids], "docker called beyond ps/inspect"
        rc, out = run_main("mcp")
        assert rc == 0 and out.splitlines()[-1] == "MCP sessions=4 servers=8 duplicates=2 orphans=1", out
        assert any(l.startswith("orphan container " + "c4" * 6 + " old img:1") for l in out.splitlines()), out
        assert "s3cret" not in out and "abc" not in out, out   # no secret reaches the output
        calls()
        os.environ["FAKE_DOCKER_MODE"] = "vanish"   # a container ends between ps and inspect
        rec = json.loads(run_main("mcp", "--json")[1].splitlines()[-1])
        assert rec["docker"]["available"] and [o["name"] for o in rec["orphans"]] == ["old"], rec
        assert all(v["pid"] != 15 or v["container"] is None for s in rec["sessions"] for v in s["servers"]), rec
        os.environ["FAKE_DOCKER_MODE"] = "empty"
        rec = json.loads(run_main("mcp", "--json")[1].splitlines()[-1])
        assert rec["orphans"] == [] and rec["docker"] == {"available": True}, rec
        assert calls()[-1] == ["ps", "-q", "--no-trunc"], "inspect called with no ids"
        for mode, why in (("fail", "docker: not available (docker ps: Cannot connect to the Docker daemon)"),
                          ("garbage", "docker: not available (docker inspect: boom)")):
            os.environ["FAKE_DOCKER_MODE"] = mode
            rc, out = run_main("mcp", "--json")
            rec = json.loads(out.splitlines()[-1])
            assert rc == 0 and rec["orphans"] is None and rec["docker"] == {"available": False, "reason": why}, rec
            assert len(rec["sessions"]) == 4, rec
            rc, out = run_main("mcp")
            assert rc == 0 and out.splitlines()[-2:] == [why, "MCP sessions=4 servers=8 duplicates=2 orphans=?"], out
        os.environ["FAKE_DOCKER_MODE"] = "ok"
        calls()
        os.environ["PATH"] = nob   # docker not on PATH
        rc, out = run_main("mcp")
        assert rc == 0 and out.splitlines()[-2:] == ["docker: not available (not on PATH)",
                                                     "MCP sessions=4 servers=8 duplicates=2 orphans=?"], out
        rc, out = run_main("status", "--orphans")
        assert rc == 0 and out.splitlines()[-2:] == ["docker: not available (not on PATH)",
                                                     "STATUS processes=0 containers=?"], out
        assert out.splitlines()[0] == "no hub ledger yet: every process counts as unmanaged", out
        os.environ["PATH"] = fb
        rc, out = run_main("status", "--orphans", "--json")
        rec = json.loads(out.splitlines()[-1])
        assert rc == 0 and len(rec["orphans"]["containers"]) == 6 and "unmanaged" not in rec, rec
        owners = {c["name"]: c["mcp_client"] for c in rec["orphans"]["containers"]}
        assert owners == {"one": 15, "two": 22, "three": 61, "old": None, "named-one": 32, "compose-db": None}, owners
        assert calls() == [["ps", "-q", "--no-trunc"], ["inspect"] + ids]
        rc, out = run_main("status", "--unmanaged", "--ws-mb", "0", "--commit-mb=0")
        assert rc == 0 and out.splitlines()[-1] == "STATUS unmanaged=25", out   # 0 MB: every row with a number
        assert out.splitlines()[0] == "no hub ledger yet: every process counts as unmanaged", out
        assert calls() == [], "--unmanaged alone reads docker"
        rc, out = run_main("status", "--unmanaged", "--orphans")
        assert rc == 0 and out.splitlines()[-1] == "STATUS unmanaged=0 processes=0 containers=6", out
        rc, out = run_main("status", "--unmanaged", "--ws-mb", "²")   # a digit to isdigit(), not to int()
        assert rc == 2 and out.splitlines()[-1].endswith("needs a whole number of MB, not ²"), out
        def broken():
            raise RuntimeError("no process table on testos")
        m.process_table = broken
        for args in (("mcp",), ("status", "--orphans")):
            rc, out = run_main(*args)
            assert rc == 1 and out.splitlines()[-1] == "ERROR cannot read the process table: RuntimeError: no process table on testos", out
elif check in ("mcp-live", "status-live"):
    # The commands on the running OS: only the shape (any docker state), and nothing written.
    import json
    rec = json.loads(open(expected[0], encoding="utf-8").read().splitlines()[-1])
    plain = open(expected[1], encoding="utf-8").read().splitlines()
    hub = os.path.join(os.environ["LIPOK_HOME"], "hub")
    assert set(os.listdir(hub)) <= {"samples"} if os.path.isdir(hub) else True, os.listdir(hub)
    assert isinstance(rec["docker"]["available"] if check == "mcp-live" else rec["orphans"]["docker"]["available"], bool), rec
    import re
    if check == "mcp-live":
        assert set(rec) == {"t", "sessions", "duplicates", "docker", "orphans"}, sorted(rec)
        for s in rec["sessions"]:
            assert set(s) == {"pid", "name", "start", "ws", "commit", "servers"} and s["servers"], s
            for v in s["servers"]:
                assert v["kind"] in ("runner", "container", "stdio") and v["processes"] >= 1, v
        assert (rec["orphans"] is None) == (not rec["docker"]["available"]), rec
        assert re.fullmatch(r"MCP sessions=\d+ servers=\d+ duplicates=\d+ orphans=(\d+|\?)", plain[-1]), plain[-1]
    else:
        assert rec["ledger"] is False and set(rec) == {"t", "ledger", "note", "unmanaged", "orphans"}, sorted(rec)
        for p in rec["unmanaged"]["processes"]:
            assert (p["ws"] or 0) >= rec["unmanaged"]["ws_min"] or (p["commit"] or 0) >= rec["unmanaged"]["commit_min"], p
        assert plain[0] == "no hub ledger yet: every process counts as unmanaged", plain[:2]
        assert re.fullmatch(r"STATUS unmanaged=\d+ processes=\d+ containers=(\d+|\?)", plain[-1]), plain[-1]
elif check == "why-fixture":
    # <dir>: lock folders as lipok.py writes them, with a live pid (this test's own child) and
    # dead ones; hub why must agree with lipok.py's own owner_state and live_tickets, and leave
    # every byte of the locks folder as it was.
    import json, pathlib, shutil, subprocess
    home = os.path.abspath(expected[0])
    os.environ["LIPOK_HOME"] = home
    spec = importlib.util.spec_from_file_location("lipok", os.path.join(os.path.dirname(path), "lipok.py"))
    L = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(L)   # test-only: the hub itself never imports lipok.py
    R = m._runner()
    assert m.LOCK_NAME.pattern == L.RES_RE and m.TICKET_QUIET_S == L.TICKET_QUIET_S, "constants drifted"
    assert m.UNKNOWN_START == L.UNKNOWN_START and m.pid_space() == L.pid_space(), m.pid_space()
    sleep = [sys.executable, "-c", "import time; time.sleep(60)"]
    live = subprocess.Popen(sleep)
    gone = subprocess.Popen(sleep)
    gone_start = R.process_start(gone.pid)
    gone.kill(); gone.wait()
    try:
        live_start = R.process_start(live.pid)
        assert live_start is not None and gone_start is not None
        sp = m.pid_space()
        locks = os.path.join(home, "locks")
        def lock(name, holder=None, meta=None):
            d = os.path.join(locks, name)
            os.makedirs(d)
            bom = "\ufeff" if name.startswith("bom") else ""   # written by hand in PowerShell
            if meta is not None:
                with open(os.path.join(d, "meta.json"), "w", encoding="utf-8") as f:
                    f.write(bom + (meta if isinstance(meta, str) else json.dumps(meta)))
            if holder is not None:
                with open(os.path.join(d, "holder"), "w", encoding="utf-8") as f:
                    f.write(bom + holder + "\n")
        H = "o/r:t1/L1/K1/x since 2026-01-01T10:00:00Z"
        own = lambda pid, start, **k: dict({"holder": "o/r:t1/L1/K1/x", "pid": pid, "pid_start": start,
                                            "pid_space": sp, "since": "2026-01-01T09:59:59Z"}, **k)
        # (lock, holder, meta, expected owner state)
        cases = [
            ("live", H, own(live.pid, live_start), "alive"),
            ("dead", H, own(gone.pid, gone_start), "dead"),
            ("reused", H, own(live.pid, live_start + 1), "dead"),          # same pid, another start
            ("child-alive", H, own(gone.pid, gone_start, child_pid=live.pid, child_start=live_start), "alive"),
            ("child-dead", H, own(gone.pid, gone_start, child_pid=gone.pid, child_start=gone_start), "dead"),
            ("child-unknown", H, own(gone.pid, gone_start, child_pid=live.pid, child_start=None), "unknown"),
            ("other-space", H, dict(own(gone.pid, gone_start), pid_space="nt elsewhere"), "unknown"),
            ("no-start", H, own(live.pid, -1), "unknown"),
            ("bad-pid", H, own("12", 5), "unknown"),
            ("broken-meta", H, "{not json", "unknown"),
            ("null-meta", H, "null", "unknown"),     # a meta.json, but not a record
            ("acquired", H, None, "none"),
            ("no-holder", None, own(live.pid, live_start), "alive"),
            ("bom", H, own(live.pid, live_start), "alive"),
            ("no-pid", H, {"holder": "o/r:t1/L1/K1/x", "pid_space": sp}, "none"),   # lock show: holder only
            # a process of another account (Windows' System, pid 4; pid 1 elsewhere), start
            # mismatched: what this host may read of it varies (an elevated CI runner opens
            # pid 4, a plain user may not), so only the agreement with lipok.py is asserted;
            # the may-not-open branch itself is pinned with injected answers below.
            ("system", H, own(4 if os.name == "nt" else 1, 12345), None),
        ]
        for name, holder, meta, _ in cases:
            lock(name, holder, meta)
        q = os.path.join(locks, ".queue", "live")
        os.makedirs(q)
        old = __import__("time").time() - 10000
        tick = lambda pid, start, **k: json.dumps(dict({"holder": "o/r:t1/L2/K1/w", "pid": pid,
                                                        "pid_start": start, "pid_space": sp,
                                                        "since": "2026-01-01T10:05:00Z", "poll": 10}, **k))
        tickets = [  # (name, body, mtime or None, expected stale)
            ("00000000000000000001-1", tick(live.pid, live_start), old, False),   # alive, however quiet
            ("00000000000000000002-2", tick(gone.pid, gone_start), None, True),   # owner dead
            ("00000000000000000003-3", tick(gone.pid, gone_start, pid_space="nt elsewhere"), old, True),
            ("00000000000000000004-4", tick(gone.pid, gone_start, pid_space="nt elsewhere"), None, False),
            ("00000000000000000005-5", "{half", old, True),                       # unreadable a minute
            ("00000000000000000006-6", "{half", None, False),
            # quiet past TICKET_QUIET_S but not past it plus ten polls of 10 s: kept
            ("00000000000000000008-8", tick(gone.pid, gone_start, pid_space="nt elsewhere"), old + 10000 - 350, False),
            ("00000000000000000009-9", "﻿" + tick(live.pid, live_start), None, False),   # a BOM
        ]
        for n, body, mt, _ in tickets:
            with open(os.path.join(q, n), "w", encoding="utf-8") as f:
                f.write(body)
            if mt:
                os.utime(os.path.join(q, n), (mt, mt))
        with open(os.path.join(q, "00000000000000000007-7.tmp"), "w") as f:
            f.write("{}")
        def snap():
            out = {}
            for root, _, files in os.walk(locks):
                for f in files:
                    p = os.path.join(root, f)
                    out[os.path.relpath(p, locks)] = (open(p, "rb").read(), os.stat(p).st_mtime_ns)
            return out
        before = snap()
        hub = [sys.executable, "-I", path, "why"]
        run = lambda *a: subprocess.run(hub + list(a), capture_output=True, text=True, env=os.environ)
        for name, holder, meta, want in cases:
            ours = m.why_lock(pathlib.Path(locks), name)[0]
            theirs = L.read_meta(pathlib.Path(locks, name))
            if want == "none":
                assert ours["owner"]["state"] == "none", ours
                assert L.show_lock(pathlib.Path(locks), name) == name + ": " + H, L.show_lock(pathlib.Path(locks), name)
            else:
                if want is not None:
                    assert ours["owner"]["state"] == want, (name, ours)
                if name not in ("broken-meta", "null-meta"):
                    assert ours["owner"]["state"] == L.owner_state(theirs), (name, ours, L.owner_state(theirs))
            r = run(name)
            word = {"alive": "alive", "dead": "STALE", "unknown": "unknown", "none": "none"}[ours["owner"]["state"]]
            assert r.returncode == 0, (name, r.stdout, r.stderr)
            lines = r.stdout.splitlines()
            assert lines[-1].startswith("WHY %s owner=%s queued=" % (name, word)), (name, lines)
            if word == "STALE":
                assert any("STALE (owner dead)" in l for l in lines), lines
            if name == "acquired":
                assert not ours["owner"]["meta"] and L.acquired_holder(pathlib.Path(locks, name)) is not None
                assert "owner    no owner pid (lock acquire): only the Manager or the user breaks it" in lines, lines
            if name == "no-pid":
                assert "owner    no owner pid (meta.json names no pid): only the Manager or the user breaks it" in lines, lines
            if name == "bom":
                assert ours["holder"] == "o/r:t1/L1/K1/x" and "holder   o/r:t1/L1/K1/x" in lines, (ours, lines)
            if name == "no-holder":
                assert "holder   ? (no holder file)" in lines and "since    2026-01-01T09:59:59Z" in lines[2], lines
        # process_start's None: dead only when the pid is not in the process list. Each row pairs
        # the runner's answer and the list with what lipok.py's proc_start says for that process.
        class FakeRunner:
            def __init__(self, v): self.v = v
            def process_start(self, pid): return self.v
        real_present, real_proc_start = m._pid_present, L.proc_start
        S = 777
        rows = [  # (runner says, pid listed, lipok.py proc_start says, recorded start, both say)
            (None, True, L.UNKNOWN_START, S, "unknown"),   # exists, may not be opened
            (None, False, None, S, "dead"),                # gone
            (S, True, S, S, "alive"),
            (S + 1, True, S + 1, S, "dead"),               # pid reused
            (S, True, S, L.UNKNOWN_START, "unknown"),      # recorded start unreadable
            (S, True, S, None, "unknown"),
        ]
        try:
            for said, listed, theirs_says, start, want in rows:
                m._pid_present = lambda pid, listed=listed: listed
                L.proc_start = lambda pid, v=theirs_says: v
                rec = {"pid": 4242, "pid_start": start, "pid_space": sp}
                got = (m.liveness(rec, FakeRunner(said), sp), L.liveness(rec))
                assert got == (want, want), (said, listed, theirs_says, start, got)
        finally:
            m._pid_present, L.proc_start = real_present, real_proc_start
        assert m._pid_present(live.pid) is True
        assert m._pid_present(gone.pid) is False or L.proc_start(gone.pid) is not None   # unless reused
        # the queue: the same tickets lipok.py's live_tickets keeps (run on a copy: it removes)
        rec = json.loads(run("live", "--json").stdout)
        assert set(rec) == {"t", "lock", "holder", "since", "age_s", "owner", "queue"}, sorted(rec)
        assert rec["holder"] == "o/r:t1/L1/K1/x" and rec["since"] == "2026-01-01T10:00:00Z" and rec["age_s"] > 0, rec
        assert rec["owner"] == {"meta": True, "pid": live.pid, "state": "alive", "child_pid": None, "child_state": None}, rec
        assert [e["ticket"] for e in rec["queue"]] == [t[0] for t in tickets], rec["queue"]
        for e, (n, _, _, stale) in zip(rec["queue"], tickets):
            assert bool(e["stale"]) == stale, (n, e)
        assert rec["queue"][0]["state"] == "alive" and rec["queue"][1]["state"] == "dead", rec["queue"]
        copy = os.path.join(home, "copy")
        shutil.copytree(q, copy)
        for n, _, mt, _ in tickets:
            if mt:
                os.utime(os.path.join(copy, n), (mt, mt))
        kept = [n for n, _ in L.live_tickets(pathlib.Path(copy))]
        assert kept == [n for n, _, _, stale in tickets if not stale], kept
        shutil.rmtree(copy)
        lines = run("live").stdout.splitlines()
        assert lines[-1] == "WHY live owner=alive queued=8", lines
        assert sum("stale: " in l for l in lines) == 3 and "queue    8 waiting" in lines, lines
        r = run("free")   # a lock name with no folder
        assert r.returncode == 3 and r.stdout.splitlines() == ["NOT FOUND free"], r.stdout
        assert snap() == before, "hub why changed the locks folder"
        os.makedirs(os.path.join(locks, ".queue", "gone"))
        shutil.copy(os.path.join(q, tickets[0][0]), os.path.join(locks, ".queue", "gone", tickets[0][0]))
        before = snap()
        r = run("gone", "--json")   # no folder, a waiter left: shown, then NOT FOUND
        assert r.returncode == 3 and r.stdout.splitlines()[-1] == "NOT FOUND gone", r.stdout
        assert "o/r:t1/L2/K1/w" in r.stdout, r.stdout
        assert snap() == before, "hub why changed the locks folder"
        open(os.path.join(locks, "afile"), "w").close()   # a file, not a lock folder
        assert run("afile").returncode == 3
    finally:
        live.kill(); live.wait()
    # after: every file under locks/ byte-for-byte and mtime as before the runs
    after = snap()
    after.pop("afile")
    assert after == before, sorted(set(after.items()) ^ set(before.items()))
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

# hub mcp and hub status --unmanaged/--orphans: a fake process table and a fake docker, then live.
t launch-fixture 0 "OK launch-fixture" -- "${P[@]}" launch-fixture
t mcp-fixture 0 "OK mcp-fixture" -- "${P[@]}" mcp-fixture
t match-order 0 "OK match-order" -- "${P[@]}" match-order
t status-fixture 0 "OK status-fixture" -- "${P[@]}" status-fixture
t cli 0 "OK cli" -- "${P[@]}" cli "$T"
s mcp-live-json 0 "${H[@]}" mcp --json
s mcp-live 0 "${H[@]}" mcp
t mcp-live-out 0 "OK mcp-live" -- "${P[@]}" mcp-live "$T/mcp-live-json.out" "$T/mcp-live.out"
s status-live-json 0 "${H[@]}" status --unmanaged --orphans --json
s status-live 0 "${H[@]}" status --unmanaged --orphans
t status-live-out 0 "OK status-live" -- "${P[@]}" status-live "$T/status-live-json.out" "$T/status-live.out"
s mcp-help 0 "${H[@]}" mcp --help
t mcp-help-rule 0 "" -- grep -q "No client and no server is named" "$T/mcp-help.out"
s status-help 0 "${H[@]}" status --help
t status-help-rule 0 "" -- grep -q "no hub ledger yet" "$T/status-help.out"
t mcp-bad-flag 2 "USAGE hub mcp [--json]: unknown argument --frob" -- "${H[@]}" mcp --frob
SU="USAGE hub status --unmanaged [--ws-mb N] [--commit-mb N] | --orphans [--json]"
t status-bad-flag 2 "$SU: unknown argument --frob" -- "${H[@]}" status --orphans --frob
t status-bad-mb 2 "$SU: --ws-mb needs a whole number of MB, not x" -- "${H[@]}" status --unmanaged --ws-mb x
t status-negative-mb 2 "$SU: --commit-mb needs a whole number of MB, not -5" -- "${H[@]}" status --unmanaged --commit-mb=-5
t status-missing-mb 2 "$SU: --ws-mb needs a number" -- "${H[@]}" status --unmanaged --ws-mb
t status-mb-alone 2 "$SU: --ws-mb and --commit-mb go with --unmanaged" -- "${H[@]}" status --orphans --ws-mb 5

# hub why <lock>: fixtures against lipok.py's own rules, then the command line.
t why-fixture 0 "OK why-fixture" -- "${P[@]}" why-fixture "$T/why"
WU="USAGE hub why <lock> [--json]"
t why-not-found 3 "NOT FOUND nolock" -- "${H[@]}" why nolock
t why-not-found-json 3 "NOT FOUND nolock" -- "${H[@]}" why --json nolock
t why-dotdot 2 "$WU: not a lock name: '..'" -- "${H[@]}" why ..
t why-dotdot-path 2 "$WU: not a lock name: '../locks'" -- "${H[@]}" why ../locks
t why-slash 2 "$WU: not a lock name: 'a/b'" -- "${H[@]}" why a/b
t why-backslash 2 "$WU: not a lock name: 'a\\\\b'" -- "${H[@]}" why 'a\b'
t why-empty 2 "$WU: not a lock name: ''" -- "${H[@]}" why ""
t why-job 2 "NOT IMPLEMENTED hub why" -- "${H[@]}" why Job_1
t why-no-name 2 "$WU: one name, got 0" -- "${H[@]}" why
t why-two-names 2 "$WU: one name, got 2" -- "${H[@]}" why a b
t why-bad-flag 2 "$WU: unknown argument --repo" -- "${H[@]}" why --repo o/r --json
s why-help 0 "${H[@]}" why --help
t why-help-rule 0 "" -- grep -q "no owner pid (lock acquire)" "$T/why-help.out"
# A lock run's lock needs lipok_runner.py beside the hub to judge its pid; without it, exit 1.
mkdir -p "$LIPOK_HOME/locks/held" "$LIPOK_HOME/locks/acq-only"
echo "o/r:t1/L1/K1/x since 2026-01-01T10:00:00Z" > "$LIPOK_HOME/locks/held/holder"
echo '{"pid": 1, "pid_start": 1, "pid_space": "x"}' > "$LIPOK_HOME/locks/held/meta.json"
echo "o/r:t1/L1/K1/x since 2026-01-01T10:00:00Z" > "$LIPOK_HOME/locks/acq-only/holder"
s why-no-runner 1 python -I "$T/alone/lipok_hub.py" why held
t why-no-runner-out 0 "" -- grep -q "^ERROR cannot load .*lipok_runner.py" "$T/why-no-runner.out"
# a lock acquire lock names no pid, so it needs no runner, also with the empty queue folder every
# lock run leaves behind
mkdir -p "$LIPOK_HOME/locks/.queue/acq-only"
t why-acquired-alone 0 "WHY acq-only owner=none queued=0" -- python -I "$T/alone/lipok_hub.py" why acq-only
echo "PASS=$PASS FAIL=$FAIL"
