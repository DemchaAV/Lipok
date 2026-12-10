#!/usr/bin/env python3
"""lipok_state.py - the Execution State Engine's files.

A task's state is one append-only log, <task>/events.jsonl; its plan, <task>/plan.json, is the
snapshot that replaying the log gives; each Lipok session has one file, sessions/<id>.json.
The formats, the rules a reader follows and the rules a writer keeps are docs/state/schema.md.
This module reads them, replays a log into a plan and appends one line safely (the read side),
and writes events under the plan's lock with the snapshot rewritten after each (the write side:
emit, import_plan, add, set_status, rebuild, and migrate, which builds the log of a task that
ran before it from Lipok 1.1.0's files; the lock and atomic write lipok.py uses). A writer
goes on from plan.json, which records the log offset it was replayed to, and reads only the log's
bytes after it (a full replay when the snapshot no longer describes the log); an event may carry
an idempotency key, and one whose key the log already holds is not written again. The log
rolls into segments: past SEGMENT_LIMIT bytes a writer seals events.jsonl as events.<n>.jsonl,
and every reader reads the segments in order as one file. A session's file is written by
session_register, session_seen and session_ended, under its own lock, with its session.* events
appended to its task's log.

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
  python -I lipok_state.py add R T PARENT TITLE [DEPS] [key=K]
                                                add an item under PARENT ("-": the top level);
                                                DEPS comma-separated ids
  python -I lipok_state.py set R T ID STATUS [k=v ...]
  python -I lipok_state.py emit R T EVENT [k=v ...]
                                                k=v: the event's fields; session= and role= too
  python -I lipok_state.py rebuild R T          replay the log, rewrite plan.json if it differs
  python -I lipok_state.py migrate R T [FILE]   build the log and plan.json of a 1.1.0 task
                                                (FILE: its plan, when task.json's is relative)
  (R the repository owner/name, T the task t<n>, under LIPOK_HOME)
Exit codes: 0 done, 1 a file cannot be read or is not schema 1, 2 usage, 4 refused
(REFUSED <reason>: <detail>).
"""
import contextlib
import datetime
import hashlib
import json
import os
import pathlib
import re
import sys
import tempfile
import time

SCHEMA = 1
MAX_LINE = 4096   # bytes of one log line, its newline included
KEY_MAX = 200     # characters of an idempotency key (docs/state/schema.md, "Idempotency keys")
WATCHER_MAX = 128   # characters of a watcher id (watch.notified, watch.acked, watch.stopped)
BATCH_MAX = 3072    # characters of watch.notified's batch; the whole line still within MAX_LINE
LOG_WINDOW = 64   # bytes before a snapshot's offset whose hash it records ("The plan")
DUPLICATE = "duplicate"   # what emit, add and set_status return for a key already in the log
FILE_ORDER = "file-order"   # plan.imported's `ids` for a checklist whose numbers are not ids
# The version of the replay rules a snapshot was built with (EVENTS, _step, _apply, _State.add,
# and the reader rules: _parse_lines, _unglue, GLUE_RE): raised with any change to them, so a
# snapshot an older engine built is replayed in full, not gone on from. A name added outside the
# plan families (watch.*) is history to every engine, replays the same, and leaves it as it is.
REPLAY_RULES = 1
# The log rolls into segments (docs/state/schema.md, "Segments"): a writer seals the live file,
# events.jsonl, as events.<n>.jsonl once it holds SEGMENT_LIMIT bytes or more. The variable
# SEGMENT_ENV, a positive integer, replaces the limit; it exists for tests, which roll a log of a
# few hundred bytes.
SEGMENT_LIMIT = 8 * 1024 * 1024
SEGMENT_ENV = "LIPOK_STATE_SEGMENT_BYTES"
SEGMENT_RE = re.compile(r"events\.(0|[1-9][0-9]*)\.jsonl")
_HOLE = '"plan": "' + "0" * 64 + '"'   # log.plan while the canonical text is hashed (dump_plan)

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
    "watch.notified", "watch.acked", "watch.stopped",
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
KEY_RE = re.compile(r"[\x21-\x7e]{1,%d}" % KEY_MAX)
HEX64_RE = re.compile(r"[0-9a-f]{64}")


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
    data, _starts = _read_log(path, 0)
    records, stats, _end = _parse_lines(data)
    return records, stats


def read_events_from(path, start=0, tail=None, starts=None):
    """Read the log whose live file is `path` (every segment, as one file) from byte `start` of
    that whole, for a reader that keeps what it read and goes on later. Returns
    (records, stats, end, starts, tail):
      records, stats  the records and counts of the lines from `start`, as read_events gives them
                      for that part. A last line without its newline is torn: counted in `lines`
                      and `torn` of this call only, not read, and read by a later call once whole
                      (a caller that adds up the counts of its calls keeps only the latest call's
                      torn line);
      end             the byte of the whole just after the last newline, where the next call
                      starts;
      starts          {segment number: the byte of the whole where it starts}, as log_segments
                      numbers them;
      tail            the SHA-256 (hex) of the LOG_WINDOW bytes of the whole before `end`.
    The next call passes the `end`, `tail` and `starts` this one returned. It then gives end None
    (and no records) when the log no longer holds what the earlier call read: it is shorter than
    `start`, the byte before `start` is not a newline, the LOG_WINDOW bytes before it hash to
    another `tail` (truncated, rewritten or replaced, even by a longer file), or a segment the
    earlier call listed starts elsewhere or is gone (a record appended to a sealed segment after
    it was sealed: Segments, "A late record"). The caller then reads the log whole again (read_events, or this
    function from 0). A seal in between changes none of these: the log goes on in the next file.
    Without `tail` and `starts` only the length and the newline are checked. An edit further back
    than LOG_WINDOW bytes before `start` is not looked for (the log is append-only).
    ValueError for a `start` that is not a non-negative integer."""
    if not _count(start):
        raise ValueError(f"start must be a non-negative integer, got {start!r}")
    rs = max(0, start - LOG_WINDOW)
    data, now = _read_log(path, rs)
    head = data[:start - rs]
    if (len(head) != start - rs or (start and not head.endswith(b"\n"))
            or (tail is not None and hashlib.sha256(head).hexdigest() != tail)
            or (starts is not None and any(now.get(n) != s for n, s in starts.items()))):
        _records, stats, _end = _parse_lines(b"")
        return [], stats, None, now, None
    records, stats, end = _parse_lines(data[start - rs:])
    whole = data[:start - rs + end]
    return records, stats, start + end, now, hashlib.sha256(whole[-LOG_WINDOW:]).hexdigest()


def log_segments(path):
    """[(number, path)] of the files of the log whose live file is `path`, in the order they are
    read: its sealed segments events.<n>.jsonl in the same folder, by number, and then the live
    file itself, numbered one past the last sealed one (0 when there is none). Only a log named
    events.jsonl has sealed segments: any other path is a log of one file. The live file need
    not exist (a missing file is empty)."""
    p = pathlib.Path(path)
    sealed = []
    if p.name == "events.jsonl":
        try:
            names = os.listdir(p.parent)
        except (FileNotFoundError, NotADirectoryError):
            names = []
        sealed = sorted(int(mt.group(1)) for mt in map(SEGMENT_RE.fullmatch, names) if mt)
    out = [(n, p.parent / f"events.{n}.jsonl") for n in sealed]
    out.append((sealed[-1] + 1 if sealed else 0, p))
    return out


def segment_limit():
    """The size in bytes past which a writer seals the live file: SEGMENT_ENV when it is set to
    a positive integer (tests), else SEGMENT_LIMIT."""
    v = os.environ.get(SEGMENT_ENV, "")
    return int(v) if v.isascii() and v.isdigit() and int(v) > 0 else SEGMENT_LIMIT


def _size(path):
    try:
        return os.stat(path).st_size
    except FileNotFoundError:
        return 0


def _read_log(path, start):
    """(data, starts): the bytes of the log whose live file is `path` (all its segments, as one
    file: log_segments) from byte `start` of that whole to its end, and {segment number: the
    byte of the whole where that segment starts}. A segment wholly before `start` is not read:
    its size is its file's. A log shorter than `start` gives fewer bytes than its place says,
    which the caller's checks see (_load_state). The list of segments is read again after
    the bytes, and the read is made again when it changed (a writer sealed the live file in
    between), so the bytes are never half the old layout and half the new."""
    for _ in range(100):
        segs = log_segments(path)
        starts, parts, pos = {}, [], 0
        for i, (n, p) in enumerate(segs):
            starts[n] = pos
            if i < len(segs) - 1:
                size = _size(p)
                if pos + size <= start:
                    pos += size
                    continue
            skip = max(0, start - pos)
            b = _read_from(p, skip)
            parts.append(b)
            pos += skip + len(b)
        if log_segments(path) == segs:
            return b"".join(parts), starts
    raise OSError(f"{pathlib.Path(path).as_posix()}: its segments kept changing while it was read")


def _parse_lines(data):
    """read_events on bytes that start at a line start: (records, stats, end), `end` the length
    of `data` up to and including its last newline (what is after it is the torn line). The
    same rules apply to a whole log and to the part of it after a snapshot's offset, which is a
    line start: the two give the same records."""
    stats = {"lines": 0, "records": 0, "blank": 0, "invalid": 0, "other_schema": 0, "torn": 0,
             "glued": 0}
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
    return records, stats, len(data) - len(tail)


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


