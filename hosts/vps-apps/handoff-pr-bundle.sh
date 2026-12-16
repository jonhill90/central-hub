#!/usr/bin/env bash
set -euo pipefail

# Automated lab/operator handoff for VPS agent PR bundles (D-0046 rule 3).
# Pulls checksummed git bundle + format-patch + pr-manifest.json from the
# lab-blind VPS, verifies integrity and repo tests in an isolated local clone,
# and optionally pushes the branch and opens a GitHub PR via the operator's
# authenticated lab `gh` session.

VPS_HOST="${VPS_SSH_TARGET:-}"
PROJECTS_ROOT="${PROJECTS_ROOT:-$HOME/source/projects}"
NOTEBOOK_ROOT="${NOTEBOOK_ROOT:-$HOME/source/repos/Personal}"
MODE="verify"
AGENT=""
BUNDLE_ID=""
LIST_ONLY=0
STAGING_DIR=""
JSON_OUT=""
PR_DRAFT=0
PR_SPEC_LINE=""

usage() {
  cat <<'USAGE'
Usage:
  handoff-pr-bundle.sh --list [--agent <openclaw|hermes|all>] [--host <ssh-target>]
  handoff-pr-bundle.sh --agent <openclaw|hermes> --bundle <bundle-id> [options]

Options:
  --host <ssh-target>            SSH target for VPS host (or set VPS_SSH_TARGET)
  --agent <openclaw|hermes|all>  VPS agent name
  --bundle <bundle-id>           Bundle directory name under /home/<agent>/data/workspace/pr-bundles/
  --mode <verify|push-pr>        verify (default): pull, checksum, bundle/patch verify, run lab tests
                                 push-pr: also push branch to origin and open GitHub PR via gh
  --draft                        Open PR as draft when --mode push-pr is used
  --pr-spec-line <line>          Optional Spec / No spec line to include in the PR body
  --repo-root-projects <dir>     Local directory containing central-hub and central-hub-app
  --repo-root-notebook <dir>     Local directory containing agent-notebook
  --staging-dir <dir>            Optional staging directory (default: temporary directory cleaned up on exit)
  --json-out <file>              Write structured JSON execution report with exact command outputs
  -h, --help                     Show this help
USAGE
  exit 2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --host) VPS_HOST="${2:-}"; shift 2 ;;
    --agent) AGENT="${2:-}"; shift 2 ;;
    --bundle) BUNDLE_ID="${2:-}"; shift 2 ;;
    --mode) MODE="${2:-}"; shift 2 ;;
    --draft) PR_DRAFT=1; shift ;;
    --pr-spec-line) PR_SPEC_LINE="${2:-}"; shift 2 ;;
    --list) LIST_ONLY=1; shift ;;
    --repo-root-projects) PROJECTS_ROOT="${2:-}"; shift 2 ;;
    --repo-root-notebook) NOTEBOOK_ROOT="${2:-}"; shift 2 ;;
    --staging-dir) STAGING_DIR="${2:-}"; shift 2 ;;
    --json-out) JSON_OUT="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "Unknown argument: $1" >&2; usage ;;
  esac
done

if [[ -z "$VPS_HOST" ]]; then
  echo "Missing --host (or set VPS_SSH_TARGET)" >&2
  usage
fi

if [[ "$LIST_ONLY" -eq 1 ]]; then
  target_agents=("openclaw" "hermes")
  if [[ -n "$AGENT" && "$AGENT" != "all" ]]; then
    target_agents=("$AGENT")
  fi
  for a in "${target_agents[@]}"; do
    echo "=== $a ==="
    ssh -o BatchMode=yes -o ConnectTimeout=10 "$VPS_HOST" \
      "ls -1 /home/${a}/data/workspace/pr-bundles 2>/dev/null || true"
  done
  exit 0
fi

[[ "$AGENT" == "openclaw" || "$AGENT" == "hermes" ]] || { echo "Invalid --agent: $AGENT" >&2; usage; }
[[ -n "$BUNDLE_ID" ]] || { echo "Missing --bundle" >&2; usage; }
[[ "$MODE" == "verify" || "$MODE" == "push-pr" ]] || { echo "Invalid --mode: $MODE" >&2; usage; }

