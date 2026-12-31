"""Every answer of `serve`, over real sockets on loopback. No container runtime is needed."""
import argparse
import contextlib
import json
import os
import re
import runpy
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

CLI = Path(__file__).resolve().parents[1] / "bin" / "mariaduet"
tool = runpy.run_path(str(CLI))
GLOBALS = tool["cmd_serve"].__globals__


def node(number, open_=False, status=(), **change):
    """What route_probe returns: node NUMBER, closed to ordinary clients unless OPEN_."""
    f = dict(server_id=number, domain=number, log_bin="1", binlog_format="ROW", log_slave_updates="0",
             exec_mode="STRICT", read_only="0" if open_ else "1", unfinished=0, one_writer=True, writes_blocked=False,
             binlog_pos="%d-%d-5" % (number, number), slave_pos="%d-%d-5" % (3 - number, 3 - number))
    f["status"] = dict(Slave_IO_Running="Yes", Slave_SQL_Running="Yes", Master_Server_Id=str(3 - number),
                       Using_Gtid="Slave_Pos", Seconds_Behind_Master="0")
    f["status"].update(status)
    f.update(change)
    return f


class Served(unittest.TestCase):
    marked = True

    def setUp(self):
        self.args = argparse.Namespace(name="n", runtime="docker", interval=1, stale_after=10, max_lag_seconds=None,
                                       one_writer=False)
        self.watch = tool["RouteWatch"](self.args)
        self.set("local", node(1, True, one_writer=self.marked))
        self.set("peer", node(2))
        self.listener = tool["open_listener"]("127.0.0.1", 0)
        self.address = self.listener.getsockname()
        self.thread = threading.Thread(target=tool["http_loop"],
                                       args=(self.listener, self.watch.state, self.watch.stop))
        self.thread.start()
        self.addCleanup(self.finish)

    def finish(self):
        self.watch.stop.set()
        self.thread.join(5)
        self.assertFalse(self.thread.is_alive())

    def set(self, side, f, age=0.0):
        self.watch.record(side, f, time.monotonic() - age)

    def raw(self, data, timeout=8):
        with socket.create_connection(self.address, timeout) as s:
            s.sendall(data)
            out = b""
            while True:
                chunk = s.recv(65536)
                if not chunk:
                    return out
                out += chunk

    def get(self, path, method="GET"):
        reply = self.raw(("%s %s HTTP/1.0\r\n\r\n" % (method, path)).encode())
        head, body = reply.decode("ascii").split("\r\n\r\n", 1)
        return int(head.split(" ")[1]), head, body

    def expect(self, writer, ready, reason=None):
        got = self.get("/writer"), self.get("/ready")
        self.assertEqual((got[0][0], got[1][0]), (writer, ready), got)
        if reason:
            self.assertIn(reason, got[0][2] + got[1][2])


