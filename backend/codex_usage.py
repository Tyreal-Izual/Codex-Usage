#!/usr/bin/env python3
"""
Codex Usage
===========

Repository: https://github.com/MacSteini/Codex-Usage
Author: MacSteini
Licence: MIT

A standard-library command-line tool for Codex users. It shows reset credits,
rate-limit windows, local usage metadata, read-only online usage/profile data,
and report exports to a configurable output directory.

It uses the existing Codex login at auth.json inside the Codex home directory.
It does not require an OpenAI API key. It does not print auth tokens, account
IDs, email addresses, prompts, assistant replies, commands, diffs, transcripts,
or secrets.
"""

from __future__ import annotations

import argparse
import csv
import heapq
import json
import os
import re
import sqlite3
import sys
import textwrap
import threading
import urllib.error
import urllib.parse
import urllib.request
from collections import Counter, defaultdict
from datetime import datetime, timezone
from http.client import responses
from pathlib import Path
from typing import Any

from codex_session_usage import USAGE_FIELDS, scan_session_file, session_date, session_identity, snapshot_rank
from codex_host_usage import HostUsage, host_list
from usage_common import (CollectionError, cache_directory, codex_thread_databases,
                          connect_sqlite_readonly, export_directory, fmt_duration_seconds,
                          fmt_local_timestamp, local_now_text, ssl_context, unix_milliseconds, with_history_days)


def resolve_codex_home() -> Path:
    codex_home = os.environ.get("CODEX_HOME")
    if codex_home:
        return Path(codex_home).expanduser()
    return Path.home() / ".codex"


CODEX_HOME = resolve_codex_home()
AUTH_PATH = CODEX_HOME / "auth.json"
EXPORT_DIR = export_directory()
API_BASE = "https://chatgpt.com/backend-api"
ADMIN_API_BASE = "https://api.openai.com/v1"
ORIGINATOR = "Codex Desktop"
USER_AGENT = "codex-usage-local-script/3.0"
ADMIN_KEY_ENV = "OPENAI_ADMIN_KEY"
ADMIN_MAX_PAGES = 10
ONLINE_ENDPOINTS = {
    "rate_limit_status": "/wham/usage",
    "daily_token_usage_breakdown": "/wham/usage/daily-token-usage-breakdown",
    "credit_usage_events": "/wham/usage/credit-usage-events",
    "profile": "/wham/profiles/me",
}
SENSITIVE_KEY_RE = re.compile(
    r"(access[_-]?token|refresh[_-]?token|id[_-]?token|authorization|secret|password|cookie|session|account[_-]?id|email|phone)",
    re.I,
)


ADMIN_USAGE_GROUP_FIELDS = {
    "project_id",
    "user_id",
    "api_key_id",
    "model",
    "batch",
    "service_tier",
}
ADMIN_COST_GROUP_FIELDS = {"project_id", "line_item", "api_key_id"}
ADMIN_IDENTIFIER_KEYS = {"api_key_id", "organization_id", "project_id", "user_id"}
EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")


def die(message: str, exit_code: int = 1) -> None:
    raise CollectionError(message, exit_code)


def print_json(data: Any) -> None:
    print(json.dumps(data, indent=2, ensure_ascii=False))


def parse_dt(value: str | None) -> datetime | None:
    if not isinstance(value, str) or not value:
        return None
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None


def fmt_dt(value: str | None) -> tuple[str, str, str, float | None]:
    dt = parse_dt(value)
    if dt is None:
        return (value or "—", "—", "—", None)

    utc_dt = dt.astimezone(timezone.utc)
    local_dt = dt.astimezone()
    now = datetime.now(timezone.utc)
    delta = utc_dt - now
    days_remaining = delta.total_seconds() / 86400

    if delta.total_seconds() < 0:
        remaining = "expired"
    else:
        remaining = "in " + fmt_duration_seconds(delta.total_seconds())

    utc_text = utc_dt.strftime("%Y-%m-%d %H:%M:%S UTC")
    local_text = local_dt.strftime("%Y-%m-%d %H:%M:%S %Z %z")
    return local_text, utc_text, remaining, days_remaining


def short_path(path_value: str | None, max_chars: int = 48) -> str:
    if not path_value:
        return "—"
    home = str(Path.home())
    text = str(path_value).replace(home, "~")
    if len(text) <= max_chars:
        return text
    parts = Path(text).parts
    if len(parts) >= 3:
        text = f"{parts[0]}/…/{parts[-1]}"
    if len(text) > max_chars:
        text = text[: max_chars - 1] + "…"
    return text


