#!/usr/bin/env bash
# hermes-usage-report.py: read-only per-profile usage counters and quota-wall counts.
# Synthetic databases and a stand-in hermes only. No network and no real login.
# Usage: .github/hosts-check/tests/test_vps_usage_report.sh
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
script=$root/hosts/ansible/roles/vps_app_host/files/hermes-usage-report.py
role=$root/hosts/ansible/roles/vps_app_host
ok=0; bad=0
check() { if [ "$1" = 0 ]; then ok=$((ok + 1)); else bad=$((bad + 1)); printf 'FAIL: %s\n' "$2" >&2; fi; }

tmp=$(mktemp -d)
if [ -z "${tmp:-}" ] || [ ! -d "$tmp" ]; then
  echo "FAIL: mktemp did not create a directory" >&2
  exit 1
fi
trap 'chmod -R u+w "$tmp" 2>/dev/null || true; rm -rf "$tmp"' EXIT

bin=$tmp/bin
mkdir -p "$bin"
cat > "$bin/hermes" <<'EOF'
#!/bin/sh
log=${HERMES_FAKE_LOG:?}
printf 'profile=%s argv=%s\n' "${HERMES_FAKE_PROFILE:-}" "$*" >> "$log"
profile=default
if [ "$1" = "-p" ]; then profile=$2; shift 2; fi
printf 'profile=%s argv=%s\n' "$profile" "$*" >> "$log"
provider=
while [ $# -gt 0 ]; do
  if [ "$1" = "--provider" ]; then provider=$2; shift 2; else shift; fi
done
base=${HERMES_FAKE_DIR:?}/$profile
f=$base/usage-$provider
if [ ! -f "$f" ]; then
  printf 'hermes: usage failed for %s\n' "$provider" >&2
  exit 1
fi
kind=$(head -n 1 "$f")
if [ "$kind" = "STDERR" ]; then
  tail -n +2 "$f" >&2
  exit 1
fi
cat "$f"
exit 0
EOF
chmod 755 "$bin/hermes"

export HERMES_FAKE_DIR=$tmp/fake HERMES_FAKE_LOG=$tmp/calls.log
: > "$HERMES_FAKE_LOG"
data=$tmp/data
mkdir -p "$data"

plant() { # plant <profile> <provider> <text>
  d=$HERMES_FAKE_DIR/$1
  mkdir -p "$d"
  printf '%s\n' "$3" > "$d/usage-$2"
}

NOW=2026-12-21T12:00:00Z
LEAK='LEAKMARKER'
RAW='RAWLINE_SHOULD_NOT_PRINT'
PROMPT='PROMPTSECRET_should_not_appear'
ADMISSION='ADMISSIONSECRET_should_not_appear'

python3 - "$data" "$NOW" <<'PY'
import datetime, os, sqlite3, sys
data, now_s = sys.argv[1], sys.argv[2]
now = datetime.datetime.fromisoformat(now_s.replace("Z", "+00:00"))

def epoch(text):
    return datetime.datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()

DDL = """
CREATE TABLE session_model_usage (
    session_id TEXT NOT NULL,
    model TEXT NOT NULL,
    billing_provider TEXT NOT NULL DEFAULT '',
    billing_base_url TEXT NOT NULL DEFAULT '',
    billing_mode TEXT NOT NULL DEFAULT '',
    task TEXT NOT NULL DEFAULT '',
    api_call_count INTEGER NOT NULL DEFAULT 0,
    input_tokens INTEGER NOT NULL DEFAULT 0,
    output_tokens INTEGER NOT NULL DEFAULT 0,
    cache_read_tokens INTEGER NOT NULL DEFAULT 0,
    cache_write_tokens INTEGER NOT NULL DEFAULT 0,
    reasoning_tokens INTEGER NOT NULL DEFAULT 0,
    estimated_cost_usd REAL NOT NULL DEFAULT 0,
    actual_cost_usd REAL NOT NULL DEFAULT 0,
    cost_status TEXT,
    cost_source TEXT,
    first_seen REAL,
    last_seen REAL
);
CREATE TABLE messages (id INTEGER, content TEXT);
CREATE TABLE session_admissions (seq INTEGER, payload_json TEXT);
"""

def fill(path, rows):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    con = sqlite3.connect(path)
    con.executescript(DDL)
    con.execute("INSERT INTO messages VALUES (1, ?)", ("PROMPTSECRET_should_not_appear",))
    con.execute("INSERT INTO session_admissions VALUES (1, ?)", ("ADMISSIONSECRET_should_not_appear",))
    for row in rows:
        con.execute(
            "INSERT INTO session_model_usage"
            " (session_id, model, billing_provider, api_call_count, input_tokens, output_tokens,"
            " cache_read_tokens, cache_write_tokens, last_seen)"
            " VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
            row,
        )
    con.commit()
    con.close()

fill(
    os.path.join(data, "profiles", "builder", "state.db"),
    [
        ("s1", "gpt-6-sol", "openai-codex", 2, 100, 20, 3, 4, epoch("2026-12-21T01:00:00Z")),
        ("s2", "gpt-6-sol", "openai-codex", 1, 50, 10, 1, 0, epoch("2026-12-21T02:00:00Z")),
        ("s3", "gpt-6-sol", "openai-codex", 9, 9, 9, 9, 9, epoch("2026-12-10T00:00:00Z")),
        ("s4", "grok-4.7", "xai-oauth", 4, 40, 8, 2, 0, epoch("2026-12-20T23:00:00Z")),
    ],
)
fill(
    os.path.join(data, "profiles", "architect", "state.db"),
    [("s1", "local-first", "omniroute", 5, 5, 1, 0, 0, epoch("2026-12-21T03:00:00Z"))],
)
os.makedirs(os.path.join(data, "profiles", "ops"), exist_ok=True)
with open(os.path.join(data, "profiles", "ops", "state.db"), "w", encoding="utf-8") as fh:
    fh.write("this is not a database")
os.makedirs(os.path.join(data, "profiles", "researcher"), exist_ok=True)
os.makedirs(os.path.join(data, "profiles", "aaa", "logs"), exist_ok=True)
os.rmdir(os.path.join(data, "profiles", "aaa", "logs"))
os.makedirs(os.path.join(data, "profiles", "aaa", "logs"))
# agent.log is a directory, which the per-profile guard must absorb.
log_dir = os.path.join(data, "profiles", "aaa", "logs", "agent.log")
os.makedirs(log_dir, exist_ok=True)

log = os.path.join(data, "profiles", "builder", "logs", "agent.log")
os.makedirs(os.path.dirname(log), exist_ok=True)
lines = [
    "2026-12-21T06:05:00Z provider=openai-codex rate-limit 429 allowance LEAKMARKER",
    "2026-12-21T06:40:00Z openai-codex HTTP 429 quota wall",
    "2026-12-21T08:00:00Z provider=xai-oauth allowance exhausted",
    "2026-12-19T06:00:00Z provider=openai-codex rate-limit 429 too old",
    "2026-12-21T09:00:00Z ordinary info line with no wall",
]
with open(log, "w", encoding="utf-8") as fh:
    fh.write("\n".join(lines) + "\n")
print("fixture-ok", int(now.timestamp()))
PY
check "$?" "synthetic databases were created"

cat > "$data/profiles/builder/config.yaml" <<'EOF'
model:
  provider: openai-codex
  default: gpt-6-sol
fallback_model:
  - {provider: google-ai-ultra, model: gemini-4-neon}
auxiliary:
  compression:
    provider: omniroute
EOF
cat > "$data/profiles/architect/config.yaml" <<'EOF'
model:
  provider: omniroute
  default: local-first
EOF

plant builder openai-codex "$(cat <<EOF
{"windows":[{"label":"5h","used_percent":12.5,"resets_at":"2026-12-21T18:00:00Z","detail":"$LEAK $RAW"}],"unavailable_reason":null,"note":"$RAW"}
EOF
)"
plant builder google-ai-ultra "$(cat <<EOF
STDERR
No account usage available for provider 'google-ai-ultra': the provider has no usage endpoint. $LEAK $RAW
EOF
)"
plant architect omniroute "$(cat <<EOF
5h: 88% remaining (12% used) • resets 2026-12-22T01:00:00Z
$RAW $LEAK
EOF
)"

