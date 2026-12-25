#!/bin/bash
# Failure scenarios for mariaduet. Every number printed here was measured by this run.
# Usage: test/scenarios.sh [t01 t02 ...]   (default: all)
#        KEEP=1 test/scenarios.sh ...        leaves the two nodes running at the end
set -u
cd "$(dirname "$0")/.." || exit 2
# Check the whole selection before creating a sandbox or contacting the runtime.
scenarios=(t01 t02 t03 t04 t05 t06 t07 t08 t09 t10 t11 t12 t13 t14)
[ "$#" -gt 0 ] || set -- "${scenarios[@]}"
for requested in "$@"; do
  found=0
  for available in "${scenarios[@]}"; do
    if [ "$requested" = "$available" ]; then found=1; break; fi
  done
  [ "$found" = 1 ] || { echo "unknown scenario: $requested" >&2; exit 2; }
done
. test/lib.sh

schema() {
  q a -e "create database if not exists app;
    create table if not exists app.t (id int primary key, v varchar(64));
    create table if not exists app.s (id int auto_increment primary key, v varchar(20));
    create table if not exists app.k (id int primary key);
    create table if not exists app.big (id int primary key, b longblob)"
  both_caught 30
}

t01() { echo "== t01 basic replication"
  local t i pos t0 a b
  schema; [ "$(q b -e "select count(*) from information_schema.tables where table_schema='app'")" = 4 ] && ok "DDL on A reaches B" || bad "DDL"
  q a -e "insert into app.t values (1,'from-a')"; t=$(waitq b "select v from app.t where id=1" from-a) && ok "A -> B insert" || bad "A -> B insert"
  q b -e "insert into app.t values (2,'from-b')"; t=$(waitq a "select v from app.t where id=2" from-b) && ok "B -> A insert" || bad "B -> A insert"
  q a -e "update app.t set v='changed' where id=2"; t=$(waitq b "select v from app.t where id=2" changed) && ok "update" || bad "update"
  q b -e "delete from app.t where id=1"; t=$(waitq a "select count(*) from app.t where id=1" 0) && ok "delete" || bad "delete"
  q a -e "insert into app.s (v) values ('a'),('a'),('a')"; q b -e "insert into app.s (v) values ('b'),('b'),('b')"; both_caught
  a=$(q a -e "select group_concat(id order by id) from app.s"); b=$(q b -e "select group_concat(id order by id) from app.s")
  [ "$a" = "$b" ] && [ "$(q a -e 'select count(*) from app.s')" = 6 ] && ok "auto_increment keys do not collide: $a" || bad "auto_increment: A=$a B=$b"
  a=; for i in 1 2 3 4 5; do a="$a $(Ma status | sed -n 's/^a write here reaches the peer *\([0-9]*\) ms.*/\1/p')"; done
  b=; for i in 1 2 3 4 5; do b="$b $(Mb status | sed -n 's/^a write here reaches the peer *\([0-9]*\) ms.*/\1/p')"; done
  echo "  status canary, write committed here until applied on the peer (ms): from A:$a   from B:$b"
  check "status says HEALTHY" Ma status
  local report probe_rc anchor
  anchor=$(q a -e 'select @@gtid_binlog_pos')
  report=$(Ma check --json); probe_rc=$?
  if [ "$probe_rc" = 0 ] && echo "$report" | python3 -c '
import json, sys
r = json.load(sys.stdin)
sys.exit(0 if r["healthy"] and all(r["nodes"].values()) and not r["reasons"]
         and r["metrics"]["lag_seconds"] >= 0 else 1)'; then
    ok "read-only check reports both nodes and lag_seconds"
  else bad "check --json: $report (rc=$probe_rc)"; fi
  report=$(Mb check --prometheus); probe_rc=$?
  [ "$probe_rc" = 0 ] && echo "$report" | grep -Fxq 'duet_healthy{tool="mariaduet"} 1' && ok "healthy Prometheus sample" || bad "check --prometheus: $report"
  [ -n "$anchor" ] && [ "$anchor" = "$(q a -e 'select @@gtid_binlog_pos')" ] && ok "check did not write a canary" || bad "check changed the canary"
  a=$(q a -e 'select @@version'); b=$(q b -e 'select @@version')
  [ -n "$a" ] && [ "$(Ma status | grep -c -F -e "MariaDB $a," -e "MariaDB $b,")" = 2 ] && ok "status shows the MariaDB version of both nodes (A $a, B $b)" || bad "versions in status"
  b=$(q a -e 'select @@version'); a=$(Ma version); echo "$a" | sed 's/^/  | /'
  echo "$a" | grep -q -x -F "mariaduet $TOOL_VERSION" && echo "$a" | grep -q '^image id  sha256:[0-9a-f]\{64\}$' && echo "$a" | grep -q -x -F "server    MariaDB $b" \
    && ok "version prints the tool version, the image id and the server version" || bad "version output"
  pos=$(q a -e "insert into app.big values (1, repeat(md5(rand()), 250000)); select @@gtid_binlog_pos" | tail -1); t0=$(ms)
  [ "$(q b -e "select master_gtid_wait('$pos', 120)")" = 0 ] && [ "$(q a -e 'select md5(b) from app.big')" = "$(q b -e 'select md5(b) from app.big')" ] \
    && ok "one 8 MB row, same md5 on B $(( $(ms) - t0 )) ms after the insert returned" || bad "8 MB row"
  pos=$(q a app -e "insert into app.k select seq from seq_1_to_20000; select @@gtid_binlog_pos" | tail -1); t0=$(ms)
  [ "$(q b -e "select master_gtid_wait('$pos', 120)")" = 0 ] && [ "$(q b -e 'select count(*) from app.k')" = 20000 ] \
    && ok "20000 rows in one transaction, on B $(( $(ms) - t0 )) ms after the commit returned" || bad "bulk transaction"
  t0=$(ms); pos=$( { for i in $(seq 20001 22000); do echo "insert into app.k values ($i);"; done; echo "select @@gtid_binlog_pos;"; } | q a | tail -1); t=$(( $(ms) - t0 )); t0=$(ms)
  [ "$(q b -e "select master_gtid_wait('$pos', 120)")" = 0 ] && [ "$(q b -e 'select count(*) from app.k')" = 22000 ] \
    && ok "2000 single-row commits took $t ms on A; all on B $(( $(ms) - t0 )) ms later" || bad "2000 commits"
  check "verify says IDENTICAL" Ma verify --wait 30
  check "required tables are covered" Ma verify --database app --require-table app.t --require-table app.s
  report=$(Ma verify --database app --require-table app.t --require-table app.absent --json); probe_rc=$?
  if [ "$probe_rc" = 2 ] && echo "$report" | python3 -c '
import json, sys
sys.exit(json.load(sys.stdin) != {"identical": False, "error": "cannot_compare"})'; then
    ok "required table missing from both databases cannot yield an identical comparison"
  else bad "required table: $report (rc=$probe_rc)"; fi
  echo "  $(Ma verify)"
}

