#!/usr/bin/env bash
# Tests for lipok_hub.py: the command table, `hub report`'s forward to lipok_hub_report.py,
# `hub sample`, `hub mcp` and `hub status --unmanaged/--orphans` (live on the running OS, plus
# fixtures and a fake docker for the parts CI cannot reach), `hub why <lock>` on lock folders
# in the temp LIPOK_HOME, `hub config-check` with load_job on hub.json and machine.json files there, `hub run`
# record-only and under admission ("schedule": true): budget, bench, guard, queue, crash recovery,
# admit.lock takeover, concurrent runs; the line (backfill, starvation, --priority), hub why for
# jobs and reservations, hub status from the ledger, hub reap, reserve/release/heartbeat; CI
# routing (ci_role, hub ci plan, hub run --preflight, the cloud note); hub publish-status on
# gate-run records with a fake gh; the retry rule of a hub.json with ci (infra_failures, one re-run);
# queue-aware deferral (ci.defer_after_min: the wait estimate and the cloud offer); hub sessions
# and the sessions line of hub status, read through lipok_state.py beside lipok_hub.py; `hub
# dashboard` is in the command table (its page is tests/dashboard.sh's).
# Usage: bash tests/hub.sh <path to lipok_hub.py> <empty test dir>
# (on Windows the test dir in drive-letter form, `cygpath -m`: paths the scripts print compare to it)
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
cp "$(dirname "$PY")/lipok.py" "$T/a b/lipok.py"   # hub run reuses gate-run's helpers and lock run
cp "$(dirname "$PY")/lipok_hub_report.py" "$T/a b/lipok_hub_report.py"   # hub report forwards to it
cp "$(dirname "$PY")/lipok_state.py" "$T/a b/lipok_state.py"   # hub sessions and status read sessions with it
H=(python -I "$T/a b/lipok_hub.py")

# The table of docs/resource-hub/architecture.md, "CLI".
CMDS="run reserve release heartbeat status sessions why sample report dashboard mcp reap config-check ci publish-status"
# hub report is lipok_hub_report.py beside it: the arguments unchanged, the report's output, last
# line and exit code (its content is tests/hub_report.sh's). Each case has a LIPOK_HOME of its own;
# rp reads \ in the last line as / (a Windows path), so REPORT's path compares as written.
rp() { # rp <name> <expected exit> <expected last line, or a glob when it holds *> <home> -- cmd...
  local name="$1" ex="$2" want="$3" home="$4" o c l ok=; shift 5
  o=$(LIPOK_HOME="$home" "$@" 2>&1); c=$?
  l=$(printf '%s\n' "$o" | tail -1 | tr -d '\r' | tr '\\' '/')
  case "$want" in *'*'*) [[ "$l" == $want ]] && ok=1;; *) [ "$l" = "$want" ] && ok=1;; esac
  if [ "$c" = "$ex" ] && [ -n "$ok" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $name: rc=$c out=$o"; fi
}
RU="USAGE lipok_hub_report.py --html --out FILE [--days N] [--json]"
RE="$T/rep-empty"; RH="$T/rep-home"; mkdir -p "$RE" "$RH" "$T/rep"
LIPOK_HOME="$RH" "${H[@]}" sample >/dev/null 2>&1   # one sample: something to report
for via in hub lipok; do
  if [ $via = hub ]; then V=("${H[@]}" report); else V=(python -I "$T/a b/lipok.py" hub report); fi
  rm -f "$T/rep/$via.html"
  rp "report-$via-usage" 2 "$RU" "$RH" -- "${V[@]}"
  rp "report-$via-usage-args" 2 "$RU" "$RH" -- "${V[@]}" --repo o/r --json
  rp "report-$via-days" 2 "$RU" "$RH" -- "${V[@]}" --json --days 0
  rp "report-$via-help" 0 "*" "$RH" -- "${V[@]}" --help
  t "report-$via-help-doc" 0 "" -- sh -c "LIPOK_HOME='$RH' \"\$@\" --help | head -1 | grep -q '^lipok_hub_report.py - '" _ "${V[@]}"
  rp "report-$via-empty" 3 "NOTHING TO REPORT no ledger entry, history line or sample in the last 30 days under *" "$RE" -- "${V[@]}" --html --out "$T/rep/$via.html"
  t "report-$via-empty-no-page" 1 "" -- test -e "$T/rep/$via.html"
  rp "report-$via-page" 0 "REPORT $T/rep/$via.html" "$RH" -- "${V[@]}" --html --out "$T/rep/$via.html" --days 2
  t "report-$via-page-html" 0 "" -- sh -c "head -c 15 '$T/rep/$via.html' | grep -qi '^<!doctype html>'"
  rp "report-$via-json" 0 '{"schema":1,*' "$RH" -- "${V[@]}" --json --days=3
  t "report-$via-json-days" 0 "OK" -- sh -c "LIPOK_HOME='$RH' \"\$@\" --json --days=3 | tail -1 | python -I -c \"import json,sys; r=json.load(sys.stdin); assert r['days'] == 3, r; print('OK')\"" _ "${V[@]}"
  rp "report-$via-in-hub" 4 "REFUSED --out *" "$RH" -- "${V[@]}" --html --out "$RH/hub/page.html"
  t "report-$via-in-hub-no-page" 1 "" -- test -e "$RH/hub/page.html"
done
t report-no-bytecode 0 "" -- sh -c "! ls -A '$T/a b/__pycache__' 2>/dev/null | grep -q '^lipok_hub_report'"
# without lipok_hub_report.py beside it ("alone" holds lipok_hub.py only): said, exit 1
rp report-missing 1 "ERROR cannot load *lipok_hub_report.py: FileNotFoundError: *" "$RH" -- python -I "$T/alone/lipok_hub.py" report --json
t report-missing-no-module 0 "" -- test ! -e "$T/alone/lipok_hub_report.py"
# the docstring's table line is the module's own usage, and no command is left a stub
t report-doc 0 "OK" -- python -I -c "import ast,sys; d=ast.get_docstring(ast.parse(open(sys.argv[1],encoding='utf-8').read())); r=open(sys.argv[2],encoding='utf-8').read(); u='--html --out FILE [--days N] [--json]'; assert '\n  report   '+u+'\n' in d and 'lipok_hub_report.py '+u in r and 'NOT IMPLEMENTED' not in d, d[:400]; print('OK')" "$PY" "$(dirname "$PY")/lipok_hub_report.py"
t no-command 2 "USAGE lipok_hub.py <command> ..." -- "${H[@]}"
t unknown 2 "USAGE unknown hub command: frob" -- "${H[@]}" frob
t prefix-is-unknown 2 "USAGE unknown hub command: config" -- "${H[@]}" config
t case-is-unknown 2 "USAGE unknown hub command: RUN" -- "${H[@]}" RUN
t alone 0 "STATUS running=0 reservations=0 queued=0" -- python -I "$T/alone/lipok_hub.py" status
# probe.py <module path> <check>: loads the module by path, prints "OK <check>" or raises.
cat > "$T/probe.py" <<'PYEOF'
import importlib.util, os, sys
path, check, expected = sys.argv[1], sys.argv[2], sys.argv[3:]
if check == "top-imports":
    # Windows-only modules and lipok.py may be imported only inside a function body, so the
    # module loads on every OS and under -I. Portable stdlib (subprocess, shutil) is allowed.
    import ast
    bad = {"_winapi", "msvcrt", "winreg", "ctypes", "nt", "_overlapped", "winsound", "_ctypes",
           "lipok", "lipok_runner", "lipok_hub", "lipok_state"}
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
    assert sorted(m.IMPLEMENTED) == sorted(expected), sorted(m.IMPLEMENTED)   # main has no stub path
    for c in expected:
        assert ("\n  " + c + " ") in m.__doc__, "the docstring does not list " + c
    status = [l for l in m.__doc__.splitlines() if l.startswith("  status ")]
    assert status and "--orphans" in status[0] and "--unmanaged" in status[0], status
elif check in ("plain", "json", "utc", "processes", "gpu", "unwritable", "categories"):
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
        assert "processes" not in rec and "gpu" not in rec and "categories" not in rec, sorted(rec)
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
        elif check == "categories":   # hub sample --categories --processes --json, live
            c = rec["categories"]
            assert isinstance(c.get("available"), bool), c
            if rec["os"] in ("windows", "linux"):
                assert c["available"], c
                names = list(m.CATEGORIES)
                assert names == ["claude-code", "claude-desktop", "java-gradle", "docker", "wsl", "lipok-watchers",
                                 "lipok-dashboard", "lipok-hub", "hub-builds", "other"], names
                assert set(c) == {"available", "count", "cpu_interval_s", "cpu_count", "lipok"} | set(names), sorted(c)
                assert sum(c[n]["count"] for n in names) == c["count"] == rec["processes"]["count"] > 1, c
                assert c["lipok-hub"]["count"] >= 1, c   # the sampling process itself
                assert c["cpu_count"] == rec["cpu"]["count"] and c["cpu_interval_s"] >= rec["interval_s"], c
                for n in names + ["lipok"]:
                    g = c[n]
                    assert set(g) <= {"count", "ws", "private_ws", "commit", "cpu", "cpu_rows"}, (n, g)
                    assert ("cpu" in g) == ("cpu_rows" in g), (n, g)
                    if "cpu" in g:
                        assert 0 < g["cpu_rows"] <= g["count"] and 0 <= g["cpu"] <= 100, (n, g)
                    if g["count"] == 0:
                        assert g == {"count": 0}, (n, g)   # nothing measured: no key, never 0
                assert "cpu" in c["lipok-hub"] and "cpu" in c["other"], c   # its own CPU time reads
                lp = [c[n] for n in m.LIPOK_OVERHEAD]
                assert c["lipok"]["count"] == sum(g["count"] for g in lp), c
            else:
                assert isinstance(c["reason"], str) and c["reason"], c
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
    while sum(os.times()[:2]) < 0.6:   # CPU time to read back, however loaded the machine
        pass
    used = os.times()
    me = [r for r in m.process_table() if r["pid"] == os.getpid()]
    assert len(me) == 1, me
    me = me[0]
    assert abs(me["cpu_s"] - (used.user + used.system)) < 0.2 and me["cpu_s"] >= 0.5, (me["cpu_s"], used)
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
        words = ["7"] * 17
        words[9], words[10] = "5", "3"   # fields 14 and 15: utime, stime
        return f"{pid} ({comm}) S {ppid} " + " ".join(words) + f" {start} 0 0\n"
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
                        "ws": 2097152, "private_ws": 1048576, "commit": 1572864, "start": iso(250),
                        "cpu_s": 8 / hz}, rows[42]   # utime 5 + stime 3 ticks
    assert rows[2] == {"pid": 2, "ppid": 0, "name": "kthreadd", "cmdline": None, "ws": None,
                       "private_ws": None, "commit": None, "start": iso(3), "cpu_s": 8 / hz}, rows[2]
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
elif check == "categories-fixture":
    # The classifier and the block on fixture tables of both OS shapes: every row in one
    # category, sizes summed where read, CPU only where measured at both reads.
    W = [  # Windows rows: exe names, Windows command lines, unreadable services
        (1, 0, "System", None), (4, 1, "explorer.exe", "C:\\Windows\\explorer.exe"),
        (10, 4, "claude.exe", "\"C:\\Users\\u\\.local\\bin\\claude.exe\" --resume"),
        (11, 10, "node.exe", "\"C:\\Program Files\\nodejs\\node.exe\" C:\\Users\\u\\AppData\\Roaming\\npm\\node_modules\\@anthropic-ai\\claude-code\\cli.js"),
        (12, 10, "node.exe", "node C:\\srv\\mcp-server.js --stdio"),
        (14, 4, "Claude.exe", "\"C:\\Program Files\\WindowsApps\\Claude_1.0.0_x64__abc\\app\\Claude.exe\" "),   # the desktop app
        (15, 14, "Claude.exe", "\"C:\\Apps\\Claude\\Claude.exe\" --type=renderer --lang=en"),
        (16, 4, "claude.exe", "C:\\Users\\u\\AppData\\Roaming\\Claude\\claude-code\\2.1.0\\claude.exe --output-format stream-json"),
        (17, 4, "claude.exe", "C:\\Users\\u\\AppData\\Local\\AnthropicClaude\\app-0.9.0\\claude.exe"),   # the Squirrel install
        (18, 4, "chrome-native-host.exe", "\"C:\\Users\\u\\AppData\\Local\\Packages\\Claude_abc\\LocalCache\\Roaming\\Claude-NativeHost\\1.0\\chrome-native-host.exe\" chrome-extension://x/"),
        (9, 10, "bash.exe", "\"C:\\Program Files\\Git\\bin\\bash.exe\" -c -l \"ls C:/Users/u/AppData/Local/Packages/Claude_abc/LocalCache\""),   # other
        (19, 14, "claude.exe", "C:\\Users\\u\\AppData\\Local\\Packages\\Claude_abc\\LocalCache\\Roaming\\Claude\\claude-code\\2.1.0\\claude.exe -p"),   # the CLI the app runs
        (13, 10, "bash.exe", "\"C:\\Program Files\\Git\\bin\\bash.exe\" -c \"echo hi\""),
        (20, 4, "java.exe", "\"C:\\jdk\\bin\\java.exe\" -Xmx2g org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.10"),
        (21, 4, "javaw.exe", "javaw -cp k.jar org.jetbrains.kotlin.daemon.KotlinCompileDaemon"),
        (22, 4, "java.exe", "java -jar tool.jar"),
        (30, 4, "Docker Desktop.exe", "\"C:\\Program Files\\Docker\\Docker\\Docker Desktop.exe\""),
        (31, 30, "com.docker.backend.exe", None), (32, 30, "vpnkit.exe", None), (33, 4, "docker.exe", "docker ps"),
        (40, 1, "vmmemWSL", None), (41, 4, "wsl.exe", "wsl -d Ubuntu"), (42, 1, "wslservice.exe", None),
        (43, 41, "wslhost.exe", None), (44, 4, "wslrelay.exe", None),
        (50, 4, "python.exe", "\"C:\\Python312\\python.exe\" -I C:\\Users\\u\\.claude\\skills\\lipok\\scripts\\lipok_watch.py arm --repo o/r"),
        (51, 4, "bash.exe", "bash C:/Users/u/.claude/skills/lipok/scripts/wait-pr.sh 7 o/r"),
        (52, 4, "bash.exe", "/usr/bin/bash /x/scripts/watch-session.sh s1"),
        (53, 4, "python.exe", "python -I C:\\x\\lipok.py hub dashboard --serve"),
        (54, 4, "python.exe", "python -I C:\\x\\lipok_hub.py dashboard --serve"),
        (55, 4, "python.exe", "python -I C:\\x\\lipok_dashboard.py --serve"),
        (56, 4, "python.exe", "python -I C:\\x\\lipok_hub.py status"),
        (57, 4, "python.exe", "python -I C:\\x\\lipok.py hub sample"),
        (58, 4, "python.exe", "python -I C:\\x\\lipok.py lock run x"),          # not the hub: other
        (59, 4, "python.exe", "python tool.py --watch lipok_watch.py"),         # a word, not the script
        (61, 4, "python.exe", "python -X utf8 -I C:\\x\\lipok_watch.py arm"),  # an option's value is skipped
        (62, 4, "python.exe", "python -O C:\\x\\lipok_watch.py arm"),          # python's -O takes none
        (63, 4, "bash.exe", "bash -O extglob /x/wait-pr.sh 7 o/r"),              # bash's -O does
        (60, 4, "python.exe", "python -c pass"),                                # the sampler: self_pid
        (70, 4, "python.exe", "python -I C:\\x\\lipok_hub.py run --repo o/r --job gate"),   # hub run's parent
        (71, 70, "cmd.exe", "cmd /c gradlew.bat test"), (72, 71, "java.exe", "java GradleDaemon"),
        (73, 70, "python.exe", "python -I C:\\x\\lipok_watch.py arm"),          # a watcher in a job
    ]
    L = [  # Linux rows: comm names (15 bytes at most), kernel threads, a container
        (1, 0, "systemd", "/sbin/init"), (2, 0, "kthreadd", None), (100, 1, "claude", "claude"),
        (101, 1, "node", "node /usr/lib/node_modules/@anthropic-ai/claude-code/cli.js"),
        (102, 1, "node", "node /home/u/.local/bin/claude --continue"),
        (110, 1, "java", "/usr/lib/jvm/bin/java -cp g.jar org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.10"),
        (120, 1, "dockerd", "/usr/bin/dockerd -H fd://"), (121, 1, "containerd", "/usr/bin/containerd"),
        (122, 1, "containerd-shim", "/usr/bin/containerd-shim-runc-v2 -namespace moby"),
        (123, 122, "java", "java -jar app.jar"), (124, 123, "sh", "sh -c true"),
        (125, 1, "docker-proxy", None), (130, 1, "python3", "python3 -I /x/lipok_watch.py arm"),
        (131, 1, "bash", "bash /x/wait-pr.sh 1 o/r"), (140, 1, "python3", "python3 -I /x/lipok_hub.py sample"),
        (150, 1, "electron", "/usr/lib/claude-desktop/node_modules/electron/dist/electron /usr/lib/claude-desktop/app.asar"),
        (151, 150, "electron", "/usr/lib/claude-desktop/node_modules/electron/dist/electron --type=renderer"),
        (152, 1, "electron", "/usr/bin/electron /usr/lib/claude-desktop-bin/app.asar"),   # a system electron
        (153, 1, "electron", "/usr/bin/electron /usr/lib/code/out/main.js"),              # another app: other
        (154, 1, "bash", "bash -c -l \"ls /usr/lib/claude-desktop/app.asar\""),         # a shell names it: other
        (155, 1, "sync", "/home/u/claude-desktop-tools/bin/sync --watch"),            # another folder of that prefix: other
        (156, 1, "claude", "claude -p --type=x"),                                         # not an Electron helper
    ]
    def rows(spec, ws=None):
        out = []
        for pid, ppid, name, cmd in spec:
            r = dict(dict.fromkeys(m.PROCESS_FIELDS), pid=pid, ppid=ppid, name=name, cmdline=cmd,
                     start="2026-01-01T00:00:%02dZ" % (pid % 60), cpu_s=None)
            if cmd is not None:   # an unreadable process gives neither memory nor CPU time
                r.update(ws=pid * 1000, private_ws=pid * 100, commit=pid * 10, cpu_s=float(pid))
            out.append(r)
        return out
    want_w = {1: "other", 4: "other", 9: "other", 10: "claude-code", 11: "claude-code", 12: "other", 13: "other",
              14: "claude-desktop", 15: "claude-desktop", 16: "claude-code", 17: "claude-desktop",
              18: "claude-desktop", 19: "claude-code", 61: "lipok-watchers", 62: "lipok-watchers",
              63: "lipok-watchers",
              20: "java-gradle", 21: "java-gradle", 22: "java-gradle", 30: "docker", 31: "docker",
              32: "docker", 33: "docker", 40: "wsl", 41: "wsl", 42: "wsl", 43: "wsl", 44: "wsl",
              50: "lipok-watchers", 51: "lipok-watchers", 52: "lipok-watchers", 53: "lipok-dashboard",
              54: "lipok-dashboard", 55: "lipok-dashboard", 56: "lipok-hub", 57: "lipok-hub",
              58: "other", 59: "other", 60: "lipok-hub", 70: "hub-builds", 71: "hub-builds",
              72: "hub-builds", 73: "hub-builds"}
    want_l = {1: "other", 2: "other", 100: "claude-code", 101: "claude-code", 102: "claude-code",
              110: "java-gradle", 120: "docker", 121: "docker", 122: "docker", 123: "docker",
              124: "docker", 125: "docker", 130: "lipok-watchers", 131: "lipok-watchers", 140: "lipok-hub",
              150: "claude-desktop", 151: "claude-desktop", 152: "claude-desktop", 153: "other",
              154: "other", 155: "other", 156: "claude-code"}
    tw, tl = rows(W), rows(L)
    managed = {70, 71, 72, 73}
    assert m.categorize(tw, managed, self_pid=60) == want_w, m.categorize(tw, managed, self_pid=60)
    assert m.categorize(tl) == want_l, m.categorize(tl)
    assert m.category_of(tw[[r["pid"] for r in tw].index(55)], self_pid=55) == "lipok-dashboard"   # in-process: its own kind
    assert m.categorize(tw, (), self_pid=None)[60] == "other" and m.categorize(tw, (), 60)[72] == "java-gradle"
    # the block: cpu_s grew by 0.8 s for pids 10 and 11 over 2 s on 4 CPUs (10 % each); pid 12 was
    # reused (another start), 13 is new, 20 ended, 21 used nothing (measured 0), 22 went backwards
    before = [dict(r) for r in tw if r["pid"] not in (13,)]
    for r in before:
        if r["cpu_s"] is not None:
            r["cpu_s"] -= {10: 0.8, 11: 0.8, 21: 0.0}.get(r["pid"], 0.0)
        if r["pid"] == 12:
            r["start"] = "2025-12-31T23:59:59Z"
        if r["pid"] == 22:
            r["cpu_s"] += 5
    for r in tw:   # wsl.exe: memory read, CPU time not
        if r["pid"] == 41:
            r["cpu_s"] = None
    after = [r for r in tw if r["pid"] != 20]
    b = m.category_block(after, before, 2.0, managed=managed, self_pid=60, notes=["n1"], cpu_count=4)
    assert b["available"] is True and b["count"] == len(after) and b["notes"] == ["n1"], b
    assert b["cpu_interval_s"] == 2.0 and b["cpu_count"] == 4, b
    assert sum(b[c]["count"] for c in m.CATEGORIES) == len(after), b
    assert b["claude-code"] == {"count": 4, "ws": 56000, "private_ws": 5600, "commit": 560, "cpu": 20.0, "cpu_rows": 4}, b["claude-code"]
    assert b["claude-desktop"] == {"count": 4, "ws": 64000, "private_ws": 6400, "commit": 640, "cpu": 0.0, "cpu_rows": 4}, b["claude-desktop"]
    assert b["java-gradle"] == {"count": 2, "ws": 43000, "private_ws": 4300, "commit": 430, "cpu": 0.0, "cpu_rows": 1}, b["java-gradle"]
    assert b["wsl"] == {"count": 5, "ws": 41000, "private_ws": 4100, "commit": 410}, b["wsl"]   # no cpu: none measured
    assert b["docker"] == {"count": 4, "ws": 63000, "private_ws": 6300, "commit": 630, "cpu": 0.0, "cpu_rows": 2}, b["docker"]
    assert b["other"]["count"] == 7 and b["other"]["cpu_rows"] == 4 and b["other"]["cpu"] == 0.0, b["other"]   # 12 and 13 not measured
    lp = [b[c] for c in ("lipok-watchers", "lipok-dashboard", "lipok-hub")]
    assert b["lipok"]["count"] == sum(g["count"] for g in lp) == 12, b["lipok"]
    assert b["lipok"]["ws"] == sum(g["ws"] for g in lp), b["lipok"]
    assert b["hub-builds"]["count"] == 4 and b["hub-builds"]["cpu"] == 0.0, b["hub-builds"]
    # no table before: no cpu anywhere; nothing in a category: the count alone
    b = m.category_block(tl, None, 1.0)
    assert all("cpu" not in b[c] for c in m.CATEGORIES + ("lipok",)), b
    assert b["hub-builds"] == {"count": 0} and b["lipok-dashboard"] == {"count": 0} and "notes" not in b, b
    assert m.category_block(tl, tl, 0.0)["other"].get("cpu") is None   # no time passed: not measured
    import json
    json.dumps(b)   # the record is plain JSON
elif check == "categories-live":
    # take_sample(categories=True) in process: no child process, the ledger's jobs as hub-builds,
    # an unreadable ledger said in notes.
    import json, pathlib, subprocess
    def boom(*a, **k):
        raise AssertionError("a child process was started: %r" % (a,))
    subprocess.Popen = boom   # the one module object lipok_hub and lipok_runner call
    os.system = os.popen = boom
    home = pathlib.Path(expected[0])
    block, seen = m.category_block, {}
    m.category_block = lambda *a, **k: (seen.update(k), block(*a, **k))[1]
    rec = m.take_sample(categories=True, interval=0.2, home=home)
    m.category_block = block
    c = rec["categories"]
    if sys.platform != "win32" and not os.path.isdir("/proc/self"):
        assert c["available"] is False and "RuntimeError" in c["reason"], c
        print("OK " + check)
        raise SystemExit(0)
    assert c["available"] and "processes" not in rec and "notes" not in c, sorted(rec)
    assert sum(c[n]["count"] for n in m.CATEGORIES) == c["count"], c
    assert c["lipok-hub"]["count"] >= 1 and c["hub-builds"] == {"count": 0}, c
    assert seen["self_pid"] == os.getpid(), seen   # the sampler names itself: this probe is lipok-hub
    assert m.categorize(m.process_table(), (), os.getpid())[os.getpid()] == "lipok-hub"
    # a running job whose owner is this process: it, and nothing of the hub, is hub-builds now
    R = m._runner()
    (home / "hub" / "ledger").mkdir(parents=True, exist_ok=True)
    now = m._iso(m.time.time())
    me = {"pid": os.getpid(), "pid_start": R.process_start(os.getpid())}
    (home / "hub" / "ledger" / "h-20260101-000000-0000c1.json").write_text(json.dumps(
        {"schema": 1, "job": "h-20260101-000000-0000c1", "repo": "o/r", "job_name": "gate", "class": "build-gate",
         "owner": me, "pid": None, "started": now, "heartbeat": now, "admitted": True,
         "pid_space": m.pid_space()}), encoding="utf-8")
    rec = m.take_sample(categories=True, interval=0.1, home=home)
    c = rec["categories"]
    assert c["hub-builds"]["count"] >= 1 and "cpu" in c["hub-builds"] and "notes" not in c, c
    table = m.process_table()
    managed, notes = m._managed_now(table, home)
    assert os.getpid() in managed and notes == [], (managed, notes)
    assert m.categorize(table, managed, os.getpid())[os.getpid()] == "hub-builds"
    def broken():
        raise m.Broken("ERROR cannot load lipok_runner.py: boom")
    m._runner = broken
    c = m.take_sample(categories=True, interval=0, home=home)["categories"]
    assert c["notes"] == ["hub-builds not read: Broken: ERROR cannot load lipok_runner.py: boom"], c
    assert c["hub-builds"] == {"count": 0} and c["lipok-hub"]["count"] >= 1, c
    m.process_table = lambda: (_ for _ in ()).throw(OSError("no table"))
    c = m.take_sample(categories=True, processes=True, interval=0, home=home)
    assert c["categories"] == {"available": False, "reason": "OSError: no table"}, c["categories"]
    assert c["processes"] == {"available": False, "reason": "OSError: no table"}, c["processes"]
elif check == "sample-days":   # LIPOK_HUB_SAMPLE_DAYS: 1..3650, else 31 and a problem said
    assert m.SAMPLE_DAYS == 31   # the UTC dates hub report's default 30 x 24 h touch
    assert m.sample_days({}) == (31, None) and m.sample_days({"LIPOK_HUB_SAMPLE_DAYS": ""}) == (31, None)
    for v, want in (("14", 14), (" 7 ", 7), ("1", 1), ("3650", 3650)):
        assert m.sample_days({"LIPOK_HUB_SAMPLE_DAYS": v}) == (want, None), v
    for v in ("0", "abc", "3651", "-1", "1.5", "1e3", "١٤"):
        d, problem = m.sample_days({"LIPOK_HUB_SAMPLE_DAYS": v})
        assert d == 31 and problem.startswith("LIPOK_HUB_SAMPLE_DAYS must be a whole number of days, 1 to 3650, not ") and problem.endswith(": kept 31"), (v, d, problem)
elif check == "prune":   # <home>: prune_samples removes only old YYYY-MM-DD.jsonl regular files
    import pathlib
    from datetime import date, timedelta
    home = pathlib.Path(expected[0]); folder = home / "hub" / "samples"; folder.mkdir(parents=True)
    days = [date(2026, 11, 20) + timedelta(days=i) for i in range(18)]   # 11-20 .. 12-07
    for d in days:
        (folder / (d.isoformat() + ".jsonl")).write_text('{"t": "x"}\n', encoding="utf-8")
    others = ["notes.txt", "2026-11-01.jsonl.bak", "2026-02-30.jsonl", "2026-11-01.JSONL", "x2026-11-01.jsonl", "2026-11-1.jsonl"]
    for n in others:
        (folder / n).write_text("keep\n", encoding="utf-8")
    (folder / "2026-11-02.jsonl").mkdir()                       # a folder with a day file's name
    (folder / "2026-11-02.jsonl" / "2026-11-02.jsonl").write_text("keep\n", encoding="utf-8")
    (home / "hub" / "2026-11-04.jsonl").write_text("keep\n", encoding="utf-8")   # outside the folder
    outside = home / "target.jsonl"; outside.write_text("keep\n", encoding="utf-8")
    try:
        os.symlink(outside, folder / "2026-11-03.jsonl")
        linked = True
    except (OSError, NotImplementedError):   # Windows without the symlink privilege
        linked = False
    now = m._epoch("2026-12-07T12:00:00Z")
    before = sorted(os.listdir(folder))
    r = m.prune_samples(home, 14, now=now)
    assert r == {"removed": ["2026-11-20.jsonl", "2026-11-21.jsonl", "2026-11-22.jsonl", "2026-11-23.jsonl"], "errors": []}, r
    left = sorted(os.listdir(folder))
    assert left == sorted(set(before) - set(r["removed"])), (before, left)
    assert [d.isoformat() for d in days[4:]] == sorted(n[:10] for n in left if m._sample_day(n) and n >= "2026-11-24"), left
    assert outside.read_text(encoding="utf-8") == "keep\n" and (home / "hub" / "2026-11-04.jsonl").exists()
    assert (folder / "2026-11-02.jsonl" / "2026-11-02.jsonl").exists()
    if linked:
        assert os.path.islink(folder / "2026-11-03.jsonl"), "a link was removed"
    assert m.prune_samples(home, 14, now=now) == {"removed": [], "errors": []}   # nothing more
    # the boundary: days=1 keeps only now's UTC date; 23:59:59 is still that date
    r = m.prune_samples(home, 1, now=m._epoch("2026-12-07T23:59:59Z"))
    assert r["removed"] == [d.isoformat() + ".jsonl" for d in days[4:-1]] and r["errors"] == [], r
    assert (folder / "2026-12-07.jsonl").exists()
    for bad in (0, -1, True, "14", 1.5, None, 3651, 10 ** 6):
        try:
            m.prune_samples(home, bad, now=now)
        except ValueError:
            pass
        else:
            raise AssertionError("days %r accepted" % (bad,))
    assert m.prune_samples(home / "nowhere", 14) == {"removed": [], "errors": []}   # no folder: nothing
    # a file that cannot be removed is an error line, never an exception; the others still go
    (folder / "2026-01-01.jsonl").write_text("x\n", encoding="utf-8")
    (folder / "2026-01-02.jsonl").write_text("x\n", encoding="utf-8")
    real = os.unlink
    def locked(p, *a, **k):
        if os.path.basename(p) == "2026-01-01.jsonl":
            raise PermissionError(13, "in use", p)
        return real(p, *a, **k)
    m.os.unlink = locked
    try:
        r = m.prune_samples(home, 14, now=now)
    finally:
        m.os.unlink = real
    assert r["removed"] == ["2026-01-02.jsonl"] and len(r["errors"]) == 1, r
    assert r["errors"][0].startswith("hub/samples/2026-01-01.jsonl cannot be removed (PermissionError"), r
    assert (folder / "2026-01-01.jsonl").exists()
    # the default keeps the day file holding hub report's default since (now - DAYS x 24 h), at
    # any time of day, and deletes the date before it
    import importlib.util
    spec = importlib.util.spec_from_file_location("lipok_hub_report", os.path.join(os.path.dirname(m.__file__), "lipok_hub_report.py"))
    rep = importlib.util.module_from_spec(spec); spec.loader.exec_module(rep)
    from datetime import datetime, timezone
    for clock in ("00:00:00", "00:00:01", "12:00:00", "23:59:59"):
        now = m._epoch("2026-12-07T%sZ" % clock)
        since_day = datetime.fromtimestamp(now - rep.DAYS * 86400, timezone.utc).date()
        for d in (since_day, since_day - timedelta(days=1)):
            (folder / (d.isoformat() + ".jsonl")).write_text("x\n", encoding="utf-8")
        r = m.prune_samples(home, m.SAMPLE_DAYS, now=now)
        assert (folder / (since_day.isoformat() + ".jsonl")).exists(), (clock, r)
        assert (since_day - timedelta(days=1)).isoformat() + ".jsonl" in r["removed"], (clock, r)
elif check == "series":   # <home>: read_series over 7 days x 288 samples
    import io, json, pathlib
    from datetime import date, timedelta
    home = pathlib.Path(expected[0]); folder = home / "hub" / "samples"; folder.mkdir(parents=True)
    t0 = m._epoch("2026-12-01T00:00:00Z")
    hole = (m._epoch("2026-12-04T10:00:00Z"), m._epoch("2026-12-04T13:00:00Z"))   # no samples in [a, b)
    raw = []   # (t, record) of every sample written
    for d in range(7):
        lines = []
        for i in range(288):
            t = t0 + d * 86400 + i * 300
            if hole[0] <= t < hole[1]:
                continue
            k = d * 288 + i
            rec = {"schema": 1, "t": m._iso(t), "memory": {"available": True, "physical_available": (k * 7919) % 100003},
                   "cpu": {"available": True, "percent": (k * 31) % 101},
                   "categories": {"available": True, "docker": {"count": 1}, "pad": "x" * 700}}
            if k % 5:   # every fifth sample has no docker ws: None, never 0
                rec["categories"]["docker"]["ws"] = k
            if k % 97 == 0:
                rec["memory"] = {"available": False, "reason": "unread"}
            raw.append((t, rec))
            lines.append(json.dumps(rec))
        if d == 5:   # damage, in the window of the reads below: skipped and counted, never raised
            lines[100:100] = ["not json", "[1, 2]", json.dumps({"t": "yesterday"}), json.dumps({"schema": 2, "t": m._iso(t0 + 5 * 86400 + 30001)}), '{"t": "2026-12-06T09:00:00Z", "memory": ']
        (folder / (date(2026, 12, 1 + d).isoformat() + ".jsonl")).write_bytes(("\n".join(lines) + "\n").encode())
    (folder / "2026-12-06.jsonl.bak").write_text("not read\n")
    (folder / "notes.txt").write_text("not read\n")
    sizes = {n: (folder / n).stat().st_size for n in os.listdir(folder)}
    opened, count = [], [0]
    class Counting(io.FileIO):   # every byte the OS hands over, whatever the buffering above
        def readinto(self, b):
            n = super().readinto(b)
            count[0] += n or 0
            return n
        def read(self, size=-1):   # FileIO.read and readall do not go through readinto
            data = super().read(size)
            count[0] += len(data or b"")
            return data
        def readall(self):
            data = super().readall()
            count[0] += len(data)
            return data
    def counting_open(p, mode="r", buffering=-1):
        assert mode == "rb" and buffering == 0, (mode, buffering)   # unbuffered: every read counted as asked
        opened.append(os.path.basename(p))
        return Counting(p, "r")
    m.open = counting_open
    def series(*a, **k):
        opened.clear(); count[0] = 0
        return m.read_series(home, *a, **k)
    def window_bytes(since):
        n = 0
        for name in sorted(sizes):
            if m._sample_day(name):
                for line in (folder / name).read_bytes().splitlines(keepends=True):
                    t = m._line_t(line)
                    n += len(line) if t is not None and t >= since else 0
        return n
    def bound(since, oldest):   # the window, the bisection's last block and its probes, no more
        import math
        line = max(len(l) for l in (folder / oldest).read_bytes().splitlines(keepends=True))
        probes = math.ceil(math.log2(max(sizes[oldest] / m.SERIES_BLOCK, 1))) + 1
        return window_bytes(since - m.SERIES_SLACK_S) + m.SERIES_BLOCK + line + probes * 2 * (m.SERIES_PROBE + line)
    def brute(since, until=None):
        return [(t, r) for t, r in raw if t >= since and (until is None or t <= until)]
    F = ["memory.physical_available", "cpu.percent", "categories.docker.ws", "categories.nothing.ws", "memory"]
    end = t0 + 7 * 86400 - 300                    # the last sample
    # 1. the last half day: one file opened, bisected; bytes read bounded by the window
    since = m._epoch("2026-12-07T12:00:00Z")
    s = series(since, F, 10000, now=end + 60)
    want = brute(since)
    assert s["samples"] == len(want) == 144 and s["t"] == [t for t, _ in want], (s["samples"], len(want))
    assert opened == ["2026-12-07.jsonl"], opened
    wb = window_bytes(since)
    assert wb <= count[0] <= bound(since, "2026-12-07.jsonl"), (count[0], wb, bound(since, "2026-12-07.jsonl"))
    assert count[0] < sizes["2026-12-07.jsonl"] * 0.7, (count[0], sizes["2026-12-07.jsonl"])
    # 2. from the middle of day 5 on: days 5, 6, 7 only; the oldest bisected, the bytes bounded
    since = m._epoch("2026-12-05T18:00:00Z")
    s = series(since, F, 100000, now=end)
    assert opened == ["2026-12-05.jsonl", "2026-12-06.jsonl", "2026-12-07.jsonl"], opened
    wb = window_bytes(since)
    assert wb <= count[0] <= bound(since, "2026-12-05.jsonl"), (count[0], wb, bound(since, "2026-12-05.jsonl"))
    assert s["samples"] == len(brute(since)) and s["skipped"] == 5 and s["notes"] == [], s["skipped"]
    assert s["gaps"] == [], s["gaps"]
    # every value is the record's own number; a missing key or a section without it is None, never 0
    by_t = dict(brute(since))
    for i, t in enumerate(s["t"]):
        r = by_t[t]
        assert s["values"]["categories.docker.ws"][i] == r["categories"]["docker"].get("ws"), (t, r)
        assert s["values"]["memory.physical_available"][i] == r["memory"].get("physical_available"), t
        assert s["values"]["categories.nothing.ws"][i] is None and s["values"]["memory"][i] is None
    assert None in s["values"]["categories.docker.ws"] and None in s["values"]["memory.physical_available"]
    # 3. ISO since reads the same as epoch seconds
    assert series("2026-12-05T18:00:00Z", F, 100000, now=end) == s and series("2026-12-05T18:00:00", F, 100000, now=end) == s
    # 4. everything (since before 1970: every file), thinned: <= points, each point the agg of the
    #    raw samples since the previous point's t; no point inside the hole (no interpolation)
    for agg in ("max", "min", "last"):
        s = series(-1, F, 168, agg=agg, now=end)
        assert sorted(opened) == sorted(n for n in sizes if m._sample_day(n)), opened
        assert s["samples"] == len(raw) and s["skipped"] == 5 and s["agg"] == agg, s["samples"]
        assert 0 < len(s["t"]) <= 168 and s["t"] == sorted(set(s["t"])), len(s["t"])
        assert not any(hole[0] <= t < hole[1] for t in s["t"])
        prev = float("-inf")
        for i, t in enumerate(s["t"]):
            members = [r for tt, r in raw if prev < tt <= t]
            assert members, t
            for f in F:
                vs = [v for v in (m._series_value(r, f) for r in members) if v is not None]
                want = None if not vs else {"max": max, "min": min, "last": lambda x: x[-1]}[agg](vs)
                assert s["values"][f][i] == want, (agg, f, t, s["values"][f][i], want)
            prev = t
        assert s["t"][-1] == end
    assert len(series(-1, F, 1, now=end)["t"]) == 1
    # 5. gaps: the hole, the stretch before the first sample and after the last, nothing else
    s = series(t0 - 86400, ["cpu.percent"], 50, now=end + 7200)
    assert s["gaps"] == [[t0 - 86400, t0], [hole[0] - 300, hole[1]], [end, end + 7200]], s["gaps"]
    s = series(t0, ["cpu.percent"], 50, now=end + 600)   # spacing 300: 600 s and the edge are no gap
    assert s["gaps"] == [[hole[0] - 300, hole[1]]], s["gaps"]
    # 6. a since past every sample: nothing read but today's file; one gap to now
    s = series(end + 1, ["cpu.percent"], 10, now=end + 3600)
    assert s["samples"] == 0 and s["t"] == [] and s["values"] == {"cpu.percent": []} and s["gaps"] == [[end + 1, end + 3600]], s
    # 7. wrong arguments are a ValueError; nothing is read for them
    for bad in ({"since": "yesterday"}, {"since": True}, {"since": float("nan")}, {"since": None},
                {"since": float("inf")}, {"since": "2026-12-05"}, {"points": 0}, {"points": 1.5}, {"points": True},
                {"fields": "cpu.percent"}, {"fields": [""]}, {"fields": [1]}, {"fields": []}, {"fields": None},
                {"agg": "avg"}, {"now": float("nan")}, {"now": "x"}, {"now": True}):
        a = {"since": t0, "fields": F, "points": 10}; a.update(bad)
        try:
            series(a["since"], a["fields"], a["points"], **{k: bad[k] for k in ("agg", "now") if k in bad})
        except ValueError:
            assert opened == [], (bad, opened)
        else:
            raise AssertionError("accepted %r" % (bad,))
    json.dumps(series(t0, F, 10, now=end), allow_nan=False)   # a plain JSON-serialisable dict
    assert series(t0, iter(F), 10, now=end) == series(t0, F, 10, now=end)   # any iterable of fields, read once
    # 8. no samples folder; a day file that cannot be read is a note, never an exception
    s = m.read_series(home / "empty", t0, F, 10, now=t0 + 600)
    assert s["samples"] == 0 and s["gaps"] == [] and s["notes"] == [], s
    bad = home / "bad" / "hub" / "samples"; bad.mkdir(parents=True)
    (bad / "2026-12-02.jsonl").mkdir()
    (bad / "2026-12-03.jsonl").write_text(json.dumps({"schema": 1, "t": "2026-12-03T00:00:00Z", "cpu": {"percent": 5}}) + "\n")
    m.open = open
    s = m.read_series(home / "bad", t0, ["cpu.percent"], 10, now=m._epoch("2026-12-03T00:00:00Z"))
    assert s["t"] == [m._epoch("2026-12-03T00:00:00Z")] and s["values"] == {"cpu.percent": [5]}, s
    assert len(s["notes"]) == 1 and s["notes"][0].startswith("hub/samples/2026-12-02.jsonl cannot be read ("), s["notes"]
    # 9. gaps follow the cadence: a 10-minute hole at 15 s is a gap, 15 s turning into 5 minutes is not
    def day_file(h, name, times, extra=None):
        d = home / h / "hub" / "samples"; d.mkdir(parents=True, exist_ok=True)
        lines = [json.dumps({"schema": 1, "t": m._iso(t), "cpu": {"percent": 1}}) for t in times] + (extra or [])
        (d / name).write_text("\n".join(lines) + "\n")
    d0 = m._epoch("2026-12-09T00:00:00Z")
    dense = [d0 + 15 * i for i in range(240) if not 1200 <= 15 * i < 1800]   # one hour at 15 s, a hole of 10 minutes
    sparse = [d0 + 3600 + 300 * i for i in range(1, 13)]                       # then an hour at 5 minutes
    day_file("cadence", "2026-12-09.jsonl", dense + sparse)
    s = m.read_series(home / "cadence", d0, ["cpu.percent"], 10000, now=sparse[-1])
    assert s["gaps"] == [[d0 + 1185, d0 + 1800]] and s["samples"] == len(dense) + len(sparse), s["gaps"]
    # 10. a sample stamped before since but appended after later ones is still found; damage and
    #     another schema in the oldest file never raise and never count as a sample
    d1 = m._epoch("2026-12-10T00:00:00Z")
    times = [d1 + 15 * i for i in range(3000)]
    since = d1 + 15 * 2000
    late = json.dumps({"schema": 1, "t": m._iso(since + 5), "cpu": {"percent": 77}})
    times_lines = [json.dumps({"schema": 1, "t": m._iso(t), "cpu": {"percent": 1}}) for t in times]
    times_lines.insert(1996, late)   # written before the lines of since - 60 .. since
    times_lines[100:100] = ["[" * 200000, json.dumps({"schema": True, "t": m._iso(since + 1)}), json.dumps({"schema": 1.0, "t": m._iso(since + 1)})]
    times_lines.append("[" * 200000)
    (home / "order" / "hub" / "samples").mkdir(parents=True)
    (home / "order" / "hub" / "samples" / "2026-12-10.jsonl").write_text("\n".join(times_lines) + "\n")
    block, m.SERIES_BLOCK = m.SERIES_BLOCK, 64   # bisect down to the line: the slack, not the block, finds it
    try:
        s = m.read_series(home / "order", since, ["cpu.percent"], 100000, now=times[-1])
    finally:
        m.SERIES_BLOCK = block
    assert s["samples"] == 1001 and 77 in s["values"]["cpu.percent"] and s["skipped"] == 1, (s["samples"], s["skipped"])
    s = m.read_series(home / "order", d1, ["cpu.percent"], 100000, now=times[-1])
    assert s["samples"] == 3001 and s["skipped"] == 4, (s["samples"], s["skipped"])
    assert m._line_t(b"[" * 200000) is None and m._line_t(b"{}") is None   # a probe never raises either
    # a number past a float's range is not a value; a repeated field is read once
    big = '{"schema": 1, "t": "2026-12-11T00:00:10Z", "cpu": {"percent": 1' + "0" * 400 + '}}'
    day_file("big", "2026-12-11.jsonl", [m._epoch("2026-12-11T00:00:00Z")], [big])
    s = m.read_series(home / "big", "2026-12-11T00:00:00Z", ["cpu.percent", "cpu.percent"], 10, now=m._epoch("2026-12-11T00:00:20Z"))
    assert s["values"] == {"cpu.percent": [1, None]} and len(s["t"]) == 2 and s["samples"] == 2, s
    for since_bad, now_bad in ((10 ** 400, None), (float("-inf"), None), (float("inf"), None), (0, 10 ** 400), (0, float("-inf"))):
        try:
            m.read_series(home / "big", since_bad, ["cpu.percent"], 10, now=now_bad)
        except ValueError:
            pass
        else:
            raise AssertionError("accepted %r %r" % (since_bad, now_bad))
elif check == "series-noline":   # <home>: a stretch with no newline keeps read_series bounded
    import io, json, pathlib
    home = pathlib.Path(expected[0]); folder = home / "hub" / "samples"; folder.mkdir(parents=True)
    CAP, MB = m.SERIES_LINE_MAX, 1 << 20
    assert CAP == MB, CAP
    count = [0]
    class Counting(io.FileIO):   # every byte the OS hands over
        def readinto(self, b):
            n = super().readinto(b); count[0] += n or 0; return n
        def read(self, size=-1):
            data = super().read(size); count[0] += len(data or b""); return data
        def readall(self):
            data = super().readall(); count[0] += len(data); return data
    m.open = lambda p, mode="r", buffering=-1: Counting(p, "r")
    def lines(times):
        return b"".join((json.dumps({"schema": 1, "t": m._iso(t), "cpu": {"percent": 3}}) + "\n").encode() for t in times)
    d0, d1 = m._epoch("2026-12-09T00:00:00Z"), m._epoch("2026-12-10T00:00:00Z")
    # 1. _line_at stops a newline-free stretch at the cap: one probe reads at most CAP + SERIES_PROBE
    (folder / "nul.bin").write_bytes(b"\0" * (8 * MB))
    with Counting(folder / "nul.bin", "r") as f:
        count[0] = 0
        got = m._line_at(f, 5)
        assert len(got) == CAP and b"\n" not in got and count[0] <= CAP + m.SERIES_PROBE, (len(got), count[0])
    (folder / "nul.bin").unlink()
    # 2. the oldest (bisected) file: good lines, 32 MiB with no newline, good lines. The window
    #    before the stretch is read whole; the stretch is one skipped line and a note; the lines
    #    after it are not read; the bytes stay a few probes of CAP, far under the file
    head, tail = [d0 + 15 * i for i in range(400)], [d0 + 43200 + 15 * i for i in range(400)]
    prefix = lines(head)
    (folder / "2026-12-09.jsonl").write_bytes(prefix + b"\0" * (32 * MB) + b"\n" + lines(tail))
    size = (folder / "2026-12-09.jsonl").stat().st_size
    since = head[100]
    count[0] = 0
    s = m.read_series(home, since, ["cpu.percent"], 100000, now=head[-1])
    assert s["samples"] == 300 and s["t"] == head[100:], s["samples"]
    assert s["skipped"] == 1 and s["notes"] == ["hub/samples/2026-12-09.jsonl: no newline in %d bytes from byte %d; the rest of the file is skipped" % (CAP, len(prefix))], s["notes"]
    import math
    probes = math.ceil(math.log2(size / m.SERIES_BLOCK)) + 1
    assert count[0] <= len(prefix) + probes * 2 * (CAP + m.SERIES_PROBE) + CAP + m.SERIES_BLOCK, (count[0], probes)
    assert count[0] <= len(prefix) + probes * (CAP + m.SERIES_PROBE) + CAP + m.SERIES_BLOCK, (count[0], probes)   # this shape: one per halving
    assert count[0] < size / 2, (count[0], size)
    # 3. a later day file is read from its start: it stops at the stretch, CAP and a block past it
    #    (the read-ahead is one SERIES_BLOCK); the gap after the last sample read is marked
    (folder / "2026-12-09.jsonl").unlink()   # since d1 aims at 12-09: no file there, 12-10 read whole
    (folder / "2026-12-10.jsonl").write_bytes(lines([d1 + 15 * i for i in range(100)]) + b"\0" * (32 * MB) + lines([d1 + 7200]))
    count[0] = 0
    s = m.read_series(home, d1, ["cpu.percent"], 100000, now=d1 + 7200)
    assert s["samples"] == 100 and s["skipped"] == 1 and len(s["notes"]) == 1, (s["samples"], s["notes"])
    assert s["notes"][0].startswith("hub/samples/2026-12-10.jsonl: no newline in %d bytes from byte " % CAP), s["notes"]
    assert count[0] <= len(lines([d1 + 15 * i for i in range(100)])) + CAP + m.SERIES_BLOCK, count[0]
    assert s["gaps"] == [[d1 + 15 * 99, d1 + 7200]], s["gaps"]
    # 4. a stretch before the window in the oldest file costs that file's window: no sample, a
    #    note, a gap over the window; still bounded
    (folder / "2026-12-10.jsonl").unlink()
    later = [d0 + 43200 + 15 * i for i in range(400)]
    (folder / "2026-12-09.jsonl").write_bytes(lines(head[:10]) + b"\0" * (8 * MB) + b"\n" + lines(later))
    count[0] = 0
    s = m.read_series(home, later[100], ["cpu.percent"], 100000, now=later[-1])
    assert s["samples"] == 0 and s["skipped"] == 1 and len(s["notes"]) == 1 and s["gaps"] == [[later[100], later[-1]]], s
    size = (folder / "2026-12-09.jsonl").stat().st_size
    probes = math.ceil(math.log2(size / m.SERIES_BLOCK)) + 1
    assert count[0] <= probes * 2 * (CAP + m.SERIES_PROBE) + CAP + m.SERIES_BLOCK, (count[0], probes)
    (folder / "2026-12-09.jsonl").unlink()
    # 5. a newline-free stretch under the cap is one damaged line, read past; the file goes on;
    #    CAP bytes before the newline is the stretch itself: the rest of the file is skipped
    (folder / "2026-12-10.jsonl").write_bytes(lines([d1]) + b"\0" * (CAP - 1) + b"\n" + lines([d1 + 15]))
    s = m.read_series(home, d1, ["cpu.percent"], 100000, now=d1 + 15)
    assert s["samples"] == 2 and s["skipped"] == 1 and s["notes"] == [], s
    (folder / "2026-12-10.jsonl").write_bytes(lines([d1]) + b"\0" * CAP + b"\n" + lines([d1 + 15]))
    s = m.read_series(home, d1, ["cpu.percent"], 100000, now=d1 + 15)
    assert s["samples"] == 1 and s["skipped"] == 1 and len(s["notes"]) == 1, s
elif check == "sampler":   # <home>: sample_once in process - the lock, the floor, the results
    import json, pathlib, subprocess, threading, time
    home = pathlib.Path(expected[0])
    lock = home / "hub" / "sampler.lock"
    folder = home / "hub" / "samples"
    def written():
        return sum(len(p.read_text(encoding="utf-8").splitlines()) for p in folder.glob("*.jsonl")) if folder.is_dir() else 0
    live = sys.platform == "win32" or os.path.isdir("/proc/self")   # a start time read in process
    # _runner() from eight threads: each gets the module whole, never one still loading
    # (its loading slowed down, so the others arrive while it runs)
    sys.modules.pop("lipok_runner", None)
    import importlib.util as iu
    real_spec = iu.spec_from_file_location
    def slow_spec(*a, **k):
        spec = real_spec(*a, **k)
        run = spec.loader.exec_module
        spec.loader.exec_module = lambda mod: (time.sleep(0.3), run(mod))[1]
        return spec
    iu.spec_from_file_location = slow_spec
    got = []
    def load():
        mod = m._runner()
        got.append(callable(getattr(mod, "process_start", None)))
    ts = [threading.Thread(target=load) for _ in range(8)]
    ts[0].start()
    time.sleep(0.1)   # the first is loading now; the others arrive meanwhile
    [t.start() for t in ts[1:]]; [t.join() for t in ts]
    iu.spec_from_file_location = real_spec
    assert got == [True] * 8, got
    R = m._runner()
    space = m.pid_space()
    me = R.process_start(os.getpid()) if live else None
    def hold(pid, start, age=0, space=space, thread="T"):
        lock.parent.mkdir(parents=True, exist_ok=True)
        lock.write_text(json.dumps({"pid": pid, "pid_start": start, "pid_space": space, "thread": thread,
                                    "since": "2026-12-11T00:00:00Z", "token": "x" * 16}) + "\n", encoding="utf-8")
        if age:
            os.utime(lock, (time.time() - age, time.time() - age))
    # 1. a write: the result shape, the record on disk, the lock gone, plain JSON
    for bad in (-1, float("nan"), float("inf"), "10", True, None):
        try:
            m.sample_once(home, min_interval_s=bad)
        except ValueError as e:
            assert "min_interval_s must be a finite number of seconds >= 0" in str(e), e
        else:
            raise AssertionError("accepted %r" % (bad,))
    assert m.SAMPLE_MIN_INTERVAL_S == 10 and m.SAMPLER_STALE_S == 120, (m.SAMPLE_MIN_INTERVAL_S, m.SAMPLER_STALE_S)
    r = m.sample_once(home, interval=0)
    assert r["written"] is True and set(r) == {"written", "path", "record", "notes"} and r["notes"] == [], r
    rec = r["record"]
    assert "categories" in rec and "processes" not in rec and "gpu" not in rec, sorted(rec)   # categories by default
    p = pathlib.Path(r["path"])
    assert p == folder / (rec["t"][:10] + ".jsonl") and json.loads(p.read_text(encoding="utf-8").splitlines()[-1]) == rec, p
    assert not lock.exists() and json.loads(json.dumps(r)) == r, r
    assert sorted(x.name for x in (home / "hub").iterdir()) == ["samples"], list((home / "hub").iterdir())
    # 2. the rate floor: within min_interval_s of the newest written t it skips, under the lock
    r2 = m.sample_once(home, min_interval_s=3600, interval=0)
    assert r2["written"] is False and r2["skip"] == "rate" and set(r2) == {"written", "skip", "last_t", "age_s", "min_interval_s"}, r2
    assert r2["last_t"] == rec["t"] and 0 <= r2["age_s"] < 3600 and r2["min_interval_s"] == 3600, r2
    assert written() == 1 and not lock.exists(), written()
    seen = []
    take = m.take_sample
    m.take_sample = lambda *a, **k: (seen.append(lock.exists()), take(*a, **k))[1]
    r3 = m.sample_once(home, min_interval_s=0, interval=0)   # no floor: writes
    assert r3["written"] and written() == 2 and seen == [True], (r3, seen)   # sampled under the lock
    m.take_sample = take
    # the floor counts from the newest t of the newest day file: a damaged last line is passed
    # over, a t in the future (a clock set back) is no floor, and a new day reads yesterday's file
    fl = home / "floor"
    f = fl / "hub" / "samples" / (m._iso(time.time())[:10] + ".jsonl")
    f.parent.mkdir(parents=True)
    f.write_bytes(b'{"schema": 1, "t": "' + m._iso(time.time() - 5).encode() + b'"}\n{"t": broken\n')
    assert abs(m.last_sample_t(fl) - (time.time() - 5)) < 2, m.last_sample_t(fl)
    r4 = m.sample_once(fl, min_interval_s=30, interval=0)
    assert r4["written"] is False and r4["skip"] == "rate" and 4 <= r4["age_s"] < 30, r4
    r5 = m.sample_once(fl, min_interval_s=2, interval=0)
    assert r5["written"] is True, r5   # past the floor: writes
    f.write_bytes(b'{"schema": 1, "t": "' + m._iso(time.time() + 3600).encode() + b'"}\n')
    assert m.sample_once(fl, min_interval_s=30, interval=0)["written"] is True   # age < 0: no floor
    d = home / "day"
    (d / "hub" / "samples").mkdir(parents=True)
    (d / "hub" / "samples" / "2026-12-10.jsonl").write_text('{"t": "2026-12-10T23:59:50Z"}\n', encoding="utf-8")
    (d / "hub" / "samples" / "2026-12-12.jsonl").write_text('{"t": "2026-12-12T00:00:00Z"}\n', encoding="utf-8")   # after now: not read
    (d / "hub" / "samples" / "2026-12-11.jsonl").write_text('not json\n', encoding="utf-8")
    assert m.last_sample_t(d, now=m._epoch("2026-12-11T00:00:05Z")) == m._epoch("2026-12-10T23:59:50Z")
    assert m.last_sample_t(home / "nowhere") is None
    big = home / "big"; (big / "hub" / "samples").mkdir(parents=True)
    (big / "hub" / "samples" / "2026-12-11.jsonl").write_bytes(b'{"t": "2026-12-11T10:00:00Z", "pad": "' + b"x" * (3 * m.SAMPLE_TAIL) + b'"}\n')
    assert m.last_sample_t(big, now=m._epoch("2026-12-11T10:00:05Z")) == m._epoch("2026-12-11T10:00:00Z")   # a long last line
    # 3. held by a live holder: skipped at once, naming it; the lock is left as it was
    if live:
        hold(os.getpid(), me, thread="worker")
        t0 = time.monotonic()
        r = m.sample_once(home, min_interval_s=0, interval=0)
        assert time.monotonic() - t0 < 1.0, "waited for the lock"
        assert r == {"written": False, "skip": "locked", "holder": {"pid": os.getpid(), "thread": "worker",
                     "since": "2026-12-11T00:00:00Z", "state": "alive"}}, r
        assert json.loads(lock.read_text(encoding="utf-8"))["thread"] == "worker", "the live holder's lock was touched"
        child = subprocess.Popen([sys.executable, "-I", "-c", "import time; time.sleep(60)"])
        try:
            hold(child.pid, R.process_start(child.pid))
            r = m.sample_once(home, min_interval_s=0, interval=0)
            assert r["skip"] == "locked" and r["holder"]["pid"] == child.pid and r["holder"]["state"] == "alive", r
        finally:
            child.kill(); child.wait()
        # 4. a dead holder is taken over: its pid gone, or the pid alive with another start time
        hold(child.pid, R.process_start(os.getpid()))
        r = m.sample_once(home, min_interval_s=0, interval=0)
        assert r["written"] is True and not lock.exists(), r
        hold(os.getpid(), me + 1)
        assert m.sample_once(home, min_interval_s=0, interval=0)["written"] is True and not lock.exists()
    # an unknown holder (another pid space; an empty file being written) is respected while
    # fresh and taken over once older than SAMPLER_STALE_S; a live one too, when that old
    hold(4242, 1, space="elsewhere")
    r = m.sample_once(home, min_interval_s=0, interval=0)
    assert r["skip"] == "locked" and r["holder"] == {"pid": 4242, "thread": "T", "since": "2026-12-11T00:00:00Z", "state": "unknown"}, r
    lock.write_bytes(b"")
    r = m.sample_once(home, min_interval_s=0, interval=0)
    assert r == {"written": False, "skip": "locked", "holder": {"pid": None, "thread": None, "since": None, "state": "unknown"}}, r
    os.utime(lock, (time.time() - 121, time.time() - 121))
    assert m.sample_once(home, min_interval_s=0, interval=0)["written"] is True and not lock.exists()
    hold(4242, 1, space="elsewhere", age=121)
    assert m.sample_once(home, min_interval_s=0, interval=0)["written"] is True and not lock.exists()
    if live:
        hold(os.getpid(), me, age=121)
        assert m.sample_once(home, min_interval_s=0, interval=0)["written"] is True and not lock.exists()
    # a holder that was taken over never removes its successor's lock
    token, skip = m._sampler_lock(lock, time.time())
    assert token and skip is None and json.loads(lock.read_text(encoding="utf-8"))["token"] == token
    hold(4242, 1, space="elsewhere")
    m._sampler_unlock(lock, token)
    assert json.loads(lock.read_text(encoding="utf-8"))["pid"] == 4242, "removed another holder's lock"
    # two takers of one stale lock: the one whose rename moved a lock it did not judge puts it back
    hold(4242, 1, space="elsewhere", age=121)
    judged = m._read_lock(lock)
    fresh = {"pid": 77, "pid_start": 1, "pid_space": "elsewhere", "thread": "won", "since": "x", "token": "y" * 16}
    real = m._read_lock
    def swapped(path):   # the judging read sees the stale lock; then a faster taker replaces it
        if path == lock and not swapped.done:
            swapped.done = True
            lock.write_text(json.dumps(fresh) + "\n", encoding="utf-8")
            return judged
        return real(path)
    swapped.done = False
    m._read_lock = swapped
    r = m.sample_once(home, min_interval_s=0, interval=0)
    m._read_lock = real
    assert r == {"written": False, "skip": "locked", "holder": {"pid": 77, "thread": "won", "since": "x", "state": "unknown"}}, r   # judged: another pid space
    assert json.loads(lock.read_text(encoding="utf-8")) == fresh, "the winner's lock was not put back"
    assert [x.name for x in (home / "hub").iterdir() if x.name.endswith(".old")] == [], "an aside file was left"
    lock.unlink()
    # the same race with empty files (a sampler between its create and its write): told apart by
    # the modification time, so the newer empty file is put back, not taken
    lock.write_bytes(b"")
    os.utime(lock, (time.time() - 121, time.time() - 121))
    judged = m._read_lock(lock)
    def swapped_empty(path):
        if path == lock and not swapped_empty.done:
            swapped_empty.done = True
            lock.write_bytes(b"")
            os.utime(lock, None)
            return judged
        return real(path)
    swapped_empty.done = False
    m._read_lock = swapped_empty
    r = m.sample_once(home, min_interval_s=0, interval=0)
    m._read_lock = real
    assert r == {"written": False, "skip": "locked", "holder": {"pid": None, "thread": None, "since": None, "state": "unknown"}}, r
    assert lock.exists() and lock.read_bytes() == b"" and time.time() - lock.stat().st_mtime < 60, "the newer empty lock was taken"
    lock.unlink()
    # a lock that cannot be written is an error and leaves no file; a folder that refuses the
    # file is an error, not a holder; a rename refused for a moment is retried and a dead holder
    # is never reported as one
    real_write, real_open, real_rename = os.write, os.open, os.rename
    def full(fd, b):
        raise OSError(28, "No space left on device")
    os.write = full
    try:
        token, skip = m._sampler_lock(lock, time.time())
    finally:
        os.write = real_write
    assert token is None and skip["skip"] == "error" and "No space left" in skip["error"] and not lock.exists(), skip
    os.write = lambda fd, b: real_write(fd, b[:5])
    try:
        token, skip = m._sampler_lock(lock, time.time())
    finally:
        os.write = real_write
    assert token is None and "short write" in skip["error"] and not lock.exists(), skip
    def refused(p, *a, **k):
        if str(p) == str(lock):
            raise PermissionError(13, "Access is denied", str(p))
        return real_open(p, *a, **k)
    os.open = refused
    try:
        r = m.sample_once(home, min_interval_s=0, interval=0)
    finally:
        os.open = real_open
    assert r["written"] is False and r["skip"] == "error" and r["error"].startswith("cannot write ") and "Access is denied" in r["error"], r
    hold(4242, 1, space="elsewhere", age=121)
    def busy(a, b):
        if str(a) == str(lock):
            raise PermissionError(32, "in use", str(a))
        return real_rename(a, b)
    os.rename = busy
    try:
        r = m.sample_once(home, min_interval_s=0, interval=0)
    finally:
        os.rename = real_rename
    assert r["skip"] == "locked" and r["holder"]["pid"] == 4242 and r["holder"]["state"] == "unknown", r
    if live:
        hold(os.getpid(), me + 1)   # dead: another start time
        os.rename = busy
        try:
            r = m.sample_once(home, min_interval_s=0, interval=0)
        finally:
            os.rename = real_rename
        assert r["skip"] == "locked" and r["holder"]["state"] == "unknown", r   # never "dead"
    lock.unlink()
    # a takeover on the last attempt still takes the lock it freed: three refused renames, then one
    hold(4242, 1, space="elsewhere", age=121)
    refusals = [0]
    def busy3(a, b):
        if str(a) == str(lock) and refusals[0] < 3:
            refusals[0] += 1
            raise PermissionError(32, "in use", str(a))
        return real_rename(a, b)
    os.rename = busy3
    try:
        r = m.sample_once(home, min_interval_s=0, interval=0)
    finally:
        os.rename = real_rename
    assert refusals[0] == 3 and r["written"] is True and not lock.exists(), (refusals, r)
    # a sampler that lost the lock while sampling writes nothing
    n0 = written()
    def lose(*a, **k):
        rec = take(*a, **k)
        hold(4242, 1, space="elsewhere")
        return rec
    m.take_sample = lose
    try:
        r = m.sample_once(home, min_interval_s=0, interval=0)
    finally:
        m.take_sample = take
    assert r == {"written": False, "skip": "locked", "holder": {"pid": 4242, "thread": "T", "since": "2026-12-11T00:00:00Z", "state": "unknown"}}, r
    assert written() == n0 and json.loads(lock.read_text(encoding="utf-8"))["pid"] == 4242, "wrote, or removed the new holder's lock"
    lock.unlink()
    # 5. from threads: eight at once give one sample; the others skip as locked or rate
    n0 = written()
    barrier, out = threading.Barrier(8), []
    def go():
        barrier.wait()
        out.append(m.sample_once(home, min_interval_s=3600, interval=0.5))
    ts = [threading.Thread(target=go) for _ in range(8)]
    [t.start() for t in ts]; [t.join() for t in ts]
    assert sum(1 for x in out if x["written"]) == 0 and all(x["skip"] in ("locked", "rate") for x in out), out   # samples exist: all rate or locked
    import shutil
    shutil.rmtree(folder)
    out.clear(); barrier = threading.Barrier(8)
    ts = [threading.Thread(target=go) for _ in range(8)]
    [t.start() for t in ts]; [t.join() for t in ts]
    assert sum(1 for x in out if x["written"]) == 1 and written() == 1, out
    assert all(x["skip"] in ("locked", "rate") for x in out if not x["written"]), out
    assert any(x.get("skip") == "locked" for x in out), out   # the 0.5 s sample overlaps the others
    assert not lock.exists()
    json.dumps(out)
    # 6. errors are results, never raised: hub/ cannot be made (LIPOK_HOME a file), the samples
    #    folder cannot be written (a file in its place)
    (home / "afile").write_text("x", encoding="utf-8")
    r = m.sample_once(home / "afile", interval=0)
    assert r["written"] is False and r["skip"] == "error" and r["error"].startswith("cannot write "), r
    e = home / "err"; (e / "hub").mkdir(parents=True); (e / "hub" / "samples").write_text("x", encoding="utf-8")
    r = m.sample_once(e, interval=0)
    assert r["written"] is False and r["skip"] == "error" and r["error"].startswith("cannot write "), r
    assert not (e / "hub" / "sampler.lock").exists(), "the lock outlived an error"
    def oserr(*a, **k):
        raise OSError("no counters")
    m.take_sample = oserr
    r = m.sample_once(home / "err2", interval=0)
    m.take_sample = take
    assert r == {"written": False, "skip": "error", "error": "cannot sample: OSError: no counters"}, r
    assert not (home / "err2" / "hub" / "sampler.lock").exists()
elif check == "sampler-spawn":   # <home>: sample_once starts no process, a ledger job and a dead holder included
    import json, pathlib, time
    home = pathlib.Path(expected[0])
    R = m._runner()   # loaded before the watch, as a caller's earlier call would have
    events = []
    SPAWN = {"subprocess.Popen", "os.system", "os.exec", "os.posix_spawn", "os.spawn", "os.fork",
             "os.forkpty", "os.startfile", "os.popen", "_winapi.CreateProcess"}
    def audit(event, args):
        if event in SPAWN or (event == "ctypes.dlsym" and any(w in str(args[-1]) for w in ("CreateProcess", "ShellExecute", "WinExec"))):
            events.append((event, str(args)[:200]))
    sys.addaudithook(audit)
    (home / "hub" / "ledger").mkdir(parents=True)
    now = m._iso(time.time())
    me = {"pid": os.getpid(), "pid_start": R.process_start(os.getpid())}
    (home / "hub" / "ledger" / "h-20260101-000000-0000c2.json").write_text(json.dumps(
        {"schema": 1, "job": "h-20260101-000000-0000c2", "repo": "o/r", "job_name": "gate", "class": "build-gate",
         "owner": me, "pid": None, "started": now, "heartbeat": now, "admitted": True,
         "pid_space": m.pid_space()}), encoding="utf-8")
    (home / "hub" / "sampler.lock").write_text(json.dumps({"pid": 2 ** 22 + 7, "pid_start": 5, "pid_space": m.pid_space(),
                                                           "thread": "T", "since": now, "token": "z"}), encoding="utf-8")
    r = m.sample_once(home, min_interval_s=0, processes=True, gpu=True, interval=0.2)
    assert r["written"] is True, r   # the dead holder (no such pid) taken over
    c = r["record"]["categories"]
    if c["available"]:
        assert c["hub-builds"]["count"] >= 1, c   # the ledger was judged, liveness included
    r = m.sample_once(home, min_interval_s=3600, interval=0)
    assert r["skip"] == "rate", r
    assert events == [], events
    import subprocess
    subprocess.run([sys.executable, "-I", "-c", "pass"])   # the watch itself is live
    assert any(e == "subprocess.Popen" for e, _ in events), events
elif check == "sampler-proc":   # <home> <barrier dir> <n>: one process of the two below
    import json, pathlib, time
    bar = pathlib.Path(expected[1])
    (bar / str(os.getpid())).write_text("ready")
    end = time.time() + 120
    while len(list(bar.iterdir())) < int(expected[2]) and time.time() < end:   # every process loaded
        time.sleep(0.005)
    print(json.dumps(m.sample_once(expected[0], min_interval_s=3600, interval=0.5)))
elif check == "sampler-procs":   # <home>: two processes at once write one sample
    import json, pathlib, subprocess, time
    home = pathlib.Path(expected[0])
    bar = home.parent / (home.name + "-barrier")
    bar.mkdir(parents=True)
    ps = [subprocess.Popen([sys.executable, "-I", os.path.abspath(__file__), path, "sampler-proc", str(home), str(bar), "2"],
                           stdout=subprocess.PIPE, text=True) for _ in range(2)]
    res = [json.loads([l for l in p.communicate(timeout=120)[0].splitlines() if l.startswith("{")][-1]) for p in ps]
    assert sorted(r["written"] for r in res) == [False, True], res
    assert [r["skip"] for r in res if not r["written"]] == ["locked"], res   # they met: the lock, not the floor
    lines = [l for f in (home / "hub" / "samples").glob("*.jsonl") for l in f.read_text(encoding="utf-8").splitlines()]
    assert len(lines) == 1 and not (home / "hub" / "sampler.lock").exists(), lines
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
        assert rec["ledger"] == {"running": [], "reservations": [], "queue": []}, rec
        assert rec["note"] == "ledger: no hub job running: every process counts as unmanaged", rec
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
        # a running job whose owner is proven alive: its tree (100 and its children) is managed
        view = {"running": [{"job": "h-1", "alive_pids": [100]}, {"job": "h-2", "alive_pids": []}],
                "reservations": [], "queue": []}
        rec = m.status_report(S, C, unmanaged=True, orphans=True, view=view)
        assert rec["note"] == "ledger: 1 hub job(s) running: processes in their trees are managed", rec["note"]
        assert [p["pid"] for p in rec["unmanaged"]["processes"]] == [110], rec["unmanaged"]
        assert 100 not in [p["pid"] for p in rec["orphans"]["processes"]], rec["orphans"]
        assert 101 in [p["pid"] for p in rec["orphans"]["processes"]], rec["orphans"]
        assert m.managed_pids(S, view) == {100, 114}, m.managed_pids(S, view)   # 113: a reused pid
        assert m.managed_pids(S, {"running": [{"alive_pids": [999]}]}) == set()   # not in the table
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
        assert out.splitlines()[0] == "ledger: no hub job running: every process counts as unmanaged", out
        os.environ["PATH"] = fb
        rc, out = run_main("status", "--orphans", "--json")
        rec = json.loads(out.splitlines()[-1])
        assert rc == 0 and len(rec["orphans"]["containers"]) == 6 and "unmanaged" not in rec, rec
        owners = {c["name"]: c["mcp_client"] for c in rec["orphans"]["containers"]}
        assert owners == {"one": 15, "two": 22, "three": 61, "old": None, "named-one": 32, "compose-db": None}, owners
        assert calls() == [["ps", "-q", "--no-trunc"], ["inspect"] + ids]
        rc, out = run_main("status", "--unmanaged", "--ws-mb", "0", "--commit-mb=0")
        assert rc == 0 and out.splitlines()[-1] == "STATUS unmanaged=25", out   # 0 MB: every row with a number
        assert out.splitlines()[0] == "ledger: no hub job running: every process counts as unmanaged", out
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
        assert rec["ledger"] == {"running": [], "reservations": [], "queue": []} and set(rec) == {"t", "ledger", "note", "unmanaged", "orphans"}, sorted(rec)
        for p in rec["unmanaged"]["processes"]:
            assert (p["ws"] or 0) >= rec["unmanaged"]["ws_min"] or (p["commit"] or 0) >= rec["unmanaged"]["commit_min"], p
        assert plain[0] == "ledger: no hub job running: every process counts as unmanaged", plain[:2]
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
elif check == "spawn-limits":
    # <dir>: run_job in-process with lipok_runner.spawn watched: a job without mem_limit spawns
    # with limits None and records no mem_limit key in the ledger entry or the history line; a
    # job with it spawns with memory_bytes where the runner can enforce it, else with None after
    # the named skip line, and records which.
    import io, json, pathlib, time
    os.environ["LIPOK_HOME"] = expected[0]
    runner = m._runner()
    seen, entries, real = [], [], runner.spawn
    def spy(cmd, cwd, env, limits, *, job, output):
        seen.append(limits)
        led = pathlib.Path(expected[0], "hub", "ledger", job + ".json")
        entries.append(json.loads(led.read_text(encoding="utf-8")))
        return real(cmd, cwd, env, limits, job=job, output=output)
    runner.spawn = spy
    data = {"repo": "o/r", "jobs": {
        "plain": {"class": "office", "backend": "posix", "cmd": "x"},
        "capped": {"class": "office", "backend": "posix", "cmd": "x", "mem_limit": 0.25}}}
    assert m.check_hub(data, "o/r") == []
    argv = [sys.executable, "-I", "-c", "print('GATE PASS')"]
    hist = lambda: [json.loads(l) for f in sorted(pathlib.Path(expected[0], "hub", "history").glob("*.jsonl"))
                    for l in f.read_text(encoding="utf-8").splitlines()]
    err, so = sys.stderr, sys.stdout
    for i, name in enumerate(("plain", "capped")):
        job = m.resolve_job(data, "o/r", name)
        sys.stderr, sys.stdout = io.StringIO(), io.TextIOWrapper(io.BytesIO())
        try:
            rc = m.run_job(job, argv, os.path.join(expected[0], name + ".txt"),
                           "h-20260101-00000%d-abcdef" % i, None, time.time(), None, 30)
            said = sys.stderr.getvalue()
        finally:
            sys.stderr, sys.stdout = err, so
        assert rc == 0, (name, said)
        rec = hist()[-1]
        assert rec["job_name"] == name and rec["reason"] == "exit" and rec["verdict"] == "PASS", rec
        if name == "plain":
            assert seen == [None], seen
            assert "mem_limit" not in rec and "mem_limit" not in entries[-1], (rec, entries[-1])
            assert "memory limit" not in said, said
            continue
        skip_why = runner.memory_limit_skip()
        if skip_why is None:
            assert seen[-1] == {"memory_bytes": 2**28}, seen
            want = {"bytes": 2**28, "enforced": True}
            assert "memory limit skipped" not in said, said
        else:
            assert seen[-1] is None, seen
            want = {"bytes": 2**28, "enforced": False, "skipped": skip_why}
            assert "HUB RUN memory limit skipped: " + skip_why + "\n" in said, said
        assert rec["mem_limit"] == want and entries[-1]["mem_limit"] == want, (rec, entries[-1])
    # A root that ends by itself after a violation (seen only in kill_tree's reading, as when the
    # job exits before the next wait step): its own verdict stands; the reason is memory-limit
    # unless it passed; "hit" is recorded either way. A job that never started is never
    # recorded as enforced. The runner is stubbed so this holds on every OS.
    runner.memory_limit_skip = lambda: None
    runner.memory_limit_hit = lambda h: h.native.closed
    def bare(cmd, cwd, env, limits, *, job, output):
        seen.append(limits)
        if "nostart" in output:
            raise OSError("stub cannot start")
        return real(cmd, cwd, env, None, job=job, output=output)
    runner.spawn = bare
    capped = m.resolve_job(data, "o/r", "capped")
    for i, (code, verdict, reason) in enumerate(((0, "PASS", "exit"), (1, "FAIL", "memory-limit"))):
        sys.stderr, sys.stdout = io.StringIO(), io.TextIOWrapper(io.BytesIO())
        try:
            rc = m.run_job(capped, [sys.executable, "-I", "-c", "print('GATE PASS'); raise SystemExit(%d)" % code],
                           os.path.join(expected[0], "self%d.txt" % i), "h-20260101-00001%d-abcdef" % i,
                           None, time.time(), None, 30)
        finally:
            sys.stderr, sys.stdout = err, so
        rec = hist()[-1]
        assert seen[-1] == {"memory_bytes": 2**28}, seen
        assert (rec["verdict"], rec["reason"], rec["exit"]) == (verdict, reason, code), rec
        assert rec["mem_limit"] == {"bytes": 2**28, "enforced": True, "hit": True}, rec
        assert rc == m.RUN_EXIT[verdict], rc
    notes, real_write = [], m._lipok().write_atomic
    def watch(path, text):   # every ledger write of the job that cannot start
        if "h-20260101-000020-abcdef" in str(path):
            notes.append(json.loads(text))
        return real_write(path, text)
    m._lipok().write_atomic = watch
    sys.stderr, sys.stdout = io.StringIO(), io.TextIOWrapper(io.BytesIO())
    try:
        m.run_job(capped, argv, os.path.join(expected[0], "nostart.txt"), "h-20260101-000020-abcdef",
                  None, time.time(), None, 30)
    finally:
        sys.stderr, sys.stdout = err, so
        m._lipok().write_atomic = real_write
    assert notes and notes[-1]["mem_limit"]["enforced"] is False, notes   # what a recovered line copies
    rec = hist()[-1]
    assert rec["verdict"] == "FAIL" and rec["exit"] is None, rec
    assert rec["mem_limit"] == {"bytes": 2**28, "enforced": False,
                                "skipped": "the job could not start: stub cannot start"}, rec
elif check == "backends":
    # <dir> <hub copy>: docker and wsl jobs through `hub run` with a fake docker and a fake
    # wsl.exe first on PATH (each records its argv; no real Docker or WSL is ever reached): the
    # hub's flags after `docker run`, the label cleanup that stops only the job's own container,
    # the wsl scope wrap when systemctl --user answers and the named skip when it does not, the
    # records in history and hub why; a posix/windows job is untouched (no backend_limit, no
    # docker call). wsl runs through run_job in-process too, so its argv is checked on every OS.
    import io, json, pathlib, shutil, subprocess, time
    home, hub = expected[0], expected[1]
    os.environ["LIPOK_HOME"] = home
    fb = os.path.join(home, "fakebin")
    os.makedirs(fb, exist_ok=True)
    os.makedirs(os.path.join(home, "projects", "o-d"), exist_ok=True)
    log, state = os.path.join(fb, "calls.log"), os.path.join(fb, "containers.json")
    FOREIGN = "f0" * 32
    fake = os.path.join(fb, "fake_cli.py")
    open(fake, "w").write(
        "import json, os, sys, time\n"
        "d = os.path.dirname(os.path.abspath(__file__))\n"
        "name, args = sys.argv[1], sys.argv[2:]\n"
        "open(os.path.join(d, 'calls.log'), 'a').write(json.dumps([name] + args) + '\\n')\n"
        "st = os.path.join(d, 'containers.json')\n"
        "cs = json.load(open(st))\n"
        "if name == 'docker':\n"
        "    if args[:1] == ['run']:\n"
        "        label = args[args.index('--label') + 1]\n"
        "        cs.append({'id': __import__('hashlib').sha256(label.encode()).hexdigest(), 'label': label}); json.dump(cs, open(st, 'w'))\n"
        "        if os.environ.get('FAKE_DOCKER_RUN') == 'sleep': time.sleep(30)\n"
        "        print('GATE PASS'); sys.exit(0)\n"
        "    if args[:4] == ['ps', '-q', '--no-trunc', '--filter'] and len(args) == 5:\n"
        "        print('\\n'.join(c['id'] for c in cs if 'label=' + c['label'] == args[4])); sys.exit(0)\n"
        "    if args[:1] == ['stop'] and len(args) == 2:\n"
        "        json.dump([c for c in cs if c['id'] != args[1]], open(st, 'w')); print(args[1]); sys.exit(0)\n"
        "    sys.exit(9)\n"
        "if args[:3] == ['-d', os.environ.get('FAKE_WSL_DISTRO', 'Ubuntu'), '--exec']:\n"
        "    inner = args[3:]\n"
        "    if inner == ['systemctl', '--user', 'show-environment']:\n"
        "        sys.exit(0 if os.environ.get('FAKE_WSL_SYSTEMD') == 'on' else 1)\n"
        "    if inner[:3] == ['systemctl', '--user', 'stop']: sys.exit(int(os.environ.get('FAKE_WSL_STOP', '0')))\n"
        "    open(os.path.join(d, 'wslenv.txt'), 'w').write(os.environ.get('WSLENV', '<unset>'))\n"
        "    print('GATE PASS'); sys.exit(0)\n"
        "sys.exit(9)\n")
    for n, prog_name in (("docker", "docker"), ("wsl", "wsl.exe")):
        if sys.platform == "win32":
            open(os.path.join(fb, n + ".bat"), "w").write('@"%s" -I "%s" %s %%*\n' % (sys.executable, fake, n))
        else:
            sh = os.path.join(fb, prog_name)
            open(sh, "w").write('#!/bin/sh\nexec "%s" -I "%s" %s "$@"\n' % (sys.executable, fake, n))
            os.chmod(sh, 0o755)
    os.environ["PATH"] = fb + os.pathsep + os.environ["PATH"]
    # the fakes, never the real programs, are what the hub and the runner find
    found = [shutil.which("docker"), m.wsl_program()]
    assert all(f and os.path.dirname(os.path.abspath(f)) == os.path.abspath(fb) for f in found), found
    def reset(foreign=True):
        json.dump([{"id": FOREIGN, "label": "lipok.job=h-20200101-000000-ffffff"}] if foreign else [], open(state, "w"))
        if os.path.exists(log):
            os.remove(log)
    def calls():
        return [json.loads(l) for l in open(log).read().splitlines()] if os.path.exists(log) else []
    py = sys.executable.replace("\\", "/")
    data = {"repo": "o/d", "jobs": {
        "dk": {"class": "build-gate", "backend": "docker", "cmd": "docker run --rm -e A=1 img:1 make test",
               "result": {"exit_code": True, "last_line": "GATE PASS"}},
        "dkslow": {"class": "office", "backend": "docker", "cmd": "docker run img", "mem_limit": 0.5, "timeout_min": 1},
        "wl": {"class": "office", "backend": "wsl", "distro": "Ubuntu", "cmd": "make test", "cpu": 1.5, "mem_limit": 0.5,
               "env": {"WLVAR": "x"}},
        "plain": {"class": "office", "backend": "windows" if os.name == "nt" else "posix",
                  "cmd": "'%s' -I -c \"print('GATE PASS')\"" % py}}}
    assert m.check_hub(data, "o/d") == [], m.check_hub(data, "o/d")
    open(os.path.join(home, "projects", "o-d", "hub.json"), "w").write(json.dumps(data))
    def hist(name):
        return [json.loads(l) for f in sorted(pathlib.Path(home, "hub", "history").glob("*.jsonl"))
                for l in f.read_text(encoding="utf-8").splitlines() if json.loads(l)["job_name"] == name][-1]
    def run(job, *extra, env=None):
        e = dict(os.environ, **(env or {}))
        r = subprocess.run([sys.executable, "-I", hub, "run", "--repo", "o/d", "--job", job, *extra],
                           cwd=home, env=e, capture_output=True, text=True, timeout=120)
        return r.returncode, r.stdout + r.stderr
    GiB = 1024 ** 3
    # docker: the hub's flags right after `run`; the job's own words after them, unchanged
    reset()
    rc, out = run("dk")
    rec = hist("dk")
    jid = rec["job"]
    label = "lipok.job=" + jid
    assert rc == 0 and rec["verdict"] == "PASS", (rc, out)
    got = calls()
    assert got[0] == ["docker", "run", "--label", label, "--memory", "%db" % (3 * GiB), "--cpus", "4",
                      "--rm", "-e", "A=1", "img:1", "make", "test"], got
    # cleanup: listed by its own label, its own container stopped; the foreign one never
    rest = got[1:]
    assert rest[0] == ["docker", "ps", "-q", "--no-trunc", "--filter", "label=" + label], rest
    stops = [c for c in rest if c[1] == "stop"]
    assert len(stops) == 1 and stops[0][2] != FOREIGN and len(rest) == 2, rest
    assert [c["id"] for c in json.load(open(state))] == [FOREIGN], "the foreign container was touched"
    assert not any(w in ("prune", "rm", "volume", "kill", "system") for c in got for w in c), got
    assert rec["backend_limit"] == {"backend": "docker", "label": label, "memory_bytes": 3 * GiB, "cpus": 4,
                                    "enforced": True}, rec
    assert "mem_limit" not in rec, rec
    assert "CLEANUP OK stop container" in out, out
    w = subprocess.run([sys.executable, "-I", hub, "why", jid], capture_output=True, text=True, env=dict(os.environ))
    assert "docker limits: memory 3 GB, cpus 4, label " + label in w.stdout, w.stdout
    # a killed client (timeout) leaves its container running: the label stops it
    reset(foreign=False)
    rc, out = run("dkslow", env={"FAKE_DOCKER_RUN": "sleep", "LIPOK_HUB_TIMEOUT_S": "2"})
    rec = hist("dkslow")
    assert rc == 5 and rec["reason"] == "timeout", (rc, out)
    assert calls()[0][:6] == ["docker", "run", "--label", "lipok.job=" + rec["job"], "--memory", "%db" % (GiB // 2)], calls()
    assert json.load(open(state)) == [], "the job's own container outlived the cleanup"
    # an ad-hoc command for a docker job is a `docker run` without the hub's options, or refused
    reset()
    for adhoc in (["echo", "x"], ["docker", "run", "--memory", "1g", "img"], ["docker", "ps"]):
        rc, out = run("dk", "--", *adhoc)
        assert rc == 4 and out.splitlines()[-1].startswith("REFUSED job dk runs on the docker backend"), (adhoc, out)
    assert calls() == [], calls()
    # posix/windows: as before - no backend_limit, docker never called, cleanup off
    reset()
    rc, out = run("plain")
    rec = hist("plain")
    assert rc == 0 and "backend_limit" not in rec and calls() == [], (rc, out, rec, calls())
    # wsl: argv built by run_job on every OS (the CLI refuses wsl off Windows)
    runner = m._runner()
    err, so = sys.stderr, sys.stdout
    entries, real = [], runner.spawn
    def spy(cmd, cwd, env, limits, *, job, output):   # the ledger entry as the job starts
        assert limits is None, limits   # a wsl job's memory goes to its scope, not the client
        led = pathlib.Path(home, "hub", "ledger", job + ".json")
        entries.append(json.loads(led.read_text(encoding="utf-8")))
        return real(cmd, cwd, env, limits, job=job, output=output)
    runner.spawn = spy
    def job_run(name, env, i):
        os.environ.update(env)
        job = m.resolve_job(data, "o/d", name)
        jid = "h-20260101-00010%d-abcdef" % i
        sys.stderr, sys.stdout = io.StringIO(), io.TextIOWrapper(io.BytesIO())
        try:
            rc = m.run_job(job, ["make", "test"], os.path.join(home, "wl%d.txt" % i), jid, None, time.time(), None, 30)
            said = sys.stderr.getvalue()
        finally:
            sys.stderr, sys.stdout = err, so
        return rc, said, jid
    reset()
    rc, said, wj = job_run("wl", {"FAKE_WSL_SYSTEMD": "on", "WSLENV": "PREV/p"}, 1)
    got = calls()
    unit = "lipok-" + wj
    assert rc == 0, said
    assert got == [["wsl", "-d", "Ubuntu", "--exec", "systemctl", "--user", "show-environment"],
                   ["wsl", "-d", "Ubuntu", "--exec", "systemd-run", "--user", "--scope", "--quiet", "--unit=" + unit,
                    "-p", "MemoryMax=%d" % (GiB // 2), "-p", "CPUQuota=150%", "--", "make", "test"],
                   ["wsl", "-d", "Ubuntu", "--exec", "systemctl", "--user", "stop", unit + ".scope"]], got
    assert "CLEANUP OK stop " + unit + ".scope\n" in said and "limit skipped" not in said, said
    # the job's env and LIPOK_JOB reach the distro: named in WSLENV, after the inherited one
    assert open(os.path.join(fb, "wslenv.txt")).read() == "PREV/p:WLVAR:LIPOK_JOB", open(os.path.join(fb, "wslenv.txt")).read()
    rec = hist("wl")
    assert rec["backend_limit"] == {"backend": "wsl", "distro": "Ubuntu", "memory_bytes": GiB // 2, "cpus": 1.5,
                                    "enforced": True, "unit": unit + ".scope"}, rec
    assert "mem_limit" not in rec and entries[-1]["backend_limit"] == rec["backend_limit"], (rec, entries)
    reset()
    rc, said, wj = job_run("wl", {"FAKE_WSL_SYSTEMD": "off"}, 2)
    got = calls()
    why = "systemctl --user does not answer in Ubuntu (exit 1)"
    assert rc == 0 and got == [["wsl", "-d", "Ubuntu", "--exec", "systemctl", "--user", "show-environment"],
                               ["wsl", "-d", "Ubuntu", "--exec", "make", "test"]], (said, got)
    assert "HUB RUN wsl limit skipped: " + why + "\n" in said and "CLEANUP" not in said, said
    rec = hist("wl")
    assert rec["backend_limit"] == {"backend": "wsl", "distro": "Ubuntu", "memory_bytes": GiB // 2, "cpus": 1.5,
                                    "enforced": False, "skipped": why}, rec
    assert entries[-1]["backend_limit"] == rec["backend_limit"], entries
    # a reaped entry's recovered line keeps the record
    ent = dict(entries[-1], job="h-20260101-000300-abcdef", pid=1)
    got = m.recover_history(pathlib.Path(home, "hub"), ent)
    assert got["recovered"] is True and got["backend_limit"] == rec["backend_limit"], got
    w = subprocess.run([sys.executable, "-I", hub, "why", wj], capture_output=True, text=True, env=dict(os.environ))
    assert "wsl (Ubuntu) limits: memory 0.5 GB, cpus 1.5, skipped: " + why in w.stdout, w.stdout
    # a client that cannot start: the limits are never recorded as enforced
    dj = m.resolve_job(data, "o/d", "dk")
    sys.stderr, sys.stdout = io.StringIO(), io.TextIOWrapper(io.BytesIO())
    try:
        m.run_job(dj, ["no-such-docker-lipok-test", "run", "img"], os.path.join(home, "dkno.txt"),
                  "h-20260101-000400-abcdef", None, time.time(), None, 30)
    finally:
        sys.stderr, sys.stdout = err, so
    rec = hist("dk")
    assert rec["exit"] is None and rec["backend_limit"]["enforced"] is False and "label" not in rec["backend_limit"], rec
    assert rec["backend_limit"]["skipped"].startswith("the job could not start: "), rec
    # stopped before its spawn: nothing ran, so nothing is recorded as enforced either
    ctl = os.path.join(home, "ctl")
    os.makedirs(ctl, exist_ok=True)
    open(os.path.join(ctl, "stop"), "w").close()
    sys.stderr, sys.stdout = io.StringIO(), io.TextIOWrapper(io.BytesIO())
    try:
        m.run_job(dj, ["docker", "run", "img"], os.path.join(home, "dkstop.txt"),
                  "h-20260101-000500-abcdef", ctl, time.time(), None, 30)
    finally:
        sys.stderr, sys.stdout = err, so
    rec = hist("dk")
    assert rec["job"] == "h-20260101-000500-abcdef" and rec["verdict"] == "KILLED", rec
    assert rec["backend_limit"]["enforced"] is False and rec["backend_limit"]["skipped"] == "the job did not start" \
        and "label" not in rec["backend_limit"], rec
    # the CLI: wsl runs on Windows only; there the same argv reaches the fake
    reset()
    rc, out = run("wl", env={"FAKE_WSL_SYSTEMD": "on", "FAKE_WSL_STOP": "5"})
    if os.name == "nt":
        rec = hist("wl")
        assert rc == 0 and calls()[1][4:6] == ["systemd-run", "--user"] and calls()[1][-3:] == ["--", "make", "test"], (out, calls())
        assert rec["backend_limit"]["enforced"] is True, rec
        assert "CLEANUP OK stop lipok-%s.scope: ended already" % rec["job"] in out, out
    else:
        assert rc == 4 and out.splitlines()[-1] == ("REFUSED job wl runs on the wsl backend, which needs wsl.exe "
                                                    "(Windows); this machine's is posix") and calls() == [], (out, calls())
elif check == "config-fixture":
    # <dir>: hub.json rules on parsed data (one break per rule, each refused with its own
    # reason), the resolved job, and load_job on files in <dir> (a home of its own).
    import copy, json, pathlib
    home = pathlib.Path(expected[0])
    spec = importlib.util.spec_from_file_location("lipok", os.path.join(os.path.dirname(path), "lipok.py"))
    L = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(L)   # test-only: the hub itself never imports lipok.py
    assert m.LOCK_NAME.pattern == L.RES_RE, (m.LOCK_NAME.pattern, L.RES_RE)
    for repo in ("o/r", "a.b/c_d-e", "o", "o/r/x", "", "o/r s", "/r", "o/"):
        try:
            L.project_dir(repo); lip = True
        except L.Usage:
            lip = False
        try:
            m.hub_paths(repo, home); hub = True
        except m.Usage:
            hub = False
        assert lip == hub, (repo, lip, hub)
    base = {
        "repo": "o/r", "checkout": "/c", "ci": {"mode": "hybrid", "status_context_prefix": "local/"},
        "daemon_idle_env": {"TOOL_OPTS": "-Dtool.idle={ms}", "OTHER_OPTS": "idle={min}m,{s}s"},
        "jobs": {
            "gate": {"class": "build-gate", "backend": "windows", "cmd": "bash scripts/gate.sh <out>",
                     "resources": ["build-install"], "env": {"TOOL_OPTS": "-Xmx2g", "API_TOKEN": "$API_TOKEN"},
                     "timeout_min": 45, "result": {"exit_code": True, "last_line": "GATE PASS"},
                     "cleanup": {"container_label": True}, "probes": {"tool": "tool --version"},
                     "publish_status": True, "daemon_policy": "idle:3"},
            "quick": {"class": "build-quick", "backend": "posix", "cmd": "sh quick.sh --password %PW%"},
            "bench_1": {"class": "bench", "backend": "posix", "cmd": "b", "resources": ["gpu"],
                        "result": {"last_line": "DONE"}, "daemon_policy": "keep"},
            "vm": {"class": "vm-gate", "backend": "posix", "cmd": "v", "cpu": 2.5, "ws_gb": 0,
                   "pool": None, "daemon_policy": "idle:1",
                   "daemon_idle_env": {"JOB_OPTS": "t={s}"}},
        },
    }
    assert m.check_hub(base, "o/r") == [], m.check_hub(base, "o/r")
    for n in base["jobs"]:
        m.resolve_job(base, "o/r", n)
    g = m.resolve_job(base, "o/r", "gate")
    assert g["vector"] == {"cpu": 4, "ws_gb": 3, "commit_gb": 5, "pool": None, "resources": ["build-install"]}, g
    assert g["env"] == {"TOOL_OPTS": "-Xmx2g -Dtool.idle=180000", "API_TOKEN": "$API_TOKEN",
                        "OTHER_OPTS": "idle=3m,180s"}, g["env"]
    assert g["result"] == {"exit_code": True, "last_line": "GATE PASS"} and g["timeout_min"] == 45
    assert g["cleanup"] == {"container_label": True} and g["probes"] == {"tool": "tool --version"}
    assert g["publish_status"] is True and g["daemon_policy"] == "idle:3" and g["checkout"] == "/c"
    q = m.resolve_job(base, "o/r", "quick")
    assert q["env"] == {} and q["daemon_policy"] == "none" and q["result"] == {"exit_code": True, "last_line": None}, q
    assert q["cleanup"] == {"container_label": False} and q["publish_status"] is False and q["timeout_min"] is None
    b = m.resolve_job(base, "o/r", "bench_1")
    assert b["vector"] == {"cpu": "all", "ws_gb": None, "commit_gb": None, "pool": None,
                           "resources": ["gpu", "machine"]}, b
    assert b["env"] == {} and b["result"] == {"exit_code": False, "last_line": "DONE"}, b
    v = m.resolve_job(base, "o/r", "vm")
    assert v["vector"] == {"cpu": 2.5, "ws_gb": 0, "commit_gb": 5, "pool": None, "resources": []}, v
    assert v["env"] == {"JOB_OPTS": "t=60"}, v["env"]   # the job's table replaces the file's
    # gate_daemon_default: off when absent. A gate-class job that declares no daemon_policy keeps
    # none although the file has a daemon_idle_env table (pinned: no change without the key).
    assert m.GATE_CLASSES == ("heavy-emulator", "build-gate", "vm-gate"), m.GATE_CLASSES
    gd = copy.deepcopy(base)
    gd["jobs"].update({
        "g2": {"class": "build-gate", "backend": "posix", "cmd": "g"},
        "emu": {"class": "heavy-emulator", "backend": "posix", "cmd": "e"},
        "vm2": {"class": "vm-gate", "backend": "posix", "cmd": "v", "pool": None},
        "vmown": {"class": "vm-gate", "backend": "posix", "cmd": "v", "pool": None,
                  "daemon_idle_env": {"JOB_OPTS": "t={s}"}},
        "q2": {"class": "build-quick", "backend": "posix", "cmd": "q"},
        "off": {"class": "office", "backend": "posix", "cmd": "o"},
        "bn": {"class": "bench", "backend": "posix", "cmd": "b"},
        "gnone": {"class": "build-gate", "backend": "posix", "cmd": "g", "daemon_policy": "none"}})
    assert m.check_hub(gd, "o/r") == [], m.check_hub(gd, "o/r")
    pol = lambda d, n: (lambda r: (r["daemon_policy"], r["daemon_default"], r["env"]))(m.resolve_job(d, "o/r", n))
    for n in ("g2", "emu", "vm2", "vmown", "q2", "off", "bn", "gnone"):
        assert pol(gd, n) == ("none", False, {}), (n, pol(gd, n))
    assert pol(gd, "gate")[:2] == ("idle:3", False) and pol(gd, "bench_1")[:2] == ("keep", False)
    # with the key: the gate classes that declare nothing take it, with the idle table filled in
    gd["gate_daemon_default"] = "idle:5"
    assert m.check_hub(gd, "o/r") == [], m.check_hub(gd, "o/r")
    filled = {"TOOL_OPTS": "-Dtool.idle=300000", "OTHER_OPTS": "idle=5m,300s"}
    for n in ("g2", "emu", "vm2"):
        assert pol(gd, n) == ("idle:5", True, filled), (n, pol(gd, n))
    assert pol(gd, "vmown") == ("idle:5", True, {"JOB_OPTS": "t=300"}), pol(gd, "vmown")   # its own table
    for n in ("q2", "off", "bn", "gnone"):   # not a gate class, or it declares its own (none)
        assert pol(gd, n) == ("none", False, {}), (n, pol(gd, n))
    assert pol(gd, "gate") == ("idle:3", False, g["env"]) and pol(gd, "bench_1") == ("keep", False, {})
    assert pol(gd, "vm") == ("idle:1", False, {"JOB_OPTS": "t=60"})
    lines = m._config_lines({"hub": "h", "machine": None, "reasons": [], "ok": True,
                             "jobs": {n: m.resolve_job(gd, "o/r", n) for n in ("g2", "gnone")}})
    assert "daemon idle:5 (gate_daemon_default)" in lines[2] and lines[3].endswith("daemon none"), lines
    # the key needs a daemon_idle_env table: per job that takes it, or once when none does
    mini = {"repo": "o/r", "gate_daemon_default": "idle:5",
            "jobs": {"g": {"class": "build-gate", "backend": "posix", "cmd": "g"}}}
    assert m.check_hub(mini, "o/r") == [
        "jobs.g: gate_daemon_default idle:5 applies to this build-gate job (it declares no daemon_policy) "
        "and needs a daemon_idle_env table (the job's or the file's)"], m.check_hub(mini, "o/r")
    mini["jobs"]["g"]["daemon_idle_env"] = {"X": "{s}"}
    assert m.check_hub(mini, "o/r") == [] and pol(mini, "g") == ("idle:5", True, {"X": "300"})
    mini["jobs"] = {"g": {"class": "build-gate", "backend": "posix", "cmd": "g", "daemon_policy": "none"},
                    "q": {"class": "build-quick", "backend": "posix", "cmd": "q"}}
    assert m.check_hub(mini, "o/r") == [
        "gate_daemon_default: idle:5 needs a daemon_idle_env table: the file's, or the own table of "
        "each gate job that takes it (none does)"], m.check_hub(mini, "o/r")
    mini["jobs"]["q"]["daemon_idle_env"] = {"X": "{min}"}   # a table no job of the key uses
    assert len(m.check_hub(mini, "o/r")) == 1, m.check_hub(mini, "o/r")
    del mini["jobs"]["q"]["daemon_idle_env"]
    mini["daemon_idle_env"] = {"X": "{min}"}
    assert m.check_hub(mini, "o/r") == [] and pol(mini, "g") == ("none", False, {})
    # mem_limit: off when absent; "auto" is commit_gb (the job's, else the class's) plus the margin
    # (mem_limit_margin_gb, default 2); a number is GB; resolved to whole bytes
    GiB = 1024 ** 3
    assert m.MEM_MARGIN_GB == 2
    assert all(m.resolve_job(base, "o/r", n)["mem_limit_bytes"] is None for n in base["jobs"])
    ml = copy.deepcopy(base)
    ml["jobs"]["gate"]["mem_limit"] = "auto"
    ml["jobs"]["vm"].update(mem_limit="auto", commit_gb=1.5)
    ml["jobs"]["quick"]["mem_limit"] = 0.0625
    ml["jobs"]["bench_1"]["mem_limit"] = 3
    assert m.check_hub(ml, "o/r") == [], m.check_hub(ml, "o/r")
    got = {n: m.resolve_job(ml, "o/r", n)["mem_limit_bytes"] for n in ml["jobs"]}
    assert got == {"gate": 7 * GiB, "vm": int(3.5 * GiB), "quick": 64 * 2**20, "bench_1": 3 * GiB}, got
    ml["mem_limit_margin_gb"] = 0.5
    assert m.check_hub(ml, "o/r") == [] and m.resolve_job(ml, "o/r", "gate")["mem_limit_bytes"] == int(5.5 * GiB)
    ml["mem_limit_margin_gb"] = 0
    assert m.check_hub(ml, "o/r") == [] and m.resolve_job(ml, "o/r", "gate")["mem_limit_bytes"] == 5 * GiB
    assert type(m.resolve_job(ml, "o/r", "vm")["mem_limit_bytes"]) is int
    ml["jobs"]["quick"]["mem_limit"] = 2 ** -10   # exactly 1 MiB: the floor itself passes
    assert m.check_hub(ml, "o/r") == [] and m.resolve_job(ml, "o/r", "quick")["mem_limit_bytes"] == 2 ** 20
    # docker and wsl: the backend choice is the opt-in; posix and windows jobs carry no backend
    # limits; a docker or wsl job's memory is its mem_limit, else its ws_gb; cpus the vector's
    assert all(m.resolve_job(base, "o/r", n)["backend_limits"] is None and m.resolve_job(base, "o/r", n)["distro"] is None
               for n in base["jobs"])
    be = copy.deepcopy(base)
    be["jobs"].update({
        "dk": {"class": "build-gate", "backend": "docker", "cmd": "docker run --rm -e X=1 -v a:/b --label team=x img:1 make --memory 2g -m 1"},
        "dkauto": {"class": "build-gate", "backend": "docker", "cmd": "/usr/bin/docker run img", "mem_limit": "auto", "cpu": 1.5},
        "dkbench": {"class": "bench", "backend": "docker", "cmd": "docker.exe run -it img"},
        "dkzero": {"class": "office", "backend": "docker", "cmd": "docker run -- img", "ws_gb": 0},
        "wl": {"class": "vm-gate", "backend": "wsl", "distro": "Ubuntu-24.04", "cmd": "make test"},
        "wlmem": {"class": "office", "backend": "wsl", "distro": "deb", "cmd": "x", "mem_limit": 0.5}})
    assert m.check_hub(be, "o/r") == [], m.check_hub(be, "o/r")
    got = {n: m.resolve_job(be, "o/r", n)["backend_limits"] for n in ("dk", "dkauto", "dkbench", "dkzero", "wl", "wlmem")}
    assert got == {"dk": {"memory_bytes": 3 * GiB, "cpus": 4}, "dkauto": {"memory_bytes": 7 * GiB, "cpus": 1.5},
                   "dkbench": {"memory_bytes": None, "cpus": None}, "dkzero": {"memory_bytes": None, "cpus": 1},
                   "wl": {"memory_bytes": 4 * GiB, "cpus": 4}, "wlmem": {"memory_bytes": GiB // 2, "cpus": 1}}, got
    assert m.resolve_job(be, "o/r", "wl")["distro"] == "Ubuntu-24.04" and m.resolve_job(be, "o/r", "dkauto")["mem_limit_bytes"] == 7 * GiB
    # the options the hub owns are read before the image only; the job's own others pass
    own = lambda c: m.docker_owned_options(c.split())
    assert own("docker run img --memory 2g --cpus 1 -m 1 -l lipok.job=x") == []
    assert own("docker run --label other=1 -l team -e M=1 img") == []
    assert own("docker run -e X --memory 1g img") == ["--memory"]
    assert own("docker run --memory") == ["--memory"]   # no image: every word is an option
    assert own("docker run -m1g --cpus 2 --label lipok.job=a img") == ["-m", "--cpus", "--label lipok.job"]
    assert own("docker run -- --memory img") == []
    assert own("docker run --name n -itm 1g img") == ["-m"]
    # a negative number is a value: the option after it is still read
    assert own("docker run --memory-swap -1 --memory 1g img") == ["--memory"]
    assert own("docker run --memory-swap -1 -m 1g img") == ["-m"]
    assert m._container_run("--memory-swap -1 img x".split())[3] == "img"
    v4 = copy.deepcopy(base); v4["jobs"]["gate"]["timeout_min"] = 5.0
    assert m.check_hub(v4, "o/r") == [] and type(m.resolve_job(v4, "o/r", "gate")["timeout_min"]) is int
    v2 = copy.deepcopy(base); del v2["jobs"]["vm"]["pool"]
    assert m.resolve_job(v2, "o/r", "vm")["vector"]["pool"] == "wsl-vm"
    # every class resolves, and only the class names of the architecture exist
    assert sorted(m.CLASSES) == sorted(["heavy-emulator", "build-gate", "build-quick", "office", "vm-gate", "bench"])
    def J(**kw):
        return lambda d: d["jobs"]["gate"].update(kw)
    def drop(k):
        return lambda d: d["jobs"]["gate"].pop(k)
    def top(**kw):
        return lambda d: d.update(kw)
    cases = [  # (name, mutation, a substring of the one reason expected)
        ("top-unknown", top(extra=1), "unknown key 'extra'"),
        ("repo-other", top(repo="o/x"), "repo: 'o/x' is not o/r"),
        ("checkout-empty", top(checkout=""), "checkout: a one-line path"),
        ("ci-type", top(ci=[]), "ci: an object"),
        ("ci-mode", top(ci={"mode": "cloud"}), "ci.mode: 'cloud'"),
        ("ci-key", top(ci={"mode": "hybrid", "x": 1}), "ci: unknown key 'x'"),
        ("ci-prefix", top(ci={"status_context_prefix": ""}), "ci.status_context_prefix"),
        ("jobs-empty", top(jobs={}), "jobs: an object with at least one job"),
        ("jobs-list", top(jobs=[]), "jobs: an object with at least one job"),
        ("job-name", lambda d: d["jobs"].update({"a/b": d["jobs"]["quick"]}), "jobs.a/b: a job name"),
        ("job-type", lambda d: d["jobs"].update({"x": "cmd"}), "jobs.x: an object"),
        ("job-key", J(prio=1), "jobs.gate: unknown key 'prio'"),
        ("class", J(**{"class": "huge"}), "jobs.gate.class: 'huge' is not a class"),
        ("class-missing", drop("class"), "jobs.gate.class: None is not a class"),
        ("class-list", J(**{"class": ["x"]}), "jobs.gate.class: a list is not a class"),
        ("class-object", J(**{"class": {}}), "jobs.gate.class: an object is not a class"),
        ("backend", J(backend="vms"), "jobs.gate.backend: 'vms' is not a backend"),
        ("backend-later", J(backend="gha"), "jobs.gate.backend: gha is not built yet"),
        ("docker-not-run", J(backend="docker"), "jobs.gate.cmd: the docker backend runs `docker run ...`; this cmd does not start with it"),
        ("docker-pull", J(backend="docker", cmd="docker pull img"), "the docker backend runs `docker run ...`"),
        ("docker-alone", J(backend="docker", cmd="docker"), "the docker backend runs `docker run ...`"),
        ("docker-memory", J(backend="docker", cmd="docker run --rm --memory 2g img"), "jobs.gate.cmd: --memory is set by the hub for a docker job"),
        ("docker-memory-eq", J(backend="docker", cmd="docker run --memory=2g img"), "--memory is set by the hub"),
        ("docker-m", J(backend="docker", cmd="docker run -m 2g img"), "jobs.gate.cmd: -m is set by the hub"),
        ("docker-m-group", J(backend="docker", cmd="docker run -itm2g img"), "-m is set by the hub"),
        ("docker-cpus", J(backend="docker", cmd="docker run --cpus=2 img"), "--cpus is set by the hub"),
        ("docker-cpu-quota", J(backend="docker", cmd="docker run --cpu-quota 50000 img"), "--cpu-quota is set by the hub"),
        ("docker-label", J(backend="docker", cmd="docker run --label lipok.job=x img"), "--label lipok.job is set by the hub"),
        ("docker-label-eq", J(backend="docker", cmd="docker run --label=lipok.job img"), "--label lipok.job is set by the hub"),
        ("docker-label-l", J(backend="docker", cmd="docker run -l lipok.job=x img"), "-l lipok.job is set by the hub"),
        ("docker-split", J(backend="docker", cmd="docker run 'img"), "jobs.gate.cmd: cannot be split"),
        ("docker-mem-floor", J(backend="docker", cmd="docker run img", mem_limit=0.004), "jobs.gate: the docker memory limit comes to 4294967 bytes (mem_limit, else ws_gb); docker takes at least 6 MiB"),
        ("docker-ws-floor", J(backend="docker", cmd="docker run img", ws_gb=0.001), "docker takes at least 6 MiB"),
        ("wsl-no-distro", J(backend="wsl"), "jobs.gate.distro: the wsl backend needs a distro name (letters, digits, '.', '_' and '-'), not None"),
        ("wsl-bad-distro", J(backend="wsl", distro="a b"), "jobs.gate.distro: the wsl backend needs a distro name"),
        ("wsl-distro-dot", J(backend="wsl", distro=".x"), "jobs.gate.distro: the wsl backend needs a distro name"),
        ("wsl-distro-type", J(backend="wsl", distro=["U"]), "jobs.gate.distro: the wsl backend needs a distro name"),
        ("distro-not-wsl", J(distro="Ubuntu"), "jobs.gate.distro: only a wsl job names a distro"),
        ("backend-missing", drop("backend"), "jobs.gate.backend: None"),
        ("cmd-missing", drop("cmd"), "jobs.gate.cmd: a one-line command, not null"),
        ("cmd-lines", J(cmd="a\nb"), "jobs.gate.cmd: a one-line command, not a string with a line break"),
        ("cmd-secret-eq", J(cmd="run --token=abc123"), "jobs.gate.cmd: looks like a secret (token is given a literal value)"),
        ("cmd-secret-d", J(cmd="run -Ddb.password=hunter2"), "looks like a secret (db.password is given"),
        ("cmd-secret-sep", J(cmd="run --api-key abc"), "looks like a secret (--api-key is given"),
        ("cmd-secret-shape", J(cmd="run ghp_" + "a" * 36), "looks like a secret (a value shaped like a token"),
        ("cmd-secret-url", J(cmd="git clone https://u:p4ss@host/r"), "a URL password"),
        ("cmd-secret-env", J(cmd="GITHUB_TOKEN=xyz run"), "GITHUB_TOKEN is given a literal value"),
        ("res-type", J(resources="a"), "jobs.gate.resources: a list of lock names"),
        ("res-name", J(resources=["Build"]), "jobs.gate.resources: 'Build' is not a lock name"),
        ("res-dash", J(resources=["-a"]), "jobs.gate.resources: '-a' is not a lock name"),
        ("res-int", J(resources=[1]), "jobs.gate.resources: 1 is not a lock name"),
        ("res-twice", J(resources=["a", "a"]), "jobs.gate.resources: a name is listed twice"),
        ("res-machine", J(resources=["machine"]), "jobs.gate.resources: machine is reserved for the bench class"),
        ("env-type", J(env=["A=1"]), "jobs.gate.env: an object"),
        ("env-name", J(env={"1A": "x"}), "jobs.gate.env: '1A' is not an environment variable name"),
        ("env-value", J(env={"A": 1}), "jobs.gate.env.A: a one-line string"),
        ("env-lines", J(env={"A": "x\ny"}), "jobs.gate.env.A: a one-line string"),
        ("env-case", J(env={"Lang": "a", "LANG": "b"}), "jobs.gate.env: two names differ only in case"),
        ("idle-case", top(daemon_idle_env={"X": "{ms}", "x": "{s}"}), "daemon_idle_env: two names differ only in case"),
        ("idle-null", top(daemon_idle_env=None), "daemon_idle_env: an object of NAME: template, not null"),
        ("timeout-token", J(timeout_min="ghp_" + "a" * 36), "jobs.gate.timeout_min: a whole number of minutes in 1..10080, not a string of 40 characters"),
        ("ci-mode-long", top(ci={"mode": "x" * 61}), "ci.mode: a string of 61 characters"),
        ("timeout-list-token", J(timeout_min=["ghp_" + "a" * 36]), "jobs.gate.timeout_min: a whole number of minutes in 1..10080, not a list"),
        ("publish-object", J(publish_status={"k": "ghp_" + "a" * 36}), "jobs.gate.publish_status: true or false, not an object"),
        ("job-name-break", lambda d: d["jobs"].update({"a\nCONFIG OK": d["jobs"]["quick"]}), "jobs.a\\nCONFIG OK: a job name"),
        ("cmd-nel", J(cmd="a" + chr(0x85) + "b"), "jobs.gate.cmd: a one-line command, not a string with a line break"),
        ("cmd-trailing-break", J(cmd="make test\n"), "jobs.gate.cmd: a one-line command, not a string with a line break"),
        ("last-line-trailing-break", J(result={"exit_code": True, "last_line": "GATE PASS\n"}), "jobs.gate.result.last_line"),
        ("env-trailing-break", J(env={"A": "v\r\n"}), "jobs.gate.env.A: a one-line string"),
        ("env-idle-case", J(env={"Tool_Opts": "-Xmx1g"}), "jobs.gate.env.Tool_Opts: differs only in case from the idle table's TOOL_OPTS"),
        ("checkout-secret", top(checkout="https://u:hunter2@host/x"), "checkout: looks like a secret"),
        ("prefix-secret", top(ci={"status_context_prefix": "ghp_" + "a" * 36}), "ci.status_context_prefix: looks like a secret"),
        ("cmd-secret-pwd", J(cmd="MYSQL_PWD=abc x"), "MYSQL_PWD is given a literal value"),
        ("policy-digits", J(daemon_policy="idle:" + "9" * 5000), "jobs.gate.daemon_policy: none, keep or idle:<min>, not a string of 5005 characters"),
        ("env-secret-name", J(env={"DB_PASSWORD": "hunter2"}), "jobs.gate.env.DB_PASSWORD: looks like a secret (a secret's name"),
        ("env-secret-value", J(env={"OPTS": "-Dapi_key=abc"}), "jobs.gate.env.OPTS: looks like a secret (api_key"),
        ("timeout-0", J(timeout_min=0), "jobs.gate.timeout_min: a whole number of minutes in 1..10080, not 0"),
        ("timeout-big", J(timeout_min=10081), "not 10081"),
        ("timeout-frac", J(timeout_min=1.5), "not 1.5"),
        ("timeout-bool", J(timeout_min=True), "not True"),
        ("timeout-str", J(timeout_min="45"), "not '45'"),
        ("result-type", J(result="GATE PASS"), "jobs.gate.result: an object"),
        ("result-key", J(result={"exit_code": True, "line": "x"}), "jobs.gate.result: unknown key 'line'"),
        ("result-exit", J(result={"exit_code": "yes"}), "jobs.gate.result.exit_code: true or false"),
        ("result-line", J(result={"exit_code": True, "last_line": ""}), "jobs.gate.result.last_line"),
        ("result-none", J(result={"exit_code": False}), "jobs.gate.result: names no signal"),
        ("result-empty", J(result={}), "jobs.gate.result: names no signal"),
        ("cleanup-type", J(cleanup=True), "jobs.gate.cleanup: an object"),
        ("cleanup-key", J(cleanup={"label": True}), "jobs.gate.cleanup: unknown key 'label'"),
        ("cleanup-value", J(cleanup={"container_label": "lipok.job"}), "jobs.gate.cleanup.container_label"),
        ("probes-type", J(probes=["x"]), "jobs.gate.probes: an object"),
        ("probes-name", J(probes={"a b": "x"}), "jobs.gate.probes: 'a b' is not a probe name"),
        ("probes-value", J(probes={"a": ""}), "jobs.gate.probes.a: a one-line command"),
        ("probes-secret", J(probes={"a": "t --secret=s3"}), "jobs.gate.probes.a: looks like a secret"),
        ("publish", J(publish_status="yes"), "jobs.gate.publish_status: true or false"),
        ("cpu-0", J(cpu=0), "jobs.gate.cpu: a number above 0, at most 1024, not 0"),
        ("cpu-big", J(cpu=1025), "jobs.gate.cpu"),
        ("cpu-all", J(cpu="all"), "jobs.gate.cpu"),
        ("ws-neg", J(ws_gb=-1), "jobs.gate.ws_gb: a number in 0..4096, not -1"),
        ("commit-big", J(commit_gb=4097), "jobs.gate.commit_gb"),
        ("commit-nan", J(commit_gb=float("nan")), "jobs.gate.commit_gb"),
        ("commit-inf", J(commit_gb=float("inf")), "jobs.gate.commit_gb"),
        ("pool", J(pool="Wsl VM"), "jobs.gate.pool"),
        ("policy", J(daemon_policy="idle"), "jobs.gate.daemon_policy: none, keep or idle:<min>, not 'idle'"),
        ("policy-type", J(daemon_policy=None), "jobs.gate.daemon_policy: none, keep or idle:<min>, not None"),
        ("policy-0", J(daemon_policy="idle:0"), "jobs.gate.daemon_policy: idle minutes in 1..1440, not 0"),
        ("policy-big", J(daemon_policy="idle:1441"), "idle minutes in 1..1440, not 1441"),
        ("policy-no-table", top(daemon_idle_env=None), "jobs.gate.daemon_policy: idle:3 needs a daemon_idle_env table"),
        ("gdd-word", top(gate_daemon_default="idle"), "gate_daemon_default: idle:<min> with minutes in 1..1440, not 'idle'"),
        ("gdd-0", top(gate_daemon_default="idle:0"), "gate_daemon_default: idle:<min> with minutes in 1..1440, not 'idle:0'"),
        ("gdd-big", top(gate_daemon_default="idle:1441"), "not 'idle:1441'"),
        ("gdd-keep", top(gate_daemon_default="keep"), "gate_daemon_default: idle:<min> with minutes in 1..1440, not 'keep'"),
        ("gdd-none", top(gate_daemon_default="none"), "not 'none'"),
        ("gdd-type", top(gate_daemon_default=5), "gate_daemon_default: idle:<min> with minutes in 1..1440, not 5"),
        ("gdd-no-table", lambda d: (d.update(gate_daemon_default="idle:5"), d.pop("daemon_idle_env"),
                                    d["jobs"]["gate"].pop("daemon_policy")),
         "jobs.gate: gate_daemon_default idle:5 applies to this build-gate job (it declares no daemon_policy) and needs a daemon_idle_env table"),
        ("gdd-env-case", lambda d: (d.update(gate_daemon_default="idle:5"), d["jobs"]["gate"].pop("daemon_policy"),
                                    d["jobs"]["gate"].update(env={"Tool_Opts": "-Xmx1g"})),
         "jobs.gate.env.Tool_Opts: differs only in case from the idle table's TOOL_OPTS"),
        ("idle-type", top(daemon_idle_env={}), "daemon_idle_env: an object of NAME: template, not an empty object"),
        ("idle-name", top(daemon_idle_env={"1X": "{ms}"}), "daemon_idle_env: '1X' is not an environment variable name"),
        ("idle-value", top(daemon_idle_env={"X": 3}), "daemon_idle_env.X: a one-line string, not int"),
        ("idle-mark", top(daemon_idle_env={"X": "-Dt={hours}"}), "daemon_idle_env.X: placeholders are {min}, {s} and {ms} only"),
        ("idle-none", top(daemon_idle_env={"X": "-Dt=5"}), "daemon_idle_env.X: names no placeholder"),
        ("idle-secret", top(daemon_idle_env={"X": "--token=a {ms}"}), "daemon_idle_env.X: looks like a secret"),
        ("idle-job", lambda d: d["jobs"]["vm"].update(daemon_idle_env={"X": "-Dt=5"}), "jobs.vm.daemon_idle_env.X: names no placeholder"),
        ("mem-0", J(mem_limit=0), 'jobs.gate.mem_limit: "auto" or a number of GB, at least 1 MiB and at most 4096, not 0'),
        ("mem-neg", J(mem_limit=-1), "jobs.gate.mem_limit: \"auto\" or a number of GB, at least 1 MiB and at most 4096, not -1"),
        ("mem-big", J(mem_limit=4097), "jobs.gate.mem_limit: \"auto\" or a number of GB, at least 1 MiB and at most 4096, not 4097"),
        ("mem-str", J(mem_limit="8"), "jobs.gate.mem_limit: \"auto\" or a number of GB, at least 1 MiB and at most 4096, not '8'"),
        ("mem-case", J(mem_limit="AUTO"), "not 'AUTO'"),
        ("mem-bool", J(mem_limit=True), "jobs.gate.mem_limit: \"auto\" or a number of GB, at least 1 MiB and at most 4096, not True"),
        ("mem-under-mib", J(mem_limit=0.0009), "not 0.0009"),
        ("mem-auto-big", lambda d: (d["jobs"]["gate"].update(mem_limit="auto", commit_gb=4096), d.update(mem_limit_margin_gb=1)),
         "jobs.gate.mem_limit: auto comes to 4097 GB (commit_gb plus mem_limit_margin_gb), not between 1 MiB and 4096 GB"),
        ("mem-null", J(mem_limit=None), "not None"),
        ("mem-list", J(mem_limit=[8]), "jobs.gate.mem_limit"),
        ("mem-nan", J(mem_limit=float("nan")), "jobs.gate.mem_limit"),
        ("mem-inf", J(mem_limit=float("inf")), "jobs.gate.mem_limit"),
        ("mem-tiny", J(mem_limit=1e-12), "jobs.gate.mem_limit"),
        ("mem-auto-bench", lambda d: d["jobs"]["bench_1"].update(mem_limit="auto"),
         "jobs.bench_1.mem_limit: auto is the job's commit_gb plus mem_limit_margin_gb, and its commit_gb is null (class bench): give a number of GB"),
        ("mem-auto-zero", lambda d: (d["jobs"]["gate"].update(mem_limit="auto", commit_gb=0), d.update(mem_limit_margin_gb=0)),
         "jobs.gate.mem_limit: auto comes to 0 GB"),
        ("margin-neg", top(mem_limit_margin_gb=-1), "mem_limit_margin_gb: a number of GB in 0..4096, not -1"),
        ("margin-str", top(mem_limit_margin_gb="2"), "mem_limit_margin_gb: a number of GB in 0..4096, not '2'"),
        ("margin-null", top(mem_limit_margin_gb=None), "mem_limit_margin_gb: a number of GB in 0..4096, not None"),
        ("margin-big", top(mem_limit_margin_gb=4097), "mem_limit_margin_gb"),
    ]
    names = set()
    for name, mut, want in cases:
        assert name not in names, name
        names.add(name)
        d = copy.deepcopy(base)
        if name == "policy-no-table":
            d.pop("daemon_idle_env")
        else:
            mut(d)
        got = m.check_hub(d, "o/r")
        hits = [r for r in got if want in r]
        assert all(len(r.splitlines()) == 1 and r.isprintable() for r in got), (name, got)
        assert not any("ghp_" in r for r in got), (name, got)
        assert hits, (name, want, got)
        assert len(got) == 1, (name, got)   # one break, one reason
        for secret in ("abc123", "hunter2", "p4ss", "xyz", "s3"):
            assert not any(secret in r for r in got if "secret" in r), (name, got)
    assert m.check_hub([], "o/r") == ["hub.json: a JSON object, not list"]
    # references pass: $VAR, ${VAR}, %VAR%, <placeholder>; plain words with secret names do not trip
    for ok in ("run --token=$T", "run --token ${T}", "run --password %P%", "run --api-key <key>",
               "keytool -list", "bash tokens.sh", "pass --help", "x --token -v", "x --token",
               "git -c credential.helper=store fetch", "docker login --password-stdin host",
               "x --token-file /run/t", 'x --token "$(cat f)"', "x --token=${T:-x}", "x --token=$env:T",
               "x secret:read", "PWD=/w x", "TOKENIZERS_PARALLELISM=false x", "x --pwd=/w", "x --maxtoken=4096",
               "git clone https://x-access-token:${GH_TOKEN}@host/r", "curl https://$U:$P@h/x"):
        assert m.secret_findings(ok) == [], (ok, m.secret_findings(ok))
    # the secret value never appears in a reason
    for bad in ("run --token=abc123", "run -Ddb.password=hunter2", "SECRET=s3cr3t x"):
        got = m.secret_findings(bad)
        assert got and not any(v in r for r in got for v in ("abc123", "hunter2", "s3cr3t")), (bad, got)
    # machine.json
    mach = {"cpu": 9, "ws_gb": 16, "commit_gb": 30, "guard": {"min_available_gb": 3, "max_commit_pct": 85},
            "pools": {"wsl-vm": {"ws_gb": 10}}, "priorities": ["interactive", "gate"], "starvation_min": 20}
    assert m.check_machine(mach, ["wsl-vm"]) == [], m.check_machine(mach, ["wsl-vm"])
    assert m.check_machine({"cpu": 1, "ws_gb": 1, "commit_gb": 1}) == []
    def M(**kw):
        return lambda d: d.update(kw)
    mcases = [
        ("m-key", M(gpu=1), "machine.json: unknown key 'gpu'"),
        ("m-cpu-0", M(cpu=0), "machine.json cpu: a number above 0"),
        ("m-cpu-missing", lambda d: d.pop("cpu"), "machine.json cpu: a number above 0, at most 1024, not None"),
        ("m-ws-str", M(ws_gb="16"), "machine.json ws_gb"),
        ("m-commit-neg", M(commit_gb=-1), "machine.json commit_gb"),
        ("m-commit-nan", M(commit_gb=float("nan")), "machine.json commit_gb"),
        ("m-guard-type", M(guard=[]), "machine.json guard: an object"),
        ("m-guard-key", M(guard={"x": 1}), "machine.json guard: unknown key 'x'"),
        ("m-guard-avail", M(guard={"min_available_gb": -1}), "machine.json guard.min_available_gb"),
        ("m-guard-pct", M(guard={"max_commit_pct": 101}), "machine.json guard.max_commit_pct"),
        ("m-guard-pct-0", M(guard={"max_commit_pct": 0}), "machine.json guard.max_commit_pct"),
        ("m-pools-type", M(pools=[]), "machine.json pools: an object"),
        ("m-pool-name", lambda d: d["pools"].update({"Big VM": {"ws_gb": 1}}), "machine.json pools: 'Big VM' is not a pool name"),
        ("m-pool-empty", lambda d: d["pools"].update({"p": {}}), "machine.json pools.p: an object"),
        ("m-pool-key", lambda d: d["pools"].update({"p": {"disk": 1}}), "machine.json pools.p: unknown key 'disk'"),
        ("m-pool-0", lambda d: d["pools"].update({"p": {"ws_gb": 0}}), "machine.json pools.p.ws_gb"),
        ("m-pool-used", lambda d: d["pools"].pop("wsl-vm"), "machine.json pools: no pool 'wsl-vm', which a job runs in"),
        ("m-prio-type", M(priorities="gate"), "machine.json priorities"),
        ("m-prio-empty", M(priorities=[]), "machine.json priorities"),
        ("m-prio-twice", M(priorities=["a", "a"]), "machine.json priorities"),
        ("m-starve-0", M(starvation_min=0), "machine.json starvation_min"),
        ("m-starve-frac", M(starvation_min=2.5), "machine.json starvation_min"),
    ]
    for name, mut, want in mcases:
        d = copy.deepcopy(mach)
        mut(d)
        got = m.check_machine(d, ["wsl-vm"])
        assert len(got) == 1 and want in got[0], (name, want, got)
    assert m.check_machine([], ()) == ["machine.json: a JSON object, not list"]
    # load_job on files under <dir>
    pdir = home / "projects" / "o-r"
    pdir.mkdir(parents=True, exist_ok=True)
    try:
        m.load_job("o/r", "gate", home); raise AssertionError("no hub.json loaded")
    except m.ConfigNotFound as e:
        assert str(e).startswith("NO HUB CONFIG ") and str(e).endswith("projects/o-r/hub.json"), e
    (pdir / "hub.json").write_bytes(b"\xef\xbb\xbf" + json.dumps(base).encode())   # a BOM is allowed
    assert m.load_job("o/r", "gate", home) == g
    assert m.load_job("o/r", "quick", str(home)) == q
    try:
        m.load_job("o/r", "nojob", home); raise AssertionError("a missing job loaded")
    except m.ConfigNotFound as e:
        assert str(e).startswith("NO JOB nojob in "), e
    try:
        m.load_job("o r", "gate", home); raise AssertionError("a bad repo loaded")
    except m.Usage:
        pass
    try:
        m.load_job("o/r", ["x"], home); raise AssertionError("a list as job name loaded")
    except m.Usage:
        pass
    import time as _t
    fold = home / "projects" / "o-f" / "hub.json"
    fold.mkdir(parents=True)
    t0 = _t.time()
    try:
        m.load_job("o/f", "gate", home); raise AssertionError("a folder loaded")
    except IsADirectoryError:
        assert _t.time() - t0 < 2, _t.time() - t0   # at once, not after the PermissionError retries
    bad = copy.deepcopy(base); bad["jobs"]["quick"]["timeout_min"] = 0
    (pdir / "hub.json").write_text(json.dumps(bad), encoding="utf-8")
    try:
        m.load_job("o/r", "gate", home); raise AssertionError("an invalid file loaded")
    except m.ConfigInvalid as e:   # another job's error refuses the whole file
        assert len(e.reasons) == 1 and "jobs.quick.timeout_min" in e.reasons[0], e.reasons
    (pdir / "hub.json").write_text("{nope", encoding="utf-8")
    try:
        m.load_job("o/r", "gate", home); raise AssertionError("broken JSON loaded")
    except m.ConfigInvalid as e:
        assert e.reasons[0].startswith("hub.json: not valid JSON"), e.reasons
    for raw, why in (('{"repo": "o/r", "repo": "o/r"}', "duplicate key 'repo'"), ("[" * 100000, "RecursionError")):
        (pdir / "hub.json").write_text(raw, encoding="utf-8")
        try:
            m.load_job("o/r", "gate", home); raise AssertionError("loaded: " + why)
        except m.ConfigInvalid as e:
            assert e.reasons[0].startswith("hub.json: not valid JSON") and why in e.reasons[0], e.reasons
    (pdir / "hub.json").write_bytes(b'{"repo": "o/r", "x": "\xff"}')
    try:
        m.load_job("o/r", "gate", home); raise AssertionError("non-UTF-8 loaded")
    except m.ConfigInvalid as e:
        assert e.reasons[0].startswith("hub.json: not valid JSON"), e.reasons
elif check == "admit-fixture":
    # <dir>: the pieces of admission on files in <dir> (a home of its own): who is provably dead,
    # what survey() lets admission reap or drop, reap() itself, the fit, the line, admit.lock's
    # owner token and takeover, and recovered history lines.
    import json, pathlib, subprocess, time
    home = pathlib.Path(os.path.abspath(expected[0]))
    os.environ["LIPOK_HOME"] = str(home)
    L, R, sp = m._lipok(), m._runner(), m.pid_space()
    sleep = [sys.executable, "-c", "import time; time.sleep(60)"]
    live = subprocess.Popen(sleep)
    gone = subprocess.Popen(sleep)
    gone_start = R.process_start(gone.pid)
    gone.kill(); gone.wait()
    try:
        live_start = R.process_start(live.pid)
        assert live_start is not None and gone_start is not None
        now = time.time()
        old, fresh = m._iso(now - 600), m._iso(now)

        def entry(job, owner, start, pid=None, pstart=None, hb=old, space=sp, **k):
            return dict({"schema": 1, "job": job, "repo": "o/r", "job_name": "j", "class": "office",
                         "vector": {"cpu": 1, "ws_gb": 1, "commit_gb": 1, "pool": None, "resources": []},
                         "owner": {"pid": owner, "pid_start": start}, "pid": pid, "pid_start": pstart,
                         "started": old, "heartbeat": hb, "admitted": True, "pid_space": space,
                         "locks": []}, **k)
        dead = lambda m_: m.entry_dead(m_, R, sp)
        # proof: owner gone (and, once spawned, the job's root too); unknown is never dead
        assert dead(entry("a", gone.pid, gone_start))
        assert dead(entry("a", live.pid, live_start + 1))                    # pid reused
        assert not dead(entry("a", live.pid, live_start))                    # alive
        assert not dead(entry("a", gone.pid, gone_start, space="nt elsewhere"))
        assert not dead(entry("a", live.pid, None))                          # start unknown
        assert not dead(entry("a", live.pid, -1))
        assert not dead(entry("a", gone.pid, gone_start, live.pid, live_start))   # its job runs on
        assert not dead(entry("a", gone.pid, gone_start, live.pid, None))         # job unknown
        assert dead(entry("a", gone.pid, gone_start, gone.pid, gone_start))
        assert not dead(dict(entry("a", gone.pid, gone_start), owner="x"))        # broken record
        # survey: reapable needs dead AND a stale heartbeat; queue entries dead, or unprovable and quiet
        ids = ["h-20260101-000000-%06x" % i for i in range(20)]
        hub, locks = home / "hub", home / "locks"
        led, que = hub / "ledger", hub / "queue"
        led.mkdir(parents=True); que.mkdir(parents=True); locks.mkdir(parents=True)
        def put(path, rec):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(json.dumps(rec, indent=2) + "\n", encoding="utf-8")
            return path.read_text(encoding="utf-8")
        t_dead = put(led / (ids[0] + ".json"), entry(ids[0], gone.pid, gone_start, gone.pid, gone_start,
                                                      exit=0, verdict="PASS", reason="exit", ended=old,
                                                      duration_s=1.5, sha="abc", wait_s=2, locks=["hold-a", "hold-b"]))
        t_fresh = put(led / (ids[1] + ".json"), entry(ids[1], gone.pid, gone_start, hb=fresh))
        t_alive = put(led / (ids[2] + ".json"), entry(ids[2], live.pid, live_start))
        t_unk = put(led / (ids[3] + ".json"), entry(ids[3], gone.pid, gone_start, space="nt elsewhere"))
        t_rec = put(led / (ids[4] + ".json"), {k: v for k, v in entry(ids[4], gone.pid, gone_start).items()
                                               if k not in ("admitted", "pid_space")})   # record-only
        def lock(name, meta=None, holder="o/r:hub/x since 2026-01-01T00:00:00Z"):
            d = locks / name
            d.mkdir()
            t = put(d / "meta.json", meta) if meta is not None else None
            (d / "holder").write_text(holder + "\n", encoding="utf-8")
            return t
        hm = lambda job, pid, start, hb=old, **k: dict({"job": job, "pid": pid, "pid_start": start,
                                                        "pid_space": sp, "heartbeat": hb}, **k)
        lock("hold-a", hm(ids[0], gone.pid, gone_start))      # the reaped entry's: released with it
        lock("hold-b", hm(ids[9], live.pid, live_start))      # names another job: not with ids[0]
        t_orph = lock("orph", hm(ids[5], gone.pid, gone_start))   # no ledger entry, dead: released
        lock("orph-fresh", hm(ids[6], gone.pid, gone_start, hb=fresh))
        lock("orph-child", hm(ids[7], gone.pid, gone_start, child_pid=live.pid, child_start=live_start))
        lock("orph-live", hm(ids[8], live.pid, live_start))
        lock("acquired")                                       # lock acquire: never the hub's
        lock("run-dead", {"holder": "o/r:x", "pid": gone.pid, "pid_start": gone_start, "pid_space": sp})
        q = lambda job, pid, start, hb=fresh, space=sp: {"job": job, "job_name": job, "priority": None,
                                                        "enqueued": old, "pid": pid, "pid_start": start,
                                                        "pid_space": space, "heartbeat": hb}
        q_dead = put(que / "qd.json", q("qd", gone.pid, gone_start))
        q_live = put(que / "ql.json", q("ql", live.pid, live_start, hb=old))
        q_unk_quiet = put(que / "qu.json", q("qu", gone.pid, gone_start, hb=old, space="nt elsewhere"))
        q_unk_fresh = put(que / "qf.json", q("qf", gone.pid, gone_start, space="nt elsewhere"))
        reapable, droppable = m.survey(home, time.time(), R, sp, 120)
        assert t_dead in reapable and t_orph in reapable, (reapable,)
        for t in (t_fresh, t_alive, t_unk, t_rec):
            assert t not in reapable, t
        assert len(reapable) == 3, len(reapable)   # the entry, orph and hold-a
        assert droppable == {q_dead, q_unk_quiet}, droppable
        # reap(): only what survey proved; a file rewritten since (a heartbeat) is left
        put(led / (ids[2] + ".json"), json.loads(t_alive))
        said = []
        left = m.reap(L, home, reapable, said.append)
        assert sorted(x["job"] for x in left) == sorted(ids[1:5]), [x["job"] for x in left]
        assert not (led / (ids[0] + ".json")).exists()
        names = sorted(p.name for p in locks.iterdir() if p.is_dir() and not p.name.startswith("."))
        assert names == ["acquired", "hold-b", "orph-child", "orph-fresh", "orph-live", "run-dead"], names
        log = (locks / "broken.log").read_text(encoding="utf-8").splitlines()
        assert len(log) == 2 and ("ledger %s reaped by hub" % ids[0]) in log[0] and "hold-a,hold-b" in log[0], log
        assert "orph held by [o/r:hub/x since" in log[1] and "reaped by hub" in log[1], log
        assert any("reaped job " + ids[0] in s for s in said) and any("reaped lock orph" in s for s in said), said
        # the reaped entry's history line, from what it knew, marked recovered; never twice
        hist = list((hub / "history").glob("*.jsonl"))
        recs = [json.loads(x) for f in hist for x in f.read_text(encoding="utf-8").splitlines()]
        assert len(recs) == 1, recs
        r = recs[0]
        assert r["recovered"] is True and r["job"] == ids[0] and r["verdict"] == "PASS" and r["exit"] == 0, r
        assert r["reason"] == "exit" and r["sha"] == "abc" and r["wait_s"] == 2 and r["duration_s"] == 1.5, r
        assert m.recover_history(hub, json.loads(t_dead)) is None   # the month already has it
        # a spawned job that never ended: KILLED, parent-died; one never spawned: no line
        k = m.recover_history(hub, entry(ids[10], gone.pid, gone_start, gone.pid, gone_start,
                                         spawned=m._iso(now - 700)))
        assert k["verdict"] == "KILLED" and k["reason"] == "parent-died" and k["exit"] is None and k["duration_s"] == 100.0, k
        assert m.recover_history(hub, entry(ids[11], gone.pid, gone_start)) is None
        assert m.recover_history(hub, entry("../x", gone.pid, gone_start, gone.pid, gone_start)) is None
        # the fit: budget per dimension, pools, bench, the guard (an unread counter is not checked)
        mach = {"cpu": 4, "ws_gb": 8, "commit_gb": 8, "pools": {"wsl-vm": {"ws_gb": 3}},
                "guard": {"min_available_gb": 2, "max_commit_pct": 80}}
        v = lambda cpu=1, ws=1, commit=1, pool=None, res=(): {"cpu": cpu, "ws_gb": ws, "commit_gb": commit,
                                                              "pool": pool, "resources": list(res)}
        run = lambda vec, job="r": {"job": job, "vector": vec}
        fit = lambda vec, live, counters={}: m.fit_reason(vec, live, mach, counters)
        assert fit(v(), []) is None
        assert fit(v(cpu=2), [run(v(cpu=2))]) is None                         # exactly full
        assert fit(v(cpu=2), [run(v(cpu=2.5))]) == "cpu 2.5/4 reserved, needs 2"
        assert fit(v(ws=None, commit=None), [run(v(cpu=3))]) is None             # null is 0
        assert fit(v(commit=4), [run(v(commit=5))]) == "commit_gb 5/8 reserved, needs 4"
        assert fit(v(ws=2, pool="wsl-vm"), [run(v(ws=2, pool="wsl-vm"))]) == "pool wsl-vm ws_gb 2/3 reserved, needs 2"
        assert fit(v(ws=2, pool="wsl-vm"), [run(v(ws=2))]) is None              # outside the pool
        bench = v(cpu="all", ws=None, commit=None, res=["machine"])
        assert fit(bench, []) is None
        assert fit(bench, [run(v())]) == "bench needs an empty ledger: 1 job(s) running"
        assert fit(v(), [run(bench, "b1")]) == "bench job b1 is running: admission is closed"
        assert fit(v(cpu=0.1), [run(v(cpu="x"))]) is None                         # a broken vector is 0
        mem = lambda avail: {"memory": {"available": True, "physical_available": avail * m.GB},
                             "commit": {"available": True, "total": 50 * m.GB, "limit": 100 * m.GB}}
        assert fit(v(ws=1), [], mem(3)) is None
        assert fit(v(ws=1.5), [], mem(3)) == "guard: 3.0 GB available, needs 1.5 GB plus 2 GB headroom"
        hi = {"memory": {"available": True, "physical_available": 64 * m.GB},
              "commit": {"available": True, "total": 78 * m.GB, "limit": 100 * m.GB}}
        assert fit(v(commit=3), [], hi) == "guard: commit would be 81% of its limit, at most 80%"
        assert fit(v(commit=2), [], hi) is None
        off = {"memory": {"available": False, "reason": "x"}, "commit": {"available": False, "reason": "x"}}
        assert fit(v(ws=7), [], off) is None
        assert m.never_fits(v(cpu=5), mach) == "cpu 5 is more than the machine budget 4"
        assert m.never_fits(v(ws=4, pool="wsl-vm"), mach) == "ws_gb 4 is more than pool wsl-vm's budget 3"
        assert m.never_fits(bench, mach) is None and m.never_fits(v(), mach) is None
        assert fit(v(), [{"job": "h-x", "admitted": True, "unreadable": True}]) == \
            "ledger entry h-x.json cannot be read: admission waits until it is fixed"
        bad = led / "h-20260101-000000-ffffff.json"
        bad.write_bytes(b"{not json")
        left = m.reap(L, home, set(), said.append)
        assert any(x.get("unreadable") and x["job"] == bad.name[:-5] for x in left), left
        bad.unlink()
        # the line: priority, then the time queued, then the job id (the waiters ahead, in order)
        pr = ["interactive", "gate"]
        w = lambda job, prio, t: {"job": job, "priority": prio, "enqueued": t}
        me = w("h-me", None, "2026-01-01T00:00:05.000Z")
        assert m.queue_ahead(me, [], pr) == []
        assert m.queue_ahead(me, [w("x", None, "2026-01-01T00:00:06.000Z")], pr) == []
        assert m.queue_ahead(me, [w("x", None, "2026-01-01T00:00:04.000Z")], pr)[0]["job"] == "x"
        assert m.queue_ahead(me, [w("x", "gate", "2026-01-01T00:00:09.000Z")], pr)[0]["job"] == "x"
        assert m.queue_ahead(w("h-me", "interactive", "2026-01-01T00:00:09.000Z"),
                             [w("x", "gate", "2026-01-01T00:00:01.000Z")], pr) == []
        assert m.queue_ahead(me, [w("x", "nope", "2026-01-01T00:00:01.000Z")], pr)[0]["job"] == "x"   # unlisted = none
        assert [q["job"] for q in m.queue_ahead(me, [w("h-a", None, me["enqueued"]), w("y", "interactive", "2026-01-01T00:00:08.000Z")],
                                                pr)] == ["y", "h-a"]
        # admit.lock: an owner token; a holder taken over never removes its successor's file
        al = home / "t" / "admit.lock"
        with m.admit_lock(al, 120) as (owned, took):
            assert owned() and not took and al.exists()
        assert not al.exists()
        with m.admit_lock(al, 120) as (owned, took):
            al.write_text("12345 2026-01-01T00:00:00Z other\n", encoding="utf-8")   # a successor's
            assert not owned()
        assert al.read_text(encoding="utf-8").endswith(" other\n")
        os.utime(al, (time.time() - 5, time.time() - 5))
        with m.admit_lock(al, 2) as (owned, took):                               # older than 2 s
            assert owned() and took
        assert not al.exists()
        # a stop request while waiting for it
        al.write_text("held\n", encoding="utf-8")
        try:
            with m.admit_lock(al, 120, lambda: True):
                raise AssertionError("entered a held lock")
        except m._Stopped:
            pass
        assert al.read_text(encoding="utf-8") == "held\n"
        # take_locks: all or none in sorted order; a held one releases what this call took
        meta = {"job": ids[12], "pid": os.getpid(), "pid_start": R.process_start(os.getpid()),
                "pid_space": sp, "heartbeat": fresh}
        taken, blocker = m.take_locks(L, locks, ["aa-1", "acquired", "zz-1"], meta, "o/r:hub/" + ids[12])
        assert taken == [] and blocker == ("acquired", "o/r:hub/x since 2026-01-01T00:00:00Z"), blocker
        assert not (locks / "aa-1").exists() and not (locks / "zz-1").exists()
        taken, blocker = m.take_locks(L, locks, ["aa-1", "run-dead", "zz-1"], meta, "o/r:hub/" + ids[12])
        assert blocker is None and taken == ["aa-1", "run-dead", "zz-1"], (taken, blocker)   # dead one reclaimed
        mm = json.loads((locks / "aa-1" / "meta.json").read_text(encoding="utf-8"))
        assert {k: mm[k] for k in meta} == meta and "since" in mm, mm
        assert (locks / "aa-1" / "holder").read_text(encoding="utf-8").startswith("o/r:hub/%s since " % ids[12])
        assert L.owner_state(mm) == "alive"       # lipok.py reads a hub lock's owner as its own
        # a lock run waiting for a resource (a live ticket) is not overtaken
        tq = locks / ".queue" / "tick-1"
        put(tq / "0001", dict(L.me_record("o/r:waiter"), since=fresh, poll=10))
        taken2, blocker = m.take_locks(L, locks, ["tick-1"], dict(meta, job=ids[13]), "o/r:hub/" + ids[13])
        assert taken2 == [] and blocker[0] == "tick-1" and "a lock run waits for it" in blocker[1], blocker
        m.release_hub_locks(L, locks, taken, ids[13])                            # another job's: kept
        assert all((locks / n).exists() for n in taken)
        m.release_hub_locks(L, locks, taken, ids[12], os.getpid() + 1)           # another pid: kept
        assert all((locks / n).exists() for n in taken)
        m.release_hub_locks(L, locks, taken + ["acquired", "../x"], ids[12])
        assert not any((locks / n).exists() for n in taken) and (locks / "acquired").exists()
    finally:
        live.kill(); live.wait()
elif check == "queue-fixture":
    # <dir>: the line with backfill and starvation (now is a parameter: the time knob), the guard
    # that can never hold, reservations in survey/reap, reap_plan, ledger_view, why_job, lock_reason.
    import json, pathlib, subprocess, time
    home = pathlib.Path(os.path.abspath(expected[0]))
    os.environ["LIPOK_HOME"] = str(home)
    L, R, sp = m._lipok(), m._runner(), m.pid_space()
    sleep = [sys.executable, "-c", "import time; time.sleep(60)"]
    live_p = subprocess.Popen(sleep)
    gone = subprocess.Popen(sleep)
    gone_start = R.process_start(gone.pid)
    gone.kill(); gone.wait()
    try:
        live_start = R.process_start(live_p.pid)
        hub, locks = home / "hub", home / "locks"
        for d in (hub / "ledger", hub / "queue", locks):
            d.mkdir(parents=True, exist_ok=True)
        T0 = 1767225600.0                     # 2026-01-01T00:00:00Z
        at = lambda s: m._iso(T0 + s)[:-1] + ".000Z"
        mach = {"cpu": 4, "ws_gb": 8, "commit_gb": 8, "priorities": ["interactive", "gate"]}
        v = lambda cpu=1, res=(): {"cpu": cpu, "ws_gb": 0, "commit_gb": 0, "pool": None, "resources": list(res)}
        w = lambda job, prio, t, vec=None: {"job": job, "job_name": "n-" + job, "priority": prio,
                                            "enqueued": at(t), "vector": vec or v()}
        run = lambda vec: {"job": "h-run", "admitted": True, "vector": vec}
        line = lambda me, others, live, now, starve=600, mach=mach: m.line_reason(me, others, live, mach, {}, locks, T0 + now, starve)
        me = w("h-me", None, 100, v(1))
        big = w("h-big", None, 50, v(4))       # blocked: 3 of 4 cpu reserved
        busy = [run(v(3))]
        # backfill: the blocked head has waited 50 s (< 600): the small job passes it
        assert line(me, [big], busy, 100) is None
        # the head has waited 600 s: starvation hold, exactly at the limit and after
        assert line(me, [big], busy, 650) == "starvation hold: head job h-big (n-h-big) waited 10m; it waits for cpu 3/4 reserved, needs 4", line(me, [big], busy, 650)
        assert line(me, [big], busy, 649) is None
        # a waiter before it that would be admitted now is not passed
        small = w("h-small", None, 60, v(1))
        assert line(me, [small], busy, 100) == "queued behind job h-small (n-h-small)"
        # a waiter behind it is never in the way, starved or not
        assert line(me, [w("h-late", None, 200, v(4))], busy, 5000) is None
        # priority: a later waiter of a higher priority comes before; one of a lower never
        hi = w("h-hi", "gate", 300, v(4))
        assert line(me, [hi], busy, 301) is None                                   # blocked, backfill
        assert line(me, [hi], busy, 900).startswith("starvation hold: head job h-hi ")
        assert line(w("h-me2", "interactive", 950, v(1)), [hi], busy, 960) is None  # higher priority goes first
        assert line(w("h-me3", "gate", 950, v(1)), [hi], busy, 960).startswith("starvation hold: head job h-hi ")  # equal priority held
        # a waiter whose lock is held is blocked (passed); a broken queue entry is blocked
        (locks / "q-held").mkdir()
        assert line(me, [w("h-lk", None, 60, v(1, ["q-held"]))], busy, 100) is None
        assert line(me, [dict(w("h-bad", None, 60), vector="x")], busy, 100) is None
        assert line(me, [dict(w("h-bad", None, 60), vector="x")], busy, 5000) is None          # never admissible: holds nobody
        assert line(me, [w("h-lk", None, 60, v(1, ["q-held"]))], busy, 5000) == \
            "starvation hold: head job h-lk (n-h-lk) waited 1h22m; it waits for lock q-held"
        cm2 = dict(mach, commit_gb=100, guard={"max_commit_pct": 50})
        com2 = {"commit": {"available": True, "total": 10 * m.GB, "limit": 100 * m.GB}}
        nv = {"cpu": 1, "ws_gb": 0, "commit_gb": 60, "pool": None, "resources": []}
        assert m.line_reason(me, [w("h-nv", None, 60, nv)], busy, cm2, com2, locks, T0 + 5000, 600) is None   # commit can never hold
        assert m.line_reason(me, [w("h-nv", None, 60, dict(nv, cpu=2))], busy, cm2, com2, locks, T0 + 5000, 600) is None   # ... also while the budget is busy
        assert m.commit_never(nv, cm2, com2) == "guard: its own commit is 60% of the limit, at most 50%; it can never hold for this job"
        assert m.commit_never(dict(nv, commit_gb=45), cm2, com2) is None and m.commit_never(nv, mach, com2) is None
        assert m.line_reason(me, [w("h-nv", None, 60, dict(nv, commit_gb=45))], busy, cm2, com2, locks, T0 + 5000, 600).startswith(
            "starvation hold: head job h-nv (n-h-nv) waited 1h22m; it waits for guard: commit would be 55%")
        assert line(me, [dict(w("h-old", None, 60, v(4)), enqueued=None)], busy, 5000) is None   # no time: last in line
        # starvation_min and the knob
        os.environ.pop("LIPOK_HUB_STARVATION_S", None)
        assert m.starvation_s({}) == 20 * 60 and m.starvation_s({"starvation_min": 3}) == 180
        os.environ["LIPOK_HUB_STARVATION_S"] = "2.5"
        assert m.starvation_s({"starvation_min": 3}) == 2.5
        del os.environ["LIPOK_HUB_STARVATION_S"]
        # a guard that can never hold for this job is refused; a commit guard the job alone breaks is named
        gm = dict(mach, guard={"min_available_gb": 7})
        mem = {"memory": {"available": True, "physical_total": 8 * m.GB, "physical_available": 6 * m.GB}}
        assert m.never_fits({"cpu": 1, "ws_gb": 1, "commit_gb": 0, "pool": None, "resources": []}, gm, mem) is None
        assert m.never_fits({"cpu": 1, "ws_gb": 1.5, "commit_gb": 0, "pool": None, "resources": []}, gm, mem) == \
            "guard.min_available_gb 7 plus ws_gb 1.5 is more than this machine's physical memory 8.0 GB"
        assert m.never_fits({"cpu": 1, "ws_gb": 9, "commit_gb": 0, "pool": None, "resources": []}, gm, {}) == \
            "ws_gb 9 is more than the machine budget 8"                              # no reading: budget only
        cm = dict(mach, guard={"max_commit_pct": 50})
        com = {"commit": {"available": True, "total": 10 * m.GB, "limit": 100 * m.GB}}
        assert m.fit_reason({"cpu": 1, "ws_gb": 0, "commit_gb": 60, "pool": None, "resources": []}, [], dict(cm, commit_gb=100), com) == \
            "guard: commit would be 70% of its limit, at most 50%; it can never hold for this job"
        assert m.fit_reason({"cpu": 1, "ws_gb": 0, "commit_gb": 45, "pool": None, "resources": []}, [], dict(cm, commit_gb=100), com) == \
            "guard: commit would be 55% of its limit, at most 50%"
        # reservations: reaped on a stale heartbeat alone; their locks with them, or alone when orphaned
        now = time.time()
        old, fresh = m._iso(now - 600), m._iso(now)
        def put(path, rec):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(json.dumps(rec, indent=2) + "\n", encoding="utf-8")
            return path.read_text(encoding="utf-8")
        rid = ["r-20260101-000000-%06x" % i for i in range(6)]
        res = lambda i, hb, **k: dict({"schema": 1, "job": rid[i], "repo": "o/r", "job_name": "me:x", "holder": "me:x",
                                       "class": "office", "vector": v(1, ["rl-%d" % i]), "reservation": True,
                                       "owner": None, "pid": None, "pid_start": None, "started": old,
                                       "heartbeat": hb, "admitted": True, "pid_space": sp,
                                       "locks": ["rl-%d" % i], "priority": None, "enqueued": old}, **k)
        def rlock(name, job, hb):
            (locks / name).mkdir()
            t = put(locks / name / "meta.json", {"job": job, "reservation": True, "pid_space": sp, "heartbeat": hb, "since": old})
            (locks / name / "holder").write_text("o/r:hub/%s since %s\n" % (job, old), encoding="utf-8")
            return t
        t_stale = put(hub / "ledger" / (rid[0] + ".json"), res(0, old))
        t_live = put(hub / "ledger" / (rid[1] + ".json"), res(1, fresh))
        t_fake = put(hub / "ledger" / (rid[2] + ".json"), res(2, old, admitted=False))   # not admitted: not a reservation
        rlock("rl-0", rid[0], old)
        l_live = rlock("rl-1", rid[1], old)             # stale meta, but its reservation lives
        l_orph = rlock("rl-3", rid[3], old)             # no ledger entry: reaped alone
        l_orph_fresh = rlock("rl-4", rid[4], fresh)
        # lipok.py reads a reservation's lock as no owner pid: never reclaimed by lock run or lock acquire
        assert L.owner_state(json.loads(l_orph)) == "unknown" and L.reclaim_if_dead(locks, "rl-3") is None
        assert (locks / "rl-3" / "meta.json").exists()
        assert m.is_reservation(json.loads(t_stale)) and not m.is_reservation(json.loads(t_fake))
        assert not m.is_reservation(dict(json.loads(t_stale), job="h-20260101-000000-000000"))
        # a waiter: dead (dropped), and a live one
        qd = put(hub / "queue" / "h-dead.json", {"job": "h-dead", "job_name": "d", "priority": None, "enqueued": old,
                                                 "pid": gone.pid, "pid_start": gone_start, "pid_space": sp, "heartbeat": fresh,
                                                 "vector": v(1), "reason": "x"})
        reapable, droppable = m.survey(home, now, R, sp, 120)
        assert t_stale in reapable and l_orph in reapable and t_live not in reapable and t_fake not in reapable, reapable
        assert l_live in reapable and l_orph_fresh not in reapable     # reap() keeps rl-1: its entry lives
        assert droppable == {qd}, droppable
        reaps, drops = m.reap_plan(home, reapable, droppable, now)
        assert [(r["kind"], r["id"]) for r in reaps] == [("reservation", rid[0]), ("lock", "rl-3")], reaps
        assert reaps[0]["locks"] == ["rl-0"] and "a reservation has no process to prove dead" in reaps[0]["why"], reaps
        assert [d["id"] for d in drops] == ["h-dead"], drops
        before = sorted(str(p.relative_to(home)) for p in home.rglob("*"))
        assert sorted(str(p.relative_to(home)) for p in home.rglob("*")) == before   # the plan changes nothing
        done, said = [], []
        left = m.reap(L, home, reapable, said.append, done)
        assert [d["kind"] for d in done] == ["reservation", "lock"], done
        assert sorted(x["job"] for x in left) == sorted([rid[1], rid[2]]), left
        names = sorted(p.name for p in locks.iterdir() if p.is_dir() and not p.name.startswith("."))
        assert names == ["q-held", "rl-1", "rl-4"], names
        log = (locks / "broken.log").read_text(encoding="utf-8").splitlines()
        assert ("reservation %s reaped by hub: heartbeat %s stopped" % (rid[0], old)) in log[0] and log[0].endswith("; locks rl-0"), log
        assert "rl-3 held by [o/r:hub/%s since" % rid[3] in log[1] and "has no ledger entry" in log[1], log
        assert not list((hub / "history").glob("*.jsonl")), "a reservation writes no history line"
        others, dropped = m.drop_waiters(hub, droppable)
        assert others == [] and dropped == ["h-dead"] and not (hub / "queue" / "h-dead.json").exists()
        # ledger_view: a reservation, a running job (owner alive), the queue in line order
        (hub / "ledger" / (rid[2] + ".json")).unlink()
        hj = "h-20260101-000000-0000aa"
        put(hub / "ledger" / (hj + ".json"), {"schema": 1, "job": hj, "repo": "o/s", "job_name": "slow", "class": "office",
                                             "vector": v(2, ["run-l"]), "owner": {"pid": live_p.pid, "pid_start": live_start},
                                             "pid": gone.pid, "pid_start": gone_start, "started": fresh, "heartbeat": fresh,
                                             "admitted": True, "pid_space": sp, "locks": ["run-l"], "priority": "gate",
                                             "enqueued": fresh})
        (hub / "machine.json").write_text(json.dumps(mach), encoding="utf-8")
        q1 = {"schema": 1, "job": "h-20260101-000001-0000b1", "repo": "o/s", "job_name": "head", "class": "office",
              "priority": None, "enqueued": m._iso(now - 30)[:-1] + ".000Z", "vector": v(3), "reason": "cpu 3/4 reserved, needs 3",
              "pid": live_p.pid, "pid_start": live_start, "pid_space": sp, "heartbeat": fresh}
        q2 = dict(q1, job="h-20260101-000002-0000b2", job_name="urgent", priority="interactive",
                  enqueued=m._iso(now - 5)[:-1] + ".000Z", vector=v(1, ["q-held"]), reason="lock q-held held by x")
        put(hub / "queue" / (q1["job"] + ".json"), q1)
        put(hub / "queue" / (q2["job"] + ".json"), q2)
        view = m.ledger_view(home, now, R, sp)
        assert [e["job"] for e in view["reservations"]] == [rid[1]] and view["reservations"][0]["stale"] is False, view
        e = view["running"][0]
        assert e["job"] == hj and e["owner_state"] == "alive" and e["root_state"] == "dead" and e["alive_pids"] == [live_p.pid], e
        assert [q["job_name"] for q in view["queue"]] == ["urgent", "head"], view["queue"]   # priority first
        assert m.ledger_view(home, now)["running"][0]["owner_state"] == "unknown"           # no runner: not judged
        # why_job: running, reserved, queued (budget; lock acquire lock; starvation hold), ended, unknown
        r = m.why_job(home, hj, now)
        assert r["state"] == "running" and r["entry"]["owner_state"] == "alive", r
        assert m.why_job(home, rid[1], now)["state"] == "reserved"
        r = m.why_job(home, q1["job"], now)
        assert r["state"] == "queued" and r["reason"] == "cpu 3/4 reserved, needs 3" and r["place"] == 2 and r["waiting"] == 2, r
        assert r["pid_state"] == "alive" and r["said"] == "cpu 3/4 reserved, needs 3" and r["waited_s"] >= 29, r
        (locks / "q-held" / "holder").write_text("o/r:someone since %s\n" % m._iso(now - 840), encoding="utf-8")
        r = m.why_job(home, q2["job"], now)
        assert r["reason"] == "lock q-held held by o/r:someone for 14m, no owner pid (lock acquire)" and r["place"] == 1, r
        lines = m._why_job_lines(r)
        assert lines[-1] == "WHY %s queued: lock q-held held by o/r:someone for 14m, no owner pid (lock acquire)" % q2["job"], lines
        assert m.lock_reason(locks, ["rl-1"], now) == "lock rl-1 held by o/r:hub/%s for 10m, reservation %s" % (rid[1], rid[1])
        assert m.lock_reason(locks, ["free-x", "nope/../x"], now) is None
        os.environ["LIPOK_HUB_STARVATION_S"] = "10"
        r = m.why_job(home, q2["job"], now)    # urgent fits by budget, but the lock: still the lock
        assert r["reason"].startswith("lock q-held"), r
        q3 = dict(q1, job="h-20260101-000003-0000b3", job_name="tail", enqueued=m._iso(now - 1)[:-1] + ".000Z", vector=v(1))
        put(hub / "queue" / (q3["job"] + ".json"), q3)
        r = m.why_job(home, q3["job"], now)    # head waited 30 s >= 10: held
        assert r["reason"] == "starvation hold: head job %s (head) waited 30s; it waits for cpu 3/4 reserved, needs 3" % q1["job"], r
        del os.environ["LIPOK_HUB_STARVATION_S"]
        r = m.why_job(home, q3["job"], now)    # 20 min: it may pass the blocked head
        assert r["reason"] is None and m._why_job_lines(r)[-1] == "WHY %s queued: may be admitted on its next try" % q3["job"], r
        (hub / "machine.json").write_text("{}", encoding="utf-8")
        assert m.why_job(home, q3["job"], now)["reason"].startswith("machine.json fails config-check: "), "broken machine.json"
        (hub / "machine.json").unlink()
        assert m.why_job(home, q3["job"], now)["reason"].startswith("no "), "no machine.json"
        (hub / "history").mkdir(exist_ok=True)
        hid = "h-20260101-000009-0000c9"
        (hub / "history" / "2026-01.jsonl").write_text(json.dumps({"job": hid, "repo": "o/s", "job_name": "p", "verdict": "PASS",
                                                                   "ended": old, "exit": 0, "reason": "exit"}) + "\n", encoding="utf-8")
        r = m.why_job(home, hid, now)
        assert r["state"] == "ended" and m._why_job_lines(r)[-1] == "WHY %s ended PASS" % hid, r
        assert m.why_job(home, "h-20260101-000009-0000ff", now) is None
    finally:
        live_p.kill(); live_p.wait()
elif check == "survivors":
    # <dir> <hub copy>: what outlives a job's root. A child still in the job's own tree (its Job
    # Object, its process group) is reported and killed with the tree; a POSIX child that left the
    # group with setsid() is reported and left alone; a process outside the job is never touched;
    # a run where nothing outlived the root has no survivors key; daemon_policy keep still ends
    # the job's own processes, and says so. Every process here is the test's own, killed by its PID.
    import json, pathlib, subprocess, time
    home, hub = expected[0], expected[1]
    os.environ["LIPOK_HOME"] = home
    runner = m._runner()
    nt = os.name == "nt"
    be = "windows" if nt else "posix"
    d = pathlib.Path(home)
    (d / "projects" / "o-s").mkdir(parents=True, exist_ok=True)
    job = d / "survive.py"
    job.write_text(
        "import subprocess, sys, time\n"
        "mode, flag = sys.argv[1], sys.argv[2]\n"
        "if mode == 'plain': print('GATE PASS'); sys.exit(0)\n"
        "code = 'import sys, time; time.sleep(float(sys.argv[2])); open(sys.argv[1], \"w\").close(); time.sleep(30)'\n"
        "esc = mode.startswith('escape')\n"
        "kw = {'start_new_session': True} if esc else {}\n"
        "p = subprocess.Popen([sys.executable, '-I', '-c', code, flag, '11' if esc else '4.5'], **kw)\n"
        "print('CHILD', p.pid, flush=True)\n"
        "time.sleep(7.0 if esc else 0.3)   # escape: two working-set samples (1 s, 6 s) see it first\n"
        "print('GATE PASS'); sys.exit(0)\n", encoding="utf-8")
    py = pathlib.Path(sys.executable).as_posix()
    def cmd(mode):
        return f"'{py}' -I '{job.as_posix()}' {mode} '{(d / (mode + '.flag')).as_posix()}'"
    jobs = {mode: {"class": "build-gate", "backend": be, "cmd": cmd(mode)}
            for mode in ("outlive", "escape", "plain")}
    jobs["outkeep"] = dict(jobs["outlive"], cmd=cmd("keep"), daemon_policy="keep")
    jobs["escapecg"] = dict(jobs["escape"], cmd=cmd("escapecg"), mem_limit=1)
    (d / "projects" / "o-s" / "hub.json").write_text(json.dumps({"repo": "o/s", "jobs": jobs}), encoding="utf-8")
    def hist(name):
        recs = [json.loads(l) for f in sorted((d / "hub" / "history").glob("*.jsonl"))
                for l in f.read_text(encoding="utf-8").splitlines()]
        return [r for r in recs if r["job_name"] == name][-1]
    def run(name):
        r = subprocess.run([sys.executable, "-I", hub, "run", "--repo", "o/s", "--job", name],
                           capture_output=True, text=True, env=dict(os.environ), timeout=120)
        cpid = [int(l.split()[1]) for l in r.stdout.splitlines() if l.startswith("CHILD ")]
        return r, (cpid[0] if cpid else None), hist(name)
    foreign = subprocess.Popen([sys.executable, "-I", "-c", "import time; time.sleep(60)"])
    fstart = runner.process_start(foreign.pid)
    try:
        # nothing outlives the root: no key, no line
        r, _, rec = run("plain")
        assert r.returncode == 0 and "survivors" not in rec and "HUB RUN survivor" not in r.stderr, (r.stderr, rec)
        for name, keep in (("outlive", False), ("outkeep", True)):
            t0 = time.monotonic()
            r, cpid, rec = run(name)
            assert r.returncode == 0 and r.stdout.rstrip().splitlines()[-1] == "GATE PASS", (r.stdout, r.stderr)
            assert rec["verdict"] == "PASS" and rec["reason"] == "exit" and rec["exit"] == 0, rec
            sv = rec.get("survivors")
            assert sv and len(sv) == 1 and sv[0]["pid"] == cpid, (cpid, sv, r.stderr)
            s0 = sv[0]
            assert s0["in_job"] is True and s0["killed"] is True, s0
            assert set(s0) == {"pid", "name", "start", "in_job", "killed"} and "python" in (s0["name"] or "").lower(), s0
            assert isinstance(s0["start"], str) and s0["start"].endswith("Z"), s0
            line = f"HUB RUN survivor pid={cpid} name={s0['name']} start={s0['start']}: in the job's tree: killed with it"
            assert line in r.stderr.splitlines(), r.stderr
            assert ("HUB RUN daemon_policy keep: the job's own processes still end with its tree" in r.stderr) == keep, r.stderr
            # the child would write its flag 4.5 s after it started, had it outlived the run
            time.sleep(max(0, 5.5 - (time.monotonic() - t0)))
            flag = d / ("keep.flag" if keep else "outlive.flag")
            assert not flag.exists(), "the job's own survivor outlived the run"
            w = subprocess.run([sys.executable, "-I", hub, "why", rec["job"]], capture_output=True, text=True,
                               env=dict(os.environ))
            assert "survivors 1 after the root exited: 1 in the job's tree (1 killed), 0 outside it (0 ended)" \
                in w.stdout, w.stdout
        # a reaped entry's recovered line keeps them
        ent = {"job": "h-20260101-000400-abcdef", "pid": 1, "started": "2026-01-01T00:04:00Z", "repo": "o/s",
               "job_name": "outlive", "class": "build-gate", "survivors": rec["survivors"]}
        assert m.recover_history(d / "hub", ent)["survivors"] == rec["survivors"]
        # setsid: out of the group, reported and left alone (POSIX; a Windows Job Object holds every
        # descendant). With its own cgroup (Linux, mem_limit enforced) kill_tree's cgroup.kill ends it
        # too, and the record says so.
        if nt:
            print("SKIP survivors-escape: Windows: no descendant can leave the job's Job Object")
        try:
            m.process_table()
            table = True
        except RuntimeError:
            table = False
        if not nt and not table:
            print("SKIP survivors-escape: no process table on " + sys.platform)
        cg_skip = runner.memory_limit_skip()
        if not nt and table and cg_skip:
            print("SKIP survivors-escape-cgroup: the memory limit is skipped here: " + cg_skip)
        for name in ([] if nt or not table else ["escape"] + ([] if cg_skip else ["escapecg"])):
            r, cpid, rec = run(name)
            try:
                ended = name == "escapecg"
                sv = rec.get("survivors")
                assert sv and len(sv) == 1 and sv[0]["pid"] == cpid, (name, cpid, sv, r.stderr)
                assert sv[0]["in_job"] is False and sv[0]["killed"] is ended, (name, sv)
                assert f"HUB RUN survivor pid={cpid} " in r.stderr and ("outside the job's tree: "
                    + ("ended with its cgroup" if ended else "reported, not killed")) in r.stderr, r.stderr
                flag = d / (name + ".flag")
                end = time.monotonic() + 10
                while not flag.exists() and time.monotonic() < end:
                    time.sleep(0.1)
                assert flag.exists() is not ended, (name, "the child outside the group: killed" if not ended
                                                    else "outlived its cgroup")
            finally:
                if cpid:
                    try:
                        os.kill(cpid, 9)   # the test's own child, by its PID
                    except ProcessLookupError:
                        pass
        assert runner.process_start(foreign.pid) == fstart, "a process outside the job was touched"
    finally:
        foreign.kill(); foreign.wait()
elif check == "queue-output":
    # <dir>: a job that does not fit writes its queue entry with output, the path the ledger entry
    # gets once admitted (posix form); a reservation's entry has none
    import json, pathlib
    home = pathlib.Path(os.path.abspath(expected[0]))
    os.environ["LIPOK_HOME"] = str(home)
    (home / "hub").mkdir(parents=True, exist_ok=True)
    job = {"repo": "o/r", "job": "build", "class": "office",
           "vector": {"cpu": 2, "ws_gb": 1, "commit_gb": 1, "pool": None, "resources": []}}
    ident = {"pid": os.getpid(), "pid_start": m._runner().process_start(os.getpid()),
             "pid_space": m.pid_space(), "stopped": lambda: False}
    mach = {"cpu": 1, "ws_gb": 8, "commit_gb": 8}
    out = os.path.join(str(home), "work", "x", "hub", "build.txt")
    said = []
    entry, reason = m.admit(job, "h-20260101-000000-00000a", ident, mach, {}, (set(), set()),
                            "2026-01-01T00:00:00.000Z", out, said.append)
    assert entry is None and reason == "cpu 0/1 reserved, needs 2", (entry, reason)
    q = json.loads((home / "hub" / "queue" / "h-20260101-000000-00000a.json").read_text(encoding="utf-8"))
    assert q["output"] == pathlib.Path(out).as_posix() and "\\" not in q["output"], q
    assert not (home / "hub" / "ledger" / "h-20260101-000000-00000a.json").exists()
    entry, reason = m.admit(job, "r-20260101-000000-00000b", ident, mach, {}, (set(), set()),
                            "2026-01-01T00:00:00.000Z", None, said.append, holder="me")
    assert entry is None and reason, (entry, reason)
    q = json.loads((home / "hub" / "queue" / "r-20260101-000000-00000b.json").read_text(encoding="utf-8"))
    assert q.get("reservation") is True and "output" not in q, q
    # the readers take the field: hub status lists the waiters, hub why explains one
    view = m.ledger_view(home, m.time.time())
    assert [w["job"] for w in view["queue"]] == ["h-20260101-000000-00000a", "r-20260101-000000-00000b"], view
    assert m.why_job(home, "h-20260101-000000-00000a")["state"] == "queued"
else:
    raise SystemExit("unknown check " + check)
print("OK " + check)
PYEOF

t compile 0 "" -- python -I -m py_compile "$PY"
t import 0 "OK import" -- python -I "$T/probe.py" "$PY" import
t top-imports 0 "OK top-imports" -- python -I "$T/probe.py" "$PY" top-imports
t table 0 "OK table" -- python -I "$T/probe.py" "$PY" table $CMDS
# the dashboard row names its --serve flags and every stop (its rules are tests/dashboard.sh's)
t dashboard-help 0 "" -- python -I -c "import subprocess, sys; o = subprocess.run(sys.argv[1:], capture_output=True, text=True).stdout; i = o.index('  dashboard '); r = ' '.join(o[i:o.index('  mcp ', i)].split()); assert '--serve [--idle-min N] [--max-hours N] [--port-file FILE] [--repo R] [--task T]' in r and 'until Ctrl-C, N idle minutes (default 30; an open tab is never idle, a closed one idle from its event stream\'s end), N hours (default 12) or every task it shows closed' in r and 'only holds its event stream' not in r, r" "${H[@]}" --help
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
s sample-categories 0 "${H[@]}" sample --categories --processes --json
t sample-categories-out 0 "OK categories" -- "${P[@]}" categories "$T/sample-categories.out"
s sample-categories-plain 0 "${H[@]}" sample --categories
t sample-categories-plain-out 0 "" -- sh -c "grep -q '^categories of [0-9]* processes:\$' '$T/sample-categories-plain.out' && grep -q '^  lipok  ' '$T/sample-categories-plain.out' && tail -1 '$T/sample-categories-plain.out' | grep -q '^SAMPLE '"
t categories-fixture 0 "OK categories-fixture" -- "${P[@]}" categories-fixture
t categories-live 0 "OK categories-live" -- "${P[@]}" categories-live "$T/cat-home"
# retention and read_series (architecture section 6): in process, on fixture folders
t sample-days 0 "OK sample-days" -- "${P[@]}" sample-days
t prune 0 "OK prune" -- "${P[@]}" prune "$T/prune-home"
t series 0 "OK series" -- "${P[@]}" series "$T/series-home"
t series-noline 0 "OK series-noline" -- "${P[@]}" series-noline "$T/series-noline-home"
# one sampler per machine (architecture section 6): sample_once in process and from threads, two
# processes at once, no child process on its path; hub sample through the same lock
t sampler 0 "OK sampler" -- "${P[@]}" sampler "$T/sampler-home"
t sampler-spawn 0 "OK sampler-spawn" -- "${P[@]}" sampler-spawn "$T/sampler-spawn-home"
t sampler-procs 0 "OK sampler-procs" -- "${P[@]}" sampler-procs "$T/sampler-procs-home"
SL="$T/sampler-cli"; mkdir -p "$SL/hub"
python -I -c "import json,sys; open(sys.argv[1],'w').write(json.dumps({'pid': 4242, 'pid_start': 1, 'pid_space': 'elsewhere', 'thread': 'MainThread', 'since': '2026-12-11T00:00:00Z', 'token': 't'}))" "$SL/hub/sampler.lock"
rp sample-locked 4 "REFUSED another sampler holds $SL/hub/sampler.lock: pid 4242 thread MainThread since 2026-12-11T00:00:00Z (unknown); try again in a moment" "$SL" -- "${H[@]}" sample --json
t sample-locked-none 1 "" -- test -e "$SL/hub/samples"
t sample-locked-kept 0 "" -- grep -q '"pid": 4242' "$SL/hub/sampler.lock"
python -I -c "import os,sys,time; os.utime(sys.argv[1], (time.time() - 121, time.time() - 121))" "$SL/hub/sampler.lock"
rp sample-locked-stale 0 "SAMPLE *" "$SL" -- "${H[@]}" sample
t sample-locked-stale-gone 1 "" -- test -e "$SL/hub/sampler.lock"
# a person's one shot bypasses the rate floor: a second sample right after the first is written
rp sample-no-floor 0 "SAMPLE *" "$SL" -- "${H[@]}" sample
t sample-no-floor-two 0 "2" -- sh -c "cat '$SL'/hub/samples/*.jsonl | wc -l | tr -d ' '"
# hub sample prunes on write: an old day file goes, a day file inside the window and any other
# name stay; an invalid LIPOK_HUB_SAMPLE_DAYS keeps 31 days and says so on stderr, exit 0
PW="$T/prune-write"; mkdir -p "$PW/hub/samples"
d_old=$(python -I -c "import datetime as d; print((d.datetime.now(d.timezone.utc) - d.timedelta(days=40)).date())")
d_in=$(python -I -c "import datetime as d; print((d.datetime.now(d.timezone.utc) - d.timedelta(days=20)).date())")
d_two=$(python -I -c "import datetime as d; print((d.datetime.now(d.timezone.utc) - d.timedelta(days=2)).date())")
d_one=$(python -I -c "import datetime as d; print((d.datetime.now(d.timezone.utc) - d.timedelta(days=1)).date())")
for n in "$d_old.jsonl" "$d_in.jsonl" "$d_two.jsonl" "$d_one.jsonl" "$d_old.jsonl.bak" keep.txt; do printf 'x\n' > "$PW/hub/samples/$n"; done
s sample-prune 0 env LIPOK_HOME="$PW" "${H[@]}" sample --json
t sample-prune-last 0 "OK" -- sh -c "tail -1 '$T/sample-prune.out' | python -I -c \"import json,sys; json.loads(sys.stdin.read()); print('OK')\""
t sample-prune-quiet 1 "" -- grep -q '^NOTE' "$T/sample-prune.out"
t sample-prune-old 1 "" -- test -e "$PW/hub/samples/$d_old.jsonl"
t sample-prune-kept 0 "" -- test -e "$PW/hub/samples/$d_in.jsonl" -a -e "$PW/hub/samples/$d_old.jsonl.bak" -a -e "$PW/hub/samples/keep.txt"
s sample-prune-bad 0 env LIPOK_HOME="$PW" LIPOK_HUB_SAMPLE_DAYS=abc "${H[@]}" sample
t sample-prune-bad-note 0 "" -- grep -qx "NOTE LIPOK_HUB_SAMPLE_DAYS must be a whole number of days, 1 to 3650, not 'abc': kept 31" "$T/sample-prune-bad.out"
t sample-prune-bad-last 0 "" -- sh -c "tail -1 '$T/sample-prune-bad.out' | grep -q '^SAMPLE '"
t sample-prune-bad-kept 0 "" -- test -e "$PW/hub/samples/$d_in.jsonl" -a -e "$PW/hub/samples/$d_two.jsonl"
s sample-prune-two 0 env LIPOK_HOME="$PW" LIPOK_HUB_SAMPLE_DAYS=2 "${H[@]}" sample
t sample-prune-two-gone 1 "" -- test -e "$PW/hub/samples/$d_in.jsonl" -o -e "$PW/hub/samples/$d_two.jsonl"
t sample-prune-two-kept 0 "" -- test -e "$PW/hub/samples/$d_one.jsonl" -a -e "$PW/hub/samples/$d_old.jsonl.bak" -a -e "$PW/hub/samples/keep.txt"
U="USAGE hub sample [--processes] [--gpu] [--categories] [--json]: unknown argument"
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
t status-help-rule 0 "" -- grep -q "processes in their" "$T/status-help.out"
t mcp-bad-flag 2 "USAGE hub mcp [--json]: unknown argument --frob" -- "${H[@]}" mcp --frob
SU="USAGE hub status [--json] [--orphans] [--unmanaged [--ws-mb N] [--commit-mb N]]"
t status-bad-flag 2 "$SU: unknown argument --frob" -- "${H[@]}" status --orphans --frob
t status-bad-mb 2 "$SU: --ws-mb needs a whole number of MB, not x" -- "${H[@]}" status --unmanaged --ws-mb x
t status-negative-mb 2 "$SU: --commit-mb needs a whole number of MB, not -5" -- "${H[@]}" status --unmanaged --commit-mb=-5
t status-missing-mb 2 "$SU: --ws-mb needs a number" -- "${H[@]}" status --unmanaged --ws-mb
t status-mb-alone 2 "$SU: --ws-mb and --commit-mb go with --unmanaged" -- "${H[@]}" status --orphans --ws-mb 5

# hub why <lock>: fixtures against lipok.py's own rules, then the command line.
t why-fixture 0 "OK why-fixture" -- "${P[@]}" why-fixture "$T/why"
WU="USAGE hub why <lock|job|reservation> [--json]"
t why-not-found 3 "NOT FOUND nolock" -- "${H[@]}" why nolock
t why-not-found-json 3 "NOT FOUND nolock" -- "${H[@]}" why --json nolock
t why-dotdot 2 "$WU: not a lock name: '..'" -- "${H[@]}" why ..
t why-dotdot-path 2 "$WU: not a lock name: '../locks'" -- "${H[@]}" why ../locks
t why-slash 2 "$WU: not a lock name: 'a/b'" -- "${H[@]}" why a/b
t why-backslash 2 "$WU: not a lock name: 'a\\\\b'" -- "${H[@]}" why 'a\b'
t why-empty 2 "$WU: not a lock name: ''" -- "${H[@]}" why ""
t why-job 3 "NOT FOUND Job_1" -- "${H[@]}" why Job_1
t why-job-id 3 "NOT FOUND h-20260101-000000-abcdef" -- "${H[@]}" why h-20260101-000000-abcdef
t why-res-id 3 "NOT FOUND r-20260101-000000-abcdef" -- "${H[@]}" why --json r-20260101-000000-abcdef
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
# hub config-check: the rules on parsed data and load_job (probe), then the command line on files
# in the temp LIPOK_HOME.
t config-fixture 0 "OK config-fixture" -- "${P[@]}" config-fixture "$T/config"
mkdir -p "$T/pinhome"
t spawn-limits 0 "OK spawn-limits" -- "${P[@]}" spawn-limits "$T/pinhome"
mkdir -p "$T/behome"
t backends 0 "OK backends" -- "${P[@]}" backends "$T/behome" "$T/a b/lipok_hub.py"
mkdir -p "$T/svhome"
t survivors 0 "OK survivors" -- "${P[@]}" survivors "$T/svhome" "$T/a b/lipok_hub.py"
printf '%s\n' "$out" | grep '^SKIP ' || true   # a platform-only part, named
CU="USAGE hub config-check --repo R [--json]"
CD="$LIPOK_HOME/projects/o-r"; mkdir -p "$CD"
# the path as the hub prints it (Python's as_posix), whatever form the test dir was given in
CH=$(python -I -c "import os, pathlib; print(pathlib.Path(os.environ['LIPOK_HOME']).as_posix())")
t config-none 3 "NO HUB CONFIG $CH/projects/o-r/hub.json" -- "${H[@]}" config-check --repo o/r
t config-none-json 3 "NO HUB CONFIG $CH/projects/o-r/hub.json" -- "${H[@]}" config-check --repo o/r --json
# a hub.json that exists but cannot be read is not "not found"
mkdir -p "$LIPOK_HOME/projects/o-d/hub.json"
s config-dir 1 "${H[@]}" config-check --repo o/d
t config-dir-line 0 "" -- grep -q "^ERROR cannot read the hub configuration" "$T/config-dir.out"
t config-no-repo 2 "$CU: --repo is required" -- "${H[@]}" config-check
t config-repo-empty 2 "$CU: --repo needs owner/name" -- "${H[@]}" config-check --repo
t config-repo-bad 2 "$CU: --repo must be owner/name, got 'o'" -- "${H[@]}" config-check --repo o
t config-repo-twice 2 "$CU: --repo given twice" -- "${H[@]}" config-check --repo o/r --repo=o/r
t config-bad-flag 2 "$CU: unknown argument --job" -- "${H[@]}" config-check --repo o/r --job gate
cat > "$CD/hub.json" <<'JEOF'
{"repo": "o/r", "daemon_idle_env": {"TOOL_OPTS": "-Dtool.idle={ms}"},
 "jobs": {"gate": {"class": "build-gate", "backend": "windows", "cmd": "bash gate.sh <out>",
                   "resources": ["build-install"], "timeout_min": 45, "daemon_policy": "idle:2",
                   "result": {"exit_code": true, "last_line": "GATE PASS"}},
          "vm": {"class": "vm-gate", "backend": "posix", "cmd": "sh vm.sh"}}}
JEOF
( cd "$LIPOK_HOME" && find . -type f | sort | xargs cksum ) > "$T/config-before.txt"
t config-ok 0 "CONFIG OK" -- "${H[@]}" config-check --repo=o/r
s config-ok-json 0 "${H[@]}" config-check --json --repo o/r
t config-ok-json-rec 0 "" -- python -I -c "import json,sys; r=json.loads(open(sys.argv[1],encoding='utf-8').read().splitlines()[-1]); assert r['ok'] is True and r['reasons']==[] and r['machine'] is None and r['jobs']['gate']['env']=={'TOOL_OPTS':'-Dtool.idle=120000'} and r['jobs']['vm']['vector']['pool']=='wsl-vm', r" "$T/config-ok-json.out"
# machine.json is checked when present, with the pools the jobs run in
mkdir -p "$LIPOK_HOME/hub"
echo '{"cpu": 9, "ws_gb": 16, "commit_gb": 30, "pools": {"wsl-vm": {"ws_gb": 10}}}' > "$LIPOK_HOME/hub/machine.json"
t config-machine-ok 0 "CONFIG OK" -- "${H[@]}" config-check --repo o/r
echo '{"cpu": 9, "ws_gb": 16, "commit_gb": 30}' > "$LIPOK_HOME/hub/machine.json"
t config-machine-pool 4 "CONFIG FAIL machine.json pools: no pool 'wsl-vm', which a job runs in" -- "${H[@]}" config-check --repo o/r
echo '{"cpu": 9, "ws_gb": 16' > "$LIPOK_HOME/hub/machine.json"
s config-machine-broken 4 "${H[@]}" config-check --repo o/r
t config-machine-broken-line 0 "" -- grep -q "^CONFIG FAIL machine.json: not valid JSON" "$T/config-machine-broken.out"
rm "$LIPOK_HOME/hub/machine.json"
# a failing hub.json: every reason, last line CONFIG FAIL, exit 4; with --json the record
printf '\357\273\277{"repo": "o/r", "jobs": {"gate": {"class": "huge", "backend": "windows", "cmd": "run --token=s3cr3tvalue", "timeout_min": 0}}}' > "$CD/hub.json"
s config-fail 4 "${H[@]}" config-check --repo o/r
t config-fail-line 0 "" -- python -I -c "import sys; o=open(sys.argv[1],encoding='utf-8').read(); last=o.splitlines()[-1]; assert last.startswith('CONFIG FAIL ') and last.count('; ')==2 and 'jobs.gate.class' in last and 'jobs.gate.timeout_min' in last and 'jobs.gate.cmd: looks like a secret' in last and 's3cr3tvalue' not in o, o" "$T/config-fail.out"
s config-fail-json 4 "${H[@]}" config-check --repo o/r --json
t config-fail-json-rec 0 "" -- python -I -c "import json,sys; r=json.loads(open(sys.argv[1],encoding='utf-8').read().splitlines()[-1]); assert r['ok'] is False and len(r['reasons'])==3 and r['jobs']=={}, r" "$T/config-fail-json.out"
echo '{"repo": "o/r", "jobs": ' > "$CD/hub.json"
s config-broken 4 "${H[@]}" config-check --repo o/r
t config-broken-line 0 "" -- grep -q "^CONFIG FAIL hub.json: not valid JSON" "$T/config-broken.out"
s config-help 0 "${H[@]}" config-check --help
t config-help-rule 0 "" -- grep -q "load_job(repo, job, home=None)" "$T/config-help.out"
# config-check writes nothing: the files present before the runs are unchanged, and no new ones
# but the test's own
cp "$CD/hub.json" "$T/hub.json.last"
( cd "$LIPOK_HOME" && find . -type f ! -path ./projects/o-r/hub.json | sort | xargs cksum ) > "$T/config-after.txt"
grep -v "projects/o-r/hub.json" "$T/config-before.txt" > "$T/config-before-rest.txt"
t config-writes-nothing 0 "" -- cmp -s "$T/config-before-rest.txt" "$T/config-after.txt"
# hub run: record-only runs of jobs in a hub.json in the temp LIPOK_HOME. The jobs are a Python
# script, so they run alike on Linux and Windows; heartbeat and timeout use the test knobs.
RU="USAGE hub run --repo R --job J [--out DIR] [--priority P] [-- cmd...]"
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) BE=windows; OTHER=posix ;; *) BE=posix; OTHER=windows ;; esac
J="$T/jobs"; mkdir -p "$J" "$T/repo" "$T/norepo"
RH="$LIPOK_HOME/hub/history"
cat > "$J/job.py" <<'PYEOF'
import os, subprocess, sys, time
mode, rest = sys.argv[1], sys.argv[2:]
print("job", mode, "LIPOK_JOB=" + str(os.environ.get("LIPOK_JOB")), "HUBVAR=" + str(os.environ.get("HUBVAR")), flush=True)
if mode == "pass": print("GATE PASS"); sys.exit(0)
if mode == "fail": print("GATE FAIL"); sys.exit(1)
if mode == "mismatch": print("GATE FAIL"); sys.exit(0)
if mode == "okline": print("OK\n\n  "); sys.exit(3)
if mode == "echo": print(" ".join(rest)); sys.exit(0)
if mode == "mem":   # a child holds 300 MB, written page by page so it is resident
    subprocess.run([sys.executable, "-I", "-c", "import time; b = bytearray(300 * 2**20); b[::4096] = b'1' * len(b[::4096]); time.sleep(7)"], check=True)
    print("GATE PASS"); sys.exit(0)
if mode == "sleep": time.sleep(float(rest[0])); print("GATE PASS"); sys.exit(0)
if mode == "memcap":   # a child takes up to 256 MB; the job itself ends well whatever happens to it
    r = subprocess.run([sys.executable, "-I", "-c", "import sys\na = []\ntry:\n    while len(a) < 32: a.append(bytearray(8 << 20))\nexcept MemoryError:\n    print('MEMERR', flush=True); sys.exit(3)\nprint('HELD', flush=True)"])
    print("CHILD", r.returncode, flush=True)
    if r.returncode != 0: time.sleep(10)   # held at its limit: the hub ends the run, not this exit
    print("GATE PASS"); sys.exit(0)
if mode == "burn":   # a child that burns 3 s of CPU and exits before the parent does
    subprocess.run([sys.executable, "-I", "-c", "import time; t = time.process_time()\nwhile time.process_time() - t < 3: pass"], check=True)
    print("GATE PASS"); sys.exit(0)
if mode == "orphan":   # a launcher that exits after 2 s, leaving a child that then holds 300 MB
    if rest and rest[0] == "launch":
        subprocess.Popen([sys.executable, "-I", "-c", "import time; time.sleep(2.5); b = bytearray(300 * 2**20); b[::4096] = b'1' * len(b[::4096]); time.sleep(8)"])
        time.sleep(2); sys.exit(0)
    subprocess.run([sys.executable, "-I", sys.argv[0], "orphan", "launch"], check=True)
    time.sleep(9); print("GATE PASS"); sys.exit(0)
if mode == "tree":   # a child that writes <file> after 4 s, unless the tree is killed first
    subprocess.Popen([sys.executable, "-I", "-c", "import sys, time; time.sleep(4); open(sys.argv[1], 'w').close()", rest[0]])
    time.sleep(30); print("GATE PASS"); sys.exit(0)
sys.exit(9)
PYEOF
JP="python -I '$J/job.py'"
CD="$LIPOK_HOME/projects/o-r"
cat > "$CD/hub.json" <<JEOF
{"repo": "o/r", "jobs": {
 "pass": {"class": "build-quick", "backend": "$BE", "cmd": "$JP pass", "env": {"HUBVAR": "a b"},
          "result": {"exit_code": true, "last_line": "GATE PASS"}},
 "fail": {"class": "office", "backend": "$BE", "cmd": "$JP fail", "result": {"exit_code": true, "last_line": "GATE PASS"}},
 "mismatch": {"class": "office", "backend": "$BE", "cmd": "$JP mismatch", "result": {"exit_code": true, "last_line": "GATE PASS"}},
 "okline": {"class": "office", "backend": "$BE", "cmd": "$JP okline", "result": {"exit_code": false, "last_line": "OK "}},
 "exitonly": {"class": "office", "backend": "$BE", "cmd": "$JP mismatch"},
 "echo": {"class": "office", "backend": "$BE", "cmd": "$JP echo <out>"},
 "nostart": {"class": "office", "backend": "$BE", "cmd": "no-such-program-lipok-test"},
 "mem": {"class": "office", "backend": "$BE", "cmd": "$JP mem"},
 "burn": {"class": "office", "backend": "$BE", "cmd": "$JP burn"},
 "orphan": {"class": "office", "backend": "$BE", "cmd": "$JP orphan"},
 "refenv": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "env": {"A": "x", "B": "\$HOME", "C": "%HOME%"}},
 "sleep": {"class": "office", "backend": "$BE", "cmd": "$JP sleep 3"},
 "memcap": {"class": "office", "backend": "$BE", "cmd": "$JP memcap", "mem_limit": 0.0625,
            "result": {"exit_code": true, "last_line": "GATE PASS"}},
 "tree": {"class": "office", "backend": "$BE", "cmd": "$JP tree '$J/late-direct'", "timeout_min": 1},
 "treelock": {"class": "office", "backend": "$BE", "cmd": "$JP tree '$J/late-locked'", "resources": ["hubtest"]},
 "other": {"class": "office", "backend": "$OTHER", "cmd": "$JP pass"}}}
JEOF
git -C "$T/repo" init -q && git -C "$T/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m x
SHA=$(git -C "$T/repo" rev-parse HEAD)
inrepo() { (cd "$T/repo" && "$@"); }
# hr.py <field> [<job_name>]: a field of the last history line (of that job), as JSON.
cat > "$T/hr.py" <<'PYEOF'
import glob, json, os, sys
field, name = sys.argv[1], (sys.argv[2] if len(sys.argv) > 2 else None)
files = sorted(glob.glob(os.path.join(os.environ["LIPOK_HOME"], "hub", "history", "*.jsonl")))
recs = [json.loads(l) for f in files for l in open(f, encoding="utf-8").read().splitlines()]
recs = [r for r in recs if name is None or r["job_name"] == name]
print(json.dumps(recs[-1] if field == "." else recs[-1][field]) if recs else "NONE")
PYEOF
HR() { python -I "$T/hr.py" "$@"; }
ledger_empty() { [ -z "$(ls -A "$LIPOK_HOME/hub/ledger" 2>/dev/null)" ]; }

t run-help 0 "" -- python -I -c "import subprocess, sys; o = subprocess.run(sys.argv[1:], capture_output=True, text=True).stdout; assert o.startswith('run: ') and 'LIPOK_HUB_HEARTBEAT_S' in o, o" "${H[@]}" run --help
t run-no-repo 2 "$RU: --repo is required" -- "${H[@]}" run --job pass
t run-no-job 2 "$RU: --job is required" -- "${H[@]}" run --repo o/r
t run-bad-repo 2 "$RU: --repo must be owner/name, got 'o'" -- "${H[@]}" run --repo o --job pass
t run-bad-job 2 "$RU: --job is letters, digits, - and _, got '../x'" -- "${H[@]}" run --repo o/r --job ../x
t run-twice 2 "$RU: --job given twice" -- "${H[@]}" run --repo o/r --job pass --job=fail
t run-sha-check 2 "$RU: --sha-check is not built yet" -- "${H[@]}" run --repo o/r --job pass --sha-check
t run-priority-name 2 "$RU: --priority is a name (letters, digits, - and _), got '../x'" -- "${H[@]}" run --repo o/r --job pass --priority ../x
t run-priority-twice 2 "$RU: --priority given twice" -- "${H[@]}" run --repo o/r --job pass --priority a --priority=b
t run-unknown 2 "$RU: unknown argument --json" -- "${H[@]}" run --repo o/r --job pass --json
t run-empty-cmd 2 "$RU: nothing after --" -- "${H[@]}" run --repo o/r --job pass --
t run-inner-alone 2 "$RU" -- "${H[@]}" run --repo o/r --job pass --job-id x
t run-inner-bad-id 2 "$RU" -- "${H[@]}" run --repo o/r --job pass --inner --job-id ../x --control "$T" --output "$T/x" --since 1
t run-inner-bad-since 2 "$RU" -- "${H[@]}" run --repo o/r --job pass --inner --job-id h-20260101-000000-abcdef --control "$T" --output "$T/x" --since nan
t run-env-reference 4 "REFUSED job refenv env B, C: a reference (\$VAR, %VAR%, ...) would reach the job as literal text; hub run expands nothing, and the job inherits the caller's environment" -- "${H[@]}" run --repo o/r --job refenv
t run-out-needed 2 "$RU: the command names <out>; give --out DIR" -- "${H[@]}" run --repo o/r --job echo
t run-no-config 3 "NO HUB CONFIG $CH/projects/o-n/hub.json" -- "${H[@]}" run --repo o/n --job pass
t run-no-job-there 3 "NO JOB nope in $CH/projects/o-r/hub.json" -- "${H[@]}" run --repo o/r --job nope
t run-backend 4 "REFUSED job other runs on the $OTHER backend; this machine's is $BE" -- "${H[@]}" run --repo o/r --job other
mkdir -p "$LIPOK_HOME/projects/o-x"
echo '{"repo": "o/x", "jobs": {"gate": {"class": "huge", "backend": "posix", "cmd": "x"}}}' > "$LIPOK_HOME/projects/o-x/hub.json"
t run-config-fail 4 "CONFIG FAIL jobs.gate.class: 'huge' is not a class (heavy-emulator, build-gate, build-quick, office, vm-gate, bench)" -- "${H[@]}" run --repo o/x --job gate
t run-refusals-record-nothing 0 "" -- test ! -e "$RH"

# PASS: stdout and stderr together end with the job's own last line; the history line; no ledger left
inrepo "${H[@]}" run --repo o/r --job pass > "$T/run-pass.out" 2>&1; rc=$?
t run-pass-rc 0 "0" -- echo "$rc"
t run-pass-last 0 "GATE PASS" -- tail -1 "$T/run-pass.out"
t run-pass-says 0 "" -- grep -q "^HUB RUN PASS exit=0 reason=exit job=h-" "$T/run-pass.out"
t run-pass-ledger-gone 0 "" -- ledger_empty
t run-pass-ledger-folder 0 "" -- test -d "$LIPOK_HOME/hub/ledger"
cat > "$T/hist-check.py" <<'PYEOF'
import json, re, sys
rec, sha = json.loads(sys.argv[1]), sys.argv[2]
keys = {"schema", "job", "repo", "job_name", "class", "wait_s", "started", "ended", "duration_s", "cpu_s",
        "peak_commit", "peak_ws", "exit", "verdict", "sha", "reason"}
assert set(rec) == keys, sorted(set(rec) ^ keys)
assert rec["schema"] == 1 and rec["repo"] == "o/r" and rec["job_name"] == "pass" and rec["class"] == "build-quick", rec
assert re.fullmatch(r"h-\d{8}-\d{6}-[0-9a-f]{6}", rec["job"]), rec["job"]
assert rec["wait_s"] == 0 and rec["exit"] == 0 and rec["verdict"] == "PASS" and rec["reason"] == "exit", rec
assert rec["sha"] == sha, (rec["sha"], sha)
assert isinstance(rec["cpu_s"], float) and rec["cpu_s"] >= 0 and 0 <= rec["duration_s"] < 60, rec
assert rec["peak_ws"] is None or rec["peak_ws"] > 0, rec
assert rec["started"] <= rec["ended"] and re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", rec["started"]), rec
print("OK")
PYEOF
t run-pass-history 0 "OK" -- python -I "$T/hist-check.py" "$(HR . pass)" "$SHA"
t run-pass-month-file 0 "" -- test -f "$RH/$(HR started pass | cut -c2-8).jsonl"
# the job sees its id as LIPOK_JOB and env values literally: no shell expands $HOME or %HOME%
t run-pass-env 0 "" -- grep -qF "job pass LIPOK_JOB=$(HR job pass | tr -d '"') HUBVAR=a b" "$T/run-pass.out"
# outside a repository the sha is null
(cd "$T/norepo" && GIT_CEILING_DIRECTORIES="$T" "${H[@]}" run --repo o/r --job pass > "$T/run-norepo.out" 2>&1)
t run-norepo-sha 0 "null" -- HR sha pass

# the verdict by the job's result rule, and the exit code
s run-fail 4 inrepo "${H[@]}" run --repo o/r --job fail
t run-fail-last 0 "GATE FAIL" -- tail -1 "$T/run-fail.out"
t run-fail-verdict 0 '"FAIL" 1 "exit"' -- echo "$(HR verdict fail) $(HR exit fail) $(HR reason fail)"
s run-mismatch 4 inrepo "${H[@]}" run --repo o/r --job mismatch
t run-mismatch-verdict 0 '"RESULT MISMATCH"' -- HR verdict mismatch
s run-okline 0 inrepo "${H[@]}" run --repo o/r --job okline
t run-okline-verdict 0 '"PASS" 3' -- echo "$(HR verdict okline) $(HR exit okline)"
s run-exitonly 0 inrepo "${H[@]}" run --repo o/r --job exitonly
t run-exitonly-verdict 0 '"PASS"' -- HR verdict exitonly
s run-nostart 4 inrepo "${H[@]}" run --repo o/r --job nostart
t run-nostart-verdict 0 '"FAIL" null "exit"' -- echo "$(HR verdict nostart) $(HR exit nostart) $(HR reason nostart)"
t run-nostart-said 0 "" -- grep -q "^HUB RUN the job could not start" "$T/run-nostart.out"
t run-nostart-ledger-gone 0 "" -- ledger_empty
# --out: <out> is replaced, and the output is kept in DIR/<job>.txt; `-- cmd` replaces the cmd
s run-out 0 inrepo "${H[@]}" run --repo o/r --job echo --out "$T/o 1"
t run-out-file 0 "" -- python -I -c "import sys; f, o = (open(x, 'rb').read() for x in sys.argv[1:]); assert f and o.endswith(f) and b'HUB RUN ' not in f, (f, o)" "$T/o 1/echo.txt" "$T/run-out.out"
t run-out-replaced 0 "" -- python -I -c "import os, sys; assert os.path.samefile(sys.argv[1], sys.argv[2]), sys.argv" "$(tail -1 "$T/run-out.out" | tr -d '\r')" "$T/o 1"
s run-adhoc 0 inrepo "${H[@]}" run --repo o/r --job exitonly --out "$T/o2" -- python -I "$J/job.py" echo adhoc "<out>/x"
t run-adhoc-last 0 "" -- python -I -c "import sys; w = sys.argv[1].split(); assert w[0] == 'adhoc' and w[1].endswith('/x') and '<out>' not in w[1], w" "$(tail -1 "$T/run-adhoc.out")"
t run-adhoc-recorded 0 '"PASS" "exitonly"' -- echo "$(HR verdict) $(HR job_name)"

# the working set peak over the job's tree (the memory is its child's), and the commit peak (Windows Job Object; null on POSIX)
s run-mem 0 inrepo "${H[@]}" run --repo o/r --job mem
t run-mem-ws 0 "OK" -- python -I -c "import json, sys; r = json.loads(sys.argv[1]); assert r['peak_ws'] is not None and r['peak_ws'] > 200 * 2**20, r; c = r['peak_commit']; assert (c is None) == (sys.argv[2] == 'posix') and (c is None or c > 200 * 2**20), r; print('OK')" "$(HR . mem)" "$BE"

# the CPU of a child that exited before its parent is counted (on Linux through the exited root)
s run-burn 0 inrepo "${H[@]}" run --repo o/r --job burn
t run-burn-cpu 0 "" -- python -I -c "import json, sys; r = json.loads(sys.argv[1]); assert r['cpu_s'] >= 2.5, r" "$(HR . burn)"
# mem_limit: the job is held at 64 MB; on Windows the hub reads the violation from the job itself,
# kills its own tree and records reason memory-limit (the job's own exit would have been 0, after
# 10 s). Where the runner cannot enforce it (a Linux without a delegated cgroup, as on CI) the run
# goes on unchanged after a named skip line, and history says so.
inrepo "${H[@]}" run --repo o/r --job memcap > "$T/run-memcap.out" 2>&1; rc=$?
MJID=$(sed -n 's/^HUB RUN .* job=\(h-[0-9a-f-]*\) .*/\1/p' "$T/run-memcap.out" | tr -d '\r')
"${H[@]}" why "$MJID" > "$T/why-memcap.out" 2>&1; wrc=$?
cat > "$T/memcap-check.py" <<'PYEOF'
import json, sys
rec, out, why, rc, wrc, be = json.loads(sys.argv[1]), open(sys.argv[2]).read(), open(sys.argv[3]).read(), int(sys.argv[4]), int(sys.argv[5]), sys.argv[6]
skipped = "HUB RUN memory limit skipped: " in out
assert not (skipped and be == "windows"), out
assert rec["mem_limit"]["bytes"] == 64 * 2**20, rec
last = why.strip().splitlines()[-1]
if skipped:
    reason = out.split("HUB RUN memory limit skipped: ", 1)[1].splitlines()[0]
    assert reason.strip() and rec["mem_limit"] == {"bytes": 64 * 2**20, "enforced": False, "skipped": reason}, rec
    assert rc == 0 and rec["verdict"] == "PASS" and rec["reason"] == "exit" and "HELD" in out, (rc, rec, out)
    assert "memory limit 0.0625 GB, skipped: " + reason in why and last == "WHY %s ended PASS" % rec["job"], why
    print("memcap: memory limit skipped (named): " + reason)
else:
    assert rec["mem_limit"] == {"bytes": 64 * 2**20, "enforced": True, "hit": True}, rec
    assert rc == 6 and rec["verdict"] == "KILLED" and rec["reason"] == "memory-limit", (rc, rec, out)
    assert "reason=memory-limit" in out and "HELD" not in out and rec["duration_s"] < 9, (rec, out)
    assert "reason memory-limit" in why and "memory limit 0.0625 GB, enforced" in why, why
    assert last == "WHY %s ended KILLED" % rec["job"] and wrc == 0, (wrc, why)
    print("memcap: memory limit enforced")
print("OK")
PYEOF
t run-memcap 0 "OK" -- python -I "$T/memcap-check.py" "$(HR . memcap)" "$T/run-memcap.out" "$T/why-memcap.out" "$rc" "$wrc" "$BE"
python -I "$T/memcap-check.py" "$(HR . memcap)" "$T/run-memcap.out" "$T/why-memcap.out" "$rc" "$wrc" "$BE" 2>&1 | tail -2 | head -1
t run-memcap-ledger-gone 0 "" -- ledger_empty
# a process whose launcher exited is still counted in the working set (seen in an earlier sample)
s run-orphan 0 inrepo "${H[@]}" run --repo o/r --job orphan
t run-orphan-ws 0 "" -- python -I -c "import json, sys; r = json.loads(sys.argv[1]); assert r['peak_ws'] is not None and r['peak_ws'] > 200 * 2**20, r" "$(HR . orphan)"
# runprobe.py <out json> <stop|wait> <lipok.py> <hub cmd...>: starts the hub run in its own group,
# reads the ledger while it runs (and `lock show hubtest`), sends a stop request (SIGTERM; Ctrl-Break
# on Windows) once the job runs when asked, and writes what it saw.
cat > "$T/runprobe.py" <<'PYEOF'
import glob, json, os, signal, subprocess, sys, time
out, action, lipok, cmd = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
nt = os.name == "nt"
ledger = os.path.join(os.environ["LIPOK_HOME"], "hub", "ledger")
p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                     creationflags=subprocess.CREATE_NEW_PROCESS_GROUP if nt else 0)
seen, beats, sizes, lock, skip = [], set(), set(), None, None
deadline = time.time() + 60
stopped = False
while p.poll() is None and time.time() < deadline:
    for f in glob.glob(os.path.join(ledger, "*.json")):
        try:
            e = json.load(open(f, encoding="utf-8"))
        except (OSError, ValueError):
            continue   # replaced as it was read (Windows)
        seen.append(e); beats.add(e["heartbeat"]); sizes.add(e["output_size"])
        if lock is None and e["pid"] is not None:
            lock = subprocess.run([sys.executable, "-I", lipok, "lock", "show", "hubtest"], capture_output=True, text=True).stdout.strip()
    if action == "stop" and not stopped and seen and seen[-1]["pid"] is not None and time.time() > deadline - 58:
        stopped = True
        try:
            p.send_signal(signal.CTRL_BREAK_EVENT if nt else signal.SIGTERM)
        except OSError as e:
            p.kill(); skip = f"SKIP no console: {e}"
    time.sleep(0.1)
try:
    so = p.communicate(timeout=30)[0].decode("utf-8", "replace")
except subprocess.TimeoutExpired:
    p.kill(); so = "hung"
json.dump({"rc": p.returncode, "out": so, "seen": seen, "beats": sorted(beats), "sizes": sorted(sizes),
           "lock": lock, "skip": skip, "probe_pid": p.pid}, open(out, "w", encoding="utf-8"))
PYEOF
LP="$T/a b/lipok.py"
# the ledger entry while the job runs: written before and after the spawn, rewritten by the heartbeat
LIPOK_HUB_HEARTBEAT_S=0.3 inrepo python -I "$T/runprobe.py" "$T/beat.json" wait "$LP" "${H[@]}" run --repo o/r --job sleep
cat > "$T/beat-check.py" <<'PYEOF'
import json, sys
r = json.load(open(sys.argv[1], encoding="utf-8"))
assert r["rc"] == 0 and r["out"].rstrip().splitlines()[-1] == "GATE PASS", r
keys = {"schema", "job", "repo", "job_name", "class", "vector", "owner", "pid", "pid_start", "started",
        "heartbeat", "output", "output_size", "cpu_s"}
spawned = [e for e in r["seen"] if e["pid"] is not None]
assert spawned, r["seen"]
for e in r["seen"]:
    assert set(e) == keys, sorted(set(e) ^ keys)
    assert e["schema"] == 1 and e["job_name"] == "sleep" and e["class"] == "office" and e["repo"] == "o/r", e
    assert e["vector"] == {"cpu": 1, "ws_gb": 1, "commit_gb": 1, "pool": None, "resources": []}, e
    assert e["owner"]["pid"] == r["probe_pid"] and isinstance(e["owner"]["pid_start"], int), (e, r["probe_pid"])
e = spawned[-1]
assert isinstance(e["pid_start"], int) and e["pid"] != r["probe_pid"], e
assert len(r["beats"]) >= 2, r["beats"]             # rewritten every 0.3 s over a 3 s job
assert max(r["sizes"]) > 0, r["sizes"]              # the job's first line was flushed
assert e["output"].endswith("/output.txt"), e
print("OK")
PYEOF
t run-heartbeat 0 "OK" -- python -I "$T/beat-check.py" "$T/beat.json"
t run-heartbeat-ledger-gone 0 "" -- ledger_empty
# TIMEOUT: the job's own tree is killed (its child never writes), reason timeout, exit 5
LIPOK_HUB_TIMEOUT_S=1.5 s run-timeout 5 inrepo "${H[@]}" run --repo o/r --job tree
t run-timeout-verdict 0 '"TIMEOUT" "timeout"' -- echo "$(HR verdict tree) $(HR reason tree)"
t run-timeout-code 0 "" -- test "$(HR exit tree)" != null
# the hub ended the tree itself: no survivors are looked for, so none are reported
t run-timeout-no-survivors 0 "" -- python -I -c "import json, sys; r = json.loads(sys.argv[1]); assert 'survivors' not in r, r" "$(HR . tree)"
t run-timeout-no-survivor-line 1 "" -- grep -q "HUB RUN survivor" "$T/run-timeout.out"
t run-timeout-ledger-gone 0 "" -- ledger_empty
# the same under lock run: the lock is free afterwards
LIPOK_HUB_TIMEOUT_S=1.5 s run-timeout-locked 5 inrepo "${H[@]}" run --repo o/r --job treelock
t run-timeout-locked-verdict 0 '"TIMEOUT" "timeout"' -- echo "$(HR verdict treelock) $(HR reason treelock)"
t run-timeout-locked-free 0 "hubtest: free" -- python -I "$T/a b/lipok.py" lock show hubtest
# KILLED: a stop request to hub run itself, direct and under lock run; the lock is held while the
# job runs and released after
inrepo python -I "$T/runprobe.py" "$T/kill-direct.json" stop "$LP" "${H[@]}" run --repo o/r --job tree
inrepo python -I "$T/runprobe.py" "$T/kill-locked.json" stop "$LP" "${H[@]}" run --repo o/r --job treelock
cat > "$T/kill-check.py" <<'PYEOF'
import json, sys
r, locked = json.load(open(sys.argv[1], encoding="utf-8")), sys.argv[2] == "locked"
if r["skip"]:
    print(r["skip"]); sys.exit(0)
assert r["rc"] == 6, r
assert "HUB RUN KILLED " in r["out"] and " reason=killed " in r["out"], r["out"]
assert r["out"].rstrip().splitlines()[-1].startswith("job tree "), r["out"]   # the job's own last line
if locked:
    assert r["lock"] and r["lock"].startswith("hubtest: o/r:hub/h-"), r["lock"]
    assert "RELEASED hubtest" in r["out"], r["out"]
print("OK")
PYEOF
killed=0
for k in direct locked; do
  out=$(python -I "$T/kill-check.py" "$T/kill-$k.json" "$k")
  case "$out" in
    SKIP*) echo "$out (hub run KILLED $k not run)" ;;
    *) t "run-killed-$k" 0 "OK" -- echo "$out"; killed=$((killed+1)) ;;
  esac
done
if [ "$killed" = 2 ]; then
  t run-killed-history 0 '"KILLED" "killed" "KILLED"' -- echo "$(HR verdict treelock) $(HR reason treelock) $(HR verdict tree)"
  t run-killed-ledger-gone 0 "" -- ledger_empty
  t run-killed-lock-free 0 "hubtest: free" -- python -I "$LP" lock show hubtest
  sleep 4   # past the 4 s after which a surviving child would have written its file
  t run-trees-gone 0 "" -- test ! -e "$J/late-direct" -a ! -e "$J/late-locked"
fi
# a locked run that ends normally releases its lock too, and its history says it did not wait
s run-locked-pass 0 inrepo "${H[@]}" run --repo o/r --job treelock -- python -I "$J/job.py" pass
t run-locked-pass-last 0 "GATE PASS" -- tail -1 "$T/run-locked-pass.out"
t run-locked-pass-wait 0 "" -- python -I -c "import json, sys; r = json.loads(sys.argv[1]); assert r['verdict'] == 'PASS' and type(r['wait_s']) is int and 0 <= r['wait_s'] < 10, r" "$(HR . treelock)"
t run-locked-pass-free 0 "hubtest: free" -- python -I "$LP" lock show hubtest
# hub sample records carry their schema
s sample-schema 0 "${H[@]}" sample --json
t sample-schema-1 0 "" -- python -I -c "import json, sys; assert json.loads(open(sys.argv[1]).read().splitlines()[-1])['schema'] == 1" "$T/sample-schema.out"
# hub run under admission: a repository with "schedule": true. The record-only runs above left
# no admission state behind.
t sched-record-only-untouched 0 "" -- test ! -e "$LIPOK_HOME/hub/admit.lock" -a ! -e "$LIPOK_HOME/hub/queue"
t sched-pieces 0 "OK admit-fixture" -- "${P[@]}" admit-fixture "$T/admit"
t queue-pieces 0 "OK queue-fixture" -- "${P[@]}" queue-fixture "$T/queuefix"
t queue-output 0 "OK queue-output" -- "${P[@]}" queue-output "$T/queueout"
AJ="$T/adm"; mkdir -p "$AJ"
# adm.py <name> <seconds> <dir>: <dir>/<name>-<pid>.s and .e hold the job's start and end time
cat > "$J/adm.py" <<'PYEOF'
import os, sys, time
name, secs, d = sys.argv[1], float(sys.argv[2]), sys.argv[3]
os.makedirs(d, exist_ok=True)
tag = os.path.join(d, "%s-%d" % (name, os.getpid()))
open(tag + ".s", "w").write(repr(time.time()))
time.sleep(secs)
open(tag + ".e", "w").write(repr(time.time()))
print("GATE PASS")
PYEOF
# overlap.py <dir> [<exclusive name>]: how many jobs ran at once at most, the order they started
# in, and how many runs overlapped a run of the exclusive name
cat > "$T/overlap.py" <<'PYEOF'
import glob, os, sys
d, excl = sys.argv[1], (sys.argv[2] if len(sys.argv) > 2 else None)
iv = []
for s in glob.glob(os.path.join(d, "*.s")):
    tag = s[:-2]
    e = float(open(tag + ".e").read()) if os.path.exists(tag + ".e") else None
    iv.append((os.path.basename(tag).rsplit("-", 1)[0], float(open(s).read()), e))
ev = sorted([(a, 1) for _, a, _ in iv] + [(b, -1) for _, _, b in iv if b is not None])
cur = mx = 0
for _, k in ev:
    cur += k; mx = max(mx, cur)
bad = [1 for x in iv for y in iv if excl and x is not y and x[0] == excl and x[1] < (y[2] or 1e18) and y[1] < (x[2] or 1e18)]
order = ",".join(n for n, _, _ in sorted(iv, key=lambda x: x[1]))
print("n=%d ended=%d max=%d excl=%d order=%s" % (len(iv), sum(1 for x in iv if x[2] is not None), mx, len(bad), order))
PYEOF
AP="python -I '$J/adm.py'"
SD="$LIPOK_HOME/projects/o-s"; mkdir -p "$SD"
Z='"ws_gb": 0, "commit_gb": 0'
cat > "$SD/hub.json" <<JEOF
{"repo": "o/s", "schedule": true, "jobs": {
 "p": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "cpu": 0.5, $Z},
 "c": {"class": "office", "backend": "$BE", "cmd": "$AP c 1.5 '$AJ/conc'", $Z},
 "x": {"class": "office", "backend": "$BE", "cmd": "$AP x 0.7 '$AJ/excl'", "cpu": 0.1, $Z, "resources": ["hubadm-x"]},
 "lk": {"class": "office", "backend": "$BE", "cmd": "$JP sleep 2", "cpu": 0.5, $Z, "resources": ["hubtest"]},
 "long": {"class": "office", "backend": "$BE", "cmd": "$AP long 3 '$AJ/bench'", $Z},
 "bench": {"class": "bench", "backend": "$BE", "cmd": "$AP bench 1.5 '$AJ/bench'"},
 "short": {"class": "office", "backend": "$BE", "cmd": "$AP short 0.5 '$AJ/bench'", $Z},
 "big": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "cpu": 5, $Z},
 "slow": {"class": "office", "backend": "$BE", "cmd": "$JP sleep 2", $Z},
 "cr2": {"class": "office", "backend": "$BE", "cmd": "$JP pass", $Z, "resources": ["hubcr-b", "hubcr-a"]},
 "ta": {"class": "office", "backend": "$BE", "cmd": "$AP ta 1 '$AJ/take'", "cpu": 2, $Z},
 "tb": {"class": "office", "backend": "$BE", "cmd": "$AP tb 4 '$AJ/take'", "cpu": 2, $Z},
 "g": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "ws_gb": 1, "commit_gb": 0}}}
JEOF
SCH=(env LIPOK_HUB_ADMIT_POLL_S=0.2 "${H[@]}")
MJ="$LIPOK_HOME/hub/machine.json"
QD="$LIPOK_HOME/hub/queue"; LK="$LIPOK_HOME/locks"
# schedule is a bool, and needs machine.json; without it nothing runs and nothing is written
mkdir -p "$LIPOK_HOME/projects/o-sx"
echo '{"repo": "o/sx", "schedule": "yes", "jobs": {"p": {"class": "office", "backend": "posix", "cmd": "x"}}}' > "$LIPOK_HOME/projects/o-sx/hub.json"
t sched-config-bool 4 "CONFIG FAIL schedule: true or false, not 'yes'" -- "${H[@]}" config-check --repo o/sx
rm -f "$MJ"
t sched-config-machine 4 "CONFIG FAIL schedule: true needs $CH/hub/machine.json (the machine budget)" -- "${H[@]}" config-check --repo o/s
t sched-run-machine 4 "CONFIG FAIL schedule: true needs $CH/hub/machine.json (the machine budget)" -- inrepo "${SCH[@]}" run --repo o/s --job p
t sched-run-machine-nothing 0 "" -- test ! -e "$QD" -a ! -e "$LIPOK_HOME/hub/admit.lock"
echo '{"cpu": 2, "ws_gb": 8, "commit_gb": 8}' > "$MJ"
t sched-config-ok 0 "CONFIG OK" -- "${H[@]}" config-check --repo o/s
t sched-never 4 "REFUSED job big can never be admitted: cpu 5 is more than the machine budget 2" -- inrepo "${SCH[@]}" run --repo o/s --job big
# admitted at once on an empty ledger; the history line keeps its keys; nothing is left behind
s sched-pass 0 inrepo "${SCH[@]}" run --repo o/s --job p
t sched-pass-last 0 "GATE PASS" -- tail -1 "$T/sched-pass.out"
t sched-pass-said 0 "" -- grep -q "^HUB RUN admitted job h-.* after 0s" "$T/sched-pass.out"
t sched-pass-history 0 "OK" -- python -I -c "import json, sys; r = json.loads(sys.argv[1]); k = {'schema', 'job', 'repo', 'job_name', 'class', 'wait_s', 'started', 'ended', 'duration_s', 'cpu_s', 'peak_commit', 'peak_ws', 'exit', 'verdict', 'sha', 'reason'}; assert set(r) == k and r['verdict'] == 'PASS' and r['repo'] == 'o/s' and r['sha'] == sys.argv[2], r; print('OK')" "$(HR . p)" "$SHA"
t sched-pass-clean 0 "" -- python -I -c "import os, sys; h = sys.argv[1]; assert not os.listdir(os.path.join(h, 'ledger')), 'ledger'; assert not os.path.exists(os.path.join(h, 'admit.lock')), 'admit.lock'; assert not os.path.exists(os.path.join(h, 'queue')), 'queue'" "$LIPOK_HOME/hub"
# the ledger entry and the lock while the job runs: the additive fields, meta.json naming the job
# and its root, the holder in lipok.py's format, lock show reading the owner as alive
LIPOK_HUB_ADMIT_POLL_S=0.2 LIPOK_HUB_HEARTBEAT_S=0.3 inrepo python -I "$T/runprobe.py" "$T/sched-beat.json" wait "$LP" "${H[@]}" run --repo o/s --job lk
cat > "$T/sched-beat-check.py" <<'PYEOF'
import json, sys
r = json.load(open(sys.argv[1], encoding="utf-8"))
assert r["rc"] == 0 and r["out"].rstrip().splitlines()[-1] == "GATE PASS", r
spawned = [e for e in r["seen"] if e["pid"] is not None]
assert spawned and r["seen"], r["seen"]
for e in r["seen"]:
    assert e["admitted"] is True and e["locks"] == ["hubtest"] and e["priority"] is None, e
    assert e["owner"]["pid"] == r["probe_pid"] and e["pid_space"] and e["enqueued"].endswith("Z"), e
    assert e["vector"] == {"cpu": 0.5, "ws_gb": 0, "commit_gb": 0, "pool": None, "resources": ["hubtest"]}, e
e = spawned[-1]
assert e["sha"] == sys.argv[2] and "spawned" in e and e["wait_s"] == 0 and "peak_ws" in e, e
assert len(r["beats"]) >= 2, r["beats"]
lock = r["lock"]
assert lock.startswith("hubtest: o/s:hub/%s since " % e["job"]) and " pid=%d command=" % r["probe_pid"] in lock and lock.endswith(" alive"), lock
print("OK")
PYEOF
t sched-entry 0 "OK" -- python -I "$T/sched-beat-check.py" "$T/sched-beat.json" "$SHA"
t sched-entry-lock-free 0 "hubtest: free" -- python -I "$LP" lock show hubtest
t sched-entry-ledger-gone 0 "" -- ledger_empty
# several hub runs at once never over-admit: by the budget (cpu 2, each needs 1) and by a lock
pids=()
for i in 1 2 3 4 5; do inrepo "${SCH[@]}" run --repo o/s --job c > "$T/conc-$i.out" 2>&1 & pids+=($!); done
rcs=""; for p in "${pids[@]}"; do wait "$p"; rcs="$rcs$?"; done
t sched-conc-rc 0 "00000" -- echo "$rcs"
t sched-conc-max 0 "n=5 ended=5 max=2 excl=0" -- python -I -c "import subprocess, sys; print(subprocess.run([sys.executable, '-I'] + sys.argv[1:], capture_output=True, text=True).stdout.split(' order=')[0])" "$T/overlap.py" "$AJ/conc"
t sched-conc-queued 0 "" -- grep -q "^HUB RUN queued job h-.*: cpu 2/2 reserved, needs 1$" "$T"/conc-*.out
pids=()
for i in 1 2 3 4; do inrepo "${SCH[@]}" run --repo o/s --job x > "$T/excl-$i.out" 2>&1 & pids+=($!); done
rcs=""; for p in "${pids[@]}"; do wait "$p"; rcs="$rcs$?"; done
t sched-excl-rc 0 "0000" -- echo "$rcs"
t sched-excl-max 0 "n=4 ended=4 max=1 excl=0" -- python -I -c "import subprocess, sys; print(subprocess.run([sys.executable, '-I'] + sys.argv[1:], capture_output=True, text=True).stdout.split(' order=')[0])" "$T/overlap.py" "$AJ/excl"
t sched-excl-held 0 "" -- grep -q "^HUB RUN queued job h-.*: \(lock hubadm-x held by o/s:hub/h-\|queued behind job h-\)" "$T"/excl-*.out
t sched-excl-free 0 "hubadm-x: free" -- python -I "$LP" lock show hubadm-x
t sched-excl-ledger-gone 0 "" -- ledger_empty
# waitfor.py <seconds> <glob> [<text>]: until a file matching the glob (holding the text) exists
cat > "$T/waitfor.py" <<'PYEOF'
import glob, sys, time
end = time.time() + float(sys.argv[1])
while time.time() < end:
    for f in glob.glob(sys.argv[2]):
        try:
            if len(sys.argv) < 4 or sys.argv[3] in open(f, encoding="utf-8").read():
                print("OK"); sys.exit(0)
        except OSError:
            pass
    time.sleep(0.05)
print("TIMEOUT " + " ".join(sys.argv[2:])); sys.exit(1)
PYEOF
# bench needs an empty ledger, and nothing is admitted while it runs. A waiting bench is a blocked
# head like any other: here it is starved at once (LIPOK_HUB_STARVATION_S), so short cannot pass it
# (the queue tests below show backfill past a head that has not starved)
BS=(env LIPOK_HUB_STARVATION_S=0.001 "${SCH[@]}")
inrepo "${BS[@]}" run --repo o/s --job long > "$T/bench-long.out" 2>&1 & b1=$!
python -I "$T/waitfor.py" 20 "$LIPOK_HOME/hub/ledger/*.json" > /dev/null
inrepo "${BS[@]}" run --repo o/s --job bench > "$T/bench-bench.out" 2>&1 & b2=$!
python -I "$T/waitfor.py" 20 "$QD/*.json" "bench needs an empty ledger" > /dev/null
inrepo "${BS[@]}" run --repo o/s --job short > "$T/bench-short.out" 2>&1 & b3=$!
wait $b1; r1=$?; wait $b2; r2=$?; wait $b3; r3=$?
t sched-bench-rc 0 "000" -- echo "$r1$r2$r3"
t sched-bench-order 0 "n=3 ended=3 max=1 excl=0 order=long,bench,short" -- python -I "$T/overlap.py" "$AJ/bench" bench
t sched-bench-waited 0 "" -- grep -q "^HUB RUN queued job h-.*: bench needs an empty ledger: 1 job(s) running$" "$T/bench-bench.out"
t sched-bench-closed 0 "" -- grep -q "^HUB RUN queued job h-.*: \(bench job h-.* is running: admission is closed\|starvation hold: head job h-.* (bench) waited [0-9]*s; it waits for bench needs an empty ledger: 1 job(s) running\)$" "$T/bench-short.out"
t sched-bench-lock-free 0 "machine: free" -- python -I "$LP" lock show machine
# killq.py <stop|kill> <hub cmd...>: waits until the run is queued with a guard reason, then sends a
# stop request (SIGTERM; Ctrl-Break on Windows) or kills it by its own pid
cat > "$T/killq.py" <<'PYEOF'
import glob, json, os, signal, subprocess, sys, time
action, cmd = sys.argv[1], sys.argv[2:]
nt = os.name == "nt"
qd = os.path.join(os.environ["LIPOK_HOME"], "hub", "queue")
p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                     creationflags=subprocess.CREATE_NEW_PROCESS_GROUP if nt else 0)
end, reason = time.time() + 30, None
while reason is None and time.time() < end and p.poll() is None:
    for f in glob.glob(os.path.join(qd, "*.json")):
        try:
            q = json.load(open(f, encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if q.get("pid") == p.pid and str(q.get("reason")).startswith("guard: "):
            reason = q["reason"]
    time.sleep(0.05)
skip = None
if action == "kill":
    p.kill()
else:
    try:
        p.send_signal(signal.CTRL_BREAK_EVENT if nt else signal.SIGTERM)
    except OSError as e:
        p.kill(); skip = "SKIP no console: %s" % e
out = p.communicate(timeout=30)[0].decode("utf-8", "replace")
left = [f for f in glob.glob(os.path.join(qd, "*.json")) if json.load(open(f, encoding="utf-8")).get("pid") == p.pid]
print(json.dumps({"rc": p.returncode, "reason": reason, "out": out, "left": len(left), "skip": skip}))
PYEOF
# a guard that could never hold is refused: by config-check, and by hub run before it queues
echo '{"cpu": 2, "ws_gb": 8, "commit_gb": 8, "guard": {"min_available_gb": 4000}}' > "$MJ"
s sched-guard-never-config 4 "${H[@]}" config-check --repo o/s
t sched-guard-never-config-why 0 "" -- grep -q "^CONFIG FAIL machine.json guard.min_available_gb: 4000 is not below this machine's physical memory ([0-9.]* GB): no job could ever be admitted$" "$T/sched-guard-never-config.out"
s sched-guard-never-run 4 inrepo "${SCH[@]}" run --repo o/s --job g
t sched-guard-never-run-why 0 "" -- grep -q "^REFUSED job g can never be admitted: guard.min_available_gb 4000 plus ws_gb 1 is more than this machine's physical memory [0-9.]* GB$" "$T/sched-guard-never-run.out"
t sched-guard-never-nothing 0 "" -- test -z "$(ls -A "$QD")"
# a guard that can hold but does not now: physical memory less 1.05 GB of headroom, for a job of 1 GB
FLOOR=$(python -I -c "import sys; sys.path.insert(0, sys.argv[1]); import importlib.util as u; s = u.spec_from_file_location('h', sys.argv[2]); m = u.module_from_spec(s); s.loader.exec_module(m); print('%.2f' % (m.take_sample(interval=0)['memory']['physical_total'] / 2**30 - 1.05))" "$T/a b" "$T/a b/lipok_hub.py")
echo "{\"cpu\": 2, \"ws_gb\": 8, \"commit_gb\": 8, \"guard\": {\"min_available_gb\": $FLOOR}}" > "$MJ"
t sched-guard-holdable-config 0 "CONFIG OK" -- "${H[@]}" config-check --repo o/s
LIPOK_HUB_ADMIT_POLL_S=0.2 inrepo python -I "$T/killq.py" stop "${H[@]}" run --repo o/s --job g > "$T/guard-stop.json"
gs=$(python -I -c "import json, sys; r = json.load(open(sys.argv[1], encoding='utf-8')); print(r['skip'] or '')" "$T/guard-stop.json")
[ -n "$gs" ] && echo "$gs (hub run stopped while queued not run)"
[ -z "$gs" ] && t sched-guard-stop 0 "OK" -- python -I -c "
import json, sys
r = json.load(open(sys.argv[1], encoding='utf-8'))
import re
assert r['reason'] and re.search(r' GB available, needs 1 GB plus [0-9.]+ GB headroom$', r['reason']), r
assert r['rc'] == 4 and r['out'].rstrip().splitlines()[-1].endswith('did not start (stopped while queued)') and r['left'] == 0, r
print('OK')" "$T/guard-stop.json"
LIPOK_HUB_ADMIT_POLL_S=0.2 inrepo python -I "$T/killq.py" kill "${H[@]}" run --repo o/s --job g > "$T/guard-kill.json"
t sched-guard-kill-left 0 "1" -- python -I -c "import json, sys; r = json.load(open(sys.argv[1], encoding='utf-8')); assert r['reason'], r; print(r['left'])" "$T/guard-kill.json"
echo '{"cpu": 2, "ws_gb": 8, "commit_gb": 8, "guard": {"min_available_gb": 0}}' > "$MJ"
# the dead waiter's queue entry is dropped: the next run is not queued behind it
s sched-guard-after 0 inrepo "${SCH[@]}" run --repo o/s --job p
t sched-guard-not-behind 0 "" -- test -z "$(grep 'queued' "$T/sched-guard-after.out")"
t sched-guard-queue-empty 0 "" -- test -z "$(ls -A "$QD")"
echo '{"cpu": 2, "ws_gb": 8, "commit_gb": 8}' > "$MJ"
# crash recovery, one test per row of the crash table: the process ends at once at that point
# (LIPOK_HUB_TEST_CRASH), the next admission reaps what it left once its owner is provably dead
# and its heartbeat is older than LIPOK_HUB_REAP_STALE_S
CR=(env LIPOK_HUB_REAP_STALE_S=1 LIPOK_HUB_ADMIT_STALE_S=1 LIPOK_HUB_ADMIT_POLL_S=0.2 "${H[@]}")
jid() { grep -o "admitted job h-[0-9]*-[0-9]*-[0-9a-f]*" "$1" | head -1 | cut -d' ' -f3; }
hist_of() { python -I -c "
import glob, json, os, sys
f = glob.glob(os.path.join(os.environ['LIPOK_HOME'], 'hub', 'history', '*.jsonl'))
r = [json.loads(l) for x in f for l in open(x, encoding='utf-8').read().splitlines() if json.loads(l)['job'] == sys.argv[1]]
print(json.dumps(r))" "$1"; }
# 1. after taking some locks, before the ledger entry (inside admit.lock)
s sched-crash-lock 70 inrepo env LIPOK_HUB_TEST_CRASH=after-lock "${CR[@]}" run --repo o/s --job cr2
t sched-crash-lock-left 0 "" -- test -f "$LK/hubcr-a/meta.json" -a ! -e "$LK/hubcr-b" -a -e "$LIPOK_HOME/hub/admit.lock"
t sched-crash-lock-meta 0 "OK" -- python -I -c "import json, sys; m = json.load(open(sys.argv[1], encoding='utf-8')); assert set(m) == {'job', 'pid', 'pid_start', 'pid_space', 'heartbeat', 'since'}, m; print('OK')" "$LK/hubcr-a/meta.json"
sleep 2.5
s sched-crash-lock-recover 0 inrepo "${CR[@]}" run --repo o/s --job p
t sched-crash-lock-takeover 0 "" -- grep -q "^HUB RUN took over admit.lock (older than 1s)" "$T/sched-crash-lock-recover.out"
t sched-crash-lock-reaped 0 "" -- grep -q "^HUB RUN reaped lock hubcr-a of job h-" "$T/sched-crash-lock-recover.out"
t sched-crash-lock-free 0 "hubcr-a: free" -- python -I "$LP" lock show hubcr-a
t sched-crash-lock-log 0 "" -- grep -q " hubcr-a held by \[o/s:hub/h-.* since .*\] reaped by hub: job h-.* dead" "$LK/broken.log"
# 2. after the ledger entry, before the job started: reaped, no history line (nothing ran)
s sched-crash-ledger 70 inrepo env LIPOK_HUB_TEST_CRASH=after-ledger "${CR[@]}" run --repo o/s --job p
J2=$(jid "$T/sched-crash-ledger.out")
t sched-crash-ledger-left 0 "null" -- python -I -c "import json, sys; print(json.dumps(json.load(open(sys.argv[1], encoding='utf-8'))['pid']))" "$LIPOK_HOME/hub/ledger/$J2.json"
sleep 2.5
s sched-crash-ledger-recover 0 inrepo "${CR[@]}" run --repo o/s --job p
t sched-crash-ledger-reaped 0 "" -- grep -q "^HUB RUN reaped job $J2 (owner dead)$" "$T/sched-crash-ledger-recover.out"
t sched-crash-ledger-nohist 0 "[]" -- hist_of "$J2"
t sched-crash-ledger-log 0 "" -- grep -q " ledger $J2 reaped by hub: owner pid [0-9]* and job pid None dead" "$LK/broken.log"
# 3. after the job started: the tree ends (Job Object; on POSIX the job runs out), then reaped by
# pid, with a recovered history line
s sched-crash-start 70 inrepo env LIPOK_HUB_TEST_CRASH=after-start "${CR[@]}" run --repo o/s --job slow
J3=$(jid "$T/sched-crash-start.out")
t sched-crash-start-left 0 "OK" -- python -I -c "import json, sys; e = json.load(open(sys.argv[1], encoding='utf-8')); assert type(e['pid']) is int and 'spawned' in e, e; print('OK')" "$LIPOK_HOME/hub/ledger/$J3.json"
sleep 3.5
s sched-crash-start-recover 0 inrepo "${CR[@]}" run --repo o/s --job p
t sched-crash-start-reaped 0 "" -- grep -q "^HUB RUN reaped job $J3 (owner dead), history recovered$" "$T/sched-crash-start-recover.out"
t sched-crash-start-hist 0 "OK" -- python -I -c "import json, sys; r = json.loads(sys.argv[1]); assert len(r) == 1 and r[0]['recovered'] is True and r[0]['verdict'] == 'KILLED' and r[0]['reason'] == 'parent-died' and r[0]['exit'] is None and r[0]['job_name'] == 'slow', r; print('OK')" "$(hist_of "$J3")"
# 4. after the job ended, before its history line and the release: the line from the entry
s sched-crash-end 70 inrepo env LIPOK_HUB_TEST_CRASH=after-end "${CR[@]}" run --repo o/s --job p
J4=$(jid "$T/sched-crash-end.out")
sleep 2.5
s sched-crash-end-recover 0 inrepo "${CR[@]}" run --repo o/s --job p
t sched-crash-end-reaped 0 "" -- grep -q "^HUB RUN reaped job $J4 (owner dead), history recovered$" "$T/sched-crash-end-recover.out"
t sched-crash-end-hist 0 "OK" -- python -I -c "import json, sys; r = json.loads(sys.argv[1]); assert len(r) == 1 and r[0]['recovered'] is True and r[0]['verdict'] == 'PASS' and r[0]['reason'] == 'exit' and r[0]['exit'] == 0 and r[0]['sha'] == sys.argv[2], r; print('OK')" "$(hist_of "$J4")" "$SHA"
t sched-crash-clean 0 "" -- python -I -c "import os, sys; h = sys.argv[1]; assert not os.listdir(os.path.join(h, 'hub', 'ledger')) and not os.path.exists(os.path.join(h, 'hub', 'admit.lock')), os.listdir(os.path.join(h, 'hub', 'ledger')); assert not [d for d in os.listdir(os.path.join(h, 'locks')) if d.startswith('hubcr')]" "$LIPOK_HOME"
# admit.lock held past its takeover time: the stalled holder (LIPOK_HUB_TEST_HOLD_S) is taken over,
# finds that out after writing its entry, removes it and tries again; the two jobs (each needs the
# whole cpu budget) never run at once, and the successor's lock is never removed by the stalled one.
# With LIPOK_HUB_SLOW_TESTS=1 the same runs once more on the real 120 s threshold (a 121 s hold).
takeover() { # takeover <tag> <hold s> [<stale s>]
  local tag="$1" hold="$2" st=(); [ -n "${3:-}" ] && st=(LIPOK_HUB_ADMIT_STALE_S="$3")
  rm -rf "$AJ/take"
  inrepo env LIPOK_HUB_TEST_HOLD_S="$hold" "${st[@]}" "${SCH[@]}" run --repo o/s --job ta > "$T/take-$tag-a.out" 2>&1 & local a=$!
  python -I "$T/waitfor.py" 20 "$LIPOK_HOME/hub/admit.lock" > /dev/null
  inrepo env "${st[@]}" "${SCH[@]}" run --repo o/s --job tb > "$T/take-$tag-b.out" 2>&1 & local b=$!
  wait $a; local ra=$?; wait $b; local rb=$?
  t "sched-take-$tag-rc" 0 "00" -- echo "$ra$rb"
  t "sched-take-$tag-lost" 0 "" -- grep -q "^HUB RUN queued job h-.*: admit.lock was taken over during this admission; trying again$" "$T/take-$tag-a.out"
  t "sched-take-$tag-took" 0 "" -- grep -q "^HUB RUN took over admit.lock" "$T/take-$tag-b.out"
  t "sched-take-$tag-order" 0 "n=2 ended=2 max=1 excl=0 order=tb,ta" -- python -I "$T/overlap.py" "$AJ/take"
  t "sched-take-$tag-clean" 0 "" -- test ! -e "$LIPOK_HOME/hub/admit.lock"
}
takeover knob 3 1
if [ "${LIPOK_HUB_SLOW_TESTS:-}" = 1 ]; then takeover real 121; fi
t sched-ledger-gone 0 "" -- ledger_empty
# a repository with "schedule": false stays record-only: no admission state, the record-only entry
mkdir -p "$LIPOK_HOME/projects/o-f"
sed -e 's/"repo": "o\/s", "schedule": true/"repo": "o\/f", "schedule": false/' "$SD/hub.json" > "$LIPOK_HOME/projects/o-f/hub.json"
rm -rf "$QD" "$LIPOK_HOME/hub/admit.lock"
LIPOK_HUB_HEARTBEAT_S=0.3 inrepo python -I "$T/runprobe.py" "$T/off-beat.json" wait "$LP" "${H[@]}" run --repo o/f --job lk
t sched-off-record-only 0 "OK" -- python -I -c "
import json, sys
r = json.load(open(sys.argv[1], encoding='utf-8'))
keys = {'schema', 'job', 'repo', 'job_name', 'class', 'vector', 'owner', 'pid', 'pid_start', 'started', 'heartbeat', 'output', 'output_size', 'cpu_s'}
assert r['rc'] == 0 and r['seen'] and all(set(e) == keys for e in r['seen']), r
assert r['lock'].startswith('hubtest: o/f:hub/h-') and ' command=' in r['lock'], r['lock']
print('OK')" "$T/off-beat.json"
t sched-off-untouched 0 "" -- test ! -e "$QD" -a ! -e "$LIPOK_HOME/hub/admit.lock"
# the queue: backfill and starvation, --priority, hub why for jobs and reservations, hub status from
# the ledger, hub reap, reserve/release/heartbeat, the ad-hoc history mark. Same machine.json budget
# (cpu 2) for every run here; the jobs are adm.py runs whose start and end times give the order.
QJ="$LIPOK_HOME/projects/o-q"; mkdir -p "$QJ"
cat > "$QJ/hub.json" <<JEOF
{"repo": "o/q", "schedule": true, "jobs": {
 "hold": {"class": "office", "backend": "$BE", "cmd": "$AP hold 8 '$AJ/fair'", "cpu": 1.5, $Z},
 "head": {"class": "office", "backend": "$BE", "cmd": "$AP head 0.5 '$AJ/fair'", "cpu": 2, $Z},
 "small": {"class": "office", "backend": "$BE", "cmd": "$AP small 0.5 '$AJ/fair'", "cpu": 0.5, $Z},
 "pa": {"class": "office", "backend": "$BE", "cmd": "$AP pa 0.3 '$AJ/fair'", "cpu": 2, $Z},
 "pb": {"class": "office", "backend": "$BE", "cmd": "$AP pb 0.3 '$AJ/fair'", "cpu": 2, $Z},
 "rl": {"class": "office", "backend": "$BE", "cmd": "$AP rl 0.3 '$AJ/rl'", "cpu": 0.1, $Z, "resources": ["hubres-a"]},
 "slow": {"class": "office", "backend": "$BE", "cmd": "$JP sleep 10", "cpu": 0.5, $Z},
 "c": {"class": "office", "backend": "$BE", "cmd": "$AP c 1 '$AJ/mix'", $Z}}}
JEOF
echo '{"cpu": 2, "ws_gb": 8, "commit_gb": 8, "priorities": ["gate"]}' > "$MJ"
mkdir -p "$QD"
QR=(env LIPOK_HUB_ADMIT_POLL_S=0.2 "${H[@]}")
ORD() { python -I "$T/overlap.py" "$@"; }
# fair <tag> <starvation s> <expected overlap line>: hold (1.5 of 2 cpu, 8 s) runs; head (2 cpu)
# queues behind the budget; then small (0.5 cpu), which fits. A head that has waited less than the
# starvation time is passed (backfill); one that has waited longer holds small back until it ran.
fair() {
  rm -rf "${AJ:?}/fair"
  inrepo env LIPOK_HUB_STARVATION_S="$2" "${QR[@]}" run --repo o/q --job hold > "$T/fair-$1-hold.out" 2>&1 & local a=$!
  python -I "$T/waitfor.py" 30 "$AJ/fair/hold-*.s" > /dev/null
  inrepo env LIPOK_HUB_STARVATION_S="$2" "${QR[@]}" run --repo o/q --job head > "$T/fair-$1-head.out" 2>&1 & local b=$!
  python -I "$T/waitfor.py" 30 "$QD/*.json" '"job_name": "head"' > /dev/null
  inrepo env LIPOK_HUB_STARVATION_S="$2" "${QR[@]}" run --repo o/q --job small > "$T/fair-$1-small.out" 2>&1 & local c=$!
  wait $a; local ra=$?; wait $b; local rb=$?; wait $c; local rc=$?
  t "queue-fair-$1-rc" 0 "000" -- echo "$ra$rb$rc"
  t "queue-fair-$1-order" 0 "$3" -- ORD "$AJ/fair"
}
fair backfill 3600 "n=3 ended=3 max=2 excl=0 order=hold,small,head"
t queue-fair-backfill-head 0 "" -- grep -q "^HUB RUN queued job h-.*: cpu 1.5/2 reserved, needs 2$" "$T/fair-backfill-head.out"
t queue-fair-backfill-small 0 "" -- test -z "$(grep 'queued' "$T/fair-backfill-small.out")"
fair starved 0.001 "n=3 ended=3 max=1 excl=0 order=hold,head,small"
t queue-fair-starved-small 0 "" -- grep -q "^HUB RUN queued job h-.*: starvation hold: head job h-.* (head) waited [0-9]*s; it waits for cpu 1.5/2 reserved, needs 2$" "$T/fair-starved-small.out"
# --priority: a listed priority comes before a run without one, whatever the time it queued
rm -rf "${AJ:?}/fair"
inrepo "${QR[@]}" run --repo o/q --job hold > "$T/prio-hold.out" 2>&1 & pa1=$!
python -I "$T/waitfor.py" 30 "$AJ/fair/hold-*.s" > /dev/null
inrepo "${QR[@]}" run --repo o/q --job pa > "$T/prio-pa.out" 2>&1 & pa2=$!
python -I "$T/waitfor.py" 30 "$QD/*.json" '"job_name": "pa"' > /dev/null
inrepo "${QR[@]}" run --repo o/q --job pb --priority gate > "$T/prio-pb.out" 2>&1 & pa3=$!
t queue-prio-queued 0 "OK" -- python -I "$T/waitfor.py" 30 "$QD/*.json" '"priority": "gate"'
wait $pa1; r1=$?; wait $pa2; r2=$?; wait $pa3; r3=$?
t queue-prio-rc 0 "000" -- echo "$r1$r2$r3"
t queue-prio-order 0 "n=3 ended=3 max=1 excl=0 order=hold,pb,pa" -- ORD "$AJ/fair"
t queue-prio-unknown 4 "REFUSED priority nope is not one of machine.json priorities (gate)" -- inrepo "${QR[@]}" run --repo o/q --job pa --priority nope
echo '{"cpu": 2, "ws_gb": 8, "commit_gb": 8}' > "$MJ"
t queue-prio-none-listed 4 "REFUSED priority default is not one of machine.json priorities (none listed)" -- inrepo "${QR[@]}" run --repo o/q --job pa --priority default
echo '{"cpu": 2, "ws_gb": 8, "commit_gb": 8, "priorities": ["gate"]}' > "$MJ"
s queue-prio-record-only 0 inrepo "${H[@]}" run --repo o/r --job pass --priority gate
t queue-prio-record-only-warn 0 "" -- grep -q '^WARNING --priority gate is ignored: a record-only run (no "schedule": true in hub.json) never waits for the machine$' "$T/queue-prio-record-only.out"
# reserve: usage, then three at once on cpu 2 (office: cpu 1 each): two are admitted, the third
# waits until one is released
RSU="USAGE hub reserve --repo R --class C [--resources a,b] --holder H"
t res-no-holder 2 "$RSU: --holder is required" -- "${H[@]}" reserve --repo o/r --class office
t res-bad-class 2 "$RSU: --class 'huge' is not a class (heavy-emulator, build-gate, build-quick, office, vm-gate, bench)" -- "${H[@]}" reserve --repo o/r --class huge --holder x
t res-bad-repo 2 "$RSU: --repo must be owner/name, got 'o'" -- "${H[@]}" reserve --repo o --class office --holder x
t res-bad-res 2 "$RSU: --resources 'A' is not a lock name (lower-case letters, digits, dashes)" -- "${H[@]}" reserve --repo o/r --class office --holder x --resources a,A
t res-twice-res 2 "$RSU: --resources names a lock twice" -- "${H[@]}" reserve --repo o/r --class office --holder x --resources a,a
t res-machine 2 "$RSU: --resources machine is reserved for the bench class" -- "${H[@]}" reserve --repo o/r --class office --holder x --resources machine
t res-long-holder 2 "$RSU: --holder is one printable line of at most 200 characters" -- "${H[@]}" reserve --repo o/r --class office --holder "$(printf 'x%.0s' $(seq 201))"
t res-unknown 2 "$RSU: unknown argument --json" -- "${H[@]}" reserve --repo o/r --class office --holder x --json
t res-never 4 "REFUSED class heavy-emulator can never be admitted: cpu 7 is more than the machine budget 2" -- "${H[@]}" reserve --repo o/r --class heavy-emulator --holder x
t rel-usage 2 "USAGE hub release --reservation ID: --reservation is required" -- "${H[@]}" release
t rel-bad-id 2 "USAGE hub release --reservation ID: not a reservation id (r-<UTC time>-<hex>): 'h-20260101-000000-abcdef'" -- "${H[@]}" release --reservation h-20260101-000000-abcdef
t hb-usage 2 "USAGE hub heartbeat ID: one reservation id" -- "${H[@]}" heartbeat
t hb-not-found 3 "NOT FOUND r-20260101-000000-abcdef (no such reservation: released, or reaped after its heartbeat stopped)" -- "${H[@]}" heartbeat r-20260101-000000-abcdef
LDIR="$LIPOK_HOME/hub/ledger"
rids() { ls "$LDIR" 2>/dev/null | grep '^r-' | sed 's/\.json$//'; }
pids=()
for i in 1 2 3; do "${QR[@]}" reserve --repo o/r --class office --holder "t:res-$i" > "$T/res-$i.out" 2>&1 & pids+=($!); done
t res-third-queued 0 "OK" -- python -I "$T/waitfor.py" 30 "$QD/r-*.json" '"reservation": true'
t res-two-in 0 "2" -- sh -c "ls '$LDIR' | grep -c '^r-'"
s res-status 0 "${H[@]}" status
t res-status-last 0 "STATUS running=0 reservations=2 queued=1" -- tail -1 "$T/res-status.out"
QID=$(ls "$QD" | grep '^r-' | head -1 | sed 's/\.json$//')
t res-why-queued 0 "WHY $QID queued: cpu 2/2 reserved, needs 1" -- "${H[@]}" why "$QID"
FIRST=$(rids | head -1)
t res-release 0 "RELEASED $FIRST locks=none" -- "${H[@]}" release --reservation "$FIRST"
rcs=""; for p in "${pids[@]}"; do wait "$p"; rcs="$rcs$?"; done
t res-all-rc 0 "000" -- echo "$rcs"
t res-all-reserved 0 "3" -- sh -c "grep -l '^RESERVED r-' '$T'/res-[123].out | wc -l | tr -d ' '"
t res-again-two 0 "2" -- sh -c "ls '$LDIR' | grep -c '^r-'"
for r in $(rids); do "${H[@]}" release --reservation "$r" > /dev/null; done
t res-none-left 0 "" -- test -z "$(rids)"
# a reservation's lock: no pid (lock show reads it as a holder only), a hub run that needs it waits
# for it and hub why names it; release frees it and the run goes on
s res-lock 0 "${QR[@]}" reserve --repo o/r --class office --holder t:lock --resources hubres-a
RL=$(tail -1 "$T/res-lock.out" | cut -d' ' -f2)
t res-lock-show 0 "" -- sh -c "python -I '$LP' lock show hubres-a | grep -q '^hubres-a: o/r:hub/$RL since [^ ]*\$'"
t res-lock-meta 0 "OK" -- python -I -c "import json, sys; m = json.load(open(sys.argv[1], encoding='utf-8')); assert m['job'] == sys.argv[2] and m['reservation'] is True and 'pid' not in m, m; print('OK')" "$LIPOK_HOME/locks/hubres-a/meta.json" "$RL"
rm -rf "${AJ:?}/rl"
inrepo "${QR[@]}" run --repo o/q --job rl > "$T/res-rl.out" 2>&1 & rlp=$!
python -I "$T/waitfor.py" 30 "$QD/h-*.json" '"job_name": "rl"' > /dev/null
RQ=$(ls "$QD" | grep '^h-' | head -1 | sed 's/\.json$//')
s res-lock-why 0 "${H[@]}" why "$RQ"
t res-lock-why-last 0 "" -- grep -q "^WHY $RQ queued: lock hubres-a held by o/r:hub/$RL for [0-9]*s, reservation $RL$" "$T/res-lock-why.out"
t res-lock-why-json 0 "OK" -- python -I -c "import json, subprocess, sys; r = json.loads(subprocess.run(sys.argv[2:], capture_output=True, text=True).stdout.splitlines()[-1]); assert r['state'] == 'queued' and r['reason'].startswith('lock hubres-a held by') and r['place'] == 1 and r['pid_state'] == 'alive', r; print('OK')" x "${H[@]}" why --json "$RQ"
t res-lock-release 0 "RELEASED $RL locks=hubres-a" -- "${H[@]}" release --reservation "$RL"
wait $rlp; t res-lock-run-rc 0 "0" -- echo $?
# admitted at once after the release (not 2 minutes later, when a stale orphan lock would be reaped)
t res-lock-run-prompt 0 "OK" -- python -I -c "import re, sys; n = int(re.search(r'admitted job h-\S+ after (\d+)s', open(sys.argv[1], encoding='utf-8').read()).group(1)); assert n < 60, n; print('OK')" "$T/res-rl.out"
t res-lock-run-ran 0 "n=1 ended=1 max=1 excl=0 order=rl" -- ORD "$AJ/rl"
t res-lock-free 0 "hubres-a: free" -- python -I "$LP" lock show hubres-a
t res-lock-why-ended 0 "WHY $RQ ended PASS" -- "${H[@]}" why "$RQ"
# heartbeat keeps a reservation; one whose heartbeat stopped is reaped (hub reap, or the next
# admission) on that alone; afterwards it is not found
s res-hb 0 "${QR[@]}" reserve --repo o/r --class office --holder t:hb
HB=$(tail -1 "$T/res-hb.out" | cut -d' ' -f2)
sleep 4   # older than the 3 s used next: only the heartbeat keeps it
s res-hb-beat 0 "${H[@]}" heartbeat "$HB"
t res-hb-beat-line 0 "" -- grep -q "^HEARTBEAT $HB [0-9T:-]*Z$" "$T/res-hb-beat.out"
t res-hb-fresh 0 "REAP dry-run reap=0 drop=0" -- env LIPOK_HUB_REAP_STALE_S=3 "${H[@]}" reap --dry-run
sleep 1.5
s res-hb-dry 0 env LIPOK_HUB_REAP_STALE_S=1 "${H[@]}" reap --dry-run
t res-hb-dry-last 0 "REAP dry-run reap=1 drop=0" -- tail -1 "$T/res-hb-dry.out"
t res-hb-dry-line 0 "" -- grep -q "^would reap reservation $HB: heartbeat .* stopped; a reservation has no process to prove dead$" "$T/res-hb-dry.out"
t res-hb-dry-kept 0 "" -- test -f "$LDIR/$HB.json"
t res-hb-dry-json 0 "OK" -- python -I -c "import json, subprocess, sys; r = json.loads(subprocess.run(sys.argv[2:], capture_output=True, text=True).stdout); assert r['dry_run'] is True and [x['id'] for x in r['reaped']] == [sys.argv[1]] and r['dropped'] == [], r; print('OK')" "$HB" env LIPOK_HUB_REAP_STALE_S=1 "${H[@]}" reap --dry-run --json
s res-hb-reap 0 env LIPOK_HUB_REAP_STALE_S=1 "${H[@]}" reap
t res-hb-reap-last 0 "REAP reaped=1 dropped=0" -- tail -1 "$T/res-hb-reap.out"
t res-hb-reap-said 0 "" -- grep -q "^HUB reaped reservation $HB (heartbeat stopped)$" "$T/res-hb-reap.out"
t res-hb-gone 3 "NOT FOUND $HB (no such reservation: released, or reaped after its heartbeat stopped)" -- "${H[@]}" heartbeat "$HB"
t res-hb-gone-release 3 "NOT FOUND $HB (no such reservation: released, or reaped after its heartbeat stopped)" -- "${H[@]}" release --reservation "$HB"
t res-hb-log 0 "" -- grep -q " reservation $HB reaped by hub: heartbeat .* stopped (a reservation has no process to prove dead); locks none$" "$LK/broken.log"
t reap-nothing 0 "REAP reaped=0 dropped=0" -- "${H[@]}" reap
t reap-bad 2 "USAGE hub reap [--dry-run] [--json]: unknown argument --now" -- "${H[@]}" reap --now
# a ledger entry with a reservation id that reserve did not write is refused, never released
echo '{"job": "r-20260101-000000-00dead", "admitted": true}' > "$LDIR/r-20260101-000000-00dead.json"
t res-fake-release 4 "REFUSED r-20260101-000000-00dead is not a reservation (a hub run's parent keeps its entry; it cannot release it)" -- "${H[@]}" release --reservation r-20260101-000000-00dead
t res-fake-hb 4 "REFUSED r-20260101-000000-00dead is not a reservation (a hub run's parent keeps its entry; it cannot heartbeat it)" -- "${H[@]}" heartbeat r-20260101-000000-00dead
t res-fake-kept 0 "" -- test -f "$LDIR/r-20260101-000000-00dead.json"
python -I -c "import os, sys; os.remove(sys.argv[1])" "$LDIR/r-20260101-000000-00dead.json"
# hub reap on what a crashed run left: dry run first (nothing changes), then the reap
s reap-crash 70 inrepo env LIPOK_HUB_TEST_CRASH=after-ledger "${CR[@]}" run --repo o/q --job small
RJ=$(jid "$T/reap-crash.out")
sleep 2.5
s reap-crash-dry 0 env LIPOK_HUB_REAP_STALE_S=1 "${H[@]}" reap --dry-run
t reap-crash-dry-line 0 "" -- grep -q "^would reap job $RJ: owner pid [0-9]* and job pid None dead, heartbeat " "$T/reap-crash-dry.out"
t reap-crash-dry-kept 0 "" -- test -f "$LDIR/$RJ.json"
t reap-crash-why 0 "WHY $RJ running" -- "${H[@]}" why "$RJ"
s reap-crash-real 0 env LIPOK_HUB_REAP_STALE_S=1 LIPOK_HUB_ADMIT_STALE_S=1 "${H[@]}" reap
t reap-crash-real-said 0 "" -- grep -q "^HUB RUN reaped job $RJ (owner dead)$" "$T/reap-crash-real.out"
t reap-crash-real-gone 0 "" -- test ! -e "$LDIR/$RJ.json"
# hub status and hub why while a job runs: the ledger view, and its tree counted as managed
inrepo "${QR[@]}" run --repo o/q --job slow > "$T/st-slow.out" 2>&1 & stp=$!
python -I "$T/waitfor.py" 30 "$LDIR/h-*.json" '"spawned"' > /dev/null
SJ=$(ls "$LDIR" | grep '^h-' | head -1 | sed 's/\.json$//')
s st-plain 0 "${H[@]}" status
t st-plain-last 0 "STATUS running=1 reservations=0 queued=0" -- tail -1 "$T/st-plain.out"
t st-plain-line 0 "" -- grep -q "^running   $SJ o/q slow (office, admitted) cpu 0.5 ws 0 commit 0, locks -, since .*, owner alive, job pid [0-9]* alive$" "$T/st-plain.out"
s st-json 0 "${H[@]}" status --unmanaged --ws-mb 0 --commit-mb 0 --json
t st-managed 0 "OK" -- python -I -c "
import json, sys
r = json.loads(open(sys.argv[1], encoding='utf-8').read().splitlines()[-1])
e = json.load(open(sys.argv[2], encoding='utf-8'))
listed = {p['pid'] for p in r['unmanaged']['processes']}
assert r['note'] == 'ledger: 1 hub job(s) running: processes in their trees are managed', r['note']
assert e['pid'] not in listed and e['owner']['pid'] not in listed, (e['pid'], e['owner'])
assert [x['job'] for x in r['ledger']['running']] == [e['job']], r['ledger']
print('OK')" "$T/st-json.out" "$LDIR/$SJ.json"
t st-why-running 0 "WHY $SJ running" -- "${H[@]}" why "$SJ"
wait $stp; t st-slow-rc 0 "0" -- echo $?
t st-why-ended 0 "WHY $SJ ended PASS" -- "${H[@]}" why "$SJ"
t st-empty 0 "STATUS running=0 reservations=0 queued=0" -- "${H[@]}" status
# several hub runs and reserves at once never over-admit: a sampler sums the cpu of the admitted
# entries in the ledger every few milliseconds
cat > "$T/ledgermax.py" <<'PYEOF'
import glob, json, os, sys, time
stop, d, mx = sys.argv[1], os.path.join(os.environ["LIPOK_HOME"], "hub", "ledger"), 0.0
while not os.path.exists(stop):
    tot = 0.0
    for f in glob.glob(os.path.join(d, "*.json")):
        try:
            e = json.load(open(f, encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if e.get("admitted") is True:
            tot += e["vector"]["cpu"]
    mx = max(mx, tot)
    time.sleep(0.005)
print("max=%g" % mx)
PYEOF
rm -rf "${AJ:?}/mix"
python -I "$T/ledgermax.py" "$T/mix.stop" > "$T/mix.max" 2>&1 & smp=$!
pids=()
for i in 1 2 3 4; do inrepo "${QR[@]}" run --repo o/q --job c > "$T/mix-$i.out" 2>&1 & pids+=($!); done
"${QR[@]}" reserve --repo o/r --class office --holder t:mix-1 > "$T/mixr-1.out" 2>&1 & m1=$!
"${QR[@]}" reserve --repo o/r --class office --holder t:mix-2 > "$T/mixr-2.out" 2>&1 & m2=$!
wait $m1; mr1=$?; sleep 0.5; "${H[@]}" release --reservation "$(tail -1 "$T/mixr-1.out" | cut -d' ' -f2)" > "$T/mixr-1.rel" 2>&1
wait $m2; mr2=$?; sleep 0.5; "${H[@]}" release --reservation "$(tail -1 "$T/mixr-2.out" | cut -d' ' -f2)" > "$T/mixr-2.rel" 2>&1
rcs=""; for p in "${pids[@]}"; do wait "$p"; rcs="$rcs$?"; done
touch "$T/mix.stop"; wait $smp
t mix-rc 0 "000000" -- echo "$mr1$mr2$rcs"
t mix-released 0 "2" -- sh -c "grep -l '^RELEASED r-' '$T'/mixr-*.rel | wc -l | tr -d ' '"
t mix-runs 0 "n=4 ended=4" -- sh -c "python -I '$T/overlap.py' '$AJ/mix' | cut -d' ' -f1,2"
t mix-max 0 "OK" -- python -I -c "import sys; v = float(open(sys.argv[1]).read().strip().split('=')[1]); assert 1 <= v <= 2, v; print('OK')" "$T/mix.max"
t mix-clean 0 "" -- sh -c "test -z \"\$(ls -A '$LDIR')\" && test -z \"\$(ls -A '$QD')\""
# an ad-hoc run (-- cmd) is marked in history with the hash of its words; the job's own cmd is not
s adhoc-rec 0 inrepo "${H[@]}" run --repo o/r --job exitonly -- python -I "$J/job.py" pass
t adhoc-rec-hist 0 "OK" -- python -I -c "import hashlib, json, sys; r = json.loads(sys.argv[1]); h = hashlib.sha256(json.dumps(sys.argv[2:]).encode()).hexdigest(); assert r['adhoc'] is True and r['cmd_hash'] == h, (r, h); print('OK')" "$(HR . exitonly)" python -I "$J/job.py" pass
s adhoc-plain 0 inrepo "${H[@]}" run --repo o/r --job exitonly
t adhoc-plain-hist 0 "OK" -- python -I -c "import json, sys; r = json.loads(sys.argv[1]); assert 'adhoc' not in r and 'cmd_hash' not in r, r; print('OK')" "$(HR . exitonly)"
s adhoc-locked 0 inrepo "${H[@]}" run --repo o/r --job treelock -- python -I "$J/job.py" pass
t adhoc-locked-hist 0 "true" -- python -I -c "import json, sys; print(json.dumps(json.loads(sys.argv[1]).get('adhoc')))" "$(HR . treelock)"
s adhoc-sched 0 inrepo "${QR[@]}" run --repo o/q --job small -- python -I "$J/job.py" pass
t adhoc-sched-hist 0 "true" -- python -I -c "import json, sys; print(json.dumps(json.loads(sys.argv[1]).get('adhoc')))" "$(HR . small)"
# a recovered history line keeps the mark (the entry carries it)
s adhoc-crash 70 inrepo env LIPOK_HUB_TEST_CRASH=after-end "${CR[@]}" run --repo o/q --job small -- python -I "$J/job.py" pass
AJID=$(jid "$T/adhoc-crash.out")
sleep 2.5
s adhoc-crash-reap 0 env LIPOK_HUB_REAP_STALE_S=1 LIPOK_HUB_ADMIT_STALE_S=1 "${H[@]}" reap
t adhoc-crash-hist 0 "OK" -- python -I -c "import json, sys; r = json.loads(sys.argv[1]); assert len(r) == 1 and r[0]['recovered'] is True and r[0]['adhoc'] is True and len(r[0]['cmd_hash']) == 64, r; print('OK')" "$(hist_of "$AJID")"
t queue-ledger-gone 0 "" -- ledger_empty
# CI routing: the job key ci_role (config-check, load_job), `hub ci plan` under each ci.mode, `hub run
# --preflight`, and the stderr note of a --job run routed to cloud. A hub.json without ci routes
# nothing: no plan, no note (the runs above are all without ci and run exactly as before).
CR_U="USAGE hub ci plan --repo R [--json]"
PU="USAGE hub run --repo R --preflight [--out DIR] [--priority P]"
CIJ="$LIPOK_HOME/projects/o-ci"; mkdir -p "$CIJ"
# ciconf <mode json or "none"> [extra jobs]: o/ci's hub.json with one job of each ci_role, plus
# "plain" without ci_role (portable by default)
ciconf() {
  local ci=""
  [ "$1" != none ] && ci="\"ci\": $1,"
  cat > "$CIJ/hub.json" <<JEOF
{"repo": "o/ci", $ci "jobs": {
 "pre": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "ci_role": "preflight"},
 "plat": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "ci_role": "platform"},
 "port": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "ci_role": "portable"},
 "plain": {"class": "office", "backend": "$BE", "cmd": "$JP pass"}${2:-}}}
JEOF
}
# config-check: ci_role is one of three words, or absent; load_job resolves ci_role and ci_mode
ciconf none
t ci-role-ok 0 "CONFIG OK" -- "${H[@]}" config-check --repo o/ci
s ci-role-json 0 "${H[@]}" config-check --repo o/ci --json
t ci-role-json-rec 0 "OK" -- python -I -c "import json,sys; j=json.loads(open(sys.argv[1],encoding='utf-8').read().splitlines()[-1])['jobs']; assert [j[n]['ci_role'] for n in ('pre','plat','port','plain')]==['preflight','platform','portable','portable'], j; assert all(v['ci_mode'] is None for v in j.values()), j; print('OK')" "$T/ci-role-json.out"
ciconf '{}' ', "bad": {"class": "office", "backend": "'"$BE"'", "cmd": "x", "ci_role": "cloud"}, "worse": {"class": "office", "backend": "'"$BE"'", "cmd": "x", "ci_role": ["preflight"]}'
t ci-role-bad 4 "CONFIG FAIL jobs.bad.ci_role: 'cloud' is not one of preflight, platform, portable; jobs.worse.ci_role: a list is not one of preflight, platform, portable" -- "${H[@]}" config-check --repo o/ci
t ci-role-bad-run 4 "CONFIG FAIL jobs.bad.ci_role: 'cloud' is not one of preflight, platform, portable; jobs.worse.ci_role: a list is not one of preflight, platform, portable" -- "${H[@]}" run --repo o/ci --job pre
t ci-plan-config-fail 4 "CONFIG FAIL jobs.bad.ci_role: 'cloud' is not one of preflight, platform, portable; jobs.worse.ci_role: a list is not one of preflight, platform, portable" -- "${H[@]}" ci plan --repo o/ci
t ci-preflight-config-fail 4 "CONFIG FAIL jobs.bad.ci_role: 'cloud' is not one of preflight, platform, portable; jobs.worse.ci_role: a list is not one of preflight, platform, portable" -- "${H[@]}" run --repo o/ci --preflight
# hub ci plan: usage, not found, no ci
t ci-help 0 "" -- python -I -c "import subprocess, sys; o = subprocess.run(sys.argv[1:], capture_output=True, text=True).stdout; assert o.startswith('ci: ') and 'cloud-first  preflight jobs preflight, every other job cloud.' in o, o" "${H[@]}" ci --help
t ci-plan-help 0 "" -- python -I -c "import subprocess, sys; o = subprocess.run(sys.argv[1:], capture_output=True, text=True).stdout; assert o.startswith('ci: '), o" "${H[@]}" ci plan --help
t ci-no-sub 2 "$CR_U: a subcommand is required" -- "${H[@]}" ci
t ci-bad-sub 2 "$CR_U: unknown subcommand route" -- "${H[@]}" ci route --repo o/ci
t ci-no-repo 2 "$CR_U: --repo is required" -- "${H[@]}" ci plan
t ci-bad-repo 2 "$CR_U: --repo must be owner/name, got 'o'" -- "${H[@]}" ci plan --repo o
t ci-unknown 2 "$CR_U: unknown argument --job" -- "${H[@]}" ci plan --repo o/ci --job pre
t ci-no-config 3 "NO HUB CONFIG $CH/projects/o-none/hub.json" -- "${H[@]}" ci plan --repo o/none
ciconf none
t ci-no-mode 3 "NO CI MODE $CH/projects/o-ci/hub.json" -- "${H[@]}" ci plan --repo o/ci
t ci-no-mode-json 3 "NO CI MODE $CH/projects/o-ci/hub.json" -- "${H[@]}" ci plan --repo o/ci --json
# the routes: ci without mode is local-only; every role under every mode
ciconf '{}'
s ci-plan-default 0 "${H[@]}" ci plan --repo o/ci
t ci-plan-default-out 0 "plain local (portable)|plat local (platform)|port local (portable)|pre preflight (preflight)|CI PLAN mode=local-only local=3 cloud=0 preflight=1" -- sh -c "tr -d '\r' < '$T/ci-plan-default.out' | paste -sd'|' -"
ciconf '{"mode": "local-only"}'
t ci-plan-local 0 "CI PLAN mode=local-only local=3 cloud=0 preflight=1" -- "${H[@]}" ci plan --repo o/ci
ciconf '{"mode": "hybrid", "status_context_prefix": "local/"}'
s ci-plan-hybrid 0 "${H[@]}" ci plan --repo o/ci
t ci-plan-hybrid-out 0 "plain cloud (portable)|plat local (platform)|port cloud (portable)|pre preflight (preflight)|CI PLAN mode=hybrid local=1 cloud=2 preflight=1" -- sh -c "tr -d '\r' < '$T/ci-plan-hybrid.out' | paste -sd'|' -"
ciconf '{"mode": "cloud-first"}'
s ci-plan-cloud 0 "${H[@]}" ci plan --repo o/ci
t ci-plan-cloud-out 0 "plain cloud (portable)|plat cloud (platform)|port cloud (portable)|pre preflight (preflight)|CI PLAN mode=cloud-first local=0 cloud=3 preflight=1" -- sh -c "tr -d '\r' < '$T/ci-plan-cloud.out' | paste -sd'|' -"
s ci-plan-json 0 "${H[@]}" ci plan --repo o/ci --json
t ci-plan-json-rec 0 "OK" -- python -I -c "import json,sys; r=json.loads(open(sys.argv[1],encoding='utf-8').read().splitlines()[-1]); assert set(r)=={'t','repo','hub','mode','jobs','local','cloud','preflight'}, r; assert r['repo']=='o/ci' and r['mode']=='cloud-first' and (r['local'],r['cloud'],r['preflight'])==(0,3,1), r; assert r['jobs'][3]=={'job':'pre','ci_role':'preflight','route':'preflight'} and r['jobs'][1]=={'job':'plat','ci_role':'platform','route':'cloud'}, r; assert r['hub'].endswith('projects/o-ci/hub.json'), r; print('OK')" "$T/ci-plan-json.out"
# ci plan writes nothing, runs nothing
t ci-plan-ran-nothing 0 "NONE" -- HR . pre
# the cloud note: a --job run routed to cloud still runs, after one stderr line; no line otherwise
s ci-note-cloud 0 inrepo "${H[@]}" run --repo o/ci --job plat
t ci-note-cloud-line 0 "1" -- sh -c "grep -c '^HUB RUN ci: job plat is left to cloud CI in mode cloud-first' '$T/ci-note-cloud.out'"
t ci-note-cloud-ran 0 "GATE PASS" -- tail -1 "$T/ci-note-cloud.out"
t ci-note-cloud-hist 0 '"PASS"' -- HR verdict plat
s ci-note-pre 0 inrepo "${H[@]}" run --repo o/ci --job pre
t ci-note-pre-none 1 "" -- grep -q "HUB RUN ci:" "$T/ci-note-pre.out"
ciconf '{"mode": "hybrid"}' ', "lockedport": {"class": "office", "backend": "'"$BE"'", "cmd": "'"$JP"' pass", "resources": ["hubtest"]}'
s ci-note-hybrid-port 0 inrepo "${H[@]}" run --repo o/ci --job port
t ci-note-hybrid-port-line 0 "" -- grep -q "^HUB RUN ci: job port is left to cloud CI in mode hybrid$" "$T/ci-note-hybrid-port.out"
s ci-note-hybrid-plat 0 inrepo "${H[@]}" run --repo o/ci --job plat
t ci-note-hybrid-plat-none 1 "" -- grep -q "HUB RUN ci:" "$T/ci-note-hybrid-plat.out"
# under lock run the run re-enters itself: the note is said once, by the outer run
s ci-note-locked 0 inrepo "${H[@]}" run --repo o/ci --job lockedport
t ci-note-locked-once 0 "1" -- sh -c "grep -c '^HUB RUN ci: job lockedport' '$T/ci-note-locked.out'"
ciconf '{}'
s ci-note-local 0 inrepo "${H[@]}" run --repo o/ci --job port
t ci-note-local-none 1 "" -- grep -q "HUB RUN ci:" "$T/ci-note-local.out"
ciconf none
s ci-note-off 0 inrepo "${H[@]}" run --repo o/ci --job port
t ci-note-off-none 1 "" -- grep -q "HUB RUN ci:" "$T/ci-note-off.out"
# hub run --preflight: usage
t pre-with-job 2 "$PU: --preflight takes no --job" -- "${H[@]}" run --repo o/ci --preflight --job pre
t pre-with-cmd 2 "$PU: --preflight takes no -- cmd..." -- "${H[@]}" run --repo o/ci --preflight -- python -I x
t pre-with-inner 2 "$PU: --preflight takes no --inner" -- "${H[@]}" run --repo o/ci --preflight --inner
t pre-no-repo 2 "$RU: --repo is required" -- "${H[@]}" run --preflight
t pre-twice 2 "$PU: --preflight given twice" -- "${H[@]}" run --repo o/ci --preflight --preflight
t pre-with-inner-opt 2 "$PU: --preflight takes no --job-id" -- "${H[@]}" run --repo o/ci --preflight --job-id h-20260101-000000-abcdef
t pre-bad-repo 2 "$PU: --repo must be owner/name, got 'o'" -- "${H[@]}" run --repo o --preflight
t pre-bad-priority 2 "$PU: --priority is a name (letters, digits, - and _), got '../x'" -- "${H[@]}" run --repo o/ci --preflight --priority ../x
t pre-value 2 "$RU: unknown argument --preflight=yes" -- "${H[@]}" run --repo o/ci --preflight=yes
t pre-no-config 3 "NO HUB CONFIG $CH/projects/o-none/hub.json" -- "${H[@]}" run --repo o/none --preflight
# no job marked preflight
cat > "$CIJ/hub.json" <<JEOF
{"repo": "o/ci", "ci": {"mode": "hybrid"}, "jobs": {"a": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "ci_role": "platform"}}}
JEOF
t pre-none 3 "NO PREFLIGHT JOBS $CH/projects/o-ci/hub.json" -- "${H[@]}" run --repo o/ci --preflight
# the preflight jobs run in name order, one hub run each; the others do not run; ci is not needed
cat > "$CIJ/hub.json" <<JEOF
{"repo": "o/ci", "jobs": {
 "zz-pre": {"class": "office", "backend": "$BE", "cmd": "$JP echo zz <out>", "ci_role": "preflight"},
 "aa-pre": {"class": "office", "backend": "$BE", "cmd": "$JP echo aa <out>", "ci_role": "preflight"},
 "mm-pre": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "ci_role": "preflight", "resources": ["hubtest"]},
 "other": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "ci_role": "portable"}}}
JEOF
s pre-pass 0 inrepo "${H[@]}" run --repo o/ci --preflight --out "$T/pre-out"
t pre-pass-last 0 "PREFLIGHT PASS 3" -- tail -1 "$T/pre-pass.out"
t pre-pass-order 0 "aa-pre mm-pre zz-pre" -- python -I -c "
import glob, json, os
recs = [json.loads(l) for f in sorted(glob.glob(os.path.join(os.environ['LIPOK_HOME'], 'hub', 'history', '*.jsonl'))) for l in open(f, encoding='utf-8').read().splitlines()]
recs = [r for r in recs if r['repo'] == 'o/ci' and r['job_name'] in ('aa-pre', 'mm-pre', 'zz-pre', 'other')]
assert all(r['verdict'] == 'PASS' for r in recs), recs
print(' '.join(r['job_name'] for r in recs))"
t pre-pass-outs 0 "" -- test -f "$T/pre-out/aa-pre.txt" -a -f "$T/pre-out/mm-pre.txt" -a -f "$T/pre-out/zz-pre.txt" -a ! -e "$T/pre-out/other.txt"
t pre-pass-ledger 0 "" -- ledger_empty
# the first run that is not PASS stops the line: its verdict and exit code; later jobs do not run
cat > "$CIJ/hub.json" <<JEOF
{"repo": "o/ci", "ci": {"mode": "cloud-first"}, "jobs": {
 "p1": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "ci_role": "preflight"},
 "p2": {"class": "office", "backend": "$BE", "cmd": "$JP fail", "ci_role": "preflight"},
 "p3": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "ci_role": "preflight"},
 "q1": {"class": "office", "backend": "$BE", "cmd": "$JP mismatch", "result": {"exit_code": true, "last_line": "GATE PASS"}, "ci_role": "preflight"},
 "q2": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "ci_role": "platform"}}}
JEOF
s pre-fail 4 inrepo "${H[@]}" run --repo o/ci --preflight
t pre-fail-last 0 "PREFLIGHT FAIL p2 FAIL" -- tail -1 "$T/pre-fail.out"
t pre-fail-p1-ran 0 '"PASS"' -- HR verdict p1
t pre-fail-p3-not 0 "NONE" -- HR . p3
t pre-fail-q1-not 0 "NONE" -- HR . q1
t pre-fail-no-note 1 "" -- grep -q "HUB RUN ci:" "$T/pre-fail.out"
cat > "$CIJ/hub.json" <<JEOF
{"repo": "o/ci", "jobs": {
 "q1": {"class": "office", "backend": "$BE", "cmd": "$JP mismatch", "result": {"exit_code": true, "last_line": "GATE PASS"}, "ci_role": "preflight"}}}
JEOF
s pre-mismatch 4 inrepo "${H[@]}" run --repo o/ci --preflight
t pre-mismatch-last 0 "PREFLIGHT FAIL q1 RESULT MISMATCH" -- tail -1 "$T/pre-mismatch.out"
# a run refused before it has a job id has no history line: NOT RECORDED, with its own exit code
cat > "$CIJ/hub.json" <<JEOF
{"repo": "o/ci", "jobs": {
 "r1": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "ci_role": "preflight", "env": {"A": "\$HOME"}},
 "r2": {"class": "office", "backend": "$BE", "cmd": "$JP echo <out>", "ci_role": "preflight"}}}
JEOF
s pre-refused 4 inrepo "${H[@]}" run --repo o/ci --preflight
t pre-refused-last 0 "PREFLIGHT FAIL r1 NOT RECORDED" -- tail -1 "$T/pre-refused.out"
t pre-refused-says 0 "" -- grep -q "^REFUSED job r1 env A" "$T/pre-refused.out"
cat > "$CIJ/hub.json" <<JEOF
{"repo": "o/ci", "jobs": {
 "r2": {"class": "office", "backend": "$BE", "cmd": "$JP echo <out>", "ci_role": "preflight"}}}
JEOF
s pre-usage 2 inrepo "${H[@]}" run --repo o/ci --preflight
t pre-usage-last 0 "PREFLIGHT FAIL r2 NOT RECORDED" -- tail -1 "$T/pre-usage.out"
t pre-usage-says 0 "" -- grep -qxF "$RU: the command names <out>; give --out DIR" "$T/pre-usage.out"
# under admission ("schedule": true, the machine.json above) each preflight run is admitted as --job's
cat > "$CIJ/hub.json" <<JEOF
{"repo": "o/ci", "schedule": true, "jobs": {
 "s1": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "ci_role": "preflight", "cpu": 0.1, $Z},
 "s2": {"class": "office", "backend": "$BE", "cmd": "$JP fail", "ci_role": "preflight", "cpu": 0.1, $Z}}}
JEOF
s pre-sched 4 inrepo "${QR[@]}" run --repo o/ci --preflight --priority gate
t pre-sched-last 0 "PREFLIGHT FAIL s2 FAIL" -- tail -1 "$T/pre-sched.out"
t pre-sched-admitted 0 "2" -- sh -c "grep -c '^HUB RUN admitted job h-' '$T/pre-sched.out'"
t pre-sched-ledger 0 "" -- ledger_empty
# hub publish-status: a gate-run record set as a commit status. Records come from gate-run itself
# (the copied lipok.py) in a temp repository that is the temp profile's main_checkout; gh is a
# fake that records its argv (LIPOK_GH on every OS, and on PATH where a script can stand for gh).
# The real gh is never run: every call here names the fake, and the dry-runs check its log.
PSU="USAGE hub publish-status <job> --repo R --record <gate-result.json or its folder> [--publish] [--json]"
PSD="$T/ps"; PSR="$T/psrepo"; mkdir -p "$PSD/bin" "$PSR"
PSJ="$LIPOK_HOME/projects/o-ps"; mkdir -p "$PSJ"
cat > "$PSD/fakegh.py" <<'PYEOF'
import json, os, sys
with open(os.environ["PSG_LOG"], "a", encoding="utf-8") as f:
    f.write(json.dumps(sys.argv[1:]) + "\n")
sys.stderr.write(os.environ.get("PSG_ERR", ""))
sys.exit(int(os.environ.get("PSG_EXIT", "0")))
PYEOF
printf '#!/bin/sh\nexec python -I "%s" "$@"\n' "$PSD/fakegh.py" > "$PSD/bin/gh"; chmod +x "$PSD/bin/gh"
( cd "$PSR" && git init -q && git config core.autocrlf false && printf 'print("step")\nprint("GATE PASS")\n' > gate.py \
  && git add gate.py && git -c user.name=t -c user.email=t@t commit -qm init )
PSH=$(git -C "$PSR" rev-parse HEAD)
PSRP=$(python -I -c "import pathlib, sys; print(pathlib.Path(sys.argv[1]).as_posix())" "$PSR")
psprof() { # psprof <gate> [repo]: the temp Lipok profile of o/ps
  cat > "$PSJ/project.json" <<JEOF
{"repo": "${2:-o/ps}", "main_checkout": "$PSRP", "base_branch": "main", "gate": "$1",
 "quiet_window_min": 20, "author": {"name": "t", "email": "t@t"}}
JEOF
}
PSGATE="python -I gate.py <out>"
psprof "$PSGATE"
(cd "$PSR" && python -I "$T/a b/lipok.py" gate-run --repo o/ps --out "$PSD/ok" > "$PSD/gate-run.out" 2>&1)
t ps-record-made 0 "" -- python -I -c "import json, sys; r = json.load(open(sys.argv[1], encoding='utf-8')); assert r['verdict'] == 'PASS' and r['sha'] == sys.argv[2] and r['job_name'] == 'gate', r" "$PSD/ok/gate-result.json" "$PSH"
PSJOB=$(python -I -c "import json, sys; print(json.load(open(sys.argv[1], encoding='utf-8'))['job'])" "$PSD/ok/gate-result.json" | tr -d '\r')
PSCFG=$(python -I -c "import json, sys; print(json.load(open(sys.argv[1], encoding='utf-8'))['config']['sha256'][:12])" "$PSD/ok/gate-result.json" | tr -d '\r')
# psedit <name> <key=json>...: a copy of the good record folder with record keys changed (a.b for nested)
cat > "$PSD/edit.py" <<'PYEOF'
import json, os, shutil, sys
src, dst = sys.argv[1], sys.argv[2]
os.makedirs(dst, exist_ok=True)
for n in ("gate.txt", "gate-result.json"):
    shutil.copyfile(os.path.join(src, n), os.path.join(dst, n))
p = os.path.join(dst, "gate-result.json")
r = json.load(open(p, encoding="utf-8"))
for kv in sys.argv[3:]:
    k, v = kv.split("=", 1)
    *path, last = k.split(".")
    d = r
    for x in path:
        d = d[x]
    d[last] = json.loads(v)
json.dump(r, open(p, "w", encoding="utf-8"))
PYEOF
psedit() { local n="$1"; shift; python -I "$PSD/edit.py" "$PSD/ok" "$PSD/$n" "$@"; }
psconf() { # psconf <ci json or "none">: o/ps's hub.json
  local ci=""
  [ "$1" != none ] && ci="\"ci\": $1,"
  cat > "$PSJ/hub.json" <<JEOF
{"repo": "o/ps", $ci "jobs": {
 "gate": {"class": "office", "backend": "$BE", "cmd": "x", "publish_status": true},
 "nopub": {"class": "office", "backend": "$BE", "cmd": "x"},
 "off": {"class": "office", "backend": "$BE", "cmd": "x", "publish_status": false},
 "other": {"class": "office", "backend": "$BE", "cmd": "x", "publish_status": true}}}
JEOF
}
PSLOG="$PSD/gh.log"
PS() { env LIPOK_GH="python -I '$PSD/fakegh.py'" PSG_LOG="$PSLOG" "${H[@]}" publish-status "$@"; }
gh_quiet() { [ ! -s "$PSLOG" ]; }
REFU() { printf 'REFUSED %s' "$1"; }
# help, usage, not found, a config that fails
t ps-help 0 "" -- python -I -c "import subprocess, sys; o = subprocess.run(sys.argv[1:], capture_output=True, text=True).stdout; assert o.startswith('publish-status: ') and 'PUBLISH DRY-RUN' in o and 'publish_status: true' in o, o" "${H[@]}" publish-status --help
t ps-no-job 2 "$PSU: a job is required" -- PS --repo o/ps --record "$PSD/ok"
t ps-no-repo 2 "$PSU: --repo is required" -- PS gate --record "$PSD/ok"
t ps-no-record 2 "$PSU: --record is required" -- PS gate --repo o/ps
t ps-bad-job 2 "$PSU: job 'a/b' is not a job name (letters, digits, - and _)" -- PS a/b --repo o/ps --record "$PSD/ok"
t ps-two-jobs 2 "$PSU: unknown argument other" -- PS gate other --repo o/ps --record "$PSD/ok"
t ps-unknown 2 "$PSU: unknown argument --force" -- PS gate --repo o/ps --record "$PSD/ok" --force
t ps-repo-twice 2 "$PSU: --repo given twice" -- PS gate --repo o/ps --repo=o/ps --record "$PSD/ok"
t ps-bad-repo 2 "$PSU: --repo must be owner/name, got 'o'" -- PS gate --repo o --record "$PSD/ok"
t ps-no-config 3 "NO HUB CONFIG $CH/projects/o-none/hub.json" -- PS gate --repo o/none --record "$PSD/ok"
psconf '{"mode": "hybrid"}'
t ps-no-such-job 3 "NO JOB nojob in $CH/projects/o-ps/hub.json" -- PS nojob --repo o/ps --record "$PSD/ok"
psconf '{"mode": "fast"}'
t ps-config-fail 4 "CONFIG FAIL ci.mode: 'fast' is not one of cloud-first, hybrid, local-only" -- PS gate --repo o/ps --record "$PSD/ok"
# without ci, or without publish_status: true, nothing is read and nothing is sent
psconf none
t ps-no-ci 4 "$(REFU "hub.json has no ci object: status publishing is off")" -- PS gate --repo o/ps --record "$PSD/ok" --publish
t ps-no-ci-gh 0 "" -- gh_quiet
psconf '{}'
t ps-no-flag 4 "$(REFU "job nopub does not have publish_status: true")" -- PS nopub --repo o/ps --record "$PSD/ok" --publish
t ps-flag-false 4 "$(REFU "job off does not have publish_status: true")" -- PS off --repo o/ps --record "$PSD/ok" --publish
psconf none
t ps-both-off 4 "$(REFU "hub.json has no ci object: status publishing is off; job nopub does not have publish_status: true")" -- PS nopub --repo o/ps --record "$PSD/missing"
t ps-off-gh 0 "" -- gh_quiet
# the good record: dry-run (the default) prints the call and sends nothing; ci without a prefix is local/
psconf '{}'
PSARGS="api -X POST repos/o/ps/statuses/$PSH -f state=success -f context=local/gate -f 'description=$PSJOB config $PSCFG'"
s ps-dry 0 PS gate --repo o/ps --record "$PSD/ok"
t ps-dry-last 0 "PUBLISH DRY-RUN local/gate ${PSH:0:12}" -- tail -1 "$T/ps-dry.out"
t ps-dry-argv 0 "" -- sh -c "tr -d '\r' < '$T/ps-dry.out' | grep -qxF \"python -I $PSD/fakegh.py $PSARGS\""
t ps-dry-gh 0 "" -- gh_quiet
t ps-record-gate-txt 0 "PUBLISH DRY-RUN local/gate ${PSH:0:12}" -- PS gate --repo o/ps --record "$PSD/ok/gate.txt"
t ps-record-file 0 "PUBLISH DRY-RUN local/gate ${PSH:0:12}" -- PS --record "$PSD/ok/gate-result.json" gate --repo=o/ps
t ps-desc-shape 0 "" -- sh -c "printf '%s\n' '$PSJOB $PSCFG' | grep -qE '^j-[0-9]{8}-[0-9]{6}-[0-9a-f]{4} [0-9a-f]{12}$'"
psconf '{"mode": "cloud-first", "status_context_prefix": "lab ci/"}'
t ps-prefix 0 "PUBLISH DRY-RUN lab ci/gate ${PSH:0:12}" -- PS gate --repo o/ps --record "$PSD/ok"
s ps-json 0 PS gate --repo o/ps --record "$PSD/ok" --json
t ps-json-rec 0 "OK" -- python -I -c "
import json, sys
r = json.loads(open(sys.argv[1], encoding='utf-8').read().splitlines()[-1])
want = ['api', '-X', 'POST', 'repos/o/ps/statuses/' + sys.argv[2], '-f', 'state=success', '-f', 'context=lab ci/gate', '-f', 'description=' + sys.argv[3]]
assert r['argv'][3:] == want and r['published'] is False and r['state'] == 'success' and r['context'] == 'lab ci/gate', r
assert r['sha'] == sys.argv[2] and r['job'] == 'gate' and r['repo'] == 'o/ps' and r['description'] == sys.argv[3], r
print('OK')" "$T/ps-json.out" "$PSH" "$PSJOB config $PSCFG"
t ps-json-gh 0 "" -- gh_quiet
# --publish runs the call: the fake records exactly these words
psconf '{"mode": "hybrid"}'
t ps-publish 0 "PUBLISHED local/gate ${PSH:0:12}" -- PS gate --repo o/ps --record "$PSD/ok" --publish
t ps-publish-argv 0 "OK" -- python -I -c "
import json, sys
calls = [json.loads(l) for l in open(sys.argv[1], encoding='utf-8')]
want = ['api', '-X', 'POST', 'repos/o/ps/statuses/' + sys.argv[2], '-f', 'state=success', '-f', 'context=local/gate', '-f', 'description=' + sys.argv[3]]
assert calls == [want], calls
print('OK')" "$PSLOG" "$PSH" "$PSJOB config $PSCFG"
rm -f "$PSLOG"
s ps-publish-json 0 PS gate --repo o/ps --record "$PSD/ok" --publish --json
t ps-publish-json-rec 0 "OK" -- python -I -c "import json, sys; r = json.loads(open(sys.argv[1], encoding='utf-8').read().splitlines()[-1]); assert r['published'] is True, r; print('OK')" "$T/ps-publish-json.out"
rm -f "$PSLOG"
export PSG_EXIT=1 PSG_ERR=$'gh: HTTP 422:\nNo commit found for SHA\n'
t ps-gh-fails 1 "PUBLISH FAILED local/gate ${PSH:0:12} (gh exit 1): gh: HTTP 422: No commit found for SHA" -- PS gate --repo o/ps --record "$PSD/ok" --publish
export PSG_EXIT=3 PSG_ERR="$(python -I -c "print('x' * 400 + 'END')")"
s ps-gh-tail 1 PS gate --repo o/ps --record "$PSD/ok" --publish
unset PSG_EXIT PSG_ERR
t ps-gh-tail-cut 0 "OK" -- python -I -c "
import sys
l = open(sys.argv[1], encoding='utf-8').read().splitlines()[-1]
head, tail = l.split(' (gh exit 3): ', 1)
assert head == 'PUBLISH FAILED local/gate ' + sys.argv[2] and len(tail) == 300 and tail.endswith('END'), l
print('OK')" "$T/ps-gh-tail.out" "${PSH:0:12}"
rm -f "$PSLOG"
# an empty LIPOK_GH means gh, as unset does (a dry-run only prints it)
s ps-gh-empty 0 env LIPOK_GH= "${H[@]}" publish-status gate --repo o/ps --record "$PSD/ok"
t ps-gh-empty-argv 0 "" -- sh -c "tr -d '\r' < '$T/ps-gh-empty.out' | grep -qxF \"gh $PSARGS\""
s ps-gh-missing 1 env LIPOK_GH="no-such-gh-lipok-test" "${H[@]}" publish-status gate --repo o/ps --record "$PSD/ok" --publish
t ps-gh-missing-line 0 "" -- grep -q "^PUBLISH FAILED local/gate ${PSH:0:12}: cannot run no-such-gh-lipok-test" "$T/ps-gh-missing.out"
# gh found on PATH (a script stands for it only where the OS runs one by name)
case "$BE" in
  posix)
    [ -x "$PSD/bin/gh" ] || { echo "FAIL ps-path: the fake gh is not executable"; exit 1; }
    s ps-path-dry 0 env -u LIPOK_GH GH_HOST=invalid.invalid GH_TOKEN=x PSG_LOG="$PSLOG" PATH="$PSD/bin:$PATH" "${H[@]}" publish-status gate --repo o/ps --record "$PSD/ok"
    t ps-path-dry-argv 0 "" -- grep -qxF "gh $PSARGS" "$T/ps-path-dry.out"
    t ps-path-dry-gh 0 "" -- gh_quiet
    t ps-path-publish 0 "PUBLISHED local/gate ${PSH:0:12}" -- env -u LIPOK_GH GH_HOST=invalid.invalid GH_TOKEN=x PSG_LOG="$PSLOG" PATH="$PSD/bin:$PATH" "${H[@]}" publish-status gate --repo o/ps --record "$PSD/ok" --publish
    t ps-path-publish-log 0 "1" -- sh -c "grep -c '\"repos/o/ps/statuses/$PSH\"' '$PSLOG'"
    rm -f "$PSLOG" ;;
  *) echo "SKIP gh on PATH: Windows starts only an .exe by name (LIPOK_GH covers it)" ;;
esac
# every way a record fails verify-pr's trust, and the record's own job, repo and id
mkdir -p "$PSD/empty"
t ps-rec-none 4 "$(REFU "no gate record: $(python -I -c "import pathlib, sys; print(pathlib.Path(sys.argv[1]).as_posix())" "$PSD/empty")/gate-result.json is not a file")" -- PS gate --repo o/ps --record "$PSD/empty" --publish
PSMISS=$(python -I -c "import pathlib, sys; print(pathlib.Path(sys.argv[1]).as_posix())" "$PSD/ok/missing.txt")
t ps-rec-missing-file 4 "$(REFU "no gate record: $PSMISS is not a file")" -- PS gate --repo o/ps --record "$PSD/ok/missing.txt" --publish
mkdir -p "$PSD/junk"; printf 'not json\n' > "$PSD/junk/gate-result.json"
s ps-rec-junk 4 PS gate --repo o/ps --record "$PSD/junk" --publish
t ps-rec-junk-says 0 "" -- grep -q "^REFUSED gate record .*gate-result.json cannot be read" "$T/ps-rec-junk.out"
psedit shape 'extra=1'
s ps-rec-shape 4 PS gate --repo o/ps --record "$PSD/shape" --publish
t ps-rec-shape-says 0 "" -- grep -q "is not a schema-1 record: extra extra" "$T/ps-rec-shape.out"
psedit schema 'schema=2'
s ps-rec-schema 4 PS gate --repo o/ps --record "$PSD/schema" --publish
t ps-rec-schema-says 0 "" -- grep -q "is not a schema-1 record: schema 2" "$T/ps-rec-schema.out"
psedit shortsha 'sha="abc123"'
s ps-rec-sha 4 PS gate --repo o/ps --record "$PSD/shortsha" --publish
t ps-rec-sha-says 0 "" -- grep -qF "gate record is for abc123" "$T/ps-rec-sha.out"
psedit nocommit 'sha="0123456789abcdef0123456789abcdef01234567"'
s ps-rec-nocommit 4 PS gate --repo o/ps --record "$PSD/nocommit" --publish
t ps-rec-nocommit-says 0 "" -- grep -qF "0123456789ab is not in the main checkout" "$T/ps-rec-nocommit.out"
psedit fail 'verdict="FAIL"'
t ps-rec-verdict 4 "$(REFU "gate record verdict is FAIL, not PASS")" -- PS gate --repo o/ps --record "$PSD/fail" --publish
psedit before 'tree.before="dirty:aa"'
t ps-rec-before 4 "$(REFU "gate record tree.before is dirty:aa, not clean")" -- PS gate --repo o/ps --record "$PSD/before" --publish
psedit after 'tree.after="dirty:bb"'
t ps-rec-after 4 "$(REFU "gate record tree.after is dirty:bb, not clean")" -- PS gate --repo o/ps --record "$PSD/after" --publish
psedit cfg 'config.sha256="'"$(printf '0%.0s' $(seq 64))"'"'
s ps-rec-config 4 PS gate --repo o/ps --record "$PSD/cfg" --publish
t ps-rec-config-says 0 "" -- grep -qF "gate record config 000000000000 is not the current gate's $PSCFG (a file the gate names changed)" "$T/ps-rec-config.out"
psprof "$PSGATE --strict"
s ps-rec-gate-changed 4 PS gate --repo o/ps --record "$PSD/ok" --publish
t ps-rec-gate-changed-says 0 "" -- grep -qF "is not the current gate's" "$T/ps-rec-gate-changed.out"
t ps-rec-gate-changed-why 0 "" -- grep -qF "(the gate command changed)" "$T/ps-rec-gate-changed.out"
psprof "$PSGATE"
psedit edited; echo GATE PASS >> "$PSD/edited/gate.txt"
s ps-rec-output 4 PS gate --repo o/ps --record "$PSD/edited" --publish
t ps-rec-output-says 0 "" -- grep -qF "does not match the record's output_sha256" "$T/ps-rec-output.out"
psedit gone; rm -f "$PSD/gone/gate.txt"
s ps-rec-output-gone 4 PS gate --repo o/ps --record "$PSD/gone" --publish
t ps-rec-output-gone-says 0 "" -- grep -qF "gate.txt is missing" "$T/ps-rec-output-gone.out"
t ps-rec-job-name 4 "$(REFU "gate record job_name is 'gate', not other")" -- PS other --repo o/ps --record "$PSD/ok" --publish
psedit otherrepo 'repo="o/x"'
t ps-rec-repo 4 "$(REFU "gate record repo is 'o/x', not o/ps")" -- PS gate --repo o/ps --record "$PSD/otherrepo" --publish
psedit jobpath 'job="../x/y"'
t ps-rec-job-id 4 "$(REFU "gate record job id '../x/y' is not a plain id (letters, digits, '.', '_', '-'; up to 64)")" -- PS gate --repo o/ps --record "$PSD/jobpath" --publish
psedit verdictnl 'verdict="FAIL\nPUBLISHED local/gate x"'
s ps-rec-verdict-nl 4 PS gate --repo o/ps --record "$PSD/verdictnl" --publish
t ps-rec-verdict-nl-one-line 0 "" -- sh -c "! grep -q '^PUBLISHED' '$T/ps-rec-verdict-nl.out' && grep -qF 'verdict is FAIL\nPUBLISHED' '$T/ps-rec-verdict-nl.out'"
psedit two 'verdict="FAIL"' 'repo="o/x"'
t ps-rec-two 4 "$(REFU "gate record verdict is FAIL, not PASS; gate record repo is 'o/x', not o/ps")" -- PS gate --repo o/ps --record "$PSD/two" --publish
s ps-rec-two-lines 4 PS gate --repo o/ps --record "$PSD/two"
t ps-rec-two-each 0 "2" -- sh -c "grep -c '^  - gate record' '$T/ps-rec-two-lines.out'"
# the record is read once: a file changed while it is checked, or changed and changed back, does
# not reach the status - the record returned is the one checked
cat > "$PSD/swap.py" <<'PYEOF'
import importlib.util, json, pathlib, sys
spec = importlib.util.spec_from_file_location("lipok_hub", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
L = m._lipok()
rec = pathlib.Path(sys.argv[2]) / "gate-result.json"
real = L.gate_record_failures
orig = rec.read_text(encoding="utf-8")
def swapped(path, head, prof):
    d = json.loads(orig); d["verdict"] = "FAIL"
    rec.write_text(json.dumps(d), encoding="utf-8")   # B while it is checked
    out = real(path, head, prof)
    if sys.argv[4] == "aba":
        rec.write_text(orig, encoding="utf-8")         # and A again after
    return out
L.gate_record_failures = swapped
data = json.loads((pathlib.Path(sys.argv[3]) / "hub.json").read_text(encoding="utf-8"))
reasons, got = m.publish_refusals("o/ps", "gate", data, rec)
assert reasons == [] and got == json.loads(orig), (reasons, got)
print("OK")
PYEOF
psedit swap
t ps-rec-swapped 0 "OK" -- python -I "$PSD/swap.py" "$T/a b/lipok_hub.py" "$PSD/swap" "$PSJ" ab
psedit swap2
t ps-rec-swapped-back 0 "OK" -- python -I "$PSD/swap.py" "$T/a b/lipok_hub.py" "$PSD/swap2" "$PSJ" aba
t ps-rec-gh 0 "" -- gh_quiet
# the Lipok profile decides the current gate: none, or one for another repository, is a refusal
psprof "$PSGATE" o/other
t ps-prof-other 4 "$(REFU "the Lipok profile is for 'o/other', not o/ps")" -- PS gate --repo o/ps --record "$PSD/ok" --publish
rm -f "$PSJ/project.json"
t ps-prof-none 4 "$(REFU "no Lipok profile for o/ps (NO PROFILE $CH/projects/o-ps/project.json): the gate's current config hash cannot be checked")" -- PS gate --repo o/ps --record "$PSD/ok" --publish
mkdir -p "$PSJ/project.json"
s ps-prof-dir 4 PS gate --repo o/ps --record "$PSD/ok" --publish
t ps-prof-dir-says 0 "" -- grep -q "^REFUSED no Lipok profile for o/ps (" "$T/ps-prof-dir.out"
rmdir "$PSJ/project.json"
printf '{not json' > "$PSJ/project.json"
s ps-prof-junk 4 PS gate --repo o/ps --record "$PSD/ok" --publish
t ps-prof-junk-says 0 "" -- grep -q "^REFUSED no Lipok profile for o/ps ([^E].*project.json is not valid JSON" "$T/ps-prof-junk.out"
psprof "$PSGATE"
t ps-prof-back 0 "PUBLISH DRY-RUN local/gate ${PSH:0:12}" -- PS gate --repo o/ps --record "$PSD/ok"
t ps-prof-gh 0 "" -- gh_quiet
# The retry rule (hub.json with ci): a FAIL or RESULT MISMATCH whose output holds one of the Lipok
# profile's infra_failures runs once more (attempt 2, a new job id, history linked by retry.of); a
# code failure is never re-run (retry "none"); TIMEOUT, KILLED and PASS carry no key; without ci no
# key and no re-run. The jobs count their own runs in a file.
RTJ="$LIPOK_HOME/projects/o-rt"; RTD="$T/rt"; mkdir -p "$RTJ" "$RTD"
INFRA="lost communication with the server"
cat > "$J/rt.py" <<'PYEOF'
import os, sys, time
mode, count = sys.argv[1], sys.argv[2]
with open(count, "a", encoding="utf-8") as f:
    f.write(mode + "\n")
runs = len(open(count, encoding="utf-8").read().splitlines())
msg = os.environ.get("RT_MSG", "lost communication with the server")
if mode == "once":       # an infra failure the first time, a pass after
    if runs == 1: print("step", flush=True); print("Error: " + msg, flush=True); print("GATE FAIL"); sys.exit(1)
    print("GATE PASS"); sys.exit(0)
if mode == "always":     # the same infra failure every time
    print("Error: " + msg, flush=True); print("GATE FAIL"); sys.exit(1)
if mode == "code":       # a failure of the change itself
    print("assertion failed: 1 != 2", flush=True); print("GATE FAIL"); sys.exit(1)
if mode == "mismatch":   # exit 0 but the wrong last line, with the infra sign in the output
    print("Error: " + msg, flush=True); print("GATE FAIL"); sys.exit(0)
if mode == "pass":
    print("Error: " + msg + " (recovered)", flush=True); print("GATE PASS"); sys.exit(0)
if mode == "hang":       # the infra sign, then never ends: TIMEOUT
    print("Error: " + msg, flush=True); time.sleep(60); sys.exit(1)
sys.exit(9)
PYEOF
RP="python -I '$J/rt.py'"
R2='"result": {"exit_code": true, "last_line": "GATE PASS"}'
rtconf() { # rtconf <ci json or "none">: o/rt's hub.json
  local ci=""
  [ "$1" != none ] && ci="\"ci\": $1,"
  cat > "$RTJ/hub.json" <<JEOF
{"repo": "o/rt", $ci "jobs": {
 "once": {"class": "office", "backend": "$BE", "cmd": "$RP once '$RTD/once.n'", $R2},
 "always": {"class": "office", "backend": "$BE", "cmd": "$RP always '$RTD/always.n'", $R2},
 "code": {"class": "office", "backend": "$BE", "cmd": "$RP code '$RTD/code.n'", $R2},
 "mismatch": {"class": "office", "backend": "$BE", "cmd": "$RP mismatch '$RTD/mismatch.n'", $R2},
 "pass": {"class": "office", "backend": "$BE", "cmd": "$RP pass '$RTD/pass.n'", $R2},
 "hang": {"class": "office", "backend": "$BE", "cmd": "$RP hang '$RTD/hang.n'", $R2},
 "lonce": {"class": "office", "backend": "$BE", "cmd": "$RP once '$RTD/lonce.n'", $R2, "resources": ["hubtest"]},
 "pre": {"class": "office", "backend": "$BE", "cmd": "$RP once '$RTD/pre.n'", $R2, "ci_role": "preflight"}}}
JEOF
}
rtprof() { # rtprof <infra_failures json or "none"> [repo]: o/rt's Lipok profile
  local inf=""
  [ "$1" != none ] && inf=", \"infra_failures\": $1"
  cat > "$RTJ/project.json" <<JEOF
{"repo": "${2:-o/rt}", "main_checkout": "/x", "base_branch": "main", "gate": "x"$inf}
JEOF
}
rtreset() { rm -f "$RTD"/*.n; }
runs() { [ -f "$RTD/$1.n" ] && wc -l < "$RTD/$1.n" | tr -d ' ' || echo 0; }
# rh.py <job_name>: the history lines of o/rt's job, as a JSON list
cat > "$T/rh.py" <<'PYEOF'
import glob, json, os, sys
files = sorted(glob.glob(os.path.join(os.environ["LIPOK_HOME"], "hub", "history", "*.jsonl")))
recs = [json.loads(l) for f in files for l in open(f, encoding="utf-8").read().splitlines()]
print(json.dumps([r for r in recs if r["repo"] == "o/rt" and r["job_name"] == sys.argv[1]]))
PYEOF
RH_() { python -I "$T/rh.py" "$1"; }
# rcheck.py <history json> <since> <expected...>: the lines from index <since> on, one expected
# form each: "none", "-" (no retry key), "1:<pattern>" or "2:<pattern>" (attempt 2 linked to the
# line before it); with the verdicts after "=" (e.g. "1:p=FAIL")
cat > "$T/rcheck.py" <<'PYEOF'
import json, sys
recs = json.loads(sys.argv[1])[int(sys.argv[2]):]
want = sys.argv[3:]
assert len(recs) == len(want), (len(recs), want, recs)
for i, (r, w) in enumerate(zip(recs, want)):
    form, _, verdict = w.partition("=")
    if verdict:
        assert r["verdict"] == verdict, (i, r["verdict"], verdict)
    if form == "-":
        assert "retry" not in r, (i, r)
    elif form == "none":
        assert r["retry"] == "none", (i, r)
    else:
        n, _, pat = form.partition(":")
        if n == "1":
            assert r["retry"] == {"reason": "infra: " + pat, "attempt": 1}, (i, r)
        else:
            assert r["retry"] == {"reason": "infra: " + pat, "attempt": 2, "of": recs[i - 1]["job"]}, (i, r)
            assert r["job"] != recs[i - 1]["job"], r
print("OK")
PYEOF
RC() { python -I "$T/rcheck.py" "$@"; }
RTS="HUB RUN retry once: infrastructure failure \"$INFRA\" (attempt 2)"
rtconf '{"mode": "hybrid"}'
rtprof '["The runner has received a shutdown signal", "lost communication with the server"]'
# an infra failure: one re-run, a new job id, the re-run's verdict, exit code and last line
rtreset
s rt-once 0 inrepo "${H[@]}" run --repo o/rt --job once
t rt-once-last 0 "GATE PASS" -- tail -1 "$T/rt-once.out"
t rt-once-said 0 "" -- grep -qxF "$RTS" "$T/rt-once.out"
t rt-once-runs 0 "2" -- runs once
t rt-once-hist 0 "OK" -- RC "$(RH_ once)" 0 "1:$INFRA=FAIL" "2:$INFRA=PASS"
t rt-once-ledger 0 "" -- ledger_empty
# hub why names the retry on both lines; --json carries retry and rerun
RT1=$(python -I -c "import json,sys; print(json.loads(sys.argv[1])[0]['job'])" "$(RH_ once)")
RT2=$(python -I -c "import json,sys; print(json.loads(sys.argv[1])[1]['job'])" "$(RH_ once)")
s rt-why-1 0 "${H[@]}" why "$RT1"
t rt-why-1-last 0 "WHY $RT1 ended FAIL" -- tail -1 "$T/rt-why-1.out"
t rt-why-1-says 0 "" -- grep -qxF "retry attempt 1: infra: $INFRA; re-run as job $RT2" "$T/rt-why-1.out"
s rt-why-2 0 "${H[@]}" why "$RT2"
t rt-why-2-says 0 "" -- grep -qxF "retry attempt 2: the re-run of job $RT1 (infra: $INFRA)" "$T/rt-why-2.out"
s rt-why-json 0 "${H[@]}" why "$RT1" --json
t rt-why-json-rec 0 "OK" -- python -I -c "import json,sys; r=json.loads(open(sys.argv[1],encoding='utf-8').read().splitlines()[-1]); assert r['retry']=={'reason':'infra: '+sys.argv[3],'attempt':1} and r['rerun']==sys.argv[2], r; print('OK')" "$T/rt-why-json.out" "$RT2" "$INFRA"
# a second infra failure is not run again: two runs, the re-run's FAIL and exit code
rtreset
s rt-always 4 inrepo "${H[@]}" run --repo o/rt --job always
t rt-always-runs 0 "2" -- runs always
t rt-always-hist 0 "OK" -- RC "$(RH_ always)" 0 "1:$INFRA=FAIL" "2:$INFRA=FAIL"
t rt-always-said-once 0 "1" -- sh -c "grep -c '^HUB RUN retry always: ' '$T/rt-always.out'"
t rt-always-last 0 "GATE FAIL" -- tail -1 "$T/rt-always.out"
# a stop request after the first job ended (here: while its output is echoed) caught by the run's
# own handlers still prevents the re-run: one run, the first run's exit code, the stop line
cat > "$T/rtstop.py" <<'PYEOF'
import importlib.util, os, shutil, signal, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(sys.argv[1])))
spec = importlib.util.spec_from_file_location("lipok_hub", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
real = shutil.copyfileobj
def echo(*a, **k):   # run_job echoes the output last: the stop comes then
    signal.raise_signal(signal.SIGINT)
    return real(*a, **k)
shutil.copyfileobj = echo
rc = m.cmd_run(["--repo", "o/rt", "--job", "always"])
print("RC", rc)
PYEOF
rtreset
s rt-stop 0 inrepo python -I "$T/rtstop.py" "$T/a b/lipok_hub.py"
t rt-stop-rc 0 "RC 4" -- tail -1 "$T/rt-stop.out"
t rt-stop-runs 0 "1" -- runs always
t rt-stop-said 0 "" -- grep -q "^HUB RUN retry always: stopped before the re-run of job h-" "$T/rt-stop.out"
# a stop request before a run set its own handlers (caught by the retry loop's) stops that run
# before it spawns: KILLED, the job never ran, no re-run
cat > "$T/rtseed.py" <<'PYEOF'
import importlib.util, os, signal, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(sys.argv[1])))
spec = importlib.util.spec_from_file_location("lipok_hub", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
real = m._run_new
def early(*a, **k):   # inside run_with_retry, before run_job installs its handlers
    signal.raise_signal(signal.SIGINT)
    return real(*a, **k)
m._run_new = early
rc = m.cmd_run(["--repo", "o/rt", "--job", "always"])
print("RC", rc)
PYEOF
rtreset
s rt-seed 0 inrepo python -I "$T/rtseed.py" "$T/a b/lipok_hub.py"
t rt-seed-rc 0 "RC 6" -- tail -1 "$T/rt-seed.out"
t rt-seed-runs 0 "0" -- runs always
# a code failure is never re-run: retry "none", one run, no retry line; hub why says so
rtreset
s rt-code 4 inrepo "${H[@]}" run --repo o/rt --job code
t rt-code-runs 0 "1" -- runs code
t rt-code-hist 0 "OK" -- RC "$(RH_ code)" 0 "none=FAIL"
t rt-code-quiet 1 "" -- grep -q "HUB RUN retry" "$T/rt-code.out"
RTC=$(python -I -c "import json,sys; print(json.loads(sys.argv[1])[0]['job'])" "$(RH_ code)")
s rt-why-code 0 "${H[@]}" why "$RTC"
t rt-why-code-says 0 "" -- grep -qxF "retry none: a code failure, never re-run" "$T/rt-why-code.out"
# RESULT MISMATCH is classified as FAIL is
rtreset
s rt-mismatch 4 inrepo "${H[@]}" run --repo o/rt --job mismatch
t rt-mismatch-hist 0 "OK" -- RC "$(RH_ mismatch)" 0 "1:$INFRA=RESULT MISMATCH" "2:$INFRA=RESULT MISMATCH"
# PASS and TIMEOUT carry no key and are not re-run, whatever the output holds
rtreset
s rt-pass 0 inrepo "${H[@]}" run --repo o/rt --job pass
t rt-pass-hist 0 "OK" -- RC "$(RH_ pass)" 0 "-=PASS"
s rt-hang 5 inrepo env LIPOK_HUB_TIMEOUT_S=2 "${H[@]}" run --repo o/rt --job hang
t rt-hang-hist 0 "OK" -- RC "$(RH_ hang)" 0 "-=TIMEOUT"
t rt-hang-runs 0 "1" -- runs hang
# the first pattern in the profile's order that the output holds is named
rtreset
s rt-order 0 inrepo env RT_MSG="lost communication with the server; The runner has received a shutdown signal" "${H[@]}" run --repo o/rt --job once
t rt-order-said 0 "" -- grep -qxF 'HUB RUN retry once: infrastructure failure "The runner has received a shutdown signal" (attempt 2)' "$T/rt-order.out"
# under lock run (resources): the re-run goes through lock run again; the lock is free afterwards
rtreset
s rt-locked 0 inrepo "${H[@]}" run --repo o/rt --job lonce
t rt-locked-last 0 "GATE PASS" -- tail -1 "$T/rt-locked.out"
t rt-locked-hist 0 "OK" -- RC "$(RH_ lonce)" 0 "1:$INFRA=FAIL" "2:$INFRA=PASS"
t rt-locked-free 0 "hubtest: free" -- python -I "$T/a b/lipok.py" lock show hubtest
# run --preflight: the retry applies per job, and PREFLIGHT reads the re-run's line
rtreset
s rt-pre 0 inrepo "${H[@]}" run --repo o/rt --preflight
t rt-pre-last 0 "PREFLIGHT PASS 1" -- tail -1 "$T/rt-pre.out"
t rt-pre-hist 0 "OK" -- RC "$(RH_ pre)" 0 "1:$INFRA=FAIL" "2:$INFRA=PASS"
# under admission ("schedule": true): each run is admitted, the re-run under its own id
RTM=$(cat "$MJ" 2>/dev/null)
echo '{"cpu": 4, "ws_gb": 8, "commit_gb": 8}' > "$MJ"
cat > "$RTJ/hub.json" <<JEOF
{"repo": "o/rt", "ci": {}, "schedule": true, "jobs": {
 "once": {"class": "office", "backend": "$BE", "cmd": "$RP once '$RTD/sonce.n'", $R2, "cpu": 0.1, $Z}}}
JEOF
rtreset
N0=$(python -I -c "import json,sys; print(len(json.loads(sys.argv[1])))" "$(RH_ once)")
s rt-sched 0 inrepo "${SCH[@]}" run --repo o/rt --job once
t rt-sched-hist 0 "OK" -- RC "$(RH_ once)" "$N0" "1:$INFRA=FAIL" "2:$INFRA=PASS"
t rt-sched-admitted 0 "2" -- sh -c "grep -c '^HUB RUN admitted job h-' '$T/rt-sched.out'"
t rt-sched-ledger 0 "" -- ledger_empty
if [ -n "$RTM" ]; then printf '%s\n' "$RTM" > "$MJ"; else rm -f "$MJ"; fi
# no infra list, no profile, a profile for another repository, or only unusable entries (an empty
# string would match every output): every failure is a code failure
rtconf '{"mode": "local-only"}'
for c in "none|none" "list-not-list|\"lost communication\"" "junk|[\"\", \"  \", 7, null, [\"lost\"], \"\ud800lost\"]" "other|[\"lost communication with the server\"]|o/other" "noprof|-"; do
  IFS='|' read -r nm inf rp <<EOF
$c
EOF
  if [ "$inf" = "-" ]; then rm -f "$RTJ/project.json"; else rtprof "$inf" "$rp"; fi
  rtreset
  N0=$(python -I -c "import json,sys; print(len(json.loads(sys.argv[1])))" "$(RH_ once)")
  s "rt-$nm" 4 inrepo "${H[@]}" run --repo o/rt --job once
  t "rt-$nm-hist" 0 "OK" -- RC "$(RH_ once)" "$N0" "none=FAIL"
  t "rt-$nm-runs" 0 "1" -- runs once
done
printf '{not json' > "$RTJ/project.json"
rtreset
N0=$(python -I -c "import json,sys; print(len(json.loads(sys.argv[1])))" "$(RH_ once)")
s rt-badjson 4 inrepo "${H[@]}" run --repo o/rt --job once
t rt-badjson-hist 0 "OK" -- RC "$(RH_ once)" "$N0" "none=FAIL"
# without ci: no retry key and no re-run, though the profile names the failure (pinned)
rtconf none
rtprof '["lost communication with the server"]'
rtreset
N0=$(python -I -c "import json,sys; print(len(json.loads(sys.argv[1])))" "$(RH_ once)")
s rt-noci 4 inrepo "${H[@]}" run --repo o/rt --job once
t rt-noci-hist 0 "OK" -- RC "$(RH_ once)" "$N0" "-=FAIL"
t rt-noci-runs 0 "1" -- runs once
t rt-noci-quiet 1 "" -- grep -q "HUB RUN retry" "$T/rt-noci.out"
N0=$(python -I -c "import json,sys; print(len(json.loads(sys.argv[1])))" "$(RH_ code)")
s rt-noci-code 4 inrepo "${H[@]}" run --repo o/rt --job code
t rt-noci-code-hist 0 "OK" -- RC "$(RH_ code)" "$N0" "-=FAIL"
# the re-run's options are inner only, both or neither, an id and an infra reason
t rt-usage-outer 2 "$RU" -- "${H[@]}" run --repo o/rt --job once --retry-of h-20260101-000000-abcdef --retry-reason "infra: x"
IN=(--inner --job-id h-20260101-000000-abcdef --control "$T" --output "$T/x" --since 1)
t rt-usage-half 2 "$RU" -- "${H[@]}" run --repo o/rt --job once "${IN[@]}" --retry-of h-20260101-000000-abcdef
t rt-usage-id 2 "$RU" -- "${H[@]}" run --repo o/rt --job once "${IN[@]}" --retry-of ../x --retry-reason "infra: x"
t rt-usage-reason 2 "$RU" -- "${H[@]}" run --repo o/rt --job once "${IN[@]}" --retry-of h-20260101-000000-abcdef --retry-reason "code"
t rt-usage-pre 2 "$PU: --preflight takes no --retry-of" -- "${H[@]}" run --repo o/rt --preflight --retry-of h-20260101-000000-abcdef
# the pieces: run_with_retry's decisions (a stop between the runs included), infra_match across
# a chunk boundary, retry_mark's table, and a recovered line keeping the mark
cat > "$T/rtprobe.py" <<'PYEOF'
import importlib.util, json, os, pathlib, signal, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(sys.argv[1])))
spec = importlib.util.spec_from_file_location("lipok_hub", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
home = pathlib.Path(tempfile.mkdtemp()); os.environ["LIPOK_HOME"] = str(home)
hist = home / "hub" / "history"; hist.mkdir(parents=True)
before = signal.getsignal(signal.SIGINT)
def fake(marks, stop_after=None):
    calls, ids = [], []
    def attempt(retry=None):
        calls.append(retry)
        jid = "h-20260101-00000%d-abcdef" % len(calls)
        ids.append(jid)
        rec = {"job": jid, "repo": "o/p", "job_name": "j", "verdict": "FAIL"}
        mark = marks[len(calls) - 1]
        if mark is not None:
            rec["retry"] = mark
        with open(hist / "2026-01.jsonl", "a", encoding="utf-8") as f:
            f.write(json.dumps(rec) + "\n")
        if stop_after == len(calls):
            signal.raise_signal(signal.SIGINT)   # reaches run_with_retry's own handler
        return 40 + len(calls)
    return calls, ids, attempt
c, ids, a = fake([{"reason": "infra: x", "attempt": 1}, {"reason": "infra: x", "attempt": 2}])
assert m.run_with_retry("j", ids, a) == 42 and c == [None, {"reason": "infra: x", "of": ids[0]}], c
c, ids, a = fake(["none"])
assert m.run_with_retry("j", ids, a) == 41 and c == [None], c
c, ids, a = fake([None])
assert m.run_with_retry("j", ids, a) == 41 and c == [None], c
c, ids, a = fake([{"reason": "not infra", "attempt": 1}])
assert m.run_with_retry("j", ids, a) == 41 and c == [None], c
c, ids, a = fake([{"reason": "infra: x", "attempt": 1}], stop_after=1)
assert m.run_with_retry("j", ids, a) == 41 and c == [None], c
assert signal.getsignal(signal.SIGINT) is before   # handlers restored
c, ids, a = fake([{"reason": "infra: x", "attempt": 1}])
ids_none = []
def silent(retry=None):   # refused before it had a job id
    c.append(retry); return 4
assert m.run_with_retry("j", ids_none, silent) == 4 and c == [None], c
# infra_match: a pattern across a chunk boundary, profile order, an unreadable file
out = home / "out.txt"
out.write_bytes(b"x" * 10 + b"status code: 429" + b"y" * 10 + "été lost".encode("utf-8"))
assert m.infra_match(out, ["status code: 429"], chunk=16) == "status code: 429"
assert m.infra_match(out, ["été lost", "status code: 429"], chunk=3) == "été lost"
assert m.infra_match(out, ["nope"], chunk=4) is None
assert m.infra_match(out, [], chunk=4) is None
assert m.infra_match(home / "missing.txt", ["x"]) is None
# retry_mark's table
os.makedirs(home / "projects" / "o-p")
(home / "projects" / "o-p" / "project.json").write_text(json.dumps({"repo": "o/p", "infra_failures": ["429"]}), encoding="utf-8")
job = {"repo": "o/p", "ci_mode": "hybrid"}
assert m.retry_mark(job, "FAIL", "exit", out) == {"retry": {"reason": "infra: 429", "attempt": 1}}
assert m.retry_mark(job, "RESULT MISMATCH", "exit", out) == {"retry": {"reason": "infra: 429", "attempt": 1}}
for v, r in (("FAIL", "memory-limit"), ("TIMEOUT", "timeout"), ("KILLED", "killed"), ("KILLED", "memory-limit"), ("PASS", "exit")):
    assert m.retry_mark(job, v, r, out) == {}, (v, r)
assert m.retry_mark(job, "FAIL", "exit", home / "missing.txt") == {"retry": "none"}
assert m.retry_mark(job, "TIMEOUT", "timeout", out, {"reason": "infra: 429", "of": "h-1"}) == {"retry": {"reason": "infra: 429", "attempt": 2, "of": "h-1"}}
assert m.retry_mark(dict(job, ci_mode=None), "FAIL", "exit", out) == {}
assert m.retry_mark(dict(job, ci_mode=None), "FAIL", "exit", out, {"reason": "infra: 429", "of": "h-1"}) == {}
# a recovered line keeps the mark (an admitted entry carries it)
hub = home / "hub"
for jid, mark in (("h-20260102-000000-aaaaaa", {"reason": "infra: 429", "attempt": 2, "of": "h-1"}),
                  ("h-20260102-000000-bbbbbb", "none"), ("h-20260102-000000-cccccc", None)):
    e = {"job": jid, "pid": 1, "started": "2026-01-02T00:00:00Z", "repo": "o/p", "job_name": "j"}
    if mark is not None:
        e["retry"] = mark
    rec = m.recover_history(hub, e)
    assert rec.get("retry") == mark and (mark is not None or "retry" not in rec), rec
print("OK rtprobe")
PYEOF
t rt-pieces 0 "OK rtprobe" -- python -I "$T/rtprobe.py" "$T/a b/lipok_hub.py"
# run --preflight ends at a stop request, with or without ci: one caught during a job that then
# passes (here: while its output is echoed), one between two runs (the next run is stopped
# before it spawns), and one that stops the re-run of an infra failure; last line PREFLIGHT
# STOPPED, exit 6, no further job, never a traceback
cat > "$T/rtpf.py" <<'PYEOF'
import importlib.util, os, shutil, signal, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(sys.argv[1])))
spec = importlib.util.spec_from_file_location("lipok_hub", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
when = sys.argv[2]
if when == "echo":   # the first echo of a job's output: that job has ended
    real, said = shutil.copyfileobj, []
    def echo(*a, **k):
        if not said:
            said.append(1); signal.raise_signal(signal.SIGINT)
        return real(*a, **k)
    shutil.copyfileobj = echo
else:                # between: as the second preflight run starts, before it does anything
    real, calls = m._run_one, []
    def one(*a, **k):
        calls.append(1)
        if len(calls) == 2:
            signal.raise_signal(signal.SIGINT)
        return real(*a, **k)
    m._run_one = one
rc = m.cmd_run(["--repo", "o/rt", "--preflight"])
print("RC", rc)
PYEOF
pfconf() { # pfconf <ci json or "none"> <jobs json>
  local ci=""
  [ "$1" != none ] && ci="\"ci\": $1,"
  printf '{"repo": "o/rt", %s "jobs": {%s}}\n' "$ci" "$2" > "$RTJ/hub.json"
}
PF2="\"p1\": {\"class\": \"office\", \"backend\": \"$BE\", \"cmd\": \"$RP pass '$RTD/p1.n'\", $R2, \"ci_role\": \"preflight\"}, \"p2\": {\"class\": \"office\", \"backend\": \"$BE\", \"cmd\": \"$RP pass '$RTD/p2.n'\", $R2, \"ci_role\": \"preflight\"}"
rtprof "[\"$INFRA\"]"
for ci in none '{"mode": "hybrid"}'; do
  k=$([ "$ci" = none ] && echo noci || echo ci)
  pfconf "$ci" "$PF2"
  rtreset
  s "rt-pf-echo-$k" 0 inrepo python -I "$T/rtpf.py" "$T/a b/lipok_hub.py" echo
  t "rt-pf-echo-$k-rc" 0 "RC 6" -- tail -1 "$T/rt-pf-echo-$k.out"
  t "rt-pf-echo-$k-says" 0 "" -- grep -qxF "PREFLIGHT STOPPED p1 PASS" "$T/rt-pf-echo-$k.out"
  t "rt-pf-echo-$k-runs" 0 "1 0" -- echo "$(runs p1) $(runs p2)"
  t "rt-pf-echo-$k-clean" 1 "" -- grep -q "Traceback" "$T/rt-pf-echo-$k.out"
  rtreset
  s "rt-pf-between-$k" 0 inrepo python -I "$T/rtpf.py" "$T/a b/lipok_hub.py" between
  t "rt-pf-between-$k-rc" 0 "RC 6" -- tail -1 "$T/rt-pf-between-$k.out"
  t "rt-pf-between-$k-says" 0 "" -- grep -qxF "PREFLIGHT STOPPED p2 KILLED" "$T/rt-pf-between-$k.out"
  t "rt-pf-between-$k-runs" 0 "1 0" -- echo "$(runs p1) $(runs p2)"
  t "rt-pf-between-$k-clean" 1 "" -- grep -q "Traceback" "$T/rt-pf-between-$k.out"
done
pfconf '{"mode": "hybrid"}' "\"a0\": {\"class\": \"office\", \"backend\": \"$BE\", \"cmd\": \"$RP always '$RTD/a0.n'\", $R2, \"ci_role\": \"preflight\"}, $PF2"
rtreset
s rt-pf-retry 0 inrepo python -I "$T/rtpf.py" "$T/a b/lipok_hub.py" echo
t rt-pf-retry-rc 0 "RC 6" -- tail -1 "$T/rt-pf-retry.out"
t rt-pf-retry-says 0 "" -- grep -qxF "PREFLIGHT STOPPED a0 FAIL" "$T/rt-pf-retry.out"
t rt-pf-retry-said 0 "" -- grep -q "^HUB RUN retry a0: stopped before the re-run of job h-" "$T/rt-pf-retry.out"
t rt-pf-retry-runs 0 "1 0 0" -- echo "$(runs a0) $(runs p1) $(runs p2)"
# with --out the re-run keeps the first run's output as DIR/<job>.attempt1.txt (an older one is
# replaced) and writes DIR/<job>.txt itself; plain and under lock run
rtconf '{"mode": "hybrid"}'
for j in once lonce; do
  OD="$RTD/out-$j"; mkdir -p "$OD"; echo "older" > "$OD/$j.attempt1.txt"
  rtreset
  s "rt-out-$j" 0 inrepo "${H[@]}" run --repo o/rt --job "$j" --out "$OD"
  t "rt-out-$j-hist" 0 "OK" -- RC "$(RH_ "$j")" "$(($(python -I -c "import json,sys; print(len(json.loads(sys.argv[1])))" "$(RH_ "$j")") - 2))" "1:$INFRA=FAIL" "2:$INFRA=PASS"
  t "rt-out-$j-first" 0 "GATE FAIL" -- tail -1 "$OD/$j.attempt1.txt"
  t "rt-out-$j-first-sign" 0 "" -- grep -qxF "Error: $INFRA" "$OD/$j.attempt1.txt"
  t "rt-out-$j-replaced" 1 "" -- grep -q "older" "$OD/$j.attempt1.txt"
  t "rt-out-$j-second" 0 "GATE PASS" -- tail -1 "$OD/$j.txt"
  t "rt-out-$j-said" 0 "" -- grep -q "^HUB RUN retry $j: the output of job h-[0-9a-f-]* is kept as .*/out-$j/$j.attempt1.txt\$" "$T/rt-out-$j.out"
done
# a first output that cannot be kept (the name is a folder that is not empty): no re-run, the
# first run's exit code and output
OD="$RTD/out-busy"; mkdir -p "$OD/once.attempt1.txt/x"
rtreset
s rt-out-busy 4 inrepo "${H[@]}" run --repo o/rt --job once --out "$OD"
t rt-out-busy-runs 0 "1" -- runs once
t rt-out-busy-said 0 "" -- grep -q "^HUB RUN retry once: cannot keep the output of job h-[0-9a-f-]* (.*/out-busy/once.txt: .*); no re-run\$" "$T/rt-out-busy.out"
t rt-out-busy-quiet 1 "" -- grep -q "(attempt 2)" "$T/rt-out-busy.out"
t rt-out-busy-first 0 "GATE FAIL" -- tail -1 "$OD/once.txt"
# hub why on the first run names a re-run that is still running (its ledger entry carries the link)
cat > "$T/rtwhy.py" <<'PYEOF'
import importlib.util, json, os, pathlib, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(sys.argv[1])))
spec = importlib.util.spec_from_file_location("lipok_hub", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
home = pathlib.Path(tempfile.mkdtemp())
(home / "hub" / "history").mkdir(parents=True); (home / "hub" / "ledger").mkdir()
a, b = "h-20260101-000001-aaaaaa", "h-20260101-000002-bbbbbb"
(home / "hub" / "history" / "2026-01.jsonl").write_text(json.dumps({"job": a, "repo": "o/p", "job_name": "j", "verdict": "FAIL", "retry": {"reason": "infra: x", "attempt": 1}}) + "\n", encoding="utf-8")
assert m.why_job(home, a)["rerun"] is None
(home / "hub" / "ledger" / "junk.json").write_text("{not json", encoding="utf-8")
(home / "hub" / "ledger" / (b + ".json")).write_text(json.dumps({"job": b, "retry": {"reason": "infra: x", "attempt": 2, "of": a}}), encoding="utf-8")
r = m.why_job(home, a)
assert r["rerun"] == b, r
assert ("retry attempt 1: infra: x; re-run as job " + b) in m._why_job_lines(r), m._why_job_lines(r)
print("OK rtwhy")
PYEOF
t rt-why-ledger 0 "OK rtwhy" -- python -I "$T/rtwhy.py" "$T/a b/lipok_hub.py"
# live: the re-run (record-only, plain and under lock run) asks hub why about the first run while
# it still runs; its own ledger entry names it as the re-run
cat > "$J/rtself.py" <<'PYEOF'
import glob, json, os, subprocess, sys
hub, count, name = sys.argv[1], sys.argv[2], sys.argv[3]
with open(count, "a", encoding="utf-8") as f:
    f.write("x\n")
if len(open(count, encoding="utf-8").read().splitlines()) == 1:
    print("Error: lost communication with the server", flush=True); print("GATE FAIL"); sys.exit(1)
files = sorted(glob.glob(os.path.join(os.environ["LIPOK_HOME"], "hub", "history", "*.jsonl")))
recs = [json.loads(l) for f in files for l in open(f, encoding="utf-8").read().splitlines()]
first = [r for r in recs if r.get("repo") == "o/rt" and r.get("job_name") == name][-1]["job"]
out = subprocess.run([sys.executable, "-I", hub, "why", first], capture_output=True, text=True).stdout
print(out, flush=True)
print("GATE PASS")
PYEOF
SELF="python -I '$J/rtself.py' '$T/a b/lipok_hub.py'"
pfconf '{"mode": "hybrid"}' "\"self\": {\"class\": \"office\", \"backend\": \"$BE\", \"cmd\": \"$SELF '$RTD/self.n' self\", $R2}, \"lself\": {\"class\": \"office\", \"backend\": \"$BE\", \"cmd\": \"$SELF '$RTD/lself.n' lself\", $R2, \"resources\": [\"hubtest\"]}"
for j in self lself; do
  rtreset
  s "rt-why-live-$j" 0 inrepo "${H[@]}" run --repo o/rt --job "$j"
  RJ=$(python -I -c "import json,sys; print(json.loads(sys.argv[1])[-1]['job'])" "$(RH_ "$j")")
  t "rt-why-live-$j-says" 0 "" -- grep -q "^retry attempt 1: infra: $INFRA; re-run as job $RJ\$" "$T/rt-why-live-$j.out"
done
# Queue-aware deferral (ci.defer_after_min): config-check of the key; the wait estimate, the offer
# level and the offer bookkeeping of await_admission as pure functions on fixed history files and
# stubs; live, in a LIPOK_HOME of its own (its history is the estimate's input), a portable job of
# a hybrid repository queued behind a running job is offered to cloud CI once and keeps waiting,
# hub why shows the estimate and the offer, and every other case (other modes, platform and
# preflight jobs, no key, no ci, record-only) estimates nothing, says nothing and writes no key.
DOU="ci.defer_after_min: a whole number of minutes in 1..10080, not"
ciconf '{"mode": "hybrid", "defer_after_min": 30}'
t df-config-ok 0 "CONFIG OK" -- "${H[@]}" config-check --repo o/ci
s df-config-json 0 "${H[@]}" config-check --repo o/ci --json
t df-config-json-rec 0 "OK" -- python -I -c "import json,sys; j=json.loads(open(sys.argv[1],encoding='utf-8').read().splitlines()[-1])['jobs']; assert all(v['defer_after_min']==30 and type(v['defer_after_min']) is int for v in j.values()), j; print('OK')" "$T/df-config-json.out"
ciconf '{"mode": "hybrid", "defer_after_min": 30.0}'
s df-config-float 0 "${H[@]}" config-check --repo o/ci --json
t df-config-float-int 0 "OK" -- python -I -c "import json,sys; j=json.loads(open(sys.argv[1],encoding='utf-8').read().splitlines()[-1])['jobs']; assert all(type(v['defer_after_min']) is int for v in j.values()), j; print('OK')" "$T/df-config-float.out"
for v in 1 10080; do
  ciconf "{\"mode\": \"local-only\", \"defer_after_min\": $v}"
  t "df-config-edge-$v" 0 "CONFIG OK" -- "${H[@]}" config-check --repo o/ci
done
ciconf '{"defer_after_min": 5}'
t df-config-no-mode 0 "CONFIG OK" -- "${H[@]}" config-check --repo o/ci
ciconf '{"mode": "cloud-first", "defer_after_min": 5}'
t df-config-cloud 0 "CONFIG OK" -- "${H[@]}" config-check --repo o/ci
for pair in "0|0" "10081|10081" "2.5|2.5" '"30"|'"'30'" "true|True" "null|None" "-1|-1" '[5]|a list'; do
  v="${pair%%|*}"; shown="${pair#*|}"
  ciconf "{\"mode\": \"hybrid\", \"defer_after_min\": $v}"
  t "df-config-bad-$v" 4 "CONFIG FAIL $DOU $shown" -- "${H[@]}" config-check --repo o/ci
done
ciconf '{"mode": "hybrid", "defer_after_min": 0}'
t df-config-bad-run 4 "CONFIG FAIL $DOU 0" -- "${H[@]}" run --repo o/ci --job port
ciconf '{"mode": "hybrid", "defer_min": 5}'
t df-config-misspelt 4 "CONFIG FAIL ci: unknown key 'defer_min'" -- "${H[@]}" config-check --repo o/ci
ciconf none
s df-config-none 0 "${H[@]}" config-check --repo o/ci --json
t df-config-none-null 0 "OK" -- python -I -c "import json,sys; j=json.loads(open(sys.argv[1],encoding='utf-8').read().splitlines()[-1])['jobs']; assert all(v['defer_after_min'] is None for v in j.values()), j; print('OK')" "$T/df-config-none.out"
t df-help-run 0 "" -- python -I -c "import subprocess, sys; o = subprocess.run(sys.argv[1:], capture_output=True, text=True).stdout; assert o.startswith('run: ') and 'defer    queue-aware deferral' in o and 'HUB RUN OFFER <job id>' in o, o" "${H[@]}" run --help
t df-help-why 0 "" -- python -I -c "import subprocess, sys; o = subprocess.run(sys.argv[1:], capture_output=True, text=True).stdout; assert o.startswith('why: ') and 'offer made while queued' in o, o" "${H[@]}" why --help
# the pure parts: class_durations on fixed history files, wait_estimate, offer_level, defer_after,
# hub why's lines, and await_admission's offer bookkeeping with admit and the estimate stubbed
cat > "$T/dfunit.py" <<'PYEOF'
import importlib.util, io, json, os, pathlib, sys, tempfile, contextlib
sys.path.insert(0, os.path.dirname(os.path.abspath(sys.argv[1])))
spec = importlib.util.spec_from_file_location("lipok_hub", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
check = sys.argv[2]
if check == "durations":
    hub = pathlib.Path(tempfile.mkdtemp())
    (hub / "history").mkdir()
    line = lambda c, d, **k: json.dumps(dict({"class": c, "duration_s": d}, **k))
    (hub / "history" / "2026-01.jsonl").write_text("\n".join([
        line("office", 1), line("office", 2), line("office", 3)]) + "\n", encoding="utf-8")
    (hub / "history" / "2026-02.jsonl").write_text("\n".join([
        line("office", 4), "{not json", line("office", 5, recovered=True), line("office", True),
        line("office", -1), line("office", "6"), '{"class": "office", "duration_s": NaN}',
        '{"class": "office", "duration_s": Infinity}', line(["office"], 7), "[1]",
        line("bench", 8), line("office", 9)]) + "\n", encoding="utf-8")
    got = m.class_durations(hub, ["office", "bench", "vm-gate", None, ["x"]], per_class=3)
    assert got == {"office": [9.0, 4.0, 3.0], "bench": [8.0], "vm-gate": []}, got
    got = m.class_durations(hub, ["office"])
    assert got == {"office": [9.0, 4.0, 3.0, 2.0, 1.0]}, got   # DEFER_HISTORY_N reaches back
    assert m.class_durations(hub, []) == {}
    assert m.class_durations(pathlib.Path(tempfile.mkdtemp()), ["office"]) == {"office": []}
    # the newest month is read first, and an older one is not read once every class is full
    (hub / "history" / "2025-12.jsonl").mkdir()   # unreadable: would be skipped anyway
    calls = []
    real = m._text
    m._text = lambda p: calls.append(p.name) or real(p)
    m.class_durations(hub, ["office"], per_class=2)
    assert calls == ["2026-02.jsonl"], calls
    m._text = real
    # only the newest `months` files are read
    assert m.class_durations(hub, ["office"], months=1) == {"office": [9.0, 4.0]}
    assert m.class_durations(hub, ["office"], months=2)["office"][-1] == 1.0
elif check == "estimate":
    now = 1_000_000.0
    iso = lambda t: m._iso(t)
    d = {"office": [600.0, 500.0, 700.0], "build-gate": [300.0], "build-quick": [60.0, 20.0]}
    run = [{"class": "office", "spawned": iso(now - 100), "started": iso(now - 900)},
           {"class": "build-gate", "started": iso(now - 100)},
           {"class": "build-quick", "started": iso(now - 1000)}]
    ahead = [{"class": "office"}, {"class": "build-quick"}]
    r = m.wait_estimate(run, ahead, d, now)
    # office: median 600 less 100 since spawned = 500; build-gate 300 less 100 = 200; build-quick
    # 40 less 1000 = 0; the longest (500), then the medians ahead one after another: 600 + 40
    assert r == {"wait_s": 1140, "running": 3, "ahead": 2, "unknown": []}, r
    assert m.wait_estimate([], [], d, now) == {"wait_s": 0, "running": 0, "ahead": 0, "unknown": []}
    r = m.wait_estimate([{"class": "office", "started": "garbage"}], [], {"office": [10.2]}, now)
    assert r["wait_s"] == 11, r   # no usable start: nothing subtracted; rounded up
    r = m.wait_estimate([{"class": "office", "spawned": iso(now + 50)}], [], {"office": [10.0]}, now)
    assert r["wait_s"] == 10, r   # a start in the future subtracts nothing
    r = m.wait_estimate(run, ahead + [{"class": "vm-gate"}, {"job": "x"}, "junk"], d, now)
    assert r["wait_s"] is None and r["unknown"] == ["?", "vm-gate"] and r["ahead"] == 5, r
    r = m.wait_estimate([{"class": "office"}], [], {"office": []}, now)
    assert r["wait_s"] is None and r["unknown"] == ["office"], r
elif check == "level":
    assert [m.offer_level(w, 1) for w in (None, 0, 60, 61, 120, 121)] == [0, 0, 0, 1, 1, 2]
    assert [m.offer_level(w, 6) for w in (360, 361, 720, 721)] == [0, 1, 1, 2]
    job = {"ci_mode": "hybrid", "ci_role": "portable", "defer_after_min": 5}
    assert m.defer_after(job, {}) == 5
    assert m.defer_after(job, None) is None   # record-only, or an inner run
    for k, v in (("ci_mode", "cloud-first"), ("ci_mode", "local-only"), ("ci_mode", None),
                 ("ci_role", "platform"), ("ci_role", "preflight"), ("defer_after_min", None)):
        assert m.defer_after(dict(job, **{k: v}), {}) is None, (k, v)
elif check == "lines":
    now = 1_000_000.0
    r = {"wait_estimate": {"wait_s": 600, "min": 10, "running": 1, "ahead": 2, "unknown": [],
                           "defer_after_min": 5, "at": m._iso(now - 3)},
         "offer": {"estimate_min": 10, "defer_after_min": 5, "at": m._iso(now - 90), "count": 1}}
    assert m._defer_lines(r, now) == [
        "estimate   10 min (1 running, 2 ahead; class medians), defer_after_min 5, 3s ago",
        "offer      made 1m ago (offer 1): estimated wait 10 min > defer_after_min 5"], m._defer_lines(r, now)
    r = {"wait_estimate": {"wait_s": None, "min": None, "running": 1, "ahead": 0,
                           "unknown": ["build-gate", "office"], "defer_after_min": 5, "at": m._iso(now)}}
    assert m._defer_lines(r, now) == ["estimate   none: no history of class build-gate, office, 0s ago"], m._defer_lines(r, now)
    assert m._defer_lines({}, now) == []
elif check == "offers":
    # await_admission with the estimate and admit stubbed: wait_s per try, admitted on the last
    home = pathlib.Path(tempfile.mkdtemp())
    os.environ["LIPOK_HOME"] = str(home)
    os.environ["LIPOK_HUB_ADMIT_POLL_S"] = "0.001"
    (home / "hub" / "queue").mkdir(parents=True)
    def run(waits, defer, admitted_at=None, lost=()):
        seq, extras = list(waits), []
        def est(*a):
            w = seq.pop(0)
            return {"wait_s": w, "running": 1, "ahead": 0, "unknown": [] if w is not None else ["office"]}
        def admit(job, job_id, ident, machine, counters, surveyed, enqueued, output, say, priority,
                  holder, extra):
            extras.append(extra)
            q = home / "hub" / "queue" / (job_id + ".json")
            if q.exists():
                q.unlink()
            if not seq or len(extras) == admitted_at:
                return {"job": job_id}, None
            if len(extras) in lost:   # admit.lock taken over: no queue entry written
                return None, "admit.lock was taken over during this admission; trying again"
            q.write_text(json.dumps(dict(extra or {}, reason="cpu 2/2 reserved, needs 2")), encoding="utf-8")
            return None, "cpu 2/2 reserved, needs 2"
        m.queued_estimate, m.admit = est, admit
        m.survey = lambda *a: (set(), set())
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            entry = m.await_admission({"repo": "o/p"}, "h-20260101-000000-abcdef", {}, 0.0, "x", [0],
                                      defer=defer)
        return entry, extras, [l for l in err.getvalue().splitlines() if l.strip()]
    OFF = "HUB RUN OFFER h-20260101-000000-abcdef: estimated wait %d min > defer_after_min 6; this job is portable and can run in cloud CI instead"
    # 400 s (7 min) > 6: offer 1; 500 still level 1: nothing; 800 > 12 min: offer 2; then nothing
    entry, extras, said = run([400, 500, 800, 900, 100], 6)
    offers = [l for l in said if l.startswith("HUB RUN OFFER")]
    assert offers == [OFF % 7, OFF % 14], said
    assert entry["offer"]["count"] == 2 and entry["offer"]["estimate_min"] == 14, entry
    assert extras[0]["wait_estimate"]["wait_s"] == 400 and extras[0]["offer"]["count"] == 1, extras[0]
    assert extras[1]["offer"]["count"] == 1 and extras[3]["offer"]["count"] == 2, extras
    assert extras[0]["wait_estimate"]["min"] == 7 and extras[0]["wait_estimate"]["defer_after_min"] == 6, extras[0]
    # past twice at once: one line only
    entry, extras, said = run([800, 900, 100], 6)
    assert [l for l in said if l.startswith("HUB RUN OFFER")] == [OFF % 14], said
    # an estimate that never passes: no line, no offer key anywhere
    entry, extras, said = run([300, 360, 0], 6)
    assert not [l for l in said if "OFFER" in l] and "offer" not in entry, said
    assert all("offer" not in e for e in extras), extras
    # a try whose queue entry was not written (admit.lock lost) says nothing; the next one offers
    entry, extras, said = run([400, 400, 100], 6, lost=(1,))
    assert [l for l in said if l.startswith("HUB RUN OFFER")] == [OFF % 7], said
    assert extras[1]["offer"]["count"] == 1 and entry["offer"]["count"] == 1, (extras, entry)
    lost_at = [i for i, l in enumerate(said) if "admit.lock was taken over" in l]
    queued_at = [i for i, l in enumerate(said) if "cpu 2/2 reserved" in l]
    offer_at = [i for i, l in enumerate(said) if l.startswith("HUB RUN OFFER")]
    assert lost_at and queued_at and lost_at[0] < queued_at[0] < offer_at[0], said   # on try 2
    # admitted on the very try that would offer: no line, and the admitted entry has no offer
    entry, extras, said = run([400, 400], 6, admitted_at=1)
    assert not [l for l in said if "OFFER" in l] and "offer" not in entry, (said, entry)
    # no history: said once (while the text stays the same), nothing offered
    entry, extras, said = run([None, None, None, 100], 6)
    none = [l for l in said if "no wait estimate" in l]
    assert none == ["HUB RUN no wait estimate for job h-20260101-000000-abcdef: no history of class office"], said
    assert not [l for l in said if "OFFER" in l] and "offer" not in entry, said
    # without defer: no estimate at all (admit gets no extra)
    called = []
    m.queued_estimate = lambda *a: called.append(1)
    m.admit = lambda *a: (extras.append(a[-1]) or ({"job": "x"}, None))
    extras = []
    entry = m.await_admission({"repo": "o/p"}, "h-20260101-000000-abcdef", {}, 0.0, "x", [0])
    assert not called and extras == [None] and "offer" not in entry, (called, extras)
print("OK " + check)
PYEOF
for c in durations estimate level lines offers; do
  t "df-unit-$c" 0 "OK $c" -- python -I "$T/dfunit.py" "$T/a b/lipok_hub.py" "$c"
done
# live, in its own LIPOK_HOME: "hold" takes the whole cpu budget while "port" (portable), "plat"
# (platform) or "pre" (preflight) queue behind it
DFH="$T/dfhome"; DFJ="$DFH/projects/o-df"; mkdir -p "$DFJ" "$DFH/hub/history"
echo '{"cpu": 2, "ws_gb": 8, "commit_gb": 8}' > "$DFH/hub/machine.json"
DF=(env LIPOK_HOME="$DFH" LIPOK_HUB_ADMIT_POLL_S=0.2 "${H[@]}")
DFQ="$DFH/hub/queue"
# hold.py <sentinel>: holds the budget until dfq has read what it needs (the sentinel exists), so a
# slow runner cannot let the waiter through before its queue entry is read; 120 s at most
cat > "$J/hold.py" <<'PYEOF'
import os, sys, time
end = time.time() + 120
while not os.path.exists(sys.argv[1]) and time.time() < end:
    time.sleep(0.05)
print("GATE PASS")
PYEOF
DFS="$T/df-release"
dfconf() { # dfconf <ci json or "none"> [schedule true|false]
  local ci=""
  [ "$1" != none ] && ci="\"ci\": $1,"
  cat > "$DFJ/hub.json" <<JEOF
{"repo": "o/df", "schedule": ${2:-true}, $ci "jobs": {
 "hold": {"class": "office", "backend": "$BE", "cmd": "python -I '$J/hold.py' '$DFS'", "cpu": 2, $Z, "ci_role": "platform"},
 "port": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "cpu": 2, $Z},
 "plat": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "cpu": 2, $Z, "ci_role": "platform"},
 "pre": {"class": "office", "backend": "$BE", "cmd": "$JP pass", "cpu": 2, $Z, "ci_role": "preflight"}}}
JEOF
}
# dfall: every history line of the deferral home in one file (a run near a month boundary writes
# to the next month's file), printed as its path
dfall() { cat "$DFH"/hub/history/*.jsonl > "$T/df-all.jsonl"; echo "$T/df-all.jsonl"; }
dfseed() { # dfseed <duration s>: 25 office lines of that duration, the newest history
  python -I -c "import json, sys; open(sys.argv[1], 'a', encoding='utf-8').write(''.join(json.dumps({'schema': 1, 'job': 'h-20260101-000000-%06x' % i, 'repo': 'o/x', 'job_name': 'seed', 'class': 'office', 'duration_s': float(sys.argv[2]), 'verdict': 'PASS'}) + '\n' for i in range(25)))" "$DFH/hub/history/$(date -u +%Y-%m).jsonl" "$1"
}
# dfq <tag> <job>: hold runs; <job> queues behind it; its queue entry is copied once it has said its
# reason (and, when it estimates, once the estimate is in), then both end
dfq() {
  local tag="$1" job="$2" want="${3:-}"
  [ -z "$want" ] && want='"reason"'
  rm -f "$T/df-$tag.q" "$DFS"
  inrepo "${DF[@]}" run --repo o/df --job hold > "$T/df-$tag-hold.out" 2>&1 & local a=$!
  env LIPOK_HOME="$DFH" python -I "$T/waitfor.py" 30 "$DFH/hub/ledger/*.json" '"spawned"' > /dev/null
  inrepo "${DF[@]}" run --repo o/df --job "$job" > "$T/df-$tag.out" 2>&1 & local b=$!
  python -I "$T/waitfor.py" 30 "$DFQ/*.json" "$want" > /dev/null && cat "$DFQ"/*.json > "$T/df-$tag.q" 2>/dev/null
  if [ "${4:-}" = why ]; then
    DFID=$(ls "$DFQ" | head -1 | sed 's/\.json$//')
    env LIPOK_HOME="$DFH" "${H[@]}" why "$DFID" > "$T/df-$tag-why.out" 2>&1
    env LIPOK_HOME="$DFH" "${H[@]}" why "$DFID" --json > "$T/df-$tag-why.json" 2>&1
  fi
  : > "$DFS"   # hold ends now
  wait $a; local ra=$?; wait $b; local rb=$?
  t "df-$tag-rc" 0 "00" -- echo "$ra$rb"
  t "df-$tag-read" 0 "" -- test -s "$T/df-$tag.q"
}
# no history of the class ahead: no estimate, said once, nothing offered, the job waits and passes
dfconf '{"mode": "hybrid", "defer_after_min": 1}'
dfq nohist port '"wait_estimate"'
t df-nohist-said 0 "1" -- sh -c "grep -c '^HUB RUN no wait estimate for job h-[0-9a-f-]*: no history of class office\$' '$T/df-nohist.out'"
t df-nohist-quiet 1 "" -- grep -q "OFFER" "$T/df-nohist.out"
t df-nohist-entry 0 "OK" -- python -I -c "import json,sys; q=json.load(open(sys.argv[1],encoding='utf-8')); e=q['wait_estimate']; assert e['wait_s'] is None and e['min'] is None and e['unknown']==['office'] and e['running']==1 and e['ahead']==0 and e['defer_after_min']==1 and 'offer' not in q, q; print('OK')" "$T/df-nohist.q"
t df-nohist-last 0 "GATE PASS" -- tail -1 "$T/df-nohist.out"
t df-nohist-hist 0 "OK" -- python -I -c "import json,sys; r=[json.loads(l) for l in open(sys.argv[1],encoding='utf-8')]; assert len(r)==2 and all('offer' not in x for x in r), r; print('OK')" "$(dfall)"
# history says office runs take 10 minutes: the estimate passes defer_after_min 1 (and twice it) at
# once, so one OFFER line; the job keeps waiting and passes after hold; hub why shows both
dfseed 600
dfq offer port '"offer"' why
OFFRE="^HUB RUN OFFER h-[0-9]*-[0-9]*-[0-9a-f]*: estimated wait [0-9]* min > defer_after_min 1; this job is portable and can run in cloud CI instead\$"
t df-offer-once 0 "1" -- sh -c "grep -c '$OFFRE' '$T/df-offer.out'"
t df-offer-order 0 "OK" -- python -I -c "import re,sys; o=open(sys.argv[1],encoding='utf-8').read().splitlines(); q=[i for i,l in enumerate(o) if l.startswith('HUB RUN queued job ')]; f=[i for i,l in enumerate(o) if l.startswith('HUB RUN OFFER ')]; a=[i for i,l in enumerate(o) if l.startswith('HUB RUN admitted job ')]; assert q and f and a and q[0] < f[0] < a[0], o; print('OK')" "$T/df-offer.out"
t df-offer-waited 0 "GATE PASS" -- tail -1 "$T/df-offer.out"
t df-offer-entry 0 "OK" -- python -I -c "import json,sys; q=json.load(open(sys.argv[1],encoding='utf-8')); e,o=q['wait_estimate'],q['offer']; assert 540 <= e['wait_s'] <= 600 and e['min'] == -(-e['wait_s']//60) and e['unknown']==[] and e['running']==1, q; assert o['count']==1 and o['defer_after_min']==1 and o['estimate_min']>=9 and o['at'].endswith('Z'), o; print('OK')" "$T/df-offer.q"
t df-offer-why 0 "" -- grep -q "^estimate   [0-9]* min (1 running, 0 ahead; class medians), defer_after_min 1, [0-9]*s ago\$" "$T/df-offer-why.out"
t df-offer-why-offer 0 "" -- grep -q "^offer      made [0-9]*s ago (offer 1): estimated wait [0-9]* min > defer_after_min 1\$" "$T/df-offer-why.out"
t df-offer-why-last 0 "" -- grep -q "^WHY $DFID queued: cpu 2/2 reserved, needs 2\$" "$T/df-offer-why.out"
t df-offer-why-json 0 "OK" -- python -I -c "import json,sys; r=json.loads(open(sys.argv[1],encoding='utf-8').read().splitlines()[-1]); assert r['state']=='queued' and r['offer']['count']==1 and r['wait_estimate']['defer_after_min']==1, r; print('OK')" "$T/df-offer-why.json"
t df-offer-hist 0 "OK" -- python -I -c "import json,sys; r=[json.loads(l) for l in open(sys.argv[1],encoding='utf-8')]; p=[x for x in r if x['job_name']=='port'][-1]; h=[x for x in r if x['job_name']=='hold'][-1]; assert p['job']==sys.argv[2] and p['offer']['count']==1 and p['offer']['defer_after_min']==1 and 'offer' not in h, (p, h); print('OK')" "$(dfall)" "$DFID"
s df-offer-why-ended 0 env LIPOK_HOME="$DFH" "${H[@]}" why "$DFID"
t df-offer-why-ended-says 0 "" -- grep -q "^offer made while queued (offer 1): estimated wait [0-9]* min > defer_after_min 1\$" "$T/df-offer-why-ended.out"
s df-offer-why-ended-json 0 env LIPOK_HOME="$DFH" "${H[@]}" why "$DFID" --json
t df-offer-why-ended-rec 0 "OK" -- python -I -c "import json,sys; r=json.loads(open(sys.argv[1],encoding='utf-8').read().splitlines()[-1]); assert r['state']=='ended' and r['offer']['count']==1, r; print('OK')" "$T/df-offer-why-ended-json.out"
# defer_after_min 6 against a 10 minute estimate: above it, not above twice it: one line too
dfseed 600
dfconf '{"mode": "hybrid", "defer_after_min": 6}'
dfq six port '"offer"'
t df-six-once 0 "1" -- sh -c "grep -c '^HUB RUN OFFER .*> defer_after_min 6; ' '$T/df-six.out'"
# an estimate below defer_after_min: the estimate is written, nothing is offered
dfconf '{"mode": "hybrid", "defer_after_min": 60}'
dfseed 600
dfq below port '"wait_estimate"'
t df-below-quiet 1 "" -- grep -q "OFFER\|no wait estimate" "$T/df-below.out"
t df-below-entry 0 "OK" -- python -I -c "import json,sys; q=json.load(open(sys.argv[1],encoding='utf-8')); assert q['wait_estimate']['wait_s'] <= 600 and 'offer' not in q, q; print('OK')" "$T/df-below.q"
# every other case estimates nothing: no line, no key in the queue entry or the history line
dfnone() { # dfnone <tag> <ci json or "none"> <job>
  dfseed 600
  dfconf "$2"
  dfq "$1" "$3"
  t "df-$1-quiet" 1 "" -- grep -q "OFFER\|no wait estimate" "$T/df-$1.out"
  t "df-$1-entry" 0 "OK" -- python -I -c "import json,sys; q=json.load(open(sys.argv[1],encoding='utf-8')); assert q['reason'] and 'wait_estimate' not in q and 'offer' not in q, q; print('OK')" "$T/df-$1.q"
  t "df-$1-hist" 0 "OK" -- python -I -c "import json,sys; r=[json.loads(l) for l in open(sys.argv[1],encoding='utf-8')]; p=[x for x in r if x['job_name']==sys.argv[2]][-1]; assert 'offer' not in p, p; print('OK')" "$(dfall)" "$3"
}
dfnone plat '{"mode": "hybrid", "defer_after_min": 1}' plat
dfnone pre '{"mode": "hybrid", "defer_after_min": 1}' pre
dfnone cloud '{"mode": "cloud-first", "defer_after_min": 1}' port
dfnone local '{"mode": "local-only", "defer_after_min": 1}' port
dfnone nomode '{"defer_after_min": 1}' port
dfnone nokey '{"mode": "hybrid"}' port
dfnone noci none port
# record-only (schedule false): no admission, no queue, nothing estimated
dfconf '{"mode": "hybrid", "defer_after_min": 1}' false
s df-record 0 inrepo "${DF[@]}" run --repo o/df --job port
t df-record-quiet 1 "" -- grep -q "OFFER\|no wait estimate\|queued" "$T/df-record.out"
t df-record-hist 0 "OK" -- python -I -c "import json,sys; r=[json.loads(l) for l in open(sys.argv[1],encoding='utf-8')]; p=r[-1]; assert p['job_name']=='port' and 'offer' not in p, p; print('OK')" "$(dfall)"
t df-ledger-empty 0 "" -- test -z "$(ls -A "$DFH/hub/ledger" 2>/dev/null)"
# hub sessions: the session files under <LIPOK_HOME>/sessions through lipok_state.py beside
# lipok_hub.py (list_sessions, session_state), and the one sessions line of hub status. Every
# case has a LIPOK_HOME of its own under $T; the state fixtures are copied, never read in place.
FXS="$(cd "$(dirname "$0")" && pwd)/fixtures/state/home/sessions"
SSU="USAGE hub sessions [--all] [--stale-min N] [--json]"
SF="$T/ses-fix"; mkdir -p "$SF"; cp -R "$FXS" "$SF/sessions"
# the fixtures' last_seen are fixed past dates: stale at the default 6 h, active under a huge
# threshold; local_wk1 is ended; the other four files are not usable sessions
rp ses-fix 0 "SESSIONS shown=2 active=0 stale=2 ended=1 skipped=4 stale_after=360m" "$SF" -- "${H[@]}" sessions
LIPOK_HOME="$SF" "${H[@]}" sessions > "$T/ses-fix.out" 2>&1
t ses-fix-mgr 0 "" -- grep -q "^stale  local_mgr manager acme/widgets task t1 lane - seen .* ago (2026-12-01T12:31:00Z)$" "$T/ses-fix.out"
t ses-fix-wk2 0 "" -- grep -q "^stale  local_wk2 worker acme/widgets task t1 lane 2 seen .* ago (2026-12-01T12:30:00Z)$" "$T/ses-fix.out"
t ses-fix-no-ended 1 "" -- grep -q "local_wk1" "$T/ses-fix.out"
t ses-fix-skipped 0 "4" -- grep -c "^SKIPPED " "$T/ses-fix.out"
t ses-fix-future 0 "" -- grep -qx "SKIPPED local_future.json: schema 2, not 1" "$T/ses-fix.out"
t ses-fix-renamed 0 "" -- grep -qx "SKIPPED local_renamed.json: id 'local_other' is not the file name" "$T/ses-fix.out"
t ses-fix-thin 0 "" -- grep -qx "SKIPPED local_thin.json: missing field project" "$T/ses-fix.out"
t ses-fix-torn 0 "" -- grep -q "^SKIPPED local_torn.json: not JSON: " "$T/ses-fix.out"
rp ses-fix-all 0 "SESSIONS shown=3 active=2 stale=0 ended=1 skipped=4 stale_after=100000000m" "$SF" -- "${H[@]}" sessions --all --stale-min 100000000
LIPOK_HOME="$SF" "${H[@]}" sessions --all --stale-min=100000000 > "$T/ses-all.out" 2>&1
t ses-all-ended 0 "" -- grep -q "^ended  local_wk1 worker acme/widgets task t1 lane 1 seen .* ago (2026-12-01T11:00:01Z) ended 2026-12-01T11:05:00Z$" "$T/ses-all.out"
t ses-all-active 0 "2" -- grep -c "^active " "$T/ses-all.out"
rp ses-via-lipok 0 "SESSIONS shown=2 active=0 stale=2 ended=1 skipped=4 stale_after=360m" "$SF" -- python -I "$T/a b/lipok.py" hub sessions
LIPOK_HOME="$SF" "${H[@]}" sessions --json > "$T/ses-json.out" 2>&1
LIPOK_HOME="$SF" "${H[@]}" sessions --json --all --stale-min 100000000 > "$T/ses-json-all.out" 2>&1
t ses-json 0 "OK" -- python -I -c "
import json, sys
r = json.loads(open(sys.argv[1], encoding='utf-8').read().splitlines()[-1])
a = json.loads(open(sys.argv[2], encoding='utf-8').read().splitlines()[-1])
keys = {'id', 'role', 'project', 'task', 'lane', 'folder', 'registered', 'last_seen', 'ended', 'state', 'last_seen_age_s'}
assert set(r) == {'t', 'all', 'stale_after_min', 'sessions', 'skipped', 'counts'}, sorted(r)
assert r['all'] is False and r['stale_after_min'] == 360, r
assert [(s['id'], s['state']) for s in r['sessions']] == [('local_mgr', 'stale'), ('local_wk2', 'stale')], r['sessions']
assert all(set(s) == keys and isinstance(s['last_seen_age_s'], int) and s['last_seen_age_s'] > 0 for s in r['sessions']), r['sessions']
assert r['counts'] == {'shown': 2, 'active': 0, 'stale': 2, 'ended': 1, 'skipped': 4}, r['counts']
assert [s['file'] for s in r['skipped']] == ['local_future.json', 'local_renamed.json', 'local_thin.json', 'local_torn.json'], r['skipped']
assert all(isinstance(s['why'], str) and s['why'] for s in r['skipped']), r['skipped']
assert a['all'] is True and a['stale_after_min'] == 100000000, a
assert [(s['id'], s['state']) for s in a['sessions']] == [('local_mgr', 'active'), ('local_wk1', 'ended'), ('local_wk2', 'active')], a['sessions']
assert a['sessions'][1]['ended'] == '2026-12-01T11:05:00Z' and a['sessions'][0]['lane'] is None, a['sessions']
assert a['counts'] == {'shown': 3, 'active': 2, 'stale': 0, 'ended': 1, 'skipped': 4}, a['counts']
print('OK')" "$T/ses-json.out" "$T/ses-json-all.out"
# the threshold decides: a session seen 2 h ago is active at the default 6 h and stale at 60 min;
# one seen now is active at both
SN="$T/ses-now"; mkdir -p "$SN/sessions"
python -I -c "
import json, os, sys, time
d = sys.argv[1]
def stamp(ago):
    return time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(time.time() - ago))
for sid, ago, ended in (('local_now', 0, None), ('local_2h', 7200, None), ('local_done', 0, stamp(0))):
    rec = {'schema': 1, 'id': sid, 'role': 'worker', 'project': 'o/r', 'task': None, 'lane': None,
           'folder': '/w', 'registered': stamp(9000), 'last_seen': stamp(ago), 'ended': ended}
    open(os.path.join(d, sid + '.json'), 'w', encoding='utf-8').write(json.dumps(rec))
" "$SN/sessions"
rp ses-now 0 "SESSIONS shown=2 active=2 stale=0 ended=1 skipped=0 stale_after=360m" "$SN" -- "${H[@]}" sessions
rp ses-now-60 0 "SESSIONS shown=2 active=1 stale=1 ended=1 skipped=0 stale_after=60m" "$SN" -- "${H[@]}" sessions --stale-min 60
LIPOK_HOME="$SN" "${H[@]}" sessions --stale-min 60 > "$T/ses-now-60.out" 2>&1
t ses-now-60-2h 0 "" -- grep -q "^stale  local_2h worker o/r task - lane - seen 2h0[0-9]m ago (" "$T/ses-now-60.out"
t ses-now-60-now 0 "" -- grep -q "^active local_now worker o/r task - lane - seen [0-9]*s ago (" "$T/ses-now-60.out"
rp ses-now-all 0 "SESSIONS shown=3 active=2 stale=0 ended=1 skipped=0 stale_after=360m" "$SN" -- "${H[@]}" sessions --all
# an empty home (no sessions folder) and an empty folder: no sessions, exit 0
SE="$T/ses-empty"; mkdir -p "$SE"
rp ses-empty 0 "SESSIONS shown=0 active=0 stale=0 ended=0 skipped=0 stale_after=360m" "$SE" -- "${H[@]}" sessions
t ses-empty-one-line 0 "1" -- sh -c "LIPOK_HOME='$SE' \"\$@\" sessions | wc -l | tr -d ' '" _ "${H[@]}"
t ses-empty-json 0 "OK" -- sh -c "LIPOK_HOME='$SE' \"\$@\" sessions --json --all | python -I -c \"import json,sys; r=json.load(sys.stdin); assert r['sessions'] == [] and r['skipped'] == [] and r['counts'] == {'shown': 0, 'active': 0, 'stale': 0, 'ended': 0, 'skipped': 0}, r; print('OK')\"" _ "${H[@]}"
t ses-empty-untouched 0 "" -- test -z "$(ls -A "$SE")"
mkdir -p "$SE/sessions"
rp ses-empty-dir 0 "SESSIONS shown=0 active=0 stale=0 ended=0 skipped=0 stale_after=360m" "$SE" -- "${H[@]}" sessions
# hostile and garbage files: each skipped with its reason, never a stop; a field with a line
# break in it is escaped, so it cannot forge a line of its own
SG="$T/ses-garbage"; mkdir -p "$SG/sessions/dir.json"
printf '\377\376garbage\000' > "$SG/sessions/local_bin.json"
: > "$SG/sessions/local_empty.json"
printf '[1, 2]' > "$SG/sessions/local_list.json"
printf '{"schema": 1, "schema": 1}' > "$SG/sessions/local_dupe.json"
printf 'not a session' > "$SG/sessions/local_x.json.tmp"
printf '{"schema": 1, "id": "local_evil", "role": "worker\\nSESSIONS shown=99", "project": "o/r", "task": null, "lane": null, "folder": "/w", "registered": "2026-12-01T09:00:00Z", "last_seen": "yesterday", "ended": null}' > "$SG/sessions/local_evil.json"
rp ses-garbage 0 "SESSIONS shown=1 active=0 stale=1 ended=0 skipped=5 stale_after=360m" "$SG" -- "${H[@]}" sessions
LIPOK_HOME="$SG" "${H[@]}" sessions > "$T/ses-garbage.out" 2>&1
t ses-garbage-bin 0 "" -- grep -qx "SKIPPED local_bin.json: unreadable: UnicodeDecodeError" "$T/ses-garbage.out"
t ses-garbage-empty 0 "" -- grep -q "^SKIPPED local_empty.json: not JSON: " "$T/ses-garbage.out"
t ses-garbage-list 0 "" -- grep -qx "SKIPPED local_list.json: not an object" "$T/ses-garbage.out"
t ses-garbage-dupe 0 "" -- grep -qx "SKIPPED local_dupe.json: not JSON: duplicate key 'schema'" "$T/ses-garbage.out"
t ses-garbage-dir 0 "" -- grep -q "^SKIPPED dir.json: unreadable: " "$T/ses-garbage.out"
t ses-garbage-tmp 1 "" -- grep -q "local_x" "$T/ses-garbage.out"
t ses-garbage-evil 0 "" -- grep -qx 'stale  local_evil worker\\nSESSIONS shown=99 o/r task - lane - seen ? (yesterday)' "$T/ses-garbage.out"
t ses-garbage-forged 1 "" -- grep -q "^SESSIONS shown=99" "$T/ses-garbage.out"
LIPOK_HOME="$SG" "${H[@]}" sessions --json > "$T/ses-garbage-json.out" 2>&1
t ses-garbage-json 0 "OK" -- python -I -c "
import json, sys
r = json.loads(open(sys.argv[1], encoding='utf-8').read().splitlines()[-1])
assert [s['role'] for s in r['sessions']] == ['worker\nSESSIONS shown=99'] and r['sessions'][0]['last_seen_age_s'] is None, r
assert len(r['skipped']) == 5, r['skipped']
print('OK')" "$T/ses-garbage-json.out"
# a sessions folder that cannot be read (a file in its place): hub sessions says so, exit 1
SU2="$T/ses-unread"; mkdir -p "$SU2"; printf 'x' > "$SU2/sessions"
rp ses-unread 1 "ERROR cannot read *sessions: *" "$SU2" -- "${H[@]}" sessions
# reading writes nothing: the copied fixtures are byte for byte the originals, and the homes
# hold nothing new
t ses-fix-untouched 0 "" -- diff -r "$FXS" "$SF/sessions"
t ses-fix-home 0 "sessions" -- sh -c "ls -A '$SF'"
t ses-no-bytecode 0 "" -- sh -c "! ls -A '$T/a b/__pycache__' 2>/dev/null | grep -q '^lipok_state'"
# usage
t ses-usage-zero 2 "$SSU: --stale-min needs a whole number of minutes, 1 to 999999999, not 0" -- "${H[@]}" sessions --stale-min 0
t ses-usage-word 2 "$SSU: --stale-min needs a whole number of minutes, 1 to 999999999, not x" -- "${H[@]}" sessions --stale-min=x
t ses-usage-negative 2 "$SSU: --stale-min needs a whole number of minutes, 1 to 999999999, not -5" -- "${H[@]}" sessions --stale-min=-5
t ses-usage-missing 2 "$SSU: --stale-min needs a value" -- "${H[@]}" sessions --stale-min
t ses-usage-long 2 "$SSU: --stale-min needs a whole number of minutes, 1 to 999999999, not 1000000000" -- "${H[@]}" sessions --stale-min 1000000000
t ses-usage-twice 2 "$SSU: --stale-min given twice" -- "${H[@]}" sessions --stale-min 5 --stale-min 6
t ses-usage-arg 2 "$SSU: unknown argument --frob" -- "${H[@]}" sessions --frob
t ses-help 0 "" -- sh -c "\"\$@\" sessions --help | head -1 | grep -q '^sessions: \`sessions \[--all\] \[--stale-min N\] \[--json\]\`'" _ "${H[@]}"
# hub status: one sessions line before the last, a sessions key in --json; the flag views have none
rp ses-status 0 "STATUS running=0 reservations=0 queued=0" "$SF" -- "${H[@]}" status
t ses-status-line 0 "sessions: active=0 stale=2 ended=1 stale_after=360m" -- sh -c "LIPOK_HOME='$SF' \"\$@\" status | tail -2 | head -1" _ "${H[@]}"
t ses-status-one 0 "1" -- sh -c "LIPOK_HOME='$SF' \"\$@\" status | grep -c '^sessions: '" _ "${H[@]}"
t ses-status-empty 0 "sessions: active=0 stale=0 ended=0 stale_after=360m" -- sh -c "LIPOK_HOME='$SE' \"\$@\" status | tail -2 | head -1" _ "${H[@]}"
t ses-status-json 0 "OK" -- sh -c "LIPOK_HOME='$SF' \"\$@\" status --json | python -I -c \"import json,sys; r=json.load(sys.stdin); assert r['sessions'] == {'active': 0, 'stale': 2, 'ended': 1, 'skipped': 4, 'stale_after_min': 360}, r; assert set(r) == {'t', 'ledger', 'note', 'sessions'}, r; print('OK')\"" _ "${H[@]}"
t ses-status-flag 1 "" -- sh -c "LIPOK_HOME='$SF' \"\$@\" status --unmanaged --ws-mb 999999 --commit-mb 999999 | grep -q '^sessions'" _ "${H[@]}"
t ses-status-flag-json 0 "OK" -- sh -c "LIPOK_HOME='$SF' \"\$@\" status --unmanaged --ws-mb 999999 --commit-mb 999999 --json | python -I -c \"import json,sys; r=json.load(sys.stdin); assert 'sessions' not in r, sorted(r); print('OK')\"" _ "${H[@]}"
# hub status never fails for the sessions: an unreadable folder, a lipok_state.py that is missing
# ("alone" holds lipok_hub.py only), one that fails to load, and one that loads and then fails
rp ses-status-unread 0 "STATUS running=0 reservations=0 queued=0" "$SU2" -- "${H[@]}" status
t ses-status-unread-line 0 "" -- sh -c "LIPOK_HOME='$SU2' \"\$@\" status | grep -q '^sessions: unavailable (cannot read .*sessions: .*)$'" _ "${H[@]}"
rp ses-alone-status 0 "STATUS running=0 reservations=0 queued=0" "$SF" -- python -I "$T/alone/lipok_hub.py" status
t ses-alone-line 0 "" -- sh -c "LIPOK_HOME='$SF' python -I '$T/alone/lipok_hub.py' status | tr '\\\\' '/' | grep -q '^sessions: unavailable (cannot load .*/alone/lipok_state.py: FileNotFoundError: .*)$'"
t ses-alone-json 0 "OK" -- sh -c "LIPOK_HOME='$SF' python -I '$T/alone/lipok_hub.py' status --json | python -I -c \"import json,sys; r=json.load(sys.stdin); assert list(r['sessions']) == ['unavailable'] and r['sessions']['unavailable'].startswith('cannot load '), r; print('OK')\""
rp ses-alone 1 "ERROR cannot load *lipok_state.py: FileNotFoundError: *" "$SF" -- python -I "$T/alone/lipok_hub.py" sessions
t ses-alone-no-module 0 "" -- test ! -e "$T/alone/lipok_state.py"
mkdir -p "$T/badstate" "$T/failstate" "$T/exitstate"
cp "$PY" "$T/badstate/lipok_hub.py"; cp "$PY" "$T/failstate/lipok_hub.py"; cp "$PY" "$T/exitstate/lipok_hub.py"
printf 'raise RuntimeError("boom")\n' > "$T/badstate/lipok_state.py"
sed 's/^def list_sessions(home=None):$/def list_sessions(home=None):\n    raise ValueError("broken reader")/' "$(dirname "$PY")/lipok_state.py" > "$T/failstate/lipok_state.py"
t ses-failstate-made 0 "1" -- grep -c 'raise ValueError("broken reader")' "$T/failstate/lipok_state.py"
rp ses-bad-status 0 "STATUS running=0 reservations=0 queued=0" "$SF" -- python -I "$T/badstate/lipok_hub.py" status
t ses-bad-line 0 "" -- sh -c "LIPOK_HOME='$SF' python -I '$T/badstate/lipok_hub.py' status | grep -q '^sessions: unavailable (cannot load .*lipok_state.py: RuntimeError: boom)$'"
rp ses-bad 1 "ERROR cannot load *lipok_state.py: RuntimeError: boom" "$SF" -- python -I "$T/badstate/lipok_hub.py" sessions
rp ses-fail 1 "ERROR ValueError: broken reader" "$SF" -- python -I "$T/failstate/lipok_hub.py" sessions
printf 'import sys
sys.exit(3)
' > "$T/exitstate/lipok_state.py"
rp ses-exit-status 0 "STATUS running=0 reservations=0 queued=0" "$SF" -- python -I "$T/exitstate/lipok_hub.py" status
t ses-exit-line 0 "" -- sh -c "LIPOK_HOME='$SF' python -I '$T/exitstate/lipok_hub.py' status | grep -q '^sessions: unavailable (cannot load .*lipok_state.py: SystemExit: 3)$'"
rp ses-exit 1 "ERROR cannot load *lipok_state.py: SystemExit: 3" "$SF" -- python -I "$T/exitstate/lipok_hub.py" sessions
rp ses-fail-status 0 "STATUS running=0 reservations=0 queued=0" "$SF" -- python -I "$T/failstate/lipok_hub.py" status
t ses-fail-line 0 "sessions: unavailable (ValueError: broken reader)" -- sh -c "LIPOK_HOME='$SF' python -I '$T/failstate/lipok_hub.py' status | tail -2 | head -1"
t ses-fail-json 0 "OK" -- sh -c "LIPOK_HOME='$SF' python -I '$T/failstate/lipok_hub.py' status --json | python -I -c \"import json,sys; r=json.load(sys.stdin); assert r['sessions'] == {'unavailable': 'ValueError: broken reader'}, r; print('OK')\""
echo "PASS=$PASS FAIL=$FAIL"
