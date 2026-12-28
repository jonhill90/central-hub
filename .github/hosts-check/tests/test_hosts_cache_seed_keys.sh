#!/usr/bin/env bash
# Regression test: every actions/cache entry in .github/workflows/hosts-cache-seed.yml
# must match an exact (path, key) pair in .github/workflows/hosts.yml and be pinned
# to a 40-char commit SHA.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../../.." && pwd)"
hosts_wf="$repo_root/.github/workflows/hosts.yml"
seed_wf="$repo_root/.github/workflows/hosts-cache-seed.yml"

python3 - "$hosts_wf" "$seed_wf" <<'PY'
import re
import sys
import yaml

hosts_path, seed_path = sys.argv[1], sys.argv[2]

def load_caches(path):
    with open(path, encoding="utf-8") as fh:
        doc = yaml.safe_load(fh)
    pairs = []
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
                pairs.append((job_name, c_path, c_key))
    return pairs

hosts_caches = {(p, k) for _, p, k in load_caches(hosts_path)}
seed_caches = load_caches(seed_path)

if not seed_caches:
    sys.exit("FAIL: no actions/cache steps found in hosts-cache-seed.yml")

for job_name, c_path, c_key in seed_caches:
    if (c_path, c_key) not in hosts_caches:
        sys.exit(
            f"FAIL: hosts-cache-seed.yml job {job_name} has cache drift!\n"
            f"  path={c_path!r}\n"
            f"  key={c_key!r}\n"
            f"  not found verbatim in hosts.yml"
        )

print(f"PASS: all {len(seed_caches)} hosts-cache-seed.yml cache (path, key) pairs match hosts.yml verbatim")
PY
