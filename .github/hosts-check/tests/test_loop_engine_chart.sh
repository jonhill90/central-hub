#!/usr/bin/env bash
# App loop-engine (services/loop-engine of jonhill90/central-hub-app, `serve`), rendered with c1's live values, with every
# switch off (the baseline each switch is checked against), and with confirmed false.
# Root: loopEngineEnabled true (the default since the owner's go of 2026-12-03) makes the loop-engine Application (with the
# zone and the vault's ignoreDifferences) and project namespace; false makes neither, and nothing named loop-engine; a quoted
# "true" is refused. c1's live values (the owner's go of 2026-12-06, spec 0020's and the owner's go of 2026-12-08), rendered
# with the zone as the root passes it, are the baseline plus secretVault k8s-secret, liveWorkbench, liveBoxes (with boxTokens
# and tty k8s), paperclip, scheduler, starterSeed, workerToken, workerRoute and ragSync, byte for byte, with maxConcurrentRuns 8.
# Chart, baseline: confirmed true
# renders the exact Deployment (no service links, restricted, the token and DSN by variable name only), a ClusterIP-only
# Service, the NetworkPolicy (8090 from hub-mcp and central-hub-app only; DNS, facts-db on 5432 and public HTTPS out), the
# Certificate and the two ExternalSecrets, each reading one property; confirmed false renders only the Namespace and the
# ServiceAccount, with the live switches on too. providerSecrets off adds nothing; on adds ExternalSecret loop-engine-providers,
# a 0400 read-only mount and LOOP_ENGINE_PROVIDER_SECRETS_DIR, in the server container only. liveWorkbench off adds nothing;
# on (only with providerSecrets, the vault or the worker token, refused with all three off) adds --allow-live-workbench to
# serve's command and nothing else, no egress either.
# factsDb.user loop_app with property loop-app-password changes only the DSN's user and the password file's line and
# property; either role with the other's property is refused. secretVault disabled (the default) adds nothing; k8s-secret
# adds the vault's three variables in the server container, the pod's token, the empty Secret workbench-secrets, a Role that
# may only get, patch and update that one Secret, its RoleBinding and egress to the API server, and needs the root's
# ignoreDifferences on that Secret's data; openbao is tested in test_loop_engine_openbao_vault.sh; any other backend, or one
# of the chart's own Secrets as the vault, is refused.
# workerToken off (the baseline) adds nothing; on adds ExternalSecret loop-engine-worker-token (creationPolicy Owner, property
# worker-token of c1/loop-engine only), LOOP_ENGINE_WORKER_TOKEN from it and --worker-token-env, in the server container only;
# none of the chart's own Secrets may be it, and the API token's or the database password's property is refused. liveBoxes off (the
# default) adds nothing; on adds --allow-live-boxes, LOOP_ENGINE_BOX_NAMESPACE, LOOP_ENGINE_BOX_IMAGE (refused unless
# pinned by digest) and LOOP_ENGINE_NAMESPACE (the release's own, app spec 0050), the box namespace (Pod Security restricted), a Role there on Jobs, NetworkPolicies, pods, pods/log and pods/exec only and its RoleBinding, the pod's token
# and egress to the API server, nothing cluster-wide and no Secret; it needs that namespace in the root's
# c1Project.extraNamespaces, and the release's own namespace, default or a kube- one is refused. Over live boxes,
# boxTokens on (app spec 0058) adds LOOP_ENGINE_BOX_TOKENS and only create and delete on Secrets to the box Role, and tty
# k8s adds LOOP_ENGINE_BOX_TTY and nothing else (pods/exec is already granted; no pods/portforward); either without live
# boxes, a quoted boxTokens and a tty other than off or k8s are refused. paperclip on (app spec 0059) adds
# LOOP_ENGINE_PAPERCLIP_ENABLED (and, when paperclip.companyId is non-empty, LOOP_ENGINE_PAPERCLIP_COMPANY_ID) and nothing else;
# paperclip off with companyId set adds nothing; non-string or malformed companyId is refused. vpsEgress off (the live value) adds nothing; on adds
# LOOP_ENGINE_VPS_EGRESS_PROXY (the .svc.cluster.local URL of vps-egress's Service) and LOOP_ENGINE_VPS_EGRESS_HOSTS (the
# VPS's tailnet name) last in the server's env and one egress rule to the vps-egress pods on 1056 before public HTTPS, and
# nothing else; a quoted switch, no host, an IP for a host, the short .svc URL and a URL that is not the policy's proxy are
# refused, vps-egress's allowedClients must list loop-engine while it is on, and the root passes vpsEgressHost as
# vpsEgress.host and switches it on only with vpsEgressEnabled true and vpsEgressHost set. scheduler off (the default)
# adds nothing; on adds --enable-scheduler and --scheduler-tick-seconds (tickSeconds, 1 to 3600) to serve's command and
# nothing else. starterSeed off adds nothing; on (app spec 0053) adds init container starter-seed after facts-pgpass, running
# `seed-starter --pg-dsn-env LOOP_ENGINE_PG_DSN` with serve's image, workingDir, securityContext, mounts and PYTHONPATH, DSN
# and password-file variables (never the API token), and nothing else. workerRoute off (the baseline) adds nothing; on (only with workerToken and the zone) adds HTTPRoute
# loop-engine-worker on the Gateway's https listener, matching POST under /workbench/harness and GET /healthz only, and a
# CiliumNetworkPolicy that lets the Gateway reach 8090; no other path, no http route and nothing else changes. ragSync off (the
# baseline) adds nothing; on renders ExternalSecret loop-engine-feed-token, restricted CronJob loop-engine-rag-sync (reusing
# existing node/python images, GIT_CONFIG_COUNT/http.extraHeader auth, stdlib rag-sync) and both rag-sync NetworkPolicies, and
# the root switches it off when hubFeed is false.
# Bad values are refused. facts-db's live clients list loop-engine. Its client hub-mcp: loopControl on (the
# default), the token ExternalSecret, the read-only mount, the three HUB_MCP_* variables and one egress rule to the loop-engine
# pods on 8090; off adds nothing; both charts pin one commit. Its client central-hub-app (app spec 0025): the same, with the
# three LOOP_ENGINE_* variables, in the app container only. Every 0.0.0.0/0 egress block in loop-engine, hub-mcp,
# central-hub-app and facts-db excepts the same RFC 6890 list.
# Usage: test_loop_engine_chart.sh [dir]   writes the "on" renders into dir (run.sh passes its rendered folder, so kubeconform
# checks them too); a temp folder otherwise.
set -euo pipefail
top=$(cd "$(dirname "$0")/../../.." && pwd)
c1=$top/hosts/kubernetes/home/c1
chart=$c1/apps/loop-engine
out=${1:-$(mktemp -d)}
mkdir -p "$out"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
root=(--set zone=example.com --set gatewayAddress=192.0.2.10)

helm template root "$c1/root" "${root[@]}" > "$tmp/root-default.yaml"
helm template root "$c1/root" "${root[@]}" --set loopEngineEnabled=false > "$tmp/root-off.yaml"
helm template root "$c1/root" "${root[@]}" --set loopEngineEnabled=true > "$out/root-c1-loop-engine.yaml"
# Every switch off: the baseline each switch below is checked against, one at a time.
base=(--namespace loop-engine --set secretVault.backend=disabled --set liveWorkbench.enabled=false
  --set liveBoxes.enabled=false --set liveBoxes.boxTokens=false --set liveBoxes.tty=off --set paperclip.enabled=false
  --set scheduler.enabled=false --set starterSeed.enabled=false --set workerToken.enabled=false --set workerRoute.enabled=false
  --set ragSync.enabled=false)
# c1's live values (the default render, with the zone the root Application passes, which workerRoute needs) and the same
# switches turned on over the baseline by hand.
helm template loop-engine "$chart" --namespace loop-engine --set zone=example.com > "$out/app-c1-loop-engine-live.yaml"
helm template loop-engine "$chart" "${base[@]}" --set secretVault.backend=k8s-secret --set liveWorkbench.enabled=true \
  --set liveBoxes.enabled=true --set liveBoxes.boxTokens=true --set liveBoxes.tty=k8s --set paperclip.enabled=true \
  --set scheduler.enabled=true --set starterSeed.enabled=true --set workerToken.enabled=true --set workerRoute.enabled=true \
  --set ragSync.enabled=true --set zone=example.com > "$tmp/le-live-by-hand.yaml"
helm template loop-engine "$chart" --namespace loop-engine --set confirmed=false > "$tmp/le-off.yaml"
helm template loop-engine "$chart" "${base[@]}" --set confirmed=false > "$tmp/le-off-base.yaml"
helm template loop-engine "$chart" "${base[@]}" > "$tmp/le-base.yaml"
helm template loop-engine "$chart" "${base[@]}" --set confirmed=true > "$out/app-c1-loop-engine-on.yaml"
helm template facts-db "$c1/apps/facts-db" --namespace facts-db > "$tmp/db-live.yaml"
helm template facts-db "$c1/apps/facts-db" --namespace facts-db --set confirmed=true --set load.enabled=true \
  --set load.notebookRepo=https://example.invalid/notebook.git --set load.file=graph/facts.sql > "$tmp/db-load.yaml"
helm template loop-engine "$chart" "${base[@]}" --set confirmed=true \
  --set-json 'clients=[{"namespace":"hub-mcp","name":"hub-mcp"}]' > "$out/app-c1-loop-engine-one-client.yaml"
providers=(--set providerSecrets.enabled=true
  --set-json 'providerSecrets.entries=[{"secretKey":"c1__providers__anthropic","key":"c1/providers","property":"anthropic"}]')
helm template loop-engine "$chart" "${base[@]}" "${providers[@]}" > "$out/app-c1-loop-engine-providers.yaml"
helm template loop-engine "$chart" "${base[@]}" "${providers[@]}" --set liveWorkbench.enabled=true \
  > "$out/app-c1-loop-engine-live-workbench.yaml"
# Live runs with the vault alone, or with the worker token alone, as the key or worker source.
helm template loop-engine "$chart" "${base[@]}" --set secretVault.backend=k8s-secret --set liveWorkbench.enabled=true \
  > "$tmp/le-live-vault.yaml"
helm template loop-engine "$chart" "${base[@]}" --set workerToken.enabled=true --set liveWorkbench.enabled=true \
  > "$tmp/le-live-worker.yaml"
helm template loop-engine "$chart" "${base[@]}" --set factsDb.user=loop_app --set factsDb.property=loop-app-password \
  > "$out/app-c1-loop-engine-loop-app.yaml"
helm template loop-engine "$chart" "${base[@]}" --set secretVault.backend=k8s-secret > "$out/app-c1-loop-engine-vault.yaml"
helm template loop-engine "$chart" "${base[@]}" --set secretVault.backend=k8s-secret \
  --set secretVault.secretName=vault-keys > "$tmp/le-vault-name.yaml"
helm template loop-engine "$chart" "${base[@]}" --namespace other --set secretVault.backend=k8s-secret \
  > "$tmp/le-vault-other-ns.yaml"
helm template loop-engine "$chart" "${base[@]}" --set workerToken.enabled=true > "$out/app-c1-loop-engine-worker.yaml"
helm template loop-engine "$chart" "${base[@]}" --set liveBoxes.enabled=true > "$out/app-c1-loop-engine-boxes.yaml"
helm template loop-engine "$chart" "${base[@]}" --set liveBoxes.enabled=true --set workerToken.enabled=true \
  --set secretVault.backend=k8s-secret > "$out/app-c1-loop-engine-boxes-worker-vault.yaml"
helm template loop-engine "$chart" "${base[@]}" --namespace other --set liveBoxes.enabled=true --set liveBoxes.namespace=boxes \
  --set workerToken.enabled=true --set workerToken.secretName=wt --set workerToken.secretKey=t > "$tmp/le-boxes-other.yaml"
# App spec 0058's box tokens and terminal, each alone over the boxes, and app spec 0059's Paperclip adapter alone.
helm template loop-engine "$chart" "${base[@]}" --set liveBoxes.enabled=true --set liveBoxes.boxTokens=true \
  > "$out/app-c1-loop-engine-box-tokens.yaml"
helm template loop-engine "$chart" "${base[@]}" --set liveBoxes.enabled=true --set liveBoxes.tty=k8s \
  > "$out/app-c1-loop-engine-box-tty.yaml"
helm template loop-engine "$chart" "${base[@]}" --set paperclip.enabled=true > "$out/app-c1-loop-engine-paperclip.yaml"
helm template loop-engine "$chart" "${base[@]}" --set paperclip.enabled=true \
  --set paperclip.companyId=11111111-1111-4111-8111-111111111111 > "$out/app-c1-loop-engine-paperclip-company.yaml"
helm template loop-engine "$chart" "${base[@]}" --set paperclip.enabled=false \
  --set paperclip.companyId=11111111-1111-4111-8111-111111111111 > "$tmp/le-paperclip-off-company.yaml"
# The VPS egress proxy over the baseline (the root passes the host from vpsEgressHost).
helm template loop-engine "$chart" "${base[@]}" --set vpsEgress.enabled=true --set vpsEgress.host=vps.example.ts.net \
  > "$out/app-c1-loop-engine-vps-egress.yaml"
helm template root "$c1/root" "${root[@]}" --set vpsEgressHost=vps.example.ts.net > "$tmp/root-vps-egress-host.yaml"
helm template root "$c1/root" "${root[@]}" --set vpsEgressHost=vps.example.ts.net --set vpsEgressEnabled=false \
  > "$tmp/root-vps-egress-host-off.yaml"
# Local GPU server (Hybrid Dense Embeddings + System-1) over the baseline, and with starterSeed + ragSync to confirm isolation.
helm template loop-engine "$chart" "${base[@]}" --set localLlm.enabled=true --set zone=example.test \
  --set localLlm.cidr=198.51.100.30/32 > "$out/app-c1-loop-engine-local-llm.yaml"
helm template loop-engine "$chart" "${base[@]}" --set localLlm.enabled=true --set zone=example.test \
  --set localLlm.cidr=198.51.100.30/32 --set starterSeed.enabled=true --set ragSync.enabled=true \
  > "$tmp/le-local-llm-with-seed-rag.yaml"
helm template root "$c1/root" "${root[@]}" --set localLlmCidr=198.51.100.30/32 > "$tmp/root-local-llm-cidr.yaml"
helm template root "$c1/root" "${root[@]}" --set localLlmCidr=198.51.100.30/32 --set localLlmEnabled=false \
  > "$tmp/root-local-llm-cidr-off.yaml"
# Render k8s_gitops source-argocd.yaml.j2 with default ("") and with k8s_gitops_source_local_llm_cidr set.
ANSIBLE_CONFIG="$top/hosts/ansible/ansible.cfg" ANSIBLE_LOCALHOST_WARNING=false ANSIBLE_INVENTORY_UNPARSED_WARNING=false \
  ansible-playbook -i localhost, "$top/.github/hosts-check/manifests/render.yml" \
  -e role=k8s_gitops -e template=source-argocd.yaml.j2 -e "dest=$tmp/gitops-source-default.yaml" \
  -e '{"k8s_gitops_engine":"argocd"}' > /dev/null
ANSIBLE_CONFIG="$top/hosts/ansible/ansible.cfg" ANSIBLE_LOCALHOST_WARNING=false ANSIBLE_INVENTORY_UNPARSED_WARNING=false \
  ansible-playbook -i localhost, "$top/.github/hosts-check/manifests/render.yml" \
  -e role=k8s_gitops -e template=source-argocd.yaml.j2 -e "dest=$out/gitops-source-argocd-local-llm.yaml" \
  -e '{"k8s_gitops_engine":"argocd","k8s_gitops_source_local_llm_cidr":"198.51.100.30/32"}' > /dev/null
helm template loop-engine "$chart" "${base[@]}" --set scheduler.enabled=true > "$out/app-c1-loop-engine-scheduler.yaml"
helm template loop-engine "$chart" "${base[@]}" --set starterSeed.enabled=true > "$out/app-c1-loop-engine-starter-seed.yaml"
helm template loop-engine "$chart" "${base[@]}" --set scheduler.enabled=true --set scheduler.tickSeconds=3600 \
  > "$tmp/le-scheduler-tick.yaml"
helm template loop-engine "$chart" "${base[@]}" "${providers[@]}" --set liveWorkbench.enabled=true \
  --set liveBoxes.enabled=true --set workerToken.enabled=true --set secretVault.backend=k8s-secret \
  --set scheduler.enabled=true --set scheduler.tickSeconds=1 > "$out/app-c1-loop-engine-all-switches.yaml"
# The worker's route over the baseline with the worker token (c1's live values have both on: the live render above).
helm template loop-engine "$chart" "${base[@]}" --set workerToken.enabled=true --set workerRoute.enabled=true \
  --set zone=example.com > "$out/app-c1-loop-engine-worker-route.yaml"
