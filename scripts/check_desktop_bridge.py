"""Offline protocol v1 smoke check for source or a packaged desktop helper."""
from __future__ import annotations

import argparse
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading


def check(helper: Path | None = None) -> None:
    if not __debug__:
        raise RuntimeError("Run this check without Python optimization flags")
    backend = Path(__file__).resolve().parents[1] / "backend/native_backend.py"
    command = [str(helper.resolve())] if helper else [sys.executable, "-B", str(backend)]
    with tempfile.TemporaryDirectory(prefix="usage bridge ") as directory:
        home = Path(directory).resolve() / "测试 目录"
        codex, claude = home / "codex", home / "claude"
        (codex / "sessions").mkdir(parents=True)
        (claude / "projects").mkdir(parents=True)
        now = datetime.now(timezone.utc) - timedelta(seconds=5)
        for path, record in (
            (codex / "sessions/example.jsonl", dict(type="token_usage_record",
                payload=dict(response_id="fixture", usage=dict(output_tokens=42)))),
            (claude / "projects/example.jsonl", dict(type="assistant",
                message=dict(id="other", stop_reason="end_turn", usage=dict(output_tokens=21)))),
        ):
            path.write_text(json.dumps(dict(record, timestamp=now.isoformat())) + "\n", encoding="utf-8")
        env = dict(os.environ, HOME=str(home), USERPROFILE=str(home), CODEX_HOME=str(codex),
                   CLAUDE_CONFIG_DIR=str(claude), CLAUDE_USAGE_SNAPSHOT=str(claude / "unused.json"),
                   CODEX_USAGE_CACHE_DIR=str(home / "cache"), OPENAI_ADMIN_KEY="",
                   PYTHONIOENCODING="ascii")
        with subprocess.Popen([*command, "--sources", "codex,claude"], cwd=home, env=env,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
            # Wait for each reply before EOF. stdout is reserved for UTF-8 JSON lines.
            def request(identifier, action, **fields):
                frame = dict(id=identifier, action=action, **fields)
                process.stdin.write((json.dumps(frame, ensure_ascii=False) + "\r\n").encode("utf-8"))
                process.stdin.flush()
                line = process.stdout.readline(32 * 1024 * 1024 + 1)
                assert line.endswith(b"\n"), f"Missing or oversized reply {identifier}"
                reply = json.loads(line.decode("utf-8"))
                assert reply["id"] == identifier and reply["ok"], reply.get("error", identifier)
                return reply["result"]

            timer = threading.Timer(30, process.kill)
            timer.start()
            try:
                hello = request(1, "hello")
                assert hello["protocol"] == 1 and hello["bundled_python"] == bool(helper)
                config = request(2, "configure", sources=["codex", "claude"], ssh_hosts=[])
                assert config["sources"] == ["claude", "codex"]
                assert Path(request(3, "check")["codex_home"]) == codex
                local = request(4, "report", report="local-usage", days=1)
                assert local["ok"] and local["data"]["sessions"]["session_files"] == 1
                assert request(5, "report", report="claude-usage", days=1)["ok"]
                prices = request(6, "report", report="mac-prices")
                assert prices["bundled"] and prices["models"] and prices["attempted"] == 0
                live = request(7, "report", report="mac-live", codex=True, claude=True, compact=True)
                assert live["priceVersion"] == prices["version"] and "speed" in live
                first = (now.date() - timedelta(days=1)).isoformat()
                history = request(8, "report", report="mac-history", first=first, scope="local", timeZone="UTC")
                assert {row["source"]: row["output"] for row in history["rows"]} == {"codex": 42, "claude": 21}
                assert request(9, "report", report="mac-quota", windows=[]) == {}
                assert request(10, "hardware", targets={}) == {}
                assert request(11, "radar")["disabled"]
                assert request(12, "configure", sources=[])["sources"] == []
                assert request(13, "report", report="local-usage")["data"]["disabled"]
                process.stdin.close()
                assert process.wait(timeout=10) == 0 and process.stdout.read() == b""
            finally:
                timer.cancel()
                if process.poll() is None:
                    process.kill()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--helper", type=Path, help="Frozen usage-helper executable")
    check(parser.parse_args().helper)
    print("Desktop bridge v1 OK (13 requests, synthetic Codex 42 + Claude 21)")
