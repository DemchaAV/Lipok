# Lipok execution state — file formats (schema 1)

Status: **the contract.** This page fixes the three files of the Execution State Engine, the
rules every reader follows and the rules every writer keeps. The read side, the safe append,
the write side of the task log and its snapshot, and the migration of a task that ran before
its log existed, and the writers of session files are built (`skills/lipok/scripts/lipok_state.py`:
the read API and the write API, below). The commands of `lipok.py` that change a task record it
through the write side (What the commands record, below), and so does the watcher
(`lipok_watch.py`: Watch events); `lipok.py` also registers, marks seen and ends the sessions
of a task's Manager and workers through the session writers. The
fixtures in `tests/fixtures/state/` are this page in files, and `tests/state.sh` holds the code
to both.

## Files

All under `<LIPOK_HOME>` (the `LIPOK_HOME` environment variable when it is set, else `~/.lipok`;
set to an empty string it means the current folder, as in `lipok.py`), never in a repository:

```text
<LIPOK_HOME>/
├── sessions/<session id>.json                       one file per Lipok session
└── projects/<owner>-<repo>/tasks/<task>/
    ├── events.jsonl                                 the task's append-only log: the truth
    ├── events.<n>.jsonl                             its sealed segments, once it grew (Segments)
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

Any event may also carry `key`, an idempotency key (Idempotency keys, below): the command that
wrote it, so that the same command run again writes nothing. Replay does not read it for the
plan; the snapshot lists the keys of the log (`keys`).

An event's own fields, with their types: `id` (item id), `parent` (item id), `title` (non-empty
string), `deps` (list of item ids), `chunk` (non-empty string, `K<n>` by convention), `lane`
(non-empty string or non-negative integer), `owner` (session id), `pr` (positive integer), `sha`
(non-empty string), `verdict` (string), `attempt` (positive integer), `source` (a file's base
name, or `briefs (plan file missing: <base name>)` for a migration from the briefs), `items`
(a count), `ids` (the string `"file-order"`; see "Numbers that are not ids"), `sid` (the session a `session.*` event is about: `id` always means an
item id, so a filter on `id` never meets a session), `seq` (a non-negative integer), `batch`
(a string of 1 to 3072 characters) and `watcher` (a watcher's id: 1 to 128 characters of a
session id's shape, `[A-Za-z0-9_-][A-Za-z0-9_.-]*`), the last three on `watch.*` events only
(Watch events, below).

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
| `plan.imported` | a plan's import is complete (after its items' `item.added` lines) | `items`, `source` (null when `items` is 0) | `synthesized`, `ids` | sets `imported_at`; the ids in `synthesized` get a derived status (Synthesized parents); `ids` is history (Numbers that are not ids) |
| `item.added` | an item gets its id | **`id`**, **`title`**; `source` when an import writes it | `parent`, `deps`, `chunk`, `lane`, `owner` | adds the item, `pending` |
| `item.moved` | an item changes chunk or lane | **`id`**, `chunk` or `lane` | the other, `owner` | status unchanged |
| `item.edited` | an item's title or deps change after `item.added` | **`id`**, **`title` or `deps`** | the other | sets the `title` and the `deps` it carries (deps sorted, no repeats); status unchanged |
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
| `watch.notified` | a watcher wakes a session, before the watcher exits (Watch events) | `seq`, `batch`, `watcher` | — | history |
| `watch.acked` | the woken session acknowledges a notification (Watch events) | `seq`, `watcher` | — | history |
| `watch.stopped` | `task-close` stops a watcher of the task (`verdict` `stopped`), or removes the record of one that no longer runs (`reclaimed`) | `watcher`, `verdict` | — | history |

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
`set`, and the `DECISION`, `BLOCKED`, `ANSWERED`, `CHUNK_DONE`, `LANE` and `ALIVE` lines; which
of them a command writes today is in What the commands record (below). Not
covered yet, and added as names of their own when a writer needs them: the other keys `task-set`
and `set` change (they stay in `task.json` and lane state as today). A change of an item's title
or deps after `item.added` is `item.edited` (added after the first version of this page: a
reader that predates it counts it in `unknown`). `watch.notified`, `watch.acked` and
`watch.stopped` were added later still; theirs is not a plan family, so a reader that predates
them takes them as history and its plan is the same as this reader's. Because replay counts every name of the `plan.`, `item.` or
`chunk.` family it does not know (`unknown`, below), such an addition there is visible to an
older reader rather than silently lost.

### Watch events

A watcher (one process that waits on a task and wakes a session only when something happened)
records each wake-up in the task log before it exits, so a wake-up is never lost between the
watcher's end and the session's start; the session acknowledges what it read.

- `watch.notified`: `seq` is the watcher's number for this notification; a watcher counts from
  `0` (its first notification is `0`, the next `1`, …), by convention, not checked (below); `batch` is the text the session is given, a
  summary of the events it is woken for; `watcher` names the watcher. `watch.acked` carries the
  `seq` and `watcher` of the notification it acknowledges. Either may carry a `key` (Idempotency
  keys), as any event may: a watcher that writes its notification again after a restart gives
  it the same key and the log keeps one.
- **The writer** of `watch.notified` and `watch.acked` is `lipok_watch.py` (one watcher per
  Manager session and task): its records carry the Manager's session id as `session` and role
  `manager`; `watcher` is `<task>.<session>`, or `<task>.h` and the first 24 hex digits of the session id's SHA-256 when `<task>.<session>` is
  not of a session id's shape or is longer than 128 characters (`watcher_id`); `watch.notified` is keyed `watch:<watcher>:<seq>` and `watch.acked`
  `watch:<watcher>:ack:<seq>`. Its first `seq` is `0`. A batch that would pass `batch`'s bounds
  is cut to its first parts and `+<n> more` before it is written.
- `watch.stopped` is written by `lipok.py task-close`, not by the watcher (role `manager`, no
  `session`): one per watcher of the task it stops or reclaims, keyed
  `watch-stopped:<watcher record id>`, with the `watcher` name that watcher writes under and
  `verdict` `stopped` or `reclaimed` (What the commands record); a watcher record without an id
  or a session records none.
- **Bounds.** `batch` is 1 to 3072 characters (`bad field` past that), `watcher` 1 to 128. The
  whole line is still checked against 4096 bytes after JSON escaping, which can take a shorter
  `batch` past it (a non-ASCII character is written as a 6-byte `\uXXXX`, a quote or a control
  character as two bytes or more): such a record is refused `too long`. A `batch` of 3072
  ASCII characters without quotes, backslashes or control characters, with a 128-character
  `watcher`, a 200-character `key`, no `session`, role `user`, task `t1` and `seq` 1 is 3548
  bytes: one line, with room left for a `session` id of 500 characters.
- **The engine does not check the sequence.** Neither the writer nor replay checks that a
  `seq` grows, that a `watch.acked` names a `seq` notified earlier, or that it is acknowledged
  once: the watcher owns its cursor, and what an ack of an unknown `seq` means is its rule.
- **No plan effect.** All three are history (Replay): replay counts them in `events` and nothing
  else. A `key` they carry joins `keys` (it is taken, as any key). Items, chunks, `applied`,
  `ignored`, `unknown` and `imported_at` are what the log without them gives, and a watch event
  on a task whose plan is not imported yet does not import it. They stay in the log, in file
  order, for whoever reads it (`read_events`).

### Transitions (the writer's rules)

The writer of an item event reads the item's current status (from a replay under the plan's
lock) and refuses an event this table does not allow; nothing is appended then. **Replay does
not check any of this**: it applies every event as the vocabulary says, whatever the item's
status, so a log that holds a transition the table forbids (an older writer, a hand edit) still
replays, and the last event wins.

| From | Allowed events (→ status) |
|---|---|
| `pending` | `item.handed_out` (→ `handed_out`), `item.started` (→ `working`), `item.merged` / `pr.merged` (→ `merged`), `item.dropped`, `item.moved`, `item.edited` |
| `handed_out` | `item.handed_out` again (another lane or owner), `item.started`, `item.blocked`, `item.decision`, `item.merged` / `pr.merged`, `item.dropped`, `item.moved`, `item.edited` |
| `working` | `item.started` (a new attempt), `item.handed_out` (to another lane, its lane gone), `item.ready`, `item.blocked`, `item.decision`, `item.merged` / `pr.merged`, `item.dropped`, `item.moved`, `item.edited` |
| `ready` | `item.merged` / `pr.merged` (→ `merged`), `item.ready` again (verified again after a push), `item.started` (a fix attempt → `working`), `item.handed_out` (to another lane, its lane gone), `item.blocked`, `item.decision`, `item.dropped`, `item.moved`, `item.edited` |
| `blocked` | `item.answered` (→ `working`), `item.handed_out`, `item.blocked` again (another block), `item.decision`, `item.merged` / `pr.merged`, `item.dropped`, `item.moved`, `item.edited` |
| `decision` | `item.answered` (→ `working`), `item.handed_out`, `item.blocked`, `item.decision` again (another question), `item.merged` / `pr.merged`, `item.dropped`, `item.moved`, `item.edited` |
| `merged` | none: final |
| `dropped` | none: final |

- **A merge is a fact**: `item.merged` (or `pr.merged` with the id) is allowed from every status
  that is not final, since a PR can be merged before it was verified (or delivered an item that
  was still `pending`). A PR merged for a `dropped` item is booked as `pr.merged` without an
  `id`: the item stays `dropped`, and the merge is history.
- The table governs status only. Any of the five item fields may ride on any allowed item event
  (the field rule above); `item.moved` is the event for a change of chunk or lane alone, and
  `item.edited` for a change of title or deps (it leaves the status as it is).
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
  children; an import's own lines are exempt, so a finished stage of a checklist keeps its
  sub-items), when a `deps` id does not exist or is `dropped` (a merged dep is satisfied, a
  dropped one never will be), or when its id is not the next free one (Ids, below) or is taken.
  A new item names no dep that could lead back to it (none depends on it yet); a dep on its own
  id is refused as a cycle.
- **`item.edited` is refused** on a final item, and when its `deps` name the item itself, an id
  that does not exist or is `dropped`, or close a cycle (an item reachable from one of the new
  deps along `deps` depends on the edited one).
- **`item.dropped` is refused** while an item that is not final has the dropped one as its parent
  or in its `deps`: those are dropped (or finished) first, or lose that dep through
  `item.edited`.
- **Chunks**: `chunk.handed_out` for a chunk that is not `done` (first, or again to another
  lane); `chunk.done` only for a chunk that is `handed_out`. `done` is final: a chunk worked
  again is a new chunk name.

**An import ends with `plan.imported`.** An import writes, under the plan's lock, its items'
`item.added` lines, each carrying the import's `source` (an item added one at a time by a
command carries none), and then `plan.imported` with the same `source` and the count of the
whole import's items, before any other plan-changing event. The writer that creates a task
imports its plan this way (`items: 0` and `source: null` when the task has no plan yet). A later
import (a plan added to a task created without one) does the same, and `imported_at` is the last
`plan.imported`'s. A second checklist is refused (`already imported`) once the log holds a
`plan.imported` with a `source`: a task imports one checklist.

**What an import reads** (`parse_checklist`): the first section headed `## Progress` (any text
may follow, as in `## Progress Tracker`; `## Прогресс` too; in any case) of a Markdown plan, up
to the next heading of level 1 or 2, LF or CRLF. Lines inside a fenced code block (```` ``` ````
or `~~~`, closed only by a run of the same character at least as long) are neither items nor
headings. An item is a line `- [m] text` (`*` and `+` too, indented
for a sub-item) with `m` one of ` `, `~`, `>`, `x` (or `X`); any other line is passed over. A
text that starts with a number followed by `.`, `)` or `:`, or with a dot inside (`1. A`,
`2) B`, `3.2 C`), keeps that number as its id and leaves it out of the title; its parent is the
id without its last part. When that parent is not an item above it (`1.1` with no item `1`;
`2.3.1` with no `2.3`, or no `2` either), the import makes up each missing ancestor just above
that line, as if a line with its number stood there (Synthesized parents, below). Every other
item gets the next free id under the item it is indented under, in file order, made-up parents
counted: with no numbers `1`, `2`, `3`, and `3.1`, `3.2` under `3`; after `5` the next is `6`.
A checklist whose numbers, read as ids, give an id twice is read in file order instead, the
whole of it (Numbers that are not ids, below). An empty title, a missing section, or a line
too long for the log is refused (`bad checklist`, `too long`) and nothing is written. A number with a zero part (`2.6.0`, `0.1`) or a letter after it
(`3.2a`) is not an id: the line is an unnumbered item, title and all. A heading may be indented
up to three spaces, as in CommonMark. After
all the import's `item.added` lines (so a finished parent still takes its children), a mark
other than `[ ]` gives its item **one** migrated status event, in file order, as a migration
writes it (below):
`[~]` `item.handed_out`, `[>]` `item.ready`, `[x]` `item.merged`, each carrying the `source` and
nothing it cannot know (no chunk, lane, PR or sha).

**Synthesized parents.** A parent the checklist does not have (above) is an item like any
other in `plan.json` — the same twelve keys, its own `item.added` with the import's `source` —
with three differences:

- **Its title** is the text of the nearest heading of level 3 to 6 above the line that needed it
  inside the Progress section (trimmed, a closing run of `#` left out; not one in a fenced code
  block), else `Group <id>` (`Group 2.5`). Every ancestor made up for one line gets the same
  heading (`Group 2` and `Group 2.5` when there is none).
