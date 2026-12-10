"""The GitHub source's rules, driven on a simulated clock (tests/watch.sh). Run with `python -I`.

  github.py <lipok_watch.py> <empty dir> <fakegh.py>

Each check builds a task's lanes in its own home under <dir>, answers gh with fakegh.py (named
in LIPOK_GH, its case and call log in that home) and calls GitHubSource.poll(now) at chosen
moments, so the windows keep their real lengths. A source compares (subject, event, ref), its
events cut to those three, unless made with reports=True (the checks of the report token). Prints `OK <checks>`; the first failed check
raises with its name.
"""
import importlib.util
import json
import os
import pathlib
import re
import sys
import time

sys.dont_write_bytecode = True
M, ROOT, FAKE = sys.argv[1], pathlib.Path(sys.argv[2]), sys.argv[3]
spec = importlib.util.spec_from_file_location("lipok_watch", M)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
exe = sys.executable.replace("\\", "/")
GH = f'"{exe}" -I "{pathlib.Path(FAKE).as_posix()}"'
os.environ["LIPOK_GH"] = GH
for k in list(os.environ):
    if k.startswith("LIPOK_WATCH_"):
        del os.environ[k]   # the real windows
A, B = "a1" * 20, "b2" * 20
OK = [["test (a)", "COMPLETED", "SUCCESS"], ["test (b)", "COMPLETED", "SUCCESS"]]
RUN = [["test (a)", "IN_PROGRESS", None], ["test (b)", "COMPLETED", "SUCCESS"]]
BAD = [["test (a)", "COMPLETED", "FAILURE"], ["test (b)", "COMPLETED", "SUCCESS"]]
checks = 0


class Scene:
    def __init__(self, name, required=("test (a)", "test (b)"), profile=True):
        self.home = ROOT / name
        self.tdir = self.home / "projects" / "o-r" / "tasks" / "t1"
        self.tdir.mkdir(parents=True)
        if profile:
            (self.home / "projects" / "o-r" / "project.json").write_text(
                json.dumps({"repo": "o/r", "required_checks": list(required)}), encoding="utf-8")
        self.case_path, self.log = self.home / "case.json", self.home / "calls.log"
        os.environ["FAKE_GH_CASE"], os.environ["FAKE_GH_LOG"] = str(self.case_path), str(self.log)
        self.case({})
        self.t0 = time.time()

    def lane(self, n, pr="none", status="none", booked="none", ls_pr="none", head=None):
        """Lane n's state.md and lane-state; `head`: the item report's `BRANCH: b   HEAD: <head>`
        (the lane-state's pr is then the state.md's)."""
        ls = self.tdir / "chunks" / f"K{n}" / "lane-state.md"
        ls.parent.mkdir(parents=True, exist_ok=True)
        rep = self.tdir / "chunks" / f"K{n}" / "reports" / "x.md"
        if head:
            ls_pr = pr
            rep.parent.mkdir(parents=True, exist_ok=True)
            rep.write_text(f"STATUS: REVIEWED\nKEY: t1/L{n}/K{n}/x#1\nBRANCH: feat/x   HEAD: {head}\n"
                           f"---\ntext\n", encoding="utf-8")
        ls.write_text(f"key: t1/L{n}/K{n}/x#1\nstatus: WORKING\npr: {ls_pr}\nreport: {rep.as_posix()}\n",
                      encoding="utf-8")
        st = self.tdir / "lanes" / str(n) / "state.md"
        st.parent.mkdir(parents=True, exist_ok=True)
        st.write_text(f"lane: {n}\nchunk: K{n}\nlane-state: {ls.as_posix()}\npr: {pr}\n"
                      f"pr-status: {status}\nbooked: {booked}\n", encoding="utf-8")
        later = time.time() + 1   # a new mtime even within the clock's step
        for p in (st, ls):
            os.utime(p, (later, later))

    def case(self, d):
        self.case_path.write_text(json.dumps(d), encoding="utf-8")

    def calls(self):
        try:
            return self.log.read_text(encoding="utf-8").splitlines()
        except FileNotFoundError:
            return []

    def source(self, state=None, reports=False):
        s = m.GitHubSource(self.home, "o/r", "t1")
        if state is not None:
            s.restore(state)
        if not reports:
            full = s.poll
            s.poll = lambda now: [tuple(e[:3]) for e in full(now)]
        return s


