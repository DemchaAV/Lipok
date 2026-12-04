#!/usr/bin/env bash
# Tests for lipok_hub.py (the command table; every command is a stub for now).
# Usage: bash tests/hub.sh <path to lipok_hub.py> <empty test dir>
set -u
PY="$1"; T="$2"
export LIPOK_HOME="$T/home"; mkdir -p "$LIPOK_HOME" "$T/alone"   # never the real ~/.lipok
PASS=0; FAIL=0
t() { # t <name> <expected exit> <expected last line> -- cmd...
  local name="$1" ex="$2" last="$3"; shift 4
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" = "$ex" ] && [ "$(printf '%s\n' "$out" | tail -1 | tr -d '\r')" = "$last" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $name: rc=$rc out=$out"; fi
}
cp "$PY" "$T/alone/lipok_hub.py"
# The commands run on a copy in a folder whose name has a space; H is an array, so that path
# stays one argument.
mkdir -p "$T/a b"; cp "$PY" "$T/a b/lipok_hub.py"
H=(python -I "$T/a b/lipok_hub.py")

# The table of docs/resource-hub/architecture.md, "CLI".
CMDS="run reserve release heartbeat status why sample report mcp reap config-check"
for c in $CMDS; do
  t "stub-$c" 2 "NOT IMPLEMENTED hub $c" -- "${H[@]}" "$c"
  t "stub-$c-args" 2 "NOT IMPLEMENTED hub $c" -- "${H[@]}" "$c" --repo o/r --json
done
t no-command 2 "USAGE lipok_hub.py <command> ..." -- "${H[@]}"
t unknown 2 "USAGE unknown hub command: frob" -- "${H[@]}" frob
t prefix-is-unknown 2 "USAGE unknown hub command: config" -- "${H[@]}" config
t case-is-unknown 2 "USAGE unknown hub command: RUN" -- "${H[@]}" RUN
t alone 2 "NOT IMPLEMENTED hub status" -- python -I "$T/alone/lipok_hub.py" status
# probe.py <module path> <check>: loads the module by path, prints "OK <check>" or raises.
cat > "$T/probe.py" <<'PYEOF'
import importlib.util, os, sys
path, check, expected = sys.argv[1], sys.argv[2], sys.argv[3:]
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
sys.path.insert(0, os.path.dirname(os.path.abspath(path)))
spec = importlib.util.spec_from_file_location("lipok_hub", path)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
if check == "import":
    assert not any(k.startswith("lipok") and k != "lipok_hub" for k in sys.modules), sorted(sys.modules)
elif check == "table":
    assert list(m.COMMANDS) == expected, (list(m.COMMANDS), expected)
    for c in expected:
        assert ("\n  " + c + " ") in m.__doc__, "the docstring does not list " + c
    status = [l for l in m.__doc__.splitlines() if l.startswith("  status ")]
    assert status and "--orphans" in status[0] and "--unmanaged" in status[0], status
else:
    raise SystemExit("unknown check " + check)
print("OK " + check)
PYEOF

t compile 0 "" -- python -I -m py_compile "$PY"
t import 0 "OK import" -- python -I "$T/probe.py" "$PY" import
t top-imports 0 "OK top-imports" -- python -I "$T/probe.py" "$PY" top-imports
t table 0 "OK table" -- python -I "$T/probe.py" "$PY" table $CMDS
t probe-unknown 1 "unknown check nothing" -- python -I "$T/probe.py" "$PY" nothing
echo "PASS=$PASS FAIL=$FAIL"
