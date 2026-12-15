"""One normal insert, two disjoint inserts during a cut and one after recovery."""

import ipaddress
import os
import re
import secrets
import subprocess
import sys
import time
from contextlib import ExitStack, contextmanager
from pathlib import Path

from sandbox import validate_run

READ = "SELECT id,v FROM app.events ORDER BY id"


def ready(state, members):
    return all(
        state.get(key) == value
        for key, value in {
            "wsrep_cluster_status": "Primary",
            "wsrep_cluster_size": str(members),
            "wsrep_cluster_weight": str(members),
            "wsrep_local_state_comment": "Synced",
            "wsrep_ready": "ON",
        }.items()
    )


def equal_vote(settings):
    expect = {"pc.weight": "1", "pc.ignore_sb": "false", "pc.ignore_quorum": "false"}
    found = {}
    for entry in settings.split(";"):
        key, _, value = entry.strip().partition("=")
        key = key.strip()
        if key in expect:
            if key in found:
                return False
            found[key] = value.strip()
    return found == expect


def isolated(state):
    status = state.get("wsrep_cluster_status", "").replace("_", "-").lower()
    return status == "non-primary" and state.get("wsrep_ready") == "OFF"


def refused(result):
    return result.returncode == 1 and bool(
        re.search(
            r"^ERROR 1047 \(08S01\)(?: at line [0-9]+)?: WSREP has not yet prepared node for application use$",
            result.stderr,
            re.M,
        )
    )


def reconciled(mode, rows):
    expected = {"gtid": "1\tbase\n2\ta\n3\tb\n4\thealed", "galera": "1\tbase\n4\thealed"}
    return mode in expected and rows == [expected[mode]] * 2


def wait_for(probe, description, timeout=120):
    end = time.monotonic() + timeout
    while not probe():
        if time.monotonic() >= end:
            raise RuntimeError("No confirmation of " + description)
        time.sleep(0.5)


