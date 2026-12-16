#!/usr/bin/env python3
"""Strict-FOSS GCAF Assimilation Adapter for Central Hub workload placement.

Maps candidate workloads onto the lowest-cost, GCAF-compliant execution lane across:
  1. local_lab_gpu ($0/mo local lab GPU inference / private security audits)
  2. colab_gpu_tpu_burst (1,000 min/mo Google Colab GPU/TPU L4/A100/T4/v5e1/v6e1 burst)
  3. gcp_cloud_run_job ($0 idle scale-to-zero Cloud Run v2 jobs inside $40/mo Ultra allowance)
  4. gcp_almalinux_staging (ephemeral zero-external-IP AlmaLinux 10 E2 runner inside $300/$340 credit guard)

Enforces all four live GCAF organization policies (iam.disableServiceAccountKeyCreation,
gcp.resourceLocations=in:us-locations, storage.uniformBucketLevelAccess, compute.vmExternalIpAccess)
plus live regional quota constraints (e.g., PREEMPTIBLE_CPUS=0, A100_80GB=0, E2_CPUS=24)
and STD-0006 strict-FOSS exit-path portability.
"""

from __future__ import annotations

from dataclasses import asdict, dataclass, field
import argparse
import json
from typing import Any


@dataclass(frozen=True)
class GCAFPolicyContract:
    """Live GCAF organization policy, quota, and budget contract."""

    disable_service_account_keys: bool = True
    allowed_region_prefix: str = "us-"
    uniform_bucket_level_access: bool = True
    deny_vm_external_ip: bool = True
    ultra_monthly_allowance_usd: float = 40.0
    credit_pool_usd: float = 340.0
    credit_pool_guard_usd: float = 300.0
    monthly_alert_budget_usd: float = 35.0
    colab_monthly_gpu_minutes: int = 1000
    # Regional us-central1 quota snapshot (defaults match live measured baseline).
    quota_e2_cpus: int = 24
    quota_preemptible_cpus: int = 0
    quota_l4_gpus: int = 1
    quota_a100_80gb_gpus: int = 0


@dataclass(frozen=True)
class WorkloadSpec:
    """Declarative candidate workload submitted to the GCAF assimilation adapter."""

    name: str
    kind: str  # "stateless_batch" | "gpu_eval_burst" | "ephemeral_vm" | "private_local_llm"
    region: str = "us-central1"
    vcpus: int = 1
    memory_gib: float = 1.0
    monthly_active_hours: float = 20.0
    needs_gpu: bool = False
    gpu_model: str | None = None  # "L4" | "A100" | "T4" | "TPU_V5E"
    needs_private_lab_data: bool = False
    requests_sa_json_key: bool = False
    requests_public_vm_ip: bool = False
    requests_non_uniform_bucket: bool = False
    provisioning_model: str = "STANDARD"  # "STANDARD" | "SPOT"
    machine_type: str = "e2-micro"
    foss_exit_path: str = "OCI container / AlmaLinux 10 / OpenTofu destroy"


@dataclass(frozen=True)
class PlacementDecision:
    """Deterministic GCAF assimilation decision with cost & policy verification."""

    workload_name: str
    approved: bool
    assigned_lane: str
    gcaf_compliant: bool
    policy_violations: list[str] = field(default_factory=list)
    quota_violations: list[str] = field(default_factory=list)
    estimated_monthly_usd: float = 0.0
    estimated_annual_usd: float = 0.0
    colab_minutes_allocated: int = 0
    fits_ultra_allowance: bool = True
    fits_credit_pool_guard: bool = True
    tofu_tfvars_patch: dict[str, Any] = field(default_factory=dict)
    rationale: str = ""
    exit_path: str = ""


E2_HOURLY_USD: dict[str, float] = {
    "e2-micro": 0.0084,
    "e2-small": 0.0168,
    "e2-medium": 0.0335,
    "e2-standard-2": 0.0670,
}

E2_VCPUS: dict[str, int] = {
    "e2-micro": 2,
    "e2-small": 2,
    "e2-medium": 2,
    "e2-standard-2": 2,
}