def derived_status(statuses):
    """The status of a synthesized item (one an import made up as the parent of numbered
    sub-items, docs/state/schema.md "Synthesized parents") from its children's `statuses` (not
    empty), the first rule that holds: every child dropped -> dropped; every child merged or
    dropped -> merged; every child that is not final ready -> ready; a child working, ready,
    blocked, decision or merged -> working; a child handed_out -> handed_out; else pending."""
    live = [s for s in statuses if s not in ("merged", "dropped")]
    if not live:
        return "merged" if "merged" in statuses else "dropped"
    if all(s == "ready" for s in live):
        return "ready"
    if any(s in ("working", "ready", "blocked", "decision", "merged") for s in statuses):
        return "working"
    return "handed_out" if "handed_out" in statuses else "pending"


def new_plan(task=None):
    return {"schema": SCHEMA, "task": task, "imported_at": None, "items": {}, "chunks": {},
            "events": 0, "applied": 0, "ignored": 0, "unknown": 0}


def replay(events, task, log=None):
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
    as read_events returns them. Besides the plan it holds what the writer's rules read from the
    log ("keys", "writer"); "log", the position in the log file the plan was replayed to, is
    `log` (None: records alone have no position; replay_log gives it)."""
    if not isinstance(task, str) or not TASK_RE.fullmatch(task):
        raise ValueError(f"task must be t<n>, got {task!r}")
    state = _State(task)
    for ev in events:
        state.add(ev)
    state.log = log
    return state.to_plan()


def replay_log(path, task):
    """The plan a full replay of the log file `path` gives, with its "log" position: what
    plan.json holds when it is current, byte for byte (dump_plan). A missing file is an empty
    log; OSError for one that cannot be read."""
    if not isinstance(task, str) or not TASK_RE.fullmatch(task):
        raise ValueError(f"task must be t<n>, got {task!r}")
    data, starts = _read_log(path, 0)
    records, _stats, end = _parse_lines(data)
    state = _State(task)
    for ev in records:
        state.add(ev)
    state.log = _position(data, 0, end, starts)
    return state.to_plan()


def _read_from(path, start):
    """The bytes of the log file `path` from byte `start` to its end; b"" for a missing file."""
    try:
        with open(path, "rb") as f:
            f.seek(start)
            return f.read()
    except FileNotFoundError:
        return b""


def _position(data, start, end, starts):
    """The "log" object of a plan replayed up to byte `end` of `data`, which holds the log (its
    segments as one file) from byte `start`; `starts` maps each segment's number to the byte
    where it starts (_read_log). The position, byte `start + end` of the whole (always just
    after a newline: a torn line is not applied), is written in the highest-numbered segment
    that starts at or before it: `segment`, `offset` within it, and `base`, where it starts
    (only for a segment past 0, so a log of one file gives what it gave before segments); then
    the SHA-256 of the LOG_WINDOW bytes of the whole before it (fewer at its start)."""
    pos = start + end
    seg = max(n for n, s in starts.items() if s <= pos)
    log = {"segment": seg, "offset": pos - starts[seg], "rules": REPLAY_RULES,
           "tail": hashlib.sha256(data[max(0, end - LOG_WINDOW):end]).hexdigest()}
    if seg:
        log["base"] = starts[seg]
    return log


def _key(v):
    """An idempotency key: 1 to KEY_MAX printable ASCII characters, no space."""
    return isinstance(v, str) and KEY_RE.fullmatch(v) is not None


class _State:
    """A task's plan as replay builds it (its "items" a dict, id -> item, while it lives), and
    what the writer's rules read from the log besides the plan, kept record by record so it is
    a pure function of the log like the plan itself:
      keys        the idempotency keys of this task's records (emit skips a key already here);
      attempts    id -> the number of this task's item.started records for it (set_status);
      started     the ids with an item.started (or a migrated item.ready / item.blocked /
                  item.decision) after their last item.handed_out (item.answered);
      unfinished  {id, title, source} of each item.added with a source after the last
                  plan.imported (an import a crash cut short);
      imported_source  the source of the first plan.imported with one (import_plan refuses then);
      synthesized the ids a plan.imported names in its `synthesized` (parents an import made up
                  for numbered sub-items whose parent the checklist does not have): replay
                  derives their status from their children (derived_status), never from an
                  event, and the writer refuses every item event on them.
    `log` is the position in the log file the state was read to (None for records alone)."""

    def __init__(self, task):
        self.task = task
        self.plan = new_plan(task)
        self.items = self.plan["items"]
        self.keys, self.attempts, self.started = set(), {}, set()
        self.unfinished, self.imported_source = [], None
        self.synthesized = set()
        self.log = None
        self.from_snapshot, self.tail_records, self.snapshot_offset = False, 0, None
        self.read_end = None   # the byte of the whole log the read ended at (_load_state)

    def add(self, rec):
        """Replay one record and track what the writer reads."""
        _step(self.plan, self.items, rec, self.task)
        if rec.get("task") != self.task:
            return
        name, item_id = rec.get("event"), rec.get("id")
        if _key(rec.get("key")):
            self.keys.add(rec["key"])
        if name == "plan.imported":
            self.unfinished = []
            if self.imported_source is None and rec.get("source") is not None:
                self.imported_source = rec["source"]
            marked = [i for i in rec.get("synthesized") or () if _id(i) and i in self.items] \
                if _synth(rec.get("synthesized")) else []
            self.synthesized.update(marked)
            for i in sorted(marked, key=lambda i: (-i.count("."), id_key(i))):   # deepest first
                self.derive(i)
        elif name == "item.added" and rec.get("source") is not None:
            self.unfinished.append({"id": item_id, "title": rec.get("title"),
                                    "source": rec.get("source")})
        if not _id(item_id):
            return
        if self.synthesized and item_id in self.items and (
                name.startswith("item.") or name == "pr.merged"):
            self.derive(item_id if item_id in self.synthesized else self.items[item_id]["parent"])
        if name == "item.handed_out":
            self.started.discard(item_id)
        elif name == "item.started":
            self.started.add(item_id)
            self.attempts[item_id] = self.attempts.get(item_id, 0) + 1
        elif rec.get("migrated") is True and name in ("item.ready", "item.blocked", "item.decision"):
            self.started.add(item_id)

    def derive(self, item_id):
        """Set the status of the synthesized item `item_id` (None: nothing) from its children's
        (derived_status), then of each synthesized parent above it."""
        while item_id is not None and item_id in self.synthesized:
            kids = [i["status"] for i in self.items.values() if i["parent"] == item_id]
            if kids:
                self.items[item_id]["status"] = derived_status(kids)
            item_id = self.items[item_id]["parent"]

    def next_id(self, parent):
        """The next free id under `parent` (None: the top level): one past the highest last part
        among every child ever added, dropped ones included."""
        prefix = f"{parent}." if parent else ""
        last = [int(i[len(prefix):]) for i in self.items
                if i.startswith(prefix) and "." not in i[len(prefix):]]
        return f"{prefix}{max(last, default=0) + 1}"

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

    def to_plan(self):
        """The plan.json object of this state (sharing its item objects)."""
        plan = dict(self.plan)
        plan["items"] = [self.items[k] for k in sorted(self.items, key=id_key)]
        plan["keys"] = sorted(self.keys)
        plan["log"] = dict(self.log) if self.log is not None else None
        plan["writer"] = {"attempts": dict(self.attempts),
                          "started": sorted(self.started, key=id_key),
                          "unfinished_import": [dict(u) for u in self.unfinished],
                          "imported_source": self.imported_source}
        if self.synthesized:   # absent when none, so a plan without one is as it always was
            plan["writer"]["synthesized"] = sorted(self.synthesized, key=id_key)
        return plan

    @classmethod
    def from_plan(cls, plan, task):
        """The state a plan.json object (parsed) holds, to go on from; None when it is not a
        snapshot of `task` this writer can go on from (a field missing or of the wrong shape; a
        `base` on segment 0, or none on a later one): the caller then replays the log in full.
        Whether the segment is one of the log's is the caller's check (_load_state)."""
        try:
            log, w = plan["log"], plan["writer"]
            if (plan.get("task") != task or not _count(log.get("segment"))
                    or ("base" in log) != (log["segment"] > 0)
                    or ("base" in log and not _count(log["base"]))
                    or not _count(log.get("offset"))
                    or type(log.get("rules")) is not int or log["rules"] != REPLAY_RULES
                    or not isinstance(log.get("tail"), str) or not HEX64_RE.fullmatch(log["tail"])):
                return None
            st = cls(task)
            for k in ("events", "applied", "ignored", "unknown"):
                if not _count(plan.get(k)):
                    return None
                st.plan[k] = plan[k]
            if plan.get("imported_at") is not None and not isinstance(plan["imported_at"], str):
                return None
            chunks = plan.get("chunks")
            if not isinstance(chunks, dict) or not all(
                    isinstance(c, dict) and set(c) == {"lane", "status"} for c in chunks.values()):
                return None
            st.plan["imported_at"] = plan.get("imported_at")
            st.plan["chunks"] = chunks
            for it in plan["items"]:
                if (not isinstance(it, dict) or set(it) != set(ITEM_KEYS) or not _id(it["id"])
                        or it["id"] in st.items or it["status"] not in STATUSES
                        or not _str(it["title"]) or not _deps(it["deps"])
                        or it["parent"] != (it["id"].rpartition(".")[0] or None)):
                    return None
                st.items[it["id"]] = it
            if not isinstance(plan.get("keys"), list) or not all(_key(k) for k in plan["keys"]):
                return None
            st.keys = set(plan["keys"])
            att, started, unf = w["attempts"], w["started"], w["unfinished_import"]
            if (not isinstance(att, dict) or not all(_id(k) and _pr(v) for k, v in att.items())
                    or not isinstance(started, list) or not all(_id(i) for i in started)
                    or not isinstance(unf, list) or not all(
                        isinstance(u, dict) and set(u) == {"id", "title", "source"} for u in unf)):
                return None
            syn = w.get("synthesized", [])
            if "synthesized" in w and (not _synth(syn) or not all(i in st.items for i in syn)):
                return None
            st.attempts, st.started, st.unfinished = dict(att), set(started), list(unf)
            st.synthesized = set(syn)
            st.imported_source = w["imported_source"]
            st.log = dict(log)
            return st
        except (KeyError, TypeError, AttributeError):
            return None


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
    escapes for anything else, one trailing newline. Write it as is, LF only (it is ASCII).
    A plan with a "log" object is sealed: its log.plan is the SHA-256 of the text with log.plan
    set to 64 zeros, whatever it held (a writer goes on only from a snapshot whose seal holds)."""
    log = plan.get("log") if isinstance(plan, dict) else None
    if isinstance(log, dict):
        plan = dict(plan, log=dict(log, plan="0" * 64))
    text = json.dumps(plan, sort_keys=True, indent=2, separators=(",", ": "), ensure_ascii=True,
                      allow_nan=False) + "\n"
    if isinstance(log, dict):
        # The first '"plan": "' of the text is log's: every key sorted before "log" holds no
        # such pair (a title's quotes are escaped; a chunk named "plan" holds an object).
        text = text.replace(_HOLE, f'"plan": "{hashlib.sha256(text.encode("ascii")).hexdigest()}"', 1)
    return text


