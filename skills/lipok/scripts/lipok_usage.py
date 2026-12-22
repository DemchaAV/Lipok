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
here: JSON in, JSON out. People type `lipok.py config` and `lipok.py usage-guard
set|status|enable|disable|resume`, which is people() here. The command line below is this module's own.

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
OPTION_RE = re.compile(r"[a-z0-9][a-z0-9-]{0,31}")     # a window's name on a command line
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
    windows        [{"id", "label", "field", "option"}]: `field` is the setting of usage_guard
                   that holds the window's limit; without it the setting is
                   usage_guard.providers.<name>.limits.<id>. `option` is the window's name in
                   `usage-guard set --<option>`; without it, its id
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
        option = w.get("option", w["id"])
        need(option == w["id"] or isinstance(option, str) and OPTION_RE.fullmatch(option),
             f"window {w['id']}: bad option")
        need(option != "provider" and option not in [k["option"] for k in kept.values()],
             f"window {w['id']}: the option {option} is taken")
        kept[w["id"]] = {"label": w["label"], "field": w.get("field"), "option": option}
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
    windows=[{"id": "five_hour", "label": "5-hour limit", "field": "five_hour_limit", "option": "5h"},
             {"id": "seven_day", "label": "Weekly limit", "field": "weekly_limit", "option": "weekly"}],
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
        stop, warn = (f"{key} ({out[key]}{'' if key in raw else ', the default'})"
                      for key in ("stop_new_agents_margin", "warning_margin"))
        raise ConfigError(f"{ROOT}.{stop} must not be above {warn}")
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
    return _switch(data, _guard(data))


def _switch(data, config):
    """guard_switch from config.json's object and _guard's result."""
    return config["enabled"] if "enabled" in (data or {}).get(ROOT, {}) else None


GUARD_WORDS = {True: "on", False: "off", None: "unset"}   # guard_switch's results as the commands say them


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
        raise Refused("bad-setting", f"no setting {path}: {parts[2]} has the windows "
                                     + ", ".join(get_provider(parts[2])["windows"]))
    raise Refused("bad-setting", f"no setting {path}")


class Unfinished(Exception):
    """A change is made and in force, but what follows it failed; the text says both."""


def _shown(value):
    return "none" if value is None else json.dumps(value)


def _unfinished(done, e):
    return Unfinished(f"{done}; but what follows it could not be finished: {type(e).__name__}: {_line(e)}")


def _in_force(changes, config):
    """What a change of settings left in force: the paths it named, and `enabled`."""
    now = {f"{ROOT}.enabled": config["enabled"], **changes}
    return "these settings are written and in force: " + ", ".join(f"{p} = {_shown(v)}" for p, v in now.items())


def set_config(changes, now, home=None, turn_on=False, report=None):
    """Change settings: {"usage_guard.enabled": True, ...}; None removes a limit. One write under
    the lock, so writers at once lose no field; unknown fields stay, and the order of all of them.
    Every account is then judged again under them, and its history gets a line when something
    changed. That is after the settings' lock is released.

    (before, after, missed): the settings as load_config gives them, `before` None when the file
    held a bad value (which a change may mend); `missed` is [(provider, account, why)] for the
    accounts where that failed, the settings being changed all the same. Such an account is judged
    under the new settings by its next publish, or by calling this again, also with no change.

    `turn_on` also sets `enabled` to true, only where it was never set (guard_switch's None). `report`,
    a list, gets (provider, account, events) for each account judged again, events as in _changing.

    Refused for an unknown setting or a bad value, ConfigError for a file that cannot be read:
    nothing is written. Unfinished when the accounts cannot be listed: the settings are written."""
    paths = {path: _setting(path, value) for path, value in changes.items()}
    target = config_path(home)
    missed = []
    with lipok_state.file_lock(target, _lock_wait.get()):
        data = _read_config(home)
        try:
            before = _guard(data)
        except ConfigError:
            before = None
        data = {} if data is None else data
        node = data.get(ROOT, {})
        if turn_on and isinstance(node, dict) and "enabled" not in node:
            changes = {f"{ROOT}.enabled": True, **changes}
            paths = {f"{ROOT}.enabled": [ROOT, "enabled"], **paths}
        changed = {}
        for path, parts in paths.items():
            node = data
            for key in parts[:-1]:
                node = node.setdefault(key, {})
                if not isinstance(node, dict):
                    raise ConfigError(f"{path}: {key} is not an object")
            old, value = node.get(parts[-1]), changes[path]
            if value is None and (len(parts) == 5 or parts[-1] in LIMIT_FIELDS):
                if parts[-1] in node:   # also a null, which stands in the way
                    del node[parts[-1]]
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
    try:
        found = all_accounts(home)
    except OSError as e:
        raise _unfinished(_in_force(changes, after), e)
    for name, account in found:
        try:
            with _changing(name, account, now, home) as (record, state, events):
                if changed:
                    events.append(("config.changed", {"changed": changed}))
                _evaluate(record, state, _settings(home), now, home, events)
            if report is not None:
                report.append((name, account, events))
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


