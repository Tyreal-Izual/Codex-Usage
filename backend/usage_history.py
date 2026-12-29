"""Private daily history grouped by Mac calendar day after cross-host deduplication."""
from __future__ import annotations

from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from bisect import bisect_right
from datetime import date, datetime, timezone
import json
import math
import os
import re
import threading
import time
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from activity_reader import TranscriptReader, fingerprint
from history_worker import HistorySession
from local_activity import count_response, indexed_responses, model_counts, source_family
from local_prices import PROVIDERS, response_cost, review_period
from ssh_history import HostHistory
from usage_common import atomic_write_json


class HistoryCalendar:
    """Freeze the Mac's civil-day rules for the entire request, including SSH waits."""
    def __init__(self, name=None):
        if name is None:
            # Older clients and standalone callers use the process's local calendar.
            # Standard and daylight offsets stay stable across a DST transition.
            self.zone = None
            identity = ("local", os.environ.get("TZ"), time.tzname, time.timezone,
                        time.altzone, time.daylight)
        elif not isinstance(name, str) or not name or len(name) > 128:
            raise ValueError("Invalid history time zone")
        elif name in ("UTC", "GMT"):
            self.zone = timezone.utc
            identity = "UTC"
        elif re.fullmatch(r"(?:GMT|UTC)[+-][0-9]{4}", name):
            self.zone = datetime.strptime(name[3:], "%z").tzinfo
            identity = str(self.zone)
        else:
            try:
                self.zone = ZoneInfo(name)
            except (ValueError, ZoneInfoNotFoundError) as exc:
                raise ValueError("Invalid history time zone") from exc
            identity = self.zone.key
        self.key = fingerprint(json.dumps(identity))

    def date(self, timestamp):
        return datetime.fromtimestamp(timestamp, self.zone).date()

    def midnight(self, day):
        return datetime.combine(day, datetime.min.time(), tzinfo=self.zone).timestamp()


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


def preserve_days(previous, current, today, floor, *, previous_coverage=None, coverage=None, complete=True):
    """Keep whole day/provider snapshots. Never sum overlapping aggregates.

    A Desktop request can move from Code to Desktop as metadata arrives, so
    compare the Claude family together. Repricing and equal coverage prefer
    fresh rows. Today's unfinished stream always comes from the reader.
    """
    def group(rows):
        result = defaultdict(list)
        for row in rows:
            result[row["day"], source_family(row["source"])].append(row)
        return result

    fresh = group(current)
    retained = set()
    previous_coverage = previous_coverage or {}
    if coverage is None:
        coverage = {}
    for key, prior in group(previous).items():
        day = key[0]
        if day >= today:
            continue
        if sum(r["requests"] for r in prior) > sum(r["requests"] for r in fresh.get(key, ())):
            # A lower request count is safe only if the *same* set of
            # identities is still present. A late link joins two keys without
            # losing either. Missing files and v2 totals have no such proof.
            group_id = "/".join(key)
            saved = previous_coverage.get(group_id)
            if complete and saved and coverage.get(group_id) == saved:
                continue
            fresh[key] = prior
            # Do not bind the retained totals to a smaller scan's coverage.
            if saved:
                coverage[group_id] = saved
            else:
                coverage.pop(group_id, None)
            if day >= floor:
                retained.add(day)
    return sorted((r for rows in fresh.values() for r in rows),
                  key=lambda r: (r["day"], r["source"], r["model"], r.get("reviewPeriod", ""))), sorted(retained)


