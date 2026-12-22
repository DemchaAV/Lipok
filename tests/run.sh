#!/usr/bin/env bash
# Tests for lipok.py and the watch scripts. Usage: bash tests/run.sh <path to lipok.py> <test dir>
# On Windows give lipok.py in drive-letter form (`cygpath -w`), and a test dir that no link leads to
# (gc-job compares `pwd -W` with the path it was given). The test dir is created if missing. A used
# one is cleared of this script's own paths first; a non-empty folder without the marker .lipok-tests (never used by this script) is refused.
set -u
# A second safety net under the check-only exit below: a run nested more than one deep stops at
# once, so even with that exit broken the script never starts itself without end.
case "${LIPOK_RUNSH_DEPTH:-0}" in *[!0-9]*) LIPOK_RUNSH_DEPTH=0 ;; esac
[ "${LIPOK_RUNSH_DEPTH:-0}" -ge 2 ] && { echo "refusing: run.sh nested too deep" >&2; exit 4; }
export LIPOK_RUNSH_DEPTH=$(( ${LIPOK_RUNSH_DEPTH:-0} + 1 ))
PY="${1:-}"; T="${2:-}"
if [ -z "$PY" ] || [ -z "$T" ]; then echo "usage: bash tests/run.sh <path to lipok.py> <test dir>" >&2; exit 2; fi
MARK="$T/.lipok-tests"
if [ -d "$T" ] && [ ! -e "$MARK" ] && [ -n "$(ls -A "$T")" ]; then
  echo "refusing: $T is not empty and is not a test folder (no .lipok-tests); pass an empty or new folder" >&2; exit 2
fi
# A rerun starts clean: every path this script creates directly in the test dir is removed by
# its literal name (test reset-covers-all keeps the list complete); nothing else is touched.
OWNED="cp cut dest-node dest-sh fakebin foreign gate.txt gf.txt gr home hub lr nope.txt nopy nowhere pkg profile.bak profile.bak2 proj report.md"
# only plain names (letters, digits, . _ -; never . or ..): nothing can reach outside the test dir
case " $OWNED " in *" . "*|*" .. "*|*[!" "A-Za-z0-9._-]*) echo "bad OWNED entry in run.sh" >&2; exit 2 ;; esac
# The checks above are tested by running this script on itself. Such a nested run sets
# LIPOK_RUNSH_CHECK_ONLY=1 and stops here with exit 3, before anything is created, removed or
# tested, so a broken check fails its test instead of starting the whole suite again.
if [ -n "${LIPOK_RUNSH_CHECK_ONLY:-}" ]; then echo "check only: $T accepted" >&2; exit 3; fi
mkdir -p "$T" && : > "$MARK" || exit 2
for n in $OWNED; do rm -rf "${T:?}/$n" || { echo "cannot clear $T/$n (a process from an earlier run may still hold it)" >&2; exit 2; }; done
export LIPOK_HOME="$T/home"; mkdir -p "$LIPOK_HOME/projects/o-r"
cat > "$LIPOK_HOME/projects/o-r/project.json" <<'J'
{"repo":"o/r","main_checkout":"C:/x","base_branch":"main","gate":"g","quiet_window_min":30,
 "author":{"name":"n","email":"e@x"},"progress_window_h":2,"max_attempts":3}
J
A="python -I $PY"
PASS=0; FAIL=0
t() { # t <name> <expected exit> <expected substring> -- cmd...
  local name="$1" ex="$2" sub="$3"; shift 4
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" = "$ex" ] && { [ -z "$sub" ] || printf '%s' "$out" | grep -qF -- "$sub"; }; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $name: rc=$rc out=$out"; fi
}
t profile 0 "PROFILE OK" -- $A profile --repo o/r
t hier-refused 4 "only the flat" -- $A task-new --repo o/r --title x --scheme hierarchical
t task-new 0 "TASK t1" -- $A task-new --repo o/r --title "Café chat" --lanes 2
TD="$LIPOK_HOME/projects/o-r/tasks/t1"; L="$TD/lanes/1/state.md"
t lane-fields 0 "chunk-status: none" -- $A show "$L"
t chunk 0 "CHUNK-KEY t1/L1/K1" -- $A chunk "$L" --chunk K1
LS="$TD/chunks/K1/lane-state.md"
t chunk-again 4 "REFUSED lane chunk" -- $A chunk "$L" --chunk K2
t chunk-on-item 2 "Manager's lanes" -- $A chunk "$LS" --chunk K3
t item-on-lane 2 "lane-state.md" -- $A item "$L" --chunk K1 --slug a --item "x"
t item-wrong-chunk 4 "not K2" -- $A item "$LS" --chunk K2 --slug a --item "x"
t item 0 "KEY t1/L1/K1/a#1" -- $A item "$LS" --chunk K1 --slug a --item "1 Item"
t item-busy 4 "REFUSED lane item" -- $A item "$LS" --chunk K1 --slug b --item "y"
t bump 0 "KEY t1/L1/K1/a#2" -- $A bump "$LS"
t set-item-unknown 4 "unknown keys: chunk-status" -- $A set "$LS" chunk-status=WORKING
t set-item-turn 0 "SET turn=" -- $A set "$LS" turn=2026-11-11T00:00:00Z
t set-lane-unknown 4 "unknown keys: turn" -- $A set "$L" turn=x
t set-lane-legacy 0 "SET status=" -- $A set "$L" status=x
t set-lane-status 0 "SET chunk-status=WORKING" -- $A set "$L" chunk-status=WORKING
t stall-ok 0 "STALL OK" -- $A stall-check "$L" --repo o/r
$A set "$L" progress-line=2026-01-01T00:00:00Z >/dev/null
t stall-quiet 0 "STALL QUIET" -- $A stall-check "$L" --repo o/r
$A set "$L" "progress-line=$(date -u +%FT%TZ)" >/dev/null
$A bump "$LS" >/dev/null; $A bump "$LS" >/dev/null
t stall-loop 0 "STALL LOOP t1/L1/K1/a#4" -- $A stall-check "$L" --repo o/r
t stall-loop-flag 0 "STALL OK" -- $A stall-check "$L" --max-attempts 9
$A set "$L" paused=yes >/dev/null
t stall-idle 0 "STALL IDLE" -- $A stall-check "$L" --repo o/r
$A set "$L" paused=no >/dev/null
t stall-watch-trips 0 "STALL LOOP" -- $A stall-check "$L" --repo o/r --watch --every 1 --hours 0.01
t stall-watch-times-out 0 "STALL OK after" -- $A stall-check "$L" --max-attempts 9 --watch --every 1 --hours 0.0005
$A set "$L" chunk-status=DONE >/dev/null
t chunk-after-done 0 "CHUNK-KEY t1/L1/K2" -- $A chunk "$L" --chunk K2
LS2="$TD/chunks/K2/lane-state.md"
$A set "$L" chunk-status=WORKING >/dev/null
$A item "$LS2" --chunk K2 --slug b --item "2 Item" >/dev/null
t item-no-manager-fields 0 "absent" -- bash -c "grep -q 'death-turn\|pending' '$LS2' && echo present || echo absent"
for i in 1 2 3; do $A bump "$LS2" >/dev/null; done
t loop-k2 0 "STALL LOOP t1/L1/K2/b#4" -- $A stall-check "$L" --repo o/r
$A set "$L" "loop-ack=t1/L1/K2/b#4" >/dev/null
t loop-acked 0 "STALL OK" -- $A stall-check "$L" --repo o/r
$A set "$L" "loop-ack=t1/L1/K1/a#9" >/dev/null
t loop-ack-other-item 0 "STALL LOOP" -- $A stall-check "$L" --repo o/r
$A set "$L" "loop-ack=t1/L1/K2/b#4" >/dev/null
$A set "$L" progress-line=2026-01-01T00:00:00Z "last-line=$(date -u +%FT%TZ)" >/dev/null
t progress-not-last-line 0 "STALL QUIET" -- $A stall-check "$L" --repo o/r
$A set "$L" pr=5 pr-status=READY >/dev/null
t idle-ready 0 "STALL IDLE PR #5 READY" -- $A stall-check "$L" --repo o/r
$A set "$L" pr-status=none chunk-status=PLAN >/dev/null
t idle-plan 0 "STALL IDLE chunk-status=PLAN" -- $A stall-check "$L" --repo o/r

# verify-pr with a fake gh
HERE=$(cd "$(dirname "$0")" && (pwd -W 2>/dev/null || pwd))   # Windows python needs C:/… not /c/…
export LIPOK_GH="python -I $HERE/fakegh.py"
G="$T/gate.txt"; printf 'step ok\nGATE PASS\n' > "$G"
R="$T/report.md"
mk() { cat > "$R" <<EOF
STATUS: ${1:-REVIEWED}
KEY: t1/L1/K1/a#1
BRANCH: feat/x   HEAD: ${2:-abc1234}
TESTS: run ${3:-12}, failed 0
SABOTAGES: caught ${4:-3} of 3
REVIEW: rounds 2, open majors ${5:-0}
BOTS: answered 1 of 1
GATE: ${6:-$G}
---
user block
---
${7:-PLAN-NOTE}: what the PR does
EOF
}
mk; t vp-good 0 "VERIFY OK 7 abc1234" -- env FAKE_GH_CASE=good $A verify-pr 7 --repo o/r --report "$R" --area "src/*,docs/*"
t vp-draft 4 "PR is a draft" -- env FAKE_GH_CASE=draft $A verify-pr 7 --repo o/r --report "$R"
t vp-cifail 4 "CI failing: build" -- env FAKE_GH_CASE=cifail $A verify-pr 7 --repo o/r --report "$R"
t vp-pending 4 "CI pending: lint" -- env FAKE_GH_CASE=pending $A verify-pr 7 --repo o/r --report "$R"
t vp-nochecks 4 "no CI checks" -- env FAKE_GH_CASE=nochecks $A verify-pr 7 --repo o/r --report "$R"
t vp-threads 4 "1 unresolved review thread" -- env FAKE_GH_CASE=threads $A verify-pr 7 --repo o/r --report "$R"
t vp-outside 4 "outside the chunk's area: other/y.js" -- env FAKE_GH_CASE=outside $A verify-pr 7 --repo o/r --report "$R" --area "src/*,docs/*"
mk REVIEWED 9999999; t vp-head 4 "report HEAD 9999999 is not the PR head" -- $A verify-pr 7 --repo o/r --report "$R"
mk WORKING; t vp-status 4 "not REVIEWED" -- $A verify-pr 7 --repo o/r --report "$R"
mk REVIEWED abc1234 0; t vp-zero-tests 4 "tests run 0" -- $A verify-pr 7 --repo o/r --report "$R"
mk REVIEWED abc1234 12 2; t vp-sabotage 4 "sabotages caught 2 of 3" -- $A verify-pr 7 --repo o/r --report "$R"
mk REVIEWED abc1234 12 3 1; t vp-majors 4 "open Blocker/Critical/Major 1" -- $A verify-pr 7 --repo o/r --report "$R"
mk REVIEWED abc1234 12 3 0 "$T/nope.txt"; t vp-gate-missing 4 "does not exist" -- $A verify-pr 7 --repo o/r --report "$R"
printf 'GATE FAIL: tests\n' > "$T/gf.txt"; mk REVIEWED abc1234 12 3 0 "$T/gf.txt"; t vp-gate-fail 4 "not GATE PASS" -- $A verify-pr 7 --repo o/r --report "$R"
mk REVIEWED abc1234 12 3 0 "$G" note; t vp-note-missing 4 "report has no 'PLAN-NOTE:" -- $A verify-pr 7 --repo o/r --report "$R"
mk; touch -d '2025-01-01' "$G"; t vp-gate-stale 4 "before the head commit" -- $A verify-pr 7 --repo o/r --report "$R"
touch "$G"

# --- pilot fixes (2026-11-12) ---
# required checks: a registered-but-absent required check fails verify-pr (finding 2)
P="$LIPOK_HOME/projects/o-r/project.json"; cp "$P" "$T/profile.bak"
python -I -c "import json,sys;p=sys.argv[1];d=json.load(open(p));d['required_checks']=['build','deploy'];json.dump(d,open(p,'w'))" "$P"
t rc-list 0 "deploy" -- $A required-checks --repo o/r
mk; t vp-required-missing 4 "required check not registered: deploy" -- env FAKE_GH_CASE=good $A verify-pr 7 --repo o/r --report "$R"
python -I -c "import json,sys;p=sys.argv[1];d=json.load(open(p));d['required_checks']='build';json.dump(d,open(p,'w'))" "$P"
t rc-bad-profile 4 "required_checks (a list" -- $A profile --repo o/r
cp "$T/profile.bak" "$P"
t rc-none 0 "lines=0" -- bash -c "echo lines=\$($A required-checks --repo o/r | wc -l)"
# verify-pr --lane: OK opens the merge wait, FAIL marks REDIRECTED
$A set "$L" chunk-status=WORKING pr=none pr-status=none >/dev/null
$A set "$LS2" status=REVIEWED >/dev/null; sed -i "s|^KEY: .*|KEY: $($A get "$LS2" key | tr -d '\r')|" "$R"   # the lane guard
t vp-lane-fail 4 "VERIFY FAIL" -- env FAKE_GH_CASE=draft $A verify-pr 7 --repo o/r --report "$R" --lane "$L"
t vp-lane-fail-state 0 "REDIRECTED" -- $A get "$L" pr-status
t vp-lane-ok 0 "VERIFY OK 7" -- env FAKE_GH_CASE=good $A verify-pr 7 --repo o/r --report "$R" --lane "$L"
t vp-lane-ok-state 0 "merge" -- $A get "$L" wait-kind
t vp-lane-ok-pr 0 "READY" -- $A get "$L" pr-status
t vp-lane-on-item 2 "Manager's lanes" -- $A verify-pr 7 --repo o/r --report "$R" --lane "$LS2"
# book: refuses an open PR, books a merged one with its merge wait, then says already booked
t book-open 4 "NOT MERGED 7 OPEN" -- env FAKE_GH_CASE=good $A book "$L" 7 --repo o/r
$A set "$L" wait-since=2026-01-01T00:00:00Z >/dev/null
t book-merged 0 "BOOKED 7 fedcba9 2026-01-01 waited 150m" -- env FAKE_GH_CASE=merged $A book "$L" 7 --repo o/r
t book-wait-sum 0 "150" -- $A get "$L" merge-wait-min
t book-cleared 0 "none" -- $A get "$L" wait-kind
t book-again 0 "ALREADY BOOKED 7" -- env FAKE_GH_CASE=merged $A book "$L" 7 --repo o/r
# line: stamps progress-line on progress lines only, catches late lines, times decisions (findings 6, 7)
$A set "$L" progress-line=2026-01-01T00:00:00Z last-line=2026-01-01T00:00:00Z death-turn=x >/dev/null
CUR=$($A get "$LS2" key)
t line-alive 0 "LINE ALIVE" -- $A line "$L" ALIVE "$CUR"
t line-alive-no-progress 0 "2026-01-01T00:00:00Z" -- $A get "$L" progress-line
t line-alive-death 0 "none" -- $A get "$L" death-turn
t line-merged 0 "LINE MERGED" -- $A line "$L" MERGED "t1/L1/K2/b#1"
t line-merged-progress 0 "$(date -u +%Y-%m-%d)" -- $A get "$L" progress-line
t line-late-chunk 4 "LATE PLAN t1/L1/K1" -- $A line "$L" PLAN t1/L1/K1
t line-late-item 4 "LATE READY t1/L1/K2/b#1" -- $A line "$L" READY "t1/L1/K2/b#1"
t line-late-logged 0 "LATE  READY" -- cat "$TD/lanes/1/events.log"
t line-bad-type 2 "TYPE must be" -- $A line "$L" HELLO
t line-decision 0 "LINE DECISION" -- $A line "$L" DECISION "$CUR"
t line-decision-wait 0 "decision" -- $A get "$L" wait-kind
$A set "$L" wait-since=2026-01-01T00:00:00Z >/dev/null
t line-answered 0 "ANSWERED after" -- $A line "$L" ANSWERED
t line-answered-sum 0 "decision-wait-min" -- bash -c "grep -E '^decision-wait-min: [1-9][0-9]*$' '$L'"
t line-answered-none 0 "no decision wait open" -- $A line "$L" ANSWERED
# planned attempts: batches the plan declares are not a loop (finding 1)
$A set "$L" loop-ack=none chunk-status=WORKING pr-status=none "progress-line=$(date -u +%FT%TZ)" >/dev/null
$A set "$LS2" status=DROPPED >/dev/null
t item-attempts-bad 2 "--attempts must be" -- $A item "$LS2" --chunk K2 --slug c --item "3 Item" --attempts 0
t item-attempts 0 "KEY t1/L1/K2/c#1" -- $A item "$LS2" --chunk K2 --slug c --item "3 Item" --attempts 4
for i in 1 2 3 4 5; do $A bump "$LS2" >/dev/null; done   # attempt 6 = 4 planned + 2 retries
t planned-not-loop 0 "STALL OK" -- $A stall-check "$L" --repo o/r
$A bump "$LS2" >/dev/null                                 # attempt 7 > 3 + 4 - 1
t planned-loop 0 "STALL LOOP t1/L1/K2/c#7 attempt=7 planned=4" -- $A stall-check "$L" --repo o/r
$A set "$L" "loop-ack=t1/L1/K2/c#7" >/dev/null
for i in 1 2 3; do $A bump "$LS2" >/dev/null; done
t planned-acked-ok 0 "STALL OK" -- $A stall-check "$L" --repo o/r
$A bump "$LS2" >/dev/null
t planned-acked-loop 0 "STALL LOOP t1/L1/K2/c#11" -- $A stall-check "$L" --repo o/r
$A set "$LS2" status=DROPPED >/dev/null
$A item "$LS2" --chunk K2 --slug d --item "4 Item" >/dev/null
t item-attempts-default 0 "1" -- $A get "$LS2" planned-attempts

# wait-pr.sh with a fake gh on PATH: required checks (finding 3)
SKD=$(dirname "$PY")
FB="$T/fakebin"; mkdir -p "$FB"
cat > "$FB/gh" <<'EOF'
#!/bin/bash
[ -n "${FAKE_WAIT_ERR:-}" ] && printf '%s\n' "$FAKE_WAIT_ERR" >&2
[ -n "${FAKE_WAIT_RC:-}" ] && exit "$FAKE_WAIT_RC"
echo "$FAKE_WAIT_LINE"
EOF
chmod +x "$FB/gh"
FB=$(cygpath -u "$FB" 2>/dev/null || echo "$FB")   # a C:/ path breaks PATH at its colon
W() { PATH="$FB:$PATH" bash "$SKD/wait-pr.sh" "$@"; }
export FAKE_WAIT_LINE="OPEN||abc1234def|1|0|||test"
t wp-green-no-req 0 "CI-GREEN abc1234de" -- W 7 --repo o/r --hours 1 --every 1
t wp-missing 0 "CI-MISSING abc1234de deploy: x" -- W 7 --repo o/r --require "test;deploy: x" --missing-min 0 --hours 1 --every 1
t wp-missing-waits 124 "" -- timeout 4 bash -c "PATH='$FB:'\"\$PATH\" bash '$SKD/wait-pr.sh' 7 --repo o/r --require 'deploy: x' --missing-min 5 --every 1"
export FAKE_WAIT_LINE="OPEN||abc1234def|2|0|||test;deploy: x"
t wp-green-req 0 "CI-GREEN abc1234de" -- W 7 --repo o/r --require "test;deploy: x" --hours 1 --every 1
export FAKE_WAIT_LINE="OPEN||abc1234def|1|0|test||test"
t wp-fail-beats-missing 0 "CI-FAIL abc1234de - test" -- W 7 --repo o/r --require "test;deploy: x" --hours 1 --every 1
t wp-once-missing 0 "missing=[deploy: x]" -- W 7 --repo o/r --require "test;deploy: x" --once
python -I -c "import json,sys;p=sys.argv[1];d=json.load(open(p));d['required_checks']=['test','deploy'];json.dump(d,open(p,'w'))" "$P"
t wp-profile-req 0 "missing=[deploy]" -- env LIPOK_HOME="$LIPOK_HOME" bash -c "PATH='$FB:'\"\$PATH\" bash '$SKD/wait-pr.sh' 7 --repo o/r --once"
# what a successful command prints on stderr is no data: gh 2.106.0 hints there on every read of an
# open PR when an agent runs it, and the hint was read as the PR's state (2026-12-21)
export FAKE_WAIT_ERR="hint: to wait for this pull request, use this instead of polling:
    gh event listen --resource https://github.com/o/r/pull/7"
WT() { PATH="$FB:$PATH" timeout 20 bash "$SKD/wait-pr.sh" 7 --repo o/r --require test --every 1 "$@"; }
export FAKE_WAIT_LINE="OPEN||abc1234def|1|0|||test"
t wp-hint-green 0 "CI-GREEN abc1234de" -- WT
t wp-hint-once 0 "state=OPEN head=abc1234de checks=1" -- WT --once
export FAKE_WAIT_LINE="OPEN||abc1234def|1|0|test||test"
t wp-hint-fail 0 "CI-FAIL abc1234de - test" -- WT
export FAKE_WAIT_LINE="MERGED|fedcba98|abc1234def|1|0|||test"
t wp-hint-merged 0 "MERGED fedcba98" -- WT
export FAKE_WAIT_LINE="CLOSED||abc1234def|1|0|||test"
t wp-hint-closed 0 "CLOSED" -- WT
# a gh that fails still has its error text shown
export FAKE_WAIT_RC=1 FAKE_WAIT_ERR="GraphQL: Could not resolve to a PullRequest with the number of 7."
t wp-gh-error 1 "ERROR GraphQL: Could not resolve to a PullRequest" -- WT
export FAKE_WAIT_ERR="HTTP 502: Bad Gateway"
t wp-gh-error-once 1 "ERROR HTTP 502: Bad Gateway" -- WT --once
unset FAKE_WAIT_RC FAKE_WAIT_ERR
# the same for the python that reads the profile: its stderr is no required check
NOISY="$FB/noisy"; mkdir -p "$NOISY"
printf '#!/bin/bash\necho "noise: from python" >&2\nexec "%s" "$@"\n' "$(command -v python)" > "$NOISY/python"; chmod +x "$NOISY/python"
export FAKE_WAIT_LINE="OPEN||abc1234def|1|0|||test"
t wp-profile-noise 0 "missing=[deploy]" -- env PATH="$NOISY:$FB:$PATH" timeout 20 bash "$SKD/wait-pr.sh" 7 --repo o/r --once
cp "$T/profile.bak" "$P"
unset FAKE_WAIT_LINE

# watch-session.sh: an old transcript does not fire at once on arming (finding 4)
WS="$T/proj/sess"; mkdir -p "$WS"; echo '{"type":"user"}' > "$WS/a.jsonl"; touch -d '-40 minutes' "$WS/a.jsonl"
t ws-armed-window 124 "" -- timeout 5 bash "$SKD/watch-session.sh" "$WS" --quiet-min 30 --wait-dir 0
# usage: who spent the tokens, from transcripts on disk
CP="$T/cp"; rm -rf "$CP"; export LIPOK_PROJECTS_DIR="$CP"
rec() { # rec <file> <id> <out> [<ts>] [<extra text>]
  mkdir -p "$(dirname "$1")"
  printf '{"timestamp":"%s","note":"%s","message":{"id":"%s","usage":{"input_tokens":0,"output_tokens":%s}}}\n' "${4:-2026-11-12T13:00:00Z}" "${5:-}" "$2" "$3" >> "$1"
}
W1="C--x--claude-worktrees-lipok-t1-l1-r1-aaaaaa"
rec "$CP/C--m/m1.jsonl" m1a 100 "" 'o-r\\tasks\\t1'; rec "$CP/C--m/m1.jsonl" m1a 100
rec "$CP/C--m/m1/subagents/r.jsonl" ra 100
rec "$CP/C--m/m2.jsonl" m2a 1000
rec "$CP/C--m/m3.jsonl" m3a 1000 "" "o-r/tasks/t10"
rec "$CP/$W1/w.jsonl" wa 100
rec "$CP/C--x--claude-worktrees-lipok-t1-l1-bbbbbb/o.jsonl" oa 100
rec "$CP/C--x--claude-worktrees-lipok-t10-l1-cccccc/d.jsonl" da 10000
rec "$CP/$W1/w/subagents/e.jsonl" ea 400
rec "$CP/$W1/w/subagents/e.jsonl" eb 9999 2020-01-01T00:00:00Z
$A set "$L" worker-dir=$W1 >/dev/null
U() { $A usage "$TD" --since 2026-11-12T00:00:00Z --until 2026-11-13T00:00:00Z "$@"; }
t usage-manager 0 "manager    turns=2 out=200" -- U --manager 'C:\m'
t usage-worker 0 "worker     turns=2 out=200" -- U --manager 'C:\m'
t usage-exec 0 "executors  turns=1 out=400" -- U --manager 'C:\m'
t usage-coord 0 "COORDINATION 50%" -- U --manager 'C:\m'
t usage-folders 0 "worker folders=2 manager transcripts=1" -- U --manager C--m
t usage-no-manager 0 "manager    not counted" -- U
t usage-no-manager-share 0 "executors  turns=1 out=400 cache-read=0 cache-write=0 in=0 weight=2.0k share=67%" -- U
t usage-file 0 "manager transcripts=1" -- U --manager "$CP/C--m/m2.jsonl"
t usage-missing-file 3 "NO TRANSCRIPT" -- U --manager "$CP/C--m/zz.jsonl"
t usage-no-task 3 "NO TASK" -- $A usage "$T/nowhere"
t usage-args 2 "usage <task folder>" -- $A usage
unset LIPOK_PROJECTS_DIR
# cut-check: parallel chunks must not share files
CUTD="$T/cut"; mkdir -p "$CUTD"
printf '%s\n' src/api/schema.ts src/server/a.ts src/server/b.ts src/web/app.tsx src/web/menu.tsx src/router.ts package.json > "$CUTD/files"
cut() { cat > "$CUTD/c.md"; }
C() { $A cut-check "$CUTD/c.md" --files "$CUTD/files" "$@"; }
cut <<'M'
# Cut
## K1 contract — schema
AREA: src/api/**, src/router.ts
ITEMS: 1
## K2 impl — server
AREA: src/server/**
AFTER: K1
ITEMS: 2, 3
## K3 impl — web
AREA: src/web/**
AFTER: K1
ITEMS: 4
## K4 assembly — switch on
AREA: src/router.ts, src/web/menu.tsx
AFTER: K2, K3
ITEMS: 5
M
t cut-ok 0 "CUT OK lanes=2 (width 2" -- C --max-lanes 3
t cut-waves 0 "WAVES 1: K1 | 2: K2,K3 | 3: K4 — parallel width 2" -- C --max-lanes 3
t cut-capped 0 "CUT OK lanes=1" -- C --max-lanes 1
t cut-files 0 "CHUNK K2 impl wave=2 after=K1 area=src/server/** files=2" -- C --max-lanes 3
sed -i 's|^AREA: src/web/\*\*$|AREA: src/web/**, src/server/b.ts|' "$CUTD/c.md"
t cut-shared-file 4 "K2 and K3 run in parallel and both may change src/server/b.ts" -- C --max-lanes 3
cut <<'M'
## K1 impl — a
AREA: src/new/**
## K2 impl — b
AREA: src/new/x.ts
M
t cut-glob-overlap 4 "areas may overlap: src/new/** ~ src/new/x.ts" -- C
cut <<'M'
## K1 impl — a
AREA: src/server/*.ts
## K2 impl — b
AREA: src/*.css
M
t cut-star-crosses-slash 4 "areas may overlap" -- C
cut <<'M'
## K1 impl — a
AREA: src/one/**
AFTER: K2
ITEMS: 1
## K2 impl — b
AREA: src/two/**
AFTER: K1
ITEMS: 1
## K3 impl — c
AREA: src/three/**
AFTER: K9
## K5 thing — bad kind
M
t cut-cycle 4 "AFTER cycle" -- C
t cut-dup-item 4 "item 1 in K1 and K2" -- C
t cut-bad-after 4 "K3 AFTER K9: no such chunk" -- C
t cut-bad-kind 4 "a chunk heading is" -- C
cut <<'M'
## K1 impl — a
AREA: src/one/**
RESOURCES: emulator
## K2 impl — b
AREA: src/two/**
RESOURCES: emulator
M
t cut-resource-note 0 "NOTE K1 and K2 share emulator" -- C --max-lanes 2
printf '## K1 impl — a
' > "$CUTD/c.md"
t cut-no-area 4 "K1 has no AREA" -- C
printf 'nothing
' > "$CUTD/c.md"
t cut-empty 4 "no chunks" -- C
t cut-args 2 "cut-check <cut.md>" -- $A cut-check
# --- audit fixes (2026-11-15) ---
# cut-check: every way an overlap used to slip through
cut <<'M'
## K1 impl — a
AREA: src/web/**
AREA: src/server/**
## K2 impl — b
AREA: src/web/menu.tsx
M
t cut-two-area-lines 4 "both may change src/web/menu.tsx" -- C --max-lanes 3
cut <<'M'
## K1 impl — a
AREA: src/server/**,
  src/web/**
## K2 impl — b
AREA: src/web/menu.tsx
M
t cut-wrapped-area 4 "both may change src/web/menu.tsx" -- C --max-lanes 3
cut <<'M'
## K1 impl — a
AREA: src/server/**
## K2 impl web part
AREA: src/web/**
M
t cut-bad-heading 4 "a chunk heading is" -- C --max-lanes 3
cut <<'M'
## K1 impl — a
AREA: src/server/**
### K2 impl — b
AREA: src/web/**
M
t cut-h3-heading 4 "a chunk heading is" -- C --max-lanes 3
cut <<'M'
## K1 impl — a
AREA: src/server/**
Some prose about the chunk
DONE WHEN: it works
SEAMS: none
M
t cut-prose-line 4 "not a field of chunk K1" -- C
cut <<'M'
## K1 impl — a
AREA: src/server/
## K2 impl — b
AREA: ./src/web/**
M
t cut-bad-globs 4 "a folder is <folder>/**" -- C
t cut-bad-globs-dot 4 "without ./ or /" -- C
cut <<'M'
## K1 impl — a
AREA: Src/Server/*.ts
## K2 impl — b
AREA: src/server/n*
M
t cut-case-overlap 4 "areas may overlap" -- C --max-lanes 3
cut <<'M'
## K1 impl — a
AREA: src/server/**
DONE WHEN: done
## K2 impl — b
AREA: src/web/**
M
t cut-fields-ok 0 "CUT OK lanes=2" -- C --max-lanes 3
t cut-no-max-lanes-note 0 "NOTE no max_lanes in the profile" -- C

# verify-pr: conflicts, changes requested, case, too many files, a PR with no checks at all
mk
t vp-conflict 4 "conflicts with the base branch" -- env FAKE_GH_CASE=conflict $A verify-pr 7 --repo o/r --report "$R"
t vp-unknown 4 "mergeability unknown" -- env FAKE_GH_CASE=unknown $A verify-pr 7 --repo o/r --report "$R"
t vp-changes 4 "a reviewer requested changes" -- env FAKE_GH_CASE=changes $A verify-pr 7 --repo o/r --report "$R"
t vp-case 4 "outside the chunk's area: SRC/App.js" -- env FAKE_GH_CASE=upper $A verify-pr 7 --repo o/r --report "$R" --area "src/*,docs/*"
t vp-many-files 4 "100+ files" -- env FAKE_GH_CASE=manyfiles $A verify-pr 7 --repo o/r --report "$R"
t vp-no-checks-real 4 "no CI checks registered" -- env FAKE_GH_CASE=nochecks-real $A verify-pr 7 --repo o/r --report "$R"

# book: a lane holding another PR refuses; booked keeps every PR
$A set "$L" pr=9 pr-status=READY >/dev/null
t book-other-pr 4 "the lane holds PR #9" -- env FAKE_GH_CASE=merged $A book "$L" 8 --repo o/r
t book-other-pr-kept 0 "READY" -- $A get "$L" pr-status
$A set "$L" pr=none pr-status=none >/dev/null
t book-second 0 "BOOKED 8" -- env FAKE_GH_CASE=merged $A book "$L" 8 --repo o/r
t book-list 0 "7,8" -- $A get "$L" booked
t book-old-again 0 "ALREADY BOOKED 7" -- env FAKE_GH_CASE=merged $A book "$L" 7 --repo o/r

# set --expect: every pair after it is a condition
$A set "$L" chunk-status=WORKING paused=no >/dev/null
t expect-multi 0 "SET paused=no" -- $A set "$L" paused=no --expect chunk-status=WORKING lane=1
t expect-multi-not-set 0 "1" -- $A get "$L" lane
t expect-multi-refused 4 "expected lane=2" -- $A set "$L" paused=no --expect chunk-status=WORKING lane=2

# times: a stamp without a zone is UTC; an unreadable one does not crash the watch
$A set "$L" chunk-status=WORKING pr-status=none paused=no progress-line=2026-01-01T00:00:00 >/dev/null
t stall-naive-time 0 "STALL QUIET" -- $A stall-check "$L" --repo o/r
$A set "$L" progress-line=yesterday >/dev/null
t stall-bad-time 0 "unreadable stamp" -- $A stall-check "$L" --repo o/r
$A set "$L" wait-kind=decision wait-since=2026-01-01T00:00:00 >/dev/null
t answered-naive-time 0 "ANSWERED after" -- $A line "$L" ANSWERED
$A set "$L" "progress-line=$(date -u +%FT%TZ)" >/dev/null

# locks: the holder carries its repository
t lock-acquire 0 "ACQUIRED db o/r:t1/L1/K1/a#1" -- $A lock acquire db --holder t1/L1/K1/a#1 --repo o/r
t lock-same-holder 0 "already held by this holder" -- $A lock acquire db --holder t1/L1/K1/a#2 --repo o/r
t lock-other-repo 4 "HELD db" -- $A lock acquire db --holder t1/L1/K1/a#1 --repo o/q
t lock-release-other-repo 4 "REFUSED db is held by" -- $A lock release db --holder t1/L1/K1/a#1 --repo o/q
t lock-no-repo 2 "--holder H --repo R" -- $A lock acquire db --holder t1/L1/K1/a#1
t lock-release 0 "RELEASED db" -- $A lock release db --holder t1/L1/K1/a#3 --repo o/r
t lock-free 0 "db: free" -- $A lock show db

# lock run: all or nothing, first come first served, released whatever happens
ok() { local name="$1"; shift; if "$@"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $name"; fi; }
hardkill() { # kill -9 a process (and on Linux its children, found before the kill)
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) taskkill //F //T //PID "$1" >/dev/null 2>&1 ;;
    *) local kids; kids=$(pgrep -P "$1" 2>/dev/null); kill -9 "$1"; [ -n "$kids" ] && kill -9 $kids 2>/dev/null ;;
  esac; return 0
}
waitfile() { for i in $(seq 150); do [ -s "$1" ] && return 0; sleep 0.1; done; return 1; }
waitq() { # waitq <queue dir> <n>: until n tickets wait there
  for i in $(seq 150); do [ "$(ls "$1" 2>/dev/null | grep -vc '\.tmp$')" -ge "$2" ] && return 0; sleep 0.1; done; return 1; }
GOW='import os, sys, time
while not os.path.exists(sys.argv[1]):
    time.sleep(0.1)'
LR="$T/lr"; mkdir -p "$LR"
LOCKS="$LIPOK_HOME/locks"
out=$($A lock run db,emu --holder t1/L1/K1/a#1 --repo o/r -- python -c "print('hi')" 2>"$LR/err"); rc=$?
ok lockrun-runs test "$rc:$(printf '%s\n' "$out" | tail -n 1)" = "0:hi"
ok lockrun-lines-stderr grep -qF "LOCKED db,emu o/r:t1/L1/K1/a#1" "$LR/err"
t lockrun-released-db 0 "db: free" -- $A lock show db
t lockrun-released-emu 0 "emu: free" -- $A lock show emu
t lockrun-exit-code 3 "RELEASED db" -- $A lock run db --holder t1/L1/K1/a#1 --repo o/r -- python -c "import sys; sys.exit(3)"
t lockrun-exit-released 0 "db: free" -- $A lock show db
t lockrun-no-command 2 "USAGE" -- $A lock run db --holder t1/L1/K1/a#1 --repo o/r
t lockrun-bad-name 2 "lower-case" -- $A lock run db,Emu --holder t1/L1/K1/a#1 --repo o/r -- python -c "1"
$A lock acquire emu --holder t9/L1/K1/z#1 --repo o/r >/dev/null
# while it waits for emu it holds nothing: db (sorted first, taken first) is given back at once
$A lock run db,emu --holder t1/L1/K1/a#1 --repo o/r --wait-min 0.05 --poll-s 2.5 -- python -c "print('ran')" >"$LR/to.out" 2>&1 &
PT=$!; waitq "$LOCKS/.queue/emu" 1; sleep 0.5
t lockrun-no-hold-while-waiting 0 "db: free" -- $A lock show db
wait $PT; rc=$?; out=$(cat "$LR/to.out")
ok lockrun-timeout test "$rc" = 4
ok lockrun-timeout-line grep -qF "TIMEOUT waiting for emu held by o/r:t9/L1/K1/z#1" <<<"$out"
ok lockrun-no-meta-not-reclaimed grep -qF "WAITING emu held by o/r:t9/L1/K1/z#1 since" <<<"$out"
ok lockrun-timeout-not-run test -z "$(grep -x ran <<<"$out")"
t lockrun-all-or-nothing 0 "db: free" -- $A lock show db
t lockrun-plain-kept 0 "emu: o/r:t9/L1/K1/z#1 since" -- $A lock show emu
$A lock release emu --holder t9/L1/K1/z#1 --repo o/r >/dev/null
# re-entrant: a lock the holder took with lock acquire is used, and left held
$A lock acquire db --holder t1/L1/K1/a#1 --repo o/r >/dev/null
t lockrun-reentrant 0 "inside" -- $A lock run db --holder t1/L1/K1/a#2 --repo o/r --wait-min 0.05 -- python -c "print('inside')"
t lockrun-reentrant-kept 0 "db: o/r:t1/L1/K1/a#1 since" -- $A lock show db
$A lock release db --holder t1/L1/K1/a#1 --repo o/r >/dev/null
# ...but a lock another lock run holds is never shared, even with the same holder
PF="$LR/pid-same"; rm -f "$PF"
GO="$LR/go-same"; rm -f "$GO"
LIPOK_LOCKRUN_PIDFILE="$PF" $A lock run db --holder t1/L1/K1/a#1 --repo o/r -- python -c "$GOW" "$GO" 2>/dev/null &
PS=$!; waitfile "$PF"
t lockrun-same-holder-waits 4 "TIMEOUT waiting for db" -- $A lock run db --holder t1/L1/K1/a#2 --repo o/r --wait-min 0.02 --poll-s 0.3 -- python -c "print('shared')"
# lock acquire and lock release leave a live lock run's lock alone, whoever asks
t lockrun-acquire-refused 4 "lock run pid=$(cat "$PF")" -- $A lock acquire db --holder t1/L1/K1/a#2 --repo o/r
t lockrun-release-refused 4 "lock run pid=$(cat "$PF")" -- $A lock release db --holder t1/L1/K1/a#1 --repo o/r
t lockrun-run-kept 0 "pid=$(cat "$PF")" -- $A lock show db
: > "$GO"; wait $PS
t lockrun-same-holder-freed 0 "db: free" -- $A lock show db
# the holder file keeps the format of lock acquire; lock show adds the owner pid
HB='import re, sys; b = open(sys.argv[1], "rb").read(); print("BYTES OK" if re.fullmatch(rb"o/r:t1/L1/K1/b#1 since \d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ\n", b) else repr(b))'
$A lock acquire db --holder t1/L1/K1/b#1 --repo o/r >/dev/null
t lockrun-holder-bytes-acquire 0 "BYTES OK" -- python -c "$HB" "$LOCKS/db/holder"
$A lock release db --holder t1/L1/K1/b#1 --repo o/r >/dev/null
t lockrun-holder-bytes 0 "BYTES OK" -- $A lock run db --holder t1/L1/K1/b#1 --repo o/r -- python -c "$HB" "$LOCKS/db/holder"
t lockrun-show-pid 0 "alive" -- $A lock run db --holder t1/L1/K1/b#1 --repo o/r -- $A lock show db
t lockrun-show-prefix 0 "db: o/r:t1/L1/K1/b#1 since" -- $A lock run db --holder t1/L1/K1/b#1 --repo o/r -- $A lock show db
# a hard-killed lock run: its owner is provably dead, lock show says STALE, the next lock run reclaims it
PF="$LR/pid"; rm -f "$PF"
LIPOK_LOCKRUN_PIDFILE="$PF" $A lock run x --holder t1/L1/K1/s#1 --repo o/r -- python -c "import time; time.sleep(30)" 2>/dev/null &
PS=$!; waitfile "$PF"
t lockrun-show-alive 0 "x: o/r:t1/L1/K1/s#1 since" -- $A lock show x
ok lockrun-show-alive-pid grep -qE "pid=$(cat "$PF") command=[0-9]+ alive$" <<<"$($A lock show x)"
hardkill "$(cat "$PF")"; wait $PS 2>/dev/null
t lockrun-show-stale 0 "STALE x: o/r:t1/L1/K1/s#1 since" -- $A lock show x
ok lockrun-show-dead grep -qE "pid=$(cat "$PF") command=[0-9]+ dead$" <<<"$($A lock show x)"
out=$($A lock run x --holder t1/L1/K1/s2#1 --repo o/r --wait-min 0.2 --poll-s 1 -- python -c "print('again')" 2>&1); rc=$?
ok lockrun-reclaim test "$rc:$(printf '%s\n' "$out" | grep -x again)" = "0:again"
ok lockrun-reclaim-says-stale grep -qF "STALE x: o/r:t1/L1/K1/s#1 since" <<<"$out"
t lockrun-broken-log 0 "reclaimed: owner pid $(cat "$PF") dead" -- cat "$LOCKS/broken.log"
t lockrun-reclaimed-free 0 "x: free" -- $A lock show x
# a hard kill of lock run alone leaves its command running: the lock stays until both are gone
PF="$LR/pid-parent"; rm -f "$PF"; GO="$LR/go-parent"; rm -f "$GO"
LIPOK_LOCKRUN_PIDFILE="$PF" $A lock run x --holder t1/L1/K1/p#1 --repo o/r -- python -c "$GOW" "$GO" 2>/dev/null &
PS=$!; waitfile "$PF"
for i in $(seq 50); do grep -q child_pid "$LOCKS/x/meta.json" 2>/dev/null && break; sleep 0.1; done
CH=$(python -c "import json, sys; print(json.load(open(sys.argv[1]))['child_pid'])" "$LOCKS/x/meta.json")
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) taskkill //F //PID "$(cat "$PF")" >/dev/null 2>&1 ;; *) kill -9 "$(cat "$PF")" ;; esac
wait $PS 2>/dev/null
t lockrun-orphan-alive 0 "command=$CH alive" -- $A lock show x
t lockrun-orphan-kept 4 "TIMEOUT waiting for x" -- $A lock run x --holder t1/L1/K1/p2#1 --repo o/r --wait-min 0.02 --poll-s 0.3 -- python -c "1"
: > "$GO"; for i in $(seq 50); do $A lock show x | grep -q "^STALE" && break; sleep 0.1; done
t lockrun-orphan-gone-stale 0 "STALE x:" -- $A lock show x
t lockrun-acquire-reclaims 0 "ACQUIRED x o/r:t1/L1/K1/p3#1" -- $A lock acquire x --holder t1/L1/K1/p3#1 --repo o/r
$A lock release x --holder t1/L1/K1/p3#1 --repo o/r >/dev/null
# proof only: a pid reused by another process (other creation time) is dead; a pid from another
# pid space (WSL, a container) or a record without a pid proves nothing
LIVEF="$LR/live"; rm -f "$LIVEF"
python -c "import os, sys, time; open(sys.argv[1], 'w').write(str(os.getpid())); time.sleep(20)" "$LIVEF" &
PL=$!; waitfile "$LIVEF"; LIVE=$(cat "$LIVEF")
LP='import sys; sys.path.insert(0, sys.argv[1]); import lipok; '
SPACE=$(python -I -c "${LP}print(lipok.pid_space())" "$SKD")
fake() { mkdir -p "$LOCKS/$1"; printf 'o/r:t9/L1/K1/old#1 since 2026-01-01T00:00:00Z\n' > "$LOCKS/$1/holder"; printf '%s\n' "$2" > "$LOCKS/$1/meta.json"; }
fake reuse "{\"holder\": \"o/r:t9/L1/K1/old#1\", \"pid\": $LIVE, \"pid_start\": 12345, \"pid_space\": \"$SPACE\"}"
fake live "{\"holder\": \"o/r:t9/L1/K1/old#1\", \"pid\": $LIVE, \"pid_start\": $(python -I -c "${LP}print(lipok.proc_start(int(sys.argv[2])))" "$SKD" "$LIVE"), \"pid_space\": \"$SPACE\"}"
fake elsewhere "{\"holder\": \"o/r:t9/L1/K1/old#1\", \"pid\": 999999, \"pid_start\": 1, \"pid_space\": \"another\"}"
fake nopid "{\"holder\": \"o/r:t9/L1/K1/old#1\", \"pid_space\": \"$SPACE\"}"
t lockrun-reuse-stale 0 "STALE reuse:" -- $A lock show reuse
t lockrun-reuse-reclaimed 0 "reused" -- $A lock run reuse --holder t1/L1/K1/r#1 --repo o/r --wait-min 0.05 -- python -c "print('reused')"
t lockrun-live-alive 0 "pid=$LIVE alive" -- $A lock show live
t lockrun-live-kept 4 "TIMEOUT waiting for live" -- $A lock run live --holder t1/L1/K1/r#1 --repo o/r --wait-min 0.02 --poll-s 0.3 -- python -c "1"
t lockrun-elsewhere-unknown 0 "pid=999999 unknown" -- $A lock show elsewhere
t lockrun-elsewhere-kept 4 "TIMEOUT waiting for elsewhere" -- $A lock run elsewhere --holder t1/L1/K1/r#1 --repo o/r --wait-min 0.02 --poll-s 0.3 -- python -c "1"
t lockrun-nopid-kept 4 "TIMEOUT waiting for nopid" -- $A lock run nopid --holder t1/L1/K1/r#1 --repo o/r --wait-min 0.02 --poll-s 0.3 -- python -c "1"
ok lockrun-proof-only test -d "$LOCKS/live" -a -d "$LOCKS/elsewhere" -a -d "$LOCKS/nopid" -a ! -d "$LOCKS/reuse"
hardkill "$LIVE"; wait $PL 2>/dev/null
for n in live elsewhere nopid; do $A lock break $n --by test >/dev/null; done
# a ticket whose owner cannot be proven dead holds the queue only while it is touched
QT="$LOCKS/.queue/q"; mkdir -p "$QT"
printf '{"holder": "o/r:t9/L1/K1/w#1", "pid": 999999, "pid_start": 1, "pid_space": "another", "poll": 1}
' > "$QT/00000000000000000001-999999"
t lockrun-unknown-ticket-waits 4 "TIMEOUT waiting for q held by o/r:t9/L1/K1/w#1 (queued ahead)" -- $A lock run q --holder t1/L1/K1/q#1 --repo o/r --wait-min 0.02 --poll-s 0.3 -- python -c "1"
touch -d "2026-01-01 00:00:00" "$QT/00000000000000000001-999999"
t lockrun-quiet-ticket-dropped 0 "queue moved" -- $A lock run q --holder t1/L1/K1/q#1 --repo o/r --wait-min 0.05 --poll-s 0.3 -- python -c "print('queue moved')"
# first come, first served: A queued before B gets the lock first, though B polls far more often
$A lock acquire x --holder t9/L1/K1/z#1 --repo o/r >/dev/null
FO="$LR/fifo.txt"; rm -f "$FO"
W='import sys; open(sys.argv[1], "a").write(sys.argv[2] + "\n")'
$A lock run x --holder t1/L1/K1/fa#1 --repo o/r --poll-s 3 --wait-min 1 -- python -c "$W" "$FO" A 2>/dev/null &
PA=$!; waitq "$LOCKS/.queue/x" 1
$A lock run x --holder t1/L1/K1/fb#1 --repo o/r --poll-s 0.2 --wait-min 1 -- python -c "$W" "$FO" B 2>/dev/null &
PB=$!; waitq "$LOCKS/.queue/x" 2; sleep 0.5
$A lock release x --holder t9/L1/K1/z#1 --repo o/r >/dev/null
wait $PA $PB
ok lockrun-fifo test "$(tr -d '\r' < "$FO" | tr '\n' ' ')" = "A B "
t lockrun-queue-empty 0 "" -- test -z "$(ls -A "$LOCKS/.queue/x")"
# overlapping sets at once: nobody deadlocks, and no two runs are ever inside one resource together
IN="$LR/inside"; mkdir -p "$IN"
EX='import os, sys, time
d = sys.argv[1]
for r in sys.argv[2:]:
    os.mkdir(os.path.join(d, r))
time.sleep(0.3)
for r in sys.argv[2:]:
    os.rmdir(os.path.join(d, r))'
PIDS=""
for set in a,b b,c c,a a,b,c c,b a b; do
  $A lock run "$set" --holder "t1/L1/K1/o-${set//,/-}#1" --repo o/r --poll-s 0.2 --wait-min 1 -- python -c "$EX" "$IN" ${set//,/ } >"$LR/ov-${set//,/-}.out" 2>&1 &
  PIDS="$PIDS $!"
done
OVF=0; for p in $PIDS; do wait $p || OVF=$((OVF+1)); done
ok lockrun-overlap-all-ran test "$OVF" = 0
ok lockrun-overlap-freed test -z "$(ls "$LOCKS" | grep -xE 'a|b|c')"
ok lockrun-overlap-queues-empty test "$(find "$LOCKS/.queue/a" "$LOCKS/.queue/b" "$LOCKS/.queue/c" -type f | wc -l | tr -d ' ')" = 0
# another run's release removes holder between a reader's look and its read: no holder, the wait
# goes on. The release is made to land exactly there: the n-th read of holder first removes the
# lock (remove_lock, as a release does), then reads. "half": the release stops after holder and
# meta.json, and the folder goes at the next read: a lock released half-way is no lock acquire lock.
cat > "$LR/holder-race.py" <<'P'
import importlib.util, io, json, os, pathlib, shutil, sys
sys.dont_write_bytecode = True
lipok, case = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("lipok_hr", lipok); L = importlib.util.module_from_spec(spec); spec.loader.exec_module(L)
real, fired = pathlib.Path.read_text, []
def race(d, nth, half=False):
    key, seen = os.path.normcase(os.path.abspath(str(d / "holder"))), [0]
    def read_text(self, *a, **k):
        if os.path.normcase(os.path.abspath(str(self))) == key:
            seen[0] += 1
            if seen[0] == nth and half:
                fired.append(nth); (d / "holder").unlink(); (d / "meta.json").unlink()
            elif seen[0] == nth + 1 and half:
                fired.append(nth + 1); L.remove_lock(d)
            elif seen[0] == nth:
                fired.append(nth); L.remove_lock(d)
        return real(self, *a, **k)
    pathlib.Path.read_text = read_text
def lock(d, meta):
    d.mkdir(parents=True)
    if meta:   # a live lock run's lock: its owner is this process, so it is never reclaimed
        L.write_atomic(d / "meta.json", json.dumps(dict(L.me_record("o/r:t9/L1/K1/other#1"), since=L.now())) + "\n")
    L.write_atomic(d / "holder", "o/r:t9/L1/K1/other#1 since 2026-01-01T00:00:00Z\n")
if case == "readers":
    d = L.HOME / "locks" / "hr-read"; lock(d, False); race(d, 1)
    a = L.read_holder(d)
    lock(d, False); race(d, 1)
    b = L.acquired_holder(d)
    print("READERS OK" if (a, b, fired) == ("? (no holder file)", None, [1, 1]) else ("READERS BAD", a, b, fired))
else:   # lockrun <nth> <file> [half]: the n-th read of holder in a waiting lock run meets the release
    nth = int(sys.argv[3]); got = pathlib.Path(sys.argv[4]); half = sys.argv[5:] == ["half"]
    d = L.HOME / "locks" / f"hr-run{nth}{'-half' if half else ''}"
    lock(d, True); race(d, nth, half)
    err, sys.stderr = sys.stderr, io.StringIO()
    try:
        rc = L.main(["lipok.py", "lock", "run", d.name, "--holder", "t1/L1/K1/hr#1", "--repo", "o/r", "--poll-s", "0.2",
                     "--wait-min", "0.5", "--", sys.executable, "-c", "import sys; open(sys.argv[1], 'w').write('got')", str(got)])
    finally:
        said, sys.stderr = sys.stderr.getvalue(), err
        gone = not d.exists()
        shutil.rmtree(d, ignore_errors=True)   # a failed case leaves no lock for the cases after it
    want = f"WAITING {d.name} held by ? (no holder file)" if nth > 1 else f"LOCKED {d.name}"
    waits = [l for l in said.splitlines() if l.startswith("WAITING ")]
    ok = (rc == 0 and fired == ([nth, nth + 1] if half else [nth]) and got.exists() and want in said
          and waits == ([want] if nth > 1 else []) and gone)
    print(f"LOCKRUN OK {nth}{' half' if half else ''}" if ok else ("LOCKRUN BAD", rc, fired, got.exists(), said))
P
t lock-holder-vanish-readers 0 "READERS OK" -- python -I "$LR/holder-race.py" "$PY" readers
t lock-holder-vanish-before-take 0 "LOCKRUN OK 1" -- python -I "$LR/holder-race.py" "$PY" lockrun 1 "$LR/hr-got1"
t lock-holder-vanish-while-waiting 0 "LOCKRUN OK 3" -- python -I "$LR/holder-race.py" "$PY" lockrun 3 "$LR/hr-got3"
t lock-holder-vanish-half-released 0 "LOCKRUN OK 3 half" -- python -I "$LR/holder-race.py" "$PY" lockrun 3 "$LR/hr-got3h" half
# a stop signal (SIGTERM on POSIX, Ctrl-Break on Windows) stops the command and releases the lock
cat > "$LR/stop.py" <<'P'
import os, signal, subprocess, sys, time
lipok, pidfile = sys.argv[1], sys.argv[2]
nt = os.name == "nt"
p = subprocess.Popen([sys.executable, "-I", lipok, "lock", "run", "sig", "--holder", "t1/L1/K1/sig#1",
                      "--repo", "o/r", "--", sys.executable, "-c", "import time; time.sleep(30)"],
                     env=dict(os.environ, LIPOK_LOCKRUN_PIDFILE=pidfile), stderr=subprocess.DEVNULL,
                     creationflags=subprocess.CREATE_NEW_PROCESS_GROUP if nt else 0)
for i in range(150):
    if os.path.exists(pidfile) and os.path.getsize(pidfile):
        break
    time.sleep(0.1)
try:
    p.send_signal(signal.CTRL_BREAK_EVENT if nt else signal.SIGTERM)
except OSError as e:   # no console to send Ctrl-Break through
    p.kill(); p.wait()
    print(f"SKIP no console: {e}")
    sys.exit(0)
try:
    rc = p.wait(timeout=20)
except subprocess.TimeoutExpired:
    p.kill(); rc = "hung"
print(f"rc={rc} expect={128 + (signal.SIGBREAK if nt else signal.SIGTERM)}")
P
out=$(python "$LR/stop.py" "$PY" "$LR/pid-sig")
case "$out" in
  SKIP*) echo "$out (lockrun-signal not run)" ;;
  *) ok lockrun-signal-exit test "${out% expect=*}" = "rc=${out#* expect=}"
     t lockrun-signal-released 0 "sig: free" -- $A lock show sig ;;
esac
t lockrun-show-hides-queue 0 "NO LOCKS" -- $A lock show

# wait-pr.sh: an unreadable profile or no python is an ERROR, never green; decimal numbers
NOPY="$T/nopy"; mkdir -p "$NOPY"
printf '#!/bin/sh\nexit 1\n' > "$NOPY/python"; cp "$NOPY/python" "$NOPY/python3"; chmod +x "$NOPY/python" "$NOPY/python3"
NOPY=$(cygpath -u "$NOPY" 2>/dev/null || echo "$NOPY")
export FAKE_WAIT_LINE="OPEN||abc1234def|1|0|||test"
t wp-no-python 1 "ERROR no python" -- bash -c "PATH='$NOPY:$FB:'\"\$PATH\" bash '$SKD/wait-pr.sh' 7 --repo o/r --once"
printf '{ broken' > "$P"
t wp-broken-profile 1 "ERROR cannot read the required checks" -- W 7 --repo o/r --once
cp "$T/profile.bak" "$P"
t wp-require-none 0 "missing=[]" -- W 7 --repo o/r --require none --once
t wp-every-zero 2 "at least 1" -- W 7 --repo o/r --every 0
export FAKE_WAIT_LINE="MERGED|fedcba98|abc1234def|1|0|||test"
t wp-leading-zero 0 "MERGED fedcba98" -- W 7 --repo o/r --hours 08 --missing-min 09 --every 1
unset FAKE_WAIT_LINE

# watch-session.sh: a folder with no transcript yet is waited for, not an error at once
WS2="$T/proj/sess2"; mkdir -p "$WS2/memory"
t ws-no-transcript 2 "ERROR no transcript" -- timeout 20 bash "$SKD/watch-session.sh" "$WS2" --wait-dir 0
( sleep 2; echo '{"type":"user"}' > "$WS2/a.jsonl" ) &
t ws-waits-for-transcript 124 "" -- timeout 8 bash "$SKD/watch-session.sh" "$WS2" --wait-dir 30 --quiet-min 30
wait

# usage: a worker-dir with a trailing slash still counts
export LIPOK_PROJECTS_DIR="$CP"
W2="C--y--claude-worktrees-other-cccccc"; rec "$CP/$W2/w.jsonl" ya 10
$A set "$L" "worker-dir=$W2/" >/dev/null
t usage-trailing-slash 0 "worker folders=1" -- U --manager C--m
unset LIPOK_PROJECTS_DIR

# installers: never into the package itself; a normal install copies both skills
ROOT=$(cd "$(cygpath -u "$SKD" 2>/dev/null || echo "$SKD")/../../.." && pwd)
PKG="$T/pkg"; rm -rf "$PKG"; mkdir -p "$PKG"
cp -R "$ROOT/bin" "$ROOT/skills" "$ROOT/package.json" "$ROOT/install.sh" "$PKG/"
t inst-node-self 1 "refusing to install into the package itself" -- node "$PKG/bin/lipok.js" install --dir "$PKG/skills"
t inst-node-inside 1 "refusing to install into the package itself" -- node "$PKG/bin/lipok.js" install --dir "$PKG/skills/lipok"
t inst-node-dash 1 "--dir needs a folder" -- node "$PKG/bin/lipok.js" install --dir --force
t inst-sh-self 1 "refusing to install into the package itself" -- env CLAUDE_SKILLS_DIR="$PKG/skills" bash "$PKG/install.sh"
t inst-source-kept 0 "" -- test -f "$PKG/skills/lipok/SKILL.md"
t inst-node-ok 0 "installed" -- node "$PKG/bin/lipok.js" install --dir "$T/dest-node"
t inst-node-copy 0 "" -- diff -rq "$PKG/skills/lipok" "$T/dest-node/lipok"
t inst-sh-ok 0 "installed" -- env CLAUDE_SKILLS_DIR="$T/dest-sh" bash "$PKG/install.sh"
t inst-sh-copy 0 "" -- diff -rq "$PKG/skills/lipok-task" "$T/dest-sh/lipok-task"
t inst-uninstall 0 "removed" -- node "$PKG/bin/lipok.js" uninstall --dir "$T/dest-node"
# --- lane options and profile-set (2026-11-15) ---
cut <<'M'
## K1 contract — api
AREA: src/api/**
## K2 impl — a
AREA: src/a/**
AFTER: K1
## K3 impl — b
AREA: src/b/**
AFTER: K1
## K4 impl — c
AREA: src/c/**
AFTER: K1
## K5 impl — d
AREA: src/d/**
AFTER: K1
## K6 impl — e
AREA: src/e/**
AFTER: K1
## K7 assembly — wire
AREA: src/app.ts
AFTER: K2, K3, K4, K5, K6
M
t lanes-options 0 "LANES 1 lane: 7 rounds | 2 lanes: 5 rounds | 3 lanes: 4 rounds | 5 lanes: 3 rounds (fastest: 5)" -- C --max-lanes 3
t lanes-default 0 "CUT OK lanes=3 (width 5, max_lanes 3)" -- C --max-lanes 3
cp "$P" "$T/profile.bak2"
t pset-int 0 "SET max_lanes: null -> 5" -- $A profile-set --repo o/r max_lanes=5
t pset-int-kept 0 '"max_lanes": 5' -- $A profile --repo o/r
t pset-list 0 'SET required_checks: null -> ["test", "deploy"]' -- $A profile-set --repo o/r 'required_checks=["test","deploy"]'
t pset-invalid 4 "would be invalid: max_lanes" -- $A profile-set --repo o/r max_lanes=0
t pset-invalid-kept 0 '"max_lanes": 5' -- $A profile --repo o/r
t pset-repo 4 "repo cannot change" -- $A profile-set --repo o/r repo=x/y
t pset-string 0 "SET base_branch:" -- $A profile-set --repo o/r base_branch=develop
t pset-usage 2 "profile-set --repo R" -- $A profile-set --repo o/r
cp "$T/profile.bak2" "$P"

# gate-run: the profile's gate as an owned job under lock run, and its result record (schema 1)
GR="$T/gr"; GRR="$GR/repo"; mkdir -p "$GRR/gates"; cp "$P" "$GR/profile.json"
( cd "$GRR" && git init -q && git config core.autocrlf false && printf 'out/\n' > .gitignore && echo a > t.txt
  printf 'echo step\necho GATE PASS\n' > gates/pass.sh
  printf 'echo GATE FAIL\nexit 1\n' > gates/fail.sh
  printf 'echo GATE FAIL\nexit 0\n' > gates/mm0.sh
  printf 'echo GATE PASS\nexit 3\n' > gates/mm1.sh
  printf 'echo x >> t.txt\necho GATE PASS\n' > gates/tamper.sh
  printf 'git -c user.name=g -c user.email=g@x commit -q --allow-empty -m moved\necho GATE PASS\n' > gates/commit.sh
  printf 'echo n > new.txt\necho GATE PASS\n' > gates/untracked.sh
  printf 'python -I "$GR_PY" lock show gtest\necho GATE PASS\n' > gates/lockshow.sh
  printf ': > "$1/started"\nsleep 3\necho late > "$1/late"\nsleep 30\n' > gates/slow.sh
  printf '( sleep 3; echo late > "$1/late" ) &\necho GATE PASS\n' > gates/leftover.sh
  printf 'mv .git .git-away\necho GATE PASS\n' > gates/broken.sh
  # a program path in the gate: a shell script, and on Windows the .cmd beside it (as with mvnw)
  printf '#!/bin/sh\necho GATE PASS\n' > gates/prog; chmod +x gates/prog; printf '@echo GATE PASS\r\n' > gates/prog.cmd
  git add . && git -c user.name=g -c user.email=g@x commit -qm init )
export GR_PY="$PY" GR_VAR="v 1"
cat > "$GR/check.py" <<'P'
import hashlib, importlib.util, json, os, shlex, sys
what, out = sys.argv[1], sys.argv[2]
rec = json.load(open(os.path.join(out, "gate-result.json"), encoding="utf-8"))
def runner():
    spec = importlib.util.spec_from_file_location("lipok_runner", os.path.join(os.path.dirname(sys.argv[3]), "lipok_runner.py"))
    m = importlib.util.module_from_spec(spec); sys.modules["lipok_runner"] = m; spec.loader.exec_module(m); return m
def shape(r, f):
    assert set(r) == set(f), (sorted(r), sorted(f))
    for k, t in f.items():
        shape(r[k], t) if isinstance(t, dict) else None
        assert isinstance(t, dict) or isinstance(r[k], t), (k, r[k])
if what == "get":            # get <out> <dotted key>
    v = rec
    for k in sys.argv[3].split("."):
        v = v[k]
    print(v if isinstance(v, str) else json.dumps(v))
elif what == "shape":        # shape <out> <lipok.py>
    m = runner(); shape(rec, m.GATE_RESULT_FIELDS); assert rec["schema"] == m.GATE_RESULT_SCHEMA
    print("SHAPE OK")
elif what == "config":       # config <out> <repo>: hash of cmd + the files it names, made here again
    e = lambda n, b: n.encode() + b"\0" + hashlib.sha256(b).hexdigest().encode() + b"\0"
    cmd = rec["config"]["cmd"]
    parts = [e("cmd", cmd.encode())] + [e(w, open(os.path.join(sys.argv[3], w), "rb").read())
                                         for w in shlex.split(cmd) if os.path.isfile(os.path.join(sys.argv[3], w))]
    print("CONFIG OK" if len(parts) == 2 and rec["config"]["sha256"] == hashlib.sha256(b"".join(parts)).hexdigest() else rec["config"])
elif what == "output":       # output <out>
    data = open(os.path.join(out, rec["output"]), "rb").read()
    print("OUTPUT OK" if rec["output_sha256"] == hashlib.sha256(data).hexdigest() else "OUTPUT BAD")
elif what == "tree":         # tree <out> <lipok.py> <repo>: tree.before is the runner's own state
    print("TREE OK" if rec["tree"]["before"] == runner()._tree_state(sys.argv[4]) else rec["tree"])
P
CK() { python -I "$GR/check.py" "$@"; }
G() { CK get "$GR/$1" "$2" | tr -d '\r'; }
GN() { local v; v=$(G "$1" "$2"); printf '%s' "${v:0:$3}"; }   # its first N characters (cut is a function here)
GP() { $A profile-set --repo o/r "$@" >/dev/null; }
GRUN() { (cd "$GRR" && $A gate-run --repo o/r "$@"); }
GP "gate=bash gates/pass.sh <out>" 'gate_resources=["gtest"]' 'gate_probes={"py":"python --version","bad":"no-such-probe-cmd","prog":"./gates/prog"}' 'gate_vars=["GR_VAR","GR_UNSET"]'
# the profile checks the new fields
t gr-profile-ok 0 "PROFILE OK" -- $A profile --repo o/r
t gr-profile-res 4 "gate_resources (a list of lock names" -- $A profile-set --repo o/r 'gate_resources=["Bad Name"]'
t gr-profile-probes 4 "gate_probes (an object" -- $A profile-set --repo o/r 'gate_probes={"x":""}'
t gr-profile-probes-list 4 "gate_probes (an object" -- $A profile-set --repo o/r 'gate_probes=["x"]'
t gr-profile-vars 4 "gate_vars (a list of environment" -- $A profile-set --repo o/r 'gate_vars=["A=B"]'
t gr-profile-timeout 4 "gate_timeout_min (a positive number" -- $A profile-set --repo o/r gate_timeout_min=0
t gr-profile-timeout-bool 4 "gate_timeout_min (a positive number" -- $A profile-set --repo o/r gate_timeout_min=true
python -c "import json, sys; d = json.load(open(sys.argv[1])); d['gate_vars'] = 'GR_VAR'; json.dump(d, open(sys.argv[1], 'w'))" "$P"
t gr-profile-direct 4 "gate_vars (a list" -- $A profile --repo o/r
GP 'gate_vars=["GR_VAR","GR_UNSET"]'
t gr-usage 2 "gate-run --repo R --out DIR" -- GRUN
t gr-usage-internal 2 "gate-run --repo R --out DIR" -- GRUN --out "$GR/o-x" --job j-1
mkdir -p "$GR/nogit"
nogit() { (cd "$GR/nogit" && GIT_CEILING_DIRECTORIES="$GR" $A gate-run --repo o/r --out "$GR/o-x"); }
t gr-not-git 4 "inside the worktree it gates" -- nogit
# PASS: the record, and the gate's last line last on stdout even with 2>&1
GRUN --out "$GR/o-pass" > "$GR/pass.txt" 2>&1; rc=$?
ok gr-pass-exit test "$rc" = 0
ok gr-pass-last-line test "$(tr -d '\r' < "$GR/pass.txt" | tail -n 1)" = "GATE PASS"
t gr-pass-says 0 "GATE-RUN PASS exit=0" -- cat "$GR/pass.txt"
t gr-pass-verdict 0 "PASS" -- G o-pass verdict
t gr-pass-shape 0 "SHAPE OK" -- CK shape "$GR/o-pass" "$PY"
ok gr-pass-sha test "$(G o-pass sha)" = "$(git -C "$GRR" rev-parse HEAD)"
t gr-pass-config 0 "CONFIG OK" -- CK config "$GR/o-pass" "$GRR"
t gr-pass-output 0 "OUTPUT OK" -- CK output "$GR/o-pass"
t gr-pass-gate-txt 0 "step" -- cat "$GR/o-pass/gate.txt"
ok gr-pass-tree test "$(G o-pass tree.before) $(G o-pass tree.after)" = "clean clean"
ok gr-pass-exit-code test "$(G o-pass exit_code):$(G o-pass last_line):$(G o-pass job_name):$(G o-pass repo)" = "0:GATE PASS:gate:o/r"
ok gr-probe test "$(GN o-pass env.probes.py 7)" = "Python "
t gr-probe-error 0 "ERROR" -- G o-pass env.probes.bad
ok gr-probe-path test "$(G o-pass env.probes.prog)" = "GATE PASS"
ok gr-vars test "$(G o-pass env.vars)" = '{"GR_VAR": "v 1"}'
t gr-runner 0 "lipok_runner " -- G o-pass env.runner
# the gate runs while gate-run holds the gate_resources, and they are free afterwards
GP "gate=bash gates/lockshow.sh <out>"
t gr-lock-held 0 "PASS" -- GRUN --out "$GR/o-lock"
t gr-lock-holder 0 "gtest: o/r:gate-run/$(G o-lock job) since" -- cat "$GR/o-lock/gate.txt"
t gr-lock-freed 0 "gtest: free" -- $A lock show gtest
GP "gate=./gates/prog <out>"
t gr-program-path 0 "GATE-RUN PASS exit=0" -- GRUN --out "$GR/o-prog"
# a descendant that outlives the gate's root is killed with the tree before the record is written
GP "gate=bash gates/leftover.sh <out>"
t gr-leftover 0 "GATE-RUN PASS" -- GRUN --out "$GR/o-leftover"
sleep 4; ok gr-leftover-killed test ! -e "$GR/o-leftover/late"
GP "gate=bash gates/lockshow.sh <out>"
GP 'gate_resources=[]'
GRUN --out "$GR/o-nolock" >/dev/null 2>&1
t gr-nolock 0 "gtest: free" -- cat "$GR/o-nolock/gate.txt"
t gr-nolock-pass 0 "PASS" -- G o-nolock verdict
GP 'gate_resources=["gtest"]'
# FAIL and RESULT MISMATCH: the exit code and the last line decide; exit 4 for every non-PASS
GP "gate=bash gates/fail.sh <out>"; t gr-fail 4 "GATE-RUN FAIL exit=1" -- GRUN --out "$GR/o-fail"
ok gr-fail-last-line test "$(GRUN --out "$GR/o-fail2" 2>&1 | tr -d '\r' | tail -n 1)" = "GATE FAIL"
GP "gate=bash gates/mm0.sh <out>"; t gr-mismatch-0 4 "GATE-RUN RESULT MISMATCH exit=0" -- GRUN --out "$GR/o-mm0"
GP "gate=bash gates/mm1.sh <out>"; t gr-mismatch-1 4 "GATE-RUN RESULT MISMATCH exit=3" -- GRUN --out "$GR/o-mm1"
GP "gate=no-such-gate-cmd-xyz <out>"; t gr-nostart 4 "GATE-RUN FAIL exit=None" -- GRUN --out "$GR/o-nostart"
ok gr-nostart-null test "$(G o-nostart exit_code):$(G o-nostart last_line)" = "null:"
t gr-nostart-shape 0 "SHAPE OK" -- CK shape "$GR/o-nostart" "$PY"
# INVALID: a tracked file or HEAD changed during the run; only new untracked files keep the verdict
GP "gate=bash gates/tamper.sh <out>"; t gr-invalid-file 4 "GATE-RUN INVALID exit=0" -- GRUN --out "$GR/o-tamper"
ok gr-invalid-file-after test "$(GN o-tamper tree.after 6)" = "dirty:"
git -C "$GRR" checkout -q -- t.txt
GP "gate=bash gates/commit.sh <out>"; t gr-invalid-head 4 "GATE-RUN INVALID" -- GRUN --out "$GR/o-head"
ok gr-invalid-head-sha test "$(G o-head sha)" = "$(git -C "$GRR" rev-parse HEAD~1)"
GP "gate=bash gates/untracked.sh <out>"; t gr-untracked 0 "GATE-RUN PASS" -- GRUN --out "$GR/o-untracked"
ok gr-untracked-after test "$(G o-untracked tree.before) $(GN o-untracked tree.after 6)" = "clean dirty:"
rm -f "$GRR/new.txt"
# a dirty tree is refused without --dirty (no record, and an earlier run's record is removed);
# --dirty records dirty:<hash>
GP "gate=bash gates/pass.sh <out>"; GRUN --out "$GR/o-stale" >/dev/null 2>&1; echo b >> "$GRR/t.txt"
t gr-dirty-refused 4 "REFUSED the worktree is not clean (dirty:" -- GRUN --out "$GR/o-refused"
ok gr-dirty-no-record test ! -e "$GR/o-refused"
t gr-dirty-stale 4 "REFUSED the worktree is not clean" -- GRUN --out "$GR/o-stale"
ok gr-dirty-stale-removed test -e "$GR/o-stale/gate.txt" -a ! -e "$GR/o-stale/gate-result.json"
t gr-dirty 0 "GATE-RUN PASS" -- GRUN --out "$GR/o-dirty" --dirty
t gr-dirty-before 0 "TREE OK" -- CK tree "$GR/o-dirty" "$PY" "$GRR"
ok gr-dirty-hash test "$(GN o-dirty tree.before 6)" = "dirty:"
git -C "$GRR" checkout -q -- t.txt
# --out inside the worktree: refused unless git ignores it
t gr-out-tracked 4 "inside the worktree and git does not ignore" -- GRUN --out sub
ok gr-out-tracked-none test ! -e "$GRR/sub"
t gr-out-ignored 0 "GATE-RUN PASS" -- GRUN --out out/run1
ok gr-out-ignored-clean test -z "$(git -C "$GRR" status --porcelain)"
# a gate that leaves no readable repository still gets a record: INVALID, tree.after "error"
GP "gate=bash gates/broken.sh <out>"
broken() { (cd "$GRR" && GIT_CEILING_DIRECTORIES="$GR" $A gate-run --repo o/r --out "$GR/o-broken"); }
t gr-broken-repo 4 "GATE-RUN INVALID exit=0" -- broken
ok gr-broken-after test "$(G o-broken tree.after)" = error
mv "$GRR/.git-away" "$GRR/.git"
# TIMEOUT: gate_timeout_min passed; the tree is killed and the OS's exit code kept
GP "gate=bash gates/slow.sh <out>" gate_timeout_min=0.02
t gr-timeout 4 "GATE-RUN TIMEOUT" -- GRUN --out "$GR/o-timeout"
ok gr-timeout-code test "$(G o-timeout exit_code)" != null
sleep 3; ok gr-timeout-tree-gone test ! -e "$GR/o-timeout/late"
t gr-timeout-freed 0 "gtest: free" -- $A lock show gtest
GP gate_timeout_min=30
# KILLED: a stop request to gate-run's own PID (SIGTERM; Ctrl-Break on Windows) while the gate runs
cat > "$GR/stop.py" <<'P'
import os, signal, subprocess, sys, time
lipok, repo, out = sys.argv[1:4]
when = sys.argv[4] if len(sys.argv) > 4 else "started"   # started: once the gate runs; now: after 3 s
nt = os.name == "nt"
p = subprocess.Popen([sys.executable, "-I", lipok, "gate-run", "--repo", "o/r", "--out", out], cwd=repo,
                     stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                     creationflags=subprocess.CREATE_NEW_PROCESS_GROUP if nt else 0)
for i in range(300 if when == "started" else 30):
    if when == "started" and os.path.exists(os.path.join(out, "started")):
        break
    time.sleep(0.1)
try:
    p.send_signal(signal.CTRL_BREAK_EVENT if nt else signal.SIGTERM)
except OSError as e:   # no console to send Ctrl-Break through
    p.kill(); p.wait()
    print(f"SKIP no console: {e}")
    sys.exit(0)
try:
    so = p.communicate(timeout=30)[0].decode()
    rc = p.returncode
except subprocess.TimeoutExpired:
    p.kill(); rc, so = "hung", ""
print(f"rc={rc} {so.splitlines()[0] if so.strip() else ''}")
P
out=$(python "$GR/stop.py" "$PY" "$GRR" "$GR/o-killed")
case "$out" in
  SKIP*) echo "$out (gate-run KILLED not run)" ;;
  *) ok gr-killed-exit test "${out%% *}" = "rc=4"
     t gr-killed-says 0 "GATE-RUN KILLED" -- echo "$out"
     t gr-killed-verdict 0 "KILLED" -- G o-killed verdict
     ok gr-killed-code test "$(G o-killed exit_code)" != null
     sleep 3; ok gr-killed-tree-gone test ! -e "$GR/o-killed/late"
     t gr-killed-freed 0 "gtest: free" -- $A lock show gtest ;;
esac
# the same without gate_resources (gate-run owns the gate itself)
GP 'gate_resources=[]'
out=$(python "$GR/stop.py" "$PY" "$GRR" "$GR/o-killed-nolock")
case "$out" in
  SKIP*) echo "$out (gate-run KILLED without locks not run)" ;;
  *) ok gr-killed-nolock-exit test "${out%% *}" = "rc=4"
     t gr-killed-nolock-verdict 0 "KILLED" -- G o-killed-nolock verdict ;;
esac
# a stop while gate-run still waits for a lock: nothing ran, no record, the other holder keeps it
GP 'gate_resources=["gtest"]'; $A lock acquire gtest --holder t9/L1/K1/w#1 --repo o/r >/dev/null
out=$(python "$GR/stop.py" "$PY" "$GRR" "$GR/o-waiting" now)
case "$out" in
  SKIP*) echo "$out (gate-run stop while waiting not run)" ;;
  *) ok gr-stop-waiting-exit test "${out%% *}" = "rc=4"
     t gr-stop-waiting-says 0 "GATE-RUN no record" -- echo "$out"
     ok gr-stop-waiting-no-record test ! -e "$GR/o-waiting/gate-result.json"
     t gr-stop-waiting-kept 0 "gtest: o/r:t9/L1/K1/w#1" -- $A lock show gtest ;;
esac
$A lock release gtest --holder t9/L1/K1/w#1 --repo o/r >/dev/null
# verify-pr reads gate-run's record: bound to the PR head, a PASS, clean trees, the current gate's
# config and an unedited output. A fake gh that gives the PR the test repository's real HEAD.
cat > "$GR/ghhead.py" <<'P'
import json, os, subprocess, sys
r = subprocess.run([sys.executable, "-I", os.environ["FAKE_GH_REAL"]] + sys.argv[1:], capture_output=True, text=True)
out = r.stdout
if sys.argv[1:3] == ["pr", "view"] and r.returncode == 0:
    d = json.loads(out); d["headRefOid"] = os.environ["FAKE_GH_HEAD"]; out = json.dumps(d)
sys.stdout.write(out); sys.stderr.write(r.stderr); sys.exit(r.returncode)
P
VH=$(git -C "$GRR" rev-parse HEAD)
VP() { local head="${VHEAD:-$VH}"; mk REVIEWED "${head:0:7}" 12 3 0 "$1"
  env LIPOK_GH="python -I $GR/ghhead.py" FAKE_GH_REAL="$HERE/fakegh.py" FAKE_GH_HEAD="$head" FAKE_GH_CASE=good \
    $A verify-pr 7 --repo o/r --report "$R"; }
printf 'echo ext\necho GATE PASS\n' > "$GR/ext-gate.sh"
GP "main_checkout=$GRR" 'gate_resources=[]' "gate=bash $GR/ext-gate.sh <out>"
GRUN --out "$GR/v-ok" >/dev/null 2>&1
t vr-ok-folder 0 "VERIFY OK 7 ${VH:0:7}" -- VP "$GR/v-ok"
t vr-ok-gate-txt 0 "VERIFY OK 7" -- VP "$GR/v-ok/gate.txt"
t vr-ok-record 0 "VERIFY OK 7" -- VP "$GR/v-ok/gate-result.json"
# a valid record decides alone: the old mtime rule is not applied to it
touch -d '2025-01-01' "$GR/v-ok/gate.txt"; t vr-ok-old-mtime 0 "VERIFY OK 7" -- VP "$GR/v-ok/gate.txt"
VHEAD=0123456789abcdef0123456789abcdef01234567
t vr-other-sha 4 "gate record is for ${VH:0:12}, not the PR head 0123456789ab" -- VP "$GR/v-ok"
unset VHEAD
# the relative files the gate names are read at the PR head, not from the main checkout's working tree
GP "gate=bash gates/pass.sh <out>"; GRUN --out "$GR/v-rel" >/dev/null 2>&1
echo 'echo changed' >> "$GRR/gates/pass.sh"
t vr-reads-at-sha 0 "VERIFY OK 7" -- VP "$GR/v-rel"
git -C "$GRR" checkout -q -- gates/pass.sh
# stale config: the gate command changed, or a file it names outside the repository changed
GP "gate=bash gates/pass.sh <out> x"; t vr-stale-cmd 4 "(the gate command changed)" -- VP "$GR/v-rel"
GP "gate=bash $GR/ext-gate.sh <out>"
echo 'echo edited' >> "$GR/ext-gate.sh"; t vr-stale-file 4 "(a file the gate names changed)" -- VP "$GR/v-ok"
printf 'echo ext\necho GATE PASS\n' > "$GR/ext-gate.sh"; t vr-stale-file-back 0 "VERIFY OK 7" -- VP "$GR/v-ok"
# not a PASS, a dirty tree before (--dirty) or after (an untracked file left), an edited output
GP "gate=bash gates/fail.sh <out>"; GRUN --out "$GR/v-fail" >/dev/null 2>&1
t vr-verdict 4 "gate record verdict is FAIL, not PASS" -- VP "$GR/v-fail"
GP "gate=bash gates/pass.sh <out>"; echo b >> "$GRR/t.txt"; GRUN --out "$GR/v-dirty" --dirty >/dev/null 2>&1
git -C "$GRR" checkout -q -- t.txt
t vr-dirty-before 4 "gate record tree.before is dirty:" -- VP "$GR/v-dirty"
GP "gate=bash gates/untracked.sh <out>"; GRUN --out "$GR/v-untracked" >/dev/null 2>&1; rm -f "$GRR/new.txt"
t vr-dirty-after 4 "gate record tree.after is dirty:" -- VP "$GR/v-untracked"
GP "gate=bash $GR/ext-gate.sh <out>"
mkdir -p "$GR/v-edit"; cp "$GR/v-ok/gate.txt" "$GR/v-ok/gate-result.json" "$GR/v-edit/"; echo GATE PASS >> "$GR/v-edit/gate.txt"
t vr-output-edited 4 "does not match the record's output_sha256" -- VP "$GR/v-edit"
rm -f "$GR/v-edit/gate.txt"; t vr-output-missing 4 "gate.txt is missing" -- VP "$GR/v-edit"
python -I -c "import json,sys;p=sys.argv[1];d=json.load(open(p));d['extra']=1;json.dump(d,open(p,'w'))" "$GR/v-edit/gate-result.json"
t vr-shape 4 "is not a schema-1 record: extra extra" -- VP "$GR/v-edit"
# a folder must hold a record; a file with none beside it keeps the old rule only under optional
t vr-folder-empty 4 "gate folder" -- VP "$GR/nogit"
printf 'step\nGATE PASS\n' > "$GR/nogit/redirect.txt"
t vr-no-record-optional 0 "VERIFY OK 7" -- VP "$GR/nogit/redirect.txt"
GP gate_record=required
t vr-no-record-required 4 "the profile's gate_record is required" -- VP "$GR/nogit/redirect.txt"
t vr-required-record 0 "VERIFY OK 7" -- VP "$GR/v-ok"
t vr-profile-record 4 "gate_record (optional or required)" -- $A profile-set --repo o/r gate_record=maybe
GP gate_record=optional
# the PR head must be readable in the main checkout (the gate's repository files are read there)
GP "main_checkout=$GR/nogit"; t vr-no-checkout 4 "is not in the main checkout" -- VP "$GR/v-ok"
GP "main_checkout=$GRR"
# words whose hash cannot be rebuilt at the PR head get their own reason
GP "gate=bash ../x.sh <out>"; t vr-outside 4 "outside the worktree" -- VP "$GR/v-ok"
mkdir -p "$GRR/out"; echo 'echo GATE PASS' > "$GRR/out/tool.sh"
GP "gate=bash out/tool.sh <out>"; t vr-untracked-word 4 "a file not tracked at the PR head" -- VP "$GR/v-ok"
rm -f "$GRR/out/tool.sh"
# line ends: a script git checks out with CRLF is hashed as checked out, not as stored
( cd "$GRR" && printf 'gates/crlf.sh text eol=crlf\n' > .gitattributes && printf 'echo GATE PASS\n' > gates/crlf.sh \
  && git add .gitattributes gates/crlf.sh 2>/dev/null && git -c user.name=g -c user.email=g@x commit -qm crlf \
  && rm gates/crlf.sh && git checkout -q -- gates/crlf.sh )
VH=$(git -C "$GRR" rev-parse HEAD)
ok vr-crlf-checked-out grep -qU $'\r' "$GRR/gates/crlf.sh"
GP "gate=bash gates/crlf.sh <out>"; GRUN --out "$GR/v-crlf" >/dev/null 2>&1
t vr-crlf 0 "VERIFY OK 7 ${VH:0:7}" -- VP "$GR/v-crlf"
GP "gate=bash $GR/ext-gate.sh <out>"; GRUN --out "$GR/v-ok" >/dev/null 2>&1
# config.sha256 hashes a script named by an MSYS path (/c/Users/..., as Git Bash writes it) on
# Windows: by the /<letter>/ rule without cygpath, and a mount path (/tmp/...) through cygpath
cat > "$GR/msys.py" <<'P'
import hashlib, importlib.util, os, sys
lipok, word, path, want = sys.argv[1:5]
spec = importlib.util.spec_from_file_location("lipok_t", lipok); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
e = lambda n, b: n.encode() + b"\0" + hashlib.sha256(b).hexdigest().encode() + b"\0"
cmd = "bash " + word + " <out>"
parts = [e("cmd", cmd.encode())] + ([e(word, open(path, "rb").read())] if want == "hashed" else [])
print("MSYS OK" if m.gate_config_sha256(cmd, os.getcwd()) == hashlib.sha256(b"".join(parts)).hexdigest() else "MSYS BAD")
P
PYEXE=$(command -v python)
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    W=$(cygpath -u "$GR/ext-gate.sh")
    t msys-letter 0 "MSYS OK" -- env MSYS2_ARG_CONV_EXCL="*" python -I "$GR/msys.py" "$PY" "$W" "$GR/ext-gate.sh" hashed
    t msys-letter-no-cygpath 0 "MSYS OK" -- env MSYS2_ARG_CONV_EXCL="*" PATH=/nonexistent "$PYEXE" -I "$GR/msys.py" "$PY" "$W" "$GR/ext-gate.sh" hashed
    MT=$(mktemp); echo mount > "$MT"
    t msys-mount 0 "MSYS OK" -- env MSYS2_ARG_CONV_EXCL="*" python -I "$GR/msys.py" "$PY" "$MT" "$(cygpath -m "$MT")" hashed
    t msys-mount-no-cygpath 0 "MSYS OK" -- env MSYS2_ARG_CONV_EXCL="*" PATH=/nonexistent "$PYEXE" -I "$GR/msys.py" "$PY" "$MT" "$(cygpath -m "$MT")" not
    # a session without Git Bash's PATH finds cygpath beside git
    t msys-mount-beside-git 0 "MSYS OK" -- env MSYS2_ARG_CONV_EXCL="*" PATH="$(dirname "$(command -v git)")" "$PYEXE" -I "$GR/msys.py" "$PY" "$MT" "$(cygpath -m "$MT")" hashed
    rm -f "$MT"
    # end to end: a record made with an MSYS gate path goes stale when that script changes
    MSYS2_ARG_CONV_EXCL="*" GP "gate=bash $W <out>"
    t msys-gate-as-written 0 "\"gate\": \"bash /" -- $A profile --repo o/r
    GRUN --out "$GR/v-msys" >/dev/null 2>&1
    t vr-msys-ok 0 "VERIFY OK 7" -- VP "$GR/v-msys"
    echo 'echo edited' >> "$GR/ext-gate.sh"; t vr-msys-stale 4 "(a file the gate names changed)" -- VP "$GR/v-msys"
    printf 'echo ext\necho GATE PASS\n' > "$GR/ext-gate.sh" ;;
  *) echo "msys tests skipped: MSYS drive paths exist only on Windows"
     t msys-posix-abs 0 "MSYS OK" -- python -I "$GR/msys.py" "$PY" "$GR/ext-gate.sh" "$GR/ext-gate.sh" hashed ;;
esac
# gate_cleanup: each command runs after the gate with {job} filled in; a failing one is reported
# on stderr and changes neither the verdict nor gate.txt
printf 'printf "%%s %%s\\n" "$1" "$(pwd -W 2>/dev/null || pwd)" > "$(dirname "$0")/cleanup-mark"\n' > "$GR/mark.sh"
printf 'echo cleanup broke\nexit 3\n' > "$GR/cfail.sh"
GP "gate=bash gates/pass.sh <out>" "gate_cleanup=[\"bash $GR/mark.sh {job}\",\"bash $GR/cfail.sh\"]"
# started from a subfolder: the cleanup still runs from the worktree's top folder
(cd "$GRR/gates" && $A gate-run --repo o/r --out "$GR/c-run" > "$GR/c-out.txt" 2> "$GR/c-err.txt"); rc=$?
ok gc-exit test "$rc" = 0
t gc-verdict 0 "PASS" -- G c-run verdict
ok gc-job test "$(tr -d '\r' < "$GR/cleanup-mark")" = "$(G c-run job) $GRR"
t gc-ok-line 0 "CLEANUP OK command" -- cat "$GR/c-err.txt"
t gc-fail-line 0 "CLEANUP FAILED command" -- cat "$GR/c-err.txt"
t gc-fail-reason 0 "exit 3: cleanup broke" -- cat "$GR/c-err.txt"
t gc-output 0 "OUTPUT OK" -- CK output "$GR/c-run"
ok gc-gate-txt test "$(tr -d '\r' < "$GR/c-run/gate.txt")" = "step
GATE PASS"
t gc-profile 4 "gate_cleanup (a list of commands, each one string)" -- $A profile-set --repo o/r 'gate_cleanup=[["bash","x"]]'
t gc-profile-empty 4 "gate_cleanup (a list of commands, each one string)" -- $A profile-set --repo o/r 'gate_cleanup=[""]'
GP 'gate_cleanup=[]'
cp "$GR/profile.json" "$P"

# instruction phrases: one lock policy (the role texts say what the scripts do)
RF="$HERE/../skills/lipok/references"
# flat <file>: the file as one line, runs of white space as one space, so re-wrapping is harmless
flat() { tr -s ' \t\r\n' ' ' < "$1"; }
has() { flat "$2" | grep -qF -- "$1"; }
hasnt() { ! has "$@"; }
count() { flat "$2" | grep -oF -- "$1" | wc -l | tr -d ' '; }
# the worker runs the gate through gate-run; GATE: names gate.txt in its --out folder; exit codes read
ok phrase-gate-run has '`$A gate-run --repo <repo> --out <work>/<slug>/gate-<pr>` — never the bare `gate` command' "$RF/worker.md"
ok phrase-gate-txt-path has 'exit 0 → write `GATE: <work>/<slug>/gate-<pr>/gate.txt` into the report' "$RF/worker.md"
ok phrase-gate-refusal has 'a refusal (last line `REFUSED …`, nothing ran, no new record)' "$RF/worker.md"
ok phrase-gate-pre has 'Exit 0 (verdict `PASS`) → write `GATE: <work>/<slug>/gate-pre/gate.txt`' "$RF/worker.md"
ok phrase-no-bare-gate test "$(flat "$RF/worker.md" | grep -cE 'gate-(<pr>|pre)\.txt|<gate> >|`GATE (PASS|FAIL)` →')" = 0
# executors take shared resources with lock run, holder <key>; acquire only across several commands
ok phrase-lock-run has '$A lock run <res>[,<res>...] --holder <key> --repo <repo> -- <cmd...>' "$RF/item.md"
ok phrase-acquire-scope has '`lock acquire` / `lock release` only to hold a resource across several commands, with the same holder `<key>`' "$RF/item.md"
ok phrase-no-poll-loop test "$(for f in "$RF"/*.md "$RF/../SKILL.md"; do flat "$f"; echo; done | grep -cE 'until [^;]*lock acquire[^;]*; *do|do sleep|sleep[^;]*lock acquire')" = 0
# a dead executor: the worker releases only lock acquire locks; a lock run lock frees itself
ok phrase-worker-release has 'you release only the `lock acquire` locks its key holds' "$RF/worker.md"
ok phrase-worker-hands-off has 'never released or broken by hand while its owner is alive or unknown' "$RF/worker.md"
ok phrase-worker-old-release hasnt 'on its death you release what its key holds' "$RF/worker.md"
# the Manager breaks only a lock acquire lock of a stopped worker; lock run's reclaim wins
ok phrase-manager-reclaim test "$(count '`lock run`'"'"'s self-reclaim on proof of death wins' "$RF/manager.md")" = 2
ok phrase-manager-acquire-only test "$(count 'no meta.json (taken by `lock acquire`' "$RF/manager.md")" = 2
ok phrase-manager-stale has 'a `STALE` one is left to reclaim itself' "$RF/manager.md"
ok phrase-manager-old-break hasnt 'whose worker is not running → `lock break <resource> --by manager`' "$RF/manager.md"
# the profile documents gate-run's fields, and resources go through lock run
for f in gate_resources gate_timeout_min gate_probes gate_vars gate_cleanup gate_record; do
  ok "phrase-profile-$f" grep -qF "| \`$f\` |" "$RF/project-profile.md"
done
ok phrase-profile-resources has 'executors take them with `lipok.py lock run`' "$RF/project-profile.md"
# with a hub.json, long builds go through hub run; the stderr verdict line, not the code, says what happened
ok phrase-hub-last-line has 'so read the stderr line `HUB RUN <verdict> exit=<code>` (a refusal'"'"'s last line names it)' "$RF/item.md"
ok phrase-hub-run-cmd has '$A hub run --repo <repo> --job <job> --out $ITEM/hub [-- <cmd...>]' "$RF/item.md"
ok phrase-hub-when has '`$A hub config-check --repo <repo>` exits 3, `NO HUB CONFIG`' "$RF/item.md"
ok phrase-hub-refusal has 'A refusal (`CONFIG FAIL`, `REFUSED`, `NO JOB`) is not your change'"'"'s failure' "$RF/item.md"
ok phrase-hub-no-nest has 'never call it inside a `lock run` or a `lock acquire` hold on any of the job'"'"'s `resources`' "$RF/item.md"
ok phrase-hub-gate-worker has 'The full gate stays the worker'"'"'s (`gate-run`), never a `hub run` of yours' "$RF/item.md"
# the gate is never wrapped in hub run; a gate that calls hub run must share no lock or folder with gate-run
ok phrase-gate-not-hub has 'The gate is never wrapped in `hub run`' "$RF/worker.md"
gate_hub_overlap() {
  has 'that job'"'"'s `resources` must share no lock with `gate_resources`' "$RF/worker.md" &&
  has 'its `--out` must not be `gate-run`'"'"'s `<out>`' "$RF/worker.md" &&
  has 'a shared lock or a shared folder → `BLOCKED` upward' "$RF/worker.md"
}
ok phrase-gate-hub-overlap gate_hub_overlap
ok phrase-skill-hub-run has 'long builds go through `hub run`' "$RF/../SKILL.md"
# the exit codes, verdict line, waits, output path and holder the rule quotes are the ones lipok_hub.py documents and uses
hub_exit_codes() {
  local hub="$RF/../scripts/lipok_hub.py"
  has 'exits 0 for `PASS`, 4 for `FAIL`, 5 for `TIMEOUT`, 6 for `KILLED`' "$RF/item.md" &&
  has '4 is also `CONFIG FAIL`, `REFUSED` or `RESULT MISMATCH`, and 3 is `NO HUB CONFIG` or `NO JOB`' "$RF/item.md" &&
  has '(holder `hub/<job id>`)' "$RF/item.md" && has 'writes the output to `<out>/<job>.txt`' "$RF/item.md" &&
  has 'waits for the job'"'"'s `resources` by itself (and for the machine when hub.json has `"schedule": true`)' "$RF/item.md" &&
  has 'hub run'"'"'s own summary on stderr is `HUB RUN <verdict> exit=<code>' "$hub" &&
  has 'Without `"schedule": true` in hub.json it is record-only: no admission, no budget, no queue - it never waits for the machine (only for the job'"'"'s own locks' "$hub" &&
  has 'Exit code: 0 PASS, 4 FAIL or RESULT MISMATCH, 5 TIMEOUT, 6 KILLED' "$hub" &&
  has 'RUN_EXIT = {"PASS": 0, "FAIL": 4, "RESULT MISMATCH": 4, "TIMEOUT": 5, "KILLED": 6}' "$hub" &&
  has '`NO HUB CONFIG <path>` (exit 3); `NO JOB <job> ...` (exit 3); a hub.json that fails config-check is refused with its reasons, last line `CONFIG FAIL <reasons>` (exit 4); a job whose backend this machine does not run is REFUSED (exit 4)' "$hub" &&
  has 'No hub.json: `NO HUB CONFIG <path>` (exit 3); one that exists but cannot be read' "$hub" &&
  has '--holder hub/<job id>' "$hub" && has 'go to DIR/<job>.txt with --out' "$hub"
}
ok phrase-hub-exit-codes hub_exit_codes
# the task plan's marks are rendered from plan.json, never set by hand; items and statuses go
# through plan add (which writes the item's line) / plan set; a note is a line of its own (the renderer
# keeps a line whose title is its item's)
SK1="$RF/../SKILL.md"; LP="$RF/../scripts/lipok.py"; WP="$RF/../scripts/lipok_watch.py"
plan_marks() {
  has 'Nobody sets them: every command that changes an item'"'"'s status renders them from plan.json, `$A plan render --repo <repo>` on demand' "$SK1" &&
  has 'A new item goes through `plan add`, which writes its line itself: under its parent, after the sub-items with lower ids' "$SK1" &&
  has 'plan add writes the new item'"'"'s line into that checklist before it renders: under its parent, after the parent'"'"'s sub-items with lower ids' "$LP" &&
  has '(when it cannot, one `STATE marks: <file>: no line written for <id>: <reason>` line says why)' "$SK1" &&
  has '`STATE marks: <file>: no line written for <id>: <reason>` line' "$LP" &&
  has 'A status no command sets goes through `plan set`' "$SK1" &&
  hasnt 'is no longer rendered' "$SK1" &&
  has 'is a line of its own under it, with no checkbox' "$SK1" &&
  has 'A brief'"'"'s item turns `[x]` at `CHUNK_DONE`' "$SK1" &&
  has 'chunk, item, bump, verify-pr --lane, book, line DECISION|BLOCKED|ANSWERED|CHUNK_DONE, plan add, plan set' "$LP" &&
  has 'a line whose title is no longer its item'"'"'s (edited by hand, or a line added since) keeps its mark' "$LP"
}
ok phrase-plan-marks plan_marks
ok phrase-no-hand-marks test "$(for f in "$RF/lane.md" "$RF/manager.md" "$SK1"; do flat "$f"; echo; done | grep -cE '`\[[~>x]\]` (with|in the task)|→ `\[x\]`|count the plan'"'"'s `\[x\]`')" = 0
plan_cmds() {
  has '`set` takes only `working|blocked|decision|dropped`' "$SK1" &&
  has 'plan set --repo R [--task t<n>] <ID> working|blocked|decision|dropped' "$LP" &&
  has '`add` run again prints `ALREADY ADDED <id>` (a title added again on purpose takes its own `--key`)' "$SK1" && has 'ALREADY ADDED <id>' "$LP" &&
  has 'plan add --repo R [--task t<n>] --parent <ID|-> "title" [--deps a,b] [--key K]' "$LP" &&
  has 'the last line of `$A plan show --repo <repo>` (`PLAN <tid> all items=<n> merged=<n> …`)' "$RF/manager.md" &&
  has 'line PLAN <task> <all|item=ID|chunk=K> items=<n>' "$LP"
}
ok phrase-plan-cmds plan_cmds
# CHUNK_DONE merges the brief's items; one left open is a STATE line the Manager acts on
chunk_done_stays() {
  has 'a `STATE item.merged: <id> stays …` line names one that is not' "$RF/lane.md" &&
  has '`$A line $L CHUNK_DONE <ck>` again, before the lane'"'"'s next `chunk`' "$RF/lane.md" &&
  has 'state_warn("item.merged"' "$LP" && has 'stays {status.get(i)} (sub-items not finished' "$LP"
}
ok phrase-chunk-done-stays chunk_done_stays
# the two sets that register a worker's session; a replacement sets them in one
session_sets() {
  has 'Both set, lipok.py registers the worker'"'"'s session' "$RF/lane.md" &&
  has 'worker is registered once its lane state names both' "$LP"
}
ok phrase-session-sets session_sets
ok phrase-session-replace has 'not before: `$A set $L worker=… worker-dir=… branch-name=…` in one `set`' "$RF/lane.md"
# a PR branch behind its base is merged, never rebased; the rule is said once, in SKILL.md
sync_merge() {
  has 'merge `origin/<base>` into it with a merge commit; never rebase it.' "$SK1" &&
  has 'merge the base in: SKILL.md, "Rules"' "$RF/worker.md" &&
  test "$(for f in "$RF"/*.md "$SK1" "$RF/../../lipok-task/SKILL.md"; do flat "$f"; echo; done | grep -oi 'rebase' | wc -l | tr -d ' ')" = 1
}
ok phrase-sync-merge sync_merge
# the watcher's line and rules as lipok_watch.py documents them
watch_line() {
  has '`WATCH <seq> <subject>:<EVENT> <ref> [report=<path>] · …`' "$SK1" &&
  has '`WATCH <seq> <subject>:<EVENT> <ref> [report=<path>] · …`' "$RF/lane.md" &&
  has 'WATCH <seq> <subject>:<EVENT> <ref> [report=<path>]' "$WP" &&
  has '`hours` only when no lane works and no PR waits to be booked' "$SK1" &&
  has '`WATCH END hours` comes only when nothing is open' "$WP"
}
ok phrase-watch-line watch_line
watch_rules() {
  has 'three in a row over at least 10 minutes' "$RF/lane.md" &&
  has 'GH_CLEAR_READS (3) in a row, the first of them at least GH_CLEAR_S (10 minutes) before the last' "$WP" &&
  has 'a `DECISION` or `BLOCKED` after READY at once' "$RF/lane.md" &&
  has 'a DECISION or BLOCKED raised after READY' "$WP" && has 'on the first poll that sees it' "$WP" &&
  has 'reports no session event and no stall for a done chunk' "$RF/lane.md" &&
  has 'None of the four while the lane'"'"'s chunk-status is DONE or DROPPED' "$WP" &&
  has 'counted while the lane-state is younger than 12 h); its `gate-run` while `gate.txt` grows or the gate'"'"'s lock lives; a live lock, lock-queue ticket or hub job of the lane' "$RF/lane.md" &&
  has 'while the lane-state names a gate run (gate-run), a <chunk>/work/*/gate-*/gate.txt written within the quiet window, or a lock or lock-queue ticket' "$WP" &&
  hasnt 'or a lock it waits for (`$A lock show`)' "$RF/lane.md"
}
ok phrase-watch-rules watch_rules
# a hub run of the lane still waiting for admission is a live reason too
watch_hub_queue() {
  has 'hub job of the lane, running or waiting in the hub queue while the hub keeps its entry' "$RF/lane.md" &&
  has 'a hub queue entry (a `hub run` waiting for admission) whose `output` lies in the lane'"'"'s chunk folder' "$WP"
}
ok phrase-watch-hub-queue watch_hub_queue
# the worker records REVIEWED before it sends READY (the Manager's watcher reads that state),
# and sets its state back before any line after an answered BLOCKED after READY
reviewed_first() {
  has 'the Manager'"'"'s watcher reads that state, so a lost `READY` still reaches it' "$RF/worker.md" &&
  has 'else the lane-state'"'"'s status REVIEWED' "$WP"
}
ok phrase-reviewed-first reviewed_first
ok phrase-reviewed-first-order has '`VERIFY OK` → first `$A set $LS status=REVIEWED pr=<n> watch=none` (`TaskStop` a PR watch still running), then `READY <key> — <report>`' "$RF/worker.md"
ok phrase-blocked-answer-order has 'With the answer, set both back before any line upward' "$RF/worker.md"
ok phrase-ready-old-order hasnt '`VERIFY OK` → `READY <key> — <report>`; `$A set $LS status=REVIEWED' "$RF/worker.md"
# the Manager merges only through lipok.py merge, pinned to the full sha VERIFY OK prints; the
# merge books itself; gh pr merge is named once in the role texts, as what never to run by hand
merge_cmd() {
  has '$A merge <n> --repo <repo> --report <report> --lane $L --sha <the full sha VERIFY OK printed>' "$RF/lane.md" &&
  has 'merge <pr> --repo R --report F --lane <lanes/N/state.md> --sha <full sha>' "$LP" &&
  has 'Only a READY PR, and never with `gh pr merge` by hand' "$RF/lane.md" &&
  has '→ "When a PR is merged", from step 2' "$RF/lane.md" &&
  has 'VERIFY OK <pr> <full head sha>' "$SK1" && has 'VERIFY OK <pr> <full head sha>' "$LP" &&
  has '`MERGE REFUSED <pr>: <reasons>` (exit 4)' "$RF/lane.md" && has 'MERGE REFUSED {pr}: {why}' "$LP" &&
  has 'print(f"MERGE OK {pr} {sha}")' "$LP"
}
ok phrase-merge-cmd merge_cmd
ok phrase-no-hand-merge test "$(for f in "$RF"/*.md "$SK1" "$RF/../../lipok-task/SKILL.md"; do flat "$f"; echo; done | grep -oF 'gh pr merge' | wc -l | tr -d ' ')" = 1
# the watcher is armed with arm on every (re)start; task-close stops it, a closed task ends it;
# the Manager stops it by hand only to pause
watch_arm() {
  has '$W arm --repo <repo> --task <tid> --session <your local id>' "$RF/lane.md" &&
  has '$W arm --repo <repo> --task <tid> --session <your local id> --resume --ack <seq>' "$RF/lane.md" &&
  has '`WATCH RUNNING <id> pid=<pid> session=<s>`' "$SK1" && has 'WATCH RUNNING <id> pid=<pid> session=<its session>' "$WP" &&
  has 'the watcher is an earlier Manager'"'"'s) → check the `--session` you passed is your own, then arm again with the same flags plus `--adopt`' "$RF/lane.md" &&
  has '`arm --adopt` stops every live watcher of the task by identity' "$WP"
}
ok phrase-watch-arm watch_arm
ok phrase-no-watch-cmd test "$(for f in "$RF"/*.md "$SK1" "$RF/../../lipok-task/SKILL.md"; do flat "$f"; echo; done | grep -cE '\$W watch|`watch --repo')" = 0
watch_close() {
  has '`lipok.py task-close` stops the task'"'"'s watchers' "$SK1" &&
  has 'what "pause" does except stopping the watcher' "$RF/manager.md" &&
  has 'Stop it only to pause; at the task'"'"'s end `task-close` stops it' "$RF/lane.md" &&
  has '| `WATCH END closed` | the task is closed: nothing; never re-arm |' "$RF/lane.md" &&
  has 'stop the task'"'"'s watchers (lipok_watch.py), each by identity' "$LP" && has 'WATCH END closed' "$WP"
}
ok phrase-watch-close watch_close
ok phrase-no-hand-stop test "$(for f in "$RF"/*.md "$SK1" "$RF/../../lipok-task/SKILL.md"; do flat "$f"; echo; done | grep -cE 'by hand for now|does not wire it|TaskStop` the task id `worker-watch`')" = 0
# an answer to a BLOCKED after READY sends the PR back; the worker sets REVIEWED, then READY again
blocked_ready_again() {
  has 'Every answer that keeps the PR also sets `$A set $L pr-status=REDIRECTED`' "$RF/lane.md" &&
  has '`REVIEWED` while the PR stands as it was, then `READY <key> — <report>` again' "$RF/worker.md" &&
  has 'lane-state status is {st}, not REVIEWED' "$LP"
}
ok phrase-blocked-ready-again blocked_ready_again
# the usage guard: exit 5, the Manager's commands and wait, the watcher's USAGE-RESUME, what each role does when held
TK="$RF/../../lipok-task/SKILL.md"
ok phrase-guard-exit5 has '5 held by the usage guard (`chunk`, `item`, `bump` only: one line `REFUSED usage-guard: …`' "$SK1"
ok phrase-guard-hub-timeout has '`hub run`'"'"'s own 5 is `TIMEOUT`' "$SK1"
ok phrase-guard-cmds has '`usage-guard set|enable|disable|status [--json]|resume`, `config show|set`' "$SK1"
ok phrase-guard-watch-part has '`USAGE-RESUME <session>` among them after a usage limit' "$SK1"
ok phrase-guard-set has '`$A usage-guard set --5h 90 --weekly 95` (`90`, never `90%`). One limit named → only its option (`--weekly 85`); the other stays.' "$RF/manager.md"
ok phrase-guard-enable has '`$A usage-guard enable`: typing the 90/95 again would replace their numbers' "$RF/manager.md"
ok phrase-guard-readback has 'After each change, show what the command printed back, in the user'"'"'s language: both limits, on or off (its last line `GUARD …`), automatic resume (`auto_resume`)' "$RF/manager.md"
ok phrase-guard-cannot has 'a request already sent passes the limit a little, and 100 leaves no reserve' "$RF/manager.md"
ok phrase-guard-cannot-wake has 'nor is a session of which only a subagent was stopped' "$RF/manager.md"
ok phrase-guard-status has '"usage status" → `$A usage-guard status --json`' "$RF/manager.md"
ok phrase-guard-wait has "while sleep 60 && \$A usage-guard status --json | grep -qE '\"ok\": false|\"state\": \"(DRAINING|PAUSED_USAGE|WAITING_RESET)\"'; do :; done" "$RF/manager.md"
# the wait in manager.md, as written there, matches a held account in `usage-guard status --json` and lets go once it is not
guard_wait_grep() {
  local h re rc=1; h=$(mktemp -d) || return 1
  re=$(grep -o "status --json | grep -qE '[^']*'" "$RF/manager.md" | head -1 | sed "s/^status --json | grep -qE '//; s/'\$//")
  if [ -n "$re" ] && LIPOK_HOME="$h" $A usage-guard set --5h 90 --weekly 95 --now 2030-01-01T10:00:00Z > /dev/null &&
     printf '%s' '{"provider":"claude","source":"usage","measured_at":"2030-01-01T10:00:00Z","raw":{"rateLimits":[{"kind":"five_hour","percentUsed":89,"resetsAt":"2030-01-01T12:00:00Z"},{"kind":"seven_day","percentUsed":10,"resetsAt":"2030-01-05T10:00:00Z"}]}}' |
       LIPOK_HOME="$h" $A usage-guard publish --now 2030-01-01T10:00:00Z > /dev/null &&
     LIPOK_HOME="$h" $A usage-guard status --json --now 2030-01-01T10:01:00Z | grep -qE "$re" &&
     ! LIPOK_HOME="$h" $A usage-guard status --json --now 2030-01-01T10:16:00Z | grep -qE "$re"; then rc=0; fi
  rm -rf "$h"; return $rc
}
ok phrase-guard-wait-works guard_wait_grep
ok phrase-guard-wait-pending has '`$A set $L pending="usage <background task id>"`' "$RF/manager.md"
ok phrase-guard-by-hand has 'and only `$A usage-guard resume` ends it' "$RF/manager.md"
ok phrase-guard-pause-first has '`$A set $L paused=yes` first (the usage guard then wakes none of its sessions), then `PAUSE <ck>`' "$RF/manager.md"
ok phrase-guard-pause-old hasnt '(`lane.md`, "Stopping the watcher"); `set paused=yes`' "$RF/manager.md"
ok phrase-guard-pending-resume has 'A lane whose `pending` is `usage …` or `limit …` gets no `RESUME` now: step 6 acts on it.' "$RF/manager.md"
ok phrase-guard-worker-own-msg has 'unless you are at work or wait for an answer (`PLAN`, `DECISION`, `BLOCKED`): then change nothing' "$RF/worker.md"
ok phrase-guard-resume-last has '`set paused=no`, last.' "$RF/manager.md"
ok phrase-guard-exit-paused has 'On its exit, a lane with `paused: yes` gets neither `chunk` nor `RESUME`: its `pending` stays for the user'"'"'s "resume".' "$RF/manager.md"
ok phrase-guard-exit-others has 'The other lanes it holds: `pending=none`' "$RF/manager.md"
ok phrase-guard-auto-resume-off has 'With `auto_resume` off the same after a confirmed reset: the account stays suspended (`WAITING_RESET`, or `PAUSED_USAGE` while a session is still stopping; `by_hand`).' "$RF/manager.md"
ok phrase-guard-raised-limit has 'a limit raised above the last reading at once while that reading is fresh, else at the next one' "$RF/manager.md"
ok phrase-guard-pause-suspended has 'A lane whose worker'"'"'s account is suspended (`usage-guard status`): its stopped worker cannot answer, so `paused=yes` is enough for it; the others get `PAUSE` as above; then stop the watcher.' "$RF/manager.md"
ok phrase-guard-not-resume has 'The usage guard'"'"'s automatic message to this session after a reset is not "resume"' "$RF/manager.md"
ok phrase-guard-usage-resume has '| `lane<N>:USAGE-RESUME <session>`, `usage:USAGE-RESUME <session>` |' "$RF/lane.md"
ok phrase-guard-no-claim has 'so no `usage-guard claim` or `take` of yours' "$RF/lane.md"
ok phrase-guard-silence has 'Its stderr lines that start with `WATCH usage-guard:` name a fault of the guard' "$RF/lane.md"
ok phrase-guard-limit-row has 'the provider'"'"'s own limit: the usage guard did not stop this turn, so it does not wake it either' "$RF/lane.md"
ok phrase-guard-blocked-row has 'One held by the usage guard (it quotes `REFUSED usage-guard`, or a subagent the guard did not start)' "$RF/lane.md"
ok phrase-guard-chunk-refused has 'exit 5 (`REFUSED usage-guard: …`) → `manager.md`, "Usage limits"' "$RF/lane.md"
ok phrase-guard-worker-held has '**Exit 5** (`REFUSED usage-guard: …`, nothing written): the usage guard holds new work.' "$RF/worker.md"
ok phrase-guard-worker-fix has 'no executor, and no FIX or SYNC of an open PR either' "$RF/worker.md"
ok phrase-guard-worker-line has '(after `item` there is no new key: `BLOCKED <ck> — <note>`' "$RF/worker.md"
ok phrase-guard-worker-executor has 'An executor the guard does not start is held the same way, with the guard'"'"'s words' "$RF/worker.md"
ok phrase-guard-worker-finished has 'Finished work needs no launch and is still reported' "$RF/worker.md"
ok phrase-guard-item-agent has 'An `Agent` call that the usage guard denies' "$RF/item.md"
ok phrase-item-wsl-bash has 'From Python on Windows a bare `bash` in `subprocess` is WSL'"'"'s' "$RF/item.md"
ok phrase-guard-task has '("set the limits to 90/95", "usage status", the guard on or off)' "$TK"
# the plan links of a lane item; Resume restarts a usage wait only after paused=no; the guard's docs
# as merged (each check fails on the texts before)
ok phrase-plan-link-worker has 'The plan line names its plan item right after the slug, by the item'"'"'s whole title or by its id' "$RF/worker.md"
ok phrase-plan-link-rewrite has 'rewrite the line (`$A set $LS item="<slug> — <id>: …"`) before its PR'"'"'s `verify-pr`' "$RF/worker.md"
ok phrase-plan-stage-final has 'is merged with its last sub-item, and is final then: `plan add` under it is refused' "$RF/../SKILL.md"
ok phrase-chunk-done-unmerged has 'its end, `UNMERGED in the plan: …`, lists them: act on each' "$RF/lane.md"
ok phrase-guard-wait-after-unpause has 'Only then, if a lane'"'"'s `pending` is `usage …`, start the wait again ("Usage limits"), one for all such lanes' "$RF/manager.md"
ok phrase-guard-restart-chunk has 'a lane among them with no chunk on it (its `chunk` of yours was refused) gets the next chunk' "$RF/manager.md"
ok phrase-guard-one-wait has 'a wait already running takes a newly held lane too' "$RF/manager.md"
ok phrase-guard-denied-windows has 'it may give no figures or reset times: read them from `status --json`' "$RF/manager.md"
DG="$HERE/../docs/usage-guard"
ok phrase-docs-core-callers has 'with `claim` and `take` under the holder `lipok-watch <watcher id>`' "$DG/core.md"
ok phrase-docs-core-draining-ages has 'A DRAINING gate holds only while its reading is fresh (`fresh_until`)' "$DG/core.md"
ok phrase-docs-core-old hasnt 'Nothing in Lipok does either yet' "$DG/core.md"
ok phrase-docs-commands-old hasnt 'Nothing stops a session yet' "$DG/commands.md"
ok phrase-docs-commands-resume has 'A live session'"'"'s mod resumes it within about 30 seconds' "$DG/commands.md"
ok phrase-docs-mod-installed hasnt 'does not install this folder yet' "$RF/../../lipok-guard/README.md"
# a lane paused by hand is not resumed by a timer's or a wait's exit; Resume acts on what they left,
# and starts no second wait; who is not told to go on (each check fails on the texts before)
ok phrase-pause-limit-timer has 'a lane with `paused: yes` gets no `RESUME`, its `pending` stays for the user'"'"'s "resume"' "$RF/lane.md"
ok phrase-pause-usage-resume has '"usage limit lifted, continue" (a lane with `paused: yes` by now gets none: the user'"'"'s "resume" sends it)' "$RF/lane.md"
ok phrase-pause-stall-timer has 'as a dead turn (`RESUME`; none to a lane with `paused: yes` by then: the user'"'"'s "resume" sends it)' "$RF/lane.md"
ok phrase-resume-limit-pending has 'A lane whose `pending` is `limit <timer id>`: the timer still runs → its exit sends the `RESUME`; it is gone and the reset has passed → `RESUME <key>`' "$RF/manager.md"
ok phrase-resume-one-wait has 'but only when the background task its `pending` names no longer runs (a pause without a restart leaves it running: never two waits)' "$RF/manager.md"
ok phrase-resume-old-timer hasnt '`pending` names a timer that is gone → act as on its exit' "$RF/manager.md"
for f in "$HERE/../README.md" "$HERE/../CHANGELOG.md" "$DG/commands.md"; do
  ok "phrase-told-once-but-$(basename "$f" .md)" has 'a session whose last turn you stopped (Stop, Esc), which its mod does not wake (you write in it, or a task'"'"'s watcher has the Manager tell it 10 minutes later), and, with `auto_resume` off, every session until `usage-guard resume`' "$f"
done
ok phrase-resume-limit-note has 'A `RESUME` that a lane skipped in step 4 gets later carries step 4'"'"'s note too.' "$RF/manager.md"
ok phrase-pause-limit-own-timer has 'On the timer, while `pending` still names it: a lane with `paused: yes`' "$RF/lane.md"
ok phrase-told-once-limit has '**Not every stopped session is told to go on:** a lane paused by hand stays paused' "$HERE/../CHANGELOG.md"
# end instruction phrases

# lipok.py hub: the arguments go to lipok_hub.py beside lipok.py unchanged; its stdout, stderr,
# last line and exit code come back unchanged. Both entries run on one temporary LIPOK_HOME.
HUBPY="$(dirname "$PY")/lipok_hub.py"
mkdir -p "$T/hub/home/hub" "$T/hub/out"
hub_both() { # hub_both <name> <expected exit> <args...>: both entries give that exit and the same bytes
  local name="$1" ex="$2"; shift 2
  LIPOK_HOME="$T/hub/home" $A hub "$@" > "$T/hub/out/a.out" 2> "$T/hub/out/a.err"; local ra=$?
  LIPOK_HOME="$T/hub/home" python -I "$HUBPY" "$@" > "$T/hub/out/b.out" 2> "$T/hub/out/b.err"; local rb=$?
  # the clock moves between the two runs: a record's time and age fields are blanked first
  for f in a.out b.out; do
    sed -E 's/"(t|started|heartbeat|since|ended)": "[^"]*"/"\1": "-"/g; s/"([a-z_]*age_s|wait_s)": [0-9.]+/"\1": 0/g' "$T/hub/out/$f" > "$T/hub/out/$f.n"
  done
  if [ "$ra" = "$ex" ] && [ "$rb" = "$ex" ] && cmp -s "$T/hub/out/a.out.n" "$T/hub/out/b.out.n" \
     && cmp -s "$T/hub/out/a.err" "$T/hub/out/b.err"; then PASS=$((PASS+1))
  else FAIL=$((FAIL+1)); echo "FAIL hub-$name: rc=$ra/$rb (want $ex)"; diff "$T/hub/out/a.out.n" "$T/hub/out/b.out.n" | head -5; fi
}
hub_both none 2
t hub-none-last 0 "USAGE lipok_hub.py <command> ..." -- tail -1 "$T/hub/out/a.out"
hub_both unknown 2 bogus
t hub-unknown-last 0 "USAGE unknown hub command: bogus" -- tail -1 "$T/hub/out/a.out"
hub_both not-built 2 report
hub_both usage 2 config-check --repo o
hub_both no-config 3 config-check --repo o/r --json
t hub-no-config-last 0 "NO HUB CONFIG $T/hub/home/projects/o-r/hub.json" -- tail -1 "$T/hub/out/a.out"
# status --json with a live reservation in it, so the record compared is not an empty one
echo '{"cpu": 9, "ws_gb": 16, "commit_gb": 30}' > "$T/hub/home/hub/machine.json"
t hub-reserve 0 "RESERVED r-" -- env LIPOK_HOME="$T/hub/home" $A hub reserve --repo o/r --class office --holder hubtest
hub_both status 0 status --json
t hub-status-has-reservation 0 '"holder": "hubtest"' -- cat "$T/hub/out/a.out"
# a job's own exit and last line reach the caller through hub run
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) HBE=windows ;; *) HBE=posix ;; esac
mkdir -p "$T/hub/home/projects/o-r"
printf 'import sys\nprint("GATE FAIL")\nsys.exit(5)\n' > "$T/hub/out/job.py"
cat > "$T/hub/home/projects/o-r/hub.json" <<JEOF
{"repo": "o/r", "jobs": {"fail": {"class": "office", "backend": "$HBE", "cmd": "python -I '$T/hub/out/job.py'",
  "result": {"exit_code": true, "last_line": "GATE PASS"}}}}
JEOF
LIPOK_HOME="$T/hub/home" $A hub run --repo o/r --job fail > "$T/hub/out/run-a.out" 2>&1; ra=$?
LIPOK_HOME="$T/hub/home" python -I "$HUBPY" run --repo o/r --job fail > "$T/hub/out/run-b.out" 2>&1; rb=$?
t hub-run-rc 0 "4 4" -- echo "$ra $rb"
t hub-run-last 0 "GATE FAIL" -- tail -1 "$T/hub/out/run-a.out"
t hub-run-same-last 0 "" -- test "$(tail -1 "$T/hub/out/run-a.out")" = "$(tail -1 "$T/hub/out/run-b.out")"
t hub-run-history 0 "2" -- python -I -c "import glob,sys; print(sum(len(open(f).read().splitlines()) for f in glob.glob(sys.argv[1] + '/*.jsonl')))" "$T/hub/home/hub/history"
# lipok.py's usage names the entry
t hub-in-usage 2 "hub <command> ..." -- $A

# --- the execution state: the commands that change a task record keyed events in its log ------
# (docs/state/schema.md) through lipok_state.py beside lipok.py, loaded only by those commands; an
# engine refusal or error is one STATE line on stderr and the command's own result stands.
SE="$T/home/se"; rm -rf "$SE"; mkdir -p "$SE/home/projects/o-r" "$SE/plans"
cp "$LIPOK_HOME/projects/o-r/project.json" "$SE/home/projects/o-r/"
cat > "$SE/q.py" <<'P'
import json, sys
# q.py <events.jsonl> <event> [field=value ...]: how many records of that event carry those values
# q.py <events.jsonl> dupkeys: how many keys are carried twice; order <ev> ...: first index of each
recs = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if l.strip()]
if sys.argv[2] == "dupkeys":
    ks = [r["key"] for r in recs if "key" in r]; print(len(ks) - len(set(ks)))
elif sys.argv[2] == "order":
    names = [r["event"] for r in recs]; print(" ".join(str(names.index(e)) if e in names else "-" for e in sys.argv[3:]))
else:
    want = dict(a.split("=", 1) for a in sys.argv[3:])
    print(sum(1 for r in recs if r["event"] == sys.argv[2] and all(str(r.get(k)) == v for k, v in want.items())))
P
Q() { python -I "$SE/q.py" "$@" | tr -d '\r'; }
SA() { LIPOK_HOME="$SE/home" $A "$@"; }
serr() { LIPOK_HOME="$SE/home" $A "$@" 2>&1 >/dev/null | tr -d '\r'; }   # its stderr alone
sout() { LIPOK_HOME="$SE/home" $A "$@" 2>/dev/null | tr -d '\r'; }       # its stdout alone
# lines <cmd...>: "<number of stderr lines>:<stderr>"
lines() { local e; e=$(serr "$@"); printf '%s:%s\n' "$(printf '%s' "$e" | grep -c .)" "$e"; }
printf '# P\n## Progress\n- [ ] 1. Parser\n- [ ] 2. Renderer\n- [ ] 3. Fonts\n' > "$SE/plans/PLAN.md"
# task-new: task.created, then the import of its plan, before any chunk folder; the plan path stored absolute
t se-task-new 0 "TASK t1" -- bash -c "cd '$SE/plans' && LIPOK_HOME='$SE/home' python -I '$PY' task-new --repo o/r --title Se --plan PLAN.md"
ST="$SE/home/projects/o-r/tasks/t1"; EV="$ST/events.jsonl"; SL="$ST/lanes/1/state.md"
t se-plan-abs 0 "OK" -- python -I -c "import json,os,sys; p=json.load(open(sys.argv[1]))['plan']; print('OK' if os.path.isabs(p) and os.path.samefile(p, sys.argv[2]) else p)" "$ST/task.json" "$SE/plans/PLAN.md"
t se-created 0 "1" -- Q "$EV" task.created key=task-new:t1 title=Se
t se-imported 0 "1" -- Q "$EV" plan.imported items=3 source=PLAN.md
t se-imported-order 0 "0 4" -- Q "$EV" order task.created plan.imported
t se-no-chunk-folder 0 "" -- test -z "$(ls -A "$ST/chunks")"
SA set "$SL" worker=wk-1 >/dev/null
# chunk: chunk.handed_out, and item.handed_out for the items its brief names once there is one
t se-chunk 0 "CHUNK-KEY t1/L1/K1" -- SA chunk "$SL" --chunk K1
t se-chunk-ev 0 "1" -- Q "$EV" chunk.handed_out chunk=K1 lane=1 key=chunk:t1/L1/K1
t se-chunk-no-brief 0 "0" -- Q "$EV" item.handed_out
printf 'CHUNK: t1/L1/K1\nITEMS:\n- [ ] 1. Parser\n- [ ] 2. Renderer\nAREA: src/**\n' > "$ST/chunks/K1/brief.md"
SA set "$SL" chunk-status=DONE >/dev/null
t se-chunk-force 0 "CHUNK-KEY t1/L1/K1" -- SA chunk "$SL" --chunk K1 --force
t se-chunk-once 0 "1" -- Q "$EV" chunk.handed_out
t se-handout 0 "2" -- Q "$EV" item.handed_out chunk=K1 lane=1 owner=wk-1
t se-handout-1 0 "1" -- Q "$EV" item.handed_out id=1 key=chunk:t1/L1/K1:1
t se-handout-2 0 "1" -- Q "$EV" item.handed_out id=2 key=chunk:t1/L1/K1:2
# item / bump: item.started for the brief's item the line names, attempt N from the lane state
SLS="$ST/chunks/K1/lane-state.md"
t se-item 0 "KEY t1/L1/K1/parser#1" -- SA item "$SLS" --chunk K1 --slug parser --item "parser — 1. Parser · touches: src/p"
t se-item-handout-once 0 "3" -- Q "$EV" item.handed_out
# (a brief of several items: the lane item is a sub-item of the item its line names, handed out once)
t se-item-sub 0 "1" -- Q "$EV" item.added id=1.1 parent=1 key=item-added:t1/L1/K1/parser
t se-item-sub-out 0 "1" -- Q "$EV" item.handed_out id=1.1 chunk=K1 lane=1 key=chunk:t1/L1/K1:1.1
t se-started 0 "1" -- Q "$EV" item.started id=1.1 attempt=1 owner=wk-1 key=item:t1/L1/K1/parser#1
t se-bump 0 "KEY t1/L1/K1/parser#2" -- SA bump "$SLS"
t se-bumped 0 "1" -- Q "$EV" item.started id=1.1 attempt=2 key=item:t1/L1/K1/parser#2
# verify-pr --lane: pr.verified and item.ready on VERIFY OK, once per PR head; nothing on a FAIL
mkdir -p "$ST/chunks/K1/reports"; SR="$ST/chunks/K1/reports/parser.md"
printf 'STATUS: REVIEWED\nKEY: t1/L1/K1/parser#2\nHEAD: abc1234\nTESTS: run 3, failed 0\nSABOTAGES: caught 1 of 1\nREVIEW: rounds 1, open majors 0\nBOTS: answered 0 of 0\nGATE: %s\n---\nu\n---\nPLAN-NOTE: n\n' "$G" > "$SR"
SA set "$SL" chunk-status=WORKING >/dev/null
SA set "$SLS" status=REVIEWED >/dev/null   # the lane guard
t se-vp-fail 4 "VERIFY FAIL" -- env FAKE_GH_CASE=draft LIPOK_HOME="$SE/home" $A verify-pr 7 --repo o/r --report "$SR" --lane "$SL"
t se-vp-fail-verified 0 "0" -- Q "$EV" pr.verified
t se-vp-fail-ready 0 "0" -- Q "$EV" item.ready
t se-vp-ok 0 "VERIFY OK 7 abc1234" -- env FAKE_GH_CASE=good LIPOK_HOME="$SE/home" $A verify-pr 7 --repo o/r --report "$SR" --lane "$SL"
t se-vp-again 0 "VERIFY OK 7 abc1234" -- env FAKE_GH_CASE=good LIPOK_HOME="$SE/home" $A verify-pr 7 --repo o/r --report "$SR" --lane "$SL"
t se-vp-last-line 0 "VERIFY OK 7 abc1234" -- bash -c "FAKE_GH_CASE=good LIPOK_HOME='$SE/home' python -I '$PY' verify-pr 7 --repo o/r --report '$SR' --lane '$SL' 2>&1 | tr -d '\r' | tail -n 1"
t se-verified 0 "1" -- Q "$EV" pr.verified pr=7 sha=abc1234def5678 verdict=OK id=1.1 key=verify:7:abc1234def5678
t se-ready 0 "1" -- Q "$EV" item.ready id=1.1 pr=7 sha=abc1234def5678 key=ready:7:abc1234def5678
# book: pr.merged and item.merged for the item carrying the PR; ALREADY BOOKED records nothing new
t se-book 0 "BOOKED 7 fedcba9" -- env FAKE_GH_CASE=merged LIPOK_HOME="$SE/home" $A book "$SL" 7 --repo o/r
t se-book-again 0 "ALREADY BOOKED 7" -- env FAKE_GH_CASE=merged LIPOK_HOME="$SE/home" $A book "$SL" 7 --repo o/r
t se-pr-merged 0 "1" -- Q "$EV" pr.merged pr=7 sha=fedcba9 key=book:7 id=None
t se-item-merged 0 "1" -- Q "$EV" item.merged id=1.1 pr=7 key=book:7:item
t se-plan-merged 0 "1.1:merged 1:handed_out" -- python -I -c "import json,sys; st={i['id']: i['status'] for i in json.load(open(sys.argv[1]))['items']}; print('1.1:%s 1:%s' % (st.get('1.1'), st.get('1')))" "$ST/plan.json"
# a PR no item carries: pr.merged alone (history) and one STATE line; the booking stands
SA set "$SL" pr=none pr-status=none >/dev/null
export FAKE_GH_CASE=merged
t se-book-unmapped 0 "1:STATE item.merged: PR #8 is no item of the plan" -- lines book "$SL" 8 --repo o/r
unset FAKE_GH_CASE
t se-book-unmapped-booked 0 "7,8" -- SA get "$SL" booked
t se-book-unmapped-pr 0 "1" -- Q "$EV" pr.merged pr=8 key=book:8
t se-book-unmapped-item 0 "0" -- Q "$EV" item.merged pr=8
# the engine refuses (item 1 is merged: no new attempt): one STATE line on stderr, the result stands
t se-refused-stdout 0 "" -- test "$(sout bump "$SLS")" = "KEY t1/L1/K1/parser#3"
t se-refused-rc 0 "KEY t1/L1/K1/parser#4" -- SA bump "$SLS"
t se-refused-line 0 "1:STATE item.started: transition:" -- lines bump "$SLS"
# an item line that names none of the brief's items: no event, one STATE line
SA set "$SLS" status=MERGED >/dev/null
t se-noitem 0 "1:STATE item.started: t1/L1/K1/other#1 names no item of the plan" -- lines item "$SLS" --chunk K1 --slug other --item "other — tidy up"
t se-noitem-none 0 "0" -- Q "$EV" item.started key=item:t1/L1/K1/other#1
# line CHUNK_DONE: chunk.done, and item.merged for each brief item whose sub-items are all final;
# an item with none merged stays, and one STATE line names it; sent again, nothing is recorded twice
t se-chunk-done 0 "1:STATE item.merged: 2 stays handed_out (no merged sub-item with a PR)" -- lines line "$SL" CHUNK_DONE t1/L1/K1
t se-chunk-done-again 0 "LINE CHUNK_DONE" -- SA line "$SL" CHUNK_DONE t1/L1/K1
t se-chunk-done-ev 0 "1" -- Q "$EV" chunk.done chunk=K1 lane=1 key=chunk-done:t1/L1/K1
t se-chunk-done-merged 0 "1" -- Q "$EV" item.merged id=1 pr=7 sha=fedcba9 key=chunk-done:t1/L1/K1:1
t se-chunk-done-open 0 "0" -- Q "$EV" item.merged id=2
t se-chunk-done-plan 0 "K1:done 1:merged 2:handed_out" -- python -I -c "import json,sys; p=json.load(open(sys.argv[1])); st={i['id']: i['status'] for i in p['items']}; print('K1:%s 1:%s 2:%s' % (p['chunks']['K1']['status'], st.get('1'), st.get('2')))" "$ST/plan.json"
# a brief that names a merged item: only the live ones are handed out, and nothing is refused
SA set "$SL" chunk-status=DONE >/dev/null
mkdir -p "$ST/chunks/K2"; printf 'CHUNK: t1/L1/K2\nITEMS:\n- [ ] 1. Parser\n- [ ] 3. Fonts\nAREA: x\n' > "$ST/chunks/K2/brief.md"
t se-handout-final 0 "0:" -- lines chunk "$SL" --chunk K2
t se-handout-final-live 0 "1" -- Q "$EV" item.handed_out id=3 chunk=K2
t se-handout-final-merged 0 "0" -- Q "$EV" item.handed_out id=1 chunk=K2
t se-no-dup-keys 0 "0" -- Q "$EV" dupkeys
# task-close: task.closed once, though the task is closed again
t se-close 0 "CLOSED t1" -- SA task-close --repo o/r
echo t1 > "$SE/home/projects/o-r/active"
t se-close-again 0 "CLOSED t1" -- SA task-close --repo o/r
t se-closed 0 "1" -- Q "$EV" task.closed key=task-close:t1
# a task without a plan: plan.imported with no items; its lane items name nothing, and say nothing
t se-task-noplan 0 "TASK t2" -- SA task-new --repo o/r --title Bare
ST2="$SE/home/projects/o-r/tasks/t2"; SLS2="$ST2/chunks/K1/lane-state.md"
t se-noplan-imported 0 "1" -- Q "$ST2/events.jsonl" plan.imported items=0 source=None
SA chunk "$ST2/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
t se-noplan-quiet 0 "0:" -- lines item "$SLS2" --chunk K1 --slug a --item "x"
# a task of Lipok 1.1.0 (no events.jsonl, no plan.json) is migrated once, on its first touch
rm -f "$ST2/events.jsonl" "$ST2/plan.json"
t se-migrate-once 0 "1:STATE migrated: t2 from its Lipok 1.1.0 files" -- lines bump "$SLS2"
t se-migrate-stdout 0 "" -- test "$(sout bump "$SLS2")" = "KEY t2/L1/K1/a#3"
t se-migrate-not-again 0 "0:" -- lines bump "$SLS2"
t se-migrate-ev 0 "1" -- Q "$ST2/events.jsonl" plan.imported key=migrate:plan.imported:t2
# a migrated item's next attempt is the lane state's attempt, not the log's count
printf '# P\n## Progress\n- [ ] 1. Only\n' > "$SE/plans/ONE.md"
SA task-close --repo o/r >/dev/null 2>&1
SA task-new --repo o/r --title Old --plan "$SE/plans/ONE.md" >/dev/null 2>&1
ST3="$SE/home/projects/o-r/tasks/t3"; SLS3="$ST3/chunks/K1/lane-state.md"
SA chunk "$ST3/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
printf 'CHUNK: t3/L1/K1\nITEMS:\n- [ ] 1. Only\nAREA: x\n' > "$ST3/chunks/K1/brief.md"
SA item "$SLS3" --chunk K1 --slug only --item "only" >/dev/null 2>&1
SA set "$SLS3" attempt=5 >/dev/null
rm -f "$ST3/events.jsonl" "$ST3/plan.json"
SA bump "$SLS3" >/dev/null 2>&1
t se-attempt-lane 0 "1" -- Q "$ST3/events.jsonl" item.started id=1.1 attempt=6 migrated=None
# (the brief names one item, and the migration found no sub-item for the lane item: bump adds it)
t se-attempt-lane-sub 0 "1" -- Q "$ST3/events.jsonl" item.added id=1.1 parent=1 key=item-added:t3/L1/K1/only
t se-attempt-lane-parent 0 "0" -- Q "$ST3/events.jsonl" item.started id=1
# titles that share the slug's word: item and bump give the lane item one id (the one its line names)
printf '# P\n## Progress\n- [ ] 1. Add cache layer\n- [ ] 2. cache invalidation\n' > "$SE/plans/CACHE.md"
SA task-close --repo o/r >/dev/null 2>&1
SA task-new --repo o/r --title Cache --plan "$SE/plans/CACHE.md" >/dev/null 2>&1
ST4="$SE/home/projects/o-r/tasks/t4"; SLS4="$ST4/chunks/K1/lane-state.md"
SA chunk "$ST4/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
printf 'CHUNK: t4/L1/K1\nITEMS:\n- [ ] 1. Add cache layer\n- [ ] 2. cache invalidation\nAREA: x\n' > "$ST4/chunks/K1/brief.md"
SA item "$SLS4" --chunk K1 --slug cache --item "cache — 1. Add cache layer" >/dev/null 2>&1
t se-handout-late 0 "3" -- Q "$ST4/events.jsonl" item.handed_out chunk=K1
SA bump "$SLS4" >/dev/null 2>&1
t se-slug-collide 0 "2 0" -- bash -c "echo \$(python -I '$SE/q.py' '$ST4/events.jsonl' item.started id=1.1) \$(python -I '$SE/q.py' '$ST4/events.jsonl' item.started id=2)"
# a brief that cannot be read (not UTF-8): bump's result stands, one STATE line
python -I -c "import sys; open(sys.argv[1], 'wb').write(b'ITEMS:\\n- [ ] \\xff\\n')" "$ST4/chunks/K1/brief.md"
t se-brief-unreadable 0 "KEY t4/L1/K1/cache#3" -- SA bump "$SLS4"
t se-brief-unreadable-line 0 "1:STATE item.started: Broken:" -- lines bump "$SLS4"
# a plan path that is not there: no import at task-new (one STATE line); the first command after a
# brief lists items migrates the task from its briefs, and the log goes on
SA task-close --repo o/r >/dev/null 2>&1
t se-missing-plan 0 "STATE plan.imported: no plan:" -- serr task-new --repo o/r --title Gone --plan "$SE/plans/GONE.md"
ST5="$SE/home/projects/o-r/tasks/t5"; SLS5="$ST5/chunks/K1/lane-state.md"
SA chunk "$ST5/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
printf 'CHUNK: t5/L1/K1\nITEMS:\n- [ ] Alpha\nAREA: x\n' > "$ST5/chunks/K1/brief.md"
t se-missing-migrated 0 "STATE migrated: t5" -- serr item "$SLS5" --chunk K1 --slug a --item "a — Alpha"
t se-missing-started 0 "1" -- Q "$ST5/events.jsonl" item.started id=1.1 key=item:t5/L1/K1/a#1
# a chunk whose brief names one item is that item, worked as several lane items with a PR each:
# each lane item is a sub-item of it, and the first PR merges that sub-item, not the whole item
t se-sub-item 0 "1" -- Q "$ST5/events.jsonl" item.added id=1.1 parent=1 key=item-added:t5/L1/K1/a
t se-sub-item-out 0 "1" -- Q "$ST5/events.jsonl" item.handed_out id=1.1 chunk=K1 key=chunk:t5/L1/K1:1.1
mkdir -p "$ST5/chunks/K1/reports"
printf 'STATUS: REVIEWED
KEY: t5/L1/K1/a#1
HEAD: abc1234
TESTS: run 3, failed 0
SABOTAGES: caught 1 of 1
REVIEW: rounds 1, open majors 0
BOTS: answered 0 of 0
GATE: %s
---
u
---
PLAN-NOTE: n
' "$G" > "$ST5/chunks/K1/reports/a.md"
SA set "$SLS5" status=REVIEWED >/dev/null   # the lane guard
FAKE_GH_CASE=good LIPOK_HOME="$SE/home" $A verify-pr 12 --repo o/r --report "$ST5/chunks/K1/reports/a.md" --lane "$ST5/lanes/1/state.md" >/dev/null 2>&1
FAKE_GH_CASE=merged LIPOK_HOME="$SE/home" $A book "$ST5/lanes/1/state.md" 12 --repo o/r >/dev/null 2>&1
SA set "$SLS5" status=MERGED >/dev/null
t se-sub-item-next 0 "0:" -- lines item "$SLS5" --chunk K1 --slug b --item "b — second step"
t se-sub-item-merged 0 "1.1:merged 1:handed_out 1.2:working" -- python -I -c "import json,sys; st={i['id']: i['status'] for i in json.load(open(sys.argv[1]))['items']}; print('1.1:%s 1:%s 1.2:%s' % (st.get('1.1'), st.get('1'), st.get('1.2')))" "$ST5/plan.json"
# bump and a re-run of item give the lane item its own sub-item again, and add nothing
t se-sub-bump 0 "KEY t5/L1/K1/b#2" -- SA bump "$SLS5"
t se-sub-bump-id 0 "1" -- Q "$ST5/events.jsonl" item.started id=1.2 attempt=2 key=item:t5/L1/K1/b#2
t se-sub-rerun 0 "KEY t5/L1/K1/b#1" -- SA item "$SLS5" --chunk K1 --slug b --item "b — second step" --force
t se-sub-rerun-none 0 "2" -- Q "$ST5/events.jsonl" item.added parent=1
# a slug a sibling's title names ("b — second step" names "step") gets a sub-item of its own
SA set "$SLS5" status=MERGED >/dev/null
t se-sub-named 0 "0:" -- lines item "$SLS5" --chunk K1 --slug step --item "step — third"
t se-sub-named-own 0 "1" -- Q "$ST5/events.jsonl" item.added id=1.3 parent=1 key=item-added:t5/L1/K1/step
t se-sub-named-started 0 "1" -- Q "$ST5/events.jsonl" item.started id=1.3 key=item:t5/L1/K1/step#1
# a lane-state.md book cannot read (not UTF-8): the booking stands, one STATE line
python -I -c "import sys; open(sys.argv[1], 'wb').write(b'slug: a\npr: \xff\n')" "$SLS5"
t se-book-unreadable 0 "BOOKED 11 fedcba9" -- env FAKE_GH_CASE=merged LIPOK_HOME="$SE/home" $A book "$ST5/lanes/1/state.md" 11 --repo o/r
t se-book-unreadable-ev 0 "1" -- Q "$ST5/events.jsonl" pr.merged pr=11 key=book:11
# lazy: a read-only command never loads lipok_state.py; a recording one does, and an engine that
# raises is one STATE line while the command's stdout and exit code stand
mkdir -p "$SE/stub"; cp "$PY" "$SE/stub/lipok.py"
printf 'import os\nopen(os.environ["SE_MARK"], "a").write("loaded\\n")\nraise RuntimeError("engine broken")\n' > "$SE/stub/lipok_state.py"
SB() { SE_MARK="$SE/mark" LIPOK_HOME="$SE/home" python -I "$SE/stub/lipok.py" "$@"; }
rm -f "$SE/mark"
SB get "$SLS3" slug >/dev/null; SB show "$SLS3" >/dev/null; SB set "$SLS3" turn=x >/dev/null
SB line "$ST3/lanes/1/state.md" ALIVE >/dev/null 2>&1
t se-lazy-readonly 1 "" -- test -e "$SE/mark"
t se-broken-line 0 "1:STATE bump: RuntimeError: engine broken" -- bash -c "e=\$(SE_MARK='$SE/mark' LIPOK_HOME='$SE/home' python -I '$SE/stub/lipok.py' bump '$SLS3' 2>&1 >/dev/null | tr -d '\r'); echo \"\$(printf '%s' \"\$e\" | grep -c .):\$e\""
t se-lazy-loaded 0 "loaded" -- cat "$SE/mark"
t se-broken-stdout 0 "KEY t3/L1/K1/only#8" -- bash -c "SE_MARK='$SE/mark' LIPOK_HOME='$SE/home' python -I '$SE/stub/lipok.py' bump '$SLS3' 2>/dev/null"
t se-broken-rc 0 "KEY t3/L1/K1/only#9" -- SB bump "$SLS3"
t se-broken-task-set 0 "SET title" -- SB task-set --repo o/r title=x
t se-broken-task-set-line 0 "1:STATE lipok_state.py: RuntimeError: engine broken" -- bash -c "e=\$(SE_MARK='$SE/mark' LIPOK_HOME='$SE/home' python -I '$SE/stub/lipok.py' task-set --repo o/r title=y 2>&1 >/dev/null | tr -d '\r'); echo \"\$(printf '%s' \"\$e\" | grep -c .):\$e\""
t se-broken-close-line 0 "1:STATE task-close: RuntimeError: engine broken" -- bash -c "e=\$(SE_MARK='$SE/mark' LIPOK_HOME='$SE/home' python -I '$SE/stub/lipok.py' task-close --repo o/r 2>&1 >/dev/null | tr -d '\r'); echo \"\$(printf '%s' \"\$e\" | grep -c .):\$e\""
# an engine that loads but raises on each item.handed_out: a brief of two items gives the same
# STATE line twice in one command, and it is printed once; the hand-out stands
printf '# P\n## Progress\n- [ ] 1. One\n- [ ] 2. Two\n' > "$SE/plans/TWO.md"
SA task-close --repo o/r >/dev/null 2>&1
ST6="$SE/home/projects/o-r/tasks/$(SA task-new --repo o/r --title Two --plan "$SE/plans/TWO.md" 2>/dev/null | tr -d '\r' | sed -n 's/^TASK \([^ ]*\).*/\1/p')"
SA chunk "$ST6/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
printf 'CHUNK: K1\nITEMS:\n- [ ] 1. One\n- [ ] 2. Two\nAREA: x\n' > "$ST6/chunks/K1/brief.md"
SA set "$ST6/lanes/1/state.md" chunk-status=DONE >/dev/null
mkdir -p "$SE/stub2"; cp "$PY" "$SE/stub2/lipok.py"; cp "$(dirname "$PY")/lipok_state.py" "$SE/stub2/real_state.py"
cat > "$SE/stub2/lipok_state.py" <<'P'
import os
_real = os.path.join(os.path.dirname(__file__), "real_state.py")
exec(compile(open(_real, encoding="utf-8").read(), _real, "exec"))
_emit = emit
def emit(repo, task, event, *a, **k):
    if event in os.environ.get("SE_FAIL_EV", "item.handed_out").split()             and k.get("id") == os.environ.get("SE_FAIL_ID", k.get("id")):
        raise RuntimeError("emit broken")
    return _emit(repo, task, event, *a, **k)
_add = add
def add(*a, **k):
    if os.environ.get("SE_FAIL_ADD"):
        raise RuntimeError("add broken")
    return _add(*a, **k)
P
t se-warn-once 0 "1:STATE item.handed_out: RuntimeError: emit broken" -- bash -c "e=\$(LIPOK_HOME='$SE/home' python -I '$SE/stub2/lipok.py' chunk '$ST6/lanes/1/state.md' --chunk K1 --force 2>&1 >/dev/null | tr -d '\r'); echo \"\$(printf '%s' \"\$e\" | grep -c .):\$e\""
t se-warn-once-none 0 "0" -- Q "$ST6/events.jsonl" item.handed_out
# a sub-item whose hand-out and start both failed is handed out by the next run of item, and
# item.started names it, never the brief's item
SA set "$ST6/lanes/1/state.md" chunk-status=DONE >/dev/null
SA chunk "$ST6/lanes/1/state.md" --chunk K2 >/dev/null 2>&1
printf 'CHUNK: K2\nITEMS:\n- [ ] 2. Two\nAREA: x\n' > "$ST6/chunks/K2/brief.md"; SLS6="$ST6/chunks/K2/lane-state.md"
t se-sub-orphan 0 "STATE item.handed_out: RuntimeError: emit broken" -- bash -c "SE_FAIL_ID=2.1 SE_FAIL_EV='item.handed_out item.started' LIPOK_HOME='$SE/home' python -I '$SE/stub2/lipok.py' item '$SLS6' --chunk K2 --slug x --item 'x first' 2>&1 >/dev/null"
t se-sub-orphan-added 0 "1" -- Q "$ST6/events.jsonl" item.added id=2.1 parent=2 key=item-added:t6/L1/K2/x
t se-sub-orphan-out 0 "0" -- Q "$ST6/events.jsonl" item.handed_out id=2.1
t se-sub-orphan-rerun 0 "KEY t6/L1/K2/x#1" -- SA item "$SLS6" --chunk K2 --slug x --item "x first" --force
t se-sub-orphan-out2 0 "1" -- Q "$ST6/events.jsonl" item.handed_out id=2.1 chunk=K2 key=chunk:t6/L1/K2:2.1
t se-sub-orphan-started 0 "1" -- Q "$ST6/events.jsonl" item.started id=2.1 key=item:t6/L1/K2/x#1
t se-sub-orphan-parent 0 "0" -- Q "$ST6/events.jsonl" item.started id=2
# an add that fails is a STATE line of its own; the brief's one item is never started in its place
# (its first merged PR would finish it), and the next bump adds the sub-item and starts it
SA set "$SLS6" status=MERGED >/dev/null; SA set "$ST6/lanes/1/state.md" chunk-status=DONE >/dev/null
SA chunk "$ST6/lanes/1/state.md" --chunk K3 >/dev/null 2>&1
printf 'CHUNK: K3\nITEMS:\n- [ ] 1. One\nAREA: x\n' > "$ST6/chunks/K3/brief.md"
t se-sub-add-fails 0 "STATE item.added: RuntimeError: add broken" -- bash -c "SE_FAIL_ADD=1 LIPOK_HOME='$SE/home' python -I '$SE/stub2/lipok.py' item '$ST6/chunks/K3/lane-state.md' --chunk K3 --slug y --item 'y first' 2>&1 >/dev/null"
t se-sub-add-fails-started 0 "0" -- Q "$ST6/events.jsonl" item.started id=1
# verify-pr on a lane item with no sub-item: pr.verified (history), no item.ready on the brief's item
mkdir -p "$ST6/chunks/K3/reports"
printf 'STATUS: REVIEWED\nKEY: t6/L1/K3/y#1\nHEAD: abc1234\nTESTS: run 3, failed 0\nSABOTAGES: caught 1 of 1\nREVIEW: rounds 1, open majors 0\nBOTS: answered 0 of 0\nGATE: %s\n---\nu\n---\nPLAN-NOTE: n\n' "$G" > "$ST6/chunks/K3/reports/y.md"
SA set "$ST6/chunks/K3/lane-state.md" status=REVIEWED >/dev/null   # the lane guard
t se-sub-none-verify 0 "VERIFY OK 21" -- env FAKE_GH_CASE=good LIPOK_HOME="$SE/home" $A verify-pr 21 --repo o/r --report "$ST6/chunks/K3/reports/y.md" --lane "$ST6/lanes/1/state.md"
t se-sub-none-verified 0 "1" -- Q "$ST6/events.jsonl" pr.verified pr=21 id=None
t se-sub-none-ready 0 "0" -- Q "$ST6/events.jsonl" item.ready
t se-sub-add-fails-bump 0 "KEY t6/L1/K3/y#2" -- SA bump "$ST6/chunks/K3/lane-state.md"
t se-sub-add-fails-sub 0 "1" -- Q "$ST6/events.jsonl" item.added id=1.1 parent=1 key=item-added:t6/L1/K3/y
t se-sub-add-fails-sub-started 0 "1" -- Q "$ST6/events.jsonl" item.started id=1.1 attempt=2 key=item:t6/L1/K3/y#2
# a new lane item is never taken for a finished line that mentions its slug, nor for a line led by
# another slug after a merged line's "#<pr> <sha>": each gets a sub-item of its own
printf '# P\n## Progress\n- [ ] 1. Renderer\n  - [x] design notes\n  - [ ] #14 d4e5f6a fonts — font loading\n  - [ ] Layout\n    - [ ] grid — the grid\n      - [x] cache — v1 cache (#5)\n' > "$SE/plans/REND.md"
SA task-close --repo o/r >/dev/null 2>&1
ST7="$SE/home/projects/o-r/tasks/$(SA task-new --repo o/r --title Rend --plan "$SE/plans/REND.md" 2>/dev/null | tr -d '\r' | sed -n 's/^TASK \([^ ]*\).*/\1/p')"; SLS7="$ST7/chunks/K1/lane-state.md"
SA chunk "$ST7/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
printf 'CHUNK: K1\nITEMS:\n- [ ] 1. Renderer\nAREA: x\n' > "$ST7/chunks/K1/brief.md"
t se-sub-final 0 "0:" -- lines item "$SLS7" --chunk K1 --slug notes --item "notes — release notes"
t se-sub-final-own 0 "1" -- Q "$ST7/events.jsonl" item.started id=1.4 key=item:$(basename "$ST7")/L1/K1/notes#1
SA set "$SLS7" status=MERGED >/dev/null
t se-sub-pr-lead 0 "0:" -- lines item "$SLS7" --chunk K1 --slug loading --item "loading — lazy loading"
t se-sub-pr-lead-own 0 "1" -- Q "$ST7/events.jsonl" item.started id=1.5 key=item:$(basename "$ST7")/L1/K1/loading#1
# a lane item a nested line of the plan names is that line, not a new sub-item beside it
SA set "$SLS7" status=MERGED >/dev/null
t se-sub-nested 0 "0:" -- lines item "$SLS7" --chunk K1 --slug grid --item "grid — the grid"
t se-sub-nested-own 0 "1" -- Q "$ST7/events.jsonl" item.started id=1.3.1 key=item:$(basename "$ST7")/L1/K1/grid#1
t se-sub-nested-none 0 "0" -- Q "$ST7/events.jsonl" item.added key=item-added:$(basename "$ST7")/L1/K1/grid
# a finished line led by the slug that no chunk holds is earlier work: the lane item gets a sub-item
SA set "$SLS7" status=MERGED >/dev/null
t se-sub-final-lead 0 "0:" -- lines item "$SLS7" --chunk K1 --slug cache --item "cache — v2 cache"
t se-sub-final-lead-own 0 "1" -- Q "$ST7/events.jsonl" item.started id=1.6 key=item:$(basename "$ST7")/L1/K1/cache#1
# nor does bump take a finished line that names its slug (design notes): it adds the sub-item
SA set "$SLS7" slug=design item=design status=WORKING >/dev/null
t se-sub-final-bump 0 "0:" -- lines bump "$SLS7"
t se-sub-final-bump-own 0 "1" -- Q "$ST7/events.jsonl" item.added id=1.7 key=item-added:$(basename "$ST7")/L1/K1/design
# a line led by the slug is the lane item's, though a child of it names the slug too; a child of a
# line led by another slug is that line's, never a lane item's of a slug it mentions
printf '# P\n## Progress\n- [ ] 1. Renderer\n  - [ ] layout — boxes\n    - [ ] layout tests\n  - [ ] docs — update docs\n    - [ ] api reference\n  - [ ] dup — one\n  - [ ] dup — two\n  - [ ] check dup handling\n' > "$SE/plans/LEAD.md"
SA task-close --repo o/r >/dev/null 2>&1
ST8="$SE/home/projects/o-r/tasks/$(SA task-new --repo o/r --title Lead --plan "$SE/plans/LEAD.md" 2>/dev/null | tr -d '\r' | sed -n 's/^TASK \([^ ]*\).*/\1/p')"; SLS8="$ST8/chunks/K1/lane-state.md"; K8="$(basename "$ST8")/L1/K1"
SA chunk "$ST8/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
printf 'CHUNK: K1\nITEMS:\n- [ ] 1. Renderer\nAREA: x\n' > "$ST8/chunks/K1/brief.md"
t se-lead-own 0 "0:" -- lines item "$SLS8" --chunk K1 --slug layout --item "layout — boxes"
t se-lead-own-id 0 "1" -- Q "$ST8/events.jsonl" item.started id=1.1 key=item:$K8/layout#1
t se-lead-own-none 0 "0" -- Q "$ST8/events.jsonl" item.added key=item-added:$K8/layout
SA set "$SLS8" status=MERGED >/dev/null
t se-lead-child 0 "0:" -- lines item "$SLS8" --chunk K1 --slug api --item "api — endpoints"
t se-lead-child-own 0 "1" -- Q "$ST8/events.jsonl" item.started id=1.6 key=item:$K8/api#1
# two lines led by the slug, none held: neither is guessed, nor a line that only names the slug,
# and no third is added
SA set "$SLS8" status=MERGED >/dev/null
t se-lead-two 0 "1:STATE item.started: $K8/dup#1 names no item of the plan" -- lines item "$SLS8" --chunk K1 --slug dup --item "dup — three"
t se-lead-two-none 0 "0" -- Q "$ST8/events.jsonl" item.added key=item-added:$K8/dup
# a line led by the slug outside the brief's item (a later item of the plan) is never the lane item
printf '# P\n## Progress\n- [ ] 1. Parser\n- [ ] 2. lexer — later work\n' > "$SE/plans/OUT.md"
SA task-close --repo o/r >/dev/null 2>&1
ST10="$SE/home/projects/o-r/tasks/$(SA task-new --repo o/r --title Out --plan "$SE/plans/OUT.md" 2>/dev/null | tr -d '\r' | sed -n 's/^TASK \([^ ]*\).*/\1/p')"
SA chunk "$ST10/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
printf 'CHUNK: K1\nITEMS:\n- [ ] 1. Parser\nAREA: x\n' > "$ST10/chunks/K1/brief.md"
t se-own-scope 0 "0:" -- lines item "$ST10/chunks/K1/lane-state.md" --chunk K1 --slug lexer --item "lexer — now"
t se-own-scope-id 0 "1" -- Q "$ST10/events.jsonl" item.started id=1.1 key=item:$(basename "$ST10")/L1/K1/lexer#1
# a brief of several items: a sibling's line no chunk holds yet is never the lane item
printf '# P\n## Progress\n- [ ] 1. Docs\n  - [ ] api examples\n- [ ] 2. API endpoints\n' > "$SE/plans/SIB.md"
SA task-close --repo o/r >/dev/null 2>&1
ST9="$SE/home/projects/o-r/tasks/$(SA task-new --repo o/r --title Sib --plan "$SE/plans/SIB.md" 2>/dev/null | tr -d '\r' | sed -n 's/^TASK \([^ ]*\).*/\1/p')"
SA chunk "$ST9/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
printf 'CHUNK: K1\nITEMS:\n- [ ] 1. Docs\n- [ ] 2. API endpoints\nAREA: x\n' > "$ST9/chunks/K1/brief.md"
t se-sib 0 "0:" -- lines item "$ST9/chunks/K1/lane-state.md" --chunk K1 --slug api --item "api — API endpoints"
t se-sib-id 0 "1" -- Q "$ST9/events.jsonl" item.started id=2.1 key=item:$(basename "$ST9")/L1/K1/api#1
# a line another lane item started (and closed) is that item's: a slug it names gets its own sub-item
printf '# P\n## Progress\n- [ ] 1. Renderer\n  - [ ] layout grid\n  - [ ] font loading\n' > "$SE/plans/TAKEN.md"
SA task-close --repo o/r >/dev/null 2>&1
ST11="$SE/home/projects/o-r/tasks/$(SA task-new --repo o/r --title Taken --plan "$SE/plans/TAKEN.md" 2>/dev/null | tr -d '\r' | sed -n 's/^TASK \([^ ]*\).*/\1/p')"; SLS11="$ST11/chunks/K1/lane-state.md"; K11="$(basename "$ST11")/L1/K1"
SA chunk "$ST11/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
printf 'CHUNK: K1\nITEMS:\n- [ ] 1. Renderer\nAREA: x\n' > "$ST11/chunks/K1/brief.md"
t se-taken-first 0 "0:" -- lines item "$SLS11" --chunk K1 --slug grid --item "grid — fix grid gaps"
t se-taken-first-id 0 "1" -- Q "$ST11/events.jsonl" item.started id=1.1 key=item:$K11/grid#1
SA bump "$SLS11" >/dev/null 2>&1
t se-taken-bump 0 "1" -- Q "$ST11/events.jsonl" item.started id=1.1 key=item:$K11/grid#2
SA set "$SLS11" status=CLOSED >/dev/null
t se-taken 0 "0:" -- lines item "$SLS11" --chunk K1 --slug layout --item "layout — new layout engine"
t se-taken-own 0 "1" -- Q "$ST11/events.jsonl" item.started id=1.3 key=item:$K11/layout#1
# a line a migration started (the lane item then in flight) is kept for that lane item, never
# taken by a new one
printf '# P\n## Progress\n- [ ] 1. Renderer\n' > "$SE/plans/MIG.md"
SA task-close --repo o/r >/dev/null 2>&1
ST12="$SE/home/projects/o-r/tasks/$(SA task-new --repo o/r --title Mig --plan "$SE/plans/MIG.md" 2>/dev/null | tr -d '\r' | sed -n 's/^TASK \([^ ]*\).*/\1/p')"; SLS12="$ST12/chunks/K1/lane-state.md"; K12="$(basename "$ST12")/L1/K1"
SA chunk "$ST12/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
printf 'CHUNK: K1\nITEMS:\n- [ ] 1. Renderer\nAREA: x\n' > "$ST12/chunks/K1/brief.md"
SA item "$SLS12" --chunk K1 --slug grid --item "layout grid" >/dev/null 2>&1
printf '# K1\n## Progress\n- [~] layout grid\n- [ ] font loading\n' > "$ST12/chunks/K1/plan.md"
rm -f "$ST12/events.jsonl" "$ST12/plan.json"
SA chunk "$ST12/lanes/1/state.md" --chunk K1 >/dev/null 2>&1   # refused (BRIEFED), but migrates first
t se-mig-start 0 "1" -- Q "$ST12/events.jsonl" item.started id=1.1 key=migrate:item.started:1.1
SA set "$SLS12" status=CLOSED >/dev/null
t se-mig-new 0 "0:" -- lines item "$SLS12" --chunk K1 --slug layout --item "layout — new layout engine"
t se-mig-new-own 0 "1" -- Q "$ST12/events.jsonl" item.started id=1.3 key=item:$K12/layout#1
SA set "$SLS12" slug=grid "item=layout grid" status=WORKING attempt=2 >/dev/null
t se-mig-kept 0 "0:" -- lines bump "$SLS12"
t se-mig-kept-id 0 "1" -- Q "$ST12/events.jsonl" item.started id=1.1 key=item:$K12/grid#3
# --- DR-006: a brief item is merged when its chunk is done, never by its first lane item's PR ---
okkey() { # okkey <lane-state> <report>: the lane guard - lane-state REVIEWED, its key in the report
  SA set "$1" status=REVIEWED >/dev/null 2>&1; sed -i "1a KEY: $(SA get "$1" key | tr -d '\r')" "$2"; }
okrep() { printf 'STATUS: REVIEWED\nHEAD: abc1234\nTESTS: run 3, failed 0\nSABOTAGES: caught 1 of 1\nREVIEW: rounds 1, open majors 0\nBOTS: answered 0 of 0\nGATE: %s\n---\nu\n---\nPLAN-NOTE: n\n' "$G" > "$1"; }
vpbook() { # vpbook <task dir> <slug> <pr>: verify-pr --lane, then book, both quiet
  local d="$1"; mkdir -p "$d/chunks/K1/reports"; okrep "$d/chunks/K1/reports/$2.md"
  okkey "$d/chunks/K1/lane-state.md" "$d/chunks/K1/reports/$2.md"
  FAKE_GH_CASE=good LIPOK_HOME="$SE/home" $A verify-pr "$3" --repo o/r --report "$d/chunks/K1/reports/$2.md" --lane "$d/lanes/1/state.md" >/dev/null 2>&1
  FAKE_GH_CASE=merged LIPOK_HOME="$SE/home" $A book "$d/lanes/1/state.md" "$3" --repo o/r >/dev/null 2>&1; }
pst() { python -I -c "import json,sys; p=json.load(open(sys.argv[1])); st={i['id']: i['status'] for i in p['items']}; print(' '.join('%s:%s' % (k, st.get(k)) for k in sys.argv[2:]))" "$@"; }
newtask() { # newtask <plan file> <brief items...>: a task, chunk K1 on lane 1 with that brief; prints its folder
  local plan="$1"; shift; SA task-close --repo o/r >/dev/null 2>&1
  local d="$SE/home/projects/o-r/tasks/$(SA task-new --repo o/r --title D6 --plan "$plan" 2>/dev/null | tr -d '\r' | sed -n 's/^TASK \([^ ]*\).*/\1/p')"
  SA chunk "$d/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
  { printf 'CHUNK: K1\nITEMS:\n'; for i in "$@"; do printf -- '- [ ] %s\n' "$i"; done; printf 'AREA: x\n'; } > "$d/chunks/K1/brief.md"
  printf '%s\n' "$d"; }
# a brief of one item, two lane items: the first PR merges its sub-item only; CHUNK_DONE with the
# second still open records chunk.done and leaves the item (one STATE line); sent again once the
# second is merged, it merges the item with the highest-numbered PR, and a third time records nothing
printf '# P\n## Progress\n- [ ] 1. Engine\n- [ ] 2. Docs\n' > "$SE/plans/D6A.md"
DA=$(newtask "$SE/plans/D6A.md" "1. Engine"); KA="$(basename "$DA")/L1/K1"
SA item "$DA/chunks/K1/lane-state.md" --chunk K1 --slug core --item "core — the engine core" >/dev/null 2>&1
vpbook "$DA" core 31
t d6-one-first-pr 0 "1.1:merged 1:handed_out" -- pst "$DA/plan.json" 1.1 1
SA set "$DA/chunks/K1/lane-state.md" status=MERGED >/dev/null
SA item "$DA/chunks/K1/lane-state.md" --chunk K1 --slug api --item "api — the engine api" >/dev/null 2>&1
t d6-one-open 0 "1:STATE item.merged: 1 stays handed_out (sub-items not finished: 1.2)" -- lines line "$DA/lanes/1/state.md" CHUNK_DONE "$KA"
t d6-one-open-done 0 "1" -- Q "$DA/events.jsonl" chunk.done chunk=K1 key=chunk-done:$KA
t d6-one-open-item 0 "0" -- Q "$DA/events.jsonl" item.merged id=1
vpbook "$DA" api 32
t d6-one-close 0 "0:" -- lines line "$DA/lanes/1/state.md" CHUNK_DONE "$KA"
t d6-one-close-item 0 "1" -- Q "$DA/events.jsonl" item.merged id=1 pr=32 sha=fedcba9 key=chunk-done:$KA:1
t d6-one-close-plan 0 "1:merged 1.1:merged 1.2:merged 2:pending" -- pst "$DA/plan.json" 1 1.1 1.2 2
t d6-one-done-once 0 "1" -- Q "$DA/events.jsonl" chunk.done
N0=$(grep -c . "$DA/events.jsonl")
t d6-one-again 0 "0:" -- lines line "$DA/lanes/1/state.md" CHUNK_DONE "$KA"
t d6-one-again-none 0 "$N0" -- grep -c . "$DA/events.jsonl"
t d6-one-no-dup-keys 0 "0" -- Q "$DA/events.jsonl" dupkeys
# the lane's chunk key stands in for a CHUNK_DONE sent without one
printf '# P\n## Progress\n- [ ] 1. Solo\n' > "$SE/plans/D6K.md"
DK=$(newtask "$SE/plans/D6K.md" "1. Solo")
SA item "$DK/chunks/K1/lane-state.md" --chunk K1 --slug s --item "s — solo" >/dev/null 2>&1
vpbook "$DK" s 35
t d6-nokey 0 "LINE CHUNK_DONE" -- SA line "$DK/lanes/1/state.md" CHUNK_DONE
t d6-nokey-item 0 "1" -- Q "$DK/events.jsonl" item.merged id=1 pr=35 key=chunk-done:$(basename "$DK")/L1/K1:1
# a brief of several items, two lane items on item 1: the first book closes only its sub-item and
# the second is started (no STATE line); item 1 is merged at CHUNK_DONE, item 2 (open) stays
printf '# P\n## Progress\n- [ ] 1. Parser\n- [ ] 2. Renderer\n' > "$SE/plans/D6B.md"
DB=$(newtask "$SE/plans/D6B.md" "1. Parser" "2. Renderer"); KB="$(basename "$DB")/L1/K1"; SLB="$DB/chunks/K1/lane-state.md"
t d6-two-first 0 "0:" -- lines item "$SLB" --chunk K1 --slug lex --item "lex — 1. Parser: the lexer"
t d6-two-first-sub 0 "1" -- Q "$DB/events.jsonl" item.started id=1.1 key=item:$KB/lex#1
vpbook "$DB" lex 41
t d6-two-first-pr 0 "1.1:merged 1:handed_out" -- pst "$DB/plan.json" 1.1 1
SA set "$SLB" status=MERGED >/dev/null
t d6-two-second 0 "0:" -- lines item "$SLB" --chunk K1 --slug ast --item "ast — 1. Parser: the tree"
t d6-two-second-sub 0 "1" -- Q "$DB/events.jsonl" item.started id=1.2 key=item:$KB/ast#1
t d6-two-second-parent 0 "0" -- Q "$DB/events.jsonl" item.started id=1
vpbook "$DB" ast 42
t d6-two-second-ready 0 "1" -- Q "$DB/events.jsonl" item.ready id=1.2 pr=42
SA set "$SLB" status=MERGED >/dev/null
SA item "$SLB" --chunk K1 --slug draw --item "draw — 2. Renderer" >/dev/null 2>&1
t d6-two-done 0 "1:STATE item.merged: 2 stays handed_out (sub-items not finished: 2.1)" -- lines line "$DB/lanes/1/state.md" CHUNK_DONE "$KB"
t d6-two-done-item 0 "1" -- Q "$DB/events.jsonl" item.merged id=1 pr=42 key=chunk-done:$KB:1
t d6-two-done-plan 0 "1:merged 1.1:merged 1.2:merged 2:handed_out 2.1:working" -- pst "$DB/plan.json" 1 1.1 1.2 2 2.1
# a dropped sub-item is final: alone, nothing was delivered and the item stays; with another
# merged, the item is merged
SA set "$SLB" status=DROPPED >/dev/null
LIPOK_HOME="$SE/home" python -I -c "
import importlib.util, sys; sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location('st', sys.argv[1]); st = importlib.util.module_from_spec(spec); spec.loader.exec_module(st)
st.set_status('o/r', sys.argv[2], '2.1', 'dropped')" "$(dirname "$PY")/lipok_state.py" "$(basename "$DB")"
t d6-two-dropped 0 "1:STATE item.merged: 2 stays handed_out (no merged sub-item with a PR)" -- lines line "$DB/lanes/1/state.md" CHUNK_DONE "$KB"
SA item "$SLB" --chunk K1 --slug pix --item "pix — 2. Renderer pixels" >/dev/null 2>&1
vpbook "$DB" pix 43
t d6-two-dropped-merged 0 "0:" -- lines line "$DB/lanes/1/state.md" CHUNK_DONE "$KB"
t d6-two-dropped-item 0 "1" -- Q "$DB/events.jsonl" item.merged id=2 pr=43 key=chunk-done:$KB:2
SA set "$SLB" status=MERGED >/dev/null
# a lane item whose line names none, or both, of the brief's items gets no sub-item and no start
t d6-two-none 0 "1:STATE item.started: $KB/misc#1 names no item of the plan" -- lines item "$SLB" --chunk K1 --slug misc --item "misc — tidy up"
t d6-two-none-added 0 "0" -- Q "$DB/events.jsonl" item.added key=item-added:$KB/misc
SA set "$SLB" status=MERGED >/dev/null
t d6-two-both 0 "1:STATE item.started: $KB/both#1 names no item of the plan" -- lines item "$SLB" --chunk K1 --slug both --item "both — Parser and Renderer"
t d6-two-both-added 0 "0" -- Q "$DB/events.jsonl" item.added key=item-added:$KB/both
# (and that line says what would link: the ids and whole titles of the brief's items)
SA set "$SLB" status=MERGED >/dev/null
t d6-two-none-hint 0 'to link it, start the text after the slug with one id of the brief ("1: ...") or write one whole title in it: 1 "Parser" | 2 "Renderer"' -- lines item "$SLB" --chunk K1 --slug misc2 --item "misc2 — tidy up"
SA set "$SLB" status=MERGED >/dev/null
t d6-two-none-stdout 0 "" -- test "$(sout item "$SLB" --chunk K1 --slug misc3 --item "misc3 — tidy up" | tail -n 1)" = "KEY $KB/misc3#1"
# a brief of several items: an id of the brief right after the slug names the item as its whole
# title does (5.1 is not 5.10 or 5.1.1); two ids, or an id against a title, link nothing; a line
# that links by its title alone does as before. link <task dir> <file of "<id|None> <item line>">
printf '# P\n## Progress\n- [ ] 1. Lexer\n- [ ] 2. Printer\n- [ ] 5. Install\n  - [ ] 5.1. Install, update and doctor for the mod\n  - [ ] 5.2. Parser\n  - [ ] 5.3. Parser tests\n  - [ ] 5.10. Uninstall it\n' > "$SE/plans/LNK.md"
LK=$(newtask "$SE/plans/LNK.md" "1. Lexer" "2. Printer" "5.1. Install, update and doctor for the mod" "5.2. Parser" "5.3. Parser tests" "5.10. Uninstall it"); KLK="$(basename "$LK")/L1/K1"
cat > "$SE/link.py" <<'P'
import importlib.util, pathlib, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("lp", sys.argv[1]); lp = importlib.util.module_from_spec(spec); spec.loader.exec_module(lp)
log = lp.state_log(pathlib.Path(sys.argv[2]), "worker", "item")
ids = lp.brief_ids(log, "K1")
bad = []
for row in open(sys.argv[3], encoding="utf-8").read().splitlines():
    want, line = row.split(" ", 1)
    got = str(lp.brief_parent(log, ids, line))
    if got != want:
        bad.append(f"{ascii(line)}: {got}, not {want}")
print("; ".join(bad) or f"LINKS OK {len(ids)}")
P
link() { LIPOK_HOME="$SE/home" python -I "$SE/link.py" "$PY" "$1" "$2" | tr -d '\r'; }
cat > "$SE/link-id.txt" <<'P'
5.1 install-guard — 5.1: install, update, doctor
5.1 install-guard — 5.1 install and update
5.1 install-guard — (5.1) install and update
5.1 install-guard — 5.1. install and update
5.1 install-guard — 5.1) install and update
5.1 install-guard — 5.1 — install and update
5.1 5.1: install and update
5.1 #12 b2c3d4e install-guard — 5.1: install
5.10 rm — 5.10: take it away
1 lex — 1: the tokens
1 lex — (1) the tokens
5.3 pt — 5.3: Parser tests
P
cat > "$SE/link-none.txt" <<'P'
None x — 5.1.1: a detail
None x — 5.11: another
None x — 5: the whole stage
None x — v5.1: a version
None x — 5.1, 5.2: both
None x — 5.1/5.2 both
None x — 5.1-5.3 all
None x — 5.1 and 5.2: both
None x — 5.1: install, then 5.2
None x — 2 more tests
None x — 5.1: Printer
None x — 5.2: Printer
None x — tidy up what 5.1 left
None x — Lexer and Printer
None x — 5.3: Lexer and Printer
P
cat > "$SE/link-title.txt" <<'P'
5.1 a — 5.1. Install, update and doctor for the mod · touches: bin
5.1 a — Install, update and doctor for the mod, after 5.2
1 a — 2 fixes in the Lexer
1 a — 1. Lexer: 2 passes
2 a — Printer
5.2 a — 7.7: Parser
5.10 Uninstall it
None a — Parser tests
P
t link-id 0 "LINKS OK 6" -- link "$LK" "$SE/link-id.txt"
t link-none 0 "LINKS OK 6" -- link "$LK" "$SE/link-none.txt"
t link-title 0 "LINKS OK 6" -- link "$LK" "$SE/link-title.txt"
# a checklist whose numbers are not its ids (read in file order): a number a title keeps names no id
printf '# P\n## Progress\n- [ ] 2.5 — speed\n- [ ] 2.5 — size\n- [ ] 2. Colors\n' > "$SE/plans/LNF.md"
LF=$(newtask "$SE/plans/LNF.md" "2.5 — speed" "2.5 — size" "2. Colors")
printf 'None x — 2: more\nNone x — 2.5: more\n3 x — 3: more\n' > "$SE/link-file.txt"
t link-file-order 0 "LINKS OK 3" -- link "$LF" "$SE/link-file.txt"
# the whole way of such a line: its sub-item, READY, the booking; CHUNK_DONE merges the item, and
# names each of the brief's items that stay unmerged, with its title
LK=$(newtask "$SE/plans/LNK.md" "1. Lexer" "2. Printer" "5.1. Install, update and doctor for the mod" "5.2. Parser" "5.3. Parser tests" "5.10. Uninstall it"); KLK="$(basename "$LK")/L1/K1"
SLK="$LK/chunks/K1/lane-state.md"
t link-item 0 "0:" -- lines item "$SLK" --chunk K1 --slug install-guard --item "install-guard — 5.1: install, update, doctor"
t link-item-sub 0 "1" -- Q "$LK/events.jsonl" item.added id=5.1.1 parent=5.1 key=item-added:$KLK/install-guard
vpbook "$LK" install-guard 61
t link-item-ready 0 "1" -- Q "$LK/events.jsonl" item.ready id=5.1.1 pr=61
t link-item-merged 0 "1" -- Q "$LK/events.jsonl" item.merged id=5.1.1 pr=61
lines line "$LK/lanes/1/state.md" CHUNK_DONE "$KLK" > "$SE/link-done.txt"
t link-done 0 "1:STATE item.merged: 5.2 stays handed_out (no merged sub-item with a PR)" -- cat "$SE/link-done.txt"
t link-done-names 0 'UNMERGED in the plan: 1 "Lexer" | 2 "Printer" | 5.2 "Parser" | 5.3 "Parser tests" | 5.10 "Uninstall it"' -- cat "$SE/link-done.txt"
t link-done-plan 0 "5.1:merged 5.2:handed_out 5:pending" -- pst "$LK/plan.json" 5.1 5.2 5
# --- a plan's own parent line no brief names (a stage) is merged with its last sub-item ---
stage_replay() { LIPOK_HOME="$SE/home" python -I "$(dirname "$PY")/lipok_state.py" replay "$1/events.jsonl" | cmp - "$1/plan.json"; }
stage_chunk() { # stage_chunk <task dir> <chunk> <slug> <pr> <brief item>: a chunk of one item, to CHUNK_DONE
  local d="$1" k="$2" ck; ck="$(basename "$d")/L1/$k"
  if [ "$k" != K1 ]; then
    SA set "$d/lanes/1/state.md" chunk-status=DONE >/dev/null; mkdir -p "$d/chunks/$k"
    printf 'CHUNK: %s\nITEMS:\n- [ ] %s\nAREA: x\n' "$k" "$5" > "$d/chunks/$k/brief.md"
    SA chunk "$d/lanes/1/state.md" --chunk "$k" >/dev/null 2>&1
  fi
  SA item "$d/chunks/$k/lane-state.md" --chunk "$k" --slug "$3" --item "$3 — work" >/dev/null 2>&1
  mkdir -p "$d/chunks/$k/reports"; okrep "$d/chunks/$k/reports/$3.md"
  okkey "$d/chunks/$k/lane-state.md" "$d/chunks/$k/reports/$3.md"
  FAKE_GH_CASE=good LIPOK_HOME="$SE/home" $A verify-pr "$4" --repo o/r --report "$d/chunks/$k/reports/$3.md" --lane "$d/lanes/1/state.md" >/dev/null 2>&1
  FAKE_GH_CASE=merged LIPOK_HOME="$SE/home" $A book "$d/lanes/1/state.md" "$4" --repo o/r >/dev/null 2>&1
  lines line "$d/lanes/1/state.md" CHUNK_DONE "$ck"; }
printf '# P\n## Progress\n- [ ] 1. Release\n  - [ ] 1.1. Core\n    - [ ] 1.1.1. Read\n    - [ ] 1.1.2. Write\n  - [ ] 1.2. Docs\n- [ ] 2. Later\n' > "$SE/plans/STG.md"
SG=$(newtask "$SE/plans/STG.md" "1.1.1. Read")
t stage-first 0 "0:" -- stage_chunk "$SG" K1 rd 101 "1.1.1. Read"
t stage-first-plan 0 "1:pending 1.1:pending 1.1.1:merged" -- pst "$SG/plan.json" 1 1.1 1.1.1
t stage-last 0 "0:" -- stage_chunk "$SG" K2 wr 102 "1.1.2. Write"
t stage-last-plan 0 "1:pending 1.1:merged 1.1.2:merged" -- pst "$SG/plan.json" 1 1.1 1.1.2
t stage-last-ev 0 "1" -- Q "$SG/events.jsonl" item.merged id=1.1 pr=102 sha=fedcba9 key=sub-items-merged:1.1
t stage-last-mark 0 "  - [x] 1.1. Core" -- cat "$SE/plans/STG.md"
# the last open sub-item dropped finishes the parent above it as well
t stage-drop 0 "SET 1.2 dropped" -- SA plan set --repo o/r 1.2 dropped
t stage-drop-plan 0 "1:merged 1.2:dropped 2:pending" -- pst "$SG/plan.json" 1 1.2 2
t stage-replay 0 "" -- stage_replay "$SG"
t stage-again 0 "0:" -- lines line "$SG/lanes/1/state.md" CHUNK_DONE "$(basename "$SG")/L1/K2"
t stage-once 0 "1" -- Q "$SG/events.jsonl" item.merged id=1
# a stage an older version left pending is merged by the CHUNK_DONE sent again; a parent a brief
# names waits for its own chunk, and one set to blocked by hand stays
printf '# P\n## Progress\n- [ ] 1. Release\n  - [ ] 1.1. Core\n- [ ] 2. Site\n  - [ ] 2.1. Pages\n- [ ] 3. Shop\n  - [ ] 3.1. Cart\n' > "$SE/plans/STO.md"
SO=$(newtask "$SE/plans/STO.md" "1.1. Core" "2.1. Pages" "3.1. Cart"); KSO="$(basename "$SO")/L1/K1"
mkdir -p "$SO/chunks/K9"; printf 'CHUNK: K9\nITEMS:\n- [ ] 2. Site\nAREA: x\n' > "$SO/chunks/K9/brief.md"
SA plan set --repo o/r 3 working >/dev/null 2>&1; SA plan set --repo o/r 3 blocked >/dev/null 2>&1
SA line "$SO/lanes/1/state.md" CHUNK_DONE "$KSO" >/dev/null 2>&1
for i in 1.1 2.1 3.1; do LIPOK_HOME="$SE/home" python -I "$(dirname "$PY")/lipok_state.py" set o/r "$(basename "$SO")" $i merged pr=11${i%%.*} >/dev/null; done
t stage-old 0 "1:pending 1.1:merged 2:pending 3:blocked" -- pst "$SO/plan.json" 1 1.1 2 3
t stage-old-again 0 "0:" -- lines line "$SO/lanes/1/state.md" CHUNK_DONE "$KSO"
t stage-old-plan 0 "1:merged 2:pending 3:blocked" -- pst "$SO/plan.json" 1 2 3
t stage-old-ev 0 "1" -- Q "$SO/events.jsonl" item.merged id=1 pr=111 key=sub-items-merged:1
# in a brief of several items, a sub-item whose hand-out and start failed is found again by the
# next run of item, handed out and started; the brief's item is never started in its place
printf '# P\n## Progress\n- [ ] 1. Alpha\n- [ ] 2. Beta\n' > "$SE/plans/D6C.md"
DC=$(newtask "$SE/plans/D6C.md" "1. Alpha" "2. Beta"); KC="$(basename "$DC")/L1/K1"
t d6-orphan 0 "STATE item.handed_out: RuntimeError: emit broken" -- bash -c "SE_FAIL_ID=2.1 SE_FAIL_EV='item.handed_out item.started' LIPOK_HOME='$SE/home' python -I '$SE/stub2/lipok.py' item '$DC/chunks/K1/lane-state.md' --chunk K1 --slug b --item 'b — Beta first' 2>&1 >/dev/null"
t d6-orphan-out 0 "0" -- Q "$DC/events.jsonl" item.handed_out id=2.1
t d6-orphan-rerun 0 "0:" -- lines item "$DC/chunks/K1/lane-state.md" --chunk K1 --slug b --item "b — Beta first" --force
t d6-orphan-out2 0 "1" -- Q "$DC/events.jsonl" item.handed_out id=2.1 chunk=K1 key=chunk:$KC:2.1
t d6-orphan-started 0 "1" -- Q "$DC/events.jsonl" item.started id=2.1 key=item:$KC/b#1
t d6-orphan-one 0 "1" -- Q "$DC/events.jsonl" item.added parent=2
t d6-orphan-parent 0 "0" -- Q "$DC/events.jsonl" item.started id=2
# a late CHUNK_DONE (a chunk the lane has left, handed out and not done) is refused as before and
# records nothing
SA set "$DC/lanes/1/state.md" chunk-status=DONE >/dev/null; SA chunk "$DC/lanes/1/state.md" --chunk K2 >/dev/null 2>&1
N0=$(grep -c . "$DC/events.jsonl")
t d6-late 4 "LATE CHUNK_DONE" -- SA line "$DC/lanes/1/state.md" CHUNK_DONE "$KC"
t d6-late-none 0 "$N0" -- grep -c . "$DC/events.jsonl"
# an engine refusal (the chunk's hand-out was never recorded) and an engine error: one STATE line,
# the line's stdout and exit code stand
printf '# P\n## Progress\n- [ ] 1. Gamma\n' > "$SE/plans/D6R.md"
SA task-close --repo o/r >/dev/null 2>&1
DR="$SE/home/projects/o-r/tasks/$(SA task-new --repo o/r --title D6R --plan "$SE/plans/D6R.md" 2>/dev/null | tr -d '\r' | sed -n 's/^TASK \([^ ]*\).*/\1/p')"; KR="$(basename "$DR")/L1/K1"
SE_FAIL_EV=chunk.handed_out LIPOK_HOME="$SE/home" python -I "$SE/stub2/lipok.py" chunk "$DR/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
printf 'CHUNK: K1\nITEMS:\n- [ ] 1. Gamma\nAREA: x\n' > "$DR/chunks/K1/brief.md"
SA item "$DR/chunks/K1/lane-state.md" --chunk K1 --slug g --item "g — gamma" >/dev/null 2>&1
vpbook "$DR" g 61
t d6-refused 0 "1:STATE chunk.done: transition: chunk K1 is not handed out" -- lines line "$DR/lanes/1/state.md" CHUNK_DONE "$KR"
t d6-refused-stdout 0 "LINE CHUNK_DONE" -- sout line "$DR/lanes/1/state.md" CHUNK_DONE "$KR"
t d6-refused-none 0 "0" -- Q "$DR/events.jsonl" chunk.done
# (its sub-item is merged, but nothing is merged in a chunk that is not recorded done)
t d6-refused-sub 0 "1.1:merged 1:handed_out" -- pst "$DR/plan.json" 1.1 1
t d6-refused-item 0 "0" -- Q "$DR/events.jsonl" item.merged id=1
t d6-broken 0 "1:STATE chunk.done: RuntimeError: emit broken" -- bash -c "e=\$(SE_FAIL_EV=chunk.done LIPOK_HOME='$SE/home' python -I '$SE/stub2/lipok.py' line '$DR/lanes/1/state.md' CHUNK_DONE 2>&1 >/dev/null | tr -d '\r'); echo \"\$(printf '%s' \"\$e\" | grep -c .):\$e\""
t d6-broken-rc 0 "LINE CHUNK_DONE" -- bash -c "SE_FAIL_EV=chunk.done LIPOK_HOME='$SE/home' python -I '$SE/stub2/lipok.py' line '$DR/lanes/1/state.md' CHUNK_DONE 2>/dev/null"
# a Lipok 1.1.0 task (no events.jsonl, no plan.json) is migrated once by CHUNK_DONE, and its
# migrated sub-items (the chunk's plan.md) merge the brief's item (a line left unticked under a
# finished one finished with it); the chunk its done.md shows done is not recorded done again
printf '# P\n## Progress\n- [ ] 1. Delta\n' > "$SE/plans/D6M.md"
DM=$(newtask "$SE/plans/D6M.md" "1. Delta"); KM="$(basename "$DM")/L1/K1"
printf '# K1\n## Progress\n- [x] one — first (#51)\n  - [ ] a detail left unticked\n- [x] two — second (#52)\n' > "$DM/chunks/K1/plan.md"
echo done > "$DM/chunks/K1/done.md"; rm -f "$DM/events.jsonl" "$DM/plan.json"
t d6-migrate 0 "1:STATE migrated: $(basename "$DM") from its Lipok 1.1.0 files" -- lines line "$DM/lanes/1/state.md" CHUNK_DONE "$KM"
t d6-migrate-item 0 "1" -- Q "$DM/events.jsonl" item.merged id=1 pr=52 key=chunk-done:$KM:1
t d6-migrate-done 0 "1 1" -- bash -c "echo \$(python -I '$SE/q.py' '$DM/events.jsonl' chunk.done) \$(python -I '$SE/q.py' '$DM/events.jsonl' chunk.done key=migrate:chunk.done:K1)"
t d6-migrate-not-again 0 "0:" -- lines line "$DM/lanes/1/state.md" CHUNK_DONE "$KM"
t d6-migrate-once 0 "1" -- Q "$DM/events.jsonl" plan.imported
# a brief of several items whose item has the plan's own lines under it: a lane item named by
# one of them is that line (as in a one-item brief), so the item is merged once both are
printf '# P\n## Progress\n- [ ] 1. Renderer\n  - [ ] layout grid\n  - [ ] font loading\n- [ ] 2. Docs\n' > "$SE/plans/D6L.md"
DL=$(newtask "$SE/plans/D6L.md" "1. Renderer" "2. Docs"); KL="$(basename "$DL")/L1/K1"; SLL="$DL/chunks/K1/lane-state.md"
t d6-lines-grid 0 "0:" -- lines item "$SLL" --chunk K1 --slug grid --item "grid — 1. Renderer: layout grid"
t d6-lines-grid-id 0 "1" -- Q "$DL/events.jsonl" item.started id=1.1 key=item:$KL/grid#1
vpbook "$DL" grid 71; SA set "$SLL" status=MERGED >/dev/null
SA item "$SLL" --chunk K1 --slug font --item "font — 1. Renderer: font loading" >/dev/null 2>&1
t d6-lines-font-id 0 "1" -- Q "$DL/events.jsonl" item.started id=1.2 key=item:$KL/font#1
t d6-lines-none-added 0 "0 0" -- bash -c "echo \$(python -I '$SE/q.py' '$DL/events.jsonl' item.added key=item-added:$KL/grid) \$(python -I '$SE/q.py' '$DL/events.jsonl' item.added key=item-added:$KL/font)"
vpbook "$DL" font 72
t d6-lines-done 0 "1:STATE item.merged: 2 stays handed_out (no merged sub-item with a PR)" -- lines line "$DL/lanes/1/state.md" CHUNK_DONE "$KL"
t d6-lines-merged 0 "1:merged 1.1:merged 1.2:merged" -- pst "$DL/plan.json" 1 1.1 1.2
# a lane item in flight with no sub-item (a 1.1.0 task of a several-item brief, migrated): verify-pr
# --lane gives it one and starts it, and book merges that sub-item, never the brief's item
printf '# P\n## Progress\n- [ ] 1. Lexer\n- [ ] 2. Printer\n' > "$SE/plans/D6F.md"
DF=$(newtask "$SE/plans/D6F.md" "1. Lexer" "2. Printer"); KF="$(basename "$DF")/L1/K1"; SLF="$DF/chunks/K1/lane-state.md"
SA item "$SLF" --chunk K1 --slug tok --item "tok — 1. Lexer: tokens" >/dev/null 2>&1
printf '# P\n## Progress\n- [ ] 1. Lexer\n- [ ] 2. Printer\n' > "$SE/plans/D6F.md"
rm -f "$DF/events.jsonl" "$DF/plan.json"
mkdir -p "$DF/chunks/K1/reports"; okrep "$DF/chunks/K1/reports/tok.md"; okkey "$SLF" "$DF/chunks/K1/reports/tok.md"
FAKE_GH_CASE=good LIPOK_HOME="$SE/home" $A verify-pr 81 --repo o/r --report "$DF/chunks/K1/reports/tok.md" --lane "$DF/lanes/1/state.md" >/dev/null 2>&1
t d6-flight-sub 0 "1" -- Q "$DF/events.jsonl" item.added id=1.1 parent=1 key=item-added:$KF/tok
t d6-flight-started 0 "1" -- Q "$DF/events.jsonl" item.started id=1.1 attempt=1 key=item:$KF/tok#1
t d6-flight-ready 0 "1" -- Q "$DF/events.jsonl" item.ready id=1.1 pr=81
FAKE_GH_CASE=merged LIPOK_HOME="$SE/home" $A book "$DF/lanes/1/state.md" 81 --repo o/r >/dev/null 2>&1
t d6-flight-merged 0 "1.1:merged 1:pending" -- pst "$DF/plan.json" 1.1 1
SA set "$SLF" status=MERGED >/dev/null
t d6-flight-next 0 "0:" -- lines item "$SLF" --chunk K1 --slug cmt --item "cmt — 1. Lexer: comments"
t d6-flight-next-id 0 "1" -- Q "$DF/events.jsonl" item.started id=1.2 key=item:$KF/cmt#1
# a brief item merged before (a checklist's [x]) is passed over at CHUNK_DONE, with no STATE line
printf '# P\n## Progress\n- [x] 1. Done before\n- [ ] 2. Now\n' > "$SE/plans/D6X.md"
DX=$(newtask "$SE/plans/D6X.md" "1. Done before" "2. Now"); KX="$(basename "$DX")/L1/K1"
SA item "$DX/chunks/K1/lane-state.md" --chunk K1 --slug n --item "n — 2. Now" >/dev/null 2>&1
vpbook "$DX" n 91
t d6-final-skip 0 "0:" -- lines line "$DX/lanes/1/state.md" CHUNK_DONE "$KX"
t d6-final-skip-item 0 "1" -- Q "$DX/events.jsonl" item.merged id=2 pr=91 key=chunk-done:$KX:2
# a line the chunk holds outside the brief's items (the brief named it when it was handed out, and
# no longer does) is never a lane item's sub-item, though led by its slug
printf '# P\n## Progress\n- [ ] 1. Base\n- [ ] 2. x — later work\n' > "$SE/plans/D6O.md"
DO=$(newtask "$SE/plans/D6O.md" "1. Base" "2. x — later work"); KO="$(basename "$DO")/L1/K1"
SA item "$DO/chunks/K1/lane-state.md" --chunk K1 --slug first --item "first — 1. Base" >/dev/null 2>&1
SA set "$DO/chunks/K1/lane-state.md" status=MERGED >/dev/null
printf 'CHUNK: K1\nITEMS:\n- [ ] 1. Base\nAREA: x\n' > "$DO/chunks/K1/brief.md"
t d6-outside 0 "0:" -- lines item "$DO/chunks/K1/lane-state.md" --chunk K1 --slug x --item "x — 1. Base: more"
t d6-outside-id 0 "1" -- Q "$DO/events.jsonl" item.started id=1.2 key=item:$KO/x#1
# lane items dropped the protocol's way (the lane state's status=DROPPED): the next item drops the
# old one's sub-item, CHUNK_DONE drops the chunk's last one, and the brief item is merged
printf '# P\n## Progress\n- [ ] 1. Pi\n' > "$SE/plans/D6P.md"
DP=$(newtask "$SE/plans/D6P.md" "1. Pi"); KP="$(basename "$DP")/L1/K1"; SLP="$DP/chunks/K1/lane-state.md"
SA item "$SLP" --chunk K1 --slug a --item "a — first" >/dev/null 2>&1
vpbook "$DP" a 95; SA set "$SLP" status=MERGED >/dev/null
SA item "$SLP" --chunk K1 --slug b --item "b — second" >/dev/null 2>&1
SA set "$SLP" status=DROPPED >/dev/null
t d6-drop-next 0 "0:" -- lines item "$SLP" --chunk K1 --slug c --item "c — third"
t d6-drop-next-ev 0 "1" -- Q "$DP/events.jsonl" item.dropped id=1.2 key=drop:$KP/b#1
SA set "$SLP" status=DROPPED >/dev/null
t d6-drop-last 0 "0:" -- lines line "$DP/lanes/1/state.md" CHUNK_DONE "$KP"
t d6-drop-last-ev 0 "1" -- Q "$DP/events.jsonl" item.dropped id=1.3 key=drop:$KP/c#1
t d6-drop-merged 0 "1:merged 1.1:merged 1.2:dropped 1.3:dropped" -- pst "$DP/plan.json" 1 1.1 1.2 1.3
# a brief that names an item and its parent: one CHUNK_DONE merges the child, then the parent
printf '# P\n## Progress\n- [ ] 1. Renderer\n  - [ ] layout grid\n' > "$SE/plans/D6N.md"
DN=$(newtask "$SE/plans/D6N.md" "1. Renderer" "layout grid"); KN="$(basename "$DN")/L1/K1"
SA item "$DN/chunks/K1/lane-state.md" --chunk K1 --slug grid --item "grid — layout grid" >/dev/null 2>&1
vpbook "$DN" grid 97
t d6-nested 0 "0:" -- lines line "$DN/lanes/1/state.md" CHUNK_DONE "$KN"
t d6-nested-plan 0 "1:merged 1.1:merged 1.1.1:merged" -- pst "$DN/plan.json" 1 1.1 1.1.1
t d6-nested-pr 0 "1" -- Q "$DN/events.jsonl" item.merged id=1 pr=97 key=chunk-done:$KN:1
# the plan's own lines under a merged plan line still count: the brief item stays
printf '# P\n## Progress\n- [ ] 1. Renderer\n  - [ ] layout\n    - [ ] grid\n    - [ ] fonts\n' > "$SE/plans/D6Q.md"
DQ=$(newtask "$SE/plans/D6Q.md" "1. Renderer"); KQ="$(basename "$DQ")/L1/K1"
SA item "$DQ/chunks/K1/lane-state.md" --chunk K1 --slug layout --item "layout — the layout" >/dev/null 2>&1
vpbook "$DQ" layout 98
t d6-plan-own 0 "sub-items not finished: 1.1.1, 1.1.2" -- lines line "$DQ/lanes/1/state.md" CHUNK_DONE "$KQ"
t d6-plan-own-plan 0 "1:handed_out 1.1:merged 1.1.1:pending" -- pst "$DQ/plan.json" 1 1.1 1.1.1
# a dropped lane item's own line with detail under it: the detail is dropped first, then the line
printf '# P\n## Progress\n- [ ] 1. Pi\n  - [ ] b — second\n    - [ ] detail\n' > "$SE/plans/D6R.md"
DD=$(newtask "$SE/plans/D6R.md" "1. Pi"); KD="$(basename "$DD")/L1/K1"; SLD="$DD/chunks/K1/lane-state.md"
SA item "$SLD" --chunk K1 --slug b --item "b — second" >/dev/null 2>&1
SA set "$SLD" status=DROPPED >/dev/null
t d6-drop-detail 0 "0:" -- lines item "$SLD" --chunk K1 --slug c --item "c — third"
t d6-drop-detail-ev 0 "1" -- Q "$DD/events.jsonl" item.dropped id=1.1.1 key=drop:$KD/b#1:1.1.1
t d6-drop-detail-plan 0 "1.1:dropped 1.1.1:dropped" -- pst "$DD/plan.json" 1.1 1.1.1
# --- book: a PR several unfinished items carry (a 1.1.0 checklist line annotated with the PR its
# chunk's line carries too, migrated): the lane's item of them, else the one that is a sub-item of
# all the others; two unrelated, neither the lane's item: none, one STATE line naming them ---
sptask() { # sptask <plan file> <chunk plan.md text> <lane slug|none>: a migrated 1.1.0 task, PR 16 READY on lane 1
  local d; d=$(newtask "$1" "1. Renderer")
  printf '%s' "$2" > "$d/chunks/K1/plan.md"
  SA set "$d/lanes/1/state.md" chunk-status=WORKING pr=16 pr-status=READY >/dev/null 2>&1
  [ "$3" = none ] || printf 'task: %s\nlane: 1\nchunk: K1\nkey: %s/L1/K1/%s#2\nslug: %s\nitem: %s — x\nattempt: 2\nstatus: REVIEWED\npr: 16\n' \
    "$(basename "$d")" "$(basename "$d")" "$3" "$3" "$3" > "$d/chunks/K1/lane-state.md"
  rm -f "$d/events.jsonl" "$d/plan.json"; SA plan import --repo o/r >/dev/null 2>&1
  printf '%s\n' "$d"; }
spbook() { FAKE_GH_CASE=merged lines book "$1/lanes/1/state.md" 16 --repo o/r; }
spreplay() { LIPOK_HOME="$SE/home" python -I "$(dirname "$PY")/lipok_state.py" replay "$1/events.jsonl" | cmp - "$1/plan.json"; }
# a chain (1 and its line 1.1 carry #16), no lane item: the deepest, 1.1; CHUNK_DONE then merges 1
printf '# P\n## Progress\n- [>] 1. Renderer (#16)\n- [ ] 2. Docs\n' > "$SE/plans/SPC.md"
DSC=$(sptask "$SE/plans/SPC.md" $'# K1\n## Progress\n- [>] grid — the layout grid (#16)\n' none)
t sp-chain-carriers 0 "1:ready 1.1:ready" -- pst "$DSC/plan.json" 1 1.1
t sp-chain 0 "0:" -- spbook "$DSC"
t sp-chain-item 0 "1" -- Q "$DSC/events.jsonl" item.merged id=1.1 pr=16 key=book:16:item
t sp-chain-plan 0 "1:ready 1.1:merged" -- pst "$DSC/plan.json" 1 1.1
t sp-chain-again 0 "ALREADY BOOKED 16" -- env FAKE_GH_CASE=merged LIPOK_HOME="$SE/home" $A book "$DSC/lanes/1/state.md" 16 --repo o/r
t sp-chain-once 0 "1" -- Q "$DSC/events.jsonl" item.merged
t sp-chain-replay 0 "" -- spreplay "$DSC"
SA set "$DSC/chunks/K1/lane-state.md" status=MERGED >/dev/null 2>&1
t sp-chain-done 0 "0:" -- lines line "$DSC/lanes/1/state.md" CHUNK_DONE "$(basename "$DSC")/L1/K1"
t sp-chain-done-plan 0 "1:merged 1.1:merged" -- pst "$DSC/plan.json" 1 1.1
# two lines of one chunk carry #16 (1.1, 1.2): the lane's item, 1.2, though it is no sub-item of 1.1
printf '# P\n## Progress\n- [~] 1. Renderer\n- [ ] 2. Docs\n' > "$SE/plans/SPL.md"
SPK=$'# K1\n## Progress\n- [>] grid — the layout grid (#16)\n- [>] font — font loading (#16)\n'
DSL=$(sptask "$SE/plans/SPL.md" "$SPK" font)
t sp-lane-carriers 0 "1.1:ready 1.2:ready" -- pst "$DSL/plan.json" 1.1 1.2
t sp-lane 0 "0:" -- spbook "$DSL"
t sp-lane-item 0 "1" -- Q "$DSL/events.jsonl" item.merged id=1.2 pr=16 key=book:16:item
t sp-lane-plan 0 "1.1:ready 1.2:merged" -- pst "$DSL/plan.json" 1.1 1.2
t sp-lane-replay 0 "" -- spreplay "$DSL"
# the lane's item before the deepest: 1 carries #16 too, the lane's item is 1.1
printf '# P\n## Progress\n- [>] 1. Renderer (#16)\n- [ ] 2. Docs\n' > "$SE/plans/SPF.md"
DSF=$(sptask "$SE/plans/SPF.md" "$SPK" grid)
t sp-first-carriers 0 "1:ready 1.1:ready 1.2:ready" -- pst "$DSF/plan.json" 1 1.1 1.2
t sp-first 0 "0:" -- spbook "$DSF"
t sp-first-plan 0 "1:ready 1.1:merged 1.2:ready" -- pst "$DSF/plan.json" 1 1.1 1.2
# a chain (1.1 and its detail line 1.1.1 carry #16): the lane's item 1.1, not the deepest 1.1.1
DSD=$(sptask "$SE/plans/SPL.md" $'# K1\n## Progress\n- [>] grid — the layout grid (#16)\n  - [>] cells — the cells (#16)\n' grid)
t sp-lane-first-carriers 0 "1.1:ready 1.1.1:ready" -- pst "$DSD/plan.json" 1.1 1.1.1
t sp-lane-first 0 "0:" -- spbook "$DSD"
t sp-lane-first-plan 0 "1.1:merged 1.1.1:ready" -- pst "$DSD/plan.json" 1.1 1.1.1
# the lane's item only when its lane state names the PR: another PR there, the deepest 1.1.1
DSO=$(sptask "$SE/plans/SPL.md" $'# K1\n## Progress\n- [>] grid — the layout grid (#16)\n  - [>] cells — the cells (#16)\n' grid)
SA set "$DSO/chunks/K1/lane-state.md" pr=99 >/dev/null 2>&1
t sp-lane-other-pr 0 "0:" -- spbook "$DSO"
t sp-lane-other-pr-plan 0 "1.1:ready 1.1.1:merged" -- pst "$DSO/plan.json" 1.1 1.1.1
# a lane item that cannot be read (its brief is not UTF-8): one STATE line, the deepest still merged
printf '# P\n## Progress\n- [>] 1. Renderer (#16)\n- [ ] 2. Docs\n' > "$SE/plans/SPU.md"   # its own: CHUNK_DONE above marked SPC.md
DSU=$(sptask "$SE/plans/SPU.md" $'# K1\n## Progress\n- [>] grid — the layout grid (#16)\n' grid)
printf 'CHUNK: K1\nITEMS:\n- [ ] 1. Renderer \xff\n' > "$DSU/chunks/K1/brief.md"
t sp-unreadable 0 "1:STATE item.merged:" -- spbook "$DSU"
t sp-unreadable-plan 0 "1:ready 1.1:merged" -- pst "$DSU/plan.json" 1 1.1
# the same two, no lane item: a real ambiguity, merged neither; the booking and pr.merged stand
DSA=$(sptask "$SE/plans/SPL.md" "$SPK" none)
t sp-ambiguous 0 "1:STATE item.merged: PR #16 is carried by 1.1, 1.2: none is the lane's item or a sub-item of all the others" -- spbook "$DSA"
t sp-ambiguous-booked 0 "16" -- SA get "$DSA/lanes/1/state.md" booked
t sp-ambiguous-pr 0 "1" -- Q "$DSA/events.jsonl" pr.merged pr=16 key=book:16
t sp-ambiguous-item 0 "0" -- Q "$DSA/events.jsonl" item.merged pr=16
t sp-ambiguous-plan 0 "1.1:ready 1.2:ready" -- pst "$DSA/plan.json" 1.1 1.2
# one of the two already merged: the other alone carries #16, as for one carrier
DSM=$(sptask "$SE/plans/SPL.md" $'# K1\n## Progress\n- [x] grid — the layout grid (#16)\n- [>] font — font loading (#16)\n' none)
t sp-merged-carrier 0 "0:" -- spbook "$DSM"
t sp-merged-carrier-plan 0 "1.1:merged 1.2:merged" -- pst "$DSM/plan.json" 1.1 1.2
t sp-merged-carrier-item 0 "1" -- Q "$DSM/events.jsonl" item.merged id=1.2 key=book:16:item
# only CHUNK_DONE loads the engine: the other lines stay read-only for it
rm -f "$SE/mark"
for k in ALIVE PLAN READY MERGED; do SB line "$ST3/lanes/1/state.md" "$k" >/dev/null 2>&1; done
t d6-lazy-lines 1 "" -- test -e "$SE/mark"
SB line "$ST3/lanes/1/state.md" CHUNK_DONE >/dev/null 2>&1
t d6-lazy-chunk-done 0 "loaded" -- cat "$SE/mark"
# no __pycache__ beside the scripts after a recording command and a hub command
mkdir -p "$SE/clean"; for f in lipok.py lipok_state.py lipok_hub.py lipok_runner.py; do cp "$(dirname "$PY")/$f" "$SE/clean/$f"; done
LIPOK_HOME="$SE/home" python -I "$SE/clean/lipok.py" bump "$SLS3" >/dev/null 2>&1
LIPOK_HOME="$SE/home" python -I "$SE/clean/lipok.py" hub >/dev/null 2>&1
t se-clean-recorded 0 "1" -- Q "$ST3/events.jsonl" item.started key=item:t3/L1/K1/only#10
t se-no-pycache 1 "" -- test -e "$SE/clean/__pycache__"
# one lock implementation: lipok.py locks and writes task.json with lipok_state.py's functions
t se-one-lock 0 "ONE LOCK" -- python -I -c "
import importlib.util, os, sys; sys.dont_write_bytecode = True   # no __pycache__ beside the script
spec = importlib.util.spec_from_file_location('lipok', sys.argv[1]); L = importlib.util.module_from_spec(spec); spec.loader.exec_module(L)
st = L.load_state(); calls = []
real_lock, real_write = st.file_lock, st.write_atomic
st.file_lock = lambda p, timeout=30: (calls.append('lock'), real_lock(p, timeout))[1]
st.write_atomic = lambda p, t: (calls.append('write'), real_write(p, t))[1]
tj = os.path.join(sys.argv[2], 'task.json')
with L.file_lock(tj):
    L.write_atomic(tj, open(tj, encoding='utf-8').read())
with L.file_lock(os.path.join(sys.argv[2], 'lanes', '1', 'state.md')):
    pass
print('ONE LOCK' if calls == ['lock', 'write'] else calls)" "$PY" "$ST3"
# gate-run (above, on this suite's task t1): gate.passed / gate.failed with each run's verdict, key gate:<job>
t se-gate-events 0 "GATE EVENTS OK" -- python -I -c "
import glob, json, os, sys
recs = [json.loads(l) for l in open(sys.argv[1], encoding='utf-8') if l.strip()]
ev = {r['key']: r for r in recs if r['event'] in ('gate.passed', 'gate.failed')}
bad, n = [], 0
for f in glob.glob(os.path.join(sys.argv[2], '**', 'gate-result.json'), recursive=True):
    g = json.load(open(f, encoding='utf-8')); n += 1; r = ev.get('gate:' + g['job'])
    want = 'gate.passed' if g['verdict'] == 'PASS' else 'gate.failed'
    if r is None or r['event'] != want or r['verdict'] != g['verdict'] or r['sha'] != g['sha']:
        bad.append((f, g['verdict'], r and r['event']))
print('GATE EVENTS OK' if n >= 5 and not bad and {'gate.passed', 'gate.failed'} <= {r['event'] for r in ev.values()} else (n, bad))" "$TD/events.jsonl" "$GR"

# --- sessions: lipok.py registers the Manager (task-set manager=) and each lane's worker (set
# worker= / worker-dir=, or its next line), marks a sign of life on every line it stamps, and ends
# the task's sessions at task-close; DECISION, BLOCKED and ANSWERED lines record the item's wait.
SS="$T/home/ss"; rm -rf "$SS"; mkdir -p "$SS/home/projects/o-r" "$SS/home/projects/o-q" "$SS/plans" "$SS/mgr dir"
cp "$LIPOK_HOME/projects/o-r/project.json" "$SS/home/projects/o-r/"
SB() { LIPOK_HOME="$SS/home" $A "$@"; }
sberr() { LIPOK_HOME="$SS/home" $A "$@" 2>&1 >/dev/null | tr -d '\r'; }
sblines() { local e; e=$(sberr "$@"); printf '%s:%s\n' "$(printf '%s' "$e" | grep -c .)" "$e"; }
# sj <id> <field>: a field of the session's file ("-" when there is no file)
sj() { python -I -c "import json,os,sys; p=sys.argv[1]; print(json.load(open(p))[sys.argv[2]] if os.path.isfile(p) else '-')" "$SS/home/sessions/$1.json" "$2" | tr -d '\r'; }
# sjf <id> <field>...: those fields of its file, on one line; sended <id>...: "set" or None for each one's ended
sjf() { python -I -c "import json,sys; r=json.load(open(sys.argv[1])); print(*[r[k] for k in sys.argv[2:]])" "$SS/home/sessions/$1.json" "${@:2}" | tr -d '\r'; }
sended() { python -I -c "import json,os,sys; print(*[('set' if json.load(open(os.path.join(sys.argv[1], i + '.json')))['ended'] else None) for i in sys.argv[2:]])" "$SS/home/sessions" "$@" | tr -d '\r'; }
# sold <id>: its last_seen put back two hours, as after a silence
sold() { python -I -c "import json,sys; p=sys.argv[1]; r=json.load(open(p)); r['last_seen']='2020-01-01T00:00:00Z'; open(p,'w').write(json.dumps(r)+'\n')" "$SS/home/sessions/$1.json"; }
# indir <folder> <cmd...>: the command run from that folder
indir() { ( cd "$1" && shift && "$@" ); }
# SSB: lipok.py beside an engine that marks its load and raises (lazy loading)
mkdir -p "$SS/stub"; cp "$PY" "$SS/stub/lipok.py"
printf 'import os\nopen(os.environ["SS_MARK"], "a").write("loaded\\n")\nraise RuntimeError("engine broken")\n' > "$SS/stub/lipok_state.py"
SSB() { SS_MARK="$SS/mark" LIPOK_HOME="$SS/home" python -I "$SS/stub/lipok.py" "$@"; }
printf '# P\n## Progress\n- [ ] 1. Parser\n- [ ] 2. Renderer\n' > "$SS/plans/PLAN.md"
SB task-new --repo o/r --title Ss --plan "$SS/plans/PLAN.md" >/dev/null 2>&1
SST="$SS/home/projects/o-r/tasks/t1"; SEV="$SST/events.jsonl"; SL1="$SST/lanes/1/state.md"
# task-set manager=<id>: the Manager's session, its folder the one task-set ran in
t ss-manager 0 "0:" -- indir "$SS/mgr dir" sblines task-set --repo o/r manager=mgr-1
t ss-manager-file 0 "manager o/r t1 None" -- sjf mgr-1 role project task lane
t ss-manager-folder 0 "OK" -- python -I -c "import json,os,sys; f=json.load(open(sys.argv[1]))['folder']; print('OK' if os.path.samefile(f, sys.argv[2]) and '\\\\' not in f else f)" "$SS/home/sessions/mgr-1.json" "$SS/mgr dir"
t ss-manager-ev 0 "1" -- Q "$SEV" session.registered sid=mgr-1 role=manager key=session:mgr-1:registered
# set again (the same session takes the task over again): a sign of life, no second event
t ss-manager-again 0 "0:" -- sblines task-set --repo o/r manager=mgr-1
t ss-manager-once 0 "1" -- Q "$SEV" session.registered sid=mgr-1
# other keys, and manager=none, register nothing
t ss-manager-none 0 "SET manager,title" -- SB task-set --repo o/r manager=none title=Ss
t ss-manager-none-file 0 "-" -- sj none id
SB task-set --repo o/r manager=mgr-1 >/dev/null 2>&1
# set worker=<id>: registered once the lane state also names its folder (the LANE line's)
t ss-worker-nodir 0 "0:" -- sblines set "$SL1" worker=wk-1
t ss-worker-nodir-file 0 "-" -- sj wk-1 id
t ss-worker-nodir-line 0 "0:" -- sblines line "$SL1" LANE
t ss-worker-nodir-still 0 "-" -- sj wk-1 id
t ss-worker-dir 0 "0:" -- sblines set "$SL1" worker-dir=C--x--wt-1
t ss-worker-file 0 "worker o/r t1 1 C--x--wt-1" -- sjf wk-1 role project task lane folder
t ss-worker-ev 0 "1" -- Q "$SEV" session.registered sid=wk-1 role=worker lane=1 key=session:wk-1:registered
# both set at once (a replaced worker) registers at that set
SL2="$SST/lanes/2/state.md"
SB task-set --repo o/r lanes=2 >/dev/null
mkdir -p "$SST/lanes/2"; cp "$SL1" "$SL2"; SB set "$SL2" lane=2 worker=none worker-dir=none >/dev/null
t ss-worker-pair 0 "0:" -- sblines set "$SL2" worker=wk-2 worker-dir=C--x--wt-2 branch-name=b2
t ss-worker-pair-ev 0 "1" -- Q "$SEV" session.registered sid=wk-2 lane=2
# a lane state that names its worker without this version's set (written before it): its next
# line registers it; LANE included
python -I -c "import sys; p=sys.argv[1]; s=open(p).read().replace('worker: wk-2', 'worker: wk-3').replace('worker-dir: C--x--wt-2', 'worker-dir: C--x--wt-3'); open(p,'w').write(s)" "$SL2"
t ss-line-register 0 "LINE LANE" -- SB line "$SL2" LANE 2
t ss-line-register-ev 0 "1" -- Q "$SEV" session.registered sid=wk-3 lane=2 key=session:wk-3:registered
t ss-line-register-dir 0 "C--x--wt-3" -- sj wk-3 folder
# every line stamped: session_seen. After an hour of silence one session.seen; within the hour
# none, and last_seen is still written
sold wk-1
t ss-seen 0 "0:" -- sblines line "$SL1" PLAN
t ss-seen-ev 0 "1" -- Q "$SEV" session.seen sid=wk-1 key=session:wk-1:seen:2020-01-01T00:00:00Z
t ss-seen-stamp 0 "" -- test "$(sj wk-1 last_seen)" != 2020-01-01T00:00:00Z
t ss-seen-hour 0 "LINE PLAN" -- SB line "$SL1" PLAN
t ss-seen-once 0 "1" -- Q "$SEV" session.seen sid=wk-1
# the Manager runs every line it stamps: a sign of its life too
sold mgr-1
t ss-mgr-seen 0 "0:" -- sblines line "$SL1" ALIVE
t ss-mgr-seen-ev 0 "1" -- Q "$SEV" session.seen sid=mgr-1 key=session:mgr-1:seen:2020-01-01T00:00:00Z
# a late line is recorded nowhere: no sign of life either
SB chunk "$SL1" --chunk K1 >/dev/null 2>&1
sold wk-1; sold mgr-1
t ss-late 4 "LATE PLAN t1/L1/K9" -- SB line "$SL1" PLAN t1/L1/K9
t ss-late-mgr 0 "2020-01-01T00:00:00Z" -- sj mgr-1 last_seen
t ss-late-stamp 0 "2020-01-01T00:00:00Z" -- sj wk-1 last_seen
t ss-late-ev 0 "1" -- Q "$SEV" session.seen sid=wk-1
# ANSWERED is the Manager's own mark: no sign of the worker's life
t ss-answered-quiet 0 "ANSWERED (no decision wait open)" -- SB line "$SL1" ANSWERED
t ss-answered-mgr 0 "" -- test "$(sj mgr-1 last_seen)" != 2020-01-01T00:00:00Z
t ss-answered-stamp 0 "2020-01-01T00:00:00Z" -- sj wk-1 last_seen
t ss-answered-ev 0 "1" -- Q "$SEV" session.seen sid=wk-1
# DECISION from the plan stage (a chunk key): the brief's items, handed out first when the brief
# came after `chunk` (with item's keys), wait on the decision; sent again, nothing is recorded twice
printf 'CHUNK: t1/L1/K1\nITEMS:\n- [ ] 1. Parser\nAREA: x\n' > "$SST/chunks/K1/brief.md"
t ss-decision-chunk 0 "0:" -- sblines line "$SL1" DECISION t1/L1/K1
t ss-decision-chunk-out 0 "1" -- Q "$SEV" item.handed_out id=1 chunk=K1 lane=1 key=chunk:t1/L1/K1:1
t ss-decision-chunk-ev 0 "1" -- Q "$SEV" item.decision id=1 key=decision:t1/L1/K1:1#1
t ss-decision-chunk-again 0 "0:" -- sblines line "$SL1" DECISION t1/L1/K1
t ss-decision-chunk-once 0 "1" -- Q "$SEV" item.decision
t ss-decision-chunk-other 0 "0" -- Q "$SEV" item.decision id=2
# ANSWERED: an item nobody started since its hand-out is handed out again (the engine's answer)
t ss-answered 0 "ANSWERED after" -- SB line "$SL1" ANSWERED
t ss-answered-out 0 "1" -- Q "$SEV" item.handed_out id=1 chunk=K1 lane=1 key=answered:1#1
t ss-answered-again 0 "0:" -- sblines line "$SL1" ANSWERED
t ss-answered-again-ev 0 "2" -- Q "$SEV" item.handed_out id=1
t ss-answered-once 0 "0" -- Q "$SEV" item.answered
# BLOCKED with an item key: the lane item's sub-item is blocked; ANSWERED answers it (it was started)
SB item "$SST/chunks/K1/lane-state.md" --chunk K1 --slug parser --item "parser — 1. Parser" >/dev/null 2>&1
t ss-blocked 0 "LINE BLOCKED" -- SB line "$SL1" BLOCKED t1/L1/K1/parser#1
t ss-blocked-ev 0 "1" -- Q "$SEV" item.blocked id=1.1 key=blocked:t1/L1/K1/parser#1:1.1#1
t ss-blocked-again 0 "0:" -- sblines line "$SL1" BLOCKED t1/L1/K1/parser#1
t ss-blocked-once 0 "1" -- Q "$SEV" item.blocked
t ss-blocked-answered 0 "ANSWERED after" -- SB line "$SL1" ANSWERED
t ss-blocked-answered-ev 0 "1" -- Q "$SEV" item.answered id=1.1 key=answered:1.1#1
# a second question on the same attempt, after the answer: the next n of its key
t ss-blocked-second 0 "0:" -- sblines line "$SL1" BLOCKED t1/L1/K1/parser#1
t ss-blocked-second-ev 0 "1" -- Q "$SEV" item.blocked id=1.1 key=blocked:t1/L1/K1/parser#1:1.1#2
t ss-decision-item 0 "0:" -- sblines line "$SL1" DECISION t1/L1/K1/parser#1
t ss-decision-item-ev 0 "1" -- Q "$SEV" item.decision id=1.1 key=decision:t1/L1/K1/parser#1:1.1#1
SB line "$SL1" ANSWERED >/dev/null 2>&1
t ss-answered-second 0 "1" -- Q "$SEV" item.answered id=1.1 key=answered:1.1#2
t ss-plan-working 0 "1.1:working" -- python -I -c "import json,sys; st={i['id']: i['status'] for i in json.load(open(sys.argv[1]))['items']}; print('1.1:%s' % st.get('1.1'))" "$SST/plan.json"
# BLOCKED after READY: the answer leaves the item working, whatever happens to the PR next; when
# the PR stays READY, verify-pr on the same head makes it ready again under the next key, and a
# verify-pr while it is ready records nothing twice
ssst() { python -I -c "import json,sys; st={i['id']: i['status'] for i in json.load(open(sys.argv[1]))['items']}; print('1.1:%s' % st.get('1.1'))" "$SST/plan.json" | tr -d '\r'; }
mkdir -p "$SST/chunks/K1/reports"; SSR="$SST/chunks/K1/reports/parser.md"
printf 'STATUS: REVIEWED\nKEY: t1/L1/K1/parser#1\nHEAD: abc1234\nTESTS: run 3, failed 0\nSABOTAGES: caught 1 of 1\nREVIEW: rounds 1, open majors 0\nBOTS: answered 0 of 0\nGATE: %s\n---\nu\n---\nPLAN-NOTE: n\n' "$G" > "$SSR"
SB set "$SST/chunks/K1/lane-state.md" status=REVIEWED >/dev/null 2>&1   # the lane guard
ssvp() { env FAKE_GH_CASE=good LIPOK_HOME="$SS/home" $A verify-pr 7 --repo o/r --report "$SSR" --lane "$SL1"; }
t ss-ready-vp 0 "VERIFY OK 7 abc1234" -- ssvp
t ss-ready-vp-ev 0 "1" -- Q "$SEV" item.ready id=1.1 pr=7 key=ready:7:abc1234def5678
t ss-ready-blocked 0 "0:" -- sblines line "$SL1" BLOCKED t1/L1/K1/parser#1
t ss-ready-answered 0 "0:" -- sblines line "$SL1" ANSWERED
t ss-ready-working 0 "1.1:working" -- ssst
t ss-ready-answer-once 0 "1" -- Q "$SEV" item.ready id=1.1
t ss-ready-vp-again 0 "VERIFY OK 7 abc1234" -- ssvp
t ss-ready-again-ev 0 "1" -- Q "$SEV" item.ready id=1.1 pr=7 key=ready:7:abc1234def5678#2
t ss-ready-again 0 "1.1:ready" -- ssst
t ss-ready-vp-third 0 "VERIFY OK 7 abc1234" -- ssvp
t ss-ready-once 0 "2" -- Q "$SEV" item.ready id=1.1
# a late DECISION records no wait
t ss-decision-late 4 "LATE DECISION" -- SB line "$SL1" DECISION t1/L1/K1/parser#7
t ss-decision-late-ev 0 "1" -- Q "$SEV" item.decision id=1.1
# engine refusals are one STATE line each; the command's result and exit code stand
t ss-refused-role 0 "1:STATE session.registered: session conflict:" -- sblines task-set --repo o/r manager=wk-1
t ss-refused-role-out 0 "SET manager in" -- SB task-set --repo o/r manager=wk-1
t ss-refused-id 0 "1:STATE session.registered: bad session id:" -- sblines task-set --repo o/r manager=bad.
t ss-refused-worker 0 "SET worker=mgr-1" -- SB set "$SL2" worker=mgr-1
t ss-refused-worker-line 0 "1:STATE session.registered: session conflict:" -- sblines set "$SL2" worker=mgr-1
SB task-set --repo o/r manager=mgr-1 >/dev/null 2>&1
SB set "$SL2" worker=wk-3 >/dev/null 2>&1
# a session of another project's task is not this task's
SB task-new --repo o/q --title Other >/dev/null 2>&1
SB task-set --repo o/q manager=mgr-q >/dev/null 2>&1
# task-close: session.ended for every session of the task; one the engine refuses (a file written by
# hand, its id no session id) is its own STATE line and the others are still ended; closed again,
# nothing twice
printf '{"schema": 1, "id": "hand made", "role": "worker", "project": "o/r", "task": "t1", "lane": "1", "folder": "f", "registered": "2026-01-01T00:00:00Z", "last_seen": "2026-01-01T00:00:00Z", "ended": null}\n' > "$SS/home/sessions/hand made.json"
t ss-close 0 "1:STATE session.ended: bad session id:" -- sblines task-close --repo o/r
t ss-close-ev 0 "4" -- Q "$SEV" session.ended
t ss-close-mgr 0 "1" -- Q "$SEV" session.ended sid=mgr-1 key=session:mgr-1:ended
t ss-close-wk 0 "1" -- Q "$SEV" session.ended sid=wk-3 key=session:wk-3:ended
t ss-close-files 0 "set set set None" -- sended mgr-1 wk-1 wk-3 mgr-q
t ss-close-wk2 0 "1" -- Q "$SEV" session.ended sid=wk-2
rm -f "$SS/home/sessions/hand made.json"; echo t1 > "$SS/home/projects/o-r/active"
t ss-close-again 0 "0:" -- sblines task-close --repo o/r
t ss-close-once 0 "4" -- Q "$SEV" session.ended
t ss-no-dup-keys 0 "0" -- Q "$SEV" dupkeys
# a task of Lipok 1.1.0 (no events.jsonl, no plan.json) is migrated once, on the first line of its worker
SB task-new --repo o/r --title Old --plan "$SS/plans/PLAN.md" >/dev/null 2>&1
SSO="$SS/home/projects/o-r/tasks/t2"; SLO="$SSO/lanes/1/state.md"
SB chunk "$SLO" --chunk K1 >/dev/null 2>&1
rm -f "$SSO/events.jsonl" "$SSO/plan.json"
# lazy: a line on a lane whose worker has neither a folder nor a session file, in a task whose
# Manager has no session file or one that ended, and a set of any other key, never load
# lipok_state.py; a line on a lane with a worker does
ssmgr() { python -I -c "import json,sys; p=sys.argv[1]; d=json.load(open(p)); d['manager']=sys.argv[2]; open(p,'w').write(json.dumps(d))" "$SSO/task.json" "$1"; }
rm -f "$SS/mark"
ssmgr ghost; SSB line "$SLO" ALIVE >/dev/null 2>&1; SSB set "$SLO" pending=x >/dev/null 2>&1; SSB set "$SL1" pending=x >/dev/null 2>&1
ssmgr mgr-1; SSB line "$SLO" ALIVE >/dev/null 2>&1
SSB set "$SLO" worker=wk-nodir >/dev/null 2>&1; SSB line "$SLO" ALIVE >/dev/null 2>&1; SSB set "$SLO" worker=none >/dev/null 2>&1
t ss-lazy 1 "" -- test -e "$SS/mark"
SSB line "$SL1" ALIVE >/dev/null 2>&1
t ss-lazy-worker 0 "loaded" -- cat "$SS/mark"
python -I -c "import sys; p=sys.argv[1]; s=open(p).read().replace('worker: none', 'worker: wk-old').replace('worker-dir: none', 'worker-dir: C--old'); open(p,'w').write(s)" "$SLO"
t ss-migrate-once 0 "1:STATE migrated: t2 from its Lipok 1.1.0 files" -- sblines line "$SLO" PLAN t2/L1/K1
t ss-migrate-registered 0 "1" -- Q "$SSO/events.jsonl" session.registered sid=wk-old
t ss-migrate-order 0 "1" -- python -I -c "import json,sys; n=[json.loads(l)['event'] for l in open(sys.argv[1])]; print(int(n.index('plan.imported') < n.index('session.registered')))" "$SSO/events.jsonl"
t ss-migrate-not-again 0 "0:" -- sblines line "$SLO" PLAN t2/L1/K1
t ss-migrate-ev 0 "1" -- Q "$SSO/events.jsonl" plan.imported key=migrate:plan.imported:t2

# --- plan: show and next read the live plan (an agent's slice, or the whole tree) and write
# nothing; add, set and import write through lipok_state.py, whose refusal is their result.
PC="$T/home/pc"; rm -rf "$PC"; mkdir -p "$PC/home/projects/o-r" "$PC/home/projects/o-q" "$PC/plans"
cp "$LIPOK_HOME/projects/o-r/project.json" "$PC/home/projects/o-r/"
cp "$LIPOK_HOME/projects/o-r/project.json" "$PC/home/projects/o-q/"
PA() { LIPOK_HOME="$PC/home" $A "$@"; }
pout() { LIPOK_HOME="$PC/home" $A "$@" 2>/dev/null | tr -d '\r'; }
cat > "$PC/j.py" <<'P'
import json, sys
# j.py: a summary of the one JSON line `plan show|next --json` printed on stdin
lines = [l for l in sys.stdin.read().split("\n") if l.strip()]
d = json.loads(lines[-1])
K = {"id", "title", "parent", "status", "deps", "chunk", "lane", "owner", "pr", "sha", "added_by", "added_at"}
ids = lambda xs: ",".join(i["id"] for i in xs)
if "next" in d:
    print(f"lines={len(lines)} task={d['task']} next={ids(d['next'])} keys={'ok' if all(set(i) == K for i in d['next']) else 'bad'}")
else:
    p = d["progress"]
    print(f"lines={len(lines)} task={d['task']} scope={d['scope']} items={ids(d['items'])} chain={ids(d.get('chain', []))} "
          f"total={p['items']} merged={p['merged']} pending={p['pending']} working={p['working']} "
          f"chunk={json.dumps(d.get('chunk'), sort_keys=True)} synth={','.join(d['synthesized'])} "
          f"version={d['plan_version']} keys={'ok' if all(set(i) == K for i in d['items'] + d.get('chain', [])) else 'bad'}")
P
pj() { pout "$@" | python -I "$PC/j.py" | tr -d '\r'; }
# fp <folder>: every file under it with its size, mtime and hash (a read-only command changes none)
cat > "$PC/fp.py" <<'P'
import hashlib, os, sys
out = []
for root, dirs, files in os.walk(sys.argv[1]):
    dirs.sort()
    for f in sorted(files):
        p = os.path.join(root, f); s = os.stat(p)
        out.append(f"{os.path.relpath(p, sys.argv[1])} {s.st_size} {s.st_mtime_ns} {hashlib.sha256(open(p, 'rb').read()).hexdigest()}")
print(hashlib.sha256("\n".join(out).encode()).hexdigest(), len(out))
P
fp() { python -I "$PC/fp.py" "$1" | tr -d '\r'; }
# pv <task folder>: task.json's plan_version
pv() { python -I -c "import json,sys; print(json.load(open(sys.argv[1]))['plan_version'])" "$1/task.json" | tr -d '\r'; }
PST="$(dirname "$PY")/lipok_state.py"
PS() { LIPOK_HOME="$PC/home" python -I "$PST" "$@"; }
printf '# P\n## Progress\n- [x] 1. Parser\n- [ ] 2. Renderer\n- [ ] 2.1 Fonts\n- [ ] 2.2 Images\n- [ ] 3. Docs\n- [ ] 4. Release\n- [ ] 6.1 Bench\n- [ ] 6.2 Profile\n' > "$PC/plans/PLAN.md"
PA task-new --repo o/r --title Pc --plan "$PC/plans/PLAN.md" >/dev/null 2>&1
PT="$PC/home/projects/o-r/tasks/t1"; PEV="$PT/events.jsonl"
# show: the whole tree for the Manager, one line per item indented by depth, then the progress line
t pc-show 0 "PLAN t1 all items=9 merged=1 ready=0 working=0 handed_out=0 pending=8 blocked=0 decision=0 dropped=0 version=1" -- PA plan show --repo o/r
t pc-show-tree 0 "  2.1 pending Fonts" -- PA plan show --repo o/r
t pc-show-last 0 "PLAN t1 all items=9" -- bash -c "LIPOK_HOME='$PC/home' python -I '$PY' plan show --repo o/r | tail -n 1"
t pc-show-task 0 "PLAN t1 all items=9" -- PA plan show --repo o/r --task t1
t pc-show-json 0 "lines=1 task=t1 scope=all items=1,2,2.1,2.2,3,4,6,6.1,6.2 chain= total=9 merged=1 pending=8 working=0 chunk=null synth=6 version=1 keys=ok" -- pj plan show --repo o/r --json
# --item: the item's parents, then it with its sub-items; the counts are its own and its sub-items'
t pc-show-item 0 "PLAN t1 item=2.1 items=1 merged=0 ready=0 working=0 handed_out=0 pending=1" -- PA plan show --repo o/r --item 2.1
t pc-show-item-chain 0 "2 pending Renderer" -- PA plan show --repo o/r --item 2.1
t pc-show-item-json 0 "lines=1 task=t1 scope=item items=2.1 chain=2 total=1" -- pj plan show --repo o/r --item 2.1 --json
t pc-show-item-sub 0 "scope=item items=2,2.1,2.2 chain= total=3" -- pj plan show --repo o/r --item 2 --json
t pc-show-item-synth 0 "scope=item items=6.1 chain=6 total=1 merged=0 pending=1 working=0 chunk=null synth=6" -- pj plan show --repo o/r --item 6.1 --json
t pc-show-item-missing 3 "NO ITEM 9 in t1" -- PA plan show --repo o/r --item 9
t pc-show-both 2 "not both" -- PA plan show --repo o/r --item 2 --chunk K1
t pc-show-bad-item 2 "--item must be an id" -- PA plan show --repo o/r --item 2.x
t pc-show-bad-chunk 2 "--chunk must be K<n>" -- PA plan show --repo o/r --chunk 1
t pc-show-extra 2 "unexpected arguments" -- PA plan show --repo o/r all
t pc-show-chunk-missing 3 "NO CHUNK K1 in t1" -- PA plan show --repo o/r --chunk K1
t pc-show-no-task 3 "NO TASK t9" -- PA plan show --repo o/r --task t9
t pc-show-bad-task 2 "--task must be t<n>" -- PA plan show --repo o/r --task 1
t pc-show-no-active 3 "NO ACTIVE TASK" -- PA plan show --repo o/q
t pc-show-no-repo 2 "--repo must be owner/name" -- PA plan show
t pc-no-sub 2 "USAGE plan show|next|add|set|import" -- PA plan
t pc-bad-sub 2 "USAGE plan show|next|add|set|import" -- PA plan list --repo o/r
# next: pending, its deps and its parents' deps merged, no unfinished sub-item (6 is made up for
# 6.1 and 6.2; 2 has its sub-items)
t pc-next 0 "NEXT t1 6: 2.1 2.2 3 4 6.1 6.2" -- PA plan next --repo o/r
t pc-next-line 0 "2.1 pending Fonts" -- PA plan next --repo o/r
t pc-next-json 0 "lines=1 task=t1 next=2.1,2.2,3,4,6.1,6.2 keys=ok" -- pj plan next --repo o/r --json
t pc-next-extra 2 "unexpected arguments" -- PA plan next --repo o/r 2
# add: the next id under the parent, plan_version raised by the engine; the same command again
# adds nothing and prints the id the first one added
t pc-add 0 "ADDED 2.3 version=2" -- PA plan add --repo o/r --parent 2 "Tables" --deps 2.1
t pc-add-retry 0 "ALREADY ADDED 2.3" -- PA plan add --repo o/r --parent 2 "Tables" --deps 2.1
t pc-add-retry-once 0 "1" -- Q "$PEV" item.added title=Tables
t pc-add-retry-version 0 "2" -- pv "$PT"
t pc-add-dup-deps 0 "ALREADY ADDED 2.3" -- PA plan add --repo o/r --parent 2 "Tables" --deps 2.1,2.1
t pc-add-other-deps 0 "ADDED 2.4 version=3" -- PA plan add --repo o/r --parent 2 "Tables" --deps 2.2
t pc-add-key 0 "ADDED 2.5 version=4" -- PA plan add --repo o/r --parent 2 "Shapes" --key shapes-1
t pc-add-key-retry 0 "ALREADY ADDED 2.5" -- PA plan add --repo o/r --parent 2 "Shapes" --key shapes-1
t pc-add-key-other 4 "REFUSED key taken: plan-add:key:shapes-1 added 2.5 'Shapes'" -- PA plan add --repo o/r --parent 2 "Shapes renamed" --key shapes-1
t pc-add-key-same-title 0 "ADDED 2.6 version=5" -- PA plan add --repo o/r --parent 2 "Shapes" --key shapes-2
# the key is the parent, the title and the deps: another of them is another item
t pc-add-other-title 0 "ADDED 2.7 version=6" -- PA plan add --repo o/r --parent 2 "Borders" --deps 2.1
t pc-add-other-parent 0 "ADDED 4.1 version=7" -- PA plan add --repo o/r --parent 4 "Tables" --deps 2.1
PA plan set --repo o/r 2.7 dropped >/dev/null 2>&1; PA plan set --repo o/r 4.1 dropped >/dev/null 2>&1
t pc-add-top 0 "ADDED 7 version=8" -- PA plan add --repo o/r --parent - "Ship" --deps 4 --role worker --session wk-7
t pc-add-child 0 "ADDED 7.1 version=9" -- PA plan add --repo o/r --parent 7 "Tag"
t pc-add-by 0 "wk-7 worker" -- python -I -c "import json,sys; r=[json.loads(l) for l in open(sys.argv[1])]; a=[x for x in r if x['event']=='item.added' and x.get('id')=='7'][0]; p=json.load(open(sys.argv[2])); i=[x for x in p['items'] if x['id']=='7'][0]; print(i['added_by'], a['role'])" "$PEV" "$PT/plan.json"
t pc-add-role-default 0 "manager" -- python -I -c "import json,sys; r=[json.loads(l) for l in open(sys.argv[1])]; print([x for x in r if x['event']=='item.added' and x.get('id')=='7.1'][0]['role'])" "$PEV"
t pc-add-no-parent 2 "plan add --parent" -- PA plan add --repo o/r "X"
t pc-add-bad-parent 2 "--parent must be an id" -- PA plan add --repo o/r --parent x "X"
t pc-add-bad-deps 2 "--deps must be ids" -- PA plan add --repo o/r --parent 2 "X" --deps 2.1,b
t pc-add-bad-key 2 "--key must be" -- PA plan add --repo o/r --parent 2 "X" --key "a b"
t pc-add-bad-role 2 "--role must be one of" -- PA plan add --repo o/r --parent 2 "X" --role boss
t pc-add-no-title 2 "plan add --parent" -- PA plan add --repo o/r --parent 2
t pc-add-two-titles 2 "plan add --parent" -- PA plan add --repo o/r --parent 2 "X" "Y"
t pc-add-no-such-parent 4 "REFUSED no such item: parent 9" -- PA plan add --repo o/r --parent 9 "X"
t pc-add-no-such-dep 4 "REFUSED no such item: dep 9" -- PA plan add --repo o/r --parent 2 "X" --deps 9
t pc-add-final-parent 4 "REFUSED final parent: 1 is merged" -- PA plan add --repo o/r --parent 1 "X"
t pc-add-bad-title 4 "REFUSED bad field" -- PA plan add --repo o/r --parent 2 "$(printf 'a\nb')"
t pc-add-refused-version 0 "9" -- pv "$PT"
t pc-add-no-dupkeys 0 "0" -- Q "$PEV" dupkeys
# next: 2.3 waits on 2.1, 7.1 on 7's dep 4, 7 on its sub-item 7.1; merged 2.1 lets 2.3 go
t pc-next-deps 0 "NEXT t1 8: 2.1 2.2 2.5 2.6 3 4 6.1 6.2" -- PA plan next --repo o/r
PS set o/r t1 2.1 merged pr=5 >/dev/null 2>&1
t pc-next-dep-merged 0 "NEXT t1 8: 2.2 2.3 2.5 2.6 3 4 6.1 6.2" -- PA plan next --repo o/r
# set: working, blocked, decision, dropped (what no other command sets); in it already: nothing
t pc-set-working 0 "SET 2.2 working" -- PA plan set --repo o/r 2.2 working
t pc-set-working-again 0 "ALREADY WORKING 2.2" -- PA plan set --repo o/r 2.2 working
t pc-set-started-once 0 "1" -- Q "$PEV" item.started id=2.2
t pc-set-blocked 0 "SET 2.2 blocked" -- PA plan set --repo o/r 2.2 blocked --role worker --session wk-2
t pc-set-blocked-by 0 "1" -- Q "$PEV" item.blocked id=2.2 role=worker session=wk-2
t pc-set-answered 0 "SET 2.2 working" -- PA plan set --repo o/r 2.2 working
t pc-set-answered-ev 0 "1" -- Q "$PEV" item.answered id=2.2
t pc-set-decision 0 "SET 2.2 decision" -- PA plan set --repo o/r 2.2 decision
t pc-set-dropped 0 "SET 2.4 dropped" -- PA plan set --repo o/r 2.4 dropped
t pc-set-dropped-again 0 "ALREADY DROPPED 2.4" -- PA plan set --repo o/r 2.4 dropped
t pc-set-dropped-once 0 "1" -- Q "$PEV" item.dropped id=2.4
t pc-add-retry-final 0 "ALREADY ADDED 2.4 (dropped: give --key to add it again)" -- PA plan add --repo o/r --parent 2 "Tables" --deps 2.2
t pc-set-from-dropped 4 "REFUSED transition: item.started is not allowed from dropped (2.4)" -- PA plan set --repo o/r 2.4 working
t pc-set-dependents 4 "REFUSED has dependents: 4 is the parent or a dep of 7" -- PA plan set --repo o/r 4 dropped
t pc-set-synth 4 "REFUSED synthesized: 6" -- PA plan set --repo o/r 6 working
t pc-set-synth-pending 4 "REFUSED synthesized: 6" -- PA plan set --repo o/r 6 blocked
t pc-set-ready 4 "REFUSED not plan set's: ready is set by verify-pr --lane" -- PA plan set --repo o/r 3 ready
t pc-set-merged 4 "REFUSED not plan set's: merged is set by book" -- PA plan set --repo o/r 3 merged
t pc-set-handed 4 "REFUSED not plan set's: handed_out is set by chunk" -- PA plan set --repo o/r 3 handed_out
t pc-set-pending 4 "REFUSED not plan set's: there is no return to pending" -- PA plan set --repo o/r 3 pending
t pc-set-bad-status 2 "status must be one of working, blocked, decision, dropped" -- PA plan set --repo o/r 3 done
t pc-set-bad-id 2 "an id like 3 or 3.2" -- PA plan set --repo o/r x working
t pc-set-no-item 3 "NO ITEM 9 in t1" -- PA plan set --repo o/r 9 working
t pc-set-args 2 "plan set <id>" -- PA plan set --repo o/r 3
t pc-set-no-dupkeys 0 "0" -- Q "$PEV" dupkeys
# a chunk's slice: its line, then its items (the brief's item and the lane item's sub-item)
PA chunk "$PT/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
printf 'CHUNK: t1/L1/K1\nITEMS:\n- [ ] 3. Docs\nAREA: x\n' > "$PT/chunks/K1/brief.md"
PA item "$PT/chunks/K1/lane-state.md" --chunk K1 --slug docs --item "docs — 3. Docs" >/dev/null 2>&1
t pc-show-chunk 0 "CHUNK K1 lane 1 handed_out" -- PA plan show --repo o/r --chunk K1
t pc-show-chunk-line 0 "PLAN t1 chunk=K1 items=2 merged=0 ready=0 working=1 handed_out=1" -- PA plan show --repo o/r --chunk K1
t pc-show-chunk-json 0 'scope=chunk items=3,3.1 chain= total=2 merged=0 pending=0 working=1 chunk={"id": "K1", "lane": "1", "status": "handed_out"}' -- pj plan show --repo o/r --chunk K1 --json
t pc-next-handed 0 "NEXT t1 6: 2.3 2.5 2.6 4 6.1 6.2" -- PA plan next --repo o/r
# show and next write nothing: every file of the task as it was (current snapshot, then a stale
# one: a record appended by hand, applied in memory, plan.json left as it is)
FP0=$(fp "$PT")
for a in "show" "show --json" "show --item 2" "show --chunk K1" "next" "next --json"; do PA plan $a --repo o/r >/dev/null 2>&1; done
t pc-ro-snapshot 0 "$FP0" -- fp "$PT"
printf '{"schema":1,"ts":"2026-12-01T00:00:00Z","event":"item.started","task":"t1","session":null,"role":"user","id":"4","attempt":1}\n' >> "$PEV"
FP1=$(fp "$PT")
t pc-stale-show 0 "4 working Release" -- PA plan show --repo o/r
t pc-stale-next 0 "NEXT t1 5: 2.3 2.5 2.6 6.1 6.2" -- PA plan next --repo o/r
for a in "show --json" "show --item 4" "show --chunk K1" "next --json"; do PA plan $a --repo o/r >/dev/null 2>&1; done
t pc-ro-stale 0 "$FP1" -- fp "$PT"
# the current snapshot is read without lipok_state.py; a stale one needs it
mkdir -p "$PC/stub"; cp "$PY" "$PC/stub/lipok.py"
printf 'import os\nopen(os.environ["PC_MARK"], "a").write("loaded\\n")\nraise RuntimeError("engine broken")\n' > "$PC/stub/lipok_state.py"
PCB() { PC_MARK="$PC/mark" LIPOK_HOME="$PC/home" python -I "$PC/stub/lipok.py" "$@"; }
t pc-stale-needs-engine 1 "ERROR cannot load lipok_state.py: RuntimeError: engine broken" -- PCB plan show --repo o/r
rm -f "$PC/mark"
PA plan set --repo o/r 2.5 working >/dev/null 2>&1   # a write: plan.json current again
t pc-fast-show 0 "PLAN t1 all items=18" -- PCB plan show --repo o/r
t pc-fast-next 0 "NEXT t1" -- PCB plan next --repo o/r
t pc-fast-lazy 1 "" -- test -e "$PC/mark"
t pc-fast-same 0 "same" -- bash -c "a=\$(LIPOK_HOME='$PC/home' python -I '$PC/stub/lipok.py' plan show --repo o/r --json); printf '{\"schema\":1,\"ts\":\"2026-12-01T00:00:00Z\",\"event\":\"task.created\",\"task\":\"t9\",\"session\":null,\"role\":\"user\",\"title\":\"x\"}\n' >> '$PEV'; b=\$(LIPOK_HOME='$PC/home' python -I '$PY' plan show --repo o/r --json); [ \"\$a\" = \"\$b\" ] && echo same || echo differ"
# import on a task whose plan task-new imported: nothing to do, nothing written
FP2=$(fp "$PT")
t pc-import-already 0 "ALREADY IMPORTED t1 PLAN.md" -- PA plan import --repo o/r
t pc-import-already-same 0 "ALREADY IMPORTED t1 PLAN.md" -- PA plan import --repo o/r --plan "$PC/plans/PLAN.md"
t pc-import-already-nothing 0 "$FP2" -- fp "$PT"
# a plan.json edited by hand (its seal fails) or a log rewritten at its end (the bytes before the
# offset hash to another tail) is not read as current: the log is replayed
PA plan set --repo o/r 2.6 working >/dev/null 2>&1
python -I -c "import sys; p=sys.argv[1]; b=open(p,'rb').read(); open(p,'wb').write(b.replace(b'\"Release\"', b'\"Relxase\"', 1))" "$PT/plan.json"
t pc-sealed 0 "4 working Release" -- PA plan show --repo o/r
PA plan set --repo o/r 2.6 blocked >/dev/null 2>&1
python -I -c "import sys; p=sys.argv[1]; b=open(p,'rb').read(); i=b.rindex(b'\"id\":\"2.6\"'); open(p,'wb').write(b[:i] + b'\"id\":\"2.5\"' + b[i + 10:])" "$PEV"
t pc-tail 0 "2.6 working Shapes" -- PA plan show --repo o/r --item 2.6
printf '# Q\n## Progress\n- [x] 1. Done one\n- [x] 2. Done two\n' > "$PC/plans/DONE.md"
t pc-import-other 4 "REFUSED already imported: t1 imported PLAN.md" -- PA plan import --repo o/r --plan "$PC/plans/DONE.md"
t pc-import-no-file 3 "NO FILE" -- PA plan import --repo o/r --plan "$PC/plans/none.md"
t pc-import-extra 2 "unexpected arguments" -- PA plan import --repo o/r x
# a task created without a plan (its log imported none): import its checklist once
PA task-new --repo o/q --title Q >/dev/null 2>&1
QT="$PC/home/projects/o-q/tasks/t1"
t pc-empty-show 0 "PLAN t1 all items=0" -- PA plan show --repo o/q
t pc-import-no-plan 4 "REFUSED no plan: t1 names no plan file; give --plan FILE" -- PA plan import --repo o/q
# a plan task.json names by a relative path is not read against the caller's folder
cp "$PC/plans/DONE.md" "$PC/plans/REL.md"
python -I -c "import json,sys; p=sys.argv[1]; d=json.load(open(p)); d['plan']='REL.md'; open(p,'w').write(json.dumps(d))" "$PC/home/projects/o-q/tasks/t1/task.json"
t pc-import-relative 4 "REFUSED no plan: task.json names 'REL.md', not an absolute path" -- bash -c "cd '$PC/plans' && LIPOK_HOME='$PC/home' python -I '$PY' plan import --repo o/q"
t pc-import-relative-nothing 0 "PLAN t1 all items=0" -- PA plan show --repo o/q
t pc-import 0 "IMPORTED t1 2 items from DONE.md" -- bash -c "cd '$PC/plans' && LIPOK_HOME='$PC/home' python -I '$PY' plan import --repo o/q --plan DONE.md"
FP3=$(fp "$QT")
t pc-import-again 0 "ALREADY IMPORTED t1 DONE.md" -- PA plan import --repo o/q --plan "$PC/plans/DONE.md"
t pc-import-again-case 0 "ALREADY IMPORTED t1 DONE.md" -- env LIPOK_HOME="$PC/home" python -I -c "import os,subprocess,sys; f=os.path.join(sys.argv[1], 'done.md' if os.name == 'nt' else 'DONE.md'); sys.exit(subprocess.run([sys.executable, '-I', sys.argv[2], 'plan', 'import', '--repo', 'o/q', '--plan', f]).returncode)" "$PC/plans" "$PY"
t pc-import-again-nothing 0 "$FP3" -- fp "$QT"
t pc-import-once 0 "1" -- Q "$QT/events.jsonl" plan.imported source=DONE.md
t pc-next-none 0 "NEXT t1 0" -- PA plan next --repo o/q
# a task of Lipok 1.1.0 (no events.jsonl, no plan.json): show, next, add and set say NO PLAN and
# create nothing; import migrates it once
PA task-close --repo o/q >/dev/null 2>&1
PA task-new --repo o/q --title Old --plan "$PC/plans/PLAN.md" >/dev/null 2>&1
OT="$PC/home/projects/o-q/tasks/t2"
PA chunk "$OT/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
rm -f "$OT/events.jsonl" "$OT/plan.json"
FP4=$(fp "$OT")
t pc-old-show 3 "NO PLAN t2: no plan imported yet; run \`plan import\`" -- PA plan show --repo o/q
t pc-old-next 3 "NO PLAN t2" -- PA plan next --repo o/q
t pc-old-add 3 "NO PLAN t2" -- PA plan add --repo o/q --parent - "X"
t pc-old-set 3 "NO PLAN t2" -- PA plan set --repo o/q 3 dropped
t pc-old-nothing 0 "$FP4" -- fp "$OT"
# task.json naming its plan by a relative path: the engine refuses; --plan gives the file
python -I -c "import json,sys; p=sys.argv[1]; d=json.load(open(p)); d['plan']='PLAN.md'; open(p,'w').write(json.dumps(d))" "$OT/task.json"
t pc-old-relative 4 "REFUSED no plan" -- PA plan import --repo o/q
printf '# P\n## Progress\n- [x] 1. Parser\n- [ ] 2. Renderer\n- [ ] 2.1 Fonts\n- [ ] 2.2 Images\n- [ ] 3. Docs\n- [ ] 4. Release\n- [ ] 6.1 Bench\n- [ ] 6.2 Profile\n' > "$PC/plans/PLAN.md"
t pc-old-import 0 "MIGRATED t2 " -- PA plan import --repo o/q --plan "$PC/plans/PLAN.md"
FP5=$(fp "$OT")
t pc-old-import-again 0 "ALREADY IMPORTED t2 PLAN.md" -- PA plan import --repo o/q --plan "$PC/plans/PLAN.md"
t pc-old-import-plain 0 "ALREADY IMPORTED t2 PLAN.md" -- PA plan import --repo o/q
t pc-old-import-nothing 0 "$FP5" -- fp "$OT"
t pc-old-migrated 0 "1" -- Q "$OT/events.jsonl" plan.imported key=migrate:plan.imported:t2
t pc-old-chunk 0 "CHUNK K1 lane 1 handed_out" -- PA plan show --repo o/q --chunk K1
t pc-old-progress 0 "PLAN t2 all items=9 merged=1" -- PA plan show --repo o/q
t pc-old-dupkeys 0 "0" -- Q "$OT/events.jsonl" dupkeys
# a log in segments: a write seals events.jsonl (a tiny limit); a record appended to the sealed
# segment after (a late one) is not missed by a reader of the live file
LIPOK_STATE_SEGMENT_BYTES=200 PA plan set --repo o/q 4 working >/dev/null 2>&1
t pc-seg-sealed 0 "" -- test -f "$OT/events.0.jsonl"
PA plan set --repo o/q 4 blocked >/dev/null 2>&1   # the live file holds a record again
t pc-seg-show 0 "4 blocked Release" -- PA plan show --repo o/q
printf '{"schema":1,"ts":"2026-12-01T00:00:00Z","event":"item.started","task":"t2","session":null,"role":"user","id":"2.2","attempt":1}\n' >> "$OT/events.0.jsonl"
t pc-seg-late 0 "2.2 working Images" -- PA plan show --repo o/q --item 2.2
# a made-up parent whose derived status is the one asked for is still refused, not ALREADY
PA plan set --repo o/q 6.1 working >/dev/null 2>&1
t pc-set-synth-derived 4 "REFUSED synthesized: 6" -- PA plan set --repo o/q 6 working
# a chunk its items name that was never handed out: its line still comes first
PS set o/q t2 3 handed_out chunk=K9 lane=2 >/dev/null 2>&1
t pc-show-chunk-unknown 0 "CHUNK K9 lane - -" -- PA plan show --repo o/q --chunk K9
# a migration that found no plan imported none: --plan FILE imports one, once
PA task-close --repo o/q >/dev/null 2>&1
PA task-new --repo o/q --title Bare >/dev/null 2>&1
MT="$PC/home/projects/o-q/tasks/t3"
PA chunk "$MT/lanes/1/state.md" --chunk K1 >/dev/null 2>&1
rm -f "$MT/events.jsonl" "$MT/plan.json"
t pc-bare-migrate 0 "MIGRATED t3 " -- PA plan import --repo o/q
t pc-bare-already 0 "ALREADY IMPORTED t3 (migrated)" -- PA plan import --repo o/q
t pc-bare-import 0 "IMPORTED t3 2 items from DONE.md" -- PA plan import --repo o/q --plan "$PC/plans/DONE.md"
t pc-bare-import-again 0 "ALREADY IMPORTED t3 DONE.md" -- PA plan import --repo o/q --plan "$PC/plans/DONE.md"

# --- marks: the checklist a task imported shows its items' statuses as marks, set from plan.json
# after the commands that change a status and by `plan render`; only mark characters change.
MK="$T/home/mk"; rm -rf "$MK"; mkdir -p "$MK/home/projects/o-r" "$MK/plans" "$MK/away"
cp "$LIPOK_HOME/projects/o-r/project.json" "$MK/home/projects/o-r/"
MA() { LIPOK_HOME="$MK/home" $A "$@"; }
mkerr() { LIPOK_HOME="$MK/home" $A "$@" 2>&1 >/dev/null | tr -d '\r'; }   # its stderr alone
mklines() { local e; e=$(mkerr "$@"); printf '%s:%s\n' "$(printf '%s' "$e" | grep -c .)" "$e"; }
MPS() { LIPOK_HOME="$MK/home" python -I "$(dirname "$PY")/lipok_state.py" "$@" >/dev/null 2>&1; }
cat > "$MK/mk.py" <<'P'
import hashlib, os, sys
# mk.py write <file> <name>: write fixture <name>
# mk.py marks <file>: each item line's mark and title, "|"-separated ("x:1. Parser|~:2. Renderer")
# mk.py diff <a> <b>: "same <n>" when b differs from a only in mark characters ([m] boxes), n of them
# mk.py set <file> <title> <mark>: set the mark of the line holding <title> (a hand edit)
# mk.py sub <file> <old> <new>: replace the bytes once (a hand edit)
# mk.py fp <file>: size, mtime and hash
sys.stdout.reconfigure(encoding="utf-8")
cmd, path = sys.argv[1], sys.argv[2]
FIX = {
    # a BOM, CRLF and LF lines mixed, an indented line, a heading over a made-up parent (6),
    # a fenced block, and no line end at the end of the file
    "mixed": "﻿# P\r\n## Progress\r\n- [ ] 1. Parser\r\n- [ ] 2. Renderer\n  - [ ] 2.1 Fonts\r\n"
             "- [ ] 3. Docs\n### Bench\r\n- [ ] 6.1 Bench\r\n```\r\n- [ ] 7. Not an item\r\n```\r\n"
             "- [ ] 4. Release\r\n- [ ] 5. Notes\r\n## Later\r\n- [ ] 8. After the section",
    # numbers that are not ids (2.5.5 twice): read in file order; the same line twice
    "fileorder": "# F\r\n## Progress\r\n- [ ] 1. Stage\r\n  - [ ] 2.5.5 — speed\r\n- [ ] 2. Stage\r\n"
                 "  - [ ] 2.5.5 — speed\r\n",
    # the same line twice, one CRLF and one LF, after lines whose ends differ
    "twice": "# W\n## Progress\n- [ ] A\n- [ ] B\n  - [ ] same\n- [ ] A\r\n- [ ] B\n  - [ ] same\n",
    # the lane items' lines under the brief's item (the commands' own changes land on lines)
    "cmds": "# C\n## Progress\n- [ ] 1. Parser\n  - [ ] 1.1 p — the parser core\n- [ ] 2. Renderer\n",
}
if cmd == "write":
    open(path, "wb").write(FIX[sys.argv[3]].encode("utf-8"))
elif cmd == "marks":
    import re
    out = []
    for line in open(path, "rb").read().decode("utf-8").split("\n"):
        m = re.match(r"﻿?[ \t]*[-*+][ \t]+\[(.)\][ \t]+(.*?)\r?$", line)
        if m:
            out.append(f"{m.group(1)}:{m.group(2)}")
    print("|".join(out))
elif cmd == "diff":
    a, b = open(path, "rb").read(), open(sys.argv[3], "rb").read()
    diff = [i for i in range(len(a)) if i < len(b) and a[i] != b[i]]
    ok = len(a) == len(b) and all(a[i - 1:i] == b"[" and a[i + 1:i + 2] == b"]" and chr(b[i]) in " ~>xX"
                                  for i in diff)
    print(f"same {len(diff)}" if ok else f"differs {len(a)} {len(b)} {diff[:5]}")
elif cmd == "set":
    title, mark = sys.argv[3], sys.argv[4]
    lines = open(path, "rb").read().decode("utf-8").split("\n")
    n = [i for i, l in enumerate(lines) if title in l]
    assert len(n) == 1, n
    i = lines[n[0]].index("[") + 1
    lines[n[0]] = lines[n[0]][:i] + mark + lines[n[0]][i + 1:]
    open(path, "wb").write("\n".join(lines).encode("utf-8"))
elif cmd == "sub":
    b = open(path, "rb").read()
    old, new = sys.argv[3].encode("utf-8"), sys.argv[4].encode("utf-8")
    assert b.count(old) == 1
    open(path, "wb").write(b.replace(old, new))
elif cmd == "fp":
    s = os.stat(path)
    print(s.st_size, s.st_mtime_ns, hashlib.sha256(open(path, "rb").read()).hexdigest())
P
mkp() { python -I "$MK/mk.py" "$@" | tr -d '\r'; }
MP="$MK/plans/PLAN.md"; mkp write "$MP" mixed; cp "$MP" "$MK/orig.md"
MA task-new --repo o/r --title Mk --plan "$MP" >/dev/null 2>&1
MT="$MK/home/projects/o-r/tasks/t1"
# an import's checklist already shows its marks: nothing set, the file not written
MFP0=$(mkp fp "$MP")
t mk-render-none 0 "MARKS t1 PLAN.md set=0 kept=7 left=0" -- MA plan render --repo o/r
t mk-render-none-nowrite 0 "$MFP0" -- mkp fp "$MP"
t mk-render-task 0 "MARKS t1 PLAN.md set=0" -- MA plan render --repo o/r --task t1
# every status: its mark ([ ] pending; [~] handed_out, working, blocked, decision; [>] ready; [x] merged)
mkst() { MPS set o/r t1 "$@"; MA plan render --repo o/r >/dev/null 2>&1; mkp marks "$MP"; }
t mk-pending 0 "| :3. Docs|" -- mkp marks "$MP"
t mk-handed-out 0 "|~:3. Docs|" -- mkst 3 handed_out chunk=K1 lane=1
t mk-working 0 "|~:3. Docs|" -- mkst 3 working
t mk-blocked 0 "|~:3. Docs|" -- mkst 3 blocked
t mk-answered 0 "|~:3. Docs|" -- mkst 3 working
t mk-decision 0 "|~:3. Docs|" -- mkst 3 decision
MPS set o/r t1 3 working
t mk-ready 0 "|>:3. Docs|" -- mkst 3 ready pr=5 sha=abc1234
t mk-merged 0 "|x:3. Docs|" -- mkst 3 merged
# dropped keeps the mark the line has: [ ] from pending, [~] from handed out
t mk-dropped-pending 0 "| :5. Notes|" -- mkst 5 dropped
MPS set o/r t1 4 handed_out chunk=K1 lane=1; MA plan render --repo o/r >/dev/null 2>&1
t mk-dropped-out 0 "|~:4. Release|" -- mkst 4 dropped
# only mark characters changed: BOM, CRLF and LF lines, the fenced line, the last line without
# an end and the line after the section are byte for byte as they were
t mk-bytes 0 "same 2" -- mkp diff "$MK/orig.md" "$MP"
t mk-bom 0 "1" -- python -I -c "import sys; print(int(open(sys.argv[1],'rb').read().startswith(b'\xef\xbb\xbf# P')))" "$MP"
t mk-eol-count 0 "12 2" -- python -I -c "import sys; b=open(sys.argv[1],'rb').read(); print(b.count(b'\r\n'), b.count(b'\n') - b.count(b'\r\n'))" "$MP"
t mk-fence-kept 0 "- [ ] 7. Not an item" -- cat "$MP"
t mk-after-section-kept 0 " :8. After the section" -- mkp marks "$MP"
# a made-up parent has no line: 6 is derived from 6.1, only 6.1's line changes
t mk-synth 0 "|~:6.1 Bench|" -- mkst 6.1 working
t mk-synth-heading 0 "### Bench" -- cat "$MP"
# idempotent: rendering again changes nothing and writes nothing
MFP1=$(mkp fp "$MP")
t mk-again 0 "MARKS t1 PLAN.md set=0 kept=7 left=0" -- MA plan render --repo o/r
t mk-again-nowrite 0 "$MFP1" -- mkp fp "$MP"
# a hand edit of a mark is set back; the file's other bytes stay
mkp set "$MP" "1. Parser" x; cp "$MP" "$MK/edited.md"
t mk-hand-mark 0 "MARKS t1 PLAN.md set=1 kept=6 left=0" -- MA plan render --repo o/r
t mk-hand-mark-bytes 0 "same 1" -- mkp diff "$MK/edited.md" "$MP"
# a title edited by hand: that line keeps its mark, one STATE line names it, the others are set
mkp sub "$MP" "2.1 Fonts" "2.1 Typefaces"; MPS set o/r t1 2.1 working; MPS set o/r t1 1 handed_out chunk=K1 lane=1
cp "$MP" "$MK/retitled.md"
t mk-edited 0 "MARKS t1 PLAN.md set=1 kept=5 left=1" -- MA plan render --repo o/r
t mk-edited-kept 0 " :2.1 Typefaces" -- mkp marks "$MP"
t mk-edited-others 0 "~:1. Parser" -- mkp marks "$MP"
t mk-edited-state 0 "1:STATE marks: PLAN.md lines left as they are: 5" -- mklines plan render --repo o/r
# a command's render says the same in one STATE line; its own result stands
t mk-edited-cmd 0 "1:STATE marks: PLAN.md lines left as they are: 5" -- mklines plan set --repo o/r 2 working
t mk-edited-cmd-out 0 "ALREADY WORKING 2" -- MA plan set --repo o/r 2 working
t mk-edited-cmd-mark 0 "~:2. Renderer" -- mkp marks "$MP"
mkp sub "$MP" "2.1 Typefaces" "2.1 Fonts"
t mk-unedited 0 "MARKS t1 PLAN.md set=1 kept=6 left=0" -- MA plan render --repo o/r
# a line added by hand (no item of the plan) is left too
mkp sub "$MP" "- [ ] 5. Notes" "- [ ] 5. Notes|- [x] 9. Added by hand"; mkp sub "$MP" "|- [x]" $'\r\n- [x]'
t mk-added-line 0 "set=0 kept=7 left=1" -- MA plan render --repo o/r
t mk-added-line-kept 0 "|x:9. Added by hand|" -- mkp marks "$MP"
mkp sub "$MP" $'\r\n- [x] 9. Added by hand' ""
# a missing checklist: plan render NO CHECKLIST (exit 3); a command says one STATE line and stands
mv "$MP" "$MK/away/PLAN.md"
t mk-missing-render 3 "NO CHECKLIST t1: no checklist" -- MA plan render --repo o/r
t mk-missing-cmd 0 "1:STATE marks: no checklist" -- mklines plan set --repo o/r 6.1 blocked
t mk-missing-cmd-out 0 "ALREADY BLOCKED 6.1" -- MA plan set --repo o/r 6.1 blocked
t mk-missing-not-made 1 "" -- test -e "$MP"
MPS set o/r t1 1 merged pr=9
mv "$MK/away/PLAN.md" "$MP"
t mk-back 0 "set=1" -- MA plan render --repo o/r
t mk-back-mark 0 "x:1. Parser|" -- mkp marks "$MP"
# a checklist that no longer parses (no Progress section): REFUSED, nothing written
cp "$MP" "$MK/away/keep.md"; mkp sub "$MP" "## Progress" "## Progres"; MFP2=$(mkp fp "$MP")
t mk-unparsable 4 "REFUSED bad checklist" -- MA plan render --repo o/r
t mk-unparsable-nowrite 0 "$MFP2" -- mkp fp "$MP"
t mk-unparsable-cmd 0 "1:STATE marks: bad checklist" -- mklines plan set --repo o/r 6.1 working
cp "$MK/away/keep.md" "$MP"
# not UTF-8: unreadable (exit 1); a command says one STATE line
printf '\xff' >> "$MP"
t mk-not-utf8 1 "ERROR " -- MA plan render --repo o/r
t mk-not-utf8-cmd 0 "1:STATE marks: " -- mklines plan set --repo o/r 6.1 blocked
cp "$MK/away/keep.md" "$MP"
# task.json naming another file than the one imported: NO CHECKLIST, the other file untouched
cp "$MP" "$MK/plans/OTHER.md"; MFP3=$(mkp fp "$MK/plans/OTHER.md")
python -I -c "import json,sys; p=sys.argv[1]; d=json.load(open(p)); d['plan']=sys.argv[2]; open(p,'w').write(json.dumps(d))" "$MT/task.json" "$MK/plans/OTHER.md"
t mk-other-file 3 "NO CHECKLIST t1: task.json names" -- MA plan render --repo o/r
t mk-other-file-kept 0 "$MFP3" -- mkp fp "$MK/plans/OTHER.md"
python -I -c "import json,sys; p=sys.argv[1]; d=json.load(open(p)); d['plan']=sys.argv[2]; open(p,'w').write(json.dumps(d))" "$MT/task.json" "$MP"
# no plan.json: NO PLAN (exit 3)
mv "$MT/plan.json" "$MK/away/plan.json"
t mk-no-plan 3 "NO PLAN t1" -- MA plan render --repo o/r
mv "$MK/away/plan.json" "$MT/plan.json"
# a stale plan.json (a record appended after it): the log after its offset is read, as plan show does
printf '{"schema":1,"ts":"2026-12-01T00:00:00Z","event":"item.merged","task":"t1","session":null,"role":"user","id":"2.1","pr":11}\n' >> "$MT/events.jsonl"
t mk-stale-plan 0 "MARKS t1 PLAN.md set=1" -- MA plan render --repo o/r
t mk-stale-mark 0 "|x:2.1 Fonts|" -- mkp marks "$MP"
t mk-usage 2 "unexpected arguments" -- MA plan render --repo o/r extra
t mk-no-task 3 "NO TASK t9" -- MA plan render --repo o/r --task t9
# a task with no checklist imported: plan render NO CHECKLIST; its commands say nothing about marks
MA task-close --repo o/r >/dev/null 2>&1; MA task-new --repo o/r --title Bare >/dev/null 2>&1
t mk-bare 3 "NO CHECKLIST t2: t2 imported no checklist" -- MA plan render --repo o/r
t mk-bare-add 0 "0:" -- mklines plan add --repo o/r --parent - "Later"


# file order: the numbers are no ids (2.5.5 twice); each line's own item, the same text found by
# the line above it
MA task-close --repo o/r >/dev/null 2>&1
MF="$MK/plans/FO.md"; mkp write "$MF" fileorder; cp "$MF" "$MK/fo-orig.md"
MA task-new --repo o/r --title Fo --plan "$MF" >/dev/null 2>&1
MPS set o/r t3 2.1 working
t mk-fo 0 "MARKS t3 FO.md set=1 kept=3 left=0" -- MA plan render --repo o/r
t mk-fo-marks 0 " :1. Stage| :2.5.5 — speed| :2. Stage|~:2.5.5 — speed" -- mkp marks "$MF"
t mk-fo-bytes 0 "same 1" -- mkp diff "$MK/fo-orig.md" "$MF"
MPS set o/r t3 1.1 merged pr=4
t mk-fo-first 0 "x:2.5.5 — speed| :2. Stage|~:2.5.5" -- bash -c "LIPOK_HOME='$MK/home' python -I '$PY' plan render --repo o/r >/dev/null 2>&1; python -I '$MK/mk.py' marks '$MF'"
# the same lines twice, the second time with line ends mixed (CRLF, LF): the second "same" alone
# is in two places, with B above it too, and with A as well its context matches no form (the
# first block's form is found, not here): it is left and named, never the first block's line set
MA task-close --repo o/r >/dev/null 2>&1
MW="$MK/plans/TW.md"; mkp write "$MW" twice; cp "$MW" "$MK/tw-orig.md"
MA task-new --repo o/r --title Tw --plan "$MW" >/dev/null 2>&1
MPS set o/r t4 4.1 working
MFP5=$(mkp fp "$MW")
t mk-twice 0 "MARKS t4 TW.md set=0 kept=5 left=1" -- MA plan render --repo o/r
t mk-twice-marks 0 " :A| :B| :same| :A| :B| :same" -- mkp marks "$MW"
t mk-twice-nowrite 0 "$MFP5" -- mkp fp "$MW"
t mk-twice-left 0 "1:STATE marks: TW.md lines left as they are: 8" -- mklines plan render --repo o/r
# once the first one's mark differs, the second is one place by itself
MPS set o/r t4 2.1 working
t mk-twice-both 0 "MARKS t4 TW.md set=2 kept=4 left=0" -- MA plan render --repo o/r
t mk-twice-both-marks 0 " :A| :B|~:same| :A| :B|~:same" -- mkp marks "$MW"
t mk-twice-bytes 0 "same 2" -- mkp diff "$MK/tw-orig.md" "$MW"
# a BOM right before the Progress heading: the import read the heading (UTF-8 with a BOM); so does the render
MA task-close --repo o/r >/dev/null 2>&1
MB="$MK/plans/BOM.md"; printf '\xef\xbb\xbf## Progress\r\n- [ ] 1. A\r\n' > "$MB"
MA task-new --repo o/r --title Bom --plan "$MB" >/dev/null 2>&1
MPS set o/r t5 1 working
t mk-bom-first 0 "MARKS t5 BOM.md set=1 kept=0 left=0" -- MA plan render --repo o/r
t mk-bom-first-bytes 0 "b'\\xef\\xbb\\xbf## Progress\\r\\n- [~] 1. A\\r\\n'" -- python -I -c "import sys; print(open(sys.argv[1],'rb').read())" "$MB"
# an edit of the checklist between the read and the write (the user's editor saves): nothing of it
# is lost - the file is read and rendered again (lipok.py loaded as a module, its read wrapped)
cat > "$MK/race.py" <<'P'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("lipok", sys.argv[1])
lipok = importlib.util.module_from_spec(spec); spec.loader.exec_module(lipok)
real, calls, path = lipok.read_bytes, [], sys.argv[2]
def read_bytes(p):
    calls.append(p)
    if len(calls) == 2:   # the check before the write: a hand edit lands first
        b = real(p); open(p, "wb").write(b.replace(b"## Progress", b"## Progress (edited)"))
    return real(p)
lipok.read_bytes = read_bytes
rc = lipok.main(["lipok.py", "plan", "render", "--repo", "o/r"])
print(f"rc={rc} reads={len(calls)}")
P
MPS set o/r t5 1 ready pr=3 sha=abc1234
t mk-race 0 "rc=0 reads=4" -- env LIPOK_HOME="$MK/home" python -I "$MK/race.py" "$PY" "$MB"
t mk-race-kept 0 "b'\\xef\\xbb\\xbf## Progress (edited)\\r\\n- [>] 1. A\\r\\n'" -- python -I -c "import sys; print(open(sys.argv[1],'rb').read())" "$MB"

# each command that changes a status renders: chunk, item, bump, line DECISION / BLOCKED /
# ANSWERED / CHUNK_DONE, verify-pr --lane, book; plan add, set, import (above: plan set)
MA task-close --repo o/r >/dev/null 2>&1
MC="$MK/plans/CMD.md"; mkp write "$MC" cmds
MA task-new --repo o/r --title Cmd --plan "$MC" >/dev/null 2>&1
MCT="$MK/home/projects/o-r/tasks/t6"; MCL="$MCT/lanes/1/state.md"; MCS="$MCT/chunks/K1/lane-state.md"
MA set "$MCL" worker=wk-1 >/dev/null 2>&1
MA chunk "$MCL" --chunk K1 >/dev/null 2>&1
printf 'CHUNK: t6/L1/K1\nITEMS:\n- [ ] 1. Parser\nAREA: x\n' > "$MCT/chunks/K1/brief.md"
MA set "$MCL" chunk-status=DONE >/dev/null 2>&1
t mk-cmd-chunk 0 "~:1. Parser| :1.1 p — the parser core| :2. Renderer" -- bash -c "LIPOK_HOME='$MK/home' python -I '$PY' chunk '$MCL' --chunk K1 --force >/dev/null 2>&1; python -I '$MK/mk.py' marks '$MC'"
t mk-cmd-item 0 "~:1.1 p — the parser core" -- bash -c "LIPOK_HOME='$MK/home' python -I '$PY' item '$MCS' --chunk K1 --slug p --item 'p — the parser core' >/dev/null 2>&1; python -I '$MK/mk.py' marks '$MC'"
mkp set "$MC" "1.1 p" " "
t mk-cmd-bump 0 "~:1.1 p — the parser core" -- bash -c "LIPOK_HOME='$MK/home' python -I '$PY' bump '$MCS' >/dev/null 2>&1; python -I '$MK/mk.py' marks '$MC'"
MA set "$MCL" chunk-status=WORKING >/dev/null 2>&1
for kind in DECISION BLOCKED; do
  mkp set "$MC" "1.1 p" " "
  t "mk-cmd-line-$kind" 0 "~:1.1 p — the parser core" -- bash -c "LIPOK_HOME='$MK/home' python -I '$PY' line '$MCL' $kind t6/L1/K1 >/dev/null 2>&1; python -I '$MK/mk.py' marks '$MC'"
done
mkp set "$MC" "1.1 p" " "
t mk-cmd-answered 0 "~:1.1 p — the parser core" -- bash -c "LIPOK_HOME='$MK/home' python -I '$PY' line '$MCL' ANSWERED >/dev/null 2>&1; python -I '$MK/mk.py' marks '$MC'"
# a line that changes no status renders nothing: its hand-edited mark stays
mkp set "$MC" "1.1 p" " "
t mk-cmd-alive 0 " :1.1 p — the parser core" -- bash -c "LIPOK_HOME='$MK/home' python -I '$PY' line '$MCL' ALIVE >/dev/null 2>&1; python -I '$MK/mk.py' marks '$MC'"
mkdir -p "$MCT/chunks/K1/reports"; MCR="$MCT/chunks/K1/reports/p.md"
printf 'STATUS: REVIEWED\nKEY: t6/L1/K1/p#2\nHEAD: abc1234\nTESTS: run 3, failed 0\nSABOTAGES: caught 1 of 1\nREVIEW: rounds 1, open majors 0\nBOTS: answered 0 of 0\nGATE: %s\n---\nu\n---\nPLAN-NOTE: n\n' "$G" > "$MCR"
MA set "$MCS" status=REVIEWED >/dev/null 2>&1   # the lane guard
t mk-cmd-verify 0 ">:1.1 p — the parser core" -- bash -c "FAKE_GH_CASE=good LIPOK_HOME='$MK/home' python -I '$PY' verify-pr 7 --repo o/r --report '$MCR' --lane '$MCL' >/dev/null 2>&1; python -I '$MK/mk.py' marks '$MC'"
t mk-cmd-book 0 "x:1.1 p — the parser core" -- bash -c "FAKE_GH_CASE=merged LIPOK_HOME='$MK/home' python -I '$PY' book '$MCL' 7 --repo o/r >/dev/null 2>&1; python -I '$MK/mk.py' marks '$MC'"
MA set "$MCS" status=MERGED >/dev/null 2>&1
t mk-cmd-chunk-done 0 "x:1. Parser|x:1.1 p" -- bash -c "LIPOK_HOME='$MK/home' python -I '$PY' line '$MCL' CHUNK_DONE t6/L1/K1 >/dev/null 2>&1; python -I '$MK/mk.py' marks '$MC'"
mkp set "$MC" "2. Renderer" x
t mk-cmd-add 0 " :2. Renderer" -- bash -c "LIPOK_HOME='$MK/home' python -I '$PY' plan add --repo o/r --parent 2 'Later piece' >/dev/null 2>&1; python -I '$MK/mk.py' marks '$MC'"
# the commands' stdout stays theirs: the render prints nothing there
t mk-cmd-quiet 0 "SET 2 working" -- bash -c "LIPOK_HOME='$MK/home' python -I '$PY' plan set --repo o/r 2 working 2>/dev/null | tr -d '\r'"
# plan import of a task created without a plan: the import reads the marks, nothing to set
MA task-close --repo o/r >/dev/null 2>&1; MA task-new --repo o/r --title Imp >/dev/null 2>&1
MI="$MK/plans/IMP.md"; printf '# I\n## Progress\n- [x] 1. Done\n- [>] 2. Out #12 abc1234\n- [ ] 3. Not yet\n' > "$MI"
MA task-set --repo o/r "plan=$MI" >/dev/null 2>&1; MFP4=$(mkp fp "$MI")
t mk-import 0 "0:" -- mklines plan import --repo o/r
t mk-import-nowrite 0 "$MFP4" -- mkp fp "$MI"
t mk-import-render 0 "MARKS t7 IMP.md set=0 kept=3 left=0" -- MA plan render --repo o/r
# a migration by plan import (a task of Lipok 1.1.0: no log) sets what it read: a ready line whose
# PR the lane booked is merged
MA set "$MK/home/projects/o-r/tasks/t7/lanes/1/state.md" booked=12 >/dev/null 2>&1
rm -f "$MK/home/projects/o-r/tasks/t7/events.jsonl" "$MK/home/projects/o-r/tasks/t7/plan.json"
t mk-migrate 0 "MIGRATED t7 " -- MA plan import --repo o/r
t mk-migrate-mark 0 "x:1. Done|x:2. Out #12 abc1234| :3. Not yet" -- mkp marks "$MI"
# crlf-replace.py's own command line is as it was: exactly once, line ends kept, nothing written on a miss
printf 'a\r\nb\nc\r\n' > "$MK/cr.txt"; printf '[{"old":"a\\nb","new":"A\\nB"}]' > "$MK/cr1.json"
t mk-crlf-cli 0 "applied 1 edits" -- python -I "$(dirname "$PY")/crlf-replace.py" "$MK/cr.txt" "$MK/cr1.json"
t mk-crlf-cli-bytes 0 "b'A\\r\\nB\\nc\\r\\n'" -- python -I -c "import sys; print(open(sys.argv[1],'rb').read())" "$MK/cr.txt"
printf '[{"old":"c","new":"C"},{"old":"zz","new":"y"}]' > "$MK/cr2.json"
t mk-crlf-cli-miss 1 "edit 2: 'old' occurs 0 times, nothing written" -- python -I "$(dirname "$PY")/crlf-replace.py" "$MK/cr.txt" "$MK/cr2.json"
t mk-crlf-cli-unchanged 0 "b'A\\r\\nB\\nc\\r\\n'" -- python -I -c "import sys; print(open(sys.argv[1],'rb').read())" "$MK/cr.txt"
printf 'b\nb\n' > "$MK/cr3.txt"; printf '[{"old":"b","new":"B"}]' > "$MK/cr3.json"
t mk-crlf-cli-twice 1 "edit 1: 'old' occurs 2 times, nothing written" -- python -I "$(dirname "$PY")/crlf-replace.py" "$MK/cr3.txt" "$MK/cr3.json"
t mk-crlf-cli-usage 2 "crlf-replace.py <file> <edits.json>" -- python -I "$(dirname "$PY")/crlf-replace.py"

# ids by position move when a line is added above: a repeated title ("Tests") under the moved id is
# left, never given the other item's mark; lines with their own number are still set
MA task-close --repo o/r >/dev/null 2>&1
MS="$MK/plans/SH.md"; printf '# S\n## Progress\n- [ ] A\n  - [ ] Tests\n- [ ] B\n  - [ ] Tests\n- [ ] 9.1 Numbered\n' > "$MS"
MA task-new --repo o/r --title Sh --plan "$MS" >/dev/null 2>&1
MSN=$(basename "$(MA task-active --repo o/r 2>/dev/null | tr -d '\r')")
MPS set o/r "$MSN" 1.1 merged pr=5; MPS set o/r "$MSN" 9.1 working
t mk-shift-before 0 "set=2" -- MA plan render --repo o/r
mkp sub "$MS" "- [ ] A" "- [ ] Z new|- [ ] A"; mkp sub "$MS" "|- [ ] A" $'\n- [ ] A'
MPS set o/r "$MSN" 9.1 blocked; mkp set "$MS" "9.1 Numbered" " "
cp "$MS" "$MK/sh-edited.md"
t mk-shift 0 "set=1 kept=0 left=5" -- MA plan render --repo o/r
t mk-shift-marks 0 " :Z new| :A|x:Tests| :B| :Tests|~:9.1 Numbered" -- mkp marks "$MS"
t mk-shift-state 0 "1:STATE marks: SH.md lines left as they are: 3, 4, 5, 6, 7" -- mklines plan render --repo o/r
# a read-only checklist is left as it is: one STATE line, no stray file beside it
mkp set "$MS" "9.1 Numbered" " "; python -I -c "import os,stat,sys; os.chmod(sys.argv[1], stat.S_IREAD)" "$MS"; MFP6=$(mkp fp "$MS")
t mk-readonly 4 "REFUSED SH.md is read-only" -- MA plan render --repo o/r
t mk-readonly-cmd 0 "1:STATE marks: SH.md is read-only" -- mklines plan set --repo o/r 9.1 working
t mk-readonly-kept 0 "$MFP6" -- mkp fp "$MS"
t mk-readonly-no-tmp 0 "0" -- bash -c "ls '$MK/plans' | grep -c '\.tmp$'; exit 0"
python -I -c "import os,stat,sys; os.chmod(sys.argv[1], stat.S_IREAD | stat.S_IWRITE)" "$MS"
# a checklist imported by plan import --plan FILE, task.json naming no plan: nothing rendered, nothing said
MA task-close --repo o/r >/dev/null 2>&1; MA task-new --repo o/r --title NoName >/dev/null 2>&1
printf '# N\n## Progress\n- [ ] 1. One\n' > "$MK/plans/NN.md"
MA plan import --repo o/r --plan "$MK/plans/NN.md" >/dev/null 2>&1
t mk-unnamed 3 "NO CHECKLIST" -- MA plan render --repo o/r
t mk-unnamed-cmd 0 "0:" -- mklines plan set --repo o/r 1 working
# plan add writes the new item's line into the checklist: under its parent after the parent's
# sub-items and their notes (the end of the section's items for a top-level item), in the form of
# its siblings; only that line is added (line ends, a BOM, a last line without an end kept); the
# same add again writes nothing, and puts back a line a run that stopped did not write
plnew() {   # plnew <file>: close the active task, start one on checklist <file>
  MA task-close --repo o/r >/dev/null 2>&1; MA task-new --repo o/r --title Pl --plan "$1" >/dev/null 2>&1
}
PL="$MK/plans/PL.md"
printf '# P\n## Progress\n- [ ] 1. Parser\n- [ ] 3. Fonts\n  - [ ] 3.1 Latin\n    (#12, abc1234)\n    - [ ] 3.1.1 Deep\n  - [ ] 3.2 Cyrillic\n    a note on 3.2\n\n- [ ] 4. Release\n\nProse after the items.\n## Later\n- [ ] 9. After\n' > "$PL"
plnew "$PL"
t pl-add 0 "ADDED 3.3 version=2" -- MA plan add --repo o/r --parent 3 "Emoji"
t pl-add-top 0 "ADDED 5 version=3" -- MA plan add --repo o/r --parent - "Ship"
t pl-add-first-child 0 "ADDED 1.1 version=4" -- MA plan add --repo o/r --parent 1 "Lexer"
printf '# P\n## Progress\n- [ ] 1. Parser\n  - [ ] 1.1 Lexer\n- [ ] 3. Fonts\n  - [ ] 3.1 Latin\n    (#12, abc1234)\n    - [ ] 3.1.1 Deep\n  - [ ] 3.2 Cyrillic\n    a note on 3.2\n  - [ ] 3.3 Emoji\n\n- [ ] 4. Release\n- [ ] 5. Ship\n\nProse after the items.\n## Later\n- [ ] 9. After\n' > "$MK/pl-want.md"
t pl-lines 0 "" -- cmp "$PL" "$MK/pl-want.md"
t pl-add-quiet 0 "0:" -- mklines plan add --repo o/r --parent 3 "Bold"
t pl-render-kept 0 "MARKS t" -- MA plan render --repo o/r
t pl-render-none-left 0 "left=0" -- MA plan render --repo o/r
# the added line is marked like any other
MA plan set --repo o/r 3.3 working >/dev/null 2>&1
t pl-marked 0 "~:3.3 Emoji" -- mkp marks "$PL"
# the same add again: ALREADY ADDED, nothing written, nothing said
PLFP=$(mkp fp "$PL")
t pl-retry 0 "ALREADY ADDED 3.3" -- MA plan add --repo o/r --parent 3 "Emoji"
t pl-retry-nowrite 0 "$PLFP" -- mkp fp "$PL"
t pl-retry-quiet 0 "0:" -- mklines plan add --repo o/r --parent 3 "Emoji"
# a run that stopped after the add (the line not written): the retry writes it, with its mark
mkp sub "$PL" $'  - [~] 3.3 Emoji\n' ""
t pl-retry-writes 0 "ALREADY ADDED 3.3" -- MA plan add --repo o/r --parent 3 "Emoji"
t pl-retry-line 0 "|~:3.3 Emoji|" -- mkp marks "$PL"
t pl-retry-once 0 "1" -- bash -c "grep -c '3\.3 Emoji' '$PL'"
# CRLF lines, a BOM, a last line without a line end: the new lines take the line end of the line
# they follow (the file's after the last line), and the file still ends without one
PC2="$MK/plans/PLC.md"; printf '\xef\xbb\xbf# C\r\n## Progress\r\n- [ ] 1. A\r\n  - [ ] 1.1 a\r\n- [ ] 2. B' > "$PC2"
plnew "$PC2"
t pl-crlf-add 0 "ADDED 1.2 version=2" -- MA plan add --repo o/r --parent 1 "b"
t pl-crlf-top 0 "ADDED 3 version=3" -- MA plan add --repo o/r --parent - "C"
printf '\xef\xbb\xbf# C\r\n## Progress\r\n- [ ] 1. A\r\n  - [ ] 1.1 a\r\n  - [ ] 1.2 b\r\n- [ ] 2. B\r\n- [ ] 3. C' > "$MK/plc-want.md"
t pl-crlf-bytes 0 "" -- cmp "$PC2" "$MK/plc-want.md"
# LF lines in a CRLF file: the line after an LF line ends in LF
PM="$MK/plans/PLM.md"; printf '## Progress\r\n- [ ] 1. A\n- [ ] 2. B\r\n' > "$PM"
plnew "$PM"
MA plan add --repo o/r --parent 1 "a" >/dev/null 2>&1
printf '## Progress\r\n- [ ] 1. A\n  - [ ] 1.1 a\n- [ ] 2. B\r\n' > "$MK/plm-want.md"
t pl-mixed-bytes 0 "" -- cmp "$PM" "$MK/plm-want.md"
# notes of a deeper line or of the parent stay above the new line; after a last line without a
# line end in a mixed file, that line gets the line end of the line above it
PD="$MK/plans/PLD.md"; printf '## Progress\r\n- [ ] 3. F\n  - [ ] 3.1 L\n    - [ ] 3.1.1 D\n    note of 3.1\n- [ ] 4. G\n  note of 4' > "$PD"
plnew "$PD"
MA plan add --repo o/r --parent 3 "M" >/dev/null 2>&1; MA plan add --repo o/r --parent - "N" >/dev/null 2>&1
printf '## Progress\r\n- [ ] 3. F\n  - [ ] 3.1 L\n    - [ ] 3.1.1 D\n    note of 3.1\n  - [ ] 3.2 M\n- [ ] 4. G\n  note of 4\n- [ ] 5. N' > "$MK/pld-want.md"
t pl-notes-bytes 0 "" -- cmp "$PD" "$MK/pld-want.md"
# a parent's own note (at its sub-items' indent) stays with the parent, above its first sub-item
PO="$MK/plans/PLO.md"; printf '## Progress\n- [ ] 3. P\n  (#12, abc1234)\n- [ ] 4. Q\n' > "$PO"
plnew "$PO"
MA plan add --repo o/r --parent 3 "C" >/dev/null 2>&1
t pl-parent-note 0 "b'## Progress\\n- [ ] 3. P\\n  (#12, abc1234)\\n  - [ ] 3.1 C\\n- [ ] 4. Q\\n'" -- python -I -c "import sys; print(open(sys.argv[1],'rb').read())" "$PO"
# ids moved by a line added by hand above (a position is an id): the line would land under
# another item - nothing written, one STATE line names the line that is not its item's
PH="$MK/plans/PLH.md"; printf '## Progress\n- [ ] One\n- [ ] Two\n  - [ ] Two a\n' > "$PH"
plnew "$PH"
mkp sub "$PH" "- [ ] One" "- [ ] Hand added|- [ ] One"; mkp sub "$PH" "|- [ ] One" $'\n- [ ] One'
PHFP=$(mkp fp "$PH")
t pl-moved 0 "STATE marks: PLH.md: no line written for 2.2: line 3 is not item 2's" -- mklines plan add --repo o/r --parent 2 "New"
t pl-moved-kept 0 "$PHFP" -- mkp fp "$PH"
# a shift from above the parent is seen too, when the titles under the shifted id repeat
PR2="$MK/plans/PLR.md"; printf '## Progress\n- [ ] Phase\n  - [ ] Tests\n- [ ] Phase\n  - [ ] Tests\n' > "$PR2"
plnew "$PR2"
mkp sub "$PR2" "## Progress" $'## Progress\n- [ ] Hand'
PRFP=$(mkp fp "$PR2")
t pl-moved-above 0 "no line written for 2.2: line 3 is not item 2's" -- mklines plan add --repo o/r --parent 2 "X"
t pl-moved-above-kept 0 "$PRFP" -- mkp fp "$PR2"
# a numbered line with an edited title keeps its id: it moves nothing, the add is written
PE="$MK/plans/PLE.md"; printf '## Progress\n- [ ] 1. A\n- [ ] 2. B\n' > "$PE"
plnew "$PE"
mkp sub "$PE" "1. A" "1. A edited"
MA plan add --repo o/r --parent - "C" >/dev/null 2>&1
t pl-numbered-edited 0 "b'## Progress\\n- [ ] 1. A edited\\n- [ ] 2. B\\n- [ ] 3. C\\n'" -- python -I -c "import sys; print(open(sys.argv[1],'rb').read())" "$PE"
# lines without numbers: the line has none either, its id is its place; a checklist read in file
# order (its numbers repeat) gets a line without a number, never one that would read as a title
PU="$MK/plans/PLU.md"; printf '## Progress\n* [ ] A\n  * [ ] a1\n* [ ] B\n' > "$PU"
plnew "$PU"
t pl-unnumbered 0 "ADDED 1.2 version=2" -- MA plan add --repo o/r --parent 1 "a2"
t pl-unnumbered-line 0 "| :a1| :a2| :B" -- mkp marks "$PU"
t pl-unnumbered-bullet 0 "  * [ ] a2" -- cat "$PU"
PF="$MK/plans/PLF.md"; printf '## Progress\n- [ ] 1. Stage\n  - [ ] 2.5.5 speed\n- [ ] 2. Stage\n  - [ ] 2.5.5 speed\n' > "$PF"
plnew "$PF"
t pl-fileorder 0 "ADDED 2.2 version=2" -- MA plan add --repo o/r --parent 2 "more"
t pl-fileorder-line 0 "|~:more" -- bash -c "LIPOK_HOME='$MK/home' python -I '$PY' plan set --repo o/r 2.2 working >/dev/null 2>&1; python -I '$MK/mk.py' marks '$PF'"
t pl-fileorder-render 0 "left=0" -- MA plan render --repo o/r
# where no line can be written: one STATE line, the add and its output stand
PN="$MK/plans/PLN.md"; printf '## Progress\n- [ ] 1. A\n' > "$PN"
plnew "$PN"
mv "$PN" "$MK/away/PLN.md"
t pl-missing 0 "ADDED 2 version=2" -- MA plan add --repo o/r --parent - "Later"
mv "$MK/away/PLN.md" "$PN"
t pl-no-parent-line 0 "1:STATE marks: PLN.md: no line written for 2.1: its parent 2 has no line" -- mklines plan add --repo o/r --parent 2 "Sub"
t pl-no-parent-line-out 0 "ALREADY ADDED 2.1" -- MA plan add --repo o/r --parent 2 "Sub"
t pl-no-parent-line-kept 0 "b'## Progress\\n- [ ] 1. A\\n'" -- python -I -c "import sys; print(open(sys.argv[1],'rb').read())" "$PN"
mkp sub "$PN" "## Progress" "## Progres"
t pl-no-section 0 "1:STATE marks: bad checklist" -- mklines plan add --repo o/r --parent 1 "X"
mkp sub "$PN" "## Progres" "## Progress"
python -I -c "import os,stat,sys; os.chmod(sys.argv[1], stat.S_IREAD)" "$PN"
t pl-readonly 0 "1:STATE marks: PLN.md is read-only" -- mklines plan add --repo o/r --parent 1 "Y"
python -I -c "import os,stat,sys; os.chmod(sys.argv[1], stat.S_IREAD | stat.S_IWRITE)" "$PN"
t pl-title-unreadable 0 "1:STATE marks: PLN.md: no line written for 1.3: no line form reads back as the item" -- mklines plan add --repo o/r --parent 1 " Z"
# an edit of the checklist between the read and the write: nothing of it is lost, the line is added
cat > "$MK/plrace.py" <<'P'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("lipok", sys.argv[1])
lipok = importlib.util.module_from_spec(spec); spec.loader.exec_module(lipok)
real, calls, path = lipok.line_with, [], sys.argv[2]
def line_with(*a):
    calls.append(1)
    out = real(*a)
    if len(calls) == 1:   # the line made from the text read: a hand edit lands before the write
        b = open(path, "rb").read(); open(path, "wb").write(b.replace(b"## Progress", b"## Progress (edited)"))
    return out
lipok.line_with = line_with
rc = lipok.main(["lipok.py", "plan", "add", "--repo", "o/r", "--parent", "-", "Raced"])
print(f"rc={rc} made={len(calls)}")
P
t pl-race 0 "rc=0 made=2" -- env LIPOK_HOME="$MK/home" python -I "$MK/plrace.py" "$PY" "$PN"
t pl-race-kept 0 "b'## Progress (edited)\\n- [ ] 1. A\\n- [ ] 3. Raced\\n'" -- python -I -c "import sys; print(open(sys.argv[1],'rb').read())" "$PN"
# --- the lane guard of verify-pr --lane, and merge: the pinned merge a READY PR gets ---
# A fake gh whose PR head, merge state and calls live in files, so a test can move the head,
# merge it, or write a state file while the command waits on GitHub (MG_RACE: file|key|value,
# written when `gh pr checks` runs).
MG="$T/home/mg"; rm -rf "$MG"; mkdir -p "$MG/home/projects/o-r" "$MG/gh"
cp "$LIPOK_HOME/projects/o-r/project.json" "$MG/home/projects/o-r/"
cat > "$MG/gh.py" <<'P'
import json, os, pathlib, sys
d = pathlib.Path(os.environ["MG_DIR"]); a = sys.argv[1:]
with open(d / "calls.log", "a", encoding="utf-8") as f:
    f.write(" ".join(a) + "\n")
head = (d / "head").read_text().strip()
if a[:2] == ["pr", "view"] and "state,mergedAt,mergeCommit" in a:
    print(json.dumps({"state": "MERGED", "mergedAt": "2026-01-01T02:30:00Z", "mergeCommit": {"oid": "fedcba9876543210"}}
                     if (d / "merged").exists() else {"state": "OPEN", "mergedAt": None, "mergeCommit": None}))
elif a[:2] == ["pr", "view"]:
    print(json.dumps({"state": "OPEN", "isDraft": False, "headRefOid": head, "baseRefName": "main",
                      "autoMergeRequest": None, "mergeable": "MERGEABLE", "reviewDecision": "",
                      "files": [{"path": "src/app.js"}], "commits": [{"committedDate": "2026-01-01T00:00:00Z"}]}))
elif a[:2] == ["pr", "checks"]:
    race = os.environ.get("MG_RACE")
    if race:
        path, key, value = race.split("|")
        p = pathlib.Path(path)
        lines = [f"{key}: {value}" if l.split(":", 1)[0] == key else l for l in p.read_text(encoding="utf-8").splitlines()]
        p.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(json.dumps([{"name": "build", "bucket": "pass"}]))
elif a[:2] == ["api", "graphql"]:
    print(json.dumps({"data": {"repository": {"pullRequest": {"reviewThreads": {"nodes": []}}}}}))
elif a[:2] == ["pr", "merge"]:
    sha = a[a.index("--match-head-commit") + 1]
    if (d / "move").exists() or sha != head:
        print("GraphQL: Head branch was modified. Review and try the merge again.", file=sys.stderr); sys.exit(1)
    (d / "merged").write_text("1")
else:
    print("unknown", file=sys.stderr); sys.exit(1)
P
MGH=$(cd "$MG" && (pwd -W 2>/dev/null || pwd)); MGSW="$MGH/home/projects/o-r/tasks/t1/chunks/K1/lane-state.md"
H40=abcdef0123456789abcdef0123456789abcdef01; H40B=1234567890abcdef1234567890abcdef12345678
printf '%s\n' "$H40" > "$MG/gh/head"
MGA() { LIPOK_HOME="$MG/home" LIPOK_GH="python -I $MGH/gh.py" MG_DIR="$MGH/gh" $A "$@"; }
mgmerges() { grep -c '^pr merge' "$MG/gh/calls.log" 2>/dev/null; true; }   # gh pr merge calls so far
MGA task-new --repo o/r --title Mg >/dev/null 2>&1
MGT="$MG/home/projects/o-r/tasks/t1"; MGL="$MGT/lanes/1/state.md"; MGS="$MGT/chunks/K1/lane-state.md"
MGA chunk "$MGL" --chunk K1 >/dev/null 2>&1; MGA set "$MGL" chunk-status=WORKING >/dev/null 2>&1
MGA item "$MGS" --chunk K1 --slug m --item "m — merge guard" >/dev/null 2>&1
MGK=$(MGA get "$MGS" key | tr -d '\r'); MGA set "$MGS" status=REVIEWED >/dev/null 2>&1
mkdir -p "$MGT/chunks/K1/reports"; MGR="$MGT/chunks/K1/reports/m.md"
mgrep() { printf 'STATUS: REVIEWED\n%sHEAD: abcdef0\nTESTS: run 3, failed 0\nSABOTAGES: caught 1 of 1\nREVIEW: rounds 1, open majors 0\nBOTS: answered 0 of 0\nGATE: %s\n---\nu\n---\nPLAN-NOTE: n\n' "$1" "$G" > "$MGR"; }
mgrep "KEY: $MGK
"
mgvp() { MGA verify-pr 7 --repo o/r --report "$MGR" --lane "$MGL"; }
mgmerge() { MGA merge 7 --repo o/r --report "$MGR" --lane "$MGL" --sha "${1:-$H40}"; }
mgfirst() { mgmerge "$@" | tr -d '\r' | head -n 1; }
# verify-pr --lane: OK prints the full head sha (still the fourth word of the line, where the short one was)
t mg-vp-ok 0 "VERIFY OK 7 $H40" -- mgvp
t mg-vp-word4 0 "[$H40]" -- bash -c "printf '[%s]' \"\$(LIPOK_HOME='$MG/home' LIPOK_GH='python -I $MGH/gh.py' MG_DIR='$MGH/gh' python -I '$PY' verify-pr 7 --repo o/r --report '$MGR' --lane '$MGL' | tr -d '\r' | cut -d' ' -f4)\""
# the guard: the worker's lane-state REVIEWED under the report's KEY, the chunk not BLOCKED/DECISION
for st in WORKING BLOCKED DECISION; do
  MGA set "$MGS" status=$st >/dev/null 2>&1
  t "mg-vp-item-$st" 4 "VERIFY FAIL 7: lane-state status is $st, not REVIEWED" -- mgvp
done
MGA set "$MGS" status=REVIEWED >/dev/null 2>&1
t mg-vp-redirected 0 "REDIRECTED" -- MGA get "$MGL" pr-status
mgrep "KEY: ${MGK%#*}#9
"
t mg-vp-key 4 "lane-state key $MGK is not the report's KEY ${MGK%#*}#9" -- mgvp
mgrep ""
t mg-vp-no-key 4 "report has no 'KEY: <item key>'" -- mgvp
mgrep "KEY: $MGK
"
for cs in BLOCKED DECISION; do
  MGA set "$MGL" chunk-status=$cs >/dev/null 2>&1
  t "mg-vp-chunk-$cs" 4 "VERIFY FAIL 7: lane chunk-status is $cs" -- mgvp
done
# every failing point in the one line, the GitHub ones first
MGA set "$MGS" status=WORKING >/dev/null 2>&1
t mg-vp-all 4 "lane chunk-status is DECISION; lane-state status is WORKING, not REVIEWED" -- mgvp
MGA set "$MGS" status=REVIEWED >/dev/null 2>&1; MGA set "$MGL" chunk-status=WORKING >/dev/null 2>&1
# a lane naming no lane-state
MGA set "$MGL" lane-state=none >/dev/null 2>&1
t mg-vp-no-ls 4 "the lane names no readable lane-state" -- mgvp
MGA set "$MGL" "lane-state=$MGS" >/dev/null 2>&1
# the guard is read after GitHub's answers: a BLOCKED written while verify-pr waits on them counts
t mg-vp-race 4 "lane-state status is BLOCKED, not REVIEWED" -- env "MG_RACE=$MGSW|status|BLOCKED" bash -c "LIPOK_HOME='$MG/home' LIPOK_GH='python -I $MGH/gh.py' MG_DIR='$MGH/gh' python -I '$PY' verify-pr 7 --repo o/r --report '$MGR' --lane '$MGL'"
MGA set "$MGS" status=REVIEWED >/dev/null 2>&1
# without --lane there is no lane guard (the PR alone is checked)
MGA set "$MGS" status=WORKING >/dev/null 2>&1
t mg-vp-no-lane 0 "VERIFY OK 7 $H40" -- MGA verify-pr 7 --repo o/r --report "$MGR"
MGA set "$MGS" status=REVIEWED >/dev/null 2>&1
t mg-vp-ready 0 "VERIFY OK 7 $H40" -- mgvp
# merge: refused before gh pr merge on every failing guard, one line, exit 4
t mg-merge-usage 2 "merge <pr> --repo R --report F --lane" -- MGA merge 7 --repo o/r --report "$MGR" --lane "$MGL"
t mg-merge-on-item 2 "Manager's lanes" -- MGA merge 7 --repo o/r --report "$MGR" --lane "$MGS" --sha "$H40"
t mg-merge-short 4 "MERGE REFUSED 7: --sha abcdef0 is not a full commit sha" -- mgmerge abcdef0
t mg-merge-short-upper 4 "is not a full commit sha" -- mgmerge "$(printf '%s' "$H40" | tr a-f A-F)"
t mg-merge-other-pr 4 "MERGE REFUSED 8: the lane holds PR #7 READY, not #8 READY" -- MGA merge 8 --repo o/r --report "$MGR" --lane "$MGL" --sha "$H40"
t mg-merge-none-yet 0 "0" -- mgmerges
# a BLOCKED written by the worker between verify-pr and merge
MGA set "$MGS" status=BLOCKED >/dev/null 2>&1
t mg-merge-blocked 4 "MERGE REFUSED 7: lane-state status is BLOCKED, not REVIEWED" -- mgmerge
t mg-merge-blocked-lines 0 "1" -- bash -c "LIPOK_HOME='$MG/home' LIPOK_GH='python -I $MGH/gh.py' MG_DIR='$MGH/gh' python -I '$PY' merge 7 --repo o/r --report '$MGR' --lane '$MGL' --sha $H40 2>&1 | grep -c ."
t mg-merge-blocked-redirected 0 "REDIRECTED" -- MGA get "$MGL" pr-status
t mg-merge-not-ready 4 "the lane holds PR #7 REDIRECTED, not #7 READY: run verify-pr --lane first" -- mgmerge
MGA set "$MGS" status=REVIEWED >/dev/null 2>&1; mgvp >/dev/null 2>&1
# a BLOCKED or DECISION line the Manager took between verify-pr and merge
for cs in BLOCKED DECISION; do
  MGA set "$MGL" chunk-status=$cs >/dev/null 2>&1
  t "mg-merge-chunk-$cs" 4 "MERGE REFUSED 7: lane chunk-status is $cs" -- mgmerge
  MGA set "$MGL" chunk-status=WORKING >/dev/null 2>&1; mgvp >/dev/null 2>&1
done
# another attempt started after verify-pr: the key no longer the report's
MGA bump "$MGS" >/dev/null 2>&1; MGA set "$MGS" status=REVIEWED >/dev/null 2>&1
t mg-merge-key 4 "MERGE REFUSED 7: lane-state key ${MGK%#*}#2 is not the report's KEY $MGK" -- mgmerge
mgrep "KEY: ${MGK%#*}#2
"; MGK="${MGK%#*}#2"; mgvp >/dev/null 2>&1
# a BLOCKED written while merge waits on GitHub: the guard runs again after GitHub's answers
t mg-merge-race 4 "MERGE REFUSED 7: lane-state status is BLOCKED, not REVIEWED" -- env "MG_RACE=$MGSW|status|BLOCKED" bash -c "LIPOK_HOME='$MG/home' LIPOK_GH='python -I $MGH/gh.py' MG_DIR='$MGH/gh' python -I '$PY' merge 7 --repo o/r --report '$MGR' --lane '$MGL' --sha $H40"
MGA set "$MGS" status=REVIEWED >/dev/null 2>&1; mgvp >/dev/null 2>&1
# a head that moved since verify-pr: refused before gh pr merge
printf '%s\n' "$H40B" > "$MG/gh/head"
t mg-merge-moved 4 "the head moved since verify: abcdef0 was verified, the PR head is 1234567" -- mgmerge
t mg-merge-moved-redirected 0 "REDIRECTED" -- MGA get "$MGL" pr-status
printf '%s\n' "$H40" > "$MG/gh/head"; mgvp >/dev/null 2>&1
t mg-merge-still-none 0 "0" -- mgmerges
# a stale or mistyped --sha (the PR head is still the report's): refused, the lane stays READY
t mg-merge-wrong-sha 4 "MERGE REFUSED 7: the head moved since verify: 1234567 was verified, the PR head is abcdef0" -- mgmerge "$H40B"
t mg-merge-wrong-sha-ready 0 "READY" -- MGA get "$MGL" pr-status
t mg-merge-wrong-sha-none 0 "0" -- mgmerges
# a head that moves between the last check and the merge: gh refuses it (--match-head-commit)
: > "$MG/gh/move"
t mg-merge-moved-gh 4 "MERGE REFUSED 7: gh pr merge --match-head-commit abcdef0 failed (exit 1; a head that moved is refused here): GraphQL: Head branch was modified" -- mgmerge
t mg-merge-moved-gh-ready 0 "READY" -- MGA get "$MGL" pr-status
rm -f "$MG/gh/move"
# the merge: pinned to the full sha, then booked
t mg-merge-ok 0 "MERGE OK 7 $H40" -- mgfirst
t mg-merge-pinned 0 "pr merge 7 --repo o/r --squash --match-head-commit $H40" -- grep '^pr merge' "$MG/gh/calls.log"
t mg-merge-only-full 0 "" -- bash -c "! tr -d '\r' < '$MG/gh/calls.log' | grep '^pr merge' | grep -vE -- '--match-head-commit [0-9a-f]{40}\$'"
t mg-merge-booked 0 "booked: 7" -- grep '^booked:' "$MGL"
t mg-merge-pr-none 0 "none" -- MGA get "$MGL" pr-status
# run again: booked once, no second merge
t mg-merge-again 0 "ALREADY BOOKED 7" -- mgmerge
t mg-merge-once 0 "2" -- mgmerges
# merged on GitHub but not booked (book failed after the merge): booked, not merged again
MGA set "$MGL" booked=none pr=7 pr-status=READY >/dev/null 2>&1
t mg-merge-book-only 0 "BOOKED 7 fedcba9" -- mgmerge
t mg-merge-book-only-once 0 "2" -- mgmerges
# booked, and the lane moved on to another PR: a re-run still says ALREADY BOOKED
MGA set "$MGL" pr=9 pr-status=READY >/dev/null 2>&1
t mg-merge-rerun-moved-on 0 "ALREADY BOOKED 7" -- mgmerge
# merged but not booked, while the lane holds another PR: refused, nothing booked
MGA set "$MGL" booked=none >/dev/null 2>&1
t mg-merge-merged-other 4 "MERGE REFUSED 7: PR #7 is merged but not booked, and the lane holds PR #9 READY: book #7 once the lane no longer holds it" -- mgmerge
t mg-merge-merged-other-kept 0 "none" -- MGA get "$MGL" booked
t mg-merge-merged-other-pr 0 "pr: 9|pr-status: READY" -- bash -c "grep -E '^pr(-status)?:' '$MGL' | tr -d '' | paste -sd'|'"
MGA set "$MGL" pr=7 >/dev/null 2>&1
# the last line is book's
rm -f "$MG/gh/merged"; MGA set "$MGL" booked=none >/dev/null 2>&1; mgvp >/dev/null 2>&1
t mg-merge-last-line 0 "BOOKED 7 fedcba9 2026-01-01" -- bash -c "LIPOK_HOME='$MG/home' LIPOK_GH='python -I $MGH/gh.py' MG_DIR='$MGH/gh' python -I '$PY' merge 7 --repo o/r --report '$MGR' --lane '$MGL' --sha $H40 2>&1 | tr -d '\r' | tail -n 1"

# --- task-close stops the task's watchers, each by identity (lipok_watch.py beside lipok.py) ------
# Every process a case starts is started by wl.py, recorded with its pid and start time, and ended
# in its finally by that identity - never by name. Each case has its own LIPOK_HOME.
WL="$T/home/wl"; rm -rf "$WL"; mkdir -p "$WL"
cat > "$WL/wl.py" <<'P'
import importlib.util, json, os, pathlib, shutil, subprocess, sys, time
sys.dont_write_bytecode = True
lipok, base, case = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
scripts = lipok.resolve().parent
spec = importlib.util.spec_from_file_location("lipok_watch", scripts / "lipok_watch.py")
W = importlib.util.module_from_spec(spec); spec.loader.exec_module(W)
R = W._runner()
home = base / case / "home"; shutil.rmtree(base / case, ignore_errors=True)
(home / "projects" / "o-r").mkdir(parents=True)
shutil.copy(base.parent / "projects" / "o-r" / "project.json", home / "projects" / "o-r")
env = dict(os.environ, LIPOK_HOME=str(home), LIPOK_GH=f'"{sys.executable}" -c "import sys; sys.exit(1)"')
started = []
def start(argv, out):
    kw = {"creationflags": 0x200 | 0x08000000} if os.name == "nt" else {"start_new_session": True}
    with open(out, "wb") as f:
        p = subprocess.Popen(argv, stdout=f, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, env=env, **kw)
    s = R.process_start(p.pid); started.append((p.pid, s)); return p.pid, s
def alive(pid, s):
    return R.process_start(pid) == s
def wait(cond, secs):
    end = time.time() + secs
    while not cond() and time.time() < end:
        time.sleep(0.1)
    return cond()
def recs():
    # {stem: record} of watchers/*.json while watchers rewrite and remove them. One removed since
    # the listing is left out. One not read whole as an object (Windows refuses the open while
    # os.replace swaps it, or it is half written) is read again, 50 ms apart for up to 1 s, and
    # then kept as {}: still there, so `in` and `== {}` see it, and no half record is returned.
    def read(p):
        for i in range(20):
            time.sleep(0.05 if i else 0)
            try:
                r = json.loads(p.read_text(encoding="utf-8"))
            except FileNotFoundError:
                if not p.exists():
                    return None
                continue
            except (OSError, ValueError):
                continue
            if isinstance(r, dict):
                return r
        return {} if p.exists() else None
    d = home / "watchers"
    got = {p.stem: read(p) for p in d.glob("*.json")} if d.is_dir() else {}
    return {k: r for k, r in got.items() if r is not None}
def rec_of(pid):
    wait(lambda: any(r.get("pid") == pid for r in recs().values()), 20)
    return next(i for i, r in recs().items() if r.get("pid") == pid)
def lp(*a, lipok=lipok):
    r = subprocess.run([sys.executable, "-I", str(lipok), *a], env=env, capture_output=True, text=True,
                       encoding="utf-8")
    return r.returncode, r.stdout.splitlines(), [l for l in r.stderr.splitlines() if l.strip()]
def arm(task, session, out):
    return start([sys.executable, "-I", str(scripts / "lipok_watch.py"), "arm", "--repo", "o/r", "--task", task,
                  "--session", session, "--every", "1", "--record-every", "1", "--hours", "0.05"], out)
def events(task, name):
    p = home / "projects" / "o-r" / "tasks" / task / "events.jsonl"
    return [r for r in (json.loads(l) for l in p.read_text(encoding="utf-8").splitlines() if l.strip())
            if r["event"] == name]
def check(cond, *what):
    if not cond:
        print("WL BAD", case, *what); sys.exit(1)
try:
    assert lp("task-new", "--repo", "o/r", "--title", "W")[0] == 0
    if case == "close":
        # a live watcher of the task is stopped by identity; one of another task runs on
        apid, astart = arm("t1", "m1", base / case / "a.out"); aid = rec_of(apid)
        bpid, bstart = arm("t9", "m1", base / case / "b.out"); bid = rec_of(bpid)
        rc, out, err = lp("task-close", "--repo", "o/r")
        check(rc == 0 and out == [f"STOPPED {aid} pid={apid}", "CLOSED t1"] and err == [], rc, out, err)
        check(wait(lambda: not alive(apid, astart), 5), "watcher alive")
        said = (base / case / "a.out").read_text(encoding="utf-8").splitlines()[-1:]
        check(said in (["WATCH END stopped"], ["WATCH END closed"]), said)
        check(aid not in recs() and bid in recs() and alive(bpid, bstart), recs())
        stops = [(r["watcher"], r["verdict"], r["key"]) for r in events("t1", "watch.stopped")]
        check(stops == [(W.watcher_id("t1", "m1"), "stopped", f"watch-stopped:{aid}")], stops)
        # closed again: nothing left to stop, nothing printed but CLOSED, nothing recorded twice
        (home / "projects" / "o-r" / "active").write_text("t1\n", encoding="utf-8")
        rc, out, err = lp("task-close", "--repo", "o/r")
        check(rc == 0 and out == ["CLOSED t1"] and err == [], "again", rc, out, err)
        check(len(events("t1", "watch.stopped")) == 1, "again", events("t1", "watch.stopped"))
        W.stop_task_watchers("o/r", "t9", home=home)
    elif case == "reused":
        # a record whose pid now runs with another start time, and one whose process is gone:
        # reclaimed, and the process holding the reused pid is never signalled
        spid, sstart = start([sys.executable, "-c", "import time; time.sleep(120)"], base / case / "s.out")
        d = home / "watchers"; d.mkdir()
        base_rec = {"schema": 1, "pid_space": W.pid_space(), "session": "m1", "project": "o/r", "task": "t1",
                    "lanes": [], "seq": 0, "counters": {}}
        (d / "w-reused.json").write_text(json.dumps(dict(base_rec, id="w-reused", pid=spid, pid_start=sstart + 1)))
        dpid, dstart = start([sys.executable, "-c", "pass"], base / case / "d.out")
        check(wait(lambda: not alive(dpid, dstart), 10), "short process alive")
        (d / "w-dead.json").write_text(json.dumps(dict(base_rec, id="w-dead", pid=dpid, pid_start=dstart)))
        rc, out, err = lp("task-close", "--repo", "o/r")
        check(rc == 0 and out == [f"RECLAIMED w-dead pid={dpid}", f"RECLAIMED w-reused pid={spid}", "CLOSED t1"]
              and err == [], rc, out, err)
        check(alive(spid, sstart) and recs() == {}, "reused pid signalled or record left", recs())
        stops = sorted((r["watcher"], r["verdict"], r["key"]) for r in events("t1", "watch.stopped"))
        want = [(W.watcher_id("t1", "m1"), "reclaimed", "watch-stopped:w-dead"),
                (W.watcher_id("t1", "m1"), "reclaimed", "watch-stopped:w-reused")]
        check(stops == want, stops)
        # the same records met again (closed again): reclaimed again, recorded once; a record
        # without an id or a session is reclaimed and is one STATE line, recorded nothing
        (d / "w-reused.json").write_text(json.dumps(dict(base_rec, id="w-reused", pid=spid, pid_start=sstart + 1)))
        (d / "w-dead.json").write_text(json.dumps(dict(base_rec, id="w-dead", pid=dpid, pid_start=dstart)))
        (d / "w-nosess.json").write_text(json.dumps(dict(base_rec, id="w-nosess", pid=dpid, pid_start=dstart,
                                                          session=None)))
        (d / "w-noid.json").write_text(json.dumps(dict(base_rec, pid=dpid, pid_start=dstart)))
        (home / "projects" / "o-r" / "active").write_text("t1\n", encoding="utf-8")
        rc, out, err = lp("task-close", "--repo", "o/r")
        check(rc == 0 and out == [f"RECLAIMED w-dead pid={dpid}", f"RECLAIMED None pid={dpid}",
                                  f"RECLAIMED w-nosess pid={dpid}", f"RECLAIMED w-reused pid={spid}", "CLOSED t1"]
              and err == [f"STATE watch.stopped: a watcher record of pid {dpid} has no id",
                          "STATE watch.stopped: watcher w-nosess has no session"], "again", rc, out, err)
        stops = sorted((r["watcher"], r["verdict"], r["key"]) for r in events("t1", "watch.stopped"))
        check(stops == want and alive(spid, sstart) and recs() == {}, "again", stops, recs())
    elif case in ("fail", "raise", "lazy"):
        # lipok.py beside a lipok_watch.py that cannot stop a watcher, or raises: one STATE line,
        # task-close's result stands; with no watcher record, the module is never loaded
        stub = base / case / "stub"; stub.mkdir()
        for f in ("lipok.py", "lipok_state.py", "lipok_runner.py"):
            shutil.copy(scripts / f, stub / f)
        mark = base / case / "mark"
        body = {"fail": "def stop_task_watchers(repo, task, home=None):\n"
                        "    return {'stopped': [], 'reclaimed': [], 'failed': [({'id': 'w1', 'pid': 7}, 'still running')]}\n",
                "raise": "raise RuntimeError('watch broken')\n",
                "lazy": "raise RuntimeError('loaded')\n"}[case]
        (stub / "lipok_watch.py").write_text(f"open({str(mark)!r}, 'a').write('loaded')\n" + body, encoding="utf-8")
        if case != "lazy":
            (home / "watchers").mkdir(); (home / "watchers" / "w1.json").write_text("{}")
        rc, out, err = lp("task-close", "--repo", "o/r", lipok=stub / "lipok.py")
        want = {"fail": ["STATE watch: FAILED w1 pid=7: still running"],
                "raise": ["STATE watch: RuntimeError: watch broken"], "lazy": []}[case]
        check(rc == 0 and out == ["CLOSED t1"] and err == want, rc, out, err)
        check(mark.exists() == (case != "lazy"), "loaded", mark.exists())
    print("WL OK", case)
finally:
    for pid, s in started:
        if s is not None and alive(pid, s):
            W._terminate_identity(pid, s, R)
P
t wl-close-stops 0 "WL OK close" -- python -I "$WL/wl.py" "$PY" "$WL" close
t wl-close-reused 0 "WL OK reused" -- python -I "$WL/wl.py" "$PY" "$WL" reused
t wl-close-stop-fails 0 "WL OK fail" -- python -I "$WL/wl.py" "$PY" "$WL" fail
t wl-close-module-raises 0 "WL OK raise" -- python -I "$WL/wl.py" "$PY" "$WL" raise
t wl-close-lazy 0 "WL OK lazy" -- python -I "$WL/wl.py" "$PY" "$WL" lazy

# --- the usage guard's gate on chunk, item and bump ("launch rules" in lipok.py) -----------------
# lg.py makes every setting and gate through the real lipok_usage.py, at the real clock, in a
# LIPOK_HOME of its own for each scene.
LG="$T/home/lg"; rm -rf "$LG"; mkdir -p "$LG"
cat > "$LG/lg.py" <<'P'
import datetime, importlib.util, json, os, pathlib, re, shutil, subprocess, sys, time
sys.dont_write_bytecode = True
lipok, base, repo, case = pathlib.Path(sys.argv[1]).resolve(), pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3]), sys.argv[4]
scripts = lipok.parent
spec = importlib.util.spec_from_file_location("lipok_usage", scripts / "lipok_usage.py")
U = importlib.util.module_from_spec(spec); sys.modules["lipok_usage"] = U; spec.loader.exec_module(U)
base = base / case; shutil.rmtree(base, ignore_errors=True); base.mkdir()
NOW = int(time.time())
def z(delta):
    return U.iso(NOW + delta)
LATER, WEEK = z(3000), z(300000)     # the reset times of the two windows

class Scene:
    """A home with a task: lane 1 of worker w1 holds chunk K1 and its item a (attempt 1); lane 2 of
    worker w2 is free for a chunk, and so is chunk K2 of lane 1 for an item."""
    def __init__(self, name, lipok=lipok):
        self.home, self.lipok = base / name, lipok
        self.td = self.home / "projects" / "o-r" / "tasks" / "t1"
        made = base.parent / "made"                   # the first scene of a run makes it, the others copy it
        if made.is_dir():
            shutil.copytree(made, self.home)
            for f in (*self.td.glob("lanes/*/state.md"), *self.td.glob("chunks/*/lane-state.md")):
                f.write_text(f.read_text(encoding="utf-8").replace("@HOME@", self.home.as_posix()), encoding="utf-8")
            return
        p = self.home / "projects" / "o-r"; p.mkdir(parents=True)
        shutil.copy(base.parent.parent / "projects" / "o-r" / "project.json", p)
        self.ok("task-new", "--repo", "o/r", "--title", "T", "--lanes", "4")
        for n in (1, 2, 3):
            self.ok("set", self.lane(n), f"worker=w{n}", f"worker-dir=C:/w{n}")
        self.ok("chunk", self.lane(1), "--chunk", "K1")
        self.ok("item", self.ls(1), "--chunk", "K1", "--slug", "a", "--item", "one")
        self.ok("chunk", self.lane(3), "--chunk", "K3")
        shutil.copytree(self.home, made)
        for f in made.rglob("*state.md"):
            f.write_text(f.read_text(encoding="utf-8").replace(self.home.as_posix(), "@HOME@"), encoding="utf-8")
    def lane(self, n):
        return self.td / "lanes" / str(n) / "state.md"
    def ls(self, k):
        return self.td / "chunks" / f"K{k}" / "lane-state.md"
    def run(self, *args):
        r = subprocess.run([sys.executable, "-I", str(self.lipok), *map(str, args)], capture_output=True, cwd=base,
                           env=dict(os.environ, LIPOK_HOME=str(self.home), LIPOK_GH="false"))
        return r.returncode, r.stdout.decode("utf-8"), r.stderr.decode("utf-8", "replace")
    def ok(self, *args):
        rc, out, err = self.run(*args)
        assert rc == 0, (args, rc, out, err)
        return out
    def config(self, **settings):
        self.raw({"usage_guard": {"enabled": True, "five_hour_limit": 90, **settings}})
    def raw(self, value):
        (self.home / "config.json").write_text(value if isinstance(value, str) else json.dumps(value), encoding="utf-8")
    def read(self, five=None, week=None, at=0, resets=LATER, now=None, **more):
        """Publish a reading of claude's windows measured `at` seconds from now."""
        rows = [{"kind": k, "percentUsed": v, **({"resetsAt": r} if r else {})}
                for k, v, r in (("five_hour", five, resets), ("seven_day", week, WEEK)) if v is not None]
        return U.publish("claude", "usage", z(at), {"rateLimits": rows}, NOW + (at if now is None else now),
                         home=self.home, **more)["gate"]
    def provider(self, session, name):
        f = self.home / "sessions" / f"{session}.json"
        rec = json.loads(f.read_text(encoding="utf-8")); rec["provider"] = name
        f.write_text(json.dumps(rec), encoding="utf-8")
    def files(self):
        return {p.relative_to(self.home).as_posix(): (p.stat().st_mtime_ns, p.read_bytes() if p.is_file() else None)
                for p in self.home.rglob("*")}
    def launch(self, what="bump"):
        return self.run(*{"chunk": ("chunk", self.lane(2), "--chunk", "K2"),
                          "item": ("item", self.ls(3), "--chunk", "K3", "--slug", "c", "--item", "three"),
                          "bump": ("bump", self.ls(1))}[what])
    def refused(self, *parts, what="bump", command=None, lack=()):
        """The refusal: one line on stdout with `parts`, exit 5, no figure, and no file changed."""
        before = self.files()
        rc, out, err = self.run(*command) if command else self.launch(what)
        assert rc == 5 and err == "", (what, rc, out, err)
        assert re.fullmatch(r"REFUSED usage-guard: [^\r\n]+\r?\n", out), out
        for p in (*parts, "Finished work can still be reported and merged", "--force does not pass this"):
            assert p in out, (p, out)
        for p in ("%", *lack):
            assert p not in out, (p, out)
        assert self.files() == before, "a refused launch changed a file"
        return out
    def goes(self, warning=None, what="bump"):
        """The launch goes on; `warning` is what its one stderr line holds, None for no line."""
        rc, out, err = self.launch(what)
        want = {"chunk": "CHUNK-KEY t1/L2/K2", "item": "KEY t1/L3/K3/c#1", "bump": "KEY t1/L1/K1/a#"}[what]
        assert rc == 0 and out.splitlines()[-1].startswith(want) and "usage-guard:" not in out, (rc, out, err)
        if warning is None:
            assert err == "", err
        else:
            assert re.fullmatch(r"WARNING usage-guard: [^\r\n]+; the guard does not stop this launch\r?\n", err) and warning in err, err
def copy_scripts(name):
    d = base / name; d.mkdir()
    for f in scripts.glob("lipok*.py"):
        shutil.copy(f, d / f.name)
    return d

def inert():
    # guard absent, off or unset: what a script without the gate prints and writes, byte for byte;
    # with no config.json lipok_usage.py is not even loaded
    d, mark = copy_scripts("scripts"), base / "mark"
    text = lipok.read_text(encoding="utf-8")
    calls = re.findall(r"^    launch_gate\(.*\)\n", text, re.M)
    assert len(calls) == 3, calls
    (d / "ungated.py").write_text(re.sub(r"^    launch_gate\(.*\)\n", "", text, flags=re.M), encoding="utf-8")
    real = (d / "lipok_usage.py").read_text(encoding="utf-8")
    head, rest = real.split("import contextlib\n", 1)
    (d / "lipok_usage.py").write_text(f"{head}open({str(mark)!r}, 'a').close()\nimport contextlib\n{rest}", encoding="utf-8")
    def runs(sc, script):
        sc.lipok = d / script
        out = [sc.launch(w) for w in ("chunk", "item", "bump")]
        out.append(sc.launch("chunk"))                                     # the command's own refusal
        out.append(sc.run("bump", sc.home / "none" / "lane-state.md"))      # and NO STATE FILE
        out.append(sc.run("item", sc.ls(1)))                               # and USAGE
        def norm(b):
            return b and re.sub(rb"\d{4}-\d\d-\d\d[T ]\d\d:\d\d:\d\d(\.\d+)?", b"<time>", b)
        return out, {k: norm(v[1]) for k, v in sc.files().items()}
    for name, loaded in (("absent", False), ("folder", False), ("unset", True), ("off", True)):
        sc = Scene(name)
        if name != "absent":
            sc.config(); sc.read(95)
            assert not sc.read(95)["launch"]
            {"folder": lambda: (sc.home / "config.json").unlink(), "unset": lambda: sc.raw({"other": 1}),
             "off": lambda: sc.config(enabled=False)}[name]()
        kept = base / "kept"; shutil.rmtree(kept, ignore_errors=True); shutil.copytree(sc.home, kept)
        mark.unlink(missing_ok=True)
        gated = runs(sc, "lipok.py")
        assert mark.exists() == loaded, (name, "loaded", mark.exists())
        shutil.rmtree(sc.home); shutil.copytree(kept, sc.home)
        plain = runs(sc, "ungated.py")
        assert [r[0] for r in plain[0]] == [0, 0, 0, 4, 3, 2], plain[0]
        assert gated == plain, (name, [k for k in plain[1] if gated[1].get(k) != plain[1][k]], gated[0], plain[0])

def states():
    sc = Scene("s"); sc.config(weekly_limit=100)
    sc.goes("the usage is not known: 5-hour limit: no reading yet")        # no account folder at all
    for five, week, state in ((10, 10, "NORMAL"), (86, 10, "WARNING"), (10, 96, "WARNING")):
        assert sc.read(five, week)["state"] == state
        sc.goes()
    assert sc.read(88, 10)["state"] == "DRAINING"
    sc.refused(f"claude/default: 5-hour limit: nearly reached, resets {LATER}", lack=("Weekly", "resume"))
    assert sc.read(88, 98)["state"] == "DRAINING"
    sc.refused("5-hour limit: nearly reached", f"Weekly limit: nearly reached, resets {WEEK}")
    gate = sc.read(90, 10, session="w1")
    assert gate["state"] == "PAUSED_USAGE", gate
    sc.refused(f"5-hour limit: reached, resets {LATER}.", "(usage-guard resume claude/default)", lack=("Weekly",))
    U.session_stopped("claude", "w1", NOW, home=sc.home); U.session_stopped("claude", "w2", NOW, home=sc.home)
    assert U.session_stopped("claude", "w3", NOW, home=sc.home)["state"] == "WAITING_RESET"
    sc.refused("5-hour limit: reached")
    sc.read(90, 100)
    sc.refused("5-hour limit: reached", "Weekly limit: reached")
    sc = Scene("old"); sc.config(); sc.read(88, at=-1200)
    sc.goes("the last reading is too old (it was DRAINING)")
    # of the windows only a limited one with a fresh reading is named
    sc = Scene("part"); sc.config(weekly_limit=90)
    assert sc.read(88)["state"] == "DRAINING"
    sc.refused("5-hour limit: nearly reached", lack=("Weekly",))
    sc.config(); assert sc.read(88, 99)["state"] == "DRAINING"
    sc.refused("5-hour limit: nearly reached", lack=("Weekly",))
    sc.config(five_hour_limit=88)                                     # edited by hand since the gate was written
    sc.refused(f"5-hour limit: nearly reached, resets {LATER}")
    sc = Scene("nolimit"); sc.raw({"usage_guard": {"enabled": True}})
    sc.goes()
    # the states the contract's fixtures hold, copied as they are
    fixtures = repo / "tests" / "fixtures" / "usage" / "states"
    for name in ("PAUSED_USAGE", "WAITING_RESET", "DISABLED"):
        sc = Scene(name); sc.config()
        shutil.copytree(fixtures / name, sc.home / "usage" / "claude" / "default")
        sc.goes() if name == "DISABLED" else sc.refused("5-hour limit: reached")

def edges():
    # equality counts, and a margin moves its own threshold only
    sc = Scene("e")
    for margins, five, state in (({}, 84.9, "NORMAL"), ({}, 85, "WARNING"), ({}, 87.9, "WARNING"), ({}, 88, "DRAINING"),
                                 ({}, 89.9, "DRAINING"), ({}, 90, "WAITING"),
                                 ({"warning_margin": 20, "stop_new_agents_margin": 10}, 79.9, "WARNING"),
                                 ({"warning_margin": 20, "stop_new_agents_margin": 10}, 80, "DRAINING"),
                                 ({"stop_new_agents_margin": 0}, 89.9, "WARNING")):
        shutil.rmtree(sc.home / "usage", ignore_errors=True); sc.config(**margins)
        assert sc.read(five)["state"].startswith(("PAUSED", "WAITING") if state == "WAITING" else state), (five, state)
        if state in ("NORMAL", "WARNING"):
            sc.goes()
        else:
            sc.refused("5-hour limit: nearly reached" if state == "DRAINING" else "5-hour limit: reached")

def commands():
    # each of the three is refused, with --force too, and goes on after a resume
    for what in ("chunk", "item", "bump"):
        sc = Scene(what); sc.config(); sc.read(95, at=-1200)
        out = sc.refused("5-hour limit: reached", what=what)
        if what != "bump":
            args = {"chunk": ("chunk", sc.lane(1), "--chunk", "K9", "--force"),
                    "item": ("item", sc.ls(1), "--chunk", "K1", "--slug", "z", "--item", "z", "--force")}[what]
            assert sc.refused(command=args) == out
        k1 = ("item", sc.ls(1), "--chunk", "K1", "--item", "z", "--slug")
        for args in {"chunk": (("chunk", sc.lane(1), "--chunk", "zz"), ("chunk", sc.ls(1), "--chunk", "K9")),
                     "item": ((*k1, "BAD!"), (*k1, "z", "--attempts", "0"), ("item", sc.lane(1), *k1[2:], "z")),
                     "bump": (("bump", sc.ls(1), "x"),)}[what] + ((what,),):
            assert sc.run(*args)[0] == 2, args                        # the arguments are checked first
        name = "state.md" if what == "chunk" else "lane-state.md"
        more = {"chunk": ("--chunk", "K1"), "item": ("--chunk", "K1", "--slug", "z", "--item", "z"), "bump": ()}[what]
        rc, out, err = sc.run(what, sc.home / "none" / "x" / name, *more)
        assert rc == 3 and out.startswith("NO STATE FILE") and err == "", (rc, out, err)
        U.resume("claude", "default", NOW, home=sc.home)
        assert sc.read(10)["state"] == "NORMAL"
        sc.goes(what=what)
    # a task from before the log existed: a refused launch does not migrate it
    sc = Scene("old"); sc.config(); sc.read(95)
    for f in ("events.jsonl", "plan.json"):
        (sc.td / f).unlink()
    for what in ("chunk", "item", "bump"):
        sc.refused(what=what)
    sc.config(enabled=False)
    assert sc.launch()[0] == 0 and (sc.td / "plan.json").exists()

def resets():
    sc = Scene("unknown"); sc.config(); sc.read(95, resets=None)
    sc.refused("5-hour limit: reached, resets at an unknown time")
    sc = Scene("passed"); sc.config(); sc.read(95, at=-3600, resets=z(-600))
    sc.refused(f"5-hour limit: reached, reset time {z(-600)} has passed, waits for a reading that confirms it.")
    sc = Scene("ready"); sc.config(auto_resume=False); sc.read(95, at=-3600, resets=z(-600))
    assert sc.read(5)["suspension"]["ready"]
    sc.refused("5-hour limit: reached, reset confirmed; waits only for the resume by hand.")
    sc = Scene("raised"); sc.config(auto_resume=False, weekly_limit=90); sc.read(95, 95, at=-3600, resets=z(-600))
    sc.config(auto_resume=False, weekly_limit=99); assert sc.read(5, 95)["suspension"]["ready"]
    sc.refused(f"Weekly limit: reached, its limit was raised or removed since; waits only for the resume by hand.")
    sc = Scene("unread"); sc.config(weekly_limit=90); sc.read(95, at=-3600, resets=z(-600))
    assert not sc.read(5)["suspension"]["ready"]
    sc.refused("5-hour limit: reached, reset confirmed; the suspension is judged again at the account's next reading.",
               lack=("only for",))
    assert sc.read(5, 5)["suspension"] is None
    sc.goes()
    # a limit raised while a limited window has no fresh reading: the line says that it is over
    for name, more in (("raised-unread", {"weekly_limit": 90}), ("raised-old", {})):
        sc = Scene(name); sc.config(**more); sc.read(95, at=-1200)
        U.set_config({"usage_guard.five_hour_limit": 99}, NOW, home=sc.home)
        sc.refused("5-hour limit: reached, its limit was raised or removed since; the suspension is judged again at")
    sc = Scene("both"); sc.config(weekly_limit=90); sc.read(95, 95, at=-3600, resets=z(-600)); sc.read(5, 95)
    sc.refused("5-hour limit: reached, reset confirmed; Weekly limit: reached, resets", lack=("judged again", "only for"))

def settings():
    # settings that cannot be used: a suspension still refuses, anything else warns
    broken = ("{", "[]", {"usage_guard": {"enabled": True, "five_hour_limit": 500}},
              {"usage_guard": {"enabled": True, "providers": {"claude": {"limits": {"hourly": 90}}}}})
    for n, (five, refuse) in enumerate(((95, True), (88, False), (10, False))):
        sc = Scene(f"b{n}"); sc.config(); sc.read(five)
        for text in broken:
            sc.raw(text)
            sc.refused("5-hour limit: reached", "correct the settings first, they cannot be used: ",
                       lack=("usage-guard set", "disable")) if refuse else sc.goes("the settings cannot be used: ")
    sc = Scene("line"); sc.config(); sc.read(95, at=-3600, resets=z(-600)); sc.config(weekly_limit=90)
    sc.read(5); sc.raw({"usage_guard": {"enabled": True, "providers": {"a\nb": []}}})
    sc.refused("reset confirmed", "they cannot be used: ", lack=("judged again",))
    sc = Scene("bare"); sc.raw("{")                                    # and with no usage/ folder
    sc.goes("the settings cannot be used: ")
    sc = Scene("dir"); (sc.home / "config.json").mkdir()
    sc.goes("the settings cannot be used: ")

def files():
    # gate.json missing or broken: state.json answers; both broken: a warning
    for name, five in (("hold", 95), ("drain", 88)):
        sc = Scene(name); sc.config(); sc.read(five); d = sc.home / "usage" / "claude" / "default"
        for text in ("{", '{"schema": 2}', None):
            (d / "gate.json").unlink() if text is None else (d / "gate.json").write_text(text)
            sc.refused("5-hour limit: ")
        (d / "gate.json").write_text("{"); (d / "state.json").write_text("{")
        sc.goes("the usage is not known: the state of claude/default is broken")
    # the state cannot be read, the gate can: refused, with no window named
    for text in ("{", '{"schema": 2}'):
        sc = Scene(f"draining{len(text)}"); sc.config(); sc.read(88)
        (sc.home / "usage" / "claude" / "default" / "state.json").write_text(text)
        sc.refused("claude/default: a limit is nearly reached.")
    sc = Scene("folder"); sc.config(); sc.read(88)
    f = sc.home / "usage" / "claude" / "default" / "state.json"; f.unlink(); f.mkdir()
    sc.refused("claude/default: a limit is nearly reached.")

def whose():
    # the lane's worker decides whose gate it is; item and bump find it through their lane's number
    sc = Scene("two"); sc.config()
    a = U.account_id("a@x")
    sc.read(95, account="a@x", session="w1"); sc.read(10, account="b@x", session="w2"); sc.read(10, account="b@x", session="w3")
    sc.refused(f"no new work on claude/{a}: 5-hour limit: reached")
    sc.goes(what="chunk"); sc.goes(what="item")
    sc.ok("set", sc.lane(1), "worker=w9")
    sc.goes("claude has 2 accounts and this one is not known")
    sc = Scene("chunk"); sc.config()
    sc.read(95, account="a@x", session="w2"); sc.read(10, account="b@x", session="w1")
    sc.refused(f"claude/{a}", what="chunk"); sc.goes()
    # no worker yet, or one without a record: claude's only account
    sc = Scene("none"); sc.config(); sc.read(95)
    for w in ("none", "", "w9"):
        sc.ok("set", sc.lane(1), f"worker={w}", "worker-dir=none")
        sc.refused("claude/default: 5-hour limit: reached")
    sc.refused(command=("chunk", sc.lane(4), "--chunk", "K4"))
    # another provider: claude's suspension is not its own, and its own is not claude's
    sc = Scene("other"); sc.config(); sc.read(95); sc.provider("w1", "simulated")
    sc.goes(); sc.refused("claude/default", what="item")
    sc.config(providers={"simulated": {"limits": {"short": 80}}})
    sc.goes("Short window: no reading yet")
    U.publish("simulated", "s", z(0), {"windows": [{"id": "short", "label": "Short window", "used_percent": 79,
                                                    "resets_at": LATER}]}, NOW, home=sc.home)
    sc.refused("simulated/default: Short window: nearly reached")
    shutil.rmtree(sc.home / "usage" / "claude"); sc.read(10); sc.goes(what="item")
    sc.provider("w1", "nobody"); sc.goes("the usage is not known: no")
    # block: launch-only refuses new work, none never does
    d = copy_scripts("scripts")
    for name, block in (("soft", "launch-only"), ("free", "none")):
        (d / f"lipok_usage_{name}.py").write_text(
            f"PROVIDER = dict(name={name!r}, measure='push', block={block!r}, confirm_reset='yes', resume='auto',\n"
            "    stale_seconds=900, windows=[{'id': 'w', 'label': 'Day'}], normalize=lambda raw: raw['windows'])\n")
        sc = Scene(name, d / "lipok.py"); sc.config(providers={name: {"limits": {"w": 80}}}); sc.provider("w1", name)
        msg = {"provider": name, "source": "s", "measured_at": z(0),
               "raw": {"windows": [{"id": "w", "label": "Day", "used_percent": 95, "resets_at": LATER}]}}
        r = subprocess.run([sys.executable, "-I", str(d / "lipok.py"), "usage-guard", "publish"], capture_output=True,
                           input=json.dumps(msg).encode(), env=dict(os.environ, LIPOK_HOME=str(sc.home)))
        gate = json.loads(r.stdout)["gate"]
        assert gate["suspension"] and gate["launch"] == (block == "none"), gate
        sc.refused(f"{name}/default: Day: reached") if block == "launch-only" else sc.goes()

def fault():
    # lipok_usage.py that cannot be loaded or raises: the launch goes on, with a warning only when
    # there are settings
    d = copy_scripts("scripts"); real = (d / "lipok_usage.py").read_text(encoding="utf-8")
    for n, text in enumerate(("raise RuntimeError('no\\nmodule')\n", "def broken(:\n", None, "raise SystemExit(0)\n",
                              real + "\ndef session_gate(*a, **k):\n    raise KeyError('x')\n")):
        (d / "lipok_usage.py").unlink(missing_ok=True) if text is None else (d / "lipok_usage.py").write_text(text, encoding="utf-8")
        sc = Scene(f"f{n}", d / "lipok.py"); sc.config(); sc.read(95)
        for what in ("chunk", "item", "bump"):
            sc.goes("it could not be asked: ", what=what)
        # a stderr that is closed or cannot be written neither moves the line to stdout nor stops the launch
        for broken in ("None", "type('E', (), {'write': lambda *a: open(''), 'flush': lambda *a: None})()"):
            code = f"import runpy, sys; sys.argv = sys.argv[1:]; sys.stderr = {broken}; runpy.run_path(sys.argv[0], run_name='__main__')"
            r = subprocess.run([sys.executable, "-I", "-c", code, str(sc.lipok), "bump", str(sc.ls(1))], capture_output=True,
                               env=dict(os.environ, LIPOK_HOME=str(sc.home)))
            assert r.returncode == 0 and r.stdout.startswith(b"KEY ") and len(r.stdout.splitlines()) == 1, r
        (sc.home / "config.json").unlink(); sc.goes()
    # a config.json that is there but refuses its stat is not "no settings"
    sc = Scene("stat"); sc.config(); sc.read(95)
    code = """import pathlib, runpy, sys
sys.argv = sys.argv[1:]; real = pathlib.Path.stat
def stat(self, **k):
    if self.name == "config.json":
        raise PermissionError(13, "no")
    return real(self, **k)
pathlib.Path.stat = stat; runpy.run_path(sys.argv[0], run_name="__main__")"""
    r = subprocess.run([sys.executable, "-I", "-c", code, str(lipok), "bump", str(sc.ls(1))], capture_output=True,
                       env=dict(os.environ, LIPOK_HOME=str(sc.home)))
    assert r.returncode == 5 and r.stdout.startswith(b"REFUSED usage-guard: "), r

def others():
    # everything that is not a launch works during a suspension as it does without one
    subprocess.run(["git", "init", "-q", str(base)], check=True)   # for gate-run: a tree that is not clean
    (base / "plan.md").write_text("# P\n## Progress\n- [ ] 1. One\n", encoding="utf-8")
    out = []
    for name in ("free", "held"):
        sc = Scene(name)
        if name == "held":
            sc.config(); sc.read(95); sc.refused()
        got = [sc.run(*args) for args in (
            ("plan", "import", "--repo", "o/r", "--plan", base / "plan.md"), ("plan", "show", "--repo", "o/r"),
            ("plan", "add", "--repo", "o/r", "--parent", "-", "Two"), ("plan", "set", "--repo", "o/r", "1", "working"),
            ("get", sc.lane(1), "chunk"), ("set", sc.ls(1), "status=REVIEWED"), ("show", sc.ls(1)),
            ("line", sc.lane(1), "READY", "t1/L1/K1/a#1"), ("stall-check", sc.lane(1), "--repo", "o/r"),
            ("verify-pr", "7", "--repo", "o/r", "--report", base / "none.md", "--lane", sc.lane(1)),
            ("merge", "7", "--repo", "o/r", "--report", base / "none.md", "--lane", sc.lane(1), "--sha", "a" * 40),
            ("task-set", "--repo", "o/r", "title=V"), ("lane-env", "--repo", "o/r", "--lane", "1"),
            ("required-checks", "--repo", "o/r"), ("gate-run", "--repo", "o/r", "--out", base / "out"),
            ("book", sc.lane(1), "7", "--repo", "o/r"), ("line", sc.lane(1), "CHUNK_DONE", "t1/L1/K1"),
            ("lock", "run", "r", "--holder", "h", "--repo", "o/r", "--", sys.executable, "-c", "pass"),
            ("lock", "acquire", "r", "--holder", "h", "--repo", "o/r"), ("lock", "release", "r", "--holder", "h", "--repo", "o/r"),
            ("task-new", "--repo", "o/r", "--title", "U"), ("task-close", "--repo", "o/r"))]
        assert all("usage-guard:" not in o + e and rc != 5 for rc, o, e in got), got
        out.append([(rc, re.sub(r"\d{4}-\d\d-\d\dT[\d:.]+Z", "<time>", (o + e).replace(sc.home.as_posix(), "H")
                                .replace(str(sc.home), "H"))) for rc, o, e in got])
    assert out[0] == out[1], [x for x in zip(*out) if x[0] != x[1]]

{f.__name__: f for f in (inert, states, edges, commands, resets, settings, files, whose, fault, others)}[case]()
print("LG OK", case)
P
for c in ${LG_CASES:-inert states edges commands resets settings files whose fault others}; do
  t "lg-$c" 0 "LG OK $c" -- python -I "$LG/lg.py" "$PY" "$LG" "$(dirname "$0")/.." "$c"
done
# --- end of the usage guard's gate ---

# the reset list names every path this script creates in the test dir, so a rerun starts clean
# (paths are always written "$T/<literal name>", never "$T/$var")
USED=$(grep -oE '\$\{?T\}?"?/[A-Za-z0-9_.-]*' "$0" | sed -E 's|^\$\{?T\}?"?/||; /^$/d; /^\.lipok-tests$/d' | LC_ALL=C sort -u | tr '\n' ' ')
LISTED=$(printf '%s\n' $OWNED | LC_ALL=C sort -u | tr '\n' ' ')
t reset-covers-all 0 "" -- test "$USED" = "$LISTED"
# nested runs only check their arguments and folder (LIPOK_RUNSH_CHECK_ONLY), never run the suite
chk() { LIPOK_RUNSH_CHECK_ONLY=1 bash "$0" "$@"; }
t reset-needs-dir 2 "usage:" -- chk "$PY" ""
t reset-needs-py 2 "usage:" -- chk "" "$T/foreign"
# a new folder passes the check, and check-only mode creates nothing
t reset-accepts-new 3 "check only:" -- chk "$PY" "$T/foreign/new"
t reset-check-creates-nothing 1 "" -- test -e "$T/foreign/new"
# a run nested two deep stops before anything else, even in check-only mode
t reset-depth-cap 4 "nested too deep" -- env LIPOK_RUNSH_DEPTH=2 LIPOK_RUNSH_CHECK_ONLY=1 bash "$0" "$PY" "$T/foreign/new"
# a non-empty folder this script never used is refused and left as it was
mkdir -p "$T/foreign/proj"; echo keep > "$T/foreign/proj/keep.txt"
t reset-refuses-foreign 2 "not a test folder" -- chk "$PY" "$T/foreign"
t reset-foreign-kept 0 "keep" -- cat "$T/foreign/proj/keep.txt"
t reset-foreign-unmarked 1 "" -- test -e "$T/foreign/.lipok-tests"
# an OWNED entry that would reach outside the test dir stops the run before anything is removed
for bad in .. . a/b 'x*'; do
  sed "s|^OWNED=\"|OWNED=\"$bad |" "$0" > "$T/foreign/bad-owned.sh"
  t "reset-owned-plain $bad" 2 "bad OWNED entry" -- env LIPOK_RUNSH_CHECK_ONLY=1 bash "$T/foreign/bad-owned.sh" "$PY" "$T/foreign/new"
done
echo "PASS=$PASS FAIL=$FAIL"
