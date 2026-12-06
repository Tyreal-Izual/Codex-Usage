import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from claude_host_usage import ClaudeHostUsage
from claude_session_usage import inventory
import ssh_usage


class ClaudeHostUsageTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.local = self.root / "local"
        self.cache = self.root / "cache"
        self.collector = ClaudeHostUsage(self.cache)
        self.offline = set()
        self.deltas = {}
        def fetch(host, previous, worker_path, validate, missing):
            if host in self.offline:
                raise OSError("offline")
            known = {key: row["signature"] for key, row in previous.items()}
            # Match the JSON boundary of the real worker (exercised by the bundle smoke test).
            delta = json.loads(json.dumps(inventory(self.root / host, known)))
            self.deltas[host] = delta
            return ssh_usage.checked_files(delta, previous, validate)

        mock = patch.object(ssh_usage, "fetch_files", side_effect=fetch)
        mock.start()
        self.addCleanup(mock.stop)

    def write(self, host, rows, name="test.jsonl"):
        path = self.root / host / "projects" / "PRIVATE-PROJECT" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("".join(json.dumps(row) + "\n" for row in rows), encoding="utf-8")
        return path

    def message(self, identifier, tokens, model="alpha", stamp="2026-12-06T12:05:00Z"):
        return {"type": "assistant", "sessionId": "PRIVATE-SESSION", "requestId": "PRIVATE-REQ-" + identifier,
                "timestamp": stamp, "cwd": "/PRIVATE-PROJECT",
                "message": {"id": "PRIVATE-MSG-" + identifier, "model": model, "content": "PRIVATE-ANSWER",
                            "usage": {"input_tokens": tokens[0], "output_tokens": tokens[1],
                                      "cache_creation_input_tokens": tokens[2], "cache_read_input_tokens": tokens[3]}}}

    def report(self, *hosts, force=False):
        return self.collector.collect(self.local, hosts, 30, force=force)

    def test_multi_host_dedup_keeps_one_whole_snapshot_and_all_tokens(self):
        a = self.message("a", [5, 5, 0, 90])
        bigger = self.message("a", [100, 30, 10, 0])
        b = self.message("b", [50, 10, 0, 0], model="beta")
        c = self.message("c", [10, 10, 0, 0], model="beta")
        self.write("local", [a, self.message("local", [1, 2, 3, 4])])
        self.write("one", [bigger, a, b])
        self.write("one", [b], "subagents/copy.jsonl")
        self.write("two", [b, c])
        r = self.report("one", "two")
        self.assertEqual([r["hosts"][h]["totals"]["total_tokens"] for h in ("one", "two")], [200, 80])
        self.assertEqual(r["local"]["totals"]["total_tokens"], 110)
        self.assertEqual(r["model_usage"]["additional_ssh_tokens"], 120)
        self.assertEqual(r["combined"]["requests"], 4)
        self.assertEqual(r["combined"]["totals"], {"input_tokens": 161, "output_tokens": 52,
                         "cache_creation_input_tokens": 13, "cache_read_input_tokens": 4, "total_tokens": 230})
        self.assertEqual([(m["model"], m["requests"], m["total_tokens"]) for m in r["model_usage"]["models"]],
                         [("alpha", 2, 150), ("beta", 2, 80)])
        self.assertEqual(r["combined"]["daily"][0]["total_tokens"], 230)
        self.assertEqual(r["combined"]["daily"][0]["requests"], 4)
        for content in [json.dumps(self.deltas), json.dumps(r), *(p.read_text() for p in self.cache.rglob("*.json"))]:
            self.assertNotIn("PRIVATE-", content)
            self.assertNotIn(".jsonl", content)
        self.report("one", "two", force=True)
        self.assertTrue(all(v is None for d in self.deltas.values() for v in d.values()))
        self.assertEqual(self.report("two")["model_usage"]["total_tokens"], 190)

    def test_live_changes_deletions_and_offline_restart(self):
        self.write("local", [self.message("a", [20, 0, 0, 0])])
        remote = self.write("host", [self.message("remote", [50, 10, 0, 0])])
        self.assertEqual(self.report("host")["model_usage"]["total_tokens"], 80)
        self.write("host", [self.message("remote", [70, 10, 0, 0])])
        fresh = self.report("host", force=True)
        self.assertEqual(fresh["model_usage"]["total_tokens"], 100)
        self.collector = ClaudeHostUsage(self.cache)
        self.offline.add("host")
        self.write("local", [self.message("b", [5, 0, 0, 0])], "new.jsonl")
        stale = self.report("host")
        status = next(s for s in stale["status"] if s["host"] == "host")
        self.assertEqual(status["synced_at"], next(s["synced_at"] for s in fresh["status"] if s["host"] == "host"))
        self.assertIn("SSH", status["error"])
        self.assertEqual(stale["model_usage"]["total_tokens"], 105)
        self.offline.clear()
        remote.unlink()
        self.assertEqual(self.report("host", force=True)["model_usage"]["additional_ssh_tokens"], 0)

    def test_unidentified_messages_and_missing_host(self):
        row = self.message("x", [20, 0, 0, 0])
        del row["requestId"], row["message"]["id"], row["sessionId"], row["timestamp"]
        self.write("local", [row, row])
        self.write("local", [row], "other/test.jsonl")
        self.write("one", [row])
        self.write("one", [row], "other/test.jsonl")
        self.assertEqual(self.report("one")["model_usage"]["total_tokens"], 80)
        missing = self.report("missing")
        self.assertIsNone(missing["model_usage"]["additional_ssh_tokens"])
        self.assertNotIn("missing", missing["hosts"])
        self.assertEqual(missing["model_usage"]["total_tokens"], 40)
        (self.root / "missing/projects").mkdir(parents=True)
        empty = self.report("missing", force=True)
        self.assertEqual(empty["hosts"]["missing"]["totals"]["total_tokens"], 0)
        self.assertEqual(empty["model_usage"]["additional_ssh_tokens"], 0)
