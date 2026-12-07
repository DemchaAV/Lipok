# Lipok execution state — file formats (schema 1)

Status: **the contract.** This page fixes the three files of the Execution State Engine, the
rules every reader follows and the rules every writer keeps. The read side and the safe append
are built (`skills/lipok/scripts/lipok_state.py`); the commands that write events, the snapshot
writer and the session registration come later and keep to this page unchanged. The fixtures in
`tests/fixtures/state/` are this page in files, and `tests/state.sh` holds the code to both.

## Files

All under `<LIPOK_HOME>` (the `LIPOK_HOME` environment variable when it is set, else `~/.lipok`;
set to an empty string it means the current folder, as in `lipok.py`), never in a repository:

```text
<LIPOK_HOME>/
├── sessions/<session id>.json                       one file per Lipok session
└── projects/<owner>-<repo>/tasks/<task>/
    ├── events.jsonl                                 the task's append-only log: the truth
    └── plan.json                                    the snapshot a replay of the log gives
```

`<task>` is `t<n>`; `<owner>-<repo>` is the repository's `owner/name` with `/` turned into `-`,
as `lipok.py` names project folders (so `a-b/c` and `a/b-c` share one folder, as they do there
today). A task's events live in one log, not one per session: a
task spans a Manager, workers and executors, and its state is the replay of one ordered file.
Each event names its session, so a per-session view is a filter.

## Common rules

- **Schema.** Every record of these files carries `"schema": 1`, the integer. A record with
  another value, or none, is not schema 1: `true` and `1.0` are not `1`, and a missing schema is
  not read as 1 (unlike the hub's first samples, which were written before the field existed —
  these files are always written with it). Readers skip such a record and count it.
- **Additive.** Fields and event names are added, never renamed, retyped or reused. A reader
  ignores a field it does not know; replay passes over an event name it does not know. A change
  that is not additive is schema 2, read by its own reader; a schema-1 reader skips it.
- **Strict JSON.** A duplicate key, `NaN` or `Infinity`, or a value nested too deep to parse
  makes the line (or the file) invalid, never a crash.
- **Times** are written in UTC, `YYYY-MM-DDTHH:MM:SSZ`, as `lipok.py` stamps them. Readers
  require a string where a time stands and do not parse it to read or replay: replay copies it
  as is (`imported_at`, `added_at`) and never orders by it. A reader that computes with a time
  (`session_state`, a dashboard's "ago") parses it with `parse_ts`, and treats one that is not
  in that form as unknown — never as now, never as a crash.
- **No secrets and no file contents** in any record: ids, titles, numbers, short names.

## Events (`events.jsonl`)

One JSON object per line, UTF-8, LF. Each line is written by `append_line`: one write of at most
4096 bytes with its newline, so concurrent writers never interleave or split a line. A line with
a newline or carriage return in it, or a longer one, is refused before anything is written.
`lipok_state.append_line` is the canonical writer of these logs: it is the hub's `append_line`
algorithm plus the line checks, and the hub's own copy, for its own files, does not have to
follow it.

**What `append_line` promises.** It writes the caller's line and one newline, those bytes only,
and reads nothing before it writes; it takes no lock. Any number of processes appending at once
leave exactly one line per call, each whole, none lost, and no blank line of their own between
them (the tests run two processes × 1000 lines on Linux and Windows and require exactly 2000
lines, 2000 records and 0 blank, invalid, torn and glued lines).

It does not repair a torn end (a writer killed mid-write, below). A repair would read the file's
last byte and start its own write with a newline when that byte is not one; but that read races
with another process's append still in flight — on Linux a reader can see only part of another
process's append, its last byte not yet a newline — so ordinary concurrent appends would add a
blank line whenever the race hits (measured: 25 to 97 blank lines in 2000 appends). A repair
made reliable would need one exclusive lock that every appender takes, which gives up the
lock-free append for a case that only a crash produces. The reader handles that case instead:
the next record is written onto the fragment, and `read_events` reads it back from the glued
line (Reader rules).

Fields every event has:

| Field | Type | Meaning |
|---|---|---|
| `schema` | int | `1` |
| `ts` | string | when the writer appended the line |
| `event` | string | one name of the vocabulary below |
| `task` | string | `t<n>`, the task whose log this is; replay ignores an event without it or of another task |
| `session` | string or null | the writing session's id; null when the writer has none (an executor, the user's shell) |
| `role` | string | `manager`, `worker`, `executor` or `user` |

