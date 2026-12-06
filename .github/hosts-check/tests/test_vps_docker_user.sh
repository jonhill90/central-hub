#!/usr/bin/env bash
# The VPS apps' DOCKER-USER guard (hosts/ansible/roles/vps_app_host/files/vps-apps-docker-user.sh, the spec's security
# invariant 2), run against stand-in systemctl, iptables(-restore) and ip6tables(-restore) that keep each table's
# chain in a file and load it the way `iptables-restore --noflush` does (the chain line empties DOCKER-USER only). It
# builds the chain in the spec's order for IPv4 and IPv6 (established, drop vps-loop, return bridged traffic, return the
# tailnet's interface and vps-egress, drop the rest), replaces what Docker put there, keeps the same chain on a second
# run, uses the interface it is given, does nothing when Docker is not running, and fails when a chain does not end in its drop. Then the unit and
# Docker's settings: daemon.json sets "ip": "127.0.0.1" and "userland-proxy": false, the unit runs after Docker and
# again on each Docker restart, and Docker starts after the tailnet's address exists.
# Usage: .github/hosts-check/tests/test_vps_docker_user.sh   (needs python3)
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
role=hosts/ansible/roles/vps_app_host
guard=$PWD/$role/files/vps-apps-docker-user.sh
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

mkdir "$t/bin"
cat > "$t/bin/systemctl" <<'S'
#!/usr/bin/env bash
echo "systemctl $*" >> "$STATE/calls"
[[ $* == "is-active --quiet docker" ]] && exec test "$DOCKER" = active
exit 0
S
# iptables-restore --noflush: a ":CHAIN" line empties that chain only, each -A line appends; BROKEN drops the last rule.
cat > "$t/bin/iptables-restore" <<'S'
#!/usr/bin/env bash
table=$STATE/$(basename "$0" | sed 's/-restore$//').chain
echo "$(basename "$0") $*" >> "$STATE/calls"
[[ " $* " == *" --noflush "* ]] || { echo "restore without --noflush would flush every chain" >&2; exit 2; }
rules=()
while IFS= read -r line; do
  case $line in
    :DOCKER-USER*) : > "$table" ;;
    "-A DOCKER-USER "*) rules+=("$line") ;;
  esac
done
[[ ${BROKEN:-} == 1 ]] && unset 'rules[-1]'
printf '%s\n' "${rules[@]}" >> "$table"
S
cat > "$t/bin/iptables" <<'S'
#!/usr/bin/env bash
[[ $* == "-w -S DOCKER-USER" ]] || exit 2
echo "-N DOCKER-USER"
cat "$STATE/$(basename "$0").chain"
S
cp "$t/bin/iptables-restore" "$t/bin/ip6tables-restore"
cp "$t/bin/iptables" "$t/bin/ip6tables"
chmod +x "$t/bin/"*

run() {  # run <docker state> [interface]: the guard with the stand-ins first on PATH; its output in $t/out
  STATE=$t DOCKER=$1 PATH="$t/bin:$PATH" bash "$guard" "${@:2}" > "$t/out" 2>&1
}
want="-N DOCKER-USER
-A DOCKER-USER -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
-A DOCKER-USER -i vps-loop -j DROP
-A DOCKER-USER -m physdev --physdev-is-bridged -j RETURN
-A DOCKER-USER -i tailscale0 -j RETURN
-A DOCKER-USER -i vps-egress -j RETURN
-A DOCKER-USER -j DROP"

# Docker's own chain holds one RETURN until the guard runs.
for ipt in iptables ip6tables; do echo "-A DOCKER-USER -j RETURN" > "$t/$ipt.chain"; done
: > "$t/calls"
if run active && [[ $(STATE=$t "$t/bin/iptables" -w -S DOCKER-USER) == "$want" ]] &&
    [[ $(STATE=$t "$t/bin/ip6tables" -w -S DOCKER-USER) == "$want" ]] && grep -q "ends in its drop" "$t/out"; then
  ok "the guard builds DOCKER-USER in the spec's order for IPv4 and IPv6, replacing Docker's RETURN"
else bad "first run: $(cat "$t/out"); $(cat "$t/iptables.chain")"; fi
if grep -q "^iptables-restore --noflush --wait$" "$t/calls" && grep -q "^ip6tables-restore --noflush --wait$" "$t/calls"; then
  ok "each table is loaded in one iptables-restore --noflush transaction, so no other chain is flushed"
else bad "restore calls: $(cat "$t/calls")"; fi
if run active && [[ $(STATE=$t "$t/bin/iptables" -w -S DOCKER-USER) == "$want" ]] &&
    [[ $(STATE=$t "$t/bin/ip6tables" -w -S DOCKER-USER) == "$want" ]]; then
  ok "a second run leaves the same chain, with no rule added twice"
else bad "second run: $(cat "$t/iptables.chain")"; fi
if run active wg9 && grep -qx -- "-A DOCKER-USER -i wg9 -j RETURN" "$t/iptables.chain" && ! grep -q tailscale0 "$t/iptables.chain"; then
  ok "the guard returns the tailnet interface it is given"
else bad "interface argument: $(cat "$t/iptables.chain")"; fi

for ipt in iptables ip6tables; do echo "-A DOCKER-USER -j RETURN" > "$t/$ipt.chain"; done
: > "$t/calls"
if run inactive && grep -q "docker is not running; nothing changed" "$t/out" && ! grep -q restore "$t/calls" &&
    [[ $(cat "$t/iptables.chain") == "-A DOCKER-USER -j RETURN" ]]; then
  ok "with Docker not running the guard changes nothing and exits 0"
else bad "docker inactive: $(cat "$t/out") $(cat "$t/calls")"; fi
if ! BROKEN=1 run active && grep -q "does not end in its drop" "$t/out"; then
  ok "a chain that does not end in its drop fails the guard"
else bad "broken chain passed: $(cat "$t/out")"; fi

python3 -I - "$role" <<'P' || fail=1
import json, sys
from pathlib import Path
role = Path(sys.argv[1])
fail = 0
def check(cond, msg):
    global fail
    print(f"ok   {msg}" if cond else f"FAIL {msg}")
    fail |= not cond
d = json.loads((role / "templates/docker-daemon.json.j2").read_text())
check(d.get("ip") == "127.0.0.1" and d.get("userland-proxy") is False,
      'daemon.json sets "ip": "127.0.0.1" and "userland-proxy": false')
check(d.get("no-new-privileges") is True and d.get("icc") is False, "daemon.json sets no-new-privileges and icc off")
unit = (role / "templates/vps-apps-docker-user.service.j2").read_text().splitlines()
check({"After=docker.service", "PartOf=docker.service", "WantedBy=docker.service", "Type=oneshot"} <= set(unit) and
      "ExecStart={{ vps_app_host_guard_path }} {{ vps_app_host_tailnet_interface }}" in unit,
      "the guard unit runs after Docker, again on each Docker restart, with the tailnet interface")
drop = (role / "templates/docker-after-tailnet.conf.j2").read_text()
check("After=tailscaled.service" in drop and "until tailscale ip -4" in drop,
      "Docker starts after tailscaled, once the tailnet address exists")
tasks = (role / "tasks/docker.yml").read_text()
check("src: vps-apps-docker-user.sh" in tasks and "(item.stdout_lines | last) == '-A DOCKER-USER -j DROP'" in tasks,
      "the role installs the guard and the apply proves each chain ends in its drop")
sys.exit(fail)
P
exit $fail