class OneWriter(Served):
    def test_an_attempt_without_an_answer_never_confirms_one_writer(self):
        # At startup the peer can time out while local replication still reports two healthy threads.
        for explicit in (False, True):
            args = argparse.Namespace(**vars(self.args))
            args.one_writer = explicit
            watch = tool["RouteWatch"](args)
            t = time.monotonic()
            watch.record("local", node(1, True, one_writer=not explicit), t)
            watch.record("peer", None, t)
            self.assertEqual(watch.state()["writer"], {"ready": False, "reasons": ["peer_unavailable"]})
            watch.record("peer", node(2), t)
            self.assertTrue(watch.state()["writer"]["ready"])
            watch.record("peer", None, time.monotonic())
            self.assertFalse(watch.state()["writer"]["ready"])

    def test_expired_peer_answer_blocks_writes_in_both_directions(self):
        self.watch.up_since -= 60
        for writable in (False, True):
            self.set("peer", node(2, writable), age=11)
            self.expect(503, 200, "peer_unavailable")
            self.assertFalse(json.loads(self.get("/state")[2])["nodes"]["peer"]["up"])

    def test_opening_local_writes_needs_a_new_peer_observation(self):
        self.set("local", node(1))
        self.set("peer", node(2))
        self.set("local", node(1, True))
        self.expect(503, 200, "peer_unchecked")
        self.set("peer", None)
        self.expect(503, 200, "peer_unavailable")
        self.set("peer", node(2, True))
        self.expect(503, 200, "two_writers")
        self.set("peer", node(2))
        self.expect(200, 200)

    def test_a_different_server_id_is_not_always_the_peer(self):
        self.set("peer", node(3))
        self.expect(503, 200, "node_identity")
        self.set("local", node(0, True))
        self.set("peer", node(2))
        self.expect(503, 503, "node_identity")

    def test_a_missing_marker_cannot_change_a_running_service_to_two_writers(self):
        self.set("peer", node(2, True))
        self.set("local", node(1, True, one_writer=False))
        self.expect(503, 200, "two_writers")
        self.assertTrue(json.loads(self.get("/state")[2])["one_writer"])

    def test_a_healthy_pair_from_both_sides(self):
        self.expect(200, 200)
        self.assertEqual(self.get("/health")[0], 200)
        self.set("local", node(2))
        self.set("peer", node(1, True))
        self.assertEqual(self.get("/writer")[2], "no: read_only\n")
        self.expect(503, 200)
        self.assertEqual(self.get("/health")[0], 200)

    def test_no_writer_at_all(self):
        self.set("local", node(1))
        self.expect(503, 200, "read_only")

    def test_an_unknown_mode_is_not_an_open_server(self):
        for value in ("NULL", "OFF", "", None, "2"):
            self.set("local", node(1, read_only=value))
            self.expect(503, 200, "read_only")

    def test_nothing_is_offered_before_the_first_answer(self):
        self.watch.last["local"] = self.watch.answered["local"] = (None, None)
        self.expect(503, 503, "local_unavailable")

    def test_two_open_servers_that_see_each_other_are_both_refused(self):
        for me, peer in ((1, 2), (2, 1)):
            self.set("local", node(me, True))
            self.set("peer", node(peer, True))
            self.expect(503, 200, "two_writers")
            self.assertEqual(self.get("/health")[2], "no: two_writers\n")
        # Losing the other writer cannot make this node safe to offer.
        self.set("peer", None)
        self.expect(503, 200, "peer_unavailable")
        self.watch.answered["peer"] = (node(1, True), time.monotonic() - 11)
        self.expect(503, 200, "peer_unavailable")

    def test_a_peer_with_an_unknown_mode_counts_as_open(self):
        self.set("peer", node(2, read_only="NULL"))
        self.expect(503, 200, "two_writers")

    def test_a_lost_peer_blocks_writes_and_stopped_replication_blocks_reads(self):
        self.set("peer", None)
        self.set("local", node(1, True, dict(Slave_IO_Running="Connecting", Seconds_Behind_Master="NULL")))
        self.set("peer", None)
        self.expect(503, 503, "replication_stopped")
        self.assertEqual(self.get("/writer")[2], "no: peer_unavailable\n")
        self.assertEqual(self.get("/health")[2], "no: peer_unavailable\n")

    def test_a_lost_writer_leaves_the_closed_node_closed(self):
        self.set("local", node(2, status=dict(Slave_IO_Running="Connecting", Seconds_Behind_Master="NULL")))
        self.set("peer", None)
        self.expect(503, 503, "replication_stopped")

    def test_a_node_that_returns_asks_its_peer_first(self):
        # The last answer is 5 s old, and probes failed since. That is a gap when the interval is 1 s.
        self.watch.answered["local"] = (node(1, True), time.monotonic() - 5)
        self.set("local", None)
        self.set("local", node(1, True))
        self.expect(503, 200, "peer_unchecked")
        self.set("peer", None)
        self.expect(503, 200, "peer_unavailable")
        self.set("local", node(1, True))
        self.expect(503, 200, "peer_unavailable")
        self.set("peer", node(2))
        self.expect(200, 200)
        # A gap without a failed probe, such as a stopped `serve`.
        old = node(1, True), time.monotonic() - 60
        self.watch.last["local"] = self.watch.answered["local"] = old
        self.set("local", node(1, True))
        self.expect(503, 200, "peer_unchecked")
        self.set("peer", node(2, True))
        self.expect(503, 200, "two_writers")

    def test_one_lost_probe_is_not_a_gap(self):
        for peer in (node(2), None):
            self.set("peer", peer)
            self.watch.answered["local"] = (node(1, True), time.monotonic() - 1.2)
            self.set("local", None)
            self.expect(503, 503, "local_unavailable")
            self.set("local", node(1, True))
            self.expect(200 if peer else 503, 200, None if peer else "peer_unavailable")

    def test_slow_probes_are_not_a_gap(self):
        old = node(1, True), time.monotonic() - 8
        self.watch.last["local"] = self.watch.answered["local"] = old
        self.set("local", node(1, True))
        self.expect(200, 200)

    def test_the_peers_answer_is_there_as_soon_as_it_counts_as_asked(self):
        watch, seen = self.watch, []

        class Last(dict):
            def __setitem__(self, side, sample):
                dict.__setitem__(self, side, sample)
                seen.append(watch.state()["writer"]["reasons"])
        watch.up_since = time.monotonic()
        watch.last = Last(watch.last)
        self.set("peer", node(2, True))
        self.assertEqual(seen, [["two_writers"]])

    def test_the_peer_address_must_not_lead_back_to_this_node(self):
        self.set("peer", node(1, True))
        self.expect(503, 200, "node_identity")
        self.set("local", node(1))
        self.assertEqual(self.get("/writer")[2], "no: node_identity read_only\n")

    def test_stale_and_failed_answers(self):
        self.watch.up_since -= 60
        self.set("peer", node(2), age=8)
        self.set("local", node(1, True), age=9)
        self.expect(200, 200)
        self.set("local", node(1, True), age=10.5)
        self.expect(503, 503, "local_stale")
        self.set("local", None)
        self.expect(503, 503, "local_unavailable")

    def test_the_age_does_not_follow_the_wall_clock(self):
        with mock.patch.object(time, "time", return_value=0):
            self.expect(200, 200)

    def test_a_node_that_holds_writes_up_still_serves_reads(self):
        self.set("local", node(1, True, writes_blocked=True))
        self.set("peer", None)
        self.expect(503, 200, "writes_blocked")

    def test_a_node_that_is_not_set_up_gets_no_clients(self):
        self.set("local", node(1, True, unfinished=1))
        self.expect(503, 503, "partly_filled")
        self.set("local", dict(node(1, True), status={}))
        self.expect(503, 503, "not_configured")

    def test_reads_follow_replication_on_the_closed_node(self):
        self.set("peer", node(1, True))
        for status, reason in ((dict(Slave_IO_Running="No"), "replication_stopped"),
                               (dict(Slave_IO_Running="Connecting"), "replication_stopped"),
                               (dict(Slave_SQL_Running="No"), "replication_stopped"),
                               (dict(Master_Server_Id="2"), "wrong_source"), (dict(Using_Gtid="No"), "wrong_source"),
                               (dict(Seconds_Behind_Master="NULL"), "lag_unknown")):
            self.set("local", node(2, status=status))
            self.expect(503, 503, reason)

    def test_lag(self):
        self.set("local", node(2, status=dict(Seconds_Behind_Master="30")))
        self.set("peer", node(1, True))
        self.expect(503, 200)
        for limit, code in ((30, 200), (29, 503), (0, 503)):
            self.args.max_lag_seconds = limit
            self.expect(503, code, "lag_exceeded" if code == 503 else None)
            self.assertEqual(self.get("/health")[0], code)
        # The writer has nothing to be behind.
        self.set("local", node(1, True, dict(Seconds_Behind_Master="30")))
        self.set("peer", node(2))
        self.expect(200, 200)

    def test_state_is_complete_and_holds_no_identifiers(self):
        self.set("local", node(1, True, dict(Master_Host="10.0.0.1", Master_User="secret-login",
                                             Last_IO_Error="secret-error"), binlog_pos="1-1-4711", version="11.8.10"))
        code, head, body = self.get("/state")
        self.assertEqual(code, 200)
        self.assertIn("Content-Type: application/json", head)
        state = json.loads(body)
        self.assertEqual((state["schema"], state["tool"], state["one_writer"]), (1, "mariaduet", True))
        local, peer = state["nodes"]["local"], state["nodes"]["peer"]
        self.assertEqual((local["id"], local["read_only"], local["lag_seconds"]), (1, False, 0))
        self.assertEqual((peer["id"], peer["read_only"], peer["up"]), (2, True, True))
        self.assertLess(local["age_seconds"], 5)
        for word in ("10.0.0.1", "secret", "4711", "11.8.10"):
            self.assertNotIn(word, body)
        self.set("local", None)
        code, _, body = self.get("/state")
        self.assertEqual((code, json.loads(body)["one_writer"]), (200, True))


