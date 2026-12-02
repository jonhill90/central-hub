#!/usr/bin/env bash
# The tailnet stack job's box-side apply (hosts/ansible/roles/agent_box/files/tailnet-stack.sh; D-0063 rule 3), with a
# stand-in tofu and a local repository as main. The same checks as test_tailnet_policy_ledger.sh:
#   1. The new actions refuse bad arguments; pass and go refuse the wrong recorder and write nothing.
#   2. apply-recorded with no saved plan refuses; after plan, it refuses naming both a missing pass and a missing go.
#   3. With a reviewer pass for the plan's commit and hash and a go for the commit, it applies once; the go is then spent.
#   4. It reads only the two OAuth lines of the controller's env file, and never prints them.
#   5. pass and go take a GitHub PR+SHA clearance ID, pr-<PR number>-<7 to 40 lowercase hex>, as well as a legacy cmsg_ one:
#      apply-recorded matches them, applies once and spends the go, and ledger lists them; a malformed one (PR 0, a non-hex
#      or uppercase SHA, too short or long, a leading zero, a space, none) exits 2 and writes nothing.
# Usage: .github/hosts-check/tests/test_tailnet_stack_ledger.sh   (needs git and python3)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
root=$PWD
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

mkdir -p "$t/keys/prod/tfvars" "$t/keys/prod/state" "$t/work/central-hub" "$t/bin"
printf 'TAILSCALE_OAUTH_CLIENT_ID=TESTID123\nTAILSCALE_OAUTH_CLIENT_SECRET="TESTSECRET456"\nOTHER=x\n' > "$t/keys/prod/hosts.env"
echo 'zone = "x"' > "$t/keys/prod/tfvars/tailnet.tfvars"
echo '{}' > "$t/keys/prod/state/home-tailnet.tfstate"
git init -q -b main "$t/src" && mkdir -p "$t/src/hosts/terraform/home/tailnet"
echo 'x' > "$t/src/hosts/terraform/home/tailnet/main.tf"
git -C "$t/src" add -A && git -C "$t/src" -c user.name=t -c user.email=t@t commit -q -m one
git clone -q --bare "$t/src" "$t/main.git"
# The wrapper clones from the origin of its own central-hub folder.
git init -q "$t/work/central-hub" && git -C "$t/work/central-hub" remote add origin "$t/main.git"
# The stand-in tofu: plan writes a different plan file each time, show prints set JSON, apply records its call and the OAuth env it saw.
cat > "$t/bin/tofu" <<EOT
#!/bin/bash
echo "\$* id=\$TAILSCALE_OAUTH_CLIENT_ID" >> "$t/calls"
for a in "\$@"; do case \$a in -out=*) echo "planned \$RANDOM" > "\${a#-out=}" ;; esac; done
case " \$* " in *" show "*) echo '{"resource_changes": [{"change": {"actions": ["create"]}}]}' ;; esac
exit 0
EOT
chmod +x "$t/bin/tofu"
sed -e "s|^keys=.*|keys=$t/keys|" -e "s|^work=.*|work=$t/work|" \
    -e "s|/usr/local/bin/tofu|$t/bin/tofu|g" \
    "$root/hosts/ansible/roles/agent_box/files/tailnet-stack.sh" > "$t/job.sh"
grep -q "^keys=$t/keys" "$t/job.sh" && grep -q "^work=$t/work" "$t/job.sh" || { echo "FAIL: could not point the wrapper at its folders"; exit 1; }
job() { bash "$t/job.sh" "$@"; }
tm=2026-11-20T00:00:00Z
c=$(git -C "$t/main.git" rev-parse main)

# 1
for a in "apply-recorded" "apply-recorded 0123456789AB" "ledger x" "pass $c 0123456789ab cmsg_0123456789ab $tm" "go ${c:0:12} cmsg_0123456789ab $tm orchestrator"; do
  # shellcheck disable=SC2086
  job $a >/dev/null 2>&1; rc=$?; [ "$rc" = 2 ] || bad "1 '$a' gave $rc, not 2"
done
job pass "$c" 0123456789ab cmsg_0123456789ab "$tm" builder >/dev/null 2>&1; r1=$?
job go "$c" cmsg_0123456789ab "$tm" reviewer >/dev/null 2>&1; r2=$?
[ $r1 = 2 ] && [ $r2 = 2 ] && [ ! -d "$t/work/ledger" ] && [ ! -e "$t/calls" ] && ok "1 bad arguments and wrong recorders refused, nothing run or written" || bad "1 $r1 $r2"

# 2
job apply-recorded 0123456789ab > "$t/2a.out" 2>&1; rc=$?
[ $rc = 1 ] && grep -q "no saved plan" "$t/2a.out" && ok "2 no saved plan: refused" || bad "2a rc=$rc $(cat "$t/2a.out")"
job plan > "$t/plan.out" 2>&1 || bad "plan failed: $(cat "$t/plan.out")"
h=$(sed -n 's/^tailnet-stack: plan \([0-9a-f]\{12\}\):.*/\1/p' "$t/plan.out")
job apply-recorded "$h" > "$t/2b.out" 2>&1; rc=$?
[ $rc = 1 ] && grep -q "no reviewer pass" "$t/2b.out" && grep -q "no go for" "$t/2b.out" && ! grep -q -- ' apply -input' "$t/calls" \
  && ok "2 no pass and no go: refused naming both, tofu apply not run" || bad "2b rc=$rc $(cat "$t/2b.out")"

