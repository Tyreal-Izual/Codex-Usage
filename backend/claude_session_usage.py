"""Claude message counters shared by the local scanner and the read-only SSH worker."""
from __future__ import annotations

from contextlib import suppress
from dataclasses import dataclass, replace
from datetime import datetime, timezone
import hashlib
import json
import math
import os
from pathlib import Path
import stat
import sys
from typing import Any, NamedTuple


def fingerprint(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8", "surrogatepass")).hexdigest()


TOKEN_FIELDS = (
    "input_tokens",
    "output_tokens",
    "cache_creation_input_tokens",
    "cache_read_input_tokens",
)
TOTAL_FIELD = "total_tokens"


def parse_timestamp(value: Any) -> datetime | None:
    if isinstance(value, (int, float)) and math.isfinite(float(value)):
        try:
            return datetime.fromtimestamp(float(value), tz=timezone.utc)
        except (OSError, OverflowError, ValueError):
            return None
    if not isinstance(value, str) or not value.strip():
        return None
    try:
        parsed = datetime.fromisoformat(value.strip().replace("Z", "+00:00"))
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed


def local_date(value: Any) -> str:
    parsed = parse_timestamp(value)
    if parsed is None:
        return "unknown"
    return parsed.astimezone().strftime("%Y-%m-%d")


def finite_number(value: Any) -> float | None:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    number = float(value)
    return number if math.isfinite(number) else None


def nonnegative_int(value: Any) -> int:
    number = finite_number(value)
    if number is None:
        return 0
    return max(0, int(number))


def token_usage(usage: dict[str, Any]) -> dict[str, int]:
    out = {field: nonnegative_int(usage.get(field)) for field in TOKEN_FIELDS}
    out[TOTAL_FIELD] = sum(out.values())
    return out


def claude_keys(obj, message):
    """A message ID is authoritative. A request ID can identify an earlier
    snapshot, but must never join two distinct known message IDs."""
    mid = message.get("id")
    rid = obj.get("requestId")
    mid = mid.strip() if isinstance(mid, str) else ""
    rid = rid.strip() if isinstance(rid, str) else ""
    if mid.startswith("\0"):
        mid = "\0" + mid
    provisional = "\0request:" + rid if rid else ""
    return mid or provisional, provisional if mid else ""


def fallback_key(
    obj: dict[str, Any],
    message: dict[str, Any],
    usage: dict[str, int],
    file_path: Path,
) -> str:
    # Older or provider-specific records can omit both identifiers. This
    # fallback still collapses repeated streaming records in the same file.
    signature = [
        str(obj.get("sessionId") or file_path.stem),
        str(obj.get("timestamp") or ""),
        str(message.get("model") or "unknown"),
        *(str(usage[field]) for field in (*TOKEN_FIELDS, TOTAL_FIELD)),
    ]
    key = fingerprint("fallback=" + "|".join(signature))
    return key if obj.get("sessionId") and obj.get("timestamp") else "file:" + key


class UsageCounts(NamedTuple):
    input_tokens: int
    output_tokens: int
    cache_creation_input_tokens: int
    cache_read_input_tokens: int
    total_tokens: int


@dataclass(frozen=True, **({"slots": True} if sys.version_info >= (3, 10) else {}))
class UsageRecord:
    key: str
    timestamp: Any
    date: str
    model: str
    project: str
    session_id: str
    session_file: str
    usage: UsageCounts
    request_alias: str = ""
    final: bool = False
    present: int = (1 << len(TOKEN_FIELDS)) - 1


def prefer_usage_record(candidate: UsageRecord, previous: UsageRecord) -> bool:
    """Choose one complete snapshot; never add or mix counters from duplicate rows."""
    amount, old_amount = candidate.usage.total_tokens, previous.usage.total_tokens
    if amount != old_amount:
        return amount > old_amount
    date, old_date = parse_timestamp(candidate.timestamp), parse_timestamp(previous.timestamp)
    return date is not None and (old_date is None or date > old_date)


def file_scoped_key(key: str, file: str, host: str = "") -> str:
    """Rows without reliable IDs may be collapsed only within their original file."""
    return f"{key}|{host}|{file}" if key.startswith("file:") else key


def merge_record(records, key, record) -> bool:
    """Retain the preferred whole snapshot and report whether the key was already seen."""
    previous = records.get(key)
    if previous is None:
        records[key] = record
        return False
    winner = record if prefer_usage_record(record, previous) else previous
    # A terminal update can omit input/cache counters supplied by the stream.
    # Only fill missing fields. Never combine two competing complete snapshots.
    if previous.final != record.final:
        final, partial = (previous, record) if previous.final else (record, previous)
        if partial.present & ~final.present:
            values = [final.usage[i] if final.present & (1 << i) else partial.usage[i]
                      for i in range(len(TOKEN_FIELDS))]
            winner = replace(final, usage=UsageCounts(*values, sum(values)),
                             present=partial.present | final.present,
                             model=partial.model if final.model == "unknown" else final.model)
    finished = [r for r in (previous, record) if r.final and parse_timestamp(r.timestamp)]
    time = min(finished, key=lambda r: parse_timestamp(r.timestamp)) if finished else winner
    records[key] = replace(winner, key=key, date=time.date, timestamp=time.timestamp,
                           request_alias=previous.request_alias or record.request_alias,
                           final=previous.final or record.final)
    return True


def collapse_requests(records):
    """Fold request-only copies after merging the files/hosts in this scope."""
    matches = [(k, r.request_alias) for k, r in records.items() if r.request_alias in records]
    count = 0
    for key, alias in matches:
        if alias != key and alias in records:
            merge_record(records, key, records.pop(alias))
            count += 1
    return count


def scan_file(file_path: Path, claude_home: Path) -> dict[str, Any]:
    records: dict[str, UsageRecord] = {}
    session_file = str(file_path.relative_to(claude_home))
    # A file-local pool shares repeated metadata without an ever-growing global intern table.
    strings: dict[str, str] = {}
    def shared(value: str) -> str:
        return strings.setdefault(value, value)
    lines_seen = 0
    parse_errors = 0
    read_failed = False
    usage_rows_seen = 0
    duplicate_rows = 0

    try:
        with file_path.open("r", encoding="utf-8", errors="replace") as handle:
            for line in handle:
                lines_seen += 1
                try:
                    obj = json.loads(line)
                except json.JSONDecodeError:
                    parse_errors += 1
                    continue
                if not isinstance(obj, dict) or obj.get("type") != "assistant":
                    continue
                message = obj.get("message")
                if not isinstance(message, dict) or obj.get("isApiErrorMessage") or message.get("model") == "<synthetic>":
                    continue
                raw_usage = message.get("usage")
                if not isinstance(raw_usage, dict):
                    continue

                usage = token_usage(raw_usage)
                usage_rows_seen += 1
                if usage[TOTAL_FIELD] <= 0:
                    continue
                primary, alias = claude_keys(obj, message)
                key = fingerprint(primary) if primary else fallback_key(obj, message, usage, file_path)
                timestamp = obj.get("timestamp")
                cwd = obj.get("cwd") if isinstance(obj.get("cwd"), str) else None
                model = message.get("model")
                record = UsageRecord(
                    key=key, timestamp=timestamp, date=shared(local_date(timestamp)),
                    model=shared(model if isinstance(model, str) and model else "unknown"), project=shared(cwd or "-"),
                    session_id=shared(str(obj.get("sessionId") or file_path.stem)), session_file=session_file,
                    usage=UsageCounts(*(usage[field] for field in (*TOKEN_FIELDS, TOTAL_FIELD))),
                    present=sum(1 << i for i, field in enumerate(TOKEN_FIELDS) if field in raw_usage),
                    request_alias=fingerprint(alias) if alias else "", final=message.get("stop_reason") is not None,
                )
                duplicate_rows += merge_record(records, key, record)
    except OSError:
        parse_errors += 1
        read_failed = True

    duplicate_rows += collapse_requests(records)
    return {
        "records": list(records.values()),
        "lines_seen": lines_seen,
        "parse_errors": parse_errors,
        "read_failed": read_failed,
        "usage_rows_seen": usage_rows_seen,
        "duplicate_rows": duplicate_rows,
    }


def inventory(home, known):
    root = home / "projects"
    if not root.is_dir():
        raise FileNotFoundError("Claude projects directory unavailable")
    files = {}

    def fail(error):
        raise error

    for directory, _, names in os.walk(root, onerror=fail):
        for name in names:
            if not name.endswith(".jsonl"):
                continue
            path = Path(directory) / name
            attributes = path.lstat()
            if not stat.S_ISREG(attributes.st_mode):
                continue
            key = fingerprint(path.relative_to(root).as_posix())
            signature = [attributes.st_size, attributes.st_mtime_ns, attributes.st_ctime_ns, attributes.st_ino]
            if known.get(key) == signature:
                files[key] = None
                continue
            scan = scan_file(path, home)
            if scan["read_failed"]:
                raise OSError("Unreadable Claude session file")
            messages = {}
            for record in scan["records"]:
                stamp = parse_timestamp(record.timestamp)
                messages[record.key] = {"model": record.model[:256], "time": stamp.timestamp() if stamp else None,
                                        "usage": record.usage[:len(TOKEN_FIELDS)],
                                        "alias": record.request_alias, "final": record.final, "present": record.present}
            files[key] = {"signature": signature, "errors": scan["parse_errors"], "messages": messages}
    return files


if __name__ == "__main__":
    try:
        if hasattr(os, "nice"):
            with suppress(OSError):
                os.nice(10)
        home = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude").expanduser()
        print(json.dumps(inventory(home, json.load(sys.stdin)), separators=(",", ":"), allow_nan=False))
    except FileNotFoundError:
        sys.exit(3)
    except (OSError, ValueError):
        sys.exit(4)
