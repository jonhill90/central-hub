#!/usr/bin/env bash
# The c1-ansible wrapper (hosts/ansible/roles/agent_box/files/c1-ansible.sh), with stand-ins for git, ansible-inventory and
# ansible-playbook:
#   1. Usage: no action, an unknown name, apply with no clearance id or a malformed one, extra arguments: exit 2, nothing run.
#   2. list names the identity playbook; a name with a private values file stops while the file is missing.
#   3. check runs the playbook with --check --diff on the box's copy of the inventory: the Mac's ssh settings and proxmox group
#      are gone, the box's key and plain ssh are set, and the values file is named to the play.
#   4. apply runs the playbook without --check, never with realm replace, and logs the clearance id; a host labelled env dev
#      refuses before any run.
#  11. clients runs the identity playbook with tags secrets,clients, the values file, no realm replace and the one fixed client; it
#      never runs the operator, database or keycloak tags; apply is its own verb and needs a clearance id.
#  12. backup-status runs its read-only playbook with no tags, no extra variables and no values file, on the box's inventory copy.
#  15. certs runs the certs playbook with tag issue only, no values file and no extra variables; the inventory's three controller
#      paths (Cloudflare token, lab CA chain and key) are remapped to <keys>/prod; it stops while one of the three files is missing,
#      and when the inventory has issuing or the lab CA off (the role would then delete the issuers); apply needs a clearance id.
#  16. The k8s_certs role's argument spec renders every default, even under tag issue. Run for real (ansible-playbook, tag that matches no
#      task, connection local) against the inventory `check certs` builds, it passes: on the box it stopped at groups['proxmox'] | first
#      (k8s_certs_smoke_client), a group the box's inventory copy drops. A failed play also makes the wrapper return non-zero.
#  17. node-ports runs its one-task playbook with no tags and no extra variables; its output shows nodes as cp-N and wk-N and masks every
#      address, in the screen and in the log; the playbook and the task file it includes hold no Helm, kubectl, command, shell or delete task.
#  18. identity-admin-check runs its read-only playbook with no tags, no extra variables and no values file; apply is refused with no
#      run; the playbook asks for no Secret data (custom-columns over metadata only), has no write verb, and runs its one SELECT in a
#      read-only transaction.
#  19. identity-admin-recover runs its playbook with no tags, no extra variables and no values file, for check and for apply (with a
#      clearance id); apply without one is refused.
#  20. grow-root runs its playbook with no tags, no extra variables and no values file; its output shows nodes as cp-N and wk-N and
#      masks every address, in the screen and in the log; apply needs a clearance id.
#  21. ssh-ca-trust-worker, ssh-ca-trust-cp and ssh-ca-trust-undo run playbooks/ssh-ca-trust.yml (serial: 1) against k8s_workers,
#      k8s_control_plane and k8s_nodes respectively; the apply lanes fail closed when user-ca.pub is missing/empty or their target
#      group has no hosts, undo runs without user-ca.pub with ssh_ca_trust_remove=true, all three mask hostnames/IPs, and apply
#      requires a clearance id.
#   4c. apply takes a GitHub PR+SHA clearance id, pr-<PR number>-<7 to 40 lowercase hex>, and logs it; a malformed one
#      (PR 0, a non-hex SHA, uppercase, too short or long, none, a space) exits 2 and runs nothing.
#   5. log prints the run's own lines.
#   9. users runs the identity playbook with tags secrets,users, the values file, no realm replace and one fixed user; apply is its
#      own verb; it never runs the keycloak tag.
#   8. observability runs its playbook with its fixed tags and no extra variables.
#   7. gateway runs its own playbook with a fixed tag and no extra variables; gitops with fixed tags and only k8s_gitops_source_jellyfin_setup=false
#      (prod restores its own Jellyfin config), and its CA file for the sign-in is remapped to the box's copy; no values file; the install tag is not
#      a name; apply needs a clearance id for them too.
#  10. The Proxmox web names (proxmox_cert_names on the proxmox group's hosts or vars) reach the box's copy as a literal
#      k8s_identity_proxmox_hosts on k8s_nodes, so the identity render has the proxmox client; the group's logins and keys
#      still do not, and with no names no such variable is written.
#   6. An inventory that names a theme folder (a controller path) is remapped to <keys>/prod/identity-theme/<its name>; with no
#      login/theme.properties there the run stops before any playbook, and with it the run goes on.
# Usage: .github/hosts-check/tests/test_c1_ansible.sh   (needs python3 with PyYAML, flock)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

venv=$t/libexec/ansible-venv/bin
mkdir -p "$t/libexec"; cp hosts/ansible/roles/agent_box/files/prod-root-vars.py "$t/libexec/prod-root-vars.py"
mkdir -p "$t/bin" "$venv" "$t/keys/prod" "$t/work/state" "$t/work/central-hub" "$t/run"
ln -s "$(command -v python3)" "$venv/python3"
if ! command -v flock >/dev/null 2>&1; then
  cat > "$t/bin/flock" <<'S'
#!/usr/bin/env python3
import fcntl, sys
fd = int(sys.argv[-1])
flags = fcntl.LOCK_EX | (fcntl.LOCK_NB if "-n" in sys.argv[1:-1] else 0)
fcntl.flock(fd, flags)
S
  chmod +x "$t/bin/flock"
fi
cat > "$t/bin/git" <<'S'
#!/bin/bash
case "$*" in
  *"remote get-url"*) echo https://example.invalid/central-hub.git ;;
  clone*) mkdir -p "${@: -1}/.git" "${@: -1}/hosts/ansible/playbooks"; for pb in identity-admin-check identity-admin-recover identity gateway gitops observability certs backup-status backup-restore-test backup restore-inspect node-ports ntfy-restart grow-root; do : > "${@: -1}/hosts/ansible/playbooks/k8s-$pb.yml"; done; : > "${@: -1}/hosts/ansible/playbooks/ssh-ca-trust.yml" ;;
  *rev-parse*) echo abc1234 ;;
esac
exit 0
S
# shellcheck disable=SC2016
sed -n '/^cat > "\$venv\/ansible-inventory"/,/^EOF/p' .github/hosts-check/tests/test_openbao_prod.sh | sed "s/^EOF\$/EOF/" > "$t/inv-stub.sh"
bash -c "venv=$venv; $(cat "$t/inv-stub.sh")"
cat > "$venv/ansible-playbook" <<S
#!/bin/bash
echo "playbook \$*" >> $t/calls
cp "\${2%/}/hosts.yml" $t/seen-inventory.yml
echo "PLAY RECAP"
echo "    \"msg\": \"loki's delete would remove: nothing\""
S
chmod +x "$t/bin/git" "$venv/ansible-inventory" "$venv/ansible-playbook"
sed -e "s|^keys=.*|keys=$t/keys|" -e "s|^libexec=.*|libexec=$t/libexec|" -e "s|^work=.*|work=$t/work|" \
    -e "s|PATH=\$libexec/ansible-venv/bin:/usr/local/bin|PATH=\$libexec/ansible-venv/bin:$t/bin:/usr/local/bin|" \
    hosts/ansible/roles/agent_box/files/c1-ansible.sh > "$t/run/c1-ansible.sh"