t02() { echo "== t02 partition, different rows on each side"
  local i t0 rc
  schema; linkcut
  for i in $(seq 1 200); do echo "insert into app.t values ($((1000+i)),'a$i');"; done | q a
  for i in $(seq 1 200); do echo "insert into app.t values ($((2000+i)),'b$i');"; done | q b
  [ "$(q a -e 'select count(*) from app.t where id between 1001 and 1200')" = 200 ] && [ "$(q b -e 'select count(*) from app.t where id between 2001 and 2200')" = 200 ] \
    && ok "both sides accepted 200 writes while cut off" || bad "writes during partition"
  Ma status --timeout 3 >/dev/null 2>&1; [ $? = 1 ] && ok "status says DEGRADED during the partition" || bad "status during partition"
  Ma verify >/dev/null 2>&1; rc=$?; [ $rc != 0 ] && ok "verify refuses to call it identical while the peer is unreachable (exit $rc)" || bad "verify during partition"
  linkheal; t0=$(ms)
  both_caught 120 && ok "both nodes caught up $(( $(ms) - t0 )) ms after the link came back (400 rows to exchange)" || bad "did not catch up"
  check "verify says IDENTICAL" Ma verify --wait 30
}

conflicts() { # the same six cases in both conflict modes
  q a -e "delete from app.t; insert into app.t values (10,'base'),(11,'base'),(12,'base'),(13,'base'),(14,'base')"; both_caught 30
  linkcut
  q a -e "insert into app.t values (20,'A-ins')";    q b -e "insert into app.t values (20,'B-ins')"
  q a -e "update app.t set v='A-upd' where id=10";   q b -e "update app.t set v='B-upd' where id=10"
  q a -e "delete from app.t where id=11";            q b -e "update app.t set v='B-upd' where id=11"
  q a -e "update app.t set v='A-upd' where id=12";   q b -e "delete from app.t where id=12"
  q a -e "delete from app.t where id=13";            q b -e "delete from app.t where id=13"
  q a -e "insert into app.t values (30,'A-only')";   q b -e "insert into app.t values (31,'B-only')"
  linkheal
}
cases() {
  echo "  20  inserted on both with the same key      -> A=$(val a 20)  B=$(val b 20)"
  echo "  10  updated on both                         -> A=$(val a 10)  B=$(val b 10)"
  echo "  11  deleted on A, updated on B              -> A=$(val a 11)  B=$(val b 11)"
  echo "  12  updated on A, deleted on B              -> A=$(val a 12)  B=$(val b 12)"
  echo "  13  deleted on both                         -> A=$(val a 13)  B=$(val b 13)"
  echo "  30  inserted on A only, after the conflicts -> A=$(val a 30)  B=$(val b 30)"
  echo "  31  inserted on B only, after the conflicts -> A=$(val a 31)  B=$(val b 31)"
}

# `resume --wait 120` in the scenarios: resume ends as soon as it knows the outcome, so the limit only matters
# where a new connection to the peer is slow. With Podman 4.9.3 on the CI runner, looking up the peer's name took
# 20 s after a cut, and resume makes two connections (its own question to the peer, then replication's).

alone() { # one conflict by itself: alone LABEL SQL-ON-A SQL-ON-B
  linkcut; q a -e "$2"; q b -e "$3"; linkheal
  both_settled 60 || bad "$1: the changes had not arrived 60 s after the link came back"
  echo "  $1: on A applying B's change is $(sqlthread a); on B applying A's change is $(sqlthread b)"
  Ma resume --wait 120 >/dev/null 2>&1; Mb resume --wait 120 >/dev/null 2>&1; both_caught 30
}

