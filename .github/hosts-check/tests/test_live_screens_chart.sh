#!/usr/bin/env bash
# Render the root and both children with the same dev switch Argo receives.
set -euo pipefail
cd "$(dirname "$0")/../../.."
python3 -I - <<'PY'
import json
import re
import subprocess
from pathlib import Path

import yaml

base = Path("hosts/kubernetes/home/c1")
app = "central-hub-app"
component = {"app.kubernetes.io/component": "live-screen"}
ids = ["desktop", "browser", "term1", "term2"]
zone = "matrix.example.test"
flag = "HUB_LIVE_SCREENS_JSON"


def render(chart, **values):
    path = base / ("root" if chart == "root" else "apps/" + chart)
    cmd = ["helm", "template", chart, str(path), "--namespace", chart]
    for key, value in values.items():
        cmd.extend(["--set", f"{key}={value}"])
    docs = list(filter(None, yaml.safe_load_all(subprocess.check_output(cmd))))
    result = {(d["kind"], d["metadata"]["name"]): d for d in docs}
    assert len(result) == len(docs)
    return result


def web_env(resources):
    template = resources["Deployment", app]["spec"]["template"]
    assert template["metadata"]["labels"]["app.kubernetes.io/name"] == app
    pod = template["spec"]
    web, = [c for c in pod["containers"] if c["name"] == "app"]
    return {e["name"]: e["value"] for e in web["env"]}


def check_default_deny(resources):
    policy = resources["NetworkPolicy", app + "-default-deny"]
    assert policy["metadata"]["namespace"] == app
    assert policy["spec"] == {"podSelector": {}, "policyTypes": ["Ingress", "Egress"]}


live = render(app, zone=zone)
check_default_deny(live)
init = live["Deployment", app]["spec"]["template"]["spec"]["initContainers"]
build, = [c["resources"] for c in init if c["name"] == "build"]
assert build["requests"]["cpu"] == "100m" and "cpu" not in build["limits"]
fallback = render(app, zone=zone, **{"liveScreens.hostSuffix": ""})
short = {t["id"]: t for t in json.loads(web_env(fallback)[flag])}
assert live == render(app, zone=zone, **{"liveScreens.enabled": "true"})
assert flag not in web_env(render(app))
tiles = json.loads(web_env(live)[flag])
assert [t["id"] for t in tiles] == ids
gateway = render("gateway", zone=zone, address="192.0.2.10")
for kind in ("Deployment", "Service"):
    assert {n for k, n in live if k == kind} == {app, *(app + "-screen-" + i for i in ids)}
for tile in tiles:
    i = tile["id"]
    term = i.startswith("term")
    key = "screen-" + i
    name = app + "-" + key
    port = 7681 if term else 7900
    dep, svc = live["Deployment", name], live["Service", name]
    assert dep["metadata"]["namespace"] == svc["metadata"]["namespace"] == app
    template = dep["spec"]["template"]
    labels = template["metadata"]["labels"]
    assert component.items() <= labels.items()
    assert labels["screen-type"] == ("terminal" if term else "graphical")
    assert svc["spec"]["selector"] == dep["spec"]["selector"]["matchLabels"] == {"app.kubernetes.io/name": name}
    assert svc["spec"]["selector"].items() <= labels.items()
    assert svc["spec"]["type"] == "ClusterIP"
    pod = template["spec"]
    assert pod["automountServiceAccountToken"] is False
    sc = pod["securityContext"]
    assert sc["runAsNonRoot"] is True and sc["seccompProfile"]["type"] == "RuntimeDefault"
    assert sc["runAsUser"] == (1000 if term else 1200)
    c, = pod["containers"]
    assert c["resources"]["requests"]["cpu"] == ("5m" if term else "10m")
    volumes = {v["name"]: v["emptyDir"] for v in pod["volumes"]}
    mounts = {m["mountPath"]: volumes[m["name"]] for m in c["volumeMounts"]}
    assert mounts["/tmp"] == {"sizeLimit": "128Mi"}
    if not term:
        assert mounts["/var/log/supervisor"] == {"sizeLimit": "128Mi"}
        assert mounts["/dev/shm"] == {"medium": "Memory", "sizeLimit": "256Mi"}
    if term:
        assert "command" not in c
        assert c["args"] == ["ttyd", "-p", "7681", "-O", "-W", "/bin/sh"]
    else:
        assert c["resources"]["requests"]["memory"] == "128Mi"
        assert c["resources"]["limits"]["memory"] == "1024Mi"
    assert c["securityContext"]["allowPrivilegeEscalation"] is False
    assert c["securityContext"]["capabilities"]["drop"] == ["ALL"]
    image = "tsl0922/ttyd:1.7.8-alpine" if term else "selenium/standalone-chromium:156.0"
    assert re.fullmatch(re.escape("docker.io/" + image) + r"@sha256:[a-f0-9]{64}", c["image"])
    ports = {p["name"]: p["containerPort"] for p in c["ports"]}
    assert ports == ({"http": port} if term else {"http": port, "webdriver": 4444})
    assert {p["targetPort"]: p["port"] for p in svc["spec"]["ports"]} == ports
    path = "/" if term else "/vnc.html?autoconnect=true&resize=scale"
    host = f"{key}.apps.c1.prod.{zone}"
    assert tile["embedUrl"] == tile["url"] == f"https://{host}{path}"
    assert short[i]["embedUrl"] == short[i]["url"] == f"https://{key}.{zone}{path}"
    assert tile["probeUrl"] == f"http://{name}:{port}/"
    assert tile["mode"] == ("terminal" if term else i)
    assert tile["agentName"] and tile["provider"] and tile["laneLabel"]
    route = gateway["HTTPRoute", key]["spec"]
    assert host in route["hostnames"]
    assert key + "." + zone in route["hostnames"]
    assert route["rules"][0]["backendRefs"] == [{"name": name, "port": port}]

