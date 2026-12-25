# Test results

[Two-guest trial](operations.md) · [Machine-readable evidence](two-guest.json)

The saved output of the runs that the documentation quotes. A number in
`README.md`, `docs/` or `CHANGELOG.md` should be findable in one of these
files. The files are the output as it was printed; the few edits are listed
in the last column.

## How to read a header

Since 0.1.0 every run prints, before its results:

```text
mariaduet scenarios: podman version 5.8.2, image docker.io/library/mariadb:11.8, 2026-12-10T19:35:47Z
# tool: mariaduet 0.1.0, python 3.9.25, bash 5.1.8(1)-release
# host: Linux 5.14.0-687.10.1.el9_8.0.1.x86_64 x86_64, Rocky Linux 9.8 (Blue Onyx), 2 CPUs, 3833069568 B memory
# runtime: podman version 5.8.2, rootless true, crun, network netavark, storage overlay
two nodes started and joined in 23755 ms (11.8.10-MariaDB-ubu2404-log)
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

(The example is the header of `fix-x86_64-podman-scenarios.log`.)

## 0.1.0

The runs mariaduet 0.1.0 is released with. Each was made once.

| File | Script | Started (UTC) | Host, runtime | Result |
|---|---|---|---|---|
| [`0.1.0-x86_64-podman-scenarios.log`](0.1.0-x86_64-podman-scenarios.log) | `test/scenarios.sh` | 2026-12-10T18:11:39Z | x86_64 VM, Rocky Linux 9.8, rootless Podman 5.8.2 | 73 ok, 0 failed; 469 s. **Measured for about 4 minutes together with another test job on the same VM; the times of that part are not used.** |
| [`0.1.0-x86_64-podman-walkthrough.log`](0.1.0-x86_64-podman-walkthrough.log) | `test/walkthrough.sh` | 2026-12-10T18:19:29Z | the same | completed |
| [`0.1.0-x86_64-podman-hostdir.log`](0.1.0-x86_64-podman-hostdir.log) | `test/hostdir.sh` | 2026-12-10T18:21:04Z | the same | 7 ok, 0 failed |
| [`0.1.0-x86_64-podman-notes.txt`](0.1.0-x86_64-podman-notes.txt) | notes printed by the command that started the three runs. Four lines about the other test job were added at the end on 2026-12-11. | | | |
| [`0.1.0-arm64-docker-scenarios.log`](0.1.0-arm64-docker-scenarios.log) | `test/scenarios.sh` | 2026-12-10T18:11:36Z | arm64, macOS 26.5.2, Docker Desktop (engine 29.7.2) | 68 ok, 0 failed, t10 skipped; 308 s |
| [`0.1.0-arm64-docker-walkthrough.log`](0.1.0-arm64-docker-walkthrough.log) | `test/walkthrough.sh` | 2026-12-10T18:16:46Z | the same | completed |
| [`0.1.0-arm64-docker-hostdir.log`](0.1.0-arm64-docker-hostdir.log) | `test/hostdir.sh` | 2026-12-10T18:18:04Z | the same | 7 ok, 0 failed |
| [`0.1.0-arm64-docker-notes.txt`](0.1.0-arm64-docker-notes.txt) | notes printed by the command that started the three runs | | | |

The last line of each log (`# exit N, wall time N s`) was added by the command
that started the run; everything else is the script's own output.

**Other load during the x86_64 scenario run.** The x86_64 VM is shared with
other test work. The record of that work, looked at afterwards, shows that
another test job ran on the VM from 18:11:38Z to 18:15:42Z, which is the
first 243 s (about 4 minutes) of the 469 s of
`0.1.0-x86_64-podman-scenarios.log`: the start and t01 to t04, ending about
where t05 began (an estimate, because the log has no time for each
scenario). Every check passed. The times printed in that part may contain
the other load and are not used in the documentation; it quotes
`fix-x86_64-podman-scenarios.log` instead, which is listed in the next
section. The walkthrough and the host-directory check started after the
other job had ended.

MariaDB in all of them: server `11.8.10-MariaDB-ubu2404-log`, image
`docker.io/library/mariadb:11.8`.

| Host | Image id | Registry digests |
|---|---|---|
| x86_64, Podman | `sha256:d7d3f42ec59a7c3650c2037ffa4989c16c7f75790b4fd6ed47f76e407bab801d` | `docker.io/library/mariadb@sha256:18a884978dccdcf201eafc7a38d0ca86fec6d37000abf68da951337e1abb4529 docker.io/library/mariadb@sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24` |
| arm64, Docker | `sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24` | `mariadb@sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24` |

