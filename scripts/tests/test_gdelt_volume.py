import io
import unittest
import zipfile
from datetime import datetime, timedelta, timezone
from unittest.mock import patch

from scripts import audit_gdelt_window as audit
from scripts import replay_gdelt_volume as replay
from scripts.daily_pipeline_report import build_report_payload, build_summary_line


class VolumeTest(unittest.TestCase):
    def test_independent_audit_counts_identical_ids_and_rejects_other_slots(self):
        data = io.BytesIO()
        stamp = "20261225221500"
        with zipfile.ZipFile(data, "w") as archive:
            archive.writestr("gkg", (stamp + "-1\tarticle\n") * 2)
        with patch.object(audit.urllib.request, "urlopen") as get:
            response = get.return_value.__enter__.return_value
            response.read.return_value = data.getvalue()
            response.geturl.return_value = f"https://data.gdeltproject.org/gdeltv2/{stamp}.gkg.csv.zip"
            self.assertEqual(audit.source_ids(stamp)[stamp+"-1"], 2)
            response.geturl.return_value = response.geturl.return_value.replace(stamp,"20261225223000")
            with self.assertRaises(ValueError):
                audit.source_ids("20261225223000")

    def test_historical_replay_requires_unique_evidence(self):
        now = datetime.now(timezone.utc)
        row = dict(latest_ingested_at=now, ingestion_id="abc", is_backfill=False, is_complete=True)
        event = ("job", now-timedelta(minutes=1), now+timedelta(minutes=1), "operator")
        for executions in [[], [event,event]]:
            with self.assertRaises(ValueError):
                replay.replay([row.copy()], executions, "scheduler")
        updates = replay.replay([row.copy()], [event], "scheduler")
        self.assertEqual(updates[0]["run_origin"], "manual")
        self.assertEqual(updates[0]["volume_status"], "not_evaluated")
        self.assertEqual(replay.replay([dict(row, run_origin="manual")], [], "scheduler"), [])

    def test_replay_uses_inclusive_ingestion_cutoff_relative_to_source_start(self):
        start = datetime(2026, 12, 29, 0, 0, tzinfo=timezone.utc)
        cutoff = start - timedelta(days=120)

        def sample(when, count):
            return dict(ingestion_id=when.isoformat(), run_origin="scheduled",
                        latest_ingested_at=when + timedelta(hours=2),
                        source_window_start=when, source_window_end=when + timedelta(minutes=45),
                        accepted_row_count=count, malformed_ratio=0, is_backfill=False,
                        is_complete=True, expected_file_count=4, downloaded_file_count=4)

        current = sample(start, 20)
        current.pop("run_origin")
        events = [("scheduled-job", start, start + timedelta(hours=3), "timer")]
        history = [sample(start - timedelta(days=d), 100) for d in (160, 150, 140, 130, 125)]
        def decision():
            return replay.replay(history + [current.copy()], events, "timer")[0]["volume_status"]

        self.assertEqual(decision(), "warming_up")
        history.extend(sample(start - timedelta(days=d), 100) for d in (4, 3, 2, 1))
        history[4]["latest_ingested_at"] = cutoff - timedelta(microseconds=1)
        self.assertEqual(decision(), "warming_up")
        history[4]["latest_ingested_at"] = cutoff
        self.assertEqual(decision(), "low")

    def test_report_separates_scheduled_status_from_manual_attempt(self):
        metrics = dict(latest_gold_ingested_at=datetime.now(timezone.utc), gold_row_count=150,
                       latest_bronze_ingestion_is_complete=True, latest_bronze_run_origin="manual",
                       scheduled_volume_status="seasonal", scheduled_volume_basis="weekday_slot_christmas_v1",
                       scheduled_volume_threshold=1129.85, scheduled_volume_rows=1669)
        for streak, action in [(0,"healthy"), (2,"gdelt_low_volume_warning"), (3,"gdelt_low_volume_failure")]:
            metrics["consecutive_complete_low_volume_run_count"] = streak
            metrics["scheduled_volume_status"] = "low" if streak else "seasonal"
            report = build_report_payload(latest_metrics=metrics, exclusion_counts={"eligible": 100})
            self.assertEqual(report["action_needed"], action)
            line = build_summary_line(report)
            self.assertIn("origin=manual", line)
            self.assertIn("scheduled_volume=" + metrics["scheduled_volume_status"], line)
