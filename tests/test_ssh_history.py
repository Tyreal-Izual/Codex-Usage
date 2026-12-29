from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from native_backend import NativeBackend
from usage_history import UsageHistory


class SSHHistoryTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.devices = ["lab", "pc"]
        for device in ("mac", *self.devices):
            (self.root/device/"sessions").mkdir(parents=True)
            (self.root/device/"projects").mkdir()
        self.start = (datetime.now()-timedelta(days=2)).replace(hour=12, minute=0, second=0, microsecond=0)
        self.first = self.start.date().isoformat()
        self.backend = NativeBackend(sources=frozenset({"codex","claude"}), cache_dir=self.root)
        self.addCleanup(self.backend.close)
        self.backend.history = UsageHistory(self.root/"mac", self.root/"mac", self.root)
        self.configure(self.devices)
        self.payloads = []
        self.responses = []
        self.failed = set()
        worker = patch("ssh_history.run_worker", side_effect=self.transport)
        worker.start()
        self.addCleanup(worker.stop)

    def configure(self, hosts):
        self.backend.handle(dict(action="configure", ssh_hosts=hosts, sources=["codex","claude"]))

    def transport(self, host, payload, missing):
        self.assertIn(host, self.devices)
        self.payloads.append((host, json.loads(payload.splitlines()[1])))
        if host in self.failed:
            raise subprocess.TimeoutExpired("ssh", 6)
        home = str(self.root/host)
        result = subprocess.run([sys.executable, "-IB", "-c", "import sys,json;exec(json.loads(sys.stdin.readline()))"],
                                input=payload, env=dict(os.environ,CODEX_HOME=home,CLAUDE_CONFIG_DIR=home),
                                capture_output=True, check=True, timeout=12)
        self.responses.append(result.stdout)
        return result.stdout

    def row(self, second, kind, **body):
        stamp=(self.start+timedelta(seconds=second)).astimezone(timezone.utc).isoformat()
        return json.dumps(dict(timestamp=stamp,type=kind,**body))+"\n"

    def codex(self, host, key, tokens, seconds):
        file=self.root/host/"sessions"/(key+".jsonl")
        file.write_text(self.row(0,"session_meta",payload=dict(id=key,cwd="/private/project"))+
                        self.row(1,"turn_context",payload=dict(model="gpt-6.1-sol", service_tier="fast"))+
                        self.row(2,"event_msg",payload=dict(type="task_started"))+
                        self.row(seconds+2,"token_usage_record",payload=dict(response_id=key,
                                 usage=dict(input_tokens=100,output_tokens=tokens))))

    def report(self, scope=None, force=False, cached=False):
        task = dict(action="report",report="mac-history",first=self.first,force=force,cached=cached)
        if scope is not None:
            task["scope"] = scope
        return self.backend.handle(task)

    def test_interrupted_ssh_claude_message_and_later_completion(self):
        path = self.root/"lab/projects/message.jsonl"
        path.write_text(self.row(1, "api-request", entrypoint="claude-desktop") +
                        self.row(2, "assistant", message=dict(id="msg", model="claude-opus-5",
                                                               usage=dict(output_tokens=8))))
        item, = self.report()["rows"]
        self.assertEqual((item["requests"], item["output"], item["unfinished"]), (0, 0, 1))
        with path.open("a") as f:
            f.write(self.row(3, "assistant", message=dict(id="msg", model="claude-opus-5",
                              stop_reason="end_turn", usage=dict(output_tokens=24))))
        item, = self.report(force=True)["rows"]
        self.assertEqual((item["requests"], item["output"], item["unfinished"]), (1, 24, 0))

    def test_new_models_merge_aliases_after_dedup_across_ssh_and_cache(self):
        for host, key, model in [("mac", "mirror", "k3"), ("lab", "mirror", "moonshotai/kimi-k3"),
                                 ("pc", "another", "kimi-k3")]:
            path = self.root / host / "sessions" / "copy.jsonl"
            path.write_text(self.row(0, "session_meta", payload=dict(id=key)) +
                            self.row(1, "turn_context", payload=dict(model=model)) +
                            self.row(2, "token_usage_record", payload=dict(
                                response_id=key, usage=dict(input_tokens=60, output_tokens=20))))
        for result in (self.report(), self.report(cached=True), self.report(force=True)):
            row, = result["rows"]
            self.assertEqual((row["model"], row["provider"]), ("kimi-k3", "moonshot"))
            self.assertEqual((row["requests"], row["inputs"], row["output"]), (2, 120, 40))
            self.assertGreater(row["cost"], 0)
        self.assertEqual(self.report("ssh:lab")["rows"][0]["requests"], 1)

    def test_all_hosts_by_default_and_independent_scopes(self):
        self.codex("mac","private-duplicate",120,6)
        self.codex("lab","private-duplicate",120,6)
        self.codex("lab","private-new",80,2)
        for host in self.devices:
            (self.root/host/"projects"/"secret.jsonl").write_text(
                self.row(1,"user",entrypoint="claude-desktop",message=dict(content="do not ship"))+
                self.row(3,"assistant",message=dict(id="same",model="claude-opus-5",stop_reason="end_turn",
                         usage={"output_tokens":40})))
        self.backend.history.traffic.record({"codex": [10,50]}, 1)
        combined = self.report()
        self.assertEqual(set(combined["devices"]),set(self.devices))
        self.assertEqual(sum(r["requests"] for r in combined["rows"]),3)
        self.assertEqual(sum(r["output"] for r in combined["rows"]),240)
        self.assertEqual(sum(r["seconds"] for r in combined["rows"]),10)
        self.assertEqual(sum(r["timedOutput"] for r in combined["rows"]),240)
        self.assertEqual({r["source"] for r in combined["rows"]},{"desktop","codex"})
        self.assertTrue(combined["traffic"])
        single = self.report("ssh:lab")
        self.assertEqual(sum(r["output"] for r in single["rows"]),240)
        self.assertEqual(single["traffic"],{})
        self.assertEqual(sum(r["output"] for r in self.report("ssh:pc")["rows"]),40)
        self.assertEqual(sum(r["output"] for r in self.report("local")["rows"]),120)
        self.assertEqual(self.report("all")["rows"],combined["rows"])
        self.assertEqual(len(self.payloads),2)
        self.assertEqual(self.report("all",cached=True)["rows"],combined["rows"])
        self.assertEqual(self.report("ssh:lab",cached=True)["traffic"],{})
        self.assertNotEqual(self.report("local",cached=True)["rows"],combined["rows"])
        import base64, zlib
        for wire in self.responses:
            raw=zlib.decompress(base64.b64decode(wire))
            for needle in (b'private-',b'/private/project',b'secret.jsonl',b'do not ship'):
                self.assertNotIn(needle,raw)
        self.assertNotIn("private-",json.dumps(combined))
        for cache in self.root.glob("usage-history*.json"):
            self.assertNotIn("private-",cache.read_text())
            self.assertNotIn("responses",cache.read_text())

    def test_selection_respects_configuration_and_local_only_never_connects(self):
        self.codex("lab","r1",200,10)
        self.report("local",force=True)
        with self.assertRaises(ValueError):
            self.report("ssh:outside")
        self.assertFalse(self.payloads)
        self.assertEqual(self.report("ssh:lab")["rows"][0]["output"],200)
        self.assertEqual([host for host,_ in self.payloads],["lab"])
        self.configure(["pc"])
        with self.assertRaises(ValueError):
            self.report("ssh:lab")
        self.assertEqual(self.report()["rows"],[])

    def test_always_missing_host_preserves_local_history_after_cleanup_and_restart(self):
        self.failed.add("pc")
        def write(name, count, offset):
            path = self.root / "mac/sessions" / (name + ".jsonl")
            path.write_text("".join(self.row(offset+i, "token_usage_record",
                payload=dict(response_id=f"{name}-{i}", usage=dict(input_tokens=50, output_tokens=10)))
                for i in range(count)))
            return path

        old = write("old", 50, 0)
        write("recent", 10, 86400)
        def counts(result):
            return sum(r["requests"] for r in result["rows"])

        initial = self.report(force=True)
        self.assertEqual(initial["devices"]["pc"]["state"], "missing")
        old.rename(old.with_suffix(".retired"))
        after = self.report(force=True)
        cached = self.report(cached=True)
        self.backend.history = UsageHistory(self.root/"mac", self.root/"mac", self.root)
        restarted = self.report(force=True)
        self.failed.clear()
        recovered = self.report(force=True)
        self.assertEqual([counts(r) for r in (initial, after, cached, restarted, recovered)], [60]*5)
        self.assertEqual(after["retainedDays"], [self.first])
        self.assertEqual(recovered["devices"]["pc"]["state"], "online")
        self.assertEqual(counts(self.report("local", force=True)), 10)
        self.assertEqual(counts(self.report("all", force=True)), 60)

    def test_partial_scan_with_fewer_live_requests_keeps_the_saved_snapshot(self):
        self.failed.add("pc")
        self.codex("mac", "past", 90, 20)
        today = (datetime.now().replace(hour=0, minute=0, second=0, microsecond=0) - self.start)
        self.codex("mac", "today", 30, int(today.total_seconds()))
        initial = self.report(force=True)
        self.assertEqual(len(initial["rows"]), 2)
        (self.root/"mac/sessions/today.jsonl").unlink()
        # Today's live rows can change, but an incomplete scan must not
        # write the smaller report over a stronger saved snapshot.
        self.assertEqual(self.report(force=True)["rows"], initial["rows"][:1])
        self.assertEqual(self.report(cached=True)["rows"], initial["rows"])

    def test_offline_stale_reconnect_and_incremental_files(self):
        self.failed.add("pc")
        self.codex("lab","r1",100,1)
        first = self.report()
        self.assertEqual(first["devices"]["pc"]["state"],"missing")
        self.assertEqual(first["rows"][0]["output"],100)
        self.assertEqual(self.report(cached=True)["devices"]["pc"]["state"], "missing")
        self.failed.add("lab")
        stale = self.report(force=True)
        self.assertEqual(stale["devices"]["lab"]["state"],"cached")
        self.assertEqual(stale["rows"],first["rows"])
        self.failed.clear()
        self.codex("lab","r2",33,2)
        self.codex("pc","r2",33,2)
        updated = self.report(force=True)
        self.assertEqual(updated["rows"][0]["output"],133)
        known = [v["known"] for h,v in self.payloads if h=="lab"][-1]
        self.assertEqual(len(known),1)
        self.assertTrue(all(info["state"]=="online" for info in updated["devices"].values()))

    def test_partial_snapshot_does_not_lose_new_days_or_downgrade_cached_coverage(self):
        self.failed.add("pc")
        self.codex("mac", "a", 90, 20)
        self.codex("mac", "b", 30, 28)
        self.report(force=True)
        (self.root/"mac/sessions/a.jsonl").unlink()
        self.codex("mac", "next-day", 60, 86401)
        mixed = self.report(force=True)
        self.assertEqual([r["output"] for r in mixed["rows"]], [120, 60])
        self.assertEqual(mixed["retainedDays"], [self.first])
        self.assertEqual(self.report(cached=True)["rows"], mixed["rows"])
        with self.assertRaises(ValueError):
            self.backend.handle(dict(action="report",report="mac-history",first=self.first,force=True,rebuild=True))
        # Another missing host cannot replace the stronger on-disk snapshot.
        self.failed.add("lab")
        self.backend.history = UsageHistory(self.root/"mac", self.root/"mac", self.root)
        after = self.report(force=True)
        self.assertEqual(after["rows"], mixed["rows"])
        self.assertNotIn("lab", self.report(cached=True)["devices"])
        self.failed.clear()
        self.assertEqual(self.report(force=True)["rows"], mixed["rows"])

    def test_invalid_delta_does_not_replace_last_good_data(self):
        self.codex("lab","r1",120,1)
        first=self.report("ssh:lab")
        with patch("ssh_history.run_worker", return_value=b"invalid"):
            result=self.report("ssh:lab",force=True)
        self.assertEqual(result["rows"],first["rows"])
        self.assertEqual(result["devices"]["lab"]["state"],"cached")

    def test_offline_host_not_contacted_and_remote_only_never_reads_mac(self):
        with patch.object(self.backend.live,"offline_hosts",return_value={"lab"}), \
             patch.object(self.backend.history,"scan",side_effect=AssertionError):
            result=self.report("ssh:lab")
            self.assertEqual(result["devices"]["lab"]["state"],"missing")
            self.assertEqual(result["rows"],[])
            self.assertFalse(self.payloads)
