#!/usr/bin/env bash
# Tests for lipok_watch.py, the watcher and its registry: usage and named errors; the record a
# running watcher writes (every field, its own identity, numbers for memory and CPU) and its
# bounded rewrites; `list` with live, dead, unknown (another pid space) and broken records; the
# duplicate guard (a live watcher of the same session and task refused by name, another session
# allowed, --adopt stopping the old one by identity and carrying its seq on, a dead record and a
# record whose pid now runs with another start time reclaimed without killing anything); `stop`
# (a cooperative watcher ends itself, one that does not is ended by identity after --grace, only
# the named project and task, a reused pid reclaimed and its process left running); clean exits
# (--once, --hours, a batch, a source that fails) remove the record; the batch line and its seq;
# the module imports with no side effect and measures "n/a" when the OS facility is missing; the
# CI workflow runs this file and prints every step's output on failure.
# Every process a test starts is started by proc.py (below), recorded with its pid and start time,
# and ended on every path by that identity - never by name or pattern.
# Usage: bash tests/watch.sh <path to lipok_watch.py> <empty test dir>
# (on Windows the test dir in drive-letter form, `cygpath -m`)
set -u
PASS=0; FAIL=0; FAILED=; DONE=
summary() { # summary <fail count>: the stderr reason, the step summary, then the last line
  if [ "$1" != 0 ]; then
    [ -n "$FAILED" ] && echo "watch tests: $FAIL failed:$FAILED" >&2
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      { echo "watch tests: PASS=$PASS FAIL=$1"; [ -n "$FAILED" ] && echo "failed:$FAILED"; [ "$1" != "$FAIL" ] && echo "the harness stopped early"; } 2>/dev/null >> "$GITHUB_STEP_SUMMARY"
    fi
  fi
  echo "watch tests: PASS=$PASS FAIL=$1"
}
cleanup() { # end every process this run started, by its recorded pid and start time
  [ -n "${T:-}" ] && [ -f "$T/pids" ] && [ -f "$T/proc.py" ] && python -I "$T/proc.py" cleanup "$T/pids" >/dev/null 2>&1
  return 0
}
finish() {
  local rc=$?
  cleanup
  [ -n "$DONE" ] && return
  echo "watch tests: the harness stopped early (exit $rc) after PASS=$PASS FAIL=$FAIL" >&2
  summary $((FAIL+1))
  exit 1
}
trap finish EXIT
PY="${1:?usage: bash tests/watch.sh <lipok_watch.py> <empty test dir>}"
T="${2:?usage: bash tests/watch.sh <lipok_watch.py> <empty test dir>}"
mkdir -p "$T"
export LIPOK_HOME="$T/home"   # never the real ~/.lipok
# never the real gh: every watch below reads GitHub through the fake (tests/fixtures/watch/fakegh.py),
# which answers from $FAKE_GH_CASE (none: every PR open, no checks) and logs each call
FG="$(cd "$(dirname "$0")" && pwd)/fixtures/watch/fakegh.py"
if command -v cygpath >/dev/null 2>&1; then FG=$(cygpath -m "$FG"); fi
export LIPOK_GH="python -I $FG" FAKE_GH_CASE="$T/gh-none.json" FAKE_GH_LOG="$T/gh-calls.log"
ok() { PASS=$((PASS+1)); }
no() { FAIL=$((FAIL+1)); FAILED="$FAILED $1"; echo "FAIL $1: ${2:-}"; }
# t <name> <expected exit> <expected last line, or a glob when it holds *> -- cmd...
t() {
  local name="$1" ex="$2" want="$3" o c l m=; shift 4
  o=$("$@" 2>&1); c=$?
  l=$(printf '%s\n' "$o" | tail -1 | tr -d '\r')
  case "$want" in *'*'*) [[ "$l" == $want ]] && m=1;; *) [ "$l" = "$want" ] && m=1;; esac
  if [ "$c" = "$ex" ] && [ -n "$m" ]; then ok; else no "$name" "rc=$c out=$o"; fi
}
SRC="$(cd "$(dirname "$PY")" && pwd)"
if command -v cygpath >/dev/null 2>&1; then SRC=$(cygpath -m "$SRC"); fi
# The module runs from a copy beside the scripts it loads, in a folder whose name has a space; "alone"
# holds the module only.
mkdir -p "$T/a b" "$T/alone"
cp "$PY" "$T/a b/lipok_watch.py"
for f in lipok_state.py lipok_runner.py lipok_hub.py lipok_usage.py lipok.py; do cp "$SRC/$f" "$T/a b/$f"; done
cp "$PY" "$T/alone/lipok_watch.py"
M="$T/a b/lipok_watch.py"
W=(python -I "$M")
: > "$T/pids"

# proc.py <cmd> ...: the test's own processes, by identity (the module's process_start and its
# identity-checked end).
#   start <out> -- cmd...        start cmd detached, output to <out>; prints "<pid> <start>" and
#                                adds the line to $T/pids
#   alive <pid> <start>          prints yes or no
#   end <pid> <start>            end it if it still has that identity; prints ended or gone
#   cleanup <pidfile>            end every process listed there that still has its identity
#   wait-rec <home> <pid> <s>    wait up to s seconds for a record with that pid; prints its id
#   wait-gone <pid> <start> <s>  wait up to s seconds for the identity to be gone; yes or no
#   wait-norec <home> <id> <s>   wait up to s seconds for the record to be gone; yes or no
#   mkrec <home> <id> <pid> <start> <session> <repo> <task> [space] [seq]   write a record
cat > "$T/proc.py" <<'PYEOF'
import importlib.util, json, os, pathlib, subprocess, sys, time
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("lipok_watch", os.environ["WATCH_MODULE"])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
R = m._runner()
cmd, a = sys.argv[1], sys.argv[2:]
def alive(pid, start):
    return R.process_start(int(pid)) == int(start)
if cmd == "start":
    out, argv = a[0], a[2:]
    kw = {"creationflags": 0x200 | 0x08000000} if os.name == "nt" else {"start_new_session": True}
    with open(out, "wb") as f:
        p = subprocess.Popen(argv, stdout=f, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, **kw)
    start = R.process_start(p.pid)
    with open(os.environ["WATCH_PIDS"], "a") as f:
        f.write(f"{p.pid} {start}\n")
    print(p.pid, start)
elif cmd == "alive":
    print("yes" if alive(*a) else "no")
elif cmd == "end":
    pid, start = int(a[0]), int(a[1])
    print("ended" if m._terminate_identity(pid, start, R) else "gone")
elif cmd == "cleanup":
    for line in open(a[0]):
        try:
            pid, start = line.split()
            if start != "None" and alive(pid, start):
                m._terminate_identity(int(pid), int(start), R)
        except Exception:
            pass
