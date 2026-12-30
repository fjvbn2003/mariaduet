# Contributing to mariaduet

[한국어](CONTRIBUTING.ko.md) · [Branches and releases](BRANCHING.md) · [Security](SECURITY.md)

An operator expects writes to be closed for maintenance. B stops answering.
A still allows writes. Which fact gets lost if we report just one error?

## Read both errors

Run these [writer checks](test/test_writer.py) from the repository root
with Python 3.9+ on Linux or macOS. They simulate the responses for
`--writer none` without starting MariaDB.

```sh
python3 -B test/test_writer.py -v -k stopped_replication -k isolation_does_not_hide
```

In `test_isolation_does_not_hide_a_reachable_unexpected_writer`, inspect
the two entries in `reasons`. Their order in the JSON array is immaterial.

| Responding node | Unexpected write access | Missing response |
| --- | --- | --- |
| Local A | `local_unexpected_writer` | `peer_unavailable` |
| Peer B | `peer_unexpected_writer` | `local_unavailable` |

Both cases exit with status 1. The other test removes A's replication
configuration. The result must include both `local_not_configured` and
`local_unexpected_writer`. If you propose a change to the
[handoff](docs/operations.md#approve-a-writer), tell us what happens to writes
on connections that were already open.

## Start with a small reproduction

1. Check the [issues](https://github.com/fjvbn2003/mariaduet/issues) for related work.
   Include the command, versions, expected behavior and the smallest
   synthetic fixture that demonstrates the problem.
2. Fork the project and create a short-lived branch from current `main`.
3. Run the offline checks below. For a bug, reproduce it in a test first,
   then run the checks again after the fix. Exercise the changed behavior on a disposable host.
4. Open a focused pull request against `main`. Describe the risk to existing
   data, test output, compatibility and how an operator can roll back.
   Drafts are welcome for early feedback.

### Offline

```sh
make lint unit
```

To check just the first example with Python 3.9+, run `python3 -B test/test_replay.py`.
It runs both [English](README.md) and [Korean](README.ko.md) commands,
compares their output and checks that an incomplete record stops the replay.
If you collect a new [two-host trial](test/results/two-guest.json), review
each read and the probe result before updating the example. Preserve any
unexpected outcome in the test notes. Remove host details and secrets.

### Small live test

Use a disposable account and host with Python 3.9+, Make and a local
container engine. Keep production data and credentials off the host.
Run one suite at a time because the ports and subnets are shared.

```sh
test/scenarios.sh t01
```

For changes to the XA check, run the [order 2 exercise](docs/xa.md) as well.

```sh
test/scenarios.sh t19
```

If a check reports `peer: no answer within 20 s` after reconnecting a
Podman container, check [how the test locates the peer](docs/scenarios.md#container-dns).
An older run spent that long looking up a name. Podman now uses the two
addresses assigned to the test link. Docker still exercises name lookup.

### Cleaning up after a test

Each local run prints a random ID. It uses the ID for container and network
names, volumes and a private directory under `.work/`. Set `MARIADUET_TEST_DIR`
to choose a different parent. Use a checkout and a test path without spaces
or shell metacharacters. The test root may contain unrelated files.

The exit handler removes the test resources by default. `KEEP=1` retains
the scratch directory and any resources the scenario left running.
An interrupted run can contain credentials. Never upload its directory.
After the shell exits, use the same account, runtime context and test root.

```sh
make clean                 # list test IDs without deleting anything
make clean RUN="$run_id"   # set run_id to the exact ID you inspected
```

Cleanup checks the owner record, directory identity and original process.
It refuses an active run or a changed directory. If an old run predates
the IDs, inspect its resources manually. Review any test systemd units
left after an abrupt stop before cleaning up.

## Safety and review

Keep exactly two service endpoints. A third host may observe a test.
A failed probe must never promote, replace, redirect or delete a writer.
Show both refused and successful operations when changing recovery behavior.
Cover a retry after interruption and preserve both originals on uncertainty.
Redact identifiers, secrets, local paths and private network details from
public output. Use [private reporting](SECURITY.md) for vulnerabilities.

## Project-specific notes

Bug reports with a reproducing scenario are the most useful contribution.
Attach the output of `mariaduet version`.

## Rules of the house

- The CLI is one Python file, standard library only (Python 3.6+), and it
  reaches MariaDB only through the client programs inside the container. Keep
  it that way: the target is a server where nothing can be installed.
- Every behaviour claimed in the README has a check in `test/scenarios.sh`.
  A change in behaviour comes with a change to a scenario.
- A change must keep both runtimes working. What differs between Podman and
  Docker is listed in [docs/design.md](docs/design.md#podman-and-docker);
  keep such differences behind an explicit check of the runtime or the host.
- SQL built by the tool takes identifiers through `qi()` and row keys through
  the server's own `QUOTE()`. Passwords travel in option files and on stdin,
  never on a command line.
- Numbers in the documentation are measured, and say where. Do not add a
  number that was not measured; write "not measured" instead. A number in the
  documentation must be findable in a file under `test/results/`.

## Running the checks

```sh
make lint                 # python3 -m py_compile, bash -n, and shellcheck if it is installed
make unit                 # offline checks and guard regressions, no containers
make test                 # all scenarios; Podman, or Docker where there is no Podman
make test T="t01 t06"     # only these scenarios
MARIADUET_RUNTIME=docker make test
make clean                # list runs, then use make clean RUN=<run-id>
```

The scenarios start two MariaDB containers on the local machine,
with three networks and two data volumes. `t15` to `t17` also start two
`mariaduet serve` processes on free loopback ports. See the measured runtime and
memory usage in [docs/scenarios.md](docs/scenarios.md#test-hosts).

| Script | What it is |
|---|---|
| `test/scenarios.sh` | The failure scenarios t01 to t17. This is the test suite. |
| `test/walkthrough.sh` | The operator's sequence of [examples/README.md](examples/README.md), run on the same rig; its output is what the examples quote. |
| `test/hostdir.sh` | One extra check: a node that keeps its data in a host directory. |
| `test/two-host.sh` | Opt-in on two disposable Linux machines. See [docs/two-host-test.md](docs/two-host-test.md). |
| `test/lib.sh` | The rig shared by the first three. |

`shellcheck` was not available where 0.1.0 was developed, so `make lint`
there only ran `bash -n` on the scripts. The CI workflow
([.github/workflows/ci.yml](.github/workflows/ci.yml)) runs ShellCheck 0.9.0
with `-S warning` and fails on a finding. Its first run, on 2026-12-10 (UTC),
found one warning (SC2120 in `test/hostdir.sh`), which is fixed. The same
workflow runs `test/scenarios.sh` with rootless Podman and with Docker on
every pull request and every push to `main`; what its first runs showed is in
[docs/scenarios.md](docs/scenarios.md#the-ci-runner).

## Results

A run prints its own header: the tool version, the host, the runtime, the
image id and digest, and the server version. To add a result, save the
complete output under `test/results/` and add a line to
[test/results/README.md](test/results/README.md). Do not edit a saved log. If
something in it must not be published, say in the index what was removed.

## Releases

The version is the `VERSION` constant in `bin/mariaduet`. A release changes
that constant, adds a section to [CHANGELOG.md](CHANGELOG.md) with the runs it
was measured with, and is tagged `vX.Y.Z`.
