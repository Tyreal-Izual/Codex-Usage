"""USD API equivalents, based on the MIT Agent Speed schema 2 price table.

The bundled OpenAI/Anthropic subset and its origin are documented in
macOS/ThirdParty/AgentSpeed.txt. Downloads are public data, never executable.
"""
from __future__ import annotations

from datetime import date, datetime, timedelta, timezone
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
PROVIDERS = ("openai", "anthropic")
FIELDS = {"input", "output", "cachedInput", "cacheWrite", "cacheWrite1h"}


def require(condition):
    if not condition:
        raise ValueError("Invalid price table")


def instant(value):
    require(isinstance(value, str) and re.fullmatch(r"\d{4}-\d\d-\d\d(?:T\d\d:\d\dZ)?", value))
    return datetime.fromisoformat(value.rstrip("Z")).replace(tzinfo=timezone.utc).timestamp()


def validate_rates(row):
    require(isinstance(row, dict) and "offPeak" not in row)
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


def price_mode(model, tier):
    key = model.lower().split("/")[-1]
    mode = re.sub("[-_]", "", tier.strip().lower())
    if key.endswith(("-ultrafast", "-superfast")) or mode in ("ultrafast", "superfast"):
        return "ultrafast"
    if key.endswith("-fast") or mode in ("fast", "highspeed", "priority"):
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
            for key in [model.get("id"), *aliases]:
                require(isinstance(key, str) and re.fullmatch(r"[a-z0-9_.:-]{1,128}", key)
                        and key not in self.lookup)
                self.lookup[key] = model
            self.ids.add(model["id"])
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

    def resolve(self, model):
        """Strip known routing decorations only. Never match a model by prefix."""
        key = model.strip().lower().split("/")[-1]
        if key in self.lookup:
            return self.lookup[key]
        key = re.sub(r"-(?:fast|ultrafast|superfast)$", "", key)
        key = re.sub(r"(?::(?:nitro|exacto|thinking))+$", "", key)
        key = re.sub(r"^(?:(?:global|us|eu|apac)\.)?anthropic\.(?=claude-)", "", key)
        key = re.sub(r"^duo-chat-(?=sonnet-|opus-|haiku-)", "claude-", key)
        if key.startswith("claude-"):
            key = re.sub(r"(?:\[1m\]|@default|-v\d+(?::\d+)?|-thinking-(?:low|medium|high|max)|-off)$", "", key)
            key = re.sub(r"(?<=\d)\.(?=\d)", "-", key)
        return self.lookup.get(key) or self.lookup.get(re.sub(r"-\d{4}-?\d{2}-?\d{2}$", "", key))

    def public_id(self, model: str) -> str:
        """Only canonical catalogue IDs are eligible for a local report preview."""
        entry = self.resolve(model)
        if entry and re.fullmatch(r"[a-z0-9][a-z0-9._:-]{0,63}", entry["id"]):
            return entry["id"]
        return "unknown"

    def rates(self, model, mode, inputs, stamp):
        entry = self.resolve(model)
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
        result = row["prices"]
        for tier in row.get("tiers", ()):
            if inputs <= tier["above"]:
                break
            result = tier
        return result


_directory = Path(sys.executable).resolve().parents[1] if getattr(sys, "frozen", False) else Path(__file__).parent
BUNDLED = PriceTable(json.loads((_directory / "model-prices.json").read_text(encoding="utf-8")))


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
                   chatgpt_review: bool = False) -> CostParts | None:
    stamp = time.time() if stamp is None else stamp
    period = review_period(model, stamp, chatgpt_review)
    if period:
        # A later catalogue price cannot establish the cost of older checks.
        return None if period == "before" else CostParts(0., 0., 0., 0.)
    mode = price_mode(model, tier or ("fast" if fast else ""))
    rates = table.rates(model, mode, inputs, stamp)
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
            candidate = PriceTable(saved.get("table"))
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
