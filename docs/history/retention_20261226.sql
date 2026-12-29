-- Read-only recovery audit. Run in asia-south1 against the original snapshot
-- while time travel covers the incident. Run in the original project.
-- With after_cleanup FALSE, test the proposed result. With TRUE use all live rows.
DECLARE after_cleanup BOOL DEFAULT TRUE;
DECLARE cutoff TIMESTAMP DEFAULT TIMESTAMP('2026-09-27 00:00:00 UTC');

-- Supply a temporary BigQuery external table definition named archived, PARQUET,
-- with the two committed batch URIs in the incident record.
WITH original AS (
  SELECT TO_JSON_STRING(t) AS v, COUNT(*) AS n
  FROM `bronze.retention_recovery_20261226` t GROUP BY 1
), retained AS (
  SELECT TO_JSON_STRING(t) AS v, COUNT(*) AS n
  FROM `bronze.gdelt_news_raw` AS t
  FOR SYSTEM_TIME AS OF IF(after_cleanup, TIMESTAMP("2026-12-26 06:25:00 UTC"),
                                       TIMESTAMP("2026-12-26 06:18:00 UTC"))
  WHERE after_cleanup OR
    (ingested_at < cutoff AND COALESCE(published_at, ingested_at) < cutoff) IS NOT TRUE
  GROUP BY 1
), exported AS (
  SELECT TO_JSON_STRING(t) AS v, COUNT(*) AS n FROM archived t GROUP BY 1
), reconstructed AS (
  SELECT v, SUM(n) AS n FROM (
    SELECT * FROM retained UNION ALL SELECT * FROM exported
  ) GROUP BY 1
)
SELECT SUM(o.n) AS original_rows, SUM(r.n) AS reconstructed_rows,
       (SELECT SUM(n) FROM retained) AS retained_rows,
       (SELECT SUM(n) FROM exported) AS exported_rows,
       COUNTIF(o.n IS DISTINCT FROM r.n) AS mismatched_row_groups
FROM original o FULL JOIN reconstructed r USING (v);
