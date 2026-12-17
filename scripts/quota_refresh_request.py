#!/usr/bin/env python3
"""Service a single versioned refresh request in the private widget sync folder."""
import argparse
from datetime import datetime, timedelta
import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import time
from uuid import UUID

if __package__:
    from .quota_export import DATEFMT, UTC, diagnostic, now, read_widget_file, retry_export_file
else:
    from quota_export import DATEFMT, UTC, diagnostic, now, read_widget_file, retry_export_file

REQUEST = "ai-usage-refresh-request.json"
RESULT = "ai-usage-refresh-result.json"
OUTPUT = "ai-usage.json"
LIMIT = 1024
SERIALIZED_EXPORT_JOB = "local.jongho.ai-usage-refresh"


def read_object(path):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return None
    with os.fdopen(fd, "rb") as f:
        if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
            raise ValueError("not a regular file")
        data = f.read(LIMIT + 1)
    if len(data) > LIMIT:
        raise ValueError("message too large")
    obj = json.loads(data)
    if not isinstance(obj, dict):
        raise ValueError("expected object")
    return obj


def date(value):
    if not isinstance(value, str) or len(value) != 20:
        raise ValueError("invalid timestamp")
    parsed = datetime.strptime(value, DATEFMT).replace(tzinfo=UTC)
    if parsed.strftime(DATEFMT) != value:
        raise ValueError("noncanonical timestamp")
    return parsed


def parse_request(obj, at):
    if not obj or set(obj) != {"schemaVersion", "requestID", "requestedAt"}:
        raise ValueError("unknown request")
    if type(obj["schemaVersion"]) is not int or obj["schemaVersion"] != 1:
        raise ValueError("unknown schema")
    rid = obj["requestID"]
    if not isinstance(rid, str) or len(rid) != 36 or str(UUID(rid)) != rid:
        raise ValueError("invalid ID")
    requested = date(obj["requestedAt"])
    if not at - timedelta(minutes=10) <= requested <= at + timedelta(seconds=15):
        raise ValueError("stale or future request")
    return rid, requested


def read_result(path):
    old = read_object(path)
    if old is not None:
        if (set(old) != {"schemaVersion", "requestID", "status", "completedAt"}
                or type(old["schemaVersion"]) is not int or old["schemaVersion"] != 1
                or old["status"] not in ("updated", "partial", "no_fresh_data")
                or not isinstance(old["requestID"], str)
                or str(UUID(old["requestID"])) != old["requestID"]):
            raise ValueError("refusing to overwrite an unrelated file")
        date(old["completedAt"])
    return old


def fresh_windows(output, threshold):
    try:
        rows = read_widget_file(output)
    except (OSError, ValueError):
        return set()
    return {(r.get("targetID"), r.get("windowID")) for r in rows if isinstance(r, dict)
            and r.get("targetID") in ("openai", "antigravity")
            and r.get("windowID") in ("fiveHour", "weekly")
            and isinstance(r.get("observedAt"), str)
            and r["observedAt"] >= threshold}


def write_result(path, rid, status, at):
    if path.is_symlink():
        raise ValueError("refusing linked destination")
    fd, temp = tempfile.mkstemp(prefix=".aiusage-result-", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(dict(schemaVersion=1,requestID=rid,status=status,completedAt=at.strftime(DATEFMT)), f)
            f.write("\n")
            f.flush()
            os.fsync(f.fileno())
        os.replace(temp,path)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)


def kickoff():
    # Fixed local job only. No path, command, credential or arguments from the request.
    subprocess.run(["/bin/launchctl", "kickstart", f"gui/{os.getuid()}/{SERIALIZED_EXPORT_JOB}"],
                   capture_output=True, timeout=8, check=True)


def service(folder, trigger=kickoff, clock=now, sleep=time.sleep, attempts=26):
    def cloud_io(action, phase):
        # EDEADLK from File Provider is transient while iCloud replaces a coordinated file.
        # Retry within this run rather than waiting for the next launchd interval.
        return retry_export_file(action, phase, sleep=sleep, delays=(1, 2, 3, 5, 8, 8), job="quota-requests")

    obj = cloud_io(lambda: read_object(folder / REQUEST), "read iPhone request")
    if obj is None:
        return "idle"
    at = clock()
    rid, requested = parse_request(obj, at)
    # A reply is also a bounded rate limiter, saving at most one export per 60 seconds.
    result_path = folder / RESULT
    old = cloud_io(lambda: read_result(result_path), "read previous reply")
    if old is not None:
        if old["requestID"] == rid:
            return "duplicate"
        if at - date(old["completedAt"]) < timedelta(seconds=60):
            return "cooldown"
    try:
        trigger()
    except (OSError, subprocess.SubprocessError) as exc:
        diagnostic("quota-requests", "could not start Mac export", exc)
        cloud_io(lambda: write_result(result_path, rid, "no_fresh_data", max(clock(), requested)),
                 "write failure reply")
        return "no_fresh_data"
    threshold = max(requested, at).strftime(DATEFMT)
    expected = {(provider,window) for provider in ("openai","antigravity")
                for window in ("fiveHour","weekly")}
    seen = set()
    for _ in range(attempts):
        seen = fresh_windows(folder / OUTPUT, threshold)
        if expected <= seen:
            break
        sleep(2)
    seen = fresh_windows(folder / OUTPUT, threshold)
    status = "updated" if expected <= seen else "partial" if seen else "no_fresh_data"
    cloud_io(lambda: write_result(result_path, rid, status, max(clock(), requested)), "write fresh reply")
    diagnostic("quota-requests", "receipt " + status)
    return status


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--folder", required=True, type=Path)
    args = parser.parse_args()
    if args.folder.is_symlink() or not args.folder.is_dir():
        return 2
    try:
        service(args.folder)
    except (OSError, ValueError, TypeError) as exc:
        # Ignore expected old requests, but surface file-provider and format failures locally.
        if str(exc) != "stale or future request":
            diagnostic("quota-requests", "request not processed", exc)
        return 0
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
