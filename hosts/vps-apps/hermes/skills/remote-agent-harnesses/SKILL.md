---
name: remote-agent-harnesses
description: >-
  Architecture, setup, and daily operation guide for the five remote coding-agent
  control planes on the Linux agent box and macOS: Native Antigravity (agy),
  Rex Server, Herdr, T3 Code, and Orca. Load this skill whenever asked how to choose,
  set up, troubleshoot, or drive coding agents remotely across desktop, Linux
  jumpbox, and mobile devices.
license: MIT
---

# Remote Agent Harnesses (Linux Agent Box + Desktop + Mobile)

All five remote control planes can coexist on the dedicated Linux agent box under the isolated session user (`claude`, with `loginctl enable-linger`, zero read access to `/etc/agent-keys/`, and root-owned wrappers in `/usr/local/bin/`). Look up the live hostname and tailnet IP from the private agent notebook or private inventory (`<agent-box-host>`, `<agent-box-tailscale-ip>`).

## Agent CLIs Installed on the Agent Box (`~/.local/bin/`)

- `agy` (Antigravity CLI) — headless sign-in via `agy login --no-browser`
- `claude` (Claude Code) — sign-in via `claude auth login`
- `codex` (Codex standalone Rust CLI) — sign-in via `codex login`

## Choosing the Right Control Plane

1. **Rex (`rex.service`, Tailscale `:4773`)** — *Always-on raw terminal multiplexer*
   - **License:** Free, closed-source (`libghostty` core is MIT).
   - **Auth:** Native Tailscale identity (`--extra-listen tailnet://<agent-box-tailscale-ip>:4773 --tailnet-allow-identified`), zero SSH/passwords needed once connected over the tailnet.
   - **Clients:** macOS app (`rex hosts add <label> http://<agent-box-tailscale-ip>:4773`) and iOS/iPadOS App Store app (iOS 26+).
   - **Quick CLI:** `rex hosts list`, `rex -S <label> server status`, `rex -S <label> session new <name> --json`, `rex -S <label> send -b <block-id> $'<cmd>\n'`, `rex -S <label> capture -b <block-id>`, `rex -S <label> session kill <session-id>`, `rex __internal skill`.

2. **T3 Code (`t3code.service`, Tailscale `:3773`)** — *Strict-FOSS phone + desktop chat UI*
   - **License:** MIT (`pingdotgg/t3code`).
   - **Clients:** macOS/Linux/Windows desktop, iOS, Android, Web (`T3CODE_LAN=true` for pure Tailscale/LAN without a cloud relay).
   - **Agents:** Built-in Antigravity (`agy 1.5.1+`), Claude Code, Codex, Grok Build, OpenCode, plus any local ACP agent (`hermes acp`).
   - **Pairing:** Run `t3 pair` on the agent box as the session user (never print pairing URLs into shared logs).
   - **Load skill:** `t3-code`.

3. **Orca (`orca-serve.service`, Tailscale `:6768`)** — *Chat ↔ raw Terminal IDE + native Hermes ACP*
   - **License:** MIT (`stablyai/orca`). Headless Linux server tarball (`orca-server-linux-x64.tar.gz`) runs `orca-ide serve --supervise` with `--refuse-public` and `ORCA_TERMINAL_MEMORY_MAX=1536M`.
   - **Clients:** Desktop app + iOS & Android companion apps (Remote Orca Servers & Mobile are Beta).
   - **Agents:** Built-in `agy`, `claude`, `codex`, and `hermes acp` (Hermes 0.23.0+).
   - **Quick CLI:** `orca-ide serve service status`, `orca-ide pair` (desktop), `orca-ide pair --mobile` (phone), `orca-ide skills list`, `orca-ide skills get <orca-cli|orchestration>`, `orca-ide worktree list`.

4. **Herdr (`herdr.service`, Apache-2.0)** — *FOSS terminal multiplexer with agent working/blocked/done hooks*
   - **License:** Apache-2.0 (`herdrdev/herdr`).
   - **Clients:** `herdr` CLI + `Herdr.app` (`herdr machine add <host>`).
   - **Hooks for session user:** `herdr integration install <antigravity-cli|claude|codex>`.
   - **User-boundary note:** `herdr --remote <agent-box-host>` connects over Tailscale SSH as the admin user (matching `policy.hujson.tftpl` for `autogroup:admin -> tag:agent-box`), whereas attaching inside a session-user shell (e.g. via Rex) connects directly to the session user's `herdr.service` (`~/.config/herdr/herdr.sock`).
   - **Quick CLI:** Requires `HERDR_ENV=1` for pane control inside a pane. `herdr status server`, `herdr machine status`, `herdr workspace list`, `herdr agent list`, `herdr --skill`.

5. **Native `agy` (`agy remote-control` & `agy server`)** — *First-party Antigravity mobile/web + SSH*
   - **Always-on Linux daemon:** After `agy login --no-browser`, run `agy remote-control start` (systemd user service -> Antigravity Mobile iOS/Android & `antigravity.google.com`) and `agy server start` (persistent shared local CLI server for `agy agentview`).
   - **Desktop SSH:** Antigravity Desktop App -> Connect over SSH -> `<agent-box-host>`.

## Security & Operations Invariants

- All jumpbox control-plane services MUST run as the unprivileged session user (`claude`), never `root` or `admin`.
- The tailnet policy (`hosts/terraform/home/tailnet-policy/policy.hujson.tftpl`) lets `autogroup:admin` reach `tag:agent-box` on all ports, while `tag:agent` is limited to `tcp:22` and `tag:vps` / other tags have no grant to the agent box.
- Never print pairing links, QR codes, or OAuth tokens into logs or transcripts.
- Verify free RAM and unpacked disk before enabling additional workloads on the agent box.
