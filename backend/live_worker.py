"""Read-only SSH worker. Only the fields assembled here leave the host."""
from __future__ import annotations

import json
import os
from pathlib import Path
import stat
import sys
import threading
import time

from activity_reader import Session, TranscriptReader, fingerprint, obj


def display_name(value):
    if not isinstance(value, str):
        return ""
    name = " ".join(value[:512].split())
    return "".join(c for c in name if c.isprintable()).strip()[:96]


class RemoteSession(Session):
    """Only explicit naming metadata. A Codex 'title' can be the first prompt."""
    explicit_name = ""
    suggested_name = ""

    def decode_line(self, line):
        row = json.loads(line)
        # Claude title records need not have a timestamp.
        if self.source != "codex" and isinstance(row, dict):
            kind = row.get("type")
            if kind == "custom-title":
                self.explicit_name = display_name(row.get("customTitle"))
            elif kind == "ai-title":
                self.suggested_name = display_name(row.get("aiTitle"))
        return row

    def codex(self, row, stamp):
        p = obj(row.get("payload"))
        if row.get("type") == "session_meta" and not self.created:
            self.suggested_name = display_name(p.get("agent_nickname"))
            self.explicit_name = display_name(p.get("thread_name"))
        elif (row.get("type") == "event_msg" and p.get("type") == "thread_name_updated"
              and p.get("thread_id") == self.thread and self.thread):
            self.explicit_name = display_name(p.get("thread_name"))
        super().codex(row, stamp)


class ThreadNames:
    """Resolve the requested opaque row IDs on the host, outside the usage deltas."""
    def __init__(self, codex):
        self.path = codex / "session_index.jsonl"
        self.signature = None
        self.index = {}

    def refresh(self):
        try:
            info = self.path.lstat()
            if not stat.S_ISREG(info.st_mode):
                self.signature = None
                self.index.clear()
                return
            signature = info.st_ino, info.st_size, info.st_mtime_ns
            if signature == self.signature:
                return
            # Renames append a new record. Bound work on very large indexes.
            limit = 4 * 1024 * 1024
            with self.path.open("rb") as handle:
                handle.seek(max(0, info.st_size - limit))
                lines = handle.read(limit).splitlines()
        except OSError:
            self.signature = None
            self.index.clear()
            return
        names = {}
        for line in lines:
            if len(line) > 16384:
                continue
            try:
                row = obj(json.loads(line))
            except (ValueError, RecursionError):
                continue
            if isinstance(row.get("id"), str) and "thread_name" in row:
                names[row["id"]] = display_name(row["thread_name"])
        self.signature, self.index = signature, names

    def resolve(self, sessions, requested):
        result = {}
        wanted = set(requested)
        refreshed = False
        for session in sessions:
            identity = session.identity
            if identity not in wanted:
                continue
            name = session.explicit_name
            if session.source == "codex" and session.thread:
                if not refreshed:
                    self.refresh()
                    refreshed = True
                name = self.index.get(session.thread, name)
            if name or session.suggested_name:
                result[identity] = name or session.suggested_name
        return result


def metrics(session, reset):
    # Send only new or revised responses, including Claude streaming updates.
    keys = session.responses if reset else session.pending
    rows = {}
    for key in keys:
        r = session.responses.get(key)
        if r is not None:
            rows[fingerprint(key)] = [r.start, r.end, r.inputs, r.output, r.model, r.tier,
                                      r.final, r.first, r.cached, r.reasoning,
                                      r.writes, r.hour_writes, r.effort, r.recorded_tier, *r.aliases]
    session.pending.clear()
    removed = [] if reset else [fingerprint(k) for k in session.removed]
    session.removed.clear()
    # Only equality within this bounded sample matters. Never forward tool
    # names, argument hashes, call IDs, command text, file or project names.
    groups = {}
    tools = [[t.start, groups.setdefault(t.signature, len(groups)), t.end, t.failed]
             for t in session.tools.calls.values()]
    return dict(reset=reset, deleted=removed, identity=session.identity, source=session.source,
                chatgpt_review=session.chatgpt_review, local_runtime=session.local_runtime,
                archived="archived_sessions" in session.path.parts, compressed=session.path.suffix == ".zst",
                created=session.created, last=session.last, start=session.start,
                phase=session.phase, child=session.child, offset=session.offset,
                model=session.model, effort=session.effort, tier=session.request_tier or session.tier,
                replaced=[fingerprint(k) for k in session.replaced_legacy], responses=rows, tools=tools)


class Stream:
    def __init__(self, codex, claude, namespace):
        self.reader = TranscriptReader(codex, claude, namespace)
        self.reader.session_type = RemoteSession
        self.names = ThreadNames(codex)
        self.previous = {}
        self.board = False
        self.selection = None

    def read(self, enabled, midnight, board=False, name_ids=()):
        reader = self.reader
        selected = frozenset(enabled).intersection(reader.roots)
        reset = self.selection != (selected, midnight)
        if reset:
            self.previous.clear()
            self.selection = selected, midnight
        reader.scan(selected, time.time(), midnight)
        files = {}
        current = {}
        for session in reader.files.values():
            prior, signature = self.previous.get(session.key, (None, None))
            current[session.key] = (session, session.signature)
            if prior is not session or signature != session.signature or session.pending or (session.child and self.board != board):
                files[session.key] = metrics(session, prior is not session)
                if board and session.parent_identity:
                    files[session.key]["parent"] = session.parent_identity
        self.board = board
        removed = list(self.previous.keys() - current.keys())
        self.previous = current
        missing = sorted(s for s in selected if not any(p.is_dir() for p in reader.roots[s]))
        result = dict(version=1, reset=reset, files=files, removed=removed, skipped=reader.skipped,
                      missingSources=missing)
        if name_ids:
            result["threadNames"] = self.names.resolve(reader.files.values(), name_ids)
        return result


def run():
    codex = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex").expanduser()
    claude = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude").expanduser()
    # A dropped network may leave the server-side pipe open. Expire the
    # temporary worker even in that case. No timeout while reading a log.
    last_wait = [time.monotonic()]

    def expire():
        while True:
            time.sleep(10)
            waiting = last_wait[0]
            if waiting and time.monotonic() - waiting >= 45:
                os._exit(0)

    threading.Thread(target=expire, daemon=True).start()
    stream = None
    # One reply per poll. SSH EOF ends the process without a resident service.
    for line in sys.stdin:
        received = time.time()
        last_wait[0] = 0
        request = json.loads(line)
        if stream is None:
            stream = Stream(codex, claude, request["namespace"])
        result = stream.read(request["sources"], request["midnight"], request.get("board", False),
                             request.get("nameIDs", ()))
        result["clock"] = [received, time.time()]
        print(json.dumps(result, separators=(",", ":"), allow_nan=False), flush=True)
        last_wait[0] = time.monotonic()


if __name__ == "__main__":
    run()