if ! grep -q "^keys=$t/keys" "$t/run/c1-ansible.sh" || ! grep -q "identity.env" "$t/run/c1-ansible.sh"; then
  echo "FAIL the test could not point the wrapper at its folders"; exit 1
fi
run() { : > "$t/calls"; bash "$t/run/c1-ansible.sh" "$@" > "$t/out" 2>&1; rc=$?; out=$(cat "$t/out"); calls=$(cat "$t/calls"); }
inventory() { printf '%s\n' "$@" > "$t/keys/prod/inventory-hosts.yml"; }
prod_inv=("all:" "  children:" "    proxmox:" "      hosts:" "        pve-a: {ansible_host: 192.0.2.1}"
          "    k8s_nodes:" "      vars:" "        ansible_ssh_common_args: -o ProxyJump=root@192.0.2.1"
          "        ansible_ssh_private_key_file: /Users/someone/.ssh/id"
          "      children:" "        k8s_control_plane:" "          hosts:" "            cp-a: {ansible_host: 192.0.2.10}")
inventory "${prod_inv[@]}"
echo node-key > "$t/keys/prod-node-key"
echo '{"seal_node": "cp-a", "store_host": "bao.invalid", "box_cidr": "192.0.2.50/32", "admin_address": "192.0.2.60"}' > "$t/work/openbao-prod.json"
clr=cmsg_01X43rfNYp4H1dL1V2dkfkwNaaaaaaaaaaaaaaaaaaaaaa

r1=""
for args in "" "frob" "check" "check nope" "apply identity" "apply identity notanid" "list extra" "check identity extra"; do
  # shellcheck disable=SC2086
  run $args; r1+="$rc:${calls:-none} "
done
if [[ $r1 == "2:none 2:none 2:none 2:none 2:none 2:none 2:none 2:none " ]]; then ok "1. usage errors and unknown names, nothing run"; else bad "1. $r1"; fi

run list; l=$out
run check identity
if [[ $l == $'backup-check\nbackup-restore-test\nbackup-status\ncerts\nclients\ngateway\ngitops\ngrow-root\nidentity\nidentity-admin-check\nidentity-admin-recover\nidentity-values\nnode-ports\nntfy-restart\nobservability\nrestore-inspect\nssh-ca-trust-cp\nssh-ca-trust-undo\nssh-ca-trust-worker\nusers' && $rc -ne 0 && $out == *"identity.env is missing"* && -z $calls ]]; then ok "2. list; a missing values file stops the run"; else bad "2. $l $rc $out"; fi

