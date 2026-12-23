# DNS and Tailscale

How names resolve and how people and agents reach the lab from outside. Two pieces are hosted by outside companies, Cloudflare for the public zone and Tailscale for the coordination server, and each has a named way off.

> **No address, hostname, zone name or tailnet name appears on this page.** They live in the private inventory and the secrets store (CLAUDE.md rule 4). Address ranges and VLAN numbers come from [STD-0002](../standards/0002-ip-address-plan.md).

## The public zone at Cloudflare

The public DNS zone is hosted at Cloudflare, on its free plan (D-0045).

| Item | How it is set | Source |
|---|---|---|
| Records | Every record is in OpenTofu state under `hosts/terraform/home/dns/`; nothing is changed in the dashboard. | D-0045 rule 3 |
| Provider | The Cloudflare OpenTofu provider, Apache-2.0, pinned to one version in each folder's `versions.tf`. | D-0045 rule 1 |
| Tokens | Two zone-scoped tokens, each limited to reading the one zone and editing its DNS, with an expiry, made and replaced by OpenTofu. cert-manager's token also works only from the home's public address. | D-0045 rule 4 |
| Paid features | None used. DNS and account-owned API tokens are on every plan. | D-0045 rule 2 |
| Lab-only names | Never in the public zone. They live in the lab's own DNS on OPNsense. | D-0045 rule 5, D-0040 |

Day-to-day record changes follow [Manage public DNS records](../runbooks/manage-public-dns-records.md).

## Certificates by DNS-01

cert-manager on c1 proves each name to Let's Encrypt by DNS-01, so no lab service has to be reachable from the internet to get a certificate (D-0045).

```mermaid
flowchart LR
  T[OpenTofu<br/>dns and certificates folders] -->|zone-scoped tokens| CF[Public zone<br/>at Cloudflare]
  CM[cert-manager on c1] -->|DNS-01 TXT record| CF
  LE[Let's Encrypt] -->|reads the TXT record| CF
  LE -->|certificate| CM
```

*In words:* OpenTofu writes the zone's records and makes the two tokens. cert-manager writes a challenge record with its token, Let's Encrypt reads it, and issues the certificate. c1's wildcard app certificate is issued this way ([Issue c1's wildcard app certificate](../runbooks/issue-c1-app-certificate.md)). The lab's own certificate authority is a separate chain, with its root kept off every cluster (D-0028).

**Way off.** cert-manager has RFC 2136 and ACME-DNS solvers built in. Certificates move first: run ACME-DNS, point the `_acme-challenge` names at it, and switch the solver. The zone moves second: export the records, load them into another host, and change the name servers at the registrar (D-0045, Exit path).

## The lab's own DNS

OPNsense, the lab's router and firewall, answers the lab's internal names (D-0040). The VLANs it routes between are STD-0002's Home VLANs table: 10 prod, 20 QA and stage, 30 dev, 50 management (plus the opt-in tenant lab VLAN 60, kept off the tailnet). Setup is in [Set up lab DNS](../runbooks/set-up-lab-dns.md) and [Give lab apps short names](../runbooks/set-up-short-app-names.md).

Under [STD-0007](../standards/0007-reverse-proxy-and-private-https.md) (proposed), every HTTP, HTTPS, and WebSocket service reached by a human or remote client sits behind an approved reverse proxy on TCP `443` under a private Split DNS name (`<service>.<zone>`) with ACME DNS-01 wildcard TLS (`*.<zone>`) and zero public A/AAAA/CNAME records. In addition to c1's Cilium Gateway and the VPS's tailnet-only Caddy, `hosts/terraform/home/tailnet/` includes the agent-box remote control-plane Split DNS names (`t3code`, `rex`, `orca`) by default in `agent_box_split_dns_names` (backed by opt-in OPNsense Unbound overrides when `opnsense_lab_agent_box_tailnet_address` is set in private inventory), and `opnsense_lab_local_llm` adds an opt-in `/32` `tcp:443` pass rule from the agent box to the local GPU inference host's Caddy HTTPS endpoint.

## Tailscale, the stopgap way in

People, the owner's devices and the agents reach the lab from outside over Tailscale (D-0043). It is kept as a stopgap: the client and daemon are BSD-3-Clause, but the coordination server is Tailscale's closed service.

| Rule | What it means | Source |
|---|---|---|
| Free plan | The lab stays on the free Personal plan and starts to use no paid feature. | D-0043 rules 1 and 2 |
| Policy in code | The tailnet policy and the connector are in `hosts/terraform/home/tailnet-policy/` and `hosts/terraform/home/tailnet/`, applied by the pipeline, so they can be replayed into another coordination server. | D-0043 rule 3, [Run the tailnet policy as a pipeline job](../runbooks/run-the-tailnet-policy-as-a-pipeline-job.md) |
| Nothing only Tailscale holds | No secret, address plan or identity lives only in Tailscale. | D-0043 rule 4 |
| Other ways in | The agent box keeps its lifeline to the Proxmox host, and break-glass access stays available without the tailnet. | D-0043 rule 5, [Set up the box lifeline](../runbooks/set-up-the-box-lifeline.md), [Use break-glass access](../runbooks/use-break-glass-access.md) |

