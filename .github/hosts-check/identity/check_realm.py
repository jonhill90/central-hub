#!/usr/bin/env python3
"""Check a realm imported into the test Keycloak against the JSON it was imported from, through
Keycloak's own admin tool (kcadm.sh) in the container test_realm.sh started.

- users can't change their user name (Proxmox builds its user names from it, role proxmox_sso);
- every client is there, with its redirect URIs and its public or confidential type;
- every user signs in with the password from the import, through the token endpoint's password grant;
  a user with an OTP credential (an admin) is refused without a code and signs in with the TOTP code
  from the imported seed;
- for every user and every client, Keycloak's example ID token carries the realm's issuer, a
  `groups` claim with the user's groups and a `roles` claim with each group's realm role;
- a client with an audience mapper (hub-mcp) puts that audience in the example access token's `aud`, with the
  user's groups, for every user, as the resource server that checks it needs;
- a public client that allows loopback redirects (hub-mcp) takes a code-flow request with PKCE that names any
  port on 127.0.0.1, [::1] or localhost, or localhost with no port, and refuses one to another host, even one
  whose name starts with a loopback name;
- every group holds realm role offline_access, and hub-mcp has client scope offline_access;
- every user signs in to hub-mcp the way Claude Code does (the code flow in a browser with PKCE S256, scope
  `openid profile email offline_access`, prompt=consent, a resource, redirect http://localhost:52379/callback; an
  admin gives a TOTP code), gets a code on that redirect with no error, and trades it at the token endpoint for an
  access token with hub-mcp in `aud` and the user's groups, and an offline refresh token.

Usage: check_realm.py <lab.json>   (environment: name = the container's name)
"""
import base64
import hashlib
import hmac
import html
import json
import os
import re
import secrets
import struct
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

HOST = "https://sso.example.com"
# The redirect Claude Code sends: its own listener on a loopback port it picks.
CALLBACK = "http://localhost:52379/callback"
CONTAINER = os.environ["name"]
failures = []


def kcadm(*args, config="/tmp/kcadm.config"):
    out = subprocess.run(
        ["docker", "exec", CONTAINER, "/opt/keycloak/bin/kcadm.sh", *args, "--config", config],
        capture_output=True, text=True, check=False)
    return out.returncode, out.stdout, out.stderr


def get(path, *query):
    args = ["get", path, "-r", "lab"]
    for q in query:
        args += ["-q", q]
    rc, out, err = kcadm(*args)
    if rc != 0:
        raise SystemExit(f"kcadm get {path} failed: {err.strip()}")
    return json.loads(out)


