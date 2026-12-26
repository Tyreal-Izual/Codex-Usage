from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import tempfile
import unittest

from unittest.mock import patch

from live_worker import Stream
from local_performance import performance
from local_activity import LocalActivity
from local_prices import api_estimate
from ssh_live import Snapshot


class NeonBoardTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.now = (datetime.now() - timedelta(days=1)).replace(hour=12, minute=0, second=0, microsecond=0).timestamp()
        (self.root/"sessions").mkdir()
        (self.root/"projects").mkdir()
        self.reader = LocalActivity(self.root,self.root)
        self.sources = {"codex","claude"}

    def event(self, lag, kind, **fields):
        timestamp = datetime.fromtimestamp(self.now-lag,timezone.utc).isoformat()
        return json.dumps(dict(timestamp=timestamp,type=kind,**fields)) + "\n"

    def write_codex(self, name, tokens, parent=None):
        u = dict(output_tokens=tokens,reasoning_output_tokens=30,input_tokens=100)
        (self.root/"sessions"/(name+".jsonl")).write_text(
            self.event(4,"session_meta",payload=dict(id=name,parent_thread_id=parent,cwd="/private/test"))+
            self.event(4,"turn_context",payload=dict(model="gpt-6.1-sol"))+
            self.event(3,"event_msg",payload=dict(type="task_started"))+
            self.event(0,"token_usage_record",payload=dict(response_id=name,usage=u)))

    def test_off_by_default_compact_board_scope_and_dedup(self):
        self.write_codex("root",60)
        self.write_codex("child",30,"root")
        (self.root/"projects"/"d.jsonl").write_text(
            self.event(3,"api-request",entrypoint="claude-desktop")+
            self.event(0,"assistant",message=dict(id="c",model="claude-opus-5",stop_reason="end_turn",
                                                 usage=dict(output_tokens=90))))
        plain = self.reader.snapshot(self.sources,now=self.now,compact=True)
        self.assertNotIn("board",plain)
        self.assertNotIn("agents",plain)
        all_data = self.reader.snapshot(self.sources,now=self.now,board="all",compact=True)
        self.assertNotIn("history",all_data)
        self.assertEqual(plain["sources"],all_data["sources"])
        board=all_data["board"]
        self.assertEqual(board["peak"],60)
        self.assertEqual(board["speed"],60)
        self.assertEqual(board["thinking"],20)
        self.assertEqual(len(board["agents"]),3)
        cx = self.reader.snapshot(self.sources,now=self.now,board="codex")["board"]
        self.assertEqual(cx["speed"],30)
        self.assertEqual(cx["peak"],30)
        self.assertAlmostEqual(cx["spend"],(api_estimate("gpt-6.1-sol",100,0,60)+api_estimate("gpt-6.1-sol",100,0,30))/3)
        parent=next(a for a in cx["agents"] if not a["parent"])
        child=next(a for a in cx["agents"] if a["parent"])
        self.assertEqual(parent["id"],child["parent"])
        cc=self.reader.snapshot(self.sources,now=self.now,board="claude")["board"]
        self.assertEqual(cc["speed"],30)
        self.assertEqual(cc["agents"][0]["source"],"desktop")
        rest=self.reader.snapshot(self.sources,now=self.now+610, board="codex")["board"]
        self.assertEqual(rest["speed"],0)
        self.assertEqual(len(rest["agents"]),1)
        self.assertEqual(rest["agents"][0]["phase"],"idle")

    def test_menu_and_cockpit_share_one_score_per_agent_per_snapshot(self):
        self.write_codex("root", 60)
        with patch("local_activity.performance", wraps=performance) as measure:
            for tick in range(2):
                sample = self.reader.snapshot(self.sources, now=self.now + tick, board="all")
                self.assertEqual(measure.call_count, tick + 1)
                self.assertEqual(sample["agents"][0]["performance"].get("score"),
                                 sample["board"]["agents"][0]["score"])

    def test_compact_details_only_for_selected_contributor_and_no_fake_zero(self):
        self.write_codex("root", 90)
        self.write_codex("child", 30, "root")
        def board(t, detail=None):
            return self.reader.snapshot(self.sources, now=self.now+t, board="all", compact=True, detail=detail)["board"]
        sample = board(0)
        self.assertNotIn("performance", json.dumps(sample))
        selected = sample["agents"][0]["id"]
        self.assertEqual([a["id"] for a in board(0, selected)["agents"] if "performance" in a], [selected])
        with (self.root / "sessions/root.jsonl").open("a") as f:
            f.write(self.event(-4, "event_msg", payload=dict(type="task_started")))
        active = board(7)
        self.assertGreater(active["speed"], 0)
        self.assertIsNone(active["spend"])

    def test_partial_cost_in_a_single_session_keeps_the_priced_lower_bound(self):
        events = []
        for i, model in enumerate(("claude-opus-5", "unknown-model")):
            events.append(self.event(2-i, "api-request", entrypoint="cli"))
            events.append(self.event(1-i, "assistant", message=dict(id=str(i), model=model, stop_reason="end_turn",
                                                                   usage=dict(output_tokens=90))))
        (self.root / "projects" / "mixed.jsonl").write_text("".join(events))
        data = self.reader.snapshot(self.sources, now=self.now, compact=True, orbs=["code"], orb_metrics=True)
        row = data["sources"]["claude"]
        self.assertTrue(row["unpricedRate"])
        self.assertAlmostEqual(row["spend"], api_estimate("claude-opus-5", 0, 0, 90) / 3)

    def test_only_requested_metrics_are_computed_and_shared_with_cockpit(self):
        self.write_codex("root", 60)
        (self.root / "projects" / "c.jsonl").write_text(
            self.event(3, "api-request", entrypoint="cli") +
            self.event(0, "assistant", message=dict(id="c", model="claude-opus-5",
                                                   stop_reason="end_turn", usage=dict(output_tokens=90))))
        with patch("local_activity.performance", wraps=performance) as score:
            data = self.reader.snapshot(self.sources, now=self.now, compact=True,
                                        orbs=["code", "codex"], orb_metrics={"cost": ["codex"]})
            self.assertEqual(score.call_count, 0)
            self.assertIn("spend", data["sources"]["codex"])
            self.assertNotIn("spend", data["sources"]["claude"])
            data = self.reader.snapshot(self.sources, now=self.now, board="codex", compact=True,
                                        orbs=["code", "codex"], orb_metrics={"performance": ["codex"]})
            self.assertEqual(score.call_count, 1)
            self.assertEqual(data["sources"]["codex"]["thinking"], 10)
            self.assertNotIn("spend", data["sources"]["codex"])
            self.assertNotIn("thinking", data["sources"]["claude"])

    def test_floating_scopes_have_independent_peaks_and_no_agent_payload(self):
        self.write_codex("root", 60)
        for i, entry in enumerate(("claude-desktop", "cli")):
            (self.root / "projects" / f"{i}.jsonl").write_text(
                self.event(3+10*i, "api-request", entrypoint=entry) +
                self.event(10*i, "assistant", message=dict(id=str(i), model="claude-opus-5",
                    stop_reason="end_turn", usage=dict(output_tokens=90+30*i))))
        names = ["all","codex","code","desktop","codex+code","codex+desktop","claude"]
        result = self.reader.snapshot(self.sources, now=self.now, compact=True, orbs=names, orb_metrics=True)
        self.assertEqual(result["orbPeaks"], {"all":50,"codex":20,"code":40,"desktop":30,
                                              "codex+code":40,"codex+desktop":50,"claude":40})
        self.assertNotIn("agents", result)
        self.assertNotIn("board", result)
        self.assertNotIn("mock", result)
        self.assertEqual(result["sources"]["codex"]["thinking"], 10)
        self.assertGreater(result["sources"]["desktop"]["spend"], 0)
        off = self.reader.snapshot(self.sources, now=self.now, compact=True)
        self.assertNotIn("orbPeaks", off)
        self.assertNotIn("spend", off["sources"]["codex"])

    def test_remote_links_are_opaque_and_only_requested_when_needed(self):
        self.write_codex("sensitive-parent",90)
        self.write_codex("child",30,"sensitive-parent")
        stream=Stream(self.root,self.root,"lab")
        first=stream.read(self.sources,self.now-3600)
        self.assertNotIn('"parent"',json.dumps(first))
        state=Snapshot().apply("lab",self.sources,first,self.now)
        diff=stream.read(self.sources,self.now-3600,board=True)
        self.assertEqual(len(diff["files"]),1)
        self.assertIn('"parent"',json.dumps(diff))
        self.assertNotIn("sensitive-parent",json.dumps(diff))
        state=state.apply("lab",self.sources,diff,self.now)
        mixed=self.reader.snapshot(self.sources,now=self.now,remote={"lab":state},board="all")
        self.assertEqual(mixed["speed"],40)
        self.assertEqual(mixed["board"]["speed"],40)
        self.assertEqual(len(mixed["board"]["agents"]),2)
        disabled=stream.read(self.sources,self.now-3600,board=False)
        self.assertNotIn('"parent"',json.dumps(disabled))
