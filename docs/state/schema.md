# Lipok execution state — file formats (schema 1)

Status: **the contract.** This page fixes the three files of the Execution State Engine and the
rules every reader follows. The read side and the safe append are built
(`skills/lipok/scripts/lipok_state.py`); the commands that write events, the snapshot writer and
the session registration come later and keep to this page unchanged. The fixtures in
`tests/fixtures/state/` are this page in files, and `tests/state.sh` holds the code to both.

## Files

All under `<LIPOK_HOME>` (the `LIPOK_HOME` environment variable, else `~/.lipok`), never in a
repository:

```text
<LIPOK_HOME>/
├── sessions/<session id>.json                       one file per Lipok session
└── projects/<owner>-<repo>/tasks/<task>/
    ├── events.jsonl                                 the task's append-only log: the truth
    └── plan.json                                    the snapshot a replay of the log gives
```

`<task>` is `t<n>`; `<owner>-<repo>` is the repository's `owner/name` with `/` turned into `-`,
as `lipok.py` names project folders. A task's events live in one log, not one per session: a
task spans a Manager, workers and executors, and its state is the replay of one ordered file.
Each event names its session, so a per-session view is a filter.

## Common rules

- **Schema.** Every record of these files carries `"schema": 1`, the integer. A record with
  another value, or none, is not schema 1: `true` and `1.0` are not `1`, and a missing schema is
  not read as 1 (unlike the hub's first samples, which were written before the field existed —
  these files are always written with it). Readers skip such a record and count it.
- **Additive.** Fields and event names are added, never renamed, retyped or reused. A reader
  ignores a field it does not know; replay passes over an event name it does not know. A
  change that is not additive is schema 2, read by its own reader; a schema-1 reader skips it.
- **Strict JSON.** A duplicate key, `NaN` or `Infinity`, or a value nested too deep to parse
  makes the line (or the file) invalid, never a crash.
- **Times** are UTC, `YYYY-MM-DDTHH:MM:SSZ`, as `lipok.py` stamps them.
- **No secrets and no file contents** in any record: ids, titles, numbers, short names.

## Events (`events.jsonl`)

One JSON object per line, UTF-8, LF. Each line is written by `append_line`: one write of at most
4096 bytes with its newline (plus one leading newline when it repairs a torn end, below), so
concurrent writers never interleave or split a line. A line with a newline or carriage return in
it, or a longer one, is refused before anything is written.

Fields every event has:

| Field | Type | Meaning |
|---|---|---|
| `schema` | int | `1` |
| `ts` | string | when the writer appended it |
| `event` | string | one name of the vocabulary below |
| `task` | string | `t<n>`, the task whose log this is |
| `session` | string or null | the writing session's id; null when the writer has none (an executor, the user's shell) |
| `role` | string | `manager`, `worker`, `executor` or `user` |

Event fields, present where the event needs them: `id` (item id), `parent`, `title`, `deps`
(list of item ids), `chunk` (a chunk name, `K<n>` by convention), `lane` (string or non-negative integer), `owner` (session
id), `pr` (positive integer), `sha` (string), `verdict` (string), `attempt` (integer), `source`
(a file's base name), `items` (a count), `sid` (the session a `session.*` event is about: `id`
always means an item id, so a filter on `id` never meets a session).

### Vocabulary (closed, additive)

