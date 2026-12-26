"""Private daily history grouped by Mac calendar day after cross-host deduplication."""
from __future__ import annotations

from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from bisect import bisect_right
from datetime import date, datetime
import json
import math
import threading
import time

from activity_reader import TranscriptReader, fingerprint
from history_worker import HistorySession
from local_activity import unique_responses
from local_prices import api_estimate, review_period
from ssh_history import HostHistory
from usage_common import atomic_write_json


class TrafficDays:
    """Persist only sampled byte deltas. Never infer traffic for unobserved days."""
    def __init__(self, cache_dir):
        self.path = cache_dir / "daily-traffic-v1.json"
        self.lock = threading.Lock()
        self.last_write = 0.
        self.dirty = self.failed = False
        self.days = None

    def _load(self):
        if self.days is not None:
            return
        self.days = {}
        try:
            stored = json.loads(self.path.read_bytes())
            for key, row in stored.items():
                if (date.fromisoformat(key).isoformat() == key and isinstance(row, dict) and row
                        and all(k in ("codex", "claude") and type(n) is list and len(n) == 2 and
                                all(type(x) is int and x >= 0 for x in n) for k, n in row.items())):
                    self.days[key] = row
        except FileNotFoundError:
            pass
        except (OSError, ValueError, TypeError, AttributeError):
            self.failed = True

    def record(self, delta, sample_time, day=None):
        if not delta:
            return
        with self.lock:
            self._load()
            stamp = day or date.today()
            row = self.days.setdefault(stamp.isoformat(), {})
            for source, (down, up) in delta.items():
                pair = row.setdefault(source, [0, 0])
                pair[0] += int(down)
                pair[1] += int(up)
            self.dirty = True
            if not self.last_write or sample_time - self.last_write >= 30:
                self.last_write = sample_time
                self._flush()

    def _flush(self):
        if not self.dirty:
            return
        if len(self.days) > 740:
            self.days = {k: self.days[k] for k in sorted(self.days)[-740:]}
        try:
            atomic_write_json(self.path, self.days)
            self.dirty = self.failed = False
        except OSError:
            self.failed = True

    def flush(self):
        with self.lock:
            self._flush()

    def snapshot(self, sources):
        with self.lock:
            self._load()
            return {day: {s: list(pair) for s, pair in row.items() if s in sources}
                    for day, row in self.days.items() if sources.intersection(row)}


def _counts():
    return dict(requests=0, inputs=0, output=0, timedOutput=0, seconds=0., cost=0., unknown=0)


