"""Public front door for the GPU model.

vLLM's own API key covers /v1 and leaves other paths on the same port open.
This proxy is the only process bound to a published port. It checks the same
bearer token and forwards only /v1 to vLLM on localhost.

Completions are forwarded as chunked bytes. Reading the whole upstream body
and then setting Content-Length made the website wait for the finished answer
and paint it in one shot.
"""

from __future__ import annotations

import hmac
import os
import socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib import error as urlerror
from urllib import request as urlrequest


def proxy_api_key() -> str:
    for name in ("VLLM_API_KEY", "RUNPOD_API_KEY"):
        value = (os.getenv(name) or "").strip()
        if value and value.lower() not in {"not-needed", "empty", "paste_here"}:
            return value
    return ""


def _authorized(header: str | None, expected: str) -> bool:
    if not expected:
        return False
    return hmac.compare_digest(header or "", f"Bearer {expected}")


def make_proxy_handler(upstream: str, api_key: str):
    upstream = upstream.rstrip("/")

    class ProxyHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def _send(self, status: int, body: bytes, content_type: str) -> None:
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _reject(self, status: int, message: str) -> None:
            self._send(status, f'{{"error":"{message}"}}'.encode(), "application/json")

        def _write_chunk(self, payload: bytes) -> None:
            if not payload:
                return
            self.wfile.write(f"{len(payload):X}\r\n".encode("ascii"))
            self.wfile.write(payload)
            self.wfile.write(b"\r\n")
            self.wfile.flush()

        def _finish_chunks(self) -> None:
            self.wfile.write(b"0\r\n\r\n")
            self.wfile.flush()

        def _forward(self) -> None:
            path = self.path.split("?", 1)[0]
            if path != "/v1" and not path.startswith("/v1/"):
                self._reject(404, "not found")
                return
            if not _authorized(self.headers.get("Authorization"), api_key):
                self._reject(401, "unauthorized")
                return
            length = int(self.headers.get("Content-Length") or "0")
            data = self.rfile.read(length) if length else None
            req = urlrequest.Request(f"{upstream}{self.path}", data=data, method=self.command)
            content_type = self.headers.get("Content-Type")
            if content_type:
                req.add_header("Content-Type", content_type)
            req.add_header("Authorization", f"Bearer {api_key}")
            try:
                upstream_resp = urlrequest.urlopen(req, timeout=180)
            except urlerror.HTTPError as exc:
                body = exc.read()
                self._send(exc.code, body, exc.headers.get("Content-Type") or "application/json")
                return
            except urlerror.URLError:
                self._reject(502, "model unavailable")
                return
            try:
                try:
                    self.connection.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                except OSError:
                    pass
                self.send_response(upstream_resp.status)
                self.send_header(
                    "Content-Type",
                    upstream_resp.headers.get("Content-Type") or "application/json",
                )
                self.send_header("Cache-Control", "no-cache, no-transform")
                self.send_header("X-Accel-Buffering", "no")
                self.send_header("Transfer-Encoding", "chunked")
                self.end_headers()
                while True:
                    # read() waits until it fills the size. read1() returns the
                    # next chunk vLLM already sent, so tokens leave immediately.
                    piece = upstream_resp.read1(8192)
                    if not piece:
                        break
                    self._write_chunk(piece)
                self._finish_chunks()
            finally:
                upstream_resp.close()

        def do_GET(self):  # noqa: N802
            self._forward()

        def do_POST(self):  # noqa: N802
            self._forward()

        def log_message(self, fmt: str, *args) -> None:
            return

    return ProxyHandler


def serve(host: str, port: int, upstream: str, api_key: str) -> None:
    if not api_key:
        raise RuntimeError("Refusing to publish the model proxy without VLLM_API_KEY")
    server = ThreadingHTTPServer((host, port), make_proxy_handler(upstream, api_key))
    server.serve_forever()


def main() -> None:
    host = os.environ.get("GPU_API_PROXY_HOST", "127.0.0.1")
    port = int(os.environ.get("GPU_API_PROXY_PORT", "8013"))
    upstream = os.environ.get("VLLM_UPSTREAM", "http://127.0.0.1:8010")
    serve(host, port, upstream, proxy_api_key())


if __name__ == "__main__":
    main()
