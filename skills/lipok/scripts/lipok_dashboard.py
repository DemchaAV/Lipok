"""lipok_dashboard.py - Lipok's dashboard page. Run with
`python -I lipok_dashboard.py --html --out FILE [--repo OWNER/NAME] [--task t<n>]`, or
`python -I lipok_dashboard.py --serve [--idle-min N] [--port-file FILE] [--repo OWNER/NAME]
[--task t<n>]`, or as `lipok_hub.py dashboard ...` (lipok.py hub dashboard ...) with the same
arguments.

It reads <LIPOK_HOME> (the environment variable, else ~/.lipok) and writes one static HTML page
(--html), or serves it (--serve, below); it starts no process and never changes or creates a
file under <LIPOK_HOME>.
  projects  projects/<owner>-<repo>/, each with its tasks
  tasks     projects/<owner>-<repo>/tasks/t<n>/: task.json (title, status, created, read with
            .get; without a title, the title of the log's first task.created), and its state files read through lipok_state.py beside this file (loaded by
            path): the plan is plan.json when load_plan reads it and its "events" count equals
            the records read_events gives for events.jsonl; otherwise the log is replayed in
            memory (replay), and plan.json is never written. A task with neither file (one from
            before the state engine) shows only its lanes and chunks
  needs     first on the page, "Needs you": plan items in decision or blocked; a chunk whose
            lane-state.md, or the report of its current key, says DECISION or BLOCKED; a lane
            whose chunk-status says so; a CI failure (the CI line of a current key's report with
            failures, or the last gate run of an item or of the task failed); a stalled lane
            (lipok.py stall-check's rule from the files: not paused, idle or waiting on a READY
            PR, and no progress-line, else last-line, for the window, or its item past the
            attempts plus its planned ones; the window and the attempts are the project's
            project.json progress_window_h and max_attempts, else lipok.py's defaults STALL_H
            and MAX_ATTEMPTS); a lost session. A closed task adds nothing; with nothing,
            "nothing needs you"
  plan      the items as a tree of <details> (an item with open sub-items opens by itself), each
            with its sub-items' progress (merged of the live ones below it), PR, sha, last gate
            run and pr.verified, and its own events (item.*, pr.*, gate.* naming it, newest
            first, at most ITEM_EVENTS); the count per status; active items (handed out, working,
            ready, blocked, decision) and merged ones with their PR and sha
  roles     the Manager (task.json manager), each lane's worker and the executors (the chunk
            reports, then active items started with no report): state, current action, time
            since it, PR and checks (a report's CI, GATE and TESTS lines; gate.* and pr.verified)
  attempts  executor attempts: the report header of each chunks/<K>/reports/<slug>.md (STATUS,
            KEY <ck>/<slug>#<attempt>, PR, BRANCH, HEAD, TURN) first, then the item.started events
  lanes     lanes/<N>/state.md (key: value lines); chunks/<K>/plan.md with its marks counted
            ([ ] not started, [~] handed out, [>] ready, [x] merged) and chunks/<K>/lane-state.md
  history   the log's events, newest first, at most HISTORY_ROWS, and the count of the rest; per
            session of the task (a session file whose project and task are this task's, or a
            session id the log names) its own events, at most SESSION_ROWS
  sessions  sessions/<id>.json through lipok_state.list_sessions; a session is ended, stale (its
            last_seen more than lipok_hub.SESSION_STALE_MIN minutes old, or not a time) or
            active (session_state), and is shown in four groups: active, paused (not ended, and
            its lane's state.md says paused: yes), lost (stale) and ended (folded). Projects with
            an active session come first. Each row links to its task's section, where that
            session is highlighted (the :target of its anchor) above its own history
  machine   from lipok_hub.py beside this file (loaded by path unless the hub hands itself
            over): the running jobs, reservations and queue of ledger_view (owner liveness is
            not judged: no process is started), and the newest machine sample in
            hub/samples/ (physical memory, commit against its limit, CPU). Without the hub's
            files, or without lipok_hub.py, the panel says "no hub data"
A log's torn, glued, invalid and other-schema lines are counted on the page and never stop it;
a file that cannot be read is named in the page's notes. Of a report only its header's STATUS,
KEY, TURN, PR, BRANCH/HEAD, CI, GATE and TESTS are shown, of a lane state the fields named above:
never a report body, a brief, a note, a session's folder or a transcript. Every value taken from
a file is HTML-escaped, and what looks like a secret in it (a private key, a GitHub, sk-, Slack
or AWS key, a Bearer value, a token=/password: assignment, a long random run) is shown as
[redacted]; the served page's token is never in its body. An anchor (an id) built from such a
value is R<12 hex of an HMAC-SHA256 under a key drawn at random when the module loads
(ANCHOR_KEY): stable within one process, never on the page, so no anchor can be checked against
a guessed value. The page is self-contained (inline CSS; with --html no script, font or network
request: its Content-Security-Policy forbids them; the served page adds one script, below) and
readable in light and dark.

render(home, now, repo=None, task=None, hub=None, live=False) returns the page as a string
(build, then page); live is the served page.

Options: one of --html and --serve. --html and --out FILE go together; --repo OWNER/NAME limits
the page to one project (its folder name, matched exactly, case included); --task t<n> to that
task (in every project, or in --repo's).

--serve: an HTTP server on 127.0.0.1 only, on a port the system picks, read-only, until Ctrl-C or
--idle-min N minutes (default 30) with no request open (an open page keeps its event stream open).
It prints `DASHBOARD SERVE http://127.0.0.1:<port>/?t=<token>` once it listens, and writes the
same line's URL to --port-file FILE when given (atomically, as --out). The token is random
(secrets.token_urlsafe) and is the session's secret: every request needs it as t=<token> (else
403), and nothing logs a request. The Host header must be 127.0.0.1:<port> or localhost:<port>
(else 400: a DNS-rebinding guard); only GET and HEAD are answered (else 405). `/` is the page,
built fresh on each request, with one inline script (allowed by its hash in the
Content-Security-Policy, the only script it allows) that opens `/events` and reloads the page on
`changed`. `/events` is a server-sent event stream: while one is open, one watcher (Watcher)
compares the sizes and modification times of the files the page reads about every POLL_SEC - every
poll for the tasks with recent changes or an open session, once a minute for the rest - and each
stream sends `changed` when they differ, and a keep-alive comment every KEEPALIVE_SEC. The page is
rebuilt from a cache (Cache) that reads a file again only when it changed, and of a task log only
the bytes appended since the last read. The page reloads on file changes, and once when an alert of the "Needs
you" panel comes due with no file changing (a session turning lost, a lane turning stalled: the
page's build gives that time, "wake"); other ages on it ("seen ... ago") move on the next reload. Responses carry
Cache-Control: no-store and Referrer-Policy: no-referrer. The port file is created owner-only
(0600 on POSIX) and removed on stop. Agents never talk to the server, and tasks run the same with
it running, stopped or killed. --idle-sec N (for tests) is the idle limit in seconds instead of
--idle-min.

Exit codes (Lipok's): 0 done, 1 the page could not be written (--serve: cannot listen, or the port
file cannot be written), 2 usage, 4 refused (--out or --port-file is a folder, or inside
<LIPOK_HOME>). The page is written to a temporary file beside FILE and moved over it, so FILE is
never left half written. Last line: `DASHBOARD <FILE> tasks=<n> sessions=<m>` (the tasks and the
session files on the page); --serve's `DASHBOARD STOPPED interrupt` (Ctrl-C) or
`DASHBOARD STOPPED idle`.
"""
import base64
import hashlib
import hmac
import html
import http.server
import importlib.util
import json
import os
import pathlib
import re
import secrets
import select
import socket
import socketserver
import stat
import sys
import threading
import time
import urllib.parse
from datetime import datetime, timezone

HISTORY_ROWS = 200      # events of a task's history shown, newest first
SESSION_ROWS = 50       # events shown per session under its task
ITEM_ROWS = 1000        # plan items shown in the tree
ATTEMPT_ROWS = 100      # executor attempts shown per task
ROWS = 200              # rows of any other list (lanes, chunks, reports, notes)
STALE_MIN = 360         # lipok_hub.SESSION_STALE_MIN, used when lipok_hub.py cannot be loaded
HEAD_BYTES = 16384      # bytes read from the head of a report or a lane state
SAMPLE_TAIL = 1 << 20   # bytes read from the end of the newest samples file
TASK_RE = re.compile(r"t[1-9][0-9]*")
REPO_RE = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
SAMPLES_NAME = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}\.jsonl")
MARK_RE = re.compile(r"^[ \t]*[-*][ \t]+\[([ ~>xX])\]", re.M)
KV_RE = re.compile(r"^([A-Za-z][A-Za-z0-9_-]*):[ \t]*(.*?)[ \t]*$")
ACTIVE = ("handed_out", "working", "ready", "blocked", "decision")
MARKS = (" ", "~", ">", "x")
LANE_KEYS = ("chunk", "chunk-status", "pr", "pr-status", "worker", "paused", "last-line")
LANE_MORE = ("progress-line", "wait-since", "loop-ack")   # read for the views, not shown as columns
ITEM_EVENTS = 20        # events shown per plan item, newest first
STALL_H = 3             # lipok.py stall-check's default window (hours without a progress line)
MAX_ATTEMPTS = 3        # lipok.py stall-check's default attempts before an item counts as a loop
DEFAULT_RULE = (STALL_H, MAX_ATTEMPTS, "lipok.py's defaults")
ANCHOR_KEY = secrets.token_bytes(32)   # the key of a redacted anchor's HMAC: never on the page
LANE_IDLE = ("none", "DONE", "DROPPED", "PLAN", "DECISION", "BLOCKED", "PAUSED")   # not stalled
WAITS = ("DECISION", "BLOCKED")
# A CI line with failures: "2 failed", "1 failing", "fail 1", "failed: 3", "FAIL=1", "CI-FAIL", or
# one that starts with the word itself ("fail - jobs with 0 steps"); never "0 failed", "fail 0",
# "FAIL=0", "PASS=12 FAIL=0", "pass 12 fail 0", or a range's end ("attempts 1-2 failed").
CI_FAIL_RE = re.compile(r"(?<![-.])\b[1-9][0-9]*[ \t]+(?:failed|failing|failures?|fail)\b(?![ \t]*[=:]?[ \t]*[0-9])"
                        r"|\b(?:failed|failing|failures?|fail)\b[ \t]*[=:]?[ \t]*[1-9]"
                        r"|\bCI-FAIL\b|^[ \t]*(?:failed|failing|failure|fail)\b(?![ \t]*[=:]?[ \t]*[0-9])",
                        re.I)
NEEDS = ("DECISION", "BLOCKED", "CI failure", "stall", "lost session")
DIGITS = re.compile(r"[0-9]+")   # ASCII digits only: str.isdigit() takes "²", which int() refuses


class Usage(Exception):
    pass


# --- reading ---------------------------------------------------------------------------------

def lipok_home():
    """<LIPOK_HOME>, resolved as lipok.py resolves it."""
    return pathlib.Path(os.environ.get("LIPOK_HOME", pathlib.Path.home() / ".lipok"))


def load_module(name):
    """(module, None) or (None, why): <name>.py from this file's folder, loaded by path (`python
    -I` leaves the folder off sys.path) and registered in sys.modules, as lipok_hub loads
    lipok_state; one already loaded is reused. No bytecode is written beside it."""
    if name in sys.modules:
        return sys.modules[name], None
    path = pathlib.Path(__file__).resolve().parent / f"{name}.py"
    keep = sys.dont_write_bytecode
    try:
        sys.dont_write_bytecode = True
        spec = importlib.util.spec_from_file_location(name, path)
        mod = importlib.util.module_from_spec(spec)
        sys.modules[name] = mod
        spec.loader.exec_module(mod)
        return mod, None
    except (Exception, SystemExit) as e:   # missing, or any failure of its module code
        sys.modules.pop(name, None)
        return None, f"cannot load {path}: {type(e).__name__}: {e}"
    finally:
        sys.dont_write_bytecode = keep