# Periodic RAG corpus sync CronJob over the baseline, and the root with hubFeed off (dev).
helm template loop-engine "$chart" "${base[@]}" --set ragSync.enabled=true > "$out/app-c1-loop-engine-rag-sync.yaml"
helm template root "$c1/root" "${root[@]}" --set hubFeed=false > "$tmp/root-hub-feed-off.yaml"
hm=$c1/apps/hub-mcp
hmon=(--set auth.issuer=https://sso.example.com/realms/lab)
helm template hub-mcp "$hm" --namespace hub-mcp "${hmon[@]}" > "$tmp/hm-default.yaml"
helm template hub-mcp "$hm" --namespace hub-mcp "${hmon[@]}" --set loopControl.enabled=false --set loopControl.confirmed=false \
  > "$tmp/hm-off.yaml"
helm template hub-mcp "$hm" --namespace hub-mcp "${hmon[@]}" --set loopControl.enabled=true --set loopControl.confirmed=false \
  > "$out/app-c1-hub-mcp-loop-enabled.yaml"
helm template hub-mcp "$hm" --namespace hub-mcp "${hmon[@]}" --set loopControl.enabled=true --set loopControl.confirmed=true \
  > "$out/app-c1-hub-mcp-loop-on.yaml"
ca=$c1/apps/central-hub-app
helm template central-hub-app "$ca" --namespace central-hub-app > "$tmp/ca-default.yaml"
helm template central-hub-app "$ca" --namespace central-hub-app --set loopControl.enabled=false --set loopControl.confirmed=false \
  > "$tmp/ca-off.yaml"
helm template central-hub-app "$ca" --namespace central-hub-app --set loopControl.enabled=true --set loopControl.confirmed=false \
  > "$out/app-c1-central-hub-app-loop-enabled.yaml"
helm template central-hub-app "$ca" --namespace central-hub-app --set loopControl.enabled=true --set loopControl.confirmed=true \
  > "$out/app-c1-central-hub-app-loop-on.yaml"

python3 -I - "$tmp" "$out" "$c1" <<'EOF'
import ipaddress
import pathlib
import re
import sys

import yaml

tmp, out, c1 = (pathlib.Path(p) for p in sys.argv[1:4])


def docs(path):
    return [d for d in yaml.safe_load_all(path.read_text()) if d]


def one(ds, kind, name=None):
    found = [d for d in ds if d["kind"] == kind and (name is None or d["metadata"]["name"] == name)]
    assert len(found) == 1, (kind, name, len(found))
    return found[0]


def apps(ds):
    return {d["metadata"]["name"] for d in ds if d["kind"] == "Application"}


def destinations(ds):
    return {x["namespace"] for x in one(ds, "AppProject")["spec"]["destinations"]}


# Root: on by default (the live values), and the default is the on render byte for byte; off still renders cleanly.
assert (tmp / "root-default.yaml").read_text() == (out / "root-c1-loop-engine.yaml").read_text()
assert (tmp / "root-default.yaml").read_text() != (tmp / "root-off.yaml").read_text()
root_values = yaml.safe_load((c1 / "root/values.yaml").read_text())
assert root_values["loopEngineEnabled"] is True, root_values["loopEngineEnabled"]
off, on = docs(tmp / "root-off.yaml"), docs(out / "root-c1-loop-engine.yaml")
assert "loop-engine" not in apps(off) and "loop-engine" not in destinations(off)
assert "loop-engine" not in (tmp / "root-off.yaml").read_text()
assert apps(on) - apps(off) == {"loop-engine"}, apps(on) - apps(off)
assert destinations(on) - destinations(off) == {"loop-engine"}
app = one(on, "Application", "loop-engine")["spec"]
assert app["destination"]["namespace"] == "loop-engine"
assert app["source"]["path"].endswith("/loop-engine"), app["source"]
assert app["syncPolicy"]["automated"]["prune"] is True
# The zone, for workerRoute's hostname only, and nothing else as a parameter.
assert app["source"]["helm"]["parameters"] == [{"name": "zone", "value": "example.com"}], app["source"]["helm"]
# The box namespace is a project destination; no other app has it.
assert "hub-agents" in destinations(on), destinations(on)

# Chart, confirmed false (the rollback path): the namespace (restricted) and the ServiceAccount, nothing else, whether c1's
# live switches are on (the default) or off.
for name in ("le-off.yaml", "le-off-base.yaml"):
    d = docs(tmp / name)
    assert sorted(x["kind"] for x in d) == ["Namespace", "ServiceAccount"], (name, [x["kind"] for x in d])
    assert one(d, "Namespace")["metadata"]["labels"]["pod-security.kubernetes.io/enforce"] == "restricted"
    assert one(d, "ServiceAccount")["automountServiceAccountToken"] is False
assert (tmp / "le-off.yaml").read_text() == (tmp / "le-off-base.yaml").read_text()

# Chart, confirmed true with every switch off (the baseline; confirmed is the live value, so that render byte for byte):
# every object, exactly.
le_live = yaml.safe_load((c1 / "apps/loop-engine/values.yaml").read_text())
assert le_live["confirmed"] is True, le_live["confirmed"]
assert le_live["clients"] == [{"namespace": "hub-mcp", "name": "hub-mcp"},
                              {"namespace": "central-hub-app", "name": "central-hub-app"}], le_live["clients"]
assert (tmp / "le-base.yaml").read_text() == (out / "app-c1-loop-engine-on.yaml").read_text()
d = docs(out / "app-c1-loop-engine-on.yaml")
kinds = sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in d)
assert kinds == sorted([
    "Namespace/loop-engine", "ServiceAccount/loop-engine", "ConfigMap/loop-engine-fetch", "Deployment/loop-engine",
    "Service/loop-engine", "NetworkPolicy/loop-engine", "ExternalSecret/loop-engine-api-token",
    "Certificate/loop-engine-facts-db-ca", "ExternalSecret/loop-engine-facts-db",
]), kinds
assert all(x["metadata"].get("namespace", "loop-engine") == "loop-engine" for x in d)

dep = one(d, "Deployment")["spec"]
assert dep["replicas"] == 1
pod = dep["template"]["spec"]
assert pod["enableServiceLinks"] is False
assert pod["automountServiceAccountToken"] is False
sc = pod["securityContext"]
assert sc["runAsNonRoot"] is True and sc["seccompProfile"] == {"type": "RuntimeDefault"}
py = "docker.io/library/python:3.12.12-slim-bookworm@sha256:593bd06efe90efa80dc4eee3948be7c0fde4134606dd40d8dd8dbcade98e669c"
node = "docker.io/library/node:22.21.1-bookworm@sha256:b84d52cd45bfe261096ccbf886955d431b8b9ed01b72eaef588e8886bda09e78"
inits = {c["name"]: c for c in pod["initContainers"]}
assert list(inits) == ["fetch", "deps", "facts-pgpass"], list(inits)
assert inits["fetch"]["image"] == node
assert inits["deps"]["image"] == py and inits["facts-pgpass"]["image"] == py
fenv = {e["name"]: e["value"] for e in inits["fetch"]["env"]}
assert fenv == {"REPO_URL": "https://github.com/jonhill90/central-hub-app.git",
                "COMMIT": "85c631d28c3fd3c8cf690226144ddc5d0deea0e4", "SRC_PATH": "services/loop-engine"}, fenv
deps = inits["deps"]["command"]
assert "--require-hashes" in deps and "--only-binary=:all:" in deps and "--no-deps" in deps, deps
assert deps[-2:] == ["-r", "/app/requirements.txt"], deps
(srv,) = pod["containers"]
assert srv["image"] == py
assert srv["command"] == ["python", "-m", "loop_engine", "serve", "--pg-dsn-env", "LOOP_ENGINE_PG_DSN", "--host", "0.0.0.0",
                          "--port", "8090", "--bearer-token-env", "LOOP_ENGINE_API_TOKEN", "--graphs-dir", "/app/graphs",
                          "--max-concurrent-runs", "8"], srv["command"]
assert le_live["maxConcurrentRuns"] == 8, le_live["maxConcurrentRuns"]
env = {e["name"]: e for e in srv["env"]}
assert env["LOOP_ENGINE_PG_DSN"]["value"] == (
    "host=facts-db.facts-db.svc port=5432 dbname=facts user=facts_loader sslmode=verify-full"
    " sslrootcert=/var/run/loop-engine/facts-db-ca/ca.crt")
assert "password" not in env["LOOP_ENGINE_PG_DSN"]["value"]
assert env["PGPASSFILE"]["value"] == "/var/run/loop-engine/facts-db/pgpass"
assert env["LOOP_ENGINE_API_TOKEN"] == {"name": "LOOP_ENGINE_API_TOKEN",
                                        "valueFrom": {"secretKeyRef": {"name": "loop-engine-api-token", "key": "api-token"}}}
for probe in ("startupProbe", "readinessProbe", "livenessProbe"):
    assert srv[probe]["httpGet"] == {"path": "/healthz", "port": "http"}, probe
for c in pod["initContainers"] + pod["containers"]:
    c_sc = c["securityContext"]
    assert c_sc == {"allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True, "capabilities": {"drop": ["ALL"]}}, c["name"]
mounts = {m["name"]: m for m in srv["volumeMounts"]}
assert mounts["app"]["readOnly"] is True
vols = {v["name"]: v for v in pod["volumes"]}
assert vols["facts-pgpass"]["emptyDir"]["medium"] == "Memory"
assert vols["facts-db-secret"]["secret"]["secretName"] == "loop-engine-facts-db"
assert not vols["facts-db-secret"]["secret"].get("optional")

svc = one(d, "Service")["spec"]
assert svc["type"] == "ClusterIP" and svc["ports"] == [{"name": "http", "port": 8090, "targetPort": "http"}], svc
assert not any(x["kind"] in ("HTTPRoute", "Ingress", "Gateway") for x in d)
assert not any(x["kind"] == "Service" and x["spec"].get("type") in ("LoadBalancer", "NodePort") for x in d)

np = one(d, "NetworkPolicy")["spec"]
assert np["podSelector"] == {} and np["policyTypes"] == ["Ingress", "Egress"]
assert np["ingress"] == [{
    "from": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": ns}},
              "podSelector": {"matchLabels": {"app.kubernetes.io/name": ns}}} for ns in ("hub-mcp", "central-hub-app")],
    "ports": [{"protocol": "TCP", "port": 8090}]}], np["ingress"]
eg = np["egress"]
assert len(eg) == 3, eg
assert eg[0]["ports"] == [{"protocol": "UDP", "port": 53}, {"protocol": "TCP", "port": 53}]
assert eg[0]["to"][0]["podSelector"] == {"matchLabels": {"k8s-app": "kube-dns"}}
assert eg[1] == {"to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "facts-db"}},
                         "podSelector": {"matchLabels": {"app.kubernetes.io/name": "facts-db"}}}],
                 "ports": [{"protocol": "TCP", "port": 5432}]}, eg[1]
assert eg[2]["ports"] == [{"protocol": "TCP", "port": 443}]
block = eg[2]["to"][0]["ipBlock"]
assert block["cidr"] == "0.0.0.0/0"
# Public unicast only: every special-purpose IPv4 block (RFC 6890) is excepted, and a public address is not.
special = ["0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12", "192.0.0.0/24",
           "192.0.2.0/24", "192.88.99.0/24", "192.168.0.0/16", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24",
           "224.0.0.0/4", "240.0.0.0/4"]
assert set(block["except"]) == set(special), block["except"]
nets = [ipaddress.ip_network(n) for n in block["except"]]
for addr in ("127.0.0.1", "192.0.2.10", "198.18.0.1", "203.0.113.5", "255.255.255.255", "100.100.100.100", "10.1.2.3"):
    assert any(ipaddress.ip_address(addr) in n for n in nets), addr
for addr in ("140.82.112.3", "151.101.0.223", "1.1.1.1"):
    assert not any(ipaddress.ip_address(addr) in n for n in nets), addr

tok = one(d, "ExternalSecret", "loop-engine-api-token")["spec"]
assert tok["secretStoreRef"] == {"kind": "ClusterSecretStore", "name": "openbao"}
assert tok["data"] == [{"secretKey": "api-token", "remoteRef": {"key": "c1/loop-engine", "property": "api-token"}}], tok["data"]
pg = one(d, "ExternalSecret", "loop-engine-facts-db")["spec"]
assert pg["data"] == [{"secretKey": "password", "remoteRef": {"key": "c1/facts-db", "property": "loader-password"}}], pg["data"]
assert pg["target"]["template"]["data"]["pgpass"].startswith("facts-db.facts-db.svc:5432:facts:facts_loader:{{ .password")
cert = one(d, "Certificate")["spec"]
assert cert["secretName"] == "loop-engine-facts-db-ca" and cert["issuerRef"] == {"name": "lab-ca", "kind": "ClusterIssuer"}

# facts-db's live clients list loop-engine, so the database admits its pods (and only them, from that namespace) on 5432.
fdb_values = yaml.safe_load((c1 / "apps/facts-db/values.yaml").read_text())
assert {"namespace": "loop-engine", "name": "loop-engine"} in fdb_values["clients"], fdb_values["clients"]
(fdb,) = [x for x in docs(tmp / "db-live.yaml") if x["kind"] == "NetworkPolicy" and x["metadata"]["name"] == "facts-db"]
le_from = {"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "loop-engine"}},
           "podSelector": {"matchLabels": {"app.kubernetes.io/name": "loop-engine"}}}
assert [s for r in fdb["spec"]["ingress"] for s in r["from"] if s == le_from] == [le_from], fdb["spec"]["ingress"]
assert all(r["ports"] == [{"protocol": "TCP", "port": 5432}] for r in fdb["spec"]["ingress"]), fdb["spec"]["ingress"]

# A shorter clients list is one ingress source per entry, all on 8090 and nothing else.
np = one(docs(out / "app-c1-loop-engine-one-client.yaml"), "NetworkPolicy")["spec"]
assert np["ingress"] == [{
    "from": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "hub-mcp"}},
              "podSelector": {"matchLabels": {"app.kubernetes.io/name": "hub-mcp"}}}],
    "ports": [{"protocol": "TCP", "port": 8090}]}], np["ingress"]

# Provider keys (app spec 0038). Off (the live values): no ExternalSecret, volume, mount or variable for them, so nothing
# waits on an OpenBao key.
assert le_live["providerSecrets"] == {"enabled": False, "store": "openbao", "mountPath": "/var/run/loop-engine/providers",
                                      "entries": []}, le_live["providerSecrets"]
assert "providers" not in (out / "app-c1-loop-engine-on.yaml").read_text().replace("model provider", "")
assert "LOOP_ENGINE_PROVIDER_SECRETS_DIR" not in (out / "app-c1-loop-engine-on.yaml").read_text()
# On: the off render plus ExternalSecret loop-engine-providers, reading each entry's one property into its secretKey; the
# server container alone gets the variable and the read-only mount of the 0400 Secret volume.
pd = docs(out / "app-c1-loop-engine-providers.yaml")
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in pd) == sorted(kinds + ["ExternalSecret/loop-engine-providers"])
pes = one(pd, "ExternalSecret", "loop-engine-providers")["spec"]
assert pes == {"refreshInterval": "1h", "secretStoreRef": {"kind": "ClusterSecretStore", "name": "openbao"},
               "target": {"name": "loop-engine-providers", "creationPolicy": "Owner"},
               "data": [{"secretKey": "c1__providers__anthropic",
                         "remoteRef": {"key": "c1/providers", "property": "anthropic"}}]}, pes
ppod = one(pd, "Deployment")["spec"]["template"]["spec"]
(psrv,) = ppod["containers"]
assert [e for e in psrv["env"] if e["name"] == "LOOP_ENGINE_PROVIDER_SECRETS_DIR"] == [
    {"name": "LOOP_ENGINE_PROVIDER_SECRETS_DIR", "value": "/var/run/loop-engine/providers"}], psrv["env"]
assert [m for m in psrv["volumeMounts"] if m["name"] == "providers"] == [
    {"name": "providers", "mountPath": "/var/run/loop-engine/providers", "readOnly": True}], psrv["volumeMounts"]
for c in ppod["initContainers"]:
    assert not any(m["name"] == "providers" for m in c.get("volumeMounts", [])), c["name"]
    assert not any(e["name"] == "LOOP_ENGINE_PROVIDER_SECRETS_DIR" for e in c.get("env", [])), c["name"]
assert [v for v in ppod["volumes"] if v["name"] == "providers"] == [
    {"name": "providers", "secret": {"secretName": "loop-engine-providers", "defaultMode": 0o400}}], ppod["volumes"]
