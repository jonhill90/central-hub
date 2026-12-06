# VPS proxy: Caddy and Traefik, a draft

> **Draft, awaiting the owner's decision.** This page changes nothing. The VPS runs neither proxy today: its apps run under rootless Podman, and the Docker Compose project with Caddy is code waiting for the owner's go ([spec 0011](../specs/0011-vps-docker-compose-caddy.md)). [D-0032](../decisions/0032-move-the-vps-to-docker-compose-behind-a-tailnet-only-proxy-and-serve-paperclip-on-the-tailnet.md) rule 4 keeps Caddy unless the owner picks Traefik. This page sets out that choice ([spec 0016](../specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md), part 7).

Two layouts are compared. Both put the VPS apps behind one HTTPS proxy that only the tailnet may use, with a wildcard certificate from Cloudflare's DNS-01 challenge:

- **This repository's Caddy layout**: `hosts/vps-apps/compose.yaml` and `hosts/vps-apps/caddy/`, checked in CI by `test_vps_caddy.sh`, `test_vps_caddy_validate.sh` and the network smoke test.
- **The Traefik pattern of the owner's other VPS stack**, which D-0032 describes. It runs Docker CE and Compose on AlmaLinux 10, with Traefik v2.11 and an allow list of `100.64.0.0/10`. What is said here about it comes from that stack's own Compose files and notes, read on 2026-12-06.

## Side by side

| | Caddy, this repository | Traefik, the other stack |
|---|---|---|
| Version and pin | Caddy 2.11.9 with `caddy-dns/cloudflare` v0.2.4, both build stages pinned by digest | `traefik:v2.11`, a tag, not a digest |
| Cloudflare DNS-01 | A module outside the stock image, so the role builds the image on the VPS with `xcaddy` | Built in (lego's Cloudflare provider), stock image |
| Where it listens | The tailnet address's 443 only (`${TAILNET_IPV4}:443`); nothing on the public address | 80 and 443 on every address; the allow list and the host firewall keep outsiders out |
| Tailnet check | A `handle` block that answers 403 and closes the connection is the site's first route; each app route repeats the range. CI checks both in Caddy's own adapted JSON | Middleware `tailscale-only` (`ipWhiteList`, `100.64.0.0/10`), named on each router, and placed first in each chain |
| Routes come from | One file (`apps.caddy`); no Docker socket in any container | Docker labels, read through the Docker socket mounted read-only, plus a file of middlewares |
| Admin interface | Off (`admin off`) | The dashboard, behind the allow list and basic auth |
| Capabilities | None: listens on 8443 inside, published as 443 | The image's defaults |
| Licence | Apache-2.0 | MIT |

## STD-0006: the licence and paid-edition check

[STD-0006](../standards/0006-free-and-open-source-components.md) rule 2 fails a component whose maker holds features back in a paid edition.

- **Caddy passes.** Its register row cites the sponsor page: sponsorships buy support and services, not features.
- **Traefik fails, as last checked.** Spec 0011 checked Traefik Labs' feature comparison on 2026-12-01 (<https://doc.traefik.io/traefik/features/>). It lists JWT, OpenID Connect and LDAP sign-in, distributed Let's Encrypt and a web application firewall in Traefik Hub only, the paid edition. That is a paid edition holding features back, so Traefik has no register row and no exception. This draft did not open the page again.

Choosing Traefik therefore needs one of two things first:

- an entry in [`foss-exceptions.yaml`](../standards/foss-exceptions.yaml), which only the owner's go adds (STD-0006 rule 5);
- a new check that finds the paid edition no longer holds features back.

The `foss` workflow would fail a pull request that adds a Traefik image without one of these.

## Operational differences

- **Exposure.** Caddy binds the tailnet address only. A public scan of the VPS finds no 443, and the DOCKER-USER guard drops public traffic to any published port anyway. The other stack's Traefik listens on every address, so the allow list is the only thing between the internet and its routes. That stack's own notes record two times this was thin:
  - Tailnet traffic once reached Traefik as the Docker bridge's gateway address, until a Tailscale SNAT setting was changed.
  - An IPv6 connection to `[::]:443` was re-originated from the bridge gateway, and matched the allow list until the gateway's address was removed from it.
- **Silent failure on upgrade.** In Traefik v3 the middleware is `ipAllowList`; `ipWhiteList` is the v2 name. The other stack's notes say a v3 image does not recognise the old key, so its routers keep serving with no allow list and log no error. That stack added a CI check for it. Caddy's check is part of its site, and `caddy validate` fails on an unknown directive.
- **The Docker socket.** Traefik's Docker provider reads labels through `/var/run/docker.sock`, and access to that socket is root on the host. Spec 0011 forbids the socket in every container. Traefik can instead read its routes from a file (its file provider), which a Traefik layout here would have to use.
- **The custom build.** Caddy's Cloudflare module means the role builds an image on the VPS, and prunes the build cache after. That build is the one moving part Traefik avoids. CI now builds it on every pull request that touches `hosts/`, so a broken pin fails before the VPS sees it.
- **Familiarity.** The owner runs Traefik already, so its dashboards, labels and failure modes are known. Caddy's are new to this stack.

## Exit path, either way

D-0032 says the proxy is one container and one configuration, and either can replace the other without touching the apps. In this repository a move to Traefik would mean:

1. The owner's STD-0006 go, and a register row with an exception entry.
2. In `compose.yaml`, the `caddy` service replaced by a `traefik` service on the same networks (`egress` and the three `edge-*`), with the same user, no capability, read-only root and port `${TAILNET_IPV4}:443:8443`. It uses the file provider only (no socket), the same private file for `CF_DNS_API_TOKEN`, and `ipAllowList` of `100.64.0.0/10` first on every router.
3. `test_vps_caddy.sh`, `test_vps_caddy_validate.sh` and the role's Caddy tasks replaced by Traefik ones that check the same rules: the allow list first, each route repeating it, the token read at run time, and nothing on the public address.
4. Spec 0011 and D-0046 updated in place, as D-0032 rule 4 says.

The way back is the same steps in reverse. The apps, their networks and the guard do not change either way.

## If the owner keeps Caddy

Nothing changes. This page can be deleted or kept as the record of the comparison, and D-0032's `revisit-when` still names a change in Traefik's or Caddy's licence or paid edition.
