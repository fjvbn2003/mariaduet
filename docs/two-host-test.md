# Two-host replication, repair and rebuild

[26 checks passed](../test/results/two-host.log) on 14 December 2026 (UTC).
A Mac drove the scenario over SSH. The two Linux guests ran on separate
KubeVirt worker nodes. Each had four vCPUs, 5 GiB of memory, Rocky Linux 9.8
(x86_64), Python 3.9.25 and rootless Podman 5.8.2. MariaDB 11.8.10 used a
dedicated named volume on each guest and the published port between guests.
Five pings averaged 1.102 ms. The log substitutes documentation addresses for
the VM addresses, omits the line of random resource names and trims trailing spaces.

| Scenario | Observations in this run |
| --- | --- |
| h01 · traffic both ways | 2,000 individual commits on A. B had all 2,000 when checked 404 ms later. Both read-only checks and the content comparison passed. |
| h02 · silent packet drop | Each side accepted 200 writes to distinct keys. Both canaries degraded. The read-only check reported `peer_unavailable`. After healing, both sides caught up in 2.729 s. |
| h03 · concurrent edits | Two rows had different values after catch-up. A one-row repair budget refused both. With writers paused and a budget of two, keeping node 1 on both hosts copied two rows to B. The final comparison passed. |
| h04 · SIGKILL on B | A accepted 500 writes while B was down. B had all 500 in 1.498 s after restart. |
| h05 · empty replacement | Recreating B with an empty volume copied 50,000 bulk rows from A. Startup through join took 9.898 s. An additional write replicated and the comparison passed. |

Catch-up does not settle conflicting row values. Compare content before
letting clients use both nodes after a partition. See [operator checks](operations.md).
The times include polling and SSH overhead. No throughput target, data-loss
bound, retention overrun, physical power failure or WAN behavior is implied.

## Reproduce on disposable hosts

The test kills a container, blocks traffic and removes its own data volume.
Use two isolated hosts with no production traffic and a third machine with
Bash, Python 3, SSH and SCP. Allow the two private IPv4 addresses to contact
each other on a free MariaDB port. Verify SSH host keys and key login first.
Both Linux accounts need a container runtime, Python 3 and the same local
image. For rootless Podman, enable lingering for the test user. On B, the
user must be able to run `sudo -n nft` for the partition and cleanup.

```sh
# Prepare the image on each guest
podman pull docker.io/library/mariadb:11.8

# From the controller in this checkout, substitute the two SSH destinations
HOST_A=test@192.0.2.11 HOST_B=test@192.0.2.12 test/two-host.sh
```

For aliases, set `ADDR_A` and `ADDR_B` explicitly to the private IPv4 addresses.
Pass scenario names, for example `test/two-host.sh h01 h02 h03`, to select
a subset. `PORT` defaults to 3306. `RUNTIME` defaults to podman. Set `IMAGE`
to use an already loaded, identical image on both sides. The recorded run
used the defaults for these three options. Use only trusted local SSH options.

## Resource ownership

The runner prints its random container, volume, directory and nftables table
names at startup. It creates a fresh private directory per guest and checks
a run marker before using it. The generated secret is piped over SSH.
Cleanup checks the volume label and container mount. The temporary inet
table on B drops MariaDB traffic between the peers for the selected port
and, for forwarded packets, the container port 3306. It is removed on healing
and cleanup. `KEEP=1` retains the test deployment and secrets for inspection.
It still attempts to remove the firewall table.

After an interruption, check the printed names on **both** guests and inspect
`sudo nft list tables` on B. Remove only resources belonging to that run.
Destroy the disposable guests once you have collected the evidence.

## Is the port open?

After startup test both directions from the other guest, substituting
the private address and port published on the destination.

```sh
timeout 3 bash -c '</dev/tcp/192.0.2.11/3306' && echo open
```

A successful TCP connection tests reachability only. Follow it with
`check --json` on each side. If it fails, check the address bound by the
runtime, host firewall rules and the VM network policy. Keep the port
restricted to trusted peers. A refused connection and a timeout can have
different causes, including a missing listener or dropped packets.