def check(name, cond, got=None):
    global checks
    checks += 1
    if not cond:
        raise AssertionError(f"{name}: {got!r}")


def poll(src, t):
    """poll, with a raise counted as that check's failure by its caller's name"""
    try:
        return src.poll(t)
    except m.Broken as e:
        return [("raised", "Broken", str(e))]


ERR = lambda why: ("github", "ERROR", why)

# no PR in any lane: no call
s = Scene("none"); s.lane(1)
src = s.source()
check("no-pr-nothing", src.poll(s.t0) == [])
check("no-pr-no-call", s.calls() == [], s.calls())

# every PR of every lane in one call: state.md's pr, the lane-state's, one of them in both
s = Scene("one-call"); s.lane(1, pr="7", status="READY", ls_pr="7"); s.lane(2, ls_pr="8"); s.lane(3, pr="9")
s.case({"prs": {"7": {"checks": BAD}}})
src = s.source()
got = src.poll(s.t0)
check("one-call-count", s.calls() == ["call 7,8,9"], s.calls())
check("one-call-events", got == [("pr7", "CI-FAIL", A[:9])], got)
# the cache: no second call within the fast interval while PR 7 is READY, one after it
check("cache-hit", src.poll(s.t0 + 30) == got and len(s.calls()) == 1, s.calls())
src.poll(s.t0 + 61)
check("fast-read", len(s.calls()) == 2, s.calls())
# a PR the last read did not hold: read at once, with every PR in the one call
s.lane(2, pr="10", ls_pr="8")
src.poll(s.t0 + 62)
check("new-pr-read", s.calls()[-1] == "call 7,8,9,10", s.calls())
# a booked list read as numbers: "07" is PR 7
s = Scene("booked-number"); s.lane(1, ls_pr="07", booked="5, 7")
check("booked-number", s.source().poll(s.t0) == [] and s.calls() == [], s.calls())

# no READY PR: the slow interval
s = Scene("slow"); s.lane(1, pr="7")
src = s.source()
src.poll(s.t0); src.poll(s.t0 + 61); src.poll(s.t0 + 299)
check("slow-cache", len(s.calls()) == 1, s.calls())
src.poll(s.t0 + 301)
check("slow-read", len(s.calls()) == 2, s.calls())
# its CI is the worker's: no CI event for a PR that is not READY
s.case({"prs": {"7": {"checks": BAD}}})
check("not-ready-no-ci", src.poll(s.t0 + 602) == [])

