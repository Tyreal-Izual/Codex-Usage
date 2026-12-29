"""On-demand local subscription windows. These are API equivalents, never invoices.

Observation windows and percentage resolution follow Agent Speed QUOTAS §10.
The lightweight estimator here uses one proportional sample per reset period.
"""
from __future__ import annotations

from bisect import bisect_left, bisect_right
from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import datetime
import hashlib
import hmac
import json
import math
from pathlib import Path
import re
from statistics import median
import time

from activity_reader import Session, TranscriptReader, label, obj
from local_activity import source_family, unique_responses
from local_prices import api_estimate

DAY = 86400
WINDOWS = (5 * 3600, 7 * DAY)
LOOKBACK = 14 * DAY


def report_tag(source, home, install, markers):
    """Agent Speed QUOTAS 10.1. Only the service-specific tag leaves this helper."""
    if not isinstance(install, str) or not re.fullmatch(r"[0-9a-f]{64}", install):
        return None
    if source == "codex":
        path = home / "auth.json"
        client = "codex"
    else:
        path = home / ".claude.json"
        if home == Path.home() / ".claude" and not path.is_file():
            path = Path.home() / ".claude.json"
        client = "claudeCode"
    identity = None
    try:
        with path.open("rb") as f:
            config = obj(json.loads(f.read(4 * 1024 * 1024)))
        if source == "codex":
            account = obj(config.get("tokens")).get("account_id")
            if isinstance(account, str) and account.strip():
                if markers and hash(account.strip()) not in markers:
                    return None
                identity = "codex:" + account.strip()
        else:
            profile = obj(config.get("oauthAccount"))
            org, user = profile.get("organizationUuid"), profile.get("accountUuid")
            if all(isinstance(v, str) and v.strip() for v in (org, user)):
                identity = "claudeCode:" + org.strip().lower() + ":" + user.strip().lower()
    except (OSError, ValueError, RecursionError):
        pass
    if not identity:
        identity = f"pair:{install}:local:{client}"
    salt = hashlib.sha256(b"agent-speed quota account v1").digest()
    key = hmac.digest(salt, identity.encode(), "sha256")[:8].hex()
    domain = b"agent-speed quota account|https://speed-api.codexradar.com"
    return hmac.digest(domain, key.encode(), "sha256")[:8].hex()


def number(value):
    return type(value) in (int, float) and math.isfinite(value)


@dataclass(frozen=True)
class Observation:
    reset: float
    at: float
    used: float
    plan: str

    @classmethod
    def parse(cls, reset, at, used, plan, seconds):
        if (all(number(v) for v in (reset, at, used, seconds)) and seconds in WINDOWS
                and reset - seconds <= at < reset and 0 <= used <= 100):
            return cls(reset, at, used, label(plan).lower())


class QuotaSession(Session):
    usage_only = True

    def __init__(self, *args):
        super().__init__(*args)
        self.observations = {}
        self.account_marker = None

    def codex(self, row, stamp):
        payload = obj(row.get("payload"))
        if row.get("type") == "session_meta" and not self.created:
            account = payload.get("creator_account_id")
            if isinstance(account, str) and account.strip():
                # Process-local comparison only. Neither the ID nor the marker leaves this reader.
                self.account_marker = hash(account.strip())
        if row.get("type") == "event_msg" and payload.get("type") == "token_count":
            limits = obj(payload.get("rate_limits"))
            if limits.get("limit_id") in (None, "codex") and stamp >= self.midnight:
                for name in ("primary", "secondary"):
                    item = obj(limits.get(name))
                    minutes = item.get("window_minutes")
                    if minutes not in (300, 10080):
                        continue
                    seconds = int(minutes * 60)
                    point = Observation.parse(item.get("resets_at"), stamp, item.get("used_percent"),
                                              limits.get("plan_type"), seconds)
                    if point:
                        key = seconds, point.plan, point.reset
                        if key not in self.observations or point.at > self.observations[key].at:
                            self.observations[key] = point
        super().codex(row, stamp)


