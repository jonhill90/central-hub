#!/usr/bin/env python3
"""Render c1 with one Keycloak realm name and check every sign-in URL names it (test_sso_realm.sh runs it).

Usage: sso_realm_render.py <repo root> <realm> <out dir>. Renders the root chart with ssoRealm <realm> (no ssoRealm at all
for lab, the default), then each local child chart the way Argo CD does, with the Helm parameters its Application
carries, and kube-prometheus-stack's Grafana sign-in as its values-sso.yaml with those parameters on top (an upstream chart,
so its values are checked, not a render). Fails when:
- a rendered sign-in URL (issuer, auth, token, userinfo, JWKS or discovery) or a Keycloak metrics label (realm="...")
  names a realm other than <realm>;
- any "realms/lab" is left in a render for a realm that is not lab;
- one of the apps that sign in through Keycloak shows no realm at all (each must name <realm> somewhere);
- for lab, a child gets a realm parameter (lab is every chart's own default, so c1 renders exactly as before).
Writes each render to <out dir>/<realm>-<app>.yaml.
"""
import pathlib
import re
import subprocess
import sys

import yaml

ZONE = "example.com"
GATEWAY = "192.0.2.10"
# Each app that signs in through Keycloak, and the text that shows its realm in its render.
EVIDENCE = {
    "central-hub-app": r"HUB_OIDC_INTERNAL_URL, value: \"http://sso-service\.identity\.svc:8080/realms/{realm}\"",
    "hub-mcp": r"HUB_MCP_OIDC_JWKS_URL, value: \"http://sso-service\.identity\.svc:8080/realms/{realm}/protocol/openid-connect/certs\"",
    "hill90-app": r"KC_REALM, value: \"{realm}\"",
    "jellyfin": r"/realms/{realm}\"",
    "mealie": r"/realms/{realm}/\.well-known/openid-configuration",
    "headlamp": r"--oidc-issuer-url=https://[^ ]+/realms/{realm}$",
    "home-assistant": r"/realms/{realm}/\.well-known/openid-configuration",
    "login-probe": r"name: REALM, value: \"{realm}\"",
    "monitoring-extras": r'realm=\\"{realm}\\"',
    "vaultwarden": r"SSO_AUTHORITY, value: \"https://[^\"]+/realms/{realm}\"",
}
# Apps whose sign-in is behind a switch that is off by default: rendered with it on, on top of their Application's
# parameters, so the realm their sign-in would use is checked before the switch is flipped.
SWITCHED_ON = {"vaultwarden": ["--set", "sso.enabled=true"]}
REALM_URL = re.compile(r"/realms/([A-Za-z0-9_-]+)")
# A Prometheus label on Keycloak's metrics, in a rule or in a dashboard's JSON (realm="x" or realm=\"x\").
REALM_LABEL = re.compile(r'realm=\\?"([A-Za-z0-9_-]+)')
REALM_PARAMS = {"sso.realm", "auth.realm", "realm", "keycloak.realm"}


def helm(*args):
    run = subprocess.run(["helm", "template", *args], capture_output=True, text=True)
    if run.returncode != 0:
        sys.exit(f"sso-realm: helm template {' '.join(args[:2])} failed: {run.stderr.strip()}")
    return run.stdout


def main():
    root, realm, out = pathlib.Path(sys.argv[1]), sys.argv[2], pathlib.Path(sys.argv[3])
    out.mkdir(parents=True, exist_ok=True)
    c1 = root / "hosts/kubernetes/home/c1"
    base = ["--set", f"zone={ZONE}", "--set", f"gatewayAddress={GATEWAY}"]
    rootargs = base if realm == "lab" else base + ["--set", f"ssoRealm={realm}"]
    rendered = helm("root", str(c1 / "root"), *rootargs)
    (out / f"{realm}-root.yaml").write_text(rendered)
    problems = []
    apps = {d["metadata"]["name"]: d for d in yaml.safe_load_all(rendered) if d and d.get("kind") == "Application"}
    seen = set()
    for name, app in sorted(apps.items()):
        spec = app["spec"]
        if "source" in spec:
            source = spec["source"]
            params = source.get("helm", {}).get("parameters") or []
        else:
            source = next(s for s in spec["sources"] if "chart" in s or s.get("path") == ".")
            params = source.get("helm", {}).get("parameters") or []
        names = {p["name"] for p in params}
        if realm == "lab" and names & REALM_PARAMS:
            problems.append(f"{name}: realm lab passes a realm parameter ({sorted(names & REALM_PARAMS)}); c1 must render as before")
        if realm == "lab":
            for p in params:
                if REALM_URL.search(p["value"]) and f"/realms/{realm}" not in p["value"]:
                    problems.append(f"{name}: parameter {p['name']} names another realm: {p['value']}")
        if name == "kube-prometheus-stack":
            sso = yaml.safe_load((c1 / "apps/kube-prometheus-stack/values-sso.yaml").read_text())
            raw_cfg = sso["grafana"]["grafana.ini"]["auth.generic_oauth"]
            url_keys = ("auth_url", "token_url", "api_url")
            endpoints = {k: str(raw_cfg.get(k, "")) for k in url_keys}
            for p in params:
                prefix = "grafana.grafana\\.ini.auth\\.generic_oauth."
                if p["name"].startswith(prefix):
                    field = p["name"][len(prefix):]
                    if field in endpoints:
                        endpoints[field] = str(p["value"])
            text = "\n".join(f"{k}: {endpoints[k]}" for k in url_keys)
            (out / f"{realm}-{name}.yaml").write_text(text + "\n")
            for key in url_keys:
                if f"/realms/{realm}/protocol/openid-connect/" not in endpoints[key]:
                    problems.append(f"kube-prometheus-stack: grafana {key} is not realm {realm}'s")
            seen.add(name)
            text_for_lab = text
        elif "source" in spec and source.get("path"):
            sets = []
            for p in params:
                sets += ["--set", f"{p['name']}={p['value']}"]
            sets += SWITCHED_ON.get(name, [])
            release = source.get("helm", {}).get("releaseName", name)
            text = helm(release, str(root / source["path"]), "--namespace", spec["destination"]["namespace"], *sets)
            (out / f"{realm}-{name}.yaml").write_text(text)
            text_for_lab = text
        else:
            continue
        for found in REALM_URL.findall(text_for_lab) + REALM_LABEL.findall(text_for_lab):
            if found != realm:
                problems.append(f"{name}: a sign-in URL names realm {found}, not {realm}")
        if realm != "lab" and "realms/lab" in text_for_lab:
            problems.append(f"{name}: realms/lab is left in the render for realm {realm}")
        if name in EVIDENCE:
            pattern = re.compile(EVIDENCE[name].format(realm=re.escape(realm)), re.M)
            if not pattern.search(text_for_lab):
                problems.append(f"{name}: no {pattern.pattern} in its render")
            seen.add(name)
    missing = (set(EVIDENCE) | {"kube-prometheus-stack"}) - seen
    if missing:
        problems.append(f"no Application rendered for {sorted(missing)}")
    for line in problems:
        print(f"sso-realm ({realm}): {line}", file=sys.stderr)
    if problems:
        return 1
    print(f"sso-realm: realm {realm}: {len(seen)} sign-in apps name only /realms/{realm}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
