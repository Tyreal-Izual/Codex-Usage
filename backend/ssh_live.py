"""Demand-driven SSH streams. Never wait for a host on the Mac meter's report thread."""
from __future__ import annotations

from collections import Counter, deque
from dataclasses import dataclass, field, replace
from datetime import datetime
from functools import lru_cache
import json
import math
from pathlib import Path
import re
import subprocess
import threading
import time
from types import SimpleNamespace

from activity_reader import Response, fingerprint
from local_performance import Tool, ToolTimeline
from ssh_usage import (POWERSHELL_WORKER, PYTHON_ARGS, host_list, remember_powershell,
                       ssh_command, uses_powershell)

STALE_AFTER = 3
OFFLINE_AFTER = 10
LEASE = 8
MAX_FRAME = 16 * 1024 * 1024


@lru_cache(maxsize=2)
def worker_payload(*, history=False):
    # Send only bundled, standard-library-only modules through stdin. No remote
    # install, filesystem writes, shell interpolation or user configuration.
    code = ["import sys, types"]
    worker = "history_worker" if history else "live_worker"
    for name in ("codex_session_usage", "claude_session_usage", "local_performance", "activity_reader", worker):
        src = Path(__file__).with_name(name + ".py").read_text(encoding="utf-8")
        code.extend([f"m = sys.modules[{name!r}] = types.ModuleType({name!r})",
                     f"exec(compile({src!r}, {name!r}, 'exec'), m.__dict__)"])
    code.append("m.run()")
    return (json.dumps("\n".join(code)) + "\n").encode("ascii")


def require(valid):
    if not valid:
        raise ValueError("Invalid SSH activity record")


def digest(value):
    require(isinstance(value, str) and re.fullmatch("[a-f0-9]{32}", value))
    return value


def counter(value):
    require(type(value) is int and 0 <= value <= 10**12)
    return value


def text(value):
    require(isinstance(value, str) and len(value) <= 128 and value.isprintable())
    return value


def read_names(labels, wanted):
    # Optional display metadata must never invalidate a speed sample.
    if not isinstance(labels, dict):
        return {}
    return {k: v.strip() for k, v in labels.items()
            if k in wanted and isinstance(v, str) and 0 < len(v) <= 96 and v.isprintable() and v.strip()}


def timestamp(value):
    require(type(value) in (int, float) and 0 <= value <= 253402300799 and math.isfinite(value))
    return value


def response(row):
    require(type(row) is list and (len(row) == 12 or len(row) >= 14))
    start, end, inputs, output, model, tier, final, first, cached, reasoning, writes, hour = row[:12]
    effort, recorded = row[12:14] or ("", False)
    timing_end = None
    if isinstance(row[-1], dict):
        require(len(row) >= 15 and row[-1].keys() == {"timingEnd"})
        timing_end = timestamp(row[-1]["timingEnd"])
        require(not timing_end or timing_end >= timestamp(end))
        row = row[:-1]
    aliases = tuple(digest(value) for value in row[14:])
    require(type(recorded) is bool)
    require(type(final) is bool)
    return Response(timestamp(start), timestamp(end), counter(inputs), counter(output),
                    text(model), text(tier), final, timestamp(first),
                    None if cached is None else counter(cached), counter(reasoning),
                    counter(writes), counter(hour), text(effort), recorded, aliases, timing_end)


class ClockSamples:
    """Estimate remote minus Mac time, excluding time spent scanning logs."""
    def __init__(self):
        self.samples = deque(maxlen=8)
        self.offset = 0.

    def observe(self, frame, sent, received):
        stamps = frame.get("clock") if isinstance(frame, dict) else None
        if not isinstance(stamps, list) or len(stamps) != 2:
            return self.offset, None
        start, end = map(timestamp, stamps)
        rtt = received - sent - (end - start)
        offset = (start - sent + end - received) / 2
        if end < start or not -0.001 <= rtt <= 5 or abs(offset) > 86400:
            return self.offset, None
        rtt = max(0., rtt)
        if self.samples and abs(offset - self.offset) > max(1, rtt):
            self.samples.clear()  # Host woke up or adjusted its clock.
        self.samples.append((rtt, offset))
        best = min(self.samples, key=lambda sample: sample[0])[1]
        # Ignore sub-frame jitter so a heartbeat does not invalidate the day.
        if abs(best - self.offset) >= .05:
            self.offset = round(best, 3)
        return self.offset, round(rtt * 1000, 1)


def shifted(value, offset):
    return value - offset if value else value


