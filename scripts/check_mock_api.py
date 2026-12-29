"""macOS integration check. Loopback only, synthetic devices only, no proxy or external endpoints."""
from __future__ import annotations

import argparse
import base64
import hashlib
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
import plistlib
from pathlib import Path
import socket
import subprocess
import sys
from tempfile import TemporaryDirectory
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tests.test_report_preview import synthetic_sample

HEADERS = {"Host", "Content-Type", "Content-Length", "Accept", "User-Agent", "X-AgentSpeed-Device",
           "X-AgentSpeed-Timestamp", "X-AgentSpeed-Nonce", "X-AgentSpeed-Signature"}
BASE = "/api/agent-speed/v1/"


def raw(text):
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def check_shape(data, shape):
    assert isinstance(data, dict) and set(data) == set(shape)
    for key, nested in shape.items():
        if isinstance(nested, dict):
            check_shape(data[key], nested)
        elif nested is int:
            assert type(data[key]) is int and data[key] >= 0
        else:
            assert isinstance(data[key], nested)


def validate(data, device, details=False):
    numeric = (float, int)
    client = dict(app=str, version=str, platform=str, osMajor=int)
    shared = dict(schema=int, client=client, username=str, deviceId=str)
    if device:
        check_shape(data, dict(**shared, publicKey=dict(x=str, y=str, kty=str, crv=str)))
        assert data["publicKey"]["crv"] == "P-256" and data["publicKey"]["kty"] == "EC"
    else:
        if details:
            data = dict(data)
            expected = json.loads((ROOT / "macOS/Resources/report-preview.json").read_text())
            extra = {key: data.pop(key) for key in expected}
            for row in extra["quotas"]:
                tag = row.pop("account")
                assert len(tag) == 16 and all(c in "0123456789abcdef" for c in tag)
            assert extra == expected
        peak = dict(outputTokS=numeric, totalTokS=numeric)
        check_shape(data, dict(**shared, run=dict(id=str, seq=int), sentAt=str, windowMs=int, activity=str,
                   live=dict(**peak, estimatedShare=numeric, agents=dict(active=int, generating=int, tools=int)),
                   peak=peak, delta=dict(requests=int, input=int, output=int, cachedInput=int, cacheWriteInput=int,
                                         reasoning=int, measuredMs=int, measuredOutput=int),
                   title=dict(level=int, redline=numeric, heat=numeric, metric=str)))
        assert data["live"]["outputTokS"] == 122 and data["delta"]["output"] == 366
    assert data["client"]["app"] == "AgentSpeed" and data["schema"] == 1
    assert data["client"]["version"] == plistlib.loads((ROOT / "macOS/Info.plist").read_bytes())["CFBundleShortVersionString"]


def verify(headers, path, body, public, directory):
    """Independent OpenSSL verification of CryptoKit's v1 ES256 signature."""
    point = raw(public["x"]) + raw(public["y"])
    assert len(point) == 64
    spki = bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d03010703420004") + point
    (directory/"public.pem").write_bytes(b"-----BEGIN PUBLIC KEY-----\n" + base64.encodebytes(spki) +
                                          b"-----END PUBLIC KEY-----\n")
    signature = raw(headers["X-AgentSpeed-Signature"])
    assert len(signature) == 64
    def integer(component):
        value = component.lstrip(b"\x00") or b"\x00"
        if value[0] >= 128:
            value = b"\x00" + value
        return bytes([2, len(value)]) + value
    pair = integer(signature[:32]) + integer(signature[32:])
    (directory/"signature.der").write_bytes(bytes([48, len(pair)]) + pair)
    signed = "\n".join(["AGENTSPEED-V1", "POST", headers["Host"], path, headers["X-AgentSpeed-Timestamp"],
                        headers["X-AgentSpeed-Nonce"], headers["X-AgentSpeed-Device"],
                        hashlib.sha256(body).hexdigest()])
    subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-verify", str(directory/"public.pem"),
                    "-signature", str(directory/"signature.der")], input=signed.encode(), check=True)


def run(destination, details=False):
    packets = []
    class Receiver(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            assert self.client_address[0] == "127.0.0.1"
            assert set(self.headers) == HEADERS and len(self.headers) == len(HEADERS)
            assert self.headers["Host"] == f"127.0.0.1:{self.server.server_port}"
            assert self.path == BASE + ("devices" if not packets else "reports")
            size = int(self.headers["Content-Length"])
            assert 0 < size <= 16_384
            body = self.rfile.read(size)
            assert len(body) == size
            data = json.loads(body)
            validate(data, not packets, details)
            assert abs(time.time() - int(self.headers["X-AgentSpeed-Timestamp"])) < 30
            assert len(raw(self.headers["X-AgentSpeed-Nonce"])) == 16
            assert data["deviceId"] == self.headers["X-AgentSpeed-Device"]
            if packets:
                assert data["deviceId"] == packets[0][1]["deviceId"]
                assert data["username"] == packets[0][1]["username"]
            verify(self.headers, self.path, body, packets[0][1]["publicKey"] if packets else data["publicKey"], folder)
            head = self.raw_requestline + b"".join(f"{k}: {v}\r\n".encode() for k,v in self.headers.items())
            packets.append((head + b"\r\n" + body, data, body))
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b'{"accepted":true}')

    with TemporaryDirectory() as tmp, HTTPServer(("127.0.0.1", 0), Receiver) as server:
        folder = Path(tmp)
        sample = synthetic_sample()
        (folder/"sample.json").write_text(json.dumps(sample))
        env = dict(os.environ, USAGE_MOCK_PORT=str(server.server_port), USAGE_MOCK_FIXTURE_DIR=tmp,
                   USAGE_MOCK_DETAILS="1" if details else "0")
        subprocess.run(["xcrun","swift","test","--package-path","macOS","--scratch-path",".build/swift",
                        "--filter","MockReportTests/testLoopbackFixture"], cwd=ROOT, env=env, check=True)
        server.timeout = 6
        for index, kind in enumerate(("registration","report")):
            packet = (folder/(kind+".http")).read_bytes()
            assert b"\r\nHost: 127.0.0.1:" in packet
            thread = threading.Thread(target=server.handle_request,daemon=True)
            thread.start()
            with socket.create_connection(("127.0.0.1", server.server_port),timeout=6) as client:
                client.sendall(packet)
                with client.makefile("rb") as stream:
                    assert b" 200 " in stream.readline()
                    assert stream.read().endswith(b'{"accepted":true}')
            thread.join(7)
            assert len(packets)==index+1 and packet == packets[index][0]
            scope = "local extensions" if details and index else "required fields only"
            print(f"{kind}: exact HTTP bytes matched, {scope}, {len(packets[index][2])} body bytes")
        if destination:
            destination.mkdir(exist_ok=True,parents=True)
            for kind,(request,parsed,body) in zip(("registration","report"),packets):
                (destination/(kind+".http")).write_bytes(request)
                (destination/(kind+".json")).write_bytes(body)
                (destination/(kind+"-pretty.json")).write_text(json.dumps(parsed,indent=2)+"\n")


if __name__ == "__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("--out", type=Path, help="Write only the verified synthetic requests, never the signing key.")
    parser.add_argument("--details", action="store_true", help="Verify all eight optional local preview fields.")
    args = parser.parse_args()
    run(args.out, args.details)
