# Reference

Living pages on how the parts of this system work, how they connect, and how they are reached and run. A reference page says what a part is and why it is built the way it is. Steps for doing one job are in [runbooks](../runbooks/README.md), and the reasons behind a choice, with the research each one rests on, are in [decisions](../decisions/README.md) (D-0026 rule 2, D-0016 rule 1).

Every page here gives its own sources: a file in this repository, a decision record, or an upstream page. Nothing here links into the agent notebook (D-0026 rule 4), and no page names a private address, hostname or secret (CLAUDE.md rule 4).

![What runs where: the Proxmox host with the firewall, remote access, agent box, dev cluster, backup disk and the c1 cluster with its apps, plus the VPS outside](images/lab-overview.svg)

*The whole lab on one drawing. What each box is and does is on [Lab overview](lab-overview.md).*

![The Central Hub shared runtime on c1: front ends that hold no state reach central-hub-app and hub-mcp through the Cilium Gateway, sign in at Keycloak, and both call loop-engine; all three keep their data in facts-db, and Argo CD and OpenBao feed them](images/central-hub-runtime.svg)

*The Central Hub shared runtime on c1: the apps the agents and the owner work through (`central-hub-app` with `/systems?view=capabilities`, `hub-mcp` with 39 default MCP tools plus opt-in synergy tools, and `loop-engine` with 19 loop definitions), and where they keep their data. How the parts fit is in [architecture.md](../architecture.md).*

## Where to find a fact: five layers

Read from the top down. Each layer is more specific than the one above it, so a reader or agent opens only as much as the question needs (D-0012 rule 13).

| Layer | What it answers | Where it lives |
|---|---|---|
| 1. Definitions | What a word means here | [glossary.md](../glossary.md) |
| 2. Standards | The rules in force (names, the IP address plan, versions, tests, FOSS components) and proposed standards (such as STD-0007 private HTTPS reverse proxies) | [standards/](../standards/README.md) |
| 3. Relationships | How the parts fit and depend on each other | [architecture.md](../architecture.md) and this folder |
| 4. Constraints | What must and must not be done, and why | [AGENTS.md](../../AGENTS.md) and [decisions/](../decisions/README.md) |
| 5. Best practices | How to do one job well, step by step | [runbooks/](../runbooks/README.md), and the agent notebook's handbook for working knowledge |

There is no `docs/plans/` folder: a plan for one change is a spec in [specs/](../specs/README.md) (D-0012 rule 6).

## Pages

| Page | What it covers |
|---|---|
| [Lab overview](lab-overview.md) | Every part of the lab on one drawing, what c1 is made of, and the places where one failure stops a lot |
| [c1 storage and backups](c1-storage-and-backups.md) | The storage words (disk, StorageClass, volume, claim), why c1 uses local-path and not Ceph, and where the copies are |
| [Keycloak realms](keycloak-realms.md) | One Keycloak per environment, one realm with a client per app, and why there is no staging or management realm |
| [Argo CD and Ansible](argo-cd-and-ansible.md) | Which part of a c1 build each tool does, in what order, and how an app moves from Ansible to Argo CD |
| [DNS and Tailscale](dns-and-tailscale.md) | The public zone at Cloudflare with DNS-01 certificates, private Split DNS and reverse-proxy HTTPS (STD-0007), Tailscale as the stopgap way in, and the zero-trust narrow-port VPS boundary |
| [Secrets and the VPS](secrets-and-vps.md) | OpenBao inside c1 with a SOPS copy of every secret, and how the live Docker Compose VPS stack (OmniRoute, Manifest, OpenClaw, Hermes, Paperclip, Tuwunel Matrix, Caddy) and operational bridges/guards (`OPS-02`, `OPS-03`, `OPS-04`, `OPS-06`) are laid out |
| [Live switches and costs on c1](live-switches-and-costs.md) | Every live switch of loop-engine and what feeds it (including `paperclip.companyId` and opt-in `localLlm` embeddings/System-1), its value on `main`, what it needs first and who flips it, the switches' dependency graph, and what on c1 can cost money |
| [VPS proxy: Caddy and Traefik, a draft](vps-proxy-caddy-vs-traefik-draft.md) | Draft awaiting the owner's decision: this repository's Caddy layout against the Traefik pattern of the owner's other VPS stack, the STD-0006 check and the exit path either way |
| [Brand icon provenance](brand-icons-provenance.md) | Where each product mark in the drawings comes from, and its licence |

## How the drawings are made

The figures in [images/](images/) are SVG files drawn by `images/build.py` from the box and cable lists inside it. To change one, edit the lists, run `python3 -I docs/reference/images/build.py` and commit the SVGs it writes. The docs workflow runs it with `--check`, which writes nothing and fails, naming each file, when a committed SVG differs from what the lists draw. Each figure carries a light and a dark palette and its own opaque plate, so it reads on either page theme.

The layout is checked before anything is written, and any problem fails the build, with or without `--check`:

- **Size.** A figure is at most 1000 px wide, so GitHub shows it near full size. Block titles are 15 px and every other line is 13 px.
- **Fit.** No text overflows its block, no two blocks overlap, and no block straddles a tray's border.
- **Connectors.** A connector touches only its own two ends: never another block, a tray's label or another connector's label. A `via` elbow has two horizontal or two vertical ends. A connector leaves and enters a block the way its side faces. Every directed connector ends in an arrowhead in its own colour, and its label sits on a straight stretch, clear of that arrowhead.
- **Contrast.** Text and its ground reach 4.5:1 in both themes. A risk badge's number is drawn in `--on-risk`, dark in the dark theme.
- **Counts.** A retired count, such as hub-mcp's old tool count, fails the build.

**Brand marks.** A block for a product carries that product's mark, 16 by 16 px, drawn in one colour (`currentColor`) on the block's light tile. The marks are path data in [images/brand_marks.json](images/brand_marks.json), copied unchanged from Simple Icons 16.37.0 (CC0-1.0) or Lobe Icons 1.104.0 (MIT). Keycloak, OpenBao, OmniRoute and Paperclip use plain drawings from central-hub-app instead, because they have no free file or their file carries other terms. [Brand icon provenance](brand-icons-provenance.md) names every mark's source, licence and upstream file. A mark only names the product the block stands for, never this repository's own branding, and its trademark stays with its owner. `build.py` fails on a drawn mark whose licence is not CC0-1.0, MIT or one of those plain drawings; the owner's `GO-LOGOS` approval of 2026-12-07 keeps the marks on that condition. Every figure must carry at least one mark. A block with no product, such as a disk or a folder, keeps a symbol drawn for this repository.
