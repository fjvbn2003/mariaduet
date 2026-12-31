# mariaduet

[한국어](README.ko.md) · [Illustrated drill](#a-receipt-before-a-row-is-visible) · [Quick start](#quick-start) · [Monitoring and recovery](docs/operations.md) · [Load balancers](docs/routing.md) · [Wiki](https://github.com/fjvbn2003/mariaduet/wiki) · [Contribute](CONTRIBUTING.md) · [Security](SECURITY.md) · [![CI](https://github.com/fjvbn2003/mariaduet/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/fjvbn2003/mariaduet/actions/workflows/ci.yml)

**Run MariaDB on two servers and detect rows that drift apart.**
mariaduet sets up bidirectional GTID replication with Podman or Docker.
After a partition you can see which rows disagree, choose the authoritative
side and preview a bounded repair. The pair has no third voter.

[B acknowledged `v2` but a query returned `v1`](https://fjvbn2003.github.io/duet-lab/cases/mariaduet.html). In our semi-sync trial, the SQL thread on B was paused. Hold traffic until the required GTID has been applied and the application can read the expected rows. [Replay the outage](https://fjvbn2003.github.io/duet-lab/?engine=mariadb).

## Read the same InnoDB row on both hosts

On `main`, choose **Code → Download ZIP**. Open the extracted `mariaduet-main` directory or the root of your clone.

In a [separate trial](test/results/two-guest.json), we cut the link between two VMs and wrote `v2` to A. Use Python 3.9+ to replay both reads of one InnoDB row at each step. This example never contacts a server or changes settings.

```sh
python3 -I -B test/replay.py
```

Expected output

```text
mariaduet  recorded trial
connected  A=v1  B=v1  check passed
partitioned  A=v2  B=v1  peer_unavailable
reconnected  A=v2  B=v2  check passed
```

B continued to return `v1` during the partition. The final read covers just one row. Before sending reads to B, check that it has applied the required GTID and returns the expected rows.

### A receipt before a row is visible

[![B has acknowledged two writes but still reads v1, one transaction behind A.](docs/recovery.svg)](https://fjvbn2003.github.io/duet-lab/flow.html?tool=mariaduet&lang=en&step=1)

In a second trial, we enabled semi-synchronous replication and stopped only the SQL thread on B. B acknowledged the second change while the table still held just one row. The wait for the same GTID went from `-1` to `0` before we read the second row.

[Interactive walkthrough](https://fjvbn2003.github.io/duet-lab/flow.html?tool=mariaduet&lang=en&step=1) · [Watch the GIF](https://fjvbn2003.github.io/duet-lab/animations/mariaduet.gif) · [Recovery checklist](https://github.com/fjvbn2003/duet-lab/wiki/Recovery-decisions)

## Before you deploy

**Need one application writer?** Start both servers with `--read-only`.
Authorize only one after verifying the pair. Every restart closes that
server to ordinary client writes. `check --writer 1` audits the current
assignment. Give [both probes the same server ID](docs/routing.md#pin-the-writer-to-a-server-id).
A failed peer probe takes even the current writer out of the pool.
By default `up` allows writes on both sides.

[Operator setup and handoff](docs/operations.md#one-application-writer)
· [Two-host test](test/results/application-writer.md)

**The last reply was 168.** [Should we send 169 again?](docs/reply.md)
In one of three trials both servers already had the next row.

**An order can outlive its connection.** [See why one order showed up on
both servers](docs/xa.md) and when `check --writer none --check-xa`
held up a handoff.

MariaDB can already replicate in both directions. What it leaves to you is
everything around it, and that is what mariaduet does. It is one Python file
(standard library only) that

- starts the container with the settings a two-way pair needs, or writes a
  Podman Quadlet unit for it (`up`, `quadlet`),
- wires the replication, and fills an empty node from its peer: data,
  accounts, and the positions both sides resume from (`join`),
- tells you whether a write on this node really arrives on the other
  (`status`),
- answers HTTP checks, so that HAProxy, keepalived or another load balancer
  finds the open writer (`serve`),
- compares the two data sets row by row (`verify`),
- repairs the differences a partition can leave behind, without deleting
  anything (`repair`),
- restarts replication that stopped on a conflict (`resume`),
- prints the versions of everything involved: the tool, the runtime, the
  image and its digest, the server (`version`).

[Two servers, step by step](examples/README.md) · [Design notes](docs/design.md) · [Measured scenarios](docs/scenarios.md) · [Changelog](CHANGELOG.md)

> **Replication can resume while the rows still disagree.** With the
> default asynchronous setup, either node can accept writes during a partition.
> If both edit the same key, A can end up holding B's version and B can hold
> A's. Two decrements of the same balance can count as one. A node can also
> fail after acknowledging a write but before its peer receives it.
>
> Pause writes and preserve both copies. Use `mariaduet verify` to find keys.
> Query both servers before choosing the node ID for `--keep`. Preview the
> [repair](#repair) with `--dry-run`. Exceeding `--max-rows` rejects the
> whole plan. Applying it can overwrite a row without keeping a conflict log.
> Stop if you cannot establish which values to keep.

Status: experimental (0.1.0; [changelog](CHANGELOG.md)). Measured with MariaDB
11.8.10 on two hosts, each time with the two nodes as containers on one
machine: rootless Podman 5.8.2 on Rocky Linux 9.8 (x86_64), and Docker 29.7.2
on macOS (arm64, Docker Desktop). The CI of this repository repeats the
scenarios on GitHub's Ubuntu 24.04 runners with rootless Podman 4.9.3 and
with Docker 28.0.4. The exact versions, image digests and logs
are under [Tested with](#tested-with). A [separate two-VM run](docs/two-host-test.md) covered
replication loss, conflicting updates, a bounded repair, a killed container
and rebuilding a 50,000-row table after discarding a test volume. Released under the
[MIT No Attribution](LICENSE) license.

## Why not Galera, or a primary with a standby?

- **Galera**. If a partition must stop both sites from writing, test two
  equal Galera votes. In [the same two inserts on each system](test/results/replication-modes.md#two-votes-two-different-keys),
  Galera refused both with WSREP error 1047. Default mariaduet accepted
  both. We restored the link, verified a new write and compared all rows.
  The two Galera members reconnected without manual bootstrapping. We
  tested a partition, not a graceful shutdown. A third vote from `garbd`
  would change the [quorum](https://mariadb.com/docs/galera-cluster/high-availability/understanding-quorum-monitoring-and-recovery).
- **A primary and a standby** (outside this test) need a decision on when the standby takes
  over, and something to stop the old primary from coming back as a second
  primary. With two machines there is no safe automatic answer to "is the
  other one dead, or can I just not see it?"

Both nodes remain replication sources. The default configuration accepts
writes on both. The read-only startup option lets an operator control which
one accepts ordinary application writes. Neither server promotes itself.

In [the duplicate key drill](test/results/replication-modes.md), one
mode kept both replication channels running while two rows disagreed.
The other stopped on key 20 and held back later changes. For a single
writer start both sites with `--read-only`, then [verify the expected
tables](test/results/verify-scope.md) before opening one site.

## Quick start

Use two disposable nodes with synthetic data and dedicated test credentials.
[Install and roll back](https://github.com/fjvbn2003/duet-lab/blob/main/docs/deployment.md) covers the verified client bundle. Rolling the client back does not undo database changes.

Host ports default to `127.0.0.1`. To connect two hosts, replace the
example addresses with the private link addresses of your servers.
[Port settings and upgrades](docs/operations.md#port-settings)

This example enables writes on both nodes. Use the [single-writer guide](docs/operations.md#one-application-writer)
when the same keys might be updated at both sites.

On both servers: Podman (measured with 5.8.2, and with 4.9.3 in CI; Quadlet
needs 4.4 or later according to the Podman documentation) or Docker (measured
with 29.7.2, and with 28.0.4 on Linux in CI),
Python 3.6+, and the MariaDB image (`podman load -i mariadb.tar` on an
air-gapped host). Port 3306 must be reachable from the other server; nothing
else crosses the link.

mariaduet uses Podman unless told otherwise (`--runtime docker` or
`MARIADUET_RUNTIME=docker`). On a host that has Docker and no Podman, such as
a Mac with Docker Desktop, it picks Docker by itself.

```sh
(umask 077; set -C; bin/mariaduet secret > duet.secret)  # generate once and distribute privately to both hosts

# on server 1 (the first node of a new pair)
bin/mariaduet up --node-id 1 --peer 192.0.2.12 \
  --publish 192.0.2.11:3306:3306 --secret-file duet.secret --data /srv/mariaduet --first
# on server 2
bin/mariaduet up --node-id 2 --peer 192.0.2.11 \
  --publish 192.0.2.12:3306:3306 --secret-file duet.secret --data /srv/mariaduet

bin/mariaduet status
bin/mariaduet verify
bin/mariaduet version
```

Use `--first` once, for a new pair. When server 1 comes back with an empty
disk, repeat its command without `--first`. It then copies the data from server 2.

`--data /srv/mariaduet` keeps the data in a directory on the host; without it
the data goes into a named volume (`mariaduet-data`). The same sequence with
every answer, and what to do when a server or the link fails, is in
[examples/README.md](examples/README.md).

```text
$ bin/mariaduet status
this node                          id 1, MariaDB 11.8.10-MariaDB-ubu2404-log, on conflict: continue
peer                               id 2, MariaDB 11.8.10-MariaDB-ubu2404-log, on conflict: continue
this node pulls from the peer      IO Yes, SQL Yes, 0 s behind
the peer pulls from this node      IO Yes, SQL Yes, 0 s behind
a write here reaches the peer      4 ms
this node has the peer's writes    yes (checked in 1 ms)
HEALTHY
$ bin/mariaduet verify
IDENTICAL: 1 tables, 2 rows
```

And on the same node 12 s after the link to the peer was cut (exit status 1):

```text
this node                          id 1, MariaDB 11.8.10-MariaDB-ubu2404-log, on conflict: continue
peer                               UNREACHABLE (ERROR 2005 (HY000): Unknown server host 'md-b' (-2))   <--
this node pulls from the peer      IO Connecting, SQL Yes   <--
    Last_IO_Error: error reconnecting to master 'mariaduet@md-b:3306' - retry-time: 2  maximum-retries: 0  message: Unknown server host 'md-b' (-2)
DEGRADED
```

(Both are output from the test rig on the arm64 Docker host
([`test/results/dev-arm64-docker-extra.log`](test/results/dev-arm64-docker-extra.log)),
where the two nodes are containers named `md-a` and `md-b` on one machine. The
4 ms is not what a real network between two servers would give.)

`up` writes a random root password to `~/.config/mariaduet/mariaduet/` and
mounts that directory into the container. To open a root session on a node:

```sh
podman exec -it mariaduet mariadb --defaults-extra-file=/etc/mariaduet/local.cnf
# with Docker: docker exec -it mariaduet mariadb --defaults-extra-file=/etc/mariaduet/local.cnf
```

Create your databases, tables and application accounts on either node; they
replicate. Applications connect to port 3306 of whichever node they like. Put
a virtual IP or a load balancer in front if they should not care which one.
[`mariaduet serve`](docs/routing.md) tells it which node takes writes.

### Started by systemd (rootless Podman)

Measured on the x86_64 Podman host only (scenario t10). It needs Podman and
systemd on the host, so it does not apply to Docker or to macOS.

```sh
bin/mariaduet quadlet --node-id 2 --peer 192.0.2.11 \
  --publish 192.0.2.12:3306:3306 --secret-file duet.secret --data /srv/mariaduet
systemctl --user daemon-reload
systemctl --user start mariaduet
bin/mariaduet join                 # once; the replication setup is stored in the data directory
loginctl enable-linger "$USER"     # without this the container stops when you log out
```

## Monitor an existing pair

Use `check` for periodic, read-only monitoring of both GTID sources, replication threads and delay.
`status` performs a real test write only after the identity and replication
checks pass. If registration failed with error 1045, follow the
[replication account recovery steps](docs/operations.md#replication-registration).

```sh
bin/mariaduet check --json
bin/mariaduet check --prometheus --max-lag-seconds 10
```

A healthy check exits 0. A degraded check exits 1. The threshold above is an example.
Use `repair --keep 1 --dry-run --max-rows 50` on both nodes before copying. Tables with additional unique keys, foreign keys, triggers, system versioning or a FLOAT primary key need manual review.

See the [operations guide](docs/operations.md) for metrics and recovery steps.
Use [`serve`](docs/routing.md) for load balancer checks.
The mariaduet bundled with Duet Lab RC2 has no `serve` command.
To try a partition on a disposable pair, run
`./duet-lab run mariadb --report replay.html` in [Duet Lab](https://github.com/fjvbn2003/duet-lab).

## Commands

Every command runs on a node and acts on that node's container (`--name`,
default `mariaduet`).

| Command | What it does |
|---|---|
| `secret` | Prints a random secret for `--secret-file`. |
| `up --node-id N --peer HOST --secret-file F` | Starts this node's container and joins it to the peer. `--dry-run` prints the `podman run` or `docker run` line. |
| `quadlet ...` | Writes the same container as a Podman Quadlet unit. |
| `join [--first]` | Sets up replication on a running node. An empty node is first filled from its peer. An empty node that cannot reach its peer refuses, unless `--first` says it is the first node of a new pair. With `--first` it refuses if the peer answers and has data. A node whose data is [older than what the peer applied](docs/operations.md#restoring-a-node-from-a-backup) is refused as well. Also stores a [changed shared secret](docs/operations.md#changing-the-shared-secret). |
| `down` | Removes the container. Data and config stay. |
| `check [--json] [--max-lag-seconds N]` | Read-only replication checks. Also accepts `--prometheus`. |
| `serve [--writer 1/2/none] [--listen HOST:PORT]` | Read-only HTTP checks on `/writer`, `/ready`, `/health` and `/state` for a [load balancer](docs/routing.md). |
| `status` | Are both replication directions running, how long does a write here take to be applied on the peer, has this node applied everything the peer wrote. Exit 0 healthy, 1 degraded. |
| `verify [--database D] [--require-table D.T]` | Compare base tables and the current rows of system-versioned tables. Exit 0 for a match, 1 for differences, 2 for an uncovered selection. [Require tables](docs/operations.md#verify-the-expected-tables). `--json`, `--wait N`. |
| `repair --keep N [--dry-run] [--max-rows N]` | Copies rows from the peer so both nodes match. See below. Run it on both nodes. |
| `resume [--skip] [--wait N]` | Restarts replication that stopped on a conflict, and waits (60 s by default) until this node has applied what the peer had written. Needs the connection to the peer. Exit 0 resumed, 1 not. |
| `version` | Prints the versions of mariaduet, Python and the runtime, and for this node's container the image, its id and digest, and the MariaDB server version. `--version` prints the tool version only. |

`up` and `quadlet` also take `--data` (named volume or host directory),
`--publish` (default `127.0.0.1:3306:3306`), `--network`, `--image`, `--conf`,
`--on-conflict continue|stop`, `--net-timeout` and `--server-arg` (passed to
`mariadbd`). Every command that touches a container takes `--runtime
podman|docker`.

## What happens when both sides change the same row

Measured in `test/scenarios.sh` (t03, t04): the link is cut, both sides are
changed, the link comes back. The outcome was the same on both test hosts.

| During the partition | `--on-conflict continue` (default) | `--on-conflict stop` |
|---|---|---|
| both insert the same key | **each node has the other's row** | replication stops on both nodes (error 1062) |
| both update the same row | **each node has the other's row** | **each node has the other's row**; nothing stops |
| A deletes, B updates | gone on both | replication stops on A (error 1032); B applies the delete and keeps running |
| both delete | gone on both | replication stops on both nodes (error 1032) |
| rows only one side touched | arrive on the other side | wait behind the stopped conflict until `resume` |
| both create a table with the same name | replication stops on both nodes until `resume --skip` | the same |

`stop` does not protect you from the double update, and it halts on a row
that both sides deleted. That is why `continue` is the default: replication
never stalls on a row conflict, and the only rows left different are rows
both sides inserted or updated. `verify` lists exactly those.

The last line of the table is mariaduet's doing, not MariaDB's default. With
the server default (`slave_ddl_exec_mode=IDEMPOTENT`) the same test did not
stop replication: `status` said HEALTHY while each node held the other node's
definition of the table, and rows a node had put into its own table were
gone. mariaduet therefore always starts the server with
`--slave-ddl-exec-mode=STRICT`
([details](docs/design.md#schema-ddl-conflicts)).

### repair

`mariaduet verify` prints per-table counts and a sample of primary keys.
Read the corresponding rows on both servers and compare them with the
application log. Two executions of `SET n = n - 1` can leave equal rows
even if only one decrement took effect.

1. Pause writes and preserve both copies. In `mariaduet repair --keep N`,
   choose the ID of the node that holds the intended value **now**. After
   a conflict, node 1 can hold the value written on node 2. Stop if the
   correct side varies by row.
2. Preview the same choice on both nodes with `--dry-run`. The
   `--max-rows` limit applies to the total copied to the current node.
   A preview with rows to copy returns 1. Read the output for any refusal.
3. Filling a missing row can undo a deletion. A conflicting row can be
   overwritten. After approval, use the same choice on both nodes. Each
   `repair` only writes locally and those changes do not replicate back.
4. Restore replication first. `--force` skips the replication health check.
   A change detected between scans stops the copy. The tool rereads
   the rows it copied. Exit 1 can also mean that the peer still has work.
   Run `verify` after both sides finish and reconcile the application log.

## Failure scenarios

One run of `test/scenarios.sh` on each of two hosts: 73 ok, 0 failed on x86_64
with rootless Podman 5.8.2; 68 ok, 0 failed on arm64 with Docker 29.7.2, where
the Quadlet scenario (5 checks) was skipped. Both nodes were containers on one
machine, so the times contain no real network delay. What each number means
is in [docs/scenarios.md](docs/scenarios.md); the complete output is in
[test/results/](test/results/README.md).

The x86_64 column is the run of 2026-12-10T19:35:47Z, made with `resume` as
it is now (commit 2b26745); no other test ran on that host during it. The
arm64 column is the run of 2026-12-10T18:11:36Z, made with the first
published commit (6b6726e). The x86_64 run made with the first published
commit passed the same 73 checks, but it shared its virtual machine with
another test for about 4 of its 8 minutes, so its times are not used
([docs/scenarios.md](docs/scenarios.md#earlier-runs)). All runs, and the CI
runs of the same scenarios with Podman 4.9.3 and with Docker 28.0.4 on
Linux, are listed under [Tested with](#tested-with).

| | Scenario | x86_64, Podman | arm64, Docker |
|---|---|---|---|
| | two nodes started and joined | 23755 ms | 15037 ms |
| t01 | Basic replication in both directions. `status` canary: a write here until applied on the peer | 12 to 15 ms | 3 to 7 ms |
| t01 | 2000 single-row commits on A, then until all are on B | 19325 ms, then 274 ms | 1580 ms, then 142 ms |
| t02 | Link cut, 200 different rows written on each side. Both caught up after the link came back | 2572 ms | 626 ms |
| t03 | Link cut, the same rows changed on both sides, `continue`. Replication keeps running; `verify` finds the 2 swapped rows; `repair` on both nodes makes them identical | 16 checks ok | 16 checks ok |
| t04 | The same with `stop`. Replication stops at the first conflict, `resume` restarts it; a double update alone does not stop it | 15 checks ok | 15 checks ok |
| t05 | B stopped, A takes 500 writes alone. B has all of them after it was started again | 3164 ms | 1709 ms |
| t06 | A killed with SIGKILL while a client on another node writes to it. Acknowledged writes that were missing on either node afterwards | 0 of 201 | 0 of 1308 |
| t06 | Both nodes equal after A was started again | 1794 ms (201 rows) | 1119 ms (1308 rows) |
| t07 | B loses its disk. An empty B that cannot reach A refuses to join; with the link back, `join` refills it (a 50000-row table, one account) | 2694 ms | 1440 ms |
| t08 | Link down for 75 s while both sides write. Both caught up after the link came back | 2230 ms | 1882 ms |
| t09 | 3000 single-row commits on each node at the same time; then until both have all 6000 rows | 40774 ms on A, 40819 ms on B, then 902 ms | 4113 ms on A, 4122 ms on B, then 454 ms |
| t10 | B run by systemd from the generated Quadlet unit | 5 checks ok | skipped (needs Podman) |

The commit-bound numbers differ widely between the two hosts. Every commit
waits for the disk (`sync_binlog=1`), so the hosts' storage is the likely
cause; the two runs cannot separate it from the runtime or the CPU
architecture. Each number is one sample: on the arm64 host the same step took
three times as long in an earlier run
([docs/scenarios.md](docs/scenarios.md#what-differed-between-the-two-hosts)).

## Tested with

**What did zero lag tell us?** Before we cut the link in the
[Ubuntu trial](test/results/ubuntu/two-guest.json), `lag_seconds` was zero.
While the link was down, that field disappeared. At that point A returned
`v2` and B still had `v1`. Leave the gap visible on the dashboard. Filling
it with zero would make the outage look like normal replication.

We also [restarted B, then A](test/results/ubuntu/rolling-reboot.json).
Each time we read the last committed row on both servers before inserting the next one.

mariaduet 0.1.0. Each line is one run, made once. The header of every log is
printed by the test itself.

| Started (UTC) | Host | Runtime | MariaDB | What ran | Result | Log |
|---|---|---|---|---|---|---|
| 2026-12-10T18:11:39Z | x86_64 virtual machine, Rocky Linux 9.8, kernel 5.14.0-687.10.1.el9_8.0.1, 2 CPUs | Podman 5.8.2, rootless | server 11.8.10; image `docker.io/library/mariadb:11.8`, id `sha256:d7d3f42ec59a…`, linux/amd64 | `test/scenarios.sh`, t01 to t10 | 73 ok, 0 failed; 469 s, of which about 4 minutes together with another test on the same host | [scenarios](test/results/0.1.0-x86_64-podman-scenarios.log) |
| 2026-12-10T18:19:29Z | the same | the same | the same | `test/walkthrough.sh` | completed | [walkthrough](test/results/0.1.0-x86_64-podman-walkthrough.log) |
| 2026-12-10T18:21:04Z | the same, SELinux enforcing | the same | the same | `test/hostdir.sh` (data in a host directory) | 7 ok, 0 failed | [hostdir](test/results/0.1.0-x86_64-podman-hostdir.log) |
| 2026-12-10T18:11:36Z | arm64, macOS 26.5.2 (Darwin 25.5.0), 10 CPUs | Docker Desktop, engine 29.7.2, Linux VM with kernel 7.0.12-linuxkit | server 11.8.10; the same tag, id `sha256:f9c8e1499321…`, linux/arm64 | `test/scenarios.sh`, t01 to t09 (t10 skipped) | 68 ok, 0 failed, 308 s | [scenarios](test/results/0.1.0-arm64-docker-scenarios.log) |
| 2026-12-10T18:16:46Z | the same | the same | the same | `test/walkthrough.sh` | completed | [walkthrough](test/results/0.1.0-arm64-docker-walkthrough.log) |
| 2026-12-10T18:18:04Z | the same | the same | the same | `test/hostdir.sh` | 7 ok, 0 failed | [hostdir](test/results/0.1.0-arm64-docker-hostdir.log) |
| 2026-12-10T19:13:27Z | GitHub Actions runner `ubuntu-24.04`: x86_64, Ubuntu 24.04.5 LTS, kernel 7.0.0-1020-azure, 4 CPUs | Podman 4.9.3, rootless (netavark 1.4.0, aardvark-dns 1.4.0) | server 11.8.10; the same tag, id `sha256:d7d3f42ec59a…`, linux/amd64 | `test/scenarios.sh`, t01 to t10, CI run 48625530237 | 73 ok, 0 failed, 496 s | [scenarios](test/results/ci-48625530237-podman-scenarios.log) |
| 2026-12-10T19:13:28Z | the same kind of runner, kernel 7.0.0-1020-azure | Docker 28.0.4 | the same | `test/scenarios.sh`, t01 to t09 (t10 skipped), the same CI run | 68 ok, 0 failed, 349 s | [scenarios](test/results/ci-48625530237-docker-scenarios.log) |
| 2026-12-10T19:13:45Z | arm64, macOS 26.5.2, as above | Docker Desktop, engine 29.7.2 | as above | `test/scenarios.sh`, t01 to t09 (t10 skipped) | 68 ok, 0 failed, 264 s | [scenarios](test/results/fix-arm64-docker-scenarios.log) |

| 2026-12-10T19:35:47Z | x86_64 virtual machine, Rocky Linux 9.8, as in the first line | Podman 5.8.2, rootless | as in the first line | `test/scenarios.sh`, t01 to t10 | 73 ok, 0 failed, 423 s | [scenarios](test/results/fix-x86_64-podman-scenarios.log) |
| 2026-12-10T19:43:12Z | the same | the same | the same | `test/hostdir.sh` | 7 ok, 0 failed | [hostdir](test/results/fix-x86_64-podman-hostdir.log) |

The first six lines were made with the first published commit (6b6726e).
The first CI run on that commit failed 3 of the 73 checks with Podman 4.9.3: `resume`
reported success before the change it had stopped at was applied, wherever a
new connection to the peer took longer than 0.5 s. `resume` and the scenarios
were changed after it, and the last five lines were made with the changed
code (3268b65; the commits after it change only documentation and saved
logs). During the last two runs on the x86_64 host no other test ran on it;
the samples that show it are in
[the notes of that run](test/results/fix-x86_64-podman-notes.txt). During the
first run of the table another test did, from 18:11:38Z to 18:15:42Z, which
is why no time in this README is taken from it. The failed
runs, what was measured on the runner and what was changed are in
[docs/scenarios.md](docs/scenarios.md#the-ci-runner).

Both hosts pulled the image by the same index digest,
`sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24`.
The full ids and digests are in the log headers, and
[test/results/README.md](test/results/README.md) lists every kept log,
including the earlier runs.

To see what a node of yours runs:

```text
$ bin/mariaduet version
mariaduet 0.1.0
python    3.9.25
runtime   podman version 5.8.2
container md-a
image     docker.io/library/mariadb:11.8
image id  sha256:d7d3f42ec59a7c3650c2037ffa4989c16c7f75790b4fd6ed47f76e407bab801d
digest    docker.io/library/mariadb@sha256:18a884978dccdcf201eafc7a38d0ca86fec6d37000abf68da951337e1abb4529
digest    docker.io/library/mariadb@sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24
server    MariaDB 11.8.10-MariaDB-ubu2404-log
```

(From t01 of the x86_64 run, where the node's container is called `md-a`.)

## Known limitations

- **No quorum or fencing.** `serve` reports a routing decision. Direct access
  and existing sessions can still reach the old writer. We ran the
  [HAProxy example](docs/routing.md#haproxy) on one host with two
  containers. The keepalived and systemd examples remain untested.
- **The losing write is not kept.** There is no conflict log.
- **Deleted rows can come back.** `repair` never deletes, so a row that one
  side deleted and the other side still has ends up on both.
- **Tables need a primary key.** Without one `verify` can only say that a
  table differs, and `repair` skips it. FLOAT values of such a table are
  rounded to 6 digits when an empty node is filled; `join` warns about it.
- **System-versioned tables**: `verify` compares only the current rows,
  `repair` refuses them, and filling an empty node does not copy their
  history. **Sequences** are not compared.
- **Schema changes are not coordinated.** Run DDL on one node while
  replication is healthy. A table created on both sides under the same name
  stops replication; `resume --skip` gets it going again, and the two
  definitions still differ afterwards. Other schema conflicts were not
  measured.
- **Unique keys other than the primary key** can collide between the nodes
  just like primary keys (expected from how row events are applied; not
  measured). `auto_increment` columns are safe (odd and even; measured in
  t01 and t07).
- **`verify` and `repair` read whole tables** and keep the keys of differing
  tables in memory. Not measured beyond the table sizes in the scenarios
  (50000 rows at most).
- **Triggers** fire on the rows `repair` writes. **Events** exist on both
  nodes after a rebuild; if you enable the event scheduler on both, they run
  twice. Both follow from how the tool copies data; neither was measured.
- **A node that was away longer than the peer keeps its binlogs**
  (`binlog_expire_logs_seconds`, 864000 s = 10 days by default in MariaDB
  11.8.10) cannot catch up. Remove its data volume and run `up` again; it is
  then filled from the peer. The refill was measured (t07); running past the
  expiry was not.
- **Remaining gaps** include power loss, versions other than MariaDB
  11.8.10, MySQL, `--no-tls`, larger tables, clock differences, Podman on
  macOS and Quadlet on arm64. See [test scope](docs/two-host-test.md).

## Development

```sh
make lint     # syntax of the tool and the test scripts
make test     # all failure scenarios, on this machine, in two containers
```

[CONTRIBUTING.md](CONTRIBUTING.md) has the rules and the layout of the tests.
There is no build step and nothing to install: `bin/mariaduet` is the tool.

## Related

Two service nodes. No automatic promotion. Check the old writer is isolated before changing who can write.

[Two-VM trial](test/results/operations.md)

[Restore drill](https://fjvbn2003.github.io/duet-lab/recovery.html?engine=mariadb) · [Compare alternatives](https://fjvbn2003.github.io/duet-lab/compare.html?tool=mariaduet&lang=en) · [Tool guide](https://fjvbn2003.github.io/duet-lab/tools.html?tool=mariaduet&lang=en) · [12 recovery cases](https://fjvbn2003.github.io/duet-lab/cases/)

Two-node tools in the same series: [pgduet](https://github.com/fjvbn2003/pgduet) (PostgreSQL) · [valkeyduet](https://github.com/fjvbn2003/valkeyduet) (Valkey) · [clickduet](https://github.com/fjvbn2003/clickduet) (ClickHouse) · [etcdduet](https://github.com/fjvbn2003/etcdduet) (etcd) · [weedduet](https://github.com/fjvbn2003/weedduet) (SeaweedFS) · [sqliteduet](https://github.com/fjvbn2003/sqliteduet) (SQLite) · [couchduet](https://github.com/fjvbn2003/couchduet) (CouchDB) · [natsduet](https://github.com/fjvbn2003/natsduet) (NATS JetStream) · [s3duet](https://github.com/fjvbn2003/s3duet) (S3) · [ociduet](https://github.com/fjvbn2003/ociduet) (OCI images) · [gitduet](https://github.com/fjvbn2003/gitduet) (Git). [Duet Lab](https://github.com/fjvbn2003/duet-lab) compares them and ships the offline kit.

[Report a problem or share a trial](https://github.com/fjvbn2003/mariaduet/issues/new/choose) · [Branches](BRANCHING.md) · [Security](SECURITY.md)
