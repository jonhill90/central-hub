---
id: D-0075
title: Run portable Hermes across VPS, c1, and GKE with a scoped c1 ops lane
status: proposed
date: 2026-12-22
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0013, D-0046]
supersedes: []
superseded-by:
revisit-when: GKE moves past replicaCount 0 into an active cutover; the c1 pilot is retired after authoritative cutover to hermes-agent-live; Kubernetes RBAC gains hash-pinned pod-spec admission removing the need for wrapper-enforced manifests; or Hermes stops using local-path RWO storage on c1
---

# Run portable Hermes across VPS, c1, and GKE with a scoped c1 ops lane

## Context and Problem Statement

Hermes Agent runs authoritatively on the VPS under Docker Compose ([D-0046](0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md)) while `c1` runs an auto-synced pilot (`selfHeal: true`, `prune: false`) and GKE Autopilot keeps an offline overlay (`values-gke.yaml`). Moving Hermes safely without running two gateways, leaking credentials, or granting `cluster-admin` to agents required three concrete choices across PRs `#1289`, `#1290`, `#1296`, `#1297`, `#1298`, `#1300`, `#1301`, `#1303`, `#1304`, `#1306`, `#1309`, `#1311`, and `#1313` (promoted in [spec 0025](../specs/0025-portable-hermes-k8s-move-cutover-and-restore.md)):

1. How to move state cleanly across VPS, `c1`, and GKE without overwriting the pilot claim `hermes-agent` or causing a `WaitForFirstConsumer` Argo CD deadlock.
2. How to strip credentials and omit non-portable host caches (`installs/`, `backups/`, `*auth.json`, `.env*`, `*token*`, `*secret*`, `*.pem`, `*.key`) symmetrically on export and import.
3. How to let agents execute bounded drill, restore, and model-probe actions on `c1` without direct `secrets` access or widening `c1-read`.

## Decision Drivers

- **Zero double-run:** never run VPS and cluster gateways against the same Kanban board or chat tokens simultaneously.
- **Public-repo safety ([D-0013](0013-keep-central-hub-public.md)):** zero private addresses, secrets, tokens, or live credential names in git or portable bundles.
- **Least privilege:** keep `c1-read` read-only and grant zero `secrets` verbs or cluster-wide RBAC to the agent ops lane.
- **Reversible cutover:** one-command VPS rollback up to the Git swap (`PR-cut-2`), and Git-driven scale-down rollback afterward.
- **Portability ([STD-0006](../standards/0006-free-and-open-source-components.md)):** one shared `values-hardened.yaml` base stacked with thin `values-c1.yaml` and `values-gke.yaml` overlays.

## Considered Options

1. **Shared hardened base, fresh-claim two-PR cutover, widened symmetric stripper, and root-owned `hermes-c1-ops` wrapper.**
2. **Import directly into the pilot claim `hermes-agent` by bypassing the existing-`state.db` guard.**
3. **Widen `c1-read` with write verbs or grant agents raw `kubectl` access in namespace `hermes-agent`.**

## Decision Outcome

Proposed option: **1**.

```mermaid
flowchart LR
  VPS["VPS Hermes<br/>(authoritative until cutover)"] -->|"hermes-move-export (0700)<br/>+ age ship"| B["Encrypted move bundle<br/>(credentials & installs/backups stripped)"]
  B -->|"drill: hermes-agent-drill<br/>cutover: hermes-agent-live"| C1["c1 (values-c1.yaml)<br/>Argo CD + PR-cut-1 / PR-cut-2"]
  B -.->|"offline hold: replicaCount 0<br/>gVisor + standard-rwo"| GKE["GKE Autopilot (values-gke.yaml)<br/>WIF helm upgrade"]
  OPS["hermes-c1-ops wrapper<br/>(10 fixed actions, zero secrets verbs)"] -->|"drill/restore/probe only"| C1
```

### Rules

