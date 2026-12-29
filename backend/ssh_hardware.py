"""On-demand SSH hardware streams for Overview. No transcript or reporting state."""
from __future__ import annotations

from functools import lru_cache
import json
import math
import os
from pathlib import Path
import re
import select
import signal
import subprocess
import sys
import threading
import time

import hardware_linux
from ssh_usage import host_list, ssh_command

LEASE = 8
TIMEOUT = 12
MAX_FRAME = 1024 * 1024


@lru_cache(maxsize=2)
def payload(platform):
    """Only bundled scripts and fixed commands are sent. No local host file."""
    if platform == "windows":
        script = Path(__file__).with_name("hardware_windows.ps1").read_text(encoding="utf-8")
        script = script.replace("__GPU_FIELDS__", ",".join(hardware_linux.GPU_FIELDS))
        script = script.replace("__INTERVAL_MS__", "1000").rstrip() + "\n"
        command = (
            '$reader=[IO.StreamReader]::new([Console]::OpenStandardInput()); '
            f'& ([scriptblock]::Create((1..{len(script.splitlines())} | '
            'ForEach-Object {$line=$reader.ReadLineAsync(); if(-not $line.Wait(8000)){exit 2};'
            '$line.Result}) -join [Environment]::NewLine))'
        )
        return command, script.encode("utf-8")
    if platform != "linux":
        raise ValueError("Unsupported hardware platform")
    source = Path(__file__).with_name("hardware_linux.py").read_bytes()
    command = ("exec python3 -IBu -c 'import sys,signal;signal.alarm(10);"
               f"source=sys.stdin.buffer.read({len(source)});signal.alarm(0);exec(source)' 1")
    return command, source


def number(value, limit=1e16):
    if type(value) in (int, float) and 0 <= value <= limit and math.isfinite(value):
        return value
    return None


def label(value):
    return "".join(c for c in value[:96] if c.isprintable()).strip() if isinstance(value, str) else ""


def decode(platform, line):
    """Whitelist the readings used by the native view. Drop raw remote errors."""
    data = json.loads(line.decode("utf-8-sig"))
    if not isinstance(data, dict) or not isinstance(data.get("memory"), dict):
        raise ValueError("Invalid hardware frame")
    ram = data["memory"]
    total, used = number(ram.get("total_bytes")), number(ram.get("used_bytes"))
    if not total or used is None or used > total:
        raise ValueError("Invalid memory counters")
    if platform == "windows":
        if data.get("platform") != "Windows" or not isinstance(data.get("gpu_csv"), str):
            raise ValueError("Expected Windows counters")
        gpus = hardware_linux.parse_gpus(data["gpu_csv"], [])
    else:
        gpus = data.get("gpus")
    disks, fans, network = data.get("disks"), data.get("chassis_fans_rpm", {}), data.get("network")
    if not isinstance(gpus, list) or not isinstance(disks, list) or not isinstance(network, dict) or not isinstance(fans, dict):
        raise ValueError("Invalid device lists")
    cards = []
    for gpu in gpus[:32]:
        if not isinstance(gpu, dict):
            raise ValueError("Invalid GPU")
        card = {key: number(gpu.get(key)) for key in hardware_linux.GPU_NUMBERS.values()}
        card.update(name=label(gpu.get("name")), pstate=label(gpu.get("pstate")),
                    util_pct=number(gpu.get("util_pct"), 100))
        cards.append(card)
    volumes = [dict(mount=label(d.get("mount")), used_pct=number(d.get("used_pct"), 100),
                    available_bytes=number(d.get("available_bytes"))) for d in disks[:32] if isinstance(d, dict)]
    rates = [v for v in network.values() if isinstance(v, dict)]
    def rate(key):
        readings = [number(v.get(key)) for v in rates]
        return sum(n for n in readings if n is not None) if any(n is not None for n in readings) else None

    return dict(cpu=number(data.get("cpu_pct"), 100), model=label(data.get("cpu_model")),
                cores=number(data.get("logical_cpus"), 65536),
                temp=number(data.get("cpu_temp_C" if platform == "windows" else "cpu_package_temp_C"), 150),
                pMHz=number(data.get("p_core_avg_MHz")), eMHz=number(data.get("e_core_avg_MHz")),
                cpuWatts=number(data.get("cpu_package_power_W")), mode=label(data.get("power_mode")),
                used=used, total=total, gpus=cards, disks=volumes, rx=rate("rx_Bps"), tx=rate("tx_Bps"),
                fans={k: number(v, 30000) for k, v in list(fans.items())[:32] if re.fullmatch(r"fan\d{1,4}", k)})


