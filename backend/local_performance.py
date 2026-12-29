"""Local per-agent measurements. Based on Agent Speed METRICS §6.9 (MIT,
see macOS/ThirdParty/AgentSpeed.txt). No command text crosses the local pipe.
"""
from __future__ import annotations

from dataclasses import dataclass
from math import exp, log
from statistics import median
import json


@dataclass
class Tool:
    start: float
    signature: int
    end: float | None = None
    failed: bool | None = None


def failure(record):
    """Read explicit result metadata without guessing from console text."""
    for key in ("is_error", "isError", "failed"):
        if type(record.get(key)) is bool:
            return record[key]
    if type(record.get("success")) is bool:
        return not record["success"]
    for key in ("exit_code", "exitCode", "returncode"):
        if type(record.get(key)) is int:
            return record[key] != 0
    if record.get("status") in ("failed", "error"):
        return True
    return None


def result_failure(item):
    failed = failure(item)
    if failed is not None:
        return failed
    payload = item.get("output")
    # Some CLI versions wrap the exit code in a JSON output envelope.
    for _ in range(2):
        if isinstance(payload, str) and len(payload) <= 65536 and payload.lstrip().startswith(("{", "[")):
            try:
                payload = json.loads(payload)
            except (ValueError, RecursionError):
                break
        if isinstance(payload, dict):
            return failure(payload)
        if isinstance(payload, list) and payload and isinstance(payload[0], dict):
            payload = payload[0].get("text")
        else:
            break
    return None


class ToolTimeline:
    def __init__(self):
        self.calls = {}

    def consume(self, item, stamp):
        if not isinstance(item, dict):
            return
        kind = item.get("type")
        if not isinstance(kind, str):
            return
        result = kind in ("function_call_output", "custom_tool_call_output", "tool_result")
        if not result and kind not in ("function_call", "custom_tool_call", "tool_use"):
            return
        key = item.get("call_id") or item.get("tool_use_id" if result else "id")
        if not isinstance(key, str) or not key:
            return
        if result:
            call = self.calls.get(key)
            if call and call.end is None and stamp >= call.start:
                call.end = stamp
                call.failed = result_failure(item)
                # Claude omits is_error on normal results. Codex outputs need
                # an explicit outcome to count toward the success rate.
                if kind == "tool_result" and call.failed is None:
                    call.failed = False
        elif key not in self.calls:
            # Ephemeral, process-salted identity for repeats. Retain no tool inputs.
            identity = hash((str(item.get("name")), str(item.get("arguments", item.get("input")))))
            self.calls[key] = Tool(stamp, identity)
            if len(self.calls) > 64:
                self.calls.pop(next(iter(self.calls)))


def active_time(intervals):
    seconds = previous = 0.
    for start, end in sorted(intervals):
        seconds += max(0., end - max(start, previous))
        previous = max(previous, end)
    return seconds


def performance(rows, tools, now):
    """Input is deduplicated, newest first, and already filtered to timed responses."""
    sample = [r for r in rows if now - 1800 <= r.finished <= now][:20]
    n = len(sample)
    result = {"samples": n, "metrics": {}}
    if not n:
        return result
    intervals = [(r.finished - r.duration, r.finished) for r in sample]
    start = min(s for s, _ in intervals)
    completed = [t for t in tools.calls.values() if t.end is not None and t.start >= start
                 and t.end <= now and 0 <= t.end - t.start <= 900]
    intervals.extend((t.start, t.end) for t in completed)
    active = active_time(intervals)
    pending = set()
    fixed = 0
    for tool in completed:
        if tool.failed:
            pending.add(tool.signature)
        elif tool.failed is False and tool.signature in pending:
            pending.remove(tool.signature)
            fixed += 1
    calls = len(completed)
    failed = sum(t.failed is True for t in completed)
    known = sum(t.failed is not None for t in completed)
    result.update(calls=calls, failed=failed, known=known, fixed=fixed,
                  distinct=len({t.signature for t in completed}))
    if n < 3:
        return result

    metrics = result["metrics"]
    weights = 0.
    weighted = 0.

    def add(name, measure, ratio, weight):
        nonlocal weights, weighted
        ratio = max(0.01, ratio) if name == "output" else min(20, max(0.05, ratio))
        metrics[name] = {"value": measure, "score": 1000 * ratio}
        weighted += weight * log(ratio)
        weights += weight

    rate = sum(r.output for r in sample) / sum(r.duration for r in sample)
    add("output", rate, rate / 50, .30)
    latency = [(r.first - r.start) * 1000 for r in sample if r.first and r.start <= r.first <= r.finished]
    if len(latency) >= 3:
        delay = median(latency)
        add("latency", delay, 5000 / max(250, delay), .20)
    if calls >= 3 and active:
        pace = 60 * calls / active
        add("pace", pace, pace / 3, .15)
    thinking = [r for r in sample if r.reasoning and r.output]
    if len(thinking) >= 3:
        speed = sum(min(r.reasoning, r.output) for r in thinking) / sum(r.duration for r in thinking)
        add("thinking", speed, speed / 20, .10)
    cached = [r for r in sample if r.inputs and r.cached is not None]
    if len(cached) >= 3:
        hit = sum(min(r.cached, r.inputs) for r in cached) / sum(r.inputs for r in cached)
        add("cache", hit, hit / .95, .10)
    if calls >= 3:
        duration = exp(sum(log(max(50., (t.end - t.start) * 1000)) for t in completed) / calls)
        add("duration", duration, 400 / duration, .10)
    # Unknown result status is not evidence of success.
    if known >= 3:
        success = 1 - failed / known
        add("success", success, success / .95, .05)
    result["score"] = 1000 * exp(weighted / weights)
    return result