def read_head(path, limit=HEAD_BYTES):
    """The first `limit` bytes of a text file as str (UTF-8, a BOM dropped, bad bytes replaced),
    or None when it cannot be read."""
    try:
        with open(path, "rb") as f:
            data = f.read(limit)
    except OSError:
        return None
    return data.decode("utf-8", "replace").lstrip("﻿")


def key_values(text, header=False):
    """{key: value} of `key: value` lines, the first of each key; with header, only the lines
    before the first `---` line (a report's header)."""
    out = {}
    for line in (text or "").splitlines():
        if header and line.strip() == "---":
            break
        m = KV_RE.match(line)
        if m and m[1] not in out:
            out[m[1]] = m[2]
    return out


def read_json(path):
    """(dict, None), or (None, why) for a file that is missing, unreadable, not JSON or not an
    object."""
    try:
        text = pathlib.Path(path).read_bytes().decode("utf-8-sig")
    except FileNotFoundError:
        return None, "missing"
    except (OSError, UnicodeDecodeError) as e:
        return None, f"unreadable: {type(e).__name__}"
    try:
        v = json.loads(text)
    except (ValueError, RecursionError):
        return None, "not JSON"
    return (v, None) if isinstance(v, dict) else (None, "not an object")


def listdir(folder, notes):
    """Names in `folder`, sorted; [] when it is missing; a note when it cannot be listed."""
    try:
        return sorted(p.name for p in pathlib.Path(folder).iterdir())
    except FileNotFoundError:
        return []
    except OSError as e:   # NotADirectoryError included
        notes.append(f"{folder}: cannot be listed ({type(e).__name__})")
        return []


def natural(name):
    """Sort key: K2 before K10, 2 before 10."""
    return [(0, int(p), "") if p.isdigit() else (1, 0, p) for p in re.split(r"([0-9]+)", name)]


def text(v):
    """A short value from a file as text, or None (objects and lists are not text)."""
    if v is None or isinstance(v, (dict, list)):
        return None
    return str(v)


