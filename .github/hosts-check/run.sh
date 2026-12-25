#!/usr/bin/env bash
# Run the hosts checks (STD-0005). CI runs the same commands.
# Usage: .github/hosts-check/run.sh [terraform|ansible|manifests|identity|scripts|backup|proxy|plugin-pin|vps|vps-alma|openbao|all] [K/N]   (default: all)
# K/N (backup, ansible and proxy only) runs one shard of the job: see the shard note below.
# Needs: python3 with requirements.txt installed; tofu, tflint, kubeconform and helm on PATH, or
# TOOLS=<dir> holding them (install-tools.sh builds them); for ansible and manifests, the
# collections in hosts/ansible/requirements.yml (this script installs them when missing); for
# identity and proxy, docker (proxy: one that can run a privileged systemd container). vps and vps-alma
# (docs/specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md) need docker with compose and buildx, and vps
# sudo: vps changes the machine's Docker settings, network namespaces and DOCKER-USER chain, so it runs on
# a throwaway CI runner only, and `all` leaves the two out, as it leaves out plugin-pin. openbao (spec 0018) needs docker,
# or OPENBAO_BIN=<bao binary> to run the store without it, and helm (spec 0019); it fetches the app's vault code from
# GitHub unless APP_SRC is set. Starter-Hub's own checks live in its repository (D-0067).
# TOFU_PLUGIN_DIR=<dir> makes tofu init read providers from that folder instead of the registry,
# for machines that can't download them; the copies then skip the lock file's hash check.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
here=$root/.github/hosts-check
tools=${TOOLS:-$here/.tools/bin}
[ -d "$tools" ] && PATH="$tools:$PATH"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Shards (D-0019's CI speed note): `run.sh <job> K/N` runs every N-th test suite of the job, starting at the K-th, so the
# job can be split over N runners. Every suite belongs to exactly one K by its position, so the N shards together run
# each suite once. The steps that are not test suites (syntax check, lint, python checks) run in shard 1 only. With no
# K/N everything runs, as before.
shard_k=1 shard_n=1 suite_i=0 suite_rr=0 suite_ran=0
if [[ -n ${2:-} ]]; then
  [[ ${2} =~ ^([1-9][0-9]*)/([1-9][0-9]*)$ ]] || { echo "run.sh: the shard is K/N, for example 2/3" >&2; exit 2; }
  shard_k=${BASH_REMATCH[1]} shard_n=${BASH_REMATCH[2]}
  (( shard_k <= shard_n )) || { echo "run.sh: shard $2: K is more than N" >&2; exit 2; }
fi
run_suite() {
  suite_ran=$((suite_ran + 1))
  # HOSTS_CHECK_LIST=1 prints the suites this shard would run, runs nothing (tests/test_run_shards.sh uses it).
  if [[ -n ${HOSTS_CHECK_LIST:-} ]]; then echo "suite: $*"; else "$@"; fi
}
# suite <command>: spread over the shards in turn (the light suites).
suite() {
  suite_i=$((suite_i + 1)) suite_rr=$((suite_rr + 1))
  if (( (suite_rr - 1) % shard_n + 1 == shard_k )); then run_suite "$@"; fi
}
# suite_in <shard> <command>: a heavy suite pinned to one shard (the shard number wraps when there are fewer shards), so
# the few slow suites do not land together by chance of their position.
suite_in() {
  local pin=$1; shift
  suite_i=$((suite_i + 1))
  if (( (pin - 1) % shard_n + 1 == shard_k )); then run_suite "$@"; fi
}
shard_report() { echo "run.sh: shard $shard_k/$shard_n ran $suite_ran of $suite_i test suites"; }

check_terraform() {
  # STD-0004 rules a script can see, with its own test cases.
  python3 "$here/check_hosts.py" "$root"
  bash "$here/tests/test_check_hosts.sh"
  # Native OpenTofu state encryption roundtrip (offline, built-in terraform_data).
  bash "$here/tests/test_opentofu_state_encryption.sh"
  tofu fmt -check -recursive -diff hosts/terraform
  local folder copy init_args=(-backend=false -input=false -no-color)
  [ -n "${TOFU_PLUGIN_DIR:-}" ] && init_args+=(-plugin-dir="$TOFU_PLUGIN_DIR")
  for folder in hosts/terraform/*/*/; do
    folder=${folder%/}
    ls "$folder"/*.tf >/dev/null 2>&1 || continue
    echo "== $folder"
    # Each folder runs in a copy, so .terraform/ never lands in the repo. tofu test can't import
    # under a mocked provider (OpenTofu 1.13 stops with "Importing is not supported in testing
    # context"), so the copy leaves out imports.tf. The rest of the folder is tested as written.
    copy="$work/$folder"
    mkdir -p "$copy"
    cp -r "$folder/." "$copy"
    rm -f "$copy/imports.tf"
    # Providers built from source locally don't match the lock file's hashes. CI keeps the lock.
    [ -n "${TOFU_PLUGIN_DIR:-}" ] && rm -f "$copy/.terraform.lock.hcl"
    # The shared VLAN file sits at the same path relative to the copy.
    mkdir -p "$work/hosts/ansible/inventories"
    cp -r hosts/ansible/inventories/. "$work/hosts/ansible/inventories"
    # The provider registry serves checksums from GitHub releases, which can return 504 for a while,
    # so init is tried 5 times with a growing wait, like the pip installs in hosts.yml.
    local try
    for try in 1 2 3 4 5; do
      (cd "$copy" && tofu init "${init_args[@]}" >/dev/null) && break
      [ "$try" = 5 ] && return 1
      sleep $((try * 15))
    done
    (cd "$copy" && tofu validate -no-color)
    (cd "$copy" && tflint --config "$here/tflint.hcl" --format compact)
    if ls "$copy"/tests/*.tftest.hcl >/dev/null 2>&1; then
      (cd "$copy" && tofu test -no-color)
    else
      echo "FAIL: $folder has no tests/*.tftest.hcl (STD-0005 rule 3)" >&2
      return 1
    fi
  done
  # The VPS rehearsal folder's real plan, with the real provider and a stand-in endpoint (spec 0016).
  bash "$here/tests/test_vps_rehearsal_plan.sh"
}

collections() {
  [[ -z ${HOSTS_CHECK_LIST:-} ]] || return 0
  [ -d hosts/ansible/collections/ansible_collections ] && return 0
  # Galaxy sometimes answers without its results list, and ansible-galaxy then keeps that broken
  # answer in its cache (seen in CI on 2026-11-08), so each try skips the cache and waits longer.
  local try
  for try in 1 2 3 4 5; do
    ansible-galaxy collection install --no-cache -r hosts/ansible/requirements.yml \
      -p hosts/ansible/collections >/dev/null && return 0
    [ "$try" = 5 ] && return 1
    sleep $((try * 15))
  done
}

ansible_syntax_all() {
  local playbook
  for playbook in hosts/ansible/playbooks/*.yml; do
    (cd hosts/ansible && ansible-playbook --syntax-check -i localhost, "${playbook#hosts/ansible/}")
  done
}
ansible_lint_all() {
  (cd hosts/ansible && ansible-lint --project-dir . -c "$here/ansible-lint.yml" playbooks roles)
}

check_ansible() {
  collections
  suite ansible_syntax_all
  suite ansible_lint_all
  suite python3 "$here/check-deny-rules.py"
  suite bash "$here/tests/test_box_apply_baseline.sh"
  suite python3 -I "$here/check-loop-labels.py" hosts/ansible/roles/agent_box/tasks
  suite bash "$here/tests/test_loop_labels.sh"
  suite bash "$here/tests/test_node_ports.sh"
  suite bash "$here/tests/test_grow_root.sh"
  suite bash "$here/tests/test_restore_check_log.sh"
  suite bash "$here/tests/test_check_realm_otp.sh"
  suite bash "$here/tests/test_proxmox_sso.sh"
  suite bash "$here/tests/test_proxmox_signin_check.sh"
  suite bash "$here/tests/test_agent_access_rights.sh"
  suite bash "$here/tests/test_iac_access_pools.sh"
  suite bash "$here/tests/test_web_shot_modes.sh"
  suite bash "$here/tests/test_lab_token.sh"
  suite bash "$here/tests/test_opnsense_sso_secret.sh"
  suite bash "$here/tests/test_sftp_key_carry.sh"
  suite bash "$here/tests/test_prod_lab_root.sh"
  suite bash "$here/tests/test_agent_browser.sh"
  suite bash "$here/tests/test_argocd_signin_check.sh"
  suite bash "$here/tests/test_grafana_signin_check.sh"
  suite bash "$here/tests/test_proxmox_host_workflow.sh"
  suite bash "$here/tests/test_inventory_wrapper.sh"
  suite bash "$here/tests/test_inventory_wiring.sh"
  suite bash "$here/tests/test_secrets_bundle_sealed.sh"
  suite bash "$here/tests/test_identity_external_secrets.sh"
  suite bash "$here/tests/test_identity_db_move.sh"
  suite bash "$here/tests/test_tailnet_stack_args.sh"
  suite bash "$here/tests/test_tailnet_stack_args.sh" tailnet-policy
  suite bash "$here/tests/test_tailnet_policy_log.sh"
  suite bash "$here/tests/test_tailnet_policy_sections.sh"
  suite bash "$here/tests/test_tailnet_policy_ledger.sh"
  suite bash "$here/tests/test_tailnet_policy_ssh_guard.sh"
  suite bash "$here/tests/test_tailnet_stack_ledger.sh"
  suite bash "$here/tests/test_proxmox_host_args.sh"
  suite bash "$here/tests/test_opnsense_prod_args.sh"
  suite bash "$here/tests/test_opnsense_guard_playbook.sh"
  suite bash "$here/tests/test_c1_ansible.sh"
  suite bash "$here/tests/test_kubelet_reservations.sh"
  suite bash "$here/tests/test_node_probes.sh"
  suite bash "$here/tests/test_rebuild_failure_lines.sh"
  suite bash "$here/tests/test_observability_deletes.sh"
  suite bash "$here/tests/test_signin_check_wrapper.sh"
  suite bash "$here/tests/test_opnsense_cert_check.sh"
  suite bash "$here/tests/test_jellyfin_plugin_name.sh"
  suite bash "$here/tests/test_jellyfin_login_button.sh"
  suite bash "$here/tests/test_client_json_check.sh"
  suite bash "$here/tests/test_ensure_client_reason.sh"
  suite bash "$here/tests/test_ensure_client_scope_mappings.sh"
  suite bash "$here/tests/test_ensure_user_email.sh"
  suite bash "$here/tests/test_identity_admin_recover.sh"
  suite bash "$here/tests/test_sudoers_session_args.sh"
  suite bash "$here/tests/test_agent_box_human_user.sh"
  suite bash "$here/tests/test_vps_apply.sh"
  suite bash "$here/tests/test_vps_sops_secrets.sh"
  suite bash "$here/tests/test_vps_hermes_sandbox.sh"
  suite bash "$here/tests/test_vps_paperclip_bridge.sh"
  suite bash "$here/tests/test_vps_task_watchdog.sh"
  suite bash "$here/tests/test_vps_credential_health.sh"
  suite bash "$here/tests/test_vps_interoperable_context_query.sh"
  suite bash "$here/tests/test_vps_backup.sh"
  suite bash "$here/tests/test_vps_compose.sh"
  suite bash "$here/tests/test_vps_caddy.sh"
  suite bash "$here/tests/test_vps_docker_user.sh"
  suite bash "$here/tests/test_vps_valkey_conf.sh"
  suite bash "$here/tests/test_vps_rehearsal.sh"
  suite bash "$here/tests/test_vps_tailnet_draft.sh"
  suite bash "$here/tests/test_vps_hostname.sh"
  suite python3 -I -m unittest discover -s hosts/tests -v
  # A pipeline job's check run changes nothing (D-0041 rule 4): the playbooks the box's host jobs run.
  suite python3 "$here/check-check-mode.py" . playbooks/proxmox-proxy.yml playbooks/proxmox-memory.yml playbooks/proxmox-gpu.yml playbooks/proxmox-connector.yml playbooks/proxmox-connector-route.yml playbooks/proxmox-ksm.yml playbooks/proxmox-ksm-off.yml playbooks/proxmox-restic-box.yml
  suite bash "$here/tests/test_check_check_mode.sh"
  suite python3 "$here/check-hook-allowlist.py" .
  suite bash "$here/tests/test_runner_hook.sh"
  suite bash "$here/tests/test_repo_create.sh"
  suite bash "$here/tests/test_box_proof.sh"
  suite bash "$here/tests/test_lifeline_nmcli_read.sh"
  suite bash "$here/tests/test_lifeline_cleanup.sh"
  suite bash "$here/tests/test_box_apply_inventory_vars.sh"
  suite bash "$here/tests/test_prod_files_state_age.sh"
  suite bash "$here/tests/test_prod_files_lab_ca.sh"
  suite bash "$here/tests/test_opnsense_lab_tenant.sh"
  suite bash "$here/tests/test_desktop_configure_vars.sh"
  suite bash "$here/tests/test_opnsense_app_access.sh"
  suite bash "$here/tests/test_opnsense_client_derive.sh"
  suite bash "$here/tests/test_opnsense_backup_target.sh"
  suite bash "$here/tests/test_opnsense_store_admin.sh"
  suite bash "$here/tests/test_opnsense_proxmox_web.sh"
  suite bash "$here/tests/test_opnsense_local_llm.sh"
  suite bash "$here/tests/test_opnsense_sso.sh"
  suite bash "$here/tests/test_opnsense_sso_derive.sh"
  suite bash "$here/tests/test_opnsense_short_app_names.sh"
}

check_manifests() {
  collections
  local path url sum role template out extra
  # Pinned schemas, each checked against its SHA-256.
  while read -r path url sum; do
    case $path in ''|'#'*) continue ;; esac
    # A branch name in the URL lets upstream change the file under the lock: only commit SHAs.
    if [[ ! $url =~ ^https://raw\.githubusercontent\.com/[^/]+/[^/]+/[0-9a-f]{40}/ ]]; then
      echo "schemas.lock: $path is not pinned to a 40-character commit SHA: $url" >&2
      return 1
    fi
    mkdir -p "$work/schemas/$(dirname "$path")"
    curl -fsSL --retry 5 --retry-all-errors --retry-delay 15 -o "$work/schemas/$path" "$url"
    echo "$sum  $work/schemas/$path" | sha256sum --check --quiet
  done < "$here/manifests/schemas.lock"
  mkdir -p "$work/rendered"
  while read -r role template out extra; do
    case $role in ''|'#'*) continue ;; esac
    (cd hosts/ansible && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i localhost, \
      "$here/manifests/render.yml" -e role="$role" -e template="$template" \
      -e dest="$work/rendered/$out" -e "$extra" >/dev/null)
  done < "$here/manifests/cases.txt"
  # Each cluster's root chart, rendered as Argo CD renders it, with the made-up zone (values.yml).
  local root
  for root in hosts/kubernetes/*/*/root; do
    [ -f "$root/Chart.yaml" ] || continue
    helm lint --quiet "$root" --set zone=example.com --set gatewayAddress=192.0.2.10
    helm template root "$root" --set zone=example.com --set gatewayAddress=192.0.2.10 > "$work/rendered/root-$(basename "$(dirname "$root")").yaml"
    # The same with the pause switch on, so its sync window is schema-checked too.
    if grep -q '^  syncPaused:' "$root/values.yaml"; then
      helm template root "$root" --set zone=example.com --set gatewayAddress=192.0.2.10 --set c1Project.syncPaused=true \
        > "$work/rendered/root-$(basename "$(dirname "$root")")-paused.yaml"
    fi
  done
  # Charts kept in this repository (root values `local: true`), rendered the same way.
  local chart chartextra
  for chart in hosts/kubernetes/*/*/apps/*/Chart.yaml; do
    [ -f "$chart" ] || continue
    chart=$(dirname "$chart")
    # hub-mcp's live values have auth.confirmed true, which needs the issuer the root passes it (zoneParameters): pass it and the
    # public origin the same way.
    chartextra=()
    [ "$(basename "$chart")" != hub-mcp ] || chartextra=(--set auth.issuer=https://sso.example.com/realms/lab
      --set auth.publicURL=https://mcp.example.com)
    [ "$(basename "$chart")" != vaultwarden ] || chartextra=(--set sso.gatewayAddress=192.0.2.10)
    helm lint --quiet "$chart" --set zone=example.com --set address=192.0.2.10 "${chartextra[@]}"
    helm template "$(basename "$chart")" "$chart" --namespace "$(basename "$chart")" --set zone=example.com --set address=192.0.2.10 \
      "${chartextra[@]}" > "$work/rendered/app-$(basename "$(dirname "$(dirname "$chart")")")-$(basename "$chart").yaml"
  done
  # central-hub-app: sign-in guard. The live values have sign-in on; every off case below sets it off explicitly. oidc without
  # secretsConfirmed must fail to render (a pod that starts
  # with sign-in on and no Secrets answers 503 to everyone while Argo CD shows Healthy); oidc with it confirmed renders
  # the env and the optional Secret volume.
  local app=hosts/kubernetes/home/c1/apps/central-hub-app
  local off=(--set auth.mode=off --set auth.secretsConfirmed=false)
  helm template central-hub-app "$app" --namespace central-hub-app "${off[@]}" | grep -q 'name: HUB_AUTH, value: "off"' ||
    { echo "central-hub-app: sign-in should render off when asked to" >&2; return 1; }
  helm template central-hub-app "$app" --namespace central-hub-app | grep -q 'name: HUB_AUTH, value: "oidc"' ||
    { echo "central-hub-app: the live values should have sign-in on" >&2; return 1; }
  if helm template central-hub-app "$app" --namespace central-hub-app --set auth.mode=oidc --set auth.secretsConfirmed=false > /dev/null 2>&1; then
    echo "central-hub-app: auth.mode=oidc without auth.secretsConfirmed should not render" >&2; return 1
  fi
  # A quoted "true" is a string, and any mode but exactly off or oidc is refused (a typo like "OIDC" or "on" must not render).
  if helm template central-hub-app "$app" --namespace central-hub-app --set auth.mode=oidc --set-string auth.secretsConfirmed=true > /dev/null 2>&1; then
    echo "central-hub-app: a quoted auth.secretsConfirmed string should not pass the guard" >&2; return 1
  fi
  local badmode
  for badmode in OIDC on true ""; do
    if helm template central-hub-app "$app" --namespace central-hub-app --set-string auth.mode="$badmode" > /dev/null 2>&1; then
      echo "central-hub-app: auth.mode '$badmode' should not render" >&2; return 1
    fi
  done
  helm template central-hub-app "$app" --namespace central-hub-app --set auth.mode=oidc --set auth.secretsConfirmed=true \
    > "$work/rendered/app-central-hub-app-oidc.yaml"
  grep -q 'name: central-hub-app-oidc' "$work/rendered/app-central-hub-app-oidc.yaml" && grep -q 'name: HUB_OIDC_DIR' "$work/rendered/app-central-hub-app-oidc.yaml" ||
    { echo "central-hub-app: oidc render lacks the Secret volume or env" >&2; return 1; }
  # The feed (notebook sync and the c1/hub-feed ExternalSecret) is private data, so it renders only with sign-in on, and the
  # app container never mounts the notebook token.
  if helm template central-hub-app "$app" --namespace central-hub-app "${off[@]}" | grep -q -e 'notebook-sync' -e 'central-hub-app-feed' -e HUB_NOTEBOOK_DIR; then
    echo "central-hub-app: the feed must not render while sign-in is off" >&2; return 1
  fi
  local on="$work/rendered/app-central-hub-app-oidc.yaml"
  grep -q 'name: notebook-sync' "$on" && grep -q 'name: central-hub-app-feed-token$' "$on" && grep -q 'name: central-hub-app-feed-app$' "$on" && grep -q 'name: HUB_NOTEBOOK_DIR' "$on" ||
    { echo "central-hub-app: the oidc render lacks the notebook sync, the two feed ExternalSecrets or HUB_NOTEBOOK_DIR" >&2; return 1; }
  if ! grep -q 'feed-app' "$on" || python3 - "$on" <<'PY'
import sys, yaml
d = [x for x in yaml.safe_load_all(open(sys.argv[1])) if x and x.get("kind") == "Deployment"][0]
app = next(c for c in d["spec"]["template"]["spec"]["containers"] if c["name"] == "app")
sys.exit(0 if any(m["name"] == "feed-token" for m in app["volumeMounts"]) else 1)
PY
  then
    echo "central-hub-app: the app container must mount only the snapshot, never the notebook token" >&2; return 1
  fi
  # vps-egress (D-0046 rule 16): on in the live values (vpsEgressEnabled, authKey.confirmed), and off twice when asked. The
  # root makes its Application and project namespace only with vpsEgressEnabled true, and the chart renders only its namespace
  # and ServiceAccount until vpsTailnetHost is set and authKey.confirmed is a real true; with both, the ExternalSecret on
  # c1/vps-egress-authkey, the Deployment, the Service and the NetworkPolicy render and are schema-checked below. Its two
  # clients are central-hub-app and loop-engine, whose egress policies allow the proxy's port only with their own
  # vpsEgress.enabled true (false in each chart, so a standalone render needs no host); through it they reach Paperclip
  # (3100), OmniRoute (20128) and OpenClaw (18789) on the VPS, one way. The root passes vpsEgressHost to both as
  # vpsEgress.host, and vpsEgress.enabled true only with vpsEgressEnabled true and vpsEgressHost set (switchAllParameters),
  # so a cluster with no host (dev, the default render) gets the proxy's namespace only and its clients as before. With it
  # on, central-hub-app's app container gets LOOP_ENGINE_VPS_EGRESS_PROXY (the .svc.cluster.local form the app accepts) and
  # LOOP_ENGINE_VPS_EGRESS_HOSTS (loop-engine's own are in tests/test_loop_engine_chart.sh).
  local ve=hosts/kubernetes/home/c1/apps/vps-egress
  helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set vpsEgressHost=vps.example.ts.net > "$work/rendered/root-c1-vps-egress.yaml"
  helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set vpsEgressEnabled=false > "$work/rendered/root-c1-vps-egress-off.yaml"
  helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set vpsEgressEnabled=false --set vpsEgressHost=vps.example.ts.net > "$work/rendered/root-c1-vps-egress-host-only.yaml"
  if grep -qE '^  name: vps-egress$|namespace: vps-egress$|vpsTailnetHost' "$work/rendered/root-c1-vps-egress-off.yaml" \
    "$work/rendered/root-c1-vps-egress-host-only.yaml" || grep -q 'vpsTailnetHost' "$work/rendered/root-c1.yaml" ||
    ! grep -qE '^  name: vps-egress$' "$work/rendered/root-c1.yaml" ||
    ! grep -qE '^      namespace: vps-egress$' "$work/rendered/root-c1.yaml" ||
    ! grep -qE '^  name: vps-egress$' "$work/rendered/root-c1-vps-egress.yaml" ||
    ! grep -qE '^      namespace: vps-egress$' "$work/rendered/root-c1-vps-egress.yaml" ||
    ! grep -A1 'name: "vpsTailnetHost"' "$work/rendered/root-c1-vps-egress.yaml" | grep -q 'value: "vps.example.ts.net"'; then
    echo "vps-egress: the root should make its Application and project namespace only with vpsEgressEnabled true, and its host parameter only with vpsEgressHost set" >&2; return 1
  fi
  if [ "$(grep -A1 'name: "vpsEgress.host"' "$work/rendered/root-c1-vps-egress.yaml" | grep -c 'value: "vps.example.ts.net"')" != 2 ] ||
    [ "$(grep -A1 'name: "vpsEgress.host"' "$work/rendered/root-c1-vps-egress-host-only.yaml" | grep -c 'value: "vps.example.ts.net"')" != 2 ] ||
    grep -q 'vpsEgress.host' "$work/rendered/root-c1.yaml" "$work/rendered/root-c1-vps-egress-off.yaml"; then
    echo "vps-egress: the root should pass vpsEgressHost to loop-engine and central-hub-app as vpsEgress.host only when it is set" >&2; return 1
  fi
  if [ "$(grep -A1 'name: "vpsEgress.enabled"' "$work/rendered/root-c1-vps-egress.yaml" | grep -c 'value: "true"')" != 2 ] ||
    grep -q 'vpsEgress.enabled' "$work/rendered/root-c1.yaml" "$work/rendered/root-c1-vps-egress-off.yaml" \
      "$work/rendered/root-c1-vps-egress-host-only.yaml"; then
    echo "vps-egress: the root should switch on loop-engine's and central-hub-app's vpsEgress.enabled only with vpsEgressEnabled true and vpsEgressHost set" >&2; return 1
  fi
  if ! grep -A1 'name: "memory.enabled"' "$work/rendered/root-c1-vps-egress.yaml" | grep -q 'value: "true"' ||
    ! grep -A1 'name: "memory.confirmed"' "$work/rendered/root-c1-vps-egress.yaml" | grep -q 'value: "true"' ||
    ! grep -A1 'name: "memory.upstreamURL"' "$work/rendered/root-c1-vps-egress.yaml" | grep -q 'value: "https://memory.example.com"' ||
    grep -qE 'name: "memory\.(enabled|confirmed)"' "$work/rendered/root-c1.yaml" "$work/rendered/root-c1-vps-egress-off.yaml" \
      "$work/rendered/root-c1-vps-egress-host-only.yaml"; then
    echo "hub-mcp memory: the root should switch on memory.enabled and memory.confirmed only with vpsEgressEnabled true and vpsEgressHost set" >&2; return 1
  fi
  helm template vps-egress "$ve" --namespace vps-egress --set vpsTailnetHost=vps.example.ts.net --set authKey.confirmed=false \
    > "$work/rendered/app-c1-vps-egress-unconfirmed.yaml"
  if grep -qE '^kind: (Deployment|ExternalSecret|Service|NetworkPolicy)$' "$work/rendered/app-c1-vps-egress.yaml" \
    "$work/rendered/app-c1-vps-egress-unconfirmed.yaml"; then
    echo "vps-egress: without vpsTailnetHost and authKey.confirmed true, only the namespace and ServiceAccount should render" >&2; return 1
  fi
  # The live values with the host the root passes on c1.
  helm template vps-egress "$ve" --namespace vps-egress --set vpsTailnetHost=vps.example.ts.net \
    > "$work/rendered/app-c1-vps-egress-on.yaml"
  local von=$work/rendered/app-c1-vps-egress-on.yaml
  if [ "$(grep -c 'remoteRef: {key: c1/vps-egress-authkey, property: value}' "$von")" != 1 ] ||
    ! grep -q '^kind: Deployment$' "$von" || ! grep -q '^kind: Service$' "$von" || ! grep -q '^kind: NetworkPolicy$' "$von" ||
    ! grep -q 'value: --advertise-tags=tag:c1-vps-egress$' "$von" ||
    ! grep -A1 'name: TS_OUTBOUND_HTTP_PROXY_LISTEN' "$von" | grep -q 'value: ":1056"' ||
    ! grep -A1 'name: KUBERNETES_SERVICE_HOST' "$von" | grep -q 'value: ""' ||
    ! grep -A1 'name: TS_KUBE_SECRET' "$von" | grep -q 'value: ""' ||
    [ "$(grep -c 'kubernetes.io/metadata.name: ' "$von")" != 4 ] || ! grep -q 'kubernetes.io/metadata.name: kube-system$' "$von" ||
    ! grep -A3 'kubernetes.io/metadata.name: central-hub-app$' "$von" | grep -q 'app.kubernetes.io/name: central-hub-app$' ||
    ! grep -A3 'kubernetes.io/metadata.name: loop-engine$' "$von" | grep -q 'app.kubernetes.io/name: loop-engine$' ||
    ! grep -A3 'kubernetes.io/metadata.name: hub-mcp$' "$von" | grep -q 'app.kubernetes.io/name: hub-mcp$' ||
    ! grep -q 'central-hub/vps-paperclip: "[^"]*:3100"' "$von" ||
    ! grep -q 'central-hub/vps-omniroute: "[^"]*:20128"' "$von" ||
    ! grep -q 'central-hub/vps-openclaw: "[^"]*:18789"' "$von" ||
    ! grep -q 'except: \[10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10\]' "$von" ||
    [ "$(grep -o 'tailscale/tailscale:[^ ]*' "$von")" != "$(grep -o 'tailscale/tailscale:[^ ]*' hosts/kubernetes/home/c1/apps/share-pod/values.yaml)" ]; then
    echo "vps-egress: with a host and authKey.confirmed true, expected the c1/vps-egress-authkey key, the Deployment on tag:c1-vps-egress with its proxy on 1056, the Service, the three VPS port annotations (3100, 20128, 18789), the policy letting in central-hub-app's, loop-engine's and hub-mcp's own pods only and not the lab's ranges, and share-pod's image" >&2; return 1
  fi
  if helm template vps-egress "$ve" --namespace vps-egress --set vpsTailnetHost=vps.example.ts.net \
    --set-string authKey.confirmed=true > /dev/null 2>&1; then
    echo "vps-egress: a quoted authKey.confirmed string should not render" >&2; return 1
  fi
  if grep -q 'app.kubernetes.io/name: vps-egress' "$work/rendered/app-central-hub-app-oidc.yaml"; then
    echo "central-hub-app: with vpsEgress.enabled false (the chart's own value), its egress policy should not name the vps-egress proxy" >&2; return 1
  fi
  if grep -q 'LOOP_ENGINE_VPS_EGRESS_' "$work/rendered/app-central-hub-app-oidc.yaml"; then
    echo "central-hub-app: with vpsEgress.enabled false (the chart's own value), the app should get no LOOP_ENGINE_VPS_EGRESS_* variable" >&2; return 1
  fi
  helm template central-hub-app "$app" --namespace central-hub-app --set vpsEgress.enabled=true --set vpsEgress.host=vps.example.ts.net \
    > "$work/rendered/app-central-hub-app-vps-egress.yaml"
  local cve=$work/rendered/app-central-hub-app-vps-egress.yaml
  if ! grep -B3 'app.kubernetes.io/name: vps-egress$' "$cve" | grep -q 'kubernetes.io/metadata.name: vps-egress$' ||
    ! grep -A2 'app.kubernetes.io/name: vps-egress$' "$cve" | grep -q -- '- {protocol: TCP, port: 1056}' ||
    [ "$(grep -c -- '- {name: LOOP_ENGINE_VPS_EGRESS_PROXY, value: "http://vps-egress.vps-egress.svc.cluster.local:1056"}' "$cve")" != 1 ] ||
    [ "$(grep -c -- '- {name: LOOP_ENGINE_VPS_EGRESS_HOSTS, value: "vps.example.ts.net"}' "$cve")" != 1 ]; then
    echo "central-hub-app: with vpsEgress.enabled true, expected the egress rule to the proxy's own pods on 1056 and the app's LOOP_ENGINE_VPS_EGRESS_PROXY and _HOSTS" >&2; return 1
  fi
  # Refused: a quoted switch, no host, an IP for a host, and the short .svc proxy URL the app would refuse.
  local cbad
  for cbad in "--set-string vpsEgress.enabled=true" "--set vpsEgress.enabled=true" \
    "--set vpsEgress.enabled=true --set vpsEgress.host=100.64.0.7" \
    "--set vpsEgress.enabled=true --set vpsEgress.host=vps.example.ts.net --set vpsEgress.proxyURL=http://vps-egress.vps-egress.svc:1056"; do
    # shellcheck disable=SC2086 # $cbad is a list of words on purpose
    if helm template central-hub-app "$app" --namespace central-hub-app $cbad > /dev/null 2>&1; then
      echo "central-hub-app: should not render with $cbad" >&2; return 1
    fi
  done
  # central-hub-app's source.path: "" builds at the repository root with no SRC_PATH; services/web (the live value) adds SRC_PATH
  # and one cd before npm ci, and nothing else; a path that leaves the checkout does not render.
  helm template central-hub-app "$app" --namespace central-hub-app --set source.path= \
    > "$work/rendered/app-central-hub-app-root-path.yaml"
  if grep -q 'SRC_PATH' "$work/rendered/app-central-hub-app-root-path.yaml" ||
    ! grep -q 'name: SRC_PATH, value: "services/web"' "$work/rendered/app-central-hub-app-oidc.yaml" ||
    ! grep -A1 '^    cd "\$SRC_PATH"$' "$work/rendered/app-central-hub-app-oidc.yaml" | grep -q '^    npm ci --no-audit --no-fund$' ||
    [ "$(diff "$work/rendered/app-central-hub-app-root-path.yaml" "$work/rendered/app-central-hub-app-oidc.yaml" | grep -c '^>')" != 2 ] ||
    [ "$(diff "$work/rendered/app-central-hub-app-root-path.yaml" "$work/rendered/app-central-hub-app-oidc.yaml" | grep -c '^<')" != 0 ]; then
    echo "central-hub-app: source.path services/web (the live value) should add only SRC_PATH and one cd before npm ci; \"\" neither" >&2; return 1
  fi
  local chabad
  for chabad in ../web /services/web services/../web . services/web/ "services web"; do
    if helm template central-hub-app "$app" --namespace central-hub-app --set "source.path=$chabad" > /dev/null 2>&1; then
      echo "central-hub-app: should not render with source.path $chabad" >&2; return 1
    fi
  done
  # hub-mcp (services/mcp of jonhill90/central-hub-app): on in the live values (hubMcpEnabled, auth.confirmed), and off twice when
  # asked. The root makes its Application, project namespace and gateway route only with hubMcpEnabled true, and the chart renders
  # only the namespace and ServiceAccount while auth.confirmed is false; with it true, an https issuer and a full source.commit,
  # the workloads render and are schema-checked below. The ClusterRole must equal the allowlist below, the same kinds as the
  # server's own c1.INCLUSTER_RESOURCES (clusterrole_rules()) in that repository: get and list only, never Secrets or ConfigMaps.
  local hm=hosts/kubernetes/home/c1/apps/hub-mcp hmsha=0123456789abcdef0123456789abcdef01234567
  helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set hubMcpEnabled=false > "$work/rendered/root-c1-hub-mcp-off.yaml"
  helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set hubMcpEnabled=true > "$work/rendered/root-c1-hub-mcp.yaml"
  if grep -qE '^  name: hub-mcp$|namespace: hub-mcp$|routes\.mcp\.enabled' "$work/rendered/root-c1-hub-mcp-off.yaml" ||
    ! cmp -s "$work/rendered/root-c1.yaml" "$work/rendered/root-c1-hub-mcp.yaml" ||
    ! grep -qE '^  name: hub-mcp$' "$work/rendered/root-c1-hub-mcp.yaml" ||
    ! grep -qE '^      namespace: hub-mcp$' "$work/rendered/root-c1-hub-mcp.yaml" ||
    ! grep -A1 'name: "auth.issuer"' "$work/rendered/root-c1-hub-mcp.yaml" | grep -q 'value: "https://sso.example.com/realms/lab"' ||
    ! grep -A1 'name: "auth.publicURL"' "$work/rendered/root-c1-hub-mcp.yaml" | grep -q 'value: "https://mcp.example.com"' ||
    ! grep -A1 'name: "routes.mcp.enabled"' "$work/rendered/root-c1-hub-mcp.yaml" | grep -q 'value: "true"'; then
    echo "hub-mcp: the root should make its Application, project namespace, issuer, public origin and route switch only with hubMcpEnabled true" >&2; return 1
  fi
  if grep -qE '^  name: mcp$|namespace: hub-mcp$' "$work/rendered/app-c1-gateway.yaml" ||
    ! helm template gateway hosts/kubernetes/home/c1/apps/gateway --namespace gateway --set zone=example.com --set address=192.0.2.10 \
      --set routes.mcp.enabled=true | grep -qE '^    - mcp\.apps\.c1\.prod\.example\.com$'; then
    echo "hub-mcp: the gateway should route mcp.<zone> only with routes.mcp.enabled true" >&2; return 1
  fi
  helm template hub-mcp "$hm" --namespace hub-mcp --set auth.confirmed=false > "$work/rendered/app-c1-hub-mcp-off.yaml"
  if grep -qE '^kind: (Deployment|ExternalSecret|Service|ClusterRole|ClusterRoleBinding|NetworkPolicy)$' "$work/rendered/app-c1-hub-mcp-off.yaml" ||
    ! grep -q '^kind: Deployment$' "$work/rendered/app-c1-hub-mcp.yaml" ||
    ! grep -q "name: COMMIT, value: \"$(sed -n 's/^  commit: "\([0-9a-f]\{40\}\)"$/\1/p' "$hm/values.yaml")\"" "$work/rendered/app-c1-hub-mcp.yaml" ||
    ! grep -q 'name: HUB_MCP_PUBLIC_URL, value: "https://mcp.example.com"' "$work/rendered/app-c1-hub-mcp.yaml"; then
    echo "hub-mcp: with auth.confirmed false, only the namespace and ServiceAccount should render; the live values should render the server at source.commit with its public origin" >&2; return 1
  fi
  local hmon=(--set auth.confirmed=true --set auth.issuer=https://sso.example.com/realms/lab --set "source.commit=$hmsha"
    --set feed.notebookRepo=https://example.invalid/notebook.git)
  helm template hub-mcp "$hm" --namespace hub-mcp "${hmon[@]}" > "$work/rendered/app-c1-hub-mcp-on.yaml"
  # No facts-db connection or loop control here, so the ExternalSecret check below is about the feed only.
  helm template hub-mcp "$hm" --namespace hub-mcp "${hmon[@]}" --set c1Mode=disabled --set feed.enabled=false \
    --set factsDb.enabled=false --set factsDb.confirmed=false --set loopControl.enabled=false --set loopControl.confirmed=false \
    > "$work/rendered/app-c1-hub-mcp-on-disabled.yaml"
  local hon=$work/rendered/app-c1-hub-mcp-on.yaml
  if [ "$(grep -c 'remoteRef: {key: c1/hub-feed, property: ' "$hon")" != 1 ] ||
    ! grep -q '^kind: Deployment$' "$hon" || ! grep -q '^kind: Service$' "$hon" || ! grep -q '^kind: ClusterRoleBinding$' "$hon" ||
    ! grep -q 'name: HUB_MCP_OIDC_ISSUER, value: "https://sso.example.com/realms/lab"' "$hon" ||
    ! grep -q 'name: HUB_MCP_OIDC_AUDIENCE, value: "hub-mcp"' "$hon" ||
    ! grep -q 'name: HUB_MCP_STRICT_AUDIENCE, value: "true"' "$hon" || grep -q HUB_MCP_PUBLIC_URL "$hon" ||
    ! grep -q 'fsGroup: 1000$' "$hon" || ! grep -q 'example.invalid/notebook.git' "$hon" ||
    ! grep -q 'name: REPO_URL, value: "https://github.com/jonhill90/central-hub-app.git"' "$hon" ||
    ! grep -q 'name: SRC_PATH, value: "services/mcp"' "$hon" ||
    ! grep -q -- '- fromEntities: \[ingress\]' "$hon" || ! grep -q -- '- toEntities: \[kube-apiserver\]' "$hon" ||
    ! grep -q 'except: \[0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.0.0.0/24,$' "$hon" ||
    [ "$(grep -o 'library/python:[^ ]*' "$hm/values.yaml")" != "$(grep -o 'library/python:[^ ]*' hosts/kubernetes/home/c1/apps/hill90-app/values.yaml)" ]; then
    echo "hub-mcp: with auth.confirmed true, expected the c1/hub-feed token, the Deployment, Service and binding, the issuer and audience, no public origin unless set, fsGroup, the notebook URL, services/mcp of central-hub-app as the source, ingress from the Gateway only, the API server, no lab ranges, and hill90-app's Python image" >&2; return 1
  fi
  if grep -qE '^kind: (ClusterRole|ClusterRoleBinding|ExternalSecret)$|toEntities|notebook-sync' "$work/rendered/app-c1-hub-mcp-on-disabled.yaml" ||
    ! grep -q 'automountServiceAccountToken: false' "$work/rendered/app-c1-hub-mcp-on-disabled.yaml"; then
    echo "hub-mcp: with c1Mode disabled and no feed, expected no ClusterRole, token, API egress or notebook sync" >&2; return 1
  fi
  # The Service hub-mcp would inject HUB_MCP_PORT=tcp://<ip>:8080, which the server parses as its port: no service links.
  python3 -I -B - "$hon" "$work/rendered/app-c1-hub-mcp-on-disabled.yaml" <<'EOF' || { echo "hub-mcp: the Deployment should set enableServiceLinks: false" >&2; return 1; }
import sys
import yaml
for path in sys.argv[1:]:
    deps = [d for d in yaml.safe_load_all(open(path)) if d and d["kind"] == "Deployment"]
    assert len(deps) == 1, path
    assert deps[0]["spec"]["template"]["spec"].get("enableServiceLinks") is False, path
EOF
  python3 -I -B - "$hon" <<'EOF' || { echo "hub-mcp: ClusterRole hub-mcp-read differs from its allowlist" >&2; return 1; }
import sys
import yaml
# The kinds c1_read may ask for, by API group: services/mcp/src/hub_mcp/c1.py INCLUSTER_RESOURCES in jonhill90/central-hub-app.
# A new kind there is added here and to the chart's ClusterRole in the same pull request.
ALLOW = {
    "": ["endpoints", "events", "namespaces", "nodes", "persistentvolumeclaims", "persistentvolumes", "pods", "services"],
    "apps": ["daemonsets", "deployments", "replicasets", "statefulsets"],
    "argoproj.io": ["applications"],
    "batch": ["cronjobs", "jobs"],
    "external-secrets.io": ["externalsecrets"],
    "gateway.networking.k8s.io": ["gateways", "httproutes"],
    "networking.k8s.io": ["ingresses"],
    "storage.k8s.io": ["storageclasses"],
}
roles = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d["kind"] == "ClusterRole"]
assert len(roles) == 1, [r["metadata"]["name"] for r in roles]
rules = roles[0]["rules"]
assert rules == [{"apiGroups": [g], "resources": r, "verbs": ["get", "list"]} for g, r in ALLOW.items()], rules
assert not {x for r in rules for x in r["resources"]} & {"secrets", "configmaps", "serviceaccounts", "*"}
EOF
  local hmbad
  for hmbad in "--set-string auth.confirmed=true" "--set-string auth.strictAudience=true" "--set auth.strictAudience=1" \
    "--set auth.confirmed=true --set source.commit=$hmsha" \
    "--set auth.confirmed=true --set auth.issuer=https://sso.example.com/realms/lab --set source.commit=" "${hmon[*]} --set c1Mode=jumpbox" \
    "${hmon[*]} --set feed.notebookRepo=" "${hmon[*]} --set feed.notebookRepo=http://example.invalid/notebook.git" \
    "${hmon[*]} --set auth.publicURL=https://mcp.example.com/" "${hmon[*]} --set auth.publicURL=https://mcp.example.com/mcp" \
    "${hmon[*]} --set auth.publicURL=http://mcp.example.com" "${hmon[*]} --set auth.publicURL=mcp.example.com" \
    "${hmon[*]} --set auth.publicURL=https://user@mcp.example.com" "${hmon[*]} --set auth.publicURL=https://mcp.example.com?a=b"; do
    # shellcheck disable=SC2086 # $hmbad is a list of words on purpose
    if helm template hub-mcp "$hm" --namespace hub-mcp $hmbad > /dev/null 2>&1; then
      echo "hub-mcp: should not render with $hmbad" >&2; return 1
    fi
  done
  # hub-mcp strict OIDC audience enforcement (auth.strictAudience -> HUB_MCP_STRICT_AUDIENCE): live true, rollback false, type guards.
  bash "$here/tests/test_hub_mcp_strict_audience.sh" "$work/rendered"
  # hub-mcp opt-in read-only memory bridge (memory.* -> HUB_MCP_MEMORY_* + vps-egress pod-to-pod NetworkPolicy): default off, enabled/confirmed, guards.
  bash "$here/tests/test_hub_mcp_memory.sh" "$work/rendered"
  # The fact graph's delivery (spec 0013-c1-facts-graph-postgres-and-delivery, Track B): app facts-db and the facts-db
  # connection of hub-mcp and central-hub-app, every new flag off and on; its "on" renders land in rendered/ for kubeconform.
  bash "$here/tests/test_facts_db_charts.sh" "$work/rendered"
  # App loop-engine (services/loop-engine's serve) and its two callers' loopControl, on in the live values and off when asked;
  # bad values refused.
  bash "$here/tests/test_loop_engine_chart.sh" "$work/rendered"
  # loop-engine's workbench vault in OpenBao (secretVault.backend openbao, off on c1) and openbao-store's `clients`; its "on"
  # renders land in rendered/ for kubeconform.
  bash "$here/tests/test_loop_engine_openbao_vault.sh" "$work/rendered"
  # The store's web UI sign-in (openbaoRoute): nothing new off, the exact routes and policies on, the Keycloak client's callback.
  bash "$here/tests/test_openbao_route.sh" "$work/rendered"
  # Hermes Agent on Kubernetes (Slice 1): the c1 app entry gate, shared hardened base, c1 and GKE overlays,
  # SQLite backup CronJob and secret-store namespace allowance. Render checks run when helm is runnable and
  # write both overlays into rendered/ for kubeconform; values invariants always run.
  bash "$here/tests/test_hermes_agent_k8s.sh" "$work/rendered"
  # Vaultwarden (apps/vaultwarden): the digest pin, non-root, signups off, the two network policies and the routes.
  bash "$here/tests/test_vaultwarden_chart.sh" "$work/rendered"
  # LLDAP (apps/lldap, D-0039): double-gated off by default, enabled root Application in identity, digest-pinned rootless
  # image, restricted pod security, local-path PVC, OpenBao ExternalSecret, ClusterIP-only Service and narrow NetworkPolicy.
  bash "$here/tests/test_lldap_chart.sh" "$work/rendered"
  # One Keycloak realm name (ssoRealm): no realm lab written out under hosts/ beyond the allowlist, and every sign-in URL
  # rendered for realm lab and for realm home names only that realm (its renders are not all Kubernetes objects: a temp folder).
  python3 -I "$here/check-sso-realm.py" .
  bash "$here/tests/test_sso_realm.sh"
  # Brokered sign-in (k8s_identity_identity_providers) in realm.yaml.j2: none by default, Entra ID, authentik and GitHub on.
  bash "$here/tests/test_realm_idps.sh" "$work/rendered"
  # Opt-in least-privilege VPS agent user (lab-viewers only) and hub-mcp device grant toggle in realm.yaml.j2.
  bash "$here/tests/test_identity_vps_agent.sh" "$work/rendered"
  # hub-mcp OAuth client JSON regression test (Antigravity HTTPS callback, loopback URIs, PKCE S256, mappers, device grant).
  bash "$here/tests/test_identity_hub_mcp_oauth.sh" "$work/rendered"
  # The secret-store app with OpenBao in the cluster turned on (dev first, D-0058), so its `openbao`
  # store and test ExternalSecret are schema-checked too.
  helm template secret-store hosts/kubernetes/home/c1/apps/secret-store --namespace external-secrets \
    --set openbao.inCluster=true \
    > "$work/rendered/app-c1-secret-store-openbao.yaml"
  # The openbao-store app with a seal node set, so the seal key's local PersistentVolume is
  # schema-checked too, and the root chart with OpenBao turned on (its two apps and the project).
  helm template openbao-store hosts/kubernetes/home/c1/apps/openbao-store --namespace openbao \
    --set sealNode=node-1 > "$work/rendered/app-c1-openbao-store-seal.yaml"
  helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set openbaoInCluster=true --set openbaoSealNode=node-1 --set openbaoBoxCidr=192.0.2.30/32 \
    > "$work/rendered/root-c1-openbao.yaml"
  # monitoring-extras with OpenBao in the cluster: its alerts and the panel check's OpenBao lines.
  helm template monitoring-extras hosts/kubernetes/home/c1/apps/monitoring-extras --namespace monitoring \
    --set openbao.inCluster=true > "$work/rendered/app-c1-monitoring-extras-openbao.yaml"
  # The dev-only measurement of the box's path through the Gateway (MEASURE-1) turned on: the root's
  # switch and the chart it changes, so its routes and policy are schema-checked too.
  helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set openbaoInCluster=true --set openbaoSealNode=node-1 --set openbaoBoxCidr=192.0.2.30/32 --set openbaoMeasure=true \
    > "$work/rendered/root-c1-openbao-measure.yaml"
  helm template openbao-measure hosts/kubernetes/home/c1/apps/openbao-measure --namespace openbao \
    --set zone=example.com --set measure=true > "$work/rendered/app-c1-openbao-measure-on.yaml"
  if grep -qE '^kind: (ListenerSet|TLSRoute)$' "$work/rendered/app-c1-openbao-measure-on.yaml"; then
    echo "manifests: the measurement renders a ListenerSet or TLSRoute; its passthrough path b is gone" >&2
    return 1
  fi
  # With openbaoMeasure unset, the root renders exactly as with it false, with and without OpenBao in
  # the cluster, and passes no measure switch to any app: prod's root is as before (MEASURE-1).
  local set unset
  for set in "" "--set openbaoInCluster=true --set openbaoSealNode=node-1 --set openbaoBoxCidr=192.0.2.30/32"; do
    # shellcheck disable=SC2086 # $set is a list of words on purpose
    unset=$(helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 $set)
    # shellcheck disable=SC2086
    if [ "$unset" != "$(helm template root hosts/kubernetes/home/c1/root --set zone=example.com \
      --set gatewayAddress=192.0.2.10 $set --set openbaoMeasure=false)" ]; then
      echo "manifests: the root renders differently with openbaoMeasure unset and false (${set:-default})" >&2
      return 1
    fi
    if grep -Eq -- '- name: "?(measure|centralHub\.measure|openbaoMeasure)"?$' <<<"$unset"; then
      echo "manifests: the root passes a measure switch with openbaoMeasure unset (${set:-default})" >&2
      return 1
    fi
  done
  # The store's name (openbaoStoreHost): the root with it set and the chart. Set, the store's certificate
  # names it, so the box checks the store by that name on the admin path; nothing else renders for it, since
  # the box's passthrough path through Gateway apps is gone (no ListenerSet, TLSRoute or allowedListeners).
  # Unset, the root passes no store name to any app.
  helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set openbaoInCluster=true --set openbaoSealNode=node-1 --set openbaoStoreHost=bao.example.com \
    > "$work/rendered/root-c1-openbao-store-host.yaml"
  helm template openbao-store hosts/kubernetes/home/c1/apps/openbao-store --namespace openbao \
    --set sealNode=node-1 --set boxHost=bao.example.com > "$work/rendered/app-c1-openbao-store-host.yaml"
  if ! grep -q -- '- bao.example.com$' "$work/rendered/app-c1-openbao-store-host.yaml" ||
    grep -qE '^kind: (ListenerSet|TLSRoute|CiliumNetworkPolicy)$' "$work/rendered/app-c1-openbao-store-host.yaml" ||
    grep -q 'allowedListeners:' "$work/rendered/root-c1-openbao-store-host.yaml" "$work/rendered/app-c1-gateway.yaml"; then
    echo "manifests: with a store name, expected the name on the certificate and no ListenerSet, TLSRoute, CiliumNetworkPolicy or allowedListeners" >&2
    return 1
  fi
  if grep -q 'bao.example.com' "$work/rendered/app-c1-openbao-store.yaml" "$work/rendered/app-c1-openbao-store-seal.yaml" ||
    grep -Eq -- '- name: "?(boxHost|openbaoBoxHost)"?$' "$work/rendered/root-c1-openbao.yaml"; then
    echo "manifests: with no store name, its certificate name or a store name parameter rendered" >&2
    return 1
  fi
  # Ansible passes the store's name to the root only when it is set (cases.txt, store-host case).
  if ! grep -q 'name: openbaoStoreHost' "$work/rendered/gitops-source-argocd-openbao-store-host.yaml" ||
    grep -q 'openbaoStoreHost' "$work/rendered/gitops-source-argocd-openbao.yaml"; then
    echo "manifests: k8s_gitops should pass openbaoStoreHost only when k8s_gitops_source_openbao_store_host is set" >&2
    return 1
  fi
  # Ansible passes the VPS's tailnet name to the root only when it is set (cases.txt, vps-egress case).
  if ! grep -A1 'name: vpsEgressHost' "$work/rendered/gitops-source-argocd-vps-egress.yaml" | grep -q 'value: "vps.example.ts.net"' ||
    grep -q 'vpsEgressHost' "$work/rendered/gitops-source-argocd.yaml"; then
    echo "manifests: k8s_gitops should pass vpsEgressHost only when k8s_gitops_source_vps_egress_host is set" >&2
    return 1
  fi
  if [ "$(grep -cE -- '- name: "?boxHost"?$' "$work/rendered/root-c1-openbao-store-host.yaml")" != 1 ] ||
    grep -Eq -- '- name: "?openbaoBoxHost"?$' "$work/rendered/root-c1-openbao-store-host.yaml"; then
    echo "manifests: the root with openbaoStoreHost set should pass boxHost to openbao-store only" >&2
    return 1
  fi
  # The store's admin address (openbaoAdminAddress; apps/openbao-store, admin-path.yaml; D-0062): the root
  # with it set and the chart, so the Service, the L2 announcement policy and the NetworkPolicy are
  # schema-checked. Set, the Service asks for that address with Local, the policy announces it from the
  # seal node only, and the NetworkPolicy lets the box's /32 in; unset, none of it renders and the root
  # passes no admin address. The chart refuses it without the box's /32. Role k8s_control_plane's general
  # policy must leave out the label the Service carries, or it would announce the address from every node.
  helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set openbaoInCluster=true --set openbaoSealNode=node-1 --set openbaoBoxCidr=192.0.2.30/32 \
    --set openbaoAdminAddress=192.0.2.40 > "$work/rendered/root-c1-openbao-admin-path.yaml"
  helm template openbao-store hosts/kubernetes/home/c1/apps/openbao-store --namespace openbao \
    --set sealNode=node-1 --set boxCidr=192.0.2.30/32 --set adminAddress=192.0.2.40 \
    > "$work/rendered/app-c1-openbao-store-admin-path.yaml"
  local admin=$work/rendered/app-c1-openbao-store-admin-path.yaml admin_kinds
  admin_kinds=$(grep -E '^kind: (Service|CiliumL2AnnouncementPolicy|NetworkPolicy)$' "$admin" | sort | tr '\n' ' ')
  if [ "$admin_kinds" != "kind: CiliumL2AnnouncementPolicy kind: NetworkPolicy kind: Service " ] ||
    ! grep -q 'lbipam.cilium.io/ips: "192.0.2.40"' "$admin" || ! grep -q 'externalTrafficPolicy: Local' "$admin" ||
    ! grep -q 'kubernetes.io/hostname: "node-1"' "$admin" || ! grep -q 'cidr: 192.0.2.30/32' "$admin" ||
    ! grep -q 'central-hub/l2-policy: openbao-admin' "$admin"; then
    echo "manifests: with an admin address, expected the Service (its address, Local, the label), the policy on node-1 and the box's /32; got [$admin_kinds]" >&2
    return 1
  fi
  if grep -q 'openbao-admin' "$work/rendered/app-c1-openbao-store-seal.yaml" "$work/rendered/app-c1-openbao-store-host.yaml" ||
    grep -Eq -- '- name: "?(adminAddress|openbaoAdminAddress)"?$' "$work/rendered/root-c1-openbao.yaml" ||
    grep -q 'openbaoAdminAddress' "$work/rendered/gitops-source-argocd-openbao.yaml"; then
    echo "manifests: with no admin address, the admin path or an admin address parameter rendered" >&2
    return 1
  fi
  if ! grep -Eq -- '- name: "?adminAddress"?$' "$work/rendered/root-c1-openbao-admin-path.yaml" ||
    ! grep -q 'name: openbaoAdminAddress' "$work/rendered/gitops-source-argocd-openbao-admin.yaml" ||
    ! grep -q 'kind: CiliumL2AnnouncementPolicy' "$work/rendered/root-c1-openbao-admin-path.yaml"; then
    echo "manifests: the admin address should pass from Ansible to the root and to openbao-store, and the project allow its L2 policy" >&2
    return 1
  fi
  # The store's names on Gateway apps (openbaoRoute; apps/openbao-store, route.yaml): set, two HTTPRoutes on
  # https-short and http-short for openbao.<zone> (vault.<zone> is Vaultwarden's), a BackendTLSPolicy against the CA ConfigMap
  # and a CiliumNetworkPolicy for Cilium's ingress identity on 8200; unset, none of it renders. The root passes
  # the route switch and the zone to openbao-store only with openbaoRoute true.
  helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set openbaoInCluster=true --set openbaoSealNode=node-1 --set openbaoRoute=true \
    > "$work/rendered/root-c1-openbao-route.yaml"
  helm template openbao-store hosts/kubernetes/home/c1/apps/openbao-store --namespace openbao \
    --set sealNode=node-1 --set route=true --set zone=example.com \
    > "$work/rendered/app-c1-openbao-store-route.yaml"
  local route=$work/rendered/app-c1-openbao-store-route.yaml route_kinds
  route_kinds=$(grep -E '^kind: (HTTPRoute|BackendTLSPolicy|CiliumNetworkPolicy)$' "$route" | sort | tr '\n' ' ')
  if [ "$route_kinds" != "kind: BackendTLSPolicy kind: CiliumNetworkPolicy kind: HTTPRoute kind: HTTPRoute " ] ||
    ! grep -q -- '- openbao.example.com$' "$route" || grep -q -- '- vault.example.com$' "$route" ||
    ! grep -q 'sectionName: https-short' "$route" || ! grep -q 'sectionName: http-short' "$route" ||
    ! grep -q 'name: openbao-ca-bundle' "$route" || ! grep -q 'fromEntities: \[ingress\]' "$route"; then
    echo "manifests: with route on, expected two routes, a backend TLS policy and an ingress policy for openbao.example.com only; got [$route_kinds]" >&2
    return 1
  fi
  if grep -qE '^kind: (HTTPRoute|BackendTLSPolicy)$' "$work/rendered/app-c1-openbao-store-seal.yaml" ||
    ! grep -Eq -- '- name: "?route"?$' "$work/rendered/root-c1-openbao-route.yaml" ||
    grep -Eq -- '- name: "?route"?$' "$work/rendered/root-c1-openbao-store-host.yaml"; then
    echo "manifests: the openbao-store route should render only with openbaoRoute true" >&2
    return 1
  fi
  if helm template openbao-store hosts/kubernetes/home/c1/apps/openbao-store --namespace openbao \
    --set sealNode=node-1 --set route=true >/dev/null 2>&1; then
    echo "manifests: openbao-store rendered its route without a zone" >&2
    return 1
  fi
  if helm template openbao-store hosts/kubernetes/home/c1/apps/openbao-store --namespace openbao \
    --set sealNode=node-1 --set adminAddress=192.0.2.40 >/dev/null 2>&1; then
    echo "manifests: openbao-store rendered an admin path without the box's /32" >&2
    return 1
  fi
  if ! grep -A1 -- '- key: central-hub/l2-policy$' hosts/ansible/roles/k8s_control_plane/tasks/main.yml | grep -q 'operator: DoesNotExist$'; then
    echo "manifests: role k8s_control_plane's L2 policy no longer leaves out Services labelled central-hub/l2-policy" >&2
    return 1
  fi
  # A cluster without ClusterIssuer lab-ca and with names that are not its own (dev: labCaIssuer, loginProbe
  # and jellyfinSetup false and panelCheckSuspended true, from k8s_gitops_source_lab_ca_issuer, _login_probe and _jellyfin_setup): the root passes
  # jellyfin sso.labRoot.certificate and setup.enabled false and makes no login-probe, and jellyfin then makes no Certificate on lab-ca, and a setup CronJob that is suspended, with its admin Secret objects still rendered (the Application does not prune, so a CronJob an earlier render made would keep failing; default c1 also renders suspend: true while --set setup.enabled=true renders suspend: false). c1, which leaves all three true, renders none of these changes, and Ansible passes them only when false (cases.txt).
  helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set labCaIssuer=false --set loginProbe=false --set jellyfinSetup=false --set hubFeed=false --set panelCheckSuspended=true > "$work/rendered/root-c1-dev-no-lab-ca.yaml"
  helm template monitoring-extras hosts/kubernetes/home/c1/apps/monitoring-extras --namespace monitoring \
    --set panelCheck.suspend=true > "$work/rendered/app-c1-monitoring-extras-dev-suspended.yaml"
  helm template jellyfin hosts/kubernetes/home/c1/apps/jellyfin --namespace media --set zone=example.com \
    --set sso.labRoot.certificate=false --set setup.enabled=false > "$work/rendered/app-c1-jellyfin-no-lab-ca.yaml"
  helm template jellyfin hosts/kubernetes/home/c1/apps/jellyfin --namespace media --set zone=example.com \
    --set setup.enabled=true > "$work/rendered/app-c1-jellyfin-setup-enabled.yaml"
  if ! grep -q 'name: "sso.labRoot.certificate"' "$work/rendered/root-c1-dev-no-lab-ca.yaml" ||
    grep -q 'name: login-probe$' "$work/rendered/root-c1-dev-no-lab-ca.yaml" ||
    grep -q 'kind: Certificate' "$work/rendered/app-c1-jellyfin-no-lab-ca.yaml" ||
    ! grep -q 'name: "setup.enabled"' "$work/rendered/root-c1-dev-no-lab-ca.yaml" ||
    ! grep -q 'name: "panelCheck.suspend"' "$work/rendered/root-c1-dev-no-lab-ca.yaml" ||
    grep -q 'panelCheck.suspend' "$work/rendered/root-c1.yaml" ||
    ! grep -qE '^  suspend: true$' "$work/rendered/app-c1-monitoring-extras-dev-suspended.yaml" ||
    ! grep -qE '^  suspend: false$' "$work/rendered/app-c1-monitoring-extras.yaml" ||
    ! grep -q 'kind: ExternalSecret' "$work/rendered/app-c1-jellyfin-no-lab-ca.yaml" ||
    ! grep -q 'kind: CronJob' "$work/rendered/app-c1-jellyfin-no-lab-ca.yaml" ||
    ! grep -qE '^  suspend: true$' "$work/rendered/app-c1-jellyfin-no-lab-ca.yaml" ||
    ! grep -qE '^  suspend: true$' "$work/rendered/app-c1-jellyfin.yaml" ||
    ! grep -qE '^  suspend: false$' "$work/rendered/app-c1-jellyfin-setup-enabled.yaml" ||
    grep -q 'setup.enabled' "$work/rendered/root-c1.yaml" ||
    ! grep -q 'kind: CronJob' "$work/rendered/app-c1-jellyfin.yaml" ||
    grep -q 'sso.labRoot.certificate' "$work/rendered/root-c1.yaml" ||
    ! grep -q 'name: login-probe$' "$work/rendered/root-c1.yaml" ||
    ! grep -q 'kind: Certificate' "$work/rendered/app-c1-jellyfin.yaml"; then
    echo "manifests: with labCaIssuer and loginProbe false, jellyfin should get sso.labRoot.certificate false and no Certificate, and login-probe should not be made; with both true (c1), neither change" >&2
    return 1
  fi
  if ! grep -q 'name: labCaIssuer' "$work/rendered/gitops-source-argocd-dev.yaml" ||
    ! grep -q 'name: loginProbe' "$work/rendered/gitops-source-argocd-dev.yaml" ||
    ! grep -q 'name: jellyfinSetup' "$work/rendered/gitops-source-argocd-dev.yaml" ||
    ! grep -q 'name: hubFeed' "$work/rendered/gitops-source-argocd-dev.yaml" ||
    ! grep -q 'name: "feed.enabled"' "$work/rendered/root-c1-dev-no-lab-ca.yaml" ||
    grep -q 'feed.enabled' "$work/rendered/root-c1.yaml" ||
    ! grep -q 'name: panelCheckSuspended' "$work/rendered/gitops-source-argocd-dev.yaml" ||
    ! grep -A1 'name: targetRevision' "$work/rendered/gitops-source-argocd-dev.yaml" | grep -q '0123456789abcdef0123456789abcdef01234567' ||
    grep -qE 'labCaIssuer|loginProbe|jellyfinSetup|hubFeed|panelCheckSuspended|name: targetRevision' "$work/rendered/gitops-source-argocd.yaml"; then
    echo "manifests: k8s_gitops should pass labCaIssuer, loginProbe, jellyfinSetup and hubFeed only when they are false, and panelCheckSuspended only when true" >&2
    return 1
  fi
  # The apps' secrets read from OpenBao (appSecretsStore openbao, D-0058 rule 8): the root with it on,
  # and the three charts whose ExternalSecrets it moves, so the c1/<name> keys are schema-checked. The
  # root refuses it without OpenBao in the cluster, and refuses any other value.
  helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set openbaoInCluster=true --set openbaoSealNode=node-1 --set appSecretsStore=openbao \
    > "$work/rendered/root-c1-app-secrets-openbao.yaml"
  helm template alerts hosts/kubernetes/home/c1/apps/alerts --namespace alerts --set zone=example.com \
    --set auth.store=openbao > "$work/rendered/app-c1-alerts-openbao.yaml"
  helm template monitoring-extras hosts/kubernetes/home/c1/apps/monitoring-extras --namespace monitoring \
    --set ntfy.store=openbao --set heartbeat.store=openbao > "$work/rendered/app-c1-monitoring-extras-secrets-openbao.yaml"
  helm template share-pod hosts/kubernetes/home/c1/apps/share-pod --namespace share-pod --set target=192.0.2.5:22 \
    --set authKey.store=openbao > "$work/rendered/app-c1-share-pod-openbao.yaml"
  local keys
  keys=$(cat "$work/rendered/app-c1-alerts-openbao.yaml" "$work/rendered/app-c1-monitoring-extras-secrets-openbao.yaml" \
    "$work/rendered/app-c1-share-pod-openbao.yaml" | grep -c 'remoteRef: {key: c1/')
  if [ "$keys" != 7 ]; then
    echo "manifests: with store openbao, expected 7 remoteRef keys under c1/, found $keys" >&2
    return 1
  fi
  # share-pod runs containerboot with no token and its state in memory, like vps-egress: the Kubernetes service variables
  # and TS_KUBE_SECRET must be empty, or containerboot stops with "error initializing kube client".
  local spo=$work/rendered/app-c1-share-pod-openbao.yaml
  if ! grep -q 'automountServiceAccountToken: false$' "$spo" || ! grep -q 'enableServiceLinks: false$' "$spo" ||
    ! grep -A1 'name: KUBERNETES_SERVICE_HOST' "$spo" | grep -q 'value: ""' ||
    ! grep -A1 'name: KUBERNETES_SERVICE_PORT' "$spo" | grep -q 'value: ""' ||
    ! grep -A1 'name: TS_KUBE_SECRET' "$spo" | grep -q 'value: ""'; then
    echo "share-pod: expected no token, enableServiceLinks false, and empty KUBERNETES_SERVICE_HOST, KUBERNETES_SERVICE_PORT and TS_KUBE_SECRET" >&2
    return 1
  fi
  # Jellyfin's admin password (plan step 8a): with adminSecret.store openbao an ExternalSecret reads c1/jellyfin-admin key password through
  # store openbao and the in-cluster generator is still rendered (the Application does not prune); with it unset the generator and its
  # CreatedOnce ExternalSecret are all there is. The root passes the store from appSecretsStore.
  helm template jellyfin hosts/kubernetes/home/c1/apps/jellyfin --namespace media --set zone=example.com \
    --set adminSecret.store=openbao > "$work/rendered/app-c1-jellyfin-admin-openbao.yaml"
  helm template jellyfin hosts/kubernetes/home/c1/apps/jellyfin --namespace media --set zone=example.com \
    > "$work/rendered/app-c1-jellyfin-admin-generator.yaml"
  if ! grep -q 'remoteRef: {key: c1/jellyfin-admin, property: password}' "$work/rendered/app-c1-jellyfin-admin-openbao.yaml" ||
    grep -q 'refreshPolicy: CreatedOnce' "$work/rendered/app-c1-jellyfin-admin-openbao.yaml" ||
    ! grep -q 'kind: Password' "$work/rendered/app-c1-jellyfin-admin-openbao.yaml" ||
    grep -q 'remoteRef: {key: c1/jellyfin-admin' "$work/rendered/app-c1-jellyfin-admin-generator.yaml" ||
    ! grep -q 'refreshPolicy: CreatedOnce' "$work/rendered/app-c1-jellyfin-admin-generator.yaml"; then
    echo "manifests: jellyfin's admin Secret should read c1/jellyfin-admin with store openbao (generator still rendered), and be the generator's otherwise" >&2
    return 1
  fi
  helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set openbaoInCluster=true --set openbaoSealNode=node-1 --set appSecretsStore=openbao > "$work/rendered/root-c1-jellyfin-store.yaml"
  if ! grep -A40 '^  name: jellyfin$' "$work/rendered/root-c1-jellyfin-store.yaml" | grep -q 'adminSecret.store'; then
    echo "manifests: the root should pass adminSecret.store to jellyfin when appSecretsStore is set" >&2
    return 1
  fi
  # Grafana's admin account (plan step 8a): with appSecretsStore openbao the root passes grafana.admin.existingSecret, userKey and passwordKey
  # to kube-prometheus-stack and grafanaAdmin.store to monitoring-extras, whose ExternalSecret grafana-admin then reads c1/grafana-admin;
  # a root with no store passes none of them and the chart renders no such ExternalSecret.
  helm template monitoring-extras hosts/kubernetes/home/c1/apps/monitoring-extras --namespace monitoring \
    --set grafanaAdmin.store=openbao > "$work/rendered/app-c1-monitoring-extras-grafana-admin.yaml"
  if [ "$(grep -c 'grafana.admin.existingSecret' "$work/rendered/root-c1-jellyfin-store.yaml")" != 1 ] ||
    ! grep -q 'grafana.admin.passwordKey' "$work/rendered/root-c1-jellyfin-store.yaml" ||
    ! grep -q 'grafanaAdmin.store' "$work/rendered/root-c1-jellyfin-store.yaml" ||
    grep -q 'grafana.admin.existingSecret' "$work/rendered/root-c1-openbao.yaml" ||
    [ "$(grep -c 'remoteRef: {key: c1/grafana-admin' "$work/rendered/app-c1-monitoring-extras-grafana-admin.yaml")" != 2 ]; then
    echo "manifests: with appSecretsStore openbao the root should pass grafana.admin.* and grafanaAdmin.store, and monitoring-extras should read c1/grafana-admin; without it none of that" >&2
    return 1
  fi
  # The keys those charts read, the names dev's secret-source file holds and the runbook's list agree.
  bash "$here/tests/test_app_secrets_contract.sh"
  # Which namespaces may read through each ClusterSecretStore (spec.conditions): every ExternalSecret the apps and roles make
  # is allowed, and default, agent-boxes and sandbox are not.
  bash "$here/tests/test_secret_store_conditions.sh"
  if helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set appSecretsStore=openbao >/dev/null 2>&1; then
    echo "manifests: the root rendered appSecretsStore openbao without openbaoInCluster" >&2
    return 1
  fi
  if helm template root hosts/kubernetes/home/c1/root --set zone=example.com --set gatewayAddress=192.0.2.10 \
    --set openbaoInCluster=true --set appSecretsStore=vault >/dev/null 2>&1; then
    echo "manifests: the root rendered an appSecretsStore other than empty, c1 or openbao" >&2
    return 1
  fi
  # Jellyfin's route sends every spelling of /metrics to the redirect.
  bash "$here/tests/test_jellyfin_metrics_route.sh"
  # c1's own alert rules: promtool checks them and runs their unit tests (rules-tests/).
  if command -v promtool >/dev/null; then
    mkdir -p "$work/rules"
    # With the OpenBao alerts on, so they are checked and tested too.
    helm template x hosts/kubernetes/home/c1/apps/monitoring-extras -n monitoring --set openbao.inCluster=true \
      -s templates/rules.yaml | python3 -c 'import sys, yaml; d = yaml.safe_load(sys.stdin); yaml.safe_dump({"groups": d["spec"]["groups"]}, sys.stdout)' \
      > "$work/rules/c1-lab.rules.yml"
    cp "$here/rules-tests/c1-lab.test.yml" "$work/rules/"
    promtool check rules "$work/rules/c1-lab.rules.yml"
    (cd "$work/rules" && promtool test rules c1-lab.test.yml)
  else
    echo "manifests: promtool not on PATH, rule tests skipped (install-tools.sh builds it)" >&2
  fi
  # What Argo CD will apply must equal what the roles apply today (parity.txt).
  python3 "$here/parity.py" . "$work"
  # What the AppProject allows must cover what every child renders (project_check.py).
  python3 "$here/project_check.py" . "$work"
  kubeconform -strict -summary -output text \
    -schema-location "$work/schemas/core/{{ .ResourceKind }}{{ .KindSuffix }}.json" \
    -schema-location "$work/schemas/crd/{{ .Group }}/{{ .ResourceKind }}_{{ .ResourceAPIVersion }}.json" \
    "$work/rendered"
}

check_identity() {
  # Realm lab imported into a real Keycloak in a container (identity/test_realm.sh), rendered with
  # an extra user so the users loop is tested with more than the owner, a Proxmox client (role proxmox_sso), a secrets store client (k8s_identity_openbao_hosts), an OPNsense client (k8s_identity_opnsense_hosts), and with the test sign-in
  # theme identity/theme/lab mounted the way the role mounts k8s_identity_theme_dir.
  collections
  mkdir -p "$work/identity"
  (cd hosts/ansible && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i localhost, \
    "$here/manifests/render.yml" -e role=k8s_identity -e template=realm.yaml.j2 \
    -e dest="$work/identity/realm.yaml" \
    -e '{"k8s_identity_owner_email":"owner@example.com","k8s_identity_extra_users":[{"username":"viewer.one","groups":["lab-viewers"]}],"k8s_identity_vps_agent_enabled":true,"k8s_identity_jumpbox_agent_enabled":true,"k8s_identity_proxmox_hosts":["pve.example.com"],"k8s_identity_openbao_hosts":["bao.example.com"],"k8s_identity_opnsense_hosts":["fw.example.com"]}' \
    -e k8s_identity_theme_dir="$here/identity/theme/lab" >/dev/null)
  bash "$here/tests/test_user_json.sh"
  bash "$here/identity/test_realm.sh" "$work/identity/realm.yaml" "$here/identity/theme/lab"
}

check_backup() {
  # The c1 backup and restore-test scripts end to end, against a real etcd and restic repository, and
  # the agent box's off-box OPNsense copy against a local restic repository.
  suite_in 1 bash "$here/tests/test_backup.sh"
  suite bash "$here/tests/test_ios_trust_profile.sh"
  suite_in 2 bash "$here/tests/test_restore_pv.sh"
  suite bash "$here/tests/test_restore_hold.sh"
  suite bash "$here/tests/test_restore_skip_env.sh"
  suite bash "$here/tests/test_backup_azure_cert.sh"
  suite bash "$here/tests/test_backup_metrics.sh"
  suite bash "$here/tests/test_backup_repo_init.sh"
  suite bash "$here/tests/test_opnsense_offbox.sh"
  suite bash "$here/tests/test_opnsense_escrow.sh"
  suite bash "$here/tests/test_secrets_bundle_offbox.sh"
  suite bash "$here/tests/test_secrets_store_offbox.sh"
  suite bash "$here/tests/test_secrets_store_restore.sh"
  suite bash "$here/tests/test_secrets_store_snapshots.sh"
  suite bash "$here/tests/test_dev_secrets_teardown.sh"
  suite bash "$here/tests/test_dev_worker_address.sh"
  suite bash "$here/tests/test_box_prove.sh"
  suite bash "$here/tests/test_offbox_manifest.sh"
  suite bash "$here/tests/test_host_escrow.sh"
  suite bash "$here/tests/test_proxmox_firewall_box_rule.sh"
  suite bash "$here/tests/test_proxmox_restic_reader.sh"
  suite bash "$here/tests/test_secrets_store_kv.sh"
  suite bash "$here/tests/test_secrets_store_kv_openbao.sh"
  suite bash "$here/tests/test_secrets_store_wrapper.sh"
  suite bash "$here/tests/test_secrets_store_owner.sh"
  suite bash "$here/tests/test_secrets_store_ssh.sh"
  suite bash "$here/tests/test_ssh_ca_trust.sh"
  suite bash "$here/tests/test_ssh_sign_mac.sh"
  suite bash "$here/tests/test_openbao_prod.sh"
  suite bash "$here/tests/test_rebuild_prod.sh"
  suite bash "$here/tests/test_wait_apps.sh"
  suite bash "$here/tests/test_rebuild_certs_order.sh"
  suite bash "$here/tests/test_rebuild_cronjob_jobs.sh"
  suite bash "$here/tests/test_rebuild_argocd_signin.sh"
  suite bash "$here/tests/test_prod_root_vars.sh"
  suite bash "$here/tests/test_root_gateway_prune.sh"
  suite bash "$here/tests/test_openbao_handover.sh"
  suite bash "$here/tests/test_openbao_refresh.sh"
  suite bash "$here/tests/test_openbao_measure.sh"
  suite bash "$here/tests/test_opnsense_backup_user_cleanup.sh"
  suite bash "$here/tests/test_opnsense_backup_keyfile.sh"
  suite bash "$here/tests/test_identity_signin.sh"
  suite bash "$here/tests/test_jellyfin_signin_check.sh"
  suite bash "$here/tests/test_rebuild_dev_stages.sh"
  suite bash "$here/tests/test_rebuild_panels.sh"
  suite bash "$here/tests/test_rebuild_app_secrets.sh"
  suite bash "$here/tests/test_rebuild_preflight.sh"
  suite bash "$here/tests/test_agent_access_desktop.sh"
  suite bash "$here/tests/test_rebuild_short_log.sh"
  suite bash "$here/tests/test_rebuild_l2_report.sh"
  suite bash "$here/tests/test_rebuild_box_inventory.sh"
  suite bash "$here/tests/test_rebuild_log_pick.sh"
  suite bash "$here/tests/test_rebuild_pin.sh"
  suite bash "$here/tests/test_rebuild_auto.sh"
  suite bash "$here/tests/test_rebuild_diag_vms.sh"
  suite bash "$here/tests/test_rebuild_k8s_fit_contract.sh"
  suite bash "$here/tests/test_opnsense_test.sh"
  suite_in 3 bash "$here/tests/test_lab_test.sh"
  suite bash "$here/tests/test_notebook_runner.sh"
}

check_proxy() {
  # Role proxmox_proxy against a stand-in Proxmox host in a container: the install beside nginx, the move from
  # nginx, its rollbacks, a run killed part-way, an open console across a graceful reload, a host with no nginx.
  suite_in 1 bash "$here/tests/test_proxy.sh"
  # The Proxmox host as c1's restic target on the same stand-in: a real sftp backup, restore and read-only reader.
  suite_in 2 bash "$here/tests/test_backup_sftp.sh"
  # The agent box's own backup user on the same stand-in: a real restic backup and restore through its key, and every refusal.
  suite_in 2 bash "$here/tests/test_restic_box.sh"
  # The Proxmox host job end to end on the same stand-in (key line, check, refusal, apply), and the lifeline's
  # per-user entry loaded by nft.
  collections
  suite_in 3 bash "$here/tests/test_proxmox_host_job.sh"
  suite_in 3 bash "$here/tests/test_lifeline_uid.sh"
}

check_scripts() {
  # Warnings and errors fail; style notes do not (an agent pick, STD-0005).
  git ls-files -z -- '*.sh' | xargs -0 shellcheck --severity=warning
  echo "scripts: ShellCheck passed on $(git ls-files -- '*.sh' | wc -l) scripts"
  bash "$here/tests/test_run_shards.sh"
  bash "$here/tests/test_c1_read.sh"
  bash "$here/tests/test_box_apply.sh"
  bash "$here/tests/test_box_user_check_group.sh"
  bash "$here/tests/test_box_sudo_proof.sh"
  bash "$here/tests/test_proxmox_memory_report.sh"
  bash "$here/tests/test_proxmox_gpu_report.sh"
  bash "$here/tests/test_proxmox_ksm_job.sh"
  bash "$here/tests/test_desktop_allow_ksm.sh"
  bash "$here/tests/test_desktop_401.sh"
  bash "$here/tests/test_narrow_agent_access.sh"
  bash "$here/tests/test_desktop_trust_check.sh"
  bash "$here/tests/test_budget_quota_watcher.sh"
  bash "$here/tests/test_skill_supply_chain_quarantine.sh"
  actionlint -shellcheck="$(command -v shellcheck)"
  echo "scripts: actionlint passed on $(git ls-files -- '.github/workflows/*.yml' | wc -l) workflows"
}

check_vps() {
  # The VPS apps' Compose project and Caddy, rendered, built and run on the runner (spec 0016): `docker compose config`
  # with a stub .env, Caddy's image built with `caddy validate` and `caddy adapt`, and the network smoke test with the
  # role's daemon.json and DOCKER-USER guard in network namespaces.
  bash "$here/tests/test_vps_compose_config.sh"
  bash "$here/tests/test_vps_caddy_validate.sh"
  bash "$here/tests/test_vps_network_smoke.sh"
}

check_vps_alma() {
  # Role vps_app_host on a stand-in AlmaLinux 10 host: the cutover to Docker and the rollback to Podman (spec 0016).
  collections
  bash "$here/tests/test_vps_alma_rollback.sh"
}

check_openbao() {
  # loop-engine's workbench vault against a real OpenBao: c1's pinned image in dev TLS mode, the runbook's policy and
  # login role, and the app's own OpenBaoVault at the pinned commit storing and reading a value; the denials (spec 0018).
  # Then the route the UI is reached by, the UI itself, and its OIDC sign-in against a stand-in Keycloak (spec 0019).
  bash "$here/tests/test_openbao_container.sh"
}

check_plugin_pin() {
  # The OPNsense proof's plugin package: its pinned SHA-256 and its build provenance (opnsense-plugin-pin.sh).
  bash "$here/opnsense-plugin-pin.sh"
}

case "${1:-all}" in
  terraform) check_terraform ;;
  ansible) check_ansible ;;
  manifests) check_manifests ;;
  identity) check_identity ;;
  scripts) check_scripts ;;
  backup) check_backup ;;
  proxy) check_proxy ;;
  plugin-pin) check_plugin_pin ;;
  vps) check_vps ;;
  vps-alma) check_vps_alma ;;
  openbao) check_openbao ;;
  all) check_terraform; check_ansible; check_manifests; check_identity; check_scripts; check_backup; check_proxy ;;
  *) echo "usage: $0 [terraform|ansible|manifests|identity|scripts|backup|proxy|plugin-pin|vps|vps-alma|openbao|all] [K/N]" >&2; exit 2 ;;
esac
if (( shard_n > 1 )); then
  shard_report
  # A shard that ran nothing means the job has fewer suites than shards: the split is wrong, not green.
  (( suite_ran > 0 )) || { echo "run.sh: shard $shard_k/$shard_n ran no suite" >&2; exit 1; }
fi
