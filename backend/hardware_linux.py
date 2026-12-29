"""Read-only Linux collector adapted from Lab Machine Monitor (60f73fc)."""

import csv
import json
import math
import os
import re
import select
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path


def cpu_model():
    try:
        with Path("/proc/cpuinfo").open(encoding="utf-8", errors="replace") as cpuinfo:
            for line in cpuinfo:
                key, _, value = line.partition(":")
                if key.strip() == "model name" and value.strip():
                    return value.strip()
    except OSError:
        pass
    return None


def sensor_inputs(hwmon, driver, prefix, label_pattern):
    """Yield labelled channels even when a sensor no longer returns a reading."""
    for chip in hwmon.glob("hwmon*"):
        try:
            if (chip / "name").read_text().strip() != driver:
                continue
        except (OSError, UnicodeError):
            continue
        for label in chip.glob(prefix + "[0-9]*_label"):
            try:
                if not re.search(label_pattern, label.read_text().strip()):
                    continue
            except (OSError, UnicodeError):
                continue
            channel = label.name.split("_")[0]
            try:
                value = int((chip / (channel + "_input")).read_text())
            except (OSError, ValueError):
                value = None
            yield channel, value


def cpu_package_temp_c(hwmon=Path("/sys/class/hwmon")):
    readings = sensor_inputs(hwmon, "coretemp", "temp", r"^Package id [0-9]+$")
    return max((value / 1000 for _, value in readings if value is not None), default=None)


def chassis_fans_rpm(hwmon=Path("/sys/class/hwmon")):
    # On the Precision 3660, dell_smm mirrors these channels without labels.
    readings = sensor_inputs(hwmon, "dell_ddv", "fan", r"(?i)chassis")
    return {name: rpm if rpm is not None and rpm >= 0 else None for name, rpm in readings}


def cpu_ticks():
    with Path("/proc/stat").open() as stats:
        fields = stats.readline().split()
    # Linux already includes guest time in the user and nice counters.
    values = [int(field) for field in fields[1:9]]
    return sum(values), values[3] + values[4]


def power_mode():
    """Prefer the desktop's active profile. A CPU governor is a different setting."""
    try:
        result = subprocess.run(["powerprofilesctl", "get"], stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, timeout=0.4, check=True)
        profile = result.stdout.strip()
        if profile:
            return profile, "powerprofilesctl"
    except (OSError, UnicodeError, subprocess.SubprocessError):
        pass
    try:
        profile = Path("/sys/firmware/acpi/platform_profile").read_text().strip()
        if profile:
            return profile, "platform_profile"
    except (OSError, UnicodeError):
        pass
    return None, None


def cpu_list(path):
    """Read a kernel CPU list such as 0-3,8,10-11."""
    cpus = set()
    try:
        for item in path.read_text().strip().split(","):
            first, sep, last = item.partition("-")
            start = int(first)
            end = int(last) if sep else start
            if not 0 <= start <= end:
                return set()
            cpus.update(range(start, end + 1))
    except (OSError, ValueError):
        return set()
    return cpus


def core_frequencies_mhz(sysfs=Path("/sys")):
    """Average the online threads of each core, then give each physical core equal weight."""
    root = sysfs / "devices/system/cpu"
    events = sysfs / "bus/event_source/devices"
    online = cpu_list(root / "online")
    performance = online & cpu_list(events / "cpu_core/cpus")
    efficient = online & cpu_list(events / "cpu_atom/cpus")
    if performance & efficient:
        return None, None

    def average(cpus):
        cores = {}
        for cpu in sorted(cpus):
            path = root / f"cpu{cpu}"
            try:
                siblings = (path / "topology/thread_siblings_list").read_text().strip()
                khz = int((path / "cpufreq/scaling_cur_freq").read_text())
            except (OSError, ValueError):
                continue
            if siblings and khz > 0:
                cores.setdefault(siblings, []).append(khz)
        if not cores:
            return None
        total = sum(sum(values) / len(values) for values in cores.values())
        return round(total / len(cores) / 1000, 1)

    return average(performance), average(efficient)


