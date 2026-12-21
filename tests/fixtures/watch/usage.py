"""The usage guard's scenes for lipok_watch.py (tests/watch.sh). Run with `python -I`.

  usage.py names                                       the scenes, one per line
  usage.py run <lipok_watch.py> <scratch> <scene>...   run them; the last line is `OK <checks>`
  usage.py child <lipok_watch.py> <home> <offset> <session> [watch args]
                                                       one watch with the clock at T0 + offset (for
                                                       the crash points and two processes at once)

The clock is the scene's own (clocked.py): it moves only when the watch sleeps, and what happens to the
account happens at a planned moment of it. So hours pass at once and nothing here depends on how fast
the machine is. lipok_usage.py is the real one, beside the module; the states come from publishing to
it, or are those of tests/fixtures/usage/states.
"""
import contextlib
import importlib.util
import io
import json
import os
import pathlib
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent
STATES = HERE.parent / "usage" / "states"
spec = importlib.util.spec_from_file_location("clocked", HERE / "clocked.py")
clocked = importlib.util.module_from_spec(spec)
spec.loader.exec_module(clocked)
Clock, load = clocked.Clock, clocked.load
T0 = 1772359200        # 2026-03-01T10:00:00Z, when the fixture states' suspension starts
HOUR = 3600
RESET = HOUR           # the window's reset time, after T0
END = HOUR + 300       # the reading that confirms it: resume_delay_minutes later
WAIT = 600             # USAGE_WAIT_S, written out: the module's own value is what is tested
checks = 0


def check(what, ok, got=None):
    global checks
    checks += 1
    if not ok:
        raise AssertionError(f"{what}: {got!r}")


class Level:
    """A standing state: what `now` holds is reported on every poll."""

    def __init__(self, *now):
        self.now, self.polls, self.fail = list(now), 0, False

    def poll(self, now):
        self.polls += 1
        if self.fail:
            raise m.Broken("unreadable x: held open")
        return list(self.now)


class Tail:
    """Occurrences, each reported once; how many were read is its state in the cursor."""
    name, occurrences = "tail", True

    def __init__(self, *lines):
        self.lines, self.read = list(lines), 0

    def restore(self, state):
        self.read = (state or {}).get("read", 0)

    def save(self):
        return {"read": self.read}

    def poll(self, now):
        out, self.read = self.lines[self.read:], len(self.lines)
        return out


class World:
    """A home folder with the guard on at a 90% limit, the Manager's session m, and the clock at T0."""

    def __init__(self, name, **settings):
        self.home = SCRATCH / name / "home"
        self.clock = m.time = Clock(T0)
        os.environ["LIPOK_HOME"] = str(self.home)
        self.task = self.home / "projects" / "o-r" / "tasks" / "t1"
        self.task.mkdir(parents=True)
        self.settings(**{"enabled": True, "five_hour_limit": 90, **settings})
        self.session("m", role="manager")

    def settings(self, **guard):
        (self.home / "config.json").write_text(json.dumps({"usage_guard": guard}), encoding="utf-8")

    def session(self, sid, lane=None, task="t1", repo="o/r", provider=None, ended=None, role="worker"):
        at = usage.iso(self.clock.t)
        rec = {"schema": 1, "id": sid, "role": role, "project": repo, "task": task, "lane": lane,
               "folder": "f", "registered": at, "last_seen": at, "ended": ended}
        if provider:
            rec["provider"] = provider
        st.write_atomic(self.home / "sessions" / f"{sid}.json", json.dumps(rec))

    def lane(self, n, **fields):
        path = self.task / "lanes" / str(n) / "state.md"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("".join(f"{k.replace('_', '-')}: {v}\n" for k, v in fields.items()), encoding="utf-8")
        os.utime(path, (self.clock.t, self.clock.t))

    def use(self, percent, resets, session=None, account=None, provider="claude", worked=None):
        """A reading of now; `resets` seconds after T0. The gate."""
        at = usage.iso(T0 + resets)
        raw = {"rateLimits": [{"kind": "five_hour", "percentUsed": percent, "resetsAt": at}]}
        if provider == "simulated":
            raw = {"windows": [{"id": "short", "used_percent": percent, "resets_at": at}]}
        return usage.publish(provider, "script", usage.iso(self.clock.t), raw, self.clock.t, account=account,
                             session=session, home=self.home, worked_at=worked)["gate"]

    def limit(self, *stopped):
        """The Manager's account reaches its limit now, and these sessions stop."""
        check("suspended", self.use(95, RESET)["suspension"])
        for sid in stopped:
            self.stops(sid)

    def stops(self, sid, provider="claude", account=None):
        usage.session_stopped(provider, sid, self.clock.t, account, self.home)

    def reset(self):
        """The reading that ends the suspension."""
        gate = self.use(3, 6 * HOUR)
        check("ended", gate["suspension"] is None, gate)

    def mod(self, *sessions):
        """Another caller claims the resume and takes these sessions."""
        args = self.clock.t, lambda rec: False, self.home
        usage.resume_claim("claude", "default", "mod", *args)
        for sid in sessions:
            check("the mod's", usage.resume_take("claude", "default", "mod", sid, *args))

    def at(self, offset, fn, *args, **kw):
        self.clock.plan.append((T0 + offset, lambda: fn(*args, **kw)))
        self.clock.plan.sort(key=lambda p: p[0])

    def stop(self):
        for p in (self.home / "watchers").glob("*.json"):
            p.with_suffix(".stop").touch()

    def run(self, *extra, sources=(), until=None, session="m", task="t1"):
        """One watch, in this process: its line. `until`: it is asked to stop then."""
        if until is not None:
            self.at(until, self.stop)
        out, self.err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(self.err):
            code = m.main(["watch", "--repo", "o/r", "--task", task, "--session", session, "--record-every", "3600",
                           *map(str, extra)], sources=list(sources))
        self.clock.plan.clear()
        for p in (self.home / "watchers").glob("*.stop"):
            p.unlink()
        lines = out.getvalue().strip().splitlines()
        check("one line", len(lines) == 1, lines)
        check("exit code", code == (2 if lines[0].startswith("ERROR") else 0), (code, lines))
        return lines[0]

    @property
    def now(self):
        return self.clock.t - T0

    def soon(self, what, offset, polls=1):
        """The watch ended on one of the first polls (every 30 s) from `offset` on."""
        check(f"{what}: when", offset <= self.now <= offset + 30 * polls + 5, (self.now, offset))

    def cursor(self):
        return json.loads((self.home / "watchers" / "o-r.t1.m.cursor").read_text(encoding="utf-8"))

    def sent(self, provider="claude", account="default"):
        """[(session, by)] of the resumes the core says were sent."""
        return [(h["session"], h["by"]) for h in usage.read_history(provider, account, self.home)
                if h["event"] == "resume.sent"]

    def files(self, account="default"):
        folder = self.home / "usage" / "claude" / account
        return folder / "state.json", folder / "gate.json"

    def logged(self):
        return (self.task / "events.jsonl").exists()


