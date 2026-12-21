#!/usr/bin/env bash
# Tests for lipok_usage.py, the usage readings and settings. Settings: no file is disabled, a file
# that cannot be used is an error and stays as it was, ranges, unknown fields and their order kept,
# writers at once lose no field. Providers: the records, a made-up provider in a file of its own
# with other windows, names without an adapter, adapter files that do not work, no window of one
# provider named outside its adapter. Readings: both raw forms of the claude adapter, values that
# are refused, the newest of each source and the highest of them, the current window, readings
# without a reset time, the same state whatever order they arrive in, stale and expired ones, a
# clock that was wrong. Accounts: ids, isolation, the raw value in no file and no message. State:
# a broken file set aside, a newer schema left alone, history bounded; several processes
# publishing at once while one reads, none lost, none older over newer. Policy: every threshold, the
# strongest window, what ends a suspension and what does not, the sessions it stopped and their one
# resume, the gate and its readers, a suspension that outlives a broken file, a whole scripted run.
# The examples in tests/fixtures/usage/, which other components read: written and read exactly. The
# command line. `lipok.py usage-guard`, the entry for callers outside Python: what it answers with no
# settings, its refusals and errors, lanes paused by hand, how long it waits for a busy lock, and that
# `lipok.py usage` is as it was. The commands people type, `lipok.py config` and `usage-guard
# set|status|enable|disable|resume`: settings kept and refused, when the guard is turned on, what each
# change did, that status only reads and never shows an old figure as today's, the resume by hand.
# The clock is passed in: no test waits for one, but `busy`, which waits for a lock (about 15 s).
# Usage: bash tests/usage.sh <path to lipok_usage.py> <empty test dir>
# (on Windows the test dir in drive-letter form, `cygpath -m`)
set -u
PY="$1"; T="$2"
export LIPOK_HOME="$T/home"; mkdir -p "$LIPOK_HOME"   # never the real ~/.lipok
PASS=0; FAIL=0
t() { # t <name> <expected exit> <expected last line> -- cmd...
  local name="$1" ex="$2" last="$3"; shift 4
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" = "$ex" ] && [ "$(printf '%s\n' "$out" | tail -1 | tr -d '\r')" = "$last" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $name: rc=$rc out=$out"; fi
}
SRC="$PY"; if command -v cygpath >/dev/null 2>&1; then SRC=$(cygpath -u "$PY"); fi
STATE="$(dirname "$SRC")/lipok_state.py"
HERE="$(cd "$(dirname "$0")" && pwd)"; if command -v cygpath >/dev/null 2>&1; then HERE=$(cygpath -m "$HERE"); fi
# The module and lipok_state.py alone in a folder whose name has a space; a second folder adds
# adapter files beside an unchanged copy.
A="$T/a lone"; B="$T/adapters"
mkdir -p "$A" "$B"
cp "$SRC" "$STATE" "$A/"; cp "$SRC" "$STATE" "$B/"
U=(python -I "$A/lipok_usage.py")
# And the two beside lipok.py; D is a lipok.py without them.
C="$T/entry"; D="$T/bare"
mkdir -p "$C" "$D"
cp "$SRC" "$STATE" "$(dirname "$SRC")/lipok.py" "$C/"; cp "$(dirname "$SRC")/lipok.py" "$D/"

cat > "$B/lipok_usage_orbit.py" <<'PYEOF'
def normalize(raw):
    if not isinstance(raw, dict) or "used" not in raw:
        raise ValueError("no used")
    return [{"id": k, "used_percent": v, "resets_at": raw.get("until")} for k, v in raw["used"].items()]


PROVIDER = dict(name="orbit", measure="pull", block="launch-only", confirm_reset="no",
                resume="manual", stale_seconds=60, normalize=normalize,
                windows=[{"id": "minute", "label": "A minute"}, {"id": "moon", "label": "A moon"}])
PYEOF
echo 'PROVIDER = dict(name="other")' > "$B/lipok_usage_short.py"
echo 'raise RuntimeError("no")' > "$B/lipok_usage_raises.py"
sed 's/"orbit"/"elsewhere"/' "$B/lipok_usage_orbit.py" > "$B/lipok_usage_misnamed.py"
sed -e 's/"orbit"/"fielded"/' -e 's/"label": "A moon"/"label": "A moon", "field": "enabled"/' "$B/lipok_usage_orbit.py" > "$B/lipok_usage_fielded.py"

# probe.py <module path> <check> <work dir> [args]: prints "OK <check>" or raises.
cat > "$T/probe.py" <<'PYEOF'
import importlib.util, itertools, json, os, pathlib, re, subprocess, sys, time
sys.dont_write_bytecode = True   # the module sets it only once it runs
path, check, work, args = sys.argv[1], sys.argv[2], pathlib.Path(sys.argv[3]), sys.argv[4:]
spec = importlib.util.spec_from_file_location("lipok_usage", path)
m = importlib.util.module_from_spec(spec); sys.modules["lipok_usage"] = m; spec.loader.exec_module(m)
H = work / check
me = [sys.executable, "-I", os.path.abspath(__file__), path]
T0 = m.parse_time("2026-03-01T10:00:00Z")   # a work day's start; R1 the first window's reset
R1, R2 = T0 + 3600, T0 + 3600 + 18000
iso = m.iso


def refused(reason, f, *a, **kw):
    try:
        f(*a, **kw)
    except m.Refused as e:
        assert e.reason == reason, (reason, str(e))
        return str(e)
    raise AssertionError(f"not refused: {reason}")


def config_error(f, *a, **kw):
    try:
        f(*a, **kw)
    except m.ConfigError as e:
        return str(e)
    raise AssertionError("no ConfigError")


def put(text, home=H):
    p = m.config_path(home)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_bytes(text if isinstance(text, bytes) else text.encode("utf-8"))
    return p


def guard(**kw):
    return json.dumps({"usage_guard": kw})


def pub(used, at=T0, resets=R1, source="a", now=None, window="short", home=H, **kw):
    return m.publish("simulated", source, iso(at),
                     {"windows": [{"id": window, "used_percent": used,
                                   "resets_at": None if resets is None else iso(resets)}]},
                     at if now is None else now, home=home, **kw)


def view(now, window="short", home=H, account="default", provider="simulated"):
    state, why = m.read_state(provider, account, home)
    assert why is None, why
    return {r["id"]: r for r in m.window_view(m.get_provider(provider), state, now)}[window]


def got(now, **kw):
    r = view(now, **kw)
    return r["status"], r["used_percent"]


def setup(home=H, enabled=True, short=90, long=95, **kw):
    """Settings for the simulated provider; a limit of None is not set."""
    limits = {k: v for k, v in (("short", short), ("long", long)) if v is not None}
    put(guard(enabled=enabled, providers={"simulated": {"limits": limits}}, **kw), home)


def both(short, long, at=T0, sr=R1, lr=R2 + 99999, source="a", home=H, now=None, **kw):
    """Publish both windows; the gate that came of it."""
    rows = [{"id": i, "used_percent": u, "resets_at": None if r is None else iso(r)}
            for i, u, r in (("short", short, sr), ("long", long, lr)) if u is not None]
    return m.publish("simulated", source, iso(at), {"windows": rows}, at if now is None else now, home=home,
                     **kw)["gate"]


def reg(sid, home=H, ended=None, provider="simulated", project="owner/repo", lane="1", seen=T0):
    p = m.lipok_state.session_path(sid, home)
    p.parent.mkdir(parents=True, exist_ok=True)
    rec = {"schema": 1, "id": sid, "role": "worker", "project": project, "task": "t1", "lane": lane,
           "folder": "/work", "registered": iso(T0), "last_seen": iso(seen), "ended": ended, "provider": provider}
    if provider is None:
        del rec["provider"]
    p.write_text(json.dumps(rec), "utf-8")


def state_of(home=H, account="default", provider="simulated"):
    s, why = m.read_state(provider, account, home)
    assert why is None, why
    return s


def gate_of(home=H, account="default", provider="simulated"):
    return json.loads((m.account_dir(provider, account, home) / "gate.json").read_text("utf-8"))


def events(home=H, account="default", provider="simulated"):
    return [e["event"] for e in m.read_history(provider, account, home)]


def flags(g):
    return g["state"], g["block"], g["launch"]


def nobody(rec):
    return False


def config_to(now=T0, home=H, **kw):
    """Change settings; every account must have been judged again."""
    names = {"short": "usage_guard.providers.simulated.limits.short",
             "long": "usage_guard.providers.simulated.limits.long"}
    _, _, missed = m.set_config({names.get(k, f"usage_guard.{k}"): v for k, v in kw.items()}, now, home)
    assert missed == [], missed


PAUSED, WAITING = ("PAUSED_USAGE", True, False), ("WAITING_RESET", True, False)
RUNS = ("NORMAL", False, True)


if check == "config-absent":
    for text in (None, "{}", '{"other": 1}', '{"usage_guard": {}}', guard(five_hour_limit=90)):
        if text is not None:
            put(text)
        c = m.load_config(H)
        assert c["enabled"] is False, text
        assert {k: c[k] for k in ("warning_margin", "stop_new_agents_margin", "auto_resume",
                                  "resume_delay_minutes", "notifications")} == {
            "warning_margin": 5, "stop_new_agents_margin": 2, "auto_resume": True,
            "resume_delay_minutes": 5, "notifications": True}, c
    assert c["limits"] == {"claude": {"five_hour": 90}}, c
elif check == "config-read":
    put(b"\xef\xbb\xbf" + guard(enabled=True, five_hour_limit=80, weekly_limit=100, warning_margin=7.5,
                               stop_new_agents_margin=7.5, resume_delay_minutes=0, auto_resume=False,
                               notifications=False, later={"x": 1},
                               providers={"simulated": {"limits": {"short": 1}, "note": 1}, "nobody": {}}).encode())
    c = m.load_config(H)
    assert c == {"enabled": True, "warning_margin": 7.5, "stop_new_agents_margin": 7.5,
                 "auto_resume": False, "resume_delay_minutes": 0, "notifications": False,
                 "limits": {"claude": {"five_hour": 80, "seven_day": 100}, "simulated": {"short": 1}}}, c
    assert m.limits_for(c, m.CLAUDE) == {"five_hour": 80, "seven_day": 100}
    assert m.limits_for(c, m.SIMULATED) == {"short": 1}
    assert m.limits_for(m.load_config(work / "nowhere"), m.CLAUDE) == {}
elif check == "config-broken":
    bad = ["", "{", "[]", "null", '{"a": 1, "a": 2}', b"\xff\xfe{", '{"usage_guard": null}', '{"usage_guard": []}',
           '{"usage_guard": {"enabled": true, "warning_margin": NaN}}']
    bad += [guard(**kw) for kw in (
        {"enabled": "yes"}, {"enabled": 1}, {"enabled": None}, {"auto_resume": 0}, {"notifications": "on"},
        {"five_hour_limit": 0}, {"five_hour_limit": 0.5}, {"five_hour_limit": 101}, {"weekly_limit": "90"},
        {"weekly_limit": True}, {"weekly_limit": None}, {"warning_margin": -1}, {"warning_margin": 100},
        {"stop_new_agents_margin": 6}, {"warning_margin": 1}, {"resume_delay_minutes": -1},
        {"resume_delay_minutes": 1441}, {"providers": []}, {"providers": {"simulated": 1}},
        {"providers": {"simulated": {"limits": []}}}, {"providers": {"simulated": {"limits": {"short": 0}}}},
        {"providers": {"claude": {"limits": {"five_hour": 50}}}})]
    for text in bad:
        p = put(text)
        before = p.read_bytes()
        config_error(m.load_config, H)
        assert p.read_bytes() == before
    for text in ("", "{", "[]", '{"usage_guard": []}'):   # and no change is made to such a file
        p = put(text)
        config_error(m.set_config, {"usage_guard.enabled": False}, T0, H)
        assert p.read_bytes() == text.encode(), text
    put(guard(enabled=True, providers={"simulated": {"limits": {"shrot": 50}}}))
    assert "short, long" in config_error(m.limits_for, m.load_config(H), m.SIMULATED)
elif check == "config-set":
    p = m.config_path(H)
    before, after, missed = m.set_config({"usage_guard.enabled": True, "usage_guard.five_hour_limit": 90}, T0, H)
    assert before["enabled"] is False and after["enabled"] is True and missed == [], (before, after)
    assert json.loads(p.read_text("utf-8")) == {"usage_guard": {"enabled": True, "five_hour_limit": 90}}
    text = ('{"z": {"é": [1, 2.5]}, "usage_guard": {"new": null, "weekly_limit": 95, "enabled": true, '
            '"providers": {"later": {"k": 1}, "simulated": {"own": 2}}, "five_hour_limit": 90}, "a": 1}')
    put(text)
    m.set_config({"usage_guard.weekly_limit": 85, "usage_guard.providers.simulated.limits.long": 70}, T0, H)
    want = json.loads(text)
    want["usage_guard"]["weekly_limit"] = 85
    want["usage_guard"]["providers"]["simulated"]["limits"] = {"long": 70}
    raw = p.read_bytes()
    assert json.dumps(json.loads(raw)) == json.dumps(want), raw   # dumps: the order too
    assert "é".encode() in raw and b"\r" not in raw
    same = p.stat().st_mtime_ns
    m.set_config({"usage_guard.weekly_limit": 85}, T0, H)
    assert p.stat().st_mtime_ns == same and p.read_bytes() == raw
    for path, value, reason in (
            ("usage_guard.five_hour_limit", 0, "bad-value"), ("usage_guard.weekly_limit", 101, "bad-value"),
            ("usage_guard.weekly_limit", "85", "bad-value"), ("usage_guard.enabled", 1, "bad-value"),
            ("usage_guard.stop_new_agents_margin", 6, "bad-value"),
            ("usage_guard.five_hours_limit", 90, "bad-setting"), ("usage_guard", {}, "bad-setting"),
            ("enabled", True, "bad-setting"), ("usage_guard.providers.simulated", {}, "bad-setting"),
            ("usage_guard.providers.simulated.limits.week", 50, "bad-setting"),
            ("usage_guard.providers.claude.limits.five_hour", 50, "bad-value"),
            ("usage_guard.providers.nobody.limits.day", 50, "not-supported")):
        refused(reason, m.set_config, {path: value}, T0, H)
        refused(reason, m.set_config, {"usage_guard.auto_resume": False, path: value}, T0, H)
        assert p.read_bytes() == raw, path
    # A bad value can be mended, and 1 is not taken for true.
    put(guard(enabled=1, weekly_limit=150))
    refused("bad-value", m.set_config, {"usage_guard.weekly_limit": 95}, T0, H)
    before, after, _ = m.set_config({"usage_guard.weekly_limit": 95, "usage_guard.enabled": True}, T0, H)
    assert before is None and after["limits"] == {"claude": {"seven_day": 95}}
    assert '"enabled": true' in p.read_text("utf-8")
    # None removes a limit, also one that does nothing and stands in the way; nothing else.
    put(guard(enabled=True, weekly_limit=95, providers={"claude": {"limits": {"five_hour": 50}},
                                                        "cluade": {"limits": {"day": 50}}}))
    refused("bad-value", m.set_config, {"usage_guard.enabled": False}, T0, H)
    m.set_config({f"usage_guard.{k}": None for k in ("weekly_limit", "five_hour_limit",
        "providers.claude.limits.five_hour", "providers.cluade.limits.day")}, T0, H)
    assert m.load_config(H)["limits"] == {} and m.load_config(H)["enabled"] is True
    refused("bad-value", m.set_config, {"usage_guard.enabled": None}, T0, H)
elif check == "config-history":
    pub(10, account="one"); pub(10, account="two")
    m.set_config({"usage_guard.enabled": True}, T0, H)
    m.set_config({"usage_guard.enabled": True}, T0 + 5, H)   # no change, no line
    for account in m.accounts("simulated", H):
        assert m.read_history("simulated", account, H)[1:] == [
            {"schema": 1, "ts": iso(T0), "event": "config.changed",
             "changed": {"usage_guard.enabled": [None, True]}},
            {"schema": 1, "ts": iso(T0), "event": "state.changed", "from": "DISABLED", "to": "NORMAL",
             "reason": "no limits are set"}]
    # A history that cannot be written stops nothing: the settings and the accounts are changed.
    bad = m.accounts("simulated", H)[0]
    p = m.account_dir("simulated", bad, H) / "history.jsonl"
    p.unlink(); p.mkdir()
    _, after, missed = m.set_config({"usage_guard.enabled": False}, T0, H)
    assert after["enabled"] is False and missed == [] and gate_of(account=bad)["state"] == "DISABLED", missed
    assert m.load_config(H)["enabled"] is False
    # Nor does an account whose adapter is gone, and the others are judged all the same.
    (H / "usage/gone/default").mkdir(parents=True)
    _, _, missed = m.set_config({"usage_guard.enabled": True}, T0, H)
    assert [x[0] for x in missed] == ["gone"], missed
    assert gate_of(account=m.accounts("simulated", H)[1])["state"] == "NORMAL"
elif check == "config-race":   # each writer its own setting; it must find its last value in place
    fields = ["usage_guard.five_hour_limit", "usage_guard.weekly_limit",
              "usage_guard.providers.simulated.limits.short", "usage_guard.providers.simulated.limits.long"]
    put('{"mine": "kept"}')
    procs = [subprocess.Popen(me + ["config-writer", str(work), str(H), f]) for f in fields]
    assert [p.wait() for p in procs] == [0] * 4
    data = json.loads(m.config_path(H).read_text("utf-8"))
    assert data["mine"] == "kept"
    assert m.load_config(H)["limits"] == {"claude": {"five_hour": 20, "seven_day": 20},
                                          "simulated": {"short": 20, "long": 20}}, data
elif check == "config-writer":
    home, field = args
    last = None
    for n in range(1, 21):
        before, _, _ = m.set_config({field: n}, T0, pathlib.Path(home))
        limits = before["limits"]
        seen = {"five_hour_limit": ("claude", "five_hour"), "weekly_limit": ("claude", "seven_day"),
                "short": ("simulated", "short"), "long": ("simulated", "long")}[field.split(".")[-1]]
        assert limits.get(seen[0], {}).get(seen[1]) == last, (field, n, limits)
        last = n
elif check == "providers":
    c = m.get_provider("claude")
    assert {k: c[k] for k in ("measure", "block", "confirm_reset", "resume", "stale_seconds")} == {
        "measure": "push", "block": "hard", "confirm_reset": "yes", "resume": "auto", "stale_seconds": 900}
    assert m.provider_names() == ["claude", "simulated"]
    for name in ("gemini", "openai", "../x", "Claude", "", None, "a" * 33):
        refused("not-supported", m.get_provider, name)
        refused("not-supported", m.publish, name, "a", iso(T0), {}, T0, home=H)
    assert not H.exists()
    good = dict(name="x", measure="push", block="hard", confirm_reset="yes", resume="auto",
                stale_seconds=1, windows=[{"id": "w", "label": "W"}], normalize=lambda r: [])
    m.make_provider(**good)
    for key, value in (("name", "con"), ("name", "X"), ("measure", "poll"), ("block", True),
                       ("confirm_reset", True), ("resume", "yes"), ("stale_seconds", 0), ("normalize", None),
                       ("windows", []), ("windows", [{"id": "a:b", "label": "W"}]),
                       ("windows", [{"id": "w"}]), ("windows", [{"id": "w", "label": "W"}] * 2),
                       ("windows", [{"id": "w", "label": "W", "field": 1}]),
                       ("windows", [{"id": "w", "label": "W", "option": "A b"}]),
                       ("windows", [{"id": "w", "label": "W", "option": None}]),
                       ("windows", [{"id": "w", "label": "W", "option": "provider"}]),
                       ("windows", [{"id": "v", "label": "V", "option": "w"}, {"id": "w", "label": "W"}])):
        try:
            m.make_provider(**{**good, key: value})
        except ValueError:
            continue
        raise AssertionError((key, value))
elif check == "adapter-file":   # run on the folder that has the adapter files
    assert m.provider_names() == ["claude", "fielded", "misnamed", "orbit", "raises", "short", "simulated"]
    for name in ("fielded", "misnamed", "raises", "short"):
        refused("bad-adapter", m.get_provider, name)
    r = m.publish("orbit", "api", iso(T0), {"used": {"minute": 99, "moon": 3, "sun": 1}, "until": iso(T0 + 50)},
                  T0, home=H)
    assert r["kept"] == ["minute", "moon"] and r["refused"] == [["'sun'", "not a window's id"]], r
    assert got(T0 + 49, window="minute", provider="orbit") == ("fresh", 99)
    assert got(T0 + 50, window="minute", provider="orbit") == ("expired", None)
    m.set_config({"usage_guard.enabled": True, "usage_guard.providers.orbit.limits.moon": 40}, T0, H)
    assert m.limits_for(m.load_config(H), m.get_provider("orbit")) == {"moon": 40}
    # The policy with windows of its own, and what a provider that can only refuse launches means.
    def orbit(moon, at, until):
        return m.publish("orbit", "api", iso(at), {"used": {"moon": moon}, "until": iso(until)}, at, home=H)["gate"]
    g = orbit(41, T0 + 10, T0 + 100)
    assert flags(g) == ("WAITING_RESET", False, False) and g["windows"][0]["id"] == "moon", g
    assert m.read_gate("orbit", T0 + 9999, home=H) == g                       # it holds without a block too
    g = orbit(1, T0 + 100 + 300, T0 + 9999)                                   # confirmed; by hand alone
    assert flags(g) == ("WAITING_RESET", False, False) and g["suspension"]["ready"] is True, g
    assert flags(m.resume("orbit", "default", T0 + 401, H)) == RUNS
    refused("bad-reading", m.publish, "orbit", "api", iso(T0), {}, T0, home=H)
    refused("bad-reading", m.publish, "orbit", "api", iso(T0), {"used": [1]}, T0, home=H)
    rec = m.get_provider("orbit")
    for e in (IndexError, RuntimeError):
        def normalize(raw):
            raise e("no")
        refused("bad-reading", m._checked_windows, {**rec, "normalize": normalize}, {})
elif check == "neutral":
    text = open(path, encoding="utf-8").read()
    start, end = text.index("# --- claude:"), text.index("# --- simulated:")
    assert start < end
    rest = text[:start] + text[end:]
    assert re.search("five_hour", text[start:end])
    found = re.findall(r"(?i).*(?:five.?hour|5.?hour|seven.?day|7.?day|week).*", rest)
    assert not found, found
    assert "lipok.py" not in "".join(re.findall(r"(?m)^(?:import|from).*$", text))
