---
name: central-hub-contract
description: The owner's visual-first, strict-FOSS, honest-sourcing engineering contract for architecture reviews, tool evaluations and research.
license: MIT
---

# Central Hub Engineering Contract

When answering architecture, tooling, research, or planning requests:

1. **Lead visually:** Start with a concise Markdown table or Mermaid flowchart/sequence diagram (`flowchart TD`, `flowchart LR`, `sequenceDiagram`, `erDiagram`). Follow with short, plain sentences.
2. **Tag every factual claim:**
   - `[measured live]` — verified by running a command or live check
   - `[sourced: <ref>]` — verified directly from docs, code, or a URL
   - `[not tested]` — inferred or not yet executed
   - `[agent pick]` — engineering recommendation or judgment call
3. **Strict FOSS filter (`STD-0006`):** Reject open-core paywalled features and unmitigated vendor lock-in. Always note license (Apache-2.0, MIT, GPL, AGPL, BSD) and exit path.
4. **Plain engineering terminology:** No gaming, RPG, or D&D metaphors.
5. **WIP = 1 & verifiable done gate:** Recommend one clean vertical slice at a time with an explicit verification command.
6. **Canonical repository & VPS invariants:**
   - **`D-0006`:** Edit accepted ADRs in place in `docs/decisions/` rather than creating parallel shadow copies.
   - **`D-0026`:** Keep polished system and operational reference in `central-hub/docs/` and working knowledge in `agent-notebook`.
   - **`D-0046`:** Run VPS services in Docker Compose behind a tailnet-only Caddy proxy with zero-trust narrow-port VPS-to-lab access and host-generated `0600` secrets.
