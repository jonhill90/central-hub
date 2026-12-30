#!/usr/bin/env python3
"""Fast deterministic check that key central-hub docs match live repo facts."""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def count_tf_roots(rel: str) -> int:
    path = ROOT / rel
    if not path.is_dir():
        raise RuntimeError(f"Missing directory: {path}")
    return sum(1 for p in path.iterdir() if p.is_dir() and any(p.glob("*.tf")))


def count_vps_services() -> list[str]:
    compose = (ROOT / "hosts/vps-apps/compose.yaml").read_text(encoding="utf-8")
    in_services = False
    svcs: list[str] = []
    for line in compose.splitlines():
        if line.strip() == "services:" and not line.startswith(" "):
            in_services = True
            continue
        if in_services:
            if line and not line.startswith(" ") and not line.startswith("#"):
                break
            m = re.match(r"^  ([a-zA-Z0-9_-]+):\s*$", line)
            if m:
                svcs.append(m.group(1))
    return svcs


def read_pinned_commit(app: str) -> str:
    text = (ROOT / f"hosts/kubernetes/home/c1/apps/{app}/values.yaml").read_text(encoding="utf-8")
    m = re.search(r'^\s*commit:\s*"([0-9a-f]{40})"', text, re.MULTILINE)
    if not m:
        raise RuntimeError(f"Could not find pinned commit in {app}/values.yaml")
    return m.group(1)


def main() -> int:
    errors: list[str] = []

    adrs = sorted(p.name for p in (ROOT / "docs/decisions").glob("0*.md"))
    specs = sorted(p.name for p in (ROOT / "docs/specs").glob("0*.md"))
    roles = sum(1 for p in (ROOT / "hosts/ansible/roles").iterdir() if p.is_dir())
    c1_apps = sum(1 for p in (ROOT / "hosts/kubernetes/home/c1/apps").iterdir() if p.is_dir())
    tf_home = count_tf_roots("hosts/terraform/home")
    tf_gcp = count_tf_roots("hosts/terraform/gcp")
    tf_azure = count_tf_roots("hosts/terraform/azure")
    vps_svcs = count_vps_services()
    vps_count = len(vps_svcs)

    pinned_short = read_pinned_commit("central-hub-app")[:8]
    for app in ("hub-mcp", "loop-engine"):
        other = read_pinned_commit(app)[:8]
        if other != pinned_short:
            errors.append(f"Pinned commit mismatch: central-hub-app={pinned_short} vs {app}={other}")

    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    arch = (ROOT / "docs/architecture.md").read_text(encoding="utf-8")
    prd = (ROOT / "docs/PRD.md").read_text(encoding="utf-8")

    if f"commit `{pinned_short}`" not in readme:
        errors.append(f"README.md missing pinned commit `{pinned_short}`")
    if f"commit `{pinned_short}`" not in arch:
        errors.append(f"docs/architecture.md missing pinned commit `{pinned_short}`")

    if f"{vps_count} services" not in arch:
        errors.append(f"docs/architecture.md missing '{vps_count} services'")
    word_map = {11: "eleven", 12: "twelve", 13: "thirteen", 14: "fourteen"}
    vps_word = word_map.get(vps_count, str(vps_count))
    if f"defines {vps_word} services" not in readme and f"defines {vps_count} services" not in readme:
        errors.append(f"README.md missing VPS service count ({vps_count} / {vps_word})")

    expected_prd = [
        f"| Ansible roles | {roles} |",
        f"| Cluster c1 apps | {c1_apps} |",
        f"| VPS Compose services | {vps_count} |",
        f"| OpenTofu roots | {tf_home + tf_gcp + tf_azure} |",
        f"| Decision records (ADRs) | {len(adrs)} |",
        f"| Specs | {len(specs)} |",
    ]
    for row in expected_prd:
        if row not in prd:
            errors.append(f"docs/PRD.md missing row: {row}")

    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    print(
        f"OK: adrs={len(adrs)} specs={len(specs)} roles={roles} "
        f"c1_apps={c1_apps} vps_services={vps_count} "
        f"tf_roots={tf_home + tf_gcp + tf_azure} pinned={pinned_short}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
