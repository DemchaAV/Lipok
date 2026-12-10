#!/usr/bin/env bash
# Kill and recover: the stand-in Manager, worker and executor are killed for real, by their own
# pid, in the middle of an item, and the task is brought back only through the protocol's own
# commands. The kill points: the Manager with its watcher armed (the watcher outlives it, and the
# next Manager session takes it over with `arm --adopt`); the worker between `item` and its next
# `set` (recovered by `bump`); the executor inside a held `lock run` (the lock outlives its lock
# run while the command still runs, and is reclaimed by the next taker once both are dead); the
# executor between `bump` and `set` (the attempts now loop: `stall-check` and the watcher say so).
# After each recovery the task log replays to its plan.json byte for byte, the lane-state holds
# the key and attempt the protocol gives, and no lock, queue ticket or watcher is left over or
# doubled.
. "$(dirname "$0")/../lib.sh"
mkdir -p "$CASE_DIR/plans"
printf '# Parser\n## Progress\n- [ ] 1. Parser\n- [ ] 2. Renderer\n' > "$CASE_DIR/plans/PLAN.md"
project o/r
export LIPOK_WATCH_COALESCE_S=0   # a batch goes out on the poll that finds it
t task-new 0 "TASK t1" -- manager_task_new o/r Parser "$CASE_DIR/plans/PLAN.md" 1
TD=$(task_dir o/r t1)
# a case that stops early leaves no watcher behind: each is stopped by its record's identity
# (and the lock run's command, killed by the case itself in its turn)
trap 'end_bg; LW stop --repo o/r --task t1 --grace 2 >/dev/null 2>&1; [ -n "${CMDPID:-}" ] && H kill "$CMDPID" >/dev/null 2>&1' EXIT
LANE="$TD/lanes/1/state.md"; LSF="$TD/chunks/K1/lane-state.md"
manager_session o/r m1 >/dev/null
manager_deploy "$TD" 1 w1 >/dev/null
t chunk 0 "SET chunk-status=WORKING" -- manager_chunk "$TD" 1 K1 "1. Parser"

replays() { # replays <name>: the task log replays to plan.json byte for byte
  LS replay "$TD/events.jsonl" > "$CASE_DIR/replay-$1.json" && cmp "$CASE_DIR/replay-$1.json" "$TD/plan.json"
}
key_attempt() { echo "$(LP get "$LSF" key | tr -d '\r') $(LP get "$LSF" attempt | tr -d '\r')"; }

# --- the Manager dies with its watcher armed ----------------------------------------------------
stand_in_manager() { # arms the task's watcher (its own child), then waits to be killed
  python -I "$SCRIPTS/lipok_watch.py" arm --repo o/r --task t1 --session m1 --every 0.2 \
    --record-every 1 --hours 1 > "$CASE_DIR/watch-m1.out" 2>&1 &
  park manager-armed
}
bg "$CASE_DIR/manager-m1.out" -- stand_in_manager; MGR=$BGPID
t manager-armed 0 "" -- wait_for 30 marked manager-armed
t watcher-live 0 "" -- wait_for 30 onelive
W1=$(wpid m1)
killed manager-killed "$MGR"
# the watcher outlives its Manager: still the task's one watcher, still m1's
t watcher-outlives 0 "WATCHERS 1 live=1 dead=0" -- LW list
eq watcher-same-pid "$W1" "$(wpid m1)"

# --- the worker dies between `item` and its next `set` -----------------------------------------
stand_in_worker() {
  worker_item "$TD" K1 parser "parser — 1. Parser" > "$CASE_DIR/worker-item.out" 2>&1
  park worker-item
  worker_set "$TD" K1 "turn=$(date -u +%FT%TZ)"   # never reached
}
TURN0=$(LP get "$LSF" turn | tr -d '\r')
bg "$CASE_DIR/worker.out" -- stand_in_worker; WRK=$BGPID
t worker-at-item 0 "" -- wait_for 30 marked worker-item
killed worker-killed "$WRK"
t worker-item-out 0 "KEY t1/L1/K1/parser#1" -- cat "$CASE_DIR/worker-item.out"
eq worker-key "t1/L1/K1/parser#1 1" "$(key_attempt)"
eq worker-set-not-run "$TURN0" "$(LP get "$LSF" turn | tr -d '\r')"
eq worker-started-once "1" "$(H events "$TD/events.jsonl" event=item.started attempt=1)"
t worker-replay 0 "" -- replays worker
# recovery: a new worker session takes the lane; `item` again is refused and writes nothing - the
# item runs on - and the next executor is the item's next attempt (`bump`), then the `set`
manager_deploy "$TD" 1 w2 >/dev/null
FP=$(H fp "$TD")
t worker-item-again-refused 4 "REFUSED lane item t1/L1/K1/parser#1 is WORKING" -- worker_item "$TD" K1 parser "parser — 1. Parser"
eq worker-item-again-unwritten "$FP" "$(H fp "$TD")"
t worker-bump 0 "KEY t1/L1/K1/parser#2" -- executor_attempt "$TD" K1
t worker-set 0 "SET" -- worker_set "$TD" K1 "turn=$(date -u +%FT%TZ)"
eq worker-recovered "t1/L1/K1/parser#2 2" "$(key_attempt)"
t worker-stall 0 "STALL OK" -- LP stall-check "$LANE" --repo o/r
t worker-recovered-replay 0 "" -- replays worker-recovered

