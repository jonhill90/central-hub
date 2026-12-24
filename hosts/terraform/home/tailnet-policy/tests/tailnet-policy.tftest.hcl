# Offline tests for home/tailnet-policy: a plan against a mocked provider, so no tailnet or OAuth
# client is needed. Run from this folder: tofu init -backend=false && tofu test (STD-0005).

mock_provider "tailscale" {}

variables {
  vlans_file           = "../../../ansible/inventories/home/group_vars/all/vlans.yml"
  proxmox_host_address = "192.0.2.10" # made up, as in home.tfvars.example
}

run "policy_fills_in_the_host_and_every_lab_vlan" {
  command = plan

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"192.0.2.10/32\": [\"tag:connector\"]")
    error_message = "The Proxmox host's /32 must be an auto-approved connector route."
  }

  assert {
    condition     = alltrue([for v in yamldecode(file(var.vlans_file)).lab_vlans : strcontains(tailscale_acl.policy.acl, "\"${v.cidr}\": [\"tag:connector\"]") if lookup(v, "tailnet", true)])
    error_message = "Every VLAN in the shared VLAN file must be an auto-approved connector route."
  }

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "$${")
    error_message = "No template placeholder may be left in the rendered policy."
  }
}

run "policy_leaves_out_a_vlan_marked_tailnet_false" {
  command = plan

  assert {
    condition     = alltrue([for v in yamldecode(file(var.vlans_file)).lab_vlans : !strcontains(tailscale_acl.policy.acl, "\"${v.cidr}\"") if !lookup(v, "tailnet", true)])
    error_message = "A VLAN marked tailnet: false in the VLAN file must not appear in the tailnet policy's lab ranges."
  }
}

run "agent_box_gets_ssh_from_agents_and_only_the_vps_out" {
  command = plan

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"action\": \"accept\", \"src\": [\"tag:agent\"], \"dst\": [\"tag:agent-box\"], \"users\": [\"claude\"]}")
    error_message = "Agents must reach the agent box by Tailscale SSH as user claude only."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"action\": \"accept\", \"src\": [\"autogroup:admin\"], \"dst\": [\"tag:agent-box\"], \"users\": [\"claude\", \"admin\"]}")
    error_message = "The owner's devices (autogroup:admin) must reach the agent box by Tailscale SSH as user claude (automated sessions) and admin (break-glass and controller runs)."
  }

  assert {
    condition     = length(regexall("\"src\": \\[\"autogroup:admin\"\\], \"dst\": \\[\"tag:agent-box\"\\]", tailscale_acl.policy.acl)) == 1
    error_message = "autogroup:admin may have exactly one SSH rule to tag:agent-box, limited to users claude and admin."
  }

  assert {
    condition     = length(regexall("\"src\": \\[\"tag:agent-box\"\\]", tailscale_acl.policy.acl)) == 2
    error_message = "tag:agent-box may have exactly one grant and one SSH rule, both to tag:vps (D-0046 rule 4)."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"src\": [\"tag:agent-box\"], \"dst\": [\"tag:vps\"], \"ip\": [\"tcp:22\"]}")
    error_message = "tag:agent-box's one grant must be the VPS on tcp:22."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"src\": \"tag:agent\", \"dst\": [\"tag:agent-box\"], \"accept\": [\"claude\"], \"deny\": [\"root\", \"admin\", \"keys\", \"hostops\", \"guardops\", \"invops\", \"caddy\"]}")
    error_message = "sshTests must accept tag:agent as claude and deny root, admin, and service/key-isolation accounts on tag:agent-box by default."
  }
}

run "vps_logins_are_narrowed_and_github_actions_is_gone" {
  command = plan

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"action\": \"accept\", \"src\": [\"tag:agent\"], \"dst\": [\"tag:vps\"], \"users\": [\"deploy\"]}")
    error_message = "Agent sessions must sign in to the VPS as deploy only (D-0046 rule 4, S1)."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"action\": \"accept\", \"src\": [\"tag:agent-box\"], \"dst\": [\"tag:vps\"], \"users\": [\"deploy\"]}")
    error_message = "The agent box must sign in to the VPS as deploy only (D-0046 rule 4, S4)."
  }

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "\"src\": [\"tag:github-actions\"]")
    error_message = "tag:github-actions must have no grant or SSH rule (D-0046 rule 4, S1)."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"sshTests\"") && strcontains(tailscale_acl.policy.acl, "{\"src\": \"tag:agent\", \"dst\": [\"tag:vps\"], \"accept\": [\"deploy\"], \"deny\": [\"root\", \"paperclip\", \"omniroute\", \"openclaw\", \"hermes\"]}")
    error_message = "The policy must carry the SSH test that denies root and the app users to agent sessions."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"src\": \"tag:agent-box\", \"dst\": [\"tag:vps\"], \"accept\": [\"deploy\"], \"deny\": [\"root\", \"paperclip\", \"omniroute\", \"openclaw\", \"hermes\"]}")
    error_message = "The policy must carry the SSH test that denies root and the app users to the agent box (D-0046 rule 4, S4)."
  }
}

