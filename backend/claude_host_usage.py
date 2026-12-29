"""Merge local and SSH Claude request snapshots without transferring transcripts."""
from __future__ import annotations

import re

import claude_usage
from claude_session_usage import (TOKEN_FIELDS, UsageCounts, UsageRecord, collapse_requests,
                                  file_scoped_key, local_date, merge_record)
from ssh_usage import SSHUsageSnapshots

MESSAGE_KEY = re.compile(r"(?:file:)?[0-9a-f]{64}")


def valid_file(row):
    if not isinstance(row, dict) or row.keys() != {"signature", "errors", "messages"}:
        return False
    if type(row["errors"]) is not int or row["errors"] < 0 or not isinstance(row["messages"], dict):
        return False
    for key, message in row["messages"].items():
        if not MESSAGE_KEY.fullmatch(key) or not isinstance(message, dict) or message.keys() - {"present"} != {"model", "time", "usage", "alias", "final"}:
            return False
        if "present" in message and (type(message["present"]) is not int or not 0 <= message["present"] < 1 << len(TOKEN_FIELDS)):
            return False
        if (type(message["final"]) is not bool or not isinstance(message["alias"], str)
                or message["alias"] and not re.fullmatch("[0-9a-f]{64}", message["alias"])):
            return False
        model, stamp, usage = message["model"], message["time"], message["usage"]
        if not isinstance(model, str) or not model or len(model) > 256:
            return False
        if stamp is not None and (type(stamp) not in (float, int) or not -1e12 < stamp < 1e12):
            return False
        if (not isinstance(usage, list) or len(usage) != len(TOKEN_FIELDS)
                or any(type(n) is not int or not 0 <= n < 2**63 for n in usage)):
            return False
    return True


def remote_records(host, files):
    records = {}
    for file_key, row in files.items():
        for key, message in row["messages"].items():
            identity = file_scoped_key(key, file_key, host)
            counters = message["usage"]
            stamp = message["time"]
            record = UsageRecord(key, stamp, local_date(stamp), message["model"], "", "", "",
                                 UsageCounts(*counters, sum(counters)), message["alias"], message["final"],
                                 message.get("present", (1 << len(TOKEN_FIELDS)) - 1))
            merge_record(records, identity, record)
    collapse_requests(records)
    return records


def summary(records, days, errors):
    data = claude_usage.summarize_records(records.values(), None, days, details=False)
    return {"totals": data["token_totals"], "models": data["by_model"], "daily": data["daily_usage"],
            "requests": len(records), "errors": errors, "latest_record_at_unix_ms": data["latest_record_at_unix_ms"]}


class ClaudeHostUsage:
    def __init__(self, cache_directory):
        # Old composite fingerprints cannot be compared to message fingerprints.
        self.snapshots = SSHUsageSnapshots(cache_directory / "claude-ssh-usage-v2", "claude_session_usage.py",
                                          valid_file, "Claude projects directory unavailable")

    def collect(self, home, hosts, days, *, force=False):
        with self.snapshots.read_hosts(hosts, force) as futures:
            try:
                records, stats = claude_usage.local_usage_records(home)
            except OSError:
                records, stats = {}, {"available": False, "parse_or_read_errors": 1}
            errors = stats["parse_or_read_errors"]
            local = summary(records, days, errors) if stats["available"] else None
            local_total = local["totals"]["total_tokens"] if local is not None else 0
            local_status = {"host": None}
            if local is not None:
                local_status["session_tokens"] = local_total
            if not stats["available"]:
                local_status["error"] = "Claude projects directory unavailable"
            elif errors:
                local_status["error"] = "Some Claude usage records could not be read"
            timestamps = [local["latest_record_at_unix_ms"]] if local and local["latest_record_at_unix_ms"] else []
            statuses = [local_status]
            by_host = {}
            for host, future in futures:
                files, cached_status = future.result()
                status = dict(cached_status)
                statuses.append(status)
                if status["synced_at"] is None:
                    continue
                timestamps.append(status["synced_at"] * 1000)
                remote = remote_records(host, files)
                host_errors = sum(row["errors"] for row in files.values())
                errors += host_errors
                by_host[host] = summary(remote, days, host_errors)
                status["session_tokens"] = by_host[host]["totals"]["total_tokens"]
                if host_errors:
                    status.setdefault("error", "Some Claude usage records could not be read")
                for key, record in remote.items():
                    merge_record(records, key, record)

        collapse_requests(records)
        combined = summary(records, days, errors) if local is not None or by_host else None
        total = combined["totals"]["total_tokens"] if combined is not None else None
        return {"combined": combined, "local": local, "hosts": by_host, "status": statuses,
                "model_usage": {"source": "claude_requests", "models": combined["models"] if combined else None,
                                "total_tokens": total, "local_tokens": local_total if local is not None else None,
                                "additional_ssh_tokens": total - local_total if by_host else None},
                "combined_updated_at_unix_ms": max(timestamps, default=None)}
