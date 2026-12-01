---
record: D-0046
batch: RB-0230 (2026-11-14), the drafting agent's reads and measurements for the VPS apps, between 08:23 and 10:45 UTC; with RB-0234 (2026-11-18, 06:11 to 06:21 UTC) for the proposed rebuild login
researched: 2026-11-14 to 2026-11-18
method: each project's licence file and README read from its repository; official docs pages opened; GitHub issue and code searches; package listings and network state measured on the VPS over Tailscale SSH; Proxmox and OpenBao source read; for RB-0234, central-hub main read at 279c726 and the VPS checked over Tailscale SSH, with no vendor page opened
checks: "RB-0230 and RB-0234 had no independent research check. Three council threads and the reviewer thread checked the design; a reviewing agent checks this file against it"
---

# Evidence for D-0046: OmniRoute, OpenClaw and Hermes Agent on the VPS

This file summarises the research behind D-0046. It adds nothing the research did not find.

## Question

Can OmniRoute, OpenClaw and Hermes Agent run on the owner's VPS as FOSS with no paid feature, without reaching the lab and without a key on a host where agent sessions are root, and how does each key get there?

## Findings

1. **Licences.** OpenClaw: MIT, "Copyright (c) 2026 OpenClaw Foundation" [1]. Hermes Agent: MIT, "Copyright (c) 2025 Nous Research" [2]. OmniRoute: MIT [3] (measured, each LICENSE file read). OmniRoute's repository is `cheaper-inference/OmniRoute`; its README still links the old path `diegosouzapw/OmniRoute`, which GitHub's repository search no longer finds while its file URLs still answer, so it moved (measured, 2026-11-14 09:35 UTC).
2. **Paid editions.** OpenClaw's README says it "has no paid tier, hosted service, or token" [1]. Nous Portal is a paid subscription that bundles hosted tools; the agent also runs with the user's own keys [2]. No commercial or enterprise licence text in OmniRoute's code (code search, 0 hits) [3]. (sourced and measured) Rule 21 for these "no paid edition" claims: a web search, a GitHub issue and code search, and each project's docs were done; a hands-on check was not done, because nothing is installed.
3. **Memory.** OpenClaw's DigitalOcean guide runs it on 1 GB and says to move to 2 GB on out-of-memory [4]; two open issues report the gateway growing to about 3 GB and about 1 GiB over days [5]. OmniRoute's Docker guide asks at least 2 GiB for light use and at least 10 GiB for one coding agent [6]. Hermes Agent's docs give no figure; a third-party guide quotes 2-4 GB [7]. (sourced)
4. **Ports.** OpenClaw's gateway listens on 18789 on loopback by default [4]; OmniRoute on 20128 with `APP_BIND_HOST` defaulting to 127.0.0.1, and its guide warns that `0.0.0.0` with `REQUIRE_API_KEY=false` exposes an anonymous proxy [6]. (sourced)
5. **Redis and Valkey.** Redis 8 is under RSALv2, SSPLv1 or AGPLv3 [8] (measured), and Redis Software holds back Active-Active, Flex and Redis Data Integration [9] (sourced). Valkey is BSD-3-Clause [10] (measured). OmniRoute's Redis vector store names "standard Redis / Valkey instances" [3] (measured).
6. **Packages on the VPS.** AlmaLinux 10 appstream has `podman` 5.8.2, `valkey` 8.0.11, `catatonit` 0.2.1 and `nodejs24` 24.22.1; none is installed (measured, `dnf list`, 2026-11-14 08:38 and 09:18 UTC). OpenClaw needs Node `>=24.16.0 <25 || >=26.1.0` [11] (measured, `npm view`).
7. **OpenClaw's Podman sandbox.** `sandbox.backend: "podman"` uses the native CLI; rootless Podman is supported with a nonzero sandbox user; the host needs `catatonit`; "Browser sandboxing is not supported by Podman"; a containerized gateway "creates sibling sandboxes through the host's local Podman engine" [12]. (sourced)
8. **Tailnet policy.** No grant has `tag:vps` as source; `tag:agent` and `tag:github-actions` may log in to `tag:vps` as root; the box's tag has no destination and a test denies it `tag:vps:22` [13] (measured, `main` at acd2842). Nothing else in this repository names `tag:github-actions` (measured, `grep -rl`, in central-hub only; other repositories and the tailnet's device list were not checked).
9. **Tailscale Serve.** Serve "requires you to enable HTTPS certificates in your tailnet" [14]; enabling them publishes machine names and the tailnet DNS name on a public ledger [15] (sourced). `CertDomains` is empty on the VPS and on an agent node (measured, 09:18 UTC), so they are off.
10. **SSH tests.** The policy file's `sshTests` take `src`, `dst`, `accept`, `check` and `deny`, and the tailnet rejects a policy whose tests fail [16]. (sourced)
11. **Repositories.** GitHub's list of endpoints for installation access tokens includes `POST /user/repos` [22], under the "Repository creation" permission [23] (sourced). A request to let a GitHub App installation token create a repository in a personal account is open with no answer [17] (sourced). Whether the app installed here holds that permission was not read, and no repository was created to test it. The agents' session tools may not create a repository (session rules; not tried). So: no route found, not "can't".
12. **OpenBao's web UI.** It is on with `ui = true`, served at `/ui/` on the listener's port, and lets a user create, read, update and delete secrets [18] (sourced). This repository's OpenBao role sets `ui = true` and listens on 443 [19] (measured). D-0038 gives machine logins only (AppRole and JWT) and says the dev store holds nothing of value [20] (sourced).
13. **Anthropic's terms.** Anthropic "does not permit third-party developers ... to route requests through Free, Pro, or Max plan credentials" [21]. (sourced)
14. **Tailscale SSH.** Tailscale SSH authenticates the connection "using Tailscale node keys" and lets the SSH client skip further proof [24] (sourced), so the login belongs to the node, not to a program on it.

