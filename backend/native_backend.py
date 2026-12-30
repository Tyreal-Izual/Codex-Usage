#!/usr/bin/env python3
"""Private JSON-lines bridge for desktop clients. No HTTP listener or web assets."""
from __future__ import annotations

import argparse
import json
import sys
import threading
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any, TextIO

import claude_usage
from claude_host_usage import ClaudeHostUsage
from codex_host_usage import HostUsage, host_list
import codex_radar
import codex_usage
from local_activity import LocalActivity, ProcessTraffic
from local_prices import PriceStore
from quota_usage import QuotaUsage
from report_preview import PreviewWindow
from report_details import selection as preview_selection
from ssh_live import LiveHosts
from ssh_hardware import HardwareHosts
from usage_common import cache_directory, tls_diagnostics
from usage_history import UsageHistory
from usage_reports import MAX_HISTORY_DAYS, REPORTS, collect_report, report_has_error
from usage_sources import SOURCES, SourceCache, check_environment, resolve_sources

MAX_LINE_BYTES = 64 * 1024
# Protocol v1 names are shared by desktop clients, independent of their OS.
DESKTOP_REPORTS = frozenset({"mac-live", "mac-prices", "mac-quota", "mac-history"})


class NativeBackend:
    def __init__(self, *, sources: frozenset[str], cache_dir: Path,
                 radar: Any = None) -> None:
        self.sources = sources
        self.cache_dir = cache_dir
        self.hosts = ()
        self.live = LiveHosts()
        self.hardware = HardwareHosts()
        self.activity = LocalActivity(codex_usage.CODEX_HOME, claude_usage.CLAUDE_HOME)
        self.quotas = QuotaUsage(codex_usage.CODEX_HOME, claude_usage.CLAUDE_HOME)
        self.prices = PriceStore(cache_dir)
        self.history = UsageHistory(codex_usage.CODEX_HOME, claude_usage.CLAUDE_HOME, cache_dir)
        self.preview = None
        self.traffic = ProcessTraffic()
        self.traffic_session = None
        self.host_usage = HostUsage(cache_dir)
        self.claude_host_usage = ClaudeHostUsage(cache_dir)
        # Native reports are only inspected and serialized; immutable sharing avoids
        # cloning every cached response while legacy callers retain mutable copies.
        self.cache = SourceCache(shared_snapshots=True)
        self.lock = threading.RLock()
        self.radar = radar or codex_radar.RadarService(cache_dir / "codex_radar_snapshot.json")
        self.radar.set_enabled("radar" in sources)
        if "radar" in sources:
            self.radar.start()

    def handle(self, request: dict[str, Any]) -> dict[str, Any]:
        action = request.get("action")
        with self.lock:
            if action == "configure":
                sources = request.get("sources")
                if (not isinstance(sources, list) or
                        any(not isinstance(s, str) or s not in SOURCES for s in sources)):
                    raise ValueError("sources must contain only codex, claude, isambard, radar")
                configured = host_list(request.get("ssh_hosts", []))
                if configured != self.hosts or self.sources != frozenset(sources):
                    self.preview = None
                self.hosts = configured
                self.hardware.retain(configured)
                self.sources = frozenset(sources)
                self.live.configure(configured, self.sources.intersection(("codex", "claude")))
                self.radar.set_enabled("radar" in self.sources)
                if "radar" in self.sources:
                    self.radar.start()
            enabled, hosts = self.sources, self.hosts
            if action == "hardware":
                # Read only the latest samples. All SSH work happens on per-host threads.
                return self.hardware.sample(request.get("targets"), hosts)
            if action == "stop-preview":
                if self.preview is not None and self.preview.run == request.get("mock_run"):
                    self.preview = None
                    keep = set(host_list(request.get("live_hosts", []))).intersection(hosts)
                    self.live.configure(keep, enabled.intersection(("codex", "claude")))
                return {}
            if action == "report" and request.get("report") == "mac-live":
                selected = enabled.intersection(s for s in ("codex", "claude") if request.get(s) is True)
                live_hosts = host_list(request.get("live_hosts", []))
                if not set(live_hosts).issubset(hosts):
                    raise ValueError("Live devices must be configured SSH hosts")
                traffic_only = request.get("trafficOnly") is True
                run_id = request.get("mock_run")
                if not traffic_only and isinstance(run_id, str) and 0 < len(run_id) <= 64:
                    fields = preview_selection(request.get("previewSections"))
                    if self.preview is None or self.preview.run != run_id or self.preview.fields != fields:
                        self.preview = PreviewWindow(run_id, fields)
                else:
                    self.preview = None
                preview = self.preview
                requested = hosts if preview is not None else live_hosts
                board = request.get("board") if not traffic_only else None
                if board not in ("all", "codex", "claude"):
                    board = None
                name_scope = request.get("sshNames")
                menu_names = name_scope == "all" and request.get("compact") is not True
                board_names = board is not None and name_scope in ("board", "all")
                remote = self.live.sample(() if traffic_only else requested, selected, pause=traffic_only,
                                          board=board is not None,
                                          name_hosts=live_hosts if menu_names or board_names else ())
        if action in {"hello", "configure"}:
            return {"protocol": 1, "sources": sorted(enabled),
                    "bundled_python": bool(getattr(sys, "frozen", False)),
                    "detected_sources": sorted(resolve_sources("auto", codex_usage.CODEX_HOME)),
                    "admin_enabled": bool(codex_usage.admin_api_key())}
        if action == "check":
            return check_environment(codex_usage.CODEX_HOME, enabled, self.cache_dir)
        force = request.get("force") is True
        if action == "radar":
            if "radar" not in enabled:
                return {"available": False, "disabled": True, "data": None}
            if force:
                self.radar.refresh_if_due(force=True, wait_for_active=True)
            return self.radar.snapshot()
        if action == "report" and request.get("report") == "mac-prices":
            return self.prices.report(refresh=request.get("refresh") is True, force=force)
        if action == "report" and request.get("report") == "mac-history":
            scope = request.get("scope", "all")
            if scope in ("all", "local"):
                selected_hosts = hosts if scope == "all" else ()
                local = True
            elif isinstance(scope, str) and scope.startswith("ssh:") and scope[4:] in hosts:
                selected_hosts = (scope[4:],)
                local = False
            else:
                raise ValueError("Unknown history device")
            if request.get("cached") is True:
                return self.history.cached(enabled, request.get("first"), hosts=selected_hosts, local=local,
                                           time_zone=request.get("timeZone"))
            return self.history.report(enabled, self.prices.table, request.get("first"), force=force,
                                       time_zone=request.get("timeZone"),
                                       rebuild=force and request.get("rebuild") is True,
                                       hosts=selected_hosts, local=local, configured=hosts,
                                       offline=self.live.offline_hosts() if selected_hosts else ())
        if action == "report" and request.get("report") == "mac-quota":
            return self.quotas.report(request.get("windows", []), enabled, self.prices.table,
                                      preview=request.get("quotaPreview") is True,
                                      report_install=request.get("quotaInstall"))
        if action == "report" and request.get("report") == "mac-live":
            # Viewing network counters alone must not start reading session logs.
            snapshot = {} if request.get("trafficOnly") is True else self.activity.snapshot(
                selected, compact=request.get("compact") is True, prices=self.prices.table,
                remote={h: s for h, s in remote.items() if h in live_hosts},
                local=request.get("live_local") is not False, scan_for_mock=preview is not None, board=board,
                detail=request.get("boardDetail") if board else None,
                orbs=request["orbScopes"][:8] if isinstance(request.get("orbScopes"), list) else (),
                orb_metrics=request.get("orbMetrics"), include_models=request.get("includeModels") is not False)
            if preview is not None:
                snapshot["mock"] = preview.sample(self.activity, remote, snapshot["timestamp"],
                    prices=self.prices.table,
                    max_models=self.integer(request, "reportMaxModels", 16, 0, 16),
                    interval=self.integer(request, "reportInterval", 5, 5, 300),
                    heartbeat=self.integer(request, "reportHeartbeat", 50, 30, 900))
            # Names are display-only. Keep them outside usage, reporting and saved snapshots.
            display = []
            if board_names:
                display.extend(snapshot.get("board", {}).get("agents", ()))
            if menu_names:
                display.extend(snapshot.get("agents", ()))
            self.live.label_agents(display)
            sampling = selected and request.get("traffic") is True
            session = request.get("trafficSession") if sampling else None
            # The UI may pause all polls between disabling and re-enabling
            # sampling. A new session then needs a fresh baseline even if the
            # helper never saw a request with traffic disabled.
            if session != self.traffic_session or (not sampling and self.traffic.selection):
                self.traffic = ProcessTraffic()
                self.traffic_session = session
            if sampling:
                self.traffic.on_sample = self.history.traffic.record
                snapshot["traffic"] = self.traffic.sample(selected)
            return snapshot
        if action != "report" or request.get("report") not in REPORTS:
            raise ValueError("Unknown action or report")
        days = self.integer(request, "days", 30, 1, MAX_HISTORY_DAYS)
        top = self.integer(request, "top", 10, 1, 100)
        data, errors = collect_report(
            request["report"], top, days, 7, "1d", None, [], False, False,
            enabled_sources=enabled, source_cache=self.cache, cache_dir=self.cache_dir,
            ssh_hosts=hosts, host_usage=self.host_usage, claude_host_usage=self.claude_host_usage,
            force_refresh=force)
        return {"ok": not errors and not report_has_error(data), "data": data, "errors": errors}

    @staticmethod
    def integer(request: dict[str, Any], key: str, default: int, low: int, high: int) -> int:
        value = request.get(key, default)
        if isinstance(value, bool) or not isinstance(value, int):
            raise ValueError(f"{key} must be an integer")
        return min(high, max(low, value))

    def close(self) -> None:
        self.preview = None
        self.live.close()
        self.hardware.close()
        self.history.traffic.flush()
        self.radar.close()


