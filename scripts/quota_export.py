#!/usr/bin/env python3
"""Read official provider quota responses, export only the widget's versioned JSON."""
import argparse
from datetime import datetime, timedelta, timezone
import errno
import json
import logging
from logging.handlers import RotatingFileHandler
import math
import os
from pathlib import Path
import select
import shutil
import stat
import subprocess
import sys
import tempfile
import time

UTC = timezone.utc
ROOT = Path(__file__).resolve().parents[1]
CACHE = Path.home() / "Library/Application Support/AI Usage Widget/claude-status.json"
GEMINI_UI_CACHE = CACHE.with_name("gemini-ui.json")
DATEFMT = "%Y-%m-%dT%H:%M:%SZ"
MAX_BYTES = 192_000
MAX_ROWS = 360
TARGETS = {"openai", "claude", "antigravity", "gemini"}
WINDOWS = {"fiveHour", "weekly"}
AUTH_ENV = {"OPENAI_API_KEY", "CODEX_API_KEY", "GEMINI_API_KEY", "GOOGLE_API_KEY", "ANTHROPIC_API_KEY"}


def diagnostic(job, phase, exc=None):
    """Bounded local diagnostics: no exception strings, responses, quotas, or credentials."""
    logger = logging.getLogger("aiusage." + job)
    try:
        if not logger.handlers:
            folder = CACHE.parent
            folder.mkdir(mode=0o700, parents=True, exist_ok=True)
            if folder.is_symlink() or folder.stat().st_mode & 0o077:
                return
            path = folder / (job + ".log")
            if path.is_symlink():
                return
            fd = os.open(path, os.O_CREAT | os.O_APPEND | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
            os.close(fd)
            handler = RotatingFileHandler(path, maxBytes=48_000, backupCount=1, encoding="utf-8", delay=True)
            handler.setFormatter(logging.Formatter("%(asctime)s %(message)s"))
            logger.addHandler(handler)
            logger.setLevel(logging.INFO)
            logger.propagate = False
        logger.info("%s type=%s errno=%s", phase,
                    type(exc).__name__ if exc is not None else "-", getattr(exc, "errno", None))
    except OSError:
        pass


TRANSIENT_FILE_ERRORS = {errno.EAGAIN, errno.EBUSY, errno.EINTR, errno.ETIMEDOUT, errno.ESTALE,
                         errno.ENOENT, errno.EIO, errno.EDEADLK}


def retry_export_file(action, phase, sleep=time.sleep, delays=(2, 5), job="quota-export"):
    """Allow short file-provider interruptions to settle, never bypass access controls."""
    for index in range(len(delays) + 1):
        try:
            return action()
        except (OSError, json.JSONDecodeError) as exc:
            if index == len(delays) or (isinstance(exc, OSError) and exc.errno not in TRANSIENT_FILE_ERRORS):
                diagnostic(job, phase + ": failed", exc)
                raise
            diagnostic(job, phase + ": retry", exc)
            sleep(delays[index])


def now():
    return datetime.now(UTC).replace(microsecond=0)


def stamp(v):
    if isinstance(v, bool):
        return None
    try:
        if isinstance(v, (int, float)):
            return datetime.fromtimestamp(v, UTC).strftime(DATEFMT)
        if isinstance(v, str):
            t = datetime.fromisoformat(v)
            return t.astimezone(UTC).strftime(DATEFMT) if t.tzinfo else None
    except (ValueError, OverflowError, OSError):
        return None
    return None


def number(x, maximum):
    return not isinstance(x, bool) and isinstance(x, (int, float)) and math.isfinite(x) and 0 <= x <= maximum


def observation(target, window, at, left, reset, label):
    if not number(left, 100):
        return None
    row = dict(targetID=target, windowID=window, observedAt=at.strftime(DATEFMT),
               remainingPercent=round(left, 3), sourceLabel=label)
    reset = stamp(reset)
    if reset and reset > row["observedAt"]:
        row["resetAt"] = reset
    return row


def emitted(*rows):
    return [r for r in rows if r is not None]


def parse_openai(data, at):
    buckets = data.get("rateLimitsByLimitId") or {}
    base = buckets.get("codex") if buckets else data.get("rateLimits")
    if not isinstance(base, dict) or base.get("limitId") not in (None, "codex"):
        return []
    if base.get("planType") in ("api", "api_key") or base.get("normalModelSlug") not in (None, ""):
        return []
    windows = {300: "fiveHour", 10080: "weekly"}
    out = {}
    for hint in ("primary", "secondary"):
        w = base.get(hint)
        if not isinstance(w, dict) or w.get("windowDurationMins") not in windows or not number(w.get("usedPercent"), 100):
            continue
        key = windows[w["windowDurationMins"]]
        if key in out:
            return []
        out[key] = observation("openai", key, at, 100-w["usedPercent"], w.get("resetsAt"), "OpenAI · 공식 Codex 조회")
    return list(out.values())


def parse_agy(data, at, group):
    if data.get("status") != "SUCCESS":
        return []
    command = data.get("command")
    if not isinstance(command, dict) or command.get("name") != "usage":
        return []
    groups = (command.get("data") or {}).get("groups")
    if not isinstance(groups, list):
        return []
    matches = [g for g in groups if isinstance(g, dict) and g.get("name") == group]
    if len(matches) != 1:
        return []
    out = {}
    for w in matches[0].get("buckets") or []:
        if not isinstance(w, dict):
            continue
        key = {"5h": "fiveHour", "weekly": "weekly"}.get(w.get("window"))
        left = w.get("remaining_fraction")
        if not key or not number(left, 1) or w.get("disabled") is True:
            continue
        if key in out:
            return []
        out[key] = observation("antigravity", key, at, 100*left, w.get("reset_time"), "Antigravity · "+group)
    return list(out.values())


def parse_claude(data, at):
    limits = data.get("rate_limits") or {}
    vals = []
    for key, window in (("five_hour", "fiveHour"), ("seven_day", "weekly")):
        w = limits.get(key)
        if isinstance(w, dict) and number(w.get("used_percentage"), 100):
            vals.append(observation("claude", window, at, 100-w["used_percentage"], w.get("resets_at"), "Claude Code · 공식 상태줄"))
    return vals


def parse_gemini_ui(data, at):
    """Import only an explicitly observed, time-stamped official UI snapshot."""
    if not isinstance(data, dict) or set(data) != {"observedAt", "fiveHour", "weekly"}:
        raise ValueError("unrecognized Gemini Apps snapshot")
    ts = stamp(data["observedAt"])
    if not ts or ts != data["observedAt"]:
        raise ValueError("expected an explicit UTC observation timestamp")
    observed = datetime.strptime(ts, DATEFMT).replace(tzinfo=UTC)
    if not at - timedelta(hours=48) <= observed <= at:
        raise ValueError("Gemini Apps snapshot timestamp is not current")
    rows = []
    for window in ("fiveHour", "weekly"):
        raw = data[window]
        if not isinstance(raw, dict) or not {"usedPercent"} <= set(raw) <= {"usedPercent", "resetAt"}:
            raise ValueError("unexpected quota measurement")
        used = raw["usedPercent"]
        if not number(used, 100):
            raise ValueError("expected a displayed usage percentage")
        reset = raw.get("resetAt")
        if reset is not None:
            if not isinstance(reset, str) or stamp(reset) != reset:
                raise ValueError("invalid explicit reset timestamp")
            rt = datetime.strptime(reset, DATEFMT).replace(tzinfo=UTC)
            if not observed < rt <= observed + timedelta(hours=5 if window == "fiveHour" else 168):
                raise ValueError("reset hour is outside the expected window")
        rows.append(observation("gemini", window, observed, 100-used, reset, "Gemini Apps · Usage Limits"))
    return rows


def executable(name):
    mac = Path.home()
    candidates = [Path("/opt/homebrew/bin")/name, mac/".local/bin"/name,
                  Path("/usr/local/bin")/name, Path(shutil.which(name) or "/nonexistent")]
    for p in candidates:
        if p.is_file() and os.access(p, os.X_OK):
            return str(p)
    raise RuntimeError("local tool not available")


def env():
    return {k:v for k,v in os.environ.items() if k not in AUTH_ENV}


def codex():
    with tempfile.TemporaryDirectory(prefix="ai-quota-") as cwd:
        p = subprocess.Popen([executable("codex"), "app-server"], cwd=cwd, env=env(),
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0)
        pending = b""
        def send(obj):
            p.stdin.write(json.dumps(obj).encode() + b"\n")
        def receive(rid):
            nonlocal pending
            deadline = time.monotonic() + 14
            while time.monotonic() < deadline:
                if b"\n" not in pending:
                    ready, _, _ = select.select([p.stdout], [], [], max(0, deadline-time.monotonic()))
                    if not ready:
                        break
                    chunk = os.read(p.stdout.fileno(), 65536)
                    if not chunk:
                        break
                    pending += chunk
                    if len(pending) > MAX_BYTES:
                        raise ValueError("provider output too large")
                while b"\n" in pending:
                    row, pending = pending.split(b"\n", 1)
                    item = json.loads(row)
                    if isinstance(item, dict) and item.get("id") == rid and "result" in item:
                        return item["result"]
                    if isinstance(item, dict) and item.get("id") == rid and "error" in item:
                        raise RuntimeError("quota unavailable")
            raise RuntimeError("quota read timed out")
        try:
            send(dict(id=0, method="initialize", params={"clientInfo": {"name": "personal_usage_widget",
                       "title": "Personal Usage Widget", "version": "0.1.0"}}))
            receive(0)
            send(dict(method="initialized", params={}))
            send(dict(id=1, method="account/rateLimits/read"))
            return receive(1)
        finally:
            if p.poll() is None:
                p.terminate()
            try:
                p.wait(2)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()


def agy():
    with tempfile.TemporaryDirectory(prefix="ai-quota-") as cwd:
        cmd = [executable("agy"),"usage","--json"]
        p = subprocess.run(cmd, cwd=cwd, env=env(), stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=20)
        if p.returncode or len(p.stdout) > MAX_BYTES:
            raise RuntimeError("quota unavailable")
        return json.loads(p.stdout)


def read_widget_file(path):
    if path.is_symlink() or not stat.S_ISREG(path.stat().st_mode):
        raise ValueError("expected a regular file")
    with path.open("rb") as f:
        raw = f.read(MAX_BYTES+1)
    if len(raw) > MAX_BYTES:
        raise ValueError("export is too large")
    obj = json.loads(raw)
    if not isinstance(obj, dict) or obj.get("schemaVersion") != 1 or not isinstance(obj.get("observations"), list):
        raise ValueError("refusing to overwrite an unrelated file")
    return obj["observations"]


def normalized(rows, at):
    cutoff = (at - timedelta(hours=48)).strftime(DATEFMT)
    until = at.strftime(DATEFMT)
    windows = {}
    for r in rows:
        if not isinstance(r, dict):
            continue
        t,w,ts,left,label=[r.get(x) for x in ("targetID","windowID","observedAt","remainingPercent","sourceLabel")]
        if not (isinstance(t,str) and t in TARGETS and isinstance(w,str) and w in WINDOWS and
                isinstance(ts,str) and cutoff <= ts <= until and number(left,100) and
                isinstance(label,str) and 1 <= len(label) <= 48):
            continue
        try:
            date = datetime.strptime(ts, DATEFMT).replace(tzinfo=UTC)
        except ValueError:
            continue
        row = observation(t,w,date,left,r.get("resetAt"),label)
        windows[(t,w,ts)] = row
    return sorted(windows.values(), key=lambda row: (row["observedAt"], row["targetID"], row["windowID"]))[-MAX_ROWS:]


def atomic(path, rows):
    if path.is_symlink():
        raise ValueError("refusing a linked output")
    path.parent.mkdir(mode=0o700,parents=True,exist_ok=True)
    data = json.dumps(dict(schemaVersion=1,observations=rows),ensure_ascii=False,separators=(",",":"))+"\n"
    if len(data.encode()) > MAX_BYTES:
        raise ValueError("export is too large")
    fd,temp=tempfile.mkstemp(prefix=".aiquota-",dir=path.parent)
    try:
        with os.fdopen(fd,"w",encoding="utf-8") as f:
            f.write(data); f.flush(); os.fsync(f.fileno())
        os.replace(temp,path)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)


