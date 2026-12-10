#!/usr/bin/env bash
# Two repositories at once: two tasks, both t1, in o/alpha and o/beta under one LIPOK_HOME, each
# with a Manager, a worker and an executor, run through an item from hand-out to CHUNK_DONE. The
# two tasks share item keys (t1/L1/K1/parser#1 in both), so anything keyed by task or key alone
# would mix them. Checked: a command for one repository never writes the other's project folder
# (a fingerprint of every file before and after); events, plan.json, lane states and replays
# stay per task; the same lock key from two repositories is two holders; each task's watcher is
# its own record and `stop` ends only that task's; `hub sessions` / `hub status` list both.
. "$(dirname "$0")/../lib.sh"
mkdir -p "$CASE_DIR/plans/alpha" "$CASE_DIR/plans/beta"
printf '# Alpha\n## Progress\n- [ ] 1. Parser\n- [ ] 2. Renderer\n' > "$CASE_DIR/plans/alpha/PLAN.md"
printf '# Beta\n## Progress\n- [ ] 1. Parser\n- [ ] 2. Exporter\n- [ ] 3. Docs\n' > "$CASE_DIR/plans/beta/PLAN.md"
project o/alpha; project o/beta
PA="$LIPOK_HOME/projects/o-alpha"; PB="$LIPOK_HOME/projects/o-beta"

# --- both tasks are created, each the active task of its repository -----------------------------
t a-task-new 0 "TASK t1" -- manager_task_new o/alpha Alpha "$CASE_DIR/plans/alpha/PLAN.md" 1
TA=$(task_dir o/alpha t1)
B0=$(H fp "$LIPOK_HOME/projects/o-alpha")
t b-task-new 0 "TASK t1" -- manager_task_new o/beta Beta "$CASE_DIR/plans/beta/PLAN.md" 1
TB=$(task_dir o/beta t1)
eq b-new-leaves-alpha "$B0" "$(H fp "$PA")"
t a-active 0 "o-alpha/tasks/t1" -- LP task-active --repo o/alpha
t b-active 0 "o-beta/tasks/t1" -- LP task-active --repo o/beta
t a-plan 0 "PLAN t1 all items=2 " -- LP plan show --repo o/alpha
t b-plan 0 "PLAN t1 all items=3 " -- LP plan show --repo o/beta

# --- o/alpha runs its item to CHUNK_DONE while o/beta's folder is not written ------------------
manager_session o/beta m-beta >/dev/null
manager_deploy "$TB" 1 w-beta >/dev/null
FB=$(H fp "$PB")
t a-manager 0 "SET manager" -- manager_session o/alpha m-alpha
t a-deploy 0 "SET worker=w-alpha" -- manager_deploy "$TA" 1 w-alpha
t a-chunk 0 "SET chunk-status=WORKING" -- manager_chunk "$TA" 1 K1 "1. Parser"
t a-item 0 "KEY t1/L1/K1/parser#1" -- worker_item "$TA" K1 parser "parser — 1. Parser"
t a-bump 0 "KEY t1/L1/K1/parser#2" -- executor_attempt "$TA" K1
RA=$(executor_report "$TA" K1)
t a-line-plan 0 "LINE PLAN" -- manager_line "$TA" 1 PLAN t1/L1/K1
worker_set "$TA" K1 status=REVIEWED >/dev/null
t a-verify 0 "VERIFY OK 7 abc1234" -- manager_verify o/alpha "$TA" 1 7 "$RA"
t a-book 0 "BOOKED 7 fedcba9" -- manager_book o/alpha "$TA" 1 7
worker_set "$TA" K1 status=MERGED >/dev/null
t a-chunk-done 0 "LINE CHUNK_DONE" -- manager_line "$TA" 1 CHUNK_DONE t1/L1/K1
LP set "$TA/lanes/1/state.md" chunk-status=DONE >/dev/null
eq a-run-leaves-beta "$FB" "$(H fp "$PB")"

