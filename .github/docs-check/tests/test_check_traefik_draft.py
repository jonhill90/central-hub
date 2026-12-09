#!/usr/bin/env python3
"""Test cases for check_traefik_draft.py (spec 0018): this tree passes, and each broken copy of the page fails with its message.

Usage: python3 -I .github/docs-check/tests/test_check_traefik_draft.py   (needs ruamel.yaml, from requirements.txt)
"""
import importlib.util
import shutil
import tempfile
import unittest
from pathlib import Path

TOP = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("check_traefik_draft", TOP / ".github/docs-check/check_traefik_draft.py")
ctd = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ctd)


class TraefikDraft(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        for rel in (ctd.PAGE, ctd.CADDY):
            (self.root / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(TOP / rel, self.root / rel)

    def tearDown(self):
        self.tmp.cleanup()

    def edit(self, rel, old, new):
        path = self.root / rel
        text = path.read_text()
        self.assertIn(old, text)
        path.write_text(text.replace(old, new, 1))

    def fails(self, words):
        problems = ctd.check(self.root)
        self.assertTrue(any(words in p for p in problems), problems)

    def test_this_tree_passes(self):
        self.assertEqual(ctd.check(TOP), [])

    def test_v2_allow_list_name_fails(self):
        self.edit(ctd.PAGE, "      ipAllowList:", "      ipWhiteList:")
        self.fails("ipWhiteList is Traefik v2's name")

    def test_wider_range_fails(self):
        self.edit(ctd.PAGE, 'sourceRange: ["100.64.0.0/10"]', 'sourceRange: ["100.64.0.0/10", "0.0.0.0/0"]')
        self.fails("tailscale-only must be exactly ipAllowList")

    def test_forwarded_for_strategy_fails(self):
        self.edit(ctd.PAGE, 'sourceRange: ["100.64.0.0/10"]', 'sourceRange: ["100.64.0.0/10"]\n        ipStrategy: {depth: 1}')
        self.fails("tailscale-only must be exactly ipAllowList")

    def test_allow_list_not_first_fails(self):
        self.edit(ctd.PAGE, "middlewares: [tailscale-only, security-headers]\n      service: openclaw",
                  "middlewares: [security-headers, tailscale-only]\n      service: openclaw")
        self.fails("router openclaw must name tailscale-only first")

    def test_docker_provider_fails(self):
        self.edit(ctd.PAGE, "  file:\n    filename:", "  docker:\n    exposedByDefault: false\n  file:\n    filename:")
        self.fails("want file only (no Docker socket)")

    def test_port_80_fails(self):
        self.edit(ctd.PAGE, "  websecure:\n", '  web:\n    address: ":80"\n  websecure:\n')
        self.fails("no port 80")

    def test_dashboard_fails(self):
        self.edit(ctd.PAGE, "  dashboard: false", "  dashboard: true")
        self.fails("api.dashboard and api.insecure must both be false")

    def test_http_challenge_fails(self):
        self.edit(ctd.PAGE, "      dnsChallenge:", "      httpChallenge: {entryPoint: websecure}\n      dnsChallenge:")
        self.fails("DNS-01 only")

    def test_written_token_fails(self):
        self.edit(ctd.PAGE, "        provider: cloudflare", "        provider: cloudflare\n        apiToken: x")
        self.fails("a credential key")

    def test_literal_zone_fails(self):
        self.edit(ctd.PAGE, '{{ env "VPS_DOMAIN" }}`)\'', "example.org`)'")
        self.fails("the zone from the environment")

    def test_backend_drift_fails(self):
        self.edit(ctd.CADDY, "reverse_proxy paperclip-edge:3100", "reverse_proxy paperclip-edge:3200")
        self.fails("router paperclip reaches")

    def test_route_missing_fails(self):
        self.edit(ctd.CADDY, "@openclaw {", "@openclaw_gone {")
        self.edit(ctd.CADDY, "handle @openclaw {", "handle @newapp {")
        self.fails("routers")


if __name__ == "__main__":
    unittest.main()
