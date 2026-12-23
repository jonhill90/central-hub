#!/usr/bin/env bash
# Test cases for check_docs.py and gen_index.py (D-0019). Each case copies one good record,
# breaks it one way, and expects the check to fail with a given message. Usage: test_check_docs.sh
set -u
here=$(cd "$(dirname "$0")/.." && pwd); pass=0; fail=0
good='---
id: D-0001
title: Test
status: proposed
date: 2026-10-23
decision-makers: [owner]
proposed-by: drafting-agent
waits-on: []
supersedes: []
superseded-by:
revisit-when: never
---
# Test
'
# Portable newline-safe edit helper (BSD sed treats \n in replacement as literal n).
replace_text() {
  python3 -c '
import sys
src, old, new = sys.argv[1], sys.argv[2], sys.argv[3]
data = sys.stdin.read()
if old:
    assert old in data, f"target not found: {old!r}"
    data = data.replace(old, new, 1)
sys.stdout.write(data)
' "$1" "$2" "$3"
}

case_() { # name, old text ("" = no edit), new text, expected error ("" = expect pass)
  d=$(mktemp -d); mkdir -p "$d/docs/decisions"
  printf '%s' "$good" | replace_text "$1" "$2" "$3" > "$d/docs/decisions/0001-test.md"
  printf '| D-0001 | [Test](0001-test.md) | proposed | — | 2026-10-23 |\n' > "$d/docs/decisions/README.md"
  out=$(python3 "$here/check_docs.py" "$d" 2>&1); rc=$?
  if { [ -z "$4" ] && [ $rc -eq 0 ]; } || { [ -n "$4" ] && [ $rc -ne 0 ] && grep -q -- "$4" <<<"$out"; }; then
    pass=$((pass+1)); echo "ok   $1"
  else fail=$((fail+1)); echo "FAIL $1"; echo "$out" | sed 's/^/     /'; fi
  rm -rf "$d"
}
case_ "good record passes"            '' '' ""
case_ "colon-space in a plain value"   'revisit-when: never' 'revisit-when: a, plus: b' "not valid YAML"
case_ "duplicate key"                  'status: proposed' $'status: proposed\nstatus: accepted' "not valid YAML"
case_ "yes is a string, not true"      'revisit-when: never' 'revisit-when: yes' ""
case_ "status word not allowed"        'status: proposed' 'status: approved' "status"
case_ "id does not match file name"    'id: D-0001' 'id: D-0002' "does not match file name"
case_ "date not YYYY-MM-DD"            'date: 2026-10-23' 'date: 23 Oct 2026' "date"
case_ "accepted without evidence"      'status: proposed' 'status: accepted' "accepted-evidence"
case_ "unknown field"                  'title: Test' $'title: Test\ncolour: blue' "Additional properties"
case_ "waits-on a missing record"      'waits-on: []' 'waits-on: [D-0099]' "has no record"
case_ "waits-on a backlog item"        'waits-on: []' 'waits-on: [TASK-0111]' ""
case_ "waits-on a malformed label"     'waits-on: []' 'waits-on: [TASK-111]' "waits-on"
case_ "owner's words quoted"           '# Test' $'# Test\nThe owner wrote: "do it".' "neutral third person"