# READY: green on the head the report names is silent; a new head pending, then green, is news
s = Scene("green"); s.lane(1, pr="7", status="READY", head=A[:7])
s.case({"prs": {"7": {"checks": OK}}})
src = s.source()
check("verified-green-silent", src.poll(s.t0) == [])
s.case({"prs": {"7": {"head": B, "checks": RUN}}})
check("new-head-pending", src.poll(s.t0 + 61) == [])
s.case({"prs": {"7": {"head": B, "checks": OK}}})
check("new-head-green", src.poll(s.t0 + 122) == [("pr7", "CI-GREEN", B[:9])])
check("green-standing", src.poll(s.t0 + 183) == [("pr7", "CI-GREEN", B[:9])])
# a head pushed after the verification and green before the first read: news, never adopted
s = Scene("adopted"); s.lane(1, pr="7", status="READY", head=A[:7])
s.case({"prs": {"7": {"head": B, "checks": OK}}})
check("unverified-head-green", s.source().poll(s.t0) == [("pr7", "CI-GREEN", B[:9])])
# no head in the report: every green is news
s = Scene("no-report-head"); s.lane(1, pr="7", status="READY", ls_pr="7")
s.case({"prs": {"7": {"checks": OK}}})
check("no-report-head-green", s.source().poll(s.t0) == [("pr7", "CI-GREEN", A[:9])])
# a read made before the PR was READY is no sight of its CI: READY makes a read due at once...
s = Scene("stale"); s.lane(1, pr="7", head=A[:7])
s.case({"prs": {"7": {"checks": RUN}}})
src = s.source(); src.poll(s.t0)
s.lane(1, pr="7", status="READY", head=A[:7])
s.case({"prs": {"7": {"checks": OK}}})
check("ready-reads-at-once", src.poll(s.t0 + 30) == [] and len(s.calls()) == 2, s.calls())
check("ready-verified-silent", src.poll(s.t0 + 91) == [])
# ...and while a backoff holds reads back, the stale answer spoils nothing
s = Scene("stale-backoff"); s.lane(1, pr="7", head=A[:7])
s.case({"prs": {"7": {"checks": RUN}}})
src = s.source(); src.poll(s.t0)
s.case({"mode": "fail"}); src.poll(s.t0 + 301)
s.lane(1, pr="7", status="READY", head=A[:7])
src.poll(s.t0 + 302)
check("stale-no-spoil", src.save()["spoiled"] == {} and len(s.calls()) == 2, (src.save()["spoiled"], s.calls()))
s.case({"prs": {"7": {"checks": OK}}})
check("stale-then-silent", src.poll(s.t0 + 1000) == [])
# a report that cannot be read names no head: green is news, and the watch goes on
s = Scene("report-dir"); s.lane(1, pr="7", status="READY", head=A[:7])
rep = s.tdir / "chunks" / "K1" / "reports" / "x.md"
rep.unlink(); rep.mkdir()
s.case({"prs": {"7": {"checks": OK}}})
got = poll(s.source(), s.t0)
check("report-unreadable", got == [("pr7", "CI-GREEN", A[:9])], got)
# the verified head failing, then green again, is news both times
s = Scene("refail"); s.lane(1, pr="7", status="READY", head=A[:7])
s.case({"prs": {"7": {"checks": OK}}})
src = s.source()
src.poll(s.t0)
s.case({"prs": {"7": {"checks": BAD}}})
check("verified-red", src.poll(s.t0 + 61) == [("pr7", "CI-FAIL", A[:9])])
s.case({"prs": {"7": {"checks": OK}}})
check("verified-green-again", src.poll(s.t0 + 122) == [("pr7", "CI-GREEN", A[:9])])
# a sight other than green is kept in the cursor: the next watcher reports the green after it
s = Scene("kept"); s.lane(1, pr="7", status="READY", head=A[:7])
s.case({"prs": {"7": {"checks": RUN}}})
a = s.source(); a.poll(s.t0)
b = s.source(a.save())
s.case({"prs": {"7": {"checks": OK}}})
check("spoiled-kept", b.poll(s.t0 + 1) == [("pr7", "CI-GREEN", A[:9])])
# a PR that stops being READY forgets it
s.lane(1, pr="7", status="REDIRECTED", ls_pr="7")
b.poll(s.t0 + 2)
check("spoiled-forgotten", "7" not in b.save()["spoiled"], b.save())

# status contexts count as wait-pr.sh counts them
for name, st, want in (("status-failure", "FAILURE", "CI-FAIL"), ("status-error", "ERROR", "CI-FAIL"),
                       ("status-pending", "PENDING", None), ("status-expected", "EXPECTED", None),
                       ("status-success", "SUCCESS", "CI-GREEN")):
    s = Scene(name); s.lane(1, pr="7", status="READY", ls_pr="7")
    s.case({"prs": {"7": {"head": B, "checks": OK, "statuses": [["deploy", st]]}}})
    got = s.source().poll(s.t0)
    check(name, got == ([("pr7", want, B[:9])] if want else []), got)
for conc in ("TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"):
    s = Scene("conclusion-" + conc); s.lane(1, pr="7", status="READY")
    s.case({"prs": {"7": {"checks": [["test (a)", "COMPLETED", conc], OK[1]]}}})
    got = s.source().poll(s.t0)
    check("conclusion-" + conc, got == [("pr7", "CI-FAIL", A[:9])], got)
s = Scene("skipped"); s.lane(1, pr="7", status="READY")
s.case({"prs": {"7": {"head": B, "checks": [["test (a)", "COMPLETED", "SKIPPED"], OK[1]]}}})
check("skipped-not-failed", s.source().poll(s.t0) == [("pr7", "CI-GREEN", B[:9])])

