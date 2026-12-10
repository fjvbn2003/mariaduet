#!/bin/bash
# TEMPORARY: diagnostics for the first CI run (podman 4.9.3). Removed again before the branch is merged.
# Second round: after node B is disconnected from the link network and connected again, what is slow
# for node A: looking up B's name, or reaching B's address.
set -u
cd "$(dirname "$0")/.." || exit 2
. test/lib.sh

PC="mariadb --defaults-extra-file=/etc/mariaduet/peer.cnf"
t() { local t0 out rc; t0=$(ms); out=$("$@" 2>&1); rc=$?; echo "      $(( $(ms) - t0 )) ms, rc=$rc: $(echo "$out" | tr '\n' ' ' | cut -c1-120)   <- ${*:4}"; }
arp() { echo "    md-$1 arp: $($CT exec "md-$1" sh -c 'tail -n +2 /proc/net/arp' | awk '{printf "%s=%s(%s)  ", $1, $4, $3}')"; }
bridges() {
  if [ "$CT" = podman ]; then echo "    bridges in the rootless network namespace: $($CT unshare --rootless-netns ip -br link show type bridge 2>&1 | awk '{printf "%s=%s  ", $1, $3}')"
  else echo "    bridges on the host: $(ip -br link show type bridge 2>&1 | awk '{printf "%s=%s  ", $1, $3}')"; fi
}
by_ip()   { t $CT exec -i "md-$1" $PC --host="$2" -N -B -e 'select 1'; }
by_name() { t $CT exec -i "md-$1" $PC -N -B -e 'select 1'; }
lookup()  { t $CT exec "md-$1" getent hosts "$2"; }

echo "mariaduet diag 2: $($CT --version), $(date -u +%FT%TZ)"
env_header
[ "$CT" = podman ] && echo "# network backend: $($CT info --format '{{.Host.NetworkBackendInfo.Backend}} {{.Host.NetworkBackendInfo.Version}}; dns {{.Host.NetworkBackendInfo.DNS.Version}}' 2>&1 | tr '\n' ' ')"
rig_up || { echo "rig failed"; exit 2; }
image_header
echo "  resolv.conf md-a: $($CT exec md-a sh -c 'grep -v "^#" /etc/resolv.conf' | tr '\n' ' ')"
echo "== before any cut"
bridges; arp a; arp b
lookup a md-b; by_name a; by_ip a $IP_B; lookup b md-a; by_name b
arp a

for k in 1 2 3 4; do
  echo "== round $k: B disconnected from the link network and connected again at once"
  linkcut; linkheal; sleep 1
  bridges; arp a; arp b
  case $k in
    1) echo "    A: by address first, then the name";      by_ip a $IP_B; arp a; lookup a md-b; lookup a md-b; by_name a ;;
    2) echo "    A: the name first, then by address";      lookup a md-b; arp a; lookup a md-b; by_ip a $IP_B; by_name a ;;
    3) echo "    A: as the tool connects (by name), twice"; by_name a; arp a; by_name a ;;
    4) echo "    B first (its interface is the new one), then A"; lookup b md-a; by_name b; lookup a md-b; by_name a ;;
  esac
  arp a; arp b
  echo "    resolv.conf md-a: $($CT exec md-a sh -c 'grep -v "^#" /etc/resolv.conf' | tr '\n' ' ')"
  sleep 3
done
rig_clean
exit 0
