"""USD API equivalents, based on the MIT Agent Speed schema 2 price table.

The bundled catalogue and its origin are documented in
macOS/ThirdParty/AgentSpeed.txt. Downloads are public data, never executable.
"""
from __future__ import annotations

from datetime import date, datetime, timedelta, timezone
from functools import lru_cache
from http.client import HTTPException
import json
import math
from pathlib import Path
import re
import sys
import threading
import time
from typing import NamedTuple
from urllib.request import build_opener, HTTPSHandler, HTTPRedirectHandler, Request

from usage_common import atomic_write_json, ssl_context

PRICE_URLS = (
    "https://raw.githubusercontent.com/zoefix/agent-speed/main/spec/assets/prices-schema-2.json",
    "https://cdn.jsdelivr.net/gh/zoefix/agent-speed@main/spec/assets/prices-schema-2.json",
)
MAX_BYTES = 1024 * 1024
DAY = 24 * 60 * 60
MODES = ("standard", "fast", "ultrafast")
# Only use normalization rules shipped with the app. A downloaded table
# can update rates and aliases, but cannot change routing or reporting rules.
_directory = Path(sys.executable).resolve().parents[1] if getattr(sys, "frozen", False) else Path(__file__).parent
_bundle = json.loads((_directory / "model-prices.json").read_text(encoding="utf-8"))
PROVIDERS = frozenset(_bundle["providers"])
RULES = _bundle["normalize"]
LEGACY_CACHE_PROVIDERS = {"openai", "anthropic"}
FREE_RATES = {"input": 0, "output": 0}

FIELDS = {"input", "output", "cachedInput", "cacheWrite", "cacheWrite1h"}


def require(condition):
    if not condition:
        raise ValueError("Invalid price table")


def instant(value):
    require(isinstance(value, str) and re.fullmatch(r"\d{4}-\d\d-\d\d(?:T\d\d:\d\dZ)?", value))
    return datetime.fromisoformat(value.rstrip("Z")).replace(tzinfo=timezone.utc).timestamp()


def validate_rates(row, *, allow_off_peak=True):
    require(isinstance(row, dict))
    if "offPeak" in row:
        plan = row["offPeak"]
        require(allow_off_peak and isinstance(plan, dict))
        intervals = plan.get("peakUtc")
        require(isinstance(intervals, list) and intervals)
        ranges = []
        for interval in intervals:
            require(isinstance(interval, str) and re.fullmatch(
                r"(?:[01][0-9]|2[0-3]):[0-5][0-9]-(?:(?:[01][0-9]|2[0-3]):[0-5][0-9]|24:00)", interval))
            start, end = interval.split("-")
            require(start < end and all(end <= a or start >= b for a, b in ranges))
            ranges.append((start, end))
        weekdays = plan.get("peakWeekdays", list(range(1, 8)))
        require(isinstance(weekdays, list) and weekdays and all(type(d) is int and 1 <= d <= 7 for d in weekdays))
        dates = plan.get("offPeakDates", [])
        require(isinstance(dates, list))
        for day in dates:
            require(isinstance(day, str) and date.fromisoformat(day).isoformat() == day)
        validate_rates(plan, allow_off_peak=False)
    rates = row.get("prices")
    require(isinstance(rates, dict) and {"input", "output"} <= rates.keys() <= FIELDS)
    previous = 0
    tiers = row.get("tiers", [])
    require(isinstance(tiers, list))
    for tier in tiers:
        require(isinstance(tier, dict) and tier.keys() == rates.keys() | {"above"})
        above = tier["above"]
        require(type(above) is int and previous < above <= 1_000_000_000)
        previous = above
    for prices in [rates, *tiers]:
        for key in rates:
            value = prices[key]
            require(type(value) in (int, float) and 0 <= value <= 10000 and round(value, 6) == value)


def validate_schedule(row):
    validate_rates(row)
    periods = row.get("periods", [])
    require(isinstance(periods, list))
    ranges = []
    for period in periods:
        validate_rates(period)
        require("from" in period or "to" in period)
        start = instant(period["from"]) if "from" in period else -math.inf
        end = instant(period["to"]) if "to" in period else math.inf
        require(start < end and all(end <= a or start >= b for a, b in ranges))
        ranges.append((start, end))


