#!/usr/bin/env python3
"""lipok_usage.py - how much of a provider's usage limit is spent, kept once for every project.

Under <LIPOK_HOME> (~/.lipok):
  config.json                                the user's settings: its "usage_guard" object
  usage/<provider>/<account>/state.json      the readings kept for one account (schema 1)
  usage/<provider>/<account>/history.jsonl   what changed, the newest HISTORY_LINES lines
Every write here is under lipok_state.py's file_lock and replaces the file whole (write_atomic);
a reader takes no lock.

A provider is a declared record (make_provider): what can be measured and blocked there, its
windows, and a function that turns its raw answer into windows. `claude` and `simulated` are in
this file; any other provider is a file lipok_usage_<name>.py beside it whose PROVIDER is a dict of
make_provider's arguments. A name with neither is "not supported": never a number.

A reading is what one source said about the windows at `measured_at`. For each window the newest
reading of each source is kept, whatever order they arrive in, and the value is the highest of
the fresh ones (window_view), never a sum.

An account is known by a short hash; the raw value is never written or printed. No settings file
means the guard is disabled; a settings file that cannot be used is an error (ConfigError), never
"disabled", and a file that is not JSON is never rewritten.

The clock is the caller's: every function that needs the time takes `now`, seconds since the
epoch. Standard library only; needs lipok_state.py beside it and imports nothing from lipok.py.

Usage (for tests and for a look):
  python -I lipok_usage.py config                    the settings in force, as JSON
  python -I lipok_usage.py set PATH=JSON ...         change settings, as usage_guard.enabled=true
  python -I lipok_usage.py providers                 the providers and what each can do
  python -I lipok_usage.py accounts PROVIDER         the ids of its accounts
  python -I lipok_usage.py publish                   take one reading, a JSON object on stdin:
                                                     provider, source, measured_at, raw,
                                                     and optionally account, session
  python -I lipok_usage.py simulate FILE             publish FILE's readings that are due
  python -I lipok_usage.py show PROVIDER [ACCOUNT]   the account's windows, as JSON
  each takes --now <ISO time> in place of the real clock
Exit codes: 0 done, 1 a file cannot be read or used, 2 usage, 4 refused
(REFUSED <reason>: <detail>).
"""
import datetime
import hashlib
import importlib.util
import json
import math
import pathlib
import re
import sys
import time


def _load_beside(name):
    """The module <name>.py beside this file, loaded by path: `python -I` leaves the script folder
    off sys.path. Kept in sys.modules, as lipok.py's load_beside does, so one process has one
    lipok_state (one Refused class). No __pycache__ is written beside an installed script."""
    if name in sys.modules:
        return sys.modules[name]
    path = pathlib.Path(__file__).resolve().parent / f"{name}.py"
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    sys.dont_write_bytecode = True
    sys.modules[name] = mod
    try:
        spec.loader.exec_module(mod)
    except BaseException:
        del sys.modules[name]
        raise
    return mod


lipok_state = _load_beside("lipok_state")
Refused = lipok_state.Refused

SCHEMA = 1
CLOCK_SKEW = 60         # seconds a reading's time may be ahead of `now`
RESET_TOLERANCE = 60    # seconds two reset times may differ and still name one window
HISTORY_LINES = 1000    # lines history.jsonl keeps
SESSION_DAYS = 30       # days after its last reading that a session's account is remembered
DEFAULT_ACCOUNT = "default"

MEASURE = ("push", "pull", "none")
BLOCK = ("hard", "launch-only", "none")
CONFIRM_RESET = ("yes", "no")
RESUME = ("auto", "manual")

NAME_RE = re.compile(r"[a-z][a-z0-9_-]{0,31}")        # a provider, or a window it declares
SOURCE_RE = re.compile(r"[a-z0-9][a-z0-9_.-]{0,63}")
ACCOUNT_RE = re.compile(r"default|[0-9a-f]{12}")
ISO_RE = re.compile(r"([0-9]{4}-[0-9]{2}-[0-9]{2})[Tt ]([0-9]{2}:[0-9]{2}:[0-9]{2})(\.[0-9]+)?"
                    r"(?:[Zz]|([+-])([0-9]{2}):?([0-9]{2}))")
TIME_RANGE = (946684800, 4102444800)    # 2000 to 2100: a time outside it is a mistake


class ConfigError(ValueError):
    """config.json is there and cannot be used. Nothing may be read as "disabled" from it."""


# ---------------------------------------------------------------- time, numbers, files

def parse_time(value, up=False):
    """Whole seconds since the epoch of an ISO 8601 time with a zone; a fraction is cut, or with
    `up` rounded up. None for anything else."""
    m = ISO_RE.fullmatch(value) if isinstance(value, str) else None
    if m is None:
        return None
    day, clock, fraction, sign, hours, minutes = m.groups()
    t = lipok_state.parse_ts(f"{day}T{clock}Z")
    if t is None or (hours and (int(hours) > 23 or int(minutes) > 59)):
        return None
    if sign:
        offset = int(hours) * 3600 + int(minutes) * 60
        t += offset if sign == "-" else -offset
    if up and fraction and fraction.strip(".0"):
        t += 1
    return int(t) if TIME_RANGE[0] <= t <= TIME_RANGE[1] else None


