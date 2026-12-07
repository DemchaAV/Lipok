#!/usr/bin/env bash
# Tests for lipok_state.py, the read side of the execution state (docs/state/schema.md): the
# fixtures under tests/fixtures/state load as the schema says; a torn last line, invalid lines,
# unknown fields and records of other schemas are skipped and counted; replay is in file order,
# deterministic and byte-stable (two replays, a replay of a copied log and the committed
# plan.json agree); every rule of replay that ignores an event; sessions; paths under
# LIPOK_HOME; append_line's limits, a record appended onto a torn end read back from the glued
# line, and two processes appending 1000 lines each to one file with no line lost, torn or
# blank; the module loads alone under -I.
# The fixture log also holds events a writer refuses but replay applies (id `5` added after `3`,
# not the next free id; `item.blocked` on item 2 and `item.decision` on item 3.1 while they are
# `pending`): replay checks no writer rule, and these are not examples of legal transitions.
# Usage: bash tests/state.sh <path to lipok_state.py> <empty test dir>
# (on Windows the test dir in drive-letter form, `cygpath -m`)
set -u
PY="$1"; T="$2"
export LIPOK_HOME="$T/home"; mkdir -p "$LIPOK_HOME"   # never the real ~/.lipok
PASS=0; FAIL=0
t() { # t <name> <expected exit> <expected last line> -- cmd...
  local name="$1" ex="$2" last="$3"; shift 4
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" = "$ex" ] && [ "$(printf '%s\n' "$out" | tail -1 | tr -d '\r')" = "$last" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $name: rc=$rc out=$out"; fi
}
FX="$(cd "$(dirname "$0")/fixtures/state" && pwd)"
if command -v cygpath >/dev/null 2>&1; then FX=$(cygpath -m "$FX"); fi
LOG="$FX/home/projects/acme-widgets/tasks/t1/events.jsonl"
PLAN="$FX/home/projects/acme-widgets/tasks/t1/plan.json"
sums() { (cd "$FX" && find . -type f | LC_ALL=C sort | xargs cksum); }
FXSUM=$(sums)   # the fixtures, byte for byte, before any test reads them
mkdir -p "$T/alone" "$T/a b"
cp "$PY" "$T/alone/lipok_state.py"
S=(python -I "$T/alone/lipok_state.py")

# probe.py <module path> <check> [args]: loads the module by path, prints "OK <check>" or raises.
cat > "$T/probe.py" <<'PYEOF'
import importlib.util, json, os, shutil, subprocess, sys
path, check, args = sys.argv[1], sys.argv[2], sys.argv[3:]
spec = importlib.util.spec_from_file_location("lipok_state", path)
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)

def ev(event, **kw):
    rec = {"schema": 1, "ts": kw.pop("ts", "2026-12-01T00:00:00Z"), "event": event, "task": "t1",
           "session": "s1", "role": "manager"}
    rec.update(kw)
    return rec

BASE = [ev("item.added", id="1", title="One"), ev("item.added", id="2", title="Two", deps=["1"]),
        ev("item.added", id="2.1", title="Two one")]

def R(events):   # every log of these checks is task t1's
    return m.replay(events, "t1")

def write(p, lines):
    with open(p, "wb") as f:
        f.write(b"".join(l.encode("utf-8") + b"\n" for l in lines))

if check == "top-imports":
    # Windows-only modules and lipok.py only inside a function body: the module loads anywhere.
    import ast
    allowed = {"datetime", "json", "os", "pathlib", "re", "sys"}
    tree = ast.parse(open(path, encoding="utf-8").read())
    for node in tree.body:
        if isinstance(node, ast.Import):
            names = [a.name for a in node.names]
        elif isinstance(node, ast.ImportFrom):
            names = [node.module or ""]
        else:
            continue
        assert set(names) <= allowed, names
elif check == "fixture-events":
    recs, st = m.read_events(args[0])
    assert st == {"lines": 35, "records": 29, "blank": 1, "invalid": 1, "other_schema": 3, "torn": 1,
                  "glued": 0}, st
    assert all(m.is_schema1(r) for r in recs) and len(recs) == 29
    assert recs[0]["event"] == "task.created" and recs[-1]["event"] == "session.seen", recs[-1]
