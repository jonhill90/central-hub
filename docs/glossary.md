# Glossary

What our words mean. This file is the one source for platform terms (D-0012 rule 8). Other copies point here.

Each word has one meaning. Status follows ISO 10241-1:

- **preferred**: use it.
- **admitted**: allowed, but a better word exists.
- **deprecated**: don't use it. The word check suggests the preferred term.

"Instead of" lists the forms the word check flags, separated by `;`. A form written `/like this/` is a pattern.

The runtime words that `central-hub-app`'s three services share (loop graph, run, operational loop, knowledge, coordination and task graph, harness, agent box, live box, connector, vault) mean here what they mean in that repository's `docs/glossary.md`, with the same preferred word; the concept map below the table shows how they relate.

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
| loop graph | preferred | A loop definition as a file: a JSON file of nodes (`script`, `worker`, `judge`, `ask`, `diamond`, `deliver`, `abort`), judge panels and edges that loop-engine validates and runs. Nineteen ship in `services/loop-engine/graphs/` of `jonhill90/central-hub-app` at `2baf7446`, the commit c1 pins: twelve delivery loops and seven operational loops. It describes work, not facts (the knowledge graph) and not who does it (the coordination graph). The same word, with the same meaning, as the app's glossary. | `jonhill90/central-hub-app` specs 0016 and 0057; the paper on graph engineering for agent loops, arXiv:2608.21156v2 | |
| loop definition | admitted | What the app's `/loops` page calls a loop graph: its catalog is headed Loop Definitions, one card per file loop-engine's `GET /graphs` lists. Same meaning as loop graph. | `jonhill90/central-hub-app` spec 0049 | |
| operational graph | admitted | This glossary's earlier word for a loop graph. Say loop graph; never shorten it to "operational", which names an operational loop. | `docs/glossary.md` in `jonhill90/central-hub-app` | |
| operational loop | preferred | One of seven of the 19 loop graphs, the ones Central Hub runs on itself, made of deterministic script checks and, before any write, a person's approval: `task-dag-execute`, `error-recovery`, `contradiction-resolve`, `saga-compensate`, `ontology-evolve`, `graph-evolve`, `topology-route`. Every operational loop is a loop graph; the other twelve are delivery loops. They are Central Hub's own; the paper the loops cite names none of them. | `jonhill90/central-hub-app` specs 0047, 0048 and 0049; D-0069 | |
| run | preferred | One execution of one loop graph by one controller: a run id, its checkpointed steps and events, a status (`RUNNING`, `PAUSED_ASK`, `DELIVERED`, `ABORTED`, `FAILED`, `UNKNOWN`) and, once it stops, a receipt. It starts, takes a bounded number of rounds with a checkpoint after each step, and ends; a scheduled trigger starts runs. Dry unless started live. | `jonhill90/central-hub-app` specs 0019 and 0028 | |
| loop | admitted | A loop graph together with its runs, as in "the PR review loop". For one execution say run; for the file say loop graph. Records written before spec 0018 use loop for one run. | `docs/glossary.md` in `jonhill90/central-hub-app` | |
| topology | preferred | A loop graph's shape: its nodes, judge panels and edges, as loop-engine's `GET /graphs/<name>` answers it and the app's `/runs` draws it. Not `topology-route`, the operational loop that picks each agent's models. | `jonhill90/central-hub-app` spec 0028 | |
| receipt | preferred | The record every stopped run returns and stores: its status, final node, rounds, tokens and every settled step with its verdict, hashed with SHA-256 so the result can be checked. It holds no time, so the same run gives the same receipt. | `jonhill90/central-hub-app` spec 0019 | |
| knowledge graph | preferred | What the agents know: the bi-temporal fact graph in `facts-db`, the runtime facts beside it (`loop.runtime_facts`) and the ontology that names their kinds and predicates (`ontology.json` in `jonhill90/central-hub-app`, projected into tables `loop.ontology_*`; the paper's Layer 7). The app's `/facts` is one view of it. It holds facts, not work (a loop graph) and not who does it (the coordination graph). | `jonhill90/central-hub-app` specs 0030, 0041, 0045 and 0050; specs [0012](specs/0012-hub-mcp-bitemporal-graph-read.md) and [0013](specs/0013-c1-facts-graph-postgres-and-delivery.md) | |
| coordination graph | preferred | Who can do what and who hands work to whom: the agents, what each may use (skills, connectors, models) and the hand-offs between them; the app draws it on `/agents`. It is not a loop graph and not the facts (the knowledge graph). | `jonhill90/central-hub-app` spec 0043 | |
| task graph | preferred | The task board's dependency DAG: tasks joined by `depends_on`, drawn on the app's `/work` and run wave by wave by the operational loop `task-dag-execute`. It is work items, not a loop graph. | `jonhill90/central-hub-app` specs 0040 and 0047 | |
| runtime fact | preferred | A fact an agent asserted or a delivered run proved while it worked, kept append-only in `loop.runtime_facts` in `facts-db` beside the notebook's fact graph and checked against the ontology; superseded by a new fact, never changed. facts-db's notebook refresh never wipes it. | `jonhill90/central-hub-app` spec 0041 | |
| harness | preferred | Everything around a model that makes it an agent: its loop graphs, tools, APIs, seams and the services between them. This is the preferred meaning. Two other uses: the app's `/harness` page, its catalog, which lists it from live sources and changes nothing (say "the `/harness` page"); and a subscription harness (below). A harness is not a loop graph or a run. | `jonhill90/central-hub-app` specs 0030 and 0044 | |
| subscription harness | preferred | A provider's own command-line client, such as `claude-acpx` or `codex-acpx`, that an acpx worker on the agent box drives for an `acpx_harness` provider (D-0009 here; not central-hub-app D-0009). Built; loop-engine's `workerToken` and `workerRoute` are on in c1's values, while the agent box's pull worker (`agent_box_harness_worker_enabled`) stays opt-in. | `jonhill90/central-hub-app` spec 0044; D-0009 | |
| agent box | preferred | The platform's jumpbox VM that applies changes from code and would host the acpx worker. Alone, "agent box" always means this VM, never a live box; the folder `services/agent-box` in `jonhill90/central-hub-app` holds the live box's image. | [set-up-the-agent-box.md](runbooks/set-up-the-agent-box.md); D-0009 | |
| live box | preferred | A Kubernetes Job that loop-engine starts for an agent in namespace `hub-agents`, from a box template and the `services/agent-box` image, with a terminal and an optional watch sidecar. Not the agent box. On c1 behind loop-engine's `liveBoxes` switch. | `jonhill90/central-hub-app` specs 0042, 0046, 0050 and 0058; D-0014 | agent box, for a Job |
| connector | preferred | A saved system an agent may use (GitHub's `git_forge`, Obsidian, Paperclip, OpenBao, a lab host and others) in `loop.workbench_connectors`: a key reference and masked hint, never the key, an access mode, its last keyless probe and its read actions; a write waits in the approval queue (`loop.connector_approvals`). From `2baf7446`, `hub-mcp` reads saved connectors with `connector_list`, `connector_catalog` and `connector_read`, never writes. | `jonhill90/central-hub-app` specs 0042 and 0059 | |
| vault | preferred | loop-engine's write-only store for keys saved on the app's `/connect`, named by a `secret_ref` such as `vault:providers/<id>`: a key goes in and is never read back out to a page. Backends `k8s-secret` (one Kubernetes Secret in loop-engine's namespace; c1's), `openbao` (built and tested against a real OpenBao in CI, off on c1) and `file`. Not the lab's OpenBao store, which gives the apps their deploy secrets. | `jonhill90/central-hub-app` spec 0045; D-0010 | |
| workerRoute | preferred | loop-engine's chart switch that adds a route from outside c1 to the acpx worker paths only, for a worker on the agent box; it needs `workerToken`. On in c1's values; the agent box's pull worker stays opt-in. | `jonhill90/central-hub-app` spec 0044; [run-loop-engine-on-c1.md](runbooks/run-loop-engine-on-c1.md) Part 4 | |
| visual dictionary | preferred | The app's `/dictionary`: 2,449 cards at `2baf7446`, every one of the owner's 1,453 inbox words and the 996 terms of arXiv:2608.21156v2, each with an animated picture, and the paper's word index. | `jonhill90/central-hub-app` specs 0055 and 0060 | |
| exit path | preferred | How to remove or replace a part, written down with the part so it can be swapped (CLAUDE.md rule 6). | `docs/glossary.md` in `jonhill90/central-hub-app` | |

## How the runtime words relate

```mermaid
flowchart LR
  def["Loop graph, a loop definition (file)"]
  op["Operational loop (7 of the 19)"]
  run["Run (one execution)"]
  steps["Steps, events, receipt"]
  topo["Topology (nodes, panels, edges)"]
  kg["Knowledge graph"]
  fg["Fact graph and runtime facts"]
  onto["Ontology"]
  cg["Coordination graph (who hands work to whom)"]
  tg["Task graph (task board DAG)"]
  h1["Harness: everything around a model"]
  h2["The /harness page"]
  h3["Subscription harness (acpx)"]
  abox["Agent box (jumpbox VM)"]
  lbox["Live box (Job in hub-agents)"]
  conn["Connector"]
  vault["Vault (write-only keys)"]
  wr["workerRoute (on on c1; box worker opt-in)"]

  op -->|"is a"| def
  def -->|"has a"| topo
  def -->|"started as"| run
  run --> steps
  steps -->|"emit-facts"| fg
  fg --> kg
  onto --> kg
  tg -->|"run by task-dag-execute"| run
  cg -->|"agents use"| conn
  conn -->|"key in"| vault
  h2 -->|"lists"| h1
  h3 -->|"part of"| h1
  h3 -->|"runs on"| abox
  abox -.->|"pulls jobs through"| wr
  cg -->|"an agent may get a"| lbox
```

*In words:* a run is one execution of a loop graph, the file `/loops` calls a loop definition, and the seven operational loops are loop graphs too; a run's steps end in a receipt whose facts join the knowledge graph. The coordination graph says which agent uses which connector, a connector's key sits in the vault, a subscription harness runs on the agent box (a VM) and would reach loop-engine through the worker route, and a live box is a Job loop-engine starts for an agent.