def load_auth() -> tuple[str, str]:
    if not AUTH_PATH.exists():
        die(f"Codex auth file not found: {AUTH_PATH}")

    try:
        auth = json.loads(AUTH_PATH.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        die(f"Could not parse {AUTH_PATH} as JSON: {exc}")
    except OSError as exc:
        die(f"Could not read {AUTH_PATH}: {exc}")

    tokens = auth.get("tokens")
    if not isinstance(tokens, dict):
        die(f"Unexpected format in {AUTH_PATH}: field 'tokens' is missing.")

    access_token = tokens.get("access_token")
    account_id = tokens.get("account_id")
    if not access_token or not account_id:
        die(
            "Unexpected format in auth.json: 'tokens.access_token' or "
            "'tokens.account_id' is missing. Are you signed in to Codex CLI/Desktop?"
        )

    return access_token, account_id


def build_url(path_or_url: str) -> str:
    if path_or_url.startswith("http://") or path_or_url.startswith("https://"):
        return path_or_url
    return API_BASE.rstrip("/") + "/" + path_or_url.lstrip("/")


def fetch_json(
    path_or_url: str, access_token: str, account_id: str, timeout: int = 25
) -> dict[str, Any]:
    req = urllib.request.Request(
        build_url(path_or_url),
        headers={
            "Authorization": f"Bearer {access_token}",
            "ChatGPT-Account-ID": account_id,
            "originator": ORIGINATOR,
            "User-Agent": USER_AGENT,
        },
    )
    return _request_json(req, timeout, "Timed out whilst fetching data.")


def _request_json(req: urllib.request.Request, timeout: int, timeout_message: str) -> dict[str, Any]:
    """Keep unstructured upstream response bodies out of diagnostics and exports."""
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=ssl_context()) as response:
            raw = response.read().decode("utf-8", "replace")
            status = response.status
    except urllib.error.HTTPError as exc:
        exc.close()
        return {"ok": False, "status": exc.code, "reason": responses.get(exc.code, f"HTTP {exc.code}")}
    except urllib.error.URLError as exc:
        return {"ok": False, "error": f"Network error: {exc}"}
    except TimeoutError:
        return {"ok": False, "error": timeout_message}

    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        return {"ok": False, "status": status, "error": f"Response was not valid JSON: {exc}"}
    return {"ok": True, "status": status, "data": data}


def admin_api_key() -> str | None:
    value = os.environ.get(ADMIN_KEY_ENV)
    return value.strip() if value and value.strip() else None


def build_admin_url(path: str, params: dict[str, Any]) -> str:
    clean_params = {k: v for k, v in params.items() if v not in (None, "", [])}
    query = urllib.parse.urlencode(clean_params, doseq=True)
    url = ADMIN_API_BASE.rstrip("/") + "/" + path.lstrip("/")
    return f"{url}?{query}" if query else url


def fetch_admin_json(
    path: str, params: dict[str, Any], admin_key: str, timeout: int = 25
) -> dict[str, Any]:
    req = urllib.request.Request(
        build_admin_url(path, params),
        headers={
            "Authorization": f"Bearer {admin_key}",
            "Content-Type": "application/json",
            "User-Agent": USER_AGENT,
        },
    )
    return _request_json(req, timeout, "Timed out whilst fetching Admin API data.")


def shorten_identifier(value: str, visible: int = 6) -> str:
    if len(value) <= visible * 2 + 1:
        return "[REDACTED_ID]"
    return f"{value[:visible]}…{value[-visible:]}"


def redact_admin(value: Any, key: str | None = None) -> Any:
    return redact(value, key, admin=True)


def redact(value: Any, key: str | None = None, *, admin: bool = False) -> Any:
    if admin and key in ADMIN_IDENTIFIER_KEYS:
        if value in (None, ""):
            return value
        return shorten_identifier(str(value))
    if key and SENSITIVE_KEY_RE.search(key):
        return "[REDACTED]"
    if isinstance(value, dict):
        return {k: redact(v, str(k), admin=admin) for k, v in value.items()}
    if isinstance(value, list):
        return [redact(v, key, admin=admin) for v in value]
    if isinstance(value, str):
        text = EMAIL_RE.sub("[REDACTED_EMAIL]", value)
        if len(text) > 300:
            return text[:297] + "…"
        return text
    return value


def collect_resets() -> dict[str, Any]:
    access_token, account_id = load_auth()
    response = fetch_json("/wham/rate-limit-reset-credits", access_token, account_id)
    retrieved_at = datetime.now().astimezone()
    if not response.get("ok"):
        return {
            "retrieved_at_local": retrieved_at.strftime("%Y-%m-%d %H:%M:%S %Z %z"),
            "retrieved_at_unix_ms": round(retrieved_at.timestamp() * 1000),
            "ok": False,
            "error": response,
        }
    data = response.get("data") if isinstance(response.get("data"), dict) else {}
    credits_raw = data.get("credits", []) if isinstance(data, dict) else []
    credits = credits_raw if isinstance(credits_raw, list) else []
    normalised = [normalise_credit_for_json(c) for c in credits if isinstance(c, dict)]
    return {
        "retrieved_at_local": retrieved_at.strftime("%Y-%m-%d %H:%M:%S %Z %z"),
        "retrieved_at_unix_ms": round(retrieved_at.timestamp() * 1000),
        "ok": True,
        "available_count": data.get("available_count"),
        "credits_returned": len(normalised),
        "total_earned_count": data.get("total_earned_count"),
        "credits": normalised,
        "note": "Endpoint is undocumented and may change. Token is not printed.",
    }


def normalise_credit_for_json(credit: dict[str, Any]) -> dict[str, Any]:
    local_expiry, utc_expiry, remaining, days_remaining = fmt_dt(
        credit.get("expires_at")
    )
    local_granted, utc_granted, _, _ = fmt_dt(credit.get("granted_at"))
    return {
        "reset_type": credit.get("reset_type"),
        "status": credit.get("status"),
        "granted_at": credit.get("granted_at"),
        "granted_at_local": local_granted,
        "granted_at_utc": utc_granted,
        "expires_at": credit.get("expires_at"),
        "expires_at_local": local_expiry,
        "expires_at_utc": utc_expiry,
        "time_remaining": remaining,
        "days_remaining": days_remaining,
        "redeem_started_at": credit.get("redeem_started_at"),
        "redeemed_at": credit.get("redeemed_at"),
    }


