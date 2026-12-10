#!/bin/bash
# TEMPORARY: diagnostics for the first CI run (podman 4.9.3). Removed again before the branch is merged.
# Third round. Podman lists one name server per network in a container's resolv.conf, and the order differed
# between two CI runs. Here node A's resolv.conf is rewritten so that the order is known: first the name server
# of the link network, later the one of A's own network. Then: how long does a lookup take after node B was
# disconnected from the link network and connected again, and what does the changed `resume` do meanwhile.
set -u
cd "$(dirname "$0")/.." || exit 2
. test/lib.sh

LC="mariadb --defaults-extra-file=/etc/mariaduet/local.cnf"
PC="mariadb --defaults-extra-file=/etc/mariaduet/peer.cnf"
now() { date -u +%T.%N | cut -c1-12; }
t() { local t0 out rc; t0=$(ms); out=$("$@" 2>&1); rc=$?; echo "      $(( $(ms) - t0 )) ms, rc=$rc: $(echo "$out" | tr '\n' ' ' | cut -c1-200)   <- ${*:4}"; }
arp() { echo "    md-$1 arp: $($CT exec "md-$1" sh -c 'tail -n +2 /proc/net/arp' | awk '{printf "%s=%s(%s)  ", $1, $4, $3}')"; }
resolv() { echo "    md-$1 resolv.conf: $($CT exec "md-$1" sh -c 'grep -v "^#" /etc/resolv.conf' | tr '\n' ' ')"; }
bridges() {
  if [ "$CT" = podman ]; then echo "    bridges in the rootless network namespace: $($CT unshare --rootless-netns ip -br link show type bridge 2>&1 | awk '{printf "%s=%s  ", $1, $3}')"
  else echo "    bridges on the host: $(ip -br link show type bridge 2>&1 | awk '{printf "%s=%s  ", $1, $3}')"; fi
}
by_ip()   { t $CT exec -i "md-$1" $PC --host="$2" -N -B -e 'select 1'; }
by_name() { t $CT exec -i "md-$1" $PC -N -B -e 'select 1'; }
lookup()  { t $CT exec "md-$1" getent hosts "$2"; }
timeline() {
  local n=$1 secs=$2
  for _ in $(seq $(( secs * 10 ))); do echo "select now(6) as ts, @@gtid_slave_pos as spos; show slave status; do sleep(0.1);"; done \
    | $CT exec -i "md-$n" $LC -E 2>&1 \
    | awk -v n="$n" '/^ *ts:/{ts=$3} /^ *spos:/{sp=$2} /Slave_IO_State:/{st=$0; sub(/.*Slave_IO_State: ?/,"",st)}
        /Slave_IO_Running:/{i=$2} /Slave_SQL_Running:/{s=$2} /Last_IO_Errno:/{ie=$2} /Last_SQL_Errno:/{e=$2}
        /Gtid_IO_Pos:/{g=$2; cur="IO=" i " SQL=" s " sqlerr=" e " ioerr=" ie " iopos=" g " slavepos=" sp " [" st "]";
                       if (cur != prev) { print "    " n " " ts " " cur; prev=cur } }'
}
timed() { local t0 rc; t0=$(ms); "$@" 2>&1 | sed 's/^/      | /'; rc=${PIPESTATUS[0]}; echo "    -> rc=$rc after $(( $(ms) - t0 )) ms  ($(now))"; }
# order_a FIRST SECOND: node A asks name server FIRST, and SECOND only when FIRST does not answer
order_a() { $CT exec md-a sh -c "printf 'search dns.podman\nnameserver %s\nnameserver %s\n' $1 $2 > /etc/resolv.conf"; resolv a; }
conflict_round() { # the same table created on both sides during a short cut, then resume on A
  linkcut
  q a -e "create table app.$1 (id int primary key)"; q b -e "create table app.$1 (id int primary key, x int)"
  linkheal; echo "    link healed at $(now)"
  both_settled 60; echo "    A $(sqlthread a), B $(sqlthread b)"
  bridges; arp a
  timeline a 45 & sleep 0.3
  echo "    resume --wait 30 on A at $(now)"; timed $M resume --name md-a --wait 30
  echo "    resume --skip on A at $(now)";    timed $M resume --name md-a --skip
  echo "    resume --skip on B at $(now)";    timed $M resume --name md-b --skip
  echo "    status on A at $(now)";           timed $M status --name md-a
  wait
  arp a
}

echo "mariaduet diag 3: $($CT --version), $(date -u +%FT%TZ)"
env_header
echo "# signals this shell ignores: $(grep SigIgn /proc/$$/status 2>/dev/null | tr '\t' ' ') (bit 0x1000 is SIGPIPE)"
[ "$CT" = podman ] && echo "# network backend: $($CT info --format '{{.Host.NetworkBackendInfo.Backend}} {{.Host.NetworkBackendInfo.Version}}; dns {{.Host.NetworkBackendInfo.DNS.Version}}' 2>&1 | tr '\n' ' ')"
rig_up || { echo "rig failed"; exit 2; }
image_header
q a -e "create database app"; both_caught 30
resolv a; resolv b
LINK_NS=10.98.0.1
LAN_NS=$($CT exec md-a sh -c 'grep "^nameserver" /etc/resolv.conf' | awk -v l=$LINK_NS '$2 != l {print $2; exit}')

if [ "$CT" = podman ]; then echo "== node A asks the link network's name server first ($LINK_NS, then $LAN_NS)"; order_a $LINK_NS "$LAN_NS"
else echo "== docker: resolv.conf left as it is"; fi
echo "  before any cut:"; bridges; lookup a md-b; by_name a; arp a
for k in 1 2; do
  echo "  cut $k: B disconnected from the link network and connected again at once"
  linkcut; linkheal; sleep 1
  bridges; arp a
  by_ip a $IP_B; lookup a md-b; arp a; lookup a md-b; by_name a
  sleep 3
done
echo "  DDL conflict 1:"; conflict_round g1
echo "  DDL conflict 2:"; conflict_round g2

if [ "$CT" = podman ]; then
  echo "== node A asks its own network's name server first ($LAN_NS, then $LINK_NS)"; order_a "$LAN_NS" $LINK_NS
  for k in 1 2; do
    echo "  cut $k: B disconnected from the link network and connected again at once"
    linkcut; linkheal; sleep 1
    bridges; arp a
    lookup a md-b; arp a; lookup a md-b; by_name a
    sleep 3
  done
  echo "  DDL conflict 3:"; conflict_round g3
fi
rig_clean
exit 0