def assimilate_workload(
    spec: WorkloadSpec,
    contract: GCAFPolicyContract | None = None,
) -> PlacementDecision:
    """Validate GCAF policies, regional quotas, and budget caps, then assign a lane."""
    cfg = contract or GCAFPolicyContract()
    policy_violations: list[str] = []
    quota_violations: list[str] = []

    if cfg.disable_service_account_keys and spec.requests_sa_json_key:
        policy_violations.append(
            "Violates iam.disableServiceAccountKeyCreation: use keyless WIF or attached SA."
        )
    if not spec.region.startswith(cfg.allowed_region_prefix):
        policy_violations.append(
            f"Violates gcp.resourceLocations (in:us-locations): region '{spec.region}' is non-US."
        )
    if cfg.uniform_bucket_level_access and spec.requests_non_uniform_bucket:
        policy_violations.append(
            "Violates storage.uniformBucketLevelAccess: per-object ACLs are forbidden."
        )
    if cfg.deny_vm_external_ip and spec.requests_public_vm_ip:
        policy_violations.append(
            "Violates compute.vmExternalIpAccess (deny_all): VMs must use private networking/Tailscale."
        )
    if not spec.foss_exit_path.strip():
        policy_violations.append(
            "Violates STD-0006 rule 3: every workload requires a documented strict-FOSS exit path."
        )

    if policy_violations:
        return PlacementDecision(
            workload_name=spec.name,
            approved=False,
            assigned_lane="REJECT_GCAF_POLICY_VIOLATION",
            gcaf_compliant=False,
            policy_violations=policy_violations,
            rationale="Blocked by GCAF organization policy or STD-0006 exit-path invariant.",
            exit_path=spec.foss_exit_path,
        )

    # Lane 0: Private lab / uncensored local inference stays on local RTX 3060 ($0).
    if spec.kind == "private_local_llm" or (spec.needs_private_lab_data and spec.needs_gpu):
        return PlacementDecision(
            workload_name=spec.name,
            approved=True,
            assigned_lane="local_lab_gpu",
            gcaf_compliant=True,
            estimated_monthly_usd=0.0,
            estimated_annual_usd=0.0,
            fits_ultra_allowance=True,
            fits_credit_pool_guard=True,
            rationale="Private/uncensored GPU workload kept on local lab GPU ($0, zero cloud egress).",
            exit_path="Local llama.cpp + Apache-2.0 GGUF weights",
        )

    # Lane 1: GPU/TPU batch eval sweeps route to Google Colab 1,000 min/mo burst lane.
    if spec.needs_gpu or spec.kind == "gpu_eval_burst":
        needed_minutes = int(round(spec.monthly_active_hours * 60))
        if spec.gpu_model == "A100" and cfg.quota_a100_80gb_gpus <= 0 and needed_minutes > cfg.colab_monthly_gpu_minutes:
            quota_violations.append(
                "GCP NVIDIA_A100_80GB_GPUS quota is 0 and requested minutes exceed Colab 1,000 min/mo cap."
            )
            return PlacementDecision(
                workload_name=spec.name,
                approved=False,
                assigned_lane="REJECT_QUOTA_OR_BUDGET",
                gcaf_compliant=True,
                quota_violations=quota_violations,
                rationale="Exceeds Colab burst allowance and regional GCP A100 quota is 0.",
                exit_path=spec.foss_exit_path,
            )
        if needed_minutes <= cfg.colab_monthly_gpu_minutes:
            return PlacementDecision(
                workload_name=spec.name,
                approved=True,
                assigned_lane="colab_gpu_tpu_burst",
                gcaf_compliant=True,
                estimated_monthly_usd=0.0,
                estimated_annual_usd=0.0,
                colab_minutes_allocated=needed_minutes,
                fits_ultra_allowance=True,
                fits_credit_pool_guard=True,
                tofu_tfvars_patch={"colab_monthly_gpu_minutes": cfg.colab_monthly_gpu_minutes},
                rationale=(
                    f"Routed {needed_minutes} min/mo GPU/TPU burst to ephemeral `colab run` "
                    f"(auto-stops on exit) inside {cfg.colab_monthly_gpu_minutes} min/mo quota; $0 GCP burn."
                ),
                exit_path="Portable Python/vLLM/PyTorch script runnable on local GPU or any FOSS host",
            )
        quota_violations.append(
            f"Requested {needed_minutes} GPU min/mo exceeds Colab {cfg.colab_monthly_gpu_minutes} min/mo cap; "
            "refusing uncapped GCP GPU VM spend."
        )
        return PlacementDecision(
            workload_name=spec.name,
            approved=False,
            assigned_lane="REJECT_BUDGET_EXCEEDED",
            gcaf_compliant=True,
            quota_violations=quota_violations,
            fits_ultra_allowance=False,
            fits_credit_pool_guard=False,
            rationale="Split batch sweep to fit within 1,000 min/mo Colab allowance.",
            exit_path=spec.foss_exit_path,
        )

    # Lane 2: Stateless batch/CI/webhook jobs -> Scale-to-zero Cloud Run v2 Job ($0 idle).
    if spec.kind == "stateless_batch":
        billable_vcpu_hrs = max(0.0, (spec.vcpus * spec.monthly_active_hours) - 50.0)
        monthly_usd = round(billable_vcpu_hrs * 0.0954, 2)
        annual_usd = round(monthly_usd * 12.0, 2)
        fits_ultra = monthly_usd <= cfg.ultra_monthly_allowance_usd
        fits_pool = annual_usd <= cfg.credit_pool_guard_usd
        if not (fits_ultra and fits_pool):
            return PlacementDecision(
                workload_name=spec.name,
                approved=False,
                assigned_lane="REJECT_BUDGET_EXCEEDED",
                gcaf_compliant=True,
                estimated_monthly_usd=monthly_usd,
                estimated_annual_usd=annual_usd,
                fits_ultra_allowance=fits_ultra,
                fits_credit_pool_guard=fits_pool,
                rationale="Cloud Run v2 Job modeled spend exceeds Ultra or credit-pool guard.",
                exit_path=spec.foss_exit_path,
            )
        return PlacementDecision(
            workload_name=spec.name,
            approved=True,
            assigned_lane="gcp_cloud_run_job",
            gcaf_compliant=True,
            estimated_monthly_usd=monthly_usd,
            estimated_annual_usd=annual_usd,
            fits_ultra_allowance=True,
            fits_credit_pool_guard=True,
            tofu_tfvars_patch={
                "enable_cloud_run_worker": True,
                "cloud_run_monthly_vcpu_hours": round(spec.vcpus * spec.monthly_active_hours, 2),
                "primary_region": spec.region,
            },
            rationale="Scale-to-zero Cloud Run v2 Job ($0 idle) fits cleanly inside $40/mo Ultra allowance.",
            exit_path=spec.foss_exit_path,
        )

    # Lane 3: Ephemeral zero-external-IP AlmaLinux 10 staging VM (honors PREEMPTIBLE_CPUS=0!).
    if spec.kind == "ephemeral_vm":
        if spec.machine_type not in E2_HOURLY_USD:
            quota_violations.append(
                f"Unsupported machine_type '{spec.machine_type}'; use small E2 family ({sorted(E2_HOURLY_USD)})."
            )
        if spec.provisioning_model == "SPOT" and cfg.quota_preemptible_cpus < E2_VCPUS.get(spec.machine_type, 2):
            quota_violations.append(
                f"Regional PREEMPTIBLE_CPUS quota is {cfg.quota_preemptible_cpus}; "
                "use STANDARD provisioning (E2_CPUS quota available) or request preemptible quota first."
            )
        if E2_VCPUS.get(spec.machine_type, 2) > cfg.quota_e2_cpus:
            quota_violations.append(
                f"Requested vCPUs exceed regional E2_CPUS quota ({cfg.quota_e2_cpus})."
            )
        if quota_violations:
            return PlacementDecision(
                workload_name=spec.name,
                approved=False,
                assigned_lane="REJECT_QUOTA_CONSTRAINT",
                gcaf_compliant=True,
                quota_violations=quota_violations,
                rationale="Blocked by live regional GCP quota constraint.",
                exit_path=spec.foss_exit_path,
            )

        multiplier = 0.35 if spec.provisioning_model == "SPOT" else 1.0
        if spec.machine_type == "e2-micro" and spec.provisioning_model == "STANDARD" and spec.region == "us-central1":
            monthly_usd = 0.0
        else:
            monthly_usd = round(E2_HOURLY_USD[spec.machine_type] * multiplier * spec.monthly_active_hours, 2)
        annual_usd = round(monthly_usd * 12.0, 2)
        fits_ultra = monthly_usd <= cfg.ultra_monthly_allowance_usd
        fits_pool = annual_usd <= cfg.credit_pool_guard_usd
        if not (fits_ultra and fits_pool):
            return PlacementDecision(
                workload_name=spec.name,
                approved=False,
                assigned_lane="REJECT_BUDGET_EXCEEDED",
                gcaf_compliant=True,
                estimated_monthly_usd=monthly_usd,
                estimated_annual_usd=annual_usd,
                fits_ultra_allowance=fits_ultra,
                fits_credit_pool_guard=fits_pool,
                rationale="Staging VM modeled cost exceeds Ultra ($40/mo) or credit-pool ($300/$340) guard.",
                exit_path=spec.foss_exit_path,
            )
        return PlacementDecision(
            workload_name=spec.name,
            approved=True,
            assigned_lane="gcp_almalinux_staging",
            gcaf_compliant=True,
            estimated_monthly_usd=monthly_usd,
            estimated_annual_usd=annual_usd,
            fits_ultra_allowance=True,
            fits_credit_pool_guard=True,
            tofu_tfvars_patch={
                "enable_staging_vm": True,
                "staging_vm_machine_type": spec.machine_type,
                "staging_vm_provisioning_model": spec.provisioning_model,
                "staging_vm_monthly_hours": spec.monthly_active_hours,
                "primary_region": spec.region,
            },
            rationale="Zero-external-IP AlmaLinux 10 E2 runner fits regional E2_CPUS quota and budget caps.",
            exit_path=spec.foss_exit_path,
        )

    return PlacementDecision(
        workload_name=spec.name,
        approved=False,
        assigned_lane="REJECT_UNKNOWN_KIND",
        gcaf_compliant=True,
        rationale=f"Unsupported workload kind: {spec.kind}",
        exit_path=spec.foss_exit_path,
    )


