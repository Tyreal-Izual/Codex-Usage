"""Mac activity meter. History reports retain their own accounting rules."""
from __future__ import annotations

from collections import defaultdict
from datetime import datetime
from itertools import islice
import math
import time
from typing import NamedTuple

from activity_reader import Response, Session, TranscriptReader, completion_timing, zstd
from local_performance import performance
from local_prices import BUNDLED, CostParts, price_mode, response_cost
from ssh_live import STALE_AFTER


# The SSH watchdog and API still see a delayed host at three seconds.
# The meter can hold its last observed contribution for one more window.
DISPLAY_EXPIRY = STALE_AFTER + 3


def source_family(source):
    # Claude Code and Desktop can mirror one message. Independent clients
    # must not collide just because they use the same response ID.
    return "claude" if source == "desktop" else source


def response_identity(session, key):
    return source_family(session.source), session.response_key(key)


def indexed_responses(sessions, *, live=False):
    """Choose one response across devices, including during an archive hand-off."""
    def rank(session, response):
        # An inherited child copy must not override its parent's settings.
        # For equal counters prefer the record with timing and billing metadata.
        return (response.final, response.output, not session.child, bool(response.duration),
                bool(response.model), response.inputs, response.cached is not None, bool(response.tier))

    seen = {}
    links = {}

    def merge(identity, session, response):
        prior = seen.get(identity)
        if prior is None:
            seen[identity] = session, response
            return
        owner, best = (session, response) if rank(session, response) > rank(*prior) else prior
        best = completion_timing(best, prior[1] if best is response else response)
        seen[identity] = owner, best

    ordered = sorted(sessions, key=lambda s: (s.child, s.created, s.path))
    # An archive copy may end just before the replacement arrived.
    replaced = {response_identity(s, k) for s in ordered for k in s.replaced_legacy}
    for session in ordered:
        for key, response in session.responses.items():
            identity = response_identity(session, key)
            if identity in replaced:
                continue
            for alias in response.aliases:
                links.setdefault((identity[0], alias), identity)
            merge(identity, session, response.live_sample() if live else response)
    for provisional, primary in links.items():
        if provisional in seen and primary != provisional:
            merge(primary, *seen.pop(provisional))
    return seen


def unique_responses(sessions):
    return indexed_responses(sessions).values()


def model_counts():
    return dict(requests=0, inputs=0, output=0, timedOutput=0, seconds=0., cost=0., unknown=0, unfinished=0)


def count_response(row, response, cost):
    if not response.final:
        row["unfinished"] += 1
        return
    row["requests"] += 1
    row["inputs"] += response.inputs
    row["output"] += response.output
    if response.duration and "timedOutput" in row:
        row["timedOutput"] += response.output
        row["seconds"] += response.duration
    if cost is None:
        row["unknown"] += 1
    elif "costParts" not in row:
        row["cost"] += sum(cost)


def recent_responses(rows, recent=None):
    recent = recent if recent is not None else defaultdict(list)
    touched = set()
    for session, r in rows:
        if r.duration:
            for group in (session.identity, (session.host, "model", r.model),
                          (session.host, "source", session.source)):
                recent[group].append(r)
                touched.add(group)
    for group in touched:
        values = recent[group]
        values.sort(key=lambda r: -r.finished)
        # Keep concurrent bursts even when more than twenty requests finish together.
        del values[max(20, sum(r.finished >= values[0].finished - 3 for r in values)):]
    return recent


ORB_SOURCES = {"codex": ("codex",), "code": ("claude",), "desktop": ("desktop",),
               "claude": ("claude", "desktop"), "codex+code": ("codex", "claude"),
               "codex+desktop": ("codex", "desktop"), "all": ("codex", "claude", "desktop")}


def matches_board(selection, source):
    return source in ORB_SOURCES.get(selection, ())


