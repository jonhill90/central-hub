#!/usr/bin/env bash
# The fact graph's delivery on c1 (spec 0013-c1-facts-graph-postgres-and-delivery, Track B): app facts-db and the two client
# charts, hub-mcp and central-hub-app, rendered with every new flag off and on.
# Off (each flag set false): no facts-db Application or project namespace, nothing but the namespace and ServiceAccount in
# facts-db (and with confirmed but load.enabled false, no load Job, its token or its egress; with refresh.enabled false, no
# refresh CronJob; with loopSchema.enabled false, not one object differs from the chart without it),
# and in either client no HUB_MCP_GRAPH_DSN, HUB_FACTS_DSN, HUB_MCP_GRAPH_DB, HUB_FACTS_DB or PGPASSFILE, no egress to 5432
# and no facts-db Certificate or ExternalSecret. On (the live values, load Job, refresh CronJob and loop-schema Job included):
# the exact objects, and invalid combinations refused. With loopSchema.enabled, the loop-schema Job, its SQL and its 5432-only
# egress, and files/loop-schema.sql run twice on a throwaway PostgreSQL 16 when one is installed, and twice over a database
# with rows that older files c1 ran (ab62723d's, kept as loop-schema-ab62723d.sql, and c9108442's, kept as
# loop-schema-c9108442.sql) made, and over one the file c1 runs now (8bd7171e's, kept as loop-schema-8bd7171e.sql) made,
# as the roll to 1fbb0fb7 (web_feed, chat room columns, Spec 0082 synergy tables) does. loopApp off (the default)
# renders byte for byte what the live values did before it; on adds loop_app's TLS lines, its password property and
# files/loop-app.sql to the loop-schema Job's one run, and on PostgreSQL 16 loop_app gets exactly facts_loader's grants on
# schema loop (behind the same triggers) and nothing on schema public. The owner alone gets in on the socket by peer, the way
# c1-backup-volumes.sh dumps it; that dump, taken on the live pg_hba.conf with no password, restores whole into a fresh one.
# Usage: test_facts_db_charts.sh [dir]   writes the "on" renders into dir (run.sh passes its rendered folder, so kubeconform
# checks them too); a temp folder otherwise.
set -euo pipefail
top=$(cd "$(dirname "$0")/../../.." && pwd)
c1=$top/hosts/kubernetes/home/c1
out=${1:-$(mktemp -d)}
mkdir -p "$out"
tmp=$(mktemp -d)
pgdata=
cleanup() {
  if [[ -n $pgdata ]]; then pg_ctl -D "$pgdata" -m immediate stop > /dev/null 2>&1 || true; fi
  rm -rf "$tmp"
}
trap cleanup EXIT
root=(--set zone=example.com --set gatewayAddress=192.0.2.10)
hmon=(--set auth.confirmed=true --set auth.issuer=https://sso.example.com/realms/lab
  --set source.commit=0123456789abcdef0123456789abcdef01234567 --set feed.notebookRepo=https://example.invalid/notebook.git)
facts=(--set factsDb.enabled=true --set factsDb.confirmed=true)
factsoff=(--set factsDb.enabled=false --set factsDb.confirmed=false)
# loop control is on in the live values (test_loop_engine_chart.sh); the "off" client renders set it off too.
loopoff=(--set loopControl.enabled=false --set loopControl.confirmed=false)

helm template root "$c1/root" "${root[@]}" --set factsDbEnabled=false > "$tmp/root-off.yaml"
helm template root "$c1/root" "${root[@]}" > "$out/root-c1-facts-db.yaml"
noloop=(--set loopSchema.enabled=false)
helm template facts-db "$c1/apps/facts-db" --namespace facts-db --set confirmed=false --set load.enabled=false \
  --set refresh.enabled=false "${noloop[@]}" > "$tmp/db-off.yaml"
helm template facts-db "$c1/apps/facts-db" --namespace facts-db --set load.enabled=false --set refresh.enabled=false \
  "${noloop[@]}" > "$out/app-c1-facts-db-on.yaml"
load=(--set load.enabled=true --set load.notebookRepo=https://example.invalid/notebook.git --set load.file=graph/facts.sql)
noref=(--set refresh.enabled=false)
helm template facts-db "$c1/apps/facts-db" --namespace facts-db --set confirmed=true "${load[@]}" "${noref[@]}" "${noloop[@]}" \
  > "$out/app-c1-facts-db-load.yaml"
helm template facts-db "$c1/apps/facts-db" --namespace facts-db --set confirmed=true "${load[@]}" "${noloop[@]}" \
  --set refresh.script=tools/export.py > "$out/app-c1-facts-db-refresh.yaml"
helm template facts-db "$c1/apps/facts-db" --namespace facts-db --set confirmed=true "${load[@]}" "${noloop[@]}" \
  --set refresh.script=tools/export.py --set refresh.docsRepo= > "$out/app-c1-facts-db-refresh-nodocs.yaml"
# The live values: the load Job, the refresh CronJob and the loop-schema Job on, at the notebook's export and exporter.
helm template facts-db "$c1/apps/facts-db" --namespace facts-db > "$out/app-c1-facts-db-live.yaml"
helm template facts-db "$c1/apps/facts-db" --namespace facts-db "${noloop[@]}" > "$tmp/db-loop-off.yaml"
helm template facts-db "$c1/apps/facts-db" --namespace facts-db --set loopSchema.enabled=true > "$out/app-c1-facts-db-loop.yaml"
helm template facts-db "$c1/apps/facts-db" --namespace facts-db --set loopApp.enabled=false > "$tmp/db-loop-app-off.yaml"
helm template facts-db "$c1/apps/facts-db" --namespace facts-db --set loopApp.enabled=true > "$out/app-c1-facts-db-loop-app.yaml"
cmp "$tmp/db-loop-app-off.yaml" "$out/app-c1-facts-db-live.yaml"
# The chart with every loopSchema piece cut out (its template, and each block under the switch in app.yaml and _helpers.tpl):
# the loopSchema false render must be this one, byte for byte, so loopSchema false adds or changes nothing.
cp -R "$c1/apps/facts-db" "$tmp/facts-db-noloop"
rm "$tmp/facts-db-noloop/templates/loop-schema.yaml"
python3 -I - "$tmp/facts-db-noloop/templates" <<'EOF'
import pathlib
import re
import sys

block = re.compile(r'\{\{- if (\$loop|and \(kindIs "bool" \$v\.loopSchema\.enabled\) \$v\.loopSchema\.enabled) \}\}.*?\{\{- end \}\}\n', re.S)
cut = 0
for f in pathlib.Path(sys.argv[1]).iterdir():
    text, n = block.subn("", f.read_text())
    cut += n
    left = [x for x in re.findall(r"\{\{.*?\}\}", text) if ("$loop" in x or "loopSchema" in x) and "$loop :=" not in x]
    assert not left, (f, left)
    f.write_text(text)
assert cut == 3, cut  # pg_hba.conf's owner lines, the pod template's checksum, the database's ingress from the Job
EOF
helm template facts-db "$tmp/facts-db-noloop" --namespace facts-db > "$tmp/db-noloop.yaml"
cmp "$tmp/db-noloop.yaml" "$tmp/db-loop-off.yaml"
helm template hub-mcp "$c1/apps/hub-mcp" --namespace hub-mcp --set auth.confirmed=false > "$tmp/hm-default.yaml"
helm template hub-mcp "$c1/apps/hub-mcp" --namespace hub-mcp "${hmon[@]}" "${factsoff[@]}" "${loopoff[@]}" > "$tmp/hm-off.yaml"
helm template hub-mcp "$c1/apps/hub-mcp" --namespace hub-mcp "${hmon[@]}" "${facts[@]}" > "$out/app-c1-hub-mcp-facts-db.yaml"
# The live values with only the issuer the root passes: the same as the "on" render but for the commit and notebook URL.
helm template hub-mcp "$c1/apps/hub-mcp" --namespace hub-mcp --set auth.issuer=https://sso.example.com/realms/lab > "$tmp/hm-live.yaml"
helm template hub-mcp "$c1/apps/hub-mcp" --namespace hub-mcp "${hmon[@]}" --set factsDb.confirmed=false > "$tmp/hm-unconfirmed.yaml"
helm template hub-mcp "$c1/apps/hub-mcp" --namespace hub-mcp "${hmon[@]}" "${factsoff[@]}" --set feed.graphFile=graph/facts.sqlite \
  > "$tmp/hm-file.yaml"
helm template central-hub-app "$c1/apps/central-hub-app" --namespace central-hub-app "${factsoff[@]}" "${loopoff[@]}" > "$tmp/app-off.yaml"
helm template central-hub-app "$c1/apps/central-hub-app" --namespace central-hub-app > "$out/app-c1-central-hub-app-facts-db.yaml"
helm template central-hub-app "$c1/apps/central-hub-app" --namespace central-hub-app --set factsDb.confirmed=false \
  > "$tmp/app-unconfirmed.yaml"
helm template central-hub-app "$c1/apps/central-hub-app" --namespace central-hub-app "${factsoff[@]}" \
  --set feed.factsFile=graph/facts.sqlite > "$tmp/app-file.yaml"

python3 -I - "$tmp" "$out" "$c1" <<'EOF'
import pathlib
import re
import sys

import yaml

tmp, out, c1 = (pathlib.Path(p) for p in sys.argv[1:4])


def docs(path):
    return [d for d in yaml.safe_load_all(path.read_text()) if d]


def kinds(ds, kind):
    return [d for d in ds if d["kind"] == kind]


def one(ds, kind):
    found = kinds(ds, kind)
    if kind in ("Deployment", "NetworkPolicy"):
        found = [d for d in found if d["metadata"].get("labels", {}).get("app.kubernetes.io/component") != "live-screen"]
    if kind == "NetworkPolicy":
        # The namespace default-deny policy grants no client egress.
        found = [d for d in found if d["metadata"]["name"] != "central-hub-app-default-deny"]
    assert len(found) == 1, (kind, len(found))
    return found[0]


def env(ds, container):
    pod = one(ds, "Deployment")["spec"]["template"]["spec"]
    return {e["name"]: e.get("value") for c in pod["containers"] if c["name"] == container for e in c.get("env", [])}


NEW_ENV = {"HUB_MCP_GRAPH_DSN", "HUB_FACTS_DSN", "HUB_MCP_GRAPH_DB", "HUB_FACTS_DB", "PGPASSFILE"}


def egress_ports(ds):
    return [p["port"] for r in one(ds, "NetworkPolicy")["spec"]["egress"] for p in r.get("ports", [])]


# Off: the root makes no facts-db Application or project namespace.
rootoff = docs(tmp / "root-off.yaml")
assert not [d for d in rootoff if d["kind"] == "Application" and d["metadata"]["name"] == "facts-db"]
assert "facts-db" not in {x["namespace"] for x in one(rootoff, "AppProject")["spec"]["destinations"]}
rooton = docs(out / "root-c1-facts-db.yaml")
app = [d for d in rooton if d["kind"] == "Application" and d["metadata"]["name"] == "facts-db"]
assert len(app) == 1 and app[0]["spec"]["destination"]["namespace"] == "facts-db", app
assert app[0]["spec"]["source"]["path"] == "hosts/kubernetes/home/c1/apps/facts-db", app
assert "facts-db" in {x["namespace"] for x in one(rooton, "AppProject")["spec"]["destinations"]}

# Off: facts-db itself renders its namespace and ServiceAccount only.
assert sorted(d["kind"] for d in docs(tmp / "db-off.yaml")) == ["Namespace", "ServiceAccount"]

# Off: no client pod gets a graph variable, egress to 5432 or a facts-db object.
for name, container in (("hm-default", "hub-mcp"), ("hm-off", "hub-mcp"), ("app-off", "app")):
    ds = docs(tmp / f"{name}.yaml")
    text = (tmp / f"{name}.yaml").read_text()
    assert "facts-db" not in text and "5432" not in text, name
    if kinds(ds, "Deployment"):
        assert not NEW_ENV & set(env(ds, container)), name
        assert 5432 not in egress_ports(ds), name

# On: facts-db.
db = docs(out / "app-c1-facts-db-on.yaml")
sts = one(db, "StatefulSet")
pod = sts["spec"]["template"]["spec"]
hill90 = yaml.safe_load((c1 / "apps/hill90-app/values.yaml").read_text())["postgres"]["image"]
(pg,) = pod["containers"]
assert pg["image"] == hill90 and "/postgres:16.10-bookworm@sha256:" in hill90, pg["image"]
assert pod["securityContext"]["runAsNonRoot"] is True and pod["automountServiceAccountToken"] is False
assert pg["securityContext"]["allowPrivilegeEscalation"] is False and pg["securityContext"]["capabilities"] == {"drop": ["ALL"]}
assert pg["resources"] == {"requests": {"cpu": "50m", "memory": "128Mi"}, "limits": {"memory": "512Mi"}}, pg["resources"]
penv = {e["name"]: e["value"] for e in pg["env"]}
assert penv["POSTGRES_INITDB_ARGS"] == "--locale=C --encoding=UTF8" and penv["POSTGRES_DB"] == "facts", penv
assert "POSTGRES_PASSWORD" not in penv and penv["POSTGRES_PASSWORD_FILE"].startswith("/var/run/facts-db/credentials/")
# c1-backup-volumes.sh dumps every container named postgres with pg_dumpall -U "$POSTGRES_USER" in that container: the owner.
assert pg["name"] == "postgres" and penv["POSTGRES_USER"] == "postgres", penv
assert pod["securityContext"]["runAsUser"] == 999, pod["securityContext"]  # the image's OS user postgres, so peer maps it
assert "ssl=on" in pg["args"], pg["args"]
(claim,) = sts["spec"]["volumeClaimTemplates"]
assert claim["spec"]["storageClassName"] == "local-path" and claim["spec"]["resources"]["requests"]["storage"] == "1Gi"
svc = one(db, "Service")["spec"]
assert svc["type"] == "ClusterIP" and [p["port"] for p in svc["ports"]] == [5432] and "nodePort" not in svc["ports"][0]
for kind in ("HTTPRoute", "Ingress", "TLSRoute"):
    assert not kinds(db, kind), kind
es = one(db, "ExternalSecret")["spec"]
assert {(x["remoteRef"]["key"], x["remoteRef"]["property"]) for x in es["data"]} == {
    ("c1/facts-db", "owner-password"), ("c1/facts-db", "loader-password"), ("c1/facts-db", "reader-password")}, es
cert = one(db, "Certificate")["spec"]
assert cert["issuerRef"] == {"name": "lab-ca", "kind": "ClusterIssuer"} and "facts-db.facts-db.svc" in cert["dnsNames"], cert
cm = one(db, "ConfigMap")["data"]
for line in ("REVOKE CONNECT, TEMPORARY ON DATABASE :\"DBNAME\" FROM PUBLIC;", "REVOKE ALL ON SCHEMA public FROM PUBLIC;",
             "GRANT CONNECT ON DATABASE :\"DBNAME\" TO facts_loader, facts_reader;",
             "GRANT USAGE ON SCHEMA public TO facts_loader, facts_reader;",
             "ALTER ROLE facts_reader SET default_transaction_read_only = on;",
             "ALTER ROLE facts_reader SET statement_timeout = '5s';",
             "GRANT SELECT ON public.entities, public.evidence, public.facts TO facts_reader;"):
    assert line in cm["init.sql"].splitlines(), line
grants = [x for x in cm["init.sql"].splitlines() if x.startswith("GRANT") and "facts_reader" in x]
assert len(grants) == 3, grants  # CONNECT, USAGE, SELECT and nothing else
hba = [x.split() for x in cm["pg_hba.conf"].splitlines() if x.strip()]
# The socket: the owner by peer (the nightly dump), before every other role with a password; the network: TLS and a password.
assert hba[:2] == [["local", "all", "postgres", "peer"], ["local", "all", "all", "scram-sha-256"]], hba
assert all(r[:3] == ["hostssl", "facts", "facts_loader,facts_reader"] and r[-1] == "scram-sha-256" for r in hba[2:]), hba
pol = one(db, "NetworkPolicy")["spec"]
assert pol["podSelector"] == {} and pol["policyTypes"] == ["Ingress", "Egress"], pol
(rule,) = pol["ingress"]
assert rule["ports"] == [{"protocol": "TCP", "port": 5432}], rule
assert rule["from"] == [
    {"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "hub-mcp"}},
     "podSelector": {"matchLabels": {"app.kubernetes.io/name": "hub-mcp"}}},
    {"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "central-hub-app"}},
     "podSelector": {"matchLabels": {"app.kubernetes.io/name": "central-hub-app"}}},
    # loop-engine's checkpoints (schema loop, as facts_loader), since the owner's go of 2026-12-03.
    {"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "loop-engine"}},
     "podSelector": {"matchLabels": {"app.kubernetes.io/name": "loop-engine"}}},
    {"podSelector": {"matchLabels": {"app.kubernetes.io/name": "facts-db-load"}}},
], rule["from"]
(dns,) = pol["egress"]
assert {p["port"] for p in dns["ports"]} == {53}, dns
assert not kinds(db, "Job") and not kinds(db, "CronJob") and "c1/hub-feed" not in (out / "app-c1-facts-db-on.yaml").read_text()

# On, with load.enabled and refresh.enabled false: the Job (static LOAD_FILE), its token and its egress, and nothing else changes.
ld = docs(out / "app-c1-facts-db-load.yaml")
assert sorted(d["kind"] for d in ld) == sorted([d["kind"] for d in db] + ["ExternalSecret", "Job", "NetworkPolicy"])
job = one(ld, "Job")
assert job["metadata"]["annotations"]["argocd.argoproj.io/hook"] == "Sync", job["metadata"]
jpod = job["spec"]["template"]["spec"]
assert job["spec"]["template"]["metadata"]["labels"] == {"app.kubernetes.io/name": "facts-db-load"}
assert [c["name"] for c in jpod["initContainers"]] == ["clone"]
(lclone,) = jpod["initContainers"]
assert {e["name"]: e["value"] for e in lclone["env"]} == {
    "REPO_URL": "https://example.invalid/notebook.git", "LOAD_FILE": "graph/facts.sql"}, lclone["env"]
assert "DOCS_REPO" not in lclone["args"][0] and "facts-live.sql" not in lclone["args"][0]
(loader,) = jpod["containers"]
assert loader["image"] == hill90 and 'exec psql -X --single-transaction -v ON_ERROR_STOP=1 -d "$LOAD_DSN" -f "/notebook/repo/$LOAD_FILE"' in loader["args"][0], loader
lenv = {e["name"]: e["value"] for e in loader["env"]}
assert lenv["LOAD_DSN"] == ("host=facts-db.facts-db.svc port=5432 dbname=facts user=facts_loader sslmode=verify-full"
                            " sslrootcert=/var/run/facts-db/tls/ca.crt"), lenv
assert lenv["LOAD_FILE"] == "graph/facts.sql", lenv
jvols = {v["name"]: v for v in jpod["volumes"]}
assert jvols["loader"]["secret"]["items"] == [{"key": "loader-password", "path": "loader-password"}], jvols["loader"]
assert jvols["ca"]["secret"]["items"] == [{"key": "ca.crt", "path": "ca.crt"}], jvols["ca"]
(tok,) = [d for d in kinds(ld, "ExternalSecret") if d["metadata"]["name"] == "facts-db-feed-token"]
assert tok["spec"]["data"] == [{"secretKey": "notebook-token", "remoteRef": {"key": "c1/hub-feed", "property": "notebook-token"}}]
(lpol,) = [d["spec"] for d in kinds(ld, "NetworkPolicy") if d["metadata"]["name"] == "facts-db-load"]
assert lpol["podSelector"] == {"matchLabels": {"app.kubernetes.io/name": "facts-db-load"}} and lpol["policyTypes"] == ["Egress"]
assert [p["port"] for r in lpol["egress"] for p in r["ports"]] == [5432, 443], lpol
assert "ingress" not in lpol

assert not kinds(ld, "CronJob")


# On, with refresh.enabled: the CronJob plus Job/facts-db-load sharing the exact same live-export pod spec (under the load
# Job's label, so its token and egress are the load Job's), so Argo CD syncs never wipe docs/ facts with static LOAD_FILE.
def refresh(path, script, repo, docs_repo):
    rf = docs(path)
    cj = one(rf, "CronJob")
    assert cj["metadata"]["name"] == "facts-db-refresh", cj["metadata"]
    spec = cj["spec"]
    assert spec["schedule"] == "15 */6 * * *" and spec["concurrencyPolicy"] == "Forbid", spec
    assert (spec["startingDeadlineSeconds"], spec["successfulJobsHistoryLimit"], spec["failedJobsHistoryLimit"]) == (600, 2, 2)
    tpl = spec["jobTemplate"]["spec"]["template"]
    assert tpl["metadata"]["labels"] == {"app.kubernetes.io/name": "facts-db-load"}, tpl["metadata"]
    pod = tpl["spec"]
    (ljob,) = [d for d in kinds(rf, "Job") if d["metadata"]["name"] == "facts-db-load"]
    assert ljob["metadata"]["annotations"]["argocd.argoproj.io/hook"] == "Sync", ljob["metadata"]
    assert ljob["spec"]["template"]["metadata"]["labels"] == {"app.kubernetes.io/name": "facts-db-load"}
    assert ljob["spec"]["template"]["spec"] == pod
    assert "LOAD_FILE" not in yaml.safe_dump(ljob) and "facts-graph.sql" not in yaml.safe_dump(ljob)
    assert pod["automountServiceAccountToken"] is False and pod["restartPolicy"] == "Never"
    assert pod["securityContext"] == {"runAsNonRoot": True, "runAsUser": 999, "runAsGroup": 999, "fsGroup": 999,
                                      "seccompProfile": {"type": "RuntimeDefault"}}, pod["securityContext"]
    assert [c["name"] for c in pod["initContainers"]] == ["clone", "export"]
    assert [c["name"] for c in pod["containers"]] == ["load"]
    for c in pod["initContainers"] + pod["containers"]:
        assert c["securityContext"] == {"allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True,
                                        "capabilities": {"drop": ["ALL"]}}, c["name"]
    clone, export = pod["initContainers"]
    (load,) = pod["containers"]
    assert clone["image"] == lv["gitImage"], clone["image"]
    assert export["image"] == hmv["image"] and "/python:3.12.12-slim-bookworm@sha256:" in export["image"], export["image"]
    assert load["image"] == hill90, load["image"]
    want_clone_env = {"REPO_URL": repo, "EXPORT_SCRIPT": script}
    if docs_repo:
        want_clone_env["DOCS_REPO"] = docs_repo
    assert {e["name"]: e["value"] for e in clone["env"]} == want_clone_env, clone["env"]
    clone_script = clone["args"][0]
    assert 'git clone --quiet --depth 1 --branch main "$REPO_URL" /notebook/repo' in clone_script
    assert "rev-parse HEAD > /notebook/head.sha" in clone_script
    assert "export GIT_CONFIG_COUNT=2" in clone_script
    assert 'export GIT_CONFIG_KEY_0="http.${REPO_URL}.extraHeader"' in clone_script
    assert "export GIT_CONFIG_KEY_1=http.followRedirects" in clone_script
    assert "export GIT_CONFIG_VALUE_1=false" in clone_script
    if docs_repo:
        assert "rm -rf /notebook/central-hub" in clone_script
        assert ('git clone --quiet --depth 1 --filter=blob:none --sparse --branch main "$DOCS_REPO" /notebook/central-hub'
                in clone_script)
        assert "git -C /notebook/central-hub sparse-checkout set docs" in clone_script
        assert "test -d /notebook/central-hub/docs" in clone_script
        # docsRepo is cloned and checked out before reading notebook-token or exporting GIT_CONFIG_COUNT.
        assert clone_script.index("sparse-checkout set docs") < clone_script.index("notebook-token")
        assert clone_script.index("sparse-checkout set docs") < clone_script.index("GIT_CONFIG_COUNT=2")
    else:
        assert "DOCS_REPO" not in clone_script and "central-hub" not in clone_script and "sparse-checkout" not in clone_script
    # The token is read from its file and reaches git only through GIT_CONFIG_VALUE_0: no other line names it, nothing echoes.
    script_lines = clone_script.splitlines()
    assert [x for x in script_lines if "$tok" in x] == [
        "GIT_CONFIG_VALUE_0=\"AUTHORIZATION: basic $(printf 'x-access-token:%s' \"$tok\" | base64 | tr -d '\\n')\""], script_lines
    assert [x for x in script_lines if "tok=" in x] == [
        "tok=$(cat /var/run/facts-db/feed-token/notebook-token)"], script_lines
    for c in pod["initContainers"] + pod["containers"]:
        assert not {"echo", "set -x", "set -eux", "printenv", "env"} & set(c["args"][0].split()), c["name"]
        assert c["command"] == ["/bin/sh", "-c"] and len(c["args"]) == 1, c["name"]
        assert "valueFrom" not in str(c["env"]) and "envFrom" not in c, c["name"]
        assert "token" not in str(c["env"]) and "GIT_CONFIG" not in str(c["env"]), c["name"]
        mounts = {m["name"] for m in c["volumeMounts"]}
        assert ("feed-token" in mounts) == (c["name"] == "clone") and ("loader" in mounts) == (c["name"] == "load"), c["name"]
        assert ("notebook-token" in c["args"][0]) == (c["name"] == "clone"), c["name"]
    assert {e["name"]: e["value"] for e in export["env"]}["EXPORT_SCRIPT"] == script, export["env"]
    if docs_repo:
        want_export = ('python3 -I -B "/notebook/repo/$EXPORT_SCRIPT" dump --notebook-sha "$(cat /notebook/head.sha)"'
                       " --docs-dir /notebook/central-hub/docs > /notebook/facts-live.sql")
    else:
        want_export = ('python3 -I -B "/notebook/repo/$EXPORT_SCRIPT" dump --notebook-sha "$(cat /notebook/head.sha)"'
                       " > /notebook/facts-live.sql")
        assert "--docs-dir" not in export["args"][0] and "central-hub" not in export["args"][0], export["args"]
    assert want_export in export["args"][0], export["args"]
    assert "test -s /notebook/facts-live.sql" in export["args"][0]
    assert not [m for m in export["volumeMounts"] if m["name"] in ("feed-token", "loader")], export["volumeMounts"]
    assert ("exec psql -X --single-transaction -v ON_ERROR_STOP=1 -d \"$LOAD_DSN\" -f /notebook/facts-live.sql"
            in load["args"][0]), load["args"]
    assert {e["name"]: e["value"] for e in load["env"]} == {"LOAD_DSN": lenv["LOAD_DSN"]}, load["env"]
    assert {v["name"]: v for v in pod["volumes"]} == jvols, pod["volumes"]
    return rf


lv = yaml.safe_load((c1 / "apps/facts-db/values.yaml").read_text())["load"]
rv = yaml.safe_load((c1 / "apps/facts-db/values.yaml").read_text())["refresh"]
hmv = yaml.safe_load((c1 / "apps/hub-mcp/values.yaml").read_text())
rf = refresh(out / "app-c1-facts-db-refresh.yaml", "tools/export.py", "https://example.invalid/notebook.git", rv["docsRepo"])
assert sorted((d["kind"], d["metadata"]["name"]) for d in rf) == sorted(
    [(d["kind"], d["metadata"]["name"]) for d in ld] + [("CronJob", "facts-db-refresh")])
rf_nodocs = refresh(out / "app-c1-facts-db-refresh-nodocs.yaml", "tools/export.py", "https://example.invalid/notebook.git", "")
assert sorted((d["kind"], d["metadata"]["name"]) for d in rf_nodocs) == sorted(
    (d["kind"], d["metadata"]["name"]) for d in rf)

# The live values with loopSchema set false: the load Job and the refresh CronJob both run the live exporter (with docsRepo),
# so Argo CD syncs and scheduled refreshes load the exact same /notebook/facts-live.sql.
live = docs(tmp / "db-loop-off.yaml")
assert sorted((d["kind"], d["metadata"]["name"]) for d in live) == sorted((d["kind"], d["metadata"]["name"]) for d in rf)
assert rv == {"enabled": True, "schedule": "15 */6 * * *", "script": "99-meta/tools/vocabulary/facts_export.py",
              "docsRepo": "https://github.com/jonhill90/central-hub.git",
              "pythonImage": hmv["image"]}, rv
refresh(tmp / "db-loop-off.yaml", rv["script"], lv["notebookRepo"], rv["docsRepo"])
assert lv["enabled"] is True and lv["notebookRepo"] == "https://github.com/jonhill90/agent-notebook.git", lv
assert lv["file"] == "04-resources/04a-assets/04ad-data/facts-graph.sql", lv
ljob = one(live, "Job")["spec"]["template"]["spec"]
assert [c["name"] for c in ljob["initContainers"]] == ["clone", "export"]
clone, export = ljob["initContainers"]
assert {e["name"]: e["value"] for e in clone["env"]} == {
    "REPO_URL": lv["notebookRepo"], "EXPORT_SCRIPT": rv["script"], "DOCS_REPO": rv["docsRepo"]}, clone["env"]
assert "--docs-dir /notebook/central-hub/docs > /notebook/facts-live.sql" in export["args"][0]
assert {e["name"]: e["value"] for e in ljob["containers"][0]["env"]} == {"LOAD_DSN": lenv["LOAD_DSN"]}
assert "-f /notebook/facts-live.sql" in ljob["containers"][0]["args"][0]

# loopSchema off: no loop-schema object, owner hba line or checksum.
offtext = (tmp / "db-loop-off.yaml").read_text()
assert "loop-schema" not in offtext and "postgres  0.0.0.0/0" not in offtext and "checksum/" not in offtext

# loopSchema on (the live values): the off render plus the ConfigMap, Job and NetworkPolicy; pg_hba.conf lets the owner in
# over TLS, the database admits the Job's pods, and its pod template carries pg_hba.conf's checksum so it restarts to read it.
sv = yaml.safe_load((c1 / "apps/facts-db/values.yaml").read_text())["loopSchema"]
assert sv == {"enabled": True}, sv
assert (out / "app-c1-facts-db-loop.yaml").read_text() == (out / "app-c1-facts-db-live.yaml").read_text()
lp = docs(out / "app-c1-facts-db-loop.yaml")
LOOP = [("ConfigMap", "facts-db-loop-schema"), ("Job", "facts-db-loop-schema"), ("NetworkPolicy", "facts-db-loop-schema")]
assert sorted((d["kind"], d["metadata"]["name"]) for d in lp) == sorted(
    [(d["kind"], d["metadata"]["name"]) for d in live] + LOOP)
sql = (c1 / "apps/facts-db/files/loop-schema.sql").read_text()
(lcm,) = [d for d in kinds(lp, "ConfigMap") if d["metadata"]["name"] == "facts-db-loop-schema"]
assert lcm["data"] == {"loop-schema.sql": sql}
# It only adds, and nothing touches schema public. The only ALTERs are of a loop table: ADD COLUMN IF NOT EXISTS, or a CHECK
# constraint dropped IF EXISTS and added again by the same name (spec 0028's UNKNOWN status, spec 0035's
# workbench_providers_no_key, spec 0042's workbench_connectors_no_key and workbench_changes' entity kinds, spec 0044's
# provider kinds and workbench_providers_harness_keyless, spec 0045's secret_ref shapes with vault:, spec 0047's
# workbench_providers_lane_kind, spec 0049's connector kinds); no other DROP or ALTER.
stmts = [x for x in sql.splitlines() if not x.lstrip().startswith("--")]
alter_head = re.compile(r"ALTER TABLE loop\.[a-z_]+$")
add_col = re.compile(r"  ADD COLUMN IF NOT EXISTS [a-z_]+ [^;]*[,;]?$")  # one column; its text is word-checked below
col_check = re.compile(r"    CHECK \(.*\)[,;]$")  # a column's CHECK on its own line
drop_con = re.compile(r"ALTER TABLE loop\.([a-z_]+) DROP CONSTRAINT IF EXISTS ([a-z_]+_check|workbench_(?:providers|connectors)_no_key"
                      r"|workbench_providers_harness_keyless|workbench_providers_lane_kind);$")
add_con = re.compile(r"ALTER TABLE loop\.([a-z_]+) ADD CONSTRAINT ([a-z_]+_check)$"
                     r"|ALTER TABLE loop\.(workbench_(?:providers|connectors)) ADD CONSTRAINT (workbench_(?:providers|connectors)_no_key) CHECK \($"
                     r"|ALTER TABLE loop\.(workbench_providers) ADD CONSTRAINT (workbench_providers_harness_keyless) CHECK \($"
                     r"|ALTER TABLE loop\.(workbench_providers) ADD CONSTRAINT (workbench_providers_lane_kind)$")
dropped, added, rest = [], [], []
lines = iter(stmts)
for x in lines:
    if alter_head.fullmatch(x):  # every line to the statement's end adds a column
        while True:
            col = next(lines)
            assert add_col.fullmatch(col) or col_check.fullmatch(col), col
            rest.append(col)
            if col.endswith(";"):
                break
    elif m := drop_con.fullmatch(x):
        dropped.append(m.groups())
    elif m := add_con.fullmatch(x):
        added.append(tuple(g for g in m.groups() if g))
    else:
        rest.append(x)
assert dropped and dropped == added, (dropped, added)
for word in ("DROP", "ALTER", "RENAME", "PUBLIC."):  # SQL keywords are case-insensitive
    assert word not in "\n".join(rest).upper(), word
(icm,) = [d for d in kinds(lp, "ConfigMap") if d["metadata"]["name"] == "facts-db-init"]
hba = [x.split() for x in icm["data"]["pg_hba.conf"].splitlines() if x.strip()]
assert hba[4:] == [["hostssl", "facts", "postgres", "0.0.0.0/0", "scram-sha-256"],
                   ["hostssl", "facts", "postgres", "::/0", "scram-sha-256"]], hba
# The live render too: the socket's two lines first, peer for the owner alone; every other line TLS with a password.
assert hba[:2] == [["local", "all", "postgres", "peer"], ["local", "all", "all", "scram-sha-256"]], hba
assert all(r[0] == "hostssl" and r[-1] == "scram-sha-256" for r in hba[2:]), hba
import hashlib
annot = one(lp, "StatefulSet")["spec"]["template"]["metadata"]["annotations"]
assert annot == {"checksum/pg-hba": hashlib.sha256(icm["data"]["pg_hba.conf"].rstrip("\n").encode()).hexdigest()}, annot
(dbpol,) = [d["spec"] for d in kinds(lp, "NetworkPolicy") if d["metadata"]["name"] == "facts-db"]
assert dbpol["ingress"][0]["from"][-1] == {"podSelector": {"matchLabels": {"app.kubernetes.io/name": "facts-db-loop-schema"}}}
(spol,) = [d["spec"] for d in kinds(lp, "NetworkPolicy") if d["metadata"]["name"] == "facts-db-loop-schema"]
assert spol == {"podSelector": {"matchLabels": {"app.kubernetes.io/name": "facts-db-loop-schema"}}, "policyTypes": ["Egress"],
                "egress": [{"to": [{"podSelector": {"matchLabels": {"app.kubernetes.io/name": "facts-db"}}}],
                            "ports": [{"protocol": "TCP", "port": 5432}]}]}, spol
(mj,) = [d for d in kinds(lp, "Job") if d["metadata"]["name"] == "facts-db-loop-schema"]
assert mj["metadata"]["annotations"] == {"argocd.argoproj.io/hook": "Sync",
                                         "argocd.argoproj.io/hook-delete-policy": "BeforeHookCreation",
                                         "argocd.argoproj.io/sync-wave": "0"}, mj["metadata"]
mpod = mj["spec"]["template"]["spec"]
assert mj["spec"]["template"]["metadata"]["labels"] == {"app.kubernetes.io/name": "facts-db-loop-schema"}
assert mpod["automountServiceAccountToken"] is False and mpod["restartPolicy"] == "Never" and "initContainers" not in mpod
assert mpod["securityContext"] == {"runAsNonRoot": True, "runAsUser": 999, "runAsGroup": 999, "fsGroup": 999,
                                   "seccompProfile": {"type": "RuntimeDefault"}}, mpod["securityContext"]
(mig,) = mpod["containers"]
assert mig["image"] == hill90 and mig["command"] == ["/bin/sh", "-c"] and len(mig["args"]) == 1, mig
assert mig["securityContext"] == {"allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True,
                                  "capabilities": {"drop": ["ALL"]}}
assert mig["env"] == [{"name": "LOOP_DSN", "value": "host=facts-db.facts-db.svc port=5432 dbname=facts user=postgres"
                       " sslmode=verify-full sslrootcert=/var/run/facts-db/tls/ca.crt"}], mig["env"]
assert ("exec psql -X --single-transaction -v ON_ERROR_STOP=1 -d \"$LOOP_DSN\" -f /var/run/facts-db/loop-schema/loop-schema.sql"
        in mig["args"][0]), mig["args"]
assert not {"echo", "set -x", "set -eux", "printenv", "env"} & set(mig["args"][0].split())
# Only the owner's password and the CA: no loader or reader password, no notebook token.
mvols = {v["name"]: v for v in mpod["volumes"]}
assert mvols["owner"]["secret"] == {"secretName": "facts-db-credentials", "defaultMode": 0o440,
                                    "items": [{"key": "owner-password", "path": "owner-password"}]}, mvols["owner"]
assert mvols["ca"]["secret"]["items"] == [{"key": "ca.crt", "path": "ca.crt"}], mvols["ca"]
assert mvols["sql"]["configMap"]["name"] == "facts-db-loop-schema", mvols["sql"]
assert sorted(mvols) == ["ca", "owner", "sql", "tmp"], sorted(mvols)
assert {m["name"] for m in mig["volumeMounts"]} == set(mvols) and all(
    m.get("readOnly") for m in mig["volumeMounts"] if m["name"] != "tmp"), mig["volumeMounts"]
for secret in ("loader-password", "reader-password", "notebook-token", "hub-feed", "valueFrom", "envFrom"):
    assert secret not in yaml.safe_dump(mj), secret

# loop-engine's own role loop_app. Off (the live values, and loopApp false set by hand, byte for byte the same): nothing of
# it anywhere.
assert yaml.safe_load((c1 / "apps/facts-db/values.yaml").read_text())["loopApp"] == {"enabled": False}
for word in ("loop_app", "loop-app"):
    assert word not in (out / "app-c1-facts-db-live.yaml").read_text(), word
# On: loop_app's two TLS lines in pg_hba.conf (so a new checksum), property loop-app-password in the credentials, and the
# Job runs files/loop-app.sql after loop-schema.sql in its one psql run, with loop_app's password beside the owner's and
# never the loader's or the reader's. Put those back and it is the off render, object for object.
la = docs(out / "app-c1-facts-db-loop-app.yaml")
app_sql = (c1 / "apps/facts-db/files/loop-app.sql").read_text()
(acm,) = [d for d in kinds(la, "ConfigMap") if d["metadata"]["name"] == "facts-db-loop-schema"]
assert acm["data"] == {"loop-schema.sql": sql, "loop-app.sql": app_sql}, sorted(acm["data"])
(aicm,) = [d for d in kinds(la, "ConfigMap") if d["metadata"]["name"] == "facts-db-init"]
ahba = [x.split() for x in aicm["data"]["pg_hba.conf"].splitlines() if x.strip()]
assert ahba == hba + [["hostssl", "facts", "loop_app", "0.0.0.0/0", "scram-sha-256"],
                      ["hostssl", "facts", "loop_app", "::/0", "scram-sha-256"]], ahba
asts = one(la, "StatefulSet")
assert asts["spec"]["template"]["metadata"]["annotations"] == {
    "checksum/pg-hba": hashlib.sha256(aicm["data"]["pg_hba.conf"].rstrip("\n").encode()).hexdigest()}
(aes,) = [d for d in kinds(la, "ExternalSecret") if d["metadata"]["name"] == "facts-db-credentials"]
assert aes["spec"]["data"][-1] == {"secretKey": "loop-app-password",
                                   "remoteRef": {"key": "c1/facts-db", "property": "loop-app-password"}}, aes["spec"]["data"]
(aj,) = [d for d in kinds(la, "Job") if d["metadata"]["name"] == "facts-db-loop-schema"]
(amig,) = aj["spec"]["template"]["spec"]["containers"]
assert ("exec psql -X --single-transaction -v ON_ERROR_STOP=1 -d \"$LOOP_DSN\" -f /var/run/facts-db/loop-schema/loop-schema.sql"
        " -f /var/run/facts-db/loop-schema/loop-app.sql\n") in amig["args"][0], amig["args"]
avols = {v["name"]: v for v in aj["spec"]["template"]["spec"]["volumes"]}
assert avols["sql"]["configMap"]["items"] == [{"key": "loop-schema.sql", "path": "loop-schema.sql"},
                                              {"key": "loop-app.sql", "path": "loop-app.sql"}], avols["sql"]
assert avols["owner"]["secret"]["items"] == [{"key": "owner-password", "path": "owner-password"},
                                             {"key": "loop-app-password", "path": "loop-app-password"}], avols["owner"]
assert app_sql.count("/var/run/facts-db/credentials/loop-app-password") == 1
for secret in ("loader-password", "reader-password", "notebook-token", "hub-feed", "valueFrom", "envFrom"):
    assert secret not in yaml.safe_dump(aj), secret
# The SQL: no DROP, no ALTER but loop_app's own role, nothing granted on schema public, and the password only from the file.
app_stmts = "\n".join(x for x in app_sql.splitlines() if not x.lstrip().startswith("--")).upper()
assert "DROP" not in app_stmts and "TRUNCATE" not in app_stmts
assert [x for x in app_stmts.splitlines() if "ALTER" in x] == ["ALTER ROLE LOOP_APP WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS"]
assert not [x for x in app_stmts.splitlines() if x.startswith("GRANT") and "PUBLIC" in x], app_stmts
aicm["data"]["pg_hba.conf"] = icm["data"]["pg_hba.conf"]
asts["spec"]["template"]["metadata"]["annotations"] = annot
del acm["data"]["loop-app.sql"]
aes["spec"]["data"].pop()
amig["args"][0] = amig["args"][0].replace(" -f /var/run/facts-db/loop-schema/loop-app.sql", "")
avols["sql"]["configMap"]["items"].pop()
avols["owner"]["secret"]["items"].pop()
assert la == lp

# On: the two clients.
EGRESS = {"to": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "facts-db"}},
                  "podSelector": {"matchLabels": {"app.kubernetes.io/name": "facts-db"}}}],
          "ports": [{"protocol": "TCP", "port": 5432}]}