def default_central_hub_catalog() -> list[WorkloadSpec]:
    """Canonical workload portfolio fitting inside $340 credits + $40/mo Ultra + 1,000 min/mo Colab."""
    return [
        WorkloadSpec(
            name="stateless-ci-eval-worker",
            kind="stateless_batch",
            region="us-central1",
            vcpus=1,
            memory_gib=1.0,
            monthly_active_hours=40.0,
            foss_exit_path="Standard OCI container runnable on Proxmox/VPS Docker Compose",
        ),
        WorkloadSpec(
            name="almalinux-ephemeral-staging",
            kind="ephemeral_vm",
            region="us-central1",
            machine_type="e2-standard-2",
            provisioning_model="STANDARD",
            monthly_active_hours=100.0,
            foss_exit_path="AlmaLinux 10 + Ansible vps_app_host + vps-backup restore + tofu destroy",
        ),
        WorkloadSpec(
            name="always-free-canary-probe",
            kind="ephemeral_vm",
            region="us-central1",
            machine_type="e2-micro",
            provisioning_model="STANDARD",
            monthly_active_hours=744.0,
            foss_exit_path="AlmaLinux 10 + OpenTofu destroy",
        ),
        WorkloadSpec(
            name="colab-gpu-batch-evals",
            kind="gpu_eval_burst",
            region="us-central1",
            needs_gpu=True,
            gpu_model="L4",
            monthly_active_hours=12.0,  # 720 min/mo <= 1,000 min/mo Colab burst quota
            foss_exit_path="Portable Python/vLLM/Inspect-AI scripts on local GPU or any Linux GPU",
        ),
        WorkloadSpec(
            name="private-redteam-abliterated",
            kind="private_local_llm",
            region="us-central1",
            needs_gpu=True,
            needs_private_lab_data=True,
            monthly_active_hours=40.0,
            foss_exit_path="Local llama.cpp + Apache-2.0 Huihui-Qwen3.5-9B-abliterated GGUF",
        ),
    ]


