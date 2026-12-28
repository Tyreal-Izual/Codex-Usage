"""Synthetic records only. The upstream catalogue and all mirrors are local fixtures."""
import copy
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import tempfile
import unittest

from activity_reader import Response, Session
from live_worker import Stream
from local_activity import LocalActivity, unique_responses
from local_prices import BUNDLED, PriceStore, PriceTable, api_estimate, instant, price_mode
from quota_usage import QuotaUsage
from report_preview import PreviewWindow
from ssh_live import Snapshot
from usage_history import UsageHistory, preserve_days


class CatalogueTests(unittest.TestCase):
    def test_all_canonical_models_aliases_and_reference_cases(self):
        upstream = json.loads(Path(__file__).with_name("model-prices.json").read_text(encoding="utf-8"))
        self.assertEqual(len(BUNDLED.ids), 214)
        self.assertEqual(len(upstream["providers"]), 13)
        for entry in upstream["models"]:
            for key in [entry["id"], *entry.get("aliases", [])]:
                with self.subTest(key=key):
                    self.assertEqual(BUNDLED.identity(key), (entry["provider"], entry["id"]))
                    self.assertEqual(price_mode(key, ""), "standard")
                    value = api_estimate(key, 100, 5, 10)
                    self.assertIsNotNone(value)
                    self.assertEqual(value == 0, entry.get("free", False))
        self.assertEqual(len(upstream["tests"]), 166)
        for case in upstream["tests"]:
            with self.subTest(case=case):
                key = case["model"]
                value = api_estimate(key, 1000, 200, 100, provider=case.get("provider", ""))
                result = "unknown" if value is None else "free"
                if value:
                    mode = price_mode(key, "")
                    result = BUNDLED.identity(key)[1] + ("" if mode == "standard" else " " + mode)
                self.assertEqual(result, case["expect"])

    def test_deepseek_utc_boundaries_holidays_and_historical_prices(self):
        for stamp, rate in [
            ("2026-12-21T00:59Z", 1.98), ("2026-12-21T01:00Z", 3.96),
            ("2026-12-21T04:00Z", 1.98), ("2026-12-21T06:00Z", 3.96),
            ("2026-12-21T10:00Z", 1.98), ("2026-12-26T01:00Z", 1.98),
            ("2026-10-01T01:00Z", 1.98), ("2026-06-10T01:00Z", 0.87),
        ]:
            with self.subTest(stamp=stamp):
                self.assertEqual(api_estimate("deepseek-v4-pro", 0, 0, 10**6, stamp=instant(stamp)), rate)
        self.assertAlmostEqual(api_estimate("deepseek-v4-pro", 10**6, 500000, 0,
                                          stamp=instant("2026-12-21T04:00Z")), 0.341)
        self.assertIsNone(api_estimate("deepseek-v4-pro", 1, 0, 5, tier="fast"))
        self.assertIsNone(api_estimate("kimi-k3-2", 1, 0, 5))

    def test_bad_schedules_and_duplicate_aliases_are_rejected(self):
        for key, value in (("peakUtc", ["06:00-01:00"]), ("peakUtc", ["24:60-25:00"]),
                           ("peakUtc", ["01:00-03:00", "02:00-04:00"]), ("peakWeekdays", []),
                           ("peakWeekdays", [0]), ("offPeakDates", ["2026-02-30"]),
                           ("prices", {"input": -1, "output": 1})):
            with self.subTest(key=key):
                data = copy.deepcopy(BUNDLED.data)
                next(m for m in data["models"] if m["id"] == "deepseek-v4-pro")["offPeak"][key] = value
                with self.assertRaises(ValueError):
                    PriceTable(data)
        for extra in ({"aliases": ["kimi-k3"]}, {"free": True}, {"aliases": ["bad\nalias"]}):
            data = copy.deepcopy(BUNDLED.data)
            data["models"][0].update(extra)
            with self.assertRaises(ValueError):
                PriceTable(data)

    def test_old_subset_cache_cannot_shadow_full_catalogue(self):
        with tempfile.TemporaryDirectory() as folder:
            subset = dict(BUNDLED.data, models=[m for m in BUNDLED.data["models"]
                                                if m["provider"] in ("openai", "anthropic")])
            self.assertEqual(len(subset["models"]), 77)
            (Path(folder) / "model-prices-v2.json").write_text(
                json.dumps(dict(table=subset, checked=100, attempted=100)))
            restored = PriceStore(Path(folder))
            self.assertEqual(len(restored.table.ids), 214)
            self.assertFalse(restored.failed)
            self.assertEqual(restored.attempted, 0)


class MultiModelAccountingTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.first = datetime.now().replace(hour=12, minute=0, second=0, microsecond=0) - timedelta(days=2)
        self.now = self.first.timestamp() + 700
        self.day = self.first.date().isoformat()
        self.path = self.root / "sessions" / "codex.jsonl"
        self.path.parent.mkdir()
        self.claude = self.root / "projects" / "claude.jsonl"
        self.claude.parent.mkdir()
        self.live = LocalActivity(self.root, self.root)
        self.history = UsageHistory(self.root, self.root, self.root)
        self.enabled = frozenset(("codex", "claude"))

    def event(self, seconds, kind, **fields):
        stamp = (self.first + timedelta(seconds=seconds)).astimezone(timezone.utc).isoformat()
        return json.dumps(dict(type=kind, timestamp=stamp, **fields)) + "\n"

    def request(self, key, model, seconds):
        return self.event(seconds, "token_usage_record", payload=dict(
            response_id=key, model=model, usage=dict(input_tokens=100, cached_input_tokens=20,
                                                    output_tokens=40, reasoning_output_tokens=10)))

    def test_every_model_once_across_local_archive_ssh_and_repeated_scans(self):
        events = [self.event(0, "session_meta", payload={"id": "abc"})]
        for index, model in enumerate(sorted(BUNDLED.ids)):
            events.append(self.request(str(index), model, index + 1))
        self.path.write_text("".join(events))
        archive = self.root / "archived_sessions" / "copy.jsonl"
        archive.parent.mkdir()
        archive.write_bytes(self.path.read_bytes())
        stream = Stream(self.root, self.root, "lab")
        frame = stream.read(self.enabled, self.first.timestamp())
        snap = Snapshot().apply("lab", self.enabled, frame, self.now)
        self.assertTrue(snap.files)
        history = self.history.report(self.enabled, BUNDLED, self.day, force=True)
        self.assertEqual(len(history["rows"]), 214)
        self.assertEqual(self.history.cached(self.enabled, self.day)["rows"], history["rows"])
        for remote in ({"lab": snap}, {"lab": snap}, {}, {"lab": snap}):
            live = self.live.snapshot(self.enabled, now=self.now, remote=remote)
            models = live["models"]
            self.assertEqual(len(models), 214)
            self.assertEqual({m["model"] for m in models}, BUNDLED.ids)
            self.assertEqual(len({m["provider"] for m in models}), 13)
            self.assertEqual(sum(m["cost"] == 0 for m in models), 3)
            for field, expected in [("requests", 214), ("inputs", 21400), ("output", 8560), ("unknown", 0)]:
                self.assertEqual(live["sources"]["codex"][field], expected)
                self.assertEqual(sum(m[field] for m in models), expected)
                self.assertEqual(sum(m[field] for m in history["rows"]), expected)
            self.assertAlmostEqual(sum(m["cost"] for m in history["rows"]), live["sources"]["codex"]["cost"])
            self.assertAlmostEqual(sum(m["cost"] for m in models), live["sources"]["codex"]["cost"])

    def test_stream_copies_aliases_and_equal_counts_do_not_duplicate_or_erase_requests(self):
        def msg(t, key, model, done):
            return self.event(t, "assistant", message=dict(id=key, model=model,
                              stop_reason="end_turn" if done else None, usage=dict(input_tokens=50, output_tokens=10)))
        self.claude.write_text(msg(1, "a", "moonshotai/k3", False))
        partial = self.live.snapshot(self.enabled, now=self.now)
        self.assertEqual(partial["models"][0]["unfinished"], 1)
        self.assertEqual(partial["models"][0]["requests"], 0)
        with self.claude.open("a") as f:
            f.write(msg(2, "a", "kimi-k3", True) + msg(3, "b", "k3", True))
        live = self.live.snapshot(self.enabled, now=self.now+1)
        self.assertEqual(len(live["models"]), 1)
        row, = live["models"]
        self.assertEqual((row["provider"], row["model"], row["requests"], row["output"]),
                         ("moonshot", "kimi-k3", 2, 20))
        self.assertEqual(partial["models"][0]["requests"], 0)
        mirror = self.claude.with_name("desktop.jsonl")
        mirror.write_text(self.event(0, "user", entrypoint="claude-desktop") + msg(2, "a", "k3", True))
        self.path.write_text(self.request("a", "kimi-k3", 4))
        live = self.live.snapshot(self.enabled, now=self.now+7)
        rows = self.history.report(self.enabled, BUNDLED, self.day, force=True)["rows"]
        for data in (live["models"], rows):
            self.assertEqual(sum(r["requests"] for r in data), 3)
            self.assertEqual(sum(r["output"] for r in data), 60)

    def test_runtime_and_cloud_markers_survive_remote_transport_without_route_names(self):
        self.path.write_text(self.event(0, "session_meta", payload=dict(id="abc", model_provider="ollama"))
                             + self.request("one", "qwen3-max", 1)
                             + self.request("two", "gpt-oss:120b-cloud", 2))
        stream = Stream(self.root, self.root, "lab")
        frame = stream.read(self.enabled, self.first.timestamp())
        self.assertNotIn("ollama", json.dumps(frame))
        snap = Snapshot().apply("lab", self.enabled, frame, self.now)
        remote = self.live.snapshot(self.enabled, now=self.now, remote={"lab": snap}, local=False)
        for rows in (remote["models"], self.history.report(self.enabled, BUNDLED, self.day)["rows"]):
            self.assertEqual(sum(r["requests"] for r in rows), 2)
            self.assertEqual(sum(r["cost"] for r in rows), 0)
            self.assertEqual({r["model"] for r in rows if r["unknown"]}, {"gpt-oss:120b-cloud"})

    def test_interleaved_stream_final_keeps_its_own_model(self):
        self.claude.write_text(
            self.event(1, "assistant", message=dict(id="a", model="glm-5.3", usage=dict(output_tokens=2)))
            + self.event(2, "assistant", message=dict(id="b", model="k3", stop_reason="end_turn",
                                                      usage=dict(output_tokens=50)))
            + self.event(3, "assistant", message=dict(id="a", stop_reason="end_turn", usage=dict(output_tokens=20))))
        rows = self.live.snapshot(self.enabled, now=self.now)["models"]
        self.assertEqual({r["model"]: (r["requests"], r["output"]) for r in rows},
                         {"glm-5.3": (1, 20), "kimi-k3": (1, 50)})

    def test_unrelated_sources_never_share_a_deduplication_or_retention_key(self):
        sessions = []
        for source in ("codex", "claude", "desktop", "opencode", "gemini"):
            s = Session(self.path, source, 0)
            s.responses["same"] = Response(1, 2, 10, 20, "k3", "")
            sessions.append(s)
        self.assertEqual(len(unique_responses(sessions)), 4)
        def row(source, n):
            return dict(day=self.day, requests=n, source=source, model="k3")
        kept, _ = preserve_days([row("opencode", 1), row("desktop", 2)],
                                [row("claude", 3)], "2099-01-01", self.day)
        self.assertEqual(sum(v["requests"] for v in kept), 4)

    def test_third_party_usage_is_reportable_but_excluded_from_subscription_spend(self):
        self.path.write_text(self.request("a", "deepseek-v4-pro", 680) + self.request("b", "gpt-5.4", 681))
        windows = [dict(source="codex", seconds=18000, reset=self.now+9000, at=self.now-1, used=10, plan="pro")]
        data = QuotaUsage(self.root, self.root).report(windows, {"codex"}, BUNDLED, self.now, preview=True)
        self.assertEqual(data["codex-18000"]["requests"], 1)
        self.assertEqual(data["codex-18000"]["mix"], [{"model": "gpt-5.4", "share": 1}])
        preview = PreviewWindow("test", {"models", "cost"})
        preview.details.tick(self.now, BUNDLED)
        preview._add(Session(self.path, "codex", 0), Response(1, 2, 70, 20, "deepseek-v4-pro", ""))
        details = preview.details.report()
        self.assertEqual(details["models"][0]["id"], "deepseek-v4-pro")
        self.assertEqual(details["cost"]["unpricedRequests"], 0)
        self.assertGreater(details["cost"]["deltaMicroUsd"], 0)
        self.assertEqual(details["models"][0]["deltaMicroUsd"], details["cost"]["deltaMicroUsd"])
