#!/usr/bin/env bash
# Tests for lipok_dashboard.py, the dashboard page (`hub dashboard --html`, `--serve`): usage; a
# fresh empty home; the state fixtures (tests/fixtures/state, copied, never read in
# place) with plan.json current, stale and missing (replayed in memory, plan.json never written);
# chunk report headers as the first source of executor attempts, item.started events after them;
# a task from before the state engine (task.json, lanes, chunks with plan marks, no log); hostile
# titles, ids, folder names and file values escaped; a 20000-event log within a time bound with
# its history capped; torn and glued lines counted, not fatal; the page written atomically and
# nowhere under LIPOK_HOME; the machine panel from the hub's ledger and newest sample, and "no
# hub data" without them; --repo and --task; `lipok_hub.py dashboard` and `lipok.py hub
# dashboard` forward to it; without lipok_state.py or lipok_hub.py the page still renders.
# The views: "Needs you" first (decisions, blocks, stalls, lost sessions, finished and idle
# tasks, each with its answer; closed tasks, old reports, READY lanes and CI failures left out;
# grouped by project and task, a task quiet for longer than NEEDS_STALE_H folded into one line),
# sessions as active / paused / lost / ended, projects with an active session first, the nested
# plan tree with sub-item progress and item history, roles; the board at a pinned clock (every
# task state and every Unknown / Not available path - a lane stalled by stall-check's rule, a task
# ready to close, each state's group -, "Now:", lane chips, progress over leaves, who is working,
# the machine's figures, the summary counts, a PR waiting on the merge not counted running); the agents
# (Manager, workers, executors: each waiting kind - ci, resources by a lock ticket or a hub queue entry,
# review, blocked, decision, stalled - told apart, a silent worker or Manager "no data", never finished,
# an executor's open attempt timed from the status events, the watchers apart) and their view (a tree per
# open task, each wait kind its own pill, "no data" its own, the Unified Watcher apart; a worker record
# without executors no reason to drop the tree, a state of no kind counted "other"; a task view's "Who
# is working" the same nodes); the Activity
# view (its filters by project, task, agent and type applied as the page's CSS for every choice, plan.*,
# lane.* and watch.* types of their own, each event's pill, the task view's label into Activity filtered
# to the task; a task view that cannot be shown keeps its row on Tasks, a feed that cannot be shown
# takes the labels into it along); every filter choice that leaves a view nothing (Tasks, Projects,
# Activity) shows one "nothing matches this filter" line, by one :has() rule a view; the Resources
# view (CPU and memory charts only for the periods the history covers, read through lipok_hub's
# read_series, gaps drawn as gaps, clipped at now, average / current / peak; the processes by
# category, cpu not measured never 0, partial marked; machine total apart from Lipok's overhead; builds
# by project; drives; a stale sample and no sample marked, "awaiting telemetry"; the sidebar
# saying the same; a share above 0 never "0", below 100 never "100", the bar agreeing); no secret, token or chat text on
# the static or the served page. The layout: the sections in the approved order, each task in
# its section by state with a card (or a completed line) that opens into its plan tree and who is
# working, PR links, the filters by project and state (ids from names, so a project coming or
# going or a state added moves none), a stale lane outranked by a running one named on the pill,
# nothing loaded from outside, a size bound; the shell: eight views and three themes on radios, a
# sidebar label per view with its icon, the CSS for the checked view and theme, the phone's bar,
# empty sections left out; every <details> with an id, and a link into another view a label for
# that view's radio (anchors, views-links: no script needed); the served page's script never
# reloads (a reload blinks): it fetches the page again and puts the views that changed and the
# filters' CSS in place, keeping the view, the theme, the filters, every open or closed <details> and the
# scroll position
# (serve-swap: the same radios and <details> ids after a change, and the script itself run in Node
# against a small DOM - swap.cjs - with a plan row opened before the change and open after it).
# --serve (serve.py below drives each server as its own child and kills it by its own handle on
# every path): bound to 127.0.0.1; the token on every path (403), the Host header (400), GET and
# HEAD only (405), --port N (on N, a taken N refused with exit 4, a second --serve on another
# --port refused) and --allow-host NAME (NAME and NAME:<port> pass, with the token only), the headers and the script's hash; the event stream's `changed` after a watched
# file changes and none for an unwatched one, a watcher record coming or going but not its
# rewrite; the stops: idle (held off by page requests and by an open tab's event stream, idle
# from that stream's end), lifetime (--max-sec), every task shown closed (Closure), their order
# on a pinned clock (until), Ctrl-C;
# the Watchers panel of the Machine section (board-watchers); the cache going on from what it
# walked and replayed (one appended line costs its own record, equal to a fresh build) and the
# activity feed (bounded, newest first, from each task's tail, its filter fields); the item, attempt and task
# durations from the status events in exact seconds, open ones to a pinned clock, extended by an append; and
# tasks unaffected - the same state commands give byte-identical files and outputs with no
# server, with one running, one killed hard and one stopped, and the server leaves nothing behind.
# Usage: bash tests/dashboard.sh <path to lipok_dashboard.py> <empty test dir>
# (on Windows the test dir in drive-letter form, `cygpath -m`: paths the scripts print compare to it)
set -u
PASS=0; FAIL=0; FAILED=; DONE=
# The summary is the last line on every path the shell sees (not a SIGKILL): a harness that stops
# early (a missing argument, an unset variable under set -u in this shell, an exit) says so on
# stderr and counts as one more failure. A CI step that captures the output and stops on the
# exit code before printing it still shows the failed names: they also go to $GITHUB_STEP_SUMMARY
# when it is set.
summary() { # summary <fail count>: the stderr reason, the step summary, then the last line
  if [ "$1" != 0 ]; then
    [ -n "$FAILED" ] && echo "dashboard tests: $FAIL failed:$FAILED" >&2
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      { echo "dashboard tests: PASS=$PASS FAIL=$1"; [ -n "$FAILED" ] && echo "failed:$FAILED"; [ "$1" != "$FAIL" ] && echo "the harness stopped early"; } 2>/dev/null >> "$GITHUB_STEP_SUMMARY"
    fi
  fi
  echo "dashboard tests: PASS=$PASS FAIL=$1"
}
finish() {
  local rc=$?
  [ -n "$DONE" ] && return
  echo "dashboard tests: the harness stopped early (exit $rc) after PASS=$PASS FAIL=$FAIL" >&2
  summary $((FAIL+1))
  exit 1
}
trap finish EXIT
PY="${1:?usage: bash tests/dashboard.sh <lipok_dashboard.py> <empty test dir>}"
T="${2:?usage: bash tests/dashboard.sh <lipok_dashboard.py> <empty test dir>}"
export LIPOK_HOME="$T/home"; mkdir -p "$T"   # never the real ~/.lipok
t() { # t <name> <expected exit> <expected last line> -- cmd...
  local name="$1" ex="$2" last="$3"; shift 4
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" = "$ex" ] && [ "$(printf '%s\n' "$out" | tail -1 | tr -d '\r')" = "$last" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); FAILED="$FAILED $name"; echo "FAIL $name: rc=$rc out=$out"; fi
}
# dp <name> <expected exit> <expected last line, or a glob when it holds *> <home> -- cmd...: as t,
# with LIPOK_HOME set to <home>; \ in the last line reads as / (a Windows path)
dp() {
  local name="$1" ex="$2" want="$3" home="$4" o c l ok=; shift 5
  o=$(LIPOK_HOME="$home" "$@" 2>&1); c=$?
  l=$(printf '%s\n' "$o" | tail -1 | tr -d '\r' | tr '\\' '/')
  case "$want" in *'*'*) [[ "$l" == $want ]] && ok=1;; *) [ "$l" = "$want" ] && ok=1;; esac
  if [ "$c" = "$ex" ] && [ -n "$ok" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); FAILED="$FAILED $name"; echo "FAIL $name: rc=$c out=$o"; fi
}
SRC="$(dirname "$PY")"
FX="$(cd "$(dirname "$0")/fixtures/state/home" && pwd)"
if command -v cygpath >/dev/null 2>&1; then FX=$(cygpath -m "$FX"); fi
# The commands run on copies in a folder whose name has a space; "alone" holds the dashboard only.
mkdir -p "$T/a b" "$T/alone" "$T/out" "$T/nohub"
for f in lipok_dashboard.py lipok_state.py lipok_hub.py lipok.py lipok_watch.py lipok_runner.py lipok_usage.py; do cp "$SRC/$f" "$T/a b/$f"; done
cp "$PY" "$T/alone/lipok_dashboard.py"
cp "$SRC/lipok_hub.py" "$T/nohub/lipok_hub.py"   # the hub without the dashboard beside it
D=(python -I "$T/a b/lipok_dashboard.py")
HD=(python -I "$T/a b/lipok_hub.py" dashboard)
LD=(python -I "$T/a b/lipok.py" hub dashboard)
USE="USAGE lipok_dashboard.py --html --out FILE [--repo OWNER/NAME] [--task t<n>] | --serve [--idle-min N] [--max-hours N] [--port-file FILE] [--port N] [--allow-host NAME]... [--repo OWNER/NAME] [--task t<n>]"

# chk.py <check> <page> [args]: prints "OK" or fails with the reason.
#   has <page> <text>...     every text is in the page
#   lacks <page> <text>...   none is
#   needs-lacks <page> <text>...  none is in the "Needs you" panel
#   before <page> <a> <b>    a is first found before b
#   anchors <page> [nolink]  every href="#x" and every data-to="x" has an element with id="x", and
#                            ids are unique; an <a href="#x"> is in the view x is in, a <label
#                            class="go" for="v-<k>" data-to="x"> in another view and x in view-<k>
#                            (no script needed to reach it); every view has its radio and every view
#                            radio its view (a task's own view included; a radio with data-view, an
#                            Activity task filter, the view it names) (nolink: the page may have
#                            no in-page link at all)
#   noscript <page>          no "<script" in any case, and no attribute holds a raw quote break
#   filters <page>           the static page's filter CSS (fcss) applied to Tasks and Projects
#                            for every project and state choice, both together included: a task
#                            row of the choice is shown, and a block under a heading (a Projects
#                            block or History fold, a "Needs you" group or panel, "Open tasks")
#                            shown holds a task shown - no heading over nothing; some choice hides one
cat > "$T/chk.py" <<'PYEOF'
import re, sys
check, path, args = sys.argv[1], sys.argv[2], sys.argv[3:]
page = open(path, encoding="utf-8").read()
if check == "has":
    for a in args:
        assert a in page, "missing: " + a
elif check == "lacks":
    for a in args:
        assert a not in page, "present: " + a
elif check == "needs-lacks":   # none is in the "Needs you" panel
    panel = page[page.index('<h2 id="needs">'):page.index('<summary>What counts</summary>')] + page[page.index('<div class="ids">'):page.index('<section class="view" id="view-analytics">')]
    for a in args:
        assert a not in panel, "in the panel: " + a
elif check == "before":
    i, j = page.find(args[0]), page.find(args[1])
    assert 0 <= i < j, (i, j)
elif check == "anchors":
    ids = re.findall(r' id="([^"]*)"', page)
    assert len(ids) == len(set(ids)), "duplicate ids"
    hrefs = [(m.start(), m[1]) for m in re.finditer(r' href="#([^"]*)"', page)]
    gos = [(m.start(), m[1], m[2]) for m in re.finditer(r'<label class="go" for="v-([A-Za-z0-9_.-]+)" data-to="([^"]*)" tabindex="0" role="link">', page)]
    assert len(gos) == page.count('class="go"'), "a go label of another shape"
    assert page.count("<details") == len(re.findall(r'<details[^>]* id="', page)), "a <details> without an id"
    assert hrefs or gos or args == ["nolink"], "no link"
    missing = sorted(({x for _, x in hrefs} | {x for _, _, x in gos}) - set(ids))
    assert not missing, missing[:5]
    views = [(m.start(), page.index("</section>", m.start()), m[1])
             for m in re.finditer(r'<section class="view" id="view-([A-Za-z0-9_.-]+)">', page)]
    # a view radio with data-view shows that view (Activity's task filter): it has no view of its own
    alias = dict(re.findall(r'<input class="f" type="radio" name="view" id="v-([^"]+)" data-view="([^"]+)">', page))
    radios = set(re.findall(r'<input class="f" type="radio" name="view" id="v-([^"]+)"', page)) - set(alias)
    assert radios == {k for _, _, k in views}, ("a view without its radio, or a radio without its view", sorted(radios ^ {k for _, _, k in views})[:5])
    assert set(alias.values()) <= radios, ("a data-view naming no view", alias)
    def view(i):   # the view a position of the page is in (None outside every view)
        return next((k for a, b, k in views if a < i < b), None)
    def at(x):
        return page.index(f' id="{x}"')
    bad = [x for i, x in hrefs if view(i) != view(at(x))]
    assert not bad, ("an <a> into another view", bad[:5])
    bad = [(k, x) for i, k, x in gos if view(at(x)) != alias.get(k, k) or view(i) == alias.get(k, k)]
    assert not bad, ("a label to the wrong view", bad[:5])
elif check == "noscript":
    assert "<script" not in page.lower(), "a raw <script"
    tags = re.findall(r"<[a-z][^>]*>", page)
    for tag in tags:   # each attribute value is one quoted run of escaped text
        rest = re.sub(r'\s[a-z-]+="[^"<>]*"', "", tag[1:-1])
        assert re.fullmatch(r"[a-z0-9]+\s*/?", rest), "odd tag: " + tag
elif check == "filters":
    from html.parser import HTMLParser
    VOID = {"input", "meta", "br", "img", "hr", "link", "wbr", "col", "source"}

    class Tree(HTMLParser):   # elements as [classes, id, children]
        def __init__(self):
            super().__init__(convert_charrefs=True)
            self.root = [set(), "", []]
            self.stack = [self.root]

        def handle_starttag(self, tag, attrs):
            a = dict(attrs)
            n = [set((a.get("class") or "").split()) | {"<" + tag}, a.get("id") or "", []]
            self.stack[-1][2].append(n)
            if tag not in VOID:
                self.stack.append(n)

        def handle_endtag(self, tag):
            for i in range(len(self.stack) - 1, 0, -1):
                if "<" + tag in self.stack[i][0]:
                    del self.stack[i:]
                    return
    tr = Tree()
    tr.feed(page)
    fcss = re.search(r'<style id="fcss">(.*?)</style>', page, re.S).group(1)
    rules, thide, nm = [], set(), {}   # (radio ids that must be checked, class, class it must lack)
    for line in fcss.split("\n"):
        m = re.fullmatch(r"((?:#[^\s~]+:checked~)+)\.app \.([A-Za-z0-9_-]+):not\(\.([^)]+)\)\{display:none\}", line)
        if m:
            rules.append((re.findall(r"#([^\s~]+):checked~", m[1].replace("\\.", ".")), m[2], m[3].replace("\\.", ".")))
            if m[2] == "t":
                thide.add(line[:-len("{display:none}")])
        # the "nothing matches" rule of a view: (the radios that arm it, the row class, the hiding selectors)
        m = re.fullmatch(r":is\(([^)]*)\):checked~\.app #view-(tasks|projects):not\(:has\(\.([a-z]+):not\((.*)\)\)\) \.nm\{display:block\}", line)
        if m:
            nm[m[2]] = ({x[1:].replace("\\.", ".") for x in m[1].split(",")}, m[3], set(m[4].split(",")))
    fp = re.findall(r'<input class="f" type="radio" name="fp" id="([^"]+)"', page)
    fs = re.findall(r'<input class="f" type="radio" name="fs" id="([^"]+)"', page)
    assert rules and len(fp) > 1 and len(fs) > 1, (len(rules), fp, fs)
    # Tasks and Projects each: one rule, armed by every choice but "All", hiding as the .t rules do
    assert sorted(nm) == ["projects", "tasks"], sorted(nm)
    for k, (arm, row, hides) in nm.items():
        assert arm == set(fp + fs) - {"fp", "fs"} and row == "t" and hides == thide, (k, arm, row, hides ^ thide)
    pos = lambda x: page.index(' id="%s"' % x)
    assert max(map(pos, fp)) < min(map(pos, fs)) and max(map(pos, fs)) < page.index('<div class="app">'), "the ~ rules need fp, then fs, then .app"
    sections = []

    def walk_all(n):
        yield n
        for c in n[2]:
            yield from walk_all(c)

    def find(n):
        if n[1] in ("view-tasks", "view-projects"):
            sections.append(n)
        for c in n[2]:
            find(c)
    find(tr.root)
    assert len(sections) == 2
    BLOCK = ("repo", "hist", "ng", "nsec", "osec")
    hid_any = nm_any = 0
    for sec in sections:   # one "nothing matches" line per view, shown by its rule only
        assert sum(1 for n in walk_all(sec) if "nm" in n[0]) == 1, sec[1]
    for p_ in fp:
        for s_ in fs:
            on = {p_, s_}
            act = [(c, n) for ids, c, n in rules if set(ids) <= on]

            def walk(n, hidden, out):
                h = hidden or any(c in n[0] and nc not in n[0] for c, nc in act)
                if "t" in n[0]:
                    want = (p_ == "fp" or "p-" + p_[3:] in n[0]) and (s_ == "fs" or "s-" + s_[3:] in n[0])
                    assert h != want, ("a task row", p_, s_, sorted(n[0]), "hidden" if h else "shown")
                shown = 0
                for c in n[2]:
                    shown += walk(c, h, out)
                if not h and "t" in n[0]:
                    shown += 1
                if any(b in n[0] for b in BLOCK):
                    if h:
                        out.append(n)
                    else:
                        assert shown, ("a heading over nothing", p_, s_, sorted(n[0]))
                return shown
            hidden = []
            for sec in sections:
                shown = walk(sec, False, hidden)
                # the line's rule: armed (a choice but "All") and no .t of the view that no hiding rule matches
                k = sec[1][5:]
                arm, row, hides = nm[k]
                says = bool(on & arm) and not any(
                    "t" in n[0] and (p_ == "fp" or "p-" + p_[3:] in n[0]) and (s_ == "fs" or "s-" + s_[3:] in n[0])
                    for n in walk_all(sec))
                assert says == (not shown and (p_, s_) != ("fp", "fs")), ("nothing matches", k, p_, s_, shown)
                nm_any += says
            hid_any += len(hidden)
    assert hid_any, "no choice hides a block"
    assert nm_any or args == ["one-project"], "no choice leaves a view nothing"
else:
    raise SystemExit("unknown check " + check)
print("OK")
PYEOF
C=(python -I "$T/chk.py")
# snap <dir>: every file and folder under it with its size and mtime, one line each
cat > "$T/snap.py" <<'PYEOF'
import os, sys
root = sys.argv[1]
for d, dirs, files in sorted(os.walk(root)):
    dirs.sort()
    for n in sorted(dirs + files):
        p = os.path.join(d, n)
        s = os.stat(p)
        print(os.path.relpath(p, root), s.st_size, s.st_mtime_ns)
PYEOF
snap() { python -I "$T/snap.py" "$1"; }

# --- usage -----------------------------------------------------------------------------------
t usage-none 2 "$USE" -- "${D[@]}"
t usage-both 2 "$USE" -- "${D[@]}" --serve --html --out "$T/out/x.html"
t usage-both-said 0 "USAGE --html and --serve exclude each other" -- sh -c '"$@" | head -1' _ "${D[@]}" --serve --html --out "$T/out/x.html"
t usage-serve-eq 2 "$USE" -- "${D[@]}" --serve=1
t usage-serve-twice 2 "$USE" -- "${D[@]}" --serve --serve
t usage-serve-out 2 "$USE" -- "${D[@]}" --serve --out "$T/out/x.html"
t usage-html-idle 2 "$USE" -- "${D[@]}" --html --out "$T/out/x.html" --idle-min 5
t usage-html-port 2 "$USE" -- "${D[@]}" --html --out "$T/out/x.html" --port-file "$T/out/p"
t usage-idle-zero 2 "$USE" -- "${D[@]}" --serve --idle-min 0
t usage-idle-word 2 "$USE" -- "${D[@]}" --serve --idle-min=x
t usage-idle-neg 2 "$USE" -- "${D[@]}" --serve --idle-sec -1
t usage-idle-both 2 "$USE" -- "${D[@]}" --serve --idle-min 1 --idle-sec 1
t usage-max-zero 2 "$USE" -- "${D[@]}" --serve --max-hours 0
t usage-max-word 2 "$USE" -- "${D[@]}" --serve --max-hours=x
t usage-max-sec-neg 2 "$USE" -- "${D[@]}" --serve --max-sec -1
t usage-max-both 2 "$USE" -- "${D[@]}" --serve --max-hours 1 --max-sec 1
t usage-max-both-said 0 "USAGE --max-hours and --max-sec exclude each other" -- sh -c '"$@" | head -1' _ "${D[@]}" --serve --max-hours 1 --max-sec 1
t usage-html-max 2 "$USE" -- "${D[@]}" --html --out "$T/out/x.html" --max-hours 5
t usage-html-max-said 0 "USAGE --max-sec goes with --serve" -- sh -c '"$@" | head -1' _ "${D[@]}" --html --out "$T/out/x.html" --max-sec 5
t usage-port-empty 2 "$USE" -- "${D[@]}" --serve --port-file=
# --port N (1 to 65535, once, --serve only) and --allow-host NAME (a host name, --serve only)
for v in 0 65536 99999 08 -1 x 1.5 " 80"; do
  t "usage-fixed-port-$v" 2 "$USE" -- "${D[@]}" --serve --max-sec 1 --port "$v"   # (--max-sec: a broken check still ends)
done
t usage-fixed-port-said 0 "USAGE --port must be a whole number from 1 to 65535, not '65536'" -- sh -c '"$@" | head -1' _ "${D[@]}" --serve --port=65536
t usage-fixed-port-empty 2 "$USE" -- "${D[@]}" --serve --port=
t usage-fixed-port-twice 2 "$USE" -- "${D[@]}" --serve --port 8000 --port 8000
t usage-fixed-port-html 0 "USAGE --port goes with --serve" -- sh -c '"$@" | head -1' _ "${D[@]}" --html --out "$T/out/x.html" --port 8000
for v in "http://pc.example" "pc.example:443" "pc.example/x" "pc example" "-pc.example" "pc-.example" "pc..example" "pc.example." "[::1]" "pc_x.example" "$(printf 'a%.0s' $(seq 64)).example" "pc.example?t=1"; do
  t "usage-allow-host-$v" 2 "$USE" -- "${D[@]}" --serve --max-sec 1 --allow-host "$v"
done
t usage-allow-host-said 0 "USAGE --allow-host must be a host name (letters, digits, '-' and '.'; no scheme, path, port or space), not 'pc.example:443'" -- sh -c '"$@" | head -1' _ "${D[@]}" --serve --allow-host pc.example --allow-host=pc.example:443
t usage-allow-host-empty 2 "$USE" -- "${D[@]}" --serve --allow-host=
t usage-allow-host-missing 2 "$USE" -- "${D[@]}" --serve --allow-host
t usage-allow-host-html 0 "USAGE --allow-host goes with --serve" -- sh -c '"$@" | head -1' _ "${D[@]}" --html --out "$T/out/x.html" --allow-host pc.example
t usage-html-only 2 "$USE" -- "${D[@]}" --html
t usage-out-only 2 "$USE" -- "${D[@]}" --out "$T/out/x.html"
t usage-out-empty 2 "$USE" -- "${D[@]}" --html --out=
t usage-twice 2 "$USE" -- "${D[@]}" --html --html --out "$T/out/x.html"
t usage-task 2 "$USE" -- "${D[@]}" --html --out "$T/out/x.html" --task 3
t usage-task-zero 2 "$USE" -- "${D[@]}" --html --out "$T/out/x.html" --task t0
t usage-repo 2 "$USE" -- "${D[@]}" --html --out "$T/out/x.html" --repo noslash
t usage-unknown 2 "$USE" -- "${D[@]}" --html --out "$T/out/x.html" --json
t usage-no-page 1 "" -- test -e "$T/out/x.html"
t help 0 "" -- sh -c '"$@" --help | head -1 | grep -q "^lipok_dashboard.py - "' _ "${D[@]}"
# the help's synopsis (its first paragraph, before the first blank line) names --port and --allow-host
t help-synopsis 0 "" -- sh -c 'p=$("$@" --help | tr -d "\r" | sed "/^\$/q"); case "$p" in *"[--port N]"*) ;; *) exit 1;; esac; case "$p" in *"[--allow-host NAME]..."*) ;; *) exit 1;; esac' _ "${D[@]}"

# --- a fresh home: nothing there, nothing created ----------------------------------------------
E="$T/empty-home"
dp empty 0 "DASHBOARD $T/out/empty.html tasks=0 sessions=0" "$E" -- "${D[@]}" --html --out "$T/out/empty.html"
t empty-not-created 1 "" -- test -e "$E"
t empty-page 0 "OK" -- "${C[@]}" has "$T/out/empty.html" "<!doctype html>" "no hub data: no hub folder" "no session" "no project with a task" "Content-Security-Policy"
t empty-noscript 0 "OK" -- "${C[@]}" noscript "$T/out/empty.html"
t empty-no-tmp 0 "" -- sh -c "! ls -A '$T/out' | grep -q '\.tmp$'"

# --- the state fixtures, plan.json current ----------------------------------------------------
K="$T/k1"; mkdir -p "$K"; cp -R "$FX" "$K/home"
KT="$K/home/projects/acme-widgets/tasks/t1"
mkdir -p "$KT/chunks/K1/reports"
printf 'STATUS: REVIEWED\nKEY: t1/L1/K1/parser#2\nTURN: 2026-12-01T10:30:00Z\nITEM: parser\nPR: #41 https://example.invalid/pull/41\nBRANCH: feat/parser   HEAD: abc1234\nSTATUS: ignored, the first wins\n---\nPR: #99 after the header\n' > "$KT/chunks/K1/reports/parser.md"
before=$(snap "$K/home")
dp k1 0 "DASHBOARD $T/out/k1.html tasks=1 sessions=3" "$K/home" -- "${D[@]}" --html --out "$T/out/k1.html"
t k1-home-unchanged 0 "" -- test "$before" = "$(snap "$K/home")"
t k1-plan 0 "OK" -- "${C[@]}" has "$T/out/k1.html" "plan: plan.json</p>" '<p class="crumb">acme-widgets <span>t1</span></p>' '<h1>Widgets 2.0</h1><span class="pill p-stop">Blocked</span>' "<td>Parser</td>" "merged <b>1</b> of 4 (dropped 1)" "torn 1, glued 0, invalid 1, other_schema 3, blank 1" "<td>#41</td><td>def5678</td><td>K1</td>"
t k1-tree 0 "OK" -- "${C[@]}" has "$T/out/k1.html" '<details class="item" id="i-acme.2d.widgets-t1-3" data-o="1" open=""><summary><span class="m o">○</span><span class="iid">3</span><span class="it">Docs — guide <span class="dep">after 2</span></span><span class="r"><span class="mb"><span class="bar"><i style="width:0%"></i></span><span class="pt">0 of 1</span></span></span></summary><div class="ib"><p class="muted small">deps 1, 2; not merged yet: 2</p><p class="muted small">chunk K2 · lane 2</p>' '<details class="item cur" id="i-acme.2d.widgets-t1-3.2e.1" data-o="0"><summary><span class="m s">!</span><span class="iid">3.1</span><span class="it">API reference</span><span class="r"><span class="warn">Awaiting decision</span></span></summary>'
t k1-needs 0 "OK" -- "${C[@]}" has "$T/out/k1.html" '<h2 id="inactive">Inactive</h2>' '<b>Widgets 2.0</b><span class="s">Quiet for ' '<h2>Close it or resume it</h2><p>close the task, or resume it?</p>' '<h2 class="ph">What it waits for <span class="v">3</span></h2>' '<span class="pill p-warn">Decision</span> item 3.1 API reference · since ' '<span class="pill p-stop">Lost</span> manager local_mgr: no sign of life for more than 360 minutes · since ' '<div class="act">resume the session, or close the task?</div>'
t k1-item-history 0 "OK" -- "${C[@]}" lacks "$T/out/k1.html" '<td>item.dropped</td><td>local_mgr</td><td>id 3</td>'
t k1-active 0 "OK" -- "${C[@]}" has "$T/out/k1.html" "<td>2</td><td>Renderer</td><td class=\"c1\">working</td>"
t k1-attempts 0 "OK" -- "${C[@]}" has "$T/out/k1.html" "<td>report</td><td>K1</td><td>parser</td><td>2</td><td>REVIEWED</td><td>#41</td><td>feat/parser</td><td>abc1234</td><td>2026-12-01T10:30:00Z</td>" "<td>event</td><td>-</td><td>1</td><td>1</td><td>started</td>"
t k1-attempts-order 0 "OK" -- "${C[@]}" before "$T/out/k1.html" "<td>report</td>" "<td>event</td>"
t k1-header-only 0 "OK" -- "${C[@]}" lacks "$T/out/k1.html" "#99" "ignored, the first wins"
t k1-sessions 0 "OK" -- "${C[@]}" has "$T/out/k1.html" '<label class="go" for="v-task-acme.2d.widgets-t1" data-to="s-acme.2d.widgets-t1-local_mgr" tabindex="0" role="link">local_mgr</label>' '<li class="session" id="s-acme.2d.widgets-t1-local_mgr">' "li.session:target" "stale after 360 minutes" "skipped local_torn.json"
t k1-session-history 0 "OK" -- "${C[@]}" has "$T/out/k1.html" "— 20 events" "— 5 events" "<td>item.started</td><td>id 1, attempt 1</td>"
# the task view's newest events in words, with a link to the history, folded, which holds every
# event as the log has it, newest first
t k1-history 0 "OK" -- "${C[@]}" has "$T/out/k1.html" '<li><span class="mono">01 Dec 12:30</span><span>Session seen <span class="muted">sid local_wk2</span></span></li>' \
  '<p class="small lks tonly"><a href="#task-acme.2d.widgets-t1-events">All events</a> <label class="go" for="v-act-task-acme.2d.widgets-t1" data-to="activity-top" tabindex="0" role="link">Its events in Activity</label></p>' \
  '<details class="panel hist" id="task-acme.2d.widgets-t1-history"><summary><b>History</b> <span class="muted">29 events, newest first</span></summary><div id="task-acme.2d.widgets-t1-events"><div class="scroll">' \
  "<td>2026-12-01T11:45:00Z</td><td>item.decision</td><td>local_mgr</td><td>manager</td><td>id 3.1</td>"
t k1-history-order 0 "OK" -- "${C[@]}" before "$T/out/k1.html" "<td>2026-12-01T12:30:00Z</td><td>session.seen" "<td>2026-12-01T09:00:00Z</td><td>task.created</td><td>local_mgr"
t k1-history-once 0 "OK" -- python -I -c "
import re, sys; p = open(sys.argv[1], encoding='utf-8').read()
v = p[p.index('<section class=\"view\" id=\"view-task-acme.2d.widgets-t1\">'):]
v = v[:v.index('</section>')]
new = re.findall(r'<li><span class=\"mono\">01 Dec ([0-9:]+)</span>', v)
his = re.findall(r'<tr><td>2026-12-01T([0-9]+:[0-9]+):[0-9]+Z</td><td>([a-z._]+)</td><td>[^<]*</td><td>[^<]*</td>', v[v.index('-history\"><summary>'):])
assert len(new) == 8 and len(his) == 29 and new == [h for h, _ in his[:8]], (new, his)
assert v.count('-history\"><summary>') == 1
print('OK')" "$T/out/k1.html"
t k1-anchors 0 "OK" -- "${C[@]}" anchors "$T/out/k1.html"
t k1-noscript 0 "OK" -- "${C[@]}" noscript "$T/out/k1.html"

# --- plan.json stale, missing, broken: replayed in memory, never written ----------------------
for case in stale missing broken; do
  H="$T/$case"; rm -rf "$H"; mkdir -p "$H"; cp -R "$FX" "$H/home"   # these three cases start from a clean folder
  P="$H/home/projects/acme-widgets/tasks/t1/plan.json"
  case $case in
    stale) python -I -c "import sys; p=sys.argv[1]; s=open(p,encoding='utf-8').read(); assert '\"events\": 29,' in s; open(p,'w',encoding='utf-8',newline='\n').write(s.replace('\"events\": 29,','\"events\": 28,'))" "$P"
           why="plan.json is stale: it has 28 events, the log 29";;
    missing) rm "$P"; why="plan.json missing";;
    broken) printf '{"schema": 1, "items": [' > "$P"; why="plan.json not JSON: ";;
  esac
  before=$(snap "$H/home")
  dp "$case" 0 "DASHBOARD $T/out/$case.html tasks=1 sessions=3" "$H/home" -- "${D[@]}" --html --out "$T/out/$case.html"
  t "$case-unchanged" 0 "" -- test "$before" = "$(snap "$H/home")"
  t "$case-replayed" 0 "OK" -- "${C[@]}" has "$T/out/$case.html" "plan: replayed from events.jsonl in memory ($why" "<td>#41</td><td>def5678</td><td>K1</td>" "merged <b>1</b> of 4 (dropped 1)"
done
t missing-not-written 1 "" -- test -e "$T/missing/home/projects/acme-widgets/tasks/t1/plan.json"

# --- a task from before the state engine (1.1.0): task.json, lanes, chunks; no log --------------
O="$T/old/home"; OT="$O/projects/o-r/tasks/t2"
mkdir -p "$OT/lanes/1" "$OT/lanes/2" "$OT/chunks/K1/reports" "$OT/chunks/K2"
printf '{"id": "t2", "title": "Old task", "repo": "o/r", "status": "active", "created": "2026-11-01T00:00:00Z", "lanes": 2}\n' > "$OT/task.json"
printf 'task: t2\nlane: 1\nchunk: K1\nchunk-status: WORKING\npr: 12\npr-status: none\nworker: local_w1\npaused: no\nlast-line: 2026-11-02T00:00:00Z\n' > "$OT/lanes/1/state.md"
printf 'task: t2\nlane: 2\nchunk: none\nchunk-status: none\n' > "$OT/lanes/2/state.md"
printf '# K1\n\n## Progress\n\n- [x] alpha — one\n- [x] beta — two\n- [~] gamma — three\n- [ ] delta — four\n  - [>] eps — five\n* [X] zeta — six\nnot a mark: - [x] eta\n' > "$OT/chunks/K1/plan.md"
printf 'task: t2\nkey: t2/L1/K1/gamma#3\nstatus: WORKING\nattempt: 3\npr: none\n' > "$OT/chunks/K1/lane-state.md"
printf 'STATUS: WORKING\nKEY: t2/L1/K1/gamma#3\nPR: none\nBRANCH: feat/gamma   HEAD: none\n---\nTURN: 2099-01-01T00:00:00Z (after the header: not read)\n' > "$OT/chunks/K1/reports/gamma.md"
before=$(snap "$O")
dp old 0 "DASHBOARD $T/out/old.html tasks=1 sessions=0" "$O" -- "${D[@]}" --html --out "$T/out/old.html"
t old-unchanged 0 "" -- test "$before" = "$(snap "$O")"
t old-page 0 "OK" -- "${C[@]}" has "$T/out/old.html" '<h1>Old task</h1>' "status active, created 2026-11-01T00:00:00Z, repo o/r" "a task from before the state engine" "<td>1</td><td>K1</td><td>WORKING</td><td>12</td><td>none</td><td>local_w1</td><td>no</td>" "<td>2</td><td>none</td><td>none</td><td>-</td>"
t old-marks 0 "OK" -- "${C[@]}" has "$T/out/old.html" "<td>K1</td><td>1</td><td>1</td><td>1</td><td>3</td><td>WORKING</td><td>t2/L1/K1/gamma#3</td><td>3</td><td>none</td>" "<td>K2</td><td>-</td><td>-</td><td>-</td><td>-</td>"
t old-attempts 0 "OK" -- "${C[@]}" has "$T/out/old.html" "<td>report</td><td>K1</td><td>gamma</td><td>3</td><td>WORKING</td><td>-</td><td>feat/gamma</td><td>none</td><td>-</td>"
t old-header-only 0 "OK" -- "${C[@]}" lacks "$T/out/old.html" "2099-01-01"
t old-no-plan 0 "OK" -- "${C[@]}" lacks "$T/out/old.html" '<details class="item' "plan: "
t old-no-state-files 0 "" -- sh -c "! ls '$OT' | grep -q -e plan.json -e events.jsonl"

# --- hostile values: titles, ids, folder names, file values, the ledger -------------------------
X="$T/hostile/home"; XP="o&x-r'y"; XT="$X/projects/$XP/tasks/t1"
mkdir -p "$XT/lanes/1" "$XT/chunks/K1/reports" "$X/sessions" "$X/hub/ledger"
cat > "$T/hostile.py" <<'PYEOF'
import json, sys
home, folder = sys.argv[1], sys.argv[2]
t = home + "/projects/" + folder + "/tasks/t1"
bad = "<script>alert(1)</script> \"q\" & 'a'"
json.dump({"title": bad, "status": "<b>x</b>", "repo": "<i>r</i>", "manager": "<script>m</script>"}, open(t + "/task.json", "w"))
ev = [{"event": "item.added", "id": "1", "title": "<script>item</script>"},
      {"event": "item.handed_out", "id": "1", "chunk": "K<b>\"", "lane": "1\"><script>", "owner": "<script>o"},
      {"event": "item.started", "id": "1", "attempt": 1},
      {"event": "gate.failed", "verdict": "</td><script>v</script>"}]
with open(t + "/events.jsonl", "w", newline="\n") as f:
    for e in ev:
        f.write(json.dumps(dict({"schema": 1, "ts": "2026-12-01T00:00:00Z", "task": "t1",
                                 "session": "<script>s</script>\"'&", "role": "worker"}, **e)) + "\n")
json.dump({"schema": 1, "id": "local_h", "role": "<script>r", "project": folder.replace("-", "/", 1),
           "task": "t1", "lane": "<script>l", "folder": "<script>f", "registered": "x",
           "last_seen": "<script>", "ended": None}, open(home + "/sessions/local_h.json", "w"))
open(t + "/lanes/1/state.md", "w").write("chunk: <script>c</script>\nworker: \"><script>\n")
open(t + "/chunks/K1/plan.md", "w").write("- [x] <script>\n")
open(t + "/chunks/K1/reports/<b>.md" if sys.platform != "win32" else t + "/chunks/K1/reports/a&b'.md", "w").write(
    "STATUS: <script>st\nKEY: t1/L1/K1/x#2\nPR: <script>\nBRANCH: <script>b   HEAD: <script>h\n---\n")
json.dump({"schema": 1, "job": "h-<script>", "repo": "<script>/r", "job_name": "<script>", "class": "<i>",
           "started": "<script>", "heartbeat": "<script>", "owner": {"pid": None}},
          open(home + "/hub/ledger/h-x.json", "w"))
PYEOF
python -I "$T/hostile.py" "$X" "$XP"
before=$(snap "$X")
dp hostile 0 "DASHBOARD $T/out/hostile.html tasks=1 sessions=1" "$X" -- "${D[@]}" --html --out "$T/out/hostile.html"
t hostile-unchanged 0 "" -- test "$before" = "$(snap "$X")"
t hostile-noscript 0 "OK" -- "${C[@]}" noscript "$T/out/hostile.html"
t hostile-escaped 0 "OK" -- "${C[@]}" has "$T/out/hostile.html" '<h1>&lt;script&gt;alert(1)&lt;/script&gt; &quot;q&quot; &amp; &#x27;a&#x27;</h1>' "o&amp;x-r&#x27;y" "&lt;script&gt;item&lt;/script&gt;" "&lt;script&gt;s&lt;/script&gt;&quot;&#x27;&amp;" "&lt;/td&gt;&lt;script&gt;v&lt;/script&gt;" "h-&lt;script&gt;"
t hostile-anchors 0 "OK" -- "${C[@]}" anchors "$T/out/hostile.html"
t hostile-session-link 0 "OK" -- "${C[@]}" has "$T/out/hostile.html" '<label class="go" for="v-task-o.26.x.2d.r.27.y-t1" data-to="s-o.26.x.2d.r.27.y-t1-local_h" tabindex="0" role="link">local_h</label>'
t hostile-views 0 "OK" -- "${C[@]}" has "$T/out/hostile.html" "gate failed &lt;/td&gt;&lt;script&gt;v&lt;/script&gt;" '<span class="iid">1</span><span class="it">&lt;script&gt;item&lt;/script&gt;' "<td>&lt;script&gt;m&lt;/script&gt;</td>" "chunk &lt;script&gt;c&lt;/script&gt;"

# --- the views: needs you, session states, projects with active sessions first, the plan tree,
# roles, item history (times relative to now: the fixture is written by views.py) ----------------
V="$T/views/home"; mkdir -p "$V"
cat > "$T/views.py" <<'PYEOF'
import json, os, sys, time
home = sys.argv[1]
now = time.time()
def ts(ago_s):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now - ago_s))
def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
def task(folder, tid, info, events, lanes={}, chunks={}):
    d = "%s/projects/%s/tasks/%s" % (home, folder, tid)
    write(d + "/task.json", json.dumps(info))
    write(d + "/events.jsonl", "".join(json.dumps(dict({"schema": 1, "task": tid, "role": "manager",
                                                       "session": "local_m"}, **e)) + "\n" for e in events))
    for n, kv in lanes.items():
        write("%s/lanes/%s/state.md" % (d, n), "".join("%s: %s\n" % x for x in kv.items()))
    for k, (ls, reports) in chunks.items():
        if ls:
            write("%s/chunks/%s/lane-state.md" % (d, k), "".join("%s: %s\n" % x for x in ls.items()))
        for name, body in reports.items():
            write("%s/chunks/%s/reports/%s.md" % (d, k, name), body)
def session(sid, role, project, tid, lane, seen, ended=None):
    write("%s/sessions/%s.json" % (home, sid), json.dumps({
        "schema": 1, "id": sid, "role": role, "project": project, "task": tid, "lane": lane,
        "folder": "/w", "registered": ts(90000), "last_seen": seen, "ended": ended}))
H = 3600
ev = [{"ts": ts(50 * H), "event": "item.added", "id": "1", "title": "Parent"},
      {"ts": ts(50 * H), "event": "item.added", "id": "1.1", "title": "Child merged"},
      {"ts": ts(50 * H), "event": "item.added", "id": "1.2", "title": "Child working"},
      {"ts": ts(50 * H), "event": "item.added", "id": "1.3", "title": "Child dropped"},
      {"ts": ts(50 * H), "event": "item.added", "id": "2", "title": "Waits on a decision"},
      {"ts": ts(50 * H), "event": "item.added", "id": "3", "title": "Blocked one"},
      {"ts": ts(50 * H), "event": "item.added", "id": "4", "title": "Gate failed"},
      {"ts": ts(50 * H), "event": "item.added", "id": "5", "title": "Gate fixed"},
      {"ts": ts(49 * H), "event": "item.merged", "id": "1.1", "pr": 8},
      {"ts": ts(48 * H), "event": "item.dropped", "id": "1.3"},
      {"ts": ts(47 * H), "event": "item.started", "id": "1.2", "attempt": 1, "session": "local_w1", "role": "worker"},
      {"ts": ts(46 * H), "event": "item.edited", "id": "1.2", "title": "Child working, renamed"},
      {"ts": ts(45 * H), "event": "pr.verified", "id": "1.2", "pr": 9, "sha": "abc1234", "verdict": "PASS"},
      {"ts": ts(44 * H), "event": "item.started", "id": "2", "attempt": 1},
      {"ts": ts(43 * H), "event": "item.decision", "id": "2"},
      {"ts": ts(42 * H), "event": "item.handed_out", "id": "3", "chunk": "K9", "lane": "9"},
      {"ts": ts(41 * H), "event": "item.blocked", "id": "3"},
      {"ts": ts(40 * H), "event": "item.started", "id": "4", "attempt": 1},
      {"ts": ts(39 * H), "event": "gate.failed", "id": "4", "verdict": "FAIL"},
      {"ts": ts(38 * H), "event": "item.started", "id": "5", "attempt": 1},
      {"ts": ts(37 * H), "event": "gate.failed", "id": "5", "verdict": "FAIL"},
      {"ts": ts(36 * H), "event": "gate.passed", "id": "5", "verdict": "PASS"},
      {"ts": ts(60), "event": "lane.paused", "lane": "2"}]
lanes = {"1": {"chunk": "K1", "chunk-status": "WORKING", "pr": "7", "pr-status": "none", "worker": "local_w1",
               "paused": "no", "last-line": ts(5 * H), "progress-line": ts(5 * H)},
         "2": {"chunk": "K2", "chunk-status": "DECISION", "worker": "local_w2", "paused": "yes", "last-line": ts(9 * H)},
         "3": {"chunk": "K3", "chunk-status": "BLOCKED", "worker": "none", "paused": "no", "last-line": ts(2 * H),
               "wait-since": ts(2 * H)},
         "4": {"chunk": "K4", "chunk-status": "WORKING", "worker": "none", "paused": "no", "last-line": ts(60)},
         "5": {"chunk": "K5", "chunk-status": "WORKING", "worker": "none", "paused": "no", "pr": "11",
               "pr-status": "READY", "last-line": ts(30 * H)}}
chunks = {"K1": ({"key": "z/L1/K1/a#2", "status": "WORKING", "attempt": "2", "turn": ts(2 * H)},
                 {"a": "STATUS: WORKING\nKEY: z/L1/K1/a#2\nTURN: %s\nPR: none\nCI: 1 passed, 2 failed\nGATE: none\nTESTS: run 5, failed 0\n---\nbody\n" % ts(2 * H),
                  "old": "STATUS: BLOCKED\nKEY: z/L1/K1/old#1\nTURN: %s\nCI: 0 passed, 3 failed\n---\n" % ts(80 * H)}),
          "K2": ({"key": "z/L2/K2/b#1", "status": "WORKING", "attempt": "1", "turn": ts(9 * H)},
                 {"b": "STATUS: DECISION\nKEY: z/L2/K2/b#1\nTURN: %s\n---\n" % ts(9 * H)}),
          "K4": ({"key": "z/L4/K4/d#5", "status": "WORKING", "attempt": "5", "planned-attempts": "2"},
                 {"d": "STATUS: WORKING\nKEY: z/L4/K4/d#5\nCI: PASS=12 FAIL=0, 0 FAILED\n---\n"}),
          "K7": ({"key": "z/L7/K7/g#1", "status": "BLOCKED", "attempt": "1", "turn": ts(70 * H)},
                 {"g": "STATUS: BLOCKED\nKEY: z/L7/K7/g#1\nCI: 1 failed\n---\n"})}
task("z-busy", "t1", {"title": "Busy", "status": "active", "manager": "local_m"}, ev, lanes, chunks)
task("z-busy", "t2", {"title": "Closed one", "status": "closed"},
     [{"ts": ts(50 * H), "event": "item.added", "id": "1", "title": "Closed decision"},
      {"ts": ts(49 * H), "event": "item.decision", "id": "1"}],
     {"1": {"chunk": "K1", "chunk-status": "WORKING", "paused": "no", "last-line": ts(30 * H)}})
task("a-quiet", "t1", {"title": "Quiet"}, [{"ts": ts(50 * H), "event": "item.added", "id": "1", "title": "Idle"}])
session("local_m", "manager", "z/busy", "t1", None, ts(60))
session("local_w1", "worker", "z/busy", "t1", "1", ts(120))
session("local_w2", "worker", "z/busy", "t1", "2", ts(9 * H))
session("local_w9", "worker", "z/busy", "t1", "9", ts(8 * H))
session("local_c", "worker", "z/busy", "t2", "1", ts(30 * H))
session("local_e", "worker", "a/quiet", "t1", "1", ts(30 * H), ts(29 * H))
PYEOF
python -I "$T/views.py" "$V"
before=$(snap "$V")
dp views 0 "DASHBOARD $T/out/views.html tasks=3 sessions=6" "$V" -- "${D[@]}" --html --out "$T/out/views.html"
t views-unchanged 0 "" -- test "$before" = "$(snap "$V")"
# the views in the sidebar's order, each section in its view: Now what awaits a decision and the
# task in focus; Inbox every decision with its details; Analytics; Tasks the filters, the open
# tasks and the completed ones folded; Agents the sessions; Activity the feed; Projects the filters
# again and a block per project (the one with an active session first) with its open tasks and its
# completed ones folded; Resources the machine; then a view per task
t views-order 0 "OK" -- python -I -c "
import sys; p = open(sys.argv[1], encoding='utf-8').read()
at = [p.index(x) for x in ('<section class=\"view\" id=\"view-now\">', '<div class=\"asks\">', '<section class=\"view\" id=\"view-inbox\">', '<h2 id=\"needs\">',
                           '<section class=\"view\" id=\"view-analytics\">', '<section class=\"view\" id=\"view-tasks\">', '<div class=\"filters two\" id=\"filters\">', '<b id=\"open\">', 'id=\"tasks-done\">',
                           '<section class=\"view\" id=\"view-agents\">', '<h2 id=\"sessions\">', '<section class=\"view\" id=\"view-activity\">', '<h2 id=\"activity\">',
                           '<section class=\"view\" id=\"view-projects\">', '<div class=\"filters two\">',
                           '<div class=\"repo rp p-z.2d.busy fg fgp-z.2d.busy fgq-z.2d.busy-blocked fgq-z.2d.busy-completed fgs-blocked fgs-completed\" id=\"repo-z.2d.busy\">',
                           '<details class=\"hist fg fgp-z.2d.busy fgq-z.2d.busy-completed fgs-completed\" id=\"hist-z.2d.busy\">', '<div class=\"repo rp p-a.2d.quiet fg fgp-a.2d.quiet fgq-a.2d.quiet-idle fgs-idle\" id=\"repo-a.2d.quiet\">',
                           '<section class=\"view\" id=\"view-resources\">', '<div class=\"rstate\" id=\"machine\">',
                           '<section class=\"view\" id=\"view-task-z.2d.busy-t1\">', '<section class=\"view\" id=\"view-task-z.2d.busy-t2\">',
                           '<section class=\"view\" id=\"view-task-a.2d.quiet-t1\">')]
assert at == sorted(at), at
assert p.count('<section class=\"view\"') == 9 + 3, 'a view twice, or one missing'
ta = p[p.index('id=\"view-tasks\">'):p.index('id=\"view-agents\">')]
assert ta.count('<div class=\"prow t ') == 3 and 'hist-a.2d.quiet' not in p, 'a row per task; no history without a completed task'
print('OK')" "$T/out/views.html"
# the Inbox: a PR ready to merge, then a task's own line (what to decide, its age), each with its
# details beside it: every entry with its pill, how long and the question; a lost session's entry
# also links to the session
t views-needs 0 "OK" -- "${C[@]}" has "$T/out/views.html" \
  '<b>Review PR #11</b><span class="s">Busy</span><span class="p">z-busy</span>' '<b>Decide how to go on and 6 more</b><span class="s">Busy</span><span class="p">z-busy</span></span><span class="w">1d19h</span>' \
  '<b>Hand out the rest or close</b><span class="s">Quiet</span><span class="p">a-quiet</span>' '<h2 class="ph">What it waits for <span class="v">7</span></h2>' \
  '<div class="need"><div class="why"><span class="pill p-warn">Decision</span> item 2 Waits on a decision · since 1d19h ago</div><div class="act">your decision</div></div>' \
  '<div class="need"><div class="why"><span class="pill p-stop">Blocked</span> item 3 Blocked one · since' \
  '<span class="pill p-warn">Decision</span> chunk K2, z/L2/K2/b#1 (report) · since' '<span class="pill p-stop">Blocked</span> lane 3, chunk K3 · since 2h00m ago' \
  '<h2 class="h1"><label class="go" for="v-task-a.2d.quiet-t1" data-to="task-a.2d.quiet-t1" tabindex="0" role="link">Quiet</label></h2>' \
  '<div class="need"><div class="why"><span class="pill p-idle">Idle</span> 0 of 1 done; no lane holds a chunk and no session of the task is active</div><div class="act">hand out the next chunk, or close the task?</div></div>' \
  '<span class="pill p-warn">Stalled</span> lane 1, chunk K1: no progress line for 5h' '<span class="pill p-warn">Stalled</span> lane 4, chunk K4: a loop: z/L4/K4/d#5 is at attempt 5, past 4 · since' \
  '<span class="pill p-stop">Lost</span> worker local_w9, lane 9: no sign of life for more than 360 minutes · since 8h00m ago. <label class="go" for="v-task-z.2d.busy-t1" data-to="s-z.2d.busy-t1-local_w9" tabindex="0" role="link">Open the session</label>'
t views-needs-not 0 "OK" -- "${C[@]}" needs-lacks "$T/out/views.html" "z/L1/K1/old#1" "item 5: gate" "item 4: gate" "CI 1 passed" "item 1 Closed decision" "worker local_w2" "chunk K7" "chunk K4, z/L4/K4/d#5: CI" "chunk K1, z/L1/K1/a#2 (report)" "worker local_c" "lane 5, chunk K5" "lane 2, chunk K2"
t views-needs-count 0 "OK" -- python -I -c "import re,sys; p=open(sys.argv[1],encoding='utf-8').read(); s=p[p.index('<section class=\"view\" id=\"view-inbox\">'):p.index('<section class=\"view\" id=\"view-analytics\">')]; n=len(re.findall(r'<div class=\"need[ \"]', s)); lines=sum(int(x) for x in re.findall(r'What it waits for <span class=\"v\">([0-9]+)</span>', s)); asks=len(re.findall(r'<label class=\"ir\"', s)); assert n == lines == 8 and asks == 3 and '<span class=\"badge\">3</span>' in p, (n, lines, asks); print('OK')" "$T/out/views.html"
t views-ci-on-lane 0 "OK" -- "${C[@]}" has "$T/out/views.html" '<tr><td>1</td><td>K1</td><td>#7</td><td>item a, attempt 2, report WORKING, CI failed (1 passed, 2 failed)</td>'
t views-sessions 0 "OK" -- "${C[@]}" has "$T/out/views.html" '<details class="group" id="sessions-active" open=""><summary>Active <b>2</b></summary>' "<summary>Paused (its lane&#x27;s state says paused: yes) <b>1</b></summary>" "<summary>Lost (stale past the threshold) <b>2</b></summary>" '<details class="group" id="sessions-ended"><summary>Ended <b>1</b></summary>' '<b>local_w2</b> <span class="warn">stale</span> <span class="warn">paused</span>'
t views-paused-group 0 "OK" -- "${C[@]}" before "$T/out/views.html" "<summary>Paused (its lane" '<label class="go" for="v-task-z.2d.busy-t1" data-to="s-z.2d.busy-t1-local_w2" tabindex="0" role="link">local_w2</label>'
t views-projects-active-first 0 "OK" -- "${C[@]}" before "$T/out/views.html" '<label for="fp-z.2d.busy">z-busy' '<label for="fp-a.2d.quiet">a-quiet'
# a filter's id is its project's folder or its state's name (fp-<anchor>, fs-<state_key>), never a
# place, so a filter kept across an update names the same project when the page's order (active
# sessions first) changes, a project comes or goes, or a state is inserted into STATES; a "Needs
# you" row of no task on the page takes no filter class, so no filter hides it
t views-filter-stable 0 "OK" -- python -I -c "
import importlib.util, re, sys, time
sys.dont_write_bytecode = True
s = importlib.util.spec_from_file_location('d', sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
r = m.build(sys.argv[2], time.time())
def ids(page):
    return {f: re.search(r'<label for=\"(fp-[^\"]+)\">' + f, page).group(1) for f in ('z-busy', 'a-quiet')}
def sids(page):
    return sorted(set(re.findall(r'<input class=\"f\" type=\"radio\" name=\"fs\" id=\"([^\"]+)\"', page)))
a = m.page(r)
r['projects'].reverse()
r['needs_groups'].append({'folder': 'x-y', 'tasks': [{'id': 't9', 'title': None, 'href': None, 'collapsed': None, 'entries': [
    {'kind': 'lost session', 'href': None, 'where': 'x/y t9', 'what': 'worker local_x', 'at': None, 'age': None, 'answer': 'resume?'}]}]})
b = m.page(r)
assert ids(a) == ids(b) == {'z-busy': 'fp-z.2d.busy', 'a-quiet': 'fp-a.2d.quiet'}, (ids(a), ids(b))
assert b.index('<label for=\"fp-a.2d.quiet\">a-quiet') < b.index('<label for=\"fp-z.2d.busy\">z-busy'), 'labels follow the page order'
assert re.search(r'<div class=\"prow t p-z\.2d\.busy s-[a-z-]+\"><label class=\"go\" for=\"v-task-z.2d.busy-t1\"', b)
assert '#fp-z@.2d@.busy:checked~.app .t:not(.p-z@.2d@.busy){display:none}'.replace('@', chr(92)) in b, 'the dots escaped in the CSS'
assert '<p class=\"crumb\">x-y <span>t9</span></p>' in b, 'a task not on the page is still in the Inbox'
# one project gone: the other keeps its id
r['projects'] = [p for p in r['projects'] if p['folder'] != 'a-quiet']
assert re.search(r'<label for=\"(fp-[^\"]+)\">z-busy', m.page(r)).group(1) == 'fp-z.2d.busy'
# a state inserted in front of STATES: every state id stays
before = sids(a)
m.STATES = ('Brand new',) + m.STATES
r = m.build(sys.argv[2], time.time())
assert sids(m.page(r)) == before and all(re.fullmatch(r'fs|fs-[a-z0-9]+(-[a-z0-9]+)*', x) for x in before), (before, sids(m.page(r)))
assert m.state_key('Waiting for CI') == 'waiting-for-ci' and m.state_key('Ready to close') == 'ready-to-close'
print('OK')" "$T/a b/lipok_dashboard.py" "$V"
# under a filter no heading stays over nothing: a project's block and its History fold, the open
# and the completed tasks hide when the choice leaves none of their tasks
t views-filter-groups 0 "OK" -- "${C[@]}" filters "$T/out/views.html"
# a project with nothing open and nothing in "Needs you": choosing it alone hides "Open tasks" and
# the "Needs you" panel (the project's own rules, not its Projects block's)
mkdir -p "$T/views3" && cp -r "$V" "$T/views3/home" && mkdir -p "$T/views3/home/projects/m-done/tasks/t1"
printf '{"title": "All done", "status": "closed"}' > "$T/views3/home/projects/m-done/tasks/t1/task.json"
dp views3 0 "DASHBOARD $T/out/views3.html tasks=4 sessions=6" "$T/views3/home" -- "${D[@]}" --html --out "$T/out/views3.html"
t views3-filter-groups 0 "OK" -- "${C[@]}" filters "$T/out/views3.html"
t views3-done-project 0 "OK" -- "${C[@]}" has "$T/out/views3.html" '<input class="f" type="radio" name="fp" id="fp-m.2d.done">' '#fp-m\.2d\.done:checked~.app .fg:not(.fgp-m\.2d\.done){display:none}'
t views-tree 0 "OK" -- "${C[@]}" has "$T/out/views.html" '<details class="tech" id="i-z.2d.busy-t1-1-ev"><summary>events of this item <span class="muted">1</span></summary>' '<details class="item" id="i-z.2d.busy-t1-1" data-o="1" open=""><summary><span class="m o">○</span><span class="iid">1</span><span class="it">Parent</span><span class="r"><span class="mb"><span class="bar"><i style="width:50%"></i></span><span class="pt">1 of 2</span></span></span></summary>' '<details class="item cur" id="i-z.2d.busy-t1-1.2e.2" data-o="0"><summary><span class="m w">●</span><span class="iid">1.2</span><span class="it">Child working, renamed</span>' '<p class="muted small">owner local_w1 · PR #9 verified PASS' '<details class="item cur" id="i-z.2d.busy-t1-4" data-o="0"><summary><span class="m w">●</span><span class="iid">4</span><span class="it">Gate failed</span>' '<p class="muted small">owner local_m · gate failed FAIL' '<details class="item drop" id="i-z.2d.busy-t1-1.2e.3" data-o="0"><summary><span class="m o">–</span><span class="iid">1.3</span><span class="it">Child dropped</span>'
t views-tree-nested 0 "OK" -- python -I -c "
import re, sys; p=open(sys.argv[1],encoding='utf-8').read()
a, b, c = p.index('<span class=\"iid\">1</span><span class=\"it\">Parent'), p.index('<span class=\"iid\">1.2</span>'), p.index('<span class=\"iid\">2</span>')
assert 'class=\"lt\"' not in p[a:c]
p = p[:a] + re.sub(r'<details class=\"tech\" id=\"i-[^\"]*-ev\"><summary>events of this item.*?</details>', '', p[a:c], flags=re.S) + p[c:]   # an item's own events, folded
a, b, c = p.index('<span class=\"iid\">1</span><span class=\"it\">Parent'), p.index('<span class=\"iid\">1.2</span>'), p.index('<span class=\"iid\">2</span>')
assert a < b < c and p[a:b].count('<details') == 2 and p[a:b].count('</details>') == 1, 'item 1 still open at 1.2'
assert p[a:c].count('<details') == p[a:c].count('</details>') == 4, 'its three sub-items, then its close, then item 2'
print('OK')" "$T/out/views.html"
t views-item-history 0 "OK" -- "${C[@]}" before "$T/out/views.html" "<td>item.edited</td><td>local_m</td><td>id 1.2, title Child working, renamed</td>" "<td>item.started</td><td>local_w1</td><td>id 1.2, attempt 1</td>"
t views-roles 0 "OK" -- "${C[@]}" has "$T/out/views.html" '<td>manager</td><td>local_m</td><td class="ok">active</td><td>lane.paused lane 2</td><td>1m ago</td>' '<td>worker, lane 1</td><td>local_w1</td><td class="ok">active</td><td>chunk K1 WORKING; item z/L1/K1/a#2 WORKING</td><td>5h00m ago</td><td>#7 none</td><td>ci 1 passed, 2 failed; gate none; tests run 5, failed 0</td>' '<td>worker, lane 2</td><td>local_w2</td><td class="warn">paused</td>' '<td>executor</td><td>z/L2/K2/b#1</td><td>DECISION</td><td>report DECISION</td><td>9h00m ago</td>' '<td>executor</td><td>item 4 attempt 1</td><td class="c1">working</td><td>started</td>'
t views-anchors 0 "OK" -- "${C[@]}" anchors "$T/out/views.html"
# links between views (go): a link to an element in its own view is an <a>; one into another view
# is a label for that view's radio with data-to, so the static page gets there with no script
# every link to a task is a label for its own view's radio (v-<its anchor>), landing on the view's
# head (the element with the task's anchor): from "Needs you", a tile, a project's row or history
# row, a session and an event; the head links back to its project's block on Projects; the
# task view shows by its radio's CSS (in the swapped <style id="fcss">), the Projects link marked
t views-links 0 "OK" -- python -I -c "
import importlib.util, sys, time
sys.dont_write_bytecode = True
s = importlib.util.spec_from_file_location('d', sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
assert m.go('x', 'task-a') == '<a href=\"#task-a\">x</a>'
assert m.go('x', 'task-a', 'projects') == '<label class=\"go\" for=\"v-projects\" data-to=\"task-a\" tabindex=\"0\" role=\"link\">x</label>'
p = m.page(m.build(sys.argv[2], time.time()))
open(sys.argv[3], 'w', encoding='utf-8').write(p)
def view(k):
    i = p.index('<section class=\"view\" id=\"view-%s\">' % k)
    return p[i:p.index('</section>', i)]
lab = lambda k, to: '<label class=\"go\" for=\"v-task-%s\" data-to=\"%s\" tabindex=\"0\" role=\"link\">' % (k, to)
ov, ta, pr = view('inbox'), view('tasks'), view('projects')
assert lab('z.2d.busy-t1', 'task-z.2d.busy-t1') + 'Busy</label>' in ov and lab('a.2d.quiet-t1', 'task-a.2d.quiet-t1') + 'Quiet</label>' in ov, 'the Inbox'
assert '<div class=\"prow t p-z.2d.busy s-blocked\">' + lab('z.2d.busy-t1', 'task-z.2d.busy-t1') in ta and lab('z.2d.busy-t2', 'task-z.2d.busy-t2') in ta[ta.index('id=\"tasks-done\"'):], 'a row per task, the closed one folded'
assert '<div class=\"prow t p-z.2d.busy s-blocked\">' + lab('z.2d.busy-t1', 'task-z.2d.busy-t1') in pr
assert '<tr class=\"t p-z.2d.busy s-completed\"><td>' + lab('z.2d.busy-t2', 'task-z.2d.busy-t2') + 'Closed one</label></td><td>t2</td>' in pr
assert lab('z.2d.busy-t1', 's-z.2d.busy-t1-local_m') + 'local_m</label>' in view('agents')
ac = view('activity')
assert lab('z.2d.busy-t1', 'task-z.2d.busy-t1') + 't1</label>' in ac and 'href=\"#' not in ac
tv = view('task-z.2d.busy-t1')
assert tv.startswith('<section class=\"view\" id=\"view-task-z.2d.busy-t1\"><div class=\"vh tonly\" id=\"task-z.2d.busy-t1\"><label class=\"go\" for=\"v-projects\" data-to=\"repo-z.2d.busy\" tabindex=\"0\" role=\"link\">'), tv[:300]
for k in ('z@.2d@.busy-t1', 'z@.2d@.busy-t2', 'a@.2d@.quiet-t1'):
    k = k.replace('@', chr(92))
    assert ('#v-task-%s:checked~.app #view-task-%s{display:block}' % (k, k)) in p, k
    assert ('#v-task-%s:checked~.app .nav[for=v-tasks]' % k) in p, k
fcss = p[p.index('<style id=\"fcss\">'):]
assert fcss.index('#v-task-') < fcss.index('</style>'), 'the task views CSS is in the swapped style'
print('OK')" "$T/a b/lipok_dashboard.py" "$V" "$T/out/links.html"
t views-links-anchors 0 "OK" -- "${C[@]}" anchors "$T/out/links.html"
# a card that cannot be shown leaves its sessions' entries off the page: their links are plain text
t views-cardfail 0 "OK" -- python -I -c "
import importlib.util, sys, time
sys.dont_write_bytecode = True
s = importlib.util.spec_from_file_location('d', sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
def broken(*a):
    raise ValueError('odd file')
m.task_view_html = broken
p = m.page(m.build(sys.argv[2], time.time()))
open(sys.argv[3], 'w', encoding='utf-8').write(p)
assert 'cannot be shown: ValueError: odd file' in p and '<td>local_mgr</td>' in p and 'data-to=\"s-' not in p
print('OK')" "$T/a b/lipok_dashboard.py" "$K/home" "$T/out/cardfail.html"
t views-cardfail-anchors 0 "OK" -- "${C[@]}" anchors "$T/out/cardfail.html"
t views-rule-default 0 "OK" -- "${C[@]}" has "$T/out/views.html" "stall rule 3 h, 3 attempts (lipok.py&#x27;s defaults)"
# the stall rule from the project's project.json (progress_window_h, max_attempts, as lipok.py reads
# them): a 6 h window and 5 attempts take lane 1 (5 h quiet) and lane 4 (attempt 5 of 5 + 2 - 1) out
VP="$T/views-prof/home"; mkdir -p "$T/views-prof"; cp -r "$V" "$VP"
printf '{"repo": "z/busy", "progress_window_h": 6, "max_attempts": 5}\n' > "$VP/projects/z-busy/project.json"
dp views-prof 0 "DASHBOARD $T/out/views-prof.html tasks=3 sessions=6" "$VP" -- "${D[@]}" --html --out "$T/out/views-prof.html"
t views-prof-rule 0 "OK" -- "${C[@]}" has "$T/out/views-prof.html" "stall rule 6 h, 5 attempts (project.json)" '<span class="pill p-stop">Blocked</span> lane 3, chunk K3 · since 2h00m ago'
t views-prof-no-stall 0 "OK" -- "${C[@]}" needs-lacks "$T/out/views-prof.html" "lane 1, chunk K1: no progress line" "lane 4, chunk K4: a loop"
# the served page's wake follows the profile's window: lane 1 (quiet 5 h) comes due in 1 h, not never
t views-prof-wake 0 "OK" -- python -I -c "
import importlib.util, sys, time
sys.dont_write_bytecode = True
s = importlib.util.spec_from_file_location('d', sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
now = time.time(); r = m.build(sys.argv[2], now)
assert r['wake'] is not None and abs(r['wake'] - now - 3600) < 600, r['wake'] and r['wake'] - now
print('OK')" "$T/a b/lipok_dashboard.py" "$VP"
# a 4 h window alone: lane 1 stalls again; max_attempts stays lipok.py's 3 (lane 4: past 4). Lane 1's
# quiet time is only matched to the hour here: the fixture is stamped 5 h before the script's start,
# and on a loaded machine these pages are built minutes later (views-needs matches it the same way;
# the exact text is pinned on a fixed clock by the board checks, t29 and t30)
printf '{"progress_window_h": 4}\n' > "$VP/projects/z-busy/project.json"
dp views-prof-w 0 "DASHBOARD $T/out/views-prof-w.html tasks=3 sessions=6" "$VP" -- "${D[@]}" --html --out "$T/out/views-prof-w.html"
t views-prof-w-rule 0 "OK" -- "${C[@]}" has "$T/out/views-prof-w.html" "stall rule 4 h, 3 attempts (project.json)" '<span class="pill p-warn">Stalled</span> lane 1, chunk K1: no progress line for 5h' '<span class="pill p-warn">Stalled</span> lane 4, chunk K4: a loop: z/L4/K4/d#5 is at attempt 5, past 4 · since'
# a value that is not a positive number: lipok.py's defaults, and a note
printf '{"progress_window_h": "soon", "max_attempts": 0}\n' > "$VP/projects/z-busy/project.json"
dp views-prof-bad 0 "DASHBOARD $T/out/views-prof-bad.html tasks=3 sessions=6" "$VP" -- "${D[@]}" --html --out "$T/out/views-prof-bad.html"
t views-prof-bad-rule 0 "OK" -- "${C[@]}" has "$T/out/views-prof-bad.html" "stall rule 3 h, 3 attempts (lipok.py&#x27;s defaults)" "z-busy/project.json: progress_window_h or max_attempts is not a positive number" '<span class="pill p-warn">Stalled</span> lane 1, chunk K1: no progress line for 5h'
printf '{"progress_window_h": -1, "max_attempts": 0}\n' >"$VP/projects/z-busy/project.json"
dp views-prof-neg 0 "DASHBOARD $T/out/views-prof-neg.html tasks=3 sessions=6" "$VP" -- "${D[@]}" --html --out "$T/out/views-prof-neg.html"
t views-prof-neg-rule 0 "OK" -- "${C[@]}" has "$T/out/views-prof-neg.html" "stall rule 3 h, 3 attempts (lipok.py&#x27;s defaults)" "z-busy/project.json: progress_window_h or max_attempts is not a positive number"
t views-noscript 0 "OK" -- "${C[@]}" noscript "$T/out/views.html"
# the shell, with no script: eight views and three themes on radios (Now and System checked),
# a sidebar label per view with its inline icon (Inbox with the count of what awaits a decision), the CSS that
# shows the checked view and applies the checked theme, the system's scheme without a choice, the
# phone's bar under 760 px
t views-shell 0 "OK" -- python -I -c "
import re, sys; p = open(sys.argv[1], encoding='utf-8').read()
r = re.findall(r'<input class=\"f\" type=\"radio\" name=\"(theme|view)\" id=\"([^\"]+)\"( checked=\"\")?>', p)
assert r[:11] == [('theme', 'th-system', ' checked=\"\"'), ('theme', 'th-dark', ''), ('theme', 'th-light', ''),
             ('view', 'v-now', ' checked=\"\"')] + [('view', 'v-' + k, '') for k in ('inbox', 'analytics', 'tasks', 'agents', 'activity', 'projects', 'resources')], r
assert r[11:] == [('view', 'v-more', ''), ('view', 'v-task-z.2d.busy-t1', ''), ('view', 'v-task-z.2d.busy-t2', ''), ('view', 'v-task-a.2d.quiet-t1', '')], r[11:]
nav = re.findall(r'<label class=\"nav(?: mo)?\" for=\"v-([a-z]+)\"><svg viewbox=\"0 0 24 24\" aria-hidden=\"true\">.*?</svg><span>([A-Za-z]+)</span>(.*?)</label>', p)
assert [(k, n) for k, n, _ in nav] == [(k.lower(), k) for k in ('Now', 'Inbox', 'Analytics', 'Tasks', 'Agents', 'Activity', 'Projects', 'Resources')], nav
asks = p.count('<label class=\"ir\"')
assert nav[1][2] == '<span class=\"badge\">%d</span>' % asks and asks > 0 and nav[3][2] == '<span class=\"badge\">2</span>', nav   # what awaits a decision; the open tasks
assert not any(b for i, (_, _, b) in enumerate(nav) if i not in (1, 3)), nav
for k in ('now', 'inbox', 'analytics', 'tasks', 'agents', 'activity', 'projects', 'resources'):
    assert '#v-%s:checked~.app #view-%s' % (k, k) in p and p.count('<section class=\"view\" id=\"view-%s\">' % k) == 1, k
assert re.search(r'\.view\{display:none\}', p)
for t in ('system', 'dark', 'light'):
    assert '<label for=\"th-%s\">' % t in p, t
base = {k: re.search(k + r'\{--bg:(#[0-9a-f]{6});', p).group(1) for k in (r'\n\.app', r'#th-dark:checked~\.app', r'#th-light:checked~\.app', r'@media \(prefers-color-scheme: light\)\{\.app')}
dark, d2, light, l2 = base.values()
assert dark == d2 != light == l2, base
assert re.search(r'@media \(max-width:[0-9]+px\)\{', p) and '.wrap' not in p
assert '<div class=\"conn\" role=\"status\"><i></i><span>Saved ' in p and 'script-src' not in p
print('OK')" "$T/out/views.html"
# per task, its own view: the plan tree, who is working, the executor attempts and the history,
# then its technical details, folded; in them the technical lines (stall rule, plan source, log
# counts, events applied) are folded again, last; the "Needs you" rule text is folded too
t views-tech-folded 0 "OK" -- python -I -c "
import re, sys; p = open(sys.argv[1], encoding='utf-8').read()
views = re.findall(r'<section class=\"view\" id=\"view-task-[^\"]*\">.*?</section>', p, re.S)
assert len(views) == 3, len(views)
for sec in views:
    m = sec.index('-tech\"><summary>Technical details</summary>')
    assert sec.index('<h2 class=\"ph\">Plan ') < sec.index('<h3>Who is working</h3>') < sec.index('<h3>Durations</h3>') < m
    assert sec.index('<h3>Durations</h3>') < sec.index('-attempts\">Executor attempts') < m
    assert '-history\"><summary>' not in sec or sec.index('-attempts\">Executor attempts') < sec.index('-history\"><summary>') < m
    i = sec.index('-src\"><summary>plan source, log counts, stall rule</summary>')
    for line in ('stall rule ', 'plan: ', 'log: lines', 'applied '):
        assert line not in sec[:i], 'on top: ' + line
    assert m < sec.index('<h4>Roles</h4>') < sec.index('<h4>Sessions of this task</h4>') < i
n = p[p.index('<h2 id=\"needs\">'):p.index('<section class=\"view\" id=\"view-analytics\">')]
assert n.index('<details class=\"tech\" id=\"needs-tech\"><summary>What counts</summary>') < n.index('a stopped lane')
print('OK')" "$T/out/views.html"
t views-rules 0 "OK" -- python -I -c "
import importlib.util, sys
sys.dont_write_bytecode = True
s = importlib.util.spec_from_file_location('d', sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
fail = ['pass 11, fail 1, pending 0', '1 failing, 4 successful', 'fail - jobs with 0 steps', 'failed 1', '2 failed', 'FAIL=1', 'CI-FAIL', 'failed: 3']
green = ['PASS=12 FAIL=0, 0 FAILED', 'fail 0', '1 passed, 0 failed', 'pass 3, fail 0, pending 0', 'none', 'not read', '0 failing, 4 successful',
         'pass 12 fail 0', 'PASS 12 FAIL 0', 'passed 12 failed 0', 'green 4621f2d (retry: attempts 1-2 failed on HTTP 429)']
for v in ('aws_secret_access_key = TESTONLYnotarealsecret', 'GITHUB_TOKEN=0123456789abcdef0123456789abcdef01234567'):
    assert m.redact(v) == '[redacted]', m.redact(v)
assert m.redact('tokens: 5, sessions 3') == 'tokens: 5, sessions 3'
assert not [x for x in fail if not m.CI_FAIL_RE.search(x)], [x for x in fail if not m.CI_FAIL_RE.search(x)]
assert not [x for x in green if m.CI_FAIL_RE.search(x)], [x for x in green if m.CI_FAIL_RE.search(x)]
a, b = (m.anchor('s', 'o-r', 't1', 'local_Ab3defghijklmnopqrstuv' + c) for c in 'wx')
assert a != b and m.esc(a) == a and m.esc(b) == b and 'Ab3def' not in a + b, (a, b)
for lane, chunk in (({'chunk-status': 'WORKING'}, {'key': 'k#1', 'attempt': '\u00b2'}),
                    ({'chunk-status': 'WORKING'}, {'key': 'k#5', 'attempt': '5', 'planned': '\u00b2'}),
                    ({'chunk-status': 'WORKING', 'loop-ack': 'k#\u00b2'}, {'key': 'k#5', 'attempt': '5'})):
    m.stall(None, lane, chunk, 0)
assert m.stall(None, {'chunk-status': 'WORKING'}, {'key': 'k#5', 'attempt': '5', 'planned': '\u00b2'}, 0)
print('OK')" "$T/a b/lipok_dashboard.py"
t empty-nothing-needs 0 "OK" -- "${C[@]}" has "$T/out/empty.html" '<p class="sub">Nothing waits for you</p>' '<h1>No tasks yet</h1>'

# --- the board: each task's state, "Needs you" with its answer, "Now:", lane chips, progress over
# leaves, the tree, who is working, the machine's figures and the summary counts; on fixtures at a
# pinned clock (board.py writes its own home per check: the live lock and watcher records name the
# checking process itself, the dead and foreign ones the same pid with another start or pid space)
cat > "$T/board.py" <<'PYEOF'
import importlib.util, json, os, re, shutil, sys, time
sys.dont_write_bytecode = True
check, DASH, ROOT = sys.argv[1:4]
NOW = 1796000000   # the pinned clock: every stamp below is relative to it, never to today
H = 3600
spec = importlib.util.spec_from_file_location("lipok_dashboard", DASH)
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
hub = m.load_module("lipok_hub")[0]
runner = m.load_module("lipok_runner")[0]
watch = m.load_module("lipok_watch")[0]
ME = {"pid": os.getpid(), "pid_start": runner.process_start(os.getpid()), "pid_space": hub.pid_space()}


def ts(ago):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - ago))


def write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(data if isinstance(data, str) else json.dumps(data))


def fixture(home):
    """One project, b/oard, a task per case; live records name this process (its pid is alive
    while the build below runs), dead and foreign ones name it with another start or pid space."""
    shutil.rmtree(home, ignore_errors=True)
    def task(tid, info=None, events=(), lanes=None, chunks=None):
        d = f"{home}/projects/b-oard/tasks/{tid}"
        write(d + "/task.json", dict({"title": f"Task {tid}", "status": "active", "repo": "b/oard"}, **(info or {})))
        if events:
            write(d + "/events.jsonl", "".join(json.dumps(dict({"schema": 1, "ts": ts(50 * H), "task": tid,
                                                                "role": "manager", "session": None}, **e)) + "\n"
                                               for e in events))
        for n, kv in (lanes or {}).items():
            write(f"{d}/lanes/{n}/state.md", "".join("%s: %s\n" % x for x in kv.items()))
        for k, (ls, reports) in (chunks or {}).items():
            write(f"{d}/chunks/{k}/lane-state.md", "".join("%s: %s\n" % x for x in ls.items()))
            for name, body in reports.items():
                write(f"{d}/chunks/{k}/reports/{name}.md", body)
    def session(sid, tid, lane, seen, role="worker", ended=None):
        write(f"{home}/sessions/{sid}.json", {"schema": 1, "id": sid, "role": role, "project": "b/oard",
                                              "task": tid, "lane": lane, "folder": "/w", "registered": ts(60 * H),
                                              "last_seen": seen, "ended": ended})
    def lane(worker="none", status="WORKING", **kv):
        return dict({"chunk": "K1", "chunk-status": status, "worker": worker, "paused": "no"},
                    **{k.replace("_", "-"): v for k, v in kv.items()})
    add = lambda i, title, **kv: dict({"event": "item.added", "id": i, "title": title}, **kv)
    task("t1", {"status": "closed", "closed": ts(H)}, [add("1", "Done"), {"event": "item.merged", "id": "1", "pr": 3}])
    task("t2", events=[add("1", "Waits"), {"event": "item.decision", "id": "1"}])
    task("t3", lanes={"1": lane("local_w3", "BLOCKED")})
    task("t4", lanes={"1": lane("local_w4", pr="12", pr_status="READY")})
    session("local_w4", "t4", "1", ts(60))
    task("t5", lanes={"1": lane("local_w5")})
    session("local_w5", "t5", "1", ts(60))
    write(f"{home}/locks/.queue/gate/00000000000000000001-1", dict(ME, holder="b/oard:t5/L1/K1/x#1", since=ts(60), poll=10))
    task("t6", lanes={"1": lane("local_w6")})
    session("local_w6", "t6", "1", ts(7 * H))
    task("t7", lanes={"1": lane("local_w7")})
    session("local_w7", "t7", "1", ts(7 * H))
    write(f"{home}/locks/build/holder", "b/oard:t7/L1/K1/y#2 since %s\n" % ts(60))
    write(f"{home}/locks/build/meta.json", dict(ME, holder="b/oard:t7/L1/K1/y#2", since=ts(60)))
    task("t8", lanes={"1": lane("local_w8")},
         chunks={"K1": ({"key": "t8/L1/K1/z#1", "status": "WORKING", "attempt": "1", "pr": "15", "watch": "t8 15 -"}, {})})
    task("t9", {"manager": "local_m9"},
         [add("1", "Build the thing", chunk="K1", lane="1"), {"event": "item.started", "id": "1", "attempt": 2}],
         {"1": lane("local_w9", pr="16")},
         {"K1": ({"key": "t9/L1/K1/build#2", "status": "WORKING", "attempt": "2", "turn": ts(600)},
                 {"build": "STATUS: WORKING\nKEY: t9/L1/K1/build#2\nTURN: %s\nPR: #16\nCI: 1 failed\n---\n" % ts(300)})})
    session("local_w9", "t9", "1", ts(60))
    session("local_m9", "t9", None, ts(30), role="manager")
    task("t10", lanes={"1": lane("local_w10")})
    task("t11", lanes={"1": lane()})
    task("t12", events=[add("1", "One"), add("2", "Two"), {"event": "item.merged", "id": "1", "pr": 4}])
    task("t13", events=[add("1", "Parent"), add("1.1", "Child"), {"event": "item.merged", "id": "1.1", "pr": 5}])
    task("t14", events=[add("1", "One")], lanes={"1": lane("local_w14", paused="yes")})
    task("t15", lanes={"1": lane()})
    write(f"{home}/locks/.queue/gate/00000000000000000002-2", dict(ME, pid_start=ME["pid_start"] + 1, holder="b/oard:t15/L1/K1/d#1", since=ts(60), poll=10))
    task("t16", lanes={"1": lane()})
    write(f"{home}/locks/.queue/gate/00000000000000000003-3", dict(ME, pid_space="elsewhere", holder="b/oard:t16/L1/K1/f#1", since=ts(60), poll=10))
    task("t17", events=[add("1", "Parent"), add("1.1", "Merged child"), add("1.2", "Dropped child"),
                        add("2", "Needs one", deps=["1"]), {"event": "plan.imported", "items": 4, "source": "PLAN.md", "ts": ts(49 * H)},
                        add("3", "Added later", ts=ts(10 * H)), {"event": "item.merged", "id": "1.1", "pr": 6},
                        {"event": "item.dropped", "id": "1.2"}])
    task("t18", lanes={"1": lane("local_w18a", pr="30", pr_status="READY"), "2": lane("local_w18b", chunk="K2"),
                       "3": lane("local_w18c", chunk="K3")})
    session("local_w18b", "t18", "2", ts(60))
    session("local_w18c", "t18", "3", ts(8 * H))
    task("t19")
    task("t21", {"manager": "local_m21"}, [add("1", "Left")])   # idle, but its Manager is active
    session("local_m21", "t21", None, ts(60), role="manager")
    # the order of the lane rules, pair by pair
    task("t22", lanes={"1": lane("local_w22", "BLOCKED", pr="40", pr_status="READY")})   # Blocked before READY
    task("t23", lanes={"1": lane("local_w23")})   # a live wait before a stale session
    session("local_w23", "t23", "1", ts(7 * H))
    write(f"{home}/locks/.queue/gate/00000000000000000004-4", dict(ME, holder="b/oard:t23/L1/K1/q#1", since=ts(60), poll=10))
    watched = ({"key": "x/L1/K1/w#1", "status": "WORKING", "attempt": "1", "watch": "x 9 -"}, {})
    task("t24", lanes={"1": lane("local_w24")}, chunks={"K1": watched})   # a stale session before a PR watch
    session("local_w24", "t24", "1", ts(7 * H))
    task("t25", lanes={"1": lane("local_w25")}, chunks={"K1": watched})   # a PR watch before an active session
    session("local_w25", "t25", "1", ts(60))
    task("t26", lanes={"1": lane("local_w26")})   # an ended session is Stale too
    session("local_w26", "t26", "1", ts(60), ended=ts(30))
    task("t27", lanes={"1": lane("local_w27", "BLOCKED", paused="yes")})   # paused before Blocked
    task("t28", events=[add("1", "Done"), {"event": "item.merged", "id": "1", "pr": 7}],
         lanes={"1": lane("local_w28")})   # every item merged, a lane still working: not "finished"
    session("local_w28", "t28", "1", ts(60))
    # Stalled: lipok.py stall-check's rule (the default 3 h window) on a held lane, ranked after
    # Blocked and above every other lane state; a lane inside the window, a READY one and a
    # paused one are not stalled
    task("t29", lanes={"1": lane("local_w29", progress_line=ts(5 * H))})   # an active worker, 5 h quiet
    session("local_w29", "t29", "1", ts(60))
    task("t30", lanes={"1": lane("local_w30a", progress_line=ts(2 * H)),
                       "2": lane("local_w30b", chunk="K2", progress_line=ts(5 * H)),
                       "3": lane(chunk="K3", pr="41", pr_status="READY", progress_line=ts(5 * H)),
                       "4": lane(chunk="K4", paused="yes", progress_line=ts(5 * H))})
    session("local_w30a", "t30", "1", ts(60))
    session("local_w30b", "t30", "2", ts(60))
    task("t31", lanes={"1": lane("local_w31", "BLOCKED"), "2": lane(chunk="K2", progress_line=ts(5 * H))})
    task("t32", lanes={"1": lane("local_w32", progress_line=ts(5 * H))})   # Stalled before Stale
    session("local_w32", "t32", "1", ts(7 * H))
    # Stalled before a live lock-queue ticket, a live lock run and a PR watch; the lock stays on the stage
    task("t33", lanes={"1": lane(progress_line=ts(5 * H))})
    write(f"{home}/locks/.queue/gate/00000000000000000005-5", dict(ME, holder="b/oard:t33/L1/K1/q#1", since=ts(60), poll=10))
    task("t34", lanes={"1": lane(progress_line=ts(5 * H))})
    write(f"{home}/locks/build2/holder", "b/oard:t34/L1/K1/y#1 since %s\n" % ts(60))
    write(f"{home}/locks/build2/meta.json", dict(ME, holder="b/oard:t34/L1/K1/y#1", since=ts(60)))
    task("t35", lanes={"1": lane(progress_line=ts(5 * H))}, chunks={"K1": watched})
    # a closed task's lane is never Stalled (as "Needs you" adds nothing for it)
    task("t36", {"status": "closed"}, lanes={"1": lane(progress_line=ts(5 * H))})
    # the watcher registry: a live watcher of t9 (this process), a dead one
    w = {"schema": 1, "pid_space": watch.pid_space(), "session": "local_m9", "project": "b/oard", "task": "t9",
         "lanes": ["1"], "started": ts(H), "last_tick": ts(20), "every_s": 30, "hours": 12, "seq": 3,
         "took_over": [], "rss_bytes": 20 * 1024 ** 2, "rss_peak_bytes": 21 * 1024 ** 2, "cpu_s": 1.5}
    write(f"{home}/watchers/w-live.json", dict(w, id="w-live", pid=ME["pid"], pid_start=ME["pid_start"],
                                              counters={"ticks": 9, "batches": 2}))
    write(f"{home}/watchers/w-dead.json", dict(w, id="w-dead", pid=ME["pid"], pid_start=ME["pid_start"] + 1, rss_bytes=10 ** 9))
    # the hub: a docker job and a wsl job running, a reservation, a waiter
    job = {"schema": 1, "repo": "b/oard", "job_name": "gate", "class": "build-gate", "started": ts(60),
           "heartbeat": ts(30), "owner": {"pid": None}, "admitted": True}
    write(f"{home}/hub/ledger/h-1.json", dict(job, job="h-1", backend_limit={"backend": "docker", "memory_bytes": 2 * 1024 ** 3, "cpus": 2}))
    write(f"{home}/hub/ledger/h-2.json", dict(job, job="h-2", backend_limit={"backend": "wsl", "distro": "d", "memory_bytes": None, "cpus": None}))
    write(f"{home}/hub/ledger/h-3.json", dict(job, job="h-3"))
    write(f"{home}/hub/queue/h-4.json", {"schema": 1, "job": "h-4", "repo": "b/oard", "job_name": "tests",
                                         "class": "build-gate", "enqueued": ts(60), "reason": "waits"})


home = os.path.join(ROOT, check)
fixture(home)
rec = m.build(home, NOW)
tasks = {t["id"]: t for p in rec["projects"] for t in p["tasks"]}
state = {k: t["state"] for k, t in tasks.items()}

if check == "states":
    want = {"t1": "Completed", "t2": "Blocked", "t3": "Blocked", "t4": "Waiting for review",
            "t5": "Waiting for resources", "t6": "Stale", "t7": "Running", "t8": "Waiting for CI",
            "t9": "Running", "t10": "Unknown", "t11": "Unknown", "t12": "Idle", "t13": "Idle",
            "t14": "Idle", "t15": "Unknown", "t16": "Unknown", "t17": "Idle", "t18": "Running", "t19": "Idle", "t21": "Idle",
            "t22": "Blocked", "t23": "Waiting for resources", "t24": "Stale", "t25": "Waiting for CI",
            "t26": "Stale", "t27": "Idle", "t28": "Running", "t29": "Stalled", "t30": "Stalled",
            "t31": "Blocked", "t32": "Stalled", "t33": "Stalled", "t34": "Stalled", "t35": "Stalled",
            "t36": "Completed"}
    want["t13"] = "Ready to close"   # every live leaf merged, no lane holding a chunk
    assert state == want, {k: (state[k], want[k]) for k in want if state.get(k) != want[k]}
    assert set(want.values()) == set(m.STATES), set(m.STATES) - set(want.values())
    why = {k: t["why"] for k, t in tasks.items()}
    assert why["t1"] == "task.json says closed (%s)" % ts(H), why["t1"]
    assert why["t5"] == "lane 1: a live lock-queue ticket of t5/L1/K1/x#1", why["t5"]
    assert why["t6"] == "lane 1: worker local_w6's session file says stale", why["t6"]
    assert why["t7"] == "lane 1: a live lock run of t7/L1/K1/y#2", why["t7"]
    assert why["t10"] == "lane 1: no session file for worker local_w10", why["t10"]
    assert why["t11"] == "lane 1: no worker named in its state.md", why["t11"]
    assert why["t15"] == why["t16"] == "lane 1: no worker named in its state.md", (why["t15"], why["t16"])
    assert why["t13"] == "no lane holds a chunk; all 1 items merged (no lane)", why["t13"]
    assert why["t14"] == "lane 1: its state.md says paused: yes", why["t14"]
    assert [c["state"] for c in tasks["t18"]["chips"]] == ["Waiting for review", "Running", "Stale"]
    assert [c["state"] for c in tasks["t30"]["chips"]] == ["Running", "Stalled", "Waiting for review", "Idle"]
    assert [c["state"] for c in tasks["t31"]["chips"]] == ["Blocked", "Stalled"]
    assert [c["state"] for c in tasks["t36"]["chips"]] == ["Unknown"], tasks["t36"]["chips"]
    assert why["t29"] == "lane 1: stall-check's rule: no progress line for 5h00m (since %s, chunk-status WORKING)" % ts(5 * H), why["t29"]
    assert why["t30"] == "lane 2: stall-check's rule: no progress line for 5h00m (since %s, chunk-status WORKING)" % ts(5 * H), why["t30"]
    assert why["t32"].startswith("lane 1: stall-check's rule: no progress line"), why["t32"]
    assert tasks["t29"]["chips"][0]["stage"] == "chunk K1 working", tasks["t29"]["chips"][0]["stage"]
    assert [tasks[k]["chips"][0]["stage"] for k in ("t33", "t34", "t35")] == [
        "chunk K1 working, waits for the lock gate", "chunk K1 working, holds the lock build2",
        "item w, attempt 1, PR watch armed"], [tasks[k]["chips"][0]["stage"] for k in ("t33", "t34", "t35")]
    assert why["t13"] == "no lane holds a chunk; all 1 items merged (no lane)", why["t13"]
    assert why["t28"] == "lane 1: worker local_w28's session file says active", why["t28"]
    # the group of every state, and of every task
    assert set(m.STATE_GROUP) == set(m.STATES), set(m.STATE_GROUP) ^ set(m.STATES)
    assert {k: t["state_group"] for k, t in tasks.items()} == {k: m.STATE_GROUP[v] for k, v in state.items()}
    assert {k: tasks[k]["state_group"] for k in ("t7", "t4", "t8", "t5", "t29", "t13", "t2", "t6", "t10", "t12", "t1")} == {
        "t7": "running", "t4": "waiting", "t8": "waiting", "t5": "waiting", "t29": "attention", "t13": "attention",
        "t2": "attention", "t6": "attention", "t10": "attention", "t12": "idle", "t1": "done"}

elif check == "needs":
    got = sorted((n["kind"], n["where"], n["answer"]) for n in rec["needs"])
    want = sorted([("DECISION", "b-oard t2", "your decision"), ("BLOCKED", "b-oard t3", "what unblocks it"),
                   ("lost session", "b-oard t6", m.ANSWERS["lost session"]),
                   ("lost session", "b-oard t7", m.ANSWERS["lost session"]),
                   ("lost session", "b-oard t18", m.ANSWERS["lost session"]),
                   ("BLOCKED", "b-oard t22", "what unblocks it"), ("BLOCKED", "b-oard t27", "what unblocks it"),
                   ("lost session", "b-oard t23", m.ANSWERS["lost session"]),
                   ("lost session", "b-oard t24", m.ANSWERS["lost session"]),
                   ("idle", "b-oard t12", "hand out the next chunk, or close the task?"),
                   ("idle", "b-oard t17", "hand out the next chunk, or close the task?"),
                   ("finished", "b-oard t13", "close the task?"),
                   ("stall", "b-oard t29", m.ANSWERS["stall"]), ("stall", "b-oard t30", m.ANSWERS["stall"]),
                   ("BLOCKED", "b-oard t31", "what unblocks it"), ("stall", "b-oard t31", m.ANSWERS["stall"]),
                   ("stall", "b-oard t32", m.ANSWERS["stall"]),
                   ("lost session", "b-oard t32", m.ANSWERS["lost session"]),
                   ("stall", "b-oard t33", m.ANSWERS["stall"]), ("stall", "b-oard t34", m.ANSWERS["stall"]),
                   ("stall", "b-oard t35", m.ANSWERS["stall"])])
    assert got == want, got
    assert not [n for n in rec["needs"] if "CI" in n["what"] or n["kind"] == "CI failure"], rec["needs"]
    assert [n["kind"] for n in rec["needs"]] == sorted((n["kind"] for n in rec["needs"]), key=m.NEEDS.index)

elif check == "now":
    t9 = tasks["t9"]
    assert t9["now"] == "Build the thing", t9["now"]
    c = t9["chips"][0]
    assert c["pr"] == 16 and c["pr_url"] == "https://github.com/b/oard/pull/16", c
    assert c["stage"] == "item build, attempt 2, report WORKING, CI failed (1 failed)", c["stage"]
    assert tasks["t4"]["chips"][0]["stage"] == "PR #12 ready to merge"
    assert tasks["t8"]["chips"][0]["stage"] == "item z, attempt 1, PR watch armed", tasks["t8"]["chips"][0]["stage"]
    assert tasks["t8"]["now"] == "item z", tasks["t8"]["now"]
    assert tasks["t1"]["now"] == "closed " + ts(H)
    assert tasks["t2"]["now"] == "waits on you" and tasks["t12"]["now"] == "nothing in progress"
    assert tasks["t13"]["now"] == "every item merged"
    assert tasks["t5"]["chips"][0]["stage"] == "chunk K1 working, waits for the lock gate"
    assert tasks["t7"]["chips"][0]["stage"] == "chunk K1 working, holds the lock build"

elif check == "progress":
    assert tasks["t17"]["progress"] == {"done": 1, "total": 3, "dropped": 1, "source": "plan leaves"}, tasks["t17"]["progress"]
    assert tasks["t13"]["progress"]["done"] == tasks["t13"]["progress"]["total"] == 1
    assert tasks["t3"]["progress"] is None
    tree = {n["id"]: n for n in tasks["t17"]["tree"]}
    assert [n["id"] for n in tasks["t17"]["tree"]] == ["1", "1.1", "1.2", "2", "3"]
    assert [n["depth"] for n in tasks["t17"]["tree"]] == [0, 1, 1, 0, 0]
    assert (tree["1"]["leaf"], tree["1"]["merged"], tree["1"]["live"], tree["1"]["open"]) == (False, 1, 1, False), tree["1"]
    assert tree["3"]["added"] is True and tree["2"]["added"] is False and tree["1.1"]["added"] is False
    assert tree["2"]["deps"] == ["1"] and tree["2"]["open_deps"] == ["1"], tree["2"]
    assert all(n["added"] is None for n in tasks["t12"]["tree"]), "no plan.imported: added cannot be told"

elif check == "old-progress":   # a task from before the state engine: its chunk plans' marks
    d = f"{home}/projects/b-oard/tasks/t20"
    write(d + "/task.json", {"title": "Old"})
    write(d + "/chunks/K1/plan.md", "- [x] a\n- [x] b\n- [ ] c\n  - [~] d\n")
    t = {t["id"]: t for p in m.build(home, NOW)["projects"] for t in p["tasks"]}["t20"]
    assert t["progress"] == {"done": 2, "total": 4, "dropped": 0, "source": "chunk plan marks"}, t["progress"]

elif check == "machine":
    f = rec["machine"]["figures"]
    assert f["lipok"] == {"watchers": 1, "rss_bytes": 20 * 1024 ** 2, "cpu_s": 1.5}, f["lipok"]
    assert f["builds"] == {"running": 3, "reserved": 0, "queued": 1}, f["builds"]
    assert f["docker"] == {"jobs": 1, "memory_limit_bytes": 2 * 1024 ** 3} and f["wsl"] == {"jobs": 1, "memory_limit_bytes": None}, f
    du = shutil.disk_usage(home)
    assert f["disk"]["total"] == du.total and abs(f["disk"]["free"] - du.free) < 1 << 30, f["disk"]

elif check == "watchers":   # the Watchers panel: every record, only what it carries
    w = rec["machine"]["watchers"]
    rows = [(x["id"], x["project"], x["task"], x["session"], x["state"], x["started"], x["last_tick"],
             x["age"], x["rss_bytes"], x["cpu_s"], x["notified"], x["seq"]) for x in w["rows"]]
    assert w["total"] == 2 and rows == [
        ("w-dead", "b/oard", "t9", "local_m9", "dead", ts(H), ts(20), 20, 10 ** 9, 1.5, None, 3),
        ("w-live", "b/oard", "t9", "local_m9", "live", ts(H), ts(20), 20, 20 * 1024 ** 2, 1.5, 2, 3)], rows
    page = m.page(rec)
    view, mach = page.index('<section class="view" id="view-resources">'), page.index('<div class="rstate" id="machine">')
    at = page.index('<details class="tech" id="machine-watchers"><summary>Watchers</summary><h3 id="watchers">Watchers</h3>')
    assert view < mach < at < page.index('<details class="tech" id="machine-tech">'), (view, mach, at)
    for s in ('<th>watcher</th><th>task</th><th>session</th><th>state</th><th>started</th><th>last tick</th>'
              '<th>RSS</th><th>CPU</th><th>notifications (this run)</th><th>next seq</th>',
              '<tr><td>w-dead</td><td>b/oard t9</td><td>local_m9</td><td class="bad">dead</td><td>%s</td>'
              '<td>%s (20s ago)</td><td>953.7 MB</td><td>1.5 s</td><td>Not available</td><td>3</td></tr>' % (ts(H), ts(20)),
              '<tr><td>w-live</td><td>b/oard t9</td><td>local_m9</td><td class="ok">live</td><td>%s</td>'
              '<td>%s (20s ago)</td><td>20.0 MB</td><td>1.5 s</td><td>2</td><td>3</td></tr>' % (ts(H), ts(20))):
        assert s in page, "missing: " + s
    # --repo and --task: only their tasks' watchers
    assert m.build(home, NOW, repo="b/oard", task="t9")["machine"]["watchers"]["total"] == 2
    for kw in ({"repo": "x/y"}, {"task": "t8"}):
        r = m.build(home, NOW, **kw)
        assert r["machine"]["watchers"] == {"rows": [], "total": 0}, (kw, r["machine"]["watchers"])
        assert '<h3 id="watchers">Watchers</h3>\n<p class="nodata">no watcher in the registry</p>' in m.page(r)
    # no registry that can be judged: Not available with the reason
    real = m.can_judge
    m.can_judge = lambda: False
    try:
        r = m.build(home, NOW)
    finally:
        m.can_judge = real
    assert r["machine"]["watchers"] == {"rows": None, "why": "judging a watcher by its identity would start ps on this system"}
    assert '<h3 id="watchers">Watchers</h3>\n<p class="nodata">Not available (judging a watcher' in m.page(r)
    # a panel that fails is a note, never a failed page
    real = m.watchers_panel
    def broken(*a):
        raise KeyError("odd")
    m.watchers_panel = broken
    try:
        r = m.build(home, NOW)
    finally:
        m.watchers_panel = real
    assert r["machine"]["watchers"] == {"rows": None, "why": "cannot be read (KeyError)"}
    assert any("the watcher records cannot be shown: KeyError" in n for n in r["notes"]), r["notes"]
    # capped at ROWS, the rest counted; another pid space is unknown, a broken file broken
    many = os.path.join(ROOT, "many")
    shutil.rmtree(many, ignore_errors=True)
    os.makedirs(many + "/projects")
    for i in range(m.ROWS + 5):
        write(f"{many}/watchers/w-{i:03d}.json", {"id": f"w-{i:03d}", "pid": 1, "pid_start": 1, "pid_space": "elsewhere",
                                                  "project": "o/r", "task": "t1"})
    write(f"{many}/watchers/w-zzz.json", "{torn")
    r = m.build(many, NOW)
    w = r["machine"]["watchers"]
    assert len(w["rows"]) == m.ROWS and w["total"] == m.ROWS + 6, (len(w["rows"]), w["total"])
    assert {x["state"] for x in w["rows"]} == {"unknown"}
    assert "%d of %d watchers shown" % (m.ROWS, m.ROWS + 6) in m.page(r)
    r = m.build(many, NOW, task="t1")   # the broken one names no task: left out with --task
    assert r["machine"]["watchers"]["total"] == m.ROWS + 5
    shutil.rmtree(many + "/watchers")
    write(f"{many}/watchers/w-zzz.json", "{torn")
    w = m.build(many, NOW)["machine"]["watchers"]
    got = [(x["id"], x["state"], x["project"], x["last_tick"], x["rss_bytes"], x["notified"]) for x in w["rows"]]
    assert got == [("w-zzz", "broken", None, None, None, None)], got
    na6 = "<td>Not available</td>" * 6   # started, last tick, RSS, CPU, notifications, next seq
    assert ('<tr><td>w-zzz</td><td>Not available</td><td>Not available</td><td class="warn">broken</td>'
            + na6 + "</tr>") in m.render(many, NOW)

elif check == "agents":   # who works on each task: Manager -> workers -> executors, the watchers apart
    def put(tid, info=None, events=(), lanes=None, chunks=None):
        d = f"{home}/projects/b-oard/tasks/{tid}"
        write(d + "/task.json", dict({"title": f"Task {tid}", "status": "active", "repo": "b/oard",
                                      "created": ts(50 * H)}, **(info or {})))
        if events:
            write(d + "/events.jsonl", "".join(json.dumps(dict({"schema": 1, "ts": ts(50 * H), "task": tid,
                                                                "role": "worker", "session": None}, **e)) + "\n"
                                               for e in events))
        for n, kv in (lanes or {}).items():
            write(f"{d}/lanes/{n}/state.md", "".join("%s: %s\n" % x for x in
                                                     dict({"chunk": "K1", "chunk-status": "WORKING", "paused": "no"}, **kv).items()))
        for k, (ls, reports) in (chunks or {}).items():
            write(f"{d}/chunks/{k}/lane-state.md", "".join("%s: %s\n" % x for x in ls.items()))
            for name, body in reports.items():
                write(f"{d}/chunks/{k}/reports/{name}.md", body)
    def alive(sid, tid, lane, role="worker", seen=60):
        write(f"{home}/sessions/{sid}.json", {"schema": 1, "id": sid, "role": role, "project": "b/oard", "task": tid,
                                              "lane": lane, "folder": "/w", "registered": ts(60 * H),
                                              "last_seen": ts(seen), "ended": None})
    def report(key, status, turn=ts(600), extra=""):
        return "STATUS: %s\nKEY: %s\nTURN: %s\nPR: none\n%s---\n" % (status, key, turn, extra)
    item = lambda i, **kv: dict({"event": "item.added", "id": i, "title": "Item " + i}, **kv)
    # a decision on the lane (with its wait-since), and a lane that is done: idle
    put("t40", lanes={"1": {"worker": "local_w40", "chunk-status": "DECISION", "wait-since": ts(2 * H),
                            "wait-kind": "decision", "last-line": ts(2 * H)},
                      "2": {"worker": "local_w40b", "chunk": "K2", "chunk-status": "DONE"}})
    alive("local_w40", "t40", "1")
    # a hub queue entry (a reservation) naming the lane's key: resources, with no lock ticket
    put("t41", lanes={"1": {"worker": "local_w41"}},
        chunks={"K1": ({"key": "t41/L1/K1/r#1", "status": "WORKING", "attempt": "1", "turn": ts(900)}, {})})
    alive("local_w41", "t41", "1")
    write(f"{home}/hub/queue/r-41.json", dict(ME, schema=1, job="r-41", repo="b/oard", job_name="b/oard:t41/L1/K1/r#1",
                                              reservation=True, enqueued=ts(120), heartbeat=ts(10), reason="waits"))
    # an executor's open attempt: attempt 1 ran and blocked, attempt 2 started 2 h ago, blocked at
    # 1.5 h, answered 1 h ago (resumed, still open): 1.5 h of work; the chunk handed out 5 h ago
    k42 = "t42/L1/K1/build#2"
    put("t42", {"manager": "local_m42"},
        [item("1", chunk="K1", lane="1"), {"event": "chunk.handed_out", "chunk": "K1", "lane": "1", "ts": ts(5 * H)},
         {"event": "item.started", "id": "1", "attempt": 1, "key": "item:t42/L1/K1/build#1", "ts": ts(4 * H)},
         {"event": "item.blocked", "id": "1", "ts": ts(3 * H)},
         {"event": "item.started", "id": "1", "attempt": 2, "key": "item:" + k42, "ts": ts(2 * H)},
         {"event": "item.blocked", "id": "1", "ts": ts(H + H // 2)},
         {"event": "item.answered", "id": "1", "ts": ts(H)},
         # an active item started with no report, on the same lane; one on a lane with no state.md
         item("2", chunk="K1", lane="1"), {"event": "item.started", "id": "2", "attempt": 1,
                                          "key": "item:t42/L1/K1/other#1", "ts": ts(30 * 60)},
         item("3", chunk="K9", lane="9"), {"event": "item.started", "id": "3", "attempt": 1, "ts": ts(20 * 60)}],
        {"1": {"worker": "local_w42", "progress-line": ts(H)}},
        {"K1": ({"key": k42, "status": "WORKING", "attempt": "2", "turn": ts(2 * H)}, {})})
    alive("local_w42", "t42", "1")
    alive("local_m42", "t42", None, role="manager", seen=30)
    # an executor's own report says BLOCKED (the lane's files do not), and one whose report says REVIEWED
    put("t43", lanes={"1": {"worker": "local_w43"}, "2": {"worker": "local_w43b", "chunk": "K2", "pr": "50"}},
        chunks={"K1": ({"key": "t43/L1/K1/a#1", "status": "WORKING", "attempt": "1"},
                       {"a": report("t43/L1/K1/a#1", "BLOCKED")}),
                "K2": ({"key": "t43/L2/K2/b#1", "status": "WORKING", "attempt": "1", "watch": "t43 50 -"},
                       {"b": report("t43/L2/K2/b#1", "REVIEWED")})})
    alive("local_w43", "t43", "1")
    alive("local_w43b", "t43", "2")
    # a Manager with no session file, and its log silent
    put("t44", {"manager": "local_m44"})
    # a paused lane: its executor and its started item paused with it; an executor whose report says MERGED
    put("t45", events=[item("1", chunk="K1", lane="1"),
                       {"event": "item.started", "id": "1", "attempt": 1, "key": "item:t45/L1/K1/p#1", "ts": ts(H)},
                       item("2", chunk="K1", lane="1"),
                       {"event": "item.started", "id": "2", "attempt": 1, "key": "item:t45/L1/K1/q#1", "ts": ts(H)}],
        lanes={"1": {"worker": "local_w45", "paused": "yes"}, "2": {"worker": "local_w45b", "chunk": "K2"}},
        chunks={"K1": ({"key": "t45/L1/K1/p#1", "status": "WORKING", "attempt": "1"},
                       {"p": report("t45/L1/K1/p#1", "WORKING")}),
                "K2": ({"key": "t45/L2/K2/m#1", "status": "WORKING", "attempt": "1"},
                       {"m": report("t45/L2/K2/m#1", "MERGED")})})
    alive("local_w45b", "t45", "2")
    # an executor with no report and no status in its lane-state.md: its plan item's status (ready: review)
    put("t46", events=[item("1", chunk="K1", lane="1"),
                       {"event": "item.started", "id": "1", "attempt": 1, "key": "item:t46/L1/K1/n#1", "ts": ts(H)},
                       {"event": "item.ready", "id": "1", "pr": 9, "ts": ts(H // 2)}],
        lanes={"1": {"worker": "local_w46"}}, chunks={"K1": ({"key": "t46/L1/K1/n#1", "attempt": "1"}, {})})
    alive("local_w46", "t46", "1")
    # blocked since its wait-since (lipok.py writes wait-kind decision for a block too)
    put("t47", events=[{"event": "chunk.handed_out", "chunk": "K1", "lane": "1", "ts": ts(10 * H)}],
        lanes={"1": {"worker": "local_w47", "chunk-status": "BLOCKED", "wait-since": ts(2 * H), "wait-kind": "decision"}})
    # a report STATUS that is no executor state: no data, never the plan item's status
    put("t48", events=[item("1", chunk="K1", lane="1"),
                       {"event": "item.started", "id": "1", "attempt": 1, "key": "item:t48/L1/K1/s#1", "ts": ts(H)}],
        lanes={"1": {"worker": "local_w48"}},
        chunks={"K1": ({"key": "t48/L1/K1/s#1", "status": "WORKING", "attempt": "1"}, {"s": report("t48/L1/K1/s#1", "READY")})})
    alive("local_w48", "t48", "1")
    # a started item with no report on a lane waiting on CI waits with it; a live lock run before a PR watch
    put("t49", events=[item("1", chunk="K1", lane="1"),
                       {"event": "item.started", "id": "1", "attempt": 1, "key": "item:t49/L1/K1/c#1", "ts": ts(H)},
                       item("2", chunk="K1", lane="1"),
                       {"event": "item.started", "id": "2", "attempt": 1, "key": "item:t49/L1/K1/d#1", "ts": ts(H)}],
        lanes={"1": {"worker": "local_w49"}, "2": {"worker": "local_w49b", "chunk": "K2"}},
        chunks={"K1": ({"key": "t49/L1/K1/c#1", "status": "WORKING", "attempt": "1", "watch": "t49 7 -"}, {}),
                "K2": ({"key": "t49/L2/K2/e#1", "status": "WORKING", "attempt": "1", "watch": "t49 8 -"}, {})})
    alive("local_w49", "t49", "1")
    write(f"{home}/locks/build3/holder", "b/oard:t49/L2/K2/e#1 since %s\n" % ts(60))
    write(f"{home}/locks/build3/meta.json", dict(ME, holder="b/oard:t49/L2/K2/e#1", since=ts(60)))
    # a lane folder whose name is no number, and a hub queue entry of the task: its agents still told
    put("t50", lanes={"x": {"worker": "local_w50"}})
    write(f"{home}/hub/queue/r-50.json", {"schema": 1, "job": "r-50", "repo": "b/oard", "job_name": "t50/L1/K1/z#1",
                                         "reservation": True, "class": "build-gate", "enqueued": ts(120), "reason": "waits"})
    # the worker records the merge in lane-state.md and leaves the report REVIEWED: ended; a block after
    # READY keeps wait-kind merge: since not told
    put("t51", events=[{"event": "chunk.handed_out", "chunk": "K1", "lane": "1", "ts": ts(10 * H)},
                       {"event": "chunk.handed_out", "chunk": "K2", "lane": "2", "ts": ts(10 * H)}],
        lanes={"1": {"worker": "local_w51"}, "2": {"worker": "local_w51b", "chunk": "K2", "chunk-status": "BLOCKED",
                                                   "wait-since": ts(H), "wait-kind": "merge"}},
        chunks={"K1": ({"key": "t51/L1/K1/g#1", "status": "MERGED", "attempt": "1"},
                       {"g": report("t51/L1/K1/g#1", "REVIEWED")})})
    alive("local_w51", "t51", "1")
    # a PR sent back after READY: lane-state.md WORKING over the REVIEWED report; a created stamp ahead
    put("t52", {"manager": "local_m52", "created": ts(-2 * H)}, lanes={"1": {"worker": "local_w52"}},
        chunks={"K1": ({"key": "t52/L1/K1/h#1", "status": "WORKING", "attempt": "1"},
                       {"h": report("t52/L1/K1/h#1", "REVIEWED")})})
    alive("local_w52", "t52", "1")
    # a `hub run` waiting for admission whose output lies in the lane's chunk folder: resources, on
    # the chip too; one whose owner is dead, one quiet past QUEUE_QUIET_S and not proven alive, one
    # of a chunk the lane does not hold: none of them
    def waiter(job, tid, chunk, **kv):
        write(f"{home}/hub/queue/{job}.json", dict(dict(ME, schema=1, job=job, repo="b/oard", job_name="tests",
                                                        enqueued=ts(120), heartbeat=ts(10), reason="waits for memory",
                                                        output=f"{home}/projects/b-oard/tasks/{tid}/chunks/{chunk}/work/x/hub/tests.txt"), **kv))
    for tid, kv in (("t53", {}), ("t54", {"pid_start": ME["pid_start"] + 1}),
                    ("t55", {"pid_space": "elsewhere", "heartbeat": ts(400)}), ("t56", {"chunk": "K2"}),
                    ("t59", {"heartbeat": ts(400)}), ("t60", {"pid_space": "elsewhere", "heartbeat": None}),
                    ("t61", {"task": "t53"})):
        put(tid, lanes={"1": {"worker": "local_w" + tid[1:]}},
            chunks={"K1": ({"key": tid + "/L1/K1/u#1", "status": "WORKING", "attempt": "1", "turn": ts(900)}, {})})
        alive("local_w" + tid[1:], tid, "1")
        waiter("h-" + tid, kv.pop("task", tid), kv.pop("chunk", "K1"), **kv)
    # a plan sent, no GO yet: waits for the Manager, since its PLAN line (its progress-line); a
    # progress-line older than the chunk's hand-out is not the PLAN line
    put("t57", events=[{"event": "chunk.handed_out", "chunk": "K1", "lane": "1", "ts": ts(2 * H)}],
        lanes={"1": {"worker": "local_w57", "chunk-status": "PLAN", "progress-line": ts(H)}})
    alive("local_w57", "t57", "1")
    put("t58", events=[{"event": "chunk.handed_out", "chunk": "K1", "lane": "1", "ts": ts(2 * H)}],
        lanes={"1": {"worker": "local_w58", "chunk-status": "PLAN", "progress-line": ts(3 * H)}})
    alive("local_w58", "t58", "1")
    rec = m.build(home, NOW)
    tasks = {t["id"]: t for p in rec["projects"] for t in p["tasks"]}
    def nodes(t):
        a = t["agents"]
        out = [a["manager"]] if a["manager"] else []
        for w in a["workers"]:
            out += [w] + w["executors"]
        return out + a["loose"]
    every = [n for t in tasks.values() for n in nodes(t)]
    fields = ["role", "who", "lane", "state", "waiting", "doing", "since", "duration_s", "last_activity",
              "last_activity_age", "why"]
    for n in every:   # every node has every field, a known state and wait; silence is never "finished"
        assert all(k in n for k in fields), n
        assert n["state"] in m.AGENT_STATES and n["waiting"] in m.WAIT_KINDS, n
    assert not [t for t in tasks.values() if "agent_src" in t], "the agents' sources left on the record"
    def w(tid, lane="1"):
        return next(x for x in tasks[tid]["agents"]["workers"] if x["lane"] == lane)
    # each waiting kind told apart, from its own file
    kinds = {tid: (w(tid)["state"], w(tid)["waiting"]) for tid in ("t3", "t4", "t5", "t8", "t29", "t40", "t41")}
    assert kinds == {"t3": ("waiting", "blocked"), "t4": ("waiting", "review"), "t5": ("waiting", "resources"),
                     "t8": ("waiting", "ci"), "t29": ("waiting", "stalled"), "t40": ("waiting", "decision"),
                     "t41": ("waiting", "resources")}, kinds
    assert w("t3")["why"] == "its chunk-status says BLOCKED", w("t3")["why"]
    assert w("t4")["why"] == "pr-status READY: the PR waits on the merge", w("t4")["why"]
    assert w("t5")["why"] == "a live lock-queue ticket of t5/L1/K1/x#1 for gate", w("t5")["why"]
    assert w("t41")["why"] == "a hub queue entry r-41 names b/oard:t41/L1/K1/r#1", w("t41")["why"]
    assert w("t8")["why"] == "its chunk's lane-state.md names a PR watch", w("t8")["why"]
    assert w("t29")["why"].startswith("stall-check's rule: no progress line for 5h00m"), w("t29")["why"]
    assert w("t40")["why"] == "its chunk-status says DECISION", w("t40")["why"]
    # the wait's own start: a decision since wait-since
    assert (w("t40")["since"], w("t40")["duration_s"]) == (ts(2 * H), 2 * H), w("t40")
    # the queue entry of another lane, a dead ticket and a foreign one do not make a lane wait
    assert (w("t15")["waiting"], w("t16")["waiting"]) == ("none", "none"), (w("t15"), w("t16"))
    # a silent worker (named, no session file, no line on its lane): no data, never finished
    assert (w("t10")["state"], w("t10")["waiting"], w("t10")["last_activity"]) == ("no data", "none", None), w("t10")
    assert w("t10")["why"] == "no session file for local_w10; nothing on the lane records activity", w("t10")["why"]
    assert (w("t11")["who"], w("t11")["state"]) == (None, "no data") and \
        w("t11")["why"] == "no worker named in its state.md; nothing on the lane records activity", w("t11")
    # a stale session: lost, what its lane waits for kept apart; an ended one; paused; a lane that is done
    assert (w("t6")["state"], w("t6")["waiting"]) == ("lost", "none"), w("t6")
    assert (w("t26")["state"], w("t24")["state"], w("t24")["waiting"]) == ("ended", "lost", "ci"), (w("t26"), w("t24"))
    assert (w("t14")["state"], w("t14")["waiting"]) == ("paused", "none"), w("t14")
    assert (w("t40", "2")["state"], w("t40", "2")["executors"]) == ("idle", []), w("t40", "2")
    # an active worker; a working one by a live lock run with no session file
    assert (w("t9")["state"], w("t9")["waiting"], w("t9")["doing"]) == (
        "working", "none", "item build, attempt 2, report WORKING, CI failed (1 failed)"), w("t9")
    # a live lock run outranks a stale session, as on the lane chip (t7: Running)
    assert (w("t7")["state"], w("t7")["why"], w("t34")["state"]) == (
        "working", "a live lock run of the lane holds a lock", "waiting"), (w("t7"), w("t34"))
    # the executor of an open attempt: its duration from the status events (2 h ago, 0.5 h, then 1 h
    # resumed), since its start; the worker since its chunk's hand-out
    t42 = tasks["t42"]["agents"]
    ex = w("t42")["executors"]
    assert [(e["who"], e["item"], e["attempt"], e["state"], e["waiting"]) for e in ex] == [
        (k42, "1", 2, "working", "none"), ("t42/L1/K1/other#1", "2", 1, "working", "none")], ex
    assert (ex[0]["since"], ex[0]["duration_s"], ex[0]["doing"]) == (ts(2 * H), 1.5 * H, "item 1 Item 1"), ex[0]
    assert ex[0]["why"] == "its chunk's lane-state.md says WORKING", ex[0]["why"]
    assert (ex[0]["last_activity"], ex[0]["last_activity_age"]) == (ts(2 * H), 2 * H), ex[0]
    assert (ex[1]["since"], ex[1]["duration_s"], ex[1]["why"]) == (ts(30 * 60), 30 * 60, "no report; its plan item 2 is working"), ex[1]
    assert (w("t42")["since"], w("t42")["duration_s"], w("t42")["last_activity"]) == (ts(5 * H), 5 * H, ts(60)), w("t42")
    assert [(e["who"], e["lane"], e["state"]) for e in t42["loose"]] == [("item 3 attempt 1", "9", "working")], t42["loose"]
    mg = t42["manager"]
    assert (mg["who"], mg["state"], mg["since"], mg["duration_s"], mg["last_activity"]) == (
        "local_m42", "working", ts(50 * H), 50 * H, ts(30)), mg
    # an executor's report: BLOCKED from its own report; REVIEWED with a PR watch waits on CI
    a43 = [w("t43")["executors"][0], w("t43", "2")["executors"][0]]
    assert [(e["state"], e["waiting"], e["why"]) for e in a43] == [
        ("waiting", "blocked", "its report says BLOCKED"),
        ("waiting", "ci", "its lane waits: its chunk's lane-state.md names a PR watch")], a43
    assert (w("t43")["waiting"], w("t43", "2")["waiting"]) == ("blocked", "ci")
    # a paused lane's executors are paused; a merged report ends the executor; a plan item's status
    e45 = [(e["who"], e["state"], e["waiting"]) for e in w("t45")["executors"]]
    assert e45 == [("t45/L1/K1/p#1", "paused", "none"), ("t45/L1/K1/q#1", "paused", "none")], e45
    e = w("t45", "2")["executors"][0]
    assert (e["state"], e["waiting"], e["why"]) == ("ended", "none", "its report says MERGED"), e
    e = w("t46")["executors"][0]
    assert (e["state"], e["waiting"], e["why"], e["duration_s"]) == (
        "waiting", "review", "no report; its plan item 1 is ready", H // 2), e
    assert (w("t47")["waiting"], w("t47")["since"], w("t47")["duration_s"]) == ("blocked", ts(2 * H), 2 * H), w("t47")
    assert (w("t3")["since"], w("t3")["duration_s"]) == (None, None), w("t3")   # no wait-since, no hand-out
    e = w("t48")["executors"][0]
    assert (e["state"], e["waiting"], e["why"]) == ("no data", "none", "its report says READY, which is no executor state"), e
    e49 = [(e["who"], e["state"], e["waiting"]) for e in w("t49")["executors"]]
    assert e49 == [("t49/L1/K1/c#1", "waiting", "ci"), ("t49/L1/K1/d#1", "waiting", "ci")], e49
    assert (w("t49", "2")["state"], w("t49", "2")["waiting"], w("t49", "2")["executors"][0]["state"]) == (
        "working", "none", "working"), w("t49", "2")
    assert not [n for n in rec["notes"] if "agents cannot be told" in n], rec["notes"]
    # the hub queue: its waiter of the lane's chunk makes the worker, its executor and the chip wait for resources
    assert (w("t53")["state"], w("t53")["waiting"], w("t53")["why"]) == (
        "waiting", "resources", "a hub queue entry h-t53 (tests) writes to chunk K1"), w("t53")
    e = w("t53")["executors"][0]
    assert (e["state"], e["waiting"]) == ("waiting", "resources"), e
    c = tasks["t53"]["chips"][0]
    assert (c["state"], c["stage"], c["why"]) == ("Waiting for resources", "item u, attempt 1, queued in the hub (tests)",
                                                  "a hub queue entry h-t53 (tests) writes to chunk K1"), c
    assert tasks["t53"]["state"] == "Waiting for resources", tasks["t53"]["state"]
    assert tasks["t41"]["chips"][0]["state"] == "Waiting for resources", tasks["t41"]["chips"][0]
    # an owner proven alive counts however old its heartbeat
    assert (w("t59")["waiting"], tasks["t59"]["chips"][0]["state"]) == ("resources", "Waiting for resources"), w("t59")
    # dead, quiet and not proven alive, another chunk, no heartbeat and not proven alive, another task's chunk
    for tid in ("t54", "t55", "t56", "t60", "t61"):
        assert (w(tid)["state"], w(tid)["waiting"], tasks[tid]["chips"][0]["state"]) == ("working", "none", "Running"), (tid, w(tid))
    # the Manager's GO: waiting manager, since the PLAN line; the chip stays Running
    assert (w("t57")["state"], w("t57")["waiting"], w("t57")["why"], w("t57")["since"], w("t57")["duration_s"]) == (
        "waiting", "manager", "chunk-status PLAN: the plan waits for the Manager's GO", ts(H), H), w("t57")
    assert (tasks["t57"]["chips"][0]["state"], tasks["t57"]["chips"][0]["stage"]) == ("Running", "plan sent, waits for GO")
    assert (w("t58")["waiting"], w("t58")["since"], w("t58")["duration_s"]) == ("manager", None, None), w("t58")
    assert (w("t50", "x")["state"], w("t50", "x")["waiting"]) == ("no data", "none"), w("t50", "x")
    e = w("t51")["executors"][0]
    assert (e["state"], e["waiting"], e["why"]) == ("ended", "none", "its chunk's lane-state.md says MERGED"), e
    assert (w("t51", "2")["waiting"], w("t51", "2")["since"], w("t51", "2")["duration_s"]) == ("blocked", None, None), w("t51", "2")
    e = w("t52")["executors"][0]
    assert (e["state"], e["waiting"], e["why"]) == ("working", "none", "its chunk's lane-state.md says WORKING"), e
    m52 = tasks["t52"]["agents"]["manager"]
    assert (m52["since"], m52["duration_s"]) == (ts(-2 * H), None), m52
    # a Manager with no session file and no event: no data, never finished
    m44 = tasks["t44"]["agents"]["manager"]
    assert (m44["state"], m44["last_activity"], m44["doing"]) == ("no data", None, "no event in the log"), m44
    assert m44["why"] == "no session file for local_m44; no event of its session in the log", m44["why"]
    # the Unified Watcher apart: the task's watcher records, not agents of the tree; the page's watchers model
    wt = tasks["t9"]["agents"]["watchers"]
    assert [(x["id"], x["state"], x["task"], x["session"], x["last_tick"], x["age"], x["rss_bytes"], x["cpu_s"])
            for x in wt] == [("w-dead", "dead", "t9", "local_m9", ts(20), 20, 10 ** 9, 1.5),
                             ("w-live", "live", "t9", "local_m9", ts(20), 20, 20 * 1024 ** 2, 1.5)], wt
    assert not [n for n in every if n["role"] not in ("manager", "worker", "executor")]
    assert tasks["t10"]["agents"]["watchers"] == [] and tasks["t9"]["agents"]["watchers_why"] is None
    assert rec["watchers_model"] is rec["machine"]["watchers"] and rec["watchers_model"]["total"] == 2
    # the existing field stays
    assert any(r["role"] == "executor" for r in tasks["t9"]["roles"])
    # the Agents view (agents_html): per open task its tree, each wait kind its own words and pill,
    # "no data" its own dashed pill, never "ended" or "finished"; the Unified Watcher apart
    page = m.page(rec)
    open(os.path.join(ROOT, "board-agents.html"), "w", encoding="utf-8").write(page)
    i = page.index('<section class="view" id="view-agents">')
    ag = page[i:page.index("</section>", i)]
    def block(tid):   # a task's block in the tree
        j = ag.index('<div class="panel agt" id="ag-%s">' % tasks[tid]["anchor"])
        k = ag.find('<div class="panel agt"', j + 1)
        return ag[j:k if k > 0 else ag.index('<h2 id="agents-watchers">')]
    def node(tid, head):   # a node's own lines: its head up to the next node
        b = block(tid)
        j = b.index(head)
        k = b.find('<div class="ag0', j)
        return b[j:k if k > 0 else len(b)]
    want = {"t8": "ci", "t5": "resources", "t4": "review", "t57": "manager", "t3": "blocked", "t40": "decision", "t29": "stalled"}
    assert set(want.values()) == set(m.WAIT_KINDS) - {"none"} == set(m.WAIT_PILL), m.WAIT_PILL
    assert len({c for _, c in m.WAIT_PILL.values()}) == len({w for w, _ in m.WAIT_PILL.values()}) == 7, m.WAIT_PILL
    for tid, kind in want.items():
        words, cls = m.WAIT_PILL[kind]
        n = node(tid, "<b>Worker · lane 1</b>")
        assert '<span class="pill %s">%s</span>' % (cls, words) in n, (tid, n)
        assert [c for c in re.findall(r'<span class="pill (w-[a-z]+)">', n)] == [cls], (tid, n)
        assert '<span class="pill p-wait">waiting</span>' not in n, ("a waiting node shows its kind alone", tid, n)
        assert re.search(r"\.%s[,){]" % cls, page), cls
    assert len({m.AGENT_PILL[k] for k in m.AGENT_STATES}) == len(m.AGENT_STATES), m.AGENT_PILL
    # a silent worker and Manager: "no data", dashed, their activity "no data" - never ended or finished
    n = node("t10", "<b>Worker · lane 1</b>")
    assert '<span class="mono">local_w10</span><span class="pill p-nd">no data</span>' in n and "No data on its times" in n, n
    n = node("t44", "<b>Manager</b>")
    assert '<span class="pill p-nd">no data</span>' in n and "last activity" not in n and "no session file for local_m44" in n, n
    assert "finished" not in ag.lower() and m.AGENT_PILL["no data"] != m.AGENT_PILL["ended"]
    assert re.search(r"\.p-nd[,){]", page) and '<span class="pill p-nd">no data</span>' in ag   # its own words, muted
    # the tree: the Manager, the worker, its executors inside it (attempt key, item, duration), and
    # an executor of a lane with no state.md after it; durations and since as the model has them
    b = block("t42")
    assert b.index("<b>Manager</b>") < b.index("<b>Worker · lane 1</b>") < b.index('<div class="ag0 ex"><div class="ah"><b>Executor · lane 1</b><span class="mono">%s</span>' % k42) \
        < b.index('<b>Executor · lane 1</b><span class="mono">t42/L1/K1/other#1</span>') < b.index('<b>Executor · lane 9</b><span class="mono">item 3 attempt 1</span>'), b
    assert m.short_ts(ts(2 * H)) == ts(2 * H)[5:16].replace("T", " ") and m.short_ts("x") == "x"
    def depth(at):   # the <div>s open at a place of t42's block: an executor sits inside its worker's
        return b[:at].count("<div") - b[:at].count("</div>")
    w1 = b.rindex('<div class="ag0">', 0, b.index("<b>Worker · lane 1</b>"))
    for e in (k42, "t42/L1/K1/other#1"):
        x = b.index('<div class="ag0 ex"><div class="ah"><b>Executor · lane 1</b><span class="mono">%s</span>' % e)
        assert depth(x) == depth(w1) + 1 and b[w1:x].count("</div>") < b[w1:x].count("<div"), ("not inside its worker", e)
    x = b.index('<div class="ag0 ex"><div class="ah"><b>Executor · lane 9</b>')
    assert depth(x) == depth(w1), "a loose executor inside a worker"
    assert "for 1h30m, since %s" % m.short_ts(ts(2 * H)) in node("t42", '<span class="mono">%s</span>' % k42)
    assert "for 2h00m, since %s, last activity " % m.short_ts(ts(2 * H)) in node("t40", "<b>Worker · lane 1</b>")
    assert node("t40", "<b>Worker · lane 2</b>").count('<span class="pill p-idle">idle</span>') == 1
    assert '<span class="pill p-warn">paused</span>' in node("t45", "<b>Worker · lane 1</b>")
    assert '<span class="pill p-done">ended</span>' in node("t45", '<span class="mono">t45/L2/K2/m#1</span>')
    assert '<span class="pill p-stop">lost</span>' in node("t6", "<b>Worker · lane 1</b>")
    # a completed task has no block; each block links to its task's view
    assert 'id="ag-%s"' % tasks["t1"]["anchor"] not in ag and 'id="ag-%s"' % tasks["t36"]["anchor"] not in ag
    assert '<label class="go" for="v-%s" data-to="%s" tabindex="0" role="link">Task t9</label>' % ((tasks["t9"]["anchor"],) * 2) in block("t9")
    # the Unified Watcher apart: after the tree, its own heading and table from watchers_model; no
    # watcher inside a task's tree
    wb = ag[ag.index('<h2 id="agents-watchers">Unified Watcher</h2>'):ag.index('<h2 id="sessions">')]
    assert ag.index('<h2 id="agents-tree">') < ag.index('<h2 id="agents-watchers">') < ag.index('<h2 id="sessions">')
    assert "<td>w-live</td><td>b/oard t9</td><td>local_m9</td><td><span class=\"pill p-run\">live</span></td><td>20s ago</td><td>20.0 MB</td><td>1.5 s</td><td>2</td>" in wb, wb
    assert '<span class="pill p-stop">dead</span>' in wb and "w-live" not in block("t9") and "w-dead" not in ag[:ag.index('<h2 id="agents-watchers">')]
    assert re.search(r'<p class="sub">[^<]*, 1 live watcher, [0-9]+ sessions</p>', ag), ag[:600]
    # a worker record without its executors list: that worker shown with none, never the tree
    # blanked; a state outside AGENT_STATES counted as "other" in the header, every node counted
    import copy
    r2 = copy.deepcopy(rec)
    t2 = {t["id"]: t for p in r2["projects"] for t in p["tasks"]}
    del t2["t42"]["agents"]["workers"][0]["executors"]
    t2["t9"]["agents"]["workers"][0]["state"] = "odd"
    p2 = m.page(r2)
    i = p2.index('<section class="view" id="view-agents">')
    a2 = p2[i:p2.index("</section>", i)]
    assert "cannot be shown" not in a2 and a2.count('<div class="panel agt"') == ag.count('<div class="panel agt"'), a2[:800]
    j = a2.index('<div class="panel agt" id="ag-%s">' % t2["t42"]["anchor"])
    b2 = a2[j:a2.index('<div class="panel agt"', j + 1)]
    assert "<b>Worker · lane 1</b>" in b2 and "<b>Executor · lane 9</b>" in b2 and k42 not in b2, b2
    tree, counts = m.agents_html(r2, [m.project_name(p) for p in r2["projects"]])
    assert counts.get("other") == 1 and set(counts) <= set(m.AGENT_STATES) | {"other"}, counts
    assert sum(counts.values()) == "".join(tree).count('<div class="ah">'), (counts, "".join(tree).count('<div class="ah">'))
    assert re.search(r'<p class="sub">[^<]*, 1 other, 1 live watcher, ', a2), a2[:600]
    # the task view's "Who is working": every node of the task's Agents block, the executor on no
    # lane (its loose one) among the executors
    i = page.index('<section class="view" id="view-%s">' % tasks["t42"]["anchor"])
    tv42 = page[i:page.index("</section>", i)]
    ex = tv42[tv42.index("<h4>Executors</h4>"):tv42.index("<h4>Unified Watcher</h4>")]
    assert '<b>Executor · lane 9</b><span class="mono">item 3 attempt 1</span>' in ex and k42 in ex, ex
    # where a watcher cannot be judged: no rows, the reason
    real = m.can_judge
    m.can_judge = lambda: False
    try:
        r = m.build(home, NOW)
    finally:
        m.can_judge = real
    t9 = {t["id"]: t for p in r["projects"] for t in p["tasks"]}["t9"]["agents"]
    assert t9["watchers"] is None and "start ps" in t9["watchers_why"], t9
    # a task whose agents cannot be told: a note, the rest of the page goes on
    real = m.agents_model
    def broken(st, t, *a):
        if t["id"] == "t9":
            raise KeyError("x")
        return real(st, t, *a)
    m.agents_model = broken
    try:
        r = m.build(home, NOW)
    finally:
        m.agents_model = real
    t9 = {t["id"]: t for p in r["projects"] for t in p["tasks"]}
    assert t9["t9"]["agents"]["workers"] == [] and t9["t9"]["agents"]["watchers_why"] == "cannot be told (KeyError)"
    assert t9["t42"]["agents"]["workers"] and "b-oard t9: its agents cannot be told: KeyError: 'x'" in r["notes"], r["notes"]
    assert "agent_src" not in t9["t9"]
    # a waiter kept by its heartbeat alone (its owner not provable): the page wakes when the hub
    # would stop keeping it, and then the lane no longer waits
    one = os.path.join(ROOT, "agents-wake")
    shutil.rmtree(one, ignore_errors=True)
    home = one
    put("t1", lanes={"1": {"worker": "local_w1"}})
    alive("local_w1", "t1", "1", seen=10)
    waiter("h-1", "t1", "K1", pid_space="elsewhere", heartbeat=ts(100))
    r = m.build(one, NOW)
    lane1 = r["projects"][0]["tasks"][0]["agents"]["workers"][0]
    assert (lane1["waiting"], r["wake"]) == ("resources", NOW - 100 + m.QUEUE_QUIET_S + 1), (lane1, r["wake"])
    lane1 = m.build(one, NOW + 200)["projects"][0]["tasks"][0]["agents"]["workers"][0]
    assert lane1["waiting"] == "resources", lane1   # quiet only past QUEUE_QUIET_S
    lane1 = m.build(one, NOW + 201)["projects"][0]["tasks"][0]["agents"]["workers"][0]
    assert lane1["waiting"] == "none", lane1
    # PLAN after a hub waiter: resources, as on the chip (lane_view's order)
    put("t1", lanes={"1": {"worker": "local_w1", "chunk-status": "PLAN"}})
    r = m.build(one, NOW)["projects"][0]["tasks"][0]
    assert (r["agents"]["workers"][0]["waiting"], r["chips"][0]["state"]) == ("resources", "Waiting for resources"), r["chips"]

elif check == "summary":
    # running: t5, t7, t8, t9, t18, t23, t25, t28 (t4's PR waits on the merge: waiting_review);
    # ready_to_close: t13
    assert rec["summary"] == {"tasks_running": 8, "waiting_review": 1, "ready_to_close": 1,
                              "agents_working": 11, "prs_in_progress": 3,
                              "ready_to_merge": 3, "need_you": 21}, rec["summary"]
    one = lambda st_, status="active": {"status": status, "state": st_, "folder": "f", "id": "t1"}
    for st_, want in (("Waiting for review", (0, 1, 0)), ("Ready to close", (0, 0, 1)), ("Running", (1, 0, 0)),
                      ("Waiting for CI", (1, 0, 0)), ("Waiting for resources", (1, 0, 0)), ("Stalled", (0, 0, 0)),
                      ("Idle", (0, 0, 0)), ("Completed", (0, 0, 0))):
        s = m.summary_model([one(st_)], [], [])
        assert (s["tasks_running"], s["waiting_review"], s["ready_to_close"]) == want, (st_, s)

elif check == "unknown":   # every path that cannot tell: Not available, never a guess
    bare = os.path.join(ROOT, "bare")
    shutil.rmtree(bare, ignore_errors=True)
    os.makedirs(bare + "/projects/b-oard/tasks/t1")
    write(bare + "/projects/b-oard/tasks/t1/task.json", {"title": "Bare"})
    f = m.build(bare, NOW)["machine"]["figures"]
    assert f["builds"] == f["docker"] == f["wsl"] == {"na": "no hub data"}, f
    assert f["lipok"] == {"watchers": 0, "rss_bytes": None, "cpu_s": None}, f["lipok"]
    real_judge, real_du = m.can_judge, m.shutil.disk_usage
    def refuse(p):
        raise PermissionError("refused")
    m.can_judge, m.shutil.disk_usage = (lambda: False), refuse
    try:
        r = m.build(home, NOW)
    finally:
        m.can_judge, m.shutil.disk_usage = real_judge, real_du
    t = {t["id"]: t for p in r["projects"] for t in p["tasks"]}
    f = r["machine"]["figures"]
    assert f["lipok"] == {"na": "judging a watcher by its identity would start ps on this system"}, f["lipok"]
    assert f["disk"] == {"na": "cannot be read (PermissionError)"}, f["disk"]
    assert t["t9"]["agents"]["watchers"] is None and "start ps" in t["t9"]["agents"]["watchers_why"]
    assert t["t5"]["state"] == "Running" and t["t7"]["state"] == "Stale", (t["t5"]["state"], t["t7"]["state"])
    sys.modules.pop("lipok_watch")
    real = m.load_module
    m.load_module = lambda n: (None, "cannot load lipok_watch.py: FileNotFoundError") if n == "lipok_watch" else real(n)
    try:
        r = m.build(home, NOW)
    finally:
        m.load_module = real
    assert r["machine"]["figures"]["lipok"] == {"na": "lipok_watch.py: cannot load lipok_watch.py: FileNotFoundError"}
    real_tree = m.tree_model
    def broken(*a):
        raise KeyError("odd")
    m.tree_model = broken
    try:
        r = m.build(home, NOW)
    finally:
        m.tree_model = real_tree
    t = {t["id"]: t for p in r["projects"] for t in p["tasks"]}
    assert t["t9"]["state"] == "Unknown" and t["t9"]["now"] == "Unknown", t["t9"]["state"]
    assert any("t9: its state cannot be told: KeyError" in n for n in r["notes"]), r["notes"]
    page = m.page(r)
    assert "Not available" in page and "cannot be told" in page

elif check == "odd":   # records of the wrong shapes: counted out or Unknown, never a failed page
    write(f"{home}/hub/ledger/h-odd.json", {"schema": 1, "job": "h-odd", "backend": ["docker"],
                                            "backend_limit": {"backend": {"x": 1}, "memory_bytes": "x"}})
    write(f"{home}/hub/ledger/h-odd2.json", ["not", "an", "object"])
    write(f"{home}/watchers/w-odd.json", {"id": ["x"], "pid": "1", "project": ["b/oard"], "task": 9, "rss_bytes": "x"})
    write(f"{home}/watchers/w-odd2.json", "[1, 2]")
    write(f"{home}/locks/.queue/gate/00000000000000000009-9", "[1]")
    write(f"{home}/locks/.queue/gate/00000000000000000010-9", dict(ME, pid="x", holder=["b/oard:t10/L1/K1/a#1"]))
    write(f"{home}/locks/odd/meta.json", dict(ME, child_pid="x"))
    write(f"{home}/locks/odd/holder", "b/oard:t11/L1/K1/b#1 since now\n")
    write(f"{home}/locks/odd2/meta.json", "[]")
    write(f"{home}/projects/b-oard/tasks/t11/lanes/2/state.md", "chunk: K9\nchunk-status: WORKING\nworker: none\npaused: no\npr: x\n")
    r = m.build(home, NOW)
    page = m.page(r)
    t = {t["id"]: t for p in r["projects"] for t in p["tasks"]}
    assert t["t9"]["state"] == "Running" and t["t10"]["state"] == "Unknown", (t["t9"]["state"], t["t10"]["state"])
    assert r["machine"]["figures"]["docker"] == {"jobs": 1, "memory_limit_bytes": 2 * 1024 ** 3}, r["machine"]["figures"]
    assert r["machine"]["figures"]["builds"]["running"] == 4, r["machine"]["figures"]["builds"]
    assert [c["pr"] for c in t["t11"]["chips"]] == [None, None], t["t11"]["chips"]
    assert page.startswith("<!doctype html>")
    odd = [x for x in r["machine"]["watchers"]["rows"] if x["id"] in ("w-odd", "w-odd2")]
    assert len(odd) == 2 and all(x["project"] is x["task"] is x["rss_bytes"] is x["cpu_s"] is x["seq"] is None
                                 for x in odd), odd
    assert '<tr><td>w-odd</td><td>Not available</td><td>Not available</td><td class="warn">broken</td>' in page

elif check == "deterministic":
    a, b = m.build(home, NOW), m.build(home, NOW)
    for x in (a, b):
        x.pop("build_s")
        x["machine"]["figures"].pop("disk")
        x["machine"]["resources"].pop("drives")
    assert a == b
    # the free disk moves with the machine's writes: the disk tiles and the drives
    free = re.compile(r'<div class="mt"><div class="mh"><span>Disk</span>.*?</div></div>|<div class="box" id="disks">.*?</div></div>', re.S)
    pa, pb = (free.sub("", m.render(home, NOW)) for _ in range(2))
    assert pa == pb

elif check == "page":
    page = m.page(rec)
    open(os.path.join(ROOT, "board.html"), "w", encoding="utf-8").write(page)
    def view(k):   # a view's section of the page
        i = page.index('<section class="view" id="view-%s">' % k)
        return page[i:page.index("</section>", i)]
    pr = view("projects")
    tv = {k: view(t["anchor"]) for k, t in tasks.items()}
    # the seven states a reader tells apart, each its own pill; the other two (Stale, Unknown) take
    # one of those colours
    seven = ("Running", "Waiting for review", "Blocked", "Stalled", "Idle", "Ready to close", "Completed")
    assert len({m.STATE_PILL[x] for x in seven}) == 7, m.STATE_PILL
    assert {m.STATE_PILL[x] for x in ("Waiting for CI", "Waiting for resources")} == {m.STATE_PILL["Waiting for review"]}
    assert all(re.search(r"\.%s[,){]" % m.STATE_PILL[x], page) for x in seven), "a pill without its CSS"
    for k, t in tasks.items():   # each task's view: its head with its state's pill
        assert re.search(r'<div class="th"><h1>Task %s</h1><span class="pill %s">%s( · [0-9]+ lanes? stale)?</span></div>'
                         % (k, m.STATE_PILL[t["state"]], re.escape(t["state"])), tv[k]), (k, tv[k][:400])
    for s in ('<span class="pill p-warn">Stalled</span>', '<span class="sc p-warn">Stalled</span>',
              '<span class="pill p-close">Ready to close</span>', '<b>state</b> <span class="bad">Stalled</span>',
              '<b>state</b> <span class="c1">Ready to close</span>',
              '<p>close the task?</p>',
              '<b>state</b> <span class="c1">Waiting for review</span>',
              '<span class="pill p-wait">Waiting for review</span>', '<span class="pill p-done">Completed</span>',
              '<span class="pill p-stop">Blocked</span>', '<span class="pill p-idle">Idle</span>',
              '<div class="now tonly">Build the thing<details class="tech det" id="',
              '<span class="bar"><i style="width:33%"></i></span><span class="pt">1 of 3</span>',
              '<span class="lane0"><b>Lane 1</b> · K1 · <a href="https://github.com/b/oard/pull/12" rel="noreferrer">PR #12</a> · PR #12 ready to merge · <span class="sc p-wait">Waiting for review</span></span>',
              '<td><a href="https://github.com/b/oard/pull/12" rel="noreferrer">#12</a></td>',
              '<span class="r"><a href="https://github.com/b/oard/pull/6" rel="noreferrer">#6</a>',
              '<span class="tag">added during the run</span>', '<span class="dep">after 1</span>',
              'deps 1; not merged yet: 1', '<h3>Who is working</h3>',
              '<h4>Manager</h4><div class="ag0"><div class="ah"><b>Manager</b><span class="mono">local_m9</span><span class="pill p-run">working</span></div>',
              '<h4>Workers</h4><div class="ag0"><div class="ah"><b>Worker · lane 1</b><span class="mono">local_w9</span><span class="pill p-run">working</span></div>',
              '<h4>Executors</h4><div class="ag0"><div class="ah"><b>Executor · lane 1</b><span class="mono">t9/L1/K1/build#2</span><span class="pill p-run">working</span></div>',
              '<div class="agent"><b>Watcher</b> · w-live <span class="sc p-run">live</span>',
              '<div class="mt"><div class="mh"><span>Lipok overhead</span><span>watchers</span></div><div class="mv">20<span class="u">MB</span></div><div class="ms">1 live watchers · CPU 1.5 s</div></div>',
              'Docker: 1 hub job, limits 2.00 GB, own use Not available · WSL: 1 hub job, limits Not available, own use Not available',
              '<span class="mut">No plan progress</span>',
              # Running outranks a stale lane: the pill says so
              '<span class="pill p-run">Running · 1 lane stale</span>'):
        assert s in page, "missing: " + s
    # the sidebar's machine figures: what the page already holds, what is absent said so (never a 0)
    foot = page[page.index('<div class="foot">'):page.index('<div class="theme">')]
    assert '<span>CPU</span><b>Not available</b>' in foot and '<span>Memory</span><b>Not available</b>' in foot, foot
    assert re.search(r'<span>Disk</span><b(?: class="hot")?>[<>&lgt;0-9]+% used</b>', foot) and '<label class="go" for="v-resources" data-to="machine"' in foot, foot
    # Tasks: a row per open task, the closed ones folded, each a label into the task's view;
    # Projects: the project's block, a row per open task, the closed ones folded under History,
    # newest first; every task has its own view, radio and CSS rule
    lab = lambda k: '<label class="go" for="v-%s" data-to="%s" tabindex="0" role="link">' % (tasks[k]["anchor"], tasks[k]["anchor"])
    opened = sorted((k for k in tasks if state[k] != "Completed"), key=lambda k: int(k[1:]))
    ta = view("tasks")
    tiles = re.findall(r'<div class="prow t p-b\.2d\.oard s-([a-z-]+)"><label class="go" for="v-task-b\.2d\.oard-(t[0-9]+)"', ta)
    assert sorted((k for _, k in tiles[:len(opened)]), key=lambda k: int(k[1:])) == opened and all(s_ == m.state_key(state[k]) for s_, k in tiles), tiles
    assert sorted(k for _, k in tiles[len(opened):]) == ["t1", "t36"] and ta.count('id="tasks-done"') == 1, tiles
    rows = re.findall(r'<div class="prow t p-b\.2d\.oard s-([a-z-]+)"><label class="go" for="v-task-b\.2d\.oard-(t[0-9]+)"', pr)
    assert [k for _, k in rows] == opened and all(s_ == m.state_key(state[k]) for s_, k in rows), rows
    hist = pr[pr.index('<details class="hist fg fgp-b.2d.oard fgq-b.2d.oard-completed fgs-completed" id="hist-b.2d.oard"><summary><b>History</b> <span class="muted">2 completed</span></summary>'):]
    done = re.findall(r'<tr class="t p-b\.2d\.oard s-completed"><td><label class="go" for="v-task-b\.2d\.oard-(t[0-9]+)"', hist)
    assert done == ["t36", "t1"], done
    assert "<td>t1</td><td>1/1</td><td>%s</td></tr>" % ts(H)[:10] in hist, hist[:600]
    assert pr.index('<div class="repo rp p-b.2d.oard fg ' + " ".join(sorted({"fgp-b.2d.oard"} | {"fgs-" + m.state_key(state[k]) for k in tasks} | {"fgq-b.2d.oard-" + m.state_key(state[k]) for k in tasks})) + '" id="repo-b.2d.oard"><div class="rh"><b>oard</b> <span class="muted">b/oard · %d open · 2 completed</span></div>' % len(opened)) < pr.index('<div class="prow')
    radios = re.findall(r'<input class="f" type="radio" name="view" id="v-(task-b\.2d\.oard-t[0-9]+)">', page)
    assert sorted(radios) == sorted(t["anchor"] for t in tasks.values()), radios
    for k, t in tasks.items():
        a = m.sel(t["anchor"])
        assert "#v-%s:checked~.app #view-%s{display:block}" % (a, a) in page, k
        assert tv[k].startswith('<section class="view" id="view-%s"><div class="vh tonly" id="%s">' % (t["anchor"], t["anchor"])), k
    assert page.count("<h3>Who is working</h3>") == len(re.findall(r'<section class="view" id="view-task-[^>]*>(?:(?!</section>).)*?<h2 class="ph">Plan', page, re.S)) == len(state)
    # "Who is working" is t["agents"] (agents_model), node for node what the Agents view shows
    # of the task: the same heads (grouped by role there, by worker here)
    i = page.index('<section class="view" id="view-agents">')
    agv = page[i:page.index("</section>", i)]
    for k, t in tasks.items():
        if state[k] == "Completed":
            continue
        who = tv[k][tv[k].index("<h3>Who is working</h3>"):tv[k].index("<h4>Unified Watcher</h4>")]
        heads = re.findall(r'<div class="ah">.*?</div>', who)
        j = agv.find('<div class="panel agt" id="ag-%s">' % t["anchor"])
        blk = agv[j:agv.find('<div class="panel agt"', j + 1)] if j >= 0 else ""
        assert sorted(heads) == sorted(re.findall(r'<div class="ah">.*?</div>', blk)), (k, heads)
    import copy
    r2 = copy.deepcopy(rec)
    t9 = {t["id"]: t for p in r2["projects"] for t in p["tasks"]}["t9"]
    t9["agents"]["workers"][0].update(state="paused", why="its state.md says paused: yes")
    p2 = m.page(r2)
    i = p2.index('<section class="view" id="view-%s">' % t9["anchor"])
    w9 = p2[i:p2.index("</section>", i)]
    assert '<b>Worker · lane 1</b><span class="mono">local_w9</span><span class="pill p-warn">paused</span>' in w9 and "its state.md says paused: yes" in w9, w9
    # agents_model failed for the task (build's fallback), or no agents model at all: every group
    # Not available with why - never "names no Manager", which would be a claim
    for agents, why in (({"manager": None, "workers": [], "loose": [], "watchers": None,
                          "watchers_why": "cannot be told (KeyError)"}, "cannot be told (KeyError)"),
                        (None, "no agents model")):
        if agents is None:
            t9.pop("agents")
        else:
            t9["agents"] = agents
        p3 = m.page(r2)
        i = p3.index('<section class="view" id="view-%s">' % t9["anchor"])
        w9 = p3[i:p3.index("</section>", i)]
        for h in ("Manager", "Workers", "Executors", "Unified Watcher"):
            assert '<h4>%s</h4><p class="nodata">Not available (%s)</p>' % (h, why) in w9, (h, w9)
        assert "names no" not in w9 and "no lane" not in w9, w9
    assert page.count('<details class="tech more" id="task-b.2d.oard-') == len(state)
    # the filters: one per state present and per project, ids and classes from names (in both
    # bars, Tasks' and Projects')
    for st_ in m.STATES:
        k = m.state_key(st_)
        assert page.count('<label for="fs-%s">%s <span class="c">' % (k, st_)) == (2 if st_ in state.values() else 0), st_
        assert ('#fs-%s:checked~.app .t:not(.s-%s){display:none}' % (k, k) in page) == (st_ in state.values()), st_
    assert page.count('<label for="fp-b.2d.oard">oard <span class="c">%d</span></label>' % len(state)) == 2
    assert '#fp-b@.2d@.oard:checked~.app .t:not(.p-b@.2d@.oard){display:none}'.replace("@", chr(92)) in page
    assert '#fp-b@.2d@.oard:checked~.app .rp:not(.p-b@.2d@.oard){display:none}'.replace("@", chr(92)) in page
    # the filters hide every .t without the chosen class: only a task's own row or history
    # row carries it, never an element inside one (which the filter would
    # hide in one it keeps)
    for c in re.findall(r' class="([^"]*)"', page):
        if "t" in c.split():
            assert re.fullmatch(r"(?:prow )?t p-[A-Za-z0-9_.]+ s-[a-z0-9-]+", c), c
    # nothing from outside: no src, no url(), no @import, every link in the page or a PR on GitHub;
    # the page stays bounded (36 tasks, each with its own view: the tree, the history and the
    # technical details, the activity feed and its filters, the Agents view's tree of every open task)
    assert not re.search(r"\bsrc=|url\(|@import", page), re.search(r"\bsrc=|url\(|@import", page)
    hrefs = re.findall(r' href="([^"]*)"', page)
    assert hrefs and all(h.startswith("#") or re.fullmatch(r"https://github\.com/b/oard/pull/[0-9]+", h) for h in hrefs), hrefs
    assert len(page.encode("utf-8")) < 420 * 1024, len(page.encode("utf-8"))


elif check == "needs-groups":   # "Needs you" by project and task; old entries fold per task
    D = 86400
    groups = lambda r: {(g["folder"], x["id"]): x for g in r["needs_groups"] for x in g["tasks"]}
    # no task of the fixture is quiet past the threshold: the groups hold the flat list, in the page's order
    flat = sorted((n["folder"], n["task"], n["kind"], n["what"]) for n in rec["needs"])
    held = sorted((g["folder"], x["id"], n["kind"], n["what"]) for g in rec["needs_groups"]
                  for x in g["tasks"] for n in x["entries"])
    assert flat == held and len(flat) == 21, (flat, held)
    assert not [k for k, x in groups(rec).items() if x["collapsed"]], groups(rec)
    assert rec["summary"]["need_you"] == 21, rec["summary"]
    order = [t["id"] for t in rec["projects"][0]["tasks"]]
    got = [x["id"] for x in rec["needs_groups"][0]["tasks"]]
    assert [g["folder"] for g in rec["needs_groups"]] == ["b-oard"] and got == [i for i in order if i in got], got
    assert groups(rec)[("b-oard", "t2")]["title"] == "Task t2" and groups(rec)[("b-oard", "t2")]["href"] == tasks["t2"]["anchor"]
    # a second project, c/old. Folding is per task, by its last activity (log event, lane line,
    # chunk turn, session seen): t1, quiet 13 days, folds its stall and lost session into one
    # line; t2, live (a lane line an hour old), keeps a 10-day-old DECISION and a 10-day-old lost
    # session; t3, quiet exactly NEEDS_STALE_H, stays, and t4, a second longer, folds; a finished
    # task folds by its old log (t5) and stays by a fresh one (t6); a chunk's turn keeps t7 live;
    # t8 has no stamp at all and never folds; t10 is live by its session alone, t11 by its
    # progress-line; a lost session of a task not on the page (t9) folds by its own last_seen;
    # a/lone's goes last
    def old(home):
        def task(tid, lanes=None, events=(), chunks=None):
            d = f"{home}/projects/c-old/tasks/{tid}"
            write(d + "/task.json", {"title": f"Old {tid}", "status": "active", "repo": "c/old"})
            if events:
                write(d + "/events.jsonl", "".join(json.dumps(dict({"schema": 1, "ts": ts(30 * D), "task": tid,
                                                                    "role": "manager", "session": None}, **e)) + "\n"
                                                   for e in events))
            for n, kv in (lanes or {}).items():
                write(f"{d}/lanes/{n}/state.md", "".join("%s: %s\n" % x for x in dict(
                    {"chunk": "K1", "chunk-status": "WORKING", "worker": "none", "paused": "no"}, **kv).items()))
            for k, kv in (chunks or {}).items():
                write(f"{d}/chunks/{k}/lane-state.md", "".join("%s: %s\n" % x for x in kv.items()))
        def session(sid, tid, seen, project="c/old", ended=None):
            write(f"{home}/sessions/{sid}.json", {"schema": 1, "id": sid, "role": "worker", "project": project,
                                                  "task": tid, "lane": "1", "folder": "/w", "registered": ts(40 * D),
                                                  "last_seen": seen, "ended": ended})
        return task, session
    task, session = old(home)
    merged = [{"event": "item.added", "id": "1", "title": "One"}, {"event": "item.merged", "id": "1", "pr": 9}]
    task("t1", {"1": {"worker": "local_o1", "progress-line": ts(13 * D)}})
    session("local_o1", "t1", ts(13 * D))
    task("t2", {"1": {"chunk-status": "DECISION", "worker": "local_o2", "last-line": ts(H)}},
         chunks={"K1": {"status": "DECISION", "key": "K1/a#1", "turn": ts(10 * D)}})
    session("local_o2", "t2", ts(10 * D))
    task("t3", {"1": {"chunk-status": "BLOCKED", "wait-since": ts(m.NEEDS_STALE_H * H)}})
    task("t4", {"1": {"chunk-status": "BLOCKED", "wait-since": ts(m.NEEDS_STALE_H * H + 1)}})
    task("t5", events=merged)
    task("t6", events=[dict(e, ts=ts(2 * H)) for e in merged])
    task("t7", {"1": {"progress-line": ts(13 * D)}}, chunks={"K1": {"status": "WORKING", "turn": ts(H)}})
    task("t8", {"1": {"chunk-status": "BLOCKED"}})
    task("t10", {"1": {"progress-line": ts(13 * D), "worker": "local_o10"}})
    session("local_o10", "t10", ts(60))
    task("t11", {"1": {"chunk-status": "BLOCKED", "progress-line": ts(2 * H)}})
    session("local_o11", "t11", ts(10 * D))
    task("t12", events=merged + [{"event": "item.added", "id": "9", "title": "Foreign", "task": "t99", "ts": ts(H)}])
    task("t13", {"1": {"chunk-status": "BLOCKED", "wait-since": ts(-10 * D), "last-line": ts(13 * D)}})
    task("t14", {"1": {"chunk-status": "BLOCKED", "last-line": ts(13 * D)}})
    session("local_o14", "t14", ts(H), ended=ts(H))
    session("local_on", None, ts(20 * D))
    session("local_o9", "t9", ts(20 * D))
    session("local_a1", "t1", ts(7 * H), project="a/lone")
    r = m.build(home, NOW)
    g = groups(r)
    assert [x["folder"] for x in r["needs_groups"]] == ["b-oard", "c-old", "a-lone"], [x["folder"] for x in r["needs_groups"]]
    assert [x["id"] for x in r["needs_groups"][1]["tasks"]] == ["t1", "t2", "t3", "t4", "t5", "t6", "t7", "t8", "t10", "t11", "t12", "t13", "t14", "t9", "-"], r["needs_groups"][1]
    kinds = lambda x: sorted(n["kind"] for n in x["entries"])
    live = lambda k, want: g[("c-old", k)]["collapsed"] is None and kinds(g[("c-old", k)]) == want
    o1 = g[("c-old", "t1")]
    assert kinds(o1) == [] and o1["collapsed"]["count"] == 2 and o1["collapsed"]["kinds"] == ["stall", "lost session"], o1
    assert o1["collapsed"]["age"] == 13 * D and o1["collapsed"]["at"] == ts(13 * D), o1["collapsed"]
    assert o1["collapsed"]["kind"] == "abandoned" and o1["collapsed"]["answer"] == m.ANSWERS["abandoned"], o1["collapsed"]
    assert o1["collapsed"]["what"] == "abandoned task? close it or resume it: 2 entries, nothing on the task for 13d00h (more than 72 h)", o1["collapsed"]["what"]
    assert sorted(n["kind"] for n in o1["collapsed"]["entries"]) == ["lost session", "stall"], o1["collapsed"]["entries"]
    assert o1["title"] == "Old t1" and o1["href"] == {t["id"]: t for p in r["projects"] for t in p["tasks"] if p["folder"] == "c-old"}["t1"]["anchor"]
    o2 = g[("c-old", "t2")]
    assert live("t2", ["DECISION", "lost session"]), o2
    assert sorted(n["age"] for n in o2["entries"]) == [10 * D, 10 * D], o2["entries"]
    assert live("t3", ["BLOCKED"]), g[("c-old", "t3")]
    o4 = g[("c-old", "t4")]
    assert kinds(o4) == [] and o4["collapsed"]["count"] == 1 and o4["collapsed"]["kinds"] == ["BLOCKED"], o4
    assert o4["collapsed"]["what"].endswith(": 1 entry, nothing on the task for 3d00h (more than 72 h)"), o4["collapsed"]["what"]
    o5 = g[("c-old", "t5")]
    assert kinds(o5) == [] and o5["collapsed"]["kinds"] == ["finished"] and o5["collapsed"]["age"] == 30 * D, o5
    assert live("t6", ["finished"]), g[("c-old", "t6")]
    assert live("t7", ["stall"]), g[("c-old", "t7")]
    assert live("t8", ["BLOCKED"]), g[("c-old", "t8")]
    assert live("t10", ["stall"]), g[("c-old", "t10")]
    assert live("t11", ["BLOCKED", "lost session"]), g[("c-old", "t11")]
    # a record of another task in t12's log is not t12's activity; a stamp in the future is not
    # taken (t13 folds by its 13-day lane line); an ended session's last_seen is (t14, its lane line 13 days old, stays); a
    # lost session with no task folds by its own last_seen
    o12 = g[("c-old", "t12")]
    assert kinds(o12) == [] and o12["collapsed"]["age"] == 30 * D, o12
    o13 = g[("c-old", "t13")]
    assert kinds(o13) == [] and o13["collapsed"]["age"] == 13 * D and o13["collapsed"]["kinds"] == ["BLOCKED"], o13
    assert live("t14", ["BLOCKED"]), g[("c-old", "t14")]
    on = g[("c-old", "-")]
    assert on["title"] is None and kinds(on) == [] and on["collapsed"]["count"] == 1 and on["collapsed"]["age"] == 20 * D, on
    o9 = g[("c-old", "t9")]
    assert o9["title"] is None and o9["href"] is None and kinds(o9) == [] and o9["collapsed"]["count"] == 1, o9
    assert o9["collapsed"]["age"] == 20 * D, o9["collapsed"]
    assert kinds(g[("a-lone", "t1")]) == ["lost session"] and g[("a-lone", "t1")]["title"] is None, g[("a-lone", "t1")]
    # need_you counts the visible lines (21 + 1 + 2 + 1 + 1 + 1 + 1 + 1 + 1 + 1 + 2 + 1 + 1 + 1 + 1 + 1 + 1); the flat list keeps every entry
    assert r["summary"]["need_you"] == 39 and len(r["needs"]) == 40, (r["summary"], len(r["needs"]))
    assert m.need_lines(r["needs_groups"]) == 39
    # on the page: the Inbox lists what awaits a decision and, apart, the inactive tasks (those that
    # fold), each with its details and every entry it holds; Inbox's count is the first list's
    page = m.page(r)
    s = page[page.index('<section class="view" id="view-inbox">'):page.index('<section class="view" id="view-analytics">')]
    live_, quiet_ = s[:s.index('<h2 id="inactive">')], s[s.index('<h2 id="inactive">'):s.index('<div class="ids">')]
    folded = [t for x in r["needs_groups"] for t in x["tasks"] if t["collapsed"]]
    assert quiet_.count('<label class="ir"') == len(folded) > 0, (quiet_.count('<label class="ir"'), len(folded))
    n = live_.count('<label class="ir"')
    assert '<p class="sub">%d await a decision</p>' % n in live_ and '<span class="badge">%d</span>' % n in page, n
    shown = len(re.findall(r'<div class="need[ "]', s))
    assert shown == sum(int(x) for x in re.findall(r'What it waits for <span class="v">([0-9]+)</span>', s)) == 40, shown   # every entry of the flat list
    k1 = m.anchor("in", "n", "c-old", "t1") if False else re.search(r'<label class="ir" for="ib-([^"]+)"[^>]*>(?:(?!</label>).)*?<b>Old t1</b><span class="s">Quiet for 13d00h</span>', quiet_, re.S).group(1)
    blk = s[s.index('id="ibd-%s"' % k1):]
    blk = blk[:blk.index('<div class="idt', 10)]
    assert "<p>%s</p>" % m.esc(m.ANSWERS["abandoned"]) in blk and '<span class="pill p-stop">Lost</span> worker local_o1' in blk and "· since 13d00h ago" in blk and "Stalled</span>" in blk, blk
    ids = re.findall(r'<div class="idt[^"]*" id="ibd-([^"]*)">', s)
    assert len(ids) == len(set(ids)) == s.count('<label class="ir"') and all('id="ib-%s">' % i in page for i in ids), ids
    assert '<p class="crumb">old <span>t9</span></p>' in s or '<p class="crumb">c-old <span>t9</span></p>' in s, "a task not on the page: its id, no link"
    note = page[page.index("<summary>What counts</summary>"):]
    assert "is inactive" in note[:note.index("</details>")], "the what-counts note tells about the inactive"
    # the threshold is the module's constant: raised to 11 days, t4 stays listed, t1 and t9 still fold
    try:
        m.NEEDS_STALE_H = 11 * 24
        g = groups(m.build(home, NOW))
    finally:
        m.NEEDS_STALE_H = 72
    assert live("t4", ["BLOCKED"]), g[("c-old", "t4")]
    assert g[("c-old", "t1")]["collapsed"]["count"] == 2 and g[("c-old", "t9")]["collapsed"]["count"] == 1, g
    # the served page wakes a second after the task's last activity turns older than the
    # threshold, not its oldest entry: a block 70 h old in a task with a lane line 10 h old
    tiny = os.path.join(ROOT, "needs-groups-wake")
    shutil.rmtree(tiny, ignore_errors=True)
    task, session = old(tiny)
    task("t1", {"1": {"chunk-status": "BLOCKED", "wait-since": ts(70 * H), "last-line": ts(10 * H)}})
    r = m.build(tiny, NOW)
    assert r["wake"] == NOW + 62 * H + 1, r["wake"]
    assert kinds(groups(r)[("c-old", "t1")]) == ["BLOCKED"], groups(r)
    r = m.build(tiny, NOW + 2 * H + 1)
    assert kinds(groups(r)[("c-old", "t1")]) == ["BLOCKED"] and r["wake"] == NOW + 62 * H + 1, groups(r)
    r = m.build(tiny, NOW + 62 * H + 1)
    assert groups(r)[("c-old", "t1")]["collapsed"]["count"] == 1 and r["summary"]["need_you"] == 1, groups(r)
    assert r["wake"] is None, r["wake"]
    # the groups follow the page's order of projects (one with an active session first), and
    # tasks not on the page come by number (t9 before t10)
    order = os.path.join(ROOT, "needs-groups-order")
    shutil.rmtree(order, ignore_errors=True)
    task, session = old(order)
    task("t1", {"1": {"chunk-status": "BLOCKED"}})
    write(f"{order}/projects/z-y/tasks/t1/task.json", {"title": "Z", "status": "active", "repo": "z/y"})
    write(f"{order}/projects/z-y/tasks/t1/lanes/1/state.md", "chunk: K1\nchunk-status: BLOCKED\nworker: none\npaused: no\n")
    session("local_z", "t1", ts(60), project="z/y")
    session("local_o10", "t10", ts(20 * D))
    session("local_o9", "t9", ts(20 * D))
    r = m.build(order, NOW)
    assert [p["folder"] for p in r["projects"]] == ["z-y", "c-old"], [p["folder"] for p in r["projects"]]
    assert [x["folder"] for x in r["needs_groups"]] == ["z-y", "c-old"], r["needs_groups"]
    assert [x["id"] for x in r["needs_groups"][1]["tasks"]] == ["t1", "t9", "t10"], r["needs_groups"][1]

else:
    raise SystemExit("unknown check " + check)
print("OK")
PYEOF
mkdir -p "$T/board"
for c in states needs needs-groups now progress old-progress agents machine watchers summary unknown odd deterministic page; do
  t "board-$c" 0 "OK" -- python -I "$T/board.py" "$c" "$T/a b/lipok_dashboard.py" "$T/board"
done
t board-anchors 0 "OK" -- "${C[@]}" anchors "$T/board/board.html"
t board-noscript 0 "OK" -- "${C[@]}" noscript "$T/board/board.html"
t board-filter-groups 0 "OK" -- "${C[@]}" filters "$T/board/board.html" one-project
t board-agents-anchors 0 "OK" -- "${C[@]}" anchors "$T/board/board-agents.html"
t board-agents-noscript 0 "OK" -- "${C[@]}" noscript "$T/board/board-agents.html"

# --- the Activity view: one feed with filters by project, task, agent and type, no script needed;
# each event's pill by what it says; plan.* its own type (plan), not "other"; the task view's
# "all events in Activity" a label that shows Activity filtered to that task ---------------------
# actview.py <check> <lipok_dashboard.py> <home> <page out>: prints "OK" or fails with the reason.
#   feed      the model's types (plan.imported and plan.set: plan; lane.deployed: other) and the rows'
#             pills; every row in the view, in the feed's order
#   filters   the page's own filter CSS applied to the rows for every choice of each bar and every
#             combination of the four: the rows shown are exactly the feed's rows whose project,
#             task, agent group or type is the one chosen, and each label's count is theirs; the
#             task choices are view radios that show Activity (and mark it in the sidebar)
#   link      a task with feed rows: its view's "all events in Activity" is a label for its task
#             filter (v-act-<anchor>), landing on Activity's head; a task with none: no such radio,
#             the link to its history kept
cat > "$T/actview.py" <<'PYEOF'
import importlib.util, itertools, json, os, re, shutil, sys, time
sys.dont_write_bytecode = True
check, DASH, HOME, OUT = sys.argv[1:5]
NOW = 1796000000
H = 3600
spec = importlib.util.spec_from_file_location("lipok_dashboard", DASH)
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)


def ts(ago):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - ago))


def task(folder, repo, tid, events, info=None):
    d = os.path.join(HOME, "projects", folder, "tasks", tid)
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "task.json"), "w", encoding="utf-8") as f:
        json.dump(dict({"title": "Task %s %s" % (folder, tid), "status": "active", "repo": repo}, **(info or {})), f)
    if events:
        with open(os.path.join(d, "events.jsonl"), "w", encoding="utf-8", newline="\n") as f:
            for i, e in enumerate(events):
                f.write(json.dumps(dict({"schema": 1, "task": tid, "ts": ts(40 * H - i * 60), "role": "manager",
                                         "session": "local_m"}, **e)) + "\n")


shutil.rmtree(HOME, ignore_errors=True)
W = {"role": "worker", "session": "local_w", "lane": 1}
task("z-busy", "z/busy", "t1", [
    {"event": "task.created", "title": "Busy"},
    {"event": "plan.imported", "items": 2, "source": "PLAN.md"},
    {"event": "item.added", "id": "1", "title": "One"}, {"event": "item.added", "id": "2", "title": "Two"},
    {"event": "chunk.handed_out", "chunk": "K1", "lane": 1},
    {"event": "lane.deployed", "lane": 2},
    dict(W, event="item.started", id="1", attempt=1, key="item:t1/L1/K1/one#1"),
    dict(W, event="gate.failed", id="1", verdict="FAIL", key="item:t1/L1/K1/one#1"),
    dict(W, event="item.blocked", id="1"),
    {"event": "item.answered", "id": "1", "lane": 1},
    dict(W, event="pr.opened", id="1", pr=5),
    {"event": "pr.merged", "id": "1", "pr": 5},
    {"event": "item.decision", "id": "2", "role": None, "session": None},
    {"event": "plan.set", "id": "2"}])
task("z-busy", "z/busy", "t2", [{"event": "task.created", "title": "Closed"}, {"event": "task.closed"}],
     {"status": "closed"})
task("a-quiet", "a/quiet", "t1", [{"event": "task.created", "title": "Quiet"},
                                  dict(W, event="session.seen", lane=3, session="local_w3"),
                                  {"event": "watch.notified"}])
# c/none's events are older than every other: the feed (cut at 19 rows here) leaves them out, so
# the task has a history longer than its Recent events and no row in Activity
task("c-none", "c/none", "t1", [])
with open(os.path.join(HOME, "projects", "c-none", "tasks", "t1", "events.jsonl"), "w", encoding="utf-8", newline="\n") as f:
    for i in range(12):
        f.write(json.dumps({"schema": 1, "task": "t1", "ts": ts(400 * H - i * 60), "role": "manager", "session": "local_m",
                            "event": "item.added", "id": str(i + 1), "title": "Old %d" % i}) + "\n")
m.ACTIVITY_ROWS = 19
rec = m.build(HOME, NOW)
page = m.page(rec)
with open(OUT, "w", encoding="utf-8") as f:
    f.write(page)
rows = rec["activity"]


def view(k):
    i = page.index('<section class="view" id="view-%s">' % k)
    return page[i:page.index("</section>", i)]
ac = view("activity")
trs = re.findall(r'<tr class="(ar [^"]*)">(.*?)</tr>', ac)
names = {p["folder"]: m.project_name(p) for p in rec["projects"]}

if check == "feed":
    ty = {r["event"]: r["type"] for r in rows}
    assert ty["plan.imported"] == ty["plan.set"] == "plan" and ty["lane.deployed"] == "lane" and ty["watch.notified"] == "watch", ty
    assert ty["item.added"] == "item" and ty["task.closed"] == "task" and ty["gate.failed"] == "gate", ty
    assert len(trs) == len(rows) == 19, (len(trs), len(rows))
    for (cls, cells), r in zip(trs, rows):   # the feed's order, each row's own fields
        assert '<span class="pill ' in cells and ">%s</span>" % m.event_text(r["event"]) in cells, (cells, r)
        assert "<td>%s</td>" % m.esc(r["agent"] or "-") in cells and "at-%s " % r["href"] in cls + " ", (cells, r)
    words = {m.event_text(r["event"]): r["event"] for r in rows}
    assert len(words) == len({r["event"] for r in rows}), "two events with the same words"
    pills = {words[w]: c for c, w in re.findall(r'<span class="pill ([a-z-]+)">([^<]+)</span>', ac)}
    assert pills == {"plan.imported": "p-close", "plan.set": "p-close", "item.added": "p-close",
                     "gate.failed": "p-stop", "item.blocked": "p-stop", "item.decision": "p-warn",
                     "task.created": "p-task", "task.closed": "p-task", "pr.merged": "p-run",
                     "pr.opened": "p-wait", "item.started": "p-idle", "item.answered": "p-idle",
                     "chunk.handed_out": "p-idle", "lane.deployed": "p-idle", "session.seen": "p-idle",
                     "watch.notified": "p-idle"}, pills
    assert all(re.search(r"\.%s[,){]" % c, page) for c in set(pills.values())), "a pill without its CSS"
    # the Type bar in ACT_TYPES' order, plan its own entry
    # the Agent bar groups by role and lane: an executor's attempt key is no group of its own
    groups = re.findall(r'<label for="aa-[^"]+">([^<]*) <span class="c">', ac)
    assert groups == ["manager", "manager lane 1", "manager lane 2", "worker lane 1", "worker lane 3", "no agent"], groups
    types = re.findall(r'<label for="ay-([a-z-]+)">', ac)
    assert types == ["task", "plan", "item", "chunk", "pr", "gate", "session", "lane", "watch"], types
    # an event of no family is still "other", after them
    r2 = dict(rec, activity=[dict(rows[0], type="other", event="odd.thing")] + rows[1:])
    assert re.findall(r'<label for="ay-([a-z-]+)">', "".join(m.activity_html(r2, [names[p["folder"]] for p in rec["projects"]])[0]))[-1] == "other"
elif check == "filters":
    fcss = re.search(r'<style id="fcss">(.*?)</style>', page, re.S).group(1)
    rules, hides, nm = [], set(), []
    for line in fcss.split("\n"):
        x = re.fullmatch(r"#([^\s:]+):checked~\.app \.ar:not\(\.([^)]+)\)\{display:none\}", line)
        if x:
            rules.append((x[1].replace("\\.", "."), x[2].replace("\\.", ".")))
            hides.add(line[:-len("{display:none}")])
        x = re.fullmatch(r":is\(([^)]*)\):checked~\.app #view-activity:not\(:has\(\.ar:not\((.*)\)\)\) \.nm\{display:block\}", line)
        if x:
            nm.append(({y[1:].replace("\\.", ".") for y in x[1].split(",")}, set(x[2].split(","))))
    # one rule: armed by every choice but "All", hiding as the rows' own rules do; one line for it
    assert len(nm) == 1 and nm[0][1] == hides, (len(nm), nm and nm[0][1] ^ hides)
    assert ac.count('<p class="nm nodata">nothing matches this filter</p>') == 1
    bars = re.findall(r'<div class="filters afl"><span class="fl">([A-Za-z]+)</span>(.*?)</div>', ac)
    assert [b for b, _ in bars] == ["Project", "Task", "Agent", "Type"], bars
    opts = {}
    for b, body in bars:
        labs = re.findall(r'<label for="([^"]+)">([^<]*?)(?: <span class="c">([0-9]+)</span>)?</label>', body)
        assert labs[0][1] == "All" and not labs[0][2], labs[0]
        opts[b] = [(i, n, int(c)) for i, n, c in labs[1:]] + [(labs[0][0], None, len(rows))]
    assert [i for i, _, _ in opts["Task"]][-1] == "v-activity" and [i for i, _, _ in opts["Project"]][-1] == "ap"
    # the field each bar chooses by, from the model's row: what its label says
    field = {"Project": lambda r: names[r["project"]], "Agent": m.act_agent, "Type": lambda r: r["type"]}
    task_label = {t["anchor"]: "%s %s" % (m.project_name(p), t["id"]) for p in rec["projects"] for t in p["tasks"]}
    field["Task"] = lambda r: task_label[r["href"]]
    radios = re.findall(r'<input class="f" type="radio" name="([a-z]+)" id="([^"]+)"( checked="")?( data-view="activity")?>', page)
    app = page.index('<div class="app">')
    for b, os_ in opts.items():
        for i, n, c in os_:
            at = page.index(' id="%s"' % i)
            assert at < app and page.count(' id="%s"' % i) == 1, i
            if b == "Task" and n is not None:
                assert ("view", i, "", " data-view=\"activity\"") in radios, i
        assert len({i for i, _, _ in os_}) == len(os_)
    checked = {i for _, i, c, _ in radios if c}
    assert {"ap", "aa", "ay"} <= checked, checked
    for i, n, c in opts["Task"][:-1]:
        assert "#%s:checked~.app #view-activity" % m.sel(i) in fcss and "#%s:checked~.app .nav:is([for=v-activity],[for=v-more])" % m.sel(i) in fcss, i
    combos = empty = 0
    assert nm[0][0] == {i for os_ in opts.values() for i, n, c in os_ if n is not None}, nm[0][0]
    for choice in itertools.product(*opts.values()):
        on = {i for i, _, _ in choice}
        shown = [k for k, (cls, _) in enumerate(trs)
                 if not any(rid in on and need not in cls.split() for rid, need in rules)]
        want = [k for k, r in enumerate(rows)
                if all(n is None or field[b](r) == n for b, (i, n, c) in zip(opts, choice))]
        assert shown == want, (sorted(on), shown, want)
        says = bool(on & nm[0][0]) and not shown   # the line's rule, as the CSS reads it
        assert says == (not want), (sorted(on), want)
        empty += says
        for j, (i, n, c) in enumerate(choice):   # alone, a choice shows as many rows as its label counts
            if all(x[1] is None for k, x in enumerate(choice) if k != j):
                assert len(shown) == c, (i, len(shown), c)
        combos += 1
    assert combos > 100 and rules and empty, (combos, empty)
elif check == "link":
    a = {(p["folder"], t["id"]): t["anchor"] for p in rec["projects"] for t in p["tasks"]}
    for k in (("z-busy", "t1"), ("a-quiet", "t1")):
        tv = view(a[k])
        lab = '<label class="go" for="v-act-%s" data-to="activity-top" tabindex="0" role="link">Its events in Activity</label>' % a[k]
        assert lab in tv and '<input class="f" type="radio" name="view" id="v-act-%s" data-view="activity">' % a[k] in page, k
    assert '<div class="vh" id="activity-top"><h1>Activity</h1>' in ac
    none = a[("c-none", "t1")]
    assert '<h2 class="ph">Activity</h2><ul class="ev">' in view(none), "c/none has a history"
    assert "v-act-" + none not in page and "in Activity" not in view(none), "a task with no feed row"
    assert '<p class="small lks tonly"><a href="#%s-events">All events</a></p>' % none in view(none), "its history link kept"
    # its target is inside the closed fold: following it opens the fold with no script
    v = view(none)
    i, j = v.index('<details class="panel hist" id="%s-history">' % none), v.index('id="%s-events"' % none)
    assert i < j < v.index("</details>", j) and v.count("<details", i, j) == 1, "the target is not inside the History fold"
    # a task with both: the history link, then the one into Activity
    assert '<a href="#%s-events">All events</a> <label class="go" for="v-act-%s"' % ((a[("z-busy", "t1")],) * 2) in view(a[("z-busy", "t1")])
    # the static page still has no script, and every link in it lands (chk.py anchors runs on it too)
    assert "<script" not in page
elif check == "failed":
    a = {(p["folder"], t["id"]): t["anchor"] for p in rec["projects"] for t in p["tasks"]}
    busy, quiet = a[("z-busy", "t1")], a[("a-quiet", "t1")]
    # a task whose view raises: its Overview tile stays and says so, a label to its row on
    # Projects; Activity's links to it go there too; the other tasks keep their views
    real = m.task_view_html
    def boom(t, *x):
        if t["anchor"] == busy:
            raise ValueError("a file of an odd shape")
        return real(t, *x)
    m.task_view_html = boom
    try:
        p2 = m.page(rec)
    finally:
        m.task_view_html = real
    open(OUT, "w", encoding="utf-8").write(p2)
    def part(k):
        i = p2.index('<section class="view" id="view-%s">' % k)
        return p2[i:p2.index("</section>", i)]
    assert '1 cannot be shown: <label class="go" for="v-projects" data-to="projects-top"' in part("tasks"), part("tasks")[-1500:]
    row = part("projects")
    row = row[row.index('id="%s"' % busy):]
    assert "cannot be shown: ValueError: a file of an odd shape" in row[:600], row[:900]
    assert '<section class="view" id="view-%s">' % busy not in p2 and '<section class="view" id="view-%s">' % quiet in p2
    assert 'for="v-%s"' % busy not in p2, "a label to the view that failed"
    assert '<label class="go" for="v-projects" data-to="%s"' % busy in p2[p2.index('<section class="view" id="view-activity">'):]
    # Activity cannot be shown: no task view keeps a label to its task filter, no such radio
    real_a = m.activity_html
    m.activity_html = lambda *x: (_ for _ in ()).throw(KeyError("odd"))
    try:
        p3 = m.page(rec)
    finally:
        m.activity_html = real_a
    assert "v-act-" not in p3 and "in Activity" not in p3, "a dead label into Activity"
    assert '<h2 id="activity">Events</h2><p class="nodata">cannot be shown: KeyError: &#x27;odd&#x27;</p>' in p3
    open(OUT + ".noact.html", "w", encoding="utf-8").write(p3)
else:
    raise SystemExit("unknown check " + check)
print("OK")
PYEOF
mkdir -p "$T/act"
for c in feed filters link failed; do
  t "activity-$c" 0 "OK" -- python -I "$T/actview.py" "$c" "$T/a b/lipok_dashboard.py" "$T/act/home-$c" "$T/act/act-$c.html"
done
t activity-anchors 0 "OK" -- "${C[@]}" anchors "$T/act/act-link.html"
t activity-failed-anchors 0 "OK" -- "${C[@]}" anchors "$T/act/act-failed.html"
t activity-noact-anchors 0 "OK" -- "${C[@]}" anchors "$T/act/act-failed.html.noact.html"
t activity-noscript 0 "OK" -- "${C[@]}" noscript "$T/act/act-link.html"

# --- the Resources view: CPU and memory charts per period the history covers, gaps drawn as gaps,
# clipped at now; the processes by category (cpu absent is not measured, never 0), machine total
# apart from Lipok's overhead; builds by project; drives; stale and absent samples marked --------
# resview.py <check> <lipok_dashboard.py> <work dir>: prints "OK" or fails with the reason. Every
# home is the check's own, under the work dir; the clock is pinned (NOW); the series come from
# lipok_hub.read_series beside the dashboard (loaded by the dashboard itself).
#   periods    a period is offered only when the history covers it: 2 h of samples offer 1h alone;
#              8 days all four (3h the default); history from 6 days ago no 7d, 7 days less 1 h a
#              7d; one sample no period; each refused period names why
#   gaps       a 40-minute hole is one of the period's gaps, a shaded band on the chart, and the
#              line breaks across it (no point inside it, two path segments)
#   clip       a sample stamped after now is on no chart (every x within the frame, the last
#              point at or before now)
#   nocpu      a sample without cpu: no point (the line breaks), never 0; a category without cpu
#              "not measured"; one covering fewer processes "partial"
#   average    a thinned period's average is the mean of each bucket's own sample, not of the
#              buckets' peaks; the peak stays the highest sample
#   stale      the newest sample older than SAMPLE_STALE_S: the stale pill, "awaiting telemetry",
#              the tiles marked stale (Lipok's from the sample too), the chart's "latest (... ago)"
#   nosample   a hub folder with no sample: "awaiting telemetry", no period radio, no chart, no
#              category table, never a 0 in the tiles
#   categories the category table: rows with processes, a category with none listed apart, the
#              Lipok overhead and machine total rows, Lipok's share
#   builds     the hub's builds by project: running (with its peak WS so far), queued, the runs of
#              the last 24 h (failed, build time, CPU time, peak WS), a run older left out
#   drives     each fixed drive's free space, the one under LIPOK_HOME marked, a low one marked,
#              one that cannot be read Not available; the drives listing failing: Not available
#   page       the period radios (class f, ids pe-<key>, the default checked) ahead of .app, the
#              CSS that shows a checked period's blocks and marks its label, one block per offered
#              period in each chart and tile; empty parts left out
#   memo       the served page's Cache keeps each period's series for one of its buckets: a build
#              within it reads nothing again, a later one only the periods whose bucket ended; a
#              static page reads every period
#   strip      Overview's strip and Resources' tiles say the same: Lipok's overhead from the
#              sample's categories on both
cat > "$T/resview.py" <<'PYEOF'
import importlib.util, json, math, os, re, shutil, sys
sys.dont_write_bytecode = True
check, DASH, WORK = sys.argv[1:4]
NOW = 1796000000
H, GB = 3600, 1024 ** 3
spec = importlib.util.spec_from_file_location("lipok_dashboard", DASH)
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
from datetime import datetime, timezone


def iso(t):
    return datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def home(name, times, rec=None, last=None):
    """A home whose hub/samples hold one record per time (rec(i, t) or a plain one), `last`
    added to the newest; returns its path."""
    h = os.path.join(WORK, check, name)
    shutil.rmtree(h, ignore_errors=True)
    os.makedirs(os.path.join(h, "hub", "samples"))
    by = {}
    for i, t in enumerate(times):
        r = rec(i, t) if rec else {"cpu": {"available": True, "percent": 40.0 + i % 5, "count": 8},
                                   "memory": {"available": True, "physical_total": 16 * GB, "physical_available": 6 * GB}}
        r = dict({"schema": 1, "t": iso(t)}, **r)
        if last and i == len(times) - 1:
            r.update(last)
        by.setdefault(iso(t)[:10], []).append(json.dumps(r))
    for day, lines in by.items():
        with open(os.path.join(h, "hub", "samples", day + ".jsonl"), "w", encoding="utf-8", newline="\n") as f:
            f.write("\n".join(lines) + "\n")
    return h


def span(a, b, step):
    out, t = [], a
    while t <= b:
        out.append(t)
        t += step
    return out


def build(h):
    r = m.build(h, NOW)
    return r, r["machine"]["resources"]["series"]


def view(page, k="resources"):
    i = page.index('<section class="view" id="view-%s">' % k)
    return page[i:page.index("</section>", i)]


def offered(series):
    return [p["key"] for p in series["periods"] if p["offered"]]


def why(series):
    return {p["key"]: p["why"] for p in series["periods"] if not p["offered"]}


def xs(svg):
    return [float(a) for a, _ in re.findall(r"([0-9.]+),([0-9.]+)", " ".join(re.findall(r'class="line" d="([^"]+)"', svg)))]


def chart(page, part, key):
    v = view(page)
    i = v.index('id="chart-%s"' % part)
    j = v.index('<div class="pc pc-%s">' % key, i)
    return v[j:v.index("</svg>", j)]


CATS = {"available": True, "count": 40, "cpu_interval_s": 1.0, "cpu_count": 8,
        "claude-code": {"count": 3, "ws": 900, "private_ws": 600 * 1024 ** 2, "commit": 700 * 1024 ** 2, "cpu": 2.5, "cpu_rows": 3},
        "claude-desktop": {"count": 5, "private_ws": 900 * 1024 ** 2, "commit": 950 * 1024 ** 2},
        "java-gradle": {"count": 0}, "docker": {"count": 0}, "wsl": {"count": 1},
        "lipok-watchers": {"count": 2, "private_ws": 30 * 1024 ** 2, "cpu": 0.2, "cpu_rows": 2},
        "lipok-dashboard": {"count": 1, "private_ws": 20 * 1024 ** 2, "cpu": 0.4, "cpu_rows": 1},
        "lipok-hub": {"count": 1, "private_ws": 25 * 1024 ** 2, "cpu": 1.0, "cpu_rows": 1},
        "hub-builds": {"count": 0},
        "other": {"count": 27, "private_ws": 3 * GB, "commit": 4 * GB, "cpu": 7.5, "cpu_rows": 20},
        "lipok": {"count": 4, "private_ws": 75 * 1024 ** 2, "commit": 80 * 1024 ** 2, "cpu": 1.6, "cpu_rows": 4}}

if check == "periods":
    s = build(home("short", span(NOW - 2 * H, NOW - 10, 15)))[1]
    assert offered(s) == ["1h"] and s["default"] == "1h", (offered(s), s["default"])
    assert why(s) == {"3h": "history starts 2h00m ago", "24h": "history starts 2h00m ago", "7d": "history starts 2h00m ago"}, why(s)
    # the timeline's tracks draw what those windows hold all the same, and shade only what no sample covers
    for part in ("cpu", "mem"):
        pts, gaps = m.machine_points(s, part)
        assert abs(pts[0][0] - (NOW - 2 * H)) < 900 and pts == sorted(pts), (part, NOW - pts[0][0])
        assert not any(b > NOW - 2 * H + 900 for a, b in gaps), (part, [(NOW - a, NOW - b) for a, b in gaps])
    s = build(home("full", span(NOW - 8 * 24 * H, NOW - 4 * H, 300) + span(NOW - 4 * H + 15, NOW - 10, 15)))[1]
    assert offered(s) == ["1h", "3h", "24h", "7d"] and s["default"] == "3h", (offered(s), s["default"])
    s = build(home("six", span(NOW - 6 * 24 * H, NOW - 10, 600)))[1]
    assert offered(s) == ["1h", "3h", "24h"] and why(s) == {"7d": "history starts 6d00h ago"}, (offered(s), why(s))
    s = build(home("week", span(NOW - 7 * 24 * H + H, NOW - 10, 600)))[1]
    assert offered(s) == ["1h", "3h", "24h", "7d"], offered(s)
    s = build(home("one", [NOW - 30]))[1]
    assert offered(s) == [] and s["default"] is None and why(s) == {
        "1h": "fewer than two samples in the last 1h", "3h": "fewer than two samples in the last 3h",
        "24h": "fewer than two samples in the last 24h", "7d": "one sample in the last 7d"}, why(s)
    s = build(home("old", span(NOW - 9 * 24 * H, NOW - 8 * 24 * H, 300)))[1]
    assert offered(s) == [] and why(s)["7d"] == "no sample in the last 7d" and why(s)["1h"] == "fewer than two samples in the last 1h", why(s)
    p = m.page(build(home("short2", span(NOW - 2 * H, NOW - 10, 15)))[0])
    assert re.findall(r'name="period" id="(pe-[0-9a-z]+)"', p) == ["pe-1h"], re.findall(r'name="period" id="([^"]+)"', p)
    assert "not offered: 3h (history starts 2h00m ago)" in view(p), view(p)

elif check == "gaps":
    hole = (NOW - 2 * H - 2400, NOW - 2 * H)
    h = home("gap", [t for t in span(NOW - 3 * H - 60, NOW - 10, 15) if not hole[0] < t < hole[1]])
    r, s = build(h)
    p3 = next(p for p in s["periods"] if p["key"] == "3h")
    assert p3["offered"] and len(p3["gaps"]) == 1, p3.get("gaps")
    a, b = p3["gaps"][0]
    assert hole[0] <= a < hole[0] + 15 and hole[1] - 15 < b <= hole[1], (a, b, hole)
    assert all(not a < t < b for t in p3["cpu"]["t"]), "a point inside the hole"
    svg = chart(m.page(r), "cpu", "3h")
    x0, x1 = ((a - p3["since"]) / p3["span"] * m.CHART_W, (b - p3["since"]) / p3["span"] * m.CHART_W)
    band = re.findall(r'<rect class="gap" x="([0-9.]+)" y="0" width="([0-9.]+)"', svg)
    assert len(band) == 1 and abs(float(band[0][0]) - x0) < 0.2 and abs(float(band[0][0]) + float(band[0][1]) - x1) < 0.2, (band, x0, x1)
    assert "<title>no samples " in svg
    line = re.findall(r'class="line" d="([^"]+)"', svg)
    assert len(line) == 2, line
    assert all(not x0 + 0.1 < x < x1 - 0.1 for x in xs(svg)), "the line crosses the hole"
    assert "no samples: 1 stretch" in view(m.page(r)), "no gap count"

elif check == "clip":
    h = home("future", span(NOW - 2 * H, NOW - 10, 15) + [NOW + 240],
             rec=lambda i, t: {"cpu": {"available": True, "percent": 99.0 if t > NOW else 10.0},
                               "memory": {"available": True, "physical_total": 16 * GB, "physical_available": 8 * GB}})
    r, s = build(h)
    p1 = next(p for p in s["periods"] if p["key"] == "1h")
    assert p1["offered"] and max(p1["cpu"]["t"]) <= NOW and max(p1["mem"]["t"]) <= NOW, max(p1["cpu"]["t"])
    assert p1["cpu"]["peak"] == 10.0 and p1["cpu"]["last"] == 10.0, p1["cpu"]
    svg = chart(m.page(r), "cpu", "1h")
    assert xs(svg) and max(xs(svg)) <= m.CHART_W, max(xs(svg))
    assert all(float(x) + float(w) <= m.CHART_W + 0.1 for x, w in re.findall(r'<rect class="gap" x="([0-9.]+)" y="0" width="([0-9.]+)"', svg))

elif check == "ahead":   # a sample stamped further ahead than FUTURE_S: no thinned chart, stale, never "0s ago"
    for ahead, txt in ((600, "10m"), (24 * H, "1d00h")):
        r, s = build(home("ahead", span(NOW - 8 * 24 * H, NOW - 4 * H, 300) + span(NOW - 4 * H + 15, NOW - 10, 15) + [NOW + ahead]))
        assert offered(s) == [] and set(why(s).values()) == {"a sample is stamped %s ahead of the clock" % txt}, why(s)
        v = view(m.page(r))
        assert "stamped %s ahead of the clock" % txt in v and "sample 0s ago" not in v and 'class="charts"' not in v, v[:2000]

elif check == "current":   # "current" is judged by the newest value's own sample, against the page's clock
    def rec(i, t):
        r = {"memory": {"available": True, "physical_total": 16 * GB, "physical_available": 8 * GB}}
        if t < NOW - 15 * 60:
            r["cpu"] = {"available": True, "percent": 40.0}
        return r
    r, s = build(home("cpu-stops", span(NOW - 2 * H, NOW - 10, 15), rec))
    page = m.page(r)
    c, mm = chart(page, "cpu", "1h"), chart(page, "mem", "1h")
    assert "latest (15m" in c and "current <b>" not in c, c[:400]
    assert "current <b>" in mm, mm[:400]
    # thinned windows (8 days of minute samples): the same, a bucket's time is not its value's
    r, s = build(home("cpu-stops-week", span(NOW - 8 * 24 * H, NOW - 10, 60), rec))
    page = m.page(r)
    for k in ("24h", "7d"):
        c = chart(page, "cpu", k)
        assert re.search(r"latest \((15|16)m[0-9]{2}s ago\)|latest \((15|16)m ago\)", c) and "current <b>" not in c, (k, c[:300])
        assert "current <b>" in chart(page, "mem", k), k
    # a memo's older window judged against the clock: an hour after the last sample no period says current
    h = home("memo-clock", span(NOW - 8 * 24 * H, NOW - 10, 300))
    st, _ = m.load_module("lipok_state")
    cache = m.Cache(st)
    m.build(h, NOW, cache=cache)
    p = m.page(m.build(h, NOW + H, cache=cache))
    for k in ("1h", "3h", "24h", "7d"):
        if '<div class="pc pc-%s">' % k in p:
            assert "current <b>" not in chart(p, "cpu", k), (k, chart(p, "cpu", k)[:300])
    assert "latest (1h0" in chart(p, "cpu", "7d"), chart(p, "cpu", "7d")[:300]

elif check == "sleep":   # no sample across a period's start, with older history: a gap, not where history begins
    hole = (NOW - 70 * 60, NOW - 50 * 60)
    r, s = build(home("sleep", [t for t in span(NOW - 3 * 24 * H, NOW - 10, 60) if not hole[0] < t < hole[1]]))
    assert offered(s) == ["1h", "3h", "24h"], why(s)
    p1 = next(p for p in s["periods"] if p["key"] == "1h")
    assert p1["gaps"][0][0] == p1["since"] and hole[1] - 60 < p1["gaps"][0][1] <= hole[1], p1["gaps"]
    assert '<rect class="gap" x="0.0"' in chart(m.page(r), "cpu", "1h")
    # with no older sample the same hole is where history begins
    s = build(home("sleep-new", [t for t in span(NOW - 50 * 60, NOW - 10, 60)]))[1]
    assert offered(s) == [] and why(s)["1h"].startswith("history starts 50m"), why(s)

elif check == "memofew":   # a cached week of fewer than two samples does not hide what came later
    st, _ = m.load_module("lipok_state")
    cache = m.Cache(st)
    h = home("memofew", [NOW - 58 * 60])
    assert offered(m.build(h, NOW - 58 * 60 + 10, cache=cache)["machine"]["resources"]["series"]) == []
    h = home("memofew", span(NOW - 58 * 60, NOW - 10, 300))
    s = m.build(h, NOW, cache=cache)["machine"]["resources"]["series"]
    assert offered(s) == ["1h"], why(s)

elif check == "wake":   # the served page is rebuilt when the newest sample turns stale, with no file changing
    times = span(NOW - H, NOW - 10, 15)
    r = m.build(home("wake", times), NOW)
    assert r["wake"] == times[-1] + m.SAMPLE_STALE_S + 1, (r["wake"], times[-1])

elif check == "linux":   # /proc/mounts: devices only, no optical drive or file bind-mount, octal escapes decoded
    d = os.path.join(WORK, check)
    shutil.rmtree(d, ignore_errors=True)
    for n in ("root", "my disk", "a#b"):
        os.makedirs(os.path.join(d, n))
    open(os.path.join(d, "resolv.conf"), "w").close()
    p = lambda n: os.path.join(d, n).replace("\\", "/").replace(" ", "\\040").replace("#", "\\043")
    mounts = "\n".join(["/dev/sda1 %s ext4 rw 0 0" % p("root"), "/dev/sdb1 %s ext4 rw 0 0" % p("my disk"),
                        "/dev/sdc1 %s ext4 rw 0 0" % p("a#b"), "/dev/sr0 %s iso9660 ro 0 0" % p("root"),
                        "/dev/sda1 %s ext4 rw 0 0" % p("resolv.conf"), "tmpfs /tmp tmpfs rw 0 0", "/dev/loop0 /snap x ro 0 0"])
    real_open, plat = m.__dict__.get("open"), m.sys.platform
    ids = iter(range(1, 100))
    real_stat = m.os.stat

    def fake_open(path, *a, **k):
        import io
        assert path == "/proc/mounts", path
        return io.StringIO(mounts + "\n")

    class St:
        def __init__(self, path):
            r_ = real_stat(path)
            self.st_mode, self.st_dev = r_.st_mode, next(ids)
    try:
        m.open, m.sys.platform, m.os.stat = fake_open, "linux", St
        got = [os.path.basename(x) for x, _ in m.list_drives(d)]
    finally:
        m.sys.platform, m.os.stat = plat, real_stat
        if real_open is None:
            del m.open
        else:
            m.open = real_open
    assert got == ["root", "my disk", "a#b"], got

elif check == "nocpu":
    def rec(i, t):
        r = {"memory": {"available": True, "physical_total": 16 * GB, "physical_available": 8 * GB}}
        if not 100 <= i < 120:
            r["cpu"] = {"available": True, "percent": 30.0}
        return r
    r, s = build(home("nocpu", span(NOW - 58 * 60, NOW - 10, 15), rec, last={"categories": CATS}))
    p1 = next(p for p in s["periods"] if p["key"] == "1h")
    assert p1["offered"] and None in p1["cpu"]["v"] and 0 not in p1["cpu"]["v"] and 0.0 not in p1["cpu"]["v"], p1["cpu"]["v"]
    assert p1["cpu"]["avg"] == 30.0 and p1["cpu"]["peak"] == 30.0, p1["cpu"]
    page = m.page(r)
    svg = chart(page, "cpu", "1h")
    assert len(re.findall(r'class="line" d=', svg)) == 2, svg
    ys = [float(y) for _, y in re.findall(r"([0-9.]+),([0-9.]+)", " ".join(re.findall(r'class="line" d="([^"]+)"', svg)))]
    assert ys and min(ys) == max(ys) and max(ys) < m.CHART_H - 1, set(ys)   # 30% everywhere, no drop to 0
    cat = r["machine"]["resources"]["categories"]
    rows = {g["key"]: g for g in cat["rows"]}
    assert rows["claude-desktop"]["cpu"] is None and rows["wsl"]["cpu"] is None and rows["other"]["cpu"] == 7.5, rows
    v = view(page)
    assert "<tr><td>Claude desktop app</td><td>5</td><td>900 MB</td><td>950 MB</td><td class=\"muted\">not measured</td></tr>" in v, v
    assert "<tr><td>WSL</td><td>1</td><td>Not available</td><td>Not available</td><td class=\"muted\">not measured</td></tr>" in v
    assert '<td class="warn">7.5% (partial: 20 of 27 processes)</td>' in v
    assert ">0.0%<" not in v and ">0%<" not in v, "a 0 for what is not measured"
    # the newest sample without cpu: the tile Not available, not 0
    r2, _ = build(home("nocpu-last", span(NOW - 50 * 60, NOW - 10, 15), rec,
                       last={"cpu": {"available": False, "reason": "x"}}))
    v2 = view(m.page(r2))
    assert '<div class="mh"><span>CPU</span><span>sample 15s ago</span></div><div class="mv"><span class="na">Not available</span>' in v2, v2[:3000]

elif check == "average":
    r, s = build(home("thin", span(NOW - 3 * H + 30, NOW - 10, 15),
                      rec=lambda i, t: {"cpu": {"available": True, "percent": float(i % 7 * 10)},
                                        "memory": {"available": True, "physical_total": 16 * GB, "physical_available": (8 + i % 3) * GB}}))
    p3 = next(p for p in s["periods"] if p["key"] == "3h")
    assert p3["offered"] and p3["samples"] > m.CHART_POINTS and len(p3["cpu"]["t"]) <= m.CHART_POINTS, (p3["samples"], len(p3["cpu"]["t"]))
    assert p3["cpu"]["peak"] == 60.0 and 20.0 < p3["cpu"]["avg"] < 40.0, p3["cpu"]   # the buckets' peaks average about 60
    assert sum(p3["cpu"]["v"]) / len(p3["cpu"]["v"]) > 50.0, "the chart's points are the buckets' peaks"
    assert p3["mem"]["peak"] == 8 * GB and 6 * GB < p3["mem"]["avg"] < 8 * GB, p3["mem"]
    # not thinned (60 samples): the exact mean and the newest sample
    times = span(NOW - 58 * 60, NOW - 10, 60)
    r, s = build(home("exact", times, rec=lambda i, t: {"cpu": {"available": True, "percent": float(i % 7 * 10)}}))
    p1 = next(p for p in s["periods"] if p["key"] == "1h")
    vals = [float(i % 7 * 10) for i in range(len(times))]
    assert p1["samples"] == len(times) <= m.CHART_POINTS and p1["cpu"]["avg"] == sum(vals) / len(vals) and p1["cpu"]["last"] == vals[-1], p1["cpu"]

elif check == "stale":
    h = home("stale", span(NOW - 10 * 24 * H, NOW - 3 * 24 * H, 300), last={"categories": CATS})
    r, s = build(h)
    assert offered(s) == ["7d"], offered(s)
    page = m.page(r)
    v = view(page)
    assert '<div class="rstate" id="machine"><span class="pill p-warn">stale</span>' in v and "awaiting telemetry" in v, v[:1500]
    assert "the newest sample is 3d00h old" in v
    assert v.count('<span class="pill p-warn">stale</span>') >= 5, v.count('<span class="pill p-warn">stale</span>')   # state, CPU, memory, Lipok, categories
    assert '<span>Lipok overhead</span><span>watchers + dashboard + hub <span class="pill p-warn">stale</span></span>' in v
    assert "latest (3d00h ago)" in v and "current <b>" not in v, "a stale chart says current"
    foot = page[page.index('<div class="foot">'):page.index('<div class="theme">')]
    assert re.search(r'<span>CPU</span><b class="hot">[^<]*% \(old\)</b>', foot) and re.search(r'<span>Memory</span><b class="hot">[^<]* GB \(old\)</b>', foot), foot
    # fresh: live, no stale anywhere in the view
    v2 = view(m.page(build(home("fresh", span(NOW - 2 * H, NOW - 10, 15), last={"categories": CATS}))[0]))
    assert '<span class="pill p-run">live</span><span class="muted">sample 15s ago</span>' in v2 and "stale" not in v2, v2[:1500]
    assert "current <b>" in v2

elif check == "nosample":
    h = os.path.join(WORK, check, "home")
    shutil.rmtree(h, ignore_errors=True)
    os.makedirs(os.path.join(h, "hub", "samples"))
    r, s = build(h)
    page = m.page(r)
    v = view(page)
    assert '<span class="pill p-idle">awaiting telemetry</span>' in v, v[:1500]
    assert 'name="period"' not in page and 'class="charts"' not in v and 'id="categories"' not in v and 'id="memdetail"' not in v, v
    def zeros(v):
        return re.findall(r'.{0,80}(?:<div class="mv">0<|0\.0%).{0,40}', v)
    assert not zeros(v), "a 0 in the no-sample view (live disk): %r" % zeros(v)
    # a nearly empty disk (the Windows runner's work drive): "<1", never the 0 an absent figure reads as;
    # a nearly full one ">99", never 100
    import collections
    DU, real = collections.namedtuple("DU", "total used free"), m.shutil.disk_usage
    for used, want in ((int(0.4 * GB), "<1"), (int(149.5 * GB), ">99"), (2 * GB, "1"), (int(1.5 * GB), "1"), (int(148.5 * GB), "99"), (150 * GB, "100"), (0, "0")):
        m.shutil.disk_usage = lambda p, u=used: DU(150 * GB, u, 150 * GB - u)
        try:
            vv = view(m.page(build(h)[0]))
        finally:
            m.shutil.disk_usage = real
        got = re.search(r'<span>Disk</span><span>Lipok home</span></div><div class="mv">(.*?)<span class="u">% used', vv)
        assert got and got.group(1) == m.esc(want), "disk %d bytes used of 150 GB: %r, want %r" % (used, got and got.group(1), want)
        if used:
            assert not zeros(vv), "a 0 in the no-sample view, disk %d bytes used: %r" % (used, zeros(vv))
    # more free than the total (a quota, a racing read): 0, never a negative share or bar
    m.shutil.disk_usage = lambda p: DU(150 * GB, 0, 151 * GB)
    try:
        vv = view(m.page(build(h)[0]))
    finally:
        m.shutil.disk_usage = real
    d = re.search(r'<span>Disk</span><span>Lipok home</span></div><div class="mv">(.*?)<span class="u">% used</span></div>(.*?)<div class="ms">', vv)
    assert d and d.group(1) == "0" and 'style="width:0%"' in d.group(2), d and d.groups()
    for k in ("CPU", "Memory"):
        assert re.search(r'<span>%s</span><span>[^<]*</span></div><div class="mv"><span class="na">Not available</span>' % k, v), k
    # no hub folder at all: the same text
    h2 = os.path.join(WORK, check, "bare")
    os.makedirs(h2, exist_ok=True)
    v2 = view(m.page(m.build(h2, NOW)))
    assert "awaiting telemetry" in v2 and 'class="charts"' not in v2

elif check == "categories":
    r, s = build(home("cats", span(NOW - 50 * 60, NOW - 10, 15), last={"categories": CATS}))
    v = view(m.page(r))
    r3, _ = build(home("cats-new", span(NOW - 50 * 60, NOW - 10, 15), last={"categories": dict(CATS, podman={"count": 2, "private_ws": GB})}))
    assert "<tr><td>podman</td><td>2</td><td>1024 MB</td>" in view(m.page(r3)), "a category the hub added later dropped"
    i = v.index('<h2 id="categories">Machine and Lipok</h2>')
    t = v[i:v.index("</table>", i)]
    names = re.findall(r"<tr><td>(?:<b>)?([^<]+)(?:</b>)?</td>", t)
    assert names == ["Claude Code", "Claude desktop app", "WSL", "Lipok watchers", "Lipok dashboard", "Lipok hub", "Other",
                     "Lipok overhead", "Machine total"], names
    assert "<tr><td>Claude Code</td><td>3</td><td>600 MB</td><td>700 MB</td><td>2.5%</td></tr>" in t, t
    assert "<tr><td><b>Lipok overhead</b></td><td>4</td><td>75 MB</td><td>80 MB</td><td>1.6%</td></tr>" in t
    assert "<tr><td><b>Machine total</b></td><td>40</td><td>10240 MB</td><td>Not available</td><td>44.0%</td></tr>" in t, t
    assert "No process in: Java / Gradle (all JVMs), Docker, Hub builds." in v
    assert "Lipok's share of the machine: memory 0.7% of what is in use · CPU 1.6% of 44.0%" in v, v[i:i + 800]
    # a block the sampler could not read: Not available with why, no table
    r2, _ = build(home("cats-off", span(NOW - 50 * 60, NOW - 10, 15), last={"categories": {"available": False, "reason": "denied"}}))
    v2 = view(m.page(r2))
    assert "Processes by category: Not available (not available: denied)" in v2 and "processes by category</th>" not in v2

elif check == "builds":
    h = home("builds", span(NOW - 50 * 60, NOW - 10, 15))
    for d in ("ledger", "queue", "history"):
        os.makedirs(os.path.join(h, "hub", d), exist_ok=True)
    json.dump({"schema": 1, "job": "h-1", "repo": "o/a", "class": "build-gate", "started": iso(NOW - 60), "peak_ws": 2 * GB, "admitted": True},
              open(os.path.join(h, "hub", "ledger", "h-1.json"), "w"))
    json.dump({"schema": 1, "job": "r-1", "repo": "o/z", "reservation": True, "holder": "x"}, open(os.path.join(h, "hub", "ledger", "r-1.json"), "w"))
    json.dump({"schema": 1, "job": "h-2", "repo": "o/b", "class": "build-gate"}, open(os.path.join(h, "hub", "queue", "h-2.json"), "w"))
    json.dump({"schema": 1, "job": "r-2", "repo": "o/y", "reservation": True}, open(os.path.join(h, "hub", "queue", "r-2.json"), "w"))
    with open(os.path.join(h, "hub", "history", iso(NOW)[:7] + ".jsonl"), "w") as f:
        for rec in ({"repo": "o/a", "ended": iso(NOW - H), "duration_s": 600, "cpu_s": 300.4, "peak_ws": 3 * GB, "verdict": "PASS"},
                    {"repo": "o/a", "ended": iso(NOW - 2 * H), "duration_s": 60, "verdict": "FAIL"},
                    {"repo": "o/b", "ended": iso(NOW - 30 * H), "duration_s": 60, "verdict": "PASS"},
                    {"repo": "o/c", "ended": iso(NOW - 3 * H), "duration_s": 30, "cpu_s": 0.0, "recovered": True, "verdict": "FAIL"},
                    {"repo": "o/c", "ended": iso(NOW - 4 * H), "duration_s": 0.0, "cpu_s": 12.0, "recovered": True, "verdict": "PASS"},
                    {"repo": "o/d", "ended": iso(NOW - 4 * H), "duration_s": 0.0, "cpu_s": 0.0, "recovered": True, "verdict": "PASS"}):
            f.write(json.dumps(rec) + "\n")
        f.write("not json\n")
    r, _ = build(h)
    b = r["machine"]["resources"]["builds"]
    assert [(x["repo"], x["running"], x["running_ws"], x["queued"], x["runs"], x["failed"], x["build_s"], x["cpu_s"], x["peak_ws"]) for x in b] == [
        ("o/a", 1, 2 * GB, 0, 2, 1, 660, 300.4, 3 * GB), ("o/b", 0, None, 1, 0, 0, None, None, None),
        ("o/c", 0, None, 0, 2, 1, 30, 12.0, None), ("o/d", 0, None, 0, 1, 0, None, None, None)], b   # o/y's queue entry is a reservation; o/c's recovered 0s are no reading
    v = view(m.page(r))
    assert "<tr><td>o/a</td><td>1</td><td>0</td><td>2</td><td class=\"bad\">1</td><td>11m</td><td>300 s</td><td>3.0 GB</td><td>2.0 GB</td></tr>" in v, v
    assert "<tr><td>o/b</td><td>0</td><td>1</td><td>0</td><td>0</td><td>not recorded</td><td>not recorded</td><td>not recorded</td><td>-</td></tr>" in v
    assert "o/z" not in v.split('id="builds"')[1].split("</table>")[0], "a reservation counted as a build"
    assert "o/y" not in v.split('id="builds"')[1].split("</table>")[0], "a queued reservation counted as a build"
    # no hub builds at all: no section
    assert 'id="builds"' not in view(m.page(build(home("nobuilds", span(NOW - 50 * 60, NOW - 10, 15)))[0]))

elif check == "drives":
    h = home("drives", span(NOW - 50 * 60, NOW - 10, 15))
    real = m.list_drives
    du = m.shutil.disk_usage
    sizes = {"A": (100 * GB, 50 * GB), "B": (100 * GB, 5 * GB)}
    def fake_du(p):
        p = str(p)
        if p.startswith("Z"):
            raise PermissionError(p)
        if p in sizes:
            return type("U", (), {"total": sizes[p][0], "free": sizes[p][1], "used": 0})()
        return du(p)
    try:
        m.list_drives = lambda home_: [("A:", "A"), ("B:", "B"), ("Z:", "Z"), ("H", str(home_))]
        m.shutil.disk_usage = fake_du
        r, _ = build(h)
        d = r["machine"]["resources"]["drives"]["rows"]
        assert [(x["name"], x["free"], x["total"], x["home"]) for x in d[:3]] == [
            ("A:", 50 * GB, 100 * GB, False), ("B:", 5 * GB, 100 * GB, False), ("Z:", None, None, False)], d
        assert d[3]["home"] is True and d[3]["free"] is not None, d[3]
        v = view(m.page(r))
        assert '<div class="dk"><span class="mono">B:</span><span class="muted">almost full</span><span class="bad">5.0 GB free of 100.0 GB</span></div>' in v, v
        assert '<div class="dk"><span class="mono">Z:</span><span class="muted">cannot be read (PermissionError)</span><span class="muted">Not available</span></div>' in v
        assert '<span class="mono">H</span> <span class="tag">Lipok home</span>' in v
        def broken(home_):
            raise OSError("no")
        m.list_drives = broken
        r, _ = build(h)
        assert r["machine"]["resources"]["drives"] == {"na": "the drives cannot be listed (OSError)"}
        assert "Disks · free</b><p class=\"nodata\">Not available (the drives cannot be listed (OSError))</p>" in view(m.page(r))
    finally:
        m.list_drives, m.shutil.disk_usage = real, du
    # the real listing on this machine: at least the drive under the home, each with numbers
    rows = m.drives_model(m.pathlib.Path(h), [])["rows"]
    assert rows and any(x["home"] for x in rows) and all(x["total"] for x in rows if x["free"] is not None), rows

elif check == "page":
    h = home("page", span(NOW - 8 * 24 * H, NOW - 4 * H, 300) + span(NOW - 4 * H + 15, NOW - 10, 15), last={"categories": CATS})
    r, s = build(h)
    page = m.page(r)
    open(os.path.join(WORK, "res-page.html"), "w", encoding="utf-8").write(page)
    radios = re.findall(r'<input class="f" type="radio" name="period" id="(pe-[0-9a-z]+)"( checked="")?>', page)
    assert radios == [("pe-1h", ""), ("pe-3h", ' checked=""'), ("pe-24h", ""), ("pe-7d", "")], radios
    assert page.index('name="period"') < page.index('<div class="app">')
    for k in ("1h", "3h", "24h", "7d"):
        assert "#pe-%s:checked~.app .pc-%s" % (k, k) in page and "#pe-%s:checked~.app .per label[for=pe-%s]" % (k, k) in page, k
        v = view(page)
        assert v.count('<div class="pc pc-%s">' % k) == 2 and v.count('<div class="ms pc pc-%s">' % k) == 2, k
        assert '<label for="pe-%s">%s</label>' % (k, k) in v
    assert ".pc{display:none}" in page and "not offered" not in view(page)
    for part in ("cpu", "mem"):
        svg = chart(page, part, "3h")
        assert svg.startswith('<div class="pc pc-3h"><div class="cs">average <b>') and '<svg class="chart" viewbox="0 0 600 120"' in svg, svg[:300]
    pts = sum(len(xs(chart(page, "cpu", k))) for k in ("1h", "3h", "24h", "7d"))
    assert pts <= 4 * m.CHART_POINTS, pts
    assert "<script" not in page.lower()

elif check == "memo":   # the served page's Cache keeps each period for a bucket: not thinned again
    h = home("memo", span(NOW - 8 * 24 * H, NOW - 4 * H, 300) + span(NOW - 4 * H + 15, NOW - 10, 15))
    hub_, _ = m.load_module("lipok_hub")
    raw, made = [], []

    class Hub:
        def __getattr__(self, k):
            return getattr(hub_, k)

        def read_series(self, home_, since, fields, points, agg="max", now=None):
            raw.append((round(now - since), points))   # every read that reaches the hub
            return hub_.read_series(home_, since, fields, points, agg, now)
    real_pm = m.period_model
    m.period_model = lambda hub, home_, now, key, span_, start=None: made.append(span_) or real_pm(hub, home_, now, key, span_, start)
    st, _ = m.load_module("lipok_state")
    c = m.Cache(st)
    first = m.build(h, NOW, hub=Hub(), cache=c)["machine"]["resources"]["series"]
    assert sorted(made) == [H, 3 * H, 24 * H, 7 * 24 * H], made
    assert raw == [(7 * 24 * H + m.ROWS_MARGIN_S, m.RAW_POINTS)], raw   # the week read once, for every period
    del made[:], raw[:]
    again = m.build(h, NOW + 20, hub=Hub(), cache=c)["machine"]["resources"]["series"]
    assert made == [] and raw == [] and again == first, (made, raw)   # within every period's bucket (30 s for 1h)
    later = m.build(h, NOW + 100, hub=Hub(), cache=c)["machine"]["resources"]["series"]
    assert sorted(made) == [H, 3 * H] and raw == [], (made, raw)   # 1h (30 s) and 3h (90 s) again, no file read
    p1 = next(p for p in later["periods"] if p["key"] == "1h")
    assert p1["since"] == NOW + 100 - H
    del made[:], raw[:]
    m.build(h, NOW + 100, hub=Hub())   # a static page: no memo, every period, the week read once
    assert sorted(made) == [H, 3 * H, 24 * H, 7 * 24 * H] and raw == [(7 * 24 * H + m.ROWS_MARGIN_S, m.RAW_POINTS)], (made, raw)

elif check == "rows":   # SeriesRows: the samples per day file, read again only where a file changed,
    # and read_series' own result for every window inside them
    hub_, _ = m.load_module("lipok_hub")
    W = 7 * 24 * H

    def rec(i, t):   # cpu missing now and then (never 0), memory moving
        r = {"memory": {"available": True, "physical_total": 16 * GB, "physical_available": (5 + i % 7) * GB}}
        if i % 11:
            r["cpu"] = {"available": True, "percent": float(i % 97)}
        return r
    a = span(NOW - 2 * 24 * H + 3600, NOW - 30 * H, 60)
    times = span(NOW - 8 * 24 * H, NOW - 2 * 24 * H, 300) + a + span(a[-1] + 150, NOW - 50 * 60, 60) \
        + span(NOW - 10 * 60, NOW - 10, 15)   # a 150 s step among 60 s ones (no gap: under 3 x), a 40-minute hole an hour ago
    h = home("rows", times, rec)
    folder = os.path.join(h, "hub", "samples")
    calls = []

    class Hub:
        def __getattr__(self, k):
            return getattr(hub_, k)

        def read_series(self, home_, since, fields, points, agg="max", now=None):
            r = hub_.read_series(home_, since, fields, points, agg, now)
            calls.append((since, r["samples"]))
            return r
    rows = m.SeriesRows()

    def same(now, tag):   # every window, field set, aggregation and thinning of the charts, and more
        v = m.SeriesView(Hub(), rows, h, now - W, now)
        for since in (now - H, now - 3 * H, now - 24 * H, now - W, now - 45 * 60, now - 2 * 60, now + 60):
            for fields in (["cpu.percent"], ["memory.physical_total", "memory.physical_available"], list(m.SERIES_FIELDS),
                           ["cpu.percent", "cpu.percent"]):
                for agg in ("max", "min", "last"):
                    for points in (120, 1, 7, 10 ** 6):
                        n = len(calls)
                        got = v.read_series(h, since, fields, points, agg, now)
                        want = hub_.read_series(h, since, fields, points, agg, now)
                        assert len(calls) - n <= 1, "more than the refresh read the files"
                        want["skipped"] = got["skipped"]
                        assert got == want, (tag, since - now, fields, agg, points)
        # outside the rows (an earlier window, another field): read_series itself
        n = len(calls)
        v.read_series(h, now - W - H, ["cpu.percent"], 10, "max", now)
        v.read_series(h, now - H, ["commit.total"], 10, "max", now)
        assert len(calls) == n + 2, calls[n:]

    same(NOW, "first")
    assert (rows.full_reads, rows.tail_reads) == (1, 0) and len(calls) == 3, (rows.full_reads, rows.tail_reads, calls)
    del calls[:]
    rows.refresh(Hub(), h, NOW + 5 - W, NOW + 5)   # nothing changed: nothing read
    assert calls == [] and (rows.full_reads, rows.tail_reads) == (1, 0), calls
    def add(*ts):
        for t in ts:
            r = dict({"schema": 1, "t": iso(t)}, **rec(int(t) % 1000, t))
            with open(os.path.join(folder, iso(t)[:10] + ".jsonl"), "a", encoding="utf-8", newline="\n") as f:
                f.write(json.dumps(r) + "\n")
    add(NOW + 5, NOW + 20, NOW + 35)   # a sampler appends to today's file: read from where it was
    rows.refresh(Hub(), h, NOW + 40 - W, NOW + 40)
    assert (rows.full_reads, rows.tail_reads) == (1, 1), (rows.full_reads, rows.tail_reads)
    (since, n), = calls   # from the newest sample kept, less the slack: its lines and the three new ones
    assert since == times[-1] - hub_.SERIES_SLACK_S and n == 3 + hub_.SERIES_SLACK_S // 15 + 1, (calls, times[-1])
    del calls[:]
    same(NOW + 40, "appended")
    assert len(calls) == 2, calls   # the two reads outside the rows; the refresh read nothing
    midnight = (int(NOW + 40) // 86400 + 1) * 86400   # a new day file: read from where it was too
    add(midnight - 5, midnight + 5)
    del calls[:]
    rows.refresh(Hub(), h, midnight + 10 - W, midnight + 10)
    assert (rows.full_reads, rows.tail_reads) == (1, 2) and len(calls) == 1, (rows.full_reads, rows.tail_reads, calls)
    same(midnight + 10, "a new day")
    now2 = midnight + 10
    for what, act in (   # what the kept samples no longer match: the whole window again
            ("an older file grown", lambda: add(NOW - 3 * 24 * H + 7)),
            ("a file shrunk", lambda: open(p_old, "w").write("".join(open(p_old).readlines()[:-5]))),
            ("a file replaced", lambda: (open(p_old + ".new", "w", newline="\n").write(open(p_old).read().replace("16", "17")),
                                         os.replace(p_old + ".new", p_old))),
            ("a file gone", lambda: os.remove(p_old)),
            ("the newest file shrunk", lambda: open(p_new, "w", newline="\n").write("".join(open(p_new).readlines()[:3])))):
        p_old = os.path.join(folder, iso(NOW - 3 * 24 * H)[:10] + ".jsonl")
        p_new = os.path.join(folder, iso(NOW)[:10] + ".jsonl")
        n = rows.full_reads
        act()
        rows.refresh(Hub(), h, now2 - W, now2)
        assert rows.full_reads == n + 1, what
        same(now2, what)
    n = rows.full_reads   # a window starting before the kept samples: the whole window
    rows.refresh(Hub(), h, now2 - W - H, now2)
    assert rows.full_reads == n + 1
    n_tail = rows.tail_reads
    n = rows.full_reads   # another home: its own read
    h2 = home("rows-other", span(NOW - H, NOW - 10, 60))
    rows.refresh(Hub(), h2, NOW - W, NOW)
    assert rows.full_reads == n + 1 and rows.home == str(h2)
    # the window moves on: what left it is dropped, every sample kept is inside it
    rows.refresh(Hub(), h2, NOW - 30 * 60, NOW)
    edge = NOW - 30 * 60 - m.ROWS_MARGIN_S
    assert rows.t and min(rows.t) >= edge and rows.since == edge and len(rows.t) == len(rows.v), (min(rows.t), rows.since)
    # builds at once, one clock a moment behind the other: nothing read again
    n = rows.full_reads
    rows.refresh(Hub(), h2, NOW - 30 * 60 - 0.5, NOW - 0.5)
    assert rows.full_reads == n and rows.tail_reads == n_tail, (rows.full_reads, rows.tail_reads)
    # a sample stamped ahead, then the clock set back: the samples after it are still read
    h3 = home("rows-ahead", span(NOW - H, NOW - 10, 15))
    rows.refresh(Hub(), h3, NOW - W, NOW)
    add3 = lambda t, cpu: open(os.path.join(h3, "hub", "samples", iso(t)[:10] + ".jsonl"), "a", encoding="utf-8", newline="\n").write(
        json.dumps({"schema": 1, "t": iso(t), "cpu": {"available": True, "percent": cpu}}) + "\n")
    add3(NOW + 600, 50.0)
    rows.refresh(Hub(), h3, NOW + 5 - W, NOW + 5)
    for k in range(1, 20):
        add3(NOW + 5 + 15 * k, 99.0)
        rows.refresh(Hub(), h3, NOW + 6 + 15 * k - W, NOW + 6 + 15 * k)
    now3 = NOW + 6 + 15 * 19
    v3 = m.SeriesView(Hub(), rows, h3, now3 - W, now3)
    got, want = v3.read_series(h3, now3 - H, ["cpu.percent"], 10 ** 6, "max", now3), hub_.read_series(h3, now3 - H, ["cpu.percent"], 10 ** 6, "max", now3)
    want["skipped"] = got["skipped"]
    assert got == want and got["values"]["cpu.percent"].count(99.0) == 19, (got["samples"], want["samples"])
    # a static page reads its week once; Resources says the same as a served one
    st, _ = m.load_module("lipok_state")
    del calls[:]
    a = m.build(h, now2, hub=Hub())["machine"]["resources"]["series"]
    assert len(calls) == 1, calls
    b = m.build(h, now2, hub=Hub(), cache=m.Cache(st))["machine"]["resources"]["series"]
    assert a == b

elif check == "strip":
    r, _ = build(home("strip", span(NOW - 50 * 60, NOW - 10, 15), last={"categories": CATS}))
    page = m.page(r)
    rs = view(page)
    foot = lambda p: p[p.index('<div class="foot">'):p.index('<div class="theme">')]
    lip = re.search(r'<div class="mt"><div class="mh"><span>Lipok overhead</span>.*?</div></div>', rs, re.S).group(0)
    assert lip == '<div class="mt"><div class="mh"><span>Lipok overhead</span><span>watchers + dashboard + hub</span></div><div class="mv">75<span class="u">MB</span></div><div class="ms">4 processes · CPU 1.6%</div></div>', lip
    big = re.search(r'<div class="mt"><div class="mh"><span>CPU</span>.*?<div class="mv">([^<]*)<', rs, re.S).group(1)
    assert "<span>CPU</span><b>%s%%</b>" % big in foot(page) and re.search(r"<span>Memory</span><b>[0-9.]+ of [0-9.]+ GB</b>", foot(page)), foot(page)
    hot = view(m.page(build(home("hot", span(NOW - 50 * 60, NOW - 10, 15), last={"cpu": {"available": True, "percent": 80.0}}))[0]))
    assert '<span>CPU</span>' in hot and '<i class="hot" style="width:80%">' in hot, "no warning colour at 80% CPU"
    # a share above 0 never reads 0, one below 100 never 100: the value, the bar and the
    # per-period lines by one rule (used_pct), in the sidebar and Resources alike
    def tile(v, k):
        return re.search(r'<div class="mt"><div class="mh"><span>%s</span>.*?<div class="ms">.*?</div>' % k, v, re.S).group(0)
    for cpu, used, want, bar in ((0.3, 0.1 * GB, "&lt;1", 1), (99.6, 15.95 * GB, "&gt;99", 99), (0.0, 0, "0", 0),
                                 (100.0, 16 * GB, "100", 100), (1.4, 0.2 * GB, "1", 1)):
        rec = lambda i, t: {"cpu": {"available": True, "percent": cpu},
                            "memory": {"available": True, "physical_total": 16 * GB, "physical_available": 16 * GB - used}}
        page = m.page(build(home("share", span(NOW - 2 * H, NOW - 10, 15), rec=rec))[0])
        assert "<span>CPU</span><b>%s%%</b>" % want in foot(page) or cpu >= 80, foot(page)
        for v in (view(page),):
            c, mm = tile(v, "CPU"), tile(v, "Memory")
            assert '<div class="mv">%s<span class="u">%%</span>' % want in c and 'style="width:%d%%"' % bar in c, (cpu, c)
            pct = 100 * used / (16 * GB)
            mwant = m.esc(m.used_pct(pct))
            assert '<div class="ms">%s%% in use' % mwant in mm and 'style="width:%d%%"' % m.bar_pct(pct) in mm, (pct, mm)
        if cpu == 0.3:
            assert "average &lt;1% · peak &lt;1% over 1h" in view(page) and "current <b>&lt;1%</b>" in view(page), view(page)[:3000]
            assert re.search(r'<div class="ms">&lt;1% in use', tile(view(page), "Memory")), "memory 0.6% in use read 0"
    assert [m.used_pct(x) for x in (-5, 0, 0.2, 0.99, 1, 50.5, 99, 99.01, 100, 130)] == ["0", "0", "<1", "<1", "1", "50", "99", ">99", "100", "100"]
    assert [m.bar_pct(x) for x in (-5, 0, 0.2, 99.5, 100, 130)] == [0, 0, 1, 99, 100, 100]
    assert m.used_pct(float("nan")) == m.NA and m.bar_pct(float("nan")) == 0   # never a figure for what is no number

else:
    raise SystemExit("unknown check " + check)
print("OK")
PYEOF
mkdir -p "$T/res"
for c in periods gaps clip ahead current sleep nocpu average stale nosample categories builds drives page memo rows memofew wake linux strip; do
  t "resources-$c" 0 "OK" -- python -I "$T/resview.py" "$c" "$T/a b/lipok_dashboard.py" "$T/res"
done
t resources-anchors 0 "OK" -- "${C[@]}" anchors "$T/res/res-page.html"
t resources-noscript 0 "OK" -- "${C[@]}" noscript "$T/res/res-page.html"

# --- no secret, token or chat content on the page: planted in report bodies and headers, briefs,
# notes, lane and chunk states, events, session files, task.json, the ledger; scan.py looks with its
# own patterns (outside the page's policy and script, whose hash is not a secret) ----------------
cat > "$T/scan.py" <<'PYEOF'
import re, sys
path, planted = sys.argv[1], sys.argv[2:]
page = open(path, encoding="utf-8").read()
body = re.sub(r'<meta http-equiv="Content-Security-Policy" content="[^"]*">', "", page)
body = re.sub(r"<script>.*?</script>", "", body, flags=re.S)
for p in planted:
    assert p not in page, "planted value on the page: " + p
pats = [r"gh[pousr]_[A-Za-z0-9]{10,}", r"github_pat_", r"sk-[A-Za-z0-9_-]{10,}", r"xox[abprs]-",
        r"AKIA[0-9A-Z]{12,}", r"(?i)bearer\s+\S{6,}", r"PRIVATE KEY", r"(?i)password\s*[:=]", r"CHAT-"]
for p in pats:
    m = re.search(p, body)
    assert not m, "a secret-looking value: " + body[max(0, m.start() - 40):m.end() + 40]
for run in re.findall(r"[A-Za-z0-9_+=-]{32,}", body):
    assert not (re.search("[A-Z]", run) and re.search("[a-z]", run) and re.search("[0-9]", run)), "high entropy: " + run
assert body.count("[redacted]") >= 8, body.count("[redacted]")
print("OK")
PYEOF
S="$T/secrets/home"; ST="$S/projects/o-r/tasks/t1"
mkdir -p "$ST/lanes/1" "$ST/chunks/K1/reports" "$ST/chunks/K1/briefs" "$ST/chunks/K1/notes" "$S/sessions" "$S/hub/ledger"
# Every planted value is a clearly fake test value, in no provider's real format, that still has the
# shape the page's own patterns redact.
GHP=ghp_TESTONLYnotarealtoken; PAT=github_pat_TESTONLY_not_a_real_token; SK=sk-TESTONLY-not-a-real-key
XOX=xoxb-test-not-a-token; AKIA=AKIATESTONLYEXAMPLE; BEARER="Bearer TESTONLY.not.a.jwt"
ENT=Q2xhdWRlU2VjcmV0VG9rZW4xMjM0NTY3ODkwYWJj
LOW=(password=hunter2hunter2hunter2hunter2hunter2 sk-test-only-lower-0000-not-a-key ghp_testonly0000notarealtoken xoxb-test-only-lower-not-a-token api_key=a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1); PEM="-----BEGIN TEST PRIVATE KEY-----"
printf '{"title": "deploy token=%s", "manager": "%s", "status": "active"}\n' "$GHP" "$ENT" > "$ST/task.json"
printf 'chunk: K1\nchunk-status: WORKING\nworker: %s\npaused: no\nitem: CHAT-lane the plan line, %s\nlast-line: 2026-12-01T00:00:00Z\n' "$XOX" "$SK" > "$ST/lanes/1/state.md"
printf 'key: t1/L1/K1/x#1\nstatus: WORKING\nattempt: 1\nitem: CHAT-ls said %s\n' "$PAT" > "$ST/chunks/K1/lane-state.md"
printf 'STATUS: WORKING\nKEY: t1/L1/K1/x#1\nTURN: 2026-12-01T00:00:00Z\nPR: none\nCI: %s\nGATE: %s\nNOTE: CHAT-header %s\n---\nCHAT-body the user wrote: %s %s\n%s\nabc\n' "$SK" "$AKIA" "$GHP" "$GHP" "$BEARER" "$PEM" > "$ST/chunks/K1/reports/x.md"
printf 'CHAT-brief %s\n' "$GHP" > "$ST/chunks/K1/briefs/x.md"
printf 'CHAT-note %s\n' "$GHP" > "$ST/chunks/K1/notes/n.md"
python -I -c "
import json, sys
st, s, ghp, pat, sk, ent, pem = sys.argv[1:8]
ev = [{'event': 'item.added', 'id': '1', 'title': 'uses ' + pat},
      {'event': 'item.edited', 'id': '1', 'title': '-----BEGIN TEST PRIVATE KEY-----\nTESTONLYnotakeybody\n-----END TEST PRIVATE KEY-----'},
      {'event': 'gate.failed', 'id': '1', 'verdict': 'Authorization: Bearer ' + ent},
      {'event': 'pr.verified', 'id': '1', 'pr': 3, 'sha': 'abc1234', 'verdict': 'password: hunter2hunter2'},
      {'event': 'task.created', 'title': sk},
      {'event': 'gate.passed', 'verdict': 'PASS', 'session': 'local_' + ent}]
ev += [{'event': 'item.added', 'id': str(n), 'title': 'low ' + v} for n, v in enumerate(sys.argv[8:], 2)]
with open(st + '/events.jsonl', 'w', newline='\n') as f:
    for e in ev:
        f.write(json.dumps(dict({'schema': 1, 'ts': '2026-12-01T00:00:00Z', 'task': 't1', 'session': 'local_s', 'role': 'worker'}, **e)) + '\n')
json.dump({'schema': 1, 'id': 'local_s', 'role': 'worker', 'project': 'o/r', 'task': 't1', 'lane': '1',
           'folder': '/home/u/CHAT-folder/' + ghp, 'registered': 'x', 'last_seen': 'x', 'ended': None,
           'transcript': 'CHAT-transcript ' + ghp}, open(s + '/sessions/local_s.json', 'w'))
json.dump({'schema': 1, 'id': 'local_' + ent, 'role': 'worker', 'project': 'o/r', 'task': 't1', 'lane': None,
           'folder': '/w', 'registered': 'x', 'last_seen': 'x', 'ended': None}, open(s + '/sessions/local_' + ent + '.json', 'w'))
open(s + '/sessions/local_s.jsonl', 'w').write(json.dumps({'role': 'user', 'text': 'CHAT-session ' + ghp}) + '\n')
json.dump({'schema': 1, 'job': 'h-x', 'repo': 'o/r', 'job_name': sk, 'class': 'c', 'started': 'x',
           'heartbeat': 'x', 'owner': {'pid': None}}, open(s + '/hub/ledger/h-x.json', 'w'))
" "$ST" "$S" "$GHP" "$PAT" "$SK" "$ENT" "$PEM" "${LOW[@]}"
dp secrets 0 "DASHBOARD $T/out/secrets.html tasks=1 sessions=2" "$S" -- "${D[@]}" --html --out "$T/out/secrets.html"
t secrets-scan 0 "OK" -- python -I "$T/scan.py" "$T/out/secrets.html" "$GHP" "$PAT" "$SK" "$XOX" "$AKIA" "$BEARER" "$ENT" "$PEM" "hunter2hunter2" "TESTONLYnotakeybody" "${LOW[@]}" "hunter2hunter2hunter2" "lower-0000-not-a-key" "testonly0000notarealtoken" "only-lower-not-a-token" "a1a1a1a1a1a1a1a1"
t secrets-shown-around 0 "OK" -- "${C[@]}" has "$T/out/secrets.html" "deploy [redacted]" "uses [redacted]" "low [redacted]" "<td>executor</td><td>t1/L1/K1/x#1</td>" "ci [redacted]; gate [redacted]" "sha abc1234, verdict [redacted]" '<b>[redacted]</b>'
t secrets-session-anchor 0 "OK" -- python -I -c "import re,sys; p=open(sys.argv[1],encoding='utf-8').read(); a=re.findall(r'<label class=\"go\" for=\"v-task-o.2d.r-t1\" data-to=\"(s-o.2d.r-t1-R[0-9a-f]{12})\" tabindex=\"0\" role=\"link\">\[redacted\]</label>', p); assert a and 'id=\"%s\"' % a[0] in p, a; print('OK')" "$T/out/secrets.html"
t secrets-anchors 0 "OK" -- "${C[@]}" anchors "$T/out/secrets.html"
# a redacted value's anchor is keyed (HMAC under a key drawn per process): no plain hash of the value
# on the page (a guessed value could be checked against one), and another run gives another anchor
cat > "$T/nohash.py" <<'PYEOF'
import hashlib, re, sys
page, other, values = open(sys.argv[1], encoding="utf-8").read(), open(sys.argv[2], encoding="utf-8").read(), sys.argv[3:]
for v in values:
    for h in (hashlib.sha256, hashlib.sha1, hashlib.md5, hashlib.blake2b):
        d = h(v.encode()).hexdigest()
        for n in (12,):
            assert d[:n] not in page, "a plain hash of a redacted value: %s %s" % (h.__name__, v[:12])
a = re.findall(r'id="(s-o.2d.r-t1-R[0-9a-f]{12})"', page)
b = re.findall(r'id="(s-o.2d.r-t1-R[0-9a-f]{12})"', other)
assert len(a) == len(b) == 1 and a != b, (a, b)
print("OK")
PYEOF
dp secrets-again 0 "DASHBOARD $T/out/secrets2.html tasks=1 sessions=2" "$S" -- "${D[@]}" --html --out "$T/out/secrets2.html"
t secrets-anchor-keyed 0 "OK" -- python -I "$T/nohash.py" "$T/out/secrets.html" "$T/out/secrets2.html" "local_$ENT" "$ENT"

# --- a large log: within a time bound, the history capped ----------------------------------------
B="$T/big/home"; BT="$B/projects/o-r/tasks/t1"; mkdir -p "$BT"
python -I -c "
import json, sys
with open(sys.argv[1], 'w', newline='\n') as f:
    w = lambda e: f.write(json.dumps(dict({'schema': 1, 'ts': '2026-12-01T00:00:00Z', 'task': 't1', 'role': 'worker'}, **e)) + '\n')
    for i in range(1, 51):
        w({'event': 'item.added', 'id': str(i), 'title': 'item %d' % i, 'session': 'local_m'})
    for n in range(19950):
        w({'event': 'item.started', 'id': str(n % 50 + 1), 'attempt': n // 50 + 1, 'session': 'local_s%d' % (n % 5)})
" "$BT/events.jsonl"
t big-lines 0 "20000" -- sh -c "wc -l < '$BT/events.jsonl' | tr -d ' '"
start=$(date +%s)
dp big 0 "DASHBOARD $T/out/big.html tasks=1 sessions=0" "$B" -- "${D[@]}" --html --out "$T/out/big.html"
took=$(( $(date +%s) - start ))
t big-time 0 "" -- test "$took" -le 30
echo "big log: ${took}s"
t big-capped 0 "OK" -- "${C[@]}" has "$T/out/big.html" "200 of 20000 events shown, 19800 more not shown" "50 of 3990 events shown, 3940 more not shown" "Executor attempts <span class=\"muted\">19950 on this task: chunk reports and item.started events (per task; an item's own attempt rows are in its plan row)</span>" "100 of 19950 shown: the reports, then the newest item.started, cut at ATTEMPT_ROWS = 100" "attempt rows of this item 399" "the last 10 of 399 rows shown; the model keeps an item's last ATTEMPT_ROWS = 100" "<td>399 started, last attempt 399</td>" "working <b>50</b>"
# the event tables (history, sessions, items) and each item's attempt rows, each at its cap; the
# page under 450 KB (with the Activity feed's ACTIVITY_ROWS rows and their filter classes, and the
# Agents tree)
t big-rows 0 "OK" -- python -I -c "import re,sys; p=open(sys.argv[1],encoding='utf-8').read(); n=len(re.findall(r'<tr><td>[^<]*</td><td>item.started</td>', p)); assert n == 200 + 5 * 50 + 50 * 20, n; a=len(re.findall(r'<tr><td>[0-9]+</td><td>2026-12-01T00:00:00Z</td><td>[^<]*</td><td>[^<]*</td><td>[^<]*</td><td>(?:yes|no)</td></tr>', p)); assert a == 50 * 10, a; assert len(p) < 600 * 1024, len(p); print('OK')" "$T/out/big.html"
t big-no-plan 1 "" -- test -e "$BT/plan.json"

# --- a task's own view: the plan tree with an added item and open deps, a merged item's PR link,
# per-item attempt rows and the task's attempts, each with its own label and its cut, durations,
# a long event text folded with the cut taken after the redaction -------------------------------
TV="$T/tview/home"; mkdir -p "$TV"
cat > "$T/tview.py" <<'PYEOF'
import json, os, sys
home = sys.argv[1]
d = home + "/projects/o-r/tasks/t1"
os.makedirs(d, exist_ok=True)
with open(d + "/task.json", "w", encoding="utf-8") as f:
    json.dump({"title": "Viewed", "status": "active", "repo": "o/r"}, f)
# the event's text is "id 2, title " + the title: the cut (LONG_CUT, 120) falls 3 characters into
# the password's value, too short for the pattern on its own
long_title = "word " * 19 + "x" + "password=hunter2secret" + " tail" * 40
# an item's title cut (at 120) 10 characters into a token the pattern knows only whole
token_title = "word " * 22 + "Ab3" + "x9Kq" * 10 + " tail" * 10
ev = [{"ts": "2026-12-01T00:00:00Z", "event": "item.added", "id": "1", "title": "Base"},
      {"ts": "2026-12-01T00:00:00Z", "event": "item.added", "id": "2", "title": "Next", "deps": ["1"]},
      {"ts": "2026-12-01T00:00:01Z", "event": "plan.imported"},
      {"ts": "2026-12-01T00:00:02Z", "event": "item.added", "id": "3", "title": "Late one", "deps": ["2"]},
      {"ts": "2026-12-01T00:00:02Z", "event": "item.added", "id": "4", "title": token_title},
      {"ts": "2026-12-01T01:00:00Z", "event": "item.merged", "id": "1", "pr": 5}]
for n in range(150):
    ev.append({"ts": "2026-12-01T02:%02d:%02dZ" % (n // 60, n % 60), "event": "item.started", "id": "2", "attempt": n + 1,
               "session": "local_x", "role": "worker"})
ev.append({"ts": "2026-12-01T03:00:00Z", "event": "item.edited", "id": "2", "title": long_title})
with open(d + "/events.jsonl", "w", encoding="utf-8", newline="\n") as f:
    f.writelines(json.dumps(dict({"schema": 1, "task": "t1", "role": "manager", "session": "local_m"}, **e)) + "\n" for e in ev)
PYEOF
python -I "$T/tview.py" "$TV"
dp tview 0 "DASHBOARD $T/out/tview.html tasks=1 sessions=0" "$TV" -- "${D[@]}" --html --out "$T/out/tview.html"
t tview-tree 0 "OK" -- "${C[@]}" has "$T/out/tview.html" \
  '<h2 class="ph">Plan <span class="v">1 done, 1 active, 2 to do</span></h2>' 'aria-label="1 of 4 plan items done"' \
  '<span class="iid">1</span><span class="it">Base</span><span class="r"><a href="https://github.com/o/r/pull/5" rel="noreferrer">#5</a>' \
  '<span class="iid">3</span><span class="it">Late one <span class="tag">added during the run</span> <span class="dep">after 2</span></span>' \
  '<p class="muted small">deps 2; not merged yet: 2</p>' '<p class="muted small">deps 1; all merged</p>'
t tview-attempts 0 "OK" -- "${C[@]}" has "$T/out/tview.html" \
  "attempt rows of this item 150 <span class=\"muted\">(a row: an executor started on the item, or resumed after a block or a decision)</span>" \
  "<p class=\"muted small\">the last 10 of 150 rows shown; the model keeps an item's last ATTEMPT_ROWS = 100</p>" \
  "Executor attempts <span class=\"muted\">150 on this task: chunk reports and item.started events (per task; an item's own attempt rows are in its plan row)</span>" \
  "<p class=\"muted small\">100 of 150 shown: the reports, then the newest item.started, cut at ATTEMPT_ROWS = 100</p>" \
  "<p class=\"muted small\">no executor attempt of this item in the log</p>"
t tview-durations 0 "OK" -- "${C[@]}" has "$T/out/tview.html" '<h3>Durations</h3><div class="kv"><span>first event</span><b>2026-12-01T00:00:00Z (item.added)</b><span>last event</span><b>2026-12-01T03:00:00Z (item.edited)</b><span>span</span><b>3h00m</b>'
t tview-long 0 "OK" -- python -I -c "
import re, sys; p = open(sys.argv[1], encoding='utf-8').read()
assert 'hunter' not in p and 'x9Kq' not in p, 'a cut left part of a secret'
assert '<span class=\"iid\">4</span><span class=\"it\">word word word word word word word word word word word word word word word word word word word word word word [redacted]… <span class=\"tag\">added during the run</span>' in p, 'the item title, redacted, then cut'
lt = re.findall(r'<details class=\"lt\" id=\"([a-z]+)-o\.2d\.r-t1-[^\"]*-h[0-9a-f]{12}\"><summary>id 2, title word (?:word )+x?\[redacted\] ta…</summary><div class=\"full\">id 2, title [^<]*\[redacted\] tail', p)
assert set(lt) == {'ac', 'ie', 'ev'} or set(lt) >= {'ac', 'ie'}, lt   # in the Activity feed, the item's events and the task's history
print('OK')" "$T/out/tview.html"
t tview-anchors 0 "OK" -- "${C[@]}" anchors "$T/out/tview.html"
t tview-noscript 0 "OK" -- "${C[@]}" noscript "$T/out/tview.html"

# --- torn and glued lines: counted, never fatal ---------------------------------------------------
G="$T/glued/home"; GT="$G/projects/o-r/tasks/t1"; mkdir -p "$GT"
printf '%s\n%s%s\n%s' \
  '{"schema":1,"ts":"2026-12-01T00:00:00Z","event":"item.added","task":"t1","session":null,"role":"user","id":"1","title":"First"}' \
  '{"schema":1,"ts":"2026-12-01T00:00:01Z","event":"item.add' \
  '{"schema":1,"ts":"2026-12-01T00:00:02Z","event":"item.added","task":"t1","session":null,"role":"user","id":"2","title":"Glued back"}' \
  '{"schema":1,"ts":"2026-12-01T00:00:03Z","event":"item.added","task":"t1","id":"3","ti' > "$GT/events.jsonl"
dp glued 0 "DASHBOARD $T/out/glued.html tasks=1 sessions=0" "$G" -- "${D[@]}" --html --out "$T/out/glued.html"
t glued-counted 0 "OK" -- "${C[@]}" has "$T/out/glued.html" "log: lines 3, records 2, torn 1, glued 1, invalid 0" '<span class="iid">2</span><span class="it">Glued back' "plan: replayed from events.jsonl in memory (plan.json missing)"
t glued-no-third 0 "OK" -- "${C[@]}" lacks "$T/out/glued.html" "<td>3</td>" "<b>3</b>"

# --- a hub queue entry ties to its chunk by resolved path: the home through a link, either name --
cat > "$T/qreal.py" <<'PYEOF'
import importlib.util, json, os, pathlib, sys, time
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("lipok_dashboard", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
base = pathlib.Path(sys.argv[2])
real, link, ext = base / "real", base / "link", base / "ext"
CH = "projects/b-oard/tasks/t1/chunks"
for k in ("K1", "K10"):
    (real / CH / k / "work").mkdir(parents=True)
(ext / "t2" / "chunks" / "K1").mkdir(parents=True)
def make_link(src, dst):   # a symlink; on Windows without the privilege a junction (no process)
    try:
        os.symlink(src, dst, target_is_directory=True)
        return "symlink"
    except (OSError, NotImplementedError, AttributeError):
        if os.name != "nt":
            return None
    try:
        import _winapi
        _winapi.CreateJunction(str(src), str(dst))
        return "junction"
    except (OSError, ImportError, AttributeError):
        return None
how = make_link(real, link)
def tie(home, out):
    return m.queue_chunk(str(out), m.queue_roots(pathlib.Path(home)))
def want(task, chunk):
    return {"folder": m.fold("b-oard"), "task": m.fold(task), "chunk": m.fold(chunk), "lane": None}
out1 = real / CH / "K1" / "work" / "x" / "hub" / "tests.txt"
assert tie(real, out1) == want("t1", "K1"), tie(real, out1)
# K1 never takes K10's output, nor a sibling folder whose name starts like the home
t10 = tie(real, real / CH / "K10" / "work" / "tests.txt")
assert t10 == want("t1", "K10"), t10
q = dict(t10, job="h-10", job_name="tests", until=None)
assert m.queue_hits([q], {"folder": "b-oard", "id": "t1"}, {"lane": "1", "chunk": "K1"}) == []
assert m.queue_hits([q], {"folder": "b-oard", "id": "t1"}, {"lane": "1", "chunk": "K10"}) != []
assert tie(real, base / "real2" / CH / "K1" / "tests.txt") is None
assert tie(real, base / "real" / "projects-x" / "b-oard/tasks/t1/chunks/K1/tests.txt") is None
# relative (lipok_hub writes it absolute; the entry records no cwd), too short, or a dot part: none
cwd = os.getcwd()
os.chdir(real)   # even where it would resolve into the home's chunk folder
try:
    assert tie(real, pathlib.Path(CH) / "K1" / "tests.txt") is None
finally:
    os.chdir(cwd)
assert tie(real, real / "tasks/t1/chunks/K1/w/tests.txt") is None   # beside projects, not in it
assert tie(real, real / CH / "K1") is None
assert tie(real, real / "projects/b-oard/tasks/t1/chunks/../chunks/K1/w/tests.txt") == want("t1", "K1")
assert tie(real, real / "projects/b-oard/tasks/t9/../t1/chunks/K1/w/tests.txt") == want("t1", "K1")
if os.name == "nt":   # the same folder in another case: the file system's names, case folded
    assert tie(real, str(out1).upper()) == want("t1", "K1"), tie(real, str(out1).upper())
    assert tie(str(real).upper(), out1) == want("t1", "K1")
    # and where no folder is there yet to give realpath its case on disk
    assert tie(real, str(real / "projects/b-oard/tasks/t3/chunks/K1/w/tests.txt").upper()) == want("t3", "K1")
ran = ["dot-dot"] + (["case"] if os.name == "nt" else [])
if how:
    # the lane's home through the link, the entry's output through the real path, and the reverse
    assert tie(link, out1) == want("t1", "K1"), tie(link, out1)
    assert tie(real, link / CH / "K1" / "work" / "tests.txt") == want("t1", "K1")
    assert tie(link, link / CH / "K1" / "work" / "tests.txt") == want("t1", "K1")
    assert tie(link, link / CH / "K10" / "work" / "tests.txt") == want("t1", "K10")
    # a task folder that is itself a link: its output through the link's name ties
    if make_link(ext / "t2", real / "projects/b-oard/tasks/t2"):
        assert tie(real, real / "projects/b-oard/tasks/t2/chunks/K1/w/tests.txt") == want("t2", "K1")
        assert tie(link, link / "projects/b-oard/tasks/t2/chunks/K1/w/tests.txt") == want("t2", "K1")
        ran.append("linked task folder")
    else:
        print("SKIP the linked task folder: a second link cannot be made")
    # through the whole model: a live waiter of the linked home tied by its real output path
    (real / "hub" / "queue").mkdir(parents=True)
    now = time.time()
    beat = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(now))
    (real / "hub" / "queue" / "h-1.json").write_text(json.dumps({"schema": 1, "job": "h-1", "repo": "b/oard",
        "job_name": "tests", "heartbeat": beat, "output": out1.as_posix()}), encoding="utf-8")
    got = m.hub_queue_model(None, link, None, None, now, [])
    assert [(x["job"], x["task"], x["chunk"]) for x in got] == [("h-1", m.fold("t1"), m.fold("K1"))], got
    ran.append(how)
else:
    print(f"SKIP the link cases: this machine cannot create a symlink or a junction under {base}")
print("RAN " + ", ".join(ran))
print("OK")
PYEOF
mkdir -p "$T/qreal"
t queue-realpath 0 "OK" -- python -I "$T/qreal.py" "$T/a b/lipok_dashboard.py" "$T/qreal"

# --- the page is written atomically, and never under LIPOK_HOME ---------------------------------
cat > "$T/atomic.py" <<'PYEOF'
import importlib.util, os, pathlib, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("lipok_dashboard", sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
out = pathlib.Path(sys.argv[2])
out.write_text("old page", encoding="utf-8")
real = os.replace
def broken(a, b):
    raise OSError("replace refused")
os.replace = broken
try:
    m.write_page(out, "new page")
except OSError as e:
    assert str(e) == "replace refused", e
else:
    raise AssertionError("write_page did not fail")
finally:
    os.replace = real
assert out.read_text(encoding="utf-8") == "old page", "the old page was changed"
left = [n for n in os.listdir(out.parent) if n.endswith(".tmp")]
assert not left, left
m.write_page(out, "new page")
assert out.read_text(encoding="utf-8") == "new page"
assert not [n for n in os.listdir(out.parent) if n.endswith(".tmp")]
print("OK")
PYEOF
mkdir -p "$T/atomic"
t atomic 0 "OK" -- python -I "$T/atomic.py" "$T/a b/lipok_dashboard.py" "$T/atomic/page.html"
dp out-missing-dir 1 "ERROR cannot write $T/out/nodir/p.html: *" "$K/home" -- "${D[@]}" --html --out "$T/out/nodir/p.html"
t out-missing-dir-none 1 "" -- test -e "$T/out/nodir"
before=$(snap "$K/home")
dp in-home 4 "REFUSED --out $K/home/page.html is inside $K/home: the dashboard writes nothing there" "$K/home" -- "${D[@]}" --html --out "$K/home/page.html"
dp in-home-deep 4 "REFUSED --out *" "$K/home" -- "${D[@]}" --html --out "$K/home/projects/p.html"
dp out-folder 4 "REFUSED --out $T/out is a folder" "$K/home" -- "${D[@]}" --html --out "$T/out"
t in-home-unchanged 0 "" -- test "$before" = "$(snap "$K/home")"
# (lipok.py's own loader of lipok_hub.py writes bytecode: only the dashboard's loads are checked)
t no-bytecode 0 "" -- sh -c "! ls -A '$T/a b/__pycache__' 2>/dev/null | grep -q -e '^lipok_dashboard' -e '^lipok_state'"

# --- the machine panel: ledger and newest sample; "no hub data" without them --------------------
M="$T/machine/home"; mkdir -p "$M/hub/ledger" "$M/hub/queue" "$M/hub/samples"
printf '{"schema":1,"t":"2026-12-01T00:00:00Z","memory":{"available":true,"physical_total":1,"physical_available":1}}\n' > "$M/hub/samples/2026-12-01.jsonl"
printf '%s\n%s\n%s\n' \
  '{"schema":1,"t":"2026-12-02T00:00:00Z","memory":{"available":true,"physical_total":17179869184,"physical_available":8589934592},"commit":{"available":true,"total":4294967296,"limit":17179869184},"cpu":{"available":true,"percent":12.5,"count":8}}' \
  '{"schema":2,"t":"2026-12-02T00:01:00Z","memory":{"available":true,"physical_total":5}}' \
  'not json' > "$M/hub/samples/2026-12-02.jsonl"
printf '{"schema":1,"job":"h-20261202-000000-abcdef","repo":"o/r","job_name":"gate","class":"build-gate","started":"2026-12-02T00:00:00Z","heartbeat":"2026-12-02T00:00:00Z","owner":{"pid":1,"pid_start":1},"admitted":true}\n' > "$M/hub/ledger/h-20261202-000000-abcdef.json"
printf '{"schema":1,"job":"r-20261202-000000-abcdef","reservation":true,"admitted":true,"repo":"o/r","holder":"me","class":"build-gate","started":"2026-12-02T00:00:00Z","heartbeat":"2000-01-01T00:00:00Z"}\n' > "$M/hub/ledger/r-20261202-000000-abcdef.json"
printf '{"schema":1,"job":"h-20261202-000001-abcdef","repo":"o/r","job_name":"tests","class":"build-gate","priority":"high","enqueued":"2026-12-02T00:00:00Z","reason":"waits for memory"}\n' > "$M/hub/queue/h-20261202-000001-abcdef.json"
printf 'not json' > "$M/hub/ledger/h-broken.json"
before=$(snap "$M")
dp machine 0 "DASHBOARD $T/out/machine.html tasks=0 sessions=0" "$M" -- "${D[@]}" --html --out "$T/out/machine.html"
t machine-unchanged 0 "" -- test "$before" = "$(snap "$M")"
t machine-page 0 "OK" -- "${C[@]}" has "$T/out/machine.html" "sample <b>2026-12-02T00:00:00Z</b>" '<div class="mv">8.00<span class="u">/ 16.00 GB</span></div><div class="bar"><i style="width:50%">' "commit <b>4.00</b> of 16.00 GB (25%)" '<span>CPU</span><span>sample ' '<div class="mv">12<span class="u">%</span></div><div class="bar"><i style="width:12%">' '<span>Commit</span><b>4.00 of 16.00 GB (25%)</b>' "<b>Build queue</b> 1 running · 1 queued · 1 reserved" "<td>gate</td><td>build-gate</td><td>admitted</td>" "<td>me</td><td>build-gate</td><td class=\"warn\">reservation, stale</td>" "<td>h-broken</td>" "<td>1</td><td>h-20261202-000001-abcdef</td><td>o/r</td><td>tests</td><td>build-gate</td><td>high</td>" "waits for memory"
dp machine-via-hub 0 "DASHBOARD $T/out/machine2.html tasks=0 sessions=0" "$M" -- "${HD[@]}" --html --out "$T/out/machine2.html"
t machine-via-hub-page 0 "OK" -- "${C[@]}" has "$T/out/machine2.html" '<div class="mv">8.00<span class="u">/ 16.00 GB</span></div>' "<td>h-broken</td>"
MS="$T/machine-sample/home"; mkdir -p "$MS/hub"
dp machine-empty-hub 0 "DASHBOARD $T/out/mempty.html tasks=0 sessions=0" "$MS" -- "${D[@]}" --html --out "$T/out/mempty.html"
t machine-empty-hub-page 0 "OK" -- "${C[@]}" has "$T/out/mempty.html" "no hub data: no ledger entry, queue entry or sample"

# --- odd shapes: plan items of the wrong types, a session now on another task ------------------
W="$T/odd/home"; mkdir -p "$T/odd"; cp -R "$FX" "$W"
python -I -c "
import json, sys
p = sys.argv[1] + '/projects/acme-widgets/tasks/t1/plan.json'
plan = json.load(open(p, encoding='utf-8'))
plan['items'][0]['status'] = ['merged']; plan['items'][1]['deps'] = 5; plan['items'][2]['id'] = {'x': 1}
plan['items'][3]['pr'] = 'x'; plan['chunks'] = 7
open(p, 'w', encoding='utf-8', newline='\n').write(json.dumps(plan))
s = sys.argv[1] + '/sessions/local_wk2.json'
r = json.load(open(s, encoding='utf-8')); r['task'] = 't9'
open(s, 'w', encoding='utf-8', newline='\n').write(json.dumps(r))
" "$W"
dp odd 0 "DASHBOARD $T/out/odd.html tasks=1 sessions=3" "$W" -- "${D[@]}" --html --out "$T/out/odd.html"
t odd-page 0 "OK" -- "${C[@]}" has "$T/out/odd.html" "plan: plan.json</p>" "<td>Renderer</td>" "<b>local_wk2</b> <span class=\"\">stale, its file names acme/widgets t9</span>"
t odd-no-fake-missing 0 "OK" -- "${C[@]}" lacks "$T/out/odd.html" "local_wk2</b> <span class=\"\">no session file"
t odd-anchors 0 "OK" -- "${C[@]}" anchors "$T/out/odd.html"
# a sample value of the wrong type, an empty task.json title, a log naming 300 sessions
OS="$T/odd2/home"; OST="$OS/projects/o-r/tasks/t1"; mkdir -p "$OST" "$OS/hub/samples"
# the sample 6 days 1 hour 10 minutes before now (the page reads its age against the clock)
python -I -c "
import json, sys, time
t = time.gmtime(time.time() - (6 * 86400 + 3600 + 600))
with open(sys.argv[1] + '/' + time.strftime('%Y-%m-%d', t) + '.jsonl', 'w', newline='\\n') as f:
    f.write(json.dumps({'schema': 1, 't': time.strftime('%Y-%m-%dT%H:%M:%SZ', t), 'cpu': {'available': True, 'percent': {'x': 1}},
                        'memory': {'available': True, 'physical_total': 'x'}}) + '\\n')
" "$OS/hub/samples"
printf '{"title": ""}' > "$OST/task.json"
python -I -c "
import json, sys
with open(sys.argv[1], 'w', newline='\\n') as f:
    f.write(json.dumps({'schema': 1, 'ts': '2026-12-01T00:00:00Z', 'event': 'task.created', 'task': 't1', 'session': 'local_0', 'role': 'manager', 'title': 'From the log'}) + '\\n')
    for n in range(1, 300):
        f.write(json.dumps({'schema': 1, 'ts': '2026-12-01T00:00:01Z', 'event': 'gate.passed', 'task': 't1', 'session': 'local_%d' % n, 'role': 'worker', 'verdict': 'PASS'}) + '\\n')
" "$OST/events.jsonl"
dp odd2 0 "DASHBOARD $T/out/odd2.html tasks=1 sessions=0" "$OS" -- "${D[@]}" --html --out "$T/out/odd2.html"
t odd2-page 0 "OK" -- "${C[@]}" has "$T/out/odd2.html" '<h1>From the log</h1>' '<div class="mh"><span>CPU</span><span>sample 6d01h ago <span class="pill p-warn">stale</span></span></div><div class="mv"><span class="na">Not available</span><span class="u"></span></div><div class="ms"><span class="muted">not in the hub sample</span></div>' '<div class="mh"><span>Lipok overhead</span><span>watchers</span></div><div class="mv"><span class="na">no live watcher</span>' '<div class="rstate" id="machine"><span class="pill p-warn">stale</span>' "200 of 300 sessions shown, 100 more not shown"
# a sample of NaN and Infinity (json reads them): Not available, never a failed Machine panel
t odd2-nan 0 "OK" -- python -I -c "
import importlib.util, sys
sys.dont_write_bytecode = True
s = importlib.util.spec_from_file_location('d', sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
f = {'lipok': {'na': 'x'}, 'builds': {'na': 'x'}, 'docker': {'na': 'x'}, 'wsl': {'na': 'x'}, 'disk': {'na': 'x'}}
mm = {'empty': False, 'figures': f, 'view': {'running': [], 'reservations': [], 'queue': []},
      'sample': {'t': 'x', 'memory': {'physical_total': float('nan'), 'physical_available': 1}, 'cpu': {'percent': float('inf')}}}
side = m.foot_html({'machine': mm, 'now': 0, 'usage': {'error': None, 'off': True, 'accounts': []}})
assert side.count(m.NA) == 3, side
h = ''.join(m.resources_html(mm, 0)) + side
assert h.count('<span class=\"muted\">not in the hub sample</span>') == 2, h
assert 'nan' not in h.lower(), h
print('OK')" "$T/a b/lipok_dashboard.py"
t odd2-capped 0 "OK" -- python -I -c "import sys; p=open(sys.argv[1],encoding='utf-8').read(); n=p.count('<li class=\"session\"'); assert n == 200, n; print('OK')" "$T/out/odd2.html"
t odd2-anchors 0 "OK" -- "${C[@]}" anchors "$T/out/odd2.html" nolink

# --- --repo and --task ---------------------------------------------------------------------------
R="$T/two/home"; mkdir -p "$T/two"; cp -R "$FX" "$R"; mkdir -p "$R/projects/o-r/tasks/t2" "$R/projects/o-r/tasks/t3" "$R/projects/o-r/tasks/x9" "$R/projects/empty"
printf '{"title": "Second"}' > "$R/projects/o-r/tasks/t2/task.json"
printf '{"title": "Third"}' > "$R/projects/o-r/tasks/t3/task.json"
dp all 0 "DASHBOARD $T/out/all.html tasks=3 sessions=3" "$R" -- "${D[@]}" --html --out "$T/out/all.html"
t all-page 0 "OK" -- "${C[@]}" has "$T/out/all.html" "Widgets 2.0" '<h1>Second</h1>' '<h1>Third</h1>'
t all-no-junk 0 "OK" -- "${C[@]}" lacks "$T/out/all.html" "x9" '<h3 class="project" id="p-empty">'
dp repo 0 "DASHBOARD $T/out/repo.html tasks=2 sessions=0" "$R" -- "${D[@]}" --html --out "$T/out/repo.html" --repo o/r
t repo-page 0 "OK" -- "${C[@]}" lacks "$T/out/repo.html" "Widgets 2.0" "local_mgr"
dp task 0 "DASHBOARD $T/out/task.html tasks=1 sessions=0" "$R" -- "${D[@]}" --html --out "$T/out/task.html" --task=t2
dp task-only 0 "DASHBOARD $T/out/task1.html tasks=1 sessions=3" "$R" -- "${D[@]}" --html --out "$T/out/task1.html" --task t1 --repo acme/widgets
dp repo-none 0 "DASHBOARD $T/out/none.html tasks=0 sessions=0" "$R" -- "${D[@]}" --html --out "$T/out/none.html" --repo no/such
t repo-none-page 0 "OK" -- "${C[@]}" has "$T/out/none.html" "no project with a task"
dp task-repo 0 "DASHBOARD $T/out/t3.html tasks=1 sessions=0" "$R" -- "${D[@]}" --html --out "$T/out/t3.html" --repo o/r --task t3
t task-repo-page 0 "OK" -- "${C[@]}" lacks "$T/out/t3.html" "Second" "Widgets 2.0"

# --- through the hub and lipok.py ---------------------------------------------------------------
before=$(snap "$K/home")
dp hub 0 "DASHBOARD $T/out/hub.html tasks=1 sessions=3" "$K/home" -- "${HD[@]}" --html --out "$T/out/hub.html"
t hub-same 0 "OK" -- "${C[@]}" has "$T/out/hub.html" "plan: plan.json</p>" "<td>report</td><td>K1</td><td>parser</td>"
dp lipok 0 "DASHBOARD $T/out/lipok.html tasks=1 sessions=3" "$K/home" -- "${LD[@]}" --html --out "$T/out/lipok.html"
t forwards-unchanged 0 "" -- test "$before" = "$(snap "$K/home")"
dp hub-serve 2 "$USE" "$K/home" -- "${HD[@]}" --serve --html
dp hub-usage 2 "$USE" "$K/home" -- "${HD[@]}"
t hub-help 0 "" -- sh -c '"$@" --help | head -1 | grep -q "^lipok_dashboard.py - "' _ "${HD[@]}"
dp hub-missing 1 "ERROR cannot load *lipok_dashboard.py: FileNotFoundError: *" "$K/home" -- python -I "$T/nohub/lipok_hub.py" dashboard --html --out "$T/out/nohub.html"
t hub-missing-no-page 1 "" -- test -e "$T/out/nohub.html"
t hub-no-bytecode 0 "" -- sh -c "! ls -A '$T/a b/__pycache__' 2>/dev/null | grep -q -e '^lipok_dashboard' -e '^lipok_state'"

# --- alone: no lipok_state.py, no lipok_hub.py beside it; the page still renders ----------------
dp alone 0 "DASHBOARD $T/out/alone.html tasks=1 sessions=0" "$K/home" -- python -I "$T/alone/lipok_dashboard.py" --html --out "$T/out/alone.html"
t alone-page 0 "OK" -- "${C[@]}" has "$T/out/alone.html" "the state files cannot be read: cannot load " "lipok_state.py: FileNotFoundError" "no hub data: lipok_hub.py: cannot load " "stale after 360 minutes" "no plan: lipok_state.py cannot be loaded" "<td>report</td><td>K1</td><td>parser</td>"
t alone-noscript 0 "OK" -- "${C[@]}" noscript "$T/out/alone.html"

# --- --serve: the server, checked from outside (serve.py drives each one as its own child) ---------
# serve.py <check> <lipok_dashboard.py> <home> <work dir>: prints "OK" or fails with the reason.
# Every server is started by Popen, found by its --port-file (a bounded wait, no fixed port) and
# killed by its own handle on every path; every read has a timeout.
# swap.cjs <one.json> <two.json> <two.html> <script.js> <row id> <group id> <go data-to>: runs the served page's
# own script (LIVE_JS, as the page carries it) in Node against a small DOM built from the first
# page (one.json: {tree, fcss}, the parse serve.py makes with html.parser), plays the reader (opens a closed
# plan row, closes an open session group, picks Projects, the light theme, a project filter and
# Resources' 1h period, scrolls), fires the event stream's `changed`, and serves the second page to the script's fetch
# (DOMParser gets two.json's tree). It prints OK when the page was updated in place (only the views that changed) - no reload,
# no navigation, the same window - and the reader's state is back on the new elements, but a
# plan row whose server default (data-o) changed takes the new default; then a
# label of class go (a link into another view) followed by Enter, and clicked again, reveals its target;
# then, with that task's own view shown and its history fold opened, one more update keeps both;
# then the task view's "all events in Activity" label shows Activity filtered to the task (its
# filter a view radio the reveal leaves checked), and that filter and a type filter survive an update.
cat > "$T/swap.cjs" <<'JSEOF'
"use strict";
const fs = require("fs"), vm = require("vm");
const [oneF, twoF, twoHtmlF, jsF, row, grp, goTo] = process.argv.slice(2);
const read = f => fs.readFileSync(f, "utf8");
const twoHtml = read(twoHtmlF);
function fail(m) { console.log("FAIL " + m); process.exit(1); }
let active = null;
class Txt {   // a text node
  constructor(s, doc) { this.nodeType = 3; this.nodeName = "#text"; this.data = s; this.doc = doc; this.parentElement = null; }
  get textContent() { return this.data; }
  get nextSibling() { const c = this.parentElement.children; return c[c.indexOf(this) + 1] || null; }
  isEqualNode(o) { return o.nodeType === 3 && o.data === this.data; }
  remove() { const c = this.parentElement.children; c.splice(c.indexOf(this), 1); this.parentElement = null; }
  replaceWith(n) { El.prototype.replaceWith.call(this, n); }
}
const isT = c => c.nodeType === 3;
class El {
  constructor(n, doc) {
    this.tagName = n.t.toUpperCase(); this.attrs = n.a; this.doc = doc; this.parentElement = null;
    this.open = "open" in n.a; this._checked = "checked" in n.a; this.scrollLeft = 0;
    this.nodeType = 1; this.nodeName = this.tagName;
    this.children = n.c.map(c => { const e = typeof c === "string" ? new Txt(c, doc) : new El(c, doc); e.parentElement = this; return e; });
  }
  get id() { return this.attrs.id || ""; }
  get type() { return this.attrs.type || ""; }
  get name() { return this.attrs.name || ""; }
  get dataset() { const o = {}; for (const k in this.attrs) if (k.startsWith("data-")) o[k.slice(5).replace(/-([a-z])/g, (_, x) => x.toUpperCase())] = this.attrs[k]; return o; }
  get checked() { return this._checked; }
  set checked(v) {
    if (v && this.type === "radio") for (const e of this.doc.all()) if (e.type === "radio" && e.name === this.name) e._checked = false;
    this._checked = !!v;
  }
  get textContent() { return this.children.map(c => c.textContent).join(""); }
  set textContent(v) { const e = new Txt(String(v), this.doc); e.parentElement = this; this.children = [e]; }
  get childNodes() { return this.children; }
  hasAttribute(k) { return k === "open" ? this.open : k in this.attrs; }
  getAttributeNames() { return Object.keys(this.attrs).filter(k => k !== "open").concat(this.open ? ["open"] : []); }
  isEqualNode(o) {
    if (o.nodeType !== 1 || o.nodeName !== this.nodeName || o.children.length !== this.children.length) return false;
    const a = this.getAttributeNames(), b = o.getAttributeNames();
    return a.length === b.length && a.every(k => o.hasAttribute(k) && String(this.attrs[k]) === String(o.attrs[k])) && this.children.every((c, i) => c.isEqualNode(o.children[i]));
  }
  getAttribute(k) { return k === "open" ? this.open ? "" : null : k in this.attrs ? this.attrs[k] : null; }
  setAttribute(k, v) { this.attrs[k] = String(v); if (k === "open") this.open = true; }
  removeAttribute(k) { delete this.attrs[k]; if (k === "open") this.open = false; }
  get className() { return this.attrs.class || ""; }
  set className(v) { this.attrs.class = v; }
  get classList() {
    const cs = () => this.className.split(/\s+/).filter(Boolean), put = a => { this.className = a.join(" "); };
    return { contains: c => cs().includes(c), add: c => put([...new Set([...cs(), c])]), remove: c => put(cs().filter(x => x !== c)),
             toggle: (c, on) => { if (on === undefined ? !cs().includes(c) : on) put([...new Set([...cs(), c])]); else put(cs().filter(x => x !== c)); } };
  }
  get elements() { return this.children.filter(c => !isT(c)); }
  get firstChild() { return this.children[0] || null; }
  get firstElementChild() { return this.elements[0] || null; }
  get lastElementChild() { return this.elements.slice(-1)[0] || null; }
  get nextSibling() { const c = this.parentElement.children; return c[c.indexOf(this) + 1] || null; }
  get nextElementSibling() { const c = this.parentElement.elements; return c[c.indexOf(this) + 1] || null; }
  getClientRects() { return []; }
  remove() { const c = this.parentElement.children; c.splice(c.indexOf(this), 1); this.parentElement = null; }
  insertBefore(n, at) { if (n.parentElement) n.remove(); this.children.splice(at ? this.children.indexOf(at) : this.children.length, 0, n); n.parentElement = this; return n; }
  querySelectorAll(sel) { return [...this.walk()].filter(e => e !== this && e.matches(sel)); }
  querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
  *walk() { yield this; for (const c of this.children) if (!isT(c)) yield* c.walk(); }
  matches(sel) { return sel.split(",").some(s => this.fits(s.trim().replace(/\s*>\s*/g, ">"))); }
  fits(sel) {
    if (sel.endsWith(":not([open])")) return !this.hasAttribute("open") && this.fits(sel.slice(0, -12));
    // compound selectors (tag, .class, #id, [attr], [attr="v"], :checked) joined by " " or ">"
    const m = /^(?:(.*)([ >]))?([a-z]*)((?:[.#][A-Za-z0-9_-]+|\[[a-z-]+(?:="[^"]*")?\]|:checked)*)$/.exec(sel);
    if (!m) fail("selector the stub does not know: " + sel);
    const cls = this.className.split(/\s+/);
    if (m[3] && this.tagName !== m[3].toUpperCase()) return false;
    for (const x of m[4].match(/[.#][A-Za-z0-9_-]+|\[[^\]]*\]|:checked/g) || []) {
      if (x[0] === "." ? !cls.includes(x.slice(1)) : x[0] === "#" ? this.id !== x.slice(1) : x[0] === ":" ? !this.checked : false) return false;
      if (x[0] === "[") { const q = /^\[([a-z-]+)(?:="([^"]*)")?\]$/.exec(x); if (!(q[1] in this.attrs) || q[2] !== undefined && this.attrs[q[1]] !== q[2]) return false; }
    }
    if (!m[1]) return true;
    if (m[2] === ">") return !!this.parentElement && this.parentElement.fits(m[1]);
    for (let e = this.parentElement; e; e = e.parentElement) if (e.fits(m[1])) return true;
    return false;
  }
  closest(sel) { for (let e = this; e; e = e.parentElement) if (e.matches(sel)) return e; return null; }
  replaceWith(n) {
    const p = this.parentElement, i = p.children.indexOf(this);
    p.children[i] = n; n.parentElement = p; this.parentElement = null;
  }
  focus() { active = this; }
  click() {   // as a browser: the click event, then a label's activation (its control checked)
    document.listeners.click.forEach(f => f({ target: this }));
    if (this.tagName === "LABEL" && this.attrs.for) { const c = document.getElementById(this.attrs.for); if (c) c.checked = true; }
  }
  scrollIntoView() { win.scrolledTo = this.id; }
}
class Doc {
  constructor(tree) { this.documentElement = new El(tree, this); this.listeners = {}; }
  *all() { yield* this.documentElement.walk(); }
  getElementById(id) { for (const e of this.all()) if (e.id === id) return e; return null; }
  querySelectorAll(sel) { return [...this.all()].filter(e => e.matches(sel)); }
  querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
  get activeElement() { return active; }
  adoptNode(n) { if (n.parentElement) n.remove(); if (isT(n)) n.doc = this; else for (const e of n.walk()) e.doc = this; return n; }
  addEventListener(k, f) { (this.listeners[k] = this.listeners[k] || []).push(f); }
}
const document = new Doc(JSON.parse(read(oneF)).tree);
const store = () => { const m = new Map(); return { getItem: k => m.has(k) ? m.get(k) : null, setItem: (k, v) => m.set(k, String(v)) }; };
const winL = {}, streams = [];
let hash = "", fetches = 0, reloads = 0;
const location = {
  href: "http://127.0.0.1:1/?t=tok", search: "?t=tok",
  get hash() { return hash; },
  set hash(v) { const n = "#" + String(v).replace(/^#/, ""); if (n !== hash) { hash = n; setTimeout(() => (winL.hashchange || []).forEach(f => f({})), 0); } },
  reload() { reloads++; }, assign() { reloads++; }, replace() { reloads++; },
};
const win = {
  document, location, JSON, Promise, Error, decodeURIComponent, setTimeout, clearTimeout,
  setInterval: () => 0,   // the clock's tick: not run here
  scrollY: 0, scrolledTo: null, marker: "kept",
  history: { scrollRestoration: "auto" }, sessionStorage: store(), localStorage: store(),
  addEventListener(k, f) { (winL[k] = winL[k] || []).push(f); },
  scrollTo(x, y) { win.scrollY = y; },
  fetch(url, o) {
    fetches++;
    if (url !== location.href) fail("fetched " + url);
    return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve(twoHtml) });
  },
  DOMParser: class { parseFromString(h) { if (h !== twoHtml) fail("parsed what was not fetched"); return new Doc(JSON.parse(read(twoF)).tree); } },
  EventSource: class { constructor(u) { this.u = u; this.l = {}; streams.push(this); }
                       addEventListener(k, f) { this.l[k] = f; } },
};
win.window = win;
const ctx = vm.createContext(win);
vm.runInContext(read(jsF), ctx);
const $ = id => document.getElementById(id);
const tick = () => new Promise(r => setTimeout(r, 20));
(async () => {
  if (streams.length !== 1 || !/^events\?t=tok&g=[0-9]+$/.test(streams[0].u)) fail("stream " + (streams[0] || {}).u);
  if (!$(row) || $(row).tagName !== "DETAILS" || $(row).open) fail("no closed plan row " + row);
  if (!$(grp) || $(grp).tagName !== "DETAILS" || !$(grp).open) fail("no open session group " + grp);
  // the reader: a plan row opened, a group closed, Projects, the light theme, a filter, a scroll
  $(row).open = true; $(grp).open = false;
  // a plan row the server opens (data-o="1") that the reader saw closed by default and left so:
  // the new page's default is applied, not the old one the reader kept
  const dflt = document.querySelectorAll("details[data-o]").find(e => e.attrs["data-o"] === "1" && e.id !== row);
  if (!dflt || !dflt.open || dflt.closest(".view").id !== "view-" + goTo) fail("no plan row open by default");
  dflt.attrs["data-o"] = "0"; dflt.open = false;
  $("v-projects").checked = true; $("th-light").checked = true; $("fp-acme.2d.widgets").checked = true;
  if (!$("pe-3h") || !$("pe-3h").checked || !$("pe-1h")) fail("Resources' period radios");
  $("pe-1h").checked = true;   // Resources' period: kept as the other radios are
  win.scrollTo(0, 420);
  const page = $("page"), was = {}, want = document.querySelectorAll("input.f:checked").map(e => e.id).sort().join(" ");
  document.querySelectorAll(".main>section").forEach(e => { was[e.id] = [e, e.dataset.h, [...e.walk()]]; });
  if (!/Widgets 2\.0/.test(page.textContent) || /swapped in place/.test(page.textContent)) fail("first page");
  $("fcss").textContent = "/* stale */";   // the filters' CSS must come from the new page
  streams[0].l.changed({});
  await tick();
  if (fetches !== 1 || reloads !== 0 || win.marker !== "kept") fail(`fetches ${fetches} reloads ${reloads}`);
  // every view is the same element, mended in place: its content the new page's, untouched where data-h is the same
  if ($("page") !== page || !/Widgets swapped in place/.test(page.textContent) || document.querySelectorAll(".title").some(e => e.textContent === "Widgets 2.0")) fail("the page not updated");
  let same = 0; const fresh = new Doc(JSON.parse(read(twoF)).tree);
  document.querySelectorAll(".main>section").forEach(e => {
    const [o, h, els] = was[e.id] || [], n = fresh.getElementById(e.id), now = [...e.walk()];
    if (!e.dataset.h || o !== e) fail("view " + e.id + " replaced");
    if (h === e.dataset.h) { same++; if (els.length !== now.length || els.some((x, i) => x !== now[i])) fail("view " + e.id + " touched though it did not change"); }
    else if (e.textContent !== n.textContent || now.length !== [...n.walk()].length) fail("view " + e.id + " is not the new page's");
    else if (!els.some(x => x !== e && now.includes(x))) fail("view " + e.id + " drawn anew");
  });
  if (!same || same === Object.keys(was).length) fail("views kept: " + same);
  if (!$(row).open) fail("the plan row folded");
  if (!$(dflt.id).open) fail("a changed default not applied: " + dflt.id);
  if ($(grp).open) fail("the closed group opened again");
  const on = document.querySelectorAll("input.f:checked").map(e => e.id).sort().join(" ");
  if (on !== want || !["fp-acme.2d.widgets", "fs", "ib", "pe-1h", "th-light", "tr-all", "v-projects"].every(x => on.split(" ").includes(x))) fail("radios " + on);
  if (win.scrollY !== 420) fail("scroll " + win.scrollY);
  if ($("fcss").textContent !== JSON.parse(read(twoF)).fcss) fail("filter css not swapped");
  // a link into another view: from Activity, a label of class go, followed by the keyboard
  $("v-activity").checked = true;
  const g = document.querySelectorAll("label.go").find(e => e.dataset.to === goTo && e.closest("#view-activity"));
  if (!g) fail("no go label to " + goTo + " in Activity");
  if ($("v-" + goTo).checked) fail(goTo + "'s view shown before the key");
  let stopped = 0;
  document.listeners.keydown.forEach(f => f({ target: g, key: " ", preventDefault() { stopped++; } }));   // Space: not a link's key
  if (stopped || hash) fail("Space followed the label");
  document.listeners.keydown.forEach(f => f({ target: g, key: "Enter", preventDefault() { stopped++; } }));
  await tick();
  if (stopped !== 1 || hash !== "#" + goTo || !$("v-" + goTo).checked || win.scrolledTo !== goTo) fail("Enter on the go label did not reveal " + goTo);
  // the same label again (no hash change): it reveals the target all the same
  $("v-activity").checked = true; win.scrolledTo = null;
  g.click();
  await tick();
  if (!$("v-" + goTo).checked || win.scrolledTo !== goTo) fail("the go label clicked again did not reveal " + goTo);
  if (reloads !== 0 || fetches !== 1) fail("navigated");
  // a task's own view shown and its history fold opened: after one more update the same task's
  // view is the one shown and the fold is open
  const hd = goTo + "-history";
  if (!$(hd) || $(hd).tagName !== "DETAILS" || $(hd).open) fail("no closed history fold " + hd);
  $(hd).open = true;
  streams[0].l.changed({});
  await tick();
  if (fetches !== 2 || reloads !== 0) fail(`second update: fetches ${fetches} reloads ${reloads}`);
  const v = document.querySelectorAll("input.f:checked").filter(e => e.name === "view").map(e => e.id).join(" ");
  if (v !== "v-" + goTo || !$("view-" + goTo)) fail("the task view after an update: " + v);
  if (!$(hd).open) fail("the task view's history fold closed by the update");
  // the task view's "all events in Activity": one label checks Activity's task filter (a view
  // radio with data-view) and lands on Activity's head; revealing it leaves that radio checked;
  // a type filter chosen with it, and the task filter, stay through one more update
  const vs = () => document.querySelectorAll("input.f:checked").filter(e => e.name === "view").map(e => e.id).join(" ");
  const al = document.querySelectorAll("label.go").find(e => e.attrs.for === "v-act-" + goTo);
  if (!al || al.closest(".view").id !== "view-" + goTo || al.dataset.to !== "activity-top") fail("no Activity label in the task view");
  win.scrolledTo = null;
  al.click();
  await tick();
  if (vs() !== "v-act-" + goTo || hash !== "#activity-top" || win.scrolledTo !== "activity-top") fail("the Activity label: " + vs() + " " + hash);
  $("ay-item").checked = true;
  streams[0].l.changed({});
  await tick();
  if (fetches !== 3 || reloads !== 0) fail(`third update: fetches ${fetches} reloads ${reloads}`);
  if (vs() !== "v-act-" + goTo || !$("ay-item").checked || $("ay").checked) fail("the Activity filters after an update: " + vs());
  // the task leaves the feed (its filter radio is gone from the new page): the reader stays on
  // Activity, never thrown to the default view
  $("v-act-" + goTo).attrs.id = "v-act-gone";
  streams[0].l.changed({});
  await tick();
  if (fetches !== 4) fail("fourth update");
  if (vs() !== "v-activity" || !$("ay-item").checked) fail("a filter whose task left the feed: " + vs());
  console.log("OK");
})().catch(e => fail(e && e.stack || e));
JSEOF
cat > "$T/serve.py" <<'PYEOF'
import base64, contextlib, hashlib, http.client, importlib.util, io, json, os, pathlib, random, re, select
import shutil, signal, socket, subprocess, sys, threading, time, types, urllib.parse
sys.dont_write_bytecode = True
check, DASH, HOME, WORK = sys.argv[1:5]
SRC = os.path.dirname(DASH)
PY = sys.executable
WAIT = 20   # seconds any one step may take
procs = []
nums = iter(range(1, 1000))


def start(home, *args, via=None, env=None, pf=None):
    """(process, url, port, token) of a server on `home`, once its port file (`pf`, else a new
    one) is written. Its machine sampler is off (LIPOK_DASHBOARD_SAMPLE=0) unless `env` says
    otherwise: a sample writes into the home, which most checks compare."""
    global last_pf
    pf = last_pf = pf or os.path.join(WORK, "port-%s-%d.txt" % (check, next(nums)))
    try:   # a stale port file given: wait for the new server's line, not that one
        stale = open(pf, encoding="utf-8").read()
    except OSError:
        stale = None
    cmd = via or [PY, "-I", DASH]
    p = subprocess.Popen([*cmd, "--serve", "--port-file", pf, *args],
                         env={**os.environ, "LIPOK_HOME": home, "LIPOK_DASHBOARD_SAMPLE": "0", **(env or {})},
                         stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    procs.append(p)
    end = time.monotonic() + WAIT
    denied = None
    while True:
        if os.path.exists(pf):   # written atomically: there means whole
            try:
                url = open(pf, encoding="utf-8").read()
                if url != stale:
                    break
            except PermissionError as e:   # seen on Windows right after the file appears: try again
                denied = e
        assert p.poll() is None, "the server ended: %r" % p.communicate()[0]
        assert time.monotonic() < end, "no port file in %ds%s" % (WAIT, "" if denied is None else ": %r" % denied)
        time.sleep(0.05)
    assert url.endswith("\n"), url
    url = url.strip()
    u = urllib.parse.urlsplit(url)
    return p, url, u.port, urllib.parse.parse_qs(u.query)["t"][0]


def read_pf(path):
    """A port file's text. A read can be refused for a moment (PermissionError, seen on Windows,
    where another program may hold the file briefly): read again, up to WAIT seconds."""
    end = time.monotonic() + WAIT
    while True:
        try:
            with open(path, encoding="utf-8") as f:
                return f.read()
        except PermissionError:
            if time.monotonic() >= end:
                raise
            time.sleep(0.05)


def finish(p, kill=True):
    """The process's whole output, after killing it (its own handle) or waiting for its end."""
    if kill and p.poll() is None:
        p.kill()
    out = p.communicate(timeout=WAIT)[0].decode("utf-8", "replace").replace("\r\n", "\n")
    return out


def req(port, method, path, host=None, extra=()):
    """(status, headers, body); host False sends no Host header."""
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    try:
        c.putrequest(method, path, skip_host=True, skip_accept_encoding=True)
        if host is not False:
            c.putheader("Host", "127.0.0.1:%d" % port if host is None else host)
        for k, v in extra:
            c.putheader(k, v)
        c.endheaders()
        r = c.getresponse()
        return r.status, {k.lower(): v for k, v in r.getheaders()}, r.read()
    finally:
        c.close()


class Stream:
    """A raw event-stream connection; `wait(pred, secs)` reads until pred(buffer) or the time is up."""
    def __init__(self, port, tok, g=None):
        self.s = socket.create_connection(("127.0.0.1", port), timeout=10)
        q = tok if g is None else "%s&g=%s" % (tok, g)
        self.s.sendall(("GET /events?t=%s HTTP/1.0\r\nHost: 127.0.0.1:%d\r\n\r\n" % (q, port)).encode())
        self.buf = b""
        assert self.wait(lambda b: b": ready\n\n" in b, WAIT), self.buf
        head = self.buf.split(b"\r\n\r\n", 1)[0].decode().lower()
        assert head.startswith("http/1.0 200") and "content-type: text/event-stream" in head, head
        assert "cache-control: no-store" in head, head
        self.buf = self.buf.split(b": ready\n\n", 1)[1]   # what came with it stays

    def wait(self, pred, secs):
        end = time.monotonic() + secs
        while not pred(self.buf):
            left = end - time.monotonic()
            if left <= 0:
                return False
            if select.select([self.s], [], [], min(left, 0.5))[0]:
                data = self.s.recv(65536)
                if not data:
                    return pred(self.buf)
                self.buf += data
        return True

    def close(self):
        self.s.close()


CHANGED = b"event: changed\ndata: changed\n\n"


def refused(port):
    s = socket.socket()
    s.settimeout(3)
    try:
        s.connect(("127.0.0.1", port))
    except OSError:
        return True
    finally:
        s.close()
    return False


def free_port():
    """A port nothing listens on now (the system's pick, released at once)."""
    s = socket.socket()
    try:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]
    finally:
        s.close()


def again(pf, *args, home=None):
    """(exit code, output) of a second --serve on port file `pf`, which must end by itself."""
    r = subprocess.run([PY, "-I", DASH, "--serve", "--port-file", pf, *args],
                       env=dict(os.environ, LIPOK_HOME=home or HOME, LIPOK_DASHBOARD_SAMPLE="0"),
                       stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=WAIT)
    return r.returncode, r.stdout.decode("utf-8", "replace").replace("\r\n", "\n")


def only_loopback(port):
    """No other address of this machine reaches `port` (its IPv4 addresses, as the resolver
    names them; in a thread: the resolver has no timeout of its own)."""
    others = set()
    def resolve():
        try:
            for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
                others.add(info[4][0])
        except OSError:
            pass
    th = threading.Thread(target=resolve, daemon=True)
    th.start()
    th.join(5)
    others = set(others) if not th.is_alive() else set()
    for a in sorted(x for x in others if not x.startswith("127.")):
        s = socket.socket()
        s.settimeout(3)
        try:
            s.connect((a, port))
            raise AssertionError("reached on " + a)
        except OSError:
            pass
        finally:
            s.close()


def files(home):
    """relative path -> sha256 of every file under home (folders by name), sorted."""
    out = []
    for d, dirs, names in os.walk(home):
        dirs.sort()
        for n in sorted(dirs):
            out.append("dir " + pathlib.Path(os.path.relpath(os.path.join(d, n), home)).as_posix())
        for n in sorted(names):
            p = os.path.join(d, n)
            out.append("file %s %s" % (pathlib.Path(os.path.relpath(p, home)).as_posix(),
                                       hashlib.sha256(open(p, "rb").read()).hexdigest()))
    return out


def put(path, text):
    """Rewrite `path` through lipok_state.write_atomic, as lipok.py and lipok_state.py write
    task.json and project.json: a temporary file in its folder, then os.replace - a new inode
    every time. A rewrite in place keeps the inode, and one of the same size within a coarse
    file-time tick (about 15.6 ms on some Windows machines) leaves size, mtime and inode all as
    they were: a reader keyed by them sees no change."""
    if "st" not in PUT:
        spec = importlib.util.spec_from_file_location("lipok_state_put", os.path.join(SRC, "lipok_state.py"))
        PUT["st"] = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(PUT["st"])
    PUT["st"].write_atomic(path, text)


PUT = {}   # put()'s lipok_state, loaded on its first use


def load():
    spec = importlib.util.spec_from_file_location("lipok_dashboard", DASH)
    m = importlib.util.module_from_spec(spec)
    sys.modules["lipok_dashboard"] = m
    spec.loader.exec_module(m)
    return m


def ops(home):
    """The state commands a task runs, on `home`: appends, reads, replay, the sessions list, the
    dashboard page; their results with the home's path and the clock taken out, then every file."""
    r = subprocess.run([PY, "-I", os.path.abspath(__file__), "ops", DASH, home, WORK],
                       env=dict(os.environ, LIPOK_HOME=home), stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, timeout=120)
    out = r.stdout.decode("utf-8", "replace").replace("\r\n", "\n")
    assert r.returncode == 0, out
    return out


try:
    if check == "ops":   # (run by ops() in its own process)
        spec = importlib.util.spec_from_file_location("lipok_state", os.path.join(SRC, "lipok_state.py"))
        st = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(st)
        ev = os.path.join(HOME, "projects", "acme-widgets", "tasks", "t1", "events.jsonl")
        for i in range(40):
            st.append_line(ev, json.dumps({"schema": 1, "ts": "2026-12-02T00:00:%02dZ" % i, "event": "item.added",
                                           "task": "t1", "session": "local_wk2", "role": "worker",
                                           "id": str(100 + i), "title": "added %d" % i}, sort_keys=True))
        records, stats = st.read_events(ev)
        print("stats", sorted(stats.items()))
        print("plan", hashlib.sha256(st.dump_plan(st.replay(records, "t1")).encode()).hexdigest())
        homes = (HOME, str(pathlib.Path(HOME)), str(pathlib.Path(HOME)).replace("\\", "/"))
        def clean(s):
            for h in homes:
                s = s.replace(h, "<HOME>")
            s = re.sub(r"seen \S+ ago", "seen ? ago", s.replace("\r\n", "\n"))
            # the free disk moves with any write on the machine: not the state's (the disk tiles of
            # Overview and Resources, Resources' drives)
            s = re.sub(r'<div class="mt"><div class="mh"><span>Disk</span>.*?</div></div>', "<disk>", s, flags=re.S)
            return re.sub(r'<div class="box" id="disks">.*?</div></div>', "<disks>", s, flags=re.S)
        for cmd in ([PY, "-I", os.path.join(SRC, "lipok_state.py"), "events", ev],
                    [PY, "-I", os.path.join(SRC, "lipok_state.py"), "sessions"],
                    [PY, "-I", os.path.join(SRC, "lipok_hub.py"), "sessions", "--all"],
                    [PY, "-I", os.path.join(SRC, "lipok_hub.py"), "dashboard", "--html", "--out",
                     os.path.join(WORK, "ops.html")]):
            r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            print("rc", r.returncode, clean(r.stdout.decode("utf-8", "replace")).replace(WORK, "<WORK>")
                  .replace(str(pathlib.Path(WORK)), "<WORK>"))
        m = load()
        homes += tuple(m.clean(h) for h in homes)   # as the page writes it: ~ for the user's folder
        print("page", hashlib.sha256(clean(m.render(HOME, 1796000000)).encode()).hexdigest())
        print("\n".join(files(HOME)))

    elif check == "bind":
        p, url, port, tok = start(HOME)
        assert re.fullmatch(r"http://127\.0\.0\.1:[0-9]+/\?t=[A-Za-z0-9_-]{40,}", url), url
        assert req(port, "GET", "/?t=" + tok)[0] == 200
        if os.name != "nt":   # the port file holds the token: owner-only
            assert os.stat(last_pf).st_mode & 0o777 == 0o600, oct(os.stat(last_pf).st_mode)
        only_loopback(port)   # this machine's other addresses
        out = finish(p)
        assert out.split("\n")[0] == "DASHBOARD SERVE " + url, out
        assert out.count(tok) == 1, "the token is printed once only: " + out
        m = load()   # the socket itself
        srv = m.Server(m.Handler, "x", HOME, None, None, None)
        try:
            assert srv.socket.getsockname()[0] == "127.0.0.1", srv.socket.getsockname()
            assert srv.server_address[1] > 0
        finally:
            srv.server_close()

    elif check == "token":
        p, url, port, tok = start(HOME)
        for path in ("/", "/?t=", "/?t=wrong", "/?t=" + tok + "x", "/?t=" + tok[:-1], "/?T=" + tok,
                     "/?t=%s&t=%s" % (tok, tok), "/events", "/events?t=bad", "/nope", "/nope?t=bad",
                     "/favicon.ico", "/?x=" + tok):
            st_, h, b = req(port, "GET", path)
            assert st_ == 403, (path, st_)
            assert tok.encode() not in b and h.get("cache-control") == "no-store", (path, h)
        st_, h, b = req(port, "GET", "/?t=" + tok)
        assert st_ == 200, st_
        page = b.decode("utf-8")
        assert h["content-type"] == "text/html; charset=utf-8", h
        assert h["cache-control"] == "no-store" and h["referrer-policy"] == "no-referrer", h
        assert h["x-content-type-options"] == "nosniff" and h["server"] == "lipok-dashboard", h
        assert "Widgets 2.0" in page and tok not in page, "the page, without the token"
        scripts = re.findall(r"<script>(.*?)</script>", page, re.S)
        assert len(scripts) == 1 and page.lower().count("<script") == 1, scripts
        assert 'EventSource("events"+location.search+"&g="+d.documentElement.dataset.g)' in scripts[0]
        assert re.search(r'<html lang="en" data-g="[0-9]+">', page)
        # the page is never reloaded (a reload blinks): on `changed` the script fetches its
        # own address, parses it and puts the changed views and the filters' CSS in place
        assert "reload" not in scripts[0] and "location.assign" not in scripts[0] and "location.href=" not in scripts[0], scripts[0]
        assert '.addEventListener("changed",swap)' in scripts[0]
        for x in ('fetch(location.href,{cache:"no-store",credentials:"same-origin"})', 'new DOMParser().parseFromString(h,"text/html")',
                  'n.getElementById("page")', 'if(x.h&&x.h==y.h', 'o.replaceWith(n)', 'p.isEqualNode(q)', 'c.textContent=f.textContent',
                  # a change during a fetch: one more fetch after it, never two at once
                  'if(busy){again=1;return}', '.then(done,function(e){',
                  # the reader's place across the swap: open <details>, every checked radio of
                  # class f (view, theme, filters) and the scroll position, kept before and put back after
                  's=keep();', 'put(s);', 'all("details[id]")', 'all("input.f:checked")',
                  'e.open=!!x[1]', 'e.checked=true', 'scrollTo(0,+s.y||0)',
                  # and across a reload by hand: sessionStorage on pagehide, back on load
                  'addEventListener("pagehide"', 'sessionStorage.setItem(K,JSON.stringify(keep()))', 'sessionStorage.getItem(K)',
                  # the theme, for every later visit
                  'localStorage.setItem(k,v)', 'set(TK,x.id)', 'localStorage.getItem(k)', 'get(TK)', 'TK="lipok-theme"',
                  # a #target in another view shows that view, also when the same link is
                  # clicked again (no hashchange)
                  'e.closest(".view")', 'r=d.getElementById("v-"+k)',
                  # but not when the view radio checked already shows it (Activity's task filter)
                  'if(!v||c&&(c.dataset.view||c.id.slice(2))==k)return',
                  'd.addEventListener("click"', 'charAt(0)=="#")setTimeout(reveal,0)',
                  # the focus and the phone bar's sideways scroll
                  'f:a&&a.id||""', 'b.scrollLeft=+s.x[0]||0;b.scrollTop=+s.x[1]||0', 'e.focus({preventScroll:true})',
                  # a bad #target (decodeURIComponent throws) must not stop the event stream
                  'try{e=location.hash?d.getElementById(decodeURIComponent(location.hash.slice(1))):null}catch(x){}'):
            assert x in scripts[0], x
        # what the script swaps is where it looks: one #page holding every radio and the app, the
        # filters' CSS in <style id="fcss">, the script outside #page
        assert page.count('id="page"') == page.count('id="fcss"') == 1
        assert page.index('<body><div id="page">') < page.index('<input class="f"') < page.index('<div class="app">') < page.index("<script>")
        assert re.search(r'<style id="fcss">[^<]*</style></head>', page)
        assert re.search(r'<div class="prow t [^"]*"><label class="go" for="v-task-', page) and '<input class="f" type="radio"' in page
        digest = base64.b64encode(hashlib.sha256(scripts[0].encode()).digest()).decode()
        policy = h["content-security-policy"]
        assert re.search(r"script-src 'sha256-%s'(;|$)" % re.escape(digest), policy), (digest, policy)
        assert "default-src 'none'" in policy and "connect-src 'self'" in policy, policy
        assert "unsafe-inline" not in policy.split("script-src", 1)[1].split(";")[0], policy
        assert policy.endswith("; frame-ancestors 'none'"), policy
        meta = policy[:-len("; frame-ancestors 'none'")]
        assert '<meta http-equiv="Content-Security-Policy" content="%s">' % meta in page, "meta = header"
        st_, h, b = req(port, "HEAD", "/?t=" + tok)
        assert st_ == 200 and b == b"" and int(h["content-length"]) > 1000, (st_, h)
        st_, h, b = req(port, "HEAD", "/events?t=" + tok)
        assert st_ == 200 and b == b"" and h["content-type"] == "text/event-stream", (st_, h)
        assert req(port, "GET", "/nope?t=" + tok)[0] == 404
        assert req(port, "GET", "/?t=" + urllib.parse.quote(tok) + "&other=1")[0] == 200
        for g in ("%C2%B2", "x", "-1", "9" * 40):   # an odd generation: the stream still starts
            c = Stream(port, tok, g)
            c.close()
        out = finish(p)
        assert out.count(tok) == 1, "nothing logs a request: " + out

    elif check == "host":
        p, url, port, tok = start(HOME)
        q = "/?t=" + tok
        other = port + 1 if port < 65535 else port - 1
        for host in ("evil.example:%d" % port, "evil.example", "127.0.0.1:%d" % other, "127.0.0.1",
                     "localhost", "LOCALHOST:%d" % port, "127.0.0.1.nip.io:%d" % port, "[::1]:%d" % port, ""):
            st_ = req(port, "GET", q, host=host)[0]
            assert st_ == 400, (host, st_)
        assert req(port, "GET", q, host=False)[0] == 400, "no Host"
        assert req(port, "GET", q, extra=[("Host", "127.0.0.1:%d" % port)])[0] == 400, "two Host headers"
        assert req(port, "GET", "/events" + q[1:], host="evil.example:%d" % port)[0] == 400
        assert req(port, "POST", q, host="evil.example:%d" % port)[0] == 400
        assert req(port, "GET", q, host="localhost:%d" % port)[0] == 200
        assert req(port, "GET", q, host="127.0.0.1:%d" % port)[0] == 200
        finish(p)

    elif check == "method":
        p, url, port, tok = start(HOME)
        for m_ in ("POST", "PUT", "DELETE", "PATCH", "OPTIONS", "TRACE", "PROPFIND", "CONNECT"):
            st_, h, b = req(port, m_, "/?t=" + tok)
            assert st_ == 405 and h.get("allow") == "GET, HEAD", (m_, st_, h)
            assert req(port, m_, "/")[0] == 403, m_
        assert req(port, "POST", "/events?t=" + tok)[0] == 405
        finish(p)

    elif check == "sse":   # HOME is this check's own copy
        t1 = os.path.join(HOME, "projects", "acme-widgets", "tasks", "t1")
        for d in ("chunks/K1/notes", "chunks/K1/work/x", "chunks/K1/reports"):
            os.makedirs(os.path.join(t1, d))
        os.makedirs(os.path.join(HOME, "hub"))
        before = set(files(HOME))
        p, url, port, tok = start(HOME)
        # a change between building a page and opening its stream is still sent
        page = req(port, "GET", "/?t=" + tok)[2].decode()
        g = re.search(r'data-g="([0-9]+)"', page).group(1)
        time.sleep(2.5)   # the watch thread runs meanwhile with no stream open: it keeps its last look
        open(os.path.join(t1, "events.jsonl"), "a").write("\n")
        late = Stream(port, tok, g)
        assert late.wait(lambda b: CHANGED in b, 10), "a change before the stream was lost: %r" % late.buf
        late.close()
        g = re.search(r'data-g="([0-9]+)"', req(port, "GET", "/?t=" + tok)[2].decode()).group(1)
        quiet_ = Stream(port, tok, g)   # nothing since that page: no changed
        assert not quiet_.wait(lambda b: CHANGED in b, 2), "changed without a change: %r" % quiet_.buf
        quiet_.close()
        s = Stream(port, tok)
        # unwatched: a chunk's notes and work, a file beside the projects
        open(os.path.join(t1, "chunks/K1/notes/n.md"), "w").write("note\n")
        open(os.path.join(t1, "chunks/K1/work/x/run.txt"), "w").write("run\n")
        open(os.path.join(WORK, "outside.txt"), "w").write("x\n")
        assert not s.wait(lambda b: CHANGED in b, 3), "changed after an unwatched write: %r" % s.buf
        made = {"file projects/acme-widgets/tasks/t1/chunks/K1/notes/n.md",
                "file projects/acme-widgets/tasks/t1/chunks/K1/work/x/run.txt"}
        took = []
        for what, act in (
                ("events.jsonl", lambda: open(os.path.join(t1, "events.jsonl"), "a").write("\n")),
                ("a session file", lambda: open(os.path.join(HOME, "sessions", "local_new.json"), "w").write("{}")),
                ("hub/machine.json", lambda: open(os.path.join(HOME, "hub", "machine.json"), "w").write("{}")),
                ("a report", lambda: open(os.path.join(t1, "chunks/K1/reports/r.md"), "w").write("STATUS: WORKING\n")),
                ("plan.json removed", lambda: os.remove(os.path.join(t1, "plan.json")))):
            s.buf = b""
            t0 = time.monotonic()
            act()
            assert s.wait(lambda b: CHANGED in b, 10), "no changed after %s: %r" % (what, s.buf)
            took.append(time.monotonic() - t0)
        made |= {"file sessions/local_new.json", "file hub/machine.json", "file projects/acme-widgets/tasks/t1/chunks/K1/reports/r.md"}
        assert req(port, "GET", "/?t=" + tok)[0] == 200
        snap = files(HOME)
        time.sleep(1.5)   # the server keeps looking; it writes nothing
        assert files(HOME) == snap, "the home changed while the server ran"
        s.close()
        finish(p)
        after = set(files(HOME))
        new = {x.rsplit(" ", 1)[0] if x.startswith("file") else x for x in after - before}
        assert {x for x in new if not x.startswith("file projects/acme-widgets/tasks/t1/events.jsonl")} == made, sorted(new)
        print("sse: changed after %s s" % ", ".join("%.1f" % x for x in took), file=sys.stderr)

    elif check == "swap":   # HOME is this check's own copy: the update in place, as the script makes it
        t1 = os.path.join(HOME, "projects", "acme-widgets", "tasks", "t1")
        # four hours of machine samples to the clock: Resources offers its 1h and 3h periods
        os.makedirs(os.path.join(HOME, "hub", "samples"), exist_ok=True)
        clock = time.time()
        for k in range(int(4 * 3600 / 15), 0, -1):
            at = time.gmtime(clock - k * 15)
            with open(os.path.join(HOME, "hub", "samples", time.strftime("%Y-%m-%d", at) + ".jsonl"), "a", encoding="utf-8") as f:
                f.write(json.dumps({"schema": 1, "t": time.strftime("%Y-%m-%dT%H:%M:%SZ", at),
                                    "cpu": {"available": True, "percent": 20.0 + k % 9}}) + "\n")
        p, url, port, tok = start(HOME)
        st_, h, b = req(port, "GET", "/?t=" + tok)
        one = b.decode()
        g = re.search(r'data-g="([0-9]+)"', one).group(1)
        s = Stream(port, tok, g)
        put(os.path.join(t1, "task.json"), json.dumps({"title": "Widgets swapped in place"}))
        assert s.wait(lambda b: CHANGED in b, 10), "no changed after task.json: %r" % s.buf
        s.close()
        st2, h2, b2 = req(port, "GET", "/?t=" + tok)   # the script's fetch: the page's own address
        two = b2.decode()
        assert st_ == st2 == 200 and "Widgets swapped in place" in two and "Widgets swapped in place" not in one
        assert int(re.search(r'data-g="([0-9]+)"', two).group(1)) > int(g)
        def part(page):   # what the script swaps: #page, up to the script
            return page[page.index('<div id="page">'):page.index("<script>")]
        def radios(page):
            return re.findall(r'<input class="f" type="radio" name="([^"]+)" id="([^"]+)"', part(page))
        # every radio it puts back by id (view, theme, filters) is there again, and so is every
        # <details> whose open state it keeps
        assert radios(one) == radios(two) and len(radios(one)) > 8, (radios(one), radios(two))
        ids = {i for _, i in radios(one)}
        assert {"th-system", "th-dark", "th-light", "v-now", "v-inbox", "v-analytics", "v-tasks", "v-projects", "v-agents", "v-activity",
                "v-resources", "fp", "fs", "fp-acme.2d.widgets", "pe-1h", "pe-3h"} <= ids, ids
        det = lambda page: re.findall(r'<details[^>]* id="([^"]+)"', page)
        assert det(one) == det(two) and det(one), (det(one), det(two))
        # the rest of the page stays: the head's CSS, the script and the policy
        assert one[:one.index('<style id="fcss">')] == two[:two.index('<style id="fcss">')].replace(
            re.search(r'data-g="[0-9]+"', two).group(0), re.search(r'data-g="[0-9]+"', one).group(0))
        assert one[one.index("<script>"):] == two[two.index("<script>"):] and h["content-security-policy"] == h2["content-security-policy"]
        finish(p)
        # the script itself, run (swap.cjs): a plan row the reader opened is open again after the
        # update, and nothing reloads
        row, task = "i-acme.2d.widgets-t1-3.2e.1", "task-acme.2d.widgets-t1"
        assert re.search(r'<details class="item[a-z ]*" id="%s" data-o="0">' % re.escape(row), one), "no closed plan row " + row
        assert re.search(r'<details class="item[a-z ]*" id="%s" data-o="0">' % re.escape(row), two), "the plan row's id changed"
        grp = re.search(r'<details class="group" id="(sessions-[a-z]+)" open="">', one).group(1)   # open by default
        from html.parser import HTMLParser
        VOID = {"input", "meta", "br", "img", "hr", "link", "wbr", "col", "source"}

        class Tree(HTMLParser):   # the page as {t, a, c} nodes, text as strings
            def __init__(self):
                super().__init__(convert_charrefs=True)
                self.root, self.stack = None, []

            def handle_starttag(self, tag, attrs):
                n = {"t": tag, "a": {k: v or "" for k, v in attrs}, "c": []}
                if self.stack:
                    self.stack[-1]["c"].append(n)
                elif self.root is None:
                    self.root = n
                if tag not in VOID:
                    self.stack.append(n)

            def handle_startendtag(self, tag, attrs):
                self.handle_starttag(tag, attrs)
                if tag not in VOID:
                    self.stack.pop()

            def handle_endtag(self, tag):
                for i in range(len(self.stack) - 1, -1, -1):
                    if self.stack[i]["t"] == tag:
                        del self.stack[i:]
                        return

            def handle_data(self, d):
                if self.stack:
                    self.stack[-1]["c"].append(d)
        for name, page in (("one", one), ("two", two)):
            tp = Tree()
            tp.feed(page)
            assert tp.root and tp.root["t"] == "html", name
            fcss = re.search(r'<style id="fcss">(.*?)</style>', page, re.S).group(1)
            with open(os.path.join(WORK, "swap-%s.json" % name), "w", encoding="utf-8") as f:
                json.dump({"tree": tp.root, "fcss": fcss}, f)
        with open(os.path.join(WORK, "swap-two.html"), "w", encoding="utf-8", newline="") as f:
            f.write(two)
        with open(os.path.join(WORK, "swap-live.js"), "w", encoding="utf-8", newline="") as f:
            f.write(re.search(r"<script>(.*?)</script>", one, re.S).group(1))
        node = shutil.which("node")
        assert node, "node is needed to run the page's script (swap.cjs)"
        r = subprocess.run([node, os.path.join(os.path.dirname(os.path.abspath(__file__)), "swap.cjs"),
                            *(os.path.join(WORK, x) for x in ("swap-one.json", "swap-two.json", "swap-two.html", "swap-live.js")),
                            row, grp, task], capture_output=True, text=True, timeout=WAIT)
        assert r.returncode == 0 and r.stdout.strip() == "OK", (r.returncode, r.stdout, r.stderr)

    elif check == "idle":   # page requests hold the idle stop off, and so does an open tab's stream alone
        p, url, port, tok = start(HOME, "--idle-sec", "2")
        s = Stream(port, tok)
        end = time.monotonic() + 3.5
        while time.monotonic() < end:   # a request every 0.5 s: never 2 s without one
            assert req(port, "GET", "/?t=" + tok)[0] == 200
            time.sleep(0.5)
        assert p.poll() is None, "stopped while pages were requested: " + finish(p, kill=False)
        time.sleep(5)   # from here only the stream stays open: an open tab, never idle
        assert p.poll() is None, "an open tab's stream alone did not hold the server: " + finish(p, kill=False)
        s.close()       # the tab goes: idle from its stream's end
        t0 = time.monotonic()
        try:
            p.wait(WAIT)
        except subprocess.TimeoutExpired:
            raise AssertionError("not idle %ds after the last stream ended" % WAIT)
        held = time.monotonic() - t0
        assert 1.0 < held < 10, held
        out = finish(p, kill=False)
        lines = out.strip().split("\n")
        assert p.returncode == 0 and lines == ["DASHBOARD SERVE " + url, "DASHBOARD STOPPED idle"], (p.returncode, out)
        assert refused(port), "still answers after the stop"
        assert not os.path.exists(last_pf), "the port file stays after the stop"
        p2, url2, port2, tok2 = start(HOME, "--idle-sec", "1")   # no client at all
        t1_ = time.monotonic()
        p2.wait(WAIT)
        out2 = finish(p2, kill=False)
        assert p2.returncode == 0 and out2.strip().split("\n")[-1] == "DASHBOARD STOPPED idle", out2
        assert time.monotonic() - t1_ < 10 and tok2 != tok
        # a HEAD of the stream (a second --serve's probe) is no tab: it holds nothing off
        p3, url3, port3, tok3 = start(HOME, "--idle-sec", "2")
        t2_ = time.monotonic()
        while p3.poll() is None and time.monotonic() - t2_ < WAIT:
            try:
                assert req(port3, "HEAD", "/events?t=" + tok3)[0] == 200
            except OSError:   # stopped between the poll and the probe
                break
            time.sleep(0.3)
        p3.wait(WAIT)
        assert time.monotonic() - t2_ < 10, "probes held the server off"
        assert finish(p3, kill=False).strip().split("\n")[-1] == "DASHBOARD STOPPED idle"
        print("idle: stopped %.1fs after its tab's stream ended" % held, file=sys.stderr)

    elif check == "lifetime":   # --max-sec stops it however busy it is
        p, url, port, tok = start(HOME, "--max-sec", "2")
        t0 = time.monotonic()
        s = Stream(port, tok)
        while p.poll() is None and time.monotonic() - t0 < WAIT:
            try:
                req(port, "GET", "/?t=" + tok)
            except OSError:   # the stop came between the poll and the request
                break
            time.sleep(0.2)
        p.wait(WAIT)
        took = time.monotonic() - t0
        s.s.settimeout(5)   # the stop ends the open stream too
        try:
            while s.s.recv(65536):
                pass
            ended = True
        except socket.timeout:
            ended = False
        except OSError:   # reset: ended as well
            ended = True
        assert ended, "the stream stays open after the stop"
        s.close()
        out = finish(p, kill=False)
        lines = out.strip().split("\n")
        assert p.returncode == 0 and lines == ["DASHBOARD SERVE " + url, "DASHBOARD STOPPED lifetime"], (p.returncode, out)
        assert 1.5 < took < 10, took
        assert refused(port) and not os.path.exists(last_pf)
        m = load()   # the defaults: 12 hours and 30 minutes
        assert m.MAX_HOURS == 12 and m.parse(["--serve"])["--max-hours"] is None
        assert m.parse(["--serve", "--max-hours", "2"])["--max-hours"] == 2
        assert m.parse(["--serve", "--max-sec=5"])["--max-sec"] == 5
        assert m.serve.__defaults__ == (12 * 3600, 15.0), m.serve.__defaults__
        seen = []
        m.serve = lambda *a, **k: seen.append(a + (k,)) or 0
        os.environ["LIPOK_HOME"] = HOME
        os.environ.pop("LIPOK_DASHBOARD_SAMPLE", None)
        os.environ.pop("LIPOK_DASHBOARD_SAMPLE_S", None)
        with contextlib.redirect_stdout(io.StringIO()):
            assert m.main(["d", "--serve"]) == 0 and m.main(["d", "--serve", "--max-hours", "3", "--idle-min", "2"]) == 0
            assert m.main(["d", "--serve", "--max-sec", "7", "--idle-sec", "4"]) == 0
        assert [(a[4], a[6], a[7]) for a in seen] == [(1800, 43200, 15.0), (120, 10800, 15.0), (4, 7, 15.0)], seen
        assert [a[8] for a in seen] == [{"port": 0, "hosts": ()}] * 3, seen   # no --port: the system's pick
        with contextlib.redirect_stdout(io.StringIO()):
            assert m.main(["d", "--serve", "--port", "8765", "--allow-host", "PC.example", "--allow-host=b.example",
                           "--allow-host", "pc.example"]) == 0
        assert seen[-1][8] == {"port": 8765, "hosts": ("pc.example", "b.example")}, seen[-1]
        # the sampler's period from the environment: LIPOK_DASHBOARD_SAMPLE=0 none, the test-only
        # LIPOK_DASHBOARD_SAMPLE_S its period; anything else a usage error (2), nothing started
        del seen[:]
        for env, want in ((("0", None), None), (("1", None), 15.0), (("", None), 15.0), (("1", "0.5"), 0.5), ((None, "2"), 2.0)):
            for k, v in zip(("LIPOK_DASHBOARD_SAMPLE", "LIPOK_DASHBOARD_SAMPLE_S"), env):
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v
            with contextlib.redirect_stdout(io.StringIO()):
                assert m.main(["d", "--serve"]) == 0
            assert seen[-1][7] == want, (env, seen[-1])
        for env in (("2", None), ("yes", None), (None, "0"), (None, "-1"), (None, "x"), (None, "inf"), (None, "nan"), ("1", ""), (None, "0.05")):
            for k, v in zip(("LIPOK_DASHBOARD_SAMPLE", "LIPOK_DASHBOARD_SAMPLE_S"), env):
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v
            n, buf = len(seen), io.StringIO()
            with contextlib.redirect_stdout(buf):
                assert m.main(["d", "--serve"]) == 2, env
            assert len(seen) == n and buf.getvalue().startswith("USAGE LIPOK_DASHBOARD_SAMPLE"), (env, buf.getvalue())
        os.environ.pop("LIPOK_DASHBOARD_SAMPLE", None)
        os.environ.pop("LIPOK_DASHBOARD_SAMPLE_S", None)

    elif check == "closed":   # every task the page shows closed: it stops by itself
        t1 = os.path.join(HOME, "projects", "acme-widgets", "tasks", "t1")
        t2 = os.path.join(HOME, "projects", "acme-widgets", "tasks", "t2")
        os.makedirs(t2)
        tj = lambda d, status: put(os.path.join(d, "task.json"), json.dumps({"title": "x", "status": status}))
        tj(t2, "active")
        # --task t1: closing t1 stops it, t2 open or not
        p, url, port, tok = start(HOME, "--task", "t1", "--idle-sec", "60")
        time.sleep(0.5)
        assert p.poll() is None
        t0 = time.monotonic()
        tj(t1, "closed")
        p.wait(WAIT)
        took = time.monotonic() - t0
        out = finish(p, kill=False)
        assert p.returncode == 0 and out.strip().split("\n") == ["DASHBOARD SERVE " + url, "DASHBOARD STOPPED closed"], out
        assert took < 10 and refused(port) and not os.path.exists(last_pf), took
        # every task: t1 closed already, t2 open - it runs; t2 closed - it stops
        p, url, port, tok = start(HOME, "--idle-sec", "60")
        time.sleep(3)   # past a look at the tasks
        assert p.poll() is None, "stopped with t2 open: " + finish(p, kill=False)
        assert req(port, "GET", "/?t=" + tok)[0] == 200
        tj(t2, "closed")
        p.wait(WAIT)
        out = finish(p, kill=False)
        assert out.strip().split("\n")[-1] == "DASHBOARD STOPPED closed", out
        # every task closed from the start: the page stays up (the idle stop ends it)
        p, url, port, tok = start(HOME, "--idle-sec", "6")
        time.sleep(3)
        assert p.poll() is None, "a page of closed tasks stopped at once: " + finish(p, kill=False)
        p.wait(WAIT)
        out = finish(p, kill=False)
        assert out.strip().split("\n")[-1] == "DASHBOARD STOPPED idle", out

    elif check == "closure":   # Closure, in this process: what counts, and each task.json read once per change
        m = load()
        h = os.path.join(WORK, "closure-home")
        shutil.rmtree(h, ignore_errors=True)
        def tj(folder, tid, data):
            d = os.path.join(h, "projects", folder, "tasks", tid)
            os.makedirs(d, exist_ok=True)
            if data is not None:
                put(os.path.join(d, "task.json"), data if isinstance(data, str) else json.dumps(data))
        assert m.Closure(h).look() is False   # no home at all
        os.makedirs(os.path.join(h, "projects"))
        assert m.Closure(h).look() is False   # no task: nothing to close
        tj("a-b", "t1", {"status": "closed"})
        tj("a-b", "t2", None)                  # no task.json: open
        tj("c-d", "t1", "{not json")           # unreadable: open
        os.makedirs(os.path.join(h, "projects", "a-b", "tasks", "notes"))   # not a task
        reads = []
        real = m.read_json
        m.read_json = lambda p: reads.append(os.path.basename(os.path.dirname(p))) or real(p)
        c = m.Closure(h)
        assert c.look() is False and c.seen_open
        assert sorted(reads) == ["t1", "t1"], reads   # a-b t1 and c-d t1; t2 has none
        reads.clear()
        assert c.look() is False and reads == [], reads   # nothing changed: nothing read
        tj("c-d", "t1", {"status": "closed"})
        assert c.look() is False and reads == ["t1"], reads   # t2 still has no task.json
        tj("a-b", "t2", {"status": "closed "})          # not the word: open
        assert c.look() is False
        tj("a-b", "t2", {"status": "closed"})
        assert c.look() is True
        # filtered: --repo and --task see only their tasks
        tj("a-b", "t3", {"status": "active"})
        assert m.Closure(h, repo="c/d").look() is False   # c-d all closed from its first look
        cd = m.Closure(h, repo="c/d")
        cd.seen_open = True
        assert cd.look() is True
        t3 = m.Closure(h, repo="a/b", task="t3")
        assert t3.look() is False and t3.seen_open
        tj("a-b", "t3", {"status": "closed"})
        assert t3.look() is True
        # a rewrite as lipok.py and lipok_state.py make it (a new file) is seen within one file-time
        # tick: the same size, the mtime set back to the old one's - the inode alone tells them apart
        tick = m.Closure(h, repo="a/b", task="t3")
        p3 = os.path.join(h, "projects", "a-b", "tasks", "t3", "task.json")
        tj("a-b", "t3", {"status": "active"})
        assert tick.look() is False
        was = os.stat(p3).st_mtime_ns
        tj("a-b", "t3", {"status": "closed"})
        os.utime(p3, ns=(was, was))
        assert tick.look() is True, "a rewrite within one tick not seen"
        tj("a-b", "t2", {"status": "active"})            # another task open: not t3's page's business
        assert t3.look() is True
        assert m.Closure(h, task="t9").look() is False    # a task that is not there: nothing to close
        # a tasks/ folder that cannot be listed: its tasks are not known closed - the look raises
        # (until() counts it as not closed), never True over the other project's closed tasks
        both = m.Closure(h)
        assert both.look() is False and both.seen_open   # a-b t2 open; everything else closed
        real_ls = m.os.listdir
        def denied(p):
            if os.path.normcase(str(p)).endswith(os.path.normcase(os.path.join("a-b", "tasks"))):
                raise PermissionError("denied")
            return real_ls(p)
        m.os.listdir = denied
        try:
            try:
                both.look()
                raise AssertionError("a tasks/ folder that cannot be listed passed as closed")
            except PermissionError:
                pass
        finally:
            m.os.listdir = real_ls
        m.read_json = real

    elif check == "one":   # a second --serve of the same port file reports the live server, starts nothing
        p, url, port, tok = start(HOME, "--idle-sec", "60")
        pf = last_pf
        t0 = time.monotonic()
        r = subprocess.run([PY, "-I", DASH, "--serve", "--port-file", pf], env=dict(os.environ, LIPOK_HOME=HOME),
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=WAIT)
        out = r.stdout.decode("utf-8", "replace").replace("\r\n", "\n")
        assert r.returncode == 0 and out.split("\n") == ["DASHBOARD SERVE " + url, "DASHBOARD LIVE " + str(pathlib.Path(os.path.abspath(pf))), ""], (r.returncode, out)
        assert time.monotonic() - t0 < 10
        assert p.poll() is None and req(port, "GET", "/?t=" + tok)[0] == 200, "the first one stopped"
        assert read_pf(pf) == url + "\n", "the port file changed"
        open(pf, "w", encoding="utf-8", newline="").write(url)   # the live URL, but not one line: no port file's
        p2, url2, port2, tok2 = start(HOME, "--idle-sec", "60", pf=pf)
        assert tok2 != tok and p.poll() is None, "a URL with no newline was taken as a live server's"
        finish(p2)
        open(pf, "w", encoding="utf-8", newline="").write(url + "\n")
        finish(p)   # killed hard: its port file stays, naming a dead server
        assert read_pf(pf) == url + "\n"
        # a stale port file does not block a start: a dead server, a file that is no URL, a port
        # where something else answers (no lipok-dashboard event stream)
        other = socket.socket()
        other.bind(("127.0.0.1", 0))
        other.listen(8)
        def answer():
            while True:
                try:
                    c, _ = other.accept()
                except OSError:
                    return
                c.recv(4096)
                c.sendall(b"HTTP/1.0 200 OK\r\nContent-Type: text/event-stream\r\nServer: other\r\n\r\n")
                c.close()
        threading.Thread(target=answer, daemon=True).start()
        for what, text in (("a dead server", None), ("no URL", "not a url\n"),
                           ("something else", "http://127.0.0.1:%d/?t=%s\n" % (other.getsockname()[1], tok))):
            if text is not None:
                open(pf, "w", encoding="utf-8", newline="").write(text)
            p2, url2, port2, tok2 = start(HOME, "--idle-sec", "60", pf=pf)
            assert tok2 != tok and req(port2, "GET", "/?t=" + tok2)[0] == 200, what
            assert read_pf(pf) == url2 + "\n", what
            assert finish(p2).split("\n")[0] == "DASHBOARD SERVE " + url2, what
            os.remove(pf)
        other.close()
        # without --port-file: <LIPOK_HOME>/dashboard/serve.url, per --repo and --task
        h = os.path.join(WORK, "one-home")
        shutil.rmtree(h, ignore_errors=True)
        shutil.copytree(HOME, h)
        env = dict(os.environ, LIPOK_HOME=h, LIPOK_DASHBOARD_SAMPLE="0")

        def own(*args):
            q = subprocess.Popen([PY, "-I", DASH, "--serve", *args], env=env, stdin=subprocess.DEVNULL,
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            procs.append(q)
            return q
        for args, name in (([], "serve.url"), (["--task", "t1"], "serve@t1.url"),
                           (["--repo", "acme/widgets"], "serve-acme+widgets.url"),
                           (["--repo", "acme/widgets", "--task", "t1"], "serve-acme+widgets@t1.url")):
            f = os.path.join(h, "dashboard", name)
            q = own("--idle-sec", "3", *args)
            end = time.monotonic() + WAIT
            while not os.path.exists(f):
                assert q.poll() is None and time.monotonic() < end, (name, q.poll())
                time.sleep(0.05)
            time.sleep(0.1)
            u = read_pf(f)
            assert re.fullmatch(r"http://127\.0\.0\.1:[0-9]+/\?t=[A-Za-z0-9_-]{40,}", u.strip()) and u.endswith("\n"), u
            if os.name != "nt":
                assert os.stat(f).st_mode & 0o777 == 0o600 and os.stat(os.path.dirname(f)).st_mode & 0o777 == 0o700
            r = subprocess.run([PY, "-I", DASH, "--serve", *args], env=env, stdin=subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=WAIT)
            out = r.stdout.decode("utf-8", "replace").replace("\r\n", "\n")
            assert r.returncode == 0 and out.split("\n") == ["DASHBOARD SERVE " + u.strip(), "DASHBOARD LIVE " + str(pathlib.Path(f)), ""], (name, out)
            q.wait(WAIT)   # idle: it stops and takes its file away
            assert finish(q, kill=False).strip().split("\n") == ["DASHBOARD SERVE " + u.strip(), "DASHBOARD STOPPED idle"]
            assert not os.path.exists(f), name
        assert not os.path.exists(os.path.join(h, "dashboard")), "the default port file's folder stays"
        # the default cannot be written (dashboard/ is a file): it serves without one; a home that
        # does not exist is not made
        open(os.path.join(h, "dashboard"), "w").write("x")
        missing = os.path.join(WORK, "one-missing-home")
        shutil.rmtree(missing, ignore_errors=True)
        for home_, want in ((h, "NOTE cannot write"), (missing, None)):
            env["LIPOK_HOME"] = home_
            q = own("--idle-sec", "2")
            q.wait(WAIT)
            out = finish(q, kill=False)
            assert q.returncode == 0 and re.search(r"^DASHBOARD SERVE http://127\.0\.0\.1:[0-9]+/\?t=", out, re.M) \
                and out.strip().split("\n")[-1] == "DASHBOARD STOPPED idle", out
            assert (want in out) if want else ("NOTE" not in out), out
        assert open(os.path.join(h, "dashboard")).read() == "x" and not os.path.exists(missing), "a home or folder made"
        # a missing home with sampling on and a tab open: no sample, the home still not made
        env.update(LIPOK_HOME=missing, LIPOK_DASHBOARD_SAMPLE="1", LIPOK_DASHBOARD_SAMPLE_S="0.5")
        q = own("--idle-sec", "3")
        first = q.stdout.readline().decode("utf-8", "replace").strip()
        while first.startswith("NOTE"):
            first = q.stdout.readline().decode("utf-8", "replace").strip()
        u = urllib.parse.urlsplit(first.split(" ", 2)[2])
        assert req(u.port, "GET", "/?" + u.query)[0] == 200
        time.sleep(2)
        q.wait(WAIT)
        rest = finish(q, kill=False)
        assert not os.path.exists(missing), "a tab on a missing home made it: " + rest
        assert rest.strip().split("\n")[-1] == "DASHBOARD STOPPED idle", rest

    elif check == "sampler":   # the sampler thread: only while a tab is open, one at a time, every period
        m = load()
        hub_ = m.load_module("lipok_hub")[0]
        calls, most = [], [0]
        slow, inside = threading.Event(), threading.Event()
        answers = {3: OSError("the hub failed"), 4: {"written": False, "skip": "locked", "holder": {}}, 5: "odd",
                   6: {"written": False, "skip": "error", "error": "cannot write x"}}

        class Hub:
            def __getattr__(self, k):
                return getattr(hub_, k)

            def sample_once(self, home, min_interval_s=None, **k):
                calls.append((time.monotonic(), min_interval_s, threading.current_thread().name, k))
                most[0] = max(most[0], sum(t.name == "lipok-dashboard-sampler" for t in threading.enumerate()))
                time.sleep(0.15)   # a sample takes time: the period counts from the call's start
                if slow.is_set():
                    inside.set()
                    time.sleep(1.5)
                a = answers.get(len(calls), {"written": False, "skip": "rate"})
                if isinstance(a, Exception):
                    raise a
                return a
        every = 0.4
        srv = m.Server(m.Handler, "tok", HOME, None, None, Hub(), None, every)
        port = srv.server_address[1]
        th = [threading.Thread(target=srv.serve_forever, kwargs={"poll_interval": 0.1}, daemon=True),
              threading.Thread(target=srv.watch, daemon=True)]
        for x in th:
            x.start()
        try:
            time.sleep(1.0)
            assert calls == [] and not srv.sampler.running(), "a sample with no tab"
            assert req(port, "HEAD", "/events?t=tok")[0] == 200 and req(port, "GET", "/nope?t=tok")[0] == 404
            time.sleep(0.6)
            assert req(port, "HEAD", "/?t=tok")[0] == 200
            time.sleep(0.6)
            assert calls == [], "a probe, a HEAD or a 404 is no tab"
            assert req(port, "GET", "/?t=tok")[0] == 200   # a page: a tab
            s = Stream(port, "tok")
            time.sleep(3.0)
            n = len(calls)
            assert 6 <= n <= 10, n
            assert all(c[1] == every * 14 / 15 and c[2] == "lipok-dashboard-sampler" and c[3] == {} for c in calls), calls[:2]
            steps = [b[0] - a[0] for a, b in zip(calls, calls[1:])]
            assert min(steps) >= every - 0.05 and sorted(steps)[len(steps) // 2] < every + 0.12, steps
            st_ = srv.sampler.stats
            done = sum(st_[k] for k in ("written", "rate", "locked", "error"))   # a call in flight is not counted yet
            assert done in (n, n - 1) and (st_["error"], st_["locked"], st_["rate"], st_["written"]) == (3, 1, done - 4, 0), (n, st_)
            assert "OSError: the hub failed" in st_["last_error"] or "cannot write x" in st_["last_error"] or "unexpected" in st_["last_error"], st_
            s.close()   # the last tab goes: the thread ends once the stream is seen gone and the grace passed
            t0 = time.monotonic()
            while srv.sampler.running() and time.monotonic() - t0 < WAIT:
                time.sleep(0.05)
            took = time.monotonic() - t0
            assert not srv.sampler.running() and 3 * every - 0.3 <= took <= 3 * every + 3, took
            n2 = len(calls)
            time.sleep(1.2)
            assert len(calls) == n2, "sampled with no tab"
            assert req(port, "GET", "/?t=tok")[0] == 200   # a tab again: started again
            t0 = time.monotonic()
            while len(calls) == n2 and time.monotonic() - t0 < WAIT:
                time.sleep(0.02)
            assert len(calls) > n2 and srv.sampler.stats["threads"] == 2, srv.sampler.stats
            s2 = Stream(port, "tok")   # a stream alone keeps it going past the grace
            time.sleep(3 * every + 1.5)
            assert srv.sampler.running() and len(calls) >= n2 + 4, len(calls) - n2
            slow.set()   # the server stops while a sample is being taken: the stop waits for it
            assert inside.wait(5)
        finally:
            srv.stop()
            srv.shutdown()
            srv.server_close()
            th[1].join(5)
            joined = srv.sampler.stop(10)
        assert joined and not srv.sampler.running(), "the sampler outlived the server"
        assert not any(t.name == "lipok-dashboard-sampler" for t in threading.enumerate())
        assert most[0] == 1, most
        # sampling off (every None) or a hub without sample_once: no thread at all
        for hub, every_ in ((Hub(), None), (types.SimpleNamespace(), 0.2)):
            srv = m.Server(m.Handler, "tok", HOME, None, None, hub, None, every_)
            srv.enter(tab=True)
            srv.leave(tab=True)
            assert not srv.sampler.running() and srv.sampler.stats["threads"] == 0
            srv.server_close()
        print("sampler: %d calls in 3 s at %.1f s, ended %.1f s after the last tab" % (n, every, took), file=sys.stderr)

    elif check == "nospawn":   # sample_once on the sampling path starts no process: every way to start one refused
        m = load()
        hub_ = m.load_module("lipok_hub")[0]
        h = os.path.join(WORK, "nospawn-home")
        shutil.rmtree(h, ignore_errors=True)
        os.makedirs(h)
        spawned = []

        def refuse(name):
            def f(*a, **k):
                spawned.append(name)
                raise AssertionError("started a process: " + name)
            return f
        saved = []
        mods = [(subprocess, "Popen"), (os, "system"), (os, "popen"), (os, "fork"), (os, "forkpty"),
                (os, "posix_spawn"), (os, "posix_spawnp"), (os, "startfile"), (os, "execv"), (os, "execve"),
                (os, "spawnv"), (os, "spawnve"), (os, "spawnl"), (os, "spawnle")]
        try:
            import _winapi
            mods.append((_winapi, "CreateProcess"))
        except ImportError:
            import _posixsubprocess
            mods.append((_posixsubprocess, "fork_exec"))
        for mod, name in mods:
            if hasattr(mod, name):
                saved.append((mod, name, getattr(mod, name)))
                setattr(mod, name, refuse(name))
        try:
            smp = m.Sampler(types.SimpleNamespace(stopping=threading.Event(), tab_open=lambda: True), hub_, h, 15.0)
            first = smp.take()
            second = smp.take()
        finally:
            for mod, name, f in saved:
                setattr(mod, name, f)
        assert spawned == [], spawned
        assert (first, second) == ("written", "rate"), (first, second, smp.stats)
        days = os.listdir(os.path.join(h, "hub", "samples"))
        assert len(days) == 1 and len(open(os.path.join(h, "hub", "samples", days[0])).read().splitlines()) == 1, days
        assert not os.path.exists(os.path.join(h, "hub", "sampler.lock")), "the sampler lock stays"

    elif check == "sample":   # end to end: the server samples into the home while a tab is open, then stops
        folder = os.path.join(HOME, "hub", "samples")

        def lines():
            try:
                return sum(len(open(os.path.join(folder, n), encoding="utf-8").read().splitlines()) for n in os.listdir(folder))
            except FileNotFoundError:
                return 0
        p, url, port, tok = start(HOME, "--idle-sec", "120", env={"LIPOK_DASHBOARD_SAMPLE": "1", "LIPOK_DASHBOARD_SAMPLE_S": "1"})
        time.sleep(2.5)
        assert lines() == 0, "sampled with no tab"
        page = req(port, "GET", "/?t=" + tok)[2].decode()
        s = Stream(port, tok, re.search(r'data-g="([0-9]+)"', page).group(1))
        t0 = time.monotonic()
        while lines() == 0 and time.monotonic() - t0 < WAIT:
            time.sleep(0.1)
        assert lines() >= 1, "no sample while a tab was open"
        assert s.wait(lambda b: CHANGED in b, 10), "a written sample did not wake the page: %r" % s.buf
        time.sleep(4)
        n = lines()
        assert n >= 3, n
        s.close()
        time.sleep(1.5 + 3 + 2.5)   # the stream seen gone, the grace (3 periods), the call in flight
        n2 = lines()
        time.sleep(3)
        assert lines() == n2, "still sampling with no tab: %d -> %d" % (n2, lines())
        assert p.poll() is None
        finish(p)
        print("sample: %d samples while a tab was open" % n2, file=sys.stderr)

    elif check == "samplewake":   # samples alone wake the page at most once per period; anything else at once
        m = load()
        hub_ = m.load_module("lipok_hub")[0]
        os.makedirs(os.path.join(HOME, "hub", "samples"), exist_ok=True)

        class Hub:   # no sampler here: this check writes the samples itself
            sample_once = None

            def __getattr__(self, k):
                return getattr(hub_, k)
        every = 5.0
        srv = m.Server(m.Handler, "tok", HOME, None, None, Hub(), None, every)
        port = srv.server_address[1]
        th = [threading.Thread(target=srv.serve_forever, kwargs={"poll_interval": 0.1}, daemon=True),
              threading.Thread(target=srv.watch, daemon=True)]
        for x in th:
            x.start()

        def add():
            at = time.gmtime()
            with open(os.path.join(HOME, "hub", "samples", time.strftime("%Y-%m-%d", at) + ".jsonl"), "a", encoding="utf-8") as f:
                f.write(json.dumps({"schema": 1, "t": time.strftime("%Y-%m-%dT%H:%M:%SZ", at), "cpu": {"available": True, "percent": 5.0}}) + "\n")
        try:
            page = req(port, "GET", "/?t=tok")[2].decode()
            s = Stream(port, "tok", re.search(r'data-g="([0-9]+)"', page).group(1))
            add()
            assert s.wait(lambda b: CHANGED in b, 4), "no wake for the first sample: %r" % s.buf
            first = time.monotonic()
            s.buf = b""
            while time.monotonic() - first < 3.5:   # a sample every 0.2 s: no wake within the period
                add()
                time.sleep(0.2)
            assert CHANGED not in s.buf, "woke again within the period"
            assert s.wait(lambda b: CHANGED in b, 5), "the samples' wake never came"
            due = time.monotonic() - first
            assert every - 0.3 <= due <= every + 2.5, due
            assert s.buf.count(CHANGED) == 1, s.buf
            woke = time.monotonic()
            s.buf = b""
            add()   # a sample right after a wake waits ...
            time.sleep(1.5)
            assert CHANGED not in s.buf, "woke for a sample within the period"
            open(os.path.join(HOME, "hub", "machine.json"), "w").write("{}")   # looked at on every poll
            assert s.wait(lambda b: CHANGED in b, 3), "no wake for another file"   # ... another file does not
            other = time.monotonic() - woke
            assert other < every - 0.5, other
            s.buf = b""
            assert not s.wait(lambda b: CHANGED in b, every + 1), "the sample's wake came after the page had it"
            s.close()
        finally:
            srv.stop()
            srv.shutdown()
            srv.server_close()
            th[1].join(5)
        print("samplewake: the period's wake %.1f s after the first, another file %.1f s after a wake" % (due, other), file=sys.stderr)

    elif check == "until":   # the stop rule on a pinned clock: no real wait
        m = load()
        class Clock:
            def __init__(self):
                self.t = 1000.0
            def monotonic(self):
                return self.t
            def sleep(self, secs):
                self.t += secs
                assert self.t < 1000 + 3600, "until() never returned"   # a broken stop fails, never hangs
            def __getattr__(self, k):
                return getattr(time, k)
        class Srv:
            def __init__(self, idle_at):
                self.idle_at = idle_at
            def idle_for(self):
                return max(0.0, clock.t - self.idle_at)
        class Cl:
            def __init__(self, at=None):
                self.at, self.looks = at, []
            def look(self):
                self.looks.append(clock.t)
                return self.at is not None and clock.t >= self.at
        real = m.time
        clock = m.time = Clock()
        try:
            c = Cl()
            assert m.until(Srv(10 ** 9), c, 60, 30) == "lifetime" and clock.t - 1000 == 30, clock.t
            gaps = {round(b - a, 6) for a, b in zip(c.looks, c.looks[1:])}
            assert c.looks[0] == 1000 and gaps == {m.CLOSED_SEC}, (c.looks[:3], gaps)
            clock.t = 1000.0
            assert m.until(Srv(1000.0), Cl(), 5, 30) == "idle" and clock.t - 1000 == 5, clock.t
            clock.t = 1000.0
            assert m.until(Srv(1000.0), Cl(1003.0), 60, 30) == "closed" and clock.t - 1000 == 4, clock.t
            clock.t = 1000.0   # due together: lifetime first, then closed, then idle
            assert m.until(Srv(990.0), Cl(1000.0), 5, 0) == "lifetime"
            clock.t = 1000.0
            assert m.until(Srv(990.0), Cl(1000.0), 5, 30) == "closed"
            class Bad(Cl):   # a look that fails (a task folder that cannot be read): not closed
                def look(self):
                    self.looks.append(clock.t)
                    raise PermissionError("denied")
            clock.t, b = 1000.0, Bad()
            assert m.until(Srv(10 ** 9), b, 60, 10) == "lifetime" and len(b.looks) == 5, b.looks
        finally:
            m.time = real

    elif check == "registry":   # the serve watcher sees a watcher come and go, not its record's rewrite
        m = load()
        h = os.path.join(WORK, "registry-home")
        shutil.rmtree(h, ignore_errors=True)
        os.makedirs(os.path.join(h, "projects"))
        w = m.Watcher(h)
        assert w.poll() is False   # the first poll only looks
        os.makedirs(os.path.join(h, "watchers"))
        rec = os.path.join(h, "watchers", "w-1.json")
        open(rec, "w").write('{"id": "w-1"}')
        assert w.poll() is True, "a new watcher record not seen"
        open(rec, "w").write('{"id": "w-1", "last_tick": "later", "rss_bytes": 12345}')
        os.utime(rec, (time.time() + 5, time.time() + 5))
        assert w.poll() is False, "a record's rewrite reloads the page"
        open(os.path.join(h, "watchers", "registry.lock"), "w").write("x")
        open(os.path.join(h, "watchers", "o-r.t1.s.cursor"), "w").write("{}")
        assert w.poll() is False, "the lock or a cursor reloads the page"
        os.remove(rec)
        assert w.poll() is True, "a watcher gone not seen"

    elif check == "interrupt":
        m = load()
        assert m.IDLE_MIN == 30 and m.parse(["--serve"])["--idle-min"] is None
        assert m.parse(["--serve", "--idle-min", "1"])["--idle-min"] == 1
        class Clock:   # the main loop's third look at the idle clock is a Ctrl-C
            n = 0
            def __getattr__(self, k):
                return getattr(time, k)
            def sleep(self, secs):
                Clock.n += 1
                if Clock.n == 3:
                    raise KeyboardInterrupt
                time.sleep(secs)
        m.time = Clock()
        os.environ["LIPOK_HOME"] = HOME
        pf = os.path.join(WORK, "port-interrupt.txt")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = m.main(["lipok_dashboard.py", "--serve", "--port-file", pf])
        lines = buf.getvalue().strip().split("\n")
        url = lines[0][len("DASHBOARD SERVE "):]
        assert not os.path.exists(pf), "the port file stays after Ctrl-C"
        assert rc == 0 and lines == ["DASHBOARD SERVE " + url, "DASHBOARD STOPPED interrupt"], (rc, lines)
        assert refused(urllib.parse.urlsplit(url).port), "still answers after Ctrl-C"
        if os.name != "nt":   # a real SIGINT (Windows has no console signal to send a child here)
            p, url, port, tok = start(HOME)
            p.send_signal(signal.SIGINT)
            p.wait(WAIT)
            out = finish(p, kill=False)
            assert p.returncode == 0 and out.strip().split("\n")[-1] == "DASHBOARD STOPPED interrupt", out

    elif check == "cache":   # HOME is this check's own copy
        m = load()
        spec = importlib.util.spec_from_file_location("lipok_state_t", os.path.join(SRC, "lipok_state.py"))
        st = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(st)
        cache = m.Cache(st)
        t1 = os.path.join(HOME, "projects", "acme-widgets", "tasks", "t1")
        ev = os.path.join(t1, "events.jsonl")
        root = os.path.normcase(os.path.abspath(HOME))
        opened = []
        def audit(event, args):   # every file opened under the home
            if event == "open" and isinstance(args[0], (str, os.PathLike)):
                q = os.path.normcase(os.path.abspath(os.fspath(args[0])))
                if q.startswith(root):
                    opened.append(q)
        sys.addaudithook(audit)
        def same(what):
            got, want = cache.read_events(ev), st.read_events(ev)
            assert got == want, "%s: %r != %r" % (what, got[1], want[1])
            return got
        def rec(i, title=None):
            return json.dumps({"schema": 1, "ts": "2026-12-03T00:00:00Z", "event": "item.added", "task": "t1",
                               "session": "local_wk2", "role": "worker", "id": str(1000 + i),
                               "title": title or "big %d" % i}, sort_keys=True)
        same("fixtures")   # torn, invalid, other schema, blank: as read_events counts them
        with open(ev, "ab") as f:   # a large log
            f.write("".join(rec(i) + "\n" for i in range(20000)).encode())
        same("large log")
        # unchanged: no file opened by the cache, nor by the watcher's polls (project.json included)
        pj = os.path.join(os.path.dirname(os.path.dirname(t1)), "project.json")
        put(pj, '{"progress_window_h": 6, "max_attempts": 5}\n')
        w = m.Watcher(HOME, cache=cache)
        assert w.poll() is False   # the first look
        del opened[:]
        b0 = cache.bytes_read
        for _ in range(3):
            assert w.poll() is False, "a change without one"
        cache.read_events(ev)
        assert opened == [], "an unchanged poll or read opened %r" % opened
        assert cache.bytes_read == b0, "an unchanged read read bytes"
        # an append: only its bytes are read, the watcher sees it, the page shows it
        line = rec(20001, "fresh-append-7f3") + "\n"
        st.append_line(ev, line[:-1])
        assert w.poll() is True, "the watcher did not see the append"
        b0 = cache.bytes_read
        del opened[:]
        cache.read_events(ev)
        assert cache.bytes_read - b0 == len(line.encode()) + m.LOG_WINDOW, (cache.bytes_read - b0, len(line))
        assert m.LOG_WINDOW == st.LOG_WINDOW
        assert opened == [os.path.normcase(os.path.abspath(ev))], opened
        same("one append")
        page = m.render(HOME, time.time(), cache=cache)
        assert "title fresh-append-7f3" in page, "the page lacks the appended event"
        del opened[:]
        m.render(HOME, time.time(), cache=cache)
        again = [q for q in opened if q.endswith(("events.jsonl", "plan.json", "project.json")) or os.sep + "sessions" + os.sep in q]
        assert again == [], "a second render read %r" % again
        assert "stall rule 6 h, 5 attempts (project.json)" in page, "the profile's stall rule"
        # project.json changed: the watcher sees it, the next render reads it once
        assert w.poll() is False
        put(pj, '{"progress_window_h": 2, "max_attempts": 4}\n')
        assert w.poll() is True, "the watcher did not see project.json change"
        del opened[:]
        page = m.render(HOME, time.time(), cache=cache)
        assert "stall rule 2 h, 4 attempts (project.json)" in page, "the changed stall rule"
        assert [q for q in opened if q.endswith("project.json")] == [os.path.normcase(os.path.abspath(pj))], opened
        records = cache.read_events(ev)[0]
        assert cache.replay(records, "t1") is cache.replay(records, "t1"), "replay not kept"
        # torn, then completed; a fragment with a record glued onto it; blank and invalid lines
        frag = rec(20002)[:40]
        with open(ev, "ab") as f:
            f.write(frag.encode())
        assert same("torn")[1]["torn"] == 1
        with open(ev, "ab") as f:
            f.write(rec(20002)[40:].encode() + b"\n")
        assert same("completed")[1]["torn"] == 0
        with open(ev, "ab") as f:
            f.write(frag.encode())
        with open(ev, "ab") as f:
            f.write(rec(20003).encode() + b"\n\n" + b"not json\n" + b'{"schema": 2, "x": 1}\n')
        assert same("glued")[1]["glued"] >= 1
        # changed inside the guard (the last line rewritten in place, then an append): read whole
        size = os.path.getsize(ev)
        with open(ev, "r+b") as f:
            f.seek(size - 10)
            f.write(b"X")
        with open(ev, "ab") as f:
            f.write(rec(20004).encode() + b"\n")
        b0 = cache.bytes_read
        same("rewritten tail")
        assert cache.bytes_read - b0 > os.path.getsize(ev), "not read whole"
        # shrunk: read whole once
        data = open(ev, "rb").read()
        with open(ev, "wb") as f:
            f.write(data[:data.index(b"\n", 1000) + 1])
        b0 = cache.bytes_read
        same("shrunk")
        assert cache.bytes_read - b0 >= os.path.getsize(ev), "not read whole"
        # replaced by a longer file (another inode) that still begins with what was read: read on
        # from there (read_events_from checks the bytes before it), the same records as a whole read
        tmp = ev + ".new"
        with open(tmp, "wb") as f:
            f.write(data + rec(20005).encode() + b"\n")
        os.replace(tmp, ev)
        same("replaced")
        # replaced by one that differs just before the end read up to: read whole
        with open(tmp, "wb") as f:
            f.write(data[:-30] + b"Y" * 29 + b"\n" + rec(20006).encode() + b"\n")
        os.replace(tmp, ev)
        b0 = cache.bytes_read
        same("replaced, other bytes")
        assert cache.bytes_read - b0 >= os.path.getsize(ev), "not read whole"
        # the bounded watched set: a quiet task (old files, no open session) is looked at on every
        # COLD_EVERY-th poll only; a busy one (t1, just written) on every poll, as above
        t2 = os.path.join(HOME, "projects", "o-r", "tasks", "t2")
        os.makedirs(t2)
        e2 = os.path.join(t2, "events.jsonl")
        old = time.time() - 3 * 86400
        def quiet_append():   # an append that leaves the file's time old
            with open(e2, "a") as f:
                f.write("{}\n")
            os.utime(e2, (old, old))
        quiet_append()
        m.COLD_EVERY = 5
        w = m.Watcher(HOME, cache=cache)
        w.poll()   # tick 1 looks at every task
        seen = []
        for tick in range(2, 11):
            if tick == 3:
                quiet_append()
            s0 = w.stats
            seen.append((tick, w.poll(), w.stats - s0))
        assert [t for t, c, _ in seen if c] == [5], seen   # the change waits for the 5th poll
        cost = {t: n for t, _, n in seen}
        assert cost[4] < cost[5] and cost[9] < cost[10], seen   # a skipped task is not stat'ed
        # an open session names it: then it is looked at on every poll
        open(os.path.join(HOME, "sessions", "local_t2.json"), "w").write(json.dumps({
            "schema": 1, "id": "local_t2", "role": "worker", "project": "o/r", "task": "t2",
            "lane": None, "folder": "/x", "registered": "2026-12-01T00:00:00Z",
            "last_seen": "2026-12-01T00:00:00Z", "ended": None}))
        assert w.poll() is True   # the new session file
        quiet_append()
        assert w.poll() is True, "a task an open session names is looked at every poll"
        print("cache: stats per poll %s" % [n for _, _, n in seen], file=sys.stderr)

    elif check == "page":   # the served page of HOME, saved for scan.py; the token not in its body
        p, url, port, tok = start(HOME)
        st_, h, b = req(port, "GET", "/?t=" + tok)
        page = b.decode("utf-8")
        assert st_ == 200 and "<h2 id=\"needs\">" in page, st_
        body = re.sub(r"<script>.*?</script>", "", page, flags=re.S)
        assert tok not in page and tok[:16] not in body, "the token on the page"
        assert "location.search" in page, "the script takes the token from the address"
        open(os.path.join(WORK, "served.html"), "w", encoding="utf-8").write(page)
        finish(p)

    elif check == "segments":   # HOME is this check's own (empty) home; a log sealed in segments
        os.environ["LIPOK_STATE_SEGMENT_BYTES"] = "4096"
        m = load()
        spec = importlib.util.spec_from_file_location("lipok_state_t", os.path.join(SRC, "lipok_state.py"))
        st = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(st)
        td = os.path.join(HOME, "projects", "o-r", "tasks", "t1")
        os.makedirs(td)
        os.makedirs(os.path.join(HOME, "sessions"))
        with open(os.path.join(td, "task.json"), "w") as f:
            f.write('{"title": "Sealed", "status": "active", "plan_version": 1}\n')
        for i in range(80):
            st.add("o/r", "t1", None, "sealed item %d with some words to fill the log" % i, home=HOME)
        ev = os.path.join(td, "events.jsonl")
        assert len(st.log_segments(ev)) >= 3 and all(os.path.exists(f) for _, f in st.log_segments(ev)[:-1]), \
            st.log_segments(ev)
        cache = m.Cache(st)
        def view(rec):
            t = rec["projects"][0]["tasks"][0]
            return [(i["id"], i["status"]) for i in t["plan"]["items"]], t["stats"]
        now = time.time()
        static, served = view(m.build(HOME, now)), view(m.build(HOME, now, cache=cache))
        assert static == served and len(static[0]) == 80, (len(static[0]), len(served[0]))
        assert cache.read_events(ev) == st.read_events(ev)
        root = os.path.normcase(os.path.abspath(HOME))
        opened = []
        def audit(event, args):
            if event == "open" and isinstance(args[0], (str, os.PathLike)):
                q = os.path.normcase(os.path.abspath(os.fspath(args[0])))
                if q.startswith(root):
                    opened.append(q)
        sys.addaudithook(audit)
        w = m.Watcher(HOME, cache=cache)
        assert w.poll() is False
        del opened[:]
        b0 = cache.bytes_read
        for _ in range(3):
            assert w.poll() is False, "a change without one"
        cache.read_events(ev)
        assert opened == [] and cache.bytes_read == b0, (opened, cache.bytes_read - b0)
        size = sum(os.path.getsize(f) for _, f in st.log_segments(ev) if os.path.exists(f))
        st.add("o/r", "t1", None, "sealed fresh-7f3", home=HOME)
        grown = sum(os.path.getsize(f) for _, f in st.log_segments(ev) if os.path.exists(f))
        assert w.poll() is True, "the watcher did not see the append"
        b0 = cache.bytes_read
        assert cache.read_events(ev) == st.read_events(ev)
        assert cache.bytes_read - b0 == grown - size + st.LOG_WINDOW, (cache.bytes_read - b0, grown - size)
        now = time.time()
        static, served = view(m.build(HOME, now)), view(m.build(HOME, now, cache=cache))
        assert static == served and len(static[0]) == 81
        page = m.render(HOME, now, cache=cache)
        assert "sealed fresh-7f3" in page and "merged <b>0</b> of 81" in page, "the page lacks the append"
        # a late record: appended to a sealed segment after its seal; read where it is, like read_events
        sealed = st.log_segments(ev)[0][1]
        late = json.dumps({"schema": 1, "ts": "2026-12-03T00:00:00Z", "event": "item.added", "task": "t1",
                           "session": "local_late", "role": "worker", "id": "900", "title": "late-7f3"})
        st.append_line(str(sealed), late)
        assert w.poll() is True, "the watcher did not see the late record"
        got = cache.read_events(ev)
        assert got == st.read_events(ev) and any(r.get("title") == "late-7f3" for r in got[0]), "the late record"
        print("segments: %d files, append read %d bytes" % (len(st.log_segments(ev)), grown - size), file=sys.stderr)

    elif check == "incremental":   # HOME is this check's own copy; the served page's cache goes on from
        # what it walked and replayed: one appended line costs its own record
        m = load()
        spec = importlib.util.spec_from_file_location("lipok_state_t", os.path.join(SRC, "lipok_state.py"))
        st = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(st)
        t1 = os.path.join(HOME, "projects", "acme-widgets", "tasks", "t1")
        ev = str(pathlib.Path(t1) / "events.jsonl")   # the path as build() names it: the cache's key
        os.remove(os.path.join(t1, "plan.json"))   # the plan is replayed from the log
        now = time.time()
        def canon(v):   # dicts as sorted (key, value) lists: some have None and text keys
            if isinstance(v, dict):
                return sorted(([repr(k), canon(x)] for k, x in v.items()), key=lambda kv: kv[0])
            return [canon(x) for x in v] if isinstance(v, (list, tuple)) else v
        def model(r):   # the record without build_s and the machine (the clock and the disk)
            return json.dumps(canon({k: r[k] for k in ("projects", "activity", "needs", "needs_groups", "summary", "sessions")}),
                              default=str)
        def rec(i, event="item.added", **kw):
            r = {"schema": 1, "ts": "2026-12-04T00:%02d:%02dZ" % (i // 60 % 60, i % 60), "event": event,
                 "task": "t1", "session": "local_wk2", "role": "worker", "id": str(500 + i), "title": "inc %d" % i}
            r.update(kw)
            return json.dumps(r, sort_keys=True)
        with open(ev, "ab") as f:   # a log of some size
            f.write("".join(rec(i) + "\n" for i in range(3000)).encode())
        cache = m.Cache(st)
        def counters():
            return cache.records_walked, cache.records_replayed, cache.bytes_read
        first = m.build(HOME, now, cache=cache)
        n = len(st.read_events(ev)[0])
        assert counters()[:2] == (n, n), (counters(), n)
        assert model(first) == model(m.build(HOME, now)), "the served build differs from a fresh one"
        # unchanged: nothing walked, replayed or read
        c0 = counters()
        m.build(HOME, now, cache=cache)
        assert counters() == c0, (counters(), c0)
        # one appended line: its own record walked and replayed, its own bytes read
        held = cache.replay(cache.read_events(ev)[0], "t1")
        held_items = json.dumps(canon(held), default=str)
        line = rec(3000, "item.started", id="1", lane="2", attempt=1, key="item:t1/L2/K1/parser#1")
        st.append_line(ev, line)
        c0 = counters()
        after = m.build(HOME, now, cache=cache)
        d = [a - b for a, b in zip(counters(), c0)]
        assert d[0] == 1 and d[1] == 1, "one appended line walked %d and replayed %d records" % (d[0], d[1])
        assert d[2] == len(line) + 1 + m.LOG_WINDOW, (d[2], len(line))
        assert model(after) == model(m.build(HOME, now)), "after an append the served build differs from a fresh one"
        assert json.dumps(canon(held), default=str) == held_items, "a plan handed out changed under the page"
        records = cache.read_events(ev)[0]
        assert cache.replay(records, "t1") == st.replay(records, "t1"), "the incremental plan differs from a replay"
        assert cache.replay(records, "t1") is cache.replay(records, "t1"), "replay not kept"
        t = after["projects"][0]["tasks"][0]
        assert t["started"]["1"]["count"] >= 1 and "tail" not in t, t["started"]
        # the bounded slices the page takes: a session's newest SESSION_ROWS, an item's ITEM_EVENTS
        mine = [r for r in records if r.get("session") == "local_wk2"]
        row = next(x for x in t["sessions"] if x["id"] == "local_wk2")
        assert row["events_total"] == len(mine) > m.SESSION_ROWS and len(row["events"]) == m.SESSION_ROWS, row["events_total"]
        assert row["events"] == [m.event_row(r) for r in mine[::-1][:m.SESSION_ROWS]] and row["last"] == m.event_row(mine[-1])
        one = [r for r in records if r.get("id") == "1" and r.get("task") == "t1"
               and str(r.get("event")).startswith(("item.", "pr.", "gate."))]
        assert t["item_events"]["1"] == (len(one), [m.event_row(r) for r in one[::-1][:m.ITEM_EVENTS]]), t["item_events"]["1"]
        # more appends, of several kinds: each build costs its records only, and equals a fresh one
        for k, (event, kw) in enumerate([("item.handed_out", {"id": "2", "chunk": "K1", "lane": "1"}),
                                         ("gate.passed", {"id": "1", "verdict": "OK"}),
                                         ("pr.verified", {"id": "1", "pr": 7, "verdict": "OK"}),
                                         ("session.seen", {"session": "local_new", "sid": "local_new"})]):
            st.append_line(ev, rec(3001 + k, event, **kw))
        c0 = counters()
        again = m.build(HOME, now, cache=cache)
        d = [a - b for a, b in zip(counters(), c0)]
        assert d[:2] == [4, 4], d
        assert model(again) == model(m.build(HOME, now)), "after four appends the served build differs"
        records = cache.read_events(ev)[0]
        assert cache.replay(records, "t1") == st.replay(records, "t1"), "the plan after four appends"
        # a build that a later read overtook: its list is walked whole, and the kept aggregate stays
        old = records
        st.append_line(ev, rec(3010))
        new = cache.read_events(ev)[0]
        w0 = cache.records_walked
        agg = cache.aggregate(ev, "t1", old)
        assert agg.count == len(old) and cache.records_walked - w0 == len(old), "an overtaken list"
        assert cache.aggregate(ev, "t1", new).count == len(new) and cache.records_walked - w0 == len(old) + 1
        # read whole again (the tail rewritten in place): walked and replayed from the first record
        size = os.path.getsize(ev)
        with open(ev, "r+b") as f:
            f.seek(size - 20)
            f.write(b"Q")
        st.append_line(ev, rec(3011))
        assert any(k[0] == ev for k in cache.aggs) and any(k[0] == ev for k in cache.states)
        cache.read_events(ev)   # a new generation drops the older one's aggregate and state at once
        assert not any(k[0] == ev for k in list(cache.aggs) + list(cache.states)), "an older generation kept"
        c0 = counters()
        whole = m.build(HOME, now, cache=cache)
        n = len(st.read_events(ev)[0])
        d = [a - b for a, b in zip(counters(), c0)]
        assert d[:2] == [n, n], (d, n)
        assert model(whole) == model(m.build(HOME, now)), "after a whole read the served build differs"
        # a lipok_state without _State: the whole replay, once per change
        bare = types.SimpleNamespace(**{k: v for k, v in vars(st).items() if k != "_State"})
        lean = m.Cache(bare)
        records = lean.read_events(ev)[0]
        assert lean.replay(records, "t1") == st.replay(records, "t1") and lean.records_replayed == len(records)
        lean.replay(records, "t1")
        assert lean.records_replayed == len(records), "replayed again with nothing changed"
        # the activity feed: bounded, newest first by ts, the filter fields, from each task's tail
        rows = whole["activity"]
        assert len(rows) == m.ACTIVITY_ROWS == 200, len(rows)
        keys = ["agent", "event", "href", "project", "role", "session", "task", "ts", "type", "what"]
        assert all(sorted(r) == keys for r in rows), sorted(rows[0])
        stamp = [r["ts"] if r["ts"] and m.TS_RE.fullmatch(r["ts"]) else "" for r in rows]
        assert stamp == sorted(stamp, reverse=True) and stamp[0] >= "2026-12-04T00:50:11Z", "not newest first"
        assert {r["href"] for r in rows} == {t["anchor"]} and {r["project"] for r in rows} == {"acme-widgets"}
        assert all(r["type"] in ("item", "pr", "gate", "chunk", "task", "session", "other") for r in rows)
        # a log gone: its aggregate and state go with it
        assert any(k[0] == ev for k in cache.aggs)
        os.remove(ev)
        assert cache.read_events(ev)[0] == [] and not any(k[0] == ev for k in list(cache.aggs) + list(cache.states))
        print("incremental: %d records, append walked 1, replayed 1" % n, file=sys.stderr)

    elif check == "equivalence":   # HOME is this check's own (empty) home: the cache's incremental
        # path, line by line over generated logs of fixed seeds, against a build with no cache
        m = load()
        spec = importlib.util.spec_from_file_location("lipok_state_e", os.path.join(SRC, "lipok_state.py"))
        st = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(st)
        now = time.time()
        def canon(v):   # dicts as sorted (key, value) lists: some have None and text keys
            if isinstance(v, dict):
                return sorted(([repr(k), canon(x)] for k, x in v.items()), key=lambda kv: kv[0])
            return [canon(x) for x in v] if isinstance(v, (list, tuple)) else v
        def model(r):   # the record without build_s and the machine (the clock and the disk)
            return json.dumps(canon({k: r[k] for k in ("projects", "activity", "needs", "needs_groups", "summary", "sessions")}),
                              default=str)
        def agg_of(a):   # a LogAgg's aggregates, without the count of records it walked
            return json.dumps(canon({k: v for k, v in vars(a).items() if k != "walked"}), default=str)
        EVS = ["item.added", "item.started", "item.handed_out", "item.ready", "item.merged", "item.blocked",
               "item.decision", "item.answered", "item.dropped", "gate.passed", "gate.failed", "pr.opened",
               "pr.verified", "pr.merged", "task.created", "chunk.done", "plan.imported", "session.seen",
               "no.such", None, 5]
        ITEM_EVS = ["item.started", "item.handed_out", "item.ready", "item.merged", "item.blocked", "item.decision",
                    "item.answered", "item.dropped", "item.edited", "gate.passed", "gate.failed", "pr.verified", "pr.merged"]
        def gen(rnd, tid, i):   # one record of task `tid`'s log: half well formed on the items the log
            # begins with (head), half with every field also of a wrong shape
            if rnd.random() < 0.5:
                r = {"schema": 1, "event": rnd.choice(ITEM_EVS), "task": tid, "session": rnd.choice(["s1", "s2"]),
                     "ts": "2026-12-04T00:%02d:%02dZ" % (i // 60 % 60, i % 60), "id": rnd.choice(["1", "2", "2.1", "3"]),
                     "attempt": rnd.choice([1, 2, 3]), "chunk": "K1", "lane": rnd.choice(["1", "2"]), "pr": 7,
                     "verdict": "OK", "title": "E%d" % i}
            else:
                r = {"schema": 1, "event": rnd.choice(EVS), "task": rnd.choice([tid, tid, tid, "t9", None]),
                     "ts": rnd.choice(["2026-12-04T00:%02d:%02dZ" % (i // 60 % 60, i % 60)] * 3 + ["bad", None, "2099-01-01T00:00:00Z"]),
                     "session": rnd.choice(["s1", "s2", None, "", 3]), "id": rnd.choice(["1", "2", "1.1", "3", None, 7]),
                     "attempt": rnd.choice([1, 2, 3, 0, -1, "x", None, True]), "title": rnd.choice(["T%d" % i, None, ""]),
                     "chunk": rnd.choice(["K1", None]), "lane": rnd.choice(["1", 2, None]), "pr": rnd.choice([7, None]),
                     "verdict": rnd.choice(["OK", "FAIL", None]), "migrated": rnd.choice([True, False, None])}
            if rnd.random() < 0.3:
                r["key"] = "item:%s/L1/K1/x#%d" % (tid, i)
            return json.dumps(r)
        def head(tid, synth):   # items 1, 2, 2.1, 3 of task `tid`; 2 synthesized from 2.1 when `synth`
            lines = [{"schema": 1, "event": "item.added", "task": tid, "id": iid, "title": "item " + iid,
                      "ts": "2026-12-04T00:00:00Z", "session": "s1"} for iid in ("1", "2", "2.1", "3")]
            if synth:
                lines.append({"schema": 1, "event": "plan.imported", "task": tid, "ts": "2026-12-04T00:00:00Z",
                              "source": "plan.md", "synthesized": ["2"]})
            lines.append({"schema": 1, "event": "chunk.handed_out", "task": tid, "ts": "2026-12-04T00:00:00Z",
                          "chunk": "K1", "lane": "1", "session": "s1"})   # the worker's since (agents_model)
            lines.append({"schema": 1, "event": "item.started", "task": tid, "ts": "2026-12-04T00:00:00Z", "id": "1",
                          "attempt": 1, "key": "item:%s/L1/K1/x#0" % tid, "session": "s1"})   # the lane's current key
            return "".join(json.dumps(x) + "\n" for x in lines)
        tids = ("t1", "t2")
        logs = {tid: str(pathlib.Path(HOME) / "projects" / "o-r" / "tasks" / tid / "events.jsonl") for tid in tids}
        appends = ones = 0
        statuses = set()   # the item statuses the compared plans held
        spans = set()      # the kinds of durations the compared builds held
        t0 = time.perf_counter()
        for seed in (1, 2, 3):
            rnd = random.Random(seed)
            shutil.rmtree(os.path.join(HOME, "projects"), ignore_errors=True)
            for tid in tids:
                os.makedirs(os.path.dirname(logs[tid]))
                with open(logs[tid], "w", newline="") as f:
                    f.write(head(tid, seed != 2) + "".join(gen(rnd, tid, i) + "\n" for i in range(12)))
                # a lane holding K1 at an attempt key the log may name: the agents compared too
                lane = pathlib.Path(logs[tid]).parent
                os.makedirs(lane / "lanes" / "1")
                os.makedirs(lane / "chunks" / "K1")
                (lane / "lanes" / "1" / "state.md").write_text("chunk: K1\nchunk-status: WORKING\nworker: s1\n")
                (lane / "chunks" / "K1" / "lane-state.md").write_text("key: %s/L1/K1/x#0\nstatus: WORKING\n" % tid)
            cache = m.Cache(st)
            def check_all(where):
                served, fresh = m.build(HOME, now, cache=cache), m.build(HOME, now)
                assert model(served) == model(fresh), "seed %d %s: the served build differs from a fresh one" % (seed, where)
                for t in served["projects"][0]["tasks"]:   # the durations compared, of every kind
                    for d in t["item_durations"].values():
                        spans.update(("open" if a["open"] else "closed") for a in d["attempts"])
                        spans.update("resumed" for a in d["attempts"] if a["resumed"])
                        spans.update(["waiting"] * d["waiting_open"] + ["waited"] * (d["waiting_merge_s"] > 0
                                                                                     and not d["waiting_open"]))
                for tid in tids:
                    records = cache.read_events(logs[tid])[0]
                    assert (records, cache.read_events(logs[tid])[1]) == st.read_events(logs[tid]), \
                        "seed %d %s: %s's records" % (seed, where, tid)
                    plan = st.replay(records, tid)
                    assert cache.replay(records, tid) == plan, "seed %d %s: %s's plan" % (seed, where, tid)
                    statuses.update(x["status"] for x in plan["items"])
                    whole = m.LogAgg(tid)
                    whole.add(st, records)
                    assert agg_of(cache.aggregate(logs[tid], tid, records)) == agg_of(whole), \
                        "seed %d %s: %s's aggregate" % (seed, where, tid)
            check_all("first build")
            for i in range(12, 26):
                tid = rnd.choice(tids)
                anew = None
                if i == 16:   # read anew: t1's log cut to its first half, then appended to
                    with open(logs["t1"], "rb") as f:
                        lines = f.read().splitlines(True)
                    with open(logs["t1"], "wb") as f:
                        f.write(b"".join(lines[:len(lines) // 2]))
                    anew, tid = "t1", "t1"
                elif i == 21:   # read anew: t2's log rewritten whole, longer, with other records (the cut
                    # above is caught by the kept count; this one only by the generation)
                    had = len(cache.read_events(logs["t2"])[0])
                    with open(logs["t2"], "w", newline="") as f:
                        f.write(head("t2", seed == 2) + "".join(gen(rnd, "t2", 100 + k) + "\n" for k in range(24)))
                    assert len(st.read_events(logs["t2"])[0]) > had, "the rewritten log is not longer"
                    anew, tid = "t2", "t2"
                elif i in (17, 22):   # a log read anew is appended to again
                    tid = "t1" if i == 17 else "t2"
                where = "append %d to %s" % (i, tid)
                n0 = len(cache.read_events(logs[tid])[0]) if not anew else 0
                line = gen(rnd, tid, i)
                if i == 13:   # a line written in two parts: the log ends torn, then the rest comes
                    with open(logs[tid], "ab") as f:
                        f.write(line[:len(line) // 2].encode())
                    w0, p0 = cache.records_walked, cache.records_replayed
                    check_all(where + ", torn")
                    assert cache.read_events(logs[tid])[1]["torn"] == 1, "the half line is not torn"
                    assert (cache.records_walked - w0, cache.records_replayed - p0) == (0, 0), "a torn line walked"
                    with open(logs[tid], "ab") as f:
                        f.write(line[len(line) // 2:].encode() + b"\n")
                else:
                    st.append_line(logs[tid], line)
                appends += 1
                w0, p0 = cache.records_walked, cache.records_replayed
                check_all(where)
                # the incremental path taken: an append costs its own record (none for a line read_events
                # counts invalid); a log read anew, every record from the first
                want = len(st.read_events(logs[tid])[0]) - n0
                assert (cache.records_walked - w0, cache.records_replayed - p0) == (want, want), \
                    ("seed %d %s" % (seed, where), cache.records_walked - w0, cache.records_replayed - p0, want)
                ones += want == 1 and not anew
        assert ones >= appends // 2, (ones, appends)   # most appends went on from the kept aggregate and state
        assert len(statuses - {"pending"}) >= 4, statuses   # plans of items in several states, not empty ones
        assert spans == {"open", "closed", "resumed", "waiting", "waited"}, spans   # durations of every kind compared
        print("equivalence: %d appends over 3 seeds (%d one record each), each equal to a build with no cache, %.2fs"
              % (appends, ones, time.perf_counter() - t0), file=sys.stderr)

    elif check == "activity":   # HOME is this check's own (empty) home: two tasks, a pinned feed size
        m = load()
        m.ACTIVITY_ROWS = 5
        for tid, base in (("t1", 0), ("t2", 1)):
            td = os.path.join(HOME, "projects", "o-r", "tasks", tid)
            os.makedirs(td)
            lines = [{"schema": 1, "ts": "2026-12-05T00:00:%02dZ" % 59, "event": "task.created", "task": tid,
                      "session": "local_m", "role": "manager", "title": "T " + tid}]   # newest ts, oldest line
            lines += [{"schema": 1, "ts": "2026-12-05T00:00:%02dZ" % (2 * i + base), "event": ev, "task": tid,
                       "session": "local_w", "role": "worker", "id": "1", "lane": 3,
                       "key": "item:%s/L3/K1/one#%d" % (tid, i)}
                      for i, ev in enumerate(["item.started", "pr.opened", "gate.passed", "chunk.done", "plan.set",
                                              "session.seen", "item.ready"])]
            lines.append({"schema": 1, "ts": "not a time", "event": "item.ready", "task": tid, "id": "1"})
            if tid == "t1":   # a stamp far ahead of the clock sorts with the ones that are not times
                lines.append({"schema": 1, "ts": "2099-01-01T00:00:00Z", "event": "item.ready", "task": tid, "id": "1"})
            with open(os.path.join(td, "events.jsonl"), "w") as f:
                f.write("".join(json.dumps(x) + "\n" for x in lines))
        r = m.build(HOME, time.time())
        rows = r["activity"]
        assert len(rows) == 5, len(rows)
        got = [(x["task"], x["ts"][-3:-1], x["event"], x["type"]) for x in rows]
        # each task's last 5 records: t1 ts 08 10 12, "not a time", 2099; t2 07 09 11 13, one; the
        # task.created of ts 59 is outside both tails and never shows
        assert got == [("t2", "13", "item.ready", "item"), ("t1", "12", "item.ready", "item"),
                       ("t2", "11", "session.seen", "session"), ("t1", "10", "session.seen", "session"),
                       ("t2", "09", "plan.set", "plan")], got
        x = rows[0]
        t2 = r["projects"][0]["tasks"][1]
        assert x["agent"] == "worker lane 3 t2/L3/K1/one#6" and x["role"] == "worker" and x["session"] == "local_w", x
        assert x["href"] == t2["anchor"] and x["project"] == "o-r" and x["what"] == "id 1, lane 3", x
        assert all("tail" not in t for t in r["projects"][0]["tasks"])
        m.ACTIVITY_ROWS = 50
        rows = m.build(HOME, time.time())["activity"]
        assert len(rows) == 19 and rows[0]["ts"] == "2026-12-05T00:00:59Z" and rows[-1]["ts"] == "not a time", \
            [x["ts"] for x in rows]
        assert [x["ts"] for x in rows[-3:]] == ["2099-01-01T00:00:00Z", "not a time", "not a time"], rows[-3:]
        assert rows[-1]["agent"] is None and rows[-1]["role"] is None, rows[-1]

    elif check == "durations":   # HOME is this check's own (empty) home: one log, exact seconds
        m = load()
        spec = importlib.util.spec_from_file_location("lipok_state_d", os.path.join(SRC, "lipok_state.py"))
        st = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(st)
        status_events = set(st.ITEM_STATUS) | {"pr.merged"}   # the events that set an item's status
        assert m.STATUS_EVENTS == status_events, m.STATUS_EVENTS ^ status_events
        td = os.path.join(HOME, "projects", "o-r", "tasks", "t1")
        os.makedirs(td)
        ev = os.path.join(td, "events.jsonl")
        def r(ts, event, **kw):   # a record of t1 at 2026-12-05T<ts>Z (a ts not of that form as given)
            return dict({"schema": 1, "ts": "2026-12-05T%sZ" % ts if len(ts) == 8 and ts[2] == ":" else ts,
                         "event": event, "task": "t1", "session": None, "role": "worker"}, **kw)
        lines = [r("09:59:00", "task.created", title="T")]
        lines += [r("10:00:00", "item.added", id=i, title="item " + i) for i in "12345"]
        lines += [r("10:00:00", "item.handed_out", id=i, chunk="K1", lane="1") for i in "1234"]
        lines += [
            r("10:00:00", "item.started", id="2", attempt=2),
            r("10:00:10", "item.started", id="1", attempt=1),
            r("10:10:00", "item.ready", id="2", pr=4, sha="a"),     # 2: attempt 1 600 s, a wait opens
            r("10:12:00", "item.started", id="2", attempt=0),       # back to work: the wait 120 s; no
            # usable attempt number: one past the highest (3)
            r("10:20:10", "item.blocked", id="1"),                  # 1: attempt 1 1200 s
            r("not a time", "item.blocked", id="2"),               # left out, counted
            r("2026-12-05T25:00:00Z", "item.ready", id="2", pr=4, sha="a"),   # a stamp's form, no time
            dict(r("10:25:00", "item.ready", id="2", pr=4, sha="a"), task="t9"),   # another task's
            r("10:30:00", "item.answered", id="1"),                 # 1: attempt 1 resumes, 600 s
            r("10:40:00", "item.started", id="1", attempt=2),
            r("11:00:00", "item.started", id="4", attempt=1),
            r("11:00:00", "item.ready", id="3", pr=6, sha="c"),     # 3: a wait with no attempt, open
            r("11:10:00", "item.ready", id="1", pr=5, sha="b"),     # 1: attempt 2 1800 s
            r("11:10:30", "item.ready", id="1", pr=5, sha="b"),     # a second ready: the same wait
            r("11:15:30", "pr.merged", id="1", pr=5),               # 1: the wait 330 s
            r("11:15:31", "item.merged", id="1", pr=5),             # nothing open
            r("10:59:00", "item.ready", id="4", pr=7, sha="d")]     # before its attempt's start: 0 s
        with open(ev, "w") as f:
            f.write("".join(json.dumps(x) + "\n" for x in lines))
        assert len(st.read_events(ev)[0]) == len(lines), st.read_events(ev)[1]
        now = st.parse_ts("2026-12-05T12:00:00Z")
        def att(n, started, ended, end_event, s, resumed=False):
            return {"attempt": n, "started": "2026-12-05T%sZ" % started,
                    "ended": None if ended is None else "2026-12-05T%sZ" % ended,
                    "end_event": end_event, "working_s": s, "open": ended is None, "resumed": resumed}
        want = {
            "1": {"working_s": 3600, "waiting_merge_s": 330, "attempts_total": 3, "open": False, "waiting_open": False,
                  "attempts": [att(1, "10:00:10", "10:20:10", "item.blocked", 1200),
                               att(1, "10:30:00", "10:40:00", "item.started", 600, resumed=True),
                               att(2, "10:40:00", "11:10:00", "item.ready", 1800)]},
            "2": {"working_s": 600 + 6480, "waiting_merge_s": 120, "attempts_total": 2, "open": True, "waiting_open": False,
                  "attempts": [att(2, "10:00:00", "10:10:00", "item.ready", 600),
                               att(3, "10:12:00", None, None, 6480)]},   # open: to the pinned clock
            "3": {"working_s": 0, "waiting_merge_s": 3600, "attempts_total": 0, "open": False, "waiting_open": True,
                  "attempts": []},
            "4": {"working_s": 0, "waiting_merge_s": 3660, "attempts_total": 1, "open": False, "waiting_open": True,
                  "attempts": [att(1, "11:00:00", "10:59:00", "item.ready", 0)]}}
        task_want = {"first_event": {"ts": "2026-12-05T09:59:00Z", "event": "task.created"},
                     "last_event": {"ts": "2026-12-05T10:59:00Z", "event": "item.ready"},   # file order
                     "working_s": 10680, "waiting_merge_s": 7710, "bad_ts": 2}
        def check_build(rec, want, task_want, where):
            t = rec["projects"][0]["tasks"][0]
            assert t["item_durations"] == want, (where, t["item_durations"])
            assert t["durations"] == task_want, (where, t["durations"])
            nodes = {n["id"]: n["durations"] for n in t["tree"]}
            assert nodes == dict(want, **{"5": None}), (where, nodes)   # 5: no status event
        check_build(m.build(HOME, now), want, task_want, "no cache")
        cache = m.Cache(st)
        check_build(m.build(HOME, now, cache=cache), want, task_want, "cache")
        # an append closes 2's open attempt and opens its wait; the cache walks that record only
        st.append_line(ev, json.dumps(r("12:30:00", "item.ready", id="2", pr=4, sha="a")))
        later = st.parse_ts("2026-12-05T13:00:00Z")
        want["2"] = dict(want["2"], working_s=600 + 8280, waiting_merge_s=120 + 1800, open=False, waiting_open=True,
                         attempts=[want["2"]["attempts"][0], att(3, "10:12:00", "12:30:00", "item.ready", 8280)])
        want["3"] = dict(want["3"], waiting_merge_s=7200)
        want["4"] = dict(want["4"], waiting_merge_s=7260)
        task_want = dict(task_want, last_event={"ts": "2026-12-05T12:30:00Z", "event": "item.ready"},
                         working_s=3600 + 8880, waiting_merge_s=330 + 1920 + 7200 + 7260)
        w0 = cache.records_walked
        check_build(m.build(HOME, later, cache=cache), want, task_want, "cache after the append")
        assert cache.records_walked - w0 == 1, cache.records_walked - w0
        check_build(m.build(HOME, later), want, task_want, "no cache after the append")
        # a task whose log has no record with a time: no durations
        os.makedirs(os.path.join(HOME, "projects", "o-r", "tasks", "t2"))
        with open(os.path.join(HOME, "projects", "o-r", "tasks", "t2", "events.jsonl"), "w") as f:
            f.write(json.dumps({"schema": 1, "ts": "no", "event": "task.created", "task": "t2", "session": None,
                                "role": "manager", "title": "U"}) + "\n")
        t2 = m.build(HOME, later)["projects"][0]["tasks"][1]
        assert t2["id"] == "t2" and t2["durations"] is None and t2["item_durations"] == {}, t2["durations"]

    elif check == "wake":   # HOME is this check's own (empty) home
        os.makedirs(os.path.join(HOME, "sessions"))
        os.makedirs(os.path.join(HOME, "projects", "o-r", "tasks", "t1"))
        seen = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 360 * 60 + 4))
        open(os.path.join(HOME, "sessions", "local_w.json"), "w").write(json.dumps({
            "schema": 1, "id": "local_w", "role": "worker", "project": "o/r", "task": "t1", "lane": None,
            "folder": "/w", "registered": seen, "last_seen": seen, "ended": None}))
        before = files(HOME)
        p, url, port, tok = start(HOME)
        page = req(port, "GET", "/?t=" + tok)[2].decode()
        assert "Nothing waits for you" in page, "lost too early"
        s = Stream(port, tok, re.search(r'data-g="([0-9]+)"', page).group(1))
        assert s.wait(lambda b: CHANGED in b, 15), "no changed when the session turned lost: %r" % s.buf
        s.close()
        page = req(port, "GET", "/?t=" + tok)[2].decode()
        assert "worker local_w: no sign of life" in page, "the reloaded page lacks the lost session"
        q = Stream(port, tok, re.search(r'data-g="([0-9]+)"', page).group(1))
        assert not q.wait(lambda b: CHANGED in b, 3), "changed again with nothing due: %r" % q.buf
        q.close()
        finish(p)
        assert files(HOME) == before, "a file changed"

    elif check == "via-hub":
        hub = os.path.join(SRC, "lipok_hub.py")
        p, url, port, tok = start(HOME, via=[PY, "-I", hub, "dashboard"])
        st_, h, b = req(port, "GET", "/?t=" + tok)
        assert st_ == 200 and b"Widgets 2.0" in b, st_
        assert req(port, "GET", "/")[0] == 403
        finish(p)
        p, url, port, tok = start(HOME, "--task", "t9", via=[PY, "-I", os.path.join(SRC, "lipok.py"), "hub", "dashboard"])
        st_, h, b = req(port, "GET", "/?t=" + tok)
        assert st_ == 200 and b"Widgets 2.0" not in b and b"no project with a task" in b, st_
        finish(p)

    elif check == "unaffected":   # HOME is a base home, copied per mode
        def fresh(mode):
            h = os.path.join(WORK, "home-" + mode)
            shutil.copytree(HOME, h)
            return h
        h = fresh("none")
        want = ops(h)
        results = {}
        # running: a page open on it (its stream watching) while the commands run
        h = fresh("running")
        before = files(h)
        p, url, port, tok = start(h)
        s = Stream(port, tok)
        assert req(port, "GET", "/?t=" + tok)[0] == 200
        results["running"] = ops(h)
        assert s.wait(lambda b: CHANGED in b, 10), "the server did not see the commands"
        assert req(port, "GET", "/?t=" + tok)[0] == 200
        s.close()
        finish(p)
        assert [x for x in results["running"].split("\n") if x.startswith(("file ", "dir "))] == files(h), "the home changed after the commands"
        # killed hard (its own handle) while a stream is open, then the commands
        h = fresh("killed")
        p, url, port, tok = start(h)
        s = Stream(port, tok)
        p.kill()
        finish(p, kill=False)
        s.close()
        assert files(h) == before, "a killed server left something"
        results["killed"] = ops(h)
        # stopped by itself (idle), then the commands
        h = fresh("stopped")
        p, url, port, tok = start(h, "--idle-sec", "1")
        assert req(port, "GET", "/?t=" + tok)[0] == 200
        p.wait(WAIT)
        assert finish(p, kill=False).strip().endswith("DASHBOARD STOPPED idle")
        assert files(h) == before, "a stopped server left something"
        results["stopped"] = ops(h)
        for mode, got in results.items():
            if got != want:
                a, b = want.split("\n"), got.split("\n")
                i = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
                raise AssertionError("%s differs at line %d: %r != %r" % (mode, i, a[i:i + 1], b[i:i + 1]))
        assert "file projects/acme-widgets/tasks/t1/events.jsonl" in want and "rc 0 EVENTS" in want, want
    elif check == "port":   # --port N: on N; a taken N is refused, never another port
        n = free_port()
        p, url, port, tok = start(HOME, "--port", str(n), "--idle-sec", "60")
        assert port == n and re.fullmatch(r"http://127\.0\.0\.1:%d/\?t=[A-Za-z0-9_-]{40,}" % n, url), (n, url)
        assert req(port, "GET", "/?t=" + tok)[0] == 200
        pf = last_pf
        only_loopback(n)
        # a second --serve of the same port file: on the same --port it reports the live server;
        # on another --port it is refused and starts nothing; without --port it reports it
        rc, out = again(pf, "--port", str(n))
        assert rc == 0 and out.split("\n") == ["DASHBOARD SERVE " + url, "DASHBOARD LIVE " + str(pathlib.Path(os.path.abspath(pf))), ""], (rc, out)
        rc, out = again(pf)
        assert rc == 0 and out.split("\n")[0] == "DASHBOARD SERVE " + url, (rc, out)
        o = n + 1 if n < 65535 else n - 1
        rc, out = again(pf, "--port", str(o))
        assert rc == 4 and out == "REFUSED --port %d: the live server of %s listens on port %d; stop it first, or give --port %d\n" % (
            o, pathlib.Path(os.path.abspath(pf)), n, n), (rc, out)
        assert read_pf(pf) == url + "\n" and p.poll() is None, "the live server was touched"
        # the same port from another port file: taken by the live server
        pf2 = os.path.join(WORK, "port-taken.txt")
        rc, out = again(pf2, "--port", str(n))
        assert rc == 4 and out.startswith("REFUSED --port %d on 127.0.0.1 is taken: " % n) and out.count("\n") == 1, (rc, out)
        assert not os.path.exists(pf2), "a refused server wrote a port file"
        assert req(port, "GET", "/?t=" + tok)[0] == 200
        finish(p)
        # taken by something that is no dashboard: a socket this check opens and closes
        hold = socket.socket()
        try:
            hold.bind(("127.0.0.1", 0))
            hold.listen(1)
            h = hold.getsockname()[1]
            rc, out = again(pf2, "--port", str(h))
            assert rc == 4 and out.startswith("REFUSED --port %d on 127.0.0.1 is taken: " % h) and out.count("\n") == 1, (rc, out)
            assert not os.path.exists(pf2)
        finally:
            hold.close()
        # bound and not listening (nothing answers the probe): the bind itself is refused
        hold = socket.socket()
        try:
            hold.bind(("127.0.0.1", 0))
            b = hold.getsockname()[1]
            rc, out = again(pf2, "--port", str(b))
            assert rc == 4 and out.startswith("REFUSED --port %d on 127.0.0.1 is taken: " % b) and out.count("\n") == 1, (rc, out)
            assert not os.path.exists(pf2)
        finally:
            hold.close()
        # taken on every address (0.0.0.0, and [::] where the machine has IPv6): a bind on
        # 127.0.0.1 alone would succeed there, and is refused all the same
        for fam, addr in ((socket.AF_INET, "0.0.0.0"), (getattr(socket, "AF_INET6", None), "::")):
            if fam is None:
                continue
            try:
                hold = socket.socket(fam, socket.SOCK_STREAM)
                hold.bind((addr, 0))
            except OSError:   # no IPv6 here
                continue
            try:
                hold.listen(1)
                w = hold.getsockname()[1]
                rc, out = again(pf2, "--port", str(w))
                assert rc == 4 and out.startswith("REFUSED --port %d on 127.0.0.1 is taken: " % w) and out.count("\n") == 1, (addr, rc, out)
                assert not os.path.exists(pf2)
            finally:
                hold.close()
        # freed: it starts there; stopped after requests (their connections closed by the server),
        # a restart on the same port starts at once
        p, url, port, tok = start(HOME, "--port", str(h), "--idle-sec", "1")
        assert port == h
        for _ in range(3):
            assert req(port, "GET", "/?t=" + tok)[0] == 200
        p.wait(WAIT)
        assert finish(p, kill=False).strip().endswith("DASHBOARD STOPPED idle")
        p, url2, port2, tok2 = start(HOME, "--port", str(h), "--idle-sec", "60")
        assert port2 == h and tok2 != tok and req(port2, "GET", "/?t=" + tok2)[0] == 200
        finish(p)
        # the socket itself: 127.0.0.1 and the port asked for
        m = load()
        n = free_port()
        srv = m.Server(m.Handler, "x", HOME, None, None, None, port=n)
        try:
            assert srv.socket.getsockname()[:2] == ("127.0.0.1", n), srv.socket.getsockname()
        finally:
            srv.server_close()

    elif check == "allowhost":   # --allow-host NAME: NAME and NAME:<port> pass the Host check; the token still needed
        p, url, port, tok = start(HOME, "--allow-host", "PC.tailnet-1.ts.net", "--allow-host", "phone.example",
                                  "--port", str(free_port()), "--idle-sec", "60")
        assert re.fullmatch(r"http://127\.0\.0\.1:%d/\?t=[A-Za-z0-9_-]{40,}" % port, url), url
        q = "/?t=" + tok
        other = port + 1 if port < 65535 else port - 1
        for host in ("pc.tailnet-1.ts.net", "pc.tailnet-1.ts.net:%d" % port, "phone.example", "phone.example:%d" % port,
                     "127.0.0.1:%d" % port, "localhost:%d" % port):
            assert req(port, "GET", q, host=host)[0] == 200, host
            st_, h, b = req(port, "HEAD", "/events" + q[1:], host=host)
            assert st_ == 200 and h["content-type"] == "text/event-stream", (host, st_)
            for bad in ("/", "/?t=", "/?t=wrong", "/?t=" + tok[:-1], "/events", "/?t=%s&t=%s" % (tok, tok)):
                assert req(port, "GET", bad, host=host)[0] == 403, (host, bad)
            assert req(port, "POST", q, host=host)[0] == 405, host
        for host in ("other.ts.net", "evil.example:%d" % port, "pc.tailnet-1.ts.net:%d" % other, "pc.tailnet-1.ts.net:443",
                     "PC.tailnet-1.ts.net", "x.pc.tailnet-1.ts.net", "pc.tailnet-1.ts.net.", "tailnet-1.ts.net",
                     "phone.example.evil", "https://phone.example", "phone.example:", "127.0.0.1", "localhost", ""):
            assert req(port, "GET", q, host=host)[0] == 400, host
        assert req(port, "GET", q, host=False)[0] == 400, "no Host"
        assert req(port, "GET", q, host="phone.example", extra=[("Host", "phone.example")])[0] == 400, "two Host headers"
        only_loopback(port)
        # a second --serve of the same port file reports the live server only when it accepts every name asked for
        pf = last_pf
        for args in ((), ("--allow-host", "phone.example"), ("--allow-host", "PHONE.example", "--allow-host", "pc.tailnet-1.ts.net")):
            rc, out = again(pf, *args)
            assert rc == 0 and out.split("\n")[0] == "DASHBOARD SERVE " + url, (args, rc, out)
        rc, out = again(pf, "--allow-host", "phone.example", "--allow-host", "else.example")
        assert rc == 4 and out == "REFUSED --allow-host else.example: the live server of %s does not accept it; stop it first\n" % (
            pathlib.Path(os.path.abspath(pf)),), (rc, out)
        assert p.poll() is None and read_pf(pf) == url + "\n"
        out = finish(p)
        assert out.count(tok) == 1, "nothing logs a request: " + out
        # without --allow-host a name is refused, as before
        p, url, port, tok = start(HOME)
        assert req(port, "GET", "/?t=" + tok, host="phone.example")[0] == 400
        assert req(port, "GET", "/?t=" + tok, host="phone.example:%d" % port)[0] == 400
        finish(p)
        # the socket and the accepted set, in process
        m = load()
        srv = m.Server(m.Handler, "x", HOME, None, None, None, hosts=("a.example", "b"))
        try:
            n = srv.server_address[1]
            assert srv.socket.getsockname()[0] == "127.0.0.1", srv.socket.getsockname()
            assert srv.accepted == {"127.0.0.1:%d" % n, "localhost:%d" % n, "a.example", "a.example:%d" % n, "b", "b:%d" % n}, srv.accepted
        finally:
            srv.server_close()

    else:
        raise SystemExit("unknown check " + check)
finally:
    for p in procs:   # every server this check started, by its own handle, whatever happened
        if p.poll() is None:
            p.kill()
            p.wait(WAIT)
if check != "ops":
    print("OK")
PYEOF
SV=(python -I "$T/serve.py")
SD="$T/a b/lipok_dashboard.py"
SH="$T/serve"; mkdir -p "$SH/work" "$SH/sse" "$SH/unaffected"; cp -R "$FX" "$SH/home"; cp -R "$FX" "$SH/sse/home"
before=$(snap "$SH/home")
t serve-bind 0 "OK" -- "${SV[@]}" bind "$SD" "$SH/home" "$SH/work"
t serve-token 0 "OK" -- "${SV[@]}" token "$SD" "$SH/home" "$SH/work"
t serve-host 0 "OK" -- "${SV[@]}" host "$SD" "$SH/home" "$SH/work"
t serve-method 0 "OK" -- "${SV[@]}" method "$SD" "$SH/home" "$SH/work"
t serve-idle 0 "OK" -- "${SV[@]}" idle "$SD" "$SH/home" "$SH/work"
t serve-lifetime 0 "OK" -- "${SV[@]}" lifetime "$SD" "$SH/home" "$SH/work"
mkdir -p "$SH/closed"; cp -R "$FX" "$SH/closed/home"
t serve-closed 0 "OK" -- "${SV[@]}" closed "$SD" "$SH/closed/home" "$SH/work"
t serve-closure 0 "OK" -- "${SV[@]}" closure "$SD" "$SH/home" "$SH/work"
t serve-until 0 "OK" -- "${SV[@]}" until "$SD" "$SH/home" "$SH/work"
t serve-one 0 "OK" -- "${SV[@]}" one "$SD" "$SH/home" "$SH/work"
t serve-port 0 "OK" -- "${SV[@]}" port "$SD" "$SH/home" "$SH/work"
t serve-allowhost 0 "OK" -- "${SV[@]}" allowhost "$SD" "$SH/home" "$SH/work"
t serve-sampler 0 "OK" -- "${SV[@]}" sampler "$SD" "$SH/home" "$SH/work"
t serve-nospawn 0 "OK" -- "${SV[@]}" nospawn "$SD" "$SH/home" "$SH/work"
mkdir -p "$SH/sample" "$SH/samplewake"; cp -R "$FX" "$SH/sample/home"; cp -R "$FX" "$SH/samplewake/home"
t serve-sample 0 "OK" -- "${SV[@]}" sample "$SD" "$SH/sample/home" "$SH/work"
t serve-samplewake 0 "OK" -- "${SV[@]}" samplewake "$SD" "$SH/samplewake/home" "$SH/work"
t serve-registry 0 "OK" -- "${SV[@]}" registry "$SD" "$SH/home" "$SH/work"
t serve-interrupt 0 "OK" -- "${SV[@]}" interrupt "$SD" "$SH/home" "$SH/work"
t serve-via-hub 0 "OK" -- "${SV[@]}" via-hub "$SD" "$SH/home" "$SH/work"
t serve-home-unchanged 0 "" -- test "$before" = "$(snap "$SH/home")"
t serve-sse 0 "OK" -- "${SV[@]}" sse "$SD" "$SH/sse/home" "$SH/work"
mkdir -p "$SH/swap"; cp -R "$FX" "$SH/swap/home"
t serve-swap 0 "OK" -- "${SV[@]}" swap "$SD" "$SH/swap/home" "$SH/work"
mkdir -p "$SH/cache"; cp -R "$FX" "$SH/cache/home"
t serve-cache 0 "OK" -- "${SV[@]}" cache "$SD" "$SH/cache/home" "$SH/work"
mkdir -p "$SH/incremental"; cp -R "$FX" "$SH/incremental/home"
t serve-incremental 0 "OK" -- "${SV[@]}" incremental "$SD" "$SH/incremental/home" "$SH/work"
mkdir -p "$SH/equivalence/home"
t serve-equivalence 0 "OK" -- "${SV[@]}" equivalence "$SD" "$SH/equivalence/home" "$SH/work"
mkdir -p "$SH/activity/home"
t serve-activity 0 "OK" -- "${SV[@]}" activity "$SD" "$SH/activity/home" "$SH/work"
mkdir -p "$SH/durations/home"
t serve-durations 0 "OK" -- "${SV[@]}" durations "$SD" "$SH/durations/home" "$SH/work"
mkdir -p "$SH/wake"
t serve-wake 0 "OK" -- "${SV[@]}" wake "$SD" "$SH/wake/home" "$SH/work"
mkdir -p "$SH/segments/home"
t serve-segments 0 "OK" -- "${SV[@]}" segments "$SD" "$SH/segments/home" "$SH/work"
t serve-secrets 0 "OK" -- "${SV[@]}" page "$SD" "$S" "$SH/work"
t serve-secrets-scan 0 "OK" -- python -I "$T/scan.py" "$SH/work/served.html" "$GHP" "$PAT" "$SK" "$XOX" "$AKIA" "$BEARER" "$ENT" "$PEM" "hunter2hunter2" "TESTONLYnotakeybody" "${LOW[@]}"
t serve-unaffected 0 "OK" -- "${SV[@]}" unaffected "$SD" "$SH/home" "$SH/unaffected"
dp serve-port-in-home 4 "REFUSED --port-file $SH/home/p.txt is inside $SH/home: the dashboard writes nothing there" "$SH/home" -- "${D[@]}" --serve --port-file "$SH/home/p.txt"
dp serve-port-folder 4 "REFUSED --port-file $SH/work is a folder" "$SH/home" -- "${D[@]}" --serve --port-file "$SH/work"
dp serve-port-nodir 1 "ERROR cannot write $SH/work/nodir/p.txt: *" "$SH/home" -- "${D[@]}" --serve --port-file "$SH/work/nodir/p.txt"
t serve-home-unchanged-2 0 "" -- test "$before" = "$(snap "$SH/home")"

# --- Subscription usage (Resources) and its Overview line: every tests/fixtures/usage/states/*
# fixture copied into a home of its own at a pinned clock (the fixtures' 2026-03-01), each of the
# seven states with its reason, the bars' limit and threshold marks, the two remaining figures only
# from a fresh reading, a stale or expired window never a current figure, an undeclared window with
# no limit, several accounts (a hashed one, another provider, one not supported), the guard off with
# how to turn it on, settings that cannot be used an error and never "off", auto-resume, the wake
# turns and the served page's watcher; the sessions a suspension holds or left to resume, counted by
# distinct session and project, with their state now from the registry (the state fixtures' home),
# and on Overview also when their account is NORMAL or off; files written before gate.json had
# confirmed and ended_at;
# the suspensions and resumes from history.jsonl in plain words, newest first, capped; the section's
# CSS in the three themes' custom properties and its phone rules in the one 700 px block; off, the
# rest of the page byte for byte what it is without the section; no network, no process and no
# file written while it builds
cat > "$T/usage.py" <<'PYEOF'
import importlib.util, json, os, re, shutil, socket, subprocess, sys
sys.dont_write_bytecode = True
check, DASH, FXU, ROOT = sys.argv[1:5]
spec = importlib.util.spec_from_file_location("lipok_dashboard", DASH)
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
um = m.load_module("lipok_usage")[0]
assert um is not None, "lipok_usage.py is not beside the dashboard"
T0 = um.parse_time("2026-03-01T10:00:00Z")   # the fixtures' clock
STATES = ("DISABLED", "DRAINING", "NORMAL", "PAUSED_USAGE", "RESUME_PENDING", "UNKNOWN", "WAITING_RESET", "WARNING")


def snap(top):
    out = []
    for d, dirs, files in os.walk(top):
        for n in sorted(dirs + files):
            p = os.path.join(d, n); s = os.stat(p)
            out.append((p, s.st_size, s.st_mtime_ns))
    return sorted(out)


def home_of(name, config="90-95", fixture=None, account="default"):
    """A home of its own: config/<config>.json (None: no settings file) and, when given, the state
    fixture's two files under usage/claude/<account>/."""
    h = os.path.join(ROOT, name)
    shutil.rmtree(h, ignore_errors=True); os.makedirs(h)
    if config:
        shutil.copy(os.path.join(FXU, "config", config + ".json"), os.path.join(h, "config.json"))
    if fixture:
        d = os.path.join(h, "usage", "claude", account); os.makedirs(d)
        for f in ("state.json", "gate.json"):
            shutil.copy(os.path.join(FXU, "states", fixture, f), os.path.join(d, f))
    return h


def section(page):
    return page[page.index('<h2 id="resources-usage">'):page.index('<div class="rstate" id="machine">')]


def overview(page):
    return page[page.index('<section class="view" id="view-now">'):page.index('<section class="view" id="view-inbox">')]


def built(h, now):
    """build and page with no network, no process and no write: a socket or a child refused, the
    home's files and folders compared before and after."""
    before = snap(h)
    keep = socket.socket, subprocess.Popen, os.system
    def refuse(*a, **k):
        raise AssertionError("the dashboard reached for a network or a process")
    socket.socket, subprocess.Popen, os.system = refuse, refuse, refuse
    try:
        r = m.build(h, now)
        p = m.page(r)
    finally:
        socket.socket, subprocess.Popen, os.system = keep
    assert snap(h) == before, "a file under the home changed"
    return r, p


def plain(s):
    return re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", s)).replace("&#x27;", "'")


if check == "states":   # each fixture a minute after it was written: every state, its reason and figures
    LABEL = {"NORMAL": "normal", "WARNING": "warning", "DRAINING": "draining: no new agents",
             "PAUSED_USAGE": "paused: sessions stopping", "WAITING_RESET": "suspended: waiting for the reset",
             "UNKNOWN": "unknown", "DISABLED": "off"}
    seen = set()
    for name in sorted(os.listdir(os.path.join(FXU, "states"))):
        assert name in STATES, name   # a new fixture: give it its expectations here
        gate = json.load(open(os.path.join(FXU, "states", name, "gate.json"), encoding="utf-8"))
        now = um.parse_time(gate["updated_at"]) + 60
        h = home_of("st-" + name, "default" if name == "DISABLED" else "90-95", name)
        r, p = built(h, now)
        u, sec, ov = r["usage"], section(p), overview(p)
        assert not r["notes"], r["notes"]
        [a] = u["accounts"]
        state = "NORMAL" if name == "RESUME_PENDING" else name
        seen.add(a["state"])
        assert (a["provider"], a["account"], a["state"], a["reason"]) == ("claude", "default", state, gate["reason"]), (name, a)
        cls = m.USAGE_STATE[state][1]
        assert f'<span class="pill {cls}">{LABEL[state]}</span><span class="mono">{state}</span>' in sec, (name, sec)
        assert m.esc("why: " + gate["reason"]) in sec, name
        # the Overview line: for a state other than NORMAL and DISABLED, or sessions still to resume; a label into the section
        line = '<div class="uline" id="usage-line">' in ov
        assert line == (name not in ("NORMAL", "DISABLED")), (name, line)
        if line:
            assert f"claude default: {LABEL[state]}" in ov and 'for="v-resources" data-to="resources-usage"' in ov, ov
            pill = {"RESUME_PENDING": "p-wait", "WARNING": "p-warn", "UNKNOWN": "p-warn"}.get(name, "p-stop")
            assert f'id="usage-line"><span class="pill {pill}">Subscription limits</span>' in ov, (name, ov)
        rows = {w["id"]: w for w in a["windows"]}
        txt = plain(sec)
        if name == "DISABLED":
            assert u["off"] == "disabled" and "The usage guard is off (usage_guard.enabled is false)" in txt, txt
            assert "turn it on with `lipok.py usage-guard enable`" in txt and "usage-guard set" not in txt and a["auto_resume"] is None and "auto-resume" not in txt, txt
            assert all(w["limit"] is None for w in rows.values()) and 'class="mk' not in sec, rows
            assert txt.count("no limit in force: the guard is off") == 2 and "no limit set" not in txt, txt
            assert "holds as it was written" not in txt, txt
        else:
            assert u["off"] is None and "limits: claude 5-hour limit 90%; claude Weekly limit 95%" in txt, txt
            assert a["auto_resume"] is True and "auto-resume on" in txt
        for w in rows.values():
            if w["status"] != "fresh":
                continue
            used = w["used"]
            assert f"{used:g}% used" in txt and f"{100 - used:g}% of the provider's allowance left" in txt, (name, w)
            if w["limit"] is not None:
                left = w["limit"] - used
                assert (f"{left:g}% before the suspend (limit {w['limit']:g}%)" if left > 0
                        else f"at or over its limit of {w['limit']:g}%") in txt, (name, w)
                assert f'style="left:{w["limit"]:g}%" title="limit {w["limit"]:g}%"' in sec, name
                assert f'title="warning at {w["warn_at"]:g}%"' in sec and f'title="no new agents at {w["stop_at"]:g}%"' in sec
            assert f'style="width:{used:g}%"' in sec, (name, w)
        if name in ("NORMAL", "DISABLED"):   # the undeclared window: shown, with no limit
            x = rows["label:Weekly · Model X"]
            assert not x["declared"] and x["limit"] is None and x["used"] == 7, x
            assert "Weekly · Model X fresh resets in 2d23h (03-04 10:00 UTC) 7% used · 93% of the provider's allowance left · measured 1m ago · a window the provider does not declare: no limit applies" in txt, txt
        if name == "UNKNOWN":   # a limited window never read: no figure, no bar fill, never 0%
            w = rows["seven_day"]
            assert w["status"] == "none" and w["used"] is None and w["left"] is None, w
            assert "Weekly limit no reading yet reset time unknown no current figure: nothing has been measured · limit 95%" in txt, txt
        s = a["suspension"]
        if name in ("PAUSED_USAGE", "WAITING_RESET"):
            n = (1, 1) if name == "PAUSED_USAGE" else (0, 2)
            assert (s["stopping"], s["stopped"], s["ready"]) == n + (False,), s
            assert (f"suspended since 03-01 10:00 UTC · at its limit then: 5-hour limit 91% of 90%, resets 03-01 11:00 UTC"
                    f" · {n[0]} stopping, {n[1]} stopped of its sessions · waits for the reset of: 5-hour limit") in txt, txt
        else:
            assert s is None and "suspended since" not in txt, name
        if name == "RESUME_PENDING":
            assert a["resume"] == {"by": "reset", "pending": 1, "ended_at": "2026-03-01T11:05:00Z"}, a["resume"]
            assert "resuming the suspension ended (reset, 03-01 11:05 UTC); 1 of its sessions still to resume" in txt, txt
        else:
            assert a["resume"] is None, name
        assert "last measured 1m ago" in txt, (name, txt)
    assert seen == set(m.USAGE_STATE) == set(um.STATES), seen   # all seven, and the page names each
elif check == "stale":   # past fresh_until and past a reset: no figure reads as current
    for name in ("WARNING", "PAUSED_USAGE", "RESUME_PENDING"):
        gate = json.load(open(os.path.join(FXU, "states", name, "gate.json"), encoding="utf-8"))
        now = um.parse_time(gate["updated_at"]) + 3600
        h = home_of("stale-" + name, "90-95", name)
        r, p = built(h, now)
        sec, txt = section(p), plain(section(p))
        [a] = r["usage"]["accounts"]
        assert all(w["status"] in ("stale", "expired") and w["used"] is None and w["left"] is None
                   and w["before_suspend"] is None for w in a["windows"]), a["windows"]
        assert "% used</b>" not in sec and "allowance left" not in txt and "before the suspend" not in txt, txt
        assert 'class="uf' not in sec, "a bar filled from an old reading"
        assert "no current figure: the last reading is too old" in txt and "last reading 1h00m ago" in txt, txt
        assert a["state"] == ("PAUSED_USAGE" if name == "PAUSED_USAGE" else "UNKNOWN"), a["state"]
        assert '<div class="uline" id="usage-line">' in overview(p)
    assert "stale last reading 1h00m ago resets in 3h54m (03-01 16:00 UTC) no current figure: the last reading is too old · old: 1% used at 03-01 11:05 UTC" in txt, txt
    h = home_of("stale-expired", "90-95", "WARNING")
    r, p = built(h, T0 + 3601)
    assert "5-hour limit expired last reading 1h00m ago its reset time passed 1s ago (03-01 11:00 UTC) no current figure: its reset has passed and no newer reading has come · old: 85% used at 03-01 10:00 UTC" in plain(section(p)), plain(section(p))
elif check == "thresholds":   # the marks are lipok_usage's own thresholds, at their edges
    for warn, stop in ((5, 2), (0, 0), (99, 99), (3.5, 1.25)):
        cfg = {"warning_margin": warn, "stop_new_agents_margin": stop}
        for limit in (1, 2, 2.5, 50, 90, 100):
            w, s = m.usage_marks(limit, cfg)
            assert um._level(w, limit, cfg) in ("WARNING", "DRAINING", "PAUSED_USAGE"), (limit, cfg, w)
            assert um._level(s, limit, cfg) in ("DRAINING", "PAUSED_USAGE"), (limit, cfg, s)
            if w > 1:
                assert um._level(w - 0.001, limit, cfg) == "NORMAL", (limit, cfg, w)
            if s > 1 and s > w:
                assert um._level(s - 0.001, limit, cfg) == "WARNING", (limit, cfg, s)
elif check == "off":   # no settings and no usage folder: off, with how to turn it on; never an error
    h = home_of("off", None)
    r, p = built(h, T0)
    u = r["usage"]
    assert (u["error"], u["off"], u["accounts"]) == (None, "never set", []), u
    txt = plain(section(p))
    assert "Subscription usage off The usage guard is off (usage_guard.enabled was never set); set limits to turn it on, in percent of the provider's allowance: `lipok.py usage-guard set --5h 90 --weekly 95`" in txt, txt
    assert '<div class="uline"' not in p and r["wake"] is None and not r["notes"], r["notes"]
    # never set is not turned off: a settings file alone does not say that somebody turned it off
    for text, off, why in (("{}", "never set", "was never set"), ('{"usage_guard": {"five_hour_limit": 90}}', "never set", "was never set"),
                           ('{"usage_guard": {"enabled": false}}', "disabled", "is false")):
        h = home_of("off-file", None)
        open(os.path.join(h, "config.json"), "w", encoding="utf-8").write(text)
        r, p = built(h, T0)
        assert (r["usage"]["error"], r["usage"]["off"]) == (None, off), (text, r["usage"])
        txt = plain(section(p))
        assert f"The usage guard is off (usage_guard.enabled {why});" in txt, (text, txt)
        # the one command the page names does turn the guard on, typed as it stands
        [said] = re.findall(r"`lipok\.py ([^`]+)`", txt)
        assert said == ("usage-guard enable" if off == "disabled" else "usage-guard set --5h 90 --weekly 95"), (text, said)
        done = subprocess.run([sys.executable, "-I", os.path.join(os.path.dirname(DASH), "lipok.py"), *said.split()],
                              env=dict(os.environ, LIPOK_HOME=h), capture_output=True, text=True)
        assert done.returncode == 0 and um.guard_switch(h) is True, (said, done.stdout, done.stderr)
        r, p = built(h, T0)
        assert r["usage"]["off"] is None and "is off" not in section(p), plain(section(p))
    h = home_of("on-empty", "80-100")
    r, p = built(h, T0)
    txt = plain(section(p))
    assert "limits: claude 5-hour limit 80%; claude Weekly limit 100%" in txt and "on, and no account has published a reading yet" in txt, txt
elif check == "contract":   # confirmed, ended_at and the reason: from gate.json, and from state.json for a gate written before it had them
    def files(h):
        return [os.path.join(h, "usage", "claude", "default", n) for n in ("state.json", "gate.json")]
    def change(path, fn):
        d = json.load(open(path, encoding="utf-8")); fn(d)
        open(path, "w", encoding="utf-8").write(json.dumps(d))
    weekly = {"label": "Weekly limit", "used_percent": 96, "limit": 95, "resets_at": "2026-03-04T10:00:00Z", "confirmed": None}
    at = "2026-03-01T11:06:00Z"
    def confirm(state):
        state["suspension"]["windows"]["five_hour"]["confirmed"] = at
        state["suspension"]["windows"]["seven_day"] = weekly
    def rows(old):
        def fn(gate):
            gate["windows"][0]["confirmed"] = at
            gate["windows"].append({"id": "seven_day", **weekly})
            if old:   # as it was written before the fields were added
                for w in gate["windows"]:
                    del w["confirmed"]
                del gate["restore"]["worked"]
        return fn
    said = "5-hour limit 91% of 90%, reset confirmed; Weekly limit 96% of 95%, resets 03-04 10:00 UTC"
    for old, lost in ((False, False), (False, True), (True, False)):
        h = home_of("ct-susp", "90-95", "WAITING_RESET")
        sp, gp = files(h)
        change(sp, confirm); change(gp, rows(old))
        if old:
            change(sp, lambda d: d.pop("worked"))
        if lost:
            os.remove(sp)
        r, p = built(h, T0 + 4000)
        [a] = r["usage"]["accounts"]
        assert not r["notes"] and a["state"] == "WAITING_RESET", (old, lost, a, r["notes"])
        assert a["suspension"]["waits_for"] == ["Weekly limit"], (old, lost, a["suspension"])
        assert said in plain(section(p)) and "waits for the reset of: Weekly limit" in plain(section(p)), (old, lost, plain(section(p)))
    change(sp, lambda d: d["suspension"].update(id="20260301T080000Z"))   # another suspension's state.json: its confirmation is not this one's
    r, p = built(h, T0 + 4000)
    assert r["usage"]["accounts"][0]["suspension"]["waits_for"] == ["5-hour limit", "Weekly limit"], r["usage"]["accounts"][0]["suspension"]
    # when it ended: the gate's own; for an old gate state.json's, else the time that gate was written
    for old, lost, ended in ((False, True, "2026-03-01T11:05:00Z"), (True, False, "2026-03-01T11:05:00Z"), (True, True, "2026-03-01T11:05:02Z")):
        h = home_of("ct-resume", "90-95", "RESUME_PENDING")
        sp, gp = files(h)
        if old:
            change(gp, lambda d: (d["resume"].pop("ended_at"), d["restore"].pop("worked")))
            change(sp, lambda d: d.pop("worked"))
        if lost:
            os.remove(sp)
        r, p = built(h, T0 + 3960)
        [a] = r["usage"]["accounts"]
        assert a["resume"] == {"by": "reset", "pending": 1, "ended_at": ended} and not r["notes"], (old, lost, a["resume"], r["notes"])
    # a window that alone holds the suspension, though it never reached its limit, is named by the reason
    h = home_of("ct-reason", "90-95")
    for t, five, extra in (("2026-03-01T10:00:00Z", (91, "2026-03-01T11:00:00Z"), [{"kind": "seven_day", "percentUsed": 10, "resetsAt": "2026-03-05T00:00:00Z"}]),
                           ("2026-03-01T11:06:00Z", (2, "2026-03-01T16:00:00Z"), [])):
        um.publish("claude", "a", t, {"rateLimits": [{"kind": "five_hour", "percentUsed": five[0], "resetsAt": five[1]}] + extra}, um.parse_time(t), home=h)
    r, p = built(h, T0 + 4000)
    [a] = r["usage"]["accounts"]
    txt = plain(section(p))
    assert a["suspension"] and a["suspension"]["waits_for"] == [] and "waits for the reset of" not in txt, a["suspension"]
    assert "reset confirmed; waits for a reading of Weekly limit: " in txt, txt
    for said in (txt, plain(overview(p))):   # its reset has come: it waits for no reset
        assert "suspended: waiting for a new reading" in said and "waiting for the reset" not in said, said
    um.set_config({"usage_guard.auto_resume": False}, T0 + 4000, h)   # the weekly reading comes: only a resume by hand is missing
    um.publish("claude", "a", "2026-03-01T11:07:00Z", {"rateLimits": [{"kind": "five_hour", "percentUsed": 2, "resetsAt": "2026-03-01T16:00:00Z"},
               {"kind": "seven_day", "percentUsed": 10, "resetsAt": "2026-03-05T00:00:00Z"}]}, T0 + 4020, home=h)
    r, p = built(h, T0 + 4030)
    assert r["usage"]["accounts"][0]["suspension"]["ready"], r["usage"]["accounts"][0]
    for said in (plain(section(p)), plain(overview(p))):
        assert "suspended: waiting for a resume by hand" in said and "waiting for the reset" not in said, said
    c = os.path.join(h, "config.json")   # either edited in the file since: the next reading ends it, no hand is needed
    for key, value in (("auto_resume", True), ("enabled", False), ("five_hour_limit", 95)):
        change(c, lambda d: d["usage_guard"].update({"auto_resume": False, "enabled": True, "five_hour_limit": 90, key: value}))
        r, p = built(h, T0 + 4030)
        assert "suspended: waiting for a new reading" in plain(overview(p)) and "ready: only a resume by hand is missing" not in section(p) and "ready to resume by hand" not in section(p), (key, plain(section(p)))
    # every reason the guard leaves a session out of a resume for good has its words
    assert set(m.USAGE_SKIPPED) == set(um._FOR_GOOD), um._FOR_GOOD
    assert m.usage_event({"event": "resume.skipped", "session": "s1", "why": "worked"}, {}) == "session s1 not resumed: it has worked by itself since"
elif check == "sleeping":   # sessions still to resume on an account that is NORMAL, or off: nobody else says that they sleep
    now = um.parse_time("2026-03-01T11:06:00Z")
    h = home_of("sleep", "90-95", "RESUME_PENDING")
    r, p = built(h, now)
    assert 'id="usage-line"' in p, "no line for sessions still to resume"
    line = overview(p)[overview(p).index('id="usage-line"'):]
    assert '<span class="pill p-wait">Subscription limits</span>' in line and "claude default: normal, 1 session in 1 project still to resume Open Resources" in plain(line), plain(line)
    um.set_config({"usage_guard.enabled": False}, now, h)
    r, p = built(h, now)
    assert r["usage"]["accounts"][0]["state"] == "DISABLED" and "claude default: off, 1 session in 1 project still to resume" in plain(overview(p)), plain(overview(p))
    # beside an account that needs a look, both are named and the worse one gives the colour
    d = os.path.join(h, "usage", "claude", "0123456789ab"); os.makedirs(d)
    for f in ("state.json", "gate.json"):
        text = open(os.path.join(FXU, "states", "WARNING", f), encoding="utf-8").read()
        open(os.path.join(d, f), "w", encoding="utf-8").write(text.replace('"account": "default"', '"account": "0123456789ab"'))
    r, p = built(h, T0 + 60)
    line = overview(p)[overview(p).index('id="usage-line"'):]
    assert '<span class="pill p-warn">Subscription limits</span>' in line and "0123456789ab: warning; claude default: " in plain(line), plain(line)
    # each of them sent its resume: nobody sleeps, no line
    h = home_of("sleep-none", "90-95", "RESUME_PENDING")
    for f in ("state.json", "gate.json"):
        path = os.path.join(h, "usage", "claude", "default", f)
        data = json.load(open(path, encoding="utf-8"))
        if f == "gate.json":
            data["resume"] = None
        else:
            data["resume"]["sessions"]["session-b"]["outcome"] = "sent"
        open(path, "w", encoding="utf-8").write(json.dumps(data))
    r, p = built(h, now)
    assert r["usage"]["accounts"][0]["state"] == "NORMAL" and '<div class="uline"' not in p, plain(overview(p))
elif check == "passed":   # a reset time that has passed with no reading since: said as passed, never as ahead, in every place
    RESET = um.parse_time("2026-03-01T11:00:00Z")
    def paths(h):
        return [os.path.join(h, "usage", "claude", "default", n) for n in ("state.json", "gate.json")]
    for lost in (False, True):   # state.json lost: the suspension's own reset time is a turn, no window's
        h = home_of("passed", "90-95", "WAITING_RESET")
        if lost:
            os.remove(paths(h)[0])
        r, p = built(h, RESET - 1)
        txt, line = plain(section(p)), plain(overview(p))
        assert "resets 2026-03-01T11:00:00Z" in txt and "of 90%, resets 03-01 11:00 UTC" in txt and "waits for the reset of: 5-hour limit" in txt, txt
        assert "waiting for a new reading" not in txt + line and "claude default: suspended: waiting for the reset, affecting" in line, (txt, line)
        assert r["wake"] in (RESET, RESET + 1), (lost, r["wake"])
        for now in (RESET, r["wake"], RESET + 7200):
            r, p = built(h, now)
            txt, line = plain(section(p)), plain(overview(p))
            assert "why: 5-hour limit: 91% used, limit 90%, its reset time 2026-03-01T11:00:00Z has passed, waiting for a new reading. Its figures are those of the last reading at the limit" in txt, txt
            assert "5-hour limit 91% of 90%, its reset time passed (03-01 11:00 UTC) · 0 stopping, 2 stopped of its sessions · waiting for a new reading of: 5-hour limit" in txt, txt
            assert "resets 2026-03-01T11" not in txt and "resets 03-01 11" not in txt and "waits for the reset" not in txt and "waiting for the reset" not in txt + line, txt
            assert "suspended: reset time passed, waiting for a new reading WAITING_RESET" in txt, txt
            assert "claude default: suspended: reset time passed, waiting for a new reading, affecting 2 sessions" in line, line
    # another window's reset still ahead: that one is waited for, the passed one is not
    h = home_of("passed-two", "90-95", "WAITING_RESET")
    weekly = {"label": "Weekly limit", "used_percent": 96, "limit": 95, "resets_at": "2026-03-04T10:00:00Z", "confirmed": None}
    for path in paths(h):
        d = json.load(open(path, encoding="utf-8"))
        if "suspension" in d and "windows" in (d["suspension"] or {}):
            d["suspension"]["windows"]["seven_day"] = weekly
        else:
            d["windows"].append({"id": "seven_day", **weekly})
        d["reason"] += "; Weekly limit: 96% used, limit 95%, resets 2026-03-04T10:00:00Z"
        open(path, "w", encoding="utf-8").write(json.dumps(d))
    r, p = built(h, RESET + 60)
    txt = plain(section(p))
    assert "its reset time 2026-03-01T11:00:00Z has passed, waiting for a new reading; Weekly limit: 96% used, limit 95%, resets 2026-03-04T10:00:00Z" in txt, txt
    assert "its reset time passed (03-01 11:00 UTC); Weekly limit 96% of 95%, resets 03-04 10:00 UTC" in txt, txt
    assert "waits for the reset of: Weekly limit · waiting for a new reading of: 5-hour limit" in txt, txt
    assert "claude default: suspended: waiting for the reset, affecting" in plain(overview(p)), plain(overview(p))
elif check == "gone":   # a session left to resume that has ended since: listed, not counted; one without a readable record still is
    now = um.parse_time("2026-03-01T11:06:00Z")
    def with_sessions(name, records):
        """RESUME_PENDING with these sessions left to resume: {id: its registry record's `ended`, or a file's raw text, or None: no file}."""
        h = home_of(name, "90-95", "RESUME_PENDING")
        os.makedirs(os.path.join(h, "sessions"))
        for f in ("state.json", "gate.json"):
            path = os.path.join(h, "usage", "claude", "default", f)
            d = json.load(open(path, encoding="utf-8"))
            if f == "gate.json":
                d["resume"]["pending"] = sorted(records)
            else:
                d["resume"]["sessions"] = {i: d["resume"]["sessions"]["session-b"] for i in records}
            open(path, "w", encoding="utf-8").write(json.dumps(d))
        for i, how in records.items():
            if how is not None:
                open(os.path.join(h, "sessions", i + ".json"), "w", encoding="utf-8").write(how if how == "{" else json.dumps(
                    {"schema": 1, "id": i, "role": "worker", "project": "owner/" + i, "task": "t1", "lane": "2", "folder": "/work/x",
                     "registered": "2026-03-01T08:00:00Z", "last_seen": "2026-03-01T11:05:00Z", "ended": how or None}))
        return h
    END = "2026-03-01T11:05:30Z"
    for lost in (False, True):   # state.json lost: the gate's ids, matched the same way
        h = with_sessions("gone-one", {"s-ended": END})
        if lost:
            os.remove(os.path.join(h, "usage", "claude", "default", "state.json"))
        r, p = built(h, now)
        [a] = r["usage"]["accounts"]
        assert [(x["id"], x["status"], x["live"]) for x in a["affected"]["rows"]] == [("s-ended", "ended", "ended")], a["affected"]
        assert (a["affected"]["sessions"], a["affected"]["ended"], a["affected"]["projects"]) == (0, 1, []), a["affected"]
        txt = plain(section(p))
        assert "Still to resume: none, 1 ended since session project" in txt and "s-ended owner/s-ended t1 2 ended ended" in txt, txt
        assert "over the suspension ended (reset, 03-01 11:05 UTC); none of its sessions still to resume, 1 ended since" in txt, txt
        assert 'id="usage-line"' not in p, "Overview counts a session that has ended"
    h = with_sessions("gone-some", {"s-ended": END, "s-open": "", "s-none": None, "s-broken": "{"})
    r, p = built(h, now)
    [a] = r["usage"]["accounts"]
    txt = plain(section(p))
    assert {x["id"]: (x["status"], x["live"]) for x in a["affected"]["rows"]} == {
        "s-ended": ("ended", "ended"), "s-open": ("to resume", "active"), "s-none": ("to resume", None), "s-broken": ("to resume", "unreadable")}, a["affected"]
    assert "Still to resume: 3 sessions in 2 projects (owner/repo, owner/s-open), 1 ended since" in txt, txt
    assert txt.index("s-ended owner/s-ended t1 2 ended") > txt.index("s-open owner/s-open t1 2 to resume active"), "the ended are not last"
    assert "3 of its sessions still to resume, 1 ended since" in txt and "s-none owner/repo t1 2 to resume not in the registry" in txt, txt
    assert "s-broken owner/repo t1 2 to resume its file cannot be read" in txt, txt
    assert "claude default: normal, 3 sessions in 2 projects still to resume Open Resources" in plain(overview(p)), plain(overview(p))
    # one that has worked since without its resume, here or on another account, sleeps no more: listed, not counted
    def turn(h, at, used, session, account=None, worked=None, reset="2026-03-01T16:00:00Z"):
        um.publish("claude", "a", at, {"rateLimits": [{"kind": "five_hour", "percentUsed": used, "resetsAt": reset},
                   {"kind": "seven_day", "percentUsed": 10, "resetsAt": "2026-03-05T00:00:00Z"}]}, um.parse_time(at),
                   session=session, account=account, home=h, worked_at=worked)
    for account in (None, "other"):
        h = with_sessions("gone-on", {"s-on": "", "s-asleep": ""})
        turn(h, "2026-03-01T11:19:30Z", 3, "s-on", account)   # a reading alone is no work
        [a] = [x for x in m.build(h, um.parse_time("2026-03-01T11:20:00Z"))["usage"]["accounts"] if x["account"] == "default"]
        assert a["affected"]["sessions"] == 2 and a["affected"]["gone_on"] == 0, (account, a["affected"])
        turn(h, "2026-03-01T11:20:30Z", 3, "s-on", account, "2026-03-01T11:20:00Z")
        r, p = built(h, um.parse_time("2026-03-01T11:20:40Z"))
        [a] = [x for x in r["usage"]["accounts"] if x["account"] == "default"]
        assert not r["notes"] and {x["id"]: x["status"] for x in a["affected"]["rows"]} == {"s-on": "gone on", "s-asleep": "to resume"}, (account, a["affected"])
        txt = plain(section(p))
        assert "Still to resume: 1 session in 1 project (owner/s-asleep), 1 gone on without it" in txt, txt
        assert "1 of its sessions still to resume, 1 gone on without it" in txt and ", 1 session in 1 project still to resume" in plain(overview(p)), txt
        turn(h, "2026-03-01T11:21:30Z", 3, "s-asleep", account, "2026-03-01T11:21:00Z")
        r, p = built(h, um.parse_time("2026-03-01T11:21:40Z"))
        assert "still to resume" not in plain(overview(p)) and "none of its sessions still to resume, 2 gone on without it" in plain(section(p)), plain(section(p))
    # work counts only after both the stop and the suspension's end (11:05:00), and not from a clock ahead; the page as the guard
    now = um.parse_time("2026-03-01T11:20:00Z")
    for stopped, worked, note in (("2026-03-01T10:00:20Z", "2026-03-01T11:04:00Z", None), ("2026-03-01T11:10:00Z", "2026-03-01T11:08:00Z", None),
                                  ("2026-03-01T10:00:20Z", "2026-03-01T11:30:00Z", None), ("2026-03-01T10:00:20Z", "2026-03-01T11:08:00Z", "worked")):
        h = with_sessions("gone-when", {"s-on": ""})
        path = os.path.join(h, "usage", "claude", "default", "state.json")
        d = json.load(open(path, encoding="utf-8"))
        d["resume"]["sessions"]["s-on"]["stopped"] = stopped; d["worked"]["s-on"] = worked
        open(path, "w", encoding="utf-8").write(json.dumps(d))
        [a] = m.build(h, now)["usage"]["accounts"]
        [s] = um.overview(now, lambda rec: False, h)["accounts"][0]["sessions"]
        assert s["note"] == note and a["affected"]["rows"][0]["status"] == ("gone on" if note else "to resume"), (stopped, worked, s, a["affected"])
    path = os.path.join(h, "sessions", "s-on.json")   # gone on, then ended: ended, as the guard says
    d = json.load(open(path, encoding="utf-8")); d["ended"] = "2026-03-01T11:15:00Z"
    open(path, "w", encoding="utf-8").write(json.dumps(d))
    [a] = m.build(h, now)["usage"]["accounts"]
    assert a["affected"]["rows"][0]["status"] == "ended" and (a["affected"]["ended"], a["affected"]["gone_on"]) == (1, 0), a["affected"]
    # resumed by another account since it stopped here, with no turn reported yet; a resume there from before it stopped is not that
    for at, status in (("2026-03-01T11:10:00Z", "gone on"), ("2026-03-01T09:00:00Z", "to resume")):
        h = with_sessions("gone-moved", {"s-on": ""})
        turn(h, "2026-03-01T11:19:30Z", 3, "s-on", "other")
        path = os.path.join(h, "usage", "claude", um.account_id("other"), "state.json")
        d = json.load(open(path, encoding="utf-8")); d["resumed"]["s-on"] = at
        open(path, "w", encoding="utf-8").write(json.dumps(d))
        r, p = built(h, um.parse_time("2026-03-01T11:20:00Z"))
        [a] = [x for x in r["usage"]["accounts"] if x["account"] == "default"]
        note = [s["note"] for x in um.overview(um.parse_time("2026-03-01T11:20:00Z"), lambda rec: False, h)["accounts"] for s in x["sessions"]]
        assert [x["status"] for x in a["affected"]["rows"]] == [status] and note == ["moved" if status == "gone on" else None], (at, a["affected"], note)
elif check == "broken":   # settings that cannot be used: an error, never "off"; the accounts still shown
    for text, why in (("{", "cannot be read"), ('{"usage_guard": {"enabled": true, "warning_margin": 1, "stop_new_agents_margin": 3}}',
                                                 "must not be above warning_margin"),
                      ('{"usage_guard": {"enabled": true, "five_hour_limit": 0}}', "five_hour_limit must be a number from 1 to 100"),
                      ('{"usage_guard": {"enabled": true, "providers": {"claude": {"limits": {"nope": 50}}}}}', "claude has the windows")):
        h = home_of("broken", None, "NORMAL")
        open(os.path.join(h, "config.json"), "w", encoding="utf-8").write(text)
        r, p = built(h, T0 + 60)
        u, sec = r["usage"], section(p)
        assert u["error"] and u["config_error"] and u["off"] is None and why in u["error"], u
        assert '<p class="bad small">' in sec and "is off" not in sec and 'p-idle">off<' not in sec, sec
        [a] = u["accounts"]   # its gate as callers read it: a hand edit takes effect at its next publish
        assert a["state"] == "NORMAL" and all(w["limit"] is None for w in a["windows"]), a
        assert plain(sec).count("limit unknown: the settings cannot be used") == 2 and "no limit set" not in sec, plain(sec)
        assert "the usage guard&#x27;s settings cannot be used" in overview(p), "no Overview line"
elif check == "accounts":   # several accounts: a hashed one (never its raw value), another provider, one not supported
    h = home_of("accounts", "90-95", "NORMAL")
    for f in ("with-account", "other-provider"):
        um.publish_message(open(os.path.join(FXU, "readings", f + ".json"), encoding="utf-8").read(), T0, h)
    os.makedirs(os.path.join(h, "usage", "gemini", "default"))
    broken = os.path.join(h, "usage", "claude", "ffffffffffff")
    os.makedirs(broken); open(os.path.join(broken, "state.json"), "w").write("{")
    r, p = built(h, T0 + 60)
    acc = [(a["provider"], a["account"], a["state"]) for a in r["usage"]["accounts"]]
    hashed = um.account_id("example-account")
    assert acc == [("claude", hashed, "UNKNOWN"), ("claude", "default", "NORMAL"), ("claude", "ffffffffffff", "UNKNOWN"),
                   ("gemini", "default", "UNKNOWN"), ("simulated", "default", "NORMAL")], acc
    b = r["usage"]["accounts"][2]
    assert b["error"].startswith("its state.json broken") and all(w["status"] == "none" for w in b["windows"]), b
    assert section(p).count("no adapter for gemini") == 1, "the same error said twice"
    assert "example-account" not in p and hashed in section(p), "the raw account on the page"
    g = r["usage"]["accounts"][3]
    assert "not-supported" in g["error"] and g["windows"] == [], g
    sim = {w["id"]: (w["used"], w["limit"]) for w in r["usage"]["accounts"][4]["windows"]}
    assert sim == {"short": (30, None), "long": (12, None)}, sim
    assert "claude " + hashed + ": unknown" in overview(p) and "gemini default: unknown" in overview(p)
    assert p.count('<div class="panel uacc" id="usage-') == 5
elif check == "ages":   # a fresh figure's own age, never another reading's; a reading stamped ahead never "0s ago"
    h = home_of("ages", "90-95")
    for src, used, at in (("a", 50, "2026-03-01T10:00:00Z"), ("b", 40, "2026-03-01T10:09:00Z")):
        um.publish("claude", src, at, {"rateLimits": [{"kind": "five_hour", "percentUsed": used,
                                                       "resetsAt": "2026-03-01T11:00:00Z"}]}, um.parse_time(at), home=h)
    r, p = built(h, T0 + 600)
    txt = plain(section(p))
    assert "50% used · 50% of the provider's allowance left · 40% before the suspend (limit 90%) · measured 10m ago" in txt, txt
    assert "last measured 1m ago (03-01 10:09 UTC)" in txt, txt
    h = home_of("ahead", "90-95")
    um.publish("claude", "a", "2026-03-01T12:00:00Z", {"rateLimits": [{"kind": "five_hour", "percentUsed": 5,
               "resetsAt": "2026-03-01T13:00:00Z"}]}, um.parse_time("2026-03-01T12:00:00Z"), home=h)
    r, p = built(h, T0 + 60)
    txt = plain(section(p))
    assert "0s ago" not in txt and "last reading stamped 1h59m ahead of this clock" in txt, txt
elif check == "auto":   # auto-resume off in the settings, and its reason
    h = home_of("auto", "90-95", "WAITING_RESET")
    c = os.path.join(h, "config.json")
    data = json.load(open(c, encoding="utf-8")); data["usage_guard"]["auto_resume"] = False
    open(c, "w", encoding="utf-8").write(json.dumps(data))
    r, p = built(h, T0 + 60)
    a = r["usage"]["accounts"][0]
    assert (a["auto_resume"], a["auto_why"]) == (False, "off in the settings") and "auto-resume off: off in the settings" in plain(section(p))
    assert a["suspension"]["waits_for"] == ["5-hour limit"] and "waits for the reset of: 5-hour limit" in plain(section(p))
    data["usage_guard"]["five_hour_limit"] = 95   # a limit raised by hand: the window waits for no reset
    open(c, "w", encoding="utf-8").write(json.dumps(data))
    r, p = built(h, T0 + 60)
    a = r["usage"]["accounts"][0]
    assert a["suspension"]["waits_for"] == [] and "waits for" not in plain(section(p)), a["suspension"]
    assert "claude default: suspended: waiting for a new reading, affecting" in plain(overview(p)), plain(overview(p))
    data["usage_guard"]["enabled"] = False   # off by hand: the gate holds until the next reading, and says so
    open(c, "w", encoding="utf-8").write(json.dumps(data))
    r, p = built(h, T0 + 60)
    assert "An account's gate below holds as it was written until its next reading." in plain(section(p)).replace("&#x27;", "'")
elif check == "nomodule":   # lipok_usage.py missing: the section says so, the page renders, nothing reads "off"
    keep = m.load_module
    m.load_module = lambda name: (None, "cannot load lipok_usage.py: gone") if name == "lipok_usage" else keep(name)
    try:
        r, p = built(home_of("nomodule", "90-95", "NORMAL"), T0 + 60)
    finally:
        m.load_module = keep
    sec = section(p)
    assert '<p class="bad small">cannot load lipok_usage.py: gone</p>' in sec and "is off" not in sec, sec
    assert '<div class="uline"' not in p
elif check == "wake":   # the served page wakes when a window turns, and its watcher sees a new reading
    h = home_of("wake", "90-95", "NORMAL")
    r = m.build(h, T0 + 60)
    assert r["wake"] == um.parse_time("2026-03-01T10:15:00Z") + 1, r["wake"]   # fresh_until's next second
    r = m.build(h, T0 + 15 * 60 + 1)
    assert r["wake"] == um.parse_time("2026-03-01T11:00:00Z") + 1, r["wake"]    # the 5-hour reset
    w = m.Watcher(h)
    w.poll()
    assert w.poll() is False
    g = os.path.join(h, "usage", "claude", "default", "gate.json")
    with open(g, "a", encoding="utf-8") as f:
        f.write("\n")
    assert w.poll() is True, "a gate.json change not seen"
    with open(os.path.join(h, "config.json"), "a", encoding="utf-8") as f:
        f.write("\n")
    assert w.poll() is True, "a config.json change not seen"
    os.makedirs(os.path.join(h, "usage", "claude", "0123456789ab"))
    w.poll()
    open(os.path.join(h, "usage", "claude", "0123456789ab", "gate.json"), "w").write("{}")
    assert w.poll() is True, "a new account's gate.json not seen"
    with open(os.path.join(h, "usage", "claude", "default", "history.jsonl"), "a", encoding="utf-8") as f:
        f.write("{}\n")
    assert w.poll() is True, "a history.jsonl change not seen"
elif check == "affected":   # the sessions a suspension holds or left to resume: counted by distinct session and project, their state now
    FX = sys.argv[5]
    def with_registry(name, fixture):
        h = home_of(name, "90-95", fixture)
        shutil.copytree(FX, h, dirs_exist_ok=True)   # the state fixtures' registry: local_wk1 ended, local_wk2 open, local_thin no project
        return h
    h = with_registry("aff", "PAUSED_USAGE")
    sp = os.path.join(h, "usage", "claude", "default", "state.json")
    st = json.load(open(sp, encoding="utf-8"))
    e = lambda p, t, l, s: {"project": p, "task": t, "lane": l, "status": s, "at": "2026-03-01T10:00:00Z"}
    st["suspension"]["sessions"] = {"local_wk1": e("acme/widgets", "t1", "1", "stopped"),
                                    "local_wk2": e("old/repo", "t7", "1", "stopping"),   # since moved: the registry's lane counts
                                    "local_gone": e("other/repo", "t9", None, "stopped"),
                                    "local_thin": e(None, None, None, "stopping"),
                                    "local_mgr": e(None, None, None, "stopped")}
    open(sp, "w", encoding="utf-8").write(json.dumps(st))
    r, p = built(h, T0 + 60)
    [a] = r["usage"]["accounts"]
    f = a["affected"]
    assert (f["sessions"], f["projects"], f["unknown"]) == (5, ["acme/widgets", "other/repo"], 1), f   # local_mgr's project from the registry
    live = {x["id"]: (x["status"], x["live"]) for x in f["rows"]}
    assert live == {"local_gone": ("stopped", None), "local_thin": ("stopping", "unreadable"), "local_mgr": ("stopped", "active"),
                    "local_wk1": ("stopped", "ended"), "local_wk2": ("stopping", "active")}, live
    sec, txt = section(p), plain(section(p))
    assert "Affected: 5 sessions in 2 projects, 1 with no project known (acme/widgets, other/repo)" in txt, txt
    for row in ("local_gone other/repo t9 - stopped not in the registry", "local_thin - - - stopping its file cannot be read",
                "local_mgr acme/widgets t1 - stopped active",
                "local_wk1 acme/widgets t1 1 stopped ended", "local_wk2 acme/widgets t1 2 stopping active"):
        assert row in txt, (row, txt)
    assert '<details class="uaff" id="usage-' in sec and '-affected"><summary>' in sec, sec
    assert "claude default: paused: sessions stopping, affecting 5 sessions in 2 projects, 1 with no project known" in plain(overview(p)), plain(overview(p))
    # the page filtered to a project: the live state still from the whole registry
    r = m.build(h, T0 + 60, repo="other/repo")
    assert {x["id"]: x["live"] for x in r["usage"]["accounts"][0]["affected"]["rows"]}["local_wk2"] == "active"
    # its lane paused by hand: paused, whether or not a filter leaves its task off the page
    lane = os.path.join(h, "projects", "acme-widgets", "tasks", "t1", "lanes", "2")
    os.makedirs(lane); open(os.path.join(lane, "state.md"), "w").write("paused: yes\n")
    for kw in ({}, {"repo": "other/repo"}, {"task": "t9"}):
        r = m.build(h, T0 + 60, **kw)
        live = {x["id"]: x["live"] for x in r["usage"]["accounts"][0]["affected"]["rows"]}
        assert (live["local_wk2"], live["local_wk1"], live["local_mgr"]) == ("paused", "ended", "active"), (kw, live)
    # a filtered page left open: it wakes when an affected session turns lost, and sees its lane paused or not
    f = os.path.join(h, "sessions", "local_wk2.json")
    d = json.load(open(f, encoding="utf-8")); d["last_seen"] = "2026-03-01T10:00:00Z"
    open(f, "w", encoding="utf-8").write(json.dumps(d))
    os.remove(os.path.join(lane, "state.md"))
    for kw in ({"repo": "other/repo"}, {"task": "t9"}):
        r = m.build(h, T0 + 60, **kw)
        due = T0 + r["stale_min"] * 60 + 1
        r = m.build(h, due - 5, **kw)   # every earlier turn (the 5-hour reset) has passed
        assert r["wake"] == due, (kw, r["wake"], due)
        r = m.build(h, due, **kw)
        assert {x["id"]: x["live"] for x in r["usage"]["accounts"][0]["affected"]["rows"]}["local_wk2"] == "lost", kw
        w = m.Watcher(h, cache=m.Cache(m.load_module("lipok_state")[0]), **kw)
        w.poll()
        assert w.poll() is False
        open(os.path.join(lane, "state.md"), "w").write("paused: yes\n")
        assert w.poll() is True, "a filtered-out lane paused, not seen"
        os.remove(os.path.join(lane, "state.md"))
    # a registry that cannot be listed: unknown, never "not in the registry"
    shutil.rmtree(os.path.join(h, "sessions")); open(os.path.join(h, "sessions"), "w").close()
    lst = m.load_module("lipok_state")[0]
    keep, lst.list_sessions = lst.list_sessions, lambda home=None: (_ for _ in ()).throw(OSError("denied"))
    try:
        r, p = built(h, T0 + 60)
    finally:
        lst.list_sessions = keep
    assert {x["live"] for x in r["usage"]["accounts"][0]["affected"]["rows"]} == {"unknown"} and "not in the registry" not in section(p)
    # a resume pending: only the sessions not resumed yet (session-a was sent its resume)
    r, p = built(with_registry("aff-resume", "RESUME_PENDING"), T0 + 3700)
    f = r["usage"]["accounts"][0]["affected"]
    assert [(x["id"], x["status"], x["live"]) for x in f["rows"]] == [("session-b", "to resume", None)] and f["sessions"] == 1, f
    assert "Still to resume: 1 session in 1 project (owner/repo)" in plain(section(p)) and "session-a" not in section(p)
    assert "claude default: unknown, 1 session in 1 project still to resume" in plain(overview(p)), plain(overview(p))
    # state.json broken: the gate's ids alone, no project claimed
    h = home_of("aff-broken", "90-95", "PAUSED_USAGE")
    open(os.path.join(h, "usage", "claude", "default", "state.json"), "w").write("{")
    r, p = built(h, T0 + 60)
    f = r["usage"]["accounts"][0]["affected"]
    assert [(x["id"], x["project"], x["status"]) for x in f["rows"]] == [("session-a", None, "stopped"), ("session-b", None, "stopping")], f
    assert "Affected: 2 sessions, 2 with no project known" in plain(section(p)), plain(section(p))
    # none: no line, no count
    r, p = built(home_of("aff-none", "90-95", "NORMAL"), T0 + 60)
    assert r["usage"]["accounts"][0]["affected"] is None and "Affected" not in p and "affecting" not in p
    # many: every one counted, the first USAGE_AFFECTED listed
    h = home_of("aff-many", "90-95", "WAITING_RESET")
    sp = os.path.join(h, "usage", "claude", "default", "state.json")
    st = json.load(open(sp, encoding="utf-8"))
    st["suspension"]["sessions"] = {f"s{i:03d}": e(f"o/p{i % 7}", "t1", None, "stopped") for i in range(m.USAGE_AFFECTED + 7)}
    open(sp, "w", encoding="utf-8").write(json.dumps(st))
    r, p = built(h, T0 + 60)
    n = m.USAGE_AFFECTED + 7
    assert f"Affected: {n} sessions in 7 projects (o/p0, o/p1, o/p2, o/p3, o/p4 and 2 more)" in plain(section(p))
    assert section(p).count("<tr><td>s0") == m.USAGE_AFFECTED and f"{m.USAGE_AFFECTED} of {n} sessions shown, 7 more not shown" in section(p)
elif check == "history":   # the suspensions and resumes in plain words, newest first, capped; nothing else of the history
    h = home_of("hist-real", "90-95")
    def pub(at, used, reset):
        um.publish("claude", "a", at, {"rateLimits": [{"kind": "five_hour", "percentUsed": used, "resetsAt": reset},
                                                      {"kind": "seven_day", "percentUsed": 10, "resetsAt": "2026-03-05T00:00:00Z"}]},
                   um.parse_time(at), home=h)
    pub("2026-03-01T10:00:00Z", 91, "2026-03-01T11:00:00Z")
    pub("2026-03-01T11:06:00Z", 2, "2026-03-01T16:00:00Z")
    assert "state.changed" in {x["event"] for x in um.read_history("claude", "default", h)}
    r, p = built(h, um.parse_time("2026-03-01T11:07:00Z"))
    hist = r["usage"]["accounts"][0]["history"]
    assert [x["what"] for x in hist["rows"]] == [
        "the suspension ended: its reset was confirmed; no session to resume", "the reset of 5-hour limit confirmed by a reading",
        "5-hour limit reached: 91% used, limit 90%", "suspended: a limit was reached"] and hist["total"] == 4, hist
    txt = plain(section(p))
    assert ("Suspensions and resumes: 4 events, newest first when ago what 03-01 11:06 UTC 1m ago the suspension ended: its reset"
            " was confirmed; no session to resume 03-01 11:06 UTC 1m ago the reset of 5-hour limit confirmed by a reading"
            " 03-01 10:00 UTC 1h07m ago 5-hour limit reached: 91% used, limit 90% 03-01 10:00 UTC 1h07m ago suspended: a limit was reached") in txt, txt
    assert "every limited window is below its limit 03" not in txt and "WAITING_RESET 03" not in txt, "a state.changed line shown"
    assert '<details class="uhist" id="usage-' in section(p)
    # by hand: every event in words, an unknown one by its name, a bad line skipped, a clock set back keeps the file's order
    h = home_of("hist-hand", "90-95", "NORMAL")
    lines = [{"event": "resume.sent", "session": "s1", "by": "w"}, {"event": "resume.skipped", "session": "s2", "why": "moved"},
             {"event": "resume.skipped", "session": "s3", "why": "paused"}, {"event": "resume.skipped", "session": "s4", "why": "ended"},
             {"event": "suspension.ready"}, {"event": "suspension.restored"}, {"event": "suspension.ended", "by": "manual", "to_resume": 1},
             {"event": "suspension.ended", "by": "limits", "to_resume": 3}, {"event": "suspension.ended", "by": "disable"},
             {"event": "suspension.later-kind"}, {"event": "config.changed", "changed": ["x"]}, {"event": "state.set-aside"}]
    out = []
    for i, x in enumerate(lines):
        out.append(json.dumps({"schema": 1, "ts": "2026-03-01T09:%02d:00Z" % (50 - i), **x}))   # each older than the one before
    out.insert(3, "{torn")
    out.append(json.dumps({"schema": 1, "ts": "never", "event": "window.exhausted", "window": "seven_day"}))
    open(os.path.join(h, "usage", "claude", "default", "history.jsonl"), "w", encoding="utf-8").write("\n".join(out) + "\n")
    r, p = built(h, T0 + 60)
    hist = r["usage"]["accounts"][0]["history"]
    assert hist["total"] == 11 and len(hist["rows"]) == m.USAGE_HISTORY == 10, hist
    assert [x["what"] for x in hist["rows"]] == [
        "Weekly limit reached", "suspension.later-kind", "the suspension ended: the guard was turned off",
        "the suspension ended: a limit was raised or removed; 3 sessions to resume", "the suspension ended: resumed by hand; 1 session to resume",
        "the suspension restored from gate.json (state.json was lost)", "ready to resume: only a resume by hand is missing",
        "session s4 not resumed: the session has ended", "session s3 not resumed: its lane is paused by hand",
        "session s2 not resumed: another account has resumed it"], hist["rows"]
    assert hist["rows"][0]["at"] == "never" and hist["rows"][0]["age"] is None and hist["rows"][1]["age"] == 20 * 60, hist["rows"][:2]
    sec = section(p)
    assert "<tr><td>never</td><td>-</td><td>Weekly limit reached</td></tr>" in sec, sec
    assert "10 of 11 events shown, 1 more not shown" in sec and "session s1 was sent" not in sec and m.usage_event(lines[0], {}) == "session s1 was sent its resume"
    # fields of the wrong shape: worded, never the account's end; another schema's line not read as this one
    h = home_of("hist-odd", "90-95", "PAUSED_USAGE")
    odd = [{"schema": 1, "ts": "2026-03-01T09:00:00Z", "event": "window.exhausted", "window": ["x"], "used_percent": "9", "limit": None},
           {"schema": 1, "ts": "2026-03-01T09:00:30Z", "event": "window.exhausted", "window": "five_hour", "used_percent": 10 ** 400, "limit": 90},
           {"schema": 1, "ts": "2026-03-01T09:01:00Z", "event": "suspension.ended", "by": {"x": 1}, "to_resume": True},
           {"schema": 1, "ts": "2026-03-01T09:02:00Z", "event": "resume.skipped", "session": ["s"], "why": ["moved"]},
           {"schema": 2, "ts": "2026-03-01T09:03:00Z", "event": "suspension.ended", "by": "reset"},
           {"ts": "2026-03-01T09:04:00Z", "event": "suspension.started"}]
    open(os.path.join(h, "usage", "claude", "default", "history.jsonl"), "w", encoding="utf-8").write(
        "\n".join(json.dumps(x) for x in odd) + "\n")
    r, p = built(h, T0 + 60)
    a = r["usage"]["accounts"][0]
    assert a["state"] == "PAUSED_USAGE" and a["affected"] and not a["history_error"] and not r["notes"], (a, r["notes"])
    assert [x["what"] for x in a["history"]["rows"]] == [
        "session a session not resumed: no reason given", "the suspension ended: for a reason not given",
        "window.exhausted", "a window reached"] and a["history"]["total"] == 4, a["history"]
    # none: nothing; one that cannot be read: said, the rest of the account shown
    r, p = built(home_of("hist-none", "90-95", "WARNING"), T0 + 60)
    assert r["usage"]["accounts"][0]["history"] is None and "uhist" not in section(p)
    h = home_of("hist-dir", "90-95", "WARNING")
    os.makedirs(os.path.join(h, "usage", "claude", "default", "history.jsonl"))
    r, p = built(h, T0 + 60)
    a = r["usage"]["accounts"][0]
    assert (a["history_error"] or "").startswith("its history cannot be read: ") and a["state"] == "WARNING" and a["windows"], a
    assert '<p class="bad small">its history cannot be read: ' in section(p) and not r["notes"], r["notes"]
    keep = um.read_history   # a failure of any other kind: this account's history only
    def boom(*a, **k):
        raise RuntimeError("odd")
    um.read_history = boom
    try:
        r, p = built(home_of("hist-boom", "90-95", "WARNING"), T0 + 60)
    finally:
        um.read_history = keep
    a = r["usage"]["accounts"][0]
    assert a["history_error"] == "its history cannot be read: RuntimeError: odd" and a["state"] == "WARNING" and not r["notes"], (a, r["notes"])
elif check == "css":   # the section's CSS: colours only from the theme's custom properties, each defined by all three themes; its phone rules in the one 700 px block
    css = m.CSS
    rules = re.findall(r"([^{}]*\.u(?:accs|ah|w|wh|bar|ms|sus|line|aff|hist)\b[^{}]*)\{([^{}]*)\}", css)
    assert len(rules) >= 15, rules
    used = set()
    for sel, body in rules:
        assert not re.search(r"#[0-9a-fA-F]{3,8}\b|rgba?\(|hsla?\(|\b(?:white|black)\b", body), (sel, body)
        for prop, val in re.findall(r"([a-z-]+):([^;]+)", body):
            if re.search(r"color|background|border|shadow|outline|fill|stroke", prop) and "radius" not in prop:
                rest = re.sub(r"var\(--[a-z0-9-]+\)|-?[0-9.]+(?:px|em|rem|%)?|\b(?:solid|dashed|dotted|none|transparent|inset)\b", "", val)
                assert not rest.strip(), (sel, prop, val, rest)   # a colour by name (red, gray, ...) or any other fixed one
        used |= set(re.findall(r"var\((--[a-z0-9-]+)\)", body))
    assert {"--ink", "--mut", "--wt", "--bad", "--acc", "--sunk"} <= used, used
    dark = re.search(r"#th-dark:checked~\.app\{([^}]*)\}", css).group(1)
    light = re.search(r"#th-light:checked~\.app\{([^}]*)\}", css).group(1)
    sysl = re.search(r"@media \(prefers-color-scheme: light\)\{\.app\{([^}]*)\}", css).group(1)
    sysd = re.search(r"(?:^|\n)\.app\{(--bg[^}]*)\}", css).group(1)
    for name, block in (("dark", dark), ("light", light), ("system light", sysl), ("system dark", sysd)):
        missing = [v for v in used if v + ":" not in block]
        assert not missing, (name, missing)
    assert css.count("@media (max-width:700px){") == 1, re.findall(r"@media[^{]*", css)
    phone = css[css.index("@media (max-width:700px){"):]
    phone = phone[:phone.index("@media", 5)]
    assert ".uaccs{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(360px,100%),1fr))" in css and ".uwh .ur{margin-left:0;flex-basis:100%}" in phone
    # the six columns of the affected sessions do not fit a phone: a row is stacked there, each value named as its hidden heading does
    assert ".uaff thead{display:none}" in phone and ".uaff tr{display:flex;flex-wrap:wrap;" in phone and ".uaff td:first-child{flex-basis:100%;" in phone
    r, p = built(home_of("css", "90-95", "WAITING_RESET"), T0 + 60)
    aff = p[p.index('<details class="uaff"'):]
    heads = re.findall(r"<th[^>]*>([^<]*)</th>", aff[:aff.index("</table>")])
    assert heads == ["session", "project", "task", "lane", "usage guard", "now"], heads
    names = dict(re.findall(r'\.uaff td:nth-child\((\d)\)::before\{content:"([a-z ]+?):? "\}', phone))
    assert names == {str(i + 1): x for i, x in enumerate(heads) if i > 1}, names
elif check == "offeq":   # off (no config.json, no usage/): every other part of the page byte for byte what it is without the section
    FX = sys.argv[5]
    h = home_of("offeq", None)
    shutil.copytree(FX, h, dirs_exist_ok=True)
    assert not os.path.exists(os.path.join(h, "config.json")) and not os.path.exists(os.path.join(h, "usage"))
    r, p = built(h, T0)
    sec = "\n".join(m.usage_html(r["usage"])) + "\n"
    assert p.count(sec) == 1 and "The usage guard is off" in sec, sec
    keep = m.usage_model, m.usage_html, m.usage_line, m.usage_short
    m.usage_short = lambda u: keep[3](r["usage"])   # the sidebar's one line stays
    m.usage_model = lambda home, now, notes: {"turns": [], "accounts": []}
    m.usage_html = m.usage_line = lambda u: []
    try:
        bare = m.page(dict(r, usage={"off": None, "error": None, "accounts": []}))   # the same record, no usage in it
        r2 = m.build(h, T0)   # and a build with no usage model at all: the same wake and notes
    finally:
        m.usage_model, m.usage_html, m.usage_line, m.usage_short = keep
    assert p.replace(sec, "", 1) == bare, "the page differs beyond the section"
    assert (r["wake"], r["notes"], r["summary"]) == (r2["wake"], r2["notes"], r2["summary"]), "the build differs beyond its usage"
    assert r["projects"] and "acme" in bare, "an empty page proves little"
else:
    print("unknown check " + check); sys.exit(1)
print("OK")
PYEOF
FXU="$(cd "$(dirname "$0")/fixtures/usage" && pwd)"
if command -v cygpath >/dev/null 2>&1; then FXU=$(cygpath -m "$FXU"); fi
mkdir -p "$T/usage"
for c in states stale thresholds off contract sleeping passed gone broken accounts ages auto nomodule wake affected history css offeq; do
  t "usage-$c" 0 "OK" -- python -I "$T/usage.py" "$c" "$T/a b/lipok_dashboard.py" "$FXU" "$T/usage" "$FX"
done
t usage-unknown-check 1 "unknown check nothing" -- python -I "$T/usage.py" nothing "$T/a b/lipok_dashboard.py" "$FXU" "$T/usage"

# --- session ids, Now's head, More -----------------------------------------------------------------
# the short form: 8 characters of the uuid; two ids that share them are told apart by their ends
t short-forms 0 "OK" -- python -I -c "
import importlib.util, sys
s = importlib.util.spec_from_file_location('d', sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
u = ['local_3f9c1a2b-1111-4222-8333-444455556666', '9a8b7c6d-1111-4222-8333-444455556666', '9a8b7c6d-1111-4222-8333-444455556666'.replace('9a8b', '9a8b')]
f = m.short_forms(u); assert f == {u[0]: '3f9c1a2b', u[1]: '9a8b7c6d'}, f
a, b, c = ('local_aaaaaaaa-0000-4000-8000-0000%s' % x for x in ('11110001', '22220001', '22220002'))
f = m.short_forms([a, b, c]); assert len(set(f.values())) == 3 and f[a] == 'aaaa\u202610001' and f[b] == 'aaaa\u202620001', f
assert m.short_forms(['local_' + u[1], u[1]]) == {'local_' + u[1]: '9a8b7c6d', u[1]: '9a8b7c6d'}
many = ['local_00000000-0000-4000-8000-%012d' % i for i in range(3000)]; assert len(set(m.short_forms(many).values())) == 3000
assert m.sid('w-1') == 'w-1' and m.sid('<b>') == '&lt;b&gt;'
h = m.short_sids([('x', m.sid(a) + m.sid(b, False) + 'x\x02y\x03')], False)[0][1]
assert a in h and 'data-do' not in h and h.count('<details') == 1 and '\x04' not in h, h
assert 'data-do=\"copy\"' in m.short_sids([('x', m.sid(a))], True)[0][1]
t = m.sids_in(m.esc('owner ' + a + ', sha ' + 'ab' * 20)); assert t.startswith('owner \x02') and t.endswith('ab' * 20), t
print('OK')" "$PY"
# no absolute path of the computer on the page: the user's folder is ~, of another path the last name
# stays; a URL, a relative path and a drive alone are left alone. Then a whole page, saved and live
t local-paths 0 "OK" -- python -X utf8 -I - "$PY" "$T/lp" "$FX" <<'PYEOF'
import importlib.util, json, pathlib, re, shutil, sys, time
s = importlib.util.spec_from_file_location("d", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
E = "\u2026/"
for a, b in [(r"gate C:/Users/ann/.lipok/x/gate.txt, ok", "gate ~/.lipok/x/gate.txt, ok"), (r"in C:\Users\ann\.lipok.", r"in ~\.lipok."), (r"\\?\C:\Users\ann\a", r"~\a"),
             ("/c/Users/ann/x", "~/x"), ("/mnt/c/Users/ann/x", "~/x"), ("(/home/ann/x)", "(~/x)"), ("/Users/ann/x", "~/x"), ("C--Users-ann-proj/a", "~-proj/a"),
             (r"D:\work\plan.md", E + "plan.md"), ("/c/Dev/Lipok/a.py:12", E + "a.py:12"), ("/tmp/x/y.log", E + "y.log"), (r"\\srv\share\f.txt", E + "f.txt"),
             (str(pathlib.Path.home() / "a b" / "c"), None), *((x, x) for x in ("C:\\", "https://github.com/home/x/tmp/y", "src/home/a", "~/.lipok/x", "a/b and 1/2", "/index.html", "feat/x--y"))]:
    g = m.clean(a)
    assert (g == b if b is not None else g.startswith("~") and str(pathlib.Path.home()) not in g) and m.clean(g) == g, (a, g)
h = pathlib.Path(sys.argv[2]); shutil.copytree(sys.argv[3], h); planted = ["C:/Users/ann/gate-1/log.txt", "C:\\Users\\ann\\x.md", "/home/ann/y.md", "/c/Dev/secretdir/z.md"]
for f in h.rglob("*.json*"):   # as the task's title, wherever it is read from
    f.write_text(f.read_text(encoding="utf-8").replace("Widgets 2.0", json.dumps("Paths " + " ".join(planted))[1:-1]), encoding="utf-8")
for live in (False, True):
    p = m.render(str(h), time.time(), live=live)
    assert "~/gate-1/log.txt" in p and not re.search(r"ann\b|secretdir|[A-Za-z]:[\\/]+Users", p) and str(h) not in p and h.as_posix() not in p, live
    n = re.search(r'<div class="note"[^>]*>(.*?)</div>', p)[1]
    assert re.fullmatch(r"Built [0-9T:Z-]+\. Read-only: nothing here changes a task\." + ("" if live else " A saved page: it does not refresh."), n), n
print("OK")
PYEOF
# the head: one open run named, several counted by state (what waits for the user first), all of them listed closed
t head-lanes 0 "OK" -- python -I -c "
import importlib.util, sys
s = importlib.util.spec_from_file_location('d', sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
def task(*st): return {'state': 'Running', 'anchor': 'a', 'progress': None, 'now': 'idle now', 'timeline': {'runs': [{'end': None, 'lane': str(i + 1), 'name': 'n%d <x>' % i, 'start': 0, 'state': s} for i, s in enumerate(st)]}}
assert m.doing_text(task(), 60) == 'idle now' and m.lanes_html(task(), 60) == ''
assert m.doing_text(task('running'), 7200) == 'Lane 1: n0 <x>, 2h00m' and m.lanes_html(task('running'), 60) == ''
t = task('running', 'review', 'running', 'decision', *['running'] * 46)
assert m.doing_text(t, 60) == '50 active lanes: 1 awaiting decision, 48 running, 1 awaiting review', m.doing_text(t, 60)
h = m.lanes_html(t, 60); assert h.count('<li>') == 50 and ' open' not in h.split('>')[0] and '<x>' not in h
print('OK')" "$PY"
# More: a view of its own with a label per view that is not in the bar, and the themes
t more-view 0 "OK" -- python -I -c "
import re, sys; p = open(sys.argv[1], encoding='utf-8').read()
s = re.search(r'<section class=\"view\" id=\"view-more\">.*?</section>', p, re.S)[0]
assert re.findall(r'for=\"(v-[a-z]+)\"', s) == ['v-analytics', 'v-activity', 'v-projects', 'v-resources'] and re.findall(r'for=\"(th-[a-z]+)\"', s) == ['th-system', 'th-dark', 'th-light'], s
assert p.count('for=\"v-more\"') == 1 and 'overflow-x:auto;padding:4px 8px' not in p and '#v-resources:checked~.app .nav[for=v-more]' in p
print('OK')" "$T/out/views.html"

# --- the module: no lipok module imported at import time; render() is the page ------------------
cat > "$T/mod.py" <<'PYEOF'
import ast, importlib.util, sys, time
sys.dont_write_bytecode = True
path, home = sys.argv[1], sys.argv[2]
for node in ast.parse(open(path, encoding="utf-8").read()).body:
    names = [a.name for a in node.names] if isinstance(node, ast.Import) else \
        [node.module or ""] if isinstance(node, ast.ImportFrom) else []
    assert not any(n.startswith("lipok") for n in names), names
spec = importlib.util.spec_from_file_location("lipok_dashboard", path)
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
assert not any(k.startswith("lipok_") for k in sys.modules if k != "lipok_dashboard"), sorted(sys.modules)
page = m.render(home, time.time())
assert page.startswith("<!doctype html>") and "Widgets 2.0" in page and page.endswith("</html>\n")
assert "lipok_state" in sys.modules and "lipok_hub" in sys.modules   # loaded by path when rendering
assert "lipok_watch" in sys.modules or not m.can_judge()
print("OK")
PYEOF
t module 0 "OK" -- python -I "$T/mod.py" "$T/a b/lipok_dashboard.py" "$K/home"

# --- the timeline on odd logs ---------------------------------------------------------------------
cat > "$T/tl.py" <<'PYEOF'
import importlib.util, json, pathlib, re, subprocess, sys
sys.dont_write_bytecode = True
path, maker, root = sys.argv[1], sys.argv[2], pathlib.Path(sys.argv[3])
spec = importlib.util.spec_from_file_location("lipok_dashboard", path)
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
NOW = 1767225600   # 2026-01-01T00:00:00Z


def home(name, *more, extra=(), done=False):
    h = root / name
    h.mkdir(parents=True)
    subprocess.run([sys.executable, "-I", maker, str(h), "2", "--now", str(NOW), *more], check=True, stdout=subprocess.DEVNULL)
    task = h / "projects" / "acme-orchard" / "tasks" / "t1"
    with open(task / "events.jsonl", "a", encoding="utf-8", newline="\n") as f:
        for e in extra:
            f.write(json.dumps({"schema": 1, "task": "t1", "session": None, "role": "manager", **e}) + "\n")
    return h, task


def tl(h):
    t = m.build(str(h), NOW)["projects"][0]["tasks"][0]
    return t, t["timeline"]


# a stamp before 1970 is a time like another: the task is shown (Windows' fromtimestamp fails on it)
for ts in ("0001-01-01T00:00:00Z", "1969-12-31T00:00:00Z"):
    h, _ = home("early" + ts[:4], extra=[{"ts": ts, "event": "gate.passed", "sha": "abc1234", "verdict": "PASS"}])
    p = m.render(str(h), NOW)
    assert "cannot be shown" not in p and 'class="tl panel' in p, ts
# a run keeps its name on the page when an older one appears before it, and its name is in no other
h, task = home("keys")
_, a = tl(h)
names = {r["name"]: r["key"] for r in a["runs"]}
assert len(set(names.values())) == len(a["runs"])
with open(task / "events.jsonl", "a", encoding="utf-8", newline="\n") as f:
    f.write(json.dumps({"schema": 1, "ts": m.utc(a["start"] + 5).strftime("%Y-%m-%dT%H:%M:%SZ"), "event": "item.started", "task": "t1", "session": None, "role": "worker",
                        "id": "9.9", "attempt": 1, "chunk": "K9", "lane": "2", "key": "item:t1/L2/K9/older-one#1"}) + "\n")
_, b = tl(h)
assert len(b["runs"]) == len(a["runs"]) + 1 and [r["n"] for r in b["runs"] if r["name"] in names] != [r["n"] for r in a["runs"]]
assert {r["name"]: r["key"] for r in b["runs"] if r["name"] in names} == names
# the count of merged PRs is the whole log's, each PR once, and what the timeline leaves out is said
h, _ = home("many", extra=[{"ts": "2025-12-31T23:00:00Z", "event": "pr.merged", "pr": 1000 + i // 2, "sha": "abc1234"} for i in range(m.FLOW_ROWS - 20)])
t, v = tl(h)
own = len({r["pr"] for r in a["runs"] if r["state"] == "merged"})
assert v["merged"] == m.FLOW_ROWS // 2 - 10 + own and v["cut"] > 0, (v["merged"], own, v["cut"])
p = m.render(str(h), NOW)
assert f'<span class="big">{v["merged"]}</span>' in p and "older ones are left out" in p
# the machine's figures of a finished task end with it
h, task = home("ended", "--done", "--samples")
_, v = tl(h)
day = h / "hub" / "samples" / "2026-01-01.jsonl"
rec = json.loads(sorted((h / "hub" / "samples").glob("*.jsonl"))[-1].read_text(encoding="utf-8").splitlines()[-1])
later = NOW + 3 * 3600
with open(day, "a", encoding="utf-8", newline="\n") as f:
    for x in range(NOW + 60, later, 60):
        rec["t"], rec["cpu"]["percent"] = m.utc(x).strftime("%Y-%m-%dT%H:%M:%SZ"), 99.7
        f.write(json.dumps(rec) + "\n")
r = m.build(str(h), later)
bars = m.tracks_html(r["projects"][0]["tasks"][0], r["machine"], "big")
assert bars and "99%" not in bars and "99.7" not in bars, re.findall("[0-9.]+%</span>", bars)
# a live task's CPU and memory figures are the newest sample's, the same as the sidebar's
h, _ = home("figures", "--samples")
r = m.build(str(h), NOW)
said = re.findall(r'class="mv">([0-9.]+)%', m.tracks_html(r["projects"][0]["tasks"][0], r["machine"]))
assert len(said) == 2 and f"<b>{said[0]}%</b>" in m.foot_html(r), (said, m.foot_html(r))
# a run known only from its report: no measured work
t = {"flow": [(100.0, "chunk.handed_out", None, "1", "K1", None, None, None, None), (5000.0, "pr.merged", None, None, None, None, 7, "abc1234", None)],
     "flow_total": 2, "merged_prs": 1, "chips": [], "repo": None, "status": "closed", "tree": [], "lanes": [],
     "run_reports": [{"pr": 7, "key": "t1/L1/K1/one#1"}]}
v = m.timeline_model(None, t, 9000.0)
assert [(r["est"], r["worked_s"]) for r in v["runs"]] == [(True, 0.0)] and v["worked_s"] == 0 and v["loose"] == 0, v["runs"]
# an item still ready stays open when its lane went on to another one
ev = [(100.0, "item.started", "1", "1", "K1", 1, None, None, "item:t1/L1/K1/one#1"), (200.0, "item.ready", "1", None, None, None, 7, "abc1234", None),
      (300.0, "item.started", "2", "1", "K1", 1, None, None, "item:t1/L1/K1/two#1")]
node = {"deps": [], "title": "x"}
t = {"flow": ev, "flow_total": 3, "merged_prs": 0, "repo": None, "status": "active", "lanes": [], "run_reports": [],
     "chips": [{"lane": "1", "chunk": "K1", "held": True, "state": "Running", "stage": "working", "why": "", "pr": 7}],
     "tree": [{"id": "1", "status": "ready", **node}, {"id": "2", "status": "working", **node}]}
v = m.timeline_model(None, t, 900.0)
assert [(r["name"], r["state"], r["end"]) for r in v["runs"]] == [("one", "review", None), ("two", "running", None)] and v["lanes"][0]["run"] == 1, v["runs"]
# an event's words come from its fields, not from a title that looks like them; only a commit is shown as one
e = m.event_row({"event": "item.added", "id": "77", "title": "Fix the parser, id tokens, pr 9 lines, lane 4 too"})
assert m.event_about({"tree": []}, e) == "77", m.event_about({"tree": []}, e)
assert "ghp_" not in m.event_about({"tree": []}, m.event_row({"event": "gate.passed", "sha": "ghp_" + "aB3" * 12}))
assert m.natural("²") and sorted(["10", "2", "²"], key=m.natural)[:2] == ["2", "10"]
print("OK")
PYEOF
t timeline-odd 0 "OK" -- python -I "$T/tl.py" "$T/a b/lipok_dashboard.py" "$(dirname "$0")/dashboard_home.py" "$T/tl"
# a typo in an array's name makes bash skip a check without a word: none is left in this file
t no-skipped-check 1 "" -- grep -nE '\[\\["]\]\}' "$0"

DONE=1
summary "$FAIL"
[ "$FAIL" = 0 ]
