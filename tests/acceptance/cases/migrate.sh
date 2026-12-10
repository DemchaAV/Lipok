#!/usr/bin/env bash
# A task that ran under Lipok 1.1.0, taken up by the current scripts. The fixture
# (tests/fixtures/acceptance/migrate-1.1.0) is such a task, anonymised: its state files written by
# the 1.1.0 lipok.py itself (then its paths made @ROOT@ and its times fixed), and the files a
# Manager and its workers write by hand - the plan's ## Progress checklist with marks [x]/[~]/[>]
# and "(#n, sha)" annotations, chunk briefs and plans, item briefs, reports, done.md - two of
# them CRLF (its .gitattributes stores them as they are).
# Two lanes: lane 1 finished K1 and holds K3's item READY (PR 16), lane 2 finished K2 (a brief of
# two items) and works on K4's second item in its second attempt; PRs 11-15 are booked.
#
# Two copies of it are migrated, one by `plan import`, one on its first touch by a current command
# (the executor's `bump`). Checked: every item with its status, chunk, lane and PR, the chunks,
# the lanes and the booked PRs come through, the same either way; the 1.1.0 files are only read;
# the checklist is not written while its marks agree, and once the task goes on (a merge, a
# CHUNK_DONE, an item started) only its marks change, its text and CRLF line ends as they were.
# Then the 1.1.0 commands - the 1.1.0 lipok.py, kept in the fixtures as the tag holds it (CI's
# shallow clone has no tags) - run on the imported copy: each works as it did and leaves the log
# alone (a guard: 1.1.0 does not know the log); a few also read the copy whose lane states the
# current scripts have since rewritten.
. "$(dirname "$0")/../lib.sh"
FIX="$ACC/../fixtures/acceptance/migrate-1.1.0"
V110="$ACC/../fixtures/acceptance/v1.1.0/lipok.py"
V110_BLOB=5593df832d8ba7e7f09b885455aced258f3f38c8   # git rev-parse v1.1.0:skills/lipok/scripts/lipok.py

# world <dir>: a copy of the fixture whose @ROOT@ is <dir>, as the 1.1.0 scripts wrote real paths
world() {
  mkdir -p "$1" && cp -R "$FIX/." "$1/" || return 1
  local f; grep -rl "@ROOT@" "$1" | while IFS= read -r f; do sed -i "s#@ROOT@#$1#g" "$f"; done
  mkdir -p "$1/home/.claude/projects/wk1" "$1/home/.claude/projects/wk2"
}
crlf() { [ "$(tr -cd '\r' < "$1" | wc -c)" = "$(wc -l < "$1")" ]; }   # every line ends in CRLF
nomarks() { sed 's/^\( *- \)\[.\]/\1[]/' "$1"; }   # the file with every mark emptied, bytes kept

# --- the fixture is what it says ----------------------------------------------------------------
eq v110-is-the-tag "$V110_BLOB" "$(git hash-object --no-filters "$V110")"
t fixture-plan-crlf 0 "" -- crlf "$FIX/plans/PLAN.md"
t fixture-chunk-plan-crlf 0 "" -- crlf "$FIX/lipok/projects/example-demo/tasks/t1/chunks/K4/plan.md"
eq fixture-lf-files "0" "$(find "$FIX" -type f ! -path '*/plans/PLAN.md' ! -path '*/chunks/K4/plan.md' -exec cat {} + | tr -cd '\r' | wc -c | tr -d ' ')"
eq fixture-no-log "0" "$(find "$FIX" -name events.jsonl -o -name plan.json | wc -l | tr -d ' ')"