def parse_ts(st, v):
    """Seconds since the epoch of a YYYY-MM-DDTHH:MM:SSZ string (lipok_state.parse_ts; the same
    format read here when it cannot be loaded), or None."""
    if st is not None:
        return st.parse_ts(v)
    if not isinstance(v, str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z", v):
        return None
    try:
        return datetime.strptime(v, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc).timestamp()
    except (TypeError, ValueError):
        return None


def ago(seconds):
    if seconds is None:
        return "?"
    s = max(0, int(seconds))
    if s < 60:
        return f"{s}s"
    if s < 3600:
        return f"{s // 60}m"
    if s < 86400:
        return f"{s // 3600}h{s % 3600 // 60:02d}m"
    return f"{s // 86400}d{s % 86400 // 3600:02d}h"


# What looks like a secret: a private key block, the token formats of GitHub, OpenAI/Anthropic
# style `sk-` keys, Slack, AWS access key ids, an Authorization value, a `token=`/`password:`
# assignment, and any run of 32 or more [A-Za-z0-9_+=-] holding an upper case letter, a lower
# case letter and a digit (a random token: the served page's own one included). Hex (a sha, a
# session id) has no upper case letter and is kept; a long mixed-case name with digits (a branch
# such as feat/Fix-Py311-...) is redacted too: a false alarm is the safe side.
SECRET_RE = re.compile(
    r"-----BEGIN[A-Z0-9 ]*PRIVATE KEY-----(?:.*?-----END[A-Z0-9 ]*PRIVATE KEY-----)?"
    r"|\b(?:gh[pousr]_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{16,})"
    r"|\bsk-[A-Za-z0-9_-]{16,}"
    r"|\bxox[abeprs]-[A-Za-z0-9-]{8,}"
    r"|\b(?:AKIA|ASIA)[0-9A-Z]{12,}"
    r"|\b(?:[Bb]earer|[Bb]asic)[ \t]+[A-Za-z0-9._~+/=-]{8,}"
    r"|(?i:(?<![A-Za-z0-9])[A-Za-z0-9_]*(?:token|secret|password|passwd|api[_-]?key|access[_-]?key)[ \t]*[=:][ \t]*[^\s,;&\"'<>]{6,})"
    r"|(?P<run>[A-Za-z0-9_+=-]{32,})", re.S)
REDACTED = "[redacted]"


def redact(s):
    """`s` with every run SECRET_RE finds replaced by REDACTED (the last alternative only when it
    mixes upper case, lower case and digits)."""
    def one(m):
        v = m["run"]
        if v is not None and not (re.search(r"[A-Z]", v) and re.search(r"[a-z]", v) and re.search(r"[0-9]", v)):
            return v
        return REDACTED
    return SECRET_RE.sub(one, s)


def anchor(*parts):
    """An id attribute built from file names and ids, joined by '-': each character outside
    [A-Za-z0-9_] ('-' included) written as .xx. (its code point in hex), so the parts of two
    different anchors never run together into one. A part that holds what looks like a secret
    (redact) is written as R<12 hex of its HMAC-SHA256 under ANCHOR_KEY> instead: the same part
    gives the same anchor within one process, and neither the value nor a plain hash of it (which
    a guessed value could be checked against) reaches the page. When the joined anchor still
    holds what looks like a secret (a run formed across its parts: '-' joins them), all after
    its first part is written that way, as one."""
    def keyed(v):
        return "R" + hmac.new(ANCHOR_KEY, v.encode("utf-8", "replace"), hashlib.sha256).hexdigest()[:12]

    def one(p):
        p = str(p)
        if redact(p) != p:
            return keyed(p)
        return re.sub(r"[^A-Za-z0-9_]", lambda m: f".{ord(m[0]):x}.", p)
    out = [one(p) for p in parts]
    whole = "-".join(out)
    if redact(whole) != whole:
        return f"{out[0]}-{keyed(whole)}" if redact(out[0]) == out[0] else keyed(whole)
    return whole


# --- the model -------------------------------------------------------------------------------

def sessions_model(st, home, now, stale_min, notes):
    if st is None:
        return [], []
    try:
        records, skipped = st.list_sessions(home)
    except Exception as e:   # unreadable folder, or a reader that fails: the page goes on
        notes.append(f"sessions cannot be read: {type(e).__name__}: {e}")
        return [], []
    rows = []
    for r in records:
        seen = parse_ts(st, r.get("last_seen"))
        rows.append({"id": text(r.get("id")), "role": text(r.get("role")),
                     "project": text(r.get("project")), "task": text(r.get("task")),
                     "lane": text(r.get("lane")), "last_seen": text(r.get("last_seen")),
                     "ended": text(r.get("ended")),
                     "state": st.session_state(r, now, stale_min * 60),
                     "age": None if seen is None else now - seen})
    return rows, [{"file": n, "why": w} for n, w in skipped]


def report_rows(d, notes):
    """The executor attempts the chunk reports record: one row per chunks/<K>/reports/*.md."""
    rows = []
    for k in sorted(listdir(d / "chunks", notes), key=natural):
        rdir = d / "chunks" / k / "reports"
        if not rdir.is_dir():
            continue
        for name in listdir(rdir, notes):
            if not name.endswith(".md"):
                continue
            head = read_head(rdir / name)
            if head is None:
                notes.append(f"{k}/reports/{name}: cannot be read")
                continue
            kv = key_values(head, header=True)
            branch = (kv.get("BRANCH") or "").partition(" ")[0]
            m = re.search(r"\bHEAD:[ \t]*(\S+)", kv.get("BRANCH") or "")
            key = kv.get("KEY")
            a = re.search(r"#([0-9]+)$", key or "")
            pr = re.match(r"#?([0-9]+)\b", kv.get("PR") or "")
            rows.append({"source": "report", "chunk": k, "item": name[:-3],
                         "attempt": int(a[1]) if a else None, "status": kv.get("STATUS"),
                         "pr": int(pr[1]) if pr else None, "branch": branch or None,
                         "head": m[1] if m else None, "when": kv.get("TURN"), "key": key,
                         "session": None, "ci": kv.get("CI"), "gate": kv.get("GATE"),
                         "tests": kv.get("TESTS")})
    return rows


def lanes_model(d, notes):
    lanes = []
    for n in sorted(listdir(d / "lanes", notes), key=natural):
        kv = key_values(read_head(d / "lanes" / n / "state.md"))
        if kv or (d / "lanes" / n).is_dir():
            lanes.append({"lane": n, **{k: kv.get(k) for k in LANE_KEYS + LANE_MORE}})
    chunks = []
    for k in sorted(listdir(d / "chunks", notes), key=natural):
        if not (d / "chunks" / k).is_dir():
            continue
        plan = read_head(d / "chunks" / k / "plan.md", 1 << 20)
        counts = {m: 0 for m in MARKS}
        for m in MARK_RE.findall(plan or ""):
            counts[m.lower()] += 1
        ls = key_values(read_head(d / "chunks" / k / "lane-state.md"))
        chunks.append({"chunk": k, "plan": plan is not None, "marks": counts,
                       "status": ls.get("status"), "key": ls.get("key"),
                       "attempt": ls.get("attempt"), "pr": ls.get("pr"), "turn": ls.get("turn"),
                       "planned": ls.get("planned-attempts")})
    return lanes, chunks


def plan_model(st, d, tid, notes):
    """(plan or None, source, log stats or None, records)."""
    ep, pp = d / "events.jsonl", d / "plan.json"
    records, stats, log_error = [], None, None
    try:
        records, stats = st.read_events(ep)
    except OSError as e:
        log_error = f"events.jsonl cannot be read: {type(e).__name__}"
        notes.append(f"{tid}: {log_error}")
    plan, why = st.load_plan(pp)
    if plan is not None and stats is not None and plan["events"] == stats["records"]:
        return plan, "plan.json", stats, records
    if stats is None:
        if plan is not None:
            return plan, f"plan.json ({log_error}: not checked against the log)", stats, records
        return None, f"no plan: plan.json {why}, {log_error}", stats, records
    reason = (f"plan.json {why}" if plan is None else
              f"plan.json is stale: it has {plan['events']} events, the log {stats['records']}")
    try:
        return st.replay(records, tid), f"replayed from events.jsonl in memory ({reason})", stats, records
    except Exception as e:   # a reader that fails: the page goes on
        notes.append(f"{tid}: replay failed: {type(e).__name__}: {e}")
        return None, f"no plan: replay failed ({reason})", stats, records


def stall_rule(home, folder, notes, cache=None):
    """(window hours, attempts, where from) of lipok.py stall-check for the project in `folder`:
    its project.json progress_window_h and max_attempts (float and int, as stall-check takes
    them) where present, else lipok.py's defaults (DEFAULT_RULE). Unlike stall-check, which
    stops with a usage error on a value it cannot read and takes zero or a negative as given, a
    page goes on: a profile that cannot be read, or a value that is not a positive number, gives
    the defaults and a note. With `cache` (the server's Cache) the file is read again only when
    it changed."""
    path = home / "projects" / folder / "project.json"
    prof, why = cache.memo("profile", path, read_json) if cache is not None else read_json(path)
    if prof is None:
        if why != "missing":
            notes.append(f"{folder}/project.json: {why}: the stall rule uses lipok.py's defaults")
        return DEFAULT_RULE
    if "progress_window_h" not in prof and "max_attempts" not in prof:
        return DEFAULT_RULE
    try:
        w = prof.get("progress_window_h", STALL_H)
        m = prof.get("max_attempts", MAX_ATTEMPTS)
        if isinstance(w, bool) or isinstance(m, bool):
            raise ValueError
        w, m = float(w), int(m)
        if not (0 < w < 1e6) or m < 1:
            raise ValueError
    except (TypeError, ValueError, OverflowError):
        notes.append(f"{folder}/project.json: progress_window_h or max_attempts is not a positive"
                     " number: the stall rule uses lipok.py's defaults")
        return DEFAULT_RULE
    return (int(w) if w == int(w) else w, m, "project.json")


def task_model(st, home, folder, tid, sessions, notes, every=(), now=0, rule=DEFAULT_RULE):
    d = home / "projects" / folder / "tasks" / tid
    info, why = read_json(d / "task.json")
    if info is None and why != "missing":
        notes.append(f"{folder}/{tid}/task.json: {why}")
    info = info or {}
    t = {"folder": folder, "id": tid, "anchor": anchor("task", folder, tid),
         "title": text(info.get("title")), "status": text(info.get("status")),
         "created": text(info.get("created")), "repo": text(info.get("repo")),
         "manager": text(info.get("manager")),
         "has_state": (d / "events.jsonl").exists() or (d / "plan.json").exists(),
         "plan": None, "source": None, "stats": None, "history": [], "history_total": 0,
         "attempts": [], "attempts_total": 0, "started": {}, "sessions": [], "rule": rule}
    records = []
    if t["has_state"] and st is not None:
        t["plan"], t["source"], t["stats"], records = plan_model(st, d, tid, notes)
    elif t["has_state"]:
        t["source"] = "no plan: lipok_state.py cannot be loaded"
    t["lanes"], t["chunks"] = lanes_model(d, notes)
    # one pass over the log: history, per-session and per-item history, item.started attempts,
    # the last gate run and pr.verified of each item (and of the task, for those without an id)
    per, started, by_item, gates, verified = {}, [], {}, {}, {}
    for i, r in enumerate(records):
        sid = r.get("session")
        if isinstance(sid, str) and sid:
            per.setdefault(sid, []).append(i)
        ev, iid = r.get("event"), r.get("id")
        if ev == "item.started" and isinstance(iid, str):
            started.append(i)
        if not isinstance(ev, str) or r.get("task") != tid:   # replay reads only this task's
            continue
        if isinstance(iid, str) and ev.startswith(("item.", "pr.", "gate.")):
            by_item.setdefault(iid, []).append(i)
        if ev in ("gate.passed", "gate.failed"):
            gates[iid if isinstance(iid, str) else None] = i
        elif ev == "pr.verified":
            verified[iid if isinstance(iid, str) else None] = i
    if not t["title"]:   # a task.json without a title: the log's task.created names it
        for r in records:
            if r.get("event") == "task.created" and isinstance(r.get("title"), str) and r["title"]:
                t["title"] = r["title"]
                break
    t["history_total"] = len(records)
    t["history"] = [event_row(r) for r in records[:-HISTORY_ROWS - 1:-1]]
    for i in started:
        r = records[i]
        a = r.get("attempt")
        c = t["started"].setdefault(r["id"], {"count": 0, "last": None})
        c["count"] += 1
        if type(a) is int and a > 0:
            c["last"] = max(c["last"] or 0, a)
    attempts = report_rows(d, notes) + [
        {"source": "event", "chunk": text(records[i].get("chunk")), "item": records[i]["id"],
         "attempt": records[i].get("attempt") if type(records[i].get("attempt")) is int else None,
         "status": "started" + (" (migrated)" if records[i].get("migrated") is True else ""),
         "pr": None, "branch": None, "head": None, "when": text(records[i].get("ts")),
         "key": None, "session": text(records[i].get("session"))}
        for i in reversed(started)]
    t["attempts_total"], t["attempts"] = len(attempts), attempts[:ATTEMPT_ROWS]
    # the task's sessions: its session files, then ids only the log names
    mine = [s for s in sessions if s["task"] == tid
            and (s["project"] or "").replace("/", "-") == folder]
    known = {s["id"] for s in mine}
    files = {s["id"]: s for s in every}
    rows = [dict(s, file=True) for s in mine]
    for sid in sorted(per):   # ids only the log names: a file elsewhere, or none at all
        if sid in known:
            continue
        f = files.get(sid)
        if f is None:
            rows.append({"id": sid, "role": None, "state": "no session file", "lane": None,
                         "last_seen": None, "age": None, "file": False})
        else:
            rows.append(dict(f, file=True, state=f"{f['state']}, its file names "
                             f"{f['project'] or '-'} {f['task'] or '-'}"))
    total, rows = len(rows), rows[:ROWS]   # file-backed first, then the ids only the log names
    for s in rows:
        idx = per.get(s["id"], [])
        s["anchor"] = anchor("s", folder, tid, s["id"])
        s["events_total"] = len(idx)
        s["events"] = [event_row(records[i]) for i in idx[:-SESSION_ROWS - 1:-1]]
    t["sessions_total"], t["sessions"] = total, rows
    t["item_events"] = {iid: (len(idx), [event_row(records[i]) for i in idx[:-ITEM_EVENTS - 1:-1]])
                        for iid, idx in by_item.items()}
    t["checks"] = {k: checks_text(records, gates.get(k), verified.get(k)) for k in set(gates) | set(verified)}
    t["gate_failed"] = sorted((k, records[i]) for k, i in gates.items() if k is not None
                              and records[i].get("event") == "gate.failed")
    if gates.get(None) is not None and records[gates[None]].get("event") == "gate.failed":
        t["gate_failed"].insert(0, (None, records[gates[None]]))
    paused = {ln["lane"] for ln in t["lanes"] if ln.get("paused") == "yes"}
    for s in rows:
        s["view"] = view_of(s["state"], s.get("lane") in paused and s.get("task") == tid)
        s["last"] = event_row(records[per[s["id"]][-1]]) if per.get(s["id"]) else None
    t["roles"] = roles_model(st, t, rows, now)
    t["needs"] = needs_model(st, t, now)
    return t


def checks_text(records, gate, verified):
    """The last gate run and pr.verified of an item (or of the task), as one short text."""
    out = []
    if gate is not None:
        r = records[gate]
        out.append(f"gate {r['event'][5:]}" + (f" {text(r.get('verdict'))}" if text(r.get("verdict")) else "")
                   + f" ({text(r.get('ts'))})")
    if verified is not None:
        r = records[verified]
        out.append(f"PR #{text(r.get('pr'))} verified {text(r.get('verdict')) or ''}".rstrip()
                   + f" ({text(r.get('ts'))})")
    return "; ".join(out)


def view_of(state, paused):
    """A session's state on the page: ended; paused (its lane's state.md says paused: yes); lost
    (stale: lipok_state.session_state past the threshold); active. Any other state (a log id
    without a file) as it is."""
    if state == "ended":
        return "ended"
    if paused and state in ("active", "stale"):
        return "paused"
    return {"stale": "lost"}.get(state, state)


def since(st, now, *stamps):
    """(the first stamp that is a time, its age in seconds) or (the first stamp given, None)."""
    for v in stamps:
        ts = parse_ts(st, v)
        if ts is not None:
            return v, now - ts
    return next((v for v in stamps if v not in (None, "", "none")), None), None


def stall(st, lane, chunk, now, rule=DEFAULT_RULE):
    """Why a lane counts as stalled, or None: lipok.py stall-check's rule with the window (hours)
    and attempts of `rule` (stall_rule: the project's, else lipok.py's defaults), from the files
    at `now`. Not a lane that is paused, idle (chunk-status none, DONE, DROPPED, PLAN, DECISION,
    BLOCKED, PAUSED) or waiting on the merge of a READY PR; a loop when its item's attempt in the
    chunk's lane-state.md is past the attempts plus its planned attempts less one (past
    loop-ack's attempt plus the attempts when that names the item); else quiet when its
    progress-line (else last-line) is more than the window old. Where stall-check differs: with
    neither line it looks at the lane-state file's modification time, which the page does not
    (no stall then); and a progress-line that is not a time is reported here as such, not
    passed over for last-line; a stamp is read as the state engine writes it (parse_ts:
    YYYY-MM-DDTHH:MM:SSZ), where stall-check takes any ISO time."""
    window_h, max_attempts = rule[0], rule[1]
    status = lane.get("chunk-status")
    status = "none" if status is None else status
    if lane.get("paused") == "yes" or status in LANE_IDLE or lane.get("pr-status") == "READY":
        return None
    if chunk is not None and DIGITS.fullmatch(chunk.get("attempt") or ""):
        key, a = chunk.get("key") or "none", int(chunk["attempt"])
        planned = int(chunk["planned"]) if DIGITS.fullmatch(chunk.get("planned") or "") and int(chunk["planned"]) > 0 else 1
        ack, la = 0, lane.get("loop-ack") or "none"
        if la != "none" and key != "none" and la.rsplit("#", 1)[0] == key.rsplit("#", 1)[0]:
            tail = la.rsplit("#", 1)[-1]
            ack = int(tail) if DIGITS.fullmatch(tail) else 0
        limit = ack + max_attempts if ack else max_attempts + planned - 1
        if a > limit:
            return f"a loop: {key} is at attempt {a}, past {limit}"
    last = lane.get("progress-line")
    if last in (None, "", "none"):
        last = lane.get("last-line")
    if last in (None, "", "none"):
        return None
    ts = parse_ts(st, last)
    if ts is None:
        return f"no progress: its stamp {last} is not a time"
    if now - ts > window_h * 3600:
        return f"no progress line for {ago(now - ts)} (since {last}, chunk-status {status})"
    return None


def roles_model(st, t, sessions, now):
    """The task's Manager (task.json manager), its workers (each lane's state.md) and executors
    (the chunk reports, then items started with no report): who, state, current action, since
    when, PR and checks."""
    by_id = {s["id"]: s for s in sessions}
    rows = []
    def session_bits(sid):
        s = by_id.get(sid)
        return (s["view"] if s else "no session file"), s
    if t["manager"]:
        view, s = session_bits(t["manager"])
        last = s and s.get("last")
        at, age = since(st, now, last and last["ts"], s and s.get("last_seen"))
        rows.append({"role": "manager", "who": t["manager"], "state": view,
                     "action": f"{last['event']} {last['what']}".strip() if last else "no event in the log",
                     "at": at, "age": age, "pr": None, "checks": t["checks"].get(None)})
    chunks = {c["chunk"]: c for c in t["chunks"]}
    reports = {a["key"]: a for a in t["attempts"] if a["source"] == "report" and a["key"]}
    for ln in t["lanes"]:
        w = ln.get("worker")
        view, s = session_bits(w) if w not in (None, "", "none") else ("no worker", None)
        c = chunks.get(ln.get("chunk") or "")
        action = f"chunk {ln.get('chunk') or 'none'} {ln.get('chunk-status') or 'none'}"
        if c and c["key"] not in (None, "", "none"):
            action += f"; item {c['key']} {c['status'] or '?'}"
        at, age = since(st, now, ln.get("progress-line"), ln.get("last-line"))
        r = reports.get(c["key"]) if c else None
        pr = ln.get("pr") if ln.get("pr") not in (None, "", "none") else None
        rows.append({"role": f"worker, lane {ln['lane']}", "who": w or "-", "state": view,
                     "action": action, "at": at, "age": age,
                     "pr": f"#{pr} {ln.get('pr-status') or ''}".strip() if pr else None,
                     "checks": report_checks(r) if r else None})
    with_report = set()
    for a in t["attempts"]:
        if a["source"] != "report":
            continue
        with_report.add((a["chunk"], a["item"]))
        at, age = since(st, now, a["when"])
        rows.append({"role": "executor", "who": a["key"] or f"{a['chunk']}/{a['item']}",
                     "state": a["status"] or "?", "action": f"report {a['status'] or '?'}",
                     "at": at, "age": age, "pr": f"#{a['pr']}" if a["pr"] else None,
                     "checks": report_checks(a)})
    items = {text(i.get("id")): i for i in (t["plan"] or {}).get("items", []) if isinstance(i, dict)}
    seen = set()
    for a in t["attempts"]:   # newest first: the last started attempt of each active item
        i = items.get(a["item"])
        if a["source"] != "event" or a["item"] in seen or i is None or text(i.get("status")) not in ACTIVE:
            continue
        seen.add(a["item"])
        at, age = since(st, now, a["when"])
        rows.append({"role": "executor", "who": f"item {a['item']}" + (f" attempt {a['attempt']}" if a["attempt"] else ""),
                     "state": text(i.get("status")), "action": a["status"], "at": at, "age": age,
                     "pr": f"#{i['pr']}" if type(i.get("pr")) is int else None,
                     "checks": t["checks"].get(a["item"])})
    return rows


def report_checks(a):
    return "; ".join(f"{k} {a[k]}" for k in ("ci", "gate", "tests") if a.get(k)) or None


def needs_model(st, t, now):
    """What needs the user in this task (none when task.json says closed): plan items in decision
    or blocked; a chunk whose lane-state.md, or the report of its current key, says DECISION or
    BLOCKED (a chunk a lane holds, its chunk-status not none, DONE or DROPPED); a lane whose
    chunk-status says so (its chunk not counted already); a CI failure (a
    current key's report CI with failures, or an item's or the task's last gate run failed); a
    stalled lane (stall)."""
    if t["status"] == "closed":
        return []
    out = []
    def add(kind, what, at, age=None):
        if age is None and at is not None:
            age = since(st, now, at)[1]
        out.append({"kind": kind, "what": what, "at": at, "age": age})
    items = [i for i in (t["plan"] or {}).get("items", []) if isinstance(i, dict)]
    for i in items:
        s = text(i.get("status"))
        if s in ("decision", "blocked"):
            ev = [e for e in t["item_events"].get(text(i.get("id")), (0, []))[1] if e["event"] == "item." + s]
            add(s.upper(), f"item {text(i.get('id'))} {text(i.get('title')) or ''}".strip(),
                ev[0]["ts"] if ev else None)
    reports = {a["key"]: a for a in t["attempts"] if a["source"] == "report" and a["key"]}
    held = {ln.get("chunk") for ln in t["lanes"] if ln.get("chunk-status") not in (None, "", "none", "DONE", "DROPPED")}
    waiting = set()
    for c in t["chunks"]:
        if c["chunk"] not in held:   # a finished or dropped chunk keeps its last state: not counted
            continue
        r = reports.get(c["key"]) if c["key"] not in (None, "", "none") else None
        for status, src, at in ((c["status"], "lane-state.md", c["turn"]),
                                (r and r["status"], "report", r and r["when"])):
            if status in WAITS:
                add(status, f"chunk {c['chunk']}, {c['key']} ({src})", at)
                waiting.add(c["chunk"])
                break
        if r and r["ci"] and CI_FAIL_RE.search(r["ci"]):
            add("CI failure", f"chunk {c['chunk']}, {c['key']}: CI {r['ci']}", r["when"])
    chunks = {c["chunk"]: c for c in t["chunks"]}
    for ln in t["lanes"]:
        if ln.get("chunk-status") in WAITS and ln.get("chunk") not in waiting:
            add(ln["chunk-status"], f"lane {ln['lane']}, chunk {ln.get('chunk') or '-'}",
                ln.get("wait-since") if ln.get("wait-since") not in (None, "none") else ln.get("last-line"))
        why = stall(st, ln, chunks.get(ln.get("chunk") or ""), now, t["rule"])
        if why:
            at, age = since(st, now, ln.get("progress-line"), ln.get("last-line"))
            add("stall", f"lane {ln['lane']}, chunk {ln.get('chunk') or '-'}: {why}", at, age)
    status = {text(i.get("id")): text(i.get("status")) for i in items}
    for k, r in t["gate_failed"]:
        if status.get(k) in ("merged", "dropped"):
            continue
        add("CI failure", (f"item {k}: " if k else "") + f"gate failed {text(r.get('verdict')) or ''}".rstrip(),
            text(r.get("ts")))
    return out


def event_row(r):
    what = []
    for k in ("id", "chunk", "lane", "attempt", "pr", "sha", "verdict", "sid", "title", "owner",
              "source", "items"):
        v = r.get(k)
        if v is not None and not isinstance(v, (dict, list)):
            what.append(f"{k} {v}")
    if r.get("migrated") is True:
        what.append("migrated")
    return {"ts": text(r.get("ts")), "event": text(r.get("event")),
            "session": text(r.get("session")), "role": text(r.get("role")),
            "what": ", ".join(what)}


def latest_sample(folder, notes):
    """The newest schema-1 sample record (a record without schema counts as 1, as the hub's
    report reads them) from the last lines of the newest samples files, or None."""
    names = [n for n in listdir(folder, notes) if SAMPLES_NAME.fullmatch(n)]
    for name in reversed(names[-2:]):
        try:
            with open(folder / name, "rb") as f:
                f.seek(0, os.SEEK_END)
                size = f.tell()
                f.seek(max(0, size - SAMPLE_TAIL))
                data = f.read()
        except OSError as e:
            notes.append(f"hub/samples/{name}: cannot be read ({type(e).__name__})")
            continue
        for line in reversed(data.split(b"\n")):
            try:
                rec = json.loads(line.decode("utf-8"))
            except (ValueError, RecursionError):   # UnicodeDecodeError is a ValueError
                continue
            s = rec.get("schema", 1) if isinstance(rec, dict) else None
            if type(s) is int and s == 1:
                return rec
    return None


def machine_model(home, now, hub, hub_why, notes):
    if hub is None:
        return {"empty": True, "why": f"lipok_hub.py: {hub_why}"}
    hubdir = home / "hub"
    if not hubdir.is_dir():
        return {"empty": True, "why": f"no hub folder ({hubdir})"}
    view = {"running": [], "reservations": [], "queue": []}
    try:
        view = hub.ledger_view(home, now)
    except Exception as e:   # a reader that fails: the panel degrades, the page goes on
        notes.append(f"hub ledger cannot be read: {type(e).__name__}: {e}")
    sample = latest_sample(hubdir / "samples", notes)
    if not (view["running"] or view["reservations"] or view["queue"]) and sample is None:
        return {"empty": True, "why": "no ledger entry, queue entry or sample"}
    return {"empty": False, "view": view, "sample": sample}


def build(home, now, repo=None, task=None, hub=None, cache=None):
    """The page's record: {t, home, filters, notes, sessions, skipped, stale_min, machine,
    projects [{folder, tasks}]}. Reads only; with `cache` (the server's Cache) the task logs,
    plans, replays and session files come from it."""
    home = pathlib.Path(home)
    notes = []
    st, st_why = load_module("lipok_state")
    if st is None:
        notes.append(f"the state files cannot be read: {st_why}")
    elif cache is not None:
        st = cache
    hub_why = None
    if hub is None:
        hub, hub_why = load_module("lipok_hub")
    stale_min = getattr(hub, "SESSION_STALE_MIN", STALE_MIN)
    if type(stale_min) is not int or stale_min < 1:
        stale_min = STALE_MIN
    sessions, skipped = sessions_model(st, home, now, stale_min, notes)
    every = list(sessions)
    if repo is not None:
        sessions = [s for s in sessions if s["project"] == repo]
    if task is not None:
        sessions = [s for s in sessions if s["task"] == task]
    projects = []
    want = repo.replace("/", "-") if repo is not None else None
    for folder in listdir(home / "projects", notes):
        if want is not None and folder != want:
            continue
        tdir = home / "projects" / folder / "tasks"
        tids = sorted((n for n in listdir(tdir, notes) if TASK_RE.fullmatch(n)
                       and (task is None or n == task) and (tdir / n).is_dir()),
                      key=lambda n: int(n[1:]))
        if tids or want is not None:
            rule = stall_rule(home, folder, notes, cache) if tids else DEFAULT_RULE
            projects.append({"folder": folder, "anchor": anchor("p", folder), "rule": rule,
                             "tasks": [task_model(st, home, folder, n, sessions, notes, every, now, rule)
                                       for n in tids]})
    places = {(p["folder"], t["id"]): t for p in projects for t in p["tasks"]}
    needs = []
    for s in sessions:
        t = places.get(((s["project"] or "").replace("/", "-"), s["task"]))
        s["href"] = anchor("s", t["folder"], t["id"], s["id"]) if t else None
        paused = t is not None and any(ln["lane"] == s["lane"] and ln.get("paused") == "yes"
                                       for ln in t["lanes"])
        s["view"] = view_of(s["state"], paused)
        if s["view"] == "lost" and not (t is not None and t["status"] == "closed"):
            needs.append({"kind": "lost session", "href": s["href"], "where": f"{t['folder'] if t else (s['project'] or '-')} {s['task'] or '-'}",
                          "what": f"{s['role'] or 'session'} {s['id']}" + (f", lane {s['lane']}" if s["lane"] else "")
                          + f": no sign of life for more than {stale_min} minutes",
                          "at": s["last_seen"], "age": s["age"]})
    for p in projects:
        for t in p["tasks"]:
            needs += [dict(n, href=t["anchor"], where=f"{p['folder']} {t['id']}") for n in t["needs"]]
    needs.sort(key=lambda n: (NEEDS.index(n["kind"]), -(n["age"] or 0)))
    # when an alert appears with no file changing: a session turning lost, a lane turning stalled
    turns = [now + stale_min * 60 - s["age"] for s in sessions if s["view"] == "active" and s["age"] is not None]
    for p in projects:
        for t in p["tasks"]:
            for ln in t["lanes"]:
                if t["status"] == "closed" or stall(st, ln, None, now + 10 ** 9, t["rule"]) is None:
                    continue   # a lane that can never stall by time (paused, idle, READY)
                at = since(st, now, ln.get("progress-line"), ln.get("last-line"))[1]
                if at is not None:
                    turns.append(now + t["rule"][0] * 3600 - at)
    active = {(s["project"] or "").replace("/", "-") for s in sessions if s["view"] == "active"}
    projects.sort(key=lambda p: (p["folder"] not in active, p["folder"]))
    return {"t": datetime.fromtimestamp(now, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "now": now, "home": str(home), "repo": repo, "task": task, "notes": notes,
            "sessions": sessions, "skipped": skipped, "stale_min": stale_min, "needs": needs,
            "wake": min((x for x in turns if x > now), default=None),
            "machine": machine_model(home, now, hub, hub_why, notes), "projects": projects}


# --- the page --------------------------------------------------------------------------------

def esc(v):
    """HTML-escaped text with what looks like a secret redacted (redact); a lone surrogate (a
    non-UTF-8 name on POSIX) becomes "?". Every value the page shows passes here."""
    s = "" if v is None else str(v)
    return html.escape(redact(s.encode("utf-8", "replace").decode("utf-8")), quote=True)


def table(headers, rows):
    """A table; a cell given as (value, css class) gets that class; ("<a>", text, href) a link."""
    def cell(c):
        if isinstance(c, tuple) and len(c) == 3:
            return f'<td><a href="#{esc(c[2])}">{esc(c[1])}</a></td>' if c[2] else f"<td>{esc(c[1])}</td>"
        if isinstance(c, tuple):
            return f'<td class="{esc(c[1])}">{esc(c[0])}</td>' if c[1] else f"<td>{esc(c[0])}</td>"
        return f"<td>{esc(c)}</td>"
    head = "".join(f"<th>{esc(h)}</th>" for h in headers)
    body = "".join("<tr>" + "".join(cell(c) for c in r) + "</tr>" for r in rows)
    return (f'<div class="scroll"><table><thead><tr>{head}</tr></thead>'
            f"<tbody>{body}</tbody></table></div>")


def nodata(why):
    return f'<p class="nodata">{esc(why)}</p>'


def more(shown, total, what):
    if total <= shown:
        return ""
    return (f'<p class="muted">{esc(shown)} of {esc(total)} {esc(what)} shown,'
            f" {esc(total - shown)} more not shown</p>")


STATUS_CSS = {"merged": "ok", "ready": "ok", "working": "c1", "handed_out": "c1",
              "blocked": "bad", "decision": "warn", "dropped": "muted", "active": "ok",
              "stale": "warn", "ended": "muted", "lost": "bad", "paused": "warn"}


def gb(v):
    return "-" if not isinstance(v, (int, float)) or isinstance(v, bool) else f"{v / 1024 ** 3:.2f}"


def sec(rec, key):
    v = rec.get(key) if isinstance(rec, dict) else None
    return v if isinstance(v, dict) and v.get("available") is not False else {}


def machine_html(m):
    out = ['<h2 id="machine">Machine</h2>']
    if m["empty"]:
        return out + [nodata(f"no hub data: {m['why']}")]
    v, s = m["view"], m["sample"]
    if s is None:
        out.append(nodata("no machine sample (hub sample)"))
    else:
        mem, com, cpu = sec(s, "memory"), sec(s, "commit"), sec(s, "cpu")
        cpu_pct = text(cpu.get("percent"))
        lim, tot = com.get("limit"), com.get("total")
        pct = (f"{tot / lim:.0%}" if isinstance(tot, (int, float)) and isinstance(lim, (int, float))
               and lim > 0 else "-")
        out.append('<div class="stats">'
                   f"<span>sample <b>{esc(text(s.get('t')))}</b></span>"
                   f"<span>RAM available <b>{esc(gb(mem.get('physical_available')))}</b> of"
                   f" {esc(gb(mem.get('physical_total')))} GB</span>"
                   f"<span>commit <b>{esc(gb(tot))}</b> of {esc(gb(lim))} GB ({esc(pct)})</span>"
                   f"<span>CPU <b>{esc(cpu_pct + '%' if cpu_pct is not None else '-')}</b></span></div>")
    out.append("<h3>Running jobs and reservations</h3>")
    rows = []
    for e in v["running"]:
        if e.get("unreadable"):
            rows.append((text(e.get("job")), "", "", "", ("unreadable", "bad"), ""))
            continue
        rows.append((text(e.get("job")), text(e.get("repo")), text(e.get("job_name")),
                     text(e.get("class")), "admitted" if e.get("admitted") else "record-only",
                     text(e.get("started"))))
    for e in v["reservations"]:
        rows.append((text(e.get("job")), text(e.get("repo")), text(e.get("holder")),
                     text(e.get("class")), ("reservation, stale", "warn") if e.get("stale")
                     else "reservation", text(e.get("started"))))
    out.append(table(["job", "repo", "job / holder", "class", "kind", "started"], rows[:ROWS])
               + more(min(len(rows), ROWS), len(rows), "entries") if rows
               else nodata("no running job and no reservation"))
    out.append("<h3>Queue</h3>")
    q = v["queue"]
    out.append(table(["#", "job", "repo", "job", "class", "priority", "waited", "reason"],
                     [(i, text(e.get("job")), text(e.get("repo")), text(e.get("job_name")),
                       text(e.get("class")), text(e.get("priority")) or "none",
                       ago(e.get("waited_s")), text(e.get("reason")))
                      for i, e in enumerate(q[:ROWS], 1)]) + more(min(len(q), ROWS), len(q), "waiters")
               if q else nodata("nobody waits"))
    return out


SESSION_GROUPS = (("active", "Active"), ("paused", "Paused (its lane's state says paused: yes)"),
                  ("lost", "Lost (stale past the threshold)"), ("ended", "Ended"))


def sessions_html(rec):
    out = ['<h2 id="sessions">Sessions</h2>',
           f'<p class="muted">stale after {esc(rec["stale_min"])} minutes without a sign of life;'
           " a link opens the session in its task</p>"]
    ss = rec["sessions"]
    if not ss:
        out.append(nodata("no session"))
    for view, title in SESSION_GROUPS:
        group = [s for s in ss if s["view"] == view]
        if not group:
            continue
        rows = table(["state", "session", "role", "project", "task", "lane", "last seen"],
                     [((s["state"], STATUS_CSS.get(s["state"], "")), ("<a>", s["id"], s["href"]),
                       s["role"], s["project"], s["task"] or "-", s["lane"] or "-",
                       f"{ago(s['age'])} ago ({s['last_seen']})" if s["age"] is not None
                       else f"? ({s['last_seen']})")
                      for s in group[:ROWS]]) + more(min(len(group), ROWS), len(group), "sessions")
        head = f'{esc(title)} <b>{esc(len(group))}</b>'
        out.append(f'<details class="group" open=""><summary>{head}</summary>{rows}</details>'
                   if view != "ended" else f'<details class="group"><summary>{head}</summary>{rows}</details>')
    if rec["skipped"]:
        out.append('<ul class="notes">' + "".join(
            f"<li>skipped {esc(s['file'])}: {esc(s['why'])}</li>" for s in rec["skipped"][:ROWS])
            + "</ul>")
    return out


def needs_html(rec):
    out = ['<h2 id="needs">Needs you</h2>',
           '<details class="tech"><summary>what counts</summary>'
           f'<p class="muted">DECISION and BLOCKED (plan items, lane and chunk states, current'
           f" reports), CI failure (a current report's CI with failures, a failed last gate run),"
           f" stall (lipok.py stall-check's rule: no progress line for the window, or an item past the"
           f" attempts; each project's progress_window_h and max_attempts from its project.json, else"
           f" {esc(STALL_H)} h and {esc(MAX_ATTEMPTS)}), lost session (stale past"
           f" {esc(rec['stale_min'])} minutes); closed tasks left out</p></details>"]
    n = rec["needs"]
    if not n:
        return out + ['<p class="ok">nothing needs you</p>']
    out.append(table(["what", "where", "detail", "since"],
                     [((x["kind"], "bad" if x["kind"] in ("BLOCKED", "CI failure", "lost session") else "warn"),
                       ("<a>", x["where"], x["href"]), x["what"],
                       f"{ago(x['age'])} ago ({x['at']})" if x["age"] is not None else (x["at"] or "-"))
                      for x in n[:ROWS]]) + more(min(len(n), ROWS), len(n), "entries"))
    return out


def roles_html(t):
    if not t["roles"]:
        return [nodata("no Manager in task.json, no lane and no executor report")]
    return [table(["role", "who", "state", "current action", "since", "PR", "checks"],
                  [(r["role"], r["who"], (r["state"], STATUS_CSS.get(r["state"], "")), r["action"],
                    f"{ago(r['age'])} ago" if r["age"] is not None else (r["at"] or "-"),
                    r["pr"] or "-", r["checks"] or "-") for r in t["roles"][:ROWS]])
            + more(min(len(t["roles"]), ROWS), len(t["roles"]), "rows")]


OPEN = ' open=""'


def tree_html(t, items):
    """The plan as nested <details>: an item's summary holds its id, title, status, its
    sub-items' progress (merged of the live ones below it, at any depth), chunk, lane, owner, PR,
    sha and last checks; its body its deps and its own events (ITEM_EVENTS, newest first), then
    its sub-items. An item opens by itself when it has sub-items and one of them is not merged or
    dropped. Built without recursion (ids may nest deep); an item whose parent is not in the plan
    is shown at the top."""
    ids = {text(i.get("id")) for i in items}
    kids, top = {}, []
    for i in items:
        par = text(i.get("parent"))
        (kids.setdefault(par, []) if par in ids and par != text(i.get("id")) else top).append(i)
    below = {}   # id -> (merged, live) over every item below it
    def count(i):
        stack, done = [(i, False)], {}
        while stack:
            x, back = stack.pop()
            k = text(x.get("id"))
            if k in done:
                continue
            if not back:
                stack.append((x, True))
                stack += [(c, False) for c in kids.get(k, []) if text(c.get("id")) not in done]
                continue
            m = n = 0
            for c in kids.get(k, []):
                cm, cn = done.get(text(c.get("id")), (0, 0))
                st_ = text(c.get("status"))
                m += cm + (st_ == "merged")
                n += cn + (st_ != "dropped")
            done[k] = (m, n)
        return done
    for i in top:
        below.update(count(i))
    out, stack = ['<div class="tree">'], [(i, 0) for i in reversed(top)]
    while stack:
        i, close = stack.pop()
        if close:
            out.append("</details>")
            continue
        k, st_ = text(i.get("id")) or "?", text(i.get("status"))
        m, n = below.get(k, (0, 0))
        sub = kids.get(k, [])
        pr = f"#{i['pr']}" if type(i.get("pr")) is int else None
        bits = [x for x in (text(i.get("chunk")) and f"chunk {text(i.get('chunk'))}",
                            text(i.get("lane")) and f"lane {text(i.get('lane'))}",
                            text(i.get("owner")) and f"owner {text(i.get('owner'))}",
                            pr and f"PR {pr}", text(i.get("sha")) and f"sha {text(i.get('sha'))}",
                            t["checks"].get(k)) if x]
        opened = bool(sub) and any(text(c.get("status")) not in ("merged", "dropped") for c in sub)
        out.append(f'<details class="item"{OPEN if opened else ""}><summary><b>{esc(k)}</b> {esc(text(i.get("title")))}'
                   f' <span class="{esc(STATUS_CSS.get(st_, ""))}">{esc(st_)}</span>'
                   + (f' <span class="muted">sub-items merged {esc(m)} of {esc(n)}</span>' if sub else "")
                   + (f' <span class="muted">{esc(", ".join(bits))}</span>' if bits else "") + "</summary>")
        deps = [x for x in (i.get("deps") if isinstance(i.get("deps"), list) else []) if isinstance(x, str)]
        if deps:
            out.append(f'<p class="muted">deps {esc(", ".join(deps))}</p>')
        total, evs = t["item_events"].get(k, (0, []))
        if evs:
            out.append(table(["when", "event", "session", "what"],
                             [(e["ts"], e["event"], e["session"] or "-", e["what"]) for e in evs])
                       + more(len(evs), total, "events"))
        stack.append((i, 1))
        stack += [(c, 0) for c in reversed(sub)]
    return out + ["</div>"]


def task_html(t):
    title = t["title"] or "(no title)"
    out = [f'<section class="task" id="{esc(t["anchor"])}"><h3>{esc(t["id"])} — {esc(title)}</h3>',
           f'<p class="muted">status {esc(t["status"] or "-")}, created {esc(t["created"] or "-")}'
           + (f', repo {esc(t["repo"])}' if t["repo"] else "") + "</p>"]
    p, s = t["plan"], t["stats"]
    # the technical lines, folded at the end of the section: where the plan came from, the log's
    # counts, the events applied, the stall rule
    tech = [f'<p class="muted">stall rule {esc(t["rule"][0])} h, {esc(t["rule"][1])} attempts'
            f' ({esc(t["rule"][2])})</p>']
    if not t["has_state"]:
        out.append(nodata("no plan.json and no events.jsonl: a task from before the state engine;"
                          " its lanes and chunks are below"))
    else:
        tech.append(f'<p class="muted">plan: {esc(t["source"])}</p>')
        if s is not None:
            tech.append('<p class="muted">log: ' + ", ".join(
                f"{k} {esc(s.get(k))}" for k in ("lines", "records", "torn", "glued", "invalid",
                                                 "other_schema", "blank")) + "</p>")
    if p is not None:
        items = [i for i in p.get("items", []) if isinstance(i, dict)]
        counts = {}
        for i in items:
            counts[text(i.get("status")) or "?"] = counts.get(text(i.get("status")) or "?", 0) + 1
        live = len(items) - counts.get("dropped", 0)
        out.append('<div class="stats">'
                   f'<span>merged <b>{esc(counts.get("merged", 0))}</b> of {esc(live)}'
                   f' (dropped {esc(counts.get("dropped", 0))})</span>'
                   + "".join(f'<span class="{esc(STATUS_CSS.get(k, ""))}">{esc(k)} <b>{esc(n)}</b></span>'
                             for k, n in sorted(counts.items())) + "</div>")
        if isinstance(p.get("applied"), int):
            tech.append(f'<p class="muted">events {esc(p.get("events"))}: applied {esc(p.get("applied"))},'
                        f' ignored {esc(p.get("ignored"))}, unknown {esc(p.get("unknown"))}</p>')
        out.append("<h4>Plan</h4>")
        if items:
            out += tree_html(t, items[:ITEM_ROWS])
            out.append(more(min(len(items), ITEM_ROWS), len(items), "items"))
        else:
            out.append(nodata("no items"))
    out.append("<h4>Roles</h4>")
    out += roles_html(t)
    if p is not None:
        active = [i for i in items if text(i.get("status")) in ACTIVE]
        out.append("<h4>Active items</h4>")
        if active:
            def tries(i):
                c = t["started"].get(text(i.get("id")))
                return "-" if c is None else f"{c['count']} started" + (
                    f", last attempt {c['last']}" if c["last"] else "")
            out.append(table(["id", "title", "status", "chunk", "lane", "owner", "item.started", "PR"],
                             [(text(i.get("id")), text(i.get("title")),
                               (text(i.get("status")), STATUS_CSS.get(text(i.get("status")), "")),
                               text(i.get("chunk")) or "-", text(i.get("lane")) or "-",
                               text(i.get("owner")) or "-", tries(i),
                               f"#{i['pr']}" if type(i.get("pr")) is int else "-")
                              for i in active[:ROWS]]) + more(min(len(active), ROWS), len(active), "items"))
        else:
            out.append(nodata("no active item"))
        done = [i for i in items if text(i.get("status")) == "merged"]
        out.append("<h4>Merged items</h4>")
        out.append(table(["id", "title", "PR", "sha", "chunk", "lane"],
                         [(text(i.get("id")), text(i.get("title")),
                           f"#{i['pr']}" if type(i.get("pr")) is int else "?",
                           text(i.get("sha")) or "?", text(i.get("chunk")) or "-",
                           text(i.get("lane")) or "-") for i in done[:ROWS]])
                   + more(min(len(done), ROWS), len(done), "items") if done else nodata("none merged yet"))
    out.append("<h4>Executor attempts</h4>")
    if t["attempts"]:
        out.append(table(["source", "chunk", "item", "attempt", "status", "PR", "branch", "head",
                          "when", "session", "checks"],
                         [(a["source"], a["chunk"] or "-", a["item"], a["attempt"] or "?",
                           a["status"] or "?", f"#{a['pr']}" if a["pr"] else "-", a["branch"] or "-",
                           a["head"] or "-", a["when"] or "-", a["session"] or "-",
                           report_checks(a) or "-")
                          for a in t["attempts"]]) + more(len(t["attempts"]), t["attempts_total"], "attempts"))
    else:
        out.append(nodata("no chunk report and no item.started event"))
    if t["lanes"]:
        out.append("<h4>Lanes</h4>")
        out.append(table(["lane", *LANE_KEYS], [(ln["lane"], *(ln[k] or "-" for k in LANE_KEYS))
                                                for ln in t["lanes"][:ROWS]])
                   + more(min(len(t["lanes"]), ROWS), len(t["lanes"]), "lanes"))
    if t["chunks"]:
        out.append("<h4>Chunks</h4>")
        out.append(table(["chunk", "[ ] not started", "[~] handed out", "[>] ready", "[x] merged",
                          "item status", "item key", "attempt", "PR"],
                         [(c["chunk"], *((c["marks"][m] if c["plan"] else "-") for m in MARKS),
                           c["status"] or "-", c["key"] or "-", c["attempt"] or "-", c["pr"] or "-")
                          for c in t["chunks"][:ROWS]])
                   + more(min(len(t["chunks"]), ROWS), len(t["chunks"]), "chunks"))
    out.append("<h4>Sessions of this task</h4>")
    if t["sessions"]:
        out.append('<ul class="sessions">')
        for s in t["sessions"]:
            st = s["state"]
            out.append(f'<li class="session" id="{esc(s["anchor"])}"><b>{esc(s["id"])}</b>'
                       f' <span class="{esc(STATUS_CSS.get(st, ""))}">{esc(st)}</span>'
                       + (f' <span class="{esc(STATUS_CSS.get(s["view"], ""))}">{esc(s["view"])}</span>'
                          if s["view"] != st else "")
                       + f' {esc(s["role"] or "")}' + (f' lane {esc(s["lane"])}' if s["lane"] else "")
                       + (f' seen {esc(ago(s["age"]))} ago' if s["age"] is not None else "")
                       + f' — {esc(s["events_total"])} events')
            if s["events"]:
                out.append(table(["when", "event", "what"], [(e["ts"], e["event"], e["what"])
                                                            for e in s["events"]])
                           + more(len(s["events"]), s["events_total"], "events"))
            out.append("</li>")
        out.append("</ul>" + more(len(t["sessions"]), t["sessions_total"], "sessions"))
    else:
        out.append(nodata("no session file names this task and the log names none"))
    out.append("<h4>History</h4>")
    if t["history"]:
        out.append(table(["when", "event", "session", "role", "what"],
                         [(e["ts"], e["event"], e["session"] or "-", e["role"] or "-", e["what"])
                          for e in t["history"]]) + more(len(t["history"]), t["history_total"], "events"))
    else:
        out.append(nodata("no event"))
    out.append('<details class="tech"><summary>technical details</summary>' + "".join(tech) + "</details>")
    out.append("</section>")
    return out


CSS = """
:root{--bg:#ffffff;--fg:#1c2128;--muted:#5d6672;--line:#d8dde3;--head:#f3f5f7;--c1:#2463d1;
--bad:#b42318;--warn:#a15c07;--ok:#127a5b;--hl:#fff4c2}
@media (prefers-color-scheme: dark){:root{--bg:#121519;--fg:#e4e7eb;--muted:#9aa3ad;
--line:#2d333b;--head:#1b2027;--c1:#6ea2ff;--bad:#ff8a7a;--warn:#f0b35a;--ok:#4fc79f;
--hl:#3a3216}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--fg);font:14px/1.45 system-ui,-apple-system,
"Segoe UI",Roboto,sans-serif}
main{max-width:1200px;margin:0 auto;padding:16px}
a{color:var(--c1)}
h1{font-size:22px;margin:8px 0 2px}h2{font-size:18px;margin:28px 0 8px;padding-top:12px;
border-top:1px solid var(--line)}h3{font-size:16px;margin:20px 0 6px}h4{font-size:14px;margin:14px 0 6px}
.muted,.nodata{color:var(--muted)}.nodata{font-style:italic}
.scroll{overflow-x:auto}
table{border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums}
th,td{text-align:left;padding:4px 8px;border-bottom:1px solid var(--line);vertical-align:top}
th{background:var(--head);font-weight:600;white-space:nowrap}
.bad{color:var(--bad);font-weight:600}.warn{color:var(--warn)}.ok{color:var(--ok)}.c1{color:var(--c1)}
.stats{display:flex;flex-wrap:wrap;gap:6px 20px;margin:6px 0}.stats b{font-weight:600}
section.task{border:1px solid var(--line);border-radius:6px;padding:4px 12px 12px;margin:12px 0}
ul.sessions{list-style:none;padding:0;margin:0}
li.session{padding:6px 8px;border-left:3px solid transparent;margin:4px 0}
li.session:target{background:var(--hl);border-left-color:var(--c1)}
section.task:target{border-color:var(--c1)}
ul.notes{color:var(--muted);margin:4px 0;padding-left:20px}
details.item{margin:2px 0 2px 0}details.item details.item{margin-left:18px}
details.item>summary,details.group>summary,details.tech>summary{cursor:pointer;padding:2px 0}
details.tech>summary{color:var(--muted)}
details.item>table,details.item>p,details.item>.scroll{margin-left:18px}
nav ul{margin:4px 0;padding-left:20px}
"""


# The served page's one script. It opens the event stream at the page's own address (the token
# taken from it, so the script's text, and its hash in the policy, never change) with the
# watcher's generation the page was built at (the <html> element's data-g), and reloads the page
# when the server says a watched file changed.
LIVE_JS = ('new EventSource("events"+location.search+"&g="+document.documentElement.dataset.g)'
           '.addEventListener("changed",function(){location.reload()});')
LIVE_HASH = base64.b64encode(hashlib.sha256(LIVE_JS.encode("ascii")).digest()).decode("ascii")


def csp(live=False):
    """The page's Content-Security-Policy: inline style only; the served page adds its one
    script, by hash, and connections to its own origin (the event stream). No quote in it: it
    goes into an attribute as it is."""
    if not live:
        return "default-src 'none'; style-src 'unsafe-inline'"
    return (f"default-src 'none'; style-src 'unsafe-inline'; script-src 'sha256-{LIVE_HASH}';"
            " connect-src 'self'; base-uri 'none'; form-action 'none'")


def page(rec, live=False, gen=0):
    """The HTML page of a build() record; `live` (the served page) adds the script that reloads it
    when a watched file changes, its policy, and `gen` (the watcher's generation it was built
    at) as the <html> element's data-g."""
    filt = ", ".join(x for x in (rec["repo"] and f"repo {rec['repo']}",
                                 rec["task"] and f"task {rec['task']}") if x)
    ntasks = sum(len(p["tasks"]) for p in rec["projects"])
    out = ["<h1>Lipok dashboard</h1>",
           f'<p class="muted">{esc(rec["t"])} from {esc(rec["home"])}'
           + (f" ({esc(filt)})" if filt else "")
           + f": {esc(len(rec['projects']))} projects, {esc(ntasks)} tasks,"
             f" {esc(len(rec['sessions']))} sessions</p>"]
    if rec["notes"]:
        out.append('<ul class="notes">' + "".join(f"<li>{esc(n)}</li>" for n in rec["notes"][:ROWS])
                   + "</ul>" + more(min(len(rec["notes"]), ROWS), len(rec["notes"]), "notes"))
    try:
        out += needs_html(rec)
    except Exception as e:   # a file of a shape no check foresaw: this panel only
        out.append('<h2 id="needs">Needs you</h2>' + nodata(f"cannot be shown: {type(e).__name__}: {e}"))
    out.append('<nav><ul><li><a href="#needs">Needs you</a></li><li><a href="#sessions">Sessions'
               '</a></li><li><a href="#machine">Machine</a></li><li><a href="#projects">Projects</a><ul>'
               + "".join(f'<li><a href="#{esc(p["anchor"])}">{esc(p["folder"])}</a>: '
                         + ", ".join(f'<a href="#{esc(t["anchor"])}">{esc(t["id"])}</a>'
                                     for t in p["tasks"]) + "</li>" for p in rec["projects"])
               + "</ul></li></ul></nav>")
    for part, title, anchor_ in ((sessions_html, "Sessions", "sessions"),
                                 (machine_html, "Machine", "machine")):
        try:
            out += part(rec["machine"] if part is machine_html else rec)
        except Exception as e:   # a file of a shape no check foresaw: this panel only
            out.append(f'<h2 id="{anchor_}">{title}</h2>'
                       + nodata(f"cannot be shown: {type(e).__name__}: {e}"))
    out.append('<h2 id="projects">Projects</h2><p class="muted">projects with an active session'
               ' first</p>')
    if not rec["projects"]:
        out.append(nodata("no project with a task"))
    for p in rec["projects"]:
        out.append(f'<h3 class="project" id="{esc(p["anchor"])}">{esc(p["folder"])}</h3>')
        if not p["tasks"]:
            out.append(nodata("no task"))
        for t in p["tasks"]:
            try:
                out += task_html(t)
            except Exception as e:   # a file of a shape no check foresaw: this task only
                out.append(f'<section class="task" id="{esc(t["anchor"])}"><h3>{esc(t["id"])}</h3>'
                           + nodata(f"cannot be shown: {type(e).__name__}: {e}") + "</section>")
    return ("<!doctype html>\n<html lang=\"en\""
            + (f' data-g="{int(gen)}"' if live else "") + "><head><meta charset=\"utf-8\">"
            f"<meta http-equiv=\"Content-Security-Policy\" content=\"{csp(live)}\">"
            "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
            f"<title>Lipok dashboard</title><style>{CSS}</style></head><body><main>"
            + "\n".join(out) + "</main>" + (f"<script>{LIVE_JS}</script>" if live else "")
            + "</body></html>\n")


def render(home, now, repo=None, task=None, hub=None, live=False, cache=None, gen=0, rec=None):
    """The page for `home` at `now` (seconds since the epoch), as a string; `live` and `gen` are
    the served page's (page), `cache` the server's Cache (build); `rec`, when given a dict, gets
    the build record's "wake" (the time an alert turns up with no file changing, or None)."""
    r = build(home, now, repo, task, hub, cache)
    if rec is not None:
        rec["wake"] = r["wake"]
    return page(r, live, gen)


# --- serving ---------------------------------------------------------------------------------

POLL_SEC = 1.0          # how often the watcher looks at the watched files, while a page is open
KEEPALIVE_SEC = 15.0    # a comment line on a quiet event stream, so proxies and the browser keep it
WAKE_SEC = 0.25         # how often the main thread looks at the idle clock
IDLE_MIN = 30           # --idle-min's default
REQUEST_TIMEOUT = 30    # seconds a connection may take to send its request, or to take a write
HOT_SEC = 3600          # a task with a file changed this recently is looked at on every poll
COLD_EVERY = 60         # every other task on every COLD_EVERY-th poll (about once a minute)

# --- the server's cache: files read again only when they change -------------------------------

LOG_WINDOW = 64      # lipok_state.LOG_WINDOW: the bytes before a read offset it reads again


def stat_key(path):
    """(size, mtime_ns, inode) of a file, or None when it is missing or unreadable."""
    try:
        s = os.stat(path)
    except OSError:
        return None
    return (s.st_size, s.st_mtime_ns, s.st_ino)


class Cache:
    """What the served page reads through lipok_state, kept between requests (the page's other
    small files - task.json, lane states, chunk plans, report heads, the hub's ledger - are read
    on each page load, which happens only on a change or a reload): a task log's
    records and counts with where it was read up to, each plan.json, session file and
    project.json (memo) parsed, and each replay. It stands in for lipok_state in build():
    read_events, load_plan, replay and list_sessions keep lipok_state's signatures and results;
    every other name is lipok_state's own (__getattr__). A file is read again only when its
    (size, mtime, inode) changes. A task log is every file log_segments lists (its sealed
    segments, then events.jsonl), read as one through read_events_from: while none of them
    changed it is not read at all; then it goes on from the end the last read returned, so a
    sealed segment is read once and an append costs its own bytes (and the LOG_WINDOW bytes
    before them, which read_events_from checks); when read_events_from says the log no longer
    holds what was read (shorter, rewritten, replaced, a late record in a sealed segment) it is
    read whole again. The counts add up across reads, a torn last line counted from the latest
    read only, as read_events counts it. `bytes_read` counts the log bytes read (for tests). One
    lock: requests read it one at a time."""

    def __init__(self, st):
        self.st = st
        self.lock = threading.RLock()
        self.logs = {}       # path -> {key, end, tail, starts, records, stats, torn}
        self.parsed = {}     # (kind, path) -> (key, value)
        self.replays = {}    # (task, id of a records list) -> (records list, plan)
        self.bytes_read = 0

    def __getattr__(self, name):
        return getattr(self.st, name)

    def read_events(self, path):
        with self.lock:
            path = str(path)
            key = tuple((str(f), stat_key(f)) for _, f in self.st.log_segments(path))
            c = self.logs.get(path)
            if all(k is None for _, k in key):
                self.logs.pop(path, None)
                return self.st.read_events(path)   # missing: no records; unreadable: its OSError
            if c is not None and c["key"] == key:
                return c["records"], self.counted(c)
            size = sum(k[0] for _, k in key if k is not None)
            r = None
            if c is not None:
                r = self.st.read_events_from(path, c["end"], c["tail"], c["starts"])
                self.bytes_read += max(0, size - max(0, c["end"] - LOG_WINDOW))
                if r[2] is None:   # the log no longer holds what was read: whole again
                    c, r = None, None
            if r is None:
                r = self.st.read_events_from(path)
                self.bytes_read += size
            got, stats, end, starts, tail = r
            records = (list(c["records"]) if c is not None else []) + got
            torn = stats["torn"]
            total = dict(c["stats"]) if c is not None else {k: 0 for k in stats}
            for k, v in stats.items():
                total[k] = total.get(k, 0) + v
            total["lines"] -= torn   # a torn line counts in the latest read only (counted)
            total["torn"] -= torn
            total["records"] = len(records)
            c = {"key": key, "end": end, "tail": tail, "starts": starts, "records": records,
                 "stats": total, "torn": torn}
            self.logs[path] = c
            return records, self.counted(c)

    @staticmethod
    def counted(c):
        """A log's counts, with the latest read's torn last line counted."""
        out = dict(c["stats"])
        out["lines"] += c["torn"]
        out["torn"] += c["torn"]
        return out

    def memo(self, kind, path, read):
        with self.lock:
            key = stat_key(path)
            hit = self.parsed.get((kind, str(path)))
            if key is not None and hit is not None and hit[0] == key:
                return hit[1]
            value = read(path)
            self.parsed[(kind, str(path))] = (key, value)
            return value

    def load_plan(self, path):
        return self.memo("plan", path, self.st.load_plan)

    def replay(self, records, task):
        with self.lock:
            hit = self.replays.get((task, id(records)))
            if hit is not None and hit[0] is records:
                return hit[1]
            plan = self.st.replay(records, task)
            if len(self.replays) >= 256:   # lists no log holds any more
                live = {id(c["records"]) for c in self.logs.values()}
                self.replays = {k: v for k, v in self.replays.items() if k[1] in live}
            self.replays[(task, id(records))] = (records, plan)
            return plan

    def list_sessions(self, home=None):
        """lipok_state.list_sessions, each file through read_session only when it changed."""
        folder = pathlib.Path(home) / "sessions"
        try:
            names = sorted(p.name for p in folder.iterdir() if p.name.endswith(".json"))
        except FileNotFoundError:
            return [], []
        records, skipped = [], []
        for name in names:
            rec, why = self.memo("session", folder / name, self.st.read_session)
            if rec is None:
                skipped.append((name, why))
            else:
                records.append(rec)
        records.sort(key=lambda r: r["id"])
        return records, skipped

class Watcher:
    """The watched files, one stat pass per poll: every entry of every file in sessions/ (ended
    ones included), hub/ledger, hub/queue and hub/machine.json, the newest two day files of
    hub/samples (the ones the page reads), projects/ and each project's project.json and tasks/
    (--repo's only) on every poll; and of each task folder (t<n>, --task's only) with its lanes/<N>/, chunks/<K>/ and
    chunks/<K>/reports/ - on every poll for a hot task (a file of it changed within HOT_SEC, or
    an open session file names it), on every COLD_EVERY-th poll for the others. A folder counts
    by its name only: a write inside one the page does not read (a chunk's work/ or notes/)
    changes nothing. A file counts by (size, mtime_ns), stat'ed by path (a directory listing's
    cached size can lag behind a write on Windows). Reads no file but the session files that
    changed (through the cache, to know the open sessions). `stats` counts the stat calls (for
    tests)."""

    def __init__(self, home, repo=None, task=None, cache=None):
        self.home, self.repo, self.task, self.cache = pathlib.Path(home), repo, task, cache
        self.parts = None      # the last look: {"": top entries, <task folder>: its entries}
        self.newest = {}       # task folder -> newest mtime of its files (seconds)
        self.open_tasks = set()
        self.tick = 0
        self.stats = 0

    def entries(self, folder, out):
        """Add the entries of `folder` to `out`; the names of its sub-folders."""
        try:
            names = sorted(os.listdir(folder))
        except OSError:
            return []
        found = []
        for n in names:
            p = os.path.join(folder, n)
            self.stats += 1
            try:
                s = os.stat(p)
            except OSError:   # gone in between
                continue
            if stat.S_ISDIR(s.st_mode):
                out.append((p, -1, 0))
                found.append(n)
            else:
                out.append((p, s.st_size, s.st_mtime_ns))
        return found

    def task_entries(self, d):
        out = []
        self.entries(d, out)
        for n in self.entries(d / "lanes", []):
            self.entries(d / "lanes" / n, out)
        for k in self.entries(d / "chunks", []):
            self.entries(d / "chunks" / k, out)
            self.entries(d / "chunks" / k / "reports", out)
        self.newest[str(d)] = max((e[2] for e in out if e[1] >= 0), default=0) / 1e9
        return tuple(sorted(out))

    def find_open(self):
        if self.cache is None:
            return set()
        try:
            records, _ = self.cache.list_sessions(self.home)
        except Exception:   # an unreadable folder: no task is hot by its sessions
            return set()
        return {str(self.home / "projects" / r["project"].replace("/", "-") / "tasks" / r["task"])
                for r in records if r.get("ended") is None and isinstance(r.get("task"), str)}

    def poll(self, now=None):
        """True when a watched entry changed since the last poll (the first poll only looks)."""
        now = time.time() if now is None else now
        self.tick += 1
        old = self.parts or {}
        top, parts = [], {}
        self.entries(self.home / "sessions", top)
        for sub in ("ledger", "queue"):
            self.entries(self.home / "hub" / sub, top)
        mj = self.home / "hub" / "machine.json"   # the queue's priorities
        self.stats += 1
        try:
            s = os.stat(mj)
            top.append((str(mj), s.st_size, s.st_mtime_ns))
        except OSError:
            pass
        try:   # samples: only the newest two day files, the ones the page reads
            days = sorted(n for n in os.listdir(self.home / "hub" / "samples") if SAMPLES_NAME.fullmatch(n))
        except OSError:
            days = []
        for n in days[-2:]:
            p = os.path.join(self.home / "hub" / "samples", n)
            self.stats += 1
            try:
                s = os.stat(p)
            except OSError:
                continue
            top.append((p, s.st_size, s.st_mtime_ns))
        want = self.repo.replace("/", "-") if self.repo is not None else None
        for folder in self.entries(self.home / "projects", top):
            if want is not None and folder != want:
                continue
            pj = os.path.join(self.home / "projects" / folder, "project.json")   # the stall rule
            self.stats += 1
            try:
                s = os.stat(pj)
                top.append((pj, s.st_size, s.st_mtime_ns))
            except OSError:
                pass
            tdir = self.home / "projects" / folder / "tasks"
            for tid in self.entries(tdir, top):
                if not TASK_RE.fullmatch(tid) or (self.task is not None and tid != self.task):
                    continue
                k = str(tdir / tid)
                hot = (k not in old or k in self.open_tasks or self.tick % COLD_EVERY == 0
                       or now - self.newest.get(k, 0) < HOT_SEC)
                parts[k] = self.task_entries(tdir / tid) if hot else old[k]
        parts[""] = tuple(sorted(top))
        if old.get("") != parts[""]:
            self.open_tasks = self.find_open()
        changed = self.parts is not None and parts != self.parts
        self.parts = parts
        return changed


class Server(http.server.ThreadingHTTPServer):
    """127.0.0.1 only, one thread per connection (daemon threads: an open event stream never
    keeps the process alive). enter() and leave() bracket every accepted request (one past the
    Host and token checks); idle_for() is how long none has been open (0 while one is). One
    watcher thread polls while an event stream is open and raises `gen` on a change; every
    stream waits on `cond` for it."""
    daemon_threads = True
    allow_reuse_address = False   # port 0 is a fresh port; SO_REUSEADDR on Windows lets others share it

    def __init__(self, handler, token, home, repo, task, hub, cache=None):
        self.token = token.encode("ascii")
        self.home, self.repo, self.task, self.hub, self.cache = home, repo, task, hub, cache
        self.watcher = Watcher(home, repo, task, cache)
        self.wlock = threading.Lock()   # the watcher's: the watch thread and a new stream
        self.cond = threading.Condition()
        self.gen = 0
        self.wake = None       # the earliest "wake" of a page served since the last change
        self.streams = 0
        self.stopping = threading.Event()
        self.lock = threading.Lock()
        self.active = 0
        self.last = time.monotonic()
        super().__init__(("127.0.0.1", 0), handler)

    def server_bind(self):
        # HTTPServer.server_bind asks the resolver for the host's name (socket.getfqdn), which
        # can take seconds on Windows; the name is not used
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]

    def handle_error(self, request, client_address):
        # a client that goes mid-response (a page reloaded before it loaded) is not an error
        if not isinstance(sys.exc_info()[1], OSError):
            super().handle_error(request, client_address)

    def enter(self):
        with self.lock:
            self.active += 1

    def leave(self):
        with self.lock:
            self.active -= 1
            self.last = time.monotonic()

    def idle_for(self):
        with self.lock:
            return 0.0 if self.active else time.monotonic() - self.last

    def look(self):
        """One watcher poll now (the first one only looks); a change raises `gen`. The
        generation after it: what the page about to be built, or a stream about to start,
        has seen."""
        with self.wlock:
            changed = self.watcher.poll()
            with self.cond:
                if self.wake is not None and time.time() >= self.wake:   # an alert is due
                    changed = True
                if changed:   # the reloaded page sets the next one
                    self.wake = None
                    self.gen += 1
                    self.cond.notify_all()
                return self.gen

    def watch(self):
        """The watch thread: a poll every POLL_SEC while a stream is open; none while none is
        (the last look is kept: every page request and every new stream looks first, so a change
        made between building a page and opening its stream is still sent)."""
        while not self.stopping.wait(POLL_SEC):
            with self.cond:
                listening = self.streams > 0
            if listening:
                self.look()

    def stop(self):
        self.stopping.set()
        with self.cond:
            self.cond.notify_all()


class Handler(http.server.BaseHTTPRequestHandler):
    """Every request this handler answers is checked in this order: the Host header is exactly
    127.0.0.1:<port> or localhost:<port> (a page of another site that a DNS name rebound to
    127.0.0.1 sends its own name; else 400), the query holds t=<the token> once (compared in
    constant time; else 403), the method is GET or HEAD (else 405), the path is / or /events
    (else 404). Every response it sends carries no-store, no-referrer, nosniff and a
    Content-Security-Policy. (A request http.server refuses before that - a malformed or
    over-long request line - gets http.server's own error.)"""
    server_version = "lipok-dashboard"
    sys_version = ""
    timeout = REQUEST_TIMEOUT

    def version_string(self):
        return self.server_version

    def log_message(self, *args):   # the request line holds the token: nothing is logged
        pass

    def __getattr__(self, name):   # every other method (POST, PUT, DELETE, PROPFIND ...)
        if name.startswith("do_"):
            return self.other
        raise AttributeError(name)

    def respond(self, code, body=b"", ctype="text/plain; charset=utf-8", policy=None, extra=()):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        # frame-ancestors works only as a header (a <meta> policy ignores it)
        self.send_header("Content-Security-Policy",
                         (policy or "default-src 'none'") + "; frame-ancestors 'none'")
        for k, v in extra:
            self.send_header(k, v)
        if ctype != "text/event-stream":
            self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body and self.command != "HEAD":
            self.wfile.write(body)

    def gate(self):
        """The request's path when Host and token pass; else the error is sent and None comes
        back."""
        port = self.server.server_address[1]
        hosts = self.headers.get_all("Host") or []
        if len(hosts) != 1 or hosts[0] not in (f"127.0.0.1:{port}", f"localhost:{port}"):
            self.respond(400, b"bad host\n")
            return None
        u = urllib.parse.urlsplit(self.path)
        given = urllib.parse.parse_qs(u.query, keep_blank_values=True).get("t", [])
        if len(given) != 1 or not secrets.compare_digest(given[0].encode("utf-8"), self.server.token):
            self.respond(403, b"forbidden\n")
            return None
        return u.path

    def other(self):
        if self.gate() is not None:
            self.respond(405, b"method not allowed\n", extra=[("Allow", "GET, HEAD")])

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        path = self.gate()
        if path is None:
            return
        srv = self.server
        srv.enter()
        try:
            if path == "/":
                try:
                    gen = srv.look()   # before reading: what changes after it, the stream sends
                    r = {}
                    body = render(srv.home, time.time(), srv.repo, srv.task, srv.hub,
                                  live=True, cache=srv.cache, gen=gen, rec=r).encode("utf-8")
                    if r["wake"] is not None:
                        with srv.cond:
                            srv.wake = r["wake"] if srv.wake is None else min(srv.wake, r["wake"])
                except Exception as e:   # a reader that fails: say so, the server goes on
                    self.respond(500, f"cannot render: {type(e).__name__}\n".encode("utf-8"))
                    return
                self.respond(200, body, "text/html; charset=utf-8", csp(live=True))
            elif path == "/events":
                self.respond(200, ctype="text/event-stream")
                if self.command == "GET":
                    self.stream()
            else:
                self.respond(404, b"not found\n")
        finally:
            srv.leave()

    def stream(self):
        """The event stream: `changed` each time the watcher sees a change, a keep-alive comment
        on a quiet stream; it ends when the client goes or the server stops."""
        srv = self.server
        with srv.cond:
            srv.streams += 1
        try:
            gen = srv.look()
            given = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query).get("g", [])
            seen = int(given[0]) if len(given) == 1 and re.fullmatch(r"[0-9]{1,18}", given[0]) else gen
            quiet = time.monotonic()
            self.wfile.write(b"retry: 3000\n: ready\n\n"
                             + (b"event: changed\ndata: changed\n\n" if seen != gen else b""))
            self.wfile.flush()
            while True:
                with srv.cond:
                    srv.cond.wait_for(lambda: srv.gen != gen or srv.stopping.is_set(), POLL_SEC)
                if srv.stopping.is_set() or self.gone():
                    return
                if srv.gen != gen:
                    gen = srv.gen
                    self.wfile.write(b"event: changed\ndata: changed\n\n")
                elif time.monotonic() - quiet >= KEEPALIVE_SEC:
                    self.wfile.write(b": keep-alive\n\n")
                else:
                    continue
                self.wfile.flush()
                quiet = time.monotonic()
        except OSError:   # the client went away (reset, aborted, broken pipe, a write timeout)
            pass
        finally:
            with srv.cond:
                srv.streams -= 1

    def gone(self):
        """True when the client has closed its end: the socket reads as end of file (a client
        sends nothing after its request on a stream). Without this, a closed page would be found
        only by a failing write, one or two keep-alives later, and would hold off the idle stop."""
        try:
            ready, _, _ = select.select([self.connection], [], [], 0)
            return bool(ready) and self.connection.recv(1, socket.MSG_PEEK) == b""
        except (OSError, ValueError):   # reset, or a socket already closed
            return True


