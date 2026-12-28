#!/usr/bin/env python3
"""Exercise install.sh with a signed Mac build and offline release fixtures."""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
ASSET = "Usage-macOS-arm64.zip"

# Substitute the network, GUI, process and hardware boundaries in this test
# process only. The production installer has no mirror or test hooks.
STUBS = r"""
curl() {
    while [ "$1" != -o ]; do shift; done
    file=$2
    url=$3
    printf '%s\n' "$url" >> "$TEST_DIR/requests"
    case "$url" in
        https://github.com/Tyreal-Izual/MultiAgent-Usage/releases/*) ;;
        *) return 23 ;;
    esac
    if [ "$SCENARIO" = offline ]; then return 6; fi
    cp "$TEST_DIR/${url##*/}" "$file"
}
open() { printf '%s\n' "$1" > "$TEST_DIR/opened"; }
uname() { if [ "$1" = -s ]; then echo Darwin; else echo "$ARCH"; fi; }
sw_vers() { echo "$OS_VERSION"; }
sysctl() { echo "$ARM"; }
lsof() { [ "$SCENARIO" = running ]; }
mv() {
    case "$1" in
        */unpacked/Usage.app)
            if [ "$SCENARIO" = interrupt ]; then return 1; fi
            if [ "$SCENARIO" = corrupt ]; then
                /bin/mv "$@"
                printf 'broken' > "$2/Contents/MacOS/UsageMac"
                return 0
            fi ;;
    esac
    /bin/mv "$@"
}
"""


def check(app):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    tag = "v" + info["CFBundleShortVersionString"]
    script = (ROOT / "install.sh").read_text()
    assert script.count("dir=/Applications") == 1
    script = script.replace("dir=/Applications", 'dir="$TEST_DIR/shared"')
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder).resolve()
        archive = root / ASSET
        checksum = root / (ASSET + ".sha256")
        subprocess.run(["ditto", "-c", "-k", "--keepParent", "--norsrc", "--noextattr",
                        "--noacl", str(app), str(archive)], check=True)
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        correct = f"{digest}  {ASSET}\n"
        checksum.write_text(correct)
        opened = root / "opened"
        requests = root / "requests"
        shared = root / "shared"
        user = root / "Applications"
        custom = root / "Custom 安装"

        def run(*args, fails=False, scenario="", arch="arm64", arm="1", os_version="14.4", lang="C"):
            opened.unlink(missing_ok=True)
            requests.write_text("")
            env = dict(os.environ, TEST_DIR=str(root), HOME=str(root), LC_ALL=lang,
                       ARCH=arch, ARM=arm, OS_VERSION=os_version, SCENARIO=scenario)
            result = subprocess.run(["/bin/sh", "-s", "--", *map(str, args)], input=STUBS + script,
                                    env=env, text=True, capture_output=True, timeout=60)
            assert (result.returncode != 0) == fails, (args, result.stdout, result.stderr)
            assert not list(root.rglob(".usage-install*")), "Installer left staging files"
            if fails or "--no-launch" in args:
                assert not opened.exists()
            return result.stdout

        run("--version", "../invalid", fails=True)
        run("--dir", "relative", fails=True)
        run("--version", fails=True)
        run(os_version="14.3.1", fails=True)
        run(arch="x86_64", arm="0", fails=True)
        assert not requests.read_text()
        run(scenario="offline", fails=True)
        assert not (user / "Usage.app").exists()
        # No shared Applications folder, then a previously installed user copy.
        run(arch="x86_64", arm="1")
        target = user / "Usage.app"
        assert opened.read_text().strip() == str(target) and target.is_dir()
        assert len(requests.read_text().splitlines()) == 2 and "/latest/download/" in requests.read_text()
        shared.mkdir()
        before = target.stat().st_ino
        assert "已就绪" in run("--version", tag, "--no-launch", lang="zh_CN.UTF-8")
        assert target.stat().st_ino == before and not (shared / "Usage.app").exists()
        assert f"/download/{tag}/" in requests.read_text()
        run("--dir", custom, "--no-launch")
        assert (custom / "Usage.app").is_dir()

        other = shared / "Usage.app"
        other.symlink_to(target)
        run(fails=True)
        assert other.is_symlink() and not requests.read_text()
        other.unlink()
        other.mkdir()
        run(fails=True)
        assert other.is_dir() and not requests.read_text()
        other.rmdir()

        checksum.write_text(f"{'0' * 64}  {ASSET}\n")
        run(fails=True)
        assert target.stat().st_ino == before
        checksum.write_text(correct)
        run("--version", "v0.0.0", fails=True)
        # Simulate an older copy and a failure between the two renames.
        executable = target / "Contents/MacOS/UsageMac"
        executable.write_bytes(b"old test build")
        for scenario in ("running", "interrupt", "corrupt"):
            run(fails=True, scenario=scenario)
            assert executable.read_bytes() == b"old test build"
        run()
        assert opened.read_text().strip() == str(target)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(target)], check=True)
        print("Installer checks passed: platforms, paths, launch, updates, checksum, conflicts and rollback.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    check(parser.parse_args().app.resolve())
