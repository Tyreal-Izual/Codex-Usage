"""Local-only, on-demand activity for the Mac menu and floating meter.

The dashboard's historical and SSH reports intentionally keep their existing
accounting rules. This reader uses completed requests and their local end dates.
"""
from __future__ import annotations

from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime
import hashlib
import json
import math
import stat as filemode
from pathlib import Path
import time

from codex_session_usage import event_time
from local_performance import ToolTimeline, performance
from local_prices import BUNDLED, CostParts, api_cost_parts, price_mode

try:
    from compression import zstd
except ImportError:  # Development helpers running Python < 3.14.
    zstd = None

READ_ERRORS = (OSError, EOFError) + ((zstd.ZstdError,) if zstd else ())
CLAUDE_LOCAL_PREFIXES = ("<local-command-caveat>", "<command-name>", "<local-command-stdout>")


def obj(value):
    return value if isinstance(value, dict) else {}


def count(value):
    return min(int(value), 10**12) if type(value) in (int, float) and 0 <= value <= 10**12 else 0


def label(value):
    return value.strip()[:128].encode(errors="replace").decode() if isinstance(value, str) else ""


def identifier(value):
    # Display truncation must not merge two long response IDs with a common prefix.
    return value.strip() if isinstance(value, str) else ""


@dataclass(slots=True)
class Response:
    start: float
    end: float
    inputs: int
    output: int
    model: str
    cost: CostParts | None
    final: bool = True
    first: float = 0
    cached: int | None = None
    reasoning: int = 0
    mode: str = "standard"

    @property
    def duration(self):
        if self.final and self.start and 0 <= self.end - self.start <= 900:
            return max(0.5, self.end - self.start)
        return 0


@dataclass(slots=True)
class ClaudeResponse(Response):
    writes: int = 0
    hour_writes: int = 0


