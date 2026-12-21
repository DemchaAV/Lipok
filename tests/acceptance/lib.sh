# Shared library of the acceptance cases (tests/acceptance/cases/*.sh). Sourced, never run.
# A case runs in its own folder $CASE_DIR (run.sh hands it over, empty): every Lipok path lives
# there - LIPOK_HOME, HOME (USERPROFILE on Windows), the transcripts folder - so no case ever
# reads or writes ~/.lipok, ~/.claude or the installed skill. The scripts are the working
# tree's (skills/lipok/scripts beside this folder); gh is tests/fakegh.py through LIPOK_GH, and
# a `gh` on PATH that fails loudly, so a call that bypasses LIPOK_GH is a failure, never GitHub.
#
# The stand-ins - manager_*, worker_*, executor_* - drive only the public commands (lipok.py,
# lipok_watch.py, lipok.py hub), as the roles do in references/*.md; a case checks the results by
# the state files and the commands' own output.
set -u
ACC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$(cd "$ACC/../../skills/lipok/scripts" && pwd)"
FAKEGH="$ACC/../fakegh.py"
if command -v cygpath >/dev/null 2>&1; then   # Windows: python wants drive-letter paths
  ACC=$(cygpath -m "$ACC"); SCRIPTS=$(cygpath -m "$SCRIPTS"); FAKEGH=$(cygpath -m "$FAKEGH")
fi
: "${CASE_DIR:?CASE_DIR is set by tests/acceptance/run.sh}"
: "${CASE:?CASE is set by tests/acceptance/run.sh}"
export LIPOK_HOME="$CASE_DIR/lipok" HOME="$CASE_DIR/home" USERPROFILE="$CASE_DIR/home"
export LIPOK_PROJECTS_DIR="$CASE_DIR/home/.claude/projects"
export LIPOK_GH="python -I $FAKEGH"
unset FAKE_GH_CASE
mkdir -p "$LIPOK_HOME" "$LIPOK_PROJECTS_DIR" "$CASE_DIR/bin"
cat > "$CASE_DIR/bin/gh" <<GH
#!/bin/sh
echo "\$*" >> "$CASE_DIR/gh-called"
echo "acceptance: the real gh was called: \$*" >&2
exit 97
GH
chmod +x "$CASE_DIR/bin/gh"
# Windows finds a command by a PATHEXT extension (where, shutil.which) or as .exe only
# (CreateProcess): gh.cmd covers the first; the second may still reach an installed gh.exe, so
# gh is also given no way to sign in - a token that is not one and its own empty config folder.
printf '@echo %%* >> "%s"\r\n@echo acceptance: the real gh was called: %%* 1>&2\r\n@exit /b 97\r\n' \
  "$CASE_DIR/gh-called" > "$CASE_DIR/bin/gh.cmd"
unset GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN
export GH_TOKEN=acceptance-not-a-token GH_CONFIG_DIR="$CASE_DIR/gh-config" GH_PROMPT_DISABLED=1
mkdir -p "$GH_CONFIG_DIR"
# The installers' check asks `claude` for its version: a stand-in, never the machine's own Claude Code
printf '#!/bin/sh\necho "0.0.0 (stand-in)"\n' > "$CASE_DIR/bin/claude"; chmod +x "$CASE_DIR/bin/claude"
printf '@echo 0.0.0 (stand-in)\r\n' > "$CASE_DIR/bin/claude.cmd"
BIN="$CASE_DIR/bin"   # PATH is split at ':': a C:/ path in it would be two wrong entries
command -v cygpath >/dev/null 2>&1 && BIN=$(cygpath -u "$BIN")
export PATH="$BIN:$PATH"

LP() { python -I "$SCRIPTS/lipok.py" "$@"; }
LW() { python -I "$SCRIPTS/lipok_watch.py" "$@"; }
LS() { python -I "$SCRIPTS/lipok_state.py" "$@"; }
# H <cmd> ...: a lib.py helper. When it fails its output is a line no other call prints, so a
# before/after comparison over a failed call (a mistyped folder, a broken plan.json) never passes.
H() {
  local o; o=$(python -I "$ACC/lib.py" "$@") || { echo "H-FAILED-$$-$RANDOM$RANDOM $*"; return 1; }
  printf '%s\n' "$o" | tr -d '\r'
}