def optional_lines(path, warnings):
    try:
        return Path(path).read_text().splitlines()
    except (OSError, UnicodeError) as exc:
        warnings.append(f"{path}: {exc}")
        return []


def network_bytes(warnings):
    counters = {}
    for line in optional_lines("/proc/net/dev", warnings)[2:]:
        name, _, fields = line.rpartition(":")
        name = name.strip()
        if name and (Path("/sys/class/net") / name / "device").exists():
            values = fields.split()
            try:
                counters[name] = (int(values[0]), int(values[8]))
            except (ValueError, IndexError):
                warnings.append(f"Invalid network counters for {name}")
    return counters


def sampled_usage(warnings):
    total0, idle0 = cpu_ticks()
    net0 = network_bytes(warnings)
    start = time.monotonic()
    time.sleep(0.5)
    total1, idle1 = cpu_ticks()
    net1 = network_bytes(warnings) if net0 else {}
    elapsed = time.monotonic() - start
    ticks = total1 - total0
    cpu = None
    if ticks > 0:
        cpu = round(100 * (1 - min(ticks, max(0, idle1 - idle0)) / ticks), 1)
    network = {}
    for name in sorted(net0.keys() & net1.keys()):
        rx, tx = (new - old for new, old in zip(net1[name], net0[name]))
        if min(rx, tx) >= 0:
            network[name] = {"rx_Bps": round(rx / elapsed), "tx_Bps": round(tx / elapsed)}
    return cpu, network


def memory_usage():
    fields = {}
    for line in Path("/proc/meminfo").read_text().splitlines():
        name, value = line.split(":", 1)
        if name in {"MemTotal", "MemAvailable", "SwapTotal", "SwapFree"}:
            fields[name] = int(value.split()[0]) * 1024
    return {
        "used_bytes": fields["MemTotal"] - fields["MemAvailable"],
        "total_bytes": fields["MemTotal"],
        "swap_used_bytes": fields["SwapTotal"] - fields["SwapFree"],
        "swap_total_bytes": fields["SwapTotal"],
    }


def disk_usage(warnings):
    mounts = {}
    for line in optional_lines("/proc/self/mountinfo", warnings):
        mount, _, filesystem = line.partition(" - ")
        info = mount.split()
        fields = filesystem.split()
        if len(info) < 5 or len(fields) < 2:
            warnings.append("Invalid mountinfo entry")
            continue
        mountpoint = re.sub(r"\\([0-7]{3})", lambda m: chr(int(m[1], 8)), info[4])
        source = fields[1]
        if mountpoint != "/" and (not source.startswith("/dev/") or source.startswith("/dev/loop")):
            continue
        # A bind mount can expose the same filesystem at multiple paths.
        device = info[2]
        rank = (mountpoint != "/", info[3] != "/", len(mountpoint), mountpoint)
        if device not in mounts or rank < mounts[device]:
            mounts[device] = rank

    result = []
    for mountpoint in sorted(rank[-1] for rank in mounts.values()):
        try:
            stat = os.statvfs(mountpoint)
        except OSError as exc:
            warnings.append(f"{mountpoint}: {exc}")
            continue
        used = (stat.f_blocks - stat.f_bfree) * stat.f_frsize
        available = stat.f_bavail * stat.f_frsize
        capacity = used + available
        result.append({
            "mount": mountpoint,
            "total_bytes": stat.f_blocks * stat.f_frsize,
            "used_bytes": used,
            "available_bytes": available,
            # Round up like df, excluding blocks reserved for privileged users.
            "used_pct": (100 * used + capacity - 1) // capacity if capacity else None,
        })
    return result


# Keep query order and JSON names together. Index, name and P-state are text.
GPU_NUMBERS = {
    "utilization.gpu": "util_pct",
    "memory.used": "memory_used_MiB",
    "memory.total": "memory_total_MiB",
    "temperature.gpu": "temp_C",
    "power.draw": "power_W",
    "power.limit": "power_limit_W",
    "clocks.current.sm": "sm_clock_MHz",
    "fan.speed": "fan_target_pct",
}
GPU_FIELDS = ("index", "name", *GPU_NUMBERS, "pstate")


