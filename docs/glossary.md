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
| hub-mcp | preferred | Central Hub's MCP server: tools that let an agent's client read the agent notebook, the fact graph, the loops and c1, and let an admin start, steer, approve and resume a loop. Here app `hub-mcp` on c1, behind Keycloak sign-in. Always written `hub-mcp`, the app's and chart's name. | Model Context Protocol specification (modelcontextprotocol.io); `services/mcp` in `jonhill90/central-hub-app` | hub MCP; Hub MCP; central-hub-mcp |
| loop | preferred | One bounded run of one controller over one operational graph: it starts, takes a bounded number of rounds with a checkpoint after each step, and ends done, failed or blocked. A loop is the running instance, never the graph it follows and never a schedule; a scheduled trigger starts loops. | `services/loop-engine/README.md` in `jonhill90/central-hub-app` | |
| operational graph | preferred | The declared shape of a piece of work: its tasks, the agents and judges that do and check them, the state passed between them, and the edges a loop may take. Kept as a file and run by the loop engine; here the loop graphs in `services/loop-engine/graphs/` of `jonhill90/central-hub-app` (16 at `b08a60c4`). It describes work, not knowledge. | the paper on graph engineering for agent loops, arXiv:2608.21156v2; `jonhill90/central-hub-app` specs 0047 and 0048 | |
| knowledge graph | preferred | What the agents know, as typed and linked facts: the bi-temporal fact graph in `facts-db`, plus the ontology that names its entity kinds and predicates (`ontology.json` in `jonhill90/central-hub-app`, projected into tables `loop.ontology_*`; the paper's Layer 7). It holds facts, not work and not who does it. | `jonhill90/central-hub-app` specs 0041 and 0045; specs [0012](specs/0012-hub-mcp-bitemporal-graph-read.md) and [0013](specs/0013-c1-facts-graph-postgres-and-delivery.md) | |
| coordination graph | preferred | Who can do what and who hands work to whom: the agents, their capabilities, skills and connectors, and the hand-offs between them. It describes the workers, not the work's steps (an operational graph) and not the facts (the knowledge graph). | `jonhill90/central-hub-app` spec 0043 | |
| harness | preferred | Everything around the model that an agent works through: its loops, tools, APIs and the services between them. `central-hub-app`'s page `/harness` lists it from live sources and changes nothing. A harness is not a loop or a graph; a provider's own command-line client that `acpx` drives for a harness job (D-0009 here, proposed; not central-hub-app D-0009) is one part of it. | `jonhill90/central-hub-app` spec 0030, "`/harness`: the capability catalog"; spec 0044 | |
| exit path | preferred | How to remove or replace a part, written down with the part so it can be swapped (CLAUDE.md rule 6). | `docs/glossary.md` in `jonhill90/central-hub-app` | |