def serve(backend: NativeBackend, incoming: TextIO, outgoing: TextIO) -> None:
    """One outstanding collection per report, with capacity reserved for every report."""
    output_lock = threading.Lock()
    report_lock = threading.Lock()
    running: set[str] = set()
    # Admit each report before submission. Repeated polls never occupy workers
    # waiting in SourceCache, and blocked reports cannot consume another's capacity.
    # Reserve slots for manual Radar, pricing, subscription windows, history and the local meter. Ordinary snapshot reads
    # and control requests still return immediately on the input thread.
    reports = REPORTS | DESKTOP_REPORTS
    pool = ThreadPoolExecutor(max_workers=len(reports) + 1, thread_name_prefix="usage-source")

    def reply(payload: dict[str, Any]) -> None:
        try:
            encoded = json.dumps(payload, ensure_ascii=False, allow_nan=False)
        except (ValueError, TypeError):
            encoded = json.dumps({"id": payload.get("id"), "ok": False,
                                  "error": "Collector returned invalid JSON data"})
        with output_lock:
            try:
                outgoing.write(encoded + "\n")
                outgoing.flush()
            except (BrokenPipeError, OSError, ValueError):
                pass  # The app closed its pipe while a collection was finishing.

    def run(request: dict[str, Any], *, report: str | None = None) -> None:
        try:
            response = {"id": request["id"], "ok": True, "result": backend.handle(request)}
        except Exception as error:
            response = {"id": request["id"], "ok": False, "error": str(error)}
        finally:
            if report is not None:
                with report_lock:
                    running.discard(report)
        reply(response)

    try:
        while line := incoming.readline(MAX_LINE_BYTES + 1):
            identifier = None
            try:
                if len(line) > MAX_LINE_BYTES:
                    if not line.endswith("\n"):
                        while chunk := incoming.readline(MAX_LINE_BYTES + 1):
                            if chunk.endswith("\n"):
                                break
                    raise ValueError("Request exceeds size limit")
                request = json.loads(line)
                if not isinstance(request, dict):
                    raise ValueError("Request must be an object")
                identifier = request.get("id")
                if type(identifier) is not int or identifier < 0:
                    raise ValueError("Request requires a nonnegative integer id")
                manual_radar = request.get("action") == "radar" and request.get("force") is True
                if request.get("action") == "report" or manual_radar:
                    report = "radar" if manual_radar else request.get("report")
                    if not manual_radar and (not isinstance(report, str) or report not in reports):
                        raise ValueError("Unknown action or report")
                    with report_lock:
                        busy = report in running
                        if not busy:
                            running.add(report)
                    if busy:
                        reply({"id": identifier, "ok": False,
                               "error": f"{report} is still collecting; retry shortly or use Reconnect"})
                        continue
                    try:
                        pool.submit(run, request, report=report)
                    except Exception:
                        with report_lock:
                            running.discard(report)
                        raise
                else:
                    run(request)
            except (ValueError, TypeError) as error:
                reply({"id": identifier, "ok": False, "error": str(error)})
    finally:
        backend.close()
        pool.shutdown(wait=True, cancel_futures=True)
        backend.history.traffic.flush()