The lab's one tailnet route is the remote-access container on the Proxmox host ([Set up the tailnet client](../runbooks/set-up-tailnet-client-in-ct-900.md)). If the host is down, that route is down too.

**Way off.** Headscale (BSD-3-Clause) on a lab VM, with the same Tailscale clients pointed at it by `--login-server` and the policy file replayed. NetBird is not an exit, because it holds features back from its self-hosted edition (D-0043, Exit path).

## The VPS on the tailnet: zero-trust narrow-port boundary

The VPS outside the home is a tailnet device tagged `tag:vps`. It holds zero lab admin credentials, zero lab secrets, zero SSH (`tcp:22`) into any lab host, zero broad LAN or VLAN subnet reach, and zero access to lab management planes (Proxmox, OPNsense WebGUI, OpenBao, Kubernetes API) (D-0046 rule 3). By default, `hosts/terraform/home/tailnet-policy/` renders zero grants from `tag:vps`. When explicitly opted in through the private `tailnet-policy` tfvars, `tag:vps` gets only `/32` host-pinned, port-pinned grants:

```mermaid
flowchart LR
  C1[c1 apps] --> EG[vps-egress pod on c1<br/>own tailnet tag, no lab secret]
  EG -->|named app ports only| VPS[VPS apps<br/>tag:vps]
  VPS -->|opt-in /32 tcp:443| LLM[Local inference host<br/>Caddy HTTPS + Bearer-gated]
  VPS -->|opt-in /32 tcp:443| GW[c1 Gateway<br/>OIDC/Bearer-gated APIs]
  VPS -->|opt-in /32 udp/tcp:53| DNS[OPNsense Unbound<br/>Split DNS only]
  VPS -.->|denied by policy tests| LAB[SSH 22, Proxmox 8006,<br/>OPNsense WebGUI, OpenBao, k8s API]
```

- From c1 toward the VPS (D-0046 rule 16): a dedicated egress proxy pod on c1, `apps/vps-egress`, with its own tailnet identity and tag, no lab secret and no Kubernetes credential, reaches only the VPS apps' own granted ports (`tcp:3100`, `tcp:20128`, `tcp:18789`), and `tag:vps` is denied every port back on `tag:c1-vps-egress`.
- From the VPS toward the lab (D-0046 rule 3, off by default): `vps_lab_llm_targets` opens only `tcp:443` on `/32` local inference targets (Caddy HTTPS fronting loopback-only `llama-server` and `system1-server`, keeping plaintext `80`, `8080` and `8082` denied); `vps_lab_gateway_targets` opens only `tcp:443` on `/32` c1 Gateway targets for OIDC-protected `hub-mcp` and Central Hub APIs; and `vps_lab_dns_targets` optionally opens only `udp:53` and `tcp:53` on the `/32` private Unbound resolver so Tailscale Split DNS queries traverse the subnet router (`tag:connector`). Plan preconditions and policy `tests` keep SSH (`22`), Proxmox (`8006`, `443`), OPNsense WebGUI (VLAN `.1` `443`, `8443`), OpenBao (`8200`) and the Kubernetes API (`6443`) denied.
- On the VPS, the granted apps listen on the tailnet address for those ports only, never on the public address.
- `tag:agent` and `tag:agent-box` reach `tag:vps` on SSH only, as `deploy`. On `tag:agent-box`, `autogroup:admin` reaches Tailscale SSH as `claude` (automated sessions) and `admin` (break-glass and controller runs), while policy tests keep `tag:agent` and `tag:vps` denied agent-box Caddy `443` and raw control-plane ports (`3773`, `4773`, `6768`) per STD-0007.

How the apps on the VPS are laid out is on [Secrets and the VPS](secrets-and-vps.md).

## Sources

- In this repository: D-0028, D-0040, D-0043, D-0045 and D-0046 in [decisions/](../decisions/README.md), [STD-0002](../standards/0002-ip-address-plan.md), [STD-0006](../standards/0006-free-and-open-source-components.md), [STD-0007](../standards/0007-reverse-proxy-and-private-https.md), and the runbooks linked above.
- Upstream: [cert-manager: DNS01](https://cert-manager.io/docs/configuration/acme/dns01/), [Let's Encrypt: About](https://letsencrypt.org/about/), [Headscale](https://github.com/juanfont/headscale).