class Pair:
    def __init__(self, directory, mode, first, second, image):
        self.runtime, _ = validate_run(Path(directory), os.getppid())
        self.prefix = Path(directory).name
        if mode not in ("galera", "gtid") or not re.fullmatch(
            r"docker\.io/library/mariadb@sha256:[0-9a-f]{64}", image
        ):
            raise ValueError("Expected an isolated comparison and a pinned MariaDB image")
        self.mode = mode
        self.address = {"a": str(ipaddress.IPv4Address(first)), "b": str(ipaddress.IPv4Address(second))}
        self.image = image
        self.link = self.prefix + "-link"
        self.names = {n: self.prefix + "-" + n for n in "ab"}
        self.password = secrets.token_hex(32)

    def runtime_cmd(self, *args, env=None, timeout=20, required=True):
        result = subprocess.run(
            [self.runtime, *args],
            timeout=timeout,
            text=True,
            capture_output=True,
            stdin=subprocess.DEVNULL,
            env=env,
        )
        if required and result.returncode:
            raise RuntimeError(f"{args[0]} failed (exit {result.returncode})")
        return result

    def query(self, node, sql, *, required=True):
        # Both clients connect over their own server's local socket.
        client = ["mariadb", "--defaults-extra-file=/etc/mariaduet/local.cnf"]
        if self.mode == "galera":
            client = [
                "sh",
                "-ec",
                'export MYSQL_PWD="$MARIADB_ROOT_PASSWORD"; exec mariadb --no-defaults -uroot "$@"',
                "sh",
            ]
        return self.runtime_cmd("exec", self.names[node], *client, "-NB", "-e", sql, required=required)

    def status(self, node):
        p = self.query(node, "SHOW GLOBAL STATUS LIKE 'wsrep%'", required=False)
        if p.returncode:
            return {}
        return dict(line.split("\t", 1) for line in p.stdout.splitlines() if "\t" in line)

    def rows(self, node):
        return self.query(node, READ).stdout.strip()

    def start_galera(self):
        for node in "ab":
            addr = self.address[node]
            link = f"name={self.link},ip={addr}" if self.runtime == "docker" else f"{self.link}:ip={addr}"
            # Bootstrap only on the first fresh node. Both containers and their
            # files are removed at exit. There is no automatic restart policy.
            self.runtime_cmd(
                "run",
                "-d",
                "--name",
                self.names[node],
                "--network",
                self.prefix + "-lan-" + node,
                "--network",
                link,
                "--env",
                "MARIADB_ROOT_PASSWORD",
                "--env",
                "MARIADB_ROOT_HOST=localhost",
                self.image,
                "--wsrep-on=ON",
                "--wsrep-provider=/usr/lib/galera/libgalera_smm.so",
                "--binlog-format=ROW",
                "--innodb-autoinc-lock-mode=2",
                "--wsrep-sst-method=rsync",
                "--wsrep-node-name=" + node,
                "--wsrep-cluster-name=" + self.prefix,
                "--wsrep-cluster-address=gcomm://" + ",".join(self.address.values()),
                "--wsrep-node-address=" + addr,
                "--wsrep-sst-receive-address=" + addr + ":4444",
                *(["--wsrep-new-cluster"] if node == "a" else []),
                env=dict(os.environ, MARIADB_ROOT_PASSWORD=self.password),
                timeout=240,
            )
            count = 1 if node == "a" else 2
            wait_for(
                lambda node=node, count=count: ready(self.status(node), count),
                "Galera startup on " + node,
            )
        self.wait_pair()
        for node in "ab":
            if self.query(node, "SELECT @@session.wsrep_on").stdout.strip() != "1":
                raise RuntimeError("Galera is disabled")
            options = self.query(node, "SELECT @@GLOBAL.wsrep_provider_options")
            if not equal_vote(options.stdout):
                raise RuntimeError("Expected one vote per member and quorum enforcement")
        print("Galera provider", self.status("a")["wsrep_provider_version"], flush=True)
        print("Two synced members, one vote per node, quorum checks enabled", flush=True)

    def wait_pair(self):
        wait_for(lambda: all(ready(self.status(n), 2) for n in "ab"), "two synchronized voting members")

    def disconnected(self, node):
        if self.mode == "galera":
            return isolated(self.status(node))
        return self.io_state(node) == "Connecting"

    def io_state(self, node):
        # Batch mode omits the field labels in SHOW SLAVE STATUS output.
        return self.query(
            node, "SELECT Slave_IO_Running FROM information_schema.SLAVE_STATUS"
        ).stdout.strip()

    def wait_gtid(self):
        wait_for(lambda: all(self.io_state(n) == "Yes" for n in "ab"), "two running receiver threads")

    @contextmanager
    def cut(self):
        # A one-sided detach left Galera connected in a rootless Podman
        # trial. Remove both link addresses and verify server state too.
        with ExitStack() as restore:
            for n in "ab":
                self.runtime_cmd("network", "disconnect", self.link, self.names[n])
                restore.callback(
                    self.runtime_cmd,
                    "network",
                    "connect",
                    "--ip",
                    self.address[n],
                    self.link,
                    self.names[n],
                )
            yield

    def exercise(self):
        if self.mode == "galera":
            self.start_galera()
        else:
            self.wait_gtid()
        versions = [self.query(n, "SELECT @@version").stdout.strip() for n in "ab"]
        if not versions[0] or versions[0] != versions[1]:
            raise RuntimeError("Server versions differ")
        print(self.mode, versions[0], "on two nodes", flush=True)
        self.query(
            "a",
            "CREATE DATABASE app; CREATE TABLE app.events(id int primary key, v varchar(32)) ENGINE=InnoDB; "
            "INSERT INTO app.events VALUES (1,'base')",
        )
        wait_for(
            lambda: self.query("b", READ, required=False).stdout.strip() == "1\tbase", "the first insert"
        )
        with self.cut():
            wait_for(lambda: all(self.disconnected(n) for n in "ab"), "isolation on both nodes")
            for i, n in enumerate("ab", 2):
                p = self.query(n, f"INSERT INTO app.events VALUES ({i},'{n}')", required=False)
                if self.mode == "galera":
                    if not refused(p):
                        raise RuntimeError(f"Expected WSREP error 1047 from {n}, got exit {p.returncode}")
                    print(n, "non-Primary, wsrep_ready OFF, INSERT refused with 1047", flush=True)
                else:
                    if p.returncode or self.rows(n) != f"1\tbase\n{i}\t{n}":
                        raise RuntimeError("Expected the base row and one local insert on " + n)
                    print(n, "GTID link down, INSERT succeeded, local row confirmed", flush=True)
        if self.mode == "galera":
            self.wait_pair()
        else:
            self.wait_gtid()
        self.query("a", "INSERT INTO app.events VALUES (4,'healed')")
        wait_for(lambda: reconciled(self.mode, [self.rows(n) for n in "ab"]), "identical full event sets")
        print("Final rows on A and B", self.rows("a").replace("\n", ", ").replace("\t", "="))


if __name__ == "__main__":
    try:
        Pair(*sys.argv[1:]).exercise()
    except (ValueError, KeyError, RuntimeError, OSError, subprocess.SubprocessError) as exc:
        sys.exit(f"Comparison failed: {exc}")
