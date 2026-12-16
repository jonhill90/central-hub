# `hosts/terraform/gcp/workload-placement`

Strict-FOSS Google Cloud workload placement and GCAF Assimilation Adapter layered on top of [hosts/terraform/gcp/foundation](../foundation/README.md).

```mermaid
flowchart LR
  W["Candidate Workload"] --> A["GCAF Assimilation Adapter<br/>(4 Org Policies + Live Quotas + Cost Caps)"]
  A -->|"Private / Uncensored GPU"| L0["Local Lab GPU<br/>$0/mo"]
  A -->|"GPU/TPU Evals <= 1,000 min/mo"| L1["Google Colab Burst<br/>L4/A100/T4/v5e1 ($0 GCP)"]
  A -->|"Stateless Batch / CI"| L2["Cloud Run v2 Job<br/>$0 idle (<= $40/mo Ultra)"]
  A -->|"Ephemeral Staging Runner"| L3["AlmaLinux 10 E2 VM<br/>Zero External IP (<= $300/$340 Pool)"]
  A -->|"Policy / Quota / Cap Violation"| R["REJECT"]
```

## Portfolio Fit Inside $340 Credit Pool + $40/mo Ultra + 1,000 min/mo Colab

| Workload | Lane | Monthly Est. | Annual Est. | Quota & Policy Notes |
| --- | --- | ---: | ---: | --- |
| Stateless CI/Eval Worker (`40 vCPU-hr/mo`) | Cloud Run v2 Job (`us-central1`) | `$0.00` | `$0.00` | Scale-to-zero; keyless SA; inside free tier |
| Eval Artifact Staging (`<5 GiB`, 30d TTL) | GCS Bucket (`us-central1`) | `$0.00` | `$0.00` | `uniform_bucket_level_access=true`, PAP enforced |
| Ephemeral Staging Runner (`100 hr/mo`) | AlmaLinux 10 `e2-standard-2` (`STANDARD`) | `$6.70` | `$80.40` | Zero external IP; honors live `PREEMPTIBLE_CPUS=0` / `E2_CPUS=24` |
| Always-Free Canary (`744 hr/mo`) | AlmaLinux 10 `e2-micro` (`STANDARD`) | `$0.00` | `$0.00` | Zero external IP; `us-central1` Always-Free eligible |
| Batch GPU/TPU Evals (`720 min/mo`) | Google Colab CLI (`colab run`) | `$0.00` | `$0.00` | Inside `1,000 min/mo` Colab burst; avoids GCP `A100=0` quota |
| **Total Portfolio** | **All 5 workloads** | **`$6.70/mo`** | **`$80.40/yr`** | **83% Ultra headroom (`$40/mo`), 73% credit-guard headroom (`$300/$340`)** |

## Validate Offline

```sh
cd hosts/terraform/gcp/workload-placement
tofu init -backend=false
tofu validate
tofu test
pytest tests/test_gcaf_adapter.py
python3 gcaf_adapter.py --catalog-report
```

## Exit Path (`STD-0006`)

All workloads run standard OCI containers or AlmaLinux 10 (`D-0049`). Leaving Google Cloud requires zero proprietary data migration: run containers on Proxmox/VPS Docker Compose (`D-0046`), keep artifacts in local storage, and run `tofu destroy`.