def at_peak(plan, stamp):
    utc = datetime.fromtimestamp(stamp, timezone.utc)
    minute = utc.strftime("%H:%M")
    return (utc.isoweekday() in plan.get("peakWeekdays", range(1, 8))
            and utc.date().isoformat() not in plan.get("offPeakDates", ())
            and any(period[:5] <= minute < period[6:] for period in plan["peakUtc"]))


def model_candidates(model):
    """Exact IDs and aliases take precedence over every routing decoration."""
    key = " ".join(re.sub(r"\[[^\]]*\]", "", model).lower().split())
    yield key, "standard"
    if key.startswith("custom:"):
        key = re.sub(r"-[0-9]+$", "", key[7:]).strip(" -")
        yield key, "standard"
    if "/" in key:
        key = key.rsplit("/", 1)[-1]
        yield key, "standard"
    prefix, _, rest = key.partition(".")
    if prefix in RULES["bedrockRegions"] and rest.partition(".")[0] in RULES["bedrockVendors"]:
        key = rest
    if key.partition(".")[0] in RULES["bedrockVendors"] and "." in key:
        key = re.sub(r"-v[0-9]+(?::[0-9]+)?$", "", key.partition(".")[2])
    key = re.sub(r"@([0-9]{8})$", r"-\1", key).partition("@")[0]
    yield key, "standard"
    for suffix in RULES["freeSuffixes"]:
        if key.endswith(suffix) and len(key) > len(suffix):
            yield key[:-len(suffix)], "free"
            return
    while key.endswith(tuple(RULES["variantSuffixes"])):
        key = key.rsplit(":", 1)[0]
    yield key, "standard"
    for rule in RULES["rewrites"]:
        if key.startswith(rule["prefix"]):
            key = rule["to"] + key[len(rule["prefix"]):]
            yield key, "standard"
            break
    mode = "standard"
    if key.endswith(("-fast", "-ultrafast", "-superfast")):
        mode = "fast" if key.endswith("-fast") else "ultrafast"
        key = key.rsplit("-", 1)[0]
        yield key, mode
    if key.startswith(tuple(RULES["dateSuffixPrefixes"])):
        key = re.sub(r"-[0-9]{8}$", "", key)
        yield key, mode
    for rule in RULES["modifierSuffixes"]:
        if key.startswith(rule["prefix"]):
            while key.endswith(tuple(rule["suffixes"])):
                key = key.rsplit("-", 1)[0]
                yield key, mode
            break
    if key.startswith(tuple(RULES["dotHyphenPrefixes"])):
        yield key.replace(".", "-"), mode


def price_mode(model, tier, table=None):
    _, selected = (table or BUNDLED).match(model)
    mode = re.sub("[-_]", "", tier.strip().lower())
    if selected == "ultrafast" or mode in ("ultrafast", "superfast"):
        return "ultrafast"
    if selected == "fast" or mode in ("fast", "highspeed", "priority"):
        return "fast"
    return "standard"