def sqlite_threads_summary(codex_home: Path, top_n: int) -> dict[str, Any]:
    summaries: list[dict[str, Any]] = []
    for db_path in codex_thread_databases(codex_home):
        if not db_path.exists():
            continue
        con = None
        try:
            con = connect_sqlite_readonly(db_path)
            cur = con.cursor()
            # The summary and top models must describe the same database snapshot.
            cur.execute("BEGIN")
            cols = {row[1] for row in cur.execute("PRAGMA table_info(threads)")}
            if not cols:
                continue
            has_tokens = "tokens_used" in cols
            tokens = "COALESCE(tokens_used, 0)" if has_tokens else "0"
            first = "MIN(created_at)" if "created_at" in cols else "NULL"
            latest = "MAX(updated_at)" if "updated_at" in cols else "NULL"
            rows, total, maximum, created, updated = cur.execute(
                f"SELECT COUNT(*), SUM({tokens}), MAX({tokens}), {first}, {latest} FROM threads"
            ).fetchone()
            basic: dict[str, Any] = {
                "database": str(db_path),
                "rows": rows,
                "tokens_used_sum": int(total or 0),
                "tokens_used_max": int(maximum or 0),
                "created_at_min": created,
                "updated_at_max": updated,
                "by_model": [],
            }
            if updated not in (None, ""):
                basic["updated_at_max_local"] = fmt_local_timestamp(updated)
                basic["updated_at_unix_ms"] = unix_milliseconds(updated)
            if "model" in cols and has_tokens:
                for model, rows, tokens in cur.execute(
                    """
                    SELECT COALESCE(NULLIF(model, ''), '(blank)') AS model_name,
                           COUNT(*) AS rows,
                           SUM(COALESCE(tokens_used, 0)) AS tokens
                    FROM threads
                    GROUP BY COALESCE(NULLIF(model, ''), '(blank)')
                    ORDER BY tokens DESC, model_name
                    LIMIT ?
                    """,
                    (top_n,),
                ):
                    basic["by_model"].append(
                        {
                            "model": model,
                            "threads": int(rows or 0),
                            "tokens_used": int(tokens or 0),
                        }
                    )
            summaries.append(basic)
        except sqlite3.Error as exc:
            summaries.append(
                {"database": str(db_path), "error": f"{type(exc).__name__}: {exc}"}
            )
        finally:
            if con is not None:
                con.close()
    # codex_thread_databases already returns candidates in preference order.
    return {"selected": summaries[0] if summaries else None, "all": summaries}


_SESSION_CACHE: dict[str, tuple[tuple[int, int, int, int], dict[str, Any]]] = {}
_SESSION_CACHE_LOCK = threading.Lock()


def _session_with_mtime(file_path: Path) -> tuple[dict[str, Any], float | None]:
    with _SESSION_CACHE_LOCK:
        try:
            stat = file_path.stat()
            signature = (stat.st_mtime_ns, stat.st_ctime_ns, stat.st_size, stat.st_ino)
        except OSError:
            _SESSION_CACHE.pop(str(file_path), None)
            return scan_session_file(file_path), None
        key = str(file_path)
        cached = _SESSION_CACHE.get(key)
        if cached and cached[0] == signature:
            return cached[1], stat.st_mtime_ns / 1e9
        result = scan_session_file(file_path)
        if result["read_failed"]:
            _SESSION_CACHE.pop(key, None)
        else:
            _SESSION_CACHE[key] = signature, result
        return result, stat.st_mtime_ns / 1e9


def cached_session_file(file_path: Path) -> dict[str, Any]:
    return _session_with_mtime(file_path)[0]


def scan_sessions_metadata(codex_home: Path, top_n: int = 10) -> dict[str, Any]:
    codex_home = codex_home.resolve()
    session_dir = codex_home / "sessions"
    files = sorted(session_dir.rglob("*.jsonl")) if session_dir.exists() else []
    live = {str(path) for path in files}
    with _SESSION_CACHE_LOCK:
        for key in list(_SESSION_CACHE):
            if key not in live and Path(key).is_relative_to(session_dir):
                del _SESSION_CACHE[key]
    daily_sessions: Counter[str] = Counter()
    daily_usage: dict[str, Counter[str]] = defaultdict(Counter)
    model_sessions: Counter[str] = Counter()
    model_usage: dict[str, Counter[str]] = defaultdict(Counter)
    provider_sessions: Counter[str] = Counter()
    context_windows: Counter[str] = Counter()
    final_sum: Counter[str] = Counter()
    parse_errors = 0
    lines_seen = 0
    files_with_usage = 0
    earliest = latest = None
    selected = {}
    for file_path in files:
        scanned, mtime = _session_with_mtime(file_path)
        if mtime is not None:
            if earliest is None or mtime < earliest:
                earliest = mtime
            if latest is None or mtime > latest:
                latest = mtime
        lines_seen += scanned["lines_seen"]
        parse_errors += scanned["parse_errors"]
        if scanned["read_failed"]:
            continue
        usage = scanned["final_usage"]
        if usage:
            files_with_usage += 1
        identity = session_identity(scanned["session_id"], file_path.stem) or file_path
        rank = snapshot_rank(usage, scanned["usage_time"])
        if identity not in selected or rank > selected[identity][0]:
            selected[identity] = rank, file_path, scanned

    root_depth = len(session_dir.parts)
    for _, file_path, scanned in selected.values():
        date_key = session_date(file_path.parts[root_depth:])
        daily_sessions[date_key] += 1
        final_usage = scanned["final_usage"]
        model, provider = scanned["model"], scanned["provider"]
        context_window = scanned["context_window"]

        if model:
            model_sessions[model] += 1
        if provider:
            provider_sessions[provider] += 1
        if context_window is not None:
            context_windows[str(context_window)] += 1
        if final_usage:
            for key, value in final_usage.items():
                final_sum[key] += value
                daily_usage[date_key][key] += value
                if model:
                    model_usage[model][key] += value

    # Only build display paths and project labels for rows that will be returned.
    top_sessions = []
    for _, path, scanned in heapq.nlargest(
        top_n, (item for item in selected.values() if item[2]["final_usage"]),
        key=lambda item: item[2]["final_usage"].get("total_tokens", 0),
    ):
        relative = path.relative_to(codex_home)
        top_sessions.append({
            "session_file": str(relative),
            "date": session_date(relative.parts[1:]),
            "model": scanned["model"] or "—",
            "project": short_path(scanned["project"]),
            "usage": scanned["final_usage"],
        })

    daily_usage_rows = []
    for day in sorted(daily_sessions):
        row = {"date": day, "sessions": daily_sessions[day]}
        row.update(
            {field: int(daily_usage[day].get(field, 0)) for field in USAGE_FIELDS}
        )
        daily_usage_rows.append(row)

    return {
        "session_files": len(files),
        "jsonl_lines_scanned": lines_seen,
        "parse_or_read_errors": parse_errors,
        "files_with_final_token_totals": files_with_usage,
        "file_mtime_start_local": fmt_local_timestamp(earliest) if earliest is not None else None,
        "file_mtime_end_local": fmt_local_timestamp(latest) if latest is not None else None,
        "final_token_totals_sum": dict(final_sum),
        "models_by_session": model_sessions.most_common(top_n),
        "model_token_totals": {
            model: dict(counter) for model, counter in model_usage.items()
        },
        "providers_by_session": provider_sessions.most_common(20),
        "context_windows_by_session": context_windows.most_common(20),
        "daily_usage": daily_usage_rows,
        "top_sessions_by_total_tokens": top_sessions,
    }