BUSY = ("lane1", "READY", "k1")
SOON = ("lane2", "PING", "p1")
SAID = "WATCH 0 lane1:READY k1"
W1 = "lane1:USAGE-RESUME w1"
ONCE, STOPPED = "WATCH END once", "WATCH END stopped"
HELD = {"held": {"provider": "claude", "account": "default"}}
SIMULATED = {"providers": {"simulated": {"limits": {"short": 90}}}}


def stopped_world(name):
    """A world whose lane 1 session stopped at the limit."""
    w = World(name)
    w.session("w1", "1")
    w.limit("w1")
    return w


def ended_world(name):
    """The same after the suspension has ended, the clock at its end."""
    w = stopped_world(name)
    w.clock.t = T0 + END
    w.reset()
    return w


def absent():
    """No config.json, no usage/: nothing of the guard is loaded, printed or kept."""
    w = World("absent")
    (w.home / "config.json").unlink()
    for name in ("lipok_usage", "lipok"):
        sys.modules.pop(name, None)
    stats, real = [], os.stat
    os.stat = lambda p, *a, **k: stats.append(str(p)) or real(p, *a, **k)
    try:
        line = w.run(until=3000, sources=[Level()])
    finally:
        os.stat = real
    check("quiet", line == STOPPED, line)
    mine = [p for p in stats if p.endswith(("config.json", "usage"))]
    check("one stat of the settings a poll", 95 <= len(mine) <= 105, len(mine))
    check("batch", w.run(sources=[Level(BUSY)]) == SAID)
    check("not loaded", "lipok_usage" not in sys.modules and "lipok" not in sys.modules)
    check("cursor", "usage" not in w.cursor(), w.cursor())
    check("silent", w.err.getvalue() == "", w.err.getvalue())
    sys.modules["lipok_usage"] = usage


def states():
    """Each state the core writes: only a suspension holds, and only while the guard is on."""
    names = sorted(p.name for p in STATES.iterdir())
    check("the states", len(names) == 8, names)
    for name in names:
        for on in (True, False):
            w = World(f"state-{name}-{on}", enabled=on)
            shutil.copytree(STATES / name, w.home / "usage" / "claude" / "default")
            w.clock.t = T0 + 30
            line = w.run("--once", sources=[Level(BUSY)])
            held = on and name in ("PAUSED_USAGE", "WAITING_RESET")
            check(f"{name} on={on}", line == (ONCE if held else SAID), line)
            check(f"{name} cursor", w.cursor().get("usage") == (HELD if held else None), w.cursor())


def files():
    """Files that are missing, broken or cannot be read keep what was known, held or not."""
    def broken(paths):
        for p in paths:
            p.write_text("{", encoding="utf-8")

    def missing(paths):
        for p in paths:
            p.unlink()

    def folder(paths):
        shutil.rmtree(paths[0].parent.parent.parent)

    real = st._read_text

    def refuse(path):
        if pathlib.Path(path).name in ("state.json", "gate.json"):
            raise PermissionError("held open")
        return real(path)
    for held in (True, False):
        for name, harm in (("broken", broken), ("missing", missing), ("folder", folder), ("locked", None)):
            w = World(f"files-{name}-{held}")
            w.use(95 if held else 20, RESET, "m")
            check("first look", w.run("--once") == ONCE)
            paths = w.files()
            keep = [p.read_text(encoding="utf-8") for p in paths]
            if harm:
                harm(paths)
            else:
                st._read_text = refuse
            try:
                line = w.run(until=5 * HOUR, sources=[Level(BUSY)])
            finally:
                st._read_text = real
            check(f"{name} held={held}", line == (STOPPED if held else SAID), line)
            if held:   # still held once it can be read, and over once it says so
                for p, text in zip(paths, keep):
                    p.parent.mkdir(parents=True, exist_ok=True)
                    p.write_text(text, encoding="utf-8")
                w.at(6 * HOUR, w.use, 3, 9 * HOUR)
                check(f"{name} repaired", w.run(sources=[Level(BUSY)]) == SAID)
                w.soon(f"{name} repaired", 6 * HOUR)
    for gone in (0, 1):   # one of the two files is enough, whichever it is
        w = World(f"files-one-{gone}")
        w.limit()
        w.files()[gone].unlink()
        check(f"one file {gone}", w.run("--once", sources=[Level(BUSY)]) == ONCE)
    w = World("files-lock")   # a lock on the account is none on its files
    w.limit()
    w.files()[0].with_name("state.json.lock").write_text("1 x\n", encoding="utf-8")
    check("a lock", w.run("--once", sources=[Level(BUSY)]) == ONCE)
    w = World("files-record")   # the Manager's own record broken: it may run on any provider
    w.limit()
    w.run("--once")
    (w.home / "sessions" / "m.json").write_text("{", encoding="utf-8")
    w.settings(enabled=True, five_hour_limit=99)
    w.clock.t += 1
    check("over", w.use(95, RESET)["suspension"] is None)
    check("a broken record", w.run("--once", sources=[Level(BUSY)]) == ONCE)
    w = World("files-norecord", **SIMULATED)   # gone, it is a session of the provider the hold was on
    w.session("m", provider="simulated")
    w.use(20, RESET)
    w.use(95, RESET, "m", provider="simulated")
    w.run("--once")
    check("held on it", w.cursor()["usage"] == {"held": {"provider": "simulated", "account": "default"}}, w.cursor())
    (w.home / "sessions" / "m.json").unlink()
    check("a record gone", w.run("--once", sources=[Level(BUSY)]) == ONCE)


def settings():
    """Settings that cannot be used end no hold and start none; a guard that is off ends it, whatever its gate says."""
    w = World("settings")
    w.limit("m")
    w.run("--once")
    for text in ("{", '{"usage_guard": {"enabled": true, "five_hour_limit": 900}}', '{"usage_guard": 3}'):
        (w.home / "config.json").write_text(text, encoding="utf-8")
        check(f"settings {text}", w.run("--once", sources=[Level(BUSY)]) == ONCE)
    check("held", w.cursor()["usage"] == HELD, w.cursor())
    for name, end in (("off", lambda w: w.settings(enabled=False)), ("unset", lambda w: w.settings()),
                      ("removed", lambda w: (w.home / "config.json").unlink())):
        w = World(f"settings-{name}")
        w.limit()
        w.at(2 * HOUR, end, w)
        check(name, w.run(sources=[Level(BUSY)]) == SAID)
        w.soon(name, 2 * HOUR)
        check(f"{name} cursor", "usage" not in w.cursor(), w.cursor())
        check(f"{name} gate", json.loads(w.files()[1].read_text(encoding="utf-8"))["suspension"])
    w = World("settings-stale")   # switched off, and then broken: the gate on disk starts no hold
    w.limit()
    w.settings(enabled=False)
    level = Level(BUSY)
    check("off", w.run(sources=[level]) == SAID)
    (w.home / "config.json").write_text("{", encoding="utf-8")
    level.now.append(SOON)
    check("then broken", w.run("--resume", "--ack", 0, "--once", sources=[level]) == "WATCH 1 lane2:PING p1")
    check("not held", "usage" not in w.cursor(), w.cursor())
    w.settings(enabled=True, five_hour_limit=90)
    level.now.append(("lane3", "X", "y"))
    check("on again", w.run("--resume", "--ack", 1, "--once", sources=[level]) == ONCE and w.cursor()["usage"] == HELD)
    w = stopped_world("settings-disable")   # through the core: its sessions still get their ten minutes
    w.at(2 * HOUR, lambda: usage.set_config({"usage_guard.enabled": False}, w.clock.t, w.home))
    check("disable", w.run(sources=[Level(BUSY)]) == f"{SAID} · {W1}")
    w.soon("disable", 2 * HOUR + WAIT)
    w = World("settings-free")   # not held, settings broken, no suspension: as ever
    w.use(20, RESET, "m")
    (w.home / "config.json").write_text("{", encoding="utf-8")
    check("free", w.run("--once", sources=[Level(BUSY)]) == SAID)


