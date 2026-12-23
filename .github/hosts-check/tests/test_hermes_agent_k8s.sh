#!/usr/bin/env bash
# Portable Hermes Agent on Kubernetes — Slice 1 values and invariants (t_31178831 spec).
# Validates the c1 Argo CD app entry, the shared hardened base, the c1 and GKE Autopilot overlays, the
# SQLite backup CronJob, the secret-store namespace allowance and repo hygiene without needing helm, so it
# runs in sandboxes where Go binaries hit the RLIMIT_AS ceiling. The manifests job's helm template and
# project_check.py render the same values where helm is available.
set -euo pipefail
src=$(cd "$(dirname "$0")/../../.." && pwd)
python3 -I - "$src" <<'PY'
import pathlib
import re
import sys

import yaml

root = pathlib.Path(sys.argv[1])
c1 = root / "hosts/kubernetes/home/c1"
base_file = c1 / "apps/hermes-agent/values-hardened.yaml"
c1_file = c1 / "apps/hermes-agent/values-c1.yaml"
gke_file = root / "hosts/kubernetes/gcp/gke-autopilot/hermes-agent/values-gke.yaml"
root_values_file = c1 / "root/values.yaml"
store_file = c1 / "apps/secret-store/values.yaml"

fail = 0
n = 0


def ok(msg):
    global n
    n += 1
    print(f"ok   {n}. {msg}")


def bad(msg, detail=""):
    global n, fail
    n += 1
    fail = 1
    print(f"FAIL {n}. {msg}" + (f" — {detail}" if detail else ""))


def check(cond, msg, detail=""):
    if cond:
        ok(msg)
    else:
        bad(msg, detail)


def load(path):
    try:
        data = yaml.safe_load(path.read_text())
    except Exception as exc:  # noqa: BLE001 - report the YAML error and fail
        bad(f"{path.relative_to(root)} is valid YAML", str(exc))
        return {}
    check(isinstance(data, dict), f"{path.relative_to(root)} parses as a mapping")
    return data if isinstance(data, dict) else {}


# --- 1. Root gate and Argo CD Application entry ------------------------------------------------
root_values = load(root_values_file)
apps = root_values.get("apps") or {}
app = apps.get("hermes-agent") or {}
check(root_values.get("hermesAgentEnabled") is True, "root hermesAgentEnabled is true (app is registered and auto-syncs)")
check(app.get("namespace") == "hermes-agent", "apps.hermes-agent namespace is hermes-agent")
check(app.get("enabledBy") == "hermesAgentEnabled", "apps.hermes-agent enabledBy is hermesAgentEnabled")
chart = app.get("chart") or {}
check(chart.get("repoURL") == "oci://ghcr.io/jyje/hermes-agent-helm/hermes-agent", "chart repoURL is the MIT OCI chart")
check(str(chart.get("version")) == "1.33.0", "chart version is 1.33.0")
digest = chart.get("digest") or ""
check(bool(re.fullmatch(r"sha256:[0-9a-f]{64}", digest)), "chart OCI manifest digest is a full sha256", digest)
check(digest != "sha256:" + "0" * 64 and not re.search(r"<|PINNED|VERIFIED|TODO", digest), "chart digest is not a placeholder")
check(app.get("autoSync") is True, "apps.hermes-agent autoSync is true")
check(app.get("prune") is False, "apps.hermes-agent prune is false")


def rendered_sync_policy(entry):
    """syncPolicy that root/templates/applications.yaml emits for one app.

    `automated` is written only inside `if $app.autoSync`. CreateNamespace is a
    syncOption and is applied only when a sync actually runs.
    """
    policy = {}
    if entry.get("autoSync"):
        prune = entry.get("prune")
        policy["automated"] = {"selfHeal": True, "prune": False if prune is None else prune}
    policy["syncOptions"] = ["CreateNamespace=true", *(entry.get("syncOptions") or [])]
    return policy


def autosync_violations(entry):
    policy = rendered_sync_policy(entry)
    violations = []
    expected = {
        "automated": {"selfHeal": True, "prune": False},
        "syncOptions": ["CreateNamespace=true", "ServerSideApply=true"],
    }
    if policy != expected:
        violations.append(f"syncPolicy is {policy!r}, not {expected!r}")
    if entry.get("autoSync") is not True:
        violations.append("autoSync is not true")
    if entry.get("prune") is not False:
        violations.append("prune is not false")
    return violations


# Every root app's sync setting is pinned here, so an unexpected autoSync or prune
# flip in any app fails this test, not only a change to hermes-agent.
EXPECTED_AUTO_SYNC_APPS = {
    "metrics-server", "local-path", "jellyfin", "mealie", "vaultwarden", "headlamp",
    "home-assistant", "central-hub-app", "hill90-app", "hub-mcp", "facts-db", "loop-engine",
    "vps-egress", "loki", "alloy", "kube-prometheus-stack", "external-secrets",
    "secret-store", "agent-read", "login-probe", "share-pod", "notebook-runner",
    "hermes-agent", "cert-manager", "gateway", "monitoring-extras", "alerts",
    "openbao-store", "openbao", "openbao-measure", "sandbox", "lldap",
}
EXPECTED_PRUNE_APPS = {
    "central-hub-app", "hub-mcp", "facts-db", "loop-engine", "vps-egress", "gateway",
    "monitoring-extras", "alerts", "openbao-measure", "sandbox",
}
auto_sync_apps = {name for name, entry in apps.items() if entry.get("autoSync") is True}
prune_apps = {name for name, entry in apps.items() if entry.get("prune") is True}
check(auto_sync_apps == EXPECTED_AUTO_SYNC_APPS, "autoSync is true for exactly the pinned apps",
      f"unexpected: {sorted(auto_sync_apps ^ EXPECTED_AUTO_SYNC_APPS)}")
check(prune_apps == EXPECTED_PRUNE_APPS, "prune is true for exactly the pinned apps",
      f"unexpected: {sorted(prune_apps ^ EXPECTED_PRUNE_APPS)}")
check("hermes-agent" in auto_sync_apps and "hermes-agent" not in prune_apps,
      "hermes-agent auto-syncs and does not prune")

template_text = (c1 / "root/templates/applications.yaml").read_text()
auto_branch = template_text.split("{{- if $app.autoSync }}", 1)
check(len(auto_branch) == 2 and "automated:" in auto_branch[1].split("{{- end }}", 1)[0],
      "root template emits automated only inside the autoSync branch")
policy = rendered_sync_policy(app)
check(policy.get("automated") == {"selfHeal": True, "prune": False},
      "rendered hermes-agent syncPolicy has an automated block with selfHeal true and prune false",
      str(sorted(policy)))
