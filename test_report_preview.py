from datetime import datetime, timezone
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from local_activity import LocalActivity
from live_worker import Stream
from native_backend import NativeBackend
from report_preview import PreviewWindow, FIELDS
from ssh_live import Snapshot


def event(t, kind, **values):
    return json.dumps(dict(timestamp=datetime.fromtimestamp(t,timezone.utc).isoformat(),
                           type=kind,**values))+"\n"


def synthetic_sample(preview_fields=()):
    """No account files or real SSH. Replay three local fixtures via the actual snapshot and report readers."""
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp)
        start = datetime.now().replace(hour=12,minute=0,second=0,microsecond=0).timestamp()
        sources = frozenset(["codex","claude"])
        backend = NativeBackend(sources=sources,cache_dir=base)
        backend.activity = LocalActivity(base/"mac",base/"mac")
        hosts = ["PRIVATE-LAB", "PRIVATE-PC", "PRIVATE-OFFLINE"]
        request = dict(action="report",report="mac-live",codex=True,claude=True,compact=True,
                       live_local=True,live_hosts=[])
        try:
            backend.handle(dict(action="configure",sources=list(sources),ssh_hosts=hosts))
            remotes = {h:Snapshot(status="offline") for h in hosts}
            for name in ["mac",*hosts[:2]]:
                (base/name/"sessions").mkdir(parents=True)
            for offset in [0, 5]:
                if offset:
                    for i,(name,n) in enumerate(zip(["mac",*hosts[:2]],[108,162,96])):
                        folder = base/name
                        if i==2:
                            (folder/"projects").mkdir()
                            lines = (event(start+2,"user",sessionId="private-session",message=dict(content="SECRET TEXT"))+
                                     event(start+5,"assistant",sessionId="private-session",message=dict(id="private-id",
                                        model="secret-claude",stop_reason="end_turn",usage=dict(input_tokens=200,
                                        cache_read_input_tokens=80,cache_creation_input_tokens=20,output_tokens=n,
                                        output_tokens_details=dict(thinking_tokens=12))))+
                                     event(start+5,"user",sessionId="private-session",message=dict(content="SECRET")))
                            (folder/"projects"/"hidden.jsonl").write_text(lines)
                        else:
                            lines = (event(start+1,"session_meta",payload=dict(id="secret"+str(i),cwd="/private/PROJECT"))+
                                     event(start+1,"turn_context",payload=dict(model="secret-model",service_tier="fast"))+
                                     event(start+2,"event_msg",payload=dict(type="task_started"))+
                                     event(start+5,"token_usage_record",payload=dict(response_id="private"+str(i),
                                         usage=dict(input_tokens=300,cached_input_tokens=80,output_tokens=n,reasoning_output_tokens=12)))+
                                     event(start+5,"event_msg",payload=dict(type="task_started")))
                            (folder/"sessions"/"hidden.jsonl").write_text(lines)
                    # A copied log on the Windows fixture must not double the Mac's contribution.
                    (base/hosts[1]/"sessions"/"mirror.jsonl").write_bytes((base/"mac/sessions/hidden.jsonl").read_bytes())
                    # Discovery uses mtime. Keep the fixture on the simulated noon clock
                    # even when it is written early in the morning.
                    for log in base.rglob("*.jsonl"):
                        os.utime(log, (start + offset, start + offset))
                for name in hosts[:2]:
                    stream = Stream(base/name,base/name,name)
                    remotes[name]=Snapshot().apply(name,sources,stream.read(sources,start-100),start+offset)
                with patch.object(backend.live,"sample",return_value=remotes) as sample, \
                     patch("time.time",return_value=start+offset),patch("time.monotonic",return_value=100+offset):
                    if not offset:
                        assert "mock" not in backend.handle(request)
                        assert sample.call_args.args[0]==()
                    data=backend.handle(dict(request,mock_run="run", previewSections=list(preview_fields)))
                    assert sample.call_args.args[0]==tuple(hosts)
                    assert "devices" not in data and (offset==0 or data["speed"]==36)
            result=data["mock"]
            backend.handle(dict(action="stop-preview",mock_run="run",live_hosts=[]))
            assert backend.preview is None
            return result
        finally:
            backend.close()


