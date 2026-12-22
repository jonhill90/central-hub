#!/bin/bash
# /usr/local/libexec/agent-box/hermes-c1-ops.sh: the scoped write lane for Hermes on c1. It runs
# as user `keys`; the kubeconfig sits in /etc/agent-keys (service account hermes-c1-ops in
# namespace hermes-agent only, Role hermes-c1-ops in hosts/kubernetes/home/c1/apps/hermes-agent/
# values-c1.yaml). Installed by the agent_box role; root owns it.
#   hermes-c1-ops status
#   hermes-c1-ops apply-drill
#   age -d -i <identity-file> hermes-move-<utc>.tar.age | hermes-c1-ops exec-import
#   hermes-c1-ops apply-restore
#   hermes-c1-ops exec-restore <YYYYMMDDTHHMMSSZ>
#   hermes-c1-ops exec-smoke
#   hermes-c1-ops inference-probe
#   hermes-c1-ops cleanup-drill
#   hermes-c1-ops cleanup-restore
#   hermes-c1-ops logs <pod>
# Each action maps to one fixed kubectl command. The wrapper accepts no flags, no extra
# arguments, no namespace other than hermes-agent, no secrets verb and never the live
# pilot claim (hermes-agent or hermes-agent-live) as a target. The only variable arguments
# are the restore snapshot stamp (UTC, YYYYMMDDTHHMMSSZ) and a pod name for logs.
set -euo pipefail
umask 077

work=/var/lib/agent-box
config=/etc/agent-keys/hermes-c1-ops.kubeconfig
manifests=/usr/local/libexec/agent-box/hermes-c1-ops-manifests
kubectl=/usr/local/bin/kubectl
export HOME=$work PATH=/usr/local/bin:/usr/bin:/bin KUBECTL_KUBERC=false   # no kuberc aliases or defaults
unset KUBECONFIG

ns=hermes-agent
drill_pod=hermes-move-import
drill_configmap=hermes-move-import
drill_pvc=hermes-agent-drill
restore_pod=hermes-restore-drill
restore_configmap=hermes-restore
restore_pvc=hermes-agent-restore

die() { echo "hermes-c1-ops: $*" >&2; exit 2; }

usage() {
  die "usage: hermes-c1-ops status|apply-drill|exec-import|apply-restore|exec-restore <stamp>|exec-smoke|inference-probe|cleanup-drill|cleanup-restore|logs <pod>"
}

need_config() {
  [[ -f $config ]] || die "$config is missing; put it there through the keys wrapper (hermes-c1-ops)"
}

need_manifest() {
  [[ -f $manifests/$1 ]] || die "$manifests/$1 is missing; install it through the agent_box role"
}

[[ $# -ge 1 ]] || usage
action=$1
shift

case $action in
  *secret*) die "'$action' is not allowed; this wrapper has no secrets verb" ;;
esac

# Refuse every flag, every path traversal and any attempt to name the live pilot claim.
for a in "$action" "$@"; do
  case $a in
    -*) die "flags are not accepted: $a" ;;
  esac
  case $a in
    hermes-agent | hermes-agent-live | pvc/hermes-agent | pvc/hermes-agent-live)
      die "the live pilot claim is never a target: $a" ;;
  esac
  case $a in
    *..*) die "path traversal is not accepted: $a" ;;
  esac
done

