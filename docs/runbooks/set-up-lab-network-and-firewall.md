---
title: Set up the lab network, the OPNsense firewall and the tailnet connector container from code
status: draft
kind: automated
trigger: on request; after the Proxmox host is set up on a fresh install
runner: an agent lane, through the owner's Mac; step 3's `remote-access` apply is the owner's, with his root password; step 5 is the owner at the OPNsense console
outcome: SDN zone lab and its four VNets exist, VM 100 (OPNsense) routes and filters the lab VLANs with DHCP and lab DNS names, CT 900 exists on vmbr0 and VNet mgmt, and the Proxmox host has its address on mgmt, notifications, backups and its own firewall
needs: the controller from set-up-lab-controller.md; the Proxmox host from set-up-proxmox-host.md steps 0-6; the iac@pve!apply token file; root SSH to the host; the OPNsense nano image and the Debian 13 container template on the host's storage
private-values: [proxmox_node_name, proxmox_vmbr1_mac, proxmox_host_mgmt_address, opnsense_lan_mac, opnsense_wan_mac, firewall_vm_name, connector_hostname, connector_eth0_mac, connector_mgmt_address, opnsense_api_key, opnsense_api_secret, opnsense_home_lan_cidr, opnsense_dns_zone, proxmox_firewall_home_lan_cidr, proxmox_backup_disk]
files: [hosts/README.md, hosts/ansible/playbooks/proxmox-host.yml, hosts/terraform/home/network/, hosts/terraform/home/firewall/, hosts/terraform/home/remote-access/, hosts/ansible/bootstrap/opnsense-ansible-user.php, hosts/ansible/playbooks/opnsense.yml, hosts/ansible/playbooks/proxmox-safety.yml]
last-tested:
superseded-by:
---

# Set up the lab network, the OPNsense firewall and the tailnet connector container

**Status:** draft. Written on 2026-11-08 from [hosts/README.md](../../hosts/README.md) "Order for the home lab" and the code. The run folders were applied to the running lab, which already existed, by adopting its objects; those import blocks were removed on 2026-11-08 so an empty host plans clean. This order has never run on an empty host.

```mermaid
flowchart LR
  a["1 vmbr1<br/>fixed MAC"] --> b["2 SDN<br/>home/network"] --> c["3 VM 100 + CT 900<br/>home/firewall,<br/>home/remote-access"]
  c --> d["4 host on mgmt"] --> e["5 OPNsense console<br/>(by hand)"] --> f["6 API user"] --> g["7 opnsense.yml"] --> h["8 proxmox-safety.yml"]
```

## Before you start