class ExpectedWriter(Served):
    """The balancer must follow the operator's approved ID, not whichever server opens."""
    marked = False

    def start(self, writer, local, peer):
        args = argparse.Namespace(**vars(self.args), writer=writer)
        watch = tool["RouteWatch"](args)
        t = time.monotonic()
        watch.record("local", local, t)
        watch.record("peer", peer, t)
        return watch.state()

    def test_the_expected_writer_uses_server_ids_on_both_sides(self):
        for expected, other in ((1, 2), (2, 1)):
            for local in (expected, other):
                peer = 3 - local
                state = self.start(str(expected), node(local, local == expected, one_writer=False),
                                   node(peer, peer == expected))
                self.assertTrue(state["one_writer"])
                self.assertEqual(state["expected_writer"], str(expected))
                self.assertTrue(state["health"]["ready"])
                self.assertEqual(state["writer"]["ready"], local == expected)

    def test_a_reversed_assignment_blocks_both_ends_until_approved(self):
        for local, peer in ((node(1), node(2, True)), (node(2, True), node(1))):
            state = self.start("1", local, peer)
            self.assertFalse(state["writer"]["ready"])
            self.assertFalse(state["health"]["ready"])
            self.assertIn("unexpected_writer", " ".join(state["writer"]["reasons"]))
            self.assertIn("writer_missing", " ".join(state["health"]["reasons"]))

    def test_maintenance_never_offers_either_node(self):
        for a in (False, True):
            for b in (False, True):
                state = self.start("none", node(1, a), node(2, b))
                self.assertFalse(state["writer"]["ready"])
                self.assertEqual(state["health"]["ready"], not (a or b))

    def test_pinned_writer_checks_replication_policy_and_lag(self):
        self.args.max_lag_seconds = 5
        for peer, reason in ((node(2, exec_mode="IDEMPOTENT"), "peer_conflict_policy"),
                             (node(2, status=dict(Seconds_Behind_Master="6")), "lag_exceeded"),
                             (node(2, status=dict(Slave_IO_Running="Connecting")), "peer_replication_stopped"),
                             (node(2, status=dict(Master_Server_Id="2")), "peer_wrong_source"),
                             (node(2, unfinished=1), "peer_partly_filled"),
                             (None, "peer_unavailable")):
            state = self.start("1", node(1, True), peer)
            self.assertFalse(state["writer"]["ready"], reason)
            self.assertIn(reason, state["writer"]["reasons"])
            self.assertFalse(state["health"]["ready"], reason)

    def test_every_status_in_the_two_diagrams_comes_from_the_handler(self):
        from xml.etree import ElementTree
        status_codes = []
        for expected, opened, connected in (("1", 1, True), ("1", 1, False),
                                            ("1", 2, True), ("2", 2, True)):
            for server_id in (1, 2):
                other = 3 - server_id
                local = node(server_id, server_id == opened)
                peer = node(other, other == opened) if connected else None
                state = self.start(expected, local, peer)
                code, _, _ = tool["http_answer"]("GET", "/writer", lambda: state)
                status_codes.append(str(code))
        self.assertEqual(status_codes, ["200", "503", "503", "503", "503", "503", "503", "200"])
        for suffix in (".ko", ""):
            docs = CLI.parents[1] / "docs"
            image = "writer%s.svg" % suffix
            root = ElementTree.parse(docs / image).getroot()
            cells = [e.text for e in root.findall(".//{http://www.w3.org/2000/svg}text")]
            self.assertEqual([s for s in cells if s in ("200", "503")], status_codes)
            self.assertEqual([s for s in cells if s.startswith("--writer")],
                             ["--writer 1"] * 3 + ["--writer 2"])
            guide = (docs / ("routing%s.md" % suffix)).read_text(encoding="utf-8")
            self.assertIn("](" + image + ")", guide)
            for option in ("--writer 1", "--writer 2", "--writer none", "peer_unavailable",
                           "local_unexpected_writer", "not_selected", "maintenance", "expected_writer"):
                self.assertIn(option, guide)

    def test_the_http_service_never_switches_to_the_unapproved_writer(self):
        self.args.writer = "1"
        self.set("local", node(2, True))
        self.set("peer", node(1))
        self.expect(503, 200, "local_unexpected_writer")
        self.assertEqual(json.loads(self.get("/state")[2])["expected_writer"], "1")
        self.set("peer", None)
        self.expect(503, 200, "peer_unavailable")


