# Variables with no default are private values. They are filled from the git-ignored home.tfvars
# or as TF_VAR_<name> environment variables, and never written in this repository.

variable "vlans_file" {
  description = "Path to the place's shared VLAN file, which Ansible, home/network and home/tailnet read too (the owner, 2026-10-26 06:08 UTC: one data file). For home: ../../../ansible/inventories/home/group_vars/all/vlans.yml. No default."
  type        = string
}

variable "proxmox_host_address" {
  description = "The Proxmox host's home LAN address, which the connector advertises as a /32 (home/tailnet's connector_extra_routes). Private: it stays out of this public repository (CLAUDE.md rule 4). No default (STD-0004 rule 2)."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{1,3}(\\.[0-9]{1,3}){3}$", var.proxmox_host_address)) && can(cidrhost("${var.proxmox_host_address}/32", 0))
    error_message = "proxmox_host_address must be one IPv4 address, with no prefix length."
  }
}

variable "external_tailnets" {
  description = <<-EOT
    Other tailnets that may share their own devices into this one (Tailscale's declarative node
    sharing, alpha). Keyed by a local alias, which the other tailnet does not see. Each entry names
    the other tailnet's ID, one group of this tailnet that the other tailnet may grant access to,
    and that group's members (login names). The other tailnet never reaches a device here: the
    template writes allowIncomingConnections false itself, so no value can change it. Private: the
    alias, the ID, the group and the logins stay in the git-ignored home.tfvars (CLAUDE.md rule 4).
    Default: none, which renders the policy exactly as it is without this setting.
  EOT
  type = map(object({
    external_id = string
    group       = string
    members     = list(string)
  }))
  default = {}

  validation {
    condition     = length(var.external_tailnets) <= 3
    error_message = "external_tailnets takes at most three entries, Tailscale's limit for declarative node sharing."
  }

  validation {
    condition     = alltrue([for k in keys(var.external_tailnets) : can(regex("^[A-Za-z0-9][A-Za-z0-9_-]{0,62}$", k))])
    error_message = "Each external_tailnets alias must be letters, digits, '-' or '_', starting with a letter or digit, at most 63 characters."
  }

  validation {
    condition     = alltrue([for t in values(var.external_tailnets) : can(regex("^[A-Za-z0-9]{4,64}$", t.external_id))])
    error_message = "Each external_id must be the other tailnet's ID: letters and digits only, as shown under Unique IDs on its admin console's General page."
  }

  validation {
    condition     = alltrue([for t in values(var.external_tailnets) : can(regex("^[a-z0-9][a-z0-9-]{0,62}$", t.group))])
    error_message = "Each group must be a bare group name (lowercase letters, digits and '-'), without the 'group:' prefix."
  }

  validation {
    condition     = length(distinct([for t in values(var.external_tailnets) : t.group])) == length(var.external_tailnets)
    error_message = "Each external_tailnets entry needs its own group, so no group is defined twice."
  }

  validation {
    condition     = alltrue([for t in values(var.external_tailnets) : length(t.members) > 0 && alltrue([for m in t.members : can(regex("^[^\\s\"\\\\]+@[^\\s\"\\\\]+$", m))])])
    error_message = "Each group needs at least one member, and each member is one login name such as name@example.com."
  }
}

variable "share_pod_enabled" {
  description = <<-EOT
    Whether the policy holds the share pod (apps/share-pod on c1): tag:share-pod in each external
    tailnet's allowExternalReferencesTo, its tagOwners line, the agent box's grant to it on tcp 2222,
    and its two policy tests. It takes effect only with at least one external_tailnets entry. Off,
    groups and externalTailnets still render from external_tailnets, with only the group in the
    references, so a live share with no share pod is kept as it is. Turning it on is its own
    tailnet apply (D-0036 rule 8). Default: false.
  EOT
  type        = bool
  default     = false
}