def daily_peak(buckets, midnight, touched=None):
    def today(second):
        return buckets.get(second, 0) if second >= midnight else 0

    candidates = buckets if touched is None else (t for t in touched if t in buckets)
    return max((((today(t) + today(t-1) + today(t-2)) / 3, t + 1)
                for t in candidates if t >= midnight), default=(0, 0))


class LiveDay:
    """Append only while the same sessions, identities and pricing rules are in force."""
    def __init__(self):
        self.scope = None
        self.positions = {}

    def reset(self):
        self.models = defaultdict(model_counts)
        self.totals = defaultdict(lambda: dict(inputs=0, output=0, requests=0, unfinished=0,
            cost=0., unknown=0, modes={}, costParts=dict.fromkeys(CostParts._fields, 0.)))
        self.seconds = self.measured = 0
        self.baseline = defaultdict(lambda: [0, 0., 0])
        self.buckets = defaultdict(float)
        self.scoped = {}
        self.peaks = {}
        self.peak = (0, 0)
        self.board_peak = 0
        self.seen = set()
        self.window = {}
        self.recent = defaultdict(list)

    def additions(self, sessions, positions):
        if self.positions.keys() != positions.keys():
            return None
        additions = {}
        aliases = set()
        for session in sessions:
            previous, count = self.positions[session.key]
            current, size = positions[session.key]
            if previous != current or size < count:
                return None
            for key in reversed(list(islice(reversed(session.responses), size - count))):
                identity = response_identity(session, key)
                response = session.responses[key].live_sample()
                if identity in self.seen or identity in additions or identity in aliases:
                    return None  # A duplicate can change ownership or price.
                for digest in response.aliases:
                    alias = (identity[0], digest)
                    if alias in self.seen or alias in additions:
                        return None
                    aliases.add(alias)
                additions[identity] = session, response
        return additions

    def update(self, sessions, midnight, prices, offline, board, now, orbs=(), include_models=True):
        subsets = (set(orbs) | {board}) - {None, "all"}
        scope = (midnight, prices.version, offline, subsets, include_models)
        positions = {s.key: ((s.epoch, s.identity, s.source, s.child, s.created, s.chatgpt_review,
                              len(s.replaced_legacy)), len(s.responses)) for s in sessions}
        rows = self.additions(sessions, positions) if scope == self.scope else None
        incremental = rows is not None
        if not incremental:
            self.reset()
            self.scoped = {key: defaultdict(float) for key in subsets}
            rows = indexed_responses(sessions, live=True)
            # Never resurrect a legacy counter when its precise copy arrived first.
            self.seen.update(response_identity(s, k) for s in sessions for k in s.replaced_legacy)
        self.positions, self.scope = positions, scope
        self.seen.update(rows)
        self.seen.update((k[0], alias) for k, (_, r) in rows.items() for alias in r.aliases)
        # A disconnected copy may win the daily comparison, but never live speed.
        if not offline:
            live = rows
        elif incremental:
            live = {k: v for k, v in rows.items() if v[0].host not in offline}
        else:
            live = indexed_responses((s for s in sessions if s.host not in offline), live=True)
        recent_responses(live.values(), self.recent)
        # Keep only the report eligibility window. Avoid pinning old remote file
        # snapshots by referring to the session key instead of a mutable session.
        self.window = {k: v for k, v in self.window.items() if v[1].end >= now - 120}
        self.window.update((k, (s.key, r)) for k, (s, r) in live.items() if r.end >= now - 120)
        return self.accumulate(rows.values(), midnight, prices, board, incremental, include_models)

    def accumulate(self, measured_rows, midnight, prices, board, incremental, include_models):
        touched = set() if incremental else None
        totals, baseline, buckets = self.totals, self.baseline, self.buckets
        seconds, measured = self.seconds, self.measured
        targets = {s: [v for key, v in self.scoped.items() if matches_board(key, s)] for s in ORB_SOURCES["all"]}
        for session, r in measured_rows:
            duration = r.duration
            if duration:
                # Chart time is a rolling window, independent of today's totals.
                start = r.finished - duration
                for second in range(max(int(midnight) - 300, int(start)), math.ceil(r.finished)):
                    overlap = min(r.finished, second + 1) - max(start, second)
                    contribution = r.output * overlap / duration
                    buckets[second] += contribution
                    if touched is not None:
                        touched.update((second, second+1, second+2))
                    for scoped in targets[session.source]:
                        scoped[second] += contribution
            if r.end < midnight:
                continue
            total = totals[session.source]
            # Reuse prices when an unrelated host appends a record. A revised
            # response is always a new object, so streamed partials reprice too.
            if r.final and getattr(r, "_priced_version", None) != prices.version:
                r._mode = price_mode(r.model, r.tier or "", prices)
                r._cost = response_cost(session, r, prices)
                r._priced_version = prices.version
            cost = r._cost if r.final else None
            count_response(total, r, cost)
            if include_models:
                model_key = (session.source, *prices.identity(r.model))
                count_response(self.models[model_key], r, cost)
            if not r.final:
                continue
            tier = r._mode
            mode = total["modes"].setdefault(tier, dict(requests=0, unknown=0, cost=0.))
            mode["requests"] += 1
            if cost is None:
                mode["unknown"] += 1
            else:
                mode["cost"] += sum(cost)
                for category, amount in zip(CostParts._fields, cost):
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
        self.seconds, self.measured = seconds, measured
        self.peak = max(self.peak, daily_peak(buckets, midnight, touched))
        peak, at = self.peak
        for key, series in self.scoped.items():
            self.peaks[key] = max(self.peaks.get(key, 0), daily_peak(series, midnight, touched)[0])
        self.board_peak = self.peaks.get(board, peak)
        return totals, measured / seconds if seconds else None, self.recent, buckets, peak, at, baseline, self.board_peak


