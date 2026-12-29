-- Read-only audit in the original project, asia-south1.
-- Supply the two committed Parquet URIs from review_20261229.md as an external
-- table named archived. Snapshot expiration and time travel limit later replay.
-- The first SELECT compares the two snapshots. The second pins the live table
-- to the end of cleanup, before the manual canary.
WITH original AS (
  SELECT TO_JSON_STRING(t) v, COUNT(*) n
  FROM bronze.retention_recovery_20261226 t
  WHERE DATE(ingested_at) IN ('2026-09-28','2026-09-29')
  GROUP BY 1
), archived_rows AS (
  SELECT TO_JSON_STRING(t) v, COUNT(*) n FROM archived t GROUP BY 1
), candidates AS (
  SELECT TO_JSON_STRING(t) v, COUNT(*) n FROM bronze.review_recovery_20261229 t
  WHERE ingested_at < TIMESTAMP('2026-09-30')
    AND COALESCE(published_at,ingested_at) < TIMESTAMP('2026-09-30')
  GROUP BY 1
)
SELECT SUM(o.n) prior_rows, SUM(a.n) archived_count, SUM(c.n) pending_rows,
       COUNTIF(o.n IS DISTINCT FROM a.n OR
               (c.n IS NOT NULL AND c.n IS DISTINCT FROM a.n)) mismatched_groups
FROM original o FULL JOIN archived_rows a USING(v) FULL JOIN candidates c USING(v);

-- The two Parquet batches include 40,000 rows already pruned before this release.
-- Restrict reconstruction to original values present in the newer snapshot.
WITH original AS (
  SELECT TO_JSON_STRING(t) v, COUNT(*) n FROM bronze.review_recovery_20261229 t GROUP BY 1
), retained AS (
  SELECT TO_JSON_STRING(t) v, COUNT(*) n FROM bronze.gdelt_news_raw AS t
  FOR SYSTEM_TIME AS OF TIMESTAMP('2026-12-29 02:25:20 UTC') GROUP BY 1
), archived_rows AS (
  SELECT TO_JSON_STRING(t) v, COUNT(*) n FROM archived t GROUP BY 1
), recovered AS (
  SELECT v, SUM(n) n FROM (
    SELECT * FROM retained UNION ALL
    SELECT a.* FROM archived_rows a JOIN original USING(v)
  ) GROUP BY 1
)
SELECT SUM(o.n) original_count, SUM(r.n) recovered_count,
       (SELECT SUM(n) FROM retained) retained_count,
       COUNTIF(o.n IS DISTINCT FROM r.n) mismatched_groups
FROM original o FULL JOIN recovered r USING(v);