def accounts():
    """The Manager's own account decides, on whichever provider."""
    w = World("accounts-lane", **SIMULATED)      # a lane's provider is suspended, the Manager's is not
    w.session("w1", "1", provider="simulated")
    w.use(20, RESET, "m")
    w.use(95, RESET, "w1", provider="simulated")
    check("a lane's suspension", w.run("--once", sources=[Level(BUSY)]) == SAID)
    w = World("accounts-manager", **SIMULATED)   # the Manager runs on the other provider
    w.session("m", provider="simulated")
    w.use(20, RESET)
    w.use(95, RESET, "m", provider="simulated")
    check("another provider", w.run("--once", sources=[Level(BUSY)]) == ONCE)
    w = World("accounts-two")                    # two accounts: the one it last published on
    w.use(95, RESET, account="b")
    w.clock.t += 1
    w.use(20, RESET, "m", account="a")
    check("the other account", w.run("--once", sources=[Level(BUSY)]) == SAID)
    w = World("accounts-unknown")                # two accounts, and nobody knows which: no hold
    w.use(95, RESET, account="b")
    w.use(20, RESET, account="a")
    check("not known", w.run("--once", sources=[Level(BUSY)]) == SAID)
    w = World("accounts-moved")
    w.use(20, RESET, "m", account="b")           # it was on b once
    w.clock.t += 60
    w.use(95, RESET, "m", account="a")
    a = usage.account_id("a")
    check("on a", w.run("--once") == ONCE and w.cursor()["usage"]["held"]["account"] == a, w.cursor())
    keep = [p.read_text(encoding="utf-8") for p in w.files(a)]
    for harm in ("broken", "missing"):           # a's files gone, it would seem to run on b
        for p in w.files(a):
            p.write_text("{", encoding="utf-8") if harm == "broken" else p.unlink()
        check(f"a {harm}", w.run("--once", sources=[Level(BUSY)]) == ONCE)
        said = f"files of claude/{a} " + ("cannot be used" if harm == "broken" else "are missing")
        check(f"a {harm}, said", said in w.err.getvalue(), w.err.getvalue())
    for p, text in zip(w.files(a), keep):
        p.write_text(text, encoding="utf-8")
    w.at(200, w.use, 20, RESET, "m", account="b")   # it does run on b now
    check("moved to b", w.run(sources=[Level(BUSY)]) == SAID)
    w.soon("moved to b", 200)
    w = World("accounts-unread")                 # a's files gone, it would seem to run on b, suspended
    w.use(95, 9 * HOUR, "m", account="b")
    w.clock.t += 60
    w.use(20, RESET, "m", account="a")
    w.files(a)[0].write_text("{", encoding="utf-8")
    w.files(a)[1].write_text("{", encoding="utf-8")
    check("not on b", w.run("--once", sources=[Level(BUSY)]) == SAID)
    w = World("accounts-second")                 # its account ended; a second one appeared meanwhile
    w.limit()
    w.run("--once")
    w.use(20, RESET, account="b")
    w.at(END, w.use, 3, 6 * HOUR)
    check("ended all the same", w.run(sources=[Level(BUSY)]) == SAID)
    w.soon("ended all the same", END)


def hold():
    """Hours of a hold with a re-arm in it: no line, no END hours, no write per poll; then one batch."""
    w = World("hold")
    level, gone, tail = Level(), Level(), Tail()
    everything = [level, gone, tail]
    w.at(0, w.limit)
    w.at(600, level.now.append, BUSY)
    w.at(700, gone.now.append, ("lane3", "BLOCKED", "k3"))
    w.at(900, tail.lines.append, SOON)
    saves, real = [], m.Cursor.save
    m.Cursor.save = lambda self: saves.append(1) or real(self)
    w.clock.t -= 60
    line = w.run("--hours", 0.2, sources=everything, until=2000)   # --hours is up twice
    m.Cursor.save = real
    check("the first watch", line == STOPPED and level.polls > 60, (line, level.polls))
    check("few writes", len(saves) <= 6, len(saves))
    check("the hold is kept", w.cursor()["usage"] == HELD, w.cursor())
    check("the occurrence waits", w.cursor()["carry"] == [list(SOON)], w.cursor())
    check("nothing logged", not w.logged())
    w.at(2500, setattr, level, "fail", True)     # a source fails for a while: tried again
    w.at(2550, tail.lines.append, ("lane2", "PING", "p2"))
    w.at(2900, setattr, level, "fail", False)
    w.at(3000, gone.now.clear)                   # it came and went
    w.at(END, w.reset)
    line = w.run("--resume", "--hours", 0.2, sources=everything)
    parts = m.parse_batch(line.removeprefix("WATCH 0 "))
    check("one batch", sorted(parts) == [BUSY, SOON, ("lane2", "PING", "p2")], line)
    w.soon("one batch", END)
    check("nothing kept", "usage" not in w.cursor() and w.cursor()["carry"] == [], w.cursor())
    check("a failure is said once", w.err.getvalue().count("a source failed") == 1, w.err.getvalue())
    w.at(w.now + 5, setattr, level, "fail", True)   # out of the hold an error ends the watch, as ever
    check("an error after it", w.run("--resume", "--ack", 0, sources=everything).startswith("ERROR unreadable"))
    w = World("hold-unwritten")   # the cursor cannot be written during it: no line either, tried again
    w.limit()
    tail, tries = Tail(), []
    w.at(100, tail.lines.append, SOON)

    def busy(self):
        if self.data["carry"] and len(tries) < 5:
            tries.append(1)
            raise PermissionError("held open")
        real(self)
    m.Cursor.save = busy
    try:
        check("unwritten", w.run(sources=[tail], until=1000) == STOPPED and len(tries) == 5, tries)
    finally:
        m.Cursor.save = real
    check("written later", w.cursor()["carry"] == [list(SOON)] and w.cursor()["sources"]["tail"] == {"read": 1})
    w = World("hold-told")   # told before the hold: not again after it, failures in between included
    level = Level(BUSY)
    check("told", w.run(sources=[level]) == SAID)
    w.at(60, w.limit)
    w.at(120, setattr, level, "fail", True)
    w.at(400, setattr, level, "fail", False)
    w.at(END, w.reset)
    check("not again", w.run("--resume", "--ack", 0, sources=[level], until=2 * HOUR) == STOPPED)