def serve(home, repo, task, hub, idle_sec, port_file):
    """Serve the live page until Ctrl-C or `idle_sec` seconds with no accepted request open; the
    last line is `DASHBOARD STOPPED interrupt|idle`, and the port file, when it still holds this
    server's URL, is removed. 0; 1 when it cannot listen or cannot write the port file (then the
    last line is the ERROR, and nothing was served). lipok_state and lipok_hub are loaded here,
    before any request (without lipok_state there is no cache, and each page reads as --html)."""
    st, _ = load_module("lipok_state")
    if hub is None:
        hub, _ = load_module("lipok_hub")
    token = secrets.token_urlsafe(32)
    try:
        srv = Server(Handler, token, home, repo, task, hub, Cache(st) if st is not None else None)
    except OSError as e:
        print(f"ERROR cannot listen on 127.0.0.1: {type(e).__name__}: {e}")
        return 1
    url = f"http://127.0.0.1:{srv.server_address[1]}/?t={token}"
    threads = [threading.Thread(target=srv.serve_forever, kwargs={"poll_interval": WAKE_SEC},
                                daemon=True),
               threading.Thread(target=srv.watch, daemon=True)]
    started, written, reason = False, False, "interrupt"
    try:
        if port_file is not None:
            try:
                write_page(port_file, url + "\n", private=True)
                written = True
            except OSError as e:
                print(f"ERROR cannot write {port_file}: {type(e).__name__}: {e}")
                return 1
        threads[0].start()
        started = True
        threads[1].start()
        print(f"DASHBOARD SERVE {url}", flush=True)
        while srv.idle_for() < idle_sec:
            time.sleep(WAKE_SEC)
        reason = "idle"
    except KeyboardInterrupt:
        reason = "interrupt"
    finally:
        srv.stop()
        if started:
            srv.shutdown()
        srv.server_close()
        if written:
            try:
                if port_file.read_text(encoding="utf-8") == url + "\n":
                    port_file.unlink()
            except OSError:   # gone already, or replaced: not ours to remove
                pass
    print(f"DASHBOARD STOPPED {reason}", flush=True)
    return 0


