"""Per-host history deltas. Response identities live only in helper memory."""
from __future__ import annotations

import base64
from dataclasses import dataclass, field
import json
from pathlib import Path
import re
import subprocess
import time
from types import SimpleNamespace
import zlib

from activity_reader import fingerprint
from ssh_live import counter, digest, require, response, timestamp, worker_payload
from ssh_usage import run_worker

MAX_REPLY = 96 * 1024 * 1024


def decode_file(key, item, sources):
    require(isinstance(item, dict))
    source = item["source"]
    require(source in ("codex", "claude", "desktop") and
            ("claude" if source == "desktop" else source) in sources)
    signature = item["signature"]
    require(type(signature) is list and len(signature) == 4 and all(type(n) is int for n in signature))
    require(type(item["child"]) is bool and type(item["incomplete"]) is bool)
    require(isinstance(item["responses"], dict) and isinstance(item["replaced"], list))
    return SimpleNamespace(path=Path(key), source=source, signature=signature,
                           chatgpt_review=source == "codex" and item.get("chatgpt_review") is True,
                           local_runtime=source == "codex" and item.get("local_runtime") is True,
                           child=item["child"], created=timestamp(item["created"]),
                           incomplete=item["incomplete"], response_key=digest,
                           replaced_legacy={digest(k) for k in item["replaced"]},
                           responses={digest(k): response(v) for k, v in item["responses"].items()})


@dataclass
class HostHistory:
    sources: frozenset
    floor: float
    files: dict = field(default_factory=dict)
    synced: float | None = None
    attempted: float = 0
    skipped: int = 0
    stale: bool = False
    revision: object = field(default_factory=object)

    def read(self, host, floor, force, offline):
        now = time.monotonic()
        if not force and offline:
            self.stale = True
            return self
        if not force and self.attempted and self.floor <= floor and now - self.attempted < 60:
            return self
        self.attempted = now
        known = {k: f.signature for k, f in self.files.items() if not f.incomplete} if self.floor <= floor else {}
        request = dict(sources=sorted(self.sources), floor=floor, namespace=fingerprint(host), known=known)
        payload = worker_payload(history=True) + (json.dumps(request, separators=(",", ":")) + "\n").encode("ascii")
        try:
            result = run_worker(host, payload, "No supported sessions")
            require(len(result) <= MAX_REPLY)
            packed = base64.b64decode(result.strip(), validate=True)
            decoder = zlib.decompressobj()
            raw = decoder.decompress(packed, MAX_REPLY)
            require(decoder.eof and not decoder.unused_data)
            frame = json.loads(raw)
            require(type(frame) is dict and type(frame["files"]) is dict)
            files = {}
            changed = self.files.keys() != frame["files"].keys()
            for k, row in frame["files"].items():
                require(re.fullmatch("[a-f0-9]{64}", k))
                if row is None:
                    require(k in known)
                    files[k] = self.files[k]
                else:
                    files[k] = decode_file(k, row, self.sources)
                    changed = True
            skipped = counter(frame["skipped"])
        except (OSError, ValueError, TypeError, KeyError, OverflowError, RecursionError, zlib.error, subprocess.SubprocessError):
            # Preserve the last validated snapshot atomically, including on timeout.
            self.stale = True
            return self
        self.files = files
        self.floor = floor
        self.synced = time.time()
        self.skipped = skipped + sum(f.incomplete for f in files.values())
        self.stale = False
        if changed:
            self.revision = object()
        return self