ddl_conflict() { # the same table created on both sides while the link is down: ddl_conflict MODE
  local out rc t0
  linkcut
  q a -e "create table app.d (id int primary key)"; q b -e "create table app.d (id int primary key, x int)"
  linkheal; t0=$(ms)
  both_settled 60 && echo "  both nodes had dealt with the other's statement $(( $(ms) - t0 )) ms after the link came back" || bad "the statements had not arrived 60 s after the link came back"
  out=$(Ma status --timeout 3); rc=$?; echo "$out" | grep Last_SQL | cut -c1-200 | sed 's/^/  | /'
  [ $rc = 1 ] && [ "$(sqlthread a); $(sqlthread b)" = "stopped, error 1050; stopped, error 1050" ] \
    && ok "the same table created on both sides stops replication ($1 mode)" || bad "DDL conflict not detected ($1 mode): A $(sqlthread a), B $(sqlthread b)"
  out=$(Ma resume --wait 120); rc=$?
  [ $rc = 1 ] && echo "$out" | grep -q "^still stopped: .*Table 'd' already exists" && ok "resume cannot apply it" || bad "resume on DDL conflict (rc=$rc): $(echo "$out" | tail -1 | cut -c1-160)"
  check "resume --skip on A" Ma resume --skip --wait 120
  check "resume --skip on B" Mb resume --skip --wait 120
  check "status says HEALTHY" Ma status
  out=$(Ma verify); rc=$?; echo "$out" | sed 's/^/  | /'
  [ $rc = 1 ] && echo "$out" | grep -q 'columns or primary key differ' && ok "verify reports the table whose structure now differs" || bad "structure difference"
}
t03() { echo "== t03 partition, both sides change the same rows (--on-conflict continue, the default)"
  local out rc
  schema; conflicts; both_caught 60; sleep 1; cases
  check "replication kept running through the conflicts (status HEALTHY)" Ma status
  [ "$(val a 20)" = B-ins ] && [ "$(val b 20)" = A-ins ] && [ "$(val a 10)" = B-upd ] && [ "$(val b 10)" = A-upd ] \
    && ok "same-key insert and double update end up swapped: each node holds the other's row" || bad "expected swapped rows"
  [ "$(val a 11)$(val a 12)$(val a 13)$(val b 11)$(val b 12)$(val b 13)" = "(gone)(gone)(gone)(gone)(gone)(gone)" ] \
    && ok "a delete on either side wins on both" || bad "delete cases"
  [ "$(val b 30)" = A-only ] && [ "$(val a 31)" = B-only ] && ok "rows written after the conflicts crossed over" || bad "later rows"
  out=$(Ma verify); rc=$?; echo "$out" | sed 's/^/  | /'
  [ $rc = 1 ] && echo "$out" | grep -q '2 rows differ, 0 only here, 0 only on the peer' && ok "verify finds exactly the two swapped rows" || bad "verify after conflicts"
  q a --init-command='set session sql_log_bin=0' -e "insert into app.t values (40,'A-unreplicated')"
  out=$(Ma repair --keep 1 --wait 2 --settle 2); rc=$?; echo "$out" | sed 's/^/  | A: /'
  [ $rc = 1 ] && ok "repair on the node being kept copies nothing and says the peer has work to do" || bad "repair on A (rc=$rc)"
  out=$(Mb repair --keep 1 --wait 2 --settle 2); rc=$?; echo "$out" | sed 's/^/  | B: /'
  [ $rc = 0 ] && ok "repair on the other node copies the kept rows" || bad "repair on B (rc=$rc)"
  check "verify says IDENTICAL after repair on both nodes" Ma verify --wait 10
  [ "$(val a 20)$(val b 20)$(val a 10)$(val b 10)" = "B-insB-insB-updB-upd" ] && ok "both now have the rows as node 1 held them (for swapped rows that is what node 2 wrote)" || bad "kept rows: $(show 'select id,v from app.t where id in (10,20)')"
  [ "$(val b 40)" = A-unreplicated ] && ok "a row that existed on one node only was copied, not deleted" || bad "one-sided row"
  ddl_conflict continue
}

t04() { echo "== t04 the same conflicts with --on-conflict stop, and a DDL conflict"
  local out rc
  rig_down; UP_EXTRA="--on-conflict stop"; rig_up || { bad "rig with --on-conflict stop"; return; }
  schema; conflicts
  both_settled 60 || bad "the conflicting changes had not arrived 60 s after the link came back"
  cases
  out=$(Ma status --timeout 3); rc=$?; echo "$out" | grep -E 'pulls|Last_SQL' | cut -c1-230 | sed 's/^/  | /'
  [ $rc = 1 ] && echo "$out" | grep -q 'Duplicate entry' && ok "replication stopped at the first conflict and status shows why" || bad "status in stop mode"
  [ "$(val a 31)" = "(gone)" ] && [ "$(val b 30)" = "(gone)" ] && ok "everything after the conflict is held back on both nodes" || bad "held back"
  out=$(Ma resume --wait 120); rc=$?; echo "$out" | cut -c1-200 | sed 's/^/  | A: /'; [ $rc = 0 ] && ok "resume on A" || bad "resume on A"
  check "resume on B" Mb resume --wait 120
  both_caught 60; check "status says HEALTHY after resume" Ma status
  [ "$(q a -e 'select @@global.slave_exec_mode')" = STRICT ] && ok "the node is back in stop mode" || bad "mode not restored"
  cases
  out=$(Ma verify); echo "$out" | sed 's/^/  | /'
  Ma repair --keep 2 --wait 2 --settle 2 >/dev/null; Mb repair --keep 2 --wait 2 --settle 2 >/dev/null
  check "verify says IDENTICAL after repair --keep 2 on both" Ma verify --wait 10
  [ "$(val a 20)$(val b 20)" = "A-insA-ins" ] && ok "both now have the row as node 2 held it" || bad "keep 2: $(show 'select id,v from app.t where id=20')"
  echo "  each case by itself in stop mode:"
  q a -e "replace into app.t values (50,'base'),(51,'base'),(52,'base'),(53,'base')"; both_caught 30
  alone "same key inserted on both " "insert into app.t values (60,'A')"   "insert into app.t values (60,'B')"
  alone "same row updated on both  " "update app.t set v='A' where id=50"  "update app.t set v='B' where id=50"
  alone "deleted on A, updated on B" "delete from app.t where id=51"       "update app.t set v='B' where id=51"
  alone "deleted on both           " "delete from app.t where id=52"       "delete from app.t where id=52"
  check "status says HEALTHY after resuming each" Ma status
  ddl_conflict stop
  rig_down; UP_EXTRA=; rig_up || bad "rig back to defaults"
}

t05() { echo "== t05 node B stopped, A keeps writing"
  local i t0
  schema; q a -e "delete from app.k"; both_caught 30
  t0=$(ms); $CT stop -t 60 ${RIG}-b >/dev/null; echo "  clean stop of B took $(( $(ms) - t0 )) ms"
  for i in $(seq 1 500); do echo "insert into app.k values ($i);"; done | q a
  [ "$(q a -e 'select count(*) from app.k')" = 500 ] && ok "A accepted 500 writes alone" || bad "A alone"
  Ma status --timeout 3 >/dev/null 2>&1; [ $? = 1 ] && ok "status says DEGRADED" || bad "status with B down"
  local degraded check_rc
  degraded=$(Ma check --json); check_rc=$?
  if [ "$check_rc" = 1 ] && echo "$degraded" | python3 -c '
import json, sys
r = json.load(sys.stdin)
sys.exit(0 if not r["healthy"] and "peer_unavailable" in r["reasons"] else 1)'; then
    ok "check reports peer_unavailable"
  else bad "expected peer_unavailable: $degraded (rc=$check_rc)"; fi
  $CT start ${RIG}-b >/dev/null; t0=$(ms)
  waitq b 'select count(*) from app.k' 500 120 >/dev/null && ok "B has all 500 rows $(( $(ms) - t0 )) ms after it was started again" || bad "B did not catch up"
  wait_healthy; check "verify says IDENTICAL" Ma verify --wait 30
}

