#!/usr/bin/env python3
"""Smoke-test release or development helpers with isolated account data."""
import argparse
from datetime import datetime, timedelta, timezone
import json
import os
import plistlib
import sqlite3
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def check_build_target(app: Path, sdk: str) -> None:
    """Verify each architecture of the signed app's main executable."""
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    binary = app / "Contents/MacOS" / info["CFBundleExecutable"]
    minimum = info["LSMinimumSystemVersion"]
    architectures = subprocess.check_output(["xcrun", "lipo", "-archs", binary], text=True).split()
    if not architectures:
        raise ValueError(f"No Mach-O architectures in {binary}")
    for arch in architectures:
        output = subprocess.check_output(["xcrun", "vtool", "-arch", arch, "-show-build", binary], text=True)
        fields = dict(line.split() for line in output.splitlines()
                      if line.strip().startswith(("platform ", "minos ", "sdk ")))
        expected = {"platform": "MACOS", "minos": minimum, "sdk": sdk}
        if fields != expected:
            raise ValueError(f"{binary.name} ({arch}) has {fields}, expected {expected}")
        print(f"{binary.name} ({arch}): minos {minimum}, sdk {sdk}")


def check(app: Path, *, https: bool = False, development: bool = False) -> None:
    updater = app.resolve() / "Contents/Helpers/UsageUpdate"
    if development:
        assert not updater.exists(), "Development build includes the release updater"
    else:
        assert os.access(updater, os.X_OK), "Release updater is missing"
        subprocess.run(["codesign", "--verify", "--strict", str(updater)], check=True)
    helper = app.resolve() / "Contents/Resources/helper/usage-helper"
    sample = json.loads((helper.parent.parent / "report-preview.json").read_text())
    assert {row["id"] for row in sample["models"]} == {"gpt-6.1-sol", "claude-opus-5"}
    assert sum(row["generating"] for row in sample["models"]) == 3
    assert all("account" not in row and "tokenUsage" not in row for row in sample["quotas"])
    art = json.loads((helper.parent.parent / "vehicles.json").read_text(encoding="utf-8"))
    assert art["version"] == 1 and len(art["vehicles"]) == 13
    assert {model["key"] for model in art["vehicles"]} == {
        "walk", "bicycle", "ebike", "motorcycle", "car", "sportsCar", "bulletTrain",
        "raceCar", "maglev", "jetliner", "fighterJet", "hypersonic", "rocket",
    }
    with tempfile.TemporaryDirectory() as directory:
        home = Path(directory)
        codex = home / "codex"
        claude = home / "claude"
        codex.mkdir()
        claude.mkdir()
        env = {"HOME": str(home), "PATH": "/usr/bin:/bin", "CODEX_HOME": str(codex),
               "CLAUDE_CONFIG_DIR": str(claude), "CODEX_USAGE_CACHE_DIR": str(home / "cache"),
               "TMPDIR": os.environ.get("TMPDIR", "/tmp")}
        def run(*args: str, payload: str = "", timeout: int = 15) -> str:
            result = subprocess.run([str(helper), *args], input=payload, capture_output=True,
                                    text=True, env=env, timeout=timeout, check=True)
            return result.stdout

        with sqlite3.connect(codex / "state_5.sqlite") as db:
            db.execute("CREATE TABLE threads(model TEXT, tokens_used INTEGER)")
            db.execute("INSERT INTO threads VALUES ('fixture', 42)")
        run("--check")
        trust = json.loads(run("--check-tls"))
        assert trust["ok"] and trust["ca_certificates"] > 0
        assert trust["certificate_verification"] and trust["hostname_verification"]
        if https:
            assert json.loads(run("--check-https", timeout=40))["ok"]
        replies = {r["id"]: r for r in map(json.loads, run("--sources", "codex", payload=(
            '{"id":1,"action":"hello"}\n'
            '{"id":2,"action":"report","report":"local-usage"}\n'
        )).splitlines())}
        assert replies[1]["result"]["protocol"] == 1
        assert replies[1]["result"]["bundled_python"] is (not development), "Helper does not match the requested build mode"
        if development:
            assert not (helper.parent / "_internal").exists(), "Development bundle retained frozen libraries"
        else:
            for notice in ("Python.txt", "PyInstaller.txt", "OpenSSL.txt", "Zstandard.txt", "AgentSpeed.txt"):
                assert (helper.parent / "Licenses" / notice).stat().st_size > 0, notice
        assert replies[2]["result"]["data"]["sqlite_threads"]["selected"]["tokens_used_sum"] == 42
        # Execute the shipped SSH worker in an isolated fixture shell.
        bin_dir = home / "bin"
        bin_dir.mkdir()
        (bin_dir / "python3").symlink_to(sys.executable)
        fake_ssh = bin_dir / "ssh"
        fake_ssh.write_text('#!/bin/sh\nfor arg do command=$arg; done\nexec /bin/sh -c "$command"\n')
        fake_ssh.chmod(0o700)
        env["PATH"] = str(bin_dir) + ":/usr/bin:/bin"
        session_dir = codex / "sessions/2026/12/01"
        session_dir.mkdir(parents=True)
        session = session_dir / "rollout-12345678-abcd-4321-abcd-123456789abc.jsonl"
        session.write_text(json.dumps({"payload": {"info": {"total_token_usage": {"total_tokens": 17}}}}))
        host_replies = {r["id"]: r for r in map(json.loads, run("--sources", "codex", payload=(
            '{"id":1,"action":"configure","sources":["codex"],"ssh_hosts":["fixture"]}\n'
            '{"id":2,"action":"report","report":"host-usage"}\n'
        )).splitlines())}
        host_data = host_replies[2]["result"]["data"]
        assert host_data["hosts"]["fixture"]["totals"]["total_tokens"] == 17
        assert host_data["combined"]["totals"]["total_tokens"] == 17
        assert host_data["model_usage"]["total_tokens"] == 17
        # The new local monitor has its own report slot and a request-based counter.
        live = session_dir / "live.jsonl"
        stamp = datetime.now(timezone.utc).isoformat()
        live.write_text(json.dumps({"timestamp": stamp, "type": "session_meta",
                                    "payload": {"id": "fixture-thread"}}) + "\n" +
                        json.dumps({"timestamp": stamp, "type": "token_usage_record",
                                    "payload": {"response_id": "live-test", "usage": {"output_tokens": 42}}}) + "\n")
        (codex / "session_index.jsonl").write_text(
            json.dumps({"id": "fixture-thread", "thread_name": "Fixture display name"}) + "\n")
        reply = json.loads(run("--sources", "codex", payload=(
            '{"id":1,"action":"report","report":"mac-live","codex":true}\n'
        )))
        assert reply["result"]["sources"]["codex"]["output"] == 42
        assert "traffic" not in reply["result"]
        assert len(reply["result"]["estimatedHistory"]) == 300
        assert "mock" not in reply["result"]
        assert "board" not in reply["result"]
        # API previews may request every device, but the normal meter retains
        # its own scope. No public endpoint or active SSH host in this test.
        audit = json.loads(run("--sources", "codex", payload=(
            '{"id":1,"action":"report","report":"mac-live","codex":true,"compact":true,'
            '"live_local":false,"mock_run":"fixture-only"}\n'
        )))["result"]
        assert audit["speed"] == 0 and audit["sources"]["codex"]["output"] == 0
        assert audit["mock"]["connected"] == 1 and "frame" not in audit["mock"]
        assert "live-test" not in json.dumps(audit["mock"])
        assert reply["result"]["agents"][0]["performance"]["samples"] == 0
        # Run the bundled live worker over the fixture SSH pipe. Disable local
        # reads so a missing remote resource cannot be masked by local data.
        with subprocess.Popen([str(helper), "--sources", "codex"], stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, text=True, env=env) as bridge:
            def exchange(**request):
                bridge.stdin.write(json.dumps(dict(id=1, **request)) + "\n")
                bridge.stdin.flush()
                return json.loads(bridge.stdout.readline())["result"]

            exchange(action="configure", sources=["codex"], ssh_hosts=["fixture"])
            for expected in (42, 50):
                deadline = time.monotonic() + 12
                while True:
                    current = exchange(action="report", report="mac-live", live_local=False,
                                       live_hosts=["fixture"], codex=True, compact=True)
                    if current["sources"]["codex"]["output"] == expected:
                        break
                    assert time.monotonic() < deadline, current["devices"]
                    time.sleep(0.1)
                assert current["devices"]["fixture"]["state"] == "online"
                if expected == 42:
                    with live.open("a") as stream:
                        stream.write(json.dumps({"timestamp": datetime.now(timezone.utc).isoformat(),
                                                 "type": "token_usage_record",
                                                 "payload": {"response_id": "append", "usage": {"output_tokens": 8}}}) + "\n")
            request = dict(action="report", report="mac-live", live_local=False, live_hosts=["fixture"],
                           codex=True, board="all", compact=True)
            deadline = time.monotonic() + 12
            while True:
                current = exchange(**request, sshNames="board")
                if any(a.get("threadName") == "Fixture display name" for a in current["board"]["agents"]):
                    break
                assert time.monotonic() < deadline, "SSH thread name unavailable"
                time.sleep(0.1)
            assert "fixture-thread" not in json.dumps(current)
            assert "Fixture display name" not in json.dumps(exchange(**request))
            exchange(action="configure", sources=["codex"], ssh_hosts=[])
            bridge.stdin.close()
            assert bridge.wait(timeout=10) == 0
        # Consume the bundled probes in a fake SSH process without touching a real machine.
        original_ssh = fake_ssh.read_bytes()
        fake_ssh.write_text("""#!/usr/bin/env python3
import json, re, sys, time
command = sys.argv[-1]
if 'scriptblock' in command:
    count = int(re.search(r'1[.][.]([0-9]+)', command).group(1))
    script = b''.join(sys.stdin.buffer.readline() for _ in range(count))
    assert b'$intervalMs = 1000' in script and b'__GPU_FIELDS__' not in script
else:
    count = int(re.search(r'read[(]([0-9]+)[)]', command).group(1))
    script = sys.stdin.buffer.read(count)
    assert b'def snapshot(' in script
    compile(script, 'hardware_linux.py', 'exec')
print(json.dumps(dict(platform='Windows', memory=dict(total_bytes=1024, used_bytes=128),
                      disks=[], network={}, gpus=[], gpu_csv='', cpu_pct=12)), flush=True)
time.sleep(8)
""")
        with subprocess.Popen([str(helper), "--sources", "codex"], stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, text=True, env=env) as bridge:
            targets = {"fixture1": "linux", "fixture2": "windows"}
            exchange(action="configure", sources=[], ssh_hosts=list(targets))
            deadline = time.monotonic() + 6
            while True:
                states = exchange(action="hardware", targets=targets)
                if all(states[h].get("cpu") == 12 for h in targets):
                    break
                assert time.monotonic() < deadline, states
                time.sleep(0.1)
            assert exchange(action="hardware", targets={}) == {}
            bridge.stdin.close()
            assert bridge.wait(timeout=10) == 0
        fake_ssh.write_bytes(original_ssh)
        claude_projects = claude / "projects/fixture"
        claude_projects.mkdir(parents=True)
        (claude_projects / "history.jsonl").write_text(json.dumps({
            "type": "assistant", "requestId": "fixture", "message": {
                "id": "fixture", "model": "smoke", "usage": {"input_tokens": 11, "output_tokens": 6}}}))
        claude_replies = {r["id"]: r for r in map(json.loads, run("--sources", "claude", payload=(
            '{"id":1,"action":"configure","sources":["claude"],"ssh_hosts":["fixture"]}\n'
            '{"id":2,"action":"report","report":"claude-host-usage"}\n'
        )).splitlines())}
        claude_data = claude_replies[2]["result"]["data"]
        assert claude_data["hosts"]["fixture"]["totals"]["total_tokens"] == 17
        assert claude_data["model_usage"]["total_tokens"] == 17
        assert claude_data["model_usage"]["additional_ssh_tokens"] == 0
        run("--statusline", "--install")
        command = json.loads((claude / "settings.json").read_text())["statusLine"]["command"]
        assert ("claude_usage_statusline.py" if development else "--statusline") in command
        payload = '{"rate_limits":{"five_hour":{"used_percentage":12,"resets_at":2000000000}}}'
        run("--statusline", payload=payload)
        assert json.loads((claude / "usage-dashboard.json").read_text())["rate_limits"]["five_hour"]["used_percentage"] == 12
        # No trusted project in this isolated home. Manual refresh must retain
        # the last limits and return local history without launching a real CLI.
        env["CLAUDE_BIN"] = "/usr/bin/false"
        manual = json.loads(run("--sources", "claude", payload=(
            '{"id":1,"action":"report","report":"claude-usage","force":true}\n'
        )))["result"]["data"]
        assert manual["rate_limits"]["manual_refresh_error"] == "unconfigured"
        assert manual["rate_limits"]["five_hour"]["used_percentage"] == 12
        assert manual["local_usage"]["token_totals"]["total_tokens"] == 17
        del env["CLAUDE_BIN"]
        run("--statusline", "--uninstall")
        assert "statusLine" not in json.loads((claude / "settings.json").read_text())
        run("--refresh-claude", "--help")
        terminal = run("--codex", "local-usage", "--no-colour")
        assert "Codex Local Usage Summary" in terminal and "fixture" in terminal
        run("--codex", "export", "--report", "local-usage", "--format", "json", "--output-dir", str(home / "exports"))
        assert len(list((home / "exports").glob("*.json"))) == 1
        # The compact, background path must sum concurrent Codex and both
        # Claude readers even when no dashboard rows have been requested.
        parallel = home / "parallel"
        (parallel / "sessions").mkdir(parents=True)
        (parallel / "projects").mkdir()
        env.update(CODEX_HOME=str(parallel), CLAUDE_CONFIG_DIR=str(parallel))
        now = datetime.now(timezone.utc)

        def event(ago, kind, **fields):
            timestamp = (now - timedelta(seconds=ago)).isoformat()
            return json.dumps(dict(timestamp=timestamp, type=kind, **fields)) + "\n"

        (parallel / "sessions" / "codex.jsonl").write_text(
            event(11, "event_msg", payload={"type": "thread_settings_applied",
                   "thread_settings": {"service_tier": "ultrafast", "model": "gpt-6.1-sol", "reasoning_effort": "xhigh"}}) +
            event(10, "event_msg", payload={"type": "task_started"}) +
            event(7, "token_usage_record", payload={"response_id": "cx", "usage": {"output_tokens": 90}}) +
            event(5, "event_msg", payload={"type": "task_started"}))
        for entry, output in [("cli", 60), ("claude-desktop", 30)]:
            (parallel / "projects" / f"{entry}.jsonl").write_text(
                event(10, "api-request", entrypoint=entry) +
                event(7, "assistant", message={"id": entry, "stop_reason": "end_turn",
                                               "usage": {"output_tokens": output}}) +
                event(5, "api-request"))
        result = json.loads(run("--sources", "codex,claude", payload=(
            '{"id":1,"action":"report","report":"mac-live","codex":true,"claude":true,"compact":true}\n'
        )))["result"]
        assert result["generating"] == 3 and result["speed"] == 60
        meters = json.loads(run("--sources", "codex,claude", payload=(
            '{"id":1,"action":"report","report":"mac-live","codex":true,"claude":true,'
            '"compact":true,"orbScopes":["codex","code","desktop","claude","all"],'
            '"orbMetrics":{"cost":["all"],"performance":["codex"]}}\n'
        )))["result"]
        assert meters["speed"] == result["speed"]
        assert set(meters["orbPeaks"]) == {"codex", "code", "desktop", "claude", "all"}
        assert all(k not in meters for k in ("agents", "board", "mock", "history"))
        assert all("unpricedRate" in row for row in meters["sources"].values())
        assert "thinking" in meters["sources"]["codex"] and "thinking" not in meters["sources"]["claude"]
        assert "orbPeaks" not in result
        cockpit = json.loads(run("--sources", "codex,claude", payload=(
            '{"id":1,"action":"report","report":"mac-live","codex":true,"claude":true,'
            '"compact":true,"board":"claude"}\n'
        )))["result"]
        assert cockpit["board"]["speed"] == 30 and cockpit["speed"] == 60
        assert len(cockpit["board"]["agents"]) == 2 and "mock" not in cockpit
        assert [result["sources"][s]["speed"] for s in ("codex", "claude", "desktop")] == [30, 20, 10]
        panel = json.loads(run("--sources", "codex", payload=(
            '{"id":1,"action":"report","report":"mac-live","codex":true}\n'
        )))["result"]
        assert (panel["agents"][0]["tier"], panel["agents"][0]["effort"]) == ("ultrafast", "xhigh")
        prices = json.loads(run("--sources", "codex", payload=(
            '{"id":1,"action":"report","report":"mac-prices"}\n'
        )))["result"]
        assert prices["version"] == panel["priceVersion"] and prices["attempted"] == 0
        assert len({m["id"] for m in prices["models"]}) == len(prices["models"]) == 214
        assert len({m["provider"] for m in prices["models"]}) == 13
        assert sum(m.get("free", False) for m in prices["models"]) == 3
        assert sum(m["requests"] for m in panel["models"]) == panel["sources"]["codex"]["requests"]
        rate = next(m for m in prices["models"] if m["id"] == "gpt-6.1-sol")
        assert rate["fast"]["prices"]["output"] > rate["prices"]["output"]
        cost = panel["sources"]["codex"]["modes"]["ultrafast"]
        assert cost["requests"] == 1 and cost["cost"] == 90 * rate["ultrafast"]["prices"]["output"] / 1e6
        quota = json.loads(run("--sources", "codex", payload=json.dumps({
            "id": 1, "action": "report", "report": "mac-quota",
            "windows": [{"source": "codex", "seconds": 18000, "reset": now.timestamp() + 3600,
                         "at": now.timestamp(), "used": 25, "plan": "fixture"}],
        }) + "\n"))["result"]["codex-18000"]
        assert quota["requests"] == 1 and quota["cost"] == cost["cost"]
        assert abs(quota["cap"] - 4 * cost["cost"]) < 1e-9
        # History stays outside the dashboard report registry and only returns daily aggregates.
        first = (datetime.now() - timedelta(days=60)).date().isoformat()
        history = json.loads(run("--sources", "codex,claude", payload=json.dumps({
            "id": 1, "action": "report", "report": "mac-history", "first": first,
        }) + "\n"))["result"]
        assert {row["source"] for row in history["rows"]} == {"codex", "claude", "desktop"}
        assert sum(row["output"] for row in history["rows"]) == 180
        assert all("project" not in row and "id" not in row for row in history["rows"])
        # Frozen Python must resolve the time zones supplied by the Swift calendar.
        for zone in ("Europe/London", "Asia/Shanghai"):
            zoned = json.loads(run("--sources", "codex,claude", payload=json.dumps({
                "id": 1, "action": "report", "report": "mac-history", "first": first, "timeZone": zone,
            }) + "\n"))["result"]
            assert sum(row["output"] for row in zoned["rows"]) == 180
        # The fixture points SSH at a mirror of this Mac. Combined output
        # should match the local result exactly, even with copied archives.
        for scope in ("all", "ssh:fixture"):
            payload = json.dumps(dict(id=1, action="configure", sources=["codex","claude"],
                                      ssh_hosts=["fixture"])) + "\n"
            payload += json.dumps(dict(id=2, action="report", report="mac-history", first=first,
                                       scope=scope, force=True)) + "\n"
            replies = {row["id"]: row for row in map(json.loads, run(
                "--sources", "codex,claude", payload=payload, timeout=25).splitlines())}
            scoped = replies[2]["result"]
            assert scoped["devices"]["fixture"]["state"] == "online"
            assert scoped["rows"] == history["rows"]
    print("Bundle checks passed: CA trust, private pipes, SQLite, SSH usage, capture, refresher entry point and CLI export."
          + (" Public HTTPS probes passed." if https else ""))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--https", action="store_true", help="Also probe public HTTPS without account data")
    parser.add_argument("--development", action="store_true", help="Check the source-backed helper and absence of frozen libraries")
    parser.add_argument("--expect-sdk", help="Check the Mach-O SDK version and the deployment target against Info.plist")
    parser.add_argument("--target-only", action="store_true", help="Only check the executable's build target")
    args = parser.parse_args()
    if args.target_only and not args.expect_sdk:
        parser.error("--target-only requires --expect-sdk")
    if args.expect_sdk:
        check_build_target(args.app, args.expect_sdk)
    if not args.target_only:
        check(args.app, https=args.https, development=args.development)