modern_spec() { # number -> good SPEC-NNNN body
  local n=$1
  printf '%s' "---
id: SPEC-${n}
kind: spec
title: Test spec ${n}
status: proposed
created: 2026-12-23
updated: 2026-12-23
supersedes: []
superseded-by:
---

# Spec ${n}: Test spec ${n}

## Context

Why this change exists.

## Approach

How it works.

## Acceptance criteria

- [ ] Check passes (\`test_check_docs.sh\`).
"
}

spec_files_case() { # name, spec file names (space-separated), expected text ("" = expect pass), "noindex"
  d=$(mktemp -d); mkdir -p "$d/docs/specs" "$d/docs/decisions"
  : > "$d/docs/specs/README.md"
  for f in $2; do
    n=${f:0:4}
    if [[ "$n" =~ ^[0-9]{4}$ ]]; then
      modern_spec "$n" > "$d/docs/specs/$f"
    else
      modern_spec "0026" > "$d/docs/specs/$f"
    fi
    [ "${4:-}" = noindex ] || printf '| SPEC-%s | [Test](%s) | proposed | 2026-12-23 |\n' "$n" "$f" >> "$d/docs/specs/README.md"
  done
  out=$(python3 "$here/check_docs.py" "$d" 2>&1); rc=$?
  if { [ -z "$3" ] && [ $rc -eq 0 ]; } || { [ -n "$3" ] && [ $rc -ne 0 ] && grep -q -- "$3" <<<"$out"; }; then
    pass=$((pass+1)); echo "ok   $1"
  else fail=$((fail+1)); echo "FAIL $1"; echo "$out" | sed 's/^/     /'; fi
  rm -rf "$d"
}

spec_edit_case() { # name, filename, old text, new text, expected error ("" = expect pass)
  d=$(mktemp -d); mkdir -p "$d/docs/specs" "$d/docs/decisions"
  n=${2:0:4}
  modern_spec "$n" | replace_text "$1" "$3" "$4" > "$d/docs/specs/$2"
  printf '| SPEC-%s | [Test](%s) | proposed | 2026-12-23 |\n' "$n" "$2" > "$d/docs/specs/README.md"
  out=$(python3 "$here/check_docs.py" "$d" 2>&1); rc=$?
  if { [ -z "$5" ] && [ $rc -eq 0 ]; } || { [ -n "$5" ] && [ $rc -ne 0 ] && grep -q -- "$5" <<<"$out"; }; then
    pass=$((pass+1)); echo "ok   $1"
  else fail=$((fail+1)); echo "FAIL $1"; echo "$out" | sed 's/^/     /'; fi
  rm -rf "$d"
}

spec_files_case "numbered specs pass"          "0026-test.md 0027-other.md"  ""
spec_files_case "dated spec name"              "2026-12-test.md"             "name a spec NNNN-<slug>.md"
spec_files_case "spec number used twice"       "0026-test.md 0026-other.md"  "is also used by"
spec_files_case "spec missing from the index"  "0026-test.md"                "does not list 0026-test.md" noindex

spec_edit_case "spec: draft status allowed"         "0026-test.md" "status: proposed" "status: draft" ""
spec_edit_case "spec: done without heavy evidence"  "0026-test.md" "status: proposed" "status: done" ""
spec_edit_case "spec: id mismatch"                  "0026-test.md" "id: SPEC-0026" "id: SPEC-0099" "does not match file name SPEC-0026"
spec_edit_case "spec: wrong kind"                   "0026-test.md" "kind: spec" "kind: adr" "spec"
spec_edit_case "spec: legacy system field rejected" "0026-test.md" "kind: spec" $'kind: spec\nsystem: 8' "Additional properties"
spec_edit_case "spec: empty accepted-evidence rejected" "0026-test.md" "superseded-by:" $'superseded-by:\naccepted-evidence:' "accepted-evidence"
spec_edit_case "spec: superseded needs successor"   "0026-test.md" "status: proposed" "status: superseded" "superseded-by"
spec_edit_case "spec: updated earlier than created" "0026-test.md" "updated: 2026-12-23" "updated: 2026-12-01" "updated is earlier than created"
spec_edit_case "spec: invalid calendar date"        "0026-test.md" "updated: 2026-12-23" "updated: 2026-02-30" "not a real YYYY-MM-DD date"
spec_edit_case "spec: missing Context"              "0026-test.md" "## Context" "## Notes" 'needs a `## Context` section'
spec_edit_case "spec: missing Approach"             "0026-test.md" "## Approach" "## Notes" 'needs a `## Approach` section'
spec_edit_case "spec: new spec rejects What and why" "0026-test.md" $'## Context\n\nWhy this change exists.\n\n## Approach' '## What and why' 'needs a `## Context` section'
spec_edit_case "spec: legacy frozen spec passes"    "0001-legacy.md" $'## Context\n\nWhy this change exists.\n\n## Approach' '## What and why' ""
spec_edit_case "spec: missing Acceptance criteria"  "0026-test.md" "## Acceptance criteria" "## Verification" 'needs a `## Acceptance criteria` section'
spec_edit_case "spec: empty Acceptance criteria"    "0026-test.md" '- [ ] Check passes (`test_check_docs.sh`).' 'No checklist items here.' "empty acceptance criteria"
spec_edit_case "spec: bare checkbox rejected"       "0026-test.md" '- [ ] Check passes (`test_check_docs.sh`).' '- [ ]' "empty acceptance criteria"
spec_edit_case "spec: fenced list ignored"          "0026-test.md" '- [ ] Check passes (`test_check_docs.sh`).' $'```text\n- example only\n```' "empty acceptance criteria"
spec_edit_case "spec: nested shorter fence ignored" "0026-test.md" '- [ ] Check passes (`test_check_docs.sh`).' $'~~~~text\n~~~\n- example only\n~~~~' "empty acceptance criteria"
spec_edit_case "spec: mismatched fence ignored"     "0026-test.md" '- [ ] Check passes (`test_check_docs.sh`).' $'~~~\n```\n- example only\n~~~' "empty acceptance criteria"
spec_edit_case "spec: closing fence info ignored"   "0026-test.md" '- [ ] Check passes (`test_check_docs.sh`).' $'```\n``` info\n- example only\n```' "empty acceptance criteria"
spec_edit_case "spec: closing fence NBSP ignored"   "0026-test.md" '- [ ] Check passes (`test_check_docs.sh`).' $'```\n```\xc2\xa0\n- example only\n```' "empty acceptance criteria"

gen_case() { # name, old text, new text, expected error: gen_index.py --check must fail with it
  d=$(mktemp -d); mkdir -p "$d/docs/decisions" "$d/docs/standards" "$d/docs/specs"
  printf '%s' "$good" | replace_text "$1" "$2" "$3" > "$d/docs/decisions/0001-test.md"
  printf '| ID | Title | Status | Waits on | Date |\n|---|---|---|---|---|\n| D-0001 | [Test](0001-test.md) | proposed | — | 2026-10-23 |\n' > "$d/docs/decisions/README.md"
  printf '| ID | Title | Status | Scope | Owner system |\n|---|---|---|---|---|\n' > "$d/docs/standards/README.md"
  printf '| ID | Title | Status | Updated |\n|---|---|---|---|\n' > "$d/docs/specs/README.md"
  out=$(python3 "$here/gen_index.py" --check "$d" 2>&1); rc=$?
  if [ $rc -ne 0 ] && grep -q -- "$4" <<<"$out"; then pass=$((pass+1)); echo "ok   $1"
  else fail=$((fail+1)); echo "FAIL $1"; echo "$out" | sed 's/^/     /'; fi
  rm -rf "$d"
}
gen_case "index: block-style waits-on"  'waits-on: []' $'waits-on:\n  - D-0001'  "block value"
gen_case "index: '|' in a title"        'title: Test' 'title: Test | more'      "would break"
gen_case "index: stale table"           'status: proposed' 'status: rejected'   "differs from the front matter"

echo "$pass passed, $fail failed"; [ $fail -eq 0 ]