def iso(t):
    """YYYY-MM-DDTHH:MM:SSZ of `t` seconds since the epoch."""
    when = datetime.datetime(1970, 1, 1) + datetime.timedelta(seconds=int(t))
    return when.strftime("%Y-%m-%dT%H:%M:%SZ")


def is_number(v):
    """A finite number; True and False are not numbers here."""
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return False
    try:
        return math.isfinite(v)
    except OverflowError:   # an integer no float can hold
        return False


def _read_text(path):
    """The text of `path`, with or without a byte order mark; None when there is no such file."""
    try:
        return lipok_state._read_text(path)
    except FileNotFoundError:
        return None


def _dump(value):
    return json.dumps(value, ensure_ascii=False, allow_nan=False, indent=2) + "\n"


def _home(home):
    return lipok_state.lipok_home() if home is None else pathlib.Path(home)


# ---------------------------------------------------------------- providers

def make_provider(name, measure, block, confirm_reset, resume, stale_seconds, windows, normalize):
    """A provider's record, checked. ValueError for one that is not complete.

    measure        push: something outside publishes readings; pull: they can be asked for; none
    block          hard: a model request can be stopped; launch-only: new work can be refused; none
    confirm_reset  yes: a reading after a reset can be had without using a model; no
    resume         auto | manual
    stale_seconds  the age up to which a reading counts
    windows        [{"id", "label", "field"}]: `field` is the setting of usage_guard that holds
                   the window's limit; without it the setting is
                   usage_guard.providers.<name>.limits.<id>
    normalize      raw -> [{"id", "label", "used_percent", "resets_at"}]; ValueError when raw is
                   not an answer of this provider. A window the record does not declare gets an id
                   with a ":" in it, which no declared window has: it is kept and shown, and has no
                   limit. A value that is missing is passed on as None, not guessed."""
    def need(ok, what):
        if not ok:
            raise ValueError(f"provider record: {what}")
    need(isinstance(name, str) and NAME_RE.fullmatch(name)
         and not lipok_state.RESERVED_RE.fullmatch(name), "bad name")
    need(measure in MEASURE, "measure must be " + "|".join(MEASURE))
    need(block in BLOCK, "block must be " + "|".join(BLOCK))
    need(confirm_reset in CONFIRM_RESET, "confirm_reset must be " + "|".join(CONFIRM_RESET))
    need(resume in RESUME, "resume must be " + "|".join(RESUME))
    need(is_number(stale_seconds) and stale_seconds > 0, "stale_seconds must be above 0")
    need(callable(normalize), "normalize must be a function")
    need(isinstance(windows, (list, tuple)) and windows, "no windows")
    kept = {}
    for w in windows:
        need(isinstance(w, dict) and isinstance(w.get("id"), str) and NAME_RE.fullmatch(w["id"]),
             "a window has a bad id")
        need(w["id"] not in kept, f"window {w['id']} declared twice")
        need(isinstance(w.get("label"), str) and w["label"], f"window {w['id']} has no label")
        need(w.get("field") is None or isinstance(w["field"], str), f"window {w['id']}: bad field")
        kept[w["id"]] = {"label": w["label"], "field": w.get("field")}
    return {"name": name, "measure": measure, "block": block, "confirm_reset": confirm_reset,
            "resume": resume, "stale_seconds": stale_seconds, "windows": kept,
            "normalize": normalize}


# --- claude: the one place that knows this provider's windows and the shapes of its answers

_CLAUDE_KINDS = ("five_hour", "seven_day")
_CLAUDE_LABELS = {"5-hour limit": "five_hour", "Weekly · all models": "seven_day"}


def _claude_normalize(raw):
    """Both raw forms: {"rateLimits": [{kind, percentUsed, resetsAt?}]}, what the engine's usage
    call gives, and {"plan": {"status", "windows": [{label, percentUsed, resetsAt?}]}}, the app's
    usage tool. The type file says percentUsed is 0 to 100 and passes 100 on an exceeded spend
    limit, so a value above 100 is taken as it is."""
    if isinstance(raw, dict) and isinstance(raw.get("rateLimits"), list):
        rows, key = raw["rateLimits"], "kind"
    elif isinstance(raw, dict) and isinstance(raw.get("plan"), dict):
        plan = raw["plan"]
        if plan.get("status") != "ok" or not isinstance(plan.get("windows"), list):
            raise ValueError("the plan's limits are not available")
        rows, key = plan["windows"], "label"
    else:
        raise ValueError("neither rateLimits nor plan")
    out = []
    for row in rows:
        row = row if isinstance(row, dict) else {}
        name = row.get(key)
        wid = None
        if isinstance(name, str) and name:
            known = {k: k for k in _CLAUDE_KINDS} if key == "kind" else _CLAUDE_LABELS
            wid = known.get(name, f"{key}:{name}")
        out.append({"id": wid, "label": name, "used_percent": row.get("percentUsed"),
                    "resets_at": row.get("resetsAt")})
    return out


