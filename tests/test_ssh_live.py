from dataclasses import replace
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

from live_worker import Stream
from local_activity import DISPLAY_EXPIRY, LocalActivity
from native_backend import NativeBackend
from ssh_live import Link, LiveHosts, Snapshot, STALE_AFTER, OFFLINE_AFTER, read_names


class LiveUsageTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.midnight = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
        self.t = self.midnight + 60
        self.sources = frozenset(("codex", "claude"))
        self.reader = LocalActivity(self.root / "mac", self.root / "mac")
        self.lab = Stream(self.root / "lab", self.root / "lab", "lab")
        self.pc = Stream(self.root / "pc", self.root / "pc", "pc")
        self.lab_file = self.root / "lab/sessions/private-project.jsonl"
        self.mac_file = self.root / "mac/sessions/file.jsonl"
        self.pc_file = self.root / "pc/projects/confidential.jsonl"
        for file in (self.lab_file, self.mac_file, self.pc_file):
            file.parent.mkdir(parents=True)
        self.now = self.t + 4

    def row(self, offset, kind, **fields):
        return json.dumps(dict(timestamp=datetime.fromtimestamp(self.t+offset, timezone.utc).isoformat(),
                               type=kind, **fields)) + "\n"

    def codex(self, thread="thread", key="r1", output=120):
        return (self.row(0, "session_meta", payload=dict(id=thread, cwd="/private/secret_project"))
                + self.row(0, "turn_context", payload=dict(model="gpt-6.1-sol", service_tier="ultrafast", effort="high"))
                + self.row(1, "event_msg", payload=dict(type="task_started"))
                + self.row(4, "token_usage_record", payload=dict(response_id=key, usage=dict(output_tokens=output)))
                + self.row(4, "event_msg", payload=dict(type="task_complete")))

    def snap(self, stream, previous=None):
        frame = stream.read(self.sources, self.midnight)
        return (previous or Snapshot()).apply("lab" if stream is self.lab else "pc", self.sources, frame, self.now)

    def test_codex_names_are_requested_by_digest_and_refresh_without_transcript_changes(self):
        self.lab_file.write_text(self.codex("private-id"))
        index = self.root / "lab/session_index.jsonl"
        index.write_text(json.dumps(dict(id="private-id", thread_name="First name")) + "\n" +
                         json.dumps(dict(id="other", thread_name="Other private name")) + "\n")
        frame = self.lab.read(self.sources, self.midnight, board=True)
        self.assertNotIn("threadNames", frame)
        self.assertNotIn("First name", json.dumps(frame))
        key = next(iter(frame["files"].values()))["identity"]
        def read():
            return self.lab.read(self.sources, self.midnight, board=True, name_ids=[key])
        self.assertEqual(read()["threadNames"], {key: "First name"})
        with index.open("a") as f:
            f.write("malformed\n" + json.dumps(dict(id="private-id", thread_name="  新名称\nA\u202e  ")) + "\n")
        changed = read()
        self.assertFalse(changed["files"])
        self.assertEqual(changed["threadNames"], {key: "新名称 A"})
        self.assertNotIn("private", json.dumps(changed))
        self.assertNotIn("threadNames", self.lab.read(self.sources, self.midnight))
        index.write_text(json.dumps(dict(id="private-id", title="raw first prompt")) + "\n")
        self.assertEqual(read()["threadNames"], {})
        index.unlink()
        self.assertEqual(read()["threadNames"], {})

    def test_claude_title_without_timestamp_and_subagent_nickname(self):
        self.pc_file.write_text(self.row(1, "user", sessionId="session", message={"content":"private"}) +
                                json.dumps({"type":"ai-title", "aiTitle":"Proposed"}) + "\n" +
                                json.dumps({"type":"custom-title", "customTitle":"Chosen"}) + "\n")
        key = next(iter(self.snap(self.pc).files.values())).identity
        frame = self.pc.read(self.sources, self.midnight, name_ids=[key])
        self.assertEqual(frame["threadNames"], {key: "Chosen"})
        self.assertNotIn("private", json.dumps(frame))
        self.lab_file.write_text(self.row(0, "session_meta", payload=dict(
            id="child", parent_thread_id="root", agent_nickname="Reviewer", title="first prompt")))
        key = next(iter(self.snap(self.lab).files.values())).identity
        self.assertEqual(self.lab.read(self.sources, self.midnight, name_ids=[key])["threadNames"], {key: "Reviewer"})

    def test_name_scope_fallback_duplicate_and_reporting_isolation(self):
        self.lab_file.write_text(self.codex("first"))
        (self.lab_file.parent/"second.jsonl").write_text(self.codex("second", "r2"))
        backend = NativeBackend(sources=self.sources, cache_dir=self.root)
        self.addCleanup(backend.close)
        backend.activity = self.reader
        backend.handle(dict(action="configure", ssh_hosts=["lab"], sources=["codex"]))
        state = self.snap(self.lab)
        link = Link("lab", frozenset(["codex"]))
        link.snapshot = state
        backend.live.links["lab"] = link
        self.addCleanup(backend.live.links.clear)
        req = dict(action="report", report="mac-live", codex=True, live_hosts=["lab"],
                   board="all", live_local=False, mock_run="fixture")
        with patch.object(backend.live, "sample", return_value={"lab":state}), patch("time.time", return_value=self.now):
            pending = backend.handle(dict(req, sshNames="all"))
            self.assertEqual(len(link.name_request.ids), 2)
            hints = {a["threadHint"] for a in pending["board"]["agents"]}
            self.assertEqual(len(hints), 2)
            self.assertEqual(hints, {a["threadHint"] for a in pending["agents"]})
            link.name_request.labels = {key:"Private thread" for key in link.name_request.ids}
            named = backend.handle(dict(req, sshNames="all"))
            self.assertEqual(named["speed"], pending["speed"])
            for group in (named["board"], named):
                self.assertEqual({a["threadHint"] for a in group["agents"]}, hints)
                self.assertEqual({a["threadName"] for a in group["agents"]}, {"Private thread"})
            self.assertNotIn("Private thread", json.dumps(named["mock"]))
            self.assertNotIn("threadName", json.dumps(named["sources"]))
            link.name_request.labels = {key:"Group " + str(i) for i,key in enumerate(link.name_request.ids)}
            cockpit = backend.handle(dict(req, sshNames="board"))
            self.assertNotIn("threadName", json.dumps(cockpit["agents"]))
            self.assertNotIn("threadHint", json.dumps(cockpit["board"]))
            self.assertEqual(len({a["threadName"] for a in cockpit["board"]["agents"]}), 2)
            hidden = backend.handle(req)
            self.assertNotIn("threadName", json.dumps(hidden))
            self.assertFalse(link.name_request.ids)
            self.assertFalse(link.name_request.labels)

    def test_optional_invalid_or_unrequested_names_do_not_break_meter(self):
        self.assertEqual(read_names({"a": "OK", "b": "unrequested", "c": "bad\nname", "d": "x"*97,
                                    "e": 123}, {"a","c","d","e"}), {"a":"OK"})
        self.assertEqual(read_names([], {"a"}), {})

    def test_late_name_reply_cannot_repopulate_cache_after_off_on(self):
        link = Link("lab", self.sources)
        wanted = frozenset({"a" * 32})
        link.request_names(wanted)
        previous = link.name_request
        link.request_names(frozenset())
        link.request_names(wanted)
        previous.labels = read_names({"a" * 32: "Late reply"}, previous.ids)
        self.assertIsNot(link.name_request, previous)
        self.assertFalse(link.request_names(wanted))

    def test_live_clock_alignment_with_delay_and_no_log_root(self):
        from ssh_live import ClockSamples
        for offset in (-5, 0, 5):
            stream = Stream(self.root/"lab", self.root/"lab", "lab")
            self.t += offset
            self.lab_file.write_text(self.codex(output=90))
            self.t -= offset
            frame = stream.read(self.sources, self.midnight)
            frame["clock"] = [self.now + offset + .01, self.now + offset + .21]
            timing = ClockSamples()
            skew, rtt = timing.observe(frame, self.now, self.now+.22)
            self.assertAlmostEqual(skew, offset, places=5)
            self.assertAlmostEqual(rtt, 20, places=2)
            state = Snapshot().apply("lab", self.sources, frame, self.now, skew, rtt)
            rates = [self.reader.snapshot(self.sources, now=self.now+i, local=False,
                                         remote={"lab": state})["speed"] for i in range(3)]
            self.assertEqual(rates, [30, 20, 10])
            # A slower sample must not shift existing records.
            frame["clock"] = [self.now+offset+.6] * 2
            self.assertEqual(timing.observe(frame, self.now, self.now+.9)[0], skew)
        empty = Stream(self.root/"none",self.root/"none","empty")
        info = self.snap(empty)
        self.assertEqual(info.missing_sources, ("claude", "codex"))
        self.assertEqual(info.status, "online")

    def test_sum_deduplicates_and_prices_on_mac(self):
        self.mac_file.write_text(self.codex("mac", "r0", 90))
        self.lab_file.write_text(self.codex())
        self.pc_file.write_text(self.row(1, "user", sessionId="claude-pc", message=dict(content="private")) +
                                self.row(4, "assistant", message=dict(id="c1", model="claude-opus-5",
                                usage=dict(output_tokens=30), stop_reason="end_turn")))
        remote = {"lab": self.snap(self.lab), "pc": self.snap(self.pc)}
        result = self.reader.snapshot(self.sources, now=self.now, remote=remote)
        self.assertEqual(result["speed"], 80)
        self.assertEqual(result["localSpeed"], 30)
        self.assertEqual(result["devices"]["lab"]["speed"], 40)
        self.assertEqual(result["devices"]["pc"]["speed"], 10)
        self.assertEqual(result["sources"]["codex"]["modes"]["ultrafast"]["requests"], 2)
        self.assertGreater(result["sources"]["codex"]["cost"], 0)
        self.assertEqual(result["history"][-3:], [80, 80, 80])
        self.assertEqual(result["peak"], 80)
        self.assertEqual({a["host"] for a in result["agents"]}, {None, "lab", "pc"})
        self.assertEqual(self.reader.snapshot(self.sources, now=self.now, remote=remote, local=False)["speed"], 50)
        self.mac_file.write_text(self.codex())
        result = self.reader.snapshot(self.sources, now=self.now, remote=remote)
        self.assertEqual(result["speed"], 50)
        self.assertEqual(result["sources"]["codex"]["requests"], 1)
        self.assertEqual(len(result["agents"]), 2)
        self.assertEqual(self.reader.snapshot(self.sources, now=self.now)["speed"], 40)

    def test_offline_device_does_not_supply_a_live_rate_or_estimate(self):
        self.lab_file.write_text(self.codex())
        online = self.snap(self.lab)
        offline = replace(online, status="offline")
        for thread in ("thread", "unrelated"):
            with self.subTest(thread=thread):
                self.mac_file.write_text(self.row(0, "session_meta", payload=dict(id=thread)) +
                                         self.row(1, "event_msg", payload=dict(type="task_started")))
                result = self.reader.snapshot(self.sources, now=self.now, remote={"lab":offline})
                self.assertEqual(result["generating"], 1)
                self.assertEqual(result["speed"], 0)
                self.assertFalse(result["estimated"])
                self.assertEqual(result["sources"]["codex"]["output"], 120)
                self.assertEqual(result["history"][-1], 40)
        # The request on an unrelated machine has no measured baseline, even
        # after the other device reconnects. Only the lab's own rate returns.
        result = self.reader.snapshot(self.sources, now=self.now, remote={"lab":online})
        self.assertEqual(result["localSpeed"], 0)
        self.assertEqual(result["speed"], 40)
        result = self.reader.snapshot(self.sources, now=self.now, remote={"lab":offline})
        self.assertEqual(result["speed"], 0)

    def test_disconnected_copy_cannot_replay_a_different_response_on_the_same_thread(self):
        self.lab_file.write_text(self.codex())
        self.mac_file.write_text(self.codex(key="local", output=60))
        state = replace(self.snap(self.lab), status="offline")
        result = self.reader.snapshot(self.sources, now=self.now, remote={"lab":state})
        self.assertEqual(result["sources"]["codex"]["output"], 180)
        self.assertEqual(result["localSpeed"], 20)
        self.assertEqual(result["speed"], 20)

    def test_incomplete_copy_cannot_hide_timing_or_ultrafast_cost(self):
        self.lab_file.write_text(self.codex())
        self.mac_file.write_text(self.row(-10, "session_meta", payload=dict(id="thread")) +
                                 self.row(4, "token_usage_record",
                                          payload=dict(response_id="r1", usage=dict(output_tokens=120))))
        state = self.snap(self.lab)
        expected = self.reader.snapshot(self.sources, now=self.now, remote={"lab":state}, local=False)
        for compact in [False, True]:
            result = self.reader.snapshot(self.sources, now=self.now, compact=compact, remote={"lab":state})
            self.assertEqual(result["speed"], 40)
            row = result["sources"]["codex"]
            self.assertEqual(row["requests"], 1)
            self.assertEqual(row["unknown"], 0)
            self.assertEqual(row["cost"], expected["sources"]["codex"]["cost"])
            self.assertIn("ultrafast", row["modes"])

    def test_incremental_transport_redacts_and_handles_truncation(self):
        self.lab_file.write_text(self.codex("sensitive-thread", "sensitive-response") +
                                 self.row(4, "response_item", payload=dict(type="function_call", name="my_tool",
                                          call_id="secret_id", arguments="secret_text")))
        frame = self.lab.read(self.sources, self.midnight)
        wire = json.dumps(frame)
        for private in ("sensitive", "secret", "private", "my_tool", self.root.name):
            self.assertNotIn(private, wire)
        state = Snapshot().apply("lab", self.sources, frame, self.now)
        self.assertEqual(self.lab.read(self.sources, self.midnight)["files"], {})
        new = self.row(7, "token_usage_record", payload=dict(response_id="r2", usage=dict(output_tokens=60)))
        with self.lab_file.open("a") as handle:
            handle.write(new[:20])
        partial = self.snap(self.lab, state)
        with self.lab_file.open("a") as handle:
            handle.write(new[20:])
        changes = self.lab.read(self.sources, self.midnight)
        patch_row = next(iter(changes["files"].values()))
        self.assertFalse(patch_row["reset"])
        self.assertEqual(len(patch_row["responses"]), 1)
        updated = partial.apply("lab", self.sources, changes, self.now + 3)
        self.assertEqual(len(next(iter(updated.files.values())).responses), 2)
        self.assertEqual(len(next(iter(state.files.values())).responses), 1)
        self.lab_file.write_text(self.codex("new", "new", 33))
        updated = self.snap(self.lab, updated)
        self.assertEqual(len(next(iter(updated.files.values())).responses), 1)
        self.lab_file.unlink()
        self.lab.reader.next_scan = 0
        self.assertEqual(self.snap(self.lab, updated).files, {})

    def test_stale_speed_expires_without_losing_today_or_replaying_old_agents(self):
        self.lab_file.write_text(self.codex() + self.row(4, "event_msg", payload=dict(type="task_started")))
        # Keep the file clock aligned with the fixture. The scanner retains
        # files modified in the half hour before the next local midnight.
        os.utime(self.lab_file, (self.now, self.now))
        first = self.snap(self.lab)
        for age, expected in [(1, "online"), (STALE_AFTER, "delayed"), (DISPLAY_EXPIRY, "delayed"),
                              (OFFLINE_AFTER, "offline")]:
            current = first.current(self.now + age)
            result = self.reader.snapshot(self.sources, now=self.now+age, remote={"lab":current}, compact=True)
            self.assertEqual(result["devices"]["lab"]["state"], expected)
            self.assertNotIn("agents", result)
            self.assertEqual(result["sources"]["codex"]["output"], 120)
            self.assertEqual(result["speed"] > 0, age < DISPLAY_EXPIRY)
            self.assertEqual(result["generating"], int(age < DISPLAY_EXPIRY))
        after = replace(first, status="offline")
        self.assertEqual(self.reader.snapshot(self.sources, now=self.now, remote={"lab":after})["agents"], [])
        resumed = self.snap(self.lab, after)
        self.assertEqual(resumed.status, "online")
        self.assertIs(resumed.revision, first.revision)
        tomorrow = (datetime.fromtimestamp(self.midnight) + timedelta(days=1)).timestamp()
        reset = self.lab.read(self.sources, tomorrow)
        self.assertTrue(reset["reset"])
        self.assertEqual(first.apply("lab", self.sources, reset, tomorrow + 64).files, {})

    def test_meter_holds_last_rate_only_for_the_delayed_host(self):
        self.lab_file.write_text(self.codex("remote", "a", 1440))
        self.mac_file.write_text(self.codex("local", "b", 270))
        frame = self.snap(self.lab)

        def sample(age, current, compact=True):
            return self.reader.snapshot(self.sources, now=self.now + age, remote={"lab": current},
                                        compact=compact, board="all", orbs=["codex"])

        fresh = sample(1, frame)
        rate = fresh["devices"]["lab"]["speed"]
        self.assertAlmostEqual(rate, 320)
        self.assertGreater(fresh["localSpeed"], 0)
        for age in (3, 4, 5.99):
            # An already old response must not restart the grace period.
            delayed = replace(frame, synced=self.now + (1 if age > 3 else 0)).current(self.now + age)
            held = sample(age, delayed, compact=False)
            self.assertEqual(held["localSpeed"], 0)
            self.assertEqual(held["devices"]["lab"]["state"], "delayed")
            self.assertTrue(held["devices"]["lab"]["held"])
            self.assertTrue(held["board"]["held"])
            self.assertAlmostEqual(held["board"]["speed"], rate)
            self.assertAlmostEqual(held["speed"], rate)
            self.assertEqual(held["sources"]["codex"]["output"], 1710)
            self.assertEqual(held["peak"], fresh["peak"])
            self.assertEqual(held["history"][-1], 0)
        expired = sample(6, replace(frame, synced=self.now + 1).current(self.now + 6))
        self.assertEqual(expired["speed"], 0)
        self.assertNotIn("held", expired["board"])

    def test_delayed_remote_only_meter_recovers_or_stops_without_replaying(self):
        self.lab_file.write_text(self.codex() + self.row(4, "event_msg", payload=dict(type="task_started")))
        fresh = self.snap(self.lab)
        def read(age, state, sources=None):
            return self.reader.snapshot(self.sources if sources is None else sources, now=self.now + age,
                                        remote={"lab": state} if state else {}, local=False,
                                        board="all", orbs=["codex"])
        delayed = fresh.current(self.now + 3)
        self.assertEqual(read(3, delayed)["speed"], 0)  # No good frame yet.
        initial = read(2, fresh)
        held = read(3, delayed)
        self.assertEqual(held["board"]["agents"], initial["board"]["agents"])
        self.assertEqual(held["orbAvailable"], ["codex"])
        self.assertEqual(held["generating"], 1)
        self.assertEqual(sum(held["estimatedHistory"]), 0)
        self.assertEqual(held["sources"]["codex"]["output"], 120)
        self.assertNotIn("held", read(3.5, replace(fresh, synced=self.now + 3.4))["board"])
        for stop in (None, replace(fresh, status="offline"), replace(fresh, status="connecting")):
            read(2, fresh)
            self.assertEqual(read(3, stop)["speed"], 0)
            self.assertEqual(read(4, delayed)["speed"], 0)
        read(2, fresh)
        self.assertEqual(read(3, delayed, {"claude"})["speed"], 0)

    def test_delayed_meter_does_not_reuse_a_stale_reporting_scope(self):
        from report_preview import PreviewWindow
        self.lab_file.write_text(self.codex() + self.row(4, "event_msg", payload=dict(type="task_started")))
        fresh = self.snap(self.lab)
        preview = PreviewWindow("fixture")
        for age in (0, 1, 3):
            now = self.now + age
            remote = {"lab": fresh.current(now)}
            display = self.reader.snapshot(self.sources, now=now, remote=remote, board="all")
            preview.sample(self.reader, remote, now, tick=age)
        self.assertTrue(display["devices"]["lab"]["held"])
        self.assertNotIn("lab", preview._online)
        self.assertNotEqual(self.reader.shared_scope, (True, {}))

    def test_recently_touched_log_does_not_replay_yesterdays_usage(self):
        self.lab_file.write_text(self.codex())
        tomorrow = (datetime.fromtimestamp(self.midnight) + timedelta(days=1)).timestamp()
        for age, retained in [(1801, False), (1800, True), (1, True)]:
            with self.subTest(seconds_before_midnight=age):
                stamp = tomorrow - age
                os.utime(self.lab_file, (stamp, stamp))
                stream = Stream(self.root / "lab", self.root / "lab", "lab")
                frame = stream.read(self.sources, tomorrow)
                after = Snapshot().apply("lab", self.sources, frame, tomorrow + 64)
                self.assertEqual(bool(after.files), retained)
                result = self.reader.snapshot(self.sources, now=tomorrow + 64, remote={"lab": after}, local=False)
                self.assertEqual(result["sources"]["codex"]["requests"], 0)
                self.assertEqual(result["sources"]["codex"]["output"], 0)
                self.assertEqual(result["speed"], 0)
                self.assertEqual(result["generating"], 0)
                self.assertEqual(result["agents"], [])

    def test_remote_claude_command_and_final_record_patch(self):
        self.pc_file.write_text(self.row(1, "user", sessionId="s1", message=dict(content="query")) +
                                self.row(2, "assistant", message=dict(id="c1", model="claude-opus-5",
                                usage=dict(input_tokens=60, output_tokens=7, speed="fast"))))
        state = self.snap(self.pc)
        with self.pc_file.open("a") as handle:
            handle.write(self.row(4, "assistant", message=dict(id="c1", usage=dict(output_tokens=60),
                                      stop_reason="end_turn")) + self.row(4, "user", isMeta=True,
                                      message=dict(content="<command-name>/model</command-name>")))
        result = self.reader.snapshot(self.sources, now=self.now, remote={"pc": self.snap(self.pc, state)})
        self.assertEqual(result["generating"], 0)
        self.assertEqual(result["speed"], 20)
        self.assertEqual(result["sources"]["claude"]["inputs"], 60)
        self.assertEqual(result["sources"]["claude"]["modes"]["fast"]["requests"], 1)

    def test_status_updates_refresh_agent_without_rebuilding_history(self):
        self.lab_file.write_text(self.codex())
        state = self.snap(self.lab)
        for phase, kind in [("generating", "task_started"), ("idle", "task_complete")]:
            with self.lab_file.open("a") as handle:
                handle.write(self.row(6, "event_msg", payload=dict(type=kind)))
            next_state = self.snap(self.lab, state)
            self.assertIs(next_state.revision, state.revision)
            value = self.reader.snapshot(self.sources, now=self.t+8, remote={"lab":next_state})
            self.assertEqual(value["agents"][0]["phase"], phase)
            self.assertEqual(value["devices"]["lab"]["phase"], phase)
            self.assertEqual(value["sources"]["codex"]["requests"], 1)
            state = next_state
        with self.lab_file.open("a") as handle:
            handle.write(self.row(9, "token_usage_record", payload=dict(response_id="extra",
                                                                        usage=dict(output_tokens=60))))
        self.assertIsNot(self.snap(self.lab, state).revision, state.revision)

    def test_invalid_updates_cannot_replace_previous_snapshot(self):
        self.lab_file.write_text(self.codex())
        frame = self.lab.read(self.sources, self.midnight)
        state = Snapshot().apply("lab", self.sources, frame, self.now)
        with self.assertRaises(ValueError):
            state.apply("lab", {"claude"}, frame, self.now)
        row = next(iter(frame["files"].values()))
        row["last"] = float("nan")
        with self.assertRaises(ValueError):
            state.apply("lab", self.sources, frame, self.now)
        self.assertEqual(len(state.files), 1)

    def test_private_report_requires_explicit_configured_hosts_and_no_traffic_poll(self):
        backend = NativeBackend(sources=self.sources, cache_dir=self.root)
        self.addCleanup(backend.close)
        backend.activity = self.reader
        req = dict(action="report", report="mac-live", codex=True, live_hosts=["lab"])
        with self.assertRaises(ValueError):
            backend.handle(req)
        backend.handle(dict(action="configure", ssh_hosts=["lab"], sources=["codex"]))
        with patch.object(backend.live, "sample", return_value={}) as sample:
            backend.handle(dict(req, trafficOnly=True))
            self.assertEqual(sample.call_args.args[0], ())
            backend.handle(req)
            self.assertEqual(sample.call_args.args[0], ("lab",))

    def test_persistent_worker_one_process_for_several_polls_then_cleanup(self):
        self.lab_file.write_text(self.codex())
        index = self.root / "lab/session_index.jsonl"
        index.write_text(json.dumps({"id":"thread", "thread_name":"Before reconnect"}) + "\n")
        live = LiveHosts()
        self.addCleanup(live.close)
        opened = []
        start = subprocess.Popen
        def launch(args, **kwargs):
            self.assertIn("StrictHostKeyChecking=yes", args)
            self.assertIn("BatchMode=yes", args)
            self.assertEqual(args[-2], "lab")
            env = dict(os.environ, CODEX_HOME=str(self.root/"lab"), CLAUDE_CONFIG_DIR=str(self.root/"lab"))
            proc = start([sys.executable, "-IB", "-c", "import json,sys;exec(json.loads(sys.stdin.readline()))"],
                         env=env, **kwargs)
            opened.append(proc)
            return proc
        def wait_for(count, launches=1):
            deadline = time.monotonic() + 8
            while time.monotonic() < deadline:
                state = live.sample(["lab"], self.sources, name_hosts=("lab",))["lab"]
                if (state.status == "online" and len(opened) == launches
                        and sum(len(s.responses) for s in state.files.values()) == count):
                    return state
                time.sleep(0.05)
            self.fail("worker did not return changes")
        def wait_for_name(identity, expected):
            deadline = time.monotonic() + 8
            while time.monotonic() < deadline:
                live.sample(["lab"], self.sources, name_hosts=("lab",))
                row = dict(host="lab", id=identity)
                live.label_agents([row])
                if row.get("threadName") == expected:
                    return
                time.sleep(0.05)
            self.fail("worker did not return the expected name")
        with patch("ssh_live.subprocess.Popen", side_effect=launch):
            first = wait_for(1)
            identity = next(iter(first.files.values())).identity
            wait_for_name(identity, "Before reconnect")
            with self.lab_file.open("a") as handle:
                handle.write(self.row(5, "token_usage_record", payload=dict(response_id="more",usage={"output_tokens":8})))
            wait_for(2)
            self.assertEqual(len(opened), 1)
            link = live.links["lab"]
            live.configure(["lab", "other"], self.sources)
            live.configure(["lab"], self.sources)
            self.assertIs(live.links["lab"], link)
            self.assertEqual(len(opened), 1)
            index.write_text(json.dumps({"id":"thread", "thread_name":"After reconnect"}) + "\n")
            opened[0].kill()
            recovered = wait_for(2, launches=2)
            self.assertEqual(sum(r.output for s in recovered.files.values() for r in s.responses.values()), 128)
            wait_for_name(identity, "After reconnect")
            # The host can remain connected solely for reporting.
            live.sample(["lab"], self.sources)
            self.assertFalse(link.name_request.ids)
            self.assertFalse(link.name_request.labels)
            live.sample([], self.sources)
            link.thread.join(3)
            self.assertTrue(all(proc.poll() is not None for proc in opened))
            self.assertFalse(link.thread.is_alive())
            self.assertFalse(live.paused)

    @patch("ssh_usage._powershell_hosts", set())
    def test_ssh_launch_failure_falls_back_to_windows_python(self):
        self.lab_file.write_text(self.codex())
        live = LiveHosts()
        self.addCleanup(live.close)
        calls = []
        start = subprocess.Popen

        def launch(args, **kwargs):
            calls.append(args[-1])
            if len(calls) == 1:
                return start([sys.executable, "-c", "import sys; sys.exit(1)"], **kwargs)
            env = dict(os.environ, CODEX_HOME=str(self.root/"lab"))
            return start([sys.executable, "-IB", "-c", "import json,sys;exec(json.loads(sys.stdin.readline()))"],
                         env=env, **kwargs)

        with patch("ssh_live.subprocess.Popen", side_effect=launch), patch("ssh_live.LEASE", 1.0):
            deadline = time.monotonic() + 8
            while True:
                state = live.sample(["pc"], {"codex"})["pc"]
                if state.status == "online":
                    break
                self.assertEqual(state.status, "connecting")
                self.assertLess(time.monotonic(), deadline)
                time.sleep(0.05)
            self.assertEqual(len(calls), 2)
            self.assertIn("Get-Command", calls[1])
            link = live.links["pc"]
            link.thread.join(4)
            self.assertFalse(link.thread.is_alive())
            self.assertFalse(live.links)
            self.assertEqual(len(live.paused["pc"][1].files), 1)
            with patch("ssh_live.Link.start"):
                resumed = live.sample(["pc"], {"codex"})["pc"]
                self.assertEqual(resumed.status, "connecting")
                self.assertTrue(live.links["pc"].powershell)
                self.assertEqual(len(resumed.files), 1)
                live.configure([], {"codex"})
                self.assertFalse(live.links)
                self.assertFalse(live.paused)
