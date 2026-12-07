"""lipok_dashboard.py - Lipok's dashboard page. Run with
`python -I lipok_dashboard.py --html --out FILE [--repo OWNER/NAME] [--task t<n>]`, or as
`lipok_hub.py dashboard ...` (lipok.py hub dashboard ...) with the same arguments.

It reads <LIPOK_HOME> (the environment variable, else ~/.lipok) and writes one static HTML page;
it writes nothing else, starts no process and never changes a file under <LIPOK_HOME>.
  projects  projects/<owner>-<repo>/, each with its tasks
  tasks     projects/<owner>-<repo>/tasks/t<n>/: task.json (title, status, created, read with
            .get; without a title, the title of the log's first task.created), and its state files read through lipok_state.py beside this file (loaded by
            path): the plan is plan.json when load_plan reads it and its "events" count equals
            the records read_events gives for events.jsonl; otherwise the log is replayed in
            memory (replay), and plan.json is never written. A task with neither file (one from
            before the state engine) shows only its lanes and chunks
  plan      the items in id order as a tree, with the count per status; active items (handed
            out, working, ready, blocked, decision) and merged ones with their PR and sha
  attempts  executor attempts: the report header of each chunks/<K>/reports/<slug>.md (STATUS,
            KEY <ck>/<slug>#<attempt>, PR, BRANCH, HEAD, TURN) first, then the item.started events
  lanes     lanes/<N>/state.md (key: value lines); chunks/<K>/plan.md with its marks counted
            ([ ] not started, [~] handed out, [>] ready, [x] merged) and chunks/<K>/lane-state.md
  history   the log's events, newest first, at most HISTORY_ROWS, and the count of the rest; per
            session of the task (a session file whose project and task are this task's, or a
            session id the log names) its own events, at most SESSION_ROWS
  sessions  sessions/<id>.json through lipok_state.list_sessions; a session is ended, stale (its
            last_seen more than lipok_hub.SESSION_STALE_MIN minutes old, or not a time) or
            active (session_state). Each row links to its task's section, where that session is
            highlighted (the :target of its anchor) above its own history
  machine   from lipok_hub.py beside this file (loaded by path unless the hub hands itself
            over): the running jobs, reservations and queue of ledger_view (owner liveness is
            not judged: no process is started), and the newest machine sample in
            hub/samples/ (physical memory, commit against its limit, CPU). Without the hub's
            files, or without lipok_hub.py, the panel says "no hub data"
A log's torn, glued, invalid and other-schema lines are counted on the page and never stop it;
a file that cannot be read is named in the page's notes. Every value taken from a file is
HTML-escaped; the page is self-contained (inline CSS, no script, font or network request: its
Content-Security-Policy forbids them) and readable in light and dark.

render(home, now, repo=None, task=None, hub=None) returns the page as a string (build, then
page); `--serve` is not built yet and is a usage error.

Options: --html and --out FILE go together and are required; --repo OWNER/NAME limits the page to
one project (its folder name, matched exactly, case included); --task t<n> to that task (in every
project, or in --repo's).

Exit codes (Lipok's): 0 done, 1 the page could not be written, 2 usage, 4 refused (--out is a
folder, or inside <LIPOK_HOME>). The page is written to a temporary file beside FILE and moved
over it, so FILE is never left half written. Last line: `DASHBOARD <FILE> tasks=<n> sessions=<m>`
(the tasks and the session files on the page).
"""
import html
import importlib.util
import json
import os
import pathlib
import re
import sys
import time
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
    return st.parse_ts(v) if st is not None else None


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


def anchor(*parts):
    """An id attribute built from file names and ids, joined by '-': each character outside
    [A-Za-z0-9_] ('-' included) written as .xx. (its code point in hex), so the parts of two
    different anchors never run together into one."""
    def one(p):
        return re.sub(r"[^A-Za-z0-9_]", lambda m: f".{ord(m[0]):x}.", str(p))
    return "-".join(one(p) for p in parts)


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
                         "session": None})
    return rows