def totp(seed, period=30, digits=6):
    """RFC 6238 with SHA-1, the realm's OTP policy."""
    key = base64.b32decode(seed + "=" * (-len(seed) % 8))
    mac = hmac.new(key, struct.pack(">Q", int(time.time()) // period), hashlib.sha1).digest()
    off = mac[-1] & 15
    return str((struct.unpack(">I", mac[off:off + 4])[0] & 0x7FFFFFFF) % 10 ** digits).zfill(digits)


def container_ip():
    return subprocess.run(["docker", "inspect", "-f", "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}",
                           CONTAINER], capture_output=True, text=True, check=True).stdout.strip()


def authorize_status(client_id, redirect_uri):
    """The HTTP status of realm lab's authorization endpoint for a code-flow request with PKCE S256: 200 (the
    sign-in page) when Keycloak takes the redirect, 400 when it refuses it."""
    query = urllib.parse.urlencode({
        "client_id": client_id, "redirect_uri": redirect_uri, "response_type": "code", "scope": "openid",
        "state": "check-realm", "code_challenge": "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
        "code_challenge_method": "S256"})
    try:
        with urllib.request.urlopen(f"http://{container_ip()}:8080/realms/lab/protocol/openid-connect/auth?{query}",
                                    timeout=10) as r:
            return r.status
    except urllib.error.HTTPError as e:
        return e.code


def device_auth_ok(client_id, with_pkce=True):
    """RFC 8628 device authorization request via realm lab's OIDC discovery device_authorization_endpoint.
    Returns (status_code, detail_dict_or_str)."""
    base = f"http://{container_ip()}:8080"
    try:
        with urllib.request.urlopen(f"{base}/realms/lab/.well-known/openid-configuration", timeout=10) as r:
            endpoint = json.load(r).get("device_authorization_endpoint", "")
        if not endpoint.startswith(HOST + "/"):
            return 0, f"unexpected device_authorization_endpoint={endpoint!r}"
        form = {"client_id": client_id, "scope": "openid"}
        if with_pkce:
            form["code_challenge"] = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
            form["code_challenge_method"] = "S256"
        req = urllib.request.Request(
            endpoint.replace(HOST, base, 1),
            data=urllib.parse.urlencode(form).encode())
        with urllib.request.urlopen(req, timeout=10) as r:
            body = json.load(r)
            return r.status, body
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")[:200]
    except urllib.error.URLError as e:
        return 0, str(e)


def sign_in(name, password, code=None):
    """The password grant on realm lab's token endpoint, as admin-cli; True when a token comes back."""
    ip = container_ip()
    form = {"grant_type": "password", "client_id": "admin-cli", "username": name, "password": password}
    if code:
        form["totp"] = code
    req = urllib.request.Request(f"http://{ip}:8080/realms/lab/protocol/openid-connect/token",
                                 data=urllib.parse.urlencode(form).encode())
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return "access_token" in json.load(r)
    except urllib.error.HTTPError:
        return False


def user_id(name):
    found = get("users", f"username={name}", "exact=true")
    return found[0]["id"] if found else None


def clear_lockout(uid):
    """Forget the user's failed sign-ins. The realm has brute-force protection on, with Keycloak's defaults: two
    failures within a second lock the user out for a minute. The check's own refusal (the password alone) and a
    refused code are such failures, and the lock then refused the retry too (identity job, 2026-11-18 14:01 UTC)."""
    rc, _, err = kcadm("delete", f"attack-detection/brute-force/users/{uid}", "-r", "lab")
    if rc != 0:
        raise SystemExit(f"kcadm delete the failed sign-ins of {uid} failed: {err.strip()}")


def last_step():
    try:
        with open(os.environ["OTP_STEP_FILE"], encoding="utf-8") as f:
            return int(f.read().strip())
    except (KeyError, OSError, ValueError):
        return -1


def remember_step(step):
    if os.environ.get("OTP_STEP_FILE"):
        with open(os.environ["OTP_STEP_FILE"], "w", encoding="utf-8") as f:
            f.write(str(step))


def fresh_step(period):
    """Wait for a TOTP time step after the last one used, and not in its last two seconds; return it."""
    now = time.time()
    if int(now) // period <= last_step() or now % period > period - 2:
        time.sleep(period - now % period + 1)
    return int(time.time()) // period


def sign_in_with_code(name, password, seed, period=30, attempts=3):
    """Sign in with a TOTP code that Keycloak has not seen. Keycloak refuses a code it already accepted, and
    test_realm.sh runs this file several times, so a code is sent only in a time step after the last one a run used
    (the step is kept in the file OTP_STEP_FILE, which test_realm.sh sets), and never in the last two seconds of a
    step, when the code can turn over before Keycloak reads it. Failed sign-ins are cleared before each try."""
    uid = user_id(name)
    for _ in range(attempts):
        step = fresh_step(period)
        if uid:
            clear_lockout(uid)
        ok = sign_in(name, password, totp(seed, period))
        remember_step(step)
        if ok:
            return True
    return False


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None


def jwt_payload(token):
    part = token.split(".")[1]
    return json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))