1. **Three-target portable layout.** `hosts/kubernetes/home/c1/apps/hermes-agent/values-hardened.yaml` serves as the shared hardened base. `values-c1.yaml` stacks on top for `c1` (omitting `replicaCount` and `persistence.existingClaim` until owner cutover PRs), while `hosts/kubernetes/gcp/gke-autopilot/hermes-agent/values-gke.yaml` holds `replicaCount: 0` with `runtimeClassName: gvisor` and `storageClass: standard-rwo`. `.github/workflows/gcp-gke-hermes.yml` adds Helm ownership metadata (`#1303`), treats `hermes-google-api-key` as optional when no Secret Manager version is enabled (`#1300`), and skips `helm --wait` only when `values-gke.yaml` keeps `replicaCount: 0` (`#1306`).
2. **Fresh-claim cutover and sleep-pod drills.** Drills run manually or via `hermes-c1-ops` on throwaway claim `hermes-agent-drill` (`25m` CPU / `512Mi` request, `prepare-hermes-home` initContainer, `activeDeadlineSeconds: 3600`, PSS `restricted`). Cutover imports into a fresh `hermes-agent-live` claim (`--create-claim`; `render_import_job.py` refuses `hermes-agent`) driven by `PR-cut-1` (`replicaCount: 0`) and `PR-cut-2` (`existingClaim: hermes-agent-live`, `replicaCount: 1`). The VPS stays authoritative until `PR-cut-2` passes live smoke and owner channel sign-in.
3. **DB-only nightly restore separation.** `restore-c1-backup-pod.yaml` (with `prepare-hermes-home` initContainer added in `#1311`) and `restore_main.py` test only the CronJob's SQLite snapshots (`state.db`, `lcm.db`, `kanban.db`, `profiles__<p>__state.db`), mounting the live claim `readOnly` and writing to throwaway `hermes-agent-restore`. It does not replace full-home VPS bundle backups.
4. **Symmetric credential stripping and cache omission.** `hermes-move-export.py` (installed root-only `0700` at `/usr/local/sbin/hermes-move-export`) and `import_main.py` omit `installs/` and `backups/` top-level trees, tolerate harmless root `.`/`./` directory entries, and strip `DROP_BASENAMES`, `DROP_SUFFIXES` (`*.pem`, `*.key`, `.env`, etc.), `DROP_PREFIXES`, `.env*`, `*token*`, `*secret*`, and `*auth.json` case-insensitively at every depth while filtering omitted entries out of `move["sqlite"]` and `move["sqlite_skipped"]` (`#1304`, `#1313`).
5. **Scoped `hermes-c1-ops` write lane.** `hosts/ansible/roles/agent_box/files/hermes-c1-ops.sh` (`#1301`) runs as `keys` against namespace `hermes-agent` only with `ServiceAccount/hermes-c1-ops` (`automountServiceAccountToken: false`), zero `secrets` verbs, zero ClusterRole/ClusterRoleBinding, and ten fixed actions (`status`, `apply-drill`, `exec-import`, `apply-restore`, `exec-restore <stamp>`, `exec-smoke`, `inference-probe`, `cleanup-drill`, `cleanup-restore`, `logs <pod>`). Flags, extra arguments, `..`, `secrets` verbs, cross-namespace targets, and live claims (`hermes-agent`, `hermes-agent-live`) are refused. `inference-probe` targets fixed open-weight `deepseek/deepseek-v4.1-flash-1214` (`#1309`) and prints only HTTP status, `model_matched`, and `latency_ms`.

### Exceptions and compensating controls (`D-0013` rule 3)

- **Kubernetes RBAC cannot hash-pin `pods: create` specs or block indirect env reads via `pods/exec`:** compensated by the root-owned `hermes-c1-ops.sh` argv gate and root-owned manifest copies installed at `/usr/local/libexec/agent-box/hermes-c1-ops-manifests/` (`0644`, protected in `box-apply-limits.txt.j2`), restricting execution to fixed manifests and sanitized probe output.
- **Descendant symlinks inside skipped `installs/` and `backups/` directories are tolerated during export:** compensated by refusing symlinks anywhere outside those skipped top-level trees, requiring descendant depth (`len(parts) >= 2`), and dropping those trees completely before packing so zero symlinks reach the portable bundle or `import_main.py`.
- **Substring matching (`.env*`, `*token*`, `*secret*`, `*auth.json`) may drop benign similarly named files:** deliberately favors zero credential leakage over arbitrary filenames; zero hits exist in tracked Hermes profiles and skills.

### Consequences

- Good: identical hardened chart base and move contract across VPS, `c1`, and GKE without touching the running pilot claim.
- Good: agents gain a bounded drill/restore/probe lane on `c1` while `c1-read` remains strictly read-only.
- Good: live drill timings remain explicitly `[not tested]` until Tracks C and D finish.
- Bad: post-`PR-cut-2` rollback requires a Git revert PR because `selfHeal: true` overrides manual `kubectl scale`.
- Bad: `hermes-c1-ops` requires syncing manifest copies through `agent_box` whenever drill or restore pods change.

### Confirmation

- `bash .github/hosts-check/tests/test_hermes_agent_k8s.sh`, `bash .github/hosts-check/tests/test_hermes_c1_ops.sh`, `python3 -I hosts/tests/test_hermes_move_export.py`, and `python3 -I hosts/tests/test_hermes_move_restore.py` pass on `main`.
- Live drill and restore timings are recorded in [move-hermes-between-hosts.md](../runbooks/move-hermes-between-hosts.md) once executed (`[not tested]` as of `2026-12-22`).

### Exit path

Standard `age`-encrypted tar bundles and Helm overlays carry zero vendor-specific lock-in. Removing `hermes-c1-ops` removes one ServiceAccount/Role/Binding and one `agent_box` wrapper while leaving `c1-read` and GitOps untouched.

## Pros and Cons of the Options

### 2. Import directly into the pilot claim `hermes-agent`

- Good: one fewer PVC name.
- Bad: violates the existing-`state.db` guard and risks clobbering pilot state during cutover.

### 3. Widen `c1-read` or grant raw `kubectl` in namespace `hermes-agent`

- Good: no custom wrapper maintenance.
- Bad: breaks read-only separation and exposes `secrets` and live-claim deletion to agent sessions.

## More Information

- Merged PRs cited: `#1289`, `#1290`, `#1296`, `#1297`, `#1298`, `#1300`, `#1301`, `#1303`, `#1304`, `#1306`, `#1309`, `#1311`, `#1313`.
- Source design: [spec 0025](../specs/0025-portable-hermes-k8s-move-cutover-and-restore.md), [move-hermes-between-hosts.md](../runbooks/move-hermes-between-hosts.md), `hosts/ansible/roles/agent_box/files/hermes-c1-ops.sh`, `hosts/ansible/roles/vps_app_host/files/hermes-move-export.py`, `hosts/kubernetes/home/c1/apps/hermes-agent/move/restore_main.py`, and `hosts/AGENT-PICKS.md` rows `282`, `283`, and `286`.
