#!/usr/bin/env bash
# Offline test for hosts/wrappers/mac/ssh-sign.sh:
# verifies OpenBao v2.7+ flag-before-positional ordering on `bao login` and basic signing flow.
set -euo pipefail
cd "$(dirname "$0")/../../.."
root=$PWD
script=$root/hosts/wrappers/mac/ssh-sign.sh

bash -n "$script"

t=$(mktemp -d)
trap 'rm -rf -- "$t"' EXIT
mkdir -p "$t/bin" "$t/log"

cat >"$t/ssh-sign.env" <<'ENV'
BAO_ADDR=https://bao.example.invalid
ENV

cat >"$t/bin/bao" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$TEST_LOG/bao.args"
cmd=${1:-}
shift || true
if [[ $cmd == login ]]; then
  seen_pos=0
  for arg in "$@"; do
    if [[ $arg == -* ]]; then
      if [[ $seen_pos -eq 1 ]]; then
        echo "Error: flags must precede positional arguments: $arg" >&2
        exit 2
      fi
    elif [[ $arg == *=* ]]; then
      seen_pos=1
    fi
  done
  echo "s.stub-token"
elif [[ $cmd == write ]]; then
  echo "ssh-ed25519-cert-v01@openssh.com AAAAC3NzaC1lZDI1NTE5AAAAIStubCert lab-ssh"
else
  echo "unexpected bao command: $cmd" >&2
  exit 1
fi
STUB

cat >"$t/bin/ssh-add" <<'STUB'
#!/usr/bin/env bash
echo "Identity added: $*"
STUB

cat >"$t/bin/ssh-keygen" <<'STUB'
#!/usr/bin/env bash
if [[ ${1:-} == -L ]]; then
  cat <<'EOF'
        Principals:
                lab-admin
        Valid: from 2026-12-24T00:00:00 to 2026-12-24T01:00:00
EOF
  exit 0
fi
key=""
prev=""
for a in "$@"; do
  [[ $prev == -f ]] && key=$a
  prev=$a
done
: >"$key"
echo "ssh-ed25519 AAAAStubPubKey test" >"${key}.pub"
STUB

chmod +x "$t/bin/bao" "$t/bin/ssh-add" "$t/bin/ssh-keygen"

out=$(
  SSH_SIGN_ENV="$t/ssh-sign.env" \
  BAO_BIN="$t/bin/bao" \
  SSH_AUTH_SOCK="$t/agent.sock" \
  TEST_LOG="$t/log" \
  PATH="$t/bin:$PATH" \
  bash "$script"
)

grep -qx 'login -method=oidc -no-store -token-only role=ssh-admin' "$t/log/bao.args" || {
  echo "FAIL: unexpected bao login args: $(cat "$t/log/bao.args")" >&2
  exit 1
}
grep -q 'write -field=signed_key ssh-user/sign/admin public_key=@' "$t/log/bao.args" || {
  echo "FAIL: unexpected bao write args: $(cat "$t/log/bao.args")" >&2
  exit 1
}
grep -q 'ssh-sign: lab-admin' <<<"$out" || {
  echo "FAIL: missing principal output: $out" >&2
  exit 1
}

echo "PASS: ssh-sign.sh flag ordering and signing flow"