def summarize(sessions, midnight, prices=BUNDLED, offline=frozenset(), board=None):
    return LiveDay().update(sessions, midnight, prices, offline, board, time.time())


def reference(recent, session, now, total=False):
    for group, age, limit in [(session.identity, 600, 3), ((session.host, "model", session.model), 1800, 10),
                              ((session.host, "source", session.source), 1800, 10)]:
        if group == (session.host, "model", ""):
            continue
        sample = [r for r in recent.get(group, [])[:limit] if r.finished >= now - age]
        if sample:
            return sum(r.output + (r.inputs if total else 0) for r in sample) / sum(r.duration for r in sample)
    return None


def agent_rate(recent, session, phase, now, total=False, *, since=0.):
    rows = recent.get(session.identity, [])
    cutoff = max(now - 3, since)
    rate = sum((r.output + (r.inputs if total else 0))
               * max(0, min(now, r.finished) - max(cutoff, r.finished - r.duration))
               / r.duration for r in rows if r.finished > cutoff) / 3
    ref = reference(recent, session, now, total)
    start, estimated = None, 0.
    if phase == "generating" and 0 < session.start < now and ref:
        start = max(since, session.start, rows[0].finished if rows else 0)
        estimated = ref * min(3, max(0, now - start)) / 3
    return rate + estimated, estimated, start, ref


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


class LiveRates(NamedTuple):
    thinking: float
    spend: float | None
    partial: bool


def live_rates(rows, now, estimating):
    # Only timed responses can contribute a measured reasoning or cost rate.
    reasoning = spend = 0.
    partial = estimating
    priced = False
    for r in rows:
        if r.finished <= now - 3:
            break
        overlap = max(0, min(now, r.finished) - max(now - 3, r.finished - r.duration))
        if not overlap:
            continue
        weight = overlap / (3 * r.duration)
        reasoning += r.reasoning * weight
        if getattr(r, "_cost", None) is None:
            partial = True
        else:
            priced = True
            spend += sum(r._cost) * weight
    return LiveRates(reasoning, spend if priced or not partial else None, partial)


