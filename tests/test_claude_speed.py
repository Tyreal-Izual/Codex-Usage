"""Synthetic Claude multi-block replies, using interval and counter observations only."""
import json
from datetime import datetime, timedelta
from pathlib import Path
import tempfile
import unittest

from activity_reader import Session
from history_worker import inventory
from live_worker import Stream
from local_activity import LocalActivity, indexed_responses
from local_prices import BUNDLED
from report_preview import PreviewWindow
from ssh_history import decode_file
from ssh_live import Snapshot, response
from tests.test_report_preview import event
from usage_history import UsageHistory


class ClaudeSpeedTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.path = self.root / "projects" / "agent.jsonl"
        self.path.parent.mkdir()
        self.path.touch()
        self.t = (datetime.now() - timedelta(days=2)).replace(
            hour=12, minute=0, second=0, microsecond=0).timestamp()
        self.live = LocalActivity(self.root, self.root)

    def request(self, at, **fields):
        return event(self.t + at, "api-request", sessionId="thread", **fields)

    def block(self, at, key, n, kind, tag="", stop="tool_use", **fields):
        block = dict(type=kind)
        if kind == "tool_use":
            block.update(id=tag, name="Agent" if tag == "child" else "Read")
        elif kind == "text":
            block["text"] = tag
        return event(self.t + at, "assistant", sessionId="thread", requestId="r"+key,
                     perTurnEffort="xhigh", message=dict(id=key, model="claude-opus-5-6",
                     content=[block], stop_reason=stop, usage=dict(input_tokens=30, output_tokens=n)), **fields)

    def append(self, *lines):
        with self.path.open("a") as f:
            f.writelines(lines)

    def sample(self, at, **kwargs):
        return self.live.snapshot({"claude"}, now=self.t+at, board="all", orbs=["code"], **kwargs)

    def test_full_interval_and_waiting_parent_no_phantom_972(self):
        self.append(self.request(0), self.block(1.160, "a", 1128, "thinking"),
                    self.block(1.623, "a", 1128, "text", "private"),
                    self.block(3.885, "a", 1128, "tool_use", "tool1"),
                    self.block(8.059, "a", 1128, "tool_use", "tool2"))
        done = self.sample(8.059)
        self.assertAlmostEqual(done["speed"], 1128/8.059, places=4)
        self.assertAlmostEqual(done["average"], 1128/8.059, places=4)
        self.assertAlmostEqual(done["peak"], 1128/8.059, places=4)
        self.assertEqual(done["sources"]["claude"]["requests"], 1)
        self.append(event(self.t+8.3, "user", message=dict(content=[dict(type="tool_result", tool_use_id="tool1")])))
        waiting = self.sample(15)
        self.assertEqual((waiting["speed"], waiting["generating"], waiting["estimated"]), (0, 0, False))
        self.append(self.request(16))
        active = self.sample(20)
        self.assertAlmostEqual(active["speed"], 1128/8.059, places=4)
        self.assertTrue(active["agents"][0]["estimated"])
        self.assertTrue(active["board"]["agents"][0]["estimated"])

    def test_group_no_phantom_1285_and_no_suppression_of_explicit_parallel_request(self):
        self.append(self.request(0), self.block(1.160, "a", 1128, "thinking"),
                    self.block(8.059, "a", 1128, "tool_use", "one"),
                    self.request(196.566), self.block(198.617, "b", 1753, "thinking"),
                    self.block(209.825, "b", 1753, "tool_use", "child"),
                    event(self.t+212.158,"user",sessionId="thread",message=dict(content=[
                        dict(type="tool_result",tool_use_id="other")])))
        child = self.path.parent / "subagents" / "agent.jsonl"
        child.parent.mkdir()
        child.write_text(self.request(212.143, isSidechain=True, agentId="c")
                         + self.block(213.195,"c",824,"tool_use","one")
                         + self.block(214.957,"c",824,"tool_use","two")
                         + self.request(216.077) + self.block(243.884,"d",10362,"thinking",stop="end_turn")
                         + self.block(253.867,"d",10362,"text","answer",stop="end_turn")
                         + self.request(253.884))
        view = self.sample(258.638)
        expected = (824+10362)/(2.814+37.790)
        self.assertAlmostEqual(view["speed"], expected, places=4)
        self.assertEqual(view["generating"], 1)
        parent, = [a for a in view["board"]["agents"] if not a["parent"]]
        self.assertEqual(parent["speed"], 0)
        self.assertFalse(parent["estimated"])
        self.assertEqual(view["sources"]["claude"]["requests"], 4)
        self.append(self.request(259))
        self.assertAlmostEqual(self.sample(263)["speed"], expected+2881/(8.059+13.259), places=4)

    def test_thinking_is_not_a_completed_timing_sample_and_replays_cannot_extend_it(self):
        self.append(self.request(0), self.block(1, "a", 1000, "thinking"))
        self.assertEqual(self.sample(1)["speed"], 0)
        self.append(self.block(2, "a", 1000, "text", "thinking fragment"))
        self.assertEqual(self.sample(2)["speed"], 0)
        self.append(self.block(10, "a", 1000, "tool_use", "x"))
        self.assertAlmostEqual(self.sample(10)["speed"], 100)
        self.append(self.block(20, "a", 1000, "tool_use", "x"), self.request(21),
                    self.block(23, "a", 1000, "tool_use", "late"))
        data = self.sample(25)
        self.assertEqual(data["generating"], 1)
        self.assertAlmostEqual(data["speed"], 100)
        self.assertEqual(data["sources"]["claude"]["output"], 1000)

    def test_remote_incremental_patch_and_history_use_same_timing_without_moving_day(self):
        start = 43200-4
        self.append(self.request(start), self.block(start+1,"a",1200,"thinking",stop="end_turn"))
        stream = Stream(self.root,self.root,"device")
        snap = Snapshot().apply("device",{"claude"},stream.read({"claude"},self.t),self.t+start+1)
        self.append(self.block(start+10,"a",1200,"text","private text",stop="end_turn"))
        frame = stream.read({"claude"},self.t)
        self.assertNotIn("private text",json.dumps(frame))
        snap = snap.apply("device",{"claude"},frame,self.t+start+10,skew=0.5)
        row, = next(iter(snap.files.values())).responses.values()
        self.assertEqual(row.duration, 10)
        self.assertEqual(row.end,self.t+start+1-.5)
        self.assertEqual(row.finished,self.t+start+10-.5)
        history = UsageHistory(self.root,self.root,self.root)
        first = datetime.fromtimestamp(self.t).date().isoformat()
        report = history.report({"claude"},BUNDLED,first,force=True)
        record, = report["rows"]
        self.assertEqual((record["day"],record["requests"],record["output"],record["seconds"]),(first,1,1200,10))
        remote = inventory(history.roots,{"claude"},self.t,"device",{})["files"]
        mirror = [decode_file(k,v,{"claude"}) for k,v in remote.items()]
        _, merged = next(iter(indexed_responses([*history.files.values(),*mirror]).values()))
        self.assertEqual(merged.duration,10)
        self.assertEqual(self.sample(start+10)["sources"]["claude"]["requests"],0)

    def test_report_timing_and_performance_are_counted_once_across_poll_boundaries(self):
        preview = PreviewWindow("fixture", {"models","performance","sources","cost"})
        def poll(t):
            self.sample(t)
            return preview.sample(self.live, {}, self.t+t, t)
        poll(0)
        self.append(self.request(.1), self.block(1,"m",600,"thinking",stop="end_turn"))
        poll(2)
        self.append(self.block(4.1,"m",600,"text","final",stop="end_turn"))
        report = poll(5)
        delta = report["frame"]["delta"]
        self.assertEqual((delta["requests"],delta["output"],delta["measuredMs"]),(1,600,4000))
        stats, = report["previewDetails"]["models"][0]["perfStats"]
        self.assertEqual((stats["n"],stats["outputSum"],stats["durationMsSum"]),(1,600,4000))
        self.assertEqual(report["live"]["outputTokS"],105)
        self.append(self.block(7,"m",600,"text","final",stop="end_turn"))
        self.assertFalse(any(poll(10)["frame"]["delta"].values()))

    def test_thinking_and_text_in_different_windows_report_one_complete_sample(self):
        preview = PreviewWindow("split", {"models", "performance", "sources"})
        def poll(t):
            self.sample(t)
            return preview.sample(self.live, {}, self.t+t, t)
        poll(0)
        self.append(self.request(1), self.block(2, "m", 800, "thinking", stop="end_turn"))
        first = poll(5)
        self.assertEqual(first["frame"]["delta"]["requests"], 0)
        self.append(self.block(9, "m", 800, "text", "final", stop="end_turn"))
        final = poll(10)
        delta = final["frame"]["delta"]
        self.assertEqual((delta["requests"], delta["output"], delta["measuredOutput"], delta["measuredMs"]),
                         (1, 800, 800, 8000))
        self.assertEqual(final["previewDetails"]["models"][0]["perfStats"][0]["n"], 1)
        self.assertFalse(any(poll(15)["frame"]["delta"].values()))

    def test_missing_tail_falls_back_to_untimed_usage_once(self):
        preview = PreviewWindow("missing")
        self.sample(0)
        preview.sample(self.live, {}, self.t, 0)
        self.append(self.request(1), self.block(2, "m", 800, "thinking", stop="end_turn"))
        totals = []
        for t in range(5, 136, 5):
            self.sample(t)
            totals.append(preview.sample(self.live, {}, self.t+t, t)["frame"]["delta"])
        self.assertEqual(sum(d["requests"] for d in totals), 1)
        self.assertEqual(sum(d["output"] for d in totals), 800)
        self.assertEqual(sum(d["measuredMs"] for d in totals), 0)

    def test_legacy_delegation_and_parent_resume_without_explicit_api_markers(self):
        self.append(event(self.t, "user", message={"content": "fixture"}),
                    self.block(4, "m", 400, "tool_use", "child"),
                    event(self.t+5, "user", message={"content": [{"type": "tool_result", "tool_use_id": "other"}]}))
        self.assertEqual(self.sample(10)["speed"], 0)
        self.append(event(self.t+11, "user", message={"content": [{"type": "tool_result", "tool_use_id": "child"}]}))
        self.assertEqual(self.sample(15)["speed"], 100)

    def test_mirror_with_shorter_tail_cannot_replace_complete_timing(self):
        prefix = self.request(1) + self.block(2, "a", 1000, "thinking", stop="end_turn")
        self.append(prefix + self.block(11,"a",1000,"text","done", stop="end_turn"))
        self.path.with_name("copy.jsonl").write_text(prefix)
        view = self.sample(11)
        self.assertEqual(view["sources"]["claude"]["requests"], 1)
        self.assertAlmostEqual(view["speed"], 100)
        self.assertAlmostEqual(view["average"], 100)

    def test_ssh_accepts_legacy_timing_and_rejects_invalid_extensions(self):
        fields = [100, 102, 10, 90, "model", "", True, 101, None, 0, 0, 0]
        self.assertEqual(response(fields).duration, 2)
        self.assertEqual(response(fields + ["", False, {"timingEnd": 110}]).duration, 10)
        for bad in ({"timingEnd": 101}, {"timingEnd": True}, {"other": 111}, {"timingEnd": -1}):
            with self.assertRaises(ValueError):
                response(fields + ["", False, bad])

    def test_delayed_tool_completion_does_not_shift_billing_or_reactivate_idle(self):
        self.append(self.request(1), self.block(2, "m", 1000, "thinking"),
                    self.block(6, "m", 1000, "tool_use", "one"))
        initial = self.sample(6)
        self.append(self.block(11, "m", 1000, "tool_use", "two"))
        updated = self.sample(11)
        self.assertEqual(updated["sources"]["claude"]["cost"], initial["sources"]["claude"]["cost"])
        self.assertEqual(updated["sources"]["claude"]["requests"], 1)
        self.assertAlmostEqual(updated["speed"], 100)
        self.assertAlmostEqual(updated["peak"], 100)
        self.assertAlmostEqual(sum(updated["history"]), 1000)
        self.append(event(self.t+12, "system", subtype="turn_duration"),
                    self.block(16, "m", 1000, "tool_use", "late"))
        self.assertEqual(self.sample(16)["speed"], 0)

    def tool_result(self, at, tag, **fields):
        return event(self.t + at, "user", sessionId="thread",
                     message={"content": [{"type": "tool_result", "tool_use_id": tag}]}, **fields)

    def test_interleaved_result_keeps_the_reply_open_and_stops_the_estimate(self):
        self.append(event(self.t, "user", sessionId="thread", message={"content": "fixture"}),
                    self.block(.957, "a", 3901, "thinking"),
                    self.block(1.261, "a", 3901, "tool_use", "one"),
                    self.tool_result(1.279, "one"))
        first = self.sample(2)
        self.append(self.block(29.105, "a", 3901, "tool_use", "two"))
        active = self.sample(29.105)
        self.assertAlmostEqual(active["average"], 3901 / 29.105, places=4)
        self.assertAlmostEqual(active["speed"], 3901 / 29.105, places=4)
        self.assertEqual((active["tools"], active["generating"], active["estimated"]), (1, 0, False))
        self.assertEqual(active["sources"]["claude"]["cost"], first["sources"]["claude"]["cost"])
        self.assertEqual(active["sources"]["claude"]["requests"], 1)
        self.assertEqual(active["sources"]["claude"]["output"], 3901)
        self.assertEqual(self.sample(34)["speed"], 0)
        self.append(self.tool_result(35, "two"), self.block(40, "b", 100, "text", "done", stop="end_turn"))
        after = self.sample(40)
        self.assertEqual(after["sources"]["claude"]["requests"], 2)
        self.assertEqual(after["sources"]["claude"]["output"], 4001)
        self.assertEqual(after["agents"][0]["performance"]["calls"], 2)
        self.assertAlmostEqual(after["average"], 4001 / 34.105, places=4)

    def test_tool_result_preserves_identity_but_a_new_prompt_or_request_closes_it(self):
        for boundary in (event(self.t+5, "user", message={"content": "next"}), self.request(5),
                         self.block(5, "b", 5, "text", "next", stop="end_turn")):
            with self.subTest(boundary=boundary):
                self.path.write_text(event(self.t, "user", message={"content": "fixture"})
                                     + self.block(1, "a", 100, "tool_use", "one")
                                     + self.tool_result(2, "one")
                                     + self.block(4, "a", 100, "tool_use", "two")
                                     + boundary + self.block(8, "a", 100, "tool_use", "stale"))
                s = Session(self.path, "claude", self.t)
                s.read(self.path.stat())
                self.assertEqual(s.responses["a"].duration, 4)
                self.assertNotIn("stale", s.tools.calls)
                self.assertNotEqual(s.phase, "tools")

    def test_legacy_interleaving_patches_ssh_and_report_once(self):
        stream = Stream(self.root, self.root, "fixture")
        preview = PreviewWindow("tools", {"models", "performance", "sources", "cost"})
        state = Snapshot()
        def poll(at):
            nonlocal state
            state = state.apply("lab", {"claude"}, stream.read({"claude"}, self.t), self.t+at)
            self.sample(at, remote={"lab": state})
            return preview.sample(self.live, {"lab": state}, self.t+at, at)
        poll(0)
        self.append(event(self.t+1, "user", sessionId="thread", message={"content": "fixture"}),
                    self.block(2, "a", 3901, "tool_use", "one"), self.tool_result(3, "one"))
        for t in range(5, 30, 5):
            early = poll(t)
            self.assertEqual(early["live"]["outputTokS"], 0)
            self.assertFalse(any(early["frame"]["delta"].values()))
        self.append(self.block(29, "a", 3901, "tool_use", "two"))
        report = poll(30)
        remote, = state.files.values()
        self.assertEqual((remote.phase, remote.start), ("tools", 0))
        self.assertEqual(len(remote.responses), 1)
        delta = report["frame"]["delta"]
        self.assertEqual((delta["requests"], delta["output"], delta["measuredMs"]), (1, 3901, 28000))
        self.assertEqual(report["live"]["estimatedShare"], 0)
        stats, = report["previewDetails"]["models"][0]["perfStats"]
        self.assertEqual((stats["n"], stats["durationMsSum"]), (1, 28000))

        self.assertFalse(any(poll(35)["frame"]["delta"].values()))

    def test_tool_annotation_and_replayed_calls_do_not_break_the_timing_span(self):
        for marked in (True, False):
            with self.subTest(api_request=marked):
                s = Session(self.path, "claude", self.t)
                start = self.request(0) if marked else event(self.t, "user", message={"content": "fixture"})
                self.path.write_text(start + self.block(1, "a", 500, "tool_use", "one")
                                     + self.tool_result(2, "one")
                                     + event(self.t+2, "user", isMeta=True,
                                             message={"content": [{"type": "text", "text": "annotation"}]})
                                     + self.block(5, "a", 500, "tool_use", "two")
                                     + self.block(8, "a", 500, "tool_use", "one"))
                s.read(self.path.stat())
                self.assertEqual(s.responses["a"].duration, 5)
                self.assertEqual(len(s.tools.calls), 2)
                self.assertEqual((s.phase, s.start), ("tools", 0))

    def test_last_tool_result_starts_next_legacy_reply_without_adding_tool_wait(self):
        self.append(event(self.t, "user", message={"content": "fixture"}),
                    self.block(2, "a", 100, "tool_use", "one"), self.tool_result(8, "one"))
        first = self.sample(9)
        self.assertEqual(first["sources"]["claude"]["requests"], 1)
        self.assertEqual(first["sources"]["claude"]["output"], 100)
        self.append(self.block(12, "b", 200, "text", "answer", stop="end_turn"))
        final = self.sample(12)
        self.assertEqual((final["average"], final["speed"]), (50, 50))
        self.assertEqual(final["sources"]["claude"]["requests"], 2)

    def test_interruption_or_tool_ending_the_turn_blocks_late_continuation(self):
        for end in (self.tool_result(2, "one", toolEndsTurn=True),
                    event(self.t+2, "user", message={"content": "[Request interrupted by user]"})):
            s = Session(self.path, "claude", self.t)
            self.path.write_text(event(self.t, "user", message={"content": "fixture"})
                                 + self.block(1, "a", 100, "tool_use", "one") + end
                                 + self.block(10, "a", 100, "tool_use", "two"))
            s.read(self.path.stat())
            self.assertEqual((s.phase, s.responses["a"].duration), ("idle", 1))

    def test_slow_mirror_cannot_publish_the_first_tool_as_a_complete_reply(self):
        stream = Stream(self.root, self.root, "fixture")
        preview = PreviewWindow("mirror", {"models", "performance"})
        state = Snapshot()

        def poll(t, sync=True):
            nonlocal state
            if sync:
                state = state.apply("lab", {"claude"}, stream.read({"claude"}, self.t), self.t+t)
            self.sample(t, remote={"lab": state})
            return preview.sample(self.live, {"lab": state}, self.t+t, t)

        poll(0)
        self.append(event(self.t+.1, "user", sessionId="thread", message={"content": "fixture"}),
                    self.block(.9, "a", 3901, "thinking"),
                    self.block(1.361, "a", 3901, "tool_use", "one"))
        poll(1.37)
        self.append(self.tool_result(1.38, "one"))
        early = poll(5, sync=False)
        self.assertEqual(early["live"]["outputTokS"], 0)
        self.assertFalse(any(early["frame"]["delta"].values()))
        for t in (10, 20):
            poll(t)
        self.append(self.block(29.205, "a", 3901, "tool_use", "two"))
        delta = poll(30, sync=False)["frame"]["delta"]
        self.assertEqual((delta["requests"], delta["output"], delta["measuredMs"]), (1, 3901, 29105))
        self.assertFalse(any(poll(35)["frame"]["delta"].values()))

    def test_interleaved_tool_across_midnight_keeps_one_closed_day_after_restart(self):
        midnight = self.t + 43200
        self.append(event(midnight-10, "user", sessionId="thread", message={"content": "fixture"}),
                    self.block(43192, "a", 3901, "tool_use", "one"), self.tool_result(43193, "one"))
        first = datetime.fromtimestamp(self.t).date().isoformat()

        def read():
            history = UsageHistory(self.root, self.root, self.root)
            row, = history.report({"claude"}, BUNDLED, first, force=True)["rows"]
            self.assertEqual((row["day"], row["requests"], row["output"]), (first, 1, 3901))
            return row

        before = read()
        self.append(self.block(43219, "a", 3901, "tool_use", "two"))
        after = read()
        self.assertEqual((before["seconds"], after["seconds"]), (2, 29))
        self.assertEqual(after["cost"], before["cost"])
        self.assertEqual(read(), after)