- **It is named in the import's `plan.imported`**: `synthesized`, the made-up ids in file order
  (a non-empty list of distinct ids; absent when the import made none up, so a checklist that
  has every parent imports byte for byte as it did before this rule). It gets no status event of
  its own (no mark is read for it), and `parse_checklist` gives it as
  `{"id", "title", "mark": " ", "line": null, "synthesized": true}`: it is not a line of the
  checklist, and a renderer passes it over.
- **Its status is derived, never set**: replay computes it from its children's statuses (all of
  them, made-up children included), the first rule that holds: every child `dropped` →
  `dropped`; every child `merged` or `dropped` → `merged`; every child that is not final `ready`
  → `ready`; a child `working`, `ready`, `blocked`, `decision` or `merged` → `working`; a child
  `handed_out` → `handed_out`; else `pending`. Replay applies it when the `plan.imported` that
  names the id is applied (the deepest first) and again, for each made-up parent above it, after
  every item event (`item.*`, `pr.merged` with an `id`) on a child or on the parent itself, so the
  snapshot stays a pure function of the log and an offset read gives what a full one does. An
  event on the made-up id in the log (a hand edit) applies its fields, and the status stays the
  derived one. Ids a `plan.imported` names that are not items, a `synthesized` that is not a
  non-empty list of distinct ids, or one of another task mark nothing.
- **The writer refuses every item event on it** (`synthesized`): `set_status`, and `emit` of
  `item.*` or `pr.merged` with its id, `item.edited` and `item.moved` included. `add` under it is
  allowed while it is not final (its children decide its status, so a new pending child takes a
  `ready` or `merged`-bound parent back to `working`), and refused once it is (`final parent`); a
  `deps` naming it is allowed (a derived `merged` satisfies it), and an `item.dropped` of a child
  that would take it to `dropped` while a live item has it in `deps` is refused
  (`has dependents`), as dropping it would be. Its title and deps are not edited either
  (`item.edited` is refused like the rest). The set is kept in the
  snapshot's `writer.synthesized`, so a writer going on from the offset knows it.

The rule adds a field (`synthesized`) and changes no replay of a log that lacks it, so
`REPLAY_RULES` stays 1: a snapshot an older engine built of such a log is still exact. A log
that holds the field is not: an older engine neither derives nor keeps `writer.synthesized`, so
one write of its leaves a snapshot that this engine goes on from as if nothing were made up
(`rebuild` repairs it). Do not mix engines on one task.

**Numbers that are not ids.** The leading numbers of a checklist are its ids only when reading
them so gives no id twice — the exact test is that reading itself: no number on two lines (a
version written as `2.5.5 — …` on several), no line with a number a parent was made up as above
it (`1.1`, then `1.`: `1` made up first), no number an earlier unnumbered line took as its next
free id (`- [ ] Setup` = `1`, then `1. Build`), and no sub-items numbered again from 1 under a
numbered item (`1. Stage` with `1. step` under it). A dotted number whose parent is missing is
not a reason: its parent is made up (Synthesized parents). A checklist that fails the test is
read **in file order, the whole of it**: every item gets the next free id under the item it is
indented under (`1`, `2`, and `2.1` under `2`), its whole text, the number included, is its title
(`2.5.5 — speed`), and nothing is made up — made-up parents belong to the numbered reading only,
so such an import has no `synthesized`. Its `plan.imported` carries `ids: "file-order"` (the only
value; absent from the numbered reading, so a checklist that reads as numbered imports byte for
byte as before this rule). The mapping is the import's `item.added` lines, each id with its line's
title, as in the numbered reading; the reading is a function of the file alone, so a renderer that
parses the unchanged file again gets the same ids (`parse_checklist`). An edit can switch the
reading either way and so renumber every line, those above it included (a line added that
repeats a number turns a numbered checklist into a file-order one; the last repeat removed turns
it back): a renderer compares each line's title with its item's (the `item.added` mapping) before
it writes a mark, as for any edited title.
A chunk's `plan.md` is read the same way (its sub-items are numbered under the brief's item
anyway); `ids` names the reading of the checklist the `source` names, not a chunk's. A migration
matches a brief's line to an item of such a checklist by its title only (the title, or the title
that starts with it and a space): the number a line starts with is part of a title there, not an
id.

**Made-up parents do not regroup lines.** Only a missing number is made up; a line that has an
id keeps it. So in a checklist whose first line is unnumbered (`0.1 Setup` under `### Stage 0`:
a zero part, so the next free id, `1`), the `1.1` lines below a `### Stage 1` heading are
sub-items of that line, not of a made-up `Stage 1` (and `add` under it is refused once it is
merged); an unnumbered line between numbered groups (`3.2a`) takes the next free top-level id,
which a later `N.1` then uses as its parent.