def ends():
    """`stopped`, `once` and `closed` end a held watch; --hours counts again after the hold."""
    w = World("ends")
    w.limit()
    check("once", w.run("--once", sources=[Level(BUSY)]) == ONCE)
    check("stopped", w.run(until=100, sources=[Level(BUSY)]) == STOPPED)
    w.at(200, (w.task / "task.json").write_text, '{"status": "closed"}')
    check("closed", w.run(sources=[Level(BUSY)]) == "WATCH END closed")
    w = World("ends-hours")   # the limit is reached between two polls, just before --hours is up
    w.at(35, w.limit)
    w.at(END, w.reset)
    line = w.run("--hours", 40 / HOUR, "--every", 45, sources=[Level()])
    check("hours", line == "WATCH END hours 0.0111111" and w.now >= END, (line, w.now))
    w = World("ends-batch")   # --hours is up between the end and the poll that sees it
    w.limit()
    w.at(END, w.reset)
    line = w.run("--hours", (END + 1) / HOUR, "--every", 45, sources=[Level(BUSY)])
    check("a batch, not END hours", line == SAID, line)


def pending():
    """A notification from before the hold goes out when it ends, unchanged, before anything else."""
    w = World("pending")
    w.session("m", task=None, role="manager")   # the watcher's own session is this task's all the same
    level = Level(BUSY)
    check("before", w.run(sources=[level]) == SAID)
    check("again", w.run("--resume", sources=[level]) == SAID)
    w.limit("m")
    level.now.append(("lane2", "BLOCKED", "k2"))
    everything = [level, Tail(SOON)]
    check("once", w.run("--resume", "--once", sources=everything) == ONCE)
    check("held", w.run("--resume", "--hours", 0.1, sources=everything, until=2000) == STOPPED)
    check("still pending", w.cursor()["pending"] == {"seq": 0, "batch": "lane1:READY k1"}, w.cursor())
    w.at(END, w.reset)
    check("first", w.run("--resume", sources=everything) == SAID)
    w.soon("first", END)
    line = w.run("--resume", "--ack", 0, sources=everything)
    check("then the rest", line == "WATCH 1 lane2:BLOCKED k2 · lane2:PING p1 · usage:USAGE-RESUME m", line)
    w.soon("then the rest", END + WAIT)
    w = World("pending-ack")   # acknowledged during the hold
    w.run(sources=[Level(BUSY)])
    w.limit()
    w.at(END, w.reset)
    check("acked", w.run("--resume", "--ack", 0, sources=[Level(BUSY, ("lane2", "X", "y"))]) == "WATCH 1 lane2:X y")


def alone():
    """The end by itself is no event."""
    w = World("alone")
    w.at(10, w.limit)
    w.at(END, w.reset)
    check("no line", w.run(sources=[Level()], until=5 * HOUR) == STOPPED)
    check("nothing kept", not w.logged() and "usage" not in w.cursor(), w.cursor())
    w = World("alone-nobody")   # nor with sessions that need nothing: ended, paused by hand, at work
    for n in (1, 2, 3):
        w.session(f"w{n}", str(n))
        w.lane(n, paused="yes" if n == 2 else "no")
    w.limit("w1", "w2", "w3")
    w.at(END, w.reset)
    w.at(END + 60, w.session, "w1", "1", ended=usage.iso(T0 + END))
    w.at(END + 60, w.use, 4, 6 * HOUR, "w3", worked=usage.iso(T0 + END + 60))
    check("nobody", w.run(sources=[Level()], until=5 * HOUR) == STOPPED)
    left = usage.read_state("claude", "default", w.home)[0]["resume"]["sessions"]
    why = {i: e["outcome"] for i, e in left.items()}
    check("left alone", why == {"w1": "ended", "w2": "paused", "w3": "worked"}, why)


def mods():
    """Sessions that come back by themselves: the batch waits for the last of them, and names none."""
    w = World("mods")
    w.session("w1", "1")
    w.limit("m", "w1")
    w.at(END, w.reset)
    w.at(END + 120, w.mod, "m")
    w.at(END + 240, w.mod, "w1")
    check("events only", w.run(sources=[Level(BUSY)]) == SAID)
    w.soon("after the last", END + 240)
    check("theirs", w.sent() == [("m", "mod"), ("w1", "mod")], w.sent())


