"""Receive authenticated BFA7 Bridge diagnostic events on a PC or behind an HTTPS reverse proxy."""

import argparse
import base64
import hashlib
import hmac
import html
import http.server
import ipaddress
import json
import re
import secrets
import sqlite3
import ssl
import subprocess
import time
import uuid
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path


EVENT_PATH = "/v1/events"
REMOTE_ENDPOINT = "https://vatma.ru/bfa7-diagnostics/v1/events"
MAX_BODY = 64 * 1024
MAX_BATCH = 64
CODE = re.compile(r"[a-z][a-z0-9_.-]{0,95}", re.ASCII)
CHARACTERISTIC = re.compile(r"[A-Fa-f0-9-]{4,36}", re.ASCII)
SECRET = re.compile(r"[a-f0-9]{64}", re.ASCII)
EVENT_FIELDS = {"id", "at", "action", "result", "count", "characteristic"}


def secret_digest(secret):
    return hashlib.sha256(secret.encode("ascii")).hexdigest()


def read_config(state):
    return json.loads((state / "receiver.json").read_text(encoding="utf-8"))


def initialize(state, host, port, openssl, qr=False, *, remote=False):
    address = ipaddress.IPv4Address(host)
    if not any(address in ipaddress.IPv4Network(network) for network in (
        "10.0.0.0/8", "127.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"
    )):
        raise ValueError("Use the PC's local IPv4 address.")
    if not 1024 <= port <= 65535:
        raise ValueError("Port must be in the range 1024–65535.")
    if remote and not address.is_loopback:
        raise ValueError("The server behind the HTTPS proxy must bind to loopback.")
    state.mkdir(parents=True, exist_ok=False, mode=0o700)
    token = secrets.token_hex(32)
    config = {"host": host, "port": port, "token_hash": secret_digest(token)}
    pairing = {"token": token}
    if remote:
        config["loopback_http"] = True
        pairing["endpoint"] = REMOTE_ENDPOINT
    else:
        key, cert = state / "key.pem", state / "cert.pem"
        subprocess.run(
            [
                openssl, "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                "-keyout", str(key), "-out", str(cert), "-sha256", "-days", "90",
                "-subj", "/CN=BFA7 Bridge Diagnostics",
                "-addext", f"subjectAltName=IP:{address}",
                "-addext", "basicConstraints=critical,CA:FALSE",
                "-addext", "keyUsage=critical,digitalSignature,keyEncipherment",
                "-addext", "extendedKeyUsage=serverAuth",
            ],
            check=True,
            capture_output=True,
        )
        key.chmod(0o600)
        fingerprint = hashlib.sha256(
            ssl.PEM_cert_to_DER_cert(cert.read_text(encoding="ascii"))
        ).hexdigest()
        pairing.update(endpoint=f"https://{host}:{port}{EVENT_PATH}", fingerprint=fingerprint)
    config_file = state / "receiver.json"
    config_file.write_text(json.dumps(config), encoding="utf-8")
    config_file.chmod(0o600)
    encoded = base64.urlsafe_b64encode(
        json.dumps(pairing, separators=(",", ":")).encode("utf-8")
    ).decode("ascii").rstrip("=")
    link = "bfa7diag://pair/" + encoded
    qr_markup = ""
    if qr:
        import segno

        qr_file = state / "pairing-qr.svg"
        segno.make(link, error="m").save(qr_file, scale=7)
        qr_markup = '<img width="360" height="360" src="pairing-qr.svg" alt="Код подключения">'
    page = (
        '<!doctype html><meta charset="utf-8"><meta name="viewport" '
        'content="width=device-width, initial-scale=1">'
        '<title>BFA7 Bridge — подключение</title>'
        '<style>body{font:18px system-ui;max-width:680px;margin:40px auto;padding:16px}'
        'textarea{width:100%;min-height:7em;font:14px monospace}img{max-width:100%;height:auto}'
        '</style><h1>Диагностика BFA7 Bridge</h1>'
        + qr_markup
        + '<p>Отсканируй код камерой iPhone или вставь его в '
        'Device → Онлайн-диагностика → Код подключения.</p>'
        f'<textarea readonly aria-label="Код подключения">{html.escape(link)}</textarea>'
    )
    setup = state / "Подключение.html"
    setup.write_text(page, encoding="utf-8")
    setup.chmod(0o600)


@contextmanager
def connect(database):
    connection = sqlite3.connect(database, timeout=5)
    try:
        with connection:
            yield connection
    finally:
        connection.close()


def prepare_database(database):
    with connect(database) as connection:
        connection.execute("PRAGMA journal_mode=WAL")
        connection.execute(
            "CREATE TABLE IF NOT EXISTS events ("
            "seq INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, "
            "at INTEGER NOT NULL, received INTEGER NOT NULL, action TEXT NOT NULL, "
            "result TEXT, count INTEGER, characteristic TEXT)"
        )