echo "X=1" > "$t/keys/prod/identity.env"
ens='{"k8s_identity_ensure_clients":["proxmox"]}'
ens_c='{"k8s_identity_ensure_clients":["proxmox","openbao","opnsense","central-hub-app","homeassistant","mealie","headlamp","hill90-app","hub-mcp","vaultwarden"]}'   # the clients name also makes the store's, the firewall's, the Central Hub app's, Home Assistant's, Mealie's, Headlamp's, hill90-app's, hub-mcp's and Vaultwarden's sign-in clients
run check identity
seen=$(cat "$t/seen-inventory.yml" 2>/dev/null)
if [[ $rc -eq 0 && $calls == *"playbooks/k8s-identity.yml -e k8s_identity_values_file=$t/keys/prod/identity.env -e k8s_identity_realm_replace=false k8s_identity_secrets_store=openbao --tags all,clients -e $ens --check --diff" &&
      $seen != *ProxyJump* && $seen != */Users/* && $seen != *pve-a* && $seen == *"$t/keys/prod-node-key"* ]]; then
  ok "3. check: --check --diff on the box's copy of the inventory"
else bad "3. $rc [$calls] $out"; fi

run apply identity "$clr"
if [[ $rc -eq 0 && $calls != *--check* && $calls == *"playbooks/k8s-identity.yml -e k8s_identity_values_file="* && $calls == *"-e k8s_identity_realm_replace=false k8s_identity_secrets_store=openbao"* && $calls == *"--tags all,clients"* && $calls == *"$ens"* && $out == *"clearance $clr"* ]]; then
  ok "4a. apply: no --check, the clearance id logged"
else bad "4a. $rc [$calls] $out"; fi
inventory "${prod_inv[@]}" "            cp-b: {ansible_host: 192.0.2.11, k8s_gitops_cluster_labels: {env: dev}}"
run apply identity "$clr"
if [[ $rc -ne 0 && -z $calls && $out == *"not prod"* ]]; then ok "4b. a host labelled env dev refuses before any run"; else bad "4b. $rc [$calls] $out"; fi

inventory "${prod_inv[@]}"
r4c=""
for id in pr-1072-8abe28c6 pr-1072-8abe28c637c55b0f826438e4ac0fd264b23e2d6d; do
  run apply identity "$id"; [[ $rc -eq 0 && -n $calls && $out == *"clearance $id"* ]] && r4c+="ok " || r4c+="$id:$rc "
done
for id in pr-0-abcdef0 pr-1072-xyz pr-1072-8ABE28C6 pr-1072-8abe28 pr-1072-8abe28c637c55b0f826438e4ac0fd264b23e2d6d0 pr-01072-8abe28c6 pr--8abe28c6 none "pr-1072-8abe28c6 " " pr-1072-8abe28c6" "pr-1072 8abe28c6" ""; do
  run apply identity "$id"; [[ $rc -eq 2 && -z $calls ]] && r4c+="2 " || r4c+="[$id]:$rc "
done
if [[ $r4c == "ok ok 2 2 2 2 2 2 2 2 2 2 2 2 " ]]; then ok "4c. apply takes pr-<PR>-<SHA> clearance ids and logs them; malformed ones exit 2, nothing run"; else bad "4c. $r4c"; fi

inventory "${prod_inv[@]}"
run check identity; run log
if [[ $rc -eq 0 && $out == *"c1-ansible: check identity at central-hub abc1234"* && $out == *"PLAY RECAP"* && $out == *"delete would remove: nothing"* ]]; then ok "5. log prints the run's own lines, and the delete-would-remove lines"; else bad "5. $rc $out"; fi

inventory "all:" "  children:" "    k8s_nodes:" "      vars:" "        k8s_identity_theme_dir: /Users/someone/branding/example-theme/" "      children:" "        k8s_control_plane:" "          hosts:" "            cp-a: {ansible_host: 192.0.2.10}"
run check identity; r6a="$rc:${calls:-none}:$out"
mkdir -p "$t/keys/prod/identity-theme/example-theme/login"; echo "parent=keycloak.v2" > "$t/keys/prod/identity-theme/example-theme/login/theme.properties"
run check identity; seen=$(cat "$t/seen-inventory.yml" 2>/dev/null)
if [[ $r6a == 1:none:*"no login/theme.properties on the box"* && $r6a == *"$t/keys/prod/identity-theme/example-theme"* ]] &&
   [[ $rc -eq 0 && $seen == *"k8s_identity_theme_dir: $t/keys/prod/identity-theme/example-theme"* && $seen != */Users/* ]]; then
  ok "6. the theme folder is remapped to the box's copy; a missing copy stops the run first"
else bad "6. [$r6a] $rc [$calls] $out"; fi
inventory "${prod_inv[@]}"
run check gateway; g1=$calls
run check gitops; g2=$calls
run apply gateway "$clr"; g3=$calls; g3rc=$rc
run apply gitops "$clr"; g4=$calls; g4o=$out
if [[ $g1 == *"playbooks/k8s-gateway.yml --tags gateway --check --diff" && $g1 != *" -e "* &&
      $g2 == *"playbooks/k8s-gitops.yml -e k8s_gitops_source_jellyfin_setup=false --tags source,ui,sso --check --diff" &&
      $g3rc -eq 0 && $g3 == *"playbooks/k8s-gateway.yml --tags gateway" && $g3 != *--check* &&
      $g4 == *"playbooks/k8s-gitops.yml -e k8s_gitops_source_jellyfin_setup=false --tags source,ui,sso" && $g4 != *--check* && $g4o == *"clearance $clr"* ]]; then
  ok "7a. gateway: own playbook, fixed tag, no extra variables; gitops: fixed tags and only jellyfin setup off (prod restores its own Jellyfin config); apply is its own verb"
else bad "7a. [$g1] [$g2] [$g3] [$g4]"; fi
# 7c: the sign-in's CA file names a path on the controller; the box's copy is <keys>/prod/lab-ca/root.crt (rebuild-prod.sh maps it the same way).
inventory "all:" "  children:" "    k8s_nodes:" "      vars:" "        k8s_gitops_sso: true" "        k8s_gitops_sso_root_ca_file: ~/.config/central-hub/lab-ca/root.crt" "      children:" "        k8s_control_plane:" "          hosts:" "            cp-a: {ansible_host: 192.0.2.10}"
run check gitops; seen=$(cat "$t/seen-inventory.yml" 2>/dev/null)
if [[ $rc -eq 0 && $seen == *"k8s_gitops_sso_root_ca_file: $t/keys/prod/lab-ca/root.crt"* && $seen != *".config/central-hub"* && $seen == *"k8s_gitops_sso: true"* ]]; then
  ok "7c. the sign-in's CA file is remapped to the box's copy under <keys>/prod/lab-ca; the sso switch is kept as the inventory has it"
else bad "7c. $rc [$calls] $out | $seen"; fi
# 7d: the root Application's variables come from the box's store settings, the same as prod's rebuild passes them (prod-root-vars.py): without
# them `check gitops` plans to drop the admin address, the notebook runner and the stable local-path folders. A value the Mac's inventory
# holds for them is replaced; `gitops` without the settings stops; another name without them still runs.
inventory "${prod_inv[@]}" "        k8s_gitops_source_notebook_runner: false" "        k8s_gitops_source_openbao_admin_address: 10.9.9.9"
run check gitops; seen=$(cat "$t/seen-inventory.yml" 2>/dev/null)
mv "$t/work/openbao-prod.json" "$t/work/openbao-prod.json.off"
run check gitops; nr=$rc no=$out
run check gateway; gr=$rc
mv "$t/work/openbao-prod.json.off" "$t/work/openbao-prod.json"
if [[ $seen == *"k8s_gitops_source_openbao_in_cluster: true"* && $seen == *"k8s_gitops_source_notebook_runner: true"* &&
      $seen == *"k8s_gitops_source_openbao_seal_node: cp-a"* && $seen == *"k8s_gitops_source_openbao_store_host: bao.invalid"* &&
      $seen == *"k8s_gitops_source_openbao_box_cidr: 192.0.2.50/32"* && $seen == *"k8s_gitops_source_openbao_admin_address: 192.0.2.60"* &&
      $seen == *"k8s_gitops_source_local_path_stable_folders: true"* && $seen != *"10.9.9.9"* &&
      $nr -ne 0 && $no == *"settings"*"are missing"* && $gr -eq 0 ]]; then
  ok "7d. gitops: the root's variables (store, seal node, box address, admin address, notebook runner, stable folders) are the box's own, as in prod's rebuild; no settings stops gitops only"
else bad "7d. $rc | $nr $no | $gr | $seen"; fi
inventory "${prod_inv[@]}"
r7=""
for args in "check k8s-certs" "apply certs" "check gitops-install" "apply gateway" "apply gitops badid" "apply certs notanid"; do
  # shellcheck disable=SC2086
  run $args; r7+="$rc:${calls:-none} "
done
if [[ $r7 == "2:none 2:none 2:none 2:none 2:none 2:none " ]]; then ok "7b. k8s-certs and install are not names; apply needs a clearance id"; else bad "7b. $r7"; fi
run check backup-status; b1=$calls; b1rc=$rc
if [[ $b1rc -eq 0 && $b1 == *"playbooks/k8s-backup-status.yml --check --diff" && $b1 != *" -e "* && $b1 != *--tags* ]]; then
  ok "12. backup-status: its own playbook, no tags, no extra variables"
else bad "12. $b1rc [$b1]"; fi
grep -q "check_mode: false" hosts/ansible/playbooks/k8s-backup-status.yml && ! grep -E "^\s+(ansible.builtin.(copy|file|template|systemd|service|lineinfile)):" hosts/ansible/playbooks/k8s-backup-status.yml >/dev/null \
  && ok "12b. the playbook only reads: every command task is check_mode false and none writes a file or service" || bad "12b. the playbook writes"
echo stale-key > "$t/work/c1-ansible/known_hosts" 2>/dev/null || { mkdir -p "$t/work/c1-ansible"; echo stale-key > "$t/work/c1-ansible/known_hosts"; }
run check restore-inspect; i1=$calls; i1rc=$rc; k1=$(ls "$t/work/c1-ansible/known_hosts" 2>/dev/null)
printf '%s\n' 36fe4321aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa > "$t/work/state/prod-restore-pin"
run check restore-inspect; i2=$calls
rm -f "$t/work/state/prod-restore-pin"
if [[ $i1rc -eq 0 && $i1 == *"playbooks/k8s-restore-inspect.yml --check --diff" && $i1 != *" -e "* && $i1 != *--tags* && -z $k1 &&
      $i2 == *"-e restore_inspect_snapshot=36fe4321aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"* ]]; then
  ok "12c. restore-inspect: its own playbook, no tags, starts from no known hosts, takes the restore pin as the snapshot when the box holds one"
else bad "12c. $i1rc [$i1] [$k1] [$i2]"; fi
grep -q "check_mode: false" hosts/ansible/playbooks/k8s-restore-inspect.yml && ! grep -E "^\s+(ansible.builtin.(copy|file|template|systemd|service|lineinfile)):" hosts/ansible/playbooks/k8s-restore-inspect.yml >/dev/null \
  && ok "12d. the restore-inspect playbook only reads" || bad "12d. the restore-inspect playbook writes"
run check backup-restore-test; r1=$calls; run apply backup-restore-test "$clr"; r2=$calls; r2rc=$rc
if [[ $r1 == *"playbooks/k8s-backup-restore-test.yml --check --diff" && $r2rc -eq 0 && $r2 == *"playbooks/k8s-backup-restore-test.yml" && $r2 != *--check* && $r1$r2 != *" -e "* && $r1$r2 != *--tags* ]]; then
  ok "13. backup-restore-test: own playbook, no tags or extra variables, check starts nothing, apply needs a clearance id"
else bad "13. [$r1] [$r2]"; fi
run apply backup-restore-test; [[ $rc -eq 2 && -z $calls ]] && ok "13b. apply backup-restore-test without a clearance id runs nothing" || bad "13b. $rc [$calls]"
cat > "$t/bin/ssh" <<'S'
#!/bin/bash
echo "ssh $*" >> "$SSH_LOG"
case "${*: -1}" in *"cat /etc/central-hub/backup-ssh/known_hosts") echo "c1-backup-target ssh-ed25519 AAAAfakehostkey" ;; *) exit 1 ;; esac
S
chmod +x "$t/bin/ssh"; export SSH_LOG="$t/sshcalls"; : > "$SSH_LOG"
run check backup-check; bc1=$calls; bc1rc=$rc; bc1out=$out
run apply backup-check "$clr"; bc2rc=$rc bc2=$calls
if [[ $bc1rc -eq 0 && $bc1 == *"playbooks/k8s-backup.yml"* && $bc1 == *"-e k8s_backup_env_file=$t/keys/c1-backup.env"* && $bc1 == *"--check --diff" &&
      $bc2rc -eq 2 && -z $bc2 && $(grep -c 'k8s_backup_sftp_seed_dir: .*/backup-check-seed' "$t/seen-inventory.yml") -ge 1 &&
      $bc1out == *"pinned host key was read from 1 node(s) (public keys only)"* && $bc1out == *"the host address was NOT found"* &&
      $(cat "$t/work/state/backup-check-seed/cp-a.known_hosts") == "c1-backup-target ssh-ed25519 AAAAfakehostkey" &&
      $(grep -c 'cat /etc/central-hub/backup-ssh/id_ed25519\|\.pub' "$SSH_LOG") -eq 0 ]]; then
  ok "14. backup-check: the backup playbook in check mode with the box's own env file and the seed folder; apply is refused"