assert ppod["securityContext"]["fsGroup"] == 1000, ppod["securityContext"]  # so the server's group reads the 0400 files
# Everything else is the off render, unchanged.
strip = lambda c: {**c, "env": [e for e in c["env"] if e["name"] != "LOOP_ENGINE_PROVIDER_SECRETS_DIR"],
                   "volumeMounts": [m for m in c["volumeMounts"] if m["name"] != "providers"]}
assert {**ppod, "containers": [strip(psrv)], "volumes": [v for v in ppod["volumes"] if v["name"] != "providers"]} == pod
assert [x for x in pd if x["metadata"]["name"] != "loop-engine-providers" and x["kind"] != "Deployment"] == [
    x for x in d if x["kind"] != "Deployment"]

# Live runs (app spec 0040). On in the live values (checked with them below). Off (the baseline): serve has no
# --allow-live-workbench (the exact command above), so the
# server takes dry runs only and /healthz says live_enabled false.
assert le_live["liveWorkbench"] == {"enabled": True}, le_live["liveWorkbench"]
assert "allow-live-workbench" not in (out / "app-c1-loop-engine-on.yaml").read_text()
assert "allow-live-workbench" not in (out / "app-c1-loop-engine-providers.yaml").read_text()
# On (with the provider keys): the provider render plus the one flag at the end of serve's command, nothing else. The
# NetworkPolicy is the default one: its public-HTTPS rule (443, RFC 6890 blocks excepted, checked above) already reaches a
# provider's public API, so no egress opens for live runs.
lw = docs(out / "app-c1-loop-engine-live-workbench.yaml")
(lsrv,) = one(lw, "Deployment")["spec"]["template"]["spec"]["containers"]
assert lsrv["command"] == srv["command"] + ["--allow-live-workbench"], lsrv["command"]
assert lsrv["command"].count("--allow-live-workbench") == 1
assert {**lsrv, "command": srv["command"]} == psrv
assert [x for x in lw if x["kind"] != "Deployment"] == [x for x in pd if x["kind"] != "Deployment"]
ldep = one(lw, "Deployment")
ldep["spec"]["template"]["spec"]["containers"] = [psrv]
assert ldep == one(pd, "Deployment")
assert one(lw, "NetworkPolicy") == one(d, "NetworkPolicy")
for c in one(lw, "Deployment")["spec"]["template"]["spec"]["initContainers"]:
    assert "--allow-live-workbench" not in str(c), c["name"]

# loop-engine's own role (apps/facts-db loopApp): factsDb.user loop_app with property loop-app-password changes the DSN's
# user and the password file's line and property, and nothing else.
la = docs(out / "app-c1-loop-engine-loop-app.yaml")
(asrv,) = one(la, "Deployment")["spec"]["template"]["spec"]["containers"]
aenv = {e["name"]: e for e in asrv["env"]}
assert aenv["LOOP_ENGINE_PG_DSN"]["value"] == (
    "host=facts-db.facts-db.svc port=5432 dbname=facts user=loop_app sslmode=verify-full"
    " sslrootcert=/var/run/loop-engine/facts-db-ca/ca.crt"), aenv["LOOP_ENGINE_PG_DSN"]
apg = one(la, "ExternalSecret", "loop-engine-facts-db")["spec"]
assert apg["data"] == [{"secretKey": "password", "remoteRef": {"key": "c1/facts-db", "property": "loop-app-password"}}]
assert apg["target"]["template"]["data"]["pgpass"].startswith("facts-db.facts-db.svc:5432:facts:loop_app:{{ .password")
assert "facts_loader" not in (out / "app-c1-loop-engine-loop-app.yaml").read_text()
assert "loader-password" not in (out / "app-c1-loop-engine-loop-app.yaml").read_text()
assert (out / "app-c1-loop-engine-loop-app.yaml").read_text().replace("loop_app", "facts_loader").replace(
    "loop-app-password", "loader-password") == (out / "app-c1-loop-engine-on.yaml").read_text()

# The workbench's vault (app spec 0045). k8s-secret in the live values. disabled (the baseline): nothing of it renders, and the pod mounts no token (the
# exact pod above).
assert {k: le_live["secretVault"][k] for k in ("backend", "secretName")} == {"backend": "k8s-secret", "secretName": "workbench-secrets"}, le_live["secretVault"]
on_text = (out / "app-c1-loop-engine-on.yaml").read_text()
for word in ("LOOP_ENGINE_VAULT", "workbench-secrets", "kind: Role", "RoleBinding", "CiliumNetworkPolicy", "kube-apiserver",
             "automountServiceAccountToken: true"):
    assert word not in on_text, word
# k8s-secret: the on render plus the empty Secret, a Role on that one Secret, its binding and egress to the API server; the
# pod gets its ServiceAccount token and the server container alone the three variables. Nothing else changes.
vd = docs(out / "app-c1-loop-engine-vault.yaml")
added = ["Secret/workbench-secrets", "Role/loop-engine-vault", "RoleBinding/loop-engine-vault",
         "CiliumNetworkPolicy/loop-engine-kube-apiserver"]
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in vd) == sorted(kinds + added)
assert not any(x["kind"] in ("ClusterRole", "ClusterRoleBinding") for x in vd)
assert one(vd, "Secret", "workbench-secrets") == {
    "apiVersion": "v1", "kind": "Secret", "type": "Opaque",
    "metadata": {"name": "workbench-secrets", "namespace": "loop-engine",
                 "annotations": {"argocd.argoproj.io/sync-options": "Prune=false,Delete=false"}}}
# Only get, patch and update, only on that name: RBAC can't bound create, list or watch by name, so none is granted.
assert one(vd, "Role", "loop-engine-vault")["rules"] == [{
    "apiGroups": [""], "resources": ["secrets"], "resourceNames": ["workbench-secrets"], "verbs": ["get", "patch", "update"]}]
rb = one(vd, "RoleBinding", "loop-engine-vault")
assert rb["roleRef"] == {"apiGroup": "rbac.authorization.k8s.io", "kind": "Role", "name": "loop-engine-vault"}, rb
assert rb["subjects"] == [{"kind": "ServiceAccount", "name": "loop-engine", "namespace": "loop-engine"}], rb
assert one(vd, "CiliumNetworkPolicy")["spec"] == {
    "endpointSelector": {"matchLabels": {"app.kubernetes.io/name": "loop-engine"}},
    "egress": [{"toEntities": ["kube-apiserver"],
                "toPorts": [{"ports": [{"port": "443", "protocol": "TCP"}, {"port": "6443", "protocol": "TCP"}]}]}]}
vpod = one(vd, "Deployment")["spec"]["template"]["spec"]
assert vpod["automountServiceAccountToken"] is True
(vsrv,) = vpod["containers"]
vault_env = [e for e in vsrv["env"] if e["name"].startswith("LOOP_ENGINE_VAULT_")]
assert vault_env == [{"name": "LOOP_ENGINE_VAULT_BACKEND", "value": "k8s-secret"},
                     {"name": "LOOP_ENGINE_VAULT_K8S_SECRET", "value": "workbench-secrets"},
                     {"name": "LOOP_ENGINE_VAULT_K8S_NAMESPACE", "value": "loop-engine"}], vault_env
for c in vpod["initContainers"]:
    assert not any(e["name"].startswith("LOOP_ENGINE_VAULT_") for e in c.get("env", [])), c["name"]
assert {**vpod, "automountServiceAccountToken": False,
        "containers": [{**vsrv, "env": [e for e in vsrv["env"] if e not in vault_env]}]} == pod
assert [x for x in vd if x["kind"] != "Deployment" and f'{x["kind"]}/{x["metadata"]["name"]}' not in added] == [
    x for x in d if x["kind"] != "Deployment"]
assert one(vd, "ServiceAccount")["automountServiceAccountToken"] is False
# Another name moves the Secret, the Role's one resourceName and the variable together; another namespace moves the variable
# and the binding's subject with the release.
vn = docs(tmp / "le-vault-name.yaml")
assert one(vn, "Role")["rules"][0]["resourceNames"] == ["vault-keys"]
assert {"name": "LOOP_ENGINE_VAULT_K8S_SECRET", "value": "vault-keys"} in one(vn, "Deployment")["spec"]["template"]["spec"]["containers"][0]["env"]
assert [x["metadata"]["name"] for x in vn if x["kind"] == "Secret"] == ["vault-keys"]
vo = docs(tmp / "le-vault-other-ns.yaml")
assert {"name": "LOOP_ENGINE_VAULT_K8S_NAMESPACE", "value": "other"} in one(vo, "Deployment")["spec"]["template"]["spec"]["containers"][0]["env"]
assert one(vo, "RoleBinding")["subjects"] == [{"kind": "ServiceAccount", "name": "loop-engine", "namespace": "other"}]
assert all(x["metadata"].get("namespace", "other") == "other" for x in vo)
# The switch and the root's ignoreDifferences on the vault's data go together, so Argo CD never counts a saved key as drift.
root_le = root_values["apps"]["loop-engine"]
vault_ignore = {"kind": "Secret", "name": le_live["secretVault"]["secretName"], "namespace": "loop-engine", "jsonPointers": ["/data"]}
if le_live["secretVault"]["backend"] == "k8s-secret":
    assert vault_ignore in root_le.get("ignoreDifferences", []), root_le
else:
    assert "ignoreDifferences" not in root_le, root_le

# The harness queue's worker token (app spec 0044). On in the live values (the owner's go of 2026-12-08). Off (the
# baseline): nothing of it in the on render above; every word of it in the live render.
assert le_live["workerToken"] == {"enabled": True, "secretName": "loop-engine-worker-token", "secretKey": "worker-token",
                                  "store": "openbao", "key": "c1/loop-engine", "property": "worker-token"}, \
    le_live["workerToken"]
for word in ("LOOP_ENGINE_WORKER_TOKEN", "--worker-token-env", "loop-engine-worker-token", "worker-token"):
    assert word not in on_text, word
    assert word in (out / "app-c1-loop-engine-live.yaml").read_text(), word
# On: ExternalSecret loop-engine-worker-token reads property worker-token of c1/loop-engine only (never api-token), owned by
# ESO so it comes back after rebuild-prod (D-0038); the server container alone gets the variable from it, and serve its name.
# Nothing else changes.
wd = docs(out / "app-c1-loop-engine-worker.yaml")
wes_name = "ExternalSecret/loop-engine-worker-token"
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in wd) == sorted(kinds + [wes_name])
wes = one(wd, "ExternalSecret", "loop-engine-worker-token")
assert wes["metadata"] == {"name": "loop-engine-worker-token", "namespace": "loop-engine"}, wes["metadata"]
assert wes["spec"] == {"refreshInterval": "1h", "secretStoreRef": {"kind": "ClusterSecretStore", "name": "openbao"},
                       "target": {"name": "loop-engine-worker-token", "creationPolicy": "Owner"},
                       "data": [{"secretKey": "worker-token",
                                 "remoteRef": {"key": "c1/loop-engine", "property": "worker-token"}}]}, wes["spec"]
assert wes["spec"]["data"][0]["remoteRef"]["property"] != le_live["token"]["property"]
wpod = one(wd, "Deployment")["spec"]["template"]["spec"]
(wsrv,) = wpod["containers"]
assert wsrv["command"] == srv["command"] + ["--worker-token-env", "LOOP_ENGINE_WORKER_TOKEN"], wsrv["command"]
worker_env = [e for e in wsrv["env"] if e["name"] == "LOOP_ENGINE_WORKER_TOKEN"]
assert worker_env == [{"name": "LOOP_ENGINE_WORKER_TOKEN",
                       "valueFrom": {"secretKeyRef": {"name": "loop-engine-worker-token", "key": "worker-token"}}}], worker_env
assert {**wpod, "containers": [{**wsrv, "command": srv["command"], "env": [e for e in wsrv["env"] if e not in worker_env]}]} == pod
assert [x for x in wd if x["kind"] != "Deployment" and x is not wes] == [x for x in d if x["kind"] != "Deployment"]

# Live agent boxes (app spec 0046). On in the live values. Off (the baseline): nothing of them in the on render above, and
# the root's project
# has no box namespace.
# The box image is the server's own stock image and digest (no new image on the nodes), pinned as box_runner checks.
assert le_live["liveBoxes"] == {"enabled": True, "namespace": "hub-agents", "image": le_live["image"],
                                "watchImage": le_live["image"], "boxTokens": True, "tty": "k8s"}, le_live["liveBoxes"]
assert re.fullmatch(r"[a-z0-9][a-z0-9./:_-]{0,200}@sha256:[0-9a-f]{64}", le_live["liveBoxes"]["image"])
assert re.fullmatch(r"[a-z0-9][a-z0-9./:_-]{0,200}@sha256:[0-9a-f]{64}", le_live["liveBoxes"]["watchImage"])
assert le_live["screens"] == {"ttydUrl": "", "nekoUrl": "", "novncUrl": ""}, le_live["screens"]
for word in ("hub-agents", "--allow-live-boxes", "LOOP_ENGINE_BOX_", "LOOP_ENGINE_NAMESPACE", "loop-engine-boxes"):
    assert word not in on_text, word
# On: the box namespace, restricted; a Role there on exactly these resources and verbs; its binding to this chart's
# ServiceAccount; the pod's token, egress to the API server, the flag and the namespace variable. Nothing cluster-wide, no
# Secret, no ConfigMap.
bd = docs(out / "app-c1-loop-engine-boxes.yaml")
badded = ["Namespace/hub-agents", "Role/loop-engine-boxes", "RoleBinding/loop-engine-boxes",
          "CiliumNetworkPolicy/loop-engine-kube-apiserver"]
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in bd) == sorted(kinds + badded)
assert not any(x["kind"] in ("ClusterRole", "ClusterRoleBinding", "Secret", "ExternalSecret") and
               x["metadata"]["name"] not in [y["metadata"]["name"] for y in d if y["kind"] == x["kind"]] for x in bd)
assert one(bd, "Namespace", "hub-agents")["metadata"] == {"name": "hub-agents", "labels": {
    "pod-security.kubernetes.io/enforce": "restricted", "pod-security.kubernetes.io/audit": "restricted",
    "pod-security.kubernetes.io/warn": "restricted"}}
brole = one(bd, "Role", "loop-engine-boxes")
assert brole["metadata"]["namespace"] == "hub-agents", brole["metadata"]
assert brole["rules"] == [
    {"apiGroups": ["batch"], "resources": ["jobs"], "verbs": ["create", "get", "list", "watch", "delete"]},
    {"apiGroups": ["networking.k8s.io"], "resources": ["networkpolicies"], "verbs": ["create", "get", "list", "watch", "delete"]},
    {"apiGroups": [""], "resources": ["pods"], "verbs": ["get", "list", "watch"]},
    {"apiGroups": [""], "resources": ["pods/log"], "verbs": ["get"]},
    {"apiGroups": [""], "resources": ["pods/exec"], "verbs": ["create"]}], brole["rules"]
assert not any("resourceNames" in r or "*" in r["verbs"] or "*" in r["resources"] for r in brole["rules"])
brb = one(bd, "RoleBinding", "loop-engine-boxes")
assert brb["metadata"]["namespace"] == "hub-agents"
assert brb["roleRef"] == {"apiGroup": "rbac.authorization.k8s.io", "kind": "Role", "name": "loop-engine-boxes"}, brb
assert brb["subjects"] == [{"kind": "ServiceAccount", "name": "loop-engine", "namespace": "loop-engine"}], brb
assert one(bd, "CiliumNetworkPolicy") == one(vd, "CiliumNetworkPolicy")
bpod = one(bd, "Deployment")["spec"]["template"]["spec"]
assert bpod["automountServiceAccountToken"] is True
(bsrv,) = bpod["containers"]
assert bsrv["command"] == srv["command"] + ["--allow-live-boxes"], bsrv["command"]
# LOOP_ENGINE_NAMESPACE (app spec 0050) is the release's own, which box_runner names in a box's HUB_LOOP_ENGINE_URL and
# egress rule; without it the app falls back to its default.
box_vars = ("LOOP_ENGINE_BOX_NAMESPACE", "LOOP_ENGINE_BOX_IMAGE", "LOOP_ENGINE_BOX_WATCH_IMAGE", "LOOP_ENGINE_NAMESPACE")
box_env = [e for e in bsrv["env"] if e["name"] in box_vars]
assert box_env == [{"name": "LOOP_ENGINE_BOX_NAMESPACE", "value": "hub-agents"},
                   {"name": "LOOP_ENGINE_BOX_IMAGE", "value": le_live["liveBoxes"]["image"]},
                   {"name": "LOOP_ENGINE_BOX_WATCH_IMAGE", "value": le_live["liveBoxes"]["watchImage"]},
                   {"name": "LOOP_ENGINE_NAMESPACE", "value": "loop-engine"}], box_env
assert [e["name"] for e in bsrv["env"]][-4:] == list(box_vars), bsrv["env"]
for c in bpod["initContainers"]:
    assert not any(e["name"] in box_vars for e in c.get("env", [])), c["name"]
