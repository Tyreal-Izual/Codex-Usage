from datetime import date, datetime, timedelta, timezone
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from local_activity import ProcessTraffic
from local_prices import BUNDLED, api_estimate
from native_backend import NativeBackend
from usage_history import TrafficDays, UsageHistory


class HistoryTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.start = datetime.combine(date.today() - timedelta(days=3), datetime.min.time())
        self.first = self.start.date().isoformat()
        self.session = self.root/"sessions/private.jsonl"
        self.session.parent.mkdir()
        self.claude = self.root/"projects"
        self.claude.mkdir()
        self.sources = {"codex", "claude"}
        self.history = UsageHistory(self.root, self.root, self.root)

    def row(self, t, kind, **other):
        stamp = (self.start+timedelta(seconds=t)).astimezone(timezone.utc).isoformat()
        return json.dumps(dict(timestamp=stamp, type=kind, **other), separators=(",", ":")) + "\n"

    def report(self):
        return self.history.report(self.sources, BUNDLED, self.first, force=True)

    def test_closed_day_survives_cleanup_restart_and_restoration(self):
        self.session.write_text(self.context()+self.usage("r", 30))
        self.report()
        saved = self.session.with_suffix(".retired")
        self.session.rename(saved)
        self.history = UsageHistory(self.root, self.root, self.root)
        result = self.report()
        self.assertEqual(result["rows"][0]["output"], 75)
        self.assertEqual(result["retainedDays"], [self.first])
        self.assertEqual(self.history.cached(self.sources, self.first)["rows"], result["rows"])
        self.assertFalse(self.history.report({"claude"}, BUNDLED, self.first, force=True)["rows"])
        self.assertEqual(self.report()["rows"][0]["output"], 75)
        saved.rename(self.session)
        self.assertEqual(self.report()["retainedDays"], [])
        self.assertEqual(self.report()["rows"][0]["output"], 75)
        self.session.rename(saved)
        self.assertFalse(self.history.report(self.sources, BUNDLED, self.first, force=True, rebuild=True)["rows"])
        self.assertFalse(self.report()["rows"])

    def context(self):
        return (self.row(1, "session_meta", payload=dict(id="private-session-id",cwd="/confidential/path")) +
                self.row(2, "turn_context", payload=dict(model="gpt-6.1-sol", service_tier="fast")))

    def usage(self, key, t, out=75):
        return self.row(t, "token_usage_record", payload=dict(response_id=key,
            usage=dict(input_tokens=500, cached_input_tokens=440, output_tokens=out)))

    def test_daily_dedup_end_date_timing_price_and_partial_line(self):
        data = self.context() + self.row(86398, "response_item",
            payload=dict(type="custom_tool_call_output",output="confidential"*1000)) + self.usage("private-id",86401)
        self.session.write_text(data)
        archive = self.root/"archived_sessions/copy.jsonl"
        archive.parent.mkdir()
        archive.write_text(data)
        day, = self.report()["rows"]
        self.assertEqual(day["day"],(self.start.date()+timedelta(days=1)).isoformat())
        self.assertEqual((day["requests"],day["output"],day["inputs"]),(1,75,500))
        self.assertEqual((day["timedOutput"],day["seconds"]),(75,3))
        self.assertAlmostEqual(day["cost"],api_estimate("gpt-6.1-sol",500,440,75,tier="fast"))
        patch_line = self.usage("extra",86407,200)
        with self.session.open("a") as f:
            f.write(patch_line[:26])
        self.assertEqual(self.report()["rows"],[day])
        with self.session.open("a") as f:
            f.write(patch_line[26:])
        self.assertEqual(self.report()["rows"][0]["output"],275)
        self.session.unlink()
        self.assertEqual(self.report()["rows"][0]["output"], 275)
        rebuilt = self.history.report(self.sources, BUNDLED, self.first, force=True, rebuild=True)
        self.assertEqual(rebuilt["rows"], [day])

    def test_claude_only_final_unique_and_separate_desktop(self):
        for entry, key in [("claude-desktop", "desktop"),("cli", "claude")]:
            msg=dict(id=key,model="missing-model",usage=dict(cache_read_input_tokens=40,
                     cache_creation_input_tokens=25, input_tokens=15, output_tokens=13))
            path=self.claude/(key+".jsonl")
            path.write_text(self.row(10,"user",message=dict(content="private question"),entrypoint=entry) +
                            self.row(11,"assistant",message=msg) +
                            self.row(12,"assistant",message=dict(msg,stop_reason="end_turn")) +
                            self.row(14,"assistant",message=dict(msg,id="incomplete")))
        rows=self.report()["rows"]
        self.assertEqual({r["source"] for r in rows},{"desktop","claude"})
        for row in rows:
            self.assertEqual((row["requests"],row["unknown"],row["inputs"],row["output"]),(1,1,80,13))
        # The two clients copied the same unfinished message id.
        self.assertEqual(sum(r["unfinished"] for r in rows), 1)
        self.sources={"codex"}
        self.assertEqual(self.report()["rows"],[])

    def test_cache_contains_only_aggregates_and_matches_configuration(self):
        self.session.write_text(self.context()+self.usage("private-id",123))
        expected=self.report()
        other=UsageHistory(self.root,self.root,self.root)
        saved=other.cached(self.sources,self.first)
        self.assertEqual(saved["rows"],expected["rows"])
        self.assertTrue(saved["cached"])
        for needle in ["private-id","private-session-id","confidential","private.jsonl",str(self.root)]:
            self.assertNotIn(needle,other.path.read_text())
        self.assertEqual(other.cached({"claude"},self.first),{})
        self.assertEqual(UsageHistory(self.root/"other",self.root,self.root).cached(self.sources,self.first),{})
        other.path.write_text("bad cache")
        self.assertEqual(other.cached(self.sources,self.first),{})
        self.assertEqual(other.report(self.sources,BUNDLED,self.first)["rows"],expected["rows"])

    def test_traffic_deltas_restart_reset_gap_and_source_filter(self):
        traffic=ProcessTraffic()
        traffic.on_sample=self.history.traffic.record
        def sample(t, n):
            traffic.update(f",bytes_in,bytes_out,\nCodex.21,{n},{2*n},\nClaude.6,{n},0,\n", t,self.sources)
        sample(1,100)
        self.assertFalse(self.history.traffic.snapshot(self.sources))
        sample(3,160)
        sample(5,4)
        sample(19,900)
        sample(21,910)
        self.history.traffic.flush()
        persisted=TrafficDays(self.root)
        key=date.today().isoformat()
        self.assertEqual(persisted.snapshot({"codex"}),{key:{"codex":[70,140]}})
        self.assertEqual(persisted.snapshot({"claude"}),{key:{"claude":[70,0]}})
        self.assertNotIn("Codex.21",persisted.path.read_text())

    def test_history_is_private_and_never_starts_ssh_or_system_sampling(self):
        backend=NativeBackend(sources=frozenset(self.sources),cache_dir=self.root)
        self.addCleanup(backend.close)
        backend.history=self.history
        with patch.object(backend.live,"sample",side_effect=AssertionError), \
             patch.object(backend.traffic,"sample",side_effect=AssertionError):
            req=dict(action="report",report="mac-history",first=self.first)
            self.assertEqual(backend.handle(req)["rows"],[])
            self.assertTrue(backend.handle(dict(req,cached=True))["cached"])
            with self.assertRaises(ValueError):
                backend.handle(dict(req,first="2026-02-30"))
