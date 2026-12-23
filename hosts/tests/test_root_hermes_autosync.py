"""The c1 root chart lets Argo CD sync the Hermes pilot by itself, without prune.

The hermes-agent Application in hosts/kubernetes/home/c1/root/values.yaml runs
with autoSync true and prune false: OpenBao entry c1/hermes-agent holds the
provider key, so the ExternalSecret has its value, and the pilot is a drill so
nothing is deleted until its cycles have run clean. This pins that state for
hermes-agent and pins every other app's autoSync and prune setting too, so an
unexpected flip in any app fails.
"""

from __future__ import annotations

import copy
import unittest
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
ROOT_VALUES = REPO_ROOT / "hosts" / "kubernetes" / "home" / "c1" / "root" / "values.yaml"

# Every Application in the c1 root chart auto-syncs; hermes-agent joins them.
EXPECTED_AUTO_SYNC_APPS = {
    "metrics-server", "local-path", "jellyfin", "mealie", "vaultwarden", "headlamp",
    "home-assistant", "central-hub-app", "hill90-app", "hub-mcp", "facts-db", "loop-engine",
    "vps-egress", "loki", "alloy", "kube-prometheus-stack", "external-secrets",
    "secret-store", "agent-read", "login-probe", "share-pod", "notebook-runner",
    "hermes-agent", "cert-manager", "gateway", "monitoring-extras", "alerts",
    "openbao-store", "openbao", "openbao-measure", "sandbox", "lldap",
}
# Only these apps delete objects that leave git; hermes-agent stays false (a drill).
EXPECTED_PRUNE_APPS = {
    "central-hub-app", "hub-mcp", "facts-db", "loop-engine", "vps-egress", "gateway",
    "monitoring-extras", "alerts", "openbao-measure", "sandbox",
}


def _load_apps():
    doc = yaml.safe_load(ROOT_VALUES.read_text(encoding="utf-8"))
    return doc.get("apps") or {}


def unexpected_sync_settings(apps):
    """Return a list of sync-setting differences from the pinned state."""
    violations = []
    auto_sync = {name for name, entry in apps.items() if entry.get("autoSync") is True}
    prune = {name for name, entry in apps.items() if entry.get("prune") is True}
    if auto_sync != EXPECTED_AUTO_SYNC_APPS:
        violations.append(
            f"autoSync app set differs: {sorted(auto_sync ^ EXPECTED_AUTO_SYNC_APPS)}"
        )
    if prune != EXPECTED_PRUNE_APPS:
        violations.append(f"prune app set differs: {sorted(prune ^ EXPECTED_PRUNE_APPS)}")
    return violations


class RootHermesAutosyncTests(unittest.TestCase):
    def test_hermes_agent_auto_syncs_with_prune_off(self):
        app = _load_apps()["hermes-agent"]
        self.assertIs(app.get("autoSync"), True)
        self.assertIs(app.get("prune"), False)

    def test_only_pinned_apps_flip_auto_sync_or_prune(self):
        violations = unexpected_sync_settings(_load_apps())
        self.assertEqual([], violations, "; ".join(violations))

    def test_mutations_fail_the_pin(self):
        """prune true, autoSync false, or an unexpected other app must fail."""
        base = _load_apps()
        self.assertEqual([], unexpected_sync_settings(base))

        mutated = copy.deepcopy(base)
        mutated["hermes-agent"]["prune"] = True
        self.assertNotEqual([], unexpected_sync_settings(mutated))

        mutated = copy.deepcopy(base)
        mutated["hermes-agent"]["autoSync"] = False
        self.assertNotEqual([], unexpected_sync_settings(mutated))

        mutated = copy.deepcopy(base)
        mutated["jellyfin"]["prune"] = True
        self.assertNotEqual([], unexpected_sync_settings(mutated))

        mutated = copy.deepcopy(base)
        mutated["a-new-app"] = {"namespace": "a-new-app", "autoSync": True, "prune": False}
        self.assertNotEqual([], unexpected_sync_settings(mutated))


if __name__ == "__main__":
    unittest.main()
