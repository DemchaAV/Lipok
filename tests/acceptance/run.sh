#!/usr/bin/env bash
# The acceptance cases of Lipok: whole flows of the roles (stand-in Manager, worker and executor
# scripts) through the public commands of the working tree's skills/lipok/scripts, each case in
# its own folder with a temporary LIPOK_HOME and HOME and a fake gh (tests/acceptance/lib.sh).
# Usage: bash tests/acceptance/run.sh <test dir> [<case> ...]
#   (on Windows the test dir in drive-letter form, `cygpath -m`)
# With no case named, every cases/*.sh runs, each alone in <test dir>/<case>. The test dir is
# created if missing; a non-empty one without the marker .lipok-acceptance (never used by this
# script) is refused, and in a used one only the folders of the cases about to run are cleared.
# The last line is `acceptance tests: PASS=<n> FAIL=<n>`; a case that stops before its own last
# line counts as PASS=0 FAIL=1, whatever it printed before. A check a case marks as a known gap (XFAIL_CHECKS, lib.sh) is
# named in the output and counted on the line before the last, `acceptance tests: XFAIL=<n>`,
# never in FAIL.
set -u
T="${1:-}"
if [ -z "$T" ]; then echo "usage: bash tests/acceptance/run.sh <test dir> [<case> ...]" >&2; exit 2; fi
shift
HERE="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$T" ] && [ ! -e "$T/.lipok-acceptance" ] && [ -n "$(ls -A "$T")" ]; then
  echo "refusing: $T is not empty and is not an acceptance test folder (no .lipok-acceptance)" >&2; exit 2
fi
if [ "$#" = 0 ]; then
  set -- $(cd "$HERE/cases" && ls *.sh | sed 's/\.sh$//')
fi
for c in "$@"; do   # a case is a plain name of cases/: nothing can reach outside the test dir
  case "$c" in *[!A-Za-z0-9_-]*|"") echo "bad case name: $c" >&2; exit 2 ;; esac
  [ -f "$HERE/cases/$c.sh" ] || { echo "no such case: $c (cases/$c.sh)" >&2; exit 2; }
done
mkdir -p "$T" && : > "$T/.lipok-acceptance" || exit 2
PASS=0; FAIL=0; XF=0
for c in "$@"; do
  rm -rf "${T:?}/$c" || { echo "cannot clear $T/$c" >&2; exit 2; }
  mkdir -p "$T/$c"
  start=$(date +%s)
  out=$(CASE="$c" CASE_DIR="$T/$c" bash "$HERE/cases/$c.sh" 2>&1); rc=$?
  out=$(printf '%s' "$out" | tr -d '\r')
  printf '%s\n' "$out" | sed '$d'
  l=$(printf '%s\n' "$out" | tail -n 1)
  x=$(printf '%s\n' "$out" | grep -c "^XFAIL $c/")
  if printf '%s' "$l" | grep -qE "^$c: PASS=[0-9]+ FAIL=[0-9]+$"; then
    p=${l#*PASS=}; p=${p%% *}; f=${l##*FAIL=}
    [ "$rc" != 0 ] && [ "$f" = 0 ] && f=1   # a nonzero exit is a failure, whatever it counted
  else
    printf '%s\n' "$l"
    echo "FAIL $c: the case stopped early (exit $rc)"
    p=0; f=1
  fi
  echo "$c: PASS=$p FAIL=$f ($(( $(date +%s) - start ))s)"
  PASS=$((PASS+p)); FAIL=$((FAIL+f)); XF=$((XF+x))
done
echo "acceptance tests: XFAIL=$XF"
echo "acceptance tests: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" = 0 ]