variable "vps_egress_enabled" {
  description = <<-EOT
    Whether the policy holds c1's VPS egress proxy (apps/vps-egress, D-0046 rule 16): tag:c1-vps-egress's
    tagOwners line, its one grant to tag:vps on tcp 3100 (Paperclip), tcp 20128 (OmniRoute) and tcp 18789
    (OpenClaw), for central-hub-app's pods, and its policy and SSH tests. No grant names the tag as a destination, so the VPS gets no path back. Off,
    the policy renders exactly as without this setting. Turning it on is its own tailnet apply
    (D-0036 rule 8). Default: false.
  EOT
  type        = bool
  default     = false
}

variable "vps_lab_llm_targets" {
  description = <<-EOT
    Opt-in /32 IPv4 addresses in the home lab (for example the local GPU inference host) that tag:vps
    may reach on tcp 443 only (Caddy HTTPS reverse proxy fronting loopback-only llama-server and
    system1-server), for Bearer-authenticated local model calls (D-0046 rule 3). No plaintext
    8080/8082, SSH, management or wider subnet port is opened, and the Proxmox host and VLAN .1
    firewall gateways are refused at plan time. Private: single host addresses stay in the
    git-ignored home.tfvars (CLAUDE.md rule 4, STD-0004 rule 1). Default: [], which renders zero
    VPS-to-lab inference grants.
  EOT
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for cidr in var.vps_lab_llm_targets :
      can(regex("^[0-9]{1,3}(\\.[0-9]{1,3}){3}/32$", cidr)) && can(cidrhost(cidr, 0)) && cidr != "0.0.0.0/32" && cidr != "255.255.255.255/32"
    ])
    error_message = "Each vps_lab_llm_targets entry must be a single valid IPv4 host address with /32 (for example 198.51.100.20/32), never a wider subnet, tag or wildcard."
  }

  validation {
    condition     = length(distinct(var.vps_lab_llm_targets)) == length(var.vps_lab_llm_targets)
    error_message = "vps_lab_llm_targets entries must be distinct."
  }
}

variable "vps_lab_gateway_targets" {
  description = <<-EOT
    Opt-in /32 IPv4 addresses in the home lab (for example c1's Cilium Gateway address) that tag:vps may
    reach on tcp 443 only, so VPS agents can call OIDC/Bearer-gated HTTPS endpoints (hub-mcp and Central
    Hub) with zero SSH, Proxmox, OPNsense WebGUI, OpenBao or Kubernetes API access (D-0046 rule 3). The
    Proxmox host and VLAN .1 firewall gateways are refused at plan time. Private: single host addresses
    stay in the git-ignored home.tfvars (CLAUDE.md rule 4, STD-0004 rule 1). Default: [], which renders
    zero VPS-to-lab Gateway grants.
  EOT
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for cidr in var.vps_lab_gateway_targets :
      can(regex("^[0-9]{1,3}(\\.[0-9]{1,3}){3}/32$", cidr)) && can(cidrhost(cidr, 0)) && cidr != "0.0.0.0/32" && cidr != "255.255.255.255/32"
    ])
    error_message = "Each vps_lab_gateway_targets entry must be a single valid IPv4 host address with /32 (for example 198.51.100.25/32), never a wider subnet, tag or wildcard."
  }

  validation {
    condition     = length(distinct(var.vps_lab_gateway_targets)) == length(var.vps_lab_gateway_targets)
    error_message = "vps_lab_gateway_targets entries must be distinct."
  }
}

