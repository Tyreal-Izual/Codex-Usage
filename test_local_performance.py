"""Per-agent performance samples, without reading real sessions."""
import json
import unittest

from local_activity import Response, Session
from local_performance import ToolTimeline, active_time, performance
from pathlib import Path


class PerformanceTests(unittest.TestCase):
    def responses(self, count):
        return [Response(1000-i*10, 1006-i*10, 1000, 300, "model", None,
                         first=1005-i*10, cached=950, reasoning=120) for i in range(count)]

    def test_reference_level_and_minimum_sample(self):
        tools = ToolTimeline()
        self.assertNotIn("score", performance(self.responses(2), tools, 1010))
        result = performance(self.responses(3), tools, 1010)
        self.assertAlmostEqual(result["score"], 1000)
        self.assertEqual(set(result["metrics"]), {"latency", "output", "cache", "thinking"})
        self.assertEqual(performance(self.responses(25), tools, 1010)["samples"], 20)
        self.assertNotIn("score", performance(self.responses(25), tools, 2900))

    def test_sample_missing_metrics_does_not_penalize(self):
        rows = self.responses(4)
        for row in rows:
            row.first, row.cached, row.reasoning = 0, None, 0
            row.output = 600
        result = performance(rows, ToolTimeline(), 1010)
        self.assertEqual(list(result["metrics"]), ["output"])
        self.assertAlmostEqual(result["score"], 2000)
        self.assertEqual(active_time([(30, 34), (3, 7), (5, 9), (6, 7)]), 10)

    def test_tool_pairs_and_private_arguments(self):
        tools = ToolTimeline()
        for key, code in enumerate([1, 0, 0, None]):
            tools.consume(dict(type="function_call", call_id=str(key), name="shell",
                               arguments="sensitive command"), 991 + key)
            output = json.dumps({"exit_code": code, "output": "private file contents"})
            tools.consume(dict(type="function_call_output", call_id=str(key), output=output), 991.4 + key)
            tools.consume(dict(type="function_call_output", call_id=str(key), output='{"exit_code":1}'), 993 + key)
        result = performance(self.responses(4), tools, 1010)
        self.assertEqual((result["distinct"], result["fixed"], result["failed"], result["known"]), (1, 1, 1, 3))
        self.assertAlmostEqual(result["metrics"]["success"]["value"], 2/3)
        self.assertAlmostEqual(result["metrics"]["duration"]["value"], 400)
        self.assertNotIn("sensitive", str(tools.calls))
        self.assertNotIn("private", json.dumps(result))
        self.assertEqual(len(result["metrics"]), 7)

    def test_claude_success_without_is_error_and_explicit_failures(self):
        tools = ToolTimeline()
        for i in range(12):
            tools.consume(dict(type="tool_use", id=str(i), name="Read" if i % 2 else "Edit"), 981+i)
            result = dict(type="tool_result", tool_use_id=str(i))
            if i >= 9:
                result["is_error"] = True
            tools.consume(result, 981.5+i)
        result = performance(self.responses(4), tools, 1010)
        self.assertEqual((result["known"], result["failed"]), (12, 3))
        self.assertEqual(result["metrics"]["success"]["value"], 0.75)

    def test_codex_unmarked_results_stay_unknown(self):
        tools = ToolTimeline()
        for kind in ("function_call", "custom_tool_call"):
            tools.consume(dict(type=kind, call_id=kind), 990)
            tools.consume(dict(type=kind + "_output", call_id=kind, output="done"), 991)
            self.assertIsNone(tools.calls[kind].failed)
        result = performance(self.responses(4), tools, 1010)
        self.assertEqual(result["known"], 0)
        self.assertNotIn("success", result["metrics"])

    def test_claude_stream_uses_first_part_and_records_tool_error(self):
        s = Session(Path("sample"), "claude", 1)
        s.claude(dict(type="user", message={}), 100)
        msg = dict(id="x", model="demo", usage=dict(input_tokens=22, output_tokens=3))
        s.claude(dict(type="assistant", message=msg), 101)
        msg.update(stop_reason="tool_use", content=[dict(type="tool_use", name="Read", id="one")])
        s.claude(dict(type="assistant", message=msg), 104)
        s.claude(dict(type="user", message=dict(content=[dict(type="tool_result", tool_use_id="one", is_error=True)])), 105)
        self.assertEqual(s.responses["x"].first, 101)
        self.assertEqual(s.responses["x"].duration, 4)
        self.assertTrue(s.tools.calls["one"].failed)
