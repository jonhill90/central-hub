"""Unit tests for OPS-02, OPS-03, and OPS-06 codification in vps_app_host."""

from __future__ import annotations

import os
import re
import unittest
from pathlib import Path
from typing import Any

try:
    import jinja2
except ImportError:  # pragma: no cover - bare stdlib fallback
    jinja2 = None  # type: ignore[assignment]

try:
    import yaml
except ImportError:  # pragma: no cover - bare stdlib fallback
    yaml = None  # type: ignore[assignment]

REPO_ROOT = Path(__file__).resolve().parents[2]
VPS_ROLE = REPO_ROOT / "hosts" / "ansible" / "roles" / "vps_app_host"
AGENT_BOX_ROLE = REPO_ROOT / "hosts" / "ansible" / "roles" / "agent_box"

NEW_OPS_GUARDS_VARS = (
    "vps_app_host_budget_watcher_enabled",
    "vps_app_host_budget_watcher_path",
    "vps_app_host_budget_watcher_src",
    "vps_app_host_budget_watcher_state_dir",
    "vps_app_host_budget_watcher_env_file",
    "vps_app_host_budget_watcher_schedule",
    "vps_app_host_budget_watcher_randomized_delay",
    "vps_app_host_budget_watcher_openrouter_limit_usd",
    "vps_app_host_budget_watcher_gcp_receipt",
    "vps_app_host_budget_watcher_gcp_ultra_limit_usd",
    "vps_app_host_budget_watcher_gcp_credit_limit_usd",
    "vps_app_host_budget_watcher_colab_log",
    "vps_app_host_budget_watcher_colab_limit_minutes",
    "vps_app_host_budget_watcher_sentinel_file",
    "vps_app_host_budget_watcher_alert_channel",
    "vps_app_host_quarantine_gate_enabled",
    "vps_app_host_quarantine_gate_path",
    "vps_app_host_quarantine_gate_src",
    "vps_app_host_openclaw_memory_enabled",
    "vps_app_host_openclaw_memory_path",
    "vps_app_host_openclaw_memory_domain",
    "vps_app_host_openclaw_memory_notebook_repo",
    "vps_app_host_openclaw_memory_lab_gateway_ip",
    "vps_app_host_openclaw_memory_vps_ip",
    "vps_app_host_openclaw_memory_llm_host",
    "vps_app_host_openclaw_memory_llm_ip",
    "vps_app_host_openclaw_memory_preferred_models",
    "vps_app_host_openclaw_memory_fast_open_models",
    "vps_app_host_openclaw_memory_playbook_notes",
)


def _extract_top_level_yaml_keys(text: str) -> set[str]:
    return set(re.findall(r"^([a-z][a-z0-9_]*):", text, flags=re.MULTILINE))


def _extract_argument_spec_option_keys(text: str) -> set[str]:
    return set(re.findall(r"^      ([a-z][a-z0-9_]*):", text, flags=re.MULTILINE))