elif check == "fixture-plan":
    plan, why = m.load_plan(args[0])
    assert why is None, why
    assert [i["id"] for i in plan["items"]] == ["1", "2", "3", "3.1", "5"], plan["items"]
    st = {i["id"]: i["status"] for i in plan["items"]}
    assert st == {"1": "merged", "2": "working", "3": "pending", "3.1": "decision", "5": "dropped"}, st
    assert all(tuple(sorted(i)) == tuple(sorted(m.ITEM_KEYS)) for i in plan["items"])
    assert all(i["status"] in m.STATUSES for i in plan["items"])
    one = plan["items"][0]
    assert (one["pr"], one["sha"], one["owner"], one["chunk"], one["lane"]) == (41, "def5678", "local_wk1", "K1", "1"), one
    assert plan["items"][2]["deps"] == ["1", "2"] and plan["items"][3]["parent"] == "3"
    assert plan["items"][4]["added_by"] == "local_wk2"
    assert plan["chunks"] == {"K1": {"lane": "1", "status": "done"}}, plan["chunks"]
    assert (plan["events"], plan["applied"], plan["ignored"], plan["unknown"], plan["task"]) == (29, 17, 5, 1, "t1"), plan
    # the committed file is the canonical text of what it holds
    assert m.dump_plan(plan).encode("ascii") == open(args[0], "rb").read()
elif check == "unknown-fields":
    plain = BASE + [ev("item.started", id="1"), ev("item.ready", id="1", pr=3, sha="a1")]
    extra = [dict(r, zzz={"deep": [1, None]}, mood="x") for r in plain]
    assert m.dump_plan(R(plain)) == m.dump_plan(R(extra))
    # an unknown event name of a plan family is passed over: neither applied nor ignored
    p = R(BASE + [ev("item.archived", id="1"), ev("chunk.split", chunk="K1")])
    assert (p["applied"], p["ignored"], p["unknown"], p["events"]) == (3, 0, 2, 5), p
    # ... whatever task it names: "unknown" says what this reader cannot read, before any check
    p = R(BASE + [ev("item.archived", id="1", task="t2"), ev("chunk.split", task=None)])
    assert (p["applied"], p["ignored"], p["unknown"]) == (3, 0, 2), p
elif check == "other-schema":
    d = args[0]
    lines = [json.dumps(ev("item.added", id="1", title="A"))]
    for s in (2, 0, True, 1.0, "1", None):
        r = ev("item.added", id="9", title="X"); r["schema"] = s
        lines.append(json.dumps(r))
    r = ev("item.added", id="8", title="Y"); del r["schema"]; lines.append(json.dumps(r))
    write(os.path.join(d, "schemas.jsonl"), lines)
    recs, st = m.read_events(os.path.join(d, "schemas.jsonl"))
    assert [r["id"] for r in recs] == ["1"] and st["other_schema"] == 7 and st["invalid"] == 0, st
    for bad, why in (('{"schema": 1, "items": []}', "no events count"), ('{"schema": 1, "items": [], "events": true}', "no events count"),
                     ('{"schema": 1, "items": [], "events": -1}', "no events count"),
                     ('{"schema": 1, "items": [1], "events": 0}', "an item is not an object"),
                     ('{"schema": 1, "events": 0}', "no items list")):
        open(os.path.join(d, "p.json"), "w").write(bad)
        assert m.load_plan(os.path.join(d, "p.json")) == (None, why), bad
    for bad in ('{"schema": 2, "items": []}', '{"items": []}', '{"schema": true, "items": []}'):
        open(os.path.join(d, "p.json"), "w").write(bad)
        plan, why = m.load_plan(os.path.join(d, "p.json"))
        assert plan is None and why.startswith("schema "), why