t06() { echo "== t06 A killed (SIGKILL) while a client is writing"
  local i acked last ca cb t0 tk w
  schema; q a -e "delete from app.k"; both_caught 30
  # The writer runs in B's container and reaches A over the link, like an application on another machine.
  # A client inside A's container is killed together with A, and whatever it had not yet flushed is lost
  # with it: on one host the record of acknowledgements ended at exactly 8192 bytes, in the middle of a line.
  # --unbuffered makes the client write each acknowledgement out as it arrives.
  # The password goes into an option file in B's container over stdin, never onto a command line.
  w=$($M secret)
  echo "create user if not exists 't06writer'@'%' identified by '$w'; grant insert on app.k to 't06writer'@'%';" | q a; both_caught 30
  printf '[client]\nuser=t06writer\npassword=%s\nhost=%s\n' "$w" "${RIG}-a" | $CT exec -i ${RIG}-b sh -c 'umask 077; cat > /tmp/t06.cnf'
  # `|| break`: where SIGPIPE is ignored (a CI runner), echo fails instead of ending the loop once the client is gone
  for i in $(seq 1 9000); do echo "insert into app.k values ($i); select $i;" || break; done 2>/dev/null \
    | $CT exec -i ${RIG}-b mariadb --defaults-extra-file=/tmp/t06.cnf -N -B --unbuffered > "$WORK/acked.txt" 2>"$WORK/acked.err" &
  w=$!; sleep 2; $CT kill -s KILL ${RIG}-a >/dev/null; tk=$(ms)
  # the writer ends by itself when its connection breaks; if the break never reaches it, end it after 20 s
  for i in $(seq 100); do kill -0 "$w" 2>/dev/null || break; sleep 0.2; done
  if kill -0 "$w" 2>/dev/null; then echo "  the writer did not notice the kill within 20 s; stopping it"; kill "$w" 2>/dev/null; fi
  wait
  acked=$(wc -l < "$WORK/acked.txt" | tr -d ' '); last=$(tail -n 1 "$WORK/acked.txt")
  echo "  the writer stopped with: $(tr '\n' ' ' < "$WORK/acked.err" | cut -c1-160)"
  # keys were sent in order, one acknowledgement per line: a complete record of N lines ends with the line "N"
  [ "$acked" -gt 0 ] && [ "$last" = "$acked" ] && [ "$(tail -c 1 "$WORK/acked.txt" | wc -l | tr -d ' ')" = 1 ] \
    && ok "the record of acknowledgements is complete: $acked lines, $(wc -c < "$WORK/acked.txt" | tr -d ' ') bytes, last line $last" || bad "acknowledgement record: $acked lines, last line '$last'"
  while [ $(( $(ms) - tk )) -lt 3000 ]; do sleep 0.1; done
  cb=$(q b -e "select count(*) from app.k where id <= ${acked:-0}")
  echo "  the client got $acked acknowledgements (last key $last); B has $cb of those rows $(( $(ms) - tk )) ms after the kill"
  [ "$(q b -e "replace into app.t values (600, 'b-alone'); select row_count() > 0")" = 1 ] && ok "B keeps accepting writes" || bad "B alone"
  $CT start ${RIG}-a >/dev/null 2>&1; t0=$(ms)
  for i in $(seq 300); do ca=$(q a -e 'select count(*) from app.k' 2>/dev/null); cb=$(q b -e 'select count(*) from app.k'); [ -n "$ca" ] && [ "$ca" = "$cb" ] && [ "$ca" -ge "$acked" ] && break; sleep 0.2; done
  [ "$ca" = "$cb" ] && [ "$ca" -ge "$acked" ] && ok "after restart both have $ca rows (>= $acked acknowledged), equal $(( $(ms) - t0 )) ms after A was started" || bad "after kill: A=$ca B=$cb acked=$acked"
  ca=$(q a -e "select count(*) from app.k where id <= ${acked:-0}"); cb=$(q b -e "select count(*) from app.k where id <= ${acked:-0}")
  [ "$ca" = "$acked" ] && [ "$cb" = "$acked" ] && ok "every acknowledged row is on both nodes ($ca on A, $cb on B, of $acked)" || bad "acknowledged rows missing: A=$ca B=$cb of $acked"
  wait_healthy
  q a -e "drop user if exists 't06writer'@'%'"; $CT exec ${RIG}-b rm -f /tmp/t06.cnf; both_caught 30
  check "verify says IDENTICAL" Ma verify --wait 30
}