class VpsOpsGuardsRoleTests(unittest.TestCase):
    def setUp(self) -> None:
        self.defaults_text = (VPS_ROLE / "defaults" / "main.yml").read_text(encoding="utf-8")
        self.arg_specs_text = (VPS_ROLE / "meta" / "argument_specs.yml").read_text(encoding="utf-8")
        self.main_tasks_text = (VPS_ROLE / "tasks" / "main.yml").read_text(encoding="utf-8")
        self.ops_guards_text = (VPS_ROLE / "tasks" / "ops_guards.yml").read_text(encoding="utf-8")

    def test_defaults_and_argument_specs_are_in_sync_and_opt_in(self) -> None:
        default_keys = _extract_top_level_yaml_keys(self.defaults_text)
        spec_keys = _extract_argument_spec_option_keys(self.arg_specs_text)

        for var_name in NEW_OPS_GUARDS_VARS:
            self.assertIn(var_name, default_keys, f"Missing {var_name} in defaults/main.yml")
            self.assertIn(var_name, spec_keys, f"Missing {var_name} in meta/argument_specs.yml")

        missing_in_specs = sorted(default_keys - spec_keys)
        self.assertEqual(missing_in_specs, [], f"Undocumented defaults: {missing_in_specs}")

        for flag in (
            "vps_app_host_budget_watcher_enabled",
            "vps_app_host_quarantine_gate_enabled",
            "vps_app_host_openclaw_memory_enabled",
        ):
            self.assertRegex(
                self.defaults_text,
                re.compile(rf"^{flag}:\s*false\s*$", re.MULTILINE),
                f"{flag} must default to false",
            )

        if yaml is not None:
            defaults_doc: dict[str, Any] = yaml.safe_load(self.defaults_text)
            specs_doc: dict[str, Any] = yaml.safe_load(self.arg_specs_text)
            options = specs_doc["argument_specs"]["main"]["options"]
            self.assertEqual(sorted(set(defaults_doc) - set(options)), [])
            for flag in (
                "vps_app_host_budget_watcher_enabled",
                "vps_app_host_quarantine_gate_enabled",
                "vps_app_host_openclaw_memory_enabled",
            ):
                self.assertIs(defaults_doc[flag], False)
                self.assertEqual(options[flag]["type"], "bool")

    def test_canonical_ops02_and_ops03_scripts_exist(self) -> None:
        for script_name in ("budget-quota-watcher.py", "skill-supply-chain-quarantine.py"):
            path = AGENT_BOX_ROLE / "files" / script_name
            self.assertTrue(path.is_file(), f"Missing canonical script {path}")
            self.assertTrue(os.access(path, os.X_OK), f"Script {path} must be executable")
        self.assertIn("agent_box/files/budget-quota-watcher.py", self.defaults_text)
        self.assertIn("agent_box/files/skill-supply-chain-quarantine.py", self.defaults_text)

    def test_tasks_main_includes_ops_guards_only_when_opted_in(self) -> None:
        self.assertIn("ansible.builtin.include_tasks: ops_guards.yml", self.main_tasks_text)
        self.assertIn("vps_app_host_budget_watcher_enabled", self.main_tasks_text)
        self.assertIn("vps_app_host_quarantine_gate_enabled", self.main_tasks_text)
        self.assertIn("vps_app_host_openclaw_memory_enabled", self.main_tasks_text)

        if yaml is not None:
            tasks = yaml.safe_load(self.main_tasks_text)
            guard_includes = [t for t in tasks if t.get("ansible.builtin.include_tasks") == "ops_guards.yml"]
            self.assertEqual(len(guard_includes), 1)
            when_expr = str(guard_includes[0]["when"])
            self.assertIn("vps_app_host_budget_watcher_enabled", when_expr)
            self.assertIn("vps_app_host_quarantine_gate_enabled", when_expr)
            self.assertIn("vps_app_host_openclaw_memory_enabled", when_expr)

    def test_ops_guards_tasks_cover_ops02_ops03_and_ops06(self) -> None:
        self.assertIn("budget-quota-watcher.timer", self.ops_guards_text)
        self.assertIn("vps_app_host_quarantine_gate_path", self.ops_guards_text)
        self.assertIn("openclaw-memory.md.j2", self.ops_guards_text)
        self.assertIn('mode: "0600"', self.ops_guards_text)
        if yaml is not None:
            tasks = yaml.safe_load(self.ops_guards_text)
            self.assertGreaterEqual(len(tasks), 8)

    def test_templates_contain_required_directives_and_zero_d0013_leaks(self) -> None:
        service_tmpl = (VPS_ROLE / "templates" / "budget-quota-watcher.service.j2").read_text(encoding="utf-8")
        timer_tmpl = (VPS_ROLE / "templates" / "budget-quota-watcher.timer.j2").read_text(encoding="utf-8")
        memory_tmpl = (VPS_ROLE / "templates" / "openclaw-memory.md.j2").read_text(encoding="utf-8")

        for expected in (
            "Type=oneshot",
            "ProtectSystem=strict",
            "NoNewPrivileges=yes",
            "EnvironmentFile=-{{ vps_app_host_budget_watcher_env_file }}",
            "--openrouter-live",
            "--sentinel-file {{ vps_app_host_budget_watcher_sentinel_file }}",
            "--alert-webhook-url-env BUDGET_ALERT_WEBHOOK_URL",
        ):
            self.assertIn(expected, service_tmpl)

        self.assertIn("OnCalendar={{ vps_app_host_budget_watcher_schedule }}", timer_tmpl)
        self.assertIn("WantedBy=timers.target", timer_tmpl)

        for expected in (
            "/home/node/.openclaw/knowledge/agent-notebook",
            "STD-0006",
            "5 Live Inter-Agent Communication Paths",
            "memory-wiki",
            "enable_thinking=false",
            'reasoning.effort="none"',
            "[measured live]",
            "[not tested]",
        ):
            self.assertIn(expected, memory_tmpl)

        # D-0013 public repo hygiene: no private RFC1918/Tailscale IPs or secrets in defaults/templates.
        for path in (
            VPS_ROLE / "defaults" / "main.yml",
            VPS_ROLE / "meta" / "argument_specs.yml",
            VPS_ROLE / "tasks" / "ops_guards.yml",
            VPS_ROLE / "templates" / "openclaw-memory.md.j2",
            VPS_ROLE / "templates" / "budget-quota-watcher.service.j2",
            VPS_ROLE / "templates" / "budget-quota-watcher.timer.j2",
        ):
            text = path.read_text(encoding="utf-8")
            self.assertNotRegex(
                text,
                r"\b(?:10\.\d+\.\d+\.\d+|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d+\.\d+)\b",
                f"Private/Tailscale IP found in {path.name}",
            )
            self.assertNotRegex(
                text,
                r"sk-or-v1-|ghp_|github_pat_|BEGIN .*PRIVATE KEY|discord\.com/api/webhooks",
                f"Secret/webhook literal found in {path.name}",
            )
            self.assertNotIn(".ts.net", text, f"Tailnet FQDN found in {path.name}")
            self.assertNotRegex(
                text,
                r"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b",
                f"Hardcoded UUID found in {path.name}",
            )

    def test_jinja2_template_rendering_when_available(self) -> None:
        if jinja2 is None or yaml is None:
            return
        defaults: dict[str, Any] = yaml.safe_load(self.defaults_text)
        env = jinja2.Environment(
            loader=jinja2.FileSystemLoader(str(VPS_ROLE / "templates")),
            undefined=jinja2.StrictUndefined,
            keep_trailing_newline=True,
        )
        service = env.get_template("budget-quota-watcher.service.j2").render(**defaults)
        timer = env.get_template("budget-quota-watcher.timer.j2").render(**defaults)
        memory_default = env.get_template("openclaw-memory.md.j2").render(**defaults)

        self.assertIn("EnvironmentFile=-/etc/vps-apps/budget-watcher.env", service)
        self.assertIn("--openrouter-limit-usd 5.0", service)
        self.assertIn("--gcp-ultra-limit-usd 40.0", service)
        self.assertIn("--gcp-credit-limit-usd 340.0", service)
        self.assertIn("--colab-limit-minutes 1000.0", service)
        self.assertIn("OnCalendar=daily", timer)
        self.assertIn("*.example.test", memory_default)
        self.assertIn("192.0.2.10", memory_default)
        self.assertIn("198.51.100.10", memory_default)
        self.assertIn("203.0.113.10:443", memory_default)

        custom_vars = dict(defaults)
        custom_vars.update(
            {
                "vps_app_host_openclaw_memory_domain": "lab.example.invalid",
                "vps_app_host_openclaw_memory_notebook_repo": "team/vault-mirror",
                "vps_app_host_openclaw_memory_playbook_notes": [
                    "./agent-notebook/01-notes/01h-handbook/note-a.md",
                    "./agent-notebook/01-notes/01h-handbook/note-b.md",
                ],
            }
        )
        memory_custom = env.get_template("openclaw-memory.md.j2").render(**custom_vars)
        self.assertIn("*.lab.example.invalid", memory_custom)
        self.assertIn("matrix.lab.example.invalid", memory_custom)
        self.assertIn("team/vault-mirror", memory_custom)
        self.assertIn("note-a.md` and `./agent-notebook/01-notes/01h-handbook/note-b.md", memory_custom)
        self.assertIsNone(re.search(r"\{\{|\{%", memory_custom))


if __name__ == "__main__":
    unittest.main()