def resume():
    """Nobody resumes them: ten minutes after the end, this task's sessions, each on its lane, once."""
    w = World("resume")
    for sid, lane, more in (("w1", "1", {}), ("w2", "2", {}), ("w3", "x3", {}), ("o1", "1", {"task": "t2"}),
                            ("o2", "1", {"repo": "o/q"})):
        w.session(sid, lane, **more)
    w.lane(2, paused="yes")
    w.limit("m", "w1", "w2", "w3", "o1", "o2")
    w.at(END, w.reset)
    line = w.run(sources=[Level(BUSY)])
    check("one batch", line == f"{SAID} · {W1} · usage:USAGE-RESUME m · usage:USAGE-RESUME w3", line)
    w.soon("one batch", END + WAIT)
    check("its own holder", w.sent() == [(s, "lipok-watch t1.m") for s in ("m", "w1", "w3")], w.sent())
    left = usage.read_gate("claude", w.clock.t, home=w.home)["resume"]["pending"]
    check("the others' stay", left == ["o1", "o2"], left)
    check("once", w.run("--resume", "--ack", 0, sources=[Level(BUSY)], until=5 * HOUR) == STOPPED)
    check("sent once", len(w.sent()) == 3, w.sent())
    w = ended_world("resume-late")   # a Manager that armed only after the end, and never held
    check("a while after", w.run(sources=[Level()]) == f"WATCH 0 {W1}")
    w.soon("a while after", END + WAIT)
    w = stopped_world("resume-rearm")   # an end nobody watched: the time counts from ended_at
    w.run("--once")
    w.clock.t = T0 + END
    w.reset()
    w.clock.t += 2 * HOUR
    check("at once", w.run("--once", sources=[Level(BUSY)]) == f"{SAID} · {W1}")
    w = stopped_world("resume-between")   # stopped within the ten minutes: goes on from there
    w.at(END, w.reset)
    check("stopped", w.run(sources=[Level(BUSY)], until=END + 200) == STOPPED)
    check("ended is kept", w.cursor()["usage"] == {"ended": T0 + END}, w.cursor())
    check("goes on", w.run(sources=[Level(BUSY)]) == f"{SAID} · {W1}")
    w.soon("goes on", END + WAIT)
    w = stopped_world("resume-again")   # the next limit comes first: held again, counted anew
    w.at(END, w.reset)
    w.at(END + 300, w.use, 96, 6 * HOUR)
    w.at(END + 400, lambda: check("held again", w.cursor()["usage"] == HELD, w.cursor()))
    w.at(6 * HOUR + 300, w.use, 3, 12 * HOUR)
    check("again", w.run(sources=[Level(BUSY)]) == f"{SAID} · {W1}")
    w.soon("again", 6 * HOUR + 300 + WAIT)
    w = stopped_world("resume-ahead")   # an end written by a clock that is ahead: from when it was read
    w.clock.t = T0 + END + 5 * HOUR
    w.use(3, 12 * HOUR)
    w.clock.t = T0 + END
    w.at(END + 300, w.use, 4, 12 * HOUR)   # the files change, the end in them does not
    check("ahead", w.run(sources=[Level()]) == f"WATCH 0 {W1}")
    w.soon("ahead", END + WAIT)
    w = stopped_world("resume-blind")   # and when that stays so, the batch still goes out in time
    w.use(20, RESET, provider="simulated")
    w.run("--once")
    w.clock.t = T0 + END
    w.reset()
    w.mod("w1")
    for p in (w.home / "usage" / "simulated" / "default").glob("*.json"):
        p.write_text("{", encoding="utf-8")
    w.clock.t += 400
    check("blind", w.run(sources=[Level(BUSY)], until=5 * HOUR) == SAID)
    w.soon("blind", END + WAIT)
    check("said", "simulated/default cannot be used" in w.err.getvalue(), w.err.getvalue())
    w = stopped_world("resume-unread")   # who is left cannot be read for a while: that is not nobody
    w.at(END, w.reset)
    keep = []

    def harm():
        for p in w.files():
            keep.append((p, p.read_text(encoding="utf-8")))
            p.write_text("{", encoding="utf-8")
    w.at(END + 60, harm)
    w.at(END + 300, lambda: [p.write_text(text, encoding="utf-8") for p, text in keep])
    check("unread", w.run(sources=[Level(BUSY)]) == f"{SAID} · {W1}")
    w.soon("unread", END + WAIT)


def other():
    """A lane of another provider is resumed the same way, whether or not the Manager was held."""
    def world(name):
        w = World(name, **SIMULATED)
        w.session("w1", "1", provider="simulated")
        w.use(95, RESET, "w1", provider="simulated")
        w.stops("w1", "simulated")
        w.at(END, w.use, 3, 6 * HOUR, provider="simulated")
        return w
    w = world("other")
    w.use(20, RESET, "m")
    check("resumed", w.run(sources=[Level()]) == f"WATCH 0 {W1}")
    w.soon("resumed", END + WAIT)
    w = world("other-held")   # due while the Manager is held: not used up before it can be told
    w.at(RESET, w.use, 95, 3 * HOUR, "m")
    w.at(3 * HOUR, lambda: check("not yet", w.sent("simulated") == []))
    w.at(3 * HOUR + 300, w.reset)
    check("with the hold's end", w.run(sources=[Level()]) == f"WATCH 0 {W1}")
    w.soon("with the hold's end", 3 * HOUR + 300)


def claims():
    """`claimed`, `locked` and a session that must wait."""
    w = stopped_world("claims")
    w.at(END, w.reset)
    w.at(END + 590, w.mod)
    check("claimed", w.run(sources=[Level()]) == f"WATCH 0 {W1}")
    w.soon("claimed", END + 710)
    w = stopped_world("claims-events")   # what was held does not wait for the other's claim
    w.at(END, w.reset)
    w.at(END + 590, w.mod)
    check("events", w.run(sources=[Level(BUSY)]) == SAID)
    w.soon("events", END + WAIT)
    w = stopped_world("claims-locked")
    lock = w.files()[0].with_name("state.json.lock")
    w.at(END, w.reset)
    w.at(END + 590, lock.write_text, "1 x\n")
    w.at(END + WAIT + 35, lock.unlink)
    check("locked", w.run(sources=[Level()]) == f"WATCH 0 {W1}")
    w.soon("locked", END + WAIT + 35)
    w = stopped_world("claims-take-locked")   # only `take` meets this lock
    lock = w.files()[0].parent.parent / "resume.lock"
    w.at(END, w.reset)
    w.at(END + 590, lock.write_text, "1 x\n")
    w.at(END + WAIT + 35, lock.unlink)
    check("take locked", w.run(sources=[Level()]) == f"WATCH 0 {W1}")
    w.soon("take locked", END + WAIT + 35)
    w = World("claims-lock-once")   # each `take` waits for the lock: one is enough
    for n in (1, 2, 3):
        w.session(f"w{n}", str(n))
    w.limit("w1", "w2", "w3")
    w.clock.t = T0 + END
    w.reset()
    w.clock.t += WAIT
    lock = w.files()[0].parent.parent / "resume.lock"
    lock.write_text("1 x\n", encoding="utf-8")
    asked, real = [], usage.answer
    usage.answer = lambda *args: asked.append(args[0]) or real(*args)
    try:
        check("one take", w.run("--once") == ONCE and asked == ["claim", "take"], asked)
    finally:
        usage.answer = real
    lock.unlink()
    check("then all", w.run("--once") == f"WATCH 0 {W1} · lane2:USAGE-RESUME w2 · lane3:USAGE-RESUME w3")
    os.environ["LIPOK_WATCH_COALESCE_S"] = "5"   # taken, it is told at once: no hold comes in between
    w = ended_world("claims-told")
    w.clock.t += WAIT
    w.at(END + WAIT + 2, w.use, 96, 6 * HOUR)
    check("at once", w.run(sources=[Level()], until=END + WAIT + 100) == f"WATCH 0 {W1}")
    os.environ["LIPOK_WATCH_COALESCE_S"] = "0"
    # it runs on another account that is suspended now: asked now and then, told when it may go on
    w = World("claims-blocked")
    w.session("w1", "1")
    w.use(20, RESET, "m", account="a")
    w.use(95, RESET, "w1", account="a")
    a, b = usage.account_id("a"), usage.account_id("b")
    w.stops("w1", account=a)
    w.at(100, w.use, 95, 5 * HOUR, "w1", account="b")
    w.at(END, w.use, 3, 6 * HOUR, "m", account="a")
    w.at(5 * HOUR + 300, w.use, 3, 10 * HOUR, account="b")
    asked, real = [], usage.answer
    usage.answer = lambda *args: asked.append(args[0]) or real(*args)
    try:
        line = w.run(sources=[Level()])
    finally:
        usage.answer = real
    check("blocked, then told", line == f"WATCH 0 {W1}", line)
    w.soon("blocked, then told", 5 * HOUR + 300, polls=11)
    check("asked every five minutes", 40 <= asked.count("claim") <= 50, asked.count("claim"))
    check("once", w.sent(account=a) == [("w1", "lipok-watch t1.m")] and not w.sent(account=b))


