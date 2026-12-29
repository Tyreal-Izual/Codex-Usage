"""Check documented source commands and paths saved by previous installs."""
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import claude_usage
import claude_usage_refresher
import claude_usage_statusline
import codex_radar
import isambard_status
from tests import ROOT


class CheckoutTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="usage checkout ")
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.env = dict(os.environ, HOME=temp.name, USERPROFILE=temp.name, CODEX_HOME=temp.name,
                        CLAUDE_CONFIG_DIR=temp.name, CODEX_USAGE_CACHE_DIR=temp.name,
                        CLAUDE_USAGE_SNAPSHOT=str(self.home / "snapshot.json"), PYTHONUTF8="1")

    def command(self, script, *args):
        return subprocess.run([sys.executable, "-B", str(ROOT / script), *args],
                              cwd=self.home, env=self.env, text=True, encoding="utf-8",
                              capture_output=True, timeout=15, check=True).stdout

    def test_cli_and_web_entrypoints_outside_checkout(self):
        for script in ("codex_usage", "claude_usage", "codex_radar", "codex_claude_usage_web"):
            with self.subTest(script=script):
                self.assertIn("--help", self.command(f"backend/{script}.py", "--help"))

    def test_saved_claude_paths_still_work(self):
        script = "claude_usage_statusline.py"
        command = shlex.join([sys.executable, str(ROOT / script)])
        file = self.home / "settings.json"
        file.write_text(json.dumps({"statusLine": {"command": command}}))
        before = file.read_bytes()
        self.assertTrue(claude_usage.statusline_is_installed(self.home))
        self.assertIn("Installed: yes", self.command(script, "--status"))
        self.assertIn("Installed: yes", self.command("backend/" + script, "--status"))
        self.assertFalse(claude_usage_statusline.is_ours({"command": command + ".backup"}))
        self.assertIn("--once", self.command("claude_usage_refresher.py", "--help"))
        self.assertEqual(file.read_bytes(), before)

    def test_checkout_relative_fallbacks_stay_at_root(self):
        with patch.dict(os.environ, {"CLAUDE_USAGE_PROJECT_DIR": ""}):
            self.assertEqual(claude_usage_refresher.project_directory(), ROOT)
        self.assertEqual(codex_radar.LEGACY_CACHE_PATH, ROOT / "codex_radar_snapshot.json")
        self.assertEqual(isambard_status.LEGACY_CACHE_PATH, ROOT / "isambard_status_snapshot.json")
