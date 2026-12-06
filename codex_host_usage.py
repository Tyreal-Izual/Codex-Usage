"""Collect session counters over OpenSSH and merge cumulative session snapshots."""
from __future__ import annotations

import re
import sqlite3
from collections import Counter, defaultdict
from contextlib import closing

import codex_session_usage as sessions
from usage_common import codex_thread_databases, connect_sqlite_readonly, unix_milliseconds
from ssh_usage import SSHUsageSnapshots, host_list

def valid_record(row):
    fields = {"id", "date", "time", "model", "usage", "errors", "signature"}
    if not isinstance(row, dict) or row.keys() != fields:
        return False
    stamp = row["time"]
    if type(stamp) not in (float, int) or not -1e12 < stamp < 1e12:
        return False
    if not isinstance(row["date"], str) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}|unknown", row["date"]):
        return False
    if sessions.session_identity(row["id"], "") != row["id"]:
        return False
    if type(row["errors"]) is not int or row["errors"] < 0:
        return False
    if not isinstance(row["model"], str) or len(row["model"]) > 128:
        return False
    usage = row["usage"]
    if usage is None:
        return True
    return isinstance(usage, dict) and bool(usage) and all(
        key in sessions.USAGE_FIELDS and type(n) is int and 0 <= n < 2**63 for key, n in usage.items()
    )


def unique_sessions(inventories):
    selected = {}
    for host, files in inventories:
        for key, row in files.items():
            identity = row["id"] or (host, key)
            rank = sessions.snapshot_rank(row["usage"], row["time"])
            if identity not in selected or rank > selected[identity][0]:
                selected[identity] = rank, row
    return {key: row for key, (_, row) in selected.items()}


def summarize(inventories, days):
    totals = Counter()
    daily = defaultdict(Counter)
    models = defaultdict(Counter)
    records = unique_sessions(inventories).values()
    for row in records:
        usage = row["usage"] or {}
        totals.update(usage)
        day = daily[row["date"]]
        day["sessions"] += 1
        day.update(usage)
        if usage:
            model = models[row["model"] or "—"]
            model["threads"] += 1
            model["tokens_used"] += usage.get("total_tokens", 0)
    if not records:
        totals["total_tokens"] = 0
    return {"totals": dict(totals), "sessions": len(records),
            "errors": sum(row["errors"] for row in records),
            "daily": [dict(date=date, **daily[date]) for date in sorted(daily)[-days:]],
            "models": model_rows(models)}


def combined_model_usage(home, remote_sources, log_summary):
    """Keep the local SQLite model baseline, adding remote usage once per thread."""
    for path in codex_thread_databases(home):
        if not path.is_file():
            continue
        try:
            with closing(connect_sqlite_readonly(path)) as db:
                db.execute("BEGIN")  # Read the counters and their timestamp from the same snapshot.
                columns = {r[1] for r in db.execute("PRAGMA table_info(threads)")}
                if not columns:
                    continue
                if not {"id", "model", "tokens_used"} <= columns:
                    break
                counts = defaultdict(Counter)
                local_tokens = 0
                remote = unique_sessions(remote_sources)
                for identifier, model, tokens in db.execute("SELECT id, model, tokens_used FROM threads"):
                    row = remote.pop(sessions.session_identity(identifier, "") or identifier, None)
                    total = tokens or 0
                    local_tokens += total
                    # Shared threads have cumulative counters on both hosts.
                    if row and (row["usage"] or {}).get("total_tokens", 0) > total:
                        total = row["usage"]["total_tokens"]
                        model = row["model"] or model
                    group = counts[model or "(blank)"]
                    group["tokens_used"] += total
                    group["threads"] += 1
                if not counts:
                    break
                for row in remote.values():
                    if row["usage"]:
                        group = counts[row["model"] or "—"]
                        group["tokens_used"] += row["usage"].get("total_tokens", 0)
                        group["threads"] += 1
                combined_tokens = sum(row["tokens_used"] for row in counts.values())
                result = {"source": "local_sqlite_and_ssh", "total_tokens": combined_tokens, "models": model_rows(counts),
                          "local_tokens": local_tokens, "additional_ssh_tokens": combined_tokens - local_tokens}
                if "updated_at" in columns:
                    latest = db.execute("SELECT MAX(updated_at) FROM threads").fetchone()[0]
                    result["local_updated_at_unix_ms"] = unix_milliseconds(latest)
                return result
        except sqlite3.Error:
            break
    return {"source": "session_logs",
            "total_tokens": log_summary["totals"].get("total_tokens") if log_summary is not None else None,
            "models": log_summary["models"] if log_summary is not None else None}


def model_rows(counts):
    return [dict(model=name, **values) for name, values in
            sorted(counts.items(), key=lambda pair: (-pair[1]["tokens_used"], pair[0]))]


class HostUsage:
    def __init__(self, directory):
        self.snapshots = SSHUsageSnapshots(directory / "ssh-usage", "codex_session_usage.py",
                                           valid_record, "Codex sessions directory unavailable")

    def collect(self, home, hosts, days, parse, *, force=False):
        with self.snapshots.read_hosts(hosts, force) as futures:
            sources, statuses, by_host = [], [], {}
            local_summary = None
            local_log_ms = None
            try:
                local = sessions.inventory(home, {}, parse)
                sources.append((None, local))
                local_summary = summarize(sources, days)
                latest = max((row["time"] for row in local.values() if row["usage"]), default=0)
                if latest > 0:
                    local_log_ms = round(latest * 1000)
            except OSError:
                pass  # The thread database can still supply the local model history.
            for host, future in futures:
                files, status = future.result()
                status = dict(status)
                statuses.append(status)
                if status["synced_at"] is not None:
                    sources.append((host, files))
                    by_host[host] = summarize([(host, files)], days)
                    status["session_tokens"] = by_host[host]["totals"].get("total_tokens")
        combined = summarize(sources, days) if sources else None
        model_usage = combined_model_usage(home, [(name, files) for name, files in sources if name is not None], combined)
        local_ms = model_usage.get("local_updated_at_unix_ms") or local_log_ms
        timestamps = [s["synced_at"] * 1000 for s in statuses if s["synced_at"]]
        if local_ms is not None and local_ms > 0:
            timestamps.append(local_ms)
        local_status = {"host": None}
        if local_summary is not None:
            local_status["session_tokens"] = local_summary["totals"].get("total_tokens")
        else:
            local_status["error"] = "Cannot read local Codex sessions"
        return {"combined": combined, "local": local_summary, "hosts": by_host,
                "model_usage": model_usage, "status": [*statuses, local_status],
                "combined_updated_at_unix_ms": max(timestamps, default=None)}
