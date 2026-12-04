#!/usr/bin/env bash
# Tests for lipok_runner.py (interface and gate-result schema 1).
# Usage: bash tests/runner.sh <path to lipok_runner.py> <empty test dir>
set -u
PY="$1"; T="$2"
export LIPOK_HOME="$T/home"; mkdir -p "$LIPOK_HOME" "$T/alone"   # never the real ~/.lipok
PASS=0; FAIL=0
t() { # t <name> <expected exit> <expected substring> -- cmd...
  local name="$1" ex="$2" sub="$3"; shift 4
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" = "$ex" ] && { [ -z "$sub" ] || printf '%s' "$out" | grep -qF -- "$sub"; }; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $name: rc=$rc out=$out"; fi
}
cp "$PY" "$T/alone/lipok_runner.py"

# probe.py <module path> <check>: loads the module by path, prints "OK <check>" or raises.
cat > "$T/probe.py" <<'PYEOF'
import importlib.util, inspect, json, os, sys
path, check = sys.argv[1], sys.argv[2]
if check == "top-imports":
    # Windows-only modules and lipok.py may be imported only inside a function body, so the
    # module loads on every OS and under -I. Portable stdlib (subprocess, shutil) is allowed.
    import ast
    bad = {"_winapi", "msvcrt", "winreg", "ctypes", "nt", "_overlapped", "winsound", "_ctypes",
           "lipok", "lipok_runner", "lipok_hub"}
    mine = os.path.splitext(os.path.basename(path))[0]
    def walk(node):
        for child in ast.iter_child_nodes(node):
            if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)):
                continue
            if isinstance(child, ast.Import):
                names = [a.name for a in child.names]
            elif isinstance(child, ast.ImportFrom):
                names = [child.module or ""]
            else:
                names = []
            for n in names:
                top = n.split(".")[0]
                assert top == mine or top not in bad, "import of %s at import time (line %d)" % (n, child.lineno)
            walk(child)
    walk(ast.parse(open(path, encoding="utf-8").read()))
    print("OK " + check)
    raise SystemExit(0)
if check == "no-lipok":
    sys.path.insert(0, os.path.dirname(os.path.abspath(path)))
spec = importlib.util.spec_from_file_location("lipok_runner", path)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

def ok():
    print("OK " + check)

if check == "import-alone":
    ok()
elif check == "no-lipok":
    assert "lipok" not in sys.modules, "lipok.py was imported at import time"
    assert not any(k.startswith("lipok") and k != "lipok_runner" for k in sys.modules), sorted(sys.modules)
    ok()
elif check == "interface":
    assert m.INTERFACE == ("spawn", "alive", "usage", "kill_tree", "cleanup"), m.INTERFACE
    sig = inspect.signature(m.spawn).parameters
    assert list(sig) == ["cmd", "cwd", "env", "limits", "job", "output"], list(sig)
    assert [p.kind for p in sig.values()][4:] == [inspect.Parameter.KEYWORD_ONLY] * 2
    for name in ("alive", "usage", "kill_tree"):
        assert list(inspect.signature(getattr(m, name)).parameters) == ["handle"], name
    assert list(inspect.signature(m.cleanup).parameters) == ["job"]
    assert m.LIMIT_KEYS == (), m.LIMIT_KEYS
    ok()
elif check == "stubs":
    h = m.Handle(job="j-1", pid=1, pid_start=2)
    calls = {"spawn": lambda: m.spawn(["x"], ".", None, None, job="j-1", output="o.txt"),
             "alive": lambda: m.alive(h), "usage": lambda: m.usage(h),
             "kill_tree": lambda: m.kill_tree(h), "cleanup": lambda: m.cleanup({"id": "j-1"})}
    for name in m.INTERFACE:
        try:
            calls[name]()
        except NotImplementedError as e:
            assert str(e) == "NOT IMPLEMENTED runner " + name, str(e)
        else:
            raise AssertionError(name + " did not raise NotImplementedError")
    ok()
elif check == "handle":
    import dataclasses
    assert [f.name for f in dataclasses.fields(m.Handle)] == ["job", "pid", "pid_start", "native"]
    h = m.Handle(job="j-1", pid=1, pid_start=2)
    try:
        h.pid = 3
    except dataclasses.FrozenInstanceError:
        pass
    else:
        raise AssertionError("Handle is not frozen")
    # `native` is a mutable owner: it must not make the handle unhashable or change equality.
    a, b = m.Handle("j-1", 1, 2, native=[1]), m.Handle("j-1", 1, 2, native=[2])
    assert hash(a) == hash(b) and a == b
    ok()
