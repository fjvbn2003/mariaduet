#!/bin/bash
# Run only on two disposable, private test hosts under your control.
# Start from a third machine. See docs/two-host-test.md for requirements.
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
#   NAME            container name on both hosts (randomized by default)
#   REMOTE_DIR      directory under the remote home for the tool and the secret
#                   (fresh single directory name, randomized by default)
#   KEEP=1          leave the pair running at the end
#
# The link is cut on host B with nftables, which needs `sudo -n nft` to work there.
# Nothing else needs root.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

: "${HOST_A:?set HOST_A to the ssh destination of the first host}"
: "${HOST_B:?set HOST_B to the ssh destination of the second host}"
ADDR_A=${ADDR_A:-${HOST_A#*@}}
ADDR_B=${ADDR_B:-${HOST_B#*@}}
PORT=${PORT:-3306}
RUNTIME=${RUNTIME:-podman}
IMAGE=${IMAGE:-docker.io/library/mariadb:11.8}
RUN_ID=$(python3 -c 'import secrets; print(secrets.token_hex(6))') || exit 2
NAME=${NAME:-mariaduet-th-$RUN_ID}
REMOTE_DIR=${REMOTE_DIR:-mariaduet-two-host-$RUN_ID}
SSH_OPTS=${SSH_OPTS:--o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=10}
NFT_TABLE=mariaduet_$RUN_ID
OWN_DIRS=
LINK_DOWN=0
[ $# -gt 0 ] || set -- h01 h02 h03 h04 h05
for scenario in "$@"; do
  case "$scenario" in h0[1-5]) ;; *) echo "unknown scenario: $scenario" >&2; exit 2;; esac
done
# These values become remote command arguments. Only allow simple names, addresses and image references.
python3 - "$HOST_A" "$HOST_B" "$ADDR_A" "$ADDR_B" "$PORT" "$RUNTIME" "$NAME" "$REMOTE_DIR" "$IMAGE" <<'PY' || exit 2
import ipaddress, re, sys
a, b, left, right, port, rt, name, folder, image = sys.argv[1:]
try:
    if not all(re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.@-]*", h) for h in (a, b)) or a == b:
        raise ValueError("two distinct SSH destinations required")
    if ipaddress.IPv4Address(left) == ipaddress.IPv4Address(right):
        raise ValueError("two different IPv4 addresses required")
    if not re.fullmatch(r"[1-9][0-9]{0,4}", port) or int(port) > 65535:
        raise ValueError("invalid port")
    if rt not in ("podman", "docker"):
        raise ValueError("choose podman or docker")
    if not all(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,62}", s) for s in (name, folder)):
        raise ValueError("use single names for NAME and REMOTE_DIR")
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._:@/-]*", image):
        raise ValueError("invalid image reference")
except ValueError as e:
    sys.exit(str(e))
PY

host() { if [ "$1" = a ]; then echo "$HOST_A"; else echo "$HOST_B"; fi; }

# on NODE COMMAND-LINE: run a command line on that host. A rootless Podman started from a
# non-login ssh session needs XDG_RUNTIME_DIR; the user must also have lingering enabled
# (loginctl enable-linger), or the containers stop when the last session ends.
# shellcheck disable=SC2029,SC2086
on() {
  local h; h=$(host "$1"); shift
  ssh $SSH_OPTS "$h" "export XDG_RUNTIME_DIR=\${XDG_RUNTIME_DIR:-/run/user/\$(id -u)}; cd \"\$HOME/$REMOTE_DIR\" && test \"\$(cat .duet-run)\" = $RUN_ID || exit 2; $*"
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
  local pos; pos=$(q "$1" 'select @@gtid_binlog_pos' 2>/dev/null) || return 1
  [ -z "$pos" ] || [ "$(q "$2" "select master_gtid_wait('$pos', ${3:-120})" 2>/dev/null)" = 0 ]
}
both_caught() { applied a b "${1:-120}" && applied b a "${1:-120}"; }
wait_healthy() {
  for _ in $(seq 60); do md a status --timeout 3 >/dev/null 2>&1 && md b status --timeout 3 >/dev/null 2>&1 && return 0; sleep 1; done
  echo "not healthy:" >&2; md a status --timeout 3 >&2; return 1
}
val() { q "$1" "select ifnull((select v from app.t where id=$2), '(gone)')"; }

# Drop test traffic only. All hooks are installed in one transaction. The random table belongs to this run.
linkcut() {
  local ports=3306
  [ "$PORT" = 3306 ] || ports="{ $PORT, 3306 }"
  on b "sudo -n nft -f -" <<RULES || return 1
create table inet $NFT_TABLE
table inet $NFT_TABLE {
  chain inbound {
    type filter hook input priority -10; policy accept;
    ip saddr $ADDR_A tcp dport $PORT drop
    ip saddr $ADDR_A tcp sport $PORT drop
  }
  chain forwarded {
    type filter hook forward priority -10; policy accept;
    ip saddr $ADDR_A tcp dport $ports drop
    ip saddr $ADDR_A tcp sport $ports drop
    ip daddr $ADDR_A tcp dport $ports drop
    ip daddr $ADDR_A tcp sport $ports drop
  }
  chain outbound {
    type filter hook output priority -10; policy accept;
    ip daddr $ADDR_A tcp dport $PORT drop
    ip daddr $ADDR_A tcp sport $PORT drop
  }
}
RULES
  LINK_DOWN=1
}
linkheal() {
  [ "$LINK_DOWN" = 1 ] || return 0
  on b "sudo -n nft delete table inet $NFT_TABLE" || return 1
  LINK_DOWN=0
}

node_up() { # node_up a|b [--first]
  local n=$1 id peer addr; shift
  if [ "$n" = a ]; then id=1 peer=$ADDR_B addr=$ADDR_A; else id=2 peer=$ADDR_A addr=$ADDR_B; fi
  on "$n" "! $RUNTIME container inspect $NAME >/dev/null 2>&1 &&
    ! $RUNTIME volume inspect $NAME-data >/dev/null 2>&1 &&
    $RUNTIME volume create --label mariaduet.test=$RUN_ID $NAME-data >/dev/null &&
    test \"\$($RUNTIME volume inspect -f '{{index .Labels \"mariaduet.test\"}}' $NAME-data)\" = $RUN_ID" || return 1
  md "$n" up "--node-id $id --peer $peer:$PORT --secret-file duet.secret --conf \$HOME/$REMOTE_DIR/conf --data $NAME-data --publish $addr:$PORT:3306 --image $IMAGE $* >up.log 2>&1 </dev/null; rc=\$?; cat up.log; exit \$rc"
}

node_gone() {
  on "$1" "set -e
    $RUNTIME info >/dev/null
    if $RUNTIME volume inspect $NAME-data >/dev/null 2>&1; then
      test \"\$($RUNTIME volume inspect -f '{{index .Labels \"mariaduet.test\"}}' $NAME-data)\" = $RUN_ID
      if $RUNTIME container inspect $NAME >/dev/null 2>&1; then
        id=\$($RUNTIME container inspect -f '{{.Id}}' $NAME)
        $RUNTIME container inspect -f '{{range .Mounts}}{{if eq .Type \"volume\"}}{{println .Name}}{{end}}{{end}}' \"\$id\" | grep -Fxq '$NAME-data'
        $RUNTIME stop -t 60 \"\$id\" >/dev/null
        $RUNTIME rm \"\$id\" >/dev/null
      fi
      $RUNTIME volume rm $NAME-data >/dev/null
    fi"
}

schema() {
  sql a <<'EOF' || return 1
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
    ssh $SSH_OPTS "$(host $n)" "umask 077; mkdir \"\$HOME/$REMOTE_DIR\" && echo $RUN_ID > \"\$HOME/$REMOTE_DIR/.duet-run\"" || {
      echo "host $n is unreachable or ~/$REMOTE_DIR is already in use" >&2
      exit 2
    }
    OWN_DIRS="$OWN_DIRS $n"
    # shellcheck disable=SC2086
    scp -q $SSH_OPTS bin/mariaduet "$(host $n):$REMOTE_DIR/mariaduet" || exit 2
    on $n "$RUNTIME image inspect $IMAGE >/dev/null 2>&1" || { echo "host $n: image $IMAGE is not there (pull it, or load it from a tar file)"; exit 2; }
    echo "# host $n: $(on $n 'uname -srm'), $(on $n '. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME"'), $(on $n "$RUNTIME --version"), python $(on $n 'python3 -c "import platform; print(platform.python_version())"')"
    echo "# host $n image: $(on $n "$RUNTIME image inspect --format '{{.Id}} {{.Os}}/{{.Architecture}} {{range .RepoDigests}}{{.}} {{end}}' $IMAGE")"
  done
  on b "sudo -n nft list tables >/dev/null" || { echo "host b: sudo -n nft does not work; the link cannot be cut"; exit 2; }
  # the secret is made on A and travels to B through this machine's memory only, never on a command line
  on a "umask 077; python3 ./mariaduet secret > duet.secret" || return 1
  on a "cat duet.secret" | on b "umask 077; cat > duet.secret" || return 1
  echo "# round trip A -> B: $(on a "ping -c 5 -q $ADDR_B 2>/dev/null | tail -1")"
  node_up a --first || return 1
  node_up b || return 1
  wait_healthy
}

teardown() {
  local n failed=0
  linkheal || { echo "could not remove test firewall table $NFT_TABLE on B" >&2; failed=1; }
  if [ "${KEEP:-0}" = 1 ]; then
    echo "retained $NAME, $NAME-data and ~/$REMOTE_DIR on the test hosts"
    return "$failed"
  fi
  for n in $OWN_DIRS; do
    if ! node_gone "$n" || ! on "$n" "cd .. && test \"\$(cat $REMOTE_DIR/.duet-run)\" = $RUN_ID && rm -rf -- $REMOTE_DIR"; then
      echo "cleanup incomplete on $n. Check $NAME and ~/$REMOTE_DIR" >&2
      failed=1
    fi
  done
  return "$failed"
}

h01() { echo "== h01 basic replication over the real link"
  local i a b pos t0 t
  schema || { bad "schema"; return; }
  q a "insert into app.t values (1,'from-a')"; both_caught 30; [ "$(val b 1)" = from-a ] && ok "A -> B insert" || bad "A -> B insert"
  q b "insert into app.t values (2,'from-b')"; both_caught 30; [ "$(val a 2)" = from-b ] && ok "B -> A insert" || bad "B -> A insert"
  a=; for i in 1 2 3 4 5; do a="$a $(md a status | sed -n 's/^a write here reaches the peer *\([0-9]*\) ms.*/\1/p')"; done
  b=; for i in 1 2 3 4 5; do b="$b $(md b status | sed -n 's/^a write here reaches the peer *\([0-9]*\) ms.*/\1/p')"; done
  echo "  status canary, write committed here until applied on the peer (ms): from A:$a   from B:$b"
  t0=$(ms); pos=$( { for i in $(seq 1 2000); do echo "insert into app.k values ($i);"; done; echo "select @@gtid_binlog_pos;"; } | sql a | tail -1); t=$(( $(ms) - t0 )); t0=$(ms)
  [ "$(q b "select master_gtid_wait('$pos', 120)")" = 0 ] && [ "$(q b 'select count(*) from app.k')" = 2000 ] \
    && ok "2000 single-row commits took $t ms on A; all on B $(( $(ms) - t0 )) ms later" || bad "2000 commits"
  check "status says HEALTHY" md a status
  check "read-only check on A" md a check --json
  check "read-only check on B" md b check --json
  check "verify says IDENTICAL" md a verify --wait 30
}

h02() { echo "== h02 link cut, different rows on each side"
  local i t0
  schema || { bad "schema"; return; }; linkcut || { bad "could not cut the link"; return; }
  for i in $(seq 1 200); do echo "insert into app.t values ($((1000+i)),'a$i');"; done | sql a
  for i in $(seq 1 200); do echo "insert into app.t values ($((2000+i)),'b$i');"; done | sql b
  [ "$(q a 'select count(*) from app.t where id between 1001 and 1200')" = 200 ] && [ "$(q b 'select count(*) from app.t where id between 2001 and 2200')" = 200 ] \
    && ok "both sides accepted 200 writes while cut off" || bad "writes during the cut"
  sleep 12   # longer than the 10 s after which a silent link counts as dead
  md a status --timeout 3 >/dev/null 2>&1; [ $? = 1 ] && ok "status on A says DEGRADED" || bad "status on A during the cut"
  md b status --timeout 3 >/dev/null 2>&1; [ $? = 1 ] && ok "status on B says DEGRADED" || bad "status on B during the cut"
  md a check --json --timeout 3; [ $? = 1 ] && ok "check detects the silent cut" || bad "check during partition"
  echo "  while cut: A $(md a status --timeout 2 | grep 'this node pulls')"
  linkheal || { bad "could not restore the network"; return; }; t0=$(ms)
  both_caught 120 && ok "both nodes caught up $(( $(ms) - t0 )) ms after the link came back (400 rows to exchange)" || bad "did not catch up"
  check "verify says IDENTICAL" md a verify --wait 30
}

h03() { echo "== h03 link cut, both sides change the same rows"
  local out rc
  schema || { bad "schema"; return; }
  q a "replace into app.t values (10,'base'),(11,'base')"; both_caught 30
  linkcut || { bad "could not cut the link"; return; }
  q a "insert into app.t values (20,'A-ins')";  q b "insert into app.t values (20,'B-ins')"
  q a "update app.t set v='A-upd' where id=10"; q b "update app.t set v='B-upd' where id=10"
  q a "delete from app.t where id=11";          q b "update app.t set v='B-upd' where id=11"
  linkheal || { bad "could not restore the network"; return; }; both_caught 120; sleep 1
  echo "  20 inserted on both -> A=$(val a 20) B=$(val b 20);  10 updated on both -> A=$(val a 10) B=$(val b 10);  11 deleted on A, updated on B -> A=$(val a 11) B=$(val b 11)"
  [ "$(val a 20)" = B-ins ] && [ "$(val b 20)" = A-ins ] && [ "$(val a 10)" = B-upd ] && [ "$(val b 10)" = A-upd ] && ok "each node holds the other's row" || bad "expected swapped rows"
  out=$(md a verify); rc=$?; echo "$out" | sed 's/^/  | /'
  [ $rc = 1 ] && grep -q '2 rows differ' <<<"$out" && ok "verify finds the two swapped rows" || bad "verify after the conflicts"
  md b repair --keep 1 --max-rows 1 --wait 0 --settle 1 >/dev/null 2>&1
  [ $? = 1 ] && [ "$(val b 20)" = A-ins ] && ok "repair budget preserved both conflicts" || bad "partial copy"
  out=$(md a repair --keep 1 --max-rows 2 --wait 2 --settle 2); rc=$?
  echo "$out" | sed 's/^/  | /'
  [ "$rc" = 1 ] && grep -q 'Copied 0 rows here. 2 rows are for the peer' <<<"$out" \
    && ok "node 1 kept its chosen rows" || bad "repair on A"
  md b repair --keep 1 --max-rows 2 --wait 2 --settle 2 || bad "repair on B"
  check "verify says IDENTICAL after repair --keep 1 on both nodes" md a verify --wait 10
}

h04() { echo "== h04 node B killed (SIGKILL), A keeps writing"
  local i t0
  schema || { bad "schema"; return; }; q a "delete from app.k"; both_caught 30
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
  schema || { bad "schema"; return; }
  sql a <<'EOF'
create table if not exists app.bulk (id int primary key, v char(32));
insert ignore into app.bulk select seq, md5(seq) from app.seq_1_to_50000;
EOF
  both_caught 60 && [ "$(q b 'select count(*) from app.bulk')" = 50000 ] || { bad "bulk fixture"; return; }
  node_gone b || { bad "could not remove the test volume"; return; }
  q a "replace into app.t values (700,'while-b-was-gone')"
  t0=$(ms); out=$(node_up b 2>&1); rc=$?; echo "$out" | sed 's/^/  | /'
  [ $rc = 0 ] && ok "up on the empty node copied the peer's data in $(( $(ms) - t0 )) ms, container start included (app.bulk alone has 50000 rows)" || bad "refill after disk loss (rc=$rc)"
  wait_healthy && ok "status HEALTHY on both" || bad "not healthy after the refill"
  [ "$(q b 'select count(*) from app.bulk')" = 50000 ] && [ "$(val b 700)" = while-b-was-gone ] \
    && ok "B holds all 50000 rows and the extra write" || bad "refilled data"
  check "verify says IDENTICAL" md a verify --wait 30
}

trap 'rc=$?; teardown || rc=1; exit "$rc"' EXIT
trap 'exit 130' INT TERM
echo "mariaduet two-host scenarios: $(python3 bin/mariaduet --version), $(date -u +%FT%TZ)"
echo "# reserved names: $NAME, $NAME-data, $REMOTE_DIR, $NFT_TABLE"
T0=$(ms); setup || { echo "setup failed"; exit 2; }
echo "two nodes started and joined in $(( $(ms) - T0 )) ms (A $(q a 'select @@version'), B $(q b 'select @@version'))"
t0=$(ms); q a 'select 1' >/dev/null; echo "# SSH and client start for one query: $(( $(ms) - t0 )) ms"
for t in "$@"; do "$t"; done
echo "== result: $PASS ok, $FAIL failed"
[ $FAIL = 0 ]