def crashes():
    """A process that dies around `take`: every session is told once, and none twice."""
    want = f"WATCH 0 {W1} · lane2:USAGE-RESUME w2"
    for point in ("after-intent", "after-take", "after-taken", "before-emit", "after-emit", "after-cursor",
                  "after-print"):
        w = World(f"crash-{point}")
        w.session("w1", "1")
        w.session("w2", "2")
        w.limit("w1", "w2")
        w.clock.t = T0 + END
        w.reset()
        code, out = child(w, END + WAIT, crash=point)
        check(f"{point} dies", code == 70 and out in ("", want), (code, out))
        code, line = child(w, END + WAIT + 1)
        check(f"{point} told", line == want, line)
        check(f"{point} sent once", [s for s, _ in w.sent()] == ["w1", "w2"], w.sent())
        code, line = child(w, END + WAIT + 2, "--resume", "--ack", "0")
        check(f"{point} not again", line == ONCE, line)
        check(f"{point} nothing kept", "usage" not in w.cursor() and w.cursor()["carry"] == [], w.cursor())

    def dead(name, point):
        w = ended_world(name)
        check(name, child(w, END + WAIT, crash=point)[0] == 70)
        check(f"{name} intent", w.cursor()["usage"]["intents"][0]["session"] == "w1", w.cursor())
        w.clock.t = T0 + END + WAIT + 200
        return w
    w = dead("crash-history", "after-take")   # the core could not write the line that says it was sent
    w.files()[0].with_name("history.jsonl").unlink()
    check("by the state", w.run("--once") == f"WATCH 0 {W1}")
    w = dead("crash-other", "after-intent")   # it never took it, and somebody else has since
    w.mod("w1")
    check("not ours to tell", w.run("--once") == ONCE and "usage" not in w.cursor(), w.cursor())
    w = dead("crash-unread", "after-take")    # what would tell cannot be read: it waits
    real = usage.read_history

    def refuse(*args):
        raise PermissionError("held open")
    usage.read_history = refuse
    check("not yet", w.run("--once") == ONCE and w.cursor().get("usage", {}).get("intents"), w.cursor())
    usage.read_history = real
    check("then told", w.run("--once") == f"WATCH 0 {W1}")
    w = dead("crash-limit", "after-take")     # the next limit came first: told after it
    w.use(96, 6 * HOUR)
    w.at(6 * HOUR + 300, w.use, 3, 12 * HOUR)
    check("after the next hold", w.run(sources=[Level()]) == f"WATCH 0 {W1}")
    w.soon("after the next hold", 6 * HOUR + 300)
    w = ended_world("crash-failed")           # `take` fails after it marked the session: the next poll knows
    real = usage.answer

    def failing(command, *args):
        code, out = real(command, *args)
        return (1, {"ok": False, "reason": "failed", "detail": "x"}) if command == "take" else (code, out)
    usage.answer = failing
    try:
        check("failed", w.run(sources=[Level()]) == f"WATCH 0 {W1}")
    finally:
        usage.answer = real
    w = World("crash-accounts", **SIMULATED)   # the same with a second account due on that poll
    for sid, provider in (("w1", "claude"), ("w2", "simulated")):
        w.session(sid, sid[1:], provider=provider)
        w.use(95, RESET, sid, provider=provider)
        w.stops(sid, provider)
        w.at(END, w.use, 3, 6 * HOUR, provider=provider)
    failed = []

    def once(command, *args):
        code, out = real(command, *args)
        if command == "take" and not failed:
            failed.append(1)
            return 1, {"ok": False, "reason": "failed", "detail": "x"}
        return code, out
    usage.answer = once
    try:
        lines = [w.run(sources=[Level()]), w.run("--resume", "--ack", 0, sources=[Level()], until=5 * HOUR)]
    finally:
        usage.answer = real
    told = sorted(p[2] for line in lines if line != STOPPED for p in m.parse_batch(line.split(" ", 2)[2]))
    check("both told once", failed and told == ["w1", "w2"], lines)
    for then in ("plain", "limit", "unread"):           # told, but no write of the cursor since `take` worked
        w = ended_world(f"crash-disk-{then}")
        w.clock.t += WAIT
        real = m.Cursor.save

        def lost(self):
            if self.data["carry"] or self.data["pending"]:
                raise PermissionError("held open")
            real(self)
        m.Cursor.save = lost
        try:
            check("told", w.run("--once") == f"WATCH 0 {W1}")
        finally:
            m.Cursor.save = real
        check("the intent stands", w.cursor()["usage"]["intents"], w.cursor())
        if then == "unread":   # nor when the history cannot be read at first
            history = usage.read_history
            usage.read_history = refuse
            w.at(w.now + 100, setattr, usage, "read_history", history)
        if then == "limit":
            w.use(96, 6 * HOUR)
            w.at(6 * HOUR + 300, w.use, 3, 12 * HOUR)
        line = w.run("--resume", "--ack", 0, sources=[Level()], until=9 * HOUR)
        check(f"not told again, {then}", line == STOPPED and "usage" not in w.cursor(), (line, w.cursor()))
    w = ended_world("crash-unsaved")          # the cursor cannot take the intent: nothing is taken either
    w.clock.t += WAIT
    real = m.Cursor.save

    def full(self):
        if self.data.get("usage", {}).get("intents"):
            raise PermissionError("full")
        real(self)
    m.Cursor.save = full
    check("not saved", w.run("--once") == ONCE and w.sent() == [], w.sent())
    m.Cursor.save = real
    check("later", w.run("--once") == f"WATCH 0 {W1}")


def repeat():
    """The same session resumed again after the next suspension is news again."""
    w = stopped_world("repeat")
    w.at(END, w.reset)
    check("first", w.run() == f"WATCH 0 {W1}")
    w.clock.t += 60
    w.use(96, 6 * HOUR)
    w.stops("w1")
    w.clock.t = T0 + 6 * HOUR + 300
    w.use(3, 12 * HOUR)
    w.clock.t += WAIT   # nobody has watched since: its pair is still notified
    check("still notified", w.cursor()["notified"] == {"lane1": [["USAGE-RESUME", "w1"]]}, w.cursor())
    check("second", w.run("--resume", "--ack", 0) == f"WATCH 1 {W1}")