run "the_vps_is_denied_the_host_and_every_lab_vlan" {
  command = plan

  assert {
    condition     = alltrue([for v in yamldecode(file(var.vlans_file)).lab_vlans : strcontains(tailscale_acl.policy.acl, "\"${cidrhost(v.cidr, 1)}:22\", \"${cidrhost(v.cidr, 1)}:443\",") if lookup(v, "tailnet", true)])
    error_message = "The policy test must deny tag:vps the first address of every lab VLAN on the tailnet (D-0046 rule 3)."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"src\":  \"tag:vps\",") && strcontains(tailscale_acl.policy.acl, "\"192.0.2.10:22\", \"192.0.2.10:8006\", \"192.0.2.10:443\",")
    error_message = "The policy test must deny tag:vps the Proxmox host (D-0046 rule 3)."
  }
}

run "agents_reach_the_vps_on_ssh_only_and_never_a_kubernetes_api" {
  command = plan

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"src\": [\"tag:agent\"], \"dst\": [\"tag:vps\"], \"ip\": [\"tcp:22\"]}")
    error_message = "tag:agent's grant to tag:vps must be tcp:22 only; the VPS runs rootless Podman, not Kubernetes (D-0046)."
  }

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "tcp:6443")
    error_message = "No grant may open tcp:6443: the VPS has no Kubernetes API."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"src\":    \"tag:agent\",\n\t\t\t\"accept\": [\"tag:vps:22\"],\n\t\t\t\"deny\":   [\"tag:vps:6443\"],")
    error_message = "The policy test must accept tag:agent on tag:vps:22 and deny it tag:vps:6443."
  }
}

run "agents_are_denied_the_host_web_and_desktop_ports" {
  command = plan

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"deny\":   [\"192.0.2.10:8006\", \"192.0.2.10:443\", \"192.0.2.10:3389\"]")
    error_message = "The policy test must deny tag:agent the Proxmox host's ports 8006, 443 and 3389."
  }
}

run "policy_never_replaces_a_policy_it_has_not_adopted" {
  command = plan

  assert {
    condition     = tailscale_acl.policy.overwrite_existing_content == false && tailscale_acl.policy.reset_acl_on_destroy == false
    error_message = "The policy must not overwrite a live policy it has not adopted, or reset it on destroy."
  }
}

run "rejects_an_address_with_a_prefix" {
  command = plan

  variables {
    proxmox_host_address = "192.0.2.10/32"
  }

  expect_failures = [var.proxmox_host_address]
}

# External tailnets (declarative node sharing). All values below are made up, in the shape
# home.tfvars.example uses.

run "no_external_tailnets_renders_no_groups_or_sharing" {
  command = plan

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "\"groups\"") && !strcontains(tailscale_acl.policy.acl, "\"externalTailnets\"")
    error_message = "With no external tailnets, the policy must have no groups or externalTailnets section, as before this setting."
  }
}

