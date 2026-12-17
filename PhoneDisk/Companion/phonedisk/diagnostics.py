"""Store a bounded, typed iPhone journal on the receiving computer."""

import json
import os
import re
import threading
import time

from .storage import TransferError


STAGES = {
    "launch", "ready", "background", "memoryWarning", "systemCrash",
    "downloadStarted", "downloadReceived", "verificationStarted",
    "verificationFinished", "verificationInterrupted", "transferFailed",
}
TRANSFER_STAGES = {"downloadPreparationStarted", "downloadReady", "downloadFirstByte", "downloadRetry"}
FIELDS = {"id", "time", "build", "stage"}
OPTIONAL = {"bytes", "code"}
COUNTERS = {"durationMs", "confirmedBytes", "repeatedBytes"}
TRANSFER_FIELDS = COUNTERS | {"job", "route", "retries", "background"}
ROUTES = {"lan", "tailscale", "internet"}
IDENTIFIER = re.compile(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")
JOB_TAG = re.compile(r"[0-9a-f]{32}")
BUILD = re.compile(r"[0-9]+(?:[.][0-9]+){0,3}")
MAX_LOG_SIZE = 512 * 1024


def checked_events(body):
    if (not isinstance(body, dict) or set(body) != {"version", "events"}
            or type(body["version"]) is not int or body["version"] not in {1, 2}):
        raise TransferError(400, "invalid-diagnostics")
    version = body["version"]
    events = body["events"]
    if not isinstance(events, list) or not 1 <= len(events) <= (32 if version == 1 else 16):
        raise TransferError(400, "invalid-diagnostics")
    fields = FIELDS | OPTIONAL
    stages = STAGES
    if version == 2:
        fields |= TRANSFER_FIELDS
        stages = STAGES | TRANSFER_STAGES
    for event in events:
        if not isinstance(event, dict) or not FIELDS <= event.keys() <= fields:
            raise TransferError(400, "invalid-diagnostics")
        identifier, timestamp, build, stage = (event[field] for field in ("id", "time", "build", "stage"))
        if (not isinstance(identifier, str) or not IDENTIFIER.fullmatch(identifier)
                or type(timestamp) is not int or not 946684800 <= timestamp <= 4102444800
                or not isinstance(build, str) or len(build) > 32 or not BUILD.fullmatch(build)
                or not isinstance(stage, str) or stage not in stages):
            raise TransferError(400, "invalid-diagnostics")
        if any(type(event[key]) is not int or not 0 <= event[key] < 2 ** 63
               for key in ({"bytes"} | COUNTERS) & event.keys()):
            raise TransferError(400, "invalid-diagnostics")
        if "code" in event and (type(event["code"]) is not int or not -(2 ** 63) <= event["code"] < 2 ** 63):
            raise TransferError(400, "invalid-diagnostics")
        if ("job" in event and (not isinstance(event["job"], str) or not JOB_TAG.fullmatch(event["job"]))
                or "route" in event and (not isinstance(event["route"], str) or event["route"] not in ROUTES)
                or "retries" in event and (type(event["retries"]) is not int or not 0 <= event["retries"] <= 1_000_000)
                or "background" in event and type(event["background"]) is not bool):
            raise TransferError(400, "invalid-diagnostics")
    return events


class DiagnosticJournal:
    def __init__(self, path):
        self.path = path
        self.previous = path.with_suffix(".previous.jsonl")
        self.lock = threading.Lock()
        self.current_ids = None
        self.previous_ids = None

    @staticmethod
    def event_ids(path):
        try:
            with path.open("rb") as stream:
                # Read at most one journal rotation even if the file was edited.
                stream.seek(max(0, path.stat().st_size - MAX_LOG_SIZE))
                found = set()
                for line in stream:
                    try:
                        event = json.loads(line)
                    except (ValueError, UnicodeError):
                        continue
                    if isinstance(event, dict) and isinstance(event.get("id"), str):
                        version = event.get("version", 1)
                        if type(version) is int and version in {1, 2}:
                            found.add((event["id"].lower(), version))
                return found
        except FileNotFoundError:
            return set()

    def append(self, body):
        events = checked_events(body)
        version = body["version"]
        received = int(time.time())
        with self.lock:
            try:
                if self.current_ids is None:
                    self.current_ids = self.event_ids(self.path)
                    self.previous_ids = self.event_ids(self.previous)
                new_ids = set()
                records = []
                for event in events:
                    key = event["id"].lower(), version
                    if key in new_ids or key in self.current_ids or key in self.previous_ids:
                        continue
                    new_ids.add(key)
                    record = {**event, "received": received}
                    if version == 2:
                        record["version"] = version
                    records.append(json.dumps(record, separators=(",", ":")) + "\n")
                if not records:
                    return
                block = "".join(records).encode("ascii")
                self.path.parent.mkdir(parents=True, exist_ok=True)
                if self.path.exists() and self.path.stat().st_size + len(block) + 1 > MAX_LOG_SIZE:
                    self.path.replace(self.previous)
                    self.previous_ids = self.current_ids
                    self.current_ids = set()
                with self.path.open("a+b") as stream:
                    if stream.tell():
                        stream.seek(-1, os.SEEK_END)
                        if stream.read(1) != b"\n":
                            stream.write(b"\n")
                    stream.write(block)
                    stream.flush()
                    os.fsync(stream.fileno())
                self.current_ids.update(new_ids)
            except OSError as error:
                self.current_ids = None
                raise TransferError(503, "diagnostics-unavailable") from error
