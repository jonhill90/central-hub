---
id: STD-0007
title: Reverse proxy and private HTTPS
status: proposed
scope: every HTTP, HTTPS, and WebSocket service on every platform host (Kubernetes clusters, VPS hosts, inference hosts, and the agent box)
owner-system: 8 Platform
why: "D-0046 established tailnet-only Caddy HTTPS with Cloudflare DNS-01 wildcard TLS on the VPS apps host, and STD-0001 established private short aliases under `<zone>`; this standard generalizes that boundary to every platform host so no human or client connects over plaintext `http://<ip>:<port>`"
follows: ["RFC 9110 (HTTP Semantics)", "RFC 8555 (ACME DNS-01)", "RFC 6598 (Shared Address Space 100.64.0.0/10)", "RFC 9525 §6.3 (Wildcard Certificates)"]
check: "`.github/hosts-check/tests/test_vps_caddy.sh` and role argument-spec checks in `.github/hosts-check/run.sh`; broader repo-wide policy checks are tracked separately"
---

# STD-0007: Reverse proxy and private HTTPS

The key words "MUST", "MUST NOT", "SHOULD" and "MAY" in this document are to be interpreted as described in BCP 14 (RFC 2119, RFC 8174) when, and only when, they appear in all capitals.

## Rule

1. **No raw `http://<ip>:<port>` access.** Every HTTP, HTTPS, WebSocket, or HTTP API service reached by a human, desktop app, mobile app, or remote agent client MUST be fronted by an approved FOSS reverse proxy (STD-0006) terminating TLS on TCP port `443` under a private DNS name (STD-0001). Clients MUST NOT connect to raw IP-and-port HTTP URLs in normal operation.
2. **Approved reverse proxies.** Kubernetes clusters MUST terminate HTTPS at the cluster Gateway (Envoy Gateway). Single-host Linux VMs and VPS hosts MUST terminate HTTPS with Caddy (Apache-2.0, `docker.io/library/caddy`) built with `caddy-dns/cloudflare` (Apache-2.0) unless an existing host-specific role explicitly documents another STD-0006-passing proxy (such as Apache httpd on the hypervisor web UI).
3. **Loopback-only upstreams.** Services fronted by a host-level reverse proxy MUST bind exclusively to loopback (`127.0.0.1` or `::1`), an internal container network, or a local Unix domain socket. They MUST NOT listen on `0.0.0.0` or directly on a LAN or tailnet IP.
4. **Private wildcard TLS via ACME DNS-01.** Host-level reverse proxies MUST issue wildcard certificates (`*.<zone>`) via ACME DNS-01 so port `80` stays closed, zero public service A/AAAA/CNAME records exist (only transient `_acme-challenge` TXT records are created during certificate issuance and renewal), and individual service hostnames do not appear in public Certificate Transparency logs.
5. **Private Split DNS only.** Every service hostname (`<service>.<zone>`) MUST resolve exclusively through Tailscale Split DNS forwarding to OPNsense Unbound host overrides pointing at the host's private or tailnet IPv4 address. Public DNS MUST NOT hold A, AAAA, or CNAME records for private services (only transient ACME DNS-01 TXT challenge records are permitted).
6. **Tailnet-only bind, source filtering, and security headers.** Host-level Caddy configurations MUST:
   - disable the admin API (`admin off`) and HTTP redirects (`auto_https disable_redirects`);
   - bind `:443` strictly to the host's tailnet or private interface address;
   - place `@not_tailnet not remote_ip 100.64.0.0/10` as the first `handle` block (closing the connection with HTTP `403`), without trusting `X-Forwarded-For` or `trusted_proxies`;
   - repeat `remote_ip 100.64.0.0/10` on every route matcher and end with a fallback `handle { respond 404 }`;
   - emit standard security headers (`Strict-Transport-Security`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `X-Robots-Tag: none`) and strip `-Server`.
7. **Loopback isolation for anonymous upstreams.** If an upstream daemon cannot verify end-user identity on loopback (for example, a local listener that requires `--allow-anonymous` behind TLS termination), the host MUST enforce a fail-closed kernel-level `nftables` loopback output filter permitting only the reverse proxy's UID to connect to that TCP port (`oifname "lo" tcp dport <port> meta skuid != "<proxy_user>" reject with tcp reset`) BEFORE the anonymous listener is configured or started, and Tailscale ACL policy tests MUST assert that non-admin tags (`tag:agent`, `tag:vps`) are denied TCP `443` and raw control-plane ports on the host.
8. **ACME token hygiene.** Cloudflare DNS-01 API tokens MUST remain in root- or keys-owned `0600` files and be delivered to the proxy at runtime (for example via systemd `LoadCredential=` or a root-only environment file read as `{env.CF_DNS_API_TOKEN}`). Tokens MUST NOT be embedded in git, container image layers, loaded config snapshots, or unprivileged user home directories.
9. **Unix-socket and SSH-only daemons.** Daemons that expose only a local Unix domain socket and operate remotely over SSH (such as Herdr) MUST NOT be wrapped in synthetic HTTP proxies; they connect directly over Tailscale SSH.
10. **Non-HTTP TCP protocols.** Non-HTTP TCP services (for example, PostgreSQL on `:5432`, SSH on `:22`, and Valkey/Redis on `:6379`) MUST use a private DNS hostname (STD-0001) and their native protocol port over Tailscale and/or TLS. They MUST NOT be forced onto TCP port `443` or through an HTTP reverse proxy, and normal client configuration MUST use private DNS names rather than raw IP addresses.

## Example that passes

On an agent box whose tailnet address is `192.0.2.15` (RFC 5737 placeholder) and whose private zone is `example.com`:

- Tailscale Split DNS forwards `t3code.example.com`, `rex.example.com`, and `orca.example.com` to OPNsense Unbound, which answers `192.0.2.15`. Zero public service A/AAAA/CNAME records exist (only transient ACME DNS-01 `_acme-challenge` TXT records).
- Caddy (`caddy.service`, system user `caddy`) binds `192.0.2.15:443`, reads the Cloudflare DNS-01 token through systemd `LoadCredential=` as `{env.CF_DNS_API_TOKEN}`, holds a `*.example.com` certificate, drops non-`100.64.0.0/10` peers with `403`, and proxies:
  - `https://t3code.example.com` -> `127.0.0.1:3773`
  - `https://rex.example.com` -> `127.0.0.1:4773` (guarded on `lo` by `nftables` so only UID `caddy` can connect)
  - `https://orca.example.com` -> `127.0.0.1:6768`
- Herdr listens only on its local Unix socket and is reached over Tailscale SSH without an HTTP proxy.
- Non-HTTP TCP services use private DNS hostnames with their native ports over Tailscale/TLS (for example, `postgresql://db.example.com:5432/app` and `rediss://cache.example.com:6379/0`), without forcing them onto `:443`.

## Not covered here

- Real private hostnames, domains, and tailnet IP addresses; those stay in private inventory outside this public repository (D-0013).
- Application-level authentication and OIDC client wiring (covered by service-specific decisions and runbooks).