class Session:
    def __init__(self, path, source, midnight, prices=BUNDLED):
        self.prices = prices
        self.path, self.source, self.midnight = path, source, midnight
        self.key = hashlib.blake2s(str(path).encode(errors="replace"), digest_size=10).hexdigest()
        self.signature = None
        self.offset = 0
        self.thread = self.project = self.model = self.effort = ""
        self.agent_id = ""
        self.created = self.boundary = self.last = self.start = 0
        self.child = self.modern = self.streaming = self.entrypoint = False
        self.precise_start = False
        self.turn_end = 0
        self.previous = None
        self.pending_legacy = None
        self.replaced_legacy = set()
        self.phase = "idle"
        self.first = 0
        self.tier = ""
        self.session_tier = self.session_effort = self.request_tier = ""
        self.tools = ToolTimeline()
        self.responses = {}
        self.changed = False
        self.incomplete = False

    def read(self, stat):
        compressed = self.path.suffix == ".zst"
        if compressed and zstd is None:
            raise OSError("zstd unavailable")
        with (zstd.open(self.path, "rb") if compressed else self.path.open("rb")) as stream:
            if self.offset:
                stream.seek(self.offset)
            while line := stream.readline(16 * 1024 * 1024):
                if len(line) == 16 * 1024 * 1024 and not line.endswith(b"\n"):
                    self.incomplete = True
                    while line and not line.endswith(b"\n"):
                        self.offset += len(line)
                        line = stream.readline(65536)
                    self.offset += len(line)
                    continue
                if not line.endswith(b"\n") and not compressed:
                    # Retry the incomplete line after the next append.
                    break
                self.offset += len(line)
                try:
                    if line.isspace():
                        continue
                    row = json.loads(line)
                    if not isinstance(row, dict):
                        self.incomplete = True
                        continue
                    stamp = event_time(row.get("timestamp"))
                    if stamp:
                        if self.source == "codex":
                            self.codex(row, stamp)
                        else:
                            self.claude(row, stamp)
                except (ValueError, RecursionError, OverflowError):
                    self.incomplete = True
                    continue
        self.signature = (stat.st_ino, stat.st_size, stat.st_mtime_ns)

    def begin(self, stamp):
        self.pending_legacy = None
        self.start = stamp
        self.first = 0
        self.request_tier = ""
        self.phase = "generating"
        self.streaming = False

    @property
    def identity(self):
        # Claude sidechains may share their parent's sessionId. Without a
        # separate agentId, keep their timelines local to their own files.
        if not self.thread or (self.source != "codex" and self.child and not self.agent_id):
            return self.key
        return (self.source, self.thread, self.agent_id)

    def codex(self, row, stamp):
        kind, p = row.get("type"), obj(row.get("payload"))
        event = p.get("type")
        if kind == "session_meta":
            if self.created:
                return
            self.created = stamp
            self.thread = identifier(p.get("id"))
            self.child = bool(obj(p.get("source")).get("subagent") is not None
                              or p.get("thread_source") == "subagent" or p.get("parent_thread_id"))
            self.boundary = count(p.get("subagent_history_start_ordinal"))
            self.project = Path(label(p.get("cwd"))).name
            return
        ordinal = row.get("ordinal")
        if stamp < self.created - 2 or (type(ordinal) is int and 0 <= ordinal < self.boundary):
            return
        if event == "thread_settings_applied" and self.thread and p.get("thread_id") not in (None, self.thread):
            return
        self.last = stamp
        if kind == "event_msg" and event == "thread_settings_applied":
            settings = obj(p.get("thread_settings")) or p
            self.model = label(settings.get("model")) or self.model
            # Thread settings are patches. Omitted fields stay in force and
            # explicit nulls clear the previous choice, independently of effort.
            if "service_tier" in settings:
                self.session_tier = self.tier = label(settings["service_tier"])
                self.request_tier = ""
            if "reasoning_effort" in settings or "effort" in settings:
                self.session_effort = self.effort = label(settings.get("reasoning_effort", settings.get("effort")))
            self.project = Path(label(p.get("cwd"))).name or self.project
        elif kind == "turn_context":
            self.pending_legacy = None
            self.request_tier = ""
            self.model = label(p.get("model")) or self.model
            nested = obj(obj(p.get("collaboration_mode")).get("settings"))
            self.effort = label(p.get("effort") or p.get("reasoning_effort") or nested.get("reasoning_effort")) or self.session_effort
            self.tier = label(p.get("service_tier")) or self.session_tier
            self.project = Path(label(p.get("cwd"))).name or self.project
        elif kind == "event_msg" and event in ("task_complete", "turn_aborted"):
            self.phase, self.start, self.streaming = "idle", 0, False
        elif kind == "event_msg" and event in ("task_started", "user_message"):
            self.begin(stamp)
        elif kind == "response_item":
            self.tools.consume(p, stamp)
            if label(event).endswith("_output") or (event == "message" and p.get("role") in ("user", "developer", "system")):
                if not self.streaming:
                    self.begin(stamp)
            elif label(event).endswith("_call") or event == "reasoning" or (event == "message" and p.get("role") == "assistant"):
                if not self.streaming:
                    self.first = stamp
                    self.request_tier = ""
                self.phase, self.streaming = "generating", True
        elif kind == "token_usage_record":
            usage = obj(p.get("usage"))
            if not usage:
                return
            self.modern = True
            key = identifier(p.get("response_id")) or f"{self.thread or self.key}:{stamp}"
            self.record(key, usage, stamp, label(p.get("service_tier") or usage.get("service_tier")))
        elif kind == "event_msg" and event == "token_count":
            if self.modern:
                # A stream can end without a modern usage record. The legacy
                # counter closes it but must not add to the modern totals.
                if self.streaming:
                    self.phase, self.start, self.streaming, self.first = "tools", stamp, False, 0
                return
            info = obj(p.get("info"))
            total = obj(info.get("total_token_usage"))
            if not total:
                return
            last = obj(info.get("last_token_usage"))
            usage = last or total
            if self.previous:
                delta = {k: count(v) - count(self.previous.get(k)) for k, v in total.items()}
                if delta.get("total_tokens") == 0:
                    return
                usage = last if any(v < 0 for v in delta.values()) else delta
            self.previous = total
            thread = identifier(p.get("thread_id")) or self.thread or self.key
            key = f"legacy:{thread}:{count(total.get('total_tokens')) or stamp}"
            self.record(key, usage, stamp, label(p.get("service_tier") or usage.get("service_tier")))
            self.pending_legacy = key

    def record(self, key, usage, stamp, request_tier=""):
        if not usage or key in self.responses:
            return
        self.request_tier = request_tier
        inputs, output = count(usage.get("input_tokens")), count(usage.get("output_tokens"))
        start, first = self.start, self.first
        already_ended = False
        # Some writers flush the cumulative counter just before the ID-bearing
        # record. Match only within this request, even across incremental reads.
        if self.modern and self.pending_legacy is not None:
            pending, self.pending_legacy = self.pending_legacy, None
            prior = self.responses.get(pending)
            if (prior and abs(stamp - prior.end) <= 1 and
                    (inputs, output) == (prior.inputs, prior.output)):
                start, first = prior.start, prior.first
                already_ended = self.phase == "idle"
                self.replaced_legacy.add(pending)
                del self.responses[pending]
                self.changed = True
        if stamp >= self.midnight - 1800:
            mode = price_mode(self.model, request_tier or self.tier)
            price = api_cost_parts(self.model, inputs, count(usage.get("cached_input_tokens")), output,
                                   count(usage.get("cache_write_input_tokens")), tier=mode,
                                   stamp=stamp, table=self.prices)
            self.responses[key] = Response(start, stamp, inputs, output, self.model, price,
                                           mode=mode,
                                           first=first, reasoning=count(usage.get("reasoning_output_tokens")),
                                           cached=count(usage["cached_input_tokens"]) if "cached_input_tokens" in usage else None)
            self.changed = True
        if not already_ended:
            self.phase, self.start, self.streaming, self.first = "tools", stamp, False, 0

    def end_claude_turn(self, stamp):
        self.phase, self.start, self.precise_start = "idle", 0, False
        self.turn_end = max(self.turn_end, stamp)

    def claude(self, row, stamp):
        if not self.entrypoint and row.get("entrypoint"):
            self.entrypoint = True
            if label(row.get("entrypoint")).startswith("claude-desktop"):
                self.source = "desktop"
                self.changed = True
        previous_identity = self.identity
        self.thread = self.thread or identifier(row.get("sessionId"))
        self.child |= row.get("isSidechain") is True or "subagents" in self.path.parts
        if self.child:
            self.agent_id = self.agent_id or identifier(row.get("agentId"))
        if self.identity != previous_identity:
            self.changed = True
        kind, msg = row.get("type"), obj(row.get("message"))
        content = msg.get("content")
        blocks = content if isinstance(content, list) else []
        if kind == "user" and not row.get("toolEndsTurn"):
            # A local command must neither begin a request nor renew an expired
            # one. Expanded custom prompts can also be isMeta, so check the text.
            first = obj(blocks[0]).get("text") if blocks else content
            if isinstance(first, str) and first.lstrip().startswith(CLAUDE_LOCAL_PREFIXES):
                return
        self.last = max(self.last, stamp)
        key = identifier(msg.get("id") or row.get("requestId") or row.get("uuid")) or f"{self.key}:{stamp}"
        old = self.responses.get(key) if kind == "assistant" else None
        # A replay may arrive after the next turn started. It must not relight
        # an interrupted turn, or end the pending request of the new turn.
        if old and stamp <= old.end and (old.final or old.end <= self.turn_end):
            return
        self.project = Path(label(row.get("cwd"))).name or self.project
        if kind in ("assistant", "user"):
            for block in blocks:
                self.tools.consume(block, stamp)

        if kind == "api-request":
            self.begin(stamp)
            self.precise_start = True
        elif kind == "user":
            interrupted = "[Request interrupted by user"
            if (row.get("toolEndsTurn") or label(content).startswith(interrupted)
                    or any(label(obj(b).get("text")).startswith(interrupted) for b in blocks)):
                self.end_claude_turn(stamp)
            elif not self.precise_start:
                self.begin(stamp)
        elif kind == "system" and row.get("subtype") in ("api_error", "turn_duration"):
            self.end_claude_turn(stamp)
        elif kind == "assistant":
            if row.get("isApiErrorMessage"):
                self.end_claude_turn(stamp)
                return
            if msg.get("model") == "<synthetic>":
                return
            usage = obj(msg.get("usage"))
            self.model = label(msg.get("model")) or self.model
            # A Claude speed belongs to this message. Preserve it across
            # partial updates but never carry it to a different response.
            if "speed" in usage or old is None:
                self.tier = label(usage.get("speed"))
            if "perTurnEffort" in row or "effort" in row or old is None:
                self.effort = label(row.get("perTurnEffort") or row.get("effort"))
            stop = msg.get("stop_reason")
            start = old.start if old else self.start
            if (usage or old) and stamp >= self.midnight - 1800:
                # These are successive snapshots of a single model response.
                # Some final updates contain only output and omit cache fields.
                cached = max(count(usage.get("cache_read_input_tokens")), (old.cached or 0) if old else 0)
                writes = max(count(usage.get("cache_creation_input_tokens")), old.writes if old else 0)
                hour = max(count(obj(usage.get("cache_creation")).get("ephemeral_1h_input_tokens")),
                           old.hour_writes if old else 0)
                uncached = max(count(usage.get("input_tokens")),
                               old.inputs - (old.cached or 0) - old.writes if old else 0)
                inputs = uncached + cached + writes
                output = max(count(usage.get("output_tokens")), old.output if old else 0)
                reasoning = max(count(obj(usage.get("output_tokens_details")).get("thinking_tokens")),
                                old.reasoning if old else 0)
                mode = old.mode if old and "speed" not in usage else price_mode(self.model, self.tier)
                end = max(stamp, old.end) if old else stamp
                price = api_cost_parts(self.model, inputs, cached, output, writes, hour,
                                       tier=mode, stamp=end, table=self.prices)
                has_cache = "cache_read_input_tokens" in usage or (old and old.cached is not None)
                self.responses[key] = ClaudeResponse(
                    start, end, inputs, output, self.model, price,
                    final=stop is not None or bool(old and old.final), first=min(old.first, stamp) if old else stamp,
                    cached=cached if has_cache else None, reasoning=reasoning, writes=writes, hour_writes=hour, mode=mode)
                self.changed = True
            self.precise_start = False
            if stop == "tool_use" or (stop is None and any(obj(b).get("type") == "tool_use" for b in blocks)):
                self.phase, self.start = "tools", 0
            elif stop is None or stop == "pause_turn":
                self.phase, self.start = "generating", start or stamp
            else:
                self.end_claude_turn(stamp)