Any event may also carry `migrated: true`: it was written by the migration of a task that ran
before this log existed. Replay reads it in one place only: a migrated `item.started` without an
`owner` does not make its session the owner (below).

An event's own fields, with their types: `id` (item id), `parent` (item id), `title` (non-empty
string), `deps` (list of item ids), `chunk` (non-empty string, `K<n>` by convention), `lane`
(non-empty string or non-negative integer), `owner` (session id), `pr` (positive integer), `sha`
(non-empty string), `verdict` (string), `attempt` (positive integer), `source` (a file's base
name), `items` (a count), `sid` (the session a `session.*` event is about: `id` always means an
item id, so a filter on `id` never meets a session).

**`ts` of migrated events.** `ts` is always the time the line was appended, migrated events
included: a migration does not invent the past times it cannot know. What it read is in the
events themselves (status, `pr`, `sha`, `owner`), and `migrated: true` tells a reader that their
`ts` is the migration's, not the moment the item got there.

### Vocabulary (closed, additive)

**Required** fields are the writer's duty: a writer never writes the event without them, except
a migration (below), which leaves out what it cannot know. Of those, the ones in **bold** are
also replay's: an event without them (or with one of the wrong type) cannot apply and is counted
in `ignored`. Any other field may be absent, and readers tolerate every non-bold field missing
or null — an item can be `ready` or `merged` with a null `pr`, `sha` or `owner` (a log from an
older writer, a migrated task), and a reader shows it as unknown; a null `parent` is a parent
left out (the id names it). The Optional column lists what the event is usually written with;
any of the five item fields of the rule below may ride on any item event.

| Event | Written when | Required | Optional | Replay |
|---|---|---|---|---|
| `task.created` | a task is created | `title` | — | history |
| `task.closed` | a task is closed | — | — | history |
| `plan.imported` | a plan's import is complete (after its items' `item.added` lines) | `items`, `source` (null when `items` is 0) | — | sets `imported_at` |
| `item.added` | an item gets its id | **`id`**, **`title`**; `source` when an import writes it | `parent`, `deps`, `chunk`, `lane`, `owner` | adds the item, `pending` |
| `item.moved` | an item changes chunk or lane | **`id`**, `chunk` or `lane` | the other, `owner` | status unchanged |
| `item.handed_out` | an item is handed to a lane | **`id`**, `chunk`, `lane` | `owner` | `handed_out` |
| `item.started` | an attempt starts | **`id`**, `attempt` | `owner` | `working` |
| `item.ready` | its PR is verified ready | **`id`**, `pr`, `sha` | — | `ready` |
| `item.merged` | its PR is booked as merged | **`id`**, `pr` | `sha` | `merged` |
| `item.blocked` | it is blocked | **`id`** | — | `blocked` |
| `item.decision` | it waits on a decision | **`id`** | — | `decision` |
| `item.answered` | the decision or block is answered | **`id`** | — | `working` |
| `item.dropped` | it is dropped (its id stays) | **`id`** | — | `dropped` |
| `chunk.handed_out` | a chunk is handed to a lane | **`chunk`**, `lane` | — | chunk `handed_out` |
| `chunk.done` | a chunk is done | **`chunk`** | `lane` | chunk `done` |
| `gate.passed` / `gate.failed` | a gate run ends | `verdict` | `sha`, `id` | history |
| `pr.opened` | a PR is opened | `pr` | `id` | history |
| `pr.verified` | `verify-pr` passes | `pr`, `sha`, `verdict` | `id` | history |
| `pr.merged` | a PR is merged | `pr` | `sha`, `id` | with a non-null `id`: as `item.merged`; else history |
| `session.registered` | a session's file is created | `sid` | `lane` | history |
| `session.seen` | a session is heard from after a silence (Sessions, below) | `sid` | — | history |
| `session.ended` | a session's file gets its `ended` | `sid` | — | history |
| `lane.deployed` / `paused` / `resumed` | a lane changes | `lane` | — | history |