check(not autosync_violations(app), "hermes-agent auto-syncs with prune false",
      "; ".join(autosync_violations(app)))
mutated = dict(app)
mutated["prune"] = True
check(bool(autosync_violations(mutated)),
      "mutation: prune true fails the auto-sync pin", str(sorted(rendered_sync_policy(mutated))))
mutated = dict(app)
mutated["autoSync"] = False
check(bool(autosync_violations(mutated)),
      "mutation: autoSync false fails the auto-sync pin", str(sorted(rendered_sync_policy(mutated))))
mutated = dict(app)
mutated.pop("autoSync", None)
check(bool(autosync_violations(mutated)),
      "mutation: an absent autoSync fails the auto-sync pin", str(sorted(rendered_sync_policy(mutated))))
readme = (c1 / "apps/hermes-agent/README.md").read_text()
check("hermesAgentEnabled: false" not in readme, "README no longer says the gate flag is false")
check("autoSync" in readme and "prune" in readme.lower() and "no human sync" in readme.lower(),
      "README says autoSync is on, prune is off and no human sync is needed")
check("manual sync only" not in readme.lower(), "README no longer says manual sync only")
check("not a server-side admission dry-run" in readme, "README says the receipt is not a server-side admission dry-run")
check("render-and-diff" in readme, "README names Argo render-and-diff as the first evidence")
check("c1/hermes-agent" in readme and "OpenBao" in readme, "README names the OpenBao key the ExternalSecret reads")
check("prerequisite" in readme.lower() and "met" in readme.lower(),
      "README says the owner-only prerequisite is met")
check(not re.search(r"\bsk-[A-Za-z0-9]", readme) and "AKIA" not in readme and "<PINNED" not in readme,
      "README invents no secret-looking placeholder")
check(app.get("valueFiles") == ["values-hardened.yaml", "values-c1.yaml"], "valueFiles stack hardened then c1", str(app.get("valueFiles")))
for name in app.get("valueFiles") or []:
    check((c1 / "apps/hermes-agent" / name).is_file(), f"valueFiles entry {name} exists")

# --- 2. Shared hardened base -------------------------------------------------------------------
base = load(base_file)
check(base.get("controller", {}).get("type") == "deployment", "base controller.type is deployment (forces Recreate with persistence)")
check(base.get("replicaCount") == 1, "base replicaCount is 1 (single-writer SQLite)")
image = base.get("image") or {}
check(image.get("repository") == "docker.io/nousresearch/hermes-agent", "base image repository is docker.io/nousresearch/hermes-agent")
tag = str(image.get("tag") or "")
check(bool(re.fullmatch(r"v1\.0\.7@sha256:[0-9a-f]{64}", tag)), "base image tag pins v1.0.7 by manifest digest", tag)
check(not re.search(r"<|PINNED|VERIFIED|TODO", tag), "base image digest is not a placeholder")
check(base.get("args") == ["gateway", "run"], "base args run the outbound gateway")
sa = base.get("serviceAccount") or {}
check(sa.get("create") is True and sa.get("automountServiceAccountToken") is False, "base ServiceAccount creates with automountServiceAccountToken false")
psc = base.get("podSecurityContext") or {}
check(psc.get("runAsNonRoot") is True and psc.get("runAsUser") == 10000 and psc.get("runAsGroup") == 10000 and psc.get("fsGroup") == 10000,
      "base podSecurityContext is non-root UID/GID/fsGroup 10000")
check((psc.get("seccompProfile") or {}).get("type") == "RuntimeDefault", "base pod seccompProfile is RuntimeDefault")
sc = base.get("securityContext") or {}
check(sc.get("allowPrivilegeEscalation") is False and sc.get("readOnlyRootFilesystem") is True,
      "base securityContext forbids privilege escalation and uses a read-only root filesystem")
check((sc.get("capabilities") or {}).get("drop") == ["ALL"], "base securityContext drops ALL capabilities")
vols = {v.get("name"): v for v in (base.get("extraVolumes") or [])}
check(set(vols) == {"run-tmpfs", "tmp-tmpfs"}, "base extraVolumes holds exactly run-tmpfs and tmp-tmpfs", str(sorted(vols)))
check(((vols.get("run-tmpfs") or {}).get("emptyDir") or {}).get("sizeLimit") == "16Mi"
      and ((vols.get("run-tmpfs") or {}).get("emptyDir") or {}).get("medium") == "Memory",
      "run-tmpfs is a 16Mi Memory emptyDir")
check(((vols.get("tmp-tmpfs") or {}).get("emptyDir") or {}).get("sizeLimit") == "64Mi"
      and ((vols.get("tmp-tmpfs") or {}).get("emptyDir") or {}).get("medium") == "Memory",
      "tmp-tmpfs is a 64Mi Memory emptyDir")
mounts = {m.get("name"): m.get("mountPath") for m in (base.get("extraVolumeMounts") or [])}
check(mounts == {"run-tmpfs": "/run", "tmp-tmpfs": "/tmp"}, "base extraVolumeMounts mounts /run and /tmp", str(mounts))
pers = base.get("persistence") or {}
check(pers.get("enabled") is True and pers.get("size") == "10Gi" and pers.get("mountPath") == "/opt/data"
      and pers.get("subPath") == "hermes-home" and pers.get("accessModes") == ["ReadWriteOnce"],
      "base persistence is 10Gi RWO at /opt/data with subPath hermes-home")
check((pers.get("annotations") or {}).get("helm.sh/resource-policy") == "keep", "base PVC keeps helm.sh/resource-policy keep")
boot = base.get("bootstrap") or {}
check(boot.get("enabled") is True and boot.get("overwrite") is False, "base bootstrap seeds without overwriting runtime edits")
cfg = base.get("config") or {}
term = cfg.get("terminal") or {}
check(term.get("backend") == "local" and term.get("ssh_sync_files") is False and term.get("ssh_passthrough_env") is False,
      "base terminal backend is local with ssh_sync_files and ssh_passthrough_env false")
check((cfg.get("memory") or {}).get("provider") == "", "base memory provider is the built-in baseline")
check((cfg.get("database") or {}).get("journal_mode") == "wal" and (cfg.get("database") or {}).get("synchronous") == "FULL",
      "base database is WAL with synchronous FULL")
net = base.get("networkPolicy") or {}
check(net.get("enabled") is True and net.get("allowDns") is True and net.get("blockPrivateEgress") is True,
      "base NetworkPolicy enables DNS and blockPrivateEgress")
