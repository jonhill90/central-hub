---
id: D-0075
title: Relax agent-invented D-0046 VPS friction rules while keeping container, auth and least-privilege hygiene
status: proposed
date: 2026-12-13
decision-makers: [owner]
proposed-by: hermes-agent
consulted: []
waits-on: [D-0046]
supersedes: []
superseded-by:
revisit-when: a public VPS app shares a container or network with an internal admin UI; an agent session regains root SSH on the VPS; or a VPS service exposes an unauthenticated write surface
---

# Relax agent-invented D-0046 VPS friction rules while keeping container, auth and least-privilege hygiene

## Context and Problem Statement

D-0046 states on line 67: *"Every rule below is an agent pick unless it cites the owner."* An audit on 2026-12-13 separated rules the owner asked for and standard container/host hygiene from agent-invented restrictions that block intended workflows:

- **Public VPS apps blocked (Rule 3 & 15):** The blanket "no public listeners / fail apply if any port other than 22 listens publicly" rule prevents hosting opt-in public apps on the VPS.
- **VPS-to-lab friction (Rule 3 & Not decided):** Default-off empty tfvars and one-off `/32` port-pinning conflict with the owner's 2026-11-14 ask for the VPS as part of the lab's Tailnet/WireGuard network.
- **Operational gates with no owner ask (Rules 7, 8, 9, 12, 17):** Blocking provider keys on unbuilt OpenBao UI, Rule 8 conflicting with the owner's 2026-12-08 OAuth egress call, permanently locking OpenClaw tools after the Docker cutover, mandatory double dev-VM rehearsals, and 30-minute memory polling gates.

## Decision Drivers

- **Keep real security hygiene:** Per-app Linux UIDs, dropped capabilities, `no-new-privileges`, no Docker socket, no root SSH for agent sessions, authenticated Paperclip, and tailnet-only admin UIs.
- **Remove unrequested friction:** Allow opt-in public apps behind Caddy, scoped VPS-to-lab Tailnet reach, and direct provider/tool iteration without unrequested multi-step gates.
- **Preserve clear ownership:** Owner approval still applies at the A1 boundary (secrets, prod deletes/teardowns, firewall/tailnet/DNS applies, new paid accounts).

## Considered Options

1. **Relax the agent-invented friction rules in D-0046** while preserving all container, authentication, and least-privilege boundaries.
2. **Keep D-0046 unchanged** and continue working around blanket public-drop, lab-blindness, and rehearsal gates.

## Decision Outcome

Proposed option: **1**.

1. **Split public vs. private ingress in Caddy (Rule 3 & 15):** Keep internal/admin apps (OmniRoute, Paperclip, OpenClaw/Hermes control UIs) tailnet-only (`100.64.0.0/10`), but replace the blanket public-drop / "no port other than 22" failure with an explicit opt-in public-app route allowlist on Caddy `80/443`.
2. **Scoped VPS-to-lab Tailnet reach (Rule 3):** Allow `tag:vps` to reach scoped `c1` and home-lab services over Tailnet/WireGuard without one-off `/32` tfvars gymnastics for every port, while keeping no root SSH and no raw management-plane exposure unless explicitly scoped.
3. **Drop agent-invented operational gates (Rules 7, 8, 9, 12, 17):**
   - Remove the prod-OpenBao key-intake blocker for OmniRoute provider keys.
   - Reconcile Rule 8 and Rule 14 with the owner's 2026-12-08 OAuth egress decision.
   - Replace the indefinitely-broken Podman-era OpenClaw tool lock (Rule 9) with standard container/network least-privilege checks.
   - Downgrade double dev-VM rehearsals (Rule 12) and 30-minute memory polling gates (Rule 17) from hard blockers to optional best practices.
