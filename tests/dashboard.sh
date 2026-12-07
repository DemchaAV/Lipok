#!/usr/bin/env bash
# Tests for lipok_dashboard.py, the dashboard page (`hub dashboard --html`, `--serve`): usage; a
# fresh empty home; the state fixtures (tests/fixtures/state, copied, never read in
# place) with plan.json current, stale and missing (replayed in memory, plan.json never written);
# chunk report headers as the first source of executor attempts, item.started events after them;
# a task from before the state engine (task.json, lanes, chunks with plan marks, no log); hostile
# titles, ids, folder names and file values escaped; a 20000-event log within a time bound with
# its history capped; torn and glued lines counted, not fatal; the page written atomically and
# nowhere under LIPOK_HOME; the machine panel from the hub's ledger and newest sample, and "no
# hub data" without them; --repo and --task; `lipok_hub.py dashboard` and `lipok.py hub
# dashboard` forward to it; without lipok_state.py or lipok_hub.py the page still renders.
# --serve (serve.py below drives each server as its own child and kills it by its own handle on
# every path): bound to 127.0.0.1; the token on every path (403), the Host header (400), GET and
# HEAD only (405), the headers and the script's hash; the event stream's `changed` after a watched
# file changes and none for an unwatched one; the idle stop, held off by an open stream; Ctrl-C;
# and tasks unaffected - the same state commands give byte-identical files and outputs with no
# server, with one running, one killed hard and one stopped, and the server leaves nothing behind.
# Usage: bash tests/dashboard.sh <path to lipok_dashboard.py> <empty test dir>
# (on Windows the test dir in drive-letter form, `cygpath -m`: paths the scripts print compare to it)
set -u
PY="$1"; T="$2"
export LIPOK_HOME="$T/home"; mkdir -p "$T"   # never the real ~/.lipok
PASS=0; FAIL=0
t() { # t <name> <expected exit> <expected last line> -- cmd...
  local name="$1" ex="$2" last="$3"; shift 4
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" = "$ex" ] && [ "$(printf '%s\n' "$out" | tail -1 | tr -d '\r')" = "$last" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $name: rc=$rc out=$out"; fi
}
# dp <name> <expected exit> <expected last line, or a glob when it holds *> <home> -- cmd...: as t,
# with LIPOK_HOME set to <home>; \ in the last line reads as / (a Windows path)
dp() {
  local name="$1" ex="$2" want="$3" home="$4" o c l ok=; shift 5
  o=$(LIPOK_HOME="$home" "$@" 2>&1); c=$?
  l=$(printf '%s\n' "$o" | tail -1 | tr -d '\r' | tr '\\' '/')
  case "$want" in *'*'*) [[ "$l" == $want ]] && ok=1;; *) [ "$l" = "$want" ] && ok=1;; esac
  if [ "$c" = "$ex" ] && [ -n "$ok" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $name: rc=$c out=$o"; fi
}
SRC="$(dirname "$PY")"
FX="$(cd "$(dirname "$0")/fixtures/state/home" && pwd)"
if command -v cygpath >/dev/null 2>&1; then FX=$(cygpath -m "$FX"); fi
# The commands run on copies in a folder whose name has a space; "alone" holds the dashboard only.
mkdir -p "$T/a b" "$T/alone" "$T/out" "$T/nohub"
for f in lipok_dashboard.py lipok_state.py lipok_hub.py lipok.py; do cp "$SRC/$f" "$T/a b/$f"; done
cp "$PY" "$T/alone/lipok_dashboard.py"
cp "$SRC/lipok_hub.py" "$T/nohub/lipok_hub.py"   # the hub without the dashboard beside it
D=(python -I "$T/a b/lipok_dashboard.py")
HD=(python -I "$T/a b/lipok_hub.py" dashboard)
LD=(python -I "$T/a b/lipok.py" hub dashboard)
USE="USAGE lipok_dashboard.py --html --out FILE [--repo OWNER/NAME] [--task t<n>] | --serve [--idle-min N] [--port-file FILE] [--repo OWNER/NAME] [--task t<n>]"

# chk.py <check> <page> [args]: prints "OK" or fails with the reason.
#   has <page> <text>...     every text is in the page
#   lacks <page> <text>...   none is
#   before <page> <a> <b>    a is first found before b
#   anchors <page>           every href="#x" has an element with id="x", and ids are unique
#   noscript <page>          no "<script" in any case, and no attribute holds a raw quote break
cat > "$T/chk.py" <<'PYEOF'
import re, sys
check, path, args = sys.argv[1], sys.argv[2], sys.argv[3:]
page = open(path, encoding="utf-8").read()
if check == "has":
    for a in args:
        assert a in page, "missing: " + a
elif check == "lacks":
    for a in args:
        assert a not in page, "present: " + a
elif check == "before":
    i, j = page.find(args[0]), page.find(args[1])
    assert 0 <= i < j, (i, j)
elif check == "anchors":
    ids = re.findall(r' id="([^"]*)"', page)
    assert len(ids) == len(set(ids)), "duplicate ids"
    hrefs = re.findall(r' href="#([^"]*)"', page)
    assert hrefs, "no link"
    missing = sorted(set(hrefs) - set(ids))
    assert not missing, missing[:5]
elif check == "noscript":
    assert "<script" not in page.lower(), "a raw <script"
    tags = re.findall(r"<[a-z][^>]*>", page)
    for tag in tags:   # each attribute value is one quoted run of escaped text
        rest = re.sub(r'\s[a-z-]+="[^"<>]*"', "", tag[1:-1])
        assert re.fullmatch(r"[a-z0-9]+\s*/?", rest), "odd tag: " + tag
else:
    raise SystemExit("unknown check " + check)
print("OK")
PYEOF
C=(python -I "$T/chk.py")
# snap <dir>: every file and folder under it with its size and mtime, one line each
cat > "$T/snap.py" <<'PYEOF'
import os, sys
root = sys.argv[1]
for d, dirs, files in sorted(os.walk(root)):
    dirs.sort()
    for n in sorted(dirs + files):
        p = os.path.join(d, n)
        s = os.stat(p)
        print(os.path.relpath(p, root), s.st_size, s.st_mtime_ns)
PYEOF
snap() { python -I "$T/snap.py" "$1"; }

# --- usage -----------------------------------------------------------------------------------
t usage-none 2 "$USE" -- "${D[@]}"
t usage-both 2 "$USE" -- "${D[@]}" --serve --html --out "$T/out/x.html"
t usage-both-said 0 "USAGE --html and --serve exclude each other" -- sh -c '"$@" | head -1' _ "${D[@]}" --serve --html --out "$T/out/x.html"
t usage-serve-eq 2 "$USE" -- "${D[@]}" --serve=1
t usage-serve-twice 2 "$USE" -- "${D[@]}" --serve --serve
t usage-serve-out 2 "$USE" -- "${D[@]}" --serve --out "$T/out/x.html"
t usage-html-idle 2 "$USE" -- "${D[@]}" --html --out "$T/out/x.html" --idle-min 5
t usage-html-port 2 "$USE" -- "${D[@]}" --html --out "$T/out/x.html" --port-file "$T/out/p"
t usage-idle-zero 2 "$USE" -- "${D[@]}" --serve --idle-min 0
t usage-idle-word 2 "$USE" -- "${D[@]}" --serve --idle-min=x
t usage-idle-neg 2 "$USE" -- "${D[@]}" --serve --idle-sec -1
t usage-idle-both 2 "$USE" -- "${D[@]}" --serve --idle-min 1 --idle-sec 1
t usage-port-empty 2 "$USE" -- "${D[@]}" --serve --port-file=
t usage-html-only 2 "$USE" -- "${D[@]}" --html
t usage-out-only 2 "$USE" -- "${D[@]}" --out "$T/out/x.html"
t usage-out-empty 2 "$USE" -- "${D[@]}" --html --out=
t usage-twice 2 "$USE" -- "${D[@]}" --html --html --out "$T/out/x.html"
t usage-task 2 "$USE" -- "${D[@]}" --html --out "$T/out/x.html" --task 3
t usage-task-zero 2 "$USE" -- "${D[@]}" --html --out "$T/out/x.html" --task t0
t usage-repo 2 "$USE" -- "${D[@]}" --html --out "$T/out/x.html" --repo noslash
t usage-unknown 2 "$USE" -- "${D[@]}" --html --out "$T/out/x.html" --json
t usage-no-page 1 "" -- test -e "$T/out/x.html"
t help 0 "" -- sh -c '"$@" --help | head -1 | grep -q "^lipok_dashboard.py - "' _ "${D[@]}"