class UsageHistory(TranscriptReader):
    session_type = HistorySession

    def __init__(self, codex, claude, cache_dir):
        super().__init__(codex, claude)
        self.traffic = TrafficDays(cache_dir)
        self.cache_dir = cache_dir
        self.scan_calendar = None
        self.identity = fingerprint(json.dumps([str(codex), str(claude)]))
        self.version = None
        self.coverage = {}
        self.saved_at = {}
        self.remote = {}
        self.cache_error = False

    @property
    def path(self):
        return self.cache_path((), True)

    def cache_path(self, hosts, local, *, time_zone=None):
        return self._scope_path(hosts, local, self.roots, HistoryCalendar(time_zone))

    def _scope_path(self, hosts, local, enabled, calendar):
        # v1 has no time zone and may already mix two calendars. Never merge
        # those totals or overwrite the old files when rebuilding from logs.
        scope = fingerprint(json.dumps([self.identity, local, sorted(hosts), sorted(enabled), calendar.key]))
        return self.cache_dir / ("usage-history-v3-" + scope + ".json")

    def cached(self, sources, first, *, hosts=(), local=True, archive=False, time_zone=None):
        """A provisional view on cold start. Recheck the logs before exporting."""
        enabled = frozenset(sources).intersection(self.roots)
        calendar = HistoryCalendar(time_zone)
        path = self._scope_path(hosts, local, enabled, calendar)
        return self._read_cache(path, enabled, first, hosts, local, archive, calendar)

    def _read_cache(self, path, enabled, first, hosts, local, archive, calendar):
        # Preserve the previous version byte-for-byte, including on rebuild.
        legacy = not path.exists()
        if legacy:
            path = path.with_name(path.name.replace("usage-history-v3-", "usage-history-v2-"))
        try:
            if path.stat().st_size > 32 * 1024 * 1024:
                return {}
            snapshot = json.loads(path.read_bytes())
            if (snapshot["calendar"] != calendar.key or snapshot["home"] != self.identity
                    or snapshot["sources"] != sorted(enabled)
                    or not isinstance(snapshot["rows"], list) or not isinstance(snapshot.get("devices", {}), dict)
                    or not archive and (snapshot["through"] != calendar.date(time.time()).isoformat()
                                        or snapshot["fromDate"] > first)):
                return {}
            fields = set(model_counts()) | {"day", "model", "source"}
            for row in snapshot["rows"]:
                if not isinstance(row, dict):
                    return {}
                row.setdefault("unfinished", 0)
                if (set(row) - {"reviewPeriod", "provider"} != fields
                        or ("provider" in row and row["provider"] not in PROVIDERS)
                        or row.get("reviewPeriod", "") not in ("", "before", "free")
                        or not isinstance(row["model"], str) or len(row["model"]) > 128
                        or row["source"] not in ("codex", "claude", "desktop")
                        or source_family(row["source"]) not in enabled
                        or date.fromisoformat(row["day"]).isoformat() != row["day"]
                        or any(type(row[k]) not in (int, float) or not 0 <= row[k] < 1e18 or
                               not math.isfinite(row[k]) for k in model_counts())):
                    return {}
            if type(snapshot["updated"]) not in (int, float) or not 0 < snapshot["updated"] <= time.time():
                return {}
            retained = snapshot.get("retainedDays", [])
            if not isinstance(retained, list) or not all(isinstance(d, str) for d in retained):
                return {}
            states = {}
            for host in hosts:
                saved = snapshot.get("devices", {}).get(fingerprint(host), {})
                if not isinstance(saved, dict):
                    return {}
                if saved.get("state") in ("missing", "cached"):
                    synced = saved.get("synced")
                    if synced is not None and (type(synced) not in (int, float) or not 0 < synced <= time.time()):
                        return {}
                    states[host] = dict(state=saved["state"], synced=synced, partial=saved.get("partial") is True)
            if archive:
                coverage = {} if legacy else snapshot.get("coverage", {})
                if not isinstance(coverage, dict) or not all(
                        isinstance(v, str) and re.fullmatch("[0-9a-f]{32}", v) for v in coverage.values()):
                    coverage = {}
                return dict(rows=snapshot["rows"], devices=states, coverage=coverage)
            return dict(rows=[r for r in snapshot["rows"] if r["day"] >= first], fromDate=first, devices=states,
                        retainedDays=[d for d in retained if d >= first],
                        through=snapshot["through"], updated=snapshot["updated"], cached=True,
                        traffic=self.traffic.snapshot(enabled) if local else {})
        except (OSError, ValueError, TypeError, KeyError, OverflowError, RecursionError):
            return {}

    def report(self, sources, prices, first, *, now=None, force=False, hosts=(), local=True,
               offline=(), configured=None, rebuild=False, time_zone=None):
        calendar = HistoryCalendar(time_zone)
        current = time.time() if now is None else now
        today = calendar.date(current)
        if not isinstance(first, str):
            raise ValueError("Missing history start date")
        start = date.fromisoformat(first)
        if start > today or start < date(2000, 1, 1):
            raise ValueError("Invalid history start date")
        enabled = frozenset(sources).intersection(self.roots)
        # Keep the widest range loaded in this session. Date navigation and
        # provider filters reuse parsed logs and never change dashboard settings.
        floor = calendar.midnight(start)
        if local and self.selection and self.selection[1] == enabled and self.scan_calendar == calendar.key:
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
                self.scan(enabled, current, floor)
                self.scan_calendar = calendar.key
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
        path = self._scope_path(hosts, local, enabled, calendar)
        revision = (prices.version, calendar.key, today, floor, enabled, local, tuple(revisions))
        if self.summary is None or self.version != revision:
            days = defaultdict(model_counts)
            # Convert each local midnight once. Use calendar days, including
            # the 23/25-hour days at daylight-saving transitions.
            dates = [date.fromordinal(n) for n in range(
                calendar.date(floor).toordinal(), today.toordinal() + 2)]
            boundaries = [calendar.midnight(d) for d in dates]
            # One order-independent digest per day and client family, never
            # per-request metadata on disk. Include the pre-merge aliases.
            members = defaultdict(set)
            for (family, key), (session, response) in indexed_responses(sessions).items():
                if response.end < floor or response.end >= boundaries[-1]:
                    continue
                day = dates[bisect_right(boundaries, response.end) - 1]
                if response.final:
                    group = members[day.isoformat() + "/" + family]
                    group.add(key)
                    group.update(response.aliases)
                # The UTC price change can split a single local calendar day.
                period = review_period(response.model, response.end, session.chatgpt_review)
                provider, model = prices.identity(response.model)
                row = days[day.isoformat(), session.source, model, period]
                if provider:
                    row["provider"] = provider
                if period:
                    row["reviewPeriod"] = period
                count_response(row, response, response_cost(session, response, prices) if response.final else None)
            self.coverage = {group: fingerprint(group + ":" + "".join(sorted(keys)))
                             for group, keys in members.items() if len(keys) > 1}
            self.summary = [dict(row, day=day, source=source, model=model)
                            for (day, source, model, _), row in sorted(days.items())]
            self.version = revision
        missing = any(info["state"] == "missing" for info in states.values())
        incomplete = skipped > 0 or any(v["state"] != "online" or v["partial"] for v in states.values())
        if rebuild and incomplete:
            raise ValueError("History rebuild requires a complete scan")
        if now is None and not local and missing:
            previous = self._read_cache(path, enabled, first, hosts, local, False, calendar)
            if previous:
                return dict(previous, devices=states, offlineSnapshot=True)
        rows, retained = self.summary, []
        coverage = self.coverage.copy()
        lower = calendar.date(floor).isoformat()
        prior = self._read_cache(path, enabled, first, hosts, local, True, calendar) if now is None and not rebuild else {}
        if prior:
            # A host can be missing from the very first scan. Its absence
            # must not disable retention of other devices' closed days.
            rows, retained = preserve_days(prior["rows"], rows, today.isoformat(), lower,
                                           previous_coverage=prior["coverage"], coverage=coverage,
                                           complete=not incomplete)
        due = force or rebuild or path not in self.saved_at or time.monotonic() - self.saved_at[path] >= 60
        if now is None and due and self._can_save(prior, rows, states, incomplete):
            try:
                atomic_write_json(path, dict(home=self.identity, calendar=calendar.key, sources=sorted(enabled),
                                  devices={fingerprint(h): state for h, state in states.items()},
                                  fromDate=lower, through=today.isoformat(), updated=time.time(),
                                  rows=rows, retainedDays=retained, coverage=coverage))
                self.saved_at[path] = time.monotonic()
                self.cache_error = False
            except OSError:
                self.cache_error = True
        return dict(rows=[r for r in rows if r["day"] >= first], cacheError=self.cache_error,
                    retainedDays=[d for d in retained if d >= first],
                    fromDate=first, through=today.isoformat(), updated=time.time(),
                    traffic=self.traffic.snapshot(enabled) if local else {}, trafficError=local and self.traffic.failed,
                    devices=states, skipped=skipped, priceVersion=prices.version)

    @staticmethod
    def _can_save(prior, rows, states, incomplete):
        if not prior or not incomplete:
            return True
        # Never replace a complete snapshot with a partial scan, or lose a
        # previously covered host. Repeated partial scans can still add days.
        previous = prior["devices"]
        if not previous or any(v["state"] == "missing" and previous.get(h, {}).get("state") != "missing"
                               for h, v in states.items()):
            return False
        return sum(r["requests"] for r in rows) >= sum(r["requests"] for r in prior["rows"])