run "an_external_tailnet_gets_its_group_and_no_incoming_connections" {
  command = plan

  variables {
    share_pod_enabled = true
    external_tailnets = {
      example = {
        external_id = "T123456CNTRL"
        group       = "example-admins"
        members     = ["owner@example.com"]
      }
    }
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"group:example-admins\": [\"owner@example.com\"]")
    error_message = "The group must be defined with its members."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"example\": {") && strcontains(tailscale_acl.policy.acl, "\"externalID\":                \"T123456CNTRL\"")
    error_message = "The external tailnet must be listed under its alias with its ID."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"allowIncomingConnections\":  false") && !strcontains(tailscale_acl.policy.acl, "\"allowIncomingConnections\":  true")
    error_message = "allowIncomingConnections must be false: an external tailnet never reaches a device in this one."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"allowExternalReferencesTo\": [\"group:example-admins\", \"tag:share-pod\"]")
    error_message = "The external tailnet may reference only its own group and the share pod's tag."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"src\": [\"tag:agent-box\"], \"dst\": [\"tag:share-pod\"], \"ip\": [\"tcp:2222\"]}")
    error_message = "The agent box must reach the share pod on tcp 2222 and nothing else."
  }

  assert {
    condition     = length(regexall("\"src\": \\[\"tag:agent-box\"\\]", tailscale_acl.policy.acl)) == 3
    error_message = "With the share pod, tag:agent-box has exactly its grant and SSH rule to tag:vps and its grant to the share pod (D-0046 rule 4)."
  }

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "\"src\": [\"tag:share-pod\"]")
    error_message = "The share pod must have no grant of its own: it reaches nothing in this tailnet."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"tag:share-pod\":      [\"autogroup:admin\"]")
    error_message = "tag:share-pod must be owned by admins only."
  }
}

run "no_external_tailnets_renders_no_share_pod" {
  command = plan

  variables {
    share_pod_enabled = true
  }

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "tag:share-pod")
    error_message = "With no external tailnets, the policy must not mention the share pod, even with share_pod_enabled."
  }
}

run "an_external_tailnet_without_the_share_pod_switch_keeps_only_the_group" {
  command = plan

  variables {
    external_tailnets = {
      example = {
        external_id = "T123456CNTRL"
        group       = "example-admins"
        members     = ["owner@example.com"]
      }
    }
  }

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "tag:share-pod")
    error_message = "With share_pod_enabled false (the default), no share-pod tag, owner, grant or test may render."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"allowExternalReferencesTo\": [\"group:example-admins\"],")
    error_message = "With the share pod off, the external tailnet may reference only its group."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"group:example-admins\": [\"owner@example.com\"]") && strcontains(tailscale_acl.policy.acl, "\"externalID\":                \"T123456CNTRL\"") && strcontains(tailscale_acl.policy.acl, "\"allowIncomingConnections\":  false")
    error_message = "With the share pod off, groups and externalTailnets still render from external_tailnets."
  }
}

run "rejects_a_fourth_external_tailnet" {
  command = plan

  variables {
    external_tailnets = {
      a = { external_id = "T1111CNTRL", group = "a-admins", members = ["owner@example.com"] }
      b = { external_id = "T2222CNTRL", group = "b-admins", members = ["owner@example.com"] }
      c = { external_id = "T3333CNTRL", group = "c-admins", members = ["owner@example.com"] }
      d = { external_id = "T4444CNTRL", group = "d-admins", members = ["owner@example.com"] }
    }
  }

  expect_failures = [var.external_tailnets]
}

run "rejects_an_external_id_that_is_not_letters_and_digits" {
  command = plan

  variables {
    external_tailnets = {
      example = { external_id = "T123\", \"allowIncomingConnections\": true, \"x", group = "example-admins", members = ["owner@example.com"] }
    }
  }

  expect_failures = [var.external_tailnets]
}

run "rejects_a_group_with_its_prefix" {
  command = plan

  variables {
    external_tailnets = {
      example = { external_id = "T123456CNTRL", group = "group:example-admins", members = ["owner@example.com"] }
    }
  }

  expect_failures = [var.external_tailnets]
}

run "rejects_a_group_with_no_members" {
  command = plan

  variables {
    external_tailnets = {
      example = { external_id = "T123456CNTRL", group = "example-admins", members = [] }
    }
  }

  expect_failures = [var.external_tailnets]
}

run "rejects_two_entries_with_one_group" {
  command = plan

  variables {
    external_tailnets = {
      a = { external_id = "T1111CNTRL", group = "shared-admins", members = ["owner@example.com"] }
      b = { external_id = "T2222CNTRL", group = "shared-admins", members = ["owner@example.com"] }
    }
  }

  expect_failures = [var.external_tailnets]
}

# c1's VPS egress proxy (apps/vps-egress, D-0046 rule 16): one way, c1 to four VPS ports (443, Paperclip, OmniRoute, OpenClaw).

