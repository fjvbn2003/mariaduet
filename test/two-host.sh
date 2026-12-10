#!/bin/bash
# DRAFT. THIS SCRIPT HAS NEVER BEEN RUN.
#
# test/scenarios.sh runs both nodes as containers on one machine. This is the same
# idea with a real network in between: two hosts, driven over SSH from a third
# place (or from one of the two). It was written without a second host to run it
# on, so expect to fix it on first use, and do not quote anything from it as a
# result. What it needs and what it leaves unanswered: docs/two-host-test.md.
#
# Usage:
#   HOST_A=admin@192.0.2.11 HOST_B=admin@192.0.2.12 test/two-host.sh [h01 h02 ...]
#
#   HOST_A, HOST_B  ssh destinations of the two hosts; key login, no prompt
#   ADDR_A, ADDR_B  the IPv4 address at which the other node reaches this one
#                   (default: the part of HOST_x after the @)
#   PORT            the port MariaDB is published on, both hosts (default 3306)
#   RUNTIME         podman (default) or docker, the same on both hosts
#   IMAGE           default docker.io/library/mariadb:11.8; must already be on both hosts
#   NAME            container name on both hosts (default mariaduet-th)
#   REMOTE_DIR      directory under the remote home for the tool and the secret
#                   (default mariaduet-two-host)
#   KEEP=1          leave the pair running at the end
#
# The link is cut on host B with nftables, which needs `sudo -n nft` to work there.
# Nothing else needs root.
set -u
cd "$(dirname "$0")/.." || exit 2

