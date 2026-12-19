#!/usr/bin/env bash
# The VPS apps' network isolation, run for real on a throwaway CI runner (docs/specs/0016-vps-ci-rehearsals-and-starter-hub-checks.md):
# the project's own networks and published ports (vps/smoke_project.py keeps them exactly as Compose renders
# compose.yaml, with BusyBox stand-ins for the apps), Docker with the role's daemon.json, and the role's real DOCKER-USER
# guard (vps-apps-docker-user.sh). Two network namespaces stand in for the outside: `tn`, on an interface named
# tailscale0 carrying the stub tailnet address, and `pub`, a public interface with a documentation address
# (192.0.2.0/24, RFC 5737) and a web server that plays any outside host. Fails closed:
#   1. Every published port's address is 127.0.0.1 or the tailnet address, in Compose's view and in the kernel's NAT
#      rules; a DNAT rule with no address (every address) fails, shown by a planted 0.0.0.0 port that must be caught.
#      A port published with no address on Docker's default bridge lands on loopback ("ip": "127.0.0.1"); on a
#      network Compose makes it lands on every address, which is why compose.yaml names an address for every port.
#   2. Before the guard, a container on vps-loop reaches the outside host and `pub` reaches a tailnet port: the
#      precondition, so the guard's effect below is measured, not assumed.
#   3. After the guard, DOCKER-USER is exactly the role's chain; from `pub` no published port answers; from `tn` the
#      tailnet ports (20128, 18789 and, since spec 0023, Paperclip's 3100) answer on the tailnet address and the
#      loopback-only ports (5432, 6379) do not; the host reaches every loopback port.
#   4. Inside: no container but OmniRoute and Caddy (egress) reaches the outside host; the internal networks join
#      exactly the containers that talk (Hermes Agent and Paperclip reach OmniRoute; Paperclip reaches its database by
#      the alias paperclip-db-internal, and neither Valkey nor OpenClaw; Caddy reaches each app, OmniRoute by the alias
#      omniroute-edge); vps-loop carries no traffic between containers (enable_icc false).
# Usage: .github/hosts-check/tests/test_vps_network_smoke.sh   (needs Linux, sudo, docker with compose, iproute2,
# iptables, python3, curl). It changes the machine's Docker settings, network namespaces and DOCKER-USER chain, so it
# runs only where CI is true (a throwaway runner) or VPS_SMOKE_OK=1.
set -uo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
here=$root/.github/hosts-check
[[ ${CI:-} == true || ${VPS_SMOKE_OK:-} == 1 ]] || { echo "test_vps_network_smoke: refused outside CI (set VPS_SMOKE_OK=1 on a throwaway machine)" >&2; exit 2; }
t=$(mktemp -d)
tailnet=100.64.0.10 tn_peer=100.64.0.20 pub_host=192.0.2.1 outside=192.0.2.2
project=$t/smoke.json
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
cleanup() {
  docker compose -f "$project" --profile edge down -v --remove-orphans >/dev/null 2>&1 || true
  docker rm -f vps-smoke-plant >/dev/null 2>&1 || true
  [ -f "$t/server.pid" ] && sudo kill "$(cat "$t/server.pid")" 2>/dev/null
  sudo ip netns del tn 2>/dev/null; sudo ip netns del pub 2>/dev/null
  sudo ip link del tailscale0 2>/dev/null; sudo ip link del pub0 2>/dev/null
  for ipt in iptables ip6tables; do sudo "$ipt" -w -F DOCKER-USER 2>/dev/null && sudo "$ipt" -w -A DOCKER-USER -j RETURN; done
  rm -rf "$t"
}
trap cleanup EXIT

# Docker with the role's daemon settings, merged over the runner's own.
sudo python3 -I - "$root/hosts/ansible/roles/vps_app_host/templates/docker-daemon.json.j2" <<'P'
import json, os, sys
role = json.load(open(sys.argv[1]))
path = "/etc/docker/daemon.json"
cur = json.load(open(path)) if os.path.exists(path) else {}
cur.update(role)
json.dump(cur, open(path, "w"), indent=1)
P
sudo systemctl restart docker
for _ in $(seq 1 30); do docker info >/dev/null 2>&1 && break; sleep 1; done

