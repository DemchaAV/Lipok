"""Fake gh for the watcher bench (tests/bench/bench.py). Run with `python -I`. It never reaches
GitHub. It answers the two kinds of call the watchers make, from the world file $BENCH_GH_WORLD
(read at each call; the bench rewrites it to make GitHub change):

  gh api graphql -f query=... -f owner=O -f name=N     lipok_watch.py's one read for all PRs
  gh pr view <N> --repo O/N --json ... -q <query>      wait-pr.sh's read of one PR: the line its
                                                       jq query would print, computed here

and records each call as one file in $BENCH_GH_CALLS (a file per call, so parallel callers never
share a write): `<epoch> <graphql|pr-view|refused> <repo> <PR numbers joined by ",">` - any other
call is refused (exit 2) and recorded as `refused`.

World: {"<owner/name>": {"<N>": {"state": "OPEN"|"MERGED"|"CLOSED", "head": "<hex>",
                                  "merge": "<hex>", "merged_at": <epoch>,
                                  "checks": [[name, status, conclusion, run id], ...]}}}
A PR not in the world is OPEN with no checks.
"""
import datetime
import json
import os
import re
import sys
import time

FAILED = {"FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"}


def stamp(t):
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def world():
    for _ in range(20):   # the bench replaces the file whole; a reader on Windows may meet the swap
        try:
            with open(os.environ["BENCH_GH_WORLD"], encoding="utf-8") as f:
                return json.load(f)
        except FileNotFoundError:
            return {}
        except (OSError, ValueError):
            time.sleep(0.05)
    return {}


def record(kind, repo, nums):
    d = os.environ["BENCH_GH_CALLS"]
    name = f"{time.time():.6f}-{os.getpid()}-{os.urandom(3).hex()}"
    with open(os.path.join(d, name), "w", encoding="utf-8") as f:
        f.write(f"{time.time():.3f} {kind} {repo} {','.join(map(str, nums))}\n")


def refused(a):
    """A call of a shape no watcher of the bench makes: counted as `refused` (the bench fails a run
    that has any), exit 2."""
    record("refused", "-", [])
    print(f"fakegh: unexpected call {a!r}", file=sys.stderr)
    return 2


def spec_of(w, repo, n):
    s = (w.get(repo) or {}).get(str(n)) or {}
    return {"state": s.get("state", "OPEN"), "head": s.get("head", "a1" * 20),
            "merge": s.get("merge"), "merged_at": s.get("merged_at"),
            "checks": s.get("checks") or []}


def graphql(a):
    if len(a) != 8 or a[2::2] != ["-f", "-f", "-f"] or not a[3].startswith("query=") \
            or not a[5].startswith("owner=") or not a[7].startswith("name="):
        return refused(a)
    query = a[3][len("query="):]
    repo = a[5][len("owner="):] + "/" + a[7][len("name="):]
    nums = [int(n) for n in re.findall(r"p(\d+): pullRequest\(number:\1\)", query)]
    record("graphql", repo, nums)
    w = world()
    out = {}
    for n in nums:
        s = spec_of(w, repo, n)
        nodes = [{"__typename": "CheckRun", "name": c[0], "status": c[1], "conclusion": c[2] or None}
                 for c in s["checks"]]
        out[f"p{n}"] = {
            "number": n, "state": s["state"],
            "mergedAt": stamp(s["merged_at"]) if s["state"] == "MERGED" and s["merged_at"] else None,
            "mergeCommit": {"oid": s["merge"]} if s["merge"] else None,
            "headRefOid": s["head"],
            "commits": {"nodes": [{"commit": {"statusCheckRollup": {"contexts": {
                "totalCount": len(nodes), "nodes": nodes}} if nodes else None}}]}}
    rate = {"remaining": 4999, "limit": 5000, "cost": 1, "resetAt": stamp(time.time() + 3600)}
    print(json.dumps({"data": {"rateLimit": rate, "repository": out}}))
    return 0


def pr_view(a):
    # pr view <N> --repo <R> --json <fields> -q <query>: wait-pr.sh's only call
    if len(a) < 3 or not a[2].isdigit() or "--repo" not in a or "-q" not in a:
        return refused(a)
    n, repo = int(a[2]), a[a.index("--repo") + 1]
    record("pr-view", repo, [n])
    s = spec_of(world(), repo, n)
    checks = s["checks"]
    pending = [c for c in checks if c[1] != "COMPLETED"]
    failed = [c for c in checks if (c[2] or "") in FAILED]
    runs = sorted({str(c[3]) for c in failed if len(c) > 3 and c[3]})
    names = ";".join(c[0].replace("|", "/").replace(";", ",") for c in checks)
    line = "|".join([s["state"], s["merge"] or "", s["head"],
                     str(len(checks)), str(len(pending)),
                     "; ".join(c[0].replace("|", "/") for c in failed), ",".join(runs), names])
    sys.stdout.buffer.write(line.encode("utf-8") + b"\n")   # LF, as gh writes it
    return 0


def main(a):
    if a[:2] == ["api", "graphql"]:
        return graphql(a)
    if a[:2] == ["pr", "view"]:
        return pr_view(a)
    return refused(a)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
