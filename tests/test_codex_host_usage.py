import json
import os
import shlex
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4

import codex_host_usage as hosts
import ssh_usage
import codex_session_usage as sessions
from codex_usage import cached_session_file, scan_sessions_metadata

RUN = subprocess.run


class HostUsageTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.local = self.root / "local"
        self.remote = self.root / "remote"
        self.cache = self.root / "cache"
        self.collector = hosts.HostUsage(self.cache)
        self.deltas = []
        self.offline = False

        def transport(command, **kwargs):
            self.assertEqual(command[-3:-1], ["--", "fixture"])
            self.assertIn("BatchMode=yes", command)
            self.assertIn("StrictHostKeyChecking=yes", command)
            if self.offline:
                return subprocess.CompletedProcess(command, 255, b"")
            args = shlex.split(command[-1])
            reply = RUN([sys.executable, *args[1:]], **kwargs,
                        env={**os.environ, "CODEX_HOME": str(self.remote)})
            if not reply.returncode:
                self.deltas.append(json.loads(reply.stdout))
            return reply

        patcher = patch.object(ssh_usage.subprocess, "run", side_effect=transport)
        self.transport = patcher.start()
        self.addCleanup(patcher.stop)

    def log(self, home, session_id, total, day=1, minute=0, filename=None):
        path = home / f"sessions/2026/12/{day:02}" / (filename or f"rollout-{session_id}.jsonl")
        path.parent.mkdir(parents=True, exist_ok=True)
        events = [
            {"type": "session_meta", "payload": {"id": session_id, "cwd": "/PRIVATE-PROJECT"}},
            {"type": "response_item", "payload": {"content": "PRIVATE-PROMPT"}},
            {"timestamp": f"2026-12-{day:02}T10:{minute:02}:00Z", "type": "event_msg",
             "payload": {"model": "example", "info": {"total_token_usage":
                         {"input_tokens": total - 1, "output_tokens": 1, "total_tokens": total}}}},
        ]
        path.write_text("".join(json.dumps(e) + "\n" for e in events))
        return path

    def report(self, force=False, days=30):
        return self.collector.collect(self.local, ["fixture"], days, cached_session_file, force=force)

    def test_worker_incremental_deduplicated_history_and_removal(self):
        shared = str(uuid4())
        self.log(self.local, shared, 100)
        self.log(self.remote, shared, 140, minute=1)
        other = self.log(self.remote, str(uuid4()), 60, day=2)
        result = self.report(days=1)
        self.assertEqual(result["hosts"]["fixture"]["totals"]["total_tokens"], 200)
        combined = result["combined"]
        self.assertEqual(combined["sessions"], 2)
        self.assertEqual(combined["totals"], {"input_tokens": 198, "output_tokens": 2, "total_tokens": 200})
        self.assertEqual(combined["models"], [{"model": "example", "threads": 2, "tokens_used": 200}])
        self.assertEqual([r["total_tokens"] for r in combined["daily"]], [60])
        self.assertEqual(self.report()["combined"]["daily"][0]["total_tokens"], 140)
        self.assertEqual(self.transport.call_count, 1)
        self.report(force=True)
        self.assertEqual(list(self.deltas[-1].values()), [None, None])
        other.unlink()
        self.log(self.remote, shared, 170, minute=2)
        self.assertEqual(self.report(force=True)["combined"]["totals"]["total_tokens"], 170)
        self.assertEqual(len(self.deltas[-1]), 1)
        for data in (json.dumps(self.deltas), next(self.cache.rglob("*.json")).read_text(), json.dumps(result)):
            self.assertNotIn("PRIVATE-", data)
            self.assertNotIn(".jsonl", data)

    def test_local_sqlite_only_history_survives_remote_addition_and_overlap(self):
        local_only, shared = str(uuid4()), str(uuid4())
        self.local.mkdir()
        with closing(sqlite3.connect(self.local / "state_5.sqlite")) as db, db:
            db.execute("CREATE TABLE threads(id TEXT, model TEXT, tokens_used INTEGER)")
            db.executemany("INSERT INTO threads VALUES (?, ?, ?)",
                           [(local_only, "older-local-model", 1000), (shared, "example", 100)])
        self.log(self.remote, shared, 140)
        self.log(self.remote, str(uuid4()), 60)
        report = self.report()
        self.assertEqual(report["model_usage"], {"source": "local_sqlite_and_ssh", "total_tokens": 1200, "local_tokens": 1100,
                                                "additional_ssh_tokens": 100, "models": [
            {"model": "older-local-model", "threads": 1, "tokens_used": 1000},
            {"model": "example", "threads": 2, "tokens_used": 200}]})
        self.assertEqual(report["combined"]["totals"]["total_tokens"], 200)
        self.assertIsNone(report["local"])
        self.assertTrue(any(s["host"] is None for s in report["status"]))
        self.offline = True
        self.assertEqual(self.report(force=True)["model_usage"], report["model_usage"])

    def test_local_and_combined_log_views_use_same_session_identity(self):
        shared = str(uuid4())
        self.log(self.local, shared, 100, filename="first-copy.jsonl")
        self.log(self.local, shared, 140, minute=1, filename="second-copy.jsonl")
        self.log(self.remote, str(uuid4()), 60)
        result = self.report()
        local = scan_sessions_metadata(self.local)
        self.assertEqual(local["session_files"], 2)
        self.assertEqual(local["files_with_final_token_totals"], 2)
        self.assertEqual(local["daily_usage"][0]["sessions"], 1)
        self.assertEqual(local["final_token_totals_sum"], result["local"]["totals"])
        self.assertEqual(result["local"]["totals"]["total_tokens"], 140)
        self.assertEqual(result["combined"]["totals"]["total_tokens"], 200)
        self.assertEqual(result["model_usage"]["models"], result["combined"]["models"])
        self.assertEqual(result["model_usage"]["total_tokens"], 200)
        self.assertEqual({s["host"]: s["session_tokens"] for s in result["status"]}, {None: 140, "fixture": 60})

    def test_combined_update_uses_the_latest_source_not_the_time_of_the_poll(self):
        self.local.mkdir()
        db_path = self.local / "state_5.sqlite"
        with closing(sqlite3.connect(db_path)) as db, db:
            db.execute("CREATE TABLE threads(id TEXT, model TEXT, tokens_used INTEGER, updated_at INTEGER)")
            db.execute("INSERT INTO threads VALUES (?, 'example', 25, 1700000000)", (str(uuid4()),))
        self.log(self.remote, str(uuid4()), 60)
        with patch.object(ssh_usage.time, "time", return_value=1700000100):
            synced = self.report(force=True)
        self.assertEqual(synced["combined_updated_at_unix_ms"], 1700000100000)
        self.offline = True
        with patch.object(ssh_usage.time, "time", return_value=1700000300):
            offline = self.report(force=True)
            self.assertEqual(offline["combined_updated_at_unix_ms"], synced["combined_updated_at_unix_ms"])
            with closing(sqlite3.connect(db_path)) as db, db:
                db.execute("UPDATE threads SET updated_at=1700000200")
            changed = self.report(force=True)
        self.assertEqual(changed["combined_updated_at_unix_ms"], 1700000200000)
        self.assertEqual(changed["status"][0]["synced_at"], 1700000100)

    def test_combined_update_can_come_from_local_logs_without_a_database(self):
        self.log(self.local, str(uuid4()), 10)
        self.offline = True
        report = self.report()
        self.assertEqual(report["combined_updated_at_unix_ms"], round(sessions.event_time("2026-12-01T10:00:00Z") * 1000))
        self.assertIsNone(report["status"][0]["synced_at"])

    def test_restart_offline_preserves_last_success_and_local_still_advances(self):
        self.log(self.remote, str(uuid4()), 60)
        self.log(self.local, str(uuid4()), 10)
        old = self.report()
        self.collector = hosts.HostUsage(self.cache)
        self.offline = True
        self.log(self.local, str(uuid4()), 20)
        offline = self.report()
        self.assertEqual(offline["status"][0]["synced_at"], old["status"][0]["synced_at"])
        self.assertIn("SSH", offline["status"][0]["error"])
        self.assertEqual(offline["combined"]["totals"]["total_tokens"], 90)
        self.offline = False
        self.assertNotIn("error", self.report(force=True)["status"][0])

    def test_unavailable_without_cache_differs_from_empty_host(self):
        missing = self.report()
        self.assertIsNone(missing["combined"])
        self.assertIsNone(missing["model_usage"]["total_tokens"])
        self.assertIsNone(missing["combined_updated_at_unix_ms"])
        self.assertEqual(missing["hosts"], {})
        self.assertIsNone(missing["status"][0]["synced_at"])
        (self.remote / "sessions").mkdir(parents=True)
        self.assertEqual(self.report(force=True)["combined"]["totals"]["total_tokens"], 0)

    def test_legacy_files_without_ids_do_not_collide_across_hosts(self):
        for home in (self.local, self.remote):
            self.log(home, None, 20, filename="legacy.jsonl")
        self.assertEqual(self.report()["combined"]["totals"]["total_tokens"], 40)
        identifier = str(uuid4())
        self.assertEqual(sessions.session_identity(None, "rollout-" + identifier), identifier)

    @patch.object(ssh_usage, "_powershell_hosts", set())
    def test_windows_store_alias_falls_back_once_then_reuses_powershell(self):
        self.transport.side_effect = [subprocess.CompletedProcess([], code, output) for code, output in
                                      [(1, b""), (0, b"Windows_NT\r\n"), (0, b"{}"), (0, b"{}")]]
        self.report()
        self.report(force=True)
        commands = [call.args[0][-1] for call in self.transport.call_args_list]
        self.assertEqual(commands, ["python3 " + ssh_usage.PYTHON_ARGS, "echo $env:OS",
                                    ssh_usage.POWERSHELL_WORKER, ssh_usage.POWERSHELL_WORKER])

    def test_validate_hosts_before_running_ssh(self):
        self.assertEqual(hosts.host_list(["user@10.0.0.1", "dev-box", "dev-box"]), ("user@10.0.0.1", "dev-box"))
        for target in ["-p22", "host other", "foo;date", "host\n", "*", ""]:
            with self.subTest(target=target), self.assertRaises(ValueError):
                self.collector.collect(self.local, [target], 10, cached_session_file)
        self.transport.assert_not_called()
