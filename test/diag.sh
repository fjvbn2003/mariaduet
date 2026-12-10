#!/bin/bash
# TEMPORARY: diagnostics for the first CI run (podman 4.9.3). Removed again before the branch is merged.
# It measures, on the runner, how long the replication connection takes to come back after START SLAVE
# and after a short link cut, and what `mariaduet resume` answers meanwhile.
set -u
cd "$(dirname "$0")/.." || exit 2
. test/lib.sh

LC="mariadb --defaults-extra-file=/etc/mariaduet/local.cnf"
PC="mariadb --defaults-extra-file=/etc/mariaduet/peer.cnf"
now() { date -u +%T.%N | cut -c1-12; }

# timeline NODE SECONDS: every change of the replication threads on NODE, sampled inside the server every 0.1 s
timeline() {
  local n=$1 secs=$2 i
  for i in $(seq $(( secs * 10 ))); do echo "select now(6) as ts, @@gtid_slave_pos as spos; show slave status; do sleep(0.1);"; done \
    | $CT exec -i "md-$n" $LC -E 2>&1 \
    | awk -v n="$n" '/^ *ts:/{ts=$3} /^ *spos:/{sp=$2} /Slave_IO_State:/{st=$0; sub(/.*Slave_IO_State: ?/,"",st)}
        /Slave_IO_Running:/{i=$2} /Slave_SQL_Running:/{s=$2} /Last_IO_Errno:/{ie=$2} /Last_SQL_Errno:/{e=$2}
        /Gtid_IO_Pos:/{g=$2; cur="IO=" i " SQL=" s " sqlerr=" e " ioerr=" ie " iopos=" g " slavepos=" sp " [" st "]";
                       if (cur != prev) { print "    " n " " ts " " cur; prev=cur } }'
}
timed() { local t0 rc; t0=$(ms); "$@"; rc=$?; echo "    -> rc=$rc after $(( $(ms) - t0 )) ms  ($(now))"; }
netinfo() {
  local n
  for n in a b; do
    echo "    md-$n interfaces: $($CT exec "md-$n" sh -c 'for i in /sys/class/net/eth*; do printf "%s=%s " "${i##*/}" "$(cat "$i/address")"; done')"
    echo "    md-$n arp: $($CT exec "md-$n" sh -c 'tail -n +2 /proc/net/arp' | awk '{printf "%s/%s/%s/%s  ", $1, $3, $4, $6}')"
  done
}
wait_stopped() { # wait_stopped NODE SECONDS -> ms until the SQL thread of NODE is stopped
  local t0; t0=$(ms)
  while [ $(( $(ms) - t0 )) -lt $(( $2 * 1000 )) ]; do
    case "$(sqlthread "$1")" in stopped*) echo $(( $(ms) - t0 )); return 0 ;; esac
    sleep 0.2
  done
  echo "not within $2 s"; return 1
}
unstick() { # skip whatever a node is stopped at, until both run
  local i n
  for i in 1 2 3 4 5 6; do
    sleep 4
    for n in a b; do case "$(sqlthread $n)" in stopped*) $M resume --name "md-$n" --skip >/dev/null 2>&1 ;; esac; done
    [ "$(sqlthread a)$(sqlthread b)" = runningrunning ] && both_caught 20 && return 0
  done
  echo "    unstick: A $(sqlthread a), B $(sqlthread b)"
}

echo "mariaduet diag: $($CT --version), $(date -u +%FT%TZ)"
env_header
rig_up || { echo "rig failed"; exit 2; }
image_header
q a -e "create database app; create table app.t (id int primary key, v varchar(64))"; both_caught 30

echo "== D0 what a new connection costs (ms): a client inside the container to its own server, to the peer by name"
for n in a b; do
  l=; p=; g=
  for _ in 1 2 3 4 5; do
    t0=$(ms); $CT exec -i "md-$n" $LC -N -B -e 'select 1' >/dev/null 2>&1; l="$l $(( $(ms) - t0 ))"
    t0=$(ms); $CT exec -i "md-$n" $PC -N -B -e 'select 1' >/dev/null 2>&1; p="$p $(( $(ms) - t0 ))"
    t0=$(ms); $CT exec "md-$n" getent hosts "md-$([ $n = a ] && echo b || echo a)" >/dev/null 2>&1; g="$g $(( $(ms) - t0 ))"
  done
  echo "  md-$n local:$l   peer:$p   getent peer name:$g"
done
echo "  resolv.conf md-a: $($CT exec md-a sh -c 'grep -v "^#" /etc/resolv.conf' | tr '\n' ' ')"
echo "  resolv.conf md-b: $($CT exec md-b sh -c 'grep -v "^#" /etc/resolv.conf' | tr '\n' ' ')"
netinfo

echo "== D1 STOP SLAVE; START SLAVE with nothing wrong: when is the connection back"
for n in a b a b; do
  echo "  node $n, STOP+START at $(now)"
  timeline $n 3 & sleep 0.3
  q $n -e "stop slave; start slave"
  wait
done

echo "== D2 DDL conflict without cutting the link, then resume (expected: rc=1, the DDL cannot be applied)"
for k in 1 2 3; do
  q b --init-command='set session sql_log_bin=0' -e "create table app.e$k (id int primary key, x int)"
  q a -e "create table app.e$k (id int primary key)"
  echo "  round $k: B stopped $(wait_stopped b 30) ms after A created the table; $(sqlthread b)"
  timeline b 9 & sleep 0.3
  echo "    resume --wait 5 on B at $(now)"; timed $M resume --name md-b --wait 5
  echo "    resume --skip on B at $(now)";   timed $M resume --name md-b --skip
  wait
  unstick
done

echo "== D3 the same table created on both sides during a short cut (as ddl_conflict does), no fixed sleep"
for k in 1 2 3; do
  echo "  round $k before the cut:"; netinfo
  linkcut
  q a -e "create table app.f$k (id int primary key)"; q b -e "create table app.f$k (id int primary key, x int)"
  linkheal; echo "  link healed at $(now)"
  timeline a 30 & timeline b 30 &
  sleep 1; echo "  1 s after the heal:"; netinfo
  wait
  echo "  30 s after the heal: A $(sqlthread a), B $(sqlthread b)"; netinfo
  timeline a 9 & sleep 0.3
  echo "    resume --wait 5 on A at $(now)"; timed $M resume --name md-a --wait 5
  echo "    resume --skip on A at $(now)";   timed $M resume --name md-a --skip
  wait
  unstick
done

echo "== D4 server logs"
for n in a b; do echo "--- md-$n"; $CT logs "md-$n" 2>&1 | grep -v -e '^$' | tail -n 70 | cut -c1-260; done
rig_clean
exit 0