class LostHistory(Served):
    def test_health_names_the_node_whose_data_is_older(self):
        self.set("peer", node(2, history_lost=True))
        state = self.watch.state()
        self.assertEqual(state["health"], {"ready": False, "reasons": ["peer_history_lost"]})
        self.assertTrue(state["writer"]["ready"])

    def test_a_server_missing_its_own_changes_cannot_serve_its_older_copy(self):
        for expected in (None, "1", "none"):
            for writable in (True, False):
                with self.subTest(expected=expected, writable=writable):
                    self.args.writer = expected
                    self.set("local", node(1, writable, history_lost=True))
                    self.set("peer", node(2))
                    self.expect(503, 503, "local_history_lost")
                    self.assertIn("local_history_lost", self.get("/ready")[2])

    def ask_once(self, watch, side, reply):
        def probe(_args, _side):
            watch.stop.set()
            return dict(reply)
        with mock.patch.dict(GLOBALS, route_probe=probe, say=mock.Mock()):
            watch.stop.clear()
            watch.poll(side)

    def test_no_first_success_before_both_histories_have_been_checked(self):
        for writer in (1, 2):
            for last in (30, 60):
                for gap in ("start", "timeout", "stale"):
                    with self.subTest(writer=writer, last=last, gap=gap):
                        self.args.writer = str(writer)
                        watch = tool["RouteWatch"](self.args)
                        local = node(writer, True, binlog_pos="%d-%d-%d" % (writer, writer, last))
                        peer = node(3 - writer, slave_pos="%d-%d-60" % (writer, writer))
                        if gap != "start":
                            watch.record("peer", node(3 - writer), time.monotonic() - (11 if gap == "stale" else 1))
                        if gap == "timeout":
                            watch.record("peer", None, time.monotonic())
                        self.ask_once(watch, "local", local)
                        self.ask_once(watch, "peer", peer)
                        for path in ("/writer", "/health", "/ready"):
                            code, _, body = tool["http_answer"]("GET", path, watch.state)
                            self.assertEqual(code, 503, body)
                            self.assertIn("history_unknown", body)
                        self.ask_once(watch, "local", local)
                        for path in ("/writer", "/health", "/ready"):
                            code, _, body = tool["http_answer"]("GET", path, watch.state)
                            self.assertEqual(code, 503 if last == 30 else 200, body)
                            if last == 30:
                                self.assertIn("local_history_lost", body)

    def test_the_poller_compares_with_an_answer_that_came_before_its_probe(self):
        reader = {"peer": dict(node(2), binlog_pos="2-2-9", slave_pos="1-1-60")}
        for position, lost in (("", True), ("1-1-30", True), ("1-1-60", False), ("1-1-61", False)):
            watch = tool["RouteWatch"](argparse.Namespace(interval=1, stale_after=10, one_writer=False,
                                                          max_lag_seconds=None))
            watch.record("peer", reader["peer"], time.monotonic())
            mine = dict(node(1, True), binlog_pos=position, slave_pos="2-2-9")

            def probe(_args, _side):
                # The peer applies more while this node is being asked. That answer must not be used.
                watch.record("peer", dict(reader["peer"], slave_pos="1-1-99"), time.monotonic())
                watch.stop.set()
                return mine
            with mock.patch.dict(GLOBALS, route_probe=probe, say=mock.Mock()):
                watch.poll("local")
            self.assertIs(watch.last["local"][0]["history_lost"], lost, position)


