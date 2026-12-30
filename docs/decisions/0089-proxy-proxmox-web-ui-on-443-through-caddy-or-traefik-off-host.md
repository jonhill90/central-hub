---
id: D-0089
title: Proxy the Proxmox web UI on 443 through Caddy or Traefik in an isolated LXC/VM or Gateway, keeping port 8006 as the fallback
status: proposed
date: 2026-12-29
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: []
supersedes: [D-0055]
superseded-by:
revisit-when: Proxmox serves its own web UI on 443 natively; or the lab moves to another hypervisor (D-0047)
---

# Proxy the Proxmox web UI on 443 through Caddy or Traefik in an isolated LXC/VM or Gateway, keeping port 8006 as the fallback

## Context and Problem Statement

[D-0055](0055-serve-the-proxmox-web-ui-on-443-through-apache-httpd.md) proposed installing Debian's Apache `httpd` directly on the Proxmox host OS to replace nginx and proxy `127.0.0.1:8006` on port 443. On 2026-12-29, the owner approved superseding D-0055 to avoid running an extra web server package directly on the hypervisor host OS.

Instead, terminating TLS on port 443 with **Caddy** (Apache-2.0) or **Traefik** (MIT) inside an isolated LXC/VM or the existing shared Gateway keeps the hypervisor minimal, provides automatic HTTPS certificate management, and handles Proxmox NoVNC/SPICE WebSockets cleanly.

## Decision Drivers

- **Keep the hypervisor minimal:** no additional web server installed directly on the Proxmox host OS.
- **Web pages by name on 443** with automatic HTTPS and certificate rotation (no stale certificate bug on reload).
- **Clean NoVNC WebSocket proxying:** long-lived console WebSockets must remain stable and survive configuration/certificate reloads.
- **FOSS licensing:** Caddy (Apache-2.0) and Traefik (MIT) are permissive open source with no paywalled core proxy features.
- **Fallback preserved:** port 8006 stays open to the management set for break-glass and direct access.

## Considered Options

1. **Caddy or Traefik in an isolated LXC/VM or shared Gateway (chosen).**
2. **Apache `httpd` directly on the Proxmox host OS (D-0055, superseded).**
3. **Keep Debian's nginx on the Proxmox host OS.**
4. **`pveproxy` directly on 443.**

## Decision Outcome

Proposed: **option 1**, superseding [D-0055](0055-serve-the-proxmox-web-ui-on-443-through-apache-httpd.md).

- Run **Caddy** (with `stream_close_delay` configured so reloads do not sever open NoVNC WebSockets) or **Traefik** in an isolated LXC/VM or behind the shared Gateway.
- Terminate TLS on port 443 and reverse-proxy HTTPS and WebSocket upgrades to Proxmox `:8006`.
- Keep `:8006` reachable from the management set as the break-glass fallback.
- Sign-in to Proxmox remains Proxmox's own OpenID Connect realm ([D-0037](0037-sign-in-to-proxmox-and-opnsense-through-keycloak.md)), not the proxy's responsibility.
- Do not install Apache `httpd` or nginx on the Proxmox host OS solely to serve port 443.

Diagram: not applicable. One off-host reverse proxy in front of `pveproxy:8006`.

### Consequences

- Good: fewer packages and zero extra TLS proxy services on the Proxmox hypervisor OS.
- Good: automatic HTTPS and clean reload semantics without Apache `httpd` virtual host boilerplate.
- Good: NoVNC WebSocket connections work cleanly and survive certificate renewal when `stream_close_delay` is set (Caddy) or via Traefik's graceful drain.
- Bad: adds an LXC/VM or Gateway dependency to reach Proxmox over 443 (mitigated by keeping `:8006` open to the management set).

### Confirmation

- The Proxmox web UI and NoVNC console load cleanly over HTTPS on port 443 through Caddy or Traefik.
- Direct `:8006` access remains reachable from the management set.
- No Apache `httpd` package is required on the Proxmox host OS.

### Exit path

Disable the proxy route and connect directly to Proxmox on port 8006 from the management set, or swap Caddy and Traefik inside the isolated proxy LXC/VM without touching the hypervisor.

## Pros and Cons of the Options

### Option 1: Caddy or Traefik off-host

- Good: minimal hypervisor OS; automatic HTTPS; permissive FOSS (Apache-2.0 / MIT); clean NoVNC WebSockets; easily replaceable.
- Bad: one hop off the hypervisor (covered by `:8006` fallback).

### Option 2: Apache `httpd` on the Proxmox host OS (D-0055)

- Good: Debian package on the host.
- Bad: adds an extra service directly on the hypervisor OS and manual certificate-reload wiring.

### Option 3: Keep nginx on the Proxmox host OS

- Good: already present where previously deployed.
- Bad: keeps an extra service on the hypervisor OS and carries prior D-0055 objections.

### Option 4: `pveproxy` on 443

- Good: no proxy hop.
- Bad: `pveproxy` hard-codes port 8006.

## More Information

- Supersedes: [D-0055](0055-serve-the-proxmox-web-ui-on-443-through-apache-httpd.md).
- Related: [D-0037](0037-sign-in-to-proxmox-and-opnsense-through-keycloak.md) (Proxmox sign-in), [D-0047](0047-keep-proxmox-ve-as-the-lab-hypervisor-on-its-free-repositories.md) (Proxmox VE hypervisor), [serve-proxmox-on-443.md](../runbooks/serve-proxmox-on-443.md).
