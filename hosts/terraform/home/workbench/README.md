# workbench-01 (OpenTofu + Debian Cloud-Init)

Strict-FOSS Proxmox VE root module for `workbench-01`, an isolated preview VM
running rootless Docker Engine, per-branch Docker Compose stacks behind Caddy
wildcard TLS (`*.dev.example.com`), a TTL auto-reaper, and an ephemeral GitHub
Actions runner hook.

## Sizing (Parameterized)

| Parameter | Default | Recommended |
|---|---|---|
| `vcpu_cores` | `8` | `8` |
| `memory_mb` | `24576` | `24576`–`32768` (24–32 GiB) |
| `disk_gb` | `160` | `160` |

## Offline Validation

```bash
tofu -chdir=hosts/terraform/home/workbench init -backend=false
tofu -chdir=hosts/terraform/home/workbench validate
```

## Notes

- Uses only strict-FOSS tools (`STD-0006`): Debian cloud-init, OpenTofu, and Ansible. No Packer, no OrbStack.
- Never place preview stacks on production cluster `c1`.
- Apply live only with an owner-scoped Proxmox token and real private inventory values stored outside this public repo (`D-0013`).
