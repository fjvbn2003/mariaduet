# Operating mariaduet

[Rolling reboot on two guests](../test/results/operations.md#rolling-reboot) · [Observations](../test/results/rolling-reboot.json)

[한국어](operations.ko.md) · [Quick start](../README.md#quick-start) · [Security](../SECURITY.md)

## One application writer

For two servers that share write ownership only through an operator, use
`--read-only` on **both**. Run the application with dedicated accounts,
without `READ ONLY ADMIN`, administrative grants or privileged procedures.
[MariaDB's read-only policy](https://mariadb.com/docs/server/ha-and-performance/standard-replication/read-only-replicas)
still lets replication and privileged operators change data. Inspect grants,
roles, triggers and executable routines. Restrict client traffic independently.
The check below reads server variables. It cannot audit every grant, cancel
a transaction or prevent a privileged connection.

### Create an isolated pair

On a new volume, the MariaDB image starts a private server while it loads
the system tables. Its first `ready for connections` message can appear
before the service accepts TCP connections. Wait for `up` to finish.
During `join` the tool queries `SELECT @@global.skip_networking` and waits
for `0`. If it times out, check the local logs and storage first. Keep the
existing volume. Once both nodes have joined, use `check --writer none --json`
to confirm the write hold before admitting any application client.

On empty hosts A and B, replace the example addresses with private addresses.
Use a trusted network, an access-controlled directory for secrets and a unique
name and configuration per node. Restrict port 3306 to intended peers and
clients. Generate the secret once and distribute the same file privately.
The `--first` option is for the first empty node of a new pair only. Leave it
out when a node comes back with an empty disk.

```sh
(umask 077; set -C; bin/mariaduet secret > duet.secret)
```

On A start server 1. Keep applications disconnected.

```sh
bin/mariaduet up --node-id 1 --first --peer 192.0.2.12 --publish 192.0.2.11:3306:3306 \
  --secret-file duet.secret --data orders-data --read-only
```

On B start server 2.

```sh
bin/mariaduet up --node-id 2 --peer 192.0.2.11 --publish 192.0.2.12:3306:3306 \
  --secret-file duet.secret --data orders-data --read-only
```

On each host check the freeze. Resolve replication errors before proceeding.

```sh
bin/mariaduet check --writer none --json
bin/mariaduet verify --wait 60
```

### Approve a writer

1. Stop and drain all application traffic and transactions. Confirm backups
   and independent control of both hosts. Verify normal application logins
   **cannot** change the protected table on either server.
2. Only after approval, use a protected administrative SQL session on A
   to execute `SET GLOBAL read_only=OFF`. Verify the server ID before
   changing it. Check `bin/mariaduet check --writer 1 --json` from both
   hosts. Route writes exclusively to A after testing the application
   login. Monitor the same expectation with `--prometheus`.
3. For a planned handoff stop and drain writes. On A execute
   `SET GLOBAL read_only=ON`. Check `--writer none`, test actual logins,
   compare both databases and reconcile acknowledged operations. After
   approval only, open B using `SET GLOBAL read_only=OFF` on B.
   Check `--writer 2` on both hosts before routing to B.
4. If either node is unavailable, close application routes and keep the
   survivor in its existing mode. Do not infer that the other writer is
   stopped from a timeout. Restore contact or independently fence the
   missing server and reconcile loss before deciding how to recover.
   No scheduler or monitor should run the write-enabling SQL.

Keep the write port closed during a handoff. Set `serve --writer none`
on **both** hosts first. After the checks above, [select the same server
ID on both](routing.md#pin-the-writer-to-a-server-id). With server 1 selected,
only A should return 200. If the peer probe fails, both routes return 503.
Keep clients blocked independently until you approve recovery. The
selected route can return when contact resumes.

The expected writer is the **server ID**, regardless of probe direction.
On either side `writer_unknown`, `unexpected_writer`, `writer_missing` and
`conflict_policy` have a `local_` or `peer_` prefix. Exit 1 blocks handoff.
`--writer` also requires strict replication on both sides. Without it,
`check` monitors replication and does not enforce a writer assignment.

### If the app uses XA

In step 3, with writes closed on both servers, run this on each host before
considering a new writer.

```sh
bin/mariaduet check --writer none --check-xa --json
```

Keep writes blocked if a transaction is waiting or either result is
unknown. Once the transaction manager finishes, reconcile rows with app
replies. [Order 2](xa.md) left a different set of rows after commit and
rollback, even though both final counts were zero. The option applies
only to `check`. The `serve` endpoint does not count prepared transactions.

### Restart and upgrade

`--read-only` sets `--read-only=ON` and implies `--on-conflict stop`.
It rejects `--server-arg` and the continue policy. An operator's temporary
write permission does not persist across a restart. An existing process can
remain writable until explicitly frozen. A marker named `read-only` in the
private config directory binds the name and node ID. Reuse the same
directory, data and policy. A new directory, an old unit or direct runtime
commands can bypass this check. Back up credentials and configuration with
the data.

For an existing pair first isolate clients, freeze both servers and take
backups. Stop each service with its manager or use `down` for direct
containers. Regenerate both startup definitions with the original arguments
and `--read-only`, omitting `--first`. For Quadlet use `quadlet` in place of
`up`, reload the user manager, start the unit and run `join`. Confirm
`--writer none` from both hosts before granting a writer again.
[Read the two-host observations](../test/results/application-writer.md).

## Is replication healthy?

Run as the account that started the node. Examples use the default container and configuration. If customized, pass the same `--name` options as at setup.

```sh
bin/mariaduet check --json --timeout 5
bin/mariaduet check --prometheus --max-lag-seconds 10
```

`check` reads existing state. Use `status` when an actual test write is acceptable. Run `verify` separately to compare data. It can be expensive. Plan for a quiet interval.

| Signal | Interpretation |
| --- | --- |
| Exit 0 | The probe passed with the chosen threshold. |
| Exit 1 | Inspect the fault list. A valid degraded report is useful monitoring data. |
| Other exit, missing or invalid report | Treat monitoring as failed and inspect the configuration, permissions and runtime. |
| JSON schema 1 | `tool`, `healthy`, `nodes` (`local`, `peer`), `reasons` and numeric `metrics`. Missing measurements are unknown. |
| Prometheus | `duet_healthy{tool="mariaduet"}` is 1 or 0. `duet_node_up` records probe responses. `duet_fault` appears only for active reasons. Tool measurements start with `duet_mariaduet_`. |

The threshold above is an example. `--timeout` accepts 1 to 999 seconds per probe, default 5. Use a separate deadline for the whole command. A missing response can also mean that the probe lacks access.

Both endpoints must report distinct server IDs 1 and 2. The check reads binlog and GTID settings, the upstream ID for each direction, I/O and SQL thread state, and the reported delay.

- `local_history_lost` and `peer_history_lost` mean that a node has less of its own changes than the other node applied from it. Its data is empty or older. See [restoring a node](#restoring-a-node-from-a-backup). `history_unknown` means that a node stopped answering during this comparison.
- `lag_seconds` is the larger of the two `Seconds_Behind_Master` values. Unknown delay or a stopped thread fails the check. There is no default lag ceiling.
- A zero delay can coexist with conflicting rows. A green check only covers replication state and progress. Schedule `verify` on quiescent data to detect divergence.

## Verify the expected tables

Pause application writes and schema changes. Get the required names from
a trusted deployment record. For example, the service may need both an
orders table and its audit history.

```sh
bin/mariaduet check --json
bin/mariaduet verify --database shop --require-table shop.orders \
  --require-table shop.audit --wait 60 --json
```

Repeat `--database` to filter databases and `--require-table` for each
mandatory table. Supply exact names with one dot between components.
Every other eligible table in the selected databases is still compared.
Without `--database`, all eligible databases are in scope.

| Exit | Meaning |
| --- | --- |
| 0 | Selected checks matched, including any required tables. An existing table may have zero rows. |
| 1 | The comparison can report a difference, including a table visible on only one side. Inspect diagnostics and status. |
| 2 | Cannot compare. Check for a named database without a user base table, an empty selection, a required table missing from both nodes or a read error. |

Compare full DDL, views, sequences, triggers, routines, grants and the
history of system-versioned tables separately.
A matching server ID is insufficient to identify a host. Check endpoint
identities and the expected read-only policy with `check --writer`.
`--require-table` applies to `verify`. Review the selection of any `repair`
independently and use `--dry-run` first.

The reads are independent. A change followed by a reversal may be missed.
Aggregate hashes can collide. Compare acknowledged writes and business
invariants separately before resuming traffic. A match never changes the
writer. See [tested failure cases](../test/results/verify-scope.md).

## After an update

Older versions compared and copied FLOAT columns with 6 digits, and skipped
system-versioned tables. A node that was ever refilled from its peer, or that
ran `repair`, may hold rounded FLOAT values that `verify` used to call
identical.

1. Update the CLI on both hosts. Containers and units stay as they are.
2. Pause writes and run `bin/mariaduet verify --wait 60`.
3. For a differing table with a FLOAT column find out which node holds the
   original values. It is the one that was **not** refilled. Look at a few
   of the listed rows on both nodes with `SELECT CAST(col AS DOUBLE)`.
   Do not empty or refill that node before the other one is corrected.
4. Run `repair --keep N` on both nodes, with N the ID of that node.
   Start with `--dry-run`.

Correct a table that `repair` refuses by hand, in a session with
`SET SESSION sql_log_bin=0`. For a system-versioned table this adds rows to
the history of the node you change.

## Collect from a scheduler

With [Duet Lab](https://github.com/fjvbn2003/duet-lab) checked out alongside this repository, run the following once a minute as the same operator. Use a private writable directory already configured in node_exporter and readable by the exporter.

```sh
../duet-lab/duet-lab collect --pair west --directory /var/lib/node_exporter/textfile_collector \
  bin/mariaduet --max-lag-seconds 10
```

[Collector setup and alert rules](https://github.com/fjvbn2003/duet-lab/tree/main/monitoring) cover failed probes, missing files and stale samples. Treat an alert as a request to investigate. Never automate a role change or repair from this signal.

## Recovery checklist

The CLI locks local lifecycle operations by OS account and container name. Independent hosts or other accounts can still issue competing commands. Coordinate across sites before acting. Retain independent backups and record both nodes' roles and the last application writes you can confirm.

1. Inspect both servers with `SHOW SLAVE STATUS\G`. Confirm the expected upstream ID and GTID domain before restarting either thread. A skipped transaction can include other rows. Preserve binary logs and record the failing transaction before considering `resume --skip`.
2. Stop writers and take independent backups. Compare the affected database. After competing updates each server may hold **the other site's write**. Choose which current row to keep after inspecting both values.
3. Preview on **both** nodes with the same choice. Here server ID 1 holds the chosen version. Exit 1 can mean that work remains on either side. `--max-rows` applies to the entire local plan. It never authorizes a partial batch.
4. Resolve incompatible columns, missing tables, changes without primary keys, extra unique keys, triggers, foreign keys, system-versioned tables and FLOAT primary keys by hand. After review, run the approved plan without `--dry-run` on both nodes. Check again. Each repair writes locally with binary logging disabled. It can recreate a deleted row. A failed copy can leave completed batches in place.

```sh
bin/mariaduet verify --database app --wait 60
bin/mariaduet repair --database app --keep 1 --dry-run --max-rows 50
```

`repair` reads the copied rows again. `still do not match the peer after the copy` with exit 1 means that they were not copied or that the peer changed them meanwhile. Run `verify` before trying again.

Verification reads the base tables and the current rows of system-versioned tables. It compares selected schema attributes and a row digest aggregate, then expands differing tables by primary key. See [the comparison and repair design](design.md#verify) for limits.

## Rehearse first

Run `./duet-lab run mariadb --report report.html` inside [Duet Lab](https://github.com/fjvbn2003/duet-lab) to see a disposable pair disconnect, disagree and converge. This rehearsal creates its own Docker containers and uses no production addresses.

## Stopping and restarting a node

`down` checks the name and container layout, stops by ID and only removes a
stopped container. It accepts an absent container. A failed runtime query
or an unconfirmed stop returns an error. Do not move traffic on the strength
of a failed stop. Isolate existing writers and check the runtime and service
manager before continuing.

Use `systemctl --user` for systemd-managed services. Coordinate restarts
with the service manager so it cannot recreate a container while the CLI is
working on it. Run `systemctl --user daemon-reload` after replacing a unit.

## If filling an empty node breaks off

`This node is only partly filled` means that the copy from the peer did not
finish. `join` refuses the node until it has been emptied. Fix the cause
first, for example a view on the peer that refers to a missing table. Then on
the node that was being filled, never on the peer, run `down`, remove its
data volume (`podman volume rm mariaduet-data` or the name given to `--data`)
or empty its data directory, and run the original `up` again.

A line `WARNING: FLOAT values were copied with 6 digits only` names a table
that could not be copied exactly, and `verify` reports it if values differ.
Correct those values by hand from the peer, which still has the originals.
Do it before writes resume. Without a primary key a row is found by all its
values, so with the default `--on-conflict continue` a later change on the peer
to a rounded row is dropped here while `status` stays `HEALTHY`.

## Restoring a node from a backup

Each node numbers its changes, and the other node remembers the last number it
applied. A node that comes back empty or from an older copy of its data
directory uses the same numbers again. The other node skips those changes
without an error.

`join` compares the numbers and refuses such a node with exit 2. `check` and
`status` report `local_history_lost` on it and `peer_history_lost` on the other
node. **Once new changes have passed the old number, the comparison finds
nothing.** Only `verify` shows the difference then. Keep clients away from a
restored node until `verify` succeeds.

If the other node still has its data, do not restore the backup.

1. Keep a copy of the data directory if it holds anything you may need.
2. On the node that lost data, run `down` and remove its volume or empty its
   data directory. Never do this on the other node.
3. Run the original `up` without `--first`. It copies everything from the peer.
4. If the other node stopped with error 1236 meanwhile, run `join` there.
5. Run `verify --wait 60`.

If the restored node has already taken new changes, each node can hold rows
that the other one lacks. Do not empty either of them before you have compared
them with `verify` and kept a copy of both.

If both nodes lost data, restore the backup on one node while the other one is
empty and stopped. Start the restored node first, then the empty one without
`--first`.

## Changing the shared secret

Both nodes need the same secret. Until both have the new one replication is
refused, and each node keeps its own writes in its binlogs. Applications can
stay connected to the node you are not restarting.

1. Create a new secret once and distribute the file privately to both hosts.

   ```sh
   (umask 077; set -C; bin/mariaduet secret > duet-new.secret)
   ```

2. On the first node run `down`, then the original `up` command without
   `--first` and with `--secret-file duet-new.secret`. Its connection to the
   other node is refused for now.
3. Do the same on the second node.
4. On both nodes run `bin/mariaduet check --json`, then
   `bin/mariaduet verify --wait 60`.

With Quadlet stop the unit, run the original `quadlet` command with the new
file, `systemctl --user daemon-reload`, start the unit and run `join`.

`join` stores the current secret for its own connection every time it runs.
If a node was started with a new secret by an older version and `status`
shows `Access denied`, update the CLI and run `join` on both nodes. When the
peer does not answer and some of its changes are not applied yet, `join`
leaves the connection settings alone and says so. Run it again later.

## Replication registration

If `status` shows `Slave_IO_Running: No` or `IO No` alongside
`COM_REGISTER_SLAVE failed` and error 1045, pause application writes and
compare both nodes. The peer can accept ordinary SQL connections while its
replication thread is stopped. A successful login alone cannot establish
that replication works.

1. Check the node IDs, the configured peer, the TLS requirement and the
   intended shared secret through your normal secret-management system.
   Keep credentials and complete SQL errors out of tickets.
2. Back up both sides. For this specific initialization failure, upgrade
   both CLIs. On the server that refused registration, run `bin/mariaduet join`
   using the original container name and TLS settings. Repeat on the node
   whose I/O thread stopped. Preserve the original data directories.
3. On **both** nodes run `bin/mariaduet check --json`. Once healthy, permit
   a canary with `bin/mariaduet status`, then run `bin/mariaduet verify --wait 60`
   while application writes remain paused. Reconcile acknowledged writes
   before restoring traffic. If errors persist, investigate the credentials,
   access policy and binlog history. Never skip a transaction to fix a login.

### Reproducing the race

A new pair with MariaDB 11.8.10 and `--on-conflict stop` reproduced the
registration error on the lead with a 10-second delay just before granting
privileges on the second node. The original code allowed a connection in
that interval. The updated CLI creates the login, sets TLS requirements and
authorizes replication in one [GRANT statement](https://mariadb.com/docs/server/reference/sql-statements/account-management-sql-statements/grant).
With the same delay in a disposable Rocky Linux 9.8 guest, both status probes
reported running I/O and SQL threads, and the data comparison passed.
`make unit` checks that the login cannot appear before its privileges.

### Recovery observed with error 1045

With a disposable MariaDB 11.8.10 pair, we inserted a 10-second delay
between account creation and the grant in the old `5d29036` setup path.
The first row reached both hosts. During the registration failure B
acknowledged a second row. A still saw one. The probe returned
`local_replication_stopped`. After updating the CLI we ran `join` on B
and then A on the original volumes. Both checks and both comparisons
passed with the same two rows. We did not reset GTIDs, skip an event
or use row repair. This result depends on the required binlogs still
being available.

## Port settings

New installations publish to `127.0.0.1` by default (3306).
For replication across hosts, use the private IPs shown in the
[quick start](../README.md#quick-start) with your own link addresses.
An explicit `--publish` list replaces all default server mappings.
A port mapping without the host IP can publish on every interface.

Existing containers and units retain their original settings. Record your
options before maintenance. Supply the private mapping every time you
create a container or generate a unit. Freeze writes and verify backups
and both nodes. Recreate one at a time and check replication and data
before moving to the next.

Inspect the runtime's `port` output, firewall and container network routes.
Allow only intended clients and the peer. Loopback publication alone
cannot isolate local users or containers sharing a bridge.
[Docker before 28.0.0](https://docs.docker.com/engine/network/port-publishing/)
also allowed access to localhost publications from the same L2 network.
Check [Podman port settings](https://docs.podman.io/en/latest/markdown/podman-run.1.html)
when using Podman.
