---
id: D-0077
title: Wire AST-only Graphify, Mem0, Qdrant portability, and OpenClaw IC parity
status: proposed
date: 2026-12-22
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0013, D-0046]
supersedes: []
superseded-by:
revisit-when: a non-ceiling memory benchmark shows Mem0 beating or losing to the built-in baseline for builder or verifier; Graphify drops local AST-only updates or breaks zero-credential execution; Qdrant snapshot format changes; or OpenClaw moves off the VPS host layout
---

# Wire AST-only Graphify, Mem0, Qdrant portability, and OpenClaw IC parity

## Context and Problem Statement

Hermes Agent and OpenClaw share read-only knowledge mirrors on the VPS (`agent-notebook`, repository mirrors, and the 4-store Interoperable Context (`IC`) graph). Four gaps remained prior to `#1312`:

1. Read-only repository mirrors had no deterministic, zero-cost, credential-free code-graph refresh that avoided dirtying git mirrors or racing readers on `graph.json`.
2. Long-lived advisory profiles (`architect`, `ops`) still ran without Mem0 OSS while `default`, `researcher`, and `curator` already used it, yet `builder` and `verifier` need stateless isolation until a non-ceiling evaluation justifies promotion.
3. Moving or backing up Qdrant collections lacked a strict, stdlib-only export/import CLI with checksum verification and dry-run defaults.
4. `hub-mcp` runtime configuration needed an explicit reaffirmation staying outside git ([D-0013](0013-keep-central-hub-public.md), [D-0073](0073-let-hub-mcp-offer-admin-gated-write-tools-through-loop-engine-change-d-0046-rule-21.md)), alongside documenting IC graph parity across Hermes and OpenClaw.

## Decision Drivers

- **Zero credential exposure:** Graphify runs with an allowlisted empty environment (`env -i`) and zero provider API keys (`$0` LLM calls); `hermes-qdrant-snapshot.py` never prints keys or follows HTTP redirects.
- **No symlink TOCTOU or reader gaps:** atomic in-place publishing with `dir_fd` `O_NOFOLLOW` replaces `graph.json` last so readers never observe a missing graph.
- **Stateless build and verify seats:** keep `builder` and `verifier` on the built-in baseline until a non-ceiling benchmark (baseline below `100%`) plus independent verifier `PASS` supports promotion.
- **Public-repo safety ([D-0013](0013-keep-central-hub-public.md)):** zero `hub-mcp` URLs, OAuth tokens, or Qdrant keys in git.
- **Exit path ([STD-0006](../standards/0006-free-and-open-source-components.md)):** Mem0 OSS (`Apache-2.0 AND MIT`) and Qdrant (`Apache-2.0`) have direct snapshot export and plain-baseline rollback paths.

## Considered Options

1. **Opt-in AST-only `hermes-graphify-sync.sh`, Mem0 OSS on five advisory/orchestration profiles with `builder`/`verifier` stateless, stdlib `hermes-qdrant-snapshot.py`, runtime-only `hub-mcp`, and shared IC graph parity across Hermes and OpenClaw.**
2. **Run Graphify in-place inside git mirrors with container env inherited, and enable Mem0 on all seven profiles including `builder` and `verifier`.**
3. **Commit `hub-mcp` endpoint configuration into profile YAML in git and rely on raw Docker volume tarballs only for Qdrant moves.**

## Decision Outcome

Proposed option: **1**.

```mermaid
flowchart LR
  M["Read-only mirrors<br/>central-hub, central-hub-app, agent-notebook"] -->|"rsync (no .git, no symlinks)<br/>env -i graphify update ($0)"| G["graphify-out/<br/>dir_fd O_NOFOLLOW, graph.json last"]
  G -->|"read-only mount"| H["Hermes profiles (7/7)"]
  Q["hermes-qdrant (internal only)"] <-->|"mem0 OSS (1024-dim bge-m3)<br/>5 profiles; builder/verifier stateless"| H
  Q <-->|"hermes-qdrant-snapshot.py<br/>SHA256SUMS + manifest.json, dry-run default"| S["Portable snapshot bundle"]
  IC["sync-interoperable-context.py<br/>4-store IC graph"] -->|"read-only mount (6/7 profiles)"| H
  IC -->|"read-only mount"| O["OpenClaw"]
  HM["hub-mcp OAuth (runtime only, out of git)"] -.->|"owner interactive login"| H
```

### Rules

