#!/usr/bin/env python3
"""lipok_usage.py - how much of a provider's usage limit is spent, kept once for every project.

Under <LIPOK_HOME> (~/.lipok):
  config.json                                the user's settings: its "usage_guard" object
  usage/<provider>/<account>/state.json      all that is kept for one account (schema 1)
  usage/<provider>/<account>/gate.json       what a caller may do now, derived from state.json
  usage/<provider>/<account>/history.jsonl   what changed, the newest HISTORY_LINES lines
Every write here is under lipok_state.py's file_lock and replaces the file whole (write_atomic);
a reader takes no lock.

A provider is a declared record (make_provider): what can be measured and blocked there, its
windows, and a function that turns its raw answer into windows. `claude` and `simulated` are in
this file; any other provider is a file lipok_usage_<name>.py beside it whose PROVIDER is a dict of
make_provider's arguments. A name with neither is "not supported": never a number.

A reading is what one source said about the windows at `measured_at`. For each window the newest
reading of each source is kept, whatever order they arrive in (_merge names the one exception, a
reset time that was moved), and the value is the highest of the fresh ones (window_view), never a
sum.

An account is known by a short hash; the raw value is never written or printed. No settings file
means the guard is disabled; a settings file that cannot be used is an error (ConfigError), never
"disabled", and a file that is not JSON is never rewritten.

The policy turns the readings and the settings into one of STATES for each account. Reaching a limit
starts a suspension, a record that ends only as _evaluate says; what it stopped is then resumed once,
through resume_claim and resume_take. docs/usage-guard/core.md is the contract for callers.

The clock is the caller's: every function that needs the time takes `now`, seconds since the
epoch. Standard library only; needs lipok_state.py beside it and imports nothing from lipok.py.

Callers outside Python use `lipok.py usage-guard publish|stopped|claim|take`, which is answer()
here: JSON in, JSON out. The command line below is this module's own.

Usage (for tests and for a look):
  python -I lipok_usage.py config                    the settings in force, as JSON
  python -I lipok_usage.py set PATH=JSON ...         change settings, as usage_guard.enabled=true
  python -I lipok_usage.py providers                 the providers and what each can do
  python -I lipok_usage.py accounts PROVIDER         the ids of its accounts
  python -I lipok_usage.py publish                   take one reading, a JSON object on stdin:
                                                     provider, source, measured_at, raw,
                                                     and optionally account, session, worked_at
  python -I lipok_usage.py simulate FILE             publish FILE's readings that are due
  python -I lipok_usage.py show PROVIDER [ACCOUNT]   the account's windows, as JSON
  python -I lipok_usage.py gate PROVIDER [ACCOUNT]   the gate as a caller sees it, as JSON
  each takes --now <ISO time> in place of the real clock
Exit codes: 0 done, 1 a file cannot be read or used, 2 usage, 4 refused
(REFUSED <reason>: <detail>).
"""
import contextlib
import contextvars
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
DEFAULT_PROVIDER = "claude"   # the provider of a session record that names none
CLAIM_SECONDS = 120     # a resume claim with no sign of its holder for this long can be taken over
QUIET_SECONDS = 6 * 3600   # a session not heard from for this long is not waited for (_sync)
LOCK_WAIT = 30          # seconds a function waits for each lock it takes, then Refused "locked"
COMMAND_WAIT = 2        # the same for the commands (answer): a caller in a hook has seconds
_lock_wait = contextvars.ContextVar("lock_wait", default=LOCK_WAIT)

STATES = ("NORMAL", "WARNING", "DRAINING", "PAUSED_USAGE", "WAITING_RESET", "UNKNOWN", "DISABLED")
_RANK = ("NORMAL", "UNKNOWN", "WARNING", "DRAINING", "PAUSED_USAGE")   # the strongest is last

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


def _compact(t):
    """iso(t) for a name: YYYYMMDDTHHMMSSZ."""
    return iso(t).replace("-", "").replace(":", "")


def _line(e):
    """An exception or a text as one line that can be written: UTF-8 cannot hold a lone surrogate."""
    return " ".join(str(e).split()).encode("utf-8", "backslashreplace").decode("utf-8")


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


def _read_bytes(path):
    """The bytes of `path`, b"" when there is no such file; read again, as lipok_state._read_text does,
    while Windows refuses it because another process replaces it."""
    for i in range(100):
        try:
            return path.read_bytes()
        except FileNotFoundError:
            return b""
        except PermissionError:
            if i == 99 or path.is_dir():
                raise
            time.sleep(0.05)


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


def guard_switch(home=None):
    """`enabled` as the user left it: True, False, or None when it was never set, which load_config
    gives as False. ConfigError as there."""
    data = _read_config(home)
    config = _guard(data)
    return config["enabled"] if "enabled" in (data or {}).get(ROOT, {}) else None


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
    Every account is then judged again under them, and its history gets a line when something
    changed. That is after the settings' lock is released.

    (before, after, missed): the settings as load_config gives them, `before` None when the file
    held a bad value (which a change may mend); `missed` is [(provider, account, why)] for the
    accounts where that failed, the settings being changed all the same. Such an account is judged
    under the new settings by its next publish, or by calling this again, also with no change.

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
    for name, account in all_accounts(home):
        try:
            with _changing(name, account, now, home) as (record, state, events):
                if changed:
                    events.append(("config.changed", {"changed": changed}))
                _evaluate(record, state, _settings(home), now, home, events)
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
    return _account_of(session, {a: _sessions_of(provider, a, home) for a in accounts(provider, home)})


def _usable(provider, account, home):
    """An account's state; when that cannot be used, what its gate.json restores; else None."""
    try:
        state, _ = read_state(provider, account, home)
        if state:
            return state
    except (OSError, Refused):
        pass
    try:
        gate = _read_gate(provider, account, home)
    except OSError:
        return None
    return _restored(gate) if gate else None


def _sessions_of(provider, account, home):
    state = _usable(provider, account, home)
    return _named(state) if state else {}


def _named(state):
    """{session id: when it last published for this account, or stopped on it}."""
    s, r = state["suspension"], state["resume"]
    held = {i: e["at"] for i, e in s["sessions"].items() if e["status"] == "stopped"} if s else {}
    held.update({i: e["stopped"] for i, e in r["sessions"].items() if e["outcome"] is None} if r else {})
    return {i: max(held.get(i, ""), state["sessions"].get(i, "")) for i in {**held, **state["sessions"]}}


def _account_of(session, known):
    """The session's account from {account: its state's sessions}; None when it cannot be told."""
    seen = [(sessions[session], account) for account, sessions in known.items() if session in sessions]
    return max(seen)[1] if seen else next(iter(known)) if len(known) == 1 else None


# ---------------------------------------------------------------- state and history