def collect_local_usage(codex_home: Path, top_n: int) -> dict[str, Any]:
    if not codex_home.exists():
        die(f"Codex home not found: {codex_home}")
    return {
        "retrieved_at_local": local_now_text(),
        "codex_home": str(codex_home),
        "network_calls_made": 0,
        "privacy_note": "Local metadata only; prompt/assistant/transcript contents are not printed.",
        "sqlite_threads": sqlite_threads_summary(codex_home, top_n=top_n),
        "sessions": scan_sessions_metadata(codex_home, top_n=top_n),
    }


def cmd_host_usage(args: argparse.Namespace) -> None:
    try:
        hosts = host_list(args.host)
    except ValueError as exc:
        die(str(exc))
    print_json(HostUsage(cache_directory()).collect(CODEX_HOME, hosts, args.days, cached_session_file))


def collect_online_usage(*, endpoints: tuple[str, ...] | None = None) -> dict[str, Any]:
    access_token, account_id = load_auth()
    retrieved_at = datetime.now().astimezone()
    out: dict[str, Any] = {
        "retrieved_at_local": retrieved_at.strftime("%Y-%m-%d %H:%M:%S %Z %z"),
        "retrieved_at_unix_ms": round(retrieved_at.timestamp() * 1000),
        "network_calls_made": 0,
        "endpoints": {},
        "privacy_note": "Responses are redacted before display/export. Only read-only GET endpoints are used.",
    }
    for name in (ONLINE_ENDPOINTS if endpoints is None else endpoints):
        path = ONLINE_ENDPOINTS[name]
        response = fetch_json(path, access_token, account_id)
        out["network_calls_made"] += 1
        if response.get("ok"):
            out["endpoints"][name] = {
                "path": path,
                "ok": True,
                "status": response.get("status"),
                "data": redact(response.get("data")),
            }
        else:
            out["endpoints"][name] = {
                "path": path,
                "ok": False,
                "error": redact(response),
            }
    return out


def collect_quick_summary() -> dict[str, Any]:
    return {
        "retrieved_at_local": local_now_text(),
        "reset_credits": collect_resets(),
        "online_usage": collect_online_usage(endpoints=("rate_limit_status", "profile")),
    }


def admin_bucket_limit(bucket_width: str, days: int) -> int:
    buckets_per_day = {"1d": 1, "1h": 24, "1m": 1440}[bucket_width]
    endpoint_max = {"1d": 31, "1h": 168, "1m": 1440}[bucket_width]
    return min(max(1, days * buckets_per_day), endpoint_max)


def admin_time_window(days: int) -> tuple[int, int]:
    end_time = int(datetime.now(timezone.utc).timestamp())
    start_time = end_time - (days * 86400)
    return start_time, end_time


def admin_usage_params(
    days: int, bucket_width: str, limit: int | None, group_by: list[str]
) -> tuple[dict[str, Any], list[str]]:
    start_time, end_time = admin_time_window(days)
    valid_group_by = [field for field in group_by if field in ADMIN_USAGE_GROUP_FIELDS]
    skipped = [field for field in group_by if field not in ADMIN_USAGE_GROUP_FIELDS]
    params: dict[str, Any] = {
        "start_time": start_time,
        "end_time": end_time,
        "bucket_width": bucket_width,
        "limit": limit or admin_bucket_limit(bucket_width, days),
    }
    if valid_group_by:
        params["group_by"] = valid_group_by
    notes = [
        f"Ignored unsupported completions group_by value: {field}" for field in skipped
    ]
    return params, notes


def admin_cost_params(
    days: int, limit: int | None, group_by: list[str]
) -> tuple[dict[str, Any], list[str]]:
    start_time, end_time = admin_time_window(days)
    valid_group_by = [field for field in group_by if field in ADMIN_COST_GROUP_FIELDS]
    skipped = [field for field in group_by if field not in ADMIN_COST_GROUP_FIELDS]
    params: dict[str, Any] = {
        "start_time": start_time,
        "end_time": end_time,
        "bucket_width": "1d",
        "limit": limit or min(max(1, days), 180),
    }
    if valid_group_by:
        params["group_by"] = valid_group_by
    notes = [f"Ignored unsupported costs group_by value: {field}" for field in skipped]
    return params, notes


