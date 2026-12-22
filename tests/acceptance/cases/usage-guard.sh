#!/usr/bin/env bash
# The usage guard, the whole flow, with the simulated provider (it spends nothing): two projects
# whose workers run on one account, and a worker of the second project on another account. The
# user's limits go in as numbers (`usage-guard set`) into one config.json; readings rise
# (NORMAL, WARNING, DRAINING at exact equality); from DRAINING `chunk`, `item` and `bump` exit 5
# with one `REFUSED usage-guard` line and write nothing, in both projects, while the other
# account's lane goes on; a raised limit applies at once; a reading at the limit suspends the
# account (PAUSED_USAGE, then WAITING_RESET once every session reported that it stopped); time
# alone ends nothing; a newer reading after the reset ends it, and one claim gives each session
# its one message, a lane paused by hand none (it is left out for good); launches go again.
# Then, each in a home of its own on a clock passed in: the delay after a reset, a suspension with
# no reading after its reset and one with auto_resume off (both stay until `usage-guard resume`),
# `disable` (keeps the limits; `set` after it does not turn the guard on), and a provider with no
# adapter ("not supported", never a number). Every step checks the exact answer, so a change of
# behaviour fails it.
#
# `chunk`, `item` and `bump` read the real clock, so the main flow publishes on it: the reset of
# its short window is 55 s after the first reading, and the reading that confirms the reset is
# published with `--now` one second after it (resume_delay_minutes 0), less than the 60 s that
# a gate may be ahead of the clock. Nothing waits for a clock.
. "$(dirname "$0")/../lib.sh"
iso() { python -I -c 'import datetime, sys
print(datetime.datetime.fromtimestamp(int(sys.argv[1]), datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$1"; }
# runs_on <session> <provider>: the session's registry record names the provider it runs on (an
# optional field that no Lipok command writes; docs/state/schema.md)
runs_on() { python -I -c 'import json, sys
p = sys.argv[1]; r = json.load(open(p, encoding="utf-8")); r["provider"] = sys.argv[2]
open(p, "w", encoding="utf-8").write(json.dumps(r))' "$LIPOK_HOME/sessions/$1.json" "$2"; }
# reading <measured> <session> <short %> <short reset> <long %> [<raw account>]: a message of the
# simulated provider; times as epoch seconds
reading() {
  local acc=""; [ -n "${6:-}" ] && acc=",\"account\":\"$6\""
  printf '{"provider":"simulated","source":"%s","measured_at":"%s","session":"%s"%s,"raw":{"windows":[{"id":"short","used_percent":%s,"resets_at":"%s"},{"id":"long","used_percent":%s,"resets_at":"%s"}]}}' \
    "${SRC:-script}" "$(iso "$1")" "$2" "$acc" "$3" "$(iso "$4")" "$5" "$(iso "$LONG_RESET")"
}
# guard <command> [<now>] <json>: a caller's command (the mod's way), stdin closed after the
# message; tried again at once after `locked` (the command itself waits 2 s for the lock), as
# docs/usage-guard/core.md says a caller does
guard() {
  local c="$1" now=() o n=5; shift
  [ "$#" = 2 ] && { now=(--now "$(iso "$1")"); shift; }
  while :; do
    o=$(printf '%s' "$1" | LP usage-guard "$c" "${now[@]}"); local rc=$?
    case "$o" in *'"reason": "locked"'*) n=$((n-1)); [ "$n" -gt 0 ] && continue ;; esac
    printf '%s\n' "$o"; return $rc
  done
}
pub() { guard publish "$@"; }   # pub [<now>] <message>
gate() { H json "$LIPOK_HOME/usage/simulated/$1/gate.json" "$2"; }   # gate <account id> <key path>
state() { gate default state; }
# launch <what>: one of the three commands that start work, on a lane of o/r or o/q
launch() {
  case "$1" in
    chunk) LP chunk "$TR/lanes/3/state.md" --chunk K3 ;;
    chunk-force) LP chunk "$TR/lanes/3/state.md" --chunk K3 --force ;;
    item) LP item "$TR/chunks/K2/lane-state.md" --chunk K2 --slug b --item "b — 2. B" ;;
    bump) LP bump "$TR/chunks/K1/lane-state.md" ;;
    q-bump) LP bump "$TQ/chunks/K1/lane-state.md" ;;
    q-other) LP bump "$TQ/chunks/K2/lane-state.md" ;;
  esac
}
# goes <check> <what>: the launch goes on, exit 0, and nothing goes to stderr
goes() {
  local err rc; err=$(launch "$2" 2>&1 >/dev/null); rc=$?
  err=$(printf '%s' "$err" | tr -d '\r')
  if [ "$rc" = 0 ] && [ -z "$err" ]; then ok "$1"; else no "$1" "rc=$rc stderr=$err"; fi
}
# held <check> <what> <the refusal's text after "no new work on ">: exit 5, that one line on
# stdout and nothing else, no figure, nothing under LIPOK_HOME written
held() {
  local before out err rc; before=$(H fp "$LIPOK_HOME")
  out=$(launch "$2" 2>"$CASE_DIR/held.err"); rc=$?
  out=$(printf '%s' "$out" | tr -d '\r'); err=$(tr -d '\r' < "$CASE_DIR/held.err")
  local want="REFUSED usage-guard: no new work on $3. Finished work can still be reported and merged. --force does not pass this: "
  if [ "$rc" = 5 ] && [ -z "$err" ] && [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 1 ] \
     && [ "${out#"$want"}" != "$out" ] && [ "${out#*%}" = "$out" ] && [ "$(H fp "$LIPOK_HOME")" = "$before" ]; then ok "$1"
  else no "$1" "rc=$rc out=$out stderr=$err"; fi
}