def new_state(provider, account):
    """state.json before any reading:
    updated_at  when it was last written
    state       one of STATES, and `reason`, one line that says why
    fresh_until the last second the state holds with no newer reading; null: it does not age
    suspension  null, or {id, since, ready, windows, sessions}:
                windows {id: {label, used_percent, limit, resets_at, confirmed}}, each exhausted
                window as it was last seen at its limit; `confirmed` is the measured_at of the
                reading that showed its reset, or null
                sessions {id: {project, task, lane, status: stopping|stopped, at}}
                `ready`: since when only resume() is missing, or null
    resume      null, or what the last suspension that ended left to resume: {suspension, by:
                reset|limits|disable|manual, ended_at, claim: null | {holder, expires}, sessions
                {id: {project, task, lane, stopped, outcome: null|sent|
                paused|ended|moved|worked, at}}}, `stopped` when it last said it had stopped
    resumed     {session id: when it was last sent its RESUME from this account}
    windows     {id: {label, resets_at, after, moved, named, readings: {source: {used_percent,
                measured_at, resets_at}}}}: `resets_at` the window's reset time or null, `after` the
                reset time of the window before it, or null, `moved` the measured_at of the reading
                that started it by naming an earlier reset time than the window it replaced, or
                null, `named` {source: {measured_at, resets_at}}, the last reading kept of each
                source that gave a reset time, also from before this window
    sessions    {session id: the measured_at of the newest reading it published}
    worked      {session id: its last model turn, as it reported it here (publish's worked_at)}"""
    return {"schema": SCHEMA, "provider": provider, "account": account, "updated_at": None,
            "state": "UNKNOWN", "reason": "no reading yet", "fresh_until": None, "suspension": None,
            "resume": None, "resumed": {}, "windows": {}, "sessions": {}, "worked": {}}


def _need(ok, what):
    if not ok:
        raise ValueError(what)


def _stamp(v, null=False):
    return (null and v is None) or parse_time(v) is not None


def _text(v, null=False):
    return (null and v is None) or (isinstance(v, str) and v != "")


def _check_exhausted(wid, w):
    _need(isinstance(w, dict) and _text(wid) and _text(w.get("label")) and is_number(w.get("used_percent"))
          and is_number(w.get("limit")) and _stamp(w.get("resets_at", 0), null=True),
          f"bad exhausted window {wid}")


def _check_entries(sessions, key, values):
    _need(isinstance(sessions, dict), "bad suspended sessions")
    for sid, e in sessions.items():
        _need(isinstance(e, dict) and e.get(key, 0) in values and _stamp(e.get("at"))
              and all(_text(e.get(k, 0), null=True) for k in ("project", "task", "lane")),
              f"bad suspended session {sid}")


def _parse_state(text, provider, account):
    """The state in `text`. ValueError when it is not one; Refused for a newer schema."""
    state = lipok_state.parse_json(text)
    need, stamp = _need, _stamp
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
    need(isinstance(state.get("resumed"), dict) and all(map(stamp, state["resumed"].values())), "bad resumed")
    state.setdefault("worked", {})   # a file from before it was kept
    need(isinstance(state["worked"], dict) and all(map(stamp, state["worked"].values())), "bad worked")
    need(state.get("state") in STATES and _text(state.get("reason"))
         and stamp(state.get("fresh_until", 0), null=True), "bad state")
    s, r = state.get("suspension", 0), state.get("resume", 0)
    if s is not None:
        need(isinstance(s, dict) and _text(s.get("id")) and stamp(s.get("since"))
             and stamp(s.get("ready", 0), null=True) and isinstance(s.get("windows"), dict)
             and s["windows"], "bad suspension")
        for wid, w in s["windows"].items():
            _check_exhausted(wid, w)
            need(stamp(w.get("confirmed", 0), null=True), f"bad exhausted window {wid}")
        _check_entries(s.get("sessions"), "status", ("stopping", "stopped"))
    if r is not None:
        need(isinstance(r, dict) and _text(r.get("suspension")) and _text(r.get("by"))
             and stamp(r.get("ended_at")), "bad resume")
        c = r.get("claim", 0)
        need(c is None or (isinstance(c, dict) and _text(c.get("holder")) and stamp(c.get("expires"))),
             "bad claim")
        _check_entries(r.get("sessions"), "outcome", (None, "sent", "paused", "ended", "moved", "worked"))
        need(all(stamp(e.get("stopped")) for e in r["sessions"].values()), "bad stop time")
    need(isinstance(state.get("windows"), dict), "no windows")
    for wid, w in state["windows"].items():
        need(isinstance(w, dict) and isinstance(w.get("label"), str)
             and all(stamp(w.get(k, 0), null=True) for k in ("resets_at", "after", "moved"))
             and isinstance(w.get("readings"), dict) and w["readings"]
             and isinstance(w.get("named"), dict)
             and all(isinstance(r, dict) and stamp(r.get("measured_at")) and stamp(r.get("resets_at"))
                     for r in w["named"].values()), f"bad window {wid}")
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


def _open_state(provider, account, home):
    """(state, broken): the state to change, a new one when there is none, and why the file cannot
    be used when it is broken, else None. A new one is restored from gate.json, if that can be read."""
    state, why = read_state(provider, account, home)
    if state is not None:
        return state, None
    gate = _read_gate(provider, account, home)
    return _restored(gate) if gate else new_state(provider, account), None if why == "missing" else why


def _restored(gate):
    """The state that a gate still shows: the suspension or the sessions left to resume, and whom the
    account knows. The readings are lost, and so is a reset already confirmed."""
    state, kept, at = new_state(gate["provider"], gate["account"]), gate["restore"], gate["updated_at"]
    state.update(sessions=dict(kept["sessions"]), resumed=dict(kept["resumed"]),
                 worked=dict(kept["worked"]))
    nobody = {"project": None, "task": None, "lane": None}   # filled in from the registry
    if gate["suspension"]:
        s = gate["suspension"]
        state.update(state=gate["state"], reason=gate["reason"])
        state["suspension"] = {
            "id": s["id"], "since": s["since"], "ready": None,
            "windows": {w["id"]: {k: w[k] for k in ("label", "used_percent", "limit", "resets_at")}
                        | {"confirmed": None} for w in gate["windows"]},
            "sessions": {i: {**nobody, "status": v, "at": kept["stopped"].get(i, at)}
                         for i, v in s["sessions"].items()}}
    elif gate["resume"]:
        r = gate["resume"]
        state["resume"] = {"suspension": r["suspension"], "by": r["by"], "ended_at": r["ended_at"],
                           "claim": None,
                           "sessions": {i: {**nobody, "stopped": kept["stopped"].get(i, at), "outcome": None,
                                            "at": at} for i in r["pending"]}}
    return state


def _set_aside(folder, now):
    """Copy the broken state.json to state.json.broken-<time>, so it is never lost; its name."""
    name = "state.json.broken-" + _compact(now)
    aside, n = folder / name, 1
    while aside.exists():
        n += 1
        aside = folder / f"{name}-{n}"
    aside.write_bytes((folder / "state.json").read_bytes())
    return aside.name


