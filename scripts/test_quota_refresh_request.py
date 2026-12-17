import errno
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
from datetime import datetime, timedelta, timezone
from uuid import uuid4

from scripts import quota_export
from scripts import quota_refresh_request as receiver
from scripts.quota_export import DATEFMT, atomic, observation


class RefreshReceiverTest(unittest.TestCase):
    def setUp(self):
        scope = tempfile.TemporaryDirectory()
        self.addCleanup(scope.cleanup)
        self.folder = Path(scope.name)
        self.at = datetime(2026, 12, 16, 23, 0, tzinfo=timezone.utc)
        self.calls = 0
        diagnostics = patch.object(receiver, "diagnostic")
        diagnostics.start()
        self.addCleanup(diagnostics.stop)

    def request(self, rid=None, at=None, **extra):
        rid = rid or str(uuid4())
        payload = dict(schemaVersion=1,requestID=rid,requestedAt=(at or self.at).strftime(DATEFMT), **extra)
        (self.folder / receiver.REQUEST).write_text(json.dumps(payload), encoding="utf-8")
        return rid

    def run_service(self, providers=(), fail=False, offset=0, sleep=lambda _:None):
        def trigger():
            self.calls += 1
            if fail:
                raise subprocess.CalledProcessError(1, ["fixed-job"])
            rows = [observation(t,w,self.at + timedelta(seconds=offset),82,None,"fixture")
                    for t in providers for w in ("fiveHour","weekly")]
            if rows:
                atomic(self.folder / receiver.OUTPUT,rows)
        return receiver.service(self.folder, trigger=trigger, clock=lambda:self.at,
                                sleep=sleep, attempts=1)

    def test_idle_without_request(self):
        self.assertEqual(self.run_service(),"idle")
        self.assertEqual(self.calls,0)

    def test_live_correlation_dedupe_and_cooldown(self):
        rid = self.request()
        self.assertEqual(self.run_service(("openai","antigravity")),"updated")
        r = receiver.read_result(self.folder / receiver.RESULT)
        self.assertEqual(r["requestID"],rid)
        self.assertEqual(self.run_service(),"duplicate")
        self.request()
        self.assertEqual(self.run_service(),"cooldown")
        self.assertEqual(self.calls,1)

    def test_temporary_file_provider_deadlock_retries_without_waiting_for_new_job(self):
        rid = self.request()
        requested = receiver.read_object(self.folder / receiver.REQUEST)
        delayed = [OSError(errno.EDEADLK, "fixture"), requested, None]
        waits = []
        with patch.object(quota_export, "diagnostic") as log, patch.object(receiver, "read_object", side_effect=delayed):
            self.assertEqual(self.run_service(("openai","antigravity"),sleep=waits.append),"updated")
            log.assert_called_once()
        self.assertEqual(waits,[1])
        self.assertEqual(self.calls,1)
        self.assertEqual(receiver.read_result(self.folder / receiver.RESULT)["requestID"],rid)

    def test_partial_and_stale_observation_not_success(self):
        self.request()
        self.assertEqual(self.run_service(("openai",)),"partial")

    def test_trigger_failure_reports_no_fresh_data(self):
        self.request()
        self.assertEqual(self.run_service(fail=True),"no_fresh_data")

    def test_old_output_is_not_success_after_request(self):
        self.request()
        self.assertEqual(self.run_service(("openai","antigravity"),offset=-1),"no_fresh_data")

    def test_rejects_stale_request_and_injected_fields(self):
        self.request(at=self.at-timedelta(minutes=11))
        with self.assertRaises(ValueError):
            self.run_service()
        self.request(command="not executed")
        with self.assertRaises(ValueError):
            self.run_service()
        self.assertEqual(self.calls,0)

    def test_symlink_and_foreign_response_fail_closed(self):
        outside = self.folder / "outside"
        outside.write_text("{}")
        (self.folder / receiver.REQUEST).symlink_to(outside)
        with self.assertRaises(OSError):
            self.run_service()
        (self.folder / receiver.REQUEST).unlink()
        self.request()
        (self.folder / receiver.RESULT).write_text('{"foreign":1}')
        with self.assertRaises(ValueError):
            self.run_service()
        self.assertEqual(self.calls,0)


if __name__ == "__main__":
    unittest.main()
