# Security policy

Only the latest release is supported. mariaduet is experimental (0.x); fixes go
into a new release rather than being backported.

## Reporting a vulnerability

Please do not open a public issue for a security problem. Report it privately
through GitHub: open the repository's **Security** tab and choose
**Report a vulnerability**. Include the output of `mariaduet version` (the
tool, Python, the container runtime, the image and the MariaDB server) and the
steps to reproduce.

## What mariaduet sets up

- **Two credentials per node**, both in the config directory
  (`~/.config/mariaduet/NAME`, mode 0700, files 0600), mounted read-only into
  the container:
  - `root.pw` / `local.cnf`: a random password for `root@localhost`, generated
    on the first start. Remote root login is not created
    (`MARIADB_ROOT_HOST=localhost`).
  - `peer.cnf`: the shared secret you supply with `--secret-file`. It is the
    password of the account `mariaduet@%` on both nodes.
- **What the shared secret can do.** `mariaduet@%` has
  `REPLICATION SLAVE, SLAVE MONITOR, BINLOG MONITOR, RELOAD, SELECT, SHOW VIEW,
  EVENT, TRIGGER, LOCK TABLES` on everything. It can read every row and receive
  every change. It cannot write data, create accounts, or change settings.
  Treat the secret like a backup of the database.
- **TLS between the nodes.** The account is created with `REQUIRE SSL`, so the
  peer cannot use it over an unencrypted connection. MariaDB 11.8 creates a
  certificate by itself and the scenarios run with this default. `--no-tls`
  removes the requirement and has not been measured.
- **Passwords are never put on a command line.** They are read from the option
  files inside the container or sent with the SQL on standard input. The
  replication password is stored by MariaDB in its data directory
  (`master.info`), as with any MariaDB replica.
- **The tool never writes to the peer.** `repair` copies rows from the peer
  into the local node only; `join` on an empty node copies from the peer into
  the local node only.

## What it does not protect

- **Port 3306.** New mappings default to loopback.
  [Publish only on a private link](docs/operations.md#port-settings)
  (`--publish 192.0.2.1:3306:3306` binds it to the address on the link between
  the two servers) and allow it from the peer and your applications only
  (firewalld rich rule or nftables). The account cannot be limited to the
  peer's address inside MariaDB: with rootless Podman's port forwarding every
  remote connection arrives from the same internal address.
- **`serve` has no login and no TLS.** Anyone who reaches its port can read
  which node is open, the reported delay and the reasons. It never shows data,
  accounts, addresses, GTID positions or secrets, and it accepts no command. The
  default address is loopback. For a balancer on another host use a private
  address and a firewall rule ([routing.md](docs/routing.md)). Someone who holds
  all 64 connections open can make the balancer believe that the node is down.
- **The peer is trusted completely.** Whatever the peer writes is applied
  here, including `DROP TABLE` and `GRANT`. A compromised peer is a compromised
  pair, as with any replication.
- **Application accounts** are yours to manage. Accounts created on one node
  replicate to the other like any other statement.
- **Data at rest** is not encrypted by mariaduet.
