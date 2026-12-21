#!/usr/bin/env bash
# The installers and lipok-guard, the Claude Code mod they copy beside the two skills. Checked: it
# goes in last and comes out first; no half-copied mod ever lies where Claude Code would load it;
# what appears at a skill's place during an update is left alone; what a killed run left is named and
# kept; a folder of that name that is not Lipok's stops every command before it changes anything; an
# uninstall that is refused leaves the skill whole; the doctor's lines on the engine and the mod
# only warn; the user's settings and Lipok's own files stay as they were.
. "$(dirname "$0")/../lib.sh"
W="$CASE_DIR/w"; mkdir -p "$W"
export CLAUDE_SKILLS_DIR="$CASE_DIR/default-skills"   # a check that forgets its target lands here
unset CLAUDE_CODE_PLUGIN_DIRS
P="$W/pkg"; mkpkg "$P"
GUARD_MARK=.claude-plugin/plugin.json
unix() { if command -v cygpath >/dev/null 2>&1; then cygpath -u "$1"; else echo "$1"; fi; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else echo "$1"; fi; }
whole() { diff -r "$P/skills/$1" "$2/$1"; }                 # the file list may grow: whole trees only
all_whole() { whole lipok "$1" && whole lipok-task "$1" && whole lipok-guard "$1"; }
older() { # older <dir>: an older copy of all three folders
  local s; mkdir -p "$1"
  for s in lipok lipok-task lipok-guard; do mkdir -p "$1/$s/sub"; echo "old $s" > "$1/$s/sub/old-file"; done
  echo old > "$1/lipok/SKILL.md"; echo old > "$1/lipok-task/SKILL.md"
  mkdir "$1/lipok-guard/.claude-plugin"; echo '{"name":"lipok-guard"}' > "$1/lipok-guard/$GUARD_MARK"
}
order() { sed -n "s/^$1 .*[\\\\/]\\(lipok[a-z-]*\\)\$/\\1/p" | xargs; }
# mods <dir>: the folders Claude Code would take for a mod: directly in the skills folder, dots too
mods() { (cd "$1" && ls -d ./*/.claude-plugin ./.[!.]*/.claude-plugin 2>/dev/null | cut -d/ -f2 | xargs); }

# --- in, over an older one, and out -------------------------------------------------------------
for way in node sh; do
  D="$W/new-$way"
  out=$("do_$way" "$P" "$D" 2>&1 | tr -d '\r')
  eq "new-$way-order" "lipok lipok-task lipok-guard" "$(printf '%s\n' "$out" | order installed)"
  t "new-$way-whole" 0 "" -- all_whole "$D"
  eq "new-$way-only" "lipok lipok-guard lipok-task" "$(ls -A "$D" | LC_ALL=C sort | xargs)"
  t "new-$way-restart" 0 "after a restart, or after /reload-plugins" -- printf '%s\n' "$out"
  t "new-$way-by-itself" 0 "may take an updated copy by itself" -- printf '%s\n' "$out"
  t "new-$way-off" 0 "holds nothing back until the usage guard is turned on" -- printf '%s\n' "$out"
  eq "new-$way-no-not-installed" 0 "$(printf '%s\n' "$out" | grep -c 'mod is not installed')"
  D="$W/update-$way"; older "$D"; mkdir "$D/other"; echo other > "$D/other/SKILL.md"
  t "update-$way" 0 "installed" -- "do_$way" "$P" "$D"
  t "update-$way-whole" 0 "" -- all_whole "$D"
  eq "update-$way-only" "lipok lipok-guard lipok-task other" "$(ls -A "$D" | LC_ALL=C sort | xargs)"
done
out=$(do_un "$P" "$W/update-node" 2>&1 | tr -d '\r')
eq un-order "lipok-guard lipok-task lipok" "$(printf '%s\n' "$out" | order removed)"
eq un-only other "$(ls -A "$W/update-node")"
t un-restart 0 "Sessions that are already open may still run lipok-guard" -- printf '%s\n' "$out"
t un-again 0 "not installed" -- do_un "$P" "$W/update-node"
t un-no-folder 0 "not installed" -- do_un "$P" "$W/none"
t un-no-folder-made 0 "" -- gone "$W/none"

# the place of the mod is a link: the link goes, the folder behind it stays
for way in node sh un; do
  D="$W/link-$way"; mkdir -p "$D" "$W/mine-$way"; echo mine > "$W/mine-$way/file"; link "$W/mine-$way" "$D/lipok-guard"
  t "link-$way" 0 "the link" -- "do_$way" "$P" "$D"
  eq "link-$way-kept" mine "$(cat "$W/mine-$way/file")"
  t "link-$way-not-a-link" 1 "" -- is_link "$D/lipok-guard"
done