def fetch_admin_pages(
    path: str, params: dict[str, Any], admin_key: str
) -> dict[str, Any]:
    data_rows: list[Any] = []
    next_page: str | None = None
    network_calls = 0

    for _ in range(ADMIN_MAX_PAGES):
        page_params = dict(params)
        if next_page:
            page_params["page"] = next_page
        response = fetch_admin_json(path, page_params, admin_key)
        network_calls += 1
        if not response.get("ok"):
            return {
                "ok": False,
                "path": path,
                "error": response,
                "network_calls_made": network_calls,
            }
        page_data = response.get("data")
        if not isinstance(page_data, dict):
            return {
                "ok": False,
                "path": path,
                "error": {
                    "ok": False,
                    "status": response.get("status"),
                    "error": "Admin API response was not a JSON object.",
                },
                "network_calls_made": network_calls,
            }
        rows = page_data.get("data")
        if isinstance(rows, list):
            data_rows.extend(rows)
        next_page = page_data.get("next_page")
        if not next_page:
            break

    return {
        "ok": True,
        "path": path,
        "status": response.get("status"),
        "network_calls_made": network_calls,
        "pages_returned": network_calls,
        "max_pages": ADMIN_MAX_PAGES,
        "has_more": bool(next_page),
        "next_page_redacted": bool(next_page),
        "data": data_rows,
    }


def normalise_admin_buckets(
    response: dict[str, Any], kind: str
) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    buckets = response.get("data") if isinstance(response, dict) else []
    if not isinstance(buckets, list):
        return rows
    for bucket in buckets:
        if not isinstance(bucket, dict):
            continue
        results = (
            bucket.get("results") if isinstance(bucket.get("results"), list) else []
        )
        for result in results:
            if not isinstance(result, dict):
                continue
            base: dict[str, Any] = {
                "kind": kind,
                "start_time": bucket.get("start_time"),
                "start_time_local": fmt_local_timestamp(bucket.get("start_time")),
                "end_time": bucket.get("end_time"),
                "end_time_local": fmt_local_timestamp(bucket.get("end_time")),
            }
            if kind == "usage":
                input_tokens = int(result.get("input_tokens") or 0)
                output_tokens = int(result.get("output_tokens") or 0)
                base.update(
                    {
                        "input_tokens": input_tokens,
                        "output_tokens": output_tokens,
                        "input_cached_tokens": int(
                            result.get("input_cached_tokens") or 0
                        ),
                        "input_audio_tokens": int(
                            result.get("input_audio_tokens") or 0
                        ),
                        "output_audio_tokens": int(
                            result.get("output_audio_tokens") or 0
                        ),
                        "num_model_requests": int(
                            result.get("num_model_requests") or 0
                        ),
                        "total_tokens": input_tokens + output_tokens,
                        "project_id": redact_admin(
                            result.get("project_id"), "project_id"
                        ),
                        "user_id": redact_admin(result.get("user_id"), "user_id"),
                        "api_key_id": redact_admin(
                            result.get("api_key_id"), "api_key_id"
                        ),
                        "model": result.get("model"),
                        "batch": result.get("batch"),
                        "service_tier": result.get("service_tier"),
                    }
                )
            else:
                amount = (
                    result.get("amount")
                    if isinstance(result.get("amount"), dict)
                    else {}
                )
                base.update(
                    {
                        "amount": amount.get("value"),
                        "currency": amount.get("currency"),
                        "line_item": result.get("line_item"),
                        "project_id": redact_admin(
                            result.get("project_id"), "project_id"
                        ),
                        "api_key_id": redact_admin(
                            result.get("api_key_id"), "api_key_id"
                        ),
                        "quantity": redact_admin(result.get("quantity")),
                    }
                )
            rows.append(base)
    return rows


def collect_api_usage(args: argparse.Namespace) -> dict[str, Any]:
    key = admin_api_key()
    group_by = list(getattr(args, "group_by", []) or [])
    days = int(args.days)
    bucket_width = str(args.bucket_width)
    limit = getattr(args, "limit", None)
    out: dict[str, Any] = {
        "retrieved_at_local": local_now_text(),
        "ok": False,
        "network_calls_made": 0,
        "days": days,
        "bucket_width": bucket_width,
        "group_by": group_by,
        "privacy_note": (
            "Uses OPENAI_ADMIN_KEY from the environment. The key is never printed; "
            "API key, organisation, project, and user identifiers are shortened."
        ),
        "notes": [],
    }
    if not key:
        out["error"] = (
            f"{ADMIN_KEY_ENV} is not set. Set it in your environment to use "
            "the optional OpenAI Admin API report."
        )
        return out

    usage_params, usage_notes = admin_usage_params(days, bucket_width, limit, group_by)
    out["notes"].extend(usage_notes)
    usage_response = fetch_admin_pages(
        "/organization/usage/completions", usage_params, key
    )
    out["network_calls_made"] += usage_response.get("network_calls_made", 0)
    out["usage"] = {
        "ok": usage_response.get("ok"),
        "path": usage_response.get("path"),
        "params": redact_admin(usage_params),
    }
    if usage_response.get("ok"):
        out["usage"].update(
            {
                "status": usage_response.get("status"),
                "pages_returned": usage_response.get("pages_returned"),
                "has_more": usage_response.get("has_more"),
                "rows": normalise_admin_buckets(usage_response, "usage"),
            }
        )
    else:
        out["usage"]["error"] = redact_admin(usage_response.get("error"))

    if getattr(args, "no_costs", False):
        out["costs"] = {"ok": None, "skipped": True, "reason": "--no-costs was used."}
    elif bucket_width != "1d":
        out["costs"] = {
            "ok": None,
            "skipped": True,
            "reason": "The OpenAI costs endpoint currently supports bucket_width=1d only.",
        }
    else:
        cost_params, cost_notes = admin_cost_params(days, limit, group_by)
        out["notes"].extend(cost_notes)
        cost_response = fetch_admin_pages("/organization/costs", cost_params, key)
        out["network_calls_made"] += cost_response.get("network_calls_made", 0)
        out["costs"] = {
            "ok": cost_response.get("ok"),
            "path": cost_response.get("path"),
            "params": redact_admin(cost_params),
        }
        if cost_response.get("ok"):
            out["costs"].update(
                {
                    "status": cost_response.get("status"),
                    "pages_returned": cost_response.get("pages_returned"),
                    "has_more": cost_response.get("has_more"),
                    "rows": normalise_admin_buckets(cost_response, "cost"),
                }
            )
        else:
            out["costs"]["error"] = redact_admin(cost_response.get("error"))

    usage_ok = isinstance(out.get("usage"), dict) and out["usage"].get("ok") is True
    costs = out.get("costs") if isinstance(out.get("costs"), dict) else {}
    costs_ok = costs.get("ok") is True or costs.get("skipped") is True
    out["ok"] = usage_ok and costs_ok
    return out