elif check == "claude-raw":
    both = [("usage", {"rateLimits": [{"kind": "five_hour", "percentUsed": 11, "resetsAt": iso(R1)},
                                      {"kind": "seven_day", "percentUsed": 23.5, "resetsAt": iso(R2)},
                                      {"kind": "spend_limit", "percentUsed": 130.2}], "context": {}}),
            ("get_usage", {"plan": {"status": "ok", "plan": "Any", "windows": [
                {"label": "5-hour limit", "percentUsed": 12, "resetsAt": "2026-03-01T11:00:00.000Z", "resetsIn": "1h"},
                {"label": "Weekly · all models", "percentUsed": 24, "resetsAt": "2026-03-01T17:00:00.000+01:00"},
                {"label": "Weekly · Model X", "percentUsed": 99, "resetsAt": iso(R2)},
                {"label": "five_hour", "percentUsed": 98}]}, "context": {"percentUsed": 67}})]
    for source, raw in both:
        r = m.publish("claude", source, iso(T0), raw, T0, home=H)
        assert not r["refused"] and not r["ignored"], r
    state, _ = m.read_state("claude", "default", H)
    v = {r["id"]: r for r in m.window_view(m.CLAUDE, state, T0)}
    assert list(v) == ["five_hour", "seven_day", "kind:spend_limit", "label:Weekly · Model X",
                       "label:five_hour"], list(v)
    assert [(r["used_percent"], r["source"]) for r in v.values()] == [
        (12, "get_usage"), (24, "get_usage"), (130.2, "usage"), (99, "get_usage"), (98, "get_usage")], v
    assert v["five_hour"]["resets_at"] == iso(R1) and v["seven_day"]["resets_at"] == iso(R2)
    assert v["five_hour"]["label"] == "5-hour limit" and v["label:Weekly · Model X"]["label"] == "Weekly · Model X"
    for raw in (None, [], {}, {"rateLimits": None}, {"plan": {"status": "unavailable"}},
                {"plan": {"status": "not_applicable", "windows": []}}, {"plan": {"status": "ok"}}):
        refused("bad-reading", m.publish, "claude", "usage", iso(T0), raw, T0, home=H)
    refused("no-reading", m.publish, "claude", "usage", iso(T0), {"rateLimits": []}, T0, home=H)
elif check == "bad-values":
    ok = {"kind": "seven_day", "percentUsed": 5}
    for row in ({"kind": "five_hour"}, {"kind": "five_hour", "percentUsed": None},
                {"kind": "five_hour", "percentUsed": "50"}, {"kind": "five_hour", "percentUsed": True},
                {"kind": "five_hour", "percentUsed": -1}, {"kind": "five_hour", "percentUsed": float("nan")},
                {"kind": "five_hour", "percentUsed": float("inf")}, {"kind": "five_hour", "percentUsed": 10 ** 400},
                {"kind": "five_hour", "percentUsed": 5, "resetsAt": "soon"},
                {"kind": "five_hour", "percentUsed": 5, "resetsAt": 1772366400},
                {"kind": "five_hour", "percentUsed": 5, "resetsAt": "2026-03-01T11:00:00"},
                {"kind": "five_hour", "percentUsed": 5, "resetsAt": "9999-12-31T23:59:59-05:00"},
                {"percentUsed": 5}, {"kind": 5, "percentUsed": 5}, {"kind": "a\nb", "percentUsed": 5},
                {"kind": "k" * 300, "percentUsed": 5}, "row", None):
        refused("no-reading", m.publish, "claude", "usage", iso(T0), {"rateLimits": [row]}, T0, home=work / "none")
        r = m.publish("claude", "usage", iso(T0), {"rateLimits": [row, ok]}, T0, home=H)
        assert len(r["refused"]) == 1 and r["kept"] + [i for i, _ in r["ignored"]] == ["seven_day"], (row, r)
    assert not (work / "none").exists()
    state, _ = m.read_state("claude", "default", H)
    assert list(state["windows"]) == ["seven_day"], state
    for label in ("\ud800", "x" * 201, None, ""):     # a bad label costs only the label
        good, bad = m._checked_windows(m.SIMULATED, {"windows": [{"id": "x:y", "used_percent": 1, "label": label}]})
        assert good[0]["label"] == "x:y" and not bad, good
    raw = {"windows": [{"id": "short", "used_percent": 1}]}
    for source in ("", "A", "a b", None, "x" * 65):
        refused("bad-source", m.publish, "simulated", source, iso(T0), raw, T0, home=H)
    for at in (None, 5, "2026-03-01", "2026-03-01T10:00:00", "2026-13-01T10:00:00Z", "1970-01-01T00:00:00Z"):
        refused("bad-time", m.publish, "simulated", "a", at, raw, T0, home=H)
    for s in ("", "../x", "nul", 5):
        refused("bad-session", m.publish, "simulated", "a", iso(T0), raw, T0, session=s, home=H)
    assert m.parse_time("2026-03-01T10:00:00.9Z") == T0 and m.parse_time("2026-03-01T10:00:00.9Z", up=True) == T0 + 1
    assert m.parse_time("2026-03-01T10:00:00.000Z", up=True) == T0
    assert m.parse_time("2026-03-01T12:30:00+02:30") == m.parse_time("2026-03-01T05:00:00-0500") == T0
elif check == "which-wins":
    pub(50, at=T0 + 100)
    assert pub(90, at=T0 + 50, now=T0 + 100)["ignored"] == [["short", "not newer"]]
    assert got(T0 + 100) == ("fresh", 50)
    pub(51, at=T0 + 90, source="b", now=T0 + 100)   # a point higher, older: still the value
    assert view(T0 + 100)["source"] == "b" and got(T0 + 100) == ("fresh", 51)
    pub(50, at=T0 + 110)                             # the lower source speaks again: no flapping
    assert got(T0 + 110) == ("fresh", 51)
    assert view(T0 + 110)["last"]["source"] == "a"
    pub(49, at=T0 + 120, source="b")                 # the same source, newer and lower: taken
    assert got(T0 + 120) == ("fresh", 50)
    assert pub(50, at=T0 + 110, now=T0 + 120)["ignored"] == [["short", "not newer"]]   # sent twice
    assert pub(52, at=T0 + 110, now=T0 + 120)["kept"] == ["short"]                     # one second: the higher
    r = m.publish("simulated", "c", iso(T0 + 120), {"windows": [
        {"id": "short", "used_percent": 70, "resets_at": iso(R1)},
        {"id": "short", "used_percent": 60, "resets_at": iso(R1)}]}, T0 + 120, home=H)
    assert r["kept"] == ["short"] and got(T0 + 120) == ("fresh", 70), r
elif check == "windows":
    pub(96, resets=R1); pub(95, resets=R1 + 60, source="b")   # within the tolerance: one window
    assert view(T0)["resets_at"] == iso(R1 + 60) and got(T0) == ("fresh", 96)
    pub(3, at=R1 + 100, resets=R2)                             # later: a new one, the old readings go
    assert got(R1 + 100) == ("fresh", 3)
    assert pub(96, at=R1 + 200, resets=R1, source="b")["ignored"] == [["short", "older window"]]
    assert got(R1 + 200) == ("fresh", 3)
    pub(40, window="long", resets=None)
    assert got(T0, window="long") == ("fresh", 40)             # a provider without reset times
    pub(10, at=T0 + 60, window="long", resets=None)
    assert got(T0 + 60, window="long") == ("fresh", 10)
elif check == "stale":
    pub(50, at=T0); pub(60, at=T0 + 300, source="b")
    limit = m.SIMULATED["stale_seconds"]
    assert got(T0 + limit) == ("fresh", 60)
    assert view(T0 + 300 + limit)["status"] == "fresh" and got(T0 + 300 + limit + 1) == ("stale", None)
    pub(40, at=T0 + 1000)                                      # b's higher one is stale: not used
    assert got(T0 + 1000) == ("fresh", 40)
    assert view(T0 + 2000)["last"] == {"source": "a", "used_percent": 40, "measured_at": iso(T0 + 1000),
                                       "resets_at": iso(R1)}
    pub(90, at=R1 - 10)
    assert got(R1 - 1) == ("fresh", 90) and got(R1) == ("expired", None)
    assert view(R1)["last"]["used_percent"] == 90
    pub(90, at=R1 + 5, resets=R1)                              # the old window, read after its end
    assert got(R1 + 5) == ("expired", None)
    pub(0, at=R1 + 10, resets=None)                            # read after it, no reset time: a new one
    assert got(R1 + 10) == ("fresh", 0)
    assert pub(90, at=R1 + 11, resets=R1, source="b")["ignored"] == [["short", "older window"]]
    assert pub(90, at=R1 - 5, resets=None, source="b", now=R1 + 11)["ignored"] == [["short", "older window"]]
    pub(1, at=R1 + 20, resets=R2)
    assert got(R1 + 20) == ("fresh", 1) and view(R1 + 20)["resets_at"] == iso(R2)
    assert view(T0, window="long")["status"] == "none" and view(T0, window="long")["last"] is None
elif check == "any-order":
    a, b = ("a", "b")
    sets = [[(50, T0, R1, a), (60, T0 + 9, R1, a), (61, T0, R1 + 30, b), (2, R1 + 9, R2, a), (61, R1 + 10, R1, b)],
            [(50, T0, R1, a), (70, T0 + 9, None, b), (1, R1 + 9, None, b), (3, R1 + 99, R2, a), (50, R1 + 50, R1, a)],
            [(50, T0, R1, a), (95, T0 + 9, None, b), (3, R1 + 9, R2, a)],
            [(50, R1 + 50, R1, a), (9, R1 + 40, R2, a)],   # a source's newer answer can be of the old window
            [(50, T0, R1, a), (50, T0, R1, a), (55, T0, R1, a), (0, R2 + 5, None, a), (9, R1 + 99, R2, b)]]
    for n, rows in enumerate(sets):
        seen = set()
        for k, order in enumerate(itertools.permutations(rows)):
            home = H / f"{n}-{k}"
            for used, at, resets, source in order:
                pub(used, at, resets, source, now=R2 + 10, home=home)   # after them all
            w = m.read_state("simulated", "default", home)[0]["windows"]["short"]
            seen.add(json.dumps([w["resets_at"], w["readings"]], sort_keys=True))
        assert len(seen) == 1, (n, seen)
elif check == "clock":
    refused("future-reading", pub, 5, at=T0 + 61, now=T0)
    assert not H.exists()
    pub(5, at=T0 + 60, now=T0)                       # the skew: taken, as of now
    assert view(T0)["measured_at"] == iso(T0)
    year = 365 * 86400
    pub(99, at=T0 + year, resets=R1 + year, session="s1")   # the machine's clock was a year ahead
    assert got(T0 + 5) == ("stale", None)
    pub(8, at=T0 + 4, account="b", session="s1")
    pub(7, at=T0 + 5, session="s2")
    assert m.session_account("simulated", "s1", H) == m.account_id("b")
    assert got(T0 + 5) == ("fresh", 7), view(T0 + 5)
    home = H / "named"                               # nor does what it said of the reset time count
    pub(5, source="b", home=home); pub(9, at=T0 + 3000, home=home)
    assert pub(1, at=T0 + 5, resets=R2, home=home)["kept"] == ["short"]
elif check == "accounts":
    raw = "Person@example.com"
    ids = [pub(n, account=x)["account"] for n, x in ((80, raw), (10, "other"), (20, None), (21, "  "))]
    assert ids[2:] == ["default"] * 2 and len(set(ids)) == 3 and re.fullmatch("[0-9a-f]{12}", ids[0]), ids
    assert m.account_id(f" {raw}\n") == ids[0] and m.accounts("simulated", H) == sorted(set(ids))
    assert [got(T0, account=i)[1] for i in ids[:3]] == [80, 10, 21]
    for f in H.rglob("*"):
        assert raw.lower() not in f.name.lower()
        assert f.is_dir() or raw.lower() not in f.read_text("utf-8").lower(), f
    for f, a in ((m.account_dir, ("simulated", raw, H)), (m.read_state, ("simulated", raw, H))):
        try:
            f(*a)
        except ValueError as e:
            assert raw not in str(e)
        else:
            raise AssertionError("a raw account taken for an id")
    assert raw not in refused("bad-account", m.account_id, [raw])
    assert m.only_account("simulated", H) is None and m.only_account("claude", H) is None
    one = work / "accounts-one"
    pub(1, home=one, account=raw)
    assert m.only_account("simulated", one) == ids[0]
    assert m.session_account("simulated", "never", one) == ids[0]
    pub(1, account=raw, session="s1", now=T0)
    pub(1, at=T0 + 5, account="other", session="s1")    # the session signed in as another
    pub(1, account=raw, session="s1", now=T0 + 9)       # its older reading, sent again
    assert m.session_account("simulated", "s1", H) == ids[1] and m.session_account("simulated", "s2", H) is None
    pub(1, account="other", session="s2", at=T0 + 31 * 86400)
    assert list(m.read_state("simulated", ids[1], H)[0]["sessions"]) == ["s2"]
elif check == "broken-state":
    pub(50, session="s1")
    folder = m.account_dir("simulated", "default", H)
    good = json.loads((folder / "state.json").read_text("utf-8"))

    def edited(f):
        d = json.loads(json.dumps(good)); f(d); return json.dumps(d)
    broken = ["", "{", "[]", "{}", edited(lambda d: d.update(schema=True)), edited(lambda d: d.update(account="x")),
              edited(lambda d: d.pop("windows")), edited(lambda d: d.update(sessions={"s": 1})),
              edited(lambda d: d["windows"]["short"].pop("after")), edited(lambda d: d.update(state="RUNNING")),
              edited(lambda d: d["windows"]["short"].update(named={"a": {}})),
              edited(lambda d: d.pop("suspension")), edited(lambda d: d.pop("resumed")), edited(lambda d: d.update(resume={})),
              edited(lambda d: d.update(suspension={"id": "x", "since": iso(T0), "ready": None, "windows": {}, "sessions": {}})),
              edited(lambda d: d["windows"]["short"].update(readings={})),
              edited(lambda d: d["windows"]["short"]["readings"]["a"].update(used_percent="5")),
              edited(lambda d: d["windows"]["short"]["readings"]["a"].update(measured_at=None))]
    for n, text in enumerate(broken, 1):
        (folder / "state.json").write_text(text, "utf-8")
        state, why = m.read_state("simulated", "default", H)
        assert state is None and why.startswith("broken: "), (text, why)
        assert (folder / "state.json").read_text("utf-8") == text   # a reader changes nothing
        pub(51)
        assert got(T0) == ("fresh", 51)
        aside = sorted(folder.glob("state.json.broken-*"))
        assert len(aside) == n and text in [f.read_text("utf-8") for f in aside], aside
    # A call that is refused leaves the broken file and makes no copy of it.
    (folder / "state.json").write_text("{", "utf-8"); reg("s1")
    for _ in range(3):
        refused("no-suspension", m.session_stopped, "simulated", "s1", T0, home=H)
    assert sorted(folder.glob("state.json.broken-*")) == aside and (folder / "state.json").read_text("utf-8") == "{"
    log = [e for e in m.read_history("simulated", "default", H) if e["event"] != "state.changed"]
    assert [e["event"] for e in log] == ["state.set-aside"] * len(broken)
    assert {e["file"] for e in log} == {f.name for f in aside}
    newer = edited(lambda d: d.update(schema=2))
    (folder / "state.json").write_text(newer, "utf-8")
    refused("newer-schema", pub, 52); refused("newer-schema", m.read_state, "simulated", "default", H)
    assert (folder / "state.json").read_text("utf-8") == newer
    kept = edited(lambda d: (d.update(later=1), d["windows"]["short"].update(later=2)))
    (folder / "state.json").write_text(kept, "utf-8")
    pub(60, at=T0 + 5)
    state = m.read_state("simulated", "default", H)[0]
    assert state["later"] == 1 and state["windows"]["short"]["later"] == 2, state
elif check == "history":
    for n in range(30):
        pub(n, at=T0 + n)
    folder = m.account_dir("simulated", "default", H)
    assert events() == ["state.changed"]             # no line for a reading
    (folder / "history.jsonl").write_bytes(b'{"event": "old"}\n\xff\n{"event": "to')   # a torn end
    assert [e["event"] for e in m.read_history("simulated", "default", H)] == ["old"]
    m.HISTORY_LINES = 5
    m.set_config({"usage_guard.weekly_limit": 50}, T0, H)
    assert [e["event"] for e in m.read_history("simulated", "default", H)] == ["old", "config.changed"]
    for n in range(51, 60):
        m.set_config({"usage_guard.weekly_limit": n}, T0, H)
    got_ = m.read_history("simulated", "default", H)
    assert [e["changed"]["usage_guard.weekly_limit"][1] for e in got_] == [55, 56, 57, 58, 59], got_
elif check == "publish-race":   # 6 writers, one reader, two accounts; each writer's order is shuffled
    n, count = 6, 25
    procs = [subprocess.Popen(me + ["publisher", str(work), str(H), str(i), str(n), str(count)]) for i in range(n)]
    reader = subprocess.Popen(me + ["reader", str(work), str(H)])
    assert [p.wait() for p in procs] == [0] * n
    (work / "stop").write_text("x")
    assert reader.wait() == 0
    ids = m.accounts("simulated", H)
    assert ids == sorted(m.account_id(x) for x in ("one", "two")), ids
    for raw, rest in (("one", 0), ("two", 1)):
        state = m.read_state("simulated", m.account_id(raw), H)[0]
        mine = [i for i in range(n) if i % 2 == rest]
        readings = state["windows"]["short"]["readings"]
        assert set(readings) == {f"s{i}" for i in mine} | {"shared"}, readings
        for i in mine:   # the last of each writer's own source, and of the source they share
            assert readings[f"s{i}"]["measured_at"] == iso(T0 + (count - 1) * n + i), (i, readings)
            assert readings[f"s{i}"]["used_percent"] == i
        assert readings["shared"]["measured_at"] == iso(T0 + (count - 1) * n + max(mine)), readings
        assert set(state["sessions"]) == {f"w{i}" for i in mine}
elif check == "publisher":
    import random
    home, i, n, count = pathlib.Path(args[0]), int(args[1]), int(args[2]), int(args[3])
    ks = list(range(count)); random.Random(i).shuffle(ks)
    for k in ks:
        for source in (f"s{i}", "shared"):
            pub(i, at=T0 + k * n + i, source=source, now=T0 + 3000, home=home, session=f"w{i}",
                account=("one", "two")[i % 2])
elif check == "reader":
    reads = 0
    while not (work / "stop").exists():
        for account in m.accounts("simulated", pathlib.Path(args[0])):
            state, why = m.read_state("simulated", account, pathlib.Path(args[0]))
            assert state or why == "missing", why
            g = m.read_gate("simulated", T0 + 3000, account=account, home=pathlib.Path(args[0]))
            assert g["state"] == "DISABLED", g
            reads += 1
    assert reads > 0
elif check == "moved":   # a later reading of the same source that names an earlier reset time
    day = 86400
    def again(home=H, **kw):
        return pub(97, at=T0, resets=T0 + 5 * day, home=home, **kw)
    setup(); reg("s1")
    again()
    assert gate_of()["state"] == "PAUSED_USAGE"
    assert pub(3, at=T0 + 60, resets=T0 + 2 * day, source="b")["ignored"] == [["short", "older window"]]
    assert pub(3, at=T0 + 60, resets=T0 + 60)["ignored"] == [["short", "older window"]]      # it has passed
    assert pub(3, at=T0, resets=T0 + 2 * day, now=T0 + 60)["ignored"] == [["short", "older window"]]   # not later
    assert got(T0 + 60) == ("fresh", 97)
    assert pub(3, at=T0 + 60, resets=T0 + 2 * day)["kept"] == ["short"]
    assert got(T0 + 60) == ("fresh", 3) and view(T0 + 60)["resets_at"] == iso(T0 + 2 * day)
    # What was read before the move does not bring the old window back, whoever read it.
    assert again(now=T0 + 61)["ignored"] == [["short", "older window"]]
    assert pub(96, at=T0 + 59, resets=T0 + 5 * day, source="b", now=T0 + 61)["ignored"] == [["short", "older window"]]
    assert pub(96, at=T0 + 60, resets=None, source="c")["kept"] == ["short"]
    # The suspension in force is not ended by it, nor by the new window's own reset before the noted one.
    both(3, 1, at=T0 + 62, sr=T0 + 2 * day)
    assert gate_of()["state"] == "PAUSED_USAGE"
    assert both(1, 1, at=T0 + 2 * day + 900, sr=T0 + 4 * day)["block"] is True
    assert both(1, 1, at=T0 + 5 * day + 300, sr=T0 + 9 * day, lr=T0 + 12 * day)["state"] == "NORMAL"
    # A source that does not see the move takes the window back, and the one that does moves it again:
    # no reading of either is lost, so a limit reached is seen.
    home = H / "apart"
    setup(home); again(home=home); pub(3, at=T0 + 60, resets=T0 + 2 * day, home=home)
    assert pub(4, at=T0 + 61, resets=T0 + 5 * day, source="b", home=home)["kept"] == ["short"]
    g = pub(95, at=T0 + 120, resets=T0 + 2 * day, home=home)
    assert g["kept"] == ["short"] and g["gate"]["windows"][0]["used_percent"] == 95, g
    home = H / "before"                                                  # also when it names no reset time
    setup(home); again(home=home); pub(3, at=T0 + 60, resets=T0 + 2 * day, home=home)
    assert pub(96, at=T0 + 30, resets=None, source="c", now=T0 + 61, home=home)["ignored"] == [["short", "older window"]]
    home = H / "early"                                                   # a clock some seconds slow at the reset
    setup(home); pub(5, at=T0, resets=R1, home=home); pub(3, at=R1 - 5, resets=R2, home=home)
    assert pub(95, at=R1 - 100, resets=None, source="c", now=R1, home=home)["ignored"] == [["short", "older window"]]
    # Moved later, while the earlier time is still ahead: readings without a reset time go on to count.
    home = H / "later"
    setup(home); pub(5, at=T0, resets=T0 + 2 * day, home=home); pub(6, at=T0 + 60, resets=T0 + 5 * day, home=home)
    g = pub(95, at=T0 + 120, resets=None, source="c", home=home)
    assert g["kept"] == ["short"] and g["gate"]["windows"][0]["used_percent"] == 95, g
    # A delayed reading of the window before is no move, also of a source whose last gave no reset time.
    home = H / "delayed"
    setup(home); pub(50, at=T0, resets=R1, source="b", home=home); pub(51, at=R1 - 9, resets=None, source="b", home=home)
    pub(89, at=R1 + 9, resets=R2, home=home)
    assert pub(60, at=R1 - 5, resets=R1, source="b", now=R1 + 10, home=home)["ignored"] == [["short", "older window"]]
    assert got(R1 + 10, home=home) == ("fresh", 89)
    # Whatever comes first: the older reading of one source never replaces its newer one.
    home = H / "reversed"
    pub(3, at=T0 + 60, resets=T0 + 2 * day, home=home); again(home=home, now=T0 + 61)
    assert got(T0 + 61, home=home) == ("fresh", 3)
    pub(90, at=T0 + 70, resets=T0 + 5 * day, home=home)                  # and back, when read later
    assert got(T0 + 70, home=home) == ("fresh", 90)
