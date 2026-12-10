#!/usr/bin/env bash
# `plan add` mid-run: two lanes hold items (lane 1 on 1. Parser at its second attempt, lane 2 on
# 3.1 Latin) when the Manager adds an item under 3. Checked: it gets the next free id there (3.3)
# and the version is raised by one; no other item's id, title, status or parent changes; neither
# lane's state, nor any session file, is written; the same add again adds nothing; `plan next`
# offers it; once lane 1 is free the Manager hands it out in a chunk brief and the worker starts
# it with `item` - lane 2 untouched all along - and the ## Progress checklist shows it with its
# mark, the other lines' text as it was.
# Known gap: `plan add` does not write the item's line into the checklist yet, so
# checklist-added is expected to fail until it does; then take it out of XFAIL_CHECKS.
XFAIL_CHECKS="checklist-added"
. "$(dirname "$0")/../lib.sh"
mkdir -p "$CASE_DIR/plans"
CL="$CASE_DIR/plans/PLAN.md"
printf '# Fonts\n## Progress\n- [ ] 1. Parser\n- [ ] 2. Renderer\n- [ ] 3. Fonts\n  - [ ] 3.1 Latin\n  - [ ] 3.2 Cyrillic\n' > "$CL"
project o/r
t task-new 0 "TASK t1" -- manager_task_new o/r Fonts "$CL" 2
TD=$(task_dir o/r t1)
manager_session o/r m1 >/dev/null
manager_deploy "$TD" 1 w1 >/dev/null; manager_deploy "$TD" 2 w2 >/dev/null
t chunk-1 0 "SET chunk-status=WORKING" -- manager_chunk "$TD" 1 K1 "1. Parser"
t chunk-2 0 "SET chunk-status=WORKING" -- manager_chunk "$TD" 2 K2 "3.1 Latin"
t item-1 0 "KEY t1/L1/K1/parser#1" -- worker_item "$TD" K1 parser "parser — 1. Parser"
t item-2 0 "KEY t1/L2/K2/latin#1" -- worker_item "$TD" K2 latin "latin — 3.1 Latin"
t bump-1 0 "KEY t1/L1/K1/parser#2" -- executor_attempt "$TD" K1
manager_line "$TD" 1 PLAN t1/L1/K1 >/dev/null; manager_line "$TD" 2 PLAN t1/L2/K2 >/dev/null

# --- the add, while both lanes hold items -------------------------------------------------------
ITEMS0=$(H items "$TD/plan.json")
V0=$(H json "$TD/task.json" plan_version)
LANES0="$(H fp "$TD/lanes") $(H fp "$TD/chunks/K1") $(H fp "$TD/chunks/K2")"
SESS0=$(H fp "$LIPOK_HOME/sessions")
TEXT0=$(sed 's/\[.\]/[]/' "$CL")
t add 0 "ADDED 3.3 version=$((V0+1))" -- LP plan add --repo o/r --parent 3 "Emoji"
eq add-version "$((V0+1))" "$(H json "$TD/task.json" plan_version)"
eq add-others-unchanged "$ITEMS0" "$(H items "$TD/plan.json" | grep -v '^3\.3 ')"
eq add-new-item "3.3 pending 3 Emoji" "$(H items "$TD/plan.json" | grep '^3\.3 ')"
eq add-lanes-unwritten "$LANES0" "$(H fp "$TD/lanes") $(H fp "$TD/chunks/K1") $(H fp "$TD/chunks/K2")"
eq add-sessions-unwritten "$SESS0" "$(H fp "$LIPOK_HOME/sessions")"
t add-again 0 "ALREADY ADDED 3.3" -- LP plan add --repo o/r --parent 3 "Emoji"
eq add-again-once "1" "$(H events "$TD/events.jsonl" event=item.added title=Emoji)"
eq add-again-version "$((V0+1))" "$(H json "$TD/task.json" plan_version)"
eq lane-1-attempt "t1/L1/K1/parser#2 WORKING" "$(LP get "$TD/chunks/K1/lane-state.md" key | tr -d '\r') $(LP get "$TD/chunks/K1/lane-state.md" status | tr -d '\r')"
t next 0 "NEXT t1 3: 2 3.2 3.3" -- LP plan next --repo o/r

# --- lane 1 finishes its item and its chunk; lane 2 is not touched -----------------------------
LANE2=$(H fp "$TD/chunks/K2")
R1=$(executor_report "$TD" K1)
worker_set "$TD" K1 status=REVIEWED >/dev/null
t verify-1 0 "VERIFY OK 7 abc1234" -- manager_verify o/r "$TD" 1 7 "$R1"
t book-1 0 "BOOKED 7 fedcba9" -- manager_book o/r "$TD" 1 7
worker_set "$TD" K1 status=MERGED >/dev/null
t chunk-done-1 0 "LINE CHUNK_DONE" -- manager_line "$TD" 1 CHUNK_DONE t1/L1/K1
LP set "$TD/lanes/1/state.md" chunk-status=DONE >/dev/null

# --- the added item is handed out on lane 1 and started ----------------------------------------
t next-after 0 "NEXT t1 3: 2 3.2 3.3" -- LP plan next --repo o/r
t chunk-3 0 "SET chunk-status=WORKING" -- manager_chunk "$TD" 1 K3 "3.3 Emoji"
t item-3 0 "KEY t1/L1/K3/emoji#1" -- worker_item "$TD" K3 emoji "emoji — 3.3 Emoji"
eq handed-out "1" "$(H events "$TD/events.jsonl" event=item.handed_out id=3.3 chunk=K3 lane=1)"
t show-3.3 0 "3.3 handed_out Emoji (K3 L1)" -- LP plan show --repo o/r --item 3.3
t next-without 0 "NEXT t1 2: 2 3.2" -- LP plan next --repo o/r
eq lane-2-untouched "$LANE2" "$(H fp "$TD/chunks/K2")"
eq lane-2-item "t1/L2/K2/latin#1 WORKING" "$(LP get "$TD/chunks/K2/lane-state.md" key | tr -d '\r') $(LP get "$TD/chunks/K2/lane-state.md" status | tr -d '\r')"
eq ids-kept "1 merged|1.1 merged|2 pending|3 pending|3.1 handed_out|3.1.1 working|3.2 pending|3.3 handed_out|3.3.1 working" \
  "$(H items "$TD/plan.json" | cut -d' ' -f1,2 | paste -sd '|')"
LS replay "$TD/events.jsonl" > "$CASE_DIR/replay.json"
t replay 0 "" -- cmp "$CASE_DIR/replay.json" "$TD/plan.json"

# --- the checklist: the old lines keep their text, the added item has its line and mark ---------
t render 0 "MARKS t1 PLAN.md" -- LP plan render --repo o/r
eq checklist-text "$TEXT0" "$(sed 's/\[.\]/[]/' "$CL" | grep -v '3\.3 Emoji')"
eq checklist-old-marks "- [x] 1. Parser|- [ ] 2. Renderer|- [ ] 3. Fonts|  - [~] 3.1 Latin|  - [ ] 3.2 Cyrillic" \
  "$(grep -E '^ *- \[' "$CL" | grep -v '3\.3 Emoji' | paste -sd '|')"
eq checklist-added "  - [~] 3.3 Emoji" "$(grep '3\.3 Emoji' "$CL")"
t no-real-gh 1 "" -- test -s "$CASE_DIR/gh-called"
done_case
