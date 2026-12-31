"""Operator-selected write authority. No databases are started here."""

import argparse
import io
import json
import os
import runpy
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

CLI = Path(__file__).resolve().parents[1] / "bin" / "mariaduet"
tool = runpy.run_path(str(CLI))


def side(node_id, read_only):
    facts = dict(
        server_id=node_id,
        domain=node_id,
        log_bin="1",
        binlog_format="ROW",
        log_slave_updates="0",
        exec_mode="STRICT",
        read_only=read_only,
        binlog_pos="%d-%d-5" % (node_id, node_id),
        slave_pos="%d-%d-5" % (3 - node_id, 3 - node_id),
    )
    status = dict(
        Slave_IO_Running="Yes",
        Slave_SQL_Running="Yes",
        Master_Server_Id=str(3 - node_id),
        Using_Gtid="Slave_Pos",
        Seconds_Behind_Master="0",
    )
    return facts, status


class WriterCheck(unittest.TestCase):
    def setUp(self):
        self.a, self.b = side(1, "0"), side(2, "1")
        self.health = tool["replication_health"]

    def test_matches_server_ids_in_both_directions(self):
        for a, b in ((self.a, self.b), (self.b, self.a)):
            self.assertEqual(self.health(a, b, writer="1"), ([], {"lag_seconds": 0}))
        self.assertCountEqual(
            self.health(self.b, self.a, writer="2")[0], ["local_writer_missing", "peer_unexpected_writer"]
        )
        self.assertEqual(self.health(self.b, self.a, writer="none")[0], ["peer_unexpected_writer"])
        self.a[0]["read_only"] = "1"
        self.assertEqual(self.health(self.a, self.b, writer="none")[0], [])

    def test_two_writers_unknown_mode_and_unsafe_conflict_policy(self):
        self.b[0].update(read_only="0")
        self.assertEqual(self.health(self.a, self.b)[0], [])
        self.assertEqual(self.health(self.a, self.b, writer="1")[0], ["peer_unexpected_writer"])
        for bad in (None, "", "10", "NULL", "OFF", False):
            self.b[0].update(read_only=bad)
            self.assertEqual(self.health(self.a, self.b, writer="1")[0], ["peer_writer_unknown"])
        del self.b[0]["read_only"]
        self.b[0]["exec_mode"] = "IDEMPOTENT"
        self.assertCountEqual(
            self.health(self.a, self.b, writer="1")[0], ["peer_writer_unknown", "peer_conflict_policy"]
        )

    def test_stopped_replication_does_not_hide_a_writer(self):
        self.a[1].clear()
        self.assertCountEqual(
            self.health(self.a, self.b, writer="none")[0],
            ["local_not_configured", "local_unexpected_writer"],
        )

    def test_check_never_mutates_and_reports_drift(self):
        fn = tool["cmd_check"]
        flags = argparse.Namespace(json=True, prometheus=False, max_lag_seconds=None, writer="2", check_xa=False)
        with (
            mock.patch.dict(fn.__globals__, both=lambda *args: (self.a, self.b)),
            mock.patch("builtins.print") as out,
        ):
            self.assertEqual(fn(flags), 1)
        res = json.loads(out.call_args[0][0])
        self.assertFalse(res["healthy"])
        self.assertCountEqual(res["reasons"], ["peer_writer_missing", "local_unexpected_writer"])

    def test_check_asks_again_before_it_reports_a_lost_history(self):
        fn = tool["cmd_check"]
        flags = argparse.Namespace(json=True, prometheus=False, max_lag_seconds=None, writer=None, check_xa=False, timeout=5)
        self.a[0]["binlog_pos"] = "1-1-4"    # the peer already applied 1-1-5
        for again, expected in (
            (["1-1-6"], []),
            (["1-1-4"], ["local_history_lost"]),
            ([], ["local_history_lost"]),
            (tool["SqlError"]("local", "gone"), ["history_unknown"]),
        ):
            one = mock.Mock(side_effect=[again])
            with (
                mock.patch.dict(fn.__globals__, both=lambda *args: (self.a, self.b), one=one),
                mock.patch("builtins.print") as out,
            ):
                self.assertEqual(fn(flags), 1 if expected else 0)
            self.assertEqual(json.loads(out.call_args[0][0])["reasons"], expected)
            one.assert_called_once()

    def test_malformed_position_cannot_clear_a_history_check(self):
        fn = tool["cmd_check"]
        flags = argparse.Namespace(json=True, prometheus=False, max_lag_seconds=None, writer="1", timeout=5,
                                   check_xa=False)
        for text in ("?", "1-1-5,broken", "1-x-5", "1-1-5,", "1-1-5-3"):
            with self.subTest(position=text):
                self.b[0]["slave_pos"] = text
                with mock.patch.dict(fn.__globals__, both=lambda *args: (self.a, self.b)), \
                        mock.patch("builtins.print") as out:
                    self.assertEqual(fn(flags), 1)
                self.assertEqual(json.loads(out.call_args[0][0])["reasons"], ["history_unknown"])

    def test_missing_history_does_not_hide_a_writable_node_or_stopped_replication(self):
        fn = tool["cmd_check"]
        flags = argparse.Namespace(json=True, prometheus=False, max_lag_seconds=None, writer="none", timeout=5,
                                   check_xa=True)
        self.a[0].update(binlog_pos="1-1-4", prepared_xa=1)
        self.b[0].update(binlog_pos="2-2-4", prepared_xa=0)
        self.b[1]["Slave_SQL_Running"] = "No"
        for failed in ("local", "peer"):
            def query(_args, where, _sql, timeout):
                if where == failed:
                    raise tool["SqlError"](where, "gone")
                return ["1-1-4" if where == "local" else "2-2-4"]

            with mock.patch.dict(fn.__globals__, both=lambda *args: (self.a, self.b), one=query), \
                    mock.patch("builtins.print") as out:
                self.assertEqual(fn(flags), 1)
            data = json.loads(out.call_args[0][0])
            other = "local" if failed == "peer" else "peer"
            self.assertCountEqual(data["reasons"], [
                "history_unknown", other + "_history_lost", "local_unexpected_writer",
                "peer_replication_stopped", "local_xa_pending",
            ])
            self.assertEqual(data["metrics"], {"local_prepared_xa": 1, "peer_prepared_xa": 0})

    def test_a_lost_history_does_not_hide_a_prepared_transaction(self):
        fn = tool["cmd_check"]
        flags = argparse.Namespace(json=True, prometheus=False, max_lag_seconds=None, writer=None, timeout=5, check_xa=1)
        self.a[0].update(binlog_pos="1-1-4", prepared_xa=1)
        self.b[0]["prepared_xa"] = 0
        for answer, expected in (
            (["1-1-4"], ["local_history_lost", "local_xa_pending"]),
            (tool["SqlError"]("local", "gone"), ["history_unknown", "local_xa_pending"]),
        ):
            with (
                mock.patch.dict(fn.__globals__, both=lambda *args: (self.a, self.b), one=mock.Mock(side_effect=[answer])),
                mock.patch("builtins.print") as out,
            ):
                self.assertEqual(fn(flags), 1)
            self.assertCountEqual(json.loads(out.call_args[0][0])["reasons"], expected)

    def test_isolation_does_not_hide_a_reachable_unexpected_writer(self):
        fn = tool["cmd_check"]
        flags = argparse.Namespace(json=True, prometheus=False, max_lag_seconds=None, writer="none", check_xa=False)
        for pair, expected in (
            ((self.a, None), ["local_unexpected_writer", "peer_unavailable"]),
            ((None, self.a), ["peer_unexpected_writer", "local_unavailable"]),
        ):
            with (
                mock.patch.dict(fn.__globals__, both=mock.Mock(return_value=pair)),
                mock.patch("builtins.print") as out,
            ):
                self.assertEqual(fn(flags), 1)
            self.assertCountEqual(json.loads(out.call_args[0][0])["reasons"], expected)

    def test_writer_choice_is_unambiguous(self):
        for args in (["--writer", "3"], ["--writer", "1", "--writer", "none"]):
            p = subprocess.run([sys.executable, str(CLI), "check"] + args, capture_output=True)
            self.assertEqual(p.returncode, 2)


