#!/usr/bin/env bash
# install.sh — copy the Lipok skills into Claude Code's skills folder (no Node needed).
# Replaces only the folders it installs (lipok, lipok-task); everything else there is left alone.
set -eu
unset CDPATH   # with it set, `cd` may go elsewhere and print where
ROOT="$(cd "$(dirname "$0")" && pwd -P)"
SKILLS="lipok lipok-task"
DEST="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}"

# real_path <path>: where it really is, links followed; the part that does not exist yet is kept
# as given, under the deepest folder that does. Creates nothing. Every step that can fail says
# `|| return 1`: set -e is off inside $(...), and an empty path would become another folder.
real_path() {
  local d="$1" rest="" part
  if command -v cygpath >/dev/null 2>&1; then d="$(cygpath -u "$d")" || return 1; fi   # C:\... in Git Bash
  while [ ! -d "$d" ]; do rest="$(basename -- "$d")/$rest"; d="$(dirname -- "$d")"; done
  d="$(cd -P -- "$d" && pwd -P)" || return 1
  while [ -n "$rest" ]; do
    part="${rest%%/*}"; rest="${rest#*/}"
    case "$part" in
      ''|.) ;;
      ..) d="$(dirname -- "$d")" ;;
      *) d="${d%/}/$part"; if [ -d "$d" ]; then d="$(cd -P -- "$d" && pwd -P)" || return 1; fi ;;
    esac
  done
  printf '%s\n' "$d"
}
# inside <a> <b>: a is b or lies somewhere inside it (both from real_path). -ef asks the file
# system whether two paths are one folder, whatever their letter case or spelling.
inside() {
  local d="$1"
  while :; do
    if [ "$d" = "$2" ] || [ "$d" -ef "$2" ]; then return 0; fi
    if [ "$d" = / ]; then return 1; fi
    d="${d%/*}"; d="${d:-/}"
  done
}

# Installing into the package's own skills folder (or a folder inside it, or one that contains
# it) would replace or remove the package's own files (2026-11-15 audit). Checked before the
# target is created. "Contains it" is asked of the package's root, its skills folder and each
# skill: any of them may be a link to somewhere else.
SRC="$(real_path "$ROOT/skills")"
DEST="$(real_path "$DEST")"
if inside "$DEST" "$SRC"; then echo "refusing to install into the package itself: $DEST"; exit 1; fi
for m in . skills $(printf 'skills/%s ' $SKILLS); do
  m="$(real_path "$ROOT/$m")"
  if inside "$m" "$DEST"; then echo "refusing to install into a folder that holds the package: $DEST"; exit 1; fi
done
mkdir -p "$DEST"
for s in $SKILLS; do
  [ -f "$SRC/$s/SKILL.md" ] || { echo "missing $SRC/$s"; exit 1; }
  TMP="$DEST/.$s.installing-$$"
  rm -rf "$TMP"
  cp -R "$SRC/$s" "$TMP"          # copy first: a failed copy leaves the old skill in place
  LINK=""
  if [ -L "$DEST/$s" ]; then LINK="$(readlink "$DEST/$s")"; fi
  rm -rf "${DEST:?}/$s"           # a link goes as a link: what it points to stays
  if [ -n "$LINK" ]; then echo "replaced the link $DEST/$s (it pointed to $LINK, which is left as it was)"; fi
  mv "$TMP" "$DEST/$s"
  echo "installed $DEST/$s"
done