# --- the executor dies inside a held `lock run` ------------------------------------------------
# the command it runs holds the lock until it is killed; LIPOK_LOCKRUN_PIDFILE names the lock
# run's own pid once it holds the lock, meta.json the command's
LOCKD="$LIPOK_HOME/locks/db"
bg "$CASE_DIR/exec-lock.out" -- env LIPOK_LOCKRUN_PIDFILE="$CASE_DIR/lockrun.pid" \
  python -I "$SCRIPTS/lipok.py" lock run db --holder t1/L1/K1/parser#2 --repo o/r -- \
  python -I -c "import sys,time; open(sys.argv[1],'w').close(); time.sleep(60)" "$M/exec-in-lock"
t exec-in-lock 0 "" -- wait_for 30 marked exec-in-lock
RUNPID=$(tr -d '\r\n ' < "$CASE_DIR/lockrun.pid")
# the lock run writes the command's pid after it starts it: wait for meta.json to name it
hascmd() { [ "$(H json "$LOCKD/meta.json" child_pid)" != null ]; }
t command-recorded 0 "" -- wait_for 30 hascmd
CMDPID=$(H json "$LOCKD/meta.json" child_pid)
t lock-held 0 "o/r:t1/L1/K1/parser#2" -- LP lock show db
t lock-alive 0 " alive" -- LP lock show db
t kill-lock-run 0 "KILLED" -- H kill "$RUNPID"
# its command still runs inside the resource: the lock is not stale and nobody takes it
stale() { LP lock show db | tr -d '\r' | grep -q '^STALE'; }
t lock-not-stale 1 "" -- stale
t lock-kept-while-command-runs 4 "TIMEOUT" -- LP lock run db --holder t1/L1/K1/other#1 --repo o/r --wait-min 0.02 --poll-s 0.2 -- python -I -c "print('ran')"
eq lock-holder-kept "o/r:t1/L1/K1/parser#2" "$(tr -d '\r\n' < "$LOCKD/holder" | cut -d' ' -f1)"
# recovery: the worker starts the next attempt, whose executor waits for the lock in its queue
t exec-bump 0 "KEY t1/L1/K1/parser#3" -- executor_attempt "$TD" K1
bg "$CASE_DIR/exec-next.out" -- python -I "$SCRIPTS/lipok.py" lock run db --holder t1/L1/K1/parser#3 \
  --repo o/r --poll-s 0.2 --wait-min 0.5 -- python -I -c "print('next ran')"
NEXT=$BGPID
waiting() { grep -q WAITING "$CASE_DIR/exec-next.out"; }
t exec-next-waits 0 "" -- wait_for 30 waiting
t kill-command 0 "KILLED" -- H kill "$CMDPID"
CMDPID=
ran() { grep -q "RELEASED db" "$CASE_DIR/exec-next.out"; }
t exec-next-ran 0 "" -- wait_for 30 ran
wait "$NEXT"; eq exec-next-exit 0 "$?"
t exec-next-output 0 "next ran" -- cat "$CASE_DIR/exec-next.out"
t exec-next-reclaimed 0 "STALE db: o/r:t1/L1/K1/parser#2" -- cat "$CASE_DIR/exec-next.out"
t exec-next-released 0 "RELEASED db" -- cat "$CASE_DIR/exec-next.out"
eq lock-free "" "$(ls -A "$LOCKD" 2>/dev/null)"
eq lock-queue-empty "" "$(ls -A "$LIPOK_HOME/locks/.queue/db" 2>/dev/null)"
eq lock-reclaimed-once "1" "$(grep -c 'db held by \[o/r:t1/L1/K1/parser#2 since [^]]*\] reclaimed' "$LIPOK_HOME/locks/broken.log")"
t lock-show-free 0 "db: free" -- LP lock show db
t exec-set 0 "SET" -- worker_set "$TD" K1 "turn=$(date -u +%FT%TZ)"
eq exec-recovered "t1/L1/K1/parser#3 3" "$(key_attempt)"
t exec-recovered-replay 0 "" -- replays exec-recovered