elif check == "invalid-lines":
    d = args[0]
    good = json.dumps(ev("item.added", id="1", title="A"))
    lines = [good, "[1, 2]", '"text"', '{"schema": 1, "ts": "x"}', '{"schema": 1, "event": "a"}',
             '{"schema": 1, "ts": 5, "event": "a"}', '{"schema": 1, "ts": "x", "event": "a", "ts": "y"}',
             '{"schema": 1, "ts": "x", "event": "a", "n": NaN}', "[" * 100000, "   "]
    p = os.path.join(d, "invalid.jsonl")
    write(p, lines)
    with open(p, "ab") as f:
        f.write(b"\xff\xfe not utf-8\n")
    before = open(p, "rb").read()
    recs, st = m.read_events(p)
    assert len(recs) == 1 and st == {"lines": 11, "records": 1, "blank": 1, "invalid": 9,
                                     "other_schema": 0, "torn": 0, "glued": 0}, st
    assert open(p, "rb").read() == before   # a reader never writes
    assert m.read_events(os.path.join(d, "missing.jsonl")) == ([], {"lines": 0, "records": 0,
        "blank": 0, "invalid": 0, "other_schema": 0, "torn": 0, "glued": 0})
    # a line that ends in an object after a later "{" is glued; that object is read as a line
    q = os.path.join(d, "glued.jsonl")
    write(q, ['{"schema": 1, "ts": "x", "ev' + json.dumps(ev("item.added", id="1", title="A")),
              'junk {"schema": 1, "a": 1}', '{"cut": "{" ' + json.dumps(ev("item.added", id="2", title="{B}")),
              "{" * 9000 + json.dumps(ev("item.added", id="3", title="C")), '{"a": 1} [2]',
              '{"a": {"b": 1, ' + json.dumps(ev("item.added", id="4", title="D")),
              '{"cut' + '{ 	' + json.dumps(ev("item.added", id="5", title="E"))[1:]])
    recs, st = m.read_events(q)
    assert [r["id"] for r in recs] == ["1", "2", "4", "5"], recs
    assert st == {"lines": 7, "records": 4, "blank": 0, "invalid": 3, "other_schema": 0,
                  "torn": 0, "glued": 5}, st
elif check == "torn":
    d = args[0]
    p = os.path.join(d, "torn.jsonl")
    shutil.copyfile(args[1], p)
    recs, st = m.read_events(p)
    assert st["torn"] == 1 and len(recs) == 29, st
    # a whole JSON object without its newline is still torn: its writer did not finish
    q = os.path.join(d, "whole.jsonl")
    with open(q, "wb") as f:
        f.write((json.dumps(ev("item.added", id="1", title="A")) + "\n").encode())
        f.write(json.dumps(ev("item.added", id="2", title="B")).encode())
    recs, st = m.read_events(q)
    assert [r["id"] for r in recs] == ["1"] and st["torn"] == 1, st
    # ... the next append is glued onto it, and both whole objects are read back from that line
    size = os.path.getsize(q)
    m.append_line(q, json.dumps(ev("session.seen")))
    assert open(q, "rb").read()[size:size + 1] == b"{"   # append_line writes no repair newline
    recs, st = m.read_events(q)
    assert [r["event"] for r in recs] == ["item.added", "item.added", "session.seen"], recs
    assert st["torn"] == 0 and st["glued"] == 1 and st["lines"] == 2 and st["invalid"] == 0, st
    # a cut fragment is lost; the record glued onto it is read, and replay applies it
    m.append_line(p, json.dumps(ev("item.dropped", id="2")))
    recs, st = m.read_events(p)
    assert st["torn"] == 0 and st["glued"] == 1 and st["invalid"] == 1 and len(recs) == 30, st
    assert st["lines"] == 35 and st["blank"] == 1, st
    assert recs[-1]["event"] == "item.dropped" and R(recs)["items"][1]["status"] == "dropped"
    m.append_line(p, json.dumps(ev("item.dropped", id="3")))   # a whole end: a line of its own
    recs, st2 = m.read_events(p)
    assert st2["blank"] == 1 and st2["glued"] == 1 and st2["lines"] == 36 and len(recs) == 31, st2
elif check == "file-order":
    # file order, not ts: the later line wins although its ts is earlier
    a = BASE + [ev("item.ready", id="1", ts="2026-12-02T00:00:00Z"),
                ev("item.started", id="1", ts="2026-12-01T00:00:00Z")]
    assert R(a)["items"][0]["status"] == "working"
    b = BASE + [a[4], a[3]]
    assert R(b)["items"][0]["status"] == "ready"
