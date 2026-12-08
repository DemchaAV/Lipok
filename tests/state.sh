#!/usr/bin/env bash
# Tests for lipok_state.py, the execution state (docs/state/schema.md). The read side: the
# fixtures under tests/fixtures/state load as the schema says; a torn last line, invalid lines,
# unknown fields and records of other schemas are skipped and counted; replay is in file order,
# deterministic and byte-stable (two replays, a replay of a copied log and the committed
# plan.json agree); every rule of replay that ignores an event; sessions; paths under
# LIPOK_HOME; append_line's limits, a record appended onto a torn end read back from the glued
# line, and two processes appending 1000 lines each to one file with no line lost, torn or
# blank; the module loads alone under -I. The write side (wprobe.py, each check in its own
# folder under the test dir, never LIPOK_HOME): checklist imports (LF and CRLF, numbered with
# gaps, nested, marks) against committed snapshots; numbered sub-items whose parent is missing
# (stage headings, flat "1.1" lists, deep and version-like numbers) with their parents made up,
# against committed snapshots, their status derived from their children at every step (replay ==
# incremental), every item event on one refused, an import of them cut short and finished, and
# their migration; an import a crash cut short, finished by the
# next writer; the import a first write makes; add's ids, refusals and plan_version; every item
# event from every status against the transition table written out; set_status; the vocabulary
# and field checks; item.edited and cycles; chunks; watch.notified and watch.acked (emitted, a
# duplicate key, every refusal, history only: the plan of the log without them but its counts);
# the snapshot repaired after a writer died
# between append and snapshot; one lock with lipok.py's file_lock, both ways; two processes
# writing one task at once beside lipok.py task-set; emit's cost on a 5000- and a 50000-event
# log: the log bytes it reads (the new ones only) and its time beside a full replay's (printed
# as TIMING lines before the result); idempotency keys (the same command twice leaves one event,
# two processes running the same keyed commands, a migration's keyed records run twice);
# plan.json built from its offset against a full replay, byte for byte, after a torn tail and a
# crash between append and snapshot, and a full replay whenever the snapshot is missing, of
# another shape or no longer describes the log (offset-mismatched); the write CLI. Segments,
# with a limit of a few hundred bytes: the log sealed into events.<n>.jsonl, read as one file
# (the same records, counts and plan as the segments' concatenation); a write after a seal reads
# only the new bytes; keys in a sealed segment stay taken; a crash before and after the rename;
# a torn end not sealed; a reader overtaken by a seal reads again; a rename Windows refuses under
# a reader; a record appended to a file after it was sealed, found by the next reader; lock-free
# appends racing two sealing writers, none lost; read_events_from going on from its end across
# seals, and its segment starts moved by a late record; emit on a log of 62 segments (TIMING).
# Migration of the synthetic 1.1.0 task of tests/fixtures/state/migrate (a copy in the test
# dir): its log and plan.json as committed, byte for byte (LF and CRLF files); marks, chunks,
# lanes, sub-items, lane states, reports and booked PRs reproduced; the 1.1.0 files unchanged;
# migrated again, nothing appended; every read (and the dashboard, when it is beside the module)
# writes nothing to a task not migrated; how a brief names its items, which PRs and hashes a line
# gives; the refusals; a migration killed after each of several lines, finished by the next; two
# migrations beside a live writer, each key once; the KEYS line printed with the timings.
# Checklists whose numbers are not ids (tests/fixtures/state/checklists/repeated.md: the same
# version number on several lines) read in file order, against their committed snapshot, the exact
# rule case by case, plan.imported's `ids`. A 1.1.0 task whose plan file is gone
# (tests/fixtures/state/migrate-briefs) migrated from its chunks' briefs, against its committed log
# and snapshot; run again, on a second copy, with the plan file back after it finished and after a
# migration that died; the brief readers; no plan and no briefs, or a relative plan: refused.
# Session writes (session_register, session_seen, session_ended, the clock fixed): the file as a
# reader reads it and its session.* events, session.seen only after an hour's silence (one each
# side of 3600 s), a crash between the append and the file's write retried without a second
# event, ended stays ended, a null task joined later, conflicts, case twins, bad and reserved
# ids and every other refusal writing nothing, unknown fields kept, hashed keys; two processes
# registering, signalling and ending one session at once: no field lost, no event twice.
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
    allowed = {"contextlib", "datetime", "hashlib", "json", "os", "pathlib", "re", "sys", "tempfile", "time"}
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
    # the log position: up to the last newline (the torn last line is not applied), segment 0
    data = open(os.path.join(os.path.dirname(args[0]), "events.jsonl"), "rb").read()
    end = data.rfind(b"\n") + 1
    assert end < len(data) and plan["log"]["offset"] == end and plan["log"]["segment"] == 0, plan["log"]
    assert plan["log"]["tail"] == __import__("hashlib").sha256(data[end - m.LOG_WINDOW:end]).hexdigest()
    assert plan["keys"] == [] and plan["writer"]["imported_source"] == "PLAN.md", plan["writer"]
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
    assert set(table) == {e for e in m.EVENTS if e.startswith("item.")} - {"item.added", "item.moved", "item.edited"}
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
        # "writer" counts what the writer's rules read, applied or not (an item.started is an
        # attempt whatever replay made of it), so it is left out of this comparison
        assert m.dump_plan(dict(p, ignored=0, events=3, writer=R(BASE)["writer"])) == base, b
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
    assert first == again and json.loads(first)["log"] is None   # records alone have no position
    # the log file replayed with its position is the committed plan.json, from a copy too
    full = m.dump_plan(m.replay_log(args[1], "t1"))
    assert full == m.dump_plan(m.replay_log(os.path.join(d, "copy.jsonl"), "t1")) ==         open(args[2], "rb").read().decode("ascii")
    assert json.loads(full) == dict(json.loads(first), log=json.loads(full)["log"])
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

# The write side: wprobe.py <module path> <check> [args]
cat > "$T/wprobe.py" <<'WPYEOF'
import importlib.util, json, os, shutil, subprocess, sys, time
path, check, args = sys.argv[1], sys.argv[2], sys.argv[3:]
spec = importlib.util.spec_from_file_location("lipok_state", path)
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
REPO = "acme/widgets"
CLOCK = "2026-12-01T09:00:00Z"


