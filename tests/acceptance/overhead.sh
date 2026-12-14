#!/usr/bin/env bash
# The overhead of the working tree's scripts against Lipok 1.1.0, per command (tests/acceptance/
# overhead.py says what is measured and how). Run by hand, never in CI: it takes minutes and its
# numbers are this machine's. The 1.1.0 scripts come from git (`git archive v1.1.0
# skills/lipok/scripts` into the test dir, never an installed copy); both sides run in the same
# temporary world as the acceptance cases (lib.sh: temporary LIPOK_HOME and HOME, the fake gh of
# tests/fakegh.py, a `gh` on PATH that fails loudly).
# Then the served page (`--serve`) measured while it runs: idle, one tab, three tabs, the tabs
# closed, its idle stop, a restart and a second --serve (SERVED ok|FAIL lines; exit 1 on a FAIL).
# Usage: bash tests/acceptance/overhead.sh <test dir> [--runs N] [--projects 1,10,50]
#                                          [--serve-sec S] [--parts commands,dashboard,served]
#   (on Windows the test dir in drive-letter form, `cygpath -m`)
# The test dir is created if missing; a non-empty one without the marker .lipok-overhead is
# refused. The table goes to stdout; its last line is `OVERHEAD runs=<n>[ served=<ok>/<checks>]`.
set -u -o pipefail
T="${1:-}"
if [ -z "$T" ]; then echo "usage: bash tests/acceptance/overhead.sh <test dir> [--runs N] [--projects 1,10,50] [--serve-sec S] [--parts commands,dashboard,served]" >&2; exit 2; fi
shift
if [ -d "$T" ] && [ ! -e "$T/.lipok-overhead" ] && [ -n "$(ls -A "$T")" ]; then
  echo "refusing: $T is not empty and is not an overhead test folder (no .lipok-overhead)" >&2; exit 2
fi
mkdir -p "$T" && : > "$T/.lipok-overhead" || exit 2
rm -rf "${T:?}/v1.1.0" "${T:?}/run" || exit 2
mkdir -p "$T/v1.1.0" "$T/run"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
git -C "$ROOT" rev-parse -q --verify "refs/tags/v1.1.0" >/dev/null \
  || { echo "overhead: no tag v1.1.0 in this clone (git fetch --tags)" >&2; exit 2; }
git -C "$ROOT" archive v1.1.0 skills/lipok/scripts | tar -x -C "$T/v1.1.0" \
  || { echo "overhead: git archive v1.1.0 failed" >&2; exit 2; }
CASE=overhead CASE_DIR="$T/run/guard" . "$(dirname "$0")/lib.sh"   # the gh guard and the world's env
python -I "$ACC/overhead.py" --old "$T/v1.1.0/skills/lipok/scripts" --new "$SCRIPTS" \
  --dir "$T/run" --fakegh "$FAKEGH" "$@"
