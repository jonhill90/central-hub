"""Offline unit tests for the billing-guard Cloud Function handler."""

import base64
import io
import json
import os
import sys
import unittest
import urllib.error
from contextlib import redirect_stdout
from decimal import Decimal
from pathlib import Path
from unittest import mock

FUNCTION_DIR = Path(__file__).resolve().parent.parent / "function"
sys.path.insert(0, str(FUNCTION_DIR))

import main as kill_switch  # noqa: E402


def _make_cloud_event(payload: object) -> object:
    raw = json.dumps(payload).encode("utf-8") if not isinstance(payload, bytes) else payload
    encoded = base64.b64encode(raw).decode("ascii")

    class _Event:
        data = {"message": {"data": encoded}}

    return _Event()


class _FakeResponse:
    def __init__(self, body: bytes, status: int = 200) -> None:
        self._body = body
        self.status = status

    def read(self) -> bytes:
        return self._body

    def __enter__(self) -> "_FakeResponse":
        return self

    def __exit__(self, *_args: object) -> None:
        return None


class KillSwitchTests(unittest.TestCase):
    def setUp(self) -> None:
        self._env_patch = mock.patch.dict(
            os.environ,
            {
                "TARGET_PROJECT_IDS": '["prj-example-ai-foundry", "prj-example-k8s"]',
                "ALLOWED_BUDGET_DISPLAY_NAMES": '["monthly-budget-35-usd", "credit-pool-budget-300-usd"]',
                "DRY_RUN": "true",
            },
            clear=True,
        )
        self._env_patch.start()

    def tearDown(self) -> None:
        self._env_patch.stop()

    def test_ignores_below_budget_alert(self) -> None:
        event = _make_cloud_event(
            {
                "budgetDisplayName": "monthly-budget-35-usd",
                "costAmount": 34.99,
                "budgetAmount": 35.0,
            }
        )
        with mock.patch("urllib.request.urlopen") as urlopen:
            result = kill_switch.handle_budget_alert(event)
        self.assertEqual(result, {"action": "ignored", "reason": "below_budget"})
        urlopen.assert_not_called()

    def test_exact_decimal_distinguishes_large_adjacent_integers(self) -> None:
        # 9007199254740992 vs 9007199254740993 collapse to the same IEEE-754 float64 value.
        event = _make_cloud_event(
            {
                "budgetDisplayName": "monthly-budget-35-usd",
                "costAmount": 9007199254740992,
                "budgetAmount": 9007199254740993,
            }
        )
        with mock.patch.dict(os.environ, {"DRY_RUN": "false"}), mock.patch(
            "urllib.request.urlopen"
        ) as urlopen:
            result = kill_switch.handle_budget_alert(event)
        self.assertEqual(result, {"action": "ignored", "reason": "below_budget"})
        urlopen.assert_not_called()

    def test_rejects_oversized_int_without_overflow_or_detach(self) -> None:
        event = _make_cloud_event(
            {
                "budgetDisplayName": "monthly-budget-35-usd",
                "costAmount": 10**400,
                "budgetAmount": 35,
            }
        )
        with mock.patch.dict(os.environ, {"DRY_RUN": "false"}), mock.patch(
            "urllib.request.urlopen"
        ) as urlopen:
            result = kill_switch.handle_budget_alert(event)
        self.assertEqual(result, {"action": "ignored", "reason": "invalid_amounts"})
        urlopen.assert_not_called()

    def test_rejects_nonstandard_json_constant_anywhere_in_payload(self) -> None:
        raw = b'{"budgetDisplayName": "monthly-budget-35-usd", "costAmount": 40, "budgetAmount": 35, "extra": NaN}'
        with mock.patch.dict(os.environ, {"DRY_RUN": "false"}), mock.patch(
            "urllib.request.urlopen"
        ) as urlopen:
            result = kill_switch.handle_budget_alert(_make_cloud_event(raw))
        self.assertEqual(result, {"action": "ignored", "reason": "malformed_payload"})
        urlopen.assert_not_called()

    def test_fails_closed_on_empty_or_malformed_allowlist_and_missing_budget_name(self) -> None:
        valid_event = _make_cloud_event(
            {
                "budgetDisplayName": "monthly-budget-35-usd",
                "costAmount": 40,
                "budgetAmount": 35,
            }
        )
        # Empty allowlist must fail closed in BOTH dry-run and live mode.
        for dry_run_val in ("true", "false"):
            for empty_val in ("", "[]"):
                with mock.patch.dict(
                    os.environ,
                    {"DRY_RUN": dry_run_val, "ALLOWED_BUDGET_DISPLAY_NAMES": empty_val},
                ), mock.patch("urllib.request.urlopen") as urlopen:
                    result = kill_switch.handle_budget_alert(valid_event)
                self.assertEqual(result, {"action": "ignored", "reason": "empty_budget_allowlist"})
                urlopen.assert_not_called()

        # Malformed or whitespace-padded allowlist must fail closed in BOTH dry-run and live mode.
        for dry_run_val in ("true", "false"):
            for bad_val in ("not-json", '{"a": 1}', "[123]", '[""]', '[" A "]'):
                with mock.patch.dict(
                    os.environ, {"DRY_RUN": dry_run_val, "ALLOWED_BUDGET_DISPLAY_NAMES": bad_val}
                ), mock.patch("urllib.request.urlopen") as urlopen:
                    result = kill_switch.handle_budget_alert(valid_event)
                self.assertEqual(result, {"action": "ignored", "reason": "invalid_budget_allowlist"})
                urlopen.assert_not_called()

        # Whitespace-padded allowlist entry [" A "] must NOT match budgetDisplayName "A".
        event_a = _make_cloud_event(
            {"budgetDisplayName": "A", "costAmount": 40, "budgetAmount": 35}
        )
        with mock.patch.dict(
            os.environ, {"DRY_RUN": "false", "ALLOWED_BUDGET_DISPLAY_NAMES": '[" A "]'}
        ), mock.patch("urllib.request.urlopen") as urlopen:
            result = kill_switch.handle_budget_alert(event_a)
        self.assertEqual(result, {"action": "ignored", "reason": "invalid_budget_allowlist"})
        urlopen.assert_not_called()

        # Missing or empty budgetDisplayName must fail closed.
        for bad_payload in (
            {"costAmount": 40, "budgetAmount": 35},
            {"budgetDisplayName": "", "costAmount": 40, "budgetAmount": 35},
            {"budgetDisplayName": 123, "costAmount": 40, "budgetAmount": 35},
        ):
            with mock.patch.dict(os.environ, {"DRY_RUN": "false"}), mock.patch(
                "urllib.request.urlopen"
            ) as urlopen:
                result = kill_switch.handle_budget_alert(_make_cloud_event(bad_payload))
            self.assertEqual(result, {"action": "ignored", "reason": "missing_budget_display_name"})
            urlopen.assert_not_called()

    def test_dry_run_logs_without_calling_billing_api(self) -> None:
        event = _make_cloud_event(
            {
                "budgetDisplayName": "monthly-budget-35-usd",
                "costAmount": 35.0,
                "budgetAmount": 35.0,
            }
        )
        buf = io.StringIO()
        with mock.patch("urllib.request.urlopen") as urlopen, redirect_stdout(buf):
            result = kill_switch.handle_budget_alert(event)
        self.assertEqual(
            result,
            {"action": "dry_run", "target_project_ids": ["prj-example-ai-foundry", "prj-example-k8s"]},
        )
        urlopen.assert_not_called()
        record = json.loads(buf.getvalue().strip())
        self.assertEqual(record["event"], "dry_run_would_detach_billing")

    def test_unset_or_invalid_dry_run_defaults_safely_to_dry_run(self) -> None:
        event = _make_cloud_event(
            {
                "budgetDisplayName": "monthly-budget-35-usd",
                "costAmount": 40.0,
                "budgetAmount": 35.0,
            }
        )
        for bad_val in ("", "maybe", "TRUE"):
            with mock.patch.dict(os.environ, {"DRY_RUN": bad_val}), mock.patch(
                "urllib.request.urlopen"
            ) as urlopen:
                result = kill_switch.handle_budget_alert(event)
            self.assertEqual(result["action"], "dry_run")
            urlopen.assert_not_called()

    def test_live_detach_updates_all_target_projects_and_never_logs_token(self) -> None:
        event = _make_cloud_event(
            {
                "budgetDisplayName": "credit-pool-budget-300-usd",
                "costAmount": 300.01,
                "budgetAmount": 300.0,
            }
        )
        secret_token = "ya29.example-ephemeral-token-never-log"
        requests_seen: list[tuple[str, str, bytes | None, dict[str, str]]] = []

        def fake_urlopen(req: urllib.request.Request, timeout: float = 0) -> _FakeResponse:
            del timeout
            requests_seen.append((req.get_method(), req.full_url, req.data, dict(req.header_items())))
            if "metadata.google.internal" in req.full_url:
                return _FakeResponse(json.dumps({"access_token": secret_token}).encode("utf-8"))
            return _FakeResponse(b'{"billingEnabled": false}')

        buf = io.StringIO()
        with mock.patch.dict(os.environ, {"DRY_RUN": "false"}), mock.patch(
            "urllib.request.urlopen", side_effect=fake_urlopen
        ), redirect_stdout(buf):
            result = kill_switch.handle_budget_alert(event)

        self.assertEqual(
            result,
            {"action": "detached", "target_project_ids": ["prj-example-ai-foundry", "prj-example-k8s"]},
        )
        self.assertEqual(len(requests_seen), 3)
        self.assertEqual(requests_seen[0][0], "GET")
        self.assertIn("metadata.google.internal", requests_seen[0][1])
        self.assertEqual(
            requests_seen[1][1],
            "https://cloudbilling.googleapis.com/v1/projects/prj-example-ai-foundry/billingInfo",
        )
        self.assertEqual(
            requests_seen[2][1],
            "https://cloudbilling.googleapis.com/v1/projects/prj-example-k8s/billingInfo",
        )
        for req_method, _url, body, headers in requests_seen[1:]:
            self.assertEqual(req_method, "PUT")
            self.assertEqual(json.loads(body.decode("utf-8")), {"billingAccountName": ""})
            self.assertEqual(headers["Authorization"], f"Bearer {secret_token}")
        self.assertNotIn(secret_token, buf.getvalue())

    def test_ignores_unlisted_budget_display_name(self) -> None:
        event = _make_cloud_event(
            {
                "budgetDisplayName": "some-other-budget",
                "costAmount": 999.0,
                "budgetAmount": 10.0,
            }
        )
        with mock.patch.dict(os.environ, {"DRY_RUN": "false"}), mock.patch(
            "urllib.request.urlopen"
        ) as urlopen:
            result = kill_switch.handle_budget_alert(event)
        self.assertEqual(result, {"action": "ignored", "reason": "budget_not_allowlisted"})
        urlopen.assert_not_called()

    def test_ignores_malformed_payloads(self) -> None:
        class _BadBase64:
            data = {"message": {"data": "%%%not-base64%%%"}}

        class _NonJson:
            data = {"message": {"data": base64.b64encode(b"not-json").decode("ascii")}}

        class _NonDictJson:
            data = {"message": {"data": base64.b64encode(b"[1, 2, 3]").decode("ascii")}}

        for bad_event in (None, {}, {"message": {}}, _BadBase64(), _NonJson(), _NonDictJson()):
            with mock.patch.dict(os.environ, {"DRY_RUN": "false"}), mock.patch(
                "urllib.request.urlopen"
            ) as urlopen:
                result = kill_switch.handle_budget_alert(bad_event)
            self.assertEqual(result, {"action": "ignored", "reason": "malformed_payload"})
            urlopen.assert_not_called()

    def test_ignores_invalid_or_nonfinite_amounts(self) -> None:
        bad_payloads = [
            {"budgetDisplayName": "monthly-budget-35-usd", "costAmount": True, "budgetAmount": 35.0},
            {"budgetDisplayName": "monthly-budget-35-usd", "costAmount": "35.0", "budgetAmount": 35.0},
            {"budgetDisplayName": "monthly-budget-35-usd", "costAmount": None, "budgetAmount": 35.0},
            {"budgetDisplayName": "monthly-budget-35-usd", "costAmount": 10.0, "budgetAmount": 0},
            {"budgetDisplayName": "monthly-budget-35-usd", "costAmount": -1.0, "budgetAmount": 35.0},
        ]
        for payload in bad_payloads:
            with mock.patch.dict(os.environ, {"DRY_RUN": "false"}), mock.patch(
                "urllib.request.urlopen"
            ) as urlopen:
                result = kill_switch.handle_budget_alert(_make_cloud_event(payload))
            self.assertEqual(result["action"], "ignored")
            urlopen.assert_not_called()

        self.assertIsNone(kill_switch._parse_bounded_decimal(Decimal("NaN")))
        self.assertIsNone(kill_switch._parse_bounded_decimal(Decimal("Infinity")))
        self.assertIsNone(kill_switch._parse_bounded_decimal(Decimal("-Infinity")))
        self.assertIsNone(kill_switch._parse_bounded_decimal(1.5))

    def test_partial_failure_continues_remaining_projects_and_raises(self) -> None:
        event = _make_cloud_event(
            {
                "budgetDisplayName": "monthly-budget-35-usd",
                "costAmount": 36.0,
                "budgetAmount": 35.0,
            }
        )
        attempted_urls: list[str] = []

        def fake_urlopen(req: urllib.request.Request, timeout: float = 0) -> _FakeResponse:
            del timeout
            attempted_urls.append(req.full_url)
            if "metadata.google.internal" in req.full_url:
                return _FakeResponse(json.dumps({"access_token": "tok"}).encode("utf-8"))
            if "prj-example-ai-foundry" in req.full_url:
                raise urllib.error.HTTPError(req.full_url, 500, "Server Error", {}, None)
            return _FakeResponse(b'{"billingEnabled": false}')

        with mock.patch.dict(os.environ, {"DRY_RUN": "false"}), mock.patch(
            "urllib.request.urlopen", side_effect=fake_urlopen
        ):
            with self.assertRaises(RuntimeError):
                kill_switch.handle_budget_alert(event)

        self.assertEqual(len(attempted_urls), 3)
        self.assertIn("prj-example-k8s", attempted_urls[2])

    def test_accepts_two_arg_gcf_v2_background_event_signature(self) -> None:
        raw = json.dumps(
            {
                "budgetDisplayName": "monthly-budget-35-usd",
                "costAmount": 35.0,
                "budgetAmount": 35.0,
            }
        ).encode("utf-8")
        encoded = base64.b64encode(raw).decode("ascii")
        buf = io.StringIO()
        with mock.patch("urllib.request.urlopen") as urlopen, redirect_stdout(buf):
            result = kill_switch.handle_budget_alert(
                {"data": encoded, "attributes": {"billingAccountId": "000000-000000-000000"}},
                object(),
            )
        self.assertEqual(
            result,
            {"action": "dry_run", "target_project_ids": ["prj-example-ai-foundry", "prj-example-k8s"]},
        )
        urlopen.assert_not_called()
        log_record = json.loads(buf.getvalue().strip())
        self.assertEqual(log_record["event"], "dry_run_would_detach_billing")

        # Nested {"data": {"data": "<base64>"}} shape also works; empty/non-str fail closed.
        with mock.patch("urllib.request.urlopen") as urlopen:
            nested = kill_switch.handle_budget_alert({"data": {"data": encoded}}, object())
            self.assertEqual(nested["action"], "dry_run")
            self.assertEqual(
                kill_switch.handle_budget_alert({"data": ""}, object()),
                {"action": "ignored", "reason": "malformed_payload"},
            )
            self.assertEqual(
                kill_switch.handle_budget_alert({"data": 123}, object()),
                {"action": "ignored", "reason": "malformed_payload"},
            )
            self.assertEqual(
                kill_switch.handle_budget_alert({"message": "bad", "data": encoded}, object()),
                {"action": "ignored", "reason": "malformed_payload"},
            )
            self.assertEqual(
                kill_switch.handle_budget_alert({"data": {"message": None, "data": encoded}}, object()),
                {"action": "ignored", "reason": "malformed_payload"},
            )
            urlopen.assert_not_called()


if __name__ == "__main__":
    unittest.main()