# --- checks -------------------------------------------------------------------------------------
PASS=0; FAIL=0; BG=
# A case names in XFAIL_CHECKS (space-separated, set before its checks) the checks that fail on
# a known gap in the scripts: such a failure prints "XFAIL <case>/<check>" (run.sh counts these
# lines) and never counts in FAIL; such a check that passes prints "XPASS <case>/<check>" (time to take it out of
# the list) and counts as a pass. Removing the name is all it takes to make it a plain check.
XFAIL_CHECKS="${XFAIL_CHECKS:-}"
xfail_named() { case " $XFAIL_CHECKS " in *" $1 "*) return 0 ;; esac; return 1; }
ok() { PASS=$((PASS+1)); if [ -n "${1:-}" ] && xfail_named "$1"; then echo "XPASS $CASE/$1"; fi; }
no() {
  if xfail_named "$1"; then echo "XFAIL $CASE/$1: ${2:-}"; return; fi
  FAIL=$((FAIL+1)); echo "FAIL $CASE/$1: ${2:-}"
}
# t <name> <expected exit> <expected substring of the output, or ""> -- cmd...
t() {
  local name="$1" ex="$2" sub="$3" out rc; shift 4
  out=$("$@" 2>&1); rc=$?
  out=$(printf '%s' "$out" | tr -d '\r')
  if [ "$rc" = "$ex" ] && { [ -z "$sub" ] || printf '%s' "$out" | grep -qF -- "$sub"; }; then ok "$name"
  else no "$name" "rc=$rc (want $ex) want '$sub' out=$out"; fi
}
# eq <name> <expected> <actual>
eq() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "want '$2' got '$3'"; fi; }
# last <cmd...>: the command's last output line (stdout and stderr), no CR; the command's exit code
last() { local o rc; o=$("$@" 2>&1); rc=$?; printf '%s\n' "$o" | tr -d '\r' | tail -n 1; return $rc; }

# Background processes of the case: started by bg, recorded by their own pid, ended by it at the
# case's end (and on any early exit) - never by name or pattern.
bg() { # bg <out file> -- cmd...: start cmd in the background; its pid in $BGPID
  local out="$1"; shift 2
  "$@" > "$out" 2>&1 &
  BGPID=$!; BG="$BG $BGPID"
}
end_bg() { local p; for p in $BG; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done; BG=; }
done_case() { # the case's last line, which run.sh reads
  end_bg
  echo "$CASE: PASS=$PASS FAIL=$FAIL"
  [ "$FAIL" = 0 ]
}
trap 'end_bg' EXIT
# wait_for <seconds> <cmd...>: run cmd every 0.2 s until it succeeds; 1 when the time is up
wait_for() {
  local n=$(( $1 * 5 )); shift
  while [ "$n" -gt 0 ]; do "$@" >/dev/null 2>&1 && return 0; sleep 0.2; n=$((n-1)); done
  return 1
}

# --- the installers (cases install-*) -----------------------------------------------------------
# They delete folders: a case runs them on a copy of the package in its own folder (mkpkg), always
# with an explicit target.
ROOT="$(cd "$ACC/../.." && pwd)"
skip() { echo "SKIP $CASE/$1: $2"; }
mkpkg() { mkdir -p "$1"; cp -R "$ROOT/bin" "$ROOT/skills" "$ROOT/package.json" "$ROOT/install.sh" "$1/"; }
# link <what it points to> <the link>: a junction on Windows (Git Bash's ln -s copies), else a symlink
link() { node -e 'const [t, l] = process.argv.slice(1); require("fs").symlinkSync(t, l, "junction")' "$1" "$2"; }
is_link() { [ -L "$1" ]; }
gone() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
real_dir() { [ -d "$1" ] && [ ! -L "$1" ]; }
sum() { (cd "$1" && find . | LC_ALL=C sort && find . -type f -exec cksum {} + | LC_ALL=C sort); }

# do_<way> <package> <target>: the three commands that change a skills folder
do_node() { node "$1/bin/lipok.js" install --dir "$2"; }
do_sh() { CLAUDE_SKILLS_DIR="$2" bash "$1/install.sh"; }
do_un() { node "$1/bin/lipok.js" uninstall --dir "$2"; }

