#!/usr/bin/env python3
"""Codex Radar collector, four-hour cache worker, and standalone dashboard widget.

Only public benchmark metadata is requested. No account or transcript data is
sent. The degradation radar integration follows https://codexradar.com/.
The app and web server each manage their own cache worker.
"""

from __future__ import annotations

import argparse
import copy
import http.client
import json
import math
import re
import ssl
from html.parser import HTMLParser
from urllib.error import HTTPError, URLError
import threading
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Callable
from urllib.request import Request, urlopen

from dashboard_assets import asset_text
from usage_common import atomic_write_json, cache_directory, ssl_context

SOURCE_URL = "https://codexradar.com/"
CACHE_VERSION = 10
REFRESH_SECONDS = 4 * 60 * 60
RETRY_SECONDS = 15 * 60
MAX_RESPONSE_BYTES = 4 * 1024 * 1024
DEFAULT_CACHE_PATH = cache_directory() / "codex_radar_snapshot.json"
LEGACY_CACHE_PATH = Path(__file__).resolve().with_name("codex_radar_snapshot.json")
EFFORTS = ("low", "medium", "high", "xhigh", "max", "ultra")


DEGRADATION_KIND = "codex-four-task-degradation-150"
FIVE_TASK_KIND = "codex-five-task-degradation-150"
SUPPORTED_KINDS = (DEGRADATION_KIND, FIVE_TASK_KIND)
DEGRADATION_EFFORTS = (*EFFORTS, "persistent")
ASTRA_63 = "gpt-6.3-astra"
LIVE_RESULTS_PATH = "/api/iq-progress/results"
MAX_LIVE_BYTES = 16 * 1024
# Codex Radar's iq-live-results-contract schema 1: raw maximum and weighted points.
LIVE_GRADES = {"combined": (100, 60), "pompeii": (1, 45), "pelican": (100, 22.5), "candy": (1, 22.5)}
# Version 7 snapshots predate the published configuration count.
V7_MODELS = ("gpt-6.1-sol", "gpt-6-astra", "gpt-6.1-terra", "gpt-6-sol",
             "gpt-6-luna", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna")
MODEL_ID = re.compile(r"gpt-[0-9]+(?:\.[0-9]+)*(?:-[a-z0-9]+)*", re.ASCII)
REQUEST_TIMEOUT = 20
REQUEST_RETRY_DELAYS = (1, 3)


def finite_number(value: Any) -> float | None:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    try:
        number = float(value)
    except OverflowError:
        return None
    return number if math.isfinite(number) else None


def iso_time(epoch: float) -> str:
    return datetime.fromtimestamp(epoch, timezone.utc).isoformat()


def source_time(value: Any) -> datetime:
    if not isinstance(value, str):
        raise ValueError("Radar source timestamp is missing")
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        raise ValueError("Radar source timestamp must include its timezone")
    return parsed.astimezone(timezone.utc)


class DegradationPage(HTMLParser):
    """Read only the published total-score panel, never scripts or artwork."""
    VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"}

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.stack = []
        self.rows = []
        self.period = []
        self.meta = []
        self.captions = []
        self.roots = self.panels = 0

    def handle_starttag(self, tag, attrs):
        attributes = dict(attrs)
        parent = self.stack[-1][1] if self.stack else {}
        frame = dict(parent)
        if tag == "section" and attributes.get("id") == "stationmaster-round" and "data-intelligence-ui" in attributes:
            self.roots += 1
            frame["root"] = True
        # The total panel includes historical scores under a disclosure.
        # Ignore that whole subtree, including its headings and timestamps.
        if frame.get("panel") and tag == "details":
            frame["history"] = True
        if frame.get("root") and not frame.get("history"):
            classes = attributes.get("class", "").split()
            if "cir-test-time" in classes:
                frame["text"] = self.period
            elif "cir-meta" in classes:
                # The site also uses cir-meta for grading-progress notices.
                # Keep each block separate from the task-count/score-scale heading.
                frame["text"] = []
                self.meta.append(frame["text"])
            if attributes.get("data-cir-panel") == "total":
                self.panels += 1
                frame["panel"] = True
            elif "data-cir-panel" in attributes:
                frame["panel"] = False
            if frame.get("panel"):
                if tag == "caption":
                    frame["text"] = []
                    self.captions.append(frame["text"])
                if tag == "button" and "data-cir-setting" in attributes:
                    if frame.get("row") is not None:
                        raise ValueError("Nested Radar score button")
                    row = {"key": attributes["data-cir-setting"], "texts": [], "strong_count": 0}
                    self.rows.append(row)
                    frame["row"] = row
                if tag == "strong" and frame.get("row") is not None:
                    frame["row"]["strong_count"] += 1
                    frame["text"] = frame["row"]["texts"]
        if tag not in self.VOID:
            self.stack.append((tag, frame))

    def handle_startendtag(self, tag, attrs):
        self.handle_starttag(tag, attrs)
        if tag not in self.VOID:
            self.handle_endtag(tag)

    def handle_endtag(self, tag):
        for index in range(len(self.stack) - 1, -1, -1):
            if self.stack[index][0] == tag:
                del self.stack[index:]
                return

    def handle_data(self, data):
        if self.stack and "text" in self.stack[-1][1]:
            self.stack[-1][1]["text"].append(data)


def degradation_snapshot(html: str) -> dict[str, Any]:
    parser = DegradationPage()
    parser.feed(html)
    parser.close()
    if parser.stack or parser.roots != 1 or parser.panels != 1:
        raise ValueError("Missing, duplicate or truncated degradation score panel")
    headings = {
        DEGRADATION_KIND: r"4\s*个分项\s*·\s*([0-9]{1,4})\s*档\s*·\s*总分\s*150",
        FIVE_TASK_KIND: (r"五题正式榜\s*·\s*([0-9]{1,4})\s*档\s*·\s*"
                         r"已判\s*([0-9]+)\s*/\s*([0-9]+)\s*·\s*满分\s*150"),
    }
    matches = [(kind, match) for block in parser.meta for kind, pattern in headings.items()
               if (match := re.fullmatch(pattern, "".join(block).strip()))]
    if len(matches) != 1:
        raise ValueError("Degradation task set or score scale changed")
    kind, heading = matches[0]
    count = int(heading[1])
    if kind == FIVE_TASK_KIND and (int(heading[2]), int(heading[3])) != (count * 5, count * 5):
        raise ValueError("Incomplete five-task grading")
    caption = r"五题总分" if kind == FIVE_TASK_KIND else r"总分"
    if len(parser.captions) != 1 or not re.match(caption + r"\s*/\s*150(?![\d.])", "".join(parser.captions[0]).strip()):
        raise ValueError("Degradation total-score scale is missing")
    if not count or len(parser.rows) != count:
        raise ValueError("Incomplete degradation model catalog")
    period = " ".join("".join(parser.period).split())
    day = r"(\d{4}-\d{2}-\d{2})"
    clock = r"(\d{2}:\d{2}(?::\d{2})?)"
    prefix = r"五题作答区间\s*·" if kind == FIVE_TASK_KIND else r"本轮测试[：:]"
    match = re.fullmatch(rf"{prefix}\s*{day}\s+{clock}\s*[–—-]\s*(?:{day}\s+)?{clock}\s*[（(]北京时间[）)]", period)
    if not match:
        raise ValueError("Degradation test period is missing or unsupported")
    start = source_time(f"{match[1]}T{match[2]}+08:00")
    end = source_time(f"{match[3] or match[1]}T{match[4]}+08:00")
    if end < start:
        raise ValueError("Degradation test period is reversed")
    scores = {}
    for row in parser.rows:
        parts = row["key"].split(":")
        key = tuple(parts)
        if (len(parts) != 2 or not MODEL_ID.fullmatch(parts[0]) or parts[1] not in DEGRADATION_EFFORTS
                or key in scores or row["strong_count"] != 1):
            raise ValueError("Invalid or duplicate degradation configuration")
        value = "".join(row["texts"]).strip()
        if value in {"—", "–", "-"}:
            score = None
        else:
            if not re.fullmatch(r"\d+(?:\.\d+)?", value):
                raise ValueError("Invalid degradation score text")
            score = float(value)
            if not math.isfinite(score) or not 0 <= score <= 150:
                raise ValueError("Degradation score outside 0–150")
        scores[key] = score
    return {"benchmark_kind": kind, "source_url": SOURCE_URL + "#stationmaster-round",
            "source_started_at": start.isoformat(), "source_updated_at": end.isoformat(),
            "configuration_count": count,
            "points": [{"model": m, "effort": e, "score": score} for (m, e), score in scores.items()]}


def validate_degradation_snapshot(value: Any) -> bool:
    try:
        if (set(value) - {"preview"} != {"benchmark_kind", "source_url", "source_started_at", "source_updated_at", "configuration_count", "points"}
                or value["benchmark_kind"] not in SUPPORTED_KINDS
                or value["source_url"] != SOURCE_URL + "#stationmaster-round"
                or source_time(value["source_updated_at"]) < source_time(value["source_started_at"])):
            return False
        points, count = value["points"], value["configuration_count"]
        if not isinstance(points, list) or type(count) is not int or not 0 < count == len(points) <= 9999:
            return False
        preview_points = []
        if "preview" in value:
            preview = value["preview"]
            preview_points = preview["points"]
            if (value["benchmark_kind"] != DEGRADATION_KIND or set(preview) != {"points", "observed_at"}
                    or not isinstance(preview_points, list)
                    or not 0 < len(preview_points) <= len(DEGRADATION_EFFORTS)
                    or any(p["model"] != ASTRA_63 for p in preview_points)
                    or any(p["model"] == ASTRA_63 for p in points)
                    or source_time(preview["observed_at"]) < source_time(value["source_updated_at"])):
                return False
        seen = set()
        for point in points + preview_points:
            key = point["model"], point["effort"]
            if (set(point) != {"model", "effort", "score"} or not MODEL_ID.fullmatch(key[0])
                    or key[1] not in DEGRADATION_EFFORTS or key in seen):
                return False
            seen.add(key)
            if point["score"] is not None:
                score = finite_number(point["score"])
                if score is None or not 0 <= score <= 150:
                    return False
        json.dumps(value, allow_nan=False)
        return True
    except (KeyError, TypeError, ValueError, AttributeError):
        return False


def astra_preview(payload: dict[str, Any], published: dict[str, Any]) -> dict[str, Any] | None:
    """Read only the newer, provisional Astra row. The published board remains authoritative."""
    if not isinstance(payload, dict) or type(payload.get("schema")) is not int or payload["schema"] != 1:
        return None
    round_id = payload.get("round_id")
    if not isinstance(round_id, str):
        return None
    match = re.fullmatch(r"codex-four-repeat-oauth-([0-9]{8})", round_id)
    if not match:
        return None
    round_day = datetime.strptime(match[1], "%Y%m%d").date()
    beijing = timezone(timedelta(hours=8))
    published_day = source_time(published["source_started_at"]).astimezone(beijing).date()
    observed = source_time(payload.get("observed_at"))
    if (round_day <= published_day or observed.astimezone(beijing).date() < round_day
            or observed < source_time(published["source_updated_at"]) or observed.timestamp() > time.time() + 15):
        return None
    rows, total = payload.get("rows"), payload.get("total")
    if (not isinstance(rows, list) or type(total) is not int or not 4 <= total <= 512
            or total % 4 or len(rows) > total // 4):
        return None
    scores = {}
    for row in rows:
        if not isinstance(row, dict) or row.get("model") != ASTRA_63:
            continue
        effort, grades = row.get("effort"), row.get("grades")
        if (effort not in DEGRADATION_EFFORTS or effort in scores
                or not isinstance(grades, dict) or not grades or grades.keys() - LIVE_GRADES.keys()):
            return None
        for task, grade in grades.items():
            maximum, _ = LIVE_GRADES[task]
            if finite_number(grade) is None or not 0 <= grade <= maximum or (task == "candy" and grade not in (0, 1)):
                return None
        scores[effort] = None
        if len(grades) == len(LIVE_GRADES):
            scores[effort] = sum(weight * grades[task] / maximum
                                 for task, (maximum, weight) in LIVE_GRADES.items())
    if not scores:
        return None
    return {"observed_at": observed.isoformat(),
            "points": [{"model": ASTRA_63, "effort": effort, "score": scores[effort]}
                       for effort in reversed(DEGRADATION_EFFORTS) if effort in scores]}


def fetch_bytes(url: str, accept: str, limit: int) -> bytes:
    request = Request(url, headers={"User-Agent": "Codex-Usage-Dashboard/1.0", "Accept": accept})
    with urlopen(request, timeout=REQUEST_TIMEOUT, context=ssl_context()) as response:
        raw = response.read(limit + 1)
    if len(raw) > limit:
        raise ValueError("Radar response exceeds the size limit")
    return raw


def fetch_degradation(url: str) -> dict[str, Any]:
    html = fetch_bytes(url, "text/html", MAX_RESPONSE_BYTES).decode("utf-8")
    published = degradation_snapshot(html)
    if (published["benchmark_kind"] == DEGRADATION_KIND
            and f'data-iq-results-url="{LIVE_RESULTS_PATH}"' in html
            and not any(p["model"] == ASTRA_63 for p in published["points"])):
        try:
            raw = fetch_bytes(SOURCE_URL.rstrip("/") + LIVE_RESULTS_PATH, "application/json", MAX_LIVE_BYTES)
            preview = astra_preview(json.loads(raw), published)
            if preview is not None:
                published["preview"] = preview
        except (OSError, ValueError, TypeError, OverflowError, http.client.HTTPException, RecursionError):
            # A failed optional feed must never block a valid published round.
            pass
    return published


def transient_request_error(error: Exception) -> bool:
    if isinstance(error, HTTPError):
        return error.code in {502, 503, 504}
    if isinstance(error, URLError):
        return not isinstance(error.reason, ssl.SSLError) and isinstance(error.reason, (OSError, TimeoutError))
    return isinstance(error, (TimeoutError, ConnectionError)) and not isinstance(error, ssl.SSLError)


class RadarService:
    """A nonblocking cache reader with one bounded, server-owned refresh worker."""

    def __init__(self, cache_path: Path = DEFAULT_CACHE_PATH, *,
                 fetcher: Callable[[str], dict[str, Any]] = fetch_degradation,
                 clock: Callable[[], float] = time.time) -> None:
        self.cache_path = Path(cache_path)
        self._fetcher = fetcher
        self._clock = clock
        self._lock = threading.Lock()
        self._refresh_lock = threading.Lock()
        self._stop = threading.Event()
        self._enabled = threading.Event()
        self._enabled.set()
        self._wake = threading.Event()
        self._thread: threading.Thread | None = None
        self._refreshing = False
        self._state: dict[str, Any] = {}
        now = self._clock()
        try:
            read_path = self.cache_path
            if read_path == DEFAULT_CACHE_PATH and not read_path.exists():
                read_path = LEGACY_CACHE_PATH
            state = json.loads(read_path.read_text(encoding="utf-8"))
            # json.loads accepts NaN/Infinity by default, but the atomic writer
            # correctly rejects them. Reject corrupt metadata here as well, so
            # retaining a failed attempt cannot crash the background worker.
            json.dumps(state, allow_nan=False)
            if isinstance(state, dict) and state.get("schema_version") in range(1, CACHE_VERSION + 1):
                snapshot = state.get("snapshot")
                if snapshot is not None and (not isinstance(snapshot, dict)
                                             or snapshot.get("benchmark_kind") not in SUPPORTED_KINDS):
                    # Earlier IQ and RadarBench results cannot be relabelled as degradation scores.
                    for field in ("snapshot", "fetched_at_epoch", "legacy_snapshot"):
                        state.pop(field, None)
                    state["next_attempt_at_epoch"] = now
                    state["failures"] = 0
                    snapshot = None
                if state["schema_version"] == 7 and snapshot is not None:
                    expected = [(m, e) for m in V7_MODELS for e in (EFFORTS[:-1] if "luna" in m else EFFORTS)]
                    rows = snapshot.get("points")
                    if isinstance(rows, list) and [(p.get("model"), p.get("effort")) for p in rows if isinstance(p, dict)] == expected:
                        snapshot["configuration_count"] = len(expected)
                fetched = finite_number(state.get("fetched_at_epoch"))
                if snapshot is None or (validate_degradation_snapshot(snapshot) and fetched is not None and 0 < fetched <= now + 60):
                    self._state = state
                    if snapshot is None:
                        self._state.pop("fetched_at_epoch", None)
        except (OSError, ValueError):
            pass
        if self._state.get("schema_version") in range(1, CACHE_VERSION):
            self._state["failures"] = 0
            self._state["next_attempt_at_epoch"] = now
            self._state["last_error"] = "Updating the Radar snapshot to the current model catalog and benchmark rules."
        # An invalid timestamp must never postpone initial recovery indefinitely.
        next_at = finite_number(self._state.get("next_attempt_at_epoch"))
        if next_at is None or not 0 < next_at <= now + REFRESH_SECONDS:
            self._state["next_attempt_at_epoch"] = now

    def snapshot(self) -> dict[str, Any]:
        with self._lock:
            state = copy.deepcopy(self._state)
            refreshing = self._refreshing
        now = self._clock()
        fetched = finite_number(state.get("fetched_at_epoch"))
        data = state.get("snapshot")
        age = max(0, now - fetched) if fetched is not None else None
        return {
            "available": data is not None,
            "refreshing": refreshing,
            "stale": data is not None and (age is None or age >= REFRESH_SECONDS or bool(state.get("last_error"))),
            "age_seconds": int(age) if age is not None else None,
            "fetched_at": iso_time(fetched) if fetched is not None else None,
            "next_attempt_at": iso_time(state.get("next_attempt_at_epoch", now)),
            "refresh_seconds": REFRESH_SECONDS,
            "last_error": state.get("last_error"),
            "cache_warning": state.get("cache_warning"),
            "data": data,
        }

    def refresh_if_due(self, *, force: bool = False, wait_for_active: bool = False) -> bool:
        if not self._enabled.is_set():
            return False
        # A manual request can join a scheduled fetch. A worker that only
        # checked the deadline does not replace the state, so still force a fetch.
        with self._lock:
            observed = self._state
        if not self._refresh_lock.acquire(blocking=wait_for_active):
            return False
        try:
            now = self._clock()
            with self._lock:
                if not self._enabled.is_set() or self._state is not observed:
                    return False
                if not force and now < self._state.get("next_attempt_at_epoch", 0):
                    return False
                previous = copy.deepcopy(self._state)
                self._refreshing = True
            try:
                data = self._fetch_with_retry()
                if not validate_degradation_snapshot(data):
                    raise ValueError("Invalid degradation radar snapshot")
                prior_data = previous.get("snapshot")
                if prior_data and source_time(data["source_updated_at"]) < source_time(prior_data["source_updated_at"]):
                    raise ValueError("Radar page is older than the last successful snapshot")
                # A transient failure of the extra feed must not erase a newer preview.
                if (prior_data and "preview" in prior_data and data["benchmark_kind"] == DEGRADATION_KIND
                        and prior_data["source_updated_at"] == data["source_updated_at"]
                        and not any(p["model"] == ASTRA_63 for p in data["points"])):
                    prior_preview = prior_data["preview"]
                    if ("preview" not in data or source_time(data["preview"]["observed_at"])
                            < source_time(prior_preview["observed_at"])):
                        data = {**data, "preview": prior_preview}
                finished = self._clock()
                state = {"snapshot": data, "fetched_at_epoch": finished,
                         "failures": 0, "next_attempt_at_epoch": finished + REFRESH_SECONDS}
            except Exception as exc:
                old_failures = finite_number(previous.get("failures")) or 0
                failures = max(0, min(int(old_failures), 4)) + 1
                delay = min(REFRESH_SECONDS, RETRY_SECONDS * 2 ** (failures - 1))
                state = {**previous, "failures": failures,
                         "last_error": f"{type(exc).__name__}: {exc}"[:300],
                         "next_attempt_at_epoch": self._clock() + delay}
            # A manual check should not postpone the next automatic check.
            scheduled = previous.get("next_attempt_at_epoch", 0)
            if force and scheduled > now:
                state["next_attempt_at_epoch"] = min(scheduled, state["next_attempt_at_epoch"])
            state.update(schema_version=CACHE_VERSION, last_attempt_at_epoch=now)
            state.pop("cache_warning", None)
            try:
                atomic_write_json(self.cache_path, state)
            except OSError:
                state["cache_warning"] = "Could not save the Radar cache to disk."
            with self._lock:
                self._state = state
            return not bool(state.get("last_error"))
        finally:
            with self._lock:
                self._refreshing = False
            self._refresh_lock.release()

    def _fetch_with_retry(self) -> dict[str, Any]:
        for attempt in range(len(REQUEST_RETRY_DELAYS) + 1):
            if self._stop.is_set() or not self._enabled.is_set():
                raise RuntimeError("Radar refresh stopped")
            try:
                return self._fetcher(SOURCE_URL)
            except Exception as exc:
                if isinstance(exc, HTTPError):
                    exc.close()
                if not transient_request_error(exc) or attempt == len(REQUEST_RETRY_DELAYS):
                    raise
                # Stop/pause wakes retry waits; never launches another request while disabled.
                self._wake.wait(REQUEST_RETRY_DELAYS[attempt])
                self._wake.clear()
        raise RuntimeError("Radar retry limit exceeded")

    def start(self) -> None:
        if self._thread is not None:
            return
        self._thread = threading.Thread(target=self._run, name="codex-radar-refresh", daemon=True)
        self._thread.start()

    def set_enabled(self, enabled: bool) -> None:
        if enabled:
            self._enabled.set()
        else:
            self._enabled.clear()
        self._wake.set()

    def _run(self) -> None:
        while not self._stop.is_set():
            self._wake.clear()
            self.refresh_if_due()
            with self._lock:
                remaining = self._state.get("next_attempt_at_epoch", 0) - self._clock()
            # Recheck wall-clock deadlines after waking from system sleep.
            self._wake.wait(min(60, max(0.1, remaining)) if self._enabled.is_set() else 60)

    def close(self) -> None:
        self._stop.set()
        self._wake.set()
        if self._thread is not None:
            self._thread.join(timeout=1)


def __getattr__(name: str) -> str:
    # The native collector does not load or bundle the legacy web assets.
    if name == "STYLE":
        return asset_text("static/radar.css")
    if name == "SCRIPT":
        return asset_text("static/radar.js")
    raise AttributeError(name)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, default=DEFAULT_CACHE_PATH)
    parser.add_argument("--force", action="store_true", help="Refresh even if the four-hour cache is still fresh.")
    args = parser.parse_args()
    service = RadarService(args.cache)
    service.refresh_if_due(force=args.force)
    result = service.snapshot()
    print(json.dumps(result, ensure_ascii=False, indent=2, allow_nan=False))
    raise SystemExit(1 if result["last_error"] else 0)


if __name__ == "__main__":
    main()