def _sealed(raw, seal):
    """True when plan.json's bytes `raw` are the canonical text dump_plan sealed with `seal`."""
    if not isinstance(seal, str) or not HEX64_RE.fullmatch(seal):
        return False
    text = raw.replace(f'"plan": "{seal}"'.encode("ascii"), _HOLE.encode("ascii"), 1)
    return hashlib.sha256(text).hexdigest() == seal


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


def _watcher(v):
    """A watcher's id: a session-id-shaped name (NAME_RE), 1 to WATCHER_MAX characters."""
    return isinstance(v, str) and len(v) <= WATCHER_MAX and NAME_RE.fullmatch(v) is not None


def _batch(v):
    """watch.notified's batch: a non-empty string of at most BATCH_MAX characters. The line it
    goes in is still checked against MAX_LINE (_line: "too long"), which escaping can reach."""
    return isinstance(v, str) and 0 < len(v) <= BATCH_MAX


def _synth(v):
    """plan.imported's `synthesized`: a non-empty list of distinct ids."""
    return isinstance(v, list) and bool(v) and all(_id(i) for i in v) and len(set(v)) == len(v)


# Every field an event may carry besides the common ones, with its check (docs/state/schema.md,
# "Events"). A field not named here is refused: a new one is added to the schema first.
FIELDS = {
    "id": _id, "parent": _id, "title": _title, "deps": _deps, "chunk": _str,
    "lane": lambda v: _lane(v) is not None, "owner": _str, "pr": _pr, "sha": _str,
    "verdict": _str, "attempt": _pr, "source": _source, "items": _count, "sid": _str,
    "migrated": lambda v: v is True, "key": _key, "synthesized": _synth,
    "ids": lambda v: v == FILE_ORDER,
    "seq": _count, "batch": _batch, "watcher": _watcher,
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
    "watch.notified": ("seq", "batch", "watcher"), "watch.acked": ("seq", "watcher"),
    "watch.stopped": ("watcher", "verdict"),
}
ONE_OF = {"item.moved": ("chunk", "lane"), "item.edited": ("title", "deps")}
# The fields each event may carry (its Required and Optional columns; any item event also the
# five item fields of the field rule). `migrated` and `key` may ride on any event; `source` on
# item.added, plan.imported and a migrated item event (an import's status event).
_ITEM_FIELDS = ("id", "chunk", "lane", "owner", "pr", "sha")
ALLOWED = {name: set(REQUIRED[name]) | {"migrated", "key"} for name in REQUIRED}
for _name in ALLOWED:
    if _name.startswith("item.") or _name == "pr.merged":
        ALLOWED[_name] |= set(_ITEM_FIELDS)
ALLOWED["item.added"] |= {"parent", "deps", "source"}
ALLOWED["item.edited"] |= {"title", "deps"}
ALLOWED["plan.imported"] |= {"source", "synthesized", "ids"}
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
    if rec.get("migrated") is not True and str(rec.get("key", "")).startswith("migrate:"):
        raise Refused("bad field", f"key {rec['key']!r}: migrate: keys are a migration's")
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
    if item_id in state.synthesized:
        raise Refused("synthesized", f"{item_id}: an import made it up as a parent; its status is "
                                     f"derived from its children")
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
                and item_id not in state.started):
            raise Refused("not started", f"{item_id} was not started since its hand-out: "
                                         f"answer it with item.handed_out")
    elif name == "item.dropped":
        live = sorted((i["id"] for i in items.values() if i["status"] not in FINAL
                       and i["id"] != item_id and (i["parent"] == item_id or item_id in i["deps"])),
                      key=id_key)
        if live:
            raise Refused("has dependents", f"{item_id} is the parent or a dep of {live[0]}")
        # a made-up parent this drop would take to dropped is held to the same rule
        status, cur = {item_id: "dropped"}, items[item_id]["parent"]
        while cur in state.synthesized:
            kids = [status.get(i["id"], i["status"]) for i in items.values() if i["parent"] == cur]
            status[cur] = derived_status(kids)
            if status[cur] != "dropped":
                break
            deps = sorted((i["id"] for i in items.values() if i["status"] not in FINAL
                           and i["id"] not in status and cur in i["deps"]), key=id_key)
            if deps:
                raise Refused("has dependents", f"dropping {item_id} drops {cur}, a dep of {deps[0]}")
            cur = items[cur]["parent"]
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


def _load_state(events_file, plan_file, task, full=False):
    """(state, plan.json's bytes as read or None): the state of the log, read from plan.json and
    the log's bytes after the offset it records, or by a full replay when plan.json cannot be
    gone on from (missing, unreadable, of another shape, another task: _State.from_plan) or no
    longer describes the log (offset-mismatched: its segment is not one of the log's, or the
    segments before it no longer add up to its `base` — a record appended to a sealed segment
    after it was sealed —, the log is shorter than the offset, the byte before the offset is not
    a newline, or the LOG_WINDOW bytes before it hash to another value — a log truncated,
    rewritten or replaced). The log is all its segments read as one file (_read_log).
    `full`: replay in full whatever plan.json holds (rebuild). The state's `log` is where the
    read ended; `from_snapshot` and `tail_records` say how it was read. Writes nothing."""
    try:
        raw = pathlib.Path(plan_file).read_bytes()
    except OSError:
        raw = None
    st = None
    if raw is not None and not full:
        try:
            plan = parse_json(raw.decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            plan = None
        if (isinstance(plan, dict) and is_schema1(plan) and isinstance(plan.get("log"), dict)
                and _sealed(raw, plan["log"].get("plan"))):   # not edited since dump_plan wrote it
            st = _State.from_plan(plan, task)
    start = 0
    if st is not None:
        seg = st.log["segment"]
        off = st.log.get("base", 0) + st.log["offset"]   # the snapshot's byte in the whole log
        start = max(0, off - LOG_WINDOW)
        data, starts = _read_log(events_file, start)
        head = data[:off - start]
        # its segment is not the log's, or the sealed ones before it grew (a late record)
        if (seg not in starts or starts[seg] != st.log.get("base", 0)
                or len(head) != off - start or (off and not head.endswith(b"\n"))
                or hashlib.sha256(head).hexdigest() != st.log["tail"]):
            st = None   # offset-mismatched: replay in full
    if st is None:
        start, p = 0, 0
        data, starts = _read_log(events_file, 0)
        st = _State(task)
    else:
        p = off - start
        st.from_snapshot, st.snapshot_offset = True, off
    records, _stats, end = _parse_lines(data[p:] if p else data)
    for r in records:
        st.add(r)
    st.tail_records = len(records)
    st.log = _position(data, start, p + end, starts)
    st.read_end = start + p + end
    return st, raw


def _snapshot(events_file, plan_file, task, full=False):
    """Bring plan.json up to the log (incrementally, unless `full`) and write it when its bytes
    differ. The caller holds the lock. A task with neither a log nor plan.json (one refused
    before its first record, say a task of Lipok 1.1.0 not migrated yet) keeps having neither:
    there is nothing to snapshot. Returns the plan."""
    st, raw = _load_state(events_file, plan_file, task, full)
    plan = st.to_plan()
    text = dump_plan(plan)
    if raw is None and not any(p.is_file() for _n, p in log_segments(events_file)):
        return plan
    if raw != text.encode("ascii"):
        write_atomic(plan_file, text)
    return plan


class _Duplicate(Exception):
    """A record whose idempotency key the log already holds: the write appends nothing."""


def _write(repo, task, home, decide):
    """The one write path. Under the plan's lock: the state of the log (plan.json and the log's
    bytes after its offset, or a full replay: _load_state); `decide(ctx)` puts the records to
    append (each checked against the state the ones before it leave); all their lines are built
    (and their length checked) before the first is appended; then the log after the offset is
    read again and plan.json written. A refusal appends nothing; plan.json is brought up to date
    either way, which repairs a writer that died between its append and its snapshot. A record
    whose key the log holds (_Duplicate) appends nothing either. Returns (records appended, or
    None for a duplicate; plan)."""
    tdir, events_file, plan_file = _task_paths(repo, task, home)
    with file_lock(plan_file):
        try:
            ctx = _Ctx(tdir, task, _load_state(events_file, plan_file, task)[0])
            try:
                decide(ctx)
            except _Duplicate:
                ctx.out = None
            for line in [_line(r) for r in ctx.out or ()]:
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
        plan = _rotate(events_file, plan_file, task, plan)
    return ctx.out, plan


def _rotate(events_file, plan_file, task, plan):
    """Seal the live file when it holds segment_limit() bytes or more (docs/state/schema.md,
    "Segments"). The caller holds the plan's lock and has just written `plan` to plan.json, whose
    position is in the live file. A live file that ends in a torn line is not sealed (the next
    append, glued onto it, ends it whole). It is renamed to events.<n>.jsonl (n its number), and
    plan.json written again from there: it covers the sealed segment to its end, records a lock-
    free writer appended since the first snapshot included, and is the checkpoint the next
    segment starts from; the next append creates the new live file. A rename that Windows refuses
    (a reader has the file open) is tried again for a second, then left to the next writer.
    Returns the plan as plan.json now holds it."""
    live, size = log_segments(events_file)[-1][0], _size(events_file)
    if size < segment_limit() or (plan.get("log") or {}).get("segment") != live:
        return plan
    with open(events_file, "rb") as f:
        f.seek(size - 1)
        if f.read(1) != b"\n":
            return plan
    sealed = events_file.parent / f"events.{live}.jsonl"
    if sealed.exists():   # not a layout this writer made: leave it as it is
        return plan
    for i in range(20):
        try:
            os.rename(events_file, sealed)
            break
        except OSError as e:   # the write has landed: a rename that fails only waits
            if not isinstance(e, PermissionError) or i == 19:
                return plan
            time.sleep(0.05)
    return _snapshot(events_file, plan_file, task)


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

    def check_key(self, key):
        """Raise _Duplicate when `key` (None: no key) is already in the log or in this write."""
        if key is not None and key in self.state.keys:
            raise _Duplicate(key)

    def put(self, rec, imported=False, skip_duplicate=False):
        """Check `rec` against the state, stamp it and queue it; True when queued. `imported`:
        put by an import, the only writer here of plan.imported, a sourced item.added and
        migrated records; any other caller (emit, add, set_status) is refused them, as they skip
        the writer's rules. A record whose `key` the log (or this write) already holds is not
        queued: it raises _Duplicate (the whole write appends nothing), or with `skip_duplicate`
        (a migration's records, each keyed) it is passed over and put returns False."""
        if not imported and (rec["event"] == "plan.imported" or "migrated" in rec
                             or (rec["event"] == "item.added" and "source" in rec)):
            raise Refused("bad field", f"{rec['event']}: plan.imported, a sourced item.added and "
                                       f"migrated records are written only by an import")
        if skip_duplicate and rec.get("key") in self.state.keys:
            return False
        self.check_key(rec.get("key"))
        rec = dict(rec, ts=now())
        _check(self.state, rec, imported)
        self.state.add(rec)
        self.out.append(rec)
        return True

    def ensure_imported(self, session, role, checklist=None, later=False):
        """The import rule (schema.md, "An unfinished import"): a log without a plan.imported,
        or with item.added lines carrying a source after its last one, is imported first — from
        `checklist`, else the plan task.json names, else with no items. A task that ran before
        its log existed (it has chunk folders) is refused: it is migrated, not imported.
        `later`: a log already imported imports `checklist` again after its last plan.imported."""
        done = self.state.plan["imported_at"] is not None   # a plan.imported of this task
        pending = list(self.state.unfinished)
        if done and not pending:
            if later:
                self.import_from(checklist, [], session, role)
            return
        if pending:
            if _migrating(self.state.keys):   # a migration that died: migrate finishes it
                raise Refused("needs migration", f"{self.task}: its migration did not finish")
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
        entries, source, ids = [], None, None
        if path is not None:
            try:
                text = _read_text(path)
            except (OSError, UnicodeDecodeError) as e:
                raise Refused("no plan", f"{pathlib.Path(path).as_posix()}: {type(e).__name__}")
            if auto and _progress_start(text.split("\n")) is None:
                path = None
            else:
                entries, ids = _read_checklist(text)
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
                             source=source if entries else None,
                             synthesized=[e["id"] for e in entries if e.get("synthesized")] or None,
                             ids=ids),
                 imported=True)


