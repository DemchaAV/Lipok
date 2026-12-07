#!/usr/bin/env python3
"""lipok_state.py - the Execution State Engine's files.

A task's state is one append-only log, <task>/events.jsonl; its plan, <task>/plan.json, is the
snapshot that replaying the log gives; each Lipok session has one file, sessions/<id>.json.
The formats, the rules a reader follows and the rules a writer keeps are docs/state/schema.md.
This module reads them, replays a log into a plan and appends one line safely (the read side),
and writes events under the plan's lock with the snapshot rewritten after each (the write side:
emit, import_plan, add, set_status, rebuild; the lock and atomic write lipok.py uses). Session
files are not written yet.

Standard library only; importable on its own (it imports nothing from lipok.py).

Usage (read-only, for tests and for a look at a task):
  python -I lipok_state.py replay EVENTS [--task T]
                                                the canonical plan.json that EVENTS gives, for
                                                task T (default: the log's folder, which must then be t<n>)
  python -I lipok_state.py events EVENTS        what reading EVENTS kept and skipped
  python -I lipok_state.py plan PLAN            check a plan.json; prints its item count
  python -I lipok_state.py sessions             the sessions under <LIPOK_HOME>/sessions
Usage (writes, for tests; the user's commands are lipok.py's):
  python -I lipok_state.py import R T FILE      import FILE's "## Progress" checklist into task T
  python -I lipok_state.py add R T PARENT TITLE [DEPS]
                                                add an item under PARENT ("-": the top level);
                                                DEPS comma-separated ids
  python -I lipok_state.py set R T ID STATUS [k=v ...]
  python -I lipok_state.py emit R T EVENT [k=v ...]
                                                k=v: the event's fields; session= and role= too
  python -I lipok_state.py rebuild R T          replay the log, rewrite plan.json if it differs
  (R the repository owner/name, T the task t<n>, under LIPOK_HOME)
Exit codes: 0 done, 1 a file cannot be read or is not schema 1, 2 usage, 4 refused
(REFUSED <reason>: <detail>).
"""
import contextlib
import datetime
import json
import os
import pathlib
import re
import sys
import tempfile
import time

SCHEMA = 1
MAX_LINE = 4096   # bytes of one log line, its newline included