# The outside: tn on tailscale0 (the tailnet), pub on pub0 (the public interface) with the outside host's server.
sudo ip netns add tn; sudo ip netns add pub
sudo ip link add tailscale0 type veth peer name tn0 netns tn
sudo ip link add pub0 type veth peer name pub1 netns pub
sudo ip addr add "$tailnet/10" dev tailscale0; sudo ip link set tailscale0 up
sudo ip netns exec tn ip addr add "$tn_peer/10" dev tn0
sudo ip netns exec tn ip link set tn0 up; sudo ip netns exec tn ip link set lo up
sudo ip addr add "$pub_host/24" dev pub0; sudo ip link set pub0 up
sudo ip netns exec pub ip addr add "$outside/24" dev pub1
sudo ip netns exec pub ip link set pub1 up; sudo ip netns exec pub ip link set lo up
sudo ip netns exec pub ip route add default via "$pub_host"
mkdir -p "$t/www"; echo outside > "$t/www/hostname"
sudo ip netns exec pub python3 -I -m http.server 8080 --bind "$outside" --directory "$t/www" >/dev/null 2>&1 &
echo $! > "$t/server.pid"

bash "$here/vps/stub-env.sh" "$t/stub" "$tailnet"
docker compose -f "$root/hosts/vps-apps/compose.yaml" --env-file "$t/stub/env" --profile edge config --format json > "$t/render.json"
python3 -I "$here/vps/smoke_project.py" "$t/render.json" "$project" --extra-unaddressed-port 9999
if docker compose -f "$project" --profile edge up -d --quiet-pull > "$t/up.log" 2>&1; then ok "the stand-in project is up on the real project's networks and ports"
else bad "compose up: $(tail -20 "$t/up.log")"; exit 1; fi
sleep 2

get() { # <container> <host:port>: GET /hostname from inside a container, 3 s timeout
  docker exec "$1" wget -q -T 3 -O - "http://$2/hostname" >/dev/null 2>&1
}
from_ns() { sudo ip netns exec "$1" curl -s -m 3 -o /dev/null -w '%{http_code}' "http://$2/hostname" 2>/dev/null | grep -q 200; }
# The published ports' addresses, as the kernel holds them: every DNAT rule must name 127.0.0.1 or the tailnet address.
exposed() {
  { sudo iptables -w -t nat -S DOCKER 2>/dev/null; sudo ip6tables -w -t nat -S DOCKER 2>/dev/null; } |
    grep -- '-j DNAT' | grep -vE -- "-d (127\.0\.0\.1|${tailnet//./\\.})/32 " || true
}