elif check == "thresholds":   # 90/95 and 80/100, each window alone, equality and overshoot
    for n, (short, long) in enumerate(((90, 95), (80, 100))):
        for window, limit in (("short", short), ("long", long)):
            for used, want in ((0, "NORMAL"), (limit - 5.1, "NORMAL"), (limit - 5, "WARNING"), (limit - 2.1, "WARNING"),
                               (limit - 2, "DRAINING"), (limit - 0.1, "DRAINING"), (limit, "WAITING_RESET"),
                               (limit + 0.1, "WAITING_RESET"), (130, "WAITING_RESET")):
                home = H / f"{n}-{window}-{used}"
                setup(home, short=short, long=long)
                g = both(*((used, 0) if window == "short" else (0, used)), home=home)
                assert flags(g) == (want, want == "WAITING_RESET", want in ("NORMAL", "WARNING")), (short, long, window, used, g)
                assert g == gate_of(home) and g == m.read_gate("simulated", T0, home=home)
                assert [w["id"] for w in g["windows"]] == ([window] if used >= limit else [])
    for limit, used, want in ((1, 0.9, "NORMAL"), (1, 1, "WAITING_RESET"), (3, 1, "DRAINING"), (3, 0.9, "NORMAL"),
                              (6, 1, "WARNING"), (9.3, 4.3, "WARNING"), (90.0000001, 90, "WAITING_RESET")):   # no threshold below 1
        home = H / f"low-{limit}-{used}"
        setup(home, short=limit, long=None)
        assert both(used, None, home=home)["state"] == want, (limit, used)
    home = H / "margins"
    setup(home, warning_margin=0, stop_new_agents_margin=0)
    assert both(89.9, 0, home=home)["state"] == "NORMAL"
elif check == "strongest":   # PAUSED > DRAINING > WARNING > UNKNOWN > NORMAL
    old = T0 - 9999
    for n, (short, long, want) in enumerate(((1, 91, "WARNING"), (86, 94, "DRAINING"), (88, 91, "DRAINING"),
                                             (95, 1, "WAITING_RESET"), (None, 1, "UNKNOWN"), (None, 91, "WARNING"),
                                             (None, 94, "DRAINING"), (None, 96, "WAITING_RESET"))):
        home = H / str(n)
        setup(home)
        g = both(short, long, home=home)
        assert g["state"] == want, (short, long, g)
        if want == "UNKNOWN":
            assert g["reason"] == "Short window: no reading yet" and flags(g)[1:] == (False, True), g
    home = H / "old"                                                 # a stale reading of 99% is no 99%
    setup(home)
    assert both(99, 1, at=old, now=T0, home=home)["state"] == "UNKNOWN"
    assert both(None, 1, home=home)["reason"] == "Short window: the last reading is too old"
    home = H / "past"
    setup(home)
    assert both(50, 1, sr=T0 + 5, at=T0, now=T0 + 5, home=home)["reason"].startswith("Short window: its reset time has passed")
    home = H / "free"                                                # a window without a limit counts for nothing
    setup(home, long=None)
    g = m.publish("simulated", "a", iso(T0), {"windows": [{"id": "short", "used_percent": 1}, {"id": "long", "used_percent": 100},
                                                          {"id": "x:new", "used_percent": 100}]}, T0, home=home)["gate"]
    assert flags(g) == RUNS, g
elif check == "disabled":
    g = both(99, 99)                                                 # no settings: read, never enforced
    assert flags(g) == ("DISABLED", False, True) and g["fresh_until"] is None, g
    assert got(T0) == ("fresh", 99)
    config_to(enabled=True, short=90)                                # an account that exists is judged at once
    assert flags(gate_of()) == WAITING
    config_to(enabled=False)
    assert flags(gate_of()) == ("DISABLED", False, True) and state_of()["suspension"] is None
elif check == "gate-age":   # UNKNOWN from the first second after which the state no longer holds
    stale = m.SIMULATED["stale_seconds"]
    def until(g):
        return m.parse_time(g["fresh_until"]) - T0
    def seen(g, t, home):
        return flags(m.read_gate("simulated", T0 + t, home=home))
    a, b, c = H / "a", H / "b", H / "c"
    setup(a); both(1, None, home=a); g = both(None, 1, at=T0 + 50, home=a)
    assert g["state"] == "NORMAL" and until(g) == stale              # the first window to age
    assert seen(g, stale, a) == RUNS and seen(g, stale + 1, a) == ("UNKNOWN", False, True)
    setup(b); both(88, 1, home=b); both(89, None, at=T0 + 50, source="b", home=b); g = both(86, None, at=T0 + 90, home=b)
    assert g["state"] == "DRAINING" and until(g) == stale + 50       # the last reading that says DRAINING
    assert seen(g, stale + 50, b) == ("DRAINING", False, False) and seen(g, stale + 51, b) == ("UNKNOWN", False, True)
    assert m.read_gate("simulated", T0 + stale + 51, home=b)["reason"] == "the last reading is too old (it was DRAINING)"
    setup(c); g = both(1, 1, sr=T0 + 20, home=c)
    assert until(g) == 19 and seen(g, 19, c) == RUNS and seen(g, 20, c)[0] == "UNKNOWN"   # the reset itself
    both(1, 1, at=T0 + 9999999, sr=T0 + 99999999, lr=T0 + 99999999, home=c)               # a clock that was ahead
    assert seen(None, 30, c)[0] == "UNKNOWN"
    assert "clock that was ahead (it was NORMAL)" in m.read_gate("simulated", T0 + 30, home=c)["reason"]
    d = H / "d"                                                      # but a suspension holds then too
    setup(d); both(91, 1, at=T0 + 9999999, sr=T0 + 99999999, lr=T0 + 99999999, home=d)
    assert seen(None, 30, d) == WAITING
    both(91, 1, home=a); g = gate_of(a)
    assert g["fresh_until"] is None and seen(g, 10 ** 7, a) == WAITING   # a suspension does not age
elif check == "suspension":   # what ends it, and all that does not
    setup(); reg("s1")
    g = both(91, 10)
    assert flags(g) == PAUSED and g["suspension"] == {"id": "20260301T100000Z", "since": iso(T0), "ready": False,
                                                      "sessions": {"s1": "stopping"}}, g
    assert g["reason"] == f"Short window: 91% used, limit 90%, resets {iso(R1)}", g
    assert flags(m.session_stopped("simulated", "s1", T0 + 5, home=H)) == WAITING
    assert flags(both(91, 10, now=T0 + 6)) == WAITING                # the same reading twice: nothing new
    assert events() == ["suspension.started", "window.exhausted", "state.changed", "state.changed"], events()
    assert flags(both(50, 10, at=T0 + 60)) == WAITING                # a lower reading of the same window
    assert flags(both(99, 10, at=T0 + 70)) == WAITING and gate_of()["windows"][0]["used_percent"] == 99
    assert flags(both(50, 10, at=T0 + 80)) == WAITING
    m.set_config({}, R1 + 9000, H)                                   # time alone, every reading stale
    assert flags(gate_of()) == WAITING and flags(m.read_gate("simulated", R1 + 9000, home=H)) == WAITING
    assert flags(both(50, 10, at=R1 + 301, sr=R1)) == WAITING        # a reading after it, still of the old window
    assert flags(both(1, 10, at=R1 + 299, sr=R2)) == WAITING         # the new window, before the delay is over
    assert flags(both(1, None, at=R1 + 300, sr=R2)) == RUNS          # confirmed; long was read a second before
    assert events()[-3:] == ["reset.confirmed", "suspension.ended", "state.changed"], events()
    r = state_of()["resume"]
    assert (r["by"], list(r["sessions"])) == ("reset", ["s1"]), r
    assert flags(both(91, 10, at=T0, now=R1 + 301)) == RUNS          # the old reading once more
    real, n = pathlib.Path.read_bytes, [0]                            # a history being replaced: read again
    def read(p):
        n[0] += 1
        if n[0] < 3:
            raise PermissionError
        return real(p)
    pathlib.Path.read_bytes = read
    assert events()[0] == "suspension.started"
    pathlib.Path.read_bytes = real
    # A provider that gives no reset time with the new reading: the old time has passed.
    home = H / "null"
    setup(home); both(91, 10, home=home)
    assert flags(both(1, 10, at=R1 + 200, sr=None, home=home)) == WAITING
    assert flags(both(1, 10, at=R1 + 300, sr=None, home=home)) == RUNS
    # With no delay: the same window, its reset time a minute later, is not a new one.
    home = H / "tolerance"
    setup(home, resume_delay_minutes=0); both(91, 10, home=home)
    assert flags(both(50, 10, at=R1, sr=R1 + 60, home=home)) == WAITING
    assert flags(both(1, 10, at=R1 + 61, sr=R2, home=home)) == RUNS
    # One that never gave a reset time cannot confirm one; a later reading that names it can.
    home = H / "never"
    setup(home); both(91, 10, sr=None, home=home)
    assert "resets at an unknown time" in gate_of(home)["reason"]
    assert flags(both(1, 10, at=T0 + 90000, sr=None, lr=T0 + 99999, home=home)) == WAITING
    assert flags(both(1, 10, at=T0 + 90060, sr=T0 + 90100, lr=T0 + 99999, home=home)) == WAITING
    assert flags(both(1, 10, at=T0 + 90400, sr=T0 + 95000, lr=T0 + 99999, home=home)) == RUNS
elif check == "two-windows":   # one window resets while the other stays exhausted
    setup()
    both(91, 10)
    g = both(92, 96, at=T0 + 60, lr=T0 + 90000)                      # the second is added to the same one
    assert [w["id"] for w in g["windows"]] == ["short", "long"] and g["suspension"]["id"] == "20260301T100000Z", g
    g = both(1, 96, at=R1 + 400, sr=R2, lr=T0 + 90000)
    assert flags(g) == WAITING and "Short window: 92% used, limit 90%, reset confirmed" in g["reason"], g
    long2 = T0 + 90000
    assert flags(both(None, 1, at=long2 + 300, lr=long2 + 99999)) == WAITING   # short has no fresh reading now
    assert flags(both(2, 1, at=long2 + 301, sr=long2 + 9000, lr=long2 + 99999)) == RUNS
    # The new window of the first is exhausted again before the second resets.
    home = H / "again"
    setup(home); both(91, 96, lr=R2 + 100, home=home); both(1, 96, at=R1 + 400, sr=R2, lr=R2 + 100, home=home)
    both(95, 96, at=R1 + 500, sr=R2, lr=R2 + 100, home=home)
    assert flags(both(95, 1, at=R2 - 1, sr=R2, lr=R2 + 99999, home=home)) == WAITING
    g = both(1, 1, at=R2 + 300, sr=R2 + 18000, lr=R2 + 99999, home=home)
    assert flags(g) == WAITING                                       # short yes, long's delay runs 100 s more
    assert flags(both(1, 1, at=R2 + 400, sr=R2 + 18000, lr=R2 + 99999, home=home)) == RUNS
elif check == "limits-change":   # settings changed while it runs: judged at once, in every account
    setup(); reg("s1")
    both(91, 10); both(50, 10, account="two"); both(50, 10, account="three")
    two = m.account_id("two")
    config_to(long=90)                                               # another limit, lowered: no way out
    assert gate_of()["state"] == "WAITING_RESET"
    config_to(T0 + 1, short=45)
    assert gate_of(account=two)["state"] == "WAITING_RESET" == gate_of(account=m.account_id("three"))["state"]
    config_to(T0 + 2, short=91)                                      # raised, and the reading is at it
    assert gate_of()["state"] == "WAITING_RESET" and gate_of(account=two)["state"] == "NORMAL"
    config_to(T0 + 3, short=97)                                      # raised above it: no delay
    assert gate_of()["state"] == "NORMAL" and state_of()["resume"]["by"] == "limits"
    both(97, 10, at=T0 + 4)
    config_to(T0 + 5000, short=99)                                   # raised, no fresh reading: the next one decides
    assert gate_of()["state"] == "WAITING_RESET"
    assert both(97.5, 10, at=T0 + 5001, sr=T0 + 9000)["state"] == "DRAINING"
    both(99, 10, at=T0 + 5002, sr=T0 + 9000)
    config_to(T0 + 5003, short=None)                                 # no limit any more
    assert gate_of()["state"] == "NORMAL"
    # It ends this way with auto_resume off too; a limit put back where it was is no raise.
    home = H / "off"
    setup(home, auto_resume=False); both(91, 10, home=home)
    config_to(T0 + 699, home, short=85)                              # lowered: no raise either
    assert both(50, 10, at=T0 + 700, home=home)["state"] == "WAITING_RESET"
    config_to(T0 + 701, home, short=90)
    assert gate_of(home)["state"] == "WAITING_RESET"
    home = H / "off2"
    setup(home, auto_resume=False); both(91, 10, home=home)
    config_to(T0 + 700, home, short=95); config_to(T0 + 701, home, short=90)
    assert both(50, 10, at=T0 + 702, home=home)["state"] == "WAITING_RESET"
    config_to(T0 + 703, home, short=91)
    assert gate_of(home)["state"] == "NORMAL"
elif check == "missed":   # an account set_config could not reach is reported and then not forgotten
    setup(); both(50, 10)
    folder = m.account_dir("simulated", "default", H)
    real = m.lipok_state.file_lock
    def held(path, timeout=30):
        if pathlib.Path(path).name == "state.json":
            raise m.Refused("locked", "by another writer")
        return real(path, timeout)
    def miss(now, **kw):
        m.lipok_state.file_lock = held
        try:
            return m.set_config({"usage_guard.providers.simulated.limits.short": kw["short"]}, now, H)[2]
        finally:
            m.lipok_state.file_lock = real
    assert miss(T0, short=40) == [("simulated", "default", "locked: by another writer")]
    assert gate_of()["state"] == "NORMAL" and m.load_config(H)["limits"]["simulated"]["short"] == 40
    assert both(50, 10)["state"] == "WAITING_RESET"                  # its next publish, even with nothing new
    assert miss(T0, short=60) and gate_of()["state"] == "WAITING_RESET"
    config_to(short=60)                                              # or the same call again
    assert gate_of()["state"] == "NORMAL"
elif check == "manual":
    setup(); reg("s1"); both(91, 10); m.session_stopped("simulated", "s1", T0, home=H)
    why = refused("over-limit", m.resume, "simulated", "default", T0 + 1, H)
    assert f"Short window: 91% used, limit 90%; read less than a minute ago; resets {iso(R1)}, in 59 min. Raise the limit, or disable the guard; after a switch of accounts wait until {iso(T0 + 601)}, when" in why, why
    # The clock has fractions; the last second in which the reading counts is whole.
    refused("over-limit", m.resume, "simulated", "default", T0 + 600.9, H)
    before = state_of()
    for text in ("{", guard(enabled=True, providers={"simulated": {"limits": {"shrot": 5}}})):
        put(text)
        config_error(m.resume, "simulated", "default", T0 + 1, H)
        assert state_of() == before
    home = H / "off"                                                 # turned off in the file by hand
    setup(home); both(91, 10, home=home); setup(home, enabled=False)
    assert m.resume("simulated", "default", T0 + 1, home)["state"] == "DISABLED"
    setup()
    g = m.resume("simulated", "default", T0 + 5000, H)               # nothing fresh, nothing confirmed
    assert g["state"] == "UNKNOWN" and g["resume"] == {"suspension": "20260301T100000Z", "by": "manual", "ended_at": iso(T0 + 5000),
                                                   "pending": ["s1"]}, g
    refused("no-suspension", m.resume, "simulated", "default", T0 + 5001, H)
    for f, rest in ((m.resume, (T0,)), (m.resume_claim, ("w", T0, nobody)), (m.resume_take, ("w", "s1", T0, nobody))):
        refused("no-account", f, "claude", "default", *rest, H)
    assert not (H / "usage/claude").exists()
    assert both(92, 10, at=T0 + 5002, sr=T0 + 9000)["suspension"]["sessions"] == {"s1": "stopped"}
elif check == "auto-resume-off":
    setup(auto_resume=False); reg("s1")
    both(91, 10); m.session_stopped("simulated", "s1", T0, home=H)
    g = both(1, 10, at=R1 + 300, sr=R2)
    assert flags(g) == WAITING and g["suspension"]["ready"] is True and g["reason"].endswith("ready to resume by hand"), g
    both(1, None, at=R1 + 2000, sr=R2); both(1, 10, at=R1 + 2001, sr=R2)
    assert events().count("suspension.ready") == 1 and gate_of()["suspension"]["ready"] is True
    g = both(95, 10, at=R1 + 2002, sr=R2)                            # the new window is spent too
    assert g["suspension"]["ready"] is False and "ready" not in g["reason"], g
    both(1, 10, at=R2 + 300, sr=R2 + 18000)
    assert m.resume("simulated", "default", R2 + 301, H)["state"] == "NORMAL"
    setup(auto_resume=False); both(91, 10, at=R2 + 400, sr=R2 + 18000)
    both(1, 10, at=R2 + 18300, sr=R2 + 36000)
    config_to(R2 + 18301, auto_resume=True)                          # allowed again: at once
    assert gate_of()["state"] == "NORMAL" and state_of()["resume"]["by"] == "reset"
elif check == "broken-settings":   # they neither turn the guard off nor lift a suspension
    setup(); both(88, 10)
    put("{")
    g = both(88, 10, at=T0 + 1)
    assert flags(g) == ("UNKNOWN", False, True) and g["reason"].startswith("the settings cannot be used: "), g
    assert "\n" not in g["reason"]
    setup(); both(91, 10, at=T0 + 2); put("[]")
    g = both(1, 10, at=R1 + 400, sr=R2)
    assert flags(g) == WAITING and "the settings cannot be used" in g["reason"], g
    setup(short=None); put(guard(enabled=True, providers={"simulated": {"limits": {"shrot": 5}}}))
    assert flags(both(1, 10, at=R1 + 401, sr=R2)) == WAITING         # a limit on no window: the same
    put(guard(enabled=False, providers={"simulated": {"limits": {"shrot": 5}}}))
    assert both(1, 10, at=R1 + 402, sr=R2)["state"] == "DISABLED"
    put(guard(enabled=True, providers={"\ud800": {"limits": {"x": 0}}}))   # a name that is no text
    assert both(1, 10, at=R1 + 403, sr=R2)["state"] == "UNKNOWN"
    put("{"); assert m.read_gate("simulated", T0, home=H / "x")["state"] == "DISABLED"
    put("{", H / "y"); g = m.read_gate("simulated", T0, home=H / "y")
    assert g["state"] == "UNKNOWN" and "the settings cannot be used" in g["reason"], g
elif check == "sessions":   # many projects on one account, many accounts, many providers
    setup()
    reg("a1"); reg("a2", project="owner/other", lane=None); reg("b1"); reg("gone", ended=iso(T0))
    reg("other", provider="claude"); reg("plain", provider=None); reg("lost")
    two = m.account_id("two")
    both(10, 10, session="a1"); both(10, 10, session="a2"); both(10, 10, session="other"); both(10, 10, account="two", session="b1")
    g = both(91, 10, at=T0 + 1)
    assert g["suspension"]["sessions"] == {"a1": "stopping", "a2": "stopping"}, g     # "lost": which account?
    assert state_of()["suspension"]["sessions"]["a2"] == {"project": "owner/other", "task": "t1", "lane": None,
                                                          "status": "stopping", "at": iso(T0 + 1)}
    assert flags(gate_of(account=two)) == RUNS and m.session_gate("b1", T0 + 1, H)["state"] == "NORMAL"
    assert m.session_gate("a2", T0 + 1, H)["state"] == "PAUSED_USAGE"
    assert m.session_gate("plain", T0 + 1, H)["provider"] == "claude" == m.session_gate("nul", T0, H)["provider"]
    m.session_stopped("simulated", "a1", T0 + 2, home=H)
    reg("a2", ended=iso(T0 + 3)); reg("a3"); both(None, 10, at=T0 + 4, session="a3")  # one ends, one starts
    assert gate_of()["suspension"]["sessions"] == {"a1": "stopped", "a3": "stopping"}
    for sid in ("a2", "nobody", "../x", None):
        refused("not-registered", m.session_stopped, "simulated", sid, T0 + 5, home=H)
    refused("no-account", m.session_stopped, "simulated", "lost", T0 + 5, home=H)
    refused("no-suspension", m.session_stopped, "simulated", "b1", T0 + 5, home=H)
    refused("no-account", m.session_stopped, "simulated", "a1", T0 + 5, account="0" * 12, home=H)
    both(10, 10, at=T0 + 5, account="two", session="a1")                                # it moved: still stopped
    assert both(None, 10, at=T0 + 5)["suspension"]["sessions"] == {"a1": "stopped", "a3": "stopping"}
    reg("a1", ended=iso(T0 + 6))
    assert both(None, 10, at=T0 + 6)["suspension"]["sessions"] == {"a3": "stopping"}
    m.session_stopped("simulated", "a3", T0 + 7, home=H)
    reg("a4"); both(None, 10, at=T0 + 7, session="a4")
    for sid in ("a3", "a4"):                                                            # unreadable for now: kept
        m.lipok_state.session_path(sid, H).write_text("{", "utf-8")
    (m.account_dir("simulated", two, H) / "state.json").write_text('{"schema": 2}', "utf-8")   # and so another account
    assert both(None, 10, at=T0 + 8)["suspension"]["sessions"] == {"a3": "stopped", "a4": "stopping"}
    home = H / "text"                                                                   # a record that is no text
    setup(home); reg("s1", home, lane="\ud800"); reg("s2", home, lane=" ")
    assert both(91, 10, home=home)["block"] is True and state_of(home)["suspension"]["sessions"]["s1"]["lane"] == "\\ud800"
    assert state_of(home)["suspension"]["sessions"]["s2"]["lane"] == " "