CLAUDE = make_provider(
    name="claude", measure="push", block="hard", confirm_reset="yes", resume="auto",
    stale_seconds=15 * 60,
    windows=[{"id": "five_hour", "label": "5-hour limit", "field": "five_hour_limit"},
             {"id": "seven_day", "label": "Weekly limit", "field": "weekly_limit"}],
    normalize=_claude_normalize)


# --- simulated: scripted readings from a file, for tests; it spends nothing

def _simulated_normalize(raw):
    if not isinstance(raw, dict) or not isinstance(raw.get("windows"), list):
        raise ValueError("no windows")
    return raw["windows"]


SIMULATED = make_provider(
    name="simulated", measure="pull", block="hard", confirm_reset="yes", resume="auto",
    stale_seconds=10 * 60,
    windows=[{"id": "short", "label": "Short window"}, {"id": "long", "label": "Long window"}],
    normalize=_simulated_normalize)


def simulated_readings(path, now):
    """The script's readings whose time has come, as publish() takes them, in file order. The
    script: {"readings": [{"measured_at", "source"?, "account"?, "session"?, "windows"}]}.
    ValueError for a file that is not one."""
    text = _read_text(path)
    if text is None:
        raise ValueError(f"{pathlib.Path(path).as_posix()}: no such file")
    data = lipok_state.parse_json(text)
    rows = data.get("readings") if isinstance(data, dict) else None
    if not isinstance(rows, list):
        raise ValueError("no readings")
    due = []
    for n, row in enumerate(rows, 1):
        at = parse_time(row.get("measured_at")) if isinstance(row, dict) else None
        if at is None:
            raise ValueError(f"reading {n} has no valid measured_at")
        if at <= now:
            due.append({"provider": "simulated", "source": row.get("source", "script"),
                        "measured_at": row["measured_at"], "raw": {"windows": row.get("windows")},
                        "account": row.get("account"), "session": row.get("session")})
    return due


# --- the registry

BUILT_IN = {p["name"]: p for p in (CLAUDE, SIMULATED)}
FILE_PREFIX = "lipok_usage_"


def get_provider(name):
    """The record of provider `name`. Refused: "not-supported" for a name without an adapter,
    "bad-adapter" for an adapter file that does not load or does not declare that provider."""
    if not isinstance(name, str) or not NAME_RE.fullmatch(name):
        raise Refused("not-supported", "a provider's name is a-z, 0-9, _ and -, 32 at most")
    if name in BUILT_IN:
        return BUILT_IN[name]
    module = FILE_PREFIX + name
    if not (pathlib.Path(__file__).resolve().parent / f"{module}.py").is_file():
        raise Refused("not-supported", f"no adapter for {name}")
    try:
        record = make_provider(**_load_beside(module).PROVIDER)
        if record["name"] != name:
            raise ValueError(f"it declares {record['name']}")
        if any(w["field"] for w in record["windows"].values()):
            raise ValueError("a window has a field: only a built-in provider has one")
    except Exception as e:   # whatever an adapter file raises: it cannot be used
        raise Refused("bad-adapter", f"{module}.py: {type(e).__name__}: {e}")
    return record


def provider_names():
    """The built-in providers and those with an adapter file beside this one, sorted."""
    here = pathlib.Path(__file__).resolve().parent
    found = (p.stem[len(FILE_PREFIX):] for p in here.glob(FILE_PREFIX + "*.py"))
    return sorted(set(BUILT_IN) | {n for n in found if NAME_RE.fullmatch(n)})


# ---------------------------------------------------------------- settings

def _percent(v):
    return None if is_number(v) and 1 <= v <= 100 else "must be a number from 1 to 100"


def _margin(v):
    return None if is_number(v) and 0 <= v <= 99 else "must be a number from 0 to 99"


def _delay(v):
    return None if is_number(v) and 0 <= v <= 1440 else "must be a number of minutes from 0 to 1440"


def _flag(v):
    return None if isinstance(v, bool) else "must be true or false"


# Setting: (what is wrong with a value, the value when it is absent). A limit has no default: a
# window without one is not limited.
SETTINGS = {
    "enabled": (_flag, False),
    "warning_margin": (_margin, 5),
    "stop_new_agents_margin": (_margin, 2),
    "auto_resume": (_flag, True),
    "resume_delay_minutes": (_delay, 5),
    "notifications": (_flag, True),
}
LIMIT_FIELDS = {w["field"]: (p["name"], wid) for p in BUILT_IN.values()
                for wid, w in p["windows"].items() if w["field"]}
ROOT = "usage_guard"


def config_path(home=None):
    return _home(home) / "config.json"


