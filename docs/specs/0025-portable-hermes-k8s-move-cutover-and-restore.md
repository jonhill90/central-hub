---
id: SPEC-0025
kind: spec
title: Move portable Hermes across VPS, c1, and GKE with scoped c1 cutover and nightly restore drill
status: proposed
created: 2026-12-22
updated: 2026-12-22
supersedes: []
superseded-by:
---

# Move portable Hermes across VPS, c1, and GKE with scoped c1 cutover and nightly restore drill

## What and why

This spec promotes the amended Hermes move, cutover, and c1 nightly restore design (`t_3f05b157#110`) into the repository specification register alongside the already-merged implementation PRs (`#1289`, `#1290`, `#1296`, `#1297`, `#1298`, `#1300`, `#1301`, `#1303`, `#1304`, `#1306`, `#1309`, `#1311`, `#1313`). It serves the PRD's portability and recovery goals and keeps [D-0046](../decisions/0046-run-omniroute-openclaw-hermes-agent-and-paperclip-on-the-vps-in-docker-compose-behind-a-tailnet-only-caddy.md) aligned with the active c1 pilot, which auto-syncs with `selfHeal: true` and `prune: false`.

Live drill and restore timings (`rto_seconds`, `restore_rto_seconds`) are `[not tested]` in this spec until the live drills complete and receipts are recorded.

1. **Throwaway-PVC drill via sleep pod.** On c1, the import drill runs via the committed Pod Security Standards (`restricted`) sleep pod `hermes-move-import` on throwaway claim `hermes-agent-drill` (`10Gi` `local-path`), never as an Argo CD `Application` or `extraResources` entry. Because `import_main.py --extract -` reads the decrypted `age` bundle from stdin and Argo CD `selfHeal: true` would recreate deleted drill pods or risk a `WaitForFirstConsumer` sync deadlock, the pod is applied directly and cleaned up after verification. Pod requests are `25m` CPU and `512Mi` memory (limits `1` CPU and `1Gi`) with `activeDeadlineSeconds: 3600`, `sleep 1800`, and an initContainer `prepare-hermes-home` that creates `/mnt/data/hermes-home` (`0700`) as UID `10000`. Combined c1 worker requests stay within budget (`100m` pilot + `100m` backup CronJob + `25m` drill = `225m <= 230m`).
2. **Cutover via fresh claim `hermes-agent-live` and two Git PRs.** `import_main.py` refuses `--extract` whenever `home/state.db` already exists, so the pilot claim `hermes-agent` is never the import target. Cutover stays driven by two owner-merged Git PRs editing `hosts/kubernetes/home/c1/apps/hermes-agent/values-c1.yaml`:
   - `PR-cut-1` sets `replicaCount: 0` so Argo CD holds the pilot at zero while the VPS gateway stays authoritative.
   - Only after the VPS `hermes` container is stopped (`docker stop hermes`), backed up, exported, and shipped, the cutover manifest is rendered with `render_import_job.py --target c1 --claim hermes-agent-live --create-claim` (the renderer hard-refuses `--claim hermes-agent`), imported, and verified with `--role cutover`.
   - After deleting the import pod (keeping `hermes-agent-live`), `PR-cut-2` sets `persistence.existingClaim: hermes-agent-live` and `replicaCount: 1` (plus pointing the backup CronJob and restore path at the live claim per [move-hermes-between-hosts.md](../runbooks/move-hermes-between-hosts.md)). Argo CD's `Recreate` strategy starts exactly one gateway on the imported claim.
3. **Slice 4 hold semantics.** `values-c1.yaml` carries neither `replicaCount: 0` nor premature `persistence.existingClaim` before cutover, because merging either early would stop the live pilot or deadlock Argo CD on `WaitForFirstConsumer`. `hosts/kubernetes/gcp/gke-autopilot/hermes-agent/values-gke.yaml` holds `replicaCount: 0` until a GKE import completes; `.github/workflows/gcp-gke-hermes.yml` adds Helm ownership metadata (`#1303`), treats `hermes-google-api-key` as optional when no Secret Manager version is enabled (`#1300`), and skips `helm --wait` only when `values-gke.yaml` holds `replicaCount: 0` (`#1306`).
4. **c1 nightly DB-only restore drill.** The 03:15 UTC backup CronJob snapshots only SQLite files (`state.db`, `lcm.db`, `kanban.db`, `profiles__<p>__state.db`) under `backups/<UTC stamp>/`. It does not back up `config.yaml`, `SOUL.md`, skills, or `profiles/*/lcm.db`, so it is not a full-host restore. `hosts/kubernetes/home/c1/apps/hermes-agent/move/restore-c1-backup-pod.yaml` mounts the live source claim `readOnly` at `/opt/source`, a fresh throwaway claim `hermes-agent-restore` at `/opt/data` (with `prepare-hermes-home` initContainer added in `#1311`), and the chart ConfigMap at `/opt/seed`. `restore_main.py` unflattens `profiles__<p>__state.db`, rejects symlinks/`..`/unknown names/existing `state.db`, checks `PRAGMA integrity_check`, seeds `config.yaml` only if absent, and runs `hermes sessions list` and `hermes doctor`.
5. **Widened export and import secret-stripper.** `hermes-move-export.py` and `import_main.py` strip credentials at every path depth and omit non-portable host caches (`#1304`, `#1313`):
   - Top-level `installs/` and `backups/` directories are omitted before packing (descendant symlinks are tolerated only inside those skipped trees and never reach the bundle).
   - Harmless root `.` and `./` directory entries emitted by `tar -C dir .` are ignored cleanly.
   - Case-insensitive segment rules omit `DROP_BASENAMES`, `DROP_SUFFIXES` (including `*.pem`, `*.key`, `.env`, `.p12`, `.pfx`, `.jks`, `.age`, `.kubeconfig`), `DROP_PREFIXES` (`id_rsa*`, `id_ed25519*`, `id_ecdsa*`), `.env*`, `*token*`, `*secret*`, and `*auth.json`, filtering omitted paths out of `move["sqlite"]` and `move["sqlite_skipped"]`.
   - `vps_app_host` installs `/usr/local/sbin/hermes-move-export` and `/usr/local/sbin/hermes-move-ship` root-only (`0700`).