# a package without one of the marks: nothing is copied, not even the skills that are whole
for m in lipok-guard/$GUARD_MARK lipok-task/SKILL.md; do
  B="$W/no-mark-${m%%/*}"; mkpkg "$B"; rm "$B/skills/$m"
  for way in node sh; do
    D="$W/no-mark-${m%%/*}-$way"; older "$D"; before=$(sum "$D")
    t "no-mark-${m%%/*}-$way" 1 "missing" -- "do_$way" "$B" "$D"
    eq "no-mark-${m%%/*}-$way-untouched" "$before" "$(sum "$D")"
  done
done

# --- a lipok-guard that is not ours --------------------------------------------------------------
# One table for both installers: <name>|<ours or not>|<the manifest, as printf writes it>. Not ours stops
# them before anything changes; the older skills beside it stay too.
G='"name":"lipok-guard"'
while IFS='|' read -r n whose text; do
  printf "$text" > "$W/manifest"
  for way in node sh; do
    D="$W/table-$n-$way"; older "$D"; cp "$W/manifest" "$D/lipok-guard/$GUARD_MARK"; before=$(sum "$D")
    if [ "$whose" = ours ]; then t "table-$n-$way" 0 "installed" -- "do_$way" "$P" "$D"
    else
      t "table-$n-$way" 1 "nothing was changed: " -- "do_$way" "$P" "$D"
      eq "table-$n-$way-kept" "$before" "$(sum "$D")"
    fi
  done
