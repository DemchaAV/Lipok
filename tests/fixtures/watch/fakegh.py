"""Fake gh for lipok_watch.py's GitHub source tests (tests/watch.sh). Run with `python -I`, named
in LIPOK_GH. It answers only `gh api graphql -f query=... -f owner=... -f name=...` and appends
one line per call to $FAKE_GH_LOG: `call <the PR numbers asked, joined by ",">`.

The answer comes from the JSON file $FAKE_GH_CASE, read at each call (a test rewrites it to make
GitHub change):
  {"mode": "ok" | "fail" | "auth" | "rate" | "garbage" | "norepo",
   "remaining": <points left, default 5000>, "reset_in": <seconds to the reset, default 3600>,
   "prs": {"<N>": {"state": "OPEN" | "MERGED" | "CLOSED", "head": "<hex>", "merge": "<hex>",
                   "merged_ago": <seconds>, "checks": [[name, status, conclusion], ...],
                   "statuses": [[context, state], ...], "total": <checks GitHub has>}},
   "missing": [<N>, ...], "forbidden": [<N>, ...]}
A PR not listed is OPEN with head a1a1... and no checks; one in "missing" does not exist (its
alias null and a NOT_FOUND error, exit 1, as gh does); one in "forbidden" fails alone (its alias
null and a FORBIDDEN error on its path). "fail": a transport error on stderr, exit
1; "auth": gh's answer to a refused token; "rate": the rate-limit error; "garbage": text that is no JSON; "norepo": the repository does
not exist.
"""
import datetime
import json
import os
import re
import sys

a = sys.argv[1:]
if a[:2] != ["api", "graphql"] or len(a) != 8 or a[2::2] != ["-f", "-f", "-f"] \
        or not a[3].startswith("query=") or not a[5].startswith("owner=") or not a[7].startswith("name="):
    print(f"fakegh: unexpected call {a!r}", file=sys.stderr)
    sys.exit(2)
query = a[3][len("query="):]
nums = [int(n) for n in re.findall(r"p(\d+): pullRequest\(number:\1\)", query)]
with open(os.environ["FAKE_GH_LOG"], "a", encoding="utf-8") as log:
    log.write("call " + ",".join(map(str, nums)) + "\n")
try:
    with open(os.environ["FAKE_GH_CASE"], encoding="utf-8") as f:
        case = json.load(f)
except FileNotFoundError:
    case = {}
mode = case.get("mode", "ok")


def stamp(ago):
    t = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(seconds=ago)
    return t.strftime("%Y-%m-%dT%H:%M:%SZ")


if mode == "fail":
    print("HTTP 502: Bad Gateway (https://api.github.com/graphql)", file=sys.stderr)
    sys.exit(1)
if mode == "auth":
    print("HTTP 401: Bad credentials (https://api.github.com/graphql)\n"
          "Try authenticating with:  gh auth login", file=sys.stderr)
    sys.exit(1)
if mode == "garbage":
    print("<html>busy</html>")
    sys.exit(0)
rate = {"remaining": case.get("remaining", 5000), "limit": 5000, "cost": 1,
        "resetAt": stamp(-case.get("reset_in", 3600))}
if mode == "rate":
    print(json.dumps({"errors": [{"type": "RATE_LIMITED", "message": "API rate limit exceeded for user"}]}))
    sys.exit(1)
if mode == "norepo":
    print(json.dumps({"data": {"rateLimit": rate, "repository": None},
                      "errors": [{"type": "NOT_FOUND", "path": ["repository"],
                                  "message": "Could not resolve to a Repository with the name 'o/r'."}]}))
    sys.exit(1)
repo, errors = {}, []
for n in nums:
    if n in case.get("missing", []):
        repo[f"p{n}"] = None
        errors.append({"type": "NOT_FOUND", "path": ["repository", f"p{n}"],
                       "message": f"Could not resolve to a PullRequest with the number of {n}."})
        continue
    if n in case.get("forbidden", []):
        repo[f"p{n}"] = None
        errors.append({"type": "FORBIDDEN", "path": ["repository", f"p{n}", "commits"],
                       "message": "Resource not accessible by integration"})
        continue
    spec = case.get("prs", {}).get(str(n), {})
    head = spec.get("head", "a1" * 20)
    contexts = [{"__typename": "CheckRun", "name": c[0], "status": c[1], "conclusion": c[2]}
                for c in spec.get("checks", [])]
    contexts += [{"__typename": "StatusContext", "context": c[0], "state": c[1]}
                 for c in spec.get("statuses", [])]
    state = spec.get("state", "OPEN")
    repo[f"p{n}"] = {
        "number": n, "state": state,
        "mergedAt": stamp(spec.get("merged_ago", 0)) if state == "MERGED" else None,
        "mergeCommit": {"oid": spec["merge"]} if spec.get("merge") else None,
        "headRefOid": head,
        "commits": {"nodes": [{"commit": {"statusCheckRollup": {"contexts": {
            "totalCount": spec.get("total", len(contexts)), "nodes": contexts}}
                                          if contexts else None}}]}}
out = {"data": {"rateLimit": rate, "repository": repo}}
if errors:
    out["errors"] = errors
print(json.dumps(out))
sys.exit(1 if errors else 0)