**Rendering marks back** (the checklist as a projection of `plan.json`) needs no more than this:
the import's `item.added` lines record each id with its title and `source`, and `parse_checklist`
gives every line of an unchanged checklist the id it gave it at import, so a renderer re-parses
the file, matches each line to its item by id, and sets the line's mark from the item's
`status` in `plan.json`. Made-up parents are not lines of the checklist; an item added later
(`item.added` without a `source`) is one once `plan add` has written its line (below).
`lipok.py` is that renderer (its usage, "marks rules"): after a command records a status change,
and on `plan render`, it writes `[ ]` for `pending`, `[~]` for
`handed_out`, `working`, `blocked` and `decision`, `[>]` for `ready` and `[x]` for `merged` (an
`[X]` is kept), and leaves the mark of a `dropped` item as it is. It renders only the checklist
the absolute path `task.json` names, when its base name is the import's `source`; a line whose
title is no longer its item's (edited by hand, or added by hand since the import) keeps its mark
and is named in a `STATE marks:` line. Only mark characters change; the file is replaced
atomically, only when a mark changes, and never created. The one other write is `plan add`'s
(its usage, "checklist line"): the new item's line, under its parent in its siblings' form, mark
`[ ]`, written only when the checklist parsed again reads it as the item and every other line as
before; else one `STATE marks: <file>: no line written for <id>: <reason>` line. The engine
itself never writes the checklist.

**An unfinished import** is the `item.added` lines carrying a `source` after the log's last
`plan.imported` (or in a log without one); a log with no `plan.imported` at all — missing, or
holding history events only, say `task.created` or the `session.*` lines of a session registered
first — is not imported either. Every writer of a plan-changing event checks this under the plan's
lock and finishes the import first: from the `source` its lines name, it appends the items replay
does not have yet (and the status event of a marked one still `pending`) and then
`plan.imported` (counting the whole import). It finds the source as the plan `task.json` names
when that file has the source's name (or as the checklist an import is given). A log that names
no source is imported from scratch: a task that ran before its log existed (it has the files of
an older Lipok: a folder under its `chunks/`) is migrated — a writer that cannot migrate refuses
it (`needs migration`) and writes nothing, and so does a log whose unfinished import is a
migration's (its records carry `migrate:` keys: `migrate` finishes it); any other imports the plan its `task.json` names, or
writes `plan.imported` with `items: 0` and a null `source` when it names none (no `task.json`,
or an empty `plan`) or the plan it names has no Progress section. A `plan` that is not an
absolute path to a file (a relative one would depend on the folder the writer runs in, so two
writers could disagree) is refused (`no plan`) and nothing is written: a person names the file
(`lipok.py plan import --plan FILE`; its marks render once `task.json` names its absolute path,
`task-set plan=<path>`). Lines already in
the log stay. When that source is gone or no longer holds the items already added (their ids and
titles), the writer stops with an error (`unfinished import`, `source changed`) and changes
nothing, for a person to decide. History events need no import and do not trigger one.

**Migration** is that import for a task that ran before its log existed: for each item, in id
order (a parent before its children), its `item.added` and, when it is past `pending` and not a
made-up parent (Synthesized parents: its `item.added` only, and `plan.imported` names it), **one**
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

**What `migrate` reads** (Lipok 1.1.0's files; it changes none of them and adds only
`events.jsonl` and `plan.json`), and the records it writes, in this order:

| File, field | Record |
|---|---|
| `task.json` `title` | `task.created` (`title`) |
| the checklist of the plan `task.json` names (`plan`, an absolute path; or the plan `migrate` is given), read by `parse_checklist` | per item `item.added` (`id`, `title`, `source` the plan's base name), and its mark's status event: `[~]` `item.handed_out`, `[>]` `item.ready`, `[x]` `item.merged`; a ready or merged one with `pr` and `sha` when its line names exactly one `#<n>` and one commit hash (7 to 40 hex digits, at least one digit and one letter; with several, the one hash after the line's last `MERGED`, as the 1.1.0 Manager writes `MERGED <date> <merge sha>` after the head) |
| `chunks/<K>/brief.md`, the `- [m] …` lines under `ITEMS:` | the item each names gets `chunk` `K` and the chunk's `lane` on its status event (a later chunk naming it again wins), and `owner` the lane's `worker` while `K` is the lane's chunk and the item not final; a `pending` item named so gets `item.moved` instead. A line names the item whose title is its text, else the one whose title starts with its text and a space (a line annotated since, `Title = #21 OPEN`), else the one whose title starts with its leading number (`2 Title`: such a line has a file-order id, `parse_checklist` reads no number without `.`, `)` or `:`), else (when no title starts with that number) the item with that number as its id; a line naming no item, or two, is passed over |
| `chunks/<K>/plan.md` (its Progress checklist, by `parse_checklist`), when the brief names exactly one item | its lines as sub-items of that item (`source` `plan.md`), ids next free under it after its own children in the checklist (and earlier chunks'), in chunk and file order: `[x]` merged (`pr` and `sha` from the line; else the `PR:` of its report, or the lane state's `pr`, when that PR is booked), `[>]` ready (`pr` from the line, its report or the lane state; `sha` the report's `HEAD` when its `PR:` is that PR, else the line's), `[~]` handed out, `[ ]` pending (`item.moved` with the chunk and lane) |
| `chunks/<K>/lane-state.md` (`lane`, `slug`, `status`, `attempt`, `pr`) | the chunk's `lane` (else the lane whose state names `K`); its item — the one plan.md line naming `slug` as a word before any `deps:` (or, of several, the one that starts with it) — `WORKING`, `REVIEWED` or `PAUSED`: `item.started` (`attempt`); `DECISION` / `BLOCKED`: `item.decision` / `item.blocked`; `MERGED` / `DROPPED`: `item.merged` / `item.dropped`; a `[x]` mark stays merged, and `[>]` (or the lane's READY PR) wins over working, decision and blocked |
| `chunks/<K>/reports/<slug>.md` header (`PR`, `HEAD`, above its first `---`) | `pr` and `sha` as above, for the one plan.md line naming `<slug>` |
| `lanes/<N>/state.md` `pr`, `pr-status: READY` | the chunk's item with that PR is ready |
| `chunks/<K>/` itself; `done.md`, or the lane state's `chunk-status: DONE` for its chunk | `chunk.handed_out` (`chunk`, `lane`); `chunk.done` |
| `lanes/<N>/state.md` `worker`, `paused` | `lane.deployed` for a lane with a worker; `lane.paused` for `paused: yes` |
| `lanes/<N>/state.md` `booked` | a ready item (checklist or chunk line) whose PR is booked is merged (the PR was booked before its mark was set; its merge commit unknown); `pr.merged` (`pr`, no `id`) for each booked PR no merged item carries |
| `task.json` `status: closed` | `task.closed` |
| — | `plan.imported` (`items` all the items above, `source` the plan's base name, null with no items; `synthesized` the made-up parents of the checklist and of chunk plans, in id order, when there are any; `ids: "file-order"` when the checklist's numbers are not ids) |

Every record carries `migrated: true` and the key `migrate:<event>:<what>` — the item id, the
chunk, the lane, the PR number or the task (`migrate:item.merged:2.3`,
`migrate:chunk.done:K1`, `migrate:plan.imported:t1`) — built from the files alone, never from a
time. **What it cannot know**, it leaves out or approximates, and says so here: the times
(every `ts` is the migration's, `migrated: true`), the order and the number of past transitions
(one status event per item, so `writer.attempts` counts one `item.started`, not the lane
state's `attempt`), who added an item (`added_by` null), deps (written as prose in 1.1.0), the
owner of a finished item or of an item of a chunk that is not its lane's current one, the PR or
commit of a line that names none or several, an item dropped that is not its lane's current
one (1.1.0 marks it in prose; its checkbox mark is read), and a chunk dropped (its
`chunk.handed_out` only: there is no event for a dropped chunk). Sub-items of a chunk whose brief names several items (or none) are
not written: such a chunk has no one parent for them; their merged PRs are its `pr.merged`
history, and they are not migrated as items. A brief that names a made-up parent gives it no
chunk or lane (it has no events of its own), and a chunk's `plan.md` may have made-up parents
too: they are sub-items under the brief's one item, like its lines. A chunk's lines do not belong to the task's checklist (their `source` is
`plan.md`).

**A plan file that is gone.** When the plan `task.json` names is an absolute path and nothing is
there any more, on a volume that is there (a missing drive root or share, or a path whose
nearest existing folder is `/Volumes`, `/media`, `/mnt` or `/run/media` or a folder in one of
them, is a volume not mounted now, not a plan gone: `no plan`; a nearest existing folder that is
itself a mount point is a volume that is there), and `migrate` is given no plan, the items come from the chunks' briefs instead,
and everything else from the same files as above:

| File, field | Record |
|---|---|
| `chunks/<K>/brief.md`, the lines under `ITEMS:` up to the brief's next field (`AREA:`, or any other field of the worker brief: `CHUNK`, `TITLE`, `CONTRACTS`, `LANE-STATE`, `MANAGER`, `PROFILE`, `RULES`, `ITEM PROFILE`, `ENV`, `PLAN`, `MEMORY`, `REPO`, `BASE`, `MAIN CHECKOUT`, `PREVIOUS PR`, `KNOWN`, `DONE WHEN`, `SCOPE`, then a colon) | one item per distinct text (a line `none` is none; the same item annotated differently in two briefs, `Title` and `Title = #21 OPEN`, is two items: the text is the only identity a brief gives), in chunk order (`K1`, `K2`, …) and line order: ids `1`, `2`, `3` (file order, no number read: `5 Fonts` is a title), the text its title; a `- [m] text` line gives its mark, an unindented line without a box (`4 Renderer`, as some briefs list them; a plain `- ` before it left out) the mark `[ ]`; an indented line without a box is the item's continuation (`  findings: …`) and passed over; an indented `- [m] text` is an item like the others, at the top
level (a brief has no hierarchy to read). An item listed by several chunks is one item: its chunk and lane are the last chunk's, and so is its mark. Its `item.added` carries `source` `briefs (plan file missing: <base name>)` — the plan's base name only, never its path |
| the mark | as a checklist's: `[~]` handed out, `[>]` ready, `[x]` merged, `[ ]` pending (`item.moved` with the chunk and lane); a ready or merged one with the `pr` and `sha` its text names, as above |
| `chunks/<K>/done.md` (or `chunk-status: DONE`) of the item's chunk | the item is `merged` when its mark left it short of that: a brief's marks are its hand-out's and 1.1.0 never updated them, so a done chunk is the record that its items were finished. Its `pr` and `sha` only when its text names them |
| `chunks/<K>/plan.md`, lane state, reports, lanes, booked PRs | as above: the sub-items of a chunk whose brief lists exactly one item, under it |
| — | `plan.imported` with that same `source` (no `ids`: the ids are no reading of a file) |

A chunk with no `brief.md` gives no item (its chunk record still comes from its folder, its
booked PRs from the lanes). A task whose plan file is gone and whose briefs list no item is refused
(`no plan`: `<base name>, the plan task.json names, is gone and no chunk's brief.md lists an
item`), nothing written; so is a plan named by a relative path that is not there (it may be
elsewhere: `migrate` is then given the plan). **What it cannot know** besides the above: an
item's place in the lost plan, and so its number and its parent (every brief item is a top-level
item); an item no brief lists (an item of the plan never handed out); the status of an item of a
chunk that is not done other than the brief's mark (which says handed out, even when it finished)
and the lane state's for a chunk's plan line; an item of a done chunk dropped in prose (merged);
the PR of an item whose text names none. The plan file found again later changes nothing: a
migration that finished is not run again (Once only), and one that died from the briefs is
refused when the plan is back (`source changed`: its items' source is the briefs, not the file),
for a person to settle; with the file gone again, the next run finishes it.

**Once only.** A log that holds the migration's `plan.imported` (its key) is migrated:
`migrate` appends nothing again, whatever the 1.1.0 files say since. A log with a plan of its
own — an import's `plan.imported`, or items or chunks no migration wrote — is refused
(`already imported`); history alone (a session registered first) is not a plan, and the
migration's records follow it. A migration that died left keyed records and no `plan.imported`:
the next `migrate` reads the files again and appends the records whose keys are not in the log
(a status event the files now give differently is appended beside the first, and the last
wins); an item it would add again under another title (a line inserted in a chunk's
`plan.md` since moves the ids after it) (or from a plan of another name) is refused (`source changed`), nothing appended, for a
person to settle; until then every writer of the plan refuses (`needs migration`). A refused
migration writes nothing: no log and no `plan.json`. A `migrate:` key is a migration's: any
other writer is refused it (`bad field`). Two migrations, or a
migration and a live command, at once: the lock orders them, keys keep each record once, and
a live command's own records stay (tested with two processes migrating beside a third
writing). A refusal of the checklist or of a chunk's `plan.md` (`bad checklist`, naming the
file; also any 1.1.0 file of the task that is not UTF-8), a plan that is gone with no brief
listing an item (A plan file that is gone), not UTF-8 or named by a
relative path (`no plan`: `migrate` is then given the plan, `migrate(…, checklist=FILE)`) or a
`task.json` that is not an object (`bad task.json`) migrates nothing, for a person to settle. **Keys**: every record is
keyed, so the plan holds one key per migrated record (the fixture of `tests/fixtures/state/migrate`:
20 items, 5 chunks, 3 lanes and 2 PRs no item carries make 55 records, 55 keys), and keys do not
expire.

