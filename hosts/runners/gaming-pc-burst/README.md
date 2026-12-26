# Gaming PC Burst Worker (Opt-In, Manual Wake Only)

Optional 1-command burst worker script for heavy preview builds or CI jobs
that exceed `workbench-01` capacity.

## Design Rules

- **Manual wake only:** No Wake-on-LAN (WOL) daemon or always-on background service.
- **Strict FOSS (`STD-0006`):** Uses Docker Engine + Docker Compose and optional Tailscale mesh connectivity.
- **Clean drain:** `down` tears down containers, orphans, and ephemeral volumes.

## Usage

```bash
./burst-worker.sh up      # start burst worker stack
./burst-worker.sh status  # inspect running burst containers
./burst-worker.sh down    # cleanly drain and remove ephemeral volumes
```