def cockpit_row(session, rows, phase, rate, now, metrics, estimating=False, detail=None, rates=None):
    rates = rates if rates is not None else live_rates(rows, now, estimating)
    row = dict(id=session.identity, parent=session.parent_identity, source=session.source,
                host=session.host, project=session.project, model=session.model, effort=session.effort,
                tier=session.request_tier or session.tier, phase=phase, speed=rate, estimated=estimating, last=session.last,
                thinking=rates.thinking, spend=None if rates.partial else rates.spend,
                score=metrics.get("score"))
    if session.identity == detail:
        row["performance"] = metrics
    return row


def cockpit_snapshot(board, agents, active, sources, peak, recent, now, midnight, detail):
    if not agents:
        # Resting roots keep the board useful after a long idle period.
        roots = (s for s in active if not s.child and s.last >= midnight and matches_board(board, s.source))
        seen = set()
        for s in sorted(roots, key=lambda s: -s.last):
            if s.identity in seen:
                continue
            seen.add(s.identity)
            rows = recent.get(s.identity, [])
            agents.append(cockpit_row(s, rows, "idle", 0, now, performance(rows, s.tools, now), detail=detail))
            if len(agents) == 5:
                break
    selected = [v for name, v in sources.items() if matches_board(board, name)]
    return dict(source=board, peak=peak, agents=agents,
                speed=sum(v["speed"] for v in selected),
                thinking=sum(a["thinking"] for a in agents),
                spend=None if any(a["spend"] is None for a in agents) else sum(a["spend"] for a in agents))


def meter_sources(scopes, metrics, field):
    """Resolve only requested readouts, intersecting them with visible scopes."""
    if metrics is True:  # Initial preview protocol requested both readouts.
        wanted = scopes
    elif isinstance(metrics, dict) and isinstance(metrics.get(field), list):
        wanted = (k for k in metrics[field][:8] if isinstance(k, str) and k in scopes)
    else:
        return set()
    return {source for choice in wanted for source in ORB_SOURCES[choice]}


class MeterFrame(NamedTuple):
    synced: float
    observed: float
    agents: list