# --- the world: two projects, five workers, two Managers; nothing is limited yet ------------------
project o/r; project o/q
manager_task_new o/r R "" 3 >/dev/null; TR=$(task_dir o/r t1)
manager_task_new o/q Q "" 2 >/dev/null; TQ=$(task_dir o/q t1)
manager_session o/r m1 >/dev/null; manager_session o/q n1 >/dev/null
for n in 1 2 3; do manager_deploy "$TR" "$n" "w$n" >/dev/null; done
manager_deploy "$TQ" 1 x1 >/dev/null; manager_deploy "$TQ" 2 y1 >/dev/null
for s in m1 w1 w2 w3 x1 y1; do runs_on "$s" simulated; done   # n1 stays on claude, whose limits are not reached
t off-chunk 0 "CHUNK-KEY t1/L1/K1" -- manager_chunk "$TR" 1 K1 "1. A"
t off-item 0 "KEY t1/L1/K1/a#1" -- worker_item "$TR" K1 a "a — 1. A"
t off-chunk-2 0 "CHUNK-KEY t1/L2/K2" -- manager_chunk "$TR" 2 K2 "2. B"
manager_chunk "$TQ" 1 K1 "1. P" >/dev/null; worker_item "$TQ" K1 p "p — 1. P" >/dev/null
manager_chunk "$TQ" 2 K2 "2. Q" >/dev/null; worker_item "$TQ" K2 q "q — 2. Q" >/dev/null
t never-set 0 'GUARD unset: nobody has turned it on' -- LP usage-guard status
t no-config-file 1 "" -- test -e "$LIPOK_HOME/config.json"
goes unset-goes bump

# --- the user's limits, in numbers: one config.json, read by every project ------------------------
t set-claude 0 'GUARD on, but claude has no fresh reading: no limit is enforced now' -- LP usage-guard set --5h 90 --weekly 95
t set-simulated 0 'GUARD on, but claude has no fresh reading: no limit is enforced now; simulated has no fresh reading: no limit is enforced now' \
  -- LP usage-guard set --provider simulated --short 90 --long 95
LP config set usage_guard.resume_delay_minutes 0 >/dev/null
eq one-config '{"enabled": true, "five_hour_limit": 90, "weekly_limit": 95, "providers": {"simulated": {"limits": {"short": 90, "long": 95}}}, "resume_delay_minutes": 0}' \
  "$(python -I -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1], encoding="utf-8"))["usage_guard"]))' "$LIPOK_HOME/config.json")"
# no reading yet: the usage is not known, and work goes on with a warning (degraded mode)
t unknown-warns 0 "WARNING usage-guard: the usage is not known" -- launch bump

