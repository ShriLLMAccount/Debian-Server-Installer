#!/usr/bin/env python3
"""Test-only HTTP proxy that lets a QEMU guest install Debian from deb.debian.org.

Why: in sandboxed CI or development containers the guest's user-mode network
often has no direct Internet route, and the host may only reach the outside
through an HTTPS (CONNECT) proxy. The Debian installer, in turn, speaks plain
HTTP to an optional proxy (``mirror/http/proxy``). This relay bridges the two:

    guest  --HTTP proxy-->  relay (127.0.0.1 on the host)  --HTTPS-->  deb.debian.org

Integrity does not depend on the relay: APT and the installer verify the
signed ``InRelease``/``Release`` files with the Debian archive keyring and
every downloaded file against the signed hashes.

Hard limits, so the relay cannot be used as a general proxy:

* binds to a loopback address only;
* GET and HEAD only, no CONNECT;
* only ``deb.debian.org`` and ``security.debian.org`` are accepted as request
  hosts, both served from ``https://deb.debian.org`` (which also carries
  ``/debian-security``);
* only paths under ``/debian/`` or ``/debian-security/`` made of safe
  characters, with no ``..`` segments, query strings or fragments;
* only immutable files (``/pool/`` and ``/by-hash/``) are cached.

Usage: mirror-relay.py --port 3142 --cache DIR [--listen 127.0.0.1]
Upstream HTTPS goes through ``HTTPS_PROXY`` if set (standard urllib rules).
"""

from __future__ import annotations

import argparse
import http.server
import ipaddress
import os
import re
import shutil
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

UPSTREAM = "https://deb.debian.org"
ALLOWED_HOSTS = {
    "deb.debian.org": ("/debian/", "/debian-security/"),
    "security.debian.org": ("/debian-security/",),
}
# Raw request paths may carry percent escapes: APT encodes "+" and "~" in
# package file names (libc6_2.41-12%2bdeb13u6_amd64.deb). Every safety check
# runs on the decoded path, which must use the plain character set (so an
# escaped "/", "." or "%" cannot smuggle in traversal or double encoding).
SAFE_RAW_PATH = re.compile(r"^/(?:[A-Za-z0-9._+~/-]|%[0-9A-Fa-f]{2})+$")
SAFE_PATH = re.compile(r"^/[A-Za-z0-9._+~/-]+$")
CACHEABLE = re.compile(r"/(pool|by-hash)/")
CHUNK = 256 * 1024
FORWARD_HEADERS = ("Content-Type", "Last-Modified", "ETag")


def check_request_target(target: str, host_header: str | None) -> tuple[str, str]:
    """Return (host, path) for an allowed request target or raise ValueError.

    Accepts absolute-form (``http://deb.debian.org/debian/...``, sent to a
    proxy) and origin-form (``/debian/...`` with a Host header).
    """
    if target.startswith("/"):
        host = (host_header or "").split(":", 1)[0].lower()
        path = target
    else:
        parts = urllib.parse.urlsplit(target)
        if parts.scheme != "http" or parts.username or parts.password:
            raise ValueError("only plain http:// targets without credentials")
        if parts.port not in (None, 80):
            raise ValueError("only port 80 targets")
        if parts.query or parts.fragment:
            raise ValueError("query strings and fragments are not allowed")
        host = (parts.hostname or "").lower()
        path = parts.path
    if "?" in path or "#" in path:
        raise ValueError("query strings and fragments are not allowed")
    prefixes = ALLOWED_HOSTS.get(host)
    if prefixes is None:
        raise ValueError(f"host {host!r} is not allowed")
    if not SAFE_RAW_PATH.match(path):
        raise ValueError("unsafe path")
    decoded = decoded_path(path)
    if not SAFE_PATH.match(decoded) or ".." in decoded.split("/") or "//" in decoded:
        raise ValueError("unsafe path")
    if not decoded.startswith(prefixes):
        raise ValueError(f"path not allowed for {host}")
    return host, path


def decoded_path(path: str) -> str:
    """Percent-decoded form of a request path (used for checks and the cache)."""
    return urllib.parse.unquote(path, errors="strict")


class Relay(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, addr: tuple[str, int], cache: Path, log) -> None:
        super().__init__(addr, Handler)
        self.cache = cache
        self.log = log
        self.lock = threading.Lock()
        self.stats = {"requests": 0, "hits": 0, "bytes": 0, "errors": 0}