def lanes_model(d, notes):
    lanes = []
    for n in sorted(listdir(d / "lanes", notes), key=natural):
        kv = key_values(read_head(d / "lanes" / n / "state.md"))
        if kv or (d / "lanes" / n).is_dir():
            lanes.append({"lane": n, **{k: kv.get(k) for k in LANE_KEYS}})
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
                       "attempt": ls.get("attempt"), "pr": ls.get("pr")})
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


def task_model(st, home, folder, tid, sessions, notes, every=()):
    d = home / "projects" / folder / "tasks" / tid
    info, why = read_json(d / "task.json")
    if info is None and why != "missing":
        notes.append(f"{folder}/{tid}/task.json: {why}")
    info = info or {}
    t = {"folder": folder, "id": tid, "anchor": anchor("task", folder, tid),
         "title": text(info.get("title")), "status": text(info.get("status")),
         "created": text(info.get("created")), "repo": text(info.get("repo")),
         "has_state": (d / "events.jsonl").exists() or (d / "plan.json").exists(),
         "plan": None, "source": None, "stats": None, "history": [], "history_total": 0,
         "attempts": [], "attempts_total": 0, "started": {}, "sessions": []}
    records = []
    if t["has_state"] and st is not None:
        t["plan"], t["source"], t["stats"], records = plan_model(st, d, tid, notes)
    elif t["has_state"]:
        t["source"] = "no plan: lipok_state.py cannot be loaded"
    t["lanes"], t["chunks"] = lanes_model(d, notes)
    # one pass over the log: history, per-session history, item.started attempts
    per, started = {}, []
    for i, r in enumerate(records):
        sid = r.get("session")
        if isinstance(sid, str) and sid:
            per.setdefault(sid, []).append(i)
        if r.get("event") == "item.started" and isinstance(r.get("id"), str):
            started.append(i)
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
    return t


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


def build(home, now, repo=None, task=None, hub=None):
    """The page's record: {t, home, filters, notes, sessions, skipped, stale_min, machine,
    projects [{folder, tasks}]}. Reads only."""
    home = pathlib.Path(home)
    notes = []
    st, st_why = load_module("lipok_state")
    if st is None:
        notes.append(f"the state files cannot be read: {st_why}")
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
            projects.append({"folder": folder, "anchor": anchor("p", folder),
                             "tasks": [task_model(st, home, folder, n, sessions, notes, every)
                                       for n in tids]})
    places = {(p["folder"], t["id"]): t for p in projects for t in p["tasks"]}
    for s in sessions:
        t = places.get(((s["project"] or "").replace("/", "-"), s["task"]))
        s["href"] = anchor("s", t["folder"], t["id"], s["id"]) if t else None
    return {"t": datetime.fromtimestamp(now, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "now": now, "home": str(home), "repo": repo, "task": task, "notes": notes,
            "sessions": sessions, "skipped": skipped, "stale_min": stale_min,
            "machine": machine_model(home, now, hub, hub_why, notes), "projects": projects}


# --- the page --------------------------------------------------------------------------------

def esc(v):
    """HTML-escaped text; a lone surrogate (a non-UTF-8 name on POSIX) becomes "?"."""
    s = "" if v is None else str(v)
    return html.escape(s.encode("utf-8", "replace").decode("utf-8"), quote=True)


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
              "stale": "warn", "ended": "muted"}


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


