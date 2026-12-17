"""Compare static byte ranges through an isolated production Companion HTTPS listener.

Run with Python 3.11+ and the extracted Companion wheels on PYTHONPATH:
    python -B PhoneDisk/Tests/benchmark_companion_ranges.py --output C:/path/results.json

The scratch state, synthetic source, and materialized download are on C:. The
program never sends requests outside loopback and never contacts an installed service.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import hashlib
import http.client
import json
import os
from pathlib import Path
import random
import secrets
import shutil
import socket
import ssl
import statistics
import sys
import tempfile
import threading
import time
from urllib.parse import urlencode
import uuid


COMPANION = Path(__file__).resolve().parents[1] / "Companion"
sys.path.insert(0, str(COMPANION))
from phonedisk.service import CompanionServer


SIZE = 3_000_000_000
BLOCK = 1024 * 1024
ORDERS = ((1, 2, 4), (2, 4, 1), (4, 1, 2))


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


class DownloadEndpoint:
    def __init__(self, server, state, source):
        self.port = server.server_port
        self.source = source
        self.tls = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        self.tls.check_hostname = False
        self.tls.load_verify_locations(cafile=str(state / "computer.pem"))
        self.fingerprint = server.fingerprint
        code = secrets.token_urlsafe(32)
        server.access.invitation = (code, time.monotonic() + 30)
        self.token = server.access.pair(
            {"code": code, "deviceId": uuid.uuid4().hex, "name": "Synthetic benchmark"},
            local=True, name="Synthetic server",
        )["token"]

    @contextmanager
    def request(self, method, name, headers=None):
        target = "/api/v2/file?" + urlencode({"source": self.source, "path": "/" + name})
        connection = http.client.HTTPSConnection("127.0.0.1", self.port, timeout=60, context=self.tls)
        try:
            connection.connect()
            certificate = connection.sock.getpeercert(binary_form=True)
            require(hashlib.sha256(certificate).hexdigest() == self.fingerprint, "TLS pin mismatch")
            connection.request(method, target, headers={"Authorization": "Bearer " + self.token, **(headers or {})})
            with connection.getresponse() as response:
                yield connection, response
        finally:
            connection.close()


@contextmanager
def isolated_endpoint(scratch, source_dir):
    state = scratch / "state"
    state.mkdir()
    with CompanionServer(state, COMPANION / "web", loopback=True, port=0) as server:
        source = server.journal.folders.add(str(source_dir), backup=False)
        endpoint = DownloadEndpoint(server, state, source)
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            yield endpoint
        finally:
            server.shutdown()
            worker.join()


def create_synthetic(path, size, seed):
    generator = random.Random(seed)
    digest = hashlib.sha256()
    with path.open("wb") as stream:
        remaining = size
        while remaining:
            block = generator.randbytes(min(8 * BLOCK, remaining))
            stream.write(block)
            digest.update(block)
            remaining -= len(block)
        stream.flush()
        os.fsync(stream.fileno())
    return digest.hexdigest()


def prepare(endpoint, name, size, digest):
    start = time.perf_counter()
    cpu = time.process_time()
    pending = 0
    while True:
        with endpoint.request("HEAD", name, {"X-PhoneDisk-Prepare": "1"}) as (_, response):
            if response.status == 200:
                require(response.getheader("X-File-Size") == str(size), "wrong prepared size")
                require(response.getheader("ETag") == f'"{digest}"', "wrong prepared ETag")
                require(response.getheader("X-File-SHA256") == digest, "wrong prepared SHA-256")
                return {"wall_seconds": time.perf_counter() - start, "cpu_seconds": time.process_time() - cpu,
                        "pending_202": pending}
            require(response.status == 202 and response.getheader("Retry-After") == "2", "preparation failed")
            pending += 1
        require(time.perf_counter() - start < 120, "preparation did not finish")
        time.sleep(0.10)


def validate_response(response, start, end, size, digest):
    require(response.status == 206, f"expected 206, got {response.status}")
    require(response.getheader("Content-Range") == f"bytes {start}-{end - 1}/{size}", "wrong Content-Range")
    require(response.getheader("Content-Length") == str(end - start), "wrong Content-Length")
    require(response.getheader("ETag") == f'"{digest}"', "wrong ETag for range")


def read_to_output(response, output_path, start, end):
    count = 0
    with output_path.open("r+b") as output:
        output.seek(start)
        while count < end - start:
            block = response.read(min(BLOCK, end - start - count))
            require(bool(block), "range ended early")
            output.write(block)
            count += len(block)
    return count


def verify_download(path, size, digest):
    require(path.stat().st_size == size, "wrong output size")
    with path.open("rb") as stream:
        require(hashlib.file_digest(stream, "sha256").hexdigest() == digest, "download SHA-256 mismatch")


def transfer(endpoint, name, output, size, digest, connections):
    start = time.perf_counter()
    cpu = time.process_time()
    with output.open("wb") as target:
        target.truncate(size)
    barrier = threading.Barrier(connections)

    def fetch(index):
        begin = size * index // connections
        end = size * (index + 1) // connections
        barrier.wait(timeout=15)
        headers = {"Range": f"bytes={begin}-{end - 1}", "If-Range": f'"{digest}"'}
        segment_start = time.perf_counter()
        with endpoint.request("GET", name, headers) as (_, response):
            validate_response(response, begin, end, size, digest)
            count = read_to_output(response, output, begin, end)
        return {"start_byte": begin, "end_byte_exclusive": end, "bytes": count,
                "wall_seconds": time.perf_counter() - segment_start}

    with ThreadPoolExecutor(max_workers=connections) as executor:
        segments = list(executor.map(fetch, range(connections)))
    count = sum(segment["bytes"] for segment in segments)
    require(count == size, "wrong total transfer size")
    with output.open("r+b") as target:
        os.fsync(target.fileno())
    wall = time.perf_counter() - start
    elapsed_cpu = time.process_time() - cpu
    verify_start = time.perf_counter()
    verify_download(output, size, digest)
    return {"connections": connections, "bytes": count, "output_bytes": size, "wall_seconds": wall,
            "process_cpu_seconds": elapsed_cpu, "MiB_per_second": count / BLOCK / wall,
            "verify_seconds": time.perf_counter() - verify_start, "sha256_verified": True, "segments": segments}


def exercise_interruption(endpoint, source, output):
    size = 8 * BLOCK
    cutoff = 512 * 1024
    digest = create_synthetic(source, size, 101)
    prepare(endpoint, source.name, size, digest)
    with output.open("wb") as target:
        target.truncate(size)
    start = time.perf_counter()
    with endpoint.request("GET", source.name, {"Range": "bytes=0-"}) as (connection, response):
        validate_response(response, 0, size, size, digest)
        consumed = read_to_output(response, output, 0, cutoff)
        connection.sock.shutdown(socket.SHUT_RDWR)
    with output.open("r+b") as target:
        os.fsync(target.fileno())
    headers = {"Range": f"bytes={consumed}-", "If-Range": f'"{digest}"'}
    with endpoint.request("GET", source.name, headers) as (_, response):
        validate_response(response, consumed, size, size, digest)
        continued = read_to_output(response, output, consumed, size)
    verify_download(output, size, digest)
    seconds = time.perf_counter() - start

    replacement = source.with_suffix(".replacement")
    new_digest = create_synthetic(replacement, size, 102)
    require(new_digest != digest, "replacement must be different")
    os.replace(replacement, source)
    with endpoint.request("GET", source.name, headers) as (_, response):
        require(response.status == 200, "stale If-Range must return the full replacement")
        require(response.getheader("ETag") == f'"{new_digest}"', "response lacks the new ETag")
        read_to_output(response, output, 0, size)
    verify_download(output, size, new_digest)
    with endpoint.request("GET", source.name, {"Range": f"bytes={size}-"}) as (_, response):
        require(response.status == 416 and response.getheader("Content-Range") == f"bytes */{size}",
                "out-of-bounds range did not return 416")
    return {"socket_shutdown_by_client": True, "original_size": size, "confirmed_bytes_at_cutoff": consumed,
            "resumed_bytes": continued, "resume_status": 206, "resume_sha256_verified": True,
            "resume_seconds": seconds, "replacement_same_size": True, "stale_if_range_status": 200,
            "replacement_sha256_verified": True, "unsatisfiable_range_status": 416}


def write_report(output, report):
    scratch = output.with_suffix(output.suffix + ".tmp")
    scratch.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    scratch.replace(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--size", type=int, default=SIZE, help="Override per-run bytes for harness validation")
    args = parser.parse_args()
    output = args.output.resolve()
    require(output.drive.upper() == "C:", "report must be on C:")
    require(args.size >= 4, "at least 4 bytes needed")
    require(shutil.disk_usage(output.anchor).free >= 2 * args.size + 1024 ** 3, "not enough space on C:")
    output.parent.mkdir(parents=True, exist_ok=True)
    report = {
        "complete": False, "bytes_per_run": args.size,
        "protocol": "Companion HTTPS / HTTP 1.1 over Windows loopback, auth and TLS pin verified",
        "preparation": "Each listener starts with an empty Companion hash cache. OS file cache is not flushed. Head polls at 100 ms for measurement; the app honors Retry-After.",
        "measurement": "Transfer wall time includes split setup, HTTPS connections, writes at file offsets, and fsync. SHA-256 readback is timed separately. CPU combines client and server. Byte counts are logical payload/file bytes, excluding TLS overhead and physical disk counters.",
        "runs": [],
    }
    with tempfile.TemporaryDirectory(prefix="sol-range-", dir=output.parent) as temporary:
        scratch = Path(temporary)
        files = scratch / "files"
        files.mkdir()
        results = scratch / "download.bin"
        fault = scratch / "fault"
        fault.mkdir()
        with isolated_endpoint(fault, files) as endpoint:
            report["interruption_and_replacement"] = exercise_interruption(endpoint, files / "mutable.bin", results)
        write_report(output, report)
        print("Interruption, resume, replacement and 416 checks passed", flush=True)
        source = files / "payload.bin"
        fixture_start = time.perf_counter()
        digest = create_synthetic(source, args.size, 20261217)
        report["fixture_write_seconds"] = time.perf_counter() - fixture_start
        for trial, order in enumerate(ORDERS, 1):
            for connections in order:
                run_root = scratch / f"run-{trial}-{connections}"
                run_root.mkdir()
                with isolated_endpoint(run_root, files) as endpoint:
                    cold = prepare(endpoint, source.name, args.size, digest)
                    warm = prepare(endpoint, source.name, args.size, digest)
                    require(warm["pending_202"] == 0, "expected warm preparation to be ready")
                    run = transfer(endpoint, source.name, results, args.size, digest, connections)
                run.update({"trial": trial, "cold_preparation": cold, "warm_preparation": warm})
                report["runs"].append(run)
                write_report(output, report)
                print(f"Trial {trial}, {connections} connection(s): {run['MiB_per_second']:.1f} MiB/s", flush=True)
    report["median_by_connections"] = {}
    for connections in (1, 2, 4):
        runs = [run for run in report["runs"] if run["connections"] == connections]
        medians = {name: statistics.median(run[name] for run in runs)
                   for name in ("wall_seconds", "process_cpu_seconds", "MiB_per_second", "verify_seconds")}
        for cache in ("cold", "warm"):
            medians[cache + "_preparation_seconds"] = statistics.median(
                run[cache + "_preparation"]["wall_seconds"] for run in runs)
        report["median_by_connections"][str(connections)] = medians
    report["complete"] = True
    write_report(output, report)


if __name__ == "__main__":
    main()