1. **AST-only `hermes-graphify-sync.sh` (`#1312`).** Managed by `vps_app_host` as an opt-in systemd timer (`vps_app_host_hermes_graphify_sync_enabled: false`, interval `6h`, `RandomizedDelaySec=5m`, `OnBootSec=5min`). It refuses symlinked path chains, stages clean copies of `central-hub`, `central-hub-app`, and `agent-notebook` excluding `.git`, symlinks, and stray `graphify-out`, runs `graphify update` inside container `hermes` as unprivileged user `hermes` under `env -i` (`PATH=/usr/local/bin:/usr/bin:/bin`, `HOME=/tmp`, `LANG=C.UTF-8`, `LC_ALL=C.UTF-8` — zero container credentials, `$0` LLM calls), validates `graph.json`, and publishes files via `O_NOFOLLOW` `dir_fd`s + `O_CREAT|O_EXCL|O_NOFOLLOW` + `fsync`, replacing `graph.json` last before pruning stale files. All seven Hermes profiles mount `/opt/data/knowledge/graphify-out` read-only.
2. **Mem0 OSS profile split (`#1312`).** Five profiles enable `memory.provider: mem0` (pinned `mem0ai/mem0` commit `43849c6e9d4d773b83a8144b6373aedc67241a5d`, `Apache-2.0 AND MIT`, `mode: oss`, `MEM0_TELEMETRY=false`, zero cloud key) with one collection each on internal-only `hermes-qdrant:6333` (`hermes_default`, `hermes_architect`, `hermes_ops`, `hermes_researcher`, `hermes_curator`), routing LLM calls to `openrouter/deepseek/deepseek-v4.1-flash-1214` and embeddings to `openrouter/baai/bge-m3` (`1024` dims) via OmniRoute (`http://omniroute-llm:20128/v1`). `architect` and `ops` joined before a non-ceiling A/B (the 2026-12-18 5-stack bench scored `6/6`, a ceiling result). `builder` and `verifier` stay stateless on the built-in baseline (`memory.provider: ""`) until a non-ceiling benchmark and independent verifier `PASS` justify promotion.
3. **`hermes-qdrant-snapshot.py` portability CLI (`#1312`).** Stdlib-only export/import CLI reading a 64-hex `QDRANT__SERVICE__API_KEY` from a symlink-free `0600` env file (`/home/hermes/.config/vps-apps/qdrant.env` by default). It refuses redirects, symlinks, traversal segments, duplicate JSON keys, embedded 64-hex key substrings in names, and checksum mismatches; writes `manifest.json` + `SHA256SUMS` atomically; and defaults `import` to dry-run verification unless `--confirm` is passed.
4. **Runtime-only `hub-mcp` stays out of git.** Per [D-0013](0013-keep-central-hub-public.md) and [D-0073](0073-let-hub-mcp-offer-admin-gated-write-tools-through-loop-engine-change-d-0046-rule-21.md), `mcp_servers.hub-mcp` URLs and OAuth tokens are never committed to profile YAML or docs. The owner configures the private endpoint with `auth: oauth` and performs interactive `hermes mcp login hub-mcp` outside agent sessions.
5. **Interoperable Context (`IC`) parity across Hermes and OpenClaw.** `sync-interoperable-context.py` (`interoperable-context-sync.timer`) publishes the deterministic 4-store graph (`agent-notebook`, `c1-facts-db`, `hermes`, `openclaw`, schema `interoperable-context.org/v1+arxiv-2608.21156v2+central-hub-ontology/v2`) read-only to Hermes (`default`, `architect`, `verifier`, `ops`, `researcher`, `curator` at `/opt/data/knowledge/interoperable-context/`; `builder` omits this mount) and OpenClaw (`/home/node/.openclaw/knowledge/interoperable-context/`). Zero-token `query-interoperable-context.py` enforces supersession filtering and abstention identically for both harnesses.

### Consequences

- Good: zero-cost AST-only graphs refresh safely without touching git mirrors or leaking container credentials.
- Good: `architect` and `ops` share isolated per-profile Mem0 collections while `builder` and `verifier` stay clean and deterministic.
- Good: Qdrant snapshots gain verifiable, harness-independent portability alongside raw `vps-backup` tarballs.
- Good: live timer enablement (`vps_app_host_hermes_graphify_sync_enabled: true`) and live `architect`/`ops` Mem0 recall benchmarks remain `[not tested]` until applied and measured.
- Bad: promoting `architect` and `ops` to Mem0 prior to a non-ceiling A/B adds two extra collections and OmniRoute embedding traffic before quantitative baseline comparison completes.

### Confirmation

- `bash .github/hosts-check/tests/test_vps_hermes_sandbox.sh` and `python3 -I hosts/tests/test_hermes_qdrant_snapshot.py` pass on `main` (`#1312`).
- Live Graphify timer execution and non-ceiling Mem0 A/B results remain `[not tested]` as of `2026-12-22`.

### Exit path

Disable `vps_app_host_hermes_graphify_sync_enabled` to stop Graphify refreshes; disable the `mem0` plugin and restore `memory.provider: ""` to fall back to built-in SQLite/Markdown memory; export Qdrant collections with `hermes-qdrant-snapshot.py export` into portable snapshot files with `SHA256SUMS`; and query `interoperable-context.json` directly from the host with zero Hermes or OpenClaw dependency.

## Pros and Cons of the Options

### 2. In-place Graphify with full container env and Mem0 on all seven profiles

- Good: fewer profile configuration differences.
- Bad: risks dirtying git mirrors, exposes container API keys to a parser step, and removes stateless determinism from `builder` and `verifier` without benchmark evidence.

### 3. Commit `hub-mcp` config in git and rely on raw volume tarballs

- Good: slightly fewer runtime setup steps.
- Bad: violates [D-0013](0013-keep-central-hub-public.md) by publishing private endpoints and lacks per-collection checksum verification or dry-run restore checks for Qdrant.

## More Information

- Merged PR cited: `#1312`.
- Key files: `hosts/ansible/roles/vps_app_host/files/hermes-graphify-sync.sh`, `hosts/ansible/roles/vps_app_host/files/hermes-qdrant-snapshot.py`, `hosts/ansible/roles/vps_app_host/files/sync-interoperable-context.py`, `hosts/ansible/roles/vps_app_host/files/query-interoperable-context.py`, `hosts/vps-apps/hermes/hermes-pack.yaml`, `hosts/vps-apps/hermes/profiles/{architect,ops}/mem0.json`, [hermes-orchestration-and-sandboxes.md](../runbooks/hermes-orchestration-and-sandboxes.md), and `hosts/AGENT-PICKS.md` row `285`.