# --- then o/beta runs the same keys while o/alpha's folder is not written ----------------------
FA=$(H fp "$PA")
t b-chunk 0 "SET chunk-status=WORKING" -- manager_chunk "$TB" 1 K1 "1. Parser" "2. Exporter"
t b-item 0 "KEY t1/L1/K1/parser#1" -- worker_item "$TB" K1 parser "parser — 1. Parser"
RB=$(executor_report "$TB" K1)
worker_set "$TB" K1 status=REVIEWED >/dev/null
t b-verify 0 "VERIFY OK 8 abc1234" -- manager_verify o/beta "$TB" 1 8 "$RB"
t b-book 0 "BOOKED 8 fedcba9" -- manager_book o/beta "$TB" 1 8
worker_set "$TB" K1 status=MERGED >/dev/null
t b-chunk-done 0 "LINE CHUNK_DONE" -- manager_line "$TB" 1 CHUNK_DONE t1/L1/K1
LP set "$TB/lanes/1/state.md" chunk-status=DONE >/dev/null
eq b-run-leaves-alpha "$FA" "$(H fp "$PA")"

# --- each task's log and plan hold its own work only --------------------------------------------
eq a-plan-items "1 merged - Parser|1.1 merged 1 parser — 1. Parser|2 pending - Renderer" "$(H items "$TA/plan.json" | paste -sd '|')"
eq b-plan-items "1 merged - Parser|1.1 merged 1 parser — 1. Parser|2 handed_out - Exporter|3 pending - Docs" "$(H items "$TB/plan.json" | paste -sd '|')"
eq a-prs "7 None" "$(H field "$TA/events.jsonl" pr)"
eq b-prs "8 None" "$(H field "$TB/events.jsonl" pr)"
eq a-attempts "1" "$(H events "$TA/events.jsonl" event=item.started attempt=2)"
eq b-attempts "0" "$(H events "$TB/events.jsonl" event=item.started attempt=2)"
eq a-titles "0" "$(H events "$TA/events.jsonl" title=Exporter)"
eq b-titles "0" "$(H events "$TB/events.jsonl" title=Renderer)"
eq a-merged-pr "1" "$(H events "$TA/events.jsonl" event=pr.merged pr=7)"
eq b-merged-pr "1" "$(H events "$TB/events.jsonl" event=pr.merged pr=8)"
# a replay of each log gives that task's plan.json byte for byte
LS replay "$TA/events.jsonl" > "$CASE_DIR/replay-a.json"; LS replay "$TB/events.jsonl" > "$CASE_DIR/replay-b.json"
t a-replay 0 "" -- cmp "$CASE_DIR/replay-a.json" "$TA/plan.json"
t b-replay 0 "" -- cmp "$CASE_DIR/replay-b.json" "$TB/plan.json"
# the lane states name their own repository and PR
eq a-lane "o/alpha 7" "$(LP get "$TA/lanes/1/state.md" repo | tr -d '\r') $(LP get "$TA/lanes/1/state.md" booked | tr -d '\r')"
eq b-lane "o/beta 8" "$(LP get "$TB/lanes/1/state.md" repo | tr -d '\r') $(LP get "$TB/lanes/1/state.md" booked | tr -d '\r')"
# each checklist carries its own marks only
eq a-marks "- [x] 1. Parser|- [ ] 2. Renderer" "$(grep '^- \[' "$CASE_DIR/plans/alpha/PLAN.md" | paste -sd '|')"
eq b-marks "- [x] 1. Parser|- [~] 2. Exporter|- [ ] 3. Docs" "$(grep '^- \[' "$CASE_DIR/plans/beta/PLAN.md" | paste -sd '|')"

