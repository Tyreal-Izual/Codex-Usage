"""Append-only Codex and Claude parser shared by the Mac and temporary SSH workers.

Keep this module independent of Mac pricing, networking and app configuration.
"""
from __future__ import annotations

from dataclasses import dataclass, replace
import hashlib
import json
import math
import stat as filemode
from pathlib import Path

from codex_session_usage import event_time
from claude_session_usage import claude_keys
from local_performance import ToolTimeline

try:
    from compression import zstd
except ImportError:  # Development helpers running Python < 3.14.
    zstd = None

READ_ERRORS = (OSError, EOFError) + ((zstd.ZstdError,) if zstd else ())
CLAUDE_LOCAL_PREFIXES = ("<local-command-caveat>", "<command-name>", "<local-command-stdout>")


def fingerprint(value):
    return hashlib.blake2s(value.encode(errors="replace"), digest_size=16).hexdigest()


def obj(value):
    return value if isinstance(value, dict) else {}


def count(value):
    return min(int(value), 10**12) if type(value) in (int, float) and 0 <= value <= 10**12 else 0


def label(value):
    return value.strip()[:128].encode(errors="replace").decode() if isinstance(value, str) else ""


def identifier(value):
    # Display truncation must not merge two long response IDs with a common prefix.
    return value.strip() if isinstance(value, str) else ""


@dataclass
class Response:
    start: float
    end: float
    inputs: int
    output: int
    model: str
    tier: str
    final: bool = True
    first: float = 0
    cached: int | None = None
    reasoning: int = 0
    writes: int = 0
    hour_writes: int = 0
    effort: str = ""
    recorded_tier: bool = False
    aliases: tuple[str, ...] = ()
    # end is immutable for billing, day assignment and report eligibility.
    # A zero timing endpoint means the sample has no reliable end yet.
    timing_end: float | None = None
    tool_pending: bool = False

    def live_sample(self):
        # Until we know whether the tool result is interleaved, keep its
        # tokens but don't seed a rate or publish a premature duration.
        return replace(self, timing_end=0., tool_pending=False) if self.tool_pending else self

    @property
    def finished(self):
        return self.end if self.timing_end is None else self.timing_end

    @property
    def duration(self):
        if self.final and self.start and self.finished and 0 <= self.finished - self.start <= 900:
            return max(0.5, self.finished - self.start)
        return 0


def claude_counters(usage, old):
    # Partial/final snapshots may omit fields. Merge components, never sum
    # snapshots or shrink a counter already attributed to this response.
    cached = max(count(usage.get("cache_read_input_tokens")), (old.cached or 0) if old else 0)
    writes = max(count(usage.get("cache_creation_input_tokens")), old.writes if old else 0)
    uncached = max(count(usage.get("input_tokens")),
                   old.inputs - (old.cached or 0) - old.writes if old else 0)
    return dict(inputs=uncached + cached + writes, writes=writes,
                cached=cached if "cache_read_input_tokens" in usage or (old and old.cached is not None) else None,
                output=max(count(usage.get("output_tokens")), old.output if old else 0),
                reasoning=max(count(obj(usage.get("output_tokens_details")).get("thinking_tokens")),
                              old.reasoning if old else 0),
                hour_writes=max(count(obj(usage.get("cache_creation")).get("ephemeral_1h_input_tokens")),
                                old.hour_writes if old else 0))


def completion_timing(best, other):
    """Choose completion time independently of which copy has better usage."""
    timing = min((best, other), key=lambda r: (not r.final, r.end))
    aliases = tuple(dict.fromkeys(best.aliases + other.aliases))
    # Copies of the same completion can have different numbers of blocks.
    # Never take a later replay's timestamp as a continuation.
    remainder = other if timing is best else best
    if (remainder.final and remainder.timing_end and timing.start and remainder.start
            and abs(remainder.end - timing.end) <= 1 and abs(remainder.start - timing.start) <= 1
            and remainder.duration > timing.duration):
        # Allow a small SSH clock calibration difference. Transfer only the
        # duration, keeping the earlier accounting timestamp on its own clock.
        timing = replace(timing, timing_end=timing.start + (remainder.finished - remainder.start))
    if best is timing and aliases == best.aliases:
        return best
    return replace(best, start=timing.start, end=timing.end, first=timing.first,
                   final=timing.final, aliases=aliases, timing_end=timing.timing_end)


