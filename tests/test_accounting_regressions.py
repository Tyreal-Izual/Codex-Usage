"""v0.3.16 replay, counter correction and sampling regressions. Synthetic files only."""
from datetime import datetime, timedelta
import json
from pathlib import Path
import tempfile
import unittest

from claude_session_usage import scan_file
from claude_usage import local_usage_records
from live_worker import Stream
from local_activity import LocalActivity
from local_prices import BUNDLED, PriceStore
from report_preview import PreviewWindow
from ssh_live import Snapshot
from tests.test_report_preview import event
from usage_history import HistoryCalendar, UsageHistory


class AccountingTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.path = self.root / "projects" / "session.jsonl"
        self.path.parent.mkdir()
        self.path.touch()
        self.day = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0) - timedelta(days=2)
        self.t = self.day.timestamp()
        self.history = UsageHistory(self.root, self.root, self.root)
        self.live = LocalActivity(self.root, self.root)
        self.preview = PreviewWindow("fixture", {"models", "cost", "performance", "sources"})

    def msg(self, t, mid="m", rid="r", output=100):
        return event(self.t + t, "assistant", sessionId="thread", requestId=rid, message=dict(
            id=mid, model="k3", stop_reason="end_turn",
            usage=dict(input_tokens=50, output_tokens=output)))

    def append(self, text):
        with self.path.open("a") as f:
            f.write(text)

    def poll(self, t):
        panel = self.live.snapshot({"claude"}, now=self.t + t)
        frame = self.preview.sample(self.live, {}, self.t + t, tick=t)
        return panel["sources"]["claude"], frame

    def test_midnight_replay_is_stable_on_refresh_restart_and_rebuild(self):
        first = (self.day.date() - timedelta(days=1)).isoformat()

        def read(rebuild=False):
            result = self.history.report({"claude"}, BUNDLED, first, force=True, rebuild=rebuild)
            return [(r["day"], r["requests"], r["output"]) for r in result["rows"]]

        self.append(self.msg(-1))
        self.assertEqual(read(), [(first, 1, 100)])
        self.append(self.msg(1))
        self.assertEqual(read(), [(first, 1, 100)])
        self.history = UsageHistory(self.root, self.root, self.root)
        self.assertEqual(read(), [(first, 1, 100)])
        self.append(self.msg(2, output=130))
        self.assertEqual(read(), [(first, 1, 130)])
        self.assertEqual(read(True), [(first, 1, 130)])
        self.assertEqual(self.poll(5)[0]["requests"], 0)

    def test_prior_day_replay_outside_graph_lookback_does_not_end_new_turn(self):
        self.append(self.msg(-7200, mid=None) + event(self.t + 1, "user", sessionId="thread",
                                                      message={"content": "new"}) + self.msg(2))
        panel, _ = self.poll(5)
        self.assertEqual(panel["requests"], 0)
        self.assertEqual(panel["generating"], 1)

    def test_replay_across_ssh_midnight_preserves_first_day(self):
        self.append(self.msg(-1, mid=None))
        stream = Stream(self.root, self.root, "lab")
        remote = Snapshot().apply("lab", {"claude"}, stream.read({"claude"}, self.t), self.t)
        self.path.write_text(self.msg(1))
        sample = self.live.snapshot({"claude"}, now=self.t + 2, remote={"lab": remote})
        self.assertEqual(sample["sources"]["claude"]["requests"], 0)

    def test_late_message_and_request_ids_merge_without_collapsing_distinct_messages(self):
        self.poll(0)
        self.append(self.msg(1, mid=None))
        self.assertEqual(self.poll(5)[1]["frame"]["delta"]["requests"], 1)
        self.append(self.msg(6) + self.msg(7, rid=None) + self.msg(8, mid="second"))
        panel, sample = self.poll(10)
        self.assertEqual(panel["requests"], 2)
        self.assertEqual(sample["frame"]["delta"]["requests"], 1)
        self.assertEqual(len(scan_file(self.path, self.root)["records"]), 2)
        self.assertEqual(len(local_usage_records(self.root)[0]), 2)
        self.assertEqual(self.poll(15)[1]["frame"]["delta"]["requests"], 0)

    def test_id_completion_between_mirrors_and_late_replay(self):
        self.poll(0)
        self.append(self.msg(1, mid=None))
        self.poll(5)
        other = self.path.with_name("mirror.jsonl")
        other.write_text(self.msg(6))
        panel, sample = self.poll(10)
        self.assertEqual(panel["requests"], 1)
        self.assertEqual(sample["frame"]["delta"]["requests"], 0)
        self.assertEqual(len(local_usage_records(self.root)[0]), 1)
        other.unlink()
        self.assertEqual(self.poll(16)[1]["frame"]["delta"]["requests"], 0)

    def test_final_correction_only_reports_growth(self):
        self.poll(0)
        self.append(self.msg(1))
        _, first = self.poll(5)
        self.append(self.msg(6, output=150))
        panel, next_frame = self.poll(10)
        change = next_frame["frame"]["delta"]
        self.assertEqual((change["requests"], change["input"], change["output"]), (0, 0, 50))
        self.assertEqual(next_frame["previewDetails"]["sources"][0]["delta"], change)
        self.assertEqual(next_frame["previewDetails"]["models"][0]["requests"], 0)
        self.assertEqual(sum(f["previewDetails"]["cost"]["deltaMicroUsd"] for f in [first, next_frame]),
                         round(panel["cost"] * 1e6))
        self.append(self.msg(11, output=125))
        self.assertEqual(self.poll(15)[1]["frame"]["delta"]["output"], 0)

    def test_seeded_history_never_reports_a_late_correction(self):
        self.append(self.msg(1))
        self.poll(2)
        self.append(self.msg(3, output=150))
        self.assertEqual(self.poll(7)[1].get("frame", {}).get("delta", {}).get("output", 0), 0)

    def test_no_id_codex_ordinals_survive_archive_mirror(self):
        text = event(self.t, "session_meta", payload=dict(id="s"))
        for seq, n in [(1, 20), (2, 33), (1, 20)]:
            text += event(self.t + 1, "token_usage_record", ordinal=seq, payload=dict(model="glm-5.3", usage=dict(output_tokens=n)))
        for folder in ("sessions", "archived_sessions"):
            path = self.root / folder / "a.jsonl"
            path.parent.mkdir()
            path.write_text(text)
        data = self.live.snapshot({"codex"}, now=self.t + 5)
        self.assertEqual((data["models"][0]["requests"], data["models"][0]["output"]), (2, 53))

    def test_ssh_id_promotion_does_not_resurrect_provisional_record(self):
        stream = Stream(self.root, self.root, "device")
        remote = Snapshot()
        for i, text in enumerate([self.msg(1, mid=None), self.msg(2), self.msg(3, output=120)], 1):
            self.append(text)
            frame = stream.read({"claude"}, self.t)
            self.assertNotIn("request:", json.dumps(frame))
            remote = remote.apply("device", {"claude"}, frame, self.t + i)
            data = self.live.snapshot({"claude"}, now=self.t + i, local=False, remote={"device":remote})
            self.assertEqual(data["models"][0]["requests"], 1)
            self.assertEqual(data["models"][0]["output"], 120 if i == 3 else 100)

    def test_report_active_time_independent_of_poll_frequency(self):
        path = self.root / "sessions" / "a.jsonl"
        path.parent.mkdir()
        for split in (False, True):
            live = LocalActivity(self.root, self.root)
            preview = PreviewWindow('test', {'models', 'performance'})

            def read(t):
                live.snapshot({'codex'}, now=self.t + t)
                return preview.sample(live, {}, self.t + t, t)

            path.write_text(event(self.t, 'turn_context', payload=dict(model='kimi-k3')))
            read(0)
            with path.open("a") as f:
                f.write(event(self.t + 0.25, 'response_item', payload=dict(type="function_call", call_id='a', name='fixture')))
                f.write(event(self.t + 0.26, 'token_usage_record', payload=dict(response_id='a0', usage=dict(output_tokens=50))))
                f.write(event(self.t + 2.25, 'response_item', payload=dict(type="function_call_output", call_id='a', output='')))
            if split:
                read(2.5)
            with path.open('a') as f:
                f.write(event(self.t + 4.25, 'token_usage_record', payload=dict(response_id='a1', usage=dict(output_tokens=100))))
            report = read(5)
            self.assertEqual(report['previewDetails']['models'][0]['perfStats'][0]['activeMs'], 4000)

    def test_malformed_provider_cache_keeps_bundled_prices(self):
        for bad in [[], {}, None, True]:
            data = {"table": {"models": [{"provider": "openai"}, {"provider": bad}]}}
            (self.root / "model-prices-v2.json").write_text(json.dumps(data))
            store = PriceStore(self.root)
            self.assertIs(store.table, BUNDLED)
            self.assertTrue(store.failed)

    def test_codex_id_replacing_startup_baseline_is_not_new_usage(self):
        path = self.root / "sessions" / "a.jsonl"
        path.parent.mkdir()
        path.write_text(event(self.t, "event_msg", payload=dict(type="token_count", info=dict(
            total_token_usage=dict(input_tokens=7, output_tokens=13, total_tokens=20)))))

        def read(t):
            self.live.snapshot({"codex"}, now=self.t + t)
            return self.preview.sample(self.live, {}, self.t + t, tick=t)

        read(0)
        with path.open("a") as f:
            f.write(event(self.t + 0.5, "token_usage_record", ordinal=12, payload=dict(
                response_id="same", usage=dict(input_tokens=7, output_tokens=13))))
            f.write(event(self.t + 1, "token_usage_record", payload=dict(
                response_id="different", usage=dict(input_tokens=7, output_tokens=13))))
        delta = read(5)["frame"]["delta"]
        self.assertEqual((delta["requests"], delta["output"]), (1, 13))

    def test_codex_replacement_across_polls_and_midnight_keeps_legacy_day(self):
        path = self.root / "sessions" / "a.jsonl"
        path.parent.mkdir()
        path.touch()
        first = (self.day.date() - timedelta(days=1)).isoformat()

        def read(t):
            self.live.snapshot({"codex"}, now=self.t + t)
            return self.preview.sample(self.live, {}, self.t + t, tick=t)

        read(-5.5)
        with path.open("a") as f:
            f.write(event(self.t - 0.5, "event_msg", payload=dict(type="token_count", info=dict(
                total_token_usage=dict(input_tokens=7, output_tokens=13, total_tokens=20)))))
        self.assertEqual(read(-0.5)["frame"]["delta"]["requests"], 1)
        self.history.report({"codex"}, BUNDLED, first, force=True)
        with path.open("a") as f:
            f.write(event(self.t + 0.25, "token_usage_record", payload=dict(
                response_id="late", usage=dict(input_tokens=7, output_tokens=13))))
        self.assertEqual(read(4.5)["frame"]["delta"]["requests"], 0)
        rows = self.history.report({"codex"}, BUNDLED, first, force=True)["rows"]
        self.assertEqual([(r["day"], r["requests"]) for r in rows], [(first, 1)])

    def codex(self, second, n, key="response", ordinal=None):
        return event(self.t + second, "token_usage_record", ordinal=ordinal,
                     payload=dict(thread_id="thread", response_id=key, model="kimi-k3",
                                  usage=dict(input_tokens=50, output_tokens=n)))

    def test_codex_correction_keeps_first_day_with_or_without_archive(self):
        path = self.root / "sessions" / "a.jsonl"
        path.parent.mkdir()
        mirror = self.root / "archived_sessions" / "a.jsonl"
        mirror.parent.mkdir()
        first = (self.day.date() - timedelta(days=1)).isoformat()
        path.write_text(self.codex(-1, 100))
        def read():
            rows = self.history.report({"codex"}, BUNDLED, first, force=True)["rows"]
            return [(r["day"], r["requests"], r["output"]) for r in rows]
        self.assertEqual(read(), [(first, 1, 100)])
        mirror.write_text(self.codex(1, 150))
        self.assertEqual(read(), [(first, 1, 150)])
        mirror.unlink()
        with path.open("a") as log:
            log.write(self.codex(1, 150) + self.codex(2, 110))
        self.history = UsageHistory(self.root, self.root, self.root)
        self.assertEqual(read(), [(first, 1, 150)])

    def test_codex_late_ordinal_and_same_file_growth(self):
        path = self.root / "sessions" / "a.jsonl"
        path.parent.mkdir()
        path.touch()
        def sample(t):
            data = self.live.snapshot({"codex"}, now=self.t + t)
            report = self.preview.sample(self.live, {}, self.t + t, tick=t)
            return data["sources"].get("codex"), report.get("frame", {}).get("delta")
        sample(0)
        path.write_text(self.codex(1, 100))
        self.assertEqual(sample(5)[1]["requests"], 1)
        with path.open("a") as log:
            log.write(self.codex(1, 100, ordinal=42) + self.codex(1, 100, None, 42) + self.codex(6, 150))
        source, delta = sample(10)
        self.assertEqual((source["requests"], source["output"]), (1, 150))
        self.assertEqual((delta["requests"], delta["output"]), (0, 50))
        self.assertEqual(sample(15)[1]["output"], 0)

    def test_pending_window_merges_late_link_before_all_breakdowns(self):
        from report_details import SECTIONS
        self.preview = PreviewWindow("combined", SECTIONS)
        self.poll(0)
        self.append(event(self.t + .1, "user", sessionId="thread", message={"content": "fixture"}))
        self.append(self.msg(1, mid=None) + self.msg(1, rid=None))
        self.poll(2)
        self.append(self.msg(1, output=150))
        panel, report = self.poll(5)
        delta = report["frame"]["delta"]
        self.assertEqual((delta["requests"], delta["input"], delta["output"]), (1, 50, 150))
        details = report["previewDetails"]
        model, = details["models"]
        self.assertEqual(details["sources"][0]["delta"], delta)
        self.assertEqual(model["harnessRequests"][0]["requests"], 1)
        self.assertTrue(all(m["requests"] == 1 for m in model["modeUsage"]))
        self.assertEqual(details["cost"]["deltaMicroUsd"], round(panel["cost"] * 1e6))
        self.assertEqual(model["perfStats"][0]["n"], 1)
        self.assertEqual(model["perfStats"][0]["outputSum"], 150)
        self.append(self.msg(6, output=175))
        change = self.poll(10)[1]["frame"]["delta"]
        self.assertEqual((change["requests"], change["output"]), (0, 25))

    def test_closed_day_late_link_survives_restart_without_retaining_duplicate(self):
        first = self.day.date().isoformat()
        self.append(self.msg(1, mid=None) + self.msg(1, rid=None))
        self.assertEqual(self.history.report({"claude"}, BUNDLED, first, force=True)["rows"][0]["requests"], 2)
        self.append(self.msg(2))
        for _ in range(2):
            self.history = UsageHistory(self.root, self.root, self.root)
            result = self.history.report({"claude"}, BUNDLED, first, force=True)
            self.assertEqual(result["retainedDays"], [])
            self.assertEqual(result["rows"][0]["requests"], 1)

    def test_missing_independent_request_never_looks_like_a_proven_merge(self):
        first = self.day.date().isoformat()
        self.append(self.msg(1, mid=None) + self.msg(1, rid=None) + self.msg(2, "extra", "independent"))
        saved = self.history.report({"claude"}, BUNDLED, first, force=True)
        self.path.write_text(self.msg(1))
        for _ in range(2):
            self.history = UsageHistory(self.root, self.root, self.root)
            after = self.history.report({"claude"}, BUNDLED, first, force=True)
            self.assertEqual(after["rows"], saved["rows"])
            self.assertEqual(after["retainedDays"], [first])

    def test_legacy_aggregate_is_read_only_even_when_logs_disappear(self):
        first = self.day.date().isoformat()
        self.append(self.msg(1))
        original = self.history.report({"claude"}, BUNDLED, first, force=True)["rows"]
        path = self.history._scope_path(
            (), True, {"claude"}, HistoryCalendar())
        legacy = path.with_name(path.name.replace("usage-history-v3-", "usage-history-v2-"))
        self.assertNotEqual(path, legacy)
        data = json.loads(path.read_bytes())
        data.pop("coverage", None)
        legacy.write_text(json.dumps(data))
        before = legacy.read_bytes()
        path.unlink()
        self.path.unlink()
        self.history = UsageHistory(self.root, self.root, self.root)
        self.assertEqual(self.history.cached({"claude"}, first)["rows"], original)
        self.assertEqual(self.history.report({"claude"}, BUNDLED, first, force=True)["rows"], original)
        self.assertTrue(path.is_file())
        self.assertEqual(legacy.read_bytes(), before)

    def test_sparse_claude_final_and_error_are_consistent(self):
        partial = event(self.t + 1, "assistant", requestId="r", message=dict(
            id="m", model="k3", usage=dict(input_tokens=1000, output_tokens=1)))
        final = event(self.t + 2, "assistant", requestId="r", message=dict(
            id="m", model="k3", stop_reason="end_turn", usage=dict(output_tokens=100)))
        error = event(self.t + 3, "assistant", isApiErrorMessage=True, message=dict(
            id="error", model="k3", usage=dict(output_tokens=5)))
        self.append(partial + final + error)
        detail, = scan_file(self.path, self.root)["records"]
        panel, _ = self.poll(5)
        self.assertEqual((detail.usage.input_tokens, detail.usage.output_tokens), (1000, 100))
        self.assertEqual((panel["requests"], panel["inputs"], panel["output"]), (1, 1000, 100))

    def test_ssh_promotion_sends_one_response_and_removes_one_key(self):
        stream = Stream(self.root, self.root, "fixture")
        self.append("".join(self.msg(1, str(i), str(i)) for i in range(1000)) + self.msg(2, mid=None))
        remote = Snapshot().apply("fixture", {"claude"}, stream.read({"claude"}, self.t), self.t + 3)
        self.append(self.msg(4))
        patch = stream.read({"claude"}, self.t)
        file, = patch["files"].values()
        self.assertFalse(file["reset"])
        self.assertEqual(len(file["responses"]), 1)
        self.assertLess(len(json.dumps(patch)), 2000)
        remote = remote.apply("fixture", {"claude"}, patch, self.t + 5)
        self.assertEqual(len(next(iter(remote.files.values())).responses), 1001)

    def test_cold_codex_replay_is_not_new_usage_after_graph_lookback(self):
        path = self.root / "sessions" / "a.jsonl"
        path.parent.mkdir()
        path.write_text(self.codex(-7200, 100, "old", 12) + self.codex(1, 100, "old", 12)
                        + self.codex(1, 100, None, 12) + self.codex(1, 100, "different", 12))
        result = self.live.snapshot({"codex"}, now=self.t + 3)
        self.assertEqual(result["sources"]["codex"]["requests"], 1)

    def test_sent_provisional_and_pending_primary_do_not_both_count(self):
        self.poll(0)
        self.append(self.msg(1, mid=None))
        first = self.poll(5)[1]["frame"]["delta"]
        self.append(self.msg(6, rid=None))
        self.poll(7)
        self.append(self.msg(8, output=150))
        second = self.poll(10)[1]["frame"]["delta"]
        self.assertEqual((first["requests"], first["output"]), (1, 100))
        self.assertEqual((second["requests"], second["input"], second["output"]), (0, 0, 50))

    def test_baseline_alias_suppresses_pending_primary(self):
        self.append(self.msg(1, mid=None))
        self.poll(2)
        self.append(self.msg(3, rid=None))
        self.poll(4)
        self.append(self.msg(5))
        data, report = self.poll(7)
        self.assertEqual(data["requests"], 1)
        self.assertEqual(report.get("frame", {}).get("delta", {}).get("requests", 0), 0)

    def test_matching_day_coverage_cannot_shrink_an_incomplete_scan(self):
        from usage_history import preserve_days
        day = self.day.date().isoformat()
        before = [dict(day=day, source="claude", model="kimi-k3", requests=2)]
        after = [dict(day=day, source="claude", model="kimi-k3", requests=1)]
        coverage = {day + "/claude": "a" * 32}
        for complete, prior in [(False, coverage), (True, {})]:
            rows, retained = preserve_days(before, after, "9999-12-31", day,
                                           previous_coverage=prior, coverage=coverage.copy(), complete=complete)
            self.assertEqual(rows, before)
            self.assertEqual(retained, [day])

    def test_aggregate_proof_contains_no_individual_fingerprints(self):
        from activity_reader import fingerprint
        first = self.day.date().isoformat()
        self.append(self.msg(1, mid="message-one", rid="request-one"))
        self.append(self.msg(2, mid="message-two", rid="request-two"))
        self.history.report({"claude"}, BUNDLED, first, force=True)
        saved, = self.root.glob("usage-history-v3-*.json")
        raw = saved.read_text()
        self.assertEqual(len(json.loads(raw)["coverage"]), 1)
        for value in ("message-one", "message-two", "\0request:request-one", "\0request:request-two"):
            self.assertNotIn(value, raw)
            self.assertNotIn(fingerprint(value), raw)