run() {
  out=$tmp/out
  err=$tmp/err
  python3 "$script" --root "$data" --hermes "$bin/hermes" --timeout 5 --now "$NOW" "$@" >"$out" 2>"$err"
  rc=$?
}

assert_clean() {
  if grep -q "$LEAK" "$out" "$err" || grep -q "$RAW" "$out" "$err" \
    || grep -q "$PROMPT" "$out" "$err" || grep -q "$ADMISSION" "$out" "$err" \
    || grep -q "$data" "$out" "$err"; then
    bad=$((bad + 1))
    echo "FAIL: output leaked a path, prompt, or planted marker" >&2
    sed -n '1,40p' "$out" >&2
  else
    ok=$((ok + 1))
  fi
}

# --- aggregated counters, window, and the other profiles still report ---
run --json --days 7
check "$rc" "json report exits 0 (rc=$rc)"
python3 - "$out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
assert "not the provider" in doc["source_note"].lower() or "hermes-recorded" in doc["source_note"]
rows = {(r["profile"], r["provider"], r["model"], r["day"]): r for r in doc["rows"]}
want = rows[("builder", "openai-codex", "gpt-6-sol", "2026-12-21")]
assert want["source"] == "hermes-recorded", want
assert (want["calls"], want["n_in"], want["n_out"], want["n_cached"]) == (3, 150, 30, 8), want
other = rows[("builder", "xai-oauth", "grok-4.7", "2026-12-20")]
assert (other["calls"], other["n_in"], other["n_out"], other["n_cached"]) == (4, 40, 8, 2), other
arch = rows[("architect", "omniroute", "local-first", "2026-12-21")]
assert (arch["calls"], arch["n_in"], arch["n_out"], arch["n_cached"]) == (5, 5, 1, 0), arch
assert not any(r["day"] == "2026-12-10" for r in doc["rows"]), doc["rows"]
problems = {(p["profile"], p["status"]) for p in doc["problems"]}
assert ("ops", "malformed") in problems, problems
assert ("researcher", "missing") in problems, problems
assert ("aaa", "unreadable") in problems, problems
walls = [w for w in doc["quota_walls"] if w.get("hour")]
by = {(w["profile"], w["provider"], w["hour"]): w["count"] for w in walls}
assert by[("builder", "openai-codex", "2026-12-21T06")] == 2, by
assert by[("builder", "xai-oauth", "2026-12-21T08")] == 1, by
assert not any("2026-12-19" in w["hour"] for w in walls), walls
limits = {(x["profile"], x["provider"]): x for x in doc["provider_limits"]}
codex = limits[("builder", "openai-codex")]
assert codex["source"] == "provider-reported", codex
assert codex["used_percent"] == 12.5, codex
assert codex["resets_at"] == "2026-12-21T18:00:00Z", codex
ultra = limits[("builder", "google-ai-ultra")]
assert ultra.get("status") == "no usage endpoint", ultra
omni = limits[("architect", "omniroute")]
assert omni["used_percent"] == 12, omni
assert omni["resets_at"] == "2026-12-22T01:00:00Z", omni
PY
check "$?" "counts, window, problems, walls and provider readings match"
assert_clean

