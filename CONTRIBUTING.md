# Contributing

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
make clean                # remove what an interrupted run left behind
```

The scenarios start two MariaDB containers on the local machine, named `md-a`
and `md-b`, with three networks (`md-link`, `md-lan-a`, `md-lan-b`), two
volumes and a work directory `.work/`. They remove the containers, networks
and volumes at the end. How long a full run took and how much memory the nodes
used is in [docs/scenarios.md](docs/scenarios.md#test-hosts).

| Script | What it is |
|---|---|
| `test/scenarios.sh` | The failure scenarios t01 to t10. This is the test suite. |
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