One rule sets an item's fields, for every item event (`item.*`, and `pr.merged` with an `id`):
each of `chunk`, `lane`, `owner`, `pr` and `sha` the event carries with a value sets the item's;
one it does not carry, or carries as null, leaves the item's as it was. `item.started` without
an `owner` makes the event's `session` the owner — unless it is migrated (`migrated: true`):
the session that migrates a task is not the owner, and the owner stays as it was. Every one of
those five fields an event carries is type-checked first, and one of the wrong type rejects the
whole event.

There is no generic event (such as a raw "line received"): the log records changes of the task's
state, and a message's text (a worker's `PLAN`, a report) stays in the files that hold it today.
The names above cover the transitions the existing commands make — `task-new`, `task-close`,
`chunk`, `item`, `bump`, `verify-pr`, `book`, `gate-run`, the session keys of `task-set` and
`set`, and the `DECISION`, `BLOCKED`, `ANSWERED`, `CHUNK_DONE`, `LANE` and `ALIVE` lines. Not
covered yet, and added as names of their own when a writer needs them: the other keys `task-set`
and `set` change (they stay in `task.json` and lane state as today), and a change of an item's
title or deps after `item.added`. Because replay counts every name of the `plan.`, `item.` or
`chunk.` family it does not know (`unknown`, below), such an addition there is visible to an
older reader rather than silently lost.

### Transitions (the writer's rules)

The writer of an item event reads the item's current status (from a replay under the plan's
lock) and refuses an event this table does not allow; nothing is appended then. **Replay does
not check any of this**: it applies every event as the vocabulary says, whatever the item's
status, so a log that holds a transition the table forbids (an older writer, a hand edit) still
replays, and the last event wins.

| From | Allowed events (→ status) |
|---|---|
| `pending` | `item.handed_out` (→ `handed_out`), `item.started` (→ `working`), `item.merged` / `pr.merged` (→ `merged`), `item.dropped`, `item.moved` |
| `handed_out` | `item.handed_out` again (another lane or owner), `item.started`, `item.blocked`, `item.decision`, `item.merged` / `pr.merged`, `item.dropped`, `item.moved` |
| `working` | `item.started` (a new attempt), `item.handed_out` (to another lane, its lane gone), `item.ready`, `item.blocked`, `item.decision`, `item.merged` / `pr.merged`, `item.dropped`, `item.moved` |
| `ready` | `item.merged` / `pr.merged` (→ `merged`), `item.ready` again (verified again after a push), `item.started` (a fix attempt → `working`), `item.handed_out` (to another lane, its lane gone), `item.blocked`, `item.decision`, `item.dropped`, `item.moved` |
| `blocked` | `item.answered` (→ `working`), `item.handed_out`, `item.blocked` again (another block), `item.decision`, `item.merged` / `pr.merged`, `item.dropped`, `item.moved` |
| `decision` | `item.answered` (→ `working`), `item.handed_out`, `item.blocked`, `item.decision` again (another question), `item.merged` / `pr.merged`, `item.dropped`, `item.moved` |
| `merged` | none: final |
| `dropped` | none: final |

- **A merge is a fact**: `item.merged` (or `pr.merged` with the id) is allowed from every status
  that is not final, since a PR can be merged before it was verified (or delivered an item that
  was still `pending`). A PR merged for a `dropped` item is booked as `pr.merged` without an
  `id`: the item stays `dropped`, and the merge is history.
- The table governs status only. Any of the five item fields may ride on any allowed item event
  (the field rule above); `item.moved` is the event for a change of chunk or lane alone.
- **A `pending` item is not blocked** or waiting on a decision: nobody works on it yet (an
  unmerged dep is computed from `deps`, not a status). So every `blocked` or `decision` item has
  been handed out or started; its chunk and lane may still be unknown (an item started without
  a hand-out, a migrated one).
- **`item.answered` sets `working`**, whatever the status was before. The writer writes it for a
  `blocked` or `decision` item that is **started** — after the item's last `item.handed_out`,
  the log holds an `item.started` with its id (migrated or not) or a migrated `item.ready`,
  `item.blocked` or `item.decision` for it (the migration cannot tell whether such an item
  started) — and for one whose chunk or lane is unknown. Any other (handed out and not started
  since) is answered with `item.handed_out` to its current chunk and lane.