## The answers of `serve`

| File | Script | Started (UTC) | Host, runtime | Result | Edits |
|---|---|---|---|---|---|
| [`routing-arm64-docker.log`](routing-arm64-docker.log) | `test/scenarios.sh`, t01 to t17 | 2026-12-25T10:41:42Z | arm64, macOS 26.5.2, Docker Desktop (engine 29.7.2) | 174 ok, 0 failed, t10 skipped; 704 s | the last line was added by the command that started it |

Unreleased version, after 0.1.0. The tested `bin/mariaduet` has the sha256
`be79ec6c99142cf81b6f576aa87ba038654a68e14cdf3ebc9791c13684ddb77a`. Each container was
limited to 700 MiB. Other containers ran on the machine at the same time. No
HAProxy, keepalived, systemd or Podman was involved.

## CI runs, and the runs after the first one failed

The workflow in `.github/workflows/ci.yml` ran for the first time on
2026-12-10 (UTC), on GitHub's `ubuntu-24.04` runners, and its Podman job
failed. These are the outputs of that run and of the runs made while the
cause was looked for and fixed
([docs/scenarios.md](../../docs/scenarios.md#the-ci-runner)). The number in a
file name is the id of the workflow run.

Each file is the output of one step of one job, taken from the log GitHub
keeps for the run. From every line the timestamp GitHub puts in front was
removed, and so were the lines GitHub adds around a step (the echo of the
command and the closing `##[error]` line). Other edits are in the last
column.

| File | What it is | Started (UTC) | Result | Other edits |
|---|---|---|---|---|
| [`ci-48616032263-lint.log`](ci-48616032263-lint.log) | `make lint STRICT=1`, the first published commit | 2026-12-10 | 1 warning (SC2120) | none |
| [`ci-48616032263-podman-scenarios.log`](ci-48616032263-podman-scenarios.log) | `scenarios.sh`, the first published commit, rootless Podman 4.9.3 | 2026-12-10T18:25:44Z | 70 ok, 3 failed; 391 s | none |
| [`ci-48616032263-docker-scenarios.log`](ci-48616032263-docker-scenarios.log) | the same, Docker 28.0.4 | 2026-12-10T18:25:44Z | 68 ok, 0 failed, t10 skipped; 351 s | none |
| [`ci-48619395253-podman-scenarios.log`](ci-48619395253-podman-scenarios.log) | `scenarios.sh` again, the same tool and scenarios, Podman 4.9.3 | 2026-12-10T18:42:43Z | 72 ok, 1 failed; 571 s | 2610 identical lines replaced by one line that says so |
| [`ci-48619395602-podman-diag1.log`](ci-48619395602-podman-diag1.log) | diagnostics, first round: `SHOW SLAVE STATUS` sampled around `resume` on a DDL conflict, with the first published `resume`, Podman 4.9.3 | 2026-12-10T18:42:50Z | | none |
| [`ci-48619395602-docker-diag1.log`](ci-48619395602-docker-diag1.log) | the same, Docker 28.0.4 | 2026-12-10T18:42:48Z | | the runner's DNS search domain in two `resolv.conf` lines replaced by a note in parentheses |
| [`ci-48621527865-podman-scenarios.log`](ci-48621527865-podman-scenarios.log) | `scenarios.sh` with `resume` and the waits changed, Podman 4.9.3 | 2026-12-10T18:53:17Z | 73 ok, 0 failed; 375 s | 2569 identical lines replaced by one line that says so |
| [`ci-48621527831-podman-diag2.log`](ci-48621527831-podman-diag2.log) | diagnostics, second round: name lookups, connections, bridge and ARP addresses after each cut, Podman 4.9.3 | 2026-12-10T18:53:18Z | | none |
| [`ci-48622884367-lint.log`](ci-48622884367-lint.log) | `make lint STRICT=1`, ShellCheck 0.9.0. It still lists the temporary `test/diag.sh`. | 2026-12-10 | no finding | none |
| [`ci-48622884367-podman-scenarios.log`](ci-48622884367-podman-scenarios.log) | `scenarios.sh` with the t06 loop changed as well, `resume --wait 30`, Podman 4.9.3 | 2026-12-10T19:00:10Z | 72 ok, 1 failed; 535 s | none |
| [`ci-48622884367-docker-scenarios.log`](ci-48622884367-docker-scenarios.log) | the same, Docker 28.0.4 | 2026-12-10T19:00:10Z | 68 ok, 0 failed, t10 skipped; 378 s | none |
| [`ci-48622884372-podman-diag3.log`](ci-48622884372-podman-diag3.log) | diagnostics, third round: the order of the name servers in node A's `resolv.conf` set by the script, then `resume` as it is now, Podman 4.9.3 | 2026-12-10T19:00:11Z | | none |
| [`ci-48625530237-lint.log`](ci-48625530237-lint.log) | `make lint STRICT=1`, ShellCheck 0.9.0, the scripts as they are now | 2026-12-10 | no finding | none |
| [`ci-48625530237-podman-scenarios.log`](ci-48625530237-podman-scenarios.log) | `scenarios.sh` as it is now (`resume --wait 120`), Podman 4.9.3 | 2026-12-10T19:13:27Z | 73 ok, 0 failed; 496 s | none |
| [`ci-48625530237-docker-scenarios.log`](ci-48625530237-docker-scenarios.log) | the same, Docker 28.0.4 | 2026-12-10T19:13:28Z | 68 ok, 0 failed, t10 skipped; 349 s | none |
| [`fix-arm64-docker-scenarios.log`](fix-arm64-docker-scenarios.log) | `scenarios.sh` as it is now on the arm64 host of the 0.1.0 runs, Docker Desktop (engine 29.7.2). Not a CI run; the output is as printed. | 2026-12-10T19:13:45Z | 68 ok, 0 failed, t10 skipped; 264 s | none |
| [`fix-x86_64-podman-scenarios.log`](fix-x86_64-podman-scenarios.log) | `scenarios.sh` as it is now (commit 2b26745) on the x86_64 host of the 0.1.0 runs, rootless Podman 5.8.2. Not a CI run; the output is as printed, and the last line (`# exit N, wall time N s`) was added by the command that started it. | 2026-12-10T19:35:47Z | 73 ok, 0 failed; 423 s | none |
| [`fix-x86_64-podman-hostdir.log`](fix-x86_64-podman-hostdir.log) | `hostdir.sh`, the same host and commit | 2026-12-10T19:43:12Z | 7 ok, 0 failed | none |
| [`fix-x86_64-podman-notes.txt`](fix-x86_64-podman-notes.txt) | notes printed by the command that started those two runs, and its samples: the host is shared with other tests, so the command waited until none was running, listed the running containers and jobs every 30 s during each script, and asked Podman for the containers started in that time. `wd-*` are containers of another test that had ended before the runs started. | 2026-12-10T19:34:27Z | 19 samples and both lists of started containers show `md-*` only | one line added that says what the samples are |

The diagnostics script (`test/diag.sh`) and its workflow were temporary. They
are not in the tree; they are in the history of pull request 1 (commits
d707bf3, 3b6bf32 and 07c13d6), and each diagnostics log starts with its own
header.

`10.89.x.x` in these logs are the networks Podman gave the two nodes on the
runner, `10.98.0.x` is the rig's link network, and the MAC addresses are
those of the containers and bridges of that run.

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
| [`dev-x86_64-podman-run4.log`](dev-x86_64-podman-run4.log) | `scenarios.sh` with t06 rewritten and the version checks added; a first full pass of the scenarios as released. Prints its own header. **Measured for about 6 minutes (17:59:30Z to 18:05:55Z, all but the first 39 s and the last 58 s of its 482 s) together with another test job on the same VM; the times of that part are not used.** | 2026-12-10T17:58:51Z | 73 ok, 0 failed | none |
| [`dev-arm64-docker-run2.log`](dev-arm64-docker-run2.log) | the same on arm64 | 2026-12-10T17:58:49Z | 68 ok, 0 failed, t10 skipped | none |
| [`dev-x86_64-podman-explore-1.log`](dev-x86_64-podman-explore-1.log) | an ad-hoc script that is not in the repository: server defaults, TLS on the replication connection, first conflict experiments | 2026-12-10 | | none |
| [`dev-x86_64-podman-explore-2.log`](dev-x86_64-podman-explore-2.log) | an ad-hoc script that is not in the repository: client start overhead, `slave_net_timeout` 60 against 10, first versions of t05 to t07 | 2026-12-10 | | the password hash of the throwaway test account (11 places) replaced by `*(hash of the test password)` |

No file contains a host name, a user name or a host address. `10.98.0.x` is
the rig's own container network.