class PreparedTransactions(unittest.TestCase):
    """A closed writer and an empty XA list answer different questions."""

    def setUp(self):
        self.a, self.b = side(1, "1"), side(2, "1")
        self.nodes = {"local": self.a, "peer": self.b}
        self.responses = {"local": self.reply(1), "peer": self.reply(2)}
        self.calls = []

    @staticmethod
    def reply(node, *rows, read_only="1"):
        first = "%d\t%s\txa-begin\n" % (node, read_only)
        last = "%d\t%s\txa-end\n" % (node, read_only)
        return first.encode() + b"".join(rows) + last.encode()

    def run_check(self, *flags, writer="none", expect=1):
        main = tool["main"]
        args = [str(CLI), "check", "--timeout", "9", "--writer", writer, *flags]

        def facts(_, where, timeout):
            if not self.nodes[where]:
                raise tool["SqlError"](where, "private-id: unavailable")
            return self.nodes[where][0].copy()

        def recover(_, where, sql, timeout):
            self.calls.append((where, sql, timeout))
            response = self.responses[where]
            if isinstance(response, Exception):
                raise response
            return response

        def status(_, where, timeout):
            return self.nodes[where][1].copy()

        with (
            mock.patch.dict(main.__globals__, facts=facts, slave_status=status, mdb=recover),
            mock.patch.object(sys, "argv", args),
            mock.patch.object(sys, "stdout", io.StringIO()) as out,
            mock.patch.object(sys, "stderr", io.StringIO()) as err,
        ):
            self.assertEqual(main(), expect)
        self.assertEqual(err.getvalue(), "")
        self.assertNotIn("private-id", out.getvalue())
        return out.getvalue()

    def test_existing_check_does_not_fetch_ids_or_change_output(self):
        record = json.loads(self.run_check("--json", expect=0))
        self.assertEqual(self.calls, [])
        self.assertEqual(record["metrics"], {"lag_seconds": 0})
        self.assertTrue(record["healthy"])

    def test_empty_answers_require_both_read_only_servers(self):
        record = json.loads(self.run_check("--json", "--check-xa", expect=0))
        self.assertTrue(record["healthy"])
        self.assertEqual(record["metrics"], {"lag_seconds": 0, "local_prepared_xa": 0, "peer_prepared_xa": 0})
        self.assertCountEqual([c[0] for c in self.calls], ["local", "peer"])
        for _, statement, timeout in self.calls:
            self.assertEqual(timeout, 9)
            self.assertEqual([s.strip() for s in statement.split(";") if s.strip()], [
                "SELECT @@server_id, @@global.read_only, 'xa-begin'",
                "XA RECOVER FORMAT='SQL'",
                "SELECT @@server_id, @@global.read_only, 'xa-end'",
            ])

    def test_an_id_can_be_binary_and_must_not_reach_any_report(self):
        row = b"1\t10\t0\tprivate-id\n"
        self.responses["local"] = self.reply(1, row, b"-7\t2\t0\t0xff00,0x,-7\n")
        self.responses["peer"] = self.reply(2, row)
        data = json.loads(self.run_check("--check-xa", "--json"))
        self.assertEqual(data["reasons"], ["local_xa_pending", "peer_xa_pending"])
        self.assertEqual(data["metrics"]["local_prepared_xa"], 2)
        self.assertEqual(data["metrics"]["peer_prepared_xa"], 1)
        text = self.run_check("--check-xa")
        self.assertIn("DEGRADED", text)
        self.assertNotIn("0xff00", text)
        prom = self.run_check("--check-xa", "--prometheus")
        self.assertIn('duet_healthy{tool="mariaduet"} 0', prom)
        self.assertIn("duet_mariaduet_peer_prepared_xa 1\n", prom)
        self.assertIn("# TYPE duet_mariaduet_local_prepared_xa gauge", prom)
        self.assertNotIn("0xff00", prom)

    def test_partial_or_untrusted_answers_never_become_zero(self):
        for bad in (
            b"", b"private-id\n", self.reply(2)[:-1], self.reply(2)[:-11],
            self.reply(1), self.reply(2, read_only="0"), self.reply(2, b"bad\n"),
            self.reply(2, b"1\t2\tX\tprivate-id\n"), self.reply(2, b"1\t2\t0\tprivate-id\textra\n"),
            tool["SqlError"]("peer", "private-id"), OSError("private-id"),
        ):
            with self.subTest(bad=type(bad).__name__):
                self.responses["peer"] = bad
                res = json.loads(self.run_check("--check-xa", "--json"))
                self.assertEqual(res["reasons"], ["peer_xa_unknown"])
                self.assertNotIn("peer_prepared_xa", res["metrics"])
                self.assertEqual(res["metrics"]["local_prepared_xa"], 0)
                self.assertEqual(res["nodes"], {"local": True, "peer": True})

    def test_keep_evidence_from_the_reachable_server(self):
        self.nodes["peer"] = None
        self.a[0]["read_only"] = "0"
        self.responses["local"] = self.reply(1, b"1\t10\t0\tprivate-id\n", read_only="0")
        res = json.loads(self.run_check("--check-xa", "--json"))
        self.assertEqual(res["reasons"], ["local_unexpected_writer", "local_xa_pending", "peer_unavailable"])
        self.assertEqual(res["metrics"], {"local_prepared_xa": 1})

    def test_failed_recovery_probe_does_not_hide_replication_faults(self):
        self.responses["local"] = tool["SqlError"]("local", "private-id")
        self.b[1]["Slave_SQL_Running"] = "No"
        res = json.loads(self.run_check("--check-xa", "--json"))
        self.assertEqual(res["reasons"], ["local_xa_unknown", "peer_replication_stopped"])
        self.assertEqual(res["metrics"], {"peer_prepared_xa": 0})

    def test_require_the_explicit_hold_once(self):
        for options in [[], ["--writer", "1"], ["--writer", "2"], ["--writer", "none", "--check-xa"]]:
            result = subprocess.run([sys.executable, str(CLI), "check", "--check-xa", *options], capture_output=True)
            self.assertEqual(result.returncode, 2)
            self.assertIn(b"--check-xa", result.stderr)


