"""All-device report windows with independently selected optional breakdowns."""
from __future__ import annotations

import time
from collections import OrderedDict
from typing import NamedTuple

from local_activity import agent_rate, indexed_responses, live_sessions, recent_responses

from local_prices import BUNDLED
from report_details import Details, FIELDS, cost


class Reported(NamedTuple):
    end: float
    values: tuple | None = None  # No deltas for pre-run or reconnect baselines.
    amount: int = 0
    retired: bool = False  # An alias can be claimed by just one primary ID.


class PreviewWindow:
    """One isolated run. Daily totals, replayed data and estimates never enter token deltas."""

    def __init__(self, run, fields=frozenset()):
        self.run = run
        self.fields = fields
        self.details = Details(fields) if fields - {"quotas"} else None
        self._last = None
        self._local_summary = None
        self._remote_revision = None
        self._online = set()
        self._since = {}
        self._seen = OrderedDict()
        self._recent = {}
        self._last_active = None
        self._clear(0)

    def _clear(self, tick):
        if self.details:
            self.details.clear()
        self._begin = tick
        self._peak_output = self._peak_total = 0.
        self._delta = dict.fromkeys(FIELDS, 0)

    def _add(self, session, row, prior=None):
        # Track high-water marks per response. A corrected completion can add
        # tokens and cost, never another request or performance sample.
        cached = min(row.inputs, row.cached or 0)
        writes = min(row.writes, row.inputs - cached)
        values = (1, row.output, row.inputs, cached, writes, row.reasoning,
                  row.output if row.duration else 0, round(row.duration * 1000))
        if prior:
            if not prior.values or prior.values == values:
                return prior
            change = [max(0, new - old) for new, old in zip(values, prior.values)]
            if not any(change):
                return prior
            values = tuple(a + b for a, b in zip(prior.values, change))
            # A mirror may add cache or timing metadata to already counted tokens.
            delta = dict(zip(FIELDS, change))
            delta["cachedInput"] = min(delta["cachedInput"], delta["input"])
            delta["cacheWriteInput"] = min(delta["cacheWriteInput"], delta["input"] - delta["cachedInput"])
            delta["measuredOutput"] = min(delta["measuredOutput"], delta["output"])
        else:
            delta = dict(zip(FIELDS, values))
        amount = cost(row, session, self.details.table) if self.details and "cost" in self.details.fields else None
        previous = prior.amount if prior else 0
        for key, value in delta.items():
            self._delta[key] += value
        if self.details:
            self.details.add(session, row, delta,
                             None if amount is None else max(0, amount - previous))
        return Reported(row.end, values, max(previous, amount or 0))

    def _record(self, key, session, row, joined):
        prior = self._seen.get(key)
        # Only the parser can associate a provisional Claude request, Codex
        # ordinal or legacy counter with an exact response. Retire each alias once
        # so a returning mirror cannot claim another request.
        for digest in row.aliases:
            alias = (key[0], digest)
            provisional = self._seen.get(alias)
            if alias != key and not (provisional and provisional.retired):
                prior = prior or provisional
                self._seen[alias] = Reported(row.end, retired=True)
        if prior and prior.values is None:
            self._seen[key] = prior
            return
        if session.host in joined or row.end <= self._since[session.host]:
            self._seen[key] = Reported(row.end)
            return
        self._seen[key] = self._add(session, row, prior)

    def sample(self, activity, remote, now, tick=None, *, interval=5, heartbeat=50, prices=BUNDLED, max_models=16):
        tick = time.monotonic() if tick is None else tick
        active = {host: s for host, s in remote.items() if s.status == "online"}
        online = {None, *active}
        reset = self._last is None or not 0 <= tick - self._last <= 15
        if reset:
            self._online.clear()
            self._seen.clear()
            self._last_active = None
            self._clear(tick)
        self._last = tick
        if self.details:
            self.details.tick(now, prices)
        joined = online - self._online
        for host in joined:
            self._since[host] = now
        self._online = online
        sessions = list(activity.files.values())
        for state in active.values():
            sessions.extend(state.files.values())
        revisions = tuple((h, s.revision) for h, s in active.items())
        if reset or activity.summary is not self._local_summary or revisions != self._remote_revision:
            self._local_summary = activity.summary
            self._remote_revision = revisions
            if getattr(activity, "shared_scope", None) == (True, dict(revisions)):
                by_key = {s.key: s for s in sessions}
                records = {k: (by_key[key], row) for k, (key, row) in activity.day.window.items()}
                self._recent = activity.day.recent
            else:
                # Reporting always covers all configured devices. A filtered
                # meter must never narrow that scope.
                records = indexed_responses(sessions)
                self._recent = recent_responses(records.values())
            # The two-minute eligibility cutoff is not a replay deadline.
            # A late mirror may have a newer timestamp but the same response ID.
            # Keep recent IDs across windows and prune older ones under pressure.
            while len(self._seen) > 65_536 and next(iter(self._seen.values())).end < now - 120:
                self._seen.popitem(last=False)
            for key, (session, row) in records.items():
                if row.final and now - 120 <= row.end <= now + 1:
                    self._record(key, session, row, joined)
        rates = dict(generating=0, tools=0, active=0)
        output = total = estimated = 0.
        for s in live_sessions(sessions, now):
            phase = s.phase if s.last >= now - 300 else "idle"
            rates["active"] += 1
            if phase in ("generating", "tools"):
                rates[phase] += 1
            # The dashboard can retain its rolling 3 s history. Each report
            # starts at this run's first sample (or the host's rejoin time).
            since = self._since[s.host]
            rate, guess, _, _ = agent_rate(self._recent, s, phase, now, since=since)
            output += rate
            estimated += guess
            combined = agent_rate(self._recent, s, phase, now, total=True, since=since)[0]
            total += combined
            if self.details:
                self.details.agent(s, phase, rate, combined, guess, self._recent.get(s.identity, []), since)
        if self.details:
            self.details.finish_tick()
        output, total = min(output, 1e9), min(total, 1e9)
        self._peak_output = max(self._peak_output, output)
        self._peak_total = max(self._peak_total, total)
        live = dict(outputTokS=round(output, 1), totalTokS=round(total, 1),
                    estimatedShare=round(min(1., estimated/output), 3) if output else 0., agents=rates)
        # connected is local UI metadata. It is never part of a report.
        result = dict(connected=len(online), live=live)
        if rates["generating"] or rates["tools"] or output or any(self._delta.values()) or (self.details and self.details.calls):
            self._last_active = tick
        if self._last_active is None:
            self._clear(tick)
            return result
        quiet = tick - self._last_active
        elapsed = tick - self._begin
        if quiet >= 600 or elapsed >= (interval if quiet < 15 else max(interval, heartbeat)):
            result["frame"] = dict(windowMs=round(elapsed*1000),
                                   activity="leaving" if quiet >= 600 else "idle" if quiet >= 15 else "active",
                                   peak=dict(outputTokS=round(self._peak_output, 1),
                                             totalTokS=round(self._peak_total, 1)),
                                   delta=self._delta)
            if self.details:
                result["previewDetails"] = self.details.report(max_models)
            self._clear(tick)
            if quiet >= 600:
                self._last_active = None
        return result
