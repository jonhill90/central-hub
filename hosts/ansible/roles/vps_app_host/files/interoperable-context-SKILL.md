---
name: interoperable-context
description: Query the live 4-store Central Hub Interoperable Context ontology graph (agent-notebook, c1-facts-db, hermes, openclaw) with multi-hop traversal, provenance, supersession filtering, and explicit abstention (zero LLM tokens).
---

# Interoperable Context Graph Query (`interoperable-context.org/v1`)

The unified 4-store knowledge graph (`agent-notebook`, `c1-facts-db`, `hermes`, `openclaw`) is mounted read-only inside your sandbox at `/opt/data/knowledge/interoperable-context/`.

## Usage (Zero LLM Tokens)

```bash
python3 -I /opt/data/knowledge/interoperable-context/query.py "<your query>" --hops 2 --limit 8
```

## Contract

- If `"abstained": true`, do not fabricate an answer from memory; state clearly that the graph has no grounded match.
- Superseded (stale V1) entities, claims, and edges linked by `supersedes` / `superseded_by` / `replaces` or marked `status: "superseded"` are automatically excluded.
- Cite `source_store`, `evidence_ref`, and `graph_sha256` in your response.
