# Two servers, step by step

This walkthrough starts with both servers writable. To require a human
decision before opening either server for application writes, follow
[One application writer](../docs/operations.md#one-application-writer).

The whole life of a pair, in the order an operator meets it: make the secret,
start the first server, join the second, check, and what to do when something
breaks.

The servers in this example:

| | Address | Node id |
|---|---|---|
| server 1 | `192.0.2.11` | 1 |
| server 2 | `192.0.2.12` | 2 |

Both have rootless Podman and a user called `admin`. With Docker the commands
are the same; add `--runtime docker` or set `MARIADUET_RUNTIME=docker`.

**Where the answers come from.** Every block marked "answer" is copied from
[`test/results/0.1.0-x86_64-podman-walkthrough.log`](../test/results/0.1.0-x86_64-podman-walkthrough.log),
the output of [`test/walkthrough.sh`](../test/walkthrough.sh), which runs this
sequence for real. It runs it on the test rig: two containers named `md-a` and
`md-b` on one machine. So the answers show `md-a` and `md-b` where you will see
your addresses, and the times in them contain no real network. The sequence
has not been run on two separate servers
([docs/two-host-test.md](../docs/two-host-test.md)).

## 0. Before you start (on both servers)

```sh
python3 --version                              # 3.6 or later
podman --version
podman pull docker.io/library/mariadb:11.8     # or, without internet: podman load -i mariadb-11.8.tar
loginctl enable-linger "$USER"                 # rootless Podman: without it the container stops when you log out
```

Copy the tool to both servers. It is one file:

```sh
scp bin/mariaduet admin@192.0.2.11:
scp bin/mariaduet admin@192.0.2.12:
```

TCP port 3306 must be open from each server to the other. Nothing else crosses
the link. [docs/two-host-test.md](../docs/two-host-test.md#is-the-port-open)
shows how to check it.

## 1. One secret for both servers

```sh
# on server 1
(umask 077; set -C; ./mariaduet secret > duet.secret)
scp -p duet.secret admin@192.0.2.12:
```

The secret is the password of the account the two nodes use to read from each
other. Whoever has it can read every row
([SECURITY.md](../SECURITY.md)).

## 2. The first server

```sh
# on server 1
./mariaduet up --node-id 1 --publish 192.0.2.11:3306:3306 --peer 192.0.2.12 --secret-file duet.secret --first
```

Answer:

```text
node 1 joined: pulling from md-b:3306
```

`--first` says: this is the first node of a new pair, start empty and do not
wait for the peer. Use it once, on one server, and never again.

The data goes into a named volume called `mariaduet-data`. To keep it in a
directory of your choice, add `--data /srv/mariaduet` (an absolute path; the
directory must exist and belong to you).

Until the second server is up, `status` says so and exits with 1:

```sh
./mariaduet status
```

```text
this node                          id 1, MariaDB 11.8.10-MariaDB-ubu2404-log, on conflict: continue
peer                               UNREACHABLE (ERROR 2005 (HY000): Unknown server host 'md-b' (-2))   <--
this node pulls from the peer      IO Connecting, SQL Yes   <--
    Last_IO_Error: error connecting to master 'mariaduet@md-b:3306' - retry-time: 2  maximum-retries: 0  message: Unknown server host 'md-b' (-2)
DEGRADED
```

Server 1 is usable alone from this moment.

## 3. The second server

```sh
# on server 2
./mariaduet up --node-id 2 --publish 192.0.2.12:3306:3306 --peer 192.0.2.11 --secret-file duet.secret
```

Answer:

```text
empty node, peer has data: copying 0 database(s) from the peer
copied in 0.5 s (0 accounts); continuing this node's history after nothing
node 2 joined: pulling from md-a:3306
```

No `--first` here. An empty node without `--first` asks its peer what it has
and copies it: databases, accounts, and the positions both sides continue
from. If it cannot reach the peer it refuses to start empty.

## 4. Check

```sh
./mariaduet status      # on either server
./mariaduet verify
./mariaduet version
```

Answer on server 1:

```text
this node                          id 1, MariaDB 11.8.10-MariaDB-ubu2404-log, on conflict: continue
peer                               id 2, MariaDB 11.8.10-MariaDB-ubu2404-log, on conflict: continue
this node pulls from the peer      IO Yes, SQL Yes, 0 s behind
the peer pulls from this node      IO Yes, SQL Yes, 0 s behind
HEALTHY
```

`status` exits with 0 when everything is healthy and with 1 otherwise, so a
monitoring job can call it. `version` prints what a bug report needs: the
tool, Python, the runtime, the image and its digest, and the server version.

To work in the database, open a root session on either server:

```sh
podman exec -it mariaduet mariadb --defaults-extra-file=/etc/mariaduet/local.cnf
```

Create databases, tables and application accounts on one server. They appear
on the other. In the walkthrough a table is created and a row inserted on
server 1, a second row is inserted on server 2, and both servers then hold:

```text
1	written on server 1
2	written on server 2
```

The keys are odd on node 1 and even on node 2, so `auto_increment` never
collides.

## 5. When a server is down

Nothing to do on the surviving server: it keeps accepting reads and writes.
`status` on it says DEGRADED:

```text
peer                               UNREACHABLE (ERROR 2005 (HY000): Unknown server host 'md-b' (-2))   <--
DEGRADED
```

When the other server is back, its container starts replicating by itself and
picks up what it missed. Check with:

```sh
./mariaduet status
./mariaduet verify --wait 30
```

```text
IDENTICAL: 1 tables, 3 rows
```

A container started by `up` has the restart policy `always`. Whether it comes
back after a reboot of the host depends on the runtime: the Docker daemon
restarts such containers; for rootless Podman use the Quadlet unit
(`mariaduet quadlet`, see the README), which lets systemd start it. A host
reboot was not measured.

## 6. After the link between the servers was down

Both servers kept working, each alone. When the link is back they exchange
what they missed. Rows that only one side touched are fine. A row that **both**
sides inserted or updated is now swapped: each server holds the other's
version, and replication reports nothing.

In the walkthrough both servers update row 100 while the link is cut.
Afterwards `status` says HEALTHY, server 1 holds `changed on server 2`, and
server 2 holds `changed on server 1`. So after every partition:

```sh
./mariaduet verify
```

```text
  shop.orders                      1 rows differ, 0 only here, 0 only on the peer
      differs       '100'
DIFFERENT: 1 of 1 tables
```

Look at the listed rows on both servers and decide which server's current
version to keep. Then see what `repair` would do, and run it **on both
servers** with the same `--keep`:

```sh
./mariaduet repair --keep 1 --dry-run     # on both servers: shows what would be copied
./mariaduet repair --keep 1               # on server 1
./mariaduet repair --keep 1               # on server 2
./mariaduet verify
```

Answers, server 1 then server 2, then `verify`:

```text
Copied 0 rows here. 1 rows are for the peer to copy (run the same command there). 0 rows were still changing.
```

```text
  shop.orders                      copying 1 rows from the peer
Copied 1 rows here. 0 rows are for the peer to copy (run the same command there). 0 rows were still changing.
```

```text
IDENTICAL: 1 tables, 4 rows
```

`--keep 1` keeps the row as server 1 holds it **now**. After a swap that is
the value that was written on server 2 (`changed on server 2` in the
walkthrough). The other version is gone for good; nothing keeps a copy.

`repair` never deletes. A row one side deleted and the other still has comes
back on both.

## 7. When replication has stopped

`status` shows `SQL No` and the error. This happens when both servers created
a table with the same name during a partition, and, with `--on-conflict stop`,
on row conflicts.

```sh
./mariaduet resume          # apply what is waiting; the incoming row wins
./mariaduet resume --skip   # if that cannot work: throw away the one transaction it stopped at
./mariaduet verify
```

These are measured in scenarios t03 and t04
([docs/scenarios.md](../docs/scenarios.md)), not in the walkthrough.

## 8. When a server lost its data

A new disk, a new machine, or a data directory that cannot be trusted any
more. Remove what is left and start the node again, **without** `--first`:

```sh
# on server 2
./mariaduet down
podman volume rm mariaduet-data          # or empty the directory given to --data
./mariaduet up --node-id 2 --publish 192.0.2.12:3306:3306 --peer 192.0.2.11 --secret-file duet.secret
```

Answer:

```text
empty node, peer has data: copying 1 database(s) from the peer
copied in 0.7 s (0 accounts); continuing this node's history after 2-2-6
node 2 joined: pulling from md-a:3306
```

followed by HEALTHY from `status` and

```text
IDENTICAL: 1 tables, 4 rows
```

from `verify --wait 30`. With `--first` the command is refused, because the
peer answers and has data. Run `./mariaduet join` without `--first` then.

## 9. Taking a node down

```sh
./mariaduet down
```

```text
removed container md-b; the data volume and the config directory are kept
```

`up` with the same options brings it back with its data.
