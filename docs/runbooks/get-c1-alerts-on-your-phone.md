---
title: Get c1's alerts on a phone or in a browser
status: draft
kind: manual
trigger: once per phone or browser that should show c1's alerts; again after a rebuild
runner: the owner
outcome: a test message and every new c1 alert show up in the ntfy app or web page, and resolved alerts say so
needs: a phone or computer on the lab network or the tailnet; the ntfy app (Android, iOS) or a browser; ntfy's three values seeded into secret-source (step 0)
private-values: [k8s_gateway_zone, secret-source.env]
files: [hosts/kubernetes/home/c1/apps/alerts/, hosts/kubernetes/home/c1/apps/monitoring-extras/templates/alertmanager-ntfy.yaml, hosts/kubernetes/home/c1/apps/monitoring-extras/templates/panel-check.yaml, hosts/kubernetes/home/c1/apps/kube-prometheus-stack/values.yaml, hosts/ansible/roles/k8s_observability/vars/main.yml, hosts/ansible/playbooks/ntfy-access.yml, hosts/ansible/roles/proxmox_notify/]
last-tested: 2026-11-18 on prod's c1, step 5 only. Read from the agent box at 04:32 UTC, on central-hub ab8caa1. Alertmanager restarted with receiver-name-in-metrics at about 04:15 UTC, then the 04:30 UTC panel check counted 3 alerts sent to ntfy and 0 failed. Steps 1 to 4, the owner's browser and phone, have not been run. CI renders the alerts chart and checks that Alertmanager's values match the role's
superseded-by:
---

# Get c1's alerts on a phone or in a browser

c1's alerts go from Prometheus to Alertmanager, and from there to **ntfy**, a small push service that runs on c1 (Argo CD app `alerts`). Every alert lands on one topic, `c1-alerts`, formatted by ntfy's built-in Alertmanager template. Whatever subscribes to that topic shows it. Watchdog, the alert that always fires to prove the pipeline works, is not sent to ntfy; it is c1's heartbeat to Healthchecks.io instead ([Know when c1 itself is down](know-when-c1-is-down.md)).

```mermaid
flowchart LR
  rules["Prometheus rules<br/>(c1-lab and built-in)"] --> am["Alertmanager"] -- "webhook" --> ntfy["ntfy on c1<br/>topic c1-alerts"] --> phone["ntfy app / web page"]
```

The ntfy page is reachable only from the lab network and the tailnet, through the shared Gateway, and ntfy itself lets nobody in by default (owner's answer 2026-11-12 22:20 UTC, pick 171 in [AGENT-PICKS.md](../../hosts/AGENT-PICKS.md)). The owner reads `c1-alerts` with user `owner` and a password; Alertmanager and Proxmox may only post to it, each with its own token. All three values are made by code into the controller's 0600 secret-source file and reach ntfy through store c1.

## Steps

0. Make and seed ntfy's four values, once per rebuild. On the controller: `ansible-playbook playbooks/ntfy-access.yml` (adds `ntfy-owner-password`, `ntfy-alertmanager-token`, `ntfy-proxmox-token` and `ntfy-agent-box-token` to `~/.config/central-hub/secret-source.env` if they aren't there; prints none). Then [Seed namespace secret-source](seed-secret-source.md).
   expect: `kubectl -n alerts get externalsecret ntfy-auth` and `kubectl -n monitoring get externalsecret alertmanager-ntfy` show `SecretSynced`; ntfy and Alertmanager are Running. Until then ntfy waits for Secret `ntfy-auth` and Alertmanager for `alertmanager-ntfy`.

1. Open `https://ntfy.apps.c1.prod.<zone>/c1-alerts` in a browser on the lab network.
   Sign in as `owner` with the password from the line `ntfy-owner-password` in the controller's secret-source file.
   expect: ntfy's web page, subscribed to `c1-alerts`. Allow notifications when the browser asks.

2. On a phone, install the ntfy app, then add a subscription. Choose "Use another server", enter `https://ntfy.apps.c1.prod.<zone>`, and use topic `c1-alerts`. When it asks, sign in as `owner` with the same password.
   expect: the subscription appears, empty.