done <<T
one-line|ours|{$G}
no-line-end|ours|{ "name" : "lipok-guard" , "description" : "x" }
crlf|ours|{\r\n  "name": "lipok-guard",\r\n  "description": "x"\r\n}\r\n
tabs|ours|{\n\t"name"\t:\n\t"lipok-guard"\n}\n
bom|ours|\357\273\277{\n  $G\n}\n
last-key|ours|{"version":"1.0","author":{"name":"me","tags":[1,-2.5e+3,[],{}]},"on":true,$G}
text|ours|{"description":"a \\\\"name\\\\": \\\\"mine\\\\" } ] \\\\\\\\ \\\\u2014 \303\251",$G}
twice-last|ours|{"name":"mine",$G}
twice-first|not|{$G,"name":"mine"}
another|not|{"name":"mine"}
longer|not|{"name":"lipok-guard-mine"}
letter-case|not|{"name":"Lipok-Guard"}
key-case|not|{"Name":"lipok-guard"}
nested|not|{"author":{$G}}
nested-too|not|{"name":"mine","author":{$G}}
nested-after|not|{"author":{$G},"name":"mine"}
nested-list|not|{"name":"mine","authors":[{$G}]}
in-text|not|{"name":"mine","description":"{ \\\\"name\\\\":\\\\"lipok-guard\\\\" }"}
as-value|not|{"x":"name","lipok-guard":"name"}
name-list|not|{"name":["lipok-guard"]}
name-null|not|{"name":null}
list|not|[{$G}]
only-text|not|"lipok-guard"
null|not|null
empty|not|
cut|not|{$G
after-it|not|{$G} x
two|not|{$G}{"a":1}
comma|not|{$G,}
no-comma|not|{$G "a":1}
no-colon|not|{"name" "lipok-guard"}
split-value|not|{$G,"a":1 2}
number|not|{$G,"a":01}
word|not|{$G,"a":V}
comment|not|{$G} // mine
quotes|not|{'name':'lipok-guard'}
quotes-odd|not|{"a"name"b":1,$G}
raw-line-end|not|{$G,"a":"x\ny"}
bad-escape|not|{$G,"a":"\\\\x"}
control|not|{$G,"a":"\001"}
marks|not|{\005:\006}
no-braces|not|$G
letters-as-codes-last|not|{"name":"mine","n\\\\u0061me":"lipok-guard"}
utf-16|not|{\000"\000n\000a\000m\000e\000"\000:\000"\000l\000i\000p\000o\000k\000-\000g\000u\000a\000r\000d\000"\000}\000
letters-as-codes|not|{$G,"n\\\\u0061me":"mine"}
T

for way in node sh un; do
  D="$W/no-manifest-$way"; older "$D"; rm -r "$D/lipok-guard/.claude-plugin"; before=$(sum "$D")   # another's, or a damaged copy
  t "no-manifest-$way" 1 "is not Lipok's mod: it has no .claude-plugin/plugin.json. Move it out" -- "do_$way" "$P" "$D"
  eq "no-manifest-$way-kept" "$before" "$(sum "$D")"
  D="$W/other-name-$way"; older "$D"; echo '{"name":"mine"}' > "$D/lipok-guard/$GUARD_MARK"; before=$(sum "$D")
  t "other-name-$way" 1 "/plugin.json cannot be read, or its name there is not lipok-guard. Move it out" -- "do_$way" "$P" "$D"
  t "other-name-$way-why" 1 "it may be a damaged copy of the mod), then run the command again" -- "do_$way" "$P" "$D"
  eq "other-name-$way-kept" "$before" "$(sum "$D")"
  D="$W/manifest-dir-$way"; older "$D"; rm "$D/lipok-guard/$GUARD_MARK"; mkdir "$D/lipok-guard/$GUARD_MARK"; before=$(sum "$D")
  t "manifest-dir-$way" 1 "cannot be read" -- "do_$way" "$P" "$D"
  eq "manifest-dir-$way-kept" "$before" "$(sum "$D")"
  D="$W/a-file-$way"; mkdir -p "$D"; echo mine > "$D/lipok-guard"   # and no other skill: none is made
  t "a-file-$way" 1 "is not Lipok's mod" -- "do_$way" "$P" "$D"
  eq "a-file-$way-kept" "lipok-guard mine" "$(ls -A "$D") $(cat "$D/lipok-guard")"
  D="$W/link-other-$way"; mkdir -p "$D"; before=$(sum "$W/other-name-$way"); link "$W/other-name-$way/lipok-guard" "$D/lipok-guard"   # a link goes, whatever it names
  t "link-other-$way" 0 "the link" -- "do_$way" "$P" "$D"
  eq "link-other-$way-kept" "$before" "$(sum "$W/other-name-$way")"
done

# --- steps made to go wrong ---------------------------------------------------------------------
# Stand-ins for cp and mv on PATH, and the same for three calls of Node's fs. BREAK is <what>:<folder>:
# `copy` stops the copy of the new one half-way, `aside` and `in` refuse that rename, `kill` ends the
# run when the old one was moved aside, `term` asks it to end then, `appears` puts a folder at the place then, `empty` an empty
# one, `late` right before the new one moves in, `file` a file then, `back` refuses the new one and
# puts the folder there right before the old one goes back, `no-delete` keeps the old copy,
# `swap` writes another name into the mod's manifest after the first check, `exdev` is a disk that cannot rename the folder. With SEEN set, every step adds the mods in $AT.
mkdir -p "$W/fail"
cat > "$W/fail/both.sh" <<'S'
seen() { [ -z "${SEEN:-}" ] || (cd "$AT" && ls -d ./*/.claude-plugin ./.[!.]*/.claude-plugin 2>/dev/null | cut -d/ -f2) >> "$SEEN"; }
what=${BREAK%%:*}; name=${BREAK#*:}
S
cat > "$W/fail/cp" <<'S'
#!/bin/sh
. "${0%/*}/both.sh"
case "$what:$3" in "copy:"*"/.$name.installing-"*) mkdir "$3"; /bin/cp -R "$2/.claude-plugin" "$3/"; seen; exit 1 ;; esac
case "$what:$3" in "swap:"*"/.lipok.installing-"*) echo '{"name":"mine"}' > "$AT/lipok-guard/.claude-plugin/plugin.json" ;; esac
/bin/cp "$@"; rc=$?; seen; exit $rc
S
cat > "$W/fail/mv" <<'S'
#!/bin/sh
. "${0%/*}/both.sh"
theirs() { mkdir "$1"; echo theirs > "$1/theirs"; }
case "$what:$1:$2" in
  aside:*:*"/.$name.old-"*|in:*"/.$name.installing-"*:*) echo "mv: refused" >&2; exit 1 ;;
  term:*:*"/.$name.old-"*) /bin/mv "$@"; kill -TERM "$PPID"; exit ;;
  kill:*:*"/.$name.old-"*) /bin/mv "$@"; kill -9 "$PPID"; exit ;;
  appears:*:*"/.$name.old-"*) /bin/mv "$@" && theirs "$1"; exit ;;
  appears:*"/.$name.installing-"*:*) echo tried > "$2/tried" ;;   # the place is taken: not to be tried
  back:*"/.$name.installing-"*:*) exit 1 ;;
  back:*"/.$name.old-"*:*) theirs "$2" ;;
  empty:*:*"/.$name.old-"*) /bin/mv "$@" && mkdir "$1"; exit ;;
  late:*"/.$name.installing-"*:*) theirs "$2" ;;
  file:*"/.$name.installing-"*:*) echo theirs > "$2" ;;