def _read_config(home):
    """config.json's object; None when there is no file."""
    path = config_path(home)
    try:
        text = _read_text(path)
        data = None if text is None else lipok_state.parse_json(text)
    except (OSError, ValueError) as e:
        raise ConfigError(f"{path.as_posix()} cannot be read: {e}")
    if text is not None and not isinstance(data, dict):
        raise ConfigError(f"{path.as_posix()} is not a JSON object")
    return data


def _guard(data):
    """The settings in force from config.json's object. ConfigError names the first bad one."""
    raw = {} if data is None else data.get(ROOT, {})
    if not isinstance(raw, dict):
        raise ConfigError(f"{ROOT} must be an object")
    out = {}
    for key, (wrong, default) in SETTINGS.items():
        out[key] = raw.get(key, default)
        if wrong(out[key]):
            raise ConfigError(f"{ROOT}.{key} {wrong(out[key])}")
    if out["stop_new_agents_margin"] > out["warning_margin"]:
        raise ConfigError(f"{ROOT}.stop_new_agents_margin ({out['stop_new_agents_margin']}) must "
                          f"not be above warning_margin ({out['warning_margin']})")
    limits = {}
    for field, (provider, window) in LIMIT_FIELDS.items():
        if field in raw:
            if _percent(raw[field]):
                raise ConfigError(f"{ROOT}.{field} {_percent(raw[field])}")
            limits.setdefault(provider, {})[window] = raw[field]
    providers = raw.get("providers", {})
    if not isinstance(providers, dict):
        raise ConfigError(f"{ROOT}.providers must be an object")
    for name, entry in providers.items():
        given = entry.get("limits", {}) if isinstance(entry, dict) else None
        if not isinstance(given, dict):
            raise ConfigError(f"{ROOT}.providers.{name} must be an object, and its limits too")
        for window, value in given.items():
            where = f"{ROOT}.providers.{name}.limits.{window}"
            if _percent(value):
                raise ConfigError(f"{where} {_percent(value)}")
            for field, target in LIMIT_FIELDS.items():
                if target == (name, window):
                    raise ConfigError(f"{where}: this limit is {ROOT}.{field}")
            limits.setdefault(name, {})[window] = value
    out["limits"] = limits
    return out


def load_config(home=None):
    """The settings in force: every key of SETTINGS, and "limits" {provider: {window: percent}}.
    No file, no usage_guard or no `enabled`: enabled is False. ConfigError when the file is there
    and cannot be used."""
    return _guard(_read_config(home))


def limits_for(config, provider):
    """{window id: limit} of `provider` (a record) from load_config's result. ConfigError for a
    limit on a window the provider does not have: it would never be enforced."""
    limits = config["limits"].get(provider["name"], {})
    for window in limits:
        if window not in provider["windows"]:
            raise ConfigError(f"{ROOT}.providers.{provider['name']}.limits.{window}: "
                              f"{provider['name']} has the windows {', '.join(provider['windows'])}")
    return dict(limits)


def _setting(path, value):
    """The keys of a settable path. Refused for a name that would be kept and do nothing; a limit
    can be removed (None) under any name."""
    parts = path.split(".")
    if parts[0] == ROOT and len(parts) == 2 and (parts[1] in SETTINGS or parts[1] in LIMIT_FIELDS):
        return parts
    if parts[0] == ROOT and len(parts) == 5 and parts[1] == "providers" and parts[3] == "limits":
        if value is None or parts[4] in get_provider(parts[2])["windows"]:
            return parts
    raise Refused("bad-setting", f"no setting {path}")


def set_config(changes, now, home=None):
    """Change settings: {"usage_guard.enabled": True, ...}; None removes a limit. One write under
    the lock, so writers at once lose no field; unknown fields stay, and the order of all of them.
    When something changed, the history of each account gets a line, after the settings' lock is
    released: no function here holds two locks.

    (before, after, missed): the settings as load_config gives them, `before` None when the file
    held a bad value (which a change may mend); `missed` is [(provider, account, why)] for the
    histories that could not be written, the settings being changed all the same.

    Refused for an unknown setting or a bad value, ConfigError for a file that cannot be read:
    nothing is written."""
    paths = {path: _setting(path, value) for path, value in changes.items()}
    target = config_path(home)
    missed = []
    with lipok_state.file_lock(target):
        data = _read_config(home)
        try:
            before = _guard(data)
        except ConfigError:
            before = None
        data = {} if data is None else data
        changed = {}
        for path, parts in paths.items():
            node = data
            for key in parts[:-1]:
                node = node.setdefault(key, {})
                if not isinstance(node, dict):
                    raise ConfigError(f"{path}: {key} is not an object")
            old, value = node.get(parts[-1]), changes[path]
            if value is None and (len(parts) == 5 or parts[-1] in LIMIT_FIELDS):
                if node.pop(parts[-1], None) is not None:
                    changed[path] = [old, None]
            elif parts[-1] not in node or isinstance(old, bool) != isinstance(value, bool) or old != value:
                node[parts[-1]] = value
                changed[path] = [old, value]
        try:
            after = _guard(data)
            text = _dump(data)
            text.encode("utf-8")
        except ValueError as e:
            raise Refused("bad-value", str(e))
        if changed:
            lipok_state.write_atomic(target, text)
    for name, account in all_accounts(home) if changed else ():
        folder = account_dir(name, account, home)
        try:
            with lipok_state.file_lock(folder / "state.json"):
                _history(folder, now, "config.changed", changed=changed)
        except (OSError, Refused) as e:
            missed.append((name, account, str(e)))
    return before, after, missed


