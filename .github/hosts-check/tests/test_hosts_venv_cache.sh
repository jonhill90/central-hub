#!/usr/bin/env bash
# Regression test: every job in .github/workflows/hosts.yml that installs
# .github/hosts-check/requirements.txt must cache ${{ runner.temp }}/venv with
# actions/cache pinned to a full commit SHA and keyed on
# hashFiles('.github/hosts-check/requirements.txt'), guard the install step on
# cache-hit != 'true', and always append $RUNNER_TEMP/venv/bin to $GITHUB_PATH.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../../.." && pwd)"
workflow="$repo_root/.github/workflows/hosts.yml"

python3 - "$workflow" <<'PY'
import re
import sys
import yaml

path = sys.argv[1]
with open(path, encoding="utf-8") as fh:
    doc = yaml.safe_load(fh)

jobs = doc.get("jobs", {})
if not jobs:
    sys.exit("FAIL: no jobs found in workflow")

sha_pin = re.compile(r"^actions/cache@[0-9a-f]{40}$")
checked = 0

for job_name, job in jobs.items():
    steps = job.get("steps") or []
    install_indices = [
        i for i, s in enumerate(steps)
        if ".github/hosts-check/requirements.txt" in (s.get("run") or "")
        and "pip" in (s.get("run") or "")
    ]
    if not install_indices:
        continue

    checked += 1
    if len(install_indices) != 1:
        sys.exit(f"FAIL: job {job_name} has {len(install_indices)} pip install steps")

    idx = install_indices[0]
    install_step = steps[idx]

    # Must be preceded by an actions/cache step keyed on requirements.txt
    cache_step = None
    for prev in reversed(steps[:idx]):
        uses = prev.get("uses") or ""
        if uses.startswith("actions/cache@"):
            cache_step = prev
            break
    if cache_step is None:
        sys.exit(f"FAIL: job {job_name} runs pip install without a preceding actions/cache step")

    uses = cache_step.get("uses", "")
    if not sha_pin.match(uses):
        sys.exit(f"FAIL: job {job_name} actions/cache is not pinned to a 40-char SHA: {uses}")

    cache_id = cache_step.get("id")
    if not cache_id:
        sys.exit(f"FAIL: job {job_name} actions/cache step is missing an id")

    with_block = cache_step.get("with") or {}
    cache_key = str(with_block.get("key") or "")
    if "hashFiles('.github/hosts-check/requirements.txt')" not in cache_key:
        sys.exit(f"FAIL: job {job_name} cache key does not hash requirements.txt: {cache_key}")

    cache_path = str(with_block.get("path") or "")
    if cache_path != "${{ runner.temp }}/venv":
        sys.exit(f"FAIL: job {job_name} cache path is not ${{{{ runner.temp }}}}/venv: {cache_path}")

    expected_if = f"steps.{cache_id}.outputs.cache-hit != 'true'"
    if (install_step.get("if") or "").strip() != expected_if:
        sys.exit(
            f"FAIL: job {job_name} install step must be guarded by `if: {expected_if}` "
            f"(got {install_step.get('if')!r})"
        )

    # Ensure $RUNNER_TEMP/venv/bin is added to $GITHUB_PATH in an unguarded step
    has_path_step = any(
        "$RUNNER_TEMP/venv/bin" in (s.get("run") or "")
        and "$GITHUB_PATH" in (s.get("run") or "")
        and not s.get("if")
        for s in steps[idx + 1 :]
    )
    if not has_path_step:
        sys.exit(
            f"FAIL: job {job_name} must unguardedly append $RUNNER_TEMP/venv/bin to $GITHUB_PATH after install"
        )

if checked == 0:
    sys.exit("FAIL: no jobs matched requirements.txt pip install")

print(f"PASS: all {checked} hosts.yml jobs cache ${{{{ runner.temp }}}}/venv keyed on requirements.txt")
PY
