#!/usr/bin/env bash
# Tests for lipok_hub_report.py (the hub's report page): usage, nothing to report, refusals, every
# section with data and empty, HTML escaping of values from the files, --days, the older sampler's
# schema-less records, garbage and unreadable files, a generated month of samples (time and page
# size), the module loading lipok_hub.py by path (and degrading without it), the hub files left
# untouched.
# Usage: bash tests/hub_report.sh <path to lipok_hub_report.py> <empty test dir>
set -u
PY="$1"; T="$2"
mkdir -p "$T"
export LIPOK_HOME="$T/home"   # never the real ~/.lipok; each case sets its own below
PASS=0; FAIL=0
t() { # t <name> <expected exit> <expected last line> -- cmd...
  local name="$1" ex="$2" last="$3"; shift 4
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" = "$ex" ] && [ "$(printf '%s\n' "$out" | tail -1 | tr -d '\r' | tr '\\' '/')" = "$last" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $name: rc=$rc out=$out"; fi
}
# The module runs from a copy in a folder whose name has a space, beside lipok_hub.py (drift's
# class weights); "alone" holds it without lipok_hub.py.
mkdir -p "$T/a b" "$T/alone"
cp "$PY" "$T/a b/lipok_hub_report.py"
cp "$(dirname "$PY")/lipok_hub.py" "$T/a b/lipok_hub.py"
cp "$PY" "$T/alone/lipok_hub_report.py"
R=(python -I "$T/a b/lipok_hub_report.py")
USAGE="USAGE lipok_hub_report.py --html --out FILE [--days N] [--json]"

# gen.py <home> <case>: writes a hub tree under <home>/hub for one case. Times are relative to now.
cat > "$T/gen.py" <<'PYEOF'
import json, os, shutil, sys
from datetime import datetime, timedelta, timezone
home, case = sys.argv[1], sys.argv[2]
hub = os.path.join(home, "hub")
shutil.rmtree(hub, ignore_errors=True)   # a rerun into the same test dir starts from nothing
now = datetime.now(timezone.utc).replace(microsecond=0)
def iso(d): return d.strftime("%Y-%m-%dT%H:%M:%SZ")
def put(rel, lines, mode="w"):
    p = os.path.join(hub, rel); os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, mode, encoding="utf-8", newline="\n") as f:
        for l in lines: f.write((l if isinstance(l, str) else json.dumps(l)) + "\n")
GB = 1024 ** 3
def hist(i, cls="build-gate", verdict="PASS", reason="exit", wait=10, dur=100, ws=2 * GB,
         commit=3 * GB, repo="o/r", job="gate", ago_h=1):
    end = now - timedelta(hours=ago_h)
    return {"schema": 1, "job": "h-%d" % i, "repo": repo, "job_name": job, "class": cls,
            "wait_s": wait, "started": iso(end - timedelta(seconds=dur)), "ended": iso(end),
            "duration_s": dur, "cpu_s": 5, "peak_commit": commit, "peak_ws": ws,
            "exit": 0 if verdict == "PASS" else 1, "verdict": verdict, "sha": None,
            "reason": reason, "future_field": {"x": 1}}
def sample(t, commit=20 * GB, limit=40 * GB, avail=8 * GB, procs=None, schema=True):
    r = {"t": iso(t), "os": "windows", "interval_s": 0.5,
         "cpu": {"available": True, "percent": 10.0, "count": 8},
         "memory": {"available": True, "physical_total": 32 * GB, "physical_available": avail},
         "commit": {"available": True, "total": commit, "limit": limit, "peak": commit},
         "pagefile": {"available": True, "total": 0, "used": 0, "peak": 0},
         "paging": {"available": True, "pages_per_s": 0.0}, "unknown_section": [1, 2]}
    if schema: r = dict(schema=1, **r)
    if procs is not None: r["processes"] = procs
    return r
def proc(pid, name, ws, commit):
    return {"pid": pid, "ppid": 1, "name": name, "ws": ws, "private_ws": ws, "commit": commit, "start": 1}
