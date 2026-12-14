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


if __name__ == "__main__":
    unittest.main()