- **No re-open.** `merged` and `dropped` are final. Work that has to happen again (a regression,
  a follow-up, a dropped item brought back) is a new item: `item.added` with the next free id,
  which may name the old one in `deps` when it is merged. There is no return to `pending`.
- **A wrong booking is not corrected by an event**: a merge or a drop booked on the wrong id has
  no event that undoes it. The repair is by hand — remove the line from the log and replay — and
  is not supported by any command.
- **`item.added` is refused** under a `merged` or `dropped` parent (a final item takes no new
  children), when a `deps` id does not exist or is `dropped` (a merged dep is satisfied, a
  dropped one never will be), or when its id is not the next free one (Ids, below).
- **`item.dropped` is refused** while an item that is not final has the dropped one as its parent
  or in its `deps`: those are dropped (or finished) first. Until an event that edits `deps`
  exists, an item whose dep is dropped is dropped with it.
- **Chunks**: `chunk.handed_out` for a chunk that is not `done` (first, or again to another
  lane); `chunk.done` only for a chunk that is `handed_out`. `done` is final: a chunk worked
  again is a new chunk name.

**An import ends with `plan.imported`.** An import writes, under the plan's lock, its items'
`item.added` lines, each carrying the import's `source` (an item added one at a time by a
command carries none), and then `plan.imported` with the same `source` and the count of the
whole import's items, before any other plan-changing event. The writer that creates a task
imports its plan this way (`items: 0` and `source: null` when the task has no plan yet). A later
import (a plan added to a task created without one, or a second checklist) does the same, and
`imported_at` is the last `plan.imported`'s.

**An unfinished import** is the `item.added` lines carrying a `source` after the log's last
`plan.imported` (or in a log without one); a log with no `plan.imported` at all — missing, or
holding history events only, say `task.created` or the `session.*` lines of a session registered
first — is not imported either. Every writer of a plan-changing event checks this under the plan's
lock and finishes the import first: from the `source` its lines name, it appends the items replay
does not have yet and then `plan.imported` (counting the whole import). A log that names no source
is imported from scratch: a task that ran before its log existed (it has the files of an older
Lipok) is migrated; any other imports the plan its task names, or writes `plan.imported` with
`items: 0` and a null `source` when it names none. Lines already in the log stay. When that source
is gone or no longer holds the items already added (their ids and titles), the writer stops with an
error and changes nothing, for a person to decide.

**Migration** is that import for a task that ran before its log existed: for each item, in id
order (a parent before its children), its `item.added` and, when it is past `pending`, **one**
status event that takes it straight to the status it has (`item.handed_out`, `item.started`,
`item.ready`, `item.merged`, `item.blocked`, `item.decision` or `item.dropped`), one
`chunk.handed_out` or `chunk.done` for each chunk it knows of, then `plan.imported` — all with
`migrated: true`; its `item.added` lines carry, as `source`, the base name of the file it
read them from. A migration that died is finished like any import: an item replay has is not
added again, and one whose status event is missing gets it. These
events are exempt from every writer rule of this section (the table, the next-id rule, the
refusals) and from the required fields: they carry what the migration read (`chunk`, `lane`,
`owner`, `pr`, `sha`) and leave out what it cannot know, never an invented value (a migrated
`item.started` without an `owner` leaves the owner unknown). In the snapshot, `added_at` and
`imported_at` of a migrated task are the migration's time, not the item's: `plan.json` does not
mark migrated items, and a reader that needs to tell reads the log.

## The plan (`plan.json`)

