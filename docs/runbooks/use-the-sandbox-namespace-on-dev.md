---
title: Use the sandbox namespace on dev
status: draft
kind: manual
trigger: when an agent wants to try a tool or an image in the cluster without a change to an app
runner: an agent on the agent box
outcome: a trial runs in namespace `sandbox` on dev, inside its quota, and is wiped the same night unless labelled to stay
needs: a dev cluster built by `rebuild` after this change merged; the box's account for dev
private-values: []
files: [hosts/kubernetes/home/c1/apps/sandbox/, hosts/kubernetes/home/c1/root/values.yaml, hosts/rebuild-k8s.sh]
last-tested: never, written with the change; the chart renders with helm template (off renders no app, on renders one), nothing was applied
superseded-by:
---

# Use the sandbox namespace on dev

Namespace `sandbox` exists on dev only: the root value `sandbox` is true there (`hosts/rebuild-k8s.sh` passes it on dev) and false on c1, so prod renders as before. It has a quota (10 pods, 2 CPU and 4 Gi requested, no LoadBalancer or NodePort Services, 2 volume claims of 10 Gi in all), default container limits, and a network policy that lets pods talk to each other, to cluster DNS and to the internet, and nothing private (the wipe pods, label `sandbox/role=wipe`, are exempt so they can reach the API server). A CronJob `wipe` deletes every workload, Service, ConfigMap and claim in it at 04:00 UTC each night unless it carries the label `sandbox/keep=true`.

## Steps

1. Run the trial in the namespace.

   ```sh
   <dev kubectl> -n sandbox run trial --image=<pinned image> -- <command>
   ```

   expect: the pod starts, or the quota says which limit it hit.

2. Write what you saw in the notebook the same turn. A trial that needs a secret, a route or a firewall name is not a sandbox trial: stop and ask for the card.

3. To keep something past the night, label it: `<dev kubectl> -n sandbox label <kind>/<name> sandbox/keep=true`. Anything worth keeping longer goes through a pull request as an app.

4. Check the wipe after a night: `<dev kubectl> -n sandbox get cronjob wipe` shows a last schedule time, and the last Job's log ends with a line per resource kind and a status of 200 or 404.
   expect: no unlabelled workload left.

## If it goes wrong

- A pod is refused for lack of limits: the LimitRange gives defaults, so name your own if the trial needs more than 500m CPU or 512Mi.
- The wipe Job fails with 403: its Role lacks a kind; add the kind to `apps/sandbox/templates/sandbox.yaml` by pull request.
- On c1 the namespace does not exist, by design.