# --- readings rise -----------------------------------------------------------------------------------
T0=$(date -u +%s); RESET=$((T0+55)); LONG_RESET=$((T0+300000)); AT() { date -u +%s; }
OTHER=$(pub "$(reading "$(AT)" y1 20 "$LONG_RESET" 30 second-account)" | sed 's/.*"account": "\([0-9a-f]*\)".*/\1/')
eq other-account-normal '"NORMAL"' "$(gate "$OTHER" state)"
pub "$(reading "$(AT)" m1 10 "$RESET" 40)" >/dev/null
# with two accounts a session that never published belongs to neither: its launch only warns
t two-accounts-unknown 0 "WARNING usage-guard: the usage is not known: simulated has 2 accounts and this one is not known" -- launch bump
# every session publishes once, as the mod does after an answer of the model
for s in w2 w3 x1; do pub "$(reading "$(AT)" "$s" 10 "$RESET" 40)" >/dev/null; done
t normal 0 '"state": "NORMAL"' -- pub "$(reading "$(AT)" w1 50 "$RESET" 40)"
goes normal-goes bump
# three sources publish at once: none is lost, and the highest decides (85 = 90 - warning_margin)
for u in 60 85 70; do
  bg "$CASE_DIR/con-$u.out" -- pub "$(SRC="source-$u" reading "$(AT)" x1 "$u" "$RESET" 40)"
done
for p in $BG; do wait "$p"; done; BG=
eq concurrent-all-published "3" "$(grep -l '"ok": true' "$CASE_DIR"/con-*.out | wc -l | tr -d ' ')"
eq concurrent-warning '"WARNING"' "$(state)"
eq concurrent-none-lost '["script", "source-60", "source-70", "source-85"]' "$(python -I -c 'import json, sys
print(json.dumps(sorted(json.load(open(sys.argv[1], encoding="utf-8"))["windows"]["short"]["readings"])))' "$LIPOK_HOME/usage/simulated/default/state.json")"
eq concurrent-highest '"Short window: 85% used, limit 90%"' "$(gate default reason)"
goes warning-goes bump
t draining 0 '"state": "DRAINING"' -- pub "$(reading "$(AT)" w1 88 "$RESET" 40)"   # 88 = 90 - stop_new_agents_margin
NEAR="simulated/default: Short window: nearly reached, resets $(iso "$RESET")"
held draining-chunk chunk "$NEAR"
held draining-chunk-force chunk-force "$NEAR"
held draining-item item "$NEAR"
held draining-bump bump "$NEAR"
held draining-other-project q-bump "$NEAR"
goes draining-other-account q-other
# a limit changed while work runs applies at once to every project; set back, it holds again
t raise 0 "simulated/default: DRAINING -> NORMAL" -- LP usage-guard set --provider simulated --short 95
goes raised-goes bump
goes raised-other-project q-bump
t lower 0 "simulated/default: NORMAL -> DRAINING" -- LP usage-guard set --provider simulated --short 90
held lowered-bump bump "$NEAR"

# --- the limit: the account is suspended, every launch refused ----------------------------------
t in-time 0 "" -- test "$(AT)" -lt $((RESET - 5))   # else the readings above count no more: too slow a machine
LIMIT=$(reading "$(AT)" w2 90 "$RESET" 40)   # at the limit, exactly
t at-limit 0 '"state": "PAUSED_USAGE"' -- pub "$LIMIT"
SUSP=$(gate default suspension.id)
eq suspended-sessions '{"m1": "stopping", "w1": "stopping", "w2": "stopping", "w3": "stopping", "x1": "stopping"}' "$(gate default suspension.sessions)"
eq other-account-free '"NORMAL"' "$(gate "$OTHER" state)"
t same-reading-again 0 '"state": "PAUSED_USAGE"' -- pub "$LIMIT"
eq same-suspension "$SUSP" "$(gate default suspension.id)"
REACHED="simulated/default: Short window: reached, resets $(iso "$RESET")"
held paused-bump bump "$REACHED"
held paused-chunk chunk "$REACHED"
held paused-other-project q-bump "$REACHED"
goes paused-other-account q-other
for s in m1 w1 w2 x1; do guard stopped "{\"provider\":\"simulated\",\"session\":\"$s\"}" >/dev/null; done
eq stopping-one-left '"PAUSED_USAGE"' "$(state)"
# the user pauses lane 3 by hand (paused=yes before its PAUSE), and its worker stops too
LP set "$TR/lanes/3/state.md" paused=yes >/dev/null
t last-stopped 0 '"state": "WAITING_RESET"' -- guard stopped '{"provider":"simulated","session":"w3"}'
t stopped-again 0 '"state": "WAITING_RESET"' -- guard stopped '{"provider":"simulated","session":"w3"}'
t resume-refused-at-limit 4 "REFUSED over-limit: Short window: 90% used, limit 90%" -- LP usage-guard resume
eq all-stopped '{"m1": "stopped", "w1": "stopped", "w2": "stopped", "w3": "stopped", "x1": "stopped"}' "$(gate default suspension.sessions)"