# ---------------------------------------------------------------- write: the API

def emit(repo, task, event, session=None, role="user", home=None, **fields):
    """Append one event to the task's log and rewrite plan.json, under the plan's lock. The
    event is checked against the vocabulary (make_record) and, for an item or chunk event,
    against the transition table and the id rules on the state read under that same lock, so
    the order of the lines and the checks agree. A plan-changing event on a log not imported
    yet finishes the import first. An item.added raises task.json's plan_version, as add does
    (inside the plan's lock, before the append). Refused("bad field") for what only an import or a
    migration writes: plan.imported, an item.added carrying a source, an event with `migrated`
    (exempt from every writer rule; _Ctx.put refuses them). Returns the record appended;
    Refused for any rule it breaks, nothing appended. With `key` (an idempotency key) that a
    record of the log already carries, it appends nothing, checks nothing else and returns
    DUPLICATE: the same command run twice leaves one event."""
    rec = make_record(task, event, session, role, **fields)

    def decide(ctx):
        ctx.check_key(rec.get("key"))   # before any rule: a command done once is not refused
        if _plan_changing(rec) and rec.get("migrated") is not True:
            ctx.ensure_imported(session, role)
        ctx.put(rec)
        if event == "item.added":   # a new item is a plan change, whichever way it is added
            for r in ctx.out:
                _line(r)
            bump_plan_version(repo, task, home)
    out, _ = _write(repo, task, home, decide)
    return DUPLICATE if out is None else out[-1]


def rebuild(repo, task, home=None):
    """Replay the whole log under the plan's lock, whatever plan.json holds, and write plan.json
    if it differs; returns the plan. The repair after a hand edit of the log (one that keeps its
    end, which the offset check cannot see)."""
    _tdir, events_file, plan_file = _task_paths(repo, task, home)
    with file_lock(plan_file):
        return _snapshot(events_file, plan_file, task, full=True)


def current_plan(repo, task, home=None):
    """(plan, "snapshot") when plan.json is current (the log holds no record after the offset
    it records), else (plan, "replayed"): plan.json with the log's records after its offset
    applied in memory, or the whole log replayed when plan.json cannot be gone on from or no
    longer describes the log (_load_state). Either way the plan is what plan.json holds after
    the next write's snapshot. It takes no lock and writes nothing: the next writer (or
    rebuild) rewrites a stale snapshot."""
    tdir = task_dir(repo, task, home)
    st, _raw = _load_state(tdir / "events.jsonl", tdir / "plan.json", task)
    current = st.from_snapshot and st.read_end == st.snapshot_offset   # nothing after it
    return st.to_plan(), "snapshot" if current else "replayed"


# ---------------------------------------------------------------- write: sessions

SEEN_SILENCE = 3600   # seconds of silence after which a sign of life is logged (session.seen)
SESSION_ROLES = ("manager", "worker")


def _session_key(sid, what):
    """The idempotency key of a session event: "session:<id>:<what>", or, when that is not a
    valid key (an id near 200 characters, a last_seen that is not printable ASCII), "session:" and
    the SHA-256 of "<id>:<what>" — still one key per session and event."""
    key = f"session:{sid}:{what}"
    if KEY_RE.fullmatch(key):
        return key
    return "session:" + hashlib.sha256(f"{sid}:{what}".encode("utf-8", "surrogatepass")).hexdigest()


def _session_file(session_id, home):
    """The path of a session's file; Refused("bad session id") for an id session_path refuses."""
    try:
        return session_path(session_id, home)
    except ValueError as e:
        raise Refused("bad session id", str(e))


def _session_read(path):
    """The record of an existing session file; Refused("no such session" | "bad session")."""
    rec, why = read_session(path)
    if why == "missing":
        raise Refused("no such session", path.as_posix())
    if rec is None:
        raise Refused("bad session", f"{path.as_posix()}: {why}")
    return rec


def _session_write(path, rec):
    """The session file, whole and atomically: one line of JSON (ASCII), the keys of
    SESSION_KEYS first and in that order, then any field a reader does not know, kept as read."""
    out = {k: rec[k] for k in SESSION_KEYS}
    out.update((k, v) for k, v in rec.items() if k not in out)
    write_atomic(path, json.dumps(out, ensure_ascii=True) + "\n")


def _session_emit(rec, event, key, home, gone_ok=False, **fields):
    """`event` about session `rec` into the log of its task (none when its task is null), keyed:
    a retry after a crash between the append and the file's write appends nothing again. True
    when a record was appended. `gone_ok` (a session already in that task: seen, ended): a task
    whose folder is gone has no log to write to, as a null task, and the file alone records it —
    so a session whose task was deleted can still be heard from and ended; so does a file whose
    task is not t<n> or whose project is not owner/name (written by hand: readers take any
    non-empty string), which names no log."""
    if rec["task"] is None:
        return False
    if gone_ok and not (TASK_RE.fullmatch(rec["task"]) and REPO_RE.fullmatch(rec["project"])):
        return False
    try:
        out = emit(rec["project"], rec["task"], event, session=rec["id"], role=rec["role"],
                   home=home, sid=rec["id"], key=key, **fields)
    except Refused as e:
        if gone_ok and e.reason == "no such task":
            return False
        raise
    return out != DUPLICATE


def _session_seen_in(rec, t, home):
    """The sign-of-life rule on `rec` at time `t` (a stamp): session.seen into its task's log
    when its last_seen is SEEN_SILENCE seconds or more before `t`, or is not a time; last_seen
    set to `t` either way. Returns the events appended."""
    prev, when = parse_ts(rec["last_seen"]), parse_ts(t)
    logged = []
    if prev is None or when - prev >= SEEN_SILENCE:
        if _session_emit(rec, "session.seen", _session_key(rec["id"], f"seen:{rec['last_seen']}"),
                         home, gone_ok=True):
            logged.append("session.seen")
    rec["last_seen"] = t
    return logged


