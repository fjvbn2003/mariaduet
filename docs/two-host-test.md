# Testing on two real hosts (prepared, not run)

**Not measured.** Every result in this repository comes from a rig that runs
both nodes as containers on one machine
([docs/scenarios.md](scenarios.md)). This page says what a run on two separate
hosts needs, and `test/two-host.sh` is a draft of the script for it. The draft
has never been executed: no second host with a container runtime was available
when it was written. Treat both as a plan, not as a result.

## What a two-host run would show that the rig cannot

- **Replication through the published port.** In the rig the two nodes talk
  over a container network and the published port is not on the path. On two
  hosts every replicated byte goes through the port forwarding of the runtime
  (for rootless Podman a user-space proxy), the host firewall, and TLS over a
  real link.
- **Real latency** in the `status` canary and in the catch-up times. The rig's
  numbers contain none.
- **A link that drops packets silently.** In the rig a cut removes the node
  from the network, and the other side fails at once with
  `Unknown server host`. Behind a firewall rule, or with a pulled cable, a
  connection just stops answering. That is the case the 10 s
  `slave_net_timeout` is there for, and the rig never exercises it this way.
- **The `--peer HOST:PORT` path** with an address instead of a container name.

Still not covered by the draft: a host reboot or power loss (the rig and the
draft kill or stop the container, not the machine), clock differences between
the hosts, packet loss or added delay, a partition longer than the binlog
retention, Quadlet units on both hosts, and Docker on either host.

## What it needs

| | |
|---|---|
| Two Linux hosts | Python 3.6 or later, and Podman or Docker for a user who may run containers. For rootless Podman: `loginctl enable-linger USER`, or the containers stop when the last session of that user ends. |
| The MariaDB image on both | The same image on both hosts. Pull it on each (`podman pull docker.io/library/mariadb:11.8`), or pull once and carry it over: `podman save docker.io/library/mariadb:11.8 \| ssh HOST podman load`. An image carried over this way may show no registry digest; compare the image id (`mariaduet version` prints both). |
| One TCP port between the hosts, both directions | The published MariaDB port, 3306 unless `PORT` says otherwise. Each host must be able to open a connection to that port on the other. |
| SSH from where the script runs to both hosts | Key login without a prompt. Run the script from a third machine: it cuts the link on host B, and if it runs on host A its own SSH connection to B is cut as well and it cannot heal the link. |
| `sudo -n nft` on host B | The partition is a set of nftables rules on host B that drop everything from and to host A's address. Nothing else in the script needs root. |
| Room | The image was 342 MB in `podman images` on the x86_64 test host ([notes](../test/results/0.1.0-x86_64-podman-notes.txt)). Each node used between 127 and 193 MiB of memory in three samples on the arm64 host ([samples](../test/results/dev-arm64-docker-stats.txt)); memory on two real hosts is not measured. |

### Is the port open?

Before starting, check the port in both directions. With nothing listening yet
a closed port and a filtered port look different, which is already useful:

```sh
# on server 2, towards server 1 (192.0.2.11); then the same the other way round
timeout 3 bash -c '</dev/tcp/192.0.2.11/3306' && echo open || echo "closed or filtered"
```

"Connection refused" at once means the packets arrive and nothing listens yet:
good. A wait of 3 s means something drops them. The usual places:

- **The host firewall.** With firewalld, allow the port from the peer only:
  `sudo firewall-cmd --permanent --add-rich-rule='rule family=ipv4 source address=192.0.2.12 port port=3306 protocol=tcp accept' && sudo firewall-cmd --reload`
  (not run in this project).
- **A network policy around virtual machines.** If the two hosts are virtual
  machines on a Kubernetes cluster (KubeVirt, for one), a NetworkPolicy or
  CiliumNetworkPolicy that lists the ports allowed between them must list the
  MariaDB port too. A policy written for another database will not have it.
- **No way to change either.** Publish MariaDB on a port that is already
  allowed between the hosts and that nothing else listens on:
  `--publish 15432:3306` on both nodes and `--peer HOST:15432`. In the script:
  `PORT=15432`.

## Running the draft

```sh
HOST_A=admin@192.0.2.11 HOST_B=admin@192.0.2.12 test/two-host.sh 2>&1 | tee two-host.log
```

The script copies `bin/mariaduet` to both hosts, makes a secret on host A and
copies it to host B over SSH (never on a command line), starts the pair with
the real `mariaduet up`, and prints the versions, the image id and digest of
both hosts, and the round-trip time between them. Then:

| | Scenario | What it would measure |
|---|---|---|
| h01 | Basic replication over the real link | canary times with real latency; 2000 single-row commits and how long until the peer has them |
| h02 | Link cut by firewall, 200 different rows on each side | `status` DEGRADED on both nodes during a silent cut; catch-up time after the rule is removed |
| h03 | Link cut, the same rows changed on both sides | the swapped rows, `verify`, `repair --keep 1` on both nodes |
| h04 | B's container killed with SIGKILL, 500 writes on A alone | catch-up time after B is started again |
| h05 | B's container and data volume removed, `up` again | time to refill a node (a 50000-row table) over the real link |

At the end it removes the containers, the data volumes and its directory on
both hosts unless `KEEP=1` is set. The firewall table is removed on every exit
path.

## What to check first, because nobody has

- **An SSH command that starts a container may not return.** Seen on the
  x86_64 test host while driving the one-host rig over SSH: the command that
  started the containers stayed open. The rig was then run as a
  `systemd-run --user` job. The draft instead sends the output of `up` to a
  file and reads it back; whether that is enough is untested.
- **The firewall rules and rootless port forwarding.** The rules sit in the
  `input`, `forward` and `output` hooks so that they catch both a user-space
  proxy (rootless) and forwarded packets (rootful). Assumed, not tested.
- **Timing over SSH.** Every query of the script is one SSH connection plus
  one client start inside the container. The script prints what one of those
  costs; all times except the canary contain one to four of them.
- **`ping`** in the header is only there for the round-trip time and may be
  refused to an ordinary user or filtered on the path.