# --- the reset: time alone ends nothing; a newer reading after it does ---------------------------
AFTER=$((RESET + 1)); LANE3=$(H fp "$TR/lanes/3")
t time-alone 0 "simulated/default: WAITING_RESET" -- LP usage-guard status --now "$(iso "$AFTER")"
t no-claim-yet 0 '"claim": null' -- guard claim "$AFTER" '{"provider":"simulated","account":"default","holder":"lipok-guard"}'
t reset 0 '"state": "NORMAL"' -- pub "$AFTER" "$(reading "$AFTER" w1 4 $((RESET + 18000)) 41)"
eq ended-by-reset '"reset"' "$(gate default resume.by)"
t claim 0 '"sessions": [{"id": "m1", "project": "o/r", "task": "t1", "lane": null}, {"id": "w1", "project": "o/r", "task": "t1", "lane": "1"}, {"id": "w2", "project": "o/r", "task": "t1", "lane": "2"}, {"id": "x1", "project": "o/q", "task": "t1", "lane": "1"}]' \
  -- guard claim "$AFTER" '{"provider":"simulated","account":"default","holder":"lipok-guard"}'
t claim-other-holder 4 '"reason": "claimed"' -- guard claim "$AFTER" '{"provider":"simulated","account":"default","holder":"lipok-watch t1.m1"}'
take() { guard take "$AFTER" "{\"provider\":\"simulated\",\"account\":\"default\",\"holder\":\"lipok-guard\",\"session\":\"$1\"}"; }
for s in m1 w1 w2 x1; do t "resume-$s" 0 '"send": true' -- take "$s"; t "resume-$s-once" 0 '"send": false' -- take "$s"; done
t paused-lane-not-resumed 0 '"send": false' -- take w3
eq paused-lane-left '"paused"' "$(H json "$LIPOK_HOME/usage/simulated/default/state.json" resume.sessions.w3.outcome)"
eq resume-settled 'null' "$(gate default resume)"
eq paused-lane-untouched "$LANE3" "$(H fp "$TR/lanes/3")"
goes normal-again-bump bump
goes normal-again-item item
goes normal-again-other-project q-bump
goes normal-again-chunk chunk

# --- the rest, each in a home of its own, on a clock passed in ---------------------------------------
# home <name>: a new LIPOK_HOME with project o/s, task t1, lane 1 of worker v1 on the simulated
# provider and the limit short 90; B is its clock's start
home() {
  export LIPOK_HOME="$CASE_DIR/$1"; mkdir -p "$LIPOK_HOME"
  project o/s; manager_task_new o/s S "" 1 >/dev/null; TS=$(task_dir o/s t1)
  manager_deploy "$TS" 1 v1 >/dev/null; runs_on v1 simulated
  LP usage-guard set --provider simulated --short 90 --now "$(iso "$B")" >/dev/null
}
B=$(date -u +%s); R1=$((B + 3600)); R2=$((R1 + 18000))
one() { reading "$1" v1 "$2" "$3" 10; }   # one <measured> <short %> <short reset>
stop_v1() { guard stopped "$1" '{"provider":"simulated","session":"v1"}'; }
claim() { guard claim "$1" '{"provider":"simulated","account":"default","holder":"lipok-guard"}'; }
CLAIMED_V1='"sessions": [{"id": "v1", "project": "o/s", "task": "t1", "lane": "1"}]'

# the delay after a reset (5 minutes by default), and an overshoot of the limit
home delay
t overshoot 0 '"reason": "Short window: 95% used, limit 90%, resets '"$(iso "$R1")"'"' -- pub "$B" "$(one "$B" 95 "$R1")"
t delay-stopped 0 '"state": "WAITING_RESET"' -- stop_v1 $((B + 5))
t delay-not-passed 0 '"state": "WAITING_RESET"' -- pub $((R1 + 299)) "$(one $((R1 + 299)) 3 "$R2")"
t delay-passed 0 '"state": "NORMAL"' -- pub $((R1 + 300)) "$(one $((R1 + 300)) 3 "$R2")"
t delay-claim 0 "$CLAIMED_V1" -- claim $((R1 + 300))
t delay-resumed 0 '"send": true' -- guard take $((R1 + 300)) '{"provider":"simulated","account":"default","holder":"lipok-guard","session":"v1"}'

