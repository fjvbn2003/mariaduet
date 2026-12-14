"""Operator-selected write authority. No databases are started here."""

import argparse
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
        flags = argparse.Namespace(json=True, prometheus=False, max_lag_seconds=None, writer="2")
        with (
            mock.patch.dict(fn.__globals__, both=lambda *args: (self.a, self.b)),
            mock.patch("builtins.print") as out,
        ):
            self.assertEqual(fn(flags), 1)
        res = json.loads(out.call_args[0][0])
        self.assertFalse(res["healthy"])
        self.assertCountEqual(res["reasons"], ["peer_writer_missing", "local_unexpected_writer"])

    def test_isolation_does_not_hide_a_reachable_unexpected_writer(self):
        fn = tool["cmd_check"]
        flags = argparse.Namespace(json=True, prometheus=False, max_lag_seconds=None, writer="none")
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