def run(output, group, claude_file, gemini_ui_file=GEMINI_UI_CACHE):
    old = retry_export_file(lambda: read_widget_file(output) if output.is_symlink() or output.exists() else [], "read export")
    # Distinct Antigravity model groups have distinct limits; never mix histories.
    old = [r for r in old if isinstance(r, dict) and
           (r.get("targetID") != "antigravity" or r.get("sourceLabel") == "Antigravity · "+group)]
    additions = []
    for name, f in (("OpenAI", lambda: parse_openai(codex(),now())),
                    ("Antigravity", lambda: parse_agy(agy(),now(),group)),
                    ("Claude Code", lambda: read_widget_file(claude_file) if claude_file.exists() else []),
                    ("Gemini Apps snapshot", lambda: read_widget_file(gemini_ui_file) if gemini_ui_file.exists() else [])):
        try:
            records = f()
            additions.extend(records)
            print(f"{name}: {'read quota windows' if records else 'no verified data; keep previous or use manual'}")
        except (OSError,ValueError,RuntimeError,TypeError,AttributeError,subprocess.TimeoutExpired) as exc:
            diagnostic("quota-export", name + ": unavailable", exc)
            print(f"{name}: unavailable; keep previous or use manual")
    at = now()
    merged = normalized(old+additions,at)
    if not merged:
        diagnostic("quota-export", "no verified data")
        return False
    if merged == normalized(old,at):
        diagnostic("quota-export", "no new observation; keeping iCloud file")
        return True
    retry_export_file(lambda: atomic(output,merged), "write export")
    diagnostic("quota-export", "published")
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output",type=Path,default=ROOT/"exports/ai-usage.json")
    parser.add_argument("--claude-file",type=Path,default=CACHE)
    parser.add_argument("--antigravity-group",choices=("Gemini Models","Claude and GPT models"),default="Gemini Models")
    parser.add_argument("--capture-claude",action="store_true",help="Accept Claude's official status-line payload via stdin, save quota only.")
    parser.add_argument("--gemini-ui-file",type=Path,default=GEMINI_UI_CACHE)
    parser.add_argument("--capture-gemini-ui",action="store_true",help="Save an explicitly observed Gemini Apps Usage Limits snapshot. Does not access Gemini.")
    parser.add_argument("--every",type=int,help="Refresh in the foreground every N seconds (at least 900).")
    args = parser.parse_args()
    try:
        if args.capture_claude and args.capture_gemini_ui:
            parser.error("choose one capture mode")
        if args.capture_gemini_ui:
            raw = sys.stdin.buffer.read(2049)
            if len(raw) > 2048:
                raise ValueError("Gemini snapshot too large")
            at = now()
            rows = parse_gemini_ui(json.loads(raw), at)
            f = args.gemini_ui_file
            previous = read_widget_file(f) if f.is_symlink() or f.exists() else []
            atomic(f, normalized(previous + rows, at))
            print("Gemini Apps UI snapshot captured")
            return 0
        if args.capture_claude:
            raw = sys.stdin.buffer.read(MAX_BYTES+1)
            if len(raw) <= MAX_BYTES:
                rows = parse_claude(json.loads(raw),now())
                if rows:
                    if args.claude_file.is_symlink() or args.claude_file.exists():
                        old = read_widget_file(args.claude_file)
                    else:
                        old = []
                    atomic(args.claude_file,normalized(old+rows,now()))
                    print("Claude quota captured")
                else:
                    print("Claude quota not reported")
            return 0
        if args.every is not None and args.every < 900:
            parser.error("--every must be at least 900 seconds")
        while True:
            result = run(args.output,args.antigravity_group,args.claude_file,args.gemini_ui_file)
            if args.every is None:
                return 0 if result else 2
            time.sleep(args.every)
    except KeyboardInterrupt:
        return 0
    except (OSError,ValueError,RuntimeError,TypeError,AttributeError) as exc:
        diagnostic("quota-export", "export failed", exc)
        print("No changes: could not validate the input or save the quota file.",file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
