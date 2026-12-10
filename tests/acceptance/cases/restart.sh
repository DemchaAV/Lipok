#!/usr/bin/env bash
# Resume after a restart: every stand-in process is killed by its own pid - the Manager, the
# worker and, in the second restart, the watcher itself - and the task comes back with new
# session ids, through the watcher's own re-arm. Checked: a notification the dead Manager never
# acknowledged is printed again by `arm --resume`, the same seq and the same line, as often as it
# is asked for, and logged once; `--resume --ack` acknowledges it once and it does not come back;
# a second `arm` starts no second watcher; a watcher killed hard leaves a dead record that the
# next `arm` reclaims; a change made while no watcher ran reaches the next Manager session, once.
. "$(dirname "$0")/../lib.sh"
mkdir -p "$CASE_DIR/plans"
printf '# Parser\n## Progress\n- [ ] 1. Parser\n- [ ] 2. Renderer\n' > "$CASE_DIR/plans/PLAN.md"
project o/r
export LIPOK_WATCH_COALESCE_S=0 LIPOK_WATCH_UNSEEN_S=0   # notified on the poll that finds it
t task-new 0 "TASK t1" -- manager_task_new o/r Parser "$CASE_DIR/plans/PLAN.md" 1
TD=$(task_dir o/r t1)
# a case that stops early leaves no watcher behind: each is stopped by its record's identity
trap 'end_bg; LW stop --repo o/r --task t1 --grace 2 >/dev/null 2>&1' EXIT
LANE="$TD/lanes/1/state.md"; LSF="$TD/chunks/K1/lane-state.md"
manager_session o/r m1 >/dev/null
manager_deploy "$TD" 1 w1 >/dev/null
t chunk 0 "SET chunk-status=WORKING" -- manager_chunk "$TD" 1 K1 "1. Parser"

batches() { grep -c '^WATCH [0-9]' "$1"; }
# stand_in_manager <session> <mark> <watch out> [arm options...]: arms the task's watcher (its
# own child, as run_in_background does), then waits to be killed
stand_in_manager() {
  local s="$1" mark="$2" out="$3"; shift 3
  python -I "$SCRIPTS/lipok_watch.py" arm --repo o/r --task t1 --session "$s" --every 0.2 \
    --record-every 1 --hours 1 "$@" > "$out" 2>&1 &
  park "$mark"
}

# --- before the restart: the Manager m1 and the worker w1 run; the item loops -------------------
bg "$CASE_DIR/manager-m1.out" -- stand_in_manager m1 m1-armed "$CASE_DIR/watch-1.out"; MGR=$BGPID
t m1-armed 0 "" -- wait_for 30 marked m1-armed
t watcher-1-live 0 "" -- wait_for 30 onelive
W=$(wpid m1)
stand_in_worker() { worker_item "$TD" K1 parser "parser — 1. Parser" > /dev/null; park "$1"; }
bg "$CASE_DIR/worker-w1.out" -- stand_in_worker w1-working; WRK=$BGPID
t w1-working 0 "" -- wait_for 30 marked w1-working
for a in 2 3 4; do executor_attempt "$TD" K1 > /dev/null; done
notified() { [ "$(batches "$CASE_DIR/watch-1.out")" -ge 1 ]; }
t loop-notified 0 "" -- wait_for 30 notified
FIRST=$(grep '^WATCH ' "$CASE_DIR/watch-1.out" | tr -d '\r')
eq loop-line "WATCH 0 lane1:STALL-LOOP t1/L1/K1/parser#4" "$(echo "$FIRST" | cut -d' ' -f1-4)"
t watcher-1-ended 0 "" -- wait_for 30 H gone "$W"