# --- locks: one key in two repositories is two holders ------------------------------------------
t lock-a 0 "" -- LP lock acquire db --holder t1/L1/K1/parser#1 --repo o/alpha
t lock-held-here 0 "" -- test -d "$LIPOK_HOME/locks/db"   # lock-free below is about this folder
t lock-b-refused 4 "" -- LP lock acquire db --holder t1/L1/K1/parser#1 --repo o/beta
t lock-b-release-refused 4 "" -- LP lock release db --holder t1/L1/K1/parser#1 --repo o/beta
t lock-show-a 0 "o/alpha:t1/L1/K1/parser#1" -- LP lock show db
t lock-a-again 0 "" -- LP lock acquire db --holder t1/L1/K1/parser#2 --repo o/alpha
t lock-run-b-waits 4 "TIMEOUT" -- LP lock run db --holder t1/L1/K1/parser#1 --repo o/beta --wait-min 0.02 --poll-s 0.2 -- python -I -c "print('ran')"
t lock-release-a 0 "" -- LP lock release db --holder t1/L1/K1/parser#1 --repo o/alpha
t lock-run-b 0 "ran" -- LP lock run db --holder t1/L1/K1/parser#1 --repo o/beta -- python -I -c "print('ran')"
eq lock-free "" "$(ls "$LIPOK_HOME/locks/db" 2>/dev/null)"

# --- watchers: one per task, each its own record; stop ends only the named task's ---------------
manager_arm o/alpha t1 m-alpha "$CASE_DIR/watch-a.out"
manager_arm o/beta t1 m-beta "$CASE_DIR/watch-b.out"
twolive() { LW list | tr -d '\r' | tail -n 1 | grep -q 'WATCHERS 2 live=2'; }
t watch-two-live 0 "" -- wait_for 30 twolive
t watch-list-a 0 "project=o/alpha task=t1 session=m-alpha" -- LW list
t watch-list-b 0 "project=o/beta task=t1 session=m-beta" -- LW list
t watch-arm-again-a 0 "session=m-alpha" -- LW arm --repo o/alpha --task t1 --session m-other --once
t watch-stop-a 0 "STOPPED 1 reclaimed=0" -- LW stop --repo o/alpha --task t1 --grace 5
t watch-left-b 0 "WATCHERS 1 live=1" -- LW list
t watch-left-b-is-b 0 "project=o/beta" -- LW list
t watch-a-ended 0 "WATCH END stopped" -- sh -c 'wait_a() { i=0; while [ $i -lt 50 ]; do grep -q "WATCH END" "$0" && break; sleep 0.2; i=$((i+1)); done; cat "$0"; }; wait_a' "$CASE_DIR/watch-a.out"
t watch-stop-b 0 "STOPPED 1 reclaimed=0" -- LW stop --repo o/beta --task t1 --grace 5
t watch-none 0 "WATCHERS 0 live=0" -- LW list
# each task's log holds its own session records only (the watcher writes none there)
eq a-log-sessions "0" "$(H events "$TA/events.jsonl" session=m-beta)"
eq b-log-sessions "0" "$(H events "$TB/events.jsonl" session=m-alpha)"

# --- one hub: its sessions and status show both repositories ------------------------------------
t hub-sessions 0 "SESSIONS shown=4 active=4" -- LP hub sessions
t hub-sessions-a 0 "m-alpha manager o/alpha task t1" -- LP hub sessions
t hub-sessions-b 0 "m-beta manager o/beta task t1" -- LP hub sessions
t hub-sessions-wa 0 "w-alpha worker o/alpha task t1 lane 1" -- LP hub sessions
t hub-sessions-wb 0 "w-beta worker o/beta task t1 lane 1" -- LP hub sessions
t hub-status 0 "sessions: active=4 stale=0 ended=0" -- LP hub status
t hub-status-last 0 "STATUS running=0 reservations=0 queued=0" -- last LP hub status

# --- closing one task leaves the other open -----------------------------------------------------
t a-close 0 "CLOSED t1" -- LP task-close --repo o/alpha
t b-still-active 0 "o-beta/tasks/t1" -- LP task-active --repo o/beta
eq b-not-closed "0" "$(H events "$TB/events.jsonl" event=task.closed)"
t no-real-gh 1 "" -- test -s "$CASE_DIR/gh-called"
done_case