t07() { echo "== t07 node B loses its disk"
  local t0 out rc s
  schema
  q a app -e "create table if not exists app.bulk (id int primary key, v char(32)); insert ignore into app.bulk select seq, md5(seq) from seq_1_to_50000;
          create user if not exists 'appuser'@'%' identified by 'app-pw-1'; grant select, insert on app.* to 'appuser'@'%'"
  q b -e "insert into app.s (v) values ('b-before')"; both_caught 60
  s=$(q a -e 'select @@gtid_slave_pos')
  linkcut_a; ct_rm 20 ${RIG}-b >/dev/null; $CT volume rm ${RIG}-b-data >/dev/null
  q a -e "insert into app.t values (700,'while-b-was-gone')"
  out=$(node_up b 2>&1); rc=$?; echo "$out" | head -3 | cut -c1-200 | sed 's/^/  | /'
  [ $rc = 2 ] && [ "$(q b -e 'show databases' | grep -c '^app$')" = 0 ] && ok "an empty node that cannot ask its peer refuses to join (without --first)" || bad "empty node with unreachable peer (rc=$rc)"
  linkheal_a; sleep 1; t0=$(ms)
  out=$(Mb join); rc=$?; echo "$out" | sed 's/^/  | /'
  [ $rc = 0 ] && ok "join copied the peer's data in $(( $(ms) - t0 )) ms (app.bulk alone has 50000 rows)" || bad "join after disk loss"
  wait_healthy && ok "status HEALTHY on both: A resumed pulling from the rebuilt B (A's position was $s)" || bad "not healthy after rebuild"
  check "verify says IDENTICAL" Ma verify --wait 30
  [ "$(q b -e "select count(*) from mysql.user where user='appuser'")" = 1 ] && [ "$(q b -e "show grants for 'appuser'@'%'" | grep -c 'ON `app`')" = 1 ] && ok "the application account and its grants exist on the rebuilt node" || bad "account not copied: $(q b -e "show grants for 'appuser'@'%'" | cut -c1-80 | tr '\n' '|')"
  q b -e "insert into app.s (v) values ('b-after')"; q a -e "insert into app.s (v) values ('a-after')"; both_caught 30
  [ "$(q a -e 'select group_concat(id order by id) from app.s')" = "$(q b -e 'select group_concat(id order by id) from app.s')" ] && ok "new writes flow both ways: app.s keys $(q a -e 'select group_concat(id order by id) from app.s')" || bad "writes after rebuild: $(show 'select group_concat(id order by id) from app.s')"
  echo "  positions: $(show 'select @@gtid_binlog_pos, @@gtid_slave_pos')"
}

t08() { echo "== t08 link down for 75 s while both sides write"
  local i t0
  schema; q a -e "delete from app.k"; both_caught 30
  linkcut
  for i in $(seq 1 300); do echo "insert into app.k values ($i);"; done | q a
  for i in $(seq 1001 1300); do echo "insert into app.k values ($i);"; done | q b
  sleep 75
  echo "  while cut: A $(Ma status --timeout 2 | grep 'this node pulls')"
  linkheal; t0=$(ms)
  both_caught 120 && ok "both caught up $(( $(ms) - t0 )) ms after the link came back" || bad "no catch-up after 75 s"
  echo "  reconnect policy seen in A's log: $($CT logs ${RIG}-a 2>&1 | grep -o 'retry-time: [0-9]* *maximum-retries: [0-9]*' | tail -1)"
  check "verify says IDENTICAL" Ma verify --wait 30
}

t09() { echo "== t09 both nodes write at the same time"
  local i t0 ta tb
  schema; q a -e "delete from app.k"; both_caught 30
  t0=$(ms)
  ( for i in $(seq 1 3000); do echo "insert into app.k values ($i);"; done | q a; echo $(( $(ms) - t0 )) > "$WORK/ta" ) &
  ( for i in $(seq 10001 13000); do echo "insert into app.k values ($i);"; done | q b; echo $(( $(ms) - t0 )) > "$WORK/tb" ) &
  wait; ta=$(cat "$WORK/ta"); tb=$(cat "$WORK/tb"); t0=$(ms)
  both_caught 120 && [ "$(q a -e 'select count(*) from app.k')" = 6000 ] && [ "$(q b -e 'select count(*) from app.k')" = 6000 ] \
    && ok "3000 single-row commits on each node at once ($ta ms on A, $tb ms on B); both have 6000 rows $(( $(ms) - t0 )) ms later" || bad "concurrent writes"
  check "verify says IDENTICAL" Ma verify --wait 30
}

t10() { echo "== t10 node B run by systemd (Podman Quadlet)"
  [ "$CT" = podman ] || { skip_scenario "Quadlet is a Podman feature"; return 0; }
  # the generated unit is started by systemd on this host; on macOS podman runs inside a VM and there is no systemd
  [ "$(uname -s)" = Linux ] && command -v systemctl >/dev/null 2>&1 || { skip_scenario "needs systemd on this host ($(uname -s) here)"; return 0; }
  # a CI runner or a plain `su` session has systemd but no user manager to talk to
  systemctl --user show-environment >/dev/null 2>&1 || { skip_scenario "no systemd user session (systemctl --user does not answer)"; return 0; }
  local d=$WORK/quadlet
  schema; ct_rm 60 ${RIG}-b >/dev/null
  # shellcheck disable=SC2046
  $M quadlet $(node_opts b) --out "$d" >/dev/null || { bad "unit generation"; return 1; }
  python3 test/sandbox.py link "$WORK" "$$" "$RIG-b" || { bad "link private test unit"; return 1; }
  if systemctl --user start "${RIG}-b.service"; then
    ok "systemd started the generated unit"
  else
    bad "unit did not start: $(systemctl --user status "${RIG}-b.service" 2>&1 | tail -3)"
    return 1
  fi
  check "join on the systemd-managed node" Mb join
  wait_healthy
  q a -e "insert into app.t values (800,'via-quadlet')"; waitq b "select v from app.t where id=800" via-quadlet 60 >/dev/null && ok "A -> B through the systemd-managed node" || bad "A -> B with Quadlet"
  q b -e "insert into app.t values (801,'from-quadlet-b')"; waitq a "select v from app.t where id=801" from-quadlet-b 60 >/dev/null && ok "B -> A" || bad "B -> A with Quadlet"
  check "verify says IDENTICAL" Ma verify --wait 30
  python3 test/sandbox.py detach "$WORK" "$$" || { bad "detach private test unit"; return 1; }
  node_up b >/dev/null; wait_healthy
}