def two():
    """Two watchers: of two tasks on one account, and of one task under two Managers at the same time."""
    w = World("two-tasks")
    (w.task.parent / "t2").mkdir()
    w.session("w1", "1")
    w.session("n", task="t2", role="manager")
    w.session("v1", "1", task="t2")
    w.limit("w1", "v1")
    w.clock.t = T0 + END
    w.reset()
    check("t1", w.run() == f"WATCH 0 {W1}")
    w.soon("t1", END + WAIT)
    line = w.run(session="n", task="t2")   # the first one's claim is still there
    check("t2", line == "WATCH 0 lane1:USAGE-RESUME v1", line)
    w.soon("t2", END + WAIT + 120, polls=2)
    for turn in range(3):
        w = World(f"two-managers-{turn}")
        lanes = [f"w{n}" for n in range(1, 7)]
        for sid in lanes:
            w.session(sid, sid[1:])
        w.limit(*lanes)
        w.clock.t = T0 + END
        w.reset()
        told = []
        for p in [start(w, END + WAIT, s) for s in ("m", "m2")]:
            out, err = p.communicate(timeout=120)
            check("no fault", b"Traceback" not in err, err)
            told += [part[2] for part in m.parse_batch(out.decode("utf-8").strip().split(" ", 2)[2])]
        check(f"each once {turn}", sorted(told) == lanes, told)
        check(f"sent once {turn}", sorted(s for s, _ in w.sent()) == lanes, w.sent())


def alarms():
    """SESSION-QUIET and STALL-QUIET count from the end of the suspension of the lane's own account."""
    def world(name):
        w = World(name, **SIMULATED)
        projects = SCRATCH / name / "projects"
        os.environ["LIPOK_PROJECTS_DIR"] = str(projects)
        for n, provider in ((1, None), (2, "simulated")):
            path = projects / f"wk{n}" / f"s{n}.jsonl"
            path.parent.mkdir(parents=True)
            path.write_text('{"type":"user","message":{"content":"x"}}\n', encoding="utf-8")
            os.utime(path, (T0, T0))
            w.session(f"w{n}", str(n), provider=provider)
            w.lane(n, worker=f"w{n}", worker_dir=f"wk{n}", chunk_status="WORKING", progress_line=usage.iso(T0))
        w.source = m.LocalSource(w.home, "o/r", "t1")
        check("armed", w.source.poll(T0) == [])   # both are watched from T0 on
        return w

    def told(w, offset):
        return [e[:2] for e in w.source.poll(T0 + offset)]
    quiet, stall = ("lane1", "SESSION-QUIET"), ("lane1", "STALL-QUIET")
    quiet2, stall2 = ("lane2", "SESSION-QUIET"), ("lane2", "STALL-QUIET")
    w = world("alarms-none")   # nothing was ever suspended: as ever
    check("before 20 min", told(w, 1199) == [])
    check("20 min", told(w, 1200) == [quiet, quiet2])
    check("3 h", told(w, 3 * HOUR) == [quiet, quiet2])
    check("past 3 h", told(w, 3 * HOUR + 1) == [quiet, stall, quiet2, stall2])
    w = world("alarms")        # the Manager's account and lane 1's; lane 2's was never suspended
    w.use(20, RESET, "w2", provider="simulated")
    w.limit()
    five = 5 * HOUR
    w.clock.t = T0 + five
    w.use(3, 9 * HOUR)
    check("right after the end", told(w, five) == [quiet2, stall2], told(w, five))
    check("before 20 min after it", told(w, five + 1199) == [quiet2, stall2])
    check("20 min after it", told(w, five + 1200) == [quiet, quiet2, stall2])
    check("3 h after it", told(w, five + 3 * HOUR) == [quiet, quiet2, stall2])
    check("past 3 h after it", told(w, five + 3 * HOUR + 1) == [quiet, stall, quiet2, stall2])
    refs = [e[2] for e in w.source.poll(T0 + five + 3 * HOUR + 1) if e[0] == "lane1"]
    check("their refs", refs == [f"s1@{T0 + five}", usage.iso(T0)], refs)
    p = SCRATCH / "alarms" / "projects" / "wk1" / "s1.jsonl"   # a write after the end counts, as ever
    os.utime(p, (T0 + five + 600, T0 + five + 600))
    check("a write after it", told(w, five + 1799) == [quiet2, stall2] and quiet in told(w, five + 1800))
    w = world("alarms-lane")   # the lane's own account ends later than the Manager's
    w.limit()
    w.use(95, RESET, "w2", provider="simulated")
    w.clock.t = T0 + END
    w.reset()
    w.clock.t = T0 + 2 * HOUR
    w.use(3, 9 * HOUR, provider="simulated")
    check("each its own", told(w, 2 * HOUR) == [quiet], told(w, 2 * HOUR))
    check("each its own, later", told(w, 2 * HOUR + 1200) == [quiet, quiet2])
    w = world("alarms-next")   # the next suspension of the account: its last end still counts
    w.limit()
    w.clock.t = T0 + END
    w.reset()
    w.clock.t += 60
    w.use(96, 6 * HOUR)
    check("suspended again", quiet not in told(w, END + 120) and quiet in told(w, END + 1200))
    refs = [w.source.poll(T0 + END + 1300), m.LocalSource(w.home, "o/r", "t1").poll(T0 + END + 1300)]
    refs = [e[2] for r in refs for e in r if e[:2] == quiet]
    check("the same ref, a new watch too", refs[0] == f"s1@{T0 + END}" and len(set(refs)) == 1, refs)
    w = world("alarms-unknown")   # two accounts, and the worker never published: no clock of theirs
    w.use(95, RESET, account="a")
    w.use(20, RESET, account="b")
    w.clock.t = T0 + END
    w.use(3, 6 * HOUR, account="a")
    check("not known", told(w, END) == [quiet, quiet2], told(w, END))
    w = world("alarms-kept")   # what was read before a file broke still counts
    w.limit()
    w.clock.t = T0 + five
    w.use(3, 9 * HOUR)
    check("read", quiet not in told(w, five))
    for p in w.files():
        p.write_text("{", encoding="utf-8")
        check(f"{p.name} broken", quiet not in told(w, five + 60) and quiet in told(w, five + 1200))
    w = world("alarms-restored")   # the core writes a broken state.json anew, without its last end
    w.limit()
    w.clock.t = T0 + five
    w.use(3, 9 * HOUR)
    w.files()[0].write_text("{", encoding="utf-8")
    w.clock.t += 60
    w.use(4, 9 * HOUR)
    state = json.loads(w.files()[0].read_text(encoding="utf-8"))
    check("restored", state["resume"] is None and state["suspension"] is None, state)
    check("its end by the history", quiet not in told(w, five + 120) and quiet in told(w, five + 1200))
    w = world("alarms-missed")   # a whole suspension passed between two looks, and the next has begun
    w.limit()
    w.clock.t = T0 + END
    w.reset()
    check("the first end", quiet in told(w, END + 1200))
    for start, resets, end in ((2 * HOUR, 3 * HOUR, 3 * HOUR + 300), (3 * HOUR + 400, 9 * HOUR, None)):
        w.clock.t = T0 + start
        w.use(96, resets)
        if end:
            w.clock.t = T0 + end
            w.use(3, 9 * HOUR)
    check("the last end", quiet not in told(w, 3 * HOUR + 500) and quiet in told(w, 3 * HOUR + 1500))