# --- copy B: `plan import` migrates it ----------------------------------------------------------
B="$CASE_DIR/b"; world "$B"; TB="$B/lipok/projects/example-demo/tasks/t1"
LB() { LIPOK_HOME="$B/lipok" LP "$@"; }
cp -R "$B/lipok" "$CASE_DIR/b-before"; cp "$B/plans/PLAN.md" "$CASE_DIR/b-plan-before"
t import 0 "MIGRATED t1 35 records, 13 items" -- LB plan import --repo example/demo
SHOW=$(cat <<'EOF'
1 merged Parser (#12, 4b7e1d2) - tokens, tree, error positions (K1 L1; PR #12)
  1.1 merged core (#11, 3f2a9c1) - tokens and the tree · deps: none (K1 L1; PR #11)
  1.2 merged errors (#12, 4b7e1d2) - error positions · deps: core (K1 L1; PR #12)
2 merged Tokenizer
  2.1 merged Lexer rules (#13, 5c8f2e3) (K2 L2; PR #13)
  2.2 merged Error recovery (#14, 6d9a3f4) (K2 L2; PR #14)
3 ready Renderer (#16) - waiting to merge (K3 L1; PR #16)
  3.1 ready layout (#16) - page layout · deps: none (K3 L1; PR #16)
4 handed_out Exporter (K4 L2)
  4.1 merged csv (#15, 8f1c5b6) - CSV writer · deps: none (K4 L2; PR #15)
  4.2 working json - JSON writer · deps: none (K4 L2)
  4.3 pending export-docs - the export guide · deps: csv, json (K4 L2)
5 pending Release notes
PLAN t1 all items=13 merged=7 ready=2 working=1 handed_out=1 pending=2 blocked=0 decision=0 dropped=0 version=1
EOF
)
eq import-plan "$SHOW" "$(LB plan show --repo example/demo | tr -d '\r')"
EB="$TB/events.jsonl"
# the merge commits of the "(#n, sha)" annotations, on the items that carry them
MERGED="1:12:4b7e1d2 1.1:11:3f2a9c1 1.2:12:4b7e1d2 2.1:13:5c8f2e3 2.2:14:6d9a3f4 4.1:15:8f1c5b6"
for x in $MERGED; do
  IFS=: read -r i p s <<< "$x"
  eq "import-merged-$i" "1" "$(H events "$EB" event=item.merged id="$i" pr="$p" sha="$s" migrated=True)"
done
eq import-ready-sha "1" "$(H events "$EB" event=item.ready id=3.1 pr=16 sha=abc1234 owner=local_wk1)"
eq import-attempt "1" "$(H events "$EB" event=item.started id=4.2 attempt=2 owner=local_wk2)"
eq import-chunks "K1:done K2:done K3:handed_out K4:handed_out" "$(for k in K1 K2 K3 K4; do
  if [ "$(H events "$EB" event=chunk.done chunk=$k)" = 1 ]; then printf '%s:done ' $k
  elif [ "$(H events "$EB" event=chunk.handed_out chunk=$k)" = 1 ]; then printf '%s:handed_out ' $k; fi; done | sed 's/ $//')"
eq import-lanes "1 1" "$(H events "$EB" event=lane.deployed lane=1) $(H events "$EB" event=lane.deployed lane=2)"
eq import-no-loose-pr "0" "$(H events "$EB" event=pr.merged)"   # every booked PR is on a merged item
eq import-all-migrated "35" "$(H events "$EB" migrated=True)"
LS replay "$EB" > "$CASE_DIR/replay-b.json"
t import-replay 0 "" -- cmp "$CASE_DIR/replay-b.json" "$TB/plan.json"
# the 1.1.0 files are only read: its whole LIPOK_HOME holds the log and plan.json besides, nothing else
eq import-reads-only "Only in $TB: events.jsonl|Only in $TB: plan.json" \
  "$(diff -rq "$CASE_DIR/b-before" "$B/lipok" | sed "s#$CASE_DIR/b-before#$B/lipok#" | tr -d '\r' | paste -sd '|')"
t import-checklist-unwritten 0 "" -- cmp "$CASE_DIR/b-plan-before" "$B/plans/PLAN.md"
t import-again 0 "ALREADY IMPORTED t1 PLAN.md" -- LB plan import --repo example/demo
eq import-again-nothing "35" "$(wc -l < "$EB" | tr -d ' ')"

# --- copy A: the first touch of a current command migrates it -----------------------------------
world "$CASE_DIR"; TA="$LIPOK_HOME/projects/example-demo/tasks/t1"; CL="$CASE_DIR/plans/PLAN.md"
cp "$CL" "$CASE_DIR/plan-before"; TEXT0=$(nomarks "$CL" | od -An -c)
o=$(LP bump "$TA/chunks/K4/lane-state.md" 2>"$CASE_DIR/bump.err"); rc=$?
eq touch-stdout "0 KEY t1/L2/K4/json#3" "$rc $(printf '%s' "$o" | tr -d '\r')"
eq touch-stderr "STATE migrated: t1 from its Lipok 1.1.0 files, 35 records" "$(tr -d '\r' < "$CASE_DIR/bump.err")"
eq touch-same-plan "$(H items "$TB/plan.json")" "$(H items "$TA/plan.json")"
eq touch-show "$SHOW" "$(LP plan show --repo example/demo | tr -d '\r')"   # chunk, lane and PR too
for x in $MERGED; do
  IFS=: read -r i p s <<< "$x"
  eq "touch-merged-$i" "1" "$(H events "$TA/events.jsonl" event=item.merged id="$i" pr="$p" sha="$s" migrated=True)"
done
eq touch-attempt "1" "$(H events "$TA/events.jsonl" event=item.started id=4.2 attempt=3 key=item:t1/L2/K4/json#3)"
t touch-checklist-unwritten 0 "" -- cmp "$CASE_DIR/plan-before" "$CL"
o=$(LP bump "$TA/chunks/K4/lane-state.md" 2>&1)
eq touch-once "KEY t1/L2/K4/json#4" "$(printf '%s' "$o" | tr -d '\r')"

# --- the task goes on: #16 merges, K3 is done, item 5 starts; only marks change in the checklist -
# Known gap (XFAIL): the 1.1.0 Manager annotated item 3's checklist line with its PR, "(#16)", so
# the migration gives both 3 and its chunk's line 3.1 PR 16 (as schema.md says); `book` merges
# only the one unfinished item that carries the PR, finds two, merges neither and says
# "PR #16 is no item of the plan" - so 3.1 stays ready, and CHUNK_DONE leaves 3 ready.
XFAIL_CHECKS="shared-pr-book-merges-3.1 shared-pr-chunk-done-merges-3 shared-pr-mark-3"
R16="$TA/chunks/K3/reports/layout.md"
sed -i "s#^GATE: none#GATE: $GATE#" "$R16"
t verify-16 0 "VERIFY OK 16 abc1234" -- manager_verify example/demo "$TA" 1 16 "$R16"
BOOK16=$(manager_book example/demo "$TA" 1 16 2>&1); rc=$?
eq book-16 "0 1" "$rc $(printf '%s' "$BOOK16" | grep -c 'BOOKED 16 fedcba9')"
# the gap as it shows today; the fix turns this check over together with the XFAILs
eq shared-pr-gap-today "1" "$(printf '%s' "$BOOK16" | grep -c 'STATE item.merged: PR #16 is no item of the plan')"
eq shared-pr-book-merges-3.1 "merged" "$(H item "$TA/plan.json" 3.1)"
worker_set "$TA" K3 status=MERGED >/dev/null
t chunk-done-3 0 "LINE CHUNK_DONE" -- manager_line "$TA" 1 CHUNK_DONE t1/L1/K3
eq on-chunk-done "1" "$(H events "$TA/events.jsonl" event=chunk.done chunk=K3 key=chunk-done:t1/L1/K3)"
eq shared-pr-chunk-done-merges-3 "merged" "$(H item "$TA/plan.json" 3)"
t on-set-5 0 "SET 5 working" -- LP plan set --repo example/demo 5 working
marks() { tr -d '\r' < "$1" | grep -E '^ *- \[' | grep -v 'Renderer\|Release notes'; }   # the marks of the other lines
eq shared-pr-mark-3 "- [x] 3. Renderer (#16) - waiting to merge" "$(tr -d '\r' < "$CL" | grep '3\. Renderer')"
eq on-mark-5 "- [~] 5. Release notes" "$(tr -d '\r' < "$CL" | grep '5\. Release notes')"
eq on-marks-others "$(marks "$CASE_DIR/plan-before")" "$(marks "$CL")"
eq on-text-bytes "$TEXT0" "$(nomarks "$CL" | od -An -c)"
t on-crlf 0 "" -- crlf "$CL"
t on-chunk-plan-untouched 0 "" -- cmp "$FIX/lipok/projects/example-demo/tasks/t1/chunks/K4/plan.md" "$TA/chunks/K4/plan.md"
LS replay "$TA/events.jsonl" > "$CASE_DIR/replay-a.json"
t on-replay 0 "" -- cmp "$CASE_DIR/replay-a.json" "$TA/plan.json"

# --- the 1.1.0 commands on the migrated copy B: each works, none writes the log -----------------
V() { LIPOK_HOME="$B/lipok" python -I "$V110" "$@"; }
LOG0="$(cksum < "$EB") $(cksum < "$TB/plan.json")"
t v-task-active 0 "example-demo/tasks/t1" -- V task-active --repo example/demo
t v-get 0 "t1/L2/K4/json#2" -- V get "$TB/chunks/K4/lane-state.md" key
t v-show 0 "pr-status: READY" -- V show "$TB/lanes/1/state.md"
t v-bump 0 "KEY t1/L2/K4/json#3" -- V bump "$TB/chunks/K4/lane-state.md"
t v-set 0 "SET status=REVIEWED" -- V set "$TB/chunks/K4/lane-state.md" status=REVIEWED --expect status=WORKING
t v-line 0 "LINE READY" -- V line "$TB/lanes/2/state.md" READY t1/L2/K4/json#3
t v-line-late 4 "LATE READY t1/L2/K4/json#2" -- V line "$TB/lanes/2/state.md" READY t1/L2/K4/json#2
sed -i "s#^GATE: none#GATE: $GATE#" "$TB/chunks/K3/reports/layout.md"
t v-verify 0 "VERIFY OK 16 abc1234" -- env FAKE_GH_CASE=good LIPOK_HOME="$B/lipok" python -I "$V110" verify-pr 16 --repo example/demo --report "$TB/chunks/K3/reports/layout.md" --lane "$TB/lanes/1/state.md"
t v-book 0 "BOOKED 16 fedcba9" -- env FAKE_GH_CASE=merged LIPOK_HOME="$B/lipok" python -I "$V110" book "$TB/lanes/1/state.md" 16 --repo example/demo
t v-book-again 0 "ALREADY BOOKED 16" -- V book "$TB/lanes/1/state.md" 16 --repo example/demo
t v-chunk-done 0 "LINE CHUNK_DONE" -- V line "$TB/lanes/1/state.md" CHUNK_DONE t1/L1/K3
V set "$TB/lanes/1/state.md" chunk-status=DONE >/dev/null
t v-chunk 0 "CHUNK-KEY t1/L1/K5" -- V chunk "$TB/lanes/1/state.md" --chunk K5
t v-item 0 "KEY t1/L1/K5/notes#1" -- V item "$TB/chunks/K5/lane-state.md" --chunk K5 --slug notes --item "notes - 5. Release notes"
t v-stall 0 "STALL OK" -- V stall-check "$TB/lanes/2/state.md" --repo example/demo
t v-task-set 0 "SET manager" -- V task-set --repo example/demo manager=local_mgr2
t v-task-close 0 "CLOSED t1" -- V task-close --repo example/demo
eq v-log-unwritten "$LOG0" "$(cksum < "$EB") $(cksum < "$TB/plan.json")"
t v-current-reads 0 "PLAN t1 all items=13 merged=7 ready=2 " -- LB plan show --repo example/demo --task t1   # closed by 1.1.0, still read
# ... and on copy A, whose lane states the current scripts rewrote (bump, book, CHUNK_DONE)
VA() { python -I "$V110" "$@"; }
LOGA="$(cksum < "$TA/events.jsonl") $(cksum < "$TA/plan.json")"
t va-get 0 "t1/L2/K4/json#4" -- VA get "$TA/chunks/K4/lane-state.md" key
t va-show 0 "booked: 11,12,16" -- VA show "$TA/lanes/1/state.md"
# the two bumps above made attempt 4: 1.1.0 says what the current stall-check says
t va-stall 0 "STALL LOOP t1/L2/K4/json#4 attempt=4" -- VA stall-check "$TA/lanes/2/state.md" --repo example/demo
eq va-log-unwritten "$LOGA" "$(cksum < "$TA/events.jsonl") $(cksum < "$TA/plan.json")"
eq va-stall-same "$(VA stall-check "$TA/lanes/2/state.md" --repo example/demo)" "$(LP stall-check "$TA/lanes/2/state.md" --repo example/demo)"
t no-real-gh 1 "" -- test -s "$CASE_DIR/gh-called"
done_case
