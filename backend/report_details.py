"""Optional window statistics for local previews and confirmed reports. No I/O.

Inputs have already passed the all-device deduplication and run baseline.
The only strings emitted are fixed categories and canonical catalogue IDs.
"""
from __future__ import annotations

from bisect import bisect_left, bisect_right
from collections import Counter, defaultdict
from math import ceil, floor, log

from local_performance import performance
from local_prices import price_mode, response_cost

SOURCES = {"codex": "codex", "claude": "claudeCode", "desktop": "claudeDesktop"}
SECTIONS = frozenset(("sources", "models", "harness", "acceleration", "effort", "performance", "cost", "quotas"))
FIELDS = ("requests", "output", "input", "cachedInput", "cacheWriteInput", "reasoning",
          "measuredOutput", "measuredMs")
MODEL_FIELDS = ("requests", "output", "measuredOutput", "measuredMs")
PERF_FIELDS = ("n", "outputSum", "durationMsSum", "reasonN", "reasonOutput", "reasonDurationMsSum",
               "cacheN", "cacheInput", "cacheCached", "toolN", "toolLnSum", "toolFailed", "activeMs")
EDGES = [ceil(100 * 2 ** (j / 4)) for j in range(1, 64)]
EFFORTS = frozenset(("minimal", "low", "medium", "high", "xhigh", "max", "ultra", "persistent", "none"))


def selection(raw):
    if not isinstance(raw, list):
        return frozenset()
    fields = SECTIONS.intersection(v for v in raw if isinstance(v, str))
    return fields if "models" in fields else fields.intersection(("sources", "cost", "quotas"))


def rounded(value, places=0):
    factor = 10 ** places
    n = floor(value * factor + .5)
    return n / factor if places else n


def micro(value):
    return rounded(value * 1_000_000)


def cost(row, session, table):
    parts = response_cost(session, row, table)
    if parts is None:
        return None
    # Round once per request, before grouping. All v1 cost deltas must
    # reconcile exactly, including sub-cent charges folded into "other".
    return (sum(round(amount * 10**12) for amount in parts) + 500_000) // 1_000_000


def counters(values, fields):
    return {field: values[field] for field in fields}


def modes(row, fields, table):
    if "acceleration" in fields:
        tier = row.tier.lower().replace("-", "").replace("_", "")
        value = price_mode(row.model, row.tier, table)
        if value == "standard" and tier not in ("standard", "default", "normal", "auto"):
            yield "serviceTier", "unknown", "unknown"
        else:
            yield "serviceTier", value, "recorded" if row.recorded_tier else "selected"
    if "effort" in fields:
        effort = row.effort.lower()
        if effort in EFFORTS:
            yield "effort", effort, "recorded"
        else:
            yield "effort", "unknown", "unknown"


def score(values):
    live = [v for active, v, _ in values if active and v is not None]
    resting = [v for active, v, _ in values if not active and v is not None]
    result = max(live or resting, default=None)
    return dict(score=min(10_000_000, rounded(result)) if result is not None else None,
                form="live" if live else "resting" if resting else "none",
                thinkingTokS=rounded(sum(v for _, _, v in values), 1))