check(base.get("dashboard", {}).get("enabled") is False and base.get("service", {}).get("enabled") is False,
      "base dashboard and service are disabled (outbound-only gateway)")
check(base.get("team", {}).get("enabled") is False and ((base.get("team") or {}).get("sharedVolume") or {}).get("permissions", {}).get("enabled") is False,
      "base team mode and root-requiring sharedVolume permissions are off")
check(base.get("terminationGracePeriodSeconds") == 45, "base terminationGracePeriodSeconds is 45")
check((base.get("tests") or {}).get("enabled") is True, "base chart tests stay enabled")
check("extraResources" not in base, "base declares no extraResources for overlays to clobber")
check(str(base.get("env", {}).get("OPENAI_API_KEY")) == "set-via-secret-store", "base env holds only the schema placeholder")

# --- 3. Array-merge guard and overlays ---------------------------------------------------------
c1v = load(c1_file)
gke = load(gke_file)
for name, doc in (("values-c1.yaml", c1v), ("values-gke.yaml", gke)):
    check("extraVolumes" not in doc and "extraVolumeMounts" not in doc,
          f"{name} leaves extraVolumes/extraVolumeMounts untouched (Helm array merge guard)")
    check("extraResources" in doc, f"{name} declares its full extraResources list")
    namespaces = [r for r in doc.get("extraResources") or [] if isinstance(r, dict) and r.get("kind") == "Namespace"]
    check(len(namespaces) == 1 and namespaces[0]["metadata"]["name"] == "hermes-agent",
          f"{name} makes the hermes-agent Namespace")
    if namespaces:
        labels = namespaces[0]["metadata"].get("labels") or {}
        check(labels.get("pod-security.kubernetes.io/enforce") == "restricted"
              and labels.get("pod-security.kubernetes.io/enforce-version") == "latest",
              f"{name} Namespace enforces PSS restricted (latest)")

# --- 4. c1 overlay -----------------------------------------------------------------------------
check((c1v.get("persistence") or {}).get("storageClass") == "local-path", "c1 persistence.storageClass is local-path")


def c1_hold_violations(doc):
    bad = []
    if "replicaCount" in doc:
        bad.append("replicaCount")
    if "existingClaim" in (doc.get("persistence") or {}):
        bad.append("persistence.existingClaim")
    return bad


check(not c1_hold_violations(c1v),
      "c1 values have no replicaCount and no persistence.existingClaim (cutover PRs own both)",
      str(c1_hold_violations(c1v)))
mutated = dict(c1v)
mutated["replicaCount"] = 0
check(bool(c1_hold_violations(mutated)), "mutation: adding replicaCount to c1 values fails the hold pin")
mutated = dict(c1v)
mutated["persistence"] = dict(c1v.get("persistence") or {})
mutated["persistence"]["existingClaim"] = "hermes-agent-live"
check(bool(c1_hold_violations(mutated)), "mutation: adding persistence.existingClaim to c1 values fails the hold pin")
res = c1v.get("resources") or {}
check((res.get("requests") or {}).get("cpu") == "100m" and (res.get("requests") or {}).get("memory") == "512Mi",
      "c1 resources.requests are 100m / 512Mi (fits the 92%-reserved c1 worker)")
check(str((res.get("limits") or {}).get("cpu")) == "2" and (res.get("limits") or {}).get("memory") == "2Gi",
      "c1 resources.limits are 2 CPU / 2Gi")
es = c1v.get("externalSecret") or {}
ref = es.get("secretStoreRef") or {}
check(es.get("enabled") is True, "c1 externalSecret.enabled is true")
check(ref.get("kind") == "ClusterSecretStore" and ref.get("name") == "openbao", "c1 ExternalSecret reads ClusterSecretStore/openbao")
check((es.get("target") or {}).get("name") == "hermes-agent-env", "c1 ExternalSecret target is hermes-agent-env")
data_from = es.get("dataFrom") or []
check(len(data_from) == 1 and ((data_from[0] or {}).get("extract") or {}).get("key") == "c1/hermes-agent",
      "c1 ExternalSecret extracts OpenBao key c1/hermes-agent")
check(not (c1v.get("networkPolicy") or {}).get("extraEgress"), "c1 adds no vps-egress or Jumpbox egress rule")
check("runtimeClassName" not in c1v or not c1v.get("runtimeClassName"), "c1 keeps the default runtime (no gVisor)")
check("extraEnvFrom" not in c1v, "c1 does not also set extraEnvFrom (ExternalSecret owns the env secret)")

cronjobs = [r for r in c1v.get("extraResources") or [] if isinstance(r, dict) and r.get("kind") == "CronJob"]
check(len(cronjobs) == 1, "c1 renders exactly one SQLite backup CronJob")
if cronjobs:
    cj = cronjobs[0]
    spec = cj.get("spec") or {}
    check(cj["metadata"].get("namespace") == "hermes-agent" and cj["metadata"].get("name") == "hermes-agent-sqlite-backup",
          "backup CronJob is hermes-agent/hermes-agent-sqlite-backup")
    check(spec.get("schedule") == "15 3 * * *" and spec.get("concurrencyPolicy") == "Forbid",
          "backup CronJob runs nightly at 03:15 UTC with concurrencyPolicy Forbid")
    pod = (((spec.get("jobTemplate") or {}).get("spec") or {}).get("template") or {}).get("spec") or {}
    check(pod.get("restartPolicy") == "OnFailure" and pod.get("automountServiceAccountToken") is False,
          "backup Job pod mounts no API token and retries with OnFailure")
    affinity = ((pod.get("affinity") or {}).get("podAffinity") or {}).get("requiredDuringSchedulingIgnoredDuringExecution") or []
    check(len(affinity) == 1
          and affinity[0].get("topologyKey") == "kubernetes.io/hostname"
          and (affinity[0].get("labelSelector") or {}).get("matchLabels") == {"app.kubernetes.io/name": "hermes-agent", "app.kubernetes.io/instance": "hermes-agent"},
          "backup Job is co-scheduled on the hermes-agent pod's node (podAffinity hostname)")
    bpsc = pod.get("securityContext") or {}
    check(bpsc.get("runAsNonRoot") is True and bpsc.get("runAsUser") == 10000 and bpsc.get("runAsGroup") == 10000
          and bpsc.get("fsGroup") == 10000 and (bpsc.get("seccompProfile") or {}).get("type") == "RuntimeDefault",
          "backup Job pod securityContext is PSS restricted UID/GID 10000")
    containers = pod.get("containers") or []
    check(len(containers) == 1, "backup Job has one container")
    if containers:
        c = containers[0]
        expected_image = f"{image.get('repository')}:{tag}"
        check(c.get("image") == expected_image, "backup container uses the same pinned Hermes image (no new image)", str(c.get("image")))
        bcs = c.get("securityContext") or {}
        check(bcs.get("allowPrivilegeEscalation") is False and bcs.get("readOnlyRootFilesystem") is True
              and (bcs.get("capabilities") or {}).get("drop") == ["ALL"] and bcs.get("runAsNonRoot") is True,
              "backup container is PSS restricted with read-only root filesystem")
        vm = {m.get("name"): m for m in c.get("volumeMounts") or []}
        check((vm.get("data") or {}).get("mountPath") == "/opt/data" and (vm.get("data") or {}).get("subPath") == "hermes-home"
              and not (vm.get("data") or {}).get("readOnly"),
              "backup container mounts the PVC at /opt/data subPath hermes-home read-write (WAL .backup needs write)")
        check(((vm.get("tmp") or {}).get("mountPath")) == "/tmp", "backup container mounts a writable /tmp")
        vols = {v.get("name"): v for v in pod.get("volumes") or []}
        check(((vols.get("data") or {}).get("persistentVolumeClaim") or {}).get("claimName") == "hermes-agent",
              "backup Job mounts PVC hermes-agent")
        check(((vols.get("tmp") or {}).get("emptyDir") or {}).get("medium") == "Memory"
              and ((vols.get("tmp") or {}).get("emptyDir") or {}).get("sizeLimit") == "64Mi",
              "backup Job /tmp is a 64Mi Memory emptyDir")
        script = "\n".join(c.get("args") or [])
        for needle, label in (("s.backup(d)", "uses SQLite's online backup API"), ("PRAGMA integrity_check", "runs PRAGMA integrity_check"),
                              ("profiles", "includes per-profile state.db files"), ("/opt/data", "writes under /opt/data/backups"),
                              ("older[:-6]", "keeps a 7-snapshot retention window")):
            check(needle in script, f"backup script {label}")

