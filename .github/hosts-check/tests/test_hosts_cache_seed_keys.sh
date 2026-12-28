#!/usr/bin/env bash
# Regression test: every actions/cache entry in .github/workflows/hosts-cache-seed.yml
# must match its exact target job's (path, key) pair in .github/workflows/hosts.yml
# and be pinned to a 40-char commit SHA.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../../.." && pwd)"
hosts_wf="$repo_root/.github/workflows/hosts.yml"
seed_wf="$repo_root/.github/workflows/hosts-cache-seed.yml"

python3 - "$hosts_wf" "$seed_wf" <<'PY'
import re
import sys
import yaml

hosts_path, seed_path = sys.argv[1], sys.argv[2]

def load_caches_by_job(path):
    with open(path, encoding="utf-8") as fh:
        doc = yaml.safe_load(fh)
    by_job = {}
    sha_pin = re.compile(r"^actions/cache@[0-9a-f]{40}$")
    for job_name, job in (doc.get("jobs") or {}).items():
        for step in (job.get("steps") or []):
            uses = step.get("uses") or ""
            if uses.startswith("actions/cache@"):
                if not sha_pin.match(uses):
                    sys.exit(f"FAIL: {path} job {job_name} actions/cache not SHA-pinned: {uses}")
                with_block = step.get("with") or {}
                c_path = str(with_block.get("path") or "")
                c_key = str(with_block.get("key") or "")
                by_job.setdefault(job_name, []).append((c_path, c_key))
    return by_job

hosts_by_job = load_caches_by_job(hosts_path)
seed_by_job = load_caches_by_job(seed_path)

expected = [
    ("seed-python-venv", [("ansible-shard", "${{ runner.temp }}/venv"), ("manifests-shard", "${{ runner.temp }}/venv")]),
    ("seed-k8s-tools", [("manifests-shard", "${{ runner.temp }}/bin")]),
    ("seed-ansible-collections", [("ansible-shard", "hosts/ansible/collections")]),
]

if set(seed_by_job.keys()) != {name for name, _ in expected}:
    sys.exit(f"FAIL: unexpected seed jobs in hosts-cache-seed.yml: {sorted(seed_by_job.keys())}")

for seed_job, targets in expected:
    seed_entries = seed_by_job.get(seed_job, [])
    if len(seed_entries) != 1:
        sys.exit(f"FAIL: {seed_job} must have exactly 1 actions/cache step, found {len(seed_entries)}")
    seed_pair = seed_entries[0]
    for target_job, target_path in targets:
        matches = [pair for pair in hosts_by_job.get(target_job, []) if pair[0] == target_path]
        if len(matches) != 1:
            sys.exit(
                f"FAIL: hosts.yml job {target_job} must have exactly 1 cache for path {target_path!r}, "
                f"found {len(matches)}"
            )
        if seed_pair != matches[0]:
            sys.exit(
                f"FAIL: cache drift for {seed_job} vs {target_job}!\n"
                f"  seed:   {seed_pair!r}\n"
                f"  target: {matches[0]!r}"
            )

print(f"PASS: all {len(expected)} hosts-cache-seed.yml jobs match their exact hosts.yml target job (path, key) pairs")
PY