esac
/bin/mv "$@"; rc=$?; seen; exit $rc
S
chmod +x "$W/fail/cp" "$W/fail/mv"
cat > "$W/fail/fs.cjs" <<'S'
const fs = require("fs"), path = require("path"), [what, name] = (process.env.BREAK || ":").split(":");
const { renameSync, cpSync, rmSync } = fs;
const no = (code) => { throw Object.assign(new Error(`${code}: refused`), { code }); };
const is = (p, kind) => path.basename(p).startsWith(`.${name}.${kind}-`);
const theirs = (p) => { fs.mkdirSync(p); fs.writeFileSync(path.join(p, "theirs"), "theirs\n"); };
const seen = () => {
  if (!process.env.SEEN) return;
  for (const n of fs.readdirSync(process.env.AT)) {
    if (fs.existsSync(path.join(process.env.AT, n, ".claude-plugin"))) fs.appendFileSync(process.env.SEEN, `${n}\n`);
  }
};
fs.cpSync = (a, b, o) => {
  if (what === "copy" && is(b, "installing")) { cpSync(path.join(a, ".claude-plugin"), path.join(b, ".claude-plugin"), o); seen(); no("EIO"); }
  if (what === "swap" && path.basename(b).startsWith(".lipok.installing-")) fs.writeFileSync(path.join(process.env.AT, "lipok-guard/.claude-plugin/plugin.json"), '{"name":"mine"}');
  cpSync(a, b, o); seen();
};
fs.renameSync = (a, b) => {
  if ((what === "aside" && is(b, "old")) || (what === "in" && is(a, "installing"))) no("EPERM");
  if (what === "exdev" && is(b, "old")) no("EXDEV");
  if (what === "late" && is(a, "installing")) theirs(b);
  if (what === "file" && is(a, "installing")) fs.writeFileSync(b, "theirs\n");
  if (what === "empty" && is(a, "installing")) fs.writeFileSync(path.join(b, "tried"), "");   // the place is taken
  renameSync(a, b); seen();
  if (what === "kill" && is(b, "old")) process.kill(process.pid, "SIGKILL");
  if (what === "appears" && is(b, "old")) theirs(a);
  if (what === "empty" && is(b, "old")) fs.mkdirSync(a);
};
fs.rmSync = (p, o) => {
  if (what === "no-delete" && is(p, "old")) no("EPERM");
  if (what === "exdev" && process.env.HALF && path.basename(p) === name) { rmSync(path.join(p, "sub"), o); no("EPERM"); }
  return rmSync(p, o);
};
S
FAILBIN=$(unix "$W/fail")
broken_node() { BREAK="$1" node -r "$W/fail/fs.cjs" "$2/bin/lipok.js" install --dir "$3"; }
broken_sh() { BREAK="$1" PATH="$FAILBIN:$PATH" CLAUDE_SKILLS_DIR="$3" bash "$2/install.sh"; }
broken_un() { BREAK="$1" node -r "$W/fail/fs.cjs" "$2/bin/lipok.js" uninstall --dir "$3"; }
leftover() { ls -d "$1"/.lipok-tmp-* 2>/dev/null; }