def gpu_command(fields, pci=None):
    command = ["nvidia-smi"]
    if pci is not None:
        command.extend(["-i", pci])
    return command + ["--query-gpu=" + ",".join(fields), "--format=csv,noheader,nounits"]


def parse_gpu_rows(output, fields):
    """Preserve good devices if the driver also prints a diagnostic line."""
    rows = []
    malformed = False
    try:
        for row in csv.reader(output.splitlines(), skipinitialspace=True, strict=True):
            if len(row) == len(fields):
                rows.append(dict(zip(fields, row)))
            else:
                malformed = True
    except csv.Error:
        malformed = True
    return rows, malformed or not rows


def gpu_usage(warnings):
    try:
        proc = subprocess.run(
            gpu_command(GPU_FIELDS), env=dict(os.environ, LC_ALL="C"),
            capture_output=True, text=True, errors="replace", check=True, timeout=4,
        )
    except FileNotFoundError:
        warnings.append("nvidia-smi unavailable")
        return []
    except OSError as exc:
        warnings.append(f"Cannot run nvidia-smi: {exc}")
        return []
    except subprocess.TimeoutExpired:
        warnings.append("nvidia-smi timed out")
        return []
    except subprocess.CalledProcessError as exc:
        warnings.append((exc.stderr or exc.stdout or str(exc)).strip())
        return []

    return parse_gpus(proc.stdout, warnings)


def parse_gpus(output, warnings):
    """Normalize nvidia-smi CSV from either operating system."""
    rows, malformed = parse_gpu_rows(output, GPU_FIELDS)
    if malformed:
        warnings.append("Unexpected nvidia-smi output")
    result = []
    for row in rows:
        state = row["pstate"].strip()
        gpu = {"index": row["index"], "name": row["name"],
               "pstate": state if re.fullmatch(r"P[0-9]+", state) else None}
        for field, key in GPU_NUMBERS.items():
            try:
                reading = float(row[field])
                gpu[key] = reading if math.isfinite(reading) else None
            except ValueError:
                gpu[key] = None  # A driver may report N/A for an individual field.
        result.append(gpu)
    return result


def snapshot():
    warnings = []
    network_warnings = []
    # Keep the CPU/network sampling window independent of driver latency.
    with ThreadPoolExecutor(max_workers=1) as pool:
        usage = pool.submit(sampled_usage, network_warnings)
        gpus = gpu_usage(warnings)
        disks = disk_usage(warnings)
        mode, mode_source = power_mode()
        cpu, network = usage.result()
    p_mhz, e_mhz = core_frequencies_mhz()
    return {
        "cpu_model": cpu_model(),
        "cpu_pct": cpu,
        "p_core_avg_MHz": p_mhz,
        "e_core_avg_MHz": e_mhz,
        "power_mode": mode,
        "power_mode_source": mode_source,
        "cpu_package_temp_C": cpu_package_temp_c(),
        "logical_cpus": os.cpu_count(),
        "load_avg": os.getloadavg(),
        "memory": memory_usage(),
        "chassis_fans_rpm": chassis_fans_rpm(),
        "network": network,
        "disks": disks,
        "gpus": gpus,
        "warnings": warnings + network_warnings,
        "sampled_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
    }


def stream(interval):
    # The client keeps stdin open and sends a byte every five seconds.
    # A lost network path must not leave a collector running indefinitely.
    lease = time.monotonic() + 15
    while time.monotonic() < lease:
        due = time.monotonic() + interval
        sample = snapshot()
        print(json.dumps(sample, allow_nan=False, separators=(",", ":")), flush=True)
        while True:
            delay = max(0, min(due, lease) - time.monotonic())
            if not select.select([sys.stdin], [], [], delay)[0]:
                break
            if not os.read(0, 64):
                return
            lease = time.monotonic() + 15


if __name__ == "__main__":
    if len(sys.argv) == 1:
        print(json.dumps(snapshot(), allow_nan=False))
    else:
        try:
            stream(float(sys.argv[1]))
        except BrokenPipeError:
            pass
