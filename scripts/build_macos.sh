#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
BACKEND="$ROOT/backend"
if [[ "$(uname -s)" != Darwin ]]; then
  echo "This app builds on macOS only." >&2
  exit 1
fi
MODE="${1:---release}"
if [[ "$MODE" != --release && "$MODE" != --development ]]; then
  echo "Usage: $0 [--release | --development]" >&2
  exit 1
fi
source "$ROOT/scripts/xcode_env.sh"
PYTHON="${USAGE_PYTHON:-python3}"
APP="${USAGE_DIST_DIR:-$ROOT/dist}/Usage.app"
mkdir -p "$ROOT/.build" "$APP/Contents/MacOS" "$APP/Contents/Resources"
# The Swift compiler and the Clang link driver both need the selected SDK root.
MACOS_SDK="$(xcrun --sdk macosx --show-sdk-path)"
SWIFT_BUILD=(xcrun swift build --package-path macOS --scratch-path "$ROOT/.build/swift"
  --sdk "$MACOS_SDK"
  -Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$MACOS_SDK")
if [[ "$MODE" == --development ]]; then
  SWIFT_BUILD+=(-c debug)
else
  SWIFT_BUILD+=(-c release -Xswiftc -DUSAGE_PACKAGED_RELEASE)
fi
"${SWIFT_BUILD[@]}"
BIN_DIR="$("${SWIFT_BUILD[@]}" --show-bin-path)"
cp "$BIN_DIR/UsageMac" "$APP/Contents/MacOS/UsageMac"
if [[ "$MODE" == --development ]]; then
  rm -f "$APP/Contents/Helpers/UsageUpdate"
  # This runner deliberately keeps the checkout dependency for fast iteration.
  HELPER_SOURCE="$ROOT/.build/development-helper"
  rm -rf "$HELPER_SOURCE"
  "$PYTHON" - "$HELPER_SOURCE/usage-helper" "$BACKEND/native_backend.py" <<'PY'
import pathlib, shlex, sys
path = pathlib.Path(sys.argv[1])
path.parent.mkdir(parents=True, exist_ok=True)
path.write_text('#!/bin/sh\nexec ' + shlex.quote(sys.executable) + ' -B ' + shlex.quote(sys.argv[2]) + ' "$@"\n')
path.chmod(0o755)
PY
else
  mkdir -p "$APP/Contents/Helpers"
  xcrun swiftc -O -target "$(uname -m)-apple-macosx14.4" -sdk "$MACOS_SDK" -DUSAGE_UPDATE_HELPER \
    macOS/Sources/UsageMac/UpdateRelease.swift macOS/Sources/UsageMac/UpdateBundle.swift \
    macOS/Updater/main.swift -o "$APP/Contents/Helpers/UsageUpdate"
  codesign --force --sign - "$APP/Contents/Helpers/UsageUpdate"
  if [[ ! -x .build/python/bin/python ]]; then "$PYTHON" -m venv .build/python; fi
  .build/python/bin/python -m pip install --disable-pip-version-check -r scripts/requirements-build.txt
  export PYINSTALLER_CONFIG_DIR="$ROOT/.build/pyinstaller-cache"
  # Resolve imports from the collector directory, away from legacy launchers.
  (
    cd "$BACKEND"
    "$ROOT/.build/python/bin/python" -m PyInstaller --noconfirm --onedir --name usage-helper \
      --distpath "$ROOT/.build/frozen" --workpath "$ROOT/.build/pyinstaller" \
      --add-data "$BACKEND/activity_reader.py:." --add-data "$BACKEND/local_performance.py:." \
      --add-data "$BACKEND/live_worker.py:." --add-data "$BACKEND/history_worker.py:." \
      --add-data "$BACKEND/hardware_linux.py:." --add-data "$BACKEND/hardware_windows.ps1:." \
      --add-data "$BACKEND/claude_session_usage.py:." --add-data "$BACKEND/codex_session_usage.py:." \
      --specpath "$ROOT/.build" --log-level WARN native_backend.py
  )
  HELPER_SOURCE="$ROOT/.build/frozen/usage-helper"
  # Remove linker debug records containing the build machine's paths before signing.
  xcrun strip -S "$APP/Contents/MacOS/UsageMac"
  .build/python/bin/python - "$HELPER_SOURCE/Licenses" <<'PYTHON'
from importlib.metadata import distribution
from pathlib import Path
import shutil
import sys
import sysconfig

out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)
shutil.copyfile(Path(sysconfig.get_path("stdlib")) / "LICENSE.txt", out / "Python.txt")
pyinstaller = distribution("pyinstaller")
copying = next(f for f in pyinstaller.files if f.name == "COPYING.txt")
shutil.copyfile(pyinstaller.locate_file(copying), out / "PyInstaller.txt")
for license_file in Path("macOS/ThirdParty").glob("*.txt"):
    shutil.copy(license_file, out)
notices = Path(sys.base_prefix) / "Resources/English.lproj/Documentation/_sources/license.rst.txt"
if notices.is_file():
    shutil.copyfile(notices, out / "Python-third-party.txt")
PYTHON
fi
# Replace the entire generated helper in either mode, including old frozen libraries.
rm -rf "$APP/Contents/Resources/helper"
cp -R "$HELPER_SOURCE" "$APP/Contents/Resources/helper"
cp macOS/Info.plist "$APP/Contents/Info.plist"
cp "$BACKEND/model-prices.json" "$APP/Contents/Resources/model-prices.json"
cp macOS/Resources/vehicles.json "$APP/Contents/Resources/vehicles.json"
cp macOS/Resources/report-preview.json "$APP/Contents/Resources/report-preview.json"
cp LICENCE "$APP/Contents/Resources/LICENCE"
xcrun swift scripts/make_icon.swift "$ROOT/.build/Usage.iconset"
iconutil -c icns "$ROOT/.build/Usage.iconset" -o "$APP/Contents/Resources/Usage.icns"
# Ad-hoc sign the assembled bundle. Release notes identify its signing status.
codesign --force --sign - "$APP/Contents/MacOS/UsageMac"
codesign --force --sign - "$APP"
"$PYTHON" -B scripts/check_bundle.py "$APP" --target-only --expect-sdk "$(xcrun --sdk macosx --show-sdk-version)"
echo "Built: $APP ($MODE, $(uname -m))"
