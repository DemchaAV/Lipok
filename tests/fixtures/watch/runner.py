"""Test sources for lipok_watch.py's cursor tests (tests/watch.sh). Run with `python -I`.

  runner.py run <lipok_watch.py> <watch args...>   lipok_watch.main(args) with two sources:
      level  WATCH_LEVEL names a JSON file {subject: [[event, ref], ...]}: what it holds now
             is reported on every poll (a missing file reports nothing);
      tail   WATCH_TAIL names a file of lines "<subject> <event> <ref>": each whole line is
             reported once, on the poll that reads it (occurrences = True); its offset and size are kept in the
             watcher's cursor (restore / save), so a line is read once across processes
  runner.py log <lipok_watch.py> <repo> <task> [watcher]
      the task log's watch events, one word: N=<seqs notified, in log order>
      A=<seqs acknowledged> K=<distinct keys>/<records> (of that watcher when given)
  runner.py mktask <home> <repo> <task>             the task's folder, so emit has a log
"""
import importlib.util
import json
import os
import pathlib
import sys

sys.dont_write_bytecode = True


def load(path):
    spec = importlib.util.spec_from_file_location("lipok_watch", path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


class Level:
    def __init__(self, path):
        self.path = pathlib.Path(path)

    def poll(self, now):
        try:
            d = json.loads(self.path.read_text(encoding="utf-8"))
        except FileNotFoundError:
            return []
        return [(s, e, r) for s, pairs in d.items() for e, r in pairs]


class Tail:
    name = "tail"
    occurrences = True   # each line is reported once

    def __init__(self, path):
        self.path = str(pathlib.Path(path))
        self.offset = self.size = 0

    def restore(self, state):
        rec = (state or {}).get(self.path)
        self.offset = rec["offset"] if isinstance(rec, dict) else 0

    def save(self):
        return {self.path: {"size": self.size, "offset": self.offset}}

    def poll(self, now):
        try:
            data = pathlib.Path(self.path).read_bytes()
        except FileNotFoundError:
            data = b""
        self.size = len(data)
        if self.size < self.offset:   # truncated or replaced: read it from the start
            self.offset = 0
        chunk = data[self.offset:]
        whole = chunk[:chunk.rfind(b"\n") + 1]
        self.offset += len(whole)
        return [tuple(line.split()) for line in whole.decode("utf-8").splitlines() if line.strip()]


def main(argv):
    cmd = argv[0]
    if cmd == "run":
        m = load(argv[1])
        sources = []
        if os.environ.get("WATCH_LEVEL"):
            sources.append(Level(os.environ["WATCH_LEVEL"]))
        if os.environ.get("WATCH_TAIL"):
            sources.append(Tail(os.environ["WATCH_TAIL"]))
        return m.main(argv[2:], sources=sources)
    if cmd == "log":
        m = load(argv[1])
        st = m._state()
        recs, _ = st.read_events(st.events_path(argv[2], argv[3]))
        if len(argv) > 4:
            recs = [r for r in recs if r.get("watcher") == argv[4]]
        n = [str(r["seq"]) for r in recs if r["event"] == "watch.notified"]
        a = [str(r["seq"]) for r in recs if r["event"] == "watch.acked"]
        keys = [r["key"] for r in recs if r["event"].startswith("watch.") and "key" in r]
        print(f"N={','.join(n) or '-'} A={','.join(a) or '-'} K={len(set(keys))}/{len(keys)}")
        return 0
    if cmd == "mktask":
        d = pathlib.Path(argv[1], "projects", argv[2].replace("/", "-"), "tasks", argv[3])
        d.mkdir(parents=True, exist_ok=True)
        print("OK")
        return 0
    print(f"usage: {__doc__}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
