#!/usr/bin/env bash
# Role vps_app_host's cutover to Docker and its rollback to Podman, rehearsed in CI on a stand-in AlmaLinux 10 host
# (docs/specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md): a privileged container from vps-alma/Dockerfile with
# systemd as PID 1, driven over SSH by the real playbook playbooks/vps-app-host-rehearsal.yml (its guard refuses any host
# in group vps_app_host). The role installs Podman, Valkey, Docker Engine and Compose itself, from AlmaLinux's and
# Docker's repositories at the role's pins, and runs every task as on the VPS. Two stand-ins, both CI-only:
#   - the apps: compose.yaml's networks, ports, users and limits with BusyBox in place of each image
#     (vps/smoke_project.py), passed as vps_app_host_units_dir together with the real Quadlet files;
#   - vps-backup (vps-alma/vps-backup-standin.py, through vps_app_host_backup_src): the real switch's host changes in
#     its order, with no app data to move (the backup and restore have their own test, test_vps_backup.sh).
# The runs, each on the same host, each checked:
#   1. podman (the VPS today): the Quadlet units installed and generated, no Docker package, no runtime file.
#   2. docker (the cutover): backup, switch docker, addresses and proofs in that order; Docker and the guard on,
#      DOCKER-USER ending in its drop, every stand-in container running, every published port on 127.0.0.1 or the
#      tailnet address; the Quadlet files removed; the .env holding uids and the tailnet address and no secret.
#   3. docker again: no second switch.
#   4. podman (the rollback): switch podman; Docker and the guard off, no container; the Quadlet units back and
#      generated; the runtime file says podman.
# Usage: .github/hosts-check/tests/test_vps_alma_rollback.sh   (needs docker that can run a privileged systemd
# container, ansible-playbook with the collections in hosts/ansible/requirements.yml, ssh-keygen, python3 with yaml)
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
here=$root/.github/hosts-check
t=$(mktemp -d)
image=localhost/central-hub-vps-alma-test:$$
name=central-hub-vps-alma-$$
tailnet=100.64.0.10
cleanup() {
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker volume rm -f "$name-docker" "$name-containerd" >/dev/null 2>&1 || true
  docker rmi -f "$image" >/dev/null 2>&1 || true
  rm -rf "$t"
}
trap cleanup EXIT
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
on() { docker exec "$name" "$@"; }

docker build -q -t "$image" "$here/vps-alma" >/dev/null
ssh-keygen -q -t ed25519 -N '' -f "$t/key"
# Docker and containerd inside keep their layers on volumes, not on the outer container's overlayfs.
docker run -d --name "$name" --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
  -v "$name-docker:/var/lib/docker" -v "$name-containerd:/var/lib/containerd" --tmpfs /run --tmpfs /run/lock "$image" >/dev/null
docker exec -i "$name" sh -c 'umask 077; cat > /root/.ssh/authorized_keys' < "$t/key.pub"
# One unit per call: `systemctl is-active` with several units succeeds when any one of them is active.
booted() { local u; for u in sshd dbus-broker systemd-logind tailnet-standin; do on systemctl is-active -q "$u" || return 1; done; }
for _ in $(seq 1 60); do booted 2>/dev/null && break; sleep 1; done
booted || { on systemctl --failed; on systemctl status --no-pager systemd-logind || true; bad "the stand-in host did not boot"; exit 1; }
[ "$(on tailscale ip -4)" = "$tailnet" ] && ok "the stand-in host is up: AlmaLinux $(on sh -c '. /etc/os-release; echo $VERSION_ID'), systemd, sshd, logind, tailscale0" \
  || bad "the stand-in tailscale answers $(on tailscale ip -4)"
hostname0=$(on uname -n)
# The real vps-backup, for the stand-in's `addresses`.
docker cp "$root/hosts/ansible/roles/vps_app_host/files/vps-backup.py" "$name:/usr/local/libexec/vps-backup-real"