variable "vps_lab_dns_targets" {
  description = <<-EOT
    Opt-in /32 IPv4 addresses of the private lab DNS resolver (OPNsense Unbound on the mgmt VLAN .1
    gateway, which home/tailnet's tailscale_dns_split_nameservers.lab points private lab app names at)
    that tag:vps may query on udp 53 and tcp 53 only through the subnet router (tag:connector, CT 900)
    when Tailscale Split DNS resolution from the VPS is required (D-0046 rule 3). SSH (22) and web
    management ports (443, 8443, 8006) on those addresses remain explicitly denied, and the Proxmox host
    is refused at plan time. Private: single host addresses stay in the git-ignored home.tfvars
    (CLAUDE.md rule 4, STD-0004 rule 1). Default: [], which renders zero VPS-to-lab DNS grants.
  EOT
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for cidr in var.vps_lab_dns_targets :
      can(regex("^[0-9]{1,3}(\\.[0-9]{1,3}){3}/32$", cidr)) && can(cidrhost(cidr, 0)) && cidr != "0.0.0.0/32" && cidr != "255.255.255.255/32"
    ])
    error_message = "Each vps_lab_dns_targets entry must be a single valid IPv4 host address with /32 (for example 198.51.100.53/32), never a wider subnet, tag or wildcard."
  }

  validation {
    condition     = length(distinct(var.vps_lab_dns_targets)) == length(var.vps_lab_dns_targets)
    error_message = "vps_lab_dns_targets entries must be distinct."
  }
}

variable "agent_box_agent_ssh_users" {
  description = <<-EOT
    Linux users that agent cloud sessions (tag:agent) may sign in as on the agent box
    (tag:agent-box) over Tailscale SSH. Default keeps backward compatibility (["claude"]); private
    home.tfvars may set a neutral session account such as ["agent"]. root, admin, and key-isolation
    accounts are refused.
  EOT
  type        = list(string)
  default     = ["claude"]

  validation {
    condition     = length(var.agent_box_agent_ssh_users) > 0
    error_message = "agent_box_agent_ssh_users must contain at least one Linux username."
  }

  validation {
    condition     = length(distinct(var.agent_box_agent_ssh_users)) == length(var.agent_box_agent_ssh_users)
    error_message = "agent_box_agent_ssh_users entries must be distinct."
  }

  validation {
    condition     = alltrue([for u in var.agent_box_agent_ssh_users : can(regex("^[a-z_][a-z0-9_-]{0,31}$", u))])
    error_message = "Each agent_box_agent_ssh_users entry must be a plain POSIX Linux username (no autogroups, wildcards or spaces)."
  }

  validation {
    condition     = alltrue([for u in var.agent_box_agent_ssh_users : !contains(["root", "admin", "keys", "hostops", "guardops", "invops", "caddy"], u)])
    error_message = "agent_box_agent_ssh_users must never include root, admin, or service/key-isolation accounts (keys, hostops, guardops, invops, caddy)."
  }
}

variable "agent_box_admin_ssh_users" {
  description = <<-EOT
    Linux users that owner devices (autogroup:admin) may sign in as on the agent box
    (tag:agent-box) over Tailscale SSH. Default keeps backward compatibility (["claude", "admin"]);
    private home.tfvars may include a separate human account and neutral agent account such as
    ["owner", "agent", "admin"]. root and key-isolation accounts are refused.
  EOT
  type        = list(string)
  default     = ["claude", "admin"]

  validation {
    condition     = length(var.agent_box_admin_ssh_users) > 0
    error_message = "agent_box_admin_ssh_users must contain at least one Linux username."
  }

  validation {
    condition     = length(distinct(var.agent_box_admin_ssh_users)) == length(var.agent_box_admin_ssh_users)
    error_message = "agent_box_admin_ssh_users entries must be distinct."
  }

  validation {
    condition     = alltrue([for u in var.agent_box_admin_ssh_users : can(regex("^[a-z_][a-z0-9_-]{0,31}$", u))])
    error_message = "Each agent_box_admin_ssh_users entry must be a plain POSIX Linux username (no autogroups, wildcards or spaces)."
  }

  validation {
    condition     = alltrue([for u in var.agent_box_admin_ssh_users : !contains(["root", "keys", "hostops", "guardops", "invops", "caddy"], u)])
    error_message = "agent_box_admin_ssh_users must never include root or service/key-isolation accounts (keys, hostops, guardops, invops, caddy)."
  }
}