- The host is set up through step 6 of [Set up a Proxmox VE host by hand](set-up-proxmox-host.md): `iac@pve`, its pools and the token exist.
- The OPNsense nano image and the Debian 13 container template are on the host, and their file IDs are in `hosts/terraform/home/firewall/home.tfvars` (`opnsense_image_file_id`) and `hosts/terraform/home/remote-access/home.tfvars` (`connector_template_file_id`): [Put the OPNsense image and the Debian 13 template on the host](stage-lab-images-on-proxmox.md).
- Load the Proxmox provider's settings into the shell for every `tofu` step: `PROXMOX_VE_ENDPOINT` (the host's API URL) and `PROXMOX_VE_API_TOKEN` from the token file ([hosts/terraform/README.md](../../hosts/terraform/README.md#run-one-folder)).

Stop if the image or the template is missing: step 3 can't make VM 100 or CT 900 without them.

## Steps

Run every Ansible step from `hosts/ansible/` with `-i inventories/home/`, first with `--check --diff`.

1. Give vmbr1 a fixed MAC.

   ```sh
   ansible-playbook -i inventories/home/ playbooks/proxmox-host.yml --tags vmbr1
   ```

   why: a bridge with no ports gets an all-zero MAC, and then the SDN's VLAN devices on it can't come up ([hosts/ansible/README.md](../../hosts/ansible/README.md#what-it-builds)).
   expect: `ip link show vmbr1` on the host shows the MAC from `proxmox_vmbr1_mac`.

2. Make the SDN: zone `lab` on vmbr1, VNets `prod` (10), `qa` (20), `dev` (30) and `mgmt` (50), one `10.1.<tag>.0/24` subnet each.

   ```sh
   cd ../terraform/home/network
   tofu init -backend-config="path=$HOME/.local/state/central-hub/home-network.tfstate"
   export TF_VAR_proxmox_node_name=<node name>   # this folder has no home.tfvars
   tofu plan -var vlans_file=../../../ansible/inventories/home/group_vars/all/vlans.yml -out=network.tfplan
   tofu apply network.tfplan
   ```

   why: the VLAN list is written once, in the shared VLAN file that Ansible reads too ([STD-0002](../standards/0002-ip-address-plan.md)).
   expect: a second `tofu plan` shows no changes; the host's SDN page shows the four VNets.

3. Make VM 100 (OPNsense) and CT 900 (the tailnet connector), one run folder at a time, each with its own state file.

   ```sh
   cd ../firewall        # opnsense_wan_connected = false in home.tfvars on a fresh build
   tofu init -backend-config="path=$HOME/.local/state/central-hub/home-firewall.tfstate"
   tofu plan -var-file=home.tfvars -out=firewall.tfplan && tofu apply firewall.tfplan
   cd ../remote-access
   tofu init -backend-config="path=$HOME/.local/state/central-hub/home-remote-access.tfstate"
   tofu plan -var-file=home.tfvars -out=ra.tfplan && tofu apply ra.tfplan
   ```

   why: VM 100's net0 is the trunk on vmbr1 and net1 is WAN on vmbr0. WAN stays link-down on a fresh build (`opnsense_wan_connected = false`) so a firewall with default settings is never on the home LAN (`hosts/terraform/home/firewall/main.tf`). CT 900 gets eth0 on vmbr0 and eth1 on VNet mgmt; what runs inside it is not in this run folder.
   ※ the pools `firewall` and `remote-access` come from `iac-access.sh` ([Set up a Proxmox VE host](set-up-proxmox-host.md) step 6b).
   note: the token cannot make CT 900. Proxmox lets only `root@pam` set a container's `keyctl` feature and its `/dev/net/tun` passthrough, and an API token never counts as `root@pam`, even root's own (pve-container `src/PVE/LXC.pm`, `check_ct_modify_config_perm`; the bpg provider's docs, `docs/index.md`, "Not all Proxmox API operations are supported via API Token"; agent pick 217). So `remote-access` needs password sign-in as `root@pam` (`PROXMOX_VE_USERNAME=root@pam` and `PROXMOX_VE_PASSWORD`, with `PROXMOX_VE_API_TOKEN` unset, for this folder only). On the real host that password is the owner's, and agents never use it, so this one apply is the owner's own step. It waits on his go naming the step and the commit (a secret), and he signs in himself; no agent lane runs it with his password. In the lab test copy, the wrapper signs in with the copy's own root password, which it made for the copy and which no one else holds. This has never run on an empty host; the lab test copy runs it first ([Build the lab test copy](build-the-lab-test-copy.md)).
   expect: VM 100 and CT 900 are running; a second plan in each folder shows no changes.

4. Give the host its address on VNet mgmt.

   ```sh
   cd ../../../ansible
   ansible-playbook -i inventories/home/ playbooks/proxmox-host.yml --tags mgmt
   ```

   why: Ansible and the controller reach the firewall's API and the c1 nodes through this address; it needs the SDN from step 2. The host's home LAN address on vmbr0 is checked after every reload and never changed.
   expect: `ip -br addr` on the host shows the mgmt address; the home LAN address is unchanged.

5. At the OPNsense console (VM 100 in the Proxmox web UI), by hand: set the root password, make VLAN 50 on the trunk the LAN interface with the mgmt gateway address (`10.1.50.1/24`), and leave WAN unassigned until the next step works.
   why: the API can't be reached before the mgmt VLAN has an address, so the role leaves the mgmt VLAN and its LAN slot alone (`hosts/README.md` step 4).
   expect: from the host, `ping 10.1.50.1` answers.
   note: the root password goes only in the owner's private store; this step has no code that has run on the real firewall. `hosts/ansible/bootstrap/opnsense-first-boot.php` makes this step's settings from a root shell, and the lab test copy runs it over the serial console first ([Build the lab test copy](build-the-lab-test-copy.md) step 6).

6. Make the OPNsense API user `ansible` and its key, with no GUI login.
   On the controller, make a key and a secret and keep both in `~/.config/central-hub/opnsense-api.txt` (mode 0600). Send the firewall only `"<key>|$(openssl passwd -6 <secret>)"`, as `/root/ansible-apikey.line`, together with `hosts/ansible/bootstrap/opnsense-ansible-user.php`, through the QEMU guest agent in pieces under about 700 bytes, then run `qm guest exec 100 -- php /root/ansible-user.php` on the host.
   why: the user gets only the privileges `opnsense.yml` needs, and the secret never leaves the controller; OPNsense gets only its hash (the script's header; agent pick 29 in [hosts/AGENT-PICKS.md](../../hosts/AGENT-PICKS.md)). Larger guest-agent payloads hung OPNsense's agent during the build.
   expect: the script prints no error; `opnsense_api_key` and `opnsense_api_secret` in the inventory are filled from the file.
   note: the lab test copy runs the same script from a root shell over the serial console instead ([Build the lab test copy](build-the-lab-test-copy.md) step 6).

7. Configure OPNsense: VLANs 10, 20 and 30, their interfaces and gateways, DHCP on 10 and 30, the four rules per lab VLAN, the WAN rules and the Unbound host overrides.

   ```sh
   ansible-playbook -i inventories/home/ playbooks/opnsense.yml --check --diff
   ansible-playbook -i inventories/home/ playbooks/opnsense.yml
   ```

   why: this is the firewall's whole lab setup as code ([hosts/ansible/README.md](../../hosts/ansible/README.md#what-it-builds), row `opnsense.yml`). The host overrides include `api.c1.prod` and the `*.apps.c1.prod` wildcard, so the names exist before c1 does.
   expect: a second run reports `changed=0`. WAN is still link-down; the WAN safety check below brings it up.
   note: the lab test copy runs the same playbook against its own VM 100 first, through an SSH tunnel and without the DNS proof ([Build the lab test copy](build-the-lab-test-copy.md) step 7).

   Then the WAN safety check, and WAN up.
   VM 100's WAN (net1) sits on vmbr0, the home LAN. A firewall that answers there as a DHCP server or an IPv6 router hands home devices a wrong gateway, so WAN stays link-down (`opnsense_wan_connected = false`) until this check passes (`hosts/terraform/home/firewall/main.tf`). It checks three things.

   1. Before link-up, inside VM 100: WAN is a DHCP client and nothing else, and the lab's DHCP service is not on it.

      ```sh
      qm guest exec 100 -- pgrep -lf 'dhclient|dhcp6c|radvd|kea|dnsmasq'
      ```

      expect: `dhclient` for the WAN interface (`vtnet1`), and `dnsmasq`, which the role limits to the DHCP VLANs and mgmt, "never on WAN" (`hosts/ansible/roles/opnsense_lab/tasks/dhcp.yml`). No `radvd`, `kea` or `dhcp6c`.
   2. Link-up while you watch: on the host, start a 60-second capture of server-type packets from the WAN's MAC on vmbr0, then bring WAN up from the controller.

      ```sh
      # on the host, first
      timeout 60 tcpdump -n -e -i vmbr0 'ether src <opnsense_wan_mac> and (udp src port 67 or udp src port 547 or (icmp6 and ip6[40] == 134))' | tee /root/wan-check.txt
      # on the controller, at once: set opnsense_wan_connected = true in home.tfvars, then
      cd hosts/terraform/home/firewall && tofu plan -var-file=home.tfvars -out=firewall.tfplan && tofu apply firewall.tfplan
      ```

      why: UDP from port 67 is a DHCPv4 server's offer or ack, UDP from port 547 a DHCPv6 server's reply, and ICMPv6 type 134 a router advertisement; a WAN that is only a client sends none of them.
      expect: the capture ends with 0 packets (`wc -l /root/wan-check.txt` prints 0), and VM 100 gets its WAN address by DHCP from the home router's reservation for `opnsense_wan_mac`.
   3. Repeat the capture after a reboot of VM 100 (`qm reboot 100`): the boot is when a wrong default (the nano image's LAN DHCP server on the wrong port) would show.
      expect: 0 packets again.

   why: this is the check the build session ran on 2026-10-23 and 2026-10-24, at link-up, after a reboot, after the rules and after a firmware update, each time with 0 server-type packets (the owner's private build log; no values from it are copied here). The OPNsense nano image starts with LAN on the first NIC at 192.168.1.1/24 with its own DHCP server and WAN as a DHCP client (OPNsense manual, "Installation"), which is why net0, the trunk, must stay first.
   If it fails: set `opnsense_wan_connected = false` and apply at once, which takes WAN link-down; then fix the interface assignment at the console before trying again.
   Agent pick: the capture filter and the three moments to check; the build session watched the same packet types by hand.
   note: the lab test copy runs the same three moments as code, with WAN on a bridge inside the copy (`wan_bridge`, default `vmbr0`) and `lab-test-wan-watch.py` in place of `tcpdump` ([Build the lab test copy](build-the-lab-test-copy.md) step 8).

   Then, once the agent box exists, let it (VM 258 on VNet dev) reach the Proxmox API and c1's API, and nothing else in the lab. Only when the box exists.
   why: the dev VLAN's own rules allow only the internet, ping and DNS, so the box's tools can't reach the APIs they run against. The owner said yes on 2026-11-10 at 05:16 UTC to one rule from the box's address only, to those two ports, once a reach test showed them blocked. Lane C measured that at 07:47 UTC: both timed out.
   Fill `opnsense_lab_agent_box` in the inventory: the box's address, VLAN 30, and the two targets. The Proxmox API is the host's **mgmt** address (agent pick): the dev VLAN's rule 0 blocks the home LAN, so the home-LAN address can't be reached from dev, and `pve.<zone>` and its lab certificate already point at mgmt.

   ```sh
   cd hosts/ansible
   ansible-playbook -i inventories/home/ playbooks/opnsense.yml --tags agent_box --check --diff
   ansible-playbook -i inventories/home/ playbooks/opnsense.yml --tags agent_box
   ```

   expect: two pass rules on the dev interface, `Allow agent box to Proxmox API` and `Allow agent box to c1 API`, at sequence 1 and 2. From the box, `curl -sk -o /dev/null -w '%{http_code}' https://<mgmt address>:8006/` prints `200` and `curl -sk https://<c1 API address>:6443/version` answers. A connection from the box to any other lab address still times out.
   If 8006 still times out while 6443 answers, and the host firewall is on (step 8), the host's own rules allow 8006 only from its `management` IPSet. Stop and ask the owner: it is a second firewall change. With their words, don't add the box to `management` (that would also open 22). Add one rule to `proxmox_firewall_extra_rules` in the inventory instead, `{ action: ACCEPT, source: "<box address>/32", proto: tcp, dport: "8006", comment: "agent box to the Proxmox API" }`, and run step 8's firewall commands (`proxmox-safety.yml --tags firewall`, `--check --diff` first). expect: the diff adds that one `IN ACCEPT` line to `host.fw`, and the box's `curl` to 8006 then answers.
   For a prod rebuild from the box, the box also needs SSH to prod's two node VMs (the owner's answer of 2026-11-11, applied only on the owner's typed go naming the pull request that added this paragraph). Add the two commented targets in `hosts.example.yml`, `prod node 200 SSH` and `prod node 201 SSH`, each with its VM's address and port 22, after `c1 API`, and run the same two commands.
   expect: the diff adds two pass rules at sequence 3 and 4 and changes nothing else. From the box, `ssh -o BatchMode=yes <VM 200 address> true` reaches the node (it may refuse the key until the box's key is on the node); port 22 on any other lab address still times out.
   For the box's daily copy of OPNsense's configuration (pick 220, [set-up-the-box-lifeline.md](set-up-the-box-lifeline.md)), the box also needs the firewall's own API on 443 (applied only on the owner's go naming the pull request that added this paragraph). Its first run timed out without it: the dev VLAN's rules allow only ping and DNS to the firewall. Add the commented target `OPNsense API` with the address `opnsense.<zone>` resolves to (the firewall's mgmt address) and port 443, after the SSH targets, and run the same two commands.
   expect: the diff adds one pass rule, `Allow agent box to OPNsense API`, at sequence 8, and changes nothing else. From the box, `curl -sS -o /dev/null -w '%{http_code}' --cacert <lab CA bundle> https://opnsense.<zone>/` prints a status (not a timeout).
   For the apps' names from dev (ask 275): the owner's desktop VM (VM 400) and the agent box open `https://<app>.<zone>/` on the c1 Gateway, which the dev VLAN's rules block like the rest of RFC 1918 (the box timed out on the Gateway's 443 on 2026-11-18 at 04:36 UTC). Role `opnsense_lab` has one pass rule per source for it, `tasks/app_access.yml`: from that source's address only, to the Gateway's address only, tcp 443 only, at sequences 11 and 12 (`opnsense_lab_app_access_sequences`), which no other rule uses and which sit before dev's own rules (90 and up with today's VLAN file); the role checks both and stops otherwise. Port 80 stays closed: the Gateway's port 80 only redirects. Applied only on the owner's tap on a card naming the rule and the commit (AGENTS.md rule 1). Fill `opnsense_lab_app_access` in the inventory (`hosts.example.yml` shows it): VLAN 30, the Gateway's address (`c1-read get gateway -n gateway`, `status.addresses`), and the two sources' dev addresses. Then:

   ```sh
   cd hosts/ansible
   ansible-playbook -i inventories/home/ playbooks/opnsense.yml --tags app_access --check --diff
   ansible-playbook -i inventories/home/ playbooks/opnsense.yml --tags app_access
   ```

   expect: the diff adds two pass rules on the dev interface, `Allow agent box to c1 Gateway HTTPS` at sequence 11 and `Allow desktop VM to c1 Gateway HTTPS` at sequence 12, and changes nothing else. From the box, `curl -sS -o /dev/null -w '%{http_code}' --cacert <lab CA chain> https://grafana.<zone>/` prints a status, not a timeout; any other port on the Gateway's address, and 443 on any other prod address, still times out. Then the desktop's trust check opens the names (`desktop_trust_check_reach`, [set-up-the-desktop.md](set-up-the-desktop.md)). To remove a rule, take its source out of `opnsense_lab_app_access`, or remove the whole entry, and run the same two commands; the role removes each rule whose source is gone.
   To remove one rule, delete its target from the inventory; to remove them all, delete `opnsense_lab_agent_box`. Then run the same two commands. expect: the diff removes only the rules whose targets are gone. The role takes at most six targets, each named from `opnsense_lab_agent_box_target_names`, at sequences 1 to 4, 8 and 9 in target order, and stops with an error otherwise.
   For the secrets store's admin path in prod's c1 (D-0038 rules 14 to 18, [set-up-the-secrets-store.md](set-up-the-secrets-store.md) prod step 9): the agent box calls OpenBao on its admin address, one address of prod's load-balancer pool, which the dev VLAN's rules block like the rest of RFC 1918. Role `opnsense_lab` has one pass rule for it, `tasks/store_admin.yml`: from the box's address only, to the admin address only, tcp 443 only, at sequence 15 (`opnsense_lab_store_admin_sequence`), which no other rule uses, the app access and backup target rules included, and which sits before dev's own rules (90 and up with today's VLAN file); the role checks both and stops otherwise. It is the outer of three locks: the store's NetworkPolicy and its admin login also take only the box's /32. Applied only on the owner's go naming the rule and the commit (AGENTS.md rule 1). Fill `opnsense_lab_store_admin` in the inventory (`hosts.example.yml` shows it): VLAN 30, the box's dev address, and the admin address, the same value as `admin_address` in `agent_box_openbao_prod`. Then:

   ```sh
   cd hosts/ansible
   ansible-playbook -i inventories/home/ playbooks/opnsense.yml --tags store_admin --check --diff
   ansible-playbook -i inventories/home/ playbooks/opnsense.yml --tags store_admin
   ```

   expect: the diff adds one pass rule on the dev interface, `Allow agent box to OpenBao admin HTTPS`, at sequence 15, and changes nothing else. Once `openbao-prod gitops` has made Service `openbao-admin`, `secrets-store-prod status` answers on the admin address, not a timeout; 443 on any other prod address the box has no rule for still times out. To remove the rule, take `opnsense_lab_store_admin` out of the inventory and run the same two commands; the role removes it while the input is unset.

   For the scripted Proxmox sign-in check (`proxmox-signin-check.py`, run by the box's `signin-check`, [sign-in-to-proxmox-through-keycloak.md](sign-in-to-proxmox-through-keycloak.md) step 4): the box reaches the Proxmox host's API on 8006 by the rule above, but its web UI's name on 443 sits on the same mgmt address, which the dev VLAN's rules block. Measured from the box on 2026-11-19: `curl https://pve.<zone>/` ended "Connection timed out after 8002 milliseconds" while a tcp connection to port 8006 on the resolved address opened, and `signin-check run` printed `1 auth url: HTTP none FAIL: URLError`. Role `opnsense_lab` has one pass rule for it, `tasks/proxmox_web.yml`: from the box's address only, to the host's address only, tcp 443 only, at sequence 16 (`opnsense_lab_proxmox_web_sequence`), which no other rule uses and which sits before dev's own rules; the role checks both and stops otherwise. Applied only on the owner's go naming the rule and the commit (AGENTS.md rule 1). Fill `opnsense_lab_proxmox_web` in the inventory (`vlan`, `source`, `address`), then:

   ```sh
   cd hosts/ansible
   ansible-playbook -i inventories/home/ playbooks/opnsense.yml --tags proxmox_web --check --diff
   ansible-playbook -i inventories/home/ playbooks/opnsense.yml --tags proxmox_web
   ```

   expect: the diff adds one pass rule on the dev interface, `Allow agent box to Proxmox web UI HTTPS`, at sequence 16, and changes nothing else. From the box, `curl -sS -o /dev/null -w '%{http_code}' https://pve.<zone>/` prints a status, not a timeout; 443 on any other mgmt address still times out. To remove the rule, take `opnsense_lab_proxmox_web` out of the inventory and run the same two commands. Not applied: `.github/hosts-check/tests/test_opnsense_proxmox_web.sh` runs the checks and reads the rule offline.

   For local inference from the agent box (`STD-0007`, `D-0046` rule 3): FOSS BYOK harnesses on the box reach the local LLM host's Caddy HTTPS endpoint (`https://llm.<zone>/`) on tcp 443, which sits on a separate lab VLAN blocked by the dev VLAN's own rules. Role `opnsense_lab` has one opt-in pass rule for it, `tasks/local_llm.yml`: from the box's `/32` only, to the local LLM host's `/32` only, tcp 443 only (no SSH, no plaintext inference ports, no broad subnet), at sequence 19 (`opnsense_lab_local_llm_sequence`), which no other rule uses and which sits before dev's own rules; the role checks both, pins `source` and `vlan` to `opnsense_lab_agent_box` when defined, and refuses lab VLAN `.1` firewall gateways and any Proxmox host address configured in the firewall inventory (`opnsense_lab_agent_box` Proxmox API target, `opnsense_lab_backup_target.host`, or `opnsense_lab_proxmox_web.address`). Applied only on the owner's go naming the rule and the commit (AGENTS.md rule 1). Fill `opnsense_lab_local_llm` in the private inventory (`vlan`, `source`, `address`), then:

   ```sh
   cd hosts/ansible
   ansible-playbook -i inventories/home/ playbooks/opnsense.yml --tags local_llm --check --diff
   ansible-playbook -i inventories/home/ playbooks/opnsense.yml --tags local_llm
   ```

   expect: the diff adds one pass rule on the dev interface, `Allow agent box to local LLM HTTPS`, at sequence 19, and changes nothing else. From the box, `curl -sS -o /dev/null -w '%{http_code}' https://llm.<zone>/health` prints an HTTP status, not a timeout; SSH (22) and plaintext inference ports on the local LLM host, and 443 on any other address the box has no rule for, still time out. To remove the rule, take `opnsense_lab_local_llm` out of the inventory and run the same two commands. Not applied: `.github/hosts-check/tests/test_opnsense_local_llm.sh` runs the checks and reads the rule offline.

   The tenant lab VLAN (VLAN 60, `10.1.60.0/24`, a place for one tenant's hosts, kept off the tailnet) is in the VLAN file and STD-0002 but is applied only on the owner's go naming the step and the commit (his typed line, or his tap on a card option the card did not recommend; AGENTS.md rule 1). That go is for the firewall apply, not a pull request approval, and the pull request stays open until then. Nothing here advertises the VLAN to the tailnet or turns on its route, which are tailnet changes that need their own go; and nothing opens a management VLAN rule into it, which is a firewall rule held for the same kind of go.
   why: the tenant's hosts must reach the internet and nothing of ours. The VLAN gets the four standard lab rules, plus one block rule to `100.64.0.0/10` at sequence 195, before its internet rule at 200, because "not RFC 1918" would otherwise let it reach tailnet addresses (agent pick). `tailnet: false` in the VLAN file keeps it out of the connector's routes, the routes `home/tailnet` turns on and the tailnet policy's lab ranges. `mgmt_pass: false` in the firewall's settings keeps the management VLAN's pass rule out; the role stops if a `tailnet: false` VLAN has settings but no `mgmt_pass`. A VLAN with no settings at all is held, not applied (step 2).
   In the order below. Steps 1 to 3 need the owner's go, and step 4 is an agent step. The private inventory lives only on the Mac, and no agent edits it, so its entries go with the owner's second go:
   1. Owner's go 1, after the pull request merges, at the merge commit on `main`. `tofu plan` then apply in `hosts/terraform/home/network`: it adds the VLAN's VNet and subnet. It reads only the VLAN file, not the private inventory.
   2. Owner's go 2, with step 3. In the private inventory on the Mac: under `opnsense_lab_vlan_settings` add `tenant` with its interface slot, `dhcp: true`, `bootstrap: false` and `mgmt_pass: false`; under `opnsense_lab_agent_box.targets` add `tenant lab SSH` with the VLAN's network address, `prefix: 24` and port 22. Until this step the tenant VLAN has no entry in `opnsense_lab_vlan_settings`, so the role holds it: every OPNsense run, the agent box's included, says once `Held, not applied here (no entry in opnsense_lab_vlan_settings): tenant`, makes no interface, DHCP pool or rule for it, removes nothing for it, and goes on with the other VLANs, whose rules keep their sequences (each VLAN's rules are numbered by its place in the VLAN file, `pos` in `roles/opnsense_lab/vars/main.yml`). Once the entry is there, the role stops if it has no `mgmt_pass`. (Before this, a VLAN with no entry stopped every run, measured on the Mac on 2026-11-18 at 06:39 UTC.) The target takes the box's sixth and last slot, sequence 9, and is wider than the other targets (a /24, not one address) so the box can reach every tenant VM on the VLAN.
   3. Owner's go 2. `ansible-playbook -i inventories/home/ playbooks/opnsense.yml --check --diff`, then without `--check`. expect: the diff adds the VLAN, its interface, DHCP pool and rules, the block rule at 195 and the agent box rule at sequence 9, and changes no existing rule.
   4. Agent step, after step 3. Reach test, read-only. From a VM on VLAN 60, each of these times out: the agent box, the Proxmox host (both of its addresses), c1's API, the home LAN and a `100.x` address; the internet works, and ping and DNS to the firewall work. From the agent box, `ssh` into a VLAN 60 VM reaches it. From the management VLAN and from a tailnet device, VLAN 60 does not answer.
   To remove it, take the VLAN out of the VLAN file and STD-0002, and its settings and target out of the inventory, in one pull request. The role removes the target's rule by itself; it does not remove a removed VLAN's own rules, so those are deleted by hand, which needs the owner's go.
   Known gap, not changed here: every other VLAN's internet rule also passes `100.64.0.0/10`. Closing it alters live rules, so it is the owner's call.

8. Turn on the host's safety net: notifications, backups, then the host firewall in two runs.

   ```sh
   ansible-playbook -i inventories/home/ playbooks/proxmox-safety.yml --tags notify,backup
   ansible-playbook -i inventories/home/ playbooks/proxmox-safety.yml --tags firewall
   ansible-playbook -i inventories/home/ playbooks/proxmox-safety.yml --tags firewall -e '{"proxmox_firewall_enable": true}'
   ```

   why: it goes last because the firewall run's checks probe CT 900 and the paths through OPNsense that steps 2 to 7 make. The second firewall run arms a 10-minute dead-man timer before it switches on ([hosts/ansible/README.md, Host firewall](../../hosts/ansible/README.md#host-firewall)).
   expect: the run ends with the timer cancelled; then set `proxmox_firewall_enable: true` in the inventory. Prove one backup by hand: `vzdump 900 --storage hdd-backup --mode snapshot --compress zstd`, then `pvesm list hdd-backup`.
   note: the CT 900 probe expects the tailnet client to run in CT 900. On a fresh build, run [Install the tailnet client in CT 900](set-up-tailnet-client-in-ct-900.md) first.

## A firewall change from the agent box

Built under a proposed record retired on 2026-11-30 (its line is in [the decisions corrections log](../decisions/CORRECTIONS.md)). The guard files were copied on the owner's go on 2026-11-20, and the box's `check` ran with 0 changes that day; no apply has run from the box yet. Once a controller run with `--tags guard_files -e agent_box_copy_guard_files=true` has put them in `/etc/agent-keys-guard/` (owner `guardops`), a change to the firewall's code in `playbooks/opnsense.yml` or the `opnsense_lab` role applies from the box with no Mac step:

1. Merge the change to `main` (reviewed, green).
2. `sudo -n -u guardops /usr/local/libexec/agent-box/opnsense-prod.sh check`. It prints `check <hash>: N changed, N skipped, N tasks` and the commit, then one line `changed: <task name> (<host label>)` for each changed task (names from the reviewed playbook, never a diff or a value), so each change can be tied to its PR before the pass.
3. The reviewer records its pass: `opnsense-prod.sh pass <commit> <hash> <pass ID> <ISO time> reviewer`. The orchestrator records the go: `opnsense-prod.sh go <commit> <go ID> <ISO time> orchestrator`, where the go ID names the owner's standing go of 2026-11-18. Each ID is `pr-<PR number>-<commit SHA>` (7 to 40 lowercase hex digits, for example `pr-1078-0bde6ef7`) for a GitHub PR review of that commit, or a legacy `cmsg_` message ID; any other form exits 2 and writes nothing.
4. `opnsense-prod.sh apply-recorded <hash>`. It re-checks main's head and refuses, naming what is missing, unless the hash matches and the ledger holds the pass and an unused go. Then it arms the way back, runs the playbook, and confirms or rolls back (below).

Every run of the box's job skips the tag `dns_proof`: that proof runs `dig` on the controller against the mgmt gateway, and the box has neither `dig` nor that path. Prove DNS from the controller or from a tailnet device instead ([Set up lab DNS](set-up-lab-dns.md)).

The Proxmox host's firewall (step 8's `--tags firewall` run; on the box it is `playbooks/proxmox-firewall.yml`, that role alone) goes the same way through the host job: `sudo -n -u hostops /usr/local/libexec/agent-box/proxmox-host.sh check firewall`, then `pass firewall ...` and `go firewall ...`, then `apply-recorded firewall <hash>`. Its values (`proxmox_firewall_home_lan_cidr`, `proxmox_firewall_enable`, `proxmox_firewall_extra_rules` and the nodes the checks probe) come from the host job's inventory, which a controller run with `--tags proxmox_host_inventory` writes from the controller's entry for the host. The dead-man timer guards it as it does from the controller.

expect: `proxmox-host: guard arm ...`, then `proxmox-host: guard confirm ...`, then `applied check <hash> (...)`, and a line in `opnsense-prod.sh log`.

**The way back.** OPNsense 26.7's API has no savepoint or rollback (26.1's firewall API had `savepoint`, `apply/<revision>` and `cancelRollback`; 26.7's `FilterBaseController.php` has none), so the undo is on the Proxmox host, through the host job (`playbooks/opnsense-guard.yml`, run as `hostops`):

- Before the playbook runs, `proxmox-host.sh guard arm` takes a disk snapshot of the firewall's VM (`agentguard`) and starts a timer on the host that, after 15 minutes, leaves a marker file and runs `qm rollback <vmid> agentguard --start 1`. It refuses if a guard snapshot is already there, and then nothing is applied. If the timer can't be started, it deletes the snapshot again and fails, and nothing is applied.
- After the run, a fresh check through the firewall's API must work and the box must still reach GitHub through the firewall. Then `guard confirm` stops the timer and deletes the snapshot. Confirm fails, and keeps the snapshot, if the timer was not armed to the end or has already fired (a run slower than 15 minutes): the apply is then reported as failed, because the host has undone it.
- If the playbook fails, changes a task the check did not show, or the check after it fails, the wrapper runs `guard rollback` at once. The host job reaches the host over the box's lifeline link (its address is the host's lifeline-side IPv4, `agent_box_proxmox_host.address`), not through the firewall, so it still reaches the host when the firewall is down. If even that fails, the host's own timer rolls back.
- **What a rollback loses.** It puts back the whole disk of the firewall's VM as it was at the snapshot, not only the settings. Lost: DHCP leases handed out since, logs, any change made in the web GUI or by another job meanwhile, a certificate renewal, and the configuration backups the firewall wrote since. The VM restarts: about a minute without the lab network. So keep other firewall work away from an apply's 15 minutes, and after a rollback check the certificate and the next daily configuration backup.
- After a rollback, or a confirm that failed, the snapshot stays, so the next apply refuses until it is cleared. Read the apply's log on the box and look at the firewall first, then run `sudo -n -u hostops /usr/local/libexec/agent-box/proxmox-host.sh guard clear`. It deletes the snapshot and the marker, and is refused while the timer is armed. `guard status` shows whether a snapshot, the timer and the marker are there.

If both the box and the host's timer fail, the box's lifeline and the daily configuration backup are still there ([Give the agent box a lifeline](set-up-the-box-lifeline.md)).

## If it fails

- A `tofu apply` that fails part way: run `tofu plan` again and read it; each folder has its own state, so the others are untouched. `tofu destroy` in that folder removes only what it made.
- An apply from the agent box that cut the box off: wait 15 minutes for the host's timer to roll the firewall's VM back, then check `proxmox-host.sh guard status`, read the apply's log on the box, and run `guard clear`.
- Lost the firewall's API after step 7: use the console from step 5. The rules allow the home LAN to the mgmt gateway on tcp 443, so a wrong rule shows up as a timeout from the controller.
- The host firewall locks you out: wait 10 minutes for the dead-man timer, or follow the rollback in [hosts/ansible/README.md, Host firewall](../../hosts/ansible/README.md#host-firewall).

## Afterwards

Set `last-tested`. Record anything the "Still open" list in [hosts/ansible/README.md](../../hosts/ansible/README.md#still-open) names that this run settled.

## Related

- [Rebuild the home lab from bare metal](rebuild-home-lab-from-scratch.md).
- [STD-0002](../standards/0002-ip-address-plan.md): the IP address plan. [D-0011](../decisions/0011-keep-machine-code-in-hosts.md): code in `hosts/`.
- [Spec: Build the home lab from code and the first cluster c1](../specs/0001-home-lab-and-c1.md).