class TwoWriters(Served):
    marked = False

    def setUp(self):
        Served.setUp(self)
        self.set("local", node(1, True, one_writer=False, exec_mode="IDEMPOTENT"))
        self.set("peer", node(2, True, one_writer=False, exec_mode="IDEMPOTENT"))

    def test_both_are_offered(self):
        self.expect(200, 200)
        self.assertEqual(self.get("/health")[0], 200)
        self.assertFalse(json.loads(self.get("/state")[2])["one_writer"])

    def test_a_partition_keeps_the_writer_and_ends_the_reads(self):
        self.set("local", node(1, True, dict(Slave_IO_Running="Connecting"), one_writer=False))
        self.set("peer", None)
        self.expect(200, 503, "replication_stopped")

    def test_a_node_that_returns_does_not_wait_for_its_peer(self):
        self.set("local", None)
        self.set("local", node(1, True, one_writer=False))
        self.expect(200, 200)

    def test_the_option_turns_the_check_on(self):
        self.args.one_writer = True
        self.expect(503, 200, "two_writers")


class Probe(unittest.TestCase):
    """What route_probe makes of the client's output."""
    FACTS = "name\tof\tcolumn\n%s\n"
    ROW = "1\t1\t1-1-5\t2-2-9\t1\tROW\t0\t11.8.10-MariaDB\tSTRICT\t1\t1\t0\t0"
    STATUS = ("Slave_IO_State\tMaster_Host\tSlave_IO_Running\tSlave_SQL_Running\tLast_SQL_Error\tSeconds_Behind_Master\n"
              "Waiting\tdb-b\tYes\tYes\ta\\tb\\nc\t4\n")
    OPEN = "@@innodb_read_only\n0\n"

    def probe(self, where, out, code=0, error=b""):
        args = argparse.Namespace(runtime="docker", name="n", timeout=5)
        result = error if isinstance(error, Exception) else subprocess.CompletedProcess([], code, out.encode(), error)
        run = mock.Mock(side_effect=[result])
        with mock.patch.object(subprocess, "run", run):
            f = tool["route_probe"](args, where)
        self.cmd, self.sql = run.call_args[0][0], run.call_args[1]["input"].decode()
        self.limit = run.call_args[1]["timeout"]
        return f

    def test_a_complete_answer(self):
        f = self.probe("local", "one_writer\n" + self.FACTS % self.ROW + self.STATUS + self.OPEN)
        self.assertEqual((f["server_id"], f["read_only"], f["one_writer"], f["writes_blocked"]), (1, "0", True, False))
        self.assertEqual(f["status"]["Last_SQL_Error"], "a\tb\nc")
        self.assertEqual(tool["delay_of"](f), 4)
        self.assertFalse(self.probe("local", self.FACTS % self.ROW + self.STATUS + self.OPEN)["one_writer"])

    def test_replication_that_was_never_set_up(self):
        # The client prints the column names even though there is no row.
        names = self.STATUS.split("\n")[0] + "\n"
        f = self.probe("local", self.FACTS % self.ROW + names + self.OPEN, 1, b"ERROR 1146 (42S02) at line 5")
        self.assertEqual((f["status"], f["writes_blocked"]), ({}, True))
        self.assertEqual(self.probe("peer", self.FACTS % self.ROW + names)["status"], {})

    def test_a_lock_or_a_read_only_engine_blocks_writes(self):
        both = self.FACTS % self.ROW + self.STATUS
        self.assertTrue(self.probe("local", both + self.OPEN, 1, b"ERROR 1205 (HY000)")["writes_blocked"])
        self.assertTrue(self.probe("local", both + self.OPEN.replace("0", "1"))["writes_blocked"])

    def test_the_peer_is_only_read(self):
        f = self.probe("peer", self.FACTS % self.ROW + self.STATUS)
        self.assertEqual(f["server_id"], 1)
        self.assertNotIn("FOR UPDATE", self.sql)
        self.assertIn("--defaults-extra-file=/etc/mariaduet/peer.cnf", self.cmd)
        self.assertIsNone(self.probe("peer", self.FACTS % self.ROW, 1, b"ERROR 1227"))

    def test_the_statements_change_nothing(self):
        self.probe("local", self.FACTS % self.ROW + self.STATUS + self.OPEN)
        words = {s.split()[0] for s in self.sql.split(";") if s.strip()}
        self.assertEqual(words, {"SET", "SELECT", "SHOW"})
        self.assertNotIn("GLOBAL ", self.sql.upper().replace("@@GLOBAL.", ""))

    def test_an_incomplete_answer_is_none(self):
        whole = self.FACTS % self.ROW + self.STATUS + self.OPEN
        for out in ("", "one_writer\n", self.FACTS % "1\t1", self.FACTS % self.ROW, self.FACTS % self.ROW + self.STATUS,
                    self.FACTS % self.ROW.replace("1\t", "x\t", 1), whole[:-3]):
            self.assertIsNone(self.probe("local", out, 1, b"ERROR 2013"), out)
        self.assertIsNone(self.probe("local", "", error=subprocess.TimeoutExpired("docker", 5)))
        self.assertIsNone(self.probe("local", "", error=FileNotFoundError("docker")))

    def test_a_probe_is_limited_inside_the_container_too(self):
        self.probe("peer", "")
        self.assertIn("exec -i n timeout -k 1 5 sh -c ", " ".join(self.cmd))
        self.assertGreater(self.limit, 5)