# ---------------------------------------------------------------- accounts

def account_id(raw):
    """The id an account is kept under: a short hash of the raw value, "default" for None or
    blank. Refused for a value that is not a string; the message does not hold it."""
    if raw is None:
        return DEFAULT_ACCOUNT
    if not isinstance(raw, str):
        raise Refused("bad-account", "the account must be a string")
    raw = raw.strip()
    if not raw:
        return DEFAULT_ACCOUNT
    return hashlib.sha256(raw.encode("utf-8", "surrogatepass")).hexdigest()[:12]


def account_dir(provider, account, home=None):
    """usage/<provider>/<account>; `account` is an id, never a raw value."""
    if not isinstance(provider, str) or not NAME_RE.fullmatch(provider):
        raise ValueError("bad provider name")
    if not isinstance(account, str) or not ACCOUNT_RE.fullmatch(account):
        raise ValueError("an account id is expected here")   # perhaps a raw value: not shown
    return _home(home) / "usage" / provider / account


def accounts(provider, home=None):
    """The ids of the provider's accounts that have a folder, sorted."""
    folder = account_dir(provider, DEFAULT_ACCOUNT, home).parent
    try:
        return sorted(p.name for p in folder.iterdir()
                      if ACCOUNT_RE.fullmatch(p.name) and p.is_dir())
    except FileNotFoundError:
        return []


def all_accounts(home=None):
    """[(provider, account id)] of every account that has a folder."""
    try:
        names = sorted(p.name for p in (_home(home) / "usage").iterdir()
                       if NAME_RE.fullmatch(p.name) and p.is_dir())
    except FileNotFoundError:
        return []
    return [(name, account) for name in names for account in accounts(name, home)]


def only_account(provider, home=None):
    """The account of a reader that does not know its own: the only one there is. None when there
    are several, or none."""
    ids = accounts(provider, home)
    return ids[0] if len(ids) == 1 else None


def session_account(provider, session, home=None):
    """The account a session last published for; only_account() for one that never did."""
    seen = []
    for account in accounts(provider, home):
        state, _ = read_state(provider, account, home)
        at = state["sessions"].get(session) if state else None
        if at is not None:
            seen.append((at, account))
    return max(seen)[1] if seen else only_account(provider, home)


# ---------------------------------------------------------------- state and history

def new_state(provider, account):
    """state.json before any reading:
    updated_at  when it was last written
    windows     {id: {label, resets_at, after, readings: {source: {used_percent, measured_at,
                resets_at}}}}: `resets_at` the window's reset time or null, `after` the reset time
                of the window before it, or null
    sessions    {session id: the measured_at of the newest reading it published}"""
    return {"schema": SCHEMA, "provider": provider, "account": account, "updated_at": None,
            "windows": {}, "sessions": {}}


def _parse_state(text, provider, account):
    """The state in `text`. ValueError when it is not one; Refused for a newer schema."""
    state = lipok_state.parse_json(text)

    def need(ok, what):
        if not ok:
            raise ValueError(what)

    def stamp(v, null=False):
        return (null and v is None) or parse_time(v) is not None
    need(isinstance(state, dict), "not an object")
    schema = state.get("schema")
    if type(schema) is int and schema > SCHEMA:
        raise Refused("newer-schema", f"the state of {provider}/{account} is schema {schema}; "
                                      f"this Lipok knows {SCHEMA}")
    need(type(schema) is int and schema == SCHEMA, "no schema 1")
    need((state.get("provider"), state.get("account")) == (provider, account), "another account's")
    need(stamp(state.get("updated_at"), null=True), "bad updated_at")
    need(isinstance(state.get("sessions"), dict) and all(map(stamp, state["sessions"].values())),
         "bad sessions")
    need(isinstance(state.get("windows"), dict), "no windows")
    for wid, w in state["windows"].items():
        need(isinstance(w, dict) and isinstance(w.get("label"), str)
             and stamp(w.get("resets_at", 0), null=True) and stamp(w.get("after", 0), null=True)
             and isinstance(w.get("readings"), dict) and w["readings"], f"bad window {wid}")
        for r in w["readings"].values():
            need(isinstance(r, dict) and is_number(r.get("used_percent")) and r["used_percent"] >= 0
                 and stamp(r.get("measured_at")) and stamp(r.get("resets_at", 0), null=True),
                 f"bad reading of {wid}")
    return state