elif check == "resume":   # one claim, one RESUME a session, none for what the user paused
    setup()
    for s in ("a", "b", "hand", "ends", "busy"):
        reg(s, lane=s)
    both(91, 10)
    for s in ("a", "b", "hand", "ends"):
        m.session_stopped("simulated", s, T0 + 1, home=H)
    X = ("simulated", "default")
    assert m.resume_claim(*X, "w1", T0 + 2, nobody, H) is None and m.resume_take(*X, "w1", "a", T0 + 2, nobody, H) is False
    t = R1 + 300
    g = both(1, 10, at=t, sr=R2)
    assert sorted(g["resume"]["pending"]) == ["a", "b", "ends", "hand"], g   # not "busy": it never stopped
    reg("ends", ended=iso(t))
    refused("not-claimed", m.resume_take, *X, "w1", "a", t, nobody, H)
    c = m.resume_claim(*X, "w1", t, lambda r: r["lane"] == "hand", H)
    assert [s["id"] for s in c["sessions"]] == ["a", "b"] and c["by"] == "reset", c
    assert c["sessions"][0] == {"id": "a", "project": "owner/repo", "task": "t1", "lane": "a"}, c
    assert {k: e["outcome"] for k, e in state_of()["resume"]["sessions"].items()} == {
        "a": None, "b": None, "hand": "paused", "ends": "ended"}
    assert m.resume_claim(*X, "w1", t, nobody, H)["sessions"] == c["sessions"]        # its own again
    refused("claimed", m.resume_claim, *X, "w2", t + 119, nobody, H)
    refused("not-claimed", m.resume_take, *X, "w2", "a", t + 1, nobody, H)
    assert m.resume_take(*X, "w1", "a", t + 100, nobody, H) is True and m.resume_take(*X, "w1", "a", t + 100, nobody, H) is False
    refused("claimed", m.resume_claim, *X, "w2", t + 219, nobody, H)  # each message renews the claim
    c = m.resume_claim(*X, "w2", t + 220, nobody, H)                  # w1 died: another goes on from there
    assert [s["id"] for s in c["sessions"]] == ["b"], c
    refused("not-claimed", m.resume_take, *X, "w1", "b", t + 221, nobody, H)
    assert m.resume_take(*X, "w2", "b", t + 221, nobody, H) is True
    assert m.resume_claim(*X, "w3", t + 222, nobody, H) is None and gate_of()["resume"] is None
    assert events().count("resume.sent") == 2 and events().count("resume.skipped") == 2
    # A session whose report comes after the end is resumed too, once.
    g = m.session_stopped("simulated", "busy", t + 230, home=H)
    assert g["resume"]["pending"] == ["busy"] and g["state"] != "PAUSED_USAGE", g
    m.session_stopped("simulated", "a", t + 230, home=H)              # sent already
    assert [s["id"] for s in m.resume_claim(*X, "w1", t + 231, nobody, H)["sessions"]] == ["busy"]
    # A new suspension before it was sent: the session is still stopped, and the claim is void.
    g = both(95, 10, at=t + 240, sr=R2)
    assert g["suspension"]["sessions"]["busy"] == "stopped" and g["suspension"]["sessions"]["a"] == "stopping", g
    assert m.resume_take(*X, "w1", "busy", t + 241, nobody, H) is False
    config_to(t + 242, enabled=False)                                 # disable leaves them to resume too
    assert gate_of()["resume"]["pending"] == ["busy"] and gate_of()["state"] == "DISABLED"
    config_to(t + 242, enabled=True)
    config_to(t + 242, enabled=False); config_to(t + 242, enabled=True)
    config_to(t + 242, enabled=False); config_to(t + 242, enabled=True)
    ids = [e["suspension"] for e in m.read_history(*X, H) if e["event"] == "suspension.started"]
    assert len(set(ids)) == len(ids) == 5, ids
elif check == "claim-clock":   # a claim made under a clock that was ahead holds nobody up
    setup(); reg("a"); both(91, 10); m.session_stopped("simulated", "a", T0, home=H)
    X, t = ("simulated", "default"), R1 + 300
    both(1, 10, at=t, sr=R2)
    for ahead, held in ((0, True), (m.CLOCK_SKEW, True), (m.CLOCK_SKEW + 1, False), (86400, False)):
        m.resume_claim(*X, "w1", t + ahead, nobody, H)
        if held:
            refused("claimed", m.resume_claim, *X, "w2", t, nobody, H)
        else:
            assert m.resume_claim(*X, "w2", t, nobody, H)["sessions"][0]["id"] == "a", ahead
            refused("not-claimed", m.resume_take, *X, "w1", "a", t, nobody, H)
    for holder in ("", None, 5, "x" * 201, "\ud800", "a\nb"):
        refused("bad-holder", m.resume_claim, *X, holder, t, nobody, H)
    # Whether its lane is paused cannot be told now: not given out, and not given up.
    assert m.resume_claim(*X, "w2", t, lambda r: None, H) is None and gate_of()["resume"]["pending"] == ["a"]
    m.resume_claim(*X, "w2", t, nobody, H)
    assert m.resume_take(*X, "w2", "a", t, lambda r: None, H) is False and gate_of()["resume"]["pending"] == ["a"]
    assert m.resume_take(*X, "w2", "a", t, nobody, H) is True
elif check == "worked":   # a session is left alone only when it reported a model turn after the end
    X, t = ("simulated", "default"), R1 + 300
    def claimed(home, at, account="default"):
        c = m.resume_claim("simulated", account, "w", at, nobody, home)
        return [s["id"] for s in c["sessions"]] if c else []
    def stopped(home, *names):
        setup(home)
        for s in names:
            reg(s, home); both(91, 10, session=s, worked_at=iso(T0), home=home)
            m.session_stopped("simulated", s, T0 + 5, home=home)
    stopped(H, "idle", "works", "early")
    both(91, 10, at=T0 + 60, session="early", worked_at=iso(T0 + 60))  # before the end: no proof
    g = both(1, 10, at=t, sr=R2, session="idle")                      # its timer confirms the reset, and goes on
    assert g["resume"]["ended_at"] == iso(t), g
    for at in (t + 60, t + 3600, t + 20 * 86400):
        both(1, 10, at=at, sr=at + 9000, lr=at + 99999, session="idle", worked_at=iso(T0))
    at = t + 20 * 86400
    both(1, 10, at=at, sr=at + 9000, lr=at + 99999, session="works", worked_at=iso(t + 1))
    assert sorted(gate_of()["resume"]["pending"]) == ["early", "idle", "works"]
    assert gate_of()["resume"]["ended_at"] == iso(t)                  # not when the gate was written
    c = m.resume_claim(*X, "w", at, nobody, H)
    assert ([s["id"] for s in c["sessions"]], c["ended_at"]) == (["idle", "early"], iso(t)), c
    assert state_of()["resume"]["sessions"]["works"]["outcome"] == "worked"
    assert m.resume_take(*X, "w", "idle", at, nobody, H) is True
    both(1, 10, at=at + 1, sr=at + 9000, lr=at + 99999, session="early", worked_at=iso(at + 1))
    assert m.resume_take(*X, "w", "early", at + 1, nobody, H) is False    # since the claim
    m.session_stopped("simulated", "works", at + 5, home=H)           # a stop after that work is a new one
    assert claimed(H, at + 6) == ["works"]
    # In the very second of the end, or under a clock that was ahead: no proof.
    for n, when in enumerate((0, 999999)):
        home = H / f"no-{n}"
        stopped(home, "s"); both(1, 10, at=t, sr=R2, home=home)
        both(1, 10, at=t + when, sr=R2 + 9999999, lr=R2 + 9999999, session="s", worked_at=iso(t + when), home=home)
        assert claimed(home, t + 1) == ["s"], when
    # On another account: the same proof. And it outlives a lost state.json.
    for lose in (False, True):
        home = H / f"other-{lose}"
        one, two = m.account_id("one"), m.account_id("two")
        setup(home); reg("s", home); both(91, 10, account="one", session="s", home=home)
        m.session_stopped("simulated", "s", T0 + 5, home=home)
        both(1, 10, at=t, sr=R2, account="one", home=home)
        both(1, 10, at=t + 9, sr=R2, account="two", session="s", worked_at=iso(t + 9), home=home)
        if lose:
            (m.account_dir("simulated", two, home) / "state.json").write_text("{", "utf-8")
            (m.account_dir("simulated", one, home) / "state.json").unlink()
        assert claimed(home, t + 10, one) == [] and gate_of(home, one)["resume"] is None, lose
    # A new suspension takes over who still waits as stopped, and who works as running.
    home = H / "next"
    stopped(home, "idle", "works"); both(1, 10, at=t, sr=R2, home=home)
    both(1, 10, at=t + 5, sr=R2, session="works", worked_at=iso(t + 5), home=home)
    g = both(95, 10, at=t + 9, sr=R2, home=home)
    assert g["suspension"]["sessions"] == {"idle": "stopped", "works": "stopping"}, g
    for kw, reason in (({"worked_at": "soon"}, "bad-time"), ({"worked_at": 5}, "bad-time"), ({}, "bad-session"),
                       ({"worked_at": iso(t + 999)}, "future-reading")):
        kw = {"worked_at": iso(t), "session": "s" if kw else None, **kw}
        refused(reason, both, 1, 10, at=t, home=H / "none", **kw)
    assert not (H / "none" / "usage").exists()
elif check == "quiet":   # a session not heard from for long: not waited for, and still resumed if it stopped
    q = m.QUIET_SECONDS
    setup(); reg("dead"); reg("idle"); reg("told"); reg("busy")         # all last seen by the registry at T0
    at = T0 + q + 1
    far = dict(sr=at + 9000, lr=at + 999999)
    g = both(91, 10, at=at - 1, **far)                                 # seen `q` seconds ago, not more
    assert g["suspension"]["sessions"] == dict.fromkeys(("busy", "dead", "idle", "told"), "stopping"), g
    m.publish("simulated", "a", iso(T0 + 1), {"windows": [{"id": "x:y", "used_percent": 1}]}, T0 + 1, session="busy", home=H)
    g = both(91, 10, at=at, **far)
    assert g["suspension"]["sessions"] == {"busy": "stopping"}, g      # heard from `q` seconds ago, not more
    g = both(91, 10, at=at + 1, **far)
    assert flags(g) == WAITING and g["suspension"]["sessions"] == {}, g
    for s in ("idle", "told"):
        m.session_stopped("simulated", s, at + 2, home=H)
    both(91, 10, at=at + 3, session="busy", **far)                     # it is back
    assert gate_of()["state"] == "PAUSED_USAGE"
    late = at + 2 * q                                                  # quiet again, and so are the stopped
    g = both(91, 10, at=late, sr=at + 9000 * 9, lr=late + 999999, source="z")
    assert flags(g) == WAITING and g["suspension"]["sessions"] == {"idle": "stopped", "told": "stopped"}, g
    end = at + 9000 * 9 + 300
    both(1, 10, at=end, sr=end + 9000, lr=end + 999999, source="z")
    c = m.resume_claim("simulated", "default", "w", end, nobody, H)
    assert [s["id"] for s in c["sessions"]] == ["idle", "told"], c
    # Seen by the registry lately, though it never published: waited for.
    home = H / "seen"
    setup(home); reg("alive", home, seen=at)
    assert both(91, 10, at=at + 1, home=home, **far)["suspension"]["sessions"] == {"alive": "stopping"}
elif check == "waits-for":   # the reason names the window whose reading is missing, the row says what is confirmed
    setup()
    g = both(91, None)
    assert g["windows"][0]["confirmed"] is None and "waits" not in g["reason"], g
    g = both(None, 10, at=R1 + 10, source="b")
    assert g["reason"] == f"Short window: 91% used, limit 90%, reset time {iso(R1)} has passed, waits for a reading that confirms it", g
    home = H / "unread"
    setup(home); both(91, None, home=home)
    g = both(1, None, at=R1 + 300, sr=R2, home=home)
    assert flags(g) == WAITING and g["windows"][0]["confirmed"] == iso(R1 + 300), g
    assert g["reason"] == ("Short window: 91% used, limit 90%, reset confirmed; "
                           "waits for a reading of Long window: no reading yet"), g
    assert flags(both(None, 10, at=R1 + 301, home=home)) == RUNS
    home = H / "stale"                                                 # by hand alone: both, then only that it is ready
    setup(home, auto_resume=False); both(91, 10, home=home)
    g = both(1, None, at=R1 + 300, sr=R2, home=home)
    assert g["reason"].endswith("waits for a reading of Long window: the last reading is too old"), g
    both(1, 10, at=R1 + 301, sr=R2, home=home)
    g = both(1, None, at=R1 + 2000, sr=R2, home=home)
    assert g["reason"].endswith("reset confirmed; ready to resume by hand"), g
elif check == "lost-resume":   # state.json lost while some are resumed: a late report does not resume one twice
    setup(); X, t = ("simulated", "default"), R1 + 300
    for s in ("a", "b", "c"):
        reg(s)
    both(91, 10); m.session_stopped(*X[:1], "a", T0, home=H); m.session_stopped(*X[:1], "b", T0, home=H)
    both(1, 10, at=t, sr=R2)
    m.resume_claim(*X, "w", t + 1, nobody, H)
    assert m.resume_take(*X, "w", "a", t + 2, nobody, H) is True
    both(1, 10, at=t + 50, sr=R2)
    (m.account_dir(*X, H) / "state.json").unlink()
    for s in ("a", "c"):                                              # sent already, and one that reports late
        m.session_stopped("simulated", s, t + 60, home=H)
    assert state_of()["resume"]["ended_at"] == iso(t) and gate_of()["resume"]["pending"] == ["b", "c"], gate_of()
    both(95, 10, at=t + 70, sr=R2); both(1, 10, at=R2 + 300, sr=R2 + 18000)   # the next one: sent before it
    (m.account_dir(*X, H) / "state.json").unlink()
    assert sorted(m.session_stopped("simulated", "a", R2 + 310, home=H)["resume"]["pending"]) == ["a", "b", "c"]
    home = H / "ahead"                                                # marked under a clock that was ahead: no mark
    setup(home); reg("a", home); reg("b", home); both(91, 10, home=home)
    for s in ("a", "b"):
        m.session_stopped("simulated", s, T0, home=home)
    both(1, 10, at=t, sr=R2, home=home)
    m.resume_claim(*X, "w", t + 86400, nobody, home); m.resume_take(*X, "w", "a", t + 86400, nobody, home)
    (m.account_dir(*X, home) / "state.json").unlink()
    assert sorted(m.session_stopped("simulated", "a", t + 60, home=home)["resume"]["pending"]) == ["a", "b"]
elif check == "older-files":   # files from before `worked`, `confirmed` and `ended_at`
    setup(); reg("a"); both(91, 10); m.session_stopped("simulated", "a", T0, home=H)
    folder = m.account_dir("simulated", "default", H)
    def older():
        s, g = state_of(), gate_of()
        del s["worked"], g["restore"]["worked"]
        for w in g["windows"]:
            del w["confirmed"]
        if g["resume"]:
            del g["resume"]["ended_at"]
        (folder / "state.json").write_text(json.dumps(s), "utf-8"); (folder / "gate.json").write_text(json.dumps(g), "utf-8")
    older()
    assert flags(m.read_gate("simulated", T0, home=H)) == WAITING and state_of()["worked"] == {}
    (folder / "state.json").unlink()
    assert flags(both(1, 10, at=R1 + 300, sr=R2)) == RUNS
    older(); (folder / "state.json").unlink()
    assert m.read_gate("simulated", R1 + 301, home=H)["resume"]["ended_at"] == iso(R1 + 300)
    assert both(1, 10, at=R1 + 400, sr=R2)["resume"] == {"suspension": "20260301T100000Z", "by": "reset",
                                                         "ended_at": iso(R1 + 300), "pending": ["a"]}
    good = gate_of()
    for bad in (dict(resume={**good["resume"], "ended_at": "x"}), dict(restore={**good["restore"], "worked": []}),
                dict(restore={**good["restore"], "worked": {"a": 5}})):
        (folder / "gate.json").write_text(json.dumps({**good, **bad}), "utf-8")
        assert m._read_gate("simulated", "default", H) is None, bad
elif check == "file-alone":   # core.md's rules for a reader of gate.json alone give what read_gate says
    def alone(text, now):
        try:
            g = json.loads(text)
        except (TypeError, ValueError):
            return "UNKNOWN", False, True
        if g.get("schema") != 1:
            return "UNKNOWN", False, True
        if g["suspension"] is not None or g["state"] == "DISABLED":
            return flags(g)
        if m.parse_time(g["updated_at"]) > now + 60 or g["fresh_until"] and m.parse_time(g["fresh_until"]) < now:
            return "UNKNOWN", False, True
        return flags(g)
    fix, seen = pathlib.Path(args[0]) / "states", set()
    for folder in sorted(fix.iterdir()):
        home = H / folder.name
        p = m.account_dir("claude", "default", home) / "gate.json"
        p.parent.mkdir(parents=True)
        put(guard(enabled=True, five_hour_limit=90), home)
        for harm in (lambda x: x, lambda x: "{", lambda x: x.replace('"schema": 1', '"schema": 2'), None):
            text = harm((folder / "gate.json").read_text("utf-8")) if harm else None
            p.unlink(missing_ok=True) if text is None else p.write_text(text, "utf-8")
            for now in (T0 - 9999, T0 - 60, T0 - 61, T0, T0 + 899, T0 + 900, T0 + 901, R1 + 301, R1 + 9999):
                want = flags(m.read_gate("claude", now, home=home))
                assert alone(text, now) == want, (folder.name, text, now, want)
                seen.add(want[0])
    assert seen == set(m.STATES), seen
elif check == "guard-switch":   # never set is not the same as turned off
    for text, want in ((None, None), ("{}", None), ('{"usage_guard": {}}', None), (guard(five_hour_limit=90), None),
                       (guard(enabled=False), False), (guard(enabled=True), True)):
        if text is not None:
            put(text)
        assert m.guard_switch(H) is want and m.load_config(H)["enabled"] is bool(want), text
    for text in ("{", guard(enabled=None), guard(warning_margin=-1)):
        put(text); config_error(m.guard_switch, H)
elif check == "busy":   # a busy lock: a command waits COMMAND_WAIT for each, a function LOCK_WAIT
    script = args[0]
    def run(command, message):
        p = subprocess.run([sys.executable, "-I", script, "usage-guard", command, "--now", iso(T0 + 5)],
                           input=json.dumps(message).encode(), capture_output=True,
                           env={**os.environ, "LIPOK_HOME": str(H)})
        return p.returncode, json.loads(p.stdout)
    put(guard(enabled=True, five_hour_limit=90, weekly_limit=95)); reg("a", provider=None)
    rows = [{"kind": "five_hour", "percentUsed": 91, "resetsAt": iso(R1)}]
    msg = {"provider": "claude", "source": "usage", "measured_at": iso(T0), "raw": {"rateLimits": rows}}
    assert run("publish", msg)[0] == 0
    one = {"provider": "claude", "account": "default"}
    stop, take = {"provider": "claude", "session": "a"}, {**one, "holder": "w", "session": "a"}
    folder = m.account_dir("claude", "default", H)
    mine, both = folder / "state.json.lock", folder.parent / "resume.lock"
    for lock, command, message in ((mine, "publish", msg), (mine, "stopped", stop),
                                   (mine, "claim", {**one, "holder": "w"}), (both, "take", take), (mine, "take", take)):
        lock.write_text(f"{os.getpid()} {iso(time.time())}\n")   # a live holder: this process
        began = time.monotonic()
        rc, out = run(command, message)
        took = time.monotonic() - began   # the old wait was 30 s: a wide margin for a slow start
        assert (rc, out["reason"]) == (4, "locked") and m.COMMAND_WAIT <= took < m.COMMAND_WAIT + 6, (command, took)
        assert lock.read_text().startswith(f"{os.getpid()} "), command   # not taken over
        lock.unlink()
    # In process: the commands pass COMMAND_WAIT for each lock, the functions LOCK_WAIT, also after a
    # command, and after one that was refused.
    waits, real = [], m.lipok_state.file_lock
    def spy(path, timeout=30):
        waits.append(timeout)
        return real(path, timeout)
    def ask(command, message, now):
        return m.answer(command, json.dumps(message).encode(), now, lambda r: False, H)
    assert m.COMMAND_WAIT <= 3 < m.LOCK_WAIT
    m.lipok_state.file_lock = spy
    try:
        ask("stopped", stop, T0 + 6); ask("claim", {**one, "holder": "w"}, R1 + 400); ask("take", take, R1 + 400)
        assert ask("claim", {**one, "holder": "w"}, R1 + 400)[0] == 0
        assert waits == [m.COMMAND_WAIT] * 5, waits
        mine.write_text(f"{os.getpid()} {iso(time.time())}\n")
        assert ask("stopped", stop, T0 + 7)[1]["reason"] == "locked"
        mine.unlink(); del waits[:]
        m.session_stopped("claude", "a", T0 + 7, home=H)
        assert waits == [m.LOCK_WAIT], waits
    finally:
        m.lipok_state.file_lock = real