# --- a fresh home: nothing there, nothing created ----------------------------------------------
E="$T/empty-home"
dp empty 0 "DASHBOARD $T/out/empty.html tasks=0 sessions=0" "$E" -- "${D[@]}" --html --out "$T/out/empty.html"
t empty-not-created 1 "" -- test -e "$E"
t empty-page 0 "OK" -- "${C[@]}" has "$T/out/empty.html" "<!doctype html>" "no hub data: no hub folder" "no session" "no project with a task" "Content-Security-Policy"
t empty-noscript 0 "OK" -- "${C[@]}" noscript "$T/out/empty.html"
t empty-no-tmp 0 "" -- sh -c "! ls -A '$T/out' | grep -q '\.tmp$'"

# --- the state fixtures, plan.json current ----------------------------------------------------
K="$T/k1"; mkdir -p "$K"; cp -R "$FX" "$K/home"
KT="$K/home/projects/acme-widgets/tasks/t1"
mkdir -p "$KT/chunks/K1/reports"
printf 'STATUS: REVIEWED\nKEY: t1/L1/K1/parser#2\nTURN: 2026-12-01T10:30:00Z\nITEM: parser\nPR: #41 https://example.invalid/pull/41\nBRANCH: feat/parser   HEAD: abc1234\nSTATUS: ignored, the first wins\n---\nPR: #99 after the header\n' > "$KT/chunks/K1/reports/parser.md"
before=$(snap "$K/home")
dp k1 0 "DASHBOARD $T/out/k1.html tasks=1 sessions=3" "$K/home" -- "${D[@]}" --html --out "$T/out/k1.html"
t k1-home-unchanged 0 "" -- test "$before" = "$(snap "$K/home")"
t k1-plan 0 "OK" -- "${C[@]}" has "$T/out/k1.html" "plan: plan.json</p>" "<h3>t1 — Widgets 2.0</h3>" "<td>Parser</td>" "merged <b>1</b> of 4 (dropped 1)" "torn 1, glued 0, invalid 1, other_schema 3, blank 1" "<td>#41</td><td>def5678</td><td>K1</td>"
t k1-tree 0 "OK" -- "${C[@]}" has "$T/out/k1.html" '<td class="d1">  3.1</td><td>API reference</td><td class="warn">decision</td>'
t k1-active 0 "OK" -- "${C[@]}" has "$T/out/k1.html" "<td>2</td><td>Renderer</td><td class=\"c1\">working</td>"
t k1-attempts 0 "OK" -- "${C[@]}" has "$T/out/k1.html" "<td>report</td><td>K1</td><td>parser</td><td>2</td><td>REVIEWED</td><td>#41</td><td>feat/parser</td><td>abc1234</td><td>2026-12-01T10:30:00Z</td>" "<td>event</td><td>-</td><td>1</td><td>1</td><td>started</td>"
t k1-attempts-order 0 "OK" -- "${C[@]}" before "$T/out/k1.html" "<td>report</td>" "<td>event</td>"
t k1-header-only 0 "OK" -- "${C[@]}" lacks "$T/out/k1.html" "#99" "ignored, the first wins"
t k1-sessions 0 "OK" -- "${C[@]}" has "$T/out/k1.html" '<a href="#s-acme.2d.widgets-t1-local_mgr">local_mgr</a>' '<li class="session" id="s-acme.2d.widgets-t1-local_mgr">' "li.session:target" "stale after 360 minutes" "skipped local_torn.json"
t k1-session-history 0 "OK" -- "${C[@]}" has "$T/out/k1.html" "seen 6d" "— 20 events" "— 5 events" "<td>item.started</td><td>id 1, attempt 1</td>"
t k1-history 0 "OK" -- "${C[@]}" has "$T/out/k1.html" "<td>session.seen</td><td>local_wk2</td><td>worker</td><td>sid local_wk2</td>"
t k1-history-order 0 "OK" -- "${C[@]}" before "$T/out/k1.html" "<td>2026-12-01T12:30:00Z</td><td>session.seen</td><td>local_wk2" "<td>2026-12-01T09:00:00Z</td><td>task.created</td><td>local_mgr"
t k1-anchors 0 "OK" -- "${C[@]}" anchors "$T/out/k1.html"
t k1-noscript 0 "OK" -- "${C[@]}" noscript "$T/out/k1.html"

# --- plan.json stale, missing, broken: replayed in memory, never written ----------------------
for case in stale missing broken; do
  H="$T/$case"; mkdir -p "$H"; cp -R "$FX" "$H/home"
  P="$H/home/projects/acme-widgets/tasks/t1/plan.json"
  case $case in
    stale) python -I -c "import sys; p=sys.argv[1]; s=open(p,encoding='utf-8').read(); assert '\"events\": 29,' in s; open(p,'w',encoding='utf-8',newline='\n').write(s.replace('\"events\": 29,','\"events\": 28,'))" "$P"
           why="plan.json is stale: it has 28 events, the log 29";;
    missing) rm "$P"; why="plan.json missing";;
    broken) printf '{"schema": 1, "items": [' > "$P"; why="plan.json not JSON: ";;
  esac
  before=$(snap "$H/home")
  dp "$case" 0 "DASHBOARD $T/out/$case.html tasks=1 sessions=3" "$H/home" -- "${D[@]}" --html --out "$T/out/$case.html"
  t "$case-unchanged" 0 "" -- test "$before" = "$(snap "$H/home")"
  t "$case-replayed" 0 "OK" -- "${C[@]}" has "$T/out/$case.html" "plan: replayed from events.jsonl in memory ($why" "<td>#41</td><td>def5678</td><td>K1</td>" "merged <b>1</b> of 4 (dropped 1)"
done
t missing-not-written 1 "" -- test -e "$T/missing/home/projects/acme-widgets/tasks/t1/plan.json"

# --- a task from before the state engine (1.1.0): task.json, lanes, chunks; no log --------------
O="$T/old/home"; OT="$O/projects/o-r/tasks/t2"
mkdir -p "$OT/lanes/1" "$OT/lanes/2" "$OT/chunks/K1/reports" "$OT/chunks/K2"
printf '{"id": "t2", "title": "Old task", "repo": "o/r", "status": "active", "created": "2026-11-01T00:00:00Z", "lanes": 2}\n' > "$OT/task.json"
printf 'task: t2\nlane: 1\nchunk: K1\nchunk-status: WORKING\npr: 12\npr-status: none\nworker: local_w1\npaused: no\nlast-line: 2026-11-02T00:00:00Z\n' > "$OT/lanes/1/state.md"
printf 'task: t2\nlane: 2\nchunk: none\nchunk-status: none\n' > "$OT/lanes/2/state.md"
printf '# K1\n\n## Progress\n\n- [x] alpha — one\n- [x] beta — two\n- [~] gamma — three\n- [ ] delta — four\n  - [>] eps — five\n* [X] zeta — six\nnot a mark: - [x] eta\n' > "$OT/chunks/K1/plan.md"
printf 'task: t2\nkey: t2/L1/K1/gamma#3\nstatus: WORKING\nattempt: 3\npr: none\n' > "$OT/chunks/K1/lane-state.md"
printf 'STATUS: WORKING\nKEY: t2/L1/K1/gamma#3\nPR: none\nBRANCH: feat/gamma   HEAD: none\n---\nTURN: 2099-01-01T00:00:00Z (after the header: not read)\n' > "$OT/chunks/K1/reports/gamma.md"
before=$(snap "$O")
dp old 0 "DASHBOARD $T/out/old.html tasks=1 sessions=0" "$O" -- "${D[@]}" --html --out "$T/out/old.html"
t old-unchanged 0 "" -- test "$before" = "$(snap "$O")"
t old-page 0 "OK" -- "${C[@]}" has "$T/out/old.html" "t2 — Old task" "status active, created 2026-11-01T00:00:00Z, repo o/r" "a task from before the state engine" "<td>1</td><td>K1</td><td>WORKING</td><td>12</td><td>none</td><td>local_w1</td><td>no</td>" "<td>2</td><td>none</td><td>none</td><td>-</td>"
t old-marks 0 "OK" -- "${C[@]}" has "$T/out/old.html" "<td>K1</td><td>1</td><td>1</td><td>1</td><td>3</td><td>WORKING</td><td>t2/L1/K1/gamma#3</td><td>3</td><td>none</td>" "<td>K2</td><td>-</td><td>-</td><td>-</td><td>-</td>"
t old-attempts 0 "OK" -- "${C[@]}" has "$T/out/old.html" "<td>report</td><td>K1</td><td>gamma</td><td>3</td><td>WORKING</td><td>-</td><td>feat/gamma</td><td>none</td><td>-</td>"
t old-header-only 0 "OK" -- "${C[@]}" lacks "$T/out/old.html" "2099-01-01"
t old-no-plan 0 "OK" -- "${C[@]}" lacks "$T/out/old.html" "<h4>Plan</h4>" "plan: "
t old-no-state-files 0 "" -- sh -c "! ls '$OT' | grep -q -e plan.json -e events.jsonl"

