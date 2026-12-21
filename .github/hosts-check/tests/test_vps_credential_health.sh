#!/usr/bin/env bash
# hermes-credential-health.py: read-only, per profile, prints a fix per failure and never a secret.
# Needs python3 with PyYAML. No network and no real login: hermes and claude are stand-ins.
# Usage: .github/hosts-check/tests/test_vps_credential_health.sh
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
script=$root/hosts/ansible/roles/vps_app_host/files/hermes-credential-health.py
role=$root/hosts/ansible/roles/vps_app_host
ok=0; bad=0
check() { if [ "$1" = 0 ]; then ok=$((ok + 1)); else bad=$((bad + 1)); printf 'FAIL: %s\n' "$2" >&2; fi; }
check_rc() { if [ "$rc" = "$1" ]; then ok=$((ok + 1)); else bad=$((bad + 1)); printf 'FAIL: %s (rc=%s, want %s)\n' "$2" "$rc" "$1" >&2; fi; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
bin=$tmp/bin
mkdir -p "$bin"

# The stand-in hermes prints only what a test plants, and records every call with its HERMES_HOME.
cat > "$bin/hermes" <<'EOF'
#!/bin/sh
log=${HERMES_FAKE_LOG:-/dev/null}
printf '%s home=%s\n' "$*" "${HERMES_HOME:-}" >> "$log"
profile=default
if [ "$1" = "-p" ]; then profile=$2; shift 2; fi
action=$1; sub=${2:-}; provider=${3:-}
base=${HERMES_FAKE_DIR:?}/$profile
if [ "$action" = auth ] && [ "$sub" = list ]; then
  f=$base/auth-list-$provider
  [ -f "$f" ] && { cat "$f"; exit 0; }
  printf 'hermes: auth list failed for %s\n' "$provider" >&2; exit 1
fi
if [ "$action" = auth ] && [ "$sub" = status ]; then
  f=$base/auth-status-$provider
  [ -f "$f" ] && { cat "$f"; exit 0; }
  e=$base/auth-status-$provider.err
  [ -f "$e" ] && { cat "$e" >&2; exit 1; }
  printf 'hermes: auth status failed for %s\n' "$provider" >&2; exit 1
fi
if [ "$action" = usage ]; then
  while [ $# -gt 0 ]; do
    if [ "$1" = "--provider" ]; then provider=$2; shift 2; else shift; fi
  done
  f=$base/usage-$provider
  [ -f "$f" ] && { cat "$f"; exit 0; }
  printf 'hermes: usage failed for %s\n' "$provider" >&2; exit 1
fi
printf 'hermes: unexpected %s\n' "$*" >&2; exit 9
EOF

# The stand-in claude prints the planted status for $HOME and nothing else.
cat > "$bin/claude" <<'EOF'
#!/bin/sh
log=${HERMES_FAKE_LOG:-/dev/null}
printf 'claude %s home=%s\n' "$*" "${HOME:-}" >> "$log"
[ "$1" = auth ] && [ "$2" = status ] || { echo "claude: unexpected $*" >&2; exit 9; }
f=$HOME/claude-auth-status
[ -f "$f" ] && { cat "$f"; exit 0; }
printf '{"loggedIn": false, "authMethod": "none", "apiProvider": "firstParty"}\n'; exit 1
EOF
chmod 755 "$bin/hermes" "$bin/claude"

export PATH="$bin:$PATH"
export HERMES_FAKE_DIR=$tmp/fake HERMES_FAKE_LOG=$tmp/calls.log
data=$tmp/data
mkdir -p "$data"

plant() { # plant <profile> <file> <text>
  d=$HERMES_FAKE_DIR/$1; mkdir -p "$d"; printf '%s\n' "$3" > "$d/$2"; }

write_cfg() { # write_cfg <profile> <text>
  if [ "$1" = default ]; then dest=$data/config.yaml; else mkdir -p "$data/profiles/$1"; dest=$data/profiles/$1/config.yaml; fi
  printf '%s\n' "$2" > "$dest"; }

run() { # run <args...>  -> writes $out $err and sets $rc
  out=$tmp/out; err=$tmp/err
  python3 "$script" --root "$data" --hermes "$bin/hermes" --claude "$bin/claude" --timeout 10 "$@" >"$out" 2>"$err"
  rc=$?; }

SECRET='SYNTHETIC_key_value_1234567890'
LEAK='token=SyntheticLeak1234567890'

# --- a healthy fleet: every check ok, exit 0, and --notify prints nothing ---
write_cfg builder 'model: {provider: omniroute, default: openrouter/deepseek/deepseek-v4.1-flash-1214}
providers: {omniroute: {api: http://omniroute-llm:20128/v1, key_env: OPENAI_API_KEY}}
fallback_model: [{provider: xai-oauth, model: grok-4.7}, {provider: omniroute, model: local-first}]'
plant builder auth-list-xai-oauth "xai-oauth (1 credentials):
  #1  account  oauth id=abc priority=0"
plant builder auth-status-xai-oauth "xai-oauth: logged in
  auth_type: oauth
  expires_at: 2099-01-01T00:00:00Z"
write_cfg verifier 'model: {provider: claude-subscription-directsdk-experimental, default: sonnet}
providers: {omniroute: {api: http://omniroute-llm:20128/v1, key_env: OPENAI_API_KEY}}
fallback_model: [{provider: openai-codex, model: gpt-6-sol}, {provider: omniroute, model: openrouter/qwen/qwen3-coder}]'
mkdir -p "$data/profiles/verifier/home"
printf '%s\n' '{"loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty"}' \
  > "$data/profiles/verifier/home/claude-auth-status"
plant verifier auth-list-openai-codex "openai-codex (1 credentials):
  #1  account  oauth id=abc priority=0"
plant verifier auth-status-openai-codex "openai-codex: logged in
  expires_at: 2099-01-01T00:00:00Z"
plant verifier auth-status-claude-subscription-directsdk-experimental "claude-subscription-directsdk-experimental: logged out"
plant verifier usage-openai-codex '{"provider": "openai-codex", "windows": [{"label": "5h", "used_percent": 12, "resets_at": null}, {"label": "7d", "used_percent": 40, "resets_at": "2099-01-01T00:00:00Z"}], "unavailable_reason": null}'
OPENAI_API_KEY=$SECRET run --json --profile builder --profile verifier
check "$rc" "healthy fleet exits 0 (rc=$rc, $(cat "$err"))"
python3 - "$out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
assert doc["counts"]["fail"] == 0, doc
assert doc["counts"]["unknown"] == 0, doc
assert doc["counts"]["ok"] == 9, doc["counts"]
PY
check "$?" "healthy fleet: 9 ok, nothing failed or unknown"
if grep -q "$SECRET" "$out" "$err"; then bad=$((bad + 1)); echo "FAIL: planted key leaked" >&2; else ok=$((ok + 1)); fi
: > "$tmp/calls.log"
OPENAI_API_KEY=$SECRET run --notify --profile builder --profile verifier
check_rc 0 "healthy --notify exits 0"
if [ "$(wc -c < "$out" | tr -d ' ')" = 0 ]; then ok=$((ok + 1)); else bad=$((bad + 1)); echo "FAIL: healthy --notify printed $(wc -c < "$out") bytes" >&2; fi
OPENAI_API_KEY=$SECRET run --profile builder --profile verifier
check_rc 0 "healthy default (cron) mode exits 0"
if [ "$(wc -c < "$out" | tr -d ' ')" = 0 ]; then ok=$((ok + 1)); else bad=$((bad + 1)); echo "FAIL: healthy cron run was not silent" >&2; fi

# --- failures: logged out, exhausted, quota full, claude logged out, expiring grant ---
plant builder auth-status-xai-oauth "xai-oauth: logged out (No xAI OAuth credentials stored.)"
plant verifier auth-list-openai-codex "openai-codex (1 credentials):
  #1  account  oauth id=abc priority=0 rate-limited usage limit (429) (3h left)"
plant verifier usage-openai-codex '{"provider": "openai-codex", "windows": [{"label": "5h", "used_percent": 100, "resets_at": null}, {"label": "7d", "used_percent": 10, "resets_at": null}], "unavailable_reason": null}'
printf '%s\n' '{"loggedIn": false, "authMethod": "none", "apiProvider": "firstParty"}' \
  > "$data/profiles/verifier/home/claude-auth-status"
OPENAI_API_KEY=$SECRET run --json --profile builder --profile verifier
check_rc 1 "failures exit 1 in --json mode"
python3 - "$out" "$data" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
data = sys.argv[2]
fails = {(r["profile"], r["provider"], r["check"]): r for r in doc["failures"]}
need = [("builder", "xai-oauth", "credential"), ("verifier", "openai-codex", "credential"),
        ("verifier", "openai-codex", "quota"), ("verifier", "claude-subscription-directsdk-experimental", "claude")]
missing = [k for k in need if k not in fails]
assert not missing, (missing, list(fails))
assert fails[need[0]]["fix"] == "hermes -p builder auth add xai-oauth --type oauth"
assert fails[need[2]]["fix"].startswith("wait for the quota window")
assert fails[need[3]]["fix"] == f"HOME={data}/profiles/verifier/home claude auth login --claudeai"
# the quota check still reports the healthy window
assert any(r["check"] == "quota" and r["status"] == "ok" and "7d" in r["detail"] for r in doc["rows"])
PY
check "$?" "each failure names the right owner fix"

# the notification names the failures and the fixes, and stays silent about the healthy rows
OPENAI_API_KEY=$SECRET run --notify --profile builder --profile verifier
check_rc 0 "--notify exits 0 on failure (stdout is the notification)"
if grep -q "xai-oauth" "$out" && grep -q "100% used" "$out" && grep -q "claude auth login" "$out"; then ok=$((ok + 1)); else bad=$((bad + 1)); echo "FAIL: notify missed a failure" >&2; fi
if grep -q "omniroute" "$out"; then bad=$((bad + 1)); echo "FAIL: notify mentioned a healthy provider" >&2; else ok=$((ok + 1)); fi
OPENAI_API_KEY=$SECRET run --profile builder --profile verifier
check_rc 0 "default (cron) mode exits 0 on failure"
if grep -q "xai-oauth" "$out"; then ok=$((ok + 1)); else bad=$((bad + 1)); echo "FAIL: default cron mode printed no summary on failure" >&2; fi

# --- a secret planted in every command's output never reaches the report ---
plant builder auth-status-xai-oauth "xai-oauth: logged out (bad token token=SyntheticLeak1234567890)"
plant verifier auth-status-openai-codex "openai-codex: logged in
  expires_at: 2099-01-01T00:00:00Z
  access_token: $LEAK"
plant verifier usage-openai-codex "{\"provider\": \"openai-codex\", \"windows\": [{\"label\": \"5h\", \"used_percent\": 100}, {\"label\": \"token=$LEAK\", \"used_percent\": 5}], \"unavailable_reason\": null}"
printf '%s\n' "{\"loggedIn\": true, \"authMethod\": \"api-key $LEAK\", \"apiProvider\": \"firstParty\"}" \
  > "$data/profiles/verifier/home/claude-auth-status"
OPENAI_API_KEY=$SECRET run --json --profile builder --profile verifier
if grep -q "$SECRET" "$out" "$err" || grep -q "$LEAK" "$out" "$err"; then
  bad=$((bad + 1)); echo "FAIL: a planted secret reached the output" >&2
else ok=$((ok + 1)); fi
if grep -q "<redacted>" "$out"; then ok=$((ok + 1)); else bad=$((bad + 1)); echo "FAIL: nothing was redacted" >&2; fi

# --- verifier falling back onto builder's model family is a failure; a different family is not ---
write_cfg builder 'model: {provider: omniroute, default: openrouter/deepseek/deepseek-v4.1-flash-1214}
providers: {omniroute: {key_env: OPENAI_API_KEY}}'
write_cfg verifier 'model: {provider: claude-subscription-directsdk-experimental, default: sonnet}
providers: {omniroute: {key_env: OPENAI_API_KEY}}
fallback_model: [{provider: omniroute, model: openrouter/deepseek/deepseek-v4.1-flash-1214}, {provider: xai-oauth, model: grok-4.7}]'
printf '%s\n' '{"loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty"}' \
  > "$data/profiles/verifier/home/claude-auth-status"
OPENAI_API_KEY=present run --json --no-usage --profile builder --profile verifier
python3 - "$out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
rows = [r for r in doc["rows"] if r["check"] == "fallback-family"]
assert len(rows) == 1 and rows[0]["status"] == "fail" and "deepseek" in rows[0]["detail"], rows
assert "profiles/verifier/config.yaml" in rows[0]["fix"], rows[0]["fix"]
PY
check "$?" "verifier fallback onto builder's family fails (a shared non-primary fallback is not flagged)"
write_cfg verifier 'model: {provider: claude-subscription-directsdk-experimental, default: sonnet}
providers: {omniroute: {key_env: OPENAI_API_KEY}}
fallback_model: [{provider: omniroute, model: openrouter/qwen/qwen3-coder}]'
OPENAI_API_KEY=present run --json --no-usage --profile builder --profile verifier
python3 - "$out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
assert not [r for r in doc["rows"] if r["check"] == "fallback-family"], doc["rows"]
PY
check "$?" "a different fallback family is not flagged"

# --- claude is asked with HOME at the profile's home, and an api-key login is a failure ---
if grep -q "claude auth status home=$data/profiles/verifier/home" "$tmp/calls.log"; then ok=$((ok + 1)); else
  bad=$((bad + 1)); echo "FAIL: claude was not run with the profile home" >&2; fi
printf '%s\n' '{"loggedIn": true, "authMethod": "api-key", "apiProvider": "firstParty"}' \
  > "$data/profiles/verifier/home/claude-auth-status"
OPENAI_API_KEY=present run --json --no-usage --profile verifier
python3 - "$out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
rows = [r for r in doc["rows"] if r["check"] == "claude"]
assert len(rows) == 1 and rows[0]["status"] == "fail" and "api-key" in rows[0]["detail"], rows
PY
check "$?" "a claude api-key login is a failure"

# --- an expired claude login and a soon-expiring grant both fail ---
write_cfg verifier 'model: {provider: claude-subscription-directsdk-experimental, default: sonnet}
providers: {omniroute: {key_env: OPENAI_API_KEY}}
fallback_model: [{provider: openai-codex, model: gpt-6-sol}, {provider: omniroute, model: openrouter/qwen/qwen3-coder}]'
printf '%s\n' '{"loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty", "loginExpiresAt": "2020-01-01T00:00:00Z"}' \
  > "$data/profiles/verifier/home/claude-auth-status"
plant verifier auth-status-openai-codex "openai-codex: logged in
  expires_at: 2020-01-01T00:00:00Z"
plant verifier auth-list-openai-codex "openai-codex (1 credentials):
  #1  account  oauth id=abc priority=0"
OPENAI_API_KEY=present run --json --no-usage --profile verifier
python3 - "$out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
got = {(r["check"], r["status"]) for r in doc["rows"]}
assert ("claude", "fail") in got and ("grant", "fail") in got, got
PY
check "$?" "expired claude login and expired grant both fail"

# --- a missing command is unknown, not a pass ---
printf '%s\n' '{"loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty"}' \
  > "$data/profiles/verifier/home/claude-auth-status"
OPENAI_API_KEY=present run --json --no-usage --profile verifier --hermes "$tmp/no-such-hermes"
python3 - "$out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
assert doc["counts"]["fail"] == 0 and doc["counts"]["unknown"] > 0, doc["counts"]
assert all("not found" in r["detail"] for r in doc["rows"] if r["status"] == "unknown" and r["provider"] == "openai-codex"), doc
PY
check "$?" "a missing hermes is unknown, not a failure"
check_rc 0 "unknown-only still exits 0 so the cron stays quiet"

# --- a missing key_env value fails and names the variable, not its contents ---
env -u OPENAI_API_KEY python3 "$script" --root "$data" --hermes "$bin/hermes" --claude "$bin/claude" \
  --timeout 10 --json --no-usage --profile builder >"$out" 2>"$err"; rc=$?
check_rc 1 "a missing key exits 1"
python3 - "$out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
rows = [r for r in doc["rows"] if r["provider"] == "omniroute"]
assert len(rows) == 1 and rows[0]["status"] == "fail" and "OPENAI_API_KEY" in rows[0]["detail"], rows
assert "vps-host.sh secrets" in rows[0]["fix"], rows[0]["fix"]
PY
check "$?" "a missing key_env fails and names the variable"

# --- a synthetic provider error never reaches output; token-shaped and bearer-shaped text is redacted ---
rm -rf "$data"/profiles/* "$data"/config.yaml
rm -rf "$HERMES_FAKE_DIR"
HEX_TOKEN='9f8e7d6c5b4a39281706f5e4d3c2b1a09f8e7d6c5b4a39281706f5e4d3c2b1a0'
BEARER_TOKEN='SyntheticBearerToken1234567890'
write_cfg builder 'model: {provider: xai-oauth, default: grok-4.7}'
plant builder auth-status-xai-oauth.err "provider exploded: Authorization: Bearer $BEARER_TOKEN hex=$HEX_TOKEN host=192.0.2.5"
write_cfg verifier 'model: {provider: claude-subscription-directsdk-experimental, default: sonnet}'
mkdir -p "$data/profiles/verifier/home"
printf '%s\n' "{\"loggedIn\": true, \"authMethod\": \"Bearer $BEARER_TOKEN $HEX_TOKEN\", \"apiProvider\": \"firstParty\"}" \
  > "$data/profiles/verifier/home/claude-auth-status"
OPENAI_API_KEY=present run --json --profile builder --profile verifier
leaked=0
for needle in "$HEX_TOKEN" "$BEARER_TOKEN" "provider exploded" "192.0.2.5"; do
  if grep -qF "$needle" "$out" "$err"; then leaked=1; echo "FAIL: synthetic provider error leaked: $needle" >&2; fi
done
check "$leaked" "provider error body and token-shaped/bearer-shaped text never reach output"
python3 - "$out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
builder = [r for r in doc["rows"] if r["profile"] == "builder" and r["check"] == "credential"]
assert len(builder) == 1 and builder[0]["status"] == "unknown", builder
assert "exited 1" in builder[0]["detail"], builder[0]
assert "detail" in builder[0] and builder[0]["detail"] == "`hermes auth status` exited 1", builder[0]
claude = [r for r in doc["rows"] if r["profile"] == "verifier" and r["check"] == "claude"]
assert len(claude) == 1 and claude[0]["status"] == "fail", claude
assert "<redacted>" in claude[0]["detail"], claude[0]
PY
check "$?" "provider failure keeps only allow-listed diagnostics and retained fields are redacted"
OPENAI_API_KEY=present run --notify --profile builder --profile verifier
check_rc 0 "--notify stays defined with a synthetic provider error"
if grep -qF "$HEX_TOKEN" "$out" "$err" || grep -qF "$BEARER_TOKEN" "$out" "$err" || grep -qF "192.0.2.5" "$out" "$err"; then
  bad=$((bad + 1)); echo "FAIL: synthetic token reached the notification" >&2
else ok=$((ok + 1)); fi

# --- a malformed or empty profile config is one unknown row; every other profile is still reported ---
rm -rf "$data"/profiles/* "$data"/config.yaml
rm -rf "$HERMES_FAKE_DIR"
write_cfg builder 'model: {provider: omniroute, default: openrouter/deepseek/deepseek-v4.1-flash-1214}
providers: {omniroute: {key_env: OPENAI_API_KEY}}'
write_cfg verifier 'model: [unterminated
providers: {oom: "FakeParserSecret123456"'
mkdir -p "$data/profiles/researcher" "$data/profiles/verifier" "$data/profiles/builder" "$data/profiles/analyst"
: > "$data/profiles/researcher/config.yaml"
printf '\377\376\000\200' > "$data/profiles/analyst/config.yaml"
OPENAI_API_KEY=present run --json --profile builder --profile verifier --profile researcher --profile analyst
if [ "$rc" = 0 ]; then ok=$((ok + 1)); else bad=$((bad + 1)); echo "FAIL: malformed/empty config changed the exit code (rc=$rc)" >&2; fi
if grep -q "Traceback" "$err" || [ -s "$err" ]; then bad=$((bad + 1)); echo "FAIL: malformed config wrote to stderr: $(head -1 "$err")" >&2; else ok=$((ok + 1)); fi
python3 - "$out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
rows = doc["rows"]
builder = [r for r in rows if r["profile"] == "builder"]
assert builder and all(r["status"] == "ok" for r in builder), builder
for profile in ("verifier", "researcher"):
    config = [r for r in rows if r["profile"] == profile and r["check"] == "config"]
    assert len(config) == 1 and config[0]["status"] == "unknown", (profile, config)
    assert config[0]["fix"].endswith(f"profiles/{profile}/config.yaml"), config[0]
    assert "FakeParserSecret123456" not in json.dumps(doc), profile
PY
check "$?" "malformed and empty configs are sanitized unknown rows; the healthy profile is still reported"
python3 - "$out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
rows = doc["rows"]
assert [r for r in rows if r["profile"] == "builder"] and all(
    r["status"] == "ok" for r in rows if r["profile"] == "builder"), rows
binary = [r for r in rows if r["profile"] == "analyst"]
assert len(binary) == 1 and binary[0]["check"] == "config" and binary[0]["status"] == "unknown", binary
assert binary[0]["detail"] == "config.yaml could not be read", binary[0]
assert binary[0]["fix"].endswith("profiles/analyst/config.yaml"), binary[0]
PY
check "$?" "a binary profile config is one sanitized unknown row and other profiles are still reported"
OPENAI_API_KEY=present run --profile builder --profile verifier --profile researcher --profile analyst
check_rc 0 "malformed config keeps the cron exit code defined"

# --- missing PyYAML: one re-exec under the fixed interpreter, never a loop, then one clear unknown row per profile ---
if [ "$(grep -cF '/opt/graphify-venv/bin/python3' "$script")" = 1 ]; then ok=$((ok + 1)); else
  bad=$((bad + 1)); echo "FAIL: the fixed re-exec interpreter path is not the single literal" >&2; fi
yaml_data=$tmp/yaml-data
mkdir -p "$yaml_data/profiles/builder" "$yaml_data/profiles/verifier"
printf '%s\n' 'model: {provider: omniroute, default: openrouter/deepseek/deepseek-v4.1-flash-1214}
providers: {omniroute: {key_env: OPENAI_API_KEY}}' > "$yaml_data/profiles/builder/config.yaml"
printf '%s\n' 'model: {provider: omniroute, default: openrouter/deepseek/deepseek-v4.1-flash-1214}
providers: {omniroute: {key_env: OPENAI_API_KEY}}' > "$yaml_data/profiles/verifier/config.yaml"
YAML_PY=$(command -v python3)
NO_YAML_PY=$tmp/no-yaml-venv/bin/python3
"$YAML_PY" -m venv --without-pip "$tmp/no-yaml-venv"
cat > "$tmp/reexec-with-yaml" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$tmp/reexec.log"
exec "$YAML_PY" "\$@"
EOF
cat > "$tmp/reexec-without-yaml" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$tmp/reexec.log"
exec "$NO_YAML_PY" "\$@"
EOF
chmod 755 "$tmp/reexec-with-yaml" "$tmp/reexec-without-yaml"
make_script() { # make_script <dest> <reexec interpreter>
  sed "s|^REEXEC_PYTHON = \"/opt/graphify-venv/bin/python3\"\$|REEXEC_PYTHON = \"$2\"|" "$script" > "$1"
}

OPENAI_API_KEY=present "$YAML_PY" -I "$script" --root "$yaml_data" --hermes "$bin/hermes" \
  --claude "$bin/claude" --timeout 10 --table --no-usage --profile builder --profile verifier \
  >"$tmp/yaml-normal.out" 2>"$tmp/yaml-normal.err"
normal_rc=$?
check_rc 0 "yaml-present table run exits 0"

make_script "$tmp/script-reexec.py" "$tmp/reexec-with-yaml"
if grep -qF "REEXEC_PYTHON = \"$tmp/reexec-with-yaml\"" "$tmp/script-reexec.py"; then ok=$((ok + 1)); else
  bad=$((bad + 1)); echo "FAIL: the re-exec test copy did not get the stub interpreter" >&2; fi
: > "$tmp/reexec.log"
env -u HERMES_CREDENTIAL_HEALTH_REEXEC OPENAI_API_KEY=present UNRELATED_ENV_VALUE=EnvShouldNotLeak98765 \
  "$NO_YAML_PY" -I "$tmp/script-reexec.py" --root "$yaml_data" --hermes "$bin/hermes" \
  --claude "$bin/claude" --timeout 10 --table --no-usage --profile builder --profile verifier \
  >"$tmp/reexec.out" 2>"$tmp/reexec.err"; rc=$?
check_rc "$normal_rc" "a missing yaml re-execs and keeps the normal exit code"
if cmp -s "$tmp/reexec.out" "$tmp/yaml-normal.out" && [ ! -s "$tmp/reexec.err" ]; then ok=$((ok + 1)); else
  bad=$((bad + 1)); echo "FAIL: normal output changed after the yaml re-exec" >&2; fi
if [ "$(wc -l < "$tmp/reexec.log" | tr -d ' ')" = 1 ]; then ok=$((ok + 1)); else
  bad=$((bad + 1)); echo "FAIL: the yaml re-exec ran $(wc -l < "$tmp/reexec.log") times, want 1" >&2; fi
if grep -qF -- "-I $tmp/script-reexec.py --root" "$tmp/reexec.log"; then ok=$((ok + 1)); else
  bad=$((bad + 1)); echo "FAIL: the yaml re-exec did not pass -I and the script arguments" >&2; fi
if grep -qF "EnvShouldNotLeak98765" "$tmp/reexec.out" "$tmp/reexec.err" \
  || grep -qF "HERMES_CREDENTIAL_HEALTH_REEXEC" "$tmp/reexec.out" "$tmp/reexec.err"; then
  bad=$((bad + 1)); echo "FAIL: the re-exec leaked an environment value into output" >&2
else ok=$((ok + 1)); fi

make_script "$tmp/script-missing.py" "$tmp/missing/python3"
"$NO_YAML_PY" -I "$tmp/script-missing.py" --root "$yaml_data" --hermes "$bin/hermes" \
  --claude "$bin/claude" --timeout 10 --json --no-usage --profile builder --profile verifier \
  >"$tmp/missing.out" 2>"$tmp/missing.err"; rc=$?
check_rc 0 "a missing re-exec interpreter keeps the defined exit code"
if [ ! -s "$tmp/missing.err" ]; then ok=$((ok + 1)); else
  bad=$((bad + 1)); echo "FAIL: a missing re-exec interpreter wrote to stderr: $(head -1 "$tmp/missing.err")" >&2; fi
python3 - "$tmp/missing.out" <<'PY'
import json, sys
text = open(sys.argv[1]).read()
doc = json.loads(text)
assert doc["profiles"] == ["builder", "verifier"], doc["profiles"]
assert doc["counts"] == {"ok": 0, "fail": 0, "unknown": 2}, doc["counts"]
assert len(doc["rows"]) == 2, doc["rows"]
for row in doc["rows"]:
    assert row["check"] == "config" and row["status"] == "unknown", row
    assert row["detail"] == "yaml parser unavailable", row
assert "could not be read" not in text, text
PY
check "$?" "a missing re-exec interpreter reports one yaml parser unavailable row per profile"

: > "$tmp/reexec.log"
env HERMES_CREDENTIAL_HEALTH_REEXEC=1 "$NO_YAML_PY" -I "$tmp/script-reexec.py" \
  --root "$yaml_data" --hermes "$bin/hermes" --claude "$bin/claude" --timeout 10 --json \
  --no-usage --profile builder --profile verifier >"$tmp/marked.out" 2>"$tmp/marked.err"; rc=$?
check_rc 0 "a pre-set re-exec marker keeps the defined exit code"
if [ ! -s "$tmp/reexec.log" ]; then ok=$((ok + 1)); else
  bad=$((bad + 1)); echo "FAIL: a pre-set re-exec marker still re-executed" >&2; fi
python3 - "$tmp/marked.out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
assert len(doc["rows"]) == 2, doc["rows"]
assert all(r["detail"] == "yaml parser unavailable" for r in doc["rows"]), doc["rows"]
PY
check "$?" "a pre-set re-exec marker falls back to the yaml parser unavailable row"

make_script "$tmp/script-no-yaml.py" "$tmp/reexec-without-yaml"
: > "$tmp/reexec.log"
env -u HERMES_CREDENTIAL_HEALTH_REEXEC timeout 15 "$NO_YAML_PY" -I "$tmp/script-no-yaml.py" \
  --root "$yaml_data" --hermes "$bin/hermes" --claude "$bin/claude" --timeout 10 --json \
  --no-usage --profile builder --profile verifier >"$tmp/noyaml-target.out" 2>"$tmp/noyaml-target.err"; rc=$?
check_rc 0 "an interpreter without yaml after re-exec keeps the defined exit code"
if [ "$(wc -l < "$tmp/reexec.log" | tr -d ' ')" = 1 ]; then ok=$((ok + 1)); else
  bad=$((bad + 1)); echo "FAIL: the loop guard let re-exec run $(wc -l < "$tmp/reexec.log") times" >&2; fi
python3 - "$tmp/noyaml-target.out" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
assert len(doc["rows"]) == 2, doc["rows"]
assert all(r["check"] == "config" and r["status"] == "unknown" for r in doc["rows"]), doc["rows"]
assert all(r["detail"] == "yaml parser unavailable" for r in doc["rows"]), doc["rows"]
PY
check "$?" "an interpreter without yaml after re-exec reports the fallback rows"
env -u HERMES_CREDENTIAL_HEALTH_REEXEC "$NO_YAML_PY" -I "$tmp/script-missing.py" --root "$yaml_data" \
  --hermes "$bin/hermes" --claude "$bin/claude" --timeout 10 --no-usage \
  --profile builder --profile verifier >"$tmp/missing-cron.out" 2>"$tmp/missing-cron.err"; rc=$?
check_rc 0 "the fallback keeps the cron exit code"
if [ ! -s "$tmp/missing-cron.out" ] && [ ! -s "$tmp/missing-cron.err" ]; then ok=$((ok + 1)); else
  bad=$((bad + 1)); echo "FAIL: the fallback was not silent in cron mode" >&2; fi

# --- default's claude HOME is the data root; a named profile keeps profiles/<name>/home ---
# A file at <root>/home must not satisfy default: that directory is the false alarm.
rm -rf "${data:?}/profiles" "${data:?}/home" "${data:?}/config.yaml" "${data:?}/claude-auth-status"
mkdir -p "$data/home" "$data/profiles/architect/home"
write_cfg default 'model: {provider: claude-subscription-directsdk-experimental, default: sonnet}'
printf '%s\n' '{"loggedIn": false, "authMethod": "none", "apiProvider": "firstParty"}' \
  > "$data/claude-auth-status"
printf '%s\n' '{"loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty"}' \
  > "$data/home/claude-auth-status"
write_cfg architect 'model: {provider: claude-subscription-directsdk-experimental, default: sonnet}'
printf '%s\n' '{"loggedIn": false, "authMethod": "none", "apiProvider": "firstParty"}' \
  > "$data/profiles/architect/home/claude-auth-status"
: > "$tmp/calls.log"
run --json --no-usage --profile default --profile architect
python3 - "$out" "$data" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
root = sys.argv[2]
rows = {(r["profile"], r["check"]): r for r in doc["rows"]}
default = rows[("default", "claude")]
named = rows[("architect", "claude")]
assert default["status"] == "fail", default
assert default["detail"] == "claude reports loggedIn false", default
assert default["fix"] == f"HOME={root} claude auth login --claudeai", default["fix"]
assert named["status"] == "fail", named
assert named["fix"] == f"HOME={root}/profiles/architect/home claude auth login --claudeai", named["fix"]
PY
check "$?" "default claude HOME is the data root and architect keeps profiles/<name>/home"
if grep -qx "claude auth status home=$data" "$tmp/calls.log"; then ok=$((ok + 1)); else
  bad=$((bad + 1)); echo "FAIL: default claude probe HOME was not the data root" >&2; fi
if grep -qx "claude auth status home=$data/profiles/architect/home" "$tmp/calls.log"; then ok=$((ok + 1)); else
  bad=$((bad + 1)); echo "FAIL: architect claude probe HOME changed" >&2; fi
if grep -qx "claude auth status home=$data/home" "$tmp/calls.log"; then
  bad=$((bad + 1)); echo "FAIL: default claude probe used <root>/home" >&2
else ok=$((ok + 1)); fi
run --no-usage --profile default --profile architect
check_rc 0 "default cron mode still exits 0 when claude homes differ"
if grep -qx "  fix: HOME=$data claude auth login --claudeai" "$out"; then ok=$((ok + 1)); else
  bad=$((bad + 1)); echo "FAIL: printed default fix is not the data root" >&2; fi
if grep -qx "  fix: HOME=$data/profiles/architect/home claude auth login --claudeai" "$out"; then ok=$((ok + 1)); else
  bad=$((bad + 1)); echo "FAIL: printed architect fix changed" >&2; fi
if grep -q "HOME=$data/home claude auth login" "$out"; then
  bad=$((bad + 1)); echo "FAIL: printed fix still points default at <root>/home" >&2
else ok=$((ok + 1)); fi

# --- the role wiring: on by default with local delivery, guarded, and pointed at the verifier profile ---
def=$(sed -n '/^vps_app_host_credential_health_enabled:/,/^vps_app_host_credential_health_deliver:/p' "$role/defaults/main.yml")
printf '%s\n' "$def" | grep -q 'vps_app_host_credential_health_enabled: true' \
  && ok=$((ok + 1)) || { bad=$((bad + 1)); echo "FAIL: credential health is not on by default" >&2; }
printf '%s\n' "$def" | grep -q 'vps_app_host_credential_health_deliver: local' \
  && ok=$((ok + 1)) || { bad=$((bad + 1)); echo "FAIL: credential health does not default to local delivery" >&2; }
printf '%s\n' "$def" | grep -q '^vps_app_host_credential_health_path: /home/hermes/data/profiles/verifier/scripts/hermes_credential_health.py$' \
  && ok=$((ok + 1)) || { bad=$((bad + 1)); echo "FAIL: the script is not in the verifier profile's scripts folder" >&2; }
grep -q 'hermes, -p, verifier, cron, list' "$role/tasks/ops_bridges.yml" \
  && ok=$((ok + 1)) || { bad=$((bad + 1)); echo "FAIL: the cron list is not on the verifier profile" >&2; }
grep -q '\-\-no-agent' "$role/tasks/ops_bridges.yml" \
  && ok=$((ok + 1)) || { bad=$((bad + 1)); echo "FAIL: the cron job is not no-agent" >&2; }
python3 - "$root/hosts/vps-apps/hermes/profiles/verifier/cron/jobs.json" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
job = doc["jobs"][0]
assert job["id"] == "credential-health" and job["no_agent"] is True and job["state"] == "paused" \
    and job["enabled"] is False and job["script"] == "hermes_credential_health.py", job
PY
check "$?" "verifier ships the credential-health job paused"
python3 "$script" --schedule '15 */6 * * *' >/dev/null && ok=$((ok + 1)) || { bad=$((bad + 1)); echo "FAIL: valid schedule rejected" >&2; }
python3 "$script" --schedule 'not a schedule' >/dev/null 2>&1 && { bad=$((bad + 1)); echo "FAIL: bad schedule accepted" >&2; } || ok=$((ok + 1))

printf 'credential-health: %d ok, %d fail\n' "$ok" "$bad"
[ "$bad" = 0 ]
