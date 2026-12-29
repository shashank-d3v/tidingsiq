"""Dry-run by default. Label historical attempts only after matching execution identity."""
import argparse
import csv
import json
import sys
from collections import Counter
from datetime import datetime
from pathlib import Path

from google.cloud import bigquery

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "pipeline/bruin/assets/bronze"))
import gdelt_news_raw as worker


def replay(rows, executions, scheduler):
    history = []
    updates = []
    for row in rows:
        if row.get("run_origin"):
            history.insert(0, row)
            continue
        matches = [(name, creator) for name, start, end, creator in executions
                   if start <= row["latest_ingested_at"] <= end]
        if len(matches) != 1 or not matches[0][1]:
            raise ValueError(f"Ambiguous or missing execution for {row['ingestion_id']}")
        name, creator = matches[0]
        origin = "scheduled" if scheduler == creator else "manual"
        if row["is_backfill"]:
            origin = "backfill"
        row["run_origin"] = origin
        result = worker.RunGuardrailResult()
        if origin == "scheduled" and row["is_complete"]:
            start, files = row["source_window_start"], row["expected_file_count"]
            basis, counts = worker._select_history(history, start, files, worker.DEFAULT_BASELINE_RUNS)
            result = worker._evaluate_volume(row["accepted_row_count"], row["malformed_ratio"] > 0,
                                             start, files, basis, counts)
        updates.append(dict(ingestion_id=row["ingestion_id"], execution_name=name, run_origin=origin,
                            volume_basis=result.basis, volume_status=result.status,
                            volume_average=result.baseline_average_accepted_row_count,
                            volume_threshold=result.low_volume_threshold))
        history.insert(0, row)
    return updates


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", required=True)
    parser.add_argument("--scheduler", required=True)
    parser.add_argument("--executions", required=True)
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    with open(args.executions, newline="") as fh:
        executions = [(name, datetime.fromisoformat(start.replace("Z", "+00:00")),
                       datetime.fromisoformat(end.replace("Z", "+00:00")), creator)
                      for name, start, end, creator in csv.reader(fh) if start and end]
    client = bigquery.Client(project=args.project)
    table = "bronze.gdelt_ingestion_attempts"
    rows = [dict(r) for r in client.query(f"SELECT * FROM {table} ORDER BY latest_ingested_at, ingestion_id").result()]
    updates = replay(rows, executions, args.scheduler)
    print("Origins", Counter(u["run_origin"] for u in updates))
    print("Decisions", Counter(u["volume_status"] for u in updates))
    print(json.dumps(updates[-8:], indent=1))
    if not args.apply or not updates:
        return
    # Atomic, additive and idempotent. Never rewrite legacy low_volume or article rows.
    sql = f"""
        BEGIN TRANSACTION;
        UPDATE {table} AS a SET
          run_origin = JSON_VALUE(u, '$.run_origin'),
          execution_name = JSON_VALUE(u, '$.execution_name'),
          volume_status = JSON_VALUE(u, '$.volume_status'),
          volume_basis = JSON_VALUE(u, '$.volume_basis'),
          volume_average = CAST(JSON_VALUE(u, '$.volume_average') AS FLOAT64),
          volume_threshold = CAST(JSON_VALUE(u, '$.volume_threshold') AS FLOAT64)
        FROM UNNEST(JSON_QUERY_ARRAY(@updates)) AS u
        WHERE a.ingestion_id = JSON_VALUE(u, '$.ingestion_id') AND a.run_origin IS NULL
          AND a.execution_name IS NULL AND a.volume_basis IS NULL AND a.volume_status IS NULL
          AND a.volume_average IS NULL AND a.volume_threshold IS NULL;
        ASSERT @@row_count = @expected AS 'Attempt ledger changed during migration';
        COMMIT TRANSACTION;"""
    config = bigquery.QueryJobConfig(maximum_bytes_billed=100_000_000, query_parameters=[
        bigquery.ScalarQueryParameter("updates", "STRING", json.dumps(updates)),
        bigquery.ScalarQueryParameter("expected", "INT64", len(updates))])
    job = client.query(sql, job_config=config)
    job.result()
    print("Committed", job.job_id)


if __name__ == "__main__":
    main()
