---
name: capability-prober
description: ASK-25 Grounded Capability Registry pointer — always load the synced read-only capability index (references/capability_index.md) or full JSON registry (references/capability_registry.json) via skill_view before answering whether a model, MCP, skill, tool, hook, guardrail, harness, graph, or loop has been tested, passed STD-0006, or passed OPS-03 quarantine.
---

# Grounded Capability Registry & Prober (`ASK-25`)

Because `bubblewrap` intentionally masks `HERMES_HOME` (`/opt/data`) from `read_file` and `terminal` (`HERMES_HOME_ENTRIES=0`), the host syncs the read-only capability registry directly into this skill's `references/` directory so you can verify capabilities without unmasking `HERMES_HOME` or touching any secrets.

## Mandatory Grounded Lookup Workflow

1. **Read the complete synced capability index first via `skill_view`:**

   ```text
   skill_view(name="capability-prober", file_path="references/capability_index.md")
   ```

2. **For deep per-entry metrics, sharp edges, or SHA-256 probe receipts**, inspect the full JSON registry via `skill_view`:

   ```text
   skill_view(name="capability-prober", file_path="references/capability_registry.json")
   ```

3. **Honest Abstention Contract (Zero Fabrication):**

   - If a model, repo, MCP, skill, or tool is listed with `VERIFIED_CHAMPION`, `VERIFIED_LIVE`, `CANDIDATE_FOSS_VERIFIED`, or `CANDIDATE_FOSS_CONDITIONAL`, cite its exact status, license, and measured metrics tagged `[measured live]`.
   - If listed as `REJECT_STD0006`, explicitly report `REJECT_STD0006` and its non-OSI license reason (do not recommend adopting into core).
   - If listed as `CANDIDATE_QUARANTINE_BLOCK` (`QUARANTINE_BLOCK`), explicitly report the `OPS-03` quarantine block and rule IDs.
   - If a primitive is **NOT** in the synced registry, you **MUST** abstain honestly as `[not tested]` (`STATUS: NOT_TESTED`) and state that an operator can run `capability-prober probe <owner/repo>` on the host to evaluate it live. Never guess or fabricate benchmark scores.

## Host Operator CLI Reference (Outside Container)

On the VPS host, `/usr/local/bin/capability-prober` reads `/srv/capability-registry/capability_registry.json` and invokes `/usr/local/bin/skill-supply-chain-quarantine.py` (fail-closed `OPS-03`):

```bash
capability-prober calibrate
capability-prober list
capability-prober query "<capability or question>"
capability-prober probe <owner/repo> --no-persist
```

## Hard Boundaries

- Never ask to unmask `/opt/data` or disable `HERMES_HOME_ENTRIES=0`.
- Never fabricate metrics for primitives absent from `references/capability_index.md` / `references/capability_registry.json`.
- Never read or print secrets, tokens, or private keys.