def sessions_html(rec):
    out = ['<h2 id="sessions">Sessions</h2>',
           f'<p class="muted">stale after {esc(rec["stale_min"])} minutes without a sign of life;'
           " a link opens the session in its task</p>"]
    ss = rec["sessions"]
    if ss:
        out.append(table(["state", "session", "role", "project", "task", "lane", "last seen"],
                         [((s["state"], STATUS_CSS.get(s["state"], "")), ("<a>", s["id"], s["href"]),
                           s["role"], s["project"], s["task"] or "-", s["lane"] or "-",
                           f"{ago(s['age'])} ago ({s['last_seen']})" if s["age"] is not None
                           else f"? ({s['last_seen']})")
                          for s in ss[:ROWS]]) + more(min(len(ss), ROWS), len(ss), "sessions"))
    else:
        out.append(nodata("no session"))
    if rec["skipped"]:
        out.append('<ul class="notes">' + "".join(
            f"<li>skipped {esc(s['file'])}: {esc(s['why'])}</li>" for s in rec["skipped"][:ROWS])
            + "</ul>")
    return out


def task_html(t):
    title = t["title"] or "(no title)"
    out = [f'<section class="task" id="{esc(t["anchor"])}"><h3>{esc(t["id"])} — {esc(title)}</h3>',
           f'<p class="muted">status {esc(t["status"] or "-")}, created {esc(t["created"] or "-")}'
           + (f', repo {esc(t["repo"])}' if t["repo"] else "") + "</p>"]
    p, s = t["plan"], t["stats"]
    if not t["has_state"]:
        out.append(nodata("no plan.json and no events.jsonl: a task from before the state engine;"
                          " its lanes and chunks are below"))
    else:
        out.append(f'<p class="muted">plan: {esc(t["source"])}</p>')
        if s is not None:
            out.append('<p class="muted">log: ' + ", ".join(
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
            out.append(f'<p class="muted">events {esc(p.get("events"))}: applied {esc(p.get("applied"))},'
                       f' ignored {esc(p.get("ignored"))}, unknown {esc(p.get("unknown"))}</p>')
        out.append("<h4>Plan</h4>")
        if items:
            def tree_id(i):
                ident = text(i.get("id")) or "?"
                return (f"{'  ' * ident.count('.')}{ident}", f"d{min(ident.count('.'), 6)}")
            out.append(table(["id", "title", "status", "chunk", "lane", "owner", "PR", "sha", "deps"],
                             [(tree_id(i), text(i.get("title")),
                               (text(i.get("status")), STATUS_CSS.get(text(i.get("status")), "")),
                               text(i.get("chunk")) or "-", text(i.get("lane")) or "-",
                               text(i.get("owner")) or "-",
                               f"#{i['pr']}" if type(i.get("pr")) is int else "-",
                               text(i.get("sha")) or "-",
                               ", ".join(x for x in (i.get("deps") if isinstance(i.get("deps"), list) else [])
                                         if isinstance(x, str)) or "-")
                              for i in items[:ITEM_ROWS]]) + more(min(len(items), ITEM_ROWS), len(items), "items"))
        else:
            out.append(nodata("no items"))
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
                          "when", "session"],
                         [(a["source"], a["chunk"] or "-", a["item"], a["attempt"] or "?",
                           a["status"] or "?", f"#{a['pr']}" if a["pr"] else "-", a["branch"] or "-",
                           a["head"] or "-", a["when"] or "-", a["session"] or "-")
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
                       f' {esc(s["role"] or "")}' + (f' lane {esc(s["lane"])}' if s["lane"] else "")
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
td.d0,td.d1,td.d2,td.d3,td.d4,td.d5,td.d6{white-space:pre;font-family:ui-monospace,monospace}
.stats{display:flex;flex-wrap:wrap;gap:6px 20px;margin:6px 0}.stats b{font-weight:600}
section.task{border:1px solid var(--line);border-radius:6px;padding:4px 12px 12px;margin:12px 0}
ul.sessions{list-style:none;padding:0;margin:0}
li.session{padding:6px 8px;border-left:3px solid transparent;margin:4px 0}
li.session:target{background:var(--hl);border-left-color:var(--c1)}
section.task:target{border-color:var(--c1)}
ul.notes{color:var(--muted);margin:4px 0;padding-left:20px}
nav ul{margin:4px 0;padding-left:20px}
"""


def page(rec):
    """The HTML page of a build() record."""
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
    out.append('<nav><ul><li><a href="#machine">Machine</a></li><li><a href="#sessions">Sessions'
               '</a></li><li><a href="#projects">Projects</a><ul>'
               + "".join(f'<li><a href="#{esc(p["anchor"])}">{esc(p["folder"])}</a>: '
                         + ", ".join(f'<a href="#{esc(t["anchor"])}">{esc(t["id"])}</a>'
                                     for t in p["tasks"]) + "</li>" for p in rec["projects"])
               + "</ul></li></ul></nav>")
    for part, title, anchor_ in ((machine_html, "Machine", "machine"),
                                 (sessions_html, "Sessions", "sessions")):
        try:
            out += part(rec["machine"] if part is machine_html else rec)
        except Exception as e:   # a file of a shape no check foresaw: this panel only
            out.append(f'<h2 id="{anchor_}">{title}</h2>'
                       + nodata(f"cannot be shown: {type(e).__name__}: {e}"))
    out.append('<h2 id="projects">Projects</h2>')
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
    return ("<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\">"
            "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; "
            "style-src 'unsafe-inline'\">"
            "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
            f"<title>Lipok dashboard</title><style>{CSS}</style></head><body><main>"
            + "\n".join(out) + "</main></body></html>\n")


def render(home, now, repo=None, task=None, hub=None):
    """The page for `home` at `now` (seconds since the epoch), as a string."""
    return page(build(home, now, repo, task, hub))


# --- command line ----------------------------------------------------------------------------

USE = "lipok_dashboard.py --html --out FILE [--repo OWNER/NAME] [--task t<n>]"


def parse(argv):
    o = {"--html": False, "--out": None, "--repo": None, "--task": None}
    i = 0
    while i < len(argv):
        a = argv[i]
        name, eq, val = a.partition("=")
        if a == "--serve" or name == "--serve":
            raise Usage("--serve is not built yet")
        if a == "--html":
            if o[a]:
                raise Usage("--html given twice")
            o[a] = True
        elif name in ("--out", "--repo", "--task"):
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
    if not o["--html"] or o["--out"] is None:
        raise Usage("--html and --out FILE go together, and are required")
    if o["--repo"] is not None and not REPO_RE.fullmatch(o["--repo"]):
        raise Usage(f"--repo must be OWNER/NAME, not {o['--repo']!r}")
    if o["--task"] is not None and not TASK_RE.fullmatch(o["--task"]):
        raise Usage(f"--task must be t<n>, not {o['--task']!r}")
    return o


def inside(path, folder):
    a = os.path.normcase(os.path.realpath(path))
    b = os.path.normcase(os.path.realpath(folder))
    return a == b or a.startswith(b.rstrip(os.sep) + os.sep)


def write_page(out, text_):
    """Write `text_` to a temporary file beside `out` and move it over `out` (os.replace), so a
    reader never sees half a page; the temporary file is removed whatever happens."""
    tmp = out.with_name(f".{out.name}.{os.getpid()}.tmp")
    try:
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            f.write(text_)
        os.replace(tmp, out)
    finally:
        if tmp.exists():
            tmp.unlink()


def main(argv, hub=None):
    """argv[0] is the program name. `hub`: lipok_hub's module when the hub calls in, else it is
    loaded by path."""
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except (AttributeError, OSError):
        pass
    if argv[1:] in (["-h"], ["--help"]):
        print(__doc__)
        return 0
    try:
        o = parse(argv[1:])
    except Usage as e:
        print(f"USAGE {e}\nUSAGE {USE}")
        return 2
    home = lipok_home()
    out = pathlib.Path(os.path.abspath(o["--out"]))
    if inside(out, home):
        print(f"REFUSED --out {out} is inside {home}: the dashboard writes nothing there")
        return 4
    if out.is_dir():
        print(f"REFUSED --out {out} is a folder")
        return 4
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