echo "mariaduet scenarios: $($CT --version), image $IMG, $(date -u +%FT%TZ)"
t11() { echo "== t11 verification and bounded repair"
  local out rc
  q a -e "CREATE DATABASE audit_fixture;
          CREATE TABLE audit_fixture.bytes (id int PRIMARY KEY, x varbinary(40), y varbinary(40));
          CREATE TABLE audit_fixture.people (id int PRIMARY KEY, email varchar(50) UNIQUE)"
  both_caught 60 || { bad "fixture DDL"; return; }
  # Same old delimiter-joined byte string, different column boundaries.
  q a -e "SET sql_log_bin=0; INSERT INTO audit_fixture.bytes VALUES (1, 'a', concat('b',0x1f301f,'c'))"
  q b -e "SET sql_log_bin=0; INSERT INTO audit_fixture.bytes VALUES (1, concat('a',0x1f301f,'b'), 'c')"
  Ma verify --database audit_fixture >/dev/null
  [ $? = 1 ] && ok "embedded separators cannot hide a difference" || bad "different binary columns compared equal"
  q b -e "SET sql_log_bin=0; INSERT INTO audit_fixture.bytes VALUES (2,'x','y')"
  out=$(Ma repair --database audit_fixture --keep 2 --settle 0 --wait 0 --max-rows 1 2>&1); rc=$?
  [ $rc = 1 ] && [ "$(q a -e 'SELECT count(*) FROM audit_fixture.bytes')" = 1 ] && ok "row limit refuses the whole repair" || bad "row budget: $out"
  # REPLACE of id 4 would silently delete id 3 because of the unique email.
  q a -e "SET sql_log_bin=0; INSERT INTO audit_fixture.people VALUES (3,'same')"
  q b -e "SET sql_log_bin=0; INSERT INTO audit_fixture.people VALUES (4,'same')"
  out=$(Ma repair --database audit_fixture --keep 2 --settle 0 --wait 0 2>&1); rc=$?
  [ $rc = 1 ] && [ "$(q a -e 'SELECT id FROM audit_fixture.people')" = 3 ] && ok "repair cannot displace another unique row" || bad "unsafe replacement: $out"
  [ "$(q a -e 'SELECT count(*) FROM audit_fixture.bytes')" = 1 ] && ok "preflight refused before copying other tables" || bad "partial repair"
  q a -e "DROP DATABASE audit_fixture; CREATE DATABASE audit_guard;
          CREATE TABLE audit_guard.parent (id int PRIMARY KEY, x int);
          CREATE TABLE audit_guard.child (id int PRIMARY KEY, ref int,
              FOREIGN KEY(ref) REFERENCES audit_guard.parent(id) ON DELETE CASCADE);
          INSERT INTO audit_guard.parent VALUES (1,10);
          INSERT INTO audit_guard.child VALUES (1,1)"
  both_caught 60 || { bad "FK fixture"; return; }
  q b -e 'SET sql_log_bin=0; UPDATE audit_guard.parent SET x=20 WHERE id=1'
  out=$(Ma repair --database audit_guard --keep 2 --settle 0 --wait 0 2>&1); rc=$?
  if [ $rc = 1 ] && echo "$out" | grep -q 'incoming foreign key' && [ "$(q a -e 'SELECT count(*) FROM audit_guard.child')" = 1 ]; then
    ok "REPLACE cannot cascade into an unrelated table"
  else bad "unsafe cascade: $out"; fi
  q a -e "DROP DATABASE audit_guard; CREATE DATABASE audit_guard;
          CREATE TABLE audit_guard.ledger (id int PRIMARY KEY, x int);
          CREATE TRIGGER audit_guard.rewrite BEFORE INSERT ON audit_guard.ledger FOR EACH ROW SET NEW.x=10"
  both_caught 60 || { bad "trigger fixture"; return; }
  q b -e 'SET sql_log_bin=0; INSERT INTO audit_guard.ledger VALUES (1,20)'
  out=$(Ma repair --database audit_guard --keep 2 --settle 0 --wait 0 2>&1); rc=$?
  if [ $rc = 1 ] && echo "$out" | grep -q 'trigger' && [ "$(q a -e 'SELECT count(*) FROM audit_guard.ledger')" = 0 ]; then
    ok "repair refuses tables with triggers"
  else bad "trigger preflight: $out"; fi
  q a -e "DROP DATABASE audit_guard; CREATE DATABASE audit_guard;
          CREATE TABLE audit_guard.amount (id int PRIMARY KEY, x int)"
  both_caught 60 || { bad "column type fixture"; return; }
  q b -e "SET sql_log_bin=0; ALTER TABLE audit_guard.amount MODIFY x bigint"
  out=$(Ma verify --database audit_guard --json); rc=$?
  if [ $rc = 1 ] && echo "$out" | grep -q 'audit_guard.amount'; then
    ok "equal empty tables with different column types are not identical"
  else bad "different schemas certified equal: $out"; fi
  q b -e "SET sql_log_bin=0; INSERT INTO audit_guard.amount VALUES (1,3000000000)"
  out=$(Ma repair --database audit_guard --keep 2 --settle 0 --wait 0 2>&1); rc=$?
  if [ $rc = 1 ] && echo "$out" | grep -q 'structure differs' && [ "$(q a -e 'SELECT count(*) FROM audit_guard.amount')" = 0 ]; then
    ok "type mismatch blocks writes before an out-of-range value reaches the target"
  else bad "type preflight: $out"; fi
  q a -e 'DROP DATABASE audit_guard'
  q a -e 'CREATE DATABASE audit_bag; CREATE TABLE audit_bag.events (x int)'
  both_caught 60 || { bad "duplicates fixture"; return; }
  q a -e 'SET sql_log_bin=0; INSERT INTO audit_bag.events VALUES (1),(1)'
  q b -e 'SET sql_log_bin=0; INSERT INTO audit_bag.events VALUES (2),(2)'
  out=$(Ma verify --database audit_bag --json); rc=$?
  if [ $rc = 1 ] && echo "$out" | grep -q 'audit_bag.events'; then
    ok "duplicate rows cannot cancel each other out"
  else bad "different duplicate rows certified equal: $out"; fi
  out=$(Ma verify --database audit_bogus --json 2>&1); rc=$?
  [ $rc = 2 ] && ok "an unknown database cannot pass verification" || bad "empty scope certified equal: $out"
  q a -e 'DROP DATABASE audit_bag'
  both_caught 60 || bad "cleanup"
}