# a required check that never registers: CI-MISSING after the missing window, counted per head
s = Scene("missing"); s.lane(1, pr="7", status="READY")
s.case({"prs": {"7": {"checks": [OK[0]]}}})
src = s.source()
check("missing-waits", src.poll(s.t0) == [])
check("missing-not-green", src.poll(s.t0 + 600) == [])
check("missing", src.poll(s.t0 + 1201) == [("pr7", "CI-MISSING", A[:9])])
s.case({"prs": {"7": {"head": B, "checks": [OK[0]]}}})
check("missing-new-head-rearms", src.poll(s.t0 + 1262) == [])
s.case({"prs": {"7": {"head": B, "checks": [RUN[0]]}}})
check("missing-while-running", src.poll(s.t0 + 2600) == [])
s = Scene("no-profile", profile=False); s.lane(1, pr="7", status="READY")
s.case({"prs": {"7": {"head": B, "checks": [OK[0]]}}})
check("no-profile-no-required", s.source().poll(s.t0) == [("pr7", "CI-GREEN", B[:9])])
# an unreadable profile: a READY PR's CI cannot be judged - said, never fatal; merges still read
s = Scene("bad-profile"); s.lane(1, pr="7", status="READY")
(s.home / "projects" / "o-r" / "project.json").write_text("{bad", encoding="utf-8")
s.case({"prs": {"7": {"checks": BAD}}})
got = poll(s.source(), s.t0)
check("profile-unreadable", got == [ERR("profile-unreadable")] and len(s.calls()) == 1, got)
s.case({"prs": {"7": {"state": "MERGED", "merge": "c3" * 20, "merged_ago": 120}}})
got = poll(s.source(), s.t0)
check("profile-unreadable-merge", got == [("pr7", "MERGED", "c3" * 20), ERR("profile-unreadable")], got)
s = Scene("list-profile"); s.lane(1, pr="7", status="READY")
(s.home / "projects" / "o-r" / "project.json").write_text("[1]", encoding="utf-8")
got = poll(s.source(), s.t0)
check("profile-not-object", got == [ERR("profile-unreadable")], got)
# more checks than the first 100 read: the rest count as running, never green
s = Scene("truncated"); s.lane(1, pr="7", status="READY")
s.case({"prs": {"7": {"checks": OK, "total": 150}}})
check("truncated-not-green", s.source().poll(s.t0) == [])
s = Scene("bad-profile-idle"); s.lane(1, pr="7")
(s.home / "projects" / "o-r" / "project.json").write_text("{bad", encoding="utf-8")
s.case({"prs": {"7": {"state": "CLOSED"}}})
got = poll(s.source(), s.t0)
check("profile-only-for-ready", got == [("pr7", "CLOSED", "7")], got)

# merges and closes, for every PR; a fresh merge waits the settle window; a booked one is not read
s = Scene("merged"); s.lane(1, pr="7", status="READY")
s.case({"prs": {"7": {"state": "MERGED", "merge": "c3" * 20, "merged_ago": 0}}})
src = s.source()
check("merge-settles", src.poll(s.t0) == [])
check("merge-after-settle", src.poll(s.t0 + 61) == [("pr7", "MERGED", "c3" * 20)])
s = Scene("merged-old"); s.lane(1, pr="8")
s.case({"prs": {"8": {"state": "MERGED", "merge": "c3" * 20, "merged_ago": 120}}})
check("merge-unexpected", s.source().poll(s.t0) == [("pr8", "MERGED", "c3" * 20)])
s = Scene("booked"); s.lane(1, pr="7", status="READY")
s.case({"prs": {"7": {"state": "MERGED", "merge": "c3" * 20, "merged_ago": 0}}})
src = s.source(); src.poll(s.t0)
s.lane(1, booked="5,7", ls_pr="7")   # `lipok.py book`: pr=none, booked lists it
check("booked-no-merge", src.poll(s.t0 + 61) == [])
check("booked-not-read", len(s.calls()) == 1, s.calls())
s = Scene("closed"); s.lane(1, ls_pr="7")
s.case({"prs": {"7": {"state": "CLOSED"}}})
check("closed", s.source().poll(s.t0) == [("pr7", "CLOSED", "7")])
s = Scene("not-found"); s.lane(1, pr="7", status="READY"); s.lane(2, pr="8")
s.case({"missing": [8], "prs": {"7": {"checks": BAD}}})
got = s.source().poll(s.t0)
check("not-found", got == [("pr7", "CI-FAIL", A[:9]), ("pr8", "NOT-FOUND", "8")], got)
# an error on one PR's part keeps that PR's last events; the others are read
s = Scene("partial"); s.lane(1, pr="7", status="READY"); s.lane(2, pr="8")
s.case({"prs": {"7": {"checks": OK}, "8": {"state": "CLOSED"}}})
src = s.source(); src.poll(s.t0)
s.case({"forbidden": [8], "prs": {"7": {"checks": BAD}}})
got = poll(src, s.t0 + 61)
check("partial-error", got == [("pr7", "CI-FAIL", A[:9]), ("pr8", "CLOSED", "8")] and src.hard == 0, got)

