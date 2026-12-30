"""Build a development copy of the Windows console helper and check its pipes."""
from pathlib import Path
import subprocess
import sys

from check_desktop_bridge import check


ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / ".build/windows"
# SSH workers are transmitted as source. Importing their bytecode is insufficient.
DATA = ("model-prices.json", "activity_reader.py", "local_performance.py", "live_worker.py",
        "history_worker.py", "hardware_linux.py", "hardware_windows.ps1",
        "claude_session_usage.py", "codex_session_usage.py")


def main():
    if sys.platform != "win32":
        raise SystemExit("Build usage-helper.exe on Windows.")
    OUTPUT.mkdir(parents=True, exist_ok=True)
    args = [sys.executable, "-m", "PyInstaller", "--noconfirm", "--onedir", "--console",
            "--name", "usage-helper", "--distpath", str(OUTPUT), "--workpath", str(OUTPUT / "work"),
            "--specpath", str(OUTPUT), "--log-level", "WARN"]
    for name in DATA:
        args.extend(["--add-data", f"{ROOT / 'backend' / name}:."])
    subprocess.run([*args, "native_backend.py"], cwd=ROOT / "backend", check=True)
    helper = OUTPUT / "usage-helper/usage-helper.exe"
    check(helper)
    print(f"Desktop bridge v1 OK: {helper}")


if __name__ == "__main__":
    main()
