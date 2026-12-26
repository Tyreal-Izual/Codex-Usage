"""Incremental read-only SSH transport and per-host metadata snapshots."""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import hashlib
import json
from pathlib import Path
import re
import subprocess
import time

from usage_common import atomic_write_json
from usage_sources import SourceCache

TARGET = re.compile(r"(?:[A-Za-z0-9_][A-Za-z0-9_.-]*@)?[A-Za-z0-9][A-Za-z0-9_.-]*")
CACHE_SECONDS = 60

# A short, fixed bootstrap works in POSIX shells and PowerShell. Keep the multiline
# source out of the shell command and the file signatures in a separate JSON value.
PYTHON_ARGS = '-IB -c "import json,sys;exec(json.loads(sys.stdin.readline()))"'
POWERSHELL_WORKER = (
    r"$python = Get-Command python3.exe,python.exe -All -CommandType Application -ErrorAction SilentlyContinue "
    r"| Where-Object { $_.Source -notlike '*\WindowsApps\*' } | Select-Object -First 1 -ExpandProperty Source; "
    r'if (!$python) { $python = @("$HOME\anaconda3\python.exe","$HOME\miniconda3\python.exe") '
    r"| Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1 }; "
    r"if (!$python) { exit 127 }; "
    f"& $python {PYTHON_ARGS}; exit $LASTEXITCODE"
)
_powershell_hosts: set[str] = set()


def host_list(values: object) -> tuple[str, ...]:
    if not isinstance(values, list) or any(
        not isinstance(host, str) or len(host) > 255 or not TARGET.fullmatch(host)
        for host in values
    ):
        raise ValueError("Enter an SSH alias, hostname, or user@host.")
    return tuple(dict.fromkeys(values))


def checked_files(files, previous, validate):
    """Accept only the metadata schema, including when reloading a disk snapshot."""
    if not isinstance(files, dict):
        raise ValueError("Invalid session inventory")
    result = {}
    for key, row in files.items():
        if not re.fullmatch("[0-9a-f]{64}", key):
            raise ValueError("Invalid file identity")
        if row is None and key in previous:
            result[key] = previous[key]
            continue
        signature = row.get("signature") if isinstance(row, dict) else None
        if not isinstance(signature, list) or len(signature) != 4 or any(type(n) is not int for n in signature):
            raise ValueError("Invalid file signature")
        if not validate(row):
            raise ValueError("Invalid session metadata")
        result[key] = row
    return result


def uses_powershell(host):
    return host in _powershell_hosts


def remember_powershell(host, enabled):
    if enabled:
        _powershell_hosts.add(host)
    else:
        _powershell_hosts.discard(host)


def ssh_command(host):
    host_list([host])
    return ["ssh", "-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
           "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no", "-o", "ForwardX11=no",
           "-o", "ConnectTimeout=6", "--", host]


def fetch_files(host, previous, worker_path, validate, missing):
    worker = worker_path.read_text(encoding="utf-8")
    known = {key: row["signature"] for key, row in previous.items()}
    payload = (json.dumps(worker) + "\n" + json.dumps(known)).encode("ascii")
    body = run_worker(host, payload, missing)
    return checked_files(json.loads(body), previous, validate)


def run_worker(host, payload, missing):
    ssh = ssh_command(host)

    def run(command, stdin=payload):
        return subprocess.run([*ssh, command], input=stdin, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, timeout=90)

    use_powershell = uses_powershell(host)
    reply = run(POWERSHELL_WORKER if use_powershell else "python3 " + PYTHON_ARGS)
    # The Microsoft Store placeholder exits with 1. Only probe on launch failure.
    if not use_powershell and reply.returncode == 1:
        probe = run("echo $env:OS", b"")
        if probe.returncode == 0 and probe.stdout.strip() == b"Windows_NT":
            reply = run(POWERSHELL_WORKER)
            if reply.returncode in (0, 3, 4):  # The worker ran, even if its logs were unavailable.
                remember_powershell(host, True)
    elif use_powershell and reply.returncode in (1, 2, 127):
        remember_powershell(host, False)
    if reply.returncode:
        raise ValueError({3: missing, 4: "Cannot read session metadata",
                          127: "Python 3 unavailable", 255: "SSH connection failed"}.get(
                              reply.returncode, "Remote collector failed"))
    return reply.stdout


def remote_snapshot(host, directory, worker_path, validate, missing):
    key = hashlib.sha256(host.encode()).hexdigest()
    path = directory / (key + ".json")
    files, synced_at = {}, None
    try:
        stored = json.loads(path.read_bytes())
        if stored["version"] == 1 and type(stored["synced_at"]) is int:
            files = checked_files(stored["files"], {}, validate)
            synced_at = stored["synced_at"]
    except (OSError, KeyError, ValueError, TypeError):
        pass
    try:
        current = fetch_files(host, files, worker_path, validate, missing)
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        # No remote stderr or transcript fragments in diagnostics or exports.
        message = str(error) if type(error) is ValueError else "SSH collection failed or timed out"
        return files, {"host": host, "synced_at": synced_at, "error": message}
    synced_at = int(time.time())
    status = {"host": host, "synced_at": synced_at}
    try:
        atomic_write_json(path, {"version": 1, "synced_at": synced_at, "files": current})
    except OSError:
        status["error"] = "Could not save the offline snapshot"
    return current, status


class SSHUsageSnapshots:
    def __init__(self, directory, worker_name, validate, missing_directory):
        self.directory = directory
        self.worker_path = Path(__file__).with_name(worker_name)
        self.validate = validate
        self.missing = missing_directory
        self.cache = SourceCache(shared_snapshots=True)

    def read(self, host, force):
        return self.cache.get((host,), lambda: remote_snapshot(
            host, self.directory, self.worker_path, self.validate, self.missing), CACHE_SECONDS, force=force)

    @contextmanager
    def read_hosts(self, hosts, force):
        hosts = host_list(list(hosts))
        with ThreadPoolExecutor(max_workers=4) as pool:
            yield [(host, pool.submit(self.read, host, force)) for host in hosts]