# The apps' folder as the role reads it: the real Quadlet files and valkey.conf and Caddy's files, the stand-in compose.yaml.
mkdir -p "$t/apps"
cp -r "$root/hosts/vps-apps/." "$t/apps/"
python3 -I "$here/vps/smoke_project.py" "$root/hosts/vps-apps/compose.yaml" "$t/apps/compose.yaml"
ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$name")
cat > "$t/inv.yml" <<INV
vps_app_host_rehearsal:
  hosts:
    standin:
      ansible_host: $ip
      ansible_user: root
      ansible_ssh_private_key_file: $t/key
      ansible_ssh_common_args: -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
      ansible_python_interpreter: /usr/bin/python3
INV
play() { # <runtime> <log>
  # The stand-in is BusyBox and has no Hermes binary, so the credential-health check stays off.
  (cd "$root/hosts/ansible" && ANSIBLE_CONFIG=ansible.cfg ANSIBLE_NOCOLOR=1 ansible-playbook -i "$t/inv.yml" \
    playbooks/vps-app-host-rehearsal.yml -e "vps_rehearsal_runtime=$1" -e "vps_app_host_units_dir=$t/apps" \
    -e "vps_app_host_backup_src=$here/vps-alma/vps-backup-standin.py" \
    -e vps_app_host_credential_health_enabled=false \
    -e vps_app_host_usage_report_enabled=false) > "$2" 2>&1
}
standin_log() { on sh -c 'cat /var/lib/vps-apply/standin.log 2>/dev/null || true'; }
units() { on sh -c 'ls /home/*/.config/containers/systemd/*.container 2>/dev/null | wc -l'; }
generated() { # every app user's systemd has each unit's generated service, with its memory cap
  local app unit uid
  for app in omniroute openclaw hermes paperclip; do
    uid=$(on id -u "$app")
    for unit in $( [ "$app" = paperclip ] && echo "paperclip-db paperclip" || echo "$app"); do
      on runuser -u "$app" -- env "XDG_RUNTIME_DIR=/run/user/$uid" systemctl --user cat "$unit.service" 2>/dev/null |
        grep -qE -- '--memory[ =][0-9]+[mg]( |$)' || return 1
    done
  done
}
runtime() { on sh -c 'cat /var/lib/vps-apply/runtime 2>/dev/null || echo none'; }

# 1
if play podman "$t/1.log"; then ok "1 podman: the role applies on AlmaLinux 10 ($(grep -oE 'ok=[0-9]+ +changed=[0-9]+' "$t/1.log" | tail -1))"
else bad "1 podman apply failed"; tail -40 "$t/1.log"
  on sh -c 'ls /var/lib/systemd/linger; systemctl status --no-pager "user@*" "user-runtime-dir@*"; journalctl -b --no-pager -u systemd-logind -u "user@*" -u "user-runtime-dir@*" | tail -30' || true
  # The user managers' PAM stack and what pam_unix reads; the shadow file's user names only, never a field after them.
  on sh -c 'cat /etc/pam.d/systemd-user; ls -la /usr/sbin/unix_chkpwd /etc/shadow; getcap /usr/sbin/unix_chkpwd 2>/dev/null; cut -d: -f1 /etc/shadow | tr "\n" " "; echo' || true
  exit 1; fi
[ "$(units)" = 5 ] && generated && ok "1 the five Quadlet units are installed and generated, each with its memory cap" || bad "1 units: $(units)"
on rpm -q docker-ce >/dev/null 2>&1 && bad "1 docker-ce is installed under podman" || ok "1 no Docker package under podman"
[ "$(runtime)" = none ] && [ -z "$(standin_log)" ] && ok "1 no runtime file and no switch" || bad "1 runtime $(runtime), log: $(standin_log)"
[ "$(on uname -n)" = "$hostname0" ] && ok "1 the rehearsal left the hostname alone" || bad "1 hostname: $(on uname -n)"

