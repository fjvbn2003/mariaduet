# Changelog

All notable changes to mariaduet are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the version
numbers follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
While the version is 0.x, any release may change commands, options or output.

## [Unreleased]

Nothing yet.

## [0.1.0] - not tagged yet

The first version. As of 2026-12-11 the code and the measurements below are
complete and the repository has not been published. The tag `v0.1.0` will be
made on the day it is published, and this heading then gets that date.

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

### Tested with

One run of each script on each host. The logs are in
[`test/results/`](test/results/README.md); what the numbers in them mean is
in [`docs/scenarios.md`](docs/scenarios.md).

| Started (UTC) | Host, runtime | MariaDB | Script | Result |
|---|---|---|---|---|
| 2026-12-10T18:11:39Z | x86_64, Rocky Linux 9.8, rootless Podman 5.8.2 | 11.8.10, image id `sha256:d7d3f42ec59a7c3650c2037ffa4989c16c7f75790b4fd6ed47f76e407bab801d` | `scenarios.sh` | 73 ok, 0 failed |
| 2026-12-10T18:19:29Z | the same | the same | `walkthrough.sh` | completed |
| 2026-12-10T18:21:04Z | the same | the same | `hostdir.sh` | 7 ok, 0 failed |
| 2026-12-10T18:11:36Z | arm64, macOS 26.5.2, Docker Desktop with engine 29.7.2 | 11.8.10, image id `sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24` | `scenarios.sh` | 68 ok, 0 failed, t10 skipped |
| 2026-12-10T18:16:46Z | the same | the same | `walkthrough.sh` | completed |
| 2026-12-10T18:18:04Z | the same | the same | `hostdir.sh` | 7 ok, 0 failed |

Both hosts pulled `docker.io/library/mariadb:11.8` by the index digest
`sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24`.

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
- Docker on Linux, Podman on macOS, Quadlet on arm64.
- The CI workflow, which has never run, and `shellcheck` on the test scripts.
- Tables larger than 50000 rows, rows larger than 8 MB, and clock differences
  between the nodes.
