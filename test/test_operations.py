"""Offline regression tests. No runtime or cluster is needed."""
import argparse
import json
from pathlib import Path
import os
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


CLI = Path(__file__).resolve().parents[1] / "bin" / "mariaduet"
tool = runpy.run_path(str(CLI))
write = tool["write_secret_file"]


class PublishedPorts(unittest.TestCase):
    def test_loopback_default_and_explicit_link_address(self):
        with tempfile.TemporaryDirectory() as d:
            secret = Path(d, "secret")
            secret.write_text("x" * 32)
            for action, flag in (("up", "-p "), ("quadlet", "PublishPort=")):
                cmd = [sys.executable, str(CLI), action, "--dry-run", "--runtime", "podman",
                       "--conf", str(Path(d, "conf")), "--secret-file", str(secret),
                       "--peer", "two"] + "--node-id 1".split()
                text = subprocess.check_output(cmd, universal_newlines=True)
                self.assertIn(flag + "127.0.0.1:3306:3306", text)
                self.assertNotIn(flag + "3306:", text)
                link = "192.0.2.11:3306:3306"
                text = subprocess.check_output(cmd + ["--publish", link], universal_newlines=True)
                self.assertIn(flag + link, text)
                self.assertNotIn(flag + "127.0.0.1:", text)
            self.assertFalse(Path(d, "conf").exists())


class PrivateFiles(unittest.TestCase):
    def test_replace_preserves_previous_reader_and_unrelated_files(self):
        # A reader that already opened the old file must see a complete old version.
        with tempfile.TemporaryDirectory() as d:
            file = Path(d, "secret")
            other = Path(d, "other")
            other.write_text("unrelated")
            for suffix in (".tmp", ".new"):
                Path(str(file) + suffix).symlink_to(other)
            file.write_text("old")
            with file.open() as reader:
                write(str(file), "new")
                self.assertEqual(reader.read(), "old")
            self.assertEqual(other.read_text(), "unrelated")
            self.assertEqual(file.read_text(), "new")
            self.assertEqual(file.stat().st_mode & 0o777, 0o600)

    def test_failed_write_keeps_last_good_file_and_removes_scratch(self):
        with tempfile.TemporaryDirectory() as d:
            file = Path(d, "state.json")
            file.write_text("last good")
            with self.assertRaises(UnicodeError):
                write(str(file), "invalid: \ud800")
            self.assertEqual(file.read_text(), "last good")
            self.assertEqual(list(Path(d).iterdir()), [file])

    def test_existing_symlink_does_not_redirect_a_private_write(self):
        with tempfile.TemporaryDirectory() as d:
            other = Path(d, "other")
            other.write_text("unrelated")
            dest = Path(d, "secret")
            dest.symlink_to(other)
            write(str(dest), "new")
            self.assertFalse(dest.is_symlink())
            self.assertEqual(other.read_text(), "unrelated")


class CheckOutput(unittest.TestCase):
    def probe(self, *options):
        with tempfile.TemporaryDirectory() as d:
            # No real runtime can be contacted. A broken config/runtime must be
            # representable to an alert rule without copying stderr to a label.
            cmd = [sys.executable, str(CLI), "check"] + ["--name", "test", "--runtime", "docker"] + list(options)
            return subprocess.run(cmd, env={"PATH": d}, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                  universal_newlines=True, timeout=10)

    def test_missing_dependency_is_reported_as_degraded(self):
        p = self.probe("--json")
        self.assertEqual(p.returncode, 1, p.stderr)
        result = json.loads(p.stdout)
        self.assertIs(result["healthy"], False)
        self.assertEqual(result["schema"], 1)
        self.assertEqual(result["tool"], "mariaduet")
        self.assertTrue(result["reasons"])
        self.assertFalse(any(result["nodes"].values()))
        self.assertEqual(p.stderr, "")

    def test_failure_emits_scrapable_zero(self):
        p = self.probe("--prometheus")
        self.assertEqual(p.returncode, 1, p.stderr)
        self.assertIn('duet_healthy{tool="mariaduet"} 0', p.stdout.splitlines())
        for family in ("duet_healthy", "duet_node_up", "duet_fault"):
            self.assertIn("# TYPE %s gauge" % family, p.stdout.splitlines())
            self.assertIn("# HELP %s " % family, p.stdout)
        self.assertEqual(p.stderr, "")

    def test_refuses_invalid_limits_and_ambiguous_formats(self):
        for options in (("--json", "--prometheus"), ("--max-lag-seconds", "-1"), ("--timeout", "0")):
            self.assertEqual(self.probe(*options).returncode, 2)