class PreviewTests(unittest.TestCase):
    def test_new_run_drops_offline_deltas_and_the_previous_three_second_peak(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            path = root / "sessions" / "test.jsonl"
            path.parent.mkdir()
            start = datetime.now().replace(hour=12, minute=0, second=0, microsecond=0).timestamp()
            backend = NativeBackend(sources=frozenset(["codex"]), cache_dir=root)
            self.addCleanup(backend.close)
            backend.activity = LocalActivity(root, root)

            def append(key, end, output):
                with path.open("a") as f:
                    f.write(event(start+end-2, "event_msg", payload=dict(type="task_started")))
                    f.write(event(start+end, "token_usage_record", payload=dict(
                        response_id=key, usage=dict(input_tokens=output*2, output_tokens=output))))
                    f.write(event(start+end, "event_msg", payload=dict(type="task_complete")))
                os.utime(path, (start+end, start+end))

            def poll(run, t):
                with patch("time.time", return_value=start+t), patch("time.monotonic", return_value=100+t):
                    return backend.handle(dict(action="report", report="mac-live", codex=True, compact=True,
                                               mock_run=run, live_hosts=[], live_local=True))["mock"]

            append("baseline", -1, 60)
            poll("first", 0)
            append("pending", 3, 300)
            self.assertNotIn("frame", poll("first", 3))
            append("offline", 9, 900)
            resumed = poll("second", 10)
            self.assertNotIn("frame", resumed)
            self.assertEqual(resumed["live"]["outputTokS"], 0)
            self.assertEqual(resumed["live"]["totalTokS"], 0)
            # A late cleanup for the first run must not reset the second baseline.
            backend.handle(dict(action="stop-preview", mock_run="first", live_hosts=[]))
            append("delayed-file", 9.5, 1200)
            append("fresh", 15, 30)
            report = poll("second", 15)["frame"]
            self.assertEqual(report["delta"]["requests"], 1)
            self.assertEqual(report["delta"]["output"], 30)
            self.assertEqual(report["peak"], {"outputTokS": 10, "totalTokS": 30})

    def test_all_devices_dedup_and_no_free_text(self):
        sample=synthetic_sample()
        self.assertEqual(sample["connected"],3)
        self.assertEqual(sample["live"],dict(outputTokS=122,totalTokS=422,estimatedShare=0,
                                             agents=dict(generating=3,tools=0,active=3)))
        self.assertEqual(set(sample["frame"]["delta"]),set(FIELDS))
        self.assertEqual(sample["frame"]["delta"],dict(requests=3,input=900,output=366,cachedInput=240,
                         cacheWriteInput=20,reasoning=36,measuredOutput=366,measuredMs=9000))
        wire=json.dumps(sample).lower()
        for key in ["secret", "private", "hidden", "path", "model", "tier", "quota", "price", "cost",
                    "traffic", "session", "project", "host", "history", "file", "source"]:
            self.assertNotIn(key,wire)

    def test_seeding_reconnect_and_sleep_are_not_usage(self):
        from dataclasses import replace
        with tempfile.TemporaryDirectory() as root:
            folder=Path(root)
            (folder/"sessions").mkdir()
            start=datetime.now().timestamp()
            path=folder/"sessions"/"test.jsonl"
            def write(key,t):
                with path.open("a") as f:
                    f.write(event(start+t,"token_usage_record",payload=dict(response_id=key,usage=dict(output_tokens=10))))
            a=LocalActivity(folder,folder)
            preview=PreviewWindow("test")
            def sample(t):
                a.snapshot({"codex"},now=start+t)
                return preview.sample(a,{},start+t,t)
            write("before",-5)
            sample(0)
            write("new",2)
            s=sample(5)
            self.assertEqual(s["frame"]["delta"]["requests"],1)
            self.assertEqual(s["frame"]["delta"]["output"],10)
            self.assertEqual(sample(10)["frame"]["delta"]["requests"],0)
            write("slept",34)
            self.assertNotIn("frame",sample(35))
            self.assertEqual(sample(40)["frame"]["delta"]["requests"], 0)
            remote=Snapshot(status="online",files=a.files)
            empty=LocalActivity(folder/"empty",folder/"empty")
            preview.sample(empty,{"lab":replace(remote,status="offline")},start+41,41)
            preview.sample(empty,{"lab":remote},start+42,42)
            self.assertEqual(preview.sample(empty,{"lab":remote},start+47,47)["frame"]["delta"]["requests"], 0)

    def test_service_interval_and_quiet_period(self):
        with tempfile.TemporaryDirectory() as root:
            folder = Path(root)
            (folder/"sessions").mkdir()
            start = datetime.now().timestamp()
            session = folder/"sessions"/"test.jsonl"
            session.write_text(event(start,"event_msg",payload=dict(type="task_started")))
            meter = LocalActivity(folder,folder)
            preview = PreviewWindow("test")
            def poll(t):
                meter.snapshot({"codex"},now=start+t)
                return preview.sample(meter,{},start+t,t,interval=7,heartbeat=60)
            self.assertNotIn("frame",poll(0))
            self.assertNotIn("frame",poll(5))
            self.assertEqual(poll(7)["frame"]["windowMs"],7000)
            with session.open("a") as f:
                f.write(event(start+8,"event_msg",payload=dict(type="task_complete")))
            self.assertEqual(poll(14)["frame"]["activity"],"active")
            self.assertEqual(poll(21)["frame"]["activity"],"active")
            for i in range(28,81,7):
                self.assertNotIn("frame",poll(i))
            self.assertEqual(poll(81)["frame"]["activity"],"idle")

    def test_unfinished_response_is_counted_once_at_completion(self):
        with tempfile.TemporaryDirectory() as root:
            folder=Path(root)
            (folder/"projects").mkdir()
            path=folder/"projects"/"sample.jsonl"
            start=datetime.now().timestamp()
            meter=LocalActivity(folder,folder)
            preview=PreviewWindow("test")
            def poll(t):
                meter.snapshot({"claude"},now=start+t)
                return preview.sample(meter,{},start+t,t)
            path.write_text(event(start,"user",sessionId="s",message={"content":"x"}))
            poll(0)
            for t,stop in [(5,None),(10,"end_turn"),(15,"end_turn")]:
                with path.open("a") as f:
                    f.write(event(start+t,"assistant",sessionId="s",
                           message=dict(id="m",stop_reason=stop,usage=dict(output_tokens=t*10))))
                delta=poll(t)["frame"]["delta"]
                self.assertEqual(delta["output"],{5:0, 10:100, 15:50}[t])
                self.assertEqual(delta["requests"],int(t==10))