# provider calls follow the configured chain only
python3 - "$HERMES_FAKE_LOG" <<'PY'
import sys
text = open(sys.argv[1]).read().splitlines()
def called(profile, provider):
    return any(f"profile={profile} " in line and f"--provider {provider}" in line for line in text)
assert called("builder", "openai-codex"), text
assert called("builder", "google-ai-ultra"), text
assert not called("builder", "omniroute"), text
assert called("architect", "omniroute"), text
assert not any("profile=ops " in line or "profile=researcher " in line or "profile=aaa " in line for line in text), text
PY
check "$?" "hermes usage runs only for providers the profile config names"

# --- one day window drops the older in-range row's... wait, 2026-12-20T23:00 is inside 1 day of noon on the 21st ---
run --json --days 1
python3 - "$out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
days = {r["day"] for r in doc["rows"]}
assert "2026-12-10" not in days
assert "2026-12-21" in days and "2026-12-20" in days, days
PY
check "$?" "a 1-day window keeps the last 24h and drops the older month"

# --- default cron summary and the people table name both sources ---
run --days 7
check "$rc" "default summary exits 0"
if grep -q "hermes-recorded" "$out" && grep -q "provider-reported" "$out" \
  && grep -q "no usage endpoint" "$out" && grep -q "quota walls" "$out" \
  && grep -q "calls=3" "$out" && grep -q "n_in=150" "$out" && grep -q "n_cached=8" "$out"; then
  ok=$((ok + 1))