def wire_response(r, *, history=False):
    """Anonymous local-to-Mac payload. Keep the original accounting timestamp."""
    fields = [r.start, r.end, r.inputs, r.output, r.model, r.tier, r.final,
              0 if history else r.first, r.cached, 0 if history else r.reasoning,
              r.writes, r.hour_writes]
    if not history or r.aliases or r.timing_end is not None:
        fields.extend(["" if history else r.effort, False if history else r.recorded_tier, *r.aliases])
    if r.timing_end is not None:
        fields.append({"timingEnd": r.timing_end})
    return fields


class Session:
    host = None
    usage_only = False
    chatgpt_review = False
    local_runtime = False
    response_key = staticmethod(fingerprint)
    decode_line = staticmethod(json.loads)

    def __init__(self, path, source, midnight, namespace=""):
        self.path, self.source, self.midnight = path, source, midnight
        self.key = fingerprint(namespace + str(path))
        self.pending = set() if namespace else None
        self.signature = None
        self.offset = 0
        self.thread = self.project = self.model = self.effort = ""
        self.agent_id = self.parent_thread = ""
        self.created = self.boundary = self.last = self.start = 0
        self.child = self.modern = self.streaming = self.entrypoint = False
        self.precise_start = False
        self.has_api_starts = False
        self.block_key = None
        self.block_signatures = set()
        self.delegated = set()
        self.turn_end = 0
        self.previous = None
        self.pending_legacy = None
        self.replaced_legacy = set()
        self.phase = "idle"
        self.first = 0
        self.tier = ""
        self.session_tier = self.session_effort = self.request_tier = ""
        self.tools = ToolTimeline()
        self.responses = {}
        self.resolved_ids = {}
        self.earlier_completions = set()
        self.removed = set()
        # A replacement invalidates append-only consumers even when length is unchanged.
        self.epoch = object()
        self.changed = False
        self.incomplete = False

    def open_log(self):
        if self.path.suffix != ".zst":
            return self.path.open("rb")
        if zstd is None:
            raise OSError("zstd unavailable")
        return zstd.open(self.path, "rb")

    def read(self, stat):
        compressed = self.path.suffix == ".zst"
        with self.open_log() as stream:
            if self.offset:
                stream.seek(self.offset)
            while True:
                line = stream.readline(16 * 1024 * 1024)
                if not line:
                    break
                if len(line) == 16 * 1024 * 1024 and not line.endswith(b"\n"):
                    self.incomplete = True
                    while line and not line.endswith(b"\n"):
                        self.offset += len(line)
                        line = stream.readline(65536)
                    self.offset += len(line)
                    continue
                if not line.endswith(b"\n") and not compressed:
                    # Retry the incomplete line after the next append.
                    break
                self.offset += len(line)
                if self.usage_only:
                    # Historical pricing needs no tool outputs, user messages or
                    # assistant prose. Skip common large envelopes before JSON decoding.
                    header = line[:256].split(b'"payload"', 1)[0]
                    if self.source == "codex" and b'"response_item"' in header:
                        continue
                    if self.source != "codex" and b'"assistant"' not in line and b'"entrypoint"' not in line:
                        continue
                try:
                    if line.isspace():
                        continue
                    row = self.decode_line(line)
                    if not isinstance(row, dict):
                        self.incomplete = True
                        continue
                    stamp = event_time(row.get("timestamp"))
                    if stamp:
                        if self.source == "codex":
                            self.codex(row, stamp)
                        else:
                            self.claude(row, stamp)
                except (ValueError, RecursionError, OverflowError):
                    self.incomplete = True
                    continue
        self.signature = (stat.st_ino, stat.st_size, stat.st_mtime_ns)

    def begin(self, stamp):
        self.pending_legacy = None
        self.start = stamp
        self.first = 0
        self.request_tier = ""
        self.phase = "generating"
        self.streaming = False

    @property
    def identity(self):
        # Claude sidechains may share their parent's sessionId. Without a
        # separate agentId, keep their timelines local to their own files.
        if not self.thread or (self.source != "codex" and self.child and not self.agent_id):
            return self.key
        return fingerprint(json.dumps([self.source, self.thread, self.agent_id]))

    @property
    def parent_identity(self):
        if not self.child:
            return None
        parent = self.parent_thread if self.source == "codex" else self.thread
        return fingerprint(json.dumps([self.source, parent, ""])) if parent else None

    def codex(self, row, stamp):
        kind, p = row.get("type"), obj(row.get("payload"))
        event = p.get("type")
        if kind == "session_meta":
            if self.created:
                return
            self.created = stamp
            self.thread = identifier(p.get("id"))
            # Keep only a boolean for known local runtimes. A custom route or
            # a loopback URL alone does not establish that the model is free.
            self.local_runtime = label(p.get("model_provider")).lower() in {
                "ollama", "lmstudio", "lm-studio", "llama.cpp", "llamacpp", "vllm", "local"}
            # Identify OpenAI's ChatGPT approval threads without retaining account IDs.
            self.chatgpt_review = (p.get("model_provider") == "openai"
                                    and p.get("thread_source") == "guardian_review"
                                    and bool(identifier(p.get("creator_account_id"))))
            self.changed = True
            self.child = bool(obj(p.get("source")).get("subagent") is not None
                              or p.get("thread_source") == "subagent" or p.get("parent_thread_id"))
            spawn = obj(obj(obj(p.get("source")).get("subagent")).get("thread_spawn"))
            self.parent_thread = identifier(p.get("parent_thread_id") or spawn.get("parent_thread_id"))
            self.boundary = count(p.get("subagent_history_start_ordinal"))
            self.project = Path(label(p.get("cwd"))).name
            return
        ordinal = row.get("ordinal")
        if stamp < self.created - 2 or (type(ordinal) is int and 0 <= ordinal < self.boundary):
            return
        if event == "thread_settings_applied" and self.thread and p.get("thread_id") not in (None, self.thread):
            return
        self.last = stamp
        if kind == "event_msg" and event == "thread_settings_applied":
            settings = obj(p.get("thread_settings")) or p
            self.model = label(settings.get("model")) or self.model
            # Thread settings are patches. Omitted fields stay in force and
            # explicit nulls clear the previous choice, independently of effort.
            if "service_tier" in settings:
                self.session_tier = self.tier = label(settings["service_tier"])
                self.request_tier = ""
            if "reasoning_effort" in settings or "effort" in settings:
                self.session_effort = self.effort = label(settings.get("reasoning_effort", settings.get("effort")))
            self.project = Path(label(p.get("cwd"))).name or self.project
        elif kind == "turn_context":
            self.pending_legacy = None
            self.request_tier = ""
            self.model = label(p.get("model")) or self.model
            nested = obj(obj(p.get("collaboration_mode")).get("settings"))
            self.effort = label(p.get("effort") or p.get("reasoning_effort") or nested.get("reasoning_effort")) or self.session_effort
            self.tier = label(p.get("service_tier")) or self.session_tier
            self.project = Path(label(p.get("cwd"))).name or self.project
        elif kind == "event_msg" and event in ("task_complete", "turn_aborted"):
            self.phase, self.start, self.streaming = "idle", 0, False
        elif kind == "event_msg" and event in ("task_started", "user_message"):
            self.begin(stamp)
        elif kind == "response_item":
            self.tools.consume(p, stamp)
            if label(event).endswith("_output") or (event == "message" and p.get("role") in ("user", "developer", "system")):
                if not self.streaming:
                    self.begin(stamp)
            elif label(event).endswith("_call") or event == "reasoning" or (event == "message" and p.get("role") == "assistant"):
                if not self.streaming:
                    self.first = stamp
                    self.request_tier = ""
                self.phase, self.streaming = "generating", True
        elif kind == "token_usage_record":
            usage = obj(p.get("usage"))
            if not usage:
                return
            self.modern = True
            key = identifier(p.get("response_id"))
            thread = identifier(p.get("thread_id")) or self.thread or self.key
            # The archive may omit the ID retained by the live log. Namespace
            # the ordinal so it can only match an ID-less copy of this event.
            event_key = (f"\0ordinal:{thread}:{ordinal}" if type(ordinal) is int and ordinal >= 0 else "")
            aliases = (fingerprint(event_key),) if key and event_key else ()
            if key.startswith("\0"):
                key = "\0" + key
            # A cold scan can contain old completions outside the graph
            # lookback followed by a replay today. Keep only their identities.
            if event_key and event_key in self.earlier_completions:
                if not key:
                    return
                if self.resolved_ids.setdefault(event_key, key) == key:
                    self.earlier_completions.add(key)
                    return
            if key in self.earlier_completions:
                return
            if stamp < self.midnight - 1800:
                if event_key:
                    self.earlier_completions.add(event_key)
                    if key:
                        self.resolved_ids.setdefault(event_key, key)
                if key:
                    self.earlier_completions.add(key)
            key = key or event_key or f"{thread}:{stamp}"
            self.record(key, usage, stamp,
                        label(p.get("service_tier") or usage.get("service_tier")),
                        label(p.get("model") or usage.get("model")), aliases)
        elif kind == "event_msg" and event == "token_count":
            if self.modern:
                # A stream can end without a modern usage record. The legacy
                # counter closes it but must not add to the modern totals.
                if self.streaming:
                    self.phase, self.start, self.streaming, self.first = "tools", stamp, False, 0
                return
            info = obj(p.get("info"))
            total = obj(info.get("total_token_usage"))
            if not total:
                return
            last = obj(info.get("last_token_usage"))
            usage = last or total
            if self.previous:
                delta = {k: count(v) - count(self.previous.get(k)) for k, v in total.items()}
                if delta.get("total_tokens") == 0:
                    return
                usage = last if any(v < 0 for v in delta.values()) else delta
            self.previous = total
            thread = identifier(p.get("thread_id")) or self.thread or self.key
            key = f"legacy:{thread}:{count(total.get('total_tokens')) or stamp}"
            self.record(key, usage, stamp, label(p.get("service_tier") or usage.get("service_tier")))
            self.pending_legacy = key

    def record(self, key, usage, stamp, request_tier="", request_model="", aliases=()):
        if not usage:
            return
        inputs, output = count(usage.get("input_tokens")), count(usage.get("output_tokens"))
        old = self.responses.get(key)
        if old is not None:
            # Cumulative counters are already differenced. Only modern records
            # can carry corrections. Never advance a later turn on a replay.
            if not self.modern:
                return
            cached = old.cached
            if "cached_input_tokens" in usage:
                cached = max(cached or 0, count(usage["cached_input_tokens"]))
            updated = replace(old, inputs=max(old.inputs, inputs), output=max(old.output, output),
                              cached=cached, reasoning=max(old.reasoning, count(usage.get("reasoning_output_tokens"))),
                              writes=max(old.writes, count(usage.get("cache_write_input_tokens"))),
                              model=old.model or request_model, tier=old.tier if old.recorded_tier else request_tier or old.tier,
                              recorded_tier=old.recorded_tier or bool(request_tier),
                              aliases=tuple(dict.fromkeys(old.aliases + aliases)))
            self.revise(key, old, updated)
            return
        self.request_tier = request_tier
        start, first = self.start, self.first
        already_ended = False
        end = stamp
        # Some writers flush the cumulative counter just before the ID-bearing
        # record. Match only within this request, even across incremental reads.
        if self.modern and self.pending_legacy is not None:
            pending, self.pending_legacy = self.pending_legacy, None
            prior = self.responses.get(pending)
            if (prior and abs(stamp - prior.end) <= 1 and
                    (inputs, output) == (prior.inputs, prior.output)):
                start, first, end = prior.start, prior.first, prior.end
                aliases += (fingerprint(pending),)
                already_ended = self.phase == "idle"
                self.replaced_legacy.add(pending)
                del self.responses[pending]
                self.epoch = object()
                self.changed = True
        if stamp >= self.midnight - 1800:
            if self.pending is not None:
                self.pending.add(key)
            self.responses[key] = Response(start, end, inputs, output, request_model or self.model, request_tier or self.tier,
                                           effort=self.effort, recorded_tier=bool(request_tier), aliases=aliases,
                                           first=first, reasoning=count(usage.get("reasoning_output_tokens")),
                                           cached=count(usage["cached_input_tokens"]) if "cached_input_tokens" in usage else None,
                                           writes=count(usage.get("cache_write_input_tokens")))
            self.changed = True
        if not already_ended:
            self.phase, self.start, self.streaming, self.first = "tools", stamp, False, 0

    def revise(self, key, old, updated):
        if updated != old:
            self.responses[key] = updated
            self.epoch = object()
            self.changed = True
            if self.pending is not None:
                self.pending.add(key)

    def new_blocks(self, blocks):
        # Only keep ephemeral signatures for the current reply. Repeated
        # blocks with new log timestamps must not extend the timing span.
        new = []
        for block in map(obj, blocks):
            kind = block.get("type")
            if kind not in ("text", "tool_use", "server_tool_use"):
                continue
            signature = hash((kind, identifier(block.get("id")) or
                              str(block.get("text") or block.get("input") or "")))
            if signature not in self.block_signatures:
                self.block_signatures.add(signature)
                new.append(block)
                if kind == "tool_use" and block.get("name") in ("Agent", "Task") and identifier(block.get("id")):
                    self.delegated.add(block["id"])
        return new

    @staticmethod
    def timing_block(blocks, stop):
        # A tool_use stop reason can be copied to the preceding thinking and
        # text rows. Wait for a real tool block before measuring that reply.
        return any(b.get("type") in ("tool_use", "server_tool_use") or
                   (stop != "tool_use" and b.get("type") == "text") for b in blocks)

    def close_blocks(self):
        key = self.block_key
        row = self.responses.get(key)
        if row and row.tool_pending:
            self.revise(key, row, replace(row, tool_pending=False))
        self.block_key = None

    def end_claude_turn(self, stamp):
        self.close_blocks()
        self.delegated.clear()
        self.phase, self.start, self.precise_start = "idle", 0, False
        self.turn_end = max(self.turn_end, stamp)

    def claude(self, row, stamp):
        if not self.entrypoint and row.get("entrypoint"):
            self.entrypoint = True
            if label(row.get("entrypoint")).startswith("claude-desktop"):
                self.source = "desktop"
                self.changed = True
        previous_identity = self.identity
        self.thread = self.thread or identifier(row.get("sessionId"))
        self.child |= row.get("isSidechain") is True or "subagents" in self.path.parts
        if self.child:
            self.agent_id = self.agent_id or identifier(row.get("agentId"))
        if self.identity != previous_identity:
            self.changed = True
        kind, msg = row.get("type"), obj(row.get("message"))
        content = msg.get("content")
        blocks = content if isinstance(content, list) else []
        if kind == "user" and not row.get("toolEndsTurn"):
            # A local command must neither begin a request nor renew an expired
            # one. Expanded custom prompts can also be isMeta, so check the text.
            first = obj(blocks[0]).get("text") if blocks else content
            if isinstance(first, str) and first.lstrip().startswith(CLAUDE_LOCAL_PREFIXES):
                return
        old = None
        aliases = ()
        if kind == "assistant":
            if row.get("isApiErrorMessage") or msg.get("model") == "<synthetic>":
                if row.get("isApiErrorMessage"):
                    self.last = max(self.last, stamp)
                    self.end_claude_turn(stamp)
                return
            key, provisional = claude_keys(row, msg)
            if provisional and self.resolved_ids.setdefault(provisional, key) == key:
                aliases = (fingerprint(provisional),)
                if provisional in self.earlier_completions:
                    self.earlier_completions.add(key)
                pending = self.responses.pop(provisional, None)
                if pending:
                    if self.block_key == provisional:
                        self.block_key = key
                    pending = replace(pending, aliases=aliases)
                    current = self.responses.get(key)
                    if current:
                        if (current.final, current.output, current.inputs) > (pending.final, pending.output, pending.inputs):
                            current, pending = pending, current
                        pending = completion_timing(pending, current)
                    self.responses[key] = pending
                    self.epoch = object()
                    self.changed = True
                    if self.pending is not None:
                        self.pending.discard(provisional)
                        self.removed.add(provisional)
                        self.pending.add(key)
            elif not provisional:
                key = self.resolved_ids.get(key, key) or identifier(row.get("uuid")) or f"{self.key}:{stamp}"
            if key in self.earlier_completions:
                return
            if stamp < self.midnight - 1800 and msg.get("stop_reason") is not None:
                # A cold scan still needs identities of completions outside the
                # graph lookback in case today's log replays an older turn.
                self.earlier_completions.add(key)
            old = self.responses.get(key)
            if old and old.final:
                # Grow counters once per message. Only distinct blocks from
                # the still-current reply can refine the timing endpoint.
                timing_end = old.timing_end
                tool_pending = old.tool_pending
                stop = msg.get("stop_reason")
                if (key == self.block_key and old.end <= stamp
                        and (stop is not None or any(obj(b).get("type") == "tool_use" for b in blocks))
                        and (not aliases or not old.aliases or aliases == old.aliases)
                        and stamp - (old.start or old.end) <= 900):
                    fresh = self.new_blocks(blocks)
                    if self.timing_block(fresh, stop):
                        timing_end = max(old.finished, stamp)
                        # A mirror can still be one line behind the first
                        # result. Hold the first legacy call from the outset.
                        tool_pending = (not old.finished and stop == "tool_use"
                                        and not self.has_api_starts and not self.delegated)
                        self.last = max(self.last, stamp)
                        # A later call in this reply invalidates the fallback
                        # generation start inferred from an earlier result.
                        if stamp >= old.finished and any(
                                b.get("type") in ("tool_use", "server_tool_use") for b in fresh):
                            self.phase, self.start = "tools", 0
                        for block in fresh:
                            self.tools.consume(block, stamp)
                updated = replace(old, **claude_counters(obj(msg.get("usage")), old),
                                  timing_end=timing_end, tool_pending=tool_pending,
                                  aliases=old.aliases or aliases,
                                  model=old.model or label(msg.get("model")))
                self.revise(key, old, updated)
                return
        self.last = max(self.last, stamp)
        # A replay may arrive after the next turn started. It must not relight
        # an interrupted turn, or end the pending request of the new turn.
        if old and stamp <= old.end and old.end <= self.turn_end:
            # Multiple messages can finish in the same timestamp tick. A
            # partial becoming final is new evidence, unlike a replay.
            if (stamp != old.end or stamp < self.turn_end or self.start > stamp
                    or msg.get("stop_reason") is None):
                return
        self.project = Path(label(row.get("cwd"))).name or self.project
        if kind in ("assistant", "user"):
            for block in blocks:
                self.tools.consume(block, stamp)

        if kind == "api-request":
            self.close_blocks()
            self.delegated.clear()
            self.begin(stamp)
            self.has_api_starts = self.precise_start = True
        elif kind == "user":
            interrupted = "[Request interrupted by user"
            if (row.get("toolEndsTurn") or label(content).startswith(interrupted)
                    or any(label(obj(b).get("text")).startswith(interrupted) for b in blocks)):
                self.end_claude_turn(stamp)
            elif not self.precise_start:
                results = [obj(b) for b in blocks if obj(b).get("type") == "tool_result"]
                current = self.responses.get(self.block_key)
                if (not results and row.get("isMeta") and current
                        and (self.phase == "tools" or current.tool_pending)):
                    # Claude can insert a tool annotation as a user text row.
                    return
                delegated = bool(self.delegated)
                for result in results:
                    self.delegated.discard(identifier(result.get("tool_use_id")))
                if results:
                    # Results can interleave with more blocks of the same
                    # message. Keep its identity and signatures even when a
                    # legacy log uses this timestamp to time the next reply.
                    if self.phase == "tools" and (self.has_api_starts or self.delegated):
                        return
                    if (self.phase == "tools" and not delegated and current
                            and current.final and not current.tool_pending):
                        self.revise(self.block_key, current, replace(current, tool_pending=True))
                else:
                    self.close_blocks()
                    self.delegated.clear()
                self.begin(stamp)
        elif kind == "system" and row.get("subtype") in ("api_error", "turn_duration", "stop_hook_summary"):
            self.end_claude_turn(stamp)
        elif kind == "assistant":
            usage = obj(msg.get("usage"))
            self.model = label(msg.get("model")) or self.model
            # A Claude speed belongs to this message. Preserve it across
            # partial updates but never carry it to a different response.
            if "speed" in usage or old is None:
                self.tier = label(usage.get("speed"))
            if "perTurnEffort" in row or "effort" in row or old is None:
                self.effort = label(row.get("perTurnEffort") or row.get("effort"))
            stop = msg.get("stop_reason")
            if key != self.block_key:
                self.close_blocks()
                self.block_key = key
                self.block_signatures.clear()
            self.new_blocks(blocks)
            timing_end = None
            if stop is not None and blocks and not self.timing_block(map(obj, blocks), stop):
                timing_end = 0.
            tool_pending = stop == "tool_use" and not self.has_api_starts and not self.delegated
            start = old.start if old else self.start
            if (usage or old) and stamp >= self.midnight - 1800:
                tier = old.tier if old and "speed" not in usage else self.tier
                end = max(stamp, old.end) if old else stamp
                if self.pending is not None:
                    self.pending.add(key)
                if old:
                    self.epoch = object()
                self.responses[key] = Response(
                    start, end, model=label(msg.get("model")) or (old.model if old else self.model), tier=tier,
                    effort=old.effort if old and "perTurnEffort" not in row and "effort" not in row else self.effort,
                    recorded_tier=bool(tier), aliases=aliases or (old.aliases if old else ()),
                    final=stop is not None, timing_end=timing_end, tool_pending=tool_pending,
                    first=min(old.first, stamp) if old else stamp,
                    **claude_counters(usage, old))
                self.changed = True
            self.precise_start = False
            if stop == "tool_use" or (stop is None and any(obj(b).get("type") == "tool_use" for b in blocks)):
                self.phase, self.start = "tools", 0
            elif stop is None or stop == "pause_turn":
                self.phase, self.start = "generating", start or stamp
            else:
                self.end_claude_turn(stamp)
                self.block_key = key  # Later content blocks can share this stop marker.


