"""The c1 root chart's Hermes Agent Application gate and Argo CD sync settings.

TEMPORARY state (step 1 of a two-PR recovery): hermesAgentEnabled is false in
hosts/kubernetes/home/c1/root/values.yaml so the root Application c1 prunes the
stuck child Application hermes-agent and its stuck sync operation. The next PR
reverts hermesAgentEnabled to true, which renders the Application again. The
hermes-agent entry itself stays autoSync true and prune false: OpenBao entry
c1/hermes-agent holds the provider key, so the ExternalSecret has its value,
and the pilot is a drill so nothing is deleted until its cycles have run clean.

This pins that the gate is false, that no Application hermes-agent renders,
that the other 25 rendered Applications keep their exact names, and that every
app's autoSync and prune setting is unchanged.
"""

from __future__ import annotations

import copy
import unittest
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
ROOT_VALUES = REPO_ROOT / "hosts" / "kubernetes" / "home" / "c1" / "root" / "values.yaml"

# Every Application entry in the c1 root chart auto-syncs; hermes-agent's entry
# stays so the next PR's revert renders it again.
EXPECTED_AUTO_SYNC_APPS = {
    "metrics-server", "local-path", "jellyfin", "mealie", "vaultwarden", "headlamp",
    "home-assistant", "central-hub-app", "hill90-app", "hub-mcp", "facts-db", "loop-engine",
    "vps-egress", "loki", "alloy", "kube-prometheus-stack", "external-secrets",
    "secret-store", "agent-read", "login-probe", "share-pod", "notebook-runner",
    "hermes-agent", "cert-manager", "gateway", "monitoring-extras", "alerts",
    "openbao-store", "openbao", "openbao-measure", "sandbox",
}
# Only these apps delete objects that leave git; hermes-agent stays false (a drill).
EXPECTED_PRUNE_APPS = {
    "central-hub-app", "hub-mcp", "facts-db", "loop-engine", "vps-egress", "gateway",
    "monitoring-extras", "alerts", "openbao-measure", "sandbox",
}
# The Applications the root chart renders on c1 with hermesAgentEnabled
# temporarily false: every auto-sync entry whose enabledBy root value is true,
# minus hermes-agent. Pinned by name so a gate or entry change fails.
EXPECTED_RENDERED_APPS = {
    "metrics-server", "local-path", "jellyfin", "mealie", "vaultwarden", "headlamp",
    "home-assistant", "central-hub-app", "hill90-app", "hub-mcp", "facts-db", "loop-engine",
    "vps-egress", "loki", "alloy", "kube-prometheus-stack", "external-secrets",
    "secret-store", "agent-read", "login-probe", "share-pod", "cert-manager", "gateway",
    "monitoring-extras", "alerts",
}


def _load_root():
    return yaml.safe_load(ROOT_VALUES.read_text(encoding="utf-8")) or {}


def _load_apps():
    return _load_root().get("apps") or {}


def rendered_app_names(root, apps):
    """Names the root chart renders: enabledBy must be absent or its root value true."""
    names = set()
    for name, entry in apps.items():
        gate = entry.get("enabledBy")
        if gate and root.get(gate) is not True:
            continue
        names.add(name)
    return names


def gate_violations(root, apps):
    """Return a list of differences from the pinned temporary-disabled state."""
    violations = []
    if root.get("hermesAgentEnabled") is not False:
        violations.append(
            f"hermesAgentEnabled is {root.get('hermesAgentEnabled')!r}, expected false (temporary; revert in the next PR)"
        )
    rendered = rendered_app_names(root, apps)
    if rendered != EXPECTED_RENDERED_APPS:
        violations.append(
            f"rendered Application set differs: {sorted(rendered ^ EXPECTED_RENDERED_APPS)}"
        )
    if "hermes-agent" in rendered:
        violations.append("Application hermes-agent is rendered while the gate is false")
    return violations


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
    def test_hermes_agent_gate_is_temporarily_false_and_not_rendered(self):
        root = _load_root()
        apps = root.get("apps") or {}
        self.assertIs(root.get("hermesAgentEnabled"), False)
        rendered = rendered_app_names(root, apps)
        self.assertNotIn("hermes-agent", rendered)
        self.assertEqual(EXPECTED_RENDERED_APPS, rendered)

    def test_hermes_agent_entry_keeps_auto_sync_with_prune_off_for_the_revert(self):
        app = _load_apps()["hermes-agent"]
        self.assertIs(app.get("autoSync"), True)
        self.assertIs(app.get("prune"), False)
        self.assertEqual("hermesAgentEnabled", app.get("enabledBy"))

    def test_only_pinned_apps_flip_auto_sync_or_prune(self):
        violations = unexpected_sync_settings(_load_apps())
        self.assertEqual([], violations, "; ".join(violations))

    def test_mutations_fail_the_pin(self):
        """The revert, prune true, autoSync false, or an unexpected other app must fail."""
        root = _load_root()
        base = root.get("apps") or {}
        self.assertEqual([], gate_violations(root, base))
        self.assertEqual([], unexpected_sync_settings(base))

        mutated_root = copy.deepcopy(root)
        mutated_root["hermesAgentEnabled"] = True
        self.assertNotEqual([], gate_violations(mutated_root, base))

        mutated_root = copy.deepcopy(root)
        mutated_root["hermesAgentEnabled"] = "false"
        self.assertNotEqual([], gate_violations(mutated_root, base))

        mutated = copy.deepcopy(base)
        mutated["jellyfin"]["enabledBy"] = "hermesAgentEnabled"
        self.assertNotEqual([], gate_violations(root, mutated))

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
