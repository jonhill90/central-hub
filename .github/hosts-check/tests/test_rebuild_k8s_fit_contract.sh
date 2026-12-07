#!/usr/bin/env bash
# The shape of hosts/rebuild-k8s.sh that Starter-Hub reads as text, kept tested here after Starter-Hub moved to its own
# repository, jonhill90/starter-hub (D-0067 rule 6): a change to the script that would break that page's parser fails
# here too. The stage list (the default_stages line, the run_stage case labels in order, the dev-only refusal as a
# branch's first line, teardown never a default) is read with the parser's own patterns; the --fit flag and its two
# answers are read as text. tests/test_rebuild_preflight.sh runs --fit itself (exit 0 "fit: yes", exit 3 "fit: no").
# Usage: .github/hosts-check/tests/test_rebuild_k8s_fit_contract.sh
set -euo pipefail
src=$(cd "$(dirname "$0")/../../.." && pwd)
python3 -I - "$src/hosts/rebuild-k8s.sh" <<'EOF'
import re
import sys

text = open(sys.argv[1], encoding="utf-8").read()
fail = 0


def check(name, ok, detail=""):
    global fail
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else ": " + str(detail)))
    fail |= not ok


# Starter-Hub's parse_stages, its patterns unchanged.
m = re.search(r'^default_stages="([a-z0-9 -]+)"', text, re.M)
check("a default_stages line of lowercase names", m is not None)
defaults = m.group(1).split() if m else []
body = re.search(r"^run_stage\(\) \{\n(.*?)^\}$", text, re.M | re.S)
check("a run_stage() function closed by a lone }", body is not None)
labels, dev_only = [], set()
if body:
    lines = body.group(1).splitlines()
    for i, line in enumerate(lines):
        lm = re.match(r"^    ([a-z][a-z0-9-]*)\)(.*)$", line)
        if not lm:
            continue
        labels.append(lm.group(1))
        first = (lm.group(2).strip() or (lines[i + 1] if i + 1 < len(lines) else "")).strip()
        if first.startswith('[ "$ENV_NAME" = dev ] ||'):
            dev_only.add(lm.group(1))

name_ok = re.compile(r"^[a-z][a-z0-9-]{0,39}$")
check("every stage name fits the page's allowlist pattern", all(name_ok.match(s) for s in labels),
      [s for s in labels if not name_ok.match(s)])
check("default stages are not empty and are case labels of run_stage",
      bool(defaults) and set(defaults) <= set(labels), sorted(set(defaults) - set(labels)))
check("no stage label appears twice", len(labels) == len(set(labels)), labels)
check("teardown is a case label and never a default", "teardown" in labels and "teardown" not in defaults)
want = {"preflight", "dev-ca", "identity-keycloak", "panels"}
check("the dev-only stages start with the dev refusal", want <= dev_only, sorted(want - dev_only))
check("no default stage is dev-only", not (dev_only & set(defaults)), sorted(dev_only & set(defaults)))

# --fit: the flag the page passes and the two answers it reads by exit code.
check("the usage line names --fit", re.search(r"^\[ \$# -ge 1 \] \|\| die \"usage: .*\| --fit\"$", text, re.M) is not None)
check("--fit is an argument", re.search(r"^    --fit\) fit=true ;;$", text, re.M) is not None)
check("--fit answers fit: yes with exit 0", 'echo "fit: yes"; exit 0' in text)
check("--fit answers fit: no with exit 3", 'echo "fit: no"; exit 3' in text)
check("--fit is dev only", 'die "--fit is for dev only"' in text)
sys.exit(1 if fail else 0)
EOF
