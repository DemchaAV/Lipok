"""Scenes for lipok_watch.py's local-source tests (tests/watch.sh). Run with `python -I`.
Every file it writes is synthetic; the transcripts beside it (transcripts/*.jsonl) hold only the
record shapes watch-session.sh reads (type, isApiErrorMessage, message.content).

  local.py lane <home> <repo> <task> <n> [key=value ...]
      write <task>/lanes/<n>/state.md: a lane in chunk K<n>, WORKING, its lane-state.md at
      <task>/chunks/K<n>/lane-state.md, last-line and progress-line now; pairs override fields
      (a value `ago:<s>` is the stamp <s> seconds ago)
  local.py lanestate <home> <repo> <task> [key=value ...]
      write lane <n>'s <task>/chunks/K<n>/lane-state.md (item x, attempt 1, WORKING; lane=<n>,
      default 1); pairs override
  local.py report <path> <STATUS> <KEY>             a report header
  local.py transcript <dir> <fixture> [<name>] [<age s>]
      copy transcripts/<fixture>.jsonl to <dir>/<name or fixture>.jsonl, its time <age> ago
  local.py append <file> <fixture>                  append a fixture's records to a transcript
  local.py age <path> <s>                           set a file's time <s> seconds ago
  local.py big <file> <MiB>                         a transcript of that many MiB of ordinary
                                                    records, generated (never committed)
  local.py ledger <home> <job> <pid> <start> <output>   a hub ledger entry of a running job
  local.py queued <home> <job> <pid> <start> <output | -> [<space | -> [<heartbeat age s>]]
                                                    a hub queue entry of a job waiting for
                                                    admission (- : no output key, as written
                                                    before the field; this machine's pid space)
  local.py lock <home> <res> <holder> <pid> <start>     a lock taken by lock run (holder, meta.json)
  local.py ticket <home> <res> <holder> <pid> <start>   a lock run's ticket in the lock's queue
                                                    (locks/.queue/<res>/<ns-time>-<pid>), waiting
  local.py space                                     this machine's pid space (the module's)
"""
import datetime
import importlib.util
import json
import os
import pathlib
import shutil
import sys
import time

sys.dont_write_bytecode = True
HERE = pathlib.Path(__file__).resolve().parent / "local" / "transcripts"


def stamp(t=None):
    t = time.time() if t is None else t
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def value(v):
    return stamp(time.time() - float(v[4:])) if v.startswith("ago:") else v


def write_fields(path, fields):
    path = pathlib.Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text("".join(f"{k}: {v}\n" for k, v in fields.items()), encoding="utf-8")
    os.replace(tmp, path)


def pairs(items):
    out = {}
    for item in items:
        k, _, v = item.partition("=")
        out[k] = value(v)
    return out


def tdir(home, repo, task):
    return pathlib.Path(home, "projects", repo.replace("/", "-"), "tasks", task)


def age(path, s):
    t = time.time() - float(s)
    os.utime(path, (t, t))


def space():
    spec = importlib.util.spec_from_file_location("lipok_watch", os.environ["WATCH_MODULE"])
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m.pid_space()