def _elsewhere(provider, account, sessions, home):
    """{session: (the other account it was last heard on, whether that one is suspended)} for those of
    `sessions` that published or stopped there later than here. It says where a session is, not that
    it has worked: a stopped one may publish from a timer."""
    states = {a: _usable(provider, a, home) for a in accounts(provider, home)} if sessions else {}
    known = {a: _named(state) for a, state in states.items() if state}
    out = {}
    for sid in sessions:
        at, other = max(((seen[sid], a) for a, seen in known.items() if a != account and sid in seen),
                        default=("", None))
        if at > known.get(account, {}).get(sid, ""):
            out[sid] = other, states[other]["suspension"] is not None
    return out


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


def _over_until(record, limits, config, state, now):
    """The last second at which a fresh reading at or over its limit counts; None without one."""
    return max((until for wid, limit in limits.items() if wid in state["windows"]
                for r, _, until in _aged(record, state["windows"][wid], now)
                if _is_fresh(r, until, now) and _level(r["used_percent"], limit, config) == "PAUSED_USAGE"),
               default=None)


def _unread(limits, rows):
    """[(label, why)] of the limited windows without a fresh reading; `rows` {id: window_view's row}."""
    return [(rows[w]["label"], _NOT_FRESH[rows[w]["status"]]) for w in limits if rows[w]["status"] != "fresh"]


def _raised(noted, limit):
    """Whether the limit that a suspension noted for a window was raised, or removed (None), since."""
    return limit is None or limit > noted["limit"]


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
    by_limit = [_raised(x, limits.get(w)) for w, x in s["windows"].items()]
    if not all(raised or x["confirmed"] for raised, x in zip(by_limit, s["windows"].values())):
        s["ready"] = None
        return []
    unread = _unread(limits, rows)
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


_UNUSABLE = "the settings cannot be used: "   # how the reason of an account judged under such settings starts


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
        problem = _UNUSABLE + _line(e)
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


def _reset_text(w, now):
    """The reset of a suspension's window, in words."""
    if w["confirmed"]:
        return "reset confirmed"
    if w["resets_at"] and parse_time(w["resets_at"]) <= now:
        return f"reset time {w['resets_at']} has passed, waits for a reading that confirms it"
    return f"resets {w['resets_at'] or 'at an unknown time'}"


