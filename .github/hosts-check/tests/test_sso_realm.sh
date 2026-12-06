#!/usr/bin/env bash
# One Keycloak realm name for c1's sign-in (root value ssoRealm; Ansible's k8s_identity_realm), checked two ways.
# 1. check-sso-realm.py passes on this tree and fails on a copy with one `realms/lab` planted in a chart template, in a role's
#    defaults and in a script, and on a copy whose allowed line is gone (a stale allowlist).
# 2. sso_realm_render.py renders the root and every child that signs in through Keycloak as Argo CD does, with realm lab
#    (no ssoRealm set: no child gets a realm parameter, every issuer, auth, token, userinfo and JWKS URL and every Keycloak
#    metrics label names lab) and with realm home (every one names home, and no `realms/lab` is left anywhere).
#    The root refuses a realm name that is not a plain lowercase name, and hub-mcp an issuer of another realm than its own.
# 3. Ansible: k8s_gitops passes ssoRealm to the root only for a realm other than lab, k8s_gitops' Argo CD issuer and
#    k8s_observability's three Grafana endpoints follow k8s_identity_realm, and realm.yaml.j2 makes realm home's import, its
#    realm and its Secret for k8s_identity_realm home.
# Usage: test_sso_realm.sh [dir]   writes the renders into dir (a temp folder otherwise).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
top=$(cd "$here/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
out=${1:-$work/out}
mkdir -p "$out"
fail() { echo "FAIL: sso-realm: $*" >&2; exit 1; }

# 1. The grep guard.
python3 -I "$here/../check-sso-realm.py" "$top" >/dev/null || fail "check-sso-realm.py fails on this tree"
plant() { # <file under hosts/> <line to append>
  rm -rf "$work/copy" && mkdir -p "$work/copy" && cp -R "$top/hosts" "$work/copy/hosts"
  printf '%s\n' "$2" >> "$work/copy/$1"
  if python3 -I "$here/../check-sso-realm.py" "$work/copy" >/dev/null 2>"$work/err"; then
    fail "check-sso-realm.py passed with realms/lab planted in $1"
  fi
  grep -q "$1" "$work/err" || fail "check-sso-realm.py did not name $1: $(cat "$work/err")"
}
plant hosts/kubernetes/home/c1/apps/mealie/templates/mealie.yaml '# issuer: https://sso.example.com/realms/lab'
plant hosts/ansible/roles/k8s_identity/defaults/main.yml 'k8s_identity_x: http://sso-service.identity.svc:8080/realms/lab/protocol'
plant hosts/ansible/roles/agent_box/files/secrets-store.sh 'x="https://sso.$z/realms/lab"'
rm -rf "$work/copy" && mkdir -p "$work/copy" && cp -R "$top/hosts" "$work/copy/hosts"
sed -i.bak '/token_url:/d' "$work/copy/hosts/kubernetes/home/c1/apps/kube-prometheus-stack/values-sso.yaml"
if python3 -I "$here/../check-sso-realm.py" "$work/copy" >/dev/null 2>&1; then
  fail "check-sso-realm.py passed with an allowed line gone (a stale allowlist)"
fi
# A realm whose name only starts with lab is another realm.
rm -rf "$work/copy" && mkdir -p "$work/copy" && cp -R "$top/hosts" "$work/copy/hosts"
printf '%s\n' '# https://sso.example.com/realms/lab-two' >> "$work/copy/hosts/kubernetes/home/c1/apps/mealie/values.yaml"
python3 -I "$here/../check-sso-realm.py" "$work/copy" >/dev/null || fail "check-sso-realm.py refused realm lab-two"

# 2. The renders, realm lab and realm home.
python3 "$here/sso_realm_render.py" "$top" lab "$out"
python3 "$here/sso_realm_render.py" "$top" home "$out"
c1=$top/hosts/kubernetes/home/c1
# lab is the default: the root renders the same with ssoRealm lab written out as with nothing.
cmp -s <(helm template root "$c1/root" --set zone=example.com --set gatewayAddress=192.0.2.10) \
  <(helm template root "$c1/root" --set zone=example.com --set gatewayAddress=192.0.2.10 --set ssoRealm=lab) ||
  fail "the root renders differently with ssoRealm lab set than with the default"
for bad in "" Lab "lab/x" "lab realm" "-lab"; do
  if helm template root "$c1/root" --set zone=example.com --set-string "ssoRealm=$bad" >/dev/null 2>&1; then
    fail "the root took ssoRealm '$bad'"
  fi
done
hm=(--namespace hub-mcp --set auth.confirmed=true --set source.commit=0123456789abcdef0123456789abcdef01234567)
helm template hub-mcp "$c1/apps/hub-mcp" "${hm[@]}" --set auth.issuer=https://sso.example.com/realms/home \
  --set auth.realm=home >/dev/null || fail "hub-mcp refused issuer and keys of realm home"
if helm template hub-mcp "$c1/apps/hub-mcp" "${hm[@]}" --set auth.issuer=https://sso.example.com/realms/lab \
  --set auth.realm=home >/dev/null 2>&1; then
  fail "hub-mcp took an issuer of realm lab with its keys from realm home"
fi
for chart in central-hub-app hill90-app hub-mcp; do
  if helm template "$chart" "$c1/apps/$chart" "${hm[@]}" --set auth.issuer=https://sso.example.com/realms/x \
    --set auth.realm=x/y >/dev/null 2>&1; then
    fail "$chart took auth.realm x/y"
  fi
done

# 3. Ansible.
render() { # <role> <template> <dest> <json>
  (cd "$top/hosts/ansible" && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i localhost, \
    "$here/../manifests/render.yml" -e role="$1" -e template="$2" -e dest="$3" -e "$4" >/dev/null)
}
render k8s_gitops source-argocd.yaml.j2 "$out/gitops-lab.yaml" '{"k8s_gitops_engine":"argocd"}'
render k8s_gitops source-argocd.yaml.j2 "$out/gitops-home.yaml" '{"k8s_gitops_engine":"argocd","k8s_identity_realm":"home"}'
if grep -q 'name: ssoRealm' "$out/gitops-lab.yaml"; then fail "k8s_gitops passed ssoRealm for realm lab"; fi
grep -A1 'name: ssoRealm' "$out/gitops-home.yaml" | grep -q 'value: "home"' ||
  fail "k8s_gitops did not pass ssoRealm home for k8s_identity_realm home"
render k8s_identity realm.yaml.j2 "$out/realm-home.yaml" '{"k8s_identity_realm":"home"}'
python3 - "$out/realm-home.yaml" <<'PY' || fail "realm.yaml.j2 with k8s_identity_realm home"
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
assert doc["metadata"]["name"] == "realm-home", doc["metadata"]["name"]
assert doc["spec"]["realm"]["realm"] == "home", doc["spec"]["realm"]["realm"]
secrets = {v["secret"]["name"] for v in doc["spec"]["placeholders"].values()}
assert secrets == {"realm-home-secrets"}, secrets
PY
cat > "$work/vars.yml" <<'YML'
- hosts: localhost
  connection: local
  gather_facts: false
  tasks:
    - ansible.builtin.include_vars: {file: "{{ roles_dir }}/k8s_observability/defaults/main.yml"}
    - ansible.builtin.include_vars: {file: "{{ roles_dir }}/k8s_gitops/defaults/main.yml"}
    - ansible.builtin.copy:
        dest: "{{ dest }}"
        mode: "0644"
        content: |
          {{ k8s_observability_sso_auth_url }}
          {{ k8s_observability_sso_token_url }}
          {{ k8s_observability_sso_api_url }}
          {{ k8s_gitops_sso_issuer }}
YML
for realm in lab home; do
  extra=()
  [ "$realm" = lab ] || extra=(-e "k8s_identity_realm=$realm")
  (cd "$top/hosts/ansible" && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i localhost, "$work/vars.yml" \
    -e roles_dir="$top/hosts/ansible/roles" -e dest="$out/ansible-urls-$realm.txt" -e k8s_observability_zone=example.com \
    -e k8s_gitops_ui_zone=example.com "${extra[@]}" >/dev/null)
  [ "$(grep -c "/realms/$realm\(/\|$\)" "$out/ansible-urls-$realm.txt")" = 4 ] ||
    fail "k8s_observability's and k8s_gitops' sign-in URLs are not all realm $realm's: $(cat "$out/ansible-urls-$realm.txt")"
  [ "$realm" = lab ] || ! grep -q 'realms/lab' "$out/ansible-urls-$realm.txt" || fail "realms/lab left for realm $realm"
done
echo "sso-realm: the guard, realms lab and home in the charts and Ansible, and the refusals pass"