class UsageHistory(TranscriptReader):
    session_type = HistorySession

    def __init__(self, codex, claude, cache_dir):
        super().__init__(codex, claude)
        self.traffic = TrafficDays(cache_dir)
        self.path = cache_dir / "usage-history-v1.json"
        self.identity = fingerprint(json.dumps([str(codex), str(claude)]))
        self.version = None
        self.saved_at = {}
        self.remote = {}
        self.cache_error = False

    def cache_path(self, hosts, local):
        if local and not hosts:
            return self.path
        scope = fingerprint(json.dumps([self.identity, local, sorted(hosts)]))
        return self.path.with_name("usage-history-v1-" + scope + ".json")

    def cached(self, sources, first, *, hosts=(), local=True):
        """A provisional view on cold start. Recheck the logs before exporting."""
        try:
            path = self.cache_path(hosts, local)
            if path.stat().st_size > 8 * 1024 * 1024:
                return {}
            snapshot = json.loads(path.read_bytes())
            enabled = frozenset(sources).intersection(self.roots)
            if (snapshot["home"] != self.identity or snapshot["sources"] != sorted(enabled)
                    or snapshot["through"] != date.today().isoformat()
                    or snapshot["fromDate"] > first or not isinstance(snapshot["rows"], list)):
                return {}
            for row in snapshot["rows"]:
                if (not isinstance(row, dict) or set(row) - {"reviewPeriod"} != set(_counts()) | {"day", "model", "source"}
                        or row.get("reviewPeriod", "") not in ("", "before", "free")
                        or not isinstance(row["model"], str) or len(row["model"]) > 128
                        or row["source"] not in ("codex", "claude", "desktop")
                        or ("claude" if row["source"] == "desktop" else row["source"]) not in enabled
                        or date.fromisoformat(row["day"]).isoformat() != row["day"]
                        or any(type(row[k]) not in (int, float) or not 0 <= row[k] < 1e18 or
                               not math.isfinite(row[k]) for k in _counts())):
                    return {}
            if type(snapshot["updated"]) not in (int, float) or not 0 < snapshot["updated"] <= time.time():
                return {}
            states = {}
            for host in hosts:
                saved = snapshot.get("devices", {}).get(fingerprint(host), {})
                if saved.get("state") in ("missing", "cached"):
                    synced = saved.get("synced")
                    if synced is not None and (type(synced) not in (int, float) or not 0 < synced <= time.time()):
                        return {}
                    states[host] = dict(state=saved["state"], synced=synced, partial=saved.get("partial") is True)
            return dict(rows=[r for r in snapshot["rows"] if r["day"] >= first], fromDate=first, devices=states,
                        through=snapshot["through"], updated=snapshot["updated"], cached=True,
                        traffic=self.traffic.snapshot(enabled) if local else {})
        except (OSError, ValueError, TypeError, KeyError, OverflowError, RecursionError):
            return {}

    def report(self, sources, prices, first, *, now=None, force=False, hosts=(), local=True,
               offline=(), configured=None):
        current = datetime.now() if now is None else datetime.fromtimestamp(now)
        today = current.date()
        if not isinstance(first, str):
            raise ValueError("Missing history start date")
        start = date.fromisoformat(first)
        if start > today or start < date(2000, 1, 1):
            raise ValueError("Invalid history start date")
        enabled = frozenset(sources).intersection(self.roots)
        # Keep the widest range loaded in this session. Date navigation and
        # provider filters reuse parsed logs and never change dashboard settings.
        floor = datetime.combine(start, datetime.min.time()).timestamp()
        if local and self.selection and self.selection[1] == enabled:
            floor = min(floor, self.selection[0])
        if configured is not None:
            self.remote = {h: r for h, r in self.remote.items() if h in configured and r.sources == enabled}
        sessions, states, revisions = [], {}, []
        skipped = 0
        # SSH work overlaps the local scan. No history request touches live links.
        with ThreadPoolExecutor(max_workers=4) as pool:
            jobs = {}
            for host in hosts if enabled else ():
                cached = self.remote.get(host)
                if cached is None or cached.sources != enabled:
                    cached = self.remote[host] = HostHistory(enabled, floor)
                jobs[host] = pool.submit(cached.read, host, min(floor, cached.floor), force, host in offline)
            if local:
                if force:
                    self.next_scan = 0
                self.scan(enabled, current.timestamp(), floor)
                sessions.extend(self.files.values())
                skipped += self.skipped
            for host, job in jobs.items():
                remote = job.result()
                state = "missing" if remote.synced is None else "cached" if remote.stale else "online"
                states[host] = dict(state=state, synced=remote.synced,
                                    partial=remote.floor > floor, skipped=remote.skipped)
                sessions.extend(remote.files.values())
                revisions.append((host, remote.revision))
                skipped += remote.skipped
        path = self.cache_path(hosts, local)
        revision = (prices.version, today, floor, enabled, local, tuple(revisions))
        if self.summary is None or self.version != revision:
            days = defaultdict(_counts)
            # Convert each local midnight once. Use calendar days, including
            # the 23/25-hour days at daylight-saving transitions.
            dates = [date.fromordinal(n) for n in range(
                datetime.fromtimestamp(floor).date().toordinal(), today.toordinal() + 2)]
            boundaries = [datetime.combine(d, datetime.min.time()).timestamp() for d in dates]
            for session, response in unique_responses(sessions):
                if not response.final or response.end < floor or response.end >= boundaries[-1]:
                    continue
                day = dates[bisect_right(boundaries, response.end) - 1]
                # The UTC price change can split a single local calendar day.
                period = review_period(response.model, response.end, session.chatgpt_review)
                row = days[day.isoformat(), session.source, response.model, period]
                if period:
                    row["reviewPeriod"] = period
                row["requests"] += 1
                row["inputs"] += response.inputs
                row["output"] += response.output
                if response.duration:
                    row["timedOutput"] += response.output
                    row["seconds"] += response.duration
                amount = api_estimate(response.model, response.inputs, response.cached or 0,
                                      response.output, response.writes, response.hour_writes,
                                      tier=response.tier, stamp=response.end, table=prices,
                                      chatgpt_review=session.chatgpt_review)
                if amount is None:
                    row["unknown"] += 1
                else:
                    row["cost"] += amount
            self.summary = [dict(row, day=day, source=source, model=model)
                            for (day, source, model, _), row in sorted(days.items())]
            self.version = revision
        missing = any(info["state"] == "missing" for info in states.values())
        if now is None and not local and missing:
            previous = self.cached(enabled, first, hosts=hosts, local=False)
            if previous:
                return dict(previous, devices=states, offlineSnapshot=True)
        if now is None and (local or not missing) and (force or path not in self.saved_at or time.monotonic() - self.saved_at[path] >= 60):
            self.saved_at[path] = time.monotonic()
            try:
                atomic_write_json(path, dict(home=self.identity, sources=sorted(enabled),
                                  devices={fingerprint(h): state for h, state in states.items()},
                                  fromDate=datetime.fromtimestamp(floor).date().isoformat(),
                                  through=today.isoformat(), updated=time.time(), rows=self.summary))
                self.cache_error = False
            except OSError:
                self.cache_error = True
        return dict(rows=[r for r in self.summary if r["day"] >= first], cacheError=self.cache_error,
                    fromDate=first, through=today.isoformat(), updated=time.time(),
                    traffic=self.traffic.snapshot(enabled) if local else {}, trafficError=local and self.traffic.failed,
                    devices=states, skipped=skipped, priceVersion=prices.version)
