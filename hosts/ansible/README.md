# hosts/ansible

Ansible code that configures the Proxmox host's network and safety net (host firewall, backups, notifications) and the OPNsense firewall's settings.

## What it builds

| Playbook | Role | What it sets |
|---|---|---|
| `playbooks/proxmox-host.yml` | `proxmox_network` | Tag `vmbr1`: bridge vmbr1 with no ports, VLAN-aware 2-4094, and a fixed MAC. A bridge with no ports otherwise gets an all-zero MAC, and then the SDN's VLAN devices on it can't come up. Tag `mgmt`: the host's address on VNet mgmt, with no gateway. The host's home LAN address on vmbr0 is checked after every reload and never changed. |
| `playbooks/opnsense.yml` | `opnsense_lab` | VLANs 10, 20, 30 and the tenant lab VLAN 60 on the trunk port, and their interface slots with the `.1/24` gateway address. DHCP pools `.100` to `.199` on VLANs 10, 30 and 60 only, ending before the `.224/27` load-balancer reserve. Four rules per lab VLAN: block the home LAN, allow ping and DNS to the firewall, allow everything that isn't RFC 1918. An Unbound host override `opnsense.<zone>` pointing at the mgmt gateway, plus the lab names in `opnsense_lab_host_overrides`: the c1 API name, and the wildcard `*.apps.c1.prod.<zone>` (host `*` with `subdomain: apps.c1.prod`) pointing at the c1 Gateway. Tag `dns_proof`: asks the DNS server for every one of those names with `dig` on the controller and fails on a wrong answer (skipped in check mode). On WAN: home LAN to the mgmt gateway on tcp 443, tcp/udp 53 and ping, and private sources no longer blocked. A VLAN with `tailnet: false` in the VLAN file (the tenant lab VLAN) also gets a block rule to `100.64.0.0/10` before its internet rule, and, with `mgmt_pass: false` in its settings, no management VLAN pass rule; the role stops if `mgmt_pass` is not set for such a VLAN. Tag `agent_box`, with `opnsense_lab_agent_box` set: two pass rules from the agent box's address only, to the Proxmox API (tcp 8006 on the host's mgmt address) and c1's API (tcp 6443); unset, they are removed. Tag `store_admin`, with `opnsense_lab_store_admin` set: one pass rule from the agent box's address only to the secrets store's admin address on tcp 443 (D-0062); unset, it is removed. |
| `playbooks/k8s-gateway.yml` | `k8s_gateway` | Tag `gateway`: one shared Cilium Gateway `apps` in namespace `gateway` for `*.apps.c1.prod.<zone>`, HTTP on port 80, at the pinned address `k8s_gateway_address` from the load-balancer pool, and tcp 80 in the nodes' `lab` firewalld zone. Tag `smoke`: an echo app and its HTTPRoute, called from the Proxmox host through the Gateway address, a 404 check, a DNS check from the worker, then deleted. Needs `playbooks/k8s.yml` first, which applies the Gateway API CRDs and turns on Cilium's Gateway API controller. With `k8s_gateway_https: true` (BUILD-PATH S12), also an HTTPS listener on 443 with the certificate Secret `apps-tls`, and tcp 443 in the same zone; the run stops if that Secret doesn't exist yet. |
| `playbooks/k8s-certs.yml` | `k8s_certs` | Tag `certmanager`: cert-manager v1.21.3 by Helm, from the chart file checked against its SHA-256, with its CRDs, Gateway API support, and public resolvers for the DNS-01 check. Tag `issue`, only with `k8s_certs_issue: true`: the Cloudflare token as a Secret, ClusterIssuers `letsencrypt-staging` and `letsencrypt-prod` (DNS-01 at Cloudflare for the zone), and Certificate `apps` for `*.apps.c1.prod.<zone>` in namespace `gateway` from `k8s_certs_issuer`; with it false, those are removed. Tag `labca`, only with `k8s_certs_lab_ca: true`: the lab CA's c1 intermediate restored from two files on the controller into Secret `lab-ca`, and ClusterIssuer `lab-ca` (D-0028); with it false, they are removed. Tag `nodetrust` (also run by `labca`): role `k8s_node_trust` puts the lab root in every node's trust store while `k8s_certs_lab_ca` is true, and removes it when false. Tag `smoke`: an echo app on the HTTPS listener, called from the Proxmox host, then deleted. See [Certificates on c1](#certificates-on-c1). |
| `playbooks/k8s-gitops.yml` | `k8s_gitops` | Tag `install`: the GitOps engine on c1 (BUILD-PATH S13) from its pinned upstream manifest, checked against a sha256 in `vars/main.yml`, with no git credential. `k8s_gitops_engine` (flux, argocd or argocd-core) has no default: it is the owner's choice (TASK-0021). For Flux the image automation controllers are dropped (Activation gate item 6). Tag `source`: points the engine at `hosts/kubernetes/home/c1/` in this repository over anonymous HTTPS; it runs only with `k8s_gitops_source_enabled: true`, which waits for the Activation gate. Tag `ui`, with `k8s_gitops_ui_route: true`: the Argo CD web UI at `https://argocd.apps.c1.prod.<zone>/` through the shared Gateway, then a proof from a node. See [Argo CD web UI on c1](#argo-cd-web-ui-on-c1). |
| `playbooks/k8s-secrets.yml` | `k8s_secrets` | Tag `eso`: External Secrets Operator by Helm (BUILD-PATH S14), chart 2.14.0, the first that lists Kubernetes 1.37; the role stops before 2026-11-06, when that chart is two weeks old (STD-0003). Tag `store`: namespace `secret-source`, seeded by hand from the password manager, and one ClusterSecretStore `c1` on ESO's Kubernetes provider that reads only that namespace. No secret values come from this repository. |
| `playbooks/k8s-observability.yml` | `k8s_observability` | Metrics and logs on c1 (BUILD-PATH S15), all agent picks (`../AGENT-PICKS.md`). Tag `metrics_server`: metrics-server so `kubectl top` works. Tag `metrics`: kube-prometheus-stack in namespace `monitoring` (Prometheus Operator, Prometheus, Grafana, kube-state-metrics, node-exporter). Tag `logs`: Loki in monolithic mode and one Alloy pod in namespace `logging`. Tag `route`: Grafana at `https://grafana.apps.c1.prod.<zone>/` through the shared Gateway, with a proof from a node. Tag `proof`: `kubectl top`, Prometheus's up and down targets, and Loki log lines from `kube-system`. Each Helm release goes through role `k8s_helm_release`, and the route through role `k8s_app_route`. See [Metrics and logs on c1](#metrics-and-logs-on-c1). |
| `playbooks/k8s-identity.yml` | `k8s_identity` | Sign-in for lab apps on c1 (BUILD-PATH S15) with Keycloak (D-0025). Tag `operator`: the Keycloak operator from its pinned upstream files, checked against a sha256 each, in namespace `identity`. Tag `secrets`: the values file's passwords and client secrets into Secrets, each app's client secret into its own namespace. Tag `database`: PostgreSQL on a static local volume on the first worker. Tag `keycloak`: Keycloak and realm `lab` as code (groups, users, and the clients of Grafana, Argo CD and Jellyfin), imported again when it changes. Passwords and client secrets come from `~/.config/central-hub/identity.env` on the controller, which the role fills on its first run. Tag `route`: `https://sso.apps.c1.prod.<zone>/` through the shared Gateway, proved by the realm's OIDC discovery document. See [Sign-in on c1](#sign-in-on-c1). |
| `playbooks/k8s-storage.yml` | `k8s_storage` | Persistent volumes on c1 (BUILD-PATH S17), all agent picks (`../AGENT-PICKS.md`). Tag `disk`: on each node that has the empty data disk from `terraform/home/k8s` (`data_disk_gb`), ext4 on it only while `blkid` sees nothing, mounted by UUID at `/var/lib/c1-data` with `nofail`, and node label `central-hub/data-disk=true`. Tag `provisioner`: the Local Path Provisioner v0.0.37 from its upstream deploy file, images pinned by digest, and default StorageClass `local-path` (reclaim `Retain`, only on labelled nodes). Tag `proof`: a claim, a pod that writes and reads a file, then the claim, volume and folder removed. See [Storage on c1](#storage-on-c1). |
| `playbooks/k8s-jellyfin.yml` | `k8s_jellyfin` | Jellyfin 12.2 on c1 (BUILD-PATH S17), the first app on c1's storage, all agent picks (`../AGENT-PICKS.md`). Tag `app`: namespace `media`, one pod with `/config` and `/media` on claims from the default StorageClass and `/cache` in an `emptyDir`, and its Service. Tag `route`: `https://jellyfin.apps.c1.prod.<zone>/` through the shared Gateway, proved by the server's `/health` page. See [Jellyfin on c1](#jellyfin-on-c1). |
| `playbooks/k8s-backup.yml` | `k8s_backup` | Off-box backups of c1 (TASK-0194, TASK-0094), all agent picks (`../AGENT-PICKS.md`, picks 144-152). Tag `install`: restic 0.19.1 on every node and etcd 3.7.2's `etcd`, `etcdctl` and `etcdutl` on the control plane, each from its release checked against a SHA-256, in `/usr/local/libexec/central-hub-backup`, with the backup and restore-test scripts. Tag `timers`, with `k8s_backup_enabled: true`: the private env file copied to the nodes and three systemd timers (etcd 02:10, volumes 02:25, restore test Sundays 04:30). Tag `drill`, with `k8s_backup_drill: true`: back up now, run the restore tests, fail unless they pass. With `k8s_backup_sftp: true` (pick 262) it also runs role `proxmox_restic_sftp` on the Proxmox host between a play that makes each node's ssh key and the backup play. See [Backups of c1](#backups-of-c1). |
| `playbooks/k8s-backup.yml`, `playbooks/k8s-restore.yml` | `proxmox_restic_sftp` | The Proxmox host as c1's restic target (pick 262), with nothing installed: users `c1backup` (read and write) and `c1restore` (`internal-sftp -R`, read-only, in `c1backup`'s group), chrooted to `/mnt/hdd-backup/restic` by an sshd drop-in, key only, no shell, tty or forwarding; each node's key only from its own address (`restrict,from=`), root refused from those addresses; checks the HDD is mounted first and proves sshd's effective settings with `sshd -T`. Tested end to end against a stand-in host by `.github/hosts-check/tests/test_backup_sftp.sh`. See [The Proxmox host](../../docs/runbooks/back-up-c1-off-box.md#the-proxmox-host). |
| `playbooks/tailnet-connector.yml` | `tailnet_connector` | CT 900, the tailnet connector, through the Proxmox host with `pct exec` and `pct push`: a systemd unit `central-hub-lab-route` that routes the lab range through the mgmt gateway on `eth1`, and `tailscale set --advertise-routes` with every lab VLAN plus `tailnet_connector_extra_routes`. Checks IP forwarding first and the route last. `terraform/home/tailnet` then turns the routes on and adds split DNS. See [the lab DNS runbook](../../docs/runbooks/set-up-lab-dns.md). |
| `playbooks/agent-box.yml` | `agent_box` | The agent box, VM 258 ([runbook](../../docs/runbooks/set-up-the-agent-box.md)). Tag `hostname`: its STD-0001 hostname, kept across reboots by a cloud-init drop-in. Tag `tailscale`: the Tailscale client from pkgs.tailscale.com at a pinned version (the join is a runbook step). Tag `users`: user `claude` for sessions with no extra groups, system user `keys`, and `/etc/agent-keys/` (0700, files 0600, owned by `keys`). Tag `ca`: each PEM in `agent_box_ca_files` (the public lab root, checked on the controller to be a certificate with no private key) added to the system trust store. Tag `wrappers`: OpenTofu at CI's version checked against its SHA-256, the `keys` user's checkout of this repository, root-owned wrappers in `/usr/local/libexec/agent-box/`, front scripts in `/usr/local/bin/`, and `/etc/sudoers.d/agent-box` with one line per wrapper, checked by `visudo`. Tag `settings`: `/etc/claude-code/managed-settings.json` with the hard deny rules. Tag `verify`: `claude` can't open the key folder, sudo lets it run only the wrappers, `/etc/hosts` repeats nothing, and `agent_box_tls_check_url` loads with certificate checks on. |
| `playbooks/proxmox-safety.yml` | `proxmox_notify` | Tag `notify`: a notification matcher `central-hub-errors` that sends every notification of severity error (failed backup jobs, HA fencing, other system errors) to one target. Until an endpoint is picked, the target is `central-hub-off`, a sendmail target that is switched off, so nothing new is sent. Proxmox's own default matcher and `mail-to-root` are left alone. |
| `playbooks/proxmox-safety.yml` | `proxmox_backup` | Tag `backup`: the empty HDD becomes directory storage `hdd-backup` (content backup only), through Proxmox's own Disks > Directory API: one GPT partition, ext4, a systemd mount unit at `/mnt/pve/hdd-backup` by UUID. It runs only while the disk has no partition, filesystem or signature; a disk with one ext4 partition and the storage present is left as it is (the home lab's, mounted by `fstab` at `/mnt/hdd-backup`; see [Backups](#backups)). Then backup job `nightly-guests` in `/etc/pve/jobs.cfg`: VMs 100, 200, 201 and CT 900, daily at 03:00, snapshot mode, zstd, keep-last 3 and keep-daily 7, repeat missed. |
| `playbooks/proxmox-safety.yml` | `proxmox_firewall` | Tag `firewall`: Proxmox's own firewall at datacenter and host level only. Inbound DROP; SSH 22, the GUI/API 8006, and 443 and 80 (the proxy in front of 8006, role `proxmox_proxy`) only from IPSet `management` (the home LAN range and VNet mgmt); ICMP and ICMPv6 from anywhere; outbound ACCEPT. Guest firewalls stay off. Two runs: the switch off first, then on, with a dead-man timer (see [Host firewall](#host-firewall)). |
| `playbooks/proxmox-cert.yml` | `proxmox_cert` | Tag `cert`: the Proxmox host's web UI certificate from ClusterIssuer `lab-ca` on c1 (D-0028 rule 5). A Certificate in namespace `host-certs` for `proxmox_cert_names`, read back on c1's first control-plane node, set on the host with `pvenode cert set` when its fingerprint differs; the lab root goes into the host's trust store. cert-manager renews on c1, so run it at least every 30 days. |
| `playbooks/proxmox-proxy.yml` | `proxmox_proxy` | Tag `proxy`: Apache httpd from Debian at a pinned version on the Proxmox host, serving the web UI on 443 with the certificate `proxmox_cert` set and proxying to `pveproxy` on 127.0.0.1:8006 (`upgrade=websocket` for the console, packets flushed, one-hour timeout), port 80 redirecting to the first name, and a systemd drop-in so it waits for `pve-cluster`. Port 8006 stays. It installs apache2 without starting it (masked, a `policy-rc.d` that denies starts while apt runs, then disabled), then moves 443 and 80 from nginx once, as its own systemd unit that rolls back to nginx if a proof fails or the unit is stopped (`proxmox_proxy_cutover: false` installs and leaves nginx serving). Ends with a proof: front page 200, API 401, a WebSocket upgrade reaching `pveproxy`, the redirect; it reloads gracefully when a renewed certificate is on disk. Tested against a stand-in host by `.github/hosts-check/tests/test_proxy.sh`. See [Serve the Proxmox web UI on port 443](../../docs/runbooks/serve-proxmox-on-443.md). |
| `playbooks/proxmox-host-key.yml` | (none) | The agent box's Proxmox host job key: one line in `/etc/pve/priv/authorized_keys`, `restrict,from="<box lifeline address>"` with the key the agent_box role made and fetched (tag `proxmox_host_inventory`). A run from the controller, listed in [Serve the Proxmox web UI on port 443](../../docs/runbooks/serve-proxmox-on-443.md) (D-0041 rule 3); `-e proxmox_host_key_state=absent` takes it away. Tested against a stand-in host by `.github/hosts-check/tests/test_proxmox_host_job.sh`. |
| `playbooks/proxmox-sso.yml` | `proxmox_sso` | Tag `sso`: sign-in to the Proxmox web UI through Keycloak on c1 ([runbook](../../docs/runbooks/sign-in-to-proxmox-through-keycloak.md)). Proxmox's own OpenID Connect realm `sso` (issuer `proxmox_sso_issuer`, client `proxmox` from role `k8s_identity`, its secret read from the controller's `identity.env`), user names from `preferred_username`, users made on first sign-in, groups `lab-admins-sso` (Administrator on `/`) and `lab-viewers-sso` (PVEAuditor) from the `groups` claim. Checks the host reaches Keycloak with normal certificate checks first, and ends with a proof that Proxmox builds a sign-in link to Keycloak. root@pam is not touched |
| `playbooks/opnsense-cert.yml` | `opnsense_cert` | Tag `cert`: OPNsense's web GUI certificate from ClusterIssuer `lab-ca` on c1 (D-0028 rule 5), through the OPNsense API from the controller: the lab root and the c1 intermediate added under System > Trust > Authorities, the issued certificate written over the one the web GUI uses when the served fingerprint differs, then a web GUI restart. The API key needs System: Trust: Authorities, System: Trust: Certificates and Status: Services. Issuing is shared with `proxmox_cert` through role `lab_host_cert`. |
| `playbooks/controller-trust.yml` | `controller_trust` | Tag `trust`: copies the Proxmox host's own CA (`/etc/pve/pve-root-ca.pem`) to the controller and adds it to the macOS System keychain, trusted for TLS only, so OpenTofu verifies the host's API certificate. It asks for the Mac password once (`--ask-become-pass`); a second run finds the CA by its SHA-256 and changes nothing. See [Proxmox CA on the controller](#proxmox-ca-on-the-controller). |

The OPNsense role uses the `oxlorg.opnsense` collection, which calls the OPNsense API from the controller. The mgmt VLAN and its LAN slot are made at the console before the API can be reached, so the role leaves them alone.

## Private values

`inventories/home/hosts.example.yml` is the inventory template for the home place (one `inventories/<place>/` per place, matching `terraform/<place>/`). Every blank in it is a private value, filled from the secret store at run time. Save the filled-in copy as `inventories/home/hosts.yml` (git-ignored) and pass `-i inventories/home/`, so Ansible also loads `group_vars/all/vlans.yml`, the one shared VLAN file that `terraform/home/network` reads too. The roles stop with an error if a private value is missing, because the roles give these values no default.

## Run it

```sh
pip install -r requirements.txt
ansible-galaxy collection install -r requirements.yml -p ./collections
ansible-playbook -i <filled-in inventory> playbooks/proxmox-host.yml --tags vmbr1 --check --diff
ansible-playbook -i <filled-in inventory> playbooks/opnsense.yml --check --diff
```

Run each playbook with `--check --diff` first: against the running lab it should report no changes. The order with Terraform is in [../README.md](../README.md).

Checked so far: `ansible-playbook --syntax-check` passes for every playbook, and `ansible-lint` passes the production profile. Its only warnings say that the API connection arguments are missing, because they are set once in the playbook, not in each task. It has never run against the lab. `proxmox-safety.yml` was also run end to end against stand-in commands on a test machine (check mode, both firewall runs, a second run with no changes, the disk guard), not against Proxmox.

## Secrets at rest on c1

`playbooks/k8s.yml` (role `k8s_control_plane`, tag `encryption`, runbook step 8a) makes the API server store Secrets in etcd encrypted with secretbox, with plain storage (`identity`) kept only to read Secrets written before. The key is 32 random bytes, base64, in a 0600 file on the controller; the filled-in inventory names the file in `k8s_control_plane_encryption_key_file`. Make it once and keep a copy in the password manager, because a restored etcd backup can't be read without it:

```sh
mkdir -p ~/.config/central-hub && (umask 077; head -c 32 /dev/urandom | base64 > ~/.config/central-hub/c1-secrets-encryption.key)
```

The run stops if the file is missing, empty, not mode 0600 or 0400, or not 44 base64 characters. On the node the key sits in `/etc/kubernetes/enc/encryption-config.yaml` (mode 0600), written with `no_log`. The role adds the flag and its folder to kubeadm's own `ClusterConfiguration` (ConfigMap `kube-system/kubeadm-config`), so `kubeadm upgrade` keeps them, and writes the API server manifest from it with `kubeadm init phase control-plane apiserver`; a new cluster gets both from `kubeadm init`'s config file. Then it writes every Secret again and reads every one straight from etcd: each value must start with `k8s:enc:secretbox:v1:`. It never changes the key: if the node holds a different one, it stops (rotation is a separate job).

On the running c1, run only this part (`--limit` skips the workers play, whose join command comes from a task this tag skips):

```sh
ansible-playbook -i inventories/home/ playbooks/k8s.yml --tags encryption --limit k8s_control_plane --check --diff
ansible-playbook -i inventories/home/ playbooks/k8s.yml --tags encryption --limit k8s_control_plane
```

## Certificates on c1

`playbooks/k8s-certs.yml` (role `k8s_certs`, runbook step 10b) gets one Let's Encrypt certificate for `*.apps.c1.prod.<zone>` and puts it on the shared Gateway's HTTPS listener. Only the label `apps.c1.prod` reaches the public Certificate Transparency logs, never an app's name. It needs [Secrets at rest on c1](#secrets-at-rest-on-c1) first: the `issue` tag stops if the API server has no encryption config, and reads the token back from etcd to check it is stored encrypted.

Values in the filled-in inventory (the template has them):

| Variable | What it is |
|---|---|
| `k8s_certs_zone` | The public zone at Cloudflare; the template sets it to `k8s_gateway_zone`. |
| `k8s_certs_acme_email` | The ACME account's contact address. |
| `k8s_certs_cloudflare_token_file` | A 0600 file on the controller holding a Cloudflare API token for this zone only, with Zone / DNS / Edit and Zone / Zone / Read (cert-manager's Cloudflare page). `tofu apply` in [../terraform/home/certificates/](../terraform/home/certificates/) makes the token and writes this file, so run it first and give it the same path ([../terraform/README.md](../terraform/README.md#homecertificates-the-cert-manager-token)). The run stops if the file is missing, empty or not 0600. |
| `k8s_certs_issue` | `false` until you want Let's Encrypt to be asked. With `false` nothing talks to Let's Encrypt, and a run removes the token, the issuers and the Certificate (the issued Secret stays). |
| `k8s_certs_issuer` | `letsencrypt-staging` first, then `letsencrypt-prod`; `lab-ca` to move the Gateway's certificate to the lab's own CA. |
| `k8s_certs_lab_ca` | `true` to restore the lab CA (D-0028). The `labca` tag also runs with `issue`, before the Certificate. |
| `k8s_certs_lab_ca_cert_file` | A file on the controller with c1's intermediate and the root after it: `~/.config/central-hub/lab-ca/c1-intermediate-chain.crt` ([create-lab-root-ca](../../docs/runbooks/create-lab-root-ca.md)). |
| `k8s_certs_lab_ca_key_file` | A 0600 file on the controller with the intermediate's key: `~/.config/central-hub/lab-ca/c1-intermediate.key`. The run stops if it is not 0600. |
| `k8s_gateway_https` | `true` once the certificate is issued: the Gateway gets its HTTPS listener and the nodes open tcp 443. |

Set the switches in the inventory rather than with `-e`: a later run without them removes what they made.

## Argo CD web UI on c1

`playbooks/k8s-gitops.yml --tags ui` (role `k8s_gitops`) serves the Argo CD web UI at `https://argocd.apps.c1.prod.<zone>/` through the shared Gateway `apps`, so the owner opens it by name, with no `kubectl port-forward`. The lab's wildcard DNS override already sends the name to the Gateway. It needs [Certificates on c1](#certificates-on-c1) first: the run stops if `k8s_gateway_https` is false, the Secret `gateway/apps-tls` is missing or the Gateway's `https` listener is not programmed.

- TLS ends at the Gateway with the wildcard certificate. Argo CD's server then runs with `server.insecure: "true"` in ConfigMap `argocd/argocd-cmd-params-cm`, so the Gateway talks plain HTTP to Service `argocd-server` port 80 inside the cluster (Argo CD's "Gateway API Example"). The run restarts `argocd-server` only when that value changes, because the server reads it once at start.
- HTTPRoute `argocd/argocd-ui` attaches only to the `https` listener (`sectionName: https`). HTTPRoute `argocd/argocd-ui-redirect` on the `http` listener answers `301` to `https://` for that name only; it has no backend. The Gateway's listeners already allow routes from every namespace (`from: All`), so the Gateway is unchanged.
- The run ends with a proof from the first worker: the name resolves to the Gateway's address, `https://argocd.apps.c1.prod.<zone>/` returns `200` with Argo CD's page, and plain HTTP returns the `301`. The certificate is verified against the node's trust store when it comes from `letsencrypt-prod`; with `letsencrypt-staging` curl skips verification (`-k`).
- Nothing reads `argocd-initial-admin-secret`, and Argo CD gets no git source. Signing in and changing the admin password stay with the owner.

| Variable | What it is |
|---|---|
| `k8s_gitops_ui_route` | `true` once `k8s_gateway_https` is `true`. With `false` (the default), a run removes the two routes and puts `server.insecure` back to `"false"` if an earlier run set it. |
| `k8s_gitops_ui_zone` | The zone; the template sets it to `k8s_gateway_zone`. |
| `k8s_gitops_ui_gateway_https` | The template sets it to `k8s_gateway_https`. |

The `argocd` CLI over this name needs `--grpc-web`: there is no GRPCRoute.

## Metrics and logs on c1

`playbooks/k8s-observability.yml` (role `k8s_observability`, BUILD-PATH S15) adds metrics and logs to c1. Every part is an agent pick, listed in [../AGENT-PICKS.md](../AGENT-PICKS.md); the research is batch RB-0092. Versions are the newest release at least two weeks old on 2026-10-27 (STD-0003), in the role's defaults.

- **Metrics.** kube-prometheus-stack 92.3.1. Prometheus reads every ServiceMonitor, PodMonitor and rule in the cluster. Off on purpose: Alertmanager (no notification target is picked yet), and the kube-proxy, etcd, controller manager and scheduler scrapes (c1 has no kube-proxy, and kubeadm binds the other three to 127.0.0.1).
- **node-exporter's port.** node-exporter listens on each node's own address, and Prometheus runs on the worker, so tcp 9100 is open in the lab zone on every node: the node role (`k8s_node_ports`) opens it on every build, and this role's `metrics` tag opens it again on a cluster built before that. Anything on lab VLAN prod can then read node metrics, as it can already reach the Kubernetes ports.
- **Logs.** Loki 3.7.8 in monolithic mode, from the grafana-community chart (Grafana's own install page uses it). One Alloy pod reads every pod's logs through the Kubernetes API (`loki.source.kubernetes`), so it needs no host paths and no DaemonSet.
- **Volumes.** Prometheus (20Gi asked), Loki (20Gi) and Grafana (1Gi, its SQLite database of users and dashboards) keep their data on claims from the default StorageClass ([Storage on c1](#storage-on-c1)), so it outlives a pod move and is in the nightly VM backup. The provisioner doesn't enforce sizes, so Prometheus's `retentionSize` (16GB) bounds its disk; retention is 15 days for metrics and 168 hours for logs. Grafana runs with strategy `Recreate`, one pod at a time on its file. Run `playbooks/k8s-storage.yml` first.
- **Moving off `emptyDir`.** The role stops first if the cluster has no default StorageClass. Kubernetes forbids changing a StatefulSet's claim templates, so on the first run with claims the role deletes Loki's old StatefulSet (only when it has none) and Helm makes it again; the Prometheus Operator makes Prometheus's again by itself. The logs and metrics held in `emptyDir` are lost once. Grafana's Deployment is patched to `Recreate` before the upgrade, because the API server refuses that strategy while the old `rollingUpdate` block is still set. The proof checks each of the three claims by name.
- **What the deletes would remove.** The role has three delete tasks: Helm's old release Secrets for metrics-server, and for loki, alloy and kube-prometheus-stack, when the matching `*_by_argocd` switch is true; and Loki's old StatefulSet, when `k8s_observability_logs_by_argocd` is false and it has no claim templates. A check run skips a `command` task, so before each delete a read (`check_mode: false`, tag `deletes`) prints what it would remove: `<name>'s delete would remove: <Secret names, or nothing>`, and for Loki the StatefulSet and its pod or nothing. Read those lines before an apply.
- **Removing a release.** Each volume is kept (reclaim `Retain`). Loki's and Prometheus's claims outlive `helm uninstall`; Grafana's claim belongs to the release and is deleted with it, and a new install makes a new empty claim, so reattach the old volume by hand.
- **metrics-server** runs with `--kubelet-insecure-tls`, because kubeadm's kubelets serve self-signed certificates. The metrics-server README allows this "for testing purposes only"; the fix is kubelet serving certificates signed by the cluster CA.
- **Grafana** answers at `https://grafana.apps.c1.prod.<zone>/` through the shared Gateway (role `k8s_app_route`, the same shape as the Argo CD UI route). Its own admin account is in Secret `monitoring/kube-prometheus-stack-grafana`, made by the chart; agents don't read it.
- **Raising the kube-prometheus-stack version.** Helm installs the chart's CRDs once and never upgrades them (chart README). Before raising the version past a new Prometheus Operator minor, apply the new CRDs first.

| Variable | What it is |
|---|---|
| `k8s_observability_zone` | The zone; the template sets it to `k8s_gateway_zone`. |
| `k8s_observability_storage_class` | StorageClass of the three claims, default empty: the cluster's default. |
| `k8s_observability_grafana_sso` | `true` after [Sign-in on c1](#sign-in-on-c1): Grafana gets a "Hub sign-in" button that signs in through realm `lab`. Users with the `admin` realm role become Grafana Admins, everyone else Viewer. |

## Sign-in on c1

`playbooks/k8s-identity.yml` (role `k8s_identity`, BUILD-PATH S15) runs Keycloak 26.8.2 for lab apps. The owner said yes to the proposed Keycloak (D-0025), after batch RB-0087; how it is installed is agent picks 96 and 98-102. Apps see only OIDC, so a swap changes this role and Grafana's three endpoint URLs, nothing in the apps.

- **Operator.** The upstream files of `keycloak-k8s-resources` at the commit tag 26.8.2 pointed at on 2026-11-19 (upstream moves its tags, so the role fetches by commit), each checked against a sha256 in `vars/main.yml`, put in namespace `identity` with the same namespace transformer as upstream's own kustomization.
- **Database.** PostgreSQL 18.6, one pod, on a static local volume: the folder `/var/lib/central-hub/identity-postgres` on the first worker, bound by name with no StorageClass, reclaim policy `Retain`. `k8s_identity_db_storage: local-path` claims StorageClass `local-path` on the data disk instead (TASK-0225, not yet run on a cluster); moving a live database is `pg_dump`, then restore ([Move Keycloak's database onto the data disk](../../docs/runbooks/back-up-c1-off-box.md#move-keycloaks-database-onto-the-data-disk)). For `static`, the folder belongs to uid and gid 999, the image's `postgres` user; on AlmaLinux the host names that id `systemd-oom`, so `ls -l` shows that name.
- **Keycloak.** TLS ends at the Gateway; Keycloak serves plain HTTP inside the cluster with `proxy.headers: xforwarded`, and its hostname is `https://sso.apps.c1.prod.<zone>`. The operator's first admin account (master realm) is in Secret `identity/sso-initial-admin`; it is the break-glass account, and agents don't read it.
- **Realm `lab`, as code.** One KeycloakRealmImport (`templates/realm.yaml.j2`) holds the whole realm: groups `lab-admins` (realm role `admin`) and `lab-viewers` (`viewer`), the owner and any `k8s_identity_extra_users`, and the clients `grafana`, `argocd`, `argocd-cli` and `jellyfin`. Every token carries a `groups` claim and a `roles` claim. A KeycloakRealmImport never updates a realm that exists, so when the import or a value changes the role deletes the realm in Keycloak (`files/delete-realm.sh`, run inside the Keycloak pod) and imports it again; only open sessions are lost. `k8s_identity_realm_replace: false` turns that off. The realm's name is `k8s_identity_realm` (default `lab`), and the root chart's `ssoRealm` must match it (spec 0015, runbook `set-up-lab-sign-in.md`). `k8s_identity_identity_providers` adds brokered sign-in through Entra ID, authentik or GitHub, off by default, with each client secret from OpenBao only.
- **Values file.** Every password and client secret is a `KEY=value` line in `~/.config/central-hub/identity.env` on the controller (mode 0600, outside the repository, next to the encryption key). The first run writes a random value for each missing key and never changes one that is there: read your password there (`PASSWORD_<USER NAME>`), change one by editing its line and running the role again, rotate everything at a lab rebuild by deleting the file. The database password is still random and made on the node (`identity/sso-db`).
- **Secrets on c1.** The values go to `identity/realm-lab-secrets` (the realm's placeholders) and each app's client secret to its own namespace: `monitoring/grafana-sso` (key `client-secret`, Grafana restarted after a change), `argocd/argocd-sso` (key `clientSecret`, labelled `app.kubernetes.io/part-of: argocd`, so argocd-cm names it `$argocd-sso:clientSecret`), `media/jellyfin-sso` (key `client-secret`), `central-hub-app/central-hub-app-sso` (key `client-secret`; with `central-hub-app-oidc`, the realm address and the app's public origins, which the app reads as files). An app whose namespace isn't there yet is skipped until the next run. Each Secret is made again only when the hash of its values changes. Anyone with cluster-admin on c1 can read them, agents included.
- **Tested.** CI job `identity` imports the rendered realm into Keycloak 26.8.2 in a container and checks every client, every password, and the claims in each app's ID token, then runs `files/delete-realm.sh` and imports again (`.github/hosts-check/identity/`).

Runbook: [Set up sign-in for lab apps](../../docs/runbooks/set-up-lab-sign-in.md).

| Variable | What it is |
|---|---|
| `k8s_identity_zone` | The zone; the template sets it to `k8s_gateway_zone`. |
| `k8s_identity_owner_username` | The owner's user name in realm `lab`. Private, no default. |
| `k8s_identity_owner_email` | Optional. Without it, the realm and Grafana use `<user name>@lab.invalid`. |
| `k8s_identity_extra_users` | Optional list of more users: `username`, `groups` (`lab-admins`, `lab-viewers`), optional `email`, `first_name`, `last_name`. Each gets a `PASSWORD_<USER NAME>` line in the values file. |

## Backups of c1

`playbooks/k8s-backup.yml` (role `k8s_backup`) sends c1's etcd and every volume folder to a restic repository off the Proxmox host each night, and proves every week that the newest snapshots restore. Runbooks: [Back up c1 off the box](../../docs/runbooks/back-up-c1-off-box.md) and [Test the etcd restore](../../docs/runbooks/test-etcd-restore.md). Every part is an agent pick (`../AGENT-PICKS.md`, picks 144-152, 179-181 for the Azure storage, and 189 for the nodes' Azure sign-in).

- **What goes.** From the control plane, tag `etcd`: an `etcdctl snapshot save`, its status, `/etc/kubernetes/pki`, the static pod manifests and ConfigMap `kubeadm-config`. From each node, tag `volumes`: `/var/lib/c1-data/local-path` and `/var/lib/central-hub/identity-postgres`, whichever it has, and before them a `pg_dumpall --no-role-passwords` of each running PostgreSQL container into `/var/lib/central-hub-backup/db-dumps` (picks 190 and 192). The key for Secrets at rest is never in a backup.
- **Where.** The env file says: `RESTIC_REPOSITORY`, `RESTIC_PASSWORD` and the target's credentials (Azure Blob, S3, SFTP or a REST server). With `k8s_backup_sftp: true` the playbook adds `RESTIC_REPOSITORY=sftp:c1-backup-target:/c1` last, an ssh alias for the Proxmox host's backup HDD (the owner, 2026-11-18). restic encrypts on the node, so the target sees only ciphertext.
- **The tests.** `c1-restore-test-etcd.sh` restores the newest etcd snapshot into a temporary folder and starts it as a separate etcd on `127.0.0.1:23790`, then checks its revision and the key `/registry/namespaces/kube-system`. `c1-restore-test-volumes.sh` runs `restic check` with a 2% data sample, restores only the canary files and database dumps of the newest volume snapshot with `--verify` into a temporary folder (a full restore would fill the OS disk once the volumes grow), checks each canary, and checks that each `pg_dumpall` dump is complete. Neither touches c1's etcd or a volume. CI job `backup` runs the same scripts against etcd 3.7.0 on every PR, dumps a real PostgreSQL of the image role `k8s_identity` runs and loads the dump by the runbook's steps into a database with a changed password, and runs `c1-backup-azure-cert.py` and `azure_identity.yml` against a stand-in for Entra ID, Microsoft Graph and `az` that checks every signature (`tests/test_backup_azure_cert.sh`).

| Variable | What it is |
|---|---|
| `k8s_backup_enabled` | `false` (the default) installs the tools with the timers off and removes the env file from the nodes. `true` turns the timers on. |
| `k8s_backup_env_file` | The 0600 env file on the controller, for example `~/.config/central-hub/c1-backup.env`. Private, no default; the run stops if it is missing, empty or readable by others. |
| `k8s_backup_drill` | `true` with `--tags drill`: back up now and run the restore tests. |
| `k8s_backup_sftp` | `true`: the Proxmox host is the target, over sftp, with each node's own ssh key and the host's address from `proxmox_host_mgmt_address`. Not with `k8s_backup_azure_identity`. Run over every node. |
| `k8s_backup_azure_identity` | `true`: the nodes sign in to Azure Blob as the app `c1-backup` with a certificate each node makes and keeps (`k8s_backup_azure_cert_file`, 0600). A `timers` run uploads a node's public certificate with `az` (signed in as `agent-azure`, the app's owner) when Entra ID doesn't know it, and the daily `c1-backup-azure-cert.timer` rolls it 30 days before its 90 days end (Graph `addKey` and `removeKey`), so nothing has to run again on a schedule (pick 189). |
| `k8s_backup_azure_account` | The storage account (tofu output `storage_account_name` of `terraform/azure/backup`). Private. |
| `k8s_backup_azure_client_id`, `k8s_backup_azure_tenant_id`, `k8s_backup_azure_app_object_id` | The backup app's IDs (tofu outputs `client_id`, `tenant_id`, `app_object_id`). Not secrets, but kept in the private inventory. |
| `k8s_backup_azure_cert_days`, `k8s_backup_azure_cert_renew_days` | 90 and 30: how long a certificate lasts, and how many days before its end the node rolls it. |

## Storage on c1

`playbooks/k8s-storage.yml` (role `k8s_storage`, BUILD-PATH S17) gives c1 a default StorageClass, so an app asks for a volume with a plain PersistentVolumeClaim. Every part is an agent pick (`../AGENT-PICKS.md`, picks 107-112), after batch RB-0082 (Research `01-notes/01r-research/0082-local-storage/`).

- **Disk.** Each node VM can get a second, empty disk `scsi1` on `local-lvm` (`data_disk_gb` in `terraform/home/k8s`); only the worker has one. It is apart from the OS disk, so rebuilding a node keeps it. The role formats it ext4 only while `blkid` finds nothing on it, and stops if it finds another file system. It mounts it by UUID at `/var/lib/c1-data` with `nofail`, so a missing disk can't stop a node from booting.
- **Provisioner.** The Local Path Provisioner makes each volume a folder under `/var/lib/c1-data/local-path` on the node where its pod is first scheduled (`WaitForFirstConsumer`). The StorageClass lists only nodes labelled `central-hub/data-disk=true`, so no volume lands on a node's OS disk.
- **What a volume is.** A folder on one node's disk: the pod that uses it always runs on that node, and the data is lost with that disk (RB-0082 L53, L54). Two nodes on one Proxmox host give no copy, so there is no replication (L59). The copy is the nightly Proxmox backup of the VM (`proxmox_backup`), which holds the data disk too.
- **Deleting.** Reclaim policy `Retain`: deleting a claim keeps its folder and its PersistentVolume, so removing an app never removes its data. Clean up by hand with `kubectl delete pv <name>`, then remove the folder on the node.
- **Not on it.** Keycloak's database keeps its static volume (`storageClassName: ""`, pick 99) until it is moved on purpose, with `pg_dump` and a restore.
- **Exit path.** The NFS CSI driver once a NAS exists, or the Proxmox CSI plugin, with the data moved by hand (L55, L57).

| Variable | What it is |
|---|---|
| `k8s_storage_device` | The data disk as the node sees it, default `/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1`. A node without it is skipped. |
| `k8s_storage_mount` | Where the disk is mounted, default `/var/lib/c1-data`. |
| `k8s_storage_class_default` | Whether `local-path` is the cluster's default StorageClass, default `true`. |

## Jellyfin on c1

`playbooks/k8s-jellyfin.yml` (role `k8s_jellyfin`, BUILD-PATH S17) runs the Jellyfin media server as c1's first app with data that survives a pod restart. How it is installed is agent picks 113-118.

- **Install.** Plain manifests applied with `kubectl`, like `k8s_identity`: no Helm chart and no GitOps engine yet. The image is pinned by digest.
- **Data.** `/config` (settings, users, the library database) and `/media` (the media files) are claims on the default StorageClass, so both are folders on the worker's data disk ([Storage on c1](#storage-on-c1)). `/cache` (images and transcodes) can be rebuilt, so it is an `emptyDir` with a size limit. Deleting the app keeps both folders (reclaim `Retain`).
- **Media.** The library starts empty. Copy files into the pod's `/media` with `kubectl cp`, or move the claim to a NAS share later.
- **Sign-in.** Jellyfin keeps its own accounts. The first visit to `https://jellyfin.apps.c1.prod.<zone>/` runs its setup wizard, which makes the admin account; until then anyone who reaches the name on the lab network can run it. Sign-in through Keycloak is a later step.
- **Updates.** Change `k8s_jellyfin_image` (tag and digest) and run the playbook again. The pod is replaced, not rolled, because its volumes can be used by one pod at a time.

| Variable | What it is |
|---|---|
| `k8s_jellyfin_zone` | The zone; the template sets it to `k8s_gateway_zone`. |
| `k8s_jellyfin_media_size` | Size asked for `/media`, default `100Gi`. The provisioner doesn't enforce it; the data disk's free space is the real limit. |

## Proxmox CA on the controller

OpenTofu's Proxmox provider has no setting for a CA file: its only TLS settings are `insecure` and `min_tls` (bpg/proxmox v0.116.0 `docs/index.md`). On macOS, Go programs check certificates with the system's verifier, and Go before 1.27 ignores `SSL_CERT_FILE` there (pkg.go.dev `crypto/x509`, `SystemCertPool`); the v0.116.0 provider is built with go1.26.8. So the Mac trusts the host's CA in the System keychain, and `PROXMOX_VE_INSECURE` stays unset.

- The host's API certificate (`/etc/pve/local/pve-ssl.pem`) is signed by this CA and lists the host's addresses and names, so the endpoint matches. A private CA replaces this later.
- The trust is `-p ssl`: the CA is trusted for TLS server checks only, not for code signing or mail (`man security`, `add-trusted-cert`).
- Run it with `--ask-become-pass`; the password is your Mac password, asked once in the terminal:
  `ansible-playbook -i inventories/home/ playbooks/controller-trust.yml --tags trust --ask-become-pass`.
  Only the task that adds the CA runs as root: writing `/Library/Keychains/System.keychain` as your user fails with "SecCertificateAddToKeychain: Write permissions error." (measured 2026-10-28).
- Removal: `sudo security remove-trusted-cert -d <CA file>` (the admin trust setting), then `sudo security delete-certificate -Z <SHA-1> /Library/Keychains/System.keychain` (the certificate) (`man security`). The run's proof line prints both.
- If the host's CA ever changes, the next run adds the new one; remove the old one by hand with the command above.

| Variable | What it is |
|---|---|
| `controller_trust_ca_file` | Where the CA is saved on the controller, for example `~/.config/central-hub/pve-root-ca.pem`. No default. |

## Host safety net

`playbooks/proxmox-safety.yml` is its own playbook, apart from `proxmox-host.yml`: Ansible checks a role's inputs with any `--tags`, so the safety net's required values would otherwise block a network-only run. It needs two more private values in the filled-in inventory, under the Proxmox host:

| Variable | What it is |
|---|---|
| `proxmox_firewall_home_lan_cidr` | The home router's LAN range, as `a.b.c.d/nn`: the owner's way to the host, and CT 900's eth0. |
| `proxmox_backup_disk` | The empty HDD as `/dev/disk/by-id/<id>`, the whole disk. The id holds the serial number. On the host: `ls -l /dev/disk/by-id/ \| grep -v -- -part`, then `lsblk -f <path>` must show no partition and no filesystem. |

Every other value has a default in the role's `defaults/main.yml` and is listed in its `meta/argument_specs.yml`. The picks behind those defaults are in [../AGENT-PICKS.md](../AGENT-PICKS.md), rows 36 to 47.

### Notifications

No endpoint has been picked, so `proxmox_notify_endpoint` has no default. While it is unset, the matcher sends errors to `central-hub-off`, a switched-off placeholder: nothing fails and nothing new is sent. To turn alerts on, set it in the filled-in inventory with the API's own fields for that type, for example (made-up values):

```yaml
proxmox_notify_endpoint:
  type: gotify            # smtp, gotify, webhook or sendmail
  options:
    server: https://push.example.invalid
    token: "<from the secret store>"
```

The role then makes target `central-hub-gotify`, points the matcher at it and leaves the placeholder switched off. Secret fields (`password`, `token`, `secret`, `header`) are sent with `no_log` and never compared, so a changed secret needs the endpoint deleted, or one run with the value changed by hand. Test it on the host: `pvesh create /cluster/notifications/targets/central-hub-gotify/test`.

### Backups

The disk step runs only when `lsblk` and `wipefs` see nothing on the disk: no partition, no filesystem, no partition table. A disk that already holds one ext4 partition with storage `hdd-backup` present is left as it is, whether this role formatted it or it was set up earlier by hand and is mounted by an `fstab` line (the home lab's disk: `defaults,nofail`, from an earlier build session). The role doesn't reformat it or replace its mount. Anything else stops the run before anything is written. Proxmox's Disks > Directory API checks again that the disk is unused before it partitions it. The mount unit is wanted by `multi-user.target`, not required, so a dead HDD doesn't stop the host from booting.

After the run, prove one backup and one restore source by hand on the host: `vzdump 900 --storage hdd-backup --mode snapshot --compress zstd`, then `pvesm list hdd-backup`.

### Host firewall

Proxmox's own firewall (pve-firewall), at datacenter (`/etc/pve/firewall/cluster.fw`) and host (`/etc/pve/local/host.fw`) level only. No VM or CT gets its own firewall, and the role stops if one has it switched on. The rules:

| Direction | Rule | Why |
|---|---|---|
| in | policy DROP | Default for the host |
| in | tcp 22, 8006, 443 and 80 from IPSet `management` | `management` holds `proxmox_firewall_home_lan_cidr` and VNet mgmt (`10.1.50.0/24`). Proxmox adds the host's own LAN (`local_network`) to it and opens 22, 8006, 3128 (SPICE), 5900-5999 (VNC) and 60000-60050 (migration) from it by itself |
| in | `proxmox_firewall_extra_rules`, after the rules above | Private rules from the inventory, the same shape as `proxmox_firewall_rules`; empty by default. Each one is a firewall change, added only on the owner's words. For example, tcp 8006 from the agent box's /32 alone, rather than adding the box to `management`, which would also open 22 (pick 204) |
| in | tcp 22 from the agent box's backup address, `proxmox_firewall_box_ssh_source`, after `proxmox_firewall_extra_rules` | The one address the box's restic sftp works from (`dev-worker-address.sh box-key` hands it over; the host job `firewall` passes it in a vars file, never typed into the inventory). Without it the host's own firewall drops the box's ssh, since the box is on VLAN 30, not in `management`. Empty writes no rule. On the host, sshd lets that address in only as `boxbackup` (role `proxmox_restic_sftp`) |
| in | tcp 22 from dev's worker address, `proxmox_firewall_reader_ssh_source`, after the box's rule | The dev worker's one address, from the same handoff as the host job `restore-reader` (`dev-worker-address.sh read`); the host job `firewall` passes it in the same vars file. Without it the host's own firewall drops dev's restore over sftp (dev run 2, 2026-11-21: "Connection closed" after 20 s). Empty writes no rule. On the host, sshd lets that address in only as the read-only `c1restore` (role `proxmox_restic_sftp`) |
| in | ICMP and ICMPv6 from anywhere; neighbour discovery (`ndp: 1`) | Ping, unreachable and time-exceeded messages; IPv6 neighbour discovery |
| out | policy ACCEPT | The host's own updates, DNS, NTP and the routes to the lab |
| forward | `nf_conntrack_allow_invalid: 1` | Once on, pve-firewall sends every bridged guest packet through its FORWARD chain and drops conntrack-INVALID ones there. Skipping that drop keeps guest traffic (OPNsense routing, CT 900) as it is today |

The role is safe to run in check mode: `--check --diff` shows the two files as they would be written, and runs no command that changes anything.

Rollout, from `hosts/ansible/` on the controller, with a second session open (the web UI Shell or the console):

1. `ansible-playbook -i inventories/home/ playbooks/proxmox-safety.yml --tags firewall --check --diff`: read the two files.
2. `ansible-playbook -i inventories/home/ playbooks/proxmox-safety.yml --tags firewall`: writes both files with `enable: 0`. Nothing is filtered yet. `pve-firewall compile` prints nothing while the switch is off, so the role also runs `files/pve-firewall-preview.pl`, which compiles the same files with the switch on in memory only, and prints the ruleset. Check that the `management` IPSet holds the two ranges, and that `PVEFW-HOST-IN` accepts tcp 22 and 8006 from it.
3. `ansible-playbook -i inventories/home/ playbooks/proxmox-safety.yml --tags firewall -e '{"proxmox_firewall_enable": true}'`: the role records what works now (CT 900's tailnet client, CT 900 to OPNsense on VNet mgmt, the host to each c1 node on port 22), arms a 10-minute dead-man timer on the host (`systemd-run`, which runs `pvesh set /cluster/firewall/options --enable 0`), switches the firewall on, waits until `pve-firewall compile` says "no changes", then checks: `pve-firewall status` says enabled/running, a new SSH connection works, the API on 8006 answers the controller, vmbr0 keeps its address, and everything that worked before still works. Only then is the timer cancelled.
4. Set `proxmox_firewall_enable: true` in the filled-in inventory. A later run without it would switch the firewall off again.

Rollback, at the console or a session that still works:

- `pve-firewall stop`: removes every Proxmox rule now. The service starts again at the next boot with the switch still on.
- `pvesh set /cluster/firewall/options --enable 0`, or `enable: 0` in `/etc/pve/firewall/cluster.fw`: switches it off for good; the daemon removes the rules within about 10 seconds. Then set `proxmox_firewall_enable: false` in the inventory.
- If the run was cut off after step 3 armed the timer, wait: the host switches the firewall off by itself after 10 minutes.

## Still open

- No release of `oxlorg.opnsense` for OPNsense 26.7 has been seen yet. The pinned 26.1.11 is tested on 26.1.
- The import of the running lab's objects is untested. The VLANs made at the console are named `vtnet0_vlan<tag>`, while the collection names new ones `vlan0.<tag>`. Its DHCP ranges, VLANs and rules are matched by description, and the console-made ones may not carry these descriptions.
- The vmbr1 MAC field is unchecked: whether `hwaddress` in the vmbr1 stanza, written through `interfaces_file`, keeps the MAC fixed across `ifreload` and Proxmox network edits.
- The collection has no module for interface assignment. The role calls the `interfaces/assignment` API through the collection's `raw` module instead. That API is in the current OPNsense API docs, but its presence in 26.7 and the shape of its replies are unverified. The WAN `blockpriv` change uses the same API.
- The `dnsmasq_general` module sets every general dnsmasq setting at once; the ones the role doesn't name go to the collection's defaults.
- Whether OPNsense's default "allow LAN to any" rules are rules this API manages on 26.7 is unchecked.
- The safety net has not run on Proxmox. Unchecked there: that Ansible's `template` writes into `/etc/pve` (pmxcfs) with `unsafe_writes` as the fallback; that the API accepts each option as the roles pass it; that `pvesh create .../disks/directory` accepts a `/dev/disk/by-id/` path (pve-storage resolves it with `abs_path`, read in the source, not run).
- Fencing alerts are matched by severity `error`, not by type. Whether every fencing message uses that severity is not checked.
- Backing up VM 100 in snapshot mode asks the QEMU guest agent inside OPNsense to freeze its filesystems. The agent hung on large payloads during the build; if a freeze hangs, the lab router stalls during the backup. Run the first backup by hand and watch it.
- CT 900 is assumed to masquerade (Tailscale's default for subnet routes), so the host sees tailnet clients as CT 900's own addresses, which `management` covers. Without masquerading, tailnet sources would need their own rule.
- Not covered yet: the GUI's alternate hostname, which its DNS-rebind check needs for `opnsense.<zone>`, and everything inside the connector container.