def summarize(sessions, midnight):
    # Cache the measured part until a file changes. Keys are shared across files
    # to avoid charging a copied history twice. Never retain message bodies.
    seen = {}
    # Claim originals before child copies, independent of directory enumeration order.
    ordered = sorted(sessions, key=lambda s: (s.child, s.created, s.path))
    # An archive copy may end just before the replacement arrived.
    replaced = {key for session in ordered for key in session.replaced_legacy}
    for session in ordered:
        for key, response in session.responses.items():
            if session.source == "codex" and key in replaced:
                continue
            identity = (session.source == "codex", key)
            prior = seen.get(identity)
            if not prior or (response.final, response.output) > (prior[1].final, prior[1].output):
                seen[identity] = session, response
    totals = defaultdict(lambda: dict(inputs=0, output=0, requests=0, cost=0., unknown=0, modes={},
                                      costParts=dict.fromkeys(CostParts._fields, 0.)))
    seconds, measured = 0., 0
    baseline = defaultdict(lambda: [0, 0., 0])
    recent = defaultdict(list)
    buckets = defaultdict(float)
    for session, r in seen.values():
        duration = r.duration
        if duration:
            for group in (session.identity, ("model", r.model), ("source", session.source)):
                recent[group].append(r)
            # Chart time is a rolling window, independent of today's totals.
            start = r.end - duration
            for second in range(max(int(midnight) - 300, int(start)), math.ceil(r.end)):
                overlap = min(r.end, second + 1) - max(start, second)
                buckets[second] += r.output * overlap / duration
        if r.end < midnight:
            continue
        total = totals[session.source]
        total["inputs"] += r.inputs
        total["output"] += r.output
        total["requests"] += 1
        mode = total["modes"].setdefault(r.mode, dict(requests=0, unknown=0, cost=0.))
        mode["requests"] += 1
        if r.cost is None:
            total["unknown"] += 1
            mode["unknown"] += 1
        else:
            mode["cost"] += sum(r.cost)
            for category, amount in zip(CostParts._fields, r.cost):
                total["costParts"][category] += amount
        if duration:
            group = baseline[session.source, r.model]
            group[0] += r.output
            group[1] += duration
            group[2] += 1
            seconds += duration
            measured += r.output
    for total in totals.values():
        total["cost"] = sum(total["costParts"].values())
    for values in recent.values():
        values.sort(key=lambda r: -r.end)
        # Preserve concurrent bursts; reference() still uses only the last 3 or 10.
        del values[max(20, sum(r.end >= values[0].end - 3 for r in values)):]
    def today(second):
        return buckets.get(second, 0) if second >= midnight else 0

    peak, at = max((((value + today(t-1) + today(t-2)) / 3, t + 1)
                    for t, value in buckets.items() if t >= midnight), default=(0, 0))
    return totals, measured / seconds if seconds else None, recent, buckets, peak, at, baseline