# This client has only SELECT and INSERT on the fixture table. The peer's
# replication login and the local maintenance account are separate identities.
app_insert() {
  "$CT" exec -i "$RIG-$1" mariadb --protocol=SOCKET -u orders_app app -N -B -e "INSERT INTO t VALUES ($2,'app')"
}

denied() {
  local out
  if out=$(app_insert "$1" "$2" 2>&1); then return 1; fi
  grep -q 'ERROR 1290' <<< "$out"
}

t12() { echo "== t12 keep application writers frozen on restart until an operator grants one side"
  local UP_EXTRA="--read-only --on-conflict stop" side out rc
  rig_up || { bad "read-only pair"; return; }
  schema || { bad "read-only schema replication"; return; }
  for side in a b; do
    q "$side" -e "SET SESSION sql_log_bin=0; CREATE USER orders_app@localhost;
        GRANT SELECT,INSERT ON app.t TO orders_app@localhost" || { bad "application login"; return; }
    check "server $side rejects the application at startup" denied "$side" 91
  done
  check "no application writer on either side" Ma check --writer none
  q a -e 'SET GLOBAL read_only=OFF' || { bad "enable server 1"; return; }
  check "writer id is independent of probe direction" Mb check --writer 1
  out=$(Ma check --writer 2 --json); rc=$?
  if [ "$rc" = 1 ] && grep -q local_unexpected_writer <<< "$out" && grep -q peer_writer_missing <<< "$out"; then
    ok "checking the wrong writer reports both mismatches"
  else bad "wrong writer: $out"; fi
  check "server 1 takes an insert" app_insert a 1
  check "replication applies the write to the read-only server" waitq b 'SELECT v FROM app.t WHERE id=1' app
  linkcut || { bad "partition"; return; }
  check "isolation did not open server 2" denied b 92
  q a -e 'SET GLOBAL read_only=ON' || bad "freeze server 1"
  check "a frozen server rejects a new insert" denied a 93
  linkheal || { bad "reconnect"; return; }
  wait_healthy && Ma check --writer none && Ma verify --wait 30 || { bad "handoff preflight"; return; }
  q b -e 'SET GLOBAL read_only=OFF' || { bad "enable server 2"; return; }
  check "only server 2 is writable" Ma check --writer 2
  check "old writer still rejects the application" denied a 94
  check "the approved writer accepts a second insert" app_insert b 2
  check "second row reached the old writer" waitq a 'SELECT v FROM app.t WHERE id=2' app
  "$CT" restart -t 60 "$RIG-b" >/dev/null || { bad "restart"; return; }
  wait_healthy || { bad "replication after restart"; return; }
  check "the temporary write grant did not survive restart" Mb check --writer none
  check "the restarted writer rejects a real app insert" denied b 95
  check "both tables still match" Ma verify --wait 30
  [ "$(q a -e 'SELECT GROUP_CONCAT(id ORDER BY id) FROM app.t')" = "1,2" ] && ok "only approved rows are present" || bad "unexpected rows"
  Mb down >/dev/null || { bad "stop test writer"; return; }
  UP_EXTRA=""
  out=$(node_up b 2>&1); rc=$?
  if [ "$rc" != 0 ] && grep -q 'requires --read-only' <<< "$out"; then
    ok "cannot drop the boot policy by omitting an option"
  else bad "unsafe configuration reuse: $out"; return; fi
  UP_EXTRA="--read-only"
  node_up b >/dev/null && wait_healthy && Ma check --writer none >/dev/null && ok "guarded start with saved credentials" || bad "guarded restart"
}

refill_b() { ct_rm 20 "$RIG-b" >/dev/null; "$CT" volume rm "$RIG-b-data" >/dev/null; node_up b 2>&1; }