# --- command line ----------------------------------------------------------------------------

USE = ("lipok_dashboard.py --html --out FILE [--repo OWNER/NAME] [--task t<n>]"
       " | --serve [--idle-min N] [--port-file FILE] [--repo OWNER/NAME] [--task t<n>]")
VALUED = ("--out", "--repo", "--task", "--idle-min", "--idle-sec", "--port-file")


def parse(argv):
    o = {"--html": False, "--serve": False, **{k: None for k in VALUED}}
    i = 0
    while i < len(argv):
        a = argv[i]
        name, eq, val = a.partition("=")
        if a in ("--html", "--serve"):
            if o[a]:
                raise Usage(f"{a} given twice")
            o[a] = True
        elif name in VALUED:
            if o[name] is not None:
                raise Usage(f"{name} given twice")
            if not eq:
                i += 1
                if i >= len(argv):
                    raise Usage(f"{name} needs a value")
                val = argv[i]
            if not val:
                raise Usage(f"{name} needs a value")
            o[name] = val
        else:
            raise Usage(f"unknown argument {a!r}")
        i += 1
    if o["--html"] and o["--serve"]:
        raise Usage("--html and --serve exclude each other")
    if not o["--html"] and not o["--serve"]:
        raise Usage("one of --html (with --out FILE) and --serve is required")
    if o["--html"]:
        if o["--out"] is None:
            raise Usage("--html and --out FILE go together, and are required")
        for k in ("--idle-min", "--idle-sec", "--port-file"):
            if o[k] is not None:
                raise Usage(f"{k} goes with --serve")
    else:
        if o["--out"] is not None:
            raise Usage("--out goes with --html")
        if o["--idle-min"] is not None and o["--idle-sec"] is not None:
            raise Usage("--idle-min and --idle-sec exclude each other")
        for k in ("--idle-min", "--idle-sec"):
            if o[k] is not None:
                if not re.fullmatch(r"[1-9][0-9]{0,5}", o[k]):
                    raise Usage(f"{k} must be a whole number from 1, not {o[k]!r}")
                o[k] = int(o[k])
    if o["--repo"] is not None and not REPO_RE.fullmatch(o["--repo"]):
        raise Usage(f"--repo must be OWNER/NAME, not {o['--repo']!r}")
    if o["--task"] is not None and not TASK_RE.fullmatch(o["--task"]):
        raise Usage(f"--task must be t<n>, not {o['--task']!r}")
    return o