CA = "/var/run/hub/facts-db-ca/ca.crt"
for name, container, var, dsn in (
        ("app-c1-hub-mcp-facts-db", "hub-mcp", "HUB_MCP_GRAPH_DSN",
         f"host=facts-db.facts-db.svc port=5432 dbname=facts user=facts_reader sslmode=verify-full sslrootcert={CA}"),
        ("app-c1-central-hub-app-facts-db", "app", "HUB_FACTS_DSN",
         f"postgresql://facts_reader@facts-db.facts-db.svc:5432/facts?sslmode=verify-full&sslrootcert={CA}")):
    ds = docs(out / f"{name}.yaml")
    e = env(ds, container)
    assert e[var] == dsn, (name, e.get(var))
    assert "password" not in dsn and "options" not in dsn and "statement_timeout" not in dsn
    assert e["PGPASSFILE"] == "/var/run/hub/facts-db/pgpass", e
    assert not {"HUB_MCP_GRAPH_DB", "HUB_FACTS_DB"} & set(e), name
    pol = one(ds, "NetworkPolicy")["spec"]["egress"]
    assert [r for r in pol if "5432" in str(r)] == [EGRESS], (name, pol)
    (es,) = [d for d in kinds(ds, "ExternalSecret") if d["metadata"]["name"].endswith("-facts-db")]
    assert es["spec"]["data"] == [{"secretKey": "password", "remoteRef": {"key": "c1/facts-db", "property": "reader-password"}}]
    pgpass = es["spec"]["target"]["template"]["data"]["pgpass"]
    assert pgpass.startswith("facts-db.facts-db.svc:5432:facts:facts_reader:{{ .password"), pgpass
    cert = one(ds, "Certificate")["spec"]
    assert cert["issuerRef"] == {"name": "lab-ca", "kind": "ClusterIssuer"}, cert
    pod = one(ds, "Deployment")["spec"]["template"]["spec"]
    mounts = {m["mountPath"]: m for c in pod["containers"] if c["name"] == container for m in c["volumeMounts"]}
    assert mounts["/var/run/hub/facts-db"]["readOnly"] and mounts["/var/run/hub/facts-db-ca"]["readOnly"], mounts
# The live hub-mcp values render the same facts-db objects as the "on" render, at the pinned commit and the notebook URL.
live, on = docs(tmp / "hm-live.yaml"), docs(out / "app-c1-hub-mcp-facts-db.yaml")
assert sorted((d["kind"], d["metadata"]["name"]) for d in live) == sorted((d["kind"], d["metadata"]["name"]) for d in on)
assert (tmp / "hm-live.yaml").read_text().count(hmv["source"]["commit"]) == 1 and hmv["feed"]["notebookRepo"].startswith("https://")
assert env(live, "hub-mcp")["HUB_MCP_GRAPH_DSN"] == env(on, "hub-mcp")["HUB_MCP_GRAPH_DSN"]
# hub-mcp: libpq reads a 0600 copy made at start, since fsGroup makes Secret files group-readable.
pod = one(docs(out / "app-c1-hub-mcp-facts-db.yaml"), "Deployment")["spec"]["template"]["spec"]
(copy,) = [c for c in pod["initContainers"] if c["name"] == "facts-pgpass"]
assert "umask 077" in copy["command"][2], copy
vols = {v["name"]: v for v in pod["volumes"]}
assert vols["facts-pgpass"]["emptyDir"]["medium"] == "Memory" and vols["facts-db-secret"]["secret"]["optional"] is True

# enabled without confirmed: the variables and egress, but no ExternalSecret on c1/facts-db yet.
for name in ("hm-unconfirmed", "app-unconfirmed"):
    ds = docs(tmp / f"{name}.yaml")
    assert "c1/facts-db" not in (tmp / f"{name}.yaml").read_text() and kinds(ds, "Certificate"), name

# Stage 1: the SQLite file inside the read-only checkout, and no DSN.
e = env(docs(tmp / "hm-file.yaml"), "hub-mcp")
assert e["HUB_MCP_GRAPH_DB"] == "/notebook/repo/graph/facts.sqlite" and "HUB_MCP_GRAPH_DSN" not in e, e
e = env(docs(tmp / "app-file.yaml"), "app")
assert e["HUB_FACTS_DB"] == "/notebook/repo/graph/facts.sqlite" and "HUB_FACTS_DSN" not in e, e
EOF

# Refused: quoted switches, confirmed without enabled, a file and the database at once, a missing value, a bad path.
if helm template facts-db "$c1/apps/facts-db" --namespace facts-db --set-string confirmed=true > /dev/null 2>&1; then
  echo "facts-db: a quoted confirmed string should not render" >&2; exit 1
fi
if helm template facts-db "$c1/apps/facts-db" --namespace facts-db --set confirmed=true --set 'clients=null' > /dev/null 2>&1; then
  echo "facts-db: confirmed true with no clients should not render" >&2; exit 1
fi
for b in "--set-string load.enabled=true ${noref[*]}" "--set confirmed=false ${noref[*]} ${noloop[*]}" \
  "--set confirmed=false ${load[*]} ${noref[*]} ${noloop[*]}" "--set confirmed=true ${load[*]} ${noref[*]} --set load.file=" \
  "--set confirmed=true ${load[*]} ${noref[*]} --set load.file=../x.sql" \
  "--set confirmed=true ${load[*]} ${noref[*]} --set load.notebookRepo=" \
  "--set confirmed=true ${load[*]} ${noref[*]} --set load.notebookRepo=http://example.invalid/notebook.git"; do
  # shellcheck disable=SC2086 # $b is a list of words on purpose
  if helm template facts-db "$c1/apps/facts-db" --namespace facts-db $b > /dev/null 2>&1; then
    echo "facts-db: should not render with $b" >&2; exit 1
  fi
