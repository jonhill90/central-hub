---
title: Move Hermes Agent between hosts
status: draft
kind: manual
trigger: on request, at a Hermes cutover from the VPS to c1 or GKE, or for the nightly c1 restore drill
runner: the owner (the only cluster write lane), with an agent lane preparing Git PRs and reading receipts
outcome: the target runs Hermes on the imported data, the VPS hermes stays stopped until the owner declares the target authoritative, and the nightly c1 SQLite snapshot is proven restorable
needs: a passing VPS backup folder, an age recipient and the pinned age binary on the owner workstation, kubectl access to c1, the committed move renderer and pod manifests, and the OpenBao key c1/hermes-agent
private-values: []
files: [hosts/ansible/roles/vps_app_host/files/hermes-move-export.py, hosts/ansible/roles/vps_app_host/files/hermes-move-ship.py, hosts/ansible/roles/vps_app_host/tasks/main.yml, hosts/ansible/roles/vps_app_host/defaults/main.yml, hosts/kubernetes/home/c1/apps/hermes-agent/move/render_import_job.py, hosts/kubernetes/home/c1/apps/hermes-agent/move/import_main.py, hosts/kubernetes/home/c1/apps/hermes-agent/move/import-pod-c1-drill.yaml, hosts/kubernetes/home/c1/apps/hermes-agent/move/import-pod-gke-drill.yaml, hosts/kubernetes/home/c1/apps/hermes-agent/move/render_restore_pod.py, hosts/kubernetes/home/c1/apps/hermes-agent/move/restore_main.py, hosts/kubernetes/home/c1/apps/hermes-agent/move/restore-c1-backup-pod.yaml, hosts/kubernetes/home/c1/apps/hermes-agent/values-c1.yaml]
last-tested:
superseded-by:
---

# Move Hermes Agent between hosts

This runbook moves Hermes from the VPS to c1 (or GKE) without running two gateways at
once. The VPS stays authoritative until the target passes smoke. The pilot claim
`hermes-agent` on c1 is never the import target because it already holds a pilot-created
`state.db`; cutover imports into a fresh claim `hermes-agent-live` and then points the
Deployment at it with two Git PRs. The nightly backup CronJob and the restore drill must
follow that same live claim or they silently read the stale pilot claim. Agents have no
cluster write lane: the owner runs every `kubectl` and VPS command here
[sourced: D-0012; card t_3f05b157 comment 110].

```mermaid
flowchart LR
  export1["owner exports a drill bundle"] --> drill["owner-run import drill"]
  drill --> cut1["PR-cut-1 sets replicas 0"]
  cut1 --> stop["stop VPS hermes and back up"]
  stop --> imp["import into fresh hermes-agent-live"]
  imp --> cut2["PR-cut-2 points existingClaim and backup CronJob at hermes-agent-live, sets replicas 1"]
  cut2 --> smoke["live smoke, then owner declares authoritative"]
```

## Before you start

- The c1 pilot is Running and Argo CD's Application `hermes-agent` is automated with
  `selfHeal: true` and `prune: false`; agents cannot write to the cluster.
- The owner workstation holds the age identity (not in Git) and `kubectl` for c1.
- A passing VPS backup folder exists and the OpenBao key `c1/hermes-agent` has its
  provider value.
- Stop if any of these is untrue.

## Bundle workflow rules

The `vps_app_host` role installs the two bundle tools root-only from reviewed
`main`: `/usr/local/sbin/hermes-move-export` and `/usr/local/sbin/hermes-move-ship`.
Every move bundle follows these rules; the steps below run them in this order.

- Export only a backup folder whose `manifest.json` says `result: pass`; any
  other folder is refused before writing anything.
- Write the plaintext bundle and the ciphertext directory outside the backup
  folder. Export refuses a destination inside the backup folder (and the
  reverse); ship refuses a bundle or destination inside `--backup-dir`.
- Neither tool opens sibling archives in the backup folder (`secrets.tar`,
  `paperclip.dump`, `omniroute-data.tar`). Only `hermes-data.tar.gz` and, when
  the manifest lists it, `hermes-qdrant.tar` enter the bundle.
- Export repacks `hermes-data.tar.gz` and strips credential names at every
  depth: env files, auth and credential JSON, a live `mem0.json`, private keys
  and key stores, age files, `kubeconfig`, token files and `.ssh`. Import runs
  the same removal on extraction, so the target never keeps one either.
  Case-insensitive `.env*`, `*token*`, and `*secret*` segment matching
  deliberately prioritizes zero-leakage over arbitrary filenames such as
  `tokenizer.json` or `skills/token-count/SKILL.md` (zero hits in tracked Hermes
  profiles and skills).
- The age recipient file stays owner-only and out of Git; ship prints no
  recipient value and never passes the recipient through a shell.
