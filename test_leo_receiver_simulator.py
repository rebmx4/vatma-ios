import hashlib
import hmac
import http.server
import json
import os
import plistlib
import platform
import ssl
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path


IPV4 = "100.64.2.17"
TOKEN = "T" * 43
BUNDLE = "ru.atma.gaga.leotlsprobe"
SWIFT = r"""
import SwiftUI

@main struct LeoTLSProbe: App {
    var body: some Scene {
        WindowGroup {
            Text("Obsidian TLS verification").task {
                let result = await verify()
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("leo-test-result")
                try? Data(result.utf8).write(to: file, options: .atomic)
            }
        }
    }

    func verify() async -> String {
        let values = ProcessInfo.processInfo.environment
        guard let code = values["LEO_PROBE_QR"], let receiver = GagarkaLeoReceiver(pairing: code),
              let token = values["LEO_PROBE_TOKEN"],
              let dns = GagarkaLeoReceiver(pairing: "leo:v3:localpc.example.ts.net:\(token)"),
              (try? dns.request().url?.absoluteString) == "https://localpc.example.ts.net/v1/transcripts",
              GagarkaLeoReceiver(pairing: "leo:v3:external.example.net:\(token)") == nil,
              GagarkaLeoReceiver(pairing: "leo:v3:user@localpc.example.ts.net:\(token)") == nil,
              let wrong = GagarkaLeoReceiver(pairing: String(code.dropLast(64)) + String(repeating: "0", count: 64))
        else { return "invalid parser outcome" }

        do {
            try await GagarkaLeoNotesDelivery.shared.configure(wrong)
            return "incorrect certificate was accepted"
        } catch GagarkaLeoDeliveryError.certificatePin {
            // An incorrect fingerprint must fail before any HTTP request.
        } catch {
            return "incorrect pin: \(String(reflecting: error))"
        }
        do {
            try await GagarkaLeoNotesDelivery.shared.configure(receiver)
            return "paired"
        } catch GagarkaLeoDeliveryError.storage {
            return "https accepted; simulator keychain unavailable"
        } catch {
            return "correct pin: \(String(reflecting: error))"
        }
    }
}
"""


def run(*args, **kwargs):
    return subprocess.run(args, check=True, text=True, **kwargs)


def read_output(*args):
    return run(*args, capture_output=True).stdout.strip()


def verify(resources, work):
    runtimes = json.loads(read_output("xcrun", "simctl", "list", "devices", "available", "-j"))["devices"]
    devices = [device for version, entries in sorted(runtimes.items(), reverse=True)
               if ".iOS-26-" in version for device in entries if device["name"].startswith("iPhone")]
    if not devices:
        raise RuntimeError("No iOS 26 iPhone simulator is available")
    device = devices[0]
    udid = device["udid"]
    if device["state"] != "Booted":
        run("xcrun", "simctl", "boot", udid)

    config = work / "cert.cnf"
    config.write_text(f"""[req]
prompt = no
distinguished_name = name
x509_extensions = server
[name]
CN = {IPV4}
[server]
basicConstraints = critical,CA:FALSE
extendedKeyUsage = serverAuth
subjectAltName = IP:{IPV4}
""", encoding="ascii")
    key, cert = work / "key.pem", work / "cert.pem"
    run("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-config", str(config),
        "-keyout", str(key), "-out", str(cert), capture_output=True)
    fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text(encoding="ascii"))).hexdigest()
    code = f"leo:v2:{IPV4}:{TOKEN}:{fingerprint}"
    ready_requests = []

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            valid = self.path == "/v1/transcripts" and hmac.compare_digest(
                self.headers.get("Authorization", ""), "Bearer " + TOKEN
            )
            ready_requests.append(valid)
            body = b'{"status":"ready"}' if valid else b'{"status":"not_found"}'
            self.send_response(200 if valid else 404)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    app = work / "LeoTLSProbe.app"
    app.mkdir()
    launcher = work / "Launcher.swift"
    launcher.write_text(SWIFT, encoding="utf-8")
    source = resources / "GagarkaLeoNotesDelivery.swift"
    ats = plistlib.loads((resources / "Info.plist").read_bytes())["NSAppTransportSecurity"]
    (app / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": BUNDLE, "CFBundleExecutable": "LeoTLSProbe", "CFBundleName": "LeoTLSProbe",
        "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
        "CFBundleSupportedPlatforms": ["iPhoneSimulator"], "MinimumOSVersion": "26.0", "UIDeviceFamily": [1],
        "NSAppTransportSecurity": ats,
    }))
    sdk = read_output("xcrun", "--sdk", "iphonesimulator", "--show-sdk-path")
    run("xcrun", "--sdk", "iphonesimulator", "swiftc", "-target", f"{platform.machine()}-apple-ios26.0-simulator",
        "-sdk", sdk, "-swift-version", "5", str(launcher), str(source), "-o", str(app / "LeoTLSProbe"), timeout=120)
    run("codesign", "--force", "--sign", "-", str(app))
    run("xcrun", "simctl", "bootstatus", udid, "-b", timeout=120)
    run("xcrun", "simctl", "install", udid, str(app))
    container = Path(read_output("xcrun", "simctl", "get_app_container", udid, BUNDLE, "data"))
    result = container / "tmp" / "leo-test-result"
    result.unlink(missing_ok=True)
    run("sudo", "/sbin/ifconfig", "lo0", "alias", IPV4, "netmask", "255.255.255.255")
    try:
        with http.server.ThreadingHTTPServer((IPV4, 18765), Handler) as server:
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.minimum_version = ssl.TLSVersion.TLSv1_2
            context.load_cert_chain(cert, key)
            server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                env = {**os.environ, "SIMCTL_CHILD_LEO_PROBE_QR": code, "SIMCTL_CHILD_LEO_PROBE_TOKEN": TOKEN}
                run("xcrun", "simctl", "launch", udid, BUNDLE, env=env)
                deadline = time.monotonic() + 30
                while not result.is_file() and time.monotonic() < deadline:
                    time.sleep(0.25)
                status = result.read_text(encoding="utf-8") if result.is_file() else "no response from simulator"
                print(f"iOS simulator result: {status}; authorized requests: {ready_requests}", flush=True)
                allowed = {"paired", "https accepted; simulator keychain unavailable"}
                if status not in allowed or ready_requests != [True]:
                    raise RuntimeError("iOS receiver TLS verification failed")
            finally:
                server.shutdown()
    finally:
        run("sudo", "/sbin/ifconfig", "lo0", "-alias", IPV4)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="leo-tls-simulator-") as tmp:
        verify(Path(sys.argv[1]), Path(tmp))