# --- 4b. c1 pod + co-scheduled backup CronJob fit the worker CPU headroom --------------------


def cpu_m(value):
    text = str(value).strip()
    if text.endswith("m"):
        return int(round(float(text[:-1])))
    return int(round(float(text) * 1000))


pod_cpu_m = cpu_m((res.get("requests") or {}).get("cpu"))
backup_cpu_m = 0
if cronjobs:
    bpod = (((cronjobs[0].get("spec") or {}).get("jobTemplate") or {}).get("spec") or {}).get("template", {}).get("spec", {})
    bcontainers = bpod.get("containers") or []
    if len(bcontainers) == 1:
        backup_cpu_m = cpu_m(((bcontainers[0].get("resources") or {}).get("requests") or {}).get("cpu"))
check(pod_cpu_m + backup_cpu_m <= 230,
      f"c1 pod + backup CronJob CPU requests fit the worker's ~230m headroom ({pod_cpu_m}m + {backup_cpu_m}m = {pod_cpu_m + backup_cpu_m}m)",
      f"the worker is 92% CPU-reserved, sum is {pod_cpu_m + backup_cpu_m}m")

# --- 5. GKE Autopilot overlay (Scenario A) -----------------------------------------------------
check(gke.get("replicaCount") == 0, "gke replicaCount is 0 (hold until the GKE cutover import)")
check(gke.get("runtimeClassName") == "gvisor", "gke runtimeClassName is gvisor")
check((gke.get("persistence") or {}).get("storageClass") == "standard-rwo", "gke persistence.storageClass is standard-rwo")
gres = ((gke.get("resources") or {}).get("requests") or {})
check(gres.get("cpu") == "500m" and gres.get("memory") == "1Gi" and gres.get("ephemeral-storage") == "1Gi",
      "gke requests are 500m / 1Gi / 1Gi ephemeral-storage (Scenario A)")
check((gke.get("externalSecret") or {}).get("enabled") is False, "gke disables in-cluster ESO (no ExternalSecret)")
envfrom = gke.get("extraEnvFrom") or []
check(envfrom == [{"secretRef": {"name": "hermes-agent-secrets"}}], "gke reads the out-of-band hermes-agent-secrets via extraEnvFrom")
check(len([r for r in gke.get("extraResources") or [] if isinstance(r, dict) and r.get("kind") == "CronJob"]) == 0,
      "gke renders no c1 backup CronJob")
text_gke = gke_file.read_text()
check("kind: Application" not in text_gke and "type: LoadBalancer" not in text_gke and "kind: Ingress" not in text_gke,
      "gke overlay declares no in-cluster Argo CD Application, LoadBalancer or Ingress object")
check("terminal" not in gke or (gke.get("config", {}).get("terminal", {}).get("backend") in (None, "local")),
      "gke keeps terminal.backend local from the base")

# --- 5b. Move runbook, READMEs, drill pods and restore pod --------------------------------------

move_dir = c1 / "apps/hermes-agent/move"
runbook_file = root / "docs/runbooks/move-hermes-between-hosts.md"
runbooks_index = root / "docs/runbooks/README.md"
private_ip = re.compile(r"(?<![\d.])(?:10\.|192\.168\.|172\.(?:1[6-9]|2\d|3[01])\.|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.|169\.254\.)")

check("move-hermes-between-hosts.md" in readme, "c1 README links the move runbook")
check("move/import-pod-c1-drill.yaml" in readme, "c1 README links the owner-run import drill pod")
check("owner-run" in readme.lower() and "not Argo" in readme
      and "extraResources" in readme,
      "c1 README says the drill is owner-run and not Argo/extraResources")
check("scale to 0" not in readme.lower(), "c1 README drops the old scale-to-0 restoration wording")
check("never the import target" in readme, "c1 README says the pilot claim is never the import target")
check("restore-c1-backup-pod.yaml" in readme and "hermes-restore-drill" in readme
      and "hermes-agent-restore" in readme,
      "c1 README names the restore pod and its throwaway claim")
check("DB-only" in readme and "not a full-host restore" in readme,
      "c1 README says the nightly backup is DB-only and the drill is not a full-host restore")

gke_readme = (root / "hosts/kubernetes/gcp/gke-autopilot/hermes-agent/README.md").read_text()
check("replicaCount: 0" in gke_readme and "gvisor" in gke_readme and "GCS" in gke_readme
      and "render_import_job.py" in gke_readme,
      "gke README states the replicaCount 0 hold, gvisor, same renderer and deferred GCS backup")

check(runbook_file.is_file(), "docs/runbooks/move-hermes-between-hosts.md exists")
runbook = runbook_file.read_text() if runbook_file.is_file() else ""
check("(move-hermes-between-hosts.md)" in runbooks_index.read_text(),
      "docs/runbooks/README.md lists the move runbook row")
