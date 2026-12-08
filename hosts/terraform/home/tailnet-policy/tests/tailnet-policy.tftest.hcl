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
    condition     = strcontains(tailscale_acl.policy.acl, "{\"action\": \"accept\", \"src\": [\"autogroup:admin\"], \"dst\": [\"tag:agent-box\"], \"users\": [\"admin\"]}")
    error_message = "The owner's devices (autogroup:admin) must reach the agent box by Tailscale SSH as user admin, for controller runs."
  }

  assert {
    condition     = length(regexall("\"src\": \\[\"tag:agent-box\"\\]", tailscale_acl.policy.acl)) == 2
    error_message = "tag:agent-box may have exactly one grant and one SSH rule, both to tag:vps (D-0046 rule 4)."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "{\"src\": [\"tag:agent-box\"], \"dst\": [\"tag:vps\"], \"ip\": [\"tcp:22\"]}")
    error_message = "tag:agent-box's one grant must be the VPS on tcp:22."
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

# c1's VPS egress proxy (apps/vps-egress, D-0046 rule 16): one way, c1 to three VPS ports (Paperclip, OmniRoute, OpenClaw).

run "vps_egress_off_renders_no_egress_tag" {
  command = plan

  assert {
    condition     = !strcontains(tailscale_acl.policy.acl, "tag:c1-vps-egress") && !strcontains(tailscale_acl.policy.acl, "tcp:3100") && !strcontains(tailscale_acl.policy.acl, "tcp:20128") && !strcontains(tailscale_acl.policy.acl, "tcp:18789")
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
    condition     = strcontains(tailscale_acl.policy.acl, "{\"src\": [\"tag:c1-vps-egress\"], \"dst\": [\"tag:vps\"], \"ip\": [\"tcp:3100\", \"tcp:20128\", \"tcp:18789\"]}")
    error_message = "The egress proxy's one grant must be tag:vps on tcp 3100, 20128 and 18789."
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
    condition     = strcontains(tailscale_acl.policy.acl, "\"src\":    \"tag:c1-vps-egress\",\n\t\t\t\"accept\": [\"tag:vps:3100\", \"tag:vps:20128\", \"tag:vps:18789\"],\n\t\t\t\"deny\":   [\n\t\t\t\t\"tag:vps:22\", \"tag:vps:5432\", \"tag:vps:6379\", \"tag:vps:6443\",\n\t\t\t\t\"192.0.2.10:22\", \"192.0.2.10:8006\", \"192.0.2.10:443\",")
    error_message = "The policy test must accept tag:c1-vps-egress on tag:vps 3100, 20128 and 18789 and deny it SSH, PostgreSQL, Valkey, 6443 and the Proxmox host."
  }

  assert {
    condition     = alltrue([for v in yamldecode(file(var.vlans_file)).lab_vlans : strcontains(tailscale_acl.policy.acl, "\"${cidrhost(v.cidr, 1)}:22\", \"${cidrhost(v.cidr, 1)}:443\", \"${cidrhost(v.cidr, 1)}:20128\",") if lookup(v, "tailnet", true)])
    error_message = "The policy test must deny tag:c1-vps-egress the first address of every lab VLAN on the tailnet."
  }

  assert {
    condition     = strcontains(tailscale_acl.policy.acl, "\"deny\": [\"tag:c1-vps-egress:3100\", \"tag:c1-vps-egress:20128\", \"tag:c1-vps-egress:18789\", \"tag:c1-vps-egress:1056\", \"tag:c1-vps-egress:22\"]")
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