def collect_all(top_n: int) -> dict[str, Any]:
    return {
        "retrieved_at_local": local_now_text(),
        "reset_credits": collect_resets(),
        "local_usage": collect_local_usage(CODEX_HOME, top_n=top_n),
        "online_usage": collect_online_usage(),
    }


def export_json(
    report: str,
    top: int,
    days: int,
    bucket_width: str = "1d",
    limit: int | None = None,
    group_by: list[str] | None = None,
    no_costs: bool = False,
) -> Any:
    if report == "resets":
        return collect_resets()
    if report == "local-usage":
        data = collect_local_usage(CODEX_HOME, top_n=top)
        return with_history_days(data, "sessions", days)
    if report == "online-usage":
        return collect_online_usage()
    if report == "api-usage":
        args = argparse.Namespace(
            days=days,
            top=top,
            bucket_width=bucket_width,
            limit=limit,
            group_by=group_by or [],
            no_costs=no_costs,
        )
        return collect_api_usage(args)
    if report != "all":
        die(f"Unknown report: {report}")
    data = collect_all(top)
    data["local_usage"] = with_history_days(data["local_usage"], "sessions", days)
    return data


def rows_for_csv(report: str, data: Any, top: int = 200) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    if report in {"resets", "all"}:
        reset_data = data if report == "resets" else data.get("reset_credits", {})
        for credit in reset_data.get("credits", []):
            rows.append({"section": "reset_credit", **credit})
    if report in {"local-usage", "all"}:
        local = data if report == "local-usage" else data.get("local_usage", {})
        sessions = local.get("sessions", {})
        for row in sessions.get("daily_usage", []):
            rows.append({"section": "daily_local_usage", **row})
        selected = local.get("sqlite_threads", {}).get("selected") or {}
        for row in selected.get("by_model", [])[:top]:
            rows.append({"section": "sqlite_model_usage", **row})
    if report in {"online-usage", "all"}:
        from codex_terminal import flatten_interesting

        online = data if report == "online-usage" else data.get("online_usage", {})
        for name, item in online.get("endpoints", {}).items():
            rows.append(
                {
                    "section": "online_endpoint",
                    "name": name,
                    "path": item.get("path"),
                    "ok": item.get("ok"),
                    "status": item.get("status"),
                }
            )
            if item.get("ok"):
                for path, value in flatten_interesting(item.get("data"), limit=top):
                    rows.append(
                        {
                            "section": "online_field",
                            "name": name,
                            "field": path,
                            "value": value,
                        }
                    )
    if report == "api-usage":
        usage = data.get("usage", {}) if isinstance(data, dict) else {}
        for row in usage.get("rows", []) if isinstance(usage, dict) else []:
            rows.append({"section": "api_usage_completion", **row})
        costs = data.get("costs", {}) if isinstance(data, dict) else {}
        if isinstance(costs, dict):
            for row in (
                costs.get("rows", []) if isinstance(costs.get("rows"), list) else []
            ):
                rows.append({"section": "api_cost", **row})
    return rows


def write_csv(path: Path, rows: list[dict[str, Any]]) -> None:
    keys: list[str] = []
    for row in rows:
        for key in row:
            if key not in keys:
                keys.append(key)
    with path.open("x", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=keys or ["section"])
        writer.writeheader()
        writer.writerows(rows)


def export_path(report: str, fmt: str, directory: Path | None = None) -> Path:
    directory = (directory or EXPORT_DIR).expanduser()
    directory.mkdir(parents=True, exist_ok=True)
    timestamp = datetime.now().astimezone().strftime("%Y-%m-%d_%H%M%S_%f")
    path = directory / f"codex_{report}_report_{timestamp}.{fmt}"
    counter = 1
    while path.exists():
        path = directory / f"codex_{report}_report_{timestamp}_{counter}.{fmt}"
        counter += 1
    return path


