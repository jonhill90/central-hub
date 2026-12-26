# Runbooks

A runbook is a page for one job, step by step: `docs/runbooks/<verb>-<object>.md`. The format, the status words and the step rules are set in [D-0012](../decisions/0012-sort-docs-by-kind-of-document.md) ("Runbook format" and "Runbook steps"). Each step has a short `why:` line and links back with ※ to what it relies on. Each runbook is marked `manual` or `automated`, and for any job the `manual` runbook comes first.

A runbook is living: it is edited in place, and git keeps the history. No hostnames, single machine addresses, contacts or secrets are written here; a runbook names the key that holds a value in the private store (D-0012 rule 10).

| Runbook | Kind | Status |
|---|---|---|
| [Rebuild the home lab from bare metal (top-level order)](rebuild-home-lab-from-scratch.md) | manual | draft |
| [Rebuild one cluster's Kubernetes layer with one command](rebuild-k8s-layer-with-one-command.md) | automated | tested |
| [Run Home Assistant on c1 and sign in with Keycloak](run-home-assistant-on-c1.md) | automated | draft |
| [Set up the lab controller](set-up-lab-controller.md) | manual | draft |
| [Set up the lab network, the OPNsense firewall and the tailnet connector container from code](set-up-lab-network-and-firewall.md) | automated | draft |
| [Put the OPNsense image and the Debian 13 template on the Proxmox host](stage-lab-images-on-proxmox.md) | manual | draft |
| [Install the tailnet client in CT 900](set-up-tailnet-client-in-ct-900.md) | manual | draft |
| [Grow the jumpbox VM into the agent jumpbox](grow-the-agent-jumpbox.md) | automated | draft |
| [Edit the lab's private inventory on the agent box](edit-the-private-inventory-on-the-box.md) | automated | draft |
| [Set up the agent box's users, keys, wrappers and guard rules](set-up-the-agent-box.md) | automated | draft |
| [Apply the agent box's setup from the box itself](apply-the-agent-box-from-itself.md) | automated | draft |
| [Set up the notebook's self-hosted CI runner](set-up-the-ci-runner.md) | automated | draft |
| [Run the notebook's CI runner as a pod on c1](run-the-notebook-runner-on-c1.md) | automated | draft |
| [Run ephemeral containerized self-hosted GitHub Actions runners](run-ephemeral-container-runners.md) | manual | draft |
| [Set up the owner's desktop VM](set-up-the-desktop.md) | manual | draft |
| [Prove OPNsense sign-in through Keycloak on a throwaway dev VM](prove-opnsense-sign-in-on-dev.md) | automated | draft |
| [Build the lab test copy, a nested Proxmox VE on dev](build-the-lab-test-copy.md) | automated | draft |
| [Set up the lab's secrets store (OpenBao) on dev and prod](set-up-the-secrets-store.md) | automated | draft |
| [Serve the Proxmox web UI on port 443](serve-proxmox-on-443.md) | manual | draft |
| [Sign in to the Proxmox web UI through Keycloak](sign-in-to-proxmox-through-keycloak.md) | automated | draft |
| [Sign in to the OPNsense web GUI through Keycloak](sign-in-to-opnsense-through-keycloak.md) | manual | draft |
| [Sign in to the lab's Linux boxes with SSH certificates from OpenBao](sign-in-to-linux-boxes-with-ssh-certificates.md) | automated | draft |
| [Run the dev lab redeploy from GitHub Actions on the agent box](set-up-the-lab-redeploy-workflow.md) | manual | draft |
| [Change the tailnet stack through the pipeline job](run-the-tailnet-stack-as-a-pipeline-job.md) | manual | draft |
| [Change the tailnet policy file through the pipeline job](run-the-tailnet-policy-as-a-pipeline-job.md) | manual | draft |
| [Give the agent box a lifeline to Proxmox and keep OPNsense's configuration](set-up-the-box-lifeline.md) | manual | draft |
| [Copy the OPNsense configuration backups off the agent box](copy-opnsense-backup-off-box.md) | manual | draft |
| [Make the agent box's encrypted bundle of its private files](make-the-box-secrets-bundle.md) | manual | draft |
| [Test the agents' own GitHub account before the switch](test-the-agents-github-account.md) | manual | retired |
| [Create the c1 node VMs on Proxmox from code](create-c1-node-vms.md) | automated | draft |
| [Set up Hermes Agent on the VPS](set-up-hermes-agent-on-the-vps.md) | automated | tested |
| [Move Hermes Agent between hosts](move-hermes-between-hosts.md) | manual | draft |
| [Operate Hermes Agent orchestration and sandboxes on the VPS](hermes-orchestration-and-sandboxes.md) | manual | tested |
| [Set up OpenClaw on the VPS](set-up-openclaw-on-the-vps.md) | automated | draft |
| [Operate OpenClaw orchestration and knowledge on the VPS](openclaw-orchestration-and-knowledge.md) | manual | tested |
| [Set up the VPS apps host](set-up-the-vps-app-host.md) | automated | draft |
| [Operate Paperclip control plane and specialist routing](paperclip-control-plane-and-routing.md) | manual | tested |
| [Route LLM traffic across Manifest, OmniRoute, and guardrails](llm-routing-manifest-omniroute-and-guardrails.md) | manual | tested |
| [Restore the home lab from its backups](restore-home-lab-from-backups.md) | manual | draft |
| [Seed namespace secret-source on c1 from the controller](seed-secret-source.md) | manual | draft |
| [Build cluster c1 with Ansible](build-c1-with-ansible.md) | automated | draft |
| [Issue c1's wildcard app certificate](issue-c1-app-certificate.md) | automated | draft |
| [Install Argo CD on c1](install-argo-cd-on-c1.md) | automated | draft |
| [Install c1's add-ons and apps with Ansible](install-c1-add-ons-with-ansible.md) | automated | draft |
| [Build a single-node kubeadm cluster by hand (CKA practice)](build-kubeadm-cluster.md) | manual | draft |
| [Set up a Proxmox VE host by hand](set-up-proxmox-host.md) | manual | draft |
| [Trust the Proxmox host's CA on the controller](trust-the-proxmox-host-ca-on-the-controller.md) | automated | draft |
| [Create the lab root CA and c1's intermediate by hand](create-lab-root-ca.md) | manual | draft |
| [Trust the lab root CA on a Mac](trust-lab-root-ca-on-mac.md) | manual | draft |
| [Trust the lab root CA on an iPhone](trust-lab-root-ca-on-iphone.md) | manual | draft |
| [Restore c1's intermediate CA into cert-manager](restore-c1-intermediate-ca.md) | manual | draft |
| [Give the OPNsense web UI a certificate from the lab CA, by CLI or in the web UI](set-opnsense-gui-certificate.md) | manual | draft |
| [Move metrics-server on c1 from Ansible to Argo CD](move-metrics-server-to-argo-cd.md) | automated | draft |
| [Move c1's volume provisioner and default StorageClass from Ansible to Argo CD](move-local-path-to-argo-cd.md) | automated | draft |
| [Move Jellyfin on c1 from Ansible to Argo CD, with its first-run setup as code](move-jellyfin-to-argo-cd.md) | automated | draft |
| [Move logging on c1 (Loki and Alloy) from Ansible to Argo CD](move-logging-to-argo-cd.md) | automated | draft |
| [Move monitoring on c1 (kube-prometheus-stack) from Ansible to Argo CD](move-monitoring-to-argo-cd.md) | automated | draft |
| [Move c1's External Secrets and its store from Ansible to Argo CD](move-external-secrets-to-argo-cd.md) | automated | draft |
| [Move cert-manager on c1 from Ansible to Argo CD](move-cert-manager-to-argo-cd.md) | automated | draft |
| [Move c1's Gateway and app routes from Ansible to Argo CD](move-gateway-to-argo-cd.md) | automated | draft |
| [Check c1's health from its dashboard and alerts](check-c1-alerts-and-dashboard.md) | manual | draft |
| [Get c1's alerts on a phone or in a browser](get-c1-alerts-on-your-phone.md) | manual | draft |
| [Run the Central Hub web app on c1](run-the-central-hub-app-on-c1.md) | manual | draft |
| [Run loop-engine on c1 with live model runs and its own database role](run-loop-engine-on-c1.md) | manual | draft |
| [Use the sandbox namespace on dev](use-the-sandbox-namespace-on-dev.md) | manual | draft |
| [Turn on sign-in to the Central Hub app through the lab's Keycloak](sign-in-to-the-central-hub-app-with-keycloak.md) | automated | draft |
| [Run hill90-app on c1](run-hill90-app-on-c1.md) | manual | draft |
| [Deploy Mealie and sign in to it through the lab's Keycloak](use-mealie-recipe-manager.md) | automated | draft |
| [Run Vaultwarden on c1 and make its first account](use-vaultwarden-password-manager.md) | automated | draft |
| [View c1 in the browser with Headlamp, signed in through the lab's Keycloak](use-headlamp-to-view-c1.md) | automated | draft |
| [Know when c1 itself is down, from a heartbeat outside the lab](know-when-c1-is-down.md) | manual | draft |
| [Turn on sign-in to Argo CD through the lab's Keycloak](sign-in-to-argo-cd-with-keycloak.md) | automated | draft |
| [Back up c1 off the box](back-up-c1-off-box.md) | automated | draft |
| [Test the etcd restore](test-etcd-restore.md) | automated | draft |
| [Set up lab DNS and make the owner's Mac resolve lab names](set-up-lab-dns.md) | automated | draft |
| [Manage the public zone's DNS records with OpenTofu](manage-public-dns-records.md) | automated | draft |
| [Encrypt OpenTofu local state with native AES-GCM](encrypt-opentofu-state.md) | automated | tested |
| [Use break-glass access](use-break-glass-access.md) | manual | draft |
| [Give agents their own access to the owner's Azure tenant](give-agents-access-to-azure.md) | manual | draft |
| [Give agents read-only access to c1](give-agents-read-access-to-c1.md) | manual | draft |
| [Set up sign-in for lab apps on c1](set-up-lab-sign-in.md) | automated | draft |
| [Give lab apps short names under the zone](set-up-short-app-names.md) | automated | draft |
| [Let agents run a new command without a permission block](allow-a-command-for-agents.md) | manual | draft |
| [Give agents Proxmox rights for the whole lab](give-agents-proxmox-rights-for-the-whole-lab.md) | manual | draft |
| [Reach the shared node through the share pod](reach-the-shared-node-through-the-share-pod.md) | manual | draft |
| [Replace the identity provider behind the Central Hub app and hub-mcp](replace-the-identity-provider.md) | manual | draft |
| [Set up the Google Cloud GCAF foundation with OpenTofu](set-up-gcp-gcaf-foundation.md) | manual | draft |
| [Hand off VPS agent PR bundles to GitHub](hand-off-vps-agent-pr-bundles.md) | automated | tested |
| [Deploy the Azure AI Landing Zone spoke with OpenTofu](deploy-azure-ai-hub-spoke.md) | manual | draft |

## Template

```markdown
---
title: <task, verb first>
status: draft            # draft | tested | superseded | retired
kind: manual             # manual | automated
trigger: <alert, schedule, event, or "on request">
runner: <the owner, or an agent lane>
outcome: <what is true when it is done>
needs: <tools and permissions>
private-values: [<key names in the private store; never the values>]
files: [<paths this runbook runs or reads>]
last-tested: <YYYY-MM-DD, who ran it, on what>
superseded-by:
---

# <title>

## Before you start
<check the current state; stop if it is not what this runbook expects>

## Steps
1. <one action: the exact command, or a link to the script>
   why: <one or two sentences: why this step, and how it connects to the last one>
   ※ <optional: what this relies on, linked to where it is explained>
   expect: <what you should see>

## If it fails
<where to stop, how to undo, and when to tell the owner>

## Afterwards
<what to record and where: a postmortem after an incident, a spec's done-evidence after a build>

## Related
<the decision, spec, standard or postmortem behind it>
```