# what stops GitHub from being read is a standing event, never the end of the watch
s = Scene("norepo"); s.lane(1, pr="7")
s.case({"mode": "norepo"})
src = s.source()
check("norepo", poll(src, s.t0) == [ERR("repository-not-found")])
s.case({"prs": {"7": {"state": "CLOSED"}}})
# it ends after a run of good reads (3 in a row over 10 minutes), not with the first
got = [poll(src, s.t0 + 10000 + at) for at in (0, 300, 600)]
check("norepo-recovers", got == [[("pr7", "CLOSED", "7"), ERR("repository-not-found")]] * 2
      + [[("pr7", "CLOSED", "7")]], got)
s = Scene("no-gh"); s.lane(1, pr="7")
os.environ["LIPOK_GH"] = (ROOT / "no-such-gh").as_posix()
got = poll(s.source(), s.t0)
os.environ["LIPOK_GH"] = GH
check("no-gh", got == [ERR("no-gh")], got)

# failed reads: exponential backoff, the last answer said meanwhile, 10 in a row an error
s = Scene("backoff"); s.lane(1, pr="7", status="READY")
s.case({"prs": {"7": {"checks": BAD}}})
src = s.source()
first = src.poll(s.t0)
s.case({"mode": "fail"})
t = s.t0 + 61
check("fail-keeps-answer", src.poll(t) == first and len(s.calls()) == 2)   # failure 1: 120 s
check("backoff-1", src.poll(t + 119) == first and len(s.calls()) == 2, s.calls())
src.poll(t + 121)                                                            # failure 2: 240 s
check("backoff-2", len(s.calls()) == 3, s.calls())
src.poll(t + 121 + 239)
check("backoff-2-wait", len(s.calls()) == 3, s.calls())
src.poll(t + 121 + 241)
check("backoff-3", len(s.calls()) == 4, s.calls())
s.case({"prs": {"7": {"checks": BAD}}})
src.poll(t + 5000)
src.poll(t + 5061)
check("recovered-fast", len(s.calls()) == 6, s.calls())
s = Scene("fatal"); s.lane(1, pr="7")
s.case({"mode": "fail"})
os.environ.update(LIPOK_WATCH_GH_SLOW_S="10", LIPOK_WATCH_GH_BACKOFF_MAX_S="10")   # 10 reads in 2 min
src = s.source()
for i in range(9):
    got = poll(src, s.t0 + i * 11)
check("nine-fails-quiet", len(s.calls()) == 9 and got == [], got)
# the count goes on across a re-arm (kept in the cursor)
src = s.source(src.save())
del os.environ["LIPOK_WATCH_GH_SLOW_S"], os.environ["LIPOK_WATCH_GH_BACKOFF_MAX_S"]
got = poll(src, s.t0 + 99)
check("ten-fails-error", got == [ERR("reads-failing")] and len(s.calls()) == 10, got)
s.case({"prs": {"7": {"state": "CLOSED"}}})
got = [poll(src, s.t0 + 100000 + at) for at in (0, 300, 600)]
check("ten-fails-recovers", got == [[("pr7", "CLOSED", "7"), ERR("reads-failing")]] * 2
      + [[("pr7", "CLOSED", "7")]], got)
# ...or failed reads for 30 minutes, whatever their number
s = Scene("fail-time"); s.lane(1, pr="7")
s.case({"mode": "fail"})
src = s.source()
check("fail-time-first", poll(src, s.t0) == [])
check("fail-time-30min", poll(src, s.t0 + 1801) == [ERR("reads-failing")] and src.hard == 2, src.hard)
# the backoff does not carry a read past the 30 minutes: the read that judges them comes then
s = Scene("fail-time-fast"); s.lane(1, pr="7", status="READY")
s.case({"mode": "fail"})
src = s.source()
for at in (0, 120, 360, 840, 1740):
    poll(src, s.t0 + at)
