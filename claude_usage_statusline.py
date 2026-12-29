"""Compatibility entry point for Claude configurations saved before v0.3.17."""
from pathlib import Path
import sys

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent / "backend"))
    from claude_usage_statusline import main
    raise SystemExit(main())