# no reading comes after the reset: it stays suspended, and says what to type, until the user does
t no-reading-limit 0 '"state": "PAUSED_USAGE"' -- pub $((R1 + 400)) "$(one $((R1 + 400)) 96 "$R2")"
stop_v1 $((R1 + 401)) >/dev/null
LATE=$((R2 + 3600))
t no-reading-waits 0 "To end the suspension by hand: \`lipok.py usage-guard resume simulated/default\`" -- LP usage-guard status --now "$(iso "$LATE")"
eq no-reading-state '"WAITING_RESET"' "$(gate default state)"
t no-reading-no-claim 0 '"claim": null' -- claim "$LATE"
t no-reading-by-hand 0 "simulated/default: its suspension has ended by hand" -- LP usage-guard resume --now "$(iso "$LATE")"
t no-reading-claim 0 "$CLAIMED_V1" -- claim "$LATE"
eq no-reading-by '"manual"' "$(gate default resume.by)"

# auto_resume off: a confirmed reset leaves it ready, for the resume by hand only
home auto-off
LP config set usage_guard.auto_resume false --now "$(iso "$B")" >/dev/null
pub "$B" "$(one "$B" 90 "$R1")" >/dev/null; stop_v1 $((B + 5)) >/dev/null
t auto-off-confirmed 0 '"reason": "Short window: 90% used, limit 90%, reset confirmed; ready to resume by hand"' \
  -- pub $((R1 + 300)) "$(one $((R1 + 300)) 3 "$R2")"
eq auto-off-ready 'true' "$(gate default suspension.ready)"
t auto-off-waits 0 "its reset is confirmed, and it does not resume by itself. To end the suspension by hand" \
  -- LP usage-guard status --now "$(iso $((R1 + 301)))"
t auto-off-no-claim 0 '"claim": null' -- claim $((R1 + 301))
t auto-off-by-hand 0 "simulated/default: its suspension has ended by hand" -- LP usage-guard resume --now "$(iso $((R1 + 302)))"
t auto-off-claim 0 "$CLAIMED_V1" -- claim $((R1 + 302))

# disable ends a suspension and keeps the limits; `set` after it changes them, the guard stays off
pub $((R1 + 400)) "$(one $((R1 + 400)) 97 "$R2")" >/dev/null
t disable 0 "GUARD off: no limit is applied" -- LP usage-guard disable --now "$(iso $((R1 + 401)))"
eq disable-by '"disable"' "$(gate default resume.by)"
eq disable-state '"DISABLED"' "$(gate default state)"
CFG() { python -I -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1], encoding="utf-8"))["usage_guard"]))' "$LIPOK_HOME/config.json"; }
eq disable-keeps-limits '{"enabled": false, "providers": {"simulated": {"limits": {"short": 90}}}, "auto_resume": false}' "$(CFG)"
t set-after-disable 0 "GUARD off: no limit is applied" -- LP usage-guard set --provider simulated --short 80 --now "$(iso $((R1 + 402)))"
eq set-after-disable-off '{"enabled": false, "providers": {"simulated": {"limits": {"short": 80}}}, "auto_resume": false}' "$(CFG)"
t enable 0 "GUARD on" -- LP usage-guard enable --now "$(iso $((R1 + 403)))"

# a provider with no adapter is "not supported", never a number
home unsupported
runs_on v1 openai
CFG0=$(CFG)
t unsupported-publish 4 '{"ok": false, "reason": "not-supported", "detail": "no adapter for openai"}' \
  -- guard publish '{"provider":"openai","source":"x","measured_at":"2026-01-01T00:00:00Z","raw":{"percent":95}}'
t unsupported-set 4 "REFUSED not-supported: no adapter for openai" -- LP usage-guard set --provider openai --five 90
eq unsupported-config-unchanged "$CFG0" "$(CFG)"
t unsupported-no-state 1 "" -- test -e "$LIPOK_HOME/usage/openai"
t unsupported-launch 0 "WARNING usage-guard: the usage is not known: not-supported: no adapter for openai; the guard does not stop this launch" \
  -- manager_chunk "$TS" 1 K1 "1. S"
python -I -c 'import json, sys; p = sys.argv[1]; c = json.load(open(p, encoding="utf-8"))
c["usage_guard"]["providers"]["openai"] = {"limits": {"five": 90}}; open(p, "w", encoding="utf-8").write(json.dumps(c))' "$LIPOK_HOME/config.json"
t unsupported-status 0 "not supported, its settings do nothing: provider openai (no adapter for openai)" -- LP usage-guard status
t unsupported-json 0 '"unsupported": [["openai", "no adapter for openai"]]' -- LP usage-guard status --json
# no account of it and no figure: only the simulated account is listed
eq unsupported-no-account '["simulated"]' "$(LP usage-guard status --json | python -I -c 'import json, sys
print(json.dumps([a["provider"] for a in json.load(sys.stdin)["accounts"]]))')"

done_case
