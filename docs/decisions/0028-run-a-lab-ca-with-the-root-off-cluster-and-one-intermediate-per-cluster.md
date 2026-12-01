---
id: D-0028
title: Run the lab's own certificate authority with the root kept off every cluster and one intermediate per cluster, restored into cert-manager on each rebuild
status: accepted
date: 2026-11-08
decision-makers: [owner]
proposed-by: drafting-agent
consulted: []
waits-on: [D-0021, D-0023, D-0027]
supersedes: []
superseded-by:
accepted-evidence:
  approved-by: owner
  approved-at: 2026-11-08T23:15:11Z
  approved-commit: c962f1545a6139acac61a5a07b3aeaff53b4eef8
  approval-ref: cmsg_01X43rfNYp4H1dL1V2dkfkwNJy1cMgtyxSZNPLcvtSJaYU
  approval-names: "PR jonhill90/central-hub#89 and head c962f15, in the message itself; earlier messages of 2026-11-08T22:58:40Z (cmsg_01X43rfNYp4H1dL1V2dkfkwN3pm9VMkokaWXswED1D5mcj, head 7b0a662) and 22:43:28Z (cmsg_01X43rfNYp4H1dL1V2dkfkwNJL7ijWm7aGctQ7jZcLe7qK, no PR or head) also approved it"
  check: "the drafting agent read the message in the project thread at 2026-11-08T23:15Z; it is the owner's typed acceptance of PR #89 at head c962f15, and that head holds this record. The owner also said every record gets re-checked at the rebuild. An independent check by a reviewing agent is still to do"
  merged: "the record merged as proposed with PR #65 as 1ceb885; accepted with PR #89 as 99a2679"
revisit-when: a device outside Kubernetes needs to order its own certificates (an ACME server such as step-ca would then get a new intermediate under the same root); a second cluster joins; the intermediate is within a year of expiry; or cert-manager's CA issuer stops being supported on c1's Kubernetes version
---

# Run the lab's own certificate authority with the root kept off every cluster and one intermediate per cluster, restored into cert-manager on each rebuild

## Context and Problem Statement

c1's apps get one Let's Encrypt wildcard certificate today, through cert-manager and DNS-01 (spec [2026-10-c1-way-in-for-web-traffic](../specs/2026-10-c1-way-in-for-web-traffic.md)). That spec left "a private certificate authority" out of scope, as its own step.

On 2026-11-08 at 07:08 UTC the owner asked for that step: a PKI that still works after a rebuild, its root trusted on the owner's Mac so the certificates on c1 are trusted there, and Proxmox and the other hosted apps using it. At 07:09 UTC the owner asked that every piece be replaceable and documented (REQ-0011). An earlier home lab kept both CA keys only inside the cluster, so each rebuild made a new root that every device had to trust again (evidence finding 1).

## Decision Drivers

- **Survive a rebuild.** Rebuilding c1 must not change the root that devices trust.
- **Trust once.** Each device trusts one root, one time.
- **Replaceable** (REQ-0011). Any issuer can be swapped by signing it a new intermediate under the same root.
- **Nothing extra to run** unless it is needed. On 2026-11-08 at 07:41 UTC the owner said that a VM for the CA alone felt like too much.
- **No names in public logs.** Public certificates put every name in Certificate Transparency logs; private ones don't.

## Considered Options

1. **Root off-cluster, one intermediate per cluster restored into a cert-manager CA issuer** (a pattern the owner used on an earlier cluster).
2. **The same root, with a step-ca server in a small Proxmox container as the intermediate**, so Proxmox and OPNsense order their own certificates over ACME.
3. **Option 1 for c1 apps, and public Let's Encrypt certificates on Proxmox and OPNsense.**

## Decision Outcome

Proposed option: **1**. The owner leaned to it on 2026-11-08 at 07:42 UTC, typing that they felt it was b but might be wrong (b was this shape on the card); the drafting agent closed the card as this option.

```mermaid
flowchart TB
  root["lab root CA<br/>made once, offline<br/>key never on a cluster"]
  root -- "signs once per cluster" --> int["c1 intermediate<br/>pathlen 0"]
  store["private store<br/>(intermediate cert + key)"] -- "restored at each rebuild" --> secret["Secret in namespace cert-manager"]
  int -.-> store
  secret --> issuer["ClusterIssuer lab-ca<br/>(cert-manager CA issuer)"]
  issuer --> apps["Gateway certificate<br/>*.apps.c1.prod.&lt;zone&gt;"]
  issuer --> hosts["Proxmox and OPNsense certificates<br/>pushed by Ansible"]
  root -- "trusted once" --> mac["owner's Mac<br/>System keychain"]
```

### Rules

1. **Root.** The root CA is made once, by hand, on the owner's machine, following the runbook [Create the lab root CA](../runbooks/create-lab-root-ca.md). Its private key is never copied to any cluster, VM or this repository.
2. **One intermediate per cluster.** Each cluster gets its own intermediate, signed by the root with path length 0. c1's is the first.
3. **Restore, never re-create.** The intermediate certificate (with the root appended) and its key are kept in the private store. A rebuild restores them into the Secret that the ClusterIssuer `lab-ca` reads. A rebuild never makes a new root or intermediate.
4. **Issuer.** cert-manager's CA issuer is the only issuer that uses the intermediate. The ClusterIssuer and the root bundle are Kubernetes objects in this repository, applied by Argo CD (D-0023, D-0027).
5. **Hosts outside Kubernetes.** Proxmox and OPNsense get certificates issued by `lab-ca` on c1, copied to them by Ansible.
6. **Trust.** Devices trust the root, never the intermediate. The owner's Mac trusts it in the System keychain, following the runbook [Trust the lab root CA on a Mac](../runbooks/trust-lab-root-ca-on-mac.md).
7. **Names.** Certificates carry names under the lab zone as STD-0001 sets them; never `.local`.
8. **Exit path.** Any other issuer (step-ca, OpenBao, a cloud CA) gets a new intermediate signed by the same root, so no device has to trust anything new. Let's Encrypt stays installed as a ClusterIssuer and can be pointed back to by changing one `issuerRef`.

### Not decided here

- Name constraints on the intermediate (limiting it to the lab zone), until a test shows macOS and iOS accept them.
- Trust on devices other than the owner's Mac.

### Consequences

- Good: a c1 rebuild keeps the same root, so no device is touched.
- Good: no CA server to run, patch or back up.
- Good: lab names stay out of public Certificate Transparency logs.
- Bad: Proxmox and OPNsense depend on c1 to renew their certificates. Leaf certificates last 90 days and renew 30 days early, so c1 can be down for up to 30 days before one lapses.
- Neutral: for the greenfield lab the keys sit in a local env folder on the owner's Mac, not a password manager, and the owner said all the passwords get changed at a lab rebuild once everything is code (2026-11-08 07:58 UTC).
- Bad: the CA issuer doesn't rotate its own intermediate. That is a manual step before it expires, written in the root runbook.
- Bad: cert-manager v1.21 lists Kubernetes 1.33 to 1.36 as supported, and c1 runs 1.37.
- Neutral: devices that don't trust the root see a warning. That is why the Let's Encrypt issuer stays as the exit path.

## More Information

- Evidence: research batch RB-0171 (lab PKI that survives rebuilds, a top-up to RB-0078), with the current vendor documentation for cert-manager, Smallstep step-ca, Proxmox VE and the OPNsense acme-client plugin; no independent check yet.
- Spec: [2026-11-lab-pki](../specs/2026-11-lab-pki.md).
