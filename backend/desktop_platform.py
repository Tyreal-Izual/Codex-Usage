"""Local desktop facilities. Never select these from a remote SSH target's OS."""
from __future__ import annotations

import os
from pathlib import Path
import subprocess
import sys


def cache_root() -> Path:
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Caches"
    if sys.platform == "win32":
        return Path(os.environ.get("LOCALAPPDATA") or Path.home() / "AppData" / "Local")
    return Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")


def price_catalogue() -> Path:
    # Usage.app keeps its catalogue in Contents/Resources, above helper/.
    # Source and Windows --onedir builds keep the file alongside this module.
    if sys.platform == "darwin" and getattr(sys, "frozen", False):
        return Path(sys.executable).resolve().parents[1] / "model-prices.json"
    return Path(__file__).with_name("model-prices.json")


def system_ca_bundles() -> tuple[str, ...]:
    # Windows uses the default SSL context's system certificate store.
    if sys.platform == "win32":
        return ()
    return ("/etc/ssl/cert.pem", "/etc/ssl/certs/ca-certificates.crt",
            "/etc/pki/tls/certs/ca-bundle.crt")


def claude_locations() -> tuple[Path, ...]:
    if sys.platform == "win32":
        return (Path.home() / ".local/bin/claude.exe",)
    return (Path.home() / ".local/bin/claude", Path("/opt/homebrew/bin/claude"),
            Path("/usr/local/bin/claude"))


def refresh_claude() -> str | None:
    if sys.platform == "win32":
        # The optional expect / fcntl capture is unavailable. Keep reading snapshots.
        return "unsupported"
    from claude_usage_refresher import refresh_for_dashboard
    return refresh_for_dashboard()


def process_traffic() -> str | None:
    """Return nettop CSV, or None when per-process counters are unavailable."""
    if sys.platform != "darwin":
        return None
    try:
        return subprocess.run(
            ["/usr/bin/nettop", "-P", "-n", "-x", "-L", "1", "-J", "bytes_in,bytes_out"],
            capture_output=True, timeout=1.5, check=True, text=True, errors="replace",
        ).stdout
    except (OSError, subprocess.SubprocessError):
        return None
