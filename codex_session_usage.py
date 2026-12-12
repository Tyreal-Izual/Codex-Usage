"""Read Codex session counters. This module also runs standalone over SSH."""
from __future__ import annotations

from contextlib import suppress
import hashlib
import json
import math
import os
import re
import stat
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any
from uuid import UUID


def event_time(value):
    if isinstance(value, str):
        try:
            stamp = datetime.fromisoformat(value.replace("Z", "+00:00"))
            return (stamp if stamp.tzinfo else stamp.replace(tzinfo=timezone.utc)).timestamp()
        except (ValueError, OverflowError, OSError):
            pass
    return 0.0


USAGE_FIELDS = [
    "input_tokens",
    "cached_input_tokens",
    "output_tokens",
    "reasoning_output_tokens",
    "total_tokens",
]


def scan_session_file(file_path: Path) -> dict[str, Any]:
    """Parse one transcript; unchanged files reuse only usage metadata."""
    lines_seen = parse_errors = 0
    read_failed = False
    final_usage: dict[str, int] | None = None
    model: str | None = None
    provider: str | None = None
    context_window: int | None = None
    project: str | None = None

    session_id = None
    usage_timestamp = None
    try:
        with file_path.open("r", encoding="utf-8", errors="replace") as handle:
            for line in handle:
                lines_seen += 1
                try:
                    obj = json.loads(line)
                except json.JSONDecodeError:
                    parse_errors += 1
                    continue
                if not isinstance(obj, dict):
                    continue
                payload = (
                    obj.get("payload")
                    if isinstance(obj.get("payload"), dict)
                    else obj
                )
                if not isinstance(payload, dict):
                    continue

                if obj.get("type") == "session_meta" and isinstance(payload.get("id"), str):
                    session_id = payload["id"]
                if isinstance(payload.get("model"), str):
                    model = payload["model"]
                if isinstance(payload.get("model_provider"), str):
                    provider = payload["model_provider"]
                if isinstance(payload.get("cwd"), str):
                    project = payload["cwd"]

                info = payload.get("info")
                if isinstance(info, dict):
                    total_usage = info.get("total_token_usage")
                    if isinstance(total_usage, dict):
                        parsed_usage = {
                            key: int(total_usage.get(key) or 0)
                            for key in USAGE_FIELDS
                            if isinstance(total_usage.get(key), (int, float))
                            and not isinstance(total_usage.get(key), bool)
                            and math.isfinite(total_usage[key])
                            and total_usage[key] >= 0
                        }
                        if parsed_usage:
                            final_usage = parsed_usage
                            usage_timestamp = obj.get("timestamp")
                    if isinstance(info.get("model_context_window"), int):
                        context_window = int(info["model_context_window"])
    except OSError:
        parse_errors += 1
        read_failed = True

    return dict(session_id=session_id, usage_time=event_time(usage_timestamp),
                final_usage=final_usage, model=model, provider=provider,
                context_window=context_window, project=project, lines_seen=lines_seen,
                parse_errors=parse_errors, read_failed=read_failed)


def session_identity(value, filename):
    for candidate in (value, filename[-36:]):
        if isinstance(candidate, str):
            try:
                return str(UUID(candidate))
            except ValueError:
                pass
    return None


def snapshot_rank(usage, stamp):
    counters = usage or {}
    return bool(counters), stamp, counters.get("total_tokens", 0), len(counters)


def session_date(relative_parts):
    """Use the date below the session root, even if a parent is also named sessions."""
    date = "-".join(relative_parts[:3])
    return date if re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", date) else "unknown"


def inventory(home, known, parse=scan_session_file):
    """Return all live files; send counters only for new or changed files."""
    root = home / "sessions"
    if not root.is_dir():
        raise FileNotFoundError("Codex sessions directory unavailable")
    files = {}

    def fail(error):
        raise error

    for directory, _, names in os.walk(root, onerror=fail):
        for name in names:
            if not name.endswith(".jsonl"):
                continue
            path = Path(directory) / name
            relative = path.relative_to(root)
            key = hashlib.sha256(os.fsencode(relative)).hexdigest()
            attributes = path.lstat()
            if not stat.S_ISREG(attributes.st_mode):
                continue
            signature = [attributes.st_size, attributes.st_mtime_ns, attributes.st_ctime_ns, attributes.st_ino]
            if known.get(key) == signature:
                files[key] = None
                continue
            scanned = parse(path)
            if scanned["read_failed"]:
                raise OSError("Unreadable Codex session file")
            files[key] = {
                "signature": signature,
                "id": session_identity(scanned["session_id"], path.stem),
                "date": session_date(relative.parts),
                "model": (scanned["model"] or "")[:128],
                "time": scanned["usage_time"],
                "usage": scanned["final_usage"],
                "errors": scanned["parse_errors"],
            }
    return files


if __name__ == "__main__":
    try:
        if hasattr(os, "nice"):
            with suppress(OSError):
                os.nice(10)
        home = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex").expanduser()
        print(json.dumps(inventory(home, json.load(sys.stdin)), separators=(",", ":")))
    except FileNotFoundError:
        sys.exit(3)
    except (OSError, ValueError):
        sys.exit(4)