month = lambda d: "history/%s.jsonl" % d.strftime("%Y-%m")
day = lambda d: "samples/%s.jsonl" % d.strftime("%Y-%m-%d")
if case == "full":
    # build-gate (10 runs, so nearest rank differs from a floor index): waits 10..60 and four 10s
    # -> p50 10, p90 50; durations 100..600 and four 100s -> p50 100, p90 500
    lines = [hist(i, wait=10 * i, dur=100 * i, ago_h=i) for i in range(1, 7)]
    # an ad hoc run of gate with a huge peak: not gate's own weight, so drift leaves it out
    lines.append(dict(hist(11, ws=50 * GB, commit=60 * GB, ago_h=3), adhoc=True, cmd_hash="0" * 64))
    lines.append(hist(12, verdict="TIMEOUT", reason="timeout", ago_h=2))
    lines.append(hist(13, verdict="KILLED", reason="killed", ago_h=2))
    lines.append(hist(14, verdict="KILLED", reason="parent-died", ago_h=2))
    lines[-1]["recovered"] = True
    lines.append(hist(9, cls="office", ws=3 * GB, commit=GB // 4, repo="x/y", job="<script>alert(1)</script>"))
    lines.append(hist(10, cls="build-quick", ws=GB, commit=GB, repo="a&b/c", job="own"))
    put(month(now - timedelta(hours=1)), lines)
    put("ledger/h-run.json", [{"schema": 1, "job": "h-run", "repo": "a&b/c", "job_name": "own",
        "class": "build-quick", "vector": {"cpu": 1, "ws_gb": 0.5, "commit_gb": 4},
        "admitted": True, "started": iso(now), "heartbeat": iso(now)}])
    put("ledger/r-res.json", [{"schema": 1, "job": "r-res", "repo": "o/r", "job_name": "<b>holder</b>",
        "holder": "<b>holder</b>", "class": "office", "reservation": True, "started": iso(now),
        "heartbeat": iso(now)}])
    put("ledger/h-bad.json", ["{not json"])
    procs = {"available": True, "count": 3,
             "by_ws": [proc(11, "node.exe", GB, GB), proc(12, "node.exe", GB, GB), proc(13, "chrome.exe", 4 * GB, 4 * GB)],
             "by_commit": [proc(13, "chrome.exe", 4 * GB, 4 * GB), proc(14, "docker.exe", GB // 2, GB // 2)]}
    put(day(now), [sample(now - timedelta(minutes=10), procs=procs),
                   sample(now - timedelta(minutes=5), commit=30 * GB, schema=False, procs=procs),
                   "this is not json", "[1, 2]", dict(sample(now - timedelta(minutes=4)), schema=2)])
elif case == "samples-only":   # no processes section: only pressure has data
    put(day(now), [sample(now - timedelta(minutes=5)), sample(now - timedelta(minutes=1), schema=False)])
elif case == "history-only":
    put(month(now), [hist(1, ago_h=0)])
elif case == "ledger-only":
    put("ledger/h-run.json", [{"schema": 1, "job": "h-run", "repo": "o/r", "job_name": "gate",
        "class": "build-gate", "started": iso(now), "heartbeat": iso(now)}])
elif case == "old":   # a run 40 days ago; a run and a sample an hour before the 30-day window,
    # in the files of the window's first month and day, so the file name alone does not drop them
    put(month(now - timedelta(days=40)), [hist(1, ago_h=40 * 24)])
    edge = now - timedelta(days=30, hours=1)
    put(month(edge), [hist(2, ago_h=30 * 24 + 1)], mode="a")
    put(day(edge), [sample(edge)])
elif case == "straddle":   # a run that started in the month before the 30-day window's first
    # month (its history file) and ended an hour ago
    since = now - timedelta(days=30)
    started = since.replace(day=1, hour=0, minute=0, second=0) - timedelta(hours=1)
    r = hist(1, ago_h=1)
    r["started"], r["duration_s"] = iso(started), int((now - started).total_seconds())
    put(month(started), [r])
elif case == "nopass":   # history whose runs all passed
    put(month(now), [hist(1, ago_h=0), hist(2, ago_h=0)])
elif case == "month":   # a month of 5-minute samples with processes, ~9k lines over 31 files
    procs = {"available": True, "count": 300,
             "by_ws": [proc(100 + k, "node.exe" if k % 3 == 0 else "proc%d.exe" % k, (k + 1) * 10 ** 8, (k + 1) * 10 ** 8) for k in range(10)],
             "by_commit": [proc(100 + k, "proc%d.exe" % k, (k + 1) * 10 ** 8, (k + 1) * 10 ** 8) for k in range(10)]}
    files = {}
    n = 31 * 24 * 12 - 100
    for i in range(n):
        t = now - timedelta(minutes=5 * (n - i))
        spike = 39 * GB if i == n // 2 + 7 else 20 * GB + (i % 100) * 10 ** 7
        files.setdefault(day(t), []).append(sample(t, commit=spike, procs=procs))
    for rel, lines in files.items(): put(rel, lines)
    print(n)
elif case == "garbage":   # binary junk, a folder where a samples file should be, a bad name
    p = os.path.join(hub, day(now)); os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "wb") as f:
        f.write(b"\xff\xfe\x00garbage\n" + json.dumps(sample(now - timedelta(minutes=1))).encode() + b"\n{\"t\": 5}\n")
        # wrong types in a process row (a list as pid; the same row without a pid in the other
        # ranking counts once), a time far in the future, schema true (not 1)
        odd = {"available": True, "by_ws": [{"name": "node.exe", "ws": 5, "commit": 7, "pid": [1]}],
               "by_commit": [{"name": "node.exe", "ws": 5, "commit": 7}]}
        f.write(json.dumps(sample(now - timedelta(minutes=2), procs=odd)).encode() + b"\n")
        f.write(json.dumps(dict(sample(now), t="3500-01-01T00:00:00Z")).encode() + b"\n")
        f.write(json.dumps(dict(sample(now - timedelta(minutes=3)), schema=True)).encode() + b"\n")
        f.write(b"[" * 200000 + b"]" * 200000 + b"\n")   # nesting too deep for json.loads
    put("ledger/h-deep.json", ["[" * 200000 + "]" * 200000])
    os.makedirs(os.path.join(hub, day(now - timedelta(days=1))))
    put("samples/notes.jsonl", [sample(now)])
    # a lone surrogate in a name (a non-UTF-8 name on POSIX reaches the files this way)
    put(month(now), ['{"schema":1,"job":"h-1","class":"build-gate","ended":"not a time"}',
                     json.dumps(dict(hist(2, ago_h=0, job="bad\udcffname"), wait_s="ten", duration_s=10 ** 400, peak_ws=True))])
PYEOF
mk() { # mk <case>: a fresh LIPOK_HOME for one case
  export LIPOK_HOME="$T/home-$1"; mkdir -p "$LIPOK_HOME"; python -I "$T/gen.py" "$LIPOK_HOME" "$1"
}
# check.py <html file> <json file> <check>: asserts on the page and the record, prints "OK <check>".
cat > "$T/check.py" <<'PYEOF'
import json, re, sys
page_path, rec_path, check = sys.argv[1], sys.argv[2], sys.argv[3]
page = open(page_path, encoding="utf-8").read() if page_path != "-" else ""
rec = None
if rec_path != "-":
    lines = [l for l in open(rec_path, encoding="utf-8").read().splitlines() if l.startswith("{")]
    rec = json.loads(lines[-1])
nodata = re.findall(r'<p class="nodata">([^<]*)</p>', page)
H2 = ["Jobs", "Waits and durations per class", "Failures", "Weight drift", "MCP footprint",
      "Machine pressure"]
def heads():
    got = re.findall(r"<h2>([^<]*)</h2>", page)
    assert got == H2, got
if check == "self-contained":
    heads()
    low = page.lower()
    for bad in ("<script", "http://", "https://", "@import", "url(", "<link", "<img", "<iframe", "onload", "onerror"):
        assert bad not in low, bad
    assert "prefers-color-scheme: dark" in page and "default-src 'none'" in page
    assert "<svg" in page and "<polyline" in page
elif check == "escaped":
    assert "&lt;script&gt;alert(1)&lt;/script&gt;" in page, "job name not escaped"
    assert "&lt;b&gt;holder&lt;/b&gt;" in page and "<b>holder" not in page
    assert "a&amp;b/c" in page and "a&b/c" not in page
elif check == "full":
    heads()
    assert nodata == [], nodata
    j = rec["jobs"]
    assert len(j["running"]) == 2 and j["unreadable"] == ["h-bad"], j["running"]
    kinds = sorted(r["kind"] for r in j["running"]); assert kinds == ["admitted", "reservation"], kinds
    assert j["runs"] == 12, j["runs"]
    assert any(r["recovered"] for r in j["recent"])
    w = {r["class"]: r for r in rec["waits"]["classes"]}["build-gate"]
    assert (w["runs"], w["wait_p50"], w["wait_p90"], w["duration_p50"], w["duration_p90"]) == (10, 10, 50, 100, 500), w
    f = rec["failures"]
    assert f["failed"] == 3 and f["runs"] == 12, f
    by = {(r["verdict"], r["reason"]): r["runs"] for r in f["by_reason"]}
    assert by == {("TIMEOUT", "timeout"): 1, ("KILLED", "killed"): 1, ("KILLED", "parent-died"): 1}, by
    d = {(r["class"], r["job_name"]): r for r in rec["drift"]["rows"]}
    office = d[("office", "<script>alert(1)</script>")]   # class preset office: ws 1, commit 1
    assert office["declared"] == "class" and office["ws_gb_state"] == "over" and office["commit_gb_state"] == "under", office
    own = d[("build-quick", "own")]   # own vector from the ledger: ws 0.5 (over), commit 4 (under)
    assert own["declared"] == "job" and own["ws_gb_declared"] == 0.5 and own["ws_gb_state"] == "over" and own["commit_gb_state"] == "under", own
    gate = d[("build-gate", "gate")]   # preset ws 3 commit 5; measured 2 and 3: ok
    assert gate["ws_gb_state"] == "ok" and gate["commit_gb_state"] == "ok", gate
    assert gate["runs"] == 9 and rec["drift"]["adhoc_skipped"] == 1, (gate, rec["drift"]["adhoc_skipped"])
    assert rec["drift"]["weights"] == "lipok_hub.CLASSES"
    m = {r["program"]: r for r in rec["mcp"]["programs"]}
    assert set(m) == {"node", "docker"}, m   # chrome is no MCP launcher
    assert m["node"]["instances_max"] == 2 and m["node"]["ws_max"] == 2 * 1024 ** 3 and m["node"]["samples"] == 2, m
    assert rec["mcp"]["with_processes"] == 2
    p = rec["pressure"]
    assert p["points_read"] == 2 and p["commit_peak"] == 30 * 1024 ** 3 and abs(p["commit_pct_peak"] - 0.75) < 1e-9, p
    notes = " | ".join(rec["notes"])
    assert "1 record(s) of another schema skipped" in notes and "2 unreadable line(s) skipped" in notes, notes
    assert rec["sources"] == {"ledger": 3, "history": 12, "samples": 2}, rec["sources"]
elif check == "samples-only":
    heads()
    assert len(nodata) == 5, nodata   # jobs, waits, failures, drift, mcp
    assert any("process data" in n for n in nodata) and "<polyline" in page
elif check == "history-only":
    heads()
    assert "no data: the ledger is empty" in nodata, nodata
    assert sum("no sample" in n for n in nodata) == 2, nodata   # mcp, pressure
    assert "<svg" not in page
elif check == "ledger-only":
    heads()
    assert sum("no history line" in n for n in nodata) == 5, nodata   # by repo, recent, waits, failures, drift
    assert "h-run" in page
elif check == "no-weights":
    assert "no class weights: lipok_hub.py" in page, "drift does not say why"
    assert rec["drift"]["weights"] is None and rec["drift"]["rows"], rec["drift"]
elif check == "nopass":
    assert "no failed run in 2 runs" in page
elif check == "old-out":
    assert rec is None or rec["sources"]["history"] == 0
elif check == "old-in":
    assert rec["sources"]["history"] == 2 and rec["sources"]["samples"] == 1 and rec["days"] == 60, rec["sources"]
elif check == "month":
    expected = int(sys.argv[4]); size_max = int(sys.argv[5])
    p = rec["pressure"]
    assert p["points_read"] == expected, (p["points_read"], expected)
    assert len(p["points"]) <= 360, len(p["points"])
    assert p["commit_peak"] == 39 * 1024 ** 3, p["commit_peak"]   # the one spike survives downsampling
    assert max(x["commit"] for x in p["points"]) == 39 * 1024 ** 3
    assert len(page.encode("utf-8")) < size_max, len(page.encode("utf-8"))
    assert {r["program"] for r in rec["mcp"]["programs"]} == {"node"}
elif check == "garbage":
    notes = " | ".join(rec["notes"])
    assert "cannot be read" in notes, notes
    assert "unreadable line(s) skipped" in notes, notes
    assert rec["sources"]["samples"] == 2 and rec["sources"]["history"] == 1, rec["sources"]
    w = rec["waits"]["classes"][0]
    assert w["wait_p50"] is None and w["duration_p50"] is None, w
    assert rec["drift"]["rows"][0]["ws_gb_measured"] is None
    assert "1 record(s) of another schema skipped" in notes, notes   # schema true
    m = {r["program"]: r for r in rec["mcp"]["programs"]}
    assert m["node"]["instances_max"] == 1 and m["node"]["ws_max"] == 5, m
    assert "bad?name" in page, "a lone surrogate is not replaced"
    assert rec["jobs"]["unreadable"] == ["h-deep"], rec["jobs"]["unreadable"]
elif check == "straddle":
    assert rec["sources"]["history"] == 1, rec["sources"]
elif check == "json-only":
    assert rec["schema"] == 1 and set(rec) >= {"jobs", "waits", "failures", "drift", "mcp", "pressure", "notes"}
print("OK " + check)
PYEOF
# probe.py <module path> <check>: how the module loads.
cat > "$T/probe.py" <<'PYEOF'
import ast, importlib.util, os, sys
path, check = sys.argv[1], sys.argv[2]
if check == "top-imports":   # lipok_hub only inside a function, so importing this module is safe
    def walk(node):
        for child in ast.iter_child_nodes(node):
            if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)):
                continue
            names = ([a.name for a in child.names] if isinstance(child, ast.Import)
                     else [child.module or ""] if isinstance(child, ast.ImportFrom) else [])
            for n in names:
                assert n.split(".")[0] not in ("lipok", "lipok_hub", "lipok_runner"), n
            walk(child)
    walk(ast.parse(open(path, encoding="utf-8").read()))
elif check == "import":
    spec = importlib.util.spec_from_file_location("lipok_hub_report", path)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    assert not any(k.startswith("lipok_hub") and k != "lipok_hub_report" for k in sys.modules)
    hub, why = m.load_hub()
    assert hub is not None and "build-gate" in hub.CLASSES, why
print("OK " + check)
PYEOF
# tree.py <dir>: one line per file: path, size, sha256 (to prove the hub files are untouched)
cat > "$T/tree.py" <<'PYEOF'
import hashlib, os, sys
for root, dirs, files in sorted(os.walk(sys.argv[1])):
    dirs.sort()
    for n in sorted(files):
        p = os.path.join(root, n)
        print(os.path.relpath(p, sys.argv[1]), os.path.getsize(p), hashlib.sha256(open(p, "rb").read()).hexdigest())
PYEOF

t probe-top-imports 0 "OK top-imports" -- python -I "$T/probe.py" "$PY" top-imports
t probe-import 0 "OK import" -- python -I "$T/probe.py" "$T/a b/lipok_hub_report.py" import
t syntax 0 "" -- python -I -m py_compile "$PY"

# usage (exit 2)
export LIPOK_HOME="$T/home-empty"; mkdir -p "$LIPOK_HOME"
t usage-none 2 "$USAGE" -- "${R[@]}"
t usage-html-no-out 2 "$USAGE" -- "${R[@]}" --html
t usage-out-no-html 2 "$USAGE" -- "${R[@]}" --out "$T/x.html"
t usage-out-no-value 2 "$USAGE" -- "${R[@]}" --html --out
t usage-days-zero 2 "$USAGE" -- "${R[@]}" --json --days 0
t usage-days-word 2 "$USAGE" -- "${R[@]}" --json --days ten
t usage-days-big 2 "$USAGE" -- "${R[@]}" --json --days 99999
t usage-unknown 2 "$USAGE" -- "${R[@]}" --json --since 2026-01-01
t usage-twice 2 "$USAGE" -- "${R[@]}" --json --json
t help 0 "1" -- bash -c '"$@" --help | grep -c "^Options:"' _ "${R[@]}"

# nothing to report (exit 3), no file written
t nothing-no-hub 3 "NOTHING TO REPORT no ledger entry, history line or sample in the last 30 days under $LIPOK_HOME/hub" -- "${R[@]}" --html --out "$T/empty.html"
t nothing-no-file 0 "absent" -- bash -c '[ -e "$1" ] && echo present || echo absent' _ "$T/empty.html"
mkdir -p "$LIPOK_HOME/hub/ledger" "$LIPOK_HOME/hub/history" "$LIPOK_HOME/hub/samples"
t nothing-empty-dirs 3 "NOTHING TO REPORT no ledger entry, history line or sample in the last 30 days under $LIPOK_HOME/hub" -- "${R[@]}" --json
mk old
t nothing-old 3 "NOTHING TO REPORT no ledger entry, history line or sample in the last 30 days under $LIPOK_HOME/hub" -- "${R[@]}" --json
"${R[@]}" --json --days 60 > "$T/old.out" 2>&1
t days-includes 0 "OK old-in" -- python -I "$T/check.py" - "$T/old.out" old-in

# the full case: every section with data
mk full
FULLHOME="$LIPOK_HOME"
python -I "$T/tree.py" "$FULLHOME" > "$T/tree-before.txt"
t refused-in-hub 4 "REFUSED --out $FULLHOME/hub/r.html is inside the hub folder: its files are read-only here" -- "${R[@]}" --html --out "$FULLHOME/hub/r.html"
mkdir -p "$T/adir"
t refused-folder 4 "REFUSED --out $T/adir is a folder" -- "${R[@]}" --html --out "$T/adir"
t full-run 0 "REPORT $T/out dir/full.html" -- bash -c 'mkdir -p "$1/out dir"; shift; "$@"' _ "$T" "${R[@]}" --html --out "$T/out dir/full.html" --json
"${R[@]}" --html --out "$T/out dir/full.html" --json > "$T/full.out" 2>&1
t full-sections 0 "OK full" -- python -I "$T/check.py" "$T/out dir/full.html" "$T/full.out" full
t full-self-contained 0 "OK self-contained" -- python -I "$T/check.py" "$T/out dir/full.html" - self-contained
t full-escaped 0 "OK escaped" -- python -I "$T/check.py" "$T/out dir/full.html" - escaped
python -I "$T/tree.py" "$FULLHOME" > "$T/tree-after.txt"
t hub-untouched 0 "same" -- bash -c 'cmp -s "$1" "$2" && echo same || echo changed' _ "$T/tree-before.txt" "$T/tree-after.txt"
t no-temp-left 0 "full.html" -- bash -c 'ls -A "$1"' _ "$T/out dir"
t json-only 0 "OK json-only" -- bash -c '"${@:2}" --json > "$1/j.out" 2>&1 && python -I "$1/check.py" - "$1/j.out" json-only' _ "$T" "${R[@]}"
t json-last-line 0 "{" -- bash -c '"$@" --json | tail -1 | cut -c1' _ "${R[@]}"
# without lipok_hub.py beside it: drift says "no class weights", the rest still renders
python -I "$T/alone/lipok_hub_report.py" --html --out "$T/alone.html" --json > "$T/alone.out" 2>&1
t no-weights 0 "OK no-weights" -- python -I "$T/check.py" "$T/alone.html" "$T/alone.out" no-weights

# each section empty
for c in samples-only history-only ledger-only; do
  mk "$c"
  "${R[@]}" --html --out "$T/$c.html" --json > "$T/$c.out" 2>&1
  t "empty-$c" 0 "OK $c" -- python -I "$T/check.py" "$T/$c.html" "$T/$c.out" "$c"
done
mk nopass
"${R[@]}" --html --out "$T/nopass.html" > /dev/null 2>&1
t no-failures 0 "OK nopass" -- python -I "$T/check.py" "$T/nopass.html" - nopass
mk straddle
"${R[@]}" --json > "$T/straddle.out" 2>&1
t month-before-window 0 "OK straddle" -- python -I "$T/check.py" - "$T/straddle.out" straddle

# garbage lines, an unreadable samples file, wrong types
mk garbage
"${R[@]}" --html --out "$T/garbage.html" --json > "$T/garbage.out" 2>&1
t garbage-rc 0 "REPORT $T/garbage.html" -- tail -1 "$T/garbage.out"
t garbage 0 "OK garbage" -- python -I "$T/check.py" "$T/garbage.html" "$T/garbage.out" garbage

# a month of 5-minute samples: rendered in seconds, the page bounded
mk month > "$T/month.n"; N=$(tr -d '\r' < "$T/month.n")
START=$(date +%s)
"${R[@]}" --html --out "$T/month.html" --json --days 40 > "$T/month.out" 2>&1; MRC=$?
SECS=$(( $(date +%s) - START ))
t month-rc 0 "0 REPORT $T/month.html" -- bash -c 'echo "$1 $(tail -1 "$2")"' _ "$MRC" "$T/month.out"
t month-fast 0 "fast" -- bash -c '[ "$1" -le 20 ] && echo fast || echo "slow $1 s"' _ "$SECS"
t month-bounded 0 "OK month" -- python -I "$T/check.py" "$T/month.html" "$T/month.out" month "$N" 300000
# loading lipok_hub.py by path writes no bytecode beside it (-I does not imply -B)
t no-bytecode 0 "0" -- bash -c 'ls "$1/__pycache__" 2>/dev/null | grep -c "^lipok_hub\." || true' _ "$T/a b"
echo "hub report: month of $N samples in ${SECS}s, page $(wc -c < "$T/month.html") bytes"
echo "PASS=$PASS FAIL=$FAIL"
