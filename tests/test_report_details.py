"""No external traffic, identities or private account files."""
import json
from types import SimpleNamespace
import unittest

from activity_reader import Response
from local_performance import Tool, ToolTimeline
from local_prices import BUNDLED
from report_details import SECTIONS, Details, selection
from report_preview import PreviewWindow
from tests.test_report_preview import synthetic_sample


class ReportDetailTests(unittest.TestCase):
    def test_active_intervals_cover_each_millisecond_once_across_windows(self):
        details = Details(SECTIONS)
        key = ("kimi-k3", "codex")
        details.tick(106, BUNDLED)
        for end, duration in [(105, 2000), (102, 2000), (101, 500), (105, 2000)]:
            details._interval("one", key, end, duration)
        self.assertEqual(details.stats[key]["activeMs"], 4000)
        details.clear()
        details.tick(110, BUNDLED)
        details._interval("one", key, 104, 3000)  # Only [102, 103] is new.
        details._interval("one", key, 106, 2000)
        details._interval("two", key, 106, 2000)
        self.assertEqual(details.stats[key]["activeMs"], 4000)
        details.tick(1200, BUNDLED)
        self.assertFalse(details.covered)

    def test_three_machines_no_duplicates_no_custom_strings(self):
        value = synthetic_sample(SECTIONS)
        extra = value["previewDetails"]
        self.assertEqual(value["connected"], 3)
        self.assertEqual([r["source"] for r in extra["sources"]], ["codex", "claudeCode"])
        model, = extra["models"]
        self.assertEqual((model["id"],model["generating"],model["requests"]), ("unknown",3,3))
        self.assertEqual([r["requests"] for r in model["harnessRequests"]], [2,1])
        for key in ("requests","output","measuredOutput","measuredMs"):
            self.assertEqual(model[key], value["frame"]["delta"][key])
        self.assertEqual(extra["cost"]["unpricedRequests"],3)
        self.assertEqual(extra["cost"]["knownShare"],0)
        self.assertEqual(sum(s["n"] for s in model["perfStats"]), 3)
        self.assertEqual(sum(s["live"]["outputTokS"] for s in extra["sources"]),122)
        for secret in ("secret","private","hidden","sessionId","traffic","tokenUsage","hardware","hostname"):
            self.assertNotIn(secret, json.dumps(extra))

    def test_disabled_fields_preserve_minimal_report_and_dependents_require_models(self):
        self.assertEqual(selection(["effort","harness","acceleration","performance","traffic",{}]),set())
        self.assertNotIn("previewDetails", synthetic_sample(["quotas"]))
        for name in ["sources","models","cost"]:
            data = synthetic_sample([name])["previewDetails"]
            self.assertEqual(list(data),[name])
            if name == "models":
                self.assertEqual(set(data[name][0]), {"id","sources","requests","output","measuredOutput","measuredMs","generating"})

    def test_last_turn_cannot_relabel_prior_modes_and_usage(self):
        preview = PreviewWindow("local", SECTIONS)
        details = preview.details
        details.tick(200, BUNDLED)
        session = SimpleNamespace(identity="private", source="codex", model="gpt-6.1-sol",
                                  chatgpt_review=False, tools=ToolTimeline())
        for i,(tier,effort) in enumerate([("priority","xhigh"),("superfast","high"),("privateTier","privateEffort")]):
            preview._add(session,Response(190+i,191+i,100,30,"custom/gpt-6.1-sol",tier,
                                         cached=80, reasoning=10, first=190+i+.25, effort=effort, recorded_tier=True))
        details.agent(session,"generating",12,52,0,[],180)
        extra = details.report()
        model, = extra["models"]
        self.assertEqual(model["id"],"gpt-6.1-sol")
        self.assertEqual({m["mode"] for m in model["modeUsage"]},
                         {"fast","ultrafast","xhigh","high","unknown"})
        for kind in ("effort","serviceTier"):
            self.assertEqual(sum(m["requests"] for m in model["modeUsage"] if m["kind"]==kind),3)
        self.assertNotIn("private",json.dumps(extra))
        self.assertEqual(model["perfStats"][0]["latencyBins"],[(5,3)])
        self.assertGreater(model["deltaMicroUsd"],0)
        preview._clear(201)
        details.tick(201,BUNDLED)
        self.assertEqual(details.report()["models"],[])

    def test_only_finished_tools_once_with_no_name_or_call_id(self):
        details = Details(SECTIONS)
        tools = ToolTimeline()
        tools.calls["secret-key"] = Tool(19, 8, 20, True)
        session = SimpleNamespace(identity="session",source="desktop",model="claude-opus-5",tools=tools)
        for now in [20,21]:
            details.tick(now,BUNDLED)
            details.agent(session,"tools",0,0,0,[],15)
        row, = details.report()["models"][0]["perfStats"]
        self.assertEqual((row["toolN"],row["toolFailed"],row["source"]), (1,1,"claudeDesktop"))
        self.assertNotIn("secret-key",json.dumps(details.report()))
        details.clear()
        details.tick(22,BUNDLED)
        details.agent(session,"tools",0,0,0,[],15)
        self.assertEqual(details.report()["models"][0]["perfStats"],[])

    def test_other_groups_keep_request_and_cost_attribution(self):
        preview = PreviewWindow("local",SECTIONS)
        preview.details.tick(300,BUNDLED)
        session = SimpleNamespace(identity="a",source="codex",chatgpt_review=False)
        for model in sorted(BUNDLED.ids)[:20]:
            preview._add(session, Response(296,298,40,9,model,"standard"))
        data = preview.details.report()
        self.assertEqual(len(data["models"]),16)
        self.assertEqual(data["models"][-1]["id"],"other")
        self.assertEqual(data["models"][-1]["requests"],5)
        self.assertEqual(sum(m["output"] for m in data["models"]),180)