run "vps_egress_off_renders_no_egress_tag" {
  command = plan

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "tag:c1-vps-egress") && !strcontains(tailscale_acl.policy.acl, "tcp:443") && !strcontains(tailscale_acl.policy.acl, "tcp:3100") && !strcontains(tailscale_acl.policy.acl, "tcp:20128") && !strcontains(tailscale_acl.policy.acl, "tcp:18789")
    error_message = "With vps_egress_enabled false (the default), no egress tag, owner, grant or test may render."
  }

  assert {
    condition     = length(regexall("\"src\": \\[\"tag:agent-box\"\\]", tailscale_acl.policy.acl)) == 2 && length(regexall("\\{\"src\": \"tag:[a-z-]+\", \"dst\": \\[\"tag:vps\"\\]", tailscale_acl.policy.acl)) == 2
    error_message = "With vps_egress_enabled false, the grants and SSH tests must be as before this setting."
  }
}

run "vps_egress_reaches_three_vps_ports_one_way" {
  command = plan

  variables {
    vps_egress_enabled = true
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"tag:c1-vps-egress\":  [\"autogroup:admin\"]")
    error_message = "tag:c1-vps-egress must be owned by admins only."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"src\": [\"tag:c1-vps-egress\"], \"dst\": [\"tag:vps\"], \"ip\": [\"tcp:443\", \"tcp:3100\", \"tcp:20128\", \"tcp:18789\"]}")
    error_message = "The egress proxy's one grant must be tag:vps on tcp 443, 3100, 20128 and 18789."
  }

  assert {
    condition     = length(regexall("\"src\": \\[\"tag:c1-vps-egress\"\\]", tailscale_acl.policy.acl)) == 1
    error_message = "tag:c1-vps-egress may have exactly one grant and no SSH rule."
  }

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "\"dst\": [\"tag:c1-vps-egress\"]") && length(regexall("\"dst\": \\[[^]]*tag:c1-vps-egress", tailscale_acl.policy.acl)) == 0
    error_message = "No grant or SSH rule may name tag:c1-vps-egress as a destination: the VPS gets no path back."
  }

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "tcp:6443") && !strcontains(tailscale_acl.policy.acl, "tcp:6379") && !strcontains(tailscale_acl.policy.acl, "tcp:5432")
    error_message = "No grant may open the VPS's Kubernetes API, Valkey or PostgreSQL ports."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"src\":    \"tag:c1-vps-egress\",\n\t\t\t\"accept\": [\"tag:vps:443\", \"tag:vps:3100\", \"tag:vps:20128\", \"tag:vps:18789\"],\n\t\t\t\"deny\":   [\n\t\t\t\t\"tag:vps:22\", \"tag:vps:5432\", \"tag:vps:6379\", \"tag:vps:6443\",\n\t\t\t\t\"192.0.2.10:22\", \"192.0.2.10:8006\", \"192.0.2.10:443\",")
    error_message = "The policy test must accept tag:c1-vps-egress on tag:vps 443, 3100, 20128 and 18789 and deny it SSH, PostgreSQL, Valkey, 6443 and the Proxmox host."
  }

  assert {
    condition     = alltrue([for v in yamldecode(file(var.vlans_file)).lab_vlans : strcontains(tailscale_acl.policy.acl, "\"${cidrhost(v.cidr, 1)}:22\", \"${cidrhost(v.cidr, 1)}:443\", \"${cidrhost(v.cidr, 1)}:20128\",") if lookup(v, "tailnet", true)])
    error_message = "The policy test must deny tag:c1-vps-egress the first address of every lab VLAN on the tailnet."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"deny\": [\"tag:c1-vps-egress:443\", \"tag:c1-vps-egress:3100\", \"tag:c1-vps-egress:20128\", \"tag:c1-vps-egress:18789\", \"tag:c1-vps-egress:1056\", \"tag:c1-vps-egress:22\"]")
    error_message = "The policy test must deny tag:vps every port on the egress proxy (one way only)."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"src\":  \"tag:vps\",") && strcontains(tailscale_acl.policy.acl, "\"192.0.2.10:22\", \"192.0.2.10:8006\", \"192.0.2.10:443\",\n")
    error_message = "The policy test that denies tag:vps the Proxmox host and the lab must still render."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"src\": \"tag:c1-vps-egress\", \"dst\": [\"tag:vps\"], \"deny\": [\"root\", \"deploy\", \"paperclip\", \"omniroute\", \"openclaw\", \"hermes\"]}")
    error_message = "The SSH test must deny tag:c1-vps-egress every login on the VPS: root, deploy and the app users."
  }

  assert {
    condition     = length(regexall("\"src\": \\[\"tag:agent-box\"\\]", tailscale_acl.policy.acl)) == 2 && !strcontains(tailscale_acl.policy.acl, "tag:share-pod")
    error_message = "Turning on the egress proxy must not change the agent box's rules or bring in the share pod."
  }
}

