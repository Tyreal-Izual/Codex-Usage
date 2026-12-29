"""Shared history reader and temporary, read-only SSH worker (Python 3.7+)."""
from __future__ import annotations

import base64
from contextlib import contextmanager
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import zlib

from activity_reader import Session, fingerprint, zstd, READ_ERRORS


_ENVELOPE = re.compile(rb'^\{"timestamp":"([0-9TtZz: +.-]+)","type":"(\w+)","payload":\{"type":"(\w+)"')


class HistorySession(Session):
    # Preserve response start/end signals for speed, without building tool timelines.
    def __init__(self, *args):
        super().__init__(*args)
        self.tools.consume = lambda item, stamp: None

    def open_log(self):
        if self.path.suffix != ".zst" or zstd is not None:
            return super().open_log()
        return self._fallback()

    @contextmanager
    def _fallback(self):
        # Older remote Pythons often have a system zstd or the Anaconda
        # zstandard package. Decode in place, never ship transcript bytes.
        try:
            import zstandard
        except ImportError:
            binary = shutil.which("zstd") if os.name == "posix" else None
            if not binary:
                raise OSError("zstd unavailable")
            with subprocess.Popen([binary, "-qdc", "--", str(self.path)], stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as proc:
                yield proc.stdout
                if proc.wait() != 0:
                    raise OSError("unreadable zstd log")
        else:
            try:
                with self.path.open("rb") as raw, io.BufferedReader(
                        zstandard.ZstdDecompressor().stream_reader(raw, read_across_frames=True)) as stream:
                    yield stream
            except zstandard.ZstdError as exc:
                raise OSError("unreadable zstd log") from exc

    def decode_line(self, line):
        # Reduce standard Codex tool envelopes to their timing signals only.
        # Nonstandard field order or inherited child history uses the full parser.
        if self.source == "codex" and len(line) > 1024:
            head = line[:256]
            if b'"type":"compacted","payload":' in head:
                return {}
            match = _ENVELOPE.match(head)
            if match:
                stamp, kind, event = match.groups()
                if kind == b"event_msg" and event in (b"item_completed", b"item_started", b"agent_message",
                                                      b"agent_reasoning", b"exec_command_end"):
                    return {}
                if kind == b"response_item" and not self.boundary and (
                        event.endswith((b"_output", b"_call")) or event == b"reasoning"):
                    return {"type": "response_item", "timestamp": stamp.decode(),
                            "payload": {"type": event.decode()}}
        return json.loads(line)


def inventory(roots, sources, floor, namespace, known):
    """Return only changed file metadata. No raw paths, request IDs, or tool data."""
    files = {}
    skipped = 0
    available = False
    for source in sources:
        for root in roots[source]:
            if not root.is_dir():
                continue
            available = True
            for path in root.rglob("*.jsonl*"):
                if not path.name.endswith((".jsonl", ".jsonl.zst")):
                    continue
                key = hashlib.sha256(str(path).encode(errors="replace")).hexdigest()
                try:
                    info = path.lstat()
                    if not stat.S_ISREG(info.st_mode) or info.st_mtime < floor - 1800:
                        continue
                    signature = [info.st_size, info.st_mtime_ns, info.st_ctime_ns, info.st_ino]
                    if known.get(key) == signature:
                        files[key] = None
                        continue
                    session = HistorySession(path, source, floor, namespace)
                    session.read(info)
                except READ_ERRORS:
                    skipped += 1
                    if key in known:
                        files[key] = None
                    continue
                rows = {}
                for k, r in session.responses.items():
                    if r.end >= floor:
                        rows[fingerprint(k)] = [r.start, r.end, r.inputs, r.output, r.model, r.tier,
                                                r.final, 0, r.cached, 0, r.writes, r.hour_writes]
                        if r.aliases:
                            rows[fingerprint(k)].extend(["", False, *r.aliases])
                files[key] = dict(signature=signature, source=session.source, child=session.child,
                                  chatgpt_review=session.chatgpt_review, local_runtime=session.local_runtime,
                                  created=session.created, incomplete=session.incomplete,
                                  replaced=[fingerprint(k) for k in session.replaced_legacy], responses=rows)
    if not available:
        raise FileNotFoundError
    return dict(files=files, skipped=skipped)


def run():
    if hasattr(os, "nice"):
        try:
            os.nice(10)
        except OSError:
            pass
    codex = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex").expanduser()
    claude = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude").expanduser()
    roots = {"codex": [codex / "sessions", codex / "archived_sessions"], "claude": [claude / "projects"]}
    request = json.loads(sys.stdin.readline())
    try:
        data = inventory(roots, request["sources"], request["floor"], request["namespace"], request["known"])
    except FileNotFoundError:
        sys.exit(3)
    encoded = json.dumps(data, separators=(",", ":"), allow_nan=False).encode("ascii")
    print(base64.b64encode(zlib.compress(encoded, 3)).decode("ascii"))