def read_state(provider, account, home=None):
    """(state, None), or (None, why) for one that is missing or broken; nothing is changed.
    Refused for a newer schema; OSError when the file cannot be read."""
    path = account_dir(provider, account, home) / "state.json"
    try:
        text = _read_text(path)
        return (None, "missing") if text is None else (_parse_state(text, provider, account), None)
    except ValueError as e:
        return None, f"broken: {e}"


def _open_state(provider, account, now, home):
    """The state to change, under its lock: a new one when there is none. A broken file is first
    copied to state.json.broken-<time>, never lost, and the history says so."""
    state, why = read_state(provider, account, home)
    if state is not None:
        return state
    if why != "missing":
        folder = account_dir(provider, account, home)
        name = "state.json.broken-" + iso(now).replace("-", "").replace(":", "")
        aside, n = folder / name, 1
        while aside.exists():
            n += 1
            aside = folder / f"{name}-{n}"
        aside.write_bytes((folder / "state.json").read_bytes())
        _history(folder, now, "state.set-aside", file=aside.name, why=why)
    return new_state(provider, account)


def _history(folder, now, event, **fields):
    """Add a line to history.jsonl, under the account's lock; the oldest lines past HISTORY_LINES
    go. For changes only: never one line for each reading."""
    path = folder / "history.jsonl"
    try:
        lines = path.read_bytes().split(b"\n")
    except FileNotFoundError:
        lines = []
    line = json.dumps({"schema": SCHEMA, "ts": iso(now), "event": event, **fields})
    kept = [x.decode("utf-8", "replace") for x in lines if x.strip()][-(HISTORY_LINES - 1):]
    lipok_state.write_atomic(path, "\n".join(kept + [line]) + "\n")


def read_history(provider, account, home=None):
    """The records of history.jsonl, oldest first; a line that is not one is skipped."""
    out = []
    path = account_dir(provider, account, home) / "history.jsonl"
    try:
        data = path.read_bytes()
    except FileNotFoundError:
        data = b""
    for line in data.decode("utf-8", "replace").split("\n"):
        try:
            rec = lipok_state.parse_json(line)
        except ValueError:
            continue
        if isinstance(rec, dict):
            out.append(rec)
    return out


# ---------------------------------------------------------------- readings

def _merge(windows, w, source, measured, now):
    """Put one window of a reading into the state's `windows`. None, or why it was ignored.

    The current window is the one with the latest reset time. A later reset time (beyond
    RESET_TOLERANCE) starts a new window and drops the old one's readings; an earlier one is an
    old reading. A reading without a reset time belongs to the current window if it was measured
    before that window's reset, else to a new one. Such a reading of an old window can pass for one
    of the current window when no reading of the old one ever gave its reset time: it counts until
    it is stale."""
    def older():
        # The old window's end is known now: readings without a reset time from before it go.
        if resets is not None and resets <= now and (after is None or resets > after):
            cur["after"] = w["resets_at"]
            for s, r in list(cur["readings"].items()):
                if r["resets_at"] is None and parse_time(r["measured_at"]) < resets:
                    del cur["readings"][s]
            if not cur["readings"]:
                del windows[w["id"]]
        return "older window"
    resets = None if w["resets_at"] is None else parse_time(w["resets_at"])
    cur = windows.get(w["id"])
    if cur is not None:
        # A stored reading from the future was made under a wrong clock: it would win for ever.
        for s, r in list(cur["readings"].items()):
            if parse_time(r["measured_at"]) > now + CLOCK_SKEW:
                del cur["readings"][s]
        if not cur["readings"]:
            cur = None
    if cur is None:
        cur = {"label": w["label"], "resets_at": w["resets_at"], "after": None, "readings": {}}
    else:
        old = None if cur["resets_at"] is None else parse_time(cur["resets_at"])
        after = None if cur["after"] is None else parse_time(cur["after"])
        if resets is None:
            if after is not None and measured < after:
                return older()
            starts = old is not None and measured >= old
        elif old is None:
            # No reading kept here has a reset time: this one is old if it ended before the newest.
            newest = max(parse_time(r["measured_at"]) for r in cur["readings"].values())
            if resets <= newest or (after is not None and resets <= after + RESET_TOLERANCE):
                return older()
            starts = False
        elif resets < old - RESET_TOLERANCE:
            return older()
        else:
            starts = resets > old + RESET_TOLERANCE
        if starts:
            cur = {"label": w["label"], "resets_at": w["resets_at"], "after": cur["resets_at"],
                   "readings": {}}
        elif resets is not None and (old is None or resets > old):
            cur["resets_at"] = w["resets_at"]
    windows[w["id"]] = cur
    kept = cur["readings"].get(source)
    if kept is not None:
        at = parse_time(kept["measured_at"])
        if measured < at or (measured == at and w["used_percent"] <= kept["used_percent"]):
            return "not newer"
    cur["readings"][source] = {"used_percent": w["used_percent"], "measured_at": iso(measured),
                               "resets_at": w["resets_at"]}
    return None


