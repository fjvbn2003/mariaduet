# Sending clients to the open writer

[한국어](routing.ko.md) · [One application writer](operations.md#one-application-writer) · [Monitoring](operations.md) · [Overview](../README.md)

`mariaduet serve` answers HTTP health checks about one node. A load balancer that
asks both nodes follows a [handover of the writer](operations.md#approve-a-writer)
without a new configuration. `serve` only reads. It never opens or closes a
server, redirects a client or changes a setting.

## Routing is not fencing

> - **Close or isolate the old writer before you open the other one.** Two open
>   servers that cannot see each other both answer 200 on `/writer`. Neither can
>   know about the other.
> - A 503 stops new connections at the balancer. A client that knows the
>   server's address can still connect there, and an account with
>   `READ ONLY ADMIN` can still write there.
> - **Sessions that are already open stay open** until something closes them.
>   The balancer has to do that (`on-marked-down shutdown-sessions` in HAProxy).
> - An answer is about `--interval` old. If the probe of this node hangs, the
>   last answer stays until the probe gives up, and never longer than
>   `--stale-after`.
> - A server that was just closed can answer 200 for a moment. It refuses
>   ordinary writes with error 1290 from the first moment.

## Start it

Run one `serve` on each server, as the account that started the node.

```sh
bin/mariaduet serve                              # answers on 127.0.0.1:8306
bin/mariaduet serve --listen 192.0.2.11:8306     # for a balancer on another host
curl -i http://127.0.0.1:8306/writer
```

There is no login and no TLS. Anyone who reaches the port can read the state.
Use loopback or a private address and let the firewall admit the balancer only.
An IPv6 address goes in brackets, `--listen '[::1]:8306'`.

| Path | 200 when | Otherwise |
| --- | --- | --- |
| `/writer` | This node answered recently and accepts writes from ordinary clients (`read_only=OFF`, no global read lock). With one writer, also: the peer is not seen open. | 503 |
| `/ready` | This node applies the peer's changes, within `--max-lag-seconds`. With one writer, the writer itself is also ready. | 503 |
| `/health` | The pair passes the same checks as `mariaduet check`, and with one writer at most one server is open. For alerts, not for routing. | 503 |
| `/state` | Always. JSON with the mode and lag of both nodes, the age of each answer and all reasons. | |

`GET`, `HEAD` and `OPTIONS` get the same status. Another path is 404, another
method 405, a request above 8 KiB 431, and one that takes longer than 5 s 408.
At most 64 connections are open at a time. More are closed at once.

### One writer or two

A node that was started with `--read-only` is part of a pair with one writer.
`serve` sees that by itself and shows `"one_writer": true` in `/state`. For a pair
that has one writer but was started without that option, pass `--one-writer` on
both servers.

- **One writer.** While both servers are open and see each other, both answer 503
  on `/writer`. Close one. A server that comes back after a gap asks its peer
  before it answers 200 again, because the peer may have been opened meanwhile.
  One lost probe is not a gap. It is repeated at once.
- **Two writers**, the default of `up`. Both servers answer 200 on `/writer`, also
  while they cannot see each other. That is what a two-way pair is for, and what
  it [can cost](../README.md#before-you-deploy).

If the peer does not answer, an open writer stays in service. Otherwise the loss
of one server would stop writes on both. A peer that was seen open counts as open
until that answer is older than `--stale-after`. If the old writer was lost while
open, the node you open can need that long.

### Reasons

A 503 names its reasons in the body and in `/state`.

| Reason | Meaning |
| --- | --- |
| `read_only` | The server is closed to ordinary clients. |
| `two_writers` | Both servers are open and there should be one. Both answer 503. |
| `peer_unchecked` | This node just started to answer, and its peer has not been asked since. |
| `writes_blocked` | The server is open but holds writes up or refuses them. Causes are `FLUSH TABLES WITH READ LOCK`, `innodb_read_only` and `tx_read_only`. |
| `local_unavailable` | The last probe of this node failed. |
| `local_stale` | No probe finished within `--stale-after`. |
| `node_identity` | The peer address leads back to this node. |
| `not_configured` | `join` has not finished on this node. |
| `partly_filled` | The copy from the peer is running or [broke off](operations.md#if-filling-an-empty-node-breaks-off). |
| `replication_stopped`, `wrong_source` | The node does not follow the peer. |
| `lag_exceeded`, `lag_unknown` | It is behind the limit, or MariaDB reports no delay. |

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
- That nobody is open. `/health` stays 200 then, for example after both servers
  were restarted. Alert on `check --writer 1` or on `/writer`.

| Option | Default | |
| --- | --- | --- |
| `--listen HOST:PORT` | `127.0.0.1:8306` | |
| `--interval S` | 2 | Seconds between probes of each node. |
| `--stale-after S` | 10 | An older answer counts as none. At least twice `--interval`. |
| `--max-lag-seconds N` | no limit | For `/ready` and `/health`. |
| `--one-writer` | as started | See above. |

One probe is one `mariadb` client in the container. Requests read the last result
and never start a probe. A probe that hangs is ended inside the container too.

## As a systemd user unit

> Not run yet.

`~/.config/systemd/user/mariaduet-serve.service`, with your own path and address:

```ini
[Unit]
Description=mariaduet checks for a load balancer

[Service]
ExecStart=/usr/bin/python3 %h/mariaduet/bin/mariaduet serve --listen 192.0.2.11:8306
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

This unit may start at boot. It answers 503 until the node runs. It does not start
the node and does not open it.

## HAProxy

> Not run yet. HAProxy was not installed where `serve` was tested. Check the
> file with `haproxy -c -f haproxy.cfg` and rehearse a handover before you use it.

For one writer:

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
    # Two servers that are both open and cannot see each other. Take no new clients.
    tcp-request connection reject if { nbsrv(mariadb_writer) gt 1 }
    default_backend mariadb_writer

backend mariadb_writer
    option httpchk GET /writer
    http-check expect status 200
    default-server check port 8306 inter 2s downinter 1s fall 2 rise 1 on-marked-down shutdown-sessions
    server mariadb1 192.0.2.11:3306
    server mariadb2 192.0.2.12:3306

# The closed server lags. Use this port only for reads that may be old.
frontend mariadb_read
    bind 127.0.0.1:3308
    default_backend mariadb_ready

backend mariadb_ready
    option httpchk GET /ready
    http-check expect status 200
    default-server check port 8306 inter 2s downinter 1s fall 2 rise 1 on-marked-down shutdown-sessions
    server mariadb1 192.0.2.11:3306
    server mariadb2 192.0.2.12:3306
```

- Bind it where the applications run, or on an address only they can reach.
- MariaDB sees the balancer's address as the client. Create the application
  accounts for that host.
- `on-marked-down shutdown-sessions` closes the sessions to the old writer. A
  client whose commit was under way has to treat it as unknown and check.
- Keep `fall` at 2 or more. One lost probe answers 503 for about 0.1 s, and a
  single failed check must not close the sessions to a healthy writer.
- A restart of `serve` on the writer while its peer is silent answers 503 for
  about 2 s. Two checks can fall into that time, and HAProxy then closes the
  sessions. Raise `fall` first, or wait until the peer is back.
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

> Not run yet, for the same reason.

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
- Two open servers that lost each other both take the address.
- Never use this address for `--peer`. Each node would find itself there.
- `--publish 192.0.2.11:3306:3306` does not answer on 192.0.2.10. Let HAProxy
  listen on that address, or publish on an address that covers it and restrict
  the port in the firewall.

## What was tested

`t15` to `t17` in `test/scenarios.sh` run two `serve` processes against two real
MariaDB 11.8.10 nodes on one machine: a handover, two open servers, a global read
lock, a frozen, a stopped and a killed server, a cut link, a lost probe, and a pair
with two writers. [The log of one run](../test/results/routing-arm64-docker.log)
has the times. `t15` and `t16` use `--interval 0.5 --stale-after 3`. `t17` uses the
default interval and limit:

| Event | Until the answer changed |
| --- | --- |
| Writer closed, 6 times | 1.8 to 1.9 s |
| Other server opened, 6 times | 1.5 to 1.6 s |
| Writer frozen, 3 times | 3.6 to 3.9 s |
| Other server opened while the old writer was frozen open, twice | 7.8 s |

A change shows up at the next probe, so the first two times depend on when it falls
into the interval. The balancer adds its own delay. With the example above it takes a server out after
2 failed checks.

`test/test_serve.py` covers every reason above without a container. The
configurations for HAProxy, keepalived and systemd have not been run. Podman was
not used for these runs.
