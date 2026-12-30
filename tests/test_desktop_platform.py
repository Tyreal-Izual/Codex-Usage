"""Host platform compatibility. All paths, account data and SSH children are synthetic."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import desktop_platform as desktop
import hardware_pipes
import ssh_hardware
import usage_common
import usage_reports
from local_activity import ProcessTraffic
from scripts.check_desktop_bridge import check


class DesktopTests(unittest.TestCase):
    def test_source_protocol_in_isolated_unicode_home(self):
        check()

    def test_windows_cache_and_cli_discovery(self):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory).resolve() / "本地 用户"
            cli = home / ".local/bin/claude.exe"
            cli.parent.mkdir(parents=True)
            cli.touch(mode=0o755)
            with (patch("sys.platform", "win32"), patch("pathlib.Path.home", return_value=home),
                  patch("shutil.which", return_value=None), patch.dict(os.environ, {}, clear=True)):
                self.assertEqual(usage_common.cache_directory(), home / "AppData/Local/codex-usage")
                self.assertEqual(usage_common.find_claude_binary(), cli)
                os.environ["LOCALAPPDATA"] = str(home / "Local")
                self.assertEqual(usage_common.cache_directory(), home / "Local/codex-usage")
                os.environ["CODEX_USAGE_CACHE_DIR"] = str(home / "override")
                self.assertEqual(usage_common.cache_directory(), home / "override")
                self.assertEqual(desktop.system_ca_bundles(), ())

    def test_packaged_catalogue_depends_on_local_os(self):
        resources = Path.cwd() / "Usage.app/Contents/Resources"
        with (patch.object(sys, "frozen", True, create=True),
              patch.object(sys, "executable", str(resources / "helper/usage-helper"))):
            with patch("sys.platform", "darwin"):
                self.assertEqual(desktop.price_catalogue(), resources / "model-prices.json")
                self.assertEqual(desktop.cache_root(), Path.home() / "Library/Caches")
            with patch("sys.platform", "win32"):
                self.assertEqual(desktop.price_catalogue(), Path(desktop.__file__).with_name("model-prices.json"))

    def test_windows_manual_refresh_keeps_snapshot_without_posix_capture(self):
        with (patch("sys.platform", "win32"), patch("claude_usage_refresher.refresh_for_dashboard") as capture,
              patch("claude_usage.collect_usage", return_value={"rate_limits": {"captured_at_epoch": 123}})):
            data, errors = usage_reports.collect_report("claude-usage", 10, 1, 7, "1d", None,
                                                        [], False, False, force_refresh=True)
            self.assertFalse(errors)
            self.assertEqual(data["rate_limits"], {"captured_at_epoch": 123, "manual_refresh_error": "unsupported"})
            capture.assert_not_called()

    def test_macos_capture_and_traffic_still_use_existing_providers(self):
        with (patch("sys.platform", "darwin"), patch("claude_usage_refresher.refresh_for_dashboard") as capture,
              patch("subprocess.run", side_effect=subprocess.TimeoutExpired("nettop", 1.5)) as run):
            self.assertIs(desktop.refresh_claude(), capture.return_value)
            capture.assert_called_once_with()
            self.assertIsNone(ProcessTraffic().sample({"codex"}))
            self.assertEqual(run.call_args.args[0][0], "/usr/bin/nettop")

    def test_windows_traffic_unavailable_without_launching_nettop(self):
        with patch("sys.platform", "win32"), patch("subprocess.run") as run:
            self.assertIsNone(ProcessTraffic().sample({"codex"}))
            run.assert_not_called()

    def test_windows_client_owns_ssh_even_for_powershell_target(self):
        with patch("sys.platform", "win32"), patch("hardware_pipes.frames", return_value=(line for line in ())) as pipe:
            self.assertEqual(list(ssh_hardware.HardwareLink("fixture", "windows").stream()), [])
            self.assertEqual(pipe.call_args.args[0], ssh_hardware.command_for("fixture", "windows"))
            self.assertTrue(pipe.call_args.kwargs["windows"])
            self.assertFalse(pipe.call_args.kwargs["heartbeat"])

    def windows_frames(self, script, *, timeout=3, source=b"payload", limit=64):
        return hardware_pipes.frames([sys.executable, "-IBu", "-c", script], source,
                                     windows=True, heartbeat=False, active=lambda: True,
                                     timeout=timeout, limit=limit)

    def test_threaded_pipes_read_split_frames_and_detect_eof(self):
        frames = self.windows_frames(
            "import sys,time; assert sys.stdin.buffer.read(7)==b'payload'; "
            "sys.stdout.buffer.write(b'one'); time.sleep(.05); sys.stdout.buffer.write(b'1\\r\\ntwo\\n')")
        self.assertEqual(next(frames).strip(), b"one1")
        self.assertEqual(next(frames), b"two")
        with self.assertRaises(ConnectionError):
            next(frames)

    def test_threaded_pipe_bounds_unterminated_frames(self):
        with self.assertRaisesRegex(ValueError, "Oversized frame"):
            next(self.windows_frames("import sys; sys.stdin.buffer.read(7); print('x'*65,end='')"))

    def test_threaded_pipe_timeout_even_when_child_never_reads(self):
        with self.assertRaises(TimeoutError):
            next(self.windows_frames("import time; time.sleep(10)", timeout=0.3, source=b"x" * 2**20))