assert {**bpod, "automountServiceAccountToken": False,
        "containers": [{**bsrv, "command": srv["command"], "env": [e for e in bsrv["env"] if e not in box_env]}]} == pod
bnp = one(bd, "NetworkPolicy")["spec"]
base_np = one(d, "NetworkPolicy")["spec"]
assert bnp["ingress"] == [{
    "from": base_np["ingress"][0]["from"] + [
        {"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "hub-agents"}},
         "podSelector": {"matchLabels": {"app.kubernetes.io/name": "hub-agent-box"}}}],
    "ports": [{"protocol": "TCP", "port": 8090}]}], bnp["ingress"]
assert bnp["egress"] == base_np["egress"]
assert [x for x in bd if x["kind"] not in ("Deployment", "NetworkPolicy") and f'{x["kind"]}/{x["metadata"]["name"]}' not in badded] == [
    x for x in d if x["kind"] not in ("Deployment", "NetworkPolicy")]
# All three on: the vault's and the boxes' objects side by side, one API-server egress, and serve's flags in order.
ad = docs(out / "app-c1-loop-engine-boxes-worker-vault.yaml")
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in ad) == sorted(set(kinds + added + badded + [wes_name]))
assert one(ad, "Deployment")["spec"]["template"]["spec"]["containers"][0]["command"][-3:] == [
    "--worker-token-env", "LOOP_ENGINE_WORKER_TOKEN", "--allow-live-boxes"]
# Another release namespace and box namespace move the binding's subject, the Role, the Namespace and the variable together.
bo = docs(tmp / "le-boxes-other.yaml")
assert one(bo, "RoleBinding")["subjects"] == [{"kind": "ServiceAccount", "name": "loop-engine", "namespace": "other"}]
assert one(bo, "Role")["metadata"]["namespace"] == one(bo, "RoleBinding")["metadata"]["namespace"] == "boxes"
assert [x["metadata"]["name"] for x in bo if x["kind"] == "Namespace"] == ["other", "boxes"]
boenv = one(bo, "Deployment")["spec"]["template"]["spec"]["containers"][0]["env"]
assert {"name": "LOOP_ENGINE_BOX_NAMESPACE", "value": "boxes"} in boenv
assert [e for e in boenv if e["name"] == "LOOP_ENGINE_NAMESPACE"] == [{"name": "LOOP_ENGINE_NAMESPACE", "value": "other"}], boenv
assert {"name": "LOOP_ENGINE_WORKER_TOKEN", "valueFrom": {"secretKeyRef": {"name": "wt", "key": "t"}}} in boenv
# The switch and AppProject c1's destination go together: the project lets the app write to the box namespace only while
# the boxes are on.
extra = root_values["c1Project"]["extraNamespaces"]
if le_live["liveBoxes"]["enabled"]:
    assert le_live["liveBoxes"]["namespace"] in extra, extra
else:
    assert "hub-agents" not in extra and le_live["liveBoxes"]["namespace"] not in extra, extra

# Box tokens and the box terminal (app spec 0058), on in the live values (spec 0020), each over the boxes render above.
# boxTokens: LOOP_ENGINE_BOX_TOKENS last in the server's env, and one more rule in the box Role: create and delete on Secrets
# in the box namespace, never get, list or watch and no resourceNames; every other object is the boxes render's.
for word in ("LOOP_ENGINE_BOX_TOKENS", "LOOP_ENGINE_BOX_TTY", "LOOP_ENGINE_PAPERCLIP"):
    assert word not in on_text and word not in (out / "app-c1-loop-engine-boxes.yaml").read_text(), word
secret_rule = {"apiGroups": [""], "resources": ["secrets"], "verbs": ["create", "delete"]}
tokens_env = [{"name": "LOOP_ENGINE_BOX_TOKENS", "value": "1"}]
tty_env = [{"name": "LOOP_ENGINE_BOX_TTY", "value": "k8s"}]
paperclip_env = [{"name": "LOOP_ENGINE_PAPERCLIP_ENABLED", "value": "1"}]
for name, want_env, want_rules in (("app-c1-loop-engine-box-tokens.yaml", tokens_env, brole["rules"] + [secret_rule]),
                                   ("app-c1-loop-engine-box-tty.yaml", tty_env, brole["rules"])):
    xd_ = docs(out / name)
    assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in xd_) == sorted(kinds + badded), name
    xrole = one(xd_, "Role", "loop-engine-boxes")
    assert xrole["metadata"] == brole["metadata"] and xrole["rules"] == want_rules, (name, xrole["rules"])
    assert not any("resourceNames" in r or "*" in r["verbs"] or "*" in r["resources"] for r in xrole["rules"])
    assert not any(r["resources"] == ["pods/portforward"] for r in xrole["rules"]), name
    xpod = one(xd_, "Deployment")["spec"]["template"]["spec"]
    (xsrv,) = xpod["containers"]
    assert xsrv["env"] == bsrv["env"] + want_env, (name, xsrv["env"])
    assert {**xpod, "containers": [{**xsrv, "env": bsrv["env"]}]} == bpod, name
    assert [x for x in xd_ if x["kind"] not in ("Deployment", "Role")] == [x for x in bd if x["kind"] not in ("Deployment", "Role")]
# paperclip: LOOP_ENGINE_PAPERCLIP_ENABLED last in the server's env (plus LOOP_ENGINE_PAPERCLIP_COMPANY_ID when companyId is
# non-empty), nothing else in any object; default companyId stays empty in this public repo (D-0013).
assert le_live["paperclip"] == {"enabled": True, "companyId": ""}, le_live["paperclip"]
assert "LOOP_ENGINE_PAPERCLIP_COMPANY_ID" not in (out / "app-c1-loop-engine-paperclip.yaml").read_text()
assert "LOOP_ENGINE_PAPERCLIP_COMPANY_ID" not in (out / "app-c1-loop-engine-live.yaml").read_text()
pd = docs(out / "app-c1-loop-engine-paperclip.yaml")
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in pd) == kinds
ppod = one(pd, "Deployment")["spec"]["template"]["spec"]
(psrv,) = ppod["containers"]
assert psrv["env"] == srv["env"] + paperclip_env, psrv["env"]
assert {**ppod, "containers": [{**psrv, "env": srv["env"]}]} == pod
assert [x for x in pd if x["kind"] != "Deployment"] == [x for x in d if x["kind"] != "Deployment"]
pcd = docs(out / "app-c1-loop-engine-paperclip-company.yaml")
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in pcd) == kinds
pcpod = one(pcd, "Deployment")["spec"]["template"]["spec"]
(pcsrv,) = pcpod["containers"]
assert pcsrv["env"] == srv["env"] + paperclip_env + [
    {"name": "LOOP_ENGINE_PAPERCLIP_COMPANY_ID", "value": "11111111-1111-4111-8111-111111111111"}], pcsrv["env"]
assert {**pcpod, "containers": [{**pcsrv, "env": srv["env"]}]} == pod
assert [x for x in pcd if x["kind"] != "Deployment"] == [x for x in d if x["kind"] != "Deployment"]
assert (tmp / "le-paperclip-off-company.yaml").read_text() == on_text

# The VPS egress proxy (apps/vps-egress, D-0046 rule 16). Off in the chart's own values, so a render with no host (dev's, and
# every one above) has nothing of it; the root switches it on for c1 (below).
ve_values = yaml.safe_load((c1 / "apps/vps-egress/values.yaml").read_text())
assert le_live["vpsEgress"] == {"enabled": False, "host": "",
                                "proxyURL": "http://vps-egress.vps-egress.svc.cluster.local:1056",
                                "namespace": "vps-egress", "name": "vps-egress", "port": 1056}, le_live["vpsEgress"]
# The proxy URL is vps-egress's own Service, in the .svc.cluster.local form the app accepts (never the short .svc form).
assert le_live["vpsEgress"]["proxyURL"] == f'http://{ve_values["name"]}.{le_live["vpsEgress"]["namespace"]}.svc.cluster.local:{ve_values["proxyPort"]}'
assert le_live["vpsEgress"]["port"] == ve_values["proxyPort"] and le_live["vpsEgress"]["name"] == ve_values["name"]
for path in (out / "app-c1-loop-engine-on.yaml", out / "app-c1-loop-engine-live.yaml"):
    for word in ("LOOP_ENGINE_VPS_EGRESS", "kubernetes.io/metadata.name: vps-egress", "1056"):
        assert word not in path.read_text(), (path.name, word)
# On: the two variables last in the server's env, one egress rule to the proxy's own pods on 1056 before public HTTPS, and
# nothing else in any object.
ved = docs(out / "app-c1-loop-engine-vps-egress.yaml")
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in ved) == kinds
vepod = one(ved, "Deployment")["spec"]["template"]["spec"]
(vesrv,) = vepod["containers"]
assert vesrv["env"] == srv["env"] + [
    {"name": "LOOP_ENGINE_VPS_EGRESS_PROXY", "value": "http://vps-egress.vps-egress.svc.cluster.local:1056"},
    {"name": "LOOP_ENGINE_VPS_EGRESS_HOSTS", "value": "vps.example.ts.net"}], vesrv["env"]
assert {**vepod, "containers": [{**vesrv, "env": srv["env"]}]} == pod
ve_rule = {"to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "vps-egress"}},
                   "podSelector": {"matchLabels": {"app.kubernetes.io/name": "vps-egress"}}}],
           "ports": [{"protocol": "TCP", "port": 1056}]}
base_eg = one(d, "NetworkPolicy")["spec"]["egress"]
venp = one(ved, "NetworkPolicy")["spec"]
assert venp["egress"] == base_eg[:-1] + [ve_rule] + base_eg[-1:], venp["egress"]
assert {**venp, "egress": base_eg} == one(d, "NetworkPolicy")["spec"]
assert [x for x in ved if x["kind"] not in ("Deployment", "NetworkPolicy")] == [
    x for x in d if x["kind"] not in ("Deployment", "NetworkPolicy")]
# The proxy lets loop-engine's own pods in: its allowedClients must list loop-engine while the switch is on (the one without the
# other would answer 409 egress_not_allowed, or open the proxy to a pod with no egress to it).
le_client = {"namespace": "loop-engine", "name": "loop-engine"}
if le_live["vpsEgress"]["enabled"] or root_values["vpsEgressEnabled"]:
    assert le_client in ve_values["allowedClients"], ve_values["allowedClients"]
assert ve_values["allowedClients"] == [
    {"namespace": "central-hub-app", "name": "central-hub-app"},
    le_client,
    {"namespace": "hub-mcp", "name": "hub-mcp"},
], ve_values["allowedClients"]
# The root passes vpsEgressHost as vpsEgress.host only when it is set, and vpsEgress.enabled true only with vpsEgressEnabled
# (on, a real boolean, with vps-egress's own authKey.confirmed) and that host both set, so the default root above (no host,
# as dev) is unchanged and a standalone render of either client never needs a host.
assert root_values["apps"]["loop-engine"]["rootParameters"] == {
    "vpsEgress.host": "vpsEgressHost", "localLlm.cidr": "localLlmCidr"}
assert root_values["apps"]["central-hub-app"]["rootParameters"] == {"vpsEgress.host": "vpsEgressHost"}
assert root_values["apps"]["loop-engine"]["switchAllParameters"] == {
    "vpsEgress.enabled": ["vpsEgressEnabled", "vpsEgressHost"],
    "localLlm.enabled": ["localLlmEnabled", "localLlmCidr"]}
assert root_values["apps"]["central-hub-app"]["switchAllParameters"] == {
    "vpsEgress.enabled": ["vpsEgressEnabled", "vpsEgressHost"]}
assert root_values["vpsEgressHost"] == "" and root_values["vpsEgressEnabled"] is True
assert root_values["localLlmCidr"] == "" and root_values["localLlmEnabled"] is True
assert ve_values["authKey"]["confirmed"] is True and ve_values["vpsTailnetHost"] == ""
for client in ("loop-engine", "central-hub-app"):
    assert yaml.safe_load((c1 / f"apps/{client}/values.yaml").read_text())["vpsEgress"]["enabled"] is False, client
ve_on = {"name": "vpsEgress.enabled", "value": "true"}
ve_host = {"name": "vpsEgress.host", "value": "vps.example.ts.net"}
zone_p = {"name": "zone", "value": "example.com"}
def params(path, name):
    apps = [x for x in docs(path) if x["kind"] == "Application" and x["metadata"]["name"] == name]
    return apps[0]["spec"]["source"].get("helm", {}).get("parameters") if apps else None
# No host (the default root, as dev): the proxy's Application with no host, and neither client switched on.
assert params(tmp / "root-default.yaml", "loop-engine") == [zone_p], params(tmp / "root-default.yaml", "loop-engine")
assert params(tmp / "root-default.yaml", "central-hub-app") == [zone_p]
assert params(tmp / "root-default.yaml", "vps-egress") is None
# Host and switch (c1): both clients switched on with the host, and the proxy given the host.
host_le = params(tmp / "root-vps-egress-host.yaml", "loop-engine")
assert host_le == [ve_on, ve_host, zone_p], host_le
assert params(tmp / "root-vps-egress-host.yaml", "central-hub-app") == [ve_on, ve_host, zone_p]
assert params(tmp / "root-vps-egress-host.yaml", "vps-egress") == [{"name": "vpsTailnetHost", "value": "vps.example.ts.net"}]
# Host with the switch off: the host only, no switch, and no proxy Application.
assert params(tmp / "root-vps-egress-host-off.yaml", "loop-engine") == [ve_host, zone_p]
assert params(tmp / "root-vps-egress-host-off.yaml", "central-hub-app") == [ve_host, zone_p]
assert params(tmp / "root-vps-egress-host-off.yaml", "vps-egress") is None
assert not [x for x in docs(tmp / "root-vps-egress-host-off.yaml") if x["metadata"]["name"] == "vps-egress"]

# Local GPU server (Hybrid Dense Embeddings + System-1). Off in the chart's own values, so standalone and dev renders stay
# clean without a CIDR; the root switches it on for c1 once localLlmCidr is set by Ansible (k8s_gitops_source_local_llm_cidr).
assert le_live["localLlm"] == {
    "enabled": False, "host": "llm", "cidr": "", "embeddingsPort": 8080, "system1Port": 8082,
    "system1PolicyMode": "advisory", "mountPath": "/var/run/loop-engine/local-llm",
    "secretName": "loop-engine-local-llm", "secretKey": "api-key",
    "store": "openbao", "key": "c1/loop-engine", "property": "local-llm-api-key"}, le_live["localLlm"]
for path in (out / "app-c1-loop-engine-on.yaml", out / "app-c1-loop-engine-live.yaml"):
    for word in ("HUB_EMBEDDINGS_", "HUB_SYSTEM1_", "loop-engine-local-llm", "local-llm-api-key"):
        assert word not in path.read_text(), (path.name, word)
lld = docs(out / "app-c1-loop-engine-local-llm.yaml")
ll_added = ["ExternalSecret/loop-engine-local-llm", "NetworkPolicy/loop-engine-local-llm"]
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in lld) == sorted(kinds + ll_added)
llpod = one(lld, "Deployment")["spec"]["template"]["spec"]
(llsrv,) = llpod["containers"]
ll_env = [
    {"name": "HUB_EMBEDDINGS_URL", "value": "http://llm.example.test:8080/v1"},
    {"name": "HUB_EMBEDDINGS_API_KEY_FILE", "value": "/var/run/loop-engine/local-llm/api-key"},
    {"name": "HUB_SYSTEM1_URL", "value": "http://llm.example.test:8082"},
    {"name": "HUB_SYSTEM1_API_KEY_FILE", "value": "/var/run/loop-engine/local-llm/api-key"},
    {"name": "HUB_SYSTEM1_POLICY_MODE", "value": "advisory"},
]
assert llsrv["env"] == srv["env"] + ll_env, llsrv["env"]
assert [m for m in llsrv["volumeMounts"] if m["name"] == "local-llm"] == [
    {"name": "local-llm", "mountPath": "/var/run/loop-engine/local-llm", "readOnly": True}], llsrv["volumeMounts"]
assert [v for v in llpod["volumes"] if v["name"] == "local-llm"] == [{
    "name": "local-llm", "secret": {
        "secretName": "loop-engine-local-llm", "defaultMode": 0o400,
        "items": [{"key": "api-key", "path": "api-key"}]}}], llpod["volumes"]
assert "optional" not in next(v for v in llpod["volumes"] if v["name"] == "local-llm")["secret"]
for c in llpod["initContainers"]:
    assert not any(m["name"] == "local-llm" for m in c.get("volumeMounts", [])), c["name"]
    assert not any(e["name"].startswith(("HUB_EMBEDDINGS_", "HUB_SYSTEM1_")) for e in c.get("env", [])), c["name"]