### Idempotency keys

A writer that may run the same command twice — a retry after a timeout, a line handled twice, a
migration run again or racing a live command — gives its event a `key` naming that command
(`book:32`, `chunk:t1/L1/K1`, `migrate:item.added:3.1`). A key is 1 to 200 printable ASCII
characters without a space (`!` to `~`); it is chosen by the writer, stable across re-runs of
the same command, and means the same command whatever event carries it.

- **A key is taken** when a record of this task (its `task` is the log's) carries it as a
  valid key, whatever its event and whether replay applied it. A record of another task, or one
  whose `key` is not a valid key (a hand edit), takes none.
- **The writer checks it under the plan's lock**, against the log as read under that lock (the
  snapshot and every record after its offset, so a key a writer appended before it died without
  a snapshot is seen), **before any rule that reads the state** (transitions, ids, the import):
  an event whose key is taken is not appended at all, and the writer returns `duplicate`. (What
  needs no state is checked first: the vocabulary and the fields, `set_status`'s status, the
  task's folder.) A retried `add` gets `duplicate`, not the id its first run gave: a caller
  that needs the id finds the item through the record carrying its key in the log. So the same command run
  twice leaves one event, even when the second run would now be refused (`set merged` twice: the
  item is final the second time). An event that is refused appends nothing and takes no key: the
  command can run again once it is allowed.
- **Several records in one write** (a migration): each record whose key is taken is passed over
  and the others are written; two records of one write never share a key.
- Keys do not expire: a key is taken for the life of the log.
- Two writers with the same keyed command at once: one appends, the other finds the key under
  the lock and appends nothing (tested with two processes).
- A key is seen in whole records only. A torn last line is not read (Reader rules), so a key in
  it is not taken: a retry is appended, glued onto the fragment, and when the fragment was a
  whole record missing only its newline (which `append_line` never leaves: its one write holds
  the newline) both records stand in the log. Replay does not remove the second.

### What the commands record

The commands of `lipok.py` that change a task append these records through `emit`, `add`,
`set_status`, `import_plan`, `migrate` and the session writers (the write API), keyed as noted
below with what makes each unique, so a command run again records nothing twice. A chunk key is `<task>/L<lane>/<chunk>`; an item key
(a lane item's, as the lane state holds it) is `<chunk key>/<slug>#<attempt>`. Every record of a
command has the role given here and a null `session`, except the `plan` commands', which carry
`--role` (default `manager`) and `--session` (default none); `plan add`'s item records that
session as `added_by`; and the `session.*` records, which carry the session's own id and role
(Session writes).

| Command | Role | Records (key) |
|---|---|---|
| `task-new` | `manager` | `task.created` (`title`; `task-new:<task>`), then the import of the plan `task.json` names (`import_plan`; `plan.imported` with `items: 0` and a null `source` when it names none). The import's records carry no key |
| `task-close` | `manager` | first `watch.stopped` for each watcher of the task it stops or reclaims (`watch-stopped:<record id>`), then `task.closed` (`task-close:<task>`), then `session_ended` for every session registered to the task that has not ended (the Manager and each lane's worker; one the engine refuses is its own `STATE` line, the others are still ended). A replaced worker or Manager is ended only here |
| `task-set manager=<id>` | `manager` | `session_register` of `<id>`: role `manager`, the task, and the folder `task-set` runs in; for a session that runs, a sign of life. No other key, and not `manager=none`, records anything |
| `set <lanes/N/state.md>` of `worker` or `worker-dir` | `worker` | `session_register` of the lane's worker once the lane state names both: role `worker`, the task, the lane, and `worker-dir` as its folder. A set of any other key records nothing |
| `chunk` | `manager` | `chunk.handed_out` (`chunk`, `lane`; `chunk:<chunk key>`), then, when the chunk's `brief.md` is written, `item.handed_out` (`id`, `chunk`, `lane`, `owner` the lane's `worker`; `chunk:<chunk key>:<id>`) for each item its `ITEMS:` names that is not final and not out to this chunk and lane already; `item` writes them, with the same keys, when the brief came later |
| `item` | `worker` | `item.dropped` for the lane item it replaces when that one's lane state is `DROPPED` (`drop:<item key>`; when the item is the lane item's own line, the lines under it that are not final first, deepest first, `drop:<item key>:<id>`); the chunk's hand-out, as `chunk`; the lane item's sub-item (below); `item.started` (`id`, `attempt`, `chunk`, `lane`, `owner`; `item:<item key>`) |
| `bump` | `worker` | the lane item's sub-item (below), and `item.started` at the lane state's new attempt (`item:<item key>`) |
| `verify-pr --lane`, on `VERIFY OK` | `manager` | `pr.verified` (`pr`, `sha` the PR's head, `verdict` `OK`, `id` when the lane item maps to an item; `verify:<pr>:<sha>`), then `item.ready` (`id`, `pr`, `sha`; `ready:<pr>:<sha>`) when it maps to one; verified again on the same head after the item left `ready` (a `BLOCKED` after READY, answered), `item.ready` again under `ready:<pr>:<sha>#<n>` (n from 2) |
| `book`, on `BOOKED` | `manager` | `pr.merged` without an `id` (`pr`, `sha` the merge commit's first 7 hex digits; `book:<pr>`), then `item.merged` (`id`, `pr`, `sha`; `book:<pr>:item`) for the item, not final, whose `pr` it is — of several, the lane's item when its lane state names the PR and it is one of them, else the one that is a sub-item of all the others, else none (a `STATE` line names them); with no carrier, the lane's item when its lane state names the PR; then the parent lines above it (below) |
| `merge`, on a merge or a PR merged already | `manager` | what `book` records (it ends by running `book`); a refusal, or `NOT MERGED` after `MERGE OK`, records nothing |
| `line … CHUNK_DONE` | `manager` | `chunk.done` (`chunk`, `lane`; `chunk-done:<chunk key>`) unless the plan has the chunk done; the chunk's last lane item dropped as `item` drops it; then, for each item its brief names (deepest first), `item.merged` (`chunk-done:<chunk key>:<id>`) once every sub-item of it is `merged` or `dropped` and one at least is merged with a PR: it carries the `pr` and `sha` of the merged sub-item with the highest PR number. Made-up parents are not counted as sub-items, and a line under a finished lane item's own line counts as finished with it. A brief item that does not qualify stays as it is (one `STATE` line names each with the reason, then all of them with their titles, `UNMERGED in the plan: …`); the line sent again later merges it then. Last, the parent lines above the brief's items (below) |
| `line DECISION\|BLOCKED <key>` | `manager` | `item.decision` or `item.blocked` (`id`; `<decision\|blocked>:<line key>:<id>#<n>`, n counting the times that line put the item there) for the lane's item when the key is an item key; for a chunk key or none, for each item the chunk's brief names that is out and not finished (its hand-out recorded first when the brief came after `chunk`, with `chunk`'s keys). An item already in that status is passed over |
| `line ANSWERED` | `manager` | for each item of the lane's chunk, out to this lane, that waits on a decision or is blocked: `item.answered` when it was started since its hand-out, else `item.handed_out` to the same chunk and lane (`answered:<id>#<n>`) |
| every `line` (not a `LATE` one) | the session's | `session_seen` of the lane's worker (`ANSWERED` excepted: the Manager's own mark), registering it when the lane state names its folder and it has no session file yet; and `session_seen` of the Manager that `task.json` names, when it is registered and has not ended |
| `plan add` | `--role` | `item.added` (`plan-add:<parent>:<first 32 hex of sha256 of parent, title, sorted deps>`, or `plan-add:key:<K>` with `--key`) |
| `plan set` | `--role` | the event `set_status` takes the item to `working`, `blocked`, `decision` or `dropped` with (`plan-set:<id>:<status>:<events>`, `events` the plan's count when the command read it); on `dropped`, then the parent lines above the item (below) |
| `plan import` | `--role` | a migration (`migrate`) for a task with no `plan.imported`; else `import_plan` of `--plan FILE` or the plan `task.json` names into a log with an empty import. The migration's records carry its `migrate:` keys, the import's none |
| `gate-run` | `worker` | `gate.passed` (`verdict` `PASS`) or `gate.failed` (`verdict` `KILLED`, `TIMEOUT`, `INVALID`, `FAIL` or `RESULT MISMATCH`), with `sha` (`gate:<job>`), in the log of the repository's active task; nothing without one |

- **A lane item is a sub-item** of the brief's item it works: the brief's one item, or, of
  several, the one the lane item's line names: by its title, whole anywhere in the line, or by
  its id right after the slug (`<slug> — 5.1: …`, `5.1 …`, `(5.1) …`; an id with no dot needs a
  mark, `2: …`, since `2 more tests` is a count). It is never guessed: `5.1` is not `5.10` or
  `5.1.1`; a line led by an id that holds another item's id too, an id against a whole title, two
  titles, and a number that another item's title keeps (Numbers that are not ids) name none, and
  the `STATE` line of `item` then lists the ids and titles that would. When it has none yet,
  `item` and `bump` add it with `add` under that item (`item.added`, no `source`, key
  `item-added:<chunk key>/<slug>`; its title the lane item's line, led by `<slug> — ` when the
  line is not led by the slug already; `plan_version` raised), then write its `item.handed_out`
  to the chunk and lane. So a lane item's PR readies and merges that sub-item only, and the
  brief's item is merged by `CHUNK_DONE` (above). A lane item of a brief of several items, in
  flight with no sub-item (a migrated 1.1.0 task), gets one, and its `item.started`, from
  `verify-pr --lane` or `book`. A lane item that maps to no item records its history events only.
- **A plan's own parent line** that no brief names (a stage of the checklist, `1. Contract`) is
  merged with its last sub-item: when all its direct sub-items are `merged` or `dropped` (made-up
  ones by their derived status) and one at least is merged, `CHUNK_DONE`, `book` and `plan set …
  dropped` write its `item.merged` (`sub-items-merged:<id>`) with the `pr` and `sha` of the merged
  item under it with the highest PR number, then look at the parent above it. A parent that a
  chunk holds or a brief names waits for its own `CHUNK_DONE`; one that is `blocked` or waits on a
  `decision`, or has no PR under it, stays as it is. A merged parent is final: later work in that
  stage is a new item elsewhere (`final parent`). The merge is recorded, not derived at replay as
  a made-up parent's status is: a parent of the checklist has events of its own, which set its
  status (Replay), and whether a brief names it is in the chunk's files, not in the log, so
  replay could not tell a stage from a brief's item that waits for its `CHUNK_DONE`. So
  `REPLAY_RULES` stays 1 and every older log and snapshot reads as before; a stage an older
  version left behind is merged by its chunk's `CHUNK_DONE` sent again.
- **First touch.** Every command above but `task-new` and the `plan` commands migrates a task
  (`migrate`) before it records, when the task has no `plan.json` or its plan has no
  `plan.imported`. `plan add` and `plan set` answer `NO PLAN` for a task with no plan imported;
  `plan import` is that migration.
- **Never the command's result.** A refusal or an error of the engine is one
  `STATE <what>: <reason>` line on stderr; the command's own output and exit code stay what they
  were.
- **Marks.** After it records, a command that changes an item's status renders the checklist's
  marks (Rendering marks back); its failure is a `STATE marks:` line, never the command's.
- **Not written by any command yet:** `item.moved`, `item.edited`, `pr.opened` and `lane.*`.
  Lines other than `DECISION`, `BLOCKED`, `ANSWERED` and `CHUNK_DONE` record only the sessions'
  signs of life; `task-set` and `set` of other keys record nothing.

## The plan (`plan.json`)

A snapshot: what replaying the task's log gives, written whole and atomically by the one writer that
holds the lock on it (`plan.json.lock`, the lock `lipok.py`'s `file_lock` takes on `plan.json`). The
log is the truth; a lost, stale or unreadable `plan.json` is rebuilt by replaying the log. Every
writer of an event, a history event included, rewrites `plan.json` after its append, both under the
plan's lock, so the snapshot keeps up with the log. It is current when its `events` equals the
`records` count `read_events` gives for the log; a reader that finds any other count (a writer that
died between the two) replays. (A rewrite of the log that keeps its record count is not detected
this way; its writer replaces the snapshot in the same lock.) A reader or writer that wants to
avoid reading the whole log goes on from the snapshot instead (From the offset, below).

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
  "events": 29, "applied": 17, "ignored": 5, "unknown": 1,
  "keys": [ "book:41" ],
  "log": { "segment": 0, "offset": 4421, "rules": 1, "tail": "282add73…", "plan": "041449fa…" },
  "writer": { "attempts": { "1": 1 }, "started": [ "1" ], "unfinished_import": [],
              "imported_source": "PLAN.md" }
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
- `keys`: the idempotency keys taken in the log (Idempotency keys), sorted.
- `log`: where in the log the replay ended. `segment` is the log file it ended in, by its
  number (Segments: `0` is `events.jsonl` while the log has no sealed segment); `offset` the
  bytes applied in that file, always up to and including a newline (a torn last line is not
  applied, so `offset` stops before it); `base`, only when `segment` is past 0, the bytes of the
  segments before it (so `base + offset` is the position in the whole log, and a snapshot of a
  log of one file is what it was before segments); `rules` the version of the replay rules the plan
  was built with (`REPLAY_RULES`, raised with any change to the vocabulary replay applies, to
  how it applies or counts it, or to the reader rules, so a snapshot an older engine built is
  replayed in full); `tail` the
  SHA-256, in lower-case hex, of the 64 bytes of the whole log before the position (fewer when
  it is under 64; of no bytes when it is 0); `plan` the seal: the SHA-256 of the file's canonical text with
  `plan` set to 64 zeros (`dump_plan` computes it, so it is in the file only: a plan `replay`,
  `replay_log`, `current_plan`, `rebuild` or a writer returns has no `plan` key; `load_plan`
  returns the file as it is). The seal catches an edit that bypasses `dump_plan` (by hand, by a
  tool); it is not a signature: code that rewrites the file through `dump_plan` seals it anew. Null in `replay(records, task)`, which has records and no file.
- `writer`: what the writer's rules read from the log besides the plan, so that a writer going
  on from the snapshot reads no record before the offset: `attempts`, each item id with the count
  of this task's `item.started` records for it (applied or not; the next attempt is one more);
  `started`, the ids with an `item.started`, or a migrated `item.ready`, `item.blocked` or
  `item.decision`, after their last `item.handed_out` (the `item.answered` rule), in id order;
  `unfinished_import`, `{id, title, source}` of each `item.added` with a source after the last
  `plan.imported` (An unfinished import); `imported_source`, the `source` of the first
  `plan.imported` that has one (null when none: `already imported`); `synthesized`, only when
  there is one, the made-up parents in id order (Synthesized parents). Records of another task
  count in none of them.
- **Still schema 1.** `keys`, `log` and `writer` were added after the first version of this
  page, and `log.base` with segments; a reader that predates them ignores them, as it ignores any field it does not know. Like
  everything in `plan.json` they are a pure function of the log file: the same log gives the same
  bytes, built in full or from an offset.

### From the offset

A writer (and `current_plan`) reads `plan.json`, and only the log's bytes after its `offset`:

- It goes on from the snapshot when `plan.json` is the canonical text its seal (`log.plan`)
  names — not edited since its writer wrote it —, a schema-1 plan of this task with `keys`,
  `log` and `writer` of the shapes above (every item with its twelve keys, a status of the
  list, a parent that is its id's), the `rules` it knows and a `base` exactly when `segment` is
  past 0, and the log still holds what the snapshot was built from: `segment` is one of the
  log's files, the segments before it still hold `base` bytes in all (a record appended to a
  sealed segment after it was sealed changes that: Segments), the file is at least `offset` bytes
  long, the byte before the position is a newline, and the 64 bytes of the whole log before it
  hash to `tail`. It then applies the records after `offset`
  as replay would — `offset` is a line start, so they are read by the same rules (Reader rules):
  a fragment left torn at the offset and the record later glued onto it make one glued line
  there, read back as a full read reads it.
- Otherwise it replays the whole log: no `plan.json`, one that is not JSON or of another shape
  (an older writer's, without `log`), one edited by hand (its seal fails), another task's, older
  replay rules, a segment the log does not have or segments before it that no longer add up to
  its `base`, or a log that
  is shorter than `offset`, or whose bytes before it changed (truncated, rewritten or replaced:
  **offset-mismatched**). The next snapshot is then written from the full replay.
- A hand edit of the log that leaves the bytes before `offset` as they were is not seen this
  way (the snapshot is trusted up to its offset); `rebuild` replays in full whatever
  `plan.json` holds, and is the repair after such an edit.
- `plan.json` is written only by the writer under the plan's lock; a reader that finds records
  after the offset applies them in memory and writes nothing.

So a write reads the 64 bytes before the offset and what follows it, twice (before its append,
and after it for the snapshot), and parses and writes `plan.json`: its cost grows with the new
events and the size of the plan, not with the number of records in the log (measured: 247 log
bytes read per `emit` on a 5 000- and on a 50 000-event log; tests/state.sh prints the times).
The plan holds every key taken, and keys do not expire: a log whose events are all keyed (a
migrated task) makes `plan.json`, and so each write, grow with the number of keyed events.
Segments do not change this (the keys of a sealed segment stay taken, through the snapshot).
On a log of segments a write also lists the task's folder and reads the size of each sealed
segment (to check `base`): measured, on a log of 62 segments and about 88 000 events, 247 log
bytes read per `emit`, and 259 for the write after a seal (tests/state.sh prints the times).

### Segments

The log does not grow as one file without end. A writer **seals** the live file once it holds
`SEGMENT_LIMIT` bytes (8 MiB) or more, and the log goes on in a new one:

- **Names.** The live file is always `events.jsonl`, the one every appender writes to. A sealed
  segment is `events.<n>.jsonl`, `n` from 0 up, in the order they were sealed. The live file is
  numbered one past the last sealed one (`0` while there is none: a log of one file, as before
  segments, is segment 0 and reads and writes as it did). So `events_path` and every appender
  keep their path, and a log no writer has sealed has no other file. Sealed segments are read
  in their numbers' order, then the live file.
- **One log.** A reader reads the segments as one file, their bytes in order (`read_events`,
  `replay_log`, `rebuild` and a full replay): every count, record and plan is what that
  concatenation would give, the Reader rules included. A reader that lists the segments
  lists them again after it read them, and reads again when they changed (a seal in between).
- **When.** Only a writer seals, under the plan's lock, after its snapshot: when the live file
  is `SEGMENT_LIMIT` bytes or more, the snapshot ends in it, and it ends with a newline (a torn
  end is not sealed; the next record, glued onto it, ends it whole). It renames `events.jsonl`
  to `events.<n>.jsonl` and writes `plan.json` again: the snapshot, the checkpoint, then sits
  at offset 0 of the next segment with `base` the bytes sealed, and covers the sealed segment
  to its end. The next append creates the live file. A rename Windows refuses (a reader holds
  the file open without sharing its deletion) is tried for a second and then left to the next
  writer; the write itself has landed. `SEGMENT_LIMIT` is a module constant; the environment
  variable `LIPOK_STATE_SEGMENT_BYTES`, a positive integer, replaces it, and exists for tests.
- **A crash** at any step leaves a log every reader and writer reads right: before the rename
  nothing has changed; after it, `plan.json` still ends at the end of the segment now sealed,
  which is a position of the log as good as the next segment's start (a reader goes on from it,
  and the next writer rewrites it).
- **A late record.** `append_line` takes no lock, and an appender that opened `events.jsonl`
  before the rename writes after it into the same file, now sealed (a descriptor follows the
  file on Linux, and on Windows, whose appenders open it sharing its deletion). The record is
  kept: it is the last record of that sealed segment, read there by every reader. A snapshot
  made before it no longer describes the log, since the segments before its own no longer add
  up to its `base`, so the next reader or writer replays in full, and the next snapshot holds
  it. Its place is in file order, the end of its sealed segment: replay applies it before every
  record of the later segments, also those written before it in time, so a plan event among
  those can override it (an `item.answered` that lands late is applied before an
  `item.blocked` the writer put in the new live file). (The commands of this engine append only under the plan's lock, so none of theirs is
  late; tests/state.sh races lock-free appends against two sealing writers and loses none.)
- **A reader that keeps what it read** (a served page) goes on with `read_events_from(path,
  end, tail, starts)`, passing what its last call returned, across seals; it reads the whole
  log again when `end` comes back `None` (the log is shorter, rewritten or replaced, or a late
  record moved a segment). It does not open `events.jsonl` alone: after a seal that file is
  the live segment only.
- **Never deleted.** No writer deletes or rewrites a sealed segment; a sealed segment is part
  of the log for its life, and a log's keys stay taken in them. Pruning old segments is not part
  of this schema.
- An engine that predates segments reads `events.jsonl` alone: on a sealed log it sees only the
  live file. Every reader of a task's state uses one engine.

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
  ids; an `item.edited` that carries neither a non-empty `title` nor a `deps` list of ids, or
  either of the wrong type; a field of the five-field rule of the wrong type (a `pr` that is not a positive integer,
  a `lane` that is a negative number, …) on any item event, which rejects the whole event (a
  field outside those five is checked on no other event: `deps` on `item.ready` is passed
  over); an event without a string `task`, or of another task than the plan's.
- Replay does not check that `deps` name items that exist or form no cycle: the writer that adds
  an item checks that.
- **Deterministic.** The same log gives the same `plan.json`, byte for byte: nothing in it
  depends on the time, the machine or the replaying process, nor on whether it was replayed in
  full or from an offset (From the offset).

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

One field outside the table is read: `provider` (string), the usage provider the session runs on,
for the usage guard ([docs/usage-guard/core.md](../usage-guard/core.md), "Suspension";
`session_provider` in `lipok_usage.py`). It is optional: missing or empty means `claude`. No Lipok
command writes it today; `lipok_state.py`, the registry's own reader, ignores it.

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
- **What updates what.** Every time a session is heard from, its writer (`session_seen`)
  rewrites `last_seen` in the file, and appends nothing to the log (`lipok.py` calls it on every
  `line` the Manager runs: What the commands record). It appends
  `session.seen` only when the session comes back after a silence of an hour or more (the
  previous `last_seen` an hour or more before now, or not a time): so the log gets at most one
  `session.seen` per session per hour, and never one per `ALIVE`. `session.registered` is
  appended when the file is created and `session.ended` when its `ended` is set, each once; a
  session registered with a null `task` gets its `session.registered` in the log of the first
  task it is set to, when that is set (`session_register` again with a `task`: the write API's
  only way to set a session's task; a task once set is not changed).
- **Which log.** A `session.*` event goes to the log of the session's `task` at the time it is
  written; a session whose `task` is null has no log to write to, and its file alone records it.
- **One writer at a time.** A writer that reads a session file and writes it back (`last_seen`,
  `ended`, `task`) holds `file_lock` on it (`<id>.json.lock`) across both, so a `last_seen`
  update never loses an `ended` written in between. Its `session.*` event is appended inside
  that lock, before the file is written, with a key (Session writes, below), so a retry after a
  crash between the two appends nothing again; the hour of silence is judged from `last_seen`
  read under the lock, so two writers cannot both log one `session.seen`.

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
- A log of segments is read as one file: its sealed segments and then `events.jsonl`, their
  bytes in order (Segments).

## The read API (`lipok_state.py`)

Standard library only; it imports nothing from `lipok.py` and loads on its own.

| Name | Returns |
|---|---|
| `lipok_home()` | `Path` of `LIPOK_HOME`, else `~/.lipok`, read at each call |
| `task_dir(repo, task, home=None)` | `<home>/projects/<owner>-<repo>/tasks/<task>`; `ValueError` for a repo that is not `owner/name` or a task that is not `t<n>` |
| `events_path(repo, task, home=None)`, `plan_path(…)` | that folder's `events.jsonl` (the live file of its log), `plan.json` |
| `read_events_from(path, start=0, tail=None, starts=None)` | `(records, stats, end, starts, tail)`: the log (every segment, as one file) read from byte `start` of the whole, 0 or an `end` an earlier call returned: its records and counts as `read_events` gives them for that part (a torn last line is counted in `lines` and `torn` of this call only, and read once whole); `end`, the byte just after the last newline, where the next call starts; `starts`, `{segment number: the byte of the whole where it starts}`; `tail`, the SHA-256 of the 64 bytes before `end`. Given the earlier call's `tail` and `starts`, it returns `end` `None` (no records) when the log no longer holds what that call read: shorter than `start`, no newline before it, other bytes before it (truncated, rewritten or replaced, by a longer file too), or a segment the earlier call listed starting elsewhere or gone (a late record); a seal changes none of these. The caller then reads the log whole again. `ValueError` for a `start` that is not a non-negative integer |
| `log_segments(path)` | `[(number, path)]`: the files of the log whose live file is `path`, in the order they are read: its sealed segments `events.<n>.jsonl` by number, then `path`, numbered one past the last (0 when there is none); a file not named `events.jsonl` is a log of one file |
| `segment_limit()` | the bytes past which a writer seals the live file: `LIPOK_STATE_SEGMENT_BYTES` when it is a positive integer (tests), else `SEGMENT_LIMIT` |
| `sessions_dir(home=None)`, `session_path(id, home=None)` | `<home>/sessions`, `<home>/sessions/<id>.json`; `ValueError` for an id the Sessions rules refuse |
| `append_line(path, line)` | `None`; one write of the line and its newline, nothing read first, no blank line of its own (an empty `line` is written as one; as above); `ValueError` for a newline, a carriage return or more than 4096 bytes; `OSError` for a failed or short write |
| `read_events(path)` | `(records, stats)`: the schema-1 records in file order (every segment of the log, as one file), those read back from glued lines included; `stats` = `{"lines", "records", "blank", "invalid", "other_schema", "torn", "glued"}`: counts of lines, except that an object read back from a glued line is counted again in `records`, `other_schema` or `invalid`. `OSError` other than a missing file propagates |
| `replay(records, task, log=None)` | the plan of `task` (required: the log's folder names it) as a dict, as above; `records` are dicts, as `read_events` returns them; its `log` is the `log` given (null by default: records have no position); `ValueError` for a `task` that is not `t<n>` |
| `replay_log(path, task)` | the plan a full replay of the log (every segment) gives, with its `log` position: the bytes of a current `plan.json` (`dump_plan`); a missing file is an empty log; `OSError` for one that cannot be read |
| `dump_plan(plan)` | its canonical text (a `str`, ASCII, ending in `\n`); a plan with a `log` object gets its seal, `log.plan` |
| `load_plan(path)` | `(plan, None)` for a schema-1 `plan.json`; `(None, why)` when missing, unreadable, not JSON, another schema, or without an `items` list of objects or a non-negative integer `events` |
| `read_session(path)` | `(record, None)`, or `(None, why)` as the rules above say (`"missing"` when there is no file) |
| `list_sessions(home=None)` | `(records, skipped)`: records sorted by id; `skipped` = `[(file name, why)]` |
| `session_state(rec, now, stale_after)` | `"ended"`, `"stale"` or `"active"` (Liveness); `now` and `stale_after` in seconds |
| `parse_ts(value)` | seconds since the epoch of a `YYYY-MM-DDTHH:MM:SSZ` string; `None` for anything else |
| `id_key(id)` | the sort key of an item id |
| `parse_json(text)`, `is_schema1(rec)` | strict JSON, and the schema rule above |
| `EVENTS`, `STATUSES`, `ITEM_KEYS`, `SESSION_KEYS`, `SCHEMA`, `MAX_LINE` | the vocabulary, the status set, the key lists, `1`, `4096` |
| `KEY_MAX`, `LOG_WINDOW`, `REPLAY_RULES`, `DUPLICATE` | `200` (characters of a key), `64` (bytes hashed before the offset), `1` (the replay rules' version), `"duplicate"` |
| `SEGMENT_LIMIT`, `SEGMENT_ENV`, `SEGMENT_RE` | `8388608` (8 MiB), `"LIPOK_STATE_SEGMENT_BYTES"`, the name of a sealed segment |

`python -I lipok_state.py replay EVENTS [--task T] | events EVENTS | plan PLAN | sessions` reads
the same files from a shell and writes nothing; `replay` prints `replay_log`'s plan. `replay` takes the task from `--task`, else from
the log's folder; a folder that is not `t<n>` without `--task` is a usage error (exit 2).
`sessions` marks each session `ended` or `open` (`ended` null); it judges no liveness, having no
threshold.

`load_plan` checks the shape the staleness rule needs (`schema`, an `items` list of objects, an
`events` count), not every key: a reader of a `plan.json` it did not replay itself uses `.get()`
for an item's keys and for `chunks`, `applied`, `ignored` and `unknown`.

## The write API (`lipok_state.py`)

The writer of the task log and its snapshot. Every write goes one way, under the plan's lock
(`plan.json.lock`):

1. take the lock; read the state of the log: `plan.json` and the log's bytes after its offset,
   or the whole log replayed when the snapshot cannot be gone on from (From the offset); an
   event whose `key` is taken stops here, appends nothing and returns `duplicate`;
2. a plan-changing event (not migrated) on a log not imported yet finishes or makes the import
   first (An import ends with `plan.imported`, above);
3. check each record against the state the records before it leave (vocabulary, fields, the
   transition table, the id rules), so the checks and the order of the lines agree: two writers
   cannot both pass a check that their lines, in the order they land, break;
4. build every line (each at most 4096 bytes) before the first is appended, then append them
   with `append_line`;
5. read the log after the offset again (what landed, a torn end glued onto included) and write
   `plan.json` atomically when its bytes differ — the snapshot is then byte for byte what a
   fresh full replay gives (`replay_log`); seal the live file when it is past the limit
   (Segments: a rename and `plan.json` written again); release the lock. A task that has
   neither a log nor `plan.json` keeps having neither (a write refused before its first record,
   such as one on a task that needs migration): there is nothing to snapshot.

A refusal at 2–4 appends nothing; step 5 runs all the same, so any writer, a refused one
included, repairs a snapshot left stale by a writer that died between its append and its
snapshot. A reader that finds a stale snapshot (records after its offset) applies them in
memory, or replays when the snapshot no longer describes the log (`current_plan`); it writes
nothing.

**One lock, one implementation.** `file_lock` and `write_atomic` are `lipok.py`'s, the same
algorithm in this module (which imports nothing from `lipok.py`): the lock file `<path>.lock`
is created with `O_CREAT | O_EXCL` and holds `<pid> <UTC time>` and a line end (`\r\n` on
Windows, where the descriptor is opened in text mode, as `lipok.py`'s is); it is taken over when
its mtime is older than 120 s; the wait is 0.05 s between tries; after 30 s the writer gives up
(`locked`). `write_atomic` writes `<name>.<random>.tmp` beside the target (UTF-8, LF) and
`os.replace`s it, retried for 5 s while Windows refuses. So `lipok.py` and this module exclude
each other on one file; when `lipok.py` writes the state files it calls these functions instead
of its own copies. `add` raises `plan_version` in `task.json` under `task.json.lock`, the lock
`lipok.py task-set` takes, inside the plan's lock, after every check and before its append: a
refusal there (a `task.json` that is not a JSON object, its lock not free) appends nothing, and
a crash in between leaves at most a raised `plan_version` without its item. **Lock order**: a
writer that holds both takes `plan.json.lock` first; none takes `task.json.lock` and then
`plan.json.lock`. While `add` waits for `task.json.lock` (up to 30 s, if another writer holds
it that long) it holds the plan's lock, and other writers of the task wait with it. An
`item.added` written through `emit` raises `plan_version` the same way; every other event leaves
`task.json` alone (`item.edited` and `item.dropped` included). `plan_version` is a counter
these writers raise (`task-new` starts it at 1); `task-set plan_version=N` still sets it, and a
number read earlier written that way can overwrite a raise made in between.

| Name | Does |
|---|---|
| `emit(repo, task, event, session=None, role="user", home=None, **fields)` | appends one event and rewrites `plan.json` (the steps above); returns the record, or `DUPLICATE` (nothing appended) when its `key` is taken. What only an import or a migration writes is refused: `plan.imported`, `item.added` with a `source`, any event with `migrated` (exempt from every writer rule, it could re-open a final item); `add` and `set_status` refuse them too. An `item.added` raises `plan_version` as `add` does |
| `import_plan(repo, task, checklist_path, session=None, role="user", home=None)` | imports the checklist (What an import reads; `checklist_path` `None`: the plan `task.json` names, or no items when it names none, as `task-new` calls it); finishes an unfinished import of the same file and refuses to start while one of another file is unfinished; returns the plan |
| `add(repo, task, parent, title, deps=(), session=None, role="user", home=None, key=None)` | `item.added` with the next free id under `parent` (`None` or `""`: the top level) and `bump_plan_version` before the append; returns the new id, or `DUPLICATE` (nothing added, `plan_version` not raised) when `key` is taken |
| `set_status(repo, task, id, status, session=None, role="user", home=None, **fields)` | the event that takes the item to `status`: `handed_out` `item.handed_out`, `working` `item.started` (from `blocked` or `decision`: `item.answered`), `ready` `item.ready`, `merged` `item.merged`, `blocked`, `decision`, `dropped` their events; `handed_out` takes `chunk` and `lane`, `ready` `pr` and `sha`, `merged` `pr` from the item when not given, `item.started` the next `attempt`; `pending` is refused (no return to pending); returns the record, or `DUPLICATE` when a `key` among `fields` is taken |
| `migrate(repo, task, session=None, role="user", home=None, checklist=None)` | the migration (Migration, above) under the plan's lock, of the plan `checklist` when given, else the one `task.json` names: `(plan, the number of records appended)`, 0 when the task is migrated already; refusals as above |
| `rebuild(repo, task, home=None)` | step 5 alone, from a full replay whatever `plan.json` holds (the repair after a hand edit of the log); returns the plan |
| `current_plan(repo, task, home=None)` | `(plan, "snapshot")` when `plan.json` is current (nothing after its offset but a torn line), else `(plan, "replayed")`: the records after the offset applied in memory, or the whole log replayed (From the offset); takes no lock, writes nothing |
| `bump_plan_version(repo, task, home=None)` | `task.json`'s `plan_version` + 1 under its lock, every other key and their order kept; `None` when there is no `task.json`; `bad task.json` when it is not a JSON object |
| `session_register(id, role, project, folder, task=None, lane=None, home=None)` | creates `sessions/<id>.json` (`registered` and `last_seen` now, `ended` null) and appends `session.registered` (with the session's `lane`, when set) to the log of `task`; a null `task` writes no log. On a session that exists and has not ended it is idempotent: `role` and `project` must be the file's, `task` and `lane` are set where the file has null (a set one given otherwise is refused), `folder` stays as first registered; joining a task (null to a task) appends that task's `session.registered`, else it is `session_seen`'s sign of life (a `lane` set then goes into the file only: no event records it). Returns `(record as written, [events appended])` |
| `session_seen(id, home=None)` | a sign of life: `last_seen` set to now; `session.seen` appended to the session's task's log only when the previous `last_seen` is an hour (`SEEN_SILENCE`, 3600 s) or more before now, or is not a time (Liveness). Returns `(record as written, [events appended])` |
| `session_ended(id, home=None)` | `ended` set to now and `session.ended` appended; a session already ended is left as it is (`(record, [])`, nothing appended). Returns `(record, [events appended])` |
| `make_record(task, event, session=None, role="user", **fields)` | the record, checked against the vocabulary only (no state) |
| `parse_checklist(text)` | `[{"id", "title", "mark", "line"}]`, as an import reads it; a made-up parent also has `"synthesized": true` and `"line": null`; a checklist whose numbers are not ids gives its file-order ids (Numbers that are not ids) |
| `derived_status(statuses)` | a made-up parent's status from its children's (Synthesized parents) |
| `file_lock(path, timeout=30)`, `write_atomic(path, text)`, `now()` | as `lipok.py`'s |
| `Refused` | the exception of every refusal: `.reason`, `.detail` |

**Session writes.** `session_register`, `session_seen` and `session_ended` each read the file and
write it back under its lock (`<id>.json.lock`, `file_lock`), the file written whole by
`write_atomic` as one line of JSON (ASCII), the table's keys first and in its order, then any
field a reader does not know, kept as read. The event goes to the log of the session's `task`
through `emit` (its `session` and `role` the session's own, `sid` its id), inside the session's
lock and before the file is written, with the key `session:<id>:registered`,
`session:<id>:seen:<the previous last_seen>` or `session:<id>:ended` (`session:` and the SHA-256
of `<id>:<the rest>` in hex when that is not a valid key: an id near 200 characters, a
`last_seen` that is not printable ASCII); a refusal of the event writes no file, except that
`session_seen`, `session_ended` (and a re-registration that is a sign of life) treat a task whose
folder is gone as a null task: no event, the file written, so a session whose task was deleted
can still be ended (so does a file whose `task` is not `t<n>` or `project` not `owner/name`:
it names no log). A file created again under an id its task's log already registered (deleted
by hand) appends nothing: the key is taken. The event's `ts` and the file's stamp are each read when written, so they
may differ by the time the write takes. An ended
session stays ended: `session_seen` and `session_register` refuse it (`session ended`), and its
id is not registered again. **Lock order**: the session's lock, then the plan's (inside `emit`),
then `task.json.lock` (`add`, or `emit` of an `item.added`); no writer takes a plan's or `task.json`'s lock and then a
session's. Times come from `now()`, read at each call. The `id case` check scans the folder under the new
id's own lock: on a file system that tells case apart, two ids differing only in case
registered at the same instant take two locks and can both pass it (on Windows and macOS the
two lock files are one, and the check holds).

`session` is the writing session's id or `None`; `role` is `manager`, `worker`, `executor` or
`user`; `fields` are the event's own fields of the vocabulary, each of its type (a field given
as `None` is left out), and only those the event carries: its Required and Optional columns,
the five item fields on any item event (and `pr.merged`), `migrated` and `key` on any event, and `source`
on `item.added`, `plan.imported` and a migrated item event. A record's keys are the common fields and then its own, so every key
starts with a letter (the glued-line rule). `ts` is stamped when the record is checked, under the
lock. Every refusal is a `Refused` with one of these reasons, and nothing is appended:

| Reason | When |
|---|---|
| `unknown event`, `unknown field` | a name or a field the vocabulary does not have, or a field the event does not carry |
| `bad field` | a field of the wrong type (a `key` that is not 1 to 200 printable ASCII characters without a space included, or a `migrate:` key on a record that is not migrated), a bad `role`, `session`, repo or task (for `session_register`: a role other than `manager` or `worker`, a `project` that is not `owner/name`, a `folder` that is not a one-line string, a `lane` that is not a non-empty string or a non-negative integer), `pending` or another unknown status for `set_status` (or an `id` among its fields), a `plan.imported` (with its required fields; without them `missing field` comes first), a `source` on `item.added` or `migrated` given to `emit`, `add` or `set_status`, a `plan.imported` whose `source` is not null exactly when `items` is 0 |
| `missing field` | a required field (the vocabulary) left out of an event that is not migrated |
| `no such task` | the task's folder does not exist (it is never created by a write) |
| `bad task.json` | `task.json` is there but not a JSON object (the import reads its `plan`, `add` raises its `plan_version`) |
| `no such item` | an item event, a parent or a dep naming an id the plan does not have |
| `transition` | the table does not allow the event from the item's status; a chunk rule |
| `not started` | `item.answered` for an item handed out and not started since (answer it with `item.handed_out`) |
| `has dependents` | `item.dropped` while a live item has it as parent or dep |
| `not next id`, `id taken` | `item.added` with an id that is not the next free one, or one already added (a dropped one included) |
| `synthesized` | any item event on a parent an import made up (its status is derived from its children) |
| `final parent`, `dep dropped`, `cycle` | the `item.added` and `item.edited` rules |
| `bad checklist`, `no plan`, `too long` | a checklist an import cannot read, or one `task.json` names by a relative path or that is gone (`migrate`: gone, and no brief lists an item); a record over 4096 bytes (a `watch.notified` whose escaped `batch` takes its line past that: Watch events) |
| `already imported`, `unfinished import`, `source changed`, `needs migration` | the import and migration rules (`source changed` also for a migration re-run on files that moved its items) |
| `bad session id` | a session id the Sessions rules refuse (`session_path`) |
| `id case` | registering an id that differs only in case from an existing session's |
| `no such session`, `bad session` | `session_seen` or `session_ended` with no file; a file there that is not a schema-1 session (Sessions: what a reader refuses), for any of the three |
| `session ended` | `session_seen` or `session_register` on an ended session |
| `session conflict` | `session_register` with a `role`, `project`, `task` or `lane` other than the file's |
| `locked` | the lock was not free within 30 s |

`python -I lipok_state.py import R T FILE | add R T PARENT TITLE [DEPS] | set R T ID STATUS
[k=v ...] | emit R T EVENT [k=v ...] | rebuild R T | migrate R T [FILE]` runs these from a shell, under
`LIPOK_HOME`, for tests (the commands people and agents use are `lipok.py`'s): it prints
`IMPORTED items=<n>`, `ADDED <id>`, `SET <id> <status> (<event>)`, `EMITTED <event>`,
`REBUILT events=<n>` or `MIGRATED items=<n> appended=<n>`, and
`DUPLICATE key=<key>` (exit 0) when `emit`, `set` or `add` (`add R T PARENT TITLE [DEPS]
[key=K]`) is given a `key=` that is taken; for a
refusal `REFUSED <reason>: <detail>` with exit 4, and `ERROR …` with exit 1 for a file it cannot
read or write. `k=v` fields: `pr`, `attempt`, `items` and `seq`
are numbers, `deps` a comma-separated list, `session=` and `role=` the writer's; the rest
strings. `home=`, `repo=`, `task=` (and `id=` for `set`) are a usage error (exit 2).