def main(a):
    cmd = a[0]
    if cmd == "lane":
        home, repo, task, n = a[1:5]
        t = tdir(home, repo, task)
        ls = (t / "chunks" / f"K{n}" / "lane-state.md").as_posix()
        f = {"task": task, "lane": n, "repo": repo, "worker": "w", "worker-dir": "none",
             "branch-name": "b", "chunk": f"K{n}", "chunk-key": f"{task}/L{n}/K{n}",
             "chunk-status": "WORKING", "lane-state": ls, "pr": "none", "pr-status": "none",
             "booked": "none", "worker-watch": "none", "stall-watch": "none", "pending": "none",
             "last-line": stamp(), "progress-line": stamp(), "loop-ack": "none",
             "death-turn": "none", "paused": "no", "wait-since": "none", "wait-kind": "none",
             "merge-wait-min": "0", "decision-wait-min": "0"}
        f.update(pairs(a[5:]))
        write_fields(t / "lanes" / n / "state.md", f)
    elif cmd == "lanestate":
        home, repo, task = a[1:4]
        t = tdir(home, repo, task)
        extra = pairs(a[4:])
        n = extra.get("lane", "1")
        f = {"task": task, "lane": n, "repo": repo, "chunk": f"K{n}", "item": "x", "slug": "x",
             "attempt": "1", "key": f"{task}/L{n}/K{n}/x#1", "status": "WORKING",
             "report": (t / "chunks" / f"K{n}" / "reports" / "x.md").as_posix(), "pr": "none",
             "watch": "none", "gate-run": "none", "rerun": "none", "last-turn": "none",
             "turn": "none", "booked": "none", "paused": "no", "planned-attempts": "none"}
        f.update(extra)
        write_fields(t / "chunks" / f"K{n}" / "lane-state.md", f)
    elif cmd == "report":
        p = pathlib.Path(a[1])
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(f"STATUS: {a[2]}\nKEY: {a[3]}\nTURN: {stamp()}\n---\ntext\n---\n"
                     f"PLAN-NOTE: x\nSTATUS: REVIEWED\n", encoding="utf-8")
    elif cmd == "transcript":
        d = pathlib.Path(a[1])
        d.mkdir(parents=True, exist_ok=True)
        name = a[3] if len(a) > 3 and a[3] != "-" else a[2]
        dst = d / f"{name}.jsonl"
        shutil.copyfile(HERE / f"{a[2]}.jsonl", dst)
        if len(a) > 4:
            age(dst, a[4])
        print(dst.as_posix())
    elif cmd == "append":
        with open(a[1], "ab") as out:
            out.write((HERE / f"{a[2]}.jsonl").read_bytes())
    elif cmd == "age":
        age(a[1], a[2])
    elif cmd == "big":
        line = json.dumps({"type": "assistant", "message": {"role": "assistant", "content": [
            {"type": "text", "text": "x" * 900}]}}).encode() + b"\n"
        n = int(float(a[2]) * 1024 * 1024) // len(line) + 1
        with open(a[1], "wb") as out:
            for _ in range(n):
                out.write(line)
    elif cmd == "ledger":
        home, job, pid, start, output = a[1:6]
        d = pathlib.Path(home, "hub", "ledger")
        d.mkdir(parents=True, exist_ok=True)
        now = stamp()
        (d / f"{job}.json").write_text(json.dumps({
            "schema": 1, "job": job, "repo": "o/r", "job_name": "build", "class": "build",
            "vector": {}, "owner": {"pid": int(pid), "pid_start": int(start)}, "pid": None,
            "pid_start": None, "started": now, "heartbeat": now, "output": output,
            "output_size": 0, "cpu_s": 0.0, "admitted": True, "pid_space": space(), "locks": [],
            "priority": 0, "enqueued": now}, indent=2), encoding="utf-8")
    elif cmd == "queued":
        home, job, pid, start, output = a[1:6]
        sp = a[6] if len(a) > 6 and a[6] != "-" else space()
        hb = stamp(time.time() - float(a[7])) if len(a) > 7 else stamp()
        d = pathlib.Path(home, "hub", "queue")
        d.mkdir(parents=True, exist_ok=True)
        rec = {"schema": 1, "job": job, "repo": "o/r", "job_name": "build", "class": "build",
               "priority": None, "enqueued": stamp(), "vector": {}, "reason": "cpu 2/2 reserved",
               "pid": int(pid), "pid_start": int(start), "pid_space": sp, "heartbeat": hb}
        if output != "-":
            rec["output"] = output
        (d / f"{job}.json").write_text(json.dumps(rec, indent=2), encoding="utf-8")
    elif cmd == "lock":
        home, res, holder, pid, start = a[1:6]
        d = pathlib.Path(home, "locks", res)
        d.mkdir(parents=True, exist_ok=True)
        (d / "meta.json").write_text(json.dumps({
            "holder": holder, "pid": int(pid), "pid_start": int(start), "pid_space": space(),
            "since": stamp()}), encoding="utf-8")
        (d / "holder").write_text(f"{holder} since {stamp()}\n", encoding="utf-8")
    elif cmd == "ticket":
        home, res, holder, pid, start = a[1:6]
        d = pathlib.Path(home, "locks", ".queue", res)
        d.mkdir(parents=True, exist_ok=True)
        (d / f"{time.time_ns():020d}-{pid}").write_text(json.dumps({
            "holder": holder, "pid": int(pid), "pid_start": int(start), "pid_space": space(),
            "since": stamp(), "poll": 2}) + "\n", encoding="utf-8")
    elif cmd == "space":
        print(space())
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