# Reject path traversal characters in bundle ID
if [[ ! "$BUNDLE_ID" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "Unsafe bundle ID: $BUNDLE_ID" >&2
  exit 1
fi

CLEANUP_STAGE=0
if [[ -z "$STAGING_DIR" ]]; then
  STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vps-pr-handoff.XXXXXX")"
  CLEANUP_STAGE=1
else
  mkdir -p "$STAGING_DIR"
fi

cleanup() {
  if [[ "$CLEANUP_STAGE" -eq 1 && -d "$STAGING_DIR" ]]; then
    rm -rf "$STAGING_DIR"
  fi
}
trap cleanup EXIT

python3 - "$VPS_HOST" "$AGENT" "$BUNDLE_ID" "$MODE" "$PR_DRAFT" "$PR_SPEC_LINE" "$PROJECTS_ROOT" "$NOTEBOOK_ROOT" "$STAGING_DIR" "$JSON_OUT" <<'PY'
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

(
    vps_host,
    agent,
    bundle_id,
    mode,
    pr_draft_str,
    pr_spec_line,
    projects_root,
    notebook_root,
    staging_dir_str,
    json_out,
) = sys.argv[1:11]
pr_draft = pr_draft_str == "1"
staging_dir = Path(staging_dir_str)

ALLOWED_REPOS = {
    "central-hub": Path(projects_root) / "central-hub",
    "central-hub-app": Path(projects_root) / "central-hub-app",
    "agent-notebook": Path(notebook_root) / "agent-notebook",
}

REPO_TEST_COMMANDS = {
    "central-hub": ["bash", ".github/spec-check/tests/test_spec_check.sh"],
    "central-hub-app": ["python3", "-m", "unittest", "discover", "-s", "scripts", "-p", "test_check_docs.py", "-v"],
    "agent-notebook": ["python3", "-m", "unittest", "99-meta/tools/note-ids/test_note_ids.py", "-v"],
}

steps = []
t0 = time.monotonic()

def sanitize_output(text: str) -> str:
    # Never leak tokens if any CLI prints a masked/unmasked token line
    lines = []
    for line in text.splitlines():
        if re.search(r"Token:|gho_|ghp_|github_pat_", line, re.IGNORECASE):
            lines.append("[REDACTED_TOKEN_LINE]")
        else:
            lines.append(line)
    return "\n".join(lines).strip()

def run_step(name: str, cmd: list[str], cwd: Path | None = None, check: bool = True) -> dict:
    start = time.monotonic()
    proc = subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    elapsed_ms = int((time.monotonic() - start) * 1000)
    output = sanitize_output(proc.stdout or "")
    rec = {
        "step": name,
        "command": " ".join(cmd),
        "cwd": str(cwd) if cwd else None,
        "exit_code": proc.returncode,
        "duration_ms": elapsed_ms,
        "output": output,
    }
    steps.append(rec)
    print(f"[{name}] exit={proc.returncode} ({elapsed_ms}ms)")
    if output:
        for line in output.splitlines()[:20]:
            print(f"  {line}")
    if check and proc.returncode != 0:
        raise RuntimeError(f"Step '{name}' failed (exit {proc.returncode}): {output}")
    return rec

remote_bundle_path = f"/home/{agent}/data/workspace/pr-bundles/{bundle_id}"
local_bundle_dir = staging_dir / bundle_id

# 1. Pull bundle from VPS
run_step(
    "scp_fetch_bundle",
    [
        "scp",
        "-r",
        "-o", "BatchMode=yes",
        "-o", "ConnectTimeout=10",
        f"{vps_host}:{remote_bundle_path}",
        str(staging_dir),
    ],
)

# 2. Load and validate pr-manifest.json
manifest_path = local_bundle_dir / "pr-manifest.json"
if not manifest_path.is_file():
    raise RuntimeError(f"Missing manifest: {manifest_path}")
manifest = json.loads(manifest_path.read_text())

repo = manifest.get("repo", "")
if repo not in ALLOWED_REPOS:
    raise RuntimeError(f"Unsupported repo in manifest: {repo!r}")
if manifest.get("agent") != agent:
    raise RuntimeError(f"Manifest agent {manifest.get('agent')!r} != expected {agent!r}")
if manifest.get("bundle_id") != bundle_id:
    raise RuntimeError(f"Manifest bundle_id {manifest.get('bundle_id')!r} != expected {bundle_id!r}")
head_branch = manifest.get("head_branch", "")
if not head_branch or head_branch in ("main", "HEAD"):
    raise RuntimeError(f"Invalid head_branch in manifest: {head_branch!r}")
base_sha = manifest["base_sha"]
head_sha = manifest["head_sha"]
pr_title = manifest["pr_title"]

# 3. Verify SHA256SUMS
sha_rec = run_step("sha256_verify", ["shasum", "-a", "256", "-c", "SHA256SUMS"], cwd=local_bundle_dir)
manifest_checksums = manifest.get("artifacts", {}).get("checksums", {})
for fname, expected_digest in manifest_checksums.items():
    actual = subprocess.check_output(["shasum", "-a", "256", fname], cwd=str(local_bundle_dir), text=True).split()[0]
    if actual != expected_digest:
        raise RuntimeError(f"Manifest checksum mismatch for {fname}: {actual} != {expected_digest}")

# 4. Clone local repo into isolated staging copy
local_repo = ALLOWED_REPOS[repo]
if not (local_repo / ".git").is_dir():
    raise RuntimeError(f"Local repo missing: {local_repo}")
tmp_repo = staging_dir / f"repo-{repo}"
run_step("clone_isolated_repo", ["git", "clone", "--quiet", "--shared", str(local_repo), str(tmp_repo)])
origin_url = subprocess.check_output(["git", "-C", str(local_repo), "remote", "get-url", "origin"], text=True).strip()
run_step("set_origin_url", ["git", "-C", str(tmp_repo), "remote", "set-url", "origin", origin_url])

bundle_file = local_bundle_dir / f"{repo}.bundle"
patch_file = local_bundle_dir / f"{repo}.patch"

# 5. Verify git bundle
run_step("git_bundle_verify", ["git", "-C", str(tmp_repo), "bundle", "verify", str(bundle_file)])

# 6. Fetch branch from bundle and verify SHAs
run_step(
    "git_bundle_fetch",
    ["git", "-C", str(tmp_repo), "fetch", str(bundle_file), f"refs/heads/{head_branch}:refs/heads/{head_branch}"],
)
fetched_sha = subprocess.check_output(
    ["git", "-C", str(tmp_repo), "rev-parse", f"refs/heads/{head_branch}"], text=True
).strip()
if fetched_sha != head_sha:
    raise RuntimeError(f"Fetched head SHA {fetched_sha} != manifest head_sha {head_sha}")
merge_base = subprocess.check_output(
    ["git", "-C", str(tmp_repo), "merge-base", "main", f"refs/heads/{head_branch}"], text=True
).strip()
if merge_base != base_sha:
    raise RuntimeError(f"Merge-base {merge_base} != manifest base_sha {base_sha}")

# 7. Verify format-patch applies cleanly onto base_sha
run_step("git_checkout_base", ["git", "-C", str(tmp_repo), "checkout", "--quiet", "--detach", base_sha])
run_step("git_apply_check", ["git", "-C", str(tmp_repo), "apply", "--check", "--verbose", str(patch_file)])

# 8. Re-run real repo test suite on fetched branch in isolated lab checkout
run_step("git_checkout_head", ["git", "-C", str(tmp_repo), "checkout", "--quiet", head_branch])
run_step("lab_repo_tests", REPO_TEST_COMMANDS[repo], cwd=tmp_repo)

# 9. PR handoff (verify auth + command preview, or push + gh pr create)
pr_url = None
gh_auth_rec = run_step("gh_auth_status", ["gh", "auth", "status"], check=False)

pr_body = (
    f"Automated VPS agent PR bundle handoff (`D-0046` lab-blind boundary).\n\n"
    f"- **Agent:** `{agent}`\n"
    f"- **Bundle ID:** `{bundle_id}`\n"
    f"- **Base SHA:** `{base_sha}`\n"
    f"- **Head SHA:** `{head_sha}`\n"
    f"- **Files changed:** {', '.join(f'`{f}`' for f in manifest.get('files_changed', []))}\n"
    f"- **VPS test summary:** `{manifest.get('test_summary', '')}`\n"
    f"- **Lab verification:** SHA256SUMS + `git bundle verify` + `git apply --check` + lab repo tests passed.\n"
)
if pr_spec_line:
    pr_body += f"\n## Spec\n\n{pr_spec_line}\n"

pr_cmd = [
    "gh", "pr", "create",
    "--repo", f"jonhill90/{repo}",
    "--base", "main",
    "--head", head_branch,
    "--title", pr_title,
]
if pr_draft:
    pr_cmd.append("--draft")

if mode == "push-pr":
    if gh_auth_rec["exit_code"] != 0:
        raise RuntimeError("gh auth status failed; cannot execute --mode push-pr")
    run_step("git_push_branch", ["git", "-C", str(tmp_repo), "push", "-u", "origin", head_branch])
    pr_rec = run_step("gh_pr_create", pr_cmd + ["--body", pr_body], cwd=tmp_repo)
    pr_url = pr_rec["output"].splitlines()[-1].strip() if pr_rec["output"] else None

report = {
    "handoff_script": "hosts/vps-apps/handoff-pr-bundle.sh",
    "executed_at_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "mode": mode,
    "vps_host": vps_host,
    "agent": agent,
    "repo": repo,
    "bundle_id": bundle_id,
    "remote_bundle_path": remote_bundle_path,
    "head_branch": head_branch,
    "base_sha": base_sha,
    "head_sha": head_sha,
    "fetched_sha_matched": fetched_sha == head_sha,
    "merge_base_matched": merge_base == base_sha,
    "manifest": manifest,
    "pr_url": pr_url,
    "pr_command_preview": f"git push -u origin {head_branch} && " + " ".join(pr_cmd),
    "total_duration_ms": int((time.monotonic() - t0) * 1000),
    "status": "PASS",
    "steps": steps,
}

if json_out:
    Path(json_out).parent.mkdir(parents=True, exist_ok=True)
    Path(json_out).write_text(json.dumps(report, indent=2) + "\n")

print(f"HANDOFF_STATUS=PASS agent={agent} repo={repo} bundle_id={bundle_id} head_sha={head_sha}")
PY
