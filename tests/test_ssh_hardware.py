"""No test connects to a real SSH host."""
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import MagicMock, Mock, patch

import ssh_hardware as hw
from native_backend import NativeBackend


def frame(**changes):
    sample = dict(hostname="do-not-forward", warnings=["private diagnostics"], cpu_pct=0,
                  memory=dict(used_bytes=0, total_bytes=64 * 1024**3),
                  network={"en0": dict(rx_Bps=3, tx_Bps=5), "en1": dict(rx_Bps=9, tx_Bps=7)},
                  gpus=[], chassis_fans_rpm={"fan2": 1300, "fan3": None, "extra": 1},
                  disks=[dict(mount="/", used_pct=72, available_bytes=1234)])
    return json.dumps(dict(sample, **changes)).encode()


def wait_for(fn, timeout=3):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if fn():
            return True
        time.sleep(0.02)
    return False


class HardwareTest(unittest.TestCase):
    def test_linux_no_gpu_is_not_an_offline_host(self):
        data = hw.decode("linux", frame(cpu_package_temp_C=53, p_core_avg_MHz=4321))
        self.assertEqual((data["temp"], data["pMHz"], data["cpu"]), (53, 4321, 0))
        self.assertEqual((data["rx"], data["tx"]), (12, 12))
        self.assertEqual(data["gpus"], [])
        self.assertEqual(data["fans"], {"fan2": 1300, "fan3": None})
        self.assertEqual(data["disks"][0]["used_pct"], 72)
        self.assertNotIn("private", json.dumps(data))
        self.assertNotIn("hostname", data)

    def test_windows_metrics_and_unavailable_sensors(self):
        csv = '0, NVIDIA GeForce RTX 4090, 100, 12288, 24576, 63, 211.6, 450, 2700, [N/A], P0'
        data = hw.decode("windows", frame(platform="Windows", gpu_csv=csv, cpu_temp_C=69,
                                         cpu_package_power_W=159.2, power_mode="Performance"))
        self.assertEqual(data["temp"], 69)
        self.assertEqual(data["cpuWatts"], 159.2)
        self.assertEqual(data["mode"], "Performance")
        gpu = data["gpus"][0]
        self.assertEqual((gpu["util_pct"], gpu["memory_used_MiB"], gpu["sm_clock_MHz"]), (100, 12288, 2700))
        self.assertIsNone(gpu["fan_target_pct"])
        self.assertEqual(hw.decode("windows", frame(platform="Windows", gpu_csv=""))["gpus"], [])

    def test_invalid_frames_and_private_remote_text(self):
        for invalid in [b"{}", b"[]", b"oops", frame(memory=dict(used_bytes=8, total_bytes=2)), frame(network=None)]:
            with self.assertRaises(ValueError):
                hw.decode("linux", invalid)
        with self.assertRaises(ValueError):
            hw.decode("windows", frame())
        data = hw.decode("linux", frame(cpu_pct=float("inf"), cpu_package_temp_C=-1, network={},
                                        gpus=[{"name": "A\nB", "power_W": float("nan")}]))
        self.assertIsNone(data["cpu"])
        self.assertIsNone(data["temp"])
        self.assertIsNone(data["rx"])
        self.assertEqual(data["gpus"][0]["name"], "AB")
        json.dumps(data, allow_nan=False)

    def test_payload_framing_and_heartbeat(self):
        command, script = hw.payload("linux")
        self.assertIn(f"read({len(script)})", command)
        compile(script, "hardware_linux.py", "exec")
        command, script = hw.payload("windows")
        self.assertIn(f"1..{len(script.splitlines())}", command)
        self.assertNotIn(b"__GPU_FIELDS__", script)
        self.assertIn(b"$intervalMs = 1000", script)
        self.assertIn(b"if (-not (Test-Session))", script)
        self.assertNotIn(b"$reader.ReadLineAsync()", script)
        self.assertIn(b"$parentProcess.HasExited", script)
        self.assertIn(b"GetActiveTcpConnections", script)
        for platform in ["linux", "windows"]:
            self.assertNotIn(b"sudo", hw.payload(platform)[1])

    def test_windows_guard_only_terminates_its_own_child_on_parent_exit(self):
        child = MagicMock()
        child.__enter__.return_value = child
        child.poll.return_value = None
        with patch.object(hw, "signal", MagicMock()), patch.object(hw.os, "getppid", side_effect=[51, 51, 1]), \
                patch.object(hw.subprocess, "Popen", return_value=child) as launch, patch.object(hw.time, "sleep"):
            hw.guard_windows(51, "fixture")
        launch.assert_called_once_with(hw.command_for("fixture", "windows"))
        child.terminate.assert_called_once()
        child.kill.assert_not_called()
        with patch.object(hw, "signal", MagicMock()), patch.object(hw.os, "getppid", return_value=1), \
                patch.object(hw.subprocess, "Popen") as launch:
            hw.guard_windows(51, "fixture")
        launch.assert_not_called()

    def test_only_configured_hosts_and_independent_demand(self):
        with tempfile.TemporaryDirectory() as tmp:
            backend = NativeBackend(sources=frozenset(), cache_dir=Path(tmp), radar=Mock())
            try:
                backend.handle(dict(action="configure", ssh_hosts=["lab", "pc"], sources=[]))
                def poll(targets):
                    return backend.handle(dict(action="hardware", targets=targets))
                for targets in [[], {"unconfigured": "linux"}, {"lab": "unknown"}, {"-o": "windows"}]:
                    with self.assertRaises(ValueError):
                        poll(targets)
                def samples(link):
                    if link.host == "pc":
                        raise TimeoutError("sensitive destination")
                    yield dict(cpu=75)
                    link.stop.wait(2)
                with patch.object(hw.HardwareLink, "stream", samples):
                    selection = {"lab": "linux", "pc": "windows"}
                    poll(selection)
                    links = backend.hardware.links.copy()
                    self.assertTrue(wait_for(lambda: links["lab"].latest[0] == "online" and links["pc"].latest[0] == "offline"))
                    result = poll(selection)
                    self.assertEqual(result["lab"]["cpu"], 75)
                    self.assertEqual(result["pc"]["reason"], "timeout")
                    self.assertNotIn("sensitive", json.dumps(result))
                    self.assertEqual(backend.live.links, {})
                    self.assertIs(backend.hardware.links["lab"], links["lab"])
                    backend.handle(dict(action="configure", ssh_hosts=["lab"], sources=["codex"]))
                    self.assertTrue(links["pc"].stop.is_set())
                    self.assertFalse(links["lab"].stop.is_set())
                    self.assertEqual(poll({}), {})
                    for link in links.values():
                        link.thread.join(1)
                        self.assertFalse(link.thread.is_alive())
            finally:
                backend.close()

    def test_stale_sample_never_shows_previous_load(self):
        link = hw.HardwareLink("lab", "linux")
        link.latest = ("online", 10, {"cpu": 99})
        self.assertEqual(link.read(12)["cpu"], 99)
        self.assertEqual(link.read(13), {"state": "delayed"})

    def test_one_local_pipe_multiple_frames_and_expiry(self):
        if os.name == "nt":
            # Windows hosts run the PowerShell probe, not the Mac select loop.
            command, script = hw.payload("windows")
            self.assertIn(b"Test-Session", script)
            self.assertIn("OpenStandardInput", command)
            return
        start = subprocess.Popen
        launched = []
        def launch(args, **kwargs):
            self.assertIn("StrictHostKeyChecking=yes", args)
            self.assertIn("BatchMode=yes", args)
            self.assertEqual(args[-2], "fixture")
            script = f"import sys,time; sys.stdin.buffer.read({len(hw.payload('linux')[1])}); print({frame()!r}.decode(),flush=True); time.sleep(.08); print({frame(cpu_pct=42)!r}.decode(),flush=True); time.sleep(10)"
            child = start([sys.executable, "-IB", "-c", script], **kwargs)
            launched.append(child)
            return child
        group = hw.HardwareHosts()
        try:
            with patch("ssh_hardware.subprocess.Popen", side_effect=launch), patch.object(hw, "LEASE", 0.65):
                def read():
                    return group.sample({"fixture": "linux"}, ["fixture"])["fixture"]
                self.assertTrue(wait_for(lambda: read().get("cpu") == 42))
                self.assertEqual(len(launched), 1)
                self.assertTrue(wait_for(lambda: launched[0].poll() is not None))
                self.assertFalse(group.links["fixture"].active())
        finally:
            group.close()