@contextlib.contextmanager
def _changing(provider, account, now, home):
    """Change an account's state under its lock: yields (record, state, events), then writes
    state.json, gate.json and the history lines `events` [(event, fields)], in this order; a broken
    state.json is set aside first. Nothing is written when the body raises. A history that cannot be
    written raises nothing: the change is made by then, and a caller told otherwise would repeat
    it or, after resume_take, not send the message."""
    record = get_provider(provider)
    folder = account_dir(provider, account, home)
    with lipok_state.file_lock(folder / "state.json", _lock_wait.get()):
        (state, broken), events = _open_state(provider, account, home), []
        before = state["state"]
        if state["updated_at"] is None and state["suspension"]:
            events.append(("suspension.restored", {"suspension": state["suspension"]["id"]}))
        yield record, state, events
        if state["state"] != before:
            events.append(("state.changed", {"from": before, "to": state["state"],
                                             "reason": state["reason"]}))
        if broken:
            events.insert(0, ("state.set-aside", {"file": _set_aside(folder, now), "why": broken}))
        state["updated_at"] = iso(now)
        lipok_state.write_atomic(folder / "state.json", _dump(state))
        lipok_state.write_atomic(folder / "gate.json", _dump(_gate(record, state)))
        with contextlib.suppress(OSError):
            for event, fields in events:
                _history(folder, now, event, **fields)


def _known_account(provider, account, home):
    """Refused unless the account has a folder: taking the lock would make one."""
    if not account_dir(provider, account, home).is_dir():
        raise Refused("no-account", f"{provider} has no account {account}")


def _history(folder, now, event, **fields):
    """Add a line to history.jsonl, under the account's lock; the oldest lines past HISTORY_LINES
    go. For changes only: never one line for each reading."""
    path = folder / "history.jsonl"
    lines = _read_bytes(path).split(b"\n")
    line = json.dumps({"schema": SCHEMA, "ts": iso(now), "event": event, **fields})
    kept = [x.decode("utf-8", "replace") for x in lines if x.strip()][-(HISTORY_LINES - 1):]
    lipok_state.write_atomic(path, "\n".join(kept + [line]) + "\n")