assert {**llpod,
        "containers": [{**llsrv, "env": [e for e in llsrv["env"] if e not in ll_env],
                        "volumeMounts": [m for m in llsrv["volumeMounts"] if m["name"] != "local-llm"]}],
        "volumes": [v for v in llpod["volumes"] if v["name"] != "local-llm"]} == pod
lles = one(lld, "ExternalSecret", "loop-engine-local-llm")
assert lles["metadata"] == {"name": "loop-engine-local-llm", "namespace": "loop-engine"}, lles["metadata"]
assert lles["spec"] == {
    "refreshInterval": "1h",
    "secretStoreRef": {"kind": "ClusterSecretStore", "name": "openbao"},
    "target": {"name": "loop-engine-local-llm", "creationPolicy": "Owner"},
    "data": [{"secretKey": "api-key",
              "remoteRef": {"key": "c1/loop-engine", "property": "local-llm-api-key"}}]}, lles["spec"]
llnp = one(lld, "NetworkPolicy", "loop-engine-local-llm")
assert llnp["metadata"] == {"name": "loop-engine-local-llm", "namespace": "loop-engine"}, llnp["metadata"]
assert llnp["spec"] == {
    "podSelector": {"matchLabels": {"app.kubernetes.io/name": "loop-engine"}},
    "policyTypes": ["Egress"],
    "egress": [{"to": [{"ipBlock": {"cidr": "198.51.100.30/32"}}],
                "ports": [{"protocol": "TCP", "port": 8080}, {"protocol": "TCP", "port": 8082}]}]}, llnp["spec"]
# Existing NetworkPolicy/loop-engine stays untouched, and all other objects match baseline.
assert one(lld, "NetworkPolicy", "loop-engine") == one(d, "NetworkPolicy", "loop-engine")
assert [x for x in lld if x["kind"] != "Deployment" and f'{x["kind"]}/{x["metadata"]["name"]}' not in ll_added] == [
    x for x in d if x["kind"] != "Deployment"]
# With starterSeed and ragSync enabled too, neither starter-seed nor rag-sync ever receives localLlm env vars or Secret volume.
llsr = docs(tmp / "le-local-llm-with-seed-rag.yaml")
for c in one(llsr, "Deployment")["spec"]["template"]["spec"]["initContainers"]:
    assert not any(m["name"] == "local-llm" for m in c.get("volumeMounts", [])), c["name"]
    assert not any(e["name"].startswith(("HUB_EMBEDDINGS_", "HUB_SYSTEM1_")) for e in c.get("env", [])), c["name"]
rs_ll_pod = one(llsr, "CronJob", "loop-engine-rag-sync")["spec"]["jobTemplate"]["spec"]["template"]["spec"]
assert not any(v["name"] == "local-llm" for v in rs_ll_pod["volumes"])
for c in rs_ll_pod["initContainers"] + rs_ll_pod["containers"]:
    assert not any(m["name"] == "local-llm" for m in c.get("volumeMounts", [])), c["name"]
    assert not any(e["name"].startswith(("HUB_EMBEDDINGS_", "HUB_SYSTEM1_")) for e in c.get("env", [])), c["name"]
# Root wiring for localLlmCidr + localLlmEnabled.
ll_on = {"name": "localLlm.enabled", "value": "true"}
ll_cidr = {"name": "localLlm.cidr", "value": "198.51.100.30/32"}
assert params(tmp / "root-local-llm-cidr.yaml", "loop-engine") == [ll_on, ll_cidr, zone_p], \
    params(tmp / "root-local-llm-cidr.yaml", "loop-engine")
assert params(tmp / "root-local-llm-cidr.yaml", "central-hub-app") == [zone_p]
assert params(tmp / "root-local-llm-cidr-off.yaml", "loop-engine") == [ll_cidr, zone_p], \
    params(tmp / "root-local-llm-cidr-off.yaml", "loop-engine")
# k8s_gitops role wiring: default "", declared in argument_specs, and source-argocd.yaml.j2 passes localLlmCidr only when set.
gitops_role = c1.parents[2] / "ansible/roles/k8s_gitops"
gitops_defaults = yaml.safe_load((gitops_role / "defaults/main.yml").read_text())
assert gitops_defaults["k8s_gitops_source_local_llm_cidr"] == "", gitops_defaults["k8s_gitops_source_local_llm_cidr"]
gitops_specs = yaml.safe_load((gitops_role / "meta/argument_specs.yml").read_text())["argument_specs"]["main"]["options"]
assert gitops_specs["k8s_gitops_source_local_llm_cidr"]["type"] == "str"
assert gitops_specs["k8s_gitops_source_local_llm_cidr"]["default"] == ""
app_off = one(docs(tmp / "gitops-source-default.yaml"), "Application")
assert not any(p["name"] == "localLlmCidr" for p in app_off["spec"]["source"]["helm"]["parameters"])
app_on = one(docs(out / "gitops-source-argocd-local-llm.yaml"), "Application")
assert {"name": "localLlmCidr", "value": "198.51.100.30/32"} in app_on["spec"]["source"]["helm"]["parameters"]

# The loop scheduler (app spec 0047). On in the live values. Off (the baseline): nothing of it in the on render above.
assert le_live["scheduler"] == {"enabled": True, "tickSeconds": 30}, le_live["scheduler"]
for word in ("--enable-scheduler", "--scheduler-tick-seconds", "LOOP_ENGINE_ENABLE_SCHEDULER"):
    assert word not in on_text, word
# On: serve's two flags, with the tick as a string argument, and nothing else in any object.
sd = docs(out / "app-c1-loop-engine-scheduler.yaml")
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in sd) == kinds
spod = one(sd, "Deployment")["spec"]["template"]["spec"]
(ssrv,) = spod["containers"]
assert ssrv["command"] == srv["command"] + ["--enable-scheduler", "--scheduler-tick-seconds", "30"], ssrv["command"]
assert {**spod, "containers": [{**ssrv, "command": srv["command"]}]} == pod
assert [x for x in sd if x["kind"] != "Deployment"] == [x for x in d if x["kind"] != "Deployment"]
st = one(docs(tmp / "le-scheduler-tick.yaml"), "Deployment")["spec"]["template"]["spec"]["containers"][0]["command"]
assert st[-3:] == ["--enable-scheduler", "--scheduler-tick-seconds", "3600"], st
# The starter seed (app spec 0053). On in the live values. Off (the baseline): no init container of it in the on render.
assert le_live["starterSeed"] == {"enabled": True}, le_live["starterSeed"]
for word in ("starter-seed", "seed-starter"):
    assert word not in on_text, word
# On: one more init container, last, with serve's own image, user, code, DSN and password file (never the API token), and
# nothing else in any object.
kd = docs(out / "app-c1-loop-engine-starter-seed.yaml")
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in kd) == kinds
kpod = one(kd, "Deployment")["spec"]["template"]["spec"]
assert [c["name"] for c in kpod["initContainers"]] == ["fetch", "deps", "facts-pgpass", "starter-seed"], kpod["initContainers"]
seed = kpod["initContainers"][-1]
assert seed["command"] == ["python", "-m", "loop_engine", "seed-starter", "--pg-dsn-env", "LOOP_ENGINE_PG_DSN"], seed["command"]
assert seed["image"] == srv["image"] == py and seed["workingDir"] == srv["workingDir"] == "/tmp"
assert seed["securityContext"] == srv["securityContext"]
assert seed["env"] == [e for e in srv["env"] if e["name"] != "LOOP_ENGINE_API_TOKEN"], seed["env"]
assert [e["name"] for e in seed["env"]] == ["PYTHONPATH", "PYTHONDONTWRITEBYTECODE", "PYTHONUNBUFFERED", "HOME",
                                            "TRUSTED_LEDGER_PATH", "LOOP_ENGINE_AUTHORED_GRAPHS_DIR", "HUB_BRAIN_DB_PATH",
                                            "LOOP_ENGINE_PG_DSN", "PGPASSFILE"], seed["env"]
assert not any("valueFrom" in e for e in seed["env"]) and "password" not in str(seed["env"])
assert seed["volumeMounts"] == srv["volumeMounts"], seed["volumeMounts"]
assert all(m.get("readOnly") for m in seed["volumeMounts"] if m["name"] not in ("tmp", "data")), seed["volumeMounts"]
assert seed["resources"] == srv["resources"]
assert set(seed) == {"name", "image", "command", "workingDir", "env", "resources", "securityContext", "volumeMounts"}, set(seed)
assert {**kpod, "initContainers": kpod["initContainers"][:-1]} == pod
assert [x for x in kd if x["kind"] != "Deployment"] == [x for x in d if x["kind"] != "Deployment"]
# Live: the same init container, last, over the live render's own pod.
lseed = one(docs(out / "app-c1-loop-engine-live.yaml"), "Deployment")["spec"]["template"]["spec"]["initContainers"]
assert [c["name"] for c in lseed] == ["fetch", "deps", "facts-pgpass", "starter-seed"] and lseed[-1] == seed, lseed

# Every switch on: serve's flags in order, and the scheduler adds no object to the others'.
xd = docs(out / "app-c1-loop-engine-all-switches.yaml")
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in xd) == sorted(
    set(kinds + added + badded + ["ExternalSecret/loop-engine-providers", wes_name]))
assert one(xd, "Deployment")["spec"]["template"]["spec"]["containers"][0]["command"][len(srv["command"]):] == [
    "--allow-live-workbench", "--worker-token-env", "LOOP_ENGINE_WORKER_TOKEN", "--allow-live-boxes",
    "--enable-scheduler", "--scheduler-tick-seconds", "1"]

# Live runs with the vault alone or the worker token alone as their key or worker source: that switch's own render plus the
# one flag, nothing else.
for name, alone, flags in (("le-live-vault.yaml", "app-c1-loop-engine-vault.yaml", []),
                           ("le-live-worker.yaml", "app-c1-loop-engine-worker.yaml",
                            ["--worker-token-env", "LOOP_ENGINE_WORKER_TOKEN"])):
    lv, sv = docs(tmp / name), docs(out / alone)
    lvdep = one(lv, "Deployment")
    cmd = lvdep["spec"]["template"]["spec"]["containers"][0]["command"]
    assert cmd == srv["command"] + ["--allow-live-workbench"] + flags, (name, cmd)
    lvdep["spec"]["template"]["spec"]["containers"][0]["command"] = srv["command"] + flags
    assert lvdep == one(sv, "Deployment"), name
    assert [x for x in lv if x["kind"] != "Deployment"] == [x for x in sv if x["kind"] != "Deployment"], name

# c1's live values (the owner's go of 2026-12-06, spec 0020's and the owner's go of 2026-12-08): the baseline with
# secretVault k8s-secret, liveWorkbench, liveBoxes (boxTokens, tty k8s), paperclip, scheduler, starterSeed, workerToken and
# workerRoute on, byte for byte the same switches set by hand (with the root's zone); no provider keys. The zone stays empty
# here: only the root Application passes it.
assert (out / "app-c1-loop-engine-live.yaml").read_text() == (tmp / "le-live-by-hand.yaml").read_text()
assert le_live["providerSecrets"]["enabled"] is False
assert le_live["workerToken"]["enabled"] is True and le_live["workerRoute"]["enabled"] is True
assert le_live["workerRoute"] == {"enabled": True, "host": "loop-worker",
                                  "gateway": {"name": "apps", "namespace": "gateway", "hostSuffix": "apps.c1.prod"}}, \
    le_live["workerRoute"]
assert le_live["zone"] == "", le_live["zone"]
ld = docs(out / "app-c1-loop-engine-live.yaml")
radded = ["HTTPRoute/loop-engine-worker", "CiliumNetworkPolicy/loop-engine-gateway-ingress"]
rag_added = ["ExternalSecret/loop-engine-feed-token", "CronJob/loop-engine-rag-sync",
             "NetworkPolicy/loop-engine-rag-sync", "NetworkPolicy/loop-engine-rag-sync-ingress"]
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in ld) == sorted(
    set(kinds + added + badded + radded + rag_added + [wes_name]))
assert [x["metadata"]["name"] for x in ld if x["kind"] == "HTTPRoute"] == ["loop-engine-worker"]
assert not any(x["kind"] in ("Ingress", "Gateway", "ClusterRole", "ClusterRoleBinding") for x in ld)
assert not any(x["kind"] == "ExternalSecret" and x["metadata"]["name"] == "loop-engine-providers" for x in ld)
assert one(ld, "NetworkPolicy", "loop-engine") == one(bd, "NetworkPolicy", "loop-engine")
assert one(ld, "CiliumNetworkPolicy", "loop-engine-kube-apiserver") == one(vd, "CiliumNetworkPolicy")
assert one(ld, "ExternalSecret", "loop-engine-worker-token") == wes
assert one(ld, "Secret", "workbench-secrets") == one(vd, "Secret", "workbench-secrets")
assert one(ld, "Role", "loop-engine-vault") == one(vd, "Role", "loop-engine-vault")
assert one(ld, "Role", "loop-engine-boxes") == one(docs(out / "app-c1-loop-engine-box-tokens.yaml"), "Role", "loop-engine-boxes")
assert one(ld, "Namespace", "hub-agents") == one(bd, "Namespace", "hub-agents")
lpod = one(ld, "Deployment")["spec"]["template"]["spec"]
assert lpod["automountServiceAccountToken"] is True
(lsrv,) = lpod["containers"]
assert lsrv["command"] == srv["command"] + ["--allow-live-workbench", "--worker-token-env", "LOOP_ENGINE_WORKER_TOKEN",
                                            "--allow-live-boxes", "--enable-scheduler", "--scheduler-tick-seconds",
                                            "30"], lsrv["command"]
assert [e for e in lsrv["env"] if e["name"].startswith("LOOP_ENGINE_") and e["name"] not in env] == (
    vault_env + worker_env + box_env + tokens_env + tty_env + paperclip_env)
# The vault's Secret and the root's ignoreDifferences on its data, and the box namespace and the project, go together (both
# checked above with these live values).
assert vault_ignore in root_le["ignoreDifferences"] and "hub-agents" in extra


# The worker's route (app spec 0044). On in the live values (the owner's go of 2026-12-08). Off (the baseline): no
# HTTPRoute and no Gateway ingress in any render above but the live one.
for path in out.glob("app-c1-loop-engine-*.yaml"):
    if "worker-route" not in path.name and path.name != "app-c1-loop-engine-live.yaml":
        assert "HTTPRoute" not in path.read_text() and "gateway-ingress" not in path.read_text(), path.name
# On, over the worker token: the worker render plus the route and the Gateway's ingress to 8090, nothing else.
rd = docs(out / "app-c1-loop-engine-worker-route.yaml")
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in rd) == sorted(kinds + radded + [wes_name])
assert [x for x in rd if f'{x["kind"]}/{x["metadata"]["name"]}' not in radded] == wd
route = one(rd, "HTTPRoute")
assert route["metadata"] == {"name": "loop-engine-worker", "namespace": "loop-engine"}, route["metadata"]
# Only the https listener of Gateway apps (never http, never a short name), on the long name the wildcard DNS and the
# wildcard certificate cover.
assert route["spec"] == {
    "parentRefs": [{"name": "apps", "namespace": "gateway", "sectionName": "https"}],
    "hostnames": ["loop-worker.apps.c1.prod.example.com"],
    "rules": [{"matches": [{"path": {"type": "PathPrefix", "value": "/workbench/harness"}, "method": "POST"},
                           {"path": {"type": "Exact", "value": "/healthz"}, "method": "GET"}],
               "backendRefs": [{"name": "loop-engine", "port": 8090}]}]}, route["spec"]
assert not any("filters" in r for r in route["spec"]["rules"])


# Gateway API's matching (HTTPRoute, HTTPPathMatch): PathPrefix matches whole path segments, Exact the whole path, and a
# match with a method only that method. True when some rule of the route takes the request.
def routed(method, path):
    for rule in route["spec"]["rules"]:
        for m in rule["matches"]:
            want, kind = m["path"]["value"], m["path"]["type"]
            if kind == "Exact":
                hit = path == want
            else:
                assert kind == "PathPrefix", kind
                prefix = want.rstrip("/")
                hit = path == prefix or path.startswith(prefix + "/")
            if hit and m.get("method", method) == method:
                return True
    return False


for method, path in (("POST", "/workbench/harness/workers/register"), ("POST", "/workbench/harness/poll"),
                     ("POST", "/workbench/harness/jobs/j1/heartbeat"), ("POST", "/workbench/harness/jobs/j1/complete"),
                     ("GET", "/healthz")):
    assert routed(method, path), (method, path)