class OperatorLock(unittest.TestCase):
    def test_busy_node_refuses_mutations_but_still_reports_health(self):
        with tempfile.TemporaryDirectory() as home:
            env = {"HOME": home, "PATH": home}
            options = ["--name", "test"]  # no container runtime on PATH
            with mock.patch.dict(os.environ, env):
                with tool["operation_lock"]("test"):
                    p = subprocess.run([sys.executable, str(CLI), "down"] + options, env=env,
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)
                    self.assertEqual(p.returncode, 1, p.stderr)
                    self.assertIn(b"busy", p.stderr)
                    p = subprocess.run([sys.executable, str(CLI), "check", "--json"] + options, env=env,
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)
                    self.assertIs(json.loads(p.stdout)["healthy"], False)
                    with tool["operation_lock"]("another-node"):
                        pass
                with tool["operation_lock"]("test"):
                    pass


class Coverage(unittest.TestCase):
    def setUp(self):
        self.catalog = {("shop", "orders"): {"cols": ["id"], "pk": ["id"], "attributes": [["int"]]}}
        self.args = argparse.Namespace(database=None, require_table=[])
        self.both = mock.Mock(side_effect=self.query)
        patch = mock.patch.dict(tool["compare"].__globals__, both=self.both)
        patch.start()
        self.addCleanup(patch.stop)

    def query(self, query, *args):
        if query is tool["catalog"]:
            return self.catalog, self.catalog
        self.assertIs(query, tool["table_agg"])
        return (0, "0"), (0, "0")

    def test_fresh_pair_with_no_base_table_is_not_verifiable(self):
        self.catalog.clear()
        with self.assertRaises(tool["SqlError"]):
            tool["compare"](self.args)

    def test_required_table_on_both_even_when_its_empty(self):
        self.args.database = ["shop"]
        self.args.require_table = [("shop", "orders")]
        result = tool["compare"](self.args)
        self.assertTrue(tool["identical"](result))
        self.assertEqual((result["tables"], result["rows"]), (1, 0))
        self.args.require_table.append(("shop", "audit"))
        with self.assertRaises(tool["SqlError"]):
            tool["compare"](self.args)

    def test_changed_catalog_invalidates_the_comparison(self):
        self.both.side_effect = [
            (self.catalog, self.catalog), ((0, "0"), (0, "0")), (self.catalog, {})
        ]
        with self.assertRaises(tool["SqlError"]):
            tool["compare"](self.args)

    def test_missing_or_unstable_aggregates_cannot_certify_matching_rows(self):
        agg = tool["table_agg"]
        for fields in ([], ["1"], ["?", "0"], ["1", "NULL"], ["1", "-1"]):
            with self.subTest(fields=fields), mock.patch.dict(agg.__globals__, one=mock.Mock(return_value=fields)):
                with self.assertRaises(tool["SqlError"]):
                    agg(self.args, "local", "shop", "orders", ["id"])

    def test_invalid_or_excluded_table_rejected_before_access(self):
        for value in ("typo", "a.b.c", "shop.", ".orders", "other.orders", "shop.orders\n"):
            p = subprocess.run([sys.executable, str(CLI), "verify", "--database", "shop", "--require-table", value],
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, env={"PATH": ""})
            self.assertEqual(p.returncode, 2)
            self.assertIn(b"--require-table", p.stderr)