class Http(Served):
    def test_head_and_options_answer_like_get(self):
        self.set("peer", None)
        for path, code in (("/writer", 503), ("/health", 503), ("/ready", 200)):
            for method in ("GET", "HEAD", "OPTIONS"):
                status, head, body = self.get(path, method)
                self.assertEqual(status, code)
                self.assertEqual(body == "", method == "HEAD")
                length = int(re.search(r"Content-Length: (\d+)", head).group(1))
                self.assertGreater(length, 0)
                self.assertEqual("Allow: GET, HEAD, OPTIONS" in head, method == "OPTIONS")

    def test_paths_and_methods(self):
        for path in ("/", "/writer/", "/PRIMARY", "/state.json", "http://x/writer"):
            self.assertEqual(self.get(path)[0], 404)
        self.assertEqual(self.get("/writer?from=haproxy")[0], 200)
        for method in ("POST", "PUT", "DELETE", "get"):
            status, head, _ = self.get("/writer", method)
            self.assertEqual(status, 405)
            self.assertIn("Allow: GET, HEAD, OPTIONS", head)
        self.assertEqual(self.get("/nowhere", "POST")[0], 404)
        self.assertTrue(self.raw(b"POST /writer HTTP/1.1\r\nContent-Length: 30000\r\n\r\n" + b"x" * 30000)
                        .startswith(b"HTTP/1.1 405 "))

    def test_malformed_requests(self):
        for data in (b"\r\n\r\n", b"GET\r\n\r\n", b"GET /writer\r\n\r\n", b"GET  /writer HTTP/1.1\r\n\r\n",
                     b"GET /writer HTTP/2.0\r\n\r\n", b"\x16\x03\x01\x02\r\n\r\n", b"GET /\xff HTTP/1.1\r\n\r\n",
                     b"GET /writer HTTP/1.1\nX: y\r\n\r\n"):
            self.assertTrue(self.raw(data).startswith(b"HTTP/1.1 400 "), data)
        self.assertEqual(self.get("/writer")[0], 200)

    def test_an_oversized_request_is_refused(self):
        for data in (b"GET /" + b"a" * 20000, b"GET /writer HTTP/1.1\r\nX: " + b"a" * 9000 + b"\r\n\r\n",
                     b"GET /writer HTTP/1.1\r\n" + b"A: b\r\n" * 3000):
            self.assertTrue(self.raw(data).startswith(b"HTTP/1.1 431 "))

    def test_a_slow_header_does_not_extend_its_own_deadline(self):
        with mock.patch.dict(GLOBALS, REQUEST_SECONDS=0.6):
            began = time.monotonic()
            with socket.create_connection(self.address, 5) as s:
                with contextlib.suppress(OSError):
                    for _ in range(20):
                        s.sendall(b"G")
                        time.sleep(0.1)
                reply = s.recv(100)
            self.assertTrue(reply.startswith(b"HTTP/1.1 408 "))
            self.assertLess(time.monotonic() - began, 4)

    def test_connections_above_the_limit_are_closed_and_the_slots_come_back(self):
        self.finish()
        self.watch.stop.clear()
        with mock.patch.dict(GLOBALS, MAX_CONNECTIONS=2, REQUEST_SECONDS=1):
            self.listener = tool["open_listener"]("127.0.0.1", 0)
            self.address = self.listener.getsockname()
            self.thread = threading.Thread(target=tool["http_loop"],
                                           args=(self.listener, self.watch.state, self.watch.stop))
            self.thread.start()
            with socket.create_connection(self.address, 5), socket.create_connection(self.address, 5):
                time.sleep(0.3)
                with socket.create_connection(self.address, 5) as third:
                    try:
                        self.assertEqual(third.recv(10), b"")
                    except ConnectionResetError:
                        pass
            for _ in range(20):
                try:
                    if self.get("/writer")[0] == 200:
                        break
                except (OSError, ValueError, IndexError):
                    pass
                time.sleep(0.2)
            else:
                self.fail("the slots were not released")
            self.finish()

    def test_a_request_never_starts_a_probe(self):
        with mock.patch.dict(GLOBALS, route_probe=mock.Mock(side_effect=AssertionError("probe"))), \
             mock.patch.object(subprocess, "Popen", side_effect=AssertionError("process")):
            for _ in range(20):
                self.assertEqual(self.get("/writer")[0], 200)

    def test_ipv6_literal(self):
        try:
            listener = tool["open_listener"]("::1", 0)
        except OSError:
            self.skipTest("no IPv6 loopback here")
        self.addCleanup(listener.close)
        self.assertEqual(listener.family, socket.AF_INET6)


