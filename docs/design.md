# Design notes

## Layout

```
        server 1                                   server 2
 +--------------------------+               +--------------------------+
 | container "mariaduet"    |    3306/TLS   | container "mariaduet"    |
 |  mariadbd  (node id 1)   | <-----------> |  mariadbd  (node id 2)   |
 |   binlog: own writes     |               |   binlog: own writes     |
 |   replica of node 2      |               |   replica of node 1      |
 +--------------------------+               +--------------------------+
   volume: /var/lib/mysql                     volume: /var/lib/mysql
   ~/.config/mariaduet/NAME (root.pw, local.cnf, peer.cnf)
```

One container per server, nothing else: no proxy, no agent, no third node.
Each MariaDB is a primary for its own writes and a replica of the other. One
TCP port crosses the link.

The `mariaduet` command runs on a node and reaches both databases through the
client programs inside its own container: the local server as `root` over the
socket (`local.cnf`), the peer over TCP as the read-only account `mariaduet`
(`peer.cnf`).

## The server settings and why

| Setting | Why |
|---|---|
| `server_id = gtid_domain_id = N` (1 or 2) | Each node writes its own GTID domain. A position such as `1-1-724` then says exactly "node 1's writes up to 724", whoever holds it. |
| `log_bin`, `binlog_format=ROW` | Row events carry the row itself, so applying them does not depend on the other node having executed the same statements in the same order. |
| `log_slave_updates=OFF` | A node's binlog contains only what was written on that node. The peer asks for "your writes after X" and gets nothing of its own back. |
| `MASTER_USE_GTID=slave_pos` | The position of the peer's writes is stored in an InnoDB table and updated in the same transaction as the rows, so it survives a crash. |
| `auto_increment_increment=2`, `auto_increment_offset=N` | Node 1 hands out odd keys, node 2 even keys. |
| `sync_binlog=1` | The server default is 0: after a crash the binlog may miss transactions the storage engine has. A row that is in the table but not in the binlog never reaches the peer. |
| `slave_net_timeout=10`, heartbeat every 2 s, reconnect every 2 s | The default is 60 s of silence before a replica decides the link is dead. See below. |
| `master_retry_count=0` | The default is 100000 attempts; with a 2 s retry interval that is about 55 hours, after which the replica gives up for good. 0 means never give up. |
| `gtid_strict_mode=ON` | Refuses out-of-order GTIDs, which would mean two servers writing into the same domain. |
| `slave_exec_mode` | `IDEMPOTENT` for `--on-conflict continue`, `STRICT` for `stop`. It decides what happens to row changes only. |
| `slave_ddl_exec_mode=STRICT` | The server default is `IDEMPOTENT`, and with it a table created on both nodes under the same name did not stop replication and left the two schemas different. See "Schema (DDL) conflicts" below. |

### Why the 10 second network timeout

Measured during development with the default `slave_net_timeout=60` (not part
of `scenarios.sh`): after a 15 s cut both replication threads still showed
`Slave_IO_Running: Yes`, because nothing had told them the link was gone. When
the link came back, one direction resumed after 0.7 s and the other after
11.6 s, waiting for TCP to retransmit. With `slave_net_timeout=10` the thread
notices the silence, reconnects every 2 s, and both directions resumed within
1.2 to 2.3 s after cuts of 15 s and 75 s. These numbers come from one
development run on the x86_64 Podman host, not from `scenarios.sh`; what
`scenarios.sh` measures with the 10 s setting is in
[scenarios.md](scenarios.md) (t02 and t08).

## Conflicts