def _checked_windows(provider, raw):
    """(windows, refused): the raw answer's windows with their values checked, and [[id, why]] for
    those whose value is not usable. Refused when nothing is left."""
    def is_text(v):
        return isinstance(v, str) and 0 < len(v) <= 200 and v.isprintable()
    try:
        rows = list(provider["normalize"](raw))
    except Exception as e:   # an adapter file may raise anything
        raise Refused("bad-reading", f"not an answer of {provider['name']}: {type(e).__name__}: {e}")
    good, bad = [], []
    for row in rows:
        row = row if isinstance(row, dict) else {}
        wid, resets = row.get("id"), row.get("resets_at")
        declared = provider["windows"].get(wid) if isinstance(wid, str) else None
        if declared is None and not (is_text(wid) and ":" in wid):
            bad.append([ascii(wid)[:80], "not a window's id"])
        elif not is_number(row.get("used_percent")) or row["used_percent"] < 0:
            bad.append([wid, "used_percent is not a number from 0 up"])
        elif resets is not None and parse_time(resets, up=True) is None:
            bad.append([wid, "resets_at is not a time"])
        else:
            label = declared["label"] if declared else row.get("label")
            good.append({"id": wid, "label": label if is_text(label) else wid,
                         "used_percent": row["used_percent"],
                         "resets_at": None if resets is None else iso(parse_time(resets, up=True))})
    if not good:
        raise Refused("no-reading", "; ".join(f"{i}: {why}" for i, why in bad) or "it has no windows")
    return good, bad


def publish(provider, source, measured_at, raw, now, account=None, session=None, home=None):
    """Take one reading: what `source` said (`raw`, in the provider's own form) at `measured_at`.
    `account` is the raw account or None. `session`, when given, is remembered as running on that
    account. Returns {"account": id, "kept": [window ids], "ignored": [[id, why]],
    "refused": [[id, why]]}: a window is ignored when the state knows better, refused when its
    value cannot be used, and the others are kept all the same.

    Refused, with nothing written: an unknown provider, a bad source, account or session, a
    measured_at that is no time or is more than CLOCK_SKEW ahead of `now`, an answer without one
    usable window."""
    record = get_provider(provider)
    if not isinstance(source, str) or not SOURCE_RE.fullmatch(source):
        raise Refused("bad-source", "a source is a-z, 0-9, _, . and -, 64 at most")
    measured = parse_time(measured_at)
    if measured is None:
        raise Refused("bad-time", "measured_at must be an ISO 8601 time with a zone")
    if measured > now + CLOCK_SKEW:
        raise Refused("future-reading", f"measured_at {iso(measured)} is after now, {iso(now)}")
    measured = min(measured, int(now))
    if session is not None:
        try:
            lipok_state.session_path(session)
        except ValueError:
            raise Refused("bad-session", "not a session id")
    account = account_id(account)
    windows, refused = _checked_windows(record, raw)
    path = account_dir(provider, account, home) / "state.json"
    kept, ignored = [], []
    with lipok_state.file_lock(path):
        state = _open_state(provider, account, now, home)
        for w in windows:
            why = _merge(state["windows"], w, source, measured, now)
            if why:
                ignored.append([w["id"], why])
            elif w["id"] not in kept:
                kept.append(w["id"])
        if session is not None:
            sessions = state["sessions"]
            for sid, at in list(sessions.items()):   # the old ones, and those a wrong clock made
                if not now - SESSION_DAYS * 86400 <= parse_time(at) <= now + CLOCK_SKEW:
                    del sessions[sid]
            sessions[session] = max(sessions.get(session, ""), iso(measured))
        state["updated_at"] = iso(now)
        lipok_state.write_atomic(path, _dump(state))
    return {"account": account, "kept": kept, "ignored": ignored, "refused": refused}


MESSAGE_KEYS = ("provider", "source", "measured_at", "raw", "account", "session")


def publish_message(text, now, home=None):
    """publish() from a JSON object with MESSAGE_KEYS, account and session optional."""
    try:
        msg = lipok_state.parse_json(text)
    except ValueError as e:
        raise Refused("bad-message", f"not JSON: {e}")
    if not isinstance(msg, dict):
        raise Refused("bad-message", "not an object")
    for key in MESSAGE_KEYS[:4]:
        if key not in msg:
            raise Refused("bad-message", f"no {key}")
    if not set(msg) <= set(MESSAGE_KEYS):
        raise Refused("bad-message", "the keys are " + ", ".join(MESSAGE_KEYS))
    return publish(now=now, home=home, **msg)


