#!/usr/bin/env python3
"""lipok_state.py - the Execution State Engine's files, read side.

A task's state is one append-only log, <task>/events.jsonl; its plan, <task>/plan.json, is the
snapshot that replaying the log gives; each Lipok session has one file, sessions/<id>.json.
The formats and the rules a reader follows are docs/state/schema.md. This module reads them,
replays a log into a plan and appends one line safely; it writes no snapshot and no session
(the write side comes later, in this module, on top of these functions).

Standard library only; importable on its own (it imports nothing from lipok.py).

Usage (read-only, for tests and for a look at a task):
  python -I lipok_state.py replay EVENTS [--task T]
                                                the canonical plan.json that EVENTS gives, for
                                                task T (default: the log's folder, which must then be t<n>)
  python -I lipok_state.py events EVENTS        what reading EVENTS kept and skipped
  python -I lipok_state.py plan PLAN            check a plan.json; prints its item count
  python -I lipok_state.py sessions             the sessions under <LIPOK_HOME>/sessions
Exit codes: 0 done, 1 a file cannot be read or is not schema 1, 2 usage.
"""
import datetime
import json
import os
import pathlib
import re
import sys

SCHEMA = 1
MAX_LINE = 4096   # bytes of one log line, its newline included

# The closed event vocabulary (docs/state/schema.md, "Events"). New names are added, never
# renamed or reused; a reader meets a name it does not know and goes on.
EVENTS = frozenset({
    "task.created", "task.closed",
    "plan.imported",
    "item.added", "item.moved", "item.handed_out", "item.started", "item.ready", "item.merged",
    "item.blocked", "item.decision", "item.answered", "item.dropped",
    "chunk.handed_out", "chunk.done",
    "gate.passed", "gate.failed",
    "pr.opened", "pr.verified", "pr.merged",
    "session.registered", "session.seen", "session.ended",
    "lane.deployed", "lane.paused", "lane.resumed",
})
STATUSES = ("pending", "handed_out", "working", "ready", "merged", "blocked", "decision", "dropped")
# The status an item event leaves its item in.
ITEM_STATUS = {
    "item.handed_out": "handed_out", "item.started": "working", "item.ready": "ready",
    "item.merged": "merged", "item.blocked": "blocked", "item.decision": "decision",
    "item.answered": "working", "item.dropped": "dropped",
}
ITEM_KEYS = ("id", "title", "parent", "status", "deps", "chunk", "lane", "owner", "pr", "sha",
             "added_by", "added_at")
SESSION_KEYS = ("schema", "id", "role", "project", "task", "lane", "folder", "registered",
                "last_seen", "ended")

