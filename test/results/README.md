# Test results

The saved output of the runs that the documentation quotes. A number in
`README.md`, `docs/` or `CHANGELOG.md` should be findable in one of these
files. The files are the output as it was printed; the few edits are listed
in the last column.

## How to read a header

Since 0.1.0 every run prints, before its results:

```text
mariaduet scenarios: podman version 5.8.2, image docker.io/library/mariadb:11.8, 2026-12-10T18:11:39Z
# tool: mariaduet 0.1.0, python 3.9.25, bash 5.1.8(1)-release
# host: Linux 5.14.0-687.10.1.el9_8.0.1.x86_64 x86_64, Rocky Linux 9.8 (Blue Onyx), 2 CPUs, 3833069568 B memory
# runtime: podman version 5.8.2, rootless true, crun, network netavark, storage overlay
two nodes started and joined in 21660 ms (11.8.10-MariaDB-ubu2404-log)
# image: docker.io/library/mariadb:11.8, id sha256:d7d3f42ec59a7c3650c2037ffa4989c16c7f75790b4fd6ed47f76e407bab801d, linux/amd64, digest docker.io/library/mariadb@sha256:18a884978dccdcf201eafc7a38d0ca86fec6d37000abf68da951337e1abb4529 docker.io/library/mariadb@sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24
# server: A 11.8.10-MariaDB-ubu2404-log, B 11.8.10-MariaDB-ubu2404-log
```

- `tool`: the mariaduet version under test, and the Python and bash that ran it.
- `host`: kernel and architecture (`uname -srm`), the operating system, CPUs
  and memory of the machine the test was started on. No host name.
- `runtime`: the container runtime. For Docker Desktop also the Linux VM the
  engine runs in, which has its own kernel, CPU count and memory.
- `image`: the tag, the id of the image on that host, its platform, and the
  registry digests it was pulled by. Printed after the nodes are up, so that
  it is there even where `up` had to pull the image first.
- `server`: `SELECT @@version` on both nodes.

(The example is the header of `0.1.0-x86_64-podman-scenarios.log`.)

## 0.1.0

The runs mariaduet 0.1.0 is released with. Each was made once.

| File | Script | Started (UTC) | Host, runtime | Result |
|---|---|---|---|---|
| [`0.1.0-x86_64-podman-scenarios.log`](0.1.0-x86_64-podman-scenarios.log) | `test/scenarios.sh` | 2026-12-10T18:11:39Z | x86_64 VM, Rocky Linux 9.8, rootless Podman 5.8.2 | 73 ok, 0 failed; 469 s |
| [`0.1.0-x86_64-podman-walkthrough.log`](0.1.0-x86_64-podman-walkthrough.log) | `test/walkthrough.sh` | 2026-12-10T18:19:29Z | the same | completed |
| [`0.1.0-x86_64-podman-hostdir.log`](0.1.0-x86_64-podman-hostdir.log) | `test/hostdir.sh` | 2026-12-10T18:21:04Z | the same | 7 ok, 0 failed |
| [`0.1.0-x86_64-podman-notes.txt`](0.1.0-x86_64-podman-notes.txt) | notes printed by the command that started the three runs | | | |
| [`0.1.0-arm64-docker-scenarios.log`](0.1.0-arm64-docker-scenarios.log) | `test/scenarios.sh` | 2026-12-10T18:11:36Z | arm64, macOS 26.5.2, Docker Desktop (engine 29.7.2) | 68 ok, 0 failed, t10 skipped; 308 s |
| [`0.1.0-arm64-docker-walkthrough.log`](0.1.0-arm64-docker-walkthrough.log) | `test/walkthrough.sh` | 2026-12-10T18:16:46Z | the same | completed |
| [`0.1.0-arm64-docker-hostdir.log`](0.1.0-arm64-docker-hostdir.log) | `test/hostdir.sh` | 2026-12-10T18:18:04Z | the same | 7 ok, 0 failed |
| [`0.1.0-arm64-docker-notes.txt`](0.1.0-arm64-docker-notes.txt) | notes printed by the command that started the three runs | | | |