elif check in ("entry", "entry-write"):   # lipok.py usage-guard, as a caller outside Python runs it
    script, fix = args[0], pathlib.Path(args[1])
    def run(command, message, now=T0, home=H, rest=None):
        data = message if isinstance(message, bytes) else json.dumps(message).encode()
        p = subprocess.run([sys.executable, "-I", script, "usage-guard", command]
                           + (["--now", iso(now)] if rest is None else rest), input=data, capture_output=True,
                           env={**os.environ, "LIPOK_HOME": str(home)})
        assert p.stderr == b"" and p.stdout.count(b"\n") == 1 and p.stdout.endswith(b"\n"), (p.stdout, p.stderr)
        assert RAW.encode() not in p.stdout, p.stdout
        out = json.loads(p.stdout)
        assert out["ok"] is (p.returncode == 0), out
        return p.returncode, out
    RAW = "who@example.com"
    def reading(used, at=T0, until=R1, week=20, **kw):
        rows = [{"kind": k, "percentUsed": u, "resetsAt": iso(x)}
                for k, u, x in (("five_hour", used, until), ("seven_day", week, T0 + 259200))]
        return {"provider": "claude", "source": "usage", "measured_at": iso(at), "raw": {"rateLimits": rows}, **kw}
    def limits(home=H, **kw):
        put(guard(**{"enabled": True, "five_hour_limit": 90, "weekly_limit": 95, **kw}), home)
    def lane(n, text, home=H):
        p = home / "projects/owner-repo/tasks/t1/lanes" / n / "state.md"
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(text)
    one = {"provider": "claude", "account": "default"}
    asks = {"publish": reading(99, session="a"), "stopped": {"provider": "claude", "session": "a"},
            "claim": {**one, "holder": "w"}, "take": {**one, "holder": "w", "session": "a"}}
    # Nobody has set the guard: it says so and nothing is made, also when there are settings without `enabled`.
    for text in (None, guard(five_hour_limit=90)):
        home = H / ("never" if text is None else "limit-only")
        was = put(text, home).read_bytes() if text else None
        for command, message in asks.items():
            rc, out = run(command, message, home=home)
            assert rc == 0 and out.pop("guard") == "unset", out
            if "gate" in out:
                assert flags(out["gate"]) == ("DISABLED", False, True), out
                del out["gate"]
            assert out == {"publish": {"ok": True, "account": "default", "kept": [], "ignored": [], "refused": []},
                           "stopped": {"ok": True}, "claim": {"ok": True, "claim": None},
                           "take": {"ok": True, "send": False}}[command], out
        assert run("publish", {"provider": "claude"}, home=home)[1]["reason"] == "bad-message"   # still a mistake
        assert not home.exists() if text is None else \
            [p.name for p in home.iterdir()] == ["config.json"] and m.config_path(home).read_bytes() == was
    # Turned off, it takes readings and blocks nothing.
    limits(H / "off", enabled=False)
    rc, out = run("publish", asks["publish"], home=H / "off")
    assert (out["guard"], out["kept"], out["gate"]["state"]) == ("off", ["five_hour", "seven_day"], "DISABLED"), out
    # A whole run, with lanes: 2 paused by hand, 3 that cannot be read now, 4 without a file.
    limits()
    names = ("a", "hand", "unread", "nofile", "nolane", "worked")
    for s, n in zip(names, ("1", "2", "3", "4", None, "1")):
        reg(s, lane=n, provider=None)
    lane("1", b"paused: no\n"); lane("2", b"lane: 2\npaused: yes\n"); lane("3", b"paused: \xff\n")
    rc, out = run("publish", reading(91, account=RAW, session="a"))
    acc = out["account"]
    assert rc == 0 and out["guard"] == "on" and flags(out["gate"]) == PAUSED and acc == m.account_id(RAW), out
    assert out["gate"] == gate_of(account=acc, provider="claude")
    for s in names:
        rc, out = run("stopped", {"provider": "claude", "session": s, "account": None if s == "a" else acc}, T0 + 5)
        assert rc == 0 and out["gate"]["suspension"]["sessions"][s] == "stopped", out
    assert out["gate"]["state"] == "WAITING_RESET"
    X, t = {"provider": "claude", "account": acc}, R1 + 300
    assert run("claim", {**X, "holder": "w"}, T0 + 6)[1]["claim"] is None
    rc, out = run("publish", reading(1, t, R2, account=RAW, session="worked", worked_at=iso(t)), t)
    assert flags(out["gate"]) == RUNS and sorted(out["gate"]["resume"]["pending"]) == sorted(names), out
    run("publish", reading(1, t + 1, R2, account=RAW, session="worked", worked_at=iso(t + 1)), t + 1)
    rc, out = run("claim", {**X, "holder": "w"}, t + 1)
    assert rc == 0 and [s["id"] for s in out["claim"]["sessions"]] == ["a", "nofile", "nolane"], out
    assert (out["claim"]["by"], out["claim"]["ended_at"], out["claim"]["expires"]) == ("reset", iso(t), iso(t + 121)), out
    assert run("claim", {**X, "holder": "w2"}, t + 2)[1]["reason"] == "claimed"
    lane("1", b"paused: yes\n")                                       # since the claim
    for s, want in (("a", False), ("nofile", True), ("nofile", False), ("unread", False)):
        assert run("take", {**X, "holder": "w", "session": s}, t + 3) == (0, {"ok": True, "guard": "on", "send": want}), s
    assert gate_of(account=acc, provider="claude")["resume"]["pending"] == ["nolane", "unread"]
    assert not [p for p in H.rglob("*") if p.is_file() and RAW.encode() in p.read_bytes()]
    # What the functions do is what the commands do.
    for how in ("function", "command"):
        home = H / how
        limits(home); reg("a", home, provider=None); reg("hand", home, provider=None, lane="2"); lane("2", b"paused: yes\n", home)
    f, c = H / "function", H / "command"
    by_hand = lambda rec: rec["lane"] == "2"
    S = ("claude", "default")
    steps = [("publish", T0, reading(91, session="a"), lambda n, msg: m.publish_message(json.dumps(msg), n, f)),
             ("stopped", T0 + 1, {"provider": "claude", "session": "a"}, lambda n, msg: {"gate": m.session_stopped("claude", "a", n, home=f)}),
             ("stopped", T0 + 1, {"provider": "claude", "session": "hand"}, lambda n, msg: {"gate": m.session_stopped("claude", "hand", n, home=f)}),
             ("publish", t, reading(1, t, R2), lambda n, msg: m.publish_message(json.dumps(msg), n, f)),
             ("claim", t, {**one, "holder": "w"}, lambda n, msg: {"claim": m.resume_claim(*S, "w", n, by_hand, f)}),
             ("take", t, {**one, "holder": "w", "session": "a"}, lambda n, msg: {"send": m.resume_take(*S, "w", "a", n, by_hand, f)}),
             ("claim", t, {**one, "holder": "w"}, lambda n, msg: {"claim": m.resume_claim(*S, "w", n, by_hand, f)})]
    for command, at, message, function in steps:
        assert run(command, message, at, c)[1] == {"ok": True, "guard": "on", **function(at, message)}, command
        assert state_of(c, provider="claude") == state_of(f, provider="claude"), command
    # A lane file that cannot be read at all (a folder): pending, and the lock is not held for long.
    home = H / "folder"
    limits(home); reg("a", home, provider=None, lane="9")
    (home / "projects/owner-repo/tasks/t1/lanes/9/state.md").mkdir(parents=True)
    run("publish", reading(91, session="a"), home=home); run("stopped", {"provider": "claude", "session": "a"}, T0 + 1, home)
    run("publish", reading(1, t, R2), t, home)
    began = time.monotonic()
    assert run("claim", {**one, "holder": "w"}, t, home) == (0, {"ok": True, "guard": "on", "claim": None})
    assert time.monotonic() - began < 3 and gate_of(home, provider="claude")["resume"]["pending"] == ["a"]
    # The settings file removed while it blocks: the next reading ends that.
    home = H / "removed"
    limits(home); run("publish", reading(91), home=home); m.config_path(home).unlink()
    rc, out = run("publish", reading(91, T0 + 1), T0 + 1, home)
    assert out["guard"] == "unset" and flags(out["gate"]) == ("DISABLED", False, True), out
    run("publish", reading(91, T0 + 2, account="new"), T0 + 2, home)
    assert m.accounts("claude", home) == ["default"]
    home = H / "emptied"                                          # and so does `{}`: no settings
    limits(home); run("publish", reading(91), home=home); put("{}", home)
    rc, out = run("publish", reading(91, T0 + 1), T0 + 1, home)
    assert out["guard"] == "unset" and flags(out["gate"]) == ("DISABLED", False, True), out
    # Settings that cannot be used: said, and no reason to stop keeping the readings.
    home = H / "unusable"
    put("{", home); rc, out = run("publish", reading(91), home=home)
    assert rc == 0 and out["guard"] == "unusable" and out["gate"]["state"] == "UNKNOWN" and out["kept"], out
    # Refusals, exit 4, and errors, exit 1.
    for command, message, reason in (
            ("publish", b"{", "bad-message"), ("publish", b"", "bad-message"), ("publish", b"\xff", "bad-message"),
            ("publish", [], "bad-message"), ("publish", {**reading(1), "now": 1}, "bad-message"),
            ("publish", reading(1, account=[RAW]), "bad-account"), ("publish", {**reading(1), "provider": "gemini"}, "not-supported"),
            ("publish", {**reading(1), "provider": ["claude"]}, "not-supported"), ("publish", {**reading(1), "source": 1}, "bad-source"),
            ("publish", {**reading(1), "raw": {}}, "bad-reading"),
            ("publish", {**reading(1), "measured_at": iso(t + 999)}, "future-reading"),
            ("stopped", {"provider": "claude", "session": ["a"]}, "bad-message"), ("stopped", {"provider": "claude"}, "bad-message"),
            ("stopped", {"provider": "claude", "session": "a", "account": RAW}, "bad-account"),
            ("stopped", {"provider": "claude", "session": "nobody"}, "not-registered"),
            ("claim", {"provider": "claude", "holder": "w"}, "bad-message"),
            ("claim", {"provider": "claude", "account": None, "holder": "w"}, "bad-message"),
            ("claim", {"provider": "claude", "account": RAW, "holder": "w"}, "bad-account"),
            ("claim", {**X, "holder": "\ud800"}, "bad-holder"), ("claim", {**one, "holder": "w"}, "no-account"),
            ("take", {**X, "holder": "w", "session": 5}, "bad-message"),
            ("take", {**X, "holder": "w9", "session": "unread"}, "not-claimed")):
        rc, out = run(command, message, t + 4)
        assert rc == 4 and set(out) == {"ok", "reason", "detail"} and out["reason"] == reason, (command, message, out)
    home = H / "blocked"
    limits(home); (home / "usage").write_text("a file where a folder belongs", "utf-8")
    rc, out = run("publish", reading(1), home=home)
    assert rc == 1 and set(out) == {"ok", "reason", "detail"} and out["reason"] == "failed" and out["detail"], out
    assert m.answer("publish", json.dumps(reading(1)).encode(), T0, by_hand, home) == (1, out)   # it raises nothing
    for rest in (["more"], ["--now"], ["--now", "today"], ["--now", iso(T0), "more"]):
        rc, out = run("publish", reading(1), home=H / "args", rest=rest)
        assert rc == 2 and out["reason"] == "usage", out
    assert not (H / "args").exists()
    rc, out = run("publish", reading(1), rest=[], home=H / "never")     # the real clock
    assert rc == 0 and out["guard"] == "unset", out
    script = args[2]                                                   # lipok_usage.py is not there
    rc, out = run("publish", reading(1), home=H / "never")
    assert rc == 1 and out["reason"] == "failed" and "lipok_usage.py" in out["detail"], out
    script = args[0]
    # The examples for other components: the steps in order, from settings of 90 and 95.
    home, file = H / "example", fix / "commands.json"
    put((fix / "config/90-95.json").read_bytes(), home)
    reg("session-a", home, provider=None); reg("session-b", home, provider=None, lane="2"); lane("2", b"paused: yes\n", home)
    A = {"provider": "claude", "account": "default"}
    plan = [("publish", T0, reading(91, week=23, session="session-a", worked_at=iso(T0))),
            ("stopped", T0 + 10, {"provider": "claude", "session": "session-a"}),
            ("stopped", T0 + 20, {"provider": "claude", "session": "session-b"}),
            ("publish", t, reading(1, t, R2, 23, session="session-a")),
            ("claim", t + 1, {**A, "holder": "watcher-a"}), ("claim", t + 2, {**A, "holder": "watcher-b"}),
            ("take", t + 3, {**A, "holder": "watcher-a", "session": "session-a"}),
            ("take", t + 4, {**A, "holder": "watcher-a", "session": "session-a"}),
            ("claim", t + 5, {**A, "holder": "watcher-a"}), ("stopped", t + 6, {"provider": "claude"})]
    made = []
    for command, at, message in plan:
        rc, out = run(command, message, at, home)
        made.append({"command": command, "now": iso(at), "in": message, "exit": rc, "out": out})
    if check == "entry-write":
        file.write_bytes(m._dump({"config": "config/90-95.json", "steps": made}).encode("utf-8"))
    assert json.loads(file.read_text("utf-8")) == {"config": "config/90-95.json", "steps": made}, m._dump(made)
    assert [(s["command"], s["exit"], s["out"].get("send")) for s in made][4:] == [
        ("claim", 0, None), ("claim", 4, None), ("take", 0, True), ("take", 0, False), ("claim", 0, None), ("stopped", 4, None)]
elif check == "resume-registry":   # what the registry says at the last moment; a history that cannot be written
    setup()
    X, t = ("simulated", "default"), R1 + 300
    names = ("a", "b", "c", "hand", "lost")
    for s in names:
        reg(s, lane=s)
    both(91, 10)
    for s in names:
        m.session_stopped("simulated", s, T0, home=H)
    both(1, 10, at=t, sr=R2)
    hand = m.lipok_state.session_path("hand", H)
    good = hand.read_bytes(); hand.write_text("{", "utf-8")           # who can say it is not paused?
    m.lipok_state.session_path("lost", H).unlink()
    def by_hand(r):
        return r["lane"] == "hand"
    assert [s["id"] for s in m.resume_claim(*X, "w", t, by_hand, H)["sessions"]] == ["a", "b", "c"]
    assert m.resume_take(*X, "w", "hand", t, by_hand, H) is False and "hand" in gate_of()["resume"]["pending"]
    reg("a", ended=iso(t))                                            # ended, or paused, since the claim
    assert m.resume_take(*X, "w", "a", t, by_hand, H) is False
    assert m.resume_take(*X, "w", "b", t, lambda r: r["lane"] == "b", H) is False
    log = m.account_dir(*X, H) / "history.jsonl"
    log.unlink(); log.mkdir()
    assert m.resume_take(*X, "w", "c", t, by_hand, H) is True         # marked as sent, so it must say so
    assert m.resume_claim(*X, "w", t, by_hand, H) is None and gate_of()["resume"]["pending"] == ["hand"]
    hand.write_bytes(good)
    assert m.resume_claim(*X, "w2", t, by_hand, H) is None and gate_of()["resume"] is None
    assert {k: e["outcome"] for k, e in state_of()["resume"]["sessions"].items()} == {
        "a": "ended", "b": "paused", "c": "sent", "hand": "paused", "lost": "ended"}
    real, n = m.lipok_state.read_session, [0]                         # a file being replaced: read again
    def read(p):
        n[0] += 1
        return (None, "unreadable: PermissionError") if n[0] < 4 else real(p)
    m.lipok_state.read_session = read
    assert m._registered("b", H)[0]["id"] == "b"
elif check == "resume-moved":   # stopped on one account, then on another: not woken to be blocked, nor twice
    setup(); reg("s1"); reg("s2")
    one, two, t = m.account_id("one"), m.account_id("two"), R1 + 300
    for s in ("s1", "s2"):
        both(91, 10, account="one", session=s)
        m.session_stopped("simulated", s, T0, home=H)
    for s in ("s1", "s2"):
        both(10, 96, at=T0 + 9, account="two", session=s, lr=R1 + 9000)
    m.session_stopped("simulated", "s1", T0 + 10, home=H)             # s2 makes no request, so it reports nothing
    both(1, 10, at=t, sr=R2, account="one")
    assert m.resume_claim("simulated", one, "w", t, nobody, H) is None
    assert sorted(gate_of(account=one)["resume"]["pending"]) == ["s1", "s2"]
    t = R1 + 9300
    both(1, 1, at=t, sr=R1 + 20000, lr=R1 + 999999, account="two")
    assert m.resume_claim("simulated", two, "w", t, nobody, H)["sessions"][0]["id"] == "s1"
    assert m.resume_take("simulated", two, "w", "s1", t, nobody, H) is True
    for account, sid in ((one, "s2"),):
        assert [s["id"] for s in m.resume_claim("simulated", account, "w", t, nobody, H)["sessions"]] == [sid]
        assert m.resume_take("simulated", account, "w", sid, t, nobody, H) is True
    # Whichever account ends first, or both at once, and whoever asks first: one RESUME.
    for n, (first, last) in enumerate((("one", "two"), ("two", "one"))):
        for gap in (0, 1):
            home = H / f"order-{n}-{gap}"
            setup(home); reg("s1", home)
            for k, name in enumerate(("one", "two")):                 # two is where it stopped last
                both(91, 10, at=T0 + k, account=name, session="s1", home=home)
                m.session_stopped("simulated", "s1", T0 + k, home=home)
            took, t = [], R1 + 300
            def end(name, at):
                both(1, 10, at=at, sr=R2, account=name, source="z", home=home)
            def ask(name, at):
                x = ("simulated", m.account_id(name), name)
                if m.resume_claim(*x, at, nobody, home):
                    took.append((name, m.resume_take(*x, "s1", at, nobody, home)))
            end(first, t); gap or end(last, t); ask(first, t + 1); gap and end(last, t + 2)
            both(91, 10, at=t + 3, sr=R2, account="two", home=home) if gap and first == "two" else None
            ask(last, t + 4)
            assert len(took) == 1 and took[0][1] is True, (first, gap, took)
            assert took[0][0] == ("two" if gap else first), (first, gap, took)
    # It went back to the first, which resets while the second is spent: the first wakes it, and the
    # second, days later, does not. The same when either state.json is lost meanwhile.
    for lose in (None, "one", "two"):
        home = H / f"returns-{lose}"
        setup(home); reg("s1", home)
        for k, name in enumerate(("one", "two")):
            both(10 if k else 91, 96 if k else 10, at=T0 + k, account=name, session="s1", home=home)
            m.session_stopped("simulated", "s1", T0 + k, home=home)
        both(1, 10, at=R1 + 300, sr=R2, account="one", session="s1", home=home)
        assert m.resume_claim("simulated", one, "w", R1 + 301, nobody, home)["sessions"][0]["id"] == "s1", lose
        assert m.resume_take("simulated", one, "w", "s1", R1 + 301, nobody, home) is True
        if lose:
            (m.account_dir("simulated", m.account_id(lose), home) / "state.json").write_text("{", "utf-8")
        late = R2 + 200000
        both(1, 1, at=late, sr=late + 9000, lr=late + 99999, account="two", home=home)
        assert gate_of(home, account=two)["resume"]["pending"] == ["s1"]
        assert m.resume_claim("simulated", two, "w", late, nobody, home) is None, lose
        assert state_of(home, account=two)["resume"]["sessions"]["s1"]["outcome"] == "moved"
        m.session_stopped("simulated", "s1", late + 5, account=two, home=home)      # a stop since: its own
        assert m.resume_claim("simulated", two, "w", late + 6, nobody, home)["sessions"][0]["id"] == "s1"
    # A report that comes just after the end is a new stop, also of a session resumed from elsewhere before.
    home = H / "late"
    setup(home); reg("s1", home)
    for k, name in enumerate(("one", "two")):
        both(91, 10, at=T0 + k, account=name, session="s1", home=home); m.session_stopped("simulated", "s1", T0 + k, home=home)
    both(1, 10, at=R1 + 300, sr=R2, account="two", home=home)
    m.resume_claim("simulated", two, "w", R1 + 301, nobody, home); m.resume_take("simulated", two, "w", "s1", R1 + 301, nobody, home)
    both(1, 10, at=R1 + 310, sr=R2, account="one", session="s1", home=home)
    m.session_stopped("simulated", "s1", R1 + 311, home=home)
    assert m.resume_claim("simulated", one, "w", R1 + 312, nobody, home)["sessions"][0]["id"] == "s1"
    # Paused by hand where it stopped later: settled there, also for the first. A wrong clock settles nothing.
    for paused_, want in ((True, "paused"), (False, None)):
        home = H / f"settled-{want}"
        setup(home); reg("s1", home)
        for k, name in enumerate(("one", "two")):
            both(91, 10, at=T0 + k, account=name, session="s1", home=home); m.session_stopped("simulated", "s1", T0 + k, home=home)
        both(1, 10, at=R1 + 300, sr=R2, account="two", home=home)
        at = R1 + 301 if paused_ else R1 + 999999
        if not m.resume_claim("simulated", two, "w", at, lambda r: paused_, home) is None:
            m.resume_take("simulated", two, "w", "s1", at, nobody, home)
        both(1, 10, at=R1 + 310, sr=R2, account="one", source="z", home=home)
        m.resume_claim("simulated", one, "w", R1 + 311, nobody, home)
        assert state_of(home, account=one)["resume"]["sessions"]["s1"]["outcome"] == want, want
    # Two was spent before it came: it stops there without a reading of its own, and is on two all the same.
    for first, last in (("one", "two"), ("two", "one")):
        home = H / f"unread-{first}"
        a, b = m.account_id(first), m.account_id(last)
        setup(home); reg("s1", home)
        both(91, 10, at=T0, account=first, session="s1", home=home); m.session_stopped("simulated", "s1", T0 + 1, home=home)
        both(10, 96, at=T0 + 5, account=last, home=home)
        m.session_stopped("simulated", "s1", T0 + 10, account=b, home=home)
        both(1, 10, at=R1 + 300, sr=R2, account=first, source="z", home=home)
        assert m.resume_claim("simulated", a, "w", R1 + 301, nobody, home) is None
        late = R2 + 200000
        both(1, 1, at=late, sr=late + 9000, lr=late + 99999, account=last, home=home)
        assert m.resume_claim("simulated", b, "w", late, nobody, home)["sessions"][0]["id"] == "s1"
    # Woken from two, it stops on one again: that is a new stop, and gets its own.
    home = H / "back"
    setup(home); reg("s1", home)
    for k, name in enumerate(("one", "two")):
        both(91, 10, at=T0 + k, account=name, session="s1", home=home); m.session_stopped("simulated", "s1", T0 + k, home=home)
    both(1, 10, at=R1 + 300, sr=R2, account="two", home=home)
    m.resume_claim("simulated", two, "w", R1 + 301, nobody, home)
    assert m.resume_take("simulated", two, "w", "s1", R1 + 301, nobody, home) is True
    both(95, 10, at=R1 + 302, sr=R2, account="one", session="s1", home=home); m.session_stopped("simulated", "s1", R1 + 303, home=home)
    both(1, 10, at=R2 + 300, sr=R2 + 18000, account="one", home=home)
    assert m.resume_claim("simulated", one, "w", R2 + 301, nobody, home)["sessions"][0]["id"] == "s1"
    other = m.account_dir("simulated", two, home)                     # two cannot be read, and its gate names s1
    good = json.loads((other / "gate.json").read_text("utf-8"))
    good["restore"]["resumed"] = {"s1": iso(R2 + 301)}
    (other / "gate.json").write_text(json.dumps(good), "utf-8")
    (other / "state.json").write_text('{"schema": 2}', "utf-8")
    assert m.resume_take("simulated", one, "w", "s1", R2 + 302, nobody, home) is False
    assert state_of(home, account=one)["resume"]["sessions"]["s1"]["outcome"] == "moved"
elif check == "write-order":   # a crash between the writes: state.json is first, the history last
    setup(); both(10, 10)
    real = m.lipok_state.write_atomic
    def crash_at(name):
        def write(p, text):
            if pathlib.Path(p).name == name:
                raise KeyboardInterrupt
            real(p, text)
        m.lipok_state.write_atomic = write
        try:
            both(91, 10, at=T0 + 1)
        except KeyboardInterrupt:
            pass
        else:
            raise AssertionError("no crash")
        finally:
            m.lipok_state.write_atomic = real
        assert "suspension.started" not in events()
        return state_of()["state"], gate_of()["state"]
    assert crash_at("state.json") == ("NORMAL", "NORMAL")
    assert crash_at("gate.json") == ("WAITING_RESET", "NORMAL")
    assert both(91, 10, at=T0 + 1) == gate_of() and gate_of()["state"] == "WAITING_RESET"   # the next one mends it
    # What can be stopped at a provider decides what the gate asks.
    for block, want in (("hard", (True, False)), ("launch-only", (False, False)), ("none", (False, True))):
        assert flags(m._gate({**m.SIMULATED, "block": block}, state_of()))[1:] == want, block