@dataclass(frozen=True)
class Spend:
    requests: int
    unknown: int
    cost: float


class Ledger:
    def __init__(self, entries, unfinished=()):
        self.unfinished = sorted(unfinished)
        self.ends = []
        self.cost = [0.]
        self.unknown = [0]
        for stamp, amount in sorted(entries, key=lambda pair: pair[0]):
            self.ends.append(stamp)
            self.cost.append(self.cost[-1] + (amount or 0))
            self.unknown.append(self.unknown[-1] + (amount is None))

    def between(self, start, through):
        i, j = bisect_left(self.ends, start), bisect_right(self.ends, through)
        return Spend(j-i, self.unknown[j]-self.unknown[i], self.cost[j]-self.cost[i])


def estimate(ledger, point, seconds, observations, now, incomplete):
    start = point.reset - seconds
    if not start <= now < point.reset or point.at > now + 60:
        return {}
    spend = ledger.between(start, now)
    pending = bisect_right(ledger.unfinished, now) - bisect_left(ledger.unfinished, start)
    incomplete = incomplete or pending > 0
    result = dict(reset=point.reset, requests=spend.requests, cost=spend.cost,
                  unknown=spend.unknown, unfinished=pending, incomplete=incomplete, periods=0)
    # Align the numerator to the vendor's snapshot. Charges since then are
    # visible in spend but must not inflate the inferred denominator.
    candidates = [point]
    for prior in observations:
        if (point.plan and prior.plan == point.plan and start - 7 * DAY <= prior.reset <= start + 120
                and prior.reset - seconds >= now - LOOKBACK and prior.at <= now):
            candidates.append(prior)
    estimates = []
    resets = []
    for sample in sorted(candidates, key=lambda p: -p.at):
        if any(abs(sample.reset - reset) <= 120 for reset in resets):
            continue
        p = sample.used
        resolution = 1 if p == int(p) else (0.1 if round(p, 1) == p else 0.01)
        if p <= resolution or p >= 100:
            continue
        observed = ledger.between(sample.reset - seconds, min(now, sample.at))
        if observed.cost <= 0 or observed.unknown * 5 > observed.requests:
            continue
        # Vendor percentages are rounded. This interval describes rounding
        # sensitivity only. Other machines may account for unobserved spend.
        estimates.append((observed.cost * 100 / p, observed.cost * 100 / (p + resolution),
                          observed.cost * 100 / (p - resolution), observed.unknown))
        resets.append(sample.reset)
    if not estimates:
        return result
    cap = median(x[0] for x in estimates)
    low = min(x[1] for x in estimates)
    high = max(x[2] for x in estimates)
    if cap < spend.cost or not math.isfinite(high):
        return result
    count = len(estimates)
    partial = incomplete or spend.unknown or any(e[3] for e in estimates)
    confidence = "medium" if count >= 3 and high < low * 1.5 and not partial else "low"
    result.update(cap=cap, low=low, high=high, periods=count, confidence=confidence)
    # A single observation divided by its own percentage cannot independently
    # measure the rest of the account. Only compare with independent history.
    if any(abs(reset - point.reset) > 120 for reset in resets) and 0 < point.used < 100:
        observed = ledger.between(start, min(point.at, now))
        account = cap * point.used / 100
        if account >= observed.cost > 0 and not partial:
            result.update(account=account, coverage=observed.cost / account)
    return result