class Details:
    def __init__(self, fields):
        self.fields = fields
        self.tools = {}
        self.covered = {}
        self.clear()

    def clear(self):
        self.delta = defaultdict(Counter)
        self.usage = defaultdict(Counter)
        self.mode = defaultdict(Counter)
        self.stats = defaultdict(Counter)
        self.bins = defaultdict(Counter)
        self.peak_cost = 0.
        self.responses = self.calls = 0

    def tick(self, now, table):
        self.table = table
        self.now = now
        self.live = defaultdict(Counter)
        self.generating = Counter()
        self.scores = defaultdict(list)
        self.tools = {k: t for k, t in self.tools.items() if t >= now - 120}
        # Tools can run for 900s and arrive 120s late. Keep overlap across
        # report windows, including gaps a later, out-of-order event can fill.
        cutoff = (now - 1020) * 1000
        for key, spans in list(self.covered.items()):
            if spans[-1][1] < cutoff:
                del self.covered[key]
            elif spans[0][1] < cutoff:
                self.covered[key] = [span for span in spans if span[1] >= cutoff]

    def _interval(self, agent, key, end, duration):
        if duration <= 0:
            return
        stop = rounded(end * 1000)
        start = stop - duration
        spans = self.covered.setdefault((agent, key), [])
        first = bisect_left(spans, (start,))
        if first and spans[first - 1][1] >= start:
            first -= 1
        last = first
        covered = 0
        while last < len(spans) and spans[last][0] <= stop:
            left, right = spans[last]
            start, stop = min(left, start), max(right, stop)
            covered += right - left
            last += 1
        spans[first:last] = [(start, stop)]
        self.stats[key]["activeMs"] += stop - start - covered

    def _model_key(self, session, model):
        name = self.table.public_id(model, local_runtime=getattr(session, "local_runtime", False))
        return name, SOURCES[session.source]

    def add(self, session, row, delta, amount):
        source = SOURCES[session.source]
        by_source = self.delta[source]
        by_source.update(delta)
        if "cost" in self.fields:
            by_source["unknown"] += int(amount is None) * delta["requests"]
            by_source["microUsd"] += amount or 0
        if "models" not in self.fields:
            return
        key = self._model_key(session, row.model)
        measured = counters(delta, MODEL_FIELDS)
        self.usage[key].update(measured)
        if "cost" in self.fields:
            self.usage[key]["microUsd"] += amount or 0
        for mode in modes(row, self.fields, self.table):
            self.mode[key, mode].update(measured)
        if not delta["requests"] or "performance" not in self.fields or not row.duration or self.responses >= 100_000:
            return
        self.responses += 1
        ms = delta["measuredMs"]
        stats = self.stats[key]
        stats.update(n=1, outputSum=row.output, durationMsSum=ms)
        if row.first and row.start <= row.first <= row.finished:
            self.bins[key][bisect_right(EDGES, rounded((row.first - row.start) * 1000))] += 1
        if min(row.reasoning, row.output) > 0:
            stats.update(reasonN=1, reasonOutput=min(row.reasoning, row.output), reasonDurationMsSum=ms)
        if row.inputs and row.cached is not None:
            stats.update(cacheN=1, cacheInput=row.inputs, cacheCached=min(row.cached, row.inputs))
        self._interval(session.identity, key, row.finished, ms)

    def _tools(self, session, rows, since):
        occurrences = Counter()
        for tool in session.tools.calls.values():
            if tool.end is None or not max(since, self.now - 120) < tool.end <= self.now or not 0 <= tool.end-tool.start <= 900:
                continue
            times = tool.start, tool.end
            occurrences[times] += 1
            identity = session.identity, times, occurrences[times]
            if identity in self.tools:
                continue
            self.tools[identity] = tool.end
            if self.calls >= 100_000:
                continue
            self.calls += 1
            previous = next((r for r in rows if r.finished <= tool.start), None)
            model = previous.model if previous else session.model
            key = self._model_key(session, model)
            duration = rounded((tool.end - tool.start) * 1000)
            self.stats[key].update(toolN=1, toolLnSum=log(max(50, duration)), toolFailed=int(tool.failed is True))
            self._interval(session.identity, key, tool.end, duration)

    def agent(self, session, phase, rate, total, guess, rows, since):
        source = SOURCES[session.source]
        live = self.live[source]
        live.update(active=1, generating=int(phase == "generating"), tools=int(phase == "tools"),
                    output=rate, total=total, guess=guess)
        key = self._model_key(session, session.model)
        if phase == "generating":
            self.generating[key] += 1
        thinking = 0.
        if "cost" in self.fields or "performance" in self.fields:
            cutoff = max(since, self.now - 3)
            for row in rows:
                if row.finished <= cutoff:
                    break
                overlap = max(0., min(self.now, row.finished) - max(cutoff, row.finished - row.duration))
                weight = overlap / (3 * row.duration)
                thinking += min(row.reasoning, row.output) * weight
                if "cost" in self.fields:
                    parts = response_cost(session, row, self.table)
                    if parts is not None:
                        live.update(usd=sum(parts) * weight, known=row.output * weight)
        if "performance" in self.fields:
            self._tools(session, rows, since)
            self.scores[key].append((phase != "idle" or rate > 0,
                                     performance(rows, session.tools, self.now).get("score"), thinking))

    def finish_tick(self):
        self.peak_cost = max(self.peak_cost, sum(row["usd"] for row in self.live.values()))

    @staticmethod
    def _cost(live, delta):
        return dict(liveMicroUsdPerSecond=micro(live["usd"]), deltaMicroUsd=delta["microUsd"],
                    knownShare=rounded(min(1., live["known"] / live["output"]), 3) if live["output"] else 1.,
                    unpricedRequests=delta["unknown"])

    def _sources(self):
        for source in SOURCES.values():
            live, delta = self.live[source], self.delta[source]
            if not (live["generating"] or live["tools"] or live["total"] or any(delta.values())):
                continue
            row = dict(source=source, agents=counters(live, ("generating", "tools", "active")),
                       live=dict(outputTokS=rounded(live["output"], 1), totalTokS=rounded(live["total"], 1),
                                 estimatedShare=rounded(min(1., live["guess"]/live["output"]), 3) if live["output"] else 0.),
                       delta=counters(delta, FIELDS))
            if "cost" in self.fields:
                row["cost"] = self._cost(live, delta)
            yield row

    def _models(self, limit):
        keys = set(self.usage) | set(self.generating) | set(self.stats)
        keys.update(key for key, scores in self.scores.items() if any(v[0] for v in scores))
        totals = Counter()
        for key in keys:
            totals[key[0]] += self.usage[key]["output"]
        names = sorted(totals, key=lambda name: (-totals[name], name))
        mapping = {name: ("other" if len(names) > limit and i >= limit - 1 else name)
                   for i, name in enumerate(names)}
        groups = defaultdict(list)
        for key in sorted(keys):
            groups[mapping[key[0]]].append(key)
        combined_modes = defaultdict(Counter)
        for ((name, source), mode), values in self.mode.items():
            combined_modes[mapping[name], source, mode].update(values)
        for name in dict.fromkeys(mapping.values()):
            members = groups[name]
            sources = [s for s in SOURCES.values() if any(k[1] == s for k in members)]
            usage = sum((self.usage[k] for k in members), Counter())
            row = dict(id=name, sources=sources, generating=sum(self.generating[k] for k in members),
                       **counters(usage, MODEL_FIELDS))
            if "cost" in self.fields:
                row["deltaMicroUsd"] = usage["microUsd"]
            if "harness" in self.fields:
                row["harnessRequests"] = [dict(source=s, requests=n) for s in sources
                    if (n := sum(self.usage[k]["requests"] for k in members if k[1] == s))]
            if "effort" in self.fields or "acceleration" in self.fields:
                row["modeUsage"] = [dict(source=s, kind=kind, mode=mode, evidence=evidence, **counters(v, MODEL_FIELDS))
                    for (model, s, (kind, mode, evidence)), v in sorted(combined_modes.items()) if model == name]
            if "performance" in self.fields:
                row["perfScore"] = score([item for k, values in self.scores.items()
                                          if mapping.get(k[0]) == name for item in values])
                row["perfStats"] = []
                for s in sources:
                    subset = [k for k in members if k[1] == s]
                    stats = sum((self.stats[k] for k in subset), Counter())
                    if stats["n"] + stats["toolN"]:
                        bins = sum((self.bins[k] for k in subset), Counter())
                        values = counters(stats, PERF_FIELDS)
                        values["toolLnSum"] = rounded(values["toolLnSum"], 6)
                        row["perfStats"].append(dict(source=s, latencyBins=sorted(bins.items()), **values))
            yield row

    def report(self, max_models=16):
        result = {}
        if "sources" in self.fields:
            result["sources"] = list(self._sources())
        if "models" in self.fields and max_models > 0:
            result["models"] = list(self._models(min(max_models, 16)))
        if "cost" in self.fields:
            result["cost"] = dict(self._cost(sum(self.live.values(), Counter()), sum(self.delta.values(), Counter())),
                                  peakMicroUsdPerSecond=micro(self.peak_cost), priceVersion=self.table.version)
        if "performance" in self.fields and max_models > 0:
            result["perfScore"] = score([v for group in self.scores.values() for v in group])
        return result
