from datetime import datetime, timedelta, timezone
import errno
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from scripts import quota_export as q


class QuotaTests(unittest.TestCase):
    at = datetime(2026, 12, 16, 16, tzinfo=timezone.utc)

    def test_openai_separate_windows_and_identity(self):
        data = {"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":29,"windowDurationMins":300,"resetsAt":self.at.timestamp()+60},"secondary":{"usedPercent":66,"windowDurationMins":10080}}}}
        rows = q.parse_openai(data,self.at)
        self.assertEqual([(r["windowID"],r["remainingPercent"]) for r in rows],[("fiveHour",71),("weekly",34)])
        self.assertIn("resetAt",rows[0]); self.assertNotIn("resetAt",rows[1])
        self.assertEqual(q.parse_openai({"rateLimitsByLimitId":{"model":data}},self.at),[])

    def test_openai_reject_duplicate_and_irrelevant_windows(self):
        w = {"usedPercent":54,"windowDurationMins":300}
        self.assertEqual(q.parse_openai({"rateLimits":{"primary":w,"secondary":w}},self.at),[])
        for val in (True,-1,101,float("nan"),"42"):
            self.assertEqual(q.parse_openai({"rateLimits":{"primary":dict(w,usedPercent=val)}},self.at),[])
        self.assertEqual(q.parse_openai({"rateLimits":{"primary":dict(w,windowDurationMins=25)}},self.at),[])

    def test_agy_never_merges_groups_or_treats_amount_as_percent(self):
        raw={"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
            {"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.83},{"window":"weekly","remaining_amount":20}]},
            {"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":0.62}]}]}}}
        first=q.parse_agy(raw,self.at,"Gemini Models")
        self.assertEqual([(r["windowID"],r["remainingPercent"]) for r in first],[("fiveHour",83)])
        self.assertIn("Gemini Models",first[0]["sourceLabel"])
        other=q.parse_agy(raw,self.at,"Claude and GPT models")
        self.assertEqual([(r["windowID"],r["remainingPercent"]) for r in other],[("weekly",62)])
        self.assertEqual(q.parse_agy(raw,self.at,"nonexistent"),[])

    def test_claude_only_quota_never_context_or_transcript(self):
        self.assertEqual(q.parse_claude({"context_window":{"remaining_percentage":17}},self.at),[])
        raw={"cwd":"/private/path","session_id":"discard","rate_limits":{"seven_day":{"used_percentage":28,"resets_at":self.at.timestamp()+3600}}}
        rows=q.parse_claude(raw,self.at)
        self.assertEqual(rows[0]["remainingPercent"],72)
        self.assertEqual(rows[0]["windowID"],"weekly")
        self.assertNotIn("private",json.dumps(rows))
        self.assertNotIn("discard",json.dumps(rows))

    def test_gemini_apps_is_distinct_and_never_uses_antigravity_usage(self):
        data = {"observedAt":self.at.strftime(q.DATEFMT),
                "fiveHour":{"usedPercent":0,"resetAt":(self.at+timedelta(minutes=20)).strftime(q.DATEFMT)},
                "weekly":{"usedPercent":18}}
        rows = q.parse_gemini_ui(data,self.at)
        self.assertEqual([(r["targetID"],r["windowID"],r["remainingPercent"]) for r in rows],
                         [("gemini","fiveHour",100),("gemini","weekly",82)])
        anti = q.observation("antigravity","fiveHour",self.at,20,None,"Antigravity · Gemini Models")
        self.assertEqual(len(q.normalized(rows+[anti],self.at)),3)
        self.assertEqual(rows[1]["observedAt"], data["observedAt"])
        with self.assertRaises(ValueError):
            q.parse_gemini_ui(data,self.at+timedelta(days=3))
        with self.assertRaises(ValueError):
            q.parse_gemini_ui(dict(data,fiveHour={"usedPercent":True}),self.at)
        with self.assertRaises(ValueError):
            q.parse_gemini_ui(dict(data,weekly={"usedPercent":18,"resetAt":"2026-12-14T16:00:00Z"}),self.at)

    def test_history_keeps_precise_observations_and_rejects_future(self):
        r=lambda t,p:q.observation("openai","fiveHour",t,p,None,"source")
        older=r(self.at-timedelta(hours=1),10)
        newer=r(self.at,90)
        future=r(self.at+timedelta(seconds=1),0)
        bad=dict(older,observedAt="2026-12-16T13:not-time",remainingPercent=30)
        rows=q.normalized([older,dict(older,remainingPercent=20),newer,future,bad],self.at)
        self.assertEqual([x["remainingPercent"] for x in rows],[20,90])

    def test_icloud_retries_temporary_errors_but_not_access_denial(self):
        delays = []
        with patch.object(q, "diagnostic"):
            attempts = iter([OSError(errno.EBUSY, "fixture"), json.JSONDecodeError("fixture", "", 0), "ok"])
            def read():
                value = next(attempts)
                if isinstance(value, Exception):
                    raise value
                return value
            self.assertEqual(q.retry_export_file(read, "fixture", sleep=delays.append), "ok")
            self.assertEqual(delays, [2, 5])
            def denied():
                raise PermissionError(errno.EACCES, "fixture")
            with self.assertRaises(PermissionError):
                q.retry_export_file(denied, "fixture", sleep=delays.append)
            self.assertEqual(delays, [2, 5])

    def test_unchanged_sources_do_not_republish_an_old_snapshot(self):
        with tempfile.TemporaryDirectory() as d:
            output = Path(d)/"ai-usage.json"
            row = q.observation("openai","fiveHour",self.at,60,None,"fixture")
            q.atomic(output,[row])
            with patch.object(q, "now", return_value=self.at), patch.object(q, "codex", return_value={}), \
                 patch.object(q, "agy", return_value={}), patch.object(q, "diagnostic"), \
                 patch.object(q, "atomic") as write:
                self.assertTrue(q.run(output,"Gemini Models",Path(d)/"claude.json",Path(d)/"gemini.json"))
                write.assert_not_called()

    def test_safe_atomic_output_and_refuses_non_widget_source(self):
        with tempfile.TemporaryDirectory() as d:
            output=Path(d)/"ai-usage.json"
            row=q.observation("openai","fiveHour",self.at,0,None,"source")
            q.atomic(output,[row])
            self.assertEqual(q.read_widget_file(output),[row])
            self.assertEqual(output.stat().st_mode & 0o777,0o600)
            junk=Path(d)/"not-a-widget.json"
            junk.write_text('{"important":"untouched"}')
            with self.assertRaises(ValueError):q.run(junk,"Gemini Models",Path(d)/"claude.json")
            self.assertEqual(junk.read_text(),'{"important":"untouched"}')
            link=Path(d)/"link.json"; link.symlink_to(output)
            with self.assertRaises(ValueError):q.atomic(link,[])
            self.assertEqual(q.read_widget_file(output),[row])


if __name__=="__main__":
    unittest.main()