def _suspended(state, now, unread, problem):
    """The state and reason of an account with a suspension in force; `unread` is _try_end's. The
    figures in the reason are those noted when each window was last seen at its limit, and nothing
    in it says when that was: people get _account_row's reason instead."""
    s = state["suspension"]
    parts = [f"{w['label']}: {w['used_percent']:g}% used, limit {w['limit']:g}%, {_reset_text(w, now)}"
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


_OVER_LIMIT = ". Raise the limit, or disable the guard"


def resume(provider, account, now, home=None):
    """End the suspension by hand, when nothing confirms the reset. Returns gate.json's object.
    Refused: "no-suspension"; "over-limit" when a fresh reading is at or over a limit, which would
    only start it again: raise the limit, or disable the guard, or wait until that reading is too old
    to count. ConfigError when the settings cannot be used."""
    now = int(now)   # as window_view and _evaluate, which must see the same readings as fresh
    _known_account(provider, account, home)
    with _changing(provider, account, now, home) as (record, state, events):
        if not state["suspension"]:
            raise Refused("no-suspension", f"{provider}/{account} is not suspended")
        config = load_config(home)
        limits = limits_for(config, record)
        until = _over_until(record, limits, config, state, now) if config["enabled"] else None
        if until is not None:
            over = [_window_text({**r, "limit": limits[r["id"]]}, True, now)
                    for r in window_view(record, state, now) if r["status"] == "fresh" and r["id"] in limits
                    and _level(r["used_percent"], limits[r["id"]], config) == "PAUSED_USAGE"]
            raise Refused("over-limit", " | ".join(over) + _OVER_LIMIT + f"; after a switch of accounts wait until "
                          f"{iso(until + 1)}, when no reading at a limit counts here any more")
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
        guard = GUARD_WORDS[guard_switch(home)]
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


# ---------------------------------------------------------------- the commands people type

PEOPLE_WAIT = 10        # seconds the commands people type wait for each lock
PEOPLE = {
    "config": "config show | config set PATH VALUE [PATH VALUE]...  (VALUE none removes a limit)",
    "set": "usage-guard set [--provider NAME] --WINDOW PERCENT|none [--WINDOW PERCENT|none]...",
    "status": "usage-guard status [--json]", "enable": "usage-guard enable", "disable": "usage-guard disable",
    "resume": "usage-guard resume [PROVIDER/ACCOUNT]"}


class _Usage(Exception):
    """The command line is wrong."""


def people(command, args, now, paused, home=None):
    """A command that a person or the Manager types: (exit code, the text to print), never an
    exception. `command` is one of PEOPLE, `args` the words after it, `paused` as in resume_claim. The
    last line of a done command is "GUARD on|off|unset|unusable[: what that means]"; of the others
    REFUSED (4), ERROR (1) or USAGE (2). With --json, status answers one line of JSON."""
    as_json = command == "status" and args == ["--json"]
    waits = _lock_wait.set(PEOPLE_WAIT)
    try:
        if command == "status" and (as_json or not args):
            view = overview(now, paused, home)
            return 0, json.dumps({"ok": True, **view}) if as_json else "\n".join(_status_lines(view, int(now)))
        lines = {"config": _config, "set": _set, "enable": _switch_to, "disable": _switch_to,
                 "resume": _resume}.get(command, _bad_words)(command, args, now, paused, home)
        return 0, "\n".join(lines)
    except _Usage as e:
        return 2, f"USAGE {PEOPLE[command]}" + (f"  ({_line(e)})" if str(e) else "")
    except Refused as e:
        code, reason, detail = 4, e.reason, _line(e.detail)
        if reason == "locked":
            detail += "; try again: a lock that a killed command left is taken over after 120 seconds"
    except Unfinished as e:
        code, reason, detail = 1, "failed", _line(e)
    except ConfigError as e:
        code, reason, detail, file = 1, "failed", _line(e), config_path(home).as_posix()
        detail = detail if file in detail else f"{file}: {detail}"
    except Exception as e:
        code, reason, detail = 1, "failed", _line(f"{type(e).__name__}: {e}")
    finally:
        _lock_wait.reset(waits)
    if as_json:
        return code, json.dumps({"ok": False, "reason": reason, "detail": detail})
    return code, f"REFUSED {reason}: {detail}" if code == 4 else f"ERROR {detail}"


def _bad_words(command, args, now, paused, home):
    raise _Usage("")


def _own(name):
    """`name`, a word of a file somebody wrote, as text that is safe to print on one line."""
    return name if name.isprintable() else ascii(name)


def _options(record):
    """{option of `usage-guard set`: window id}"""
    return {w["option"]: wid for wid, w in record["windows"].items()}


def _limit_path(record, wid):
    field = record["windows"][wid]["field"]
    return f"{ROOT}.{field}" if field else f"{ROOT}.providers.{record['name']}.limits.{wid}"


def _set_example():
    options = _options(get_provider(DEFAULT_PROVIDER))
    return "`lipok.py usage-guard set " + " ".join(f"--{o} PERCENT" for o in options) + "`"


def _read_settings(home):
    """What the settings are and where they come from: {guard: on|off|unset|unusable, config: the
    file's path, exists, problem, settings: load_config's, or null when they cannot be used,
    given: the names in usage_guard, unused: [paths of names that do nothing], unsupported:
    [[provider's name, why]], broken: [the providers whose own limits cannot be used]}"""
    out = {"guard": "unusable", "config": config_path(home).as_posix(), "exists": True, "problem": None,
           "settings": None, "given": [], "unused": [], "unsupported": [], "broken": []}
    try:
        data = _read_config(home)
        out["settings"] = _guard(data)
    except ConfigError as e:
        return {**out, "problem": _line(e)}
    raw = (data or {}).get(ROOT, {})
    out.update(guard=GUARD_WORDS[_switch(data, out["settings"])], exists=data is not None, given=list(raw),
               unused=[f"{ROOT}.{_own(k)}" for k in raw
                       if k not in SETTINGS and k not in LIMIT_FIELDS and k != "providers"])
    for name in raw.get("providers", {}):
        try:
            limits_for(out["settings"], get_provider(name))
        except Refused as e:
            out["unsupported"].append([_own(name), _line(e.detail)])
        except ConfigError as e:   # a window that this provider does not have
            out["problem"] = out["problem"] or _line(e)
            out["broken"].append(name)
    return out


def _settings_lines(s):
    """The settings in force, a line each, with where each comes from."""
    lines = ["settings: " + s["config"] + ("" if s["exists"] else "  (no such file: the defaults)")]

    def row(path, value, origin):
        lines.append(f"  {path} = {value}  ({origin})")
    config = s["settings"]
    for key in SETTINGS:
        row(f"{ROOT}.{key}", json.dumps(config[key]), "set" if key in s["given"] else "default")
        if key == "enabled":
            for field, (name, wid) in LIMIT_FIELDS.items():
                value = config["limits"].get(name, {}).get(wid)
                row(f"{ROOT}.{field}", "none" if value is None else json.dumps(value),
                    "not set: no limit" if value is None else "set")
    fields = set(LIMIT_FIELDS.values())
    for name, limits in config["limits"].items():
        for wid, value in limits.items():
            if (name, wid) not in fields:
                row(f"{ROOT}.providers.{_own(name)}.limits.{_own(wid)}", json.dumps(value), "set")
    return lines + _settings_notes(s)


def _settings_notes(s):
    return ([f"not supported, its settings do nothing: provider {name} ({why})" for name, why in s["unsupported"]]
            + [f"not a setting, does nothing: {path}" for path in s["unused"]]
            + ([f"cannot be used: {s['problem']}"] if s["problem"] else []))


def _heard(name, now, home):
    """({ids of the provider's windows with a fresh reading on any account}, whether an account is
    suspended); what cannot be read is not fresh."""
    record, fresh, suspended = get_provider(name), set(), False
    with contextlib.suppress(OSError):
        for account in accounts(name, home):
            state = _usable(name, account, home)
            if state:
                fresh |= {r["id"] for r in window_view(record, state, now) if r["status"] == "fresh"}
                suspended = suspended or state["suspension"] is not None
    return fresh, suspended


def _not_read(s, now, home):
    """Where the guard is on and a limit is not enforced now, since nothing measures it: [{provider,
    windows (the labels of the limited windows without a fresh reading), all (these are all its
    limited ones), suspended (a suspension of the provider is in force and still holds)}]"""
    out = []
    for name, limits in s["settings"]["limits"].items() if s["guard"] == "on" else ():
        if limits and _supported(name) and name not in s["broken"]:
            fresh, suspended = _heard(name, now, home)
            missing = [get_provider(name)["windows"][w]["label"] for w in limits if w not in fresh]
            if missing:
                out.append({"provider": name, "windows": missing, "all": len(missing) == len(limits),
                            "suspended": suspended})
    return out


def _guard_line(s, not_read):
    """The last line of a command: what the guard is, and which limits are not enforced (_not_read)."""
    if s["guard"] == "unusable":
        return "GUARD unusable: the settings cannot be used, so no new limit is applied"
    if s["guard"] == "unset":
        return "GUARD unset: nobody has turned it on; `lipok.py usage-guard enable` does"
    if s["guard"] == "off":
        return "GUARD off: no limit is applied; `lipok.py usage-guard enable` turns it on"
    without = {name for name, _ in s["unsupported"]}
    if not any(v and k not in without for k, v in s["settings"]["limits"].items()):
        return f"GUARD on: nothing is limited yet; {_set_example()} sets the limits"
    but = [f"not for {', '.join(s['broken'])}: a setting there cannot be used"] if s["broken"] else []
    for u in not_read:
        but.append(f"{u['provider']} has no fresh reading" + (
            ": no limit is enforced now" if u["all"] else f" of {', '.join(u['windows'])}: not enforced now")
            + (", only the suspension in force holds" if u["suspended"] else ""))
    return "GUARD on" + (", but " + "; ".join(but) if but else "")


_NO_MESSAGE = "This command sent them no message. "
_BY_YOU = "tell each one yourself to go on, but for those marked as paused by hand or ended."
_WHO_RESUMES = (_NO_MESSAGE + "A session's lipok-guard mod resumes it; the task's watcher takes those still "
                "waiting 10 minutes later and has the Manager tell them (both through `usage-guard claim`); "
                "where neither runs, " + _BY_YOU)


def _who_resumes(name, now, home):
    """Who tells the sessions to go on. A provider that nothing measures has nothing installed that
    is at work, so nobody is to be expected."""
    return _WHO_RESUMES if _heard(name, now, home)[0] else (
        f"{_NO_MESSAGE}{name} has no fresh reading, so nothing that could resume them seems to be at work: {_BY_YOU}")


def _to_resume(name, account, gate, paused, now, home):
    """Lines: the sessions that an ended suspension left to resume, and who does that."""
    rows = [r for r in _session_rows(name, account, gate, paused, now, home) if r["status"] == "waiting"]
    return ([f"  {_session_text(r, name)}" for r in rows]
            + [_who_resumes(name, now, home) if any(r["note"] in (None, "unreadable", "blocked") for r in rows)
               else "  no stopped session is left to resume"])


def _supported(name):
    try:
        return bool(get_provider(name))
    except Refused:
        return False


def _change(changes, now, paused, home, turn_on=False):
    """set_config, and the lines that say what it did to each account and the settings after it."""
    report = []
    try:
        _, after, missed = set_config(changes, now, home, turn_on, report)
    except Refused as e:
        if e.reason != "bad-value":
            raise
        given = [_shown(v) for p, v in changes.items() if e.detail.startswith(p + " ")]
        raise Refused(e.reason, e.detail + "".join(f"; given: {v[:40]}" for v in given) + "; nothing was changed")
    try:
        return _change_lines(report, missed, int(now), paused, home)
    except Exception as e:
        raise _unfinished(_in_force(changes, after), e)


def _figures(a, now):
    """What is known of the windows that matter to overview's account `a`, as status shows them."""
    named = a["suspension"]["windows"] if a["suspension"] else []
    return [f"  {_window_text(w, a['limits_known'], now)}" for w in a["windows"]
            if a["state"] != "DISABLED" and (w["limit"] is not None or w["id"] in named)]


def _change_lines(report, missed, now, paused, home):
    s, lines = _read_settings(home), []
    for name, account, events in report:
        who, a, names = f"{name}/{account}", _account_row(name, account, s, now, paused, home), [x for x, _ in events]
        for event, e in events:
            if event == "suspension.started":
                lines.append(f"{who}: suspended now")
            elif event == "suspension.ended":
                lines.append(f"{who}: its suspension has ended")
                gate = read_gate(name, now, account=account, home=home)
                lines += _to_resume(name, account, gate, paused, now, home)
            elif event == "suspension.ready":
                lines.append(f"{who}: its reset is confirmed; `lipok.py usage-guard resume {who}` ends the suspension")
            elif event == "state.changed":
                lines.append(f"{who}: {e['from']} -> {a['state']}: {a['reason']}")
        held = a["suspension"] and "suspension.started" not in names   # what this change did not end
        if held:
            lines.append(f"{who}: still suspended" + ("" if "state.changed" in names else f": {a['reason']}"))
        if held or "state.changed" in names:
            lines += _figures(a, now)
        if held:
            lines += _held_lines(a)
    lines += [f"NOT APPLIED YET to {name}/{account}: {_line(why)}; its next reading applies the settings, and so "
              "does this command typed again" if _supported(name) else
              f"NOT APPLIED to {name}/{account}: {_line(why)}" for name, account, why in missed]
    return lines + _settings_end(s, now, home)


def _settings_end(s, now, home):
    return (_settings_lines(s) if s["settings"] else _settings_notes(s)) + [_guard_line(s, _not_read(s, now, home))]


def _value(word):
    """A word of the command line as a setting's value; what is not JSON stays text, which no setting
    takes."""
    if word == "none":
        return None
    try:
        return lipok_state.parse_json(word)
    except ValueError:
        return word


def _config(command, args, now, paused, home):
    if args == ["show"]:
        s = _read_settings(home)
        if s["settings"] is None:
            raise ConfigError(s["problem"])
        return _settings_end(s, now, home)
    if not args or args[0] != "set" or len(args) < 3 or len(args) % 2 == 0:
        raise _Usage("")
    paths = args[1::2]
    if len(set(paths)) < len(paths):
        raise _Usage("a path is given twice")
    try:
        return _change(dict(zip(paths, map(_value, args[2::2]))), now, paused, home)
    except Refused as e:
        if e.reason != "bad-setting":
            raise
        known = ", ".join([*SETTINGS, *LIMIT_FIELDS, "providers.NAME.limits.WINDOW"])
        raise Refused(e.reason, f"{_own(e.detail)}; nothing was changed. After {ROOT}. comes one of: {known}")


def _set(command, args, now, paused, home):
    if len(args) % 2:
        raise _Usage("each option needs a value")
    pairs = list(zip(args[::2], args[1::2]))
    given = dict(pairs)
    if len(given) < len(pairs):
        raise _Usage("an option is given twice")
    record = get_provider(given.pop("--provider", DEFAULT_PROVIDER))
    options = {f"--{o}": wid for o, wid in _options(record).items()}
    if not given or not set(given) <= set(options):
        raise _Usage(f"the windows of {record['name']} are {', '.join(options)}")
    changes = {_limit_path(record, options[o]): _value(word) for o, word in given.items()}
    # Only a limit turns the guard on, and only while nobody has turned it on or off.
    return _change(changes, now, paused, home, turn_on=any(v is not None for v in changes.values()))


def _switch_to(command, args, now, paused, home):
    if args:
        raise _Usage("")
    return _change({f"{ROOT}.enabled": command == "enable"}, now, paused, home)


def _resume(command, args, now, paused, home):
    if len(args) > 1:
        raise _Usage("")
    if args:
        name, _, account = args[0].partition("/")
        if not NAME_RE.fullmatch(name) or not ACCOUNT_RE.fullmatch(account):   # perhaps a raw account
            raise Refused("bad-account", "name it as `usage-guard status` does, such as "
                                         f"{DEFAULT_PROVIDER}/{DEFAULT_ACCOUNT}")
    else:
        held = [(p, a) for p, a in all_accounts(home)
                if _supported(p) and (_usable(p, a, home) or {}).get("suspension")]
        if not held:
            raise Refused("no-suspension", "no account is suspended")
        if len(held) > 1:
            raise Refused("which-account", f"{len(held)} accounts are suspended, name one: "
                                           + ", ".join(f"{p}/{a}" for p, a in held))
        name, account = held[0]
    before = (_usable(name, account, home) or {}).get("suspension") or {"windows": {}}
    who = f"{name}/{account}"
    try:
        gate = resume(name, account, now, home)
    except Refused as e:
        if e.reason == "over-limit":
            a = _account_row(name, account, _read_settings(home), int(now), paused, home)
            if a["by_hand_from"]:
                raise Refused(e.reason, e.detail.partition(_OVER_LIMIT)[0] + _moved_advice(a))
        raise
    except OSError as e:
        # state.json is written before gate.json: the suspension can have ended all the same.
        with contextlib.suppress(OSError, Refused):
            state, _ = read_state(name, account, home)
            if state and before["windows"] and not state["suspension"]:
                again = {"on": "enable", "off": "disable"}.get(_read_settings(home)["guard"])
                raise _unfinished(f"the suspension of {who} has ended by hand, and whoever reads gate.json sees that "
                                  "after the account's next reading" + (f" or `lipok.py usage-guard {again}`" if again
                                                                        else ""), e)
        raise
    try:
        return _resumed_lines(who, before["windows"], gate, int(now), paused, home)
    except Exception as e:
        raise _unfinished(f"the suspension of {who} has ended by hand", e)


def _moved_advice(a):
    """What to do when resume is refused for overview's account `a`, where sessions that stopped were
    last heard on another."""
    rows = [r for r in a["sessions"] if r["status"] == "stopped" and r["note"] is None]
    here = sum(not r["on"] for r in rows)
    return (f". Stopped here and last heard on another account: {len(rows) - here}; for them type this "
            f"again from {a['by_hand_from']}, when no reading at a limit counts here any more, unless a newer one comes"
            + (f". That also frees those last heard on this account: {here}; for them raise the limit, or "
               "disable the guard" if here else ""))


def _resumed_lines(who, windows, gate, now, paused, home):
    """What resume() did; `windows` are those of the suspension it ended."""
    s, (name, account) = _read_settings(home), who.split("/")
    a = _account_row(name, account, s, now, paused, home)
    lines = [f"{who}: its suspension has ended by hand; it is {a['state']} now: {a['reason']}"] + _figures(a, now)
    limits, first = s["settings"]["limits"].get(name, {}) if s["guard"] == "on" else {}, len(lines)
    for wid, w in windows.items():
        if wid not in limits or w["confirmed"] or (w["resets_at"] and parse_time(w["resets_at"]) <= now):
            continue
        reset = f"its reset time {w['resets_at']} is still ahead" if w["resets_at"] else "its reset time is not known"
        lines.append(f"  {w['label']}: {reset}; a reading at its limit suspends the account again")
    on = [r["on"] for r in a["sessions"] if r["status"] == "waiting" and r["note"] is None]
    if len(lines) > first and any(on) and not all(on):
        lines.append("  the sessions below without \"last heard later\" are still on this account: they would use it")
    return lines + _to_resume(name, account, gate, paused, now, home) + _settings_end(s, now, home)


def _session_rows(provider, account, gate, paused, now, home):
    """The sessions a gate names: [{id, project, task, lane, status: stopping|stopped|waiting, note, on}].
    waiting: its suspension has ended and it is still to be resumed. `note` says why a stopped or
    waiting one is not resumed, or not now: _skip's word, or null. `on`: the other account it was last
    heard on, after this one, or null; that alone does not say that it works there."""
    rows, held = [], gate["suspension"]["sessions"] if gate["suspension"] else {}
    gone = _elsewhere(provider, account, [*held, *(gate["resume"]["pending"] if gate["resume"] else [])], home)
    for sid, status in held.items():
        rec, _ = _registered(sid, home)
        note = None
        if status == "stopped" and rec:
            by_hand = paused(rec)
            note = ("ended" if rec["ended"] is not None else "paused" if by_hand else "unreadable" if by_hand is None
                    else "blocked" if sid in gone and gone[sid][1] else None)
        rows.append((sid, status, note, rec))
    if gate["resume"]:
        state = _usable(provider, account, home)
        for sid in gate["resume"]["pending"]:
            known = state and state["resume"] and sid in state["resume"]["sessions"]
            # _skip changes this copy of the state only: nothing is written.
            rows.append((sid, "waiting", _skip(state, sid, paused, now, home) if known else None,
                         _registered(sid, home)[0]))
    nobody = {"project": None, "task": None, "lane": None}
    return [{"id": sid, **(_details(rec) if rec else nobody), "status": status, "note": note,
             "on": gone[sid][0] if sid in gone else None}
            for sid, status, note, rec in rows]


_NOTES = {"paused": "its lane is paused by hand: the guard does not resume it",
          "ended": "it has ended: not resumed", "moved": "another account has resumed it",
          "worked": "it has gone on by itself: not resumed",
          "unreadable": "its record or its lane's cannot be read now, so it waits",
          "blocked": "the account it is on now is suspended, so it waits for that one"}


def _session_text(row, provider):
    where = ", ".join(row[k] if k == "project" else f"{k} {row[k]}" for k in ("project", "task", "lane") if row[k])
    status = {"stopping": "still stopping", "stopped": "stopped", "waiting": "waits to be resumed"}[row["status"]]
    return (f"{status}: session {_own(row['id'])}" + (f" ({_own(where)})" if where else "")
            + (f"; last heard later, on {provider}/{row['on']}" if row["on"] else "")
            + (f"; {_NOTES[row['note']]}" if row["note"] else ""))


def overview(now, paused, home=None):
    """What `usage-guard status` shows; it reads only. _read_settings's guard, config, problem,
    settings, unused, unsupported and broken, `not_read` (_not_read), and `accounts`: every account,
    and each supported provider that has limits but no account, with account null (the default provider
    when there is nothing else):
    provider, account, supported
    state         read_gate's
    reason        why, in words without a figure: gate.json's reason names those noted when a limit was
                  reached, and the limit of then. The figures are in `windows`, with their time
    judged_at     when the account was last written. A change of settings, a stop report or a claim
                  renews it without a reading: it is not the time of any figure
    outdated      the settings changed since, and the account was not judged again under them
    limits_known  false when the settings cannot be used for it
    windows       window_view's rows, each with its `limit` in the settings now, null when it has none or
                  limits_known is false
    suspension    null | {id, since, ready, windows: [the ids of those that reached their limit]}
    resume        null | {by, ended_at}
    sessions      _session_rows
    problem       why its state.json cannot be used, or null
    left          suspended although the guard is not on
    by_hand       why only a resume by hand may end its suspension, or null; null too while that would be
                  refused, but for sessions last heard on another account
    by_hand_from  then the time from which it is not refused, unless a newer reading comes; else null"""
    s, now = _read_settings(home), int(now)
    found = all_accounts(home)
    names, supported = {name for name, _ in found}, provider_names()
    found += [(name, None) for name, limits in (s["settings"] or {"limits": {}})["limits"].items()
              if limits and name in supported and name not in names]
    return {**{k: s[k] for k in ("guard", "config", "problem", "settings", "unused", "unsupported", "broken")},
            "not_read": _not_read(s, now, home),
            "accounts": [_account_row(name, account, s, now, paused, home)
                         for name, account in found or [(DEFAULT_PROVIDER, None)]]}


def _account_row(name, account, s, now, paused, home):
    gate, state = read_gate(name, now, account=account, home=home), None
    row = {"provider": name, "account": account, "supported": True, "state": gate["state"],
           "reason": gate["reason"], "judged_at": gate["updated_at"], "outdated": False,
           "limits_known": False, "windows": [], "suspension": None,
           "resume": None, "sessions": [], "problem": None, "left": False, "by_hand": None,
           "by_hand_from": None}
    try:
        record = get_provider(name)
    except Refused as e:
        return {**row, "supported": False, "problem": _line(e.detail)}
    if account is not None:
        try:
            state, why = read_state(name, account, home)
            row["problem"] = None if state or why == "missing" else f"its state.json is {_line(why)}"
        except (OSError, Refused) as e:
            row["problem"] = f"its state.json cannot be used: {_line(e)}"
    limits = {}
    if s["settings"]:
        with contextlib.suppress(ConfigError):   # _read_settings names it
            limits = limits_for(s["settings"], record)
            row["limits_known"] = True
    row["windows"] = [{**w, "limit": limits.get(w["id"])} for w in window_view(record, state, now)]
    if account is not None:
        row["sessions"] = _session_rows(name, account, gate, paused, now, home)
    if gate["suspension"]:
        row.update(suspension={**{k: gate["suspension"][k] for k in ("id", "since", "ready")},
                               "windows": [w["id"] for w in gate["windows"]]},
                   left=s["guard"] in ("off", "unset"))
        row["reason"] = _held_reason(gate, row, now)
        if state and not state["suspension"]:   # a write that failed between the two files
            row["problem"] = ("this suspension has ended, but gate.json was not written then: the account's next "
                              "reading or any change of settings writes it")
        elif row["limits_known"]:   # else resume() refuses
            until = _over_until(record, limits, s["settings"], state, now) if state else None
            gone = any(r["status"] == "stopped" and r["on"] and r["note"] is None for r in row["sessions"])
            if until is None:
                row["by_hand"] = (_only_by_hand(gate, row["windows"], s["settings"], now)
                                  or (_MOVED if gone else None))
            elif gone:
                row.update(by_hand=_MOVED, by_hand_from=iso(until + 1))
    elif state and row["limits_known"] and row["judged_at"]:
        # The same readings at the same time, under the settings of now, in a copy that nobody writes.
        # A later write can have moved that time, so a reading that only grew old is no sign of a change.
        again, at = json.loads(json.dumps(state)), parse_time(row["judged_at"])
        _evaluate(record, again, s["settings"], at, home, [])
        aged = (again["state"] == "UNKNOWN" and state["state"] != "DISABLED"
                and any(w["id"] in limits and w["status"] in ("stale", "expired")
                        for w in window_view(record, state, at)))
        row["outdated"] = (state["reason"].startswith(_UNUSABLE)
                           or again["state"] != state["state"] and not aged)
    if gate["resume"]:
        row["resume"] = {k: gate["resume"][k] for k in ("by", "ended_at")}
    if row["state"] in _NEAR:
        near = [w["label"] for w in row["windows"] if w["limit"] is not None and w["status"] == "fresh"
                and _level(w["used_percent"], w["limit"], s["settings"]) == row["state"]]
        row["reason"] = f"{', '.join(near)}: {_NEAR[row['state']]}" if near else "near a limit when it was judged"
    return row


_NEAR = {"WARNING": "near its limit", "DRAINING": "so near its limit that no new work should start"}
_MOVED = "a session that stopped here was last heard on another account"


def _held_reason(gate, row, now):
    """Why the account of `row` is suspended, with no figure: what was noted when a limit was reached is
    old by now, and the limit may be another."""
    rows, parts = {w["id"]: w for w in row["windows"]}, []
    known, free = row["limits_known"] and not row["left"], True
    limits = {i: w["limit"] for i, w in rows.items() if w["limit"] is not None}
    for w in gate["windows"]:
        raised = known and _raised(w, limits.get(w["id"]))
        free = free and bool(raised or w["confirmed"])
        parts.append(f"{w['label']}: reached the limit" + (" it had then, raised or removed since" if raised else "")
                     + f", {_reset_text(w, now)}")
    if gate["suspension"]["ready"]:
        parts.append("ready to resume by hand")
    elif known and free:
        parts += [f"waits for a reading of {label}: {why}" for label, why in _unread(limits, rows)]
    return "; ".join(parts)


def _only_by_hand(gate, windows, config, now):
    """Why a suspension may need a resume by hand; None while the next reading can still end it. Not
    asked while a fresh one is at a limit: resume() refuses then."""
    limited = [w for w in windows if w["limit"] is not None]
    limits = {w["id"]: w["limit"] for w in limited}
    if gate["suspension"]["ready"]:
        return "its reset is confirmed, and it does not resume by itself"
    none_since = "; after a switch to another account none may come any more"
    for w in gate["windows"]:
        if w["confirmed"] or _raised(w, limits.get(w["id"])):   # as _try_end: this one holds nothing
            continue
        if w["resets_at"] is None:
            return f"{w['label']}: its reset time is not known yet, and until it is no reading confirms the reset"
        due = parse_time(w["resets_at"]) + config["resume_delay_minutes"] * 60
        if due <= now:
            return (f"{w['label']}: no reading that could confirm the reset has come since {iso(due)}, its reset "
                    f"time and the delay{none_since}")
        return None
    for w in limited:
        if w["status"] != "fresh":
            return f"{w['label']}: {_NOT_FRESH[w['status']]}, and the suspension waits for one{none_since}"
    return (f"{', '.join(w['label'] for w in gate['windows'])}: the limit was raised or removed since, which "
            f"the next reading applies{none_since}")


def _span(seconds):
    minutes = int(seconds) // 60
    days, hours = minutes // 1440, minutes // 60 % 24
    if days:
        return f"{days} d {hours} h"
    return f"{hours} h {minutes % 60} min" if hours else f"{minutes} min" if minutes else "less than a minute"


def _window_text(w, limits_known, now):
    """One window in words; only a fresh reading is said to be what is used now."""
    limit = ("limit not known, the settings cannot be used" if not limits_known else
             "no limit" if w["limit"] is None else f"limit {w['limit']:g}%")
    if w["status"] == "none":
        return f"{_own(w['label'])}: {_NOT_FRESH['none']}; {limit}"
    shown = w if w["status"] == "fresh" else w["last"]
    ago = _span(max(0, now - parse_time(shown["measured_at"]))) + " ago"
    if w["status"] == "fresh":
        text = f"{shown['used_percent']:g}% used, {limit}; read {ago}"
    else:
        text = f"not known now ({_NOT_FRESH[w['status']]}; it was {shown['used_percent']:g}% {ago}); {limit}"
    resets = parse_time(w["resets_at"])
    if resets is None:
        reset = "reset time not known"
    elif resets > now:
        reset = f"resets {w['resets_at']}, in {_span(resets - now)}"
    else:
        reset = f"its reset time was {w['resets_at']}"
    return f"{_own(w['label'])}: {text}; {reset}"


def _held_lines(a):
    """What a person can do about the suspension of overview's account `a`: a line, or none."""
    who = f"{a['provider']}/{a['account']}"
    if a["left"]:
        return ["  still suspended although the guard is not on: its next reading ends that, and so does "
                f"`lipok.py usage-guard {'resume ' + who if a['limits_known'] else 'disable'}`"]
    if a["suspension"] and not a["limits_known"]:
        return ["  this suspension goes on while the settings cannot be used: correct them first"]
    if a["by_hand"]:
        return [f"  {a['by_hand']}. To end the suspension by hand: `lipok.py usage-guard resume {who}`"
                + (f", from {a['by_hand_from']} on: before that a reading at a limit still counts here, and it is "
                   "refused" if a["by_hand_from"] else "")]
    return []


def _status_lines(view, now):
    config, lines = view["settings"], ["settings: " + view["config"]]
    if config:
        lines.append(f"auto-resume: on, {config['resume_delay_minutes']:g} min after a reset that a reading confirms"
                     if config["auto_resume"] else "auto-resume: off, after a reset a suspension is ended by hand")
    lines += _settings_notes(view)
    for a in view["accounts"]:
        who = a["provider"] + (f"/{a['account']}" if a["account"] else "")
        at = parse_time(a["judged_at"])
        lines += ["", f"{who}: {a['state']}" + ("" if at is None else f", as judged {_span(max(0, now - at))} ago")
                  + f": {a['reason']}"]
        if a["problem"] and a["supported"]:   # else the reason says it
            lines.append(f"  {a['problem']}")
        if a["outdated"]:
            lines.append("  the settings changed since then: the account's next reading applies them")
        lines += [f"  {_window_text(w, a['limits_known'], now)}" for w in a["windows"]]
        if a["suspension"]:
            lines.append(f"  suspended since {a['suspension']['since']}")
        if a["resume"]:
            lines.append(f"  its last suspension ended {a['resume']['ended_at']} (by: {a['resume']['by']})")
        lines += [f"  {_session_text(r, a['provider'])}" for r in a["sessions"]]
        lines += _held_lines(a)
    return lines + ["", _guard_line(view, view["not_read"])]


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
    except (OSError, ValueError, Unfinished) as e:   # ConfigError is a ValueError
        lipok_state._out(f"ERROR {e}\n")
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
