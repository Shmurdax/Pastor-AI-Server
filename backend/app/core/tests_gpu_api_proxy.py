"""The published model port accepts only an authorized /v1 call."""

from __future__ import annotations

import json
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from core.gpu_api_proxy import make_proxy_handler


class _Upstream(BaseHTTPRequestHandler):
    def do_POST(self):  # noqa: N802
        length = int(self.headers.get("Content-Length") or "0")
        self.rfile.read(length)
        if not str(self.headers.get("Authorization") or "").startswith("Bearer "):
            body = b'{"error":"upstream rejected"}'
            self.send_response(401)
        elif self.path.startswith("/v1/"):
            body = b'{"ok":true}'
            self.send_response(200)
        else:
            body = b'{"open":true}'
            self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt: str, *args) -> None:
        return


class _SlowUpstream(BaseHTTPRequestHandler):
    """Sends one SSE line, pauses, then finishes. A buffering proxy hides the pause."""

    def do_POST(self):  # noqa: N802
        length = int(self.headers.get("Content-Length") or "0")
        self.rfile.read(length)
        self.close_connection = True
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()

        def chunk(payload: bytes) -> None:
            self.wfile.write(f"{len(payload):X}\r\n".encode("ascii"))
            self.wfile.write(payload)
            self.wfile.write(b"\r\n")
            self.wfile.flush()

        chunk(b"data: hi\n\n")
        time.sleep(0.6)
        chunk(b"data: [DONE]\n\n")
        self.wfile.write(b"0\r\n\r\n")
        self.wfile.flush()

    def log_message(self, fmt: str, *args) -> None:
        return


class GpuApiProxyTests(unittest.TestCase):
    def test_forwards_v1_and_hides_other_paths(self):
        upstream = ThreadingHTTPServer(("127.0.0.1", 0), _Upstream)
        proxy = ThreadingHTTPServer(
            ("127.0.0.1", 0),
            make_proxy_handler(f"http://127.0.0.1:{upstream.server_address[1]}", "proxy-key"),
        )
        threads = []
        for server in (upstream, proxy):
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            threads.append(thread)
        base = f"http://127.0.0.1:{proxy.server_address[1]}"
        try:
            denied = Request(base + "/v1/models", method="GET")
            with self.assertRaises(HTTPError) as caught:
                urlopen(denied, timeout=5)
            self.assertEqual(caught.exception.code, 401)

            hidden = Request(
                base + "/invocations",
                data=b"{}",
                headers={"Authorization": "Bearer proxy-key", "Content-Type": "application/json"},
                method="POST",
            )
            with self.assertRaises(HTTPError) as caught:
                urlopen(hidden, timeout=5)
            self.assertEqual(caught.exception.code, 404)

            allowed = Request(
                base + "/v1/chat/completions",
                data=json.dumps({"model": "christianai"}).encode(),
                headers={"Authorization": "Bearer proxy-key", "Content-Type": "application/json"},
                method="POST",
            )
            with urlopen(allowed, timeout=5) as resp:
                self.assertEqual(resp.status, 200)
                self.assertEqual(json.loads(resp.read().decode())["ok"], True)
        finally:
            proxy.shutdown()
            upstream.shutdown()
            proxy.server_close()
            upstream.server_close()
            for thread in threads:
                thread.join(timeout=5)

    def test_streams_upstream_bytes_before_the_response_finishes(self):
        upstream = ThreadingHTTPServer(("127.0.0.1", 0), _SlowUpstream)
        proxy = ThreadingHTTPServer(
            ("127.0.0.1", 0),
            make_proxy_handler(f"http://127.0.0.1:{upstream.server_address[1]}", "proxy-key"),
        )
        threads = []
        for server in (upstream, proxy):
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            threads.append(thread)
        base = f"http://127.0.0.1:{proxy.server_address[1]}"
        try:
            request = Request(
                base + "/v1/chat/completions",
                data=b"{}",
                headers={"Authorization": "Bearer proxy-key", "Content-Type": "application/json"},
                method="POST",
            )
            started = time.monotonic()
            with urlopen(request, timeout=5) as resp:
                self.assertIsNone(resp.headers.get("Content-Length"))
                first = resp.readline()
                first_at = time.monotonic() - started
                rest = resp.read()
                done_at = time.monotonic() - started
            self.assertIn(b"data: hi", first)
            self.assertIn(b"[DONE]", rest)
            self.assertLess(first_at, 0.4)
            self.assertGreater(done_at - first_at, 0.4)
        finally:
            proxy.shutdown()
            upstream.shutdown()
            proxy.server_close()
            upstream.server_close()
            for thread in threads:
                thread.join(timeout=5)


if __name__ == "__main__":
    unittest.main()