6. **Scoped `hermes-c1-ops` write lane.** To run bounded drills, restore checks, and probes without granting `cluster-admin` or widening `c1-read`, `agent_box` installs root-owned `hermes-c1-ops.sh` (`#1301`) running as `keys` with namespace-scoped `ServiceAccount/hermes-c1-ops` (`automountServiceAccountToken: false`, zero `secrets` verbs, zero ClusterRole/ClusterRoleBinding). The wrapper allows ten fixed actions (`status`, `apply-drill`, `exec-import`, `apply-restore`, `exec-restore <stamp>`, `exec-smoke`, `inference-probe`, `cleanup-drill`, `cleanup-restore`, `logs <pod>`), refuses flags, extra args, `..`, `secrets` verbs, cross-namespace targets, and live claims `hermes-agent`/`hermes-agent-live`, installs root-owned manifest copies under `/usr/local/libexec/agent-box/hermes-c1-ops-manifests/`, and pins `inference-probe` to `deepseek/deepseek-v4.1-flash-1214` (`#1309`), emitting only status, `model_matched`, and `latency_ms`.

### Double-run protection

| Window | VPS `hermes` | Cluster gateway | Guarantee |
| --- | --- | --- | --- |
| Drill | Running, authoritative | None (sleep pod only; `--role smoke` sets dispatch false) | No cluster gateway runs and chat credentials are stripped on export and import |
| `PR-cut-1` through import | Stopped after backup step | `replicas: 0`; import pod sleeps | Git holds replicas at `0` under `selfHeal: true`; no VPS or cluster gateway runs |
| `PR-cut-2` live smoke | Stopped | One `Recreate` pod (`--role cutover` dispatch true) | VPS stays down; owner signs in and tests one real channel during live smoke before declaring the target authoritative |
| Post-authoritative | Stopped | Cluster authoritative | Rollback PR returns replicas to `0` before `docker start hermes` |

## Out of scope

- Fabricating or backfilling live `rto_seconds` or `restore_rto_seconds` before the live drills complete (`[not tested]`).
- Moving Paperclip, OpenClaw, or OmniRoute off the VPS, or modifying `SOUL.md` files.
- Turning GKE `replicaCount` above `0` or adding GCS backup CronJobs on GKE in this spec.
- Editing `docs/architecture.md`, `docs/PRD.md`, or root `README.md` before Tracks C/D/F/G close.

## Acceptance criteria

### Automated

- [ ] `bash .github/hosts-check/tests/test_hermes_agent_k8s.sh`: exits `0` (`values-c1.yaml` holds neither `replicaCount` nor `persistence.existingClaim`, `values-gke.yaml` holds `replicaCount: 0`, CPU budget holds, restore manifest mounts source read-only, runbook order matches).
- [ ] `python3 -I hosts/tests/test_hermes_move_export.py`: exits `0` (renderer resources, initContainer, `--create-claim`, pilot-claim refusal, widened secret-stripper, `installs/` and `backups/` omission, root `.` entry, `*auth.json` stripping).
- [ ] `python3 -I hosts/tests/test_hermes_move_restore.py`: exits `0` (unflatten names, refuse `..`/symlink/corrupt DB/existing `state.db`, emit `restore_rto_seconds`, restore manifest invariants).
- [ ] `bash .github/hosts-check/tests/test_hermes_c1_ops.sh`: exits `0` (wrapper argv guard, ten actions only, live-claim refusal, root-owned manifests, `deepseek/deepseek-v4.1-flash-1214` probe).
- [ ] `.github/docs-check/run.sh`: exits `0` on front matter, index, links, markdown, words, and ADR guards.

### Manual (what the owner checks)

- [ ] Throwaway import drill on `hermes-agent-drill` prints `hermes-move-import: rto_seconds=<int>` and `hermes-move-import: pass`, then drill pod and claim are cleaned up (`[not tested]`).
- [ ] Nightly 03:15 UTC backup Job completes cleanly and `restore-c1-backup-pod.yaml` against that UTC stamp prints `hermes-c1-restore: restore_rto_seconds=<int>` and `hermes-c1-restore: pass`, then restore pod and claim are cleaned up (`[not tested]`).
- [ ] Cutover executes `PR-cut-1`, VPS stop/backup/export/ship, import into `hermes-agent-live`, `PR-cut-2`, live smoke, and owner sign-in before declaring the target authoritative (`[not tested]`).

## Points to (read when)

- [move-hermes-between-hosts.md](../runbooks/move-hermes-between-hosts.md): read before running any drill, cutover PR, rollback, or nightly restore drill.
- [D-0075](../decisions/0075-run-portable-hermes-across-vps-c1-and-gke-with-scoped-c1-ops-lane.md): read when changing Hermes placement, move boundaries, or `hermes-c1-ops` scope.
- [D-0074](../decisions/0074-read-central-hub-app-specs-done-status-as-built-not-live-on-c1.md): read when interpreting built/merged status versus live proof.

## Decision log

- 2026-12-22: Promoted amended design `t_3f05b157#110` and merged PRs `#1289`–`#1313` into `status: proposed` spec `0025` (status stays `proposed` pending formal owner-approval evidence per `spec.schema.json`). Live drill timings remain `[not tested]` until Tracks C and D finish.
