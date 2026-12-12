"""Terminal rendering for Codex reports. All collectors run before presentation."""
from __future__ import annotations

import contextlib
import io
import json
import math
import os
from pathlib import Path
import re
import shutil
import sys
import textwrap
import unicodedata
from collections import Counter
from typing import Any, Callable

from codex_session_usage import USAGE_FIELDS
from usage_common import fmt_duration_seconds, fmt_local_timestamp, local_now_text

INTERESTING_ONLINE_KEY_RE = re.compile(
    r"(usage|token|credit|limit|remaining|reset|plan|tier|quota|rate|bucket|daily|lifetime|status|used|expires|renew|model|source)",
    re.I,
)


ANSI = {
    "red": "\033[31m",
    "green": "\033[32m",
    "yellow": "\033[33m",
    "blue": "\033[34m",
    "magenta": "\033[35m",
    "cyan": "\033[36m",
    "bold": "\033[1m",
    "dim": "\033[2m",
    "reset": "\033[0m",
}
COLOR_ENABLED = sys.stdout.isatty() and os.environ.get("NO_COLOR") is None


def set_colour_mode(mode: str | None) -> None:
    global COLOR_ENABLED
    if mode == "always":
        COLOR_ENABLED = True
    elif mode == "never":
        COLOR_ENABLED = False
    else:
        COLOR_ENABLED = sys.stdout.isatty() and os.environ.get("NO_COLOR") is None


def colour(text: str, name: str) -> str:
    if not COLOR_ENABLED:
        return text
    return f"{ANSI.get(name, '')}{text}{ANSI['reset']}"


def fmt_int(value: int | float | None) -> str:
    if value is None:
        return "—"
    return f"{int(value):,}"


def fmt_number(value: Any, decimals: int = 2) -> str:
    if value is None:
        return "—"
    if isinstance(value, bool):
        return str(value)
    if isinstance(value, int):
        return fmt_int(value)
    if isinstance(value, float):
        if value.is_integer():
            return fmt_int(value)
        return f"{value:,.{decimals}f}"
    return str(value)


def numeric_sort_value(value: Any) -> float:
    if isinstance(value, bool):
        return 0.0
    if isinstance(value, (int, float)):
        number = float(value)
        return number if math.isfinite(number) else 0.0
    if isinstance(value, str):
        try:
            number = float(value.strip())
        except ValueError:
            return 0.0
        return number if math.isfinite(number) else 0.0
    return 0.0


def fmt_percent(value: float | None) -> str:
    if value is None:
        return "—"
    return f"{value:.1f}%"


def print_kv(label: str, value: Any, width: int = 28) -> None:
    print(f"{label + ':':<{width}} {value}")


def display_width(value: str) -> int:
    width = 0
    for char in strip_ansi(value):
        category = unicodedata.category(char)
        if category in {"Mn", "Me", "Cf"}:
            continue
        width += 2 if unicodedata.east_asian_width(char) in {"F", "W"} else 1
    return width


def strip_ansi(value: str) -> str:
    return re.sub(r"\x1b\[[0-9;]*m", "", value)


def pad_display(value: str, width: int) -> str:
    return value + " " * max(0, width - display_width(value))


def truncate_display(value: str, width: int) -> str:
    if display_width(value) <= width:
        return value
    if width <= 1:
        return "…"[:width]
    out = ""
    used = 0
    for char in value:
        if unicodedata.category(char) in {"Mn", "Me", "Cf"}:
            out += char
            continue
        char_width = 2 if unicodedata.east_asian_width(char) in {"F", "W"} else 1
        if used + char_width > width - 1:
            break
        out += char
        used += char_width
    return out + "…"


def terminal_width() -> int:
    return shutil.get_terminal_size((140, 24)).columns


def make_table(
    headers: list[str], rows: list[list[str]], max_width: int | None = None
) -> str:
    max_width = max_width or min(max(80, terminal_width()), 180)
    clean_rows = [[str(cell) for cell in row] for row in rows]
    widths = [display_width(h) for h in headers]
    for row in clean_rows:
        for i, cell in enumerate(row):
            widths[i] = max(widths[i], display_width(cell))

    min_widths = [
        min(max(display_width(headers[i]), 8), widths[i]) for i in range(len(widths))
    ]

    def total_table_width() -> int:
        return sum(widths) + (3 * len(widths)) + 1

    while widths and total_table_width() > max_width:
        candidates = [i for i, w in enumerate(widths) if w > min_widths[i]]
        if not candidates:
            break
        i = max(candidates, key=lambda idx: widths[idx])
        widths[i] -= 1

    def line(left: str, sep: str, right: str, fill: str = "─") -> str:
        return left + sep.join(fill * (w + 2) for w in widths) + right

    def row(cells: list[str]) -> str:
        truncated = [truncate_display(cells[i], widths[i]) for i in range(len(widths))]
        return (
            "│ "
            + " │ ".join(
                pad_display(truncated[i], widths[i]) for i in range(len(widths))
            )
            + " │"
        )

    out = [line("┌", "┬", "┐"), row(headers), line("├", "┼", "┤")]
    out.extend(row(r) for r in clean_rows)
    out.append(line("└", "┴", "┘"))
    return "\n".join(out)


def print_counter_table(title: str, headers: list[str], rows: list[list[str]]) -> None:
    print(colour(title, "bold"))
    print("-" * len(title))
    if rows:
        print(make_table(headers, rows))
    else:
        print("No data found.")
    print()


def section(title: str) -> None:
    print(colour(title, "bold"))
    print("=" * display_width(title))


def explain(text: str) -> None:
    width = min(max(72, terminal_width() - 4), 110)
    for paragraph in text.split("\n"):
        paragraph = paragraph.strip()
        if paragraph:
            print(textwrap.fill(paragraph, width=width))
        else:
            print()
    print()


def reset_warnings(reset_data: dict[str, Any], warn_days: int) -> list[str]:
    warnings: list[str] = []
    if not reset_data.get("ok", True):
        warnings.append("Could not fetch reset credits.")
        return warnings
    for i, credit in enumerate(reset_data.get("credits", []), start=1):
        status = str(credit.get("status") or "unknown")
        days = credit.get("days_remaining")
        if status == "available" and isinstance(days, (int, float)):
            if days < 0:
                warnings.append(f"Reset #{i} has expired.")
            elif warn_days > 0 and days <= warn_days:
                warnings.append(
                    f"Reset #{i} expires soon: {credit.get('time_remaining')} ({credit.get('expires_at_local')})."
                )
    return warnings