elif check == "schema":
    assert m.GATE_RESULT_SCHEMA == 1
    f = m.GATE_RESULT_FIELDS
    assert list(f) == ["schema", "job", "repo", "job_name", "sha", "tree", "config", "env",
                       "exit_code", "last_line", "verdict", "started", "ended", "output",
                       "output_sha256"], list(f)
    assert f["exit_code"] == (int, type(None)), f["exit_code"]
    assert all(f[k] is str for k in f if k not in ("schema", "tree", "config", "env", "exit_code")), f
    assert f["tree"] == {"before": str, "after": str}, f["tree"]
    assert f["config"] == {"cmd": str, "sha256": str}, f["config"]
    assert f["env"] == {"os": str, "runner": str, "probes": dict, "vars": dict}, f["env"]
    assert m.GATE_RESULT_VERDICTS == ("PASS", "FAIL", "RESULT MISMATCH", "INVALID", "KILLED",
                                      "TIMEOUT"), m.GATE_RESULT_VERDICTS
    ok()
elif check == "example":
    # A copy of the example record of docs/resource-hub/architecture.md section 9, with its
    # placeholders filled in, fits the fields exactly; so does a record with no exit code.
    rec = json.loads("""{
      "schema": 1, "job": "j-20261204-201500-ab12", "repo": "owner/name", "job_name": "gate",
      "sha": "0123456789abcdef0123456789abcdef01234567", "tree": {"before": "clean", "after": "clean"},
      "config": {"cmd": "bash scripts/gate.sh out", "sha256": "ab"},
      "env": {"os": "os", "runner": "lipok 1.1.0", "probes": {"tool": "1"}, "vars": {"OPTS": "x"}},
      "exit_code": 0, "last_line": "GATE PASS", "verdict": "PASS",
      "started": "2026-12-04T20:15:00Z", "ended": "2026-12-04T20:16:00Z",
      "output": "gate.txt", "output_sha256": "cd"}""")
    def fits(spec, value, where):
        if isinstance(spec, dict):
            assert isinstance(value, dict) and set(value) == set(spec), (where, value)
            for k in spec:
                fits(spec[k], value[k], where + "." + k)
        elif isinstance(spec, tuple):
            assert type(value) in spec, (where, value)
        else:
            assert type(value) is spec, (where, value)
    fits(m.GATE_RESULT_FIELDS, rec, "record")
    fits(m.GATE_RESULT_FIELDS, dict(rec, exit_code=None, verdict="FAIL"), "record without exit")
    for wrong in ({"exit_code": "0"}, {"exit_code": True}, {"sha": None}):
        try:
            fits(m.GATE_RESULT_FIELDS, dict(rec, **wrong), "wrong")
        except AssertionError:
            pass
        else:
            raise AssertionError("accepted a wrong record: %r" % wrong)
    assert rec["schema"] == m.GATE_RESULT_SCHEMA and rec["verdict"] in m.GATE_RESULT_VERDICTS
    ok()
else:
    raise SystemExit("unknown check " + check)
PYEOF

t compile 0 "" -- python -I -m py_compile "$PY"
t top-imports 0 "OK top-imports" -- python -I "$T/probe.py" "$PY" top-imports
t import-alone 0 "OK import-alone" -- python -I "$T/probe.py" "$T/alone/lipok_runner.py" import-alone
t no-lipok 0 "OK no-lipok" -- python -I "$T/probe.py" "$PY" no-lipok
t interface 0 "OK interface" -- python -I "$T/probe.py" "$PY" interface
t stubs 0 "OK stubs" -- python -I "$T/probe.py" "$PY" stubs
t handle 0 "OK handle" -- python -I "$T/probe.py" "$PY" handle
t schema 0 "OK schema" -- python -I "$T/probe.py" "$PY" schema
t example 0 "OK example" -- python -I "$T/probe.py" "$PY" example
t probe-unknown 1 "unknown check" -- python -I "$T/probe.py" "$PY" nothing
echo "PASS=$PASS FAIL=$FAIL"
