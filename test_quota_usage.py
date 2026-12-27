from datetime import datetime, timezone
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from local_prices import BUNDLED, api_estimate
from native_backend import NativeBackend
from quota_usage import Ledger, Observation, QuotaUsage, WINDOWS, estimate, report_tag


class QuotaUsageTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.now = datetime.now().timestamp()
        self.reader = QuotaUsage(self.root, self.root)
        self.file = self.root / "sessions" / "session.jsonl"
        self.file.parent.mkdir()
        self.short, self.week = WINDOWS

    def point(self, seconds=18000, source="codex", used=20):
        return dict(source=source, seconds=seconds, reset=self.now+seconds/2,
                    at=self.now-10, used=used, plan="pro")

    def row(self, age, kind, **data):
        stamp = datetime.fromtimestamp(self.now-age, timezone.utc).isoformat()
        return json.dumps(dict(type=kind, timestamp=stamp, **data)) + "\n"

    def response(self, age, key, output=100):
        return self.row(age, "token_usage_record", payload=dict(
            response_id=key, usage=dict(output_tokens=output), service_tier="ultrafast"))

    def read(self):
        return self.reader.report([self.point(), self.point(self.week)], {"codex"}, BUNDLED, now=self.now)

    def test_separate_windows_archive_dedup_incremental_and_synchronized_cutoff(self):
        self.file.write_text(self.row(90000, "turn_context", payload=dict(model="gpt-6.1-sol"))
                             + self.response(86400, "a", 250) + self.response(60, "b"))
        archive = self.root / "archived_sessions" / "copy.jsonl"
        archive.parent.mkdir()
        archive.write_bytes(self.file.read_bytes())
        data = self.read()
        short = data["codex-18000"]
        weekly = data["codex-604800"]
        self.assertEqual(short["requests"], 1)
        self.assertEqual(weekly["requests"], 2)
        amount = api_estimate("gpt-6.1-sol", 0, 0, 100, tier="ultrafast")
        self.assertAlmostEqual(short["cost"], amount)
        self.assertAlmostEqual(short["cap"], amount*5)
        self.assertAlmostEqual(weekly["cost"], amount*3.5)
        with self.file.open("a") as stream:
            stream.write(self.response(2, "c", 50))
        newer = self.read()["codex-18000"]
        self.assertAlmostEqual(newer["cost"], amount*1.5)
        self.assertAlmostEqual(newer["cap"], short["cap"])
        self.assertNotIn("account", newer)
        self.assertNotIn("coverage", newer)

    def test_mixed_account_markers_hide_subscription_estimates_and_stay_private(self):
        for i in range(2):
            (self.file.parent/f"{i}.jsonl").write_text(
                self.row(90, "session_meta", payload=dict(id=str(i), creator_account_id=f"private-{i}")) +
                self.row(80, "turn_context", payload=dict(model="gpt-6.1-sol")) + self.response(60, str(i)))
        data = self.read()
        self.assertTrue(data["codex-18000"]["multipleAccounts"])
        self.assertNotIn("private-", json.dumps(data))
        self.assertNotIn("cost", data["codex-18000"])
        self.assertNotIn("cap", data["codex-604800"])
        preview = self.reader.report([self.point()], {"codex"}, BUNDLED, now=self.now, preview=True)
        self.assertNotIn("observedCost", preview["codex-18000"])
        self.assertNotIn("mix", preview["codex-18000"])

    def test_local_preview_uses_only_canonical_models_and_separates_the_snapshot_cost(self):
        self.file.write_text(self.row(300, "turn_context", payload=dict(model="private-route/gpt-6.1-sol")) +
                             self.response(80, "earlier") + self.response(3, "latest"))
        data = self.reader.report([self.point()], {"codex"}, BUNDLED, now=self.now, preview=True)["codex-18000"]
        self.assertEqual(data["mix"], [{"model":"gpt-6.1-sol", "share":1}])
        self.assertAlmostEqual(data["observedCost"] * 2, data["cost"])
        self.assertEqual(data["priceVersion"], BUNDLED.version)
        self.assertNotIn("private-route", json.dumps(data))
        self.assertNotIn("mix", self.read()["codex-18000"])

    def test_low_resolution_expired_and_unpriced_do_not_fabricate_caps(self):
        ledger = Ledger([(self.now-200, 5)])
        for pct in (0, 1, 100):
            obs = Observation(self.now+600, self.now-3, pct, "pro")
            self.assertNotIn("cap", estimate(ledger, obs, self.short, [], self.now, False))
        obs = Observation(self.now+600, self.now-3, 12, "pro")
        self.assertEqual(estimate(ledger, obs, self.short, [], self.now+600, False), {})
        unpriced = estimate(Ledger([(self.now-200, None)]), obs, self.short, [], self.now, False)
        self.assertEqual(unpriced["unknown"], 1)
        self.assertNotIn("cap", unpriced)
        for pct in (-1, float("nan"), 101, None, True):
            self.assertIsNone(Observation.parse(self.now+300, self.now, pct, "pro", self.short))

    def test_consensus_one_sample_per_period_and_matching_plan(self):
        start = self.now - 9000
        point = Observation(start+self.short, self.now-2, 50, "max")
        prior = [Observation(start-i*self.short, start-i*self.short-60, 50, "max") for i in range(2)]
        other = Observation(start-2*self.short, start-2*self.short-60, 30, "pro")
        ledger = Ledger([(start-2*self.short-70, 500), (start-self.short-70, 50),
                         (start-70, 50), (start+10, 40)])
        result = estimate(ledger, point, self.short, prior + prior + [other], self.now, False)
        self.assertEqual(result["periods"], 3)
        self.assertEqual(result["cap"], 100)
        self.assertEqual(result["account"], 50)
        self.assertEqual(result["coverage"], 0.8)
        self.assertLess(result["low"], result["cap"])
        self.assertGreater(result["high"], result["cap"])

    def test_claude_combines_code_and_desktop_without_partial_or_duplicate_responses(self):
        projects = self.root/"projects"
        projects.mkdir()
        for n, entry in enumerate(("claude-desktop", "cli")):
            message = dict(model="claude-opus-5", id=str(n), stop_reason="end_turn",
                           usage=dict(output_tokens=50, speed="fast"))
            (projects/f"{n}.jsonl").write_text(self.row(55, "assistant", message=message, entrypoint=entry)*2 +
                self.row(20, "assistant", message=dict(model="claude-opus-5", id="partial", usage=dict(output_tokens=50))))
        result = self.reader.report([self.point(source="claude")], {"claude"}, BUNDLED, self.now)
        row = result["claude-18000"]
        self.assertEqual(row["requests"], 2)
        self.assertEqual(row["unfinished"], 1)
        self.assertAlmostEqual(row["cost"], api_estimate("claude-opus-5", 0, 0, 100, tier="fast"))

    def test_quota_report_never_uses_disabled_source_or_ssh(self):
        backend = NativeBackend(sources=frozenset(), cache_dir=self.root)
        self.addCleanup(backend.close)
        req = dict(action="report", report="mac-quota", windows=[self.point()])
        with patch.object(backend.live, "sample", side_effect=AssertionError), \
             patch.object(backend.quotas, "scan", side_effect=AssertionError):
            self.assertEqual(backend.handle(req), {})
            with self.assertRaises(ValueError):
                backend.handle(dict(req, windows=req["windows"]*5))

    def test_quota_tag_is_scoped_and_never_reads_account_data_for_local_previews(self):
        identity = {"tokens": {"account_id": "fixture-1", "access_token": "never-on-the-wire"}}
        (self.root / "auth.json").write_text(json.dumps(identity))
        profile = {"oauthAccount": {"organizationUuid": "ORG-1", "accountUuid": "TEST-2"}}
        (self.root / ".claude.json").write_text(json.dumps(profile))
        self.file.write_text(self.row(90, "session_meta", payload=dict(id="thread", creator_account_id="fixture-1"))
                             + self.row(85, "turn_context", payload=dict(model="gpt-6.1-sol"))
                             + self.response(60, "event"))
        with patch("quota_usage.report_tag", side_effect=AssertionError):
            for kwargs in ({}, {"preview": True}, {"report_install": "a" * 64}):
                result = self.reader.report([self.point()], {"codex"}, BUNDLED, self.now, **kwargs)
                self.assertNotIn("reportTag", result["codex-18000"])
        public = self.reader.report([self.point()], {"codex"}, BUNDLED, self.now,
                                    preview=True, report_install="a" * 64)
        self.assertEqual(public["codex-18000"]["reportTag"], "2fd04eb18e9fa13e")
        self.assertEqual(report_tag("codex", self.root, "b" * 64, set()), "2fd04eb18e9fa13e")
        self.assertEqual(report_tag("claude", self.root, "a" * 64, set()), "dbfd3d155074b4d1")
        self.assertIsNone(report_tag("codex", self.root, "a" * 64, {hash("different")}))
        self.assertIsNone(report_tag("codex", self.root, "bad", set()))
        for secret in ("fixture-1", "never-on-the-wire", "a" * 64):
            self.assertNotIn(secret, json.dumps(public))

    def test_anonymous_tag_separates_installations_and_providers(self):
        tag = report_tag("codex", self.root, "a" * 64, set())
        self.assertRegex(tag, "^[a-f0-9]{16}$")
        self.assertNotEqual(tag, report_tag("codex", self.root, "b" * 64, set()))
        self.assertNotEqual(tag, report_tag("claude", self.root, "a" * 64, set()))