elif check == "mapping":
    table = {"item.handed_out": "handed_out", "item.started": "working", "item.ready": "ready",
             "item.merged": "merged", "item.blocked": "blocked", "item.decision": "decision",
             "item.answered": "working", "item.dropped": "dropped"}   # docs/state/schema.md
    assert set(table) == {e for e in m.EVENTS if e.startswith("item.")} - {"item.added", "item.moved"}
    for name, want in table.items():
        p = R(BASE + [ev(name, id="2")])
        assert p["items"][1]["status"] == want and p["applied"] == 4, (name, p)
    p = R(BASE + [ev("pr.merged", id="2", pr=7, sha="s")])
    assert (p["items"][1]["status"], p["items"][1]["pr"], p["applied"]) == ("merged", 7, 4), p
    p = R(BASE + [ev("pr.merged", pr=7), ev("pr.merged", pr=7, id=None), ev("pr.verified", id="1", pr=7),
                         ev("gate.failed"), ev("task.closed"), ev("lane.paused", lane=1),
                         ev("session.ended", sid="s1"), ev("frob.x", id="1")])
    assert (p["applied"], p["ignored"], p["unknown"], p["events"]) == (3, 0, 0, 11), p
    assert all(i["status"] == "pending" for i in p["items"])
    p = R(BASE + [ev("item.started", id="1", session="w9")])
    assert p["items"][0]["owner"] == "w9"
    p = R(BASE + [ev("item.started", id="1", session="w9", owner="w1")])
    assert p["items"][0]["owner"] == "w1"
    # a migrated start without an owner leaves it unknown: the migrating session is not the owner
    p = R(BASE + [ev("item.started", id="1", session="mig", migrated=True)])
    assert p["items"][0]["owner"] is None and p["items"][0]["status"] == "working", p["items"][0]
    p = R(BASE + [ev("item.started", id="1", session="mig", migrated=True, owner="w4")])
    assert p["items"][0]["owner"] == "w4"
    p = R(BASE + [ev("item.started", id="1", session="mig", migrated="yes")])   # only true counts
    assert p["items"][0]["owner"] == "mig"
    # deps are checked on item.added only: on any other event the field is passed over
    p = R(BASE + [ev("item.ready", id="1", pr=2, sha="s", deps="x")])
    assert (p["applied"], p["ignored"], p["items"][0]["status"], p["items"][0]["deps"]) == (4, 0, "ready", []), p
    # replay does not check that deps exist (the writer does)
    p = R(BASE + [ev("item.added", id="3", title="t", deps=["9", "2.5"])])
    assert p["applied"] == 4 and p["items"][3]["deps"] == ["2.5", "9"], p
    # one rule for every item event: chunk, lane, owner, pr and sha, where carried, are set
    p = R(BASE + [ev("item.added", id="3", title="T", chunk="K2", lane=4, owner="w2", pr=5, sha="s5")])
    three = p["items"][3]
    assert (three["chunk"], three["lane"], three["owner"], three["pr"], three["sha"], three["status"]) == ("K2", "4", "w2", 5, "s5", "pending"), three
    p = R(BASE + [ev("item.ready", id="1", pr=8, sha="s8"), ev("item.moved", id="1", lane="3", owner="w3", pr=9, sha="s9")])
    one = p["items"][0]
    assert (one["lane"], one["owner"], one["pr"], one["sha"], one["status"]) == ("3", "w3", 9, "s9", "ready"), one
    # a field an event does not carry (or carries as null) leaves the item's as it was
    p = R(BASE + [ev("item.ready", id="1", pr=8, sha="s8"), ev("item.merged", id="1", sha=None)])
    assert (p["items"][0]["pr"], p["items"][0]["sha"], p["items"][0]["status"]) == (8, "s8", "merged"), p["items"][0]
    # replay does not police transitions: an event after a final status still applies
    p = R(BASE + [ev("item.merged", id="1", pr=8), ev("item.started", id="1")])
    assert p["items"][0]["status"] == "working" and p["applied"] == 5, p
    p = R(BASE + [ev("chunk.handed_out", chunk="K3", lane=2), ev("chunk.done", chunk="K3")])
    assert p["chunks"] == {"K3": {"lane": "2", "status": "done"}}, p["chunks"]
    p = R([ev("plan.imported", ts="2026-12-03T00:00:00Z")] + BASE)
    assert p["imported_at"] == "2026-12-03T00:00:00Z" and p["items"][2]["parent"] == "2"
    # a null parent is a parent left out: the id names it (tolerated like any non-bold field)
    p = R(BASE + [ev("item.added", id="2.2", title="t", parent=None)])
    assert p["applied"] == 4 and p["items"][3]["parent"] == "2", p
    p = R(BASE + [ev("item.added", id="10", title="Ten"), ev("item.added", id="2.10", title="x"),
                         ev("item.added", id="2.2", title="y")])
    assert [i["id"] for i in p["items"]] == ["1", "2", "2.1", "2.2", "2.10", "10"], p["items"]