# --- hostile values: titles, ids, folder names, file values, the ledger -------------------------
X="$T/hostile/home"; XP="o&x-r'y"; XT="$X/projects/$XP/tasks/t1"
mkdir -p "$XT/lanes/1" "$XT/chunks/K1/reports" "$X/sessions" "$X/hub/ledger"
cat > "$T/hostile.py" <<'PYEOF'
import json, sys
home, folder = sys.argv[1], sys.argv[2]
t = home + "/projects/" + folder + "/tasks/t1"
bad = "<script>alert(1)</script> \"q\" & 'a'"
json.dump({"title": bad, "status": "<b>x</b>", "repo": "<i>r</i>"}, open(t + "/task.json", "w"))
ev = [{"event": "item.added", "id": "1", "title": "<script>item</script>"},
      {"event": "item.handed_out", "id": "1", "chunk": "K<b>\"", "lane": "1\"><script>", "owner": "<script>o"},
      {"event": "item.started", "id": "1", "attempt": 1},
      {"event": "gate.failed", "verdict": "</td><script>v</script>"}]
with open(t + "/events.jsonl", "w", newline="\n") as f:
    for e in ev:
        f.write(json.dumps(dict({"schema": 1, "ts": "2026-12-01T00:00:00Z", "task": "t1",
                                 "session": "<script>s</script>\"'&", "role": "worker"}, **e)) + "\n")
json.dump({"schema": 1, "id": "local_h", "role": "<script>r", "project": folder.replace("-", "/", 1),
           "task": "t1", "lane": "<script>l", "folder": "<script>f", "registered": "x",
           "last_seen": "<script>", "ended": None}, open(home + "/sessions/local_h.json", "w"))
open(t + "/lanes/1/state.md", "w").write("chunk: <script>c</script>\nworker: \"><script>\n")
open(t + "/chunks/K1/plan.md", "w").write("- [x] <script>\n")
open(t + "/chunks/K1/reports/<b>.md" if sys.platform != "win32" else t + "/chunks/K1/reports/a&b'.md", "w").write(
    "STATUS: <script>st\nKEY: t1/L1/K1/x#2\nPR: <script>\nBRANCH: <script>b   HEAD: <script>h\n---\n")
json.dump({"schema": 1, "job": "h-<script>", "repo": "<script>/r", "job_name": "<script>", "class": "<i>",
           "started": "<script>", "heartbeat": "<script>", "owner": {"pid": None}},
          open(home + "/hub/ledger/h-x.json", "w"))
PYEOF
python -I "$T/hostile.py" "$X" "$XP"
before=$(snap "$X")
dp hostile 0 "DASHBOARD $T/out/hostile.html tasks=1 sessions=1" "$X" -- "${D[@]}" --html --out "$T/out/hostile.html"
t hostile-unchanged 0 "" -- test "$before" = "$(snap "$X")"
t hostile-noscript 0 "OK" -- "${C[@]}" noscript "$T/out/hostile.html"
t hostile-escaped 0 "OK" -- "${C[@]}" has "$T/out/hostile.html" "t1 — &lt;script&gt;alert(1)&lt;/script&gt; &quot;q&quot; &amp; &#x27;a&#x27;" "o&amp;x-r&#x27;y" "&lt;script&gt;item&lt;/script&gt;" "&lt;script&gt;s&lt;/script&gt;&quot;&#x27;&amp;" "&lt;/td&gt;&lt;script&gt;v&lt;/script&gt;" "h-&lt;script&gt;"
t hostile-anchors 0 "OK" -- "${C[@]}" anchors "$T/out/hostile.html"
t hostile-session-link 0 "OK" -- "${C[@]}" has "$T/out/hostile.html" '<a href="#s-o.26.x.2d.r.27.y-t1-local_h">local_h</a>'