check(not private_ip.search(runbook), "move runbook carries no private IPv4 address")
front = runbook.split("---", 2)[1] if runbook.startswith("---") else ""
for needle, label in (("kind: manual", "kind manual"), ("status: draft", "status draft"),
                      ("private-values: []", "private-values []")):
    check(needle in front, f"move runbook front matter has {label}")
check(runbook.count("why:") >= 8 and runbook.count("expect:") >= 8,
      "move runbook gives every step a why and an expect check line",
      f"why={runbook.count('why:')} expect={runbook.count('expect:')}")
move_order = ["replicaCount: 0", "docker stop hermes", "vps-backup", "import_main.py",
              "--role cutover", "existingClaim: hermes-agent-live", "replicaCount: 1",
              "docker start hermes"]
runbook_body = runbook.split("---", 2)[2] if runbook.startswith("---") else runbook
positions = [runbook_body.find(token) for token in move_order]
check(all(pos >= 0 for pos in positions) and positions == sorted(positions),
      "move runbook names the cutover order tokens in order",
      str(list(zip(move_order, positions))))
def numbered_step(text, num):
    match = re.search(rf"(?ms)^\s*{num}\.\s(.*?)(?=^\s*(?:\d+\.\s|##\s)|\Z)", text)
    return match.group(1) if match else ""

step8 = numbered_step(runbook, 8)
step9 = numbered_step(runbook, 9)
if_fails = runbook.split("## If it fails", 1)[1].split("\n## ", 1)[0] if "## If it fails" in runbook else ""
revert_claim = re.compile(r"claimName:\s*hermes-agent(?!-live)")
check("existingClaim: hermes-agent-live" in step8 and "claimName: hermes-agent-live" in step8
      and "hermes-agent-sqlite-backup" in step8,
      "move runbook step 8 sets both existingClaim and the backup CronJob claimName to hermes-agent-live")
check("get cronjob hermes-agent-sqlite-backup" in step8 and "claimName" in step8,
      "move runbook step 8 includes the CronJob claim verify command")
check(bool(re.search(r"same commit", step8, re.I)) and "order matters" in step8,
      "move runbook step 8 says the Deployment and CronJob claim changes land in the same commit and order matters")
check(bool(revert_claim.search(step9)),
      "move runbook step 9 revert-PR rollback restores the backup CronJob claim to hermes-agent")
check(bool(revert_claim.search(if_fails)),
      "move runbook If it fails restores the backup CronJob claim to hermes-agent")
check("expected and harmless" in step8 and "no backup runs in that window" in step8
      and "window short" in step8,
      "move runbook step 8 explains the Pending backup Job between PR-cut-1 and PR-cut-2")
check("default claim again" in step9 and "--source-claim" in step9,
      "move runbook step 9 says to render drills with the default claim after the revert")
steps_text = runbook.split("## Steps", 1)[1] if "## Steps" in runbook else ""
first_steps = [line for line in steps_text.splitlines() if re.match(r"^\d+[.)]\s", line)]
check(bool(first_steps) and "export" in first_steps[0].lower(),
      "move runbook exports a drill bundle before the import drill step")
check(not re.search(r"(?m)^\d+\)\s", steps_text), "move runbook uses one step numbering style (no stray 10))")
if steps_text:
    export_at = steps_text.lower().find("export")
    drill_at = steps_text.find("import drill")
    check(export_at >= 0 and drill_at > export_at,
          "move runbook order: export before the import drill")
else:
    check(False, "move runbook order: export before the import drill", "no ## Steps section")
for needle, label in (("03:10", "03:10 UTC window start"), ("03:25", "03:25 UTC window end"),
                      ("03:15", "03:15 UTC backup"), ("225m", "225m of 230m headroom"),
                      ("Pending", "Pending pod guidance"),
                      ("kubectl -n hermes-agent get pods", "kubectl get pods check")):
    check(needle in runbook, f"move runbook overlap/Pending guidance names {label}")


def manifest_docs(path):
    try:
        return [doc for doc in yaml.safe_load_all(path.read_text()) if isinstance(doc, dict)]
    except Exception as exc:  # noqa: BLE001
        bad(f"{path.name} is valid YAML", str(exc))
        return []


drill_cpu_m = 0
for name, target_claim, storage_class in (
    ("import-pod-c1-drill.yaml", "hermes-agent-drill", "local-path"),
    ("import-pod-gke-drill.yaml", "hermes-agent-drill", "standard-rwo"),
):
    path = move_dir / name
    docs = manifest_docs(path)
    pods = [doc for doc in docs if doc.get("kind") == "Pod"]
    check(len(pods) == 1, f"{name} has one Pod")
    if not pods:
        continue
    spec = pods[0].get("spec") or {}
    check(spec.get("activeDeadlineSeconds") == 3600, f"{name} activeDeadlineSeconds is 3600")
    init = spec.get("initContainers") or []
    init_mounts = {m.get("name"): m for m in (init[0].get("volumeMounts") or [])} if init else {}
    init_args = " ".join(str(item) for item in (init[0].get("args") or [])) if init else ""
    check(len(init) == 1 and init[0].get("name") == "prepare-hermes-home"
          and (init_mounts.get("home") or {}).get("mountPath") == "/mnt/data"
          and "mkdir -p /mnt/data/hermes-home && chmod 0700 /mnt/data/hermes-home" in init_args,
          f"{name} has the prepare-hermes-home init container at /mnt/data")
    containers = spec.get("containers") or []
    check(len(containers) == 1 and containers[0].get("name") == "move", f"{name} has one move container")
    if containers:
        res_c = containers[0].get("resources") or {}
        req_c = res_c.get("requests") or {}
        lim_c = res_c.get("limits") or {}
        check(req_c.get("cpu") == "25m" and req_c.get("memory") == "512Mi"
              and str(lim_c.get("cpu")) == "1" and lim_c.get("memory") == "1Gi",
              f"{name} requests 25m CPU / 512Mi and limits 1 CPU / 1Gi",
              str(res_c))
        drill_cpu_m = cpu_m(req_c.get("cpu")) if req_c.get("cpu") is not None else 0
        vm = {m.get("name"): m for m in (containers[0].get("volumeMounts") or [])}
        check((vm.get("home") or {}).get("mountPath") == "/opt/data"
              and (vm.get("home") or {}).get("subPath") == "hermes-home",
              f"{name} main container keeps subPath hermes-home at /opt/data")
    vols = {v.get("name"): v for v in (spec.get("volumes") or [])}
    check(((vols.get("home") or {}).get("persistentVolumeClaim") or {}).get("claimName") == target_claim,
          f"{name} mounts claim {target_claim}")
    pvcs = [doc for doc in docs if doc.get("kind") == "PersistentVolumeClaim"]
    check(len(pvcs) == 1 and (pvcs[0].get("spec") or {}).get("storageClassName") == storage_class,
          f"{name} keeps its drill PVC on {storage_class}")