def print_resets(reset_data: dict[str, Any], warn_days: int, auth_path: Path) -> None:
    section("Codex Rate-Limit Reset Credits")
    explain(
        "Reset credits are spare one-use allowances for Codex rate limits. This report shows how many are available and when each one expires in your local timezone."
    )
    if not reset_data.get("ok", True):
        print_counter_table(
            "Reset credit overview",
            ["Metric", "Value"],
            [
                ["Retrieved", reset_data.get("retrieved_at_local", local_now_text())],
                ["Status", colour("error", "red")],
            ],
        )
        print(json.dumps(reset_data.get("error"), indent=2, ensure_ascii=False))
        return
    overview_rows = [
        ["Retrieved", reset_data.get("retrieved_at_local", local_now_text())],
        ["Available resets", reset_data.get("available_count", "—")],
        ["Credits returned", reset_data.get("credits_returned", "—")],
        ["Total earned count", reset_data.get("total_earned_count", "—")],
        ["Expiry warning window", f"{warn_days} day{'s' if warn_days != 1 else ''}"],
    ]
    print_counter_table("Reset credit overview", ["Metric", "Value"], overview_rows)

    warnings = reset_warnings(reset_data, warn_days)
    if warnings:
        print(colour("Warnings", "yellow"))
        for item in warnings:
            print(f"  ⚠️  {item}")
        print()

    credits = reset_data.get("credits", [])
    if not credits:
        print("No reset credits were found in the server response.")
        return

    rows: list[list[str]] = []
    for index, credit in enumerate(credits, start=1):
        status = str(credit.get("status", "unknown"))
        status_text = status
        if status == "available":
            status_text = colour(status_text, "green")
        rows.append(
            [
                str(index),
                status_text,
                str(credit.get("expires_at_local") or "—"),
                str(credit.get("time_remaining") or "—"),
                str(credit.get("granted_at_local") or "—"),
            ]
        )
    print_counter_table(
        "Reset credits",
        ["#", "Status", "Expires locally", "Time remaining", "Granted locally"],
        rows,
    )
    print(colour("Technical details", "bold"))
    print("-" * 17)
    explain(
        "These details explain where the values came from. They are shown for transparency and are not needed for normal reading of the report."
    )
    print_counter_table(
        "Reset endpoint details",
        ["Metric", "Value"],
        [
            ["Endpoint", "/backend-api/wham/rate-limit-reset-credits"],
            ["Method", "GET"],
            ["Auth file", f"{auth_path} (token is not printed)"],
            ["Endpoint status", "undocumented; may change"],
        ],
    )


def local_hints(
    local_data: dict[str, Any], high_session_threshold: int = 500_000_000
) -> list[str]:
    hints: list[str] = []
    sessions = local_data.get("sessions", {})
    totals = (
        sessions.get("final_token_totals_sum", {}) if isinstance(sessions, dict) else {}
    )
    total_tokens = int(totals.get("total_tokens") or 0)
    input_tokens = int(totals.get("input_tokens") or 0)
    cached = int(totals.get("cached_input_tokens") or 0)
    if input_tokens:
        cached_ratio = cached / input_tokens * 100
        if cached_ratio >= 80:
            hints.append(
                f"Cached input is high: {cached_ratio:.1f}% of input tokens were cached locally."
            )
    top_sessions = (
        sessions.get("top_sessions_by_total_tokens", [])
        if isinstance(sessions, dict)
        else []
    )
    high_sessions = [
        s
        for s in top_sessions
        if s.get("usage", {}).get("total_tokens", 0) >= high_session_threshold
    ]
    if high_sessions:
        hints.append(
            f"{len(high_sessions)} top session(s) are above {fmt_int(high_session_threshold)} total tokens."
        )
    selected = (
        local_data.get("sqlite_threads", {}).get("selected")
        if isinstance(local_data.get("sqlite_threads"), dict)
        else None
    )
    if selected and isinstance(selected.get("by_model"), list) and total_tokens:
        top = selected["by_model"][0] if selected["by_model"] else None
        if top:
            share = (
                int(top.get("tokens_used") or 0)
                / max(1, int(selected.get("tokens_used_sum") or 1))
                * 100
            )
            if share >= 90:
                hints.append(
                    f"Model {top.get('model')} dominates local usage at {share:.1f}% of SQLite tokens_used."
                )
    errors = (
        int(sessions.get("parse_or_read_errors") or 0)
        if isinstance(sessions, dict)
        else 0
    )
    if errors:
        hints.append(f"{errors} local session parse/read error(s) were encountered.")
    return hints