def export_report(
    report: str,
    fmt: str,
    top: int,
    days: int,
    warn_days: int,
    bucket_width: str = "1d",
    limit: int | None = None,
    group_by: list[str] | None = None,
    no_costs: bool = False,
    output_dir: Path | None = None,
) -> Path:
    if fmt not in EXPORT_FORMATS:
        die(f"Unsupported export format: {fmt}")
    path = export_path(report, fmt, output_dir)
    data = export_json(report, top, days, bucket_width, limit, group_by, no_costs)
    if fmt == "csv":
        write_csv(path, rows_for_csv(report, data, top=top))
    else:
        if fmt == "json":
            text = json.dumps(data, indent=2, ensure_ascii=False) + "\n"
        else:
            from codex_terminal import render_text
            text = render_text(report, data, top, warn_days, AUTH_PATH)
        with path.open("x", encoding="utf-8") as handle:
            handle.write(text)
    return path


def cmd_report(args: argparse.Namespace) -> None:
    data = export_json(args.command, args.top, args.days, args.bucket_width,
                       args.limit, args.group_by, args.no_costs)
    if args.json:
        print_json(data)
    else:
        from codex_terminal import print_report, set_colour_mode
        set_colour_mode(args.colour)
        print_report(args.command, data, args.top, args.warn_days, AUTH_PATH)


def cmd_export(args: argparse.Namespace) -> None:
    path = export_report(
        args.report,
        args.format,
        args.top,
        args.days,
        args.warn_days,
        args.bucket_width,
        args.limit,
        args.group_by,
        args.no_costs,
        output_dir=getattr(args, "output_dir", None),
    )
    print(f"Exported {args.report} report to: {path}")


MENU_REPORTS = {
    "all": ("1", "a", "all"),
    "resets": ("2", "r", "resets", "reset"),
    "local-usage": ("3", "l", "local", "local-usage", "usage"),
    "online-usage": ("4", "o", "online", "online-usage"),
    "api-usage": ("5", "api", "api-usage", "admin"),
}
EXPORT_FORMATS = ("txt", "json", "csv")


def cmd_menu(args: argparse.Namespace) -> None:
    from codex_terminal import (after_report, menu_box, menu_box_width, menu_clear,
                                menu_read_choice, menu_show_settings_help, print_kv,
                                print_report, quick_summary_lines, set_colour_mode)

    set_colour_mode(args.colour)
    top = args.top
    days = args.days
    warn_days = args.warn_days
    quick_lines: list[str] | None = None
    while True:
        menu_clear()
        if quick_lines is None:
            try:
                quick_lines = quick_summary_lines(collect_quick_summary())
            except Exception as exc:
                quick_lines = [f"Quick summary unavailable: {type(exc).__name__}: {exc}"]
        menu_lines = [
            "1) Show everything (resets + local + online)",
            "2) Show reset credits only",
            "3) Show local usage only (no network calls)",
            "4) Show online usage/profile (GET only)",
            "5) Show OpenAI API usage/costs (Admin key)",
            "6) Export report",
            f"7) Settings (top={top}, days={days}, warn_days={warn_days})",
            "8) Refresh quick summary",
            "q) Quit",
        ]
        box_width = max(
            menu_box_width("Quick Summary", quick_lines),
            menu_box_width("Codex Usage", menu_lines),
        )
        menu_box("Quick Summary", quick_lines, width=box_width)
        print()
        menu_box("Codex Usage", menu_lines, width=box_width)
        choice = menu_read_choice()
        report = next((name for name, aliases in MENU_REPORTS.items() if choice in aliases), None)
        if report:
            def action() -> None:
                try:
                    data = export_json(report, top, days)
                    print_report(report, data, top, warn_days, AUTH_PATH)
                except CollectionError as exc:
                    print(f"Error: {exc}", file=sys.stderr)

            menu_clear()
            action()
            if after_report(action) == "quit":
                return
        elif choice in {"6", "e", "export"}:
            report = (
                menu_read_choice(
                    "Report [all/resets/local-usage/online-usage/api-usage] (default all): "
                )
                or "all"
            )
            fmt = menu_read_choice("Format [txt/json/csv] (default txt): ") or "txt"
            if report not in MENU_REPORTS or fmt not in EXPORT_FORMATS:
                print("Invalid report or format.")
                continue
            try:
                path = export_report(report, fmt, top, days, warn_days)
                print(f"Exported to: {path}")
            except (CollectionError, OSError) as exc:
                print(f"Error: {exc}", file=sys.stderr)
                continue
            quick_lines = None
            continue
        elif choice in {"7", "s", "settings"}:
            menu_show_settings_help(top, days, warn_days)
            new_top = menu_read_choice("\nNew top row limit (blank keeps current): ")
            new_days = menu_read_choice(
                "New daily-history day count (blank keeps current): "
            )
            new_warn = menu_read_choice(
                "New reset-expiry warning window in days (0 disables; blank keeps current): "
            )
            try:
                top, days, warn_days = (
                    max(1, int(new_top or top)),
                    max(1, int(new_days or days)),
                    max(0, int(new_warn or warn_days)),
                )
                print()
                print("Updated display settings for this menu session:")
                print_kv("top rows", top)
                print_kv("daily-history days", days)
                print_kv("reset warning days", warn_days)
                if (
                    after_report(lambda: menu_show_settings_help(top, days, warn_days))
                    == "quit"
                ):
                    return
            except ValueError:
                print("Please enter whole numbers, e.g. 10, 30, or 7.")
                after_report(lambda: menu_show_settings_help(top, days, warn_days))
        elif choice in {"8", "refresh-summary", "summary"}:
            quick_lines = None
            continue
        elif choice in {"q", "quit", "exit"}:
            print("Bye.")
            return
        else:
            print(f"Unknown option: {choice or '(blank)'}")
            after_report(lambda: None)


