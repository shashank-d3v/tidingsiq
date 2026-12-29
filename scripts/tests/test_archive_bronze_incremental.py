import sqlite3
import sys
import unittest
from datetime import datetime, timezone
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

from scripts import archive_bronze_incremental as worker


class IncrementalArchiveTest(unittest.TestCase):
    def test_bounds_preserve_exact_checkpoint_and_utc_cutoff(self):
        lower, upper = worker.bounds({"cutoff_timestamp": "2026-08-13T00:00:00+00:00"}, datetime(2026, 9, 28, 12, tzinfo=timezone.utc), 45)
        self.assertEqual(lower.isoformat(), "2026-08-13T00:00:00+00:00")
        self.assertEqual(upper.isoformat(), "2026-08-14T00:00:00+00:00")

    def setup_clients(self, store_cls, client_cls, mismatches=0):
        store = store_cls.return_value
        store.read.return_value = {"cutoff_timestamp": "1970-01-01T00:00:00+00:00"}
        store.write.return_value = "123"
        client = client_cls.return_value
        client.get_table.return_value = SimpleNamespace(num_rows=3)
        client.query.side_effect = [MagicMock(result=MagicMock(return_value=rows)) for rows in ([], [], [{"mismatches": mismatches}])]
        return store, client

    @patch.object(worker.bigquery, "Client")
    @patch.object(worker, "ObjectStore")
    def test_verified_export_advances_checkpoint_after_immutable_manifest(self, store_cls, client_cls):
        store, client = self.setup_clients(store_cls, client_cls)
        result = worker.run("example-project", "gs://example/archive")
        self.assertEqual(result["exported_row_count"], 3)
        names = [call.args[0] for call in store.write.call_args_list]
        self.assertEqual(names[0], "archive.lock")
        self.assertTrue(names[1].startswith("manifests/"))
        self.assertEqual(names[2], "checkpoint.json")
        store.unlock.assert_called_once_with("123")
        client.delete_table.assert_called_once()
        self.assertTrue(all("DELETE FROM" not in call.args[0].upper() for call in client.query.call_args_list))

    @patch.object(worker.bigquery, "Client")
    @patch.object(worker, "ObjectStore")
    def test_parquet_mismatch_does_not_advance_checkpoint_or_discard_snapshot(self, store_cls, client_cls):
        store, client = self.setup_clients(store_cls, client_cls, mismatches=1)
        with self.assertRaisesRegex(RuntimeError, "mismatched"):
            worker.run("example-project", "gs://example/archive")
        self.assertEqual([call.args[0] for call in store.write.call_args_list], ["archive.lock"])
        client.delete_table.assert_not_called()
        store.unlock.assert_called_once_with("123")

    @patch.object(worker.bigquery, "Client")
    @patch.object(worker, "ObjectStore")
    def test_repeated_run_does_not_export_again(self, store_cls, client_cls):
        store, client = self.setup_clients(store_cls, client_cls)
        store.read.return_value = {"cutoff_timestamp": "2999-01-01T00:00:00+00:00"}
        self.assertEqual(worker.run("example-project", "gs://example/archive")["status"], "noop")
        client.query.assert_not_called()
        self.assertEqual(store.write.call_count, 1)

    @patch.object(worker.bigquery, "Client")
    @patch.object(worker, "ObjectStore")
    def test_lock_conflict_cannot_export_or_release_another_workers_lock(self, store_cls, client_cls):
        store, client = self.setup_clients(store_cls, client_cls)
        store.write.side_effect = RuntimeError("generation precondition")
        with self.assertRaises(RuntimeError):
            worker.run("example-project", "gs://example/archive")
        client.query.assert_not_called()
        store.unlock.assert_not_called()

    @patch.object(worker.bigquery, "Client")
    @patch.object(worker, "ObjectStore")
    def test_export_failure_leaves_checkpoint_unchanged(self, store_cls, client_cls):
        store, client = self.setup_clients(store_cls, client_cls)
        client.query.side_effect = [MagicMock(result=MagicMock(return_value=[])), RuntimeError("export failed")]
        with self.assertRaises(RuntimeError):
            worker.run("example-project", "gs://example/archive")
        self.assertEqual(store.write.call_count, 1)
        store.unlock.assert_called_once_with("123")
        client.delete_table.assert_not_called()

    def test_retention_rejects_shorter_than_silver_horizon(self):
        with self.assertRaises(ValueError):
            worker.prune_archived("example-project", "gs://example/archive", 45)

    @patch.object(worker.bigquery, "Client")
    @patch.object(worker, "ObjectStore")
    def test_retention_requires_completed_checkpoint(self, store_cls, client_cls):
        store_cls.return_value.read.return_value = None
        with self.assertRaisesRegex(RuntimeError, "checkpoint"):
            worker.prune_archived("example-project", "gs://example/archive")
        client_cls.assert_not_called()
        store_cls.return_value.unlock.assert_called_once()

    @patch.object(worker.bigquery, "Client")
    @patch.object(worker, "ObjectStore")
    def test_backlog_batches_are_bounded_and_verified(self, store_cls, client_cls):
        store = store_cls.return_value
        batch = "a" * 32
        store.bucket, store.prefix = "example", "archive"
        store.read.return_value = {
            "cutoff_timestamp": "2020-01-02T00:00:00+00:00",
            "previous_cutoff_timestamp": "2020-01-01T00:00:00+00:00",
            "status": "exported", "batch_id": batch,
            "archive_uri": f"gs://example/archive/batches/{batch}/*.parquet",
            "candidate_row_count": 45667, "exported_row_count": 45667,
        }
        when = datetime(2020, 1, 1, tzinfo=timezone.utc)
        query = client_cls.return_value.query
        for total, selected in [(45667, 20000), (25667, 20000), (5667, 5667), (0, 0)]:
            query.reset_mock()
            query.return_value.result.return_value = [
                dict(total=total, selected=selected, oldest=when, newest=when)]
            result = worker.prune_archived("example-project", "gs://example/archive")
            self.assertEqual(result["remaining_row_count"], total-selected)
            self.assertEqual(result["deleted_row_count"], selected)
            self.assertEqual(query.call_count, 2 if total else 1)
            if total:
                sql = query.call_args.args[0]
                self.assertIn("2020-01-02T00:00:00+00:00", sql)
                self.assertIn("COALESCE(published_at, ingested_at)", sql)
                self.assertIn("running <= 20000", sql)
                self.assertIn("BEGIN TRANSACTION", sql)
                self.assertLess(sql.index("Committed Parquet mismatch"), sql.index("DELETE FROM"))
                self.assertIn(f"ASSERT @@row_count = {selected}", sql)
                self.assertIn("COMMIT TRANSACTION", sql)

    @patch.object(worker, "committed_uris", return_value=["gs://test/batch/*.parquet"])
    def test_parquet_comparison_rejects_archive_only_payload_and_duplicate_drift(self, _uris):
        # Run the actual comparison CTE. The SQLite fixture represents a
        # full serialized row by its payload for one fixed key.
        client = MagicMock()
        when = datetime(2026, 9, 28, tzinfo=timezone.utc)
        client.query.return_value.result.return_value = [
            dict(total=1, selected=1, oldest=when, newest=when)]
        worker.prune_batch(client, None, None, "test.bronze.trial", when, 20000)
        sql = client.query.call_args.args[0].split("ASSERT NOT EXISTS (", 1)[1]
        sql = sql.split(") AS 'Committed Parquet mismatch'", 1)[0]
        sql = sql.replace("TO_JSON_STRING(t)", "t.payload")
        db = sqlite3.connect(":memory:")
        self.addCleanup(db.close)
        db.executescript("""
            CREATE TABLE picked(ingested_at,source_record_id);
            INSERT INTO picked VALUES (1,'a');
            CREATE TABLE victims(ingested_at,source_record_id,payload);
            INSERT INTO victims VALUES (1,'a','expected');
            CREATE TABLE archived(ingested_at,source_record_id,payload);
            INSERT INTO archived VALUES (1,'other','unselected');
        """)
        for payloads in [[], ["expected"], ["unexpected"], ["expected", "unexpected"],
                         ["expected", "expected"]]:
            with self.subTest(payloads=payloads):
                db.execute("DELETE FROM archived WHERE source_record_id='a'")
                db.executemany("INSERT INTO archived VALUES (1,'a',?)", [(v,) for v in payloads])
                self.assertEqual(bool(db.execute(sql).fetchall()), payloads != ["expected"])

    def test_invalid_manifest_or_missing_predecessor_blocks_delete(self):
        when = datetime(2020, 1, 1, tzinfo=timezone.utc)
        client, store = MagicMock(), MagicMock()
        client.query.return_value.result.return_value = [
            dict(total=2, selected=2, oldest=when, newest=when)]
        batch = "b" * 32
        store.bucket, store.prefix = "example", "archive"
        checkpoint = dict(batch_id=batch, status="exported", candidate_row_count=2,
                          archive_uri=f"gs://example/archive/batches/{batch}/*.parquet",
                          cutoff_timestamp="2020-01-03T00:00:00+00:00",
                          previous_cutoff_timestamp="2020-01-02T00:00:00+00:00")
        for exported in (1, 2):
            client.reset_mock()
            with self.assertRaises(RuntimeError):
                worker.prune_batch(client, store, dict(checkpoint, exported_row_count=exported),
                                   "example.bronze.test", when, 20000)
            self.assertEqual(client.query.call_count, 1)

    @patch.object(worker, "ObjectStore")
    @patch.object(worker, "prune_archived")
    @patch.object(worker, "run")
    def test_health_and_failure_phase(self, run, prune, store):
        run.return_value = {"status": "noop"}
        prune.return_value = {"remaining_row_count": 15}
        with patch("sys.argv", ["worker", "--project-id", "example-project",
                               "--archive-uri-prefix", "gs://example/archive", "--prune-after-days", "90"]):
            self.assertEqual(worker.main(), 0)
            self.assertEqual(store.return_value.write.call_args.args[1]["status"], "backlog")
            prune.side_effect = RuntimeError("mismatch")
            self.assertEqual(worker.main(), 1)
            self.assertEqual(store.return_value.write.call_args.args[1]["status"], "failed")
            store.reset_mock()
            prune.reset_mock()
            run.return_value = {"status": "dry_run"}
            with patch("sys.argv", [*sys.argv, "--dry-run"]):
                self.assertEqual(worker.main(), 0)
                store.return_value.write.assert_not_called()
                prune.assert_not_called()

    def test_committed_chain_skips_empty_and_newer_windows(self):
        store = MagicMock(bucket="test", prefix="automated")

        def window(day, rows):
            batch = f"{day:032x}"
            return dict(
                status="exported" if rows else "noop",
                batch_id=batch,
                archive_uri=f"gs://test/automated/batches/{batch}/*.parquet",
                previous_cutoff_timestamp=f"2026-09-{day:02}T00:00:00+00:00",
                cutoff_timestamp=f"2026-09-{day+1:02}T00:00:00+00:00",
                previous_manifest=f"manifests/{day-1:032x}.json",
                exported_row_count=rows,
                candidate_row_count=rows,
            )

        chain = [window(3, 10), window(2, 0), window(1, 5)]
        store.read.side_effect = chain
        oldest = datetime(2026, 9, 1, tzinfo=timezone.utc)
        newest = datetime(2026, 9, 3, tzinfo=timezone.utc)
        self.assertEqual(worker.committed_uris(store, window(4, 7), oldest, newest),
                         [chain[0]["archive_uri"], chain[2]["archive_uri"]])
        self.assertEqual(store.read.call_count, 3)
        for broken in ({"archive_uri": "gs://other/rogue/*.parquet"},
                       {"cutoff_timestamp": "2026-09-05T00:00:00+00:00"},
                       {"batch_id": "a"*32}):
            store.read.side_effect = [dict(chain[0], **broken)]
            with self.assertRaises(RuntimeError):
                worker.committed_uris(store, window(4, 7), oldest, newest)

    def test_oversized_group_and_failed_transaction_release_lock(self):
        with patch.object(worker, "ObjectStore") as stores, patch.object(worker.bigquery, "Client") as clients:
            store, client = stores.return_value, clients.return_value
            store.read.return_value = {"cutoff_timestamp": "2026-01-01T00:00:00+00:00"}
            client.query.return_value.result.return_value = [dict(total=20001, selected=0)]
            with self.assertRaisesRegex(RuntimeError, "exceeds"):
                worker.prune_archived("example-project", "gs://test/archive")
            client.query.assert_called_once()
            store.unlock.assert_called_once()
            store.unlock.reset_mock()
            when = datetime(2025, 12, 1, tzinfo=timezone.utc)
            plan = dict(total=20001, selected=20000, oldest=when, newest=when)
            client.query.return_value.result.side_effect = [[plan], RuntimeError("Parquet mismatch")]
            with patch.object(worker, "committed_uris", return_value=["gs://test/example/*.parquet"]):
                with self.assertRaisesRegex(RuntimeError, "Parquet mismatch"):
                    worker.prune_archived("example-project", "gs://test/archive")
            store.unlock.assert_called_once()
