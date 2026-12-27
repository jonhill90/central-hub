# Variables with no default are private values. They are filled from the git-ignored home.tfvars
# or as TF_VAR_<name> environment variables, and never written in this repository.

variable "vlans_file" {
  description = "Path to the place's shared VLAN file, which Ansible and home/network read too (the owner, 2026-10-26 06:08 UTC: one data file). For home: ../../../ansible/inventories/home/group_vars/all/vlans.yml. No default."
  type        = string
}

variable "dns_vlan" {
  description = "Name of the VLAN in the shared VLAN file whose .1 address is the lab's DNS server (OPNsense Unbound on the mgmt gateway, STD-0002)."
  type        = string
  default     = "mgmt"
}

variable "zone" {
  description = "The lab's DNS zone, the same value as the inventory's opnsense_dns_zone. Private: the real zone stays out of this public repository (CLAUDE.md rule 4)."
  type        = string
}

variable "split_dns_names" {
  description = "Names under var.zone that tailnet devices ask the lab's DNS server for, each relative to the zone. A name covers itself and every name below it, so c1.prod covers api.c1.prod and *.apps.c1.prod. The app names are the short aliases <app>.<zone> (STD-0001 rule 5), one entry each so the rest of the zone stays public. Every other name in the zone still goes to public DNS."
  type        = list(string)
  default     = ["c1.prod", "opnsense", "pve", "grafana", "argocd", "sso", "jellyfin", "ntfy"]

  validation {
    condition     = length(var.split_dns_names) > 0 && alltrue([for n in var.split_dns_names : can(regex("^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$", n))])
    error_message = "split_dns_names needs at least one name, each lowercase letters, digits, dots and hyphens, relative to the zone (no leading or trailing dot)."
  }
}

variable "app_split_dns_names" {
  description = "App short aliases <app>.<zone> (STD-0001 rule 5) that tailnet devices ask the lab's DNS server for, added to split_dns_names. The names are the apps' own and public, so they live here and a private home.tfvars that sets split_dns_names does not hide them. A name listed in both is one entry."
  type        = list(string)
  default     = ["hub", "mcp", "homeassistant", "mealie", "headlamp", "openbao", "vault"]

  validation {
    condition     = alltrue([for n in var.app_split_dns_names : can(regex("^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$", n))])
    error_message = "app_split_dns_names: each name lowercase letters, digits, dots and hyphens, relative to the zone (no leading or trailing dot)."
  }
}

variable "vps_split_dns_names" {
  description = "VPS app short aliases <app>.<zone> (D-0046) that tailnet devices ask OPNsense Unbound for, added to split_dns_names so a private home.tfvars that sets split_dns_names does not hide them. Each points at the VPS tailnet IPv4 in OPNsense Unbound host overrides, never public Cloudflare DNS."
  type        = list(string)
  default     = ["omniroute", "openclaw", "hermes", "paperclip", "matrix", "manifest", "memory", "palapapps01"]

  validation {
    condition     = alltrue([for n in var.vps_split_dns_names : can(regex("^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$", n))])
    error_message = "vps_split_dns_names: each name lowercase letters, digits, dots and hyphens, relative to the zone (no leading or trailing dot)."
  }
}

variable "agent_box_split_dns_names" {
  description = "Agent-box control-plane short aliases <name>.<zone> (STD-0007) that tailnet devices ask OPNsense Unbound for, added to split_dns_names so a private home.tfvars that sets split_dns_names does not hide them (matching vps_split_dns_names). Staged rollout order: configure OPNsense Unbound overrides (opnsense_lab_agent_box_tailnet_address or opnsense_lab_host_overrides) before applying Tailscale Split DNS. Zero public service A/AAAA/CNAME records."
  type        = list(string)
  default     = ["t3code", "rex", "orca"]

  validation {
    condition     = alltrue([for n in var.agent_box_split_dns_names : can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$", n))])
    error_message = "agent_box_split_dns_names: each name must consist of RFC 1123 lowercase DNS labels separated by single dots (no leading/trailing dots or hyphens, no empty labels)."
  }
}

variable "connector_hostname" {
  description = "Tailnet hostname of the connector (CT 900), the same value as home/remote-access's connector_hostname. Private."
  type        = string
}

variable "connector_extra_routes" {
  description = "Routes the connector already advertises besides the lab VLANs, for example the Proxmox host's home LAN address as a /32. The route list here is the whole list that is turned on, so leaving one out turns it off. Private."
  type        = list(string)
}