restore_path = move_dir / "restore-c1-backup-pod.yaml"
check(restore_path.is_file(), "move/restore-c1-backup-pod.yaml exists")
restore_docs = manifest_docs(restore_path) if restore_path.is_file() else []
restore_by_kind = {doc.get("kind"): doc for doc in restore_docs}
restore_pvc = restore_by_kind.get("PersistentVolumeClaim") or {}
restore_cm = restore_by_kind.get("ConfigMap") or {}
restore_pod = restore_by_kind.get("Pod") or {}
check((restore_pvc.get("metadata") or {}).get("name") == "hermes-agent-restore"
      and (restore_pvc.get("spec") or {}).get("storageClassName") == "local-path"
      and (((restore_pvc.get("spec") or {}).get("resources") or {}).get("requests") or {}).get("storage") == "10Gi",
      "restore PVC is hermes-agent-restore, 10Gi local-path")
check((restore_cm.get("metadata") or {}).get("name") == "hermes-restore"
      and "restore_main.py" in (restore_cm.get("data") or {}),
      "restore ConfigMap hermes-restore embeds restore_main.py")
restore_spec = restore_pod.get("spec") or {}
restore_containers = restore_spec.get("containers") or []
restore_main = restore_containers[0] if restore_containers else {}
restore_mounts = {m.get("name"): m for m in (restore_main.get("volumeMounts") or [])}
restore_vols = {v.get("name"): v for v in (restore_spec.get("volumes") or [])}
check((restore_mounts.get("source") or {}).get("mountPath") == "/opt/source"
      and (restore_mounts.get("source") or {}).get("subPath") == "hermes-home"
      and (restore_mounts.get("source") or {}).get("readOnly") is True,
      "restore pod mounts the live claim at /opt/source read-only (subPath hermes-home)")
check(((restore_vols.get("source") or {}).get("persistentVolumeClaim") or {}).get("claimName") == "hermes-agent",
      "restore pod source volume is claim hermes-agent")
check(((restore_vols.get("data") or {}).get("persistentVolumeClaim") or {}).get("claimName") == "hermes-agent-restore"
      and (restore_mounts.get("data") or {}).get("subPath") == "hermes-home"
      and not (restore_mounts.get("data") or {}).get("readOnly"),
      "restore pod writes the throwaway claim hermes-agent-restore at /opt/data")
check(((restore_vols.get("seed") or {}).get("configMap") or {}).get("name") == "hermes-agent-config"
      and (restore_mounts.get("seed") or {}).get("mountPath") == "/opt/seed/config.yaml"
      and (restore_mounts.get("seed") or {}).get("subPath") == "config.yaml"
      and (restore_mounts.get("seed") or {}).get("readOnly") is True,
      "restore pod mounts chart ConfigMap hermes-agent-config config.yaml at /opt/seed/config.yaml via subPath read-only")
check(((restore_vols.get("move") or {}).get("configMap") or {}).get("name") == "hermes-restore"
      and (restore_mounts.get("move") or {}).get("mountPath") == "/opt/move"
      and (restore_mounts.get("move") or {}).get("readOnly") is True,
      "restore pod mounts the restore script at /opt/move read-only")
restore_aff = ((restore_spec.get("affinity") or {}).get("podAffinity") or {}).get("requiredDuringSchedulingIgnoredDuringExecution") or []
check(len(restore_aff) == 1 and restore_aff[0].get("topologyKey") == "kubernetes.io/hostname"
      and (restore_aff[0].get("labelSelector") or {}).get("matchLabels") == {
          "app.kubernetes.io/name": "hermes-agent", "app.kubernetes.io/instance": "hermes-agent"},
      "restore pod is co-scheduled on the hermes-agent pod's node (podAffinity hostname)")
rpsc = restore_spec.get("securityContext") or {}
rsc = restore_main.get("securityContext") or {}
check(rpsc.get("runAsNonRoot") is True and rpsc.get("runAsUser") == 10000 and rpsc.get("runAsGroup") == 10000
      and rpsc.get("fsGroup") == 10000 and (rpsc.get("seccompProfile") or {}).get("type") == "RuntimeDefault"
      and rsc.get("allowPrivilegeEscalation") is False and rsc.get("readOnlyRootFilesystem") is True
      and (rsc.get("capabilities") or {}).get("drop") == ["ALL"],
      "restore pod is PSS restricted like the import pod")
rres = restore_main.get("resources") or {}
rreq = rres.get("requests") or {}
rlim = rres.get("limits") or {}
check(rreq.get("cpu") == "25m" and rreq.get("memory") == "512Mi"
      and str(rlim.get("cpu")) == "1" and rlim.get("memory") == "1Gi",
      "restore pod requests 25m CPU / 512Mi and limits 1 CPU / 1Gi", str(rres))
check(restore_main.get("command") == ["sleep", "1800"]
      and restore_spec.get("activeDeadlineSeconds") == 3600,
      "restore pod sleeps 1800 and has activeDeadlineSeconds 3600")
restore_text = restore_path.read_text() if restore_path.is_file() else ""
for banned in ("secrets.tar", "auth.json", ".credentials.json", "credentials.json",
               "secrets.env", "qdrant.env", "id_rsa", "id_ed25519", "id_ecdsa"):
    check(banned not in restore_text, f"restore manifest names no credential basename {banned}")
check(not private_ip.search(restore_text), "restore manifest carries no private IPv4 address")
check("kind: Secret" not in restore_text and not restore_main.get("env"),
      "restore manifest carries no secret values")
restore_cpu = cpu_m(rreq.get("cpu")) if rreq.get("cpu") is not None else 0
check(pod_cpu_m + backup_cpu_m + drill_cpu_m <= 230,
      f"c1 pod + backup + drill pod CPU requests fit the ~230m worker headroom ({pod_cpu_m}m + {backup_cpu_m}m + {drill_cpu_m}m)",
      "the worker is 92% CPU-reserved")
check(pod_cpu_m + restore_cpu <= 230,
      f"c1 pod + restore pod CPU requests fit the ~230m worker headroom ({pod_cpu_m}m + {restore_cpu}m)",
      "the restore drill runs after the backup Job finishes")

