"""One lipok_watch.py command on a clock of its own (tests/watch.sh). Run with `python -I`.

  clocked.py <lipok_watch.py> <seconds> <watch args...>
      the command as the command line runs it, in this process, with the module's `time` replaced by a
      clock that moves only when the watch sleeps; it is asked to stop after <seconds> of that clock.
      Prints its line, then `polls=<n> writes=<n>`, the counters of its record on disk at that moment.

So how often a watch does something in a given time is exact, however slow the machine is.
"""
import importlib.util
import json
import os
import pathlib
import sys
import time


class Clock:
    """Stands in for the module `time` in lipok_watch: it moves only by sleep(). `plan` holds what
    happens on the way, (time, function) in order of time."""
    strftime, gmtime = staticmethod(time.strftime), staticmethod(time.gmtime)

    def __init__(self, t):
        self.t, self.plan, self.naps = float(t), [], 0

    def time(self):
        return self.t

    monotonic = time

    def sleep(self, s):
        self.naps += 1
        assert self.naps < 400000, "the watch does not end"
        end = self.t + s
        while self.plan and self.plan[0][0] <= end:
            at, fn = self.plan.pop(0)
            self.t = max(self.t, at)
            fn()
        self.t = max(self.t, end)


def load(path):
    spec = importlib.util.spec_from_file_location("lipok_watch", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def main(argv):
    m = load(argv[0])
    clock = m.time = Clock(int(time.time()))   # a whole second: every run then rounds alike
    seen = {}

    def stop():
        for p in pathlib.Path(os.environ["LIPOK_HOME"], "watchers").glob(f"*-{os.getpid()}.json"):
            seen.update(json.loads(p.read_text(encoding="utf-8"))["counters"])
            p.with_suffix(".stop").touch()
    clock.plan = [(clock.t + float(argv[1]), stop)]
    code = m.main(argv[2:])
    print(f"polls={seen.get('polls')} writes={seen.get('record_writes')}")
    return code


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    sys.exit(main(sys.argv[1:]))