def evaluate_portfolio(
    workloads: list[WorkloadSpec],
    contract: GCAFPolicyContract | None = None,
) -> dict[str, Any]:
    """Evaluate a full workload portfolio and aggregate monthly/annual/Colab budgets."""
    cfg = contract or GCAFPolicyContract()
    decisions = [assimilate_workload(w, cfg) for w in workloads]
    total_monthly_usd = round(sum(d.estimated_monthly_usd for d in decisions if d.approved), 2)
    total_annual_usd = round(sum(d.estimated_annual_usd for d in decisions if d.approved), 2)
    total_colab_minutes = sum(d.colab_minutes_allocated for d in decisions if d.approved)
    return {
        "contract": asdict(cfg),
        "decisions": [asdict(d) for d in decisions],
        "portfolio_totals": {
            "approved_count": sum(1 for d in decisions if d.approved),
            "rejected_count": sum(1 for d in decisions if not d.approved),
            "total_monthly_usd": total_monthly_usd,
            "total_annual_usd": total_annual_usd,
            "total_colab_minutes": total_colab_minutes,
            "fits_ultra_monthly_allowance": total_monthly_usd <= cfg.ultra_monthly_allowance_usd,
            "fits_credit_pool_guard": total_annual_usd <= cfg.credit_pool_guard_usd,
            "fits_colab_monthly_quota": total_colab_minutes <= cfg.colab_monthly_gpu_minutes,
        },
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="GCAF Assimilation Adapter")
    parser.add_argument("--catalog-report", action="store_true", help="Print portfolio placement JSON")
    args = parser.parse_args()
    if args.catalog_report:
        print(json.dumps(evaluate_portfolio(default_central_hub_catalog()), indent=2))
        return 0
    parser.print_help()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