class RestartPolicy(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.path = Path(work.name)
        self.key = self.path / "key"
        self.key.write_text("sample-not-for-real-deployments")
        self.conf = self.path / "private"

    def call(self, mode, *opts):
        return subprocess.run(
            [
                sys.executable,
                str(CLI),
                mode,
                "--node-id",
                "1",
                "--peer",
                "db-b",
                "--conf",
                str(self.conf),
                "--secret-file",
                str(self.key),
                *opts,
            ],
            env=dict(os.environ, HOME=str(self.path)),
            capture_output=True,
            text=True,
        )

    def test_preview_defaults_and_restricted_overrides(self):
        for mode in ("up", "quadlet"):
            default = self.call(mode, "--dry-run")
            self.assertEqual(default.returncode, 0)
            self.assertNotIn("--read-only=ON", default.stdout)
            self.assertIn("--slave-exec-mode=IDEMPOTENT", default.stdout)
            secure = self.call(mode, "--dry-run", "--read-only")
            self.assertEqual(secure.returncode, 0, secure.stderr)
            self.assertIn("--read-only=ON", secure.stdout)
            self.assertIn("--slave-exec-mode=STRICT", secure.stdout)
            for bad in (["--on-conflict", "continue"], ["--server-arg=--read-only=OFF"]):
                p = self.call(mode, "--read-only", "--dry-run", *bad)
                self.assertNotEqual(p.returncode, 0)
            self.assertFalse(self.conf.exists())

    def test_marker_survives_loss_of_flags_and_binds_the_identity(self):
        args = argparse.Namespace(
            conf=str(self.conf),
            name="billing",
            peer="db-b",
            secret_file=str(self.key),
            node_id=1,
            dry_run=False,
            read_only=True,
        )
        ensure = tool["ensure_conf"]
        ensure(args)
        marker = self.conf / "read-only"
        self.assertEqual(marker.stat().st_mode & 0o777, 0o600)
        old = (self.conf / "peer.cnf").read_bytes()
        for flags in (dict(read_only=False), dict(node_id=2), dict(name="other")):
            with self.subTest(flags=flags), self.assertRaises(SystemExit):
                ensure(argparse.Namespace(**{**vars(args), "peer": "wrong", **flags}))
            self.assertEqual((self.conf / "peer.cnf").read_bytes(), old)
        ensure(args)
        marker.write_bytes(b"")
        with self.assertRaises(SystemExit):
            ensure(args)

    def test_a_link_or_partial_password_set_cannot_silently_change_the_login(self):
        args = argparse.Namespace(
            conf=str(self.conf),
            name="billing",
            peer="db-b",
            secret_file=str(self.key),
            node_id=1,
            dry_run=False,
            read_only=True,
        )
        ensure = tool["ensure_conf"]
        self.conf.mkdir(mode=0o700)
        path = self.conf / "root.pw"
        path.symlink_to(self.key)
        with self.assertRaises(SystemExit):
            ensure(args)
        path.unlink()
        path.write_bytes(b"orphan")
        with self.assertRaises(SystemExit):
            ensure(args)
        self.assertEqual(path.read_bytes(), b"orphan")
        self.assertFalse((self.conf / "peer.cnf").exists())
        path.unlink()
        (self.conf / "local.cnf").write_bytes(b"incomplete")
        with self.assertRaises(SystemExit):
            ensure(args)
        self.assertFalse(path.exists())

    def test_existing_container_or_runtime_failure_cannot_change_credentials(self):
        for name in ("cmd_up", "cmd_quadlet"):
            for result in ((0, b"other\nbilling\n"), (125, b"")):
                fn = tool[name]
                args = argparse.Namespace(runtime="podman", name="billing", dry_run=False)
                completed = subprocess.CompletedProcess([], *result, stderr=b"")
                conf = mock.Mock(side_effect=AssertionError("modified the configuration"))
                with (
                    mock.patch.dict(fn.__globals__, ensure_conf=conf),
                    mock.patch.object(subprocess, "run", return_value=completed),
                    self.assertRaises(SystemExit),
                ):
                    fn(args)
                conf.assert_not_called()


if __name__ == "__main__":
    unittest.main()
