# Hermes Agent (c1) — `jyje/hermes-agent-helm` 1.33.0

The c1 root Application registers `apps.hermes-agent`
(`hosts/kubernetes/home/c1/root/values.yaml`). `hermesAgentEnabled` is true, so
the child Application is rendered. `autoSync` is true and `prune` is false, so
the rendered sync policy has an `automated` block (`selfHeal: true`,
`prune: false`). Argo CD creates the `hermes-agent` namespace, the pod, the
nightly SQLite backup CronJob and the ExternalSecret by itself; no human sync
is needed. Prune stays off because the pilot is a drill, so nothing is deleted
until its cycles have run clean.

The first evidence is Argo's own render-and-diff on that Application (its sync
status and any ComparisonError, readable with hub-mcp `c1_read`). That receipt
is not a server-side admission dry-run.

One owner-only prerequisite is now met: the OpenBao entry at `c1/hermes-agent`
holds `OPENROUTER_API_KEY`, the provider key, so the ExternalSecret has its
value. This repository does not hold the value.

## Files

- `values-hardened.yaml` — shared base (also used by
  `hosts/kubernetes/gcp/gke-autopilot/hermes-agent/values-gke.yaml`): PSS `restricted`
  pod, UID/GID/fsGroup `10000`, `readOnlyRootFilesystem: true`, memory `emptyDir`s for
  `/run` (`16Mi`) and `/tmp` (`64Mi`), `subPath: hermes-home`, `blockPrivateEgress: true`,
  `terminal.backend: local` with `ssh_sync_files: false`.
- `values-c1.yaml` — `local-path` `10Gi` PVC, `ClusterSecretStore/openbao` ExternalSecret
  (`c1/hermes-agent`), PSS `restricted` Namespace, and the nightly
  `hermes-agent-sqlite-backup` CronJob.
- `../secret-store/values.yaml` — `hermes-agent` listed in `openbao.namespaces` so the store's
  conditions allow the ExternalSecret.

## Pinned supply chain

- Chart: `oci://ghcr.io/jyje/hermes-agent-helm/hermes-agent` version `1.33.0`, OCI manifest
  digest `sha256:9caa3e5ead9945db4bba799dd5929c25738fbf55e46c305f8c503e0f0919e66b`
  (resolved from the registry on 2026-12-19; chart config blob declares `version: 1.33.0`,
  `appVersion: v1.0.2`, MIT).
- Image: `docker.io/nousresearch/hermes-agent:v1.0.7@sha256:23c880e74ba785f7a6a39455a712bf2a1d4c798d63aa29034919a1464383c68f`
  (multi-arch manifest digest resolved from the registry on 2026-12-19; amd64 and arm64
  children are recorded in `values-hardened.yaml`).

## SQLite backup and restore contract

The CronJob runs at `03:15 UTC` (before the node `restic` window) as UID/GID `10000`,
co-scheduled on the same node as the hermes-agent pod (`podAffinity` on
`kubernetes.io/hostname`) so the local-path RWO PVC never multi-attaches. It uses the same
pinned image, reads the PVC at `/opt/data` (`subPath: hermes-home`), runs SQLite's online
`.backup` into `/opt/data/backups/<UTC stamp>/` (inside the restic-backed volume), verifies
`PRAGMA integrity_check` = `ok` on every snapshot, and keeps the seven newest snapshots.

Restore drill (replaces the old copy-into-a-Job procedure): apply the committed
`move/restore-c1-backup-pod.yaml` by hand (`kubectl apply -f ...`), wait for Pod
`hermes-restore-drill`, and run
`python3 -I /opt/move/restore_main.py --source /opt/source/backups/<stamp> --home /opt/data`
inside it. That committed manifest is the default render of `move/render_restore_pod.py`
(source claim `hermes-agent`); after PR-cut-2 points the Deployment at
`hermes-agent-live`, render it with `move/render_restore_pod.py --source-claim
hermes-agent-live` so the drill reads the claim that is live. The pod mounts the source
claim at `/opt/source` (`subPath: hermes-home`, read-only), the throwaway claim `hermes-agent-restore` at `/opt/data`, the
chart ConfigMap `hermes-agent-config` at `/opt/seed` read-only, sleeps `1800`, has
`activeDeadlineSeconds: 3600`, requests 25m CPU, and is co-scheduled on the hermes-agent
pod's node by `podAffinity` on `kubernetes.io/hostname`. The script copies only the
accepted DB shapes (`state.db`, `lcm.db`, `kanban.db`, `profiles__<p>__state.db`),
unflattens profile databases to `profiles/<p>/state.db`, runs `PRAGMA integrity_check`,
seeds `config.yaml` from the chart ConfigMap only if absent, then runs `hermes sessions
list` and `hermes doctor`, prints the `hermes-c1-restore:` lines including
`restore_rto_seconds=<integer>`, and never prints paths or contents. Record the measured
RTO, then delete the pod and the `hermes-agent-restore` PVC. The nightly backup is
DB-only: it does not hold `config.yaml`, `SOUL.md`, skills or `profiles/*/lcm.db`, so this
drill is not a full-host restore.

## Move, drill and cutover

The move procedure is the runbook
[move-hermes-between-hosts.md](../../../../../../docs/runbooks/move-hermes-between-hosts.md).
The import drill is owner-run, not Argo: `move/import-pod-c1-drill.yaml` is not in
`extraResources`, so an owner applies and deletes it with `kubectl` and `selfHeal` does
not recreate it. The pilot claim `hermes-agent` is never the import target (it already
holds the pilot-created `state.db`; the extractor refuses a non-empty home); the cutover
imports into the fresh claim `hermes-agent-live`, and the two cutover PRs live in the
runbook. PR-cut-2 changes the backup CronJob's `claimName` to `hermes-agent-live` in the
same commit as `persistence.existingClaim`, and the revert-PR rollback restores both, so
the nightly backup and the restore drill follow whichever claim is live.

## Exit path

Flip `terminal.backend` between `local` and `ssh`, or change `externalSecret.secretStoreRef`
to another store; the PVC holds ordinary SQLite files on ext4 and moves to any
block-backed RWO volume. No GKE-only or vendor object is referenced.