MariaDB's replication has no conflict detection. What happens when both nodes
change the same row while they cannot see each other follows from how a row
event is applied. The `continue` column is `scenarios.sh` t03. The `stop`
column is the part of t04 that makes each conflict by itself ("each case by
itself in stop mode"), where A and B are the two nodes; both columns came out
the same on x86_64 with Podman and on arm64 with Docker
([scenarios.md](scenarios.md)).

| Both sides did | `continue` (IDEMPOTENT) | `stop` (STRICT) |
|---|---|---|
| insert the same key | each node ends up with the **other** node's row | replication stops on both nodes (error 1062) |
| update the same row | each node ends up with the **other** node's row | **nothing stops**: both nodes keep applying, and each node ends up with the **other** node's row |
| delete on A, update on B | the row is gone on both | replication stops on A, the node that deleted (error 1032: the row B updated is not there); B applies A's delete and keeps running |
| delete on both | the row is gone on both | replication stops on both nodes (error 1032) |

When several conflicts happen in one partition, as in the first part of t04,
`stop` halts at the first one, and every later change from the peer waits
behind it, including rows that only one side touched.

Two things follow.

**`stop` does not prevent silent divergence.** A double update is applied
without complaint in either mode: the apply threads stay `running`, `status`
has nothing to report, and the two nodes hold different values (in a
supplementary run in stop mode, A had written `A`, B had written `B`, and
afterwards A held `B` and B held `A`). What `stop` adds is that it also halts
on harmless cases (a row deleted twice), and once it halts, every later change
from the peer waits, so the two nodes drift further apart until someone runs
`mariaduet resume`.

**`continue` never halts on a row conflict**, and the only rows that end up
different are rows both sides inserted or updated. That is why it is the
default. The rows are swapped, not merged: node 1 holds what node 2 wrote and
the other way round. `verify` lists them and `repair --keep N` makes both nodes
hold what node N holds now.

`resume` (without `--skip`) applies the waiting change the way `continue`
would, then puts the node back into `STRICT`. After it, the rows of a stopped
insert conflict are swapped as well (t04).

`resume` restarts both replication threads. With GTID positions the node then
drops what it had fetched and asks the peer again, starting after the last
change it applied, so the change that stopped replication has to arrive a
second time. That is why `resume` needs the peer: it first asks the peer for
the position of its last write, and it reports success only when this node is
connected again and has applied everything up to that position. If the apply
thread stops again, it prints the error and exits 1. If the peer cannot be
reached, it changes nothing, says so and exits 1. `resume` on a node whose
apply thread is running but whose connection to the peer is not up also exits
1: whether the next change can be applied only shows once it has been
fetched.

The first published commit did not wait for the connection. It looked 0.5 s
after the restart, found the apply thread running, and said
`replication resumed`. On the CI runner a new connection took 10 to 15 s in
some runs, so the node was back in `STRICT` before the change had arrived,
and replication stopped at the same change again
([scenarios.md](scenarios.md#the-ci-runner)).

Counters (`balance = balance - 10` on both sides) cannot be reconciled by any
of this. Row events carry values, not arithmetic: one of the two decrements is
lost.

### Schema (DDL) conflicts

Row conflicts are governed by `slave_exec_mode`. Statements that change the
schema are governed by a separate setting, `slave_ddl_exec_mode`, and its
server default is `IDEMPOTENT`.

What the default did, measured with the same table name created on both sides
while the link was down (A: `create table app.d (id int primary key)`,
B: `create table app.d (id int primary key, x int)`):

- On x86_64 with Podman, in a run of `scenarios.sh` made before mariaduet set
  this option (so the server default applied, together with
  `--on-conflict stop`): replication did not stop, the check "DDL conflict not
  detected" failed, and `verify` reported `app.d  columns or primary key
  differ`.
- On arm64 with Docker, with the default put back on purpose
  (`--server-arg=--slave-ddl-exec-mode=IDEMPOTENT`, `--on-conflict stop`):
  `status` said HEALTHY, both apply threads were running, and each node ended
  up with the **other** node's definition (A had `id, x`, B had `id`). In a
  second table where each side had also inserted a row before the link came
  back, each node afterwards held only the other node's row: its own table,
  with the row in it, had been replaced.

So with the server default a schema conflict is as silent as a double update,
and it can take rows with it. mariaduet therefore always starts the server
with `--slave-ddl-exec-mode=STRICT`, whatever `--on-conflict` says. With it,
in both modes and on both hosts (t03 and t04):

- replication stops on both nodes with `Table 'd' already exists`, and
  `status` shows the statement that could not be applied;
- `resume` cannot apply it (exit 1); `resume --skip` on each node discards
  the incoming statement and replication runs again;
- skipping does not reconcile anything: the two definitions still differ, and
  `verify` says so (`columns or primary key differ`). Making the two schemas
  equal again is manual work.

Only `CREATE TABLE` against `CREATE TABLE` was measured. Other schema
conflicts (`ALTER` on both sides, `DROP` on one side and a write on the other)
were not.

## status

`status` does not trust `SHOW SLAVE STATUS` alone. With both connections
already open, it writes a row into `mariaduet.canary` on this node, reads the
GTID of that write, and calls `MASTER_GTID_WAIT` with it on the peer. The time
printed runs from just before the write until the peer has applied it, so it
includes the local commit (an fsync, because of `sync_binlog=1`).

The other direction is checked without writing to the peer: `status` reads the
peer's current binlog position and waits until this node has applied it.

The first two lines of `status` carry the MariaDB version of each node, so a
pair that runs two different versions is visible at a glance.

## serve

[routing.md](routing.md) describes the answers. The reasons behind them:

- Each node has its own polling thread, and a request only reads the last
  results. The number of clients in the container does not depend on the number
  of requests. A peer that hangs costs its own thread a timeout and does not make
  the answer about this node old. Killing `podman exec` does not end the process
  inside the container, so these probes also run under `timeout` there.
- The probe of this node logs in as root, and root may write in spite of
  `read_only`. So a successful login proves nothing about ordinary clients. The
  answer comes from `read_only`, `innodb_read_only` and a locking read that
  matches no row (`SELECT ... WHERE node = 0 FOR UPDATE` on the canary table). A
  global read lock holds that statement up as it holds up a write, for 1 s at
  most. It changes no row and writes nothing to the binary log.
- One failed probe of this node is enough for 503. It is repeated at once, so one
  lost probe costs a fraction of a second and not an interval. The balancer
  decides how many failures it wants (`fall`). For the peer it is the other way
  round: once seen open, it counts as open until that answer is stale.
- A pair with one writer is recognised by the `read-only` file that `up
  --read-only` leaves in the config directory. `read_only` itself cannot tell,
  because opening the writer changes it.
- After a gap a node with one writer asks its peer before it takes writes again.
  A gap is more than `--interval` plus the same again (2 s at most) between two
  answers with a failed probe in between, or more than `--stale-after` without one.
  Shorter ones do not count, because the peer is only asked once per interval
  anyway, and each one would close a healthy writer for another interval. A frozen
  server that comes back does not know that the other one was opened. One attempt
  is enough, answered or not, so a lost peer delays the writer and does not close
  it.
- Two nodes cannot settle who is right when they lose each other. `serve` says
  what this node knows and leaves the decision to the person who opens a writer.

## version

`mariaduet version` prints what a bug report or a change record needs: the
tool version, the Python that runs it, the runtime's own version line, and for
this node's container the image name it was started with, the id of that
image, the registry digests the image was pulled by, and the server version.
The image name alone is not enough, because a tag such as `11.8` moves to a
new build over time; the id and the digest do not. An image that was loaded
from a tar file has no registry digest, and then only the id is printed
(expected from how the runtimes record digests; not measured). The command
does not fail because a part is missing: without a container it prints the
first three lines and says that the container was not found.

The test scripts print the same facts, plus the host's kernel, operating
system, CPUs and memory, at the top of every run (`env_header` and
`image_header` in `test/lib.sh`), so that a saved log says by itself what it
measured.

## verify

Both endpoints must have distinct server IDs 1 and 2. A named database
with no visible base table is an error. An empty selection also fails
when no database was specified. The comparison considers visible
base tables outside the system schemas and the tool's own schema.
System-versioned tables are included with their current rows. Their history
and the start and end time of each row are left out. Sequences are not
compared.
`--require-table database.table` adds a minimum coverage check. A final
catalog read and server ID check can detect changes during a comparison.
Pause writers and DDL because the reads do not share a snapshot.

For each common table it compares column order, names, types, nullability,
collation, extra and generated-column attributes, engine and primary key.
This is a data compatibility check. Compare complete DDL, default values,
secondary indexes, triggers, routines, grants and events separately.

Each non-NULL column contributes 64 hexadecimal characters from SHA-256
over `CAST(column AS BINARY)`. For numbers and times that is the text MariaDB
prints. FLOAT is cast to DOUBLE first: MariaDB prints a FLOAT with 6 digits,
but a DOUBLE with as many as are needed to read it back, and every FLOAT is
exactly representable as a DOUBLE. TIMESTAMP is read in UTC on both nodes.
NULL contributes 64 `x` characters. The fixed widths preserve field boundaries
even in binary columns. SHA-256 over this concatenation gives the row digest.

The first pass compares row counts and the decimal sum of the first 64
bits of each row digest. Identical copies contribute separately, including
when a table has no primary key. The previous XOR aggregate canceled pairs
of identical rows. No finite aggregate rules out collisions. If aggregates
differ and a primary key exists, compare the full digest for each key.
Ambiguous serialized keys stop the comparison. Large differences can require
memory proportional to both tables.

The two reads are concurrent, without a shared transaction. Use `--wait`
for pending changes and pause writers before drawing conclusions.

## repair

An insert waiting for replication, a delete waiting for replication and
an abandoned conflict can all look like a missing row. The operator picks
the current owner of conflicting values with `--keep 1` or `--keep 2`.
An earlier write at one site can now reside on the other.

1. Check the server IDs, GTID sources and threads. `--force` bypasses the
   replication check, so use it only on independently isolated copies.
2. Compare twice, `--settle` seconds apart. If a remaining difference
   changed, stop before copying anything. A resolved difference drops out.
3. Plan all local pulls. `--max-rows` applies to their total. Any table
   mismatch or difference without a primary key blocks a proposed copy.
4. Recheck the pair and refuse planned targets with a secondary UNIQUE key,
   triggers or incoming or outgoing foreign keys. SQL `REPLACE` could
   otherwise delete another row, cascade to children or execute a trigger.
   System-versioned tables are refused because `REPLACE` would add to the
   local history, and FLOAT primary keys because the dump would round them.
5. `--dry-run` reports the plan without copying. Real copies use
   `mariadb-dump --replace --where` and `sql_log_bin=0` locally. Binary key
   columns are written in hexadecimal, because Docker replaces bytes on a
   command line that are not UTF-8. FLOAT columns are then set to the peer's
   exact values. Finally the copied rows are read again on both nodes, and
   any that differ make `repair` exit 1. Run with the same choice on both
   nodes and verify the result.

The checks are point-in-time observations. Keep DDL and writes paused for
the whole operation. Batches can commit independently and a missing row
can be recreated after a deliberate delete. See the [runbook](operations.md).

## join, and filling an empty node

`join` creates the `mariaduet` account and the canary table with
`sql_log_bin=0` (each node does this for itself; if it replicated, the second
node's `CREATE USER` would collide with the first), then `CHANGE MASTER` and
`START SLAVE`.

`CHANGE MASTER` runs every time, because the server does not show which
password it has stored. It discards changes that were fetched and not yet
applied; the peer sends them again. If the peer does not answer and there are
such changes, `join` leaves an unchanged connection as it is.

An empty node whose peer already has data cannot simply start replicating.
With `log_slave_updates=OFF` the peer's binlog holds only the peer's own
writes; what the lost node once wrote exists on the peer only as rows. So
`join` on an empty node, in this order:

1. creates the table `mariaduet.seeding`. It is dropped when the copy is
   complete. While it exists `join` refuses the node, so that a copy that
   broke off is never taken for a complete one;
2. copies every non-system database from the peer with
   `mariadb-dump --single-transaction --master-data --gtid`, loaded with
   `sql_log_bin=0`. The dump carries the peer's binlog position, and loading
   it sets `gtid_slave_pos`, so replication later starts exactly where the
   snapshot ends;
3. sets FLOAT columns to the peer's exact values by primary key, since the
   dump has only 6 digits, and then copies the triggers, so that this does
   not fire them. The values are read after the snapshot. A row that the peer
   changes in between arrives by replication as well, with all its columns.
   Tables without a primary key, with FLOAT in it, or with system versioning
   are not corrected; `join` prints a warning for each. This is one `UPDATE`
   per row: a table of 500000 rows took 50 s to fill in one run on a busy
   arm64 Docker host while its peer was being written to;
4. copies application accounts, roles and grants
   (`SHOW CREATE USER`, `SHOW GRANTS`), which a database dump does not contain;
5. asks the peer how far it had got in this node's **old** binlog
   (its `gtid_slave_pos` for this node's domain) and sets the new, empty
   binlog to continue from there (`SET GLOBAL gtid_binlog_state`). Without
   this the peer asks for a position the new binlog does not have, and its
   replication stops with error 1236 and does not retry;
6. only then creates the `mariaduet` account. Until that moment the peer's
   connection attempts are refused and retried, so the peer never sees the
   node in a half-built state;
7. `CHANGE MASTER`, `START SLAVE`.

An empty node that cannot reach its peer refuses to join unless `--first` is
given. Starting empty next to a peer that has data, without the steps above,
breaks replication in both directions. `join` therefore refuses `--first` when
the peer answers and has user databases.

A node can also come back with an older copy of its data. `join`, `check`,
`status` and `serve` compare the last change of a node in its own
`gtid_binlog_pos` with the peer's `gtid_slave_pos` for the same domain. A
higher number on the peer means that the node lost changes. The two nodes are
not read at the same moment, so the node is asked again after the peer before
the fault is reported. The comparison cannot see a loss after new changes have
passed the old number.

Not copied: the history of system-versioned tables, plugins, user-defined
functions, time zone tables, and variables changed with `SET GLOBAL`.

## Podman and Docker

The tool builds the same `run` line for both runtimes. Three things differ:

- **Which runtime.** `--runtime` or `MARIADUET_RUNTIME` decides. Without
  either, it is `podman`, except on a host that has `docker` and no `podman`
  (a Mac with Docker Desktop, for one), where it is `docker`.
- **Removing a container.** `podman rm -f -t 60` stops with a grace period and
  removes. `docker rm` has no `-t` (Docker 29.7 answers `unknown shorthand
  flag: 't' in -t` and removes nothing), so with Docker `down` runs
  `docker stop -t 60` and then `docker rm -f`.
- **The SELinux relabel option (`:Z`)** on the config directory and on a host
  directory given to `--data` is added on a Linux host only. On macOS the
  runtime works inside a virtual machine and there is nothing on the host to
  relabel. Docker Desktop on macOS accepted the mount with and without the
  option; Podman on macOS was not measured.

Quadlet units are a Podman and systemd feature; `quadlet` has no Docker
counterpart here.

## What mariaduet does not do

- No virtual IP and no load balancer. `serve` tells one which node takes writes;
  it does not move clients itself.
- No synchronous or semi-synchronous replication. Semi-sync would make a
  commit wait for the peer, which is the opposite of "keeps working alone".
- No conflict log. MariaDB applies the incoming row without recording what it
  replaced.
- No DDL coordination. Run schema changes on one node while replication is
  healthy; they replicate as statements.
