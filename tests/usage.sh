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
# publishing at once while one reads, none lost, none older over newer. The command line.
# The clock is passed in: no test waits for one.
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
# The module and lipok_state.py alone in a folder whose name has a space; a second folder adds
# adapter files beside an unchanged copy.
A="$T/a lone"; B="$T/adapters"
mkdir -p "$A" "$B"
cp "$SRC" "$STATE" "$A/"; cp "$SRC" "$STATE" "$B/"
U=(python -I "$A/lipok_usage.py")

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
import importlib.util, itertools, json, os, pathlib, re, subprocess, sys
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
        assert m.read_history("simulated", account, H) == [
            {"schema": 1, "ts": iso(T0), "event": "config.changed",
             "changed": {"usage_guard.enabled": [None, True]}}]
    # A history that cannot be written does not undo or hide the change.
    bad = m.accounts("simulated", H)[0]
    p = m.account_dir("simulated", bad, H) / "history.jsonl"
    p.unlink(); p.mkdir()
    _, after, missed = m.set_config({"usage_guard.enabled": False}, T0, H)
    assert after["enabled"] is False and [x[:2] for x in missed] == [("simulated", bad)], missed
    assert m.load_config(H)["enabled"] is False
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
                       ("windows", [{"id": "w", "label": "W", "field": 1}])):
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
              edited(lambda d: d["windows"]["short"].pop("after")),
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
    events = m.read_history("simulated", "default", H)
    assert [e["event"] for e in events] == ["state.set-aside"] * len(broken)
    assert {e["file"] for e in events} == {f.name for f in aside}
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
    assert not (folder / "history.jsonl").exists()   # no line for a reading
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
            reads += 1
    assert reads > 0
else:
    print(f"unknown check {check}"); sys.exit(1)
if check not in ("publisher", "reader", "config-writer"):
    print(f"OK {check}")
PYEOF
mkdir -p "$T/w" "$T/w2"
P=(python -I "$T/probe.py" "$A/lipok_usage.py")
for c in config-absent config-read config-broken config-set config-history config-race providers \
         neutral claude-raw bad-values which-wins windows stale any-order clock accounts \
         broken-state history publish-race; do
  t "$c" 0 "OK $c" -- "${P[@]}" "$c" "$T/w"
done
t adapter-file 0 "OK adapter-file" -- python -I "$T/probe.py" "$B/lipok_usage.py" adapter-file "$T/w2"
t unknown-check 1 "unknown check nothing" -- "${P[@]}" nothing "$T/w"

# The command line.
N="--now 2026-03-01T10:00:00Z"
msg() { printf '%s' "$1" | "${U[@]}" publish $N; }
t cli-none 2 "USAGE lipok_usage.py config | set PATH=JSON ... | providers | accounts PROVIDER | publish | simulate FILE | show PROVIDER [ACCOUNT]  (each with --now TIME)" -- "${U[@]}"
t cli-bad-now 2 "USAGE lipok_usage.py config | set PATH=JSON ... | providers | accounts PROVIDER | publish | simulate FILE | show PROVIDER [ACCOUNT]  (each with --now TIME)" -- "${U[@]}" config --now today
t cli-config 0 '  "enabled": false,' -- sh -c '"$@" | sed -n 2p' _ "${U[@]}" config
t cli-set 0 "CONFIG enabled=true" -- "${U[@]}" set usage_guard.enabled=true usage_guard.five_hour_limit=90
t cli-set-bad 4 "REFUSED bad-value: usage_guard.five_hour_limit must be a number from 1 to 100" -- "${U[@]}" set usage_guard.five_hour_limit=0
t cli-set-word 4 "REFUSED bad-value: usage_guard.enabled: not JSON" -- "${U[@]}" set usage_guard.enabled=yes
t cli-set-unknown 4 "REFUSED bad-setting: no setting usage_guard.limit" -- "${U[@]}" set usage_guard.limit=5
t cli-providers 0 "simulated measure=pull block=hard confirm_reset=yes resume=auto windows=short,long" -- "${U[@]}" providers
t cli-providers-adapter 0 "orbit measure=pull block=launch-only confirm_reset=no resume=manual windows=minute,moon" -- sh -c '"$@" | grep "^orbit"' _ python -I "$B/lipok_usage.py" providers
t cli-unsupported 4 "REFUSED not-supported: no adapter for gemini" -- "${U[@]}" show gemini
t cli-no-account 4 "REFUSED no-account: claude has 0 accounts; name one" -- "${U[@]}" show claude
t cli-publish 0 "PUBLISHED account=default kept=five_hour ignored=- refused=-" -- msg '{"provider":"claude","source":"usage","measured_at":"2026-03-01T10:00:00Z","raw":{"rateLimits":[{"kind":"five_hour","percentUsed":41.5}]}}'
t cli-publish-again 0 "PUBLISHED account=default kept=- ignored=five_hour (not newer) refused=-" -- msg '{"provider":"claude","source":"usage","measured_at":"2026-03-01T10:00:00Z","raw":{"rateLimits":[{"kind":"five_hour","percentUsed":41.5}]}}'
t cli-publish-account 4 "REFUSED bad-account: the account must be a string" -- msg '{"provider":"claude","source":"usage","measured_at":"2026-03-01T10:00:00Z","account":["who@example.com"],"raw":{"rateLimits":[{"kind":"five_hour","percentUsed":1}]}}'
t cli-publish-missing 4 "REFUSED bad-message: no measured_at" -- msg '{"provider":"claude","source":"usage","raw":{}}'
t cli-publish-extra 4 "REFUSED bad-message: the keys are provider, source, measured_at, raw, account, session" -- msg '{"provider":"claude","source":"usage","measured_at":"x","raw":{},"now":1}'
t cli-publish-junk 4 "REFUSED bad-message: not an object" -- msg '[]'
t cli-show 0 '      "used_percent": 41.5,' -- sh -c '"$@" | grep -m1 used_percent' _ "${U[@]}" show claude $N
t cli-show-raw-account 4 "REFUSED bad-account: an account id is expected, as \`accounts\` prints it" -- "${U[@]}" show claude who@example.com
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
t no-leftovers 0 "" -- find "$T/home" "$T/w" "$T/w2" "$A" "$B" -name "*.tmp" -o -name "*.lock" -o -name __pycache__
echo "PASS=$PASS FAIL=$FAIL"
