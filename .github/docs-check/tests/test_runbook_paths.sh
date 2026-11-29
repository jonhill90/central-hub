#!/usr/bin/env bash
# Test cases for runbook_paths.py (check 5, warn only). Each case builds a tiny repo, changes it one way,
# and expects a given number of warnings and exit code 0. Usage: test_runbook_paths.sh
set -u
here=$(cd "$(dirname "$0")/.." && pwd); pass=0; fail=0
repo() { # prints the new repo's path; hosts/a.sh and hosts/b.sh, one runbook that names hosts/a.sh only
  d=$(mktemp -d); git -C "$d" init -q -b main; mkdir -p "$d/hosts" "$d/docs/runbooks"
  echo a > "$d/hosts/a.sh"; echo b > "$d/hosts/b.sh"
  printf '# Run it\n\nRun `hosts/a.sh` first.\n' > "$d/docs/runbooks/run-it.md"
  git -C "$d" add -A; git -C "$d" -c user.name=t -c user.email=t@x commit -q -m init; echo "$d"
}
case_() { # name, expected warnings, shell snippet that changes the repo in $d
  d=$(repo); base=$(git -C "$d" rev-parse HEAD); ( cd "$d" && eval "$3" )
  git -C "$d" add -A; git -C "$d" -c user.name=t -c user.email=t@x commit -q -m change
  out=$(python3 "$here/runbook_paths.py" "$d" "$base" 2>&1); rc=$?
  if [ $rc -eq 0 ] && grep -q "^runbooks: $2 warning" <<<"$out"; then pass=$((pass+1)); echo "ok   $1"
  else fail=$((fail+1)); echo "FAIL $1 (rc=$rc)"; echo "$out" | sed 's/^/     /'; fi
  rm -rf "$d"
}
case_ "a named file renamed, runbook untouched warns" 1 'git mv hosts/a.sh hosts/c.sh'
case_ "a named file deleted, runbook untouched warns"  1 'git rm -q hosts/a.sh'
case_ "a named file edited, runbook untouched warns"   1 'echo x >> hosts/a.sh'
case_ "the runbook changed in the same PR is quiet"    0 'git mv hosts/a.sh hosts/c.sh; echo more >> docs/runbooks/run-it.md'
case_ "a file no runbook names is quiet"               0 'echo x >> hosts/b.sh'
case_ "a change outside hosts/ is quiet"               0 'echo x > other.txt'
echo "$pass passed, $fail failed"; [ "$fail" -eq 0 ]