- Ship checks the new ciphertext (regular, mode 0600, non-empty, same size and
  sha256) before removing the plaintext bundle, keeps it plus six earlier
  generations, and never prunes the ciphertext it just wrote. On any failure
  the plaintext bundle stays and no partial ciphertext remains.
- Only the age ciphertext leaves the VPS; do not copy the plaintext bundle.

## Steps

1. On the VPS, export the passing backup folder into a plaintext bundle, ship it
   into an age ciphertext, then pull the ciphertext to the owner workstation.
   why: the drill in the next step needs a bundle, so the bundle must be exported
   before the VPS is touched; the export strips credential names and the ship
   step encrypts the archive with age, so the move bundle can cross the network
   without carrying secrets.
   Run as root on the VPS, outside the backup folder:

   ```bash
   /usr/local/sbin/hermes-move-export --backup-dir <passing-backup-folder> --dest <staging-dir>
   /usr/local/sbin/hermes-move-ship --bundle <staging-dir>/hermes-move.tar --recipient-file <owner-only-recipient-file> --dest <ciphertext-dir> --backup-dir <passing-backup-folder>
   ```

   Then pull `<ciphertext-dir>/hermes-move-<utc>.tar.age` to the owner
   workstation.
   ※ the tools are installed root-only by `vps_app_host` and the rules above.
   expect: export prints `hermes-move-export: pass` and a
   `hermes-move-export: bundle bytes=<n> sha256=<64 hex>` line; ship prints
   `hermes-move-ship: plaintext removed`, `hermes-move-ship: retain <n>` and
   `hermes-move-ship: pass`; an age-encrypted `hermes-move-<utc>.tar.age` file
   exists on the owner workstation.

