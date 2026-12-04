# Reference

Living pages on how the parts of this system work, how they connect, and how they are reached and run. A reference page says what a part is and why it is built the way it is. Steps for doing one job are in [runbooks](../runbooks/README.md), and the reasons behind a choice, with the research each one rests on, are in [decisions](../decisions/README.md) (D-0026 rule 2, D-0016 rule 1).

Every page here gives its own sources: a file in this repository, a decision record, or an upstream page. Nothing here links into the agent notebook (D-0026 rule 4), and no page names a private address, hostname or secret (CLAUDE.md rule 4).

![What runs where: the Proxmox host with the firewall, remote access, agent box, dev cluster, backup disk and the c1 cluster with its apps, plus the VPS outside](images/lab-overview.svg)

*The whole lab on one drawing. What each box is and does is on [Lab overview](lab-overview.md).*

![The Central Hub shared runtime on c1: front ends that hold no state reach central-hub-app and hub-mcp through the Cilium Gateway, sign in at Keycloak, and both call loop-engine; all three keep their data in facts-db, and Argo CD and OpenBao feed them](images/central-hub-runtime.svg)

*The Central Hub shared runtime on c1: the apps the agents and the owner work through, and where they keep their data. How the parts fit is in [architecture.md](../architecture.md).*

## Where to find a fact: five layers

Read from the top down. Each layer is more specific than the one above it, so a reader or agent opens only as much as the question needs (D-0012 rule 13).

| Layer | What it answers | Where it lives |
|---|---|---|
| 1. Definitions | What a word means here | [glossary.md](../glossary.md) |
| 2. Standards | The rule in force now: names, the IP address plan, versions, tests | [standards/](../standards/README.md) |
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
| [DNS and Tailscale](dns-and-tailscale.md) | The public zone at Cloudflare with DNS-01 certificates, the lab's own DNS, and Tailscale as the stopgap way in |
| [Secrets and the VPS](secrets-and-vps.md) | OpenBao inside c1 with a SOPS copy of every secret, and how the VPS apps and Paperclip are laid out |

## How the drawings are made

The figures in [images/](images/) are SVG files drawn by `images/build.py` from the box and cable lists inside it. To change one, edit the lists, run `python3 -I docs/reference/images/build.py` and commit the SVGs it writes. The docs workflow runs it with `--check`, which writes nothing and fails, naming each file, when a committed SVG differs from what the lists draw. Each figure carries a light and a dark palette and its own opaque plate, so it reads on either page theme. Boxes use symbols drawn for this repository, not vendor logos: a plain labelled block says the same thing and carries no trademark question.
