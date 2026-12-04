# Glossary

What our words mean. This file is the one source for platform terms (D-0012 rule 8). Other copies point here.

Each word has one meaning. Status follows ISO 10241-1:

- **preferred**: use it.
- **admitted**: allowed, but a better word exists.
- **deprecated**: don't use it. The word check suggests the preferred term.

"Instead of" lists the forms the word check flags, separated by `;`. A form written `/like this/` is a pattern.

To add a word, propose one row in your own PR. The owner says yes or no. The check enforces only rows on `main` (D-0019 rule 6). The word check's files in `.github/vale/` are generated from this table by `.github/docs-check/gen_vale_terms.py`; never edit them by hand (D-0019 rule 5).

| Term | Status | Meaning | Source | Instead of |
|---|---|---|---|---|
| check | preferred | An automated test of a document that passes or fails. | GitHub's term for a result is "status check". | |
| lint, linter | preferred | A static check for errors, style and consistency, run without executing anything. | S. C. Johnson, "Lint, a C Program Checker", Bell Labs, 1978 | |
| front matter | preferred | The YAML block between the two `---` lines at the top of a Markdown file. | YAML 1.2.2; MADR | |
| schema | preferred | A JSON Schema 2020-12 file that lists the fields one kind of document must have. | JSON Schema 2020-12 | |
| gate | preferred | A check that must pass before a PR can merge. | GitHub rulesets, "Require status checks to pass" | |
| report-only check | preferred | A check whose findings are shown but never block a merge. | D-0019 | |
| false positive | preferred | A finding where the text is right and the check is wrong. | plain use | |
| verification | preferred | Confirmation, through objective evidence, that specified requirements are fulfilled. | ISO 9000:2015, via NIST SP 800-160v1r1 | |
| validation | preferred | Confirmation, through objective evidence, that the requirements for a specific intended use are fulfilled. | ISO 9000:2015, via NIST | |
| preferred, admitted, deprecated term | preferred | A glossary word's status: use it; allowed, but a better word exists; do not use it. | ISO 10241-1 | |
| resource pool | preferred | A Proxmox set of VMs, containers and storage that one permission can be granted on. Here, one per workload, named by job (STD-0001). | Proxmox VE Administration Guide, "Pools" | |
| workload | preferred | A set of resources, code and data that work together for one job, such as the firewall or a cluster. Here its pool and its Terraform folder share its name. | Azure Well-Architected Framework, "Workloads" | |
| VNet | preferred | A Proxmox SDN virtual network that belongs to a zone. Here, one per home VLAN. | Proxmox VE Administration Guide, "Software-Defined Network" | |
| API token | preferred | A credential made for one user, with its own permissions and expiry, that gives automation access to an API without the user's password; it can be revoked on its own. | Proxmox VE Administration Guide, "API Tokens" | |
| break-glass account | preferred | An account kept for emergencies only, when normal administrative accounts can't be used, never for everyday work. | Microsoft Entra, "Manage emergency access admin accounts" | |
| agent notebook | preferred | The agents' research and knowledge store, the repository jonhill90/agent-notebook, as distinct from the owner's own notebook. Named Research until 2026-11-08; older records call it the Research repo. | owner, Central Hub project, 2026-11-08 19:33 UTC | Research repo; Research repository |
| owner's go | preferred | The owner's typed yes to one of the steps the approval rule keeps for the owner (secrets and credentials, deletes or teardowns in prod, firewall, tailnet or DNS applies, money or new paid accounts, `tofu apply` or host changes on the owner's Mac): a message answering a copy-block that names the exact action and commit, with a link. Runbooks call the message ID of a go its tap id. | `AGENTS.md` rule 1 (owner decision A1, 2026-12-01) | |
| grant | preferred | A rule in a tailnet's policy that lets a source (a user, a group or a tag) reach a destination on the ports it names. Access that no grant allows is denied. | Tailscale, "Grants" (tailscale.com/kb/1324/grants) | |
| tag | preferred | A label for a tailnet device that is not a person's, such as a server or a pod, declared in the policy's `tagOwners`. Rules name the tag, not a person. | Tailscale, "Tags" (tailscale.com/kb/1068/tags) | |
| pod | preferred | The smallest unit of computing that Kubernetes deploys and manages. | Kubernetes documentation, "Pods" (kubernetes.io/docs/concepts/workloads/pods/) | |
| sshd | preferred | The OpenSSH server program, which accepts SSH connections on a machine. | OpenBSD manual page sshd(8) (man.openbsd.org/sshd.8) | |
| bi-temporal fact graph | preferred | The agents' store of facts, where each fact keeps two times: when it was true in the world (valid time) and when it was recorded (transaction time), so a reader can ask what was known at any moment. Here it is app `facts-db`'s PostgreSQL 16 database on c1, read by `hub-mcp` and `central-hub-app` only. | R. T. Snodgrass, "Developing Time-Oriented Database Applications in SQL", 1999; specs [0012](specs/0012-hub-mcp-bitemporal-graph-read.md) and [0013](specs/0013-c1-facts-graph-postgres-and-delivery.md) | |
| loop engine | preferred | The service that runs the agents' work loops from declarative graphs, with judge panels, risk routing, bounded rounds and append-only checkpoints, and treats a bad or missing result as blocked, never as a pass (fail closed). Here app `loop-engine` on c1, with its checkpoints in `facts-db`'s schema `loop`. | `services/loop-engine/README.md` in `jonhill90/central-hub-app` | |
| hub-mcp | preferred | Central Hub's MCP server: tools that let an agent's client read the agent notebook, the fact graph, the loops and c1, and let an admin start, steer, approve and resume a loop. Here app `hub-mcp` on c1, behind Keycloak sign-in. | Model Context Protocol specification (modelcontextprotocol.io); `services/mcp` in `jonhill90/central-hub-app` | |
| harness | preferred | Everything around the model that an agent works through: its loops, tools, APIs and the services between them. `central-hub-app`'s page `/harness` lists it from live sources and changes nothing. | `jonhill90/central-hub-app` spec 0030, "`/harness`: the capability catalog" | |
| exit path | preferred | How to remove or replace a part, written down with the part so it can be swapped (CLAUDE.md rule 6). | `docs/glossary.md` in `jonhill90/central-hub-app` | |