t13() { echo "== t13 values and keys whose printed form is not the stored value"
  local out rc keys="x'FF00FE0A5C27800980C3288899AABBCC',x'00112233445566778899AABBCCDDEEFF',x'31323334353637383930414243444546'"
  q a -e "CREATE DATABASE exact;
          CREATE TABLE exact.f (id binary(16) PRIMARY KEY, v float, changed timestamp DEFAULT current_timestamp ON UPDATE current_timestamp);
          CREATE TABLE exact.at (t timestamp PRIMARY KEY, v int);
          CREATE TABLE exact.sv (id int PRIMARY KEY, v int, since timestamp(6) GENERATED ALWAYS AS ROW START,
              till timestamp(6) GENERATED ALWAYS AS ROW END, PERIOD FOR SYSTEM_TIME (since, till)) WITH SYSTEM VERSIONING;
          CREATE TABLE exact.audited (id int PRIMARY KEY, v float, hits int, edge float(10,2));
          CREATE TRIGGER exact.count_updates BEFORE UPDATE ON exact.audited FOR EACH ROW SET NEW.hits = OLD.hits + 1;
          CREATE TABLE exact.bag (v float);
          INSERT INTO exact.f VALUES (x'01',16777213,'2020-01-01'),(x'02',0.123456789,'2020-01-01'),(x'03',NULL,'2020-01-01');
          INSERT INTO exact.sv (id,v) VALUES (1,1); INSERT INTO exact.audited VALUES (1,1234567.8,0,99999999); INSERT INTO exact.bag VALUES (16777213)"
  both_caught 60 || { bad "fixture"; return; }
  check "a system-versioned table is covered by verify" Ma verify --database exact --require-table exact.sv
  q b -e "SET sql_log_bin=0; UPDATE exact.f SET v=16777212, changed=changed WHERE v>1; UPDATE exact.sv SET v=2"
  out=$(Ma verify --database exact); rc=$?; echo "$out" | sed 's/^/  | /'
  [ $rc = 1 ] && grep -q 'exact.f ' <<< "$out" && ok "FLOAT values that print alike are reported as different" || bad "FLOAT difference (rc=$rc)"
  grep -q 'exact.sv ' <<< "$out" && ok "a difference in a system-versioned table is reported" || bad "versioned difference"
  out=$(Mb repair --database exact --keep 1 --wait 0 --settle 0 2>&1); rc=$?
  [ $rc = 1 ] && grep -q 'system versioning' <<< "$out" && ok "repair leaves system-versioned tables to the operator" || bad "versioned repair: $out"
  q b -e "SET sql_log_bin=0; UPDATE exact.sv SET v=1"
  q a -e "SET sql_log_bin=0; INSERT INTO exact.f SELECT id, 1/3, '2020-01-01' FROM (SELECT x'FF00FE0A5C27800980C3288899AABBCC' id
          UNION SELECT x'00112233445566778899AABBCCDDEEFF' UNION SELECT x'31323334353637383930414243444546') k;
          SET time_zone='+00:00'; INSERT INTO exact.at VALUES ('2026-01-02 03:04:05', 7)"
  for rc in a b; do q $rc -e "SET GLOBAL time_zone='+09:00'"; done
  out=$(Mb repair --database exact --keep 1 --wait 0 --settle 0); rc=$?; echo "$out" | sed 's/^/  | /'
  [ $rc = 0 ] && [ "$(q b -e "SELECT count(*) FROM exact.f WHERE id IN ($keys)")" = 3 ] && ok "repair copies binary keys" || bad "binary keys (rc=$rc)"
  [ "$(q b -e 'SELECT count(*) FROM exact.at')" = 1 ] && ok "repair copies a TIMESTAMP key when the server is not in UTC" || bad "TIMESTAMP key"
  check "FLOAT values are exact after repair" Mb verify --database exact
  [ "$(q b -e "SET time_zone='+00:00'; SELECT count(*) FROM exact.f WHERE changed='2020-01-01'")" = 6 ] \
    && ok "repair did not move ON UPDATE columns" || bad "ON UPDATE columns"
  out=$(refill_b); rc=$?; echo "$out" | sed 's/^/  | /'
  [ $rc = 0 ] && grep -q 'exact.bag .*WARNING.*no primary key' <<< "$out" && ! grep -q 'exact.f .*WARNING' <<< "$out" \
    && ok "a refill names the table whose FLOAT values it could not copy exactly" || bad "refill warning"
  out=$(Ma verify --database exact --wait 10); rc=$?; echo "$out" | sed 's/^/  | /'
  [ $rc = 1 ] && [ "$(grep -c '^  exact' <<< "$out")" = 1 ] && grep -q 'exact.bag ' <<< "$out" && ok "all other tables are exact after the refill" || bad "refill"
  [ "$(q b -e 'SELECT cast(v AS double), hits FROM exact.audited' | tr '\t' ' ')" = "1234567.75 0" ] && ok "the refill fired no trigger" || bad "trigger fired"
  [ "$(q b -e "SELECT count(*) FROM information_schema.triggers WHERE trigger_schema='exact'")" = 1 ] && ok "the trigger exists on the refilled node" || bad "trigger missing"
  wait_healthy; q a -e "SET GLOBAL time_zone='SYSTEM'; DROP DATABASE exact"; both_caught 60 || bad "cleanup"
}

t14() { echo "== t14 a copy that breaks off, and a new shared secret"
  local out rc
  # mariadb-dump stops at a view whose table is gone
  q a -e "CREATE DATABASE broken; CREATE TABLE broken.t (id int PRIMARY KEY); INSERT INTO broken.t VALUES (1);
          CREATE TABLE broken.gone (id int); CREATE VIEW broken.v AS SELECT * FROM broken.gone; DROP TABLE broken.gone"
  both_caught 60 || { bad "fixture"; return; }
  out=$(refill_b); rc=$?; echo "$out" | sed 's/^/  | /'
  [ $rc = 2 ] && grep -q 'only partly filled' <<< "$out" && ok "a copy that breaks off says that the node has to be emptied" || bad "broken copy (rc=$rc)"
  out=$(Mb join 2>&1); rc=$?; echo "$out" | sed 's/^/  | /'
  [ $rc = 2 ] && [ -z "$(q b -e 'SHOW SLAVE STATUS')" ] && ok "join refuses the partly filled node" || bad "join on a partly filled node (rc=$rc)"
  q a -e "DROP VIEW broken.v"
  out=$(refill_b); rc=$?
  [ $rc = 0 ] && wait_healthy && ok "an emptied node is filled again" || bad "second copy: $out"
  check "no marker is left behind" test "$(q b -e "SELECT count(*) FROM information_schema.tables WHERE table_schema='mariaduet'")" = 1
  check "verify says IDENTICAL" Ma verify --wait 30

  Ma down >/dev/null; Mb down >/dev/null
  (umask 077; $M secret > "$WORK/secret.new") && mv "$WORK/secret.new" "$WORK/secret"
  node_up a >/dev/null && node_up b >/dev/null || { bad "start with a new secret"; return; }
  wait_healthy && ok "both directions connect with the new secret after up on both nodes" || bad "new secret"
  for rc in a b; do q $rc -e 'STOP SLAVE; START SLAVE'; done
  wait_healthy && ok "both directions reconnect" || bad "reconnect"
  q a -e "INSERT INTO broken.t VALUES (2)"; q b -e "INSERT INTO broken.t VALUES (3)"; both_caught 60
  check "verify says IDENTICAL" Ma verify --wait 30
  q a -e "DROP DATABASE broken"; both_caught 60 || bad "cleanup"
}

env_header

T0=$(ms); rig_up || { echo "rig failed"; exit 2; }
echo "two nodes started and joined in $(( $(ms) - T0 )) ms ($(q a -e 'select @@version'))"
image_header
previous=""
for t in "$@"; do
  if [ "$previous" = t12 ]; then rig_up || { echo "could not restore the default pair"; exit 2; }; fi
  run_scenario "$t"
  previous="$t"
done
echo "# wall time: $(( ($(ms) - T0) / 1000 )) s from the start of the rig to the end of the last scenario"
echo "== result: $PASS ok, $FAIL failed"
[ "${KEEP:-0}" = 1 ] || rig_clean
[ "$FAIL" = 0 ] || exit 1
[ "$PASS" -gt 0 ] || { echo "no checks ran (all selected scenarios skipped)" >&2; exit 77; }