elif check == "resume-race":   # several processes at once; each session gets one message, from one of them
    setup()
    names = [f"s{i}" for i in range(6)]
    for s in names:
        reg(s)
    both(91, 10)
    for s in names:
        m.session_stopped("simulated", s, T0, home=H)
    both(1, 10, at=R1 + 300, sr=R2)
    procs = [subprocess.Popen(me + ["resumer", str(work), str(H), f"w{i}"], stdout=subprocess.PIPE, text=True) for i in range(5)]
    lines = [x for p in procs for x in p.communicate()[0].split()]
    assert [p.returncode for p in procs] == [0] * 5
    assert sorted(x.split(":")[1] for x in lines) == names and len({x.split(":")[0] for x in lines}) == 1, lines
    # The same sessions left to resume on two accounts, a process for each at the same time.
    home = H / "two"
    setup(home)
    for s in names:
        reg(s, home)
        for k, name in enumerate(("one", "two")):
            both(91, 10, at=T0 + k, account=name, session=s, home=home)
            m.session_stopped("simulated", s, T0 + k, home=home)
    for name in ("one", "two"):
        both(1, 10, at=R1 + 300, sr=R2, account=name, source="z", home=home)
    (home / "ready").mkdir()
    procs = [subprocess.Popen(me + ["resumer", str(work), str(home), x, m.account_id(x)], stdout=subprocess.PIPE, text=True) for x in ("one", "two")]
    lines = [x for p in procs for x in p.communicate()[0].split()]
    assert [p.returncode for p in procs] == [0, 0]
    assert sorted(x.split(":")[1] for x in lines) == names, lines
elif check == "resumer":
    home, who = pathlib.Path(args[0]), args[1]
    account = args[2] if len(args) > 2 else "default"
    try:
        c = m.resume_claim("simulated", account, who, R1 + 301, nobody, home)
    except m.Refused as e:
        assert e.reason == "claimed", e
        c = None
    if account != "default":                         # both hold their claim before either takes
        (home / "ready" / who).write_text("x")
        for _ in range(3000):                        # not for ever, should the other have failed
            if len(list((home / "ready").iterdir())) == 2:
                break
            time.sleep(0.01)
    for s in c["sessions"] if c else ():
        if m.resume_take("simulated", account, who, s["id"], R1 + 301, nobody, home):
            print(f"{who}:{s['id']}")
elif check == "restore":   # a broken or lost state.json: the suspension gate.json shows goes on
    setup(); reg("s1"); reg("s2")
    both(91, 10); m.session_stopped("simulated", "s1", T0, home=H)
    folder = m.account_dir("simulated", "default", H)
    for n, harm in enumerate((lambda p: p.write_text("{", "utf-8"), lambda p: p.unlink())):
        was = gate_of()
        harm(folder / "state.json")
        assert flags(m.read_gate("simulated", T0 + 9000, home=H)) == PAUSED
        g = both(None, 10, at=T0 + 100 + n)
        assert g["suspension"] == was["suspension"] and g["windows"] == was["windows"] and flags(g) == PAUSED, g
        assert state_of()["suspension"]["sessions"]["s1"]["project"] == "owner/repo"
    assert len(list(folder.glob("state.json.broken-*"))) == 1 and events().count("suspension.restored") == 2
    assert "state.changed" not in events()[-2:]
    (folder / "gate.json").write_text("{", "utf-8")                  # the other way: made from state.json
    assert flags(m.read_gate("simulated", T0 + 9000, home=H)) == PAUSED
    both(1, 10, at=R1 + 300, sr=R2)
    (folder / "state.json").unlink()                                 # and the sessions left to resume
    g = both(1, 10, at=R1 + 301, sr=R2)
    assert g["state"] == "NORMAL" and g["resume"]["pending"] == ["s1"], g
    c = m.resume_claim("simulated", "default", "w", R1 + 302, nobody, H)
    assert c["sessions"] == [{"id": "s1", "project": "owner/repo", "task": "t1", "lane": "1"}], c
    good = gate_of()
    # With several accounts a session is found through gate.json, whichever state cannot be read.
    home = H / "several"
    setup(home); reg("s1", home); reg("s2", home); one, two = m.account_id("one"), m.account_id("two")
    both(10, 10, account="two", session="s2", home=home)
    both(10, 10, at=T0 + 1, account="one", session="s2", home=home)
    both(91, 10, at=T0 + 2, account="one", session="s1", home=home)
    at_one = m.account_dir("simulated", one, home) / "state.json"
    at_two = m.account_dir("simulated", two, home) / "state.json"
    whole = at_two.read_bytes()
    at_two.write_text('{"schema": 2}', "utf-8")
    assert m.session_gate("s2", T0 + 3, home)["block"] is True
    at_two.write_bytes(whole); at_one.write_text("{", "utf-8")
    assert m.session_gate("s2", T0 + 3, home)["block"] is True
    g = both(None, 10, at=T0 + 4, account="one", session="s1", home=home)
    assert g["suspension"]["sessions"] == {"s1": "stopping", "s2": "stopping"}, g
    assert m.session_stopped("simulated", "s2", T0 + 5, home=home)["suspension"]["sessions"]["s2"] == "stopped"
    both(10, 10, at=T0 + 6, account="two", session="s2", home=home)   # but a session's own reading counts more
    both(None, 10, at=T0 + 20, account="one", session="s1", home=home)
    at_one.write_text("{", "utf-8")
    assert flags(m.session_gate("s2", T0 + 21, home)) == RUNS
    for change in (dict(schema=2), dict(state="X"), dict(block=1), dict(windows={}), dict(suspension={}), dict(resume=[]),
                   dict(account="x"), dict(fresh_until=5), dict(restore={}), dict(suspension={"id": "x", "since": iso(T0), "ready": True, "sessions": {}})):
        (folder / "gate.json").write_text(json.dumps({**good, **change}), "utf-8")
        assert m._read_gate("simulated", "default", H) is None, change
elif check == "gate-reader":   # never an exception for what is missing or cannot be told
    g = m.read_gate("simulated", T0, home=H)
    assert flags(g) == ("DISABLED", False, True) and g["account"] is None and not H.exists(), g
    assert m.read_gate("gemini", T0, home=H)["reason"] == "the usage guard is off"
    setup()
    g = m.read_gate("simulated", T0, session="s1", home=H)
    assert flags(g) == ("UNKNOWN", False, True) and g["reason"] == "Short window: no reading yet; Long window: no reading yet", g
    assert not (H / "usage").exists()
    g = m.read_gate("simulated", T0, account="0" * 12, home=H)
    assert g["state"] == "UNKNOWN" and g["account"] == "0" * 12, g
    for name in ("gemini", "../x", None):
        g = m.read_gate(name, T0, home=H)
        assert flags(g) == ("UNKNOWN", False, True) and "not-supported" in g["reason"], g
    both(91, 10)
    assert flags(m.read_gate("simulated", T0, session="s1", home=H)) == WAITING    # the only account
    both(1, 10, account="two", session="s2")
    g = m.read_gate("simulated", T0, session="s1", home=H)
    assert g["state"] == "UNKNOWN" and g["reason"] == "simulated has 2 accounts and this one is not known", g
    assert flags(m.read_gate("simulated", T0, session="s2", home=H)) == RUNS
    reg("s1"); m.session_stopped("simulated", "s1", T0, account="default", home=H)        # it never published
    assert flags(m.read_gate("simulated", T0, session="s1", home=H)) == WAITING
    home = H / "pending"                                                 # nor when it is left to resume
    setup(home); reg("s1", home); both(91, 10, home=home)
    both(1, 10, account="two", session="s2", home=home)
    m.session_stopped("simulated", "s1", T0, account="default", home=home)
    both(1, 10, at=R1 + 300, sr=R2, home=home)
    assert gate_of(home)["resume"]["pending"] == ["s1"]
    assert flags(m.read_gate("simulated", R1 + 301, session="s1", home=home)) == RUNS
    try:
        m.read_gate("simulated", T0, account="who@example.com", home=H)
    except ValueError as e:
        assert "who" not in str(e)
    else:
        raise AssertionError("a raw account taken for an id")
    folder = m.account_dir("simulated", "default", H)
    (folder / "gate.json").unlink()
    for text in ("{", '{"schema": 2}'):
        (folder / "state.json").write_text(text, "utf-8")
        assert flags(m.read_gate("simulated", T0, account="default", home=H)) == ("UNKNOWN", False, True)
    keys = set(m.read_gate("gemini", T0, home=H))
    assert keys == set(gate_of(account=m.account_id("two"))) and len(keys) == 13, keys
elif check == "scripted":   # the simulated provider from NORMAL to one resume, with no wait
    setup(); reg("s1")
    script = work / "scripted.json"
    rows = [(0, 50, R1), (600, 86, R1), (1200, 88, R1), (1800, 93, R1), (3700, 0, R2), (3960, 1, R2)]
    script.write_text(json.dumps({"readings": [{"measured_at": iso(T0 + t), "session": "s1", "windows": [
        {"id": "short", "used_percent": u, "resets_at": iso(r)},
        {"id": "long", "used_percent": 20, "resets_at": iso(T0 + 600000)}]} for t, u, r in rows]}), "utf-8")
    seen, sent = [], []
    for t in range(0, 4201, 60):
        now = T0 + t
        for reading in m.simulated_readings(script, now):            # the whole script each time: repeats
            m.publish(now=now, home=H, **reading)
        g = m.session_gate("s1", now, H)
        if not seen or g["state"] != seen[-1]:
            seen.append(g["state"])
        if g["block"] and g["suspension"]["sessions"]["s1"] == "stopping" and t >= 1920:
            m.session_stopped("simulated", "s1", now, home=H)
        if g["resume"]:
            c = m.resume_claim("simulated", "default", "w", now, nobody, H)
            sent += [s["id"] for s in c["sessions"] if m.resume_take("simulated", "default", "w", s["id"], now, nobody, H)]
    assert seen == ["NORMAL", "WARNING", "DRAINING", "PAUSED_USAGE", "WAITING_RESET", "NORMAL"], seen
    assert sent == ["s1"] and gate_of()["resume"] is None, sent
    assert len(events()) < 15, events()                              # changes, not one line a reading
elif check == "no-model":   # the module can reach neither a network nor another program
    found = set(re.findall(r"(?m)^\s*(?:import|from) (\w+)", open(path, encoding="utf-8").read()))
    assert found == {"contextlib", "contextvars", "datetime", "hashlib", "importlib", "json", "math", "pathlib",
                     "re", "sys", "time"}, found
elif check in ("fixtures", "fixtures-write"):   # tests/fixtures/usage: what the other components read
    fix = pathlib.Path(args[0])
    def fixture(name):
        return (fix / name).read_bytes().replace(b"\r\n", b"\n")
    def message(name, now=T0, home=H, **kw):
        msg = {**json.loads(fixture(f"readings/{name}.json")), **kw}
        return m.publish_message(json.dumps(msg), now, home)
    def claude(used, week, at=T0, until=R1, home=H):
        rows = [{"kind": k, "percentUsed": u, "resetsAt": iso(r)}
                for k, u, r in (("five_hour", used, until), ("seven_day", week, T0 + 259200)) if u is not None]
        m.publish("claude", "usage", iso(at), {"rateLimits": rows}, at, session="session-a", home=home)
    def make(name, home):   # the steps that lead to each state
        put(fixture("config/default.json" if name == "DISABLED" else "config/90-95.json"), home)
        reg("session-a", home, provider=None); reg("session-b", home, provider=None, lane="2")
        if name in ("DISABLED", "NORMAL"):
            message("usage", home=home); message("get-usage", home=home)
        elif name in ("WARNING", "DRAINING"):
            claude(85 if name == "WARNING" else 88, 23, home=home)
        elif name == "UNKNOWN":
            claude(41, None, home=home)
        else:
            claude(91, 23, home=home)
            m.session_stopped("claude", "session-a", T0 + 10, home=home)
            if name != "PAUSED_USAGE":
                m.session_stopped("claude", "session-b", T0 + 20, home=home)
            if name == "RESUME_PENDING":
                claude(1, 23, at=R1 + 300, until=R2, home=home)
                c = m.resume_claim("claude", "default", "watcher-a", R1 + 301, nobody, home)
                assert m.resume_take("claude", "default", "watcher-a", c["sessions"][0]["id"], R1 + 302, nobody, home)
    for name in m.STATES + ("RESUME_PENDING",):
        home, folder = H / name, fix / "states" / name
        make(name, home)
        for file in ("state.json", "gate.json"):
            made = (m.account_dir("claude", "default", home) / file).read_bytes()
            if check == "fixtures-write":
                folder.mkdir(parents=True, exist_ok=True); (folder / file).write_bytes(made)
            assert made == fixture(f"states/{name}/{file}"), f"states/{name}/{file} is not what the code writes: {made.decode()}"
        # And read: put in place of what was made, they give the same gate and go on from there.
        gate = json.loads(fixture(f"states/{name}/gate.json"))
        at = m.parse_time(gate["updated_at"])
        assert gate["state"] == ("NORMAL" if name == "RESUME_PENDING" else name)
        assert m.read_gate("claude", at, home=home) == gate == m._gate(m.CLAUDE, state_of(home, provider="claude"))
    assert sorted(p.name for p in (fix / "states").iterdir()) == sorted(m.STATES + ("RESUME_PENDING",))
    # Settings.
    def load(name):
        put(fixture(f"config/{name}.json"), H / name)
        return m.load_config(H / name)
    assert load("default") == m.load_config(H / "nowhere")
    for name, limits in (("80-100", (80, 100)), ("90-95", (90, 95))):
        c = load(name)
        assert c["enabled"] and c["limits"] == {"claude": dict(zip(("five_hour", "seven_day"), limits))}, c
        own = json.loads(fixture(f"config/{name}.json"))["usage_guard"]
        m.set_config({f"usage_guard.{k}": v for k, v in own.items()}, T0, H / "w" / name)
        assert m.config_path(H / "w" / name).read_bytes() == fixture(f"config/{name}.json"), name
    assert load("other-provider")["limits"] == {"simulated": {"short": 80, "long": 90}}
    assert load("unknown-fields") == m.load_config(H / "90-95")
    for value in (85, 95):
        m.set_config({"usage_guard.weekly_limit": value}, T0, H / "unknown-fields")
    assert m.config_path(H / "unknown-fields").read_bytes() == fixture("config/unknown-fields.json")
    # Messages.
    home = H / "messages"
    assert message("usage", home=home)["kept"] == ["five_hour", "seven_day"]
    assert message("get-usage", home=home)["kept"] == ["five_hour", "seven_day", "label:Weekly · Model X"]
    r = message("with-account", home=home)
    assert r["account"] == m.account_id("example-account") == "49ef96505961" and m.session_account("claude", "session-c", home) == r["account"]
    r = message("other-provider", home=home)
    assert r["kept"] == ["short", "long"] and r["gate"]["provider"] == "simulated"
    assert {p.stem for p in (fix / "readings").iterdir()} == {"usage", "get-usage", "with-account", "other-provider"}
elif check == "typed-settings":   # config show|set and usage-guard set|enable|disable
    def say(*words, ex=0, now=T0, home=H):
        name, *rest = words[1:] if words[0] == "usage-guard" else words
        code, text = m.people(name, rest, now, nobody, home)
        assert code == ex, (words, code, text)
        assert "Traceback" not in text and (ex == 0 or "\n" not in text), text
        return text.split("\n")
    def kept(home=H):
        return json.loads(m.config_path(home).read_text("utf-8"))["usage_guard"]
    unread = "GUARD on, but claude has no fresh reading: no limit is enforced now"
    fields = lambda lines: dict(x.strip().split(" = ") for x in lines if " = " in x)
    out = say("config", "show")
    assert "(no such file: the defaults)" in out[0] and out[-1].startswith("GUARD unset: "), out
    f = fields(out)
    assert f["usage_guard.enabled"] == "false  (default)" and f["usage_guard.warning_margin"] == "5  (default)", f
    assert f["usage_guard.five_hour_limit"] == f["usage_guard.weekly_limit"] == "none  (not set: no limit)", f
    assert len(f) == 8 and not H.exists(), f
    # The guard is not turned on by config set, nor by removing a limit; the first limit set does it.
    out = say("config", "set", "usage_guard.five_hour_limit", "90")
    assert kept() == {"five_hour_limit": 90} and out[-1].startswith("GUARD unset: nobody has turned it on; "), out
    assert fields(out)["usage_guard.five_hour_limit"] == "90  (set)", out
    out = say("usage-guard", "set", "--weekly", "none")
    assert kept() == {"five_hour_limit": 90} and out[-1].startswith("GUARD unset"), out
    out = say("usage-guard", "set", "--weekly", "95")
    assert kept() == {"five_hour_limit": 90, "enabled": True, "weekly_limit": 95} and out[-1] == unread, out
    assert fields(out)["usage_guard.enabled"] == "true  (set)", out
    say("usage-guard", "set", "--weekly", "85")
    assert kept()["weekly_limit"] == 85 and kept()["five_hour_limit"] == 90
    say("usage-guard", "set", "--5h", "80", "--weekly", "100")
    assert kept() == {"five_hour_limit": 80, "enabled": True, "weekly_limit": 100}
    # After an explicit disable the limits change and it stays off.
    out = say("usage-guard", "disable")
    assert out[-1].startswith("GUARD off: ") and kept()["enabled"] is False and kept()["five_hour_limit"] == 80, out
    out = say("usage-guard", "set", "--5h", "70.5")
    assert out[-1].startswith("GUARD off: no limit is applied; ") and "enable" in out[-1], out
    assert kept() == {"five_hour_limit": 70.5, "enabled": False, "weekly_limit": 100}
    assert say("usage-guard", "enable")[-1] == unread and kept()["enabled"] is True
    out = say("usage-guard", "set", "--5h", "none", "--weekly", "none")
    assert kept() == {"enabled": True}, kept()
    assert out[-1] == ("GUARD on: nothing is limited yet; `lipok.py usage-guard set --5h PERCENT --weekly PERCENT` "
                       "sets the limits"), out
    assert say("config", "set", "usage_guard.enabled", "false")[-1].startswith("GUARD off")
    assert say("usage-guard", "enable", home=H / "bare")[-1].startswith("GUARD on: nothing is limited yet")
    # Another provider's windows; several changes at once, all or none; unknown fields and their order.
    text = ('{"z": [1], "usage_guard": {"later": 1, "enabled": true, "weekly_limit": 95, "providers": '
            '{"gemini": {"note": 1}, "openai": {"limits": {"day": 5}}}}}')
    put(text)
    out = say("usage-guard", "set", "--provider", "simulated", "--long", "70")
    want = json.loads(text)
    want["usage_guard"]["providers"]["simulated"] = {"limits": {"long": 70}}
    assert json.dumps(json.loads(m.config_path(H).read_bytes())) == json.dumps(want)
    assert "not supported, its settings do nothing: provider gemini (no adapter for gemini)" in out, out
    assert any("provider openai" in x for x in out) and "not a setting, does nothing: usage_guard.later" in out, out
    assert fields(out)["usage_guard.providers.simulated.limits.long"] == "70  (set)", out
    assert fields(out)["usage_guard.providers.openai.limits.day"] == "5  (set)", out
    say("config", "set", "usage_guard.providers.openai.limits.day", "none", "usage_guard.providers.simulated.limits.long", "none",
        "usage_guard.weekly_limit", "none")
    assert "nothing is limited" in say("config", "show")[-1]
    say("config", "set", "usage_guard.warning_margin", "1", "usage_guard.stop_new_agents_margin", "0.5")
    assert (kept()["warning_margin"], kept()["stop_new_agents_margin"]) == (1, 0.5)
    put(guard(enabled=True, providers={"openai": {"limits": {"day": 5}}}))   # a limit nobody applies is none
    assert say("config", "show")[-1].startswith("GUARD on: nothing is limited yet")
    # What is refused leaves the file as it was, in one line.
    put(text)
    for words, ex, part in (
            (("config", "set", "usage_guard.weekly_limit", "0"), 4, "bad-value: usage_guard.weekly_limit must be a number from 1 to 100"),
            (("config", "set", "usage_guard.weekly_limit", "ninety"), 4, 'from 1 to 100; given: "ninety"; nothing was changed'),
            (("config", "set", "usage_guard.weekly_limit", "[" * 5000), 4, "from 1 to 100"),
            (("config", "set", "usage_guard.weekly_limit", "NaN"), 4, "from 1 to 100"),
            (("config", "set", "usage_guard.enabled", "none"), 4, "must be true or false"),
            (("config", "set", "usage_guard.enabled", "1"), 4, "must be true or false"),
            (("config", "set", "usage_guard.warning_margin", "1"), 4,
             "stop_new_agents_margin (2, the default) must not be above warning_margin (1)"),
            (("config", "set", "usage_guard.auto_resume", "false", "usage_guard.weekly_limit", "101"), 4, "bad-value"),
            (("config", "set", "other.thing", "1"), 4, "bad-setting: no setting other.thing; nothing was changed. After usage_guard."),
            (("config", "set", "a\x1bb\n", "1"), 4, "bad-setting: 'no setting a\\x1bb\\n'; nothing"),
            (("config", "set", "usage_guard.providers.simulated.limits.day", "5"), 4, "simulated has the windows short, long"),
            (("config", "set", "usage_guard.providers.nobody.limits.day", "5"), 4, "not-supported"),
            (("config", "set", "usage_guard.weekly_limit"), 2, "USAGE config show | config set"),
            (("config", "set", "usage_guard.weekly_limit", "9", "usage_guard.weekly_limit", "8"), 2, "given twice"),
            (("config", "set"), 2, "USAGE"), (("config",), 2, "USAGE"), (("config", "show", "x"), 2, "USAGE"),
            (("config", "get", "usage_guard.enabled", "1"), 2, "USAGE"),
            (("usage-guard", "set", "--5h", "101"), 4, "usage_guard.five_hour_limit must be a number from 1 to 100"),
            (("usage-guard", "set", "--weekly", "50", "--5h", "90%"), 4, "from 1 to 100"),
            (("usage-guard", "set"), 2, "the windows of claude are --5h, --weekly"),
            (("usage-guard", "set", "--five_hour", "9"), 2, "--5h, --weekly"),
            (("usage-guard", "set", "--5h"), 2, "each option needs a value"),
            (("usage-guard", "set", "--5h", "9", "--5h", "8"), 2, "given twice"),
            (("usage-guard", "set", "--provider", "simulated"), 2, "--short, --long"),
            (("usage-guard", "set", "--provider", "simulated", "--5h", "9"), 2, "--short, --long"),
            (("usage-guard", "set", "--provider", "nobody", "--5h", "9"), 4, "not-supported: no adapter for nobody"),
            (("usage-guard", "enable", "now"), 2, "USAGE usage-guard enable"),
            (("usage-guard", "disable", "now"), 2, "USAGE usage-guard disable"),
            (("usage-guard", "status", "now"), 2, "USAGE usage-guard status [--json]"),
            (("usage-guard", "resume", "a", "b"), 2, "USAGE usage-guard resume")):
        out = say(*words, ex=ex)
        assert len(out) == 1 and part in out[0], (words, out)
        assert out[0].startswith({4: "REFUSED ", 2: "USAGE "}[ex]), out
        assert m.config_path(H).read_text("utf-8") == text, words
    # A file that cannot be used: an error that names it, kept as it is, never "off".
    for text in ("{", "[]", '{"usage_guard": []}', '{"usage_guard": null}', guard(warning_margin=-1)):
        put(text)
        for words in (("config", "show"), ("usage-guard", "enable"), ("usage-guard", "set", "--5h", "90")):
            out = say(*words, ex=4 if "margin" in text and words[0] != "config" else 1)
            assert out[0].startswith(("ERROR ", "REFUSED bad-value: usage_guard.warning_margin")), out
            assert "TypeError" not in out[0] and (out[0][:3] == "REF" or m.config_path(H).as_posix() in out[0]), out
            assert m.config_path(H).read_text("utf-8") == text
    put(guard(enabled=True, five_hour_limit=None))                   # a null where a limit was is removed too
    assert say("usage-guard", "set", "--5h", "none")[-1].startswith("GUARD on") and kept() == {"enabled": True}
    put(guard(enabled=True, weekly_limit=150))                       # but a command can mend a bad value
    assert say("usage-guard", "set", "--weekly", "95")[-1] == unread
    # A limit on one window that has no reading, and config show; with a fresh reading of each, all is on.
    home = H / "read"
    setup(home); pub(5, home=home)
    assert say("config", "show", home=home)[-1] == "GUARD on, but simulated has no fresh reading of Long window: not enforced now"
    both(5, 5, home=home)
    assert say("config", "show", home=home)[-1] == say("usage-guard", "enable", home=home)[-1] == "GUARD on"
    both(5, 5, home=home, account="old", at=T0 - 5000)               # another account's old reading takes nothing away
    assert say("config", "show", home=home)[-1] == "GUARD on"
    assert say("config", "show", home=home, now=T0 + 901)[-1] == unread.replace("claude", "simulated")
    # A failure after the write says what was written.
    home = H / "file"; home.mkdir(); (home / "usage").mkdir()
    def broken(*a):
        raise NotADirectoryError("usage")
    for name in ("all_accounts", "_read_settings"):
        real = getattr(m, name); setattr(m, name, broken)
        out = say("usage-guard", "set", "--5h", "90", ex=1, home=home)
        setattr(m, name, real)
        assert out[0].startswith("ERROR these settings are written and in force: usage_guard.enabled = true, "
                                 "usage_guard.five_hour_limit = 90; but what follows") and "NotADirectoryError" in out[0], out
        assert kept(home) == {"enabled": True, "five_hour_limit": 90}
        m.config_path(home).unlink()
    # turn_on is decided under the settings' lock, not before it.
    home, real = H / "turn", m._read_config
    put(guard(enabled=False), home)
    assert m.set_config({"usage_guard.weekly_limit": 90}, T0, home, turn_on=True)[1]["enabled"] is False
    seen, lock = [], m.lipok_state.file_lock
    def spy(path, timeout=30):
        seen.append((path.name, timeout)); return lock(path, timeout)
    m.lipok_state.file_lock = spy
    say("usage-guard", "enable", home=home)
    m.set_config({}, T0, home)
    m.lipok_state.file_lock = lock
    assert seen == [("config.json", 10), ("config.json", 30)], seen