class BoundedRepair(unittest.TestCase):
    def test_repair_rejects_duplicate_server_ids_even_with_force(self):
        command = tool["cmd_repair"]
        args = mock.Mock(keep=1, force=True, dry_run=False, wait=0, settle=0)
        with mock.patch.dict(command.__globals__, facts=mock.Mock(return_value={"server_id": 1}),
                             die=mock.Mock(side_effect=SystemExit(1)),
                             compare_wait=mock.Mock(side_effect=AssertionError("same endpoint accepted"))):
            with self.assertRaises(SystemExit):
                command(args)

    def test_changes_in_the_second_scan_block_the_whole_plan(self):
        command = tool["cmd_repair"]
        args = mock.Mock(keep=2, force=False, dry_run=False, wait=0, settle=0, max_rows=20)

        def difference(value):
            d = {"here": {}, "peer": {("1",): "stable", ("2",): value}, "differ": {}}
            return {"only_here": [], "only_peer": [], "structure": [], "no_pk": [], "diff": {("app", "t"): d}}

        def node_id(args, side):
            return {"server_id": 1 if side == "local" else 2}

        pull = mock.Mock()
        with mock.patch.dict(command.__globals__, facts=node_id, replicating=lambda *a: True,
                             compare_wait=lambda *a: difference("before"), compare=lambda a: difference("after"),
                             catalog_pk=lambda *a: ["id"], pull_rows=pull, repair_hazards=lambda *a: {},
                             say=mock.Mock(), die=mock.Mock(side_effect=SystemExit(1))):
            with self.assertRaises(SystemExit):
                command(args)
        pull.assert_not_called()

    def test_repeated_keys_must_not_disappear_from_a_verify_or_repair(self):
        rows = b"'same'\tfirst\n'same'\tsecond\n"
        with mock.patch.dict(tool["table_rows"].__globals__, mdb=mock.Mock(return_value=rows)):
            with self.assertRaises(tool["SqlError"]):
                tool["table_rows"](mock.Mock(), "local", "app", "table", ["id"], ["id"])

    def test_invalid_waits_are_rejected_before_accessing_the_nodes(self):
        for option, value in (("--settle", "nan"), ("--settle", "-1"), ("--wait", "inf")):
            p = subprocess.run([sys.executable, str(CLI), "repair", "--keep", "1", option, value],
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, env={"PATH": ""})
            self.assertEqual(p.returncode, 2)
            self.assertIn(option.encode(), p.stderr)