case $action in
  status)
    [[ $# -eq 0 ]] || die "status takes no arguments"
    need_config
    cd "$work"
    exec "$kubectl" --kubeconfig "$config" --request-timeout=30s \
      get pods,pvc,deploy,cronjob,job -n "$ns" -o wide
    ;;

  apply-drill)
    [[ $# -eq 0 ]] || die "apply-drill takes no arguments"
    need_config
    need_manifest import-pod-c1-drill.yaml
    cd "$work"
    exec "$kubectl" --kubeconfig "$config" --request-timeout=60s \
      apply -n "$ns" -f "$manifests/import-pod-c1-drill.yaml"
    ;;

  exec-import)
    [[ $# -eq 0 ]] || die "exec-import takes no arguments; the bundle arrives on stdin"
    need_config
    cd "$work"
    exec "$kubectl" --kubeconfig "$config" --request-timeout=600s \
      exec -i -n "$ns" "$drill_pod" -- python3 -I /opt/move/import_main.py --extract - --home /opt/data
    ;;

  apply-restore)
    [[ $# -eq 0 ]] || die "apply-restore takes no arguments"
    need_config
    need_manifest restore-c1-backup-pod.yaml
    cd "$work"
    exec "$kubectl" --kubeconfig "$config" --request-timeout=60s \
      apply -n "$ns" -f "$manifests/restore-c1-backup-pod.yaml"
    ;;

  exec-restore)
    [[ $# -eq 1 ]] || die "exec-restore takes exactly one UTC stamp (YYYYMMDDTHHMMSSZ)"
    stamp=$1
    [[ $stamp =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || die "bad stamp '$stamp'; expected YYYYMMDDTHHMMSSZ"
    need_config
    cd "$work"
    exec "$kubectl" --kubeconfig "$config" --request-timeout=600s \
      exec -n "$ns" "$restore_pod" -- python3 -I /opt/move/restore_main.py \
        --source "/opt/source/backups/$stamp" --home /opt/data
    ;;

  exec-smoke)
    [[ $# -eq 0 ]] || die "exec-smoke takes no arguments"
    need_config
    cd "$work"
    exec "$kubectl" --kubeconfig "$config" --request-timeout=600s \
      exec -n "$ns" "$drill_pod" -- python3 -I /opt/move/import_main.py --role smoke --home /opt/data
    ;;

  inference-probe)
    [[ $# -eq 0 ]] || die "inference-probe takes no arguments"
    need_config
    # One minimal live OpenRouter chat completion inside the running Deployment. The
    # script reads OPENROUTER_API_KEY from the pod's env, requests the fixed allowlisted
    # probe model ("deepseek/deepseek-v4.1-flash-1214"), and prints only the HTTP status, whether the
    # response model matched that fixed literal, and the latency in milliseconds; it
    # never prints the key, headers, request body, response body, env fallback, or raw
    # response model field.
    probe=$(cat <<'PY'
import json, os, time, urllib.error, urllib.request

PROBE_MODEL = "deepseek/deepseek-v4.1-flash-1214"
started = time.monotonic()
# Sentinel status=0 indicates missing OPENROUTER_API_KEY or a transport/request error.
key = os.environ.get("OPENROUTER_API_KEY")
if not key:
    latency = int((time.monotonic() - started) * 1000)
    print(f"inference-probe: status=0 model_matched=false latency_ms={latency}")
    raise SystemExit(1)
body = json.dumps({
    "model": PROBE_MODEL,
    "messages": [{"role": "user", "content": "ping"}],
    "max_tokens": 1,
}).encode("utf-8")
req = urllib.request.Request(
    "https://openrouter.ai/api/v1/chat/completions",
    data=body,
    headers={"Authorization": "Bearer " + key, "Content-Type": "application/json"},
    method="POST",
)
try:
    with urllib.request.urlopen(req, timeout=30) as resp:
        status = int(resp.status)
        raw = resp.read(65536)
except urllib.error.HTTPError as exc:
    status = int(exc.code)
    raw = b""
except Exception:
    status = 0
    raw = b""
latency = int((time.monotonic() - started) * 1000)
model_matched = False
try:
    doc = json.loads(raw.decode("utf-8"))
    value = doc.get("model") if isinstance(doc, dict) else None
    if isinstance(value, str) and "sk-" not in value and value == PROBE_MODEL:
        model_matched = True
except Exception:
    model_matched = False
matched_str = "true" if model_matched else "false"
print(f"inference-probe: status={status} model_matched={matched_str} latency_ms={latency}")
raise SystemExit(0 if status == 200 else 1)
PY
)
    cd "$work"
    exec "$kubectl" --kubeconfig "$config" --request-timeout=60s \
      exec -n "$ns" deploy/hermes-agent -- python3 -I -c "$probe"
    ;;

  cleanup-drill)
    [[ $# -eq 0 ]] || die "cleanup-drill takes no arguments"
    need_config
    cd "$work"
    exec "$kubectl" --kubeconfig "$config" --request-timeout=60s \
      delete -n "$ns" pod/"$drill_pod" configmap/"$drill_configmap" pvc/"$drill_pvc" --ignore-not-found
    ;;

  cleanup-restore)
    [[ $# -eq 0 ]] || die "cleanup-restore takes no arguments"
    need_config
    cd "$work"
    exec "$kubectl" --kubeconfig "$config" --request-timeout=60s \
      delete -n "$ns" pod/"$restore_pod" configmap/"$restore_configmap" pvc/"$restore_pvc" --ignore-not-found
    ;;

  logs)
    [[ $# -eq 1 ]] || die "logs takes exactly one pod name"
    pod=$1
    [[ $pod =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || die "bad pod name '$pod'"
    need_config
    cd "$work"
    exec "$kubectl" --kubeconfig "$config" --request-timeout=30s \
      logs -n "$ns" "$pod" --tail=200
    ;;

  *)
    usage ;;
esac
