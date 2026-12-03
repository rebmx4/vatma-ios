"""Store a bounded, typed iPhone journal on the receiving computer."""

import json
import re
import threading
import time

from .storage import TransferError


STAGES = {
    "launch", "ready", "background", "memoryWarning", "systemCrash",
    "downloadStarted", "downloadReceived", "verificationStarted",
    "verificationFinished", "verificationInterrupted", "transferFailed",
}
FIELDS = {"id", "time", "build", "stage"}
OPTIONAL = {"bytes", "code"}
IDENTIFIER = re.compile(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")
BUILD = re.compile(r"[0-9]+(?:[.][0-9]+){0,3}")
MAX_LOG_SIZE = 512 * 1024


def checked_events(body):
    if (not isinstance(body, dict) or set(body) != {"version", "events"}
            or type(body["version"]) is not int or body["version"] != 1):
        raise TransferError(400, "invalid-diagnostics")
    events = body["events"]
    if not isinstance(events, list) or not 1 <= len(events) <= 32:
        raise TransferError(400, "invalid-diagnostics")
    for event in events:
        if not isinstance(event, dict) or not FIELDS <= event.keys() <= FIELDS | OPTIONAL:
            raise TransferError(400, "invalid-diagnostics")
        identifier, timestamp, build, stage = (event[field] for field in ("id", "time", "build", "stage"))
        if (not isinstance(identifier, str) or not IDENTIFIER.fullmatch(identifier)
                or type(timestamp) is not int or not 946684800 <= timestamp <= 4102444800
                or not isinstance(build, str) or len(build) > 32 or not BUILD.fullmatch(build)
                or not isinstance(stage, str) or stage not in STAGES):
            raise TransferError(400, "invalid-diagnostics")
        if "bytes" in event and (type(event["bytes"]) is not int or not 0 <= event["bytes"] < 2 ** 63):
            raise TransferError(400, "invalid-diagnostics")
        if "code" in event and (type(event["code"]) is not int or not -(2 ** 63) <= event["code"] < 2 ** 63):
            raise TransferError(400, "invalid-diagnostics")
    return events


class DiagnosticJournal:
    def __init__(self, path):
        self.path = path
        self.lock = threading.Lock()

    def append(self, body):
        events = checked_events(body)
        received = int(time.time())
        block = "".join(
            json.dumps({**event, "received": received}, separators=(",", ":")) + "\n"
            for event in events
        ).encode("ascii")
        with self.lock:
            try:
                self.path.parent.mkdir(parents=True, exist_ok=True)
                if self.path.exists() and self.path.stat().st_size + len(block) > MAX_LOG_SIZE:
                    self.path.replace(self.path.with_suffix(".previous.jsonl"))
                with self.path.open("ab") as stream:
                    stream.write(block)
            except OSError as error:
                raise TransferError(503, "diagnostics-unavailable") from error
