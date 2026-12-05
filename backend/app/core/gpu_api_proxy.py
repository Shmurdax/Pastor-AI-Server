"""Public front door for the GPU model.

vLLM's own API key covers /v1 and leaves other paths on the same port open.
This proxy is the only process bound to a published port. It checks the same
bearer token and forwards only /v1 to vLLM on localhost.
"""

from __future__ import annotations

import hmac
import os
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
                with urlrequest.urlopen(req, timeout=180) as resp:
                    body = resp.read()
                    self._send(resp.status, body, resp.headers.get("Content-Type") or "application/json")
            except urlerror.HTTPError as exc:
                body = exc.read()
                self._send(exc.code, body, exc.headers.get("Content-Type") or "application/json")
            except urlerror.URLError:
                self._reject(502, "model unavailable")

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
    host = os.environ.get("GPU_API_PROXY_HOST", "0.0.0.0")
    port = int(os.environ.get("GPU_API_PROXY_PORT", "8013"))
    upstream = os.environ.get("VLLM_UPSTREAM", "http://127.0.0.1:8010")
    serve(host, port, upstream, proxy_api_key())


if __name__ == "__main__":
    main()