| Event | Written when | Own fields | Replay |
|---|---|---|---|
| `task.created` | a task is created | `title` | history |
| `task.closed` | a task is closed | — | history |
| `plan.imported` | a plan's checklist is imported (its items follow as `item.added`) | `source`, `items` | sets `imported_at` |
| `item.added` | an item gets its id | `id`, `title`, `parent`, `deps`, `chunk`, `lane` | adds the item, `pending` |
| `item.moved` | an item changes chunk or lane | `id`, `chunk`, `lane` | sets them |
| `item.handed_out` | an item is handed to a lane | `id`, `chunk`, `lane`, `owner` | `handed_out` |
| `item.started` | an attempt starts | `id`, `attempt`, `owner` | `working` |
| `item.ready` | its PR is verified ready | `id`, `pr`, `sha` | `ready` |
| `item.merged` | its PR is booked as merged | `id`, `pr`, `sha` | `merged` |
| `item.blocked` | it is blocked | `id` | `blocked` |
| `item.decision` | it waits on a decision | `id` | `decision` |
| `item.answered` | the decision or block is answered | `id` | `working` (whatever it was before) |
| `item.dropped` | it is dropped (its id stays) | `id` | `dropped` |
| `chunk.handed_out` | a chunk is handed to a lane | `chunk`, `lane` | chunk `handed_out` |
| `chunk.done` | a chunk is done | `chunk`, `lane` | chunk `done` |
| `gate.passed` / `gate.failed` | a gate run ends | `sha`, `verdict` | history |
| `pr.opened` | a PR is opened | `pr`, `id` | history |
| `pr.verified` | `verify-pr` passes | `pr`, `sha`, `verdict` | history |
| `pr.merged` | a PR is merged | `pr`, `sha`, `id` | with a non-null `id`: as `item.merged`; else history |
| `session.registered` / `seen` / `ended` | a session is registered, heard from, ended | `sid`, `lane` | history |
| `lane.deployed` / `paused` / `resumed` | a lane changes | `lane` | history |

