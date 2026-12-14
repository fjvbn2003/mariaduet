#!/bin/bash
# The operator's sequence from examples/README.md, run for real on the one-host rig
# (two containers, md-a and md-b), printing each command and what it answered.
# The output of a run is kept in test/results/ and quoted in examples/README.md,
# so the examples show answers the tool really gave.
#
# The commands are printed the way an operator types them. The rig adds its own
# options to `up` (container name, networks, config directory, published port).
set -u
cd "$(dirname "$0")/.." || exit 2
. test/lib.sh

# run NODE COMMAND ARGS...: print the command, run it on that node, print the answer and the exit status
run() {
  local n=$1 c=$2 rc; shift 2
  echo "[server $n]\$ mariaduet $c${*:+ $*}"
  if [ "$n" = 1 ]; then Ma "$c" "$@" 2>&1 | sed 's/^/    /'; else Mb "$c" "$@" 2>&1 | sed 's/^/    /'; fi
  rc=${PIPESTATUS[0]}; echo "    [exit $rc]"
}
# up NODE [--first]: the real `mariaduet up` with the rig's options
up() {
  local n=$1 l=a; shift; [ "$n" = 2 ] && l=b
  echo "[server $n]\$ mariaduet up --node-id $n --peer SERVER-$((3 - n)) --secret-file duet.secret${*:+ $*}"
  node_up $l "$@" 2>&1 | sed 's/^/    /'; echo "    [exit ${PIPESTATUS[0]}]"
}
note() { echo; echo "## $*"; }
sqlnote() { echo "[server $1]\$ SQL: $2"; }

echo "mariaduet walkthrough: $($CT --version), image $IMG, $(date -u +%FT%TZ)"
env_header
rig_down; mkdir -p "$WORK"
$CT network create --subnet $LINK_SUBNET ${RIG}-link >/dev/null || exit 2
$CT network create ${RIG}-lan-a >/dev/null || exit 2
$CT network create ${RIG}-lan-b >/dev/null || exit 2

note "1. one secret for both servers"
echo "[server 1]\$ (umask 077; mariaduet secret > duet.secret)    # then copy the file to server 2"
(umask 077; $M secret > "$WORK/secret"); echo "    (the secret is $(wc -c < "$WORK/secret" | tr -d ' ') bytes with its line end; it is not printed here)"

note "2. the first server"
up 1 --first
run 1 status --timeout 3

note "3. the second server"
up 2
wait_healthy
run 1 status
run 2 status
run 1 verify
run 1 version
image_header

note "4. data written on either server reaches the other"
sqlnote 1 "create database shop; create table shop.orders (id int auto_increment primary key, item varchar(40)); insert into shop.orders (item) values ('written on server 1')"
q a -e "create database shop; create table shop.orders (id int auto_increment primary key, item varchar(40)); insert into shop.orders (item) values ('written on server 1')"
sqlnote 2 "insert into shop.orders (item) values ('written on server 2')"
both_caught 30; q b -e "insert into shop.orders (item) values ('written on server 2')"; both_caught 30
sqlnote 1 "select * from shop.orders"; q a -e "select * from shop.orders" | sed 's/^/    /'
sqlnote 2 "select * from shop.orders"; q b -e "select * from shop.orders" | sed 's/^/    /'
run 1 verify

note "5. server 2 goes down; server 1 keeps working alone"
echo "[server 2]\$ $CT stop mariaduet"; $CT stop -t 60 ${RIG}-b >/dev/null
sqlnote 1 "insert into shop.orders (item) values ('while server 2 was down')"
q a -e "insert into shop.orders (item) values ('while server 2 was down')"
run 1 status --timeout 3
echo "[server 2]\$ $CT start mariaduet"; $CT start ${RIG}-b >/dev/null
wait_healthy
run 2 status
run 2 verify --wait 30

note "6. the link is down and both servers change the same row"
sqlnote 1 "insert into shop.orders (id, item) values (100, 'before the cut')"
q a -e "insert into shop.orders (id, item) values (100, 'before the cut')"; both_caught 30
linkcut; echo "(link cut)"
sqlnote 1 "update shop.orders set item = 'changed on server 1' where id = 100"
q a -e "update shop.orders set item = 'changed on server 1' where id = 100"
sqlnote 2 "update shop.orders set item = 'changed on server 2' where id = 100"
q b -e "update shop.orders set item = 'changed on server 2' where id = 100"
sleep 12; run 1 status --timeout 3
linkheal; echo "(link back)"; both_caught 120; sleep 1
run 1 status
sqlnote 1 "select item from shop.orders where id = 100"; q a -e "select item from shop.orders where id = 100" | sed 's/^/    /'
sqlnote 2 "select item from shop.orders where id = 100"; q b -e "select item from shop.orders where id = 100" | sed 's/^/    /'
run 1 verify
run 1 repair --keep 1 --dry-run --wait 2 --settle 2
run 2 repair --keep 1 --dry-run --wait 2 --settle 2
run 1 repair --keep 1 --wait 2 --settle 2
run 2 repair --keep 1 --wait 2 --settle 2
run 1 verify --wait 10
sqlnote 2 "select item from shop.orders where id = 100"; q b -e "select item from shop.orders where id = 100" | sed 's/^/    /'

note "7. server 2 loses its data and is filled again from server 1"
echo "[server 2]\$ mariaduet down"; Mb down | sed 's/^/    /'
echo "[server 2]\$ $CT volume rm mariaduet-data"; $CT volume rm ${RIG}-b-data >/dev/null
up 2
wait_healthy
run 2 status
run 2 verify --wait 30

note "8. taking the pair down"
echo "[server 1]\$ mariaduet down"; Ma down | sed 's/^/    /'
echo "[server 2]\$ mariaduet down"; Mb down | sed 's/^/    /'
rig_clean
echo "# walkthrough finished"