# --- restart 1: everything is killed before the Manager read the batch -------------------------
killed m1-killed "$MGR"; killed w1-killed "$WRK"
t nothing-runs 0 "WATCHERS 0 live=0 dead=0" -- LW list
# the Manager comes back as m1 (its session resumed): the batch it never acknowledged is printed
# again, the same seq and line, each time it re-arms without acknowledging, and logged once
eq resume-same-line "$FIRST" "$(last LW arm --repo o/r --task t1 --session m1 --resume --once)"
eq resume-same-again "$FIRST" "$(last LW arm --repo o/r --task t1 --session m1 --resume --once)"
eq notified-once "1" "$(H events "$TD/events.jsonl" event=watch.notified seq=0)"
eq resume-no-watcher-left "WATCHERS 0 live=0 dead=0" "$(watchers)"
# it acts on the batch (the loop: go on) and a new worker session takes the lane
LP set "$LANE" "loop-ack=t1/L1/K1/parser#4" >/dev/null
manager_deploy "$TD" 1 w2 >/dev/null
bg "$CASE_DIR/manager-m1b.out" -- stand_in_manager m1 m1b-armed "$CASE_DIR/watch-2.out" --resume --ack 0; MGR=$BGPID
t m1b-armed 0 "" -- wait_for 30 marked m1b-armed
t watcher-2-live 0 "" -- wait_for 30 onelive
W=$(wpid m1)
t watcher-2-polls 0 "" -- wait_for 30 polled "$W" 3
eq acked-once "1" "$(H events "$TD/events.jsonl" event=watch.acked seq=0)"
eq ack-not-renotified "0" "$(batches "$CASE_DIR/watch-2.out")"
t ack-again-running 0 "WATCH RUNNING" -- LW arm --repo o/r --task t1 --session m1 --resume --ack 0 --once
eq ack-again-once "1" "$(H events "$TD/events.jsonl" event=watch.acked seq=0)"
eq one-watcher "WATCHERS 1 live=1 dead=0" "$(watchers)"

# --- restart 2: the watcher too is killed; the worker raises a decision while none runs --------
stand_in_worker2() { worker_set "$TD" K1 status=DECISION > /dev/null; park "$1"; }
t kill-watcher 0 "KILLED" -- H kill "$W"
t watcher-dead 0 "WATCHERS 1 live=0 dead=1" -- LW list
bg "$CASE_DIR/worker-w2.out" -- stand_in_worker2 w2-decision; WRK=$BGPID
t w2-decision 0 "" -- wait_for 30 marked w2-decision
killed m1b-killed "$MGR"; killed w2-killed "$WRK"
eq no-batch-unseen "0" "$(batches "$CASE_DIR/watch-2.out")"
# m1 is lost: a new Manager session m2 takes the task over. Its arm reclaims the dead record and
# finds the decision nobody was told of: it reaches m2, once, and comes again until m2 acks it
manager_session o/r m2 >/dev/null
L2=$(LW arm --repo o/r --task t1 --session m2 --once 2>"$CASE_DIR/arm-m2.err" | tr -d '\r' | tail -n 1)
eq m2-gets-decision "WATCH 0 lane1:UNSEEN-DECISION t1/L1/K1/parser#4" "$(echo "$L2" | cut -d' ' -f1-4)"
t m2-reclaimed 0 "WATCH reclaimed" -- cat "$CASE_DIR/arm-m2.err"
eq m2-no-record-left "WATCHERS 0 live=0 dead=0" "$(watchers)"
eq m2-same-again "$L2" "$(last LW arm --repo o/r --task t1 --session m2 --resume --once)"
eq m2-notified-once "1" "$(H events "$TD/events.jsonl" event=watch.notified seq=0 watcher=t1.m2)"
# m2 stamps the line, answers, and re-arms with the ack: nothing more is notified
manager_line "$TD" 1 DECISION t1/L1/K1/parser#4 >/dev/null
bg "$CASE_DIR/watch-3.out" -- python -I "$SCRIPTS/lipok_watch.py" arm --repo o/r --task t1 --session m2 \
  --resume --ack 0 --every 0.2 --record-every 1 --hours 1
t watcher-3-live 0 "" -- wait_for 30 onelive
W=$(wpid m2)
t watcher-3-polls 0 "" -- wait_for 30 polled "$W" 3
eq m2-acked-once "1" "$(H events "$TD/events.jsonl" event=watch.acked seq=0 watcher=t1.m2)"
eq m2-not-renotified "0" "$(batches "$CASE_DIR/watch-3.out")"
t stop 0 "STOPPED 1 reclaimed=0" -- LW stop --repo o/r --task t1 --grace 5
t no-watchers 0 "WATCHERS 0 live=0 dead=0" -- LW list
eq lane-state "t1/L1/K1/parser#4 4 DECISION" "$(for k in key attempt status; do LP get "$LSF" $k | tr -d '\r'; done | paste -sd ' ')"
LS replay "$TD/events.jsonl" > "$CASE_DIR/replay.json"
t replay 0 "" -- cmp "$CASE_DIR/replay.json" "$TD/plan.json"
t no-real-gh 1 "" -- test -s "$CASE_DIR/gh-called"
done_case