for way in node sh; do
  # nothing but lipok-guard is ever a mod in the skills folder, first install and update alike
  for n in first over; do
    D="$W/seen-$n-$way"; mkdir -p "$D"; [ "$n" = first ] || older "$D"
    AT="$D" SEEN="$W/seen-$n-$way.txt" t "seen-$n-$way" 0 "installed" -- "broken_$way" : "$P" "$D"
    eq "seen-$n-$way-only" lipok-guard "$(tr -d '\r' < "$W/seen-$n-$way.txt" | sort -u | xargs)"
  done
  for b in copy aside in; do   # it fails: the old mod is back, or there is none; the skills are named
    D="$W/$b-$way"; older "$D"; before=$(sum "$D/lipok-guard")
    AT="$D" SEEN="$W/$b-$way.txt" t "$b-$way" 1 "already updated: " -- "broken_$way" "$b:lipok-guard" "$P" "$D"
    eq "$b-$way-old" "$before" "$(sum "$D/lipok-guard")"
    eq "$b-$way-only" "lipok lipok-guard lipok-task" "$(ls -A "$D" | LC_ALL=C sort | xargs)"
    eq "$b-$way-seen" lipok-guard "$(tr -d '\r' < "$W/$b-$way.txt" | sort -u | xargs)"
    D="$W/$b-first-$way"; [ "$b" = aside ] || {
      t "$b-first-$way" 1 "already updated: " -- "broken_$way" "$b:lipok-guard" "$P" "$D"
      eq "$b-first-$way-none" "lipok lipok-task" "$(ls -A "$D" | LC_ALL=C sort | xargs)"; }
  done

  # the mod's folder becomes another's after the first check
  D="$W/swap-$way"; older "$D"
  AT="$D" t "swap-$way" 1 "is not Lipok's mod" -- "broken_$way" swap: "$P" "$D"
  eq "swap-$way-kept" "mine lipok lipok-guard lipok-task" \
    "$(sed 's/.*:"\(.*\)".*/\1/' "$D/lipok-guard/$GUARD_MARK") $(ls -A "$D" | LC_ALL=C sort | xargs)"
  eq "swap-$way-old-file" "old lipok-guard" "$(cat "$D/lipok-guard/sub/old-file")"

  # stopped part-way: what it did, what it did not get to, and that the install is to be run again
  for s in lipok lipok-task lipok-guard; do
    case "$s" in lipok) done_="" rest="lipok-task lipok-guard" ;; lipok-task) done_=lipok rest=lipok-guard ;; *) done_="lipok lipok-task" rest="" ;; esac
    D="$W/part-$s-$way"; older "$D"
    out=$("broken_$way" "in:$s" "$P" "$D" 2>&1 | tr -d '\r' | tr '\\' /)
    eq "part-$s-$way-done" "$done_" "$(sed -n 's/^already updated: //p' <<< "$out" | xargs -n 1 basename -a 2>/dev/null | xargs)"
    eq "part-$s-$way-rest" "$rest" "$(sed -n 's/^not tried: //p' <<< "$out" | xargs -n 1 basename -a 2>/dev/null | xargs)"
    t "part-$s-$way-again" 0 "run install again" -- printf '%s\n' "$out"
  done

  # something appears at the place: it stays as it is, and the old skill is kept and named
  for b in appears late; do for s in lipok lipok-guard; do
    n="$b-$s-$way"; D="$W/$n"; older "$D"; before=$(sum "$D/$s")
    t "$n" 1 "was left alone; the old skill is in " -- "broken_$way" "$b:$s" "$P" "$D"
    eq "$n-theirs" "theirs" "$(ls -A "$D/$s" | xargs)"
    eq "$n-old" "$before" "$(sum "$(leftover "$D")/".$s.old-*)"
    eq "$n-copy-gone" "" "$(ls -A "$(leftover "$D")" | grep installing)"
  done; done
  D="$W/empty-$way"; older "$D"; before=$(sum "$D/lipok")
  t "empty-$way" 1 "was left alone; the old skill is in " -- "broken_$way" empty:lipok "$P" "$D"
  eq "empty-$way-theirs" "" "$(ls -A "$D/lipok")"
  eq "empty-$way-old" "$before" "$(sum "$(leftover "$D")/".lipok.old-*)"
  D="$W/late-first-$way"   # there was no old skill: none is named
  out=$("broken_$way" late:lipok "$P" "$D" 2>&1); rc=$?
  eq "late-first-$way" 1 "$rc"
  eq "late-first-$way-said" 0 "$(printf '%s\n' "$out" | grep -c 'the old skill is in')"
  eq "late-first-$way-theirs" "lipok theirs" "$(ls -A "$D" "$D/lipok" | grep -v : | xargs)"

  # a run killed while the old skill is aside: named by the next commands, never deleted
  D="$W/kill-$way"; older "$D"; before=$(sum "$D/lipok-guard")
  "broken_$way" kill:lipok-guard "$P" "$D" >/dev/null 2>&1; rc=$?
  t "kill-$way-died" 1 "" -- test "$rc" = 0
  t "kill-$way-aside" 0 "" -- gone "$D/lipok-guard"
  eq "kill-$way-no-mod" "" "$(mods "$D")"
  L=$(basename "$(leftover "$D")")
  for next in node sh un; do
    t "kill-$way-$next" 0 "$L belongs to another run of this command" -- "do_$next" "$P" "$D"
    eq "kill-$way-$next-kept" "$before" "$(sum "$D/$L/".lipok-guard.old-*)"
    [ "$next" = un ] || t "kill-$way-$next-whole" 0 "" -- all_whole "$D"
  done
done
D="$W/file-sh"; older "$D"; before=$(sum "$D/lipok")   # Windows lets a rename replace a file in Node
t file-sh 1 "was left alone; the old skill is in " -- broken_sh file:lipok "$P" "$D"
eq file-sh-theirs theirs "$(cat "$D/lipok")"
eq file-sh-old "$before" "$(sum "$(leftover "$D")/".lipok.old-*)"

D="$W/term-sh"; older "$D"; before=$(sum "$D/lipok-guard")   # stopped by a signal it can hear: it says so
out=$(broken_sh term:lipok-guard "$P" "$D" 2>&1); rc=$?
t term-sh 1 "" -- test "$rc" = 0
t term-sh-said 0 "still holds copies of this run" -- printf '%s\n' "$out"
eq term-sh-kept "$before" "$(sum "$(leftover "$D")/".lipok-guard.old-*)"
D="$W/back-sh"; older "$D"; before=$(sum "$D/lipok")   # Node's rename never puts a folder inside another
t back-sh 1 "something else appeared at $(unix "$D")/lipok; the old skill is in " -- broken_sh back:lipok "$P" "$D"
eq back-sh-old "$before" "$(sum "$D"/lipok/.lipok.old-*)"

# what earlier versions left lies directly in the skills folder
for way in node sh un; do
  D="$W/earlier-$way"; mkdir -p "$D"
  for n in .lipok.old-11 .lipok-task.old-12 .lipok.installing-13 .lipok.old-11x .lipok-tmpfile; do mkdir "$D/$n"; echo "$n" > "$D/$n/file"; done
  mkdir "$D/.lipok-tmp-14"   # empty: nothing to look at
  out=$("do_$way" "$P" "$D" 2>&1 | tr -d '\r')
  eq "earlier-$way" ".lipok-task.old-12 .lipok.installing-13 .lipok.old-11" \
    "$(printf '%s\n' "$out" | sed -n 's/.*[\\/]\(\.lipok[^ ]*\) belongs to another run.*/\1/p' | LC_ALL=C sort | xargs)"
  eq "earlier-$way-kept" 5 "$(cat "$D"/.lipok*/file | grep -c lipok)"