def shift_response(row, offset):
    return replace(row, start=shifted(row.start, offset), end=shifted(row.end, offset),
                   first=shifted(row.first, offset), timing_end=shifted(row.timing_end, offset))


def realign(session, change):
    """Copy on calibration changes. Do not mutate a snapshot being rendered."""
    result = SimpleNamespace(**vars(session))
    result.epoch = object()
    result.responses = {k: shift_response(r, change) for k, r in session.responses.items()}
    result.tools = ToolTimeline()
    result.tools.calls = {k: replace(t, start=shifted(t.start, change), end=shifted(t.end, change))
                          for k, t in session.tools.calls.items()}
    for key in ("created", "last", "start"):
        setattr(result, key, shifted(getattr(session, key), change))
    return result


def read_session(key, host, data, previous, sources, skew=0.):
    require(type(data) is dict and type(data["reset"]) is bool)
    source = data["source"]
    require(source in ("codex", "claude", "desktop") and
            ("claude" if source == "desktop" else source) in sources)
    require(data["phase"] in ("generating", "tools", "idle"))
    require(all(type(data[f]) is bool for f in ("child", "archived", "compressed")))
    require(isinstance(data["responses"], dict) and isinstance(data["replaced"], list))
    if data["reset"]:
        rows = {}
    else:
        require(previous is not None)
        rows = previous.responses
    replaced = {digest(k) for k in data["replaced"]}
    # File-local removals are valid only for this patch. Legacy replacements
    # remain visible to the cross-file archive reconciler.
    deleted = data.get("deleted", [])
    require(isinstance(deleted, list))
    removed = replaced.union(digest(k) for k in deleted).intersection(rows)
    epoch = object() if data["reset"] or removed or rows.keys() & data["responses"].keys() else previous.epoch
    if data["responses"] or removed:
        rows = rows.copy()
        for k in removed:
            rows.pop(k, None)
        for k, v in data["responses"].items():
            row = response(v)
            rows[digest(k)] = shift_response(row, skew) if skew else row
    tools = ToolTimeline()
    require(type(data["tools"]) is list and len(data["tools"]) <= 64)
    for i, call in enumerate(data["tools"]):
        require(type(call) is list and len(call) == 4)
        start, group, end, failed = call
        require(failed is None or type(failed) is bool)
        tools.calls[i] = Tool(shifted(timestamp(start), skew), counter(group),
                              None if end is None else shifted(timestamp(end), skew), failed)
    # Synthetic paths are only used to rank archive hand-offs. No paths or
    # project names are included in the wire protocol.
    path = Path("archived_sessions" if data["archived"] else "sessions", key)
    return SimpleNamespace(
        key=key, identity=digest(data["identity"]), host=host, project="", source=source, epoch=epoch,
        chatgpt_review=source == "codex" and data.get("chatgpt_review") is True,
        local_runtime=source == "codex" and data.get("local_runtime") is True,
        parent_identity=digest(data["parent"]) if "parent" in data else None,
        path=path.with_suffix(".zst" if data["compressed"] else ".jsonl"),
        created=shifted(timestamp(data["created"]), skew), last=shifted(timestamp(data["last"]), skew),
        start=shifted(timestamp(data["start"]), skew),
        offset=counter(data["offset"]), child=data["child"], phase=data["phase"], model=text(data["model"]),
        effort=text(data["effort"]), tier=text(data["tier"]), request_tier="", tools=tools,
        responses=rows, replaced_legacy=replaced, response_key=digest)


@dataclass(frozen=True)
class Snapshot:
    files: dict = field(default_factory=dict)
    revision: object = field(default_factory=object)
    status: str = "connecting"
    synced: float | None = None
    skipped: int = 0
    clock_offset: float = 0.
    rtt_ms: float | None = None
    missing_sources: tuple = ()

    def current(self, now):
        if self.status != "online" or self.synced is None:
            return self
        age = now - self.synced
        if age < 0 or age >= OFFLINE_AFTER:
            return replace(self, status="offline")
        if age >= STALE_AFTER:
            return replace(self, status="delayed")
        return self

    def apply(self, host, sources, frame, sent, skew=0., rtt=None):
        require(type(frame) is dict and frame["version"] == 1 and type(frame["reset"]) is bool)
        require(type(frame["files"]) is dict and type(frame["removed"]) is list)
        skipped = counter(frame["skipped"])
        missing = frame.get("missingSources", [])
        require(type(missing) is list and all(s in sources for s in missing))
        metadata = dict(status="online", synced=sent, skipped=skipped, clock_offset=skew,
                        rtt_ms=rtt, missing_sources=tuple(missing))
        change = skew - self.clock_offset
        if not frame["reset"] and not frame["files"] and not frame["removed"] and not change:
            return replace(self, **metadata)
        files = {} if frame["reset"] else self.files.copy()
        if change:
            files = {k: realign(session, change) for k, session in files.items()}
        history_changed = frame["reset"] or bool(frame["removed"]) or bool(change)
        for key in frame["removed"]:
            files.pop(digest(key), None)
        for key, data in frame["files"].items():
            previous = files.get(digest(key))
            current = read_session(key, host, data, previous, sources, skew)
            files[key] = current
            # Phase and tool-only updates affect the agent rows but don't
            # require recomputing everyone's daily chart and price breakdown.
            if (previous is None or current.responses is not previous.responses
                    or current.replaced_legacy != previous.replaced_legacy
                    or current.identity != previous.identity or current.child != previous.child
                    or current.source != previous.source or current.created != previous.created):
                history_changed = True
        return Snapshot(files=files, revision=object() if history_changed else self.revision,
                        **metadata)