# Opt-in zero-trust narrow-port VPS-to-lab grants (D-0046 rule 3). All values below are made-up
# RFC 5737 TEST-NET-2 /32 addresses, as in home.tfvars.example.

run "vps_to_lab_default_off_renders_zero_vps_grants" {
  command = plan

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "\"src\": [\"tag:vps\"]") && length(regexall("\"src\": \\[[^]]*tag:vps", tailscale_acl.policy.acl)) == 0
    error_message = "By default (opt-in lists empty), tag:vps must have zero grants or SSH rules."
  }

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "tcp:8080") && !strcontains(tailscale_acl.policy.acl, "tcp:8082") && !strcontains(tailscale_acl.policy.acl, "udp:53") && !strcontains(tailscale_acl.policy.acl, "tcp:53")
    error_message = "With VPS-to-lab targets off by default, no 8080, 8082 or 53 grant may render."
  }
}

run "vps_to_lab_enabled_grants_only_pinned_llm_and_gateway_ports" {
  command = plan

  variables {
    vps_lab_llm_targets     = ["198.51.100.20/32"]
    vps_lab_gateway_targets = ["198.51.100.25/32"]
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"src\": [\"tag:vps\"], \"dst\": [\"198.51.100.20/32\"], \"ip\": [\"tcp:443\"]}")
    error_message = "tag:vps must be granted only tcp:443 on vps_lab_llm_targets."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"src\": [\"tag:vps\"], \"dst\": [\"198.51.100.25/32\"], \"ip\": [\"tcp:443\"]}")
    error_message = "tag:vps must be granted only tcp:443 on vps_lab_gateway_targets."
  }

  assert {
    condition     = length(regexall("\"src\": \\[\"tag:vps\"\\]", tailscale_acl.policy.acl)) == 2
    error_message = "With LLM and Gateway targets enabled (and DNS omitted), tag:vps must have exactly those two grants and zero SSH rules."
  }

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "tcp:8006") && !strcontains(tailscale_acl.policy.acl, "tcp:8443") && !strcontains(tailscale_acl.policy.acl, "tcp:8200") && !strcontains(tailscale_acl.policy.acl, "tcp:6443") && !strcontains(tailscale_acl.policy.acl, "udp:53") && !strcontains(tailscale_acl.policy.acl, "tcp:53")
    error_message = "No grant may open Proxmox (8006), OPNsense admin (8443), OpenBao (8200), Kubernetes API (6443), or DNS (53) when vps_lab_dns_targets is unset."
  }

  assert {
    condition     = length(regexall("\\{\"src\": \\[\"tag:vps\"\\][^}]*tcp:22", tailscale_acl.policy.acl)) == 0
    error_message = "No grant from tag:vps may ever include SSH (tcp:22)."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"accept\": [\"198.51.100.20:443\"]") && strcontains(tailscale_acl.policy.acl, "\"198.51.100.20:22\", \"198.51.100.20:80\", \"198.51.100.20:8080\", \"198.51.100.20:8082\", \"198.51.100.20:8006\", \"198.51.100.20:6443\", \"198.51.100.20:8200\", \"198.51.100.20:8443\",")
    error_message = "Policy tests must accept tag:vps on the LLM target's TCP 443 and deny SSH (22), plaintext HTTP (80, 8080, 8082), Proxmox (8006), Kubernetes API (6443), OpenBao (8200) and OPNsense (8443)."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"accept\": [\"198.51.100.25:443\"]") && strcontains(tailscale_acl.policy.acl, "\"198.51.100.25:22\", \"198.51.100.25:80\", \"198.51.100.25:8006\", \"198.51.100.25:6443\", \"198.51.100.25:8200\", \"198.51.100.25:8443\", \"198.51.100.25:8080\", \"198.51.100.25:8082\",")
    error_message = "Policy tests must accept tag:vps on the Gateway target's TCP 443 and deny SSH (22), HTTP (80), Proxmox (8006), Kubernetes API (6443), OpenBao (8200), OPNsense (8443) and LLM ports."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"192.0.2.10:22\", \"192.0.2.10:8006\", \"192.0.2.10:443\",") && alltrue([for v in yamldecode(file(var.vlans_file)).lab_vlans : strcontains(tailscale_acl.policy.acl, "\"${cidrhost(v.cidr, 1)}:22\", \"${cidrhost(v.cidr, 1)}:443\",") if lookup(v, "tailnet", true)])
    error_message = "Even with VPS-to-lab targets enabled, Proxmox (22, 8006, 443) and every lab VLAN .1 gateway (22, 443) must remain explicitly denied."
  }
}

