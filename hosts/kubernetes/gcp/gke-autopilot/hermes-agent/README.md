# Hermes Agent on GKE Autopilot (offline overlay)

This directory holds the GKE Autopilot overlay (`values-gke.yaml`) for the shared
`jyje/hermes-agent-helm` 1.33.0 chart. Slice 1 deploys on `c1` first; the GKE overlay is
kept here so CI and offline renders exercise the same shared base.

Slice 4 holds this overlay at `replicaCount: 0` until the GKE cutover import flips it to 1,
because GKE has no live release yet and a later `helm upgrade` must not start a gateway on
an empty disk. It uses the same `move/render_import_job.py` renderer and sleep pod as c1
(`move/import-pod-gke-drill.yaml`, `runtimeClassName: gvisor`, `standard-rwo`); the
GCS-uploading backup CronJob is still deferred to the GKE rollout.

## Shape (Scenario A)

- **Compute:** `500m` vCPU / `1Gi` memory / `1Gi` ephemeral-storage requested, limits
  `2` CPU / `2Gi` memory, `replicaCount: 0` hold until import, `strategy.type: Recreate`.
- **Isolation:** `runtimeClassName: gvisor`, PSS `restricted` namespace, read-only root
  filesystem, `/run` and `/tmp` memory `emptyDir`s (inherited from
  `hosts/kubernetes/home/c1/apps/hermes-agent/values-hardened.yaml`), `NetworkPolicy`
  blocking private egress.
- **Storage:** `standard-rwo` (zonal `pd-balanced` ext4) `10Gi` PVC, `subPath: hermes-home`.
- **Secrets:** no in-cluster ESO. The deploy pipeline creates the `hermes-agent-secrets`
  Kubernetes Secret out-of-band from GCP Secret Manager; the pod reads it through
  `extraEnvFrom`.
- **Delivery:** keyless GitHub Actions Workload Identity Federation + `helm upgrade`
  (no in-cluster Argo CD, no external LoadBalancer). `values-gke.yaml` and the shared
  `values-hardened.yaml` are rendered by CI; the chart digest is pinned in
  `hosts/kubernetes/home/c1/root/values.yaml` and repeated in the command below.
- **Backups:** a GCS-uploading backup CronJob is deferred to the GKE rollout; on GKE the
  PVC is zonal and the `c1` cron (`values-c1.yaml`) is not rendered.

## Deploy command (run from a WIF-authenticated runner, no static keys)

```sh
helm upgrade --install hermes-agent \
  oci://ghcr.io/jyje/hermes-agent-helm/hermes-agent@sha256:9caa3e5ead9945db4bba799dd5929c25738fbf55e46c305f8c503e0f0919e66b \
  --namespace hermes-agent \
  -f hosts/kubernetes/home/c1/apps/hermes-agent/values-hardened.yaml \
  -f hosts/kubernetes/gcp/gke-autopilot/hermes-agent/values-gke.yaml \
  --wait
```

The runner authenticates to `<CLUSTER_NAME>` in `<REGION>` of `<PROJECT_ID>` with
`gcloud container clusters get-credentials` using its Workload Identity Federation
service account. Create the `hermes-agent-secrets` Secret before the first install:

```sh
kubectl -n hermes-agent create secret generic hermes-agent-secrets \
  --from-literal=OPENROUTER_API_KEY="<from-secret-manager>" \
  --from-literal=GOOGLE_API_KEY="<from-secret-manager>"
```

Nothing in this directory is private: no project ids, zones, addresses, or secret values.
The same chart and hardened base run on any CNCF Kubernetes cluster; the GKE-specific
surface is only `runtimeClassName: gvisor`, `storageClass: standard-rwo`, and the
out-of-band Secret reference.
