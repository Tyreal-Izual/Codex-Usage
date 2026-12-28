"""All-device report windows with independently selected optional breakdowns."""
from __future__ import annotations

import time
from collections import OrderedDict

from local_activity import agent_rate, indexed_responses, live_sessions, recent_responses, response_identity

from local_prices import BUNDLED
from report_details import Details, FIELDS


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

    def _add(self, session, row):
        # Final-only accounting keeps measuredOutput <= output for streaming updates.
        cached = min(row.inputs, row.cached or 0)
        writes = min(row.writes, row.inputs - cached)
        values = (1, row.output, row.inputs, cached, writes, row.reasoning,
                  row.output if row.duration else 0, round(row.duration * 1000))
        for key, value in zip(FIELDS, values):
            self._delta[key] += value
        if self.details:
            self.details.add(session, row, dict(zip(FIELDS, values)))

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
            while len(self._seen) > 65_536 and next(iter(self._seen.values()))[0] < now - 120:
                self._seen.popitem(last=False)
            for key, (session, row) in records.items():
                if not row.final or row.end < now - 120 or row.end > now + 1 or key in self._seen:
                    continue
                self._seen[key] = (row.end, row.inputs, row.output)
                if session.host in joined or row.end <= self._since[session.host]:
                    continue
                # A precise Codex ID can replace a legacy counter across two polls.
                if session.source == "codex":
                    replaced = False
                    for old in session.replaced_legacy:
                        original = response_identity(session, old)
                        prior = self._seen.get(original)
                        if (prior and abs(prior[0] - row.end) <= 1
                                and prior[1:] == (row.inputs, row.output)):
                            # Retain a tombstone if only the old archive returns.
                            self._seen[original] = (prior[0], None, None)
                            replaced = True
                            break
                    if replaced:
                        continue
                self._add(session, row)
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
        if rates["generating"] or rates["tools"] or output or self._delta["requests"] or (self.details and self.details.calls):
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