def main() -> None:
    if len(sys.argv) == 4 and sys.argv[1] == "--guard-hardware":
        from ssh_hardware import guard_windows
        guard_windows(int(sys.argv[2]), sys.argv[3])
        return
    # Retain optional capture/automation and CLI exports in a self-contained app.
    if len(sys.argv) > 1 and sys.argv[1] in {"--statusline", "--refresh-claude", "--codex"}:
        command = sys.argv.pop(1)
        if command == "--statusline":
            import claude_usage_statusline
            claude_usage_statusline.main()
        elif command == "--refresh-claude":
            import claude_usage_refresher
            raise SystemExit(claude_usage_refresher.main())
        else:
            codex_usage.main()
        return
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sources", default="auto")
    parser.add_argument("--cache-dir", type=Path, default=cache_directory())
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--check-tls", action="store_true", help="Inspect CA trust without network access")
    parser.add_argument("--check-https", action="store_true", help="Probe public HTTPS endpoints without credentials")
    args = parser.parse_args()
    if args.check_tls or args.check_https:
        result = tls_diagnostics(probe=args.check_https)
        print(json.dumps(result))
        raise SystemExit(0 if result["ok"] else 1)
    sources = resolve_sources(args.sources, codex_usage.CODEX_HOME)
    if args.check:
        print(json.dumps(check_environment(codex_usage.CODEX_HOME, sources, args.cache_dir)))
        return
    # Reserve stdout for the wire protocol, including any future collector prints.
    # Redirected Windows pipes can otherwise inherit an ANSI code page.
    # Do this only in bridge mode, after CLI and status-line dispatch.
    sys.stdin.reconfigure(encoding="utf-8")
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    wire = sys.stdout
    sys.stdout = sys.stderr
    serve(NativeBackend(sources=sources, cache_dir=args.cache_dir), sys.stdin, wire)


if __name__ == "__main__":
    main()
