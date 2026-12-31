# Sending clients to the open writer

[한국어](routing.ko.md) · [One application writer](operations.md#one-application-writer) · [Monitoring](operations.md) · [Overview](../README.md)

Check `/writer` on both servers before sending an order. With A selected, expect
200 on A and 503 on B. **If both return 503, stop writes.** Follow the
[handover procedure](operations.md#approve-a-writer) before opening B.
`mariaduet serve` reads the state. It changes no settings or connections.

## Keeping writes closed after both servers recover

The [HAProxy example below](#haproxy) follows the reported roles. If you
require a separate decision before resuming traffic, start with the
[Duet Lab approval exercise](https://github.com/fjvbn2003/duet-lab/blob/957ee88004d012a9788ded8b22fd4506c4ae1f8b/examples/approved_route/README.md). Only A can receive traffic. A failed
check closes client sessions and never redirects them to B. The route stays
`HELD` after both servers recover until an operator approves it.

For the exercise, select A with `--writer 1` on both probes. Expect `/writer` to return
200 on A and 503 with `no: not_selected read_only` on read-only B. Check the
application grants and write restrictions if B returns a different response.
Both `/health` checks must pass.

Prepare HAProxy 3.2.31 with Lua 5.4.9 as shown in the exercise. From the
Duet Lab checkout, simulate the responses locally. Verify that a 61-second-old
review number fails and that the open session ends on a fault. The second
command prints a configuration with example addresses.

```sh
python3 -B examples/approved_route/rehearse.py mariaduet A --expiry
python3 -B examples/approved_route/config.py mariaduet A --a 192.0.2.11 --b 192.0.2.12
```

Maintenance on either server interrupts this route. Block clients that
can bypass the proxy separately.

## Routing is not fencing

> - **Close or isolate the old writer before opening the other one.** A silent
>   server may be running. With the defaults for `up` and `serve`, two open
>   servers can both return 200 even when they lose contact.
> - When a balancer acts on a 503, clients can still reach the database directly.
>   Block those connections. Keep `READ ONLY ADMIN` off application accounts.
> - **Sessions that are already open stay open** until something closes them.
>   The balancer has to do that (`on-marked-down shutdown-sessions` in HAProxy).
> - An answer is about `--interval` old. If the probe of this node hangs, the
>   last answer stays until the probe gives up, and never longer than
>   `--stale-after`.
> - A server that was just closed can answer 200 for a moment. It refuses
>   ordinary writes with error 1290 from the first moment.

## Start it

Start both nodes with `up --read-only`. On each host, use the account that
started the node. Keep both write routes closed during setup.

```sh
bin/mariaduet serve --writer none
```

In a second shell, `curl -i http://127.0.0.1:8306/writer` should return 503.
For a balancer on a separate host, add `--listen 192.0.2.11:8306` to `serve`.
Substitute the private IP of each host.

There is no login and no TLS. Anyone who reaches the port can read the state.
Use loopback or a private address and let the firewall admit the balancer only.
An IPv6 address goes in brackets, `--listen '[::1]:8306'`.

| Path | 200 when | Otherwise |
| --- | --- | --- |
| `/writer` | The local probe finds an open server with no write block. In single-writer mode the peer must confirm it is read-only. With `--writer`, only the selected node qualifies and both replication checks must pass. | 503 |
| `/ready` | This node applies changes within the lag limit or serves reads as the single writer. Use this endpoint for reads only. | 503 |
| `/health` | Both sides pass `check`. Single-writer mode rejects two open nodes. With `--writer` the assignment must also match. Use this endpoint for alerts. | 503 |
| `/state` | Always. JSON with the mode and lag of both nodes, the age of each answer and all reasons. | |

`GET`, `HEAD` and `OPTIONS` get the same status. Another path is 404, another
method 405, a request above 8 KiB 431, and one that takes longer than 5 s 408.
At most 64 connections are open at a time. More are closed at once.

### Pin the writer to a server ID

Suppose A has been taking orders and someone opens B. That tells you B can
accept a write. It says nothing about the last order that A confirmed.
[Drain the application and reconcile orders](operations.md#approve-a-writer)
before changing the destination.

![With A selected, losing contact or opening B instead blocks both routes. Only B returns 200 after you select B and both checks pass.](writer.svg)

The numbers are MariaDB `server_id` values. **Set the same ID on both
hosts.** Row three shows a configuration mistake. Row two shows the answers
after the probes have detected the outage. Detection takes time.

1. Start both nodes with `up --read-only`. Keep application traffic blocked.
   Run `bin/mariaduet serve --writer none` on each host. If the service is
   already running, change its arguments and restart it. Neither node will
   be offered for writes. The database settings stay as they were.
2. After an operator opens A, run `bin/mariaduet check --writer 1 --json` on
   both hosts. Test that the application login can write only on A. Run
   the following on each host.

   ```sh
   bin/mariaduet serve --writer 1
   ```

   In a second shell on each host, look for `"expected_writer": "1"` in
   `/state`. Expect a 200 from A and a 503 from B on `/writer`.

   ```sh
   curl -sS http://127.0.0.1:8306/state
   curl -i http://127.0.0.1:8306/writer
   ```

3. To move to B, block traffic again and set `--writer none` on both hosts.
   Drain existing sessions, close A and check replication and acknowledged
   orders. Only after an operator opens B and verifies `check --writer 2`
   and application grants from both sides, switch both services to
   `--writer 2`. Resume traffic once only B returns 200.

`--writer` checks the same replication state, conflict policy and role
assignment as `check --writer`. If you set `--max-lag-seconds`, both directions
must be within the limit. If `serve --help` lacks `--writer`, update both
hosts from the same revision first. The mariaduet bundled with Duet Lab RC2
has no `serve` command.

### When a server stops answering

With one writer, the latest peer probe must confirm that the peer is
read-only. If the probe fails or its result expires, **even the current
writer returns 503**. Restarting `serve` does not change that. A newly
opened server waits for a peer probe started after the change.

When the link recovers and the checks pass, the selected server can
return 200 again. Keep the balancer in maintenance or block the application
at the firewall until an operator clears it. `serve` stores no approval record.

- `--one-writer` follows whichever server is open, without selecting an ID.
  Once `serve` has seen the marker from `up --read-only`, the running process
  keeps checking for a single writer even if the marker disappears. Use
  either `--one-writer` or `--writer`.
- With the defaults for both `up` and `serve`, both servers can take writes
  even during a partition. Check [what happens when both change the same row](../README.md#before-you-deploy).

### Reasons

A 503 names its reasons in the body and in `/state`.

| Reason | Meaning |
| --- | --- |
| `read_only` | The server is closed to ordinary clients. |
| `two_writers` | Both servers are open and there should be one. Both answer 503. |
| `peer_unchecked` | This server returned or became writable. Wait for a peer probe started since then. |
| `peer_unavailable` | The last peer probe failed or expired. Check connectivity and the databases from both hosts. |
| `maintenance` | `--writer none` keeps both write routes closed. |
| `not_selected` | This server has a different ID from the one you chose. Expected on standby. |
| `local_unexpected_writer`, `peer_unexpected_writer` | An unapproved server is open. Block traffic and verify both IDs and modes. |
| `local_writer_missing`, `peer_writer_missing` | The selected writer is read-only. Check for a restart. |
| `local_conflict_policy`, `peer_conflict_policy` | The server lacks the stop-on-conflict policy. |
| `local_partly_filled`, `peer_partly_filled` | The initial copy on that server is incomplete. |
| `writes_blocked` | The server is open but holds writes up or refuses them. Causes are `FLUSH TABLES WITH READ LOCK`, `innodb_read_only` and `tx_read_only`. |
| `local_unavailable` | The last probe of this node failed. |
| `local_stale` | No probe finished within `--stale-after`. |
| `node_identity` | The two IDs must be 1 and 2 in either order. Check the addresses and IDs. |
| `not_configured` | `join` has not finished on this node. |
| `partly_filled` | The copy from the peer is running or [broke off](operations.md#if-filling-an-empty-node-breaks-off). |
| `replication_stopped`, `wrong_source` | The node does not follow the peer. |
| `lag_exceeded`, `lag_unknown` | It is behind the limit, or MariaDB reports no delay. |
| `history_unknown` | The two histories have not been compared in both directions yet. Keep both copies. Check the next probe. |
| `local_history_lost`, `peer_history_lost` | One server lost changes that the other already applied. See [restoring a node](operations.md#restoring-a-node-from-a-backup). |

Suppose A has changes through 30, but B has already applied change 60 from A.
If A reuses 31, B can skip that write. When both probes start together, the first
answers alone cannot establish which side is behind. Just after `serve` starts
or a probe resumes, `/health` can return 503 with `history_unknown`. With
`--writer 1` or `--writer 2`, both `/writer` and `/ready` return 503 in the meantime.

On A, a confirmed loss makes both `/writer` and `/ready` return 503 even if
replication reports zero delay. Otherwise a read on A could miss an order B received.

If the next probe still finds A behind, A reports `local_history_lost`.
If A has passed 60 again, the numbers alone cannot reveal the gap.
Before reconnecting clients, check both servers, run `verify --wait 60`
and compare the rows with the orders the application acknowledged.

The names in `/health` are those of [`check`](operations.md#is-replication-healthy).

### What it does not see

- A full disk, missing grants, and commits that `BACKUP STAGE BLOCK_COMMIT` holds
  up, as backup tools do. No probe commits anything.
- `max_connections`, not reliably. When it is reached the probe may be refused as
  well, and `/writer` then changes between 200 and 503.
- That its own host was suspended or its virtual machine paused. The monotonic
  clock can stand still meanwhile, so the old answers look recent afterwards. An
  open server can answer 200 until its next probe of the peer ends. Not tested.
- A privileged writer. The answer comes from `read_only`, not from whether some
  account can write.
- Rows that differ. Use `verify`.
- A cut link at once. MariaDB reports a delay of 0 until it gives the connection
  up, after `--net-timeout` (10 s by default). `/ready` stays 200 that long.
- Without `--writer`, `/health` can stay green with both servers closed.
  With `--writer none`, both must be closed for a healthy pair. Even in
  maintenance, `/ready` can return 200. Use read-only accounts on the read port.

| Option | Default | |
| --- | --- | --- |
| `--listen HOST:PORT` | `127.0.0.1:8306` | |
| `--interval S` | 2 | Seconds between probes of each node. |
| `--stale-after S` | 10 | An older answer counts as none. At least twice `--interval`. |
| `--max-lag-seconds N` | no limit | For `/ready` and `/health`. Also applies to `/writer` with `--writer`. |
| `--writer none`, `--writer 1`, `--writer 2` | unset | Keep both routes closed or select a single server by ID. |
| `--one-writer` | as started | Follow the open server without picking an ID. |

One probe is one `mariadb` client in the container. Requests read the last result
and never start a probe. A probe that hangs is ended inside the container too.

## As a systemd user unit

> Not run yet.

`~/.config/systemd/user/mariaduet-serve.service`, with your own path and address:

```ini
[Unit]
Description=mariaduet checks for a load balancer

[Service]
ExecStart=/usr/bin/python3 %h/mariaduet/bin/mariaduet serve --writer none --listen 192.0.2.11:8306
Restart=on-failure
RestartSec=2

[Install]
WantedBy=default.target
```

```sh
systemctl --user daemon-reload
systemctl --user enable --now mariaduet-serve
loginctl enable-linger "$USER"
journalctl --user -u mariaduet-serve     # one line each time an answer changes
```

The unit does not start the database or open it. After approval replace `none`
with the same ID in both units. After each edit run `systemctl --user daemon-reload`
then `systemctl --user restart mariaduet-serve` on both hosts. Compare the answers.

## HAProxy

> This example can resume traffic without a separate approval.
> To require one, use the [single-destination exercise](#keeping-writes-closed-after-both-servers-recover).

**Start with both servers out of the pool.** If A returns 503 while B's first
answer is delayed, a client could reach B. Both backends below use
[`init-state fully-down`](https://docs.haproxy.org/3.2/configuration.html#5.2-init-state).
We tested HAProxy 3.2.31. Version 2.8.35 rejects this option. If validation
fails, leave your existing configuration in place, keep traffic blocked
and check your version before proceeding. Do not remove this setting.

Substitute both private addresses and run `haproxy -c -f haproxy.cfg`.
Set the same `--writer` on both hosts. Send the write account only to
3307. Use a read-only account for 3308. **The read port accepts SQL
that modifies data if the account and server allow it.**

```text
global
    maxconn 4096

defaults
    mode tcp
    timeout connect 3s
    timeout check 3s
    timeout client 1h
    timeout server 1h

frontend mariadb_write
    bind 127.0.0.1:3307
    # Reject new clients if HAProxy considers both writers available.
    tcp-request connection reject if { nbsrv(mariadb_writer) gt 1 }
    default_backend mariadb_writer

backend mariadb_writer
    option httpchk GET /writer
    http-check expect status 200
    default-server init-state fully-down check port 8306 inter 2s downinter 1s fall 2 rise 1 on-marked-down shutdown-sessions
    server mariadb1 192.0.2.11:3306
    server mariadb2 192.0.2.12:3306

# The closed server lags. Use this port only for reads that may be old.
frontend mariadb_read
    bind 127.0.0.1:3308
    default_backend mariadb_ready

backend mariadb_ready
    option httpchk GET /ready
    http-check expect status 200
    default-server init-state fully-down check port 8306 inter 2s downinter 1s fall 2 rise 1 on-marked-down shutdown-sessions
    server mariadb1 192.0.2.11:3306
    server mariadb2 192.0.2.12:3306
```

Run `python3 test/check_haproxy.py` with HAProxy 3.2 on your path. It uses
local sockets in place of the databases and delays B's first answer. The
last five `writer` values should be `none → A → none → B → none`. In the
last case both checks returned 200 and HAProxy rejected new connections.

- Bind it where the applications run, or on an address only they can reach.
- MariaDB sees the balancer's address as the client. Create the application
  accounts for that host.
- `on-marked-down shutdown-sessions` closes the sessions to the old writer. A
  client whose commit was under way has to treat it as unknown and check.
- With `fall 2` HAProxy removes a server after two consecutive failures.
  Clients may still reach it after the first 503. Restarting `serve` cannot
  restore the write route while the peer is silent. Block traffic and
  inspect the nodes separately.
- The `reject` line stops new connections only. Sessions that were open stay on
  their server.
- Do not mark a server as `backup` here. HAProxy would then count one server when
  both are open, and the `reject` line would not work.
- When the writer is lost and nobody has opened the other server, the read port
  has no server either. The closed server no longer receives changes.

For two writers leave out the `reject` line. Mark one server as `backup` if all
clients should use the same node while it is there. A node that returns answers
200 on `/writer` before it has caught up, so clients that go back to it can read
old rows and overwrite newer ones. If that matters, use one writer.

## keepalived

> The keepalived configuration below has not been run.

keepalived moves an address between the two servers. Use it with one writer. Write
the same file on both and change `unicast_src_ip` and `unicast_peer`.

```text
global_defs {
    script_user nobody
    enable_script_security
}

vrrp_script mariadb_writer {
    script "/usr/bin/curl -fsS -o /dev/null -m 2 http://127.0.0.1:8306/writer"
    interval 2
    timeout 3
    fall 2
    rise 1
}

vrrp_instance mariadb {
    state BACKUP
    nopreempt
    interface eth0
    virtual_router_id 63
    priority 100
    advert_int 1
    unicast_src_ip 192.0.2.11
    unicast_peer {
        192.0.2.12
    }
    virtual_ipaddress {
        192.0.2.10/24
    }
    track_script {
        mariadb_writer
    }
}
```

- The script has no `weight`, so a server that fails it gives up the address.
  Both start as `BACKUP` with `nopreempt`, so a returning server does not take
  the address back.
- keepalived does not close sessions. A client connected through the address
  waits for its own timeout after a move. Set timeouts and TCP keepalive there,
  or put HAProxy behind the address.
- Both servers may claim the address. Verify isolation separately.
- Never use this address for `--peer`. Each node would find itself there.
- `--publish 192.0.2.11:3306:3306` does not answer on 192.0.2.10. Let HAProxy
  listen on that address, or publish on an address that covers it and restrict
  the port in the firewall.

## What was tested

Two MariaDB 11.8.10 containers ran on one Docker host. The [scenarios](../test/scenarios.sh)
start a `serve` process per node and sample `/writer`. Here is [one run](../test/results/routing-approved-arm64-docker.log).

| Case | What we sampled | Result |
| --- | --- | --- |
| t15 | Both endpoints for 20 s after detecting a partition | Both returned 503 in all 348 samples. A still accepted writes at the database. |
| t16 | Two open servers with `--one-writer` | Both returned 503 in all 35 samples with `two_writers`. |
| t17 | Restart A's `serve` while B stays silent. Sample A for 12 s. | 503 in all 209 samples. |
| t18 | Close A and open B while A is still selected. | Both returned 503 in all 70 samples. Only B returned 200 after selection and checks. |

In t18 the app wrote order 1 on A, then order 2 on B. Both servers ended
with one copy of each order. A separate direct connection could write to an
open database while both routes returned 503. That transaction was rolled back.

These counts say nothing about the time before detection or between samples.
The [older log](../test/results/routing-arm64-docker.log) predates the requirement
for a peer answer. These scenarios queried `serve` directly.

### When does A start returning 503?

We ran two MariaDB 11.8.10 containers on one Ubuntu 24.04 host with
rootless Podman 4.9.3. In `t17` we started polling A’s `/writer` **after**
sending `SIGSTOP` to A. We waited 50 ms between requests. Three runs
gave these times to the first 503.

```text
writer frozen 3 times: 503 after 3870 3464 3921 ms
```

This clock stops before we check what happens to an existing app session.
The next test used different hardware and a different fault. Do not add the
two timings to set a deadline or use elapsed time to open B for writes.

### When did the session close?

In a separate test HAProxy 3.2.31 sat in front of the two databases. We
substituted temporary loopback addresses and ports. **3.1 seconds** elapsed
between A reporting `peer_unavailable` and an existing app session closing.
This measured one run, starting after detection. The next 12 attempts to
connect all failed.

We put both probes in `--writer none` before restoring the link. All six
new connections failed after it returned. With A selected but only B open,
another 20 attempts failed. After verifying B and selecting server 2, the
application placed order 2 on B. Each server held one copy of orders 1 and 2.
[Application connection log](../test/results/haproxy-3.2-arm64-docker.log)