elif check == "typed-effects":   # what a change does to accounts is said, and what it left
    def say(name, *words, ex=0, now=T0, home=H):
        code, text = m.people(name, list(words), now, nobody, home)
        assert code == ex, (code, text)
        return text
    setup(); reg("s1"); reg("s2"); both(85, 10, session="s1"); both(10, 10, account="two")
    out = say("set", "--provider", "simulated", "--short", "85")
    assert "simulated/default: suspended now\n" in out and "simulated/default: WARNING -> PAUSED_USAGE: Short window: reached the limit, resets " in out, out
    assert "\n  Short window: 85% used, limit 85%; read less than a minute ago; " in out, out
    assert "simulated/" + m.account_id("two") + ":" not in out and "two" not in out, out     # nothing changed there
    assert "still suspended" not in out, out                          # said once
    m.session_stopped("simulated", "s1", T0, account="default", home=H)
    out = say("disable")
    assert "simulated/default: its suspension has ended\n  waits to be resumed: session s1 (" in out, out
    assert m._WHO_RESUMES in out and "WAITING_RESET -> DISABLED" in out and out.endswith("turns it on"), out
    out = say("enable")
    assert "simulated/default: suspended now" in out and "to be resumed" not in out, out
    # Raising the limit ends it too, and a lane paused by hand is marked; without auto-resume a
    # confirmed reset is ready.
    real, nobody = nobody, lambda rec: True
    out = say("set", "--provider", "simulated", "--short", "90")
    assert "its suspension has ended\n  waits to be resumed: session s1 (" in out and "is paused by hand" in out, out
    assert "no stopped session is left to resume" in out and m._WHO_RESUMES not in out, out
    nobody = real
    say("set", "--provider", "simulated", "--short", "85")
    say("config", "set", "usage_guard.auto_resume", "false", "usage_guard.resume_delay_minutes", "60")
    both(1, 10, at=R1 + 300, sr=R2)
    out = say("config", "set", "usage_guard.resume_delay_minutes", "5", now=R1 + 300)
    assert "simulated/default: its reset is confirmed; `lipok.py usage-guard resume simulated/default` ends" in out, out
    # A limit raised with no fresh reading ends nothing: that is said, with the way out.
    far = H / "far"
    setup(far); both(91, 10, home=far)
    out = say("set", "--provider", "simulated", "--short", "95", home=far, now=T0 + 1800)
    assert "simulated/default: still suspended: " in out and "`lipok.py usage-guard resume simulated/default`" in out, out
    assert "still suspended" not in say("set", "--provider", "simulated", "--short", "96", home=far)
    # What it was at, and the limit of then, never read as those of now: not in the change that left it
    # suspended, not in one that touches no limit, not after a stop report.
    old = H / "old"
    setup(old); reg("s1", old); both(91, 10, session="s1", home=old)
    def told(out, used=91, limit=98, ago="2 h 0 min"):
        assert "% used" not in out and "limit 90%" not in out, out
        assert f"the last reading is too old; it was {used}% {ago} ago); limit {limit}%; " in out, out
    out = say("set", "--provider", "simulated", "--short", "98", home=old, now=T0 + 7200)
    told(out.replace("too old", "x").replace("its reset time has passed and no newer reading has come", "the last reading is too old"))
    assert "still suspended: Short window: reached the limit it had then, raised or removed since, " in out, out
    later = H / "later"
    setup(later); reg("s1", later); both(91, 10, sr=R2, session="s1", home=later)
    for t, change in ((1800, lambda: say("set", "--provider", "simulated", "--short", "98", home=later, now=T0 + 1800)),
                      (3600, lambda: say("config", "set", "usage_guard.warning_margin", "4", home=later, now=T0 + 3600)),
                      (5400, lambda: say("enable", home=later, now=T0 + 5400)),
                      (7200, lambda: m.session_stopped("simulated", "s1", T0 + 7200, home=later) and "")):
        out = change()
        ago = m._span(t)
        if out:
            told(out, ago=ago)
        else:
            assert "91% used, limit 90%" in gate_of(later)["reason"]      # the machine's reason is as it was
        text, line = say("status", home=later, now=T0 + t), say("status", "--json", home=later, now=T0 + t)
        told(text, ago=ago)
        a = json.loads(line)["accounts"][0]
        assert a["judged_at"] == iso(T0 + t) and "%" not in a["reason"] and a["suspension"]["windows"] == ["short"], a
        w = a["windows"][0]
        assert (w["used_percent"], w["last"]["measured_at"], w["limit"]) == (None, iso(T0), 98), w
    assert "waits for a reading of Short window: the last reading is too old" in a["reason"], a
    text = say("status", home=later, now=T0 + 7200)
    assert text.endswith("GUARD on, but simulated has no fresh reading: no limit is enforced now, only the suspension in force holds"), text
    out = say("resume", home=later, now=T0 + 7200)
    told(out)
    assert "simulated has no fresh reading, so nothing that could resume them seems to be at work: tell each one" in out, out
    out = say("set", "--provider", "simulated", "--short", "none", home=old, now=T0 + 7300)
    assert "it was 91% 2 h 1 min ago); no limit; " in out, out        # the window that suspended it, without its limit
    # Near a limit the figure has the age of its reading too, however new the judgement is.
    near = H / "near"
    setup(near); both(86, 10, home=near)
    out = say("set", "--provider", "simulated", "--short", "88", home=near, now=T0 + 600)
    assert ("simulated/default: WARNING -> DRAINING: Short window: so near its limit that no new work should start\n"
            "  Short window: 86% used, limit 88%; read 10 min ago; ") in out, out
    text = say("status", home=near, now=T0 + 600)
    assert "DRAINING, as judged less than a minute ago: Short window: so near" in text and text.count("86%") == 1, text
    setup(near, short=99)
    assert "DRAINING, as judged less than a minute ago: near a limit when it was judged\n" in say("status", home=near, now=T0 + 600)
    # An account that could not be judged is named, and the settings are changed.
    folder = m.account_dir("simulated", "default", H)
    text = (folder / "state.json").read_text("utf-8")
    (folder / "state.json").write_text('{"schema": 2}', "utf-8")
    out = say("disable")
    assert "NOT APPLIED YET to simulated/default: newer-schema" in out and out.endswith("turns it on"), out
    assert m.load_config(H)["enabled"] is False
    (folder / "state.json").write_text(text, "utf-8")
    # So it is still suspended although the guard is off: status says so, and disable typed again ends it.
    v = m.overview(T0, nobody, H)
    assert [a["left"] for a in v["accounts"]] == [False, True], v     # the hash sorts before "default"
    assert "still suspended although the guard is not on" in say("status")
    assert "its suspension has ended" in say("disable") and "still suspended" not in say("status")
    # An account of a provider without an adapter can never be judged.
    m.account_dir("gemini", "default", H).mkdir(parents=True)
    out = say("disable")
    assert "NOT APPLIED to gemini/default: not-supported: no adapter for gemini\n" in out, out
elif check == "typed-status":
    def tree(folder):
        return {p.relative_to(folder).as_posix(): (p.stat().st_mtime_ns, p.is_file() and p.read_bytes())
                for p in folder.rglob("*")} if folder.exists() else None
    def status(now=T0, home=H, paused=nobody):
        before = tree(home)
        code, text = m.people("status", [], now, paused, home)
        code2, line = m.people("status", ["--json"], now, paused, home)
        assert (code, code2) == (0, 0) and "\n" not in line and line.isascii(), (text, line)
        assert tree(home) == before, "status wrote"
        v = json.loads(line)
        assert v.pop("ok") is True and v == json.loads(json.dumps(m.overview(now, paused, home)))
        return text, v
    text, v = status()
    assert v["guard"] == "unset" and v["settings"]["enabled"] is False and v["problem"] is None, v
    assert [(a["provider"], a["account"], a["state"]) for a in v["accounts"]] == [("claude", None, "DISABLED")], v
    assert "5-hour limit: no reading yet; no limit" in text and text.split("\n")[-1].startswith("GUARD unset"), text
    put(guard(enabled=True, five_hour_limit=90, weekly_limit=95, later=1,
              providers={"gemini": {}, "simulated": {"limits": {"short": 90}}}))
    text, v = status()
    assert [(a["provider"], a["account"], a["state"]) for a in v["accounts"]] == [
        ("claude", None, "UNKNOWN"), ("simulated", None, "UNKNOWN")], v
    assert v["unsupported"] == [["gemini", "no adapter for gemini"]] and v["unused"] == ["usage_guard.later"], v
    assert "provider gemini" in text and "does nothing: usage_guard.later" in text, text
    # Fresh, then stale, then past the reset: the figure is the use now only while it is fresh.
    setup(auto_resume=False); reg("s1", lane="7"); reg("s2"); both(41, 10, account="who@example.com", session="s1")
    account = "simulated/" + m.account_id("who@example.com")
    text, v = status(T0 + 180)
    assert (f"\n{account}: NORMAL, as judged 3 min ago: every limited window is below its limit\n"
            f"  Short window: 41% used, limit 90%; read 3 min ago; resets {iso(R1)}, in 57 min\n") in text, text
    assert "auto-resume: off" in text and "who@" not in text + json.dumps(v), text
    row = v["accounts"][0]
    assert [(w["id"], w["status"], w["used_percent"], w["limit"]) for w in row["windows"]] == [
        ("short", "fresh", 41, 90), ("long", "fresh", 10, 95)] and row["judged_at"] == iso(T0), row
    text, v = status(T0 + 1800)
    assert ("Short window: not known now (the last reading is too old; it was 41% 30 min ago); limit 90%; "
            f"resets {iso(R1)}, in 30 min") in text and "UNKNOWN" in text and "41% used" not in text, text
    w = v["accounts"][0]["windows"][0]
    assert (w["status"], w["used_percent"], w["last"]["used_percent"]) == ("stale", None, 41), w
    text, _ = status(R1 + 90000)
    assert ("its reset time has passed and no newer reading has come; it was 41% 1 d 2 h ago); limit 90%; "
            f"its reset time was {iso(R1)}") in text and "41% used" not in text, text
    # Suspended: the sessions; a pause by hand; then no reading since the reset, and the way out.
    both(1, 10, at=T0 + 60, account="other", session="s2")
    both(91, 10, at=T0 + 60, account="who@example.com", session="s1")
    ids = lambda v: {(s["id"], s["status"], s["note"], s["lane"]) for a in v["accounts"] for s in a["sessions"]}
    text, v = status(T0 + 60)
    assert ids(v) == {("s1", "stopping", None, "7")} and "still stopping: session s1 (owner/repo, task t1, lane 7)" in text, text
    a = m.account_id("who@example.com")
    m.session_stopped("simulated", "s1", T0 + 70, home=H)
    text, v = status(T0 + 80)
    row = next(x for x in v["accounts"] if x["account"] == a)
    assert ids(v) == {("s1", "stopped", None, "7")} and row["by_hand"] is None and not row["left"], row
    assert f"  suspended since {iso(T0 + 60)}\n" in text and "resume simulated" not in text, text
    text, v = status(T0 + 80, paused=lambda rec: True)
    assert not any(x["outdated"] for x in v["accounts"]) and all(x["limits_known"] for x in v["accounts"]), v
    assert ids(v) == {("s1", "stopped", "paused", "7")} and "paused by hand: the guard does not resume it" in text, text
    text, v = status(R1 + 7200)
    row = next(x for x in v["accounts"] if x["account"] == a)
    assert f"no reading that could confirm the reset has come since {iso(R1 + 300)}" in row["by_hand"], row
    by_hand = lambda now, home=H, account=a: next(
        x["by_hand"] for x in status(now, home)[1]["accounts"] if x["account"] == account)
    assert by_hand(R1 + 299) is None and by_hand(R1 + 300)
    assert f"To end the suspension by hand: `lipok.py usage-guard resume {account}`" in text, text
    assert f"{account}: WAITING_RESET, as judged 2 h 58 min ago: " in text, text
    both(1, 10, at=R1 + 100, sr=R2, account="who@example.com")          # one came, inside the delay
    assert by_hand(R1 + 100) is None and "since " + iso(R1 + 300) in by_hand(R1 + 300)   # and none after it
    both(1, 10, at=R1 + 400, sr=R2, account="who@example.com")
    assert "its reset is confirmed, and it does not resume by itself" in status(R1 + 400)[0]
    kept = m.config_path(H).read_text("utf-8")                           # nor is it named when refused
    put(guard(enabled=True, providers={"simulated": {"limits": {"shrot": 50}}}))
    assert by_hand(R1 + 400) is None
    put(kept)
    m.resume("simulated", a, R1 + 401, H)
    text, v = status(R1 + 402)
    assert ids(v) == {("s1", "waiting", None, "7")} and "waits to be resumed: session s1" in text, text
    assert f"its last suspension ended {iso(R1 + 401)} (by: manual)" in text and "suspended since" not in text, text
    for held, note in ((True, "paused"), (None, "unreadable")):
        assert ids(status(R1 + 402, paused=lambda rec: held)[1]) == {("s1", "waiting", note, "7")}
    reg("s1", ended=iso(R1 + 402))
    assert ids(status(R1 + 403)[1]) == {("s1", "waiting", "ended", "1")}
    # An unknown reset time cannot be confirmed.
    home = H / "no-reset"
    setup(home); both(91, 10, sr=None, home=home)
    assert by_hand(T0, home, "default") is None                          # a resume would be refused now
    assert m.people("resume", [], T0, nobody, home)[1].startswith("REFUSED over-limit: Short window: 91% used, limit 90%; read ")
    assert "its reset time is not known yet" in by_hand(T0 + 3600, home, "default")
    # A reset confirmed, but another limited window is not read any more; and one whose limit went.
    other = H / "other"
    setup(other); both(91, 10, home=other); pub(1, at=R1 + 300, resets=R2, home=other)
    assert "Long window: the last reading is too old, and the suspension waits for one" in by_hand(R1 + 301, other, "default")
    both(91, 10, at=R2 + 400, sr=R2 + 18000, home=other)
    config_to(R2 + 9000, other, short=95)
    assert by_hand(R2 + 9000, other, "default").startswith("Short window: the last reading is too old")
    # Its limit removed or raised by an edit, with nothing read since.
    other = H / "removed"
    setup(other, long=None); both(91, None, home=other); setup(other, short=None, long=None)
    text, v = status(R1 + 30000, other)
    assert "Short window: the limit was raised or removed since" in text and "usage-guard resume simulated/default" in text, text
    setup(other, short=99, long=None)
    assert "Short window: the limit was raised or removed since" in by_hand(T0 + 60, other, "default")
    # A stopped session that was heard later on another account: said, with the way out, at once.
    other = H / "moved"
    setup(other); reg("s1", other); reg("s2", other)
    for s in ("s1", "s2"):
        both(91, 10, session=s, home=other); m.session_stopped("simulated", s, T0 + 1, home=other)
    here = lambda v: next(a for a in v["accounts"] if a["account"] == "default")
    both(5, 10, at=T0 + 1, now=T0 + 1, session="s1", account="new", home=other)
    assert [s["on"] for s in here(status(T0 + 1, other)[1])["sessions"]] == [None, None]   # not later than its stop
    both(5, 10, at=T0 + 60, session="s1", account="new", home=other)
    new, (text, v) = m.account_id("new"), status(T0 + 60, other)
    a = here(v)
    assert {(s["id"], s["status"], s["on"], s["note"]) for s in a["sessions"]} == {("s1", "stopped", new, None), ("s2", "stopped", None, None)}, a
    assert f"session s1 (owner/repo, task t1, lane 1); last heard later, on simulated/{new}\n" in text and "worked" not in text, text
    assert a["by_hand_from"] == iso(T0 + 601) and "last heard on another account" in a["by_hand"], a
    assert f"`lipok.py usage-guard resume simulated/default`, from {iso(T0 + 601)} on: before that" in text, text
    say = lambda now: m.people("resume", [], now, nobody, other)
    code, text = say(T0 + 600)
    assert code == 4 and "91% used, limit 90%; read 10 min ago; " in text and "Raise the limit" not in text, text
    assert f"Stopped here and last heard on another account: 1; for them type this again from {iso(T0 + 601)}" in text, text
    assert "Raise" not in text and text.endswith("also frees those last heard on this account: 1; for them raise the limit, or disable the guard"), text
    text = m.people("resume", [], T0 + 600, lambda rec: True, other)[1]   # as status: a paused one is not freed
    assert "Raise the limit, or disable the guard; after a switch" in text and "for them" not in text, text
    a = here(status(T0 + 601, other)[1])
    assert a["by_hand"] and a["by_hand_from"] is None, a
    a = here(status(T0 + 601, other, paused=lambda rec: True)[1])    # nobody whom it would free
    assert a["by_hand"] is None and {s["note"] for s in a["sessions"]} == {"paused"}, a
    a = here(status(T0 + 601, other, paused=lambda rec: None)[1])
    assert a["by_hand"] is None and {s["note"] for s in a["sessions"]} == {"unreadable"}, a
    reg("s1", other, ended=iso(T0 + 602)); a = here(status(T0 + 602, other)[1]); reg("s1", other)
    assert a["by_hand"] is None and {s["note"] for s in a["sessions"]} == {"ended", None}, a
    both(92, 10, at=T0 + 605, session="s1", account="new", home=other)
    a = here(status(T0 + 605, other)[1])                             # there it would only wait
    assert a["by_hand"] is None and {s["note"] for s in a["sessions"]} == {"blocked", None}, a
    both(5, 10, at=R1 + 400, sr=R2, session="s1", account="new", home=other)
    code, text = say(R1 + 401)
    assert code == 0 and "waits to be resumed: session s1 " in text and f"last heard later, on simulated/{new}" in text, text
    ready = H / "moved-ready"                                        # the true reason goes first
    setup(ready, auto_resume=False); reg("s1", ready); both(91, 10, session="s1", home=ready)
    m.session_stopped("simulated", "s1", T0 + 1, home=ready); both(5, 10, at=T0 + 60, session="s1", account="new", home=ready)
    both(3, 10, at=R1 + 400, sr=R2, home=ready)
    assert here(status(R1 + 410, ready)[1])["by_hand"] == "its reset is confirmed, and it does not resume by itself"
    # A publish there is no work; a model turn after the end of the suspension is.
    notes = lambda now: {s["id"]: s["note"] for s in here(status(now, other)[1])["sessions"]}
    both(5, 10, at=R1 + 500, sr=R2, session="s1", account="new", home=other); assert notes(R1 + 500)["s1"] is None
    both(5, 10, at=R1 + 600, sr=R2, session="s1", account="new", home=other, worked_at=iso(R1 + 401)); assert notes(R1 + 600)["s1"] is None
    both(5, 10, at=R1 + 700, sr=R2, session="s1", account="new", home=other, worked_at=iso(R1 + 402)); assert notes(R1 + 700)["s1"] == "worked"
    # The settings changed by an edit of the file.
    other = H / "limit"
    setup(other, short=None, long=None); both(60, 10, home=other); setup(other, short=50)
    assert "NORMAL" in status(T0, other)[0] and status(T0, other)[1]["accounts"][0]["outdated"]
    assert status(T0 + 7200, other)[1]["accounts"][0]["outdated"]         # judged as of then, not as of now
    setup(other, short=90); assert not status(T0, other)[1]["accounts"][0]["outdated"]
    for before, after, state in (                                        # from UNKNOWN and to UNKNOWN too
            ({}, {"enabled": False}, "UNKNOWN"), ({"warning_margin": -1}, {}, "UNKNOWN"),
            ({"long": None}, {}, "NORMAL"), ({"warning_margin": -1, "long": 95}, {"short": 95}, "UNKNOWN")):
        other = H / f"unknown-{before}-{after}".translate({ord(c): "_" for c in "{}': ,"})
        setup(other, **before); pub(20, home=other); setup(other, **after)
        a0 = status(T0, other)[1]["accounts"][0]
        assert a0["outdated"] and a0["state"] == state, (before, after, a0)
        setup(other, **before); assert not status(T0, other)[1]["accounts"][0]["outdated"]
    # A claim moves the time of the last write, not that of the judgement.
    other = H / "claimed"
    setup(other); reg("s1", other); both(91, 10, home=other)
    m.session_stopped("simulated", "s1", T0, home=other)
    both(1, 10, at=R1 + 300, sr=R2, home=other)
    assert m.resume_claim("simulated", "default", "w", R1 + 2000, nobody, other)
    assert not status(R1 + 2000, other)[1]["accounts"][0]["outdated"]
    other = H / "edited"
    setup(other); both(10, 10, home=other); setup(other, enabled=False)
    text, v = status(T0, other)
    assert v["accounts"][0]["outdated"] and "the settings changed since then" in text and v["accounts"][0]["state"] == "NORMAL"
    setup(other); assert not status(T0, other)[1]["accounts"][0]["outdated"]
    assert not status(T0 + 7200, other)[1]["accounts"][0]["outdated"]    # aged: UNKNOWN, not DISABLED
    for at in (T0, T0 + 7200):                                           # with a fresh reading, and with none
        config_to(at, other, enabled=False); setup(other)
        assert status(at, other)[1]["accounts"][0]["outdated"], at
    # The settings removed or unusable while an account is suspended; its state file broken.
    m.config_path(home).unlink()
    text, v = status(T0, home)
    assert v["guard"] == "unset" and v["accounts"][0]["left"] and "usage-guard resume simulated/default" in text, text
    for bad in ("{", guard(enabled=True, weekly_limit=0)):
        put(bad, home)
        text, v = status(T0, home)
        assert v["guard"] == "unusable" and v["settings"] is None and v["problem"] and "cannot be used: " in text, text
        assert v["accounts"][0]["state"] == "WAITING_RESET" and not v["accounts"][0]["left"], v
        assert not v["accounts"][0]["limits_known"] and "limit not known, the settings cannot be used" in text, text
        assert v["accounts"][0]["by_hand"] is None and "no limit" not in text.replace("no limit is", "").replace("no new limit", ""), text
        assert "goes on while the settings cannot be used: correct them first" in text, text
        assert "raised or removed" not in text and "auto-resume" not in text and text.split("\n")[-1].startswith("GUARD unusable"), text
    put(guard(enabled=True, providers={"simulated": {"limits": {"shrot": 50}}}), home)
    text, v = status(T0 + 7200, home)
    assert "simulated has the windows short, long" in text and v["broken"] == ["simulated"], text
    assert not v["accounts"][0]["limits_known"] and v["accounts"][0]["by_hand"] is None, v
    assert text.endswith("GUARD on, but not for simulated: a setting there cannot be used"), text
    put(guard(enabled=False, providers={"simulated": {"limits": {"shrot": 50}}}), home)
    assert "so does `lipok.py usage-guard disable`" in status(T0, home)[0]
    put(guard(enabled=True, providers={"simulated": {"limits": {"shrot": 50}}}), home)
    (m.account_dir("simulated", "default", home) / "state.json").write_text("{", "utf-8")
    text, v = status(T0, home)
    assert v["accounts"][0]["state"] == "WAITING_RESET" and "its state.json is broken" in text, text
    # An account of a provider without an adapter has no figures.
    folder = m.account_dir("gemini", "default", home); folder.mkdir(parents=True)
    row = status(T0, home)[1]["accounts"][0]
    assert (row["provider"], row["supported"], row["windows"], row["problem"]) == ("gemini", False, [], "no adapter for gemini"), row
    assert status(T0, home)[0].count("no adapter for gemini") == 1
    home = H / "file"; home.mkdir(); (home / "usage").write_text("x")
    code, text = m.people("status", [], T0, nobody, home)
    assert (code, text[:6]) == ((1, "ERROR ") if os.name != "nt" else (code, text[:6])), text
