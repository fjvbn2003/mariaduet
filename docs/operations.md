# Operating mariaduet

[Rolling reboot on two guests](../test/results/operations.md#rolling-reboot) · [Observations](../test/results/rolling-reboot.json)

[한국어](operations.ko.md) · [Quick start](../README.md#quick-start) · [Security](../SECURITY.md)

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

- `lag_seconds` is the larger of the two `Seconds_Behind_Master` values. Unknown delay or a stopped thread fails the check. There is no default lag ceiling.
- A zero delay can coexist with conflicting rows. A green check only covers replication state and progress. Schedule `verify` on quiescent data to detect divergence.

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
4. Resolve incompatible columns, missing tables, changes without primary keys, extra unique keys, triggers and foreign keys by hand. After review, run the approved plan without `--dry-run` on both nodes. Check again. Each repair writes locally with binary logging disabled. It can recreate a deleted row. A failed copy can leave completed batches in place.

```sh
bin/mariaduet verify --database app --wait 60
bin/mariaduet repair --database app --keep 1 --dry-run --max-rows 50
```

Verification reads the base tables. It compares selected schema attributes and a row digest aggregate, then expands differing tables by primary key. See [the comparison and repair design](design.md#verify) for limits.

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