def claude_code_sign_in(client_id, name, password, seed=None, period=30):
    """Claude Code's MCP sign-in, end to end, against the container: the authorization request it sends, the sign-in
    form (and the TOTP form for a user with a seed, and the consent form if Keycloak shows one), the redirect to its
    loopback listener, then the code traded at the token endpoint with the PKCE verifier. Returns (None, the token
    endpoint's JSON) or (why it failed, None). Pages name https://sso.example.com (the realm's hostname); each is
    asked of the container itself, and its cookies are sent back by hand, as the cookie jar keeps Secure ones off http."""
    base = f"http://{container_ip()}:8080"
    opener = urllib.request.build_opener(NoRedirect)
    cookies = {}

    def call(url, data=None):
        req = urllib.request.Request(url.replace(HOST, base, 1),
                                     data=urllib.parse.urlencode(data).encode() if data is not None else None)
        if cookies:
            req.add_header("Cookie", "; ".join(f"{k}={v}" for k, v in cookies.items()))
        try:
            r = opener.open(req, timeout=10)
        except urllib.error.HTTPError as e:
            r = e
        for c in r.headers.get_all("Set-Cookie") or []:
            k, _, rest = c.partition("=")
            v = rest.split(";", 1)[0]
            if v:
                cookies[k.strip()] = v
            else:
                cookies.pop(k.strip(), None)
        return r.getcode(), r.headers.get("Location", ""), r.read().decode("utf-8", "replace")

    def action(body):
        m = re.search(r'<form[^>]*\baction="([^"]+)"', body)
        return html.unescape(m.group(1)) if m else None

    verifier = secrets.token_urlsafe(48)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    uid = user_id(name)
    if uid:
        clear_lockout(uid)
    status, loc, body = call(f"{base}/realms/lab/protocol/openid-connect/auth?" + urllib.parse.urlencode({
        "client_id": client_id, "response_type": "code", "redirect_uri": CALLBACK,
        "scope": "openid profile email offline_access", "prompt": "consent",
        "resource": "https://mcp.example.com/mcp", "state": secrets.token_hex(8),
        "code_challenge": challenge, "code_challenge_method": "S256"}))
    if status != 200 or 'name="password"' not in body or not action(body):
        return f"no sign-in page (HTTP {status})", None
    status, loc, body = call(action(body), {"username": name, "password": password, "credentialId": ""})
    for _ in range(3 if seed else 0):
        if status != 200 or 'name="otp"' not in body:
            break
        form = action(body)
        step = fresh_step(period)
        if uid:
            clear_lockout(uid)
        status, loc, body = call(form, {"otp": totp(seed, period), "credentialId": ""})
        remember_step(step)
    if status == 200 and 'name="accept"' in body:
        hidden = dict(re.findall(r'<input[^>]*type="hidden"[^>]*name="([^"]+)"[^>]*value="([^"]*)"', body))
        status, loc, body = call(action(body), {**hidden, "accept": "Yes"})
    if status != 302 or not loc.startswith(CALLBACK + "?"):
        return f"no redirect to {CALLBACK} (HTTP {status})", None
    query = urllib.parse.parse_qs(urllib.parse.urlsplit(loc).query)
    if "error" in query or "code" not in query:
        return f"the redirect has error {query.get('error')}: {query.get('error_description')}", None
    req = urllib.request.Request(f"{base}/realms/lab/protocol/openid-connect/token", data=urllib.parse.urlencode({
        "grant_type": "authorization_code", "client_id": client_id, "code": query["code"][0],
        "redirect_uri": CALLBACK, "code_verifier": verifier}).encode())
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return None, json.load(r)
    except urllib.error.HTTPError as e:
        answer = json.loads(e.read() or b"{}")
        return f"token endpoint HTTP {e.code}: {answer.get('error')}: {answer.get('error_description')}", None


def check(ok, message):
    print(("ok   " if ok else "FAIL ") + message)
    if not ok:
        failures.append(message)