def reference(recent, session, now):
    for group, age, limit in [(session.identity, 600, 3), (("model", session.model), 1800, 10),
                              (("source", session.source), 1800, 10)]:
        if group == ("model", ""):
            continue
        sample = [r for r in recent.get(group, [])[:limit] if r.end >= now - age]
        if sample:
            return sum(r.output for r in sample) / sum(r.duration for r in sample)
    return None


def live_sessions(files, now):
    """Choose one latest state per agent, including during archive/compression handoff."""
    latest = {}
    for session in files:
        if session.last < now - 600:
            continue
        key = session.identity
        rank = (session.last, "archived_sessions" not in session.path.parts,
                session.path.suffix != ".zst", session.offset, session.path)
        if key not in latest or rank > latest[key][0]:
            latest[key] = rank, session
    return (session for _, session in latest.values())


class LocalActivity:
    def __init__(self, codex, claude):
        self.roots = {"codex": [codex / "sessions", codex / "archived_sessions"],
                      "claude": [claude / "projects"]}
        self.files = {}
        self.selection = None
        self.summary = None
        self.next_scan = 0
        self.skipped = 0

    def snapshot(self, enabled, now=None, compact=False, prices=BUNDLED):
        now = time.time() if now is None else now
        midnight = datetime.fromtimestamp(now).replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
        selected = frozenset(enabled).intersection(self.roots)
        # Reprice today's existing requests on the first scan of a new table.
        if self.selection != (midnight, selected, prices.version):
            self.files.clear()
            self.selection = midnight, selected, prices.version
            self.next_scan = 0
            self.summary = None
        if now >= self.next_scan:
            paths = {}
            for source in selected:
                for root in self.roots[source]:
                    for path in root.rglob("*.jsonl*"):
                        try:
                            if not path.name.endswith((".jsonl", ".jsonl.zst")):
                                continue
                            info = path.lstat()
                            if filemode.S_ISREG(info.st_mode) and info.st_mtime >= midnight - 1800:
                                paths[path] = self.files.get(path) or Session(path, source, midnight, prices)
                        except OSError:
                            continue
            if paths.keys() != self.files.keys():
                self.summary = None
            self.files = paths
            self.next_scan = now + 5
        self.skipped = 0
        for path, session in self.files.items():
            try:
                stat = path.lstat()
                if not filemode.S_ISREG(stat.st_mode):
                    raise OSError("not a transcript")
                if session.signature == (stat.st_ino, stat.st_size, stat.st_mtime_ns):
                    self.skipped += session.incomplete
                    continue
                if session.signature and (path.suffix == ".zst" or stat.st_ino != session.signature[0]
                                          or stat.st_size <= session.signature[1]):
                    session = Session(path, "codex" if session.source == "codex" else "claude", midnight, prices)
                    self.files[path] = session
                    self.summary = None
                session.read(stat)
                self.skipped += session.incomplete
            except READ_ERRORS:
                self.skipped += 1
            if session.changed:
                self.summary = None
                session.changed = False
        if self.summary is None:
            self.summary = summarize(self.files.values(), midnight)
        totals, daily_average, recent, buckets, peak, at, baseline = self.summary
        sources = {name: dict(totals[name], speed=0.) for name in ("codex", "claude", "desktop")
                   if name in selected or (name == "desktop" and "claude" in selected and name in totals)}
        agents, estimates = [], []
        generating = tools = 0
        for s in live_sessions(self.files.values(), now):
            phase = s.phase if s.last >= now - 300 else "idle"
            generating += phase == "generating"
            tools += phase == "tools"
            ref = reference(recent, s, now)
            rows = recent.get(s.identity, [])
            rate = sum(r.output * max(0, min(now, r.end) - max(now - 3, r.end - r.duration))
                       / r.duration for r in rows if r.end > now - 3) / 3
            if s.source not in sources:
                sources[s.source] = dict(totals[s.source], speed=0.)
            # The hover summary must also work in compact mode, without
            # returning project names or limiting the count to 12 visible rows.
            sources[s.source]["recentAgents"] = sources[s.source].get("recentAgents", 0) + 1
            if phase == "generating" and 0 < s.start < now and ref:
                start = max(s.start, rows[0].end if rows else 0)
                rate += ref * min(3, max(0, now - start)) / 3
                estimates.append((start, ref))
                sources[s.source]["estimated"] = True
            sources[s.source]["speed"] += rate
            if phase == "generating":
                sources[s.source]["generating"] = sources[s.source].get("generating", 0) + 1
            if compact:
                continue
            average = ref if rows and rows[0].end >= now - 600 else None
            daily = baseline.get((s.source, s.model))
            same_model = [r for r in rows if r.model == s.model and r.end >= now - 600][:3]
            relative = None
            if daily and daily[2] >= 3 and daily[0] and same_model and s.model:
                speed = sum(r.output for r in same_model) / sum(r.duration for r in same_model)
                relative = speed * daily[1] / daily[0]
            agents.append(dict(id=s.key, source=s.source, project=s.project, model=s.model, effort=s.effort,
                               child=s.child, phase=phase, last=s.last, speed=rate,
                               tier=s.request_tier or s.tier, average=average, relative=relative))
        snapshot = dict(sources=sources, generating=generating, tools=tools,
                        priceVersion=prices.version, priceDate=prices.updated,
                        speed=sum(t["speed"] for t in sources.values()), estimated=bool(estimates),
                        peak=peak, peakAt=at, timestamp=now, skipped=self.skipped)
        if compact:
            return snapshot
        agents.sort(key=lambda a: (a["phase"] == "idle", -a["last"]))
        agents = agents[:12]
        by_id = {s.key: s for s in self.files.values()}
        for agent in agents:
            key = agent["id"]
            session = by_id[key]
            agent["performance"] = performance(recent.get(session.identity, []), session.tools, now)
        history = [buckets.get(t, 0.) for t in range(int(now)-300, int(now))]
        estimated = [0.] * 300
        for start, ref in estimates:
            # The graph ends at the last whole second, unlike the live rate.
            span = int(now) - start
            for i in range(min(300, math.ceil(span))):
                estimated[-i-1] += ref * min(1, span-i)
        return dict(snapshot, agents=agents, average=daily_average, history=[a+b for a, b in zip(history, estimated)],
                    estimatedHistory=estimated)


