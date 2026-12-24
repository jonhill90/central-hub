# Standards register

This register lists every standard in force: the current rule, one row per standard. A decision record in `docs/decisions/` says once why a rule was chosen and keeps that history. A standard here says what the rule is now.

The `STD-NNNN` family is registered in D-0003 rule 1. Each standard is one file in this folder, named `NNNN-slug.md`. A draft has no number and is cited as `STD-TBD` (D-0003 rule 3).

## How a standard changes

- Agents only propose. A standard becomes `active` when the owner accepts its PR by naming the PR number and its head SHA, the same way decision records are accepted (D-0001).
- Any change to an `active` standard's rule needs the owner's approval again. The change goes in the same file, and git keeps the history.
- A standard is never deleted, and its number is never reused (D-0003 rule 6). One that is no longer used becomes `deprecated` or `retired` and links to whatever replaced it.

## Status words

| Status | Meaning |
|---|---|
| `proposed` | Written by an agent. Not in force. |
| `active` | Accepted by the owner. In force. |
| `deprecated` | Still allowed, but don't use it for anything new. |
| `retired` | No longer allowed. Kept for history. |

## Fields in each standard's front matter

| Field | What it holds |
|---|---|
| `id` | `STD-NNNN`. Matches the file name number. |
| `title` | What the standard is about. The topic goes here, never in the ID (D-0003 rule 7). |
| `status` | One of the status words above. |
| `scope` | What the rule applies to. |
| `owner-system` | The system that owns it, from the 13 systems (draft v0.1). |
| `why` | The owner's yes (date and time) or the decision record behind the rule. |
| `follows` | Outside standards or published guidance the rule follows. |
| `check` | A script or review step that checks the rule, or `none yet`. |
| `accepted-evidence` | Required when `status: active`. Same shape as in decision records (D-0001, with D-0016 rule 6's fields). |

The body holds the rule itself, worded with BCP 14 key words (RFC 2119, RFC 8174), plus an example that passes.

## Register

| ID | Title | Status | Scope | Owner system |
|---|---|---|---|---|
| STD-0001 | [Names](0001-names.md) | active | the OS hostname of every VM, container and physical host, appliance VMs included, local or cloud, the DNS name of every service the platform runs, and the labels that say what each Kubernetes cluster is | 8 Platform |
| STD-0002 | [IP address plan](0002-ip-address-plan.md) | active | every private IPv4 and IPv6 range used by the home lab, VPS providers, clouds and Kubernetes clusters | 8 Platform |
| STD-0003 | [Version choice](0003-version-choice.md) | active | the version of every outside tool, package, chart or image that a runbook, code under `hosts/` or a cluster manifest installs or pins | 8 Platform |
| STD-0004 | [Code under hosts/](0004-hosts-code.md) | active | how Terraform run folders and Ansible roles, playbooks and inventories under `hosts/` are written; where they sit is D-0011 | 8 Platform |
| STD-0005 | [Tests for specs and hosts code](0005-tests.md) | active | how each acceptance criterion in a spec under `docs/specs/` names the test that proves it, and which lints and tests run on every PR that changes code under `hosts/` | 8 Platform |
| STD-0006 | [Use only free and open-source components, with no open core](0006-free-and-open-source-components.md) | active | every outside component the lab runs or its code pulls in (software, container images, charts, packages, providers, collections, GitHub Actions and downloads under `hosts/` and `.github/`), and every hosted service the lab depends on | 8 Platform |
| STD-0007 | [Reverse proxy and private HTTPS](0007-reverse-proxy-and-private-https.md) | proposed | every HTTP, HTTPS, and WebSocket service on every platform host (Kubernetes clusters, VPS hosts, inference hosts, and the agent box) | 8 Platform |
| STD-0008 | [How to write standards](0008-how-to-write-standards.md) | active | every normative standard in docs/standards/ in this repository and any repository that adopts this standard | 8 Platform |
| STD-0009 | [Repository organization and progressive disclosure](0009-repository-organization-and-progressive-disclosure.md) | active | this repository and any owned code, platform, application, dotfiles, skills, or library repository that adopts this standard | 8 Platform |
| STD-0010 | [Azure resource naming and hierarchy](0010-azure-resource-naming-and-hierarchy.md) | proposed | every Azure management group, subscription, resource group, and Azure resource provisioned under this platform and adopting Azure repositories | 8 Platform |

## Files that go with a standard

| File | Standard | What it holds |
|---|---|---|
| [`components.yaml`](components.yaml) | STD-0006 | The component register: one row per outside component, with its licence, paid edition, verdict and sources. |
| [`foss-exceptions.yaml`](foss-exceptions.yaml) | STD-0006 | The named exceptions to STD-0006. Only the owner's go, typed or a card tap that names the component, extends it (rule 5). |