class Poller(unittest.TestCase):
    def watch(self, check):
        args = argparse.Namespace(name="n", interval=0.05, stale_after=0.5, max_lag_seconds=None, one_writer=False)
        watch = tool["RouteWatch"](args)
        threads = [threading.Thread(target=watch.poll, args=(side,)) for side in ("local", "peer")]
        patch = mock.patch.dict(GLOBALS, route_probe=check, say=self.say)
        patch.start()
        for t in threads:
            t.start()

        def finish():
            watch.stop.set()
            for t in threads:
                t.join(5)
            patch.stop()
        self.addCleanup(finish)
        return watch

    def setUp(self):
        self.lines = []
        self.say = self.lines.append

    def test_a_peer_that_hangs_neither_ages_this_node_nor_piles_up_probes(self):
        release, running, peak = threading.Event(), [], []

        def check(args, side):
            if side == "local":
                return node(1, True)
            running.append(1)
            peak.append(len(running))
            if len(peak) > 1:
                release.wait(3)
            running.pop()
            return node(2) if len(peak) == 1 else None
        watch = self.watch(check)
        self.addCleanup(release.set)
        time.sleep(1)
        self.assertEqual(len(peak), 2)
        state = watch.state()
        self.assertTrue(state["nodes"]["local"]["up"])
        self.assertFalse(state["nodes"]["peer"]["up"])
        self.assertFalse(state["writer"]["ready"])
        self.assertEqual(max(peak), 1)

    def test_even_a_completed_probe_cannot_offer_a_writer_without_a_peer_answer(self):
        release = threading.Event()

        def check(args, side):
            if side == "local":
                return node(1, True)
            release.wait(3)
            return None
        watch = self.watch(check)
        self.addCleanup(release.set)
        time.sleep(0.2)
        self.assertEqual(watch.state()["writer"]["reasons"], ["peer_unchecked"])
        release.set()
        time.sleep(0.3)
        self.assertEqual(watch.state()["writer"]["reasons"], ["peer_unavailable"])

    def test_a_local_probe_that_hangs_makes_the_last_answer_stale(self):
        release, calls = threading.Event(), []

        def check(args, side):
            if side == "peer":
                return node(2)
            calls.append(1)
            if len(calls) > 1:
                release.wait(3)
            return node(1, True)
        watch = self.watch(check)
        self.addCleanup(release.set)
        time.sleep(0.2)
        self.assertTrue(watch.state()["writer"]["ready"])
        time.sleep(0.6)
        self.assertEqual(watch.state()["writer"]["reasons"], ["local_stale"])

    def test_a_lost_probe_is_repeated_at_once(self):
        calls = []

        def check(args, side):
            if side == "peer":
                return node(2)
            calls.append(time.monotonic())
            return None if len(calls) in (2, 4, 5, 6) else node(1, True)
        with mock.patch.object(tool["RouteWatch"], "announce", lambda self: None):
            args = argparse.Namespace(name="n", interval=0.3, stale_after=3, max_lag_seconds=None, one_writer=False)
            watch = tool["RouteWatch"](args)
            with mock.patch.dict(GLOBALS, route_probe=check):
                t = threading.Thread(target=watch.poll, args=("local",))
                t.start()
                time.sleep(2.2)
                watch.stop.set()
                t.join(5)
        gaps = [b - a for a, b in zip(calls, calls[1:])]
        self.assertLess(gaps[1], 0.1)       # 2 was lost, 3 follows at once
        self.assertGreater(gaps[2], 0.15)   # 3 was answered
        self.assertLess(gaps[3], 0.1)       # 4 was lost, 5 follows at once
        self.assertGreater(gaps[4], 0.15)   # 5 was lost too: no faster than the interval
        self.assertGreater(gaps[5], 0.15)

    def test_a_broken_probe_or_log_is_no_answer_and_polling_goes_on(self):
        replies = [KeyError("bug"), node(1, True)]

        def check(args, side):
            if side == "peer":
                return node(2)
            r = replies.pop(0) if len(replies) > 1 else replies[-1]
            if isinstance(r, Exception):
                raise r
            return r

        def say(line):
            self.lines.append(line)
            raise BrokenPipeError()
        self.say = say
        watch = self.watch(check)
        time.sleep(0.4)
        self.assertTrue(watch.state()["writer"]["ready"])
        # Only changes are logged.
        self.assertLessEqual(len(self.lines), 4)


