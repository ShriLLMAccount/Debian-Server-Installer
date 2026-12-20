"""Tests for the VM-test mirror relay (tests/virtual-machine/mirror-relay.py).

Tier: unit (real sockets on 127.0.0.1, fake upstream; no Internet access).
"""

from __future__ import annotations

import http.client
import http.server
import importlib.util
import io
import threading
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
_spec = importlib.util.spec_from_file_location("mirror_relay", REPO / "tests" / "virtual-machine" / "mirror-relay.py")
relay = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(relay)


@pytest.mark.parametrize(
    "target,host",
    [
        ("http://deb.debian.org/debian/dists/trixie/InRelease", None),
        ("http://deb.debian.org/debian/pool/main/b/bash/bash_5.2.37-2_amd64.deb", None),
        ("http://deb.debian.org:80/debian-security/dists/trixie-security/InRelease", None),
        ("http://security.debian.org/debian-security/dists/trixie-security/Release", None),
        ("/debian/dists/trixie/main/installer-amd64/current/images/MANIFEST", "deb.debian.org"),
        ("/debian/pool/main/libg/libgcc/libgcc-s1_14.2.0+1_amd64.deb", "deb.debian.org:80"),
    ],
)
def test_allowed_targets(target, host):
    got_host, path = relay.check_request_target(target, host)
    assert got_host in relay.ALLOWED_HOSTS
    assert path.startswith(("/debian/", "/debian-security/"))


@pytest.mark.parametrize(
    "target,host",
    [
        ("http://example.com/debian/dists/trixie/InRelease", None),
        ("https://deb.debian.org/debian/dists/trixie/InRelease", None),
        ("http://user:pw@deb.debian.org/debian/x", None),
        ("http://deb.debian.org:8080/debian/x", None),
        ("http://deb.debian.org/debian/x?y=1", None),
        ("http://deb.debian.org/debian/../etc/passwd", None),
        ("http://deb.debian.org/debian//pool/x", None),
        ("http://deb.debian.org/etc/passwd", None),
        ("http://deb.debian.org/debian/pool/a b", None),
        ("http://security.debian.org/debian/pool/x", None),
        ("deb.debian.org:443", None),
        ("/debian/pool/x", "evil.example"),
        ("/debian/pool/x", None),
        ("/debian/pool/%2e%2e/x", "deb.debian.org"),
    ],
)
def test_refused_targets(target, host):
    with pytest.raises(ValueError):
        relay.check_request_target(target, host)


class _Upstream(http.server.BaseHTTPRequestHandler):
    files: dict[str, bytes] = {}

    def log_message(self, *args):
        return

    def do_GET(self):  # noqa: N802
        body = self.files.get(self.path)
        if body is None:
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Content-Type", "application/octet-stream")
        self.end_headers()
        if self.command == "GET":
            self.wfile.write(body)

    do_HEAD = do_GET  # noqa: N815


@pytest.fixture
def servers(tmp_path, monkeypatch):
    up = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _Upstream)
    threading.Thread(target=up.serve_forever, daemon=True).start()
    monkeypatch.setattr(relay, "UPSTREAM", f"http://127.0.0.1:{up.server_address[1]}")
    log = io.StringIO()
    rl = relay.Relay(("127.0.0.1", 0), tmp_path / "cache", log)
    threading.Thread(target=rl.serve_forever, daemon=True).start()
    _Upstream.files = {
        "/debian/pool/main/h/hello/hello_1_amd64.deb": b"D" * 600_000,
        "/debian/dists/trixie/InRelease": b"signed index v1",
    }
    yield rl, tmp_path / "cache"
    rl.shutdown()
    up.shutdown()
    rl.server_close()
    up.server_close()


def _get(rl, target, method="GET", headers=None):
    conn = http.client.HTTPConnection("127.0.0.1", rl.server_address[1], timeout=10)
    conn.request(method, target, headers=headers or {})
    resp = conn.getresponse()
    body = resp.read()
    conn.close()
    return resp.status, body


def test_pool_files_are_relayed_and_cached(servers):
    rl, cache = servers
    url = "http://deb.debian.org/debian/pool/main/h/hello/hello_1_amd64.deb"
    status, body = _get(rl, url)
    assert status == 200 and body == b"D" * 600_000
    cached = cache / "debian/pool/main/h/hello/hello_1_amd64.deb"
    assert cached.read_bytes() == body
    assert not list(cached.parent.glob(".part-*"))
    # Served from the cache once the upstream no longer has it.
    _Upstream.files.clear()
    status, body2 = _get(rl, url)
    assert status == 200 and body2 == body
    assert rl.stats["hits"] == 1


def test_index_files_are_never_cached(servers):
    rl, cache = servers
    url = "http://deb.debian.org/debian/dists/trixie/InRelease"
    assert _get(rl, url) == (200, b"signed index v1")
    _Upstream.files["/debian/dists/trixie/InRelease"] = b"signed index v2"
    assert _get(rl, url) == (200, b"signed index v2")
    assert not (cache / "debian/dists").exists()


def test_origin_form_and_security_host_mapping(servers):
    rl, _ = servers
    _Upstream.files["/debian-security/dists/trixie-security/InRelease"] = b"sec"
    assert _get(rl, "http://security.debian.org/debian-security/dists/trixie-security/InRelease") == (
        200,
        b"sec",
    )
    status, body = _get(rl, "/debian/dists/trixie/InRelease", headers={"Host": "deb.debian.org"})
    assert (status, body) == (200, b"signed index v1")


def test_refusals_and_errors(servers):
    rl, _ = servers
    assert _get(rl, "http://example.com/debian/dists/trixie/InRelease")[0] == 403
    assert _get(rl, "http://deb.debian.org/debian/../../etc/passwd")[0] == 403
    assert _get(rl, "http://deb.debian.org/debian/pool/missing.deb")[0] == 404
    assert _get(rl, "http://deb.debian.org/debian/dists/trixie/InRelease", method="POST")[0] == 405
    assert _get(rl, "deb.debian.org:443", method="CONNECT")[0] == 405
    status, body = _get(rl, "http://deb.debian.org/debian/dists/trixie/InRelease", method="HEAD")
    assert status == 200 and body == b""


def test_listen_address_must_be_loopback(tmp_path):
    with pytest.raises(SystemExit):
        relay.main(["--listen", "0.0.0.0", "--cache", str(tmp_path)])  # noqa: S104
    with pytest.raises(SystemExit):
        relay.main(["--listen", "deb.debian.org", "--cache", str(tmp_path)])