def session_register(session_id, role, project, folder, task=None, lane=None, home=None):
    """Register a session (docs/state/schema.md, "Sessions"): create sessions/<id>.json and
    append session.registered (key "session:<id>:registered") to its task's log; a session with
    a null task has its file alone, and gets its session.registered when it is registered again
    with a task (the first task it is set to). Registering a session that exists and has not
    ended is idempotent: its role and project must be the same, its task and lane are set when
    they are null in the file and given (a set one given otherwise is refused), its folder stays
    as first registered, and it counts as a sign of life (session_seen's rule) — unless it now
    joins a task, when session.registered is what it logs. An ended session is not registered
    again (its id stays ended). The read-modify-write runs under the file's lock
    (<id>.json.lock); the event is appended inside it (the plan's lock taken after the
    session's), before the file is written. Returns (record as written, [events appended]).
    Refused: "bad session id", "id case" (an existing session's id differs only in case),
    "bad field" (role not manager or worker, project not owner/name, folder not a one-line
    string, task not t<n>, lane not a non-empty string or a non-negative integer), "bad session"
    (the file is there and not a schema-1 session), "session ended", "session conflict" (role,
    project, task or lane differ from the file's), and emit's own ("no such task", "locked" …);
    nothing written then."""
    path = _session_file(session_id, home)
    if role not in SESSION_ROLES:
        raise Refused("bad field", f"role {role!r}: a session is a manager or a worker")
    if not isinstance(project, str) or not REPO_RE.fullmatch(project):
        raise Refused("bad field", f"project {project!r}")
    if not _title(folder):
        raise Refused("bad field", f"folder {folder!r}")
    if task is not None and (not isinstance(task, str) or not TASK_RE.fullmatch(task)):
        raise Refused("bad field", f"task {task!r}")
    if lane is not None:
        if _lane(lane) is None:
            raise Refused("bad field", f"lane {lane!r}")
        lane = _lane(lane)
    with file_lock(path):
        t = now()
        try:
            names = [p.name for p in path.parent.iterdir() if p.name.endswith(".json")]
        except FileNotFoundError:
            names = []
        if path.name not in names:   # not here under this exact name: a new session
            twin = [n for n in names if n.lower() == path.name.lower()]
            if twin:
                raise Refused("id case", f"{session_id!r} differs only in case from {twin[0][:-5]!r}")
            rec = {"schema": SCHEMA, "id": session_id, "role": role, "project": project,
                   "task": task, "lane": lane, "folder": folder, "registered": t,
                   "last_seen": t, "ended": None}
            logged = []
            if _session_emit(rec, "session.registered", _session_key(session_id, "registered"),
                             home, lane=lane):
                logged.append("session.registered")
            _session_write(path, rec)
            return rec, logged
        rec = _session_read(path)
        if rec["ended"] is not None:
            raise Refused("session ended", f"{session_id} ended at {rec['ended']}")
        for k, v in (("role", role), ("project", project), ("task", task), ("lane", lane)):
            if v is not None and rec[k] is not None and rec[k] != v:
                raise Refused("session conflict", f"{session_id}: {k} is {rec[k]!r}, not {v!r}")
        joins = rec["task"] is None and task is not None
        if task is not None:
            rec["task"] = task
        if lane is not None:
            rec["lane"] = lane
        if joins:
            logged = []
            if _session_emit(rec, "session.registered", _session_key(session_id, "registered"),
                             home, lane=rec["lane"]):
                logged.append("session.registered")
            rec["last_seen"] = t
        else:
            logged = _session_seen_in(rec, t, home)
        _session_write(path, rec)
        return rec, logged


def session_seen(session_id, home=None):
    """A sign of life (a line stamped, an ALIVE): the session file's last_seen rewritten to now,
    and session.seen appended to its task's log only when the session comes back after a
    silence of SEEN_SILENCE seconds or more (its previous last_seen that long ago, or not a
    time) — so at most one session.seen per session per hour, never one per call. Its key is
    "session:<id>:seen:<the previous last_seen>", so a retry after a crash between the append
    and the file's write appends nothing again. Under the file's lock, the event inside it, as
    session_register. Returns (record as written, [events appended]). Refused: "bad session id",
    "no such session", "bad session", "session ended" (an ended session stays ended: nothing is
    written), and emit's own (but "no such task": a task whose folder is gone gets no event, and
    last_seen is still written)."""
    path = _session_file(session_id, home)
    with file_lock(path):
        rec = _session_read(path)
        if rec["ended"] is not None:
            raise Refused("session ended", f"{session_id} ended at {rec['ended']}")
        logged = _session_seen_in(rec, now(), home)
        _session_write(path, rec)
        return rec, logged