def validate_batch(data):
    body = json.loads(data)
    if (
        not isinstance(body, dict)
        or set(body) != {"version", "events"}
        or type(body["version"]) is not int
        or body["version"] != 1
    ):
        raise ValueError("Invalid batch.")
    events = body["events"]
    if not isinstance(events, list) or not 1 <= len(events) <= MAX_BATCH:
        raise ValueError("Invalid event count.")
    rows = []
    now = time.time_ns() // 1_000_000
    for event in events:
        if not isinstance(event, dict) or set(event) - EVENT_FIELDS:
            raise ValueError("Unknown event field.")
        identifier = str(uuid.UUID(event["id"]))
        at, action = event["at"], event["action"]
        result, count = event.get("result"), event.get("count")
        characteristic = event.get("characteristic")
        if type(at) is not int or not 0 <= at <= 4_102_444_800_000:
            raise ValueError("Invalid event timestamp.")
        if not CODE.fullmatch(action) or (result is not None and not CODE.fullmatch(result)):
            raise ValueError("Invalid event code.")
        if count is not None and (type(count) is not int or not -(2**53) <= count < 2**53):
            raise ValueError("Invalid event count.")
        if characteristic is not None and not CHARACTERISTIC.fullmatch(characteristic):
            raise ValueError("Invalid characteristic.")
        rows.append((identifier, at, now, action, result, count, characteristic))
    return rows


class LocalServer(http.server.ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 16

    def __init__(self, state, *, port=None):
        self.config = read_config(state)
        self.database = state / "events.sqlite3"
        prepare_database(self.database)
        host = self.config["host"]
        self.context = None
        if self.config.get("loopback_http"):
            if not ipaddress.IPv4Address(host).is_loopback:
                raise ValueError("The server behind the HTTPS proxy must bind to loopback.")
        else:
            self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            self.context.minimum_version = ssl.TLSVersion.TLSv1_2
            self.context.load_cert_chain(state / "cert.pem", state / "key.pem")
        super().__init__((host, self.config["port"] if port is None else port), Handler)

    def process_request_thread(self, request, client_address):
        try:
            request.settimeout(6)
            if self.context is not None:
                request = self.context.wrap_socket(request, server_side=True)
        except OSError:
            request.close()
            return
        super().process_request_thread(request, client_address)


class Handler(http.server.BaseHTTPRequestHandler):
    server_version = "BFA7Diagnostics"

    def log_message(self, format, *args):
        pass

    def reply(self, status):
        self.send_response(status)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        self.reply(204 if self.path == "/health" else 404)

    def do_POST(self):
        if self.path != EVENT_PATH:
            self.reply(404)
            return
        authorization = self.headers.get("Authorization", "")
        prefix, separator, token = authorization.partition(" ")
        authenticated = (
            prefix == "Bearer"
            and separator == " "
            and SECRET.fullmatch(token) is not None
            and hmac.compare_digest(secret_digest(token), self.server.config["token_hash"])
        )
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 1 <= length <= MAX_BODY:
                self.reply(413 if authenticated else 401)
                return
            payload = self.rfile.read(length)
        except (ValueError, OSError):
            self.reply(400 if authenticated else 401)
            return
        if not authenticated:
            self.reply(401)
            return

        try:
            if len(payload) != length:
                raise ValueError("Truncated body.")
            rows = validate_batch(payload)
        except (ValueError, AttributeError, TypeError, KeyError, RecursionError):
            self.reply(400)
            return
        try:
            with connect(self.server.database) as database:
                database.executemany(
                    "INSERT INTO events (id, at, received, action, result, count, characteristic) "
                    "VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO NOTHING",
                    rows,
                )
        except sqlite3.Error:
            self.reply(503)
            return
        self.reply(204)


def read_events(database, after):
    with connect(database) as connection:
        return connection.execute(
            "SELECT seq, at, received, action, result, count, characteristic "
            "FROM events WHERE seq > ? ORDER BY seq LIMIT 1000",
            (after,),
        ).fetchall()


def tail(state, after, follow):
    database = state / "events.sqlite3"
    if not database.is_file():
        raise FileNotFoundError("Start the diagnostics receiver first.")
    while True:
        rows = read_events(database, after)
        for seq, at, received, action, result, count, characteristic in rows:
            when = datetime.fromtimestamp(at / 1000, tz=timezone.utc).astimezone()
            details = " ".join(str(value) for value in (result, characteristic, count) if value is not None)
            print(f"{seq} | {when.isoformat(timespec='milliseconds')} | {action} {details}".rstrip(), flush=True)
            after = seq
        if not follow and len(rows) < 1000:
            return
        if not rows:
            time.sleep(0.3)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--state", type=Path, required=True)
    commands = parser.add_subparsers(dest="command", required=True)
    init = commands.add_parser("init")
    init.add_argument("--host", required=True)
    init.add_argument("--port", type=int, default=18767)
    init.add_argument("--openssl", default="openssl")
    init.add_argument("--qr", action="store_true")
    init.add_argument("--remote", action="store_true", help="Use vatma.ru HTTPS and bind the upstream to loopback.")
    commands.add_parser("serve")
    monitor = commands.add_parser("tail")
    monitor.add_argument("--after", type=int, default=0)
    monitor.add_argument("--follow", action="store_true")
    args = parser.parse_args()
    if args.command == "init":
        initialize(args.state, args.host, args.port, args.openssl, args.qr, remote=args.remote)
        print("Pairing page created in the receiver state directory.")
    elif args.command == "serve":
        with LocalServer(args.state) as server:
            print(f"Diagnostics listening on {server.server_address[0]}:{server.server_address[1]}", flush=True)
            server.serve_forever()
    else:
        tail(args.state, args.after, args.follow)


if __name__ == "__main__":
    main()