else
  bad=$((bad + 1))
  echo "FAIL: default summary missed a required field" >&2
  cat "$out" >&2
fi
assert_clean
run --table --days 7
check "$rc" "table mode exits 0"
if grep -q "hermes-recorded" "$out" && grep -q "n_in" "$out" && grep -q "quota walls" "$out"; then
  ok=$((ok + 1))
else
  bad=$((bad + 1))
  echo "FAIL: table mode missed a column or the quota-wall section" >&2
fi
assert_clean

# --- a read-only database file in a read-only directory still reports ---
ro=$tmp/ro
python3 - "$ro" <<'PY'
import os, sqlite3, sys
root = sys.argv[1]
path = os.path.join(root, "profiles", "architect", "state.db")
os.makedirs(os.path.dirname(path), exist_ok=True)
con = sqlite3.connect(path)
con.execute(
    "CREATE TABLE session_model_usage (session_id TEXT, model TEXT, billing_provider TEXT,"
    " api_call_count INTEGER, input_tokens INTEGER, output_tokens INTEGER,"
    " cache_read_tokens INTEGER, cache_write_tokens INTEGER, last_seen REAL)"
)
con.execute(
    "INSERT INTO session_model_usage VALUES ('s', 'local-first', 'omniroute', 7, 1, 1, 0, 0, 1790000000)"
)
con.commit()
con.close()
os.chmod(path, 0o444)
os.chmod(os.path.dirname(path), 0o555)
PY
check "$?" "read-only fixture was created"
out=$tmp/out; err=$tmp/err
python3 "$script" --root "$ro" --hermes "$bin/hermes" --timeout 5 --now "$NOW" --days 3650 --json \
  >"$out" 2>"$err"
