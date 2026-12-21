#!/usr/bin/env bash
# Tests for the usage guard's mod, skills/lipok-guard: the gate reader against every example of
# tests/fixtures/usage/states/, which sessions are Lipok's against lipok_state.py, the two sources of
# readings, and the whole module in a fake host (guard/host.mjs) that runs the real lipok.py under a
# temporary LIPOK_HOME: what is published and when, retries, one command at a time, the status line,
# the raw account in no argument, file or text; which requests and subagents are stopped at a limit and
# whose turn passes, the report of a stop, waking after the reset, the user's Stop, /lipok-usage; and
# that a session that is not Lipok's is never stopped.
# The fake host follows the engine's type file: this proves the module's logic, not how the engine
# behaves. The clock is passed in: no test waits for one.
# Usage: bash tests/guard.sh <path to skills/lipok-guard/hooks/register.js> <empty test dir>
# (on Windows the test dir in drive-letter form, `cygpath -m`)
set -u
MOD="$1"; T="$2"
export LIPOK_HOME="$T/unused-home"; mkdir -p "$LIPOK_HOME"   # never the real ~/.lipok
HERE="$(cd "$(dirname "$0")" && pwd)"
if command -v cygpath >/dev/null 2>&1; then HERE=$(cygpath -m "$HERE"); MOD=$(cygpath -m "$MOD"); fi
PYEXE=python; python -I -c '' >/dev/null 2>&1 || PYEXE=python3
out=$(node "$HERE/guard/test.mjs" "$MOD" "$T" "$PYEXE" 2>&1); rc=$?
echo "$out"
# a run that died before its last line must not pass
case "$(printf '%s\n' "$out" | tail -1)" in
  PASS=*" FAIL="*) exit "$rc" ;;
  *) echo "PASS=0 FAIL=1"; exit 1 ;;
esac
