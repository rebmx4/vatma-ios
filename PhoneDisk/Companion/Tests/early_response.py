"""Check that rejected JSON requests still receive an HTTP error over TLS."""

import argparse
from contextlib import closing
import hashlib
from http.client import HTTPResponse
import json
from pathlib import Path
import socket
import sys
import tempfile
import time
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent))
from connection import invitation, running


def rejected(client, path, headers, payload, expected):
    port = client.server.server_port
    fields = {"Host": f"127.0.0.1:{port}", "Origin": "https://example.test",
              "Content-Type": "application/json", **headers}
    head = f"POST {path} HTTP/1.1\r\n" + "".join(f"{k}: {v}\r\n" for k, v in fields.items()) + "\r\n"
    with socket.create_connection(("127.0.0.1", port), timeout=2) as raw:
        with client.pins.wrap_socket(raw, server_hostname="127.0.0.1") as connection:
            assert hashlib.sha256(connection.getpeercert(binary_form=True)).hexdigest() == client.server.fingerprint
            connection.sendall(head.encode("ascii"))
            if payload is not None:
                time.sleep(.005)  # Send the body in a later TLS record.
                connection.sendall(payload)
            with closing(HTTPResponse(connection)) as response:
                response.begin()
                assert response.status == expected[0], response.status
                assert json.loads(response.read()) == {"error": expected[1]}
            # A client may send headers and then withhold the promised body.
            # The socket timeout ensures this never waits for the 30 s server timeout.
            assert connection.recv(1) == b""


def run(root):
    folder = root / "photos"
    folder.mkdir()
    with running(root / "state", None) as client:
        client.server.admin({"action": "add", "path": str(folder), "backup": True})
        token = client.pair(invitation(client), uuid.uuid4().hex)["token"]
        headers, _ = client.request("GET", "/", token=token)
        cookie = {"Cookie": headers["Set-Cookie"].split(";", 1)[0]}
        settings = {"type": "photo", "enabled": True}
        body = json.dumps(settings).encode()
        length = {"Content-Length": str(len(body))}
        forbidden = (403, "invalid-origin")
        unauthenticated = (401, "sign-in")
        backups = "/api/companion/backups"
        diagnostics = "/api/v2/uploads/diagnostics"
        for path, fields, payload, error in (
            (backups, {**cookie, **length}, body, forbidden),
            (backups, {**cookie, **length}, None, forbidden),
            (backups, length, None, unauthenticated),
            (backups, {**cookie, "Content-Length": "8193"}, None, forbidden),
            (backups, {**cookie, "Transfer-Encoding": "chunked"}, None, forbidden),
            (backups, {**cookie, **length, "Content-Type": "text/plain"}, None, forbidden),
            (diagnostics, length, body, unauthenticated),
            (diagnostics, {"Content-Length": "8192"}, bytes(8192), unauthenticated),
        ):
            rejected(client, path, fields, payload, error)
        _, before = client.request("GET", "/api/v2/backup-settings", token=token)
        assert not before["photo"]["enabled"]
        origin = f"https://127.0.0.1:{client.server.server_port}"
        _, after = client.request("POST", backups, headers={**cookie, "Origin": origin}, body=settings)
        assert after["photo"]["enabled"]
        print("Early 401/403 responses, split and absent bodies, and valid backup change OK")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--wheels", type=Path, required=True)
    options = parser.parse_args()
    sys.path.insert(0, str(options.wheels.resolve()))
    with tempfile.TemporaryDirectory(prefix="phonedisk-early-response-") as temporary:
        run(Path(temporary))
