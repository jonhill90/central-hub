---
name: t3-code
description: >-
  Operate, configure, and troubleshoot T3 Code (`t3`, MIT, pingdotgg/t3code) — the
  open-source multi-agent control plane for Antigravity (`agy`), Claude Code, Codex,
  OpenCode, Grok Build, and any ACP agent (including `hermes acp`) across Linux
  servers, macOS desktop, web, iOS, and Android. Use when setting up or managing
  `t3` background services, Tailscale/LAN remote access, device pairing, `t3 thread`
  host scripting, `t3 workflow` durable workflows, or T3 MCP integration.
license: MIT
---

# T3 Code (`t3`)

T3 Code (`pingdotgg/t3code`, MIT) runs coding agents on a host machine and exposes one unified desktop, web, and mobile (iOS/Android) interface. It drives your existing agent subscriptions (`agy`, `claude`, `codex`, plus any ACP agent) without reselling tokens.

## Installation & Background Service (Linux / macOS)

- **Install CLI:** `curl -fsSL https://t3.codes/install.sh | sh` (macOS desktop app: `brew install --cask t3-code`).
- **Headless Linux systemd user service (requires `loginctl enable-linger <user>`):**

  ```sh
  mkdir -p ~/.t3
  cat > ~/.t3/service.env <<'EOF'
  T3CODE_LAN=true
  T3CODE_PORT=3773
  EOF
  chmod 600 ~/.t3/service.env
  t3 service install
  ```

- **Manage service:** `t3 service status`, `t3 service restart`, `t3 service uninstall`, `t3 service protect` (memory protection), `t3 update [--yes]`.
- **Unit & logs (Linux):** `~/.config/systemd/user/t3code.service` and `~/.t3/userdata/logs/boot-service.log`.

## Remote Access & Device Pairing

- **Pure Tailscale / LAN (zero cloud relay):** Set `T3CODE_LAN=true` (or run `t3 up --lan`), then run `t3 pair` (or `t3 pair --tailscale`) to generate a one-time QR code / `t3code://pair` link.
- **Check reachability:** `t3 status` or `t3 status --json`.
- **T3 Connect (optional relay):** `t3 up` or `t3 connect --for <email>` (free tier supports up to 3 host machines; auto-upgrades to direct LAN/Tailscale when reachable).
- **Security rule:** Never print pairing URLs/codes into shared logs or chat transcripts — treat them as bearer passwords. Sessions expire after 30 days of inactivity.

## Providers (Antigravity, Claude, Codex, ACP)

- **Built-in providers:** Antigravity (`agy 1.5.1+`, `1.5.22+` recommended), Claude Code (`claude`), Codex (`codex`), OpenCode, Grok Build, Kiro, Pi, Muse Code, fx.
- **Antigravity details:** Loads `~/.gemini/config/mcp_config.json`, `~/.gemini/AGENTS.md`, `~/.gemini/GEMINI.md`, `~/.gemini/config/rules`, and project/global skills; reads quota via `agy usage`.
- **Any local ACP agent (e.g. Hermes):** Settings -> Providers -> Add provider -> Show more -> **Local ACP command** (executable + literal args per row, e.g. `hermes` + `acp`; negotiates ACP v2 with v1 fallback).

## Scripting Threads from the Host (`t3 thread`)

Run directly on the T3 Code server without OAuth:

```sh
id=$(t3 thread start /path/to/repo "Summarize failing tests")
t3 thread send "$id" "Fix the root cause" --wait
t3 thread send "$id" "Review the diff from scratch" --fresh
t3 thread configure "$id" --provider codex --model gpt-5.5 --option reasoningEffort=high
t3 thread show "$id"
t3 thread list
```

- Useful flags: `--worktree <base-branch>`, `--provider <id>`, `--model <slug>`, `--option k=v`, `--wait` (exits `1` on failure/stop, `2` if waiting for user input), `--json` (returns structured JSON instead of a plain thread ID), `-` (prompt from stdin).
- Pass `--fresh` to `t3 thread send` to start a new provider session in the same thread (do not send `/clear`).

## Durable Workflows (`t3 workflow`) & External MCP

- **Workflows:** `t3 workflow start <name> --input '<json>' --key <key>`, `t3 workflow list [--status paused]`, `t3 workflow show <run>`, `t3 workflow resume <run>`, `t3 workflow cancel <run>`, `t3 workflow questions`, `t3 workflow signal '<json>' --run <run> --wait <name>`.
- **External MCP endpoint:** Run `t3 mcp url [--json]` on the host. OAuth requires `https://` (T3 Connect or Tailscale HTTPS) or `localhost`; plain `http://` LAN/Tailscale cannot complete MCP OAuth.

## Primary Docs

- `https://github.com/pingdotgg/t3code/tree/main/docs/user`