elif check == "ignored":
    # each event below cannot apply: counted, and the plan is otherwise the plan without it
    base = m.dump_plan(R(BASE))
    bad = [ev("item.started", id="7"), ev("item.added", id="1", title="again"),
           ev("item.added", id="5.1", title="no parent"), ev("item.added", id="3", title="t", parent="1"),
           ev("item.added", id="2.2", title="t", parent="1"), ev("item.added", id="3"),
           ev("item.added", id="3", title=""), ev("item.added", id="3", title="t", deps="1"),
           ev("item.added", id="3", title="t", deps=["x"]), ev("item.added", id="03", title="t"),
           ev("item.added", id="1.0", title="t"), ev("item.ready", id="1", pr="41"),
           ev("item.ready", id="1", pr=0), ev("item.ready", id="1", pr=True), ev("item.ready", id="1", sha=5),
           ev("item.moved", id="1", lane=-1), ev("item.handed_out", id="1", owner=3),
           ev("item.dropped", id="1", task="t2"), ev("item.dropped", id="1", task=None),
           ev("item.dropped", id="1", task=1), ev("item.dropped", id=1), ev("item.dropped"),
           ev("chunk.done"), ev("chunk.done", chunk="K1", lane=[1]), ev("item.started", id="1", chunk=""),
           ev("pr.merged", id="x", pr=3)]
    for b in bad:
        p = R(BASE + [b])
        assert p["ignored"] == 1 and p["applied"] == 3, (b, p)
        assert m.dump_plan(dict(p, ignored=0, events=3)) == base, b
    # an event with no task is ignored, wherever it stands
    p = R([ev("item.added", id="9", title="x", task=None)] + BASE)
    assert (p["ignored"], p["applied"], p["task"]) == (1, 3, "t1") and [i["id"] for i in p["items"]] == ["1", "2", "2.1"], p
    # stray events of another task, before or after the real ones: ignored, and the plan stays
    stray = [ev("item.started", id="9", task="t2"), ev("chunk.done", chunk="K1", task="junk")]
    p = R(stray + BASE)
    assert (p["task"], p["ignored"], p["applied"], p["chunks"]) == ("t1", 2, 3, {}), p
    p = m.replay(stray[:1] + BASE + [ev("pr.merged", id="1", pr=3, task="t2")], "t1")
    assert (p["task"], p["ignored"], p["applied"]) == ("t1", 2, 3), p
    try:
        m.replay(BASE)   # the task is required: no default that a stray event could decide
    except TypeError:
        pass
    else:
        raise AssertionError("replay without a task")
    for bad in ("1", "T1", "", 1, None, "t0", "t01"):
        try:
            m.replay(BASE, bad)
        except ValueError:
            pass
        else:
            raise AssertionError(bad)
elif check == "deterministic":
    d = args[0]
    first = m.dump_plan(R(m.read_events(args[1])[0]))
    shutil.copyfile(args[1], os.path.join(d, "copy.jsonl"))
    again = m.dump_plan(R(m.read_events(os.path.join(d, "copy.jsonl"))[0]))
    assert first == again == open(args[2], "rb").read().decode("ascii")
    assert first.endswith("}\n") and "\r" not in first and first.isascii()
    # the order of keys inside a record and of deps does not matter
    a = BASE + [ev("item.added", id="3", title="Zé\ud800", deps=["2", "1", "2"])]
    b = [dict(reversed(list(r.items()))) for r in a[:3]] + [ev("item.added", id="3", title="Zé\ud800", deps=["1", "2"])]
    assert m.dump_plan(R(a)) == m.dump_plan(R(b))
    assert "\\u00e9\\ud800" in m.dump_plan(R(a))
