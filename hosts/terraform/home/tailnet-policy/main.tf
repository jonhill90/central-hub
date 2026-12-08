# The tailnet policy file (who may reach what), kept in this public repository with tags and the
# lab's address ranges only; the one private value, the Proxmox host's address, is filled in at
# apply time (the owner's yes of 2026-10-17 at 20:23 UTC: tags only, secrets filled in at apply
# time, a leak scan on every PR). The policy itself is policy.hujson.tftpl. External tailnets that
# share devices in (var.external_tailnets) are private values too, filled in the same way.
#
# overwrite_existing_content stays false, so a first apply against a tailnet whose policy was
# edited by hand stops with an error instead of replacing it. Adopt the live policy first with
# `tofu import tailscale_acl.policy acl`, then read the plan's diff before any apply (README).

resource "tailscale_acl" "policy" {
  acl = templatefile("${path.module}/policy.hujson.tftpl", {
    proxmox_host_address = var.proxmox_host_address
    lab_ranges           = [for v in yamldecode(file(var.vlans_file)).lab_vlans : v.cidr if lookup(v, "tailnet", true)]
    external_tailnets    = var.external_tailnets
    # The share pod's tag, owner, grant and tests, only with its own switch and a share to reach.
    share_pod = var.share_pod_enabled && length(var.external_tailnets) > 0
    # The c1 VPS egress proxy's tag, owner, one grant to three VPS ports (Paperclip 3100,
    # OmniRoute 20128, OpenClaw 18789) and its tests, only with its own switch.
    vps_egress = var.vps_egress_enabled
  })

  overwrite_existing_content = false
  reset_acl_on_destroy       = false
}
