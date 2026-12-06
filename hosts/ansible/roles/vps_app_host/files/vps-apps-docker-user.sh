#!/usr/bin/env bash
# vps-apps-docker-user: the DOCKER-USER guard of the VPS apps (docs/specs/0011-vps-docker-compose-caddy.md,
# security invariant 2). Installed by role vps_app_host as /usr/local/sbin/vps-apps-docker-user and run by
# vps-apps-docker-user.service after Docker. In this order, for IPv4 and IPv6: return established traffic; drop
# anything a container on vps-loop sends; return traffic one bridge forwards between two of its own containers (with
# br_netfilter it passes FORWARD too; Docker's own rules then decide, so the internal networks carry it and
# enable_icc false still drops it on vps-egress); return new traffic that arrives on the tailnet's interface or that a
# container on vps-egress sends; drop everything else. A port published on any address therefore takes no new
# connection from the public interface: that traffic is routed, never bridged.
# Each table is loaded in one iptables-restore transaction (--noflush; the chain line empties DOCKER-USER only),
# so a second run leaves the same chain and the chain is never seen half built. With Docker not running it does
# nothing: Docker makes the chain when it starts, and the unit runs again then.
# Usage: vps-apps-docker-user [tailnet-interface]   (default tailscale0)
set -euo pipefail
tailnet=${1:-tailscale0}
if ! systemctl is-active --quiet docker; then
  echo "vps-apps-docker-user: docker is not running; nothing changed"
  exit 0
fi
rules() {
  cat <<RULES
*filter
:DOCKER-USER - [0:0]
-A DOCKER-USER -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
-A DOCKER-USER -i vps-loop -j DROP
-A DOCKER-USER -m physdev --physdev-is-bridged -j RETURN
-A DOCKER-USER -i $tailnet -j RETURN
-A DOCKER-USER -i vps-egress -j RETURN
-A DOCKER-USER -j DROP
COMMIT
RULES
}
rules | iptables-restore --noflush --wait
rules | ip6tables-restore --noflush --wait
for ipt in iptables ip6tables; do
  last=$("$ipt" -w -S DOCKER-USER | tail -n 1)
  if [[ "$last" != "-A DOCKER-USER -j DROP" ]]; then
    echo "vps-apps-docker-user: $ipt DOCKER-USER does not end in its drop" >&2
    exit 1
  fi
done
echo "vps-apps-docker-user: DOCKER-USER set (IPv4 and IPv6), ends in its drop"