@dataclass
class NameRequest:
    """Each selection owns its response, including across an off/on cycle."""
    ids: frozenset = frozenset()
    labels: dict = field(default_factory=dict)


class Link:
    """One persistent SSH child per selected host. Only immutable snapshots are shared."""
    def __init__(self, host, sources, previous=None):
        self.host = host
        self.sources = sources
        self.snapshot = replace(previous, status="connecting") if previous else Snapshot()
        self.closed = threading.Event()
        self.poll = threading.Event()
        self.process = None
        self.deadline = 0.
        self.demand = time.monotonic()
        self.board = False
        self.name_request = NameRequest()
        self.powershell = uses_powershell(host)
        self.thread = threading.Thread(target=self.run, daemon=True, name="usage-ssh-live")

    def start(self):
        self.thread.start()

    def request_names(self, wanted):
        current = self.name_request
        if wanted != current.ids:
            retained = {k: v for k, v in current.labels.items() if k in wanted}
            self.name_request = NameRequest(wanted, retained)
            self.poll.set()
        return self.name_request.labels

    def close(self):
        self.closed.set()
        self.poll.set()
        self.interrupt()

    def interrupt(self):
        process = self.process
        if process is not None and process.poll() is None:
            try:
                process.kill()
            except OSError:
                pass

    def collect(self):
        command = POWERSHELL_WORKER if self.powershell else "python3 " + PYTHON_ARGS
        args = ssh_command(self.host)
        args[1:1] = ["-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2"]
        self.deadline = time.monotonic() + 90
        with subprocess.Popen([*args, command], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL) as proc:
            self.process = proc
            first = True
            clock = ClockSamples()
            try:
                if self.closed.is_set():
                    return
                proc.stdin.write(worker_payload())
                while not self.closed.is_set():
                    self.poll.clear()
                    sent = time.time()
                    midnight = datetime.fromtimestamp(sent).replace(hour=0, minute=0, second=0, microsecond=0)
                    request = dict(sources=sorted(self.sources), midnight=midnight.timestamp(),
                                   namespace=fingerprint(self.host))
                    if self.board:
                        request["board"] = True
                    names = self.name_request
                    if names.ids:
                        request["nameIDs"] = sorted(names.ids)
                    proc.stdin.write((json.dumps(request) + "\n").encode("ascii"))
                    proc.stdin.flush()
                    line = proc.stdout.readline(MAX_FRAME + 1)
                    received = time.time()
                    if not line:
                        raise EOFError
                    require(len(line) <= MAX_FRAME and line.endswith(b"\n"))
                    frame = json.loads(line)
                    if first:
                        require(type(frame) is dict and frame.get("reset") is True)
                    skew, rtt = clock.observe(frame, sent, received)
                    self.snapshot = self.snapshot.apply(self.host, self.sources, frame, sent, skew, rtt)
                    # A selection change replaces the request. A late reply can
                    # only update the old object, never the current display.
                    if names.ids:
                        names.labels = read_names(frame.get("threadNames"), names.ids)
                    if first:
                        remember_powershell(self.host, self.powershell)
                    first = False
                    self.deadline = time.monotonic() + OFFLINE_AFTER
                    # The watchdog signals poll on close, including lease expiry.
                    self.poll.wait()
            finally:
                if first and not self.closed.is_set():
                    try:
                        status = proc.wait(timeout=0.25)
                        if status in (1, 2, 127):
                            self.powershell = not self.powershell
                    except subprocess.TimeoutExpired:
                        pass
                self.interrupt()
                self.process = None
                self.deadline = 0

    def run(self):
        delay = 1
        trying_alternate = False
        while not self.closed.is_set():
            previous = self.snapshot.synced
            started_with = self.powershell
            try:
                self.collect()
            except (OSError, EOFError, ValueError, TypeError, KeyError, OverflowError, RecursionError, subprocess.SubprocessError):
                # Neither SSH diagnostics nor remote payloads belong in UI errors.
                if self.closed.is_set():
                    break
                # The Store python3 alias can fail on a perfectly reachable PC.
                # Try the other launcher once before reporting a failed connection.
                if self.powershell != started_with and not trying_alternate:
                    trying_alternate = True
                    continue
                trying_alternate = False
                if self.snapshot.synced != previous:
                    delay = 1
                self.snapshot = replace(self.snapshot, status="offline")
                self.closed.wait(delay)
                delay = min(60, delay * 2)