elif check == "sessions":
    recs, skipped = m.list_sessions(args[0])
    assert [r["id"] for r in recs] == ["local_mgr", "local_wk1", "local_wk2"], recs
    assert [r["ended"] is not None for r in recs] == [False, True, False]
    assert [n for n, _ in skipped] == ["local_future.json", "local_renamed.json", "local_thin.json", "local_torn.json"], skipped
    assert [w.split(" ")[0] for _, w in skipped] == ["schema", "id", "missing", "not"], skipped
    assert skipped[2][1] == "missing field project", skipped
    rec, why = m.read_session(os.path.join(args[0], "sessions", "local_wk1.json"))
    assert why is None and rec["lane"] == "1" and set(m.SESSION_KEYS) <= set(rec), rec
    assert m.read_session(os.path.join(args[0], "sessions", "nobody.json")) == (None, "missing")
    assert m.list_sessions(os.path.join(args[0], "nowhere")) == ([], [])
    # liveness is judged from the file alone, against the caller's clock and threshold
    now = m.parse_ts("2026-12-01T12:40:00Z")
    assert now == 1796128800.0, now
    by_id = {r["id"]: r for r in recs}
    assert [m.session_state(r, now, 600) for r in recs] == ["active", "ended", "active"]
    assert m.session_state(by_id["local_wk2"], now, 599) == "stale"   # 600 s silent: over 599
    assert m.session_state(by_id["local_wk1"], now, 10 ** 9) == "ended"
    for bad in ("2026-12-01 12:30:00Z", "2026-13-01T00:00:00Z", "2026-1-01T12:30:00Z", "2026-12-01T12:30:00", "", None, 5):
        assert m.parse_ts(bad) is None, bad
        assert m.session_state(dict(by_id["local_wk2"], last_seen=bad), now, 10 ** 9) == "stale", bad
elif check == "session-files":
    # names other than *.json are not session files; LIPOK_HOME decides the default folder
    home = m.lipok_home()
    assert home == m.pathlib.Path(os.environ["LIPOK_HOME"]), home
    os.makedirs(m.sessions_dir(), exist_ok=True)
    rec = {"schema": 1, "id": "w.1", "role": "worker", "project": "o/r", "task": "t1", "lane": "1",
           "folder": "f", "registered": "x", "last_seen": "x", "ended": None}
    json.dump(rec, open(m.session_path("w.1"), "w"))
    for k, v in (("role", 5), ("ended", 0), ("folder", None), ("task", ["t1"]), ("project", ""), ("lane", "")):
        json.dump(dict(rec, id="bad", **{k: v}), open(m.session_path("bad"), "w"))
        assert m.read_session(m.session_path("bad")) == (None, f"field {k} is not a non-empty string"), (k, v)
    os.remove(m.session_path("bad"))
    for junk in ("w.1.json.lock", "w.1.json.abc.tmp", "notes.txt"):
        open(os.path.join(m.sessions_dir(), junk), "w").write("{")
    recs, skipped = m.list_sessions()
    assert [r["id"] for r in recs] == ["w.1"] and skipped == [], (recs, skipped)
elif check == "paths":
    home = os.environ["LIPOK_HOME"]
    td = m.task_dir("acme/widgets", "t12")
    assert td == m.pathlib.Path(home) / "projects" / "acme-widgets" / "tasks" / "t12", td
    assert m.events_path("a/b", "t1", home="H") == m.pathlib.Path("H/projects/a-b/tasks/t1/events.jsonl")
    assert m.plan_path("a/b", "t1", home="H").name == "plan.json"
    for repo, task in (("acme", "t1"), ("a/b/c", "t1"), ("a/b", "T1"), ("a/b", "t"), ("a/b", "../t1"), (None, "t1")):
        try:
            m.task_dir(repo, task)
        except ValueError:
            pass
        else:
            raise AssertionError((repo, task))
    for sid in ("../x", ".hidden", "", "a/b", "a\\b", "x" * 201, 5, "NUL", "con", "Com1", "lpt9",
                "nul.txt", "aux.a.b", "abc.", "a.."):
        try:
            m.session_path(sid)
        except ValueError:
            pass
        else:
            raise AssertionError(sid)
    for sid in ("console", "nul_1", "a.nul", "com10", "local_1f.x", "x" * 200):
        assert m.session_path(sid).name == sid + ".json", sid
    # an explicit home, an empty one included, is used as given (empty: the current folder)
    assert m.task_dir("a/b", "t1", home="") == m.pathlib.Path("projects/a-b/tasks/t1")
    assert m.sessions_dir("") == m.pathlib.Path("sessions")
    os.environ["LIPOK_HOME"] = os.path.join(home, "other")
    assert m.sessions_dir() == m.pathlib.Path(home, "other", "sessions")   # read at each call
