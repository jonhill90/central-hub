#!/usr/bin/env bash
# A stand-in `tailscale` for CI's AlmaLinux rehearsal (docs/specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md).
# The role reads the tailnet IPv4 with `tailscale ip -4`, and Docker's drop-in waits for it; this answers with the
# address tailnet-standin.service put on the dummy interface tailscale0. The role also reads the tailnet name with
# `tailscale status --self --json`; this answers with a made-up name under example.test. Anything else is refused:
# no tailnet here.
set -euo pipefail
if [ "${1:-}" = ip ] && [ "${2:-}" = -4 ]; then
  ip -4 -o addr show dev tailscale0 | awk '{split($4, a, "/"); print a[1]; exit}' | grep . || exit 1
  exit 0
fi
if [ "${1:-}" = status ] && [ "${2:-}" = --self ] && [ "${3:-}" = --json ]; then
  printf '{"Self": {"DNSName": "vps-standin.example.test."}}\n'
  exit 0
fi
echo "tailscale stand-in: only 'ip -4' and 'status --self --json' are answered here" >&2
exit 2