The last line of each log (`# exit N, wall time N s`) was added by the command
that started the run; everything else is the script's own output.

MariaDB in all of them: server `11.8.10-MariaDB-ubu2404-log`, image
`docker.io/library/mariadb:11.8`.

| Host | Image id | Registry digests |
|---|---|---|
| x86_64, Podman | `sha256:d7d3f42ec59a7c3650c2037ffa4989c16c7f75790b4fd6ed47f76e407bab801d` | `docker.io/library/mariadb@sha256:18a884978dccdcf201eafc7a38d0ca86fec6d37000abf68da951337e1abb4529 docker.io/library/mariadb@sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24` |
| arm64, Docker | `sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24` | `mariadb@sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24` |

## Earlier runs

Made while 0.1.0 was being written, on the same two hosts. They are kept
because the documentation refers to them: for the supplementary measurements,
and for a fault in scenario t06 that they show
([docs/scenarios.md](../../docs/scenarios.md#earlier-runs)). All but the last
two scenario runs were made before the test printed its own header.

| File | What it is | Started (UTC) | Result | Edits |
|---|---|---|---|---|
| [`dev-x86_64-podman-ddl-default.log`](dev-x86_64-podman-ddl-default.log) | `scenarios.sh` before mariaduet set `slave_ddl_exec_mode=STRICT` | 2026-12-10T16:53:05Z | 60 ok, 3 failed | none |
| [`dev-x86_64-podman-run2.log`](dev-x86_64-podman-run2.log) | `scenarios.sh`, before Docker support | 2026-12-10T17:03:19Z | 69 ok, 0 failed | none |
| [`dev-arm64-docker-run1.log`](dev-arm64-docker-run1.log) | `scenarios.sh`, first run with Docker. The lines starting with `#` were added by the command that started it. | 2026-12-10T17:27:43Z | 64 ok, 0 failed, t10 skipped | none |
| [`dev-arm64-docker-run1-notes.txt`](dev-arm64-docker-run1-notes.txt) | what the rig's work directory held after that run (it calls the run `mac-arm64-run1`) | 2026-12-10T17:41:52Z | | none |
| [`dev-arm64-docker-stats.txt`](dev-arm64-docker-stats.txt) | three `docker stats` samples taken by hand during that run | 2026-12-10 | | none |
| [`dev-arm64-docker-extra.log`](dev-arm64-docker-extra.log) | supplementary run: `status` healthy and during a cut, a double update in stop mode, the server default for DDL conflicts | 2026-12-10T17:33:31Z | | none |
| [`dev-x86_64-podman-run3.log`](dev-x86_64-podman-run3.log) | `scenarios.sh` on x86_64 again after the changes for Docker. The lines starting with `#` were added by the command that started it. | 2026-12-10T17:46:39Z | 69 ok, 0 failed | 41 trailing lines removed: they listed volumes that other work had left on the shared test host |
| [`dev-x86_64-podman-run4.log`](dev-x86_64-podman-run4.log) | `scenarios.sh` with t06 rewritten and the version checks added; a first full pass of the scenarios as released. Prints its own header. | 2026-12-10T17:58:51Z | 73 ok, 0 failed | none |
| [`dev-arm64-docker-run2.log`](dev-arm64-docker-run2.log) | the same on arm64 | 2026-12-10T17:58:49Z | 68 ok, 0 failed, t10 skipped | none |
| [`dev-x86_64-podman-explore-1.log`](dev-x86_64-podman-explore-1.log) | an ad-hoc script that is not in the repository: server defaults, TLS on the replication connection, first conflict experiments | 2026-12-10 | | none |
| [`dev-x86_64-podman-explore-2.log`](dev-x86_64-podman-explore-2.log) | an ad-hoc script that is not in the repository: client start overhead, `slave_net_timeout` 60 against 10, first versions of t05 to t07 | 2026-12-10 | | the password hash of the throwaway test account (11 places) replaced by `*(hash of the test password)` |

No file contains a host name, a user name or a host address. `10.98.0.x` is
the rig's own container network.
