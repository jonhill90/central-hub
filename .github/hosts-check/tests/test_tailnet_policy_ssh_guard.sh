#!/usr/bin/env bash
# The SSH-user guard of the tailnet policy job (hosts/ansible/roles/agent_box/files/tailnet-policy.sh with
# policy_sections.py --ssh-drop), with a stand-in tofu that answers `show` with a chosen plan and a local repository as main:
#   1. The helper: keeping `agent` passes; dropping it, losing the rule or turning it into `check` is a drop; no names printed.
#   2. A plan that drops `agent`: plan warns; apply and apply-recorded refuse, record it, run no tofu apply, spend no go.
#   3. A plan that cannot be checked is refused.
#   4. A plan that keeps `agent` applies; TAILNET_POLICY_ALLOW_SSH_USER_DROP=1 applies a drop.
# Usage: .github/hosts-check/tests/test_tailnet_policy_ssh_guard.sh   (needs git and python3)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
root=$PWD
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
helper=$root/hosts/terraform/home/tailnet-policy/policy_sections.py

plan() { # before-policy, after-policy -> a tofu show -json shape with one tailscale_acl change
  python3 -I -c 'import json, sys
print(json.dumps({"resource_changes": [{"type": "tailscale_acl", "change": {"actions": ["update"],
  "before": {"acl": sys.argv[1]}, "after": {"acl": sys.argv[2]}}}]}))' "$1" "$2"
}
policy() { # action, users as a JSON list
  printf '{ // ssh\n "ssh": [{"action": "%s", "src": ["tag:agent"], "dst": ["tag:agent-box"], "users": %s},\n  {"action": "accept", "src": ["autogroup:admin"], "dst": ["tag:agent-box"], "users": ["agent", "admin"]},], }' "$1" "$2"
}
live=$(policy accept '["agent"]')
keep=$(plan "$live" "$(policy accept '["agent", "second"]')")
drop=$(plan "$live" "$(policy accept '["second"]')")

# 1
helper_is() { # description, expected output, expected rc, plan json
  out=$(printf '%s' "$4" | python3 -I "$helper" --ssh-drop); rc=$?
  [[ $out == "$2" && $rc -eq $3 ]] && ok "1 $1" || bad "1 $1 (rc=$rc: $out)"
}
helper_is "agent kept: none, whatever is added" "none" 0 "$keep"
helper_is "agent dropped, the owner's rule still naming it" "1 SSH user(s)" 3 "$drop"
helper_is "the rule gone" "1 SSH user(s)" 3 "$(plan "$live" '{"ssh": []}')"
helper_is "accept turned into check" "1 SSH user(s)" 3 "$(plan "$live" "$(policy check '["agent"]')")"
helper_is "no live policy text" "unknown: the plan has no live or no rendered policy text" 1 \
  '{"resource_changes": [{"type": "tailscale_acl", "change": {"before": null, "after": {"acl": "{}"}}}]}'
helper_is "no policy resource" "unknown: the plan does not hold exactly one policy resource" 1 '{"resource_changes": []}'

# The wrapper, pointed at temp folders in a copy.
mkdir -p "$t/keys" "$t/work" "$t/bin"
printf 'TAILSCALE_OAUTH_CLIENT_ID=TESTID123\nTAILSCALE_OAUTH_CLIENT_SECRET=TESTSECRET456\n' > "$t/keys/tailnet-policy.env"
: > "$t/keys/tailnet-policy.tfvars"
git init -q -b main "$t/src" && mkdir -p "$t/src/hosts/terraform/home/tailnet-policy"
cp "$helper" "$t/src/hosts/terraform/home/tailnet-policy/"
git -C "$t/src" add -A && git -C "$t/src" -c user.name=t -c user.email=t@t commit -q -m one
git clone -q --bare "$t/src" "$t/main.git"
cat > "$t/bin/tofu" <<T
#!/bin/bash
echo "\$*" >> "$t/calls"
for a in "\$@"; do case \$a in -out=*) echo "planned \$RANDOM" > "\${a#-out=}" ;; esac; done
case " \$* " in *" show "*) cat "$t/plan.json" ;; esac
exit 0
T
chmod +x "$t/bin/tofu"
sed -e "s|^keys=.*|keys=$t/keys|" -e "s|^work=.*|work=$t/work|" -e "s|^repo_url=.*|repo_url=$t/main.git|" \
    -e "s|/usr/local/bin/tofu|$t/bin/tofu|g" "$root/hosts/ansible/roles/agent_box/files/tailnet-policy.sh" > "$t/job.sh"
job() { bash "$t/job.sh" "$@"; }
applies() { grep -c -- ' apply -input' "$t/calls" 2>/dev/null || true; }
newplan() { printf '%s' "$1" > "$t/plan.json"; job plan > "$t/plan.out" 2>&1 || bad "plan failed: $(cat "$t/plan.out")"
  h=$(sed -n 's/^tailnet-policy: plan \([0-9a-f]\{12\}\):.*/\1/p' "$t/plan.out"); }
c=$(git -C "$t/main.git" rev-parse main); tm=2026-11-20T00:00:00Z

# 2
newplan "$drop"
grep -q "WARNING: this plan drops 1 SSH user(s)" "$t/plan.out" && ok "2 plan warns of the drop" || bad "2 plan: $(cat "$t/plan.out")"
job apply pr-1-abcdef1 "$h" > "$t/o" 2>&1; rc=$?
[[ $rc == 1 && $(applies) == 0 ]] && grep -q "refused, nothing applied: the plan drops" "$t/o" && \
  tail -n 1 "$t/work/logs/summary.jsonl" | grep -q '"result": "refused: ssh-user-drop"' \
  && ok "2 apply refuses and records it" || bad "2 apply rc=$rc $(cat "$t/o")"
job pass "$c" "$h" pr-1-abcdef1 "$tm" reviewer > /dev/null; job go "$c" pr-1-abcdef1 "$tm" orchestrator > /dev/null
job apply-recorded "$h" > "$t/o" 2>&1; rc=$?
[[ $rc == 1 && $(applies) == 0 && ! -e $t/work/ledger/go-policy-$c.used ]] && grep -q "the plan drops" "$t/o" \
  && ok "2 apply-recorded refuses and spends no go" || bad "2 apply-recorded rc=$rc $(cat "$t/o")"

# 3
newplan '{"resource_changes": []}'
job apply pr-1-abcdef1 "$h" > "$t/o" 2>&1; rc=$?
[[ $rc == 1 && $(applies) == 0 ]] && grep -q "cannot check" "$t/o" && grep -q "cannot check" "$t/plan.out" \
  && ok "3 an uncheckable plan is warned of and refused" || bad "3 rc=$rc $(cat "$t/o")"

# 4
newplan "$keep"
job apply-recorded "$h" > "$t/o" 2>&1; rc=$?
job pass "$c" "$h" pr-1-abcdef1 "$tm" reviewer > /dev/null
job apply-recorded "$h" > "$t/o" 2>&1; rc=$?
[[ $rc == 0 && $(applies) == 1 ]] && ok "4 a plan that keeps agent applies" || bad "4 keep rc=$rc $(cat "$t/o")"
newplan "$drop"
TAILNET_POLICY_ALLOW_SSH_USER_DROP=1 job apply pr-1-abcdef1 "$h" > "$t/o" 2>&1; rc=$?
[[ $rc == 0 && $(applies) == 2 ]] && grep -q "ALLOW_SSH_USER_DROP=1: applying" "$t/o" && ok "4 the opt-in applies a drop" || bad "4 opt-in rc=$rc $(cat "$t/o")"
exit $fail
