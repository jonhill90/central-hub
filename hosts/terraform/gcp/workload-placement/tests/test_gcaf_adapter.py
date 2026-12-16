"""Unit tests for the GCAF Assimilation Adapter (gcaf_adapter.py)."""

from __future__ import annotations

import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

from gcaf_adapter import (  # noqa: E402
    GCAFPolicyContract,
    WorkloadSpec,
    assimilate_workload,
    default_central_hub_catalog,
    evaluate_portfolio,
)


def test_rejects_sa_json_key_policy_violation() -> None:
    spec = WorkloadSpec(name="bad-key-job", kind="stateless_batch", requests_sa_json_key=True)
    decision = assimilate_workload(spec)
    assert not decision.approved
    assert not decision.gcaf_compliant
    assert decision.assigned_lane == "REJECT_GCAF_POLICY_VIOLATION"
    assert any("disableServiceAccountKeyCreation" in v for v in decision.policy_violations)


def test_rejects_non_us_region_policy_violation() -> None:
    spec = WorkloadSpec(name="eu-job", kind="stateless_batch", region="europe-west4")
    decision = assimilate_workload(spec)
    assert not decision.approved
    assert decision.assigned_lane == "REJECT_GCAF_POLICY_VIOLATION"
    assert any("resourceLocations" in v for v in decision.policy_violations)


def test_rejects_public_vm_ip_and_non_uniform_bucket() -> None:
    spec = WorkloadSpec(
        name="bad-vm",
        kind="ephemeral_vm",
        requests_public_vm_ip=True,
        requests_non_uniform_bucket=True,
    )
    decision = assimilate_workload(spec)
    assert not decision.approved
    assert len(decision.policy_violations) == 2


def test_rejects_missing_foss_exit_path() -> None:
    spec = WorkloadSpec(name="locked-in", kind="stateless_batch", foss_exit_path="   ")
    decision = assimilate_workload(spec)
    assert not decision.approved
    assert any("STD-0006" in v for v in decision.policy_violations)


def test_routes_private_gpu_workload_to_local_lab_gpu() -> None:
    spec = WorkloadSpec(
        name="abliterated-redteam",
        kind="private_local_llm",
        needs_gpu=True,
        needs_private_lab_data=True,
    )
    decision = assimilate_workload(spec)
    assert decision.approved
    assert decision.assigned_lane == "local_lab_gpu"
    assert decision.estimated_monthly_usd == 0.0


def test_routes_gpu_burst_to_colab_within_1000_min_quota() -> None:
    spec = WorkloadSpec(
        name="inspect-ai-l4-sweep",
        kind="gpu_eval_burst",
        needs_gpu=True,
        gpu_model="L4",
        monthly_active_hours=10.0,
    )
    decision = assimilate_workload(spec)
    assert decision.approved
    assert decision.assigned_lane == "colab_gpu_tpu_burst"
    assert decision.colab_minutes_allocated == 600
    assert decision.estimated_monthly_usd == 0.0


def test_rejects_gpu_burst_exceeding_colab_quota_when_gcp_a100_quota_zero() -> None:
    spec = WorkloadSpec(
        name="oversized-a100-sweep",
        kind="gpu_eval_burst",
        needs_gpu=True,
        gpu_model="A100",
        monthly_active_hours=25.0,  # 1,500 min > 1,000 min
    )
    decision = assimilate_workload(spec)
    assert not decision.approved
    assert decision.assigned_lane == "REJECT_QUOTA_OR_BUDGET"
    assert any("NVIDIA_A100_80GB_GPUS" in v for v in decision.quota_violations)


def test_enforces_live_zero_preemptible_cpus_quota() -> None:
    spec = WorkloadSpec(
        name="spot-staging",
        kind="ephemeral_vm",
        machine_type="e2-standard-2",
        provisioning_model="SPOT",
        monthly_active_hours=100.0,
    )
    # Default contract has quota_preemptible_cpus=0 matching live measurement.
    blocked = assimilate_workload(spec)
    assert not blocked.approved
    assert blocked.assigned_lane == "REJECT_QUOTA_CONSTRAINT"
    assert any("PREEMPTIBLE_CPUS" in v for v in blocked.quota_violations)

    # Once preemptible quota is raised, SPOT is approved cleanly at ~$2.34/mo.
    raised = assimilate_workload(spec, GCAFPolicyContract(quota_preemptible_cpus=8))
    assert raised.approved
    assert raised.assigned_lane == "gcp_almalinux_staging"
    assert raised.estimated_monthly_usd == 2.34


def test_default_central_hub_portfolio_fits_all_caps() -> None:
    report = evaluate_portfolio(default_central_hub_catalog())
    totals = report["portfolio_totals"]
    assert totals["approved_count"] == 5
    assert totals["rejected_count"] == 0
    assert totals["total_monthly_usd"] == 6.7
    assert totals["total_annual_usd"] == 80.4
    assert totals["total_colab_minutes"] == 720
    assert totals["fits_ultra_monthly_allowance"] is True
    assert totals["fits_credit_pool_guard"] is True
    assert totals["fits_colab_monthly_quota"] is True