for method, path in (("GET", "/workbench/secrets"), ("POST", "/workbench/secrets"), ("GET", "/workbench/boxes"),
                     ("POST", "/workbench/boxes"), ("GET", "/runs"), ("POST", "/runs"), ("GET", "/graphs"),
                     ("GET", "/pressure"), ("POST", "/workbench/chat"), ("GET", "/workbench/schedules"), ("GET", "/"),
                     ("POST", "/workbench/harnessx"), ("POST", "/workbench"), ("GET", "/workbench/harness/workers"),
                     ("GET", "/workbench/harness/jobs/j1"), ("POST", "/healthz"), ("GET", "/healthz/x"),
                     ("GET", "/healthzx"), ("DELETE", "/workbench/harness/poll")):
    assert not routed(method, path), (method, path)
# Cilium's reserved ingress identity on 8090 of the server's pod only; the kube NetworkPolicy is unchanged.
assert one(rd, "CiliumNetworkPolicy", "loop-engine-gateway-ingress")["spec"] == {
    "endpointSelector": {"matchLabels": {"app.kubernetes.io/name": "loop-engine"}},
    "ingress": [{"fromEntities": ["ingress"], "toPorts": [{"ports": [{"port": "8090", "protocol": "TCP"}]}]}]}
assert one(rd, "NetworkPolicy") == one(d, "NetworkPolicy")
# c1's live values: the same two objects and the same worker token in the live render.
lr = ld
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in lr) == sorted(
    set(kinds + added + badded + radded + rag_added + [wes_name]))
assert one(lr, "ExternalSecret", "loop-engine-worker-token") == wes
assert one(lr, "HTTPRoute") == route
assert one(lr, "CiliumNetworkPolicy", "loop-engine-gateway-ingress") == one(rd, "CiliumNetworkPolicy",
                                                                            "loop-engine-gateway-ingress")
assert one(lr, "Deployment")["spec"]["template"]["spec"]["containers"][0]["command"][len(srv["command"]):] == [
    "--allow-live-workbench", "--worker-token-env", "LOOP_ENGINE_WORKER_TOKEN", "--allow-live-boxes",
    "--enable-scheduler", "--scheduler-tick-seconds", "30"]

# Periodic RAG corpus sync CronJob (templates/rag-sync.yaml). On in the live values. Off (the baseline): nothing of it.
assert le_live["ragSync"] == {
    "enabled": True, "schedule": "45 */6 * * *", "feedStore": "openbao", "feedKey": "c1/hub-feed",
    "docsRepo": "https://github.com/jonhill90/central-hub.git",
    "notebookRepo": "https://github.com/jonhill90/agent-notebook.git",
    "corpusSize": "256Mi", "activeDeadlineSeconds": 900}, le_live["ragSync"]
for word in ("loop-engine-rag-sync", "loop-engine-feed-token", "clone-corpus", "kind: CronJob"):
    assert word not in on_text, word
rsd = docs(out / "app-c1-loop-engine-rag-sync.yaml")
assert sorted(f'{x["kind"]}/{x["metadata"]["name"]}' for x in rsd) == sorted(kinds + rag_added)
assert [x for x in rsd if f'{x["kind"]}/{x["metadata"]["name"]}' not in rag_added] == d
rs_es = one(rsd, "ExternalSecret", "loop-engine-feed-token")
assert rs_es["metadata"] == {"name": "loop-engine-feed-token", "namespace": "loop-engine"}
assert rs_es["spec"] == {
    "refreshInterval": "1m",
    "secretStoreRef": {"kind": "ClusterSecretStore", "name": "openbao"},
    "target": {"name": "loop-engine-feed-token", "creationPolicy": "Owner"},
    "data": [{"secretKey": "notebook-token", "remoteRef": {"key": "c1/hub-feed", "property": "notebook-token"}}]}, rs_es["spec"]
rs_cj = one(rsd, "CronJob", "loop-engine-rag-sync")
assert rs_cj["metadata"] == {"name": "loop-engine-rag-sync", "namespace": "loop-engine"}
rs_spec = rs_cj["spec"]
assert rs_spec["schedule"] == "45 */6 * * *"
assert rs_spec["concurrencyPolicy"] == "Forbid"
assert rs_spec["successfulJobsHistoryLimit"] == 2 and rs_spec["failedJobsHistoryLimit"] == 2
rs_job = rs_spec["jobTemplate"]["spec"]
assert rs_job["activeDeadlineSeconds"] == 900
assert rs_job["template"]["metadata"]["labels"] == {"app.kubernetes.io/name": "loop-engine-rag-sync"}
rs_pod = rs_job["template"]["spec"]
assert rs_pod["restartPolicy"] == "Never"
assert rs_pod["serviceAccountName"] == "loop-engine"
assert rs_pod["automountServiceAccountToken"] is False
assert rs_pod["enableServiceLinks"] is False
assert rs_pod["securityContext"] == {
    "runAsNonRoot": True, "runAsUser": 1000, "runAsGroup": 1000, "fsGroup": 1000,
    "seccompProfile": {"type": "RuntimeDefault"}}, rs_pod["securityContext"]
rs_inits = {c["name"]: c for c in rs_pod["initContainers"]}
assert list(rs_inits) == ["fetch", "clone-corpus"], list(rs_inits)
assert rs_inits["fetch"]["image"] == node and rs_inits["clone-corpus"]["image"] == node
assert rs_inits["fetch"]["command"] == ["/bin/sh", "/fetch/fetch.sh"]
assert {e["name"]: e["value"] for e in rs_inits["fetch"]["env"]} == {
    "REPO_URL": "https://github.com/jonhill90/central-hub-app.git",
    "COMMIT": "85c631d28c3fd3c8cf690226144ddc5d0deea0e4",
    "SRC_PATH": "services/loop-engine"}
assert not any(m["name"] in ("feed-token", "api-token") for m in rs_inits["fetch"]["volumeMounts"])
clone_script = rs_inits["clone-corpus"]["args"][0]
assert 'GIT_CONFIG_COUNT=2' in clone_script
assert 'GIT_CONFIG_KEY_0="http.${NOTEBOOK_REPO}.extraHeader"' in clone_script
assert 'GIT_CONFIG_KEY_1=http.followRedirects' in clone_script
assert 'GIT_CONFIG_VALUE_1=false' in clone_script
assert 'AUTHORIZATION: basic $(printf' in clone_script
assert "--depth 1 --filter=blob:none --sparse" in clone_script
assert "x-access-token:" in clone_script and "https://x-access-token" not in clone_script
# docsRepo is cloned and checked out before GIT_CONFIG_COUNT is exported (never sends feed token to central-hub).
assert clone_script.index("sparse-checkout set docs") < clone_script.index("GIT_CONFIG_COUNT=2")
assert "01-notes/01a-atomic 01-notes/01h-handbook 02-projects 03-areas" in clone_script
assert {e["name"]: e["value"] for e in rs_inits["clone-corpus"]["env"]} == {
    "DOCS_REPO": "https://github.com/jonhill90/central-hub.git",
    "NOTEBOOK_REPO": "https://github.com/jonhill90/agent-notebook.git"}
assert any(m["name"] == "feed-token" and m.get("readOnly") is True for m in rs_inits["clone-corpus"]["volumeMounts"])
assert not any(m["name"] == "api-token" for m in rs_inits["clone-corpus"]["volumeMounts"])
(rs_sync,) = rs_pod["containers"]
assert rs_sync["name"] == "sync" and rs_sync["image"] == py
assert rs_sync["command"] == [
    "python", "-m", "loop_engine", "rag-sync",
    "--url", "http://loop-engine.loop-engine.svc:8090",
    "--token-file", "/run/secrets/loop-engine/api-token",
    "--root", "central-hub:docs=/corpus/central-hub/docs",
    "--root", "agent-notebook:01-notes/01a-atomic=/corpus/agent-notebook/01-notes/01a-atomic",
    "--root", "agent-notebook:01-notes/01h-handbook=/corpus/agent-notebook/01-notes/01h-handbook",
    "--root", "agent-notebook:02-projects=/corpus/agent-notebook/02-projects",
    "--root", "agent-notebook:03-areas=/corpus/agent-notebook/03-areas",
    "--json"], rs_sync["command"]
assert {e["name"]: e["value"] for e in rs_sync["env"]} == {
    "PYTHONPATH": "/app/src", "PYTHONDONTWRITEBYTECODE": "1", "PYTHONUNBUFFERED": "1", "HOME": "/tmp"}
assert rs_sync["resources"] == {"requests": {"cpu": "20m", "memory": "64Mi"}, "limits": {"memory": "256Mi"}}
assert any(m == {"name": "api-token", "mountPath": "/run/secrets/loop-engine", "readOnly": True}
           for m in rs_sync["volumeMounts"])
assert not any(m["name"] == "feed-token" for m in rs_sync["volumeMounts"])
for c in rs_pod["initContainers"] + rs_pod["containers"]:
    assert c["securityContext"] == {
        "allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True,
        "capabilities": {"drop": ["ALL"]}}, c["name"]
assert one(rsd, "NetworkPolicy", "loop-engine-rag-sync")["spec"] == {
    "podSelector": {"matchLabels": {"app.kubernetes.io/name": "loop-engine-rag-sync"}},
    "policyTypes": ["Egress"],
    "egress": [{"to": [{"podSelector": {"matchLabels": {"app.kubernetes.io/name": "loop-engine"}}}],
                "ports": [{"protocol": "TCP", "port": 8090}]}]}
assert one(rsd, "NetworkPolicy", "loop-engine-rag-sync-ingress")["spec"] == {
    "podSelector": {"matchLabels": {"app.kubernetes.io/name": "loop-engine"}},
    "policyTypes": ["Ingress"],
    "ingress": [{"from": [{"podSelector": {"matchLabels": {"app.kubernetes.io/name": "loop-engine-rag-sync"}}}],
                 "ports": [{"protocol": "TCP", "port": 8090}]}]}
for k, n in (("ExternalSecret", "loop-engine-feed-token"), ("CronJob", "loop-engine-rag-sync"),
             ("NetworkPolicy", "loop-engine-rag-sync"), ("NetworkPolicy", "loop-engine-rag-sync-ingress")):
    assert one(ld, k, n) == one(rsd, k, n), (k, n)
# Root turns ragSync off when hubFeed is false (dev), matching hub-mcp and central-hub-app.
assert root_values["apps"]["loop-engine"]["switchOffParameters"] == {"ragSync.enabled": "hubFeed"}
assert params(tmp / "root-hub-feed-off.yaml", "loop-engine") == [
    {"name": "ragSync.enabled", "value": "false"}, zone_p], params(tmp / "root-hub-feed-off.yaml", "loop-engine")


# hub-mcp, the loop-engine API's client. Both charts (and central-hub-app's, below) run one commit of the app repository.
def hm_parts(path):
    ds = docs(path)
    pod = one(ds, "Deployment")["spec"]["template"]["spec"]
    (srv,) = [c for c in pod["containers"] if c["name"] == "hub-mcp"]
    env = {e["name"]: e.get("value") for e in srv["env"]}
    egress = one(ds, "NetworkPolicy", "hub-mcp-egress")["spec"]["egress"]
    return ds, pod, srv, env, egress


pin = "85c631d28c3fd3c8cf690226144ddc5d0deea0e4"
le_values = yaml.safe_load((c1 / "apps/loop-engine/values.yaml").read_text())
hm_values = yaml.safe_load((c1 / "apps/hub-mcp/values.yaml").read_text())
assert le_values["source"]["commit"] == hm_values["source"]["commit"] == pin
assert hm_values["loopControl"]["enabled"] is True and hm_values["loopControl"]["confirmed"] is True
# The chart only checks that url, namespace, appName and port agree with each other; this ties them to the real loop-engine:
# its chart's name and port, and the namespace the root's loop-engine Application deploys to. Pointing hub-mcp's token and
# egress anywhere else fails here.
lc = hm_values["loopControl"]
assert lc["appName"] == le_values["name"] == "loop-engine", lc
assert lc["port"] == le_values["port"] == 8090, lc
assert lc["namespace"] == app["destination"]["namespace"] == "loop-engine", lc
assert lc["url"] == "http://loop-engine.loop-engine.svc:8090", lc
assert (lc["secretStore"], lc["key"], lc["property"]) == (
    le_values["token"]["store"], le_values["token"]["key"], le_values["token"]["property"]), lc

# loopControl on (the default): the on render byte for byte. Off (the rollback path): nothing of loop control in it.
assert (tmp / "hm-default.yaml").read_text() == (out / "app-c1-hub-mcp-loop-on.yaml").read_text()
ds, pod, srv, env, egress = hm_parts(tmp / "hm-off.yaml")
fetch = {e["name"]: e["value"] for e in [c for c in pod["initContainers"] if c["name"] == "fetch"][0]["env"]}
assert fetch["COMMIT"] == pin, fetch
text = (tmp / "hm-off.yaml").read_text()
for word in ("HUB_MCP_LOOP_API", "HUB_MCP_ADMIN_GROUPS", "HUB_MCP_CONNECTORS_ENABLED", "loop-engine-token", "/run/secrets/loop-engine", "c1/loop-engine"):
    assert word not in text, word
assert not any(p["port"] == 8090 for r in egress for p in r.get("ports", [])), egress
assert not any(t.get("namespaceSelector", {}).get("matchLabels", {}).get("kubernetes.io/metadata.name") == "loop-engine"
               for r in egress for t in r.get("to", []))

want_rule = {"to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "loop-engine"}},
                     "podSelector": {"matchLabels": {"app.kubernetes.io/name": "loop-engine"}}}],
             "ports": [{"protocol": "TCP", "port": 8090}]}
for name, confirmed in (("app-c1-hub-mcp-loop-enabled.yaml", False), ("app-c1-hub-mcp-loop-on.yaml", True)):
    ds, pod, srv, env, egress = hm_parts(out / name)
    assert env["HUB_MCP_LOOP_API_URL"] == "http://loop-engine.loop-engine.svc:8090", env
    assert env["HUB_MCP_LOOP_API_TOKEN_FILE"] == "/run/secrets/loop-engine/api-token", env
    assert env["HUB_MCP_ADMIN_GROUPS"] == "lab-admins", env
    assert env["HUB_MCP_CONNECTORS_ENABLED"] == "1", env
    mounts = [m for m in srv["volumeMounts"] if m["name"] == "loop-engine-token"]
    assert mounts == [{"name": "loop-engine-token", "mountPath": "/run/secrets/loop-engine", "readOnly": True}], mounts
    # Only the server container gets the token: never the init containers or the notebook sidecar.
    others = [c for c in pod["initContainers"] + pod["containers"] if c is not srv]
    assert not any(m["name"] == "loop-engine-token" for c in others for m in c.get("volumeMounts", []))
    vol = [v for v in pod["volumes"] if v["name"] == "loop-engine-token"]
    assert vol == [{"name": "loop-engine-token", "secret": {
        "secretName": "hub-mcp-loop-engine-token", "optional": True, "defaultMode": 0o400,
        "items": [{"key": "api-token", "path": "api-token"}]}}], vol
    assert [r for r in egress if r == want_rule] == [want_rule], egress
    assert sum(1 for r in egress for p in r.get("ports", []) if p["port"] == 8090) == 1, egress
    es = [x for x in ds if x["kind"] == "ExternalSecret" and x["metadata"]["name"] == "hub-mcp-loop-engine-token"]
    assert len(es) == (1 if confirmed else 0), (name, len(es))
    if confirmed:
        spec = es[0]["spec"]
        assert spec["secretStoreRef"] == {"kind": "ClusterSecretStore", "name": "openbao"}
        assert spec["target"]["name"] == "hub-mcp-loop-engine-token"
        assert spec["data"] == [{"secretKey": "api-token",
                                 "remoteRef": {"key": "c1/loop-engine", "property": "api-token"}}], spec["data"]


# central-hub-app, the web app's runs pages (app specs 0025 and 0026): the same client, with its own variable names. It pins
# the same commit as loop-engine and hub-mcp (spec 0026 changes all three); its loopControl is tied to the real loop-engine as
# hub-mcp's is.
def ca_parts(path):
    ds = docs(path)
    pod = one(ds, "Deployment", "central-hub-app")["spec"]["template"]["spec"]
    (srv,) = [c for c in pod["containers"] if c["name"] == "app"]
    env = {e["name"]: e.get("value") for e in srv["env"]}
    egress = one(ds, "NetworkPolicy", "central-hub-app-egress")["spec"]["egress"]
    return ds, pod, srv, env, egress


ca_pin = pin
ca_values = yaml.safe_load((c1 / "apps/central-hub-app/values.yaml").read_text())
assert ca_values["source"]["commit"] == le_values["source"]["commit"] == hm_values["source"]["commit"] == ca_pin
assert ca_values["loopControl"]["enabled"] is True and ca_values["loopControl"]["confirmed"] is True
lc = ca_values["loopControl"]
assert lc["appName"] == le_values["name"] == "loop-engine", lc
assert lc["port"] == le_values["port"] == 8090, lc
assert lc["namespace"] == app["destination"]["namespace"] == "loop-engine", lc
assert lc["url"] == "http://loop-engine.loop-engine.svc:8090", lc
assert (lc["secretStore"], lc["key"], lc["property"]) == (
    le_values["token"]["store"], le_values["token"]["key"], le_values["token"]["property"]), lc