# 2
if play docker "$t/2.log"; then ok "2 docker: the cutover applies ($(grep -oE 'ok=[0-9]+ +changed=[0-9]+' "$t/2.log" | tail -1))"
else bad "2 docker apply failed"; tail -60 "$t/2.log"; on sh -c 'journalctl -u docker -u vps-apps-docker-user --no-pager | tail -30'; exit 1; fi
calls=$(standin_log | grep -vE '^(switch docker: pass|proofs \(docker\): pass)$' | tr '\n' '|')
[ "$calls" = "backup|switch docker|addresses docker|proofs|" ] && ok "2 the role called backup, switch docker, addresses docker, proofs, in that order" || bad "2 calls: $calls"
[ "$(runtime)" = docker ] && ok "2 the runtime file says docker" || bad "2 runtime: $(runtime)"
[ "$(on rpm -q --qf '%{VERSION}-%{RELEASE}\n' docker-ce)" = "$(sed -n 's/^  - docker-ce-\([0-9].*\)$/\1/p' "$root/hosts/ansible/roles/vps_app_host/defaults/main.yml")" ] \
  && ok "2 docker-ce is the role's pinned version" || bad "2 docker-ce: $(on rpm -q docker-ce)"
on systemctl is-active -q docker && on systemctl is-active -q vps-apps-docker-user && ok "2 Docker and the guard unit are active" || bad "2 docker or guard inactive"
on iptables -w -S DOCKER-USER | tail -1 | grep -qx -- '-A DOCKER-USER -j DROP' && on iptables -w -S DOCKER-USER | grep -qx -- '-A DOCKER-USER -i vps-loop -j DROP' \
  && ok "2 DOCKER-USER drops vps-loop and ends in its drop" || bad "2 DOCKER-USER: $(on iptables -w -S DOCKER-USER)"
running=$(on docker compose --project-directory /opt/vps-apps ps --status running --services | sort | tr '\n' ' ')
[ "$running" = "hermes hermes-qdrant manifest-db manifest-gateway omniroute openclaw paperclip paperclip-db valkey " ] && ok "2 every stand-in app runs (Caddy stays off: no private file)" || bad "2 running: $running"
exposed=$(on sh -c 'iptables -w -t nat -S DOCKER; ip6tables -w -t nat -S DOCKER 2>/dev/null' | grep -- '-j DNAT' | grep -vE -- "-d (127\.0\.0\.1|${tailnet//./\\.})/32 " || true)
[ -z "$exposed" ] && ok "2 every published port is on 127.0.0.1 or the tailnet address" || bad "2 exposed: $exposed"
[ "$(units)" = 0 ] && ok "2 the cutover removed the Quadlet files" || bad "2 units left: $(units)"
env_file=$(on cat /opt/vps-apps/.env)
grep -qx "TAILNET_IPV4=$tailnet" <<<"$env_file" && ! grep -v '^#' <<<"$env_file" | grep -qiE 'secret|password|token|key=' && [ "$(on stat -c %a /opt/vps-apps/.env)" = 600 ] \
  && ok "2 the .env holds the tailnet address and uids, no secret, mode 600" || bad "2 .env: $(on stat -c %a /opt/vps-apps/.env)"

# 3
before=$(standin_log | wc -l)
if play docker "$t/3.log"; then ok "3 docker again applies ($(grep -oE 'ok=[0-9]+ +changed=[0-9]+' "$t/3.log" | tail -1))"
else bad "3 docker re-apply failed"; tail -40 "$t/3.log"; fi
standin_log | tail -n +"$((before + 1))" | grep -q '^switch' && bad "3 a second switch ran" || ok "3 no second switch while Docker runs"

# 4
if play podman "$t/4.log"; then ok "4 podman: the rollback applies ($(grep -oE 'ok=[0-9]+ +changed=[0-9]+' "$t/4.log" | tail -1))"
else bad "4 podman rollback failed"; tail -60 "$t/4.log"; exit 1; fi
standin_log | grep -qx 'switch podman' && ok "4 the role called switch podman" || bad "4 calls: $(standin_log | tr '\n' '|')"
[ "$(runtime)" = podman ] && ok "4 the runtime file says podman" || bad "4 runtime: $(runtime)"
on systemctl is-active -q docker || on systemctl is-active -q vps-apps-docker-user && bad "4 Docker or the guard still runs" || ok "4 Docker and the guard are off"
on systemctl is-enabled -q docker 2>/dev/null && bad "4 Docker is still enabled" || ok "4 Docker is disabled, so a reboot keeps Podman"
[ "$(units)" = 5 ] && generated && ok "4 the five Quadlet units are back and generated, each with its memory cap" || bad "4 units: $(units)"
exit $fail
