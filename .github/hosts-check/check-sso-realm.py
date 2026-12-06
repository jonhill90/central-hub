#!/usr/bin/env python3
"""Fail on a Keycloak realm path written out with the name lab anywhere under hosts/.

Usage: check-sso-realm.py [<repo root>]. Every issuer, auth, token, userinfo and JWKS URL under hosts/ is built from
one realm name: the root chart's ssoRealm (which zoneParameters and realmParameters pass on), each chart's own
`realm` value, or Ansible's k8s_identity_realm. A literal "realms/lab" in a template, a values file, a role or a
script would stay lab when that name changes, so it is refused unless ALLOWED below names that exact line of that
file, with the reason. An ALLOWED line that is no longer there fails too, so the list never outlives its lines.
Reads every file git tracks under hosts/ (every file there when the root is not a git checkout).
"""
import pathlib
import re
import subprocess
import sys

LITERAL = re.compile(r"realms/lab(?![A-Za-z0-9_-])")

# (path, the line without its indent) -> why it may stay.
ALLOWED = {
    ("hosts/kubernetes/home/c1/apps/kube-prometheus-stack/values-sso.yaml",
     "token_url: http://sso-service.identity.svc:8080/realms/lab/protocol/openid-connect/token"):
        "an upstream chart's values file can't template; the root's realmParameters replace it for any other realm",
    ("hosts/kubernetes/home/c1/apps/kube-prometheus-stack/values-sso.yaml",
     "api_url: http://sso-service.identity.svc:8080/realms/lab/protocol/openid-connect/userinfo"):
        "an upstream chart's values file can't template; the root's realmParameters replace it for any other realm",
}


def files(root):
    try:
        out = subprocess.run(["git", "-C", str(root), "ls-files", "-z", "hosts"], check=True,
                             capture_output=True).stdout.decode()
        names = [n for n in out.split("\0") if n]
    except (subprocess.CalledProcessError, FileNotFoundError):
        names = []
    if not names:
        names = [str(p.relative_to(root)) for p in (root / "hosts").rglob("*") if p.is_file()]
    return sorted(names)


def main():
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    bad, seen = [], set()
    for name in files(root):
        path = root / name
        try:
            text = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for number, line in enumerate(text.splitlines(), 1):
            if not LITERAL.search(line):
                continue
            key = (name, line.strip())
            if key in ALLOWED:
                seen.add(key)
            else:
                bad.append(f"{name}:{number}: {line.strip()}")
    for line in bad:
        print(f"check-sso-realm: realm lab written out; build it from ssoRealm, the chart's realm value or "
              f"k8s_identity_realm: {line}", file=sys.stderr)
    for name, line in sorted(set(ALLOWED) - seen):
        print(f"check-sso-realm: allowed line no longer in {name}, drop it from ALLOWED: {line}", file=sys.stderr)
    if bad or set(ALLOWED) - seen:
        return 1
    print(f"check-sso-realm: no realm lab written out under hosts/ beyond {len(ALLOWED)} allowed lines")
    return 0


if __name__ == "__main__":
    sys.exit(main())