assert lc == hm_values["loopControl"], (lc, hm_values["loopControl"])

assert (tmp / "ca-default.yaml").read_text() == (out / "app-c1-central-hub-app-loop-on.yaml").read_text()
ds, pod, srv, env, egress = ca_parts(tmp / "ca-off.yaml")
build = {e["name"]: e["value"] for e in [c for c in pod["initContainers"] if c["name"] == "build"][0]["env"]}
assert build["COMMIT"] == ca_pin, build
text = (tmp / "ca-off.yaml").read_text()
for word in ("LOOP_ENGINE_", "loop-engine-token", "/run/secrets/loop-engine", "c1/loop-engine"):
    assert word not in text, word
assert not any(p["port"] == 8090 for r in egress for p in r.get("ports", [])), egress
assert not any(t.get("namespaceSelector", {}).get("matchLabels", {}).get("kubernetes.io/metadata.name") == "loop-engine"
               for r in egress for t in r.get("to", []))

for name, confirmed in (("app-c1-central-hub-app-loop-enabled.yaml", False), ("app-c1-central-hub-app-loop-on.yaml", True)):
    ds, pod, srv, env, egress = ca_parts(out / name)
    assert env["LOOP_ENGINE_API_URL"] == "http://loop-engine.loop-engine.svc:8090", env
    assert env["LOOP_ENGINE_API_TOKEN_FILE"] == "/run/secrets/loop-engine/api-token", env
    assert env["LOOP_ENGINE_ADMIN_GROUPS"] == "lab-admins", env
    mounts = [m for m in srv["volumeMounts"] if m["name"] == "loop-engine-token"]
    assert mounts == [{"name": "loop-engine-token", "mountPath": "/run/secrets/loop-engine", "readOnly": True}], mounts
    # Only the app container gets the token: never the build or notebook init containers or the notebook sidecar.
    others = [c for c in pod["initContainers"] + pod["containers"] if c is not srv]
    assert not any(m["name"] == "loop-engine-token" for c in others for m in c.get("volumeMounts", []))
    assert not any(e["name"].startswith("LOOP_ENGINE_") for c in others for e in c.get("env", []))
    # 0444, not hub-mcp's 0400: this pod has no fsGroup, so a 0400 file would be root's alone and the app's uid could not read it.
    assert "fsGroup" not in pod["securityContext"], pod["securityContext"]
    vol = [v for v in pod["volumes"] if v["name"] == "loop-engine-token"]
    assert vol == [{"name": "loop-engine-token", "secret": {
        "secretName": "central-hub-app-loop-engine-token", "optional": True, "defaultMode": 0o444,
        "items": [{"key": "api-token", "path": "api-token"}]}}], vol
    assert [r for r in egress if r == want_rule] == [want_rule], egress
    assert sum(1 for r in egress for p in r.get("ports", []) if p["port"] == 8090) == 1, egress
    es = [x for x in ds if x["kind"] == "ExternalSecret" and x["metadata"]["name"] == "central-hub-app-loop-engine-token"]
    assert len(es) == (1 if confirmed else 0), (name, len(es))
    if confirmed:
        spec = es[0]["spec"]
        assert spec["secretStoreRef"] == {"kind": "ClusterSecretStore", "name": "openbao"}
        assert spec["target"]["name"] == "central-hub-app-loop-engine-token"
        assert spec["data"] == [{"secretKey": "api-token",
                                 "remoteRef": {"key": "c1/loop-engine", "property": "api-token"}}], spec["data"]
    # Everything else is the off render: loop control adds, never changes.
    base = {(x["kind"], x["metadata"]["name"]) for x in docs(tmp / "ca-off.yaml")}
    assert base <= {(x["kind"], x["metadata"]["name"]) for x in ds}


# One list everywhere: every 0.0.0.0/0 ipBlock in the four charts (loop-engine, hub-mcp, central-hub-app and facts-db's
# load Job, whose policy the refresh CronJob shares) excepts exactly the special-purpose blocks above, each once.
def all_blocks(node):
    if isinstance(node, dict):
        if "ipBlock" in node:
            yield node["ipBlock"]
        for x in node.values():
            yield from all_blocks(x)
    elif isinstance(node, list):
        for x in node:
            yield from all_blocks(x)


for path in (out / "app-c1-loop-engine-on.yaml", tmp / "hm-off.yaml", out / "app-c1-hub-mcp-loop-on.yaml",
             tmp / "ca-off.yaml", out / "app-c1-central-hub-app-loop-on.yaml", tmp / "db-live.yaml", tmp / "db-load.yaml"):
    blocks = [b for b in all_blocks(docs(path)) if b.get("cidr") == "0.0.0.0/0"]
    assert blocks, path.name
    for b in blocks:
        assert sorted(b["except"]) == sorted(special), (path.name, b["except"])
print("test_loop_engine_chart: renders ok")
EOF

# Refused: quoted booleans, a missing or short commit, bad ports and run limits, no clients, a non-https source. Each chart
# render below gets the zone as the root passes it, so c1's live workerRoute is not the reason a case is refused.
if helm template root "$c1/root" "${root[@]}" --set-string loopEngineEnabled=true > /dev/null 2>&1; then
  echo "loop-engine: the root should refuse a quoted loopEngineEnabled" >&2; exit 1
fi
for bad in "--set-string confirmed=true" "--set-string confirmed=false" \
  "--set confirmed=true --set source.commit=" "--set confirmed=true --set source.commit=2dddc2b4" \
  "--set confirmed=true --set source.commit=2DDDC2B4F9A325DB56FE84596ECA966E63D40965" \
  "--set confirmed=true --set source.repoURL=http://example.invalid/app.git" \
  "--set confirmed=true --set source.path=../x" \
  "--set confirmed=true --set port=0" "--set confirmed=true --set port=65536" "--set confirmed=true --set-string port=8090" \
  "--set confirmed=true --set port=80.5" "--set confirmed=true --set factsDb.port=0" \
  "--set confirmed=true --set maxConcurrentRuns=0" "--set confirmed=true --set maxConcurrentRuns=65" \
  "--set confirmed=true --set clients=null" "--set confirmed=true --set factsDb.host=a;b" \
  "--set confirmed=true --set token.key=" \
  "--set-string providerSecrets.enabled=true" "--set providerSecrets.enabled=true"; do
  # shellcheck disable=SC2086 # $bad is a list of words on purpose
  if helm template loop-engine "$chart" --namespace loop-engine --set zone=example.com $bad > /dev/null 2>&1; then
    echo "loop-engine: should not render with $bad" >&2; exit 1
  fi
done
# Provider keys on refuses: no entries; an entry with no secretKey, one with a / or a leading dot, no property, a key that
# is not a plain name, or a secretKey twice; and a mountPath that is not absolute.
for entries in '[]' '[{"key":"c1/providers","property":"anthropic"}]' \
  '[{"secretKey":"c1/providers/anthropic","key":"c1/providers","property":"anthropic"}]' \
  '[{"secretKey":"..data","key":"c1/providers","property":"anthropic"}]' '[{"secretKey":"a","key":"c1/providers"}]' \
  '[{"secretKey":"a","key":"a;b","property":"p"}]' \
  '[{"secretKey":"a","key":"k","property":"p"},{"secretKey":"a","key":"k","property":"q"}]'; do
  if helm template loop-engine "$chart" --namespace loop-engine --set zone=example.com --set providerSecrets.enabled=true \
    --set-json "providerSecrets.entries=$entries" > /dev/null 2>&1; then
    echo "loop-engine: should not render with providerSecrets.entries=$entries" >&2; exit 1
  fi
done
if helm template loop-engine "$chart" --namespace loop-engine --set zone=example.com "${providers[@]}" \
  --set providerSecrets.mountPath=../x > /dev/null 2>&1; then
  echo "loop-engine: should not render with providerSecrets.mountPath=../x" >&2; exit 1