def positive_int(value: str) -> int:
    try:
        number = int(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError("must be a whole number") from exc
    if number < 1:
        raise argparse.ArgumentTypeError("must be at least 1")
    return number


def non_negative_int(value: str) -> int:
    try:
        number = int(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError("must be a whole number") from exc
    if number < 0:
        raise argparse.ArgumentTypeError("must be 0 or greater")
    return number


def add_common(parser: argparse.ArgumentParser) -> None:
    parser.add_argument(
        "--colour",
        "--color",
        choices=["auto", "always", "never"],
        default="auto",
        help="Colour output: auto, always, never. Default: auto.",
    )
    parser.add_argument(
        "--no-colour",
        "--no-color",
        action="store_const",
        const="never",
        dest="colour",
        help="Disable colour output.",
    )


def add_display_options(parser: argparse.ArgumentParser, *, warn: bool = False, api: bool = False) -> None:
    parser.add_argument("--top", type=positive_int, default=10, help="Number of top rows. Default: 10.")
    parser.add_argument("--days", type=positive_int, default=30,
                        help="Number of recent days to request. Default: 30." if api
                        else "Number of recent daily rows. Default: 30.")
    if warn:
        add_warning_option(parser)


def add_warning_option(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--warn-days", type=non_negative_int, default=7,
                        help="Reset expiry warning window in days. Use 0 to disable. Default: 7.")


def add_api_usage_options(parser: argparse.ArgumentParser) -> None:
    parser.add_argument(
        "--bucket-width",
        choices=["1d", "1h", "1m"],
        default="1d",
        help="OpenAI usage bucket width. Costs are available only with 1d. Default: 1d.",
    )
    parser.add_argument(
        "--limit",
        type=positive_int,
        default=None,
        help="Override the number of buckets requested from the Admin API.",
    )
    parser.add_argument(
        "--group-by",
        action="append",
        choices=sorted(ADMIN_USAGE_GROUP_FIELDS | ADMIN_COST_GROUP_FIELDS),
        default=[],
        help="Group Admin API rows. Repeat for multiple fields.",
    )
    parser.add_argument(
        "--no-costs",
        action="store_true",
        help="Skip the OpenAI costs endpoint and request usage only.",
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Show Codex reset credits, local usage metadata, read-only online usage/profile data, and optional OpenAI API usage.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=textwrap.dedent("""\
            Examples:
              ./backend/codex_usage.py
              ./backend/codex_usage.py resets --warn-days 14
              ./backend/codex_usage.py local-usage --top 20 --days 60
              ./backend/codex_usage.py online-usage --top 5 --no-colour
              ./backend/codex_usage.py api-usage --group-by model --group-by project_id
              ./backend/codex_usage.py export --report all --format txt

            Run './backend/codex_usage.py <command> --help' for command-specific switches.
        """),
    )
    subparsers = parser.add_subparsers(dest="command")

    def report_parser(name: str, help_text: str) -> argparse.ArgumentParser:
        command = subparsers.add_parser(name, help=help_text)
        add_common(command)
        command.add_argument("--json", action="store_true", help="Print machine-readable JSON.")
        command.set_defaults(func=cmd_report, top=10, days=30, warn_days=7, bucket_width="1d",
                             limit=None, group_by=None, no_costs=False)
        return command

    all_reports = report_parser("all", "Show reset credits, local usage and online usage/profile.")
    add_display_options(all_reports, warn=True)

    menu = subparsers.add_parser("menu", help="Open the interactive TUI-style menu.")
    add_common(menu)
    add_display_options(menu, warn=True)
    menu.set_defaults(func=cmd_menu)

    resets = report_parser("resets", "Show online Codex reset credits only.")
    add_warning_option(resets)

    local_usage = report_parser("local-usage", "Show local-only Codex usage metadata. Makes no network calls.")
    add_display_options(local_usage)

    host_usage = subparsers.add_parser("host-usage", help="Print deduplicated local and SSH session usage as JSON.")
    host_usage.add_argument("--host", action="append", required=True, help="SSH alias or user@host. Repeat for more hosts.")
    host_usage.add_argument("--days", type=positive_int, default=30, help="Number of daily history rows.")
    host_usage.set_defaults(func=cmd_host_usage)

    online_usage = report_parser("online-usage", "Show read-only online usage/profile data from undocumented GET endpoints.")
    online_usage.add_argument("--top", type=positive_int, default=30,
                              help="Number of technical fields per endpoint. Default: 30.")

    api_usage = report_parser("api-usage", "Show optional OpenAI API organisation usage and costs with OPENAI_ADMIN_KEY.")
    add_display_options(api_usage, api=True)
    add_api_usage_options(api_usage)

    export = subparsers.add_parser(
        "export", help="Export a report as TXT, JSON, or CSV."
    )
    add_common(export)
    export.add_argument(
        "--report",
        choices=tuple(MENU_REPORTS),
        default="all",
        help="Report to export. Default: all.",
    )
    export.add_argument(
        "--format",
        choices=EXPORT_FORMATS,
        default="txt",
        help="Export format. Default: txt.",
    )
    add_display_options(export, warn=True)
    add_api_usage_options(export)
    export.add_argument("--output-dir", type=Path, help="Export directory (default: ~/Downloads/codex-usage; CODEX_USAGE_EXPORT_DIR overrides it).")
    export.set_defaults(func=cmd_export)

    return parser


def main(argv: list[str] | None = None) -> None:
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.command is None:
        default_command = (
            "menu" if sys.stdin.isatty() and sys.stdout.isatty() else "all"
        )
        args = parser.parse_args([default_command] + (argv or []))
    try:
        args.func(args)
    except CollectionError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        raise SystemExit(exc.exit_code) from None


if __name__ == "__main__":
    main()
