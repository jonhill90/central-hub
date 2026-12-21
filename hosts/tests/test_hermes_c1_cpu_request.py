"""The c1 Hermes pilot pod and backup CronJob fit the worker's free CPU.

The c1 worker has about 3000m allocatable CPU and 2770m already requested
(92%), leaving about 230m free. The Hermes pilot Deployment requested 250m
and stayed Pending with "0/2 nodes are available: 1 Insufficient cpu", so
its request is lowered to 100m. The nightly backup CronJob in the same
values file requests 100m and is co-scheduled on the same node by
podAffinity, so the two together must stay within the ~230m worker headroom.
Requests are scheduling hints; limits (including the 2 CPU limit) stay the
same.
"""

from __future__ import annotations

import copy
import unittest
from pathlib import Path

import yaml

REPO_ROOT = Path(__file__).resolve().parents[2]
VALUES_C1 = REPO_ROOT / "hosts" / "kubernetes" / "home" / "c1" / "apps" / "hermes-agent" / "values-c1.yaml"
# The c1 worker is 92% CPU-reserved: about 230m of its ~3000m allocatable is free.
WORKER_HEADROOM_M = 230
POD_CPU_REQUEST_M = 100
BACKUP_CPU_REQUEST_M = 100


def parse_cpu_m(value):
    """Return a Kubernetes CPU quantity in millicores, or raise ValueError."""
    if isinstance(value, bool):
        raise ValueError(f"CPU quantity must not be a bool: {value!r}")
    if isinstance(value, (int, float)):
        return int(round(value * 1000))
    if not isinstance(value, str):
        raise ValueError(f"CPU quantity must be a string or number: {value!r}")
    text = value.strip()
    if text.endswith("m"):
        number = text[:-1]
        scale = 1
    else:
        number = text
        scale = 1000
    try:
        parsed = float(number)
    except ValueError as exc:
        raise ValueError(f"invalid CPU quantity: {value!r}") from exc
    if parsed < 0:
        raise ValueError(f"CPU quantity must not be negative: {value!r}")
    return int(round(parsed * scale))


def backup_cronjob(doc):
    """Return the one hermes-agent-sqlite-backup CronJob from values-c1.yaml."""
    for resource in doc.get("extraResources") or []:
        if not isinstance(resource, dict) or resource.get("kind") != "CronJob":
            continue
        if (resource.get("metadata") or {}).get("name") == "hermes-agent-sqlite-backup":
            return resource
    raise AssertionError("values-c1.yaml has no hermes-agent-sqlite-backup CronJob")


def cpu_requests_m(doc):
    """Return (pod request, backup CronJob request) in millicores."""
    pod = parse_cpu_m(((doc.get("resources") or {}).get("requests") or {}).get("cpu"))
    cronjob = backup_cronjob(doc)
    pod_spec = (((cronjob.get("spec") or {}).get("jobTemplate") or {}).get("spec") or {}).get("template") or {}
    containers = pod_spec.get("spec", {}).get("containers") or []
    if len(containers) != 1:
        raise AssertionError(f"backup CronJob should have one container, got {len(containers)}")
    backup = parse_cpu_m(((containers[0].get("resources") or {}).get("requests") or {}).get("cpu"))
    return pod, backup


def headroom_violation(doc):
    """Return an error when pod + backup CPU requests exceed the worker headroom."""
    pod, backup = cpu_requests_m(doc)
    total = pod + backup
    if total > WORKER_HEADROOM_M:
        return (
            f"c1 Hermes pod CPU request {pod}m + backup CronJob CPU request {backup}m = {total}m "
            f"exceeds the {WORKER_HEADROOM_M}m worker headroom (worker is 92% CPU-reserved)"
        )
    return None


class HermesC1CpuRequestTests(unittest.TestCase):
    def setUp(self):
        self.doc = yaml.safe_load(VALUES_C1.read_text(encoding="utf-8"))

    def test_pod_requests_100m_cpu_and_keeps_512mi_memory_and_limits(self):
        resources = self.doc["resources"]
        self.assertEqual(parse_cpu_m(resources["requests"]["cpu"]), POD_CPU_REQUEST_M)
        self.assertEqual(resources["requests"]["memory"], "512Mi")
        self.assertEqual(str(resources["limits"]["cpu"]), "2")
        self.assertEqual(resources["limits"]["memory"], "2Gi")
        pod, backup = cpu_requests_m(self.doc)
        self.assertEqual(pod, POD_CPU_REQUEST_M)
        self.assertEqual(backup, BACKUP_CPU_REQUEST_M)

    def test_pod_plus_backup_cpu_request_fits_230m_worker_headroom(self):
        violation = headroom_violation(self.doc)
        self.assertIsNone(violation, violation)
        pod, backup = cpu_requests_m(self.doc)
        self.assertLessEqual(
            pod + backup,
            WORKER_HEADROOM_M,
            "pod and co-scheduled backup CronJob CPU requests must fit the ~230m worker headroom",
        )

    def test_mutation_250m_pod_request_fails_the_headroom_guard(self):
        """The 250m request that stayed Pending on the c1 worker must not pass."""
        doc = copy.deepcopy(self.doc)
        doc["resources"]["requests"]["cpu"] = "250m"
        violation = headroom_violation(doc)
        self.assertIsNotNone(violation)
        self.assertIn("350m", violation)
        self.assertIn("230m", violation)
        self.assertIn("worker headroom", violation)


if __name__ == "__main__":
    unittest.main()