class TranscriptReader:
    session_type = Session

    def __init__(self, codex, claude, namespace=""):
        self.namespace = namespace
        self.roots = {"codex": [codex / "sessions", codex / "archived_sessions"],
                      "claude": [claude / "projects"]}
        self.files = {}
        self.selection = None
        self.summary = None
        self.next_scan = 0
        self.skipped = 0

    def scan(self, selected, now, midnight):
        if self.selection != (midnight, selected):
            self.files.clear()
            self.selection = midnight, selected
            self.next_scan = 0
            self.summary = None
        scanned = {}
        if now >= self.next_scan:
            paths = {}
            for source in selected:
                for root in self.roots[source]:
                    for path in root.rglob("*.jsonl*"):
                        try:
                            if not path.name.endswith((".jsonl", ".jsonl.zst")):
                                continue
                            info = path.lstat()
                            if filemode.S_ISREG(info.st_mode) and info.st_mtime >= midnight - 1800:
                                paths[path] = self.files.get(path) or self.session_type(path, source, midnight, self.namespace)
                                scanned[path] = info
                        except OSError:
                            continue
            if paths.keys() != self.files.keys():
                self.summary = None
            self.files = paths
            self.next_scan = now + 5
        self.skipped = 0
        for path, session in self.files.items():
            try:
                stat = scanned.get(path) or path.lstat()
                if not filemode.S_ISREG(stat.st_mode):
                    raise OSError("not a transcript")
                if session.signature == (stat.st_ino, stat.st_size, stat.st_mtime_ns):
                    self.skipped += session.incomplete
                    continue
                if session.signature and (path.suffix == ".zst" or stat.st_ino != session.signature[0]
                                          or stat.st_size <= session.signature[1]):
                    session = self.session_type(path, "codex" if session.source == "codex" else "claude",
                                                midnight, self.namespace)
                    self.files[path] = session
                    self.summary = None
                session.read(stat)
                self.skipped += session.incomplete
            except READ_ERRORS:
                self.skipped += 1
            if session.changed:
                self.summary = None
                session.changed = False