# --- the executor dies between `bump` and `set` -------------------------------------------------
stand_in_executor() {
  executor_attempt "$TD" K1 > "$CASE_DIR/exec-bump.out" 2>&1
  park exec-bump
  worker_set "$TD" K1 "turn=$(date -u +%FT%TZ)"   # never reached
}
bg "$CASE_DIR/exec.out" -- stand_in_executor; EXE=$BGPID
t exec-at-bump 0 "" -- wait_for 30 marked exec-bump
killed exec-killed "$EXE"
t exec-bump-out 0 "KEY t1/L1/K1/parser#4" -- cat "$CASE_DIR/exec-bump.out"
eq exec-key "t1/L1/K1/parser#4 4" "$(key_attempt)"
eq exec-attempts "1 1 1 1" "$(for a in 1 2 3 4; do H events "$TD/events.jsonl" event=item.started attempt=$a; done | paste -sd ' ')"
t exec-replay 0 "" -- replays exec
# four attempts on one item, above max_attempts (3): the stall rule calls it a loop, and the
# watcher m1 armed - its Manager dead since - says so once and ends
t loop-stall 0 "STALL LOOP t1/L1/K1/parser#4 attempt=4" -- LP stall-check "$LANE" --repo o/r
notified() { grep -q "^WATCH 0 " "$CASE_DIR/watch-m1.out"; }
t loop-notified 0 "" -- wait_for 30 notified
t loop-notified-line 0 "WATCH 0 lane1:STALL-LOOP t1/L1/K1/parser#4 report=" -- cat "$CASE_DIR/watch-m1.out"
t loop-watcher-ended 0 "" -- wait_for 30 H gone "$W1"

# --- the next Manager session takes the task over ---------------------------------------------
# m1's own watcher is gone now; arm one for m1 again (a re-arm after a restart), then the new
# session m2 finds it running, and takes it over with --adopt: one watcher, m2's
t m1-rearm-pending 0 "WATCH 0 lane1:STALL-LOOP t1/L1/K1/parser#4" -- LW arm --repo o/r --task t1 --session m1 --resume --once
eq m1-notified-once "1" "$(H events "$TD/events.jsonl" event=watch.notified seq=0)"
bg "$CASE_DIR/watch-m1b.out" -- python -I "$SCRIPTS/lipok_watch.py" arm --repo o/r --task t1 --session m1 \
  --resume --ack 0 --every 0.2 --record-every 1 --hours 1
t m1-rearmed 0 "" -- wait_for 30 onelive
W1B=$(wpid m1)
manager_session o/r m2 >/dev/null
t watcher-m1b-polls 0 "" -- wait_for 30 polled "$W1B" 3
A2=$(last LW arm --repo o/r --task t1 --session m2 --once)
eq m2-arm-names-m1 "WATCH RUNNING session=m1" "$(echo "$A2" | cut -d' ' -f1-2) $(echo "$A2" | cut -d' ' -f5)"
eq m2-arm-started-none "WATCHERS 1 live=1 dead=0" "$(watchers)"
LP set "$LANE" "loop-ack=t1/L1/K1/parser#4" >/dev/null   # m2 acts on the loop: go on
bg "$CASE_DIR/watch-m2.out" -- python -I "$SCRIPTS/lipok_watch.py" arm --repo o/r --task t1 --session m2 \
  --adopt --every 0.2 --record-every 1 --hours 1
m2live() { [ -n "$(wpid m2)" ] && onelive; }
t m2-adopted 0 "" -- wait_for 30 m2live
t m1b-gone 0 "" -- wait_for 30 H gone "$W1B"
t watcher-m2-polls 0 "" -- wait_for 30 polled "$(wpid m2)" 3
t m1b-ended 0 "WATCH END stopped" -- cat "$CASE_DIR/watch-m1b.out"
# the acknowledged loop is not notified again: not to m1 (its pair stands notified), nor to m2
# (loop-ack ended it before m2 armed)
eq m1b-no-batch "0" "$(grep -c '^WATCH [0-9]' "$CASE_DIR/watch-m1b.out")"
eq one-watcher "WATCHERS 1 live=1 dead=0" "$(watchers)"
t stall-acked 0 "STALL OK" -- LP stall-check "$LANE" --repo o/r

# --- the end: nothing left over ----------------------------------------------------------------
t stop 0 "STOPPED 1 reclaimed=0" -- LW stop --repo o/r --task t1 --grace 5
eq m2-no-batch "0" "$(grep -c '^WATCH [0-9]' "$CASE_DIR/watch-m2.out")"
eq notified-once "1" "$(H events "$TD/events.jsonl" event=watch.notified)"
eq acked-once "1" "$(H events "$TD/events.jsonl" event=watch.acked seq=0)"
t no-watchers 0 "WATCHERS 0 live=0 dead=0" -- LW list
eq no-locks "" "$(ls -A "$LIPOK_HOME/locks" | grep -v -e '^\.queue$' -e '^broken\.log$')"
eq final-key "t1/L1/K1/parser#4 4" "$(key_attempt)"
t final-replay 0 "" -- replays final
t no-real-gh 1 "" -- test -s "$CASE_DIR/gh-called"
done_case
