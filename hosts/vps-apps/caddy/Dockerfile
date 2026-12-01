# Caddy with its Cloudflare DNS-01 module (D-0046, docs/specs/2026-12-vps-docker-compose-caddy.md). The module is
# not in the stock image, so the role builds this on the VPS: both stages are pinned by digest and the module by tag.
# Caddy 2.11.9 (2026-11-05) and caddy-dns/cloudflare v0.2.4 (2026-03-23), both Apache-2.0 (STD-0006).
FROM docker.io/library/caddy:2.11.9-builder-alpine@sha256:86e132d1d6db8850352b2dbc15f82a4cb25363ac305ee41e11405873e5931f37 AS builder
# The builder sets cap_net_bind_service on the binary, which a container with no capabilities and no-new-privileges
# cannot run. Caddy listens on 8443 as a plain user instead, so the capability goes.
RUN xcaddy build v2.11.9 --with github.com/caddy-dns/cloudflare@v0.2.4 && setcap -r /usr/bin/caddy

FROM docker.io/library/caddy:2.11.9-alpine@sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0
COPY --from=builder /usr/bin/caddy /usr/bin/caddy
COPY Caddyfile apps.caddy /etc/caddy/