def session_ended(session_id, home=None):
    """The session stops: its file's `ended` set to now and session.ended (key
    "session:<id>:ended") appended to its task's log. Ending an ended session is idempotent: the
    file is left as it is and nothing appended. Under the file's lock, the event inside it, as
    session_register. Returns (record, [events appended]). A task whose folder is gone (deleted
    by hand) is written no event, and the file is still ended. Refused: "bad session id",
    "no such session", "bad session", and emit's own."""
    path = _session_file(session_id, home)
    with file_lock(path):
        rec = _session_read(path)
        if rec["ended"] is not None:
            return rec, []
        t = now()
        logged = []
        if _session_emit(rec, "session.ended", _session_key(session_id, "ended"), home,
                         gone_ok=True):
            logged.append("session.ended")
        rec["ended"] = t
        _session_write(path, rec)
        return rec, logged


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
SUB_HEADING_RE = re.compile(r"[ ]{0,3}#{3,6}(?:[ \t]+(.*?))?[ \t]*")   # inside the section
CLOSING_RE = re.compile(r"(?:^|[ \t]+)#+$")   # an ATX heading's optional closing sequence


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
    without its last part. Any other item gets the next free id under the item it is indented
    under, so with no numbers: 1, 2, 3, then 3.1, 3.2 under 3.
    A numbered sub-item whose parent is not above it ("1.1" with no item 1; "2.3.1" with no 2.3,
    or no 2 either) gets each missing ancestor made up just above it, as if its line stood there:
    an entry {"id", "title", "mark": " ", "line": None, "synthesized": True}, titled with the
    nearest heading of level 3 to 6 above it inside the section (its text trimmed, a closing run
    of "#" left out), else "Group <id>". Its status is derived from its children (replay), and
    it is not a line of the checklist. A checklist that has every parent gives what it gave
    before this rule: no entry has "synthesized".
    The leading numbers are ids only when reading them so gives no id twice: no number on two
    lines ("2.5.5 — …" twice), no line with the number a parent was made up as ("1.1" above "1"),
    no number an earlier unnumbered line took as its next free id ("A" = 1 above "1. B"), no
    sub-items numbered again from 1 under a numbered item. A checklist that breaks this is read in
    file order instead, the whole of it: every item gets the next free id under the item it is
    indented under, its whole text (the number included) is its title, and nothing is made up
    (_read_checklist names this reading FILE_ORDER; an import records it in plan.imported's `ids`).
    The heading is matched in any case; lines inside a fenced code block (``` or ~~~, closed by
    the same character) are neither items nor headings. Refused("bad checklist") for no
    section, an empty title or a carriage return inside a line."""
    return _read_checklist(text)[0]


class _Twice(Refused):
    """The numbered reading of a checklist gave an id twice: it is read in file order."""


def _read_checklist(text):
    """(parse_checklist's entries, the ids' reading): None when the leading numbers are ids,
    FILE_ORDER when the numbered reading gives an id twice and the checklist is read in file
    order (parse_checklist)."""
    lines = text.split("\n")
    start = _progress_start(lines)
    if start is None:
        raise Refused("bad checklist", "no '## Progress' section")
    try:
        return _checklist(lines, start, True), None
    except _Twice:
        return _checklist(lines, start, False), FILE_ORDER


def _checklist(lines, start, numbered):
    """The items of the Progress section that starts at line `start` (parse_checklist); with
    `numbered` False every item takes the next free id and keeps its whole text as its title.
    _Twice when an id comes twice (numbered only: the next free id is never taken)."""
    entries, stack, ids, made, heading = [], [], set(), {}, None
    for n, line, fenced in _fences(lines):
        if n <= start or fenced:
            continue
        if END_RE.match(line):
            break
        h = SUB_HEADING_RE.fullmatch(line)
        if h:
            heading = CLOSING_RE.sub("", h.group(1) or "").strip() or None
            continue
        m = ITEM_LINE_RE.fullmatch(line)
        if not m:
            continue
        indent = len(m.group(1).expandtabs(4))
        while stack and stack[-1][0] >= indent:
            stack.pop()
        body = m.group(3)
        num = NUMBER_RE.fullmatch(body) if numbered else None
        if num and (num.group(2) or "." in num.group(1)):
            item_id, title = num.group(1), num.group(3).strip()
            parts = item_id.split(".")
            for k in range(1, len(parts)):   # each missing ancestor, the outermost first
                anc = ".".join(parts[:k])
                if anc not in ids:
                    ids.add(anc)
                    made[anc] = item_id
                    entries.append({"id": anc, "title": heading or f"Group {anc}", "mark": " ",
                                    "line": None, "synthesized": True})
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
            raise _Twice("bad checklist", f"line {n + 1}: id {item_id} twice" + (
                f" (made up above as the parent of {made[item_id]})" if item_id in made else ""))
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
        if ctx.state.imported_source is not None:
            raise Refused("already imported", f"{task} imported {ctx.state.imported_source}")
        ctx.ensure_imported(session, role, checklist=checklist_path, later=True)
    return _write(repo, task, home, decide)[1]


def add(repo, task, parent, title, deps=(), session=None, role="user", home=None, key=None):
    """Add an item under `parent` (None or "": the top level) with the next free id there, and
    raise task.json's plan_version (bump_plan_version) inside the plan's lock, after every check
    and before the append: a refusal (a bad task.json, its lock not free) appends nothing, and a
    crash in between leaves at most a raised plan_version without its item. Refused when the
    parent is missing or final, a dep is missing, dropped or would close a cycle, or the title is
    empty, holds a line break or is too long. Returns the new id. With `key` (an idempotency
    key) that a record of the log already carries, it adds nothing, raises nothing and returns
    DUPLICATE."""
    parent = parent or None
    if parent is not None and not _id(parent):
        raise Refused("bad field", f"parent {parent!r}")
    if key is not None and not _key(key):
        raise Refused("bad field", f"key {key!r}")
    deps = list(deps or [])

    def decide(ctx):
        ctx.check_key(key)
        ctx.ensure_imported(session, role)
        ctx.put(make_record(task, "item.added", session, role, id=ctx.state.next_id(parent),
                            title=title, parent=parent, deps=deps or None, key=key))
        for rec in ctx.out:
            _line(rec)   # every refusal before the bump
        bump_plan_version(repo, task, home)
    out, _ = _write(repo, task, home, decide)
    return DUPLICATE if out is None else out[-1]["id"]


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
    and every refusal of emit. Returns the record appended; DUPLICATE, with nothing appended and
    nothing else checked, when `key` (in `fields`) is a key a record of the log carries."""
    if "id" in fields:
        raise Refused("bad field", "id: the item is the third argument")
    if status not in STATUS_EVENT:
        raise Refused("bad field", f"status {status!r}" + (": there is no return to pending"
                                                          if status == "pending" else ""))
    if fields.get("key") is not None and not _key(fields["key"]):
        raise Refused("bad field", f"key {fields['key']!r}")

    def decide(ctx):
        ctx.check_key(fields.get("key"))
        ctx.ensure_imported(session, role)
        item = ctx.state.items.get(item_id)
        if item is None:
            raise Refused("no such item", str(item_id))
        event, extra = STATUS_EVENT[status], dict(fields)
        if status == "working" and item["status"] in ("blocked", "decision"):
            event = "item.answered"
        elif event == "item.started" and extra.get("attempt") is None:
            extra["attempt"] = 1 + ctx.state.attempts.get(item_id, 0)
        for key in {"item.handed_out": ("chunk", "lane"), "item.ready": ("pr", "sha"),
                    "item.merged": ("pr",)}.get(event, ()):
            if extra.get(key) is None and item[key] is not None:
                extra[key] = item[key]
        ctx.put(make_record(task, event, session, role, id=item_id, **extra))
    out, _ = _write(repo, task, home, decide)
    return DUPLICATE if out is None else out[-1]


# ---------------------------------------------------------------- write: migration

CHUNK_PLAN = "plan.md"   # a chunk's plan: the source of its sub-items
CHUNK_DIR_RE = re.compile(r"K[0-9]+")
LANE_DIR_RE = re.compile(r"[1-9][0-9]*")
PR_REF_RE = re.compile(r"(?<![0-9A-Za-z_#&])#([1-9][0-9]*)(?![0-9A-Za-z_])")
# a commit's short or full hash: hex digits holding at least one digit and one letter (a number
# or a word of a-f alone is not taken for one)
SHA_REF_RE = re.compile(r"(?<![0-9A-Za-z_])((?=[0-9a-f]*[0-9])(?=[0-9a-f]*[a-f])[0-9a-f]{7,40})(?![0-9A-Za-z_])")
LEAD_NUMBER_RE = re.compile(r"([1-9][0-9]*(?:\.[1-9][0-9]*)*)[.):]?(?:[ \t]|$)")
DEPS_RE = re.compile(r"(?i)\bdeps:")
MERGED_SHA_RE = re.compile(r"\bMERGED\b(.*)")
REPORT_PR_RE = re.compile(r"PR:[ \t]*#([1-9][0-9]*)(?![0-9])")
REPORT_HEAD_RE = re.compile(r"(?<![A-Za-z])HEAD:[ \t]*([0-9a-f]{7,40})(?![0-9A-Za-z])")
# the worker's item status in lane-state.md -> the item's (MERGED and DROPPED are final)
LANE_ITEM_STATUS = {"WORKING": "working", "REVIEWED": "working", "PAUSED": "working",
                    "DECISION": "decision", "BLOCKED": "blocked", "MERGED": "merged",
                    "DROPPED": "dropped"}
MARK_STATUS = {" ": "pending", "~": "handed_out", ">": "ready", "x": "merged", "X": "merged"}


def _migrating(keys):
    """True when the log holds a migration's item or chunk records (their keys)."""
    return any(k.startswith(("migrate:item.", "migrate:chunk.")) for k in keys)


def _fields(text):
    """`key: value` lines, as lipok.py's read_fields reads a lane state."""
    out = {}
    for line in text.splitlines():
        if line.strip() and not line.lstrip().startswith("#"):
            k, sep, v = line.partition(":")
            if sep:
                out[k.strip()] = v.strip()
    return out


def _file_text(path, reason="bad checklist"):
    """The text of a file, or None when there is no file there; Refused(reason), naming it, for
    one that cannot be read or is not UTF-8."""
    if not pathlib.Path(path).is_file():
        return None
    try:
        return _read_text(path)
    except (OSError, UnicodeDecodeError) as e:
        p = pathlib.Path(path)
        raise Refused(reason, f"{p.parent.name}/{p.name}: {type(e).__name__}")


def _sha_of(title):
    """The one commit hash a merged line names; with several, the one after its last MERGED
    (the 1.1.0 Manager writes `MERGED <date> <merge sha>` after the PR's head)."""
    sha = _only(SHA_REF_RE, title)
    if sha is None:
        m = MERGED_SHA_RE.search(title)
        while m and MERGED_SHA_RE.search(m.group(1)):
            m = MERGED_SHA_RE.search(m.group(1))
        sha = _only(SHA_REF_RE, m.group(1)) if m else None
    return sha


def _only(regex, text):
    """The one value `regex` finds in `text` (its first group), or None for none or several."""
    found = {m.group(1) for m in regex.finditer(text)}
    return found.pop() if len(found) == 1 else None


def _num(v):
    """A positive integer written as digits, or None ("none", "", anything else)."""
    return int(v) if isinstance(v, str) and LANE_DIR_RE.fullmatch(v) else None


def _brief_ids(text, entries, numbered=True):
    """The ids of the checklist items (`entries`, parse_checklist's) a chunk's brief.md lists
    under its ITEMS: line ("- [~] 2 Title"): the item whose title is the line's text, else the
    one whose title starts with it and a space (a line the Manager annotated since: "Title =
    #21 OPEN"), else the one whose title starts with the line's leading number ("2 Title", which
    parse_checklist does not read as a number), else the item with that number as its id; a line
    naming none of them, or two, is passed over. A parent the parser made up is no line of the
    checklist: a brief never names one (its title may be a heading another line repeats). With
    `numbered` False (a checklist read in file order: its ids are places, its titles keep their
    numbers) only the first two matches are tried."""
    entries = [e for e in entries if not e.get("synthesized")]
    by_title, lead = {}, {}
    for e in entries:
        by_title.setdefault(e["title"], []).append(e["id"])
        m = LEAD_NUMBER_RE.match(e["title"])
        if m:
            lead.setdefault(m.group(1), []).append(e["id"])
    known = {e["id"] for e in entries}
    ids, on = [], False
    for line in text.splitlines():
        if line.startswith("ITEMS:"):
            on = True
            line = line[len("ITEMS:"):]
            if not line.strip():
                continue
        if on:
            m = ITEM_LINE_RE.fullmatch(line)
            if not m:
                if line.strip():
                    on = False
                continue
            body = m.group(3)
            num = LEAD_NUMBER_RE.match(body)
            num = num.group(1) if num else None
            starts = [e["id"] for e in entries if body and e["title"].startswith(body + " ")]
            ids_n = [num] if num in known and num not in lead else []
            tries = (by_title.get(body, []), starts) + ((lead.get(num, []), ids_n) if numbered else ())
            for found in tries:
                if len(found) == 1:
                    ids.append(found[0])
                    break
    return ids


# a chunk brief's fields (the worker brief of references/lane.md): one ends the ITEMS list
BRIEF_FIELD_RE = re.compile(r"(?:CHUNK|TITLE|AREA|CONTRACTS|LANE-STATE|MANAGER|PROFILE|RULES|"
                            r"ITEM PROFILE|ENV|PLAN|MEMORY|REPO|BASE|MAIN CHECKOUT|PREVIOUS PR|"
                            r"KNOWN|DONE WHEN|SCOPE):")
BULLET_RE = re.compile(r"[-*+][ \t]+")   # a plain bullet before an item's text
# folders whose entries are mount points (macOS, Linux): a plan under one that is not there is on
# a volume not mounted now, not gone
MOUNT_PARENTS = ("/Volumes", "/media", "/mnt", "/run/media")


def _volume_missing(path):
    """True when absolute `path` may sit on a volume that is not there now: its root is missing (an
    unplugged drive, a share offline), or the nearest folder above it that exists is one of
    MOUNT_PARENTS or a folder in one of them (/media/<user>), so the missing part starts at a mount
    point. Then a missing file is not known to be gone. A nearest folder that is itself a mount
    point (not the root) is a volume that is there: the plan is gone."""
    p = pathlib.Path(os.path.normpath(path))
    if not pathlib.Path(p.anchor).is_dir():
        return True
    up = p.parent
    while not up.is_dir() and up != up.parent:
        up = up.parent
    if up != pathlib.Path(up.anchor) and os.path.ismount(up):
        return False
    near = up.as_posix().rstrip("/")
    return any(near == m or up.parent.as_posix().rstrip("/") == m for m in MOUNT_PARENTS)


def _brief_lines(text):
    """[(mark, text)] of the lines under a chunk brief's ITEMS: (a task whose plan file is gone
    takes its items from them): "- [m] text" with its mark, and an unindented line with no box
    (" " its mark, a plain "- " before it left out), up to the next field of the brief
    (BRIEF_FIELD_RE: "AREA: …"); an indented line with no box (an item's continuation,
    "  findings: …"), a blank line, an empty text and "none" are passed over."""
    out, on = [], False
    for line in text.splitlines():
        if line.startswith("ITEMS:"):
            on, line = True, line[len("ITEMS:"):].lstrip()
        elif not on:
            continue
        elif BRIEF_FIELD_RE.match(line):
            break
        m = ITEM_LINE_RE.fullmatch(line)
        mark, body = (m.group(2), m.group(3)) if m else (
            " ", "" if line[:1] in " \t" else BULLET_RE.sub("", line.strip(), count=1))
        if body and body.lower() != "none" and body != "-":
            out.append((mark, body))
    return out


def _brief_entries(cdir, names):
    """The items of a task whose plan file is gone, from its chunks' brief.md (_brief_lines), as
    parse_checklist's entries: one per distinct text, in chunk and line order, file-order ids
    1, 2, 3 (no number read), the text as its title, the mark of the last chunk listing it; and
    {chunk: [the ids its brief lists]}."""
    marks, lists = {}, {}
    for k in names:
        lists[k] = _brief_lines(_file_text(cdir / k / "brief.md") or "")
        for mark, body in lists[k]:
            marks[body] = mark   # a dict keeps the first place; a later chunk's mark wins
    ids = {body: str(n) for n, body in enumerate(marks, 1)}
    entries = [{"id": ids[b], "title": b, "mark": mk, "line": None} for b, mk in marks.items()]
    return entries, {k: [ids[b] for _mk, b in lst] for k, lst in lists.items()}


def _report(text):
    """(PR, HEAD) of an executor report's header (the lines before its first ---)."""
    head = text.split("\n---", 1)[0]
    pr, sha = REPORT_PR_RE.search(head), REPORT_HEAD_RE.search(head)
    return int(pr.group(1)) if pr else None, sha.group(1) if sha else None


def _slug_line(slug, entries):
    """The index of the entry of chunk plan `entries` that is the item `slug`: the one line
    whose title names it as a word before any "deps:" (a line whose deps name the slug is
    another item), or, when several do, the one whose title starts with it; else None. A parent
    the parser made up (its title a heading) is never the one."""
    if not slug or slug == "none":
        return None
    word = re.compile(r"(?<![A-Za-z0-9_-])" + re.escape(slug) + r"(?![A-Za-z0-9_-])")
    hits = [n for n, e in enumerate(entries)
            if not e.get("synthesized") and word.search(DEPS_RE.split(e["title"], 1)[0])]
    if len(hits) > 1:
        hits = [n for n in hits if word.match(entries[n]["title"])]
    return hits[0] if len(hits) == 1 else None


def _migration(ctx, session, role, checklist=None):
    """The records a migration writes for the 1.1.0 files of ctx's task, in their order
    (docs/state/schema.md, "Migration"): task.created; per item, in id order, item.added and its
    one status event (or item.moved for a pending item a chunk names); per chunk,
    chunk.handed_out and chunk.done; per lane, lane.deployed and lane.paused; pr.merged for
    each booked PR no item carries; task.closed; plan.imported. Every record is migrated and
    keyed `migrate:<event>:<id | chunk | lane | pr | task>`, built from the files only."""
    tdir, task = ctx.tdir, ctx.task
    tj = tdir / "task.json"
    data = {}
    if tj.is_file():
        try:
            data = json.loads(_read_text(tj))
        except (OSError, ValueError) as e:
            raise Refused("bad task.json", f"{tj.as_posix()}: {type(e).__name__}")
        if not isinstance(data, dict):
            raise Refused("bad task.json", f"{tj.as_posix()} is not an object")
    cdir = tdir / "chunks"
    names = sorted((d.name for d in (cdir.iterdir() if cdir.is_dir() else ())
                    if d.is_dir() and CHUNK_DIR_RE.fullmatch(d.name)), key=lambda n: int(n[1:]))
    gone = None   # the base name of the plan task.json names, when that file is gone
    try:
        plan_file = checklist if checklist is not None else ctx.named_plan(None)
    except Refused as e:   # import_plan would be refused too (needs migration): name the way out
        if e.reason != "no plan":
            raise
        named = data.get("plan")
        base = re.split(r"[\\/]", named.rstrip("\\/"))[-1] if isinstance(named, str) else ""
        if not (base and pathlib.Path(named).is_absolute() and not pathlib.Path(named).exists()
                and not _volume_missing(named)):
            raise Refused("no plan", f"task.json names {named!r}, not an absolute path to a "
                                     f"file: pass the plan to migrate (migrate R T FILE)")
        plan_file, gone = None, base
    entries, source, ids_reading, listed = [], None, None, {}
    if plan_file is not None:
        text = _file_text(plan_file, "no plan")
        if text is None:
            raise Refused("no plan", f"{pathlib.Path(plan_file).as_posix()} is not a file")
        if _progress_start(text.split("\n")) is not None:
            (entries, ids_reading), source = _read_checklist(text), pathlib.Path(plan_file).name
            if not _source(source):
                raise Refused("bad field", f"source {source!r}")
    elif gone is not None:
        entries, listed = _brief_entries(cdir, names)
        if not entries:
            raise Refused("no plan", f"{gone}, the plan task.json names, is gone and no chunk's "
                                     f"brief.md lists an item: pass the plan to migrate "
                                     f"(migrate R T FILE)")
        source = f"briefs (plan file missing: {gone})"
        if not _source(source):
            raise Refused("bad field", f"source {source!r}")
    items = {e["id"]: {"title": e["title"], "source": source, "status": MARK_STATUS[e["mark"]],
                       "chunk": None, "lane": None, "owner": None, "pr": None, "sha": None,
                       "attempt": None, "synthesized": e.get("synthesized", False)} for e in entries}
    for it in items.values():
        if it["status"] in ("ready", "merged"):
            pr = _only(PR_REF_RE, it["title"])
            it["pr"], it["sha"] = int(pr) if pr else None, _sha_of(it["title"])

    ldir = tdir / "lanes"
    lanes = {d.name: _fields(_file_text(d / "state.md") or "")
             for d in sorted(ldir.iterdir() if ldir.is_dir() else (), key=lambda p: int(p.name)
                             if LANE_DIR_RE.fullmatch(p.name) else 0)
             if d.is_dir() and LANE_DIR_RE.fullmatch(d.name)}
    current = {f["chunk"]: n for n, f in lanes.items() if CHUNK_DIR_RE.fullmatch(f.get("chunk", ""))}
    booked = sorted({_num(b.strip()) for f in lanes.values() for b in f.get("booked", "").split(",")}
                    - {None})

    chunks = []
    for k in names:
        kd = cdir / k
        ls = _fields(_file_text(kd / "lane-state.md") or "")
        lane = ls.get("lane") if LANE_DIR_RE.fullmatch(ls.get("lane", "")) else current.get(k)
        lf = lanes.get(lane, {}) if lane else {}
        here = lf.get("chunk") == k   # the lane's current chunk
        worker = lf.get("worker") if here and lf.get("worker") not in (None, "", "none") else None
        done = (kd / "done.md").is_file() or (here and lf.get("chunk-status") == "DONE")
        chunks.append((k, lane, done))
        ids = list(dict.fromkeys(listed[k] if gone is not None
                                 else _brief_ids(_file_text(kd / "brief.md") or "", entries,
                                                 ids_reading is None)))
        for i in ids:   # a later chunk naming the item again wins
            items[i].update(chunk=k, lane=lane, owner=worker)
        if len(ids) != 1:   # sub-items need the one item they belong to
            continue
        _sub_items(items, ids[0], kd, k, lane, worker, lf if here else {}, ls, set(booked))
    if gone is not None:   # a brief's marks are its hand-out's: a done chunk finished its items
        done = {k for k, _lane, d in chunks if d}
        for e in entries:
            it = items[e["id"]]
            if it["chunk"] in done and it["status"] not in FINAL:
                pr = _only(PR_REF_RE, it["title"])
                it.update(status="merged", pr=int(pr) if pr else None, sha=_sha_of(it["title"]))
    for it in items.values():   # a ready item (or sub-item) whose PR is booked was merged since
        if it["status"] == "ready" and it["pr"] in booked:
            it.update(status="merged", sha=None)
    return _records(task, session, role, data, items, chunks, lanes, booked, source, ids_reading)


def _sub_items(items, parent, kd, chunk, lane, worker, lane_f, ls, booked):
    """Add the items of chunk `chunk`'s plan.md under `parent`, with the status its marks, its
    lane state and its reports show."""
    text = _file_text(kd / CHUNK_PLAN)
    if text is None or _progress_start(text.split("\n")) is None:
        return
    try:
        entries = parse_checklist(text)
    except Refused as e:
        raise Refused(e.reason, f"{kd.name}/{CHUNK_PLAN}: {e.detail}")
    prefix = parent + "."
    n0 = max([int(i[len(prefix):]) for i in items if i.startswith(prefix)
              and "." not in i[len(prefix):]], default=0)
    reports = {}
    rdir = kd / "reports"
    for rp in sorted(rdir.iterdir() if rdir.is_dir() else (), key=lambda p: p.name):
        if rp.is_file() and rp.suffix == ".md":
            n = _slug_line(rp.stem, entries)
            if n is not None:
                reports[n] = _report(_file_text(rp))
    cur = _slug_line(ls.get("slug"), entries)
    ready_pr = _num(lane_f.get("pr")) if lane_f.get("pr-status") == "READY" else None
    for n, e in enumerate(entries):
        head, _, rest = e["id"].partition(".")
        new_id = f"{parent}.{n0 + int(head)}" + (f".{rest}" if rest else "")
        pr_line, sha_line = _only(PR_REF_RE, e["title"]), _sha_of(e["title"])
        pr_line = int(pr_line) if pr_line else None
        rep_pr, rep_head = reports.get(n, (None, None))
        lane_status = LANE_ITEM_STATUS.get(ls.get("status")) if n == cur else None
        cur_pr = _num(ls.get("pr")) if n == cur else None
        it = {"title": e["title"], "source": CHUNK_PLAN, "chunk": chunk, "lane": lane,
              "owner": worker, "pr": None, "sha": None, "attempt": None, "synthesized": False}
        if e.get("synthesized"):   # made up: its status is its children's
            it.update(status="pending", synthesized=True)
        elif e["mark"] in "xX" or lane_status == "merged":
            pr = pr_line or (rep_pr if rep_pr in booked else None) or (cur_pr if cur_pr in booked else None)
            it.update(status="merged", pr=pr, sha=sha_line)
        elif lane_status == "dropped":
            it.update(status="dropped")
        elif e["mark"] == ">" or (ready_pr is not None and ready_pr in (pr_line, rep_pr, cur_pr)):
            pr = pr_line or rep_pr or cur_pr or ready_pr
            it.update(status="ready", pr=pr, sha=rep_head if rep_pr == pr and rep_head else sha_line)
        elif lane_status in ("decision", "blocked", "working"):
            it.update(status=lane_status, pr=cur_pr or rep_pr)
            if lane_status == "working":
                it["attempt"] = _num(ls.get("attempt"))
        else:
            it.update(status=MARK_STATUS[e["mark"]])
        items[new_id] = it


def _records(task, session, role, data, items, chunks, lanes, booked, source, ids_reading=None):
    def rec(event, key, **fields):
        return make_record(task, event, session, role, migrated=True, key=f"migrate:{event}:{key}",
                           **fields)
    out = []
    title = data.get("title")
    if _title(title):
        out.append(rec("task.created", task, title=title))
    for i in sorted(items, key=id_key):
        it = items[i]
        out.append(rec("item.added", i, id=i, title=it["title"], source=it["source"]))
        if it["synthesized"]:   # made up by the parser: no event of its own, replay derives it
            continue
        where = {k: it[k] for k in ("chunk", "lane", "owner")}
        if it["status"] == "pending":
            if it["chunk"] is not None or it["lane"] is not None:
                out.append(rec("item.moved", i, id=i, chunk=it["chunk"], lane=it["lane"]))
            continue
        event = STATUS_EVENT[it["status"]]
        if it["status"] in FINAL:
            where["owner"] = None
        out.append(rec(event, i, id=i, pr=it["pr"], sha=it["sha"], attempt=it["attempt"], **where))
    for k, lane, done in chunks:
        out.append(rec("chunk.handed_out", k, chunk=k, lane=lane))
        if done:
            out.append(rec("chunk.done", k, chunk=k, lane=lane))
    for n, f in lanes.items():
        if f.get("worker") not in (None, "", "none"):
            out.append(rec("lane.deployed", n, lane=n))
        if f.get("paused") == "yes":
            out.append(rec("lane.paused", n, lane=n))
    carried = {it["pr"] for it in items.values() if it["status"] == "merged"}
    for pr in booked:
        if pr not in carried:
            out.append(rec("pr.merged", pr, pr=pr))
    if data.get("status") == "closed":
        out.append(rec("task.closed", task))
    out.append(rec("plan.imported", task, items=len(items), source=source if items else None,
                   synthesized=sorted((i for i in items if items[i]["synthesized"]), key=id_key)
                   or None, ids=ids_reading))
    return out


def migrate(repo, task, session=None, role="user", home=None, checklist=None):
    """Build the log of a task that ran before its log existed (Lipok 1.1.0) from its files, and
    plan.json from the log, under the plan's lock (docs/state/schema.md, "Migration"): the
    plan's checklist and its marks, chunks/<K>/ (brief.md's ITEMS, plan.md and its marks,
    lane-state.md, reports/*.md, done.md), lanes/<N>/state.md (chunk, chunk-status, pr,
    pr-status, booked, worker, paused) and task.json (title, plan, status). Every record is
    migrated and keyed, so a migration run again, or racing another, writes each record once,
    and one that died is finished by the next run. A migration that finished (its plan.imported
    is in the log) is not run again: nothing is appended. Refused("already imported") for a
    task whose log has a plan of its own (an import, items or chunks not written by a
    migration); history events (a session's) do not count. Reads nothing it then changes: the
    1.1.0 files stay as they are. `checklist`: the plan to read instead of the one task.json
    names (a task whose task.json names it by a relative path, or one that moved). A plan
    task.json names by an absolute path that is gone: the items come from the chunks' briefs
    (_brief_entries; source "briefs (plan file missing: <base name>)"), an item of a done chunk
    merged; Refused("no plan") when no brief lists one. Returns (plan, the number of records
    appended)."""
    def decide(ctx):
        st = ctx.state
        if f"migrate:plan.imported:{task}" in st.keys:
            return   # migrated: nothing to do
        if st.plan["imported_at"] is not None or (
                (st.items or st.plan["chunks"]) and not _migrating(st.keys)):
            raise Refused("already imported", f"{task} has a plan of its own in its log")
        recs = _migration(ctx, session, role, checklist)
        for rec in recs:   # a died migration's items are the files' items still
            item = st.items.get(rec.get("id"))
            if rec["event"] == "item.added" and rec["key"] in st.keys and (
                    item is None or item["title"] != rec["title"]
                    or rec["source"] not in {u["source"] for u in st.unfinished if u["id"] == rec["id"]}):
                raise Refused("source changed", f"{rec['id']} {rec['title']!r} is not the item the "
                                                f"migration that died added")
        for rec in recs:
            ctx.put(rec, imported=True, skip_duplicate=True)
    out, plan = _write(repo, task, home, decide)
    return plan, len(out or ())


# ---------------------------------------------------------------- CLI

def _out(text):
    sys.stdout.buffer.write(text.encode("ascii", "backslashreplace"))
    sys.stdout.buffer.flush()


USAGE = ("USAGE lipok_state.py replay EVENTS [--task T] | events EVENTS | plan PLAN | sessions"
         " | import R T FILE | add R T PARENT TITLE [DEPS] [key=K] | set R T ID STATUS [k=v ...]"
         " | emit R T EVENT [k=v ...] | rebuild R T | migrate R T [FILE]")
_INT_FIELDS = ("pr", "attempt", "items", "seq")


def _pairs(args):
    """k=v arguments as fields: pr, attempt, items and seq as integers when they are digits, deps a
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
    elif cmd == "add" and len(rest) in (2, 3, 4) and (len(rest) < 4 or rest[3].startswith("key=")):
        key = rest.pop()[4:] if len(rest) > 2 and rest[-1].startswith("key=") else None
        deps = [d for d in rest[2].split(",") if d] if len(rest) == 3 else []
        new = add(repo, task, None if rest[0] == '-' else rest[0], rest[1], deps, key=key)
        print(f"DUPLICATE key={key}" if new == DUPLICATE else f"ADDED {new}")
    elif cmd in ("set", "emit") and len(rest) >= (2 if cmd == "set" else 1):
        head = 2 if cmd == "set" else 1
        fields = _pairs(rest[head:])
        if fields is None or (cmd == "set" and "id" in fields):
            print(USAGE)
            return 2
        session, role = fields.pop("session", None), fields.pop("role", "user")
        if cmd == "set":
            rec = set_status(repo, task, rest[0], rest[1], session=session, role=role, **fields)
            print(f"DUPLICATE key={fields['key']}" if rec == DUPLICATE
                  else f"SET {rest[0]} {rest[1]} ({rec['event']})")
        else:
            rec = emit(repo, task, rest[0], session=session, role=role, **fields)
            print(f"DUPLICATE key={fields['key']}" if rec == DUPLICATE
                  else f"EMITTED {rec['event']}")
    elif cmd == "rebuild" and not rest:
        print(f"REBUILT events={rebuild(repo, task)['events']}")
    elif cmd == "migrate" and len(rest) <= 1:
        plan, n = migrate(repo, task, checklist=rest[0] if rest else None)
        print(f"MIGRATED items={len(plan['items'])} appended={n}")
    else:
        print(USAGE)
        return 2
    return 0


def main(argv):
    task = None
    if argv and argv[0] in ("import", "add", "set", "emit", "rebuild", "migrate"):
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
            if cmd == "replay":
                if task is None:   # the log's own folder names its task, as task_dir lays it out
                    task = pathlib.Path(path).resolve().parent.name
                    if not TASK_RE.fullmatch(task):
                        print("USAGE replay: the log's folder is not t<n>; name the task with --task T")
                        return 2
                _out(dump_plan(replay_log(path, task)))   # with its position: plan.json's bytes
                return 0
            records, stats = read_events(path)
        except OSError as e:
            _out(f"ERROR cannot read {path}: {e}\n")
            return 1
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