2. Run the throwaway-PVC import drill on c1 by hand.
   why: the drill proves the bundle imports and rewrites into a fresh empty claim before
   the VPS is disturbed; it is the same owner-run sleep pod used at cutover, not an Argo
   resource.
   Apply `hosts/kubernetes/home/c1/apps/hermes-agent/move/import-pod-c1-drill.yaml`, wait
   for Pod `hermes-move-import`, and on the owner workstation pipe the decrypted bundle
   into the pod's import entry point with `--extract - --home /opt/data` and `--role
   smoke` (the full command is in step 6; substitute `--role smoke`). Delete the pod and
   PVC `hermes-agent-drill` after it prints `hermes-move-import: pass`.
   ※ the renderer is `render_import_job.py` and the committed drill pod is
   `import-pod-c1-drill.yaml`.
   expect: `hermes-move-import: pass` and `hermes-move-import: rto_seconds=<integer>`.
   Record the RTO.

3. Merge PR-cut-1 adding `replicaCount: 0` to `values-c1.yaml`.
   why: with `selfHeal: true`, a manual `kubectl scale` is reverted within seconds; only a
   merged Git change holds the pilot at zero replicas. The VPS is still authoritative.
   expect: `kubectl -n hermes-agent get deploy hermes-agent` shows `0/0` after Argo syncs.

4. Stop only the VPS Hermes gateway and take a fresh backup.
   why: no cluster gateway exists at this point and the VPS must not dispatch Kanban or
   poll chat while the final snapshot is taken. Wait for the merged Git state first.
   Run `docker stop hermes` on the VPS, leave `hermes-qdrant`, Paperclip, OpenClaw,
   OmniRoute and Caddy running, then run `vps-backup backup`.
   ※ the nightly c1 backup is DB-only and is not used for the move bundle.
   expect: the backup folder reports pass; the VPS Hermes container is stopped.

5. Export and ship that passing backup folder, then pull the encrypted bundle to the
   owner workstation.
   why: the export strips credential names and the ship step encrypts the archive with
   age, so the cutover bundle can cross the network without carrying secrets; wait for
   the backup from step 4 to report pass before exporting it.
   Run as root on the VPS, outside the fresh backup folder:

   ```bash
   /usr/local/sbin/hermes-move-export --backup-dir <fresh-passing-backup-folder> --dest <staging-dir>
   /usr/local/sbin/hermes-move-ship --bundle <staging-dir>/hermes-move.tar --recipient-file <owner-only-recipient-file> --dest <ciphertext-dir> --backup-dir <fresh-passing-backup-folder>
   ```

   Then pull the new ciphertext to the owner workstation.
   ※ the bundle workflow rules above apply unchanged.
   expect: export prints `hermes-move-export: pass` and `hermes-move-ship: pass`;
   an age-encrypted `hermes-move-<utc>.tar.age` file exists on the owner
   workstation.

6. Render and apply the cutover pod for the fresh claim, import, and run the cutover
   rewrite smoke.
   why: the fresh claim `hermes-agent-live` has no `state.db`, so the extractor's
   existing-state refusal (A6) is satisfied; the pod only sleeps and never runs a
   gateway.
   Render to a temporary file and apply it:
   `python3 -I hosts/kubernetes/home/c1/apps/hermes-agent/move/render_import_job.py --target c1 --claim hermes-agent-live --create-claim > /tmp/hermes-cutover.yaml`,
   then `kubectl apply -f /tmp/hermes-cutover.yaml` and wait for Pod `hermes-move-import`.
   Import and smoke with:
   `age -d -i <identity-file> hermes-move-<utc>.tar.age | kubectl exec -i -n hermes-agent hermes-move-import -- python3 -I /opt/move/import_main.py --extract - --home /opt/data`
   followed by
   `kubectl exec -n hermes-agent hermes-move-import -- python3 -I /opt/move/import_main.py --role cutover --home /opt/data`.
   ※ the renderer refuses `--claim hermes-agent`, the pilot claim.
   expect: `hermes-move-import: extract ok`, one `integrity <path> ok` per database,
   `rewrite role=cutover terminal.backend=local dispatch=true`, `soul unchanged <n>`,
   `doctor exit 0`, `sessions exit 0`, `rto_seconds=<integer>`, `pass`.
   If any line fails, delete the pod and PVC `hermes-agent-live`; use the rollback in
   "If it fails" below before the swap.

7. Delete the import pod and keep the `hermes-agent-live` claim.
   why: the claim is ReadWriteOnce and the Deployment cannot mount it while the sleep pod
   holds it.
   Run `kubectl -n hermes-agent delete pod hermes-move-import`.
   expect: the pod is gone and PVC `hermes-agent-live` remains Bound.

8. Merge PR-cut-2 setting `persistence.existingClaim: hermes-agent-live`,
   `replicaCount: 1`, and the nightly backup CronJob's claim
   `claimName: hermes-agent-live` in the SAME commit.
   why: this is the one Git swap from the old pilot claim to the imported claim, and
   Recreate terminates any old pod before starting exactly one gateway on the new claim.
   The order matters: if the Deployment moves to `hermes-agent-live` while the CronJob
   still mounts `hermes-agent`, the 03:15 UTC backup silently covers the stale pilot data,
   so the Deployment claim and the CronJob claim must change together in this one commit.
   Between PR-cut-1 and PR-cut-2 no `hermes-agent` pod exists, so the 03:15 UTC backup Job
   sits Pending on the pilot claim at its `podAffinity`; this is expected and harmless
   because no backup runs in that window, so keep the PR-cut-1 to PR-cut-2 window short.
   The VPS Hermes stays stopped.
   Exact YAML lines in `hosts/kubernetes/home/c1/apps/hermes-agent/values-c1.yaml`: set
   the top-level `replicaCount: 1` and under `persistence:` add
   `existingClaim: hermes-agent-live`; in the same file change the backup CronJob's
   `volumes.data.persistentVolumeClaim` line near line 196 from
   `claimName: hermes-agent` to
   `claimName: hermes-agent-live`.
   expect: the Deployment rolls to 1/1 on claim `hermes-agent-live` and the CronJob spec
   shows claim `hermes-agent-live`.
   Check with
   `kubectl -n hermes-agent get deploy hermes-agent -o jsonpath='{.spec.template.spec.volumes[?(@.name=="data")].persistentVolumeClaim.claimName}'`
   and
   `kubectl -n hermes-agent get cronjob hermes-agent-sqlite-backup -o jsonpath='{.spec.jobTemplate.spec.template.spec.volumes[?(@.name=="data")].persistentVolumeClaim.claimName}'`.
   Once the Deployment is 1/1, smoke the live pod: run `hermes doctor` and
   `hermes sessions list` in the pod, then sign in and test one real channel; only then
   tell the owner the target is authoritative. The VPS stays the rollback target until
   that smoke passes.

9. If rollback is needed after PR-cut-2, merge a revert PR first, then restart the VPS.
   why: `selfHeal: true` re-applies Git, so the cluster must be returned to zero replicas
   and the old pilot claim through Git before the VPS gateway is started; never run both
   gateways at once.
   Merge a revert PR that puts `replicaCount: 0` back, drops
   `existingClaim: hermes-agent-live`, and in the SAME commit restores the backup
   CronJob's claim from `claimName: hermes-agent-live` to
   `claimName: hermes-agent` (the pilot claim is again the Deployment's
   claim); wait for the Deployment to reach 0/0 and the CronJob spec to show
   `hermes-agent`, then run `docker start hermes` on the VPS.
   After the revert, render future restore drills with the default claim again (omit
   `--source-claim`), since the pilot claim `hermes-agent` is live once more.
   After the target is authoritative, the fallback is the reverse bundle extracted with
   `--role vps` on the stopped VPS.
   expect: the cluster Deployment is 0/0, the CronJob claim is `hermes-agent`, and the
   VPS Hermes is healthy again.

## Nightly restore drill

After the first 03:15 UTC c1 backup and the 03:30 UTC read-only check, run the c1 restore
drill against the live claim.

why: the CronJob's DB-only snapshots are proven restorable into a throwaway claim without
touching the live claim; this is not a full-host restore and does not replace the VPS
bundle.

Render the restore pod for the claim that is live now: use
`python3 -I hosts/kubernetes/home/c1/apps/hermes-agent/move/render_restore_pod.py > /tmp/hermes-restore.yaml`
while the pilot claim `hermes-agent` is still live (the default), or
`python3 -I hosts/kubernetes/home/c1/apps/hermes-agent/move/render_restore_pod.py --source-claim hermes-agent-live > /tmp/hermes-restore.yaml`
after PR-cut-2; the committed `restore-c1-backup-pod.yaml` is the default render.
Apply it with `kubectl apply -f /tmp/hermes-restore.yaml`, wait for Pod
`hermes-restore-drill`, and run
`kubectl exec -n hermes-agent hermes-restore-drill -- python3 -I /opt/move/restore_main.py --source /opt/source/backups/<stamp> --home /opt/data`.
Delete the pod and PVC `hermes-agent-restore` afterwards.

※ the restore pod mounts the live claim read-only and seeds the chart ConfigMap config
only when absent.

expect: `hermes-c1-restore: stamp <stamp>`, `copied <n> file(s)`, one
`integrity <relative path> ok` per database, `config seeded`, `sessions exit 0`,
`doctor exit 0`, `restore_rto_seconds=<integer>`, `pass`. Record the measured RTO.

## Timing and a Pending pod

The c1 worker has about 230m CPU headroom. The live pod requests 100m and the 03:15 UTC
backup Job requests 100m; the import or restore drill pod adds 25m, so all three together
request 225m of the 230m headroom, leaving only 5m spare. The backup Job and the drill
pod also compete for the same node by `podAffinity` and the same ReadWriteOnce claim.

- Do not run the import drill or the restore drill from 03:10 to 03:25 UTC. Run them
  after the 03:30 UTC read-only check (or before 03:10 UTC) once the nightly backup Job
  has finished.
- Before applying a drill pod, check with `kubectl -n hermes-agent get pods` and
  `kubectl -n hermes-agent get jobs` that no `hermes-agent-sqlite-backup-*` Job is
  running.
- If a drill pod sits Pending, first check whether the 03:15 backup Job is running; wait
  for it to finish and retry outside the 03:10-03:25 UTC window. Do not delete the backup
  Job while it is writing.
- If no backup Job is running and the restore pod is Pending, confirm the `hermes-agent`
  pod is Running: the restore pod's `podAffinity` needs it and cannot schedule while the
  Deployment is at 0 replicas. Read `kubectl -n hermes-agent describe pod
  hermes-restore-drill` (or `hermes-move-import`) for the scheduling message.
- To clear a stuck drill pod, delete that pod and its throwaway claim
  (`hermes-agent-drill` or `hermes-agent-restore`), then re-apply outside the
  03:10-03:25 UTC window. Never delete the live claim or the `hermes-agent` Deployment
  to unblock a drill.
- If the 03:15 UTC backup Job is Pending because a drill pod holds the node or CPU, delete
  the drill pod and its throwaway claim so the nightly backup can schedule; the backup
  takes priority.

## If it fails

- Before PR-cut-2: delete the import pod and the freshly created claim, then run
  `docker start hermes`; no Git swap has happened.
- After PR-cut-2 but before the owner declares the target authoritative: merge the revert
  PR to zero replicas, drop `existingClaim`, and restore the backup CronJob's claim to
  `claimName: hermes-agent` in that same commit, wait for 0/0, then run
  `docker start hermes`.
- After authoritative: extract the reverse bundle with `--role vps` on the stopped VPS.
- Never run PR-cut-2 while the VPS gateway is running, and never start the VPS while the
  cluster gateway is live. Tell the owner if any smoke line fails.

## Afterwards

Record the measured `rto_seconds` from the import drill and `restore_rto_seconds` from the
c1 restore drill in this runbook's `last-tested` field when the run is replayed, and in the
task note. A change to the steps puts the status back to `draft`.

## Related

- [D-0012, runbook format and runbook steps](../decisions/0012-sort-docs-by-kind-of-document.md)
- c1 README `hosts/kubernetes/home/c1/apps/hermes-agent/README.md`
- GKE README `hosts/kubernetes/gcp/gke-autopilot/hermes-agent/README.md`
- amended spec, card `t_3f05b157` comment 110
