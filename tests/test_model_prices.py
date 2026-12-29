"""Isolated pricing, offline fallback and same-day repricing tests."""
import copy
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from local_prices import BUNDLED, DAY, MAX_BYTES, PriceStore, PriceTable, api_estimate, instant
from native_backend import NativeBackend


class ModelPricesTests(unittest.TestCase):
    def test_decorated_model_names_keep_the_same_price_and_tier(self):
        for base, variants in {
            "claude-opus-5-6": ["claude-opus-5-6[1m]", "anthropic/claude-opus-5.6",
                "global.anthropic.claude-opus-5-6", "claude-opus-5-6-thinking-high", "claude-opus-5-6@default"],
            "claude-sonnet-4-5": ["us.anthropic.claude-sonnet-4-5-20250929-v1:0", "anthropic/claude-sonnet-4.5"],
            "claude-3-7-sonnet": ["anthropic/claude-3.7-sonnet:thinking"],
            "claude-sonnet-4-6": ["duo-chat-sonnet-4-6"],
            "gpt-5.2": ["openai/gpt-5.2:nitro:exacto"],
        }.items():
            for variant in variants:
                with self.subTest(variant=variant):
                    expected = api_estimate(base, 2000, 600, 400)
                    self.assertIsNotNone(expected)
                    self.assertEqual(api_estimate(variant, 2000, 600, 400), expected)
        self.assertEqual(api_estimate("claude-opus-5.6[1m]", 2000, 600, 400, tier="fast"),
                         api_estimate("claude-opus-5-6", 2000, 600, 400, tier="fast"))
        for unknown in ["claude-opus-5-9", "claude-opus-5.9[1m]", "claude-opus-5-6-unsafe",
                        "gpt-5.5-ultrafast", "claude-sonnet-5-6-fast"]:
            self.assertIsNone(api_estimate(unknown, 2000, 600, 400))

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.store = PriceStore(self.root)
        self.next = copy.deepcopy(BUNDLED.data)
        self.next["version"] += 1

    def test_standard_fast_and_ultrafast_do_not_share_rates(self):
        prices = [api_estimate("gpt-6.1-sol", 0, 0, 1000000, tier=name) for name in
                  ("standard", "priority", "Fast", "high_speed", "ultrafast", "Super-Fast")]
        self.assertEqual(prices, [10, 20, 20, 20, 60, 60])
        self.assertEqual(api_estimate("openai/gpt-6.1-sol-ultrafast", 0, 0, 1000000), 60)
        self.assertEqual(api_estimate("gpt-5.4-2026-03-05", 0, 0, 1000000, tier="priority"), 30)
        self.assertIsNone(api_estimate("gpt-6.3-astra", 100, 40, 50, tier="superfast"))
        self.assertIsNone(api_estimate("new-model", 100, 20, 4, tier="fast"))

    def test_period_end_is_exclusive_and_long_context_is_strict(self):
        end = instant("2027-03-01T08:00Z")
        for timestamp, low, high in [(end - 1, 120, 180), (end, 240, 360)]:
            for n, expected in [(272000, low), (272001, high)]:
                rate = BUNDLED.rates("gpt-6.2-astra", "ultrafast", n, timestamp)
                self.assertEqual(rate["output"], expected)
        self.assertEqual(api_estimate("gpt-5.6-terra", 0, 0, 1000000, stamp=instant("2026-07-29")), 15)
        self.assertEqual(api_estimate("gpt-5.6-terra", 0, 0, 1000000, stamp=instant("2026-07-30")), 12)

    def test_free_auto_review_requires_chatgpt_guardian_and_preserves_usage(self):
        from activity_reader import Session
        from local_activity import summarize

        start = instant("2026-10-06")
        meta = dict(thread_source="guardian_review", model_provider="openai", creator_account_id="fixture")

        def read(stamp, model="codex-auto-review", **overrides):
            session = Session(self.root / "review.jsonl", "codex", stamp - 10)
            session.codex(dict(type="session_meta", payload={**meta, **overrides}), stamp - 2)
            session.codex(dict(type="turn_context", payload=dict(model=model)), stamp - 1)
            for tier in ("standard", "priority"):
                session.codex(dict(type="token_usage_record", payload=dict(response_id=tier, service_tier=tier,
                    usage=dict(input_tokens=100, cached_input_tokens=40, output_tokens=10))), stamp)
            return summarize([session], stamp - 10)[0]["codex"]

        row = read(start)
        self.assertEqual((row["requests"], row["inputs"], row["output"]), (2, 200, 20))
        self.assertEqual((row["unknown"], row["cost"]), (0, 0))
        self.assertEqual(read(start - 1)["unknown"], 2)
        self.assertEqual(read(start, creator_account_id=None)["unknown"], 2)
        self.assertEqual(read(start, model_provider="custom")["unknown"], 2)
        self.assertEqual(read(start, thread_source="user")["unknown"], 2)
        self.assertGreater(read(start, model="gpt-6.1-sol")["cost"], 0)

    def test_daily_deadline_persists_and_manual_refresh_overrides_it(self):
        with patch("local_prices.download", return_value=self.next) as fetch, patch("local_prices.time.time") as clock:
            clock.return_value = 1800000000
            self.assertTrue(self.store.report()["bundled"])
            fetch.assert_not_called()
            self.assertEqual(self.store.report(refresh=True)["version"], self.next["version"])
            clock.return_value += DAY - 1
            restored = PriceStore(self.root)
            self.assertFalse(restored.report(refresh=True)["bundled"])
            self.assertEqual(fetch.call_count, 1)
            clock.return_value += 1
            restored.report(refresh=True)
            self.assertEqual(fetch.call_count, 2)
            restored.report(force=True)
            self.assertEqual(fetch.call_count, 3)

    def test_fallback_mirror_and_stale_or_malformed_updates(self):
        with patch("local_prices.download", side_effect=[OSError("offline"), self.next]):
            good = self.store.report(force=True)
        self.assertFalse(good["failed"])
        broken = copy.deepcopy(self.next)
        broken["version"] += 1
        broken["models"][0]["fast"]["prices"]["input"] = -1
        with patch("local_prices.download", side_effect=[broken, BUNDLED.data]):
            failed = self.store.report(force=True)
        self.assertTrue(failed["failed"])
        self.assertEqual(failed["version"], good["version"])
        self.assertEqual(failed["checked"], good["checked"])
        self.assertEqual(PriceStore(self.root).table.version, good["version"])
        self.store.path.write_bytes(b"corrupt")
        self.assertIs(PriceStore(self.root).table, BUNDLED)

    def test_invalid_schema_currency_duplicate_rates_and_missing_tiers(self):
        for field, value in (("schema", 3), ("currency","EUR"), ("version",False), ("unit","tokens")):
            with self.assertRaises(ValueError):
                PriceTable(dict(self.next, **{field:value}))
        with self.assertRaises(ValueError):
            PriceTable(dict(self.next,models=self.next["models"]*2))
        for price in [True, -1, float("inf"), float("nan"), 0.0000001]:
            self.next["models"][0]["prices"]["input"] = price
            with self.assertRaises(ValueError):
                PriceTable(self.next)
        incomplete = copy.deepcopy(BUNDLED.data)
        incomplete["version"] += 1
        del incomplete["models"][0]["fast"]
        with patch("local_prices.download", return_value=incomplete):
            self.assertTrue(self.store.report(refresh=True)["failed"])
            self.assertIs(self.store.table, BUNDLED)

    def test_download_limits_and_failed_writes_keep_working_table(self):
        with patch("local_prices.build_opener") as opener:
            opener.return_value.open.return_value.__enter__.return_value.read.return_value = b"x" * (MAX_BYTES + 1)
            self.assertTrue(self.store.report(force=True)["failed"])
        with patch("local_prices.download", return_value=self.next), patch("local_prices.atomic_write_json", side_effect=OSError()):
            self.assertTrue(self.store.report(force=True)["failed"])
            self.assertIs(self.store.table, BUNDLED)

    def test_request_tier_overrides_session_and_updates_reprice_existing_records(self):
        from tests.test_local_activity import ActivityTests
        fixture = ActivityTests()
        fixture.setUp()
        self.addCleanup(fixture.doCleanups)
        fixture.path.write_text(fixture.start() +
            fixture.row(2, "turn_context", dict(model="gpt-6.1-sol", service_tier="priority")) +
            fixture.usage(5, "fast", 1000) +
            fixture.row(6, "token_usage_record", dict(response_id="ultra",service_tier="ultrafast",usage=dict(output_tokens=1000))) +
            fixture.row(7, "token_usage_record", dict(response_id="std",service_tier="standard",usage=dict(output_tokens=1000))))
        helper = NativeBackend(sources=frozenset({"codex"}), cache_dir=self.root)
        self.addCleanup(helper.close)
        helper.activity = fixture.reader
        def read():
            with patch("local_activity.time.time", return_value=fixture.base+8):
                return helper.handle(dict(action="report",report="mac-live",codex=True))["sources"]["codex"]
        first = read()
        self.assertEqual(first["requests"], 3)
        self.assertEqual(first["modes"]["ultrafast"]["cost"], 0.06)
        self.assertEqual(first["modes"]["standard"]["cost"], 0.01)
        self.assertAlmostEqual(first["modes"]["fast"]["cost"], (80*4+20*0.2+1000*20)/1e6)
        row = next(m for m in self.next["models"] if m["id"] == "gpt-6.1-sol")
        row["ultrafast"]["prices"]["output"] = 80
        with patch("local_prices.download",return_value=self.next):
            helper.handle(dict(action="report",report="mac-prices",force=True))
        second = read()
        self.assertEqual(second["requests"], 3)
        self.assertAlmostEqual(second["cost"]-first["cost"], 0.02)