done

# an empty folder of a killed run that had the same process id is not in the way
D="$W/same-pid"; older "$D"
t same-pid-sh 0 "installed" -- env CLAUDE_SKILLS_DIR="$D" bash -c 'mkdir "$1/.lipok-tmp-$$"; exec bash "$2/install.sh"' - "$D" "$P"
echo 'require("fs").mkdirSync(`${process.argv[4]}/.lipok-tmp-${process.pid}`);' > "$W/fail/same.cjs"
t same-pid-node 0 "installed" -- node -r "$W/fail/same.cjs" "$P/bin/lipok.js" install --dir "$D"
t same-pid-un 0 "removed" -- node -r "$W/fail/same.cjs" "$P/bin/lipok.js" uninstall --dir "$D"
eq same-pid-gone "" "$(ls -A "$D")"

# --- an uninstall that cannot finish ------------------------------------------------------------
D="$W/un-held"; older "$D"; before=$(sum "$D/lipok")
out=$(broken_un aside:lipok "$P" "$D" 2>&1 | tr '\\' /); eq un-held-rc 1 "$(broken_un aside:lipok "$P" "$D" >/dev/null 2>&1; echo $?)"
t un-held 0 "un-held/lipok: EPERM: refused; it is as it was. Is something in it open or running" -- printf '%s\n' "$out"
t un-held-hint 0 "run uninstall again" -- printf '%s\n' "$out"
t un-held-removed 0 "" -- grep -q "already removed: .*un-held/lipok-guard .*un-held/lipok-task" <<< "$out"
eq un-held-whole "$before" "$(sum "$D/lipok")"
eq un-held-only lipok "$(ls -A "$D")"
D="$W/un-no-delete"; older "$D"
t un-no-delete 0 "is no longer installed, but its files could not be deleted" -- broken_un no-delete:lipok-guard "$P" "$D"
eq un-no-delete-no-mod "" "$(mods "$D")"
D="$W/un-exdev"; older "$D"
t un-exdev 0 "removed" -- broken_un exdev:lipok "$P" "$D"
eq un-exdev-gone "" "$(ls -A "$D")"
D="$W/un-exdev-half"; older "$D"; before=$(sum "$D/lipok")
HALF=1 t un-exdev-half 1 "it is as it was. Is something in it" -- broken_un exdev:lipok "$P" "$D"
eq un-exdev-half-whole "$before" "$(sum "$D/lipok")"
eq un-exdev-half-only lipok "$(ls -A "$D")"

# a program whose current folder is inside the skill: Windows refuses to move the folder
if command -v cygpath >/dev/null 2>&1; then
  D="$W/cwd"; older "$D"; before=$(sum "$D/lipok"); all=$(ls -A "$D")
  bg "$W/cwd.out" -- bash -c 'cd "$1" && : > "$2" && exec sleep 120' - "$D/lipok/sub" "$W/cwd.in"
  t cwd-in 0 "" -- wait_for 30 test -e "$W/cwd.in"
  for way in node sh; do
    t "cwd-$way" 1 "lipok is as it was" -- "do_$way" "$P" "$D"
    eq "cwd-$way-whole" "$before$all" "$(sum "$D/lipok")$(ls -A "$D")"
  done
  t cwd-un 1 "a program's current folder in it? Stop that and run uninstall again" -- do_un "$P" "$D"
  eq cwd-un-whole "$before" "$(sum "$D/lipok")"
  eq cwd-un-only lipok "$(ls -A "$D")"
  end_bg
  t cwd-un-again 0 "removed" -- do_un "$P" "$D"
  eq cwd-un-again-gone "" "$(ls -A "$D")"
else skip cwd "a current folder does not stop a rename on this system"; fi

# --- the doctor ---------------------------------------------------------------------------------
# gh signed in, so that the exit code tells whether a line about the mod counts as a failure
cat > "$W/fail/gh.cjs" <<'S'
const cp = require("child_process"), real = cp.spawnSync;
cp.spawnSync = (cmd, ...rest) => (cmd === "gh" ? { status: 0, stdout: "gh version 9", stderr: "" } : real(cmd, ...rest));
S
doc() { node -r "$W/fail/gh.cjs" "$P/bin/lipok.js" doctor "$@"; }
claude_says() { # claude_says <text> [<exit code>]: the stand-in on PATH
  printf '#!/bin/sh\necho "%s"\nexit %s\n' "$1" "${2:-0}" > "$CASE_DIR/bin/claude"
  printf '@echo %s\r\n@exit /b %s\r\n' "$1" "${2:-0}" > "$CASE_DIR/bin/claude.cmd"
}
D="$W/new-node"
for v in 2.1.287 2.1.300 2.2.0 3.0.0; do
  claude_says "$v (Claude Code)"; t "engine-$v" 0 "claude $v, new enough" -- doc --dir "$D"
