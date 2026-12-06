#!/usr/bin/env bash
# Starter-Hub (hosts/starter-hub/server.py, docs/specs/0014-starter-hub-day0-bootstrap-container.md) against a stub
# rebuild-k8s.sh: preflight, the allowlist, one run at a time, dry-run, apply, redaction, cancel and the page. The
# cases are Python unittest (test_starter_hub.py), standard library only, no network and no lab.
# Usage: .github/hosts-check/tests/test_starter_hub.sh
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
python3 -I "$here/test_starter_hub.py" -v
