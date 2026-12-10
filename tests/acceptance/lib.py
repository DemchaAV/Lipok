"""Helpers of the acceptance cases (tests/acceptance/lib.sh). Run with `python -I lib.py <cmd> ...`.
Read only: nothing here writes Lipok state (`kill` ends a process the case started).

  fp <dir>                 one line: a hash over every file under <dir> (path, size, mtime,
                           bytes), then the number of files - equal before and after only when
                           nothing under <dir> was written
  items <plan.json>        one line per plan item, sorted by id: id status parent title
  item <plan.json> <id>    that item's status (none when there is no such item)
  events <events.jsonl> <field>=<value> ...
                           how many records carry every field as given ("None" for null)
  field <events.jsonl> <field>
                           the distinct values of <field> over all records, sorted, one line
  json <file> <key>[.<key>...]
                           a value of a JSON file (an object key path), printed as JSON
  kill <pid>               end the process <pid> at once, as a crash would (SIGKILL; Windows:
                           TerminateProcess) and wait up to 10 s until it is gone; KILLED <pid>,
                           or exit 1. Only for a pid the case started (a stand-in, or a process a
                           stand-in started, read from the record it wrote): never a name
  gone <pid>               exit 0 when no process <pid> runs (a zombie counts as gone), else 1;
                           a real pid (on Windows the Windows one, never a Git Bash $!)
"""
import hashlib
import json
import os
import signal
import sys
import time

try:
    sys.stdout.reconfigure(encoding="utf-8")
except AttributeError:
    pass


def fp(root):
    if not os.path.isdir(root):   # a mistyped folder must not pass as "unwritten"
        sys.exit(f"fp: no such folder: {root}")
    out = []
    for d, dirs, files in os.walk(root):
        dirs.sort()
        for f in sorted(files):
            p = os.path.join(d, f)
            s = os.stat(p)
            with open(p, "rb") as h:
                digest = hashlib.sha256(h.read()).hexdigest()
            out.append(f"{os.path.relpath(p, root)} {s.st_size} {s.st_mtime_ns} {digest}")
    return f"{hashlib.sha256(chr(10).join(out).encode()).hexdigest()} {len(out)}"


def records(path):
    with open(path, encoding="utf-8") as f:
        return [json.loads(line) for line in f if line.strip()]


def id_key(i):
    return [int(p) for p in i.split(".")]


def running(pid):
    """Whether a process <pid> runs. Windows: its handle opens and it has no exit code yet;
    elsewhere: it exists and is no zombie (a killed child its parent has not reaped yet)."""
    if os.name == "nt":
        import ctypes
        k = ctypes.WinDLL("kernel32", use_last_error=True)
        k.OpenProcess.restype = ctypes.c_void_p
        h = k.OpenProcess(0x1000, False, pid)   # PROCESS_QUERY_LIMITED_INFORMATION
        if not h:   # access denied: a process runs there that this user may not query
            return ctypes.get_last_error() == 5
        try:
            code = ctypes.c_ulong()
            return bool(k.GetExitCodeProcess(ctypes.c_void_p(h), ctypes.byref(code))) and code.value == 259
        finally:
            k.CloseHandle(ctypes.c_void_p(h))
    if os.path.isdir("/proc/self"):   # elsewhere (macOS, BSD) os.kill below: no zombie test
        try:
            with open(f"/proc/{pid}/stat", encoding="utf-8") as f:
                return f.read().rsplit(")", 1)[1].split()[0] not in ("Z", "X")
        except FileNotFoundError:
            return False
        except OSError:
            pass
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    return True


def kill(pid):
    if pid <= 1:
        sys.exit(f"kill: refusing pid {pid}")
    try:   # Windows: SIGTERM is TerminateProcess - no handler runs, as with SIGKILL elsewhere
        os.kill(pid, getattr(signal, "SIGKILL", signal.SIGTERM))
    except (ProcessLookupError, OSError):
        pass
    end = time.time() + 10
    while running(pid):
        if time.time() > end:
            sys.exit(f"kill: {pid} still runs")
        time.sleep(0.05)
    return f"KILLED {pid}"


def main(a):
    if a[:1] == ["fp"] and len(a) == 2:
        print(fp(a[1]))
    elif a[:1] == ["items"] and len(a) == 2:
        items = json.load(open(a[1], encoding="utf-8"))["items"]
        for i in sorted(items, key=lambda i: id_key(i["id"])):
            print(i["id"], i["status"], i.get("parent") or "-", i["title"])
    elif a[:1] == ["item"] and len(a) == 3:
        items = json.load(open(a[1], encoding="utf-8"))["items"]
        print(next((i["status"] for i in items if i["id"] == a[2]), "none"))
    elif a[:1] == ["events"] and len(a) >= 2:
        want = dict(x.split("=", 1) for x in a[2:])
        print(sum(all(str(r.get(k)) == v for k, v in want.items()) for r in records(a[1])))
    elif a[:1] == ["field"] and len(a) == 3:
        print(" ".join(sorted({str(r.get(a[2])) for r in records(a[1])})))
    elif a[:1] == ["json"] and len(a) == 3:
        v = json.load(open(a[1], encoding="utf-8"))
        for k in a[2].split("."):
            v = v.get(k) if isinstance(v, dict) else None
        print(json.dumps(v))
    elif a[:1] == ["kill"] and len(a) == 2:
        print(kill(int(a[1])))
    elif a[:1] == ["gone"] and len(a) == 2:
        return 1 if running(int(a[1])) else 0
    else:
        print(__doc__)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