done
# The refresh CronJob and the loop-schema Job refused, each for its own reason: case|the refusal's words.
for c in "--set-string refresh.enabled=true|refresh.enabled must be a real boolean" \
  "--set-string loopSchema.enabled=true|loopSchema.enabled must be a real boolean" \
  "--set-string loopSchema.enabled=false|loopSchema.enabled must be a real boolean" \
  "--set-string loopApp.enabled=true|loopApp.enabled must be a real boolean" \
  "--set-string loopApp.enabled=false|loopApp.enabled must be a real boolean" \
  "--set loopApp.enabled=true ${noloop[*]}|loopApp.enabled true needs loopSchema.enabled true" \
  "--set confirmed=false --set load.enabled=false --set refresh.enabled=false --set loopSchema.enabled=true|loopSchema.enabled true needs confirmed true" \
  "--set confirmed=false --set load.enabled=false --set refresh.enabled=false|loopSchema.enabled true needs confirmed true" \
  "--set-string refresh.enabled=false|refresh.enabled must be a real boolean" \
  "--set confirmed=false --set load.enabled=false --set refresh.enabled=true ${noloop[*]}|refresh.enabled true needs confirmed true" \
  "--set load.enabled=false --set refresh.enabled=true|refresh.enabled true needs load.enabled true" \
  "--set refresh.script=|needs refresh.script" "--set refresh.script=../x.py|needs refresh.script" \
  "--set refresh.script=a/../../x.py|needs refresh.script" "--set refresh.script=/etc/x.py|needs refresh.script" \
  "--set refresh.schedule=hourly|needs refresh.schedule" \
  "--set refresh.docsRepo=http://github.com/jonhill90/central-hub.git|refresh.docsRepo, when set, must be an https clone URL" \
  "--set refresh.docsRepo=https://|refresh.docsRepo, when set, must be an https clone URL" \
  "--set refresh.pythonImage=docker.io/library/python:3.12|needs refresh.pythonImage"; do
  b=${c%%|*} want=${c#*|}
  # shellcheck disable=SC2086 # $b is a list of words on purpose
  if err=$(helm template facts-db "$c1/apps/facts-db" --namespace facts-db $b 2>&1 > /dev/null); then
    echo "facts-db: should not render with $b" >&2; exit 1
  fi
  if [[ $err != *"$want"* ]]; then
    echo "facts-db: $b refused for another reason: $err" >&2; exit 1
  fi
done
# Schedules hold spaces, so each goes in a values file: numeric fields in range render, anything else is refused.
for sched in "15 */6 * * *" "0 0 * * *" "0,30 1-5/2 1-31 1-12 0-7" "59 23 31 12 7" "5-5 0 * * *"; do
  printf 'refresh: {schedule: "%s"}\n' "$sched" > "$tmp/sched.yaml"
  helm template facts-db "$c1/apps/facts-db" --namespace facts-db -f "$tmp/sched.yaml" > /dev/null
done
for sched in "hourly" "99 99 * * *" "15 */6 * * * *" "15 */6 * *" "60 * * * *" "0 24 * * *" "0 0 0 * *" "0 0 * 13 *" \
  "0 0 * * 8" "*/0 * * * *" "0 0 * * MON" "@daily" "0  0 * * *" "5-1 * * * *" "0 0 * * 6-0" "0 0 10-9/2 * *" \
  "0 0,23-1 * * *"; do
  printf 'refresh: {schedule: "%s"}\n' "$sched" > "$tmp/sched.yaml"
  if err=$(helm template facts-db "$c1/apps/facts-db" --namespace facts-db -f "$tmp/sched.yaml" 2>&1 > /dev/null); then
    echo "facts-db: should not render with refresh.schedule '$sched'" >&2; exit 1
  fi
  if [[ $err != *"needs refresh.schedule"* ]]; then
    echo "facts-db: refresh.schedule '$sched' refused for another reason: $err" >&2; exit 1
  fi
done
bad=("--set-string factsDb.enabled=true" "--set factsDb.enabled=true --set-string factsDb.confirmed=true"
  "--set factsDb.enabled=false --set factsDb.confirmed=true" "--set factsDb.enabled=true --set factsDb.host=" "--set factsDb.enabled=true --set factsDb.key="
  "--set factsDb.enabled=true --set factsDb.port=0" "--set factsDb.enabled=true --set-string factsDb.port=5432"
  "--set factsDb.enabled=true --set factsDb.user=a:b")
for b in "${bad[@]}" "--set factsDb.enabled=true --set feed.graphFile=graph/facts.sqlite" \
  "${factsoff[*]} --set feed.graphFile=../x.sqlite" "${factsoff[*]} --set feed.graphFile=/etc/x.sqlite"; do
  # shellcheck disable=SC2086 # $b is a list of words on purpose
  if helm template hub-mcp "$c1/apps/hub-mcp" --namespace hub-mcp "${hmon[@]}" $b > /dev/null 2>&1; then
    echo "hub-mcp: should not render with $b" >&2; exit 1
  fi
done
for b in "${bad[@]}" "--set factsDb.enabled=true --set feed.factsFile=graph/facts.sqlite" \
  "${factsoff[*]} --set feed.factsFile=a/../../x" "${factsoff[*]} --set feed.factsFile=/etc/x.sqlite"; do
  # shellcheck disable=SC2086
  if helm template central-hub-app "$c1/apps/central-hub-app" --namespace central-hub-app $b > /dev/null 2>&1; then
    echo "central-hub-app: should not render with $b" >&2; exit 1
  fi
done

# files/loop-schema.sql on a throwaway PostgreSQL 16 (on PATH, or where Ubuntu puts it), as the owner the way the Job runs it,
# twice, then a third time over rows: facts_reader reads, facts_loader adds, and steps, events, the usage ledger and the
# retrieval log refuse UPDATE, DELETE and TRUNCATE by privilege and, for the owner too, by trigger, while the workbench's
# tables take INSERT, UPDATE and DELETE and refuse a key. Skipped, and said so, where no PostgreSQL 16 is installed.
pgbin=
for d in "$(dirname "$(command -v initdb 2> /dev/null || echo /nonexistent/initdb)")" /usr/lib/postgresql/16/bin; do
  if [[ -x $d/initdb && -x $d/pg_ctl && -x $d/psql ]] && [[ $("$d/initdb" --version) == *" 16."* ]]; then pgbin=$d; break; fi
done
if [[ -z $pgbin ]]; then
  echo "test_facts_db_charts: no PostgreSQL 16 initdb, loop-schema.sql not run" >&2
else
  export PATH="$pgbin:$PATH"
  pgdata=$tmp/pg
  initdb -D "$pgdata" -U postgres --auth=trust --locale=C --encoding=UTF8 > /dev/null
  LC_ALL=C pg_ctl -D "$pgdata" -l "$tmp/pg.log" -w -o "-c listen_addresses='' -k $tmp" start > /dev/null
  export PGHOST=$tmp PGOPTIONS='-c client_min_messages=warning'
  q() { psql -X -q -v ON_ERROR_STOP=1 -At -d facts -U "$@"; }
  refused() {  # refused <role> <sql> <words>: the statement fails, with those words
    local err
    if err=$(q "$1" -c "$2" 2>&1); then echo "loop-schema: $1 should not run: $2" >&2; exit 1; fi
    if [[ $err != *"$3"* ]]; then echo "loop-schema: $1 $2 refused for another reason: $err" >&2; exit 1; fi
  }
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c 'CREATE DATABASE facts'
  q postgres -c "REVOKE CONNECT, TEMPORARY ON DATABASE facts FROM PUBLIC; REVOKE ALL ON SCHEMA public FROM PUBLIC;
    CREATE ROLE facts_loader LOGIN; CREATE ROLE facts_reader LOGIN; CREATE ROLE stranger LOGIN;
    GRANT CONNECT ON DATABASE facts TO facts_loader, facts_reader, stranger;
    ALTER ROLE facts_reader SET default_transaction_read_only = on;"
  run_sql() { psql -X -q --single-transaction -v ON_ERROR_STOP=1 -U postgres -d facts -f "$c1/apps/facts-db/files/loop-schema.sql"; }
  run_sql
  run_sql
  h=$(printf 'a%.0s' {1..64})
  q facts_loader -c "INSERT INTO loop.runs VALUES ('r1', 'g', '$h', '{}', 'RUNNING', NULL, NULL, NULL, now(), now());
    INSERT INTO loop.steps (run_id, step_index, node_id, round_num, status, output, receipt_sha256, created_at)
      VALUES ('r1', 0, 'n', 1, 'ok', '{}', '$h', now());
    INSERT INTO loop.events (run_id, kind, body, created_at) VALUES ('r1', 'created', '{}', now());
    INSERT INTO loop.steer_inbox (run_id, message, created_at) VALUES ('r1', 'm', now());
    UPDATE loop.runs SET status = 'DELIVERED', updated_at = now() WHERE run_id = 'r1';
    UPDATE loop.steer_inbox SET consumed_step_index = 0, consumed_at = now();"
  # Stray grants, to PUBLIC, the two roles and any other, that a third run must take back: it sets every privilege on
  # `loop` again from nothing.
  q postgres -c "GRANT USAGE ON SCHEMA loop TO PUBLIC; GRANT DELETE, TRUNCATE ON loop.steps TO facts_loader;
    GRANT INSERT ON loop.runs TO facts_reader; GRANT SELECT ON loop.events TO PUBLIC;
    GRANT USAGE, CREATE ON SCHEMA loop TO stranger; GRANT SELECT ON loop.runs TO stranger;
    GRANT SELECT (run_id) ON loop.steps TO stranger; GRANT UPDATE (message) ON loop.steer_inbox TO facts_loader;
    GRANT USAGE ON ALL SEQUENCES IN SCHEMA loop TO stranger, PUBLIC;
    GRANT EXECUTE ON FUNCTION loop.refuse_change() TO stranger;
    GRANT SELECT ON loop.chat_threads, loop.chat_messages TO facts_reader, PUBLIC;
    GRANT DELETE ON loop.chat_threads TO facts_loader; GRANT UPDATE, DELETE ON loop.chat_messages TO facts_loader;
    GRANT SELECT, INSERT ON loop.harness_jobs TO facts_reader, PUBLIC; GRANT SELECT ON loop.harness_workers TO PUBLIC;
    GRANT DELETE, TRUNCATE ON loop.harness_workers, loop.harness_jobs TO facts_loader;
    GRANT TRUNCATE, REFERENCES ON loop.ontology_meta, loop.ontology_kinds, loop.ontology_predicates TO facts_loader;
    GRANT INSERT, UPDATE ON loop.ontology_kinds TO facts_reader, PUBLIC; GRANT SELECT ON loop.ontology_predicates TO stranger;
    GRANT SELECT ON loop.box_events TO facts_reader, PUBLIC; GRANT SELECT (line) ON loop.box_events TO stranger;
    GRANT DELETE, TRUNCATE ON loop.box_executions, loop.box_events TO facts_loader; GRANT UPDATE ON loop.box_events TO facts_loader;
    GRANT INSERT ON loop.box_executions TO facts_reader;
    GRANT INSERT, UPDATE, DELETE ON loop.scheduled_triggers TO facts_reader, PUBLIC; GRANT SELECT (payload_json) ON loop.scheduled_triggers TO stranger;
    GRANT TRUNCATE, REFERENCES, TRIGGER ON loop.scheduled_triggers TO facts_loader;
    GRANT SELECT ON loop.agent_messages, loop.connector_approvals TO facts_reader, PUBLIC;
    GRANT DELETE, TRUNCATE ON loop.effect_ledger, loop.ontology_versions, loop.ontology_history TO facts_loader;
    GRANT UPDATE ON loop.ontology_history TO facts_loader; GRANT INSERT ON loop.effect_ledger TO facts_reader;
    GRANT INSERT, UPDATE, DELETE ON loop.skill_sources TO facts_reader, PUBLIC; GRANT SELECT (skill_markdown) ON loop.skill_sources TO stranger;
    GRANT TRUNCATE, REFERENCES, TRIGGER ON loop.skill_sources TO facts_loader;
    GRANT INSERT, UPDATE, DELETE ON loop.box_templates TO facts_reader, PUBLIC; GRANT SELECT (command_json) ON loop.box_templates TO stranger;
    GRANT TRUNCATE, REFERENCES, TRIGGER ON loop.box_templates TO facts_loader;
    GRANT SELECT, INSERT, UPDATE, DELETE ON loop.studio_dashboards TO facts_reader, PUBLIC; GRANT SELECT (payload_json) ON loop.studio_dashboards TO stranger;
    GRANT TRUNCATE, REFERENCES, TRIGGER ON loop.studio_dashboards TO facts_loader;
    GRANT INSERT, UPDATE, DELETE ON loop.workspace_leases, loop.workspace_lease_events, loop.handoff_packets, loop.minted_ids, loop.synergy_sequences TO facts_reader, PUBLIC;
    GRANT SELECT (path_globs_json) ON loop.workspace_leases TO stranger;
    GRANT TRUNCATE, REFERENCES, TRIGGER ON loop.workspace_leases, loop.workspace_lease_events, loop.handoff_packets, loop.minted_ids, loop.synergy_sequences TO facts_loader;
    GRANT INSERT, UPDATE, DELETE ON loop.signal_sources, loop.signals TO facts_reader, PUBLIC;
    GRANT SELECT (done_gate) ON loop.signals TO stranger;
    GRANT TRUNCATE, REFERENCES, TRIGGER ON loop.signal_sources, loop.signals TO facts_loader;"
  run_sql
  for t in runs steps events steer_inbox; do
    [[ $(q facts_reader -c "SELECT count(*) FROM loop.$t") == 1 ]] || { echo "loop-schema: loop.$t lost its row" >&2; exit 1; }
    refused facts_reader "DELETE FROM loop.$t" "read-only transaction"
    refused stranger "SELECT * FROM loop.$t" "permission denied for schema loop"
  done
  refused facts_reader "INSERT INTO loop.events (run_id, kind, body, created_at) VALUES ('r1', 'ask', '{}', now())" \
    "read-only transaction"
  for t in steps events; do
    refused facts_loader "UPDATE loop.$t SET created_at = now()" "permission denied for table $t"
    refused facts_loader "DELETE FROM loop.$t" "permission denied for table $t"
    refused facts_loader "TRUNCATE loop.$t" "permission denied for table $t"
    refused postgres "UPDATE loop.$t SET created_at = now()" "loop.$t is append-only"
    refused postgres "DELETE FROM loop.$t" "loop.$t is append-only"
    refused postgres "TRUNCATE loop.$t CASCADE" "is append-only"
  done
  # Specs 0031 to 0033: a reclaim_freed event, a usage row, a document, a chunk and a retrieval, added by facts_loader.
  q facts_loader -c "INSERT INTO loop.events (run_id, kind, body, created_at) VALUES ('r1', 'reclaim_freed', '{}', now());
    INSERT INTO loop.usage_ledger (principal, run_id, model, tokens_in, tokens_out) VALUES ('p', 'r1', 'm', 1, 2);
    INSERT INTO loop.rag_documents (source_ref, content_sha256) VALUES ('s', '$h') ON CONFLICT (content_sha256) DO NOTHING;
    INSERT INTO loop.rag_chunks (doc_id, chunk_index, content, token_count, chunk_sha256, embedding_json)
      SELECT doc_id, 0, 'c', 1, '$h', '[0.5]' FROM loop.rag_documents;
    INSERT INTO loop.rag_retrievals (run_id, query_text, vector_search_ok, fallback_reason)
      VALUES ('r1', 'q', false, 'no_query_embedding');"
  for t in usage_ledger rag_retrievals; do
    refused facts_loader "UPDATE loop.$t SET recorded_at = now()" "permission denied for table $t"
    refused facts_loader "DELETE FROM loop.$t" "permission denied for table $t"
    refused facts_loader "TRUNCATE loop.$t" "permission denied for table $t"
    refused postgres "UPDATE loop.$t SET recorded_at = now()" "loop.$t is append-only"
    refused postgres "DELETE FROM loop.$t" "loop.$t is append-only"
    refused postgres "TRUNCATE loop.$t" "is append-only"
  done
  refused facts_loader "UPDATE loop.rag_documents SET title = 'x'" "permission denied for table rag_documents"
  refused facts_loader "UPDATE loop.rag_chunks SET content = 'x'" "permission denied for table rag_chunks"
  for t in rag_documents rag_chunks; do
    refused facts_loader "DELETE FROM loop.$t" "permission denied for table $t"
  done
  # Spec 0035: facts_loader creates, edits and deletes the workbench's providers, models and agents, but not with a key in
  # them, and never truncates them.
  q facts_loader -c "INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, secret_ref, key_hint)
      VALUES ('p1', 'P', 'openai', 'https://example.invalid', 'openbao:c1/p1', '...abcd');
    INSERT INTO loop.workbench_models (model_id, provider_id, display_name) VALUES ('m1', 'p1', 'M');
    INSERT INTO loop.workbench_agents (agent_id, display_name, handle) VALUES ('a1', 'A', '@a1');
    UPDATE loop.workbench_providers SET display_name = 'P2'; UPDATE loop.workbench_models SET enabled = false;
    UPDATE loop.workbench_agents SET role = 'r';
    DELETE FROM loop.workbench_agents; DELETE FROM loop.workbench_models; DELETE FROM loop.workbench_providers;"
  for t in workbench_agents workbench_providers workbench_models; do
    refused facts_loader "TRUNCATE loop.$t" "permission denied for table $t"
  done
  refused facts_loader "INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, secret_ref)
    VALUES ('p2', 'P', 'openai', 'https://example.invalid', 'openbao:c1/sk-abc')" "workbench_providers_no_key"
  refused facts_loader "INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, key_hint)
    VALUES ('p2', 'P', 'openai', 'https://example.invalid', 'sk-abcdef')" "workbench_providers_no_key"
  # Spec 0042: the same for the workbench's connectors and plugins.
  q facts_loader -c "INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url, secret_ref, key_hint)
      VALUES ('c1', 'C', 'grafana', 'https://example.invalid', 'openbao:c1/c1', '...abcd');
    INSERT INTO loop.workbench_plugins (id, kind, name) VALUES ('skill:s1', 'skill', 'S');
    UPDATE loop.workbench_connectors SET status = 'connected', version = 2; UPDATE loop.workbench_plugins SET enabled = false;
    DELETE FROM loop.workbench_connectors; DELETE FROM loop.workbench_plugins;"
  for t in workbench_connectors workbench_plugins; do
    refused facts_loader "TRUNCATE loop.$t" "permission denied for table $t"
    refused facts_reader "DELETE FROM loop.$t" "read-only transaction"
  done
  refused facts_loader "INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url, secret_ref)
    VALUES ('c2', 'C', 'grafana', 'https://example.invalid', 'openbao:c1/sk-abc')" "workbench_connectors_no_key"
  refused facts_loader "INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url)
    VALUES ('c2', 'C', 'grafana', 'https://example.invalid/ghp_abc')" "workbench_connectors_no_key"
  refused facts_loader "INSERT INTO loop.workbench_plugins (id, kind, name) VALUES ('skill:s2', 'plugin', 'S')" \
    "workbench_plugins_check"
  [[ $(q postgres -c "SELECT count(*) FROM pg_extension WHERE extname <> 'plpgsql'") == 0 ]] ||
    { echo "loop-schema: an extension was made" >&2; exit 1; }
  q facts_loader -c "INSERT INTO loop.work_tasks (id, title) VALUES ('t1', 'T');
    INSERT INTO loop.work_events (task_id, kind, actor) VALUES ('t1', 'created', 'owner');
    UPDATE loop.work_tasks SET status = 'done', version = 2 WHERE id = 't1';"
  refused facts_loader "DELETE FROM loop.work_tasks" "permission denied for table work_tasks"
  refused facts_loader "TRUNCATE loop.work_tasks" "permission denied for table work_tasks"
  refused facts_loader "UPDATE loop.work_events SET body = 'x'" "permission denied for table work_events"
  refused facts_loader "DELETE FROM loop.work_events" "permission denied for table work_events"
  refused facts_reader "UPDATE loop.work_tasks SET title = 'x'" "read-only transaction"
  q facts_loader -c "INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('agent', 'a1', 'created', 'owner')"
  q facts_loader -c "INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor)
    VALUES ('connector', 'c1', 'created', 'owner'), ('plugin', 'skill:s1', 'created', 'owner')"
  refused facts_loader "INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('job', 'b1', 'created', 'owner')" \
    "workbench_changes_entity_kind_check"
  refused facts_loader "UPDATE loop.workbench_changes SET actor = 'x'" "permission denied for table workbench_changes"
  refused facts_loader "DELETE FROM loop.workbench_changes" "permission denied for table workbench_changes"
  refused postgres "UPDATE loop.workbench_changes SET actor = 'x'" "is append-only"
  refused postgres "TRUNCATE loop.workbench_changes" "is append-only"
  [[ $(q facts_reader -c "SELECT count(*) FROM loop.workbench_changes") == 3 ]] || { echo "loop-schema: workbench_changes lost a row" >&2; exit 1; }
  q facts_loader -c "INSERT INTO loop.runtime_facts (fact_id, subject, predicate, object, trust_grade, evidence_kind, evidence_ref, evidence_sha256)
    VALUES ('rf-00000001', 'host:h1', 'runs', 'x', 'sourced', 'doc', 'd', repeat('0', 64)),
           ('rf-00000002', 'host:h1', 'runs', 'y', 'sourced', 'doc', 'd', repeat('0', 64))"
  refused facts_loader "UPDATE loop.runtime_facts SET object = 'z'" "permission denied for table runtime_facts"
  refused facts_loader "DELETE FROM loop.runtime_facts" "permission denied for table runtime_facts"
  refused facts_loader "TRUNCATE loop.runtime_facts" "permission denied for table runtime_facts"
  refused postgres "UPDATE loop.runtime_facts SET object = 'z'" "is append-only"
  refused postgres "DELETE FROM loop.runtime_facts" "is append-only"
  refused postgres "TRUNCATE loop.runtime_facts" "is append-only"
  refused facts_reader "INSERT INTO loop.runtime_facts (fact_id, subject, predicate, object, trust_grade, evidence_kind, evidence_ref, evidence_sha256)
    VALUES ('rf-00000003', 'host:h1', 'runs', 'x', 'sourced', 'doc', 'd', repeat('0', 64))" "read-only transaction"
  q facts_loader -c "INSERT INTO loop.runtime_facts (fact_id, subject, predicate, object, trust_grade, evidence_kind, evidence_ref, evidence_sha256, supersedes_fact_id)
    VALUES ('rf-00000004', 'host:h1', 'runs', 'w', 'sourced', 'doc', 'd', repeat('0', 64), 'rf-00000001')"
  refused facts_loader "INSERT INTO loop.runtime_facts (fact_id, subject, predicate, object, trust_grade, evidence_kind, evidence_ref, evidence_sha256, supersedes_fact_id)
    VALUES ('rf-00000005', 'host:h1', 'runs', 'v', 'sourced', 'doc', 'd', repeat('0', 64), 'rf-00000001')" "runtime_facts_supersedes_once"
  [[ $(q facts_reader -c "SELECT count(*) FROM loop.runtime_facts") == 3 ]] || { echo "loop-schema: runtime_facts lost a row" >&2; exit 1; }
  [[ $(q facts_reader -c "SELECT count(*) FROM loop.work_events") == 1 ]] || { echo "loop-schema: work_events lost its row" >&2; exit 1; }
  # Spec 0043: facts_loader reads, adds and edits /chat's threads (never DELETE: a thread is archived) and only adds their
  # messages, which a trigger keeps append-only for the owner too. facts_reader reads neither: a transcript is private.
  q facts_loader -c "INSERT INTO loop.chat_threads (thread_id, agent_id, title) VALUES ('ct-00000001', 'a1', 'T');
    INSERT INTO loop.chat_messages (message_id, thread_id, seq, role, content) VALUES ('cm-00000001', 'ct-00000001', 1, 'user', 'hi');
    INSERT INTO loop.chat_messages (message_id, thread_id, seq, role, content, provider_id, model_id, usage_id, tokens_in, tokens_out)
      VALUES ('cm-00000002', 'ct-00000001', 2, 'assistant', 'hello', 'p1', 'm1', '1', 1, 2);
    INSERT INTO loop.chat_messages (message_id, thread_id, seq, role, content, status)
      VALUES ('cm-00000003', 'ct-00000001', 3, 'system', 'refused', 'blocked');
    UPDATE loop.chat_threads SET title = 'T2', archived = true, task_id = 't1', message_count = 3, last_message_at = now(),
      updated_at = now();"
  refused facts_loader "DELETE FROM loop.chat_threads" "permission denied for table chat_threads"
  refused facts_loader "TRUNCATE loop.chat_threads" "permission denied for table chat_threads"
  refused facts_loader "UPDATE loop.chat_messages SET content = 'x'" "permission denied for table chat_messages"
  refused facts_loader "DELETE FROM loop.chat_messages" "permission denied for table chat_messages"
  refused facts_loader "TRUNCATE loop.chat_messages" "permission denied for table chat_messages"
  refused postgres "UPDATE loop.chat_messages SET content = 'x'" "loop.chat_messages is append-only"
  refused postgres "DELETE FROM loop.chat_messages" "loop.chat_messages is append-only"
  refused postgres "TRUNCATE loop.chat_messages" "is append-only"
  refused postgres "DELETE FROM loop.chat_threads" "chat_messages_thread_id_fkey"
  refused facts_loader "INSERT INTO loop.chat_messages (message_id, thread_id, seq, role, content)
    VALUES ('cm-00000004', 'ct-00000001', 3, 'user', 'again')" "chat_messages_thread_id_seq_key"
  refused facts_loader "INSERT INTO loop.chat_messages (message_id, thread_id, seq, role, content, status)
    VALUES ('cm-00000004', 'ct-00000001', 4, 'user', 'x', 'error')" "chat_messages_check"
  for t in chat_threads chat_messages; do
    refused facts_reader "SELECT * FROM loop.$t" "permission denied for table $t"
    refused stranger "SELECT * FROM loop.$t" "permission denied for schema loop"
    [[ $(q postgres -c "SELECT count(*) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
        WHERE has_table_privilege('facts_reader', 'loop.$t', p)") == 0 ]] || { echo "loop-schema: facts_reader reaches loop.$t" >&2; exit 1; }
  done
  [[ $(q facts_loader -c "SELECT count(*) FROM loop.chat_messages") == 3 ]] || { echo "loop-schema: chat_messages lost a row" >&2; exit 1; }
  # Spec 0044: a run's lease, an acpx_harness provider (no key, no URL), and the harness queue. facts_loader reads, adds and
  # edits workers and jobs (never DELETE: a worker goes offline, a job ends). facts_reader reads the workers and nothing of
  # the jobs: a job's prompt may be an admin's chat.
  q facts_loader -c "INSERT INTO loop.runs (run_id, graph_id, graph_sha256, inputs, status, created_at, updated_at, lease_owner,
      lease_expires_at, heartbeat_at) VALUES ('r3', 'g', '$h', '{}', 'RUNNING', now(), now(), 'ctl:1', now(), now());
    UPDATE loop.runs SET lease_expires_at = now() + interval '1 minute', heartbeat_at = now() WHERE run_id = 'r3';
    INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url) VALUES ('h1', 'H', 'acpx_harness', 'acpx://claude-acpx');
    DELETE FROM loop.workbench_providers WHERE provider_id = 'h1';
    INSERT INTO loop.harness_workers (worker_id, display_name, harnesses_json) VALUES ('w1', 'W', '[\"claude-acpx\"]');
    INSERT INTO loop.harness_jobs (job_id, job_kind, harness, agent_id, thread_id, prompt_text)
      VALUES ('hj-00000001', 'chat', 'claude-acpx', 'a1', 'ct-00000001', 'p');
    UPDATE loop.harness_jobs SET status = 'claimed', claimed_by = 'w1', lease_expires_at = now(), heartbeat_at = now();
    UPDATE loop.harness_workers SET status = 'busy', active_job_id = 'hj-00000001', last_heartbeat_at = now();
    UPDATE loop.harness_jobs SET status = 'completed', result_text = 'r', tokens_in = 1, tokens_out = 2, completed_at = now();
    UPDATE loop.harness_workers SET status = 'online', active_job_id = NULL;"
  refused facts_loader "UPDATE loop.runs SET lease_owner = 'bad owner' WHERE run_id = 'r3'" "runs_lease_owner_check"
  refused facts_loader "INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, secret_ref)
    VALUES ('h2', 'H', 'acpx_harness', 'acpx://claude-acpx', 'env:KEY')" "workbench_providers_harness_keyless"
  refused facts_loader "INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url)
    VALUES ('h2', 'H', 'openai', 'acpx://claude-acpx')" "workbench_providers_harness_keyless"
  refused facts_loader "INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url)
    VALUES ('h2', 'H', 'acpx_harness', 'acpx://other')" "workbench_providers_harness_keyless"
  refused facts_loader "INSERT INTO loop.harness_workers (worker_id, display_name, host_label) VALUES ('w2', 'W', '123')" \
    "harness_workers_host_label_check"
  refused facts_loader "INSERT INTO loop.harness_jobs (job_id, job_kind, harness, agent_id, prompt_text, status)
    VALUES ('hj-00000002', 'chat', 'claude-acpx', 'a1', 'p', 'running')" "harness_jobs_check"
  refused facts_loader "INSERT INTO loop.harness_jobs (job_id, job_kind, harness, agent_id, prompt_text, status)
    VALUES ('hj-00000002', 'chat', 'claude-acpx', 'a1', 'p', 'expired')" "harness_jobs_check1"
  for t in harness_workers harness_jobs; do
    refused facts_loader "DELETE FROM loop.$t" "permission denied for table $t"
    refused facts_loader "TRUNCATE loop.$t" "permission denied for table $t"
    refused stranger "SELECT * FROM loop.$t" "permission denied for schema loop"
  done
  [[ $(q facts_reader -c "SELECT count(*) FROM loop.harness_workers") == 1 ]] || { echo "loop-schema: facts_reader does not read harness_workers" >&2; exit 1; }
  refused facts_reader "SELECT * FROM loop.harness_jobs" "permission denied for table harness_jobs"
  [[ $(q postgres -c "SELECT count(*) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
      WHERE has_table_privilege('facts_reader', 'loop.harness_jobs', p)") == 0 ]] || { echo "loop-schema: facts_reader reaches loop.harness_jobs" >&2; exit 1; }
  [[ $(q postgres -c "SELECT count(*) FROM information_schema.column_privileges
      WHERE table_schema = 'loop' AND table_name = 'harness_jobs' AND grantee IN ('facts_reader', 'PUBLIC')") == 0 ]] ||
    { echo "loop-schema: facts_reader reaches a column of loop.harness_jobs" >&2; exit 1; }
  # The REVOKE is what keeps the jobs from facts_reader: without it (in a transaction rolled back) the blanket SELECT reaches them.
  sed '/^REVOKE ALL ON loop.harness_jobs FROM facts_reader;$/d' "$c1/apps/facts-db/files/loop-schema.sql" > "$tmp/loop-schema-no-revoke.sql"
  [[ $(diff "$c1/apps/facts-db/files/loop-schema.sql" "$tmp/loop-schema-no-revoke.sql" | grep -c '^<') == 1 ]] ||
    { echo "loop-schema: the harness_jobs REVOKE is not one line of the file" >&2; exit 1; }
  [[ $( { echo 'BEGIN;'; cat "$tmp/loop-schema-no-revoke.sql";
          echo "SELECT has_table_privilege('facts_reader', 'loop.harness_jobs', 'SELECT'); ROLLBACK;"; } |
        psql -X -q -At -v ON_ERROR_STOP=1 -U postgres -d facts | tail -n 1) == t ]] ||
    { echo "loop-schema: without the REVOKE facts_reader should read loop.harness_jobs" >&2; exit 1; }
  [[ $(q postgres -c "SELECT has_table_privilege('facts_reader', 'loop.harness_jobs', 'SELECT')") == f ]] ||
    { echo "loop-schema: the mutation was not rolled back" >&2; exit 1; }
  # Spec 0045: a provider's key in the workbench's own vault (vault:providers/<slug>), a connector's under
  # vault:connectors/<slug>, never the other's folder, a path or a key; a `secret` change row records a vault write.
  q facts_loader -c "INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, secret_ref, key_hint)
      VALUES ('p3', 'P', 'anthropic', 'https://example.invalid', 'vault:providers/p3', '...abcd');
    INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url, secret_ref)
      VALUES ('c3', 'C', 'grafana', 'https://example.invalid', 'vault:connectors/c3');
    UPDATE loop.workbench_providers SET secret_ref = 'env:P3_KEY' WHERE provider_id = 'p3';
    UPDATE loop.workbench_providers SET secret_ref = 'vault:providers/p3-b_2' WHERE provider_id = 'p3';
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor, summary) VALUES ('secret', 'providers/p3', 'updated', 'owner', 'secret saved');
    DELETE FROM loop.workbench_providers WHERE provider_id = 'p3'; DELETE FROM loop.workbench_connectors WHERE id = 'c3';"
  for r in vault:connectors/p4 vault:providers/../p4 vault:providers/P4 vault:providers/sk-abc vault:providers/a/b \
    "vault:providers/$(printf 'a%.0s' {1..65})"; do
    refused facts_loader "INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, secret_ref)
      VALUES ('p4', 'P', 'openai', 'https://example.invalid', '$r')" "workbench_providers_no_key"
  done
  for r in vault:providers/c4 vault:connectors/../c4 vault:connectors/ghp_abc vault:connectors/-c4; do
    refused facts_loader "INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url, secret_ref)
      VALUES ('c4', 'C', 'grafana', 'https://example.invalid', '$r')" "workbench_connectors_no_key"
  done
  # The column's own shape, put back with vault: in it, still bounds a reference no_key takes: at most 128 characters.
  long="openbao:$(printf 'ab/%.0s' {1..45})ab"
  refused facts_loader "INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, secret_ref)
    VALUES ('p4', 'P', 'openai', 'https://example.invalid', '$long')" "workbench_providers_secret_ref_check"
  refused facts_loader "INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url, secret_ref)
    VALUES ('c4', 'C', 'grafana', 'https://example.invalid', '$long')" "workbench_connectors_secret_ref_check"
  refused facts_loader "INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('vault', 'p3', 'created', 'owner')" \
    "workbench_changes_entity_kind_check"
  [[ $(q facts_reader -c "SELECT count(*) FROM loop.workbench_changes WHERE entity_kind = 'secret'") == 1 ]] ||
    { echo "loop-schema: the secret change row is missing" >&2; exit 1; }
  # Spec 0045: the ontology projection, replaced whole by loop-engine: facts_loader reads, adds, edits and deletes it (never
  # TRUNCATE), facts_reader reads it, and a predicate's object may be a scalar.
  q facts_loader -c "INSERT INTO loop.ontology_meta (version, sha256, kind_count, predicate_count) VALUES ('1', '$h', 1, 1);
    INSERT INTO loop.ontology_kinds (kind, label, description, version) VALUES ('host', 'Host', 'A machine', '1');
    INSERT INTO loop.ontology_predicates (predicate, subject_kinds_json, object_kinds_json, cardinality, description, version)
      VALUES ('runs', '[\"host\"]', '[\"service\"]', 'many', 'd', '1');
    INSERT INTO loop.ontology_predicates (predicate, subject_kinds_json, object_kinds_json, object_scalar, cardinality, description, version)
      VALUES ('has_status', '[\"host\"]', '\"string\"', true, 'one', 'd', '1');
    UPDATE loop.ontology_meta SET predicate_count = 2, synced_at = now(); UPDATE loop.ontology_kinds SET label = 'Machine';
    DELETE FROM loop.ontology_predicates WHERE predicate = 'runs';"
  [[ $(q facts_reader -c "SELECT string_agg(format('%s:%s', predicate, object_scalar), ' ' ORDER BY predicate) FROM loop.ontology_predicates") \
    == "has_status:t" ]] || { echo "loop-schema: facts_reader does not read the ontology's predicates" >&2; exit 1; }
  [[ $(q facts_reader -c "SELECT (SELECT count(*) FROM loop.ontology_meta) + (SELECT count(*) FROM loop.ontology_kinds)") == 2 ]] ||
    { echo "loop-schema: facts_reader does not read the ontology" >&2; exit 1; }
  [[ $(q postgres -c "SELECT pg_get_expr(adbin, adrelid) FROM pg_attrdef WHERE adrelid = 'loop.ontology_predicates'::regclass
      AND adnum = (SELECT attnum FROM pg_attribute WHERE attrelid = 'loop.ontology_predicates'::regclass AND attname = 'object_scalar')") \
    == false ]] || { echo "loop-schema: object_scalar does not default to false" >&2; exit 1; }
  refused facts_loader "INSERT INTO loop.ontology_kinds (kind, label, description, version) VALUES ('Host', 'H', 'd', '1')" \
    "ontology_kinds_kind_check"
  refused facts_loader "INSERT INTO loop.ontology_meta (version, sha256, kind_count, predicate_count) VALUES ('2', 'x', 0, 0)" \
    "ontology_meta_sha256_check"
  refused facts_loader "INSERT INTO loop.ontology_predicates (predicate, subject_kinds_json, object_kinds_json, cardinality, description, version)
    VALUES ('p', '{}', '[]', 'one', 'd', '1')" "ontology_predicates_subject_kinds_json_check"
  refused facts_loader "INSERT INTO loop.ontology_predicates (predicate, subject_kinds_json, object_kinds_json, cardinality, description, version)
    VALUES ('p', '[]', '[]', 'some', 'd', '1')" "ontology_predicates_cardinality_check"
  refused facts_loader "INSERT INTO loop.ontology_predicates (predicate, subject_kinds_json, object_kinds_json, object_scalar, cardinality, description, version)
    VALUES ('p', '[]', '[]', NULL, 'one', 'd', '1')" "object_scalar"
  for t in ontology_meta ontology_kinds ontology_predicates; do
    refused facts_loader "TRUNCATE loop.$t" "permission denied for table $t"
    refused facts_reader "DELETE FROM loop.$t" "read-only transaction"
    refused stranger "SELECT * FROM loop.$t" "permission denied for schema loop"
    [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
        WHERE has_table_privilege('facts_reader', 'loop.$t', p)") == SELECT ]] || { echo "loop-schema: facts_reader's rights on loop.$t" >&2; exit 1; }
    [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
        WHERE has_table_privilege('facts_loader', 'loop.$t', p)") == DELETE,INSERT,SELECT,UPDATE ]] ||
      { echo "loop-schema: facts_loader's rights on loop.$t" >&2; exit 1; }
  done
  # Spec 0046: an agent's bound connectors, a connector's action and a box's launch, command and stop in the change trail,
  # and the boxes. facts_loader reads, launches and changes executions (never DELETE: a box is stopped) and only appends
  # events; facts_reader reads the executions and nothing of the events: a box's log and terminal lines are read only
  # through loop-engine.
  q facts_loader -c "INSERT INTO loop.workbench_agents (agent_id, display_name, handle, connector_ids_json) VALUES ('a6', 'A', '@a6', '[\"c6\"]');
    UPDATE loop.workbench_agents SET connector_ids_json = '[]' WHERE agent_id = 'a6'; DELETE FROM loop.workbench_agents WHERE agent_id = 'a6';
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor, summary) VALUES ('connector', 'c6', 'executed', 'owner', 'list_prs ok 12 ms');
    INSERT INTO loop.box_executions (box_id, agent_id, target, k8s_namespace, k8s_job_name, created_by, dry_run)
      VALUES ('bx-0123456789abcdef', 'builder', 'c1', 'hub-agents', 'hub-box-builder-01234567', 'owner', false);
    UPDATE loop.box_executions SET status = 'running', pod_name = 'hub-box-builder-01234567-x1', started_at = now(), log_lines_read = 2;
    INSERT INTO loop.box_events (box_id, kind, line) VALUES ('bx-0123456789abcdef', 'lifecycle', 'queued'),
      ('bx-0123456789abcdef', 'stdout', 'hello'), ('bx-0123456789abcdef', 'terminal', '\$ ls');
    UPDATE loop.box_executions SET status = 'stopped', exit_code = 0, finished_at = now();
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor, summary) VALUES ('box', 'bx-0123456789abcdef', 'updated', 'owner', 'stopped');"
  [[ $(q postgres -c "SELECT pg_get_expr(adbin, adrelid) FROM pg_attrdef WHERE adrelid = 'loop.workbench_agents'::regclass
      AND adnum = (SELECT attnum FROM pg_attribute WHERE attrelid = 'loop.workbench_agents'::regclass AND attname = 'connector_ids_json')") \
    == "'[]'::text" ]] || { echo "loop-schema: connector_ids_json does not default to []" >&2; exit 1; }
  refused facts_loader "INSERT INTO loop.workbench_agents (agent_id, display_name, handle, connector_ids_json) VALUES ('a7', 'A', '@a7', '{}')" \
    "workbench_agents_connector_ids_json_check"
  refused facts_loader "INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('box', 'b', 'ran', 'owner')" \
    "workbench_changes_op_check"
  refused facts_loader "INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('pod', 'b', 'created', 'owner')" \
    "workbench_changes_entity_kind_check"
  refused facts_loader "INSERT INTO loop.box_executions (box_id, agent_id, target, k8s_namespace, k8s_job_name, created_by)
    VALUES ('bx-xyz', 'builder', 'c1', 'hub-agents', 'j', 'owner')" "box_executions_box_id_check"
  refused facts_loader "INSERT INTO loop.box_executions (box_id, agent_id, target, k8s_namespace, k8s_job_name, created_by)
    VALUES ('bx-00000001', 'builder', 'aws', 'hub-agents', 'j', 'owner')" "box_executions_target_check"
  refused facts_loader "INSERT INTO loop.box_executions (box_id, agent_id, target, k8s_namespace, k8s_job_name, created_by)
    VALUES ('bx-00000001', 'builder', 'c1', 'Hub_Agents', 'j', 'owner')" "box_executions_k8s_namespace_check"
  refused facts_loader "INSERT INTO loop.box_executions (box_id, agent_id, target, k8s_namespace, k8s_job_name, created_by, status)
    VALUES ('bx-00000001', 'builder', 'c1', 'hub-agents', 'j', 'owner', 'failed')" "box_executions_check"
  refused facts_loader "INSERT INTO loop.box_events (box_id, kind, line) VALUES ('bx-0123456789abcdef', 'shell', 'x')" "box_events_kind_check"
  refused facts_loader "INSERT INTO loop.box_events (box_id, kind, line) VALUES ('bx-0123456789abcdef', 'stdout', repeat('x', 4001))" \
    "box_events_line_check"
  refused facts_loader "INSERT INTO loop.box_events (box_id, kind, line) VALUES ('bx-00000000', 'stdout', 'x')" "box_events_box_id_fkey"
  refused postgres "UPDATE loop.box_events SET line = 'x'" "loop.box_events is append-only"
  refused postgres "DELETE FROM loop.box_events" "loop.box_events is append-only"
  refused postgres "TRUNCATE loop.box_events" "loop.box_events is append-only"
  refused postgres "DELETE FROM loop.box_executions" "box_events_box_id_fkey"
  for t in box_executions box_events; do
    refused facts_loader "DELETE FROM loop.$t" "permission denied for table $t"
    refused facts_loader "TRUNCATE loop.$t" "permission denied for table $t"
    refused stranger "SELECT * FROM loop.$t" "permission denied for schema loop"
  done
  refused facts_loader "UPDATE loop.box_events SET line = 'x'" "permission denied for table box_events"
  [[ $(q facts_reader -c "SELECT string_agg(format('%s:%s', box_id, status), ' ') FROM loop.box_executions") == bx-0123456789abcdef:stopped ]] ||
    { echo "loop-schema: facts_reader does not read box_executions" >&2; exit 1; }
  [[ $(q facts_loader -c "SELECT count(*) FROM loop.box_events") == 3 ]] || { echo "loop-schema: box_events lost a row" >&2; exit 1; }
  refused facts_reader "SELECT * FROM loop.box_events" "permission denied for table box_events"
  refused facts_reader "SELECT line FROM loop.box_events" "permission denied for table box_events"
  [[ $(q postgres -c "SELECT count(*) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
      WHERE has_table_privilege('facts_reader', 'loop.box_events', p)") == 0 ]] || { echo "loop-schema: facts_reader reaches loop.box_events" >&2; exit 1; }
  [[ $(q postgres -c "SELECT count(*) FROM information_schema.column_privileges
      WHERE table_schema = 'loop' AND table_name = 'box_events' AND grantee IN ('facts_reader', 'PUBLIC', 'stranger')") == 0 ]] ||
    { echo "loop-schema: a column of loop.box_events is reachable" >&2; exit 1; }
  # The REVOKE is what keeps the box events from facts_reader: without it (in a transaction rolled back) the blanket SELECT
  # reaches them.
  sed '/^REVOKE ALL ON loop.box_events FROM facts_reader;$/d' "$c1/apps/facts-db/files/loop-schema.sql" > "$tmp/loop-schema-no-box-revoke.sql"
  [[ $(diff "$c1/apps/facts-db/files/loop-schema.sql" "$tmp/loop-schema-no-box-revoke.sql" | grep -c '^<') == 1 ]] ||
    { echo "loop-schema: the box_events REVOKE is not one line of the file" >&2; exit 1; }
  [[ $( { echo 'BEGIN;'; cat "$tmp/loop-schema-no-box-revoke.sql";
          echo "SELECT has_table_privilege('facts_reader', 'loop.box_events', 'SELECT'); ROLLBACK;"; } |
        psql -X -q -At -v ON_ERROR_STOP=1 -U postgres -d facts | tail -n 1) == t ]] ||
    { echo "loop-schema: without the REVOKE facts_reader should read loop.box_events" >&2; exit 1; }
  [[ $(q postgres -c "SELECT has_table_privilege('facts_reader', 'loop.box_events', 'SELECT')") == f ]] ||
    { echo "loop-schema: the mutation was not rolled back" >&2; exit 1; }
  # Spec 0047: a provider's lane and a provider's and model's measured speed, a scheduled trigger's change row, and the
  # scheduled triggers. facts_loader reads, makes, changes and deletes triggers (no TRUNCATE) and claims a due one by compare
  # and set on next_run_at; facts_reader reads them (a payload holds no key) and nothing more; no trigger guards them.
  q facts_loader -c "INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, lane, tokens_per_sec, measured_at)
      VALUES ('p7', 'P', 'openai', 'https://example.invalid', 'open_weight_fast', 812.50, now());
    INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, lane)
      VALUES ('p8', 'P', 'acpx_harness', 'acpx://claude-acpx', 'subscription');
    INSERT INTO loop.workbench_models (model_id, provider_id, display_name, latency_ms, tokens_per_sec, measured_at)
      VALUES ('m7', 'p7', 'M', 240, 812.50, now());
    UPDATE loop.workbench_providers SET lane = NULL WHERE provider_id = 'p8';
    UPDATE loop.workbench_models SET latency_ms = 0, tokens_per_sec = 0 WHERE model_id = 'm7';
    INSERT INTO loop.scheduled_triggers (schedule_id, name, graph_id, agent_id, interval_seconds, payload_json, enabled, next_run_at, created_by)
      VALUES ('sch-0123456789abcdef', 'Contradictions', 'contradiction-resolve.json', 'builder', 3600,
              '{\"inputs\": {}, \"dry_run\": true}', true, now() - interval '1 minute', 'owner'),
             ('sch-00000000000000ff', 'Off', 'error-recovery.json', NULL, 60, '{}', false, NULL, 'owner');
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('schedule', 'sch-0123456789abcdef', 'created', 'owner');
    DELETE FROM loop.scheduled_triggers WHERE schedule_id = 'sch-00000000000000ff';"
  # The claim: an UPDATE naming the next_run_at it read wins once; a second tick that read the same value finds no row.
  due=$(q facts_loader -c "SELECT next_run_at FROM loop.scheduled_triggers WHERE schedule_id = 'sch-0123456789abcdef' AND next_run_at <= now()")
  [[ -n $due ]] || { echo "loop-schema: the enabled trigger is not due" >&2; exit 1; }
  claim="UPDATE loop.scheduled_triggers SET next_run_at = next_run_at + interval '1 hour', last_run_at = now(), last_run_id = 'run-1'
    WHERE schedule_id = 'sch-0123456789abcdef' AND next_run_at = '$due' RETURNING schedule_id"
  [[ $(q facts_loader -c "$claim") == sch-0123456789abcdef ]] || { echo "loop-schema: the first claim did not win" >&2; exit 1; }
  [[ -z $(q facts_loader -c "$claim") ]] || { echo "loop-schema: a second claim of one firing won" >&2; exit 1; }
  refused facts_loader "UPDATE loop.workbench_providers SET lane = 'subscription' WHERE provider_id = 'p7'" "workbench_providers_lane_kind"
  refused facts_loader "UPDATE loop.workbench_providers SET lane = 'api' WHERE provider_id = 'p8'" "workbench_providers_lane_kind"
  refused facts_loader "UPDATE loop.workbench_providers SET lane = 'fast' WHERE provider_id = 'p7'" "workbench_providers_lane_check"
  refused facts_loader "UPDATE loop.workbench_providers SET tokens_per_sec = -1 WHERE provider_id = 'p7'" "workbench_providers_tokens_per_sec_check"
  refused facts_loader "UPDATE loop.workbench_models SET latency_ms = -1" "workbench_models_latency_ms_check"
  refused facts_loader "UPDATE loop.workbench_models SET tokens_per_sec = -0.5" "workbench_models_tokens_per_sec_check"
  refused facts_loader "INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('cron', 's', 'created', 'owner')" \
    "workbench_changes_entity_kind_check"
  st="INSERT INTO loop.scheduled_triggers (schedule_id, name, graph_id, interval_seconds, payload_json, enabled, next_run_at, created_by)"
  refused facts_loader "$st VALUES ('sch-xyz', 'N', 'g.json', 60, '{}', false, NULL, 'o')" "scheduled_triggers_schedule_id_check"
  refused facts_loader "$st VALUES ('sch-00000001', 'N', '../g.json', 60, '{}', false, NULL, 'o')" "scheduled_triggers_graph_id_check"
  refused facts_loader "$st VALUES ('sch-00000001', 'N', 'g.yaml', 60, '{}', false, NULL, 'o')" "scheduled_triggers_graph_id_check"
  refused facts_loader "$st VALUES ('sch-00000001', 'N', 'g.json', 59, '{}', false, NULL, 'o')" "scheduled_triggers_interval_seconds_check"
  refused facts_loader "$st VALUES ('sch-00000001', 'N', 'g.json', 604801, '{}', false, NULL, 'o')" "scheduled_triggers_interval_seconds_check"
  refused facts_loader "$st VALUES ('sch-00000001', 'N', 'g.json', 60, '[]', false, NULL, 'o')" "scheduled_triggers_payload_json_check"
  refused facts_loader "$st VALUES ('sch-00000001', 'N', 'g.json', 60, '{}', true, NULL, 'o')" "scheduled_triggers_check"
  refused facts_loader "$st VALUES ('sch-00000001', 'N', 'g.json', 60, '{}', false, now(), 'o')" "scheduled_triggers_check"
  refused facts_loader "UPDATE loop.scheduled_triggers SET last_error = repeat('x', 501)" "scheduled_triggers_last_error_check"
  refused facts_loader "TRUNCATE loop.scheduled_triggers" "permission denied for table scheduled_triggers"
  refused facts_reader "DELETE FROM loop.scheduled_triggers" "read-only transaction"
  refused stranger "SELECT * FROM loop.scheduled_triggers" "permission denied for schema loop"
  [[ $(q facts_reader -c "SELECT string_agg(format('%s:%s:%s:%s', schedule_id, enabled, last_run_id, payload_json::jsonb->>'dry_run'), ' ')
      FROM loop.scheduled_triggers") == sch-0123456789abcdef:t:run-1:true ]] ||
    { echo "loop-schema: facts_reader does not read the scheduled triggers" >&2; exit 1; }
  [[ $(q facts_reader -c "SELECT string_agg(format('%s:%s:%s', provider_id, coalesce(lane, '-'), coalesce(tokens_per_sec::text, '-')), ' ' ORDER BY provider_id)
      FROM loop.workbench_providers") == "p7:open_weight_fast:812.50 p8:-:-" ]] ||
    { echo "loop-schema: facts_reader does not read the providers' lanes" >&2; exit 1; }
  [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
      WHERE has_table_privilege('facts_reader', 'loop.scheduled_triggers', p)") == SELECT ]] ||
    { echo "loop-schema: facts_reader's rights on loop.scheduled_triggers" >&2; exit 1; }
  [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
      WHERE has_table_privilege('facts_loader', 'loop.scheduled_triggers', p)") == DELETE,INSERT,SELECT,UPDATE ]] ||
    { echo "loop-schema: facts_loader's rights on loop.scheduled_triggers" >&2; exit 1; }
  [[ $(q postgres -c "SELECT count(*) FROM pg_trigger WHERE tgrelid = 'loop.scheduled_triggers'::regclass AND NOT tgisinternal") == 0 ]] ||
    { echo "loop-schema: a trigger guards loop.scheduled_triggers" >&2; exit 1; }
  q facts_loader -c "DELETE FROM loop.workbench_models WHERE model_id = 'm7'; DELETE FROM loop.workbench_providers WHERE provider_id IN ('p7', 'p8')"
  # Spec 0049: the four new connector kinds, a skill source's change row, and the skill sources. facts_loader reads, adds,
  # changes and deletes sources (no TRUNCATE); facts_reader reads them (a URL and ref or a skill's text, never a key) and
  # nothing more; no trigger guards them.
  q facts_loader -c "INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url)
      VALUES ('c9a', 'C', 'openbao', 'https://example.invalid'), ('c9b', 'C', 'kubernetes', 'https://example.invalid'),
             ('c9c', 'C', 'paperclip', 'https://example.invalid'), ('c9d', 'C', 'tailscale', 'https://example.invalid');
    INSERT INTO loop.skill_sources (source_id, name, kind, repo_url, ref, description, created_by)
      VALUES ('src-0123456789abcdef', 'Marketplace', 'git_marketplace', 'https://git.example.com/marketplace', 'main', 'd', 'owner'),
             ('src-00000000000000aa', 'Plugins', 'plugin_repo', 'https://git.example.com/plugins', NULL, '', 'owner');
    INSERT INTO loop.skill_sources (source_id, name, kind, skill_markdown, created_by)
      VALUES ('src-00000000000000bb', 'Custom', 'custom_skill', '# A skill', 'owner'),
             ('src-00000000000000ff', 'Gone', 'custom_skill', '# Gone', 'owner');
    UPDATE loop.skill_sources SET enabled = false, updated_at = now() WHERE source_id = 'src-00000000000000aa';
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('skill_source', 'src-0123456789abcdef', 'created', 'owner');
    DELETE FROM loop.skill_sources WHERE source_id = 'src-00000000000000ff';
    DELETE FROM loop.workbench_connectors WHERE id IN ('c9a', 'c9b', 'c9c', 'c9d');"
  refused facts_loader "INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url) VALUES ('c9e', 'C', 'vault', 'https://example.invalid')" \
    "workbench_connectors_kind_check"
  refused facts_loader "INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('skill', 's', 'created', 'owner')" \
    "workbench_changes_entity_kind_check"
  ss="INSERT INTO loop.skill_sources (source_id, name, kind, repo_url, ref, skill_markdown, created_by)"
  refused facts_loader "$ss VALUES ('src-xyz', 'N', 'plugin_repo', 'https://h/r', NULL, NULL, 'o')" "skill_sources_source_id_check"
  refused facts_loader "$ss VALUES ('src-00000001', 'N', 'npm', 'https://h/r', NULL, NULL, 'o')" "skill_sources_kind_check"
  refused facts_loader "$ss VALUES ('src-00000001', 'N', 'plugin_repo', 'http://h/r', NULL, NULL, 'o')" "skill_sources_repo_url_check"
  refused facts_loader "$ss VALUES ('src-00000001', 'N', 'plugin_repo', 'https://h/r', 'a b', NULL, 'o')" "skill_sources_ref_check"
  refused facts_loader "$ss VALUES ('src-00000001', 'N', 'plugin_repo', NULL, NULL, NULL, 'o')" "skill_sources_check"
  refused facts_loader "$ss VALUES ('src-00000001', 'N', 'plugin_repo', 'https://h/r', NULL, '# s', 'o')" "skill_sources_check"
  refused facts_loader "$ss VALUES ('src-00000001', 'N', 'custom_skill', NULL, NULL, NULL, 'o')" "skill_sources_check"
  refused facts_loader "$ss VALUES ('src-00000001', 'N', 'custom_skill', 'https://h/r', NULL, '# s', 'o')" "skill_sources_check"
  refused facts_loader "$ss VALUES ('src-00000001', 'N', 'custom_skill', NULL, 'main', '# s', 'o')" "skill_sources_check"
  refused facts_loader "$ss VALUES ('src-00000001', 'N', 'custom_skill', NULL, NULL, '', 'o')" "skill_sources_skill_markdown_check"
  refused facts_loader "UPDATE loop.skill_sources SET description = repeat('x', 1001)" "skill_sources_description_check"
  refused facts_loader "TRUNCATE loop.skill_sources" "permission denied for table skill_sources"
  refused facts_reader "DELETE FROM loop.skill_sources" "read-only transaction"
  refused stranger "SELECT * FROM loop.skill_sources" "permission denied for schema loop"
  [[ $(q facts_reader -c "SELECT string_agg(format('%s:%s:%s', source_id, kind, enabled), ' ' ORDER BY source_id)
      FROM loop.skill_sources") == "src-00000000000000aa:plugin_repo:f src-00000000000000bb:custom_skill:t src-0123456789abcdef:git_marketplace:t" ]] ||
    { echo "loop-schema: facts_reader does not read the skill sources" >&2; exit 1; }
  [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
      WHERE has_table_privilege('facts_reader', 'loop.skill_sources', p)") == SELECT ]] ||
    { echo "loop-schema: facts_reader's rights on loop.skill_sources" >&2; exit 1; }
  [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
      WHERE has_table_privilege('facts_loader', 'loop.skill_sources', p)") == DELETE,INSERT,SELECT,UPDATE ]] ||
    { echo "loop-schema: facts_loader's rights on loop.skill_sources" >&2; exit 1; }
  [[ $(q postgres -c "SELECT count(*) FROM pg_trigger WHERE tgrelid = 'loop.skill_sources'::regclass AND NOT tgisinternal") == 0 ]] ||
    { echo "loop-schema: a trigger guards loop.skill_sources" >&2; exit 1; }
  # Spec 0050: a box template's change row, and the box templates. facts_loader reads, adds, changes and deletes them (no
  # TRUNCATE); facts_reader reads them (an image, an argv command, bounds and an egress policy, never a key) and nothing
  # more; no trigger guards them. The image is the server's own stock Python image and digest.
  img=docker.io/library/python:3.12.12-slim-bookworm@sha256:593bd06efe90efa80dc4eee3948be7c0fde4134606dd40d8dd8dbcade98e669c
  q facts_loader -c "INSERT INTO loop.box_templates (template_id, name, base_image, created_by)
      VALUES ('bt-0123456789abcdef', 'Default', '$img', 'owner');
    INSERT INTO loop.box_templates (template_id, name, description, base_image, command_json, cpu_millicores, memory_mb,
                                    ephemeral_mb, timeout_seconds, egress_policy, allowed_hosts_json, connector_ids_json, created_by)
      VALUES ('bt-00000000000000aa', 'Fetch', 'd', '$img', '[\"sleep\",\"600\"]', 1000, 1024, 2048, 7200, 'https_allowlist',
              '[\"example.com\"]', '[\"c1\"]', 'owner'),
             ('bt-00000000000000bb', 'Sealed', '', '$img', '[\"sleep\",\"60\"]', 100, 128, 128, 60, 'deny_all', '[]', '[]', 'owner'),
             ('bt-00000000000000ff', 'Gone', '', '$img', '[\"sleep\",\"60\"]', 100, 128, 128, 60, 'deny_all', '[]', '[]', 'owner');
    UPDATE loop.box_templates SET cpu_millicores = 4000, updated_at = now() WHERE template_id = 'bt-00000000000000aa';
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('box_template', 'bt-0123456789abcdef', 'created', 'owner');
    DELETE FROM loop.box_templates WHERE template_id = 'bt-00000000000000ff';"
  [[ $(q facts_reader -c "SELECT format('%s:%s:%s:%s:%s:%s:%s', command_json, cpu_millicores, memory_mb, ephemeral_mb, timeout_seconds,
      egress_policy, allowed_hosts_json) FROM loop.box_templates WHERE template_id = 'bt-0123456789abcdef'") == \
     '["sleep","1800"]:500:512:1024:1800:loop_engine_only:[]' ]] ||
    { echo "loop-schema: a box template's defaults" >&2; exit 1; }
  bt="INSERT INTO loop.box_templates (template_id, name, base_image, command_json, cpu_millicores, memory_mb, ephemeral_mb,
                                      timeout_seconds, egress_policy, allowed_hosts_json, connector_ids_json, created_by)"
  ok="'[\"sleep\",\"60\"]', 500, 512, 1024, 1800"
  refused facts_loader "$bt VALUES ('bt-xyz', 'N', '$img', $ok, 'deny_all', '[]', '[]', 'o')" "box_templates_template_id_check"
  refused facts_loader "$bt VALUES ('bt-0000000000000001', 'Default', '$img', $ok, 'deny_all', '[]', '[]', 'o')" "box_templates_name_key"
  refused facts_loader "$bt VALUES ('bt-0000000000000001', '', '$img', $ok, 'deny_all', '[]', '[]', 'o')" "box_templates_name_check"
  refused facts_loader "$bt VALUES ('bt-0000000000000001', 'N', 'docker.io/library/python:3.12', $ok, 'deny_all', '[]', '[]', 'o')" \
    "box_templates_base_image_check"
  refused facts_loader "$bt VALUES ('bt-0000000000000001', 'N', '$img', 'sleep 60', 500, 512, 1024, 1800, 'deny_all', '[]', '[]', 'o')" \
    "box_templates_command_json_check"
  refused facts_loader "$bt VALUES ('bt-0000000000000001', 'N', '$img', '[\"sleep\"]', 99, 512, 1024, 1800, 'deny_all', '[]', '[]', 'o')" \
    "box_templates_cpu_millicores_check"
  refused facts_loader "$bt VALUES ('bt-0000000000000001', 'N', '$img', '[\"sleep\"]', 500, 8193, 1024, 1800, 'deny_all', '[]', '[]', 'o')" \
    "box_templates_memory_mb_check"
  refused facts_loader "$bt VALUES ('bt-0000000000000001', 'N', '$img', '[\"sleep\"]', 500, 512, 10241, 1800, 'deny_all', '[]', '[]', 'o')" \
    "box_templates_ephemeral_mb_check"
  refused facts_loader "$bt VALUES ('bt-0000000000000001', 'N', '$img', '[\"sleep\"]', 500, 512, 1024, 7201, 'deny_all', '[]', '[]', 'o')" \
    "box_templates_timeout_seconds_check"
  refused facts_loader "$bt VALUES ('bt-0000000000000001', 'N', '$img', $ok, 'allow_all', '[]', '[]', 'o')" "box_templates_egress_policy_check"
  refused facts_loader "$bt VALUES ('bt-0000000000000001', 'N', '$img', $ok, 'deny_all', '{}', '[]', 'o')" "box_templates_allowed_hosts_json_check"
  refused facts_loader "$bt VALUES ('bt-0000000000000001', 'N', '$img', $ok, 'deny_all', '[]', 'c1', 'o')" "box_templates_connector_ids_json_check"
  refused facts_loader "$bt VALUES ('bt-0000000000000001', 'N', '$img', $ok, 'https_allowlist', '[]', '[]', 'o')" "box_templates_check"
  refused facts_loader "$bt VALUES ('bt-0000000000000001', 'N', '$img', $ok, 'deny_all', '[\"example.com\"]', '[]', 'o')" "box_templates_check"
  refused facts_loader "$bt VALUES ('bt-0000000000000001', 'N', '$img', $ok, 'deny_all', '[]', '[]', '')" "box_templates_created_by_check"
  refused facts_loader "UPDATE loop.box_templates SET description = repeat('x', 1001)" "box_templates_description_check"
  refused facts_loader "TRUNCATE loop.box_templates" "permission denied for table box_templates"
  refused facts_reader "DELETE FROM loop.box_templates" "read-only transaction"
  refused stranger "SELECT * FROM loop.box_templates" "permission denied for schema loop"
  [[ $(q facts_reader -c "SELECT string_agg(format('%s:%s:%s', template_id, egress_policy, cpu_millicores), ' ' ORDER BY template_id)
      FROM loop.box_templates") == "bt-00000000000000aa:https_allowlist:4000 bt-00000000000000bb:deny_all:100 bt-0123456789abcdef:loop_engine_only:500" ]] ||
    { echo "loop-schema: facts_reader does not read the box templates" >&2; exit 1; }
  [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
      WHERE has_table_privilege('facts_reader', 'loop.box_templates', p)") == SELECT ]] ||
    { echo "loop-schema: facts_reader's rights on loop.box_templates" >&2; exit 1; }
  [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
      WHERE has_table_privilege('facts_loader', 'loop.box_templates', p)") == DELETE,INSERT,SELECT,UPDATE ]] ||
    { echo "loop-schema: facts_loader's rights on loop.box_templates" >&2; exit 1; }
  [[ $(q postgres -c "SELECT count(*) FROM pg_trigger WHERE tgrelid = 'loop.box_templates'::regclass AND NOT tgisinternal") == 0 ]] ||
    { echo "loop-schema: a trigger guards loop.box_templates" >&2; exit 1; }
  # Specs 0056, 0057 and 0059 (central-hub-app 374f43ca, unchanged at f4f62d08): a child run parked on its children, the effect ledger, the runs'
  # messages, the ontology versions and their history, and the connector approvals. loop-engine (facts_loader) adds each
  # and changes it only the one way its trigger allows; facts_reader reads the effects and the ontology, never the
  # messages or the approvals; nobody deletes or truncates any of them.
  q facts_loader -c "INSERT INTO loop.runs (run_id, graph_id, graph_sha256, inputs, status, created_at, updated_at, parent_run_id)
      VALUES ('rc1', 'task-dag-execute.json', '$h', '{}', 'WAITING_CHILDREN', now(), now(), 'r1');
    INSERT INTO loop.effect_ledger (effect_id, run_id, effect_kind, target_ref, payload_json, status, created_at)
      VALUES ('fx-000000000000000000000001', 'rc1', 'child_run', 'r1', '{}', 'applied', now()),
             ('fx-000000000000000000000002', 'rc1', 'ontology_change', 'ov-000000000000000000000001', '{}', 'recorded', now());
    UPDATE loop.effect_ledger SET status = 'compensated', compensated_by = 'r1' WHERE effect_id = 'fx-000000000000000000000001';
    INSERT INTO loop.agent_messages (message_id, from_run_id, to_run_id, channel, message_type, payload_json, created_at)
      VALUES ('msg-000000000000000000000001', 'rc1', 'r1', 'dag', 'note', '{}', now());
    UPDATE loop.agent_messages SET acked_at = now();
    INSERT INTO loop.ontology_versions (version_id, version, base_version, base_sha256, document_json, document_sha256,
        patch_json, status, created_at)
      VALUES ('ov-000000000000000000000001', '2.1', '2.0', '$h', '{}', '$h', '{}', 'proposed', now());
    UPDATE loop.ontology_versions SET status = 'active', applied_at = now();
    INSERT INTO loop.ontology_history (version_id, action, snapshot_sha256, actor, created_at)
      VALUES ('ov-000000000000000000000001', 'apply', '$h', 'owner', now());
    INSERT INTO loop.connector_approvals (approval_id, connector_id, kind, action, params_json, requested_by)
      VALUES ('apr-000000000000000000000001', 'c1', 'github', 'comment_issue', '{}', 'owner');
    UPDATE loop.connector_approvals SET status = 'approved', decided_by = 'owner', decided_at = now();
    UPDATE loop.connector_approvals SET status = 'executed', receipt_json = '{}', updated_at = now();"
  refused facts_loader "UPDATE loop.effect_ledger SET target_ref = 'x' WHERE effect_id = 'fx-000000000000000000000001'" "compensated once"
  refused facts_loader "UPDATE loop.effect_ledger SET status = 'compensated', compensated_by = 'r1' WHERE effect_id = 'fx-000000000000000000000002'" "compensated once"
  refused facts_loader "DELETE FROM loop.effect_ledger" "permission denied for table effect_ledger"
  refused postgres "DELETE FROM loop.effect_ledger" "loop.effect_ledger is append-only"
  refused facts_loader "UPDATE loop.agent_messages SET acked_at = now()" "acknowledged once"
  refused postgres "DELETE FROM loop.agent_messages" "loop.agent_messages is append-only"
  refused facts_loader "UPDATE loop.ontology_versions SET patch_json = '{\"a\": 1}'" "content never changes"
  refused facts_loader "INSERT INTO loop.ontology_versions (version_id, version, base_version, base_sha256, document_json, document_sha256, patch_json, status, created_at)
    VALUES ('ov-000000000000000000000002', '2.2', '2.1', '$h', '{}', '$h', '{}', 'active', now())" "ontology_versions_one_active"
  refused facts_loader "UPDATE loop.ontology_history SET actor = 'x'" "permission denied for table ontology_history"
  refused postgres "UPDATE loop.ontology_history SET actor = 'x'" "loop.ontology_history is append-only"
  refused facts_loader "UPDATE loop.connector_approvals SET status = 'approved', decided_by = 'x'" "once"
  refused postgres "TRUNCATE loop.connector_approvals" "loop.connector_approvals is append-only"
  refused facts_reader "SELECT count(*) FROM loop.agent_messages" "permission denied for table agent_messages"
  refused facts_reader "SELECT count(*) FROM loop.connector_approvals" "permission denied for table connector_approvals"
  refused facts_loader "INSERT INTO loop.runs (run_id, graph_id, graph_sha256, inputs, status, created_at, updated_at, parent_run_id)
    VALUES ('rc2', 'g', '$h', '{}', 'RUNNING', now(), now(), 'bad id')" "runs_parent_run_id_check"
  [[ $(q facts_reader -c "SELECT format('%s %s %s', (SELECT count(*) FROM loop.effect_ledger), (SELECT count(*) FROM loop.ontology_versions),
      (SELECT count(*) FROM loop.ontology_history))") == "2 1 1" ]] || { echo "loop-schema: facts_reader does not read the effects and ontology" >&2; exit 1; }
  [[ $(q facts_reader -c "SELECT parent_run_id FROM loop.runs WHERE run_id = 'rc1'") == r1 ]] ||
    { echo "loop-schema: facts_reader does not read a run's parent" >&2; exit 1; }
  refused facts_loader "DELETE FROM loop.runs" "permission denied for table runs"
  refused facts_loader "UPDATE loop.runs SET status = 'RUNNING'" "a DELIVERED run is final"
  refused facts_loader "UPDATE loop.steer_inbox SET message = 'x'" "consumed once"
  refused facts_loader "ALTER TABLE loop.steps DISABLE TRIGGER steps_append_only" "must be owner of table steps"
  refused facts_loader "CREATE TABLE loop.x (a int)" "permission denied for schema loop"
  # Specs 0078 and 0080 (central-hub-app f4f62d08): a cloudflare connector, and /studio's dashboards, which loop-engine
  # (facts_loader) saves, replaces whole and deletes, with no trigger in the way; facts_reader never reads them.
  q facts_loader -c "INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url) VALUES ('cf1', 'C', 'cloudflare', 'https://example.invalid');
    INSERT INTO loop.studio_dashboards (id, name, payload_json, updated_by) VALUES ('ops', 'Ops', '{\"pages\": []}', 'owner'),
      ('scratch', 'S', '{}', 'owner');
    UPDATE loop.studio_dashboards SET name = 'Ops 2', payload_json = '{\"pages\": [{}]}', updated_by = 'rex', updated_at = now() WHERE id = 'ops';
    DELETE FROM loop.studio_dashboards WHERE id = 'scratch';"
  sd="INSERT INTO loop.studio_dashboards (id, name, payload_json, updated_by)"
  refused facts_loader "$sd VALUES ('Bad', 'N', '{}', 'o')" "studio_dashboards_id_check"
  refused facts_loader "$sd VALUES ('d2', '', '{}', 'o')" "studio_dashboards_name_check"
  refused facts_loader "$sd VALUES ('d2', 'N', '[]', 'o')" "studio_dashboards_payload_json_check"
  refused facts_loader "$sd VALUES ('d2', 'N', '{' || repeat('x', 262143) || '}', 'o')" "studio_dashboards_payload_json_check"
  refused facts_loader "$sd VALUES ('d2', 'N', '{}', '')" "studio_dashboards_updated_by_check"
  refused facts_loader "TRUNCATE loop.studio_dashboards" "permission denied for table studio_dashboards"
  refused facts_reader "SELECT count(*) FROM loop.studio_dashboards" "permission denied for table studio_dashboards"
  refused stranger "SELECT * FROM loop.studio_dashboards" "permission denied for schema loop"
  [[ $(q facts_loader -c "SELECT format('%s:%s:%s', id, name, updated_by) FROM loop.studio_dashboards") == "ops:Ops 2:rex" ]] ||
    { echo "loop-schema: loop.studio_dashboards is not the one dashboard saved" >&2; exit 1; }
  [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
      WHERE has_table_privilege('facts_reader', 'loop.studio_dashboards', p)") == "" ]] ||
    { echo "loop-schema: facts_reader's rights on loop.studio_dashboards" >&2; exit 1; }
  [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
      WHERE has_table_privilege('facts_loader', 'loop.studio_dashboards', p)") == DELETE,INSERT,SELECT,UPDATE ]] ||
    { echo "loop-schema: facts_loader's rights on loop.studio_dashboards" >&2; exit 1; }
  [[ $(q postgres -c "SELECT count(*) FROM pg_trigger WHERE tgrelid = 'loop.studio_dashboards'::regclass AND NOT tgisinternal") == 0 ]] ||
    { echo "loop-schema: a trigger guards loop.studio_dashboards" >&2; exit 1; }
  # 1fbb0fb7 (web_feed connector, chat room columns, Spec 0082 synergy tables): facts_loader adds a web_feed connector,
  # writes room/idempotency chat columns, and reads, inserts, updates and deletes all five synergy tables (plus uses
  # workspace_lease_events_event_id_seq); facts_reader reads all five synergy tables; nobody truncates them.
  h40=$(printf 'b%.0s' {1..40})
  q facts_loader -c "INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url) VALUES ('wf1', 'F', 'web_feed', 'https://example.invalid/feed.xml');
    INSERT INTO loop.chat_threads (thread_id, agent_id, title, project_id, mode, parent_thread_id, participants_json)
      VALUES ('ct-00000099', 'a1', 'Room', 'central-hub', 'room', NULL, '[\"a1\",\"a2\"]');
    INSERT INTO loop.chat_messages (message_id, thread_id, seq, role, content, sender_agent_id, idempotency_key)
      VALUES ('cm-00000099', 'ct-00000099', 1, 'assistant', 'hello', '@a1', 'idem-1');
    INSERT INTO loop.workspace_leases (lease_id, fencing_token, task_id, holder_actor, host_label, repo, branch, path_globs_json, mode, ttl_seconds, expires_at, heartbeat_at)
      VALUES ('ls-0123456789abcdef', 1, 't1', 'agent', 'agent-box', 'jonhill90/central-hub', 'feat/x', '[\"*\"]', 'exclusive_write', 600, now() + interval '10 min', now()),
             ('ls-0123456789abcde0', 2, 't1', 'agent', 'agent-box', 'jonhill90/central-hub', 'main', '[\"*\"]', 'read_verify', 600, now() + interval '10 min', now());
    UPDATE loop.workspace_leases SET heartbeat_at = now() WHERE lease_id = 'ls-0123456789abcdef';
    DELETE FROM loop.workspace_leases WHERE lease_id = 'ls-0123456789abcde0';
    INSERT INTO loop.workspace_lease_events (kind, lease_id, actor, detail_json) VALUES ('acquired', 'ls-0123456789abcdef', 'agent', '{}');
    INSERT INTO loop.handoff_packets (handoff_id, task_id, from_actor, to_agent, repo, branch, base_sha, head_sha, diff_sha256, check_command, next_action, lease_id)
      VALUES ('hp-0123456789abcdef', 't1', 'builder', 'verifier', 'jonhill90/central-hub', 'feat/x', '$h40', '$h40', '$h', 'pytest', 'verify', 'ls-0123456789abcdef');
    INSERT INTO loop.minted_ids (namespace, scope, minted_id, actor, task_id) VALUES ('note_id', '', 'N-0001', 'agent', 't1');
    INSERT INTO loop.synergy_sequences (name, value) VALUES ('fencing_token', 1);
    UPDATE loop.synergy_sequences SET value = 2 WHERE name = 'fencing_token';"
  refused facts_loader "INSERT INTO loop.chat_messages (message_id, thread_id, seq, role, content, idempotency_key)
    VALUES ('cm-0000009a', 'ct-00000099', 2, 'user', 'dup', 'idem-1')" "chat_messages_idempotency"
  refused facts_loader "INSERT INTO loop.workspace_leases (lease_id, fencing_token, holder_actor, host_label, repo, branch, path_globs_json, mode, ttl_seconds, expires_at, heartbeat_at)
    VALUES ('ls-fedcba9876543210', 9, 'agent', 'agent-box', 'jonhill90/central-hub', 'main', '[\"*\"]', 'exclusive_write', 600, now(), now())" "workspace_leases_check"
  for t in workspace_leases workspace_lease_events handoff_packets minted_ids synergy_sequences; do
    [[ $(q facts_reader -c "SELECT count(*) FROM loop.$t") == 1 ]] || { echo "loop-schema: facts_reader does not read loop.$t" >&2; exit 1; }
    refused facts_loader "TRUNCATE loop.$t" "permission denied for table $t"
    refused stranger "SELECT * FROM loop.$t" "permission denied for schema loop"
    [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
        WHERE has_table_privilege('facts_reader', 'loop.$t', p)") == SELECT ]] ||
      { echo "loop-schema: facts_reader's rights on loop.$t" >&2; exit 1; }
    [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
        WHERE has_table_privilege('facts_loader', 'loop.$t', p)") == DELETE,INSERT,SELECT,UPDATE ]] ||
      { echo "loop-schema: facts_loader's rights on loop.$t" >&2; exit 1; }
    [[ $(q postgres -c "SELECT count(*) FROM pg_trigger WHERE tgrelid = 'loop.$t'::regclass AND NOT tgisinternal") == 0 ]] ||
      { echo "loop-schema: a trigger guards loop.$t" >&2; exit 1; }
  done
  # 93f06f2b (Research & Signal Radar): facts_loader reads, inserts, updates and deletes loop.signal_sources and
  # loop.signals (including depends_on_json and done_gate); facts_reader reads both; nobody truncates them.
  q facts_loader -c "INSERT INTO loop.signal_sources (source_id, name, kind, url, category)
      VALUES ('src-1', 'ArXiv AI', 'arxiv', 'https://example.invalid/arxiv.xml', 'research'),
             ('src-2', 'Temp Feed', 'rss', 'https://example.invalid/temp.xml', 'research');
    UPDATE loop.signal_sources SET etag = '\"e1\"', last_fetched_at = now() WHERE source_id = 'src-1';
    DELETE FROM loop.signal_sources WHERE source_id = 'src-2';
    INSERT INTO loop.signals (signal_id, source_id, canonical_url, title, url, category, status, depends_on_json, done_gate)
      VALUES ('sig-01', 'src-1', 'https://example.invalid/p1', 'Paper 1', 'https://example.invalid/p1', 'research', 'saved', '[]', 'Gate 1'),
             ('sig-02', 'src-1', 'https://example.invalid/p2', 'Paper 2', 'https://example.invalid/p2', 'research', 'new', '[\"sig-01\"]', 'Gate 2');
    UPDATE loop.signals SET status = 'promoted', done_gate = 'Verified gate 2' WHERE signal_id = 'sig-02';
    DELETE FROM loop.signals WHERE signal_id = 'sig-02';
    INSERT INTO loop.loop_preferences (id, bucket, text, updated_at) VALUES ('pref-1', 'style', 'concise', '2026-12-27T00:00:00Z');
    INSERT INTO loop.loop_decision_cards (card_id, title, context, option_a_json, option_b_json, created_at) VALUES ('card-1', 'T', 'C', '{}', '{}', '2026-12-27T00:00:00Z');
    INSERT INTO loop.intake_items (intake_id, title, prompt, source_harness, category, route, confidence, classifier_mode, created_at) VALUES ('in-1', 'T', 'P', 'agy', 'ops', 'queue', 0.9, 'rule', '2026-12-27T00:00:00Z');
    INSERT INTO loop.intake_events (event_id, intake_id, event_type, payload_json, created_at) VALUES ('iev-1', 'in-1', 'created', '{}', '2026-12-27T00:00:00Z');
    INSERT INTO loop.capability_gaps (gap_id, signature, capability, source_harness, first_seen_at, last_seen_at) VALUES ('gap-1', 'sig-1', 'cap', 'agy', '2026-12-27T00:00:00Z', '2026-12-27T00:00:00Z');
    INSERT INTO loop.harness_events (event_id, harness, event_type, occurred_at, recorded_at) VALUES ('hev-1', 'agy', 'tool', '2026-12-27T00:00:00Z', '2026-12-27T00:00:00Z');
    INSERT INTO loop.screen_takeovers (tile_id, actor, reason, expires_at) VALUES ('tile-1', 'operator', 'proof', '2026-12-27T01:00:00Z');
    INSERT INTO loop.harness_thread_acks (thread_id, action, acked_at) VALUES ('thr-1', 'ack', '2026-12-27T00:00:00Z');
    INSERT INTO loop.box_exec_audit (exec_id, box_id, actor, argv_scrubbed, started_at, ended_at, duration_ms, timed_out, truncated, status) VALUES ('ex-1', 'b-1', 'agent', 'ls', '2026-12-27T00:00:00Z', '2026-12-27T00:00:01Z', 1000, 0, 0, 'ok');
    INSERT INTO loop.step_timing_spans (span_id, step_name, category, status, updated_at) VALUES ('sp-1', 's', 'c', 'ok', '2026-12-27T00:00:00Z');
    INSERT INTO loop.pr_roti_records (record_id, pr_id, harness, model, effort, recorded_at) VALUES ('rr-1', 'pr-1', 'agy', 'helium', 'low', '2026-12-27T00:00:00Z');
    INSERT INTO loop.ops_brief_nodes (node_id, node_type, title, body, created_at) VALUES ('n-1', 'doc', 'T', 'B', '2026-12-27T00:00:00Z');
    INSERT INTO loop.ops_brief_edges (edge_id, src_id, dst_id, relation, created_at) VALUES ('e-1', 'n-1', 'n-1', 'self', '2026-12-27T00:00:00Z');
    INSERT INTO loop.ops_brief_candidates (candidate_id, summary, created_at) VALUES ('c-1', 'S', '2026-12-27T00:00:00Z');
    INSERT INTO loop.run_receipts (receipt_id, agent_id, config_hash, task_class, claimed_done, verified_done, first_pass_ci, builder_family, verifier_family, verifier_verdict, wall_clock_sec, recorded_at) VALUES ('rc-1', 'a-1', 'h', 't', 1, 1, 1, 'g', 'a', 'PASS', 1.0, '2026-12-27T00:00:00Z');
    INSERT INTO loop.studio_room_layouts (room_id, revision, widgets_json, updated_at) VALUES ('rm-1', 1, '[]', '2026-12-27T00:00:00Z');
    INSERT INTO loop.studio_room_history (room_id, revision, widgets_json, created_at) VALUES ('rm-1', 1, '[]', '2026-12-27T00:00:00Z');
    INSERT INTO loop.tool_mastery_cards (id, tool_name, stages_json, verdict, skill_md_draft, config_hash, created_at, updated_at) VALUES ('tm-1', 'tool', '[]', 'pass', '', 'h', '2026-12-27T00:00:00Z', '2026-12-27T00:00:00Z');
    INSERT INTO loop.trigger_events (event_id, event_type, payload_json, created_at) VALUES ('te-1', 'ev', '{}', '2026-12-27T00:00:00Z');
    INSERT INTO loop.canary_runs (canary_id, agent_id, task_class, previous_config_hash, config_hash, trigger_reason, status, sample_size, recorded_at) VALUES ('cn-1', 'a-1', 't', 'h0', 'h1', 'config_hash_changed', 'triggered', 1, '2026-12-27T00:00:00Z');
    INSERT INTO loop.agent_anti_resume (id, agent_id, domain, reason, counter_check, hard_exclusion, created_by, created_at) VALUES ('ar-1', 'a-1', 'prod', 'gitops', 'pr', 1, 'operator', '2026-12-27T00:00:00Z');
    INSERT INTO loop.agent_peer_reviews (id, agent_id, reviewer_id, reviewer_family, artifact_hash, verdict, summary, created_at) VALUES ('pr-1', 'a-1', 'claude', 'anthropic', '8e9796a0', 'PASS', 'ok', '2026-12-27T00:00:00Z');
    INSERT INTO loop.agent_channel_bindings (agent_id, channel_type, target, mode, enabled, updated_at) VALUES ('a-1', 'github', 'repo', 'read_only', 1, '2026-12-27T00:00:00Z');
    INSERT INTO loop.agent_stop_states (agent_id, state, halted_boxes, updated_by, updated_at) VALUES ('a-1', 'running', 0, 'operator', '2026-12-27T00:00:00Z');
    INSERT INTO loop.agent_governance_events (event_id, agent_id, event_type, detail_json, actor, recorded_at) VALUES ('ge-1', 'a-1', 'preflight', '{}', 'operator', '2026-12-27T00:00:00Z');
    INSERT INTO loop.x_radar_items (item_id, bucket, score, url, action, payload_json, created_at) VALUES ('xr-1', 'signal', 88, 'https://example.invalid/xr1', NULL, '{}', '2026-12-27T00:00:00Z');"
  refused facts_loader "INSERT INTO loop.signals (signal_id, source_id, canonical_url, title, url, category, depends_on_json)
    VALUES ('sig-bad-1', 'src-1', 'https://example.invalid/b1', 'Bad', 'https://example.invalid/b1', 'research', '{}')" "signals_depends_on_json_check"
  refused facts_loader "INSERT INTO loop.signals (signal_id, source_id, canonical_url, title, url, category, done_gate)
    VALUES ('sig-bad-2', 'src-1', 'https://example.invalid/b2', 'Bad', 'https://example.invalid/b2', 'research', repeat('x', 241))" "signals_done_gate_check"
  for t in signal_sources signals; do
    [[ $(q facts_reader -c "SELECT count(*) FROM loop.$t") == 1 ]] || { echo "loop-schema: facts_reader does not read loop.$t" >&2; exit 1; }
    refused facts_loader "TRUNCATE loop.$t" "permission denied for table $t"
    refused stranger "SELECT * FROM loop.$t" "permission denied for schema loop"
    [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
        WHERE has_table_privilege('facts_reader', 'loop.$t', p)") == SELECT ]] ||
      { echo "loop-schema: facts_reader's rights on loop.$t" >&2; exit 1; }
    [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p
        WHERE has_table_privilege('facts_loader', 'loop.$t', p)") == DELETE,INSERT,SELECT,UPDATE ]] ||
      { echo "loop-schema: facts_loader's rights on loop.$t" >&2; exit 1; }
    [[ $(q postgres -c "SELECT count(*) FROM pg_trigger WHERE tgrelid = 'loop.$t'::regclass AND NOT tgisinternal") == 0 ]] ||
      { echo "loop-schema: a trigger guards loop.$t" >&2; exit 1; }
  done
  [[ $(q postgres -c "SELECT count(*) FROM pg_trigger WHERE tgrelid::regclass::text LIKE 'loop.%' AND NOT tgisinternal") == 38 ]] ||
    { echo "loop-schema: not the thirty-eight triggers" >&2; exit 1; }
  [[ $(q postgres -c "SELECT count(*) FROM pg_tables WHERE schemaname = 'loop'") == 70 ]] ||
    { echo "loop-schema: not the seventy tables" >&2; exit 1; }
  # Exactly these privileges, read from the catalog (facts_reader's read-only default would hide a write grant).
  grants=$(q postgres -c "SELECT string_agg(format('%s:%s:%s', grantee, table_name, privs), ' ' ORDER BY grantee, table_name)
    FROM (SELECT grantee, table_name, string_agg(privilege_type, ',' ORDER BY privilege_type) AS privs
          FROM information_schema.table_privileges WHERE table_schema = 'loop' AND grantee <> 'postgres' GROUP BY 1, 2) s")
  want="facts_loader:agent_anti_resume:DELETE,INSERT,SELECT,UPDATE facts_loader:agent_channel_bindings:DELETE,INSERT,SELECT,UPDATE facts_loader:agent_governance_events:DELETE,INSERT,SELECT,UPDATE facts_loader:agent_messages:INSERT,SELECT,UPDATE facts_loader:agent_peer_reviews:DELETE,INSERT,SELECT,UPDATE facts_loader:agent_stop_states:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:box_events:INSERT,SELECT facts_loader:box_exec_audit:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:box_executions:INSERT,SELECT,UPDATE"
  want+=" facts_loader:box_templates:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:canary_runs:DELETE,INSERT,SELECT,UPDATE facts_loader:capability_gaps:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:chat_messages:INSERT,SELECT facts_loader:chat_threads:INSERT,SELECT,UPDATE"
  want+=" facts_loader:connector_approvals:INSERT,SELECT,UPDATE facts_loader:effect_ledger:INSERT,SELECT,UPDATE"
  want+=" facts_loader:events:INSERT,SELECT facts_loader:handoff_packets:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:harness_events:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:harness_jobs:INSERT,SELECT,UPDATE"
  want+=" facts_loader:harness_thread_acks:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:harness_workers:INSERT,SELECT,UPDATE"
  want+=" facts_loader:idea_ledger:INSERT,SELECT,UPDATE facts_loader:intake_events:DELETE,INSERT,SELECT,UPDATE facts_loader:intake_items:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:loop_decision_cards:DELETE,INSERT,SELECT,UPDATE facts_loader:loop_preferences:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:minted_ids:DELETE,INSERT,SELECT,UPDATE facts_loader:ontology_history:INSERT,SELECT"
  want+=" facts_loader:ontology_kinds:DELETE,INSERT,SELECT,UPDATE facts_loader:ontology_meta:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:ontology_predicates:DELETE,INSERT,SELECT,UPDATE facts_loader:ontology_versions:INSERT,SELECT,UPDATE"
  want+=" facts_loader:operator_rules:INSERT,SELECT,UPDATE facts_loader:ops_brief_candidates:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:ops_brief_edges:DELETE,INSERT,SELECT,UPDATE facts_loader:ops_brief_nodes:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:pr_roti_records:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:rag_chunks:INSERT,SELECT facts_loader:rag_documents:INSERT,SELECT"
  want+=" facts_loader:rag_retrievals:INSERT,SELECT facts_loader:run_receipts:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:runs:INSERT,SELECT,UPDATE"
  want+=" facts_loader:runtime_facts:INSERT,SELECT facts_loader:scheduled_triggers:DELETE,INSERT,SELECT,UPDATE facts_loader:screen_takeovers:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:signal_sources:DELETE,INSERT,SELECT,UPDATE facts_loader:signals:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:skill_sources:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:steer_inbox:INSERT,SELECT,UPDATE facts_loader:step_timing_spans:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:steps:INSERT,SELECT"
  want+=" facts_loader:studio_dashboards:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:studio_room_history:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:studio_room_layouts:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:synergy_sequences:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:tool_mastery_cards:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:trigger_events:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:usage_ledger:INSERT,SELECT"
  want+=" facts_loader:work_events:INSERT,SELECT facts_loader:work_tasks:INSERT,SELECT,UPDATE"
  want+=" facts_loader:workbench_agents:DELETE,INSERT,SELECT,UPDATE facts_loader:workbench_changes:INSERT,SELECT"
  want+=" facts_loader:workbench_connectors:DELETE,INSERT,SELECT,UPDATE facts_loader:workbench_models:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:workbench_plugins:DELETE,INSERT,SELECT,UPDATE facts_loader:workbench_providers:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_loader:workspace_lease_events:DELETE,INSERT,SELECT,UPDATE facts_loader:workspace_leases:DELETE,INSERT,SELECT,UPDATE facts_loader:x_radar_items:DELETE,INSERT,SELECT,UPDATE"
  want+=" facts_reader:agent_anti_resume:SELECT facts_reader:agent_channel_bindings:SELECT facts_reader:agent_governance_events:SELECT facts_reader:agent_peer_reviews:SELECT facts_reader:agent_stop_states:SELECT facts_reader:box_executions:SELECT facts_reader:box_templates:SELECT facts_reader:canary_runs:SELECT facts_reader:capability_gaps:SELECT"
  want+=" facts_reader:effect_ledger:SELECT"
  want+=" facts_reader:events:SELECT facts_reader:handoff_packets:SELECT facts_reader:harness_workers:SELECT"
  want+=" facts_reader:intake_events:SELECT facts_reader:intake_items:SELECT"
  want+=" facts_reader:loop_decision_cards:SELECT facts_reader:loop_preferences:SELECT"
  want+=" facts_reader:minted_ids:SELECT facts_reader:ontology_history:SELECT"
  want+=" facts_reader:ontology_kinds:SELECT facts_reader:ontology_meta:SELECT facts_reader:ontology_predicates:SELECT"
  want+=" facts_reader:ontology_versions:SELECT"
  want+=" facts_reader:ops_brief_candidates:SELECT facts_reader:ops_brief_edges:SELECT facts_reader:ops_brief_nodes:SELECT"
  want+=" facts_reader:pr_roti_records:SELECT"
  want+=" facts_reader:rag_chunks:SELECT facts_reader:rag_documents:SELECT"
  want+=" facts_reader:rag_retrievals:SELECT facts_reader:run_receipts:SELECT facts_reader:runs:SELECT"
  want+=" facts_reader:runtime_facts:SELECT facts_reader:scheduled_triggers:SELECT facts_reader:screen_takeovers:SELECT"
  want+=" facts_reader:signal_sources:SELECT facts_reader:signals:SELECT"
  want+=" facts_reader:skill_sources:SELECT facts_reader:steer_inbox:SELECT facts_reader:step_timing_spans:SELECT"
  want+=" facts_reader:steps:SELECT"
  want+=" facts_reader:synergy_sequences:SELECT facts_reader:tool_mastery_cards:SELECT facts_reader:trigger_events:SELECT"
  want+=" facts_reader:usage_ledger:SELECT facts_reader:work_events:SELECT facts_reader:work_tasks:SELECT"
  want+=" facts_reader:workbench_agents:SELECT facts_reader:workbench_changes:SELECT facts_reader:workbench_connectors:SELECT"
  want+=" facts_reader:workbench_models:SELECT facts_reader:workbench_plugins:SELECT facts_reader:workbench_providers:SELECT"
  want+=" facts_reader:workspace_lease_events:SELECT facts_reader:workspace_leases:SELECT facts_reader:x_radar_items:SELECT"
  [[ $grants == "$want" ]] || { echo "loop-schema: table privileges are $grants" >&2; exit 1; }
  acl=$(q postgres -c "SELECT nspacl FROM pg_namespace WHERE nspname = 'loop'")
  [[ $acl == "{postgres=UC/postgres,facts_reader=U/postgres,facts_loader=U/postgres}" ]] ||
    { echo "loop-schema: schema loop's privileges are $acl" >&2; exit 1; }
  acl=$(q postgres -c "SELECT string_agg(DISTINCT proacl::text, ' ') FROM pg_proc WHERE pronamespace = 'loop'::regnamespace")
  [[ $acl == "{postgres=X/postgres}" ]] || { echo "loop-schema: loop's functions' privileges are $acl" >&2; exit 1; }
  acl=$(q postgres -c "SELECT count(*) FROM pg_class c, aclexplode(c.relacl) a
    WHERE c.relnamespace = 'loop'::regnamespace AND c.relkind = 'S' AND a.grantee <> c.relowner
      AND NOT (c.relname IN ('box_events_seq_seq', 'canary_runs_id_seq', 'ontology_history_seq_seq', 'pr_roti_records_id_seq', 'run_receipts_id_seq', 'studio_room_history_id_seq', 'work_events_seq_seq', 'workbench_changes_seq_seq', 'workspace_lease_events_event_id_seq') AND a.grantee = 'facts_loader'::regrole AND a.privilege_type IN ('USAGE', 'SELECT'))")
  [[ $acl == 0 ]] || { echo "loop-schema: $acl grants left on loop's sequences" >&2; exit 1; }
  acl=$(q postgres -c "SELECT string_agg(format('%s:%s', c.relname, a.privilege_type), ' ' ORDER BY c.relname, a.privilege_type)
    FROM pg_class c, aclexplode(c.relacl) a WHERE c.relnamespace = 'loop'::regnamespace AND c.relkind = 'S'
      AND a.grantee = 'facts_loader'::regrole")
  want_seq="box_events_seq_seq:SELECT box_events_seq_seq:USAGE canary_runs_id_seq:SELECT canary_runs_id_seq:USAGE ontology_history_seq_seq:SELECT ontology_history_seq_seq:USAGE"
  want_seq+=" pr_roti_records_id_seq:SELECT pr_roti_records_id_seq:USAGE"
  want_seq+=" run_receipts_id_seq:SELECT run_receipts_id_seq:USAGE"
  want_seq+=" studio_room_history_id_seq:SELECT studio_room_history_id_seq:USAGE"
  want_seq+=" work_events_seq_seq:SELECT work_events_seq_seq:USAGE workbench_changes_seq_seq:SELECT workbench_changes_seq_seq:USAGE"
  want_seq+=" workspace_lease_events_event_id_seq:SELECT workspace_lease_events_event_id_seq:USAGE"
  [[ $acl == "$want_seq" ]] ||
    { echo "loop-schema: facts_loader's sequence privileges are $acl" >&2; exit 1; }
  acl=$(q postgres -c "SELECT count(*) FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
    WHERE c.relnamespace = 'loop'::regnamespace AND a.attacl IS NOT NULL")
  [[ $acl == 0 ]] || { echo "loop-schema: $acl column grants left in loop" >&2; exit 1; }
  # Columns, types, defaults, identities, constraints, indexes, triggers and functions, as one digest. The value is that of
  # central-hub-app's services/loop-engine/sql/loop_schema.sql at fe72c106 plus c1's screen_takeovers, so the two stay the same; a
  # change there changes it here too.
  digest() {  # digest <database>
    psql -X -q -v ON_ERROR_STOP=1 -At -U postgres -d "$1" <<'EOF'
SELECT md5(string_agg(x, E'\n' ORDER BY x)) FROM (
  SELECT format('col %s.%s %s %s %s %s', c.relname, a.attname, format_type(a.atttypid, a.atttypmod), a.attnotnull,
                a.attidentity, pg_get_expr(d.adbin, d.adrelid)) AS x
    FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
    LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
   WHERE c.relnamespace = 'loop'::regnamespace AND c.relkind = 'r' AND a.attnum > 0 AND NOT a.attisdropped
  UNION ALL SELECT format('con %s %s %s', conrelid::regclass, conname, pg_get_constraintdef(oid))
    FROM pg_constraint WHERE connamespace = 'loop'::regnamespace
  UNION ALL SELECT format('idx %s', pg_get_indexdef(indexrelid))
    FROM pg_index WHERE indrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'loop'::regnamespace)
  UNION ALL SELECT format('trg %s', pg_get_triggerdef(oid))
    FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'loop'::regnamespace)
  UNION ALL SELECT format('fn %s', pg_get_functiondef(oid)) FROM pg_proc WHERE pronamespace = 'loop'::regnamespace
) s
EOF
  }
  fp=$(digest facts)
  [[ $fp == 2060f902dd17cf4c9bbac537c49a11e5 ]] || { echo "loop-schema: schema digest $fp is not loop_schema.sql's" >&2; exit 1; }
  echo "test_facts_db_charts: loop-schema.sql ran three times on PostgreSQL $(q postgres -c 'SHOW server_version')"

  # The upgrade c1 takes: a database the file before spec 0050 made (main's at df76f9f9, kept beside this test because CI
  # checks out one commit), with rows in it, then this file twice. It keeps every row, gains the box templates' table, takes
  # the box_template change row the old file refused, and ends with the same digest, tables, triggers and grants as a new
  # one.
  old_sql=$top/.github/hosts-check/tests/loop-schema-df76f9f9.sql
  [[ $(sha256sum "$old_sql" 2> /dev/null || shasum -a 256 "$old_sql") == c4019ddfceaee7ce602ec4f8f9ddeb34ae398f772630c86602773013a47e4058\ * ]] ||
    { echo "loop-schema: $old_sql is not df76f9f9's loop-schema.sql" >&2; exit 1; }
  if git -C "$top" cat-file -e df76f9f9 2> /dev/null; then
    git -C "$top" show df76f9f9:hosts/kubernetes/home/c1/apps/facts-db/files/loop-schema.sql | cmp -s - "$old_sql" ||
      { echo "loop-schema: $old_sql differs from df76f9f9's" >&2; exit 1; }
  fi
  qu() { psql -X -q -v ON_ERROR_STOP=1 -At -d upgrade -U "$@"; }
  # A run's old fields as JSON: the column spec 0056 adds (parent_run_id, NULL on every old row) is not a changed row.
  rows="SELECT md5(string_agg(t, E'\\n' ORDER BY t)) FROM (SELECT (to_jsonb(r) - 'parent_run_id')::text AS t FROM loop.runs r UNION ALL SELECT s::text FROM loop.steps s
    UNION ALL SELECT p::text FROM loop.workbench_providers p UNION ALL SELECT m::text FROM loop.workbench_models m
    UNION ALL SELECT c::text FROM loop.workbench_connectors c UNION ALL SELECT st::text FROM loop.scheduled_triggers st
    UNION ALL SELECT w::text FROM loop.workbench_changes w UNION ALL SELECT hw::text FROM loop.harness_workers hw
    UNION ALL SELECT format('%s %s', a.agent_id, a.updated_at) FROM loop.workbench_agents a
    UNION ALL SELECT k::text FROM loop.ontology_kinds k UNION ALL SELECT b::text FROM loop.box_executions b
    UNION ALL SELECT ss::text FROM loop.skill_sources ss) x"
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c 'CREATE DATABASE upgrade'
  qu postgres -c "REVOKE CONNECT, TEMPORARY ON DATABASE upgrade FROM PUBLIC; GRANT CONNECT ON DATABASE upgrade TO facts_loader, facts_reader;"
  psql -X -q --single-transaction -v ON_ERROR_STOP=1 -U postgres -d upgrade -f "$old_sql"
  [[ $(qu postgres -c "SELECT count(*) FROM pg_tables WHERE schemaname = 'loop'") == 28 ]] ||
    { echo "upgrade: the old file did not make its twenty-eight tables" >&2; exit 1; }
  [[ $(digest upgrade) == c30ba115e30223b2a5aa73fc191006e7 ]] || { echo "upgrade: the old file's digest is not df76f9f9's" >&2; exit 1; }
  qu facts_loader -c "INSERT INTO loop.runs VALUES ('r1', 'g', '$h', '{}', 'RUNNING', NULL, NULL, NULL, now(), now());
    INSERT INTO loop.steps (run_id, step_index, node_id, round_num, status, output, receipt_sha256, created_at)
      VALUES ('r1', 0, 'n', 1, 'ok', '{}', '$h', now());
    INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, secret_ref, key_hint, lane, tokens_per_sec, measured_at)
      VALUES ('p1', 'P', 'openai', 'https://example.invalid', 'vault:providers/p1', '...abcd', 'api', 95.10, now());
    INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url, secret_ref)
      VALUES ('c1', 'C', 'grafana', 'https://example.invalid', 'vault:connectors/c1');
    INSERT INTO loop.workbench_models (model_id, provider_id, display_name, input_cost_per_mtok, latency_ms) VALUES ('m1', 'p1', 'M', 0.25, 420);
    INSERT INTO loop.scheduled_triggers (schedule_id, name, graph_id, interval_seconds, payload_json, enabled, next_run_at, created_by)
      VALUES ('sch-0123456789abcdef', 'S', 'task-dag-execute.json', 900, '{}', true, now(), 'owner');
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('schedule', 'sch-0123456789abcdef', 'created', 'owner');
    INSERT INTO loop.workbench_agents (agent_id, display_name, handle, connector_ids_json) VALUES ('a1', 'A', '@a1', '[\"c1\"]');
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('provider', 'p1', 'created', 'owner');
    INSERT INTO loop.harness_workers (worker_id, display_name) VALUES ('w1', 'W');
    INSERT INTO loop.ontology_kinds (kind, label, description, version) VALUES ('host', 'Host', 'A machine', '1');
    INSERT INTO loop.box_executions (box_id, agent_id, target, k8s_namespace, k8s_job_name, created_by, dry_run)
      VALUES ('bx-0123456789abcdef', 'a1', 'c1', 'hub-agents', 'hub-box-a1-01234567', 'owner', true);
    INSERT INTO loop.box_events (box_id, kind, line) VALUES ('bx-0123456789abcdef', 'lifecycle', 'dry run');
    INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url) VALUES ('c2', 'C', 'openbao', 'https://example.invalid');
    INSERT INTO loop.skill_sources (source_id, name, kind, repo_url, ref, created_by)
      VALUES ('src-0123456789abcdef', 'M', 'git_marketplace', 'https://git.example.com/marketplace', 'v1', 'owner');
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('skill_source', 'src-0123456789abcdef', 'created', 'owner');"
  if err=$(qu facts_loader -c "INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor)
      VALUES ('box_template', 'bt-0123456789abcdef', 'created', 'owner')" 2>&1); then
    echo "upgrade: the old file should refuse a box_template change row" >&2; exit 1
  fi
  [[ $err == *workbench_changes_entity_kind_check* ]] || { echo "upgrade: refused for another reason: $err" >&2; exit 1; }
  [[ $(qu postgres -c "SELECT to_regclass('loop.box_templates') IS NULL") == t ]] ||
    { echo "upgrade: the old file made loop.box_templates" >&2; exit 1; }
  before=$(qu postgres -c "$rows")
  for _ in 1 2; do
    psql -X -q --single-transaction -v ON_ERROR_STOP=1 -U postgres -d upgrade -f "$c1/apps/facts-db/files/loop-schema.sql"
  done
  [[ $(qu postgres -c "$rows") == "$before" ]] || { echo "upgrade: a row changed" >&2; exit 1; }
  [[ $(digest upgrade) == "$fp" ]] || { echo "upgrade: the upgraded digest is not a new database's" >&2; exit 1; }
  [[ $(qu postgres -c "SELECT count(*) FROM pg_tables WHERE schemaname = 'loop'") == 70 ]] ||
    { echo "upgrade: not the seventy tables" >&2; exit 1; }
  [[ $(qu postgres -c "SELECT count(*) FROM pg_trigger WHERE tgrelid::regclass::text LIKE 'loop.%' AND NOT tgisinternal") == 38 ]] ||
    { echo "upgrade: not the thirty-eight triggers" >&2; exit 1; }
  ugrants=$(qu postgres -c "SELECT string_agg(format('%s:%s:%s', grantee, table_name, privs), ' ' ORDER BY grantee, table_name)
    FROM (SELECT grantee, table_name, string_agg(privilege_type, ',' ORDER BY privilege_type) AS privs
          FROM information_schema.table_privileges WHERE table_schema = 'loop' AND grantee <> 'postgres' GROUP BY 1, 2) s")
  [[ $ugrants == "$want" ]] || { echo "upgrade: table privileges are $ugrants" >&2; exit 1; }
  qu facts_loader -c "INSERT INTO loop.box_templates (template_id, name, base_image, created_by) VALUES ('bt-0123456789abcdef', 'B', '$img', 'owner');
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('box_template', 'bt-0123456789abcdef', 'created', 'owner');"
  [[ $(qu facts_reader -c "SELECT count(*) FROM loop.box_templates") == 1 ]] || { echo "upgrade: facts_reader does not read box_templates" >&2; exit 1; }
  [[ $(qu facts_reader -c "SELECT count(*) FROM loop.skill_sources") == 1 ]] || { echo "upgrade: facts_reader does not read skill_sources" >&2; exit 1; }
  [[ $(qu facts_reader -c "SELECT count(*) FROM loop.scheduled_triggers") == 1 ]] || { echo "upgrade: facts_reader does not read scheduled_triggers" >&2; exit 1; }
  if qu facts_reader -c "SELECT count(*) FROM loop.box_events" > /dev/null 2>&1; then
    echo "upgrade: facts_reader reads loop.box_events" >&2; exit 1
  fi
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c 'DROP DATABASE upgrade'
  echo "test_facts_db_charts: df76f9f9's loop-schema.sql upgraded in place twice: 28 to 70 loop tables, every row kept, digest $fp"

  # The roll c1 took for spec 0018: the database the file on main at ab62723d made, the one c1 ran with central-hub-app
  # b60a2655 (kept beside this test because CI checks out one commit), with rows in every kind of table, then this file
  # (f4f62d08's) twice, as two Argo CD syncs would. It keeps every row, gains the five tables and the column of specs 0056,
  # 0057 and 0059, takes a WAITING_CHILDREN child run and an agent_message event the old CHECKs refused, and ends with the same
  # digest, tables, triggers and grants as a new database.
  old_c1=$top/.github/hosts-check/tests/loop-schema-ab62723d.sql
  [[ $(sha256sum "$old_c1" 2> /dev/null || shasum -a 256 "$old_c1") == 11782a6e06675a780f36d02d566d960efd6252d96310f9d57567dd8f99856f6b\ * ]] ||
    { echo "loop-schema: $old_c1 is not ab62723d's loop-schema.sql" >&2; exit 1; }
  if git -C "$top" cat-file -e ab62723d 2> /dev/null; then
    git -C "$top" show ab62723d:hosts/kubernetes/home/c1/apps/facts-db/files/loop-schema.sql | cmp -s - "$old_c1" ||
      { echo "loop-schema: $old_c1 differs from ab62723d's" >&2; exit 1; }
  fi
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c 'CREATE DATABASE upgrade'
  qu postgres -c "REVOKE CONNECT, TEMPORARY ON DATABASE upgrade FROM PUBLIC; GRANT CONNECT ON DATABASE upgrade TO facts_loader, facts_reader;"
  psql -X -q --single-transaction -v ON_ERROR_STOP=1 -U postgres -d upgrade -f "$old_c1"
  [[ $(qu postgres -c "SELECT count(*) FROM pg_tables WHERE schemaname = 'loop'") == 29 ]] ||
    { echo "roll: the old file did not make its twenty-nine tables" >&2; exit 1; }
  [[ $(digest upgrade) == a262821b502236e315dde4401160065b ]] || { echo "roll: the old file's digest is not ab62723d's" >&2; exit 1; }
  qu facts_loader -c "INSERT INTO loop.runs VALUES ('r1', 'g', '$h', '{}', 'RUNNING', NULL, NULL, NULL, now(), now());
    INSERT INTO loop.steps (run_id, step_index, node_id, round_num, status, output, receipt_sha256, created_at)
      VALUES ('r1', 0, 'n', 1, 'ok', '{}', '$h', now());
    INSERT INTO loop.events (run_id, kind, body, created_at) VALUES ('r1', 'created', '{}', now());
    INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, secret_ref, key_hint, lane, tokens_per_sec, measured_at)
      VALUES ('p1', 'P', 'openai', 'https://example.invalid', 'vault:providers/p1', '...abcd', 'api', 95.10, now());
    INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url, secret_ref)
      VALUES ('c1', 'C', 'grafana', 'https://example.invalid', 'vault:connectors/c1');
    INSERT INTO loop.workbench_models (model_id, provider_id, display_name, input_cost_per_mtok, latency_ms) VALUES ('m1', 'p1', 'M', 0.25, 420);
    INSERT INTO loop.scheduled_triggers (schedule_id, name, graph_id, interval_seconds, payload_json, enabled, next_run_at, created_by)
      VALUES ('sch-0123456789abcdef', 'S', 'task-dag-execute.json', 900, '{}', true, now(), 'owner');
    INSERT INTO loop.workbench_agents (agent_id, display_name, handle, connector_ids_json) VALUES ('a1', 'A', '@a1', '[\"c1\"]');
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('provider', 'p1', 'created', 'owner');
    INSERT INTO loop.harness_workers (worker_id, display_name) VALUES ('w1', 'W');
    INSERT INTO loop.ontology_kinds (kind, label, description, version) VALUES ('host', 'Host', 'A machine', '1');
    INSERT INTO loop.box_executions (box_id, agent_id, target, k8s_namespace, k8s_job_name, created_by, dry_run)
      VALUES ('bx-0123456789abcdef', 'a1', 'c1', 'hub-agents', 'hub-box-a1-01234567', 'owner', true);
    INSERT INTO loop.skill_sources (source_id, name, kind, repo_url, ref, created_by)
      VALUES ('src-0123456789abcdef', 'M', 'git_marketplace', 'https://git.example.com/marketplace', 'v1', 'owner');
    INSERT INTO loop.box_templates (template_id, name, base_image, created_by) VALUES ('bt-0123456789abcdef', 'B', '$img', 'owner');"
  for sql in "INSERT INTO loop.runs VALUES ('r9', 'g', '$h', '{}', 'WAITING_CHILDREN', NULL, NULL, NULL, now(), now())|runs_status_check" \
             "INSERT INTO loop.events (run_id, kind, body, created_at) VALUES ('r1', 'agent_message', '{}', now())|events_kind_check"; do
    if err=$(qu facts_loader -c "${sql%|*}" 2>&1); then echo "roll: the old file should refuse: ${sql%|*}" >&2; exit 1; fi
    [[ $err == *"${sql#*|}"* ]] || { echo "roll: refused for another reason: $err" >&2; exit 1; }
  done
  [[ $(qu postgres -c "SELECT to_regclass('loop.effect_ledger') IS NULL AND to_regclass('loop.connector_approvals') IS NULL") == t ]] ||
    { echo "roll: the old file made a table of spec 0056 or 0059" >&2; exit 1; }
  rows_c1="$rows UNION ALL SELECT md5(string_agg(bt::text, '' ORDER BY bt.template_id)) FROM loop.box_templates bt
    UNION ALL SELECT md5(string_agg(e::text, '' ORDER BY e::text)) FROM loop.events e"
  before=$(qu postgres -c "$rows_c1")
  for _ in 1 2; do
    psql -X -q --single-transaction -v ON_ERROR_STOP=1 -U postgres -d upgrade -f "$c1/apps/facts-db/files/loop-schema.sql"
  done
  [[ $(qu postgres -c "$rows_c1") == "$before" ]] || { echo "roll: a row changed" >&2; exit 1; }
  [[ $(digest upgrade) == "$fp" ]] || { echo "roll: the rolled digest is not a new database's" >&2; exit 1; }
  [[ $(qu postgres -c "SELECT count(*) FROM pg_tables WHERE schemaname = 'loop'") == 70 ]] ||
    { echo "roll: not the forty-two tables" >&2; exit 1; }
  [[ $(qu postgres -c "SELECT count(*) FROM pg_trigger WHERE tgrelid::regclass::text LIKE 'loop.%' AND NOT tgisinternal") == 38 ]] ||
    { echo "roll: not the thirty-eight triggers" >&2; exit 1; }
  ugrants=$(qu postgres -c "SELECT string_agg(format('%s:%s:%s', grantee, table_name, privs), ' ' ORDER BY grantee, table_name)
    FROM (SELECT grantee, table_name, string_agg(privilege_type, ',' ORDER BY privilege_type) AS privs
          FROM information_schema.table_privileges WHERE table_schema = 'loop' AND grantee <> 'postgres' GROUP BY 1, 2) s")
  [[ $ugrants == "$want" ]] || { echo "roll: table privileges are $ugrants" >&2; exit 1; }
  [[ $(qu postgres -c "SELECT count(*) FROM loop.runs WHERE parent_run_id IS NOT NULL") == 0 ]] || { echo "roll: an old run has a parent" >&2; exit 1; }
  qu facts_loader -c "INSERT INTO loop.runs (run_id, graph_id, graph_sha256, inputs, status, created_at, updated_at, parent_run_id)
      VALUES ('r9', 'task-dag-execute.json', '$h', '{}', 'WAITING_CHILDREN', now(), now(), 'r1');
    INSERT INTO loop.events (run_id, kind, body, created_at) VALUES ('r9', 'agent_message', '{}', now());
    INSERT INTO loop.effect_ledger (effect_id, run_id, effect_kind, target_ref, payload_json, status, created_at)
      VALUES ('fx-000000000000000000000009', 'r9', 'agent_message', 'r1', '{}', 'recorded', now());
    INSERT INTO loop.agent_messages (message_id, from_run_id, to_run_id, channel, message_type, payload_json, created_at)
      VALUES ('msg-000000000000000000000009', 'r9', 'r1', 'dag', 'request', '{}', now());
    INSERT INTO loop.connector_approvals (approval_id, connector_id, kind, action, params_json, requested_by)
      VALUES ('apr-000000000000000000000009', 'c1', 'github', 'create_pr', '{}', 'owner');"
  [[ $(qu facts_reader -c "SELECT count(*) FROM loop.effect_ledger") == 1 ]] || { echo "roll: facts_reader does not read the effect ledger" >&2; exit 1; }
  if qu facts_reader -c "SELECT count(*) FROM loop.agent_messages" > /dev/null 2>&1; then
    echo "roll: facts_reader reads loop.agent_messages" >&2; exit 1
  fi
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c 'DROP DATABASE upgrade'
  echo "test_facts_db_charts: ab62723d's loop-schema.sql (c1 at b60a2655) rolled to the current schema twice: 29 to 70 loop tables, every row kept, digest $fp"

  # The roll c1 takes now (Spec 0080): the database the file on main at c9108442 made, the one c1 runs with central-hub-app
  # a34b74e6 (kept beside this test because CI checks out one commit), with rows in every kind of table, then this file
  # (f4f62d08's) twice. It keeps every row, gains loop.studio_dashboards, takes the cloudflare connector the old CHECK
  # refused, and ends with the same digest, tables, triggers and grants as a new database.
  old_now=$top/.github/hosts-check/tests/loop-schema-c9108442.sql
  [[ $(sha256sum "$old_now" 2> /dev/null || shasum -a 256 "$old_now") == db4e17db0b38706ca368d75dcb6f80287e9c2487550dccacd207d2a30d9d0b6d\ * ]] ||
    { echo "loop-schema: $old_now is not c9108442's loop-schema.sql" >&2; exit 1; }
  if git -C "$top" cat-file -e c9108442 2> /dev/null; then
    git -C "$top" show c9108442:hosts/kubernetes/home/c1/apps/facts-db/files/loop-schema.sql | cmp -s - "$old_now" ||
      { echo "loop-schema: $old_now differs from c9108442's" >&2; exit 1; }
  fi
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c 'CREATE DATABASE upgrade'
  qu postgres -c "REVOKE CONNECT, TEMPORARY ON DATABASE upgrade FROM PUBLIC; GRANT CONNECT ON DATABASE upgrade TO facts_loader, facts_reader;"
  psql -X -q --single-transaction -v ON_ERROR_STOP=1 -U postgres -d upgrade -f "$old_now"
  [[ $(qu postgres -c "SELECT count(*) FROM pg_tables WHERE schemaname = 'loop'") == 34 ]] ||
    { echo "roll 0080: the old file did not make its thirty-four tables" >&2; exit 1; }
  [[ $(digest upgrade) == a4992e51aac754faa758390ee7d48d51 ]] || { echo "roll 0080: the old file's digest is not c9108442's" >&2; exit 1; }
  qu facts_loader -c "INSERT INTO loop.runs VALUES ('r1', 'g', '$h', '{}', 'RUNNING', NULL, NULL, NULL, now(), now());
    INSERT INTO loop.steps (run_id, step_index, node_id, round_num, status, output, receipt_sha256, created_at)
      VALUES ('r1', 0, 'n', 1, 'ok', '{}', '$h', now());
    INSERT INTO loop.events (run_id, kind, body, created_at) VALUES ('r1', 'created', '{}', now());
    INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, secret_ref, key_hint, lane, tokens_per_sec, measured_at)
      VALUES ('p1', 'P', 'openai', 'https://example.invalid', 'vault:providers/p1', '...abcd', 'api', 95.10, now());
    INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url, secret_ref)
      VALUES ('c1', 'C', 'grafana', 'https://example.invalid', 'vault:connectors/c1');
    INSERT INTO loop.workbench_models (model_id, provider_id, display_name, input_cost_per_mtok, latency_ms) VALUES ('m1', 'p1', 'M', 0.25, 420);
    INSERT INTO loop.scheduled_triggers (schedule_id, name, graph_id, interval_seconds, payload_json, enabled, next_run_at, created_by)
      VALUES ('sch-0123456789abcdef', 'S', 'task-dag-execute.json', 900, '{}', true, now(), 'owner');
    INSERT INTO loop.workbench_agents (agent_id, display_name, handle, connector_ids_json) VALUES ('a1', 'A', '@a1', '[\"c1\"]');
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('provider', 'p1', 'created', 'owner');
    INSERT INTO loop.harness_workers (worker_id, display_name) VALUES ('w1', 'W');
    INSERT INTO loop.ontology_kinds (kind, label, description, version) VALUES ('host', 'Host', 'A machine', '1');
    INSERT INTO loop.box_executions (box_id, agent_id, target, k8s_namespace, k8s_job_name, created_by, dry_run)
      VALUES ('bx-0123456789abcdef', 'a1', 'c1', 'hub-agents', 'hub-box-a1-01234567', 'owner', true);
    INSERT INTO loop.skill_sources (source_id, name, kind, repo_url, ref, created_by)
      VALUES ('src-0123456789abcdef', 'M', 'git_marketplace', 'https://git.example.com/marketplace', 'v1', 'owner');
    INSERT INTO loop.box_templates (template_id, name, base_image, created_by) VALUES ('bt-0123456789abcdef', 'B', '$img', 'owner');
    INSERT INTO loop.effect_ledger (effect_id, run_id, effect_kind, target_ref, payload_json, status, created_at)
      VALUES ('fx-000000000000000000000009', 'r1', 'child_run', 'r1', '{}', 'recorded', now());
    INSERT INTO loop.connector_approvals (approval_id, connector_id, kind, action, params_json, requested_by)
      VALUES ('apr-000000000000000000000009', 'c1', 'github', 'create_pr', '{}', 'owner');"
  if err=$(qu facts_loader -c "INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url)
      VALUES ('cf1', 'C', 'cloudflare', 'https://example.invalid')" 2>&1); then
    echo "roll 0080: the old file should refuse a cloudflare connector" >&2; exit 1
  fi
  [[ $err == *workbench_connectors_kind_check* ]] || { echo "roll 0080: refused for another reason: $err" >&2; exit 1; }
  [[ $(qu postgres -c "SELECT to_regclass('loop.studio_dashboards') IS NULL") == t ]] ||
    { echo "roll 0080: the old file made loop.studio_dashboards" >&2; exit 1; }
  rows_now="$rows_c1 UNION ALL SELECT md5(string_agg(x::text, '' ORDER BY x::text)) FROM loop.effect_ledger x
    UNION ALL SELECT md5(string_agg(x::text, '' ORDER BY x::text)) FROM loop.connector_approvals x"
  before=$(qu postgres -c "$rows_now")
  for _ in 1 2; do
    psql -X -q --single-transaction -v ON_ERROR_STOP=1 -U postgres -d upgrade -f "$c1/apps/facts-db/files/loop-schema.sql"
  done
  [[ $(qu postgres -c "$rows_now") == "$before" ]] || { echo "roll 0080: a row changed" >&2; exit 1; }
  [[ $(digest upgrade) == "$fp" ]] || { echo "roll 0080: the rolled digest is not a new database's" >&2; exit 1; }
  [[ $(qu postgres -c "SELECT count(*) FROM pg_tables WHERE schemaname = 'loop'") == 70 ]] ||
    { echo "roll 0080: not the forty-two tables" >&2; exit 1; }
  [[ $(qu postgres -c "SELECT count(*) FROM pg_trigger WHERE tgrelid::regclass::text LIKE 'loop.%' AND NOT tgisinternal") == 38 ]] ||
    { echo "roll 0080: not the thirty-eight triggers" >&2; exit 1; }
  ugrants=$(qu postgres -c "SELECT string_agg(format('%s:%s:%s', grantee, table_name, privs), ' ' ORDER BY grantee, table_name)
    FROM (SELECT grantee, table_name, string_agg(privilege_type, ',' ORDER BY privilege_type) AS privs
          FROM information_schema.table_privileges WHERE table_schema = 'loop' AND grantee <> 'postgres' GROUP BY 1, 2) s")
  [[ $ugrants == "$want" ]] || { echo "roll 0080: table privileges are $ugrants" >&2; exit 1; }
  qu facts_loader -c "INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url) VALUES ('cf1', 'C', 'cloudflare', 'https://example.invalid');
    INSERT INTO loop.studio_dashboards (id, name, payload_json, updated_by) VALUES ('ops', 'Ops', '{}', 'owner');
    UPDATE loop.studio_dashboards SET payload_json = '{\"pages\": []}', updated_at = now() WHERE id = 'ops';"
  if qu facts_reader -c "SELECT count(*) FROM loop.studio_dashboards" > /dev/null 2>&1; then
    echo "roll 0080: facts_reader reads loop.studio_dashboards" >&2; exit 1
  fi
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c 'DROP DATABASE upgrade'
  echo "test_facts_db_charts: c9108442's loop-schema.sql (c1 at a34b74e6) rolled to the current schema twice: 34 to 70 loop tables, every row kept, digest $fp"

  # The roll c1 takes now (1fbb0fb7: web_feed, chat room columns, Spec 0082 synergy tables): the database the file on
  # main at 8bd7171e made (c1 at f4f62d08, kept beside this test because CI checks out one commit), with rows in every
  # kind of table including chat_threads and chat_messages, then this file (1fbb0fb7's) twice. It keeps every row, adds
  # the six chat columns and two indexes, gains the five synergy tables, accepts web_feed connectors, and ends with the
  # same digest, tables, triggers and grants as a new database.
  old_8bd=$top/.github/hosts-check/tests/loop-schema-8bd7171e.sql
  [[ $(sha256sum "$old_8bd" 2> /dev/null || shasum -a 256 "$old_8bd") == 7440c7e7701cd0bf4f831e09e13ed93f2b1cb520a45ffc6f2cbc76f1666e8def\ * ]] ||
    { echo "loop-schema: $old_8bd is not 8bd7171e's loop-schema.sql" >&2; exit 1; }
  if git -C "$top" cat-file -e 8bd7171e 2> /dev/null; then
    git -C "$top" show 8bd7171e:hosts/kubernetes/home/c1/apps/facts-db/files/loop-schema.sql | cmp -s - "$old_8bd" ||
      { echo "loop-schema: $old_8bd differs from 8bd7171e's" >&2; exit 1; }
  fi
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c 'CREATE DATABASE upgrade'
  qu postgres -c "REVOKE CONNECT, TEMPORARY ON DATABASE upgrade FROM PUBLIC; GRANT CONNECT ON DATABASE upgrade TO facts_loader, facts_reader;"
  psql -X -q --single-transaction -v ON_ERROR_STOP=1 -U postgres -d upgrade -f "$old_8bd"
  [[ $(qu postgres -c "SELECT count(*) FROM pg_tables WHERE schemaname = 'loop'") == 35 ]] ||
    { echo "roll 0082: the old file did not make its thirty-five tables" >&2; exit 1; }
  [[ $(digest upgrade) == 22a9ed27dcdc92d936eccb1c89ea879c ]] || { echo "roll 0082: the old file's digest is not 8bd7171e's" >&2; exit 1; }
  qu facts_loader -c "INSERT INTO loop.runs VALUES ('r1', 'g', '$h', '{}', 'RUNNING', NULL, NULL, NULL, now(), now());
    INSERT INTO loop.steps (run_id, step_index, node_id, round_num, status, output, receipt_sha256, created_at)
      VALUES ('r1', 0, 'n', 1, 'ok', '{}', '$h', now());
    INSERT INTO loop.events (run_id, kind, body, created_at) VALUES ('r1', 'created', '{}', now());
    INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, secret_ref, key_hint, lane, tokens_per_sec, measured_at)
      VALUES ('p1', 'P', 'openai', 'https://example.invalid', 'vault:providers/p1', '...abcd', 'api', 95.10, now());
    INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url, secret_ref)
      VALUES ('c1', 'C', 'cloudflare', 'https://example.invalid', 'vault:connectors/c1');
    INSERT INTO loop.workbench_models (model_id, provider_id, display_name, input_cost_per_mtok, latency_ms) VALUES ('m1', 'p1', 'M', 0.25, 420);
    INSERT INTO loop.scheduled_triggers (schedule_id, name, graph_id, interval_seconds, payload_json, enabled, next_run_at, created_by)
      VALUES ('sch-0123456789abcdef', 'S', 'task-dag-execute.json', 900, '{}', true, now(), 'owner');
    INSERT INTO loop.workbench_agents (agent_id, display_name, handle, connector_ids_json) VALUES ('a1', 'A', '@a1', '[\"c1\"]');
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('provider', 'p1', 'created', 'owner');
    INSERT INTO loop.harness_workers (worker_id, display_name) VALUES ('w1', 'W');
    INSERT INTO loop.ontology_kinds (kind, label, description, version) VALUES ('host', 'Host', 'A machine', '1');
    INSERT INTO loop.box_executions (box_id, agent_id, target, k8s_namespace, k8s_job_name, created_by, dry_run)
      VALUES ('bx-0123456789abcdef', 'a1', 'c1', 'hub-agents', 'hub-box-a1-01234567', 'owner', true);
    INSERT INTO loop.skill_sources (source_id, name, kind, repo_url, ref, created_by)
      VALUES ('src-0123456789abcdef', 'M', 'git_marketplace', 'https://git.example.com/marketplace', 'v1', 'owner');
    INSERT INTO loop.box_templates (template_id, name, base_image, created_by) VALUES ('bt-0123456789abcdef', 'B', '$img', 'owner');
    INSERT INTO loop.effect_ledger (effect_id, run_id, effect_kind, target_ref, payload_json, status, created_at)
      VALUES ('fx-000000000000000000000009', 'r1', 'child_run', 'r1', '{}', 'recorded', now());
    INSERT INTO loop.connector_approvals (approval_id, connector_id, kind, action, params_json, requested_by)
      VALUES ('apr-000000000000000000000009', 'c1', 'github', 'create_pr', '{}', 'owner');
    INSERT INTO loop.studio_dashboards (id, name, payload_json, updated_by) VALUES ('ops', 'Ops', '{}', 'owner');
    INSERT INTO loop.chat_threads (thread_id, agent_id, title) VALUES ('ct-00000001', 'a1', 'Pre-upgrade');
    INSERT INTO loop.chat_messages (message_id, thread_id, seq, role, content) VALUES ('cm-00000001', 'ct-00000001', 1, 'user', 'hi');"
  if err=$(qu facts_loader -c "INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url)
      VALUES ('wf1', 'F', 'web_feed', 'https://example.invalid')" 2>&1); then
    echo "roll 0082: the old file should refuse a web_feed connector" >&2; exit 1
  fi
  [[ $err == *workbench_connectors_kind_check* ]] || { echo "roll 0082: refused for another reason: $err" >&2; exit 1; }
  [[ $(qu postgres -c "SELECT to_regclass('loop.workspace_leases') IS NULL") == t ]] ||
    { echo "roll 0082: the old file made loop.workspace_leases" >&2; exit 1; }
  rows_8bd="$rows_now UNION ALL SELECT md5(string_agg(x::text, '' ORDER BY x::text)) FROM loop.studio_dashboards x
    UNION ALL SELECT md5(string_agg((to_jsonb(t) - 'project_id' - 'mode' - 'parent_thread_id' - 'participants_json')::text, '' ORDER BY t.thread_id)) FROM loop.chat_threads t
    UNION ALL SELECT md5(string_agg((to_jsonb(m) - 'sender_agent_id' - 'idempotency_key')::text, '' ORDER BY m.message_id)) FROM loop.chat_messages m"
  before=$(qu postgres -c "$rows_8bd")
  for _ in 1 2; do
    psql -X -q --single-transaction -v ON_ERROR_STOP=1 -U postgres -d upgrade -f "$c1/apps/facts-db/files/loop-schema.sql"
  done
  [[ $(qu postgres -c "$rows_8bd") == "$before" ]] || { echo "roll 0082: a row changed" >&2; exit 1; }
  [[ $(digest upgrade) == "$fp" ]] || { echo "roll 0082: the rolled digest is not a new database's" >&2; exit 1; }
  [[ $(qu postgres -c "SELECT count(*) FROM pg_tables WHERE schemaname = 'loop'") == 70 ]] ||
    { echo "roll 0082: not the forty-two tables" >&2; exit 1; }
  [[ $(qu postgres -c "SELECT count(*) FROM pg_trigger WHERE tgrelid::regclass::text LIKE 'loop.%' AND NOT tgisinternal") == 38 ]] ||
    { echo "roll 0082: not the thirty-eight triggers" >&2; exit 1; }
  ugrants=$(qu postgres -c "SELECT string_agg(format('%s:%s:%s', grantee, table_name, privs), ' ' ORDER BY grantee, table_name)
    FROM (SELECT grantee, table_name, string_agg(privilege_type, ',' ORDER BY privilege_type) AS privs
          FROM information_schema.table_privileges WHERE table_schema = 'loop' AND grantee <> 'postgres' GROUP BY 1, 2) s")
  [[ $ugrants == "$want" ]] || { echo "roll 0082: table privileges are $ugrants" >&2; exit 1; }
  [[ $(qu facts_loader -c "SELECT format('%s:%s:%s', project_id, mode, participants_json) FROM loop.chat_threads WHERE thread_id = 'ct-00000001'") == "general:direct:[]" ]] ||
    { echo "roll 0082: pre-upgrade chat_thread defaults wrong" >&2; exit 1; }
  qu facts_loader -c "INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url) VALUES ('wf1', 'F', 'web_feed', 'https://example.invalid');
    INSERT INTO loop.workspace_leases (lease_id, fencing_token, holder_actor, host_label, repo, branch, path_globs_json, mode, ttl_seconds, expires_at, heartbeat_at)
      VALUES ('ls-0123456789abcdef', 1, 'agent', 'agent-box', 'jonhill90/central-hub', 'feat/x', '[\"*\"]', 'exclusive_write', 600, now() + interval '10 min', now());
    INSERT INTO loop.workspace_lease_events (kind, lease_id, actor) VALUES ('acquired', 'ls-0123456789abcdef', 'agent');
    INSERT INTO loop.handoff_packets (handoff_id, task_id, from_actor, to_agent, repo, branch, base_sha, head_sha, diff_sha256, check_command, next_action)
      VALUES ('hp-0123456789abcdef', 't1', 'builder', 'verifier', 'jonhill90/central-hub', 'feat/x', '$h40', '$h40', '$h', 'pytest', 'verify');
    INSERT INTO loop.minted_ids (namespace, minted_id, actor) VALUES ('spec_id', '0082', 'agent');
    INSERT INTO loop.synergy_sequences (name, value) VALUES ('fencing_token', 1);"
  [[ $(qu facts_reader -c "SELECT count(*) FROM loop.workspace_leases") == 1 ]] ||
    { echo "roll 0082: facts_reader does not read loop.workspace_leases" >&2; exit 1; }
  psql -X -q -v ON_ERROR_STOP=1 -U postgres -d postgres -c 'DROP DATABASE upgrade'
  echo "test_facts_db_charts: 8bd7171e's loop-schema.sql (c1 at f4f62d08) rolled to the current schema twice: 35 to 70 loop tables, every row kept, digest $fp"

  # loopApp: the Job's one run, loop-schema.sql then files/loop-app.sql, over the database above. The graph's tables in
  # schema public, as init.sql makes them: facts_loader owns them, facts_reader reads them.
  q postgres -c "GRANT USAGE ON SCHEMA public TO facts_loader, facts_reader;
    CREATE TABLE public.entities (entity_id TEXT PRIMARY KEY, kind TEXT NOT NULL, label TEXT NOT NULL, created_at TEXT NOT NULL);
    ALTER TABLE public.entities OWNER TO facts_loader; GRANT SELECT ON public.entities TO facts_reader;
    INSERT INTO public.entities VALUES ('e1', 'k', 'l', 't');"
  # The password file the Job mounts, here in the temp folder; a quote and a backslash in it show psql quotes it.
  printf '%s' "pw'with\\odd:chars" > "$tmp/loop-app-password"
  sed "s#/var/run/facts-db/credentials/loop-app-password#$tmp/loop-app-password#" "$c1/apps/facts-db/files/loop-app.sql" \
    > "$tmp/loop-app.sql"
  [[ $(grep -c "$tmp/loop-app-password" "$tmp/loop-app.sql") == 1 ]] || { echo "loop-app: the password path moved" >&2; exit 1; }
  run_app() {
    psql -X -q --single-transaction -v ON_ERROR_STOP=1 -U postgres -d facts \
      -f "$c1/apps/facts-db/files/loop-schema.sql" -f "$tmp/loop-app.sql"
  }
  run_app
  run_app
  # Stray grants and attributes a later run must take back: on public, extra rights on loop, a membership, TEMPORARY.
  q postgres -c "GRANT USAGE, CREATE ON SCHEMA public TO loop_app; GRANT SELECT, INSERT ON public.entities TO loop_app;
    GRANT DELETE, TRUNCATE ON loop.steps TO loop_app; GRANT UPDATE ON loop.events TO loop_app;
    GRANT facts_loader TO loop_app; GRANT TEMPORARY, CREATE ON DATABASE facts TO loop_app;
    ALTER ROLE loop_app CREATEDB INHERIT;"
  run_app
  [[ $(q postgres -c "SELECT rolcanlogin, rolinherit, rolsuper, rolcreatedb, rolcreaterole, rolreplication, rolbypassrls,
      rolpassword LIKE 'SCRAM-SHA-256\$%' FROM pg_authid WHERE rolname = 'loop_app'") == "t|f|f|f|f|f|f|t" ]] ||
    { echo "loop-app: loop_app's attributes are wrong" >&2; exit 1; }
  [[ $(q postgres -c "SELECT count(*) FROM pg_auth_members WHERE member = 'loop_app'::regrole") == 0 ]] ||
    { echo "loop-app: loop_app is a member of a role" >&2; exit 1; }
  # Exactly facts_loader's grants on loop's tables and sequences, and facts_loader's own are unchanged.
  privs() {
    q postgres -c "SELECT string_agg(format('%s:%s', c.relname, a.privilege_type), ' ' ORDER BY c.relname, a.privilege_type)
      FROM pg_class c, aclexplode(c.relacl) a WHERE c.relnamespace = 'loop'::regnamespace AND a.grantee = '$1'::regrole"
  }
  [[ $(privs loop_app) == "$(privs facts_loader)" && -n $(privs loop_app) ]] ||
    { echo "loop-app: loop_app's grants on loop are $(privs loop_app)" >&2; exit 1; }
  grants=$(q postgres -c "SELECT string_agg(format('%s:%s:%s', grantee, table_name, privs), ' ' ORDER BY grantee, table_name)
    FROM (SELECT grantee, table_name, string_agg(privilege_type, ',' ORDER BY privilege_type) AS privs
          FROM information_schema.table_privileges WHERE table_schema = 'loop' AND grantee = 'facts_loader' GROUP BY 1, 2) s")
  [[ $grants == "${want%% facts_reader:*}" ]] ||
    { echo "loop-app: facts_loader's grants changed: $grants" >&2; exit 1; }
  acl=$(q postgres -c "SELECT nspacl FROM pg_namespace WHERE nspname = 'loop'")
  [[ $acl == "{postgres=UC/postgres,facts_reader=U/postgres,facts_loader=U/postgres,loop_app=U/postgres}" ]] ||
    { echo "loop-app: schema loop's privileges are $acl" >&2; exit 1; }
  [[ $(q postgres -c "SELECT datacl FROM pg_database WHERE datname = 'facts'") == *"loop_app=c/postgres"* ]] ||
    { echo "loop-app: loop_app has not CONNECT alone" >&2; exit 1; }
  [[ $(q postgres -c "SELECT count(*) FROM pg_class c, aclexplode(c.relacl) a
      WHERE c.relnamespace = 'public'::regnamespace AND a.grantee = 'loop_app'::regrole") == 0 ]] ||
    { echo "loop-app: loop_app holds a grant in public" >&2; exit 1; }
  # As loop_app: it reads and writes loop as facts_loader does, still behind every trigger, and reaches nothing in public.
  q loop_app -c "INSERT INTO loop.runs VALUES ('r2', 'g', '$h', '{}', 'RUNNING', NULL, NULL, NULL, now(), now());
    INSERT INTO loop.steps (run_id, step_index, node_id, round_num, status, output, receipt_sha256, created_at)
      VALUES ('r2', 0, 'n', 1, 'ok', '{}', '$h', now());
    INSERT INTO loop.events (run_id, kind, body, created_at) VALUES ('r2', 'created', '{}', now());
    INSERT INTO loop.steer_inbox (run_id, message, created_at) VALUES ('r2', 'm', now());
    INSERT INTO loop.usage_ledger (principal, run_id, model, tokens_in, tokens_out) VALUES ('p', 'r2', 'm', 1, 2);
    UPDATE loop.runs SET status = 'DELIVERED', updated_at = now() WHERE run_id = 'r2';
    UPDATE loop.steer_inbox SET consumed_step_index = 0, consumed_at = now() WHERE run_id = 'r2';
    INSERT INTO loop.workbench_agents (agent_id, display_name, handle) VALUES ('a2', 'A', '@a2');
    UPDATE loop.workbench_agents SET role = 'r'; DELETE FROM loop.workbench_agents WHERE agent_id = 'a2';
    INSERT INTO loop.work_tasks (id, title) VALUES ('t2', 'T');
    INSERT INTO loop.work_events (task_id, kind, actor) VALUES ('t2', 'created', 'owner');
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('agent', 'a2', 'created', 'owner');
    INSERT INTO loop.runtime_facts (fact_id, subject, predicate, object, trust_grade, evidence_kind, evidence_ref, evidence_sha256)
      VALUES ('rf-00000010', 'host:h2', 'runs', 'x', 'sourced', 'doc', 'd', repeat('0', 64));
    INSERT INTO loop.chat_threads (thread_id, agent_id, title) VALUES ('ct-00000002', 'a2', 'T');
    INSERT INTO loop.chat_messages (message_id, thread_id, seq, role, content) VALUES ('cm-00000010', 'ct-00000002', 1, 'user', 'hi');
    UPDATE loop.chat_threads SET message_count = 1, updated_at = now() WHERE thread_id = 'ct-00000002';
    INSERT INTO loop.operator_rules (id, rule_key, operator_id, scope_predicate, directive, enforcement_mode, evidence_ref, created_at, updated_at)
      VALUES ('rule1', 'key1', 'operator', 'all', 'test', 'inject', 'proof', now(), now());
    INSERT INTO loop.idea_ledger (id, batch_id, operator_id, raw_text, summary, source_harness, created_at, updated_at)
      VALUES ('idea1', 'batch1', 'operator', 'test idea', 'test', 'antigravity', now(), now());
    INSERT INTO loop.harness_workers (worker_id, display_name) VALUES ('w2', 'W');
    INSERT INTO loop.harness_jobs (job_id, job_kind, harness, agent_id, run_id, step_id, prompt_text)
      VALUES ('hj-00000010', 'loop_step', 'antigravity', 'a2', 'r2', 's1', 'p');
    UPDATE loop.harness_jobs SET status = 'expired', completed_at = now() WHERE job_id = 'hj-00000010';
    UPDATE loop.harness_workers SET status = 'offline' WHERE worker_id = 'w2';
    INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, secret_ref)
      VALUES ('p5', 'P', 'openai', 'https://example.invalid', 'vault:providers/p5');
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor, summary) VALUES ('secret', 'providers/p5', 'updated', 'owner', 'secret saved');
    DELETE FROM loop.workbench_providers WHERE provider_id = 'p5';
    INSERT INTO loop.ontology_kinds (kind, label, description, version) VALUES ('service', 'Service', 'd', '1');
    UPDATE loop.ontology_kinds SET label = 'Svc' WHERE kind = 'service';
    INSERT INTO loop.ontology_predicates (predicate, subject_kinds_json, object_kinds_json, object_scalar, cardinality, description, version)
      VALUES ('port', '[\"service\"]', '\"integer\"', true, 'one', 'd', '1');
    UPDATE loop.ontology_meta SET kind_count = 2, predicate_count = 2;
    DELETE FROM loop.ontology_predicates WHERE predicate = 'port'; DELETE FROM loop.ontology_kinds WHERE kind = 'service';
    INSERT INTO loop.box_executions (box_id, agent_id, target, k8s_namespace, k8s_job_name, created_by)
      VALUES ('bx-00000000000000a2', 'a2', 'c1', 'hub-agents', 'hub-box-a2-000000a2', 'owner');
    UPDATE loop.box_executions SET status = 'failed', exit_code = 1, finished_at = now() WHERE box_id = 'bx-00000000000000a2';
    INSERT INTO loop.box_events (box_id, kind, line) VALUES ('bx-00000000000000a2', 'stderr', 'boom');
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('box', 'bx-00000000000000a2', 'created', 'owner');
    INSERT INTO loop.scheduled_triggers (schedule_id, name, graph_id, interval_seconds, enabled, next_run_at, created_by)
      VALUES ('sch-00000000000000a2', 'S', 'error-recovery.json', 300, true, now(), 'owner');
    UPDATE loop.scheduled_triggers SET enabled = false, next_run_at = NULL WHERE schedule_id = 'sch-00000000000000a2';
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('schedule', 'sch-00000000000000a2', 'deleted', 'owner');
    DELETE FROM loop.scheduled_triggers WHERE schedule_id = 'sch-00000000000000a2';
    INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url) VALUES ('c2', 'C', 'tailscale', 'https://example.invalid');
    DELETE FROM loop.workbench_connectors WHERE id = 'c2';
    INSERT INTO loop.skill_sources (source_id, name, kind, skill_markdown, created_by)
      VALUES ('src-00000000000000a2', 'S', 'custom_skill', '# S', 'owner');
    UPDATE loop.skill_sources SET description = 'd', updated_at = now() WHERE source_id = 'src-00000000000000a2';
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('skill_source', 'src-00000000000000a2', 'deleted', 'owner');
    DELETE FROM loop.skill_sources WHERE source_id = 'src-00000000000000a2';
    INSERT INTO loop.box_templates (template_id, name, base_image, created_by) VALUES ('bt-00000000000000a2', 'T2', '$img', 'owner');
    UPDATE loop.box_templates SET egress_policy = 'deny_all', updated_at = now() WHERE template_id = 'bt-00000000000000a2';
    INSERT INTO loop.workbench_changes (entity_kind, entity_id, op, actor) VALUES ('box_template', 'bt-00000000000000a2', 'deleted', 'owner');
    DELETE FROM loop.box_templates WHERE template_id = 'bt-00000000000000a2';"
  [[ $(q loop_app -c "SELECT count(*) FROM loop.scheduled_triggers") == 1 ]] || { echo "loop-app: loop_app does not read loop.scheduled_triggers" >&2; exit 1; }
  refused loop_app "TRUNCATE loop.scheduled_triggers" "permission denied for table scheduled_triggers"
  [[ $(q loop_app -c "SELECT count(*) FROM loop.skill_sources") == 3 ]] || { echo "loop-app: loop_app does not read loop.skill_sources" >&2; exit 1; }
  refused loop_app "TRUNCATE loop.skill_sources" "permission denied for table skill_sources"
  [[ $(q loop_app -c "SELECT count(*) FROM loop.box_templates") == 3 ]] || { echo "loop-app: loop_app does not read loop.box_templates" >&2; exit 1; }
  q loop_app -c "INSERT INTO loop.studio_dashboards (id, name, payload_json, updated_by) VALUES ('a2', 'A2', '{}', 'loop-app');
    UPDATE loop.studio_dashboards SET name = 'A3', updated_at = now() WHERE id = 'a2'; DELETE FROM loop.studio_dashboards WHERE id = 'a2';
    INSERT INTO loop.workspace_leases (lease_id, fencing_token, holder_actor, host_label, repo, branch, path_globs_json, mode, ttl_seconds, expires_at, heartbeat_at)
      VALUES ('ls-aaaaaaaaaaaaaaaa', 99, 'loop-app', 'agent-box', 'jonhill90/central-hub', 'feat/la', '[\"*\"]', 'exclusive_write', 600, now() + interval '10 min', now());
    INSERT INTO loop.workspace_lease_events (kind, lease_id, actor) VALUES ('acquired', 'ls-aaaaaaaaaaaaaaaa', 'loop-app');
    DELETE FROM loop.workspace_lease_events WHERE lease_id = 'ls-aaaaaaaaaaaaaaaa';
    DELETE FROM loop.workspace_leases WHERE lease_id = 'ls-aaaaaaaaaaaaaaaa';
    INSERT INTO loop.signal_sources (source_id, name, kind, url, category) VALUES ('la-src', 'LA', 'rss', 'https://example.invalid/la.xml', 'research');
    INSERT INTO loop.signals (signal_id, source_id, canonical_url, title, url, category, depends_on_json, done_gate)
      VALUES ('sig-la-01', 'la-src', 'https://example.invalid/la-1', 'LA', 'https://example.invalid/la-1', 'research', '[]', 'LA gate');
    UPDATE loop.signals SET status = 'saved' WHERE signal_id = 'sig-la-01';
    DELETE FROM loop.signals WHERE signal_id = 'sig-la-01';
    DELETE FROM loop.signal_sources WHERE source_id = 'la-src';"
  [[ $(q loop_app -c "SELECT count(*) FROM loop.studio_dashboards") == 1 ]] || { echo "loop-app: loop_app does not read loop.studio_dashboards" >&2; exit 1; }
  refused loop_app "TRUNCATE loop.studio_dashboards" "permission denied for table studio_dashboards"
  refused loop_app "TRUNCATE loop.workspace_leases" "permission denied for table workspace_leases"
  refused loop_app "TRUNCATE loop.signal_sources" "permission denied for table signal_sources"
  refused loop_app "TRUNCATE loop.signals" "permission denied for table signals"
  [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'USAGE', 'UPDATE']) p
      WHERE has_sequence_privilege('loop_app', 'loop.workspace_lease_events_event_id_seq', p)") == SELECT,USAGE ]] ||
    { echo "loop-app: loop_app's rights on loop.workspace_lease_events_event_id_seq" >&2; exit 1; }
  refused loop_app "TRUNCATE loop.box_templates" "permission denied for table box_templates"
  [[ $(q loop_app -c "SELECT count(*) FROM loop.ontology_meta") == 1 ]] || { echo "loop-app: loop_app does not read loop.ontology_meta" >&2; exit 1; }
  [[ $(q loop_app -c "SELECT count(*) FROM loop.box_executions") == 2 ]] || { echo "loop-app: loop_app does not read loop.box_executions" >&2; exit 1; }
  [[ $(q loop_app -c "SELECT count(*) FROM loop.box_events") == 4 ]] || { echo "loop-app: loop_app does not read loop.box_events" >&2; exit 1; }
  refused loop_app "UPDATE loop.box_events SET line = 'x'" "permission denied for table box_events"
  for t in box_executions box_events; do
    refused loop_app "DELETE FROM loop.$t" "permission denied for table $t"
    refused loop_app "TRUNCATE loop.$t" "permission denied for table $t"
  done
  [[ $(q postgres -c "SELECT string_agg(p, ',' ORDER BY p) FROM unnest(ARRAY['SELECT', 'USAGE', 'UPDATE']) p
      WHERE has_sequence_privilege('loop_app', 'loop.box_events_seq_seq', p)") == SELECT,USAGE ]] ||
    { echo "loop-app: loop_app's rights on loop.box_events_seq_seq" >&2; exit 1; }
  for t in ontology_meta ontology_kinds ontology_predicates; do
    refused loop_app "TRUNCATE loop.$t" "permission denied for table $t"
  done
  [[ $(q loop_app -c "SELECT count(*) FROM loop.runs") == 4 ]] || { echo "loop-app: loop_app does not read loop.runs" >&2; exit 1; }
  [[ $(q loop_app -c "SELECT count(*) FROM loop.chat_messages") == 5 ]] || { echo "loop-app: loop_app does not read loop.chat_messages" >&2; exit 1; }
  refused loop_app "DELETE FROM loop.chat_threads" "permission denied for table chat_threads"
  refused loop_app "UPDATE loop.chat_messages SET content = 'x'" "permission denied for table chat_messages"
  [[ $(q loop_app -c "SELECT count(*) FROM loop.harness_jobs") == 2 ]] || { echo "loop-app: loop_app does not read loop.harness_jobs" >&2; exit 1; }
  for t in steps events usage_ledger runtime_facts workbench_changes work_events chat_messages harness_workers harness_jobs; do
    refused loop_app "DELETE FROM loop.$t" "permission denied for table $t"
    refused loop_app "TRUNCATE loop.$t" "permission denied for table $t"
  done
  refused loop_app "UPDATE loop.steps SET created_at = now()" "permission denied for table steps"
  refused loop_app "DELETE FROM loop.runs" "permission denied for table runs"
  refused loop_app "DELETE FROM loop.work_tasks" "permission denied for table work_tasks"
  refused loop_app "UPDATE loop.runs SET status = 'RUNNING' WHERE run_id = 'r2'" "a DELIVERED run is final"
  refused loop_app "UPDATE loop.steer_inbox SET message = 'x' WHERE run_id = 'r2'" "consumed once"
  refused loop_app "ALTER TABLE loop.steps DISABLE TRIGGER steps_append_only" "must be owner of table steps"
  refused loop_app "CREATE TABLE loop.x (a int)" "permission denied for schema loop"
  refused loop_app "SELECT * FROM public.entities" "permission denied for schema public"
  refused loop_app "INSERT INTO public.entities VALUES ('e2', 'k', 'l', 't')" "permission denied for schema public"
  refused loop_app "CREATE TABLE public.x (a int)" "permission denied for schema public"
  refused loop_app "CREATE TEMP TABLE x (a int)" "permission denied to create temporary tables"
  refused loop_app "SET ROLE facts_loader" "permission denied to set role"
  [[ $(q facts_reader -c "SELECT count(*) FROM public.entities") == 1 ]] || { echo "loop-app: the graph lost its row" >&2; exit 1; }
  # A grant on public to PUBLIC would reach loop_app too: the run's own check refuses it and rolls the whole run back.
  q postgres -c "GRANT SELECT ON public.entities TO PUBLIC; GRANT SELECT ON loop.runs TO stranger;"
  if err=$(run_app 2>&1); then echo "loop-app: a run with a public grant to PUBLIC should fail" >&2; exit 1; fi
  [[ $err == *"loop_app holds a privilege on schema public"* ]] || { echo "loop-app: refused for another reason: $err" >&2; exit 1; }
  [[ $(q postgres -c "SELECT count(*) FROM information_schema.table_privileges WHERE grantee = 'stranger'") == 1 ]] ||
    { echo "loop-app: the failed run was not rolled back" >&2; exit 1; }
  q postgres -c "REVOKE SELECT ON public.entities FROM PUBLIC;"
  run_app
  [[ $(q postgres -c "SELECT count(*) FROM information_schema.table_privileges WHERE grantee = 'stranger'") == 0 ]] ||
    { echo "loop-app: a stray grant survived" >&2; exit 1; }
  echo "test_facts_db_charts: loop-app.sql gave loop_app facts_loader's loop grants and nothing on public"

  # The workbench's tables were emptied above; a row in each, and the ontology projection replaced whole the way a sync does,
  # so every table of loop has rows for the dump to carry.
  q facts_loader -c "INSERT INTO loop.workbench_providers (provider_id, display_name, kind, base_url, secret_ref, key_hint)
      VALUES ('p1', 'P', 'openai', 'https://example.invalid', 'openbao:c1/p1', '...abcd');
    INSERT INTO loop.workbench_models (model_id, provider_id, display_name) VALUES ('m1', 'p1', 'M');
    INSERT INTO loop.workbench_agents (agent_id, display_name, handle) VALUES ('a1', 'A', '@a1');
    INSERT INTO loop.workbench_connectors (id, name, kind, endpoint_url, secret_ref, key_hint)
      VALUES ('c1', 'C', 'grafana', 'https://example.invalid', 'openbao:c1/c1', '...abcd');
    INSERT INTO loop.workbench_plugins (id, kind, name) VALUES ('skill:s1', 'skill', 'S');
    DELETE FROM loop.ontology_meta; DELETE FROM loop.ontology_kinds; DELETE FROM loop.ontology_predicates;
    INSERT INTO loop.ontology_meta (version, sha256, kind_count, predicate_count) VALUES ('1', '$h', 2, 2);
    INSERT INTO loop.ontology_kinds (kind, label, description, version) VALUES ('host', 'Host', 'A machine', '1'),
      ('service', 'Service', 'A service', '1');
    INSERT INTO loop.ontology_predicates (predicate, subject_kinds_json, object_kinds_json, object_scalar, cardinality, description, version)
      VALUES ('runs', '[\"host\"]', '[\"service\"]', false, 'many', 'd', '1'),
             ('has_status', '[\"host\"]', '\"string\"', true, 'one', 'd', '1');"

  # The nightly dump. The same server, now with the live render's pg_hba.conf (and TLS, which its hostssl lines need), dumped
  # the way c1-backup-volumes.sh does in the pod: pg_dumpall --no-role-passwords -U postgres on the socket, with no password
  # anywhere. Peer compares the client's OS user with the role: in the pod both are postgres (uid 999); here the OS user is
  # this runner's, so a pg_ident.conf map names it postgres. That map is the one change to the render's lines. Then every
  # other role on the socket needs a password, and the dump goes into a fresh PostgreSQL 16 the way the runbook restores it,
  # with the same tables, rows, privileges and triggers in schemas public and loop.
  python3 -I - "$out/app-c1-facts-db-live.yaml" "$tmp/pg_hba.rendered" <<'EOF'
import pathlib
import sys

import yaml

(cm,) = [d for d in yaml.safe_load_all(pathlib.Path(sys.argv[1]).read_text())
         if d and d["kind"] == "ConfigMap" and d["metadata"]["name"] == "facts-db-init"]
pathlib.Path(sys.argv[2]).write_text(cm["data"]["pg_hba.conf"])
EOF
  sed 's/^local   all  postgres  peer$/& map=proof/' "$tmp/pg_hba.rendered" > "$tmp/pg_hba.conf"
  [[ $(diff "$tmp/pg_hba.rendered" "$tmp/pg_hba.conf" | grep -c '^>') == 1 ]] || { echo "backup: the peer line is not in the render" >&2; exit 1; }
  printf 'proof %s postgres\n' "$(id -un)" > "$tmp/pg_ident.conf"
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj /CN=facts-db -days 1 \
    -keyout "$tmp/tls.key" -out "$tmp/tls.crt" 2> /dev/null
  chmod 0600 "$tmp/tls.key"
  pg_ctl -D "$pgdata" -m fast -w stop > /dev/null
  opts="-c listen_addresses='' -k $tmp -c hba_file=$tmp/pg_hba.conf -c ident_file=$tmp/pg_ident.conf"
  opts+=" -c ssl=on -c ssl_cert_file=$tmp/tls.crt -c ssl_key_file=$tmp/tls.key"
  LC_ALL=C pg_ctl -D "$pgdata" -l "$tmp/pg.log" -w -o "$opts" start > /dev/null
  unset PGPASSWORD PGPASSFILE
  export PGPASSFILE=/nonexistent
  for role in facts_loader facts_reader loop_app; do
    if err=$(psql -X -w -At -U "$role" -d facts -c 'SELECT 1' 2>&1); then echo "backup: $role got in on the socket without a password" >&2; exit 1; fi
    [[ $err == *"no password supplied"* ]] || { echo "backup: $role refused for another reason: $err" >&2; exit 1; }
  done
  [[ $(psql -X -w -At -U postgres -d facts -c 'SHOW hba_file') == "$tmp/pg_hba.conf" ]] ||
    { echo "backup: the server is not on the rendered pg_hba.conf" >&2; exit 1; }
  pg_dumpall -w --no-role-passwords -U postgres > "$tmp/dump.sql"
  grep -q '^-- PostgreSQL database cluster dump complete' "$tmp/dump.sql" || { echo "backup: the dump did not finish" >&2; exit 1; }
  if grep -q 'SCRAM-SHA-256\$' "$tmp/dump.sql"; then echo "backup: the dump holds a password hash" >&2; exit 1; fi
  fingerprint() {  # every table of public and loop: rows and an md5 of them; then the tables' privileges, triggers and roles
    psql -X -q -w -At -v ON_ERROR_STOP=1 -U postgres -d facts <<'EOF'
SELECT format('SELECT %L, count(*), md5(coalesce(string_agg(t::text, E''\n'' ORDER BY t::text), '''')) FROM %I.%I t',
              schemaname || '.' || tablename, schemaname, tablename)
  FROM pg_tables WHERE schemaname IN ('public', 'loop') ORDER BY schemaname, tablename \gexec
-- An owner-only grant and no grant mean the same; pg_dump writes neither, so both read as the owner's default.
SELECT c.oid::regclass, coalesce(c.relacl, acldefault(CASE c.relkind WHEN 'S' THEN 's' ELSE 'r' END::"char", c.relowner))
  FROM pg_class c WHERE c.relnamespace IN ('public'::regnamespace, 'loop'::regnamespace)
  ORDER BY c.oid::regclass::text;
SELECT tgrelid::regclass, tgname FROM pg_trigger WHERE NOT tgisinternal ORDER BY tgrelid::regclass::text, 2;
SELECT rolname, rolsuper, rolinherit, rolcanlogin FROM pg_roles WHERE rolname !~ '^pg_' ORDER BY 1;
SELECT nspname, nspacl FROM pg_namespace WHERE nspname IN ('public', 'loop') ORDER BY 1;
EOF
  }
  fingerprint > "$tmp/before.txt"
  pg_ctl -D "$pgdata" -m fast -w stop > /dev/null
  pgdata=$tmp/pg-restore
  initdb -D "$pgdata" -U postgres --auth=trust --locale=C --encoding=UTF8 > /dev/null
  LC_ALL=C pg_ctl -D "$pgdata" -l "$tmp/pg-restore.log" -w -o "-c listen_addresses='' -k $tmp" start > /dev/null
  psql -X -q -w -U postgres -d postgres -v ON_ERROR_STOP=0 -f "$tmp/dump.sql" > /dev/null 2> "$tmp/restore.err" || true
  # The one error the runbook expects: the owner's role is there already.
  if grep -v 'role "postgres" already exists' "$tmp/restore.err" | grep -q 'ERROR'; then
    echo "backup: the restore failed:" >&2; cat "$tmp/restore.err" >&2; exit 1
  fi
  fingerprint > "$tmp/after.txt"
  diff "$tmp/before.txt" "$tmp/after.txt" >&2 || { echo "backup: the restore is not the dump's database" >&2; exit 1; }
  if grep '^[a-z_]*\.[a-z_]*|0|' "$tmp/after.txt" >&2; then echo "backup: a table came back with no rows" >&2; exit 1; fi
  [[ $(grep -cE '^loop\.[a-z_]+\|[0-9]+\|[0-9a-f]{32}$' "$tmp/after.txt") == 70 ]] || { echo "backup: not every loop table came back" >&2; exit 1; }
  [[ $(grep -cE '^[a-z_]+\.[a-z_]+\|[0-9]+\|[0-9a-f]{32}$' "$tmp/after.txt") == 71 ]] || { echo "backup: not the seventy-one tables" >&2; exit 1; }
  echo "test_facts_db_charts: pg_dumpall -U postgres on the rendered pg_hba.conf, no password, $(wc -c < "$tmp/dump.sql" | tr -d ' ')" \
    "bytes; restored into a fresh PostgreSQL $(psql -X -w -At -U postgres -d facts -c 'SHOW server_version'):" \
    "$(grep -cE '^[a-z_]+\.[a-z_]+\|[0-9]+\|[0-9a-f]{32}$' "$tmp/after.txt") tables, $(awk -F'|' 'NF == 3 && $3 ~ /^[0-9a-f]{32}$/ {n += $2} END {print n}' "$tmp/after.txt") rows, their privileges and triggers the same"
fi
echo "test_facts_db_charts: ok"
