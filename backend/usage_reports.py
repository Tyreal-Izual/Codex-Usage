"""Shared report composition for the native app and legacy HTTP interface."""
from __future__ import annotations

import argparse
from pathlib import Path
from typing import Any, Callable

import claude_usage
from claude_host_usage import ClaudeHostUsage
import codex_usage
from codex_host_usage import HostUsage
import isambard_status
from usage_common import CollectionError, cache_directory, local_now_text, with_history_days
from usage_sources import SOURCES, SourceCache


REPORT_SECTIONS = {
    "all": ("reset_credits", "local_usage", "online_usage", "claude_usage", "isambard_status"),
    "codex-usage": ("reset_credits", "local_usage", "online_usage", "api_usage"),
    "resets": ("reset_credits",), "local-usage": ("local_usage",),
    "online-usage": ("online_usage",), "claude-usage": ("claude_usage",),
    "isambard-status": ("isambard_status",), "api-usage": ("api_usage",),
}
SECTION_NAMES = frozenset(name for sections in REPORT_SECTIONS.values() for name in sections)
REPORTS = frozenset(REPORT_SECTIONS) | {"host-usage", "claude-host-usage"}
MAX_HISTORY_DAYS = 365


def sqlite_error(data: Any) -> str | None:
    if not isinstance(data, dict):
        return None
    databases = data.get("sqlite_threads")
    selected = databases.get("selected") if isinstance(databases, dict) else None
    error = selected.get("error") if isinstance(selected, dict) else None
    return f"SQLite: {error}" if error else None


def error_message(exc: BaseException) -> str:
    if isinstance(exc, CollectionError):
        return str(exc)
    if isinstance(exc, SystemExit):
        return f"collector exited with code {exc.code}"
    return f"{type(exc).__name__}: {exc}"


def safe_collect(
    section: str, collector: Callable[[], dict[str, Any]]
) -> tuple[dict[str, Any], dict[str, str] | None]:
    try:
        result = collector()
        message = sqlite_error(result)
        return result, {"section": section, "message": message} if message else None
    except (SystemExit, Exception) as exc:  # Keep the dashboard alive if one collector changes.
        message = error_message(exc)

    return (
        {
            "ok": False,
            "retrieved_at_local": local_now_text(),
            "error": {"message": message},
        },
        {"section": section, "message": message},
    )


def collect_report(
    report: str, top: int, days: int, warn_days: int, bucket_width: str,
    limit: int | None, group_by: list[str], no_costs: bool,
    isambard_force_refresh: bool, *, enabled_sources: frozenset[str] = SOURCES,
    source_cache: SourceCache | None = None, cache_dir: Path | None = None,
    ssh_hosts: tuple[str, ...] = (), host_usage: HostUsage | None = None, force_refresh: bool = False,
    claude_host_usage: ClaudeHostUsage | None = None,
) -> tuple[dict[str, Any], list[dict[str, str]]]:
    """Compose reports from the same source collectors used by progressive UI requests."""
    if report == "host-usage":
        if not ssh_hosts or "codex" not in enabled_sources or host_usage is None:
            return {"disabled": True}, []
        data, error = safe_collect(report, lambda: host_usage.collect(
            codex_usage.CODEX_HOME, ssh_hosts, days, codex_usage.cached_session_file, force=force_refresh))
        return data, [error] if error else []
    if report == "claude-host-usage":
        if not ssh_hosts or "claude" not in enabled_sources or claude_host_usage is None:
            return {"disabled": True}, []
        data, error = safe_collect(report, lambda: claude_host_usage.collect(
            claude_usage.CLAUDE_HOME, ssh_hosts, days, force=force_refresh))
        return data, [error] if error else []

    def claude_report() -> dict[str, Any]:
        # Only a native manual refresh may start the configured /usage capture.
        warning = None
        if force_refresh:
            from claude_usage_refresher import refresh_for_dashboard
            warning = refresh_for_dashboard()
        result = claude_usage.collect_usage(top_n=top, days=history_days)
        if warning:
            result["rate_limits"]["manual_refresh_error"] = warning
        return result

    api_args = argparse.Namespace(days=days, top=top, bucket_width=bucket_width,
                                  limit=limit, group_by=group_by, no_costs=no_costs)
    # History length is a display preference. Cache one local snapshot per top
    # limit and slice after lookup. Admin API days still change the actual query.
    history_days = max(days, MAX_HISTORY_DAYS) if source_cache is not None else days
    # name -> source, TTL, cache parameters, collector
    collectors = {
        "reset_credits": ("codex", 60, (), codex_usage.collect_resets),
        "local_usage": ("codex", 5, (top,), lambda: codex_usage.collect_local_usage(codex_usage.CODEX_HOME, top_n=top)),
        "online_usage": ("codex", 60, (), codex_usage.collect_online_usage),
        "claude_usage": ("claude", 15, (top, history_days), claude_report),
        "isambard_status": ("isambard", 30, (), lambda: isambard_status.collect_status(
            cache_path=(cache_dir or cache_directory()) / "isambard_status_snapshot.json",
            force_refresh=force_refresh or isambard_force_refresh)),
        "api_usage": ("codex", 60, (days, top, bucket_width, limit, tuple(group_by), no_costs),
                      lambda: codex_usage.collect_api_usage(api_args)),
    }
    if report not in REPORT_SECTIONS:
        message = f"unknown report: {report}"
        return {"ok": False, "error": {"message": message}}, [{"section": "request", "message": message}]
    sections = REPORT_SECTIONS[report]
    data: dict[str, Any] = {"retrieved_at_local": local_now_text()} if len(sections) > 1 else {}
    errors = []
    for name in sections:
        source, ttl, params, collector = collectors[name]
        if source not in enabled_sources or (name == "api_usage" and not codex_usage.admin_api_key()):
            result, error = {"ok": True, "disabled": True, "source": source}, None
        elif source_cache is None:
            result, error = safe_collect(name, collector)
        else:
            result, error = source_cache.get(
                (name, *params), lambda: safe_collect(name, collector), ttl,
                force=force_refresh or (name == "isambard_status" and isambard_force_refresh))
        if name == "local_usage":
            result = with_history_days(result, "sessions", days)
        elif name == "claude_usage":
            result = with_history_days(result, "local_usage", days)
        data[name] = result
        if error:
            errors.append(error)
    if len(sections) == 1:
        data = data[sections[0]]
    return data, errors


def report_has_error(data: Any) -> bool:
    if not isinstance(data, dict):
        return False
    if data.get("ok") is False or sqlite_error(data):
        return True
    endpoints = data.get("endpoints")
    if isinstance(endpoints, dict):
        for item in endpoints.values():
            if isinstance(item, dict) and item.get("ok") is False:
                return True
    return any(report_has_error(data[key]) for key in SECTION_NAMES if key in data)