# --- 6. Secret store allowance -----------------------------------------------------------------
store = load(store_file)
openbao_ns = ((store.get("openbao") or {}).get("namespaces")) or []
check("hermes-agent" in openbao_ns, "secret-store openbao.namespaces lists hermes-agent")
check(openbao_ns == sorted(openbao_ns), "secret-store openbao.namespaces stays sorted")

# --- 7. Repo hygiene on the new values files (D-0013) ------------------------------------------
forbidden_ip = re.compile(r"(?<![\d.])(?:10\.|192\.168\.|172\.(?:1[6-9]|2\d|3[01])\.|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.|169\.254\.)")
for path in (base_file, c1_file, gke_file):
    text = path.read_text()
    check(not forbidden_ip.search(text), f"{path.name} carries no private IPv4 address")
    check(".ts.net" not in text and not re.search(r"\bsk-[A-Za-z0-9]", text) and "AKIA" not in text,
          f"{path.name} carries no tailnet name or secret-looking value")
    check(not re.search(r"<PINNED|<VERIFIED|sha256:0{64}", text), f"{path.name} has no placeholder digest")

print(f"{n - fail} passed, {fail} failed")
sys.exit(1 if fail else 0)
PY
# Render both overlays with helm when it is runnable. The static values checks above run everywhere; here
# the rendered objects are asserted against the pinned chart and written to the rendered dir for kubeconform.
out=${1:-}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if ! helm version >/dev/null 2>&1; then
  echo "note: helm is not runnable here; rendered-YAML assertions skipped (values checks passed)" >&2
  exit 0
fi
# The root chart as Argo CD renders it: hermes-agent's Application gains the automated block with
# prune false, and every other Application keeps its pinned syncPolicy.
helm template root "$src/hosts/kubernetes/home/c1/root" --set zone=example.com --set gatewayAddress=192.0.2.10 > "$tmp/root.yaml"
python3 -I - "$tmp/root.yaml" <<'PY'
import sys

import yaml


def expect(cond, msg):
    if cond:
        print("ok   " + msg)
    else:
        print("FAIL " + msg)
        sys.exit(1)


defs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d.get("kind") == "Application"]
by_name = {d["metadata"]["name"]: d for d in defs}
expect("hermes-agent" in by_name, "root render makes Application hermes-agent")
policy = by_name["hermes-agent"]["spec"].get("syncPolicy") or {}
expect(policy.get("automated") == {"selfHeal": True, "prune": False},
       "root render: hermes-agent automated is selfHeal true with prune false, got %r" % (policy.get("automated"),))
automated = {name: d["spec"].get("syncPolicy", {}).get("automated") for name, d in by_name.items()}
pruned = {name for name, block in automated.items() if isinstance(block, dict) and block.get("prune") is True}
expect(pruned == {"alerts", "central-hub-app", "facts-db", "gateway", "hub-mcp", "loop-engine",
                  "monitoring-extras", "vps-egress"},
       "root render: prune true only on the pinned apps, got %r" % (sorted(pruned),))
expect(all(isinstance(block, dict) and block.get("selfHeal") is True for block in automated.values())
       and len(automated) == 26,
       "root render: all 26 rendered Applications carry automated with selfHeal true, got %d" % len(automated))
PY
chart_pin=$(python3 -I - "$src/hosts/kubernetes/home/c1/root/values.yaml" <<'PY'
import re
import sys

import yaml


def fail(msg):
    sys.stderr.write("FAIL: " + msg + "\n")
    sys.exit(1)


with open(sys.argv[1]) as fh:
    apps = yaml.safe_load(fh).get("apps") or {}
chart = (apps.get("hermes-agent") or {}).get("chart") or {}
repo = chart.get("repoURL") or ""
version = str(chart.get("version") or "")
digest = chart.get("digest") or ""
if not repo.startswith("oci://") or any(c.isspace() for c in repo):
    fail(f"apps.hermes-agent.chart.repoURL is not a single oci:// URL: {repo!r}")
if not version or any(c.isspace() for c in version):
    fail(f"apps.hermes-agent.chart.version is not a single line: {version!r}")
if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
    fail(f"apps.hermes-agent.chart.digest is not one full sha256: {digest!r}")
print(f"{repo}\t{version}\t{digest}")
PY
)
IFS=$'\t' read -r chart_repo chart_version digest <<<"$chart_pin"
printf 'hermes-agent chart: %s (version %s)\n' "$digest" "$chart_version"
# As parity.py does for Argo CD (pick 141), an OCI chart is pulled at its manifest digest; the chart
# at that digest must carry the pinned version that people read.
helm pull "$chart_repo@$digest" --untar --untardir "$tmp" >/dev/null
pulled_version=$(python3 -I - "$tmp/hermes-agent/Chart.yaml" <<'PY'
import sys

import yaml

print(str(yaml.safe_load(open(sys.argv[1]))["version"]))
PY
)
[ "$pulled_version" = "$chart_version" ] || {
  echo "FAIL: hermes-agent chart at $digest is version $pulled_version, not $chart_version" >&2
  exit 1
}
base=$src/hosts/kubernetes/home/c1/apps/hermes-agent/values-hardened.yaml
helm template hermes-agent "$tmp/hermes-agent" --namespace hermes-agent \
  -f "$base" -f "$src/hosts/kubernetes/home/c1/apps/hermes-agent/values-c1.yaml" > "$tmp/c1.yaml"
helm template hermes-agent "$tmp/hermes-agent" --namespace hermes-agent \
  -f "$base" -f "$src/hosts/kubernetes/gcp/gke-autopilot/hermes-agent/values-gke.yaml" > "$tmp/gke.yaml"
if [ -n "$out" ]; then
  cp "$tmp/c1.yaml" "$out/app-c1-hermes-agent.yaml"
  cp "$tmp/gke.yaml" "$out/app-gke-hermes-agent.yaml"
fi
python3 -I - "$tmp/c1.yaml" "$tmp/gke.yaml" <<'PY'
import sys

import yaml


def docs(path):
    return [d for d in yaml.safe_load_all(open(path)) if d]


def kinds(objs, kind):
    return [d for d in objs if d.get("kind") == kind]


def expect(cond, msg):
    if cond:
        print("ok   " + msg)
    else:
        print("FAIL " + msg)
        sys.exit(1)


c1, gke = docs(sys.argv[1]), docs(sys.argv[2])
IMAGE = "docker.io/nousresearch/hermes-agent:v1.0.7@sha256:23c880e74ba785f7a6a39455a712bf2a1d4c798d63aa29034919a1464383c68f"
PRIVATE = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16"]