## Findings for the proposed rebuild login

RB-0234 asked whether the VPS can be a rebuild jump box for the lab without giving the internet-facing apps a route into the lab. The record keeps that design as proposed only.

15. **The owner's ask.** The VPS serves as another jump box if Proxmox goes down (cmsg_01X43rfNYp4H1dL1V2dkfkwNXDyf8bn8y8AKU2K7JFBKhu, 2026-11-18 06:04:55 UTC) (read).
16. **The VPS then.** AlmaLinux 10.2, 4 vCPU, 15 GiB; port 22 and the tailnet's own ports listen; the host layer is applied, so users `omniroute`, `openclaw` and `hermes` have working rootless Podman [25] (measured over Tailscale SSH, 06:12 to 06:15 UTC).
17. **The only lab route.** The lab's tailnet connector is CT 900, made by `hosts/terraform/home/remote-access` as a container on the Proxmox host [26] (read). When the host is down it is down.
18. **The policy then.** No grant had `tag:vps` as source; `tag:agent` reached the Proxmox host's port 22 through the connector; the box's tag had no destination of its own [13] (read at 279c726). Tailnet grants and SSH rules name device tags, which is why a second login with its own tag needs a second node.
19. **Local proxy ports.** A userspace `tailscaled`'s SOCKS5 or HTTP proxy listens on TCP, which any local user can open (reviewer's point, not tested); the design uses `tailscale --socket ... nc` instead.
20. **SSH rules then.** `tag:github-actions` and `tag:agent` held `autogroup:nonroot` on `tag:vps`, which would include the new user [13] (read at 211fcfc).
21. **Not measured.** That a second `tailscaled` in userspace mode runs on this VPS, that the lab has an always-on device outside Proxmox, and that such a device can sit on the host's management network. The proposed drill is the test.

## Not checked

- Nothing was installed; every figure about the apps' behaviour on this host is from their docs and issues.
- The VPS's own firewall: a step of the owner's, not part of this record.
- Hermes Agent's ports (8642, 9119) come from a third-party guide only [7].

## Sources

1. <https://github.com/openclaw/openclaw>
2. <https://github.com/NousResearch/hermes-agent>
3. <https://github.com/cheaper-inference/OmniRoute>
4. <https://docs.openclaw.ai/install/digitalocean.md>
5. OpenClaw issues #195497 and #184843, <https://github.com/openclaw/openclaw/issues>
6. <https://raw.githubusercontent.com/cheaper-inference/OmniRoute/HEAD/docs/guides/DOCKER_GUIDE.md>
7. <https://fast.io/resources/hermes-agent-docker-deployment-production/>
8. <https://github.com/redis/redis/blob/unstable/LICENSE.txt>
9. <https://redis.io/compare/oss-vs-enterprise/>
10. <https://github.com/valkey-io/valkey/blob/unstable/COPYING>
11. <https://www.npmjs.com/package/openclaw>
12. <https://docs.openclaw.ai/gateway/sandboxing/podman-backend.md>
13. [`hosts/terraform/home/tailnet-policy/policy.hujson.tftpl`](../../hosts/terraform/home/tailnet-policy/policy.hujson.tftpl)
14. <https://tailscale.com/docs/features/tailscale-serve.md>
15. <https://tailscale.com/docs/how-to/set-up-https-certificates>
16. <https://tailscale.com/docs/reference/syntax/policy-file.md>
17. <https://github.com/orgs/community/discussions/116331>
18. <https://openbao.org/docs/configuration/ui/>
19. [`hosts/ansible/roles/openbao/templates/openbao.hcl.j2`](https://github.com/jonhill90/central-hub/blob/d5b8d16508903a8ee9a1f8e397a1331f7b853ec9/hosts/ansible/roles/openbao/templates/openbao.hcl.j2), at the last commit that holds it
20. [D-0038](../decisions/0038-run-openbao-on-its-own-vm-as-the-secrets-store-with-sops-for-bootstrap-files.md), rules 3 to 6
21. <https://code.claude.com/docs/en/legal-and-compliance>
22. <https://docs.github.com/en/rest/authentication/endpoints-available-for-github-app-installation-access-tokens>
23. <https://docs.github.com/en/rest/authentication/permissions-required-for-github-apps>
24. <https://tailscale.com/docs/features/tailscale-ssh>
25. [`docs/runbooks/set-up-the-vps-app-host.md`](../runbooks/set-up-the-vps-app-host.md)
26. [`docs/runbooks/set-up-tailnet-client-in-ct-900.md`](../runbooks/set-up-tailnet-client-in-ct-900.md)