def window_view(provider, state, now):
    """What is known at `now`, a list of {id, label, status, used_percent, source, measured_at,
    resets_at, last}: the provider's declared windows in their order, then the others by id.

    status  fresh: used_percent is the highest of the sources' fresh readings
            stale: every reading is older than the provider's stale_seconds (or from the future:
                   the clock was wrong)
            expired: the reset time has passed and no newer reading has come
            none: never read
    Only a fresh window has a used_percent; `last` is the newest reading whatever its age, with
    its source, or null."""
    windows = state["windows"] if state else {}
    out = []
    for wid in list(provider["windows"]) + sorted(set(windows) - set(provider["windows"])):
        w = windows.get(wid)
        row = {"id": wid, "label": w["label"] if w else provider["windows"][wid]["label"],
               "status": "none", "used_percent": None, "source": None, "measured_at": None,
               "resets_at": w["resets_at"] if w else None, "last": None}
        out.append(row)
        if w is None:
            continue
        rows = [{"source": s, **r} for s, r in sorted(w["readings"].items())]
        row["last"] = max(rows, key=lambda r: (r["measured_at"], r["used_percent"]))
        ends = [(r, r["resets_at"] or w["resets_at"]) for r in rows]
        running = [r for r, end in ends if end is None or parse_time(end) > now]
        fresh = [r for r in running
                 if -CLOCK_SKEW <= now - parse_time(r["measured_at"]) <= provider["stale_seconds"]]
        row["status"] = "fresh" if fresh else "stale" if running else "expired"
        if fresh:
            best = max(fresh, key=lambda r: (r["used_percent"], r["measured_at"]))
            row.update({k: best[k] for k in ("used_percent", "source", "measured_at")})
    return out


# ---------------------------------------------------------------- command line

USAGE = ("USAGE lipok_usage.py config | set PATH=JSON ... | providers | accounts PROVIDER | publish"
         " | simulate FILE | show PROVIDER [ACCOUNT]  (each with --now TIME)")


def _published(result):
    def pairs(rows):
        return ",".join(f"{i} ({why})" for i, why in rows) or "-"
    lipok_state._out(f"PUBLISHED account={result['account']} kept={','.join(result['kept']) or '-'} "
                     f"ignored={pairs(result['ignored'])} refused={pairs(result['refused'])}\n")


def _show(name, account, now):
    provider = get_provider(name)
    if account is not None and not ACCOUNT_RE.fullmatch(account):
        raise Refused("bad-account", "an account id is expected, as `accounts` prints it")
    account = account or only_account(name)
    if account is None:
        raise Refused("no-account", f"{name} has {len(accounts(name))} accounts; name one")
    state, why = read_state(name, account)
    if state is None and why != "missing":
        raise ValueError(f"the state of {name}/{account} is {why}")
    lipok_state._out(_dump({"provider": name, "account": account,
                            "windows": window_view(provider, state, now)}))


def _command(argv, now):
    cmd, args = argv[0], argv[1:]
    if cmd == "config" and not args:
        lipok_state._out(_dump(load_config()))
    elif cmd == "set" and args and all("=" in a for a in args):
        changes = {}
        for a in args:
            path, _, value = a.partition("=")
            try:
                changes[path] = lipok_state.parse_json(value)
            except ValueError:
                raise Refused("bad-value", f"{path}: not JSON")
        _, after, missed = set_config(changes, now)
        for name, account, why in missed:
            lipok_state._out(f"NO HISTORY {name}/{account}: {why}\n")
        print(f"CONFIG enabled={str(after['enabled']).lower()}")
    elif cmd == "providers" and not args:
        for name in provider_names():
            try:
                p = get_provider(name)
            except Refused as e:
                lipok_state._out(f"{name} {e}\n")
                continue
            lipok_state._out(f"{name} measure={p['measure']} block={p['block']} "
                             f"confirm_reset={p['confirm_reset']} resume={p['resume']} "
                             f"windows={','.join(p['windows'])}\n")
    elif cmd == "accounts" and len(args) == 1:
        get_provider(args[0])
        ids = accounts(args[0])
        lipok_state._out("".join(f"{a}\n" for a in ids) + f"ACCOUNTS {len(ids)}\n")
    elif cmd == "publish" and not args:
        _published(publish_message(sys.stdin.buffer.read().decode("utf-8-sig"), now))
    elif cmd == "simulate" and len(args) == 1:
        due = simulated_readings(args[0], now)
        for reading in due:
            _published(publish(now=now, **reading))
        lipok_state._out(f"SIMULATED {len(due)}\n")
    elif cmd == "show" and len(args) in (1, 2):
        _show(args[0], args[1] if len(args) == 2 else None, now)
    else:
        print(USAGE)
        return 2
    return 0


def main(argv):
    now = time.time()
    if "--now" in argv:
        i = argv.index("--now")
        now = parse_time(argv[i + 1]) if i + 1 < len(argv) else None
        argv = argv[:i] + argv[i + 2:]
    if now is None or not argv:
        print(USAGE)
        return 2
    try:
        return _command(argv, now)
    except Refused as e:
        lipok_state._out(f"REFUSED {e}\n")
        return 4
    except (OSError, ValueError) as e:   # ConfigError is a ValueError
        lipok_state._out(f"ERROR {e}\n")
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