def command_for(host, platform):
    command, _ = payload(platform)
    args = ssh_command(host)
    args[1:1] = ["-o", "ControlPath=none", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2"]
    return [*args, command]


def guard_windows(parent, host):
    """Own just this SSH child. A Windows SSH shell may ignore stdin EOF."""
    stopping = False

    def stop(*_):
        nonlocal stopping
        stopping = True

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGHUP, stop)
    if stopping or os.getppid() != parent:
        return
    with subprocess.Popen(command_for(host, "windows")) as child:
        try:
            while not stopping and os.getppid() == parent and child.poll() is None:
                time.sleep(0.1)
        finally:
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=0.5)
                except subprocess.TimeoutExpired:
                    child.kill()


class HardwareLink:
    """Independent of log polling: a slow sensor or driver cannot stall tok/s."""
    def __init__(self, host, platform):
        self.host, self.platform = host, platform
        self.stop = threading.Event()
        self.expires = time.monotonic() + LEASE
        self.latest = ("connecting", 0., {})
        self.thread = threading.Thread(target=self.run, daemon=True, name="usage-hardware")

    def active(self):
        return not self.stop.is_set() and time.monotonic() < self.expires

    def read(self, now):
        state, stamp, values = self.latest
        if state == "offline":
            return dict(state=state, retry=max(0, math.ceil(stamp - now)), **values)
        if state == "online" and now - stamp >= 3:
            return dict(state="delayed")
        return dict(state=state, **values)

    def run(self):
        delay = 1
        while self.active():
            try:
                for sample in self.stream():
                    self.latest = ("online", time.monotonic(), sample)
                    delay = 1
            except (OSError, ValueError, TypeError, RecursionError, OverflowError, subprocess.SubprocessError) as exc:
                reason = "timeout" if isinstance(exc, TimeoutError) else "invalid" if isinstance(exc, ValueError) else "connection"
                deadline = time.monotonic() + delay
                self.latest = ("offline", deadline, {"reason": reason})
                while self.active() and time.monotonic() < deadline:
                    self.stop.wait(0.2)
                self.latest = ("connecting", 0., {})
                delay = min(30, delay * 2)

    def stream(self):
        _, source = payload(self.platform)
        if self.platform == "windows":
            # Use the same packaged helper as a local guard, never a system Python.
            args = [sys.executable]
            if not getattr(sys, "frozen", False):
                args.extend(["-B", str(Path(__file__).with_name("native_backend.py"))])
            args.extend(["--guard-hardware", str(os.getpid()), self.host])
        else:
            args = command_for(self.host, self.platform)
        with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, start_new_session=True) as proc:
            try:
                os.set_blocking(proc.stdin.fileno(), False)
                pending = memoryview(source)
                buffer = bytearray()
                deadline = time.monotonic() + TIMEOUT
                heartbeat = time.monotonic() + 5
                while self.active():
                    now = time.monotonic()
                    if now >= deadline:
                        raise TimeoutError
                    if self.platform == "linux" and now >= heartbeat and not pending:
                        pending = memoryview(b".")
                        heartbeat = now + 5
                    ready, writable, _ = select.select([proc.stdout], [proc.stdin] if pending else [], [], 0.2)
                    if writable:
                        pending = pending[os.write(proc.stdin.fileno(), pending):]
                    if ready:
                        chunk = os.read(proc.stdout.fileno(), 65536)
                        if not chunk:
                            raise ConnectionError
                        buffer.extend(chunk)
                        if len(buffer) > MAX_FRAME:
                            raise ValueError("Oversized frame")
                        while b"\n" in buffer:
                            line, _, buffer = buffer.partition(b"\n")
                            if line.strip():
                                yield decode(self.platform, line)
                                deadline = time.monotonic() + TIMEOUT
            finally:
                if proc.poll() is None:
                    proc.terminate()
                    try:
                        proc.wait(timeout=1)
                    except subprocess.TimeoutExpired:
                        proc.kill()


class HardwareHosts:
    """The backend lock serializes configuration, leases and shutdown."""
    def __init__(self):
        self.links = {}

    def retain(self, hosts):
        for host in list(self.links):
            if host not in hosts:
                self.links.pop(host).stop.set()

    def sample(self, targets, configured):
        if not isinstance(targets, dict) or len(targets) > 16:
            raise ValueError("Select up to 16 hardware hosts")
        hosts = host_list(list(targets))
        if any(h not in configured or targets[h] not in ("linux", "windows") for h in hosts):
            raise ValueError("Unknown SSH host or hardware platform")
        self.retain(hosts)
        now = time.monotonic()
        for host, platform in targets.items():
            link = self.links.get(host)
            if link is None or link.platform != platform or not link.active() or not link.thread.is_alive():
                if link:
                    link.stop.set()
                link = self.links[host] = HardwareLink(host, platform)
                link.thread.start()
            link.expires = now + LEASE
        return {h: self.links[h].read(now) for h in hosts}

    def close(self):
        links = list(self.links.values())
        self.retain(())
        deadline = time.monotonic() + 1.6
        for link in links:
            link.thread.join(max(0, deadline - time.monotonic()))