else bad "14. $bc1rc [$bc1] $bc2rc [$bc2]"; fi
run check identity-admin-check; ia1=$calls; ia1rc=$rc
run apply identity-admin-check "$clr"; ia2rc=$rc ia2=$calls
pbf=hosts/ansible/playbooks/k8s-identity-admin-check.yml
if [[ $ia1rc -eq 0 && $ia1 == *"playbooks/k8s-identity-admin-check.yml --check --diff" && $ia1 != *"--tags"* && $ia1 != *" -e "* &&
      $ia2rc -eq 2 && -z $ia2 && $(grep -c "custom-columns=NAME:.metadata.name,CREATED:.metadata.creationTimestamp" $pbf) -eq 2 &&
      $(grep -c "'get', 'secret'" $pbf) -eq 1 && $(grep -c "'get'\|'exec'" $pbf) -eq 3 &&
      $(grep -c -E "'(apply|create|delete|patch|replace|edit|annotate|label|rollout|scale|set|cp)'|-o', *'(yaml|json)'|jsonpath|\.data" $pbf) -eq 0 &&
      $(grep -c "PGOPTIONS=.*default_transaction_read_only=on" $pbf) -eq 1 && $(grep -c -i -E "password|credential|secret_data|salt|hash" <(sed -n '/admin_check_sql:/,/admin_check_psql:/p' $pbf)) -eq 0 ]]; then
  ok "18. identity-admin-check: read-only playbook, check only, metadata-only reads, one SELECT in a read-only transaction; apply refused"
else bad "18. $ia1rc [$ia1] $ia2rc [$ia2]"; fi
run check identity-admin-recover; ir1=$calls; ir1rc=$rc
run apply identity-admin-recover; ir2rc=$rc ir2=$calls
run apply identity-admin-recover "$clr"; ir3rc=$rc ir3=$calls
if [[ $ir1rc -eq 0 && $ir1 == *"playbooks/k8s-identity-admin-recover.yml --check --diff" && $ir1 != *"--tags"* && $ir1 != *" -e "* &&
      $ir2rc -eq 2 && -z $ir2 && $ir3rc -eq 0 && $ir3 == *"playbooks/k8s-identity-admin-recover.yml" && $ir3 != *"--check"* && $ir3 != *"--tags"* && $ir3 != *" -e "* ]]; then
  ok "19. identity-admin-recover: own playbook, no tags or variables; apply needs a clearance id"
else bad "19. $ir1rc [$ir1] $ir2rc [$ir2] $ir3rc [$ir3]"; fi
run check observability; o1=$calls
run apply observability "$clr"; o2=$calls; o2rc=$rc; o2o=$out
if [[ $o1 == *"playbooks/k8s-observability.yml --tags metrics_server,metrics,logs,route,proof --check --diff" && $o1 != *" -e "* &&
      $o2rc -eq 0 && $o2 == *"playbooks/k8s-observability.yml --tags metrics_server,metrics,logs,route,proof" && $o2 != *--check* && $o2o == *"clearance $clr"* ]]; then
  ok "8. observability: own playbook, fixed tags, no extra variables, apply is its own verb"