A snapshot: what replaying the task's log gives, written whole and atomically by the one writer that
holds the lock on it (`plan.json.lock`, the lock `lipok.py`'s `file_lock` takes on `plan.json`). The
log is the truth; a lost, stale or unreadable `plan.json` is rebuilt by replaying the log. Every
writer of an event, a history event included, rewrites `plan.json` after its append, both under the
plan's lock, so the snapshot keeps up with the log. It is current when its `events` equals the
`records` count `read_events` gives for the log; a reader that finds any other count (a writer that
died between the two) replays. (A rewrite of the log that keeps its record count is not detected
this way; its writer replaces the snapshot in the same lock.)

```json
{
  "schema": 1,
  "task": "t1",
  "imported_at": "2026-12-01T09:00:02Z",
  "items": [ { "id": "1", "title": "Parser", "parent": null, "status": "merged",
               "deps": [], "chunk": "K1", "lane": "1", "owner": "local_wk1",
               "pr": 41, "sha": "def5678", "added_by": "local_mgr",
               "added_at": "2026-12-01T09:00:02Z" } ],
  "chunks": { "K1": { "lane": "1", "status": "done" } },
  "events": 29, "applied": 17, "ignored": 5, "unknown": 1
}
```

- `task`: the task the replay was asked for — the `t<n>` of the log's folder, which writers and
  readers always pass; `imported_at`: the `ts` of the last `plan.imported` (null when none).
- `items`: every item, in id order (`2` < `3` < `3.1` < `3.2` < `10`), each with all twelve keys,
  null where unset. `parent` is the id without its last part (`3.2` → `3`, `3` → null); `deps`
  sorted in id order without repeats; `lane` a string; `pr` an integer; `added_by` the adding
  event's `session`; `added_at` its `ts`.
- **Statuses**: `pending`, `handed_out`, `working`, `ready`, `merged`, `blocked`, `decision`,
  `dropped`.
- `chunks`: each chunk a `chunk.*` event named, with its `lane` and `status` (`handed_out` or
  `done`).
- `events`: the records replayed; `applied`: the plan-changing events that applied (one that
  sets what was already there counts too);
  `ignored`: the plan-changing events that could not apply; `unknown`: the events of a plan
  family (`plan.`, `item.`, `chunk.`) whose name this reader does not know, whatever task it
  names (it is counted before any other check: it says what this reader cannot read). History
  events change no count beyond `events`.

### Ids

- An id is one or more positive integers without leading zeros, joined by `.`: `1`, `3`, `3.2`,
  `3.2.1`. This schema sets no limit on the depth.
- Ids are **permanent**: never renumbered, never reused. A dropped item keeps its id with status
  `dropped`, and its id stays taken.
- **The next id** under a parent `P` is `P.<n+1>`, where `n` is the highest last part among all
  of `P`'s children ever added, dropped ones included (`0` when it has none); at the top level it
  is `<n+1>` over all top-level items. So after `3.1`, `3.2` (dropped) and `3.3`, the next is
  `3.4`, never `3.2` again. The writer allocates it under the plan's lock; replay does not check
  the allocation, only that an added id is new and well formed, its parent exists and the
  event's other fields are valid (Replay, below).

### Replay

- **File order.** Events apply in the order of their lines, never re-sorted by `ts`.
- **Plan-changing** events are `plan.*`, `item.*`, `chunk.*`, and `pr.merged` with an `id`.
  Every other event is history: it is in the log and in a per-session view, and the plan does not
  change.
- **Status** is set by the event, as the vocabulary says; replay does not police the order of
  transitions (the writer does, above). The last event wins.
- **An event that cannot apply is skipped and counted in `ignored`, never fatal:** an item event
  (`pr.merged` with an `id` included) whose `id` is not an item id, or names one no `item.added`
  has added; an `item.added` for an id already added, without a title, for a sub-item whose
  parent is not there, whose `parent` field contradicts its id, or whose `deps` is not a list of
  ids; a field of the five-field rule of the wrong type (a `pr` that is not a positive integer,
  a `lane` that is a negative number, …) on any item event, which rejects the whole event (a
  field outside those five is checked on no other event: `deps` on `item.ready` is passed
  over); an event without a string `task`, or of another task than the plan's.
- Replay does not check that `deps` name items that exist or form no cycle: the writer that adds
  an item checks that.
- **Deterministic.** The same log gives the same `plan.json`, byte for byte: nothing in it
  depends on the time, the machine or the replaying process.

### Canonical text

`json.dumps(plan, sort_keys=True, indent=2, separators=(",", ": "), ensure_ascii=True,
allow_nan=False)` plus one `\n`, written with LF line ends. `ensure_ascii=True`: the file is
ASCII, every other character a `\uXXXX` escape, so its bytes are the same on every OS and a title
holding an unpaired surrogate is still written.

## Sessions (`sessions/<session id>.json`)

One JSON object per file, written whole and atomically. The file name is the session id plus
`.json`.

**Session ids** are `[A-Za-z0-9_.-]+`, at most 200 characters, with no `.` at either end, and
not a Windows device name (`CON`, `PRN`, `AUX`, `NUL`, `COM0`–`COM9`, `LPT0`–`LPT9`, in any case,
alone or before a `.`, as in `nul.x`): every such id is a valid file name on every OS (a
long id under a deep `LIPOK_HOME` can still exceed Windows' 260-character path limit), and
`session_path` refuses the rest. Ids are compared exactly, but on Windows and macOS two ids that
differ only in case are one file: a writer never registers an id that differs from an existing
one only in case (the ids Lipok sees, `local_<uuid>`, are lower case).

| Field | Type | Meaning |
|---|---|---|
| `schema` | int | `1` |
| `id` | string | the session id, equal to the file name without `.json` |
| `role` | string | `manager` or `worker` (executors are attempts under their item, not sessions) |
| `project` | string | `owner/repo` |
| `task` | string or null | `t<n>` |
| `lane` | string or null | the worker's lane, in its string form (`"1"`, as plan.json writes it) |
| `folder` | string | the session's working folder |
| `registered` | string | when it was registered |
| `last_seen` | string | when it was last heard from |
| `ended` | string or null | when it ended; null while it runs |

A reader lists every `*.json` in `sessions/`, uses the schema-1 records whose `id` is their file
name and that have every field of the table with its type, ended ones included, and reports every
other file (another schema, not JSON, a mismatched id, a missing field, or one that is not a
non-empty string where the table says string) without stopping. Values are not checked further;
fields not in the table are ignored. Other names in the folder (a writer's `.tmp`, a `.lock`) are
not session files.

### Liveness

- **The session file is the truth** for whether a session runs; the `session.*` events in a
  task's log are history (when it registered, came back, ended) and never override the file. A
  session id that appears in a log without a file is not a registered session: readers show the
  id as it is.
- A session is **ended** when its `ended` is set; else **stale** when its `last_seen` is older
  than the reader's threshold (or is not a time); else **active**. The threshold is the
  reader's, passed in (a dashboard, `hub sessions`): the file holds no clock, and a session
  being stale does not end it. `session_state(rec, now, stale_after)` applies this rule.
- **What updates what.** Every time a session is heard from (a `line` stamp, an `ALIVE`), its
  writer rewrites `last_seen` in the file, and appends nothing to the log. It appends
  `session.seen` only when the session comes back after a silence of an hour or more (the
  previous `last_seen` an hour or more before now, or not a time): so the log gets at most one
  `session.seen` per session per hour, and never one per `ALIVE`. `session.registered` is
  appended when the file is created and `session.ended` when its `ended` is set, each once; a
  session registered with a null `task` gets its `session.registered` in the log of the first
  task it is set to, when that is set.
- **Which log.** A `session.*` event goes to the log of the session's `task` at the time it is
  written; a session whose `task` is null has no log to write to, and its file alone records it.
- **One writer at a time.** A writer that reads a session file and writes it back (`last_seen`,
  `ended`, `task`) holds `file_lock` on it (`<id>.json.lock`) across both, so a `last_seen`
  update never loses an `ended` written in between.

## Reader rules for the log

- A **torn last line** — the file does not end with a newline, because its writer died
  mid-write or is still writing (a reader running beside an append can see part of it) — is
  skipped and counted (`torn`), whatever it holds. One `torn` is not proof of a crash; the same
  line read again later may be whole.
- After a crash the next append is written onto the fragment, so the line becomes the fragment
  and a whole record: a **glued** line. A line that is not JSON is read as glued when, from some
  `{` after its first byte that a quote follows (spaces between allowed: a record has keys), the
  rest of the line is one JSON object; the first such `{` splits it. The object after the split
  is read as a line of its own (a record, another schema or invalid, as for any line), and so is
  the fragment before it when it is a whole object itself (only its newline was missing); a
  fragment that is not a whole object is lost, and the line counts once in `glued`. Lines longer
  than 8192 bytes (two records) are not split: they are invalid. The split never starts inside
  the fragment when the record's first key starts with a letter — a writer rule: every event is
  a JSON object whose keys are the field names above, which all do — the record's opening `{`
  would then sit inside a string of the fragment, closed by the record's first quote and
  followed by a letter where JSON wants `:`, `,` or `}`; or in a value position, where the
  record closes itself and leaves the fragment's own `{` open; anywhere else it is a syntax
  error at once. A crash therefore costs the record being written, not the next one — unless a
  second crash leaves another fragment on the same line and the line grows past 8192 bytes.
- A line that is not UTF-8 JSON of an object with a string `event` and a string `ts` is
  **invalid**: skipped and counted (a byte-order mark before the first line makes it invalid; the
  writer never writes one). A record of another schema is skipped and counted. Blank lines are
  skipped.
- A missing log is an empty log.

## The read API (`lipok_state.py`)

Standard library only; it imports nothing from `lipok.py` and loads on its own.

| Name | Returns |
|---|---|
| `lipok_home()` | `Path` of `LIPOK_HOME`, else `~/.lipok`, read at each call |
| `task_dir(repo, task, home=None)` | `<home>/projects/<owner>-<repo>/tasks/<task>`; `ValueError` for a repo that is not `owner/name` or a task that is not `t<n>` |
| `events_path(repo, task, home=None)`, `plan_path(…)` | that folder's `events.jsonl`, `plan.json` |
| `sessions_dir(home=None)`, `session_path(id, home=None)` | `<home>/sessions`, `<home>/sessions/<id>.json`; `ValueError` for an id the Sessions rules refuse |
| `append_line(path, line)` | `None`; one write of the line and its newline, nothing read first, no blank line of its own (an empty `line` is written as one; as above); `ValueError` for a newline, a carriage return or more than 4096 bytes; `OSError` for a failed or short write |
| `read_events(path)` | `(records, stats)`: the schema-1 records in file order, those read back from glued lines included; `stats` = `{"lines", "records", "blank", "invalid", "other_schema", "torn", "glued"}`: counts of lines, except that an object read back from a glued line is counted again in `records`, `other_schema` or `invalid`. `OSError` other than a missing file propagates |
| `replay(records, task)` | the plan of `task` (required: the log's folder names it) as a dict, as above; `records` are dicts, as `read_events` returns them; `ValueError` for a `task` that is not `t<n>` |
| `dump_plan(plan)` | its canonical text (a `str`, ASCII, ending in `\n`) |
| `load_plan(path)` | `(plan, None)` for a schema-1 `plan.json`; `(None, why)` when missing, unreadable, not JSON, another schema, or without an `items` list of objects or a non-negative integer `events` |
| `read_session(path)` | `(record, None)`, or `(None, why)` as the rules above say (`"missing"` when there is no file) |
| `list_sessions(home=None)` | `(records, skipped)`: records sorted by id; `skipped` = `[(file name, why)]` |
| `session_state(rec, now, stale_after)` | `"ended"`, `"stale"` or `"active"` (Liveness); `now` and `stale_after` in seconds |
| `parse_ts(value)` | seconds since the epoch of a `YYYY-MM-DDTHH:MM:SSZ` string; `None` for anything else |
| `id_key(id)` | the sort key of an item id |
| `parse_json(text)`, `is_schema1(rec)` | strict JSON, and the schema rule above |
| `EVENTS`, `STATUSES`, `ITEM_KEYS`, `SESSION_KEYS`, `SCHEMA`, `MAX_LINE` | the vocabulary, the status set, the key lists, `1`, `4096` |

`python -I lipok_state.py replay EVENTS [--task T] | events EVENTS | plan PLAN | sessions` reads
the same files from a shell and writes nothing. `replay` takes the task from `--task`, else from
the log's folder; a folder that is not `t<n>` without `--task` is a usage error (exit 2).
`sessions` marks each session `ended` or `open` (`ended` null); it judges no liveness, having no
threshold.

`load_plan` checks the shape the staleness rule needs (`schema`, an `items` list of objects, an
`events` count), not every key: a reader of a `plan.json` it did not replay itself uses `.get()`
for an item's keys and for `chunks`, `applied`, `ignored` and `unknown`.