# --- a large log: within a time bound, the history capped ----------------------------------------
B="$T/big/home"; BT="$B/projects/o-r/tasks/t1"; mkdir -p "$BT"
python -I -c "
import json, sys
with open(sys.argv[1], 'w', newline='\n') as f:
    w = lambda e: f.write(json.dumps(dict({'schema': 1, 'ts': '2026-12-01T00:00:00Z', 'task': 't1', 'role': 'worker'}, **e)) + '\n')
    for i in range(1, 51):
        w({'event': 'item.added', 'id': str(i), 'title': 'item %d' % i, 'session': 'local_m'})
    for n in range(19950):
        w({'event': 'item.started', 'id': str(n % 50 + 1), 'attempt': n // 50 + 1, 'session': 'local_s%d' % (n % 5)})
" "$BT/events.jsonl"
t big-lines 0 "20000" -- sh -c "wc -l < '$BT/events.jsonl' | tr -d ' '"
start=$(date +%s)
dp big 0 "DASHBOARD $T/out/big.html tasks=1 sessions=0" "$B" -- "${D[@]}" --html --out "$T/out/big.html"
took=$(( $(date +%s) - start ))
t big-time 0 "" -- test "$took" -le 30
echo "big log: ${took}s"
t big-capped 0 "OK" -- "${C[@]}" has "$T/out/big.html" "200 of 20000 events shown, 19800 more not shown" "50 of 3990 events shown, 3940 more not shown" "100 of 19950 attempts shown, 19850 more not shown" "<td>399 started, last attempt 399</td>" "working <b>50</b>"
t big-rows 0 "OK" -- python -I -c "import sys; p=open(sys.argv[1],encoding='utf-8').read(); n=p.count('<td>item.started</td>'); assert n == 200 + 5 * 50, n; print('OK')" "$T/out/big.html"
t big-no-plan 1 "" -- test -e "$BT/plan.json"

# --- torn and glued lines: counted, never fatal ---------------------------------------------------
G="$T/glued/home"; GT="$G/projects/o-r/tasks/t1"; mkdir -p "$GT"
printf '%s\n%s%s\n%s' \
  '{"schema":1,"ts":"2026-12-01T00:00:00Z","event":"item.added","task":"t1","session":null,"role":"user","id":"1","title":"First"}' \
  '{"schema":1,"ts":"2026-12-01T00:00:01Z","event":"item.add' \
  '{"schema":1,"ts":"2026-12-01T00:00:02Z","event":"item.added","task":"t1","session":null,"role":"user","id":"2","title":"Glued back"}' \
  '{"schema":1,"ts":"2026-12-01T00:00:03Z","event":"item.added","task":"t1","id":"3","ti' > "$GT/events.jsonl"
dp glued 0 "DASHBOARD $T/out/glued.html tasks=1 sessions=0" "$G" -- "${D[@]}" --html --out "$T/out/glued.html"
t glued-counted 0 "OK" -- "${C[@]}" has "$T/out/glued.html" "log: lines 3, records 2, torn 1, glued 1, invalid 0" "<td>Glued back</td>" "plan: replayed from events.jsonl in memory (plan.json missing)"
t glued-no-third 0 "OK" -- "${C[@]}" lacks "$T/out/glued.html" "<td>3</td>"

# --- the page is written atomically, and never under LIPOK_HOME ---------------------------------
cat > "$T/atomic.py" <<'PYEOF'
import importlib.util, os, pathlib, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("lipok_dashboard", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
out = pathlib.Path(sys.argv[2])
out.write_text("old page", encoding="utf-8")
real = os.replace
def broken(a, b):
    raise OSError("replace refused")
os.replace = broken
try:
    m.write_page(out, "new page")
except OSError as e:
    assert str(e) == "replace refused", e
else:
    raise AssertionError("write_page did not fail")
finally:
    os.replace = real
assert out.read_text(encoding="utf-8") == "old page", "the old page was changed"
left = [n for n in os.listdir(out.parent) if n.endswith(".tmp")]
assert not left, left
m.write_page(out, "new page")
assert out.read_text(encoding="utf-8") == "new page"
assert not [n for n in os.listdir(out.parent) if n.endswith(".tmp")]
print("OK")
PYEOF
mkdir -p "$T/atomic"
t atomic 0 "OK" -- python -I "$T/atomic.py" "$T/a b/lipok_dashboard.py" "$T/atomic/page.html"
dp out-missing-dir 1 "ERROR cannot write $T/out/nodir/p.html: *" "$K/home" -- "${D[@]}" --html --out "$T/out/nodir/p.html"
t out-missing-dir-none 1 "" -- test -e "$T/out/nodir"
before=$(snap "$K/home")
dp in-home 4 "REFUSED --out $K/home/page.html is inside $K/home: the dashboard writes nothing there" "$K/home" -- "${D[@]}" --html --out "$K/home/page.html"
dp in-home-deep 4 "REFUSED --out *" "$K/home" -- "${D[@]}" --html --out "$K/home/projects/p.html"
dp out-folder 4 "REFUSED --out $T/out is a folder" "$K/home" -- "${D[@]}" --html --out "$T/out"
t in-home-unchanged 0 "" -- test "$before" = "$(snap "$K/home")"
# (lipok.py's own loader of lipok_hub.py writes bytecode: only the dashboard's loads are checked)
t no-bytecode 0 "" -- sh -c "! ls -A '$T/a b/__pycache__' 2>/dev/null | grep -q -e '^lipok_dashboard' -e '^lipok_state'"

# --- the machine panel: ledger and newest sample; "no hub data" without them --------------------
M="$T/machine/home"; mkdir -p "$M/hub/ledger" "$M/hub/queue" "$M/hub/samples"
printf '{"schema":1,"t":"2026-12-01T00:00:00Z","memory":{"available":true,"physical_total":1,"physical_available":1}}\n' > "$M/hub/samples/2026-12-01.jsonl"
printf '%s\n%s\n%s\n' \
  '{"schema":1,"t":"2026-12-02T00:00:00Z","memory":{"available":true,"physical_total":17179869184,"physical_available":8589934592},"commit":{"available":true,"total":4294967296,"limit":17179869184},"cpu":{"available":true,"percent":12.5,"count":8}}' \
  '{"schema":2,"t":"2026-12-02T00:01:00Z","memory":{"available":true,"physical_total":5}}' \
  'not json' > "$M/hub/samples/2026-12-02.jsonl"
printf '{"schema":1,"job":"h-20261202-000000-abcdef","repo":"o/r","job_name":"gate","class":"build-gate","started":"2026-12-02T00:00:00Z","heartbeat":"2026-12-02T00:00:00Z","owner":{"pid":1,"pid_start":1},"admitted":true}\n' > "$M/hub/ledger/h-20261202-000000-abcdef.json"
printf '{"schema":1,"job":"r-20261202-000000-abcdef","reservation":true,"admitted":true,"repo":"o/r","holder":"me","class":"build-gate","started":"2026-12-02T00:00:00Z","heartbeat":"2000-01-01T00:00:00Z"}\n' > "$M/hub/ledger/r-20261202-000000-abcdef.json"
printf '{"schema":1,"job":"h-20261202-000001-abcdef","repo":"o/r","job_name":"tests","class":"build-gate","priority":"high","enqueued":"2026-12-02T00:00:00Z","reason":"waits for memory"}\n' > "$M/hub/queue/h-20261202-000001-abcdef.json"
printf 'not json' > "$M/hub/ledger/h-broken.json"
before=$(snap "$M")
dp machine 0 "DASHBOARD $T/out/machine.html tasks=0 sessions=0" "$M" -- "${D[@]}" --html --out "$T/out/machine.html"
t machine-unchanged 0 "" -- test "$before" = "$(snap "$M")"
t machine-page 0 "OK" -- "${C[@]}" has "$T/out/machine.html" "sample <b>2026-12-02T00:00:00Z</b>" "RAM available <b>8.00</b> of 16.00 GB" "commit <b>4.00</b> of 16.00 GB (25%)" "CPU <b>12.5%</b>" "<td>gate</td><td>build-gate</td><td>admitted</td>" "<td>me</td><td>build-gate</td><td class=\"warn\">reservation, stale</td>" "<td>h-broken</td>" "<td>1</td><td>h-20261202-000001-abcdef</td><td>o/r</td><td>tests</td><td>build-gate</td><td>high</td>" "waits for memory"
dp machine-via-hub 0 "DASHBOARD $T/out/machine2.html tasks=0 sessions=0" "$M" -- "${HD[@]}" --html --out "$T/out/machine2.html"
t machine-via-hub-page 0 "OK" -- "${C[@]}" has "$T/out/machine2.html" "RAM available <b>8.00</b>" "<td>h-broken</td>"
MS="$T/machine-sample/home"; mkdir -p "$MS/hub"
dp machine-empty-hub 0 "DASHBOARD $T/out/mempty.html tasks=0 sessions=0" "$MS" -- "${D[@]}" --html --out "$T/out/mempty.html"
t machine-empty-hub-page 0 "OK" -- "${C[@]}" has "$T/out/mempty.html" "no hub data: no ledger entry, queue entry or sample"

# --- odd shapes: plan items of the wrong types, a session now on another task ------------------
W="$T/odd/home"; mkdir -p "$T/odd"; cp -R "$FX" "$W"
python -I -c "
import json, sys
p = sys.argv[1] + '/projects/acme-widgets/tasks/t1/plan.json'
plan = json.load(open(p, encoding='utf-8'))
plan['items'][0]['status'] = ['merged']; plan['items'][1]['deps'] = 5; plan['items'][2]['id'] = {'x': 1}
plan['items'][3]['pr'] = 'x'; plan['chunks'] = 7
open(p, 'w', encoding='utf-8', newline='\n').write(json.dumps(plan))
s = sys.argv[1] + '/sessions/local_wk2.json'
r = json.load(open(s, encoding='utf-8')); r['task'] = 't9'
open(s, 'w', encoding='utf-8', newline='\n').write(json.dumps(r))
" "$W"
dp odd 0 "DASHBOARD $T/out/odd.html tasks=1 sessions=3" "$W" -- "${D[@]}" --html --out "$T/out/odd.html"
t odd-page 0 "OK" -- "${C[@]}" has "$T/out/odd.html" "plan: plan.json</p>" "<td>Renderer</td>" "<b>local_wk2</b> <span class=\"\">stale, its file names acme/widgets t9</span>"
t odd-no-fake-missing 0 "OK" -- "${C[@]}" lacks "$T/out/odd.html" "local_wk2</b> <span class=\"\">no session file"
t odd-anchors 0 "OK" -- "${C[@]}" anchors "$T/out/odd.html"
# a sample value of the wrong type, an empty task.json title, a log naming 300 sessions
OS="$T/odd2/home"; OST="$OS/projects/o-r/tasks/t1"; mkdir -p "$OST" "$OS/hub/samples"
printf '{"schema":1,"t":"2026-12-07T00:00:00Z","cpu":{"available":true,"percent":{"x":1}},"memory":{"available":true,"physical_total":"x"}}\n' > "$OS/hub/samples/2026-12-07.jsonl"
printf '{"title": ""}' > "$OST/task.json"
python -I -c "
import json, sys
with open(sys.argv[1], 'w', newline='\\n') as f:
    f.write(json.dumps({'schema': 1, 'ts': '2026-12-01T00:00:00Z', 'event': 'task.created', 'task': 't1', 'session': 'local_0', 'role': 'manager', 'title': 'From the log'}) + '\\n')
    for n in range(1, 300):
        f.write(json.dumps({'schema': 1, 'ts': '2026-12-01T00:00:01Z', 'event': 'gate.passed', 'task': 't1', 'session': 'local_%d' % n, 'role': 'worker', 'verdict': 'PASS'}) + '\\n')
" "$OST/events.jsonl"
dp odd2 0 "DASHBOARD $T/out/odd2.html tasks=1 sessions=0" "$OS" -- "${D[@]}" --html --out "$T/out/odd2.html"
t odd2-page 0 "OK" -- "${C[@]}" has "$T/out/odd2.html" "t1 — From the log" "CPU <b>-</b>" "RAM available <b>-</b> of - GB" "200 of 300 sessions shown, 100 more not shown"
t odd2-capped 0 "OK" -- python -I -c "import sys; p=open(sys.argv[1],encoding='utf-8').read(); n=p.count('<li class=\"session\"'); assert n == 200, n; print('OK')" "$T/out/odd2.html"
t odd2-anchors 0 "OK" -- "${C[@]}" anchors "$T/out/odd2.html"

# --- --repo and --task ---------------------------------------------------------------------------
R="$T/two/home"; mkdir -p "$T/two"; cp -R "$FX" "$R"; mkdir -p "$R/projects/o-r/tasks/t2" "$R/projects/o-r/tasks/t3" "$R/projects/o-r/tasks/x9" "$R/projects/empty"
printf '{"title": "Second"}' > "$R/projects/o-r/tasks/t2/task.json"
printf '{"title": "Third"}' > "$R/projects/o-r/tasks/t3/task.json"
dp all 0 "DASHBOARD $T/out/all.html tasks=3 sessions=3" "$R" -- "${D[@]}" --html --out "$T/out/all.html"
t all-page 0 "OK" -- "${C[@]}" has "$T/out/all.html" "Widgets 2.0" "t2 — Second" "t3 — Third"
t all-no-junk 0 "OK" -- "${C[@]}" lacks "$T/out/all.html" "x9" '<h3 class="project" id="p-empty">'
dp repo 0 "DASHBOARD $T/out/repo.html tasks=2 sessions=0" "$R" -- "${D[@]}" --html --out "$T/out/repo.html" --repo o/r
t repo-page 0 "OK" -- "${C[@]}" lacks "$T/out/repo.html" "Widgets 2.0" "local_mgr"
dp task 0 "DASHBOARD $T/out/task.html tasks=1 sessions=0" "$R" -- "${D[@]}" --html --out "$T/out/task.html" --task=t2
dp task-only 0 "DASHBOARD $T/out/task1.html tasks=1 sessions=3" "$R" -- "${D[@]}" --html --out "$T/out/task1.html" --task t1 --repo acme/widgets
dp repo-none 0 "DASHBOARD $T/out/none.html tasks=0 sessions=0" "$R" -- "${D[@]}" --html --out "$T/out/none.html" --repo no/such
t repo-none-page 0 "OK" -- "${C[@]}" has "$T/out/none.html" "no project with a task"
dp task-repo 0 "DASHBOARD $T/out/t3.html tasks=1 sessions=0" "$R" -- "${D[@]}" --html --out "$T/out/t3.html" --repo o/r --task t3
t task-repo-page 0 "OK" -- "${C[@]}" lacks "$T/out/t3.html" "Second" "Widgets 2.0"

# --- through the hub and lipok.py ---------------------------------------------------------------
before=$(snap "$K/home")
dp hub 0 "DASHBOARD $T/out/hub.html tasks=1 sessions=3" "$K/home" -- "${HD[@]}" --html --out "$T/out/hub.html"
t hub-same 0 "OK" -- "${C[@]}" has "$T/out/hub.html" "plan: plan.json</p>" "<td>report</td><td>K1</td><td>parser</td>"
dp lipok 0 "DASHBOARD $T/out/lipok.html tasks=1 sessions=3" "$K/home" -- "${LD[@]}" --html --out "$T/out/lipok.html"
t forwards-unchanged 0 "" -- test "$before" = "$(snap "$K/home")"
dp hub-serve 2 "$USE" "$K/home" -- "${HD[@]}" --serve --html
dp hub-usage 2 "$USE" "$K/home" -- "${HD[@]}"
t hub-help 0 "" -- sh -c '"$@" --help | head -1 | grep -q "^lipok_dashboard.py - "' _ "${HD[@]}"
dp hub-missing 1 "ERROR cannot load *lipok_dashboard.py: FileNotFoundError: *" "$K/home" -- python -I "$T/nohub/lipok_hub.py" dashboard --html --out "$T/out/nohub.html"
t hub-missing-no-page 1 "" -- test -e "$T/out/nohub.html"
t hub-no-bytecode 0 "" -- sh -c "! ls -A '$T/a b/__pycache__' 2>/dev/null | grep -q -e '^lipok_dashboard' -e '^lipok_state'"

# --- alone: no lipok_state.py, no lipok_hub.py beside it; the page still renders ----------------
dp alone 0 "DASHBOARD $T/out/alone.html tasks=1 sessions=0" "$K/home" -- python -I "$T/alone/lipok_dashboard.py" --html --out "$T/out/alone.html"
t alone-page 0 "OK" -- "${C[@]}" has "$T/out/alone.html" "the state files cannot be read: cannot load " "lipok_state.py: FileNotFoundError" "no hub data: lipok_hub.py: cannot load " "stale after 360 minutes" "no plan: lipok_state.py cannot be loaded" "<td>report</td><td>K1</td><td>parser</td>"
t alone-noscript 0 "OK" -- "${C[@]}" noscript "$T/out/alone.html"

# --- --serve: the server, checked from outside (serve.py drives each one as its own child) ---------
# serve.py <check> <lipok_dashboard.py> <home> <work dir>: prints "OK" or fails with the reason.
# Every server is started by Popen, found by its --port-file (a bounded wait, no fixed port) and
# killed by its own handle on every path; every read has a timeout.
cat > "$T/serve.py" <<'PYEOF'
import base64, contextlib, hashlib, http.client, importlib.util, io, json, os, pathlib, re, select
import shutil, signal, socket, subprocess, sys, threading, time, urllib.parse
sys.dont_write_bytecode = True
check, DASH, HOME, WORK = sys.argv[1:5]
SRC = os.path.dirname(DASH)
PY = sys.executable
WAIT = 20   # seconds any one step may take
procs = []
nums = iter(range(1, 1000))


def start(home, *args, via=None):
    """(process, url, port, token) of a server on `home`, once its port file is written."""
    global last_pf
    pf = last_pf = os.path.join(WORK, "port-%s-%d.txt" % (check, next(nums)))
    cmd = via or [PY, "-I", DASH]
    p = subprocess.Popen([*cmd, "--serve", "--port-file", pf, *args], env=dict(os.environ, LIPOK_HOME=home),
                         stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    procs.append(p)
    end = time.monotonic() + WAIT
    while True:
        if os.path.exists(pf):   # written atomically: there means whole
            url = open(pf, encoding="utf-8").read()
            break
        assert p.poll() is None, "the server ended: %r" % p.communicate()[0]
        assert time.monotonic() < end, "no port file in %ds" % WAIT
        time.sleep(0.05)
    assert url.endswith("\n"), url
    url = url.strip()
    u = urllib.parse.urlsplit(url)
    return p, url, u.port, urllib.parse.parse_qs(u.query)["t"][0]


def finish(p, kill=True):
    """The process's whole output, after killing it (its own handle) or waiting for its end."""
    if kill and p.poll() is None:
        p.kill()
    out = p.communicate(timeout=WAIT)[0].decode("utf-8", "replace").replace("\r\n", "\n")
    return out


def req(port, method, path, host=None, extra=()):
    """(status, headers, body); host False sends no Host header."""
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    try:
        c.putrequest(method, path, skip_host=True, skip_accept_encoding=True)
        if host is not False:
            c.putheader("Host", "127.0.0.1:%d" % port if host is None else host)
        for k, v in extra:
            c.putheader(k, v)
        c.endheaders()
        r = c.getresponse()
        return r.status, {k.lower(): v for k, v in r.getheaders()}, r.read()
    finally:
        c.close()


class Stream:
    """A raw event-stream connection; `wait(pred, secs)` reads until pred(buffer) or the time is up."""
    def __init__(self, port, tok, g=None):
        self.s = socket.create_connection(("127.0.0.1", port), timeout=10)
        q = tok if g is None else "%s&g=%s" % (tok, g)
        self.s.sendall(("GET /events?t=%s HTTP/1.0\r\nHost: 127.0.0.1:%d\r\n\r\n" % (q, port)).encode())
        self.buf = b""
        assert self.wait(lambda b: b": ready\n\n" in b, WAIT), self.buf
        head = self.buf.split(b"\r\n\r\n", 1)[0].decode().lower()
        assert head.startswith("http/1.0 200") and "content-type: text/event-stream" in head, head
        assert "cache-control: no-store" in head, head
        self.buf = self.buf.split(b": ready\n\n", 1)[1]   # what came with it stays

    def wait(self, pred, secs):
        end = time.monotonic() + secs
        while not pred(self.buf):
            left = end - time.monotonic()
            if left <= 0:
                return False
            if select.select([self.s], [], [], min(left, 0.5))[0]:
                data = self.s.recv(65536)
                if not data:
                    return pred(self.buf)
                self.buf += data
        return True

    def close(self):
        self.s.close()


CHANGED = b"event: changed\ndata: changed\n\n"


def refused(port):
    s = socket.socket()
    s.settimeout(3)
    try:
        s.connect(("127.0.0.1", port))
    except OSError:
        return True
    finally:
        s.close()
    return False


def files(home):
    """relative path -> sha256 of every file under home (folders by name), sorted."""
    out = []
    for d, dirs, names in os.walk(home):
        dirs.sort()
        for n in sorted(dirs):
            out.append("dir " + pathlib.Path(os.path.relpath(os.path.join(d, n), home)).as_posix())
        for n in sorted(names):
            p = os.path.join(d, n)
            out.append("file %s %s" % (pathlib.Path(os.path.relpath(p, home)).as_posix(),
                                       hashlib.sha256(open(p, "rb").read()).hexdigest()))
    return out


def load():
    spec = importlib.util.spec_from_file_location("lipok_dashboard", DASH)
    m = importlib.util.module_from_spec(spec)
    sys.modules["lipok_dashboard"] = m
    spec.loader.exec_module(m)
    return m


def ops(home):
    """The state commands a task runs, on `home`: appends, reads, replay, the sessions list, the
    dashboard page; their results with the home's path and the clock taken out, then every file."""
    r = subprocess.run([PY, "-I", os.path.abspath(__file__), "ops", DASH, home, WORK],
                       env=dict(os.environ, LIPOK_HOME=home), stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, timeout=120)
    out = r.stdout.decode("utf-8", "replace").replace("\r\n", "\n")
    assert r.returncode == 0, out
    return out


try:
    if check == "ops":   # (run by ops() in its own process)
        spec = importlib.util.spec_from_file_location("lipok_state", os.path.join(SRC, "lipok_state.py"))
        st = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(st)
        ev = os.path.join(HOME, "projects", "acme-widgets", "tasks", "t1", "events.jsonl")
        for i in range(40):
            st.append_line(ev, json.dumps({"schema": 1, "ts": "2026-12-02T00:00:%02dZ" % i, "event": "item.added",
                                           "task": "t1", "session": "local_wk2", "role": "worker",
                                           "id": str(100 + i), "title": "added %d" % i}, sort_keys=True))
        records, stats = st.read_events(ev)
        print("stats", sorted(stats.items()))
        print("plan", hashlib.sha256(st.dump_plan(st.replay(records, "t1")).encode()).hexdigest())
        homes = (HOME, str(pathlib.Path(HOME)), str(pathlib.Path(HOME)).replace("\\", "/"))
        def clean(s):
            for h in homes:
                s = s.replace(h, "<HOME>")
            return re.sub(r"seen \S+ ago", "seen ? ago", s.replace("\r\n", "\n"))
        for cmd in ([PY, "-I", os.path.join(SRC, "lipok_state.py"), "events", ev],
                    [PY, "-I", os.path.join(SRC, "lipok_state.py"), "sessions"],
                    [PY, "-I", os.path.join(SRC, "lipok_hub.py"), "sessions", "--all"],
                    [PY, "-I", os.path.join(SRC, "lipok_hub.py"), "dashboard", "--html", "--out",
                     os.path.join(WORK, "ops.html")]):
            r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            print("rc", r.returncode, clean(r.stdout.decode("utf-8", "replace")).replace(WORK, "<WORK>")
                  .replace(str(pathlib.Path(WORK)), "<WORK>"))
        m = load()
        print("page", hashlib.sha256(clean(m.render(HOME, 1796000000)).encode()).hexdigest())
        print("\n".join(files(HOME)))

    elif check == "bind":
        p, url, port, tok = start(HOME)
        assert re.fullmatch(r"http://127\.0\.0\.1:[0-9]+/\?t=[A-Za-z0-9_-]{40,}", url), url
        assert req(port, "GET", "/?t=" + tok)[0] == 200
        if os.name != "nt":   # the port file holds the token: owner-only
            assert os.stat(last_pf).st_mode & 0o777 == 0o600, oct(os.stat(last_pf).st_mode)
        others = set()
        def resolve():   # in a thread: the resolver has no timeout of its own
            try:
                for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
                    others.add(info[4][0])
            except OSError:
                pass
        th = threading.Thread(target=resolve, daemon=True)
        th.start()
        th.join(5)
        others = set(others) if not th.is_alive() else set()
        for a in sorted(x for x in others if not x.startswith("127.")):   # this machine's other addresses
            s = socket.socket()
            s.settimeout(3)
            try:
                s.connect((a, port))
                raise AssertionError("reached on " + a)
            except OSError:
                pass
            finally:
                s.close()
        out = finish(p)
        assert out.split("\n")[0] == "DASHBOARD SERVE " + url, out
        assert out.count(tok) == 1, "the token is printed once only: " + out
        m = load()   # the socket itself
        srv = m.Server(m.Handler, "x", HOME, None, None, None)
        try:
            assert srv.socket.getsockname()[0] == "127.0.0.1", srv.socket.getsockname()
            assert srv.server_address[1] > 0
        finally:
            srv.server_close()

    elif check == "token":
        p, url, port, tok = start(HOME)
        for path in ("/", "/?t=", "/?t=wrong", "/?t=" + tok + "x", "/?t=" + tok[:-1], "/?T=" + tok,
                     "/?t=%s&t=%s" % (tok, tok), "/events", "/events?t=bad", "/nope", "/nope?t=bad",
                     "/favicon.ico", "/?x=" + tok):
            st_, h, b = req(port, "GET", path)
            assert st_ == 403, (path, st_)
            assert tok.encode() not in b and h.get("cache-control") == "no-store", (path, h)
        st_, h, b = req(port, "GET", "/?t=" + tok)
        assert st_ == 200, st_
        page = b.decode("utf-8")
        assert h["content-type"] == "text/html; charset=utf-8", h
        assert h["cache-control"] == "no-store" and h["referrer-policy"] == "no-referrer", h
        assert h["x-content-type-options"] == "nosniff" and h["server"] == "lipok-dashboard", h
        assert "Widgets 2.0" in page and tok not in page, "the page, without the token"
        scripts = re.findall(r"<script>(.*?)</script>", page, re.S)
        assert len(scripts) == 1 and page.lower().count("<script") == 1, scripts
        assert 'EventSource("events"+location.search+"&g="+document.documentElement.dataset.g)' in scripts[0]
        assert "location.reload()" in scripts[0] and re.search(r'<html lang="en" data-g="[0-9]+">', page)
        digest = base64.b64encode(hashlib.sha256(scripts[0].encode()).digest()).decode()
        policy = h["content-security-policy"]
        assert re.search(r"script-src 'sha256-%s'(;|$)" % re.escape(digest), policy), (digest, policy)
        assert "default-src 'none'" in policy and "connect-src 'self'" in policy, policy
        assert "unsafe-inline" not in policy.split("script-src", 1)[1].split(";")[0], policy
        assert policy.endswith("; frame-ancestors 'none'"), policy
        meta = policy[:-len("; frame-ancestors 'none'")]
        assert '<meta http-equiv="Content-Security-Policy" content="%s">' % meta in page, "meta = header"
        st_, h, b = req(port, "HEAD", "/?t=" + tok)
        assert st_ == 200 and b == b"" and int(h["content-length"]) > 1000, (st_, h)
        st_, h, b = req(port, "HEAD", "/events?t=" + tok)
        assert st_ == 200 and b == b"" and h["content-type"] == "text/event-stream", (st_, h)
        assert req(port, "GET", "/nope?t=" + tok)[0] == 404
        assert req(port, "GET", "/?t=" + urllib.parse.quote(tok) + "&other=1")[0] == 200
        for g in ("%C2%B2", "x", "-1", "9" * 40):   # an odd generation: the stream still starts
            c = Stream(port, tok, g)
            c.close()
        out = finish(p)
        assert out.count(tok) == 1, "nothing logs a request: " + out

    elif check == "host":
        p, url, port, tok = start(HOME)
        q = "/?t=" + tok
        other = port + 1 if port < 65535 else port - 1
        for host in ("evil.example:%d" % port, "evil.example", "127.0.0.1:%d" % other, "127.0.0.1",
                     "localhost", "LOCALHOST:%d" % port, "127.0.0.1.nip.io:%d" % port, "[::1]:%d" % port, ""):
            st_ = req(port, "GET", q, host=host)[0]
            assert st_ == 400, (host, st_)
        assert req(port, "GET", q, host=False)[0] == 400, "no Host"
        assert req(port, "GET", q, extra=[("Host", "127.0.0.1:%d" % port)])[0] == 400, "two Host headers"
        assert req(port, "GET", "/events" + q[1:], host="evil.example:%d" % port)[0] == 400
        assert req(port, "POST", q, host="evil.example:%d" % port)[0] == 400
        assert req(port, "GET", q, host="localhost:%d" % port)[0] == 200
        assert req(port, "GET", q, host="127.0.0.1:%d" % port)[0] == 200
        finish(p)

    elif check == "method":
        p, url, port, tok = start(HOME)
        for m_ in ("POST", "PUT", "DELETE", "PATCH", "OPTIONS", "TRACE", "PROPFIND", "CONNECT"):
            st_, h, b = req(port, m_, "/?t=" + tok)
            assert st_ == 405 and h.get("allow") == "GET, HEAD", (m_, st_, h)
            assert req(port, m_, "/")[0] == 403, m_
        assert req(port, "POST", "/events?t=" + tok)[0] == 405
        finish(p)

    elif check == "sse":   # HOME is this check's own copy
        t1 = os.path.join(HOME, "projects", "acme-widgets", "tasks", "t1")
        for d in ("chunks/K1/notes", "chunks/K1/work/x", "chunks/K1/reports"):
            os.makedirs(os.path.join(t1, d))
        os.makedirs(os.path.join(HOME, "hub"))
        before = set(files(HOME))
        p, url, port, tok = start(HOME)
        # a change between building a page and opening its stream is still sent
        page = req(port, "GET", "/?t=" + tok)[2].decode()
        g = re.search(r'data-g="([0-9]+)"', page).group(1)
        time.sleep(2.5)   # the watch thread runs meanwhile with no stream open: it keeps its last look
        open(os.path.join(t1, "events.jsonl"), "a").write("\n")
        late = Stream(port, tok, g)
        assert late.wait(lambda b: CHANGED in b, 10), "a change before the stream was lost: %r" % late.buf
        late.close()
        g = re.search(r'data-g="([0-9]+)"', req(port, "GET", "/?t=" + tok)[2].decode()).group(1)
        quiet_ = Stream(port, tok, g)   # nothing since that page: no changed
        assert not quiet_.wait(lambda b: CHANGED in b, 2), "changed without a change: %r" % quiet_.buf
        quiet_.close()
        s = Stream(port, tok)
        # unwatched: a chunk's notes and work, a file beside the projects
        open(os.path.join(t1, "chunks/K1/notes/n.md"), "w").write("note\n")
        open(os.path.join(t1, "chunks/K1/work/x/run.txt"), "w").write("run\n")
        open(os.path.join(WORK, "outside.txt"), "w").write("x\n")
        assert not s.wait(lambda b: CHANGED in b, 3), "changed after an unwatched write: %r" % s.buf
        made = {"file projects/acme-widgets/tasks/t1/chunks/K1/notes/n.md",
                "file projects/acme-widgets/tasks/t1/chunks/K1/work/x/run.txt"}
        took = []
        for what, act in (
                ("events.jsonl", lambda: open(os.path.join(t1, "events.jsonl"), "a").write("\n")),
                ("a session file", lambda: open(os.path.join(HOME, "sessions", "local_new.json"), "w").write("{}")),
                ("hub/machine.json", lambda: open(os.path.join(HOME, "hub", "machine.json"), "w").write("{}")),
                ("a report", lambda: open(os.path.join(t1, "chunks/K1/reports/r.md"), "w").write("STATUS: WORKING\n")),
                ("plan.json removed", lambda: os.remove(os.path.join(t1, "plan.json")))):
            s.buf = b""
            t0 = time.monotonic()
            act()
            assert s.wait(lambda b: CHANGED in b, 10), "no changed after %s: %r" % (what, s.buf)
            took.append(time.monotonic() - t0)
        made |= {"file sessions/local_new.json", "file hub/machine.json", "file projects/acme-widgets/tasks/t1/chunks/K1/reports/r.md"}
        assert req(port, "GET", "/?t=" + tok)[0] == 200
        snap = files(HOME)
        time.sleep(1.5)   # the server keeps looking; it writes nothing
        assert files(HOME) == snap, "the home changed while the server ran"
        s.close()
        finish(p)
        after = set(files(HOME))
        new = {x.rsplit(" ", 1)[0] if x.startswith("file") else x for x in after - before}
        assert {x for x in new if not x.startswith("file projects/acme-widgets/tasks/t1/events.jsonl")} == made, sorted(new)
        print("sse: changed after %s s" % ", ".join("%.1f" % x for x in took), file=sys.stderr)

    elif check == "idle":
        p, url, port, tok = start(HOME, "--idle-sec", "2")
        s = Stream(port, tok)
        time.sleep(4.5)
        assert p.poll() is None, "stopped with a stream open: " + finish(p, kill=False)
        s.close()
        t0 = time.monotonic()
        try:
            p.wait(WAIT)
        except subprocess.TimeoutExpired:
            raise AssertionError("not stopped %ds after the last client" % WAIT)
        out = finish(p, kill=False)
        lines = out.strip().split("\n")
        assert p.returncode == 0 and lines == ["DASHBOARD SERVE " + url, "DASHBOARD STOPPED idle"], (p.returncode, out)
        assert refused(port), "still answers after the stop"
        assert not os.path.exists(last_pf), "the port file stays after the stop"
        p2, url2, port2, tok2 = start(HOME, "--idle-sec", "1")   # no client at all
        t1_ = time.monotonic()
        p2.wait(WAIT)
        out2 = finish(p2, kill=False)
        assert p2.returncode == 0 and out2.strip().split("\n")[-1] == "DASHBOARD STOPPED idle", out2
        assert time.monotonic() - t1_ < 10 and tok2 != tok
        print("idle: stopped %.1fs after its last client" % (time.monotonic() - t0), file=sys.stderr)

    elif check == "interrupt":
        m = load()
        assert m.IDLE_MIN == 30 and m.parse(["--serve"])["--idle-min"] is None
        assert m.parse(["--serve", "--idle-min", "1"])["--idle-min"] == 1
        class Clock:   # the main loop's third look at the idle clock is a Ctrl-C
            n = 0
            def __getattr__(self, k):
                return getattr(time, k)
            def sleep(self, secs):
                Clock.n += 1
                if Clock.n == 3:
                    raise KeyboardInterrupt
                time.sleep(secs)
        m.time = Clock()
        os.environ["LIPOK_HOME"] = HOME
        pf = os.path.join(WORK, "port-interrupt.txt")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = m.main(["lipok_dashboard.py", "--serve", "--port-file", pf])
        lines = buf.getvalue().strip().split("\n")
        url = lines[0][len("DASHBOARD SERVE "):]
        assert not os.path.exists(pf), "the port file stays after Ctrl-C"
        assert rc == 0 and lines == ["DASHBOARD SERVE " + url, "DASHBOARD STOPPED interrupt"], (rc, lines)
        assert refused(urllib.parse.urlsplit(url).port), "still answers after Ctrl-C"
        if os.name != "nt":   # a real SIGINT (Windows has no console signal to send a child here)
            p, url, port, tok = start(HOME)
            p.send_signal(signal.SIGINT)
            p.wait(WAIT)
            out = finish(p, kill=False)
            assert p.returncode == 0 and out.strip().split("\n")[-1] == "DASHBOARD STOPPED interrupt", out

    elif check == "cache":   # HOME is this check's own copy
        m = load()
        spec = importlib.util.spec_from_file_location("lipok_state_t", os.path.join(SRC, "lipok_state.py"))
        st = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(st)
        cache = m.Cache(st)
        t1 = os.path.join(HOME, "projects", "acme-widgets", "tasks", "t1")
        ev = os.path.join(t1, "events.jsonl")
        root = os.path.normcase(os.path.abspath(HOME))
        opened = []
        def audit(event, args):   # every file opened under the home
            if event == "open" and isinstance(args[0], (str, os.PathLike)):
                q = os.path.normcase(os.path.abspath(os.fspath(args[0])))
                if q.startswith(root):
                    opened.append(q)
        sys.addaudithook(audit)
        def same(what):
            got, want = cache.read_events(ev), st.read_events(ev)
            assert got == want, "%s: %r != %r" % (what, got[1], want[1])
            return got
        def rec(i, title=None):
            return json.dumps({"schema": 1, "ts": "2026-12-03T00:00:00Z", "event": "item.added", "task": "t1",
                               "session": "local_wk2", "role": "worker", "id": str(1000 + i),
                               "title": title or "big %d" % i}, sort_keys=True)
        same("fixtures")   # torn, invalid, other schema, blank: as read_events counts them
        with open(ev, "ab") as f:   # a large log
            f.write("".join(rec(i) + "\n" for i in range(20000)).encode())
        same("large log")
        # unchanged: no file opened by the cache, nor by the watcher's polls
        w = m.Watcher(HOME, cache=cache)
        assert w.poll() is False   # the first look
        del opened[:]
        b0 = cache.bytes_read
        for _ in range(3):
            assert w.poll() is False, "a change without one"
        cache.read_events(ev)
        assert opened == [], "an unchanged poll or read opened %r" % opened
        assert cache.bytes_read == b0, "an unchanged read read bytes"
        # an append: only its bytes are read, the watcher sees it, the page shows it
        line = rec(20001, "fresh-append-7f3") + "\n"
        st.append_line(ev, line[:-1])
        assert w.poll() is True, "the watcher did not see the append"
        b0 = cache.bytes_read
        del opened[:]
        cache.read_events(ev)
        assert cache.bytes_read - b0 == len(line.encode()) + m.GUARD, (cache.bytes_read - b0, len(line))
        assert opened == [os.path.normcase(os.path.abspath(ev))], opened
        same("one append")
        page = m.render(HOME, time.time(), cache=cache)
        assert "title fresh-append-7f3" in page, "the page lacks the appended event"
        del opened[:]
        m.render(HOME, time.time(), cache=cache)
        again = [q for q in opened if q.endswith(("events.jsonl", "plan.json")) or os.sep + "sessions" + os.sep in q]
        assert again == [], "a second render read %r" % again
        records = cache.read_events(ev)[0]
        assert cache.replay(records, "t1") is cache.replay(records, "t1"), "replay not kept"
        # torn, then completed; a fragment with a record glued onto it; blank and invalid lines
        frag = rec(20002)[:40]
        with open(ev, "ab") as f:
            f.write(frag.encode())
        assert same("torn")[1]["torn"] == 1
        with open(ev, "ab") as f:
            f.write(rec(20002)[40:].encode() + b"\n")
        assert same("completed")[1]["torn"] == 0
        with open(ev, "ab") as f:
            f.write(frag.encode())
        with open(ev, "ab") as f:
            f.write(rec(20003).encode() + b"\n\n" + b"not json\n" + b'{"schema": 2, "x": 1}\n')
        assert same("glued")[1]["glued"] >= 1
        # changed inside the guard (the last line rewritten in place, then an append): read whole
        size = os.path.getsize(ev)
        with open(ev, "r+b") as f:
            f.seek(size - 10)
            f.write(b"X")
        with open(ev, "ab") as f:
            f.write(rec(20004).encode() + b"\n")
        b0 = cache.bytes_read
        same("rewritten tail")
        assert cache.bytes_read - b0 > os.path.getsize(ev), "not read whole"
        # shrunk: read whole once
        data = open(ev, "rb").read()
        with open(ev, "wb") as f:
            f.write(data[:data.index(b"\n", 1000) + 1])
        b0 = cache.bytes_read
        same("shrunk")
        assert cache.bytes_read - b0 == os.path.getsize(ev)
        # replaced by a longer file (another inode): read whole
        tmp = ev + ".new"
        with open(tmp, "wb") as f:
            f.write(data + rec(20005).encode() + b"\n")
        os.replace(tmp, ev)
        b0 = cache.bytes_read
        same("replaced")
        assert cache.bytes_read - b0 == os.path.getsize(ev)
        # the bounded watched set: a quiet task (old files, no open session) is looked at on every
        # COLD_EVERY-th poll only; a busy one (t1, just written) on every poll, as above
        t2 = os.path.join(HOME, "projects", "o-r", "tasks", "t2")
        os.makedirs(t2)
        e2 = os.path.join(t2, "events.jsonl")
        old = time.time() - 3 * 86400
        def quiet_append():   # an append that leaves the file's time old
            with open(e2, "a") as f:
                f.write("{}\n")
            os.utime(e2, (old, old))
        quiet_append()
        m.COLD_EVERY = 5
        w = m.Watcher(HOME, cache=cache)
        w.poll()   # tick 1 looks at every task
        seen = []
        for tick in range(2, 11):
            if tick == 3:
                quiet_append()
            s0 = w.stats
            seen.append((tick, w.poll(), w.stats - s0))
        assert [t for t, c, _ in seen if c] == [5], seen   # the change waits for the 5th poll
        cost = {t: n for t, _, n in seen}
        assert cost[4] < cost[5] and cost[9] < cost[10], seen   # a skipped task is not stat'ed
        # an open session names it: then it is looked at on every poll
        open(os.path.join(HOME, "sessions", "local_t2.json"), "w").write(json.dumps({
            "schema": 1, "id": "local_t2", "role": "worker", "project": "o/r", "task": "t2",
            "lane": None, "folder": "/x", "registered": "2026-12-01T00:00:00Z",
            "last_seen": "2026-12-01T00:00:00Z", "ended": None}))
        assert w.poll() is True   # the new session file
        quiet_append()
        assert w.poll() is True, "a task an open session names is looked at every poll"
        print("cache: stats per poll %s" % [n for _, _, n in seen], file=sys.stderr)

    elif check == "via-hub":
        hub = os.path.join(SRC, "lipok_hub.py")
        p, url, port, tok = start(HOME, via=[PY, "-I", hub, "dashboard"])
        st_, h, b = req(port, "GET", "/?t=" + tok)
        assert st_ == 200 and b"Widgets 2.0" in b, st_
        assert req(port, "GET", "/")[0] == 403
        finish(p)
        p, url, port, tok = start(HOME, "--task", "t9", via=[PY, "-I", os.path.join(SRC, "lipok.py"), "hub", "dashboard"])
        st_, h, b = req(port, "GET", "/?t=" + tok)
        assert st_ == 200 and b"Widgets 2.0" not in b and b"no project with a task" in b, st_
        finish(p)

    elif check == "unaffected":   # HOME is a base home, copied per mode
        def fresh(mode):
            h = os.path.join(WORK, "home-" + mode)
            shutil.copytree(HOME, h)
            return h
        h = fresh("none")
        want = ops(h)
        results = {}
        # running: a page open on it (its stream watching) while the commands run
        h = fresh("running")
        before = files(h)
        p, url, port, tok = start(h)
        s = Stream(port, tok)
        assert req(port, "GET", "/?t=" + tok)[0] == 200
        results["running"] = ops(h)
        assert s.wait(lambda b: CHANGED in b, 10), "the server did not see the commands"
        assert req(port, "GET", "/?t=" + tok)[0] == 200
        s.close()
        finish(p)
        assert [x for x in results["running"].split("\n") if x.startswith(("file ", "dir "))] == files(h), "the home changed after the commands"
        # killed hard (its own handle) while a stream is open, then the commands
        h = fresh("killed")
        p, url, port, tok = start(h)
        s = Stream(port, tok)
        p.kill()
        finish(p, kill=False)
        s.close()
        assert files(h) == before, "a killed server left something"
        results["killed"] = ops(h)
        # stopped by itself (idle), then the commands
        h = fresh("stopped")
        p, url, port, tok = start(h, "--idle-sec", "1")
        assert req(port, "GET", "/?t=" + tok)[0] == 200
        p.wait(WAIT)
        assert finish(p, kill=False).strip().endswith("DASHBOARD STOPPED idle")
        assert files(h) == before, "a stopped server left something"
        results["stopped"] = ops(h)
        for mode, got in results.items():
            if got != want:
                a, b = want.split("\n"), got.split("\n")
                i = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
                raise AssertionError("%s differs at line %d: %r != %r" % (mode, i, a[i:i + 1], b[i:i + 1]))
        assert "file projects/acme-widgets/tasks/t1/events.jsonl" in want and "rc 0 EVENTS" in want, want
    else:
        raise SystemExit("unknown check " + check)
finally:
    for p in procs:   # every server this check started, by its own handle, whatever happened
        if p.poll() is None:
            p.kill()
            p.wait(WAIT)
if check != "ops":
    print("OK")
PYEOF
SV=(python -I "$T/serve.py")
SD="$T/a b/lipok_dashboard.py"
SH="$T/serve"; mkdir -p "$SH/work" "$SH/sse" "$SH/unaffected"; cp -R "$FX" "$SH/home"; cp -R "$FX" "$SH/sse/home"
before=$(snap "$SH/home")
t serve-bind 0 "OK" -- "${SV[@]}" bind "$SD" "$SH/home" "$SH/work"
t serve-token 0 "OK" -- "${SV[@]}" token "$SD" "$SH/home" "$SH/work"
t serve-host 0 "OK" -- "${SV[@]}" host "$SD" "$SH/home" "$SH/work"
t serve-method 0 "OK" -- "${SV[@]}" method "$SD" "$SH/home" "$SH/work"
t serve-idle 0 "OK" -- "${SV[@]}" idle "$SD" "$SH/home" "$SH/work"
t serve-interrupt 0 "OK" -- "${SV[@]}" interrupt "$SD" "$SH/home" "$SH/work"
t serve-via-hub 0 "OK" -- "${SV[@]}" via-hub "$SD" "$SH/home" "$SH/work"
t serve-home-unchanged 0 "" -- test "$before" = "$(snap "$SH/home")"
t serve-sse 0 "OK" -- "${SV[@]}" sse "$SD" "$SH/sse/home" "$SH/work"
mkdir -p "$SH/cache"; cp -R "$FX" "$SH/cache/home"
t serve-cache 0 "OK" -- "${SV[@]}" cache "$SD" "$SH/cache/home" "$SH/work"
t serve-unaffected 0 "OK" -- "${SV[@]}" unaffected "$SD" "$SH/home" "$SH/unaffected"
dp serve-port-in-home 4 "REFUSED --port-file $SH/home/p.txt is inside $SH/home: the dashboard writes nothing there" "$SH/home" -- "${D[@]}" --serve --port-file "$SH/home/p.txt"
dp serve-port-folder 4 "REFUSED --port-file $SH/work is a folder" "$SH/home" -- "${D[@]}" --serve --port-file "$SH/work"
dp serve-port-nodir 1 "ERROR cannot write $SH/work/nodir/p.txt: *" "$SH/home" -- "${D[@]}" --serve --port-file "$SH/work/nodir/p.txt"
t serve-home-unchanged-2 0 "" -- test "$before" = "$(snap "$SH/home")"

# --- the module: no lipok module imported at import time; render() is the page ------------------
cat > "$T/mod.py" <<'PYEOF'
import ast, importlib.util, sys, time
sys.dont_write_bytecode = True
path, home = sys.argv[1], sys.argv[2]
for node in ast.parse(open(path, encoding="utf-8").read()).body:
    names = [a.name for a in node.names] if isinstance(node, ast.Import) else \
        [node.module or ""] if isinstance(node, ast.ImportFrom) else []
    assert not any(n.startswith("lipok") for n in names), names
spec = importlib.util.spec_from_file_location("lipok_dashboard", path)
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
assert not any(k.startswith("lipok_") for k in sys.modules if k != "lipok_dashboard"), sorted(sys.modules)
page = m.render(home, time.time())
assert page.startswith("<!doctype html>") and "Widgets 2.0" in page and page.endswith("</html>\n")
assert "lipok_state" in sys.modules and "lipok_hub" in sys.modules   # loaded by path when rendering
print("OK")
PYEOF
t module 0 "OK" -- python -I "$T/mod.py" "$T/a b/lipok_dashboard.py" "$K/home"

echo "dashboard tests: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" = 0 ]