class TwoHostPreflight(unittest.TestCase):
    def test_bad_settings_never_reach_ssh(self):
        script = CLI.parents[1] / "test" / "two-host.sh"
        with tempfile.TemporaryDirectory() as d:
            marker = Path(d, "called")
            stub = Path(d, "ssh")
            stub.write_text('#!/bin/sh\ntouch "$MARKER"\nexit 1\n')
            stub.chmod(0o700)
            env = dict(os.environ, HOST_A="one", HOST_B="two", ADDR_A="192.0.2.11", ADDR_B="192.0.2.12",
                       MARKER=str(marker), PATH=d + os.pathsep + os.environ["PATH"])
            for changes in ({"REMOTE_DIR": ".."}, {"ADDR_A": "192.0.2.12"}, {"HOST_A": "two"},
                            {"NAME": "bad name"}, {"IMAGE": "-flag"}, {"RUNTIME": "other"},
                            {"PORT": "0"}, {"PORT": "65536"}, {"ADDR_B": "example.org"}):
                p = subprocess.run(["bash", str(script), "h01"], env=dict(env, **changes), timeout=8,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                self.assertEqual(p.returncode, 2, changes)
                self.assertFalse(marker.exists(), changes)
            p = subprocess.run(["bash", str(script), "unknown"], env=env, timeout=8,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            self.assertEqual(p.returncode, 2)
            self.assertFalse(marker.exists())


class Shutdown(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.args = argparse.Namespace(runtime="docker", name="sample", conf=directory.name, data="sample-data")
        Path(directory.name, "state.json").write_text(json.dumps(
            dict(name="sample", runtime="docker", data="sample-data", initialised=True)))
        self.changes = []
        self.running = True
        self.missing = False
        self.failure = ""
        self.removed = set()

    def runtime(self, cmd, **opts):
        action = cmd[1]
        rc, data = 0, b""
        if self.failure == "runtime":
            return subprocess.CompletedProcess(cmd, 1, b"", b"unavailable")
        if action == "container" and cmd[2] == "ls":
            return subprocess.CompletedProcess(cmd, 0, b"", b"")
        if action == "container" and cmd[2] == "inspect":
            name = cmd[-1]
            names = {'sample': ['/etc/mariaduet', '/var/lib/mysql']}
            ids = {n: ("%064x" % (i + 1)) for i, n in enumerate(names)}
            name = next((n for n, cid in ids.items() if name == cid), name)
            if self.missing or name in self.removed:
                return subprocess.CompletedProcess(cmd, 1, b"", b"missing")
            mounts = [] if self.failure == "other" else [dict(Destination=p) for p in names[name]]
            data = json.dumps([dict(Id=ids[name], Name="/" + name, Mounts=mounts,
                                   State=dict(Status="running" if self.running else "exited"))]).encode()
        else:
            self.changes.append(cmd[1:])
            rc = int(action == self.failure)
            if action == "stop" and not rc and self.failure != "still running":
                self.running = False
            if action == "rm" and not rc:
                self.removed.add(cmd[-1])
        return subprocess.CompletedProcess(cmd, rc, data, b"error")

    def down(self):
        with mock.patch.object(subprocess, "run", side_effect=self.runtime), \
             mock.patch("shutil.which", return_value="docker"), mock.patch("builtins.print"):
            return tool["cmd_down"](self.args)

    def test_runtime_or_stop_failure_never_reports_success_or_forces_removal(self):
        for failure in ("runtime", "other", "stop", "still running", "rm"):
            with self.subTest(failure=failure):
                self.failure, self.running, self.changes = failure, True, []
                with self.assertRaises(SystemExit) as e:
                    self.down()
                self.assertEqual(e.exception.code, 1)
                if failure in ("runtime", "other"):
                    self.assertEqual(self.changes, [])
                if failure != "rm":
                    self.assertFalse(any(cmd[0] == "rm" for cmd in self.changes))
                for cmd in self.changes:
                    self.assertNotIn("-f", cmd)

    def test_only_a_confirmed_stopped_container_is_removed_by_id(self):
        self.assertEqual(self.down(), 0)
        self.assertTrue(any(cmd[0] == "rm" for cmd in self.changes))
        for cmd in self.changes:
            self.assertRegex(cmd[-1], "^[0-9a-f]{64}$")
            self.assertNotIn("-f", cmd)

    def test_an_already_absent_container_does_not_require_a_stop(self):
        self.missing = True
        self.assertEqual(self.down(), 0)
        self.assertEqual(self.changes, [])

    def test_rejects_path_components_in_node_names_before_opening_state(self):
        with tempfile.TemporaryDirectory() as home:
            cmd = [sys.executable, str(CLI), "down", "--name", "../elsewhere", "--runtime", "docker"]
            p = subprocess.run(cmd, env={"PATH": "", "HOME": home}, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            self.assertEqual(p.returncode, 2)
            self.assertIn(b"--name", p.stderr)



class UnitSettings(unittest.TestCase):
    def test_multiline_quadlet_values_are_refused_before_opening_the_config_directory(self):
        with tempfile.TemporaryDirectory() as home:
            cmd = [sys.executable, "-B", str(CLI), "quadlet", "--out", "unit\nvalue"] + ['--node-id', '1', '--peer', 'two']
            p = subprocess.run(cmd, env={"HOME": home, "PATH": ""}, cwd=home, timeout=5,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            self.assertEqual(p.returncode, 2)
            self.assertIn(b"line", p.stderr)
            self.assertFalse(list(Path(home).iterdir()))


class JoinSafety(unittest.TestCase):
    def setUp(self):
        self.command = tool["cmd_join"]
        self.args = argparse.Namespace(start_timeout=30, first=True, no_tls=False, connect_retry=2)
        self.me = dict(server_id=1, domain=1, log_bin="1", binlog_format="ROW", log_slave_updates="0",
                       user_dbs=0, own_db=0, binlog_pos="", slave_pos="", version="test", exec_mode="STRICT")
        self.peer = dict(self.me, server_id=2, domain=2)
        self.status = dict(Slave_IO_Running="Yes", Slave_SQL_Running="Yes", Using_Gtid="Slave_Pos",
                           Master_Server_Id="2", Seconds_Behind_Master="0")

    def test_grant_does_not_expose_an_unprivileged_login(self):
        for no_tls, expected in ((False, "SSL"), (True, "NONE")):
            self.args.no_tls = no_tls
            sql = mock.Mock()
            with mock.patch.dict(self.command.__globals__, wait_ready=mock.Mock(), say=mock.Mock(),
                                 peer_conf=lambda _: ("peer", 3306, "fixture-password"),
                                 facts=mock.Mock(side_effect=[self.me, self.peer]), slave_status=lambda *_: {}, mdb=sql):
                self.assertEqual(self.command(self.args), 0)
            batch = sql.call_args_list[0][0][2]
            account = [s.strip() for s in batch.split(";") if "@'%'" in s]
            self.assertEqual(account, ["GRANT %s ON *.* TO 'mariaduet'@'%%' IDENTIFIED BY 'fixture-password' "
                                       "REQUIRE %s" % (tool["GRANTS"], expected)])
            self.assertLess(batch.index("CREATE TABLE"), batch.index("GRANT "))
            self.assertTrue(batch.startswith("SET SESSION sql_log_bin=0;"))

    def test_failed_account_query_cannot_echo_the_password(self):
        sql = "GRANT SELECT ON *.* TO 'example'@'%' IDENTIFIED BY 'fixture-password'"
        result = subprocess.CompletedProcess([], 1, stdout=b"", stderr=("Query: "+sql).encode())
        with mock.patch.object(subprocess, "run", return_value=result):
            args = argparse.Namespace(runtime="docker", name="example")
            with self.assertRaises(tool["SqlError"]) as error:
                tool["mdb"](args, "local", sql)
        self.assertNotIn("fixture-password", str(error.exception))

    def test_status_never_writes_through_an_unhealthy_pair(self):
        for peer, link in ((self.me, self.status), (self.peer, dict(self.status, Slave_IO_Running="No")),
                           (self.peer, dict(self.status, Master_Server_Id="9")),
                           (self.peer, dict(self.status, Slave_SQL_Running="No")),
                           (dict(self.peer, domain=1), self.status), (self.peer, {})):
            client = mock.Mock(side_effect=AssertionError("unexpected write canary"))
            with mock.patch.dict(self.command.__globals__, say=mock.Mock(),
                                 facts=mock.Mock(side_effect=[self.me, peer]), Session=client,
                                 slave_status=mock.Mock(side_effect=[link, dict(self.status, Master_Server_Id="1")])):
                self.assertEqual(tool["cmd_status"](argparse.Namespace(timeout=1)), 1)
            client.assert_not_called()

    def test_canary_failure_closes_both_clients(self):
        local, remote = mock.Mock(), mock.Mock()
        local.q.side_effect = tool["SqlError"]("local", "connection closed")
        with mock.patch.dict(self.command.__globals__, say=mock.Mock(),
                             facts=mock.Mock(side_effect=[self.me, self.peer]),
                             Session=mock.Mock(side_effect=[local, remote]),
                             slave_status=mock.Mock(side_effect=[self.status, dict(self.status, Master_Server_Id="1")])):
            self.assertEqual(tool["cmd_status"](argparse.Namespace(timeout=1)), 1)
        remote.close.assert_called_once()
        local.close.assert_called_once()

    def test_status_timeout_must_be_bounded(self):
        for timeout in ("nan", "inf", "0", "-1", "1000"):
            result = subprocess.run([sys.executable, str(CLI), "status", "--timeout", timeout],
                                    env=dict(os.environ, PATH=""), capture_output=True, timeout=5)
            self.assertEqual(result.returncode, 2)
            self.assertIn(b"--timeout", result.stderr)

    def test_status_rejects_unparseable_gtids_before_using_them(self):
        for position in ("", "1-7-0,surprise", "abc", "1-2-3\n", "1-2-3,"):
            with self.assertRaises(tool["SqlError"]):
                tool["canary_position"]("peer", position)
        self.assertEqual(tool["canary_position"]("local", "1-2-3,2-1-123"), "1-2-3,2-1-123")

    def test_client_handles_split_reads_and_stderr_and_closes_its_pipes(self):
        fake = """import sys
for line in sys.stdin:
    if line.startswith("SELECT 'md_"):
        sys.stderr.write("warning" * 20000)
        sys.stderr.flush()
        print("a" * 65536)
        print(line.split("'")[1], flush=True)
"""
        with mock.patch.dict(tool["Session"].__init__.__globals__, client=lambda *a: [sys.executable, "-uc", fake]):
            session = tool["Session"](argparse.Namespace(timeout=1), "peer")
            try:
                for _ in range(2):
                    self.assertEqual(session.q("SELECT 1", timeout=4), ["a" * 65536])
            finally:
                session.close()
            self.assertTrue(all(s.closed for s in (session.p.stdin, session.p.stdout, session.p.stderr)))

    def test_client_is_bounded_when_the_process_never_finishes_a_line(self):
        fake = "import time; print('partial', end='', flush=True); time.sleep(15)"
        with mock.patch.dict(tool["Session"].__init__.__globals__, client=lambda *a: [sys.executable, "-uc", fake]):
            session = tool["Session"](argparse.Namespace(timeout=1), "peer")
            try:
                with self.assertRaises(tool["SqlError"]):
                    session.q("SELECT 1", timeout=0.1)
            finally:
                session.close()
            self.assertIsNotNone(session.p.returncode)


if __name__ == "__main__":
    unittest.main()