elif check == "default-home":   # run without LIPOK_HOME
    assert "LIPOK_HOME" not in os.environ
    assert m.lipok_home() == m.pathlib.Path.home() / ".lipok", m.lipok_home()
    assert m.sessions_dir() == m.pathlib.Path.home() / ".lipok" / "sessions"
elif check == "append-limits":
    d = args[0]
    p = os.path.join(d, "limits.jsonl")
    m.append_line(p, "x" * (m.MAX_LINE - 1))   # 4096 bytes with its newline: accepted
    size = os.path.getsize(p)
    assert size == m.MAX_LINE, size
    for bad in ("x" * m.MAX_LINE, "é" * 2048, "a\nb", "a\rb", None):
        try:
            m.append_line(p, bad)
        except ValueError:
            pass
        else:
            raise AssertionError(repr(bad)[:40])
    assert os.path.getsize(p) == size   # nothing written by a refusal
    m.append_line(p, "")
    assert open(p, "rb").read().endswith(b"x\n\n")
elif check == "append-writer":   # <file> <tag> <n>
    for i in range(int(args[2])):
        m.append_line(args[0], json.dumps({"schema": 1, "ts": "2026-12-01T00:00:00Z",
                                           "event": "session.seen", "task": "t1", "w": args[1],
                                           "i": i, "pad": "x" * 3500}))
elif check == "append-concurrent":
    # Two processes append 1000 lines of ~3.6 KB each to one file at once.
    f, n = os.path.join(args[0], "concurrent.jsonl"), 1000
    if os.path.exists(f):
        os.remove(f)
    procs = [subprocess.Popen([sys.executable, "-I", os.path.abspath(__file__), path, "append-writer",
                               f, str(w), str(n)]) for w in range(2)]
    assert all(p.wait() == 0 for p in procs)
    recs, st = m.read_events(f)
    # append_line reads nothing before it writes, so no blank line and no glued line, ever
    assert st == {"lines": 2 * n, "records": 2 * n, "blank": 0, "invalid": 0, "other_schema": 0,
                  "torn": 0, "glued": 0}, st
    seen = {(r["w"], r["i"]) for r in recs}
    assert len(seen) == 2 * n and seen == {(str(w), i) for w in range(2) for i in range(n)}
    for w in "01":   # each writer's lines arrive in its own order
        mine = [r["i"] for r in recs if r["w"] == w]
        assert mine == list(range(n)), w
elif check == "short-write":
    # each OS's own branch, with its write call faked to write 5 bytes: an OSError, never a pass
    if sys.platform != "win32":
        m.os.write = lambda fd, data: 5
    else:
        import ctypes, types
        def fake_write(handle, data, n, done, overlapped):
            done._obj.value = 5   # done is byref(DWORD)
            return 1
        fn = lambda f: (lambda *a: f(*a))   # a lambda takes the argtypes the module sets
        k32 = types.SimpleNamespace(CreateFileW=fn(lambda *a: 1), WriteFile=fn(fake_write),
                                    CloseHandle=fn(lambda h: 1))
        ctypes.WinDLL = lambda *a, **kw: k32
    try:
        m.append_line(os.path.join(args[0], "short.jsonl"), "x" * 100)
    except OSError as e:
        assert "short write: 5 of 101" in str(e), e
    else:
        raise AssertionError("a short write passed")
else:
    print(f"unknown check {check}")
    sys.exit(1)
print(f"OK {check}")
PYEOF
P=(python -I "$T/probe.py" "$T/alone/lipok_state.py")

