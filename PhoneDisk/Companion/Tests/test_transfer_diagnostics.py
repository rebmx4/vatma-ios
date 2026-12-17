import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from uuid import uuid4

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from phonedisk.diagnostics import DiagnosticJournal, checked_events
from phonedisk.storage import TransferError


def event(stage="downloadStarted", **details):
    return {"id": str(uuid4()), "time": 1780000000, "build": "77", "stage": stage, **details}


def batch(version, *events):
    return {"version": version, "events": list(events)}


class TransferDiagnosticsTests(unittest.TestCase):
    def test_both_versions_have_distinct_typed_schemas(self):
        legacy = event(bytes=0, code=-1005)
        rich = event("downloadFirstByte", job="21" * 16, route="tailscale", background=True,
                     durationMs=250, retries=1, confirmedBytes=8, repeatedBytes=0)
        self.assertEqual(checked_events(batch(1, legacy)), [legacy])
        self.assertEqual(checked_events(batch(2, rich)), [rich])
        for invalid in (batch(1, rich), batch(1, event("downloadReady")), batch(1, event(route="lan")),
                        batch(2, rich, event(job="/private/file")), batch(2, event(route="192.168.0.5")),
                        batch(2, event(durationMs=True)), batch(2, event(retries=1.5)),
                        batch(2, event(background=1)), batch(2, event(repeatedBytes=-1)),
                        batch(2, event(token="private")), batch(2, event(path="/private/file")),
                        batch(2, *[rich] * 17)):
            with self.subTest(stage=invalid["events"][0]["stage"], fields=invalid["events"][-1].keys()):
                with self.assertRaises(TransferError):
                    checked_events(invalid)

    def test_largest_app_batch_fits_existing_http_body_limit(self):
        # Use the longest stage and largest values accepted by the schema.
        big = 2 ** 63 - 1
        rich = event("downloadPreparationStarted", bytes=big, code=-big - 1, job="a" * 32,
                     durationMs=big, confirmedBytes=big, repeatedBytes=big, background=False,
                     route="tailscale", retries=1_000_000)
        rich.update(time=4102444800, build="9" * 32)
        payload = batch(2, *[rich] * 16)
        self.assertEqual(len(checked_events(payload)), 16)
        self.assertLess(len(json.dumps(payload).encode("ascii")), 8192)

    def test_acknowledged_events_remain_unique_after_rotation_and_restart(self):
        with tempfile.TemporaryDirectory() as directory, patch("phonedisk.diagnostics.MAX_LOG_SIZE", 650):
            log = Path(directory) / "iphone.jsonl"
            journal = DiagnosticJournal(log)
            old = event()
            rich = {**old, "job": "a" * 32, "route": "lan", "confirmedBytes": 1000}
            journal.append(batch(1, old, old))
            journal.append(batch(2, rich))
            for _ in range(4):
                journal.append(batch(1, event()))
            previous = log.with_suffix(".previous.jsonl")
            self.assertTrue(previous.is_file())
            restarted = DiagnosticJournal(log)
            restarted.append(batch(2, {**rich, "id": rich["id"].upper()}))
            restarted.append(batch(1, old))
            records = [json.loads(line) for path in (previous, log) for line in path.read_text().splitlines()]
            self.assertEqual([record.get("version", 1) for record in records if record["id"] == old["id"]], [1, 2])
            self.assertEqual(len(records), 6)

    def test_new_event_survives_a_truncated_previous_write(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "iphone.jsonl"
            log.write_bytes(b'{"id":')
            new = event()
            DiagnosticJournal(log).append(batch(1, new))
            before, after = log.read_text().splitlines()
            self.assertEqual(before, '{"id":')
            self.assertEqual(json.loads(after)["id"], new["id"])


if __name__ == "__main__":
    unittest.main()
