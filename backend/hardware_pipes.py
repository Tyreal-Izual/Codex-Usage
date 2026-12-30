"""Pipe transport for a single local SSH child, independent of its remote OS."""
from __future__ import annotations

import os
import queue
import select
import subprocess
import threading
import time


def posix_chunks(proc, source, heartbeat):
    """Yield None on idle ticks so the supervisor can expire a silent child."""
    os.set_blocking(proc.stdin.fileno(), False)
    pending = memoryview(source)
    next_ping = time.monotonic() + 5
    while True:
        now = time.monotonic()
        if heartbeat and now >= next_ping and not pending:
            pending = memoryview(b".")
            next_ping = now + 5
        ready, writable, _ = select.select([proc.stdout], [proc.stdin] if pending else [], [], 0.2)
        if writable:
            pending = pending[os.write(proc.stdin.fileno(), pending):]
        yield os.read(proc.stdout.fileno(), 65536) if ready else None


def windows_chunks(proc, source, heartbeat):
    """Windows select() cannot poll pipes. Bound both the queue and each read.

    Keep writes off the supervisor too. A stalled SSH handshake can block even
    the initial script write. The owner terminates the child before closing us.
    """
    chunks = queue.Queue(maxsize=2)
    done = threading.Event()

    def post(data):
        while not done.is_set():
            try:
                chunks.put(data, timeout=0.2)
                return
            except queue.Full:
                pass

    def read():
        try:
            while not done.is_set():
                chunk = proc.stdout.read1(65536)
                post(chunk)
                if not chunk:
                    return
        except OSError as error:
            post(error)

    def write():
        try:
            proc.stdin.write(source)
            proc.stdin.flush()
            while heartbeat and not done.wait(5):
                proc.stdin.write(b".")
                proc.stdin.flush()
        except OSError as error:
            post(error)

    reader = threading.Thread(target=read, daemon=True, name="hardware-reader")
    writer = threading.Thread(target=write, daemon=True, name="hardware-writer")
    reader.start()
    writer.start()
    try:
        while True:
            try:
                data = chunks.get(timeout=0.2)
            except queue.Empty:
                data = None
            if isinstance(data, OSError):
                raise data
            yield data
    finally:
        done.set()
        reader.join(timeout=0.4)
        writer.join(timeout=0.4)


def frames(args, source, *, windows, heartbeat, active, timeout, limit):
    transport = windows_chunks if windows else posix_chunks
    with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, start_new_session=not windows) as proc:
        chunks = transport(proc, source, heartbeat)
        try:
            buffer = bytearray()
            deadline = time.monotonic() + timeout
            while active():
                if time.monotonic() >= deadline:
                    raise TimeoutError
                chunk = next(chunks)
                if chunk is None:
                    continue
                if not chunk:
                    raise ConnectionError
                buffer.extend(chunk)
                if len(buffer) > limit:
                    raise ValueError("Oversized frame")
                while b"\n" in buffer:
                    line, _, buffer = buffer.partition(b"\n")
                    if line.strip():
                        yield line
                        deadline = time.monotonic() + timeout
        finally:
            try:
                if proc.poll() is None:
                    proc.terminate()
                    try:
                        proc.wait(timeout=1)
                    except subprocess.TimeoutExpired:
                        proc.kill()
            finally:
                chunks.close()