run "vps_to_lab_split_dns_grants_only_port_53_and_keeps_admin_ports_denied" {
  command = plan

  variables {
    vps_lab_llm_targets     = ["198.51.100.20/32"]
    vps_lab_gateway_targets = ["198.51.100.25/32"]
    vps_lab_dns_targets     = ["198.51.100.53/32"]
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"src\": [\"tag:vps\"], \"dst\": [\"198.51.100.53/32\"], \"ip\": [\"udp:53\", \"tcp:53\"]}")
    error_message = "When vps_lab_dns_targets is set, tag:vps must be granted udp:53 and tcp:53 on that /32 target only."
  }

  assert {
    condition     = length(regexall("\"src\": \\[\"tag:vps\"\\]", tailscale_acl.policy.acl)) == 3
    error_message = "With LLM, Gateway and Split DNS targets enabled, tag:vps must have exactly three grants and zero SSH rules."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"proto\":  \"udp\",\n\t\t\t\"accept\": [\"198.51.100.53:53\"]") && strcontains(tailscale_acl.policy.acl, "\"proto\":  \"tcp\",\n\t\t\t\"accept\": [\"198.51.100.53:53\"]") && strcontains(tailscale_acl.policy.acl, "\"198.51.100.53:22\", \"198.51.100.53:8006\", \"198.51.100.53:6443\", \"198.51.100.53:8200\", \"198.51.100.53:8443\", \"198.51.100.53:443\",")
    error_message = "Policy tests for vps_lab_dns_targets must accept UDP/TCP 53 and deny SSH (22) and web/admin ports (443, 8006, 6443, 8200, 8443)."
  }
}

run "rejects_a_vps_lab_llm_subnet_wider_than_slash_32" {
  command = plan

  variables {
    vps_lab_llm_targets = ["198.51.100.0/24"]
  }

  expect_failures = [var.vps_lab_llm_targets]
}

run "rejects_a_vps_lab_gateway_target_without_slash_32" {
  command = plan

  variables {
    vps_lab_gateway_targets = ["198.51.100.25"]
  }

  expect_failures = [var.vps_lab_gateway_targets]
}

run "rejects_a_vps_lab_dns_wildcard_or_tag" {
  command = plan

  variables {
    vps_lab_dns_targets = ["tag:connector"]
  }

  expect_failures = [var.vps_lab_dns_targets]
}

run "rejects_proxmox_host_in_vps_lab_gateway_targets" {
  command = plan

  variables {
    vps_lab_gateway_targets = ["192.0.2.10/32"]
  }

  expect_failures = [tailscale_acl.policy]
}

run "rejects_vlan_firewall_gateway_in_vps_lab_gateway_targets" {
  command = plan

  variables {
    vps_lab_gateway_targets = ["${cidrhost(yamldecode(file("../../../ansible/inventories/home/group_vars/all/vlans.yml")).lab_vlans[0].cidr, 1)}/32"]
  }

  expect_failures = [tailscale_acl.policy]
}

run "allows_mgmt_vlan_unbound_in_vps_lab_dns_targets_while_denying_ssh_and_https" {
  command = plan

  variables {
    vps_lab_dns_targets = ["${cidrhost(one([for v in yamldecode(file("../../../ansible/inventories/home/group_vars/all/vlans.yml")).lab_vlans : v.cidr if v.name == "mgmt"]), 1)}/32"]
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"ip\": [\"udp:53\", \"tcp:53\"]") && !strcontains(tailscale_acl.policy.acl, "tcp:8080")
    error_message = "The mgmt .1 Unbound resolver may be granted udp:53 and tcp:53 in vps_lab_dns_targets while SSH and HTTPS stay denied."
  }
}

