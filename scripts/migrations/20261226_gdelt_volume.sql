-- Additive. Preserve existing raw flags, Parquet schema and audit history.
ALTER TABLE `__PROJECT_ID__.bronze.gdelt_ingestion_attempts`
ADD COLUMN IF NOT EXISTS run_origin STRING,
ADD COLUMN IF NOT EXISTS execution_name STRING,
ADD COLUMN IF NOT EXISTS volume_status STRING,
ADD COLUMN IF NOT EXISTS volume_basis STRING,
ADD COLUMN IF NOT EXISTS volume_average FLOAT64,
ADD COLUMN IF NOT EXISTS volume_threshold FLOAT64;

ALTER TABLE `__PROJECT_ID__.gold.pipeline_run_metrics`
ADD COLUMN IF NOT EXISTS latest_bronze_run_origin STRING,
ADD COLUMN IF NOT EXISTS scheduled_volume_status STRING,
ADD COLUMN IF NOT EXISTS scheduled_volume_basis STRING,
ADD COLUMN IF NOT EXISTS scheduled_volume_threshold FLOAT64,
ADD COLUMN IF NOT EXISTS scheduled_volume_rows INT64;
