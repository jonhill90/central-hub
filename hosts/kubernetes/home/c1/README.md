# Cluster c1

What Argo CD on c1 reads from this repository (D-0023 rule 5, D-0027). The plan and the order are in the spec [Move c1's apps and add-ons under Argo CD](../../../../docs/specs/2026-11-c1-apps-under-argo-cd.md).

| Folder | What |
|---|---|
| `root/` | A small Helm chart. Argo CD renders it from the one root Application `c1`, which Ansible makes (role `k8s_gitops`), and it makes one child Application per entry in `root/values.yaml`. |
| `apps/<component>/` | That component's Helm values, read by its child Application. A component with no upstream chart is a small chart of its own here (`local: true` in `root/values.yaml`), such as `apps/jellyfin/`. |

The folder is `<place>/<cluster>/` (D-0011 rule 1). The name `c1` is a counter; what the cluster is (place, provider, hardware, env, purpose) is in labels on its Argo CD cluster Secret `cluster-c1`, which role `k8s_gitops` makes with tag `source` (STD-0001 "Cluster labels").

No private names go here (CLAUDE.md rule 4). The lab zone and the Gateway's address reach the cluster only as the root Application's `zone` and `gatewayAddress` parameters, which Ansible sets from the private inventory.

## Components moved so far

| Component | Namespace | Runbook | State |
|---|---|---|---|
| metrics-server | kube-system | [move-metrics-server-to-argo-cd.md](../../../../docs/runbooks/move-metrics-server-to-argo-cd.md) | in git, not yet synced |
| jellyfin | media | [move-jellyfin-to-argo-cd.md](../../../../docs/runbooks/move-jellyfin-to-argo-cd.md) | in git, not yet synced |
| loki, alloy | logging | [move-logging-to-argo-cd.md](../../../../docs/runbooks/move-logging-to-argo-cd.md) | in git, not yet synced |
| kube-prometheus-stack | monitoring | [move-monitoring-to-argo-cd.md](../../../../docs/runbooks/move-monitoring-to-argo-cd.md) | in git, not yet synced |
| local-path | local-path-storage | [move-local-path-to-argo-cd.md](../../../../docs/runbooks/move-local-path-to-argo-cd.md) | in git, not yet synced |
| external-secrets, secret-store | external-secrets | [move-external-secrets-to-argo-cd.md](../../../../docs/runbooks/move-external-secrets-to-argo-cd.md) | in git, not yet synced |
| cert-manager | cert-manager | [move-cert-manager-to-argo-cd.md](../../../../docs/runbooks/move-cert-manager-to-argo-cd.md) | in git, not yet synced |
| gateway | gateway | [move-gateway-to-argo-cd.md](../../../../docs/runbooks/move-gateway-to-argo-cd.md) | in git, not yet synced |
| monitoring-extras (alerts, Argo CD scrape, dashboard) | monitoring | [check-c1-alerts-and-dashboard.md](../../../../docs/runbooks/check-c1-alerts-and-dashboard.md) | in git, new (nothing to take over) |
| alerts (ntfy) | alerts | [get-c1-alerts-on-your-phone.md](../../../../docs/runbooks/get-c1-alerts-on-your-phone.md) | in git, new |
| openbao-store, openbao (the secrets store, D-0058) | openbao | [set-up-the-secrets-store.md](../../../../docs/runbooks/set-up-the-secrets-store.md) | in git, new; made only where the root value `openbaoInCluster` is true (dev first), so c1 renders as before |
| notebook-runner (the notebook's CI runner) | notebook-runner | [run-the-notebook-runner-on-c1.md](../../../../docs/runbooks/run-the-notebook-runner-on-c1.md) | in git, new; made only where the root value `notebookRunner` is true (prod's wrappers), so dev never runs it |
| central-hub-app (the Central Hub web app) | central-hub-app | [run-the-central-hub-app-on-c1.md](../../../../docs/runbooks/run-the-central-hub-app-on-c1.md) | in git, new; built at pod start from a pinned commit |
| sandbox (throwaway namespace for agent trials) | sandbox | [use-the-sandbox-namespace-on-dev.md](../../../../docs/runbooks/use-the-sandbox-namespace-on-dev.md) | in git, new; made only where the root value `sandbox` is true (dev), so c1 renders as before |
