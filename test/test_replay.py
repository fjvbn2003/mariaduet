"""Exercise the README command on the shipped record and on broken copies."""
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TRIAL = Path("test/results/two-guest.json")
SCRIPT = Path("test/replay.py")


def replay(directory, *args):
    return subprocess.run(
        [sys.executable, "-I", "-B", str(SCRIPT)] + list(args),
        cwd=str(directory), stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=10,
    )


class Replay(unittest.TestCase):
    def test_client_reply_tables_use_the_observed_keys(self):
        path = ROOT / "test/results/ubuntu/client-reply.json"
        runs = json.loads(path.read_text(encoding="utf-8"))["runs"]
        self.assertEqual(len(runs), 3)
        expected = []
        for number, row in enumerate(runs, 1):
            end, key = row["last_reply"], row["next_key"]
            self.assertGreater(end, 0)
            self.assertEqual(key, end + 1)
            self.assertEqual((row["confirmed_on_a"], row["confirmed_on_b"]), (end, end))
            a, b = row["next_on_a"], row["next_on_b"]
            self.assertIn((a, b), ((0, 0), (1, 1)))
            self.assertEqual(row["total_per_node"], end + a)
            expected.append("| %d | %d | %d | %d | %d | %d |" %
                            (number, end, row["total_per_node"], key, a, b))
        self.assertEqual([r["next_on_a"] for r in runs], [0, 1, 0])
        for suffix in ("", ".ko"):
            with self.subTest(language=suffix or "en"):
                note = (ROOT / "docs" / ("reply" + suffix + ".md")).read_text(encoding="utf-8")
                self.assertIn("\n".join(expected), note)
                self.assertIn("SELECT count(*) FROM app.k WHERE id = %d;" % runs[1]["next_key"], note)
                self.assertIn("](reply%s.svg)" % suffix, note)
                self.assertTrue((ROOT / "docs" / ("reply" + suffix + ".svg")).is_file())

    def test_readme(self):
        for suffix, extra in (("", []), (".ko", ["--lang", "ko"])):
            with self.subTest(language=suffix or "en"):
                command = " ".join(["python3", "-I", "-B", SCRIPT.as_posix()] + extra)
                doc = (ROOT / ("README" + suffix + ".md")).read_text(encoding="utf-8")
                result = replay(ROOT, *extra)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stderr, b"")
                actual = result.stdout.decode("utf-8")
                self.assertIn("A=v2  B=v1", actual)
                self.assertIn("A=v2  B=v2", actual)
                self.assertIn("peer_unavailable", actual)
                tail = doc.split("```sh\n" + command + "\n```", 1)
                self.assertEqual(len(tail), 2)
                self.assertIn("```text\n" + actual + "```", tail[1][:700])

    def test_inconsistent_evidence_never_prints_a_successful_replay(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            record = root / TRIAL
            record.parent.mkdir(parents=True)
            shutil.copyfile(str(ROOT / SCRIPT), str(root / SCRIPT))

            def rejected():
                result = replay(root)
                self.assertEqual(result.returncode, 1)
                self.assertEqual(result.stdout, b"")
                self.assertNotIn(b"private", result.stderr)
                self.assertNotIn(b"Traceback", result.stderr)

            rejected()
            raw = (ROOT / TRIAL).read_text(encoding="utf-8")
            for data in ('{"verified":false,' + raw[1:], "[", " " * 65537 + raw):
                record.write_text(data, encoding="utf-8")
                rejected()
            for changes in (
                {"verified": 1},
                {"tool": "private"},
                {"steps": json.loads(raw)["steps"][:2]},
                {"steps": [None, None, None]},
            ):
                record.write_text(json.dumps(dict(json.loads(raw), **changes)))
                rejected()
            for path, value in (
                (("phase",), "reconnected"),
                (("b",), "v2"),
                (("check", "healthy"), 0),
                (("check", "reasons"), ["private"]),
                (("check", "tool"), "private"),
                (("check", "schema"), True),
            ):
                data = json.loads(raw)
                target = data["steps"][1]
                for key in path[:-1]:
                    target = target[key]
                target[path[-1]] = value
                record.write_text(json.dumps(data))
                rejected()


if __name__ == "__main__":
    unittest.main()