for kind, suffix, selector in (("NetworkPolicy", "-egress", "podSelector"),
                               ("CiliumNetworkPolicy", "-ingress", "endpointSelector")):
    assert live[kind, app + suffix]["spec"][selector]["matchLabels"] == {"app.kubernetes.io/name": app}
screens = live["NetworkPolicy", app + "-live-screens"]["spec"]
assert screens["podSelector"] == {"matchLabels": component}
dns, = screens["egress"]
assert {(p["protocol"], p["port"]) for p in dns["ports"]} == {("UDP", 53), ("TCP", 53)}
assert dns["to"] == [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "kube-system"}},
                      "podSelector": {"matchLabels": {"k8s-app": "kube-dns"}}}]
incoming, = screens["ingress"]
assert incoming["from"] == [{"podSelector": {"matchLabels": {"app.kubernetes.io/name": app}}}]
assert {p["port"] for p in incoming["ports"]} == {7900, 7681, 4444}
assert {"to": [{"podSelector": {"matchLabels": component}}], "ports": incoming["ports"]} in live[
    "NetworkPolicy", app + "-egress"]["spec"]["egress"]
web = live["NetworkPolicy", app + "-live-screens-web"]["spec"]
assert web["podSelector"]["matchLabels"] == {**component, "screen-type": "graphical"}
rule, = web["egress"]
assert {p["port"] for p in rule["ports"]} == {80, 443}
peer, = rule["to"]
assert {"10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "100.64.0.0/10"} <= set(peer["ipBlock"]["except"])
gw, = live["CiliumNetworkPolicy", app + "-live-screens-gateway"]["spec"]["ingress"]
assert gw["fromEntities"] == ["ingress"]
assert {p["port"] for p in gw["toPorts"][0]["ports"]} == {"7900", "7681"}

root = render("root", zone=zone, gatewayAddress="192.0.2.10", hubFeed="false")
for child in (app, "gateway"):
    params = root["Application", child]["spec"]["source"]["helm"]["parameters"]
    values = {p["name"]: p["value"] for p in params}
    if child == app:
        assert values["liveScreens.enabled"] == "false"
        off = render(app, zone=zone, **{"liveScreens.enabled": "false"})
        check_default_deny(off)
        assert flag not in web_env(off)
        assert "live-screen" not in str(off) and app + "-screen-" not in str(off)
        assert flag not in web_env(render(child, **values))
    else:
        assert all(values[f"routes.screen-{i}.enabled"] == "false" for i in ids)
        assert not any(n.startswith("screen-") for k, n in render(child, **values))
print("PASS four live screens, restricted pods, routes, isolation and dev opt-out")
PY