class PriceTable:
    """A single immutable snapshot, shared by all requests in one meter scan."""
    def __init__(self, data):
        require(isinstance(data, dict) and data.get("schema") == 2 and
                data.get("currency") == "USD" and data.get("unit") == "perMillionTokens")
        require(type(data.get("version")) is int and 0 < data["version"] <= 2**31-1)
        require(isinstance(data.get("updated"), str))
        require(len(data["updated"]) == 10)
        date.fromisoformat(data["updated"])
        models = data.get("models")
        require(isinstance(models, list) and 0 < len(models) <= 2000)
        self.lookup = {}
        self.ids = set()
        supported = []
        for model in models:
            require(isinstance(model, dict) and isinstance(model.get("provider"), str))
            if model["provider"] not in PROVIDERS:
                continue
            require(isinstance(model.get("name"), str) and 0 < len(model["name"]) <= 128)
            require(model["name"].isprintable())
            require(isinstance(model.get("source"), str) and model["source"].startswith("https://"))
            aliases = model.get("aliases", [])
            require(isinstance(aliases, list))
            require(isinstance(model.get("id"), str) and re.fullmatch(r"[a-z0-9_.:-]{1,128}", model["id"]))
            for key in [model["id"], *aliases]:
                require(isinstance(key, str) and re.fullmatch(r"[a-z0-9_.:() -]{1,128}", key)
                        and key == " ".join(key.split()) and key not in self.lookup)
                self.lookup[key] = model
            self.ids.add(model["id"])
            if "free" in model:
                require(model["free"] is True and
                        not {"prices", "tiers", "periods", "offPeak", "fast", "ultrafast"}.intersection(model))
            else:
                validate_schedule(model)
                for mode in MODES[1:]:
                    if mode in model:
                        validate_schedule(model[mode])
            supported.append(model)
        require({m["provider"] for m in supported} == set(PROVIDERS))
        self.version = data["version"]
        self.updated = data["updated"]
        self.data = {key: data[key] for key in ("schema", "version", "updated", "currency", "unit")}
        self.data["models"] = supported

        self.match = lru_cache(maxsize=2048)(self._match)

    def _match(self, model):
        for key, mode in model_candidates(model):
            entry = self.lookup.get(key)
            if entry or mode == "free":
                return entry, mode
        return None, "standard"

    def resolve(self, model):
        return self.match(model)[0]

    def identity(self, model):
        entry = self.resolve(model)
        return (entry["provider"], entry["id"]) if entry else ("", model)

    def public_id(self, model: str, *, local_runtime=False) -> str:
        """METRICS 11.3: never send a route, alias, or unlisted deployment name."""
        if local_runtime and not model.strip().lower().endswith(tuple(RULES["cloudSuffixes"])):
            return "local"
        entry = self.resolve(model)
        if entry and re.fullmatch(r"[a-z0-9][a-z0-9._:-]{0,63}", entry["id"]):
            return entry["id"]
        return "unknown"

    def rates(self, model, mode, inputs, stamp, *, provider=""):
        entry, selected = self.match(model)
        if (selected == "free" or (entry and entry.get("free"))
                or (provider.strip().lower() in RULES["freeProviders"]
                    and not model.strip().lower().endswith(tuple(RULES["cloudSuffixes"])))):
            return FREE_RATES
        if not entry:
            return None
        row = entry if mode == "standard" else entry.get(mode)
        if row is None:
            return None
        for period in row.get("periods", ()):
            if "from" in period and stamp < instant(period["from"]):
                continue
            if "to" in period and stamp >= instant(period["to"]):
                continue
            row = period
            break
        if "offPeak" in row and not at_peak(row["offPeak"], stamp):
            row = row["offPeak"]
        result = row["prices"]
        for tier in row.get("tiers", ()):
            if inputs <= tier["above"]:
                break
            result = tier
        return result


BUNDLED = PriceTable(_bundle)


# Use the UTC announcement date for ChatGPT safety reviews, not a global API rate.
# https://help.openai.com/en/articles/11369540-using-codex-with-your-chatgpt-plan
# https://community.openai.com/t/28-days-of-quality-of-life-improvements-and-or-a-full-reset/1403525/17
FREE_REVIEW_FROM = instant("2026-10-06")


def review_period(model: str, stamp: float, chatgpt_review: bool) -> str:
    if not chatgpt_review or model not in ("codex-auto-review", "openai/codex-auto-review"):
        return ""
    return "before" if stamp < FREE_REVIEW_FROM else "free"


class CostParts(NamedTuple):
    input: float
    cacheRead: float
    output: float
    cacheWrite: float


def api_cost_parts(model: str, inputs: int, cached: int, output: int,
                   writes: int = 0, hour: int = 0, fast: bool = False, *,
                   tier: str = "", stamp: float | None = None, table: PriceTable = BUNDLED,
                   chatgpt_review: bool = False, provider: str = "") -> CostParts | None:
    stamp = time.time() if stamp is None else stamp
    period = review_period(model, stamp, chatgpt_review)
    if period:
        # A later catalogue price cannot establish the cost of older checks.
        return None if period == "before" else CostParts(0., 0., 0., 0.)
    mode = price_mode(model, tier or ("fast" if fast else ""), table)
    rates = table.rates(model, mode, inputs, stamp, provider=provider)
    if rates is None:
        return None
    cached = min(cached, inputs)
    writes = min(writes, inputs - cached)
    hour = min(hour, writes)
    base = rates["input"]
    write = rates.get("cacheWrite", base)
    return CostParts((inputs - cached - writes) * base / 1_000_000,
                     cached * rates.get("cachedInput", base) / 1_000_000,
                     output * rates["output"] / 1_000_000,
                     ((writes - hour) * write + hour * rates.get("cacheWrite1h", write)) / 1_000_000)