class LocalActivity(TranscriptReader):
    def __init__(self, codex, claude, namespace=""):
        super().__init__(codex, claude, namespace)
        self.day = LiveDay()
        self.remote_revision = self.shared_scope = None
        self._meter_scope = None
        self._frames = {}

    def _display_frames(self, remote, scope, now):
        """Only fresh polls can replace or renew a host's display frame."""
        frames, held = {}, set()
        for host, state in remote.items():
            if state.synced is None:
                continue
            if state.status == "online":
                frames[host] = MeterFrame(state.synced, now, [])
            elif state.status == "delayed" and scope == self._meter_scope:
                old = self._frames.get(host)
                if (old and old.synced <= state.synced <= now and old.observed <= now
                        and STALE_AFTER <= now - old.synced < DISPLAY_EXPIRY):
                    frames[host] = old
                    held.add(host)
        return frames, held

    @staticmethod
    def _meter_agents(active, recent, now, frames, held):
        for s in live_sessions(active, now):
            phase = s.phase if s.last >= now - 300 else "idle"
            rows = recent.get(s.identity, [])
            rate = agent_rate(recent, s, phase, now)
            if s.host in frames:
                # Remote sessions are immutable snapshots. Copy the short list
                # of timed responses because LiveDay updates it in place.
                frames[s.host].agents.append((s, phase, tuple(rows), rate))
            yield s, phase, rows, rate, now
        for host, frame in frames.items():
            if host in held:
                for agent in frame.agents:
                    yield (*agent, frame.observed)

    def snapshot(self, enabled, now=None, compact=False, prices=BUNDLED, remote=None, local=True, scan_for_mock=False,
                 board=None, detail=None, orbs=(), orb_metrics=False, include_models=True):
        orbs = frozenset(k for k in orbs if isinstance(k, str) and k in ORB_SOURCES)
        costs = meter_sources(orbs, orb_metrics, "cost")
        scores_needed = meter_sources(orbs, orb_metrics, "performance")
        now = time.time() if now is None else now
        midnight = datetime.fromtimestamp(now).replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
        selected = frozenset(enabled).intersection(self.roots)
        self.scan(selected if local or scan_for_mock else frozenset(), now, midnight)
        remote = remote or {}
        scope = (selected, local, midnight)
        frames, held = self._display_frames(remote, scope, now)
        sessions = list(self.files.values()) if local else []
        active = sessions.copy()
        status = {}
        skipped = self.skipped if local else 0
        revisions = []
        for host, state in remote.items():
            status[host] = dict(state=state.status, speed=0., synced=state.synced,
                                phase="idle", skipped=state.skipped, rttMs=state.rtt_ms,
                                clockOffset=state.clock_offset, missingSources=list(state.missing_sources))
            if host in held:
                status[host]["held"] = True
            revisions.append((host, state.revision))
            skipped += state.skipped
            sessions.extend(state.files.values())
            if state.status == "online":
                active.extend(state.files.values())
        # Keep the same deduplication winners through a transient delay. The
        # reporter only reuses this index when its strictly fresh scope matches.
        offline = frozenset(h for h in remote if remote[h].status != "online" and h not in held)
        revision = (prices.version, tuple(revisions), offline, local, board, orbs, include_models)
        if self.summary is None or self.remote_revision != revision:
            self.summary = self.day.update(sessions, midnight, prices, offline, board, now, orbs, include_models)
            self.remote_revision = revision
        totals, daily_average, recent, buckets, peak, at, baseline, board_peak = self.summary
        sources = {name: dict(totals[name], speed=0.) for name in ("codex", "claude", "desktop")
                   if name in selected or (name == "desktop" and "claude" in selected and name in totals)}
        # Copies returned to callers must not change with the next append.
        for source in sources.values():
            source["modes"] = {k: v.copy() for k, v in source["modes"].items()}
            source["costParts"] = source["costParts"].copy()
        self.shared_scope = (local, {h: s.revision for h, s in remote.items() if h not in offline})
        agents, estimates, board_rows = [], [], []
        scores = {}
        generating = tools = 0
        local_device = dict(speed=0., phase="idle")
        for s, phase, rows, reading, observed in self._meter_agents(active, recent, now, frames, held):
            generating += phase == "generating"
            tools += phase == "tools"
            rate, guess, start, ref = reading
            if s.source not in sources:
                sources[s.source] = dict(totals[s.source], speed=0.)
            # The hover summary must also work in compact mode, without
            # returning project names or limiting the count to 12 visible rows.
            sources[s.source]["recentAgents"] = sources[s.source].get("recentAgents", 0) + 1
            if guess > 0:
                if s.host not in held:
                    estimates.append((start, ref))
                sources[s.source]["estimated"] = True
            sources[s.source]["speed"] += rate
            device = status[s.host] if s.host else local_device
            device["speed"] += rate
            if phase == "generating" or (phase == "tools" and device["phase"] == "idle"):
                device["phase"] = phase
            if phase == "generating":
                sources[s.source]["generating"] = sources[s.source].get("generating", 0) + 1
            show_board = board and matches_board(board, s.source)
            if show_board or s.source in costs or s.source in scores_needed:
                source = sources[s.source]
                rates = live_rates(rows, observed, guess > 0)
                if show_board or s.source in scores_needed:
                    metrics = performance(rows, s.tools, observed)
                    if not compact:
                        scores[s.key] = metrics
                if show_board:
                    board_rows.append(cockpit_row(s, rows, phase, rate, observed, metrics,
                                                  estimating=guess > 0, detail=detail, rates=rates))
                if s.source in costs:
                    if rates.partial:
                        source["unpricedRate"] = True
                    if rates.spend is not None and (rate > 0 or rates.spend > 0):
                        source["spend"] = source.get("spend", 0.) + rates.spend
                if s.source in scores_needed:
                    source["thinking"] = source.get("thinking", 0.) + rates.thinking
                    working = phase != "idle" or rate > 0
                    if working:
                        source["working"] = True
                    if "score" in metrics:
                        key = "runningScore" if working else "restingScore"
                        source[key] = max(source.get(key, 0), metrics["score"])
            if compact:
                continue
            average = ref if rows and rows[0].finished >= now - 600 else None
            daily = baseline.get((s.source, s.model))
            same_model = [r for r in rows if r.model == s.model and r.finished >= now - 600][:3]
            relative = None
            if daily and daily[2] >= 3 and daily[0] and same_model and s.model:
                speed = sum(r.output for r in same_model) / sum(r.duration for r in same_model)
                relative = speed * daily[1] / daily[0]
            agents.append(dict(id=s.key, source=s.source, host=s.host, project=s.project, model=s.model, effort=s.effort,
                               child=s.child, phase=phase, last=s.last, speed=rate, estimated=guess > 0,
                               tier=s.request_tier or s.tier, average=average, relative=relative))
        snapshot = dict(sources=sources, generating=generating, tools=tools,
                        priceVersion=prices.version, priceDate=prices.updated,
                        speed=sum(t["speed"] for t in sources.values()), estimated=bool(estimates or held),
                        peak=peak, peakAt=at, timestamp=now, skipped=skipped)
        snapshot["localSpeed"] = local_device["speed"]
        snapshot["localPhase"] = local_device["phase"]
        if status:
            snapshot["devices"] = status
        if orbs:
            snapshot["orbPeaks"] = {key: self.day.peaks.get(key, peak) for key in orbs}
            snapshot["orbAvailable"] = [s for s in selected if
                (local and any(p.is_dir() for p in self.roots[s])) or
                any(h not in offline and s not in state.missing_sources for h, state in remote.items())]
        if board:
            snapshot["board"] = cockpit_snapshot(board, board_rows, active, sources, board_peak, recent, now, midnight, detail)
            if held:
                snapshot["board"]["held"] = True
        self._meter_scope, self._frames = scope, frames
        if compact:
            return snapshot
        agents.sort(key=lambda a: (a["phase"] == "idle", -a["last"]))
        agents = agents[:12]
        by_id = {s.key: s for s in active}
        for host in held:
            by_id.update((s.key, s) for s, *_ in frames[host].agents)
        for agent in agents:
            key = agent["id"]
            session = by_id[key]
            agent["performance"] = (scores[key] if key in scores else
                                    performance(recent.get(session.identity, []), session.tools, now))
        history = [buckets.get(t, 0.) for t in range(int(now)-300, int(now))]
        estimated = [0.] * 300
        for start, ref in estimates:
            # The graph ends at the last whole second, unlike the live rate.
            span = int(now) - start
            for i in range(min(300, math.ceil(span))):
                estimated[-i-1] += ref * min(1, span-i)
        # A breakdown of the same totals, never an extra source of requests.
        if include_models:
            snapshot["models"] = [dict(counts, source=source, provider=provider, model=model)
                                  for (source, provider, model), counts in sorted(self.day.models.items())]
        return dict(snapshot, agents=agents, average=daily_average, history=[a+b for a, b in zip(history, estimated)],
                    estimatedHistory=estimated)


class ProcessTraffic:
    """Process counters only. Skip the first sample, resets and gaps between menu visits."""
    def __init__(self):
        self.on_sample = None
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
        if self.on_sample is not None and delta:
            self.on_sample(delta, now)
        # Retain observed bytes if an agent exits while the page is open.
        # A zero rate still lets the menu and meter hide the inactive row.
        self.result = {group: dict(down=delta[group][0] / elapsed, up=delta[group][1] / elapsed,
                                   received=received, sent=sent)
                       for group, (received, sent) in self.totals.items() if group in enabled}
        self.last, self.previous = now, current
        return self.result
