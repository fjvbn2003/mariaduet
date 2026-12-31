# Changelog

All notable changes to mariaduet are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the version
numbers follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
While the version is 0.x, any release may change commands, options or output.

## [Unreleased]

### Check pending XA transactions during a writer handoff

- `check --writer none --check-xa` reports a prepared count for each server.
  It exits 1 if either has work pending or a count cannot be established.
  Transaction IDs stay out of the report. Existing checks and `serve` keep
  their current behavior. [Follow one order through both outcomes](docs/xa.md).
- The single-host Podman test checks DNS on the shared link before starting
  MariaDB and disables DNS on the two separate LANs. [Setup notes](docs/scenarios.md#container-dns).

### Single-writer routing changed

- **Before updating, plan for a write outage if either probe loses contact.**
  When started with `--one-writer` or after seeing the `up --read-only`
  marker, `serve` requires a fresh read-only answer from the other server.
  Even the current writer returns 503 if that probe fails or expires.
  The default two-writer configuration is unchanged.
- [Select a writer by server ID](docs/routing.md#pin-the-writer-to-a-server-id)
  with `serve --writer 1` or `--writer 2` on both hosts. This also checks
  replication and the conflict policy. Use `--writer none` during maintenance.
  See `expected_writer` in `/state`. No command here changes database roles
  or blocks a direct connection. The selected route may return when the link
  heals. Keep traffic blocked pending operator review.
- Exercise a mistaken handoff, a partition and two acknowledged orders in t18.
- Start both [HAProxy backends](docs/routing.md#haproxy) out of service until
  their checks pass. HAProxy 3.2.31 accepts the example and 2.8.35 rejects it.
  Run `python3 test/check_haproxy.py` to check the startup window on loopback.

### Lost or older data on one node

- `up --first` and `join --first` refuse an empty node when the peer answers
  and has data. Before, they joined it with exit 0. The peer then skipped its
  new writes while `check` and `status` said HEALTHY.
- `join` refuses a node whose data is older than what the peer applied from
  it, for example after the volume was restored from a backup.
- New `check` reasons `local_history_lost`, `peer_history_lost` and
  `history_unknown`. `status` prints what to do. `/health` of `serve` uses the
  first two. They cover the time until the old numbers are used again. See
  [restoring a node](docs/operations.md#restoring-a-node-from-a-backup).
- `resume` no longer advises to empty the node that has the only complete copy.
  `join` asks for a `verify` when replication had stopped because the peer's
  data was replaced.
- New scenario `t20`.

### Values, keys and interrupted copies

After updating the CLI on both hosts, run `bin/mariaduet verify --wait 60`.
It can now report differences that earlier versions called identical.
See [after an update](docs/operations.md#after-an-update).
Containers and units do not have to be recreated.

- `verify` compares FLOAT columns with all their digits. MariaDB prints FLOAT
  with 6 digits, so 16777213 and 16777200 counted as the same value.
- Filling an empty node and `repair` copy FLOAT values exactly. Before, every
  value was rounded to 6 digits on the node that received it. Where the
  values cannot be corrected by primary key (no primary key, FLOAT in the
  primary key, system versioning), filling a node prints a warning with the
  table name.
- `verify` compares the current rows of system-versioned tables. They were
  skipped without a word, and `--require-table` called them missing. History
  rows are still not compared.
- `repair` copies rows whose primary key holds binary data, such as UUIDs in
  BINARY(16). With Docker it reported success and copied nothing. The same
  happened with a TIMESTAMP key on a server that does not run in UTC. It now
  reads the copied rows again and exits 1 if any of them does not match.
- `repair` refuses a plan that includes a system-versioned table or a FLOAT
  primary key.
- **Changed output**. `verify` prints binary keys as `x'00FF'` and TIMESTAMP
  keys in UTC. The JSON format and the exit codes are unchanged.
- `join` always stores the current shared secret, `--no-tls` and
  `--connect-retry` for the connection to the peer. After a start with a new
  `--secret-file` replication kept using the old one and was refused, while
  `up` and `join` reported success. Running `join` therefore restarts the
  replication threads. See [changing the secret](docs/operations.md#changing-the-shared-secret).
- If the copy into an empty node breaks off, `join` refuses that node until
  it has been emptied. Before, it joined a partly filled node.
- `quadlet` quotes a `--server-arg` that contains spaces.
- New scenarios `t13` (values and keys) and `t14` (interrupted copy, new
  secret). The unit quoting has an offline test only.

### Tests

- `make compare` now runs the same two disconnected inserts on a
  mariaduet GTID pair and two equal Galera voters. See the
  [observations and reproduction steps](test/results/replication-modes.md#two-votes-two-different-keys).

- Reject an unknown scenario before starting any containers. Count an
  incomplete run or an empty scenario as a test failure. Return 77 when
  all requested scenarios are explicitly skipped.

### Port defaults

- **Breaking**. New host port mappings default to loopback. Set `--publish`
  explicitly for a two-host deployment. Existing containers and units
  keep their previous bindings. [Check your installation](docs/operations.md#port-settings).

### Verification

- Reject empty inventories and require a match for each `--database`.
  Repeat `--require-table database.table` to catch a required name missing
  from both catalogs. A covered empty table is valid.
- Recheck the selected metadata before reporting a match. Recheck
  server IDs and reject malformed row aggregates.

### Operator-managed writes

- Start ordinary clients read-only with `up --read-only` or `quadlet --read-only`.
  Enforce strict replication, reject conflicting server arguments and require
  the same boot policy when reusing that configuration.
- Audit server IDs, strict conflict policy and live modes with `check --writer 1|2|none`.
  Continue checking the reachable side when the peer is unavailable.
- Refuse to rewrite credentials under an existing container. Stop the user
  service or run `down` before replacing it. Reject linked configuration
  entries and incomplete local credentials.
- Exercise real INSERT permissions, partition, handoff and restart in `t12`.
  See the [operator guide](docs/operations.md#one-application-writer).

### Replication

- Install the replication login, TLS policy and privileges together. Prevent a
  reconnect between account creation and GRANT from stopping replication.
- Skip the status write on unhealthy pairs. Bound the canary reply time and
  size, validate both GTID positions, close both clients on failure and keep
  sensitive SQL out of setup errors.
- Limit cleanup of rootless systemd tests to the private units owned by the run.

- Isolate test containers, volumes, networks and files by run. `make clean`
  lists runs. Use `make clean RUN=<run-id>` to remove one inactive run.

- Record a rolling reboot on two guests, with checks and two-sided reads before and after every write.
- Add English and Korean contributor instructions, branch guidelines and issue templates.

### Added

- `serve`: read-only HTTP checks on `/writer`, `/ready`, `/health` and `/state`,
  so that HAProxy, keepalived or another load balancer follows a handover of the
  writer. A node started with `--read-only` counts as part of a pair with one
  writer, and two open servers that see each other both answer 503. Use
  `--one-writer` where the pair was started without that option or pin the
  approved ID with `--writer`. See [routing](docs/routing.md).
  New scenarios `t15` (one writer), `t16` (two writers) and `t17` (default interval).
- Read-only `check` with JSON schema 1, Prometheus gauges and per-probe timeouts.
  See the [operations guide](docs/operations.md) and [two-guest trial](test/results/operations.md).
- Inspect replication in both directions, check server IDs and optionally
  bound lag with `--max-lag-seconds`. Set a whole-plan repair budget with
  `--max-rows`.
- A per-user operation lock prevents overlapping local changes to the same target.

### Fixed

- Include schema details and duplicate-sensitive content sums in comparisons.
  Reject unsafe row replacements involving additional unique keys, foreign
  keys or triggers. Recheck the selected rows before copying them.
- Scope the optional two-host tests to dedicated, run-owned resources.
- Publish complete Quadlet files atomically. Check container identity before
  shutdown. `down` now fails when the runtime cannot confirm a stop.

## [0.1.0] - 2026-12-11

The first version. The repository was published on 2026-12-11 (local time,
UTC+9; 2026-12-10T18:25Z). The first CI run on the published commit failed:
one ShellCheck warning, and 3 of the 73 scenario checks with Podman 4.9.3.
What was changed because of it is listed under "Fixed after the first CI
run" below. The tag `v0.1.0` is on a commit that contains those changes, not
on the commit that was published first.

### Added

- `up`: starts one node's MariaDB container with the settings a two-way pair
  needs (its own GTID domain, odd or even `auto_increment` keys,
  `sync_binlog=1`, a 10 s network timeout, endless reconnection,
  `slave_ddl_exec_mode=STRICT`) and joins it to its peer.
- `join`: wires GTID replication on a running node. An empty node is first
  filled from its peer: databases, accounts and roles, and the positions both
  sides continue from. An empty node that cannot reach its peer refuses to
  start unless `--first` is given.
- `quadlet`: writes the same container as a Podman Quadlet unit for systemd.
- `status`: both replication directions, a canary write timed until the peer
  has applied it, and the MariaDB version of both nodes. Exit 0 healthy, 1
  degraded.
- `verify`: compares every table with the peer's, by count and hash, then row
  by row where they differ. `--json` for machines.
- `repair --keep N`: copies rows from the peer so that both nodes match;
  deletes nothing; `--dry-run`.
- `resume` and `resume --skip`: restart replication that stopped on a
  conflict.
- `--on-conflict continue|stop`: keep replicating through row conflicts (the
  default), or stop at the first one.
- `down`, `secret`.
- `version` and `--version`: the tool, Python, the runtime, and for a node's
  container the image, its id and digest, and the server version.
- Rootless Podman and Docker. Without `--runtime` or `MARIADUET_RUNTIME` the
  tool uses Podman, or Docker on a host that has no Podman.
- The peer account requires TLS; passwords are kept in option files and never
  put on a command line.
- Tests: `test/scenarios.sh` (ten failure scenarios), `test/walkthrough.sh`
  (the operator's sequence of `examples/README.md`), `test/hostdir.sh` (data
  in a host directory). Every run prints the tool version, the host, the
  runtime, the image id and digest, and the server version at its top.
- `Makefile` (`make lint`, `make test`, `make clean`), a CI workflow, and a
  draft of a test on two separate hosts (`test/two-host.sh`,
  `docs/two-host-test.md`).

### Fixed after the first CI run

- `resume` reported `replication resumed` before the change it had stopped
  at was applied, wherever a new connection to the peer took longer than
  0.5 s; replication then stopped again at the same change. It now asks the
  peer for its position first and reports success only when the node is
  connected again and has applied everything up to that position, within
  `--wait` (60 s by default). It needs the connection to the peer: if the
  peer cannot be reached it changes nothing and exits 1, and if nothing is
  stopped but the node is not connected it says so and exits 1 where it used
  to print `nothing to resume`.
- `test/scenarios.sh` waits until each node has applied the other's changes
  or has stopped at them, where it used to wait a fixed 7 or 8 s; the check
  of `resume` on a schema conflict requires the message that the statement
  could not be applied; `resume` is given `--wait 120`; the loop that feeds
  the writer in t06 ends when its client is gone.
- `test/hostdir.sh`: a function passed on arguments that no caller gives it
  (ShellCheck SC2120).
- The x86_64 times in the documentation came from a run that had shared its
  virtual machine with another test for about 4 of its 8 minutes. They are
  replaced by the times of a run during which no other test ran on that
  host, and the two logs that were measured with other load are marked in
  [`test/results/README.md`](test/results/README.md).

What was measured on the CI runner is in
[`docs/scenarios.md`](docs/scenarios.md#the-ci-runner).

### Tested with

One run of each script on each host. The logs are in
[`test/results/`](test/results/README.md); what the numbers in them mean is
in [`docs/scenarios.md`](docs/scenarios.md).

| Started (UTC) | Host, runtime | MariaDB | Script | Result |
|---|---|---|---|---|
| 2026-12-10T18:11:39Z | x86_64, Rocky Linux 9.8, rootless Podman 5.8.2 | 11.8.10, image id `sha256:d7d3f42ec59a7c3650c2037ffa4989c16c7f75790b4fd6ed47f76e407bab801d` | `scenarios.sh` | 73 ok, 0 failed (another test ran on the host for about 4 minutes of this run) |
| 2026-12-10T18:19:29Z | the same | the same | `walkthrough.sh` | completed |
| 2026-12-10T18:21:04Z | the same | the same | `hostdir.sh` | 7 ok, 0 failed |
| 2026-12-10T18:11:36Z | arm64, macOS 26.5.2, Docker Desktop with engine 29.7.2 | 11.8.10, image id `sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24` | `scenarios.sh` | 68 ok, 0 failed, t10 skipped |
| 2026-12-10T18:16:46Z | the same | the same | `walkthrough.sh` | completed |
| 2026-12-10T18:18:04Z | the same | the same | `hostdir.sh` | 7 ok, 0 failed |

Both hosts pulled `docker.io/library/mariadb:11.8` by the index digest
`sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24`.

These six runs were made with the first published commit (6b6726e). With the
changes listed above (3268b65; the commits after it change only
documentation and saved logs):

| Started (UTC) | Host, runtime | MariaDB | Script | Result |
|---|---|---|---|---|
| 2026-12-10T19:13:27Z | GitHub Actions runner `ubuntu-24.04` (x86_64), rootless Podman 4.9.3, CI run 48625530237 | 11.8.10, image id `sha256:d7d3f42ec59a7c3650c2037ffa4989c16c7f75790b4fd6ed47f76e407bab801d` | `scenarios.sh` | 73 ok, 0 failed |
| 2026-12-10T19:13:28Z | the same kind of runner, Docker 28.0.4, the same CI run | the same | `scenarios.sh` | 68 ok, 0 failed, t10 skipped |
| 2026-12-10T19:13:45Z | arm64, macOS 26.5.2, Docker Desktop with engine 29.7.2 | 11.8.10, image id `sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24` | `scenarios.sh` | 68 ok, 0 failed, t10 skipped |
| 2026-12-10T19:35:47Z | x86_64, Rocky Linux 9.8, rootless Podman 5.8.2 | 11.8.10, image id `sha256:d7d3f42ec59a7c3650c2037ffa4989c16c7f75790b4fd6ed47f76e407bab801d` | `scenarios.sh` | 73 ok, 0 failed |
| 2026-12-10T19:43:12Z | the same | the same | `hostdir.sh` | 7 ok, 0 failed |

`walkthrough.sh` was not run again. The CI
runs before this one, including the ones that failed, are listed in
[`docs/scenarios.md`](docs/scenarios.md#the-ci-runner).

In every run the two nodes were containers on one machine.

### Known limitations

- No quorum and no fencing: while the nodes cannot reach each other, both
  accept writes. A row that both sides inserted or updated ends up swapped
  between the nodes until `verify` and `repair` are run, and one of the two
  versions is then discarded without a copy.
- Replication is asynchronous: a write acknowledged by a node that dies a
  moment later may not have reached the other node.
- `repair` never deletes, so a row that one side deleted can come back.
  Tables without a primary key can be compared only as a whole and are not
  repaired.
- Schema changes are not coordinated. The same table created on both sides
  stops replication.
- The complete list is under "Known limitations" in the
  [README](README.md#known-limitations).

### Not measured

- Two separate hosts with a real network between them. The script for it has
  never been run.
- A reboot or power loss of a host.
- MariaDB versions other than 11.8.10, and MySQL.
- `--no-tls`.
- Podman on macOS, Quadlet on arm64. Docker on Linux was measured on the CI
  runner only.
- `walkthrough.sh` with `resume` as it is now.
- Tables larger than 50000 rows, rows larger than 8 MB, and clock differences
  between the nodes.