class LiveHosts:
    def __init__(self):
        self.links = {}
        self.paused = {}
        self.lock = threading.Lock()
        self.watcher = None
        self.closed = False

    def _stop(self, host, *, pause=False):
        link = self.links.pop(host)
        link.close()
        if pause and link.snapshot.synced is not None:
            self.paused[host] = link.sources, link.snapshot

    def _retain(self, hosts, sources):
        for host, link in list(self.links.items()):
            if host not in hosts or link.sources != sources:
                self._stop(host)
        for host, (selection, _) in list(self.paused.items()):
            if host not in hosts or selection != sources:
                del self.paused[host]

    def configure(self, hosts, sources):
        # A dashboard edit must not reconnect unrelated live devices.
        with self.lock:
            self._retain(hosts, sources)

    def offline_hosts(self):
        with self.lock:
            return {host for host, link in self.links.items()
                    if link.snapshot.current(time.time()).status == "offline"}

    def label_agents(self, rows):
        """Use the previous poll's names. Only ask for rows in these private views."""
        by_host = {}
        for row in rows:
            if row.get("host"):
                by_host.setdefault(row["host"], []).append(row)
        with self.lock:
            for host, link in self.links.items():
                # The menu uses a file key, the cockpit uses the agent identity.
                # Request one label per agent even when both views are visible.
                files = link.snapshot.files
                agents = {}
                for row in by_host.get(host, ()):
                    session = files.get(row["id"])
                    identity = session.identity if session else row["id"]
                    agents.setdefault(identity, []).append(row)
                wanted = frozenset(list(agents)[:128])
                names = link.request_names(wanted)
                counts = Counter(names.get(key) for key in agents)
                for key, matches in agents.items():
                    name = names.get(key)
                    for row in matches:
                        if name:
                            row["threadName"] = name
                        if not name or counts[name] > 1:
                            row["threadHint"] = key[:5]

    def sample(self, hosts, sources, *, pause=False, board=False, name_hosts=()):
        wanted = host_list(list(hosts)) if sources else ()
        with self.lock:
            if self.closed:
                return {}
            if pause:
                for host in list(self.links):
                    self._stop(host, pause=True)
                return {}
            self._retain(wanted, sources)
            for host in wanted:
                if host not in self.links:
                    _, previous = self.paused.pop(host, (None, None))
                    self.links[host] = Link(host, frozenset(sources), previous)
                    self.links[host].start()
                link = self.links[host]
                link.board = board
                # Reporting can keep a link alive after the display drops it.
                # Remove its prior selection before waking the worker.
                if host not in name_hosts:
                    link.request_names(frozenset())
                link.demand = time.monotonic()
                link.poll.set()
            if self.links and self.watcher is None:
                self.watcher = threading.Thread(target=self.watch, daemon=True, name="usage-ssh-watchdog")
                self.watcher.start()
            now = time.time()
            return {host: self.links[host].snapshot.current(now) for host in wanted}

    def watch(self):
        # A stopped UI stops renewing the lease even if the SSH pipe is wedged.
        while True:
            time.sleep(0.5)
            with self.lock:
                now = time.monotonic()
                for host, link in list(self.links.items()):
                    if now - link.demand >= LEASE:
                        self._stop(host, pause=True)
                    elif link.deadline and now >= link.deadline:
                        link.interrupt()
                if not self.links:
                    self.watcher = None
                    return

    def close(self):
        with self.lock:
            self.closed = True
            self.paused.clear()
            links, self.links = self.links, {}
        for link in links.values():
            link.close()
        for link in links.values():
            link.thread.join(timeout=0.5)