def main(src):
    with open(src, encoding="utf-8") as f:
        realm = json.load(f)
    role_of = {g["name"]: g["realmRoles"] for g in realm["groups"]}

    rc, out, err = kcadm("get", "realms/lab")
    if rc != 0:
        raise SystemExit(f"kcadm get realms/lab failed: {err.strip()}")
    check(json.loads(out).get("editUsernameAllowed") is False, "users can't change their user name")

    clients = {}
    for want in realm["clients"]:
        found = get("clients", f"clientId={want['clientId']}")
        check(len(found) == 1, f"client {want['clientId']} exists")
        if not found:
            continue
        have = found[0]
        clients[want["clientId"]] = have["id"]
        check(sorted(have.get("redirectUris", [])) == sorted(want["redirectUris"]),
              f"client {want['clientId']} redirects only to {want['redirectUris']}")
        check(have.get("publicClient") == want["publicClient"],
              f"client {want['clientId']} publicClient={want['publicClient']}")
        if want["publicClient"] and "http://127.0.0.1/*" in want["redirectUris"]:
            loopback = ["http://127.0.0.1:54321/callback", "http://[::1]:54321/callback"]
            if "http://localhost/*" in want["redirectUris"]:
                loopback += ["http://localhost:54321/callback", "http://localhost/callback"]
            for uri in loopback:
                check(authorize_status(want["clientId"], uri) == 200,
                      f"client {want['clientId']} takes loopback redirect {uri}")
            for other in ("http://127.0.0.1.example.com/callback", "http://localhost.evil.example.com/callback",
                          "https://localhost:54321/callback", "https://evil.example.com/callback", "https://example.com/"):
                check(authorize_status(want["clientId"], other) == 400, f"client {want['clientId']} refuses redirect {other}")
        if want["clientId"] == "hub-mcp":
            check("http://localhost/*" in want["redirectUris"],
                  "client hub-mcp allows localhost, where Claude Code and the MCP SDK take the redirect")
            check("https://antigravity.google/oauth-callback" in want["redirectUris"],
                  "client hub-mcp allows Antigravity's exact HTTPS callback")
            check(authorize_status("hub-mcp", "https://antigravity.google/oauth-callback") == 200,
                  "client hub-mcp takes Antigravity redirect https://antigravity.google/oauth-callback")
            for bad_ag in ("https://antigravity.google/other", "https://antigravity.google/oauth-callback/",
                           "http://antigravity.google/oauth-callback",
                           "https://antigravity.google.evil.example.com/oauth-callback"):
                check(authorize_status("hub-mcp", bad_ag) == 400,
                      f"client hub-mcp refuses redirect {bad_ag}")
            if want.get("attributes", {}).get("oauth2.device.authorization.grant.enabled") == "true":
                check(have.get("attributes", {}).get("oauth2.device.authorization.grant.enabled") == "true",
                      "client hub-mcp has RFC 8628 device authorization grant enabled")
                st_no_pkce, detail_no_pkce = device_auth_ok("hub-mcp", with_pkce=False)
                check(st_no_pkce == 400,
                      f"client hub-mcp refuses RFC 8628 device request without PKCE (HTTP {st_no_pkce}: {detail_no_pkce})")
                st_pkce, body_pkce = device_auth_ok("hub-mcp", with_pkce=True)
                ok_pkce = st_pkce == 200 and isinstance(body_pkce, dict) and bool(body_pkce.get("device_code")) and bool(body_pkce.get("user_code"))
                check(ok_pkce,
                      f"client hub-mcp answers RFC 8628 device authorization requests with PKCE S256 (HTTP {st_pkce})")
            scopes = [s["name"] for kind in ("default", "optional") for s in get(f"clients/{have['id']}/{kind}-client-scopes")]
            check("offline_access" in scopes, "client hub-mcp has client scope offline_access (Claude Code asks for it)")
        if "pkce.code.challenge.method" in want.get("attributes", {}):
            check(have.get("attributes", {}).get("pkce.code.challenge.method") == want["attributes"]["pkce.code.challenge.method"],
                  f"client {want['clientId']} requires PKCE {want['attributes']['pkce.code.challenge.method']}")

    # Clients whose access tokens must carry an audience (an oidc-audience-mapper): client id -> audience.
    audiences = {c["clientId"]: m["config"]["included.client.audience"] for c in realm["clients"]
                 for m in c.get("protocolMappers", []) if m.get("protocolMapper") == "oidc-audience-mapper"
                 and c["clientId"] in clients}
    check("hub-mcp" in audiences, "client hub-mcp has an audience mapper")

    group_ids = {g["name"]: g["id"] for g in get("groups")}
    for group in realm["groups"]:
        check("offline_access" in group["realmRoles"], f"group {group['name']} gets realm role offline_access in the import")
        held = [r["name"] for r in get(f"groups/{group_ids.get(group['name'])}/role-mappings/realm")] \
            if group["name"] in group_ids else []
        check("offline_access" in held, f"group {group['name']} holds realm role offline_access")

    for user in realm["users"]:
        name = user["username"]
        password = next(c["value"] for c in user["credentials"] if c["type"] == "password")
        otp = [c for c in user["credentials"] if c["type"] == "otp"]
        if otp:
            seed = json.loads(otp[0]["secretData"])["value"]
            check(not sign_in(name, password), f"user {name} is refused with the password alone")
            check(sign_in_with_code(name, password, seed), f"user {name} signs in with the imported password and a TOTP code")
        else:
            check(sign_in(name, password), f"user {name} signs in with the imported password")
        found = get("users", f"username={name}", "exact=true")
        if not found:
            check(False, f"user {name} exists")
            continue
        groups = sorted(g.lstrip("/") for g in user["groups"])
        roles = sorted(r for g in groups for r in role_of[g] if r in ("admin", "viewer"))
        for client_id, cid in clients.items():
            token = get(f"clients/{cid}/evaluate-scopes/generate-example-id-token",
                        f"userId={found[0]['id']}", "scope=openid")
            check(token.get("iss") == f"{HOST}/realms/lab", f"{client_id} token for {name}: issuer {token.get('iss')}")
            check(sorted(token.get("groups", [])) == groups, f"{client_id} token for {name}: groups {token.get('groups')}")
            check(sorted(r for r in token.get("roles", []) if r in ("admin", "viewer")) == roles,
                  f"{client_id} token for {name}: roles {token.get('roles')}")
        for client_id, audience in audiences.items():
            token = get(f"clients/{clients[client_id]}/evaluate-scopes/generate-example-access-token",
                        f"userId={found[0]['id']}", "scope=openid")
            aud = token.get("aud")
            aud = [aud] if isinstance(aud, str) else list(aud or [])
            check(audience in aud, f"{client_id} access token for {name}: aud {aud} holds {audience}")
            check(sorted(token.get("groups", [])) == groups, f"{client_id} access token for {name}: groups {token.get('groups')}")
        if "hub-mcp" in clients:
            error, tokens = claude_code_sign_in("hub-mcp", name, password, seed if otp else None)
            check(error is None, f"hub-mcp: {name} signs in as Claude Code does (PKCE S256, scope offline_access, prompt=consent)"
                  f" and trades the code at the token endpoint{': ' + error if error else ''}")
            if tokens:
                access = jwt_payload(tokens.get("access_token", "x.e30."))
                aud = access.get("aud")
                aud = [aud] if isinstance(aud, str) else list(aud or [])
                check("hub-mcp" in aud, f"hub-mcp: {name}'s access token from the code has aud {aud}")
                check(sorted(access.get("groups", [])) == groups,
                      f"hub-mcp: {name}'s access token from the code has groups {access.get('groups')}")
                refresh = jwt_payload(tokens["refresh_token"]).get("typ") if tokens.get("refresh_token") else None
                check(refresh == "Offline", f"hub-mcp: {name} gets an offline refresh token (typ {refresh})")
                check("offline_access" in tokens.get("scope", "").split(),
                      f"hub-mcp: {name}'s granted scope holds offline_access ({tokens.get('scope')})")

    if failures:
        print(f"{len(failures)} check(s) failed", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