else bad "8. [$o1] [$o2]"; fi
run check users; u1=$calls; u1rc=$rc
run apply users "$clr"; u2=$calls; u2rc=$rc; u2o=$out
uj='{"k8s_identity_ensure_users":["signin-test"]}'
if [[ $u1rc -eq 0 && $u1 == *"playbooks/k8s-identity.yml -e k8s_identity_values_file=$t/keys/prod/identity.env -e k8s_identity_realm_replace=false k8s_identity_secrets_store=openbao --tags secrets,users -e $uj --check --diff" &&
      $u2rc -eq 0 && $u2 == *"--tags secrets,users -e $uj" && $u2 != *--check* && $u2 != *keycloak* && $u2 != *all* && $u2o == *"clearance $clr"* ]]; then
  ok "9. users: identity playbook, tags secrets,users, one fixed user, no realm replace, apply is its own verb"
else bad "9. [$u1] [$u2]"; fi
# 9c: enabled opt-in agent users in the prod inventory are appended to k8s_identity_ensure_users without touching sudoers
inventory "all:" "  children:" "    k8s_nodes:" "      vars:" "        k8s_identity_vps_agent_enabled: true" "      children:" "        k8s_control_plane:" "          hosts:" "            cp-a: {ansible_host: 192.0.2.10}"
run check users; u3=$calls; u3rc=$rc
inventory "all:" "  children:" "    k8s_nodes:" "      vars:" "        k8s_identity_jumpbox_agent_enabled: true" "      children:" "        k8s_control_plane:" "          hosts:" "            cp-a: {ansible_host: 192.0.2.10}"
run check users; u4=$calls; u4rc=$rc
inventory "all:" "  children:" "    k8s_nodes:" "      vars:" "        k8s_identity_vps_agent_enabled: true" "        k8s_identity_jumpbox_agent_enabled: true" "        k8s_identity_jumpbox_agent_username: bot-jumpbox" "      children:" "        k8s_control_plane:" "          hosts:" "            cp-a: {ansible_host: 192.0.2.10}"
run apply users "$clr"; u5=$calls; u5rc=$rc
inventory "all:" "  children:" "    k8s_nodes:" "      vars:" "        k8s_identity_vps_agent_enabled: true" "        k8s_identity_vps_agent_username: BadUser" "      children:" "        k8s_control_plane:" "          hosts:" "            cp-a: {ansible_host: 192.0.2.10}"
run check users; u6=$calls; u6rc=$rc; u6o=$out
inventory "all:" "  children:" "    k8s_nodes:" "      vars:" "        k8s_identity_vps_agent_enabled: true" "        k8s_identity_vps_agent_username: bot-one" "        k8s_identity_jumpbox_agent_enabled: true" "        k8s_identity_jumpbox_agent_username: bot_one" "      children:" "        k8s_control_plane:" "          hosts:" "            cp-a: {ansible_host: 192.0.2.10}"
run check users; u7=$calls; u7rc=$rc; u7o=$out
inventory "${prod_inv[@]}"
if [[ $u3rc -eq 0 && $u3 == *'--tags secrets,users -e {"k8s_identity_ensure_users":["signin-test","agent-vps"]}'* &&
      $u4rc -eq 0 && $u4 == *'--tags secrets,users -e {"k8s_identity_ensure_users":["signin-test","agent-jumpbox"]}'* &&
      $u5rc -eq 0 && $u5 == *'--tags secrets,users -e {"k8s_identity_ensure_users":["signin-test","agent-vps","bot-jumpbox"]}'* &&
      $u6rc -ne 0 && -z $u6 && $u6o == *"not a valid agent username"* &&
      $u7rc -ne 0 && -z $u7 && $u7o == *"PASSWORD_* key"* ]]; then
  ok "9c. users: dynamically includes enabled agent-vps and agent-jumpbox users from inventory and refuses invalid or colliding names"
else bad "9c. $u3rc [$u3] | $u4rc [$u4] | $u5rc [$u5] | $u6rc [$u6o] | $u7rc [$u7o]"; fi
echo "X=1" > "$t/keys/prod/identity.env"
inventory "all:" "  children:" "    proxmox:" "      vars: {proxmox_cert_names: [pve.vars.example.test]}" "      hosts:" "        pve-a: {ansible_host: 192.0.2.1, proxmox_cert_names: [pve.host.example.test, pve.vars.example.test], ansible_ssh_common_args: -o ProxyJump=root@192.0.2.1}" \
          "    k8s_nodes:" "      vars:" "        k8s_identity_proxmox_hosts: \"{{ hostvars['proxmox_host'].proxmox_cert_names }}\"" "      children:" "        k8s_control_plane:" "          hosts:" "            cp-a: {ansible_host: 192.0.2.10}"
run check identity; seen=$(cat "$t/seen-inventory.yml" 2>/dev/null)
names=$(python3 -I -c 'import sys, yaml; d = yaml.safe_load(open(sys.argv[1])); print(d["all"]["children"]["k8s_nodes"]["vars"]["k8s_identity_proxmox_hosts"])' "$t/seen-inventory.yml" 2>&1)
if [[ $rc -eq 0 && $names == "['pve.host.example.test', 'pve.vars.example.test']" && $seen != *pve-a* && $seen != *ProxyJump* && $seen != *hostvars* &&
      $out == *"2 Proxmox web names"* && $out != *example.test* ]]; then
  ok "10a. the Proxmox web names reach k8s_nodes as a literal, nothing else of the group does, and only a count is printed"
else bad "10a. $rc [$names] $out"; fi
inventory "${prod_inv[@]}"
run check identity; seen=$(cat "$t/seen-inventory.yml" 2>/dev/null)
if [[ $rc -eq 0 && $seen != *k8s_identity_proxmox_hosts* && $out != *"Proxmox web names"* ]]; then ok "10b. no names in the proxmox group: no variable written"; else bad "10b. $rc $out"; fi
run check clients; c1=$calls; c1rc=$rc
run apply clients "$clr"; c2=$calls; c2rc=$rc; c2o=$out
run apply clients; c3rc=$rc; c3=$calls
run check identity-values; iv1rc=$rc; iv1=$calls
run apply identity-values "$clr"; iv2rc=$rc; iv2=$calls
run apply identity-values; iv3rc=$rc; iv3=$calls
if [[ $iv1rc -eq 2 && -z $iv1 && $iv2rc -eq 0 && $iv2 == *"playbooks/k8s-identity.yml -e k8s_identity_values_file=$t/keys/prod/identity.env --tags always" && $iv2 != *--check* &&
      $iv2 != *clients* && $iv2 != *secrets* && $iv3rc -ne 0 && -z $iv3 ]]; then
  ok "11c. identity-values: identity playbook, tags always only (the values file's missing keys), no check, apply needs a clearance id"