def fresh(home, task="t1", plan=None, task_json=True):
    """A task folder under `home`, with a task.json (lipok.py's keys) naming `plan`."""
    td = m.task_dir(REPO, task, home)
    if os.path.exists(td):
        shutil.rmtree(td)
    os.makedirs(td)
    if task_json:
        data = {"id": task, "title": "Widgets", "repo": REPO, "plan": plan or "", "scheme": "flat",
                "lanes": 2, "item_profile": "", "created": CLOCK, "status": "active",
                "plan_version": 1, "arch": "v6"}
        with open(os.path.join(td, "task.json"), "w", encoding="utf-8", newline="\n") as f:
            f.write(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    return td


def log(home, task="t1"):
    p = m.events_path(REPO, task, home)
    return open(p, "rb").read() if os.path.exists(p) else b""


def same(home, task="t1"):
    """plan.json is byte for byte the full replay of the whole log, its position included
    (replay_log), whichever way the writer built it (incrementally, as a rule)."""
    want = m.dump_plan(m.replay_log(m.events_path(REPO, task, home), task)).encode("ascii")
    got = open(m.plan_path(REPO, task, home), "rb").read()
    assert got == want, "plan.json is not the replay of the log"
    plan = json.loads(got)
    del plan["log"]["plan"]   # the seal is the file's (dump_plan); a plan the API returns has none
    return plan


H = None   # the home of the check running: refused() reads its t1 log


def refused(reason, fn, *a, **kw):
    """fn(*a, **kw) raises Refused(reason) and appends nothing to t1's log (under kw's home, else H)."""
    home = kw.get("home", H)
    before = log(home) if home else None
    try:
        fn(*a, **kw)
    except m.Refused as e:
        assert e.reason == reason, (reason, e.reason, str(e))
    else:
        raise AssertionError(f"not refused ({reason}): {fn.__name__} {a} {kw}")
    if home:
        assert log(home) == before, f"a refusal ({reason}) appended"


def items(plan):
    return {i["id"]: i for i in plan["items"]}


def emit(home, event, **kw):
    return m.emit(REPO, "t1", event, home=home, **kw)


def lipok(lk_path):
    lp = os.path.join(os.path.dirname(os.path.abspath(lk_path)), "lipok.py")
    s = importlib.util.spec_from_file_location("lipok", lp)
    lk = importlib.util.module_from_spec(s); s.loader.exec_module(lk)
    return lk


# A synthetic 1.1.0 task (tests/fixtures/state/migrate) and its migration's checks.
def task_copy(home, fx, crlf=False):
    """The synthetic 1.1.0 task of `fx` (tests/fixtures/state/migrate) as t1 under `home`, its
    task.json naming a copy of PLAN.md by its absolute path (CRLF line ends with `crlf`)."""
    td = m.task_dir(REPO, "t1", home)
    if os.path.exists(home):
        shutil.rmtree(home)
    shutil.copytree(os.path.join(fx, "t1"), td)
    plan = os.path.join(home, "PLAN.md")
    shutil.copy(os.path.join(fx, "PLAN.md"), plan)
    if crlf:
        for dp, _dn, fn in os.walk(home):
            for f in fn:
                p = os.path.join(dp, f)
                b = open(p, "rb").read()
                open(p, "wb").write(b.replace(b"\r\n", b"\n").replace(b"\n", b"\r\n"))
    tj = os.path.join(td, "task.json")
    data = json.loads(open(tj, encoding="utf-8").read())
    data["plan"] = os.path.abspath(plan).replace("\\", "/")
    open(tj, "w", encoding="utf-8", newline="\n").write(json.dumps(data, indent=2) + "\n")
    return td

def tree(td):
    """{relative path: bytes} of every file under a task folder but the engine's two."""
    out = {}
    for dp, _dn, fn in os.walk(td):
        for f in fn:
            rel = os.path.relpath(os.path.join(dp, f), td).replace("\\", "/")
            if rel not in ("events.jsonl", "plan.json"):
                out[rel] = open(os.path.join(dp, f), "rb").read()
    return out

def listing(home):
    return sorted(os.path.relpath(os.path.join(dp, f), home) for dp, _dn, fn in os.walk(home) for f in fn)

def mig(home):
    return m.migrate(REPO, "t1", home=home)

if check.startswith("mig"):
    m.now = lambda: CLOCK   # every migration here: its records stamped with the clock


if check == "import-fixtures":   # <fixtures dir> <work dir>
    fx, w = args
    m.now = lambda: CLOCK
    want = {
        "flat": [("1", "Parser", "pending"), ("2", "Renderer — handed out", "handed_out"),
                 ("3", "Docs: guide", "ready"), ("4", "Release notes", "merged"),
                 ("5", "Benchmarks", "merged"), ("6", "Star bullet", "pending"),
                 ("7", "Plus bullet", "pending"), ("8", "After the sub-heading", "pending")],
        "numbered": [("1", "Parser", "merged"), ("2", "Renderer", "pending"), ("5", "Release", "pending"),
                     ("6", "Unnumbered after five", "pending"), ("6.1", "Sub numbered", "pending"),
                     ("6.2", "Sub unnumbered", "pending"),
                     ("7", "2026 roadmap keeps its number in the title", "pending"),
                     ("10", "Ten", "pending"), ("11", "After ten", "pending")],
        "nested": [("1", "Stage one", "pending"), ("1.1", "Step A", "merged"), ("1.2", "Step B", "pending"),
                   ("1.2.1", "Detail B1", "handed_out"), ("1.2.2", "Detail B2", "pending"),
                   ("1.3", "Step C", "ready"), ("2", "Stage two", "merged"), ("2.1", "Tabbed step", "merged"),
                   ("3", "Stage three", "pending")],
    }
    for name, rows in want.items():
        src = os.path.join(fx, name + ".md")
        lf = open(src, "rb").read()
        assert b"\r" not in lf, name
        for variant, data in (("lf", lf), ("crlf", lf.replace(b"\n", b"\r\n"))):
            home = os.path.join(w, f"{name}-{variant}")
            H = home
            os.makedirs(os.path.join(home, "src"), exist_ok=True)
            cl = os.path.join(home, "src", name + ".md")
            open(cl, "wb").write(data)
            fresh(home)
            plan = m.import_plan(REPO, "t1", cl, session="local_mgr", role="manager", home=home)
            got = [(i["id"], i["title"], i["status"]) for i in plan["items"]]
            assert got == rows, (name, variant, got)
            assert same(home) == plan
            # the committed snapshot of this import, byte for byte, LF and CRLF alike
            assert open(m.plan_path(REPO, "t1", home), "rb").read() == \
                open(os.path.join(fx, name + ".plan.json"), "rb").read(), (name, variant)
            recs, st = m.read_events(m.events_path(REPO, "t1", home))
            assert st["records"] == st["lines"], st
            # the import's item.added lines are the mapping: each id with its title and source
            added = [(r["id"], r["title"], r["source"]) for r in recs if r["event"] == "item.added"]
            assert added == [(i, t, name + ".md") for i, t, _ in rows], added
            assert recs[-1]["event"] == "plan.imported" and recs[-1]["items"] == len(rows)
            assert recs[-1]["source"] == name + ".md" and "ids" not in recs[-1]   # numbered reading
            assert all(r["migrated"] is True for r in recs if r["event"] not in ("item.added", "plan.imported"))
            assert all("migrated" not in r for r in recs if r["event"] in ("item.added", "plan.imported"))
            # parse_checklist gives every line its id again, so marks can be rendered back
            ents = m.parse_checklist(data.decode("utf-8"))
            assert [(e["id"], e["title"]) for e in ents] == [(i, t) for i, t, _ in rows]
            assert all(data.split(b"\n")[e["line"] - 1].rstrip(b"\r").endswith(e["title"].encode()) for e in ents)
            refused("already imported", m.import_plan, REPO, "t1", cl, home=home)
            # every item.added before the first status event: a finished parent takes its children
            names = [r["event"] for r in recs]
            assert names.index("plan.imported") == len(names) - 1
            assert all(n == "item.added" for n in names[:len(rows)]), names
            # the heading in any case finds the same items
            low = data.decode("utf-8").replace("## Progress", "## progress").replace("## Прогресс", "## ПРОГРЕСС")
            assert [(e["id"], e["title"]) for e in m.parse_checklist(low)] == [(i, t) for i, t, _ in rows]
    # headings indented up to three spaces count (CommonMark); four is not a heading
    text = "  ## Progress\n- [ ] A\n    ## Not a heading\n- [ ] B\n   ## Next\n- [ ] C\n"
    assert [e["title"] for e in m.parse_checklist(text)] == ["A", "B"]
    # a bare "##" is an empty heading: it ends the section too
    assert [e["title"] for e in m.parse_checklist("## Progress\n- [ ] A\n##\n- [ ] B\n")] == ["A"]
    try:   # a lone carriage return inside an item line is the checklist's fault
        m.parse_checklist("## Progress\n- [ ] a\rb\n")
    except m.Refused as e:
        assert e.reason == "bad checklist", e
    else:
        raise AssertionError("a CR inside a title")
    # a fence closes only on the same character: a ``` inside ~~~ does not end it
    text = ("## Progress\n~~~\n- [ ] In\n```\n- [ ] Still in\n~~~ not a close\n~~~~\n- [ ] Out\n"
            "```text\n# not the end\n```\n- [ ] Out two\n")
    assert [(e["id"], e["title"]) for e in m.parse_checklist(text)] == [("1", "Out"), ("2", "Out two")]
    # a checklist the numbered reading gives an id twice is read in file order (FILE_ORDER)
    for text, rows in (("## Progress\n- [ ] 1. A\n- [ ] 1) B\n", [("1", "1. A"), ("2", "1) B")]),
                       ("## Progress\n- [ ] A\n- [ ] 1. B\n", [("1", "A"), ("2", "1. B")]),
                       ("## Progress\n- [ ] 3.2 Orphan\n- [ ] 3. Late parent\n",
                        [("1", "3.2 Orphan"), ("2", "3. Late parent")]),
                       ("## Progress\n- [ ] 1. A\n  - [ ] 2.1 Not under 2\n- [ ] 2. Late parent\n",
                        [("1", "1. A"), ("1.1", "2.1 Not under 2"), ("2", "2. Late parent")])):
        ents, ids = m._read_checklist(text)
        assert ids == m.FILE_ORDER and [(e["id"], e["title"]) for e in ents] == rows, ents
        assert not any("synthesized" in e for e in ents)
    # bad checklists: refused, nothing written
    home = os.path.join(w, "bad")
    H = home
    fresh(home)
    for text in ("# No progress\n- [ ] A\n", "## Progress\n- [ ] 1. A\n- [ ] 1. A\n- [ ] \n"):
        p = os.path.join(w, "bad.md")
        open(p, "w", encoding="utf-8").write(text)
        refused("bad checklist", m.import_plan, REPO, "t1", p, home=home)
    assert log(home) == b""
    refused("no plan", m.import_plan, REPO, "t1", os.path.join(w, "none.md"), home=home)
    # a title too long for one log line: refused before anything is appended
    p = os.path.join(w, "long.md")
    open(p, "w", encoding="utf-8").write("## Progress\n- [ ] A\n- [ ] " + "x" * 4000 + "\n")
    refused("too long", m.import_plan, REPO, "t1", p, home=home)
    # an empty section imports no items: source null, and a checklist can still be imported
    p = os.path.join(w, "empty.md")
    open(p, "w", encoding="utf-8").write("## Progress\n\nNothing yet.\n")
    plan = m.import_plan(REPO, "t1", p, home=home)
    recs, _ = m.read_events(m.events_path(REPO, "t1", home))
    assert [(r["event"], r["items"], r["source"]) for r in recs] == [("plan.imported", 0, None)], recs
    m.add(REPO, "t1", None, "Added by hand", home=home)
    refused("id taken", m.import_plan, REPO, "t1", os.path.join(fx, "flat.md"), home=home)
elif check == "orphans":   # <fixtures dir> <work dir>: numbered sub-items whose parent is missing
    fx, w = args
    m.now = lambda: CLOCK
    S = "synthesized"
    # the committed fixtures: each import against its snapshot, LF and CRLF alike; the made-up
    # parents named in plan.imported, their status derived from their children's
    want = {
        "orphans-stages": [("1", "0.1 Toolchain (a zero part is not an id: the next free id)", "merged"),
                           ("1.1", "Fix one, under the item above", "handed_out"), ("1.2", "Fix two", "pending"),
                           ("2", "Stage 2 — Redesign", "working"), ("2.1", "Layout", "merged"),
                           ("2.2", "Colours", "ready"), ("2.3", "Icons", "pending"),
                           ("3", "Group 3", "pending"), ("3.1", "After an empty heading", "pending")],
        "orphans-flat": [("1", "Group 1", "working"), ("1.1", "Parser core", "merged"),
                         ("1.2", "Parser errors", "merged"), ("1.3", "Parser docs", "pending"),
                         ("2", "Group 2", "working"), ("2.1", "Renderer core", "merged"),
                         ("2.2", "Renderer fonts", "pending"), ("2.3", "Renderer images", "handed_out"),
                         ("3", "Group 3", "merged"), ("3.1", "Packaging", "merged"), ("3.2", "Signing", "merged"),
                         ("4", "3.2a A letter after the number: unnumbered, the next free id", "pending")],
        "orphans-deep": [("2", "Group 2", "working"), ("2.5", "Group 2.5", "merged"),
                         ("2.5.5", "— First milestone (one line, two parents made up)", "merged"),
                         ("2.5.5.1", "Step one", "merged"), ("2.5.5.2", "Step two", "merged"),
                         ("2.6", "Group 2.6", "pending"),
                         ("2.6.1", "— Next milestone (its parent 2.6 made up too)", "pending"),
                         ("3", "Release 2.5.5", "merged"), ("4", "2.6.0 — a zero part: a title, not an id", "handed_out"),
                         ("4.1", "Step three", "merged"), ("4.2", "Step four", "handed_out")],
    }
    made = {"orphans-stages": ["2", "3"], "orphans-flat": ["1", "2", "3"], "orphans-deep": ["2", "2.5", "2.6"]}
    for name, rows in want.items():
        lf = open(os.path.join(fx, name + ".md"), "rb").read()
        assert b"\r" not in lf, name
        for variant, data in (("lf", lf), ("crlf", lf.replace(b"\n", b"\r\n"))):
            home = os.path.join(w, f"{name}-{variant}")
            os.makedirs(os.path.join(home, "src"), exist_ok=True)
            cl = os.path.join(home, "src", name + ".md")
            open(cl, "wb").write(data)
            fresh(home)
            plan = m.import_plan(REPO, "t1", cl, session="local_mgr", role="manager", home=home)
            got = [(i["id"], i["title"], i["status"]) for i in plan["items"]]
            assert got == rows, (name, variant, got)
            assert plan["writer"][S] == made[name], plan["writer"]
            assert same(home) == plan
            assert open(m.plan_path(REPO, "t1", home), "rb").read() == \
                open(os.path.join(fx, name + ".plan.json"), "rb").read(), (name, variant)
            recs, _ = m.read_events(m.events_path(REPO, "t1", home))
            assert recs[-1]["event"] == "plan.imported" and recs[-1][S] == made[name], recs[-1]
            assert recs[-1]["items"] == len(rows)
            # a made-up parent: its item.added (with the source), never a status event of its own
            assert [r["event"] for r in recs if r.get("id") in made[name]] == ["item.added"] * len(made[name])
            ents = m.parse_checklist(data.decode("utf-8"))
            assert [e["id"] for e in ents if e.get(S)] == made[name]
            assert all(e["line"] is None and e["mark"] == " " for e in ents if e.get(S))
            real = [e for e in ents if not e.get(S)]
            assert all(data.split(b"\n")[e["line"] - 1].rstrip(b"\r").endswith(e["title"].encode()) for e in real)
            # every made-up parent stands just above the first line that needed it
            for e in ents:
                if e.get(S):
                    nxt = ents[ents.index(e) + 1]
                    assert nxt["id"].startswith(e["id"] + "."), (e, nxt)
    # the same lines with their parents written out: ids and titles of the real lines unchanged,
    # nothing made up, and no "synthesized" in the log or plan.json
    text = open(os.path.join(fx, "orphans-flat.md"), encoding="utf-8").read()
    full = (text.replace("- [x] 1.1", "- [ ] 1. Parser\n- [x] 1.1").replace("- [x] 2.1", "- [ ] 2. Renderer\n- [x] 2.1")
            .replace("- [x] 3.1", "- [ ] 3. Ship\n- [x] 3.1"))
    a = {e["id"]: e["title"] for e in m.parse_checklist(text) if not e.get(S)}
    b = {e["id"]: e["title"] for e in m.parse_checklist(full)}
    assert {k: b[k] for k in a} == a and set(b) - set(a) == {"1", "2", "3"}, (a, b)
    assert not any(S in e for e in m.parse_checklist(full))
    home = os.path.join(w, "orphans-full")
    os.makedirs(home, exist_ok=True)
    p = os.path.join(home, "full.md")
    open(p, "w", encoding="utf-8").write(full)
    fresh(home)
    plan = m.import_plan(REPO, "t1", p, home=home)
    assert S not in plan["writer"] and b'"synthesized"' not in log(home)
    assert b'"synthesized"' not in open(m.plan_path(REPO, "t1", home), "rb").read()
    assert items(plan)["1"]["status"] == "pending"   # a real parent's status is its own
    # a repeated number, and a line with the number a parent was made up as: the numbered reading
    # gives an id twice, so the whole checklist is read in file order and nothing is made up
    file_order = {
        open(os.path.join(fx, "orphans-repeat.md"), encoding="utf-8").read():
            [("1", "2.5.5 — First part"), ("2", "2.5.5 — Second part")],
        "## Progress\n- [ ] 1.1 A\n- [ ] 1. Late parent\n": [("1", "1.1 A"), ("2", "1. Late parent")],
        "## Progress\n- [ ] 2.3.1 A\n- [ ] 2.3 Late\n": [("1", "2.3.1 A"), ("2", "2.3 Late")],
    }
    for text, rows in file_order.items():
        ents, ids = m._read_checklist(text)
        assert ids == m.FILE_ORDER and [(e["id"], e["title"]) for e in ents] == rows, ents
        assert not any(e.get(S) for e in ents) and m.parse_checklist(text) == ents
    # a deep orphan under a heading: every missing ancestor gets the heading, one present is kept
    ents = m.parse_checklist("## Progress\n- [ ] 2. Two\n#### Deep   #\n- [ ] 2.3.1 A\n- [ ] 4.1.1 B\n")
    assert [(e["id"], e["title"], bool(e.get(S))) for e in ents] == [
        ("2", "Two", False), ("2.3", "Deep", True), ("2.3.1", "A", False), ("4", "Deep", True),
        ("4.1", "Deep", True), ("4.1.1", "B", False)], ents
    # headings: only levels 3 to 6 inside the section, never one in a fence, the Progress heading
    # or a "#tag"; "Group <id>" when none is above
    ents = m.parse_checklist("## Progress\n```\n### Fenced\n```\n#hashtag\n####### Seven\n- [ ] 5.1 A\n"
                             "###### Six\n- [ ] 6.1 B\n")
    assert [(e["id"], e["title"]) for e in ents if e.get(S)] == [("5", "Group 5"), ("6", "Six")], ents

    # derived status: every rule of derived_status, then through the writer
    D = m.derived_status
    for kids, st in ((["dropped"], "dropped"), (["dropped", "dropped"], "dropped"),
                     (["merged", "dropped"], "merged"), (["merged"], "merged"),
                     (["ready", "merged"], "ready"), (["ready", "dropped"], "ready"), (["ready"], "ready"),
                     (["ready", "pending"], "working"), (["merged", "pending"], "working"),
                     (["blocked", "pending"], "working"), (["decision"], "working"),
                     (["working", "handed_out"], "working"), (["handed_out", "pending"], "handed_out"),
                     (["handed_out", "dropped"], "handed_out"), (["pending", "dropped"], "pending"),
                     (["pending"], "pending")):
        assert D(kids) == st, (kids, D(kids), st)
    home = os.path.join(w, "orphans-derive")
    os.makedirs(home, exist_ok=True)
    p = os.path.join(home, "plan.md")
    open(p, "w", encoding="utf-8").write("## Progress\n### Stage\n- [ ] 1.1 A\n- [ ] 1.2.1.1 C\n- [ ] 2. Real\n")
    fresh(home)
    m.import_plan(REPO, "t1", p, home=home)

    def status(*ids):
        plan = same(home)   # incremental == a full replay, byte for byte, at every step
        recs, _ = m.read_events(m.events_path(REPO, "t1", home))
        assert m.dump_plan(m.replay(recs, "t1")) == m.dump_plan(dict(plan, log=None))
        it = items(plan)
        return tuple(it[i]["status"] for i in ids)
    G = ("1", "1.2", "1.2.1")
    assert status(*G) == ("pending",) * 3
    m.set_status(REPO, "t1", "1.2.1.1", "handed_out", chunk="K1", lane=1, home=home)
    assert status(*G) == ("handed_out",) * 3
    m.set_status(REPO, "t1", "1.1", "working", home=home)
    assert status(*G) == ("working", "handed_out", "handed_out")
    m.set_status(REPO, "t1", "1.2.1.1", "working", home=home)
    m.set_status(REPO, "t1", "1.2.1.1", "ready", pr=7, sha="abc1234", home=home)
    assert status(*G) == ("working", "ready", "ready")
    # add under a made-up parent that is not final: allowed, and the parent goes on from it
    assert m.add(REPO, "t1", "1.2.1", "D", home=home) == "1.2.1.2"
    assert status(*G) == ("working", "working", "working")
    m.set_status(REPO, "t1", "1.2.1.2", "dropped", home=home)
    assert status(*G) == ("working", "ready", "ready")
    m.set_status(REPO, "t1", "1.2.1.1", "merged", home=home)
    assert status(*G) == ("working", "merged", "merged")
    m.set_status(REPO, "t1", "1.1", "ready", pr=9, sha="def5678", home=home)
    assert status(*G) == ("ready", "merged", "merged")
    m.set_status(REPO, "t1", "1.1", "merged", home=home)
    assert status(*G) == ("merged",) * 3 and status("2") == ("pending",)
    # every item event on a made-up id is refused (synthesized), whoever writes it
    for fn, a, kw in ((m.set_status, ("1", "dropped"), {}), (m.set_status, ("1.2.1", "working"), {}),
                      (m.set_status, ("1", "handed_out"), {"chunk": "K1", "lane": 1}),
                      (m.emit, ("item.edited",), {"id": "1", "title": "Renamed"}),
                      (m.emit, ("item.moved",), {"id": "1", "chunk": "K2"}),
                      (m.emit, ("item.merged",), {"id": "1.2.1", "pr": 3}),
                      (m.emit, ("pr.merged",), {"id": "1", "pr": 3}),
                      (m.emit, ("item.added",), {"id": "1", "title": "Again"})):
        refused("synthesized", fn, REPO, "t1", *a, home=home, **kw)
    refused("final parent", m.add, REPO, "t1", "1", "E", home=home)   # a final one takes none
    assert m.add(REPO, "t1", None, "F", deps=["1"], home=home) == "3"   # a dep on one is fine
    # a drop that would take a made-up parent (and the one above it) to dropped while a live item
    # depends on it is refused, as dropping it would be
    home2 = os.path.join(w, "orphans-dropdep")
    os.makedirs(home2, exist_ok=True)
    p2 = os.path.join(home2, "plan.md")
    open(p2, "w", encoding="utf-8").write("## Progress\n- [ ] 1.1.1 A\n- [ ] 1.1.2 B\n- [ ] 2. Real\n")
    fresh(home2)
    m.import_plan(REPO, "t1", p2, home=home2)
    m.emit(REPO, "t1", "item.edited", id="2", deps=["1"], home=home2)
    m.set_status(REPO, "t1", "1.1.1", "dropped", home=home2)
    refused("has dependents", m.set_status, REPO, "t1", "1.1.2", "dropped", home=home2)
    m.emit(REPO, "t1", "item.edited", id="2", deps=["1.1"], home=home2)
    refused("has dependents", m.set_status, REPO, "t1", "1.1.2", "dropped", home=home2)
    m.emit(REPO, "t1", "item.edited", id="2", deps=[], home=home2)
    m.set_status(REPO, "t1", "1.1.2", "dropped", home=home2)
    assert [items(same(home2))[i]["status"] for i in ("1", "1.1")] == ["dropped", "dropped"]
    # a log replayed in full from scratch and one gone on from a snapshot agree; a snapshot whose
    # synthesized names no item is not gone on from
    m.rebuild(REPO, "t1", home=home)
    plan = same(home)
    assert plan["writer"][S] == ["1", "1.2", "1.2.1"]
    st = m._State.from_plan(dict(plan, writer=dict(plan["writer"], synthesized=["9"])), "t1")
    assert st is None
    st = m._State.from_plan(dict(plan, writer=dict(plan["writer"], synthesized="1")), "t1")
    assert st is None
    st = m._State.from_plan(plan, "t1")
    assert st is not None and st.synthesized == {"1", "1.2", "1.2.1"}
    # replay: a plan.imported naming no item, a bad list or another task's marks nothing; an
    # event on a made-up id (a hand edit) leaves its status derived
    recs, _ = m.read_events(m.events_path(REPO, "t1", home))
    base = [r for r in recs if r["event"] != "plan.imported"]
    imp = [r for r in recs if r["event"] == "plan.imported"][0]
    for bad in (["9"], "1", [], [1], ["1", "1"]):
        p2 = m.replay(base[:4] + [dict(imp, synthesized=bad)], "t1")
        assert S not in p2["writer"], (bad, p2["writer"])
    p2 = m.replay(base[:4] + [dict(imp, task="t2")], "t1")
    assert S not in p2["writer"]
    hand = dict(recs[-1], event="item.dropped", id="1", key=None)
    p2 = m.replay(recs + [hand], "t1")
    assert items(p2)["1"]["status"] == "merged", items(p2)["1"]
    # a crash after the made-up parent's item.added, before plan.imported: the next writer
    # finishes the import, the parent made up again with the same id and title
    home = os.path.join(w, "orphans-crash")
    os.makedirs(home, exist_ok=True)
    p = os.path.join(home, "plan.md")
    open(p, "w", encoding="utf-8").write(open(os.path.join(fx, "orphans-deep.md"), encoding="utf-8").read())
    fresh(home, plan=p)
    m.import_plan(REPO, "t1", p, home=home)
    whole = log(home)
    lines = whole.split(b"\n")
    for cut in (1, 2, 3):
        open(m.events_path(REPO, "t1", home), "wb").write(b"\n".join(lines[:cut]) + b"\n")
        os.remove(m.plan_path(REPO, "t1", home))
        plan = m.add(REPO, "t1", None, "After the crash", home=home)
        plan = same(home)
        assert [(i["id"], i["status"]) for i in plan["items"] if i["id"] != "5"] == \
            [(r[0], r[2]) for r in want["orphans-deep"]], plan["items"]
        assert plan["writer"][S] == made["orphans-deep"]
    # migrate: the checklist's and a chunk plan's orphans made up, derived, refused by hand
    def small(plan_text, chunks=()):
        if os.path.exists(home):
            shutil.rmtree(home)
        td = fresh(home, plan=os.path.join(home, "P.md"))
        open(os.path.join(home, "P.md"), "w", encoding="utf-8").write(plan_text)
        for k, lane, brief, ptext in chunks:
            kd = os.path.join(td, "chunks", k)
            os.makedirs(kd)
            open(os.path.join(kd, "brief.md"), "w", encoding="utf-8").write(
                "CHUNK: x\nITEMS:\n" + "".join(b + "\n" for b in brief) + "AREA: x\n")
            open(os.path.join(kd, "lane-state.md"), "w").write(f"lane: {lane}\nchunk: {k}\n")
            if ptext is not None:
                open(os.path.join(kd, "plan.md"), "w", encoding="utf-8").write(ptext)
        return td
    home = os.path.join(w, "orphans-mig")
    for name in want:
        small(open(os.path.join(fx, name + ".md"), encoding="utf-8").read(),
              [("K1", "1", [], None)])
        plan, n = mig(home)
        assert [(i["id"], i["title"], i["status"]) for i in plan["items"]] == want[name], (name, plan["items"])
        assert plan["writer"][S] == made[name]
        recs, _ = m.read_events(m.events_path(REPO, "t1", home))
        assert recs[-1]["event"] == "plan.imported" and recs[-1][S] == made[name]
        assert all(r["migrated"] is True for r in recs)
        assert [r["event"] for r in recs if r.get("id") in made[name]] == ["item.added"] * len(made[name])
        assert same(home) == plan and mig(home)[1] == 0
        refused("synthesized", m.set_status, REPO, "t1", made[name][0], "dropped", home=home)
    # a chunk plan with an orphan, under the one item its brief names; a brief naming a made-up one
    small("## Progress\n- [~] 1 A\n- [ ] 2.1 B\n",
          [("K1", "1", ["- [~] 1 A"], "## Progress\n- [x] 2.1 orphan step\n- [ ] 2.2 next\n"),
           ("K2", "2", ["- [ ] Group 2"], None)])
    plan, _ = mig(home)
    it = items(plan)
    assert [(i, it[i]["status"]) for i in ("1", "1.2", "1.2.1", "1.2.2", "2", "2.1")] == [
        ("1", "handed_out"), ("1.2", "working"), ("1.2.1", "merged"), ("1.2.2", "pending"), ("2", "pending"), ("2.1", "pending")], it
    assert plan["writer"][S] == ["1.2", "2"] and it["2"]["chunk"] is None, (plan["writer"], it["2"])
    recs, _ = m.read_events(m.events_path(REPO, "t1", home))
    assert [r["event"] for r in recs if r.get("id") in ("1.2", "2")] == ["item.added"] * 2, recs
    assert same(home) == plan
    # a brief names a line, never a made-up parent: a heading a line repeats is no second match
    small("## Progress\n### Alpha\n- [ ] 2.1 B\n- [~] Alpha\n", [("K1", "1", ["- [~] Alpha"], None)])
    it = items(mig(home)[0])
    assert (it["2"]["title"], it["3"]["title"], it["3"]["chunk"], it["2"]["chunk"]) == ("Alpha", "Alpha", "K1", None), it
    # a lane state's slug names a line, never a made-up parent whose title (a heading) holds it
    for slug, want_st in (("layout", ("pending", "pending", "pending")), ("colors", ("working", "working", "pending"))):
        td = small("## Progress\n- [~] 1 A\n",
                   [("K1", "1", ["- [~] 1 A"], "## Progress\n### colors and layout\n- [ ] 1.1 colors pass\n- [ ] 1.2 grid and flow\n")])
        open(os.path.join(td, "chunks", "K1", "lane-state.md"), "a").write(f"slug: {slug}\nstatus: WORKING\n")
        it = items(mig(home)[0])
        assert (it["1.1"]["title"], it["1.1.1"]["title"]) == ("colors and layout", "colors pass"), it
        assert tuple(it[i]["status"] for i in ("1.1", "1.1.1", "1.1.2")) == want_st, (slug, it)
        assert same(home)["writer"][S] == ["1.1"]
elif check == "import-later":   # <fixtures dir> <work dir>: a checklist after an import of nothing
    fx, w = args
    home = os.path.join(w, "later")
    H = home
    fresh(home)
    p = os.path.join(w, "empty2.md")
    open(p, "w", encoding="utf-8").write("## Progress\n")
    m.import_plan(REPO, "t1", p, home=home)
    plan = m.import_plan(REPO, "t1", os.path.join(fx, "nested.md"), home=home)
    assert len(plan["items"]) == 9 and same(home) == plan
    recs, _ = m.read_events(m.events_path(REPO, "t1", home))
    assert [r["event"] for r in recs].count("plan.imported") == 2 and recs[-1]["source"] == "nested.md"
    refused("already imported", m.import_plan, REPO, "t1", os.path.join(fx, "flat.md"), home=home)
elif check == "import-crash":   # <fixtures dir> <work dir>
    fx, w = args
    m.now = lambda: CLOCK
    whole = os.path.join(w, "whole")
    fresh(whole)
    m.import_plan(REPO, "t1", os.path.join(fx, "nested.md"), session="local_mgr", role="manager", home=whole)
    full = log(whole).split(b"\n")[:-1]
    assert len(full) == 15, len(full)   # 9 items, 5 status events, plan.imported
    for cut in (1, 4, 9, 11, 14):   # a writer that died after `cut` lines of the import
        for finisher in ("import", "add", "emit"):
            home = os.path.join(w, f"crash-{cut}-{finisher}")
            H = home
            fresh(home, plan=os.path.join(fx, "nested.md"))
            open(m.events_path(REPO, "t1", home), "wb").write(b"\n".join(full[:cut]) + b"\n")
            if finisher == "import":
                m.import_plan(REPO, "t1", os.path.join(fx, "nested.md"), session="local_mgr",
                              role="manager", home=home)
                assert log(home) == log(whole), (cut, finisher)
            elif finisher == "add":   # any writer finishes it first, from the plan task.json names
                m.add(REPO, "t1", "1", "Later", session="local_mgr", role="manager", home=home)
                assert log(home).split(b"\n")[:15] == full, (cut, finisher)
            else:
                emit(home, "item.handed_out", id="3", chunk="K1", lane=1, session="local_mgr", role="manager")
                assert log(home).split(b"\n")[:15] == full, (cut, finisher)
            same(home)
    # the source is gone, or no longer holds what was added: refused, nothing appended
    home = os.path.join(w, "crash-gone")
    H = home
    fresh(home, plan=os.path.join(w, "elsewhere", "nested.md"))
    open(m.events_path(REPO, "t1", home), "wb").write(b"\n".join(full[:4]) + b"\n")
    refused("unfinished import", m.add, REPO, "t1", None, "X", home=home)
    refused("unfinished import", emit, home, "item.dropped", id="1")
    # importing another checklist does not skip the unfinished one, nor finish it in its place
    refused("unfinished import", m.import_plan, REPO, "t1", os.path.join(fx, "flat.md"), home=home)
    emit(home, "gate.passed", verdict="PASS")   # a history event does not need the import
    changed = os.path.join(w, "changed", "nested.md")
    os.makedirs(os.path.dirname(changed), exist_ok=True)
    open(changed, "w", encoding="utf-8").write("## Progress\n- [ ] Stage one renamed\n")
    refused("source changed", m.import_plan, REPO, "t1", changed, home=home)
    # a child added to the file under a parent the cut import already marked [x]: imported
    home = os.path.join(w, "crash-grown")
    H = home
    grown = os.path.join(w, "grown", "nested.md")
    os.makedirs(os.path.dirname(grown), exist_ok=True)
    fresh(home, plan=grown)
    open(m.events_path(REPO, "t1", home), "wb").write(b"\n".join(full[:13]) + b"\n")   # 2 merged
    src = open(os.path.join(fx, "nested.md"), "rb").read()
    open(grown, "wb").write(src.replace(b"\t- [x] Tabbed step\n", b"\t- [x] Tabbed step\n\t- [ ] Added since\n"))
    m.add(REPO, "t1", "3", "Later", home=home)
    it = items(same(home))
    assert (it["2.2"]["title"], it["2.2"]["status"], it["3.1"]["title"]) == ("Added since", "pending", "Later"), it
elif check == "auto-import":   # <fixtures dir> <work dir>
    fx, w = args
    home = os.path.join(w, "auto")
    H = home
    fresh(home, plan=os.path.join(fx, "flat.md"))   # the plan task.json names is imported first
    assert m.add(REPO, "t1", None, "Ninth", home=home) == "9"
    plan = same(home)
    assert plan["imported_at"] is not None and len(plan["items"]) == 9
    fresh(home, plan="")   # none named: plan.imported with no items, then the event
    assert m.add(REPO, "t1", None, "First", home=home) == "1"
    recs, _ = m.read_events(m.events_path(REPO, "t1", home))
    assert [(r["event"], r.get("items"), r.get("source", "-")) for r in recs] == [
        ("plan.imported", 0, None), ("item.added", None, "-")], recs
    fresh(home, task_json=False)   # no task.json: the same, and no plan_version to raise
    assert m.add(REPO, "t1", None, "First", home=home) == "1"
    assert not os.path.exists(os.path.join(m.task_dir(REPO, "t1", home), "task.json"))
    td = fresh(home, plan=os.path.join(fx, "flat.md"))   # chunk folders: a task of an older Lipok
    os.makedirs(os.path.join(td, "chunks", "K1"))
    refused("needs migration", m.add, REPO, "t1", None, "X", home=home)
    refused("needs migration", m.import_plan, REPO, "t1", os.path.join(fx, "flat.md"), home=home)
    emit(home, "session.seen", sid="local_wk1")   # history: no import needed
    os.rmdir(os.path.join(td, "chunks", "K1"))
    os.makedirs(os.path.join(td, "chunks"), exist_ok=True)   # an empty chunks folder is a new task
    assert m.add(REPO, "t1", None, "X", home=home) == "9"
    try:
        m.add(REPO, "t9", None, "X", home=home)
    except m.Refused as e:
        assert e.reason == "no such task" and not os.path.exists(m.task_dir(REPO, "t9", home))
    else:
        raise AssertionError("a missing task folder")
    # a plan named by a relative path (it would depend on the writer's folder), or one that is
    # gone: refused, never read as "no plan"; a plan without a Progress section imports nothing
    os.chdir(w)   # so the relative names below are files from here: refused all the same
    shutil.copyfile(os.path.join(fx, "flat.md"), os.path.join(w, "rel.md"))
    os.makedirs(os.path.join(w, "sub"), exist_ok=True)
    shutil.copyfile(os.path.join(fx, "flat.md"), os.path.join(w, "sub", "rel.md"))
    for named in ("rel.md", os.path.join("sub", "rel.md"), os.path.join(w, "gone.md")):
        assert named.endswith("gone.md") or os.path.isfile(named)
        fresh(home, plan=named)
        refused("no plan", m.add, REPO, "t1", None, "X", home=home)
        refused("no plan", emit, home, "chunk.handed_out", chunk="K1", lane=1)
        assert log(home) == b""
    prose = os.path.join(w, "prose.md")
    open(prose, "w", encoding="utf-8").write("# A plan\n\nNo checklist here.\n- [ ] Not under a Progress heading\n")
    fresh(home, plan=prose)
    emit(home, "chunk.handed_out", chunk="K1", lane=1)
    recs, _ = m.read_events(m.events_path(REPO, "t1", home))
    assert [(r["event"], r.get("items"), r.get("source", "-")) for r in recs] == [
        ("plan.imported", 0, None), ("chunk.handed_out", None, "-")], recs
    refused("bad checklist", m.import_plan, REPO, "t1", prose, home=home)   # asked for: refused
    td = fresh(home)
    open(os.path.join(td, "task.json"), "w").write("{not json")
    refused("bad task.json", m.add, REPO, "t1", None, "X", home=home)
    open(os.path.join(td, "task.json"), "w").write("[1]")
    refused("bad task.json", emit, home, "item.added", id="1", title="X")
    refused("bad task.json", emit, home, "chunk.handed_out", chunk="K1", lane=1)   # the import reads it
elif check == "add-rules":   # <work dir>
    home = os.path.join(args[0], "add")
    H = home
    td = fresh(home)
    tj = os.path.join(td, "task.json")
    before = json.loads(open(tj, encoding="utf-8").read())
    assert m.add(REPO, "t1", None, "One", home=home) == "1"
    assert m.add(REPO, "t1", "", "Two", deps=["1"], home=home) == "2"
    assert [m.add(REPO, "t1", "2", t, home=home) for t in ("a", "b", "c")] == ["2.1", "2.2", "2.3"]
    assert m.add(REPO, "t1", "2.2", "deep", home=home) == "2.2.1"
    emit(home, "item.dropped", id="2.3")
    assert m.add(REPO, "t1", "2", "d", home=home) == "2.4"   # 2.3 dropped: never reused
    emit(home, "item.dropped", id="2.4")
    assert m.add(REPO, "t1", "2", "e", home=home) == "2.5"   # the highest child dropped too
    assert m.add(REPO, "t1", None, "Three", deps=["2.1", "1", "2.1"], home=home) == "3"
    plan = same(home)
    it = items(plan)
    assert it["3"]["deps"] == ["1", "2.1"] and it["2.1"]["parent"] == "2" and it["2.2.1"]["parent"] == "2.2"
    after = json.loads(open(tj, encoding="utf-8").read())
    assert after["plan_version"] == before["plan_version"] + 9, after   # one per add
    assert list(after) == list(before) and {k: v for k, v in after.items() if k != "plan_version"} == \
        {k: v for k, v in before.items() if k != "plan_version"}
    assert open(tj, "rb").read().endswith(b"}\n") and b"\r" not in open(tj, "rb").read()
    refused("no such item", m.add, REPO, "t1", "7", "x", home=home)
    refused("no such item", m.add, REPO, "t1", None, "x", deps=["9"], home=home)
    refused("cycle", m.add, REPO, "t1", None, "x", deps=["4"], home=home)   # its own new id
    refused("dep dropped", m.add, REPO, "t1", None, "x", deps=["2.3"], home=home)
    emit(home, "item.merged", id="1", pr=5)
    refused("final parent", m.add, REPO, "t1", "1", "x", home=home)
    refused("final parent", m.add, REPO, "t1", "2.3", "x", home=home)
    assert m.add(REPO, "t1", None, "After a merged dep", deps=["1"], home=home) == "4"
    for bad in ("", "two\nlines", "cr\r", 5):
        refused("bad field", m.add, REPO, "t1", None, bad, home=home)
    refused("missing field", m.add, REPO, "t1", None, None, home=home)
    refused("too long", m.add, REPO, "t1", None, "x" * 4000, home=home)
    # the bump is inside the plan's lock, before the append: a bad task.json refuses the add
    good = open(tj, "rb").read()
    open(tj, "w").write("{broken")
    refused("bad task.json", m.add, REPO, "t1", None, "x", home=home)
    open(tj, "wb").write(good)
    refused("bad field", m.add, REPO, "t1", "02", "x", home=home)
    refused("bad field", m.add, REPO, "t1", None, "x", deps=["x"], home=home)
    # item.added through emit: only the next id, a parent field that agrees, no source
    refused("not next id", emit, home, "item.added", id="7", title="gap")
    refused("id taken", emit, home, "item.added", id="2.3", title="reuse")   # dropped: still taken
    refused("id taken", emit, home, "item.added", id="2", title="again")
    refused("bad field", emit, home, "item.added", id="5", title="t", parent="1")
    refused("bad field", emit, home, "item.added", id="5", title="t", source="PLAN.md")
    emit(home, "item.added", id="5", title="Five", parent=None)   # an item.added raises it too
    assert json.loads(open(tj, encoding="utf-8").read())["plan_version"] == before["plan_version"] + 11
    emit(home, "item.edited", id="5", title="Five, renamed")   # other events leave task.json alone
    assert json.loads(open(tj, encoding="utf-8").read())["plan_version"] == before["plan_version"] + 11
    same(home)
elif check == "table":   # <work dir>: every item event from every status, against the schema's table
    home = os.path.join(args[0], "table")
    H = home
    allowed = {   # docs/state/schema.md, "Transitions", written out (item.edited: any live status)
        "pending": {"item.handed_out", "item.started", "item.merged", "pr.merged", "item.dropped", "item.moved", "item.edited"},
        "handed_out": {"item.handed_out", "item.started", "item.blocked", "item.decision", "item.merged", "pr.merged", "item.dropped", "item.moved", "item.edited"},
        "working": {"item.started", "item.handed_out", "item.ready", "item.blocked", "item.decision", "item.merged", "pr.merged", "item.dropped", "item.moved", "item.edited"},
        "ready": {"item.merged", "pr.merged", "item.ready", "item.started", "item.handed_out", "item.blocked", "item.decision", "item.dropped", "item.moved", "item.edited"},
        "blocked": {"item.answered", "item.handed_out", "item.blocked", "item.decision", "item.merged", "pr.merged", "item.dropped", "item.moved", "item.edited"},
        "decision": {"item.answered", "item.handed_out", "item.blocked", "item.decision", "item.merged", "pr.merged", "item.dropped", "item.moved", "item.edited"},
        "merged": set(), "dropped": set(),
    }
    reach = {"pending": [], "handed_out": [("item.handed_out", {"chunk": "K1", "lane": 1})],
             "working": [("item.started", {"attempt": 1})],
             "ready": [("item.started", {"attempt": 1}), ("item.ready", {"pr": 3, "sha": "a"})],
             "blocked": [("item.started", {"attempt": 1}), ("item.blocked", {})],
             "decision": [("item.started", {"attempt": 1}), ("item.decision", {})],
             "merged": [("item.merged", {"pr": 3})], "dropped": [("item.dropped", {})]}
    fields = {"item.handed_out": {"chunk": "K2", "lane": 2}, "item.started": {"attempt": 2},
              "item.ready": {"pr": 4, "sha": "b"}, "item.merged": {"pr": 4}, "pr.merged": {"pr": 4},
              "item.blocked": {}, "item.decision": {}, "item.answered": {}, "item.dropped": {},
              "item.moved": {"lane": 3}, "item.edited": {"title": "Renamed"}}
    to = {"item.handed_out": "handed_out", "item.started": "working", "item.ready": "ready",
          "item.merged": "merged", "pr.merged": "merged", "item.blocked": "blocked",
          "item.decision": "decision", "item.answered": "working", "item.dropped": "dropped"}
    assert set(fields) == {e for e in m.EVENTS if e.startswith("item.")} - {"item.added"} | {"pr.merged"}
    n = 0
    for status, path_ in reach.items():
        for event, f in fields.items():
            fresh(home)
            m.add(REPO, "t1", None, "One", home=home)
            for e, ff in path_:
                emit(home, e, id="1", **ff)
            assert items(same(home))["1"]["status"] == status
            if event in allowed[status]:
                emit(home, event, id="1", **f)
                it = items(same(home))["1"]
                assert it["status"] == to.get(event, status), (status, event, it)
                n += 1
            else:
                refused("transition", emit, home, event, id="1", **f)
    assert n == sum(len(v) for v in allowed.values()), n
elif check == "set-rules":   # <work dir>
    home = os.path.join(args[0], "set")
    H = home
    fresh(home)
    for t in ("One", "Two", "Three"):
        m.add(REPO, "t1", None, t, home=home)
    m.add(REPO, "t1", "1", "One one", home=home)
    S = lambda i, s, **kw: m.set_status(REPO, "t1", i, s, home=home, **kw)
    refused("bad field", S, "1", "pending")
    refused("bad field", S, "1", "done")
    # what only an import writes is refused here too: a migrated event skips every rule
    refused("bad field", S, "1", "working", migrated=True)
    refused("bad field", S, "1", "dropped", migrated=True)
    refused("bad field", S, "1", "working", source="P.md", migrated=True)
    refused("bad field", S, "1", "working", id="2")
    refused("no such item", S, "9", "working")
    refused("missing field", S, "1", "handed_out")   # no chunk or lane known yet
    assert S("1", "handed_out", chunk="K1", lane=1)["event"] == "item.handed_out"
    r = S("1", "working", session="local_wk1", role="worker")
    assert (r["event"], r["attempt"]) == ("item.started", 1)
    assert S("1", "working")["attempt"] == 2
    assert S("1", "handed_out")["chunk"] == "K1"   # chunk and lane from the item
    refused("missing field", S, "1", "ready")   # no pr or sha known yet
    S("1", "working")
    assert S("1", "ready", pr=7, sha="abc")["event"] == "item.ready"
    r = S("1", "merged")
    assert (r["event"], r["pr"]) == ("item.merged", 7)
    it = items(same(home))["1"]
    assert (it["status"], it["pr"], it["sha"], it["owner"], it["lane"]) == ("merged", 7, "abc", "local_wk1", "1"), it
    refused("transition", S, "1", "working")   # merged is final
    # working from blocked or decision is item.answered, once the item was started since its hand-out
    S("2", "handed_out", chunk="K1", lane=1)
    S("2", "blocked")
    refused("not started", S, "2", "working")
    refused("not started", emit, home, "item.answered", id="2")
    S("2", "handed_out")   # the answer for one not started
    S("2", "working")
    S("2", "decision")
    assert S("2", "working")["event"] == "item.answered"
    S("2", "blocked")
    S("2", "handed_out", lane=2)
    S("2", "decision")
    refused("not started", S, "2", "working")   # handed out again since it started
    S("3", "working")   # started with no hand-out: chunk and lane unknown, answered allowed
    S("3", "blocked")
    assert S("3", "working")["event"] == "item.answered"
    # a drop waits for the items that have it as parent or dep
    m.add(REPO, "t1", None, "Four", deps=["3"], home=home)
    refused("has dependents", S, "3", "dropped")
    S("4", "dropped")
    S("3", "dropped")
    refused("transition", S, "3", "working")
    m.add(REPO, "t1", "2", "Two one", home=home)
    refused("has dependents", S, "2", "dropped")
    same(home)
elif check == "emit-rules":   # <work dir>: the vocabulary, fields, chunks and item.edited
    home = os.path.join(args[0], "emit")
    H = home
    fresh(home)
    for t in ("One", "Two", "Three"):
        m.add(REPO, "t1", None, t, home=home)
    refused("unknown event", emit, home, "item.archived", id="1")
    refused("unknown event", emit, home, "frob")
    refused("unknown field", emit, home, "item.blocked", id="1", mood="x")
    refused("unknown field", emit, home, "item.blocked", id="1", ts="2026-01-01T00:00:00Z")
    # a field the vocabulary has, on an event that does not carry it
    refused("unknown field", emit, home, "item.blocked", id="1", title="zzz")
    refused("unknown field", emit, home, "item.started", id="1", attempt=1, deps=["2"])
    refused("unknown field", emit, home, "gate.passed", verdict="PASS", deps=["1"], items=3)
    refused("unknown field", emit, home, "session.seen", sid="s", pr=3)
    refused("unknown field", emit, home, "item.moved", id="1", chunk="K1", source="P.md")
    refused("bad field", emit, home, "item.blocked", id="1", role="robot")
    refused("bad field", emit, home, "item.blocked", id="1", session="")
    for k, v in (("id", 1), ("id", "01"), ("pr", "5"), ("pr", 0), ("pr", True), ("lane", -1), ("lane", ""),
                 ("sha", ""), ("owner", 3), ("attempt", 0), ("items", -1), ("migrated", False),
                 ("deps", "1"), ("deps", ["x"]), ("source", "a/b.md"), ("title", "a\nb"), ("sid", "")):
        refused("bad field", emit, home, "item.moved", **dict({"id": "1", "chunk": "K1"}, **{k: v}))
    refused("missing field", emit, home, "item.handed_out", id="1", chunk="K1")
    refused("missing field", emit, home, "item.started", id="1")
    refused("missing field", emit, home, "item.moved", id="1")
    refused("missing field", emit, home, "item.edited", id="1")
    refused("missing field", emit, home, "item.ready", id="1", pr=3)
    refused("missing field", emit, home, "pr.verified", pr=3, sha="a")
    refused("missing field", emit, home, "session.seen")
    refused("missing field", emit, home, "task.created")
    refused("bad field", emit, home, "plan.imported", items=2, source=None)
    refused("bad field", emit, home, "plan.imported", items=0, source="P.md")
    # the import's own records: source is null exactly when items is 0
    refused("bad field", m.make_record, "t1", "plan.imported", items=2, source=None)
    refused("bad field", m.make_record, "t1", "plan.imported", items=0, source="P.md")
    assert m.make_record("t1", "plan.imported", items=0, source=None)["source"] is None
    refused("too long", emit, home, "item.edited", id="1", title="x" * 4000)
    refused("no such item", emit, home, "item.blocked", id="9")
    refused("no such item", emit, home, "pr.merged", id="9", pr=3)
    # emit writes nothing only an import or a migration writes: migrated events (exempt from
    # every writer rule, so they could re-open a merged item) and plan.imported
    refused("bad field", emit, home, "item.ready", id="1", migrated=True)
    refused("bad field", emit, home, "item.handed_out", id="1", migrated=True)
    refused("bad field", emit, home, "plan.imported", items=3, source="x.md")
    # history events: no transition check, and plan.json follows the log all the same
    for e, f in (("gate.passed", {"verdict": "PASS"}), ("pr.opened", {"pr": 9}), ("lane.paused", {"lane": 1}),
                 ("session.registered", {"sid": "local_x", "lane": 2}), ("task.closed", {}),
                 ("gate.failed", {"verdict": "FAIL", "sha": "abc", "id": "1"}),
                 ("pr.verified", {"pr": 9, "sha": "abc", "verdict": "OK", "id": "1"})):
        emit(home, e, **f)
    assert same(home)["events"] == len(m.read_events(m.events_path(REPO, "t1", home))[0])
    # chunks: handed out again until done; done only when handed out; done is final
    refused("transition", emit, home, "chunk.done", chunk="K1")
    emit(home, "chunk.handed_out", chunk="K1", lane=1)
    emit(home, "chunk.handed_out", chunk="K1", lane=2)
    emit(home, "chunk.done", chunk="K1")
    refused("transition", emit, home, "chunk.done", chunk="K1")
    refused("transition", emit, home, "chunk.handed_out", chunk="K1", lane=1)
    assert same(home)["chunks"] == {"K1": {"lane": "2", "status": "done"}}
    # item.edited: title and deps; deps must exist, not be dropped, not close a cycle
    emit(home, "item.edited", id="2", title="Two, renamed")
    emit(home, "item.edited", id="2", deps=["1", "3", "1"])
    refused("cycle", emit, home, "item.edited", id="2", deps=["2"])
    refused("cycle", emit, home, "item.edited", id="3", deps=["2"])
    refused("cycle", emit, home, "item.edited", id="1", deps=["3", "2"])
    refused("no such item", emit, home, "item.edited", id="1", deps=["7"])
    m.add(REPO, "t1", None, "Four", home=home)
    emit(home, "item.dropped", id="4")
    refused("dep dropped", emit, home, "item.edited", id="1", deps=["4"])
    refused("transition", emit, home, "item.edited", id="4", title="dropped is final")
    it = items(same(home))
    assert (it["2"]["title"], it["2"]["deps"], it["2"]["status"]) == ("Two, renamed", ["1", "3"], "pending"), it["2"]
    emit(home, "item.edited", id="2", deps=[])   # a dep removed: the item can be dropped alone
    emit(home, "item.dropped", id="3")
    assert items(same(home))["2"]["deps"] == []
    # an item.edited of an older writer's log: what replay does with it
    ev = lambda **kw: dict({"schema": 1, "ts": CLOCK, "event": "item.edited", "task": "t1"}, **kw)
    base = [dict(ev(id="1", title="A"), event="item.added"), dict(ev(id="2", title="B"), event="item.added")]
    p = m.replay(base + [ev(id="1", title="A2", deps=["2"], lane=3)], "t1")
    assert (p["items"][0]["title"], p["items"][0]["deps"], p["items"][0]["lane"], p["applied"]) == ("A2", ["2"], "3", 3), p
    for bad in (ev(id="1"), ev(id="1", title=""), ev(id="1", deps="2"), ev(id="9", title="x"),
                ev(id="1", title="x", pr="5"), ev(id="1", title=None, deps=None)):
        p = m.replay(base + [bad], "t1")
        assert (p["ignored"], p["applied"], p["items"][0]["title"]) == (1, 2, "A"), (bad, p)
    refused("no such task", m.emit, REPO, "t7", "gate.passed", verdict="x", home=home)
    refused("bad field", m.emit, "acme", "t1", "gate.passed", verdict="x", home=home)
elif check == "repair":   # <work dir>: a writer that died between its append and its snapshot
    home = os.path.join(args[0], "repair")
    H = home
    fresh(home)
    m.add(REPO, "t1", None, "One", home=home)
    ev = {"schema": 1, "ts": CLOCK, "event": "item.started", "task": "t1", "session": "s", "role": "worker",
          "id": "1", "attempt": 1}
    m.append_line(m.events_path(REPO, "t1", home), json.dumps(ev))
    plan, how = m.current_plan(REPO, "t1", home)
    assert how == "replayed" and plan["items"][0]["status"] == "working", (how, plan)
    stale = open(m.plan_path(REPO, "t1", home), "rb").read()
    m.rebuild(REPO, "t1", home)
    plan2, how = m.current_plan(REPO, "t1", home)
    assert how == "snapshot" and plan2 == plan and same(home) == plan
    assert open(m.plan_path(REPO, "t1", home), "rb").read() != stale
    # the next writer repairs it too, a refused one included
    m.append_line(m.events_path(REPO, "t1", home), json.dumps(dict(ev, event="item.blocked")))
    refused("transition", emit, home, "item.ready", id="1", pr=1, sha="a")
    assert m.current_plan(REPO, "t1", home)[1] == "snapshot" and same(home)["items"][0]["status"] == "blocked"
    # a torn end (a writer killed mid-write): the next record is glued onto it and read back
    with open(m.events_path(REPO, "t1", home), "ab") as f:
        f.write(b'{"schema":1,"ts":"2026-12-01T09:00:00Z","eve')
    assert m.current_plan(REPO, "t1", home)[1] == "snapshot"   # a torn line is not a record
    emit(home, "item.answered", id="1")
    recs, st = m.read_events(m.events_path(REPO, "t1", home))
    assert st["glued"] == 1 and recs[-1]["event"] == "item.answered" and same(home)["items"][0]["status"] == "working"
    # a snapshot that cannot be written (plan.json is a folder): a refusal still says its reason;
    # a write that landed raises the OSError, and the next writer repairs the snapshot
    os.remove(m.plan_path(REPO, "t1", home))
    os.makedirs(m.plan_path(REPO, "t1", home))
    refused("transition", emit, home, "item.answered", id="1")
    n = len(m.read_events(m.events_path(REPO, "t1", home))[0])
    try:
        emit(home, "item.blocked", id="1")
    except OSError:
        pass
    else:
        raise AssertionError("a snapshot that could not be written passed")
    assert len(m.read_events(m.events_path(REPO, "t1", home))[0]) == n + 1
    os.rmdir(m.plan_path(REPO, "t1", home))
    m.rebuild(REPO, "t1", home)
    assert same(home)["items"][0]["status"] == "blocked"
    emit(home, "item.answered", id="1")
    # a lost, broken or foreign plan.json is rewritten; an identical one is left alone
    for junk in (None, b"{", b'{"schema": 2, "items": []}'):
        if junk is None:
            os.remove(m.plan_path(REPO, "t1", home))
        else:
            open(m.plan_path(REPO, "t1", home), "wb").write(junk)
        assert m.current_plan(REPO, "t1", home)[1] == "replayed"
        m.rebuild(REPO, "t1", home)
        same(home)
    mt = os.stat(m.plan_path(REPO, "t1", home)).st_mtime_ns
    time.sleep(0.05)
    m.rebuild(REPO, "t1", home)
    assert os.stat(m.plan_path(REPO, "t1", home)).st_mtime_ns == mt
    td = m.task_dir(REPO, "t1", home)
    assert sorted(os.listdir(td)) == ["events.jsonl", "plan.json", "task.json"], os.listdir(td)   # no .lock or .tmp left
elif check == "hold":   # <lock|lipok> <file> <seconds> <ready file> [<lipok.py source>]: hold a lock
    kind, f, secs, ready = args[0], args[1], float(args[2]), args[3]
    lock = lipok(args[4]).file_lock if kind == "lipok" else m.file_lock
    with lock(f):
        open(ready, "w").write("held")
        time.sleep(secs)
    sys.exit(0)
elif check == "locks":   # <work dir> <lipok_state.py source>: one lock with lipok.py's file_lock
    w, src = args
    lk = lipok(src)
    home = os.path.join(w, "locks")
    H = home
    fresh(home)
    m.add(REPO, "t1", None, "One", home=home)
    pp = str(m.plan_path(REPO, "t1", home))
    tj = os.path.join(m.task_dir(REPO, "t1", home), "task.json")

    def held(kind, f, secs=1.5):
        ready = os.path.join(w, f"ready-{kind}")
        if os.path.exists(ready):
            os.remove(ready)
        p = subprocess.Popen([sys.executable, "-I", os.path.abspath(__file__), path, "hold", kind, f,
                              str(secs), ready, src])
        end = time.time() + 20
        while not os.path.exists(ready):
            assert time.time() < end and p.poll() is None, "the holder did not start"
            time.sleep(0.02)
        return p

    # lipok.py holds plan.json's lock: emit waits for it, then writes
    p = held("lipok", pp)
    t0 = time.time()
    emit(home, "item.started", id="1", attempt=1)
    waited = time.time() - t0
    assert p.wait() == 0 and waited > 0.8, waited
    # this module holds it: lipok.py's file_lock waits
    p = held("lock", pp)
    t0 = time.time()
    with lk.file_lock(pp):
        waited = time.time() - t0
    assert p.wait() == 0 and waited > 0.8, waited
    # task.json: lipok.py's lock (the one task-set takes) holds bump_plan_version back
    p = held("lipok", tj)
    t0 = time.time()
    assert m.bump_plan_version(REPO, "t1", home) == 3
    waited = time.time() - t0
    assert p.wait() == 0 and waited > 0.8, waited
    # the lock file: <path>.lock holding "<pid> <UTC time>" and a line end (CRLF on Windows, where
    # os.open's descriptor is in text mode), the form lipok.py's own lock file has; gone after
    form = r"[0-9]+ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z" + ("\r\n" if os.name == "nt" else "\n")
    with lk.file_lock(pp):
        theirs = open(pp + ".lock", "rb").read().decode()
    with m.file_lock(pp):
        body = open(pp + ".lock", "rb").read().decode()
        assert m.re.fullmatch(form, body) and m.re.fullmatch(form, theirs), (body, theirs)
        assert body.split()[0] == theirs.split()[0] == str(os.getpid())
        try:
            with m.file_lock(pp, timeout=0.3):
                raise AssertionError("taken twice")
        except m.Refused as e:
            assert e.reason == "locked", e
        try:
            with lk.file_lock(pp, timeout=0.3):
                raise AssertionError("lipok.py took a held lock")
        except lk.Refused:
            pass
    assert not os.path.exists(pp + ".lock")
    # a lock left by a killed process (older than 120 s) is taken over
    open(pp + ".lock", "w").write("99999 2026-01-01T00:00:00Z\n")
    old = time.time() - 300
    os.utime(pp + ".lock", (old, old))
    emit(home, "item.blocked", id="1")
    assert not os.path.exists(pp + ".lock")
    same(home)
elif check == "worker":   # <home> <tag> <n>: add, hand out, start and emit, n times
    home, tag, n = args[0], args[1], int(args[2])
    for i in range(n):
        new = m.add(REPO, "t1", None, f"w{tag}-{i}", session=f"local_w{tag}", role="worker", home=home)
        m.set_status(REPO, "t1", new, "handed_out", chunk="K1", lane=tag, home=home)
        m.set_status(REPO, "t1", new, "working", session=f"local_w{tag}", role="worker", home=home)
        m.emit(REPO, "t1", "gate.passed", verdict=f"{tag}-{i}", home=home)
elif check == "task-setter":   # <home> <lipok_state.py source> <n>: lipok.py task-set, n times
    os.environ["LIPOK_HOME"] = args[0]
    lk = lipok(args[1])
    for i in range(int(args[2])):
        lk.cmd_task_set(["--repo", REPO, f"item_profile=v{i}"])
elif check == "concurrent":   # <work dir> <lipok_state.py source>
    w, src = args
    home = os.path.join(w, "concurrent")
    H = home
    td = fresh(home)
    os.makedirs(os.path.join(home, "projects", "acme-widgets"), exist_ok=True)
    open(os.path.join(home, "projects", "acme-widgets", "active"), "w").write("t1\n")
    n = 25
    me = [sys.executable, "-I", os.path.abspath(__file__), path]
    procs = [subprocess.Popen(me + ["worker", home, str(t), str(n)]) for t in (1, 2)]
    procs.append(subprocess.Popen(me + ["task-setter", home, src, str(n)]))
    assert [p.wait() for p in procs] == [0, 0, 0]
    plan = same(home)
    recs, st = m.read_events(m.events_path(REPO, "t1", home))
    assert st["records"] == st["lines"] == 1 + 4 * 2 * n and st["invalid"] == st["torn"] == st["glued"] == 0, st
    assert [i["id"] for i in plan["items"]] == [str(k) for k in range(1, 2 * n + 1)], plan["items"]
    assert sorted(i["title"] for i in plan["items"]) == sorted(f"w{t}-{i}" for t in (1, 2) for i in range(n))
    assert all(i["status"] == "working" and i["lane"] == i["title"][1] and i["owner"] == "local_w" + i["title"][1]
               for i in plan["items"]), plan["items"]
    assert plan["events"] == len(recs) and plan["ignored"] == 0
    for t in "12":   # each writer's items in its own order
        mine = [int(i["id"]) for i in plan["items"] if i["title"].startswith(f"w{t}-")]
        assert mine == sorted(mine) and [i["title"] for i in sorted(plan["items"], key=lambda i: int(i["id"]))
                                         if i["title"].startswith(f"w{t}-")] == [f"w{t}-{k}" for k in range(n)]
    data = json.loads(open(os.path.join(td, "task.json"), encoding="utf-8").read())
    assert (data["plan_version"], data["item_profile"]) == (1 + 2 * n, f"v{n - 1}"), data
    assert sorted(os.listdir(td)) == ["events.jsonl", "plan.json", "task.json"], os.listdir(td)
elif check == "watch":   # <fixtures dir> <work dir>: watch.notified and watch.acked, history only
    fx, w = args
    home = os.path.join(w, "watch")
    H = home
    fresh(home)
    m.add(REPO, "t1", None, "One", home=home)
    m.add(REPO, "t1", None, "Two", deps=["1"], home=home)
    emit(home, "item.handed_out", id="1", chunk="K1", lane=1)
    emit(home, "chunk.handed_out", chunk="K1", lane=1)
    before = same(home)

    def rest(plan):   # what a history event must leave alone: all but the counts it moves
        return {k: v for k, v in plan.items() if k not in ("events", "keys", "log")}
    rec = emit(home, "watch.notified", seq=0, batch="item.ready 1 #12; pr.merged #41", watcher="watch-1",
               key="watch:watch-1:0", session="local_wk1", role="worker")
    assert (rec["event"], rec["seq"], rec["batch"], rec["watcher"], rec["key"]) == (
        "watch.notified", 0, "item.ready 1 #12; pr.merged #41", "watch-1", "watch:watch-1:0"), rec
    after = same(home)
    assert rest(after) == rest(before) and after["events"] == before["events"] + 1, (before, after)
    assert after["keys"] == sorted(before["keys"] + ["watch:watch-1:0"])
    # the same notification again (a watcher restarted before it saw its own line): one event
    n = len(log(home))
    assert emit(home, "watch.notified", seq=0, batch="other text", watcher="watch-1",
                key="watch:watch-1:0") == m.DUPLICATE
    assert len(log(home)) == n
    rec = emit(home, "watch.acked", seq=0, watcher="watch-1", key="ack:watch-1:0")
    assert (rec["event"], rec["seq"], rec["watcher"]) == ("watch.acked", 0, "watch-1"), rec
    assert emit(home, "watch.acked", seq=0, watcher="watch-1", key="ack:watch-1:0") == m.DUPLICATE
    emit(home, "watch.acked", seq=7, watcher="watch-1")   # no key; a seq never notified: not checked
    emit(home, "watch.notified", seq=1, batch="x" * m.BATCH_MAX, watcher="w" * m.WATCHER_MAX,
         key="k" * m.KEY_MAX)   # every bound at its limit still fits one line
    after = same(home)
    assert rest(after) == rest(before) and after["events"] == before["events"] + 4
    recs, _ = m.read_events(m.events_path(REPO, "t1", home))   # kept in the log, in order
    assert [r["event"] for r in recs if r["event"].startswith("watch.")] == [
        "watch.notified", "watch.acked", "watch.acked", "watch.notified"], recs
    # the refusals: nothing appended (refused() checks the log)
    ok = {"seq": 2, "batch": "b", "watcher": "watch-1"}
    for k in ("seq", "batch", "watcher"):
        refused("missing field", emit, home, "watch.notified", **{x: v for x, v in ok.items() if x != k})
    refused("missing field", emit, home, "watch.acked")
    refused("missing field", emit, home, "watch.acked", seq=1)
    refused("missing field", emit, home, "watch.acked", watcher="watch-1")
    for k, v in (("seq", -1), ("seq", "3"), ("seq", True), ("seq", 1.0),
                 ("watcher", ""), ("watcher", "w" * (m.WATCHER_MAX + 1)), ("watcher", "a b"),
                 ("watcher", "../x"), ("watcher", ".hidden"), ("watcher", 3),
                 ("batch", ""), ("batch", "x" * (m.BATCH_MAX + 1)), ("batch", ["a"]), ("key", "a b")):
        refused("bad field", emit, home, "watch.notified", **dict(ok, **{k: v}))
    refused("bad field", emit, home, "watch.acked", seq=-1, watcher="watch-1")
    refused("bad field", emit, home, "watch.acked", seq=1, watcher="")
    refused("too long", emit, home, "watch.notified", **dict(ok, batch="\u00e9" * 1000))   # \u00e9 escaped: 6 bytes
    for e, f in (("watch.notified", {"id": "1"}), ("watch.notified", {"mood": "x"}),
                 ("watch.acked", {"batch": "b"}), ("watch.acked", {"pr": 3})):
        base = ok if e == "watch.notified" else {"seq": 1, "watcher": "watch-1"}
        refused("unknown field", emit, home, e, **dict(base, **f))
    refused("bad field", emit, home, "watch.acked", seq=1, watcher="watch-1", migrated=True)
    # no plan effect: the same item and chunk events with and without watch events between them
    # give the same plan but for the event count; incremental == full replay at every step (same).
    # The clock is fixed: the two plans hold the times their records were stamped with
    # (imported_at, added_at), which a real clock can put on either side of a second.
    m.now = lambda: CLOCK
    a, b = os.path.join(w, "watch-a"), os.path.join(w, "watch-b")
    for hm in (a, b):
        fresh(hm)
        m.add(REPO, "t1", None, "One", home=hm)
        if hm == a:
            emit(hm, "watch.notified", seq=0, batch="b", watcher="w1")
        m.set_status(REPO, "t1", "1", "handed_out", chunk="K1", lane=1, home=hm)
        if hm == a:
            emit(hm, "watch.acked", seq=0, watcher="w1")
            same(hm)
        m.set_status(REPO, "t1", "1", "working", home=hm)
    pa, pb = same(a), same(b)
    assert rest(pa) == rest(pb) and pa["events"] == pb["events"] + 2, (pa, pb)
    assert (pa["applied"], pa["ignored"], pa["unknown"]) == (pb["applied"], pb["ignored"], pb["unknown"])
    # a watch event is not a plan change: it does not import the plan task.json names
    fresh(home, plan=os.path.join(fx, "flat.md"))
    emit(home, "watch.notified", seq=0, batch="b", watcher="w1")
    plan = same(home)
    assert plan["items"] == [] and plan["imported_at"] is None and plan["events"] == 1, plan
    # a replay of another task's watch events counts them and changes nothing else
    rec = m.make_record("t2", "watch.acked", seq=0, watcher="w1")
    p = m.replay([rec], "t1")
    assert (p["events"], p["applied"], p["ignored"], p["unknown"], p["items"]) == (1, 0, 0, 0, []), p
elif check == "keys":   # <work dir>: idempotency keys
    home = os.path.join(args[0], "keys")
    H = home
    fresh(home)
    m.add(REPO, "t1", None, "One", home=home)
    # the same command twice leaves one event: emit, set_status and add
    first = emit(home, "gate.passed", verdict="PASS", key="gate:1")
    assert first["key"] == "gate:1"
    before = log(home)
    assert emit(home, "gate.passed", verdict="PASS", key="gate:1") == m.DUPLICATE
    assert log(home) == before
    assert m.set_status(REPO, "t1", "1", "merged", pr=32, key="book:32", home=home)["event"] == "item.merged"
    before = log(home)
    # a duplicate is not checked against the rules: merged -> merged would be a transition refusal
    assert m.set_status(REPO, "t1", "1", "merged", pr=32, key="book:32", home=home) == m.DUPLICATE
    # ... nor checked against anything else: a taken key on an id the plan does not have
    assert m.set_status(REPO, "t1", "77", "dropped", key="book:32", home=home) == m.DUPLICATE
    assert emit(home, "item.dropped", id="77", key="book:32") == m.DUPLICATE
    assert log(home) == before
    assert m.add(REPO, "t1", None, "Two", key="add:two", home=home) == "2"
    assert m.add(REPO, "t1", None, "Two", key="add:two", home=home) == m.DUPLICATE
    assert [i["id"] for i in same(home)["items"]] == ["1", "2"]
    # a key names one command, whatever event carries it
    assert emit(home, "item.blocked", id="2", key="gate:1") == m.DUPLICATE
    # a refused event takes no key: the command can run again once it is allowed
    refused("transition", emit, home, "item.blocked", id="2", key="block:2")
    emit(home, "item.handed_out", id="2", chunk="K1", lane=1)
    assert emit(home, "item.blocked", id="2", key="block:2")["event"] == "item.blocked"
    # a key a writer appended before it died (no snapshot) is found in the log after the offset
    ev = {"schema": 1, "ts": CLOCK, "event": "gate.failed", "task": "t1", "session": None, "role": "user",
          "verdict": "FAIL", "key": "gate:crashed"}
    m.append_line(m.events_path(REPO, "t1", home), json.dumps(ev))
    before = log(home)
    assert emit(home, "gate.failed", verdict="FAIL", key="gate:crashed") == m.DUPLICATE
    assert log(home) == before
    # ... and a key of another task's record (a stray line) is not this task's
    m.append_line(m.events_path(REPO, "t1", home), json.dumps(dict(ev, task="t2", key="gate:t2")))
    assert emit(home, "gate.failed", verdict="FAIL", key="gate:t2")["key"] == "gate:t2"
    plan = same(home)
    assert plan["keys"] == sorted(["gate:1", "book:32", "add:two", "block:2", "gate:crashed", "gate:t2"]), plan["keys"]
    recs, _ = m.read_events(m.events_path(REPO, "t1", home))
    mine = [r["key"] for r in recs if r.get("task") == "t1" and "key" in r]
    assert sorted(mine) == plan["keys"], mine   # each key once in the log
    # keys: 1 to 200 printable ASCII characters, no space; refused before anything is read
    for bad in ("", "a b", "x" * 201, "\u00e9", "tab\tkey", 5, True, ["k"]):
        refused("bad field", emit, home, "gate.passed", verdict="x", key=bad)
        refused("bad field", m.add, REPO, "t1", None, "X", key=bad, home=home)
        refused("bad field", m.set_status, REPO, "t1", "2", "dropped", key=bad, home=home)
    long_key = "k:" + "x" * 198
    assert emit(home, "gate.passed", verdict="x", key=long_key)["key"] == long_key
    assert emit(home, "gate.passed", verdict="x", key=long_key) == m.DUPLICATE
    # a record line with a key stays within the line limit: refused as too long, never cut
    refused("too long", m.add, REPO, "t1", None, "t" * 3800, key="k" * 200, home=home)
    # a record whose key is not a key (a hand edit) is no key: replay passes over it
    m.append_line(m.events_path(REPO, "t1", home), json.dumps(dict(ev, key="has space")))
    assert "has space" not in m.rebuild(REPO, "t1", home)["keys"]
    # migrate's case: keyed records of any type, run twice (a re-run, or racing a live command):
    # each record whose key is in the log is passed over, the others written once
    def migrate(ctx):
        for n in ("1", "2"):
            ctx.put(m.make_record("t1", "item.dropped", id=n, migrated=True, key=f"migrate:item.dropped:{n}"),
                    imported=True, skip_duplicate=True)
        ctx.put(m.make_record("t1", "chunk.done", chunk="K9", migrated=True, key="migrate:chunk.done:K9"),
                imported=True, skip_duplicate=True)
        ctx.put(m.make_record("t1", "gate.passed", verdict="x", migrated=True, key="gate:1"),
                imported=True, skip_duplicate=True)   # a live command's key: passed over
    out, _ = m._write(REPO, "t1", home, migrate)
    assert [r["event"] for r in out] == ["item.dropped", "item.dropped", "chunk.done"], out
    before = log(home)
    out, _ = m._write(REPO, "t1", home, migrate)
    assert out == [] and log(home) == before
    it = items(same(home))
    assert (it["1"]["status"], it["2"]["status"]) == ("dropped", "dropped")
elif check == "key-worker":   # <home> <n>: add and emit n keyed commands, the same keys as the other
    home, n = args[0], int(args[1])
    for i in range(n):
        m.add(REPO, "t1", None, f"item {i}", key=f"add:{i}", home=home)
        m.emit(REPO, "t1", "gate.passed", verdict=f"v{i}", key=f"gate:{i}", home=home)
elif check == "keys-concurrent":   # <work dir>: two processes run the same keyed commands
    home = os.path.join(args[0], "keys-concurrent")
    H = home
    fresh(home)
    n = 30
    me = [sys.executable, "-I", os.path.abspath(__file__), path]
    procs = [subprocess.Popen(me + ["key-worker", home, str(n)]) for _ in range(2)]
    assert [p.wait() for p in procs] == [0, 0]
    plan = same(home)
    recs, st = m.read_events(m.events_path(REPO, "t1", home))
    keys = [r["key"] for r in recs if "key" in r]
    assert len(keys) == len(set(keys)) == 2 * n, len(keys)   # each key appended once
    assert st["records"] == st["lines"] == 1 + 2 * n and st["glued"] == st["torn"] == 0, st
    assert sorted(i["title"] for i in plan["items"]) == sorted(f"item {i}" for i in range(n))
    assert len(plan["keys"]) == 2 * n
elif check == "incremental":   # <work dir>: plan.json from its offset == a full replay, and when not
    home = os.path.join(args[0], "incremental")
    H = home
    fresh(home)
    reads = []
    orig = m._read_from

    def spy(p, start):
        data = orig(p, start)
        reads.append((start, len(data)))
        return data
    m._read_from = spy
    m.add(REPO, "t1", None, "One", home=home)
    lines = [json.dumps({"schema": 1, "ts": CLOCK, "event": "gate.passed", "task": "t1", "session": None,
                         "role": "user", "verdict": f"v{i}"}) for i in range(300)]
    with open(m.events_path(REPO, "t1", home), "ab") as f:
        f.write(("\n".join(lines) + "\n").encode())
    m.rebuild(REPO, "t1", home)
    size = os.path.getsize(m.events_path(REPO, "t1", home))
    pp = m.plan_path(REPO, "t1", home)

    def incremental(fn, *a, **kw):
        """fn reads only the log after plan.json's offset (and the window before it), never from 0."""
        reads.clear()
        out = fn(*a, **kw)
        assert reads and all(s > 0 for s, _n in reads), reads
        return out

    def full(fn, *a, **kw):
        """fn replays the log from its first byte."""
        reads.clear()
        out = fn(*a, **kw)
        assert any(s == 0 and n >= size for s, n in reads), reads
        return out

    def plan_text():
        return open(pp, "rb").read()
    # a plain write: only the bytes after the offset are read, and the snapshot is the full replay
    incremental(emit, home, "item.started", id="1", attempt=1)
    assert all(n < 1024 for _s, n in reads), reads
    same(home)
    for k in range(5):
        incremental(emit, home, "gate.passed", verdict=f"w{k}")
        same(home)
    assert incremental(m.current_plan, REPO, "t1", home)[1] == "snapshot"
    # a crash between append and snapshot: the reader applies the tail in memory, the writer too
    m.append_line(m.events_path(REPO, "t1", home), json.dumps(
        {"schema": 1, "ts": CLOCK, "event": "item.blocked", "task": "t1", "session": None, "role": "user", "id": "1"}))
    plan, how = incremental(m.current_plan, REPO, "t1", home)
    assert how == "replayed" and plan == m.replay_log(m.events_path(REPO, "t1", home), "t1")
    assert plan["items"][0]["status"] == "blocked"
    incremental(emit, home, "item.answered", id="1")
    same(home)
    # a torn tail: not applied (the offset stops before it); the next record is glued onto it
    with open(m.events_path(REPO, "t1", home), "ab") as f:
        f.write(b'{"schema":1,"ts":"2026-12-01T09:00:00Z","event":"gate.pa')
    assert incremental(m.current_plan, REPO, "t1", home)[1] == "snapshot"
    incremental(emit, home, "gate.passed", verdict="after torn")
    recs, st = m.read_events(m.events_path(REPO, "t1", home))
    assert st["glued"] == 1 and recs[-1]["verdict"] == "after torn"
    same(home)
    # a torn tail and then a writer that died after its append: glued, applied from the offset
    with open(m.events_path(REPO, "t1", home), "ab") as f:
        f.write(b'{"schema":1,"ts":"2026-')
    m.append_line(m.events_path(REPO, "t1", home), json.dumps(
        {"schema": 1, "ts": CLOCK, "event": "item.blocked", "task": "t1", "session": None, "role": "user", "id": "1"}))
    incremental(emit, home, "item.answered", id="1")
    same(home)
    # a fragment that is a whole object without its newline: torn now, read back once glued
    with open(m.events_path(REPO, "t1", home), "ab") as f:
        f.write(json.dumps({"schema": 1, "ts": CLOCK, "event": "gate.failed", "task": "t1", "session": None,
                            "role": "user", "verdict": "whole", "key": "whole:1"}).encode())
    incremental(emit, home, "gate.passed", verdict="glued to a whole one")
    assert "whole:1" in same(home)["keys"]
    assert emit(home, "gate.failed", verdict="whole", key="whole:1") == m.DUPLICATE
    # offset-mismatched: the snapshot no longer describes the log, so a full replay
    data = open(m.events_path(REPO, "t1", home), "rb").read()
    cut = data[:data.rstrip(b"\n").rfind(b"\n") + 1]   # the last line removed: shorter than the offset
    open(m.events_path(REPO, "t1", home), "wb").write(cut)
    assert full(m.current_plan, REPO, "t1", home)[1] == "replayed"
    full(emit, home, "gate.passed", verdict="after a cut")
    same(home)
    data = open(m.events_path(REPO, "t1", home), "rb").read()   # the same length, its end rewritten
    open(m.events_path(REPO, "t1", home), "wb").write(data[:-4] + b'Z"}\n' if data.endswith(b'"}\n') else data)
    assert data != open(m.events_path(REPO, "t1", home), "rb").read()
    full(emit, home, "gate.passed", verdict="after a rewrite")
    same(home)
    good = json.loads(plan_text())
    for name, bad in (
            ("an older writer's (no log)", {k: v for k, v in good.items() if k != "log"}),
            ("no writer", {k: v for k, v in good.items() if k != "writer"}),
            ("a writer without imported_source", dict(good, writer={k: v for k, v in good["writer"].items()
                                                                     if k != "imported_source"})),
            ("another segment", dict(good, log=dict(good["log"], segment=1))),
            ("a segment that is not a number", dict(good, log=dict(good["log"], segment="0"))),
            ("an offset past the end", dict(good, log=dict(good["log"], offset=good["log"]["offset"] + 10))),
            ("an offset inside a line", dict(good, log=dict(good["log"], offset=good["log"]["offset"] - 3, tail=
                __import__("hashlib").sha256(open(m.events_path(REPO, "t1", home), "rb").read()[
                    good["log"]["offset"] - 67:good["log"]["offset"] - 3]).hexdigest()))),
            ("a bad tail", dict(good, log=dict(good["log"], tail="0" * 64))),
            ("another task", dict(good, task="t2")),
            ("bad keys", dict(good, keys=["a b"])),
            ("an item without its keys", dict(good, items=[{"id": "1"}])),
            ("a bad attempts", dict(good, writer=dict(good["writer"], attempts={"1": 0}))),
            ("older replay rules", dict(good, log=dict(good["log"], rules=0))),
            ("a status replay never gives", dict(good, items=[dict(good["items"][0], status="bogus")])),
            ("a parent that is not the id's", dict(good, items=[dict(good["items"][0], parent="9")]))):
        open(pp, "w", encoding="utf-8", newline="\n").write(m.dump_plan(bad))   # sealed: the check named fails
        full(emit, home, "gate.passed", verdict=name)
        same(home)
        incremental(emit, home, "gate.passed", verdict=name + ", then")   # rewritten: back to the offset
        same(home)
    # a hand edit of plan.json (its seal no longer holds): replayed in full, the edit undone
    raw = plan_text()
    open(pp, "wb").write(raw.replace(b'"title": "One"', b'"title": "HAND"', 1))
    assert plan_text() != raw
    full(m.current_plan, REPO, "t1", home)
    full(emit, home, "gate.passed", verdict="after a hand edit")
    assert items(same(home))["1"]["title"] == "One"
    os.remove(pp)
    full(m.current_plan, REPO, "t1", home)
    full(emit, home, "gate.passed", verdict="no plan.json")
    same(home)
    # a hand edit that keeps the log's end is not seen by the offset check; rebuild replays in full
    data = open(m.events_path(REPO, "t1", home), "rb").read()
    assert data.count(b'"title":"One"') == 1
    open(m.events_path(REPO, "t1", home), "wb").write(data.replace(b'"title":"One"', b'"title":"Uno"', 1))
    assert items(json.loads(plan_text()))["1"]["title"] == "One"
    full(m.rebuild, REPO, "t1", home)
    assert items(same(home))["1"]["title"] == "Uno"
    # the same writes into a home whose plan.json is removed before each: byte for byte the same
    a, b = os.path.join(args[0], "inc-a"), os.path.join(args[0], "inc-b")
    for h in (a, b):
        fresh(h)
    m.now = lambda: CLOCK
    steps = [("add", None, "P"), ("add", "1", "C"), ("set", "1.1", "handed_out", {"chunk": "K1", "lane": 1}),
             ("set", "1.1", "working", {}), ("emit", "gate.passed", {"verdict": "x", "key": "g:1"}),
             ("set", "1.1", "blocked", {}), ("set", "1.1", "working", {}), ("set", "1.1", "ready", {"pr": 3, "sha": "abc"}),
             ("emit", "chunk.handed_out", {"chunk": "K1", "lane": 1}), ("set", "1.1", "merged", {"key": "book:3"}),
             ("emit", "chunk.done", {"chunk": "K1"}), ("add", None, "Q")]
    for step in steps:
        for h in (a, b):
            if h == b and os.path.exists(m.plan_path(REPO, "t1", h)):
                os.remove(m.plan_path(REPO, "t1", h))
            if step[0] == "add":
                m.add(REPO, "t1", step[1], step[2], home=h)
            elif step[0] == "set":
                m.set_status(REPO, "t1", step[1], step[2], home=h, **step[3])
            else:
                m.emit(REPO, "t1", step[1], home=h, **step[2])
        assert log(a) == log(b) and open(m.plan_path(REPO, "t1", a), "rb").read() == \
            open(m.plan_path(REPO, "t1", b), "rb").read(), step
        same(a)
elif check == "cost":   # <work dir> <timing file>: emit reads the new bytes only, on 5k and 50k logs
    home = os.path.join(args[0], "cost")
    H = home
    fresh(home)
    m.add(REPO, "t1", None, "Zero", home=home)
    lines = []
    for i in range(2, 1001):
        lines.append({"schema": 1, "ts": CLOCK, "event": "item.added", "task": "t1", "session": "s",
                      "role": "manager", "id": str(i), "title": f"Item {i} with a title of some length"})
    for i in range(1, 1001):
        for e, f in (("item.handed_out", {"chunk": "K1", "lane": "1"}), ("item.started", {"attempt": 1}),
                     ("item.ready", {"pr": i, "sha": f"{i:07x}"}), ("item.merged", {"pr": i})):
            lines.append(dict({"schema": 1, "ts": CLOCK, "event": e, "task": "t1", "session": "s",
                               "role": "worker", "id": str(i)}, **f))
    ep = m.events_path(REPO, "t1", home)
    with open(ep, "ab") as fh:
        fh.write(b"".join(json.dumps(r).encode() + b"\n" for r in lines))
    m.add(REPO, "t1", None, "Last", home=home)
    reads = []
    orig = m._read_from

    def spy(p, start):
        data = orig(p, start)
        reads.append((start, len(data)))
        return data
    m._read_from = spy

    def measure(tag):
        """Five emits and one add on the log as it is: their times, and the log bytes each read."""
        t0 = time.perf_counter()
        m.rebuild(REPO, "t1", home)   # the full replay every emit made before the offset
        t_full = time.perf_counter() - t0
        events = same(home)["events"]
        times, worst_read = [], 0
        for k in range(5):
            reads.clear()
            size = os.path.getsize(ep)
            t0 = time.perf_counter()
            emit(home, "gate.passed", verdict=f"{tag}{k}")
            times.append(time.perf_counter() - t0)
            new = os.path.getsize(ep) - size
            # two reads (before and after the append), each the window before the offset and
            # what follows it: the event's own line, never the log
            assert len(reads) == 2 and all(s > 0 for s, _n in reads), reads
            assert reads[0][1] == m.LOG_WINDOW and reads[1][1] == m.LOG_WINDOW + new, (reads, new)
            worst_read = max(worst_read, sum(n for _s, n in reads))
        reads.clear()
        t0 = time.perf_counter()
        m.add(REPO, "t1", "1001", f"Sub {tag}", home=home)
        t_add = time.perf_counter() - t0
        assert all(s > 0 for s, _n in reads), reads
        same(home)
        return events, os.path.getsize(ep), t_full, times, t_add, worst_read
    small = measure("a")
    with open(ep, "ab") as fh:   # 45000 more history lines: the log grows, the plan does not
        fh.write(b"".join(json.dumps({"schema": 1, "ts": CLOCK, "event": "gate.passed", "task": "t1",
                                      "session": "s", "role": "worker", "verdict": f"bulk{i}"}).encode() + b"\n"
                          for i in range(45000)))
    big = measure("b")
    assert big[0] >= 50000 and small[0] >= 5000
    with open(args[1], "w") as f:
        for events, size, t_full, times, t_add, worst_read in (small, big):
            f.write(f"TIMING emit on a {events}-event log ({size // 1024} KiB): best {min(times) * 1000:.0f} ms, "
                    f"worst {max(times) * 1000:.0f} ms of 5, {worst_read} log bytes read; add {t_add * 1000:.0f} ms; "
                    f"a full replay (rebuild) {t_full * 1000:.0f} ms\n")
    assert max(small[3]) < 1.0 and max(big[3]) < 1.0 and small[4] < 1.0 and big[4] < 1.0, (small, big)
elif check == "cli":   # <work dir> <fixtures dir>: the write commands from a shell
    w, fx = args
    home = os.path.join(w, "cli")
    H = home
    fresh(home)
    env = dict(os.environ, LIPOK_HOME=home)
    S = [sys.executable, "-I", path]

    def run(*a):
        r = subprocess.run(S + list(a), env=env, capture_output=True, text=True)
        return r.returncode, r.stdout.strip().splitlines()[-1] if r.stdout.strip() else ""
    assert run("import", REPO, "t1", os.path.join(fx, "nested.md")) == (0, "IMPORTED items=9")
    assert run("add", REPO, "t1", "1.2", "Detail B3", "1.1") == (0, "ADDED 1.2.3")
    assert run("add", REPO, "t1", "-", "Four", "key=add:four") == (0, "ADDED 4")
    assert run("add", REPO, "t1", "-", "Four", "key=add:four") == (0, "DUPLICATE key=add:four")
    assert run("add", REPO, "t1", "-", "Four", "", "x") [0] == 2
    assert run("set", REPO, "t1", "4", "handed_out", "chunk=K2", "lane=1") == (0, "SET 4 handed_out (item.handed_out)")
    assert run("set", REPO, "t1", "4", "working", "session=local_w1", "role=worker") == (0, "SET 4 working (item.started)")
    assert run("emit", REPO, "t1", "item.ready", "id=4", "pr=12", "sha=abc", "key=ready:4") == (0, "EMITTED item.ready")
    assert run("emit", REPO, "t1", "item.ready", "id=4", "pr=12", "sha=abc", "key=ready:4") == (0, "DUPLICATE key=ready:4")
    assert run("set", REPO, "t1", "4", "ready", "pr=12", "sha=abc", "key=ready:4") == (0, "DUPLICATE key=ready:4")
    assert run("emit", REPO, "t1", "gate.passed", "verdict=x", "key=a b")[0] == 4
    assert run("emit", REPO, "t1", "item.edited", "id=4", "deps=1,2") == (0, "EMITTED item.edited")
    assert run("emit", REPO, "t1", "item.edited", "id=1", "deps=4") == (4, "REFUSED cycle: 1 -> 4 -> ... -> 1")
    assert run("set", REPO, "t1", "4", "pending") == (4, "REFUSED bad field: status 'pending': there is no return to pending")
    assert run("emit", REPO, "t1", "item.started", "id=4", "attempt=x")[0] == 4
    assert run("emit", REPO, "t1", "item.blocked", "id") [0] == 2
    assert run("emit", REPO, "t1", "watch.notified", "seq=3", "batch=item.ready 4", "watcher=w1") == (0, "EMITTED watch.notified")
    assert run("emit", REPO, "t1", "watch.acked", "seq=3", "watcher=w1", "key=ack:w1:3") == (0, "EMITTED watch.acked")
    assert run("emit", REPO, "t1", "watch.acked", "seq=x", "watcher=w1") == (4, "REFUSED bad field: seq 'x'")
    assert run("rebuild", REPO, "t1")[1].startswith("REBUILT events=")
    for bad in (["set", REPO, "t1", "4", "ready", "id=2"], ["emit", REPO, "t1", "gate.passed", "verdict=x", "home=" + w],
                ["emit", REPO, "t1", "gate.passed", "task=t2"]):
        assert run(*bad[0:1], *bad[1:])[0] == 2, bad
    assert run("add", REPO, "t1")[0] == 2
    assert run("import", REPO, "t1", os.path.join(fx, "nested.md")) == (4, "REFUSED already imported: t1 imported nested.md")
    it = items(same(home))
    assert (it["4"]["status"], it["4"]["pr"], it["4"]["owner"], it["4"]["deps"], it["1.2.3"]["deps"]) == \
        ("ready", 12, "local_w1", ["1", "2"], ["1.1"]), it["4"]
    recs, _ = m.read_events(m.events_path(REPO, "t1", home))
    assert recs[-1]["role"] == "user" and recs[-1]["session"] is None
elif check == "segments":   # <work dir>: the log rolls into segments past the limit
    w = args[0]
    home = os.path.join(w, "segments")
    H = home
    td = fresh(home)
    os.environ[m.SEGMENT_ENV] = "400"
    ep, pp = m.events_path(REPO, "t1", home), m.plan_path(REPO, "t1", home)
    assert m.segment_limit() == 400
    for bad in ("0", "-5", "x", "", "4e2", "٣"):   # not a positive integer: the constant
        os.environ[m.SEGMENT_ENV] = bad
        assert m.segment_limit() == m.SEGMENT_LIMIT == 8 * 1024 * 1024, bad
    os.environ[m.SEGMENT_ENV] = "400"

    def sealed():
        return sorted(int(n.split(".")[1]) for n in os.listdir(td) if m.SEGMENT_RE.fullmatch(n))

    def whole_log():
        return b"".join(open(p, "rb").read() for _n, p in m.log_segments(ep) if os.path.exists(p))
    # rotation with a tiny limit: every sealed segment holds the limit or more and ends whole
    m.add(REPO, "t1", None, "One", home=home, key="add:one")
    # a log of one file: segment 0 and no base, as before segments; a base on segment 0 is not a
    # snapshot this engine writes, so it is replayed in full
    plan = same(home)
    assert plan["log"]["segment"] == 0 and "base" not in plan["log"] and sealed() == []
    one_file = json.loads(open(pp, "rb").read())
    del one_file["log"]["plan"]
    assert m.current_plan(REPO, "t1", home)[1] == "snapshot"
    open(pp, "w", encoding="utf-8", newline="\n").write(m.dump_plan(dict(one_file, log=dict(one_file["log"], base=0))))
    assert m.current_plan(REPO, "t1", home)[1] == "replayed"
    m.rebuild(REPO, "t1", home)
    m.set_status(REPO, "t1", "1", "handed_out", chunk="K1", lane=1, home=home)
    m.set_status(REPO, "t1", "1", "working", home=home)
    for i in range(29):
        emit(home, "gate.passed", verdict=f"v{i}", key=f"gate:{i}")
        plan = same(home)
        assert plan["log"]["segment"] == m.log_segments(ep)[-1][0]
        assert m.current_plan(REPO, "t1", home)[1] == "snapshot"
    # a reader overtaken by a seal while it reads (no lock) reads again: never half the old layout
    os.environ[m.SEGMENT_ENV] = "100000"
    emit(home, "gate.passed", verdict="a live record", key="gate:29")
    os.environ[m.SEGMENT_ENV] = "400"
    want = m.read_events(ep)
    real_read, hit = m._read_from, []

    def sealing_read(p, start):
        if not hit and os.path.basename(p) != "events.jsonl":   # mid-read: a writer seals the live file
            hit.append(1)
            os.rename(ep, os.path.join(td, f"events.{m.log_segments(ep)[-1][0]}.jsonl"))
        return real_read(p, start)
    m._read_from = sealing_read
    try:
        assert m.read_events(ep) == want and hit
    finally:
        m._read_from = real_read
    m.rebuild(REPO, "t1", home)
    nums = sealed()
    assert nums == list(range(len(nums))) and len(nums) >= 5, nums
    for n in nums:
        b = open(os.path.join(td, f"events.{n}.jsonl"), "rb").read()
        assert len(b) >= 400 and b.endswith(b"\n"), (n, len(b))
    assert [n for n, _p in m.log_segments(ep)] == nums + [nums[-1] + 1]
    assert m.log_segments(os.path.join(td, "other.jsonl")) == [(0, m.pathlib.Path(td, "other.jsonl"))]
    plan = same(home)
    assert plan["log"]["base"] + plan["log"]["offset"] == len(whole_log())
    assert plan["events"] == 34 and len(plan["keys"]) == 31
    # all segments read as one file: the same records, counts and plan as their concatenation
    cat = os.path.join(w, "seg-cat", "t1")
    os.makedirs(cat, exist_ok=True)
    open(os.path.join(cat, "events.jsonl"), "wb").write(whole_log())
    assert m.read_events(ep) == m.read_events(os.path.join(cat, "events.jsonl"))
    one = m.replay_log(os.path.join(cat, "events.jsonl"), "t1")
    seg = m.replay_log(ep, "t1")
    assert one["log"]["segment"] == 0 and "base" not in one["log"]
    assert one["log"]["offset"] == seg["log"]["base"] + seg["log"]["offset"] and one["log"]["tail"] == seg["log"]["tail"]
    assert {k: v for k, v in one.items() if k != "log"} == {k: v for k, v in seg.items() if k != "log"}
    # the CLI reads every segment too
    r = subprocess.run([sys.executable, "-I", path, "events", ep], capture_output=True, text=True)
    assert "records=34" in r.stdout.split(), r.stdout
    r = subprocess.run([sys.executable, "-I", path, "replay", ep], capture_output=True)
    assert r.stdout.replace(b"\r\n", b"\n") == open(pp, "rb").read(), r.stdout[-300:]
    # read_events_from: from 0 it is read_events, with the end, the segments' starts and the hash
    # before the end; from an end it returned, across seals made since, it gives the rest: the two
    # parts are the whole, and every check passes (a seal is not a change of what was read)
    whole_recs, whole_stats = m.read_events(ep)
    recs0, stats0, end0, starts0, tail0 = m.read_events_from(ep, 0)
    assert (recs0, stats0, end0) == (whole_recs, whole_stats, len(whole_log()))
    assert sorted(starts0) == [n for n, _p in m.log_segments(ep)] and starts0[0] == 0
    assert tail0 == __import__("hashlib").sha256(whole_log()[-m.LOG_WINDOW:]).hexdigest()
    empty = m.read_events(os.path.join(w, "none.jsonl"))[1]
    assert m.read_events_from(ep, end0, tail0, starts0)[:3] == ([], empty, end0)
    os.environ[m.SEGMENT_ENV] = "300"
    for k in range(8):   # more records, and more seals
        emit(home, "gate.passed", verdict=f"from {k}")
    os.environ[m.SEGMENT_ENV] = "400"
    assert max(sealed()) >= max(starts0)   # the earlier live segment is sealed now
    recs1, stats1, end1, starts1, tail1 = m.read_events_from(ep, end0, tail0, starts0)
    assert [r["verdict"] for r in recs1] == [f"from {k}" for k in range(8)] and stats1["records"] == 8
    assert recs0 + recs1 == m.read_events(ep)[0] and end1 == len(whole_log())
    assert all(starts1[n] == st0 for n, st0 in starts0.items()), (starts0, starts1)
    assert m.read_events_from(ep, end1 + 10)[2] is None   # shorter than the start: read it whole again
    assert m.read_events_from(ep, end1 - 3)[2] is None    # not a line start
    assert m.read_events_from(ep, end1, "0" * 64)[2] is None   # the bytes before the start changed
    assert m.read_events_from(ep, end1, tail1, {**starts1, max(starts1) + 5: end1})[2] is None   # a segment gone
    moved = dict(starts1)
    moved[max(moved)] += 1
    assert m.read_events_from(ep, end1, tail1, moved)[2] is None   # a segment starts elsewhere
    for bad in (-1, "0", 1.0, True):
        try:
            m.read_events_from(ep, bad)
            raise AssertionError(bad)
        except ValueError:
            pass
    with open(ep, "ab") as f:   # a torn last line: counted in this call only, not read, the end before it
        f.write(b'{"schema":1,"ts":"2026-')
    r = m.read_events_from(ep, end1, tail1, starts1)
    assert r[0] == [] and r[1]["torn"] == r[1]["lines"] == 1 and r[2] == end1 and r[4] == tail1
    emit(home, "gate.passed", verdict="glued on")
    r = m.read_events_from(ep, end1, tail1, starts1)
    assert [x["verdict"] for x in r[0]] == ["glued on"] and r[1]["glued"] == 1 and r[1]["torn"] == 0
    same(home)
    # a log replaced by another, longer one: the hash before the start differs, so read it whole
    cat2 = os.path.join(w, "seg-replaced", "t1")
    os.makedirs(cat2, exist_ok=True)
    rp = os.path.join(cat2, "events.jsonl")
    lines = [json.dumps({"schema": 1, "ts": CLOCK, "event": "gate.passed", "task": "t1", "session": None,
                         "role": "user", "verdict": f"r{k}"}) for k in range(5)]
    open(rp, "w", newline="\n").write("\n".join(lines[:2]) + "\n")
    _r, _s, e, sts, tl = m.read_events_from(rp, 0)
    open(rp, "w", newline="\n").write("\n".join(reversed(lines)) + "\n")   # longer, other bytes
    assert m.read_events_from(rp, e, tl, sts)[2] is None
    assert m.read_events_from(rp, e)[2] is not None   # without the hash it is not seen (documented)
    # a seal in the middle of a read (a writer renames the live file): read again, never a spurious None
    real_read, hit = m._read_from, []

    def sealing(p_, start_):
        if not hit and os.path.basename(p_) == "events.jsonl" and os.path.exists(ep):
            hit.append(1)
            os.rename(ep, os.path.join(td, f"events.{m.log_segments(ep)[-1][0]}.jsonl"))
        return real_read(p_, start_)
    os.environ[m.SEGMENT_ENV] = "100000"
    emit(home, "gate.passed", verdict="live before the seal")
    os.environ[m.SEGMENT_ENV] = "400"
    full = m.read_events_from(ep, 0)
    m._read_from = sealing
    try:
        r = m.read_events_from(ep, full[2], full[4], full[3])
    finally:
        m._read_from = real_read
    assert hit and r[2] == full[2] and r[0] == [], r[:3]
    m.rebuild(REPO, "t1", home)
    # a write right after a rotation reads the window before the offset and the new bytes only
    reads = []
    orig = m._read_from

    def spy(p, start):
        data = orig(p, start)
        reads.append((os.path.basename(p), start, len(data)))
        return data
    m._read_from = spy
    os.environ[m.SEGMENT_ENV] = str(os.path.getsize(ep) + 1) if os.path.exists(ep) else "1"
    nums = sealed()
    emit(home, "gate.passed", verdict="rolls")   # past the limit now: sealed
    assert not os.path.exists(ep) and len(sealed()) == len(nums) + 1
    reads.clear()
    emit(home, "gate.passed", verdict="after the roll")
    assert reads and sum(n for _f, _s, n in reads) < 1024, reads
    assert all(s > 0 or f == "events.jsonl" for f, s, _n in reads), reads   # no sealed file from its start
    m._read_from = orig
    os.environ[m.SEGMENT_ENV] = "400"
    same(home)
    # a key whose first copy is in a sealed segment is still taken: from the snapshot, and after a full replay
    assert m.add(REPO, "t1", None, "One", home=home, key="add:one") == m.DUPLICATE
    assert emit(home, "gate.passed", verdict="v0", key="gate:0") == m.DUPLICATE
    os.remove(pp)
    assert emit(home, "gate.passed", verdict="v1", key="gate:1") == m.DUPLICATE
    assert m.set_status(REPO, "t1", "1", "working", home=home, key="add:one") == m.DUPLICATE
    assert whole_log().count(b'"key":"gate:1"') == 1
    same(home)
    # snapshots whose segment fields do not describe the log are replayed in full
    good = json.loads(open(pp, "rb").read())
    del good["log"]["plan"]
    for name, bad in (("no base past segment 0", {k: v for k, v in good["log"].items() if k != "base"}),
                      ("a base on segment 0", dict(good["log"], segment=0)),
                      ("a base that is not a count", dict(good["log"], base="1")),
                      ("a wrong base", dict(good["log"], base=good["log"]["base"] + 1)),
                      ("a segment the log does not have", dict(good["log"], segment=99)),
                      ("a negative segment", dict(good["log"], segment=-1))):
        open(pp, "w", encoding="utf-8", newline="\n").write(m.dump_plan(dict(good, log=bad)))
        reads.clear()
        m._read_from = spy
        assert m.current_plan(REPO, "t1", home)[1] == "replayed", name
        assert ("events.0.jsonl", 0, os.path.getsize(os.path.join(td, "events.0.jsonl"))) in reads, (name, reads)
        m._read_from = orig
        emit(home, "gate.passed", verdict=name)
        same(home)

    class Crash(Exception):
        pass
    # a crash after the snapshot and before the rename: the next writer seals it
    os.environ[m.SEGMENT_ENV] = "1"
    before = sealed()
    real_rename = m.os.rename

    def crash_rename(a, b):
        raise Crash()
    m.os.rename = crash_rename
    try:
        emit(home, "gate.passed", verdict="crash before the rename")
        raise AssertionError("no crash")
    except Crash:
        pass
    finally:
        m.os.rename = real_rename
    assert sealed() == before and b"crash before the rename" in open(ep, "rb").read()
    same(home)
    assert m.current_plan(REPO, "t1", home)[1] == "snapshot"
    emit(home, "gate.passed", verdict="seals it")
    assert len(sealed()) == len(before) + 1 and not os.path.exists(ep)
    same(home)
    # a crash after the rename and before the second snapshot: plan.json ends where the sealed segment ends
    emit(home, "gate.passed", verdict="x")
    before = sealed()
    real_snapshot, calls = m._snapshot, []

    def crash_snapshot(*a, **kw):
        calls.append(1)
        if len(calls) == 2:
            raise Crash()
        return real_snapshot(*a, **kw)
    m._snapshot = crash_snapshot
    try:
        emit(home, "gate.passed", verdict="crash after the rename")
        raise AssertionError("no crash")
    except Crash:
        pass
    finally:
        m._snapshot = real_snapshot
    assert len(sealed()) == len(before) + 1 and not os.path.exists(ep)
    stale = json.loads(open(pp, "rb").read())["log"]
    assert stale["segment"] == sealed()[-1], stale   # the old position: the end of the segment now sealed
    plan, how = m.current_plan(REPO, "t1", home)
    assert how == "snapshot" and plan == m.replay_log(ep, "t1"), how
    assert plan["log"]["segment"] == sealed()[-1] + 1 and plan["log"]["offset"] == 0
    os.environ[m.SEGMENT_ENV] = "100000"
    emit(home, "gate.passed", verdict="after the crash")
    same(home)
    # a crash between append and snapshot on a log of many segments
    m.append_line(ep, json.dumps({"schema": 1, "ts": CLOCK, "event": "item.blocked", "task": "t1",
                                  "session": None, "role": "user", "id": "1"}))
    plan, how = m.current_plan(REPO, "t1", home)
    assert how == "replayed" and plan == m.replay_log(ep, "t1") and items(plan)["1"]["status"] == "blocked"
    emit(home, "item.answered", id="1")
    same(home)
    # a torn end is not sealed: a write that appends nothing (a duplicate) leaves it; the next glues and seals
    os.environ[m.SEGMENT_ENV] = "1"
    before = sealed()
    with open(ep, "ab") as f:
        f.write(b'{"schema":1,"ts":"2026-')
    assert emit(home, "gate.passed", verdict="v2", key="gate:2") == m.DUPLICATE
    assert sealed() == before and os.path.exists(ep)
    emit(home, "gate.passed", verdict="glued")
    assert len(sealed()) == len(before) + 1
    last = open(os.path.join(td, f"events.{sealed()[-1]}.jsonl"), "rb").read()
    assert last.endswith(b'"verdict":"glued"}\n') and m.read_events(ep)[1]["glued"] >= 1
    same(home)
    # Windows refuses to rename a file a reader holds open: the write lands, the rename waits for the next writer
    emit(home, "gate.passed", verdict="live again")   # sealed at once (limit 1)
    os.environ[m.SEGMENT_ENV] = "100000"
    emit(home, "gate.passed", verdict="a live file")
    os.environ[m.SEGMENT_ENV] = "1"
    before = sealed()
    reader = open(ep, "rb")
    try:
        emit(home, "gate.passed", verdict="held")
        if sys.platform == "win32":
            assert sealed() == before and os.path.exists(ep), "renamed under a reader"
        else:
            assert len(sealed()) == len(before) + 1
        same(home)
    finally:
        reader.close()
    emit(home, "gate.passed", verdict="released")
    assert not os.path.exists(ep) and len(sealed()) >= len(before) + 1
    same(home)
    assert sealed() == list(range(len(sealed())))
elif check == "late-append":   # <work dir>: a record appended to a file after it was sealed is not lost
    home = os.path.join(args[0], "late")
    H = home
    td = fresh(home)
    ep, pp = m.events_path(REPO, "t1", home), m.plan_path(REPO, "t1", home)
    os.environ[m.SEGMENT_ENV] = "100000"
    m.add(REPO, "t1", None, "One", home=home)

    def opened(p):
        """A descriptor on the live file opened as append_line opens it, kept for a later write."""
        if sys.platform != "win32":
            fd = os.open(p, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
            return lambda data: (os.write(fd, data), os.close(fd))
        import ctypes
        from ctypes import wintypes as wt
        k32 = ctypes.WinDLL("kernel32", use_last_error=True)
        k32.CreateFileW.argtypes = [wt.LPCWSTR, wt.DWORD, wt.DWORD, ctypes.c_void_p, wt.DWORD, wt.DWORD, wt.HANDLE]
        k32.CreateFileW.restype = wt.HANDLE
        k32.WriteFile.argtypes = [wt.HANDLE, ctypes.c_char_p, wt.DWORD, ctypes.POINTER(wt.DWORD), ctypes.c_void_p]
        k32.CloseHandle.argtypes = [wt.HANDLE]
        h = k32.CreateFileW(str(p), 0x0004, 0x7, None, 4, 0x80, None)
        assert h not in (None, ctypes.c_void_p(-1).value)

        def write(data):
            done = wt.DWORD(0)
            assert k32.WriteFile(h, data, len(data), ctypes.byref(done), None) and done.value == len(data)
            k32.CloseHandle(h)
        return write

    def late(tag):
        return (json.dumps({"schema": 1, "ts": CLOCK, "event": "item.blocked", "task": "t1", "session": None,
                            "role": "user", "id": "1", "key": f"late:{tag}"}) + "\n").encode()
    reads = []
    orig = m._read_from

    def spy(p, start):
        data = orig(p, start)
        reads.append((os.path.basename(p), start, len(data)))
        return data
    for tag, writes_after in (("at-once", 0), ("after-more-writes", 6)):
        write = opened(ep)   # a writer that opened the live file before the seal
        os.environ[m.SEGMENT_ENV] = "1"
        emit(home, "gate.passed", verdict=f"seal {tag}")   # sealed: the live file is renamed
        n = max(int(x.split(".")[1]) for x in os.listdir(td) if m.SEGMENT_RE.fullmatch(x))
        os.environ[m.SEGMENT_ENV] = "100000"
        for k in range(writes_after):   # the snapshot moves on, more than its window past the seal
            emit(home, "gate.passed", verdict=f"{tag} {k} " + "p" * 40)
        if writes_after:
            assert json.loads(open(pp, "rb").read())["log"]["offset"] > m.LOG_WINDOW
        before = m.read_events_from(ep, 0)
        write(late(tag))
        after = m.read_events_from(ep, before[2], before[4], before[3])   # a cached reader going on
        assert after[2] is None and after[0] == [], (tag, before[3], after[3])   # it reads it whole again
        assert any(after[3][k] != v for k, v in before[3].items() if k > n), (before[3], after[3])
        assert [r.get("key") for r in m.read_events(ep)[0]].count(f"late:{tag}") == 1
        sealed_bytes = open(os.path.join(td, f"events.{n}.jsonl"), "rb").read()
        assert sealed_bytes.endswith(late(tag)), tag   # it landed in the sealed segment, after its seal
        assert not os.path.exists(ep) or late(tag) not in open(ep, "rb").read()
        plan, how = m.current_plan(REPO, "t1", home)
        assert how == "replayed" and f"late:{tag}" in plan["keys"] and items(plan)["1"]["status"] == "blocked", (tag, how)
        assert plan == m.replay_log(ep, "t1")
        m._read_from = spy
        reads.clear()
        assert emit(home, "item.answered", id="1", key=f"late:{tag}") == m.DUPLICATE   # seen, so taken
        assert ("events.0.jsonl", 0, os.path.getsize(os.path.join(td, "events.0.jsonl"))) in reads, reads
        m._read_from = orig
        same(home)
        emit(home, "item.answered", id="1")
        same(home)
elif check == "race-appender":   # <events file> <stop file> <count file>: lock-free appends until stopped
    ep, stop, out = args
    i = 0
    while not os.path.exists(stop) or i < 50:
        m.append_line(ep, json.dumps({"schema": 1, "ts": CLOCK, "event": "gate.passed", "task": "t1",
                                      "session": None, "role": "user", "verdict": f"a{i}", "key": f"a:{i}"}))
        i += 1
        time.sleep(0.002)
    open(out, "w").write(str(i))
elif check == "race-writer":   # <home> <n>: n emits, each past the limit (a seal per write)
    home, n = args[0], int(args[1])
    for j in range(n):
        m.emit(REPO, "t1", "gate.passed", verdict=f"w{j}", key=f"w:{j}", home=home)
elif check == "segments-race":   # <work dir> <timing file>: lock-free appends racing the seals of two writers lose nothing
    w = args[0]
    home = os.path.join(w, "seg-race")
    H = home
    td = fresh(home)
    ep = m.events_path(REPO, "t1", home)
    m.add(REPO, "t1", None, "One", home=home)
    stop, count = os.path.join(w, "seg-race.stop"), os.path.join(w, "seg-race.count")
    for f in (stop, count):
        if os.path.exists(f):
            os.remove(f)
    me = [sys.executable, "-I", os.path.abspath(__file__), path]
    env = dict(os.environ, **{m.SEGMENT_ENV: "1500"})
    appender = subprocess.Popen(me + ["race-appender", ep, stop, count], env=env)
    writers = [subprocess.Popen(me + ["race-writer", home, "40"], env=env) for _ in range(2)]
    assert [p.wait() for p in writers] == [0, 0]
    open(stop, "w").write("stop")
    assert appender.wait() == 0
    na = int(open(count).read())
    os.environ[m.SEGMENT_ENV] = "1500"
    emit(home, "gate.passed", verdict="last")
    plan = same(home)
    assert m.current_plan(REPO, "t1", home)[1] == "snapshot"
    recs, st = m.read_events(ep)
    assert st["invalid"] == st["torn"] == st["blank"] == st["glued"] == 0, st
    got = sorted(r["verdict"] for r in recs if r["event"] == "gate.passed")
    want = sorted([f"a{i}" for i in range(na)] + [f"w{j}" for j in range(40)] + ["last"])
    assert got == want, (len(got), len(want), na)
    nseal = len([x for x in os.listdir(td) if m.SEGMENT_RE.fullmatch(x)])
    assert nseal >= 5, nseal
    assert plan["events"] == len(recs) and len(plan["keys"]) == na + 40
    with open(args[1], "a") as f:
        f.write(f"RACE {na} lock-free appends beside 80 writes (two writers), {nseal} segments sealed: none lost\n")
elif check == "migrate":   # <fixture dir> <work dir> <keys file>: the fixture task migrated
    fx, w = args[0], args[1]
    home = os.path.join(w, "migrate")
    H = home
    td = task_copy(home, fx)
    files = tree(td)
    plan, n = mig(home)
    got = same(home)
    # the log and the snapshot, byte for byte as committed (the ts of every record is the clock)
    assert log(home) == open(os.path.join(fx, "t1.events.jsonl"), "rb").read(), "the migrated log changed"
    assert open(m.plan_path(REPO, "t1", home), "rb").read() == open(os.path.join(fx, "t1.plan.json"), "rb").read()
    recs, st = m.read_events(m.events_path(REPO, "t1", home))
    assert n == len(recs) == st["lines"] and st["invalid"] == st["torn"] == 0
    assert all(r["migrated"] is True and r["ts"] == CLOCK and r["session"] is None and r["role"] == "user"
               and r["key"].startswith(f"migrate:{r['event']}:") for r in recs), recs
    assert len({r["key"] for r in recs}) == len(recs)
    assert recs[0]["event"] == "task.created" and recs[-1]["event"] == "plan.imported"
    assert (recs[-1]["items"], recs[-1]["source"]) == (20, "PLAN.md")
    it = items(got)
    # the checklist's marks: [x] merged, [~] handed out, [>] ready, [ ] pending; its own sub-item
    want = {"1": "merged", "2": "handed_out", "2.1": "merged", "3": "handed_out", "4": "merged",
            "5": "merged", "6": "pending", "7": "ready", "8": "handed_out"}
    assert {k: it[k]["status"] for k in want} == want, {k: it[k]["status"] for k in want}
    # chunk and lane from the briefs (a later chunk naming an item wins), the lane's worker as owner
    # while the chunk is the lane's current one, PR and sha from a line naming one of each
    def f(i, *keys):
        return tuple(it[i][k] for k in keys)
    K = ("chunk", "lane", "owner", "pr", "sha")
    assert f("1", *K) == ("K1", "1", None, 11, "a1b2c3d")
    assert f("2", *K) == ("K2", "1", "local_wk1", None, None)
    assert f("2.1", *K) == (None, None, None, None, None)
    assert f("3", *K) == ("K4", "2", "local_wk2", None, None)
    assert f("4", *K) == ("K3", "2", None, None, None)      # merged with no PR on its line: unknown
    assert f("5", *K) == ("K3", "2", None, 17, "f6a7b8c")
    assert f("6", *K) == ("K3", "2", None, None, None)      # pending, named by a chunk: item.moved
    assert f("7", *K) == (None, None, None, 19, None)       # ready, no chunk names it
    assert f("8", *K) == ("K5", "3", "local_wk3", None, None)
    # sub-items: a chunk's plan.md under the one item its brief names, after the item's own
    # children (2.1 is the checklist's: K2's start at 2.2), with its marks, lane state and reports
    sub = {"1.1": ("merged", "K1", "1", None, 11, "a1b2c3d"),
           "2.2": ("merged", "K2", "1", None, 12, "b2c3d4e"),
           "2.3": ("merged", "K2", "1", None, 13, "c3d4e5f"),
           "2.4": ("ready", "K2", "1", "local_wk1", 14, "9f8e7d6"),   # [>]; its report's HEAD
           "2.5": ("pending", "K2", "1", None, None, None),
           "3.1": ("merged", "K4", "2", None, 15, "d4e5f6a"),
           "3.2": ("decision", "K4", "2", "local_wk2", None, None),    # [~], its lane state DECISION
           "3.3": ("pending", "K4", "2", None, None, None),
           "3.3.1": ("pending", "K4", "2", None, None, None),
           "8.1": ("working", "K5", "3", "local_wk3", None, None),     # [~], its lane state WORKING
           "8.2": ("pending", "K5", "3", None, None, None)}
    assert {i: f(i, "status", *K) for i in sub} == sub, {i: f(i, "status", *K) for i in sub}
    assert sorted(it) == sorted(list(want) + list(sub)), sorted(it)   # K3 names three items: no sub-items
    assert it["2.4"]["title"] == "fonts — font loading" and it["1"]["title"].startswith("1 Parser")
    assert got["chunks"] == {"K1": {"lane": "1", "status": "done"}, "K2": {"lane": "1", "status": "handed_out"},
                             "K3": {"lane": "2", "status": "done"}, "K4": {"lane": "2", "status": "handed_out"},
                             "K5": {"lane": "3", "status": "handed_out"}}, got["chunks"]
    # the booked PRs no item carries are history; the lanes too
    assert [r["pr"] for r in recs if r["event"] == "pr.merged"] == [10, 16]
    assert [(r["event"], r["lane"]) for r in recs if r["event"].startswith("lane.")] == [
        ("lane.deployed", "1"), ("lane.deployed", "2"), ("lane.deployed", "3"), ("lane.paused", "3")]
    # the writer's view: started (the item.answered rule), attempts counted from the log
    assert got["writer"]["started"] == ["2.4", "3.2", "7", "8.1"] and got["writer"]["attempts"] == {"8.1": 1}
    assert got["writer"]["imported_source"] == "PLAN.md" and got["imported_at"] == CLOCK
    assert [r.get("attempt") for r in recs if r["event"] == "item.started"] == [3]
    # the 1.1.0 files are read only: byte for byte as they were, and only the engine's two files added
    assert tree(td) == files
    assert sorted(set(os.listdir(td)) - {"events.jsonl", "plan.json"}) == sorted(
        x for x in os.listdir(os.path.join(fx, "t1")))
    # migrated again: nothing appended, the same bytes
    before, snap = log(home), open(m.plan_path(REPO, "t1", home), "rb").read()
    assert mig(home)[1] == 0 and log(home) == before
    # once only: what the 1.1.0 files say after the migration is not migrated again
    k2 = os.path.join(td, "chunks", "K2", "plan.md")
    open(k2, "a", encoding="utf-8").write("- [x] late — #20 abc1234\n")
    os.makedirs(os.path.join(td, "chunks", "K6"))
    assert mig(home)[1] == 0 and log(home) == before
    os.remove(k2)
    shutil.copy(os.path.join(fx, "t1", "chunks", "K2", "plan.md"), k2)
    os.rmdir(os.path.join(td, "chunks", "K6"))
    assert open(m.plan_path(REPO, "t1", home), "rb").read() == snap
    # the plan goes on: a live command after the migration is an ordinary write
    assert m.add(REPO, "t1", "2", "Charts", home=home) == "2.6"
    assert m.set_status(REPO, "t1", "3.2", "working", home=home)["event"] == "item.answered"
    assert m.set_status(REPO, "t1", "2.4", "merged", home=home)["pr"] == 14
    refused("already imported", m.import_plan, REPO, "t1", os.path.join(home, "PLAN.md"), home=home)
    assert mig(home)[1] == 0
    refused("bad field", emit, home, "gate.passed", verdict="x", key="migrate:gate.passed:1")
    same(home)
    # the CLI: migrate R T (under LIPOK_HOME), on another copy
    home2 = os.path.join(w, "migrate-cli")
    task_copy(home2, fx)
    cli = [sys.executable, "-I", path, "migrate", REPO, "t1"]
    env = dict(os.environ, LIPOK_HOME=home2)
    for want_out in ("MIGRATED items=20 appended=55", "MIGRATED items=20 appended=0"):
        r = subprocess.run(cli, env=env, capture_output=True, text=True)
        assert (r.returncode, r.stdout.strip()) == (0, want_out), r
    with open(args[2], "a") as fh:
        fh.write(f"KEYS a migration of {len(it)} items, 5 chunks, 3 lanes and 2 booked PRs no item carries "
                 f"adds {len(plan['keys'])} keys to plan.json ({len(recs)} records, every one keyed)\n")
elif check == "migrate-crlf":   # <fixture dir> <work dir>: the same task with CRLF files
    fx, w = args
    home = os.path.join(w, "migrate-crlf")
    H = home
    task_copy(home, fx, crlf=True)
    mig(home)
    assert log(home) == open(os.path.join(fx, "t1.events.jsonl"), "rb").read()
    assert open(m.plan_path(REPO, "t1", home), "rb").read() == open(os.path.join(fx, "t1.plan.json"), "rb").read()
elif check == "migrate-untouched":   # <fixture dir> <work dir> <lipok_state.py source>: reads write nothing
    fx, w, src = args
    dash = os.path.join(os.path.dirname(os.path.abspath(src)), "lipok_dashboard.py")
    dash = dash if os.path.isfile(dash) else "-"
    home = os.path.join(w, "migrate-untouched")
    H = home
    td = task_copy(home, fx)
    files, names = tree(td), listing(home)
    ep, pp = m.events_path(REPO, "t1", home), m.plan_path(REPO, "t1", home)
    assert m.read_events(ep) == ([], {"lines": 0, "records": 0, "blank": 0, "invalid": 0,
                                      "other_schema": 0, "torn": 0, "glued": 0})
    assert m.load_plan(pp) == (None, "missing")
    plan, how = m.current_plan(REPO, "t1", home)
    assert how == "replayed" and plan["items"] == [] and plan["imported_at"] is None
    assert m.replay_log(ep, "t1")["events"] == 0
    assert m.read_events_from(ep)[0] == [] and [n for n, _p in m.log_segments(ep)] == [0]
    if dash != "-":   # the dashboard reads the task (its lanes and chunks) and writes nothing under it
        out = os.path.join(w, "migrate-untouched.html")
        r = subprocess.run([sys.executable, "-I", dash, "--html", "--out", out],
                           env=dict(os.environ, LIPOK_HOME=home), capture_output=True)
        assert r.returncode == 0, r
        page = open(out, encoding="utf-8").read()
        assert "K4" in page and "local_wk2" in page, "the dashboard did not read the task"
    assert listing(home) == names and tree(td) == files
    assert not os.path.exists(ep) and not os.path.exists(pp)
    # a writer of the plan refuses the task until it is migrated; history needs no plan
    refused("needs migration", m.add, REPO, "t1", "2", "X", home=home)
    refused("needs migration", m.set_status, REPO, "t1", "1", "merged", home=home)
    emit(home, "session.seen", sid="local_wk1")
    plan, n = mig(home)   # a log of history only is migrated, its records kept in front
    recs, _ = m.read_events(ep)
    assert recs[0]["event"] == "session.seen" and n == len(recs) - 1 and len(plan["items"]) == 20
    if dash != "-":   # and the dashboard shows the migrated plan, still writing nothing
        before = (log(home), open(pp, "rb").read(), listing(home))
        r = subprocess.run([sys.executable, "-I", dash, "--html", "--out", out],
                           env=dict(os.environ, LIPOK_HOME=home), capture_output=True)
        assert r.returncode == 0, r
        assert "xml-schema" in open(out, encoding="utf-8").read()
        assert (log(home), open(pp, "rb").read(), listing(home)) == before
elif check == "migrate-rules":   # <fixture dir> <work dir>: refusals, matching and what is not taken
    fx, w = args
    home = os.path.join(w, "migrate-rules")
    H = home

    def small(plan_text, chunks=(), lanes=()):
        """A 1.1.0 task t1 of a plan and chunks [(K, lane, [brief item lines], plan text or None)]."""
        if os.path.exists(home):
            shutil.rmtree(home)
        td = fresh(home, plan=os.path.join(home, "P.md"))
        open(os.path.join(home, "P.md"), "w", encoding="utf-8").write(plan_text)
        for k, lane, brief, ptext in chunks:
            kd = os.path.join(td, "chunks", k)
            os.makedirs(kd)
            open(os.path.join(kd, "brief.md"), "w", encoding="utf-8").write(
                "CHUNK: x\nITEMS:\n" + "".join(b + "\n" for b in brief) + "AREA: x\n")
            open(os.path.join(kd, "lane-state.md"), "w").write(f"lane: {lane}\nchunk: {k}\n")
            if ptext is not None:
                open(os.path.join(kd, "plan.md"), "w", encoding="utf-8").write(ptext)
        for n, text in lanes:
            os.makedirs(os.path.join(td, "lanes", n))
            open(os.path.join(td, "lanes", n, "state.md"), "w").write(text)
        return td

    # a brief names an item by its title, by the number its title starts with (file-order ids:
    # "3 C" is id 2), or by its id; a line naming no item, or two, is passed over
    small("## Progress\n- [~] 1 A\n- [~] 3 C\n- [~] 4. D\n- [ ] E\n- [ ] E\n- [~] Docs guide\n"
          "- [~] Packaging = #21 OPEN `abc1234`\n",
          [("K1", "1", ["- [~] 3 C — as the plan says"], None), ("K2", "2", ["- [~] 4 D"], None),
           ("K3", "1", ["- [~] 1 A", "- [ ] E", "- [~] 9 Nothing"], None), ("K4", "2", ["- [~] Docs guide"], None),
           ("K5", "1", ["- [~] Packaging"], None)])
    plan, _ = mig(home)
    it = items(plan)
    assert [(i, it[i]["chunk"], it[i]["lane"]) for i in sorted(it, key=m.id_key)] == [
        ("1", "K3", "1"), ("2", "K1", "1"), ("4", "K2", "2"), ("5", None, None), ("6", None, None),
        ("7", "K4", "2"), ("8", "K5", "1")], it
    # a ready PR booked since (book ran, the marks not set yet) is merged; one not booked is ready
    td = small("## Progress\n- [>] 1 A #5\n- [>] 2 B #6\n- [~] 3 C\n",
               [("K1", "1", ["- [~] 3 C"], "## Progress\n- [>] fonts — #7\n- [~] json\n")],
               [("1", "worker: local_w\nchunk: K1\npr: none\npr-status: none\nbooked: 5,7\n")])
    plan, _ = mig(home)
    it = items(plan)
    assert [(i, it[i]["status"], it[i]["pr"]) for i in ("1", "2", "3.1", "3.2")] == [
        ("1", "merged", 5), ("2", "ready", 6), ("3.1", "merged", 7), ("3.2", "handed_out", None)], it
    assert [r for r in m.read_events(m.events_path(REPO, "t1", home))[0] if r["event"] == "pr.merged"] == []
    # PR and sha only from a line naming one of each; numbers, words and two PRs are not taken
    small("## Progress\n- [x] A #3 and #4 `abc1234`\n- [x] B 1234567 deadbee #5\n- [x] C (#6) facade1 abc1234 \n"
          "- [>] D #7\n- [x] E #8 merge 0123abc (head 9fa0b1c)\n- [x] F x#9 &#10; a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0\n"
          "- [x] G on 20261207 #11\n- [x] H issue x#9 only\n- [~] I #12 abc1234\n")
    it = items(mig(home)[0])
    assert [(it[i]["pr"], it[i]["sha"]) for i in "123456789"] == [
        (None, "abc1234"), (5, None), (6, None), (7, None), (8, None),
        (None, "a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0"), (11, None), (None, None),
        (None, None)], [(it[i]["pr"], it[i]["sha"]) for i in "123456789"]   # I: handed out, no PR yet
    # the hash after MERGED when a merged line names the head too; a number two titles start
    # with names neither (nor the item whose file-order id it is)
    small("## Progress\n- [x] 1 A = #11 `aaa1111` MERGED 2026-12-01 `bbb2222`\n- [~] 3 C\n- [~] 3 D\n- [ ] x\n",
          [("K1", "1", ["- [~] 3 Z"], None)])
    it = items(mig(home)[0])
    assert (it["1"]["pr"], it["1"]["sha"]) == (11, "bbb2222"), it["1"]
    assert [it[i]["chunk"] for i in ("2", "3", "4")] == [None, None, None], it
    # the lane's current item whose slug a later line's deps name: its own line, not that one
    td = small("## Progress\n- [~] 1 A\n", [("K1", "1", ["- [~] 1 A"],
               "## Progress\n- [x] parser — #3 abc1234 · deps: none\n- [ ] (#30) json — output · deps: parser\n"
               "- [ ] csv — output · deps: json\n")],
               [("1", "worker: local_w\nchunk: K1\npr: 30\npr-status: READY\nbooked: 3\n")])
    open(os.path.join(td, "chunks", "K1", "lane-state.md"), "a").write("slug: json\nstatus: REVIEWED\npr: 30\n")
    os.makedirs(os.path.join(td, "chunks", "K1", "reports"))
    for slug, pr, head in (("parser", 3, "def5678"), ("json", 30, "abc9999")):
        open(os.path.join(td, "chunks", "K1", "reports", f"{slug}.md"), "w").write(
            f"STATUS: REVIEWED\nPR: #{pr} u\nBRANCH: b   HEAD: {head}\n---\n")
    it = items(mig(home)[0])
    assert [(i, it[i]["status"], it[i]["pr"], it[i]["sha"]) for i in ("1.1", "1.2", "1.3")] == [
        ("1.1", "merged", 3, "abc1234"), ("1.2", "ready", 30, "abc9999"), ("1.3", "pending", None, None)], it
    # task.json naming its plan by a relative path: refused, and migrated from the plan given
    td = small("## Progress\n- [x] 1 A\n", [("K1", "1", ["- [x] 1 A"], None)])
    data = json.loads(open(os.path.join(td, "task.json")).read())
    data["plan"] = "P.md"
    open(os.path.join(td, "task.json"), "w").write(json.dumps(data))
    refused("no plan", mig, home)
    try:
        mig(home)
    except m.Refused as e:
        assert e.detail.endswith("pass the plan to migrate (migrate R T FILE)"), str(e)
    plan, n = m.migrate(REPO, "t1", home=home, checklist=os.path.join(home, "P.md"))
    assert [(i["id"], i["status"], i["chunk"]) for i in plan["items"]] == [("1", "merged", "K1")]
    assert m.read_events(m.events_path(REPO, "t1", home))[0][-1]["source"] == "P.md"
    td = small("## Progress\n- [x] 1 A\n", [("K1", "1", ["- [x] 1 A"], None)])
    data["plan"] = "P.md"
    open(os.path.join(td, "task.json"), "w").write(json.dumps(data))
    r = subprocess.run([sys.executable, "-I", path, "migrate", REPO, "t1", os.path.join(home, "P.md")],
                       capture_output=True, text=True, env=dict(os.environ, LIPOK_HOME=home))
    assert (r.returncode, r.stdout.strip()) == (0, "MIGRATED items=1 appended=5"), r
    # a file that is not UTF-8: refused, naming it, nothing written
    td = small("## Progress\n- [x] 1 A\n", [("K1", "1", ["- [x] 1 A"], None)])
    open(os.path.join(home, "P.md"), "wb").write(b"## Progress\n- [ ] caf\xe9\n")
    refused("no plan", mig, home)
    td = small("## Progress\n- [x] 1 A\n", [("K1", "1", ["- [x] 1 A"], None)])
    open(os.path.join(td, "chunks", "K1", "brief.md"), "wb").write(b"ITEMS:\n- [~] 1 caf\xe9\n")
    try:
        mig(home)
    except m.Refused as e:
        assert e.reason == "bad checklist" and e.detail == "K1/brief.md: UnicodeDecodeError", str(e)
    else:
        raise AssertionError("a brief that is not UTF-8 was migrated")
    assert not os.path.exists(os.path.join(td, "plan.json")) and log(home) == b""
    # a lane state's item: matched to the one line naming its slug as a word; DROPPED and MERGED
    # final; a line two slugs could name, or none, keeps its mark
    td = small("## Progress\n- [~] 1 A\n", [("K1", "1", ["- [~] 1 A"],
               "## Progress\n- [~] fonts — x\n- [ ] fonts-extra — y\n- [x] old — #4 cafe123\n")])
    open(os.path.join(td, "chunks", "K1", "lane-state.md"), "a").write("slug: fonts-extra\nstatus: DROPPED\n")
    it = items(mig(home)[0])
    assert (it["1.1"]["status"], it["1.2"]["status"], it["1.3"]["status"]) == ("handed_out", "dropped", "merged")
    assert it["1.2"]["owner"] is None and it["1.3"]["pr"] == 4
    td = small("## Progress\n- [~] 1 A\n", [("K1", "1", ["- [~] 1 A"],
                                            "## Progress\n- [~] fonts — x\n- [ ] json\n- [x] older — done\n")],
               [("1", "worker: local_w\nchunk: K1\nchunk-status: WORKING\npr: 9\npr-status: READY\nbooked: 8\n")])
    open(os.path.join(td, "chunks", "K1", "lane-state.md"), "a").write("slug: json\nstatus: MERGED\npr: 8\n")
    os.makedirs(os.path.join(td, "chunks", "K1", "reports"))
    open(os.path.join(td, "chunks", "K1", "reports", "fonts.md"), "w").write(
        "STATUS: REVIEWED\nPR: #9 u\nBRANCH: b   HEAD: abc9def\n---\nPR: #77 not the header\n")
    open(os.path.join(td, "chunks", "K1", "reports", "older.md"), "w").write(
        "STATUS: MERGED\nPR: none\n---\nPR: #8 in the body, not the header\n")
    plan, _ = mig(home)
    it = items(plan)
    assert (it["1.1"]["status"], it["1.1"]["pr"], it["1.1"]["sha"], it["1.1"]["owner"]) == ("ready", 9, "abc9def", "local_w")
    assert (it["1.2"]["status"], it["1.2"]["pr"], it["1.2"]["owner"]) == ("merged", 8, None)
    assert (it["1.3"]["status"], it["1.3"]["pr"]) == ("merged", None)
    assert [r["pr"] for r in m.read_events(m.events_path(REPO, "t1", home))[0] if r["event"] == "pr.merged"] == []
    # a chunk done by its lane's state (no done.md), a lane that is not deployed, a closed task
    td = small("## Progress\n- [x] 1 A\n", [("K1", "1", ["- [x] 1 A"], None)],
               [("1", "worker: none\nchunk: K1\nchunk-status: DONE\nbooked: none\npaused: no\n")])
    data = json.loads(open(os.path.join(td, "task.json")).read())
    data["status"] = "closed"
    open(os.path.join(td, "task.json"), "w").write(json.dumps(data))
    plan, _ = mig(home)
    recs, _ = m.read_events(m.events_path(REPO, "t1", home))
    assert plan["chunks"] == {"K1": {"lane": "1", "status": "done"}}
    assert [r["event"] for r in recs] == ["task.created", "item.added", "item.merged", "chunk.handed_out",
                                          "chunk.done", "task.closed", "plan.imported"], recs
    # no plan named: no items; chunks and history only; a plan without a Progress section: the same
    td = small("no checklist here\n", [("K1", "1", ["- [~] 1 A"], "## Progress\n- [ ] a\n")])
    plan, _ = mig(home)
    recs, _ = m.read_events(m.events_path(REPO, "t1", home))
    assert plan["items"] == [] and recs[-1]["items"] == 0 and recs[-1]["source"] is None
    assert plan["chunks"] == {"K1": {"lane": "1", "status": "handed_out"}}
    # refusals: nothing written, not even an empty plan.json (the task stays a 1.1.0 one)
    def nothing(td):
        assert not os.path.exists(os.path.join(td, "events.jsonl")), "a refusal wrote a log"
        assert not os.path.exists(os.path.join(td, "plan.json")), "a refusal wrote plan.json"
    # a chunk plan, and a checklist, whose numbers come twice: read in file order (the whole text
    # of each line its title); plan.imported's `ids` names the checklist's reading only
    td = small("## Progress\n- [~] 1 A\n", [("K1", "1", ["- [~] 1 A"],
                                               "## Progress\n- [ ] 2.1 orphan\n- [ ] 2. late parent\n")])
    plan, _ = mig(home)
    assert [(i["id"], i["title"]) for i in plan["items"]] == [
        ("1", "1 A"), ("1.1", "2.1 orphan"), ("1.2", "2. late parent")], plan["items"]
    assert "ids" not in m.read_events(m.events_path(REPO, "t1", home))[0][-1]
    td = small("## Progress\n- [x] 2.1 orphan #5\n- [ ] 2. late parent\n", [("K1", "1", ["- [ ] 2. late parent"], None)])
    plan, _ = mig(home)
    it = items(plan)
    assert [(i, it[i]["title"], it[i]["status"], it[i]["chunk"]) for i in sorted(it, key=m.id_key)] == [
        ("1", "2.1 orphan #5", "merged", None), ("2", "2. late parent", "pending", "K1")], it
    last = m.read_events(m.events_path(REPO, "t1", home))[0][-1]
    assert (last["event"], last["ids"], last["source"]) == ("plan.imported", "file-order", "P.md"), last
    assert it["1"]["pr"] == 5 and "synthesized" not in plan["writer"]
    # a brief's line against a file-order checklist: by title only, never by the number it starts
    # with (a place there, not an id) nor by a title that starts with that number
    small("## Progress\n- [x] 2.5.5 — perf\n- [x] 2.5.5 — gates\n- [ ] 1. Coalesce spans\n- [ ] Docs\n",
          [("K1", "1", ["- [~] 4 Coalesce spans"], None), ("K2", "2", ["- [~] 1 Coalesce spans"], None),
           ("K3", "1", ["- [~] Docs"], None)])
    plan, _ = mig(home)
    it = items(plan)
    assert [(i, it[i]["chunk"]) for i in sorted(it, key=m.id_key)] == [
        ("1", None), ("2", None), ("3", None), ("4", "K3")], it
    # task.json names a plan that is gone, and no chunk's brief lists an item: refused, named
    td = small("## Progress\n- [ ] A\n", [("K1", "1", [], None)])
    os.remove(os.path.join(home, "P.md"))
    try:
        mig(home)
    except m.Refused as e:
        assert e.reason == "no plan" and e.detail.startswith("P.md, the plan task.json names, is gone"), str(e)
    else:
        raise AssertionError("a task with no plan and no briefs was migrated")
    refused("needs migration", m.add, REPO, "t1", None, "X", home=home)
    nothing(td)
    nothing(td)
    data = json.loads(open(os.path.join(td, "task.json")).read())
    data["plan"] = "P.md"
    open(os.path.join(td, "task.json"), "w").write(json.dumps(data))
    refused("no plan", mig, home)   # by a relative path
    open(os.path.join(td, "task.json"), "w").write("[]")
    refused("bad task.json", mig, home)
    open(os.path.join(td, "task.json"), "w").write("{")
    refused("bad task.json", mig, home)
    # a task with a log of its own is not migrated; history alone does not count
    fresh(home, plan=os.path.join(fx, "PLAN.md").replace("\\", "/"))
    m.add(REPO, "t1", None, "Native", home=home)
    os.makedirs(os.path.join(m.task_dir(REPO, "t1", home), "chunks", "K1"))
    refused("already imported", mig, home)
    fresh(home)
    m.emit(REPO, "t1", "chunk.handed_out", chunk="K1", lane=1, home=home)   # no import: items 0, then the chunk
    refused("already imported", mig, home)
    td = fresh(home)
    m.append_line(m.events_path(REPO, "t1", home), json.dumps(
        {"schema": 1, "ts": CLOCK, "event": "item.added", "task": "t1", "session": None, "role": "user",
         "id": "1", "title": "half an import", "source": "P.md"}))   # an import a crash cut short
    refused("already imported", mig, home)
    r = subprocess.run([sys.executable, "-I", path, "migrate", REPO, "t1"], capture_output=True, text=True,
                       env=dict(os.environ, LIPOK_HOME=home))
    assert (r.returncode, r.stdout.strip()) == (4, "REFUSED already imported: t1 has a plan of its own in its log"), r
elif check == "migrate-crash":   # <fixture dir> <work dir>: a migration that died is finished by the next
    fx, w = args
    home = os.path.join(w, "migrate-crash")
    H = home
    want_log = open(os.path.join(fx, "t1.events.jsonl"), "rb").read()
    for cut in (1, 2, 7, 17, 30, 54):   # the process dies after `cut` of its 55 lines
        task_copy(home, fx)
        orig, count = m.append_line, [0]

        def dying(p, line, orig=orig, count=count, cut=cut):
            if count[0] == cut:
                raise KeyboardInterrupt("killed")
            count[0] += 1
            orig(p, line)
        m.append_line = dying
        try:
            mig(home)
        except KeyboardInterrupt:
            pass
        else:
            raise AssertionError("not killed")
        finally:
            m.append_line = orig
        assert log(home) == b"".join(want_log.split(b"\n")[i] + b"\n" for i in range(cut)), cut
        same(home)   # the writer that died still left plan.json at the log (its repair step)
        refused("needs migration", m.add, REPO, "t1", "2", "X", home=home)   # the plan's writers wait
        refused("needs migration", m.set_status, REPO, "t1", "1", "merged", home=home)
        refused("needs migration", m.import_plan, REPO, "t1", os.path.join(home, "PLAN.md"), home=home)
        if cut == 17:   # the files changed under it: a line before fonts moves every id after it
            k2 = os.path.join(m.task_dir(REPO, "t1", home), "chunks", "K2", "plan.md")
            text = open(k2, encoding="utf-8").read()
            open(k2, "w", encoding="utf-8").write(text.replace("- [>] fonts", "- [ ] hotfix\n- [>] fonts"))
            refused("source changed", mig, home)
            open(k2, "w", encoding="utf-8").write(text)
            other = os.path.join(home, "OTHER.md")   # the same plan under another name
            shutil.copy(os.path.join(home, "PLAN.md"), other)
            refused("source changed", m.migrate, REPO, "t1", home=home, checklist=other)
        plan, n = mig(home)
        assert n == 55 - cut and log(home) == want_log, cut
        assert open(m.plan_path(REPO, "t1", home), "rb").read() == open(os.path.join(fx, "t1.plan.json"), "rb").read()
elif check == "mig-worker":   # <home>: one migration (the clock fixed, as every migration here)
    mig(args[0])
elif check == "mig-live":   # <home> <n>: a live command's writes while the task is migrated
    home, n = args[0], int(args[1])
    for i in range(n):
        m.emit(REPO, "t1", "gate.passed", verdict=f"live{i}", home=home)
    while True:   # a plan change waits for the migration: refused until it is done
        try:
            assert m.add(REPO, "t1", "2", "Live item", key="live:add", home=home) in ("2.6", m.DUPLICATE)
            break
        except m.Refused as e:
            assert e.reason == "needs migration", str(e)
            time.sleep(0.01)
elif check == "migrate-race":   # <fixture dir> <work dir>: two migrations and a live writer at once
    fx, w = args
    home = os.path.join(w, "migrate-race")
    H = home
    me = [sys.executable, "-I", os.path.abspath(__file__), path]
    for rnd in range(3):
        task_copy(home, fx)
        procs = [subprocess.Popen(me + ["mig-live", home, "30"])]
        procs += [subprocess.Popen(me + ["mig-worker", home]) for _ in range(2)]
        assert [p.wait() for p in procs] == [0, 0, 0]
        plan = same(home)
        recs, st = m.read_events(m.events_path(REPO, "t1", home))
        assert st["invalid"] == st["torn"] == st["glued"] == 0, st
        keys = [r["key"] for r in recs if "key" in r]
        assert len(keys) == len(set(keys)) == 55 + 1, len(keys)   # each key once, the live add's too
        assert sorted(r["verdict"] for r in recs if r["event"] == "gate.passed") == sorted(f"live{i}" for i in range(30))
        mine = [r for r in recs if r.get("migrated")]
        want = [json.loads(l) for l in open(os.path.join(fx, "t1.events.jsonl"), "rb").read().splitlines()]
        assert mine == want   # the migration's records, in its order, whatever ran between them
        it = items(plan)
        assert it["2.6"]["title"] == "Live item" and len(it) == 21
        assert plan["events"] == len(recs) == 55 + 30 + 1
elif check == "seg-cost":   # <work dir> <timing file>: emit on a log of many segments, and right after a seal
    home = os.path.join(args[0], "seg-cost")
    H = home
    td = fresh(home)
    ep = m.events_path(REPO, "t1", home)
    m.add(REPO, "t1", None, "Zero", home=home)
    os.rename(ep, os.path.join(td, "events.0.jsonl"))
    bulk = b"".join(json.dumps({"schema": 1, "ts": CLOCK, "event": "gate.passed", "task": "t1", "session": "s",
                                "role": "worker", "verdict": f"bulk{i}"}).encode() + b"\n" for i in range(1500))
    for n in range(1, 60):   # 59 sealed segments of ~150 KiB, about 90 000 events in all
        open(os.path.join(td, f"events.{n}.jsonl"), "wb").write(bulk)
    os.environ[m.SEGMENT_ENV] = "100000"
    t0 = time.perf_counter()
    m.rebuild(REPO, "t1", home)
    t_full = time.perf_counter() - t0
    reads = []
    orig = m._read_from

    def spy(p, start):
        data = orig(p, start)
        reads.append((os.path.basename(p), start, len(data)))
        return data
    m._read_from = spy
    times, worst = [], 0
    for k in range(5):
        reads.clear()
        t0 = time.perf_counter()
        emit(home, "gate.passed", verdict=f"m{k}")
        times.append(time.perf_counter() - t0)
        worst = max(worst, sum(n for _f, _s, n in reads))
        assert all(s > 0 or f == "events.jsonl" for f, s, _n in reads), reads
    os.environ[m.SEGMENT_ENV] = "1"
    t0 = time.perf_counter()
    emit(home, "gate.passed", verdict="seal")   # appends, snapshots, renames, snapshots again
    t_seal = time.perf_counter() - t0
    os.environ[m.SEGMENT_ENV] = "100000"
    reads.clear()
    t0 = time.perf_counter()
    emit(home, "gate.passed", verdict="after the seal")
    t_after = time.perf_counter() - t0
    after_read = sum(n for _f, _s, n in reads)
    m._read_from = orig
    plan = same(home)
    nseg = len(m.log_segments(ep))
    with open(args[1], "a") as f:
        f.write(f"TIMING emit on a {plan['events']}-event log of {nseg} segments: best {min(times) * 1000:.0f} ms, "
                f"worst {max(times) * 1000:.0f} ms of 5, {worst} log bytes read; the write that seals "
                f"{t_seal * 1000:.0f} ms; the next {t_after * 1000:.0f} ms, {after_read} log bytes read; "
                f"a full replay (rebuild) {t_full * 1000:.0f} ms\n")
    assert max(times) < 1.0 and t_seal < 1.0 and t_after < 1.0 and worst < 1024 and after_read < 1024
elif check == "file-order-ids":   # <fixtures dir> <work dir>: numbers that are not ids
    fx, w = args
    m.now = lambda: CLOCK
    rows = [("1", "3.1 — speed (one version, three lines)", "merged"),
            ("1.1", "Cache the fonts = #21 `a1b2c3d`", "merged"), ("1.2", "Coalesce spans", "merged"),
            ("2", "3.1 — gates and cleanup", "merged"), ("2.1", "Strict API check", "handed_out"),
            ("3", "3.1 — release notes = #24", "ready"),
            ("4", "3.2.1 — next version (its parents would be made up in the numbered reading)", "pending"),
            ("4.1", "1. Plan it", "pending"), ("4.2", "2. Build it", "pending"), ("5", "Release 3.2", "pending")]
    lf = open(os.path.join(fx, "repeated.md"), "rb").read()
    assert b"\r" not in lf
    for variant, data in (("lf", lf), ("crlf", lf.replace(b"\n", b"\r\n"))):
        home = os.path.join(w, f"repeated-{variant}")
        H = home
        os.makedirs(os.path.join(home, "src"), exist_ok=True)
        cl = os.path.join(home, "src", "repeated.md")
        open(cl, "wb").write(data)
        fresh(home)
        plan = m.import_plan(REPO, "t1", cl, session="local_mgr", role="manager", home=home)
        assert [(i["id"], i["title"], i["status"]) for i in plan["items"]] == rows, plan["items"]
        assert same(home) == plan and "synthesized" not in plan["writer"]
        assert open(m.plan_path(REPO, "t1", home), "rb").read() == \
            open(os.path.join(fx, "repeated.plan.json"), "rb").read(), variant
        recs, _ = m.read_events(m.events_path(REPO, "t1", home))
        # plan.imported names the reading; the item.added lines are the mapping, title -> id
        assert (recs[-1]["event"], recs[-1]["ids"], recs[-1]["items"]) == ("plan.imported", "file-order", 10)
        assert [(r["id"], r["title"]) for r in recs if r["event"] == "item.added"] == [(i, t) for i, t, _ in rows]
        # parsed again, every line gets the id it got at the import (marks can be rendered back)
        ents, ids = m._read_checklist(data.decode("utf-8"))
        assert ids == m.FILE_ORDER and [(e["id"], e["title"]) for e in ents] == [(i, t) for i, t, _ in rows]
        assert all(data.split(b"\n")[e["line"] - 1].rstrip(b"\r").endswith(e["title"].encode()) for e in ents)
        refused("already imported", m.import_plan, REPO, "t1", cl, home=home)
        m.set_status(REPO, "t1", "4.1", "handed_out", chunk="K1", lane="1", home=home)   # an ordinary plan
        same(home)
    # the exact rule: numbers are ids unless reading them so gives an id twice
    def reading(text):
        ents, ids = m._read_checklist("## Progress\n" + text)
        return ids, [e["id"] for e in ents]
    assert reading("- [ ] 1. A\n- [ ] 2. B\n- [ ] 2.1 C\n") == (None, ["1", "2", "2.1"])
    assert reading("- [ ] 1.1 A\n- [ ] 3.2 B\n") == (None, ["1", "1.1", "3", "3.2"])   # parents made up
    assert reading("- [ ] 5. A\n- [ ] B\n- [ ] 2. C\n") == (None, ["5", "6", "2"])     # gaps, any order
    assert reading("- [ ] 2.5.5 A\n- [ ] 2.5.5 B\n") == ("file-order", ["1", "2"])      # a number twice
    assert reading("- [ ] 1.1 A\n- [ ] 1. B\n") == ("file-order", ["1", "2"])          # a made-up parent's number
    assert reading("- [ ] A\n- [ ] 1. B\n") == ("file-order", ["1", "2"])              # a next free id's number
    assert reading("- [ ] 1. S\n  - [ ] 1. a\n  - [ ] 2. b\n") == ("file-order", ["1", "1.1", "1.2"])   # numbered again
    # a checklist the numbered reading takes gives what it gave: no `ids` on its plan.imported
    home = os.path.join(w, "numbered-ids")
    H = home
    fresh(home)
    p = os.path.join(w, "numbered-ids.md")
    open(p, "w", encoding="utf-8").write("## Progress\n- [ ] 1. A\n- [ ] 2.1 B\n")
    m.import_plan(REPO, "t1", p, home=home)
    last = m.read_events(m.events_path(REPO, "t1", home))[0][-1]
    assert "ids" not in last and last["synthesized"] == ["2"], last
    # `ids` is an import's field: only "file-order", and emit is refused plan.imported anyway
    refused("bad field", m.make_record, "t1", "plan.imported", items=0, source=None, ids="numbered")
    rec = m.make_record("t1", "plan.imported", items=1, source="x.md", ids="file-order")
    assert rec["ids"] == "file-order"
    refused("unknown field", m.make_record, "t1", "item.added", id="1", title="A", ids="file-order")
    refused("bad field", emit, home, "plan.imported", items=1, source="x.md", ids="file-order")
elif check == "migrate-briefs":   # <fixture dir> <work dir>: a 1.1.0 task whose plan file is gone
    fx, w = args
    home = os.path.join(w, "migrate-briefs")
    H = home

    def briefs_copy(home):
        """The fixture task as t1 under `home`, its task.json naming GONE.md there (no such file)."""
        td = m.task_dir(REPO, "t1", home)
        if os.path.exists(home):
            shutil.rmtree(home)
        shutil.copytree(os.path.join(fx, "t1"), td)
        tj = os.path.join(td, "task.json")
        data = json.loads(open(tj, encoding="utf-8").read())
        data["plan"] = os.path.abspath(os.path.join(home, "GONE.md")).replace("\\", "/")
        open(tj, "w", encoding="utf-8", newline="\n").write(json.dumps(data, indent=2) + "\n")
        return td
    td = briefs_copy(home)
    files = tree(td)
    plan, n = mig(home)
    want_log = open(os.path.join(fx, "t1.events.jsonl"), "rb").read()
    assert log(home) == want_log, "the migrated log changed"
    assert open(m.plan_path(REPO, "t1", home), "rb").read() == open(os.path.join(fx, "t1.plan.json"), "rb").read()
    got = same(home)
    recs, _ = m.read_events(m.events_path(REPO, "t1", home))
    src = "briefs (plan file missing: GONE.md)"   # the base name only: no path in the log
    assert (recs[-1]["event"], recs[-1]["items"], recs[-1]["source"]) == ("plan.imported", 7, src)
    assert "ids" not in recs[-1] and b"migrate-briefs" not in want_log
    assert [r["source"] for r in recs if r["event"] == "item.added"] == [src, "plan.md", "plan.md", "plan.md",
                                                                        src, src, src]
    assert all(r["migrated"] is True and r["key"].startswith(f"migrate:{r['event']}:") for r in recs)
    it = items(got)
    K = ("status", "chunk", "lane", "owner", "pr", "sha")
    want = {
        # K1's one item (its "findings:" line a continuation), done: merged; its plan.md sub-items
        "1": ("merged", "K1", "1", None, None, None),
        "1.1": ("merged", "K1", "1", None, 31, "b1c2d3e"), "1.2": ("merged", "K1", "1", None, 32, "c2d3e4f"),
        "1.3": ("dropped", "K1", "1", None, None, None),           # its lane state: DROPPED
        # K2's lines without a box, K2 done: 4 is merged; 5 and 6 named again by K3 (not done): K3's [~]
        "2": ("merged", "K2", "2", None, None, None),
        "3": ("handed_out", "K3", "2", "local_wk2", None, None),
        "4": ("handed_out", "K3", "2", "local_wk2", None, None)}
    assert {i: tuple(it[i][k] for k in K) for i in it} == want, {i: tuple(it[i][k] for k in K) for i in it}
    assert [it[i]["title"] for i in ("1", "2", "3", "4")] == ["K1 parser and grammar", "4 Renderer", "5 Fonts",
                                                             "6 Exporter = #40"]
    assert got["chunks"] == {"K1": {"lane": "1", "status": "done"}, "K2": {"lane": "2", "status": "done"},
                             "K3": {"lane": "2", "status": "handed_out"}, "K4": {"lane": "1", "status": "done"}}
    assert [r["pr"] for r in recs if r["event"] == "pr.merged"] == [33, 34]   # booked, no item carries them
    assert got["writer"]["imported_source"] == src
    assert tree(td) == files   # the 1.1.0 files are read only
    # run again: nothing appended; a second copy migrates to the same bytes (keys built from the files)
    assert mig(home)[1] == 0 and log(home) == want_log
    home2 = os.path.join(w, "migrate-briefs-2")
    briefs_copy(home2)
    m.migrate(REPO, "t1", home=home2)
    assert log(home2) == want_log
    # the plan file found again after the migration: nothing (migrated once), and no second import
    open(os.path.join(home, "GONE.md"), "w", encoding="utf-8").write("## Progress\n- [x] K1 parser and grammar\n")
    assert mig(home)[1] == 0 and log(home) == want_log
    refused("already imported", m.import_plan, REPO, "t1", os.path.join(home, "GONE.md"), home=home)
    assert m.add(REPO, "t1", "4", "Kerning", home=home) == "4.1"   # the plan goes on
    # a migration from the briefs that died, then the plan file found again: refused, for a person
    for cut in (3, 25):
        briefs_copy(home)
        orig, count = m.append_line, [0]

        def dying(p, line, orig=orig, count=count, cut=cut):
            if count[0] == cut:
                raise KeyboardInterrupt("killed")
            count[0] += 1
            orig(p, line)
        m.append_line = dying
        try:
            mig(home)
        except KeyboardInterrupt:
            pass
        finally:
            m.append_line = orig
        part = log(home)
        assert part == b"".join(want_log.split(b"\n")[i] + b"\n" for i in range(cut))
        open(os.path.join(home, "GONE.md"), "w", encoding="utf-8").write("## Progress\n- [x] K1 parser and grammar\n")
        refused("source changed", mig, home)
        refused("needs migration", m.add, REPO, "t1", None, "X", home=home)
        os.remove(os.path.join(home, "GONE.md"))   # gone again: the next run finishes it
        plan, n = mig(home)
        assert n == 26 - cut and log(home) == want_log, (cut, n)
    # the brief readers: a box keeps its mark, a line with none is " ", an indented one is passed
    # over, a field line ends the list
    assert m._brief_lines("X: y\nITEMS: 1 Inline\n- [~] A\nB\n  c continues B\n\n- [x] D\nAREA: x\nE\n") == [
        (" ", "1 Inline"), ("~", "A"), (" ", "B"), ("x", "D")]
    assert m._brief_lines("no items here\n- [ ] A\n") == []
    assert m._brief_lines("ITEMS: none\nNone\n-\nA\nAREA:x\nB\n") == [(" ", "A")]
    # an item line in capitals with a colon is no field: only the brief's own fields end the list
    assert m._brief_lines("ITEMS:\nCI: fix the gate\n- plain bullet\n- [ ] after\nPREVIOUS PR: #3\nX\n") == [
        (" ", "CI: fix the gate"), (" ", "plain bullet"), (" ", "after")]
    # a plan under a folder of mount points (here a stand-in for /Volumes) whose volume is not
    # there: not gone, refused; the same folder's own file gone is gone
    mounts = os.path.join(w, "mounts")
    os.makedirs(mounts, exist_ok=True)
    saved_mp = m.MOUNT_PARENTS
    m.MOUNT_PARENTS = saved_mp + (os.path.abspath(mounts).replace("\\", "/"),)
    try:
        td = briefs_copy(home)
        tj = os.path.join(td, "task.json")
        data = json.loads(open(tj, encoding="utf-8").read())
        data["plan"] = os.path.abspath(os.path.join(mounts, "Disk", "plans", "PLAN.md")).replace("\\", "/")
        open(tj, "w", encoding="utf-8").write(json.dumps(data))
        refused("no plan", mig, home)
        assert m._volume_missing(data["plan"]) and not m._volume_missing(os.path.join(home, "GONE.md"))
        assert m._volume_missing(os.path.join(mounts, "x", "..", "Nope", "PLAN.md"))   # normalised
        # the volume there (a folder in it exists), the plan deleted: gone, from the briefs
        os.makedirs(os.path.join(mounts, "Disk", "sub"), exist_ok=True)
        data["plan"] = os.path.abspath(os.path.join(mounts, "Disk", "sub", "GONE.md")).replace("\\", "/")
        open(tj, "w", encoding="utf-8").write(json.dumps(data))
        assert not m._volume_missing(data["plan"])
        mig(home)
        # a mounted volume's own root (here Disk, taken for a mount point): its folder deleted is gone
        disk = os.path.abspath(os.path.join(mounts, "Disk"))
        real_ismount = m.os.path.ismount
        m.os.path.ismount = lambda q: os.path.abspath(q) == disk or real_ismount(q)
        try:
            assert not m._volume_missing(os.path.join(disk, "plans", "PLAN.md"))
        finally:
            m.os.path.ismount = real_ismount
        assert m._volume_missing(os.path.join(disk, "plans", "PLAN.md"))
    finally:
        m.MOUNT_PARENTS = saved_mp
    # a plan named with a trailing separator: its base name is the last part that is not empty
    td = briefs_copy(home)
    tj = os.path.join(td, "task.json")
    data = json.loads(open(tj, encoding="utf-8").read())
    data["plan"] = data["plan"][:-len("GONE.md")] + "gonedir/"
    open(tj, "w", encoding="utf-8").write(json.dumps(data))
    mig(home)
    assert m.read_events(m.events_path(REPO, "t1", home))[0][-1]["source"] == "briefs (plan file missing: gonedir)"
    # a plan on a drive that is not there (unplugged, a share offline) is not gone: refused
    free = [d for d in "QRSTUVWXYZ" if not os.path.exists(d + ":/")] if os.name == "nt" else []
    if free:
        td = briefs_copy(home)
        data = json.loads(open(tj, encoding="utf-8").read())
        data["plan"] = free[0] + ":/nowhere/PLAN.md"
        open(tj, "w", encoding="utf-8").write(json.dumps(data))
        refused("no plan", mig, home)
    # task.json naming a relative path that is not there: refused as before (it may be elsewhere)
    td = briefs_copy(home)
    tj = os.path.join(td, "task.json")
    data = json.loads(open(tj, encoding="utf-8").read())
    data["plan"] = "docs/GONE.md"
    open(tj, "w", encoding="utf-8").write(json.dumps(data))
    refused("no plan", mig, home)
    assert not os.path.exists(os.path.join(td, "events.jsonl"))
elif check == "sessions-write":   # <work dir>: session_register, session_seen, session_ended
    home = os.path.join(args[0], "sessions-write")
    H = home
    if os.path.exists(home):
        shutil.rmtree(home)
    fresh(home)
    fresh(home, task="t2")
    clock = [CLOCK]
    m.now = lambda: clock[0]

    def at(ts):
        clock[0] = ts

    def sp(sid):
        return m.session_path(sid, home)

    def raw(sid):
        return open(sp(sid), "rb").read()

    def sev(task="t1"):   # the session.* records of a task's log
        p = m.events_path(REPO, task, home)
        if not os.path.exists(p):
            return []
        return [r for r in m.read_events(p)[0] if r["event"].startswith("session.")]

    def reg(sid, role="worker", task="t1", lane=None, project=REPO, folder="/work/w"):
        return m.session_register(sid, role, project, folder, task=task, lane=lane, home=home)
    # registered: the file, as a reader reads it, and session.registered in the task's log
    rec, logged = reg("local_w1", lane=2)
    want = {"schema": 1, "id": "local_w1", "role": "worker", "project": REPO, "task": "t1", "lane": "2",
            "folder": "/work/w", "registered": CLOCK, "last_seen": CLOCK, "ended": None}
    assert logged == ["session.registered"] and rec == want, (logged, rec)
    assert raw("local_w1") == (json.dumps(want) + "\n").encode("ascii"), raw("local_w1")
    got, why = m.read_session(sp("local_w1"))
    assert why is None and got == want, why
    assert m.session_state(got, m.parse_ts(CLOCK), 60) == "active"
    ev = sev()
    assert len(ev) == 1, ev
    e = ev[0]
    assert (e["event"], e["sid"], e["lane"], e["session"], e["role"], e["key"], e["ts"]) == (
        "session.registered", "local_w1", "2", "local_w1", "worker", "session:local_w1:registered", CLOCK), e
    plan = same(home)
    assert plan["items"] == [] and plan["imported_at"] is None and plan["events"] == 1, plan   # history only
    # registered again, within the hour: idempotent, last_seen moved, nothing logged
    at("2026-12-01T09:30:00Z")
    rec, logged = reg("local_w1", lane="2")
    assert logged == [] and rec == dict(want, last_seen="2026-12-01T09:30:00Z"), rec
    rec, logged = reg("local_w1", task=None, folder="/elsewhere")   # task and lane kept, folder too
    assert logged == [] and (rec["task"], rec["lane"], rec["folder"]) == ("t1", "2", "/work/w"), rec
    assert len(sev()) == 1
    # seen: last_seen rewritten each time; session.seen only after a silence of an hour or more
    at("2026-12-01T10:29:59Z")
    rec, logged = m.session_seen("local_w1", home=home)   # 59:59 after 09:30:00
    assert logged == [] and rec["last_seen"] == "2026-12-01T10:29:59Z", rec
    for _ in range(50):   # one per ALIVE is never logged
        assert m.session_seen("local_w1", home=home)[1] == []
    at("2026-12-01T11:29:58Z")   # 3599 s after 10:29:59
    assert m.session_seen("local_w1", home=home)[1] == []
    at("2026-12-01T12:29:58Z")   # 3600 s after 11:29:58: logged, once
    rec, logged = m.session_seen("local_w1", home=home)
    assert logged == ["session.seen"] and rec["last_seen"] == "2026-12-01T12:29:58Z", (logged, rec)
    assert m.session_seen("local_w1", home=home)[1] == []
    ev = sev()
    assert [r["event"] for r in ev] == ["session.registered", "session.seen"], ev
    assert ev[1]["key"] == "session:local_w1:seen:2026-12-01T11:29:58Z" and ev[1]["sid"] == "local_w1", ev[1]
    # register again after an hour's silence counts as a sign of life
    at("2026-12-01T14:00:00Z")
    assert reg("local_w1")[1] == ["session.seen"]
    # a crash between the append and the file's write: the retry appends nothing again
    at("2026-12-01T16:00:00Z")
    orig = m._session_write

    def boom(path, rec):
        raise OSError("crash")
    m._session_write = boom
    try:
        m.session_seen("local_w1", home=home)
    except OSError:
        pass
    else:
        raise AssertionError("no crash")
    m._session_write = orig
    assert [r["event"] for r in sev()][-1] == "session.seen" and len(sev()) == 4
    assert m.read_session(sp("local_w1"))[0]["last_seen"] == "2026-12-01T14:00:00Z"   # not written
    at("2026-12-01T16:00:05Z")
    rec, logged = m.session_seen("local_w1", home=home)   # the same silence: its key is taken
    assert logged == [] and rec["last_seen"] == "2026-12-01T16:00:05Z" and len(sev()) == 4, sev()
    # ended: the file's ended and session.ended, once; ended stays ended
    at("2026-12-01T17:00:00Z")
    rec, logged = m.session_ended("local_w1", home=home)
    assert logged == ["session.ended"] and rec["ended"] == "2026-12-01T17:00:00Z", rec
    assert m.session_state(rec, m.parse_ts("2026-12-01T17:00:00Z"), 60) == "ended"
    ev = sev()
    assert ev[-1]["event"] == "session.ended" and ev[-1]["key"] == "session:local_w1:ended", ev[-1]
    before = raw("local_w1")
    at("2026-12-01T18:00:00Z")
    assert m.session_ended("local_w1", home=home) == (rec, [])   # idempotent
    refused("session ended", m.session_seen, "local_w1", home=home)
    refused("session ended", reg, "local_w1")
    assert raw("local_w1") == before and len(sev()) == len(ev)
    # a crash after session.ended was appended: the retry appends nothing again
    reg("local_w3")
    m._session_write = boom
    try:
        m.session_ended("local_w3", home=home)
    except OSError:
        pass
    m._session_write = orig
    n = len(sev())
    rec, logged = m.session_ended("local_w3", home=home)
    assert logged == [] and rec["ended"] == "2026-12-01T18:00:00Z" and len(sev()) == n
    # a null task: the file alone; session.registered in the first task it is set to
    t1_log = log(home)
    at("2026-12-01T19:00:00Z")
    rec, logged = reg("local_m1", role="manager", task=None, folder="/work/m")
    assert logged == [] and rec["task"] is None and rec["lane"] is None and log(home) == t1_log
    assert not os.path.exists(m.events_path(REPO, "t2", home))
    at("2026-12-01T21:00:00Z")
    assert m.session_seen("local_m1", home=home)[1] == []   # an hour's silence, but no log to write to
    rec, logged = reg("local_m1", role="manager", task="t2", folder="/work/m")
    assert logged == ["session.registered"] and rec["task"] == "t2", (logged, rec)
    assert [r["event"] for r in sev("t2")] == ["session.registered"] and log(home) == t1_log
    same(home, "t2")
    assert reg("local_m1", role="manager", task="t2")[1] == []   # once
    # conflicts with the file: nothing written
    before = raw("local_m1")
    refused("session conflict", reg, "local_m1", role="manager", task="t1")
    refused("session conflict", reg, "local_m1", role="worker", task="t2")
    refused("session conflict", reg, "local_m1", role="manager", task="t2", project="acme/other")
    reg("local_w2", lane=1)
    refused("session conflict", reg, "local_w2", lane=3)
    assert raw("local_m1") == before
    # an id that differs from an existing one only in case
    refused("id case", reg, "LOCAL_W2")
    assert sorted(os.listdir(m.sessions_dir(home))) == [
        "local_m1.json", "local_w1.json", "local_w2.json", "local_w3.json"]
    # bad and reserved ids, bad fields, a task that is not there: nothing written anywhere
    for bad in ("", "a b", ".x", "x.", "con", "NUL.txt", "lpt1", "a" * 201, "../x", "x/y", 5, None):
        for fn, a in ((reg, (bad,)), (m.session_seen, (bad,)), (m.session_ended, (bad,))):
            kw = {} if fn is reg else {"home": home}
            refused("bad session id", fn, *a, **kw)
    for kw in ({"role": "executor"}, {"role": "user"}, {"project": "nope"}, {"folder": ""},
               {"folder": "a\nb"}, {"folder": None}, {"task": "x1"}, {"lane": ""}, {"lane": -1},
               {"lane": True}):
        refused("bad field", reg, "local_new", **kw)
    refused("no such task", reg, "local_new", task="t9")
    refused("no such session", m.session_seen, "local_none", home=home)
    refused("no such session", m.session_ended, "local_none", home=home)
    assert not os.path.exists(sp("local_new")) and not os.path.exists(sp("local_none"))
    assert not os.path.exists(m.task_dir(REPO, "t9", home))
    # a file that is not a schema-1 session: refused, left as it is
    open(sp("local_bad"), "wb").write(b'{"schema": 1, "id": "local_bad"}\n')
    for fn, a, kw in ((m.session_seen, ("local_bad",), {"home": home}),
                      (m.session_ended, ("local_bad",), {"home": home}), (reg, ("local_bad",), {})):
        refused("bad session", fn, *a, **kw)
    assert raw("local_bad") == b'{"schema": 1, "id": "local_bad"}\n'
    # a field a reader does not know is kept, after the table's
    p = sp("local_w2")
    d = json.loads(open(p, encoding="utf-8").read())
    d["zz_future"] = {"x": 1}
    open(p, "w", encoding="utf-8").write(json.dumps(d))
    rec, _ = m.session_seen("local_w2", home=home)
    d2 = json.loads(open(p, encoding="utf-8").read())
    assert list(d2) == list(m.SESSION_KEYS) + ["zz_future"] and d2["zz_future"] == {"x": 1}, d2
    # a key that would not be valid (an id near 200 characters, a last_seen that is not printable
    # ASCII) is hashed, still one per session and event
    k = m._session_key("s" * 200, "registered")
    assert k.startswith("session:") and len(k) <= m.KEY_MAX and "s" * 50 not in k, k
    assert k == m._session_key("s" * 200, "registered") != m._session_key("s" * 200, "ended")
    assert m._session_key("local_w1", "ended") == "session:local_w1:ended"
    d = json.loads(open(p, encoding="utf-8").read())
    d["last_seen"] = "not a time é"
    open(p, "w", encoding="utf-8").write(json.dumps(d))
    n = len(sev())
    rec, logged = m.session_seen("local_w2", home=home)   # not a time: logged
    assert logged == ["session.seen"] and len(sev()) == n + 1, logged
    k = sev()[-1]["key"]
    assert k == m._session_key("local_w2", "seen:not a time é") and len(k) == 8 + 64, k
    # the readers on these files: shapes unchanged (the bad one reported, the rest read)
    recs, skipped = m.list_sessions(home)
    assert [r["id"] for r in recs] == ["local_m1", "local_w1", "local_w2", "local_w3"]
    assert skipped == [("local_bad.json", "missing field role")], skipped
    for r in recs:
        assert list(r)[:len(m.SESSION_KEYS)] == list(m.SESSION_KEYS)
        assert m.session_state(r, m.parse_ts("2026-12-01T21:00:00Z"), 10 ** 9) in ("active", "ended")
    # a task whose folder was deleted: the session is still heard from and ended, no event
    fresh(home, task="t3")
    assert reg("local_g", task="t3")[1] == ["session.registered"]
    shutil.rmtree(m.task_dir(REPO, "t3", home))
    at("2026-12-01T23:00:00Z")
    rec, logged = m.session_seen("local_g", home=home)
    assert logged == [] and rec["last_seen"] == "2026-12-01T23:00:00Z", rec
    assert reg("local_g", task="t3")[1] == []
    rec, logged = m.session_ended("local_g", home=home)
    assert logged == [] and rec["ended"] == "2026-12-01T23:00:00Z", rec
    assert m.read_session(sp("local_g"))[0] == rec and not os.path.exists(m.task_dir(REPO, "t3", home))
    # a file whose task or project names no log (edited by hand): still heard from and ended
    for sid, field, value in (("local_h1", "task", "T1"), ("local_h2", "project", "nope")):
        reg(sid)
        q = sp(sid)
        d = json.loads(open(q, encoding="utf-8").read())
        d[field] = value
        d["last_seen"] = "2026-12-01T00:00:00Z"
        open(q, "w", encoding="utf-8").write(json.dumps(d))
        n = len(sev())
        assert m.session_seen(sid, home=home)[1] == []
        rec, logged = m.session_ended(sid, home=home)
        assert logged == [] and rec["ended"] == "2026-12-01T23:00:00Z" and rec[field] == value, rec
        assert len(sev()) == n
    same(home)
    assert not [f for f in os.listdir(m.sessions_dir(home)) if f.endswith((".lock", ".tmp"))]
elif check == "session-worker":   # <home> <sid> <n> <what>: n session calls; a refused seen ends the loop
    home, sid, n, what = args[0], args[1], int(args[2]), args[3]
    for i in range(n):
        try:
            if what == "seen":
                m.session_seen(sid, home=home)
            elif what == "register":
                m.session_register(sid, "worker", REPO, "/work/w", task="t1", lane=1, home=home)
            elif what == "ended":
                if i == n // 2:
                    m.session_ended(sid, home=home)
                else:
                    m.session_seen(sid, home=home)
        except m.Refused as e:
            assert e.reason == "session ended", e
            if what != "register":
                break
elif check == "sessions-race":   # <work dir>: two processes on one session file
    home = os.path.join(args[0], "sessions-race")
    H = home
    if os.path.exists(home):
        shutil.rmtree(home)
    fresh(home)
    me = [sys.executable, "-I", os.path.abspath(__file__), path]

    def run(*jobs):
        procs = [subprocess.Popen(me + ["session-worker", home] + list(j)) for j in jobs]
        assert [p.wait() for p in procs] == [0] * len(procs)

    def sev():
        recs, st = m.read_events(m.events_path(REPO, "t1", home))
        assert st["records"] == st["lines"] and st["glued"] == st["torn"] == 0, st
        return [r for r in recs if r["event"].startswith("session.")]
    # two processes registering one new session: one file, one session.registered
    run(("local_r", "30", "register"), ("local_r", "30", "register"))
    assert [r["event"] for r in sev()] == ["session.registered"]
    # after an hour's silence two processes signal life 40 times each: one session.seen
    p = m.session_path("local_r", home)
    d = json.loads(open(p, encoding="utf-8").read())
    d["last_seen"] = "2000-01-01T00:00:00Z"
    open(p, "w", encoding="utf-8").write(json.dumps(d))
    run(("local_r", "40", "seen"), ("local_r", "40", "seen"))
    assert [r["event"] for r in sev()] == ["session.registered", "session.seen"], sev()
    rec, why = m.read_session(p)
    assert why is None and rec["last_seen"] != "2000-01-01T00:00:00Z" and rec["ended"] is None, (why, rec)
    # both end it halfway through their signs of life: ended is not lost, logged once
    run(("local_r", "40", "ended"), ("local_r", "40", "ended"))
    rec, why = m.read_session(p)
    assert why is None and rec["ended"] is not None and rec["task"] == "t1" and rec["lane"] == "1", rec
    assert [r["event"] for r in sev()] == ["session.registered", "session.seen", "session.ended"], sev()
    # one ends it while the other keeps signalling: the seen after it is refused, ended stays
    m.session_register("local_q", "worker", REPO, "/work/q", task="t1", home=home)
    run(("local_q", "200", "seen"), ("local_q", "2", "ended"))
    rec, _ = m.read_session(m.session_path("local_q", home))
    assert rec["ended"] is not None
    assert [r["event"] for r in sev() if r["sid"] == "local_q"] == ["session.registered", "session.ended"]
    same(home)
    assert not [f for f in os.listdir(m.sessions_dir(home)) if f.endswith((".lock", ".tmp"))]
else:
    print(f"unknown check {check}")
    sys.exit(1)
print(f"OK {check}")
WPYEOF
W=(python -I "$T/wprobe.py" "$T/alone/lipok_state.py")
mkdir -p "$T/w"
t import-fixtures 0 "OK import-fixtures" -- "${W[@]}" import-fixtures "$FX/checklists" "$T/w"
t import-later 0 "OK import-later" -- "${W[@]}" import-later "$FX/checklists" "$T/w"
t import-crash 0 "OK import-crash" -- "${W[@]}" import-crash "$FX/checklists" "$T/w"
t orphans 0 "OK orphans" -- "${W[@]}" orphans "$FX/checklists" "$T/w"
t auto-import 0 "OK auto-import" -- "${W[@]}" auto-import "$FX/checklists" "$T/w"
t add-rules 0 "OK add-rules" -- "${W[@]}" add-rules "$T/w"
t table 0 "OK table" -- "${W[@]}" table "$T/w"
t set-rules 0 "OK set-rules" -- "${W[@]}" set-rules "$T/w"
t emit-rules 0 "OK emit-rules" -- "${W[@]}" emit-rules "$T/w"
t repair 0 "OK repair" -- "${W[@]}" repair "$T/w"
t locks 0 "OK locks" -- "${W[@]}" locks "$T/w" "$PY"
t concurrent 0 "OK concurrent" -- "${W[@]}" concurrent "$T/w" "$PY"
t cost 0 "OK cost" -- "${W[@]}" cost "$T/w" "$T/timing.txt"
t watch 0 "OK watch" -- "${W[@]}" watch "$FX/checklists" "$T/w"
t keys 0 "OK keys" -- "${W[@]}" keys "$T/w"
t keys-concurrent 0 "OK keys-concurrent" -- "${W[@]}" keys-concurrent "$T/w"
t incremental 0 "OK incremental" -- "${W[@]}" incremental "$T/w"
t write-cli 0 "OK cli" -- "${W[@]}" cli "$T/w" "$FX/checklists"
t segments 0 "OK segments" -- "${W[@]}" segments "$T/w"
t late-append 0 "OK late-append" -- "${W[@]}" late-append "$T/w"
t segments-race 0 "OK segments-race" -- "${W[@]}" segments-race "$T/w" "$T/timing.txt"
t seg-cost 0 "OK seg-cost" -- "${W[@]}" seg-cost "$T/w" "$T/timing.txt"
t migrate 0 "OK migrate" -- "${W[@]}" migrate "$FX/migrate" "$T/w" "$T/timing.txt"
t migrate-crlf 0 "OK migrate-crlf" -- "${W[@]}" migrate-crlf "$FX/migrate" "$T/w"
t migrate-untouched 0 "OK migrate-untouched" -- "${W[@]}" migrate-untouched "$FX/migrate" "$T/w" "$PY"
t migrate-rules 0 "OK migrate-rules" -- "${W[@]}" migrate-rules "$FX/migrate" "$T/w"
t migrate-crash 0 "OK migrate-crash" -- "${W[@]}" migrate-crash "$FX/migrate" "$T/w"
t migrate-race 0 "OK migrate-race" -- "${W[@]}" migrate-race "$FX/migrate" "$T/w"
t file-order-ids 0 "OK file-order-ids" -- "${W[@]}" file-order-ids "$FX/checklists" "$T/w"
t migrate-briefs 0 "OK migrate-briefs" -- "${W[@]}" migrate-briefs "$FX/migrate-briefs" "$T/w"
t sessions-write 0 "OK sessions-write" -- "${W[@]}" sessions-write "$T/w"
t sessions-race 0 "OK sessions-race" -- "${W[@]}" sessions-race "$T/w"
t write-unknown 1 "unknown check nothing" -- "${W[@]}" nothing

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
t cli-usage 2 "USAGE lipok_state.py replay EVENTS [--task T] | events EVENTS | plan PLAN | sessions | import R T FILE | add R T PARENT TITLE [DEPS] [key=K] | set R T ID STATUS [k=v ...] | emit R T EVENT [k=v ...] | rebuild R T | migrate R T [FILE]" -- "${S[@]}"
t cli-usage-args 2 "USAGE lipok_state.py replay EVENTS [--task T] | events EVENTS | plan PLAN | sessions | import R T FILE | add R T PARENT TITLE [DEPS] [key=K] | set R T ID STATUS [k=v ...] | emit R T EVENT [k=v ...] | rebuild R T | migrate R T [FILE]" -- "${S[@]}" replay
t fixtures-untouched 0 "" -- test "$(sums)" = "$FXSUM"
t home-untouched 0 "" -- test -z "$(ls -A "$LIPOK_HOME" 2>/dev/null | grep -v '^sessions$')"
[ -f "$T/timing.txt" ] && cat "$T/timing.txt"
echo "PASS=$PASS FAIL=$FAIL"