class ProcessTraffic:
    """Process counters only. Skip the first sample, resets and gaps between menu visits."""
    def __init__(self):
        self.selection = frozenset()
        self.previous = {}
        self.last = 0.
        self.totals = defaultdict(lambda: [0, 0])
        self.result = None

    def sample(self, enabled):
        import subprocess
        if self.selection != enabled:
            self.selection = frozenset(enabled)
            self.previous.clear()
            self.totals.clear()
            self.last, self.result = 0., None
        now = time.monotonic()
        if now - self.last < 2 and self.last:
            return self.result
        try:
            text = subprocess.run(["/usr/bin/nettop", "-P", "-n", "-x", "-L", "1", "-J", "bytes_in,bytes_out"],
                                  capture_output=True, timeout=1.5, check=True, text=True, errors="replace").stdout
        except (OSError, subprocess.SubprocessError):
            self.last, self.previous, self.result = now, {}, None
            return None
        return self.update(text, now, enabled)

    def update(self, text, now, enabled):
        import csv
        rows = csv.reader(text.splitlines())
        header = next(rows, [])
        if "bytes_in" not in header or "bytes_out" not in header:
            self.last, self.previous, self.result = now, {}, None
            return None
        columns = [header.index(name) for name in ("bytes_in", "bytes_out")]
        elapsed = now - self.last
        if elapsed >= 8 or elapsed <= 0:
            self.totals.clear()
        current, delta = {}, defaultdict(lambda: [0, 0])
        for row in rows:
            if not row or len(row) <= max(columns):
                continue
            name = row[0].lower()
            group = "codex" if name.startswith("codex") else "claude" if name.startswith("claude") else None
            if group is None or group not in enabled:
                continue
            try:
                values = [int(row[i]) for i in columns]
            except ValueError:
                continue
            current[name] = values
            if name in self.previous and 0 < elapsed < 8:
                for i in (0, 1):
                    diff = max(0, values[i] - self.previous[name][i])
                    delta[group][i] += diff
                    self.totals[group][i] += diff
        # Retain observed bytes if an agent exits while the page is open.
        # A zero rate still lets the menu and meter hide the inactive row.
        self.result = {group: dict(down=delta[group][0] / elapsed, up=delta[group][1] / elapsed,
                                   received=received, sent=sent)
                       for group, (received, sent) in self.totals.items() if group in enabled}
        self.last, self.previous = now, current
        return self.result