fi
# Live runs and the role refused, each for its own reason: case|the refusal's words.
for c in "--set-string liveWorkbench.enabled=true|liveWorkbench.enabled must be a real boolean" \
  "--set-string liveWorkbench.enabled=false|liveWorkbench.enabled must be a real boolean" \
  "${base[*]} --set liveWorkbench.enabled=true|liveWorkbench.enabled true needs providerSecrets.enabled true, secretVault.backend k8s-secret or openbao, or workerToken.enabled true" \
  "--set liveWorkbench.enabled=true --set providerSecrets.enabled=false --set secretVault.backend=disabled --set workerToken.enabled=false|liveWorkbench.enabled true needs providerSecrets.enabled true, secretVault.backend k8s-secret or openbao, or workerToken.enabled true" \
  "--set liveWorkbench.enabled=true --set secretVault.backend=disabled --set-string workerToken.enabled=true|workerToken.enabled must be a real boolean" \
  "--set factsDb.user=loop_app|factsDb.property loader-password is facts_loader's password" \
  "--set factsDb.property=loop-app-password|factsDb.user facts_loader needs factsDb.property loader-password" \
  "--set factsDb.user=loop_app --set factsDb.property=reader-password|factsDb.user loop_app needs factsDb.property loop-app-password" \
  "--set factsDb.user=facts_reader --set factsDb.property=loop-app-password|factsDb.property loop-app-password is loop_app's password" \
  "--set secretVault.backend=file|secretVault.backend must be disabled, k8s-secret or openbao" \
  "--set secretVault.backend=openbao --set secretVault.openbao.address=|needs secretVault.openbao.address" \
  "--set secretVault.backend=K8s-Secret|secretVault.backend must be disabled, k8s-secret or openbao" \
  "--set secretVault.backend=|secretVault.backend must be disabled, k8s-secret or openbao" \
  "--set secretVault.backend=true|secretVault.backend must be disabled, k8s-secret or openbao" \
  "--set secretVault.backend=null|secretVault.backend must be disabled, k8s-secret or openbao" \
  "--set secretVault.backend=k8s-secret --set secretVault.secretName=|needs secretVault.secretName, a Kubernetes name" \
  "--set secretVault.backend=k8s-secret --set secretVault.secretName=Vault_Keys|needs secretVault.secretName, a Kubernetes name" \
  "--set secretVault.backend=k8s-secret --set secretVault.secretName=-x|needs secretVault.secretName, a Kubernetes name" \
  "--set secretVault.backend=k8s-secret --set secretVault.secretName=loop-engine-api-token|is the chart's own Secret" \
  "--set secretVault.backend=k8s-secret --set secretVault.secretName=loop-engine-facts-db|is the chart's own Secret" \
  "--set secretVault.backend=k8s-secret --set secretVault.secretName=loop-engine-facts-db-ca|is the chart's own Secret" \
  "--set secretVault.backend=k8s-secret --set secretVault.secretName=loop-engine-providers|is the chart's own Secret" \
  "--set-string workerToken.enabled=true|workerToken.enabled must be a real boolean" \
  "--set workerToken.enabled=true --set workerToken.secretName=|needs workerToken.secretName, a Kubernetes name" \
  "--set workerToken.enabled=true --set workerToken.secretName=Worker_Token|needs workerToken.secretName, a Kubernetes name" \
  "--set workerToken.enabled=true --set workerToken.secretName=loop-engine-api-token|is another Secret of the chart" \
  "--set workerToken.enabled=true --set workerToken.secretName=loop-engine-facts-db|is another Secret of the chart" \
  "--set workerToken.enabled=true --set workerToken.secretName=workbench-secrets|is another Secret of the chart" \
  "--set workerToken.enabled=true --set workerToken.secretKey=|needs workerToken.secretKey, a Secret key" \
  "--set workerToken.enabled=true --set workerToken.secretKey=a/b|needs workerToken.secretKey, a Secret key" \
  "--set workerToken.enabled=true --set workerToken.store=|needs workerToken.store, a plain name" \
  "--set workerToken.enabled=true --set workerToken.key=|needs workerToken.key, a plain name" \
  "--set workerToken.enabled=true --set workerToken.key=a;b|needs workerToken.key, a plain name" \
  "--set workerToken.enabled=true --set workerToken.property=|needs workerToken.property, a plain name" \
  "--set workerToken.enabled=true --set workerToken.property=api-token|workerToken.property api-token of c1/loop-engine is another secret of the chart" \
  "--set workerToken.enabled=true --set workerToken.key=c1/facts-db --set workerToken.property=loader-password|is another secret of the chart" \
  "--set-string vpsEgress.enabled=true|vpsEgress.enabled must be a real boolean" \
  "--set-string vpsEgress.enabled=false|vpsEgress.enabled must be a real boolean" \
  "--set vpsEgress.enabled=null|vpsEgress.enabled must be a real boolean" \
  "--set vpsEgress.enabled=true|needs vpsEgress.host, the VPS's tailnet DNS name" \
  "--set vpsEgress.enabled=true --set vpsEgress.host=100.64.0.7|needs vpsEgress.host, the VPS's tailnet DNS name" \
  "--set vpsEgress.enabled=true --set vpsEgress.host=vps|needs vpsEgress.host, the VPS's tailnet DNS name" \
  "--set vpsEgress.enabled=true --set vpsEgress.host=VPS.Example.ts.net|needs vpsEgress.host, the VPS's tailnet DNS name" \
  "--set vpsEgress.enabled=true --set vpsEgress.host=vps.example.ts.net:3100|needs vpsEgress.host, the VPS's tailnet DNS name" \
  "--set vpsEgress.enabled=true --set vpsEgress.host=vps.example.ts.net --set vpsEgress.proxyURL=http://vps-egress.vps-egress.svc:1056|needs vpsEgress.proxyURL" \
  "--set vpsEgress.enabled=true --set vpsEgress.host=vps.example.ts.net --set vpsEgress.proxyURL=https://vps-egress.vps-egress.svc.cluster.local:1056|needs vpsEgress.proxyURL" \
  "--set vpsEgress.enabled=true --set vpsEgress.host=vps.example.ts.net --set vpsEgress.proxyURL=http://127.0.0.1:1056|needs vpsEgress.proxyURL" \
  "--set vpsEgress.enabled=true --set vpsEgress.host=vps.example.ts.net --set vpsEgress.proxyURL=http://other.vps-egress.svc.cluster.local:1056|vpsEgress.proxyURL must name the proxy the NetworkPolicy lets the pod reach" \
  "--set vpsEgress.enabled=true --set vpsEgress.host=vps.example.ts.net --set vpsEgress.port=1057|vpsEgress.proxyURL must name the proxy the NetworkPolicy lets the pod reach" \
  "--set vpsEgress.enabled=true --set vpsEgress.host=vps.example.ts.net --set vpsEgress.port=0|needs vpsEgress.port, a whole number from 1 to 65535" \
  "--set vpsEgress.enabled=true --set vpsEgress.host=vps.example.ts.net --set vpsEgress.namespace=|needs vpsEgress.namespace, a Kubernetes name" \
  "--set-string liveBoxes.enabled=true|liveBoxes.enabled must be a real boolean" \
  "--set liveBoxes.enabled=true --set liveBoxes.namespace=|needs liveBoxes.namespace, a Kubernetes namespace name" \
  "--set liveBoxes.enabled=true --set liveBoxes.namespace=Hub_Agents|needs liveBoxes.namespace, a Kubernetes namespace name" \
  "--set liveBoxes.enabled=true --set liveBoxes.namespace=loop-engine|must be a namespace of the boxes alone" \
  "--set liveBoxes.enabled=true --set liveBoxes.namespace=default|must be a namespace of the boxes alone" \
  "--set liveBoxes.enabled=true --set liveBoxes.namespace=kube-system|must be a namespace of the boxes alone" \
  "--set liveBoxes.enabled=true --set liveBoxes.image=|needs liveBoxes.image, pinned by digest" \
  "--set liveBoxes.enabled=true --set liveBoxes.image=null|needs liveBoxes.image, pinned by digest" \
  "--set liveBoxes.enabled=true --set liveBoxes.image=docker.io/library/python:3.12.12-slim-bookworm|needs liveBoxes.image, pinned by digest" \
  "--set liveBoxes.enabled=true --set liveBoxes.image=registry.invalid/central-hub/agent-box:unpinned|needs liveBoxes.image, pinned by digest" \
  "--set liveBoxes.enabled=true --set liveBoxes.image=python@sha256:abc|needs liveBoxes.image, pinned by digest" \
  "--set liveBoxes.enabled=true --set liveBoxes.image=Docker.io/python@sha256:593bd06efe90efa80dc4eee3948be7c0fde4134606dd40d8dd8dbcade98e669c|needs liveBoxes.image, pinned by digest" \
  "--set-string liveBoxes.boxTokens=true|liveBoxes.boxTokens must be a real boolean" \
  "--set-string liveBoxes.boxTokens=false|liveBoxes.boxTokens must be a real boolean" \
  "--set liveBoxes.boxTokens=null|liveBoxes.boxTokens must be a real boolean" \
  "--set liveBoxes.enabled=false|liveBoxes.boxTokens true needs liveBoxes.enabled true" \
  "${base[*]} --set liveBoxes.boxTokens=true|liveBoxes.boxTokens true needs liveBoxes.enabled true" \
  "--set liveBoxes.tty=local|liveBoxes.tty must be off or k8s" \
  "--set liveBoxes.tty=K8s|liveBoxes.tty must be off or k8s" \
  "--set liveBoxes.tty=|liveBoxes.tty must be off or k8s" \
  "--set liveBoxes.tty=true|liveBoxes.tty must be off or k8s" \
  "--set liveBoxes.tty=null|liveBoxes.tty must be off or k8s" \
  "${base[*]} --set liveBoxes.tty=k8s|liveBoxes.tty k8s needs liveBoxes.enabled true" \
  "--set-string paperclip.enabled=true|paperclip.enabled must be a real boolean" \
  "--set-string paperclip.enabled=false|paperclip.enabled must be a real boolean" \
  "--set paperclip.enabled=null|paperclip.enabled must be a real boolean" \
  "--set paperclip.companyId=null|paperclip.companyId must be a string" \
  "--set paperclip.companyId=true|paperclip.companyId must be a string" \
  "--set paperclip.companyId=123|paperclip.companyId must be a string" \
  "--set paperclip.companyId=a/b|paperclip.companyId must be a Paperclip company id" \
  "--set paperclip.companyId=a.b|paperclip.companyId must be a Paperclip company id" \
  "--set paperclip.companyId=-bad|paperclip.companyId must be a Paperclip company id" \
  "--set paperclip.companyId=_bad|paperclip.companyId must be a Paperclip company id" \
  "--set paperclip.companyId=a;b|paperclip.companyId must be a Paperclip company id" \
  "--set paperclip.companyId=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa|paperclip.companyId must be a Paperclip company id" \
  "--set paperclip.enabled=false --set paperclip.companyId=../bad|paperclip.companyId must be a Paperclip company id" \
  "--set-string scheduler.enabled=true|scheduler.enabled must be a real boolean" \
  "--set scheduler.enabled=true --set scheduler.tickSeconds=0|needs scheduler.tickSeconds, a whole number from 1 to 3600" \
  "--set scheduler.enabled=true --set scheduler.tickSeconds=3601|needs scheduler.tickSeconds, a whole number from 1 to 3600" \
  "--set scheduler.enabled=true --set scheduler.tickSeconds=1.5|needs scheduler.tickSeconds, a whole number from 1 to 3600" \
  "--set scheduler.enabled=true --set scheduler.tickSeconds=-30|needs scheduler.tickSeconds, a whole number from 1 to 3600" \
  "--set scheduler.enabled=true --set scheduler.tickSeconds=null|needs scheduler.tickSeconds, a whole number from 1 to 3600" \
  "--set scheduler.enabled=true --set-string scheduler.tickSeconds=30|needs scheduler.tickSeconds, a whole number from 1 to 3600" \
  "--set-string starterSeed.enabled=true|starterSeed.enabled must be a real boolean" \
  "--set-string starterSeed.enabled=false|starterSeed.enabled must be a real boolean" \
  "--set starterSeed.enabled=null|starterSeed.enabled must be a real boolean" \
  "--set-string workerRoute.enabled=true|workerRoute.enabled must be a real boolean" \
  "--set-string workerRoute.enabled=false|workerRoute.enabled must be a real boolean" \
  "--set workerRoute.enabled=true --set workerToken.enabled=false|workerRoute.enabled true needs workerToken.enabled true" \
  "${base[*]} --set workerRoute.enabled=true --set zone=example.com|workerRoute.enabled true needs workerToken.enabled true" \
  "--set workerRoute.enabled=true --set-string workerToken.enabled=true --set zone=example.com|workerToken.enabled must be a real boolean" \
  "--set workerRoute.enabled=true --set workerToken.enabled=true --set zone=|workerRoute.enabled true needs zone" \
  "--set workerRoute.enabled=true --set workerToken.enabled=true --set zone=a;b|workerRoute.enabled true needs zone" \
  "--set workerRoute.enabled=true --set workerToken.enabled=true --set zone=example.com --set workerRoute.host=|needs workerRoute.host, one DNS label" \
  "--set workerRoute.enabled=true --set workerToken.enabled=true --set zone=example.com --set workerRoute.host=Loop_Worker|needs workerRoute.host, one DNS label" \
  "--set workerRoute.enabled=true --set workerToken.enabled=true --set zone=example.com --set workerRoute.host=a.b|needs workerRoute.host, one DNS label" \
  "--set workerRoute.enabled=true --set workerToken.enabled=true --set zone=example.com --set workerRoute.gateway.name=|needs workerRoute.gateway.name" \
  "--set workerRoute.enabled=true --set workerToken.enabled=true --set zone=example.com --set workerRoute.gateway.namespace=a/b|needs workerRoute.gateway.namespace" \
  "--set workerRoute.enabled=true --set workerToken.enabled=true --set zone=example.com --set workerRoute.gateway.hostSuffix=|needs workerRoute.gateway.hostSuffix" \
  "--set secretVault.backend=k8s-secret --set secretVault.secretName=loop-engine-feed-token|is the chart's own Secret" \
  "--set secretVault.backend=k8s-secret --set secretVault.secretName=loop-engine-local-llm|is the chart's own Secret" \
  "--set workerToken.enabled=true --set workerToken.secretName=loop-engine-feed-token|is another Secret of the chart" \
  "--set workerToken.enabled=true --set workerToken.secretName=loop-engine-local-llm|is another Secret of the chart" \
  "--set-string localLlm.enabled=true|localLlm.enabled must be a real boolean" \
  "--set-string localLlm.enabled=false|localLlm.enabled must be a real boolean" \
  "--set localLlm.enabled=null|localLlm.enabled must be a real boolean" \
  "--set workerRoute.enabled=false --set localLlm.enabled=true --set zone= --set localLlm.cidr=198.51.100.30/32|localLlm.enabled true needs zone" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.host=|needs localLlm.host, one DNS label" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.host=a.b|needs localLlm.host, one DNS label" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.host=LLM_Host|needs localLlm.host, one DNS label" \
  "--set localLlm.enabled=true|needs localLlm.cidr, an IPv4 /32" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30|needs localLlm.cidr, an IPv4 /32" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.0/24|needs localLlm.cidr, an IPv4 /32" \
  "--set localLlm.enabled=true --set localLlm.cidr=256.51.100.30/32|needs localLlm.cidr, an IPv4 /32" \
  "--set localLlm.enabled=true --set localLlm.cidr=0.0.0.0/32|needs localLlm.cidr, an IPv4 /32" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.embeddingsPort=0|needs localLlm.embeddingsPort, a whole number from 1 to 65535" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.embeddingsPort=65536|needs localLlm.embeddingsPort, a whole number from 1 to 65535" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set-string localLlm.embeddingsPort=8080|needs localLlm.embeddingsPort, a whole number from 1 to 65535" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.system1Port=0|needs localLlm.system1Port, a whole number from 1 to 65535" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.system1Port=8082.5|needs localLlm.system1Port, a whole number from 1 to 65535" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.system1PolicyMode=strict|needs localLlm.system1PolicyMode" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.system1PolicyMode=|needs localLlm.system1PolicyMode" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.mountPath=relative/path|needs localLlm.mountPath, an absolute path with no .." \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.mountPath=/var/run/../x|needs localLlm.mountPath, an absolute path with no .." \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.mountPath=/tmp|conflicts with another mount" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.mountPath=/app/lib|conflicts with another mount" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.mountPath=/var/run/loop-engine/facts-db/child|conflicts with another mount" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.mountPath=/var/run/loop-engine|conflicts with another mount" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.mountPath=/var/run/loop-engine/providers|conflicts with another mount" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.secretName=|needs localLlm.secretName, a Kubernetes name" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.secretName=Bad_Name|needs localLlm.secretName, a Kubernetes name" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.secretName=loop-engine-api-token|is another Secret of the chart" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.secretName=loop-engine-worker-token|is another Secret of the chart" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.secretName=workbench-secrets|is another Secret of the chart" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.secretKey=a/b|needs localLlm.secretKey" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.secretKey=..data|needs localLlm.secretKey" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.store=|needs localLlm.store, a plain name" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.key=a;b|needs localLlm.key, a plain name" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.property=|needs localLlm.property, a plain name" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.property=api-token|is another secret of the chart" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.property=worker-token|is another secret of the chart" \
  "--set localLlm.enabled=true --set localLlm.cidr=198.51.100.30/32 --set localLlm.key=c1/facts-db --set localLlm.property=loader-password|is another secret of the chart" \
  "--set-string ragSync.enabled=true|ragSync.enabled must be a real boolean" \
  "--set-string ragSync.enabled=false|ragSync.enabled must be a real boolean" \
  "--set ragSync.enabled=null|ragSync.enabled must be a real boolean" \
  "--set ragSync.enabled=true --set ragSync.schedule=|needs ragSync.schedule, a five-field numeric cron schedule" \
  "--set ragSync.enabled=true --set ragSync.schedule=@hourly|needs ragSync.schedule, a five-field numeric cron schedule" \
  "--set ragSync.enabled=true --set ragSync.docsRepo=http://github.com/jonhill90/central-hub.git|needs ragSync.docsRepo, an https clone URL" \
  "--set ragSync.enabled=true --set ragSync.docsRepo=|needs ragSync.docsRepo, an https clone URL" \
  "--set ragSync.enabled=true --set ragSync.notebookRepo=http://github.com/jonhill90/agent-notebook.git|needs ragSync.notebookRepo, an https clone URL" \
  "--set ragSync.enabled=true --set ragSync.notebookRepo=https://|needs ragSync.notebookRepo, an https clone URL" \
  "--set ragSync.enabled=true --set ragSync.feedStore=|needs ragSync.feedStore, a plain name" \
  "--set ragSync.enabled=true --set ragSync.feedKey=a;b|needs ragSync.feedKey, a plain name" \
  "--set ragSync.enabled=true --set ragSync.corpusSize=0Mi|needs ragSync.corpusSize, a positive Kubernetes size quantity" \
  "--set ragSync.enabled=true --set ragSync.activeDeadlineSeconds=0|needs ragSync.activeDeadlineSeconds, a whole number from 1 to 86400" \
  "--set ragSync.enabled=true --set ragSync.activeDeadlineSeconds=86401|needs ragSync.activeDeadlineSeconds, a whole number from 1 to 86400" \
  "--set ragSync.enabled=true --set-string ragSync.activeDeadlineSeconds=900|needs ragSync.activeDeadlineSeconds, a whole number from 1 to 86400"; do
  b=${c%%|*} want=${c#*|}
  # shellcheck disable=SC2086 # $b is a list of words on purpose
  if err=$(helm template loop-engine "$chart" --namespace loop-engine --set zone=example.com $b 2>&1 > /dev/null); then
    echo "loop-engine: should not render with $b" >&2; exit 1
  fi
  if [[ $err != *"$want"* ]]; then
    echo "loop-engine: $b refused for another reason: $err" >&2; exit 1
  fi
done
# Invalid five-field cron schedules (spaces/globs quoted properly).
for c in "60 * * * *|needs ragSync.schedule, a five-field numeric cron schedule" \
  "0 24 * * *|needs ragSync.schedule, a five-field numeric cron schedule" \
  "0 0 0 * *|needs ragSync.schedule, a five-field numeric cron schedule" \
  "0 0 * 13 *|needs ragSync.schedule, a five-field numeric cron schedule" \
  "0 0 * * 8|needs ragSync.schedule, a five-field numeric cron schedule" \
  "* * * *|needs ragSync.schedule, a five-field numeric cron schedule" \
  "0 0 * * * *|needs ragSync.schedule, a five-field numeric cron schedule" \
  "10-5 * * * *|runs backwards"; do
  sched=${c%%|*} want=${c#*|}
  if err=$(helm template loop-engine "$chart" --namespace loop-engine --set zone=example.com \
    --set ragSync.enabled=true --set "ragSync.schedule=$sched" 2>&1 > /dev/null); then
    echo "loop-engine: should not render with ragSync.schedule=$sched" >&2; exit 1
  fi
  if [[ $err != *"$want"* ]]; then
    echo "loop-engine: ragSync.schedule=$sched refused for another reason: $err" >&2; exit 1
  fi
done
# hub-mcp refuses: quoted switches, confirmed without enabled, a URL that is not the loop-engine Service on `port`, a bad port,
# no admin group, and a store value that is not a plain name.
for bad in "--set-string loopControl.enabled=true" "--set-string loopControl.confirmed=false" \
  "--set loopControl.enabled=true --set-string loopControl.confirmed=true" \
  "--set loopControl.enabled=false --set loopControl.confirmed=true" \
  "--set loopControl.enabled=true --set loopControl.url=http://loop-engine.loop-engine.svc:8091" \
  "--set loopControl.enabled=true --set loopControl.url=http://example.invalid:8090" \
  "--set loopControl.enabled=true --set loopControl.namespace=other" \
  "--set loopControl.enabled=true --set loopControl.port=0" "--set loopControl.enabled=true --set-string loopControl.port=8090" \
  "--set loopControl.enabled=true --set loopControl.adminGroups=" "--set loopControl.enabled=true --set loopControl.adminGroups=lab-admins;x" \
  "--set loopControl.enabled=true --set loopControl.key=a;b"; do
  # shellcheck disable=SC2086 # $bad is a list of words on purpose
  if helm template hub-mcp "$hm" --namespace hub-mcp "${hmon[@]}" $bad > /dev/null 2>&1; then
    echo "hub-mcp: should not render with $bad" >&2; exit 1
  fi
done
# central-hub-app refuses the same.
for bad in "--set-string loopControl.enabled=true" "--set-string loopControl.confirmed=false" \
  "--set loopControl.enabled=true --set-string loopControl.confirmed=true" \
  "--set loopControl.enabled=false --set loopControl.confirmed=true" \
  "--set loopControl.enabled=true --set loopControl.url=http://loop-engine.loop-engine.svc:8091" \
  "--set loopControl.enabled=true --set loopControl.url=http://example.invalid:8090" \
  "--set loopControl.enabled=true --set loopControl.namespace=other" \
  "--set loopControl.enabled=true --set loopControl.port=0" "--set loopControl.enabled=true --set-string loopControl.port=8090" \
  "--set loopControl.enabled=true --set loopControl.port=8090.5" \
  "--set loopControl.enabled=true --set loopControl.adminGroups=" "--set loopControl.enabled=true --set loopControl.adminGroups=lab-admins;x" \
  "--set loopControl.enabled=true --set loopControl.key=a;b"; do
  # shellcheck disable=SC2086 # $bad is a list of words on purpose
  if helm template central-hub-app "$ca" --namespace central-hub-app $bad > /dev/null 2>&1; then
    echo "central-hub-app: should not render with $bad" >&2; exit 1
  fi
done
# App spec 0117: liveBoxes.watchImage refuses unpinned tags; screens.*Url refuses non-http(s) URLs and renders when valid.
for bad in "--set liveBoxes.enabled=true --set liveBoxes.watchImage=example.invalid/watch:latest" \
  "--set screens.ttydUrl=javascript:alert(1)" \
  "--set screens.nekoUrl=https://user:pass@example.test" \
  "--set screens.nekoUrl=https://example.test:99999/" \
  "--set screens.nekoUrl=https://example.test:0/" \
  "--set screens.novncUrl=ftp://example.test"; do
  # shellcheck disable=SC2086 # $bad is a list of words on purpose
  if helm template loop-engine "$chart" "${base[@]}" $bad > /dev/null 2>&1; then
    echo "loop-engine: should not render with $bad" >&2; exit 1
  fi
done
if helm template loop-engine "$chart" "${base[@]}" --set-string "screens.ttydUrl=https://example.test/a$(printf '\xc2\xa0')b" > /dev/null 2>&1; then
  echo "loop-engine: should not render with Unicode NBSP in screens.ttydUrl" >&2; exit 1
fi
screens_out="$(helm template loop-engine "$chart" "${base[@]}" --set screens.ttydUrl=https://ttyd.example.test --set screens.nekoUrl=https://neko.example.test --set screens.novncUrl=https://novnc.example.test)"
echo "$screens_out" | grep -q 'name: TTYD_URL'
echo "$screens_out" | grep -q 'name: NEKO_URL'
echo "$screens_out" | grep -q 'name: NOVNC_URL'
echo "test_loop_engine_chart: ok"
