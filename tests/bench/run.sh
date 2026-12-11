#!/usr/bin/env bash
# The watcher bench (tests/bench/bench.py): the 1.1.0 watchers against `lipok_watch.py watch` on a
# synthetic machine of 10 projects x 5 lanes, in a temporary folder with a fake gh.
#   bash tests/bench/run.sh [--out DIR] [--projects P] [--lanes N] [--minutes M] [--factor F]
#                           [--configs baseline,watch | watch | baseline] [--baseline-ref REF]
#                           [--smoke | --self-test]
# --lanes adds working lanes (and their executors) past the 5 scripted ones; --baseline-ref runs the
# baseline from REF's scripts (git archive, e.g. v1.1.0); --configs runs one configuration alone.
# About 20 minutes with the defaults; --smoke (the watch configuration alone, 1 project) about a minute; --self-test
# (the bench's own tests: classification, the re-arm, targets, the fake gh, the process groups,
# the preflight, the lanes, the executors, the configurations, the baseline's source; it needs
# git and this checkout, for the archive of HEAD) seconds.
# --out takes a drive-letter path on Windows (C:/...).
# It passes this bash to the bench: on Windows the Git Bash that runs this file, never another.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
PYBIN=""
for P in python python3; do "$P" -c '' >/dev/null 2>&1 && { PYBIN=$P; break; }; done
if [ -z "$PYBIN" ]; then echo "watch bench: no python"; exit 2; fi
B="$BASH"
if command -v cygpath >/dev/null 2>&1; then
  HERE=$(cygpath -m "$HERE")
  B=$(cygpath -w "$BASH")
fi
BENCH_BASH="$B" exec "$PYBIN" -I "$HERE/bench.py" "$@"