check("fail-time-capped-wait", src.wait_until == s.t0 + 1800 and len(s.calls()) == 5, (src.wait_until - s.t0, s.calls()))
check("fail-time-on-time", poll(src, s.t0 + 1800) == [ERR("reads-failing")])
# rate-limit failures do not start the clock: a 502 after half an hour of them is one failure
s = Scene("rate-clock"); s.lane(1, pr="7")
s.case({"mode": "rate"})
src = s.source()
poll(src, s.t0); poll(src, s.t0 + 10000)
s.case({"mode": "fail"})
got = poll(src, s.t0 + 20000)
check("rate-no-clock", got == [] and src.hard == 1, (got, src.hard))
# a refused token: said at the first read
s = Scene("auth"); s.lane(1, pr="7")
s.case({"mode": "auth"})
check("auth", poll(s.source(), s.t0) == [ERR("auth")])
s = Scene("garbage"); s.lane(1, pr="7")
s.case({"mode": "garbage"})
src = s.source()
check("garbage-is-a-failure", src.poll(s.t0) == [] and src.hard == 1, src.hard)
s = Scene("rate-error"); s.lane(1, pr="7", status="READY")
s.case({"mode": "rate"})
src = s.source()
for i in range(15):
    got = poll(src, s.t0 + i * 100000)
check("rate-errors-not-counted", len(s.calls()) == 15 and src.hard == 0 and got == [], (len(s.calls()), src.hard, got))
src2 = s.source(); src2.poll(s.t0); src2.poll(s.t0 + 61)
check("rate-error-backs-off", len(s.calls()) == 16, s.calls())
s = Scene("rate-low"); s.lane(1, pr="7", status="READY")
s.case({"remaining": 50, "reset_in": 1000})
src = s.source(); src.poll(s.t0); src.poll(s.t0 + 61); src.poll(s.t0 + 900)
check("rate-low-waits", len(s.calls()) == 1, s.calls())
# a re-arm keeps the wait
src2 = s.source(src.save()); src2.poll(s.t0 + 901)
check("rate-low-wait-kept", len(s.calls()) == 1, s.calls())
src.poll(s.t0 + 1010)
check("rate-low-reset", len(s.calls()) == 2, s.calls())

# a start whose first read fails says what the cursor kept, for the PRs still named
s = Scene("restart"); s.lane(1, pr="7", status="READY"); s.lane(2, pr="8")
s.case({"prs": {"7": {"checks": BAD}, "8": {"state": "CLOSED"}}})
a = s.source(); got = a.poll(s.t0)
s.case({"mode": "fail"}); s.lane(2)
b = s.source(a.save())
check("restart-says-kept", b.poll(s.t0 + 1) == [("pr7", "CI-FAIL", A[:9])], got)

# --- each notification once, with its report ---------------------------------------------------
# a merge said without its sha (GitHub gave no merge commit yet) is the same merge when the sha
# appears: "-" stays, across a re-arm too; a merge first seen with its sha keeps it
s = Scene("merge-nosha"); s.lane(1, pr="7")
s.case({"prs": {"7": {"state": "MERGED", "merged_ago": 120}}})
src = s.source()
check("merge-nosha", src.poll(s.t0) == [("pr7", "MERGED", "-")])
s.case({"prs": {"7": {"state": "MERGED", "merge": "c3" * 20, "merged_ago": 120}}})
got = src.poll(s.t0 + 301)
check("merge-sha-later-same", got == [("pr7", "MERGED", "-")] and len(s.calls()) == 2, got)
got = s.source(src.save()).poll(s.t0 + 302)
check("merge-sha-later-rearm", got == [("pr7", "MERGED", "-")] and len(s.calls()) == 3, got)
check("merge-pin-kept", src.save()["merged_ref"] == {"7": "-"}, src.save())
s.lane(1, ls_pr="7", booked="7")   # booked: no PR left to read, the pin forgotten
src.poll(s.t0 + 303)
check("merge-pin-forgotten", src.save()["merged_ref"] == {}, src.save())
s = Scene("merge-sha-first"); s.lane(1, pr="7")
s.case({"prs": {"7": {"state": "MERGED", "merge": "c3" * 20, "merged_ago": 120}}})
check("merge-sha-first", s.source().poll(s.t0) == [("pr7", "MERGED", "c3" * 20)])

