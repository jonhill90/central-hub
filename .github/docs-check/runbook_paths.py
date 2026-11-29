#!/usr/bin/env python3
"""Check 5 (warn only): a file under hosts/ that this PR changes, renames or deletes, and that a runbook
in docs/runbooks/ names by its full path, while the PR leaves that runbook unchanged.

CLAUDE.md: a change that alters how to run or rebuild something updates its runbook in the same PR.
The check catches only a path named in a runbook (a rename, a move, a delete or an edit of that file),
never changed behaviour, so it helps the reviewer and replaces nobody. It always exits 0.

Usage: runbook_paths.py [REPO_DIR] [BASE]   (BASE defaults to DOCS_BASE, then where HEAD left origin/main)
"""
import os, subprocess, sys

WATCH = "hosts/"
RUNBOOKS = "docs/runbooks"


def git(repo, *a):
    return subprocess.run(["git", "-C", repo, *a], capture_output=True, text=True, check=True).stdout


def changed(repo, base):
    """(paths under hosts/ the diff touches, with a rename's old path too; set of changed paths)."""
    out = git(repo, "diff", "--name-status", "-M", base, "HEAD").splitlines()
    touched, every = set(), set()
    for line in out:
        parts = line.split("\t")
        every.update(parts[1:])
        touched.update(p for p in parts[1:] if p.startswith(WATCH))
    return touched, every


def findings(repo, base):
    touched, every = changed(repo, base)
    rdir = os.path.join(repo, RUNBOOKS)
    texts = {}
    for name in sorted(os.listdir(rdir)) if os.path.isdir(rdir) else []:
        if name.endswith(".md"):
            with open(os.path.join(rdir, name), encoding="utf-8") as fh:
                texts[f"{RUNBOOKS}/{name}"] = fh.read()
    out = []
    for path in sorted(touched):
        for rb, text in texts.items():
            if path in text and rb not in every:
                out.append((path, rb))
    return out


def main(a):
    repo = a[0] if a else "."
    base = a[1] if len(a) > 1 else os.environ.get("DOCS_BASE") or git(repo, "merge-base", "origin/main", "HEAD").strip()
    rows = findings(repo, base)
    for path, rb in rows:
        print(f"::warning file={rb}::runbooks: {path} changed in this PR and {rb} names it, but the PR leaves that runbook unchanged")
    print(f"runbooks: {len(rows)} warning(s), warn only")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
