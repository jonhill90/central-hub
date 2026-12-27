---
id: D-0086
title: Streamline box-apply, wire memory Split DNS, and guard tailnet SSH users
status: accepted
date: 2026-12-26
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0013, D-0043, D-0046]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-12-26T09:13:49Z
  approved-commit: b48d5eabdbe35f824abd76cdf1ae9079620d7f3e
  approval-ref: "owner approval directive at 2026-12-26T09:13:49Z"
  approval-names: "accepts D-0086 (together with D-0084 and D-0085) from proposed"
  check: "verified offline against .github/docs-check/check_docs.py and .github/docs-check/check_adr_guards.py"
  merged: "cf793d83 docs(adr): accept D-0084 through D-0086 (W31-S1b) (#1376)"
revisit-when: tailnet policy moves from Tailscale to Headscale, memory.<zone> relocates off the VPS host, or GitHub App token rotation replaces github-app-token.py
---

# Streamline box-apply, wire memory Split DNS, and guard tailnet SSH users

## Context and Problem Statement

Four Wave 22–28 PRs hardened and streamlined day-to-day agent-box, Split DNS, and shared-brain operations:

- `#1363` (`f643a9e5`): removed obsolete confirmation-ID and double-digest ceremonies from `box-apply.py` and `tailnet-policy.sh`.
- `#1364` (`fa41ace5`): wired `memory.<zone>` Split DNS, OPNsense Unbound override, and the `hub-mcp` bridge switch.
- `#1366` (`c0ee877a`): fixed `0700` umask permissions on `gh`/`gcloud` trees and enabled `github-app-token.py`.
- `#1368` (`1a40c5a1`): added a fail-closed SSH-user drop guard in `tailnet-policy.sh` and `policy_sections.py`, plus shared Qdrant collection bootstrapping in `vps-apply.py`.

## Decision Drivers

- **Security:** enforce `0700` on credential directories, prevent accidental SSH-user lockouts in tailnet policy updates, and keep `memory.<zone>` strictly private (zero public DNS A records per [D-0013](0013-keep-central-hub-public.md)).
- **Operational Excellence & Reliability:** eliminate redundant human-ceremony bottlenecks in `box-apply.py` while keeping Git CI, scoped RBAC, and fail-closed guards active.
- **Cost Optimization & Performance Efficiency:** `$0` extra tooling using existing OPNsense Unbound, Tailscale Split DNS, and local scripts (`STD-0006`).
- **Sustainability, Replaceability & Understandability:** small declarative configs and stdlib Python helpers with direct rollback via Git revert or Headscale migration ([D-0043](0043-keep-tailscale-as-a-swappable-stopgap-for-reaching-the-lab.md)).

## Considered Options

1. **Streamlined `box-apply`, private `memory.<zone>` Split DNS, `0700` credential trees with `github-app-token.py`, and fail-closed tailnet SSH-user drop guard.**
2. **Retain manual confirmation-ID and double-digest ceremonies and skip automated SSH-user drop checks.**

## Decision Outcome

Proposed option: **1**.

### Rules

1. **Ceremony-free `box-apply` (`#1363`).** Rely on scoped per-agent RBAC, Git CI, and fail-closed diff/policy checks instead of obsolete confirmation-ID and double-digest ceremonies.
2. **Private `memory.<zone>` Split DNS (`#1364`).** Resolve `memory.<zone>` exclusively via OPNsense Unbound override and Tailscale Split DNS with zero public A records.
3. **Credential hygiene (`#1366`).** Enforce `0700` umask on `gh` and `gcloud` directories in `agent_box` and enable `github-app-token.py` for short-lived tokens.
4. **SSH-user drop guard & Qdrant bootstrap (`#1368`).** Fail closed in `tailnet-policy.sh` and `policy_sections.py` if a policy edit would drop required agent-box SSH users; bootstrap the shared Qdrant collection idempotently in `vps-apply.py`.

### Consequences

- Good: reduces unnecessary manual friction while strengthening credential permissions, private DNS hygiene, and tailnet SSH safety.
- Good: maintains `$0` strict-FOSS alignment and clean rollback via Git.
- Bad: an intentional removal of an agent-box SSH user requires an operator to set `TAILNET_POLICY_ALLOW_SSH_USER_DROP=1` in `tailnet-policy.sh`'s environment. Normal session and runner sudo rules cannot pass this override.

### Confirmation

- `test_box_apply.sh`, `test_tailnet_policy_ledger.sh`, `test_tailnet_policy_ssh_guard.sh`, `test_opnsense_short_app_names.sh`, `test_github_app_token.py`, and `test_vps_apply.sh` pass on `main`.

### Exit path

Revert the corresponding PR(s) in `central-hub` to restore prior `box-apply`, DNS override, or policy-guard behavior; replace Tailscale Split DNS with Headscale ([D-0043](0043-keep-tailscale-as-a-swappable-stopgap-for-reaching-the-lab.md)) if migrating off Tailscale.

## Pros and Cons of the Options

### 2. Retain manual ceremonies and omit SSH-user drop guard

- Good: no guard updates needed when removing users.
- Bad: slows routine CI-green applies with ceremony and leaves tailnet policy vulnerable to accidental agent-box SSH lockout.

## More Information

- Merged PRs cited: `#1363` (`f643a9e5`), `#1364` (`fa41ace5`), `#1366` (`c0ee877a`), `#1368` (`1a40c5a1`).
- Spec: [SPEC-0028](../specs/0028-box-apply-memory-split-dns-and-tailnet-ssh-guard.md).