for label, objs, runtime, storage, env_from_custom, expected_replicas in (
    ("c1", c1, "", "local-path", False, 1),
    ("gke", gke, "gvisor", "standard-rwo", True, 0),
):
    deps = kinds(objs, "Deployment")
    expect(len(deps) == 1, f"{label}: one Deployment")
    dep, pod = deps[0], deps[0]["spec"]["template"]["spec"]
    expect(dep["spec"]["replicas"] == expected_replicas and dep["spec"]["strategy"]["type"] == "Recreate",
           f"{label}: Deployment is {expected_replicas} replica(s) with strategy Recreate")
    expect(pod.get("automountServiceAccountToken") is False, f"{label}: ServiceAccount token not mounted")
    expect(pod.get("runtimeClassName", "") == runtime, f"{label}: runtimeClassName is {runtime!r}")
    psc = pod["securityContext"]
    expect(psc["runAsNonRoot"] is True and psc["runAsUser"] == 10000 and psc["runAsGroup"] == 10000
           and psc["fsGroup"] == 10000 and psc["seccompProfile"]["type"] == "RuntimeDefault",
           f"{label}: pod runs non-root 10000 with RuntimeDefault seccomp")
    main = next(c for c in pod["containers"] if c["name"] == "hermes-agent")
    expect(main["image"] == IMAGE, f"{label}: main image is the pinned v1.0.7 digest")
    sc = main["securityContext"]
    expect(sc["allowPrivilegeEscalation"] is False and sc["readOnlyRootFilesystem"] is True
           and sc["capabilities"]["drop"] == ["ALL"], f"{label}: main container is PSS restricted with read-only rootfs")
    mounts = {m["name"]: m for m in main["volumeMounts"]}
    expect(mounts["data"]["mountPath"] == "/opt/data" and mounts["data"].get("subPath") == "hermes-home",
           f"{label}: /opt/data mounts subPath hermes-home")
    expect(mounts["run-tmpfs"]["mountPath"] == "/run" and mounts["tmp-tmpfs"]["mountPath"] == "/tmp",
           f"{label}: run-tmpfs and tmp-tmpfs mounts survive the overlay")
    vols = {v["name"]: v for v in pod["volumes"]}
    expect(vols["run-tmpfs"]["emptyDir"]["medium"] == "Memory" and vols["run-tmpfs"]["emptyDir"]["sizeLimit"] == "16Mi"
           and vols["tmp-tmpfs"]["emptyDir"]["sizeLimit"] == "64Mi",
           f"{label}: tmpfs volumes are 16Mi and 64Mi Memory emptyDirs")
    expect(vols["data"]["persistentVolumeClaim"]["claimName"] == "hermes-agent", f"{label}: data volume uses PVC hermes-agent")
    envfrom = [f.get("secretRef", {}).get("name") for f in main.get("envFrom") or []]
    if env_from_custom:
        expect("hermes-agent-secrets" in envfrom and "hermes-agent-env" in envfrom,
               f"{label}: extraEnvFrom injects hermes-agent-secrets")
    else:
        expect(envfrom == ["hermes-agent-env"], f"{label}: ExternalSecret target supplies hermes-agent-env")
    pvc = kinds(objs, "PersistentVolumeClaim")[0]
    expect(pvc["spec"]["storageClassName"] == storage and pvc["spec"]["accessModes"] == ["ReadWriteOnce"]
           and pvc["spec"]["resources"]["requests"]["storage"] == "10Gi",
           f"{label}: PVC is 10Gi RWO on {storage}")
    expect(pvc["metadata"]["annotations"]["helm.sh/resource-policy"] == "keep", f"{label}: PVC is kept on delete")
    pol = kinds(objs, "NetworkPolicy")[0]["spec"]
    expect("Ingress" in pol["policyTypes"] and "Egress" in pol["policyTypes"] and not pol.get("ingress"),
           f"{label}: NetworkPolicy denies all ingress")
    excepts = [e for rule in pol["egress"] for peer in rule.get("to", []) for e in (peer.get("ipBlock", {}).get("except") or [])]
    expect(all(c in excepts for c in PRIVATE) and "fc00::/7" in excepts,
           f"{label}: NetworkPolicy blockPrivateEgress keeps RFC1918, metadata and IPv6 ULA blocked")
    ns = kinds(objs, "Namespace")[0]
    expect(ns["metadata"]["labels"]["pod-security.kubernetes.io/enforce"] == "restricted",
           f"{label}: Namespace enforces PSS restricted")
    expect(not kinds(objs, "Service") and not kinds(objs, "Ingress") and not kinds(objs, "HTTPRoute"),
           f"{label}: no Service, Ingress or HTTPRoute")
    cm = kinds(objs, "ConfigMap")[0]["data"]["config.yaml"]
    cfg = yaml.safe_load(cm)
    expect(cfg["terminal"]["backend"] == "local" and cfg["terminal"]["ssh_sync_files"] is False
           and cfg["memory"]["provider"] == "" and cfg["database"]["journal_mode"] == "wal",
           f"{label}: seeded config keeps local backend, no ssh sync, built-in memory and WAL")

# c1-only objects: ExternalSecret, CronJob, no chart Secret; GKE: no ExternalSecret/CronJob.
es = kinds(c1, "ExternalSecret")
expect(len(es) == 1 and es[0]["metadata"]["name"] == "hermes-agent-env"
       and es[0]["spec"]["secretStoreRef"] == {"kind": "ClusterSecretStore", "name": "openbao"}
       and es[0]["spec"]["dataFrom"] == [{"extract": {"key": "c1/hermes-agent"}}],
       "c1: ExternalSecret reads ClusterSecretStore/openbao via extract c1/hermes-agent")
env_secrets = [s for s in kinds(c1, "Secret")
               if not (s.get("type") == "kubernetes.io/service-account-token"
                       and s["metadata"].get("name") == "hermes-c1-ops-token")]
expect(not env_secrets, "c1: no chart-managed env Secret alongside the ExternalSecret")
expect(len(kinds(c1, "CronJob")) == 1, "c1: one SQLite backup CronJob renders")
expect(not kinds(gke, "ExternalSecret") and not kinds(gke, "CronJob"),
       "gke: no ExternalSecret and no c1 backup CronJob")
gres = kinds(gke, "Deployment")[0]["spec"]["template"]["spec"]["containers"][0]["resources"]["requests"]
expect(gres.get("cpu") == "500m" and gres.get("memory") == "1Gi" and gres.get("ephemeral-storage") == "1Gi",
       "gke: Scenario A resource requests render verbatim")
PY