else bad "11c. $iv1rc [$iv1] $iv2rc [$iv2] $iv3rc"; fi
if [[ $c1rc -eq 0 && $c1 == *"playbooks/k8s-identity.yml -e k8s_identity_values_file=$t/keys/prod/identity.env -e k8s_identity_realm_replace=false k8s_identity_secrets_store=openbao --tags secrets,clients -e $ens_c --check --diff" &&
      $c2rc -eq 0 && $c2 == *"--tags secrets,clients -e $ens_c" && $c2 != *--check* && $c2 != *keycloak* && $c2 != *operator* && $c2 != *database* && $c2 != *all* &&
      $c2o == *"clearance $clr"* && $c3rc -eq 2 && -z $c3 ]]; then
  ok "11. clients: identity playbook, tags secrets,clients, one fixed client, no realm replace, apply needs a clearance id"
else bad "11. [$c1] [$c2] $c3rc"; fi
rm -f "$t/keys/prod/identity.env"
run check users
if [[ $rc -ne 0 && $out == *"identity.env is missing"* && -z $calls ]]; then ok "9b. users stops while the values file is missing"; else bad "9b. $rc $out"; fi
# 15: certs
certs_inv=("all:" "  children:" "    k8s_nodes:" "      vars:" "        k8s_certs_issue: true" "        k8s_certs_lab_ca: true" "        k8s_certs_zone: example.test" "        k8s_certs_acme_email: ops@example.test" "        k8s_certs_gateway_address: 192.0.2.5"
           "        k8s_certs_cloudflare_token_file: ~/.config/central-hub/cf.txt" "        k8s_certs_lab_ca_cert_file: ~/.config/central-hub/lab-ca/chain.crt"
           "        k8s_certs_lab_ca_key_file: ~/.config/central-hub/lab-ca/key" "      children:" "        k8s_control_plane:" "          hosts:" "            cp-a: {ansible_host: 192.0.2.10}")
inventory "${certs_inv[@]}"
run check certs; k1rc=$rc k1o=$out
mkdir -p "$t/keys/prod/lab-ca"; echo t > "$t/keys/prod/cloudflare-dns01-token.txt"; echo c > "$t/keys/prod/lab-ca/c1-intermediate-chain.crt"; echo k > "$t/keys/prod/lab-ca/c1-intermediate.key"
run check certs; k2rc=$rc k2=$calls seen=$(cat "$t/seen-inventory.yml" 2>/dev/null)
run apply certs "$clr"; k3rc=$rc k3=$calls
run apply certs; k4rc=$rc
inventory "${certs_inv[@]/k8s_certs_issue: true/k8s_certs_issue: false}"
run check certs; k5rc=$rc k5=$calls k5o=$out
if [[ $k1rc -ne 0 && $k1o == *"is missing"* &&
      $k2rc -eq 0 && $k2 == *"playbooks/k8s-certs.yml --tags issue --check --diff" && $k2 != *" -e "* &&
      $seen == *"k8s_certs_cloudflare_token_file: $t/keys/prod/cloudflare-dns01-token.txt"* && $seen == *"k8s_certs_lab_ca_cert_file: $t/keys/prod/lab-ca/c1-intermediate-chain.crt"* &&
      $seen == *"k8s_certs_lab_ca_key_file: $t/keys/prod/lab-ca/c1-intermediate.key"* && $seen != *".config/central-hub"* &&
      $k3rc -eq 0 && $k3 == *"playbooks/k8s-certs.yml --tags issue" && $k3 != *--check* && $k4rc -eq 2 &&
      $k5rc -ne 0 && -z $k5 && $k5o == *"never does"* ]]; then
  ok "15. certs: tag issue only, the three files remapped to the box's copies, stops on a missing file or issuing off, apply needs a clearance id"
else bad "15. $k1rc [$k1o] $k2rc [$k2] $k3rc [$k3] $k4rc $k5rc [$k5o]"; fi

# 16: the role's argument spec against the inventory the wrapper builds (real ansible-playbook, no stub), and the wrapper's return code on a failed play
inventory "${certs_inv[@]}"
run check certs
cp "$t/seen-inventory.yml" "$t/arg-inv.yml"; mkdir -p "$t/arg-inv"; cp "$t/arg-inv.yml" "$t/arg-inv/hosts.yml"
printf '%s\n' "- hosts: k8s_control_plane[0]" "  gather_facts: false" "  connection: local" "  roles: [k8s_certs]" > "$t/arg-play.yml"
argout=$(cd hosts/ansible && ANSIBLE_ROLES_PATH=roles ANSIBLE_HOME="$t/ahome" ansible-playbook -i "$t/arg-inv/" "$t/arg-play.yml" --tags no-such-tag 2>&1); argrc=$?
cat > "$venv/ansible-playbook" <<S
#!/bin/bash
echo "FAILED stub"; exit 2
S
run check certs; failrc=$rc
if [[ $argrc -eq 0 && $argout == *"failed=0"* && $failrc -ne 0 ]]; then
  ok "16. the k8s_certs argument spec passes against the wrapper's inventory (real ansible); a failed play makes the wrapper return non-zero"
else bad "16. $argrc [${argout: -600}] failrc=$failrc"; fi
# 17: node-ports
np_inv=("all:" "  children:" "    k8s_nodes:" "      children:" "        k8s_control_plane:" "          hosts:" "            cp-zz.lab.example: {ansible_host: 192.0.2.10}"
        "        k8s_workers:" "          hosts:" "            wk-aa.lab.example: {ansible_host: 192.0.2.11}")
