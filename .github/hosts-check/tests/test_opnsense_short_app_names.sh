#!/usr/bin/env bash
# The opnsense_lab role's app short aliases (opnsense_lab_short_app_names, tasks/dns.yml), offline:
#   1. The role's default list and the argument spec's default are the same list, with no name twice.
#   2. It has hub and mcp (the hub MCP server, app hub-mcp), and no name is also in the retired list.
#   3. The runbook set-up-short-app-names.md names every alias in the list.
#   4. The tailnet's app_split_dns_names default (home/tailnet/variables.tf) is the same list, so a
#      tailnet device asks the lab's DNS for every alias Unbound answers.
# Usage: .github/hosts-check/tests/test_opnsense_short_app_names.sh   (needs python3 with PyYAML)
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
role=$root/hosts/ansible/roles/opnsense_lab
python3 -I - "$role/defaults/main.yml" "$role/meta/argument_specs.yml" "$root/docs/runbooks/set-up-short-app-names.md" \
  "$root/hosts/terraform/home/tailnet/variables.tf" <<'PY'
import re, sys, yaml
defaults = yaml.safe_load(open(sys.argv[1]))
opts = yaml.safe_load(open(sys.argv[2]))["argument_specs"]["main"]["options"]
runbook = open(sys.argv[3]).read()
# Drop every HCL comment (#, // and /* */, but not inside a string) and every heredoc body (<<EOT ... EOT), keeping
# their line breaks, then read the variable's own block and its default line, so a commented-out list is never counted.
hcl = re.sub(r'"(?:\\.|[^"\\])*"|<<-?(\w+)\n.*?^[ \t]*\1[ \t]*$|/\*.*?\*/|(?:#|//)[^\n]*',
             lambda m: m[0] if m[0][0] == '"' else "\n" * m[0].count("\n"), open(sys.argv[4]).read(), flags=re.S | re.M)
# The block ends at its matching brace (braces inside strings don't count), at any indentation; keep only the
# block's own text, not nested blocks like validation {}, so only the variable's own default is read.
start, block, depth, pos, own = re.search(r'^[ \t]*variable[ \t]+"app_split_dns_names"[ \t]*\{', hcl, re.M), None, 1, 0, []
body = hcl[start.end():] if start else ""
for m in re.finditer(r'"(?:\\.|[^"\\])*"|[{}]', body):
    if m[0] in ("{", "}"):
        own += [body[pos:m.start()]] if depth == 1 else []
        depth, pos = depth + (1 if m[0] == "{" else -1), m.end()
        if not depth:
            block = "".join(own)
            break
# The block sets default once, as a plain list of plain strings that ends its line, so a second default, var.extra,
# a call or an index like [0] fails.
tf = block and len(re.findall(r'^[ \t]*default[ \t]*=', block, re.M)) == 1 and re.search(r'^[ \t]*default[ \t]*=[ \t]*\[(\s*(?:"[^"\\]*"\s*,\s*)*(?:"[^"\\]*"\s*,?\s*)?)\][ \t]*$', block, re.M)
tailnet = re.findall(r'"([^"]*)"', tf.group(1)) if tf else None
names, retired = defaults["opnsense_lab_short_app_names"], defaults["opnsense_lab_short_app_names_retired"]
fail = 0
def check(cond, msg):
    global fail
    print(("ok   " if cond else "FAIL ") + msg)
    fail |= not cond
check(names == opts["opnsense_lab_short_app_names"]["default"] and len(set(names)) == len(names),
      "1. the default list and the argument spec's default match, with no name twice")
check({"hub", "mcp"} <= set(names) and not set(names) & set(retired),
      "2. hub and mcp are listed, and no listed name is retired")
check(all(f"`{n}`" in runbook for n in names), "3. the runbook names every alias")
check(tailnet == names, "4. the tailnet's app_split_dns_names default is the same list")

# 5. Opt-in VPS short aliases (opnsense_lab_vps_short_names) match argument_specs.yml, include "memory",
#    have no duplicates, and appear in tailnet vps_split_dns_names.
vps_names = defaults["opnsense_lab_vps_short_names"]
vps_start = re.search(r'^[ \t]*variable[ \t]+"vps_split_dns_names"[ \t]*\{', hcl, re.M)
vps_block, depth, pos, own = None, 1, 0, []
vps_body = hcl[vps_start.end():] if vps_start else ""
for m in re.finditer(r'"(?:\\.|[^"\\])*"|[{}]', vps_body):
    if m[0] in ("{", "}"):
        own += [vps_body[pos:m.start()]] if depth == 1 else []
        depth, pos = depth + (1 if m[0] == "{" else -1), m.end()
        if not depth:
            vps_block = "".join(own)
            break
vps_tf = vps_block and len(re.findall(r'^[ \t]*default[ \t]*=', vps_block, re.M)) == 1 and re.search(
    r'^[ \t]*default[ \t]*=[ \t]*\[(\s*(?:"[^"\\]*"\s*,\s*)*(?:"[^"\\]*"\s*,?\s*)?)\][ \t]*$', vps_block, re.M
)
vps_tailnet = re.findall(r'"([^"]*)"', vps_tf.group(1)) if vps_tf else None
check(
    vps_names == opts["opnsense_lab_vps_short_names"]["default"]
    and defaults["opnsense_lab_vps_tailnet_address"] == ""
    and opts["opnsense_lab_vps_tailnet_address"]["default"] == ""
    and len(set(vps_names)) == len(vps_names)
    and "memory" in vps_names
    and not set(vps_names) & set(names)
    and vps_tailnet is not None
    and set(vps_names) <= set(vps_tailnet),
    "5. VPS short aliases (incl. memory) match argument spec, have no conflict with app short aliases, and are in vps_split_dns_names",
)
sys.exit(fail)
PY