# a standing error that flaps (error, good read, error) stays one event: it ends only after a run
# of good reads - 3 in a row, the first 10 minutes before the last - kept across a re-arm; a
# failed read starts the run again; another reason is a new event
s = Scene("flap"); s.lane(1, pr="7")
s.case({"mode": "auth"})
src = s.source()
check("flap-error", poll(src, s.t0) == [ERR("auth")])
s.case({})
got = poll(src, s.t0 + 700)   # after the first failure's backoff (600 s)
check("flap-good-read-stands", got == [ERR("auth")] and len(s.calls()) == 2, got)
s.case({"mode": "auth"})
got = poll(src, s.t0 + 1001)
check("flap-error-again", got == [ERR("auth")] and len(s.calls()) == 3 and src.good == 0, (got, src.good))
s.case({})
got = [poll(src, s.t0 + at) for at in (1602, 1903)]
check("flap-run-stands", got == [[ERR("auth")]] * 2 and len(s.calls()) == 5, got)
src = s.source(src.save())   # a re-arm keeps the run
got = poll(src, s.t0 + 2204)
check("flap-run-ends", got == [] and len(s.calls()) == 6 and src.error is None, (got, src.error))
# a rate-limit failure neither counts nor restarts the run
s = Scene("flap-rate"); s.lane(1, pr="7")
s.case({"mode": "auth"})
src = s.source()
poll(src, s.t0)
s.case({})
poll(src, s.t0 + 700)
s.case({"mode": "rate"})
poll(src, s.t0 + 1001)
s.case({})
got = [poll(src, s.t0 + at) for at in (1602, 1903)]
check("flap-rate-keeps-run", got == [[ERR("auth")], []] and len(s.calls()) == 5, got)
# three good reads in a row are not enough before the 10 minutes
s = Scene("flap-time"); s.lane(1, pr="7")
os.environ.update(LIPOK_WATCH_GH_SLOW_S="60", LIPOK_WATCH_GH_BACKOFF_MAX_S="60")
s.case({"mode": "auth"})
src = s.source()
del os.environ["LIPOK_WATCH_GH_SLOW_S"], os.environ["LIPOK_WATCH_GH_BACKOFF_MAX_S"]
poll(src, s.t0)
s.case({})
got = [poll(src, s.t0 + at) for at in (61, 122, 183)]
check("flap-three-quick-stand", got == [[ERR("auth")]] * 3 and len(s.calls()) == 4, got)
got = poll(src, s.t0 + 662)
check("flap-ten-minutes-end", got == [] and len(s.calls()) == 5, got)
# another reason while one stands is news
s = Scene("flap-other"); s.lane(1, pr="7")
s.case({"mode": "auth"})
src = s.source()
poll(src, s.t0)
s.case({})
poll(src, s.t0 + 700)
s.case({"mode": "norepo"})
got = poll(src, s.t0 + 1001)
check("flap-other-reason", got == [ERR("repository-not-found")], got)

# the report of the lane-state naming a PR rides with each of its events, with a ref's escaping
# (a space or "·" becomes "-"), from a read and from the last answer kept while reads fail; a PR
# no lane-state names has none
s = Scene("report-token"); s.lane(1, pr="7", ls_pr="7"); s.lane(2, pr="8")
ls = s.tdir / "chunks" / "K1" / "lane-state.md"
raw = (s.tdir / "chunks" / "K1" / "re ports" / "x·y.md").as_posix()
ls.write_text(ls.read_text(encoding="utf-8").replace(
    (s.tdir / "chunks" / "K1" / "reports" / "x.md").as_posix(), raw), encoding="utf-8")
rp = re.sub(r"[\s·]+", "-", raw)
s.case({"prs": {"7": {"state": "CLOSED"}, "8": {"state": "CLOSED"}}})
src = s.source(reports=True)
got = src.poll(s.t0)
check("report-pr", got == [("pr7", "CLOSED", "7", rp), ("pr8", "CLOSED", "8")], got)
s.case({"mode": "fail"})
got = src.poll(s.t0 + 301)
check("report-pr-kept", got == [("pr7", "CLOSED", "7", rp), ("pr8", "CLOSED", "8")], got)
s = Scene("report-long"); s.lane(1, pr="7", ls_pr="7")
ls = s.tdir / "chunks" / "K1" / "lane-state.md"
ls.write_text(ls.read_text(encoding="utf-8").replace("reports/x.md", "r" * 300 + ".md"), encoding="utf-8")
s.case({"prs": {"7": {"state": "CLOSED"}}})
got = s.source(reports=True).poll(s.t0)
check("report-too-long-left-out", got == [("pr7", "CLOSED", "7")], got)
print(f"OK {checks}")
