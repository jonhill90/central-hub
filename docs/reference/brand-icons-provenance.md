# Brand icon provenance

The figures in [images/](images/) draw a product's mark on the block that stands for it. The marks are path data in [images/brand_marks.json](images/brand_marks.json), and [images/build.py](images/build.py) draws each one 16 by 16 px in one colour. No package is added: the paths are copied into this repository (STD-0006). This page names every mark's source, licence and upstream file.

The owner's `GO-LOGOS` approval of 2026-12-07 (spec [0021](../specs/0021-accept-adrs-and-enable-platform-brand-logos.md)) keeps vendored brand marks in all seven platform drawings, on one condition: a mark drawn from an outside file carries CC0-1.0 or MIT terms. `build.py` fails on a drawn mark whose `licence` in `brand_marks.json` is anything other than CC0-1.0, MIT or one of the owner's own drawings below.

## Where the marks come from

- **Simple Icons 16.37.0** (released 2026-11-08, CC0-1.0, [simpleicons.org](https://simpleicons.org), [licence](https://github.com/simple-icons/simple-icons/blob/16.37.0/LICENSE.md)). This is the first choice. Each `d` is copied unchanged from the release's `icons/<slug>.svg`. A mark is taken only when the release's `data/simple-icons.json` gives it no licence of its own, so its path data is CC0.
- **Lobe Icons, `@lobehub/icons-static-svg` 1.104.0** (released 2026-11-18, MIT, [repository](https://github.com/lobehub/lobe-icons)). Used for the AI marks Simple Icons lacks, here Codex and OpenAI.
  - Each file's `path` elements are joined into one `d`, unchanged.
  - They are drawn with `fill-rule="evenodd"`, as the file is.
  - The MIT notice is reproduced below.
- **central-hub-app's own drawings.** These are plain stroked geometry from `services/web/src/lib/brand-icons.ts` in `jonhill90/central-hub-app`. That is the owner's own work, so no outside licence applies:
  - Keycloak: Simple Icons lists it under the Linux Foundation's trademark terms, not CC0.
  - OpenBao: its file is CC-BY-SA-4.0.
  - OmniRoute and Paperclip: neither has a free file.

  Each is an evocation of the product, not its logo.

Both outside releases were more than 14 days old when the marks were copied on 2026-12-06. Twenty marks are the same paths central-hub-app's web app draws, with the same sources (its `docs/reference/brand-icons-provenance.md`). The other nine were taken from the Simple Icons 16.37.0 tag the same day: Ansible, Cilium, containerd, Discord, etcd, Home Assistant, Jellyfin, Mealie and ntfy. Caddy and Podman were added on 2026-12-07, copied from the same Simple Icons 16.37.0 paths central-hub-app's web app draws.

Path data under CC0 has no copyright to grant. A mark's **trademark** stays with its owner. A figure shows a mark only to name the product its block stands for (nominative use), never as this repository's own branding.

## Marks

| Slug | Name | Source | Licence | Upstream file | Drawn in |
|---|---|---|---|---|---|
| `ansible` | Ansible | Simple Icons 16.37.0 | CC0-1.0 | [`icons/ansible.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/ansible.svg) | argo-ansible |
| `anthropic` | Anthropic | Simple Icons 16.37.0 | CC0-1.0 | [`icons/anthropic.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/anthropic.svg) | central-hub-runtime (Claude.ai) |
| `argocd` | Argo CD | Simple Icons 16.37.0 | CC0-1.0 | [`icons/argo.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/argo.svg) | lab-overview, argo-ansible, keycloak-realms, central-hub-runtime |
| `cilium` | Cilium | Simple Icons 16.37.0 | CC0-1.0 | [`icons/cilium.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/cilium.svg) | argo-ansible, central-hub-runtime |
| `caddy` | Caddy | Simple Icons 16.37.0 | CC0-1.0 | [`icons/caddy.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/caddy.svg) | none yet |
| `claude` | Claude | Simple Icons 16.37.0 | CC0-1.0 | [`icons/claude.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/claude.svg) | central-hub-runtime (Claude Code) |
| `codex` | Codex | Lobe Icons static SVG 1.104.0 | MIT | `@lobehub/icons-static-svg` `icons/codex.svg` | central-hub-runtime (Codex CLI) |
| `containerd` | containerd | Simple Icons 16.37.0 | CC0-1.0 | [`icons/containerd.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/containerd.svg) | whole-lab, c1-parts |
| `discord` | Discord | Simple Icons 16.37.0 | CC0-1.0 | [`icons/discord.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/discord.svg) | central-hub-runtime (not connected yet) |
| `docker` | Docker | Simple Icons 16.37.0 | CC0-1.0 | [`icons/docker.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/docker.svg) | lab-overview, whole-lab, central-hub-runtime (the VPS) |
| `etcd` | etcd | Simple Icons 16.37.0 | CC0-1.0 | [`icons/etcd.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/etcd.svg) | c1-parts |
| `github` | GitHub | Simple Icons 16.37.0 | CC0-1.0 | [`icons/github.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/github.svg) | lab-overview, whole-lab, argo-ansible, central-hub-runtime |
| `grafana` | Grafana | Simple Icons 16.37.0 | CC0-1.0 | [`icons/grafana.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/grafana.svg) | lab-overview, c1-parts, keycloak-realms |
| `homeassistant` | Home Assistant | Simple Icons 16.37.0 | CC0-1.0 | [`icons/homeassistant.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/homeassistant.svg) | lab-overview, keycloak-realms |
| `jellyfin` | Jellyfin | Simple Icons 16.37.0 | CC0-1.0 | [`icons/jellyfin.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/jellyfin.svg) | lab-overview, c1-parts, keycloak-realms |
| `keycloak` | Keycloak | central-hub-app's own drawing | the owner's own | none: plain stroked geometry | lab-overview, argo-ansible, keycloak-realms, central-hub-runtime |
| `kubernetes` | Kubernetes | Simple Icons 16.37.0 | CC0-1.0 | [`icons/kubernetes.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/kubernetes.svg) | every figure but keycloak-realms |
| `mcp` | Model Context Protocol | Simple Icons 16.37.0 | CC0-1.0 | [`icons/modelcontextprotocol.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/modelcontextprotocol.svg) | central-hub-runtime (hub-mcp) |
| `mealie` | Mealie | Simple Icons 16.37.0 | CC0-1.0 | [`icons/mealie.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/mealie.svg) | lab-overview, keycloak-realms |
| `ntfy` | ntfy | Simple Icons 16.37.0 | CC0-1.0 | [`icons/ntfy.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/ntfy.svg) | lab-overview |
| `obsidian` | Obsidian | Simple Icons 16.37.0 | CC0-1.0 | [`icons/obsidian.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/obsidian.svg) | none yet |
| `omniroute` | OmniRoute | central-hub-app's own drawing | the owner's own | none: plain stroked geometry | central-hub-runtime |
| `openai` | OpenAI | Lobe Icons static SVG 1.104.0 | MIT | `@lobehub/icons-static-svg` `icons/openai.svg` | none yet |
| `openbao` | OpenBao | central-hub-app's own drawing | the owner's own | none: plain stroked geometry | lab-overview, keycloak-realms, central-hub-runtime |
| `opentofu` | OpenTofu | Simple Icons 16.37.0 | CC0-1.0 | [`icons/opentofu.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/opentofu.svg) | argo-ansible |
| `opnsense` | OPNsense | Simple Icons 16.37.0 | CC0-1.0 | [`icons/opnsense.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/opnsense.svg) | lab-overview, whole-lab, keycloak-realms |
| `paperclip` | Paperclip | central-hub-app's own drawing | the owner's own | none: plain stroked geometry | central-hub-runtime |
| `podman` | Podman | Simple Icons 16.37.0 | CC0-1.0 | [`icons/podman.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/podman.svg) | none yet |
| `postgres` | PostgreSQL | Simple Icons 16.37.0 | CC0-1.0 | [`icons/postgresql.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/postgresql.svg) | central-hub-runtime (facts-db) |
| `proxmox` | Proxmox VE | Simple Icons 16.37.0 | CC0-1.0 | [`icons/proxmox.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/proxmox.svg) | lab-overview, whole-lab, c1-parts, c1-data, keycloak-realms |
| `tailscale` | Tailscale | Simple Icons 16.37.0 | CC0-1.0 | [`icons/tailscale.svg`](https://github.com/simple-icons/simple-icons/blob/16.37.0/icons/tailscale.svg) | lab-overview, whole-lab |

`caddy`, `obsidian`, `openai` and `podman` are kept for figures still to come and are drawn in none yet. The VPS blocks carry `docker` now that the VPS runs Docker Compose behind tailnet-only Caddy (D-0032); `podman` stays vendored for the rollback path, and `caddy` is ready when a figure draws the proxy block.

Not drawn, because no CC0-1.0 or MIT copy of the path has been vendored and checked yet: Cloudflare and Prometheus. Neither has a block of its own in the drawings today.

## Adding a mark

1. Take the `path` from Simple Icons at a release at least 14 days old, and check that the release's `data/simple-icons.json` gives the icon no licence of its own. If Simple Icons lacks the mark, take it from Lobe Icons' static SVGs.
2. If the file's terms are not CC0 or MIT, use a plain stroked drawing or a symbol drawn for this repository instead.
3. Add the entry to `images/brand_marks.json` with its `title`, `source`, `licence`, `upstream` and `d`.
4. Add a row here, then run `python3 -I docs/reference/images/build.py`.

## Lobe Icons licence

```text
MIT License

Copyright (c) 2023 LobeHub

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
