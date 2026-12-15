"""A missing or sick Galera member is not proof that quorum blocked a write."""

import subprocess
import unittest

import compare_galera as sample


class QuorumControls(unittest.TestCase):
    def test_both_members_must_be_synced_and_carry_the_expected_votes(self):
        original = dict(
            wsrep_cluster_status="Primary",
            wsrep_cluster_size="2",
            wsrep_cluster_weight="2",
            wsrep_local_state_comment="Synced",
            wsrep_ready="ON",
        )
        self.assertTrue(sample.ready(original, 2))
        for key, wrong in (
            ("wsrep_cluster_status", "Disconnected"),
            ("wsrep_cluster_size", "1"),
            ("wsrep_cluster_weight", "3"),
            ("wsrep_local_state_comment", "Donor/Desynced"),
            ("wsrep_ready", "OFF"),
        ):
            with self.subTest(key=key):
                self.assertFalse(sample.ready({**original, key: wrong}, 2))
                self.assertFalse(sample.ready({k: v for k, v in original.items() if k != key}, 2))

    def test_distinguishes_non_primary_from_a_dead_node_or_missing_status(self):
        for label in ("non-Primary", "NON_PRIMARY"):
            self.assertTrue(sample.isolated(dict(wsrep_cluster_status=label, wsrep_ready="OFF")))
        self.assertFalse(sample.isolated({}))
        self.assertFalse(sample.isolated({"wsrep_cluster_status": "non-Primary"}))
        self.assertFalse(sample.isolated(dict(wsrep_cluster_status="Disconnected", wsrep_ready="OFF")))
        self.assertFalse(sample.isolated(dict(wsrep_cluster_status="Primary", wsrep_ready="OFF")))
        self.assertFalse(sample.isolated(dict(wsrep_cluster_status="non-Primary", wsrep_ready="ON")))

    def test_uses_one_machine_readable_gtid_channel(self):
        from unittest.mock import Mock

        pair = object.__new__(sample.Pair)
        pair.mode = "gtid"
        pair.query = Mock()
        for raw in ("Yes\n", "", "No\n", "Connecting\nConnecting\n", "Connecting\n"):
            pair.query.return_value.stdout = raw
            with self.subTest(raw=raw):
                self.assertEqual(pair.disconnected("a"), raw == "Connecting\n")
                self.assertIn("information_schema.SLAVE_STATUS", pair.query.call_args[0][1])

    def test_both_endpoints_detached_and_all_restored_even_on_failure(self):
        from unittest.mock import Mock, call

        pair = object.__new__(sample.Pair)
        pair.names = {"a": "a", "b": "b"}
        pair.address = {"a": "ip1", "b": "ip2"}
        pair.link = "pair"
        for at in (2, 3, None):
            seq = [None] * 4
            if at:
                seq[at - 1] = RuntimeError("network")
            pair.runtime_cmd = Mock(side_effect=seq)
            with self.assertRaises(RuntimeError):
                with pair.cut():
                    self.assertEqual(pair.runtime_cmd.call_count, 2)
                    raise RuntimeError("write")
            expected = [call("network", "disconnect", "pair", n) for n in "ab"]
            if at != 2:
                expected.append(call("network", "connect", "--ip", "ip2", "pair", "b"))
            expected.append(call("network", "connect", "--ip", "ip1", "pair", "a"))
            self.assertEqual(pair.runtime_cmd.call_args_list, expected)

    def test_rejects_weighted_votes_and_overrides(self):
        config = "pc.weight = 1; pc.ignore_sb = false; pc.ignore_quorum = false; other = value"
        self.assertTrue(sample.equal_vote(config))
        for bad in (
            "",
            config.replace("1", "2"),
            config.replace("false", "true", 1),
            config.replace("pc.ignore_quorum", "pc.other"),
            config + ";pc.weight = 1",
        ):
            self.assertFalse(sample.equal_vote(bad))

    def test_only_specific_wsrep_refusal_counts(self):
        good = "ERROR 1047 (08S01) at line 1: WSREP has not yet prepared node for application use"
        for status, msg, ok in (
            (1, good, True),
            (0, good, False),
            (1, "ERROR 1047 (08S01): Unknown command", False),
            (1, "ERROR 1062 (23000): Duplicate entry", False),
            (1, "ERROR 2002: Can't connect to local server", False),
            (125, good, False),
            (1, "", False),
        ):
            self.assertEqual(sample.refused(subprocess.CompletedProcess([], status, "", msg)), ok)

    def test_unrelated_writes_must_arrive_once_on_both_after_the_link_returns(self):
        for mode in ("gtid", "galera"):
            answer = "1\tbase\n" + ("2\ta\n3\tb\n" if mode == "gtid" else "") + "4\thealed"
            self.assertTrue(sample.reconciled(mode, [answer, answer]))
            for other in (answer + "\n5\textra", answer.replace("healed", "stale"), "1\tbase"):
                self.assertFalse(sample.reconciled(mode, [answer, other]))
                self.assertFalse(sample.reconciled(mode, [other, other]))
        self.assertFalse(sample.reconciled("incorrect", ["1\tbase\n4\thealed"] * 2))


if __name__ == "__main__":
    unittest.main()