3. Send a test as Alertmanager would, from the controller, with the token on stdin so it isn't in the command line: `sed -n 's/^ntfy-alertmanager-token=//p' ~/.config/central-hub/secret-source.env | sed 's/^/header = "Authorization: Bearer /; s/$/"/' | curl -K - -d test https://ntfy.apps.c1.prod.<zone>/c1-alerts`.
   expect: the message shows on every subscriber within seconds. The same post without the header gets 403, and so does a post as `owner`, who may only read.

4. Check Alertmanager's side: in Grafana, Alerting, then Contact points, or `kubectl -n monitoring get alertmanager`.
   expect: Alertmanager is running. The next firing alert arrives as `[FIRING] <alert name>`, and later `[RESOLVED]`.

5. Check that alerts reach ntfy without a browser or a password: from the agent box, read the newest panel check's log ([check-c1-alerts-and-dashboard.md](check-c1-alerts-and-dashboard.md#read-the-panels-without-a-browser)).
   expect: `Alerts sent to ntfy, 24h:` above 0 after any alert fired or resolved that day, `Failed sends to ntfy, 24h: 0`, and `Alerts firing, by name:` naming what was sent. The counts are Alertmanager's own (`alertmanager_notifications_total` and `alertmanager_notifications_failed_total` with `receiver_name="ntfy"`), so they show ntfy accepted each post, not that a phone showed it.

## Change it

- **Swap the receiver** (Gotify, email, Matrix and so on): change only `alertmanager.config.receivers` in both `apps/kube-prometheus-stack/values.yaml` and `k8s_observability` `vars/main.yml`. CI's parity check fails if the two differ.
- **Fewer or more alerts:** change the rules (see [Check c1's health](check-c1-alerts-and-dashboard.md)), or add routes to `alertmanager.config.route.routes`.
- **Rotate a password or token:** delete its line from the controller's secret-source file, run `playbooks/ntfy-access.yml` and step 0's seeding again, wait for the ExternalSecrets to refresh (up to an hour, or annotate them `force-sync`), then `kubectl -n alerts rollout restart deploy/ntfy`, or from the agent box `sudo -n -u keys /usr/local/libexec/agent-box/c1-ansible.sh check ntfy-restart` (lists the pod and the `ntfy-auth` condition) and then `apply ntfy-restart <clearance id>` (the restart and a wait for the new pod; the box needs its install of that name first). For Proxmox's token, run `proxmox-safety.yml --tags notify` too; for Alertmanager's, nothing more (it reads the file at each send).

## Rebuild from nothing

Argo CD makes ntfy and Alertmanager again; step 0 gives them their values. Phones keep their subscription and login, because the URL, topic and password don't change while the controller's file keeps its lines. Messages from before the rebuild are gone.

## If it fails

- **`Failed sends to ntfy` above 0, or alert `C1AlertsNotDelivered`:** Alertmanager reached ntfy and was refused, or could not reach it; its log line names which.
- **No messages at all:** `kubectl -n monitoring logs alertmanager-kube-prometheus-stack-alertmanager-0` shows the webhook's errors. `kubectl -n alerts logs deploy/ntfy` shows what reached ntfy.
- **The phone shows nothing, the web page does:** the phone isn't on the lab network or the tailnet.
- **401 or 403 in Alertmanager's log:** its token isn't in ntfy's list. Check `kubectl -n alerts get externalsecret ntfy-auth`, then restart ntfy, which reads the list only at start.
- **ntfy or Alertmanager stuck in `CreateContainerConfigError` or `ContainerCreating`:** its Secret isn't there yet; do step 0.
- **The way back:** set `alertmanager.enabled: false` in both values files. Alerts then show only in Grafana again.

## Related

- [Know when c1 itself is down, from a heartbeat outside the lab](know-when-c1-is-down.md)
- [Check c1's health from its dashboard and alerts](check-c1-alerts-and-dashboard.md)
- `hosts/AGENT-PICKS.md` pick 171
