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
# The module runs from a copy beside its two helpers, in a folder whose name has a space; "alone"
# holds the module only.
mkdir -p "$T/a b" "$T/alone"
cp "$PY" "$T/a b/lipok_watch.py"
for f in lipok_state.py lipok_runner.py; do cp "$SRC/$f" "$T/a b/$f"; done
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
        "rss_peak_bytes", "cpu_s", "counters"}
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
assert type(r["rss_bytes"]) is int and r["rss_bytes"] > 0, r
assert type(r["rss_peak_bytes"]) is int and r["rss_peak_bytes"] >= r["rss_bytes"] // 2, r
assert isinstance(r["cpu_s"], (int, float)) and r["cpu_s"] >= 0, r
print("OK")
PYEOF
t rec-fields 0 "OK" -- python -I "$T/fields.py" "$AREC" "$APID"
W1=$(jget "$AREC" counters.record_writes); P1=$(jget "$AREC" counters.polls)
sleep 3.5
W2=$(jget "$AREC" counters.record_writes); P2=$(jget "$AREC" counters.polls)
# rewritten about once a second (--record-every 1), never once per loop pass
if [ "$W2" -gt "$W1" ] && [ "$W2" -le $((W1+5)) ] && [ "$P2" -gt "$P1" ]; then ok; else no rec-ticks "writes $W1->$W2 polls $P1->$P2"; fi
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
base = ["watch", "--repo", "o/r", "--task", "t1", "--session", "s9", "--every", "0.2", "--hours", "0.01"]
# a batch on the third poll, after two empty ones; the record is gone afterwards
code, line = run(base, [Src([[], [], [("lane2", "BLOCKED", "t1/L2/K1/y#2")]])])
assert (code, line) == (0, "WATCH 1 lane2:BLOCKED t1/L2/K1/y#2"), (code, line)
assert not list((home / "watchers").glob("*.json"))
# several sources in one poll are one batch, in source order
code, line = run(base, [Src([[("lane1", "READY", "k1")]]), Src([[("pr7", "MERGED", "7")]])])
assert line == "WATCH 1 lane1:READY k1 · pr7:MERGED 7", line
# notify runs before the line, with the record and the seq
seen = []
m.notify = lambda rec, seq, line: seen.append((rec["seq"], seq, line, rec["session"]))
# a dead record of the same session and task carries its seq on: the next batch is 5
st = m._state(); R = m._runner()
dead = {"schema": 1, "id": "w-dead", "pid": 2 ** 22 + 7, "pid_start": 1, "pid_space": m.pid_space(),
        "session": "s9", "project": "o/r", "task": "t1", "seq": 4}
st.write_atomic(home / "watchers" / "w-dead.json", json.dumps(dead))
code, line = run(base, [Src([[("lane1", "DECISION", "k2")]])])
assert line == "WATCH 5 lane1:DECISION k2" and seen == [(5, 5, line, "s9")], (line, seen)
# a live rival of the same session and task (a process of this test that ignores stop requests,
# under its true identity): refused by name; --adopt ends it by identity and carries its seq on
import subprocess
kw = {"creationflags": 0x200 | 0x08000000} if os.name == "nt" else {"start_new_session": True}
ign = "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(300)"
sl = subprocess.Popen([sys.executable, "-I", "-c", ign], stdin=subprocess.DEVNULL, **kw)
try:
    sl_start = R.process_start(sl.pid)
    live = dict(dead, id="w-live", pid=sl.pid, pid_start=sl_start, seq=9)
    st.write_atomic(home / "watchers" / "w-live.json", json.dumps(live))
    code, line = run(base, [Src([[("lane1", "READY", "k3")]])])
    assert (code, line) == (2, f"ERROR duplicate w-live pid={sl.pid} (a live watcher holds session "
                                "s9 task t1; --adopt takes it over)"), (code, line)
    assert R.process_start(sl.pid) == sl_start
    m.STOP_GRACE_S = 0.5
    code, line = run(base + ["--adopt"], [Src([[("lane1", "READY", "k3")]])])
    assert (code, line) == (0, "WATCH 10 lane1:READY k3"), (code, line)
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
code, line = run(base, [Holder()])
assert (code, line) == (0, "WATCH 1 lane3:READY k4"), (code, line)
assert not list((home / "watchers").glob("*.json"))
# a failing source: a named error, exit 2, the record removed
class Bad:
    def poll(self, now): raise RuntimeError("source broke")
code, line = run(base, [Bad()])
assert code == 2 and line == "ERROR runtimeerror: source broke", (code, line)
assert not list((home / "watchers").glob("*.json"))
# a bad event from a source: a named error too
code, line = run(base, [Src([[("lane1", "READY", "two words")]])])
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

# --- the CI workflow: this file runs on both OSes; every step prints its output on failure -------
WF="$(cd "$(dirname "$0")/.." && pwd)/.github/workflows/test.yml"
if [ -f "$WF" ]; then
  t ci-watch-step 0 "OK" -- sh -c 'grep -q "bash tests/watch.sh" "$0" && grep -q "lipok_watch.py" "$0" && echo OK' "$WF"
  cat > "$T/ci.py" <<'PYEOF'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
runs = re.findall(r"bash (tests/\w+\.sh)", text)
caps = re.findall(r"^ *(.*\$\(bash tests/\w+\.sh.*)$", text, re.M)
assert len(runs) >= 7 and len(caps) == len(runs), (runs, caps)
for c in caps:   # the output is kept when the script fails, printed, then judged
    assert re.search(r'rc=0; out=\$\(bash tests/\w+\.sh "\$PY" "\$T" 2>&1\) \|\| rc=\$\?; echo "\$out"', c), c
assert text.count('[ "$rc" = 0 ] && echo "$out" | tail -1 | grep -q \' FAIL=0$\'') == len(runs), "pass condition"
assert "\t" not in text, "a tab in YAML"
print("OK")
PYEOF
  t ci-output-on-failure 0 "OK" -- python -I "$T/ci.py" "$WF"
fi

DONE=1
cleanup
summary "$FAIL"
[ "$FAIL" = 0 ]