class Handler(http.server.BaseHTTPRequestHandler):
    server: Relay
    protocol_version = "HTTP/1.1"
    server_version = "dsi-test-mirror-relay"

    def log_message(self, fmt: str, *args) -> None:  # noqa: D102 - quiet default
        return

    def _log(self, status: int, size: int, note: str = "") -> None:
        stamp = time.strftime("%Y-%m-%dT%H:%M:%S")
        line = f"{stamp} {self.command} {self.path} {status} {size} {note}\n"
        with self.server.lock:
            self.server.stats["requests"] += 1
            self.server.stats["bytes"] += size
            if status >= 400:
                self.server.stats["errors"] += 1
            if note == "hit":
                self.server.stats["hits"] += 1
            self.server.log.write(line)
            self.server.log.flush()

    def _error(self, status: int, note: str) -> None:
        body = (note + "\n").encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)
        self._log(status, 0, note)

    def do_CONNECT(self) -> None:  # noqa: N802 - http.server naming
        self.close_connection = True
        self._error(405, "CONNECT is not supported")

    def do_POST(self) -> None:  # noqa: N802
        self.close_connection = True
        self._error(405, "only GET and HEAD")

    do_PUT = do_DELETE = do_PATCH = do_OPTIONS = do_POST  # noqa: N815

    def do_HEAD(self) -> None:  # noqa: N802
        self.do_GET()

    def do_GET(self) -> None:  # noqa: N802
        try:
            _host, path = check_request_target(self.path, self.headers.get("Host"))
        except ValueError as exc:
            self.close_connection = True
            self._error(403, f"refused: {exc}")
            return
        # The upstream request keeps APT's encoding; the cache is keyed on
        # the decoded name so encoded and plain requests share one entry.
        cached = self.server.cache / decoded_path(path).lstrip("/")
        if CACHEABLE.search(path) and cached.is_file():
            self._send_file(cached)
            return
        self._fetch(path, cached if CACHEABLE.search(path) else None)

    def _send_file(self, file: Path) -> None:
        size = file.stat().st_size
        self.send_response(200)
        self.send_header("Content-Length", str(size))
        self.send_header("Content-Type", "application/octet-stream")
        self.end_headers()
        if self.command != "HEAD":
            with file.open("rb") as fh:
                shutil.copyfileobj(fh, self.wfile, CHUNK)
        self._log(200, size, "hit")

    def _fetch(self, path: str, cache_to: Path | None) -> None:
        req = urllib.request.Request(UPSTREAM + path, method=self.command)  # noqa: S310
        req.add_header("User-Agent", "dsi-test-mirror-relay")
        try:
            resp = urllib.request.urlopen(req, timeout=60)  # noqa: S310 - fixed scheme
        except urllib.error.HTTPError as exc:
            exc.close()
            self._error(exc.code, f"upstream {exc.code}")
            return
        except (urllib.error.URLError, OSError) as exc:
            self.close_connection = True
            self._error(502, f"upstream unreachable: {exc}")
            return
        with resp:
            length = resp.headers.get("Content-Length")
            self.send_response(resp.status)
            for name in FORWARD_HEADERS:
                if resp.headers.get(name):
                    self.send_header(name, resp.headers[name])
            if length is not None:
                self.send_header("Content-Length", length)
            else:
                # Without a length the end of the body is the end of the
                # connection.
                self.close_connection = True
            self.end_headers()
            if self.command == "HEAD":
                self._log(resp.status, 0, "head")
                return
            self._stream(resp, length, cache_to)

    def _stream(self, resp, length: str | None, cache_to: Path | None) -> None:
        tmp = None
        sent = 0
        client_ok = True
        try:
            if cache_to is not None and length is not None:
                cache_to.parent.mkdir(parents=True, exist_ok=True)
                fd, name = tempfile.mkstemp(dir=cache_to.parent, prefix=".part-")
                tmp = (os.fdopen(fd, "wb"), Path(name))
            while True:
                chunk = resp.read(CHUNK)
                if not chunk:
                    break
                sent += len(chunk)
                if tmp is not None:
                    tmp[0].write(chunk)
                if client_ok:
                    try:
                        self.wfile.write(chunk)
                    except OSError:
                        # Keep downloading so the cache entry completes.
                        client_ok = False
                        self.close_connection = True
                        if tmp is None:
                            break
        except OSError as exc:
            self.close_connection = True
            self._log(502, sent, f"upstream read failed: {exc}")
            if tmp is not None:
                tmp[0].close()
                tmp[1].unlink(missing_ok=True)
            return
        if tmp is not None:
            tmp[0].close()
            if length is not None and sent == int(length):
                os.replace(tmp[1], cache_to)
            else:
                tmp[1].unlink(missing_ok=True)
        self._log(200, sent, "miss" if client_ok else "client-gone")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--listen", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=3142)
    ap.add_argument("--cache", type=Path, required=True)
    ap.add_argument("--log", type=Path, help="request log (default: stderr)")
    args = ap.parse_args(argv)
    try:
        if not ipaddress.ip_address(args.listen).is_loopback:
            ap.error("--listen must be a loopback address")
    except ValueError:
        ap.error("--listen must be an IP address")
    if not 1 <= args.port <= 65535:
        ap.error("--port out of range")
    args.cache.mkdir(parents=True, exist_ok=True)
    log = args.log.open("a", encoding="utf-8") if args.log else sys.stderr
    srv = Relay((args.listen, args.port), args.cache, log)
    print(f"relay listening on {args.listen}:{args.port}", file=sys.stderr, flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()
        log.write(f"stats {srv.stats}\n")
        log.flush()
    return 0


if __name__ == "__main__":
    sys.exit(main())