elif check == "typed-resume":
    def say(*words, ex=0, now=T0 + 100, home=H, paused=nobody):
        code, text = m.people("resume", list(words), now, paused, home)
        assert code == ex and (ex == 0 or "\n" not in text), (code, text)
        return text
    assert say(ex=4) == "REFUSED no-suspension: no account is suspended" and not H.exists()
    setup(); reg("a"); reg("b", lane="2"); reg("c")
    both(91, 10, sr=T0 + 60, session="a"); both(91, 10, sr=T0 + 60, account="two", session="c")
    two = "simulated/" + m.account_id("two")
    foo = m.account_dir("gemini", "default", H); foo.mkdir(parents=True)     # no adapter: not a choice
    s = state_of(); s["provider"] = "gemini"; (foo / "state.json").write_text(json.dumps(s), "utf-8")
    out = say(ex=4)
    assert out == f"REFUSED which-account: 2 accounts are suspended, name one: {two}, simulated/default", out
    for raw in ("two", "simulated/two", "simulated", "simulated/", "who@example.com", "../x/default"):
        out = say(raw, ex=4)
        assert out.startswith("REFUSED bad-account: name it as") and raw + " " not in out, out
    assert say("claude/default", ex=4).startswith("REFUSED no-account: ")
    assert say(two, ex=4, now=T0).startswith("REFUSED over-limit: Short window: 91% used, limit 90%; read less than a minute ago; ")
    out = say(two)                                                  # c had not stopped: nobody to resume
    assert f"{two}: its suspension has ended by hand; it is UNKNOWN now: " in out, out
    assert "no stopped session is left to resume" in out and "\nGUARD on, but simulated has no" in out, out
    assert "  usage_guard.providers.simulated.limits.short = 90  (set)\n" in out, out
    assert say(two, ex=4).startswith("REFUSED no-suspension: ")
    for s in "ab":
        both(91, 10, sr=T0 + 60, session=s)
        m.session_stopped("simulated", s, T0 + 1, account="default", home=H)
    out = say(paused=lambda rec: rec["lane"] == "2")                # one left: no name needed
    assert "waits to be resumed: session a (owner/repo, task t1, lane 1)\n" in out and m._WHO_RESUMES in out, out
    assert "session b (owner/repo, task t1, lane 2); its lane is paused by hand: the guard does not resume it" in out, out
    # It sent nothing: the claim gives out a, and never the one paused by hand.
    assert "is still ahead" not in out and "is not known; a" not in out, out
    early = H / "early"
    setup(early); both(91, 10, home=early)
    assert f"Short window: its reset time {iso(R1)} is still ahead; a reading" in say(now=T0 + 1200, home=early)
    unknown = H / "unknown"
    setup(unknown); both(91, 10, sr=None, home=unknown)
    assert "Short window: its reset time is not known; a reading at its limit suspends" in say(now=T0 + 1200, home=unknown)
    # Freed with those that moved: a session still on the exhausted account is told apart.
    mixed = H / "mixed"
    setup(mixed)
    for s in ("a", "b"):
        reg(s, mixed); both(91, 10, session=s, home=mixed); m.session_stopped("simulated", s, T0 + 1, home=mixed)
    both(5, 10, at=T0 + 60, session="a", account="new", home=mixed)
    line = "are still on this account: they would use it"
    assert line in say(now=T0 + 1200, home=mixed)
    both(91, 10, at=T0 + 1300, home=mixed); both(5, 10, at=T0 + 1360, session="b", account="new", home=mixed)
    assert line not in say(now=T0 + 2500, home=mixed)
    # A failure after the suspension has ended says that it has.
    setup(unknown); both(91, 10, at=T0 + 2000, home=unknown); real = m._read_settings
    def broken(home):
        raise OSError("gone")
    m._read_settings = broken
    out = say(now=T0 + 3000, home=unknown, ex=1)
    m._read_settings = real
    assert out.startswith("ERROR the suspension of simulated/default has ended by hand; but what follows") and state_of(unknown)["suspension"] is None, out
    # So does one between state.json and gate.json, with the way to have the gate written; not one before both.
    write = m.lipok_state.write_atomic
    for name in ("gate.json", "state.json"):
        setup(unknown); both(91, 10, at=T0 + 4000, sr=R2, home=unknown)
        def fails(path, text):
            if path.name == name:
                raise PermissionError(name)
            write(path, text)
        m.lipok_state.write_atomic = fails
        out = say(now=T0 + 5000, home=unknown, ex=1)
        m.lipok_state.write_atomic = write
        if name == "gate.json":
            assert "simulated/default has ended by hand, and whoever reads gate.json" in out and "`lipok.py usage-guard enable`" in out, out
            a = m.overview(T0 + 5000, nobody, unknown)["accounts"][0]
            assert "gate.json was not written then" in a["problem"] and a["by_hand"] is None, a
            assert gate_of(unknown)["suspension"] and m.people("enable", [], T0 + 5000, nobody, unknown)[0] == 0
            assert gate_of(unknown)["suspension"] is None
        else:
            assert "ended" not in out and state_of(unknown)["suspension"], out
    for kw in ({"enabled": False}, {"short": None}):                 # nothing to suspend it again
        both(95, 10, at=T0 + 1300, home=early, now=T0 + 1300); setup(early, **kw)
        out = say(now=T0 + 3000, home=early); setup(early)
        assert "has ended by hand" in out and "is still ahead" not in out, out
    c = m.resume_claim("simulated", "default", "w", T0 + 101, lambda rec: rec["lane"] == "2", H)
    assert [s["id"] for s in c["sessions"]] == ["a"] and c["by"] == "manual", c
    # With the settings unusable it is an error; with the guard off it still ends.
    home = H / "off"
    setup(home); both(91, 10, sr=T0 + 60, home=home)
    put("{", home)
    assert say(ex=1, home=home).startswith("ERROR ")
    put(guard(warning_margin=-1), home)
    assert say(ex=1, home=home).startswith(f"ERROR {m.config_path(home).as_posix()}: usage_guard.warning_margin must")
    m.config_path(home).unlink()
    assert "it is DISABLED now" in say(home=home) and not m.config_path(home).exists()
elif check == "typed-entry":   # the same through lipok.py: the clock, paused lanes, exit codes, stdout alone
    script, bare = args
    def run(*words, ex=0, script=script):
        p = subprocess.run([sys.executable, "-I", script, *words], capture_output=True, stdin=subprocess.DEVNULL,
                           env={**os.environ, "LIPOK_HOME": str(H)})
        assert p.returncode == ex and p.stderr == b"", (words, p)
        return p.stdout.decode("utf-8").replace("\r\n", "\n").rstrip("\n")
    at = ("--now", iso(T0 + 100))
    assert run("config", "show").endswith("enable` does") and not H.exists()
    run("usage-guard", "status"); assert not H.exists()
    assert run("usage-guard", "set", "--5h", "90", "--weekly", "95").endswith("\nGUARD on, but claude has no fresh reading: no limit is enforced now")
    assert m.load_config(H)["limits"] == {"claude": {"five_hour": 90, "seven_day": 95}}
    assert run("config", "set", "usage_guard.weekly_limit", "0", ex=4).startswith("REFUSED bad-value")
    assert run("config", "set", "usage_guard.weekly_limit", ex=2).startswith("USAGE config show")
    assert run("usage-guard", "enable", "--now", "today", ex=2) == "USAGE --now needs an ISO 8601 time with a zone"
    assert run("usage-guard", "status", ex=1, script=bare).startswith("ERROR lipok_usage.py cannot be loaded: ")
    setup(); reg("a"); reg("b", lane="2")
    both(91, 10, sr=T0 + 60, session="a"); both(91, 10, sr=T0 + 60, session="b")
    for s in "ab":
        m.session_stopped("simulated", s, T0 + 1, home=H)
    lane = H / "projects" / "owner-repo" / "tasks" / "t1" / "lanes" / "2" / "state.md"
    lane.parent.mkdir(parents=True); lane.write_text("paused: yes\n", "utf-8")
    v = json.loads(run("usage-guard", "status", "--json", *at))
    assert [(s["id"], s["note"]) for s in v["accounts"][0]["sessions"]] == [("a", None), ("b", "paused")], v
    out = run("usage-guard", "resume", *at)
    assert "session a (owner/repo, task t1, lane 1)\n" in out and "lane 2); its lane is paused by hand" in out, out
    assert run("usage-guard", "disable").split("\n")[-1].startswith("GUARD off")
    put("{")
    assert json.loads(run("usage-guard", "status", "--json"))["guard"] == "unusable"
    assert run("config", "show", ex=1).startswith("ERROR ")
    listed = run(ex=2)                                               # no words: every command with its flags
    for words in ("config show", "config set PATH VALUE", "usage-guard set [--5h N|none] [--weekly N|none]",
                  "usage-guard enable | disable", "usage-guard status [--json]", "usage-guard resume [PROVIDER/ACCOUNT]"):
        assert "\n  " + words in listed, words
else:
    print(f"unknown check {check}"); sys.exit(1)
if check not in ("publisher", "reader", "config-writer", "resumer"):
    print(f"OK {check}")
PYEOF
mkdir -p "$T/w" "$T/w2"
P=(python -I "$T/probe.py" "$A/lipok_usage.py")
for c in config-absent config-read config-broken config-set config-history config-race providers \
         neutral claude-raw bad-values which-wins windows stale any-order clock accounts \
         broken-state history publish-race moved thresholds strongest disabled gate-age suspension \
         two-windows limits-change missed manual auto-resume-off broken-settings sessions resume \
         resume-race resume-moved resume-registry write-order restore gate-reader scripted no-model \
         claim-clock worked quiet waits-for lost-resume older-files guard-switch \
         typed-settings typed-effects typed-status typed-resume; do
  t "$c" 0 "OK $c" -- "${P[@]}" "$c" "$T/w"
done
t adapter-file 0 "OK adapter-file" -- python -I "$T/probe.py" "$B/lipok_usage.py" adapter-file "$T/w2"
# After a wanted change of the format: python -I <probe.py> <module> fixtures-write <work dir> <fixtures>
t fixtures 0 "OK fixtures" -- "${P[@]}" fixtures "$T/w" "$HERE/fixtures/usage"
t file-alone 0 "OK file-alone" -- "${P[@]}" file-alone "$T/w" "$HERE/fixtures/usage"
# As for the fixtures: entry-write in place of entry, after a wanted change.
t entry 0 "OK entry" -- python -I "$T/probe.py" "$C/lipok_usage.py" entry "$T/w" "$C/lipok.py" "$HERE/fixtures/usage" "$D/lipok.py"
t typed-entry 0 "OK typed-entry" -- python -I "$T/probe.py" "$C/lipok_usage.py" typed-entry "$T/w" "$C/lipok.py" "$D/lipok.py"
t busy 0 "OK busy" -- python -I "$T/probe.py" "$C/lipok_usage.py" busy "$T/w" "$C/lipok.py"
t unknown-check 1 "unknown check nothing" -- "${P[@]}" nothing "$T/w"

# lipok.py: the word alone, and `usage`, another command, which reads transcripts.
L=(python -I "$C/lipok.py")
t entry-none 2 "USAGE usage-guard set|status|enable|disable|resume, or for programs publish|stopped|claim|take [--now TIME] with one JSON object on stdin" -- "${L[@]}" usage-guard
t entry-unknown 2 "USAGE usage-guard set|status|enable|disable|resume, or for programs publish|stopped|claim|take [--now TIME] with one JSON object on stdin" -- "${L[@]}" usage-guard start
mkdir -p "$T/task"; echo '{"id": "t1", "created": "2026-03-01T10:00:00Z", "closed": "2026-03-01T11:00:00Z"}' > "$T/task/task.json"
t usage-args 2 "USAGE usage <task folder> [--manager <dir|file|cwd>]... [--worker <dir>]... [--since T] [--until T]" -- "${L[@]}" usage
t usage-header 0 "USAGE t1 2026-03-01T10:00:00Z..2026-03-01T11:00:00Z lanes' worker folders=0 manager transcripts=0" -- sh -c '"$@" | head -1' _ "${L[@]}" usage "$T/task"
t usage-last 0 "COORDINATION 0% (manager + workers' own turns; weights in=1 cache-write=1.25 cache-read=0.1 out=5)" -- "${L[@]}" usage "$T/task"
t usage-no-state 0 "" -- find "$LIPOK_HOME" -mindepth 1

# The command line.
N="--now 2026-03-01T10:00:00Z"
msg() { printf '%s' "$1" | "${U[@]}" publish $N; }
t cli-none 2 "USAGE lipok_usage.py config | set PATH=JSON ... | providers | accounts PROVIDER | publish | simulate FILE | show PROVIDER [ACCOUNT] | gate PROVIDER [ACCOUNT]  (each with --now TIME)" -- "${U[@]}"
t cli-bad-now 2 "USAGE lipok_usage.py config | set PATH=JSON ... | providers | accounts PROVIDER | publish | simulate FILE | show PROVIDER [ACCOUNT] | gate PROVIDER [ACCOUNT]  (each with --now TIME)" -- "${U[@]}" config --now today
t cli-config 0 '  "enabled": false,' -- sh -c '"$@" | sed -n 2p' _ "${U[@]}" config
t cli-set 0 "CONFIG enabled=true" -- "${U[@]}" set usage_guard.enabled=true usage_guard.five_hour_limit=90 usage_guard.weekly_limit=95
t cli-set-bad 4 "REFUSED bad-value: usage_guard.five_hour_limit must be a number from 1 to 100" -- "${U[@]}" set usage_guard.five_hour_limit=0
t cli-set-word 4 "REFUSED bad-value: usage_guard.enabled: not JSON" -- "${U[@]}" set usage_guard.enabled=yes
t cli-set-unknown 4 "REFUSED bad-setting: no setting usage_guard.limit" -- "${U[@]}" set usage_guard.limit=5
t cli-providers 0 "simulated measure=pull block=hard confirm_reset=yes resume=auto windows=short,long" -- "${U[@]}" providers
t cli-providers-adapter 0 "orbit measure=pull block=launch-only confirm_reset=no resume=manual windows=minute,moon" -- sh -c '"$@" | grep "^orbit"' _ python -I "$B/lipok_usage.py" providers
t cli-unsupported 4 "REFUSED not-supported: no adapter for gemini" -- "${U[@]}" show gemini
t cli-no-account 4 "REFUSED no-account: claude has 0 accounts; name one" -- "${U[@]}" show claude
t cli-publish 0 "PUBLISHED account=default kept=five_hour ignored=- refused=- state=UNKNOWN" -- msg '{"provider":"claude","source":"usage","measured_at":"2026-03-01T10:00:00Z","raw":{"rateLimits":[{"kind":"five_hour","percentUsed":41.5}]}}'
t cli-publish-again 0 "PUBLISHED account=default kept=- ignored=five_hour (not newer) refused=- state=UNKNOWN" -- msg '{"provider":"claude","source":"usage","measured_at":"2026-03-01T10:00:00Z","raw":{"rateLimits":[{"kind":"five_hour","percentUsed":41.5}]}}'
t cli-publish-account 4 "REFUSED bad-account: the account must be a string" -- msg '{"provider":"claude","source":"usage","measured_at":"2026-03-01T10:00:00Z","account":["who@example.com"],"raw":{"rateLimits":[{"kind":"five_hour","percentUsed":1}]}}'
t cli-publish-missing 4 "REFUSED bad-message: no measured_at" -- msg '{"provider":"claude","source":"usage","raw":{}}'
t cli-publish-extra 4 "REFUSED bad-message: the keys are provider, source, measured_at, raw, account, session, worked_at" -- msg '{"provider":"claude","source":"usage","measured_at":"x","raw":{},"now":1}'
t cli-publish-junk 4 "REFUSED bad-message: not an object" -- msg '[]'
t cli-show 0 '      "used_percent": 41.5,' -- sh -c '"$@" | grep -m1 used_percent' _ "${U[@]}" show claude $N
t cli-show-raw-account 4 "REFUSED bad-account: an account id is expected, as \`accounts\` prints it" -- "${U[@]}" show claude who@example.com
t cli-gate 0 '  "reason": "Weekly limit: no reading yet",' -- sh -c '"$@" | grep reason' _ "${U[@]}" gate claude $N
t cli-gate-raw-account 4 "REFUSED bad-account: an account id is expected, as \`accounts\` prints it" -- "${U[@]}" gate claude who@example.com
t cli-accounts 0 "ACCOUNTS 1" -- "${U[@]}" accounts claude
cat > "$T/script.json" <<'EOF'
{"readings": [
  {"measured_at": "2026-03-01T09:00:00Z", "windows": [{"id": "short", "used_percent": 20, "resets_at": "2026-03-01T11:00:00Z"}]},
  {"measured_at": "2026-03-01T09:59:00Z", "source": "second", "windows": [{"id": "short", "used_percent": 30, "resets_at": "2026-03-01T11:00:00Z"}]},
  {"measured_at": "2026-03-01T11:10:00Z", "windows": [{"id": "short", "used_percent": 1, "resets_at": "2026-03-01T16:00:00Z"}]}
]}
EOF
t cli-simulate 0 "SIMULATED 2" -- "${U[@]}" simulate "$T/script.json" $N
t cli-simulated 0 '      "used_percent": 30,' -- sh -c '"$@" | grep -m1 used_percent' _ "${U[@]}" show simulated $N
t cli-simulate-later 0 "SIMULATED 3" -- "${U[@]}" simulate "$T/script.json" --now 2026-03-01T11:11:00Z
t cli-simulated-later 0 '      "used_percent": 1,' -- sh -c '"$@" | grep -m1 used_percent' _ "${U[@]}" show simulated --now 2026-03-01T11:11:00Z
t cli-simulate-missing 1 "ERROR $T/none.json: no such file" -- "${U[@]}" simulate "$T/none.json"
printf '{' > "$LIPOK_HOME/usage/claude/default/state.json"
t cli-show-broken 1 "ERROR the state of claude/default is broken: Expecting property name enclosed in double quotes: line 1 column 2 (char 1)" -- "${U[@]}" show claude
printf '[]' > "$LIPOK_HOME/config.json"
t cli-config-broken 1 "ERROR $T/home/config.json is not a JSON object" -- "${U[@]}" config
t cli-set-broken 1 "ERROR $T/home/config.json is not a JSON object" -- "${U[@]}" set usage_guard.enabled=false
t cli-config-kept 0 "[]" -- cat "$LIPOK_HOME/config.json"
t no-leftovers 0 "" -- find "$T/home" "$T/w" "$T/w2" "$A" "$B" "$C" "$D" -name "*.tmp" -o -name "*.lock" -o -name __pycache__
echo "PASS=$PASS FAIL=$FAIL"
