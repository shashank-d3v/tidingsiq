-- December 29, 2026 read-only checks, asia-south1. Run separately.
-- See scheduled_runs_20261229.md for job IDs, cutoff rationale and replay limits.
-- Provide "archived" as a query-scoped PARQUET external table over the 49
-- committed URIs from the pinned manifest. No broad bucket wildcard.
-- For a later reproduction pin live Bronze to 2026-12-29 03:22:00 UTC
-- with FOR SYSTEM_TIME AS OF after its alias while time travel permits.

-- Check the worker's two exclusive UTC horizons against the live table.
WITH bounds AS (
 SELECT TIMESTAMP('2026-11-14') AS checkpoint,
        TIMESTAMP_SUB(TIMESTAMP('2026-12-29'), INTERVAL 45 DAY) AS export_limit,
        LEAST(TIMESTAMP('2026-11-14'),
              TIMESTAMP_SUB(TIMESTAMP('2026-12-29'), INTERVAL 90 DAY)) AS prune_limit
)
SELECT COUNT(*) hot, MIN(ingested_at) oldest, MAX(ingested_at) newest,
 COUNTIF(ingested_at < prune_limit
     AND COALESCE(published_at, ingested_at) < prune_limit) prune_pending,
 COUNTIF(ingested_at >= checkpoint
     AND ingested_at < export_limit) export_pending,
 COUNTIF(ingested_at < export_limit) overlap,
 COUNTIF(ingested_at >= TIMESTAMP('2026-12-26 06:17:22 UTC')) new_rows
FROM bronze.gdelt_news_raw CROSS JOIN bounds;

-- Combine the retained portion of the original population and pruned rows only.
WITH baseline AS (
 SELECT TO_JSON_STRING(t) v, COUNT(*) n
 FROM bronze.retention_recovery_20261226 AS t GROUP BY 1
), hot AS (
 SELECT TO_JSON_STRING(t) v, COUNT(*) n
 FROM bronze.gdelt_news_raw AS t WHERE ingested_at < TIMESTAMP('2026-12-26 06:17:22 UTC') GROUP BY 1
), cold AS (
 SELECT TO_JSON_STRING(t) v, COUNT(*) n,
        ingested_at < TIMESTAMP('2026-09-30') AND COALESCE(published_at,ingested_at) < TIMESTAMP('2026-09-30') pruned
 FROM archived AS t GROUP BY 1,3
), reconciled AS (
 SELECT v,SUM(n) n FROM (SELECT * FROM hot UNION ALL SELECT v,n FROM cold WHERE pruned) GROUP BY 1
)
SELECT SUM(b.n) original_rows,SUM(r.n) recovered_rows,
 (SELECT SUM(n) FROM hot) retained_rows,(SELECT SUM(n) FROM cold WHERE pruned) pruned_rows,
 (SELECT SUM(n) FROM cold) archive_rows,
 COUNTIF(b.n IS DISTINCT FROM r.n) mismatched_groups
FROM baseline b FULL OUTER JOIN reconciled r USING(v);

-- Verify the full export interval, including rows also retained in Bronze.
WITH expected AS (
 SELECT TO_JSON_STRING(t) v, COUNT(*) n FROM bronze.retention_recovery_20261226 t
 WHERE ingested_at >= TIMESTAMP('2026-08-26') AND ingested_at < TIMESTAMP('2026-11-14') GROUP BY 1
), actual AS (
 SELECT TO_JSON_STRING(t) v, COUNT(*) n FROM archived t GROUP BY 1
)
SELECT SUM(e.n) expected_rows, SUM(a.n) archived_rows,
 COUNTIF(e.n IS DISTINCT FROM a.n) mismatched_groups FROM expected e FULL OUTER JOIN actual a USING(v);

-- Compare the post-snapshot ingest counts against the attempt ledger.
SELECT ingestion_id, COUNT(*) n FROM bronze.gdelt_news_raw
WHERE ingested_at >= TIMESTAMP('2026-12-26 06:17:22 UTC') GROUP BY 1;

-- Current Silver and Gold validation. Later reads reflect later editions.
SELECT
 (SELECT COUNT(*) FROM `silver.gdelt_news_refined`) AS silver_rows,
 (SELECT COUNTIF(is_duplicate = FALSE) FROM `silver.gdelt_news_refined`) AS canonical_rows,
 COUNT(*) AS gold_rows,COUNTIF(is_positive_feed_eligible) AS eligible_rows,
 COUNTIF(is_positive_feed_eligible AND (NULLIF(TRIM(title),'') IS NULL OR NULLIF(TRIM(url),'') IS NULL OR happy_factor IS NULL OR happy_factor NOT BETWEEN 65 AND 100)) AS invalid_rows
 FROM `gold.positive_news_feed`;
