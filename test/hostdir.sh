#!/bin/bash
# One check that test/scenarios.sh does not make: a node that keeps its data in a
# host directory (`--data /absolute/path`) instead of a named volume. The README's
# quick start uses a host directory, so this is run and its output kept in
# test/results/ next to the scenario logs.
#
# Node B is replaced by one whose data directory is .work/data-b. It must fill
# itself from A, replicate both ways, and still have its data after the
# container is removed and created again on the same directory.
set -u
cd "$(dirname "$0")/.." || exit 2
. test/lib.sh
D=$WORK/data-b

# The server inside the container runs as its own user, so the files in the directory
# do not belong to the user who started the test. Remove them the way each runtime allows.
hostdir_rm() {
  [ -d "$D" ] || return 0
  rm -rf "$D" 2>/dev/null && return 0
  if [ "$CT" = podman ]; then $CT unshare rm -rf "$D"
  else $CT run --rm -v "$D:/d" "$IMG" find /d -mindepth 1 -delete && rmdir "$D"; fi
}
# node B with the rig's options, but its data in the host directory
# shellcheck disable=SC2046
up_b_hostdir() { $M up $(node_opts b | sed "s#--data ${RIG}-b-data#--data $D#"); }

echo "mariaduet host-directory check: $($CT --version), image $IMG, $(date -u +%FT%TZ)"
env_header
[ "$(uname -s)" = Linux ] && echo "# SELinux: $(getenforce 2>/dev/null || echo 'no getenforce here')"
hostdir_rm
rig_up || { echo "rig failed"; exit 2; }
image_header
q a -e "create database app; create table app.t (id int primary key, v varchar(64))"
q a app -e "insert into app.t select seq, md5(seq) from seq_1_to_10000"   # the sequence engine wants a default database
both_caught 60

echo "== node B on a host directory"
ct_rm 60 ${RIG}-b >/dev/null; $CT volume rm ${RIG}-b-data >/dev/null
mkdir -p "$D"
out=$(up_b_hostdir 2>&1); rc=$?; echo "$out" | sed 's/^/  | /'
[ $rc = 0 ] && ok "up with --data as a host directory started the node and filled it from the peer" || bad "up with a host directory (rc=$rc)"
wait_healthy && ok "status HEALTHY on both nodes" || bad "not healthy"
check "verify says IDENTICAL" Ma verify --wait 30
echo "  $(Ma verify)"
[ "$(uname -s)" = Linux ] && echo "  the directory on the host: owner $(stat -c '%u:%g' "$D"), mode $(stat -c '%a' "$D"), SELinux context $(stat -c '%C' "$D" 2>/dev/null || echo none); $(find "$D" -maxdepth 1 2>/dev/null | wc -l | tr -d ' ') entries visible to the user who started it"
q b -e "insert into app.t values (20001, 'written on B')"; both_caught 30
[ "$(q a -e 'select v from app.t where id = 20001')" = "written on B" ] && ok "a write on the host-directory node reaches A" || bad "B -> A"

echo "== the container is removed and created again on the same directory"
Mb down >/dev/null
q a -e "insert into app.t values (20002, 'written on A while B was gone')"
out=$(up_b_hostdir 2>&1); rc=$?; echo "$out" | sed 's/^/  | /'
[ $rc = 0 ] && ! echo "$out" | grep -q 'copying' && ok "up found the existing data and did not copy from the peer again" || bad "second up on the same directory (rc=$rc)"
wait_healthy; both_caught 60
[ "$(q b -e 'select count(*) from app.t')" = 10002 ] && ok "B has its old rows and the row A wrote meanwhile (10002 rows)" || bad "rows on B: $(q b -e 'select count(*) from app.t')"
check "verify says IDENTICAL" Ma verify --wait 30

echo "== result: $PASS ok, $FAIL failed"
rig_down
hostdir_rm && echo "# the host directory was removed" || echo "# could not remove the host directory"
rig_clean
[ $FAIL = 0 ]
