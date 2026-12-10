"""crlf-replace.py <file> <edits.json>

Applies edits to a text file whose line endings must survive (the plan is CRLF). edits.json is a list
of {"old": "...", "new": "..."}; each "old" must occur exactly once in the file as it stands when its
turn comes, written with plain \\n line ends. An "old" is matched with the file's own line ends
(as CRLF or as LF), and its "new" gets the line end of the place it lands, so untouched lines are
never rewritten, also in a file with mixed line ends. Nothing is written unless every edit applies;
the file is replaced atomically.
"""
# lipok.py loads this file (find_once, apply_edits, write_atomic) to render a checklist's marks
# by the same rules; the command line above is unchanged by that.
import json
import os
import pathlib
import stat
import sys
import tempfile
import time


def line_end_at(text, i):
    """The line end of the line that holds position i: CRLF or LF (LF at the file's end)."""
    j = text.find("\n", i)
    if j == -1:
        return "\r\n" if "\r\n" in text else "\n"
    return "\r\n" if j > 0 and text[j - 1] == "\r" else "\n"


def find_once(text, old):
    """Where `old` (plain \\n line ends) occurs in `text` by the exactly-once rule: an `old` with a
    line end is matched as CRLF and as LF, and the forms' occurrences are counted together.
    (index, form, total): index and form of the one occurrence when total is 1, else None, None."""
    forms = [old] if "\n" not in old else [old.replace("\n", "\r\n"), old]
    found = [(f, text.count(f)) for f in forms]
    total = sum(c for _, c in found)
    if total != 1:
        return None, None, total
    form = next(f for f, c in found if c == 1)
    return text.index(form), form, 1


def apply_edits(text, edits):
    """`text` with `edits` ([{"old", "new"}] of str) applied in turn, each "old" exactly once
    (find_once) and its "new" given the line end of the place it lands. (new text, None), or
    (None, the message of the first edit that does not apply): then nothing is applied."""
    for number, edit in enumerate(edits, 1):
        old, new = edit["old"].replace("\r\n", "\n"), edit["new"].replace("\r\n", "\n")
        if not old:
            return None, f"edit {number}: 'old' is empty, nothing written"
        i, form, total = find_once(text, old)
        if total != 1:
            return None, f"edit {number}: 'old' occurs {total} times, nothing written: {old[:80]!r}"
        eol = "\r\n" if "\r\n" in form else ("\n" if "\n" in form else line_end_at(text, i))
        text = text[:i] + new.replace("\n", eol) + text[i + len(form):]
    return text, None


def write_atomic(path, data, keep_mode=False, retries=0):
    """Replace `path` with the bytes `data` through a temporary file beside it. `keep_mode`: the
    new file gets the permission bits of the one it replaces. `retries`: times a replace Windows
    refuses (another process has the file open) is tried again, 50 ms apart."""
    path = pathlib.Path(path)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=path.name + ".", suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        if keep_mode:
            os.chmod(tmp, stat.S_IMODE(os.stat(path).st_mode))
        for i in range(retries + 1):
            try:
                os.replace(tmp, path)
                break
            except PermissionError:
                if i == retries:
                    raise
                time.sleep(0.05)
    finally:
        if os.path.exists(tmp):
            if keep_mode:   # a read-only mode copied to it: Windows refuses to delete it so
                os.chmod(tmp, stat.S_IWRITE | stat.S_IREAD)
            os.unlink(tmp)


def main(argv):
    # Windows consoles default to cp1252, and a failed edit prints the Cyrillic text it looked for:
    # without this the diagnostic itself dies with UnicodeEncodeError and hides which edit missed.
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except (AttributeError, OSError):
        pass
    if len(argv) != 3:
        print(__doc__)
        return 2
    path = pathlib.Path(argv[1])
    try:
        edits = json.loads(pathlib.Path(argv[2]).read_text(encoding="utf-8-sig"))
        text = path.read_bytes().decode("utf-8")
    except (OSError, ValueError) as e:
        print(f"ERROR {type(e).__name__}: {e}")
        return 1
    if not isinstance(edits, list) or not all(
            isinstance(e, dict) and isinstance(e.get("old"), str) and isinstance(e.get("new"), str)
            for e in edits):
        print('ERROR edits.json must be a list of {"old": "...", "new": "..."}')
        return 2
    text, err = apply_edits(text, edits)
    if err is not None:
        print(err)
        return 1
    write_atomic(path, text.encode("utf-8"))
    print(f"applied {len(edits)} edits to {path} (line ends kept)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
