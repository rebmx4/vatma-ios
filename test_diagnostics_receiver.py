import base64
import contextlib
import http.client
import json
import os
import re
import socket
import ssl
import subprocess
import tempfile
import threading
import unittest
import uuid
from pathlib import Path

from diagnostics_receiver import LocalServer, initialize, read_events


def pairing(state):
    page = (state / "Подключение.html").read_text(encoding="utf-8")
    code = re.search(r"gagadiag://pair/([A-Za-z0-9_-]+)", page)[1]
    return json.loads(base64.urlsafe_b64decode(code + "=" * (-len(code) % 4)))


def available_port():
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        return listener.getsockname()[1]


@contextlib.contextmanager
def run_receiver(state, port):
    with LocalServer(state, port=port) as server:
        port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            yield port
        finally:
            server.shutdown()
            thread.join(timeout=5)


def event(action):
    return {"id": str(uuid.uuid4()), "at": 1795873560000, "action": action}


class ReceiverTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix="bfa7-")
        cls.addClassCleanup(cls.temp.cleanup)
        cls.state = Path(cls.temp.name) / "receiver"
        cls.port = available_port()
        initialize(cls.state, "127.0.0.1", cls.port, os.environ.get("BFA7_OPENSSL", "openssl"))
        cls.token = pairing(cls.state)["token"]

    def request(self, port, events, token=None, trusted=True):
        context = ssl.create_default_context(cafile=str(self.state / "cert.pem") if trusted else None)
        with contextlib.closing(http.client.HTTPSConnection("127.0.0.1", port, context=context, timeout=3)) as client:
            client.request(
                "POST", "/v1/events", body=json.dumps({"version": 1, "events": events}),
                headers={"Authorization": "Bearer " + (self.token if token is None else token),
                         "Content-Type": "application/json"},
            )
            return client.getresponse().status

    def test_recovery_and_duplicate_delivery(self):
        first = event("ble.connection")
        second = {**event("audio.recording"), "result": "bluetooth_hfp"}
        third = {**event("ble.value"), "count": 495, "characteristic": "005E"}
        with run_receiver(self.state, self.port) as port:
            self.assertEqual(self.request(port, [first]), 204)
        with self.assertRaises(OSError):
            self.request(port, [second])
        with run_receiver(self.state, port):
            self.assertEqual(self.request(port, [first, second, third]), 204)
            self.assertEqual(self.request(port, [second, third]), 204)
        rows = read_events(self.state / "events.sqlite3", 0)
        actions = [row[3] for row in rows]
        for action in ("ble.connection", "audio.recording", "ble.value"):
            self.assertEqual(actions.count(action), 1)
        self.assertEqual(actions[-3:], ["ble.connection", "audio.recording", "ble.value"])

    def test_authentication_and_schema(self):
        with run_receiver(self.state, self.port) as port:
            self.assertEqual(self.request(port, [event("test")], token="0" * 64), 401)
            self.assertEqual(self.request(port, [{**event("test"), "payload": "example"}]), 400)
            self.assertEqual(self.request(port, [{**event("test"), "action": "invalid contents"}]), 400)
            self.assertEqual(self.request(port, [event("test")] * 65), 400)
            with self.assertRaises(ssl.SSLCertVerificationError):
                self.request(port, [event("test")], trusted=False)

    def test_remote_receiver_requires_loopback_and_valid_token(self):
        state = Path(self.temp.name) / "remote-receiver"
        with self.assertRaises(ValueError):
            initialize(state, "192.168.0.7", 18769, "unused", remote=True)
        port = available_port()
        initialize(state, "127.0.0.1", port, "unused", remote=True)
        settings = pairing(state)
        self.assertEqual(settings["endpoint"], "https://vatma.ru/bfa7-diagnostics/v1/events")
        self.assertNotIn("fingerprint", settings)
        self.assertFalse((state / "key.pem").exists())
        payload = json.dumps({"version": 1, "events": [event("test.remote")]})
        with run_receiver(state, port):
            for token, expected in [("0" * 64, 401), (settings["token"], 204), (settings["token"], 204)]:
                with contextlib.closing(http.client.HTTPConnection("127.0.0.1", port, timeout=3)) as client:
                    client.request("POST", "/v1/events", body=payload, headers={"Authorization": "Bearer " + token})
                    self.assertEqual(client.getresponse().status, expected)
        self.assertEqual([row[3] for row in read_events(state / "events.sqlite3", 0)], ["test.remote"])

    @unittest.skipUnless(os.environ.get("BFA7_SWIFT_TEST"), "The Swift client test runs on macOS.")
    def test_swift_delivery_after_process_restart(self):
        outbox = Path(self.temp.name) / "swift-outbox"
        executable = os.environ["BFA7_SWIFT_TEST"]
        arguments = [executable, str(self.state / "Подключение.html"), str(outbox)]
        subprocess.run([*arguments, "offline"], check=True, timeout=20)
        self.assertEqual(len(list(outbox.glob("*.json"))), 1)
        with run_receiver(self.state, self.port):
            subprocess.run([*arguments, "resume"], check=True, timeout=28)
            subprocess.run([*arguments, "wrong_pin"], check=True, timeout=15)
        self.assertEqual(len(list(outbox.glob("*.json"))), 1)
        actions = [row[3] for row in read_events(self.state / "events.sqlite3", 0)]
        self.assertEqual(actions.count("test.offline"), 1)
        self.assertEqual(actions.count("test.resumed"), 1)
        self.assertNotIn("test.wrong_pin", actions)


if __name__ == "__main__":
    unittest.main(verbosity=2)