rc=$?
check "$rc" "a mode=ro open of a read-only database exits 0 (rc=$rc $(cat "$err"))"
python3 - "$out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
rows = [r for r in doc["rows"] if r["profile"] == "architect"]
assert len(rows) == 1 and rows[0]["calls"] == 7, doc
assert not doc["problems"], doc["problems"]
PY
check "$?" "read-only database still yields its counters"
grep -q 'mode=ro' "$script"
check "$?" "the script mentions a mode=ro URI"
# The docstring also says mode=ro, so a connect that dropped the query must fail on its own.
python3 - "$script" "$ro/profiles/architect/state.db" <<'PY'
import importlib.util, sqlite3, sys
path, db = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("usage_report", path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
seen = []
real = mod.sqlite3.connect

def wrapped(database, *args, **kwargs):
    seen.append(database)
    return real(database, *args, **kwargs)

mod.sqlite3.connect = wrapped
rows, problem = mod._read_usage(db, 0, 10**18)
assert problem is None, problem
assert rows and rows[0][2] == "2026-09-21", rows
assert seen, "no database open"
for uri in seen:
    assert uri.startswith("file:"), uri
    assert "mode=ro" in uri, uri
PY
check "$?" "state.db is opened with a file URI whose query is mode=ro"

# --- a locked database is one sanitized row and the sibling profile still reports ---
locked=$tmp/locked
python3 - "$locked" "$script" "$bin/hermes" "$NOW" <<'PY'
import os, sqlite3, subprocess, sys
root, script, hermes, now = sys.argv[1:]
path = os.path.join(root, "profiles", "builder", "state.db")
other = os.path.join(root, "profiles", "architect", "state.db")
os.makedirs(os.path.dirname(path), exist_ok=True)
os.makedirs(os.path.dirname(other), exist_ok=True)
con = sqlite3.connect(path)
con.execute("CREATE TABLE session_model_usage (session_id TEXT, model TEXT, billing_provider TEXT, api_call_count INTEGER, input_tokens INTEGER, output_tokens INTEGER, cache_read_tokens INTEGER, cache_write_tokens INTEGER, last_seen REAL)")
con.execute("INSERT INTO session_model_usage VALUES ('s', 'gpt-6-sol', 'openai-codex', 1, 1, 1, 0, 0, 1790000000)")
con.commit()
hold = sqlite3.connect(path, timeout=5)
hold.execute("BEGIN EXCLUSIVE")
ocon = sqlite3.connect(other)
ocon.execute("CREATE TABLE session_model_usage (session_id TEXT, model TEXT, billing_provider TEXT, api_call_count INTEGER, input_tokens INTEGER, output_tokens INTEGER, cache_read_tokens INTEGER, cache_write_tokens INTEGER, last_seen REAL)")
ocon.execute("INSERT INTO session_model_usage VALUES ('s', 'local-first', 'omniroute', 6, 2, 2, 0, 0, 1790000000)")
ocon.commit()
ocon.close()
proc = subprocess.run(
    [sys.executable, script, "--root", root, "--hermes", hermes, "--timeout", "5",
     "--now", now, "--days", "3650", "--json"],
    capture_output=True, text=True, timeout=30,
)
hold.rollback()
hold.close()
if proc.returncode != 0:
    raise SystemExit(proc.stderr + "\n" + proc.stdout)
import json
doc = json.loads(proc.stdout)
problems = {(p["profile"], p["status"]) for p in doc["problems"]}
assert ("builder", "locked") in problems, problems
rows = [r for r in doc["rows"] if r["profile"] == "architect"]
assert len(rows) == 1 and rows[0]["calls"] == 6, doc
blob = proc.stdout + proc.stderr
assert root not in blob
PY
check "$?" "a locked database is one sanitized row and the other profile still reports"

# --- static name heuristic: nothing that reaches a print is named like a credential ---
python3 - "$script" <<'PY'
import ast, sys
tree = ast.parse(open(sys.argv[1], encoding="utf-8").read())
bad_bits = ("auth", "password", "secret", "token", "key")

def bad(name):
    low = name.lower()
    return any(bit in low for bit in bad_bits)

def names(node):
    if isinstance(node, ast.Name):
        yield node.id
    elif isinstance(node, ast.Attribute):
        yield node.attr
        yield from names(node.value)
    elif isinstance(node, ast.JoinedStr):
        for part in node.values:
            yield from names(part)
    elif isinstance(node, ast.FormattedValue):
        yield from names(node.value)
    else:
        for child in ast.iter_child_nodes(node):
            yield from names(child)

hits = []
for node in ast.walk(tree):
    if isinstance(node, ast.Call):
        fn = node.func
        called = ""
        if isinstance(fn, ast.Name):
            called = fn.id
        elif isinstance(fn, ast.Attribute):
            called = fn.attr
        if called not in {"print", "write", "dumps"}:
            continue
        for arg in list(node.args) + [k.value for k in node.keywords]:
            for name in names(arg):
                if bad(name):
                    hits.append(name)
if hits:
    raise SystemExit("print-path identifiers: " + ", ".join(sorted(set(hits))))
PY
check "$?" "no print-path identifier contains auth, password, secret, token or key"

# --- role wiring: on by default, local delivery, distinct schedule, docker gate, alma off ---
def=$(sed -n '/^vps_app_host_usage_report_enabled:/,/^vps_app_host_usage_report_deliver:/p' "$role/defaults/main.yml")
printf '%s\n' "$def" | grep -q 'vps_app_host_usage_report_enabled: true' \
  && ok=$((ok + 1)) || { bad=$((bad + 1)); echo "FAIL: usage report is not on by default" >&2; }
printf '%s\n' "$def" | grep -q 'vps_app_host_usage_report_deliver: local' \
  && ok=$((ok + 1)) || { bad=$((bad + 1)); echo "FAIL: usage report does not default to local delivery" >&2; }
printf '%s\n' "$def" | grep -q '^vps_app_host_usage_report_schedule: "5 7 \* \* \*"$' \
  && ok=$((ok + 1)) || { bad=$((bad + 1)); echo "FAIL: usage report schedule is not 5 7 * * *" >&2; }
printf '%s\n' "$def" | grep -q 'vps_app_host_credential_health_schedule' \
  && bad=$((bad + 1)) || ok=$((ok + 1))
grep -q 'vps_app_host_usage_report_deliver is not search' "$role/tasks/ops_bridges.yml" \
  && ok=$((ok + 1)) || { bad=$((bad + 1)); echo "FAIL: usage report does not reject inbox delivery" >&2; }
python3 - "$role/tasks/ops_bridges.yml" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
for task in (
    "Read the verifier profile's scheduled jobs for the usage report",
    "Register the usage report as a no-agent cron job on the verifier profile",
):
    block = re.search(rf"(?ms)^- name: {re.escape(task)}\n(.*?)(?=^- name:|^\S|\Z)", text)
    if block is None:
        raise SystemExit(f"missing task {task}")
    body = block.group(1)
    if "docker" not in body or "vps_app_host_runtime_now == 'docker'" not in body:
        raise SystemExit(f"{task} is not gated on the docker runtime")
    if "Register" in task and "--no-agent" not in body:
        raise SystemExit("register task is not no-agent")
    if "Register" in task and "--deliver" not in body:
        raise SystemExit("register task lost its deliver flag")
print("role-tasks-ok")
PY
check "$?" "usage-report docker exec tasks are gated on the docker runtime and are no-agent"
grep -q 'vps_app_host_usage_report_enabled=false' "$root/.github/hosts-check/tests/test_vps_alma_rollback.sh" \
  && ok=$((ok + 1)) || { bad=$((bad + 1)); echo "FAIL: vps-alma rehearsal does not disable the usage report" >&2; }
python3 - "$role/meta/argument_specs.yml" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read().splitlines()
long = [i for i, line in enumerate(text, 1) if len(line) > 160]
if long:
    raise SystemExit(f"argument_specs lines over 160 chars: {long[:8]}")
need = [
    "vps_app_host_usage_report_enabled",
    "vps_app_host_usage_report_path",
    "vps_app_host_usage_report_job_name",
    "vps_app_host_usage_report_schedule",
    "vps_app_host_usage_report_deliver",
]
for name in need:
    if not any(line.strip().startswith(name + ":") for line in text):
        raise SystemExit(f"missing {name}")
PY
check "$?" "argument_specs documents the usage report and every line stays within 160 chars"

# bad flags fail closed
python3 "$script" --days 0 >/dev/null 2>"$tmp/bad.err"
if [ "$?" = 0 ]; then bad=$((bad + 1)); echo "FAIL: --days 0 was accepted" >&2; else ok=$((ok + 1)); fi

printf 'usage-report: %d ok, %d fail\n' "$ok" "$bad"
[ "$bad" = 0 ]
