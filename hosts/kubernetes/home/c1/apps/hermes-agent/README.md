# Hermes Agent (c1) — `jyje/hermes-agent-helm` 1.33.0

Portable Hermes Agent runtime for `c1` (and, with a sibling overlay, GKE Autopilot), rendered
by the c1 root Application entry `apps.hermes-agent` in
`hosts/kubernetes/home/c1/root/values.yaml`. The entry is gated by the root value
`hermesAgentEnabled: false` with `autoSync: false` and `prune: false` until the first dry-run
diff and live smoke pass.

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

Restore drill: provision a throwaway `local-path` PVC, copy one snapshot directory into its
`hermes-home/` owned `10000:10000` mode `0700`, start a one-shot PSS-`restricted` Job with
the same pinned image, run `PRAGMA integrity_check` on each database, then `hermes sessions
list` and `hermes doctor`. Record the measured RTO and delete the throwaway PVC.

## Exit path

Flip `terminal.backend` between `local` and `ssh`, or change `externalSecret.secretStoreRef`
to another store; the PVC holds ordinary SQLite files on ext4 and moves to any
block-backed RWO volume. No GKE-only or vendor object is referenced.
