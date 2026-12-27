"""Read-only SSH worker. Only the fields assembled here leave the host."""
from __future__ import annotations

import json
import os
from pathlib import Path
import sys
import threading
import time

from activity_reader import TranscriptReader, fingerprint


def metrics(session, reset):
    # Send only new or revised responses, including Claude streaming updates.
    keys = session.responses if reset else session.pending
    rows = {}
    for key in keys:
        r = session.responses.get(key)
        if r is not None:
            rows[fingerprint(key)] = [r.start, r.end, r.inputs, r.output, r.model, r.tier,
                                      r.final, r.first, r.cached, r.reasoning,
                                      r.writes, r.hour_writes, r.effort, r.recorded_tier]
    session.pending.clear()
    # Only equality within this bounded sample matters. Never forward tool
    # names, argument hashes, call IDs, command text, file or project names.
    groups = {}
    tools = [[t.start, groups.setdefault(t.signature, len(groups)), t.end, t.failed]
             for t in session.tools.calls.values()]
    return dict(reset=reset, identity=session.identity, source=session.source,
                chatgpt_review=session.chatgpt_review,
                archived="archived_sessions" in session.path.parts, compressed=session.path.suffix == ".zst",
                created=session.created, last=session.last, start=session.start,
                phase=session.phase, child=session.child, offset=session.offset,
                model=session.model, effort=session.effort, tier=session.request_tier or session.tier,
                replaced=[fingerprint(k) for k in session.replaced_legacy], responses=rows, tools=tools)


class Stream:
    def __init__(self, codex, claude, namespace):
        self.reader = TranscriptReader(codex, claude, namespace)
        self.previous = {}
        self.board = False
        self.selection = None

    def read(self, enabled, midnight, board=False):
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
        return dict(version=1, reset=reset, files=files, removed=removed, skipped=reader.skipped,
                    missingSources=missing)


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
        result = stream.read(request["sources"], request["midnight"], request.get("board", False))
        result["clock"] = [received, time.time()]
        print(json.dumps(result, separators=(",", ":"), allow_nan=False), flush=True)
        last_wait[0] = time.monotonic()


if __name__ == "__main__":
    run()