: "${HOST_A:?set HOST_A to the ssh destination of the first host}"
: "${HOST_B:?set HOST_B to the ssh destination of the second host}"
ADDR_A=${ADDR_A:-${HOST_A#*@}}
ADDR_B=${ADDR_B:-${HOST_B#*@}}
PORT=${PORT:-3306}
RUNTIME=${RUNTIME:-podman}
IMAGE=${IMAGE:-docker.io/library/mariadb:11.8}
NAME=${NAME:-mariaduet-th}
REMOTE_DIR=${REMOTE_DIR:-mariaduet-two-host}
SSH_OPTS=${SSH_OPTS:--o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=10}
NFT_TABLE=mariaduet_two_host

host() { if [ "$1" = a ]; then echo "$HOST_A"; else echo "$HOST_B"; fi; }

# on NODE COMMAND-LINE: run a command line on that host. A rootless Podman started from a
# non-login ssh session needs XDG_RUNTIME_DIR; the user must also have lingering enabled
# (loginctl enable-linger), or the containers stop when the last session ends.
# shellcheck disable=SC2029,SC2086
on() {
  local h; h=$(host "$1"); shift
  ssh $SSH_OPTS "$h" "export XDG_RUNTIME_DIR=\${XDG_RUNTIME_DIR:-/run/user/\$(id -u)}; cd \$HOME/$REMOTE_DIR 2>/dev/null; $*"
}
# md NODE ARGS...: mariaduet on that host, acting on the test container
md() { local n=$1 c=$2; shift 2; on "$n" "python3 ./mariaduet $c --name $NAME --runtime $RUNTIME $*"; }
# sql NODE: SQL from standard input, as local root, through the client inside the container
sql() { on "$1" "$RUNTIME exec -i $NAME mariadb --defaults-extra-file=/etc/mariaduet/local.cnf -N -B"; }
# q NODE SQL: the same for one short statement
q() { printf '%s\n' "$2" | sql "$1"; }

ms() { python3 -c 'import time; print(int(time.time() * 1000))'; }

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); echo "  ok    $*"; }
bad() { FAIL=$((FAIL+1)); echo "  FAIL  $*"; }
check() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }

# applied FROM TO [SECONDS]: wait until TO has applied everything FROM has written so far
applied() {
  local pos; pos=$(q "$1" 'select @@gtid_binlog_pos' 2>/dev/null)
  [ -z "$pos" ] || [ "$(q "$2" "select master_gtid_wait('$pos', ${3:-120})" 2>/dev/null)" = 0 ]
}
both_caught() { applied a b "${1:-120}" && applied b a "${1:-120}"; }
wait_healthy() {
  for _ in $(seq 60); do md a status --timeout 3 >/dev/null 2>&1 && md b status --timeout 3 >/dev/null 2>&1 && return 0; sleep 1; done
  echo "not healthy:" >&2; md a status --timeout 3 >&2; return 1
}
val() { q "$1" "select ifnull((select v from app.t where id=$2), '(gone)')"; }

# The link, cut on host B: nothing from or to A's address passes, in any hook. `input` and
# `output` cover a rootless runtime (the published port is a host process there), `forward`
# covers a rootful one. SSH from a third machine to B is not touched; if this script runs
# ON host A, its own ssh to B is cut too and it cannot heal the link. Run it elsewhere.
linkcut() {
  on b "sudo -n nft add table inet $NFT_TABLE &&
    sudo -n nft add chain inet $NFT_TABLE in  '{ type filter hook input priority -10; }' &&
    sudo -n nft add chain inet $NFT_TABLE fwd '{ type filter hook forward priority -10; }' &&
    sudo -n nft add chain inet $NFT_TABLE out '{ type filter hook output priority -10; }' &&
    sudo -n nft add rule inet $NFT_TABLE in  ip saddr $ADDR_A tcp dport $PORT drop &&
    sudo -n nft add rule inet $NFT_TABLE fwd ip saddr $ADDR_A drop &&
    sudo -n nft add rule inet $NFT_TABLE fwd ip daddr $ADDR_A drop &&
    sudo -n nft add rule inet $NFT_TABLE out ip daddr $ADDR_A tcp dport $PORT drop"
}
linkheal() { on b "sudo -n nft delete table inet $NFT_TABLE 2>/dev/null; true"; }

node_up() { # node_up a|b [--first]
  local n=$1 id peer; shift
  if [ "$n" = a ]; then id=1 peer=$ADDR_B; else id=2 peer=$ADDR_A; fi
  # output to a file and back: an ssh that starts a container directly can stay open as long as the container lives
  md "$n" up "--node-id $id --peer $peer:$PORT --secret-file duet.secret --conf \$HOME/$REMOTE_DIR/conf --data $NAME-data --publish $PORT:3306 --image $IMAGE $* >up.log 2>&1 </dev/null; rc=\$?; cat up.log; exit \$rc"
}
node_gone() { # remove the container, and with "disk" also its data
  on "$1" "python3 ./mariaduet down --name $NAME --runtime $RUNTIME >/dev/null 2>&1; [ '${2:-}' = disk ] && $RUNTIME volume rm -f $NAME-data >/dev/null 2>&1; true"
}

schema() {
  sql a <<'EOF'
create database if not exists app;
create table if not exists app.t (id int primary key, v varchar(64));
create table if not exists app.k (id int primary key);
EOF
  both_caught 30
}

setup() {
  local n
  for n in a b; do
    # shellcheck disable=SC2029,SC2086
    ssh $SSH_OPTS "$(host $n)" "mkdir -p \$HOME/$REMOTE_DIR && chmod 700 \$HOME/$REMOTE_DIR" || { echo "cannot reach host $n"; exit 2; }
    # shellcheck disable=SC2086
    scp -q $SSH_OPTS bin/mariaduet "$(host $n):$REMOTE_DIR/mariaduet" || exit 2
    on $n "$RUNTIME image inspect $IMAGE >/dev/null 2>&1" || { echo "host $n: image $IMAGE is not there (pull it, or load it from a tar file)"; exit 2; }
    echo "# host $n: $(on $n 'uname -srm'), $(on $n '. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME"'), $(on $n "$RUNTIME --version"), python $(on $n 'python3 -c "import platform; print(platform.python_version())"')"
    echo "# host $n image: $(on $n "$RUNTIME image inspect --format '{{.Id}} {{.Os}}/{{.Architecture}} {{range .RepoDigests}}{{.}} {{end}}' $IMAGE")"
    node_gone $n disk
  done
  linkheal
  on b "sudo -n nft list tables >/dev/null" || { echo "host b: sudo -n nft does not work; the link cannot be cut"; exit 2; }
  # the secret is made on A and travels to B through this machine's memory only, never on a command line
  on a "umask 077; python3 ./mariaduet secret > duet.secret"
  on a "cat duet.secret" | on b "umask 077; cat > duet.secret"
  echo "# round trip A -> B: $(on a "ping -c 5 -q $ADDR_B 2>/dev/null | tail -1")"
  node_up a --first >/dev/null || return 1
  node_up b >/dev/null || return 1
  wait_healthy
}

teardown() {
  linkheal
  [ "${KEEP:-0}" = 1 ] && return 0
  local n
  for n in a b; do
    node_gone $n disk
    on $n "rm -rf \$HOME/$REMOTE_DIR"
  done
}

h01() { echo "== h01 basic replication over the real link"
  local i a b pos t0 t
  schema
  q a "insert into app.t values (1,'from-a')"; both_caught 30; [ "$(val b 1)" = from-a ] && ok "A -> B insert" || bad "A -> B insert"
  q b "insert into app.t values (2,'from-b')"; both_caught 30; [ "$(val a 2)" = from-b ] && ok "B -> A insert" || bad "B -> A insert"
  a=; for i in 1 2 3 4 5; do a="$a $(md a status | sed -n 's/^a write here reaches the peer *\([0-9]*\) ms.*/\1/p')"; done
  b=; for i in 1 2 3 4 5; do b="$b $(md b status | sed -n 's/^a write here reaches the peer *\([0-9]*\) ms.*/\1/p')"; done
  echo "  status canary, write committed here until applied on the peer (ms): from A:$a   from B:$b"
  t0=$(ms); pos=$( { for i in $(seq 1 2000); do echo "insert into app.k values ($i);"; done; echo "select @@gtid_binlog_pos;"; } | sql a | tail -1); t=$(( $(ms) - t0 )); t0=$(ms)
  [ "$(q b "select master_gtid_wait('$pos', 120)")" = 0 ] && [ "$(q b 'select count(*) from app.k')" = 2000 ] \
    && ok "2000 single-row commits took $t ms on A; all on B $(( $(ms) - t0 )) ms later" || bad "2000 commits"
  check "status says HEALTHY" md a status
  check "verify says IDENTICAL" md a verify --wait 30
}

h02() { echo "== h02 link cut, different rows on each side"
  local i t0
  schema; linkcut || { bad "could not cut the link"; return; }
  for i in $(seq 1 200); do echo "insert into app.t values ($((1000+i)),'a$i');"; done | sql a
  for i in $(seq 1 200); do echo "insert into app.t values ($((2000+i)),'b$i');"; done | sql b
  [ "$(q a 'select count(*) from app.t where id between 1001 and 1200')" = 200 ] && [ "$(q b 'select count(*) from app.t where id between 2001 and 2200')" = 200 ] \
    && ok "both sides accepted 200 writes while cut off" || bad "writes during the cut"
  sleep 12   # longer than the 10 s after which a silent link counts as dead
  md a status --timeout 3 >/dev/null 2>&1; [ $? = 1 ] && ok "status on A says DEGRADED" || bad "status on A during the cut"
  md b status --timeout 3 >/dev/null 2>&1; [ $? = 1 ] && ok "status on B says DEGRADED" || bad "status on B during the cut"
  echo "  while cut: A $(md a status --timeout 2 | grep 'this node pulls')"
  linkheal; t0=$(ms)
  both_caught 120 && ok "both nodes caught up $(( $(ms) - t0 )) ms after the link came back (400 rows to exchange)" || bad "did not catch up"
  check "verify says IDENTICAL" md a verify --wait 30
}

h03() { echo "== h03 link cut, both sides change the same rows"
  local out rc
  schema
  q a "replace into app.t values (10,'base'),(11,'base')"; both_caught 30
  linkcut || { bad "could not cut the link"; return; }
  q a "insert into app.t values (20,'A-ins')";  q b "insert into app.t values (20,'B-ins')"
  q a "update app.t set v='A-upd' where id=10"; q b "update app.t set v='B-upd' where id=10"
  q a "delete from app.t where id=11";          q b "update app.t set v='B-upd' where id=11"
  linkheal; both_caught 120; sleep 1
  echo "  20 inserted on both -> A=$(val a 20) B=$(val b 20);  10 updated on both -> A=$(val a 10) B=$(val b 10);  11 deleted on A, updated on B -> A=$(val a 11) B=$(val b 11)"
  [ "$(val a 20)" = B-ins ] && [ "$(val b 20)" = A-ins ] && [ "$(val a 10)" = B-upd ] && [ "$(val b 10)" = A-upd ] && ok "each node holds the other's row" || bad "expected swapped rows"
  out=$(md a verify); rc=$?; echo "$out" | sed 's/^/  | /'
  [ $rc = 1 ] && echo "$out" | grep -q '2 rows differ' && ok "verify finds the two swapped rows" || bad "verify after the conflicts"
  md a repair --keep 1 --wait 2 --settle 2 >/dev/null; md b repair --keep 1 --wait 2 --settle 2 >/dev/null
  check "verify says IDENTICAL after repair --keep 1 on both nodes" md a verify --wait 10
}

h04() { echo "== h04 node B killed (SIGKILL), A keeps writing"
  local i t0
  schema; q a "delete from app.k"; both_caught 30
  on b "$RUNTIME kill -s KILL $NAME >/dev/null"
  for i in $(seq 1 500); do echo "insert into app.k values ($i);"; done | sql a
  [ "$(q a 'select count(*) from app.k')" = 500 ] && ok "A accepted 500 writes alone" || bad "A alone"
  md a status --timeout 3 >/dev/null 2>&1; [ $? = 1 ] && ok "status on A says DEGRADED" || bad "status with B down"
  on b "$RUNTIME start $NAME >/dev/null"; t0=$(ms)
  for i in $(seq 120); do [ "$(q b 'select count(*) from app.k' 2>/dev/null)" = 500 ] && break; sleep 1; done
  [ "$(q b 'select count(*) from app.k' 2>/dev/null)" = 500 ] && ok "B has all 500 rows $(( $(ms) - t0 )) ms after it was started again" || bad "B did not catch up"
  wait_healthy; check "verify says IDENTICAL" md a verify --wait 30
}

h05() { echo "== h05 node B loses its disk and is filled again over the link"
  local t0 out rc
  schema
  sql a <<'EOF'
create table if not exists app.bulk (id int primary key, v char(32));
insert ignore into app.bulk select seq, md5(seq) from seq_1_to_50000;
EOF
  both_caught 60
  node_gone b disk
  q a "replace into app.t values (700,'while-b-was-gone')"
  t0=$(ms); out=$(node_up b 2>&1); rc=$?; echo "$out" | sed 's/^/  | /'
  [ $rc = 0 ] && ok "up on the empty node copied the peer's data in $(( $(ms) - t0 )) ms, container start included (app.bulk alone has 50000 rows)" || bad "refill after disk loss (rc=$rc)"
  wait_healthy && ok "status HEALTHY on both" || bad "not healthy after the refill"
  check "verify says IDENTICAL" md a verify --wait 30
}

trap 'linkheal >/dev/null 2>&1' EXIT   # never leave the firewall rule behind
echo "mariaduet two-host scenarios (DRAFT): tool $(python3 bin/mariaduet --version), $(date -u +%FT%TZ)"
T0=$(ms); setup || { echo "setup failed"; teardown; exit 2; }
echo "two nodes started and joined in $(( $(ms) - T0 )) ms (A $(q a 'select @@version'), B $(q b 'select @@version'))"
t0=$(ms); q a 'select 1' >/dev/null; echo "# ssh and client start for one query: $(( $(ms) - t0 )) ms; every time above the canary contains one to four of these"
[ $# -gt 0 ] || set -- h01 h02 h03 h04 h05
for t in "$@"; do "$t"; done
echo "== result: $PASS ok, $FAIL failed"
teardown
[ $FAIL = 0 ]
