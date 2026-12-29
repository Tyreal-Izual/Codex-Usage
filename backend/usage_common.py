"""Small shared filesystem, configuration and transport helpers (stdlib only)."""
from __future__ import annotations

import json
import math
import os
import shutil
import ssl
import sqlite3
import sys
import tempfile
from datetime import datetime
from pathlib import Path
from typing import Any


# Source checkouts previously kept the collectors at the repository root.
# A frozen helper keeps its original module-relative paths.
PROJECT_ROOT = Path(__file__).resolve().parent
if not getattr(sys, "frozen", False):
    PROJECT_ROOT = PROJECT_ROOT.parent


class CollectionError(RuntimeError):
    def __init__(self, message: str, exit_code: int = 1) -> None:
        super().__init__(message)
        self.exit_code = exit_code


def with_history_days(data: dict[str, Any], section: str, days: int) -> dict[str, Any]:
    """Slice only daily rows, leaving cached snapshots and historical totals intact."""
    usage = data.get(section)
    rows = usage.get("daily_usage") if isinstance(usage, dict) else None
    if days < 1 or not isinstance(rows, list) or len(rows) <= days:
        return data
    return {**data, section: {**usage, "daily_usage": rows[-days:]}}


def local_now_text() -> str:
    return datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S %Z %z")


def fmt_local_timestamp(value: Any) -> str:
    if value is None or value == "":
        return "—"
    if isinstance(value, (int, float)) or (isinstance(value, str) and value.isdigit()):
        number = float(value)
        if number > 10_000_000_000:
            number /= 1000
        try:
            return (
                datetime.fromtimestamp(number)
                .astimezone()
                .strftime("%Y-%m-%d %H:%M:%S %Z %z")
            )
        except (OSError, OverflowError, ValueError):
            return str(value)
    if isinstance(value, str):
        try:
            dt = datetime.fromisoformat(value.replace("Z", "+00:00"))
            return dt.astimezone().strftime("%Y-%m-%d %H:%M:%S %Z %z")
        except ValueError:
            return value
    return str(value)


def fmt_duration_seconds(value: Any) -> str:
    try:
        seconds = int(float(value))
    except (TypeError, ValueError, OverflowError):
        return "—"
    if seconds < 0:
        return "expired"
    days, rem = divmod(seconds, 86400)
    hours, rem = divmod(rem, 3600)
    minutes, seconds = divmod(rem, 60)
    parts: list[str] = []
    if days:
        parts.append(f"{days} day{'s' if days != 1 else ''}")
    if hours:
        parts.append(f"{hours} hr{'s' if hours != 1 else ''}")
    if minutes and len(parts) < 2:
        parts.append(f"{minutes} min{'s' if minutes != 1 else ''}")
    if not parts:
        parts.append(f"{seconds} sec{'s' if seconds != 1 else ''}")
    return ", ".join(parts[:2])


def unix_milliseconds(value: Any) -> int | None:
    if isinstance(value, (int, float)) or (isinstance(value, str) and value.isdigit()):
        try:
            number = float(value)
        except ValueError:
            return None
        if not math.isfinite(number):
            return None
        return round(number if number > 10_000_000_000 else number * 1000)
    if isinstance(value, str):
        try:
            timestamp = datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
        except ValueError:
            return None
        return round(timestamp * 1000)
    return None


def codex_thread_databases(home: Path) -> tuple[Path, Path]:
    return home / "state_5.sqlite", home / "sqlite" / "state_5.sqlite"


def connect_sqlite_readonly(path: Path) -> sqlite3.Connection:
    return sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)


def resolve_claude_home() -> Path:
    return Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude").expanduser()


def resolve_snapshot_path(home: Path | None = None) -> Path:
    return Path(os.environ.get("CLAUDE_USAGE_SNAPSHOT") or
                (home or resolve_claude_home()) / "usage-dashboard.json").expanduser()


def cache_directory() -> Path:
    configured = os.environ.get("CODEX_USAGE_CACHE_DIR")
    if configured:
        return Path(configured).expanduser()
    if sys.platform == "darwin":
        base = Path.home() / "Library" / "Caches"
    elif sys.platform == "win32":
        base = Path(os.environ.get("LOCALAPPDATA") or Path.home() / "AppData" / "Local")
    else:
        base = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    return base / "codex-usage"


def export_directory() -> Path:
    return Path(os.environ.get("CODEX_USAGE_EXPORT_DIR") or
                Path.home() / "Downloads" / "codex-usage").expanduser()


def atomic_write_json(path: Path, payload: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    temporary = Path(name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2, allow_nan=False)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def ssl_context() -> ssl.SSLContext:
    """Use explicit CA roots: bundled OpenSSL may reference a missing build-host path."""
    configured = os.environ.get("SSL_CERT_FILE")
    if configured:
        return ssl.create_default_context(cafile=configured)
    for bundle in ("/etc/ssl/cert.pem", "/etc/ssl/certs/ca-certificates.crt",
                   "/etc/pki/tls/certs/ca-bundle.crt"):
        if Path(bundle).is_file():
            return ssl.create_default_context(cafile=bundle)
    return ssl.create_default_context()


def tls_diagnostics(*, probe: bool = False) -> dict[str, Any]:
    """Inspect trust configuration; optional public HEAD requests send no account data."""
    context = ssl_context()
    result: dict[str, Any] = {
        "ca_certificates": context.cert_store_stats()["x509_ca"],
        "certificate_verification": context.verify_mode == ssl.CERT_REQUIRED,
        "hostname_verification": context.check_hostname,
    }
    if probe:
        from urllib.error import HTTPError, URLError
        from urllib.request import Request, urlopen
        checks = []
        for url in ("https://chatgpt.com/", "https://api.openai.com/"):
            try:
                with urlopen(Request(url, method="HEAD"), context=context, timeout=15) as response:
                    checks.append({"url": url, "tls_verified": True, "http_status": response.status})
            except HTTPError as error:
                # An HTTP error (e.g. an unauthenticated 403) still proves TLS succeeded.
                checks.append({"url": url, "tls_verified": True, "http_status": error.code})
                error.close()
            except (URLError, OSError) as error:
                checks.append({"url": url, "tls_verified": False, "error": str(error)})
        result["probes"] = checks
    result["ok"] = bool(result["ca_certificates"] and result["certificate_verification"]
                        and result["hostname_verification"]
                        and all(check["tls_verified"] for check in result.get("probes", [])))
    return result


def find_claude_binary(explicit: Path | None = None) -> Path | None:
    candidates = [explicit, os.environ.get("CLAUDE_BIN"), shutil.which("claude"),
                  Path.home() / ".local/bin/claude", "/opt/homebrew/bin/claude",
                  "/usr/local/bin/claude"]
    for candidate in candidates:
        if candidate:
            path = Path(candidate).expanduser().absolute()
            if path.is_file() and os.access(path, os.X_OK):
                return path  # Preserve the launcher's symlink / argv[0].
    return None