class BalancerExample(unittest.TestCase):
    def test_both_languages_start_with_no_backends_in_service(self):
        configs = []
        for name in ("routing.md", "routing.ko.md"):
            guide = (CLI.parents[1] / "docs" / name).read_text(encoding="utf-8")
            config = guide.split("## HAProxy\n", 1)[1].split("```text\n", 1)[1].split("```", 1)[0]
            configs.append(config)
            self.assertIn("HAProxy 3.2", guide)
            self.assertIn("tcp-request connection reject if { nbsrv(mariadb_writer) gt 1 }", config)
            for path in ("writer", "ready"):
                section = config.split("backend mariadb_" + path + "\n    option", 1)[1].split("\n\n", 1)[0]
                self.assertIn("httpchk GET /" + path + "\n", section)
                self.assertIn("http-check expect status 200", section)
                self.assertIn("default-server init-state fully-down check port 8306", section)
                self.assertIn("on-marked-down shutdown-sessions", section)
                self.assertEqual(section.count("\n    server mariadb"), 2)
        self.assertEqual(configs[0], configs[1])


class CommandLine(unittest.TestCase):
    def test_addresses(self):
        parse = tool["listen_address"]
        self.assertEqual(parse("127.0.0.1:8306"), ("127.0.0.1", 8306))
        self.assertEqual(parse("[::1]:8306"), ("::1", 8306))
        self.assertEqual(parse("[fe80::1%eth0]:80"), ("fe80::1%eth0", 80))
        self.assertEqual(parse("server-1:80"), ("server-1", 80))
        for text in ("", "8306", ":8306", "::1:8306", "127.0.0.1", "[::1]", "a:0", "a:65536", "a b:80", "[x]:80"):
            with self.assertRaises(argparse.ArgumentTypeError, msg=text):
                parse(text)

    def run_cli(self, *options, **kw):
        return subprocess.run([sys.executable, "-B", str(CLI), "serve", "--runtime", "docker"] + list(options),
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=10, **kw)

    def test_refuses_limits_that_make_no_sense(self):
        for options in (("--interval", "0"), ("--interval", "nan"), ("--stale-after", "2"), ("--stale-after", "inf"),
                        ("--interval", "5", "--stale-after", "4"),
                        ("--stale-after", "3.9"), ("--interval", "5", "--stale-after", "9"),
                        ("--max-lag-seconds", "-1"), ("--listen", "::1:80")):
            p = self.run_cli(*options, env={"PATH": ""})
            self.assertEqual(p.returncode, 2, p.stderr)

    def test_ambiguous_or_invalid_writer_is_rejected_before_serving(self):
        for flags in (("--writer", "0"), ("--writer", "1", "--writer", "2"),
                      ("--writer", "none", "--writer", "none"), ("--writer", "1", "--one-writer")):
            p = self.run_cli(*flags, env={"PATH": ""})
            self.assertEqual(p.returncode, 2, p.stderr)

    def test_a_used_port_is_an_error(self):
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            s.listen(1)
            p = self.run_cli("--listen", "127.0.0.1:%d" % s.getsockname()[1], env={"PATH": ""})
        self.assertEqual(p.returncode, 1)
        self.assertIn(b"cannot listen", p.stderr)

    def test_without_a_runtime_it_answers_503_and_stops_cleanly_on_sigterm(self):
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        with tempfile.TemporaryDirectory() as home:
            for number in (signal.SIGTERM, signal.SIGINT):
                p = subprocess.Popen([sys.executable, "-B", str(CLI), "serve", "--runtime", "docker", "--listen",
                                      "127.0.0.1:%d" % port], env={"PATH": "", "HOME": home},
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                try:
                    for _ in range(100):
                        with contextlib.suppress(OSError):
                            with socket.create_connection(("127.0.0.1", port), 5) as c:
                                c.sendall(b"GET /writer HTTP/1.0\r\n\r\n")
                                self.assertIn(b" 503 ", c.recv(100))
                                break
                        time.sleep(0.05)
                    else:
                        self.fail("no answer")
                    p.send_signal(number)
                    out, err = p.communicate(timeout=8)
                finally:
                    if p.poll() is None:
                        p.kill()
                        p.communicate()
                self.assertEqual((p.returncode, err), (0, b""))
                self.assertIn(b"stopped", out)
            self.assertEqual(os.listdir(home), [])


if __name__ == "__main__":
    unittest.main()