t top-imports 0 "OK top-imports" -- "${P[@]}" top-imports
t probe-unknown 1 "unknown check nothing" -- "${P[@]}" nothing
t fixture-events 0 "OK fixture-events" -- "${P[@]}" fixture-events "$LOG"
t fixture-plan 0 "OK fixture-plan" -- "${P[@]}" fixture-plan "$PLAN"
t unknown-fields 0 "OK unknown-fields" -- "${P[@]}" unknown-fields
t other-schema 0 "OK other-schema" -- "${P[@]}" other-schema "$T"
t invalid-lines 0 "OK invalid-lines" -- "${P[@]}" invalid-lines "$T"
t torn 0 "OK torn" -- "${P[@]}" torn "$T" "$LOG"
t file-order 0 "OK file-order" -- "${P[@]}" file-order
t mapping 0 "OK mapping" -- "${P[@]}" mapping
t ignored 0 "OK ignored" -- "${P[@]}" ignored
t deterministic 0 "OK deterministic" -- "${P[@]}" deterministic "$T" "$LOG" "$PLAN"
t sessions 0 "OK sessions" -- "${P[@]}" sessions "$FX/home"
t session-files 0 "OK session-files" -- "${P[@]}" session-files
t paths 0 "OK paths" -- "${P[@]}" paths
t default-home 0 "OK default-home" -- env -u LIPOK_HOME "${P[@]}" default-home
t append-limits 0 "OK append-limits" -- "${P[@]}" append-limits "$T"
t append-concurrent 0 "OK append-concurrent" -- "${P[@]}" append-concurrent "$T"
t short-write 0 "OK short-write" -- "${P[@]}" short-write "$T"

# The CLI, run on the module alone in a folder and on a copy in a folder whose name has a space:
# replay writes the committed plan.json byte for byte, twice, from the log and from a copy of it.
cp "$PY" "$T/a b/lipok_state.py"
cp "$LOG" "$T/a b/events.jsonl"
for i in 1 2; do "${S[@]}" replay "$LOG" > "$T/replay$i.json" 2>"$T/replay$i.err"; done
python -I "$T/a b/lipok_state.py" replay "$T/a b/events.jsonl" --task t1 > "$T/replay3.json"
t cli-replay 0 "" -- cmp "$T/replay1.json" "$PLAN"
t cli-replay-again 0 "" -- cmp "$T/replay2.json" "$PLAN"
t cli-replay-copy 0 "" -- cmp "$T/replay3.json" "$PLAN"
t cli-replay-quiet 0 "" -- test ! -s "$T/replay1.err"
"${S[@]}" replay "$T/a b/events.jsonl" --task t1 > "$T/replay4.json"
t cli-replay-task 0 "" -- cmp "$T/replay4.json" "$PLAN"
t cli-replay-other-task 0 '  "task": "t2",' -- sh -c '"$@" | grep "\"task\""' _ "${S[@]}" replay "$LOG" --task t2
t cli-replay-bad-task 2 "USAGE --task must be t<n>" -- "${S[@]}" replay "$LOG" --task x1
t cli-replay-no-task 2 "USAGE replay: the log's folder is not t<n>; name the task with --task T" -- "${S[@]}" replay "$T/a b/events.jsonl"
t cli-events 0 "EVENTS lines=35 records=29 blank=1 invalid=1 other_schema=3 torn=1 glued=0" -- "${S[@]}" events "$LOG"
t cli-events-missing 0 "EVENTS lines=0 records=0 blank=0 invalid=0 other_schema=0 torn=0 glued=0" -- "${S[@]}" events "$T/none.jsonl"
t cli-plan 0 "PLAN items=5" -- "${S[@]}" plan "$PLAN"
t cli-plan-missing 1 "ERROR $T/none.json: missing" -- "${S[@]}" plan "$T/none.json"
t cli-plan-nonascii 1 "ERROR $T/\\xe9.json: missing" -- "${S[@]}" plan "$T/é.json"
t cli-sessions-empty 0 "SESSIONS 0 skipped=0" -- env LIPOK_HOME="$T/empty" "${S[@]}" sessions
t cli-sessions 0 "SESSIONS 3 skipped=4" -- env LIPOK_HOME="$FX/home" "${S[@]}" sessions
t cli-sessions-skipped 0 "SKIPPED local_future.json: schema 2, not 1" -- sh -c 'LIPOK_HOME="$1" python -I "$2" sessions | grep "^SKIPPED local_future"' _ "$FX/home" "$T/alone/lipok_state.py"
t cli-usage 2 "USAGE lipok_state.py replay EVENTS [--task T] | events EVENTS | plan PLAN | sessions" -- "${S[@]}"
t cli-usage-args 2 "USAGE lipok_state.py replay EVENTS [--task T] | events EVENTS | plan PLAN | sessions" -- "${S[@]}" replay
t fixtures-untouched 0 "" -- test "$(sums)" = "$FXSUM"
t home-untouched 0 "" -- test -z "$(ls -A "$LIPOK_HOME" 2>/dev/null | grep -v '^sessions$')"
echo "PASS=$PASS FAIL=$FAIL"