def print_local_usage(data: dict[str, Any], top: int) -> None:
    selected = data["sqlite_threads"].get("selected")
    sessions = data["sessions"]
    section("Codex Local Usage Summary")
    explain(
        "This section reads Codex data already stored on this machine. It is useful for spotting usage patterns and unusually large sessions; it is not a billing statement."
    )
    print_counter_table(
        "Local report overview",
        ["Metric", "Value"],
        [
            ["Retrieved", data["retrieved_at_local"]],
            ["Codex home", data["codex_home"]],
            ["Network calls made", data["network_calls_made"]],
            ["Privacy", "metadata only; no prompts or transcripts printed"],
        ],
    )

    hints = local_hints(data)
    if hints:
        print(colour("Highlights", "cyan"))
        for item in hints:
            print(f"  • {item}")
        print()

    print(colour("SQLite thread counters", "bold"))
    print("-" * 22)
    explain(
        "Codex keeps a small local SQLite database of conversation threads. A thread is roughly a saved Codex conversation. The token counter here is Codex's local running total for those threads."
    )
    if selected and not selected.get("error"):
        sqlite_rows = [
            ["Database", selected.get("database") or "—"],
            ["Threads", fmt_int(selected.get("rows"))],
            ["Tokens used, total", fmt_int(selected.get("tokens_used_sum"))],
            ["Tokens used, max thread", fmt_int(selected.get("tokens_used_max"))],
            [
                "Oldest thread timestamp",
                fmt_local_timestamp(selected.get("created_at_min")),
            ],
            [
                "Newest thread timestamp",
                fmt_local_timestamp(selected.get("updated_at_max")),
            ],
        ]
        print_counter_table(
            "SQLite thread counter details", ["Metric", "Value"], sqlite_rows
        )
    elif selected and selected.get("error"):
        print_counter_table(
            "SQLite thread counter details",
            ["Metric", "Value"],
            [
                ["Database", selected.get("database") or "—"],
                ["Error", selected.get("error")],
            ],
        )
    else:
        print_counter_table("SQLite thread counter details", ["Metric", "Value"], [])

    by_model_rows = []
    if selected and isinstance(selected.get("by_model"), list):
        total_sqlite = max(1, int(selected.get("tokens_used_sum") or 0))
        for item in selected["by_model"][:top]:
            tokens = int(item.get("tokens_used") or 0)
            threads = int(item.get("threads") or 0)
            by_model_rows.append(
                [
                    str(item.get("model", "—")),
                    fmt_int(threads),
                    fmt_int(tokens),
                    fmt_int(tokens // max(1, threads)),
                    fmt_percent(tokens / total_sqlite * 100),
                ]
            )
    explain(
        "This table groups the local thread counters by model so you can see which model accounts for most recorded usage on this machine."
    )
    print_counter_table(
        "Tokens by model, from SQLite",
        ["Model", "Threads", "Tokens", "Avg/thread", "Share"],
        by_model_rows,
    )

    print(colour("Session JSONL metadata", "bold"))
    print("-" * 22)
    explain(
        "Codex also writes session files in JSONL format, one JSON record per line. This script scans metadata and token counters from those files, not prompt or transcript text."
    )
    session_meta_rows = [
        ["Session files", fmt_int(sessions.get("session_files"))],
        [
            "Files with token totals",
            fmt_int(sessions.get("files_with_final_token_totals")),
        ],
        ["JSONL lines scanned", fmt_int(sessions.get("jsonl_lines_scanned"))],
        ["Parse/read errors", fmt_int(sessions.get("parse_or_read_errors"))],
        [
            "File mtime range",
            f"{sessions.get('file_mtime_start_local') or '—'} → {sessions.get('file_mtime_end_local') or '—'}",
        ],
    ]
    print_counter_table(
        "Session JSONL metadata details", ["Metric", "Value"], session_meta_rows
    )

    totals = sessions.get("final_token_totals_sum", {})
    token_rows = [
        [field.replace("_", " ").title(), fmt_int(totals.get(field))]
        for field in USAGE_FIELDS
    ]
    explain(
        "These totals use the last token counter seen in each session file. That avoids obvious double-counting, but the result is still an operational estimate rather than official billing data."
    )
    print_counter_table(
        "Approximate token totals, from final session counters",
        ["Field", "Total"],
        token_rows,
    )

    daily = sessions.get("daily_usage", [])
    daily_rows = [
        [
            str(row.get("date")),
            fmt_int(row.get("sessions")),
            fmt_int(row.get("total_tokens")),
            fmt_int(row.get("output_tokens")),
        ]
        for row in daily
    ]
    explain(
        "Daily totals show when local Codex activity happened. They are grouped by the session file dates available on this machine."
    )
    print_counter_table(
        f"Daily local token totals, last {len(daily)} days",
        ["Date", "Sessions", "Total tokens", "Output tokens"],
        daily_rows,
    )

    model_token_totals = sessions.get("model_token_totals", {})
    model_rows = []
    total_session_tokens = max(1, int(totals.get("total_tokens") or 0))
    for model, count in sessions.get("models_by_session", [])[:top]:
        model_total = int(model_token_totals.get(model, {}).get("total_tokens", 0))
        model_rows.append(
            [
                str(model or "—"),
                fmt_int(count),
                fmt_int(model_total),
                fmt_percent(model_total / total_session_tokens * 100),
            ]
        )
    explain(
        "This table comes from the session files rather than the SQLite thread database. It is a second local view of which models appear in your Codex history."
    )
    print_counter_table(
        "Models seen in session metadata",
        ["Model", "Sessions", "Final tokens", "Share"],
        model_rows,
    )

    top_rows = []
    for item in sessions.get("top_sessions_by_total_tokens", [])[:top]:
        usage = item.get("usage", {})
        top_rows.append(
            [
                str(item.get("date", "—")),
                str(item.get("model", "—")),
                fmt_int(usage.get("total_tokens")),
                fmt_int(usage.get("output_tokens")),
                str(item.get("project", "—")),
                str(item.get("session_file", "—")),
            ]
        )
    explain(
        "Top sessions are the largest local sessions by total token counter. Use this to find projects or conversations that dominate local usage."
    )
    print_counter_table(
        "Top sessions by total tokens",
        ["Date", "Model", "Total", "Output", "Project", "Session file"],
        top_rows,
    )

    print("Notes")
    print("-----")
    print("• This mode is local-only and made no network calls.")
    print(
        "• SQLite 'tokens_used' is Codex's local counter; it may not equal billable server-side usage."
    )
    print(
        "• Session token totals are taken from the final total_token_usage seen per session file to avoid obvious double-counting."
    )


def flatten_interesting(
    obj: Any,
    prefix: str = "",
    rows: list[tuple[str, str]] | None = None,
    limit: int = 80,
) -> list[tuple[str, str]]:
    rows = rows if rows is not None else []
    if len(rows) >= limit:
        return rows
    if isinstance(obj, dict):
        for key, value in obj.items():
            if len(rows) >= limit:
                break
            path = f"{prefix}.{key}" if prefix else str(key)
            if isinstance(value, (dict, list)):
                flatten_interesting(value, path, rows, limit)
            elif INTERESTING_ONLINE_KEY_RE.search(path):
                rows.append((path, scalar_preview(value)))
                if len(rows) >= limit:
                    break
    elif isinstance(obj, list):
        if prefix and INTERESTING_ONLINE_KEY_RE.search(prefix):
            rows.append((prefix, f"list[{len(obj)}]"))
        for i, value in enumerate(obj[:10]):
            if isinstance(value, (dict, list)):
                flatten_interesting(value, f"{prefix}[{i}]", rows, limit)
    return rows


def scalar_preview(value: Any) -> str:
    if isinstance(value, (dict, list)):
        return f"{type(value).__name__}[{len(value)}]"
    text = str(value)
    return truncate_display(text, 80)


def online_hints(data: dict[str, Any]) -> list[str]:
    hints: list[str] = []
    for name, item in data.get("endpoints", {}).items():
        if not item.get("ok"):
            hints.append(f"{name} failed or is unavailable: {item.get('error')}")
    return hints


def get_nested(obj: Any, *keys: str) -> Any:
    cur = obj
    for key in keys:
        if not isinstance(cur, dict):
            return None
        cur = cur.get(key)
    return cur


def interpret_limit_window(prefix: str, window: Any) -> list[list[str]]:
    if not isinstance(window, dict):
        return []
    rows: list[list[str]] = []
    used = window.get("used_percent")
    reset_after = window.get("reset_after_seconds")
    reset_at = window.get("reset_at")
    if used is not None:
        rows.append([f"{prefix} used", f"{used}%"])
    if reset_after is not None:
        rows.append([f"{prefix} resets in", fmt_duration_seconds(reset_after)])
    if reset_at is not None:
        rows.append([f"{prefix} resets at", fmt_local_timestamp(reset_at)])
    return rows


def interpreted_online_summary(data: dict[str, Any]) -> list[list[str]]:
    endpoints = data.get("endpoints", {}) if isinstance(data, dict) else {}
    usage_item = (
        endpoints.get("rate_limit_status", {}) if isinstance(endpoints, dict) else {}
    )
    usage = (
        usage_item.get("data")
        if isinstance(usage_item, dict) and usage_item.get("ok")
        else None
    )
    profile_item = endpoints.get("profile", {}) if isinstance(endpoints, dict) else {}
    profile = (
        profile_item.get("data")
        if isinstance(profile_item, dict) and profile_item.get("ok")
        else None
    )
    daily_item = (
        endpoints.get("daily_token_usage_breakdown", {})
        if isinstance(endpoints, dict)
        else {}
    )
    daily = (
        daily_item.get("data")
        if isinstance(daily_item, dict) and daily_item.get("ok")
        else None
    )

    rows: list[list[str]] = []
    if isinstance(usage, dict):
        rows.append(["Plan", scalar_preview(usage.get("plan_type") or "—")])
        rate_limit = usage.get("rate_limit")
        if isinstance(rate_limit, dict):
            rows.append(["Primary limit allowed", str(rate_limit.get("allowed", "—"))])
            rows.append(
                ["Primary limit reached", str(rate_limit.get("limit_reached", "—"))]
            )
            rows.extend(
                interpret_limit_window(
                    "Primary window", rate_limit.get("primary_window")
                )
            )
            rows.extend(
                interpret_limit_window(
                    "Weekly window", rate_limit.get("secondary_window")
                )
            )
        credits = usage.get("credits")
        if isinstance(credits, dict):
            rows.append(
                [
                    "Credits balance",
                    fmt_int(credits.get("balance"))
                    if isinstance(credits.get("balance"), (int, float))
                    else scalar_preview(credits.get("balance")),
                ]
            )
            rows.append(["Has credits", str(credits.get("has_credits", "—"))])
            rows.append(["Unlimited credits", str(credits.get("unlimited", "—"))])
        add = usage.get("additional_rate_limits")
        if isinstance(add, list) and add:
            for index, item in enumerate(add, start=1):
                if not isinstance(item, dict):
                    continue
                name = (
                    item.get("limit_name")
                    or item.get("metered_feature")
                    or f"Additional limit {index}"
                )
                limit = item.get("rate_limit")
                if isinstance(limit, dict):
                    rows.append(
                        [f"{name} reached", str(limit.get("limit_reached", "—"))]
                    )
                    rows.extend(
                        interpret_limit_window(
                            f"{name} primary", limit.get("primary_window")
                        )
                    )
                    rows.extend(
                        interpret_limit_window(
                            f"{name} weekly", limit.get("secondary_window")
                        )
                    )
    if isinstance(profile, dict):
        stats = profile.get("stats") if isinstance(profile.get("stats"), dict) else {}
        rows.append(["Lifetime tokens", fmt_int(stats.get("lifetime_tokens"))])
        rows.append(["Peak daily tokens", fmt_int(stats.get("peak_daily_tokens"))])
        effort = stats.get("most_used_reasoning_effort")
        effort_pct = stats.get("most_used_reasoning_effort_percentage")
        if effort is not None:
            rows.append(
                [
                    "Most used reasoning effort",
                    f"{effort} ({fmt_percent(float(effort_pct)) if isinstance(effort_pct, (int, float)) else '—'})",
                ]
            )
    if isinstance(daily, dict):
        points = daily.get("data")
        if isinstance(points, list) and points:
            latest = points[-1] if isinstance(points[-1], dict) else None
            if latest:
                date = (
                    latest.get("date")
                    or latest.get("start_date")
                    or latest.get("bucket_start_date")
                    or "latest bucket"
                )
                total = (
                    latest.get("credits")
                    or latest.get("total")
                    or latest.get("total_credits")
                )
                if total is not None:
                    rows.append([f"Daily breakdown {date}", scalar_preview(total)])
    return rows


def print_interpreted_online_summary(data: dict[str, Any]) -> None:
    rows = interpreted_online_summary(data)
    if not rows:
        return
    explain(
        "This is the plain-English view of the online usage response: plan, current rate-limit pressure, reset times, credit status, and lifetime usage where available."
    )
    print_counter_table("Interpreted online summary", ["Metric", "Value"], rows)


ONLINE_ENDPOINT_LABELS = {
    "rate_limit_status": "Rate limit status",
    "daily_token_usage_breakdown": "Daily online usage breakdown",
    "credit_usage_events": "Credit usage events",
    "profile": "Profile statistics",
}


def endpoint_label(name: str) -> str:
    return ONLINE_ENDPOINT_LABELS.get(name, name.replace("_", " ").title())


def endpoint_explanation(name: str) -> str:
    explanations = {
        "rate_limit_status": "This section shows whether Codex says you are currently allowed to use the service, how much of each visible rate-limit window is used, and when those windows reset.",
        "daily_token_usage_breakdown": "This section summarises the recent online daily usage breakdown returned by Codex. The endpoint reports its own unit, so the table labels use that unit rather than assuming credits or tokens.",
        "credit_usage_events": "This section lists credit-related events when the backend returns any. If the table is empty, the endpoint did not report credit events for this account at the time of the check.",
        "profile": "This section shows account-level usage statistics returned by the profile endpoint, such as lifetime tokens, streaks, and recent daily token buckets.",
    }
    return explanations.get(
        name,
        "This section shows the readable usage-related fields returned by this endpoint.",
    )


def endpoint_overview_rows(
    name: str, item: dict[str, Any], data_obj: Any
) -> list[list[str]]:
    rows = [
        ["Endpoint", item.get("path") or "—"],
        ["HTTP status", str(item.get("status", "—"))],
        ["Shape", type(data_obj).__name__],
    ]
    if isinstance(data_obj, dict):
        rows.append(["Top-level keys", ", ".join(list(data_obj.keys())[:12]) or "—"])
        if isinstance(data_obj.get("data"), list):
            rows.append(["Rows returned", fmt_int(len(data_obj.get("data") or []))])
    elif isinstance(data_obj, list):
        rows.append(["Rows returned", fmt_int(len(data_obj))])
    return rows


def bool_text(value: Any) -> str:
    if isinstance(value, bool):
        return "yes" if value else "no"
    return scalar_preview(value)


def window_row(label: str, window: Any) -> list[str]:
    if not isinstance(window, dict):
        return [label, "—", "—", "—"]
    return [
        label,
        f"{window.get('used_percent')}%"
        if window.get("used_percent") is not None
        else "—",
        fmt_duration_seconds(window.get("reset_after_seconds")),
        fmt_local_timestamp(window.get("reset_at")),
    ]


def print_rate_limit_status_tables(
    item: dict[str, Any], data_obj: dict[str, Any], top: int
) -> None:
    rate_limit = (
        data_obj.get("rate_limit")
        if isinstance(data_obj.get("rate_limit"), dict)
        else {}
    )
    credits = (
        data_obj.get("credits") if isinstance(data_obj.get("credits"), dict) else {}
    )
    status_rows = [
        ["Plan", scalar_preview(data_obj.get("plan_type") or "—")],
        ["Allowed right now", bool_text(rate_limit.get("allowed"))],
        ["Limit reached", bool_text(rate_limit.get("limit_reached"))],
        [
            "Rate-limit reached type",
            scalar_preview(data_obj.get("rate_limit_reached_type") or "—"),
        ],
        ["Credit balance", scalar_preview(credits.get("balance") if credits else "—")],
        ["Has credits", bool_text(credits.get("has_credits") if credits else None)],
        ["Unlimited credits", bool_text(credits.get("unlimited") if credits else None)],
        [
            "Overage limit reached",
            bool_text(credits.get("overage_limit_reached") if credits else None),
        ],
    ]
    print_counter_table("Rate limit status details", ["Metric", "Value"], status_rows)

    window_rows = [
        window_row("Primary window", rate_limit.get("primary_window")),
        window_row("Weekly window", rate_limit.get("secondary_window")),
    ]
    print_counter_table(
        "Rate-limit windows", ["Window", "Used", "Resets in", "Resets at"], window_rows
    )

    additional = data_obj.get("additional_rate_limits")
    add_rows: list[list[str]] = []
    if isinstance(additional, list):
        for index, entry in enumerate(additional[:top], start=1):
            if not isinstance(entry, dict):
                continue
            limit = (
                entry.get("rate_limit")
                if isinstance(entry.get("rate_limit"), dict)
                else {}
            )
            primary = (
                limit.get("primary_window")
                if isinstance(limit.get("primary_window"), dict)
                else {}
            )
            weekly = (
                limit.get("secondary_window")
                if isinstance(limit.get("secondary_window"), dict)
                else {}
            )
            add_rows.append(
                [
                    str(
                        entry.get("limit_name")
                        or entry.get("metered_feature")
                        or f"Additional limit {index}"
                    ),
                    bool_text(limit.get("limit_reached")),
                    f"{primary.get('used_percent')}%"
                    if primary.get("used_percent") is not None
                    else "—",
                    fmt_duration_seconds(primary.get("reset_after_seconds")),
                    f"{weekly.get('used_percent')}%"
                    if weekly.get("used_percent") is not None
                    else "—",
                    fmt_duration_seconds(weekly.get("reset_after_seconds")),
                ]
            )
    print_counter_table(
        "Additional rate limits",
        [
            "Name",
            "Reached",
            "Primary used",
            "Primary resets in",
            "Weekly used",
            "Weekly resets in",
        ],
        add_rows,
    )


def top_name_value(values: Any) -> tuple[str, Any]:
    if not isinstance(values, dict) or not values:
        return "—", None
    name, value = max(
        values.items(),
        key=lambda item: (
            float(item[1] or 0) if isinstance(item[1], (int, float)) else -1
        ),
    )
    return str(name), value


def model_credit_total(models: Any) -> float | None:
    if not isinstance(models, list):
        return None
    total = 0.0
    found = False
    for model in models:
        if isinstance(model, dict) and isinstance(model.get("credits"), (int, float)):
            total += float(model["credits"])
            found = True
    return total if found else None


def print_daily_breakdown_tables(
    item: dict[str, Any], data_obj: dict[str, Any], top: int
) -> None:
    points = data_obj.get("data") if isinstance(data_obj.get("data"), list) else []
    units = scalar_preview(data_obj.get("units") or "usage units")
    group_by = scalar_preview(data_obj.get("group_by") or "date")
    unit_label = units if units != "—" else "value"
    print_counter_table(
        "Daily breakdown metadata",
        ["Metric", "Value"],
        [
            ["Units", units],
            ["Grouped by", group_by],
            ["Days returned", fmt_int(len(points))],
        ],
    )

    recent = points[-top:] if top > 0 else points
    rows: list[list[str]] = []
    latest_surfaces: dict[str, Any] | None = None
    latest_models: list[Any] | None = None
    for point in recent:
        if not isinstance(point, dict):
            continue
        surfaces = (
            point.get("product_surface_usage_values")
            if isinstance(point.get("product_surface_usage_values"), dict)
            else {}
        )
        models = point.get("models") if isinstance(point.get("models"), list) else []
        surface_name, surface_value = top_name_value(surfaces)
        top_model = "—"
        top_model_credits = None
        if models:
            model = max(
                [m for m in models if isinstance(m, dict)],
                key=lambda m: numeric_sort_value(m.get("credits")),
                default=None,
            )
            if model:
                top_model = str(model.get("model") or "—")
                top_model_credits = model.get("credits")
        total = model_credit_total(models)
        rows.append(
            [
                str(point.get("date") or point.get("start_date") or "—"),
                fmt_number(total),
                f"{surface_name} ({fmt_number(surface_value)})"
                if surface_value is not None
                else surface_name,
                f"{top_model} ({fmt_number(top_model_credits)})"
                if top_model_credits is not None
                else top_model,
            ]
        )
        latest_surfaces = surfaces
        latest_models = models
    print_counter_table(
        f"Daily online usage, latest {len(rows)} days",
        ["Date", f"Total {unit_label}", "Top surface", "Top model"],
        rows,
    )

    if latest_surfaces:
        surface_rows = [
            [name, fmt_number(value)]
            for name, value in sorted(
                latest_surfaces.items(),
                key=lambda item: (
                    float(item[1] or 0) if isinstance(item[1], (int, float)) else 0
                ),
                reverse=True,
            )[:top]
        ]
        print_counter_table(
            "Latest day by product surface",
            ["Surface", unit_label.title()],
            surface_rows,
        )
    if latest_models:
        model_rows = []
        for model in sorted(
            [m for m in latest_models if isinstance(m, dict)],
            key=lambda m: numeric_sort_value(m.get("credits")),
            reverse=True,
        )[:top]:
            model_rows.append(
                [
                    str(model.get("model") or "—"),
                    str(model.get("speed") or "—"),
                    fmt_number(model.get("credits")),
                ]
            )
        print_counter_table(
            "Latest day by model", ["Model", "Speed", unit_label.title()], model_rows
        )


def print_credit_events_tables(
    item: dict[str, Any], data_obj: dict[str, Any], top: int
) -> None:
    events = data_obj.get("data") if isinstance(data_obj.get("data"), list) else []
    rows: list[list[str]] = []
    for event in events[:top]:
        if not isinstance(event, dict):
            continue
        date = (
            event.get("created_at")
            or event.get("timestamp")
            or event.get("date")
            or event.get("start_date")
            or "—"
        )
        rows.append(
            [
                fmt_local_timestamp(date) if date != "—" else "—",
                scalar_preview(
                    event.get("type")
                    or event.get("event_type")
                    or event.get("reason")
                    or "—"
                ),
                fmt_number(
                    event.get("credits") or event.get("amount") or event.get("delta")
                ),
                scalar_preview(
                    event.get("description")
                    or event.get("title")
                    or event.get("message")
                    or "—"
                ),
            ]
        )
    print_counter_table(
        "Credit usage events", ["Date", "Event", "Credits", "Description"], rows
    )


def print_profile_tables(
    item: dict[str, Any], data_obj: dict[str, Any], top: int
) -> None:
    stats = data_obj.get("stats") if isinstance(data_obj.get("stats"), dict) else {}
    profile = (
        data_obj.get("profile") if isinstance(data_obj.get("profile"), dict) else {}
    )
    rows = [
        ["Lifetime tokens", fmt_int(stats.get("lifetime_tokens"))],
        ["Peak daily tokens", fmt_int(stats.get("peak_daily_tokens"))],
        ["Current streak", f"{fmt_int(stats.get('current_streak_days'))} days"],
        ["Longest streak", f"{fmt_int(stats.get('longest_streak_days'))} days"],
        ["Total threads", fmt_int(stats.get("total_threads"))],
        [
            "Fast mode usage",
            fmt_percent(float(stats.get("fast_mode_usage_percentage")))
            if isinstance(stats.get("fast_mode_usage_percentage"), (int, float))
            else "—",
        ],
        [
            "Most used reasoning effort",
            scalar_preview(stats.get("most_used_reasoning_effort") or "—"),
        ],
        [
            "Reasoning effort share",
            fmt_percent(float(stats.get("most_used_reasoning_effort_percentage")))
            if isinstance(
                stats.get("most_used_reasoning_effort_percentage"), (int, float)
            )
            else "—",
        ],
        ["Profile fields present", ", ".join(list(profile.keys())[:8]) or "—"],
    ]
    print_counter_table("Profile statistics", ["Metric", "Value"], rows)

    daily = (
        stats.get("daily_usage_buckets")
        if isinstance(stats.get("daily_usage_buckets"), list)
        else []
    )
    daily_rows = [
        [str(point.get("start_date") or "—"), fmt_int(point.get("tokens"))]
        for point in daily[-top:]
        if isinstance(point, dict)
    ]
    print_counter_table(
        f"Profile daily tokens, latest {len(daily_rows)} days",
        ["Date", "Tokens"],
        daily_rows,
    )


def print_generic_endpoint_table(
    name: str, item: dict[str, Any], data_obj: Any, top: int
) -> None:
    rows = [[path, value] for path, value in flatten_interesting(data_obj, limit=top)]
    print_counter_table(f"{endpoint_label(name)} fields", ["Field", "Value"], rows)


def print_online_endpoint(name: str, item: dict[str, Any], top: int) -> None:
    title = endpoint_label(name)
    print(colour(title, "bold"))
    print("-" * min(display_width(title), 80))
    explain(endpoint_explanation(name))
    if not item.get("ok"):
        print_counter_table(
            "Endpoint status",
            ["Metric", "Value"],
            [
                ["Status", "error"],
                ["Error", json.dumps(item.get("error"), ensure_ascii=False)],
            ],
        )
        return
    data_obj = item.get("data")
    if name == "rate_limit_status" and isinstance(data_obj, dict):
        print_rate_limit_status_tables(item, data_obj, top)
    elif name == "daily_token_usage_breakdown" and isinstance(data_obj, dict):
        print_daily_breakdown_tables(item, data_obj, top)
    elif name == "credit_usage_events" and isinstance(data_obj, dict):
        print_credit_events_tables(item, data_obj, top)
    elif name == "profile" and isinstance(data_obj, dict):
        print_profile_tables(item, data_obj, top)
    else:
        print_generic_endpoint_table(name, item, data_obj, top)


def print_technical_endpoint_details(name: str, item: dict[str, Any], top: int) -> None:
    title = f"{endpoint_label(name)} technical details"
    print(colour(title, "bold"))
    print("-" * min(display_width(title), 80))
    if not item.get("ok"):
        print_counter_table(
            "Endpoint metadata",
            ["Metric", "Value"],
            [
                ["Endpoint", item.get("path") or "—"],
                ["Status", "error"],
                ["Error", json.dumps(item.get("error"), ensure_ascii=False)],
            ],
        )
        return
    data_obj = item.get("data")
    print_counter_table(
        "Endpoint metadata",
        ["Metric", "Value"],
        endpoint_overview_rows(name, item, data_obj),
    )
    rows = [[path, value] for path, value in flatten_interesting(data_obj, limit=top)]
    print_counter_table("Filtered raw fields", ["Field", "Value"], rows)


def print_online_technical_details(data: dict[str, Any], top: int) -> None:
    print(colour("Technical details", "bold"))
    print("-" * 17)
    explain(
        "These details are kept at the bottom for transparency. They show endpoint paths, response shapes, and a small filtered sample of raw usage-like fields; they are not the primary user-facing report."
    )
    for name, item in data.get("endpoints", {}).items():
        print_technical_endpoint_details(name, item, top)
        print()


def quick_summary_lines(summary: dict[str, Any]) -> list[str]:
    lines: list[str] = []
    resets = summary.get("reset_credits", {}) if isinstance(summary, dict) else {}
    online = summary.get("online_usage", {}) if isinstance(summary, dict) else {}
    if isinstance(resets, dict) and resets.get("ok", True):
        lines.append(f"Available resets: {resets.get('available_count', '—')}")
        credits = resets.get("credits", [])
        available = (
            [
                c
                for c in credits
                if isinstance(c, dict) and c.get("status") == "available"
            ]
            if isinstance(credits, list)
            else []
        )
        if available:
            next_expiry = min(
                available,
                key=lambda c: (
                    c.get("days_remaining")
                    if isinstance(c.get("days_remaining"), (int, float))
                    else 10**9
                ),
            )
            lines.append(f"Next reset expiry: {next_expiry.get('time_remaining', '—')}")
    endpoints = online.get("endpoints", {}) if isinstance(online, dict) else {}
    usage_item = (
        endpoints.get("rate_limit_status", {}) if isinstance(endpoints, dict) else {}
    )
    usage = (
        usage_item.get("data")
        if isinstance(usage_item, dict) and usage_item.get("ok")
        else None
    )
    if isinstance(usage, dict):
        lines.append(f"Plan: {usage.get('plan_type', '—')}")
        primary = get_nested(usage, "rate_limit", "primary_window", "used_percent")
        weekly = get_nested(usage, "rate_limit", "secondary_window", "used_percent")
        primary_reset = get_nested(
            usage, "rate_limit", "primary_window", "reset_after_seconds"
        )
        if primary is not None:
            lines.append(f"Primary limit used: {primary}%")
        if weekly is not None:
            lines.append(f"Weekly limit used: {weekly}%")
        if primary_reset is not None:
            lines.append(f"Primary resets in: {fmt_duration_seconds(primary_reset)}")
    profile_item = endpoints.get("profile", {}) if isinstance(endpoints, dict) else {}
    profile = (
        profile_item.get("data")
        if isinstance(profile_item, dict) and profile_item.get("ok")
        else None
    )
    lifetime = (
        get_nested(profile, "stats", "lifetime_tokens")
        if isinstance(profile, dict)
        else None
    )
    if lifetime is not None:
        lines.append(f"Lifetime tokens: {fmt_int(lifetime)}")
    return lines or ["Quick summary unavailable; choose a report for details."]


def print_online_usage(data: dict[str, Any], top: int = 30) -> None:
    section("Codex Online Usage / Profile")
    explain(
        "This section asks Codex's read-only backend endpoints what they currently know about your plan, rate-limit windows, credits, and profile statistics. It uses your existing Codex login, not an API key."
    )
    print_counter_table(
        "Online report overview",
        ["Metric", "Value"],
        [
            ["Retrieved", data.get("retrieved_at_local")],
            ["Network calls made", data.get("network_calls_made")],
            ["Methods", "GET only"],
            ["Privacy", "responses redacted before display/export"],
        ],
    )

    hints = online_hints(data)
    if hints:
        print(colour("Endpoint notes", "yellow"))
        for item in hints:
            print(f"  ⚠️  {item}")
        print()

    print_interpreted_online_summary(data)

    explain(
        "The endpoint sections below use readable labels first. Technical endpoint paths and filtered raw fields are collected later under Technical details."
    )

    for name, item in data.get("endpoints", {}).items():
        print_online_endpoint(name, item, top)
        print()
    print_online_technical_details(data, top)
    print("Note: These endpoints are undocumented and may change.")


def admin_group_label(row: dict[str, Any], fields: list[str]) -> str:
    parts = []
    for field in fields:
        value = row.get(field)
        if value not in (None, ""):
            parts.append(f"{field}={value}")
    return ", ".join(parts) if parts else "(all)"


def admin_usage_totals(rows: list[dict[str, Any]]) -> dict[str, int]:
    totals = Counter()
    for row in rows:
        for key in [
            "input_tokens",
            "output_tokens",
            "input_cached_tokens",
            "total_tokens",
            "num_model_requests",
        ]:
            totals[key] += int(row.get(key) or 0)
    return dict(totals)


def print_api_usage(data: dict[str, Any], top: int) -> None:
    section("OpenAI API Usage And Costs")
    explain(
        "This optional report calls the OpenAI Admin API for organisation-level API usage and costs. It is separate from ChatGPT, Codex subscription, reset-credit, and local Codex usage reports."
    )
    usage = data.get("usage") if isinstance(data.get("usage"), dict) else {}
    costs = data.get("costs") if isinstance(data.get("costs"), dict) else {}
    overview_rows = [
        ["Retrieved", data.get("retrieved_at_local")],
        ["Days", fmt_int(data.get("days"))],
        ["Bucket width", data.get("bucket_width")],
        ["Group by", ", ".join(data.get("group_by") or []) or "(none)"],
        ["Network calls made", fmt_int(data.get("network_calls_made"))],
        ["Usage status", "ok" if usage.get("ok") else "error"],
        [
            "Costs status",
            "skipped"
            if costs.get("skipped")
            else ("ok" if costs.get("ok") else "error"),
        ],
        ["Privacy", "Admin key hidden; account identifiers shortened"],
    ]
    print_counter_table("Admin API report overview", ["Metric", "Value"], overview_rows)

    if data.get("notes"):
        print(colour("Notes", "yellow"))
        for note in data["notes"]:
            print(f"  • {note}")
        print()

    if "usage" not in data and data.get("error"):
        print_counter_table(
            "Admin API key",
            ["Setting", "Value"],
            [
                ["Required environment variable", "OPENAI_ADMIN_KEY"],
                ["Status", data.get("error") or "missing"],
            ],
        )
        return

    if usage.get("ok"):
        usage_rows = usage.get("rows") if isinstance(usage.get("rows"), list) else []
        totals = admin_usage_totals(usage_rows)
        print_counter_table(
            "Completions usage totals",
            ["Metric", "Value"],
            [
                ["Input tokens", fmt_int(totals.get("input_tokens"))],
                ["Cached input tokens", fmt_int(totals.get("input_cached_tokens"))],
                ["Output tokens", fmt_int(totals.get("output_tokens"))],
                ["Total input + output tokens", fmt_int(totals.get("total_tokens"))],
                ["Model requests", fmt_int(totals.get("num_model_requests"))],
                ["Rows", fmt_int(len(usage_rows))],
                ["Pages", fmt_int(usage.get("pages_returned"))],
            ],
        )
        group_fields = data.get("group_by", [])
        rows = []
        for row in sorted(
            usage_rows,
            key=lambda item: int(item.get("total_tokens") or 0),
            reverse=True,
        )[:top]:
            rows.append(
                [
                    row.get("start_time_local") or "—",
                    admin_group_label(row, group_fields),
                    fmt_int(row.get("input_tokens")),
                    fmt_int(row.get("output_tokens")),
                    fmt_int(row.get("total_tokens")),
                    fmt_int(row.get("num_model_requests")),
                ]
            )
        print_counter_table(
            f"Top completions usage rows, latest query ({len(rows)} shown)",
            ["Bucket start", "Group", "Input", "Output", "Total", "Requests"],
            rows,
        )
    else:
        print_counter_table(
            "Completions usage status",
            ["Metric", "Value"],
            [["Error", json.dumps(usage.get("error"), ensure_ascii=False)]],
        )

    if costs.get("skipped"):
        print_counter_table(
            "Costs status", ["Metric", "Value"], [["Skipped", costs.get("reason")]]
        )
    elif costs.get("ok"):
        cost_rows = costs.get("rows") if isinstance(costs.get("rows"), list) else []
        total_by_currency: Counter[str] = Counter()
        for row in cost_rows:
            currency = str(row.get("currency") or "unknown")
            total_by_currency[currency] += float(row.get("amount") or 0.0)
        print_counter_table(
            "Cost totals",
            ["Currency", "Amount"],
            [
                [currency.upper(), fmt_number(amount, decimals=4)]
                for currency, amount in total_by_currency.items()
            ],
        )
        group_fields = data.get("group_by", [])
        rows = []
        for row in sorted(
            cost_rows,
            key=lambda item: numeric_sort_value(item.get("amount")),
            reverse=True,
        )[:top]:
            rows.append(
                [
                    row.get("start_time_local") or "—",
                    admin_group_label(row, group_fields),
                    fmt_number(row.get("amount"), decimals=4),
                    str(row.get("currency") or "—").upper(),
                    str(row.get("line_item") or "—"),
                ]
            )
        print_counter_table(
            f"Top cost rows, latest query ({len(rows)} shown)",
            ["Bucket start", "Group", "Amount", "Currency", "Line item"],
            rows,
        )
    else:
        print_counter_table(
            "Costs status",
            ["Metric", "Value"],
            [["Error", json.dumps(costs.get("error"), ensure_ascii=False)]],
        )


def menu_clear() -> None:
    if sys.stdout.isatty():
        os.system("clear")


def menu_box_width(title: str, lines: list[str]) -> int:
    return max([display_width(title), *(display_width(line) for line in lines), 28]) + 4


def centre_display(value: str, width: int) -> str:
    value_width = display_width(value)
    left = max(0, (width - value_width) // 2)
    right = max(0, width - value_width - left)
    return " " * left + value + " " * right


def menu_box(title: str, lines: list[str], width: int | None = None) -> None:
    width = width or menu_box_width(title, lines)
    print("┌" + "─" * width + "┐")
    print("│" + centre_display(title, width) + "│")
    print("├" + "─" * width + "┤")
    for line in lines:
        print("│  " + pad_display(line, width - 2) + "│")
    print("└" + "─" * width + "┘")


def menu_read_choice(prompt: str = "Choose an option: ") -> str:
    try:
        return input(prompt).strip().lower()
    except EOFError:
        return "q"


def after_report(action: Callable[[], None]) -> str:
    if not sys.stdin.isatty():
        return "menu"
    while True:
        choice = menu_read_choice("\n[r] Refresh  [m] Menu  [q] Quit: ")
        if choice in {"r", "refresh"}:
            menu_clear()
            action()
            continue
        if choice in {"m", "menu", ""}:
            return "menu"
        if choice in {"q", "quit", "exit"}:
            return "quit"
        print("Please choose r, m, or q.")


def menu_show_settings_help(top: int, days: int, warn_days: int) -> None:
    menu_clear()
    section("Display Settings")
    print("These settings only affect how much information the menu shows during this")
    print(
        "run. They do not change Codex, your account, your Codex home directory,"
        " or any server setting."
    )
    print()
    print_kv("Current top", top)
    print("  top controls ranked-table length. Examples:")
    print("    • Top sessions by total tokens")
    print("    • Tokens by model")
    print("    • Technical details fields for online endpoints")
    print(
        "  Use a small number such as 5 for compact output, or 20+ for deeper review."
    )
    print("  In online reports this also limits Technical details field samples.")
    print()
    print_kv("Current days", days)
    print("  days controls how many recent calendar days appear in local daily-usage")
    print("  tables. It does not delete or ignore older data; it only limits display.")
    print()
    print_kv("Current warn_days", warn_days)
    print(
        "  warn_days controls reset-credit expiry warnings. If a reset expires within"
    )
    print("  this many days, the reset report shows a warning. Use 0 to disable these")
    print(
        "  soon-expiry warnings. Expired credits still show their status if returned."
    )
    print()
    print("Press Enter at a prompt to keep the current value.")


def print_report(report: str, data: dict[str, Any], top: int, warn_days: int, auth_path: Path) -> None:
    if report == "all":
        divider = "\n" + "=" * min(terminal_width(), 100) + "\n"
        print_resets(data["reset_credits"], warn_days, auth_path)
        print(divider)
        print_local_usage(data["local_usage"], top)
        print(divider)
        print_online_usage(data["online_usage"], top)
    elif report == "resets":
        print_resets(data, warn_days, auth_path)
    elif report == "local-usage":
        print_local_usage(data, top)
    elif report == "online-usage":
        print_online_usage(data, top)
    elif report == "api-usage":
        print_api_usage(data, top)
    else:
        raise ValueError(f"Unknown report: {report}")


def render_text(report: str, data: dict[str, Any], top: int, warn_days: int, auth_path: Path) -> str:
    global COLOR_ENABLED
    previous = COLOR_ENABLED
    try:
        set_colour_mode("never")
        buffer = io.StringIO()
        with contextlib.redirect_stdout(buffer):
            print_report(report, data, top, warn_days, auth_path)
        return buffer.getvalue()
    finally:
        COLOR_ENABLED = previous
