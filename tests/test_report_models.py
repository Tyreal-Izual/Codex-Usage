"""Synthetic v1 reporting windows. No account data, remote access or public transport."""
from datetime import datetime, timedelta
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from activity_reader import Response, Session
from live_worker import Stream
from local_activity import LocalActivity
from local_prices import BUNDLED
from native_backend import NativeBackend
from report_details import SECTIONS, Details
from report_preview import PreviewWindow
from ssh_live import Snapshot
from tests.test_report_preview import event


class ModelWindowTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.start = (datetime.now() - timedelta(days=2)).replace(hour=12, minute=0, second=0).timestamp()
        self.sources = frozenset(("codex", "claude"))
        self.activity = LocalActivity(self.root, self.root)
        self.codex = self.root / "sessions" / "private.jsonl"
        self.claude = self.root / "projects" / "private.jsonl"
        self.archive = self.root / "archived_sessions" / "mirror.jsonl"
        for path in (self.codex, self.claude, self.archive):
            path.parent.mkdir()
            path.touch()
        self.remote = Stream(self.root, self.root, "lab")
        self.snapshot = Snapshot()
        self.preview = PreviewWindow("offline", SECTIONS)

    def poll(self, seconds, limit=16):
        now = self.start + seconds
        frame = self.remote.read(self.sources, self.start - 100)
        self.snapshot = self.snapshot.apply("lab", self.sources, frame, now)
        remote = {"lab": self.snapshot}
        self.activity.snapshot(self.sources, now=now, remote=remote, compact=True)
        return self.preview.sample(self.activity, remote, now, tick=seconds, max_models=limit)

    def append(self, models, at):
        with self.codex.open("a") as c, self.claude.open("a") as a:
            for model in models:
                key = "private-" + model
                alias = BUNDLED.lookup[model].get("aliases", [model])[0]
                # Equal request IDs in two independent clients, mirrored through SSH.
                c.write(event(self.start+at, "turn_context", payload=dict(model="secret-route/"+model)))
                c.write(event(self.start+at, "token_usage_record", payload=dict(response_id=key,
                              usage=dict(input_tokens=20, output_tokens=3))))
                c.write(event(self.start+at, "event_msg", payload=dict(type="task_complete")))
                for stop, tokens in [(None, 2), ("end_turn", 4)]:
                    a.write(event(self.start+at, "assistant", message=dict(id=key, model=alias, stop_reason=stop,
                                  usage=dict(input_tokens=30, output_tokens=tokens))))
        self.archive.write_bytes(self.codex.read_bytes())

    def assert_totals(self, result, count):
        details = result["previewDetails"]
        models = details["models"]
        self.assertEqual(len(models), len({m["id"] for m in models}))
        self.assertNotIn("private-", json.dumps(result))
        self.assertNotIn("secret-route", json.dumps(result))
        self.assertEqual(result["frame"]["delta"]["requests"], count * 2)
        self.assertEqual(result["frame"]["delta"]["input"], count * 50)
        self.assertEqual(result["frame"]["delta"]["output"], count * 7)
        self.assertEqual(details["cost"]["unpricedRequests"], 0)
        for field in ("requests", "output", "measuredOutput", "measuredMs"):
            self.assertEqual(sum(m[field] for m in models), result["frame"]["delta"][field])
            self.assertEqual(sum(s["delta"][field] for s in details["sources"]), result["frame"]["delta"][field])
        amount = details["cost"]["deltaMicroUsd"]
        self.assertEqual(sum(m["deltaMicroUsd"] for m in models), amount)
        self.assertEqual(sum(s["cost"]["deltaMicroUsd"] for s in details["sources"]), amount)
        for model in models:
            self.assertEqual(sum(h["requests"] for h in model["harnessRequests"]), model["requests"])
            for kind in ("serviceTier", "effort"):
                self.assertEqual(sum(m["requests"] for m in model["modeUsage"] if m["kind"] == kind),
                                 model["requests"])

    def test_balanced_total_cannot_hide_wrong_client_or_model(self):
        from scripts.check_report_schema import check_model_fixture
        self.poll(0)
        self.append(sorted(BUNDLED.ids)[:2], 2)
        models = self.poll(5)["previewDetails"]["models"]
        for row in models:
            check_model_fixture(row)
        for row, extra in zip(models, (1, -1)):
            row["requests"] += extra
            row["harnessRequests"][0]["requests"] += extra
            with self.assertRaises(ValueError):
                check_model_fixture(row)
        self.assertEqual(sum(m["requests"] for m in models), 4)
        row = dict(models[0], requests=2, harnessRequests=[dict(source="codex", requests=2)])
        with self.assertRaises(ValueError):
            check_model_fixture(row)

    def test_real_windows_cover_entire_catalogue_without_replaying_mirrors(self):
        self.poll(0)
        ids = sorted(BUNDLED.ids)
        windows = []
        for offset in range(0, len(ids), 16):
            tick = len(windows)*5
            batch = ids[offset:offset+16]
            self.append(batch, tick+2)
            self.assertNotIn("frame", self.poll(tick+3))
            result = self.poll(tick+5)
            self.assert_totals(result, len(batch))
            self.assertEqual([m["id"] for m in result["previewDetails"]["models"]], batch)
            windows.append(result)
        self.assert_totals(self.poll(75), 0)
        if path := os.environ.get("USAGE_TEST_MODEL_WINDOWS"):
            Path(path).write_text(json.dumps(windows))

    def test_corrections_across_entire_catalogue_add_tokens_but_no_requests(self):
        ids = sorted(BUNDLED.ids)
        self.poll(0)
        self.append(ids, 2)
        self.assert_totals(self.poll(5), len(ids))
        for tick in (10, 15):
            with self.claude.open("a") as log:
                for model in ids:
                    log.write(event(self.start + tick - 1, "assistant", message=dict(
                        id="private-" + model, model=model, stop_reason="end_turn",
                        usage=dict(input_tokens=30, output_tokens=9))))
            sample = self.poll(tick)
            delta = sample["frame"]["delta"]
            expected = 5 * len(ids) if tick == 10 else 0
            self.assertEqual((delta["requests"], delta["input"], delta["output"]), (0, 0, expected))
            details = sample["previewDetails"]
            models = details["models"]
            self.assertEqual(sum(m["requests"] for m in models), 0)
            self.assertEqual(sum(m["output"] for m in models), expected)
            self.assertEqual(sum(m["deltaMicroUsd"] for m in models), details["cost"]["deltaMicroUsd"])
            self.assertEqual(sum(s["delta"]["output"] for s in details["sources"]), expected)
            if tick == 10:
                self.assertEqual(models[-1]["id"], "other")
            else:
                self.assertEqual(details["cost"]["deltaMicroUsd"], 0)

    def test_overflow_and_smaller_service_limits_conserve_counts_and_cost(self):
        ids = sorted(BUNDLED.ids)
        self.poll(0)
        self.append(ids, 3)
        result = self.poll(5)
        self.assert_totals(result, 214)
        models = result["previewDetails"]["models"]
        self.assertEqual([m["id"] for m in models], ids[:15]+["other"])
        self.assertEqual(models[-1]["requests"], 398)
        self.assert_totals(self.poll(10), 0)

        backend = NativeBackend(sources=self.sources, cache_dir=self.root)
        self.addCleanup(backend.close)
        backend.activity = self.activity
        for limit in (0, 1, 3):
            tick = 20 + 10 * limit
            request = dict(action="report", report="mac-live", codex=True, claude=True, mock_run=str(limit),
                           previewSections=list(SECTIONS), reportMaxModels=limit, includeModels=False)
            with patch("time.time", return_value=self.start+tick), patch("time.monotonic", return_value=tick):
                backend.handle(request)
            with self.codex.open("a") as f:
                for i, model in enumerate(ids[:4]):
                    f.write(event(self.start+tick+2, "token_usage_record", payload=dict(
                        model=model, response_id=f"new-{limit}-{i}", usage=dict(output_tokens=i+1))))
            with patch("time.time", return_value=self.start+tick+5), patch("time.monotonic", return_value=tick+5):
                panel = backend.handle(request)
                self.assertNotIn("models", panel)
                result = panel["mock"]
            self.assertEqual(result["frame"]["delta"]["requests"], 4)
            rows = result["previewDetails"].get("models", [])
            self.assertEqual(len(rows), limit)
            if limit:
                self.assertEqual([r["id"] for r in rows], list(reversed(ids[:4]))[:limit-1]+["other"])
                self.assertEqual(sum(r["output"] for r in rows), 10)

    def test_menu_omits_daily_models_without_changing_other_totals(self):
        self.append(sorted(BUNDLED.ids), 2)
        def snapshot(**kwargs):
            return self.activity.snapshot(self.sources, now=self.start+5, **kwargs)
        full = snapshot()
        self.assertEqual(len(full["models"]), 428)
        self.assertEqual(sum(m["requests"] for m in full["models"]), 428)
        lean = snapshot(include_models=False)
        self.assertFalse(self.activity.day.models)
        self.assertEqual(lean, {k: v for k, v in full.items() if k != "models"})
        self.assertLess(len(json.dumps(lean)), len(json.dumps(full)) / 5)
        self.assertEqual(snapshot(), full)

    def test_codex_ordinal_reconciles_missing_ids_on_either_mirror(self):
        header = event(self.start, "session_meta", payload=dict(id="shared-thread"))
        for path in (self.codex, self.archive):
            path.write_text(header)
        self.poll(0)

        def append(path, ordinal, key, output=100):
            with path.open("a") as stream:
                stream.write(event(self.start + 1, "token_usage_record", ordinal=ordinal,
                                   payload=dict(response_id=key, model="kimi-k3",
                                                usage=dict(input_tokens=20, output_tokens=output))))

        append(self.archive, 7, None)
        append(self.codex, 8, "id-b")
        self.assertEqual(self.poll(5)["frame"]["delta"]["requests"], 2)
        append(self.codex, 7, "id-a", 150)
        append(self.archive, 8, None)
        change = self.poll(10)["frame"]["delta"]
        self.assertEqual((change["requests"], change["input"], change["output"]), (0, 0, 50))
        self.assertEqual(self.activity.day.totals["codex"]["requests"], 2)
        self.assertEqual(self.activity.day.totals["codex"]["output"], 250)
        # A conflicting explicit ID is independent, even with equal token counts.
        append(self.codex, 8, "id-c")
        self.assertEqual(self.poll(15)["frame"]["delta"]["requests"], 1)
        self.assertEqual(self.activity.day.totals["codex"]["requests"], 3)
        self.assertEqual(self.poll(20)["frame"]["delta"]["requests"], 0)

    def test_late_replay_does_not_revive_an_already_reported_request(self):
        self.poll(0)
        self.append(["kimi-k3"], 2)
        self.assert_totals(self.poll(5), 1)
        for t in range(10, 131, 5):
            self.poll(t)
        self.append(["kimi-k3"], 133)
        # Replays no longer wake an idle meter. Check the next heartbeat.
        for t in range(135, 191, 5):
            sample = self.poll(t)
            if "frame" in sample:
                self.assert_totals(sample, 0)
                break
        else:
            self.fail("missing heartbeat")

    def test_free_local_unknown_and_sub_micro_costs(self):
        details = Details(SECTIONS)
        details.tick(self.start, BUNDLED)
        session = Session(self.codex, "codex", 0)
        preview = PreviewWindow("fixture")
        preview.details = details
        for name in ["glm-4.7-flash", "grok-4-fast", "unknown-private-route",
                     "deepseek/deepseek-v4-flash:free", "k3", "moonshotai/kimi-k3"]:
            preview._add(session, Response(1, 2, 1, 1, name, ""))
        session.local_runtime = True
        preview._add(session, Response(1, 2, 1, 1, "custom-model", ""))
        preview._add(session, Response(1, 2, 1, 1, "custom-model:cloud", ""))
        result = details.report()
        rows = {m["id"]: m for m in result["models"]}
        self.assertEqual(rows["kimi-k3"]["requests"], 2)
        self.assertIn("grok-4-fast-reasoning", rows)
        self.assertEqual(rows["local"]["requests"], 1)
        self.assertEqual(rows["unknown"]["requests"], 2)
        self.assertEqual(result["cost"]["unpricedRequests"], 2)
        self.assertEqual(result["cost"]["deltaMicroUsd"], sum(m["deltaMicroUsd"] for m in rows.values()))
        self.assertNotIn("custom-model", json.dumps(result))
        self.assertNotIn("private-route", json.dumps(result))
