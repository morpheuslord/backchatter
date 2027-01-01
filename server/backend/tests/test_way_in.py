"""What a stranger meets when the tunnel has no Cloudflare Access in front of it."""

from types import SimpleNamespace

import httpx
import pytest
from fastapi import HTTPException

from .conftest import LAB, ORIGIN

TUNNEL = {**LAB, "X-BC-Route": "tunnel", "Origin": ORIGIN}


def test_nothing_shows_before_signing_in(services, owner):
    s = httpx.get(services["api"] + "/api/auth/state", headers=TUNNEL).json()
    s.pop("phone")  # depends on which tests ran before
    assert s == {"setup": False, "signed_in": False, "route": "tunnel", "codes_here": True, "contents_here": False, "domain": ORIGIN, "unlocked": False, "browser": None}
    for path in ("records", "overview", "devices", "auth/access", "ai/providers", "cleaning", "auth/ok"):
        assert httpx.get(f"{services['api']}/api/{path}", headers=TUNNEL).status_code == 401, path
    assert httpx.post(services["api"] + "/api/auth/setup/begin", json={"code": "0000"}, headers={**TUNNEL, "X-BC-Address": "192.0.2.1"}).status_code == 409


def test_recovery_codes_are_limited(services, owner):
    tries = lambda n, address: [httpx.post(services["api"] + "/api/auth/recover", json={"code": "x"}, headers={**TUNNEL, "X-BC-Address": address}).status_code for _ in range(n)]  # noqa: E731
    assert tries(7, "192.0.2.7") == [403] * 6 + [429]
    assert tries(3, "2001:db8:1:2::1") + tries(4, "2001:db8:1:2:ffff::9") == [403] * 6 + [429]  # one visitor, two addresses
    assert tries(1, "2001:db8:1:3::1") == [403]
    assert {tries(1, f"198.51.100.{n}")[0] for n in range(1, 131)} == {403}  # many strangers can't shut out the owner


def test_strangers_are_refused_before_their_upload_is_read(services):
    for path in ("batches", "files/" + "a" * 64 + "/0?size=5&parts=1"):
        assert _refused(services["ingest"], path) == 401


def _refused(base: str, path: str) -> int:
    """Promise 8 MB, send none of it, and see whether the answer comes anyway."""
    import socket

    host, port = base.removeprefix("http://").split(":")
    with socket.create_connection((host, int(port)), timeout=5) as s:
        s.sendall(f"{'PUT' if 'files' in path else 'POST'} /ingest/v1/{path} HTTP/1.1\r\nHost: x\r\nX-BC-Device: ph_nobody\r\nContent-Length: 8000000\r\n\r\n".encode())
        return int(s.recv(100).split()[1])


@pytest.mark.parametrize("team,aud,refused", [("", "", False), ("me", "", True), ("", "x", True)])
def test_half_an_access_setup_closes_the_tunnel(monkeypatch, team, aud, refused):
    from backchatter import auth, config

    monkeypatch.setattr(config, "CF_TEAM", team)
    monkeypatch.setattr(config, "CF_AUD", aud)
    request = SimpleNamespace(headers={}, method="GET", client=None)
    if refused:
        with pytest.raises(HTTPException):
            auth.gate(request)
    else:
        auth.gate(request)


def test_setup_can_stay_on_the_lab_network(monkeypatch):
    from backchatter import auth, config

    monkeypatch.setattr(config, "CF_TEAM", "")
    monkeypatch.setattr(config, "CF_AUD", "")
    request = SimpleNamespace(headers={"origin": config.ORIGIN}, method="POST", client=None)
    auth.setup_gate(request)
    monkeypatch.setattr(config, "SETUP_ON_LAB_ONLY", True)
    with pytest.raises(HTTPException):
        auth.setup_gate(request)
