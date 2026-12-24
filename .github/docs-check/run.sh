#!/usr/bin/env bash
# Run the docs checks (D-0019 rule 1). CI runs the same commands.
# Usage: .github/docs-check/run.sh [front-matter|links|markdown|words|runbooks|figures|guards|all]   (default: all)
# Needs: python3 with requirements.txt installed; lychee 0.24.2 on PATH, or LYCHEE=/path/to/lychee;
# for markdown, `npm ci --prefix .github/docs-check`; for words, Vale 3.25.1 on PATH, or VALE=/path/to/vale.
# DOCS_BASE is the commit to compare with (default: where this branch left origin/main).
set -euo pipefail
cd "$(dirname "$0")/../.."
here=.github/docs-check

front_matter() {
  python3 "$here/check_docs.py" .
  # The decisions index, standards register and specs index match the front matter (D-0001 "Index", D-0007 rule 3).
  python3 "$here/gen_index.py" --check .
  python3 -I "$here/tests/test_gen_index.py"
  # The home VLAN file in hosts/ matches STD-0002's Home VLANs table (STD-0002 "Copy in code").
  python3 "$here/check_vlans.py" .
  bash "$here/tests/test_check_docs.sh"
  # The Traefik configuration on the VPS proxy comparison keeps the Caddy layout's rules and routes (spec 0018).
  python3 "$here/check_traefik_draft.py" .
  python3 "$here/tests/test_check_traefik_draft.py"
}

links() {
  # Links inside the repo only, with #anchors. Outside links are a weekly report, never a gate.
  "${LYCHEE:-lychee}" --offline --include-fragments --no-progress './**/*.md'
}

changed_md() {
  # Markdown files this branch adds or changes, compared with DOCS_BASE.
  local base=${DOCS_BASE:-$(git merge-base origin/main HEAD)}
  git diff --name-only --diff-filter=ACMR "$base" HEAD -- '*.md' | sort -u
}

style_md() {
  # Check 3 (Markdown style): changed files, except edits to existing records,
  # which are linted only in the PR that adds them (D-0019 rule 3).
  local base=${DOCS_BASE:-$(git merge-base origin/main HEAD)}
  { git diff --name-only --diff-filter=ACMR "$base" HEAD -- '*.md' ':!docs/decisions/0*'
    # A moved record counts as moved, not added: diff all of docs/ so git pairs the rename.
    git diff --name-only --diff-filter=A -M "$base" HEAD -- docs | grep -E '^docs/decisions/0[^/]*\.md$' || true; } | sort -u
}

markdown() {
  local files
  files=$(style_md)
  if [ -z "$files" ]; then echo "markdown: no Markdown files changed"; return 0; fi
  # shellcheck disable=SC2086
  "$here/node_modules/.bin/markdownlint-cli2" --config "$here/markdownlint.jsonc" $files
}

words() {
  local vale=${VALE:-vale}
  # The generated Vale files match the glossary (D-0019 rule 5).
  python3 "$here/gen_vale_terms.py" .
  if [ -n "$(git status --porcelain -- .github/vale)" ]; then
    git status --porcelain -- .github/vale
    echo "words: .github/vale differs from docs/glossary.md; run $here/gen_vale_terms.py and commit the result" >&2
    return 1
  fi
  # Report only: every rule on every document. Findings never fail the run.
  "$vale" --config .github/vale/vale.ini --no-exit --output line docs AGENTS.md README.md SECURITY.md
  # Gate: the owner-quote and owner-name rules (D-0016 rule 5) on every changed Markdown file,
  # edited decision records included, except the approval template.
  local files
  files=$(changed_md | grep -v -x 'docs/specs/README.md' || true)
  if [ -z "$files" ]; then echo "words: no Markdown files changed"; return 0; fi
  # shellcheck disable=SC2086
  "$vale" --config .github/vale/vale.ini --output line --filter='.Name in ["CentralHub.OwnerWords", "CentralHub.OwnerName"]' $files
}

runbooks() {
  # Check 5, warn only: a hosts/ file this branch changes that a runbook names while the runbook stays unchanged.
  python3 "$here/runbook_paths.py" . "${DOCS_BASE:-$(git merge-base origin/main HEAD)}"
  bash "$here/tests/test_runbook_paths.sh"
}

guards() {
  # Retired-ID citations, stale counts, file names that disagree with titles, and owner decisions with no record (spec 0017).
  python3 -I "$here/check_adr_guards.py" .
  python3 -I "$here/tests/test_check_adr_guards.py"
  # Repository organization, progressive disclosure, and standards-authoring compliance (STD-0008, STD-0009).
  python3 -I "$here/check_repo_standard.py" .
  python3 -I "$here/tests/test_check_repo_standard.py"
  # Living-docs freshness and verification-date checks.
  python3 -I "$here/check_doc_freshness.py" .
  python3 -I "$here/tests/test_check_doc_freshness.py"
}

figures() {
  # The drawings in docs/reference/images/ match the lists in build.py, which draws them.
  python3 -I docs/reference/images/build.py --check
}

case "${1:-all}" in
  front-matter) front_matter ;;
  links) links ;;
  markdown) markdown ;;
  words) words ;;
  runbooks) runbooks ;;
  figures) figures ;;
  guards) guards ;;
  all) front_matter; links; markdown; words; runbooks; figures; guards ;;
  *) echo "usage: $0 [front-matter|links|markdown|words|runbooks|figures|guards|all]" >&2; exit 2 ;;
esac