done
for v in 2.1.286 2.1.99 2.0.999 1.9.999; do
  claude_says "$v (Claude Code)"; t "engine-$v" 0 "claude $v is too old for the optional lipok-guard mod: the terminal needs 2.1.287" -- doc --dir "$D"
done
t engine-app 0 "The Desktop app has its own Claude Code" -- doc --dir "$D"
claude_says "nothing to say"; t engine-odd 0 "no version from the claude command" -- doc --dir "$D"
claude_says "2.1.300" 1; t engine-fails 0 "no version from the claude command" -- doc --dir "$D"
rest=""; IFS=: read -ra dirs <<< "$PATH"   # PATH without any claude
for d in "${dirs[@]}"; do
  if [ -e "$d/claude" ] || ls "$d"/claude.* >/dev/null 2>&1; then continue; fi
  rest="$rest${rest:+:}$d"
done
if (PATH="$rest"; command -v node && command -v git && command -v python) >/dev/null 2>&1; then
  PATH="$rest" t engine-none 0 "no version from the claude command" -- doc --dir "$D"
  PATH="$rest" t engine-none-app 0 "The Desktop app has its own Claude Code" -- doc --dir "$D"
else skip engine-none "claude lies in one folder with a program the check needs"; fi
claude_says "2.1.287 (Claude Code)"
if command -v cygpath >/dev/null 2>&1; then   # cmd.exe looks in the current folder before PATH
  mkdir -p "$W/planted"; printf '@echo 9.9.9\r\n' > "$W/planted/claude.cmd"
  planted() { # Windows does not tell the letter case of a variable apart, bash does
    (cd "$W/planted" && unset none $(compgen -e | grep -ix NoDefaultCurrentDirectoryInExePath) && doc --dir "$D")
  }
  t engine-planted 0 "claude 2.1.287, new enough" -- planted
else skip engine-planted "only Windows runs programs of the current folder"; fi

t mod-there 0 "lipok-guard mod in $(native "$D"); sessions that are already open load it after a restart, or after /reload-plugins typed in them" -- doc --dir "$D"
t mod-env 0 "lipok-guard mod in $(native "$D")" -- env CLAUDE_SKILLS_DIR="$D" node -r "$W/fail/gh.cjs" "$P/bin/lipok.js" doctor
t mod-none 0 "mod is not installed in $(native "$W/none")" -- doc --dir "$W/none"
t mod-none-made 0 "" -- gone "$W/none"
mkdir -p "$W/alone"; cp -R "$P/skills/lipok-guard" "$W/alone/"
t mod-alone 0 "is not whole, it lacks lipok/SKILL.md, lipok/scripts/lipok.py: run install again" -- doc --dir "$W/alone"
for f in $(cd "$P/skills" && find lipok-guard -type f ! -name plugin.json) lipok/SKILL.md lipok/scripts/lipok.py; do
  D2="$W/lacks-$(basename "$f")"; mkdir "$D2"; cp -R "$P/skills/lipok" "$P/skills/lipok-guard" "$D2/"; rm "$D2/$f"
  t "mod-lacks-$(basename "$f")" 0 "is not whole, it lacks $f: run install again" -- doc --dir "$D2"
done
# not ours: install would refuse it, so the advice is the same as there; behind a link install goes through
t mod-other 0 "is not Lipok's mod: its .claude-plugin/plugin.json cannot be read, or its name there is not lipok-guard. Move it out" -- doc --dir "$W/other-name-node"
t mod-no-manifest 0 "then run install again" -- doc --dir "$W/no-manifest-node"
eq mod-other-not-ok 0 "$(doc --dir "$W/other-name-node" 2>&1 | grep -c 'ok .*lipok-guard mod in')"
mkdir "$W/linked"; cp -R "$P/skills/lipok" "$W/linked/"; link "$W/other-name-node/lipok-guard" "$W/linked/lipok-guard"
t mod-linked-other 0 "is not whole, it lacks lipok-guard/.claude-plugin/plugin.json with the name lipok-guard, lipok-guard/" -- doc --dir "$W/linked"
# every file of the package's mod is named, in the order the system lists them
out_linked=$(doc --dir "$W/linked" 2>&1 | tr -d '\r'); n_unnamed=0
for f in $(cd "$P/skills" && find lipok-guard -type f ! -name plugin.json); do
  printf '%s' "$out_linked" | grep -qE -- "(lacks|,) $f(,|: run install again)" || n_unnamed=$((n_unnamed + 1))