# The closed event vocabulary (docs/state/schema.md, "Events"). New names are added, never
# renamed or reused; a reader meets a name it does not know and goes on.
EVENTS = frozenset({
    "task.created", "task.closed",
    "plan.imported",
    "item.added", "item.moved", "item.edited", "item.handed_out", "item.started", "item.ready", "item.merged",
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
        _step(plan, items, ev, task)
    plan["items"] = [items[k] for k in sorted(items, key=id_key)]
    return plan


def _step(plan, items, ev, task):
    """Replay one record onto `plan`, whose "items" is still the dict `items` (id -> item)."""
    plan["events"] += 1
    name = ev.get("event")
    if not isinstance(name, str):
        return
    family = name.split(".", 1)[0]
    if family not in ("plan", "item", "chunk") and not (name == "pr.merged" and ev.get("id") is not None):
        return
    if name not in EVENTS:
        plan["unknown"] += 1   # a newer writer's plan event: passed over, and counted
        return
    if ev.get("task") != task or not _apply(plan, items, name, ev):
        plan["ignored"] += 1
    else:
        plan["applied"] += 1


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
    if name == "item.edited":   # a new title, new deps, or both; neither is nothing to apply
        ok_title, title = _opt(ev, "title", _str)
        ok_deps, deps = _opt(ev, "deps", lambda v: isinstance(v, list) and all(_id(d) for d in v))
        if not (ok_title and ok_deps) or (title is None and deps is None):
            return False
        if title is not None:
            item["title"] = title
        if deps is not None:
            item["deps"] = sorted(set(deps), key=id_key)
    # One rule for every item event: each of these fields it carries (checked above) is set.
    for key, value in (("chunk", chunk), ("lane", lane), ("owner", owner), ("pr", pr), ("sha", sha)):
        if value is not None:
            item[key] = _lane(value) if key == "lane" else value
    if (owner is None and name == "item.started" and _str(ev.get("session"))
            and ev.get("migrated") is not True):   # a migration is not the owner
        item["owner"] = ev["session"]
    if name not in ("item.added", "item.moved", "item.edited"):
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


# ---------------------------------------------------------------- write: lock and atomic write

def now():
    """The time a writer stamps, UTC, YYYY-MM-DDTHH:MM:SSZ (as lipok.py stamps it)."""
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


class Refused(Exception):
    """A write this module will not make. `reason` is a short fixed name (the CLI prints
    "REFUSED <reason>: <detail>" and exits 4); nothing was appended to the log."""

    def __init__(self, reason, detail=""):
        self.reason, self.detail = reason, detail
        super().__init__(f"{reason}: {detail}" if detail else reason)


def write_atomic(path, text):
    """Replace `path` with `text` (UTF-8, LF) so a reader sees the old file or the new one, never
    a part. lipok.py's write_atomic, the same algorithm: a temporary file "<name>.<random>.tmp"
    in the target's folder, then os.replace, retried for 5 s while Windows refuses it because
    another process has the target open."""
    path = pathlib.Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=path.name + ".", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        for i in range(100):
            try:
                os.replace(tmp, path)
                return
            except PermissionError:
                if i == 99:
                    raise
                time.sleep(0.05)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


@contextlib.contextmanager
def file_lock(path, timeout=30):
    """Hold the lock on `path` across processes: the file "<path>.lock", created with O_EXCL and
    holding "<pid> <UTC time>\\n". The same lock as lipok.py's file_lock (same name, format and
    rules), so this module and lipok.py exclude each other on one file: a lock older than 120 s
    by its mtime is left by a killed process and taken over; the wait is 0.05 s between tries;
    after `timeout` seconds it raises Refused("locked")."""
    lock = pathlib.Path(str(path) + ".lock")
    lock.parent.mkdir(parents=True, exist_ok=True)
    end = time.time() + timeout
    while True:
        try:
            fd = os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
            os.write(fd, f"{os.getpid()} {now()}\n".encode())
            os.close(fd)
            break
        except (FileExistsError, PermissionError):
            # PermissionError: Windows, while another process is deleting the lock file.
            try:
                if time.time() - lock.stat().st_mtime > 120:   # left by a killed process
                    lock.unlink()
                    continue
            except (FileNotFoundError, PermissionError):
                continue
            if time.time() > end:
                raise Refused("locked", f"{pathlib.Path(path).as_posix()} is locked by another "
                                        f"writer ({lock.as_posix()})")
            time.sleep(0.05)
    try:
        yield
    finally:
        for i in range(100):
            try:
                lock.unlink()
                break
            except FileNotFoundError:
                break
            except PermissionError:
                time.sleep(0.05)


# ---------------------------------------------------------------- write: events

ROLES = ("manager", "worker", "executor", "user")


def _deps(v):
    return isinstance(v, list) and all(_id(d) for d in v)


def _title(v):
    return _str(v) and "\n" not in v and "\r" not in v


def _source(v):
    return _str(v) and "/" not in v and "\\" not in v


def _count(v):
    return type(v) is int and v >= 0


# Every field an event may carry besides the common ones, with its check (docs/state/schema.md,
# "Events"). A field not named here is refused: a new one is added to the schema first.
FIELDS = {
    "id": _id, "parent": _id, "title": _title, "deps": _deps, "chunk": _str,
    "lane": lambda v: _lane(v) is not None, "owner": _str, "pr": _pr, "sha": _str,
    "verdict": _str, "attempt": _pr, "source": _source, "items": _count, "sid": _str,
    "migrated": lambda v: v is True,
}
# The writer's required fields per event (the vocabulary's Required column); ONE_OF: at least one.
REQUIRED = {
    "task.created": ("title",), "task.closed": (), "plan.imported": ("items", "source"),
    "item.added": ("id", "title"), "item.moved": ("id",), "item.edited": ("id",),
    "item.handed_out": ("id", "chunk", "lane"), "item.started": ("id", "attempt"),
    "item.ready": ("id", "pr", "sha"), "item.merged": ("id", "pr"), "item.blocked": ("id",),
    "item.decision": ("id",), "item.answered": ("id",), "item.dropped": ("id",),
    "chunk.handed_out": ("chunk", "lane"), "chunk.done": ("chunk",),
    "gate.passed": ("verdict",), "gate.failed": ("verdict",), "pr.opened": ("pr",),
    "pr.verified": ("pr", "sha", "verdict"), "pr.merged": ("pr",),
    "session.registered": ("sid",), "session.seen": ("sid",), "session.ended": ("sid",),
    "lane.deployed": ("lane",), "lane.paused": ("lane",), "lane.resumed": ("lane",),
}
ONE_OF = {"item.moved": ("chunk", "lane"), "item.edited": ("title", "deps")}
# The fields each event may carry (its Required and Optional columns; any item event also the
# five item fields of the field rule). `migrated` may ride on any event; `source` on item.added,
# plan.imported and a migrated item event (an import's status event).
_ITEM_FIELDS = ("id", "chunk", "lane", "owner", "pr", "sha")
ALLOWED = {name: set(REQUIRED[name]) | {"migrated"} for name in REQUIRED}
for _name in ALLOWED:
    if _name.startswith("item.") or _name == "pr.merged":
        ALLOWED[_name] |= set(_ITEM_FIELDS)
ALLOWED["item.added"] |= {"parent", "deps", "source"}
ALLOWED["item.edited"] |= {"title", "deps"}
ALLOWED["plan.imported"] |= {"source"}
ALLOWED["chunk.done"] |= {"lane"}
ALLOWED["session.registered"] |= {"lane"}
for _name in ("gate.passed", "gate.failed"):
    ALLOWED[_name] |= {"sha", "id"}
ALLOWED["pr.opened"] |= {"id"}
ALLOWED["pr.verified"] |= {"id"}
# The transition table (schema.md, "Transitions"): from each status, the item events allowed.
_ANY_LIVE = ("item.merged", "pr.merged", "item.dropped", "item.moved", "item.edited")
TRANSITIONS = {
    "pending": ("item.handed_out", "item.started") + _ANY_LIVE,
    "handed_out": ("item.handed_out", "item.started", "item.blocked", "item.decision") + _ANY_LIVE,
    "working": ("item.started", "item.handed_out", "item.ready", "item.blocked",
                "item.decision") + _ANY_LIVE,
    "ready": ("item.ready", "item.started", "item.handed_out", "item.blocked",
              "item.decision") + _ANY_LIVE,
    "blocked": ("item.answered", "item.handed_out", "item.blocked", "item.decision") + _ANY_LIVE,
    "decision": ("item.answered", "item.handed_out", "item.blocked", "item.decision") + _ANY_LIVE,
    "merged": (), "dropped": (),
}
FINAL = ("merged", "dropped")
# set_status: the event that takes an item to each status (working: item.answered from blocked
# or decision, else item.started).
STATUS_EVENT = {"handed_out": "item.handed_out", "working": "item.started", "ready": "item.ready",
                "merged": "item.merged", "blocked": "item.blocked", "decision": "item.decision",
                "dropped": "item.dropped"}


def _plan_changing(rec):
    name = rec["event"]
    return (name.split(".", 1)[0] in ("plan", "item", "chunk")
            or (name == "pr.merged" and rec.get("id") is not None))


def make_record(task, event, session=None, role="user", **fields):
    """The record `event` is appended as, checked against the vocabulary: a known name, a role,
    only fields the schema names, each of its type, and the event's required fields (a migrated
    event, `migrated=True`, may leave those out). A field given as None is left out, except
    `source` on plan.imported (null when it imports no items). Refused("unknown event" |
    "unknown field" (also a known field the event does not carry, ALLOWED) | "bad field" |
    "missing field") otherwise. The state is not read here:
    the transition and id rules are checked by the writers, under the plan's lock."""
    if not isinstance(event, str) or event not in EVENTS:
        raise Refused("unknown event", repr(event))
    if not isinstance(task, str) or not TASK_RE.fullmatch(task):
        raise Refused("bad field", f"task {task!r}")
    if role not in ROLES:
        raise Refused("bad field", f"role {role!r}")
    if session is not None and not _str(session):
        raise Refused("bad field", f"session {session!r}")
    rec = {"schema": SCHEMA, "ts": now(), "event": event, "task": task, "session": session,
           "role": role}
    for key in sorted(fields):
        value = fields[key]
        if key not in FIELDS:
            raise Refused("unknown field", key)
        if value is None:
            if key == "source" and event == "plan.imported":
                rec[key] = None
            continue
        if not FIELDS[key](value):
            raise Refused("bad field", f"{key} {value!r}")
        rec[key] = value
    for key in rec:
        if key not in ("schema", "ts", "event", "task", "session", "role") \
                and key not in ALLOWED[event] and not (key == "source" and rec.get("migrated") is True):
            raise Refused("unknown field", f"{key} on {event}")
    if rec.get("migrated") is not True:
        missing = [k for k in REQUIRED[event] if k not in rec]
        if missing:
            raise Refused("missing field", f"{event} needs {missing[0]}")
        one = ONE_OF.get(event)
        if one and not any(k in rec for k in one):
            raise Refused("missing field", f"{event} needs {' or '.join(one)}")
    if event == "plan.imported" and "items" in rec:
        if (rec["items"] == 0) != (rec.get("source") is None):
            raise Refused("bad field", "plan.imported: source is null exactly when items is 0")
    return rec


def _line(rec):
    """The log line of a record: compact JSON, ASCII (an unpaired surrogate is still written)."""
    line = json.dumps(rec, ensure_ascii=True, separators=(",", ":"), allow_nan=False)
    if len(line) + 1 > MAX_LINE:
        raise Refused("too long", f"{rec['event']} is {len(line) + 1} bytes, more than {MAX_LINE}")
    return line


class _State:
    """A task's log as read under the plan's lock and the plan it replays to, advanced record by
    record as a write adds its own (so each is checked against the state the ones before leave)."""

    def __init__(self, records, task):
        self.task = task
        self.records = list(records)
        self.plan = new_plan(task)
        self.items = self.plan["items"]   # a dict, id -> item, while the state lives
        for r in self.records:
            _step(self.plan, self.items, r, task)

    def add(self, rec):
        self.records.append(rec)
        _step(self.plan, self.items, rec, self.task)

    def mine(self, event):
        """This task's records named `event`, with their positions."""
        return [(n, r) for n, r in enumerate(self.records)
                if r.get("event") == event and r.get("task") == self.task]

    def next_id(self, parent):
        """The next free id under `parent` (None: the top level): one past the highest last part
        among every child ever added, dropped ones included."""
        prefix = f"{parent}." if parent else ""
        last = [int(i[len(prefix):]) for i in self.items
                if i.startswith(prefix) and "." not in i[len(prefix):]]
        return f"{prefix}{max(last, default=0) + 1}"

    def started_since_handout(self, item_id):
        """After the item's last item.handed_out, the log holds an item.started for it, or a
        migrated item.ready / item.blocked / item.decision (schema.md, item.answered)."""
        started = False
        for r in self.records:
            if r.get("task") != self.task or r.get("id") != item_id:
                continue
            name = r.get("event")
            if name == "item.handed_out":
                started = False
            elif name == "item.started" or (r.get("migrated") is True and name in
                                            ("item.ready", "item.blocked", "item.decision")):
                started = True
        return started

    def reaches(self, start, goal, edges):
        """True when `goal` is reachable from `start` along deps (`edges` overrides some)."""
        seen, todo = set(), [start]
        while todo:
            cur = todo.pop()
            if cur == goal:
                return True
            if cur in seen:
                continue
            seen.add(cur)
            item = self.items.get(cur)
            todo.extend(edges.get(cur, item["deps"] if item else []))
        return False


def _check(state, rec, imported=False):
    """Refuse `rec` when the writer's rules (schema.md, "Transitions" and "Ids") do not allow it
    in `state`. Migrated records are exempt. `imported`: an item.added of an import, whose id
    comes from the checklist (new, under an existing parent, which may be final: a finished
    stage of the checklist, or one an unfinished import already marked; not the next free id)."""
    if rec.get("migrated") is True:
        return
    name, items = rec["event"], state.items
    if name in ("chunk.handed_out", "chunk.done"):
        cur = state.plan["chunks"].get(rec["chunk"], {}).get("status")
        if name == "chunk.handed_out" and cur == "done":
            raise Refused("transition", f"chunk {rec['chunk']} is done")
        if name == "chunk.done" and cur != "handed_out":
            raise Refused("transition", f"chunk {rec['chunk']} is not handed out")
        return
    if not (name.startswith("item.") or (name == "pr.merged" and "id" in rec)):
        return
    item_id = rec["id"]
    if name == "item.added":
        parent = item_id.rpartition(".")[0] or None
        if rec.get("parent") not in (None, parent):
            raise Refused("bad field", f"parent {rec['parent']} of {item_id}")
        if item_id in items:
            raise Refused("id taken", item_id)
        if parent is not None:
            if parent not in items:
                raise Refused("no such item", f"parent {parent}")
            if items[parent]["status"] in FINAL and not imported:   # a checklist's [x] parent
                raise Refused("final parent", f"{parent} is {items[parent]['status']}")
        if not imported and item_id != state.next_id(parent):
            raise Refused("not next id", f"{item_id}; the next under "
                                         f"{parent or 'the top level'} is {state.next_id(parent)}")
        _check_deps(state, item_id, rec.get("deps") or [])
        return
    if item_id not in items:
        raise Refused("no such item", item_id)
    status = items[item_id]["status"]
    if name not in TRANSITIONS[status]:
        raise Refused("transition", f"{name} is not allowed from {status} ({item_id})")
    if name == "item.answered":
        item = items[item_id]
        if (item["chunk"] is not None and item["lane"] is not None
                and not state.started_since_handout(item_id)):
            raise Refused("not started", f"{item_id} was not started since its hand-out: "
                                         f"answer it with item.handed_out")
    elif name == "item.dropped":
        live = sorted((i["id"] for i in items.values() if i["status"] not in FINAL
                       and i["id"] != item_id and (i["parent"] == item_id or item_id in i["deps"])),
                      key=id_key)
        if live:
            raise Refused("has dependents", f"{item_id} is the parent or a dep of {live[0]}")
    elif name == "item.edited" and "deps" in rec:
        _check_deps(state, item_id, rec["deps"])


def _check_deps(state, item_id, deps):
    for d in deps:
        if d == item_id:
            raise Refused("cycle", f"{item_id} depends on itself")
        if d not in state.items:
            raise Refused("no such item", f"dep {d}")
        if state.items[d]["status"] == "dropped":
            raise Refused("dep dropped", d)
    for d in deps:
        if state.reaches(d, item_id, {item_id: deps}):
            raise Refused("cycle", f"{item_id} -> {d} -> ... -> {item_id}")


# ---------------------------------------------------------------- write: the one write path

def _task_paths(repo, task, home):
    try:
        tdir = task_dir(repo, task, home)
    except ValueError as e:
        raise Refused("bad field", str(e))
    if not tdir.is_dir():
        raise Refused("no such task", tdir.as_posix())
    return tdir, tdir / "events.jsonl", tdir / "plan.json"


def _snapshot(events_file, plan_file, task):
    """Replay the whole log and write plan.json when its bytes differ. The caller holds the lock."""
    records, _ = read_events(events_file)
    plan = replay(records, task)
    text = dump_plan(plan)
    try:
        if pathlib.Path(plan_file).read_bytes() == text.encode("ascii"):
            return plan
    except OSError:
        pass
    write_atomic(plan_file, text)
    return plan


def _write(repo, task, home, decide):
    """The one write path. Under the plan's lock: read the log and replay it; `decide(ctx)` puts
    the records to append (each checked against the state the ones before it leave); all their
    lines are built (and their length checked) before the first is appended; then the whole log
    is replayed again and plan.json written. A refusal appends nothing; plan.json is brought up
    to date either way, which repairs a writer that died between its append and its snapshot.
    Returns (records appended, plan)."""
    tdir, events_file, plan_file = _task_paths(repo, task, home)
    with file_lock(plan_file):
        try:
            records, _ = read_events(events_file)
            ctx = _Ctx(tdir, task, _State(records, task))
            decide(ctx)
            for line in [_line(r) for r in ctx.out]:
                append_line(events_file, line)
        except BaseException:
            try:   # repair the snapshot all the same; the refusal (or error) in flight wins
                _snapshot(events_file, plan_file, task)
            except Exception:
                pass
            raise
        # The log is read again rather than the state above reused: the snapshot is then what
        # landed in the file (a torn end glued onto, say), byte for byte a fresh replay.
        plan = _snapshot(events_file, plan_file, task)
    return ctx.out, plan


def _read_text(path):
    # Windows refuses a read for an instant while another process replaces the file.
    for i in range(100):
        try:
            return pathlib.Path(path).read_bytes().decode("utf-8-sig")
        except PermissionError:
            if i == 99:
                raise
            time.sleep(0.05)


class _Ctx:
    """What a write's `decide` works with: the task folder, the state, the records it puts."""

    def __init__(self, tdir, task, state):
        self.tdir, self.task, self.state, self.out = tdir, task, state, []

    def put(self, rec, imported=False):
        """Check `rec` against the state, stamp it and queue it. `imported`: put by an import,
        the only writer here of plan.imported, a sourced item.added and migrated records; any
        other caller (emit, add, set_status) is refused them, as they skip the writer's rules."""
        if not imported and (rec["event"] == "plan.imported" or "migrated" in rec
                             or (rec["event"] == "item.added" and "source" in rec)):
            raise Refused("bad field", f"{rec['event']}: plan.imported, a sourced item.added and "
                                       f"migrated records are written only by an import")
        rec = dict(rec, ts=now())
        _check(self.state, rec, imported)
        self.state.add(rec)
        self.out.append(rec)

    def ensure_imported(self, session, role, checklist=None, later=False):
        """The import rule (schema.md, "An unfinished import"): a log without a plan.imported,
        or with item.added lines carrying a source after its last one, is imported first — from
        `checklist`, else the plan task.json names, else with no items. A task that ran before
        its log existed (it has chunk folders) is refused: it is migrated, not imported.
        `later`: a log already imported imports `checklist` again after its last plan.imported."""
        done = self.state.mine("plan.imported")
        after = done[-1][0] + 1 if done else 0
        pending = [r for r in self.state.records[after:] if r.get("event") == "item.added"
                   and r.get("task") == self.task and r.get("source") is not None]
        if done and not pending:
            if later:
                self.import_from(checklist, [], session, role)
            return
        if pending:
            source = pending[0]["source"]
            if checklist is not None and pathlib.Path(checklist).name != source:
                raise Refused("unfinished import", f"of {source}, not {pathlib.Path(checklist).name}")
            path = checklist if checklist is not None else self.named_plan(source)
            if path is None:
                raise Refused("unfinished import", f"of {source}, which is not found")
        else:
            chunks = self.tdir / "chunks"
            if chunks.is_dir() and any(p.is_dir() for p in chunks.iterdir()):
                raise Refused("needs migration", f"{self.task} ran before its log existed")
            path = checklist if checklist is not None else self.named_plan(None)
        self.import_from(path, pending, session, role, auto=checklist is None)

    def named_plan(self, source):
        """The plan task.json names (its "plan"); None when there is no task.json, it names none,
        or (given a source) one of another base name. Refused("no plan") when the plan it names
        is not an absolute path to a file: a relative one would depend on the writer's current
        folder. Refused("bad task.json") when task.json is not a JSON object."""
        tj = self.tdir / "task.json"
        if not tj.is_file():
            return None
        try:
            data = json.loads(_read_text(tj))
        except (OSError, ValueError) as e:
            raise Refused("bad task.json", f"{tj.as_posix()}: {type(e).__name__}")
        if not isinstance(data, dict):
            raise Refused("bad task.json", f"{tj.as_posix()} is not an object")
        plan = data.get("plan")
        if not isinstance(plan, str) or not plan:
            return None
        if source is not None and pathlib.Path(plan).name != source:
            return None
        if source is not None and not pathlib.Path(plan).is_file():
            return None   # the caller names the unfinished import
        if not pathlib.Path(plan).is_absolute() or not pathlib.Path(plan).is_file():
            raise Refused("no plan", f"task.json names {plan!r}, not an absolute path to a file: "
                                     f"import it with import_plan")
        return plan

    def import_from(self, path, pending, session, role, auto=False):
        """Put an import of `path` (None: no items): the items replay does not have yet, then a
        migrated status event for each marked one still pending, then plan.imported. `pending`:
        the lines of an unfinished import, which the file must still hold. `auto` (the import a
        first write makes, of the plan task.json names): a plan without a Progress section is an
        import of no items, not a refusal."""
        if path is None:
            entries, source = [], None
        else:
            try:
                text = _read_text(path)
            except (OSError, UnicodeDecodeError) as e:
                raise Refused("no plan", f"{pathlib.Path(path).as_posix()}: {type(e).__name__}")
            if auto and _progress_start(text.split("\n")) is None:
                entries, path, source = [], None, None
            else:
                entries = parse_checklist(text)
        if path is not None:
            source = pathlib.Path(path).name
            if not _source(source):
                raise Refused("bad field", f"source {source!r}")
        by_id = {e["id"]: e for e in entries}
        for r in pending:
            e = by_id.get(r.get("id"))
            if r.get("source") != source or e is None or e["title"] != r.get("title"):
                raise Refused("source changed", f"{source} no longer holds {r.get('id')} "
                                                f"{r.get('title')!r}")
        items, mine = self.state.items, {r.get("id") for r in pending}
        taken = [e["id"] for e in entries if e["id"] in items and e["id"] not in mine]
        if taken:
            raise Refused("id taken", f"{taken[0]} of {source} is already an item")
        for e in entries:   # every item first: a finished parent still takes its children
            if e["id"] not in items:
                self.put(make_record(self.task, "item.added", session, role, id=e["id"],
                                     title=e["title"], source=source), imported=True)
        for e in entries:
            event = MARK_EVENT[e["mark"]]
            if event and items[e["id"]]["status"] == "pending":
                self.put(make_record(self.task, event, session, role, id=e["id"],
                                     migrated=True, source=source), imported=True)
        self.put(make_record(self.task, "plan.imported", session, role, items=len(entries),
                             source=source if entries else None), imported=True)


# ---------------------------------------------------------------- write: the API

def emit(repo, task, event, session=None, role="user", home=None, **fields):
    """Append one event to the task's log and rewrite plan.json, under the plan's lock. The
    event is checked against the vocabulary (make_record) and, for an item or chunk event,
    against the transition table and the id rules on the state replayed under that same lock,
    so the order of the lines and the checks agree. A plan-changing event on a log not imported
    yet finishes the import first. An item.added raises task.json's plan_version, as add does
    (inside the plan's lock, before the append). Refused("bad field") for what only an import or a
    migration writes: plan.imported, an item.added carrying a source, an event with `migrated`
    (exempt from every writer rule; _Ctx.put refuses them). Returns the record appended;
    Refused for any rule it breaks, nothing appended."""
    rec = make_record(task, event, session, role, **fields)

    def decide(ctx):
        if _plan_changing(rec) and rec.get("migrated") is not True:
            ctx.ensure_imported(session, role)
        ctx.put(rec)
        if event == "item.added":   # a new item is a plan change, whichever way it is added
            for r in ctx.out:
                _line(r)
            bump_plan_version(repo, task, home)
    out, _ = _write(repo, task, home, decide)
    return out[-1]


def rebuild(repo, task, home=None):
    """Replay the log under the plan's lock and write plan.json if it differs; returns the plan.
    What every writer does after its append, without an append."""
    return _write(repo, task, home, lambda ctx: None)[1]


def current_plan(repo, task, home=None):
    """(plan, "snapshot") when plan.json is current (its "events" equals the log's record count),
    else (the log's replay, "replayed"). It writes nothing: the next writer (or rebuild) rewrites
    a stale snapshot."""
    tdir = task_dir(repo, task, home)
    records, _ = read_events(tdir / "events.jsonl")
    plan, _why = load_plan(tdir / "plan.json")
    if plan is not None and plan["events"] == len(records):
        return plan, "snapshot"
    return replay(records, task), "replayed"


MARK_EVENT = {" ": None, "~": "item.handed_out", ">": "item.ready", "x": "item.merged",
              "X": "item.merged"}
PROGRESS_RE = re.compile(r"(?i)[ ]{0,3}##[ \t]+(?:Progress|Прогресс)\b.*")
FENCE_RE = re.compile(r"[ \t]*(`{3,}|~{3,})(.*)")


def _fences(lines):
    """(index, line without its CR, inside a fenced code block) for each line; a fence line
    itself counts as inside. A fence opens with three or more backticks or tildes and closes
    with a run of the same character at least as long and nothing after it (CommonMark)."""
    fence = None
    for n, line in enumerate(lines):
        line = line.rstrip("\r")
        m = FENCE_RE.match(line)
        if fence is None and m:
            fence = m.group(1)
            yield n, line, True
        elif fence is not None:
            if (m and m.group(1)[0] == fence[0] and len(m.group(1)) >= len(fence)
                    and not m.group(2).strip()):
                fence = None
            yield n, line, True
        else:
            yield n, line, False
END_RE = re.compile(r"[ ]{0,3}#{1,2}(?:[ \t]|$)")
ITEM_LINE_RE = re.compile(r"([ \t]*)[-*+][ \t]+\[([ ~>xX])\][ \t]+(.*?)[ \t]*")
NUMBER_RE = re.compile(r"([1-9][0-9]*(?:\.[1-9][0-9]*)*)([.):])?[ \t]+(\S.*)")


def _progress_start(lines):
    """The index of the first Progress heading outside a fenced code block, or None."""
    for n, line, fenced in _fences(lines):
        if not fenced and PROGRESS_RE.fullmatch(line):
            return n
    return None


def parse_checklist(text):
    """The items of the first "## Progress" (or "## Прогресс") section of a Markdown plan:
    [{"id", "title", "mark", "line"}] in file order ("line" counts from 1). The section ends at
    the next heading of level 1 or 2; LF and CRLF alike. An item line is "- [m] text" ("*" and
    "+" too) with m one of " ", "~", ">", "x" (or "X"); other lines are passed over. A text that
    starts with a number followed by ".", ")" or ":", or with a dot inside ("1. A", "2) B",
    "3.2 C"), keeps the number as its id and leaves it out of the title; its parent is the id
    without its last part, which must be an item above it. Any other item gets the next free id
    under the item it is indented under, so with no numbers: 1, 2, 3, then 3.1, 3.2 under 3.
    The heading is matched in any case; lines inside a fenced code block (``` or ~~~, closed by
    the same character) are neither items nor headings. A title that starts like a numbered id
    ("3.5 inch drive" with no item 3 above it) is refused, not read as a title. Refused("bad checklist") for no section, a duplicate id, a
    numbered sub-item whose parent is not above it, or an empty title."""
    lines = text.split("\n")
    start = _progress_start(lines)
    if start is None:
        raise Refused("bad checklist", "no '## Progress' section")
    entries, stack, ids = [], [], set()
    for n, line, fenced in _fences(lines):
        if n <= start or fenced:
            continue
        if END_RE.match(line):
            break
        m = ITEM_LINE_RE.fullmatch(line)
        if not m:
            continue
        indent = len(m.group(1).expandtabs(4))
        while stack and stack[-1][0] >= indent:
            stack.pop()
        body = m.group(3)
        num = NUMBER_RE.fullmatch(body)
        if num and (num.group(2) or "." in num.group(1)):
            item_id, title = num.group(1), num.group(3).strip()
            parent = item_id.rpartition(".")[0] or None
            if parent is not None and parent not in ids:
                raise Refused("bad checklist", f"line {n + 1}: {item_id} has no item {parent} above it")
        else:
            parent = stack[-1][1] if stack else None
            prefix = f"{parent}." if parent else ""
            last = [int(i[len(prefix):]) for i in ids
                    if i.startswith(prefix) and "." not in i[len(prefix):]]
            item_id, title = f"{prefix}{max(last, default=0) + 1}", body
        if not title:
            raise Refused("bad checklist", f"line {n + 1}: an empty title")
        if "\r" in title:
            raise Refused("bad checklist", f"line {n + 1}: a carriage return inside the line")
        if item_id in ids:
            raise Refused("bad checklist", f"line {n + 1}: id {item_id} twice")
        ids.add(item_id)
        entries.append({"id": item_id, "title": title, "mark": m.group(2), "line": n + 1})
        stack.append((indent, item_id))
    return entries


def import_plan(repo, task, checklist_path, session=None, role="user", home=None):
    """Import the "## Progress" checklist of `checklist_path` (parse_checklist) under the plan's
    lock: an item.added per item, carrying the file's base name as `source`; for an item whose
    mark is not "[ ]", one migrated status event (handed_out, ready or merged); then
    plan.imported. An unfinished import of the same file is finished (a crash mid-import).
    Refused("already imported") once the log holds a plan.imported with a source: a task imports
    one checklist (one whose only plan.imported has no items can still import). Returns the plan."""
    def decide(ctx):
        for _n, r in ctx.state.mine("plan.imported"):
            if r.get("source") is not None:
                raise Refused("already imported", f"{task} imported {r['source']}")
        ctx.ensure_imported(session, role, checklist=checklist_path, later=True)
    return _write(repo, task, home, decide)[1]


def add(repo, task, parent, title, deps=(), session=None, role="user", home=None):
    """Add an item under `parent` (None or "": the top level) with the next free id there, and
    raise task.json's plan_version (bump_plan_version) inside the plan's lock, after every check
    and before the append: a refusal (a bad task.json, its lock not free) appends nothing, and a
    crash in between leaves at most a raised plan_version without its item. Refused when the
    parent is missing or final, a dep is missing, dropped or would close a cycle, or the title is
    empty, holds a line break or is too long. Returns the new id."""
    parent = parent or None
    if parent is not None and not _id(parent):
        raise Refused("bad field", f"parent {parent!r}")
    deps = list(deps or [])

    def decide(ctx):
        ctx.ensure_imported(session, role)
        ctx.put(make_record(task, "item.added", session, role, id=ctx.state.next_id(parent),
                            title=title, parent=parent, deps=deps or None))
        for rec in ctx.out:
            _line(rec)   # every refusal before the bump
        bump_plan_version(repo, task, home)
    out, _ = _write(repo, task, home, decide)
    return out[-1]["id"]


def bump_plan_version(repo, task, home=None):
    """task.json's plan_version plus one, under task.json's lock (the lock lipok.py's task-set
    takes, so neither loses the other's change), written atomically with every other key as it
    was. Lock order: a writer that holds both takes plan.json.lock first (add does); none takes
    task.json.lock and then plan.json.lock. Returns the new value; None when the task has no
    task.json; Refused("bad task.json") when it is not a JSON object, Refused("locked")."""
    tj = task_dir(repo, task, home) / "task.json"
    if not tj.is_file():
        return None
    with file_lock(tj):
        try:
            data = json.loads(_read_text(tj))
        except (OSError, ValueError) as e:
            raise Refused("bad task.json", f"{tj.as_posix()}: {type(e).__name__}")
        if not isinstance(data, dict):
            raise Refused("bad task.json", f"{tj.as_posix()} is not an object")
        cur = data.get("plan_version")
        data["plan_version"] = (cur if type(cur) is int else 1) + 1
        write_atomic(tj, json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    return data["plan_version"]


def set_status(repo, task, item_id, status, session=None, role="user", home=None, **fields):
    """Take an item to `status` with the event the table allows: handed_out, working
    (item.started; item.answered from blocked or decision), ready, merged, blocked, decision or
    dropped. `fields` ride on the event (chunk, lane, owner, pr, sha, attempt); handed_out takes
    chunk and lane, ready pr and sha, merged pr from the item when not given; item.started gets
    the next attempt. Refused("bad field") for "pending" (no return to pending) or another name,
    and every refusal of emit. Returns the record appended."""
    if "id" in fields:
        raise Refused("bad field", "id: the item is the third argument")
    if status not in STATUS_EVENT:
        raise Refused("bad field", f"status {status!r}" + (": there is no return to pending"
                                                          if status == "pending" else ""))

    def decide(ctx):
        ctx.ensure_imported(session, role)
        item = ctx.state.items.get(item_id)
        if item is None:
            raise Refused("no such item", str(item_id))
        event, extra = STATUS_EVENT[status], dict(fields)
        if status == "working" and item["status"] in ("blocked", "decision"):
            event = "item.answered"
        elif event == "item.started" and extra.get("attempt") is None:
            extra["attempt"] = 1 + sum(1 for _n, r in ctx.state.mine("item.started")
                                       if r.get("id") == item_id)
        for key in {"item.handed_out": ("chunk", "lane"), "item.ready": ("pr", "sha"),
                    "item.merged": ("pr",)}.get(event, ()):
            if extra.get(key) is None and item[key] is not None:
                extra[key] = item[key]
        ctx.put(make_record(task, event, session, role, id=item_id, **extra))
    return _write(repo, task, home, decide)[0][-1]


# ---------------------------------------------------------------- CLI

def _out(text):
    sys.stdout.buffer.write(text.encode("ascii", "backslashreplace"))
    sys.stdout.buffer.flush()


USAGE = ("USAGE lipok_state.py replay EVENTS [--task T] | events EVENTS | plan PLAN | sessions"
         " | import R T FILE | add R T PARENT TITLE [DEPS] | set R T ID STATUS [k=v ...]"
         " | emit R T EVENT [k=v ...] | rebuild R T")
_INT_FIELDS = ("pr", "attempt", "items")


def _pairs(args):
    """k=v arguments as fields: pr, attempt and items as integers when they are digits, deps a
    comma-separated list, migrated=true as true, the rest strings (None for a bad pair)."""
    out = {}
    for a in args:
        k, eq, v = a.partition("=")
        if not eq or not k or k in ("home", "repo", "task"):
            return None   # positional, or not the CLI's to set
        if k in _INT_FIELDS and v.isascii() and v.isdigit():
            v = int(v)
        elif k == "deps":
            v = [d for d in v.split(",") if d]
        elif k == "migrated" and v == "true":
            v = True
        out[k] = v
    return out


def _write_cmd(cmd, rest):
    """The write commands. Returns the exit code."""
    if len(rest) < 2:
        print(USAGE)
        return 2
    repo, task, rest = rest[0], rest[1], rest[2:]
    if cmd == "import" and len(rest) == 1:
        plan = import_plan(repo, task, rest[0])
        print(f"IMPORTED items={len(plan['items'])}")
    elif cmd == "add" and len(rest) in (2, 3):
        deps = [d for d in rest[2].split(",") if d] if len(rest) == 3 else []
        print(f"ADDED {add(repo, task, None if rest[0] == '-' else rest[0], rest[1], deps)}")
    elif cmd in ("set", "emit") and len(rest) >= (2 if cmd == "set" else 1):
        head = 2 if cmd == "set" else 1
        fields = _pairs(rest[head:])
        if fields is None or (cmd == "set" and "id" in fields):
            print(USAGE)
            return 2
        session, role = fields.pop("session", None), fields.pop("role", "user")
        if cmd == "set":
            rec = set_status(repo, task, rest[0], rest[1], session=session, role=role, **fields)
            print(f"SET {rest[0]} {rest[1]} ({rec['event']})")
        else:
            rec = emit(repo, task, rest[0], session=session, role=role, **fields)
            print(f"EMITTED {rec['event']}")
    elif cmd == "rebuild" and not rest:
        print(f"REBUILT events={rebuild(repo, task)['events']}")
    else:
        print(USAGE)
        return 2
    return 0


def main(argv):
    task = None
    if argv and argv[0] in ("import", "add", "set", "emit", "rebuild"):
        try:
            return _write_cmd(argv[0], argv[1:])
        except Refused as e:
            _out(f"REFUSED {e}\n")
            return 4
        except (OSError, ValueError, TypeError) as e:
            _out(f"ERROR {e}\n")
            return 1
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
    print(USAGE)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