def cost():
    """The files are read when one changed, not on every poll, and a held batch coalesces nothing."""
    w = World("cost")
    w.limit()
    real, reads, level = usage.read_gate, [], Level(BUSY)
    usage.read_gate = lambda *a, **k: reads.append(1) or real(*a, **k)
    os.environ["LIPOK_WATCH_COALESCE_S"] = "5"
    try:
        w.at(1500, w.session, "m", role="manager")
        w.at(2000, w.use, 96, RESET)
        w.run(sources=[level], until=3000)
    finally:
        usage.read_gate = real
        os.environ["LIPOK_WATCH_COALESCE_S"] = "0"
    check("polls", 95 <= level.polls <= 105, level.polls)
    check("two reads", len(reads) == 2, len(reads))


def cursor():
    """A cursor whose `usage` is not one is a broken cursor."""
    w = World("cursor")
    w.limit()
    w.run("--once")
    path = w.home / "watchers" / "o-r.t1.m.cursor"
    good = w.cursor()
    intent = {k: "x" for k in ("provider", "account", "suspension", "session", "subject", "at")}
    for bad in (3, {"held": "x"}, {"held": {"provider": "claude"}}, {"ended": "x"}, {"intents": {}},
                {"intents": [{**intent, "at": None}]}, {"intents": [{**intent, "session": "a b"}]}):
        path.write_text(json.dumps({**good, "usage": bad}), encoding="utf-8")
        line = w.run("--once")
        check(f"broken {bad}", line.startswith("ERROR cursor-broken "), line)
    path.write_text(json.dumps(good), encoding="utf-8")
    check("good", w.run("--once") == ONCE)


def faults():
    """A guard that cannot be loaded never ends the watch, and ends no hold."""
    w = World("faults")
    w.use(20, RESET, "m")
    without = SCRATCH / "faults" / "without"
    without.mkdir()
    for held in (False, True):
        if held:
            w.clock.t += 1
            w.limit()
            w.run("--resume", "--ack", 0, "--once")
        keep, m.__file__ = m.__file__, str(without / "lipok_watch.py")   # _load reads its folder from here
        loaded = sys.modules.pop("lipok_usage")
        try:
            line = w.run("--once", sources=[Level(BUSY)])
        finally:
            m.__file__ = keep
            sys.modules["lipok_usage"] = loaded
        check(f"no module, held={held}", line == (ONCE if held else SAID), line)
        err = w.err.getvalue()
        check("said", "WATCH usage-guard: " in err and "lipok_usage.py" in err, err)


def whole():
    """From the limit to one wake: two lanes and the Manager stop, a lane's DECISION comes in between,
    one lane is paused by hand; after it no alarm for the hours spent waiting."""
    w = World("whole")
    projects = SCRATCH / "whole" / "projects"
    os.environ["LIPOK_PROJECTS_DIR"] = str(projects)

    def lane(n, status="WORKING", paused="no"):
        ls = w.task / "chunks" / f"K{n}" / "lane-state.md"
        ls.parent.mkdir(parents=True, exist_ok=True)
        ls.write_text(f"key: t1/L{n}/K{n}/x#1\nattempt: 1\nstatus: {status}\npr: none\nreport: none\n",
                      encoding="utf-8")
        os.utime(ls, (w.clock.t, w.clock.t))
        w.lane(n, worker=f"w{n}", worker_dir=f"wk{n}", chunk_status="WORKING", lane_state=ls.as_posix(),
               progress_line=usage.iso(T0 - 600), paused=paused)
    w.clock.t = T0 - 600
    for n in (1, 2):
        path = projects / f"wk{n}" / f"s{n}.jsonl"
        path.parent.mkdir(parents=True)
        path.write_text('{"type":"user","message":{"content":"x"}}\n', encoding="utf-8")
        os.utime(path, (w.clock.t, w.clock.t))
        w.session(f"w{n}", str(n))
        lane(n)
    w.at(0, w.use, 95, 5 * HOUR, "m")
    for n, sid in enumerate(("m", "w1", "w2"), 1):
        w.at(10 * n, w.stops, sid)
    w.at(40, lane, 1, "DECISION")
    w.at(HOUR, lane, 2, "WORKING", "yes")
    for n in range(1, 60):                       # somebody goes on publishing all the time
        w.at(300 * n, w.use, 95, 5 * HOUR)
    w.at(5 * HOUR + 60, lambda: check("the delay", w.use(1, 10 * HOUR)["suspension"]))
    ended = 5 * HOUR + 360
    w.at(ended, w.use, 1, 10 * HOUR)
    line = w.run(sources=[m.LocalSource(w.home, "o/r", "t1")])
    check("one wake", line == f"WATCH 0 lane1:UNSEEN-DECISION t1/L1/K1/x#1 · {W1} · usage:USAGE-RESUME m", line)
    w.soon("one wake", ended + WAIT)
    line = w.run("--resume", "--ack", 0, sources=[m.LocalSource(w.home, "o/r", "t1")])
    check("then a session that stays silent", line.startswith("WATCH 1 lane1:SESSION-QUIET s1@"), line)
    w.soon("20 minutes after the end", ended + 1200)


def start(w, offset, session, *extra, crash=None):
    env = {**os.environ, "LIPOK_HOME": str(w.home)}
    env.pop("LIPOK_WATCH_CRASH", None)
    if crash:
        env["LIPOK_WATCH_CRASH"] = crash
    return subprocess.Popen([sys.executable, "-I", __file__, "child", str(MODULE), str(w.home), str(offset),
                             session, *extra], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, env=env)


def child(w, offset, *extra, crash=None):
    p = start(w, offset, "m", "--once", *extra, crash=crash)
    out, err = p.communicate(timeout=120)
    check("no fault", b"Traceback" not in err and b"usage-guard" not in err, err)
    return p.returncode, out.decode("utf-8").strip()


SCENES = {f.__name__: f for f in (absent, states, files, settings, accounts, hold, ends, pending, alone, mods,
                                  resume, other, claims, crashes, repeat, two, alarms, cost, cursor, faults, whole)}


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    if sys.argv[1] == "names":
        print("\n".join(SCENES))
        sys.exit(0)
    MODULE = pathlib.Path(sys.argv[2]).resolve()
    os.environ["LIPOK_WATCH_SAMPLE"] = os.environ["LIPOK_WATCH_COALESCE_S"] = "0"
    m = load(MODULE)
    st, usage = m._load("lipok_state"), m._load("lipok_usage")
    m._load("lipok_runner")
    if sys.argv[1] == "child":
        m.time = Clock(T0 + float(sys.argv[4]))

        def enough():   # one that is never told anything ends by its own clock
            for record in pathlib.Path(sys.argv[3], "watchers").glob(f"*-{os.getpid()}.json"):
                record.with_suffix(".stop").touch()
        m.time.plan = [(m.time.t + 1000, enough)]
        sys.exit(m.main(["watch", "--repo", "o/r", "--task", "t1", "--session", *sys.argv[5:]], sources=[]))
    SCRATCH = pathlib.Path(sys.argv[3])
    for scene in sys.argv[4:]:
        SCENES[scene]()
    print(f"OK {checks}")