There is no generic event (such as a raw "line received"): the log records changes of the
task's state, and a message's text (a worker's `PLAN`, a report) stays in the files that hold it
today. The names above cover the transitions the existing commands make — `task-new`,
`task-close`, `chunk`, `item`, `bump`, `verify-pr`, `book`, `gate-run`, the session keys of
`task-set` and `set`, and the `DECISION`, `BLOCKED`, `ANSWERED`, `CHUNK_DONE`, `LANE` and `ALIVE`
lines. Not covered yet, and added as names of their own when a writer needs them: the other keys
`task-set` and `set` change (they stay in `task.json` and lane state as today), a change of an
item's title or deps after `item.added`, and a return to `pending`. Because replay counts every
name of the `plan.`, `item.` or `chunk.` family it does not know (`unknown`, below), such an
addition there is visible to an older
reader rather than silently lost.

## The plan (`plan.json`)

A snapshot: what replaying the task's log gives, written whole and atomically by the one writer
that holds the lock on it (`plan.json.lock`, the lock `lipok.py`'s `file_lock` takes on
`plan.json`). The log is the truth; a lost, stale or unreadable `plan.json` is rebuilt by
replaying the log. The snapshot is current when its `events` equals the `records` count
`read_events` gives for the log; a reader that finds any other count replays. (A rewrite of the
log that keeps its record count is not detected this way; its writer replaces the snapshot in
the same lock.)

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
  readers always pass; `imported_at`: the `ts` of the last
  `plan.imported` (null when none).
- `items`: every item, in id order (`2` < `3` < `3.1` < `3.2` < `10`), each with all twelve keys,
  null where unset. `parent` is the id without its last part (`3.2` → `3`, `3` → null); `deps`
  sorted in id order without repeats; `lane` a string; `pr` an integer; `added_by` the adding
  event's `session`; `added_at` its `ts`.
- **Ids** are `1`, `2`, … and `3.1`, `3.2`, …: permanent, never renumbered or reused. A dropped
  item keeps its id with status `dropped`.
- **Statuses**: `pending`, `handed_out`, `working`, `ready`, `merged`, `blocked`, `decision`,
  `dropped`.
- `chunks`: each chunk a `chunk.*` event named, with its `lane` and `status` (`handed_out` or
  `done`).
- `events`: the records replayed; `applied`: the plan-changing events that changed it;
  `ignored`: the plan-changing events that could not apply; `unknown`: the events of a plan
  family (`plan.`, `item.`, `chunk.`) whose name this reader does not know. History events
  change no count beyond `events`.

### Replay

- **File order.** Events apply in the order of their lines, never re-sorted by `ts`.
- **Plan-changing** events are `plan.*`, `item.*`, `chunk.*`, and `pr.merged` with an `id`.
  Every other event is history: it is in the log and in a per-session view, and the plan does
  not change.
- **Status** is set by the event, as the table says; replay does not police the order of
  transitions (the writer does). The last event wins.
- **An event that cannot apply is skipped and counted in `ignored`, never fatal:** an item
  event for an id no `item.added` has added; an `item.added` for an id already added, for a
  sub-item whose parent is not there, or whose `parent` field contradicts its id; a field of the
  wrong type (a `pr` that is not a positive integer, `deps` that is not a list of ids, …), which
  rejects the whole event; an event without a string `task`, or of another task than the plan's.
- Replay does not check that `deps` name items that exist or form no cycle: the writer that adds
  an item checks that.
- An `owner` field sets the owner; `item.started` without one makes its `session` the owner.
  `chunk`, `lane`, `pr` and `sha`, where an item event carries them, set the item's.
- **Deterministic.** The same log gives the same `plan.json`, byte for byte: nothing in it
  depends on the time, the machine or the replaying process.

### Canonical text

`json.dumps(plan, sort_keys=True, indent=2, separators=(",", ": "), ensure_ascii=True,
allow_nan=False)` plus one `\n`, written with LF line ends. `ensure_ascii=True`: the file is
ASCII, every other character a `\uXXXX` escape, so its bytes are the same on every OS and a
title holding an unpaired surrogate is still written.

## Sessions (`sessions/<session id>.json`)

One JSON object per file, written whole and atomically. The file name is the session id plus
`.json`; an id is `[A-Za-z0-9_.-]+`, not starting with `.`, at most 200 characters.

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
fields not in the table are ignored. Other names in the folder (a writer's `.tmp`, a `.lock`)
are not session files.

## Reader rules for the log

- A **torn last line** — the file does not end with a newline, because its writer died
  mid-write — is skipped and counted, whatever it holds. `append_line` that meets such an end
  starts its own write with a newline, so the next record stays whole; two writers meeting it at
  once leave one blank line, which readers skip. The fragment is then an ordinary line: invalid
  when it is cut short, and a record like any other in the rare case that only its newline was
  missing.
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
| `sessions_dir(home=None)`, `session_path(id, home=None)` | `<home>/sessions`, `<home>/sessions/<id>.json`; `ValueError` for an id that cannot be a file name |
| `append_line(path, line)` | `None`; one write as above; `ValueError` for a newline, a carriage return or more than 4096 bytes; `OSError` for a failed or short write |
| `read_events(path)` | `(records, stats)`: the schema-1 records in file order; `stats` = `{"lines", "records", "blank", "invalid", "other_schema", "torn"}`. `OSError` other than a missing file propagates |
| `replay(records, task)` | the plan of `task` (required: the log's folder names it) as a dict, as above; `ValueError` for a `task` that is not `t<n>` |
| `dump_plan(plan)` | its canonical text (a `str`, ASCII, ending in `\n`) |
| `load_plan(path)` | `(plan, None)` for a schema-1 `plan.json`; `(None, why)` when missing, unreadable, not JSON, another schema, or without an `items` list of objects or a non-negative integer `events` |
| `read_session(path)` | `(record, None)`, or `(None, why)` as the rules above say (`"missing"` when there is no file) |
| `list_sessions(home=None)` | `(records, skipped)`: records sorted by id; `skipped` = `[(file name, why)]` |
| `id_key(id)` | the sort key of an item id |
| `parse_json(text)`, `is_schema1(rec)` | strict JSON, and the schema rule above |
| `EVENTS`, `STATUSES`, `ITEM_KEYS`, `SESSION_KEYS`, `SCHEMA`, `MAX_LINE` | the vocabulary, the status set, the key lists, `1`, `4096` |

`python -I lipok_state.py replay EVENTS [--task T] | events EVENTS | plan PLAN | sessions` reads the
same files from a shell and writes nothing. `replay` takes the task from `--task`, else from the
log's folder; a folder that is not `t<n>` without `--task` is a usage error (exit 2).

`load_plan` checks the shape the staleness rule needs (`schema`, an `items` list of objects, an
`events` count), not every key: a reader of a `plan.json` it did not replay itself uses `.get()`
for an item's keys and for `chunks`, `applied`, `ignored` and `unknown`.
