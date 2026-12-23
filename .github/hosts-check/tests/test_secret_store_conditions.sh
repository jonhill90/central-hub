#!/usr/bin/env bash
# Which namespaces may read through c1's ClusterSecretStores (spec.conditions, 4-Model Audit row 19). Without conditions any
# namespace's ExternalSecret can name store `c1` or `openbao` and read every c1/* secret, a sandbox's or an agent's too.
#   1. Each ClusterSecretStore the secret-store app renders (store `c1`, and `openbao` with openbao.inCluster) has conditions
#      that name namespaces, and only by name (no namespaceSelector or namespaceRegexes, which a new namespace could match).
#   2. No store lets in `default`, `agent-boxes`, `sandbox` or `hub-agents` (loop-engine's live boxes, app spec 0046).
#   3. Every ExternalSecret the c1 apps render, on every root setting that changes which store they read (the root rendered
#      as on c1, with OpenBao on, with appSecretsStore openbao, and with every switch on), is in a namespace its store
#      allows. Each child is rendered with the Helm parameters its Application carries, as Argo CD renders it. An
#      ExternalSecret with no store (a generator only) is left out: conditions do not apply to it.
#   3b. The check in step 3 catches an ExternalSecret planted in agent-boxes on store openbao.
#   4. Every local chart with a store-backed ExternalSecret in its templates rendered one in step 3, so none escapes it.
#   5. The ExternalSecrets the roles k8s_identity and k8s_certs make with the store on are in namespaces store `openbao`
#      allows, and no other file under hosts/ansible makes one.
#   6. An empty list fails the render, and the role k8s_secrets has the same list as the chart (parity.txt).
# Needs helm and python3 with PyYAML.
set -euo pipefail
src=$(cd "$(dirname "$0")/../../.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

store=$src/hosts/kubernetes/home/c1/apps/secret-store
helm template secret-store "$store" --namespace external-secrets --set openbao.inCluster=true > "$t/stores.yaml"
helm template secret-store "$store" --namespace external-secrets > "$t/stores-c1.yaml"

# 1 and 2
if out=$(python3 -I - "$t/stores.yaml" "$t/stores-c1.yaml" <<'PY'
import sys, yaml
bad = []
for path, want in ((sys.argv[1], {"c1", "openbao"}), (sys.argv[2], {"c1"})):
    seen = set()
    for d in yaml.safe_load_all(open(path)):
        if not d or d.get("kind") != "ClusterSecretStore":
            continue
        name = d["metadata"]["name"]
        seen.add(name)
        conds = d["spec"].get("conditions") or []
        names = [n for c in conds for n in (c.get("namespaces") or [])]
        if not conds or not names:
            bad.append(f"{name}: no spec.conditions[*].namespaces")
        if any(set(c) - {"namespaces"} for c in conds):
            bad.append(f"{name}: a condition other than namespaces by name")
        for n in sorted({"default", "agent-boxes", "sandbox", "hub-agents"} & set(names)):
            bad.append(f"{name}: allows {n}")
    if seen != want:
        bad.append(f"{path}: stores {sorted(seen)}, want {sorted(want)}")
print("; ".join(bad))
sys.exit(1 if bad else 0)
PY
); then
  ok "1. every ClusterSecretStore names its namespaces in spec.conditions, by name only"
  ok "2. no store allows default, agent-boxes, sandbox or hub-agents"
else
  bad "1-2. $out"
fi

# 3, 3b (a planted ExternalSecret is caught) and 4: the apps as Argo CD renders them.
cat > "$t/apps.py" <<'PY'
import pathlib, re, subprocess, sys, yaml

top = pathlib.Path(sys.argv[1]) / "hosts/kubernetes/home/c1"
stores_file, inject = sys.argv[2], sys.argv[3:] == ["inject"]


def run(args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def docs(text):
    return [d for d in yaml.safe_load_all(text) if d]


allowed = {}
for d in docs(open(stores_file).read()):
    if d.get("kind") == "ClusterSecretStore":
        allowed[d["metadata"]["name"]] = {n for c in d["spec"]["conditions"] for n in c.get("namespaces") or []}

values = yaml.safe_load((top / "root/values.yaml").read_text())
switches = sorted({a["enabledBy"] for a in values["apps"].values() if a.get("enabledBy")})
on = [x for s in switches for x in ("--set", f"{s}=true")]
base = ["--set", "zone=example.com", "--set", "gatewayAddress=192.0.2.10"]
private = ["--set", "vpsEgressHost=vps.example.ts.net", "--set", "shareTarget=192.0.2.5:22", "--set", "notebookRunner=true"]
roots = {
    "c1": [],
    "openbao": ["--set", "openbaoInCluster=true"],
    "openbao-apps": ["--set", "openbaoInCluster=true", "--set", "appSecretsStore=openbao"],
    "all-on": on + private + ["--set", "openbaoInCluster=true", "--set", "appSecretsStore=openbao"],
    "all-on-c1": on + private + ["--set", "openbaoInCluster=true"],
}
# Parts a chart renders only after a switch of its own, which no root value sets yet: apps/lldap keeps confirmed false
# until dev rehearsal passes (D-0039 rule 6), so pass confirmed=true here to verify its OpenBao ExternalSecret against
# store openbao's namespace allowlist.
extra = {"lldap": [["--set", "confirmed=true"]]}

bad, count, rendered = [], 0, set()
for case, sets in roots.items():
    for app in docs(run(["helm", "template", "root", str(top / "root"), *base, *sets])):
        if app.get("kind") != "Application" or "source" not in app["spec"]:
            continue
        name, ns = app["metadata"]["name"], app["spec"]["destination"]["namespace"]
        helm = app["spec"]["source"].get("helm") or {}
        params = []
        for p in helm.get("parameters") or []:
            params += ["--set-string" if p.get("forceString") else "--set", f"{p['name']}={p['value']}"]
        for more in [[]] + extra.get(name, []):
            objs = docs(run(["helm", "template", helm.get("releaseName", name), str(top / "apps" / name),
                             "-n", ns, *params, *more]))
            if inject and case == "c1" and name == "alerts":
                objs.append({"kind": "ExternalSecret", "metadata": {"name": "planted", "namespace": "agent-boxes"},
                             "spec": {"secretStoreRef": {"kind": "ClusterSecretStore", "name": "openbao"}}})
            for d in objs:
                if d.get("kind") != "ExternalSecret":
                    continue
                spec, where = d["spec"], d["metadata"].get("namespace") or ns
                refs = [spec.get("secretStoreRef")] + [(f.get("sourceRef") or {}).get("storeRef")
                                                       for f in spec.get("dataFrom") or []]
                refs = [r for r in refs if r and r.get("kind", "SecretStore") == "ClusterSecretStore"]
                for r in refs:
                    count += 1
                    rendered.add(name)
                    if where not in allowed.get(r["name"], set()):
                        bad.append(f"{case}: {name}: ExternalSecret {where}/{d['metadata']['name']} reads store "
                                   f"{r['name']}, which does not allow namespace {where}")

# 4: every local chart whose templates name a store must have rendered a store-backed ExternalSecret above.
for name, app in values["apps"].items():
    if not app.get("local"):
        continue
    text = "".join(p.read_text() for p in (top / "apps" / name / "templates").rglob("*") if p.is_file())
    if re.search(r"secretStoreRef|storeRef", text) and name not in rendered:
        bad.append(f"{name}: its templates name a store but no case rendered a store-backed ExternalSecret; add one")
for b in bad:
    print(b)
print(f"{count} store-backed ExternalSecrets in {len(rendered)} apps")
sys.exit(1 if bad else 0)
PY
if out=$(python3 -I "$t/apps.py" "$src" "$t/stores.yaml" 2>&1); then
  ok "3. every ExternalSecret the c1 apps render is in a namespace its store allows ($(tail -n1 <<< "$out"))"
  ok "4. every local chart that names a store rendered a store-backed ExternalSecret"
else
  bad "3-4. $out"
fi
if out=$(python3 -I "$t/apps.py" "$src" "$t/stores.yaml" inject 2>&1); then
  bad "3b. an ExternalSecret in agent-boxes on store openbao passed step 3"
elif grep -q 'alerts: ExternalSecret agent-boxes/planted reads store openbao' <<< "$out"; then
  ok "3b. step 3 catches an ExternalSecret in a namespace no store allows"
else
  bad "3b. step 3 failed for another reason: $out"
fi

# 5. The roles' ExternalSecrets: k8s_identity's (tasks/external-secret.yml, included from tasks/secrets.yml) and k8s_certs's.
if out=$(python3 -I - "$src" "$t/stores.yaml" <<'PY'
import pathlib, re, subprocess, sys, yaml
src, roles = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[1]) / "hosts/ansible/roles"
allowed = {n for d in yaml.safe_load_all(open(sys.argv[2])) if d and d.get("kind") == "ClusterSecretStore"
           and d["metadata"]["name"] == "openbao" for c in d["spec"]["conditions"] for n in c.get("namespaces") or []}
bad = []
known = {"hosts/ansible/roles/k8s_identity/tasks/external-secret.yml", "hosts/ansible/roles/k8s_certs/tasks/issue.yml"}
makers = set(subprocess.run(["git", "-C", str(src), "grep", "-l", "kind: ExternalSecret", "--", "hosts/ansible"],
                            capture_output=True, text=True).stdout.split())
if makers != known:
    bad.append(f"files under hosts/ansible that make an ExternalSecret: {sorted(makers)}, this test knows {sorted(known)}")
for f in known:
    if "secretStoreRef: {kind: ClusterSecretStore, name: openbao}" not in (src / f).read_text():
        bad.append(f"{f}: its ExternalSecret no longer names store openbao as this test expects")


def resolve(text, defaults):
    m = re.fullmatch(r"\{\{\s*(\w+)\s*\}\}", text.strip())
    return defaults[m.group(1)] if m else text


ident = yaml.safe_load((roles / "k8s_identity/defaults/main.yml").read_text())
want = {}
for task in yaml.safe_load((roles / "k8s_identity/tasks/secrets.yml").read_text()):
    if task.get("ansible.builtin.include_tasks") != "external-secret.yml":
        continue
    for item in task.get("loop") or [task.get("vars") or {}]:
        want[resolve(item["__namespace"], ident)] = "k8s_identity"
certs = yaml.safe_load((roles / "k8s_certs/defaults/main.yml").read_text())
want[certs["k8s_certs_namespace"]] = "k8s_certs"
for ns, role in sorted(want.items()):
    if ns not in allowed:
        bad.append(f"{role} makes an ExternalSecret on store openbao in {ns}, which the store does not allow")
print(" ".join(sorted(want)) if not bad else "; ".join(bad))
sys.exit(1 if bad else 0)
PY
); then
  ok "5. the roles' ExternalSecrets are in namespaces store openbao allows ($out)"
else
  bad "5. $out"
fi

# 6. An empty list fails the render; the role and the chart agree.
if helm template secret-store "$store" --namespace external-secrets --set storeNamespaces=null > /dev/null 2>&1 ||
   helm template secret-store "$store" --namespace external-secrets --set openbao.inCluster=true \
     --set openbao.namespaces=null > /dev/null 2>&1; then
  bad "6. the chart rendered a store with no namespaces"
else
  ok "6. the chart refuses a store with no namespaces"
fi
if python3 -I - "$src" <<'PY'
import sys, yaml
src = sys.argv[1]
chart = yaml.safe_load(open(f"{src}/hosts/kubernetes/home/c1/apps/secret-store/values.yaml"))["storeNamespaces"]
role = yaml.safe_load(open(f"{src}/hosts/ansible/roles/k8s_secrets/defaults/main.yml"))["k8s_secrets_store_namespaces"]
sys.exit(0 if chart == role else 1)
PY
then
  ok "6. role k8s_secrets has the chart's list for store c1"
else
  bad "6. role k8s_secrets (k8s_secrets_store_namespaces) and the chart (storeNamespaces) differ"
fi

exit $fail