elif cmd == "wait-rec":
    end = time.time() + float(a[2])
    while time.time() < end:
        for p in pathlib.Path(a[0], "watchers").glob("*.json"):
            try:
                r = json.loads(p.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                continue
            if r.get("pid") == int(a[1]):
                print(r["id"]); sys.exit(0)
        time.sleep(0.1)
    print("none"); sys.exit(1)
elif cmd == "wait-gone":
    end = time.time() + float(a[2])
    while alive(a[0], a[1]) and time.time() < end:
        time.sleep(0.1)
    print("no" if alive(a[0], a[1]) else "yes")
elif cmd == "wait-norec":
    p, end = pathlib.Path(a[0], "watchers", a[1] + ".json"), time.time() + float(a[2])
    while p.exists() and time.time() < end:
        time.sleep(0.1)
    print("no" if p.exists() else "yes")
elif cmd == "mkrec":
    home, rid, pid, start, session, repo, task = a[:7]
    space = a[7] if len(a) > 7 and a[7] != "-" else m.pid_space()
    rec = {"schema": 1, "id": rid, "pid": int(pid), "pid_start": int(start), "pid_space": space,
           "session": session, "project": repo, "task": task, "lanes": [], "started": "x",
           "last_tick": "x", "every_s": 30, "hours": 12, "seq": int(a[8]) if len(a) > 8 else 0,
           "took_over": [], "counters": {}, "rss_bytes": "n/a", "rss_peak_bytes": "n/a", "cpu_s": "n/a"}
    d = pathlib.Path(home, "watchers"); d.mkdir(parents=True, exist_ok=True)
    (d / f"{rid}.json").write_text(json.dumps(rec), encoding="utf-8")
    print("OK")
PYEOF
export WATCH_MODULE="$M" WATCH_PIDS="$T/pids"
export LIPOK_WATCH_COALESCE_S=0   # test-only: a batch goes out on the poll that finds it (coalescing: its own tests)
P=(python -I "$T/proc.py")
pp() { "${P[@]}" "$@" | tr -d '\r'; }   # a value to capture: no CR from Windows
# a process that ignores SIGTERM and stop files: only the end after --grace stops it
SLEEP=(python -I -c "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(300)")
WOPT=(--every 1 --record-every 1 --hours 0.05)   # a background watcher ends by itself in 3 min
nrec() { local n=0 f; for f in "$LIPOK_HOME"/watchers/*.json; do [ -e "$f" ] && n=$((n+1)); done; echo $n; }
jget() { python -I -c 'import json,sys; r=json.load(open(sys.argv[1],encoding="utf-8")); v=r
for k in sys.argv[2].split("."): v=v[k]
print(json.dumps(v))' "$1" "$2"; }

# --- usage and named errors (each with --once: a refusal that broke still ends) ------------------
t usage-none 2 "ERROR usage: the following arguments are required: cmd" -- "${W[@]}"
t usage-unknown 2 "ERROR usage: *invalid choice*" -- "${W[@]}" nope
t usage-missing 2 "ERROR usage: the following arguments are required: --session" -- "${W[@]}" watch --repo o/r --task t1
t bad-repo 2 "ERROR bad --repo 'o': owner/name" -- "${W[@]}" watch --repo o --task t1 --session s --once
t bad-task 2 "ERROR bad --task '1': t<n>" -- "${W[@]}" watch --repo o/r --task 1 --session s --once
t bad-session 2 "ERROR bad --session 'a b': letters, digits and . _ : - only" -- "${W[@]}" watch --repo o/r --task t1 --session "a b" --once
t bad-lanes 2 "ERROR usage: argument --lanes: lanes are distinct numbers above 0: 1,1" -- "${W[@]}" watch --repo o/r --task t1 --session s --lanes 1,1 --once
t bad-every 2 "ERROR usage: argument --every: below 0.1: 0" -- "${W[@]}" watch --repo o/r --task t1 --session s --every 0 --once
t bad-record-every 2 "ERROR usage: argument --record-every: below 1: 0.5" -- "${W[@]}" watch --repo o/r --task t1 --session s --record-every 0.5 --once
t bad-hours 2 "ERROR usage: argument --hours: not above 0: -1" -- "${W[@]}" watch --repo o/r --task t1 --session s --hours=-1 --once
t bad-grace 2 "ERROR usage: argument --grace: not a number: x" -- "${W[@]}" stop --repo o/r --task t1 --grace x
t bad-stop-task 2 "ERROR bad --task 'x': t<n>" -- "${W[@]}" stop --repo o/r --task x
t help 0 "*" -- "${W[@]}" --help
t alone-no-state 2 "ERROR cannot load */alone/lipok_runner.py: *" -- python -I "$T/alone/lipok_watch.py" watch --repo o/r --task t1 --session s --once
t list-empty 0 "WATCHERS 0 live=0 dead=0" -- "${W[@]}" list
t stop-empty 0 "STOPPED 0 reclaimed=0" -- "${W[@]}" stop --repo o/r --task t1

# --- once, hours: clean exits leave no record ----------------------------------------------------
t once 0 "WATCH END once" -- "${W[@]}" watch --repo o/r --task t1 --session s0 --lanes 1,2 --once
t once-norec 0 "0" -- nrec
t hours 0 "WATCH END hours 0.0005" -- "${W[@]}" watch --repo o/r --task t1 --session s0 --every 1 --hours 0.0005
t hours-norec 0 "0" -- nrec

# --- a running watcher: its record ---------------------------------------------------------------
read -r APID ASTART < <(pp start "$T/a.out" -- "${W[@]}" watch --repo o/r --task t1 --session s1 --lanes 1,2 "${WOPT[@]}")
AID=$(pp wait-rec "$LIPOK_HOME" "$APID" 20)
AREC="$LIPOK_HOME/watchers/$AID.json"
if [ -f "$AREC" ]; then ok; else no rec-written "no record for pid $APID: $(cat "$T/a.out")"; fi
cat > "$T/fields.py" <<'PYEOF'
import importlib.util, json, os, re, sys
spec = importlib.util.spec_from_file_location("lipok_watch", os.environ["WATCH_MODULE"])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
path, pid = sys.argv[1], int(sys.argv[2])
r = json.load(open(path, encoding="utf-8"))
want = {"schema", "id", "pid", "pid_start", "pid_space", "session", "project", "task", "lanes",
        "started", "last_tick", "every_s", "hours", "seq", "took_over", "rss_bytes",
        "rss_peak_bytes", "cpu_s", "counters", "sampling"}
assert set(r) == want, sorted(set(r) ^ want)
assert r["schema"] == 1 and r["pid"] == pid, r
assert r["pid_start"] == m._runner().process_start(pid) and type(r["pid_start"]) is int, r
assert r["pid_space"] == m.pid_space(), r
assert (r["session"], r["project"], r["task"], r["lanes"]) == ("s1", "o/r", "t1", [1, 2]), r
assert os.path.basename(path) == r["id"] + ".json" and re.fullmatch(r"\d{8}T\d{6}Z-\d+", r["id"]), r
for k in ("started", "last_tick"):
    assert re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", r[k]), r
assert (r["every_s"], r["hours"], r["seq"], r["took_over"]) == (1.0, 0.05, 0, []), r
assert set(r["counters"]) == {"ticks", "polls", "events", "batches", "record_writes"}, r
sp = r["sampling"]   # a running watch samples the machine (its own tests below)
assert set(sp) == {"on", "every_s", "written", "locked", "rate", "error", "last", "last_at",
                   "last_ms", "last_error"}, sp
assert sp["on"] is True and sp["every_s"] == 300.0 and sp["error"] == 0, sp
assert type(r["rss_bytes"]) is int and r["rss_bytes"] > 0, r
assert type(r["rss_peak_bytes"]) is int and r["rss_peak_bytes"] >= r["rss_bytes"] // 2, r
assert isinstance(r["cpu_s"], (int, float)) and r["cpu_s"] >= 0, r
print("OK")
PYEOF
t rec-fields 0 "OK" -- python -I "$T/fields.py" "$AREC" "$APID"
# rewritten once a second (--record-every 1), never once per loop pass or poll: on a clock of its own
# (clocked.py), polls every 0.25 s; the record of the 10th second holds 41 polls and 12 writes, the
# first two of them at the start
CK=(python -I "$(dirname "$FG")/clocked.py" "$M")
t rec-ticks 0 "polls=41 writes=12" -- env LIPOK_WATCH_SAMPLE=0 "${CK[@]}" 10.4 watch --repo o/r --task t1 --session s-ticks --every 0.25 --record-every 1
t list-live 0 "WATCHERS 1 live=1 dead=0" -- "${W[@]}" list
t list-line 0 "$AID live pid=$APID project=o/r task=t1 session=s1 lanes=1,2 seq=0 *" -- sh -c '"$@" | grep "^$0 "' "$AID" "${W[@]}" list

# --- the duplicate guard -------------------------------------------------------------------------
t dup-refused 2 "ERROR duplicate $AID pid=$APID (a live watcher holds session s1 task t1; --adopt takes it over)" -- "${W[@]}" watch --repo o/r --task t1 --session s1 --once
t dup-left-alive 0 "yes" -- "${P[@]}" alive "$APID" "$ASTART"
t dup-other-session 0 "WATCH END once" -- "${W[@]}" watch --repo o/r --task t1 --session s2 --once
t dup-other-task 0 "WATCH END once" -- "${W[@]}" watch --repo o/r --task t2 --session s1 --once
t dup-other-repo 0 "WATCH END once" -- "${W[@]}" watch --repo o/q --task t1 --session s1 --once
t dup-count 0 "1" -- nrec
# --adopt: the old watcher is stopped by identity (it ends itself on the stop request) and the
# new one names it in took_over (the seq carried on: the module test below)
read -r BPID BSTART < <(pp start "$T/b.out" -- "${W[@]}" watch --repo o/r --task t1 --session s1 --adopt "${WOPT[@]}")
BID=$(pp wait-rec "$LIPOK_HOME" "$BPID" 30)
t adopt-old-gone 0 "yes" -- "${P[@]}" wait-gone "$APID" "$ASTART" 15
t adopt-old-said 0 "WATCH END stopped" -- tail -1 "$T/a.out"
t adopt-old-norec 0 "yes" -- "${P[@]}" wait-norec "$LIPOK_HOME" "$AID" 5
BREC="$LIPOK_HOME/watchers/$BID.json"
t adopt-took-over 0 "[\"$AID\"]" -- jget "$BREC" took_over
t adopt-note 0 "WATCH adopted $AID pid=$APID" -- sh -c 'grep "^WATCH adopted" "$0"' "$T/b.out"
t adopt-count 0 "1" -- nrec

# --- stop: a cooperative watcher, then the identity rules ----------------------------------------
t stop-other-task 0 "STOPPED 0 reclaimed=0" -- "${W[@]}" stop --repo o/r --task t9
t stop-other-left 0 "yes" -- "${P[@]}" alive "$BPID" "$BSTART"
t stop-coop 0 "STOPPED 1 reclaimed=0" -- sh -c '"$@" > "$0"; c=$?; cat "$0"; exit $c' "$T/stop-coop.txt" "${W[@]}" stop --repo o/r --task t1
t stop-coop-line 0 "STOPPED $BID pid=$BPID" -- head -1 "$T/stop-coop.txt"
t stop-coop-gone 0 "no" -- "${P[@]}" alive "$BPID" "$BSTART"
t stop-coop-said 0 "WATCH END stopped" -- tail -1 "$T/b.out"
t stop-coop-norec 0 "0" -- nrec
t stop-coop-nostop 0 "0" -- sh -c 'ls "$0"/watchers | grep -c "\.stop$" || true' "$LIPOK_HOME"

# A process that is not a watcher and ignores stop requests, under a record with its true
# identity: ended after --grace, by that identity. Beside it, another task's: left running.
read -r S1PID S1START < <(pp start "$T/s1.out" -- "${SLEEP[@]}")
read -r S2PID S2START < <(pp start "$T/s2.out" -- "${SLEEP[@]}")
"${P[@]}" mkrec "$LIPOK_HOME" w-hard "$S1PID" "$S1START" sx o/r t3 >/dev/null
"${P[@]}" mkrec "$LIPOK_HOME" w-other "$S2PID" "$S2START" sx o/r t4 >/dev/null
t stop-hard 0 "STOPPED 1 reclaimed=0" -- "${W[@]}" stop --repo o/r --task t3 --grace 1
t stop-hard-ended 0 "no" -- "${P[@]}" alive "$S1PID" "$S1START"
t stop-hard-norec 0 "no" -- sh -c 'test -e "$0.json" -o -e "$0.stop" && echo yes || echo no' "$LIPOK_HOME/watchers/w-hard"
t stop-hard-other-alive 0 "yes" -- "${P[@]}" alive "$S2PID" "$S2START"
# a record whose pid now runs with another start time (reused): reclaimed, the process untouched
"${P[@]}" mkrec "$LIPOK_HOME" w-reused "$S2PID" "$((S2START+1))" sx o/r t5 >/dev/null
t stop-reused 0 "STOPPED 0 reclaimed=1" -- "${W[@]}" stop --repo o/r --task t5 --grace 1
t stop-reused-alive 0 "yes" -- "${P[@]}" alive "$S2PID" "$S2START"
t stop-reused-norec 0 "no" -- sh -c 'test -e "$0" && echo yes || echo no' "$LIPOK_HOME/watchers/w-reused.json"
# the end itself checks the identity once more: a wrong start time ends nothing
t end-wrong-identity 0 "gone" -- "${P[@]}" end "$S2PID" "$((S2START+1))"
t end-wrong-alive 0 "yes" -- "${P[@]}" alive "$S2PID" "$S2START"
# a dead record (its process ended): reclaimed by stop
t end-s1 0 "gone" -- "${P[@]}" end "$S1PID" "$S1START"
"${P[@]}" mkrec "$LIPOK_HOME" w-dead "$S1PID" "$S1START" sx o/r t6 >/dev/null
t list-dead 0 "WATCHERS 2 live=1 dead=1" -- "${W[@]}" list
t stop-dead 0 "STOPPED 0 reclaimed=1" -- sh -c '"$@" > "$0"; c=$?; cat "$0"; exit $c' "$T/stop-dead.txt" "${W[@]}" stop --repo o/r --task t6
t stop-dead-line 0 "RECLAIMED w-dead pid=$S1PID" -- head -1 "$T/stop-dead.txt"
# another pid space: unknown, never stopped or reclaimed; a broken file: listed, not counted
"${P[@]}" mkrec "$LIPOK_HOME" w-foreign "$S2PID" "$S2START" sx o/r t7 "linux elsewhere pid:[1]" >/dev/null
printf '{not json' > "$LIPOK_HOME/watchers/w-broken.json"
t list-mixed 0 "WATCHERS 3 live=1 dead=0" -- "${W[@]}" list
t list-foreign 0 "w-foreign unknown pid=$S2PID *" -- sh -c '"$@" list | grep "^w-foreign "' _ "${W[@]}"
t list-broken 0 "w-broken broken file=*/watchers/w-broken.json" -- sh -c '"$@" list | grep "^w-broken "' _ "${W[@]}"
t stop-foreign 0 "STOPPED 0 reclaimed=0" -- "${W[@]}" stop --repo o/r --task t7 --grace 1
t stop-foreign-kept 0 "yes" -- sh -c 'test -e "$0" && echo yes || echo no' "$LIPOK_HOME/watchers/w-foreign.json"
t stop-foreign-alive 0 "yes" -- "${P[@]}" alive "$S2PID" "$S2START"
rm -f "$LIPOK_HOME/watchers/w-foreign.json" "$LIPOK_HOME/watchers/w-broken.json" "$LIPOK_HOME/watchers/w-other.json"

# --- the guard reclaims dead and reused records, killing nothing --------------------------------
"${P[@]}" mkrec "$LIPOK_HOME" w-g-dead "$S1PID" "$S1START" s3 o/r t1 - 4 >/dev/null
"${P[@]}" mkrec "$LIPOK_HOME" w-g-reused "$S2PID" "$((S2START+1))" s3 o/r t1 - 9 >/dev/null
t guard-reclaims 0 "WATCH END once" -- sh -c '"$@" 2> "$0"' "$T/guard.err" "${W[@]}" watch --repo o/r --task t1 --session s3 --once
t guard-reclaims-note 0 "2" -- grep -c "^WATCH reclaimed w-g-" "$T/guard.err"
t guard-reclaimed-norec 0 "0" -- nrec
t guard-reused-alive 0 "yes" -- "${P[@]}" alive "$S2PID" "$S2START"
t end-s2 0 "ended" -- "${P[@]}" end "$S2PID" "$S2START"

# --- the module: import, usage fallback, batches, seq, API ---------------------------------------
cat > "$T/mod.py" <<'PYEOF'
import ast, contextlib, importlib.util, io, json, os, pathlib, sys
sys.dont_write_bytecode = True
path, home = sys.argv[1], pathlib.Path(sys.argv[2])
os.environ["LIPOK_HOME"] = str(home)
for node in ast.parse(open(path, encoding="utf-8").read()).body:
    names = [a.name for a in node.names] if isinstance(node, ast.Import) else \
        [node.module or ""] if isinstance(node, ast.ImportFrom) else []
    assert not any(n.startswith("lipok") or n in ("ctypes", "resource") for n in names), names
before = set(sys.modules)
buf = io.StringIO()
with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
    spec = importlib.util.spec_from_file_location("lipok_watch", path)
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
new = set(sys.modules) - before
assert not any(k.startswith("lipok_") or k in ("ctypes", "resource") for k in new), sorted(new)
assert buf.getvalue() == "" and not home.exists(), (buf.getvalue(), home.exists())
# memory and CPU: numbers on this OS; "n/a" when the facility is missing
u = m.self_usage()
assert type(u["rss_bytes"]) is int and u["rss_bytes"] > 0 and isinstance(u["cpu_s"], float), u
def missing():
    raise OSError("no facility")
m._native_usage = missing
assert m.self_usage() == {"rss_bytes": "n/a", "rss_peak_bytes": "n/a", "cpu_s": "n/a"}
# the batch line
assert m.format_batch(3, [("lane1", "READY", "t1/L1/K1/x#1"), ("pr12", "MERGED", "12")]) == \
    "WATCH 3 lane1:READY t1/L1/K1/x#1 · pr12:MERGED 12"
for bad in ([("lane 1", "READY", "x")], [("lane1", "READY", "a·b")], [("lane1", "", "x")],
            [("lane1:x", "READY", "k")], [("lane1", "RE:ADY", "k")], []):
    try:
        m.format_batch(1, bad); raise AssertionError(bad)
    except ValueError:
        pass
class Src:
    def __init__(self, polls): self.polls = list(polls)
    def poll(self, now): return self.polls.pop(0) if self.polls else []
def run(argv, sources):
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
        code = m.main(argv, sources=sources)
    return code, out.getvalue().strip().splitlines()[-1]
def base(session):   # each scenario its own Manager session: its own cursor, seq from 0
    return ["watch", "--repo", "o/r", "--task", "t1", "--session", session, "--every", "0.2",
            "--hours", "0.01"]
(home / "projects" / "o-r" / "tasks" / "t1").mkdir(parents=True)   # the task log a batch goes to
# a batch on the third poll, after two empty ones; the record is gone afterwards
code, line = run(base("s9a"), [Src([[], [], [("lane2", "BLOCKED", "t1/L2/K1/y#2")]])])
assert (code, line) == (0, "WATCH 0 lane2:BLOCKED t1/L2/K1/y#2"), (code, line)
assert not list((home / "watchers").glob("*.json"))
# several sources in one poll are one batch, in source order
code, line = run(base("s9b"), [Src([[("lane1", "READY", "k1")]]), Src([[("pr7", "MERGED", "7")]])])
assert line == "WATCH 0 lane1:READY k1 · pr7:MERGED 7", line
# a dead record of the same session and task is reclaimed; the seq is the cursor's, not the record's
st = m._state(); R = m._runner()
dead = {"schema": 1, "id": "w-dead", "pid": 2 ** 22 + 7, "pid_start": 1, "pid_space": m.pid_space(),
        "session": "s9", "project": "o/r", "task": "t1", "seq": 4}
st.write_atomic(home / "watchers" / "w-dead.json", json.dumps(dead))
code, line = run(base("s9"), [Src([[("lane1", "DECISION", "k2")]])])
assert line == "WATCH 0 lane1:DECISION k2" and not (home / "watchers" / "w-dead.json").exists(), line
# a live rival of the same session and task (a process of this test that ignores stop requests,
# under its true identity): refused by name; --adopt ends it by identity and carries its seq on
import subprocess
kw = {"creationflags": 0x200 | 0x08000000} if os.name == "nt" else {"start_new_session": True}
ign = "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(300)"
sl = subprocess.Popen([sys.executable, "-I", "-c", ign], stdin=subprocess.DEVNULL, **kw)
try:
    sl_start = R.process_start(sl.pid)
    live = dict(dead, id="w-live", session="s9d", pid=sl.pid, pid_start=sl_start, seq=9)
    st.write_atomic(home / "watchers" / "w-live.json", json.dumps(live))
    code, line = run(base("s9d"), [Src([[("lane1", "READY", "k3")]])])
    assert (code, line) == (2, f"ERROR duplicate w-live pid={sl.pid} (a live watcher holds session "
                                "s9d task t1; --adopt takes it over)"), (code, line)
    assert R.process_start(sl.pid) == sl_start
    m.STOP_GRACE_S = 0.5
    code, line = run(base("s9d") + ["--adopt"], [Src([[("lane1", "READY", "k3")]])])
    assert (code, line) == (0, "WATCH 0 lane1:READY k3"), (code, line)
    assert R.process_start(sl.pid) != sl_start and not (home / "watchers" / "w-live.json").exists()
finally:
    if R.process_start(sl.pid) == sl_start:
        m._terminate_identity(sl.pid, sl_start, R)
    sl.wait()
# a reader holding the record open as the watcher exits (Windows refuses the delete meanwhile):
# the batch line still comes out and the record is removed once the reader lets go
import threading
class Holder:
    def poll(self, now):
        f = open(next((home / "watchers").glob("*.json")), "rb")
        threading.Timer(1.0, f.close).start()
        return [("lane3", "READY", "k4")]
code, line = run(base("s9e"), [Holder()])
assert (code, line) == (0, "WATCH 0 lane3:READY k4"), (code, line)
assert not list((home / "watchers").glob("*.json"))
# a failing source: a named error, exit 2, the record removed
class Bad:
    def poll(self, now): raise RuntimeError("source broke")
code, line = run(base("s9f"), [Bad()])
assert code == 2 and line == "ERROR runtimeerror: source broke", (code, line)
assert not list((home / "watchers").glob("*.json"))
# a bad event from a source: a named error too
code, line = run(base("s9g"), [Src([[("lane1", "READY", "two words")]])])
assert code == 2 and line.startswith("ERROR valueerror: bad batch token"), line
# the API: list_watchers and stop_task_watchers with an explicit home, LIPOK_HOME elsewhere
os.environ["LIPOK_HOME"] = str(home / "nowhere")
st.write_atomic(home / "watchers" / "w-api.json", json.dumps(dict(dead, id="w-api", task="t8")))
items = m.list_watchers(home)
assert [(i["id"], i["state"]) for i in items] == [("w-api", "dead")], items
assert items[0]["file"].endswith("/watchers/w-api.json"), items
res = m.stop_task_watchers("o/r", "t8", home=home)
assert [r["id"] for r in res["reclaimed"]] == ["w-api"] and not res["stopped"] and not res["failed"], res
assert m.list_watchers(home) == [] and not (home / "nowhere").exists()
print("OK")
PYEOF
t module 0 "OK" -- python -I "$T/mod.py" "$M" "$T/modhome"

# --- the cursor: durable seq, notify before exit, resume and ack, level-triggered ----------------
# tests/fixtures/watch/runner.py runs the module with a level source (a JSON file of what each
# subject reports now) and a tail source (each new line of a file reported once, its offset kept
# in the cursor); `log` sums up the task log's watch events.
RUN="$(cd "$(dirname "$0")" && pwd)/fixtures/watch/runner.py"
if command -v cygpath >/dev/null 2>&1; then RUN=$(cygpath -m "$RUN"); fi
RN=(python -I "$RUN")
"${RN[@]}" mktask "$LIPOK_HOME" o/r t1 >/dev/null
export WATCH_LEVEL="$T/level.json" WATCH_TAIL="$T/tail.txt"
lvl() { printf '%s\n' "$1" > "$WATCH_LEVEL"; }
CW=(watch --repo o/r --task t1 --every 0.2 --hours 0.0005)   # each run polls ~9 times, then ends
cw() { local s="$1"; shift; "${RN[@]}" run "$M" "${CW[@]}" --session "$s" "$@"; }
lg() { "${RN[@]}" log "$M" o/r t1 "t1.$1"; }
# forgot <session> <subject>: wait up to 20 s for the cursor to be written without that subject
forgot() { python -I -c 'import json, sys, time
end = time.time() + 20
while time.time() < end:
    try:
        if sys.argv[2] not in json.load(open(sys.argv[1], encoding="utf-8"))["notified"]:
            print("yes"); sys.exit(0)
    except (OSError, ValueError, KeyError):
        pass
    time.sleep(0.1)
print("no")' "$LIPOK_HOME/watchers/o-r.t1.$1.cursor" "$2"; }
: > "$WATCH_TAIL"
lvl '{"lane1": [["READY", "a"]]}'
t c-first 0 "WATCH 0 lane1:READY a" -- cw c1
t c-first-log 0 "N=0 A=- K=1/1" -- lg c1
t c-first-norec 0 "0" -- nrec
# not acknowledged: the same notification again, nothing appended
t c-reprint 0 "WATCH 0 lane1:READY a" -- cw c1
t c-reprint-resume 0 "WATCH 0 lane1:READY a" -- cw c1 --resume
t c-reprint-log 0 "N=0 A=- K=1/1" -- lg c1
# acknowledged and unchanged: never notified again
t c-ack 0 "WATCH END hours 0.0005" -- cw c1 --resume --ack 0
t c-ack-log 0 "N=0 A=0 K=2/2" -- lg c1
t c-unchanged 0 "WATCH END hours 0.0005" -- cw c1
# the ack again: a no-op; an old or unknown seq: a named error, nothing appended
t c-ack-again 0 "WATCH END hours 0.0005" -- cw c1 --resume --ack 0
t c-ack-unknown 2 "ERROR ack-unknown 3: nothing is pending (last acknowledged 0)" -- cw c1 --resume --ack 3
t c-ack-unknown-norec 0 "0" -- nrec
t c-ack-again-log 0 "N=0 A=0 K=2/2" -- lg c1
t c-ack-needs-resume 2 "ERROR usage: --ack needs --resume" -- cw c1 --ack 0
t c-ack-bad 2 "ERROR usage: argument --ack: a seq is a whole number from 0: -1" -- cw c1 --resume --ack=-1
# a changed state is notified (level); an event while no watcher ran is found by the re-arm
lvl '{"lane1": [["READY", "b"]]}'
t c-changed 0 "WATCH 1 lane1:READY b" -- cw c1
echo "lane2 BLOCKED k2" >> "$WATCH_TAIL"
t c-gap 0 "WATCH 2 lane2:BLOCKED k2" -- cw c1 --resume --ack 1
t c-gap-once 0 "WATCH END hours 0.0005" -- cw c1 --resume --ack 2
t c-ack-old 2 "ERROR ack-old 1: 2 is acknowledged already" -- cw c1 --resume --ack 1
t c-gap-log 0 "N=0,1,2 A=0,1,2 K=6/6" -- lg c1
# an acknowledged seq again while a newer one is pending: no-op, the pending one is printed
lvl '{"lane1": [["READY", "c"]]}'
t c-pend 0 "WATCH 3 lane1:READY c" -- cw c1
t c-pend-oldack 0 "WATCH 3 lane1:READY c" -- cw c1 --resume --ack 2
t c-pend-unknown 2 "ERROR ack-unknown 4: the pending notification is 3" -- cw c1 --resume --ack 4
# a subject no longer reported is forgotten, so it is notified when it comes back
lvl '{}'
t c-gone 0 "WATCH END hours 0.0005" -- cw c1 --resume --ack 3
lvl '{"lane1": [["READY", "c"]]}'
t c-back 0 "WATCH 4 lane1:READY c" -- cw c1
t c-back-log 0 "N=0,1,2,3,4 A=0,1,2,3 K=9/9" -- lg c1
# another session on the same task: its own cursor, its own seq
: > "$WATCH_TAIL"   # every later session reads the tail from its start: an empty one
t c-other-session 0 "WATCH 0 lane1:READY c" -- cw c2
t c-other-log 0 "N=0 A=- K=1/1" -- lg c2

# a kill at each step of a batch, then the re-arm: one record per seq in the log, the
# notification printed by the next start (and by the killed one only after it printed), the
# tail line read once
for KP in before-emit after-emit after-cursor after-print; do
  S="k-$KP"; : > "$T/tail-$KP.txt"; echo "lane3 ERROR e1" >> "$T/tail-$KP.txt"
  lvl '{"lane1": [["READY", "a"]]}'
  o=$(WATCH_TAIL="$T/tail-$KP.txt" LIPOK_WATCH_CRASH=$KP "${RN[@]}" run "$M" "${CW[@]}" --session "$S" 2>/dev/null); c=$?
  want=; [ "$KP" = after-print ] && want="WATCH 0 lane1:READY a · lane3:ERROR e1"
  if [ "$c" = 70 ] && [ "$(printf '%s' "$o" | tr -d '\r')" = "$want" ]; then ok; else no "kill-$KP" "rc=$c out=$o"; fi
  t "kill-$KP-again" 0 "WATCH 0 lane1:READY a · lane3:ERROR e1" -- env WATCH_TAIL="$T/tail-$KP.txt" "${RN[@]}" run "$M" "${CW[@]}" --session "$S"
  t "kill-$KP-rearm" 0 "WATCH END hours 0.0005" -- env WATCH_TAIL="$T/tail-$KP.txt" "${RN[@]}" run "$M" "${CW[@]}" --session "$S" --resume --ack 0
  t "kill-$KP-log" 0 "N=0 A=0 K=2/2" -- lg "$S"
done
# after a kill past the emit the tail reads again from its old offset: a new line of the same
# subject is notified alone, the old one is not delivered twice
: > "$T/tail-m2.txt"; echo "lane3 ERROR e1" >> "$T/tail-m2.txt"; lvl '{}'
t m2-kill 70 "" -- env WATCH_TAIL="$T/tail-m2.txt" LIPOK_WATCH_CRASH=after-emit "${RN[@]}" run "$M" "${CW[@]}" --session m2
t m2-again 0 "WATCH 0 lane3:ERROR e1" -- env WATCH_TAIL="$T/tail-m2.txt" "${RN[@]}" run "$M" "${CW[@]}" --session m2
echo "lane3 ERROR e2" >> "$T/tail-m2.txt"
t m2-new-only 0 "WATCH 1 lane3:ERROR e2" -- env WATCH_TAIL="$T/tail-m2.txt" "${RN[@]}" run "$M" "${CW[@]}" --session m2 --resume --ack 0
t m2-log 0 "N=0,1 A=0 K=3/3" -- lg m2
# a watcher that forgets a delivered occurrence writes the tail's offset with it: killed after
# that, the next start does not deliver the line again
: > "$T/tail-m1.txt"; echo "lane3 ERROR e1" >> "$T/tail-m1.txt"
t m1-kill 70 "" -- env WATCH_TAIL="$T/tail-m1.txt" LIPOK_WATCH_CRASH=after-emit "${RN[@]}" run "$M" "${CW[@]}" --session m1
t m1-again 0 "WATCH 0 lane3:ERROR e1" -- env WATCH_TAIL="$T/tail-m1.txt" "${RN[@]}" run "$M" "${CW[@]}" --session m1
read -r M1PID M1START < <(WATCH_TAIL="$T/tail-m1.txt" pp start "$T/m1.out" -- "${RN[@]}" run "$M" watch --repo o/r --task t1 --session m1 --resume --ack 0 --every 0.2 --hours 0.05)
t m1-forgot 0 "yes" -- forgot m1 lane3
t m1-killed 0 "ended" -- "${P[@]}" end "$M1PID" "$M1START"
t m1-not-again 0 "WATCH END hours 0.0005" -- env WATCH_TAIL="$T/tail-m1.txt" "${RN[@]}" run "$M" "${CW[@]}" --session m1
t m1-log 0 "N=0 A=0 K=2/2" -- lg m1
# a standing state that goes away is forgotten in the cursor at once: a watcher killed after
# that notifies the state when it comes back
lvl '{"lane1": [["READY", "a"]]}'
t lf-batch 0 "WATCH 0 lane1:READY a" -- env WATCH_TAIL= "${RN[@]}" run "$M" "${CW[@]}" --session lf
lvl '{}'
read -r LFPID LFSTART < <(WATCH_TAIL= pp start "$T/lf.out" -- "${RN[@]}" run "$M" watch --repo o/r --task t1 --session lf --resume --ack 0 --every 0.2 --hours 0.05)
t lf-forgot 0 "yes" -- forgot lf lane1
t lf-killed 0 "ended" -- "${P[@]}" end "$LFPID" "$LFSTART"
lvl '{"lane1": [["READY", "a"]]}'
t lf-back 0 "WATCH 1 lane1:READY a" -- env WATCH_TAIL= "${RN[@]}" run "$M" "${CW[@]}" --session lf

# a kill between the ack's record and the cursor: the record is taken in, the ack again a no-op
lvl '{"lane1": [["READY", "a"]]}'
t kack-batch 0 "WATCH 0 lane1:READY a" -- cw ka
t kack-kill 70 "" -- env LIPOK_WATCH_CRASH=after-ack-emit "${RN[@]}" run "$M" "${CW[@]}" --session ka --resume --ack 0
t kack-plain 0 "WATCH END hours 0.0005" -- cw ka
t kack-again 0 "WATCH END hours 0.0005" -- cw ka --resume --ack 0
t kack-log 0 "N=0 A=0 K=2/2" -- lg ka
t kack-norec 0 "0" -- nrec

# two re-arms of one session at once: the duplicate guard lets one through, one ack is appended
lvl '{"lane1": [["READY", "a"]]}'
t race-batch 0 "WATCH 0 lane1:READY a" -- cw rc
RA=(--every 0.5 --record-every 1 --hours 0.003)
read -r R1PID R1START < <(pp start "$T/r1.out" -- "${RN[@]}" run "$M" watch --repo o/r --task t1 --session rc --resume --ack 0 "${RA[@]}")
read -r R2PID R2START < <(pp start "$T/r2.out" -- "${RN[@]}" run "$M" watch --repo o/r --task t1 --session rc --resume --ack 0 "${RA[@]}")
t race-1-done 0 "yes" -- "${P[@]}" wait-gone "$R1PID" "$R1START" 40
t race-2-done 0 "yes" -- "${P[@]}" wait-gone "$R2PID" "$R2START" 40
RL=$(tail -qn1 "$T/r1.out" "$T/r2.out" | tr -d '\r' | sed 's/ pid=.*//; s/^ERROR duplicate .*/ERROR duplicate/' | sort | tr '\n' '|')
if [ "$RL" = "ERROR duplicate|WATCH END hours 0.003|" ]; then ok; else no race-one-through "$RL"; fi
t race-log 0 "N=0 A=0 K=2/2" -- lg rc

# a log sealed into segments: the cursor reads on across them, a kill is still taken in, and a
# lost cursor is rebuilt from the whole log (the seq goes on; lane5, notified only in the first
# batch, which lies in a sealed segment, is not notified again)
export LIPOK_STATE_SEGMENT_BYTES=1024
for i in 0 1 2 3 4 5 6 7; do
  lvl "{\"lane5\": [[\"READY\", \"z\"]], \"lane1\": [[\"READY\", \"s$i\"]]}"
  cw sg >/dev/null 2>&1; cw sg --resume --ack $i >/dev/null 2>&1
done
t seg-sealed 0 "yes" -- sh -c 'test -e "$0/projects/o-r/tasks/t1/events.0.jsonl" && test -e "$0/projects/o-r/tasks/t1/events.1.jsonl" && echo yes' "$LIPOK_HOME"
t seg-log 0 "N=0,1,2,3,4,5,6,7 A=0,1,2,3,4,5,6,7 K=16/16" -- lg sg
lvl '{"lane5": [["READY", "z"]], "lane1": [["READY", "s8"]]}'
t seg-first-in-sealed 0 "yes" -- sh -c 'grep -q "lane5:READY z" "$0/projects/o-r/tasks/t1/events.0.jsonl" && ! grep -q "lane5" "$0/projects/o-r/tasks/t1/events.jsonl" && echo yes' "$LIPOK_HOME"
t seg-kill 70 "" -- env LIPOK_WATCH_CRASH=after-emit "${RN[@]}" run "$M" "${CW[@]}" --session sg
t seg-kill-again 0 "WATCH 8 lane1:READY s8" -- cw sg
t seg-kill-rearm 0 "WATCH END hours 0.0005" -- cw sg --resume --ack 8
rm -f "$LIPOK_HOME/watchers/o-r.t1.sg.cursor"
t seg-rebuilt-unchanged 0 "WATCH END hours 0.0005" -- cw sg
lvl '{"lane5": [["READY", "z"]], "lane1": [["READY", "s9"]]}'
t seg-rebuilt-seq 0 "WATCH 9 lane1:READY s9" -- cw sg
t seg-final-log 0 "N=0,1,2,3,4,5,6,7,8,9 A=0,1,2,3,4,5,6,7,8 K=19/19" -- lg sg
unset LIPOK_STATE_SEGMENT_BYTES

# a broken cursor stops the watcher by name; a task with no folder is a named error, no seq used
printf '{not json' > "$LIPOK_HOME/watchers/o-r.t1.bk.cursor"
t cursor-broken 2 "ERROR cursor-broken */watchers/o-r.t1.bk.cursor: not a cursor of session bk task t1 (remove it to rebuild from the task log)" -- cw bk
t no-task 2 "ERROR refused: no such task: */tasks/t9" -- "${RN[@]}" run "$M" watch --repo o/r --task t9 --session nt --every 0.2 --hours 0.0005
t no-task-again 2 "ERROR refused: no such task: */tasks/t9" -- "${RN[@]}" run "$M" watch --repo o/r --task t9 --session nt --every 0.2 --hours 0.0005
unset WATCH_LEVEL WATCH_TAIL

# the module: the batch bound, the watcher's name, a seq whose record another writer appended
cat > "$T/cursor.py" <<'PYEOF'
import contextlib, importlib.util, io, json, os, pathlib, sys
sys.dont_write_bytecode = True
path, home = sys.argv[1], pathlib.Path(sys.argv[2])
os.environ["LIPOK_HOME"] = str(home)
spec = importlib.util.spec_from_file_location("lipok_watch", path)
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
st = m._state()
(home / "projects" / "o-r" / "tasks" / "t1").mkdir(parents=True)
class Src:
    def __init__(self, events): self.events = events
    def poll(self, now): return list(self.events)
def run(session, sources, *extra):
    out = io.StringIO()
    argv = ["watch", "--repo", "o/r", "--task", "t1", "--session", session, "--every", "0.2",
            "--hours", "0.0005", *extra]
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
        code = m.main(argv, sources=sources)
    return code, out.getvalue().strip().splitlines()[-1]
def log(watcher):
    recs, _ = st.read_events(st.events_path("o/r", "t1"))
    return [r for r in recs if r.get("watcher") == watcher]
# the token bounds: a 64-character name and a 256-character ref pass, one more does not
m.format_batch(0, [("s" * 64, "E" * 64, "r" * 256)])
for bad in [("s" * 65, "E", "r"), ("s", "E" * 65, "r"), ("s", "E", "r" * 257)]:
    try:
        m.format_batch(0, [bad]); raise AssertionError(bad)
    except ValueError:
        pass
assert m.parse_batch("a:B r1 · c:D r:2 · +3 more") == [("a", "B", "r1"), ("c", "D", "r:2")]
# the bound keeps the most parts that fit: the same as trying every cut, on random parts
import random
rnd = random.Random(7)
cur = m.Cursor(home, "o/r", "t1", "bnd")
def brute(seq, parts):
    probe = st.make_record("t1", "watch.notified", "bnd", "manager", seq=seq, batch="x",
                           watcher=cur.watcher, key=f"watch:{cur.watcher}:{seq}")
    room = st.MAX_LINE - 1 - (len(json.dumps(probe, ensure_ascii=True, separators=(",", ":"))) - 3)
    texts = [m._part(*p) for p in parts]
    for k in range(len(texts), 0, -1):
        b = m.SEP.join(texts[:k]) + (f"{m.SEP}+{len(texts) - k} more" if k < len(texts) else "")
        if len(b) <= st.BATCH_MAX and len(json.dumps(b, ensure_ascii=True)) <= room:
            return b, k
for trial in range(60):
    alphabet = rnd.choice(["abc", "a\u00e9\"", "\u4e2dxz"])
    parts = [(f"s{i}", "E", "".join(rnd.choice(alphabet) for _ in range(rnd.randint(1, 256))))
             for i in range(rnd.randint(1, 60))]
    seq = rnd.randint(0, 10 ** 6)
    assert cur.bound(seq, parts) == brute(seq, parts), trial
# and across the edge of the escaped budget, where the escaped "· +K more" decides the cut:
# seven parts of 256 quotes, an eighth of 1 to 256, and one more so that a tail is needed
for n in range(1, 257):
    parts = [(f"q{i}", "E", '"' * 256) for i in range(7)] + [("q7", "E", '"' * n), ("q8", "E", "x")]
    assert cur.bound(0, parts) == brute(0, parts), n
# the watcher's name: <task>.<session>, or a hash for a session id that is no file name
assert m.watcher_id("t1", "local_ab-1") == "t1.local_ab-1"
h = m.watcher_id("t1", "a:b")
assert h.startswith("t1.h") and len(h) == 28 and h == m.watcher_id("t1", "a:b") != m.watcher_id("t1", "a:c"), h
assert len(m.watcher_id("t1", "x" * 128)) == 28
code, line = run("a:b", [Src([("lane1", "READY", "k")])])
assert (code, line) == (0, "WATCH 0 lane1:READY k") and [r["key"] for r in log(h)] == [f"watch:{h}:0"], line
# a batch past one record: its first parts and "+K more"; the rest is the next batch, nothing twice
# (a standing state reported on every poll, and occurrences reported once: those wait in the carry)
for name, ref in (("ascii", "r" * 250), ("escaped", "é" * 250), ("quoted", '"' * 250),
                  ("edge", "e" * 250)):
    events = [(f"lane{i}", "READY", f"{ref}{i}") for i in range(40)]
    seen, seq = [], 0
    while True:
        extra = ("--resume", "--ack", str(seq - 1)) if seq else ()
        src = Src([] if name == "edge" and seq else events)
        src.occurrences = name == "edge"
        code, line = run(f"big-{name}", [src], *extra)
        if line.startswith("WATCH END"):
            break
        assert code == 0 and line.startswith(f"WATCH {seq} "), line
        parts = m.parse_batch(line.split(" ", 2)[2])
        k = 40 - len(seen) - len(parts)
        assert (line.endswith(f" · +{k} more") if k else "more" not in line), (k, line[-40:])
        seen += parts
        seq += 1
    assert sorted(seen) == sorted(events) and len(seen) == len(set(seen)) and seq >= 2, (name, seq, len(seen))
    recs = log(f"t1.big-{name}")
    assert [r["seq"] for r in recs if r["event"] == "watch.notified"] == list(range(seq)), name
    assert all(len(json.dumps(r, ensure_ascii=True, separators=(",", ":"))) < st.MAX_LINE for r in recs)
# another writer appends this seq's record between the start and the batch: the emit is a
# duplicate, and the line printed is the log's own record of that seq, pending until acked
class Racer:   # reports its event on its first poll only: an occurrence, kept in the carry
    occurrences = True
    def __init__(self): self.n = 0
    def poll(self, now):
        self.n += 1
        if self.n > 1:
            return []
        w = m.watcher_id("t1", "race")
        st.emit("o/r", "t1", "watch.notified", "race", "manager", seq=0, batch="lane9:FIRST x",
                watcher=w, key=f"watch:{w}:0")
        return [("lane1", "READY", "k")]
code, line = run("race", [Racer()])
assert (code, line) == (0, "WATCH 0 lane9:FIRST x"), line
assert [r["batch"] for r in log("t1.race")] == ["lane9:FIRST x"]
code, line = run("race", [Src([])])
assert line == "WATCH 0 lane9:FIRST x", line
code, line = run("race", [Src([])], "--resume", "--ack", "0")
assert line == "WATCH 1 lane1:READY k", line
# the carry and a new occurrence of a carried subject: both delivered, each once
class Once:
    occurrences = True
    def __init__(self, events): self.events = events
    def poll(self, now):
        out, self.events = self.events, []
        return out
first = [(f"lane{i}", "E", "r" * 250 + str(i)) for i in range(15)]
code, line = run("carry", [Once(first)])
shown0 = m.parse_batch(line.split(" ", 2)[2])
assert line.startswith("WATCH 0 ") and "more" in line and len(shown0) < 15, line
code, line = run("carry", [Once([("lane14", "E", "new")])], "--resume", "--ack", "0")
shown1 = m.parse_batch(line.split(" ", 2)[2])
assert sorted(shown0 + shown1) == sorted(first + [("lane14", "E", "new")]), (len(shown0), shown1)
# a standing state cut from a batch and no longer reported afterwards is not notified stale
big = [(f"lane{i}", "READY", "s" * 250 + str(i)) for i in range(15)]
code, line = run("stale", [Src(big)])
shown = m.parse_batch(line.split(" ", 2)[2])
assert "more" in line, line
code, line = run("stale", [Src(shown)], "--resume", "--ack", "0")
assert line.startswith("WATCH END"), line
# a subject's pairs split across two batches: the pairs shown first are not notified again
pairs = [("lane1", f"E{i}", "p" * 250 + str(i)) for i in range(15)]
code, a = run("split", [Src(pairs)])
code, b = run("split", [Src(pairs)], "--resume", "--ack", "0")
pa, pb = m.parse_batch(a.split(" ", 2)[2]), m.parse_batch(b.split(" ", 2)[2])
assert not set(pa) & set(pb) and sorted(pa + pb) == sorted(pairs), (len(pa), len(pb))
# a log of segments is read on from the cursor, never again from its start
os.environ["LIPOK_STATE_SEGMENT_BYTES"] = "1024"
for i in range(8):
    run("sg2", [Src([("lane1", "READY", f"v{i}")])], *(("--resume", "--ack", str(i - 1)) if i else ()))
assert len(list((home / "projects" / "o-r" / "tasks" / "t1").glob("events.*.jsonl"))) >= 2
calls, real = [], st.read_events_from
def counted(path, start=0, tail=None, starts=None):
    out = real(path, start, tail, starts)
    calls.append((start, out[2]))
    return out
st.read_events_from = counted
code, line = run("sg2", [Src([("lane1", "READY", "v7")])], "--resume", "--ack", "7")
st.read_events_from = real
del os.environ["LIPOK_STATE_SEGMENT_BYTES"]
assert line.startswith("WATCH END") and len(calls) == 1 and calls[0][0] > 0 and calls[0][1] is not None, (line, calls)
# a cursor that cannot be written after the batch's record landed: the line is printed all the
# same, and the next start, reading the record, prints it again until it is acknowledged
real_save = m.Cursor.save
def held(self):
    if self.data["pending"] is not None:
        raise PermissionError("held open")
    real_save(self)
m.Cursor.save = held
code, line = run("held", [Src([("lane1", "READY", "h")])])
m.Cursor.save = real_save
assert (code, line) == (0, "WATCH 0 lane1:READY h"), (code, line)
code, line = run("held", [Src([("lane1", "READY", "h")])])
assert (code, line) == (0, "WATCH 0 lane1:READY h"), (code, line)
assert [r["seq"] for r in log("t1.held")] == [0]
# a named source keeps its state in the cursor: restore gets what save gave, None the first time
class Named:
    name = "nm"
    def __init__(self): self.got = "unset"; self.n = 0
    def restore(self, state): self.got = state
    def save(self): return {"n": self.n}
    def poll(self, now): self.n += 1; return []
a = Named(); run("named", [a])
b = Named(); run("named", [b])
assert a.got is None and b.got == {"n": a.n} and a.n >= 2, (a.got, b.got, a.n)
print("OK")
PYEOF
t cursor-module 0 "OK" -- python -I "$T/cursor.py" "$M" "$T/curhome"

# --- the local sources: transcripts, the stall rule, live reasons, unseen lines, coalescing ------
# tests/fixtures/watch/local.py writes each scene: a lane's state.md and lane-state.md, a report,
# synthetic transcripts (transcripts/*.jsonl: normal, a usage limit, an API error, a rate limit
# that names a limit, an error quoted by later turns), a hub ledger entry and a lock run's lock
# naming a process of this test. The windows are shortened through their test-only variables.
unset WATCH_LEVEL WATCH_TAIL
LF="$(cd "$(dirname "$0")" && pwd)/fixtures/watch/local.py"
if command -v cygpath >/dev/null 2>&1; then LF=$(cygpath -m "$LF"); fi
LX=(python -I "$LF")
lx() { "${LX[@]}" "$@" | tr -d '\r'; }
# scene <name>: a fresh home and transcript root (each scene its own cursor)
scene() { SC="$T/L/$1"; H="$SC/home"; PJ="$SC/projects"; TD="$H/projects/o-r/tasks/t1"; mkdir -p "$TD" "$PJ"; }
# lw [VAR=value ...] -- <watch args>: the CLI on the scene, Manager session m
lw() { local e=(); while [ "$1" != "--" ]; do e+=("$1"); shift; done; shift
  env LIPOK_HOME="$H" LIPOK_PROJECTS_DIR="$PJ" "${e[@]}" "${W[@]}" watch --repo o/r --task t1 --session m "$@"; }
lane() { lx lane "$H" o/r t1 "$@" >/dev/null; }
lstate() { lx lanestate "$H" o/r t1 "$@" >/dev/null; }
now_ms() { python -I -c 'import time; print(int(time.time() * 1000))'; }
# within <name> <max ms> <start ms>: the elapsed time since <start> is at most <max>
within() { local d=$(( $(now_ms) - $3 )); if [ "$d" -le "$2" ]; then ok; else no "$1" "took ${d} ms, more than $2"; fi; }
STILL=(LIPOK_WATCH_ERROR_STILL_S=0)
# bw <out> [VAR=value ...] -- <watch args>: the CLI on the scene started in the background, its
# output to <out>; prints "<pid> <start>". bstop asks the scene's watchers to stop; lastline <file>.
bw() { local out="$1" kv; shift
  ( export LIPOK_HOME="$H" LIPOK_PROJECTS_DIR="$PJ"
    while [ "$1" != "--" ]; do kv="$1"; export "$kv"; shift; done; shift
    pp start "$out" -- "${W[@]}" watch --repo o/r --task t1 --session m "$@" ); }
bstop() { env LIPOK_HOME="$H" "${W[@]}" stop --repo o/r --task t1 | tr -d '\r' | tail -1; }
lastline() { tail -1 "$1" | tr -d '\r'; }
pause() { python -I -c 'import sys, time; time.sleep(float(sys.argv[1]))' "$1"; }

# session events, watch-session.sh's rules
scene limit; lane 1 worker-dir=wk1; lstate; lx transcript "$PJ/wk1" limit s1 300 >/dev/null
t local-limit 0 "WATCH 0 lane1:SESSION-LIMIT s1@*" -- lw -- --once
scene error; lane 1 worker-dir=wk1; lstate; lx transcript "$PJ/wk1" error s1 300 >/dev/null
t local-error 0 "WATCH 0 lane1:SESSION-ERROR s1@*" -- lw -- --once
scene rate; lane 1 worker-dir=wk1; lstate; lx transcript "$PJ/wk1" rate s1 300 >/dev/null
t local-rate-is-error 0 "WATCH 0 lane1:SESSION-ERROR s1@*" -- lw -- --once
scene fresh-error; lane 1 worker-dir=wk1; lstate; lx transcript "$PJ/wk1" error s1 >/dev/null
t local-error-still-2min 0 "WATCH END once" -- lw -- --once
t local-error-still-1s 0 "WATCH 0 lane1:SESSION-ERROR s1@*" -- lw LIPOK_WATCH_ERROR_STILL_S=0 -- --once
scene quoted; lane 1 worker-dir=wk1; lstate; lx transcript "$PJ/wk1" quoted s1 300 >/dev/null
t local-quoted-error 0 "WATCH END once" -- lw -- --once
scene normal; lane 1 worker-dir=wk1; lstate; lx transcript "$PJ/wk1" normal s1 300 >/dev/null
t local-normal 0 "WATCH END once" -- lw -- --once
# the error's ref is its record's end: records after it (system, summary) do not make it new
scene error-ref; lane 1 worker-dir=wk1; lstate; F=$(lx transcript "$PJ/wk1" error s1 300)
t local-error-ref-1 0 "WATCH 0 lane1:SESSION-ERROR s1@*" -- lw -- --once
lx append "$F" system; lx age "$F" 300
t local-error-ref-stable 0 "WATCH END once" -- lw -- --resume --ack 0 --once
# the newest transcript of the folder counts; an error that a later turn ended is gone
scene newest; lane 1 worker-dir=wk1; lstate; lx transcript "$PJ/wk1" error old 600 >/dev/null; lx transcript "$PJ/wk1" normal new 300 >/dev/null
t local-newest 0 "WATCH END once" -- lw -- --once
scene cleared; lane 1 worker-dir=wk1; lstate; F=$(lx transcript "$PJ/wk1" error s1 300)
t local-cleared-1 0 "WATCH 0 lane1:SESSION-ERROR s1@*" -- lw -- --once
lx append "$F" normal; lx age "$F" 300
t local-cleared-2 0 "WATCH END once" -- lw -- --resume --ack 0 --once
# a worker-dir given as a path, and as the session's working directory
scene bypath; lx transcript "$PJ/C--w-x" limit s1 300 >/dev/null; lane 1 "worker-dir=$PJ/C--w-x"; lstate
t local-dir-path 0 "WATCH 0 lane1:SESSION-LIMIT s1@*" -- lw -- --once
scene bycwd; lx transcript "$PJ/C--w-x" limit s1 300 >/dev/null; lane 1 "worker-dir=C:/w/x"; lstate
t local-dir-cwd 0 "WATCH 0 lane1:SESSION-LIMIT s1@*" -- lw -- --once

# quiet: from the later of the last write (the transcript or a subagent's) and the arming
scene quiet; lane 1 worker-dir=wk1; lstate; lx transcript "$PJ/wk1" normal s1 3000 >/dev/null
t local-quiet-armed 0 "WATCH END once" -- lw LIPOK_WATCH_QUIET_S=60 -- --once
S0=$(now_ms)
t local-quiet 0 "WATCH 0 lane1:SESSION-QUIET s1@*" -- lw LIPOK_WATCH_QUIET_S=1 -- --every 0.2 --hours 0.01
within local-quiet-latency 6000 "$S0"   # the quiet window + one poll (+ start-up)
# a restarted watcher keeps each lane's arming: it does not restart the quiet clock
scene quiet-restart; lane 1 worker-dir=wk1; lstate; lx transcript "$PJ/wk1" normal s1 3000 >/dev/null
t local-quiet-rearm-first 0 "WATCH END once" -- lw LIPOK_WATCH_QUIET_S=60 -- --once
sleep 2.5
t local-quiet-kept-arming 0 "WATCH 0 lane1:SESSION-QUIET s1@*" -- lw LIPOK_WATCH_QUIET_S=2 -- --once
# a subagent writing keeps the session from being quiet; once it stops, quiet comes
scene sub; lane 1 worker-dir=wk1; lstate; lx transcript "$PJ/wk1" normal s1 3000 >/dev/null
mkdir -p "$PJ/wk1/s1/subagents"
read -r WPID WSTART < <(pp start "$T/sub.out" -- python -I -c 'import pathlib, sys, time
p = pathlib.Path(sys.argv[1]); end = time.time() + float(sys.argv[2])
while time.time() < end:
    with open(p, "a") as f: f.write("{}\n")
    time.sleep(0.2)' "$PJ/wk1/s1/subagents/agent-a.jsonl" 4)
# (the lane works, so the watch goes on past --hours: quiet comes only after the writer stopped)
t local-sub-quiet 0 "WATCH 0 lane1:SESSION-QUIET s1@*" -- lw LIPOK_WATCH_QUIET_S=1.5 -- --every 0.2 --hours 0.0008
t local-sub-active 0 "no" -- pp alive "$WPID" "$WSTART"
t local-sub-writer-gone 0 "yes" -- pp wait-gone "$WPID" "$WSTART" 10
# a lane that waits on the user or the merge, or is done, is not quiet
for st in PLAN DECISION BLOCKED DONE; do
  scene "idle-$st"; lane 1 worker-dir=wk1 "chunk-status=$st"; lstate; lx transcript "$PJ/wk1" normal s1 3000 >/dev/null
  t "local-quiet-idle-$st" 0 "WATCH END hours 0.0004" -- lw LIPOK_WATCH_QUIET_S=0.3 -- --every 0.2 --hours 0.0004
done
# (the READY PR is open work: that watch goes on until it is stopped)
scene idle-ready; lane 1 worker-dir=wk1 pr=7 pr-status=READY; lstate; lx transcript "$PJ/wk1" normal s1 3000 >/dev/null
read -r XP XS < <(bw "$SC/w.out" LIPOK_WATCH_QUIET_S=0.3 -- --every 0.2 --hours 0.0004); pause 2
t local-quiet-idle-ready-stop 0 "STOPPED 1 reclaimed=0" -- bstop
t local-quiet-idle-ready 0 "WATCH END stopped" -- lastline "$SC/w.out"
# a chunk that is over (DONE, DROPPED) has no SESSION-* event at all: its session ended with it
scene ended-limit; lane 1 worker-dir=wk1 chunk-status=DONE; lstate; lx transcript "$PJ/wk1" limit s1 300 >/dev/null
t local-ended-done-limit 0 "WATCH END once" -- lw -- --once
scene ended-error; lane 1 worker-dir=wk1 chunk-status=DROPPED; lstate; lx transcript "$PJ/wk1" error s1 300 >/dev/null
t local-ended-dropped-error 0 "WATCH END once" -- lw -- --once
scene ended-nodir; lane 1 worker-dir=never chunk-status=DROPPED; lstate
t local-ended-dropped-nodir 0 "WATCH END once" -- lw LIPOK_WATCH_WAIT_DIR_S=0 -- --once
scene ended-gone; lane 1 worker-dir=wk1; lstate; F=$(lx transcript "$PJ/wk1" normal s1)
t local-ended-gone-1 0 "WATCH END once" -- lw -- --once
lane 1 worker-dir=wk1 chunk-status=DONE; rm -f "$F"
t local-ended-done-gone 0 "WATCH END once" -- lw -- --once
# its transcript record is dropped: the lane's next chunk is watched afresh (its quiet clock too)
scene ended-fresh; lane 1 worker-dir=wk1; lstate; lx transcript "$PJ/wk1" normal s1 3000 >/dev/null
t local-ended-fresh-arm 0 "WATCH END once" -- lw LIPOK_WATCH_QUIET_S=60 -- --once
pause 2.5; lane 1 worker-dir=wk1 chunk-status=DONE
t local-ended-fresh-done 0 "WATCH END once" -- lw LIPOK_WATCH_QUIET_S=2 -- --once
lane 1 worker-dir=wk1
t local-ended-fresh-next 0 "WATCH END once" -- lw LIPOK_WATCH_QUIET_S=2 -- --once
# --hours with open work: the clock starts again; the end comes once no lane works
scene hours-open; lane 1; lstate
read -r HP HS < <(bw "$SC/w.out" -- --every 0.2 --hours 0.0003); pause 2.5
t local-hours-open-goes-on 0 "yes" -- pp alive "$HP" "$HS"
lane 1 chunk-status=DONE
t local-hours-nothing-open 0 "yes" -- pp wait-gone "$HP" "$HS" 10
t local-hours-nothing-open-line 0 "WATCH END hours 0.0003" -- lastline "$SC/w.out"

# gone: a transcript read before that vanished (nowhere else either); one moved is followed
scene gone; lane 1 worker-dir=wk1; lstate; F=$(lx transcript "$PJ/wk1" normal s1)
t local-gone-1 0 "WATCH END once" -- lw -- --once
rm -f "$F"
t local-gone 0 "WATCH 0 lane1:SESSION-GONE s1" -- lw -- --once
scene moved; lane 1 worker-dir=wk1; lstate; F=$(lx transcript "$PJ/wk1" normal s1)
t local-moved-1 0 "WATCH END once" -- lw -- --once
mkdir -p "$PJ/other"; mv "$F" "$PJ/other/s1.jsonl"
t local-moved 0 "WATCH END once" -- lw -- --once
lx append "$PJ/other/s1.jsonl" limit; lx age "$PJ/other/s1.jsonl" 300
t local-moved-read 0 "WATCH 0 lane1:SESSION-LIMIT s1@*" -- lw -- --once
# a transcript folder that never appeared: gone only after the wait (watch-session.sh --wait-dir)
scene nodir; lane 1 worker-dir=never; lstate
t local-nodir-wait 0 "WATCH END once" -- lw -- --once
t local-nodir 0 "WATCH 0 lane1:SESSION-GONE never" -- lw LIPOK_WATCH_WAIT_DIR_S=0 -- --once
# the wait belongs to the folder: another worker-dir waits afresh
scene nodir-switch; lane 1 worker-dir=never-a; lstate
t local-nodir-switch-1 0 "WATCH END once" -- lw LIPOK_WATCH_WAIT_DIR_S=2 -- --once
python -I -c "import time; time.sleep(2.5)"
lane 1 worker-dir=never-b
t local-nodir-switch 0 "WATCH END once" -- lw LIPOK_WATCH_WAIT_DIR_S=2 -- --once
# a lane with no worker yet, or no state at all, reports nothing
scene noworker; lane 1; lstate
t local-noworker 0 "WATCH END once" -- lw -- --once
t local-nolane 0 "WATCH END once" -- lw -- --lanes 3 --once
t local-bad-window 2 "ERROR usage: LIPOK_WATCH_QUIET_S must be a number of seconds from 0, got 'x'" -- lw LIPOK_WATCH_QUIET_S=x -- --once

# read once: a large transcript is read from its last 4 MiB once, then only what it gains
scene big; lane 1 worker-dir=wk1; lstate; mkdir -p "$PJ/wk1"; lx big "$PJ/wk1/s1.jsonl" 9; lx append "$PJ/wk1/s1.jsonl" limit; lx age "$PJ/wk1/s1.jsonl" 300
cat > "$T/reads.py" <<'PYEOF'
import importlib.util, io, os, pathlib, sys, time
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("lipok_watch", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
home, projects, fixture = sys.argv[2], sys.argv[3], sys.argv[4]
os.environ["LIPOK_PROJECTS_DIR"] = projects
read = [0]
real = open
class Counted:
    def __init__(self, f): self.f = f
    def __enter__(self): return self
    def __exit__(self, *a): self.f.close()
    def seek(self, *a): return self.f.seek(*a)
    def read(self, n=-1):
        b = self.f.read(n); read[0] += len(b); return b
def counting(path, mode="r", *a, **k):
    return Counted(real(path, mode, *a, **k))
m.open = counting
src = m.LocalSource(home, "o/r", "t1")
got = src.poll(time.time())
assert [e[1] for e in got] == ["SESSION-LIMIT"], got
first = read[0]
size = os.path.getsize(pathlib.Path(projects, "wk1", "s1.jsonl"))
assert size > 9 * 2**20 and first <= 4 * 2**20, (size, first)
read[0] = 0
assert src.poll(time.time()) == got and read[0] == 0, read[0]   # unchanged: a stat, no read
p = pathlib.Path(projects, "wk1", "s1.jsonl")
add = pathlib.Path(fixture).read_bytes()
with real(p, "ab") as f: f.write(add)
t = time.time() - 300; os.utime(p, (t, t))
got2 = src.poll(time.time())
assert read[0] == len(add) and got2 == [], (read[0], len(add), got2)   # only the new bytes
state = src.save()
src2 = m.LocalSource(home, "o/r", "t1"); src2.restore(state); read[0] = 0
assert src2.poll(time.time()) == [] and read[0] == 0, read[0]   # a new process goes on from the cursor
with real(p, "ab") as f: f.write(b'{"type":"user","message":{"content":"half')   # a line being written
t = time.time() - 300; os.utime(p, (t, t))
assert src2.poll(time.time()) == [], "a cut line is not read"
print("OK")
PYEOF
NORMAL="$(dirname "$LF")/local/transcripts/normal.jsonl"
t local-read-once 0 "OK" -- python -I "$T/reads.py" "$M" "$H" "$PJ" "$NORMAL"

# the stall rule: lipok.py stall-check's words, the profile's windows
scene loop; lane 1; lstate attempt=4 "key=t1/L1/K1/x#4"
t local-loop 0 "WATCH 0 lane1:STALL-LOOP t1/L1/K1/x#4 report=*/chunks/K1/reports/x.md" -- lw -- --once
scene loop-ack; lane 1 "loop-ack=t1/L1/K1/x#4"; lstate attempt=6 "key=t1/L1/K1/x#6"
t local-loop-acked 0 "WATCH END once" -- lw -- --once
scene loop-ack2; lane 1 "loop-ack=t1/L1/K1/x#4"; lstate attempt=8 "key=t1/L1/K1/x#8"
t local-loop-past-ack 0 "WATCH 0 lane1:STALL-LOOP t1/L1/K1/x#8 report=*/chunks/K1/reports/x.md" -- lw -- --once
scene loop-planned; lane 1; lstate attempt=5 "key=t1/L1/K1/x#5" planned-attempts=3
t local-loop-planned 0 "WATCH END once" -- lw -- --once
scene loop-prof; lane 1; lstate attempt=4 "key=t1/L1/K1/x#4"; echo '{"max_attempts": 5}' > "$H/projects/o-r/project.json"
t local-loop-profile 0 "WATCH END once" -- lw -- --once
scene stall; lane 1 progress-line=ago:11000 last-line=ago:100; lstate
t local-stall-quiet 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
t local-stall-dedup 0 "WATCH END once" -- lw -- --resume --ack 0 --once
scene stall-env; lane 1 progress-line=ago:100; lstate
t local-stall-progress-env 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw LIPOK_WATCH_PROGRESS_S=50 -- --once
scene stall-prof; lane 1 progress-line=ago:11000; lstate; echo '{"progress_window_h": 4}' > "$H/projects/o-r/project.json"
t local-stall-profile 0 "WATCH END once" -- lw -- --once
scene stall-lastline; lane 1 progress-line=none last-line=ago:11000; lstate
t local-stall-lastline 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
scene stall-paused; lane 1 progress-line=ago:11000 paused=yes; lstate attempt=9
t local-stall-paused 0 "WATCH END once" -- lw -- --once
scene stall-ready; lane 1 progress-line=ago:11000 pr=7 pr-status=READY; lstate
t local-stall-ready 0 "WATCH END once" -- lw -- --once
scene stall-bad; lane 1 progress-line=yesterday; lstate
t local-stall-unreadable 0 "WATCH 0 lane1:STALL-QUIET unreadable-progress-line" -- lw -- --once

# not a stall while a live process is the reason; a dead one is no reason
read -r LPID LSTART < <(pp start "$T/live.out" -- python -I -c "import time; time.sleep(300)")
read -r DPID DSTART < <(pp start "$T/dead.out" -- python -I -c "pass")
t local-dead-proc 0 "yes" -- pp wait-gone "$DPID" "$DSTART" 10
scene lock-live; lane 1 progress-line=ago:11000; lstate; lx lock "$H" build "o/r:t1/L1/K1/x" "$LPID" "$LSTART"
t local-lock-live 0 "WATCH END once" -- lw -- --once
scene lock-dead; lane 1 progress-line=ago:11000; lstate; lx lock "$H" build "o/r:t1/L1/K1/x" "$DPID" "$DSTART"
t local-lock-dead 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
scene lock-other; lane 1 progress-line=ago:11000; lstate; lx lock "$H" build "o/r:t1/L2/K3/x" "$LPID" "$LSTART"
t local-lock-other-lane 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
scene hub-live; lane 1 progress-line=ago:11000; lstate; lx ledger "$H" h-1 "$LPID" "$LSTART" "$TD/chunks/K1/work/x/hub/build.txt"
t local-hub-live 0 "WATCH END once" -- lw -- --once
scene hub-dead; lane 1 progress-line=ago:11000; lstate; lx ledger "$H" h-1 "$DPID" "$DSTART" "$TD/chunks/K1/work/x/hub/build.txt"
t local-hub-dead 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
scene hub-other; lane 1 progress-line=ago:11000; lstate; lx ledger "$H" h-1 "$LPID" "$LSTART" "$TD/chunks/K2/work/x/hub/build.txt"
t local-hub-other-chunk 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
# a hub run still waiting for admission: its queue entry's output ties it to the lane while the
# hub keeps the entry (owner alive, or not provably dead with a heartbeat within 300 s)
scene queue-live; lane 1 progress-line=ago:11000; lstate; lx queued "$H" h-1 "$LPID" "$LSTART" "$TD/chunks/K1/work/x/hub/build.txt"
t local-hub-queued-live 0 "WATCH END once" -- lw -- --once
scene queue-dead; lane 1 progress-line=ago:11000; lstate; lx queued "$H" h-1 "$DPID" "$DSTART" "$TD/chunks/K1/work/x/hub/build.txt"
t local-hub-queued-dead 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
scene queue-other; lane 1 progress-line=ago:11000; lstate; lx queued "$H" h-1 "$LPID" "$LSTART" "$TD/chunks/K2/work/x/hub/build.txt"
t local-hub-queued-other-chunk 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
# an entry written before the field (no output) is read without error and ties nothing
scene queue-old; lane 1 progress-line=ago:11000; lstate; lx queued "$H" h-1 "$LPID" "$LSTART" -
t local-hub-queued-no-output 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
scene queue-broken; lane 1 progress-line=ago:11000; lstate; mkdir -p "$H/hub/queue"; echo '{"output": ' > "$H/hub/queue/h-1.json"
t local-hub-queued-broken 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
# an owner that cannot be proven alive or dead (another pid space): the hub's own rule, kept while
# its heartbeat is fresh, dropped once quiet for 300 s
scene queue-unknown; lane 1 progress-line=ago:11000; lstate; lx queued "$H" h-1 "$LPID" "$LSTART" "$TD/chunks/K1/work/x/hub/build.txt" "nt elsewhere"
t local-hub-queued-unknown-fresh 0 "WATCH END once" -- lw -- --once
scene queue-stale; lane 1 progress-line=ago:11000; lstate; lx queued "$H" h-1 "$LPID" "$LSTART" "$TD/chunks/K1/work/x/hub/build.txt" "nt elsewhere" 400
t local-hub-queued-unknown-stale 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
scene exec-live; lane 1 worker-dir=wk1 progress-line=ago:11000; lstate; lx transcript "$PJ/wk1" normal s1 >/dev/null; lx transcript "$PJ/wk1/s1/subagents" normal agent-a >/dev/null
t local-executor-live 0 "WATCH END once" -- lw -- --once
scene exec-old; lane 1 worker-dir=wk1 progress-line=ago:11000; lstate; lx transcript "$PJ/wk1" normal s1 >/dev/null; lx transcript "$PJ/wk1/s1/subagents" normal agent-a 3000 >/dev/null
t local-executor-old 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
# gate-run holds the worker's background task id; the run writes <work>/<slug>/gate-<pr>/gate.txt
scene gate-none; lane 1 progress-line=ago:11000; lstate; mkdir -p "$TD/chunks/K1/work/x/gate-7"; echo run > "$TD/chunks/K1/work/x/gate-7/gate.txt"
t local-gate-none 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
scene gate-live; lane 1 progress-line=ago:11000; lstate gate-run=b1x2y3z4; mkdir -p "$TD/chunks/K1/work/x/gate-7"; echo run > "$TD/chunks/K1/work/x/gate-7/gate.txt"
t local-gate-live 0 "WATCH END once" -- lw -- --once
# a gate run writing under another chunk's work folder is not this lane's
scene gate-other; lane 1 progress-line=ago:11000; lstate gate-run=b1x2y3z4; mkdir -p "$TD/chunks/K1/work/x" "$TD/chunks/K2/work/x/gate-7"; echo run > "$TD/chunks/K2/work/x/gate-7/gate.txt"
t local-gate-other-chunk 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
# its own gate.txt, written to no longer: no live reason (a scene of its own: a pending line would
# only be printed again)
gate_old() { mkdir -p "$TD/chunks/K1/work/x/gate-7"; echo run > "$TD/chunks/K1/work/x/gate-7/gate.txt"; lx age "$TD/chunks/K1/work/x/gate-7/gate.txt" 3000; }
scene gate-old; lane 1 progress-line=ago:11000; lstate gate-run=b1x2y3z4; gate_old
t local-gate-old 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
# a gate under gate_resources that prints nothing: its lock run (holder gate-run/<job>) or that
# run's ticket in the lock's queue is the live reason, while the lane-state says gate-run
scene gate-lock; lane 1 progress-line=ago:11000; lstate gate-run=b1x2y3z4; gate_old; lx lock "$H" gate "o/r:gate-run/j-1" "$LPID" "$LSTART"
t local-gate-silent-lock 0 "WATCH END once" -- lw -- --once
scene gate-lock-dead; lane 1 progress-line=ago:11000; lstate gate-run=b1x2y3z4; gate_old; lx lock "$H" gate "o/r:gate-run/j-1" "$DPID" "$DSTART"
t local-gate-silent-dead 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
scene gate-ticket; lane 1 progress-line=ago:11000; lstate gate-run=b1x2y3z4; gate_old; lx ticket "$H" gate "o/r:gate-run/j-1" "$LPID" "$LSTART"
t local-gate-silent-ticket 0 "WATCH END once" -- lw -- --once
scene gate-ticket-dead; lane 1 progress-line=ago:11000; lstate gate-run=b1x2y3z4; gate_old; lx ticket "$H" gate "o/r:gate-run/j-1" "$DPID" "$DSTART"
t local-gate-silent-ticket-dead 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
scene gate-lock-nogate; lane 1 progress-line=ago:11000; lstate; lx lock "$H" gate "o/r:gate-run/j-1" "$LPID" "$LSTART"
t local-gate-lock-no-gate-run 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
scene gate-lock-other-repo; lane 1 progress-line=ago:11000; lstate gate-run=b1x2y3z4; gate_old; lx lock "$H" gate "o/q:gate-run/j-1" "$LPID" "$LSTART"
t local-gate-lock-other-repo 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
# a lock run of the lane waiting its turn (its ticket in a lock queue) is live while its owner is
scene ticket-live; lane 1 progress-line=ago:11000; lstate; lx ticket "$H" build "o/r:t1/L1/K1/x" "$LPID" "$LSTART"
t local-ticket-live 0 "WATCH END once" -- lw -- --once
scene ticket-dead; lane 1 progress-line=ago:11000; lstate; lx ticket "$H" build "o/r:t1/L1/K1/x" "$DPID" "$DSTART"
t local-ticket-dead 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
scene ticket-other; lane 1 progress-line=ago:11000; lstate; lx ticket "$H" build "o/r:t1/L2/K3/x" "$LPID" "$LSTART"
t local-ticket-other-lane 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
# a PR watch armed (the lane-state's watch: wait-pr.sh writes nothing until it exits) holds a
# quiet lane back while the lane-state is younger than wait-pr.sh's 12 hours, not after
scene pr-watch; lane 1 progress-line=ago:11000; lstate "watch=t1 7 -"
lx age "$TD/chunks/K1/lane-state.md" 43000
t local-pr-watch-live 0 "WATCH END once" -- lw -- --once
lx age "$TD/chunks/K1/lane-state.md" 43400
t local-pr-watch-ended 0 "WATCH 0 lane1:STALL-QUIET 20*Z" -- lw -- --once
scene pr-watch-session; lane 1 worker-dir=wk1; lstate "watch=t1 7 -"; lx transcript "$PJ/wk1" normal s1 3000 >/dev/null
t local-pr-watch-session-arm 0 "WATCH END once" -- lw LIPOK_WATCH_QUIET_S=60 -- --once
pause 2.5
t local-pr-watch-session 0 "WATCH END once" -- lw LIPOK_WATCH_QUIET_S=2 -- --once
lstate
t local-pr-watch-session-ended 0 "WATCH 0 lane1:SESSION-QUIET s1@*" -- lw LIPOK_WATCH_QUIET_S=2 -- --once

# unseen lines: the worker's files show a line the Manager's state.md has not stamped
U0=(LIPOK_WATCH_UNSEEN_S=0)
scene ready; lane 1 last-line=ago:3000 progress-line=ago:3000; lstate status=REVIEWED pr=7
t local-unseen-settle 0 "WATCH END once" -- lw -- --once
t local-unseen-ready 0 "WATCH 0 lane1:UNSEEN-READY t1/L1/K1/x#1 report=*/chunks/K1/reports/x.md" -- lw "${U0[@]}" -- --once
t local-unseen-dedup 0 "WATCH END once" -- lw "${U0[@]}" -- --resume --ack 0 --once
scene ready-seen; lane 1 last-line=ago:30 progress-line=ago:30; lstate status=REVIEWED pr=7
t local-ready-stamped 0 "WATCH END once" -- lw "${U0[@]}" -- --once
# an ALIVE stamped after the change (last-line only) does not answer a READY
scene ready-alive; lane 1 last-line=ago:30 progress-line=ago:3000; lstate status=REVIEWED pr=7
t local-ready-alive 0 "WATCH 0 lane1:UNSEEN-READY t1/L1/K1/x#1 report=*/chunks/K1/reports/x.md" -- lw "${U0[@]}" -- --once
scene ready-other-pr; lane 1 progress-line=ago:3000 pr=8 pr-status=READY; lstate status=REVIEWED pr=7
t local-ready-other-pr 0 "WATCH 0 lane1:UNSEEN-READY t1/L1/K1/x#1 report=*/chunks/K1/reports/x.md" -- lw "${U0[@]}" -- --once
scene ready-verified; lane 1 progress-line=ago:3000 pr=7 pr-status=READY; lstate status=REVIEWED pr=7
t local-ready-verified 0 "WATCH END once" -- lw "${U0[@]}" -- --once
# BLOCKED raised in the report after READY (the lane-state still REVIEWED) is its own line
lx report "$TD/chunks/K1/reports/x.md" BLOCKED "t1/L1/K1/x#1"
t local-blocked-after-ready 0 "WATCH 0 lane1:UNSEEN-BLOCKED t1/L1/K1/x#1 report=*/chunks/K1/reports/x.md" -- lw "${U0[@]}" -- --once
scene decision; lane 1 last-line=ago:3000; lstate status=DECISION
t local-unseen-decision 0 "WATCH 0 lane1:UNSEEN-DECISION t1/L1/K1/x#1 report=*/chunks/K1/reports/x.md" -- lw "${U0[@]}" -- --once
scene decision-seen; lane 1 last-line=ago:3000 wait-kind=decision wait-since=ago:3000; lstate status=DECISION
t local-decision-waiting 0 "WATCH END once" -- lw "${U0[@]}" -- --once
# the Manager answers (ANSWERED closes the wait, chunk WORKING) before the report is rewritten
lane 1 last-line=ago:10 wait-kind=none wait-since=none
t local-decision-answered 0 "WATCH END once" -- lw "${U0[@]}" -- --once
# a stamped BLOCKED while a merge wait is open: the Manager's chunk-status answers it
scene blocked-merge; lane 1 chunk-status=BLOCKED wait-kind=merge wait-since=ago:3000; lstate; lx report "$TD/chunks/K1/reports/x.md" BLOCKED "t1/L1/K1/x#1"
t local-blocked-merge-wait 0 "WATCH END once" -- lw "${U0[@]}" -- --once
# chunk-status answers the line of its own name only
scene decision-chunk; lane 1 chunk-status=DECISION wait-kind=merge wait-since=ago:3000; lstate status=DECISION
t local-decision-chunk-status 0 "WATCH END once" -- lw "${U0[@]}" -- --once
scene blocked-other-status; lane 1 chunk-status=DECISION wait-kind=merge wait-since=ago:3000; lstate status=BLOCKED
t local-blocked-other-status 0 "WATCH 0 lane1:UNSEEN-BLOCKED t1/L1/K1/x#1 report=*/chunks/K1/reports/x.md" -- lw "${U0[@]}" -- --once
scene blocked-report; lane 1 last-line=ago:3000; lstate; lx report "$TD/chunks/K1/reports/x.md" BLOCKED "t1/L1/K1/x#1"
t local-unseen-blocked-report 0 "WATCH 0 lane1:UNSEEN-BLOCKED t1/L1/K1/x#1 report=*/chunks/K1/reports/x.md" -- lw "${U0[@]}" -- --once
scene report-old; lane 1 last-line=ago:3000; lstate; lx report "$TD/chunks/K1/reports/x.md" BLOCKED "t1/L1/K1/x#0"
t local-report-other-key 0 "WATCH END once" -- lw "${U0[@]}" -- --once
scene done; lane 1 progress-line=ago:3000; lstate status=MERGED; echo done > "$TD/chunks/K1/done.md"
t local-unseen-chunk-done 0 "WATCH 0 lane1:UNSEEN-CHUNK_DONE t1/L1/K1 report=*/chunks/K1/reports/x.md" -- lw "${U0[@]}" -- --once
scene done-seen; lane 1 progress-line=ago:3000 chunk-status=DONE; lstate status=MERGED; echo done > "$TD/chunks/K1/done.md"
t local-chunk-done-booked 0 "WATCH END once" -- lw "${U0[@]}" -- --once
# the settle window counts from the change, across watcher processes (the cursor keeps it)
scene unseen-late; lane 1 last-line=ago:3000; lstate status=DECISION
t local-unseen-late-1 0 "WATCH END once" -- lw LIPOK_WATCH_UNSEEN_S=1.5 -- --once
S0=$(now_ms)
t local-unseen-late 0 "WATCH 0 lane1:UNSEEN-DECISION t1/L1/K1/x#1 report=*/chunks/K1/reports/x.md" -- lw LIPOK_WATCH_UNSEEN_S=1.5 -- --every 0.2 --hours 0.01
within local-unseen-latency 6500 "$S0"   # the settle window + one poll (+ start-up)
# an error is found as soon as the transcript has been still for the window, + one poll
scene error-late; lane 1 worker-dir=wk1; lstate; lx transcript "$PJ/wk1" error s1 >/dev/null
S0=$(now_ms)
t local-error-late 0 "WATCH 0 lane1:SESSION-ERROR s1@*" -- lw LIPOK_WATCH_ERROR_STILL_S=1.5 -- --every 0.2 --hours 0.01
within local-error-latency 6500 "$S0"

# coalescing: what turns up within the window goes out in one batch; without it, two
scene co; lane 1 worker-dir=wk1; lane 2 worker-dir=wk2; lstate; lx transcript "$PJ/wk1" limit s1 300 >/dev/null; mkdir -p "$PJ/wk2"
read -r CPID CSTART < <(pp start "$T/co.out" -- python -I -c 'import shutil, sys, time, os
time.sleep(1.0); shutil.copyfile(sys.argv[1], sys.argv[2]); t = time.time() - 300; os.utime(sys.argv[2], (t, t))' "$(dirname "$LF")/local/transcripts/error.jsonl" "$PJ/wk2/s2.jsonl")
t local-coalesce 0 "WATCH 0 lane1:SESSION-LIMIT s1@* · lane2:SESSION-ERROR s2@*" -- lw LIPOK_WATCH_COALESCE_S=2.5 -- --every 0.2 --hours 0.01
scene co0; lane 1 worker-dir=wk1; lane 2 worker-dir=wk2; lstate; lx transcript "$PJ/wk1" limit s1 300 >/dev/null; mkdir -p "$PJ/wk2"
read -r CPID CSTART < <(pp start "$T/co0.out" -- python -I -c 'import shutil, sys, time, os
time.sleep(1.0); shutil.copyfile(sys.argv[1], sys.argv[2]); t = time.time() - 300; os.utime(sys.argv[2], (t, t))' "$(dirname "$LF")/local/transcripts/error.jsonl" "$PJ/wk2/s2.jsonl")
t local-no-coalesce 0 "WATCH 0 lane1:SESSION-LIMIT s1@*" -- lw LIPOK_WATCH_COALESCE_S=0 -- --every 0.2 --hours 0.01
t local-no-coalesce-next 0 "WATCH 1 lane2:SESSION-ERROR s2@*" -- lw LIPOK_WATCH_COALESCE_S=0 -- --resume --ack 0 --every 0.2 --hours 0.01
# an occurrence the first poll took (its source moved on) is in the coalesced batch
RUNF="$(dirname "$LF")/runner.py"
scene occ; python -I "$RUNF" mktask "$H" o/r t1 >/dev/null; : > "$SC/tail.txt"
read -r OPID OSTART < <(pp start "$T/occ.out" -- python -I -c 'import sys, time
time.sleep(0.8); open(sys.argv[1], "a").write("lane4 PING k1\n")' "$SC/tail.txt")
t local-coalesce-occurrence 0 "WATCH 0 lane4:PING k1" -- env LIPOK_HOME="$H" WATCH_TAIL="$SC/tail.txt" LIPOK_WATCH_COALESCE_S=1 python -I "$RUNF" run "$M" watch --repo o/r --task t1 --session m --every 0.2 --hours 0.002
# a stop or the deadline during the wait keeps what the first poll took: the next start notifies it
scene occ-end; python -I "$RUNF" mktask "$H" o/r t1 >/dev/null; echo "lane4 PING k2" > "$SC/tail.txt"
t local-coalesce-deadline 0 "WATCH END hours 0.0008" -- env LIPOK_HOME="$H" WATCH_TAIL="$SC/tail.txt" LIPOK_WATCH_COALESCE_S=5 python -I "$RUNF" run "$M" watch --repo o/r --task t1 --session m --every 0.2 --hours 0.0008
t local-coalesce-kept 0 "WATCH 0 lane4:PING k2" -- env LIPOK_HOME="$H" WATCH_TAIL="$SC/tail.txt" LIPOK_WATCH_COALESCE_S=0 python -I "$RUNF" run "$M" watch --repo o/r --task t1 --session m --once
# several lanes, several events: one line, lanes in order; the module's own docs name them
scene many; lane 1 worker-dir=wk1; lane 2 progress-line=ago:11000; lx transcript "$PJ/wk1" error s1 300 >/dev/null; lstate attempt=4 "key=t1/L1/K1/x#4"
t local-many 0 "WATCH 0 lane1:STALL-LOOP t1/L1/K1/x#4 report=*/chunks/K1/reports/x.md · lane1:SESSION-ERROR s1@* · lane2:STALL-QUIET 20*Z" -- lw -- --once
t local-docs 0 "OK" -- python -I -c 'import sys
s = open(sys.argv[1], encoding="utf-8").read()
for w in ("SESSION-LIMIT", "SESSION-ERROR", "SESSION-QUIET", "SESSION-GONE", "STALL-LOOP", "STALL-QUIET",
          "UNSEEN-READY", "UNSEEN-DECISION", "UNSEEN-BLOCKED", "UNSEEN-CHUNK_DONE", "LIPOK_WATCH_QUIET_S",
          "LIPOK_WATCH_COALESCE_S", "LIPOK_WATCH_UNSEEN_S", "LIPOK_WATCH_ERROR_STILL_S", "LIPOK_WATCH_WAIT_DIR_S"):
    assert s.split("\"\"\"")[1].count(w), w
print("OK")' "$M"

# --- the GitHub source: every lane's PR in one gh call per read, cache, backoff, wait-pr.sh's events
# tests/fixtures/watch/github.py drives the source on a simulated clock (the real windows: one call
# per read, the cache, fast and slow intervals, backoff, the rate limit, each event's rule);
# below, the command line with the fake gh: the call count, the latency, de-dup across re-arms.
GH="$(dirname "$LF")/github.py"
t gh-rules 0 "OK *" -- python -I "$GH" "$M" "$T/gh-rules" "$FG"
# gcase <json>: the fake's answer for this scene; gcalls: its calls so far, one line each
gcase() { printf '%s' "$1" > "$SC/case.json"; }
gcalls() { if [ -f "$SC/calls.log" ]; then tr -d '\r' < "$SC/calls.log"; fi; }
gw() { lw FAKE_GH_CASE="$SC/case.json" FAKE_GH_LOG="$SC/calls.log" "$@"; }
BAD='[["test (a)","COMPLETED","FAILURE"]]'
RUNC='[["test (a)","IN_PROGRESS",null]]'
# three lanes, three PRs (one READY and red): one call for all, the batch names the READY one only
scene gh-one; lane 1 pr=7 pr-status=READY; lane 2 pr=8; lane 3; lstate; lstate lane=3 pr=9
gcase "{\"prs\": {\"7\": {\"checks\": $BAD}, \"8\": {\"checks\": $BAD}}}"
t gh-cli-one-call 0 "WATCH 0 pr7:CI-FAIL a1a1a1a1a" -- gw -- --once
t gh-cli-one-call-count 0 "call 7,8,9" -- gcalls
t gh-cli-one-call-lines 0 "1" -- sh -c 'tr -d "\r" < "$0" | wc -l | tr -d " "' "$SC/calls.log"
# notified once across re-arms; a new head failing is news
t gh-cli-dedup 0 "WATCH END once" -- gw -- --resume --ack 0 --once
gcase "{\"prs\": {\"7\": {\"head\": \"$(printf 'b2%.0s' $(seq 20))\", \"checks\": $BAD}}}"
t gh-cli-new-head 0 "WATCH 1 pr7:CI-FAIL b2b2b2b2b" -- gw -- --resume --ack 0 --once
# no PR in any lane: no call
scene gh-none; lane 1; lstate
t gh-cli-no-pr 0 "WATCH END once" -- gw -- --once
t gh-cli-no-pr-no-call 0 "" -- gcalls
# the cache: polls every 0.2 s for about 2 s make one call while the interval is long...
# (a READY PR is open work: each watch goes on past --hours until it is stopped)
scene gh-cache; lane 1 pr=7 pr-status=READY; lstate; gcase '{}'; GE=(FAKE_GH_CASE="$SC/case.json" FAKE_GH_LOG="$SC/calls.log")
read -r XP XS < <(bw "$SC/w.out" "${GE[@]}" LIPOK_WATCH_GH_FAST_S=100 -- --every 0.2 --hours 0.0006); pause 2.2
t gh-cli-cache-stop 0 "STOPPED 1 reclaimed=0" -- bstop
t gh-cli-cache 0 "WATCH END stopped" -- lastline "$SC/w.out"
t gh-cli-cache-calls 0 "1" -- sh -c 'tr -d "\r" < "$0" | wc -l | tr -d " "' "$SC/calls.log"
# ...and one per interval when it is short, never one per poll: in 2.1 s of a clock of its own
# (clocked.py) polls every 0.2 s with an interval of 0.5 s call at 0, 0.6, 1.2 and 1.8 s; the record
# of the 2nd second holds 10 polls
scene gh-fast; lane 1 pr=7 pr-status=READY; lstate; gcase '{}'
env LIPOK_HOME="$H" LIPOK_PROJECTS_DIR="$PJ" FAKE_GH_CASE="$SC/case.json" FAKE_GH_LOG="$SC/calls.log" LIPOK_WATCH_GH_FAST_S=0.5 LIPOK_WATCH_SAMPLE=0 \
  "${CK[@]}" 2.1 watch --repo o/r --task t1 --session m --every 0.2 --hours 0.0004 --record-every 1 > "$SC/w.out" 2>&1
t gh-cli-fast 0 "WATCH END stopped" -- head -1 "$SC/w.out"
t gh-cli-fast-polls 0 "polls=10 writes=4" -- lastline "$SC/w.out"
t gh-cli-fast-calls 0 "4" -- sh -c 'tr -d "\r" < "$0" | wc -l | tr -d " "' "$SC/calls.log"
# a merge of a READY PR, seen within the fast interval + one poll (+ start-up)
scene gh-merge; lane 1 pr=7 pr-status=READY; lstate; gcase "{\"prs\": {\"7\": {\"checks\": $RUNC}}}"   # CI running: no event before the merge
read -r GPID GSTART < <(pp start "$T/gh-merge.out" -- python -I -c 'import sys, time, json
time.sleep(1.0); open(sys.argv[1], "w").write(json.dumps({"prs": {"7": {"state": "MERGED", "merge": "c3" * 20}}}))' "$SC/case.json")
S0=$(now_ms)
t gh-cli-merge 0 "WATCH 0 pr7:MERGED c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3" -- gw LIPOK_WATCH_GH_FAST_S=0.5 LIPOK_WATCH_GH_SETTLE_S=0 LIPOK_WATCH_GH_SLOW_S=100 LIPOK_WATCH_COALESCE_S=0 -- --every 0.2 --hours 0.01
within gh-cli-merge-latency 5000 "$S0"
# the same merge, booked by the Manager: no wake and no call
scene gh-booked; lane 1 booked=7; lstate pr=7 status=MERGED booked=7
gcase '{"prs": {"7": {"state": "MERGED", "merge": "c3c3c3c3"}}}'
t gh-cli-booked 0 "WATCH END once" -- gw LIPOK_WATCH_GH_SETTLE_S=0 -- --once
t gh-cli-booked-no-call 0 "" -- gcalls
# a repository that does not exist, and 10 failed reads in a row: a standing event, not the end
scene gh-norepo; lane 1 pr=7; lstate; gcase '{"mode": "norepo"}'
t gh-cli-norepo 0 "WATCH 0 github:ERROR repository-not-found" -- gw -- --once
scene gh-fatal; lane 1 pr=7; lstate; gcase '{"mode": "fail"}'
t gh-cli-fatal 0 "WATCH 0 github:ERROR reads-failing" -- gw LIPOK_WATCH_GH_SLOW_S=0.01 LIPOK_WATCH_GH_BACKOFF_MAX_S=0.01 LIPOK_WATCH_COALESCE_S=0 -- --every 0.1 --hours 0.01
t gh-cli-fatal-count 0 "10" -- sh -c 'tr -d "\r" < "$0" | wc -l | tr -d " "' "$SC/calls.log"
# GitHub failing does not stop the local sources
scene gh-local; lane 1 worker-dir=wk1 pr=7; lstate; lx transcript "$PJ/wk1" error s1 300 >/dev/null; gcase '{"mode": "fail"}'
t gh-cli-local-goes-on 0 "WATCH 0 lane1:SESSION-ERROR s1@*" -- gw -- --once
# --hours while a lane names a PR not booked (open work, though the lane is idle): the watch goes
# on; once the Manager books it, nothing is open and the watch ends
scene gh-hours; lane 1 chunk-status=DECISION pr=7; lstate; gcase '{}'; GE=(FAKE_GH_CASE="$SC/case.json" FAKE_GH_LOG="$SC/calls.log")
read -r HP HS < <(bw "$SC/w.out" "${GE[@]}" -- --every 0.2 --hours 0.0003); pause 2.5
t gh-hours-pr-goes-on 0 "yes" -- pp alive "$HP" "$HS"
lane 1 chunk-status=DECISION pr=7 booked=7
t gh-hours-booked 0 "yes" -- pp wait-gone "$HP" "$HS" 10
t gh-hours-booked-line 0 "WATCH END hours 0.0003" -- lastline "$SC/w.out"
t gh-docs 0 "OK" -- python -I -c 'import sys
s = open(sys.argv[1], encoding="utf-8").read().split("\"\"\"")[1]
for w in ("MERGED", "CLOSED", "NOT-FOUND", "CI-FAIL", "CI-GREEN", "CI-MISSING", "LIPOK_WATCH_GH_FAST_S",
          "LIPOK_WATCH_GH_SLOW_S", "LIPOK_WATCH_GH_BACKOFF_MAX_S", "LIPOK_WATCH_GH_SETTLE_S",
          "LIPOK_WATCH_GH_MISSING_S", "gh api graphql", "booked", "github:ERROR",
          "no-gh", "auth", "repository-not-found", "reads-failing", "profile-unreadable"):
    assert w in s, w
print("OK")' "$M"

# --- each notification once, on time, with its report --------------------------------------------
# the report token: written after the ref, read with or without it (the old three-token part too),
# the path with a ref's escaping, and no part of what is compared
cat > "$T/report.py" <<'PYEOF'
import contextlib, importlib.util, io, os, pathlib, sys
sys.dont_write_bytecode = True
path, home = sys.argv[1], pathlib.Path(sys.argv[2])
os.environ["LIPOK_HOME"] = str(home)
spec = importlib.util.spec_from_file_location("lipok_watch", path)
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
rp = m.report_token("C:/Users/A B/t1/re ports/x\u00b7y.md")
assert rp == "C:/Users/A-B/t1/re-ports/x-y.md", rp
assert m.report_token("none") is None and m.report_token(None) is None and m.report_token("") is None
assert m.report_token("r" * 256) == "r" * 256 and m.report_token("r" * 257) is None
line = m.format_batch(4, [("lane1", "STALL-LOOP", "t1/L1/K1/x#4", rp), ("pr7", "MERGED", "-"),
                          ("pr8", "CLOSED", "8", None)])
assert line == f"WATCH 4 lane1:STALL-LOOP t1/L1/K1/x#4 report={rp} · pr7:MERGED - · pr8:CLOSED 8", line
batch = line.split(" ", 2)[2]
assert m.parse_batch(batch) == [("lane1", "STALL-LOOP", "t1/L1/K1/x#4"), ("pr7", "MERGED", "-"),
                                 ("pr8", "CLOSED", "8")], m.parse_batch(batch)
assert m.parse_batch(batch + " · +2 more", reports=True) == [
    ("lane1", "STALL-LOOP", "t1/L1/K1/x#4", rp), ("pr7", "MERGED", "-", None),
    ("pr8", "CLOSED", "8", None)], m.parse_batch(batch, reports=True)
# the three-token form written before the token still parses
assert m.parse_batch("a:B r1 · c:D r:2", reports=True) == [("a", "B", "r1", None), ("c", "D", "r:2", None)]
for bad in [("lane1", "E", "k", "a b"), ("lane1", "E", "k", "a\u00b7b"), ("lane1", "E", "k", "r" * 257),
            ("lane1", "E", "k", ""), ("lane1", "E"), ("lane1", "E", "k", "r", "x")]:
    try:
        m.format_batch(0, [bad]); raise AssertionError(bad)
    except (ValueError, TypeError):
        pass
# a pair notified with one report is not news with another; a new pair carries its report
cur = m.Cursor(home, "o/r", "t1", "rep")
cur.data = cur._fresh()
cur._mark(batch)
new, kept = cur.changes([("lane1", "STALL-LOOP", "t1/L1/K1/x#4", "C:/other.md"), ("pr7", "MERGED", "-"),
                         ("pr9", "CLOSED", "9", "C:/r9.md")])
assert new == [("pr9", "CLOSED", "9", "C:/r9.md")], new
assert kept == {"lane1": [["STALL-LOOP", "t1/L1/K1/x#4"]], "pr7": [["MERGED", "-"]]}, kept
# end to end: the line carries the token; a re-arm with another report for the same pair is quiet
class Src:
    def __init__(self, polls): self.polls = list(polls)
    def poll(self, now): return self.polls.pop(0) if self.polls else []
def run(argv, sources):
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
        code = m.main(argv, sources=sources)
    return code, out.getvalue().strip().splitlines()[-1]
(home / "projects" / "o-r" / "tasks" / "t1").mkdir(parents=True)
arm = ["watch", "--repo", "o/r", "--task", "t1", "--session", "rp", "--once"]
code, line = run(arm, [Src([[("lane1", "UNSEEN-BLOCKED", "t1/L1/K1/x#1", "C:/a.md")]])])
assert (code, line) == (0, "WATCH 0 lane1:UNSEEN-BLOCKED t1/L1/K1/x#1 report=C:/a.md"), line
code, line = run(arm + ["--resume", "--ack", "0"], [Src([[("lane1", "UNSEEN-BLOCKED", "t1/L1/K1/x#1", "C:/b.md")]])])
assert (code, line) == (0, "WATCH END once"), line
print("OK")
PYEOF
t report-token 0 "OK" -- python -I "$T/report.py" "$M" "$T/report-home"
# STALL-LOOP and UNSEEN-* carry the lane-state's report, a path with a space or "·" escaped
RPT='report=*/chunks/K1/reports/x.md'
scene report-escaped; lane 1; lstate attempt=4 "key=t1/L1/K1/x#4"
python -I -c 'import sys, pathlib; p = pathlib.Path(sys.argv[1]); t = p.read_text(encoding="utf-8")
p.write_text(t.replace("reports/x.md", "re ports/x\u00b7y.md"), encoding="utf-8")' "$TD/chunks/K1/lane-state.md"
t report-escaped 0 "WATCH 0 lane1:STALL-LOOP t1/L1/K1/x#4 report=*/chunks/K1/re-ports/x-y.md" -- lw -- --once
# a pr<N> event carries the report of the lane-state naming that PR
scene gh-report; lane 1 pr=7; lstate pr=7; gcase '{"prs": {"7": {"state": "CLOSED"}}}'
t gh-report 0 "WATCH 0 pr7:CLOSED 7 $RPT" -- gw -- --once
# a merge said without its sha is the same merge when the sha appears: no second wake
scene gh-nosha; lane 1 pr=7; lstate; gcase '{"prs": {"7": {"state": "MERGED", "merged_ago": 120}}}'
t gh-merge-nosha 0 "WATCH 0 pr7:MERGED -" -- gw -- --once
gcase '{"prs": {"7": {"state": "MERGED", "merge": "c3c3c3c3", "merged_ago": 120}}}'
t gh-merge-sha-later 0 "WATCH END once" -- gw -- --resume --ack 0 --once
# a github:ERROR that flaps (error, good read, error) is notified once; another reason is news
scene gh-flap; lane 1 pr=7; lstate; gcase '{"mode": "auth"}'
GF=(LIPOK_WATCH_GH_SLOW_S=0.01 LIPOK_WATCH_GH_BACKOFF_MAX_S=0.01)
t gh-flap-error 0 "WATCH 0 github:ERROR auth" -- gw "${GF[@]}" -- --once
gcase '{}'
t gh-flap-good 0 "WATCH END once" -- gw "${GF[@]}" -- --resume --ack 0 --once
gcase '{"mode": "auth"}'
t gh-flap-once 0 "WATCH END once" -- gw "${GF[@]}" -- --resume --once
gcase '{"mode": "norepo"}'
t gh-flap-other-reason 0 "WATCH 1 github:ERROR repository-not-found" -- gw "${GF[@]}" -- --resume --once
t gh-flap-calls 0 "4" -- sh -c 'tr -d "\r" < "$0" | wc -l | tr -d " "' "$SC/calls.log"
# a DECISION or BLOCKED raised after READY is told on the first poll that sees it (the settle
# window at its default); before READY, or with another PR READY, the window still holds
scene blocked-ready-now; lane 1 progress-line=ago:3000 pr=7 pr-status=READY; lstate status=REVIEWED pr=7; lx report "$TD/chunks/K1/reports/x.md" BLOCKED "t1/L1/K1/x#1"
t local-blocked-after-ready-now 0 "WATCH 0 lane1:UNSEEN-BLOCKED t1/L1/K1/x#1 $RPT" -- lw -- --once
scene decision-ready-now; lane 1 progress-line=ago:3000 pr=7 pr-status=READY; lstate status=REVIEWED pr=7; lx report "$TD/chunks/K1/reports/x.md" DECISION "t1/L1/K1/x#1"
t local-decision-after-ready-now 0 "WATCH 0 lane1:UNSEEN-DECISION t1/L1/K1/x#1 $RPT" -- lw -- --once
scene decision-before-ready; lane 1 last-line=ago:3000 pr=7; lstate status=REVIEWED pr=7; lx report "$TD/chunks/K1/reports/x.md" DECISION "t1/L1/K1/x#1"
t local-decision-before-ready-waits 0 "WATCH END once" -- lw -- --once
scene decision-other-ready; lane 1 last-line=ago:3000 pr=8 pr-status=READY; lstate status=DECISION pr=7
t local-decision-other-pr-waits 0 "WATCH END once" -- lw -- --once

# --- arm: the one idempotent command; a closed task ends its watcher on its next poll ------------
# A second arm while a live watcher of the task runs (any session) starts nothing, touches no
# cursor and names the running one, exit 0; of two arms at once one starts. A watcher whose
# task.json says closed ends by itself, its record removed.
TD20="$LIPOK_HOME/projects/o-r/tasks/t20"; mkdir -p "$TD20"
printf '{"id": "t20", "repo": "o/r", "status": "active"}\n' > "$TD20/task.json"
t arm-once 0 "WATCH END once" -- "${W[@]}" arm --repo o/r --task t20 --session m1 --once
t arm-once-norec 0 "0" -- nrec
read -r XPID XSTART < <(pp start "$T/x.out" -- "${W[@]}" arm --repo o/r --task t20 --session m1 "${WOPT[@]}")
XID=$(pp wait-rec "$LIPOK_HOME" "$XPID" 20)
t arm-running 0 "WATCH RUNNING $XID pid=$XPID session=m1" -- "${W[@]}" arm --repo o/r --task t20 --session m1 --once
# another session, with an ack its cursor would refuse (ERROR ack-unknown): still only named
t arm-running-other 0 "WATCH RUNNING $XID pid=$XPID session=m1" -- "${W[@]}" arm --repo o/r --task t20 --session m2 --resume --ack 5 --once
t arm-running-alive 0 "yes" -- "${P[@]}" alive "$XPID" "$XSTART"
t arm-running-count 0 "1" -- nrec
t arm-running-nocursor 0 "no" -- sh -c 'test -e "$0" && echo yes || echo no' "$LIPOK_HOME/watchers/o-r.t20.m2.cursor"
t arm-other-task 0 "WATCH END once" -- "${W[@]}" arm --repo o/r --task t21 --session m1 --once
# the task closes: the running watcher ends by itself on its next poll, its record removed
printf '{"id": "t20", "repo": "o/r", "status": "closed"}\n' > "$TD20/task.json"
t closed-gone 0 "yes" -- "${P[@]}" wait-gone "$XPID" "$XSTART" 15
t closed-said 0 "WATCH END closed" -- tail -1 "$T/x.out"
t closed-norec 0 "yes" -- "${P[@]}" wait-norec "$LIPOK_HOME" "$XID" 5
t closed-at-start 0 "WATCH END closed" -- "${W[@]}" arm --repo o/r --task t20 --session m1 --once
t closed-watch-too 0 "WATCH END closed" -- "${W[@]}" watch --repo o/r --task t20 --session m1 --once
t closed-at-start-norec 0 "0" -- nrec
# two arms at once: the registry lock lets one start, the other names it
read -r Y1PID Y1START < <(pp start "$T/y1.out" -- "${W[@]}" arm --repo o/r --task t22 --session m1 "${WOPT[@]}")
read -r Y2PID Y2START < <(pp start "$T/y2.out" -- "${W[@]}" arm --repo o/r --task t22 --session m1 "${WOPT[@]}")
"${P[@]}" wait-gone "$Y1PID" "$Y1START" 4 >/dev/null; "${P[@]}" wait-gone "$Y2PID" "$Y2START" 4 >/dev/null
YL=$(cat "$T/y1.out" "$T/y2.out" | tr -d '\r' | sed 's/^WATCH RUNNING .*/RUNNING/' | tr '\n' '|')   # the one started prints nothing yet
YA=$(for p in "$Y1PID $Y1START" "$Y2PID $Y2START"; do "${P[@]}" alive $p | tr -d '\r'; done | sort | tr '\n' '|')
if [ "$YL" = "RUNNING|" ] && [ "$YA" = "no|yes|" ] && [ "$(nrec)" = 1 ]; then ok; else no arm-race "lines=$YL alive=$YA recs=$(nrec)"; fi
# --adopt: another session's arm stops the running one by identity and starts in its place
t arm-adopt 0 "WATCH END once" -- sh -c '"$@" 2> "$0"' "$T/adopt.err" "${W[@]}" arm --repo o/r --task t22 --session m2 --adopt --once
t arm-adopt-gone1 0 "no" -- "${P[@]}" alive "$Y1PID" "$Y1START"
t arm-adopt-gone2 0 "no" -- "${P[@]}" alive "$Y2PID" "$Y2START"
t arm-adopt-note 0 "1" -- grep -c "^WATCH adopted " "$T/adopt.err"
t arm-adopt-norec 0 "0" -- nrec
# a record whose pid now runs with another start time: reclaimed, that process never signalled
read -r ZPID ZSTART < <(pp start "$T/z.out" -- "${SLEEP[@]}")
"${P[@]}" mkrec "$LIPOK_HOME" w-arm-reused "$ZPID" "$((ZSTART+1))" m9 o/r t23 >/dev/null
t arm-reused 0 "WATCH END once" -- sh -c '"$@" 2> "$0"' "$T/reused.err" "${W[@]}" arm --repo o/r --task t23 --session m1 --once
t arm-reused-note 0 "WATCH reclaimed w-arm-reused pid=$ZPID (not running)" -- tail -1 "$T/reused.err"
t arm-reused-alive 0 "yes" -- "${P[@]}" alive "$ZPID" "$ZSTART"
t arm-reused-end 0 "ended" -- "${P[@]}" end "$ZPID" "$ZSTART"


# --- the usage guard: no wake while the Manager's account is suspended, one after it ---------------
# tests/fixtures/watch/usage.py: each scene on a clock of its own, with the states the real
# lipok_usage.py writes; it can be run alone, one scene or all. Then the command line on the real clock.
UG="$(dirname "$FG")/usage.py"
UN=$(python -I "$UG" names | tr -d '\r')
t usage-scenes 0 "21" -- sh -c 'echo $#' _ $UN
for s in $UN; do t "usage-$s" 0 "OK *" -- python -I "$UG" run "$M" "$T/U" "$s"; done
G=(python -I "$T/a b/lipok.py" usage-guard)
scene usage-cli; lane 1 worker-dir=wk1; lstate; lx transcript "$PJ/wk1" error s1 300 >/dev/null
t usage-cli-set 0 "*" -- env LIPOK_HOME="$H" "${G[@]}" set --5h 90
python -I -c 'import json, time
at = lambda s: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + s))
print(json.dumps({"provider": "claude", "source": "test", "measured_at": at(0), "session": "m",
                  "raw": {"rateLimits": [{"kind": "five_hour", "percentUsed": 95, "resetsAt": at(3600)}]}}))' > "$SC/reading.json"
t usage-cli-limit 0 '*"suspension": {*' -- sh -c '"$@" < "$0"' "$SC/reading.json" env LIPOK_HOME="$H" "${G[@]}" publish
t usage-cli-held 0 "WATCH END once" -- lw -- --once
t usage-cli-kept 0 '{"held": {"account": "default", "provider": "claude"}}' -- jget "$H/watchers/o-r.t1.m.cursor" usage
t usage-cli-off 0 "*" -- env LIPOK_HOME="$H" "${G[@]}" disable
t usage-cli-told 0 "WATCH 0 lane1:SESSION-ERROR s1@*" -- lw -- --once
t usage-docs 0 "OK" -- python -I -c 'import sys
s = open(sys.argv[1], encoding="utf-8").read().split("\"\"\"")[1]
for w in ("USAGE-RESUME", "USAGE_WAIT_S", "USAGE_RETRY_S", "ended_at", "lane_paused", "after-intent", "after-take", "after-taken"):
    assert w in s, w
print("OK")' "$M"

# --- machine samples: one per period per machine, counted in the record, never raised ------------
# A running watch calls lipok_hub.sample_once on its own clock (LIPOK_WATCH_SAMPLE_S, test-only,
# shortens the 300 s period); --once and LIPOK_WATCH_SAMPLE=0 take none; a held sampler lock is
# `locked`, a fresh sample `rate`, a raising or missing hub `error`, and the watch goes on.
cat > "$T/samp.py" <<'PYEOF'
import contextlib, importlib.util, io, json, os, pathlib, sys, time
sys.dont_write_bytecode = True
path, home = sys.argv[1], pathlib.Path(sys.argv[2])
os.environ["LIPOK_HOME"] = str(home)
os.environ.pop("LIPOK_WATCH_SAMPLE", None); os.environ.pop("LIPOK_WATCH_SAMPLE_S", None)
spec = importlib.util.spec_from_file_location("lipok_watch", path)
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
hub = m._load("lipok_hub")   # the real one, from the module's folder
(home / "projects" / "o-r" / "tasks" / "t1").mkdir(parents=True)
recs = []
keep_remove = m._Watch.remove
def remove(self):   # the record as the watch ends (the file itself is removed)
    recs.append(json.loads(json.dumps(self.rec)))
    keep_remove(self)
m._Watch.remove = remove
class Src:
    def __init__(self, polls=()): self.polls, self.n = list(polls), 0
    def poll(self, now):
        self.n += 1
        return self.polls.pop(0) if self.polls else []
def run(session, extra=(), sources=None, env=None):
    old = {k: os.environ.get(k) for k in (env or {})}
    os.environ.update(env or {})
    out = io.StringIO()
    try:
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            code = m.main(["watch", "--repo", "o/r", "--task", "t1", "--session", session,
                           "--every", "0.1", "--hours", "0.0006"] + list(extra), sources=sources or [Src()])
    finally:
        for k, v in old.items():
            os.environ.pop(k) if v is None else os.environ.__setitem__(k, v)
    return code, out.getvalue().strip().splitlines()[-1], (recs[-1]["sampling"] if recs else None)
def samples():
    return sum(len(f.read_text(encoding="utf-8").splitlines()) for f in (home / "hub" / "samples").glob("*.jsonl")) \
        if (home / "hub" / "samples").is_dir() else 0
FAST = {"LIPOK_WATCH_SAMPLE_S": "0.4"}
# real hub, no rival: the first sample after the first poll, then one per period; the counters
# and the last outcome are in the record
code, line, sp = run("p1", env=FAST)
n = samples()
assert (code, line) == (0, "WATCH END hours 0.0006"), (code, line)
assert sp["on"] is True and sp["every_s"] == 0.4 and 2 <= sp["written"] == n, (sp, n)
assert sp["error"] == 0 and sp["last"] in ("written", "rate") and isinstance(sp["last_ms"], int), sp
assert sp["last_at"] and sp["last_error"] is None, sp
# a sample younger than the floor: `rate`, nothing written
hub.sample_once(home, min_interval_s=0)
n = samples()
code, line, sp = run("p2", env={"LIPOK_WATCH_SAMPLE_S": "300"})
assert code == 0 and sp["rate"] == 1 and sp["written"] == 0 and sp["last"] == "rate" and samples() == n, sp
# another sampler holds the machine-wide lock (this process, alive): `locked`, nothing written
lock = home / "hub" / hub.SAMPLER_LOCK
token, skip = hub._sampler_lock(lock, time.time())
assert token is not None, skip
try:
    code, line, sp = run("p3", env=FAST)
finally:
    hub._sampler_unlock(lock, token)
assert code == 0 and sp["locked"] >= 2 and sp["written"] == 0 and sp["last"] == "locked", sp
assert samples() == n, samples()
# sample_once raises, then returns an error: counted, never raised; the watch goes on polling
real = hub.sample_once
calls = []
def boom(h, **kw):
    calls.append(kw)
    raise RuntimeError("sampler broke")
hub.sample_once = boom
src = Src()
code, line, sp = run("p4", sources=[src], env=FAST)
assert (code, line) == (0, "WATCH END hours 0.0006"), (code, line)
assert sp["error"] == len(calls) >= 2 and sp["last"] == "error", sp
assert sp["last_error"] == "RuntimeError: sampler broke" and src.n >= 10, (sp, src.n)
assert calls[0] == {"min_interval_s": 0.4 * 29 / 30, "categories": True}, calls[0]
hub.sample_once = lambda h, **kw: {"written": False, "skip": "error", "error": "cannot write x: full"}
src = Src()
code, line, sp = run("p5", sources=[src], env=FAST)
assert code == 0 and sp["error"] >= 2 and sp["last_error"] == "cannot write x: full" and src.n >= 10, (sp, src.n)
# the 300 s period and its 290 s floor by default
del calls[:]
hub.sample_once = lambda h, **kw: calls.append(kw) or {"written": False, "skip": "rate"}
code, line, sp = run("p6")
assert sp["every_s"] == 300.0 and len(calls) == 1 and calls[0]["min_interval_s"] == 290.0, (sp, calls)
# LIPOK_WATCH_SAMPLE=0: no sample, on false; --once: none either
del calls[:]
code, line, sp = run("p7", env=dict(FAST, LIPOK_WATCH_SAMPLE="0"))
assert code == 0 and not calls and sp["on"] is False and sp["every_s"] is None, (calls, sp)
code, line, sp = run("p8", ["--once"], env=FAST)
assert (code, line) == (0, "WATCH END once") and not calls and sp["on"] is False, (line, calls, sp)
code, line, sp = run("p8b", env=dict(FAST, LIPOK_WATCH_SAMPLE="1"))
assert code == 0 and calls and sp["on"] is True, sp
# a bad value is a named usage error, nothing started
for k, v in (("LIPOK_WATCH_SAMPLE", "no"), ("LIPOK_WATCH_SAMPLE_S", "0"), ("LIPOK_WATCH_SAMPLE_S", "x")):
    code, line, _ = run("p9", env={k: v})
    assert code == 2 and line.startswith(f"ERROR usage: {k} must be"), (k, v, line)
# never while a coalescing poll holds a batch: the batch goes out first, no sample taken
del calls[:]
code, line, sp = run("p10", sources=[Src([[("lane1", "READY", "k1")]] * 50)],
                     env=dict(FAST, LIPOK_WATCH_COALESCE_S="1"))
assert (code, line) == (0, "WATCH 0 lane1:READY k1") and not calls, (line, calls)
# a stop requested: no sample taken on the way out
del calls[:]
class Stopper:
    def poll(self, now):
        next((home / "watchers").glob("*.json")).with_suffix(".stop").touch()
        return []
code, line, sp = run("p11", sources=[Stopper()], env=FAST)
assert (code, line) == (0, "WATCH END stopped") and not calls, (line, calls)
for f in (home / "watchers").glob("*.stop"):
    f.unlink()
# only on the pass that polled, right after its work: with polls 2 s apart (the loop wakes each
# second between them), every sample follows a poll at once
polls, at = [], []
class Timed:
    def poll(self, now):
        polls.append(time.monotonic())
        return []
hub.sample_once = lambda h, **kw: at.append(time.monotonic()) or {"written": False, "skip": "rate"}
code, line, sp = run("p13", ["--every", "2", "--hours", "0.002"], sources=[Timed()], env=FAST)
assert code == 0 and len(polls) >= 3 and len(at) >= 3, (polls, at)
assert all(0 <= a - max(p for p in polls if p <= a) < 0.3 for a in at), (polls, at)
# the period holds although each poll's work takes time: one sample every 3 s with polls 1 s apart
# that each take 20 ms (a clock started after the work slips one poll per period: 4 s)
del at[:]
class Slow:
    def poll(self, now):
        time.sleep(0.02)
        return []
code, line, sp = run("p14", ["--every", "1", "--hours", "0.003"], sources=[Slow()],
                     env={"LIPOK_WATCH_SAMPLE_S": "3"})
gaps = [round(y - x, 2) for x, y in zip(at, at[1:])]
assert code == 0 and len(gaps) >= 2 and all(g < 3.5 for g in gaps), gaps
# lipok_hub.py missing: an error counted, the watch goes on
del sys.modules["lipok_hub"]
m.__file__ = str(home / "nohub" / "lipok_watch.py")   # _load reads its folder from here
src = Src()
code, line, sp = run("p12", sources=[src], env=FAST)
m.__file__ = path
assert (code, line) == (0, "WATCH END hours 0.0006") and sp["error"] >= 2 and src.n >= 10, (line, sp, src.n)
assert sp["last_error"].startswith("Broken: cannot load ") and "lipok_hub.py" in sp["last_error"], sp
print("OK")
PYEOF
t sample-module 0 "OK" -- python -I "$T/samp.py" "$M" "$T/samphome"
# two watchers of one machine (one LIPOK_HOME) over 10 minutes at 1/50 scale (a 6 s period, its
# floor 5.8 s), the second started half a period after the first so that their clocks never meet in
# the lock: one sample per period - consecutive samples at least the floor apart (less the second a
# sample's whole-second `t` may lose) and at most 3 in all, not one per watcher per period (5);
# the other's turns are rate or locked
SH="$T/samp2home"; mkdir -p "$SH"
read -r S1PID S1START < <(LIPOK_HOME="$SH" LIPOK_WATCH_SAMPLE_S=6 pp start "$T/s1.out" -- "${W[@]}" watch --repo o/r --task t40 --session m1 "${WOPT[@]}")
S1ID=$(pp wait-rec "$SH" "$S1PID" 20)
sleep 3
read -r S2PID S2START < <(LIPOK_HOME="$SH" LIPOK_WATCH_SAMPLE_S=6 pp start "$T/s2.out" -- "${W[@]}" watch --repo o/r --task t41 --session m1 "${WOPT[@]}")
S2ID=$(pp wait-rec "$SH" "$S2PID" 20)
sleep 7
# the records first (rewritten each second, so they may lag the files), then the samples once both
# watchers are stopped: every sample either one wrote is counted
S1=$(jget "$SH/watchers/$S1ID.json" sampling 2>/dev/null); S2=$(jget "$SH/watchers/$S2ID.json" sampling 2>/dev/null)
LIPOK_HOME="$SH" "${W[@]}" stop --repo o/r --task t40 >/dev/null 2>&1
LIPOK_HOME="$SH" "${W[@]}" stop --repo o/r --task t41 >/dev/null 2>&1
cat > "$T/samp2.py" <<'PYEOF'
import calendar, glob, json, os, sys, time
a, b, home = json.loads(sys.argv[1]), json.loads(sys.argv[2]), sys.argv[3]
ts = sorted(calendar.timegm(time.strptime(json.loads(l)["t"], "%Y-%m-%dT%H:%M:%SZ"))
            for f in glob.glob(os.path.join(home, "hub", "samples", "*.jsonl"))
            for l in open(f, encoding="utf-8") if l.strip())
gaps = [y - x for x, y in zip(ts, ts[1:])]
assert 2 <= len(ts) <= 3 and all(g >= 4.8 for g in gaps), ("samples", len(ts), "gaps", gaps, a, b)
assert a["error"] == b["error"] == 0, (a, b)
assert 1 <= a["written"] + b["written"] <= len(ts), (a, b, len(ts))
assert a["locked"] + a["rate"] + b["locked"] + b["rate"] >= 1, (a, b)
print("OK")
PYEOF
t sample-two-watchers 0 "OK" -- python -I "$T/samp2.py" "${S1:-null}" "${S2:-null}" "$SH"
t sample-two-gone 0 "yes" -- "${P[@]}" wait-gone "$S1PID" "$S1START" 15
t sample-two-gone2 0 "yes" -- "${P[@]}" wait-gone "$S2PID" "$S2START" 15

# --- the CI workflow: this file runs on both OSes; every step prints its output on failure -------
WF="$(cd "$(dirname "$0")/.." && pwd)/.github/workflows/test.yml"
if [ -f "$WF" ]; then
  t ci-watch-step 0 "OK" -- sh -c 'grep -q "bash tests/watch.sh" "$0" && grep -q "lipok_watch.py" "$0" && echo OK' "$WF"
  cat > "$T/ci.py" <<'PYEOF'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
# a run is a script under tests/, the bench's tests/bench/run.sh and tests/acceptance/run.sh included
runs = re.findall(r"bash (tests/[\w/]+\.sh)", text)
caps = re.findall(r"^ *(.*\$\(bash tests/[\w/]+\.sh.*)$", text, re.M)
assert len(runs) >= 7 and len(caps) == len(runs), (runs, caps)
for c in caps:   # the output is kept when the script fails, printed, then judged
    assert re.search(r'rc=0; out=\$\(bash tests/(\w+\.sh "\$PY" "\$T"|bench/run\.sh --[\w-]+|acceptance/run\.sh "\$T") 2>&1\) \|\| rc=\$\?; echo "\$out"', c), c
PC = '[ "$rc" = 0 ] && echo "$out" | tail -1 | grep -q \' FAIL=0$\''
lines = text.splitlines()
pcs = [i for i, l in enumerate(lines) if PC in l and not l.lstrip().startswith("#")]
assert len(pcs) == len(runs), "pass condition"
indent = lambda l: len(l) - len(l.lstrip())
for i in pcs:   # a pass condition with more of its step after it must stop the step itself
    run = next(l for l in reversed(lines[:i]) if l.strip().startswith("run: |"))
    nxt = next((l for l in lines[i + 1:] if l.strip()), "")
    if nxt and indent(nxt) > indent(run):
        assert lines[i].rstrip().endswith("|| exit 1"), lines[i]
assert "\t" not in text, "a tab in YAML"
print("OK")
PYEOF
  t ci-output-on-failure 0 "OK" -- python -I "$T/ci.py" "$WF"
fi

DONE=1
cleanup
summary "$FAIL"
[ "$FAIL" = 0 ]
