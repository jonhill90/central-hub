---
id: SPEC-0028
kind: spec
title: Streamline agent-box applies, wire shared-brain Split DNS, and guard tailnet SSH users
status: proposed
created: 2026-12-26
updated: 2026-12-26
supersedes: []
superseded-by:
---

# Spec 0028: Streamline agent-box applies, wire shared-brain Split DNS, and guard tailnet SSH users

## Context

Wave 22–28 merged four closely related platform reliability and security changes across the agent box, OPNsense/Tailscale Split DNS, and the shared-brain Qdrant integration:

- `#1363` (`f643a9e5`): removed obsolete confirmation-ID and double-digest ceremonies from `box-apply.py` and `tailnet-policy.sh` while retaining fail-closed diff and CI guards.
- `#1364` (`fa41ace5`): wired `memory.<zone>` Split DNS, OPNsense host override, and the `hub-mcp` bridge switch.
- `#1366` (`c0ee877a`): fixed `0700` umask permissions on `gh`/`gcloud` credential trees and enabled `github-app-token.py`.
- `#1368` (`1a40c5a1`): added a fail-closed SSH-user drop guard in `tailnet-policy.sh` and `policy_sections.py`, plus shared Qdrant collection bootstrapping in `vps-apply.py`.

This spec aligns those merged changes with [D-0080](../decisions/0080-streamline-box-apply-wire-memory-split-dns-and-guard-tailnet-ssh-users.md) and the `D-0005` 6+2 pillars.

## Approach

- **Ceremony-free `box-apply` (`#1363`):** Replace redundant manual confirmation ceremonies in `hosts/ansible/roles/agent_box/files/box-apply.py` and `tailnet-policy.sh` with direct Git CI and fail-closed diff/policy verification, reducing operational friction while keeping scoped RBAC intact.
- **Shared-brain `memory.<zone>` Split DNS (`#1364`):** Configure private OPNsense Unbound DNS override (`hosts/ansible/roles/opnsense_lab/tasks/dns.yml`) and Tailscale Split DNS (`hosts/terraform/home/tailnet/variables.tf`) for `memory.<zone>` alongside the `hub-mcp` bridge switch in `hosts/kubernetes/home/c1/root/values.yaml`. Zero public DNS A records are created (`D-0013`).
- **Agent-box `0700` umask and GitHub App tokens (`#1366`):** Ensure `gh` and `gcloud` directories created by `hosts/ansible/roles/agent_box/tasks/main.yml` enforce `0700` permissions and enable `github-app-token.py` for short-lived scoped tokens.
- **Tailnet SSH-user drop guard and Qdrant bootstrap (`#1368`):** Guard `hosts/ansible/roles/agent_box/files/tailnet-policy.sh` and `hosts/terraform/home/tailnet-policy/policy_sections.py` to fail closed if a policy update would unexpectedly drop required agent-box SSH users, and bootstrap the shared Qdrant collection cleanly via `hosts/ansible/roles/vps_app_host/files/vps-apply.py`.

## Acceptance criteria

- [ ] `bash .github/hosts-check/tests/test_box_apply.sh` exits `0`.
- [ ] `bash .github/hosts-check/tests/test_tailnet_policy_ledger.sh && bash .github/hosts-check/tests/test_tailnet_policy_ssh_guard.sh` exits `0`.
- [ ] `bash .github/hosts-check/tests/test_opnsense_short_app_names.sh` exits `0`.
- [ ] `python3 -I hosts/tests/test_github_app_token.py && bash .github/hosts-check/tests/test_vps_apply.sh` exits `0`.
- [ ] `.github/docs-check/run.sh front-matter` and `.github/docs-check/run.sh guards` exit `0`.

## Out of scope

- Modifying `box-apply.py`, `tailnet-policy.sh`, `vps-apply.py`, or any Ansible/Terraform files in this docs-only spec.
- Exposing `memory.<zone>` or any private service via public DNS records.
- Weakening RBAC, OAuth, or SSH-user drop guards.