def inside(path, folder):
    a = os.path.normcase(os.path.realpath(path))
    b = os.path.normcase(os.path.realpath(folder))
    return a == b or a.startswith(b.rstrip(os.sep) + os.sep)


def write_page(out, text_, private=False):
    """Write `text_` to a temporary file beside `out` and move it over `out` (os.replace), so a
    reader never sees half a page; the temporary file is removed whatever happens. It is created
    new (O_EXCL: a file or link already at its name is refused, never followed); `private` (the
    port file, which holds the token) makes it readable by its owner only (0600, on POSIX)."""
    tmp = out.with_name(f".{out.name}.{os.getpid()}.tmp")
    made = False
    try:
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0)
        try:
            fd = os.open(tmp, flags, 0o600 if private else 0o666)
        except FileExistsError:   # left by a killed run with this pid: removed (a link itself,
            os.unlink(tmp)        # never what it points to), then created new
            fd = os.open(tmp, flags, 0o600 if private else 0o666)
        made = True
        with os.fdopen(fd, "wb") as f:
            f.write(text_.encode("utf-8"))
        os.replace(tmp, out)
    finally:
        if made and tmp.exists():
            tmp.unlink()


def main(argv, hub=None):
    """argv[0] is the program name. `hub`: lipok_hub's module when the hub calls in, else it is
    loaded by path."""
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except (AttributeError, OSError):
        pass
    if argv[1:] in (["-h"], ["--help"]):
        # The help is longer than Python's 8 KiB stdout buffer: a reader that stops early
        # (`| head -1`) closes the pipe, and the rest is dropped instead of a BrokenPipeError at exit.
        try:
            print(__doc__, flush=True)
        except BrokenPipeError:
            os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        return 0
    try:
        o = parse(argv[1:])
    except Usage as e:
        print(f"USAGE {e}\nUSAGE {USE}")
        return 2
    home = lipok_home()
    out = pathlib.Path(os.path.abspath(o["--out"] or o["--port-file"] or "."))
    flag = "--out" if o["--html"] else "--port-file"
    if o["--out"] or o["--port-file"]:
        if inside(out, home):
            print(f"REFUSED {flag} {out} is inside {home}: the dashboard writes nothing there")
            return 4
        if out.is_dir():
            print(f"REFUSED {flag} {out} is a folder")
            return 4
    if o["--serve"]:
        idle = o["--idle-sec"] if o["--idle-sec"] is not None else 60 * (o["--idle-min"] or IDLE_MIN)
        return serve(home, o["--repo"], o["--task"], hub, idle,
                     out if o["--port-file"] else None)
    rec = build(home, time.time(), o["--repo"], o["--task"], hub)
    ntasks = sum(len(p["tasks"]) for p in rec["projects"])
    for n in rec["notes"]:
        print(f"note: {n}")
    try:
        write_page(out, page(rec))
    except OSError as e:
        print(f"ERROR cannot write {out}: {type(e).__name__}: {e}")
        return 1
    print(f"DASHBOARD {out} tasks={ntasks} sessions={len(rec['sessions'])}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
