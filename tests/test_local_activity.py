"""Synthetic local transcripts only. Never touch account directories or run nettop."""
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from local_activity import LocalActivity, ProcessTraffic, zstd
from local_prices import api_cost_parts, api_estimate
from native_backend import NativeBackend


class ActivityTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.path = self.root / "codex/sessions/main.jsonl"
        self.path.parent.mkdir(parents=True)
        self.claude = self.root / "claude/projects/session.jsonl"
        self.claude.parent.mkdir(parents=True)
        self.reader = LocalActivity(self.root / "codex", self.root / "claude")
        self.base = (datetime.now() - timedelta(days=2)).replace(hour=12, minute=0, second=0, microsecond=0).timestamp()

    def row(self, seconds, kind, payload=None, **values):
        stamp = datetime.fromtimestamp(self.base + seconds, timezone.utc).isoformat()
        return json.dumps(dict(timestamp=stamp, type=kind, payload=payload, **values)) + "\n"

    def usage(self, at, key="r1", output=120):
        return self.row(at, "token_usage_record", dict(response_id=key,
                        usage=dict(input_tokens=100, cached_input_tokens=20, output_tokens=output)))

    def legacy(self, at, output=120):
        usage = dict(input_tokens=100, cached_input_tokens=20, output_tokens=output, total_tokens=100+output)
        return self.row(at, "event_msg", dict(type="token_count", info=dict(
            last_token_usage=usage, total_token_usage=usage)))

    def start(self, thread="parent"):
        return (self.row(0, "session_meta", dict(id=thread, cwd="/private/Example")) +
                self.row(1, "turn_context", dict(model="gpt-5.4", effort="high")) +
                self.row(2, "event_msg", dict(type="user_message", message="secret text")))

    def read(self, t, enabled=("codex", "claude")):
        return self.reader.snapshot(enabled, now=self.base + t)

    def test_append_reuses_index_and_matches_cold_rescan_including_overlap(self):
        from report_preview import PreviewWindow
        self.path.write_text(self.start() + self.usage(6))
        report = PreviewWindow("test")
        old = self.read(6)
        report.sample(self.reader, {}, self.base+6, tick=0)
        with patch("local_activity.indexed_responses", side_effect=AssertionError("unexpected rebuild")), \
             patch("report_preview.indexed_responses", side_effect=AssertionError("duplicate index")):
            for i in range(1, 29):
                end = 6 + i * 0.75
                with self.path.open("a") as f:
                    f.write(self.row(end-.5, "event_msg", dict(type="task_started")) +
                            self.usage(end, f"extra-{i}", 10+i))
                result = self.read(end)
                report.sample(self.reader, {}, self.base+end, tick=i*.75)
        self.assertEqual(old["sources"]["codex"]["requests"], 1)
        self.assertEqual(old["sources"]["codex"]["modes"]["standard"]["requests"], 1)
        cold = LocalActivity(self.root / "codex", self.root / "claude")
        expected = cold.snapshot(("codex","claude"), now=self.base+end)
        for key in ("speed","peak","peakAt","history","sources","average"):
            self.assertEqual(result[key], expected[key], key)

    def test_correction_incremental_tail_and_duplicate_suppression(self):
        self.path.write_text(self.start() + self.usage(6) +
                             self.row(7, "response_item", dict(type="custom_tool_call_output", output="private")) +
                             self.usage(10, "r2", 60)[:36])
        initial = self.read(10)
        self.assertEqual(initial["speed"], 30)
        self.assertTrue(initial["estimated"])
        self.assertEqual(initial["estimatedHistory"][-3:], [30, 30, 30])
        self.assertEqual(len(initial["estimatedHistory"]), 300)
        self.assertEqual(initial["agents"][0]["project"], "Example")
        self.assertNotIn("secret text", json.dumps(initial))
        self.assertNotIn("/private", json.dumps(initial))
        with self.path.open("a") as stream:
            stream.write(self.usage(10, "r2", 60)[36:] + self.usage(10, "r2", 60))
            stream.write(self.row(10, "event_msg", dict(type="token_count", info=dict(
                total_token_usage=dict(total_tokens=380, output_tokens=180)))))
            stream.write(self.row(10, "event_msg", dict(type="task_complete")))
        result = self.read(10)
        self.assertEqual(result["speed"], 20)
        self.assertEqual(result["sources"]["codex"]["requests"], 2)
        self.assertFalse(result["estimated"])
        self.assertEqual(sum(result["estimatedHistory"]), 0)
        self.assertEqual(result["history"][-3:], [20, 20, 20])
        self.assertAlmostEqual(result["average"], 180 / 7)
        self.assertEqual(result["peak"], 30)
        self.assertEqual(self.read(16)["speed"], 0)
        self.assertEqual(self.read(16, ())["sources"], {})
        self.assertFalse(self.reader.files)

    def test_child_boundary_forks_and_file_replacement(self):
        self.path.write_text(self.start() + self.usage(6))
        child = self.path.with_name("child.jsonl")
        child.write_text(self.row(4, "session_meta", dict(id="child", parent_thread_id="parent",
                             subagent_history_start_ordinal=4)) +
                         self.row(4, "token_usage_record", dict(response_id="inherited", usage=dict(output_tokens=900)), ordinal=3) +
                         self.row(5, "event_msg", dict(type="task_started")) + self.usage(6) + self.usage(8, "sub"))
        result = self.read(8)
        self.assertEqual(result["sources"]["codex"]["output"], 240)
        self.assertTrue(result["agents"][0]["child"])
        self.assertEqual(result["speed"], 50)
        self.path.write_text(self.usage(9, "new", 7))
        self.assertEqual(self.read(9)["sources"]["codex"]["output"], 247)

    def test_archive_copy_has_one_live_state_until_newer_file_takes_over(self):
        logs = self.start() + self.usage(6) + self.row(7, "event_msg", dict(type="task_started"))
        archive = self.root / "codex/archived_sessions/copy.jsonl"
        archive.parent.mkdir()
        self.path.write_text(logs)
        archive.write_text(logs)
        result = self.read(12)
        self.assertEqual(result["speed"], 30)
        self.assertEqual(result["generating"], 1)
        self.assertEqual(result["sources"]["codex"]["recentAgents"], 1)
        self.assertEqual(result["sources"]["codex"]["requests"], 1)
        with archive.open("a") as stream:
            stream.write(self.usage(14, "r2", 70) + self.row(14, "event_msg", dict(type="task_complete")))
        result = self.read(15)
        self.assertEqual(result["generating"], 0)
        self.assertEqual(result["sources"]["codex"]["output"], 190)
        self.assertEqual(result["agents"][0]["performance"]["samples"], 2)
        self.assertAlmostEqual(result["speed"], 20 / 3)

    def test_claude_copies_merge_without_hiding_distinct_subagents(self):
        logs = self.row(1, "api-request", sessionId="s")
        self.claude.write_text(logs)
        self.claude.with_name("copy.jsonl").write_text(logs)
        for child in ("a", "b"):
            self.claude.with_name(child + ".jsonl").write_text(
                self.row(1, "api-request", sessionId="s", isSidechain=True, agentId=child))
        result = self.read(2)
        self.assertEqual(result["generating"], 3)
        self.assertEqual(sum(row["child"] for row in result["agents"]), 2)

    def test_modern_stream_ending_without_usage_does_not_estimate_forever(self):
        self.path.write_text(self.start() + self.usage(6) +
                             self.row(7, "response_item", dict(type="function_call_output")) +
                             self.row(8, "response_item", dict(type="reasoning")) +
                             self.row(9, "event_msg", dict(type="token_count")))
        result = self.read(12)
        self.assertEqual(result["generating"], 0)
        self.assertEqual(result["speed"], 0)
        self.assertFalse(result["estimated"])
        self.assertEqual(result["sources"]["codex"]["output"], 120)

    def test_legacy_record_replaced_after_append_preserves_timing_and_cost(self):
        self.path.write_text(self.start() + self.legacy(6))
        before = self.read(7)
        archive = self.root / "codex/archived_sessions/copy.jsonl"
        archive.parent.mkdir()
        archive.write_text(self.path.read_text())
        with self.path.open("a") as stream:
            stream.write(self.usage(6))
        after = self.read(7)
        self.assertEqual(after["sources"], before["sources"])
        self.assertEqual(after["average"], 30)
        self.assertEqual(after["speed"], 20)
        self.assertEqual(after["agents"][0]["performance"]["samples"], 1)
        # The archive can lag behind the active file by one record.
        archived = self.read(12)
        self.assertEqual(archived["sources"]["codex"]["requests"], 1)
        self.assertEqual(archived["sources"]["codex"]["output"], 120)

    def test_matching_token_counts_in_separate_requests_stay_distinct(self):
        self.path.write_text(self.start() + self.legacy(6) +
                             self.row(6.1, "event_msg", dict(type="task_started")) + self.usage(6.5))
        self.assertEqual(self.read(7)["sources"]["codex"]["requests"], 2)
        self.path.write_text(self.start() + self.legacy(6) + self.usage(10))
        self.assertEqual(self.read(11)["sources"]["codex"]["output"], 240)

    def test_unfinished_tail_retries_but_corrupt_finished_line_warns(self):
        self.path.write_text(self.start() + self.usage(6)[:30])
        self.assertEqual(self.read(6)["skipped"], 0)
        with self.path.open("a") as stream:
            stream.write(self.usage(6)[30:] + '\n{"bad":\n' + self.usage(7, "r2"))
        for stamp in (7, 8):
            result = self.read(stamp)
            self.assertEqual(result["skipped"], 1)
            self.assertEqual(result["sources"]["codex"]["output"], 240)
        self.path.write_text(self.start() + self.usage(6))
        self.assertEqual(self.read(9)["skipped"], 0)

    def test_chart_continues_at_midnight_but_daily_totals_and_peak_reset(self):
        self.base = datetime.fromtimestamp(self.base).replace(hour=0).timestamp()
        self.path.write_text(self.row(-4, "event_msg", dict(type="task_started")) + self.usage(-1, output=90))
        self.read(-1)
        result = self.read(0)
        self.assertEqual(result["speed"], 20)
        self.assertEqual(result["history"][-5:], [0, 30, 30, 30, 0])
        self.assertEqual(result["peak"], 0)
        self.assertIsNone(result["average"])
        self.assertEqual(result["sources"]["codex"]["requests"], 0)
        with self.path.open("a") as stream:
            stream.write(self.row(0, "event_msg", dict(type="task_started")) + self.usage(3, "r2", 9))
        result = self.read(4)
        self.assertEqual(result["peak"], 3)
        self.assertEqual(result["peakAt"], self.base + 3)
        self.assertEqual(result["sources"]["codex"]["output"], 9)

    def test_distinct_long_ids_and_unknown_models_do_not_share_one_key(self):
        prefix = "r" * 128
        self.path.write_text(self.row(2, "event_msg", dict(type="task_started")) +
                             self.usage(4, prefix+"A") + self.usage(6, prefix+"B"))
        self.claude.write_text(self.row(7, "api-request"))
        result = self.read(12)
        self.assertEqual(result["sources"]["codex"]["output"], 240)
        self.assertEqual(result["sources"]["claude"]["speed"], 0)
        self.assertFalse(result["estimated"])

    def test_status_mode_matches_live_rate_without_project_or_chart(self):
        self.path.write_text(self.start() + self.usage(6) + self.row(7, "event_msg", dict(type="task_started")))
        compact = self.reader.snapshot(["codex"], self.base+8, compact=True)
        full = self.read(8, ("codex",))
        self.assertEqual(compact["sources"], full["sources"])
        self.assertEqual(compact["sources"]["codex"]["generating"], 1)
        self.assertEqual(compact["sources"]["codex"]["recentAgents"], 1)
        self.assertEqual(compact["speed"], full["speed"])
        self.assertNotIn("agents", compact)
        self.assertNotIn("history", compact)
        self.assertNotIn("Example", json.dumps(compact))

    def test_estimate_aligns_with_measured_whole_second_buckets(self):
        self.path.write_text(self.start() + self.usage(6) + self.row(7.5, "event_msg", dict(type="task_started")))
        result = self.read(10.5)
        self.assertEqual(result["estimatedHistory"][-3:], [15, 30, 30])
        self.assertEqual(result["speed"], 30)

    def test_codex_live_settings_patch_and_request_tiers(self):
        def update(at, **fields):
            return self.row(at, "event_msg", dict(type="thread_settings_applied", thread_id="parent",
                                                  thread_settings=fields))

        self.path.write_text(self.start() + update(3, service_tier="priority", reasoning_effort="xhigh"))

        def assert_mode(at, expected, effort="xhigh", *lines):
            if lines:
                with self.path.open("a") as stream:
                    stream.writelines(lines)
            row = self.read(at, ("codex",))["agents"][0]
            self.assertEqual((row["tier"], row["effort"]), (expected, effort))

        assert_mode(3, "priority")
        assert_mode(4, "priority", "xhigh", update(4, model="gpt-6.3-astra"))
        assert_mode(5, "ultrafast", "xhigh", update(5, service_tier="ultrafast"))
        assert_mode(6, "default", "xhigh", self.row(6, "turn_context", dict(service_tier="default")))
        assert_mode(7, "ultrafast", "low", self.row(7, "turn_context", dict(effort="low")))
        assert_mode(8, "superfast", "low", self.row(8, "token_usage_record", dict(
            response_id="request-only", service_tier="superfast", usage=dict(input_tokens=5, output_tokens=12))))
        assert_mode(9, "ultrafast", "low", self.row(9, "response_item", dict(type="function_call_output")))
        assert_mode(10, "default", "low", update(10, service_tier="default"))
        assert_mode(11, "", "low", update(11, service_tier=None))

    def test_copied_settings_do_not_accelerate_child(self):
        self.path.write_text(self.row(1, "session_meta", dict(id="child", parent_thread_id="parent",
                            subagent_history_start_ordinal=3)) +
                            self.row(2, "event_msg", dict(type="thread_settings_applied",
                            thread_settings=dict(service_tier="priority")), ordinal=2) +
                            self.row(3, "event_msg", dict(type="thread_settings_applied", thread_id="parent",
                            thread_settings=dict(service_tier="ultrafast")), ordinal=3) +
                            self.row(4, "turn_context", dict(effort="xhigh")))
        row = self.read(5)["agents"][0]
        self.assertEqual((row["effort"], row["tier"]), ("xhigh", ""))

    def test_claude_tier_can_be_shown_without_effort_and_expires(self):
        self.claude.write_text(self.row(1, "user") + self.row(2, "assistant", message=dict(
            id="one", usage=dict(speed="fast", output_tokens=8))))
        first = self.read(2)["agents"][0]
        self.assertEqual((first["tier"], first["effort"]), ("fast", ""))
        with self.claude.open("a") as stream:
            stream.write(self.row(3, "assistant", perTurnEffort="high", message=dict(
                id="one", stop_reason="end_turn", usage=dict(output_tokens=30))))
        final = self.read(3)["agents"][0]
        self.assertEqual((final["tier"], final["effort"]), ("fast", "high"))
        with self.claude.open("a") as stream:
            stream.write(self.row(4, "user") + self.row(5, "assistant", message=dict(
                id="two", stop_reason="end_turn", usage=dict(output_tokens=30))))
        self.assertEqual(self.read(5)["agents"][0]["tier"], "")

    def test_hover_count_is_not_limited_by_rows_or_active_generation(self):
        for i in range(15):
            path = self.path.with_name(f"session-{i}.jsonl")
            path.write_text(self.start(f"session-{i}") + self.usage(6, f"r{i}") +
                            self.row(7, "event_msg", dict(type="task_complete")))
        snapshot = self.read(9)
        self.assertEqual(len(snapshot["agents"]), 12)
        self.assertEqual(snapshot["generating"], 0)
        self.assertEqual(snapshot["sources"]["codex"]["recentAgents"], 15)
        later = self.reader.snapshot(["codex"], self.base + 608, compact=True)
        self.assertEqual(later["sources"]["codex"].get("recentAgents", 0), 0)
        self.assertEqual(later["sources"]["codex"]["output"], 1800)

    def test_daily_average_uses_all_responses_not_last_agent(self):
        self.path.write_text(self.start() + self.usage(6))
        self.path.with_name("other.jsonl").write_text(self.start("other") + self.usage(4, "r2", 20))
        self.assertAlmostEqual(self.read(6)["average"], 140 / 6)

    def test_daily_reset_and_unmeasured_unknown_model(self):
        self.path.write_text(self.usage(1))
        result = self.read(3)
        self.assertIsNone(result["average"])
        self.assertEqual(result["sources"]["codex"]["unknown"], 1)
        self.assertEqual(result["speed"], 0)
        self.assertEqual(self.read(86400)["sources"]["codex"]["requests"], 0)

    def test_legacy_counter_delta_and_compressed_archive(self):
        def legacy(at, n):
            return self.row(at, "event_msg", dict(type="token_count", info=dict(
                total_token_usage=dict(total_tokens=n, output_tokens=n))))
        self.path.write_text(self.start() + legacy(3, 30) + legacy(3, 30) + legacy(4, 60))
        archived = self.root / "codex/archived_sessions/a.jsonl.zst"
        archived.parent.mkdir()
        archived.write_bytes(zstd.compress(self.usage(6, "archived").encode()) if zstd else b"")
        result = self.read(6)
        self.assertEqual(result["sources"]["codex"]["output"], 180 if zstd else 60)
        self.assertEqual(result["skipped"], 0 if zstd else 1)

    def test_desktop_cache_and_streaming(self):
        def assistant(at, out, stop):
            return self.row(at, "assistant", message=dict(id="a", model="claude-opus-4-6",
                    usage=dict(input_tokens=100, output_tokens=out, cache_read_input_tokens=80,
                               cache_creation_input_tokens=10), stop_reason=stop))
        self.claude.write_text(self.row(1, "user", entrypoint="claude-desktop", message=dict(content="private")) +
                               assistant(2, 2, None) + assistant(4, 300, "end_turn"))
        result = self.read(4, ("claude",))
        self.assertEqual(result["sources"]["desktop"]["inputs"], 190)
        self.assertEqual(result["sources"]["desktop"]["requests"], 1)
        self.assertEqual(result["speed"], 100)
        self.assertNotIn("codex", result["sources"])
        self.assertNotIn("private", json.dumps(result))

    def test_incomplete_desktop_message_counts_only_after_finalization(self):
        def part(stamp, output, stop):
            return self.row(stamp, "assistant", message=dict(id="same", model="claude-opus-5",
                            usage=dict(output_tokens=output), stop_reason=stop))
        self.claude.write_text(self.row(1, "api-request", entrypoint="claude-desktop") +
                               part(2, 8, None) + self.row(3, "system", subtype="api_error"))
        row = self.read(4, ("claude",))["sources"]["desktop"]
        self.assertEqual((row["requests"], row["output"], row["unfinished"]), (0, 0, 1))
        with self.claude.open("a") as f:
            f.write(part(5, 24, "end_turn"))
        row = self.read(6, ("claude",))["sources"]["desktop"]
        self.assertEqual((row["requests"], row["output"], row["unfinished"]), (1, 24, 0))

    def test_codex_cli_desktop_parallel_totals_and_filtering(self):
        # Three overlapping 3-second requests at 30, 20 and 10 tok/s.
        self.path.write_text(self.start() + self.usage(5, output=90))
        self.claude.write_text(
            self.row(1, "user", entrypoint="cli") + self.row(2, "api-request") +
            self.row(2.1, "user") +
            self.row(2.4, "assistant", message=dict(id="cli", model="claude-opus-4-6", stop_reason=None,
                     usage=dict(input_tokens=100, cache_read_input_tokens=40, output_tokens=8))) +
            self.row(5, "assistant", message=dict(id="cli", model="claude-opus-4-6", stop_reason="end_turn",
                     usage=dict(output_tokens=60))))
        desktop = self.claude.with_name("desktop.jsonl")
        desktop.write_text(self.row(2, "user", entrypoint="claude-desktop") +
                           self.row(5, "assistant", message=dict(id="desktop", model="claude-sonnet-4-6",
                                    stop_reason="end_turn", usage=dict(output_tokens=30))))
        result = self.read(5)
        self.assertEqual(result["speed"], 60)
        self.assertEqual(result["history"][-3:], [60] * 3)
        self.assertEqual(result["sources"]["claude"]["inputs"], 140)
        self.assertEqual(result["sources"]["claude"]["requests"], 1)
        self.assertEqual(result["sources"]["desktop"]["speed"], 10)
        self.assertEqual(self.read(5, ("claude",))["speed"], 30)
        self.assertEqual(self.read(5, ("codex",))["speed"], 30)
        for path, event in [(self.path, self.row(6, "event_msg", {"type": "task_started"})),
                            (self.claude, self.row(6, "api-request")), (desktop, self.row(6, "api-request"))]:
            with path.open("a") as stream:
                stream.write(event)
        compact = self.reader.snapshot(["claude", "codex"], self.base + 9, compact=True)
        self.assertEqual(compact["speed"], 60)
        self.assertEqual(compact["generating"], 3)
        self.assertTrue(all(r["generating"] == 1 for r in compact["sources"].values()))

    def test_claude_local_commands_do_not_start_generation(self):
        self.claude.write_text(self.row(1, "user", message=dict(content="hello")) +
                               self.row(3, "assistant", message=dict(id="first", stop_reason="end_turn",
                                        usage=dict(output_tokens=20))))
        self.assertEqual(self.read(7, ("claude",))["generating"], 0)
        commands = ["<local-command-caveat>notice</local-command-caveat>",
                    "<command-name>/model</command-name>",
                    "<local-command-stdout>Model set</local-command-stdout>"]
        for i, text in enumerate(commands):
            with self.claude.open("a") as stream:
                stream.write(self.row(8+i, "user", isMeta=i == 0, message=dict(content=text)))
            snapshot = self.read(9+i, ("claude",))
            self.assertEqual((snapshot["generating"], snapshot["speed"]), (0, 0))
            self.assertFalse(snapshot["estimated"])
        with self.claude.open("a") as stream:
            stream.write(self.row(12, "user", message=dict(content="normal prompt")))
        self.assertEqual(self.read(13, ("claude",))["generating"], 1)

    def test_claude_local_text_blocks_and_expanded_meta_prompt(self):
        self.claude.write_text(self.row(1, "user", isMeta=True, message=dict(content=[
            dict(type="text", text="<command-name>/custom</command-name>")])))
        self.assertEqual(self.read(2, ("claude",))["generating"], 0)
        with self.claude.open("a") as stream:
            stream.write(self.row(3, "user", isMeta=True, message=dict(content=[
                dict(type="text", text="Expanded custom command body")])))
        self.assertEqual(self.read(4, ("claude",))["generating"], 1)

    def test_local_command_does_not_revive_timed_out_claude_generation(self):
        self.claude.write_text(self.row(1, "user", message=dict(content="prompt")))
        self.assertEqual(self.read(305, ("claude",))["generating"], 0)
        with self.claude.open("a") as stream:
            stream.write(self.row(306, "user", message=dict(content="<command-name>/model</command-name>")))
        self.assertEqual(self.read(307, ("claude",))["generating"], 0)

    def test_claude_replays_cannot_restart_or_cancel_generation(self):
        partial = self.row(2, "assistant", message=dict(id="first", usage=dict(output_tokens=2)))
        final = self.row(3, "assistant", message=dict(id="first", stop_reason="end_turn",
                                                    usage=dict(output_tokens=20)))
        self.claude.write_text(self.row(1, "api-request") + partial + final + self.row(5, "api-request") +
                               final + partial)
        active = self.read(8, ("claude",))
        self.assertEqual(active["generating"], 1)
        self.assertEqual(active["speed"], 10)
        self.assertEqual(active["sources"]["claude"]["output"], 20)
        pending = self.row(9, "assistant", message=dict(id="second", usage=dict(output_tokens=2)))
        with self.claude.open("a") as stream:
            stream.write(pending + self.row(10, "user", message=dict(content=[
                {"type": "tool_result"}, {"type": "text", "text": "[Request interrupted by user]"}])) + pending)
        stopped = self.read(12, ("claude",))
        self.assertEqual((stopped["generating"], stopped["speed"]), (0, 0))

    def test_claude_tools_and_terminal_error_do_not_leak_activity(self):
        self.claude.write_text(self.row(1, "api-request") + self.row(2, "assistant",
            message=dict(id="tool", content=[{"type": "tool_use", "id": "test"}], usage=dict(output_tokens=8))))
        result = self.read(4, ("claude",))
        self.assertEqual((result["tools"], result["generating"]), (1, 0))
        with self.claude.open("a") as stream:
            stream.write(self.row(5, "api-request") + self.row(6, "assistant", isApiErrorMessage=True,
                         message=dict(model="<synthetic>", id="limit", usage=dict(output_tokens=1))))
        result = self.read(7, ("claude",))
        self.assertEqual(result["generating"], 0)
        self.assertEqual(result["sources"]["claude"]["requests"], 0)
        self.assertEqual(result["sources"]["claude"]["unfinished"], 1)

    def test_price_cache_tier_and_unknown(self):
        self.assertAlmostEqual(api_estimate("gpt-6.1-sol", 100, 20, 10), 262 / 1e6)
        self.assertAlmostEqual(api_estimate("gpt-6.1-sol", 300000, 0, 0), 1.2)
        self.assertIsNone(api_estimate("unknown", 300000, 0, 0))

    def test_cost_parts_use_distinct_cache_prices_and_fast_rates(self):
        parts = api_cost_parts("claude-opus-5", 100, 30, 40, writes=20, hour=5, fast=True)
        self.assertEqual(parts.input, 50 * 10 / 1e6)
        self.assertEqual(parts.cacheRead, 30 / 1e6)
        self.assertEqual(parts.cacheWrite, (15 * 12.5 + 5 * 20) / 1e6)
        self.assertEqual(parts.output, 40 * 50 / 1e6)
        self.assertIsNone(api_cost_parts("claude-sonnet-4", 1, 0, 1, fast=True))

    def test_cost_parts_exclude_unpriced_and_duplicate_requests(self):
        self.path.write_text(self.start() + self.usage(5) + self.usage(5) +
                             self.row(6, "turn_context", dict(model="unpriced")) + self.usage(8, "r2"))
        row = self.read(9)["sources"]["codex"]
        self.assertEqual((row["requests"], row["unknown"]), (2, 1))
        self.assertEqual(row["costParts"], dict(input=200 / 1e6, cacheRead=5 / 1e6,
                                               cacheWrite=0, output=1800 / 1e6))
        self.assertAlmostEqual(row["cost"], 2005 / 1e6)

    def test_traffic_page_does_not_read_activity_when_meter_is_off(self):
        helper = NativeBackend(sources=frozenset({"codex"}), cache_dir=self.root)
        self.addCleanup(helper.close)
        request = dict(action="report", report="mac-live", codex=True, claude=True, trafficOnly=True)
        with patch.object(helper.activity, "snapshot", side_effect=AssertionError), \
                patch.object(helper.traffic, "sample", return_value={}) as sample:
            self.assertEqual(helper.handle(request), {})
            sample.assert_not_called()
            self.assertEqual(helper.handle(dict(request, traffic=True)), {"traffic": {}})
            sample.assert_called_once_with({"codex"})

    def test_traffic_first_sample_gaps_and_resets(self):
        traffic = ProcessTraffic()
        def sample(t, n):
            return traffic.update(f",bytes_in,bytes_out,\nCodex.42,{n},4,\nClaude.43,400,9,\n", t, {"codex"})
        self.assertEqual(sample(10, 42), {})
        self.assertEqual(sample(12, 62)["codex"]["down"], 10)
        self.assertEqual(sample(14, 1)["codex"]["down"], 0)
        self.assertEqual(sample(50, 800), {})

    def test_traffic_selection_change_never_reuses_a_disabled_source(self):
        traffic = ProcessTraffic()
        with (patch("sys.platform", "darwin"), patch("time.monotonic", side_effect=[10, 12, 13]),
              patch("subprocess.run") as run):
            run.return_value.stdout = ",bytes_in,bytes_out,\nClaude.42,100,0,\n"
            self.assertEqual(traffic.sample({"claude"}), {})
            run.return_value.stdout = ",bytes_in,bytes_out,\nClaude.42,120,0,\n"
            self.assertEqual(traffic.sample({"claude"})["claude"]["down"], 10)
            self.assertEqual(traffic.sample({"codex"}), {})

    def test_reenabling_process_samples_starts_from_a_fresh_baseline(self):
        helper = NativeBackend(sources=frozenset({"codex"}), cache_dir=self.root)
        self.addCleanup(helper.close)
        request = dict(action="report", report="mac-live", codex=True, traffic=True, trafficOnly=True)
        with (patch("sys.platform", "darwin"), patch("time.monotonic", side_effect=[10, 12, 13, 15, 16]),
              patch("subprocess.run") as run):
            def sample(n):
                run.return_value.stdout = f",bytes_in,bytes_out,\nCodex.42,{n},0,\n"
                return helper.handle(request)["traffic"]
            self.assertEqual(sample(500), {})
            self.assertEqual(sample(700)["codex"]["down"], 100)
            helper.handle(dict(request, traffic=False))
            self.assertEqual(sample(4700), {})
            self.assertEqual(sample(4710)["codex"]["received"], 10)
            # No intermediate request when the whole monitor was paused.
            request["trafficSession"] = "new-session"
            self.assertEqual(sample(9900), {})

    def test_process_exit_retains_only_observed_bytes_until_sampling_pauses(self):
        traffic = ProcessTraffic()
        header = ",bytes_in,bytes_out,\n"
        traffic.update(header + "Codex.42,500,300,\n", 30, {"codex"})
        traffic.update(header + "Codex.42,600,350,\n", 32, {"codex"})
        idle = traffic.update(header, 34, {"codex"})
        self.assertEqual(idle["codex"], dict(down=0, up=0, received=100, sent=50))
        self.assertEqual(traffic.update(header, 43, {"codex"}), {})

    def test_live_backend_never_polls_disabled_source_or_ssh(self):
        self.path.write_text(self.start() + self.usage(6))
        helper = NativeBackend(sources=frozenset({"claude"}), cache_dir=self.root)
        self.addCleanup(helper.close)
        helper.activity = self.reader
        with patch.object(helper.traffic, "sample", side_effect=AssertionError):
            result = helper.handle(dict(action="report", report="mac-live", codex=True, traffic=True))
        self.assertEqual(result["sources"], {})
        self.assertEqual(self.reader.files, {})