ID_RE = re.compile(r"[1-9][0-9]*(?:\.[1-9][0-9]*)*")
REPO_RE = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
TASK_RE = re.compile(r"t[1-9][0-9]*")
NAME_RE = re.compile(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*")   # a session id as a file name
RESERVED_RE = re.compile(r"(?i)con|prn|aux|nul|com[0-9]|lpt[0-9]")   # Windows device names
GLUE_RE = re.compile(rb'\{[ \t]*"')   # where a glued record can start (read_events)
TS_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")


# ---------------------------------------------------------------- paths

def lipok_home():
    """<LIPOK_HOME>, resolved as lipok.py resolves it: the variable, else ~/.lipok. Read at each
    call, so a caller that sets the variable later is honoured."""
    return pathlib.Path(os.environ.get("LIPOK_HOME", pathlib.Path.home() / ".lipok"))


def task_dir(repo, task, home=None):
    """<home>/projects/<owner>-<repo>/tasks/<task>. ValueError for a repo that is not owner/name
    or a task id that is not t<n>."""
    if not isinstance(repo, str) or not REPO_RE.fullmatch(repo):
        raise ValueError(f"repo must be owner/name, got {repo!r}")
    if not isinstance(task, str) or not TASK_RE.fullmatch(task):
        raise ValueError(f"task must be t<n>, got {task!r}")
    base = lipok_home() if home is None else pathlib.Path(home)
    return base / "projects" / repo.replace("/", "-") / "tasks" / task


def events_path(repo, task, home=None):
    return task_dir(repo, task, home) / "events.jsonl"


def plan_path(repo, task, home=None):
    return task_dir(repo, task, home) / "plan.json"


def sessions_dir(home=None):
    return pathlib.Path(lipok_home() if home is None else home) / "sessions"


def session_path(session_id, home=None):
    """sessions/<id>.json. ValueError for an id that cannot be a file name on every OS: outside
    [A-Za-z0-9_.-], starting or ending with '.', longer than 200, or a Windows device name
    (CON, NUL, COM1, ... in any case, alone or before a dot)."""
    if (not isinstance(session_id, str) or not NAME_RE.fullmatch(session_id)
            or len(session_id) > 200 or session_id.endswith(".")
            or RESERVED_RE.fullmatch(session_id.split(".", 1)[0])):
        raise ValueError(f"session id must be [A-Za-z0-9_.-]+, no '.' at either end and no "
                         f"Windows device name, got {session_id!r}")
    return sessions_dir(home) / f"{session_id}.json"


# ---------------------------------------------------------------- append

def append_line(path, line):
    """Append `line` and a newline to `path` in one write that concurrent writers cannot split or
    overwrite. POSIX: one write(2) on an O_APPEND descriptor. Windows: the C runtime's O_APPEND
    seeks and then writes, two steps that race, so the file is opened with FILE_APPEND_DATA
    alone, and the kernel puts each WriteFile at the end of the file.

    ValueError for a line that holds a newline or a carriage return, or that is longer than
    MAX_LINE bytes with its newline: one line is one record, and a write that small is not split
    by a local file system. It writes exactly those bytes and reads nothing first: a check of the
    file's last byte races with another writer's append still in flight, so a torn end left by
    a writer killed mid-write is not repaired here. The next record is then glued onto that
    fragment, and read_events recovers it (stats "glued"). OSError for a failed or short write
    (tests fake os.write on POSIX and kernel32's WriteFile on Windows to reach it; a real short
    write is not provoked)."""
    if not isinstance(line, str) or "\n" in line or "\r" in line:
        raise ValueError("append_line: one line, no newline or carriage return")
    data = (line + "\n").encode("utf-8")
    if len(data) > MAX_LINE:
        raise ValueError(f"append_line: {len(data)} bytes, more than {MAX_LINE}")
    if sys.platform != "win32":
        fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
        try:
            done = os.write(fd, data)
            if done != len(data):   # disk full or a file-size limit: say so, never exit 0
                raise OSError(f"short write: {done} of {len(data)} bytes")
        finally:
            os.close(fd)
        return
    import ctypes
    from ctypes import wintypes as w
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    k32.CreateFileW.argtypes = [w.LPCWSTR, w.DWORD, w.DWORD, ctypes.c_void_p, w.DWORD, w.DWORD,
                                w.HANDLE]
    k32.CreateFileW.restype = w.HANDLE
    k32.WriteFile.argtypes = [w.HANDLE, ctypes.c_char_p, w.DWORD, ctypes.POINTER(w.DWORD),
                              ctypes.c_void_p]
    k32.CloseHandle.argtypes = [w.HANDLE]
    # FILE_APPEND_DATA; share read, write and delete; OPEN_ALWAYS; FILE_ATTRIBUTE_NORMAL
    handle = k32.CreateFileW(str(path), 0x0004, 0x7, None, 4, 0x80, None)
    if handle is None or handle == ctypes.c_void_p(-1).value:
        err = ctypes.get_last_error()
        raise OSError(None, ctypes.FormatError(err).strip(), str(path), err)
    try:
        done = w.DWORD(0)
        if not k32.WriteFile(handle, data, len(data), ctypes.byref(done), None):
            err = ctypes.get_last_error()
            raise OSError(None, ctypes.FormatError(err).strip(), str(path), err)
        if done.value != len(data):
            raise OSError(f"short write: {done.value} of {len(data)} bytes")
    finally:
        k32.CloseHandle(handle)


# ---------------------------------------------------------------- reading

def _no_dupes(pairs):
    seen = {}
    for k, v in pairs:
        if k in seen:
            raise ValueError(f"duplicate key {k!r}")
        seen[k] = v
    return seen


def _no_constant(name):
    raise ValueError(f"{name} is not JSON")


def parse_json(text):
    """A JSON value, strictly: no duplicate keys, no NaN or Infinity. ValueError otherwise
    (RecursionError included: a deeply nested line is an invalid line, not a crash)."""
    try:
        return json.loads(text, object_pairs_hook=_no_dupes, parse_constant=_no_constant)
    except RecursionError:
        raise ValueError("nested too deep")


def is_schema1(rec):
    """The file's own schema is the integer 1. A missing schema is not 1 (every file of this
    engine is written with one), nor are true and 1.0."""
    s = rec.get("schema") if isinstance(rec, dict) else None
    return type(s) is int and s == SCHEMA


def read_events(path):
    """Read a task log. Returns (records, stats): the schema-1 records in file order, and
    {"lines", "records", "blank", "invalid", "other_schema", "torn", "glued"} counts.

    A last line without its newline is torn (its writer died mid-write, or is still writing) and
    counted in "torn", whatever it holds. A line that is not JSON but ends in a JSON object
    starting at a later '{"' is "glued": a torn fragment with the next append written onto it.
    The object at its end (from the first such '{' whose rest parses) is read as a line of its own,
    and so is the fragment when it is a whole object itself; a fragment that is not is lost.
    A line that is not UTF-8 JSON of an object with a string "event" and a string "ts" is
    "invalid"; an object whose schema is not 1 is "other_schema". None of these stops the read.
    A missing file is no records. Other OSError (unreadable) propagates."""
    stats = {"lines": 0, "records": 0, "blank": 0, "invalid": 0, "other_schema": 0, "torn": 0,
             "glued": 0}
    try:
        data = pathlib.Path(path).read_bytes()
    except FileNotFoundError:
        return [], stats
    parts = data.split(b"\n")
    tail = parts.pop()   # after the last newline: b"" when the file ends whole
    records = []

    def keep(rec):
        if not isinstance(rec, dict):
            stats["invalid"] += 1
        elif not is_schema1(rec):
            stats["other_schema"] += 1
        elif not isinstance(rec.get("event"), str) or not isinstance(rec.get("ts"), str):
            stats["invalid"] += 1
        else:
            records.append(rec)

    for raw in parts:
        stats["lines"] += 1
        if not raw.strip():
            stats["blank"] += 1
            continue
        try:
            rec = parse_json(raw.decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            split = _unglue(raw)
            if split is None:
                stats["invalid"] += 1
            else:
                stats["glued"] += 1
                for rec in split:
                    keep(rec)
            continue
        keep(rec)
    if tail:
        stats["lines"] += 1
        stats["torn"] += 1
    stats["records"] = len(records)
    return records, stats


def _unglue(raw):
    """[fragment object, glued object] or [glued object] for a line that is a torn fragment
    with a whole JSON object appended to it; None when no such object ends the line. Only lines
    no longer than two records are tried: a fragment is shorter than one. A record has keys, so
    only a '{' followed by a quote (spaces between allowed) can start it."""
    if len(raw) > 2 * MAX_LINE:
        return None
    for start in GLUE_RE.finditer(raw, 1):
        i = start.start()
        try:
            last = parse_json(raw[i:].decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            continue
        try:
            first = parse_json(raw[:i].decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            return [last]
        return [first, last] if isinstance(first, dict) else [last]
    return None


# ---------------------------------------------------------------- replay

def id_key(item_id):
    """Sort key of an item id: "2" < "3" < "3.1" < "3.2" < "10"."""
    return tuple(int(p) for p in item_id.split("."))


def _id(v):
    return isinstance(v, str) and ID_RE.fullmatch(v) is not None


def _str(v):
    return isinstance(v, str) and v != ""


def _lane(v):
    """A lane is written as given, a string or a non-negative integer; kept as a string."""
    if isinstance(v, str) and v:
        return v
    if type(v) is int and v >= 0:
        return str(v)
    return None


def _pr(v):
    return type(v) is int and v > 0


def _opt(ev, key, check):
    """(ok, value): absent or null is (True, None); present and valid is (True, value)."""
    v = ev.get(key)
    if v is None:
        return True, None
    return (True, v) if check(v) else (False, None)


def new_plan(task=None):
    return {"schema": SCHEMA, "task": task, "imported_at": None, "items": {}, "chunks": {},
            "events": 0, "applied": 0, "ignored": 0, "unknown": 0}


def replay(events, task):
    """The plan that `events` (records in file order, as read_events returns them) give.

    Plan-changing events (plan.*, item.*, chunk.*, pr.merged with an "id") are applied in file
    order, never re-sorted by ts; every other event is history and changes nothing here. A
    plan-changing event that cannot apply (an unknown or duplicate id, a field of the wrong type,
    an event without a task or of another task) changes nothing and is counted in "ignored".
    Unknown fields are passed over; so are unknown event names, and one of a plan family is
    counted in "unknown", so a reader can tell that a newer writer's log held more than it
    applied. Nothing in the result depends on when it runs.
    `task` (t<n>) is the task whose plan this is, the one the log's folder names: events of any
    other task, or of none, are ignored, so a stray event cannot take the plan over.
    The result is the plan.json object, with "items" a list in id order. Each record is a dict,
    as read_events returns them."""
    if not isinstance(task, str) or not TASK_RE.fullmatch(task):
        raise ValueError(f"task must be t<n>, got {task!r}")
    plan = new_plan(task)
    items = plan["items"]
    for ev in events:
        plan["events"] += 1
        name = ev.get("event")
        if not isinstance(name, str):
            continue
        family = name.split(".", 1)[0]
        if family not in ("plan", "item", "chunk") and not (name == "pr.merged" and ev.get("id") is not None):
            continue
        if name not in EVENTS:
            plan["unknown"] += 1   # a newer writer's plan event: passed over, and counted
            continue
        if ev.get("task") != task or not _apply(plan, items, name, ev):
            plan["ignored"] += 1
        else:
            plan["applied"] += 1
    plan["items"] = [items[k] for k in sorted(items, key=id_key)]
    return plan


def _apply(plan, items, name, ev):
    """Apply one plan-changing event. False when it cannot apply; then nothing has changed."""
    ts = ev.get("ts")
    if name == "plan.imported":
        plan["imported_at"] = ts
        return True
    if name in ("chunk.handed_out", "chunk.done"):
        chunk = ev.get("chunk")
        ok, lane = _opt(ev, "lane", lambda v: _lane(v) is not None)
        if not _str(chunk) or not ok:
            return False
        c = plan["chunks"].setdefault(chunk, {"lane": None, "status": None})
        if lane is not None:
            c["lane"] = _lane(lane)
        c["status"] = "handed_out" if name == "chunk.handed_out" else "done"
        return True
    item_id = ev.get("id")
    if not _id(item_id):
        return False
    ok_chunk, chunk = _opt(ev, "chunk", _str)
    ok_lane, lane = _opt(ev, "lane", lambda v: _lane(v) is not None)
    ok_pr, pr = _opt(ev, "pr", _pr)
    ok_sha, sha = _opt(ev, "sha", _str)
    ok_owner, owner = _opt(ev, "owner", _str)
    if not (ok_chunk and ok_lane and ok_pr and ok_sha and ok_owner):
        return False
    if name == "item.added":
        title = ev.get("title")
        parent = item_id.rpartition(".")[0] or None
        ok_deps, deps = _opt(ev, "deps", lambda v: isinstance(v, list) and all(_id(d) for d in v))
        if (item_id in items or not _str(title) or not ok_deps
                or ev.get("parent") not in (None, parent) or (parent and parent not in items)):
            return False
        items[item_id] = {
            "id": item_id, "title": title, "parent": parent, "status": "pending",
            "deps": sorted(set(deps or []), key=id_key), "chunk": None, "lane": None,
            "owner": None, "pr": None, "sha": None,
            "added_by": ev.get("session") if _str(ev.get("session")) else None, "added_at": ts,
        }
    elif item_id not in items:
        return False
    item = items[item_id]
    # One rule for every item event: each of these fields it carries (checked above) is set.
    for key, value in (("chunk", chunk), ("lane", lane), ("owner", owner), ("pr", pr), ("sha", sha)):
        if value is not None:
            item[key] = _lane(value) if key == "lane" else value
    if (owner is None and name == "item.started" and _str(ev.get("session"))
            and ev.get("migrated") is not True):   # a migration is not the owner
        item["owner"] = ev["session"]
    if name not in ("item.added", "item.moved"):
        item["status"] = "merged" if name == "pr.merged" else ITEM_STATUS[name]
    return True


def dump_plan(plan):
    """The canonical text of a plan: sorted keys, two-space indent, fixed separators, ASCII
    escapes for anything else, one trailing newline. Write it as is, LF only (it is ASCII)."""
    return json.dumps(plan, sort_keys=True, indent=2, separators=(",", ": "), ensure_ascii=True,
                      allow_nan=False) + "\n"


def load_plan(path):
    """(plan, None) for a schema-1 plan.json; (None, why) when it is missing, unreadable, not
    JSON or of another schema - the caller then replays the log, which is the truth."""
    try:
        text = pathlib.Path(path).read_bytes().decode("utf-8")
    except FileNotFoundError:
        return None, "missing"
    except (OSError, UnicodeDecodeError) as e:
        return None, f"unreadable: {type(e).__name__}"
    try:
        plan = parse_json(text)
    except ValueError as e:
        return None, f"not JSON: {e}"
    if not isinstance(plan, dict):
        return None, "not an object"
    if not is_schema1(plan):
        return None, f"schema {plan.get('schema')!r}, not 1"
    if not isinstance(plan.get("items"), list):
        return None, "no items list"
    if type(plan.get("events")) is not int or plan["events"] < 0:
        return None, "no events count"
    if not all(isinstance(i, dict) for i in plan["items"]):
        return None, "an item is not an object"
    return plan, None


# ---------------------------------------------------------------- sessions

def read_session(path):
    """(record, None) for a schema-1 session file whose "id" is its file name and that has every
    key of SESSION_KEYS; (None, why) otherwise (missing, unreadable, not JSON, another schema, a
    mismatched id, a missing field, a field that is not a non-empty string where the schema says
    string)."""
    path = pathlib.Path(path)
    try:
        text = path.read_bytes().decode("utf-8")
    except FileNotFoundError:
        return None, "missing"
    except (OSError, UnicodeDecodeError) as e:
        return None, f"unreadable: {type(e).__name__}"
    try:
        rec = parse_json(text)
    except ValueError as e:
        return None, f"not JSON: {e}"
    if not isinstance(rec, dict):
        return None, "not an object"
    if not is_schema1(rec):
        return None, f"schema {rec.get('schema')!r}, not 1"
    if rec.get("id") != path.stem:
        return None, f"id {rec.get('id')!r} is not the file name"
    missing = [k for k in SESSION_KEYS if k not in rec]
    if missing:
        return None, f"missing field {missing[0]}"
    for k in SESSION_KEYS[1:]:
        v = rec[k]
        if not (_str(v) or (v is None and k in ("task", "lane", "ended"))):
            return None, f"field {k} is not a non-empty string"
    return rec, None


def parse_ts(value):
    """Seconds since the epoch of a YYYY-MM-DDTHH:MM:SSZ stamp; None for anything else."""
    if not isinstance(value, str) or not TS_RE.fullmatch(value):
        return None
    try:
        when = datetime.datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")
    except ValueError:
        return None
    return when.replace(tzinfo=datetime.timezone.utc).timestamp()


def session_state(rec, now, stale_after):
    """"ended", "active" or "stale" for a session record (as read_session returns it), judged
    from the file alone: "ended" when its "ended" is set; else "stale" when its "last_seen" is
    more than `stale_after` seconds before `now` (seconds since the epoch) or is not a stamp;
    else "active". The threshold is the caller's: the file holds no clock."""
    if rec.get("ended") is not None:
        return "ended"
    seen = parse_ts(rec.get("last_seen"))
    if seen is None or now - seen > stale_after:
        return "stale"
    return "active"


def list_sessions(home=None):
    """(records, skipped): every readable schema-1 session under <home>/sessions, by id, ended
    ones included (their "ended" is not null); and [(file name, why)] for each *.json file that
    could not be used. A missing folder is ([], [])."""
    folder = sessions_dir(home)
    try:
        names = sorted(p.name for p in folder.iterdir() if p.name.endswith(".json"))
    except FileNotFoundError:
        return [], []
    records, skipped = [], []
    for name in names:
        rec, why = read_session(folder / name)
        if rec is None:
            skipped.append((name, why))
        else:
            records.append(rec)
    records.sort(key=lambda r: r["id"])
    return records, skipped


# ---------------------------------------------------------------- CLI

def _out(text):
    sys.stdout.buffer.write(text.encode("ascii", "backslashreplace"))
    sys.stdout.buffer.flush()


def main(argv):
    task = None
    if len(argv) == 4 and argv[0] == "replay" and argv[2] == "--task":
        argv, task = argv[:2], argv[3]
        if not TASK_RE.fullmatch(task):
            print("USAGE --task must be t<n>")
            return 2
    if len(argv) == 2 and argv[0] in ("replay", "events", "plan"):
        cmd, path = argv
        try:
            if cmd == "plan":
                plan, why = load_plan(path)
                if plan is None:
                    _out(f"ERROR {path}: {why}\n")
                    return 1
                print(f"PLAN items={len(plan['items'])}")
                return 0
            records, stats = read_events(path)
        except OSError as e:
            _out(f"ERROR cannot read {path}: {e}\n")
            return 1
        if cmd == "replay":
            if task is None:   # the log's own folder names its task, as task_dir lays it out
                task = pathlib.Path(path).resolve().parent.name
                if not TASK_RE.fullmatch(task):
                    print("USAGE replay: the log's folder is not t<n>; name the task with --task T")
                    return 2
            _out(dump_plan(replay(records, task)))
        else:
            print("EVENTS " + " ".join(f"{k}={stats[k]}" for k in
                                       ("lines", "records", "blank", "invalid", "other_schema", "torn",
                                        "glued")))
        return 0
    if argv == ["sessions"]:
        try:
            records, skipped = list_sessions()
        except OSError as e:
            _out(f"ERROR cannot read {sessions_dir()}: {e}\n")
            return 1
        for r in records:
            state = "ended" if r.get("ended") is not None else "open"   # liveness: session_state
            _out(f"{r['id']} {r.get('role')} {r.get('project')} {r.get('task')} {state}\n")
        for name, why in skipped:
            _out(f"SKIPPED {name}: {why}\n")
        print(f"SESSIONS {len(records)} skipped={len(skipped)}")
        return 0
    print("USAGE lipok_state.py replay EVENTS [--task T] | events EVENTS | plan PLAN | sessions")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