# 1
pubs=$(docker compose -f "$project" --profile edge ps --format json | python3 -I -c '
import json, sys
rows = [json.loads(x) for x in sys.stdin.read().splitlines() if x.strip()]
rows = rows[0] if len(rows) == 1 and isinstance(rows[0], list) else rows
print(" ".join(sorted("%s:%s:%s" % (r["Service"], p["URL"], p["PublishedPort"]) for r in rows for p in r.get("Publishers") or [] if p.get("PublishedPort"))))')
want="caddy:$tailnet:443 manifest-gateway:127.0.0.1:2099 matrix:127.0.0.1:6167 omniroute:$tailnet:20128 omniroute:127.0.0.1:20128 openclaw:$tailnet:18789 openclaw:127.0.0.1:18789 paperclip-db:127.0.0.1:5432 paperclip:$tailnet:3100 paperclip:127.0.0.1:3100 unaddressed:127.0.0.1:9999 valkey:127.0.0.1:6379"
[ "$(tr ' ' '\n' <<<"$pubs" | sort | tr '\n' ' ' | sed 's/ $//')" = "$(tr ' ' '\n' <<<"$want" | sort | tr '\n' ' ' | sed 's/ $//')" ] \
  && ok "Compose publishes exactly the project's ports, each on 127.0.0.1 or the tailnet address" || bad "published: $pubs"
[ -z "$(exposed)" ] && ok "every DNAT rule names 127.0.0.1 or the tailnet address: nothing on every address" || bad "exposed: $(exposed)"
sudo iptables -w -t nat -S DOCKER | grep -q -- "-d 127.0.0.1/32 .*--dport 9999 -j DNAT" \
  && ok "a port published with no address lands on 127.0.0.1 (daemon.json \"ip\")" || bad "port 9999: $(sudo iptables -w -t nat -S DOCKER | grep 9999)"
docker run -d --name vps-smoke-plant -p 0.0.0.0:9998:80 docker.io/library/busybox:1.37.0@sha256:a7dbc319b1438115a207e11930dc4bb3e643dcb3ec0bdd694bb36cd8fad289ec \
  httpd -f -p 80 >/dev/null
exposed | grep -q -- "--dport 9998 " && ok "a planted 0.0.0.0 port is caught by the same check (fail closed)" || bad "the planted 0.0.0.0 port was not caught"
docker rm -f vps-smoke-plant >/dev/null

# 2
# Probe directly from vps-loop with a one-shot container so multi-network default-route order cannot mask the precondition.
docker run --rm --network vps-apps_loop docker.io/library/busybox:1.37.0@sha256:a7dbc319b1438115a207e11930dc4bb3e643dcb3ec0bdd694bb36cd8fad289ec \
  wget -q -T 3 -O - "http://$outside:8080/hostname" >/dev/null 2>&1 \
  && ok "before the guard, a container on vps-loop reaches the outside host (the precondition)" \
  || bad "before the guard, a container on vps-loop could not reach the outside host, so the guard's effect can't be measured"
from_ns pub "$tailnet:20128" && ok "before the guard, the public side reaches a tailnet port (the precondition)" \
  || bad "before the guard, pub could not reach $tailnet:20128, so the guard's effect can't be measured"

# 3
# The log is the test's own file; only the guard runs as root (pipefail keeps its exit status).
if sudo bash "$root/hosts/ansible/roles/vps_app_host/files/vps-apps-docker-user.sh" tailscale0 2>&1 | tee "$t/guard.log" >/dev/null; then ok "the role's guard runs: $(tail -1 "$t/guard.log")"
else bad "the guard: $(cat "$t/guard.log")"; fi
# iptables lists the conntrack states in its own order, so the one the guard wrote is compared either way round.
chain="-N DOCKER-USER
-A DOCKER-USER -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
-A DOCKER-USER -i vps-loop -j DROP
-A DOCKER-USER -m physdev --physdev-is-bridged -j RETURN
-A DOCKER-USER -i tailscale0 -j RETURN
-A DOCKER-USER -i vps-egress -j RETURN
-A DOCKER-USER -j DROP"
[ "$(sudo iptables -w -S DOCKER-USER | sed 's/RELATED,ESTABLISHED/ESTABLISHED,RELATED/')" = "$chain" ] \
  && ok "DOCKER-USER is exactly the role's chain" || bad "DOCKER-USER: $(sudo iptables -w -S DOCKER-USER)"
for port in 443 20128 18789 3100; do
  from_ns pub "$tailnet:$port" && bad "the public side reaches $tailnet:$port after the guard" || ok "the public side reaches no tailnet port $port after the guard"
done
for port in 5432 6379 6167 2099; do
  from_ns pub "$pub_host:$port" && bad "the public side reaches loopback-only port $port" || ok "the public side reaches no loopback-only port $port"
  from_ns tn "$tailnet:$port" && bad "the tailnet reaches loopback-only port $port" || ok "the tailnet reaches no loopback-only port $port"
  curl -s -m 3 -o /dev/null "http://127.0.0.1:$port/hostname" && ok "the host reaches loopback port $port (vps-apply's proof)" || bad "the host cannot reach 127.0.0.1:$port"
done
# Paperclip's 3100 is on loopback too, for vps-apply's proof, and never on the public address.
from_ns pub "$pub_host:3100" && bad "the public side reaches 3100 on the public address" || ok "the public side reaches no 3100 on the public address"
curl -s -m 3 -o /dev/null "http://127.0.0.1:3100/hostname" && ok "the host reaches loopback port 3100 (vps-apply's proof)" || bad "the host cannot reach 127.0.0.1:3100"
for port in 20128 18789 3100; do
  from_ns tn "$tailnet:$port" && ok "the tailnet reaches $port on the tailnet address (D-0046 rule 16's path)" || bad "the tailnet cannot reach $tailnet:$port"
done

# 4
for c in valkey paperclip-db manifest-db matrix hermes-qdrant; do
  get "$c" "$outside:8080" && bad "$c reaches the outside host" || ok "$c reaches no outside host"
done
for c in omniroute manifest-gateway openclaw hermes paperclip; do
  get "$c" "$outside:8080" && ok "$c reaches the outside host through vps-egress" \
    || bad "$c cannot reach the outside host"
done
get hermes omniroute-llm:20128 && ok "hermes reaches omniroute by alias on llm-hermes" || bad "hermes cannot reach omniroute-llm"
get openclaw omniroute-llm:20128 && ok "openclaw reaches omniroute by alias on llm-openclaw" || bad "openclaw cannot reach omniroute-llm"
get paperclip omniroute-llm:20128 && ok "paperclip reaches omniroute by alias on llm-paperclip" || bad "paperclip cannot reach omniroute-llm"
get hermes manifest-llm:2099 && ok "hermes reaches manifest by alias on manifest-hermes" || bad "hermes cannot reach manifest-llm"
get openclaw manifest-llm:2099 && ok "openclaw reaches manifest by alias on manifest-openclaw" || bad "openclaw cannot reach manifest-llm"
get paperclip manifest-llm:2099 && ok "paperclip reaches manifest by alias on manifest-paperclip" || bad "paperclip cannot reach manifest-llm"
get manifest-gateway manifest-db-internal:5432 && ok "manifest-gateway reaches its database by its alias on manifest-db" \
  || bad "manifest-gateway cannot reach manifest-db-internal"
get paperclip paperclip-db-internal:5432 && ok "paperclip reaches its database by its alias on paperclip-db" \
  || bad "paperclip cannot reach paperclip-db-internal"
get caddy omniroute-edge:20128 && ok "caddy reaches omniroute by its alias on edge-omniroute" || bad "caddy cannot reach omniroute-edge"
get caddy manifest-edge:2099 && ok "caddy reaches manifest by its alias on edge-manifest" || bad "caddy cannot reach manifest-edge"
get caddy openclaw-edge:18789 && ok "caddy reaches openclaw by its alias on edge-openclaw" || bad "caddy cannot reach openclaw-edge"
get caddy hermes-edge:9119 && ok "caddy reaches hermes by its alias on edge-hermes" || bad "caddy cannot reach hermes-edge"
get caddy paperclip-edge:3100 && ok "caddy reaches paperclip by its alias on edge-paperclip" || bad "caddy cannot reach paperclip-edge"
get caddy matrix-edge:6167 && ok "caddy reaches matrix by its alias on edge-matrix" || bad "caddy cannot reach matrix-edge"
get hermes matrix-server:6167 && ok "hermes reaches matrix by its alias on matrix-hermes" || bad "hermes cannot reach matrix-server"
get openclaw matrix-server:6167 && ok "openclaw reaches matrix by its alias on matrix-openclaw" || bad "openclaw cannot reach matrix-server"
get hermes hermes-qdrant:6333 && ok "hermes reaches its Qdrant on hermes-qdrant" || bad "hermes cannot reach hermes-qdrant"
for c in omniroute openclaw paperclip manifest-gateway caddy matrix; do
  get "$c" hermes-qdrant:6333 && bad "$c reaches hermes-qdrant" || ok "$c does not reach hermes-qdrant"
done
get omniroute valkey:6379 && ok "omniroute reaches valkey" || bad "omniroute cannot reach valkey"
get manifest-gateway valkey:6379 && bad "manifest-gateway reaches valkey" || ok "manifest-gateway does not reach valkey"
get manifest-gateway paperclip-db-internal:5432 && bad "manifest-gateway reaches paperclip-db" || ok "manifest-gateway does not reach paperclip-db"
get paperclip manifest-db-internal:5432 && bad "paperclip reaches manifest-db" || ok "paperclip does not reach manifest-db"
get paperclip valkey:6379 && bad "paperclip reaches valkey (D-0046 rule 15)" || ok "paperclip does not reach valkey (D-0046 rule 15)"
get paperclip openclaw:18789 && bad "paperclip reaches openclaw (D-0046 rule 15)" || ok "paperclip does not reach openclaw (D-0046 rule 15)"
get hermes valkey:6379 && bad "hermes reaches valkey" || ok "hermes does not reach valkey"
get openclaw valkey:6379 && bad "openclaw reaches valkey" || ok "openclaw does not reach valkey"
get paperclip-db valkey:6379 && bad "paperclip-db reaches valkey across vps-loop" \
  || ok "vps-loop carries no traffic between containers (paperclip-db to valkey)"
exit $fail