# --- stand-ins killed for real (cases kill-recover, restart) ------------------------------------
M="$CASE_DIR/marks"; mkdir -p "$M"
# park <name>: a stand-in reached its kill point - it says so with a marker and waits there (at
# most a minute, so a case that went wrong does not hang); it is killed while it waits
park() { : > "$M/$1"; local n=600; while [ "$n" -gt 0 ]; do sleep 0.1; n=$((n-1)); done; }
marked() { test -e "$M/$1"; }
# killed <check> <pid>: kill a stand-in the case started with bg (its $BGPID) at once, and check
# that the kill is what ended it - its exit status 137 (SIGKILL), on Windows Git Bash too. A
# Git Bash $! is not a Windows pid: H gone is only for pids a process wrote itself.
killed() { local rc; kill -9 "$2" 2>/dev/null; wait "$2" 2>/dev/null; rc=$?; eq "$1" 137 "$rc"; }
# the task's watchers, from `lipok_watch.py list`: the live one's pid of a session, the count line
wpid() { LW list | tr -d '\r' | grep " live pid=" | grep "session=$1 " | sed 's/.* pid=\([0-9]*\) .*/\1/'; }
watchers() { LW list | tr -d '\r' | tail -n 1; }
onelive() { watchers | grep -q "WATCHERS 1 live=1 dead=0"; }
# polled <pid> <n>: that watcher's record counts n polls or more (written with --record-every 1)
polled() { local f; f=$(grep -l "\"pid\": $1," "$LIPOK_HOME"/watchers/*.json 2>/dev/null | head -n 1)
  [ -n "$f" ] && [ "$(H json "$f" counters.polls)" -ge "$2" ]; }

# --- the world ----------------------------------------------------------------------------------
project() { # project <owner/repo>: its profile under LIPOK_HOME
  local d="$LIPOK_HOME/projects/${1%%/*}-${1#*/}"
  mkdir -p "$d"
  cat > "$d/project.json" <<J
{"repo":"$1","main_checkout":"$CASE_DIR/checkout","base_branch":"main","gate":"g",
 "quiet_window_min":30,"author":{"name":"n","email":"e@x"},"progress_window_h":2,"max_attempts":3}
J
}
task_dir() { echo "$LIPOK_HOME/projects/${1%%/*}-${1#*/}/tasks/$2"; }   # task_dir <repo> <t<n>>
# A gate output newer than the fake PR's head commit (tests/fakegh.py: 2026-01-01)
GATE="$CASE_DIR/gate.txt"; printf 'gate ok\nGATE PASS\n' > "$GATE"

# --- the Manager --------------------------------------------------------------------------------
manager_task_new() { LP task-new --repo "$1" --title "$2" --plan "$3" --lanes "$4"; }  # <repo> <title> <checklist> <lanes>
manager_session() { LP task-set --repo "$1" "manager=$2"; }        # <repo> <session id>
manager_deploy() { # <task dir> <lane> <worker session>: the worker's LANE line, its folder set
  mkdir -p "$LIPOK_PROJECTS_DIR/$3"
  LP set "$1/lanes/$2/state.md" "worker=$3" "worker-dir=$LIPOK_PROJECTS_DIR/$3"
}
manager_chunk() { # <task dir> <lane> <K> <brief item line>...: hand out a chunk, then its brief
  local td="$1" lane="$2" k="$3" i; shift 3
  LP chunk "$td/lanes/$lane/state.md" --chunk "$k" || return
  { printf 'CHUNK: %s/L%s/%s\nITEMS:\n' "$(basename "$td")" "$lane" "$k"
    for i in "$@"; do printf -- '- [ ] %s\n' "$i"; done
    printf 'AREA: src/**\n'; } > "$td/chunks/$k/brief.md"
  # the brief comes after `chunk`, as the Manager writes it: its items' hand-out is recorded by
  # the lane's next command (the worker's `item`); then the Manager's GO
  LP set "$td/lanes/$lane/state.md" chunk-status=WORKING
}
manager_line() { LP line "$1/lanes/$2/state.md" "${@:3}"; }      # <task dir> <lane> <TYPE> [<key>]
manager_verify() { # <repo> <task dir> <lane> <pr> <report>: verify-pr --lane against the fake gh
  FAKE_GH_CASE=good LP verify-pr "$4" --repo "$1" --report "$5" --lane "$2/lanes/$3/state.md"
}
manager_book() { FAKE_GH_CASE=merged LP book "$2/lanes/$3/state.md" "$4" --repo "$1"; }  # <repo> <td> <lane> <pr>
manager_arm() { # <repo> <task> <session> <out file>: the task's watcher, in the background
  bg "$4" -- python -I "$SCRIPTS/lipok_watch.py" arm --repo "$1" --task "$2" --session "$3" --every 0.5 --hours 1
}

# --- the worker ---------------------------------------------------------------------------------
worker_item() { LP item "$1/chunks/$2/lane-state.md" --chunk "$2" --slug "$3" --item "$4"; }  # <td> <K> <slug> <line>
worker_set() { local f="$1/chunks/$2/lane-state.md"; shift 2; LP set "$f" "$@"; }            # <td> <K> k=v...

# --- the executor -------------------------------------------------------------------------------
executor_attempt() { LP bump "$1/chunks/$2/lane-state.md"; }                                    # <td> <K>
executor_report() { # <td> <K>: the lane item's report, REVIEWED, at the fake PR's head
  local ls="$1/chunks/$2/lane-state.md" key rep
  key=$(LP get "$ls" key | tr -d '\r'); rep=$(LP get "$ls" report | tr -d '\r')
  mkdir -p "$(dirname "$rep")"
  printf 'STATUS: REVIEWED\nKEY: %s\nBRANCH: feat/x   HEAD: abc1234\nTESTS: run 3, failed 0\nSABOTAGES: caught 1 of 1\nREVIEW: rounds 1, open majors 0\nBOTS: answered 0 of 0\nGATE: %s\n---\nu\n---\nPLAN-NOTE: n\n' "$key" "$GATE" > "$rep"
  echo "$rep"
}