def read_history(provider, account, home=None):
    """The records of history.jsonl, oldest first; a line that is not one is skipped."""
    out = []
    path = account_dir(provider, account, home) / "history.jsonl"
    for line in _read_bytes(path).decode("utf-8", "replace").split("\n"):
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
    old reading, unless the same source measured it later than the last one kept of its own, and
    later than the readings of the current window, and that reset time was still ahead then: the
    provider moved the reset, and this is a new window too. What was measured before such a move
    does not bring the replaced window back; which of several sources' readings around a move are
    kept can depend on the order they arrive in, until each source reads again.

    A reading without a reset time belongs to the current window if it was measured before that
    window's reset, else to a new one. Such a reading of an old window can pass for one of the
    current window when no reading of the old one ever gave its reset time: it counts until it is
    stale."""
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

    def moved():
        # The source's own newer reading names the earlier reset time, still ahead when measured.
        return (own is not None and measured < parse_time(own["measured_at"]) < parse_time(own["resets_at"])
                or cur["moved"] is not None and measured < parse_time(cur["moved"]))
    resets = None if w["resets_at"] is None else parse_time(w["resets_at"])
    cur = windows.get(w["id"])
    if cur is not None:
        # A stored reading from the future was made under a wrong clock: it would win for ever.
        for s, r in list(cur["readings"].items()):
            if parse_time(r["measured_at"]) > now + CLOCK_SKEW:
                del cur["readings"][s]
        for s, r in list(cur["named"].items()):
            if parse_time(r["measured_at"]) > now + CLOCK_SKEW:
                del cur["named"][s]
        if not cur["readings"]:
            cur = None
    if cur is None:
        cur = {"label": w["label"], "resets_at": w["resets_at"], "after": None, "moved": None,
               "named": {}, "readings": {}}
    else:
        own = cur["named"].get(source)
        newest = max(parse_time(r["measured_at"]) for r in cur["readings"].values())
        old = None if cur["resets_at"] is None else parse_time(cur["resets_at"])
        after = None if cur["after"] is None else parse_time(cur["after"])
        # What a new window notes as the end of the one before it: a time that has come, or none.
        ended = cur["after"] if after is not None and after <= measured + CLOCK_SKEW else None
        if resets is None:
            if (after is not None and measured < after
                    or cur["moved"] is not None and measured < parse_time(cur["moved"])):
                return older()
            starts = old is not None and measured >= old
        elif old is None:
            # No reading kept here has a reset time: this one is old if it ended before the newest.
            if resets <= newest or (after is not None and resets <= after + RESET_TOLERANCE):
                return older()
            starts = False
        elif resets < old - RESET_TOLERANCE:
            if own is None or not max(newest, parse_time(own["measured_at"])) < measured < resets:
                return older()
            cur = {"label": w["label"], "resets_at": w["resets_at"], "moved": iso(measured),
                   "after": ended, "named": cur["named"],
                   "readings": {}}
            starts = False
        else:
            starts = resets > old + RESET_TOLERANCE
            if starts and moved():
                return older()
        if starts:
            cur = {"label": w["label"], "resets_at": w["resets_at"],
                   "after": cur["resets_at"] if old <= measured + CLOCK_SKEW else ended,
                   "moved": None, "named": cur["named"], "readings": {}}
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
    if resets is not None:
        cur["named"][source] = {"measured_at": iso(measured), "resets_at": w["resets_at"]}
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


def publish(provider, source, measured_at, raw, now, account=None, session=None, home=None, worked_at=None):
    """Take one reading: what `source` said (`raw`, in the provider's own form) at `measured_at`.
    `account` is the raw account or None. `session`, when given, is remembered as running on that
    account. Returns {"account": id, "kept": [window ids], "ignored": [[id, why]],
    "refused": [[id, why]], "gate": gate.json's object}: a window is ignored when the state knows
    better, refused when its value cannot be used, and the others are kept all the same. The account
    is judged again under the settings of this moment, whatever was kept.

    `worked_at` is when the session last had an answer of the model to a request of its own. Publishing
    alone proves no work: a stopped session may publish from a timer. One whose worked_at is after
    its suspension ended needs no RESUME (_skip).

    Refused, with nothing written: an unknown provider, a bad source, account or session, a
    measured_at or worked_at that is no time or is more than CLOCK_SKEW ahead of `now`, a worked_at
    without a session, an answer without one usable window."""
    record = get_provider(provider)
    if not isinstance(source, str) or not SOURCE_RE.fullmatch(source):
        raise Refused("bad-source", "a source is a-z, 0-9, _, . and -, 64 at most")
    measured, worked = parse_time(measured_at), parse_time(worked_at)
    for name, value, at in (("measured_at", measured_at, measured), ("worked_at", worked_at, worked)):
        if at is None and (value is not None or name == "measured_at"):
            raise Refused("bad-time", f"{name} must be an ISO 8601 time with a zone")
        if at is not None and at > now + CLOCK_SKEW:
            raise Refused("future-reading", f"{name} {iso(at)} is after now, {iso(now)}")
    if worked is not None and session is None:
        raise Refused("bad-session", "worked_at needs the session that worked")
    measured = min(measured, int(now))
    if session is not None:
        try:
            lipok_state.session_path(session)
        except ValueError:
            raise Refused("bad-session", "not a session id")
    account = account_id(account)
    windows, refused = _checked_windows(record, raw)
    kept, ignored = [], []
    with _changing(provider, account, now, home) as (record, state, events):
        for w in windows:
            why = _merge(state["windows"], w, source, measured, now)
            if why:
                ignored.append([w["id"], why])
            elif w["id"] not in kept:
                kept.append(w["id"])
        if session is not None:
            for field, at in (("sessions", measured), ("worked", worked)):
                seen = state[field]
                for sid, old in list(seen.items()):   # the old ones, and those a wrong clock made
                    if not now - SESSION_DAYS * 86400 <= parse_time(old) <= now + CLOCK_SKEW:
                        del seen[sid]
                if at is not None:
                    seen[session] = max(seen.get(session, ""), iso(min(at, int(now))))
        _evaluate(record, state, _settings(home), now, home, events)
    return {"account": account, "kept": kept, "ignored": ignored, "refused": refused,
            "gate": _gate(record, state)}


MESSAGE_KEYS = ("provider", "source", "measured_at", "raw", "account", "session", "worked_at")


def _message(text, keys, needed):
    """The JSON object in `text`, which has the first `needed` of `keys` and may have the others."""
    try:
        msg = lipok_state.parse_json(text)
    except ValueError as e:
        raise Refused("bad-message", f"not JSON: {e}")
    if not isinstance(msg, dict):
        raise Refused("bad-message", "not an object")
    for key in keys[:needed]:
        if key not in msg:
            raise Refused("bad-message", f"no {key}")
    if not set(msg) <= set(keys):
        raise Refused("bad-message", "the keys are " + ", ".join(keys))
    return msg


def publish_message(text, now, home=None):
    """publish() from a JSON object with MESSAGE_KEYS, the first four needed."""
    return publish(now=now, home=home, **_message(text, MESSAGE_KEYS, 4))


def _aged(provider, w, now):
    """[(reading with its source, whether its window still runs, the last second it counts)]"""
    out = []
    for source, r in sorted(w["readings"].items()):
        end = parse_time(r["resets_at"] or w["resets_at"])
        until = parse_time(r["measured_at"]) + int(provider["stale_seconds"])
        out.append(({"source": source, **r}, end is None or end > now,
                    until if end is None else min(until, end - 1)))
    return out


def _is_fresh(r, until, now):
    return parse_time(r["measured_at"]) - CLOCK_SKEW <= now <= until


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
    now = int(now)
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
        rows = _aged(provider, w, now)
        row["last"] = max((r for r, _, _ in rows), key=lambda r: (r["measured_at"], r["used_percent"]))
        fresh = [r for r, _, until in rows if _is_fresh(r, until, now)]
        row["status"] = "fresh" if fresh else "stale" if any(x[1] for x in rows) else "expired"
        if fresh:
            best = max(fresh, key=lambda r: (r["used_percent"], r["measured_at"]))
            row.update({k: best[k] for k in ("used_percent", "source", "measured_at")})
    return out


# ---------------------------------------------------------------- policy

def _settings(home):
    """load_config's result, or the ConfigError it raised."""
    try:
        return load_config(home)
    except ConfigError as e:
        return e


def _level(used, limit, config):
    """The state `used` percent of a window means under its limit; no threshold is below 1."""
    for state, margin in (("PAUSED_USAGE", 0), ("DRAINING", config["stop_new_agents_margin"]),
                          ("WARNING", config["warning_margin"])):
        if used >= max(1, round(limit - margin, 6)):
            return state
    return "NORMAL"


_NOT_FRESH = {"none": "no reading yet", "stale": "the last reading is too old",
              "expired": "its reset time has passed and no newer reading has come"}


def _judge(record, limits, config, rows, state, now):
    """(state, reason, fresh_until) from the readings alone; `rows` is window_view's. The strongest
    window decides. fresh_until is the last second this holds with no newer reading: for NORMAL until
    the first window has no fresh reading left, above it until the last reading that says so ages."""
    if not limits:
        return "NORMAL", "no limits are set", None
    judged = []
    for wid, limit in limits.items():
        row = rows[wid]
        if row["status"] != "fresh":
            judged.append(("UNKNOWN", f"{row['label']}: {_NOT_FRESH[row['status']]}", None))
            continue
        level = _level(row["used_percent"], limit, config)
        until = max(u for r, _, u in _aged(record, state["windows"][wid], now) if _is_fresh(r, u, now)
                    and _RANK.index(_level(r["used_percent"], limit, config)) >= _RANK.index(level))
        judged.append((level, f"{row['label']}: {row['used_percent']:g}% used, limit {limit:g}%", until))
    top = max((j[0] for j in judged), key=_RANK.index)
    if top == "NORMAL":
        return top, "every limited window is below its limit", iso(min(j[2] for j in judged))
    mine = [j for j in judged if j[0] == top]
    return top, "; ".join(j[1] for j in mine), None if top == "UNKNOWN" else iso(max(j[2] for j in mine))


def _registered(session, home):
    """(record, why) of a session in the registry, as lipok_state.read_session, but a file that
    Windows refuses for an instant while it is being replaced is read again. (None, "missing") for
    what is not a session id."""
    try:
        path = lipok_state.session_path(session, home)
    except ValueError:
        return None, "missing"
    for _ in range(20):
        rec, why = lipok_state.read_session(path)
        if why != "unreadable: PermissionError":
            break
        time.sleep(0.05)
    return rec, why


def _details(rec):
    """Of a registry record, what is kept; a lone surrogate, which UTF-8 cannot hold, is escaped."""
    return {k: rec[k] and rec[k].encode("utf-8", "backslashreplace").decode("utf-8")
            for k in ("project", "task", "lane")}


def _sync(state, now, home):
    """Bring the suspension's sessions up to date with the registry (lipok_state.list_sessions):
    every running session of this provider and account is in, one still "stopping" that is no
    longer such a session is out, and so is a stopped one that has ended. A session that is quiet,
    neither seen by the registry nor publishing for QUIET_SECONDS, may be dead or idle: it is not
    waited for as "stopping". One that has stopped stays, however quiet, and is resumed."""
    provider, account, sessions = state["provider"], state["account"], state["suspension"]["sessions"]
    known = {other: _named(state) if other == account else _sessions_of(provider, other, home)
             for other in accounts(provider, home)}
    records, skipped = lipok_state.list_sessions(home)
    registry = {r["id"]: r for r in records}
    unread = set()   # what cannot be read now stays as it is
    for name, _ in skipped:
        rec, _ = _registered(name[:-5], home)
        if rec:
            registry[rec["id"]] = rec
        else:
            unread.add(name[:-5])

    def quiet(rec):
        heard = max(sessions_there.get(rec["id"], "") for sessions_there in known.values())
        return (lipok_state.session_state(rec, now, QUIET_SECONDS) == "stale"
                and (not heard or now - parse_time(heard) > QUIET_SECONDS))
    mine = {i for i, r in registry.items() if r["ended"] is None and session_provider(r) == provider
            and _account_of(i, known) == account and not quiet(r)}
    for sid, e in list(sessions.items()):
        if sid in unread:
            continue
        if (sid not in mine if e["status"] == "stopping" else
                sid in registry and registry[sid]["ended"] is not None):
            del sessions[sid]
        elif sid in registry:
            e.update(_details(registry[sid]))
    for sid in sorted(mine - set(sessions)):
        sessions[sid] = {**_details(registry[sid]), "status": "stopping", "at": iso(now)}


def _worked(state, r, session, now):
    """Whether `state` has a model turn of the session after the suspension of the resume `r` ended
    and after the session last said it had stopped."""
    since = max(r["ended_at"], r["sessions"][session]["stopped"])
    return since < state["worked"].get(session, "") <= iso(now + CLOCK_SKEW)


def _start(state, now, events):
    """A new suspension. The sessions the one before it left to resume are still stopped, but for
    those that have worked since."""
    last = state["resume"] or {"suspension": "", "sessions": {}}
    sid = _compact(now)
    before, _, n = last["suspension"].partition("-")
    if before == sid:   # the second in one second is -2
        sid += f"-{int(n or 1) + 1}"
    state["suspension"] = {
        "id": sid, "since": iso(now), "ready": None, "windows": {},
        "sessions": {i: {**{k: e[k] for k in ("project", "task", "lane")}, "status": "stopped",
                         "at": e["stopped"]}
                     for i, e in last["sessions"].items()
                     if e["outcome"] is None and not _worked(state, last, i, now)}}
    state["resume"] = None
    events.append(("suspension.started", {"suspension": state["suspension"]["id"]}))


def _end(state, by, now, events):
    """End the suspension; the sessions it stopped are left to resume_claim."""
    s = state["suspension"]
    state["suspension"] = None
    state["resume"] = {
        "suspension": s["id"], "by": by, "ended_at": iso(now), "claim": None,
        "sessions": {i: {**{k: e[k] for k in ("project", "task", "lane")}, "stopped": e["at"],
                         "outcome": None, "at": iso(now)}
                     for i, e in s["sessions"].items() if e["status"] == "stopped"}}
    events.append(("suspension.ended", {"suspension": s["id"], "by": by,
                                        "to_resume": len(state["resume"]["sessions"])}))


def _exhausted(state, limits, config, rows, now, events):
    """Note in the suspension each limited window whose fresh reading is at or over its limit
    (starting a suspension when there is none), and each reset that a reading confirms."""
    for wid, limit in limits.items():
        row = rows[wid]
        noted = state["suspension"]["windows"].get(wid) if state["suspension"] else None
        if row["status"] != "fresh":
            continue
        if _level(row["used_percent"], limit, config) == "PAUSED_USAGE":
            if not state["suspension"]:
                _start(state, now, events)
            s = state["suspension"]
            if noted is None or noted["confirmed"]:
                events.append(("window.exhausted", {"suspension": s["id"], "window": wid, "limit": limit,
                                                    "used_percent": row["used_percent"],
                                                    "resets_at": row["resets_at"]}))
            s["windows"][wid] = {"label": row["label"], "used_percent": row["used_percent"], "limit": limit,
                                 "resets_at": row["resets_at"], "confirmed": None}
        elif noted and not noted["confirmed"]:
            # Under the limit, which by itself says nothing: it must be a later window, read after
            # the reset time and the delay. A reset time not known till now is learned first.
            if noted["resets_at"] is None:
                noted["resets_at"] = row["resets_at"]
            old, new = parse_time(noted["resets_at"]), parse_time(row["resets_at"])
            read = parse_time(row["last"]["measured_at"])
            if (old is not None and read >= old + config["resume_delay_minutes"] * 60
                    and (new is None or new > old + RESET_TOLERANCE)):
                noted["confirmed"] = iso(read)
                events.append(("reset.confirmed", {"suspension": state["suspension"]["id"], "window": wid}))


def _try_end(record, state, limits, config, rows, now, events):
    """End the suspension if every exhausted window is let go, by a confirmed reset or by a limit
    raised or removed since, and every limited window has a fresh reading under its limit. After a
    reset it ends by itself only where the settings and the provider allow that; else it is ready.
    Returns [(label, why)] of the limited windows without a fresh reading when they alone hold it."""
    s = state["suspension"]
    by_limit = [w not in limits or limits[w] > x["limit"] for w, x in s["windows"].items()]
    if not all(raised or x["confirmed"] for raised, x in zip(by_limit, s["windows"].values())):
        s["ready"] = None
        return []
    unread = [(rows[w]["label"], _NOT_FRESH[rows[w]["status"]])
              for w in limits if rows[w]["status"] != "fresh"]
    if unread:   # of the others none is at its limit: _exhausted
        return unread
    by = "limits" if all(by_limit) else "reset"
    if by == "reset" and not (config["auto_resume"] and record["confirm_reset"] == "yes"
                              and record["resume"] == "auto"):
        if not s["ready"]:
            s["ready"] = iso(now)
            events.append(("suspension.ready", {"suspension": s["id"]}))
        return []
    _end(state, by, now, events)
    return []


def _evaluate(record, state, config, now, home, events):
    """Set the account's state, reason and fresh_until from its readings and the settings (`config`,
    load_config's result or the ConfigError), and start or end its suspension.

    A suspension ends only here, in _try_end or because the guard is off, and in resume(). Time
    alone does not end it, nor do readings that grow old, a lower reading of the same window, or
    settings that cannot be used: those leave it as it is, and make any other state UNKNOWN."""
    now, problem, limits, unread = int(now), None, {}, []
    try:
        if isinstance(config, ConfigError):
            raise config
        limits = limits_for(config, record) if config["enabled"] else {}
    except ConfigError as e:
        problem = "the settings cannot be used: " + _line(e)
    rows = {r["id"]: r for r in window_view(record, state, now)}
    if problem is None and not config["enabled"]:
        if state["suspension"]:
            _end(state, "disable", now, events)
        state.update(state="DISABLED", reason="the usage guard is off", fresh_until=None)
        return
    if problem is None:
        _exhausted(state, limits, config, rows, now, events)
        if state["suspension"]:
            unread = _try_end(record, state, limits, config, rows, now, events)
    if state["suspension"]:
        _sync(state, now, home)
        _suspended(state, now, unread, problem)
    elif problem:
        state.update(state="UNKNOWN", reason=problem, fresh_until=None)
    else:
        name, reason, until = _judge(record, limits, config, rows, state, now)
        state.update(state=name, reason=reason, fresh_until=until)


def _suspended(state, now, unread, problem):
    """The state and reason of an account with a suspension in force; `unread` is _try_end's."""
    s = state["suspension"]

    def reset(w):
        if w["confirmed"]:
            return "reset confirmed"
        if w["resets_at"] and parse_time(w["resets_at"]) <= now:
            return f"reset time {w['resets_at']} has passed, waits for a reading that confirms it"
        return f"resets {w['resets_at'] or 'at an unknown time'}"
    parts = [f"{w['label']}: {w['used_percent']:g}% used, limit {w['limit']:g}%, {reset(w)}"
             for w in s["windows"].values()]
    if s["ready"]:
        parts.append("ready to resume by hand")
    else:
        parts += [f"waits for a reading of {label}: {why}" for label, why in unread]
    if problem:
        parts.append(problem)
    stopping = any(e["status"] == "stopping" for e in s["sessions"].values())
    state.update(state="PAUSED_USAGE" if stopping else "WAITING_RESET", reason="; ".join(parts),
                 fresh_until=None)


# ---------------------------------------------------------------- gate

def _gate(record, state):
    """gate.json's object, from the state alone:
    state, reason, fresh_until, updated_at  as in the state
    block       make no model request: a suspension, where the provider can stop one (block: hard)
    launch      new work may start: false from DRAINING on, where the provider's work can be refused
    windows     the exhausted windows [{id, label, used_percent, limit, resets_at, confirmed}]
    suspension  null, or {id, since, ready, sessions: {id: stopping|stopped}}
    resume      null, or {suspension, by, ended_at, pending: [ids of the sessions not resumed yet]}
    restore     not for callers: what _restored needs when state.json cannot be used, {sessions,
                resumed and worked as in the state, stopped: {session id: when it stopped}}"""
    s, r = state["suspension"], state["resume"]
    pending = [i for i, e in r["sessions"].items() if e["outcome"] is None] if r else []
    return {
        "schema": SCHEMA, "provider": state["provider"], "account": state["account"],
        "state": state["state"], "block": s is not None and record["block"] == "hard",
        "launch": record["block"] == "none" or not (s or state["state"] == "DRAINING"),
        "reason": state["reason"],
        "windows": [{"id": i, **{k: w[k] for k in ("label", "used_percent", "limit", "resets_at",
                                                    "confirmed")}}
                    for i, w in s["windows"].items()] if s else [],
        "suspension": {"id": s["id"], "since": s["since"], "ready": s["ready"] is not None,
                       "sessions": {i: e["status"] for i, e in s["sessions"].items()}} if s else None,
        "resume": {"suspension": r["suspension"], "by": r["by"], "ended_at": r["ended_at"],
                   "pending": pending} if pending else None,
        "restore": {"sessions": state["sessions"], "resumed": state["resumed"], "worked": state["worked"],
                    "stopped": {i: e["at"] for i, e in s["sessions"].items() if e["status"] == "stopped"} if s
                    else {i: r["sessions"][i]["stopped"] for i in pending}},
        "updated_at": state["updated_at"], "fresh_until": state["fresh_until"]}


def _parse_gate(text, provider, account):
    """The gate in `text`. ValueError when it is not one. One written before `confirmed`, `ended_at`
    and `worked` were added gets them."""
    g = lipok_state.parse_json(text)
    _need(lipok_state.is_schema1(g), "no schema 1")
    _need((g.get("provider"), g.get("account")) == (provider, account), "another account's")
    _need(g.get("state") in STATES and _text(g.get("reason")) and isinstance(g.get("block"), bool)
          and isinstance(g.get("launch"), bool) and _stamp(g.get("updated_at"))
          and _stamp(g.get("fresh_until", 0), null=True) and isinstance(g.get("windows"), list), "not a gate")
    for w in g["windows"]:
        _need(isinstance(w, dict), "bad window")
        _check_exhausted(w.get("id"), w)
        _need(_stamp(w.setdefault("confirmed", None), null=True), "bad window")
    s, r = g.get("suspension", 0), g.get("resume", 0)
    _need(s is None or (isinstance(s, dict) and _text(s.get("id")) and _stamp(s.get("since")) and g["windows"]
                        and isinstance(s.get("ready"), bool) and isinstance(s.get("sessions"), dict)
                        and all(v in ("stopping", "stopped") for v in s["sessions"].values())),
          "bad suspension")
    _need(r is None or (isinstance(r, dict) and _text(r.get("suspension")) and _text(r.get("by"))
                        and _stamp(r.setdefault("ended_at", g["updated_at"]))
                        and isinstance(r.get("pending"), list) and all(map(_text, r["pending"]))),
          "bad resume")
    kept = g.get("restore")
    _need(isinstance(kept, dict) and isinstance(kept.setdefault("worked", {}), dict)
          and all(isinstance(kept.get(k), dict) and all(map(_stamp, kept[k].values()))
                  for k in ("sessions", "resumed", "worked", "stopped")), "bad restore")
    return g


def _read_gate(provider, account, home):
    """gate.json's object, None when it is missing or broken."""
    try:
        text = _read_text(account_dir(provider, account, home) / "gate.json")
        return None if text is None else _parse_gate(text, provider, account)
    except ValueError:
        return None


def read_gate(provider, now, account=None, session=None, home=None):
    """The gate for a caller, at `now`: of `account` (an id), else of the account `session` is
    known to run on, else of the only one there is. It writes nothing and takes no lock.

    Past its fresh_until a gate reads as UNKNOWN, which blocks nothing; a suspension has none and
    holds. Without a gate file it is made from state.json; without an account, from the settings
    alone. Whatever cannot be read or told is UNKNOWN with the reason, never an exception, but for
    an `account` that is not an id (ValueError)."""
    if account is not None:
        account_dir(DEFAULT_PROVIDER, account, home)
    gate = {"schema": SCHEMA, "provider": provider, "account": account, "state": "UNKNOWN",
            "block": False, "launch": True, "reason": "", "windows": [], "suspension": None,
            "resume": None, "restore": {"sessions": {}, "resumed": {}, "worked": {}, "stopped": {}},
            "updated_at": None, "fresh_until": None}
    now, found = int(now), None
    try:
        config = _settings(home)
        if not isinstance(config, ConfigError) and not config["enabled"]:
            gate.update(state="DISABLED", reason="the usage guard is off")
        record = get_provider(provider)
        ids = accounts(provider, home)
        if account is None:
            account = session_account(provider, session, home)
        if account is None and len(ids) > 1:
            if gate["state"] != "DISABLED":
                gate["reason"] = f"{provider} has {len(ids)} accounts and this one is not known"
            return gate
        if account in ids:
            gate["account"] = account
            found = _read_gate(provider, account, home)
            if found is None:
                state, why = read_state(provider, account, home)
                if state is None and why != "missing":
                    raise ValueError(f"the state of {provider}/{account} is {why}")
                found = _gate(record, state) if state else None
        if found is None:   # no account, or nothing was written for it yet
            state = new_state(provider, account)
            _evaluate(record, state, config, now, home, [])
            return _gate(record, state)
    except (OSError, ValueError, Refused) as e:
        return gate if gate["state"] == "DISABLED" else {**gate, "reason": _line(e)}
    until, why = parse_time(found["fresh_until"]), None
    if parse_time(found["updated_at"]) > now + CLOCK_SKEW:
        why = "the gate was written under a clock that was ahead"
    elif until is not None and now > until:
        why = "the last reading is too old"
    if why and found["suspension"] is None and found["state"] != "DISABLED":
        found = {**found, "state": "UNKNOWN", "block": False, "launch": True, "fresh_until": None,
                 "reason": f"{why} (it was {found['state']})"}
    return found


def session_provider(rec):
    """The provider a registered session runs on: its record's `provider`, which is optional."""
    return rec.get("provider") or DEFAULT_PROVIDER


def session_gate(session, now, home=None):
    """read_gate for a session id: its provider from its record in the registry."""
    rec, _ = _registered(session, home)
    return read_gate(session_provider(rec or {}), now, session=session, home=home)


# ---------------------------------------------------------------- stop and resume

def session_stopped(provider, session, now, account=None, home=None):
    """A session reports that it makes no more requests because of the gate. `account` is an id, by
    default session_account()'s. Returns gate.json's object. A report that comes after the
    suspension ended puts the session among those to resume, once. Refused: "not-registered" for a
    session the registry does not have running, "no-account", "no-suspension"."""
    rec, why = _registered(session, home)
    if rec is None or rec["ended"] is not None:
        raise Refused("not-registered", f"no running session {ascii(session)[:80]}: {why or 'it has ended'}")
    account = account or session_account(provider, session, home)
    if account is None:
        raise Refused("no-account", f"the account of {session} is not known")
    _known_account(provider, account, home)
    with _changing(provider, account, now, home) as (record, state, events):
        s, r = state["suspension"], state["resume"]
        if s:
            s["sessions"][session] = {**_details(rec), "status": "stopped", "at": iso(now)}
        elif r:
            # Once resumed from here, or left alone for good, it stays so. A resume restored from
            # gate.json has only the sessions still pending: `resumed` knows those already sent.
            e, sent = r["sessions"].get(session), state["resumed"].get(session, "")
            if (e["outcome"] in (None, "moved", "worked") if e
                    else not r["ended_at"] <= sent <= iso(now + CLOCK_SKEW)):
                r["sessions"][session] = {**_details(rec), "stopped": iso(now), "outcome": None,
                                          "at": iso(now)}
        else:
            raise Refused("no-suspension", f"{provider}/{account} is not suspended")
        _evaluate(record, state, _settings(home), now, home, events)
    return _gate(record, state)


def resume(provider, account, now, home=None):
    """End the suspension by hand, when nothing confirms the reset. Returns gate.json's object.
    Refused: "no-suspension"; "over-limit" when a fresh reading is at or over a limit, which would
    only start it again: raise the limit, or disable the guard. ConfigError when the settings cannot
    be used."""
    _known_account(provider, account, home)
    with _changing(provider, account, now, home) as (record, state, events):
        if not state["suspension"]:
            raise Refused("no-suspension", f"{provider}/{account} is not suspended")
        config = load_config(home)
        limits = limits_for(config, record)
        over = [f"{r['label']}: {r['used_percent']:g}% used, limit {limits[r['id']]:g}%"
                for r in window_view(record, state, now) if config["enabled"]
                and r["status"] == "fresh" and r["id"] in limits
                and _level(r["used_percent"], limits[r["id"]], config) == "PAUSED_USAGE"]
        if over:
            raise Refused("over-limit", "; ".join(over) + ": raise the limit, or disable the guard")
        _end(state, "manual", now, events)
        _evaluate(record, state, config, now, home, events)
    return _gate(record, state)


def _skip(state, session, paused, now, home):
    """Bring a session left to resume up to date with its record in the registry, read now. None
    when it may be resumed; or why not. For good: "ended" (or it has no record any more), "paused" by
    hand, here or where it stopped later, "moved": another account has resumed it since it stopped here,
    "worked": it has reported a model turn, on any account, since the suspension ended (_worked).
    For now: "unreadable", also when `paused` cannot tell, or "blocked": the account it is on now is
    suspended."""
    rec, why = _registered(session, home)
    if rec is None:
        return "ended" if why == "missing" else "unreadable"
    state["resume"]["sessions"][session].update(_details(rec))
    if rec["ended"] is not None:
        return "ended"
    held = paused(rec)
    if held or held is None:
        return "paused" if held else "unreadable"
    if _worked(state, state["resume"], session, now):
        return "worked"
    provider, entry = state["provider"], state["resume"]["sessions"][session]
    current = session_account(provider, session, home)
    for other in accounts(provider, home):
        there = _usable(provider, other, home) if other != state["account"] else None
        if there is None:
            continue
        if entry["stopped"] < there["resumed"].get(session, "") <= iso(now + CLOCK_SKEW):
            return "moved"
        if _worked(there, state["resume"], session, now):
            return "worked"
        r = there["resume"] and there["resume"]["sessions"].get(session)
        if r and r["outcome"] == "paused" and r["stopped"] > entry["stopped"]:
            return "paused"
        if other == current and there["suspension"]:
            return "blocked"
    return None


_FOR_GOOD = ("ended", "paused", "moved", "worked")


def _note_skipped(r, session, why, now, events):
    r["sessions"][session].update(outcome=why, at=iso(now))
    events.append(("resume.skipped", {"suspension": r["suspension"], "session": session, "why": why}))


def resume_claim(provider, account, holder, now, paused, home=None):
    """Claim the resume that an ended suspension left, so that one caller does it. Returns
    {suspension, by, ended_at, expires, sessions: [{id, project, task, lane}]}, or None when no
    session is left. Call resume_take before each message. The claim of a holder not heard from for
    CLAIM_SECONDS can be taken over, and so can one that expires later than a claim made now could
    (made under a clock that was ahead); another's live claim is Refused "claimed".

    `paused(record)`, given a session's record in the registry, says whether its lane is paused by
    hand: then, as when the session has ended or has worked since the suspension ended, it is left
    alone for good. One whose record cannot be read now, for which `paused` gives None (it cannot
    tell now), or that now runs on another account that is suspended, is not given out and stays pending."""
    _known_account(provider, account, home)
    if not (_text(holder) and len(holder) <= 200 and holder.isprintable()):
        raise Refused("bad-holder", "a holder is a name of 200 printable characters at most")
    with _changing(provider, account, now, home) as (_, state, events):
        r = state["resume"]
        if r is None:
            return None
        c = r["claim"]
        if (c and c["holder"] != holder
                and now < parse_time(c["expires"]) <= now + CLAIM_SECONDS + CLOCK_SKEW):
            raise Refused("claimed", f"{c['holder']} resumes {provider}/{account} until {c['expires']}")
        left = []
        for sid, e in r["sessions"].items():
            if e["outcome"] is not None:
                continue
            why = _skip(state, sid, paused, now, home)
            if why in _FOR_GOOD:
                _note_skipped(r, sid, why, now, events)
            elif why is None:
                left.append({"id": sid, **{k: e[k] for k in ("project", "task", "lane")}})
        r["claim"] = {"holder": holder, "expires": iso(now + CLAIM_SECONDS)} if left else None
        return {"suspension": r["suspension"], "by": r["by"], "ended_at": r["ended_at"],
                "expires": r["claim"]["expires"], "sessions": left} if left else None


def resume_take(provider, account, holder, session, now, paused, home=None):
    """True when the claim's holder is to send the session its one RESUME now. It is marked as sent
    before this returns: a caller that dies in between loses that message, and never doubles it.
    False when nothing is to be sent: it was sent, a new suspension has begun, or the session has
    ended, worked or was paused by hand since the claim (`paused` as there) or must wait, as there. Refused
    "not-claimed" for anyone but the holder."""
    _known_account(provider, account, home)
    # A session may be left to resume on two accounts: one caller at a time looks at both. This is the
    # one place that holds two locks, and always this one first.
    both = account_dir(provider, account, home).parent / "resume"
    with (lipok_state.file_lock(both, _lock_wait.get()),
          _changing(provider, account, now, home) as (_, state, events)):
        r = state["resume"]
        e = r["sessions"].get(session) if r else None
        if e is None or e["outcome"] is not None:
            return False
        if not r["claim"] or r["claim"]["holder"] != holder:
            raise Refused("not-claimed", f"{holder} does not hold the resume of {provider}/{account}")
        why = _skip(state, session, paused, now, home)
        if why is None:
            e.update(outcome="sent", at=iso(now))
            state["resumed"] = {i: at for i, at in state["resumed"].items()
                                if parse_time(at) >= now - SESSION_DAYS * 86400} | {session: iso(now)}
            events.append(("resume.sent", {"suspension": r["suspension"], "session": session, "by": holder}))
        elif why in _FOR_GOOD:
            _note_skipped(r, session, why, now, events)
        more = any(x["outcome"] is None for x in r["sessions"].values())
        r["claim"] = {"holder": holder, "expires": iso(now + CLAIM_SECONDS)} if more else None
        return why is None


# ---------------------------------------------------------------- callers outside Python

# Of each command: the keys of its message, the needed ones first, and how many are needed.
COMMANDS = {"publish": (MESSAGE_KEYS, 4), "stopped": (("provider", "session", "account"), 2),
            "claim": (("provider", "account", "holder"), 3),
            "take": (("provider", "account", "holder", "session"), 4)}


def answer(command, data, now, paused, home=None):
    """`lipok.py usage-guard <command>`: the bytes of one JSON object in, (exit code, object) out;
    never an exception. publish is publish_message, stopped session_stopped, claim resume_claim,
    take resume_take, `paused` as there. `account` is raw in publish and an id in the others.

    0  {"ok": true, "guard": ..., and the command's own fields}
    4  {"ok": false, "reason", "detail"}: a refusal, the reason of its Refused
    1  the same, with the reason "failed": a file cannot be read or written

    Each lock is waited for COMMAND_WAIT seconds, not LOCK_WAIT: then "locked" (take has two).
    guard: on | off | unset (nobody has set `enabled`) | unusable (the settings cannot be used).
    While it is unset and the account has no folder, nothing is written, and the answer is that of a
    guard that is off."""
    waits = _lock_wait.set(COMMAND_WAIT)
    try:
        return 0, {"ok": True, **_answered(command, data, now, paused, home)}
    except Refused as e:
        return 4, {"ok": False, "reason": e.reason, "detail": _line(e.detail)}
    except Exception as e:
        return 1, {"ok": False, "reason": "failed", "detail": _line(f"{type(e).__name__}: {e}")}
    finally:
        _lock_wait.reset(waits)


def _answered(command, data, now, paused, home):
    keys, needed = COMMANDS[command]
    try:
        text = data.decode("utf-8-sig")
    except ValueError:
        raise Refused("bad-message", "not UTF-8")
    msg = _message(text, keys, needed)
    provider = get_provider(msg["provider"])["name"]
    if command == "publish":
        account = account_id(msg.get("account"))
    else:
        for key in keys:
            if not _text(msg.get(key), null=key not in keys[:needed]):
                raise Refused("bad-message", f"{key} must be a string that is not empty")
        account = msg.get("account")
        if account is not None and not ACCOUNT_RE.fullmatch(account):   # perhaps a raw value: not shown
            raise Refused("bad-account", "an account id is expected, as publish answers it")
    try:
        guard = {True: "on", False: "off", None: "unset"}[guard_switch(home)]
    except ConfigError:
        guard = "unusable"
    ids = accounts(provider, home)
    if guard == "unset" and (account not in ids if account else not ids):
        gate = {"gate": read_gate(provider, now, account=account, home=home)}
        out = {"publish": {"account": account, "kept": [], "ignored": [], "refused": [], **gate},
               "stopped": gate, "claim": {"claim": None}, "take": {"send": False}}[command]
    elif command == "publish":
        out = publish(now=now, home=home, **msg)
    elif command == "stopped":
        out = {"gate": session_stopped(provider, msg["session"], now, account, home)}
    elif command == "claim":
        out = {"claim": resume_claim(provider, account, msg["holder"], now, paused, home)}
    else:
        out = {"send": resume_take(provider, account, msg["holder"], msg["session"], now, paused, home)}
    return {"guard": guard, **out}


# ---------------------------------------------------------------- command line

USAGE = ("USAGE lipok_usage.py config | set PATH=JSON ... | providers | accounts PROVIDER | publish"
         " | simulate FILE | show PROVIDER [ACCOUNT] | gate PROVIDER [ACCOUNT]  (each with --now TIME)")


def _published(result):
    def pairs(rows):
        return ",".join(f"{i} ({why})" for i, why in rows) or "-"
    lipok_state._out(f"PUBLISHED account={result['account']} kept={','.join(result['kept']) or '-'} "
                     f"ignored={pairs(result['ignored'])} refused={pairs(result['refused'])} "
                     f"state={result['gate']['state']}\n")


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
            lipok_state._out(f"NOT APPLIED {name}/{account}: {why}\n")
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
    elif cmd == "gate" and len(args) in (1, 2):
        if len(args) == 2 and not ACCOUNT_RE.fullmatch(args[1]):
            raise Refused("bad-account", "an account id is expected, as `accounts` prints it")
        lipok_state._out(_dump(read_gate(args[0], now, account=args[1] if len(args) == 2 else None)))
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
