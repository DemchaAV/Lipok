"""Helpers of the acceptance cases (tests/acceptance/lib.sh). Run with `python -I lib.py <cmd> ...`.
Read only: nothing here writes Lipok state.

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
"""
import hashlib
import json
import os
import sys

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
    else:
        print(__doc__)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