class QuotaUsage(TranscriptReader):
    session_type = QuotaSession

    def __init__(self, codex, claude):
        super().__init__(codex, claude)
        self.homes = {"codex": codex, "claude": claude}
        self.history = {}
        self.accounts = frozenset()
        self.version = None
        self.model_spend = None

    def report(self, windows, enabled, prices, now=None, *, preview=False, report_install=None):
        now = time.time() if now is None else now
        if not isinstance(windows, list) or len(windows) > 4:
            raise ValueError("Invalid subscription windows")
        requests = {}
        for item in windows:
            row = obj(item)
            provider, seconds = row.get("source"), row.get("seconds")
            if provider not in ("codex", "claude") or provider not in enabled or seconds not in WINDOWS:
                continue
            point = Observation.parse(row.get("reset"), row.get("at"), row.get("used"), row.get("plan"), seconds)
            if point and now < point.reset <= now + seconds and point.at <= now + 60:
                requests[provider, int(seconds)] = point
        if not requests:
            return {}
        # A stable day boundary lets the scanner reuse offsets across menu visits.
        floor = datetime.fromtimestamp(now).replace(hour=0, minute=0, second=0, microsecond=0).timestamp() - LOOKBACK
        self.scan(frozenset(provider for provider, _ in requests), now, floor)
        accounts = frozenset(s.account_marker for s in self.files.values() if s.account_marker is not None)
        if accounts != self.accounts:
            self.history = {k: p for k, p in self.history.items() if k[0] != "codex"}
            self.accounts = accounts
        if self.summary is None or self.version != prices.version or (preview and self.model_spend is None):
            self.model_spend = defaultdict(list) if preview else None
            entries = defaultdict(list)
            unfinished = defaultdict(list)
            for session, r in unique_responses(self.files.values()):
                if r.end < floor:
                    continue
                source = source_family(session.source)
                provider = {"codex": "openai", "claude": "anthropic"}.get(source)
                entry, mode = prices.match(r.model)
                # The client may route a request to a different vendor. Its
                # API equivalent is not spend on the client's subscription.
                if (not provider or session.local_runtime or mode == "free"
                        or entry and (entry["provider"] != provider or entry.get("free"))):
                    continue
                if not r.final:
                    unfinished[source].append(r.end)
                    continue
                amount = api_estimate(r.model, r.inputs, r.cached or 0, r.output, r.writes, r.hour_writes,
                                      tier=r.tier, stamp=r.end, table=prices, chatgpt_review=session.chatgpt_review)
                entries[source].append((r.end, amount))
                if preview and amount:
                    self.model_spend[source].append((r.end, prices.public_id(r.model), amount))
            self.summary = {s: Ledger(entries[s], unfinished[s]) for s in ("codex", "claude")}
            self.version = prices.version
        self.history = {k: p for k, p in self.history.items() if p.reset >= floor}
        for session in self.files.values():
            for (seconds, plan, reset), point in session.observations.items():
                key = "codex", seconds, plan, reset
                if key not in self.history or self.history[key].at < point.at:
                    self.history[key] = point
        output = {}
        tags = {}
        for (source, seconds), point in requests.items():
            self.history[source, seconds, point.plan, point.reset] = point
            candidates = [p for (s, duration, _, _), p in self.history.items() if s == source and seconds == duration]
            result = estimate(self.summary[source], point, seconds, candidates, now, self.skipped > 0)
            if source == "codex" and len(accounts) > 1:
                # Do not infer a single subscription cap from multiple accounts.
                result = dict(reset=point.reset, multipleAccounts=True)
            elif source != "codex" or not accounts:
                if "confidence" in result:
                    result["confidence"] = "low"
                result.pop("coverage", None)
                result.pop("account", None)
            if preview and "cost" in result:
                if report_install is not None:
                    if source not in tags:
                        tags[source] = report_tag(source, self.homes[source], report_install, accounts)
                    if tags[source]:
                        result["reportTag"] = tags[source]
                result["observedCost"] = self.summary[source].between(
                    point.reset - seconds, min(point.at, now)).cost
                result["priceVersion"] = prices.version
                mix = Counter()
                for stamp, model, amount in self.model_spend[source]:
                    if point.reset - seconds <= stamp <= now:
                        mix[model] += amount
                total = sum(mix.values())
                result["mix"] = [dict(model=name, share=round(value / total, 3))
                                 for name, value in mix.most_common(3)]
            output[f"{source}-{seconds}"] = result
        return output