run "agent_box_https_and_control_plane_ports_are_denied_to_agent_and_vps" {
  command = plan

  assert {
    condition = can(regex(
      "\"src\":\\s*\"tag:agent\",\\s*\"accept\":\\s*\\[\"tag:agent-box:22\"\\],\\s*\"deny\":\\s*\\[\"tag:agent-box:443\",\\s*\"tag:agent-box:3773\",\\s*\"tag:agent-box:4773\",\\s*\"tag:agent-box:6768\"\\]",
      tailscale_acl.policy.acl
    ))
    error_message = "The policy tests must independently assert that tag:agent is accepted only on tag:agent-box:22 and denied 443, 3773, 4773, and 6768 (STD-0007)."
  }

  assert {
    condition = can(regex(
      "\"src\":\\s*\"tag:vps\",\\s*\"deny\":\\s*\\[[^\\]]*\"tag:agent-box:22\",\\s*\"tag:agent-box:443\",\\s*\"tag:agent-box:3773\",\\s*\"tag:agent-box:4773\",\\s*\"tag:agent-box:6768\"",
      tailscale_acl.policy.acl
    ))
    error_message = "The policy tests must independently assert that tag:vps is denied tag:agent-box on 22, 443, 3773, 4773, and 6768 (STD-0007)."
  }
}

# Parameterized jumpbox SSH users (human + neutral agent split). Generic placeholders only.

run "agent_box_custom_ssh_users_separate_human_and_agent_accounts" {
  command = plan

  variables {
    agent_box_agent_ssh_users = ["agent"]
    agent_box_admin_ssh_users = ["owner", "agent", "admin"]
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"action\": \"accept\", \"src\": [\"tag:agent\"], \"dst\": [\"tag:agent-box\"], \"users\": [\"agent\"]}")
    error_message = "tag:agent must sign in to tag:agent-box as the configured neutral agent user only."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"action\": \"accept\", \"src\": [\"autogroup:admin\"], \"dst\": [\"tag:agent-box\"], \"users\": [\"owner\", \"agent\", \"admin\"]}")
    error_message = "autogroup:admin must sign in to tag:agent-box as the configured human, agent, and admin users."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"src\": \"tag:agent\", \"dst\": [\"tag:agent-box\"], \"accept\": [\"agent\"], \"deny\": [\"root\", \"admin\", \"keys\", \"hostops\", \"guardops\", \"invops\", \"caddy\", \"owner\"]}")
    error_message = "sshTests must accept tag:agent as agent and deny root, admin, service/key-isolation accounts, and the human user on tag:agent-box."
  }

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "\"claude\"")
    error_message = "Custom agent_box SSH user lists must not leave the default claude username in the rendered policy."
  }
}

run "rejects_root_in_agent_box_agent_ssh_users" {
  command = plan

  variables {
    agent_box_agent_ssh_users = ["root"]
  }

  expect_failures = [var.agent_box_agent_ssh_users]
}

run "rejects_admin_in_agent_box_agent_ssh_users" {
  command = plan

  variables {
    agent_box_agent_ssh_users = ["admin"]
  }

  expect_failures = [var.agent_box_agent_ssh_users]
}

run "rejects_empty_agent_box_agent_ssh_users" {
  command = plan

  variables {
    agent_box_agent_ssh_users = []
  }

  expect_failures = [var.agent_box_agent_ssh_users]
}

run "rejects_root_in_agent_box_admin_ssh_users" {
  command = plan

  variables {
    agent_box_admin_ssh_users = ["owner", "root"]
  }

  expect_failures = [var.agent_box_admin_ssh_users]
}

run "rejects_empty_agent_box_admin_ssh_users" {
  command = plan

  variables {
    agent_box_admin_ssh_users = []
  }

  expect_failures = [var.agent_box_admin_ssh_users]
}

run "rejects_key_isolation_user_in_agent_box_admin_ssh_users" {
  command = plan

  variables {
    agent_box_admin_ssh_users = ["owner", "keys"]
  }

  expect_failures = [var.agent_box_admin_ssh_users]
}

run "rejects_caddy_in_agent_box_admin_ssh_users" {
  command = plan

  variables {
    agent_box_admin_ssh_users = ["owner", "caddy"]
  }

  expect_failures = [var.agent_box_admin_ssh_users]
}

run "rejects_autogroup_in_agent_box_admin_ssh_users" {
  command = plan

  variables {
    agent_box_admin_ssh_users = ["autogroup:nonroot"]
  }

  expect_failures = [var.agent_box_admin_ssh_users]
}