done
eq mod-linked-files 0 "$n_unnamed"
t mod-linked-again 0 ": run install again" -- doc --dir "$W/linked"
mkdir "$W/linked-none"; link "$W/no-such-folder" "$W/linked-none/lipok-guard"   # the manifest is named once
eq mod-linked-none 1 "$(doc --dir "$W/linked-none" 2>&1 | grep -o 'plugin\.json' | wc -l | xargs)"
PB="$W/pkg-odd"; mkpkg "$PB"; echo x > "$PB/skills/lipok-guard/hooks/.stray"
t mod-stray 0 "ok    lipok-guard mod in" -- node -r "$W/fail/gh.cjs" "$PB/bin/lipok.js" doctor --dir "$D"
rm -r "$PB/skills/lipok-guard"; t mod-no-source 0 "was not checked" -- node -r "$W/fail/gh.cjs" "$PB/bin/lipok.js" doctor --dir "$D"
t doctor-dash 1 "--dir needs a folder" -- doc --dir

# CLAUDE_CODE_PLUGIN_DIRS with another copy of the mod
other="CLAUDE_CODE_PLUGIN_DIRS names another copy of lipok-guard"
said_other() { local out; out=$(CLAUDE_CODE_PLUGIN_DIRS="$1" doc --dir "$D" 2>&1); printf '%s\n' "$out" | grep -cF "$other"; }
sep=":"; command -v cygpath >/dev/null 2>&1 && sep=";"
mkdir -p "$W/not-ours/.claude-plugin" "$W/broken/.claude-plugin" "$HOME/dev"
echo '{"name":"another"}' > "$W/not-ours/$GUARD_MARK"; echo '{' > "$W/broken/$GUARD_MARK"
cp -R "$P/skills/lipok-guard" "$HOME/dev/"; link "$D/lipok-guard" "$W/to-installed"
eq dirs-other 1 "$(said_other "$(native "$W/alone/lipok-guard")")"
eq dirs-second 1 "$(said_other "$(native "$W/not-ours")$sep$(native "$W/broken")$sep$sep$(native "$W/alone/lipok-guard")")"
eq dirs-folder 1 "$(said_other "$(native "$W/alone")")"      # a folder of plugins
mkdir -p "$W/hidden"; cp -R "$P/skills/lipok-guard" "$W/hidden/.lipok-guard"
eq dirs-folder-hidden 0 "$(said_other "$(native "$W/hidden")")"
eq dirs-home 1 "$(said_other "~/dev/lipok-guard")"
eq dirs-installed 0 "$(said_other "$(native "$D/lipok-guard")")"
eq dirs-installed-link 0 "$(said_other "$(native "$W/to-installed")")"
eq dirs-not-ours 0 "$(said_other "$(native "$W/not-ours")$sep$(native "$W/none")")"
eq dirs-relative 0 "$(cd "$W/alone" && said_other lipok-guard)"

# --- what no command writes ---------------------------------------------------------------------
C="$HOME/.claude"; mkdir -p "$C/plugins" "$C/hooks" "$C/skills" "$LIPOK_HOME/usage/anthropic/acc"
echo '{"env":{"CLAUDE_CODE_PLUGIN_DIRS":"/x"},"hooks":{},"enabledPlugins":{},"statusLine":{"type":"command","command":"x"}}' > "$C/settings.json"
echo '{}' > "$C/settings.local.json"; echo '{}' > "$C/plugins/installed_plugins.json"; echo x > "$C/hooks/mine.sh"; echo '{}' > "$HOME/.claude.json"
printf '{"usage_guard": {"enabled": false},\r\n "other": 1}' > "$LIPOK_HOME/config.json"
for f in state gate; do echo "{\"$f\": 1}" > "$LIPOK_HOME/usage/anthropic/acc/$f.json"; done
users() { (cd "$HOME" && find .claude .claude.json -path .claude/skills -prune -o -print | LC_ALL=C sort
  find .claude .claude.json -path .claude/skills -prune -o -type f -exec cksum {} + | LC_ALL=C sort); sum "$LIPOK_HOME"; }
before=$(users)
for way in node sh; do
  t "kept-$way-install" 0 "installed" -- "do_$way" "$P" "$C/skills"; eq "kept-$way-after-install" "$before" "$(users)"
  t "kept-$way-update" 0 "installed" -- "do_$way" "$P" "$C/skills"; eq "kept-$way-after-update" "$before" "$(users)"
  doc --dir "$C/skills" >/dev/null 2>&1; eq "kept-$way-after-doctor" "$before" "$(users)"
  t "kept-$way-uninstall" 0 "removed" -- do_un "$P" "$C/skills"; eq "kept-$way-after-uninstall" "$before" "$(users)"
done
for way in node sh un; do   # no ~/.lipok yet: none is made
  LIPOK_HOME="$W/no-lipok" t "no-lipok-$way" 0 "" -- "do_$way" "$P" "$W/no-lipok-skills"
  t "no-lipok-$way-none" 0 "" -- gone "$W/no-lipok"
done

t default-untouched 0 "" -- gone "$CASE_DIR/default-skills"
done_case
