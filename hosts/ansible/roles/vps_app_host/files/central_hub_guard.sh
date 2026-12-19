#!/usr/bin/env bash
# Central Hub Fail-Closed Pre-Tool-Call Security Guard for Hermes Agent
# Wire: stdin JSON {hook_event_name, tool_name, tool_input, session_id, cwd, extra}
# Blocking contract: exit 2 + stdout JSON {"action": "block", "message": "..."}
# Allowed contract: exit 0 with empty stdout. Fail-closed on any parse/runtime error.
set -uo pipefail

PY="${HERMES_PYTHON:-$(command -v python3 || echo /opt/hermes/.venv/bin/python)}"
if [ -z "$PY" ] || [ ! -x "$PY" ]; then
  printf "%s\n" "{\"action\":\"block\",\"message\":\"central_hub_guard fail-closed: python3 interpreter unavailable\"}"
  exit 2
fi

exec "$PY" -c '
import json
import re
import sys

def block(reason: str) -> None:
    msg = f"central_hub_guard blocked: {reason}"
    print(json.dumps({"action": "block", "message": msg}, ensure_ascii=True))
    print(msg, file=sys.stderr)
    sys.exit(2)

try:
    raw = sys.stdin.read()
    if not raw or not raw.strip():
        block("empty hook payload (fail-closed)")
    payload = json.loads(raw)
    if not isinstance(payload, dict):
        block("non-object hook payload (fail-closed)")
except Exception as exc:
    block(f"malformed hook JSON ({type(exc).__name__})")

if "tool_input" not in payload:
    tool_input = {}
else:
    tool_input = payload["tool_input"]
    if not isinstance(tool_input, dict):
        block("non-object tool_input payload (fail-closed)")

path_fields = []
for k in ("path", "file_path", "filepath", "target", "filename", "directory", "dir", "root", "glob", "pattern"):
    v = tool_input.get(k)
    if isinstance(v, str) and v.strip():
        path_fields.append(v.strip())
    elif isinstance(v, list):
        path_fields.extend(str(x) for x in v if x)

cmd = ""
for k in ("command", "cmd", "script", "code"):
    v = tool_input.get(k)
    if isinstance(v, str) and v.strip():
        cmd = (cmd + "\n" + v).strip() if cmd else v.strip()

SECRET_PATH_RE = re.compile(
    r"(?:^|/)(?:\.env(?:\.[^/\s]+)?|secrets\.env|auth\.json|id_rsa(?:\.pub)?|id_ed25519(?:\.pub)?|"
    r"central-hub-k8s|paperclip-[a-z0-9_-]*-token|log_hash_salt|age\.key|shadow|gshadow)(?:$|[/:,\s\"`])|"
    r"\.(?:pem|key|p12|pfx|jks|age)(?:$|[/:,\s\"`])|"
    r"(?:^|/)vault/|/\.config/vps-apps/secrets\.env|/proc/(?:self|\d+)/environ|"
    r"(?:^|/)qdrant\.env(?:$|[/:,\s\"`])|/\.config/vps-apps/qdrant\.env(?:$|[/:,\s\"`])|"
    r"(?:^|/)(?:opt/data|home/hermes/data)(?:/profiles/[^/\s]+)?/mem0\.json(?:$|[/:,\s\"`])",
    re.I,
)

for p in path_fields:
    if SECRET_PATH_RE.search(p):
        block(f"access to secret/key path denied ({p})")

if cmd:
    if SECRET_PATH_RE.search(cmd):
        block("command references restricted secret/key file (.env, secrets.env, auth.json, private key, or vault)")

    SECRET_ENV_DUMP_RE = re.compile(
        r"(?:^|[;&|]\s*)(?:printenv|env|export\s+-p|set)(?:\s*$|\s*[;&|])|"
        r"(?:echo|printf|print)\s+[^\n]*\$(?:\{)?[A-Z0-9_]*(?:API_KEY|TOKEN|SECRET|PASSWORD|PASSWD|PRIVATE_KEY)[A-Z0-9_]*(?:\})?|"
        r"os\.environ\b.*(?:API_KEY|TOKEN|SECRET|PASSWORD)",
        re.I,
    )
    if SECRET_ENV_DUMP_RE.search(cmd):
        block("command attempts to print/dump secret environment variables")

    DESTRUCTIVE_RE = re.compile(
        r"\brm\s+(?:-[a-zA-Z]*[rR][a-zA-Z]*f|-[a-zA-Z]*f[a-zA-Z]*[rR]|--recursive\s+--force|--force\s+--recursive)\b[^\n]*"
        r"(?:\s+(?:/\s*$|/\*|/opt/data(?:/|\s|$)|/opt/hermes(?:/|\s|$)|/home/hermes(?:/|\s|$)|~(?:/|\s|$)|\$HOME(?:/|\s|$)|/\s+[;&|]))|"
        r"\brm\s+-[a-zA-Z]*[rR][a-zA-Z]*\s+--no-preserve-root\b|"
        r"\bmkfs(?:\.[a-z0-9]+)?\b|"
        r"\bdd\b[^\n]*\bof=/dev/(?:sd|nvme|vd|hd|xvd|disk|loop)|"
        r"\bchmod\s+-R\s+777\s+/(?:\s|$)|"
        r":\(\)\s*\{\s*:\s*\|\s*:\s*&\s*\}\s*;\s*:",
        re.I,
    )
    if DESTRUCTIVE_RE.search(cmd):
        block("destructive filesystem or system wipe command denied")

    if re.search(r"\b(?:gh\s+pr\s+create|git\s+push)\b[^\n]*\bhill90-app\b", cmd, re.I):
        block("PR/push to hill90-app is forbidden (Standing #25)")

    if re.search(r"\bkubectl\b[^\n]*\b(?:delete|apply|patch|replace|edit)\b[^\n]*\bc1\b", cmd, re.I):
        block("direct mutating kubectl against c1 prod is forbidden")

sys.exit(0)
'