inventory "${np_inv[@]}"
echo '{"seal_node": "cp-zz.lab.example", "store_host": "bao.invalid"}' > "$t/work/openbao-prod.json"
cat > "$venv/ansible-playbook" <<S
#!/bin/bash
echo "playbook \$*" >> $t/calls
echo "changed: [cp-zz.lab.example] => (item=9100/tcp)"
echo "ok: [wk-aa.lab.example] => (item=9100/tcp)"
echo "fatal: [198.51.100.7]: UNREACHABLE (192.0.2.10 and 192.0.2.110)"
S
run check node-ports; n1rc=$rc n1=$calls n1o=$out; n1log=$(cat "$t/work/c1-ansible/logs/"run-*.log)
run apply node-ports "$clr"; n2rc=$rc n2=$calls
run apply node-ports; n3rc=$rc
pb=hosts/ansible/playbooks/k8s-node-ports.yml; tf=hosts/ansible/roles/k8s_node/tasks/ports.yml
if [[ $n1rc -eq 0 && $n1 == *"playbooks/k8s-node-ports.yml --check --diff" && $n1 != *" -e "* && $n1 != *--tags* &&
      $n1o == *"changed: [cp-1] => (item=9100/tcp)"* && $n1o == *"ok: [wk-1] => (item=9100/tcp)"* && $n1o == *"fatal: [<ip>]: UNREACHABLE (cp-1 and <ip>)"* &&
      $n1o != *"192.0.2."* && $n1o != *"198.51"* && $n1o != *"lab.example"* && $n1log != *"192.0.2."* && $n1log != *"lab.example"* &&
      $n2rc -eq 0 && $n2 == *"playbooks/k8s-node-ports.yml" && $n2 != *--check* && $n3rc -eq 2 ]]; then
  ok "17. node-ports: its own playbook, no tags or variables; cp-N and wk-N for the nodes, other addresses masked, in the screen and the log; apply needs a clearance id"
else bad "17. $n1rc [$n1] [$n1o] [$n1log] $n2rc [$n2] $n3rc"; fi
code=$(grep -hv '^ *#' "$pb" "$tf")
if ! grep -qiE 'helm|kubectl|ansible.builtin.(command|shell|raw|script)|delete|state: absent' <<< "$code" && grep -q "ansible.posix.firewalld" "$tf" &&
   [[ $(grep -c "^    - name:\|^  - name:" "$pb") -eq 1 ]]; then
  ok "17b. the node-ports playbook and its task file hold no Helm, kubectl, command, shell or delete task: one include of the firewalld task file"
else bad "17b. the node-ports play holds more than the firewalld task"; fi
# 20: grow-root (the node-ports inventory and output masking)
inventory "${np_inv[@]}"
cat > "$venv/ansible-playbook" <<S
#!/bin/bash
echo "playbook \$*" >> $t/calls
echo "ok: [cp-zz.lab.example] => {\"msg\": [\"grow-root: BEFORE / (xfs on /dev/sda4) file system 20GiB, device 20GiB, disk /dev/sda 40GiB\"]}"
echo "changed: [wk-aa.lab.example] (192.0.2.11, 198.51.100.7)"
S
run check grow-root; gr1rc=$rc gr1=$calls gr1o=$out; gr1log=$(cat "$(find "$t/work/c1-ansible/logs" -name 'run-*.log' | sort | tail -n 1)")
run apply grow-root "$clr"; gr2rc=$rc gr2=$calls
run apply grow-root; gr3rc=$rc gr3=$calls
if [[ $gr1rc -eq 0 && $gr1 == *"playbooks/k8s-grow-root.yml --check --diff" && $gr1 != *" -e "* && $gr1 != *--tags* &&
      $gr1o == *"ok: [cp-1] => "*"BEFORE / (xfs on /dev/sda4)"* && $gr1o == *"changed: [wk-1] (wk-1, <ip>)"* &&
      $gr1o != *"192.0.2."* && $gr1o != *"198.51"* && $gr1o != *"lab.example"* && $gr1log != *"192.0.2."* && $gr1log != *"lab.example"* &&
      $gr2rc -eq 0 && $gr2 == *"playbooks/k8s-grow-root.yml" && $gr2 != *--check* && $gr2 != *" -e "* && $gr3rc -eq 2 && -z $gr3 ]]; then
  ok "20. grow-root: its own playbook, no tags or variables; cp-N and wk-N for the nodes, addresses masked, in the screen and the log; apply needs a clearance id"
else bad "20. $gr1rc [$gr1] [$gr1o] [$gr1log] $gr2rc [$gr2] $gr3rc"; fi
run check ntfy-restart; n1=$calls; n1rc=$rc
if [[ $n1rc -eq 0 && $n1 == *"playbooks/k8s-ntfy-restart.yml --check --diff" && $n1 != *" -e "* && $n1 != *--tags* ]]; then
  ok "18. ntfy-restart: its own playbook, no tags, no extra variables"
else bad "18. $n1rc [$n1]"; fi
nr=hosts/ansible/playbooks/k8s-ntfy-restart.yml
nc=$(grep -v '^ *#' "$nr")
if [[ $(grep -c "'rollout', 'restart'" <<< "$nc") -eq 1 ]] && ! grep -qiE "delete|state: absent|'get', 'secret|-o', '(yaml|json)|jsonpath" <<< "$nc"; then
  ok "18b. the ntfy-restart playbook has one restart, no delete, and no read of a Secret's data"
else bad "18b. the ntfy-restart playbook does more than restart or reads data"; fi

# 21: ssh-ca-trust-worker, ssh-ca-trust-cp, ssh-ca-trust-undo
inventory "${np_inv[@]}"
cat > "$venv/ansible-playbook" <<S
#!/bin/bash
echo "playbook \$*" >> $t/calls
echo "changed: [wk-aa.lab.example] (192.0.2.11)"
echo "ok: [cp-zz.lab.example] (192.0.2.10, 198.51.100.7)"
S
# 21a: missing and empty user-ca.pub fail closed before ansible-playbook runs
rm -rf "$t/keys/prod/ssh-ca"
run check ssh-ca-trust-worker; sw_miss_rc=$rc sw_miss_calls=$calls sw_miss_out=$out
run check ssh-ca-trust-cp; sc_miss_rc=$rc sc_miss_calls=$calls sc_miss_out=$out
mkdir -p "$t/keys/prod/ssh-ca"
: > "$t/keys/prod/ssh-ca/user-ca.pub"
run check ssh-ca-trust-worker; sw_empty_rc=$rc sw_empty_calls=$calls sw_empty_out=$out
if [[ $sw_miss_rc -ne 0 && -z $sw_miss_calls && $sw_miss_out == *"user-ca.pub is missing"* &&
      $sc_miss_rc -ne 0 && -z $sc_miss_calls && $sc_miss_out == *"user-ca.pub is missing"* &&
      $sw_empty_rc -ne 0 && -z $sw_empty_calls && $sw_empty_out == *"user-ca.pub is missing"* ]]; then
  ok "21a. ssh-ca-trust-worker and ssh-ca-trust-cp refuse when user-ca.pub is missing or empty"
else bad "21a. $sw_miss_rc [$sw_miss_out] | $sc_miss_rc [$sc_miss_out] | $sw_empty_rc [$sw_empty_out]"; fi