# 3
job pass "$c" "$h" cmsg_0123456789ab "$tm" reviewer >/dev/null
job go "$c" cmsg_0123456789cd "$tm" orchestrator >/dev/null
job apply-recorded "$h" > "$t/3.out" 2>&1; rc=$?
[ $rc = 0 ] && grep -q "applied plan $h.*reviewer pass cmsg_0123456789ab, go cmsg_0123456789cd" "$t/3.out" && [ "$(grep -c -- ' apply -input' "$t/calls")" = 1 ] && ok "3 with a pass and a go it applies once" || bad "3 rc=$rc $(cat "$t/3.out")"
h2=$(job plan 2>&1 | sed -n 's/^tailnet-stack: plan \([0-9a-f]\{12\}\):.*/\1/p')
job pass "$c" "$h2" cmsg_0123456789ab "$tm" reviewer >/dev/null
job apply-recorded "$h2" > "$t/3b.out" 2>&1; rc=$?
[ $rc = 1 ] && grep -q "was used already" "$t/3b.out" && ok "3 the go is spent: a second apply needs a new go" || bad "3b rc=$rc $(cat "$t/3b.out")"

# 4
grep -q "id=TESTID123" "$t/calls" && ok "4 tofu got the client ID from the env file" || bad "4 calls: $(head -2 "$t/calls")"
if cat "$t"/*.out | grep -q 'TESTID123\|TESTSECRET456'; then bad "4 a client value was printed"; else ok "4 nothing printed holds the client's values"; fi
# 5
h3=$(job plan 2>&1 | sed -n 's/^tailnet-stack: plan \([0-9a-f]\{12\}\):.*/\1/p')
before=$(cat "$t/work/ledger"/* | sha256sum)
r5=""
for id in pr-0-abc1234 pr-1078-short pr-1078-UPPER123 foo pr-1078-0bde6e pr-1078-0bde6ef7f2a7eae6fd470baf2f68bf30d9ccf7090 \
          pr-01078-0bde6ef7 pr--0bde6ef7 "pr-1078-0bde6ef7 " " pr-1078-0bde6ef7" "pr-1078 0bde6ef7" cmsg_short ""; do
  job pass "$c" "$h3" "$id" "$tm" reviewer >/dev/null 2>&1; a=$?
  job go "$c" "$id" "$tm" orchestrator >/dev/null 2>&1; b=$?
  [ $a = 2 ] && [ $b = 2 ] || r5+="[$id]:$a/$b "
done
[ -z "$r5" ] && [ "$(cat "$t/work/ledger"/* | sha256sum)" = "$before" ] && ok "5 malformed pass and go IDs exit 2 and write nothing" || bad "5 malformed: $r5"
job pass "$c" "$h3" pr-1078-0bde6ef7 "$tm" reviewer >/dev/null; a=$?
job go "$c" pr-1078-0bde6ef7f2a7eae6fd470baf2f68bf30d9ccf709 "$tm" orchestrator >/dev/null; b=$?
job apply-recorded "$h3" > "$t/5.out" 2>&1; rc=$?
[ $a = 0 ] && [ $b = 0 ] && [ $rc = 0 ] && grep -q "applied plan $h3.*reviewer pass pr-1078-0bde6ef7, go pr-1078-0bde6ef7f2a7eae6fd470baf2f68bf30d9ccf709$" "$t/5.out" \
  && [ "$(grep -c -- ' apply -input' "$t/calls")" = 2 ] && ok "5 pr-<PR>-<SHA> pass and go IDs: apply-recorded matches them and applies once" || bad "5 $a $b rc=$rc $(cat "$t/5.out")"
job ledger > "$t/5l.out" 2>&1
grep -q '"relay_ref": "pr-1078-0bde6ef7"' "$t/5l.out" && grep -q "(used: .* $h3 pr-1078-0bde6ef7f2a7eae6fd470baf2f68bf30d9ccf709)" "$t/5l.out" \
  && ok "5 ledger lists the pr- pass and the spent pr- go" || bad "5 ledger $(cat "$t/5l.out")"
h4=$(job plan 2>&1 | sed -n 's/^tailnet-stack: plan \([0-9a-f]\{12\}\):.*/\1/p')
job pass "$c" "$h4" pr-1078-0bde6ef7 "$tm" reviewer >/dev/null
job apply-recorded "$h4" > "$t/5b.out" 2>&1; rc=$?
[ $rc = 1 ] && grep -q "was used already" "$t/5b.out" && ok "5 the pr- go is spent: a second apply needs a new go" || bad "5b rc=$rc $(cat "$t/5b.out")"
exit $fail
