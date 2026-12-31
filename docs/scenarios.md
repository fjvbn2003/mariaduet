# Measured scenarios

For a current writer handoff check, run [order 2 on two servers](xa.md).
The earlier measurements below predate t19.

## Container DNS

The two test containers have one shared link. With Podman, A uses
`10.98.0.11` and B uses `10.98.0.12`. Reconnecting a container restores its
original address. Each node also has its own [internal network](https://docs.podman.io/en/v4.9.3/markdown/podman-network-create.1.html#internal).
When we disconnect the shared link the detached node must have no default
route through the other network. Docker still connects by container name.

In [one Podman run](https://github.com/fjvbn2003/mariaduet/actions/runs/52850195397/attempts/1)
the two nodes exchanged rows after a conflict, but the next status check failed.
On a disposable Ubuntu 24.04.5 VM we opened two connections from A at the same
time, one by name and one by the address already assigned to B. Both asked
for `SELECT @@server_id` using the same account. Here are the wall times in
milliseconds, including `podman exec`, with Podman 4.9.3 and Netavark 1.4.0.

| Read from A | B by name | B by address |
| --- | ---: | ---: |
| Before the cut | 294 | 374 |
| Reconnect 1 | 367 | 284 |
| Reconnect 2 | 1,294 | 1,361 |
| Reconnect 3 | 10,207 | 1,371 |
| Reconnect 4 | failed after 20,294 | 1,243 |

Each successful read returned server ID 2. This measures one test network.
It does not predict the time to reconnect two production servers. The
[earlier diagnostics](#the-ci-runner) explain how the gateway can change
when a container leaves the bridge. The CLI still checks the peer the
operator configured. No timeout or retry limit changed.

To exercise the conflict, the copy to an empty node and the two outcomes
of a prepared order on a disposable host, run

```sh
podman info --format '{{.Host.NetworkBackend}}'
MARIADUET_RUNTIME=podman test/scenarios.sh t03 t13 t19
```

For MariaDB 11.8.10 expect `46 ok, 0 failed`. In t03 the two nodes exchange
different values for the same keys. Check that `verify` reports those two
differences before repair. In t13 check the warning for `exact.bag`. In t19
read both lists after each decision. All 18 checks in that last scenario
are required even if the earlier ones pass.

## How to read the old runs

`test/scenarios.sh` starts two MariaDB nodes with the real `mariaduet up`,
breaks them in ten ways, and prints what it measured. This page describes each
scenario and puts the results of two runs next to each other: one on x86_64
with rootless Podman, one on arm64 with Docker. Their complete, unedited
output is in [`test/results/`](../test/results/README.md):

- [`fix-x86_64-podman-scenarios.log`](../test/results/fix-x86_64-podman-scenarios.log),
  started 2026-12-10T19:35:47Z, made with the code of commit 2b26745
- [`0.1.0-arm64-docker-scenarios.log`](../test/results/0.1.0-arm64-docker-scenarios.log),
  started 2026-12-10T18:11:36Z, made with the first published commit (6b6726e)

Every number on this page is copied from those two files, or from another file
in `test/results/` that is named next to the number. Each run was made once;
nothing here is an average. Earlier runs are kept in the same directory, and
[Earlier runs](#earlier-runs) says what they showed.

The two columns are not from the same commit, for two reasons.

After the first commit was published, the CI of the repository ran the same
scenarios with Podman 4.9.3 and with Docker on Linux, and 3 of the 73 checks
failed with Podman 4.9.3. `resume` and the waits in the scenarios were
changed because of it, and both hosts of this page were run again.
[The CI runner](#the-ci-runner) has those runs and what was measured there.
The steps that the tables below time (commits, catching up, `join`) are the
same in both commits.

The x86_64 run made with the first published commit
([`0.1.0-x86_64-podman-scenarios.log`](../test/results/0.1.0-x86_64-podman-scenarios.log),
73 ok, 0 failed) shared its virtual machine with another test for about 4 of
its 8 minutes, which was found out afterwards. Its times are not used on this
page. During the x86_64 run that is used no other test ran on the machine;
[Earlier runs](#earlier-runs) has the details of both.

## Test hosts

| | x86_64, Podman | arm64, Docker |
|---|---|---|
| Host | one virtual machine: Linux 5.14.0-687.10.1.el9_8.0.1.x86_64 x86_64, Rocky Linux 9.8 (Blue Onyx), 2 CPUs, 3833069568 B memory | Darwin 25.5.0 arm64, macOS 26.5.2, 10 CPUs, 68719476736 B memory |
| Runtime | podman version 5.8.2, rootless true, crun, network netavark, storage overlay | docker client 29.7.2, engine 29.7.2 linux/arm64, Docker Desktop, kernel 7.0.12-linuxkit, 10 CPUs, 8319504384 B memory |
| Tool | mariaduet 0.1.0, python 3.9.25, bash 5.1.8(1)-release | mariaduet 0.1.0, python 3.9.6, bash 3.2.57(1)-release |
| MariaDB server | 11.8.10-MariaDB-ubu2404-log on both nodes | 11.8.10-MariaDB-ubu2404-log on both nodes |
| Image | `docker.io/library/mariadb:11.8`, linux/amd64, id `sha256:d7d3f42ec59a7c3650c2037ffa4989c16c7f75790b4fd6ed47f76e407bab801d`, digest `docker.io/library/mariadb@sha256:18a884978dccdcf201eafc7a38d0ca86fec6d37000abf68da951337e1abb4529 docker.io/library/mariadb@sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24` | the same tag, linux/arm64, id `sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24`, digest `mariadb@sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24` |
| Code | commit 2b26745 | the first published commit, 6b6726e |
| Started | 2026-12-10T19:35:47Z | 2026-12-10T18:11:36Z |
| Result | 73 ok, 0 failed | 68 ok, 0 failed; t10 (5 checks) skipped |
| Wall time, from the start of the rig to the end of the last scenario | 423 s | 308 s |
| Other load on the host | the virtual machine is shared with other test work, and none of it ran during this run: 16 samples, at the start, every 30 s and at the end, list no container or job of another test, and Podman recorded no container start other than the rig's ([notes](../test/results/fix-x86_64-podman-notes.txt)); load from outside the virtual machine was not recorded | 11 other containers were running on the same Docker VM when the runs started, 7 when they ended ([notes](../test/results/0.1.0-arm64-docker-notes.txt)) |

The header of every log is printed by the test itself (`env_header` and
`image_header` in `test/lib.sh`). With Docker Desktop the image id is the
digest of the image index, which is why id and digest are the same on the
arm64 host. The two hosts pulled the same index
(`sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24`).

In both runs the two nodes are containers on one host. Each node has its own
network, and a third network (`10.98.0.0/24`) stands in for the wire between
two servers; disconnecting a node from it is the partition. So the times below
contain no real network delay, and the two nodes share the host's CPUs and
disk. [A separate two-VM run](two-host-test.md) exercises the published ports.

Most times are taken by a shell script that starts a client program inside the
container for every query. On the x86_64 Podman host one such start cost
136 ms in one development run (`exec overhead of one query` in
[`dev-x86_64-podman-explore-2.log`](../test/results/dev-x86_64-podman-explore-2.log));
on the arm64 host it was not measured. A time taken by the script contains one
to four such starts, so the short ones are mostly that overhead. The exception
is the `status` canary, which is timed inside `mariaduet` over connections that
are already open.

Memory was sampled by hand three times during an earlier arm64 run while t03
and t04 were running (`docker stats`,
[`dev-arm64-docker-stats.txt`](../test/results/dev-arm64-docker-stats.txt)):
127.4 to 179.8 MiB for node A and 136.4 to 193.1 MiB for node B. Memory on the
x86_64 host was not measured.

## Not measured

- MariaDB versions other than 11.8.10, and MySQL.
- `--no-tls`. All runs used the default: the peer account requires TLS.
- Tables larger than the scenarios use (the largest: 50000 rows; the largest
  row: 8 MB).
- Clock differences between the nodes.
- A reboot or power loss of the host. The scenarios stop, kill or remove the
  container.
- `test/walkthrough.sh` with `resume` as it is now. It was not run again
  after the change described under [The CI runner](#the-ci-runner).
- Podman on macOS. Docker on Linux was measured on the CI runner only.
- `test/walkthrough.sh` and `test/hostdir.sh` on the CI runner. The workflow
  runs `test/scenarios.sh` only.
- Quadlet (t10) on arm64. It needs Podman and systemd on the host.
- Schema conflicts other than `CREATE TABLE` on both sides.
- Unique keys other than the primary key, triggers, events, and tables
  without a primary key. No scenario exercises them.

## The scenarios

A is node 1, B is node 2. "Caught up" means: each node has applied the
other's binlog position, checked with `MASTER_GTID_WAIT`.

### Start

`mariaduet up --first` on A, `mariaduet up` on B, then wait until `status`
says HEALTHY on both.

| | x86_64, Podman | arm64, Docker |
|---|---|---|
| two nodes started and joined | 23755 ms | 15037 ms |

### t01 basic replication

A table is created on A and must appear on B. Then an insert on A, an insert
on B, an update and a delete must each arrive on the other node. Three rows
are inserted into an `auto_increment` table on each node. `status` is run
five times on each node; it writes a canary row and prints how long it took
until the peer had applied it. `status` must show the MariaDB version of both
nodes, and `mariaduet version` must print the tool version, the image id and
the server version. Then three loads on A: one row of 8 MB, one transaction of
20000 rows, and 2000 single-row commits sent through one client. Finally
`verify`.

| | x86_64, Podman | arm64, Docker |
|---|---|---|
| checks | 13 ok | 13 ok |
| `auto_increment` keys on both nodes | 1,3,5,6,8,10 | 1,3,5,6,8,10 |
| canary from A, five times (ms) | 13 12 13 12 12 | 4 3 4 4 4 |
| canary from B, five times (ms) | 12 15 12 13 12 | 4 3 4 7 3 |
| one 8 MB row: same md5 on B after the insert returned | 518 ms | 296 ms |
| 20000 rows in one transaction: on B after the commit returned | 312 ms | 145 ms |
| 2000 single-row commits: time on A | 19325 ms | 1580 ms |
| 2000 single-row commits: all on B after the last one returned | 274 ms | 142 ms |
| `verify` | IDENTICAL: 4 tables, 22008 rows | IDENTICAL: 4 tables, 22008 rows |

### t02 partition, different rows on each side

The link is cut. Each side inserts 200 rows with keys the other side does not
use. `status` must exit 1 (DEGRADED). `verify` must not call the nodes
identical while it cannot reach the peer; it exits 2, which is an error, not
a comparison result. The link comes back and the time until both nodes have
caught up is measured.

| | x86_64, Podman | arm64, Docker |
|---|---|---|
| checks | 5 ok | 5 ok |
| both caught up after the link came back (400 rows to exchange) | 2572 ms | 626 ms |
| `verify` afterwards | IDENTICAL | IDENTICAL |

### t03 partition, both sides change the same rows (`--on-conflict continue`)

The link is cut and both sides change the same rows in six ways, then the
link comes back. The table shows what each node held afterwards; it was the
same on both hosts.

| Row | During the partition | A afterwards | B afterwards |
|---|---|---|---|
| 20 | inserted on both with the same key | `B-ins` | `A-ins` |
| 10 | updated on both | `B-upd` | `A-upd` |
| 11 | deleted on A, updated on B | gone | gone |
| 12 | updated on A, deleted on B | gone | gone |
| 13 | deleted on both | gone | gone |
| 30 | inserted on A only, after the conflicts | `A-only` | `A-only` |
| 31 | inserted on B only, after the conflicts | `B-only` | `B-only` |

Replication kept running (`status` HEALTHY). `verify` found exactly the two
swapped rows (`2 rows differ, 0 only here, 0 only on the peer`). A third
difference was then made on purpose: a row inserted on A with the binary log
switched off, so that it exists on A only.

`repair --keep 1` on A copied nothing and said `3 rows are for the peer to
copy`. The same command on B copied 3 rows. After that `verify` said
IDENTICAL, both nodes held rows 10 and 20 as node 1 had held them (which is
what node 2 had written), and the one-sided row was on both nodes.

Last, a schema conflict: `app.d` is created on both sides with different
columns while the link is down. Replication stopped on both nodes with
`Table 'd' already exists`; `resume` could not apply it (exit 1);
`resume --skip` on each node got replication running again; `verify` then
reported `app.d  columns or primary key differ`.

| | x86_64, Podman | arm64, Docker |
|---|---|---|
| checks | 16 ok | 16 ok |

### t04 the same conflicts with `--on-conflict stop`

The rig is started again with `--on-conflict stop` and the same six conflicts
are made in one partition. Replication stopped on both nodes at the first
conflict (`Duplicate entry '20' for key 'PRIMARY'`, error 1062), and
everything after it was held back: 8 s after the link came back each node
still had its own version of rows 20, 10, 11 and 12, and rows 30 and 31 had
not crossed over. `resume` on both nodes applied the backlog; the result was
the same as in t03 (rows 10 and 20 swapped), and the nodes were back in
`STRICT`. `repair --keep 2` on both made them identical with row 20 as node 2
held it.

Then each conflict by itself, with a `resume` on both nodes after each. The
state of the thread that applies the peer's changes, 7 s after the link came
back, was the same on both hosts:

| Conflict | On A, applying B's change | On B, applying A's change |
|---|---|---|
| same key inserted on both | stopped, error 1062 | stopped, error 1062 |
| same row updated on both | running | running |
| deleted on A, updated on B | stopped, error 1032 | running |
| deleted on both | stopped, error 1032 | stopped, error 1032 |

The second line is the one to remember: a double update does not stop
replication in stop mode either. `verify` at the end of t04 lists row 50 (the
double update) and row 60 (the double insert, after `resume`) as differing.

The schema conflict of t03 is repeated in stop mode, with the same outcome.
Afterwards the rig is restarted with the default options.

The 8 s and 7 s above are fixed waits of the script as it was in the arm64
run. In the x86_64 run the script waited until each node had applied the
other's changes or had stopped at them
([The CI runner](#the-ci-runner)); the outcome was the same.

| | x86_64, Podman | arm64, Docker |
|---|---|---|
| checks | 15 ok | 15 ok |

### t05 node B stopped, A keeps writing

B is stopped cleanly (`stop -t 60`). A takes 500 single-row inserts alone and
`status` on A must say DEGRADED. B is started again and the time until it has
all 500 rows is measured (polled every 0.1 s).

| | x86_64, Podman | arm64, Docker |
|---|---|---|
| checks | 4 ok | 4 ok |
| clean stop of B | 469 ms | 296 ms |
| B has all 500 rows after it was started again | 3164 ms | 1709 ms |

### t06 A killed (SIGKILL) while a client is writing

A client sends single-row inserts to A, each followed by a `select` that
echoes the key; an echoed key is an acknowledgement. The client runs in B's
container and reaches A over the link as an application account, the way an
application on another machine would, and it writes every acknowledgement out
as it arrives (`--unbuffered`). After 2 s A is killed with SIGKILL. The client
loses its connection and ends by itself.

The client uses A's fixed link address even on a network without container
DNS. The test requires a nonempty list of consecutive replies starting at
1, each with its own line ending. It counts the confirmed keys on B about
3 s after the kill, checks that B accepts a write, restarts A and checks the
same range on both nodes. It also reads the next key on each side. In
[one run](reply.md) both servers had key 169 after the client recorded
168. The older results below predate the separate next-key check.

| | x86_64, Podman | arm64, Docker |
|---|---|---|
| checks | 5 ok | 5 ok |
| acknowledgements in the 2 s before the kill | 201 (696 bytes, complete) | 1308 (5433 bytes, complete) |
| of those rows, on B after the kill | 201 (3126 ms after the kill) | 1308 (3106 ms after the kill) |
| rows on both nodes after A was restarted | 201 | 1308 |
| acknowledged rows on both nodes after the restart | 201 on A, 201 on B, of 201 | 1308 on A, 1308 on B, of 1308 |
| both equal after A was started | 1794 ms | 1119 ms |

The client's last words were the same on both hosts apart from the key:
`ERROR 2013 (HY000) ... Lost connection to server during query`, on the insert
that followed the last acknowledged one.

No acknowledged row was missing on either host, on either node. In these two
runs the nodes ended with exactly the acknowledged rows. In two earlier runs
with the same scenario
([`dev-x86_64-podman-run4.log`](../test/results/dev-x86_64-podman-run4.log),
[`dev-arm64-docker-run2.log`](../test/results/dev-arm64-docker-run2.log)) the
nodes ended with one row more than was acknowledged (205 rows for 204
acknowledgements, and 1743 for 1742; the x86_64 one of the two shared its
host with another test at that moment, which bears on the counts and not on
the extra row). That row is the insert the client was
waiting for when A died: A had committed it, and the answer never reached the
client. An application sees this as an error on a write that in fact happened.

This scenario shows that committed and acknowledged writes survived a kill in
these two runs. It does not show that they always will: replication is
asynchronous, and a write that A acknowledged but had not yet sent would exist
on A only until A came back. In these runs B already had every acknowledged
row when the script looked, 3126 ms and 3106 ms after the
kill, before A was restarted.

In the first development runs this scenario measured less than it seemed to; see
[Earlier runs](#earlier-runs).

### t07 node B loses its disk

A gets a 50000-row table and an application account with grants. The link is
cut on A's side, B's container and its data volume are removed, and A takes
another write. Then:

1. `mariaduet up` for a new, empty B, without `--first`, while it cannot
   reach A. It must refuse (exit 2) and leave the node empty.
2. The link comes back and `mariaduet join` runs on B. It copies A's data and
   accounts, sets the positions, and starts replication.
3. `status` must become HEALTHY on both nodes, which means A resumed pulling
   from the rebuilt B at the position it had before (2-2-5).
4. `verify`, the application account and its grants on B, and new
   `auto_increment` writes on both nodes.

| | x86_64, Podman | arm64, Docker |
|---|---|---|
| checks | 6 ok | 6 ok |
| copy as reported by `join` | 1.4 s (1 account) | 0.6 s (1 account) |
| whole `join` | 2694 ms | 1440 ms |
| B continues its history after | 2-2-5 | 2-2-5 |
| `app.s` keys after new writes on both nodes | 2,4,5 | 2,4,5 |
| positions at the end (binlog/slave), A | 1-1-725/2-2-7 | 1-1-1832/2-2-7 |
| positions at the end (binlog/slave), B | 2-2-7/1-1-725 | 2-2-7/1-1-1832 |

A's own sequence number differs between the hosts because A committed a
different number of rows in t06.

### t08 link down for 75 s while both sides write

The link is cut, each side inserts 300 rows, and the script waits 75 s. That
is longer than the 60 s `slave_net_timeout` default and far longer than the
10 s mariaduet sets. `status` on A during the cut shows the connection
retrying (`IO Connecting, SQL Yes`). The link comes back and the time until
both nodes have caught up is measured. The retry policy is read from A's
server log.

| | x86_64, Podman | arm64, Docker |
|---|---|---|
| checks | 2 ok | 2 ok |
| both caught up after the link came back | 2230 ms | 1882 ms |
| retry policy in A's log | retry-time: 2  maximum-retries: 0 | retry-time: 2  maximum-retries: 0 |

### t09 both nodes write at the same time

3000 single-row commits are sent to each node at the same moment, with keys
that do not collide. The time each stream took is measured, then the time
until both nodes have all 6000 rows.

| | x86_64, Podman | arm64, Docker |
|---|---|---|
| checks | 2 ok | 2 ok |
| 3000 commits on A | 40774 ms | 4113 ms |
| 3000 commits on B | 40819 ms | 4122 ms |
| both have 6000 rows after the last commit returned | 902 ms | 454 ms |

### t10 node B run by systemd (Podman Quadlet)

B's container is removed, `mariaduet quadlet` writes a unit for it, systemd
starts the unit, and `mariaduet join` runs on the node. A write on each node
must arrive on the other, and `verify` must say IDENTICAL. The scenario skips
itself with Docker, on a host without systemd, and where `systemctl --user`
does not answer.

| | x86_64, Podman | arm64, Docker |
|---|---|---|
| checks | 5 ok | skipped: Quadlet is a Podman feature |

### t15, t16 and t17 the answers of `serve`

> **Historical run.** This version could keep routing writes after losing
> the peer. For the current responses, including the server ID test in
> t18, see [what was tested](routing.md#what-was-tested).

These came after the release runs above. The numbers are from
[one run on the arm64 host](../test/results/routing-arm64-docker.log). t15 and t16
use `--interval 0.5 --stale-after 3 --max-lag-seconds 5`. The time runs from the end
of the command that caused the change to the first answer that shows it.

**t15**, a pair started with `--read-only`:

| | arm64, Docker |
|---|---|
| A opened: `/writer` is 200 on A | 328 ms |
| handover: A closed, 503 / B opened, 200 | 483 ms / 55 ms |
| both open: 503 on both | 319 ms |
| `FLUSH TABLES WITH READ LOCK` on A: 503 | 1400 ms |
| writer A frozen with SIGSTOP: 503 | 2375 ms |
| B's `/ready` is 503 after that, because its source is silent | 7978 ms later |
| B opened while A is frozen open: 200 | 2332 ms |
| writer B stopped: 503 on both | 61 ms |
| A opened while B is stopped: 200 | 2345 ms |

A frozen server that was still open when it continued was not offered in any of
the 143 samples taken over 8 s, although B had been opened meanwhile. With the
link cut, `/writer` on A was 200 in all 361 samples over 20 s. After B was killed
it was 200 in all 180 samples over 10 s. An account with `READ ONLY ADMIN` could
write on the closed server, and `/writer` there stayed 503.

**t16**, the default pair with two writers. With the link cut both servers
answered 200 on `/writer` in all 277 samples over 15 s, and 503 on `/ready`
afterwards. A node whose copy from the peer broke off answered 503 on both. With
`--one-writer` the same open pair answered 503 on `/writer` on both nodes, and A
answered 200 267 ms after B was closed.

**t17**, a pair started with `--read-only` and `serve` with its default
`--interval 2 --stale-after 10`:

| | arm64, Docker |
|---|---|
| server closed: 503, 6 times | 1812 to 1885 ms |
| other server opened: 200, 6 times | 1549 to 1609 ms |
| writer frozen with SIGSTOP: 503, 3 times | 3625 to 3899 ms |
| B opened while A is frozen open: 200, twice | 7811 and 7837 ms |
| one probe of the writer killed, 3 times | 503 in 1 or 2 samples, about 50 ms apart |
| the same while the peer is silent, 3 times | 503 in 1 or 2 samples |
| `serve` restarted while the peer is silent: 200 on the writer | 2183 ms |

### t20 node A returns empty or with older data

1. `mariaduet up --first` for an empty A next to B, which has data. The command
   is refused. `check` on A reports `local_history_lost`. `join` without
   `--first` then fills A.
2. The volume of A is copied, A writes 40 more rows, and the old copy is put
   back. `up` is refused, `check` names the fault on both nodes, and `resume` on
   B says not to empty B, also after A has written more changes and reused the
   old numbers. A is emptied and filled from B.
3. Both nodes write while `check` runs 20 times. It must not report a fault.

No numbers of this scenario are used on this page.

## Two more runs on the same rig

### The operator's walkthrough

`test/walkthrough.sh` runs the sequence of
[examples/README.md](../examples/README.md) and prints each command with its
answer: secret, first server, second server, `status`, `verify`, `version`, a
server down, a double update during a cut with `verify` and `repair`, a server
that lost its data, and `down`. It makes no checks of its own; it is there so
that the examples quote answers the tool really gave.

- [`0.1.0-x86_64-podman-walkthrough.log`](../test/results/0.1.0-x86_64-podman-walkthrough.log)
- [`0.1.0-arm64-docker-walkthrough.log`](../test/results/0.1.0-arm64-docker-walkthrough.log)

### Data in a host directory

The scenarios keep the data in named volumes. `test/hostdir.sh` replaces node
B by one started with `--data /absolute/path`, which is what the README's
quick start uses. B must fill itself from A, a write on B must reach A, and
after the container is removed and created again on the same directory, `up`
must find the data (no second copy from the peer) and B must have its old rows
plus the row A wrote meanwhile.

| | x86_64, Podman | arm64, Docker |
|---|---|---|
| result | 7 ok, 0 failed | 7 ok, 0 failed |

- [`0.1.0-x86_64-podman-hostdir.log`](../test/results/0.1.0-x86_64-podman-hostdir.log)
- [`0.1.0-arm64-docker-hostdir.log`](../test/results/0.1.0-arm64-docker-hostdir.log)

On the x86_64 host SELinux was enforcing and Podman was rootless. The
directory was created by the user who ran the test; with the node running it
showed as: owner 100998:100998, mode 755, SELinux context system_u:object_r:container_file_t:s0:c748,c839.
The owner is not the user who created it: it is the uid that the server's
user inside the rootless container has on the host. The container label is
what the `:Z` option asks for, which mariaduet puts on the mount on a Linux
host. With Docker Desktop on macOS the same check passed; what the directory
looks like inside Docker's VM was not examined.

## What differed between the two hosts

The outcome of every check and every conflict table was the same.

- **Commit-bound loads were many times faster on the arm64 host.** 2000
  single-row commits took 19325 ms on the x86_64 host and
  1580 ms on the arm64 host; 3000 concurrent commits per node
  took 40774 ms and 4113 ms on A. mariaduet sets `sync_binlog=1`,
  so every commit waits for the disk, which makes storage the likely cause.
  The two runs differ in host, storage, runtime and CPU architecture all at
  once, so they cannot show which of these it was. Whether the virtual disk
  of Docker Desktop makes a sync durable was not examined.
- **The canary** took 12 to 15 ms on the x86_64 host and
  3 to 7 ms on the arm64 host (ten samples each, five from each
  node). It includes one local commit.
- **Catching up after a partition** took 2572 ms (t02) and
  2230 ms (t08) on x86_64, 626 ms and
  1882 ms on arm64. The nodes retry the connection every 2 s, so
  part of each figure is probably the wait for the next attempt; that was not
  measured separately.
- **t06**: the client got 201 acknowledgements in 2 s on x86_64
  and 1308 on arm64, which is the commit rate again.
- **t10** ran on x86_64 only.
- **How much one host varies from run to run** can be read from the kept
  logs, because the commit-bound steps did not change between them. 3000
  concurrent commits on A took 40027, 39974 and 40774 ms in three x86_64
  runs (run 2, run 3, and the run of this page), and 13331, 4906 and 4113 ms
  in the three arm64 runs (run 1, run 2, and the run of this page). The arm64
  host was running a changing number of other containers. Two more x86_64
  runs are left out of this list because another test ran on the host during
  part of them (run 4 and the run made with the first published commit; see
  [Earlier runs](#earlier-runs)). Treat every time on this page as one
  sample.

## The CI runner

Since 2026-12-10 (UTC) the workflow in `.github/workflows/ci.yml` runs
ShellCheck and `test/scenarios.sh` in GitHub Actions on `ubuntu-24.04`
runners, the scenarios once with rootless Podman and once with Docker. The
versions there are whatever the runner image has. That added two
environments to the two above: Podman 4.9.3 (with netavark 1.4.0 and
aardvark-dns 1.4.0), and Docker on Linux (28.0.4).

Each row is one run of the workflow. The logs are in
[`test/results/`](../test/results/README.md) under the number of the run.

| Run, started (UTC) | Code | ShellCheck | Docker 28.0.4 | Podman 4.9.3 |
|---|---|---|---|---|
| 48616032263, 2026-12-10T18:25:44Z | the first published commit | 1 warning ([log](../test/results/ci-48616032263-lint.log)) | 68 ok, 0 failed, 351 s ([log](../test/results/ci-48616032263-docker-scenarios.log)) | **70 ok, 3 failed**, 391 s ([log](../test/results/ci-48616032263-podman-scenarios.log)) |
| 48619395253, 2026-12-10T18:42:43Z | the same tool and scenarios | | | **72 ok, 1 failed**, 571 s ([log](../test/results/ci-48619395253-podman-scenarios.log)) |
| 48621527865, 2026-12-10T18:53:17Z | `resume` and the waits changed as described below | | | 73 ok, 0 failed, 375 s ([log](../test/results/ci-48621527865-podman-scenarios.log)) |
| 48622884367, 2026-12-10T19:00:10Z | the same, and the t06 loop | no finding, ShellCheck 0.9.0 ([log](../test/results/ci-48622884367-lint.log)) | 68 ok, 0 failed, 378 s ([log](../test/results/ci-48622884367-docker-scenarios.log)) | **72 ok, 1 failed**, 535 s ([log](../test/results/ci-48622884367-podman-scenarios.log)) |
| 48625530237, 2026-12-10T19:13:27Z | the same, and `resume --wait 120` in the scenarios | no finding ([log](../test/results/ci-48625530237-lint.log)) | 68 ok, 0 failed, 349 s ([log](../test/results/ci-48625530237-docker-scenarios.log)) | 73 ok, 0 failed, 496 s ([log](../test/results/ci-48625530237-podman-scenarios.log)) |

Empty cells are jobs whose output was not kept. The runners of the last row
were x86_64 with Ubuntu 24.04.5 LTS, kernel 7.0.0-1020-azure and 4 CPUs for
both jobs; the header of each log has its own. MariaDB was
11.8.10 from the same image as on the x86_64 host above
(`sha256:d7d3f42ec59a7c3650c2037ffa4989c16c7f75790b4fd6ed47f76e407bab801d`,
linux/amd64) in every job. With Docker t10 is skipped, as on the arm64 host.

### What failed

ShellCheck (`-S warning`) found SC2120 in `test/hostdir.sh`: a function
passed on arguments that no caller gives it. It had never been run on the
scripts before.

In the Podman job three checks failed, all after a `resume`:

- t03, `resume on DDL conflict`: `resume` was expected to fail on a
  `CREATE TABLE` that cannot be applied, and it reported success.
- t03, `status says HEALTHY` after `resume --skip` on both nodes: node A was
  stopped at the same statement again.
- t04, `status says HEALTHY after resuming each`: node A was stopped at a
  delete that `resume` had reported as applied
  (`Could not execute Delete_rows_v1 event ... Error_code: 1032`).

The second run, with the same tool and scenarios, failed only the last of the
three, at an update instead of a delete. The Docker job passed both times.

### What was measured on the runner

A temporary script (in pull request 1, not in the tree) repeated the DDL
conflict and sampled `SHOW SLAVE STATUS` on node A every 0.1 s around
`resume`. Its output is
[`ci-48619395602-podman-diag1.log`](../test/results/ci-48619395602-podman-diag1.log)
and, for the Docker job of the same run,
[`ci-48619395602-docker-diag1.log`](../test/results/ci-48619395602-docker-diag1.log).

- Without a cut of the link, with Podman: after `STOP SLAVE; START SLAVE` the
  connection to the peer was back about 0.1 s later (`Connecting` in one
  sample, `Yes` in the next), and `resume` on the DDL conflict exited 1 in
  all 3 rounds, as it should.
- After node B had been disconnected from the link network and connected
  again, with Podman: `resume` on node A exited 0 with `replication resumed`
  after 1164, 1179 and 1147 ms in the 3 rounds, while the connection thread
  showed `Connecting` for the rest of each 9 s sample. A `resume --skip`
  right after it printed `replication is running; nothing to resume` and
  exited 0 after 255, 266 and 216 ms. The server log of node A has the times:
  the connection thread started at 18:44:50, 18:45:38, 18:46:50 and 18:47:29
  and was connected at 18:45:00, 18:45:53, 18:47:05 and 18:47:39, so a new
  connection took 10 to 15 s. At the first, second and third of these the
  statement then failed again with `Table ... already exists`.
- With Docker 28.0.4 on the same kind of runner the same 3 rounds exited 1
  after 1077, 1085 and 1086 ms: the node was connected and had refused the
  statement again before `resume` looked.

So the first published `resume` was wrong wherever a new connection to the
peer takes longer than 0.5 s. `resume` restarts both replication threads;
with GTID positions the node then drops what it had fetched and asks the peer
again, so until the connection is back the position it has fetched
(`Gtid_IO_Pos`) equals the position it has applied. `resume` looked 0.5 s
after the restart, saw the apply thread running and that position reached,
reported success and put the node back into `STRICT`. The change that had
stopped replication arrived later and stopped it again.

Why the connection took 10 to 15 s there was measured in two more rounds
([`ci-48621527831-podman-diag2.log`](../test/results/ci-48621527831-podman-diag2.log),
[`ci-48622884372-podman-diag3.log`](../test/results/ci-48622884372-podman-diag3.log)):

- When node B was disconnected from the link network and connected again,
  the bridge of that network usually had a new MAC address afterwards
  (`podman1` in the logs: after 2 of the 4 cuts in the first log, and every
  time it was listed in the second). Node A's ARP table kept the old address
  for the network's gateway, `10.98.0.1`, which is also the network's name
  server.
- Podman writes one name server per network into a container's
  `resolv.conf`. The order was not the same in every run: node A had the link
  network's server first in the first diagnostics run and its own network's
  server first in the other two.
- With the link network's name server first (written into node A's
  `resolv.conf` by the script): after the first cut a lookup of the peer's
  name took 20071 ms and 20122 ms, while a connection to the peer's address
  took 80 ms. Before the cut the lookup had taken 106 ms. After the second
  cut it took 59 ms; node A's ARP entry for the gateway was replaced within
  that round.
- With node A's own network's name server first: 53 to 102 ms after two cuts.
- In the same run, with the link network's name server first, `resume` as it
  is now exited 1 with `still stopped: Error 'Table 'g1' already exists'`
  after 6398 ms, and after 11413 ms for the second table; `resume --skip` on
  both nodes then exited 0 and `status` said HEALTHY.

This slow lookup belongs to the rig: a container network that is taken away
and put back, with the peer looked up by name through that network's
gateway. Two servers do not find each other that way. Whether Podman 5.8.2
on the x86_64 host changes the bridge address in the same way was not looked
at; the scenarios passed there with the first published commit and in the run before it
(73 ok, 0 failed each). What the runner showed is a fault in `resume` that
any slow connection can trigger.

One more thing the runner showed: its shell ignores SIGPIPE
(`SigIgn: 0000000000001004` in the third diagnostics log). In t06 the loop
that feeds statements to the client therefore did not end when the client
lost its server, and bash printed `echo: write error: Broken pipe` 2610 times
in run 48619395253 and 2569 times in run 48621527865. The checks of t06
passed in both.

### What was changed

- `resume` asks the peer for the position of its last write before it
  restarts replication, and reports success only when the node is connected
  again and has applied everything up to that position. If the peer cannot be
  reached it changes nothing and exits 1. If the apply thread is running but
  the connection is not up, it says so and exits 1 instead of
  `nothing to resume`. ([design.md](design.md#conflicts))
- The scenarios waited a fixed 7 or 8 s after the link came back before they
  looked at a conflict. They now wait until each node has applied the other's
  changes or has stopped at them (`settled` in `test/lib.sh`), and print how
  long that took for the DDL conflict: 391 and 353 ms with Podman in run
  48621527865. The fixed waits were not what failed.
- The check `resume cannot apply it` now requires exit 1 together with
  `still stopped: ... Table 'd' already exists`, so that a `resume` that fails
  for another reason does not pass, and the check before it requires both
  nodes to be stopped with error 1050.
- That stricter check is what failed in run 48622884367: `resume --wait 30`
  exited 1 with `not resumed: no connection to the peer within 30 s`. On the
  runner one lookup of the peer's name can take 20 s, and `resume` makes two
  connections, its own question to the peer and then replication's. In the
  scenarios `resume` now gets `--wait 120`. It ends as soon as it knows the
  outcome, so the limit only matters where connections are slow.
- The t06 loop ends at the first failed write.
- `test/hostdir.sh` no longer passes on arguments.

No check was removed: the counts are 73 with Podman and 68 with Docker, as
before.

The arm64 Docker host was run again with these changes: 68 ok, 0 failed, t10
skipped, 264 s, started 2026-12-10T19:13:45Z
([`fix-arm64-docker-scenarios.log`](../test/results/fix-arm64-docker-scenarios.log)).

The x86_64 Podman 5.8.2 host was run again as well, with the code of commit
2b26745 (the same tool and scripts as in run 48625530237):

| | Started (UTC) | Result | Log |
|---|---|---|---|
| `test/scenarios.sh` | 2026-12-10T19:35:47Z | 73 ok, 0 failed, 423 s | [`fix-x86_64-podman-scenarios.log`](../test/results/fix-x86_64-podman-scenarios.log) |
| `test/hostdir.sh` | 2026-12-10T19:43:12Z | 7 ok, 0 failed | [`fix-x86_64-podman-hostdir.log`](../test/results/fix-x86_64-podman-hostdir.log) |

With the first published commit the same host had 73 ok, 0 failed as well.
That run took 469 s, but it shared the host with another test for about 4
minutes, so the two times say nothing about the change.
In the DDL conflict of this run both nodes had dealt with the other's
statement 560 ms (t03) and 626 ms (t04) after the link came back, and the
check `resume cannot apply it` passed in both.

That host is shared with other tests. The command that started the two
scripts waited until no container or job of another test was running, then
sampled the running containers and jobs every 30 s while a script ran, and
at the end asked Podman for every container started in that time. All 19
samples list no container other than `md-a` and `md-b` and no other job, and
Podman recorded 11 and 4 container starts, all of them named `md-*`
([`fix-x86_64-podman-notes.txt`](../test/results/fix-x86_64-podman-notes.txt)).

The Podman runs above took 375 to 571 s. A check that asks the peer something
within seconds of a cut can still meet a slow lookup on that runner; no check
other than the ones named above failed in these runs.

## Earlier runs

The runs of this page were not the first. The earlier ones are kept because
two of them show a fault in the test, not in the tool, that a green result
had hidden.

**Two x86_64 runs shared the host with another test.** The virtual machine of
the x86_64 host is used for other test work as well. Afterwards the record of
that work showed that it had been running during two of the runs kept here:

| Log | The run | The other test ran | Which part of the run |
|---|---|---|---|
| [`dev-x86_64-podman-run4.log`](../test/results/dev-x86_64-podman-run4.log) | 2026-12-10T17:58:51Z, 482 s | 17:59:30Z to 18:05:55Z, about 6 minutes | all but the first 39 s and the last 58 s: t01 to t08 at least |
| [`0.1.0-x86_64-podman-scenarios.log`](../test/results/0.1.0-x86_64-podman-scenarios.log) | 2026-12-10T18:11:39Z, 469 s | 18:11:38Z to 18:15:42Z, about 4 minutes | the first 243 s: the start and t01 to t04, ending about where t05 began |

The logs have no time for each scenario, so the last column is an estimate.
It rests on the lengths of the steps that the logs do time, and on a CI run
whose log has a time on every line, where t05 began after 52% of the run.
Every check passed in both runs. Their times may contain the other load, so
this page takes no time from either: the x86_64 column comes from a later run
during which nothing else ran on the machine
([notes](../test/results/fix-x86_64-podman-notes.txt)). The walkthrough and
the host-directory check of the first published commit started at 18:19:29Z
and 18:21:04Z, after the other test had ended. For the runs before 17:58Z
(run 2, run 3 and the ad-hoc scripts) no such record was looked at.

| File | What it is | Result |
|---|---|---|
| [`dev-x86_64-podman-run2.log`](../test/results/dev-x86_64-podman-run2.log) | all scenarios, before Docker support was added | 69 ok, 0 failed |
| [`dev-arm64-docker-run1.log`](../test/results/dev-arm64-docker-run1.log) | all scenarios, first run with Docker | 64 ok, 0 failed, t10 skipped |
| [`dev-x86_64-podman-run3.log`](../test/results/dev-x86_64-podman-run3.log) | all scenarios on x86_64 again after the changes for Docker | 69 ok, 0 failed |
| [`dev-x86_64-podman-run4.log`](../test/results/dev-x86_64-podman-run4.log) | all scenarios with t06 rewritten and the version checks added | 73 ok, 0 failed |
| [`dev-arm64-docker-run2.log`](../test/results/dev-arm64-docker-run2.log) | the same on arm64 | 68 ok, 0 failed, t10 skipped |

**The same 69 checks passed before and after the Docker changes** on the
x86_64 Podman host. With times, dates and the canary line masked, run 2 and
run 3 differ in three places only: the t06 lines described next, the number of
rows in t06 (202 and 204), and with it A's position in t07.

**t06 passed while measuring nothing.** In these runs the writing client ran
inside A's container and its output was buffered. Killing A killed the client
with it, and whatever the client had not yet flushed was lost:

- x86_64, run 2: the record held 201 acknowledgements and ended on a complete
  line. The nodes ended with 202 rows.
- arm64, run 1: the record was exactly 8192 bytes long and ended in the middle
  of a line (`1860` without a line end,
  [notes](../test/results/dev-arm64-docker-run1-notes.txt)): two full
  4096-byte blocks, and the last, partial block missing. 1859 complete lines
  were counted; the nodes ended with 2244 rows.
- x86_64, run 3: the record was **empty**. The script printed
  `the client got 0 acknowledgements`, the SQL built from the empty value
  failed with a syntax error, and the check still passed, because
  "both nodes have at least 0 rows" is true. The nodes ended with 204 rows.

So the count of acknowledgements depended on whether the client happened to
flush before it died, and the check that used the count could not fail. The
later runs use the scenario as described under t06: the client lives outside
the container that is killed, writes unbuffered, the script first checks that
the record is complete, and then requires every acknowledged row on both
nodes. That is where the 4 additional checks come from (2 in t06, 2 for
the versions in t01): 73 instead of 69 with Podman, 68 instead of 64 with
Docker.

Run 4 and run 2 on arm64 are a first full pass with the scenarios as they
were published. Between them and the runs made with the first published
commit only the test scripts changed, and not in what they measure: the
scripts remove their work directory at the end, a few constructs were
rewritten for `shellcheck`, and the arguments are handled with `"$@"`. So
each host had two complete passes of the published scenarios, both without a
failure, before the changes described under [The CI runner](#the-ci-runner).

## Supplementary measurements

These are not part of `scenarios.sh`. They used the same rig.

### `--on-conflict stop`, a double update by itself (arm64, Docker)

A wrote `A` and B wrote `B` into the same row while the link was down.
Afterwards both apply threads were `running`, A held `B`, and B held `A`
(part (2) of
[`dev-arm64-docker-extra.log`](../test/results/dev-arm64-docker-extra.log)).

### The server default `slave_ddl_exec_mode=IDEMPOTENT`

mariaduet always sets `STRICT`. These two runs show what the default did.

- x86_64, Podman, a run of `scenarios.sh` made before the option was set
  ([`dev-x86_64-podman-ddl-default.log`](../test/results/dev-x86_64-podman-ddl-default.log):
  60 ok, 3 failed; two of the three failures are this one, and the third,
  `account not copied` in t07, passes in the later runs):
  `DDL conflict not detected` and `resume on DDL conflict` failed, meaning
  replication had not stopped, and `verify` reported
  `app.d  columns or primary key differ`.
- arm64, Docker, with `--server-arg=--slave-ddl-exec-mode=IDEMPOTENT`
  (part (3) of
  [`dev-arm64-docker-extra.log`](../test/results/dev-arm64-docker-extra.log)):
  `status` said HEALTHY. Each node ended with the other node's definition of
  the table (`app.d columns: A=[id,x] (A created: id)  B=[id] (B created: id,x)`),
  and where each side had inserted a row into its own table, each node ended
  with only the other node's row.

### The default `slave_net_timeout=60` (x86_64, Podman, one development run)

From
[`dev-x86_64-podman-explore-2.log`](../test/results/dev-x86_64-podman-explore-2.log).
With the server default of 60 s, a 15 s cut left both connections showing
`Slave_IO_Running: Yes`; after the link came back, A had B's new row after
689 ms and B had A's after 11632 ms. After a 75 s cut: 1693 ms and 1823 ms.
With `slave_net_timeout=10`: 1460 ms and 1626 ms after a 15 s cut, 1154 ms
and 2252 ms after a 75 s cut. In another development run on the same host
([`dev-x86_64-podman-explore-1.log`](../test/results/dev-x86_64-podman-explore-1.log))
the server reported these defaults, which mariaduet overrides:
`sync-binlog 0`, `slave-net-timeout 60`, `master-retry-count 100000`; and
`binlog-expire-logs-seconds 864000`, which it leaves alone.