# 21b: empty target group fails closed
echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKeyExample test-ca" > "$t/keys/prod/ssh-ca/user-ca.pub"
inventory "all:" "  children:" "    k8s_nodes:" "      children:" "        k8s_control_plane:" "          hosts:" "            cp-zz.lab.example: {ansible_host: 192.0.2.10}"
run check ssh-ca-trust-worker; sw_nogrp_rc=$rc sw_nogrp_calls=$calls sw_nogrp_out=$out
echo '{"seal_node": "wk-aa.lab.example", "store_host": "bao.invalid"}' > "$t/work/openbao-prod.json"
inventory "all:" "  children:" "    k8s_nodes:" "      children:" "        k8s_workers:" "          hosts:" "            wk-aa.lab.example: {ansible_host: 192.0.2.11}"
run check ssh-ca-trust-cp; sc_nogrp_rc=$rc sc_nogrp_calls=$calls sc_nogrp_out=$out
echo '{"seal_node": "cp-zz.lab.example", "store_host": "bao.invalid"}' > "$t/work/openbao-prod.json"
if [[ $sw_nogrp_rc -ne 0 && -z $sw_nogrp_calls && $sw_nogrp_out == *"no k8s_workers hosts"* &&
      $sc_nogrp_rc -ne 0 && -z $sc_nogrp_calls && $sc_nogrp_out == *"no k8s_control_plane hosts"* ]]; then
  ok "21b. ssh-ca-trust-worker and ssh-ca-trust-cp refuse when their target inventory group is empty"
else bad "21b. $sw_nogrp_rc [$sw_nogrp_out] | $sc_nogrp_rc [$sc_nogrp_out]"; fi

# 21c: worker & cp check/apply, output masking, and clearance-id enforcement
rm -f "$t/work/c1-ansible/logs/"run-*.log
inventory "${np_inv[@]}"
run check ssh-ca-trust-worker; sw1rc=$rc sw1=$calls sw1o=$out; sw1log=$(cat "$(find "$t/work/c1-ansible/logs" -name 'run-*.log' | sort | tail -n 1)")
run apply ssh-ca-trust-worker "$clr"; sw2rc=$rc sw2=$calls sw2o=$out
run apply ssh-ca-trust-worker; sw3rc=$rc sw3=$calls
run check ssh-ca-trust-cp; sc1rc=$rc sc1=$calls sc1o=$out
run apply ssh-ca-trust-cp "$clr"; sc2rc=$rc sc2=$calls sc2o=$out
run apply ssh-ca-trust-cp; sc3rc=$rc sc3=$calls
if [[ $sw1rc -eq 0 && $sw1 == *"playbooks/ssh-ca-trust.yml -e ssh_ca_trust_user_ca_file=$t/keys/prod/ssh-ca/user-ca.pub -e ssh_ca_trust_hosts=k8s_workers --check --diff" &&
      $sw1o == *"changed: [wk-1] (wk-1)"* && $sw1o != *"192.0.2."* && $sw1o != *"lab.example"* && $sw1log != *"192.0.2."* && $sw1log != *"lab.example"* &&
      $sw2rc -eq 0 && $sw2 == *"playbooks/ssh-ca-trust.yml -e ssh_ca_trust_user_ca_file=$t/keys/prod/ssh-ca/user-ca.pub -e ssh_ca_trust_hosts=k8s_workers" && $sw2 != *--check* && $sw2o == *"clearance $clr"* &&
      $sw3rc -eq 2 && -z $sw3 &&
      $sc1rc -eq 0 && $sc1 == *"playbooks/ssh-ca-trust.yml -e ssh_ca_trust_user_ca_file=$t/keys/prod/ssh-ca/user-ca.pub -e ssh_ca_trust_hosts=k8s_control_plane --check --diff" &&
      $sc1o == *"ok: [cp-1] (cp-1, <ip>)"* && $sc1o != *"192.0.2."* && $sc1o != *"lab.example"* &&
      $sc2rc -eq 0 && $sc2 == *"playbooks/ssh-ca-trust.yml -e ssh_ca_trust_user_ca_file=$t/keys/prod/ssh-ca/user-ca.pub -e ssh_ca_trust_hosts=k8s_control_plane" && $sc2 != *--check* && $sc2o == *"clearance $clr"* &&
      $sc3rc -eq 2 && -z $sc3 ]]; then
  ok "21c. ssh-ca-trust-worker and ssh-ca-trust-cp target k8s_workers/k8s_control_plane with user-ca.pub, mask output/logs, and require a clearance id for apply"
else bad "21c. sw=$sw1rc [$sw1] $sw2rc [$sw2] $sw3rc | sc=$sc1rc [$sc1] $sc2rc [$sc2] $sc3rc"; fi

# 21d: ssh-ca-trust-undo works even when user-ca.pub is absent, passes ssh_ca_trust_remove=true, masks output, and requires clearance id
rm -rf "$t/keys/prod/ssh-ca" "$t/work/c1-ansible/logs/"run-*.log
undo_json='{"ssh_ca_trust_hosts":"k8s_nodes","ssh_ca_trust_remove":true,"ssh_ca_trust_user_ca_file":"","ssh_ca_trust_accounts":[]}'
run check ssh-ca-trust-undo; su1rc=$rc su1=$calls su1o=$out; su1log=$(cat "$(find "$t/work/c1-ansible/logs" -name 'run-*.log' | sort | tail -n 1)")
run apply ssh-ca-trust-undo "$clr"; su2rc=$rc su2=$calls su2o=$out
run apply ssh-ca-trust-undo; su3rc=$rc su3=$calls
if [[ $su1rc -eq 0 && $su1 == *"playbooks/ssh-ca-trust.yml -e $undo_json --check --diff" &&
      $su1o == *"changed: [wk-1] (wk-1)"* && $su1o != *"192.0.2."* && $su1o != *"lab.example"* && $su1log != *"192.0.2."* && $su1log != *"lab.example"* &&
      $su2rc -eq 0 && $su2 == *"playbooks/ssh-ca-trust.yml -e $undo_json" && $su2 != *--check* && $su2o == *"clearance $clr"* &&
      $su3rc -eq 2 && -z $su3 ]] && grep -q '^  serial: 1$' hosts/ansible/playbooks/ssh-ca-trust.yml; then
  ok "21d. ssh-ca-trust-undo runs serial: 1 rollback over k8s_nodes even without user-ca.pub, masks output/logs, and requires a clearance id"
else bad "21d. $su1rc [$su1] $su2rc [$su2] $su3rc"; fi
exit "$fail"