def api_estimate(model: str, inputs: int, cached: int, output: int,
                 writes: int = 0, hour: int = 0, fast: bool = False, **options) -> float | None:
    parts = api_cost_parts(model, inputs, cached, output, writes, hour, fast, **options)
    return sum(parts) if parts is not None else None


def response_cost(session, row, table):
    """Price the winning record only, using its recorded model and completion time."""
    return api_cost_parts(row.model, row.inputs, row.cached or 0, row.output, row.writes, row.hour_writes,
                          tier=row.tier, stamp=row.end, table=table, chatgpt_review=session.chatgpt_review,
                          provider="local" if getattr(session, "local_runtime", False) else "")


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def download(url):
    opener = build_opener(HTTPSHandler(context=ssl_context()), NoRedirect())
    request = Request(url, headers={"Accept": "application/json", "User-Agent": "Usage-Mac/price-table"})
    with opener.open(request, timeout=10) as response:
        raw = response.read(MAX_BYTES + 1)
    require(len(raw) <= MAX_BYTES)
    return json.loads(raw.decode("utf-8"))


class PriceStore:
    """Fetch at most daily unless explicitly requested. Never block the live reader."""
    def __init__(self, directory):
        self.path = directory / "model-prices-v2.json"
        self.lock = threading.Lock()
        self.table = BUNDLED
        self.checked = self.attempted = 0
        self.failed = False
        try:
            with self.path.open("rb") as f:
                raw = f.read(MAX_BYTES * 2 + 1)
            require(len(raw) <= MAX_BYTES * 2)
            saved = json.loads(raw.decode("utf-8"))
            require(isinstance(saved, dict))
            # Older builds cached a two-provider subset under the same schema
            # and version. Discard that cache and allow an immediate full sync.
            data = saved.get("table")
            if (isinstance(data, dict) and isinstance(data.get("models"), list)
                    and data["models"] and all(isinstance(m, dict) and isinstance(m.get("provider"), str)
                                               and m["provider"] in LEGACY_CACHE_PROVIDERS
                                               for m in data["models"])):
                return
            candidate = PriceTable(data)
            if candidate.version < BUNDLED.version:
                return
            self._validate_update(candidate)
            require(all(type(saved.get(k)) is int and 0 <= saved[k] <= time.time() for k in ("checked","attempted")))
            if candidate.version > BUNDLED.version:
                self.table = candidate
            self.checked, self.attempted = saved["checked"], saved["attempted"]
            self.failed = saved.get("failed") is True
        except FileNotFoundError:
            pass
        except (OSError, ValueError, OverflowError, RecursionError):
            self.failed = True

    def _validate_update(self, candidate):
        require(candidate.version >= self.table.version and candidate.updated >= self.table.updated)
        require(date.fromisoformat(candidate.updated) <= datetime.now(timezone.utc).date() + timedelta(days=2))
        require(self.table.ids <= candidate.ids)
        for key in self.table.ids:
            old, new = self.table.lookup[key], candidate.lookup[key]
            require(old["provider"] == new["provider"])
            require(all(mode not in old or mode in new for mode in MODES[1:]))
        # Only persist content that also round-trips through the JSON pipe.
        serialized = json.dumps(candidate.data, allow_nan=False, ensure_ascii=False, indent=2)
        require(len(serialized.encode("utf-8")) <= MAX_BYTES)

    def report(self, *, refresh=False, force=False):
        with self.lock:
            now = int(time.time())
            due = not self.attempted or not 0 <= now - self.attempted < DAY
            if force or (refresh and due):
                self._sync(now)
            return dict(self.table.data, checked=self.checked, attempted=self.attempted,
                        failed=self.failed, bundled=self.table is BUNDLED)

    def _sync(self, now):
        self.attempted = now
        candidate = None
        for url in PRICE_URLS:
            try:
                new = PriceTable(download(url))
                self._validate_update(new)
                candidate = new if new.version > self.table.version else self.table
                break
            except (OSError, HTTPException, ValueError, OverflowError, RecursionError):
                continue
        self.failed = candidate is None
        try:
            atomic_write_json(self.path, dict(table=(candidate or self.table).data, attempted=now,
                              checked=self.checked if self.failed else now, failed=self.failed))
        except OSError:
            self.failed = True
            return
        if candidate is not None:
            self.table = candidate
            self.checked = now
