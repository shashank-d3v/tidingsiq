/* @bruin
name: gold.pipeline_run_metrics
type: bq.sql
connection: bigquery-default

depends:
  - bronze.gdelt_news_raw
  - silver.gdelt_news_refined
  - gold.positive_news_feed

materialization:
  type: table
  strategy: append
  partition_by: date(audit_run_at)

custom_checks:
  - name: gold_row_count_has_no_severe_recent_drop
    description: The latest Gold row count should not drop sharply versus recent history.
    query: |
      with ordered as (
        select
          gold_row_count,
          row_number() over (order by audit_run_at desc) as run_rank
        from gold.pipeline_run_metrics
      ),
      latest as (
        select gold_row_count
        from ordered
        where run_rank = 1
      ),
      history as (
        select avg(gold_row_count) as avg_gold_row_count
        from ordered
        where run_rank between 2 and 8
      )
      select if(
        (select avg_gold_row_count from history) is null,
        0,
        if(
          (select gold_row_count from latest) >= 0.7 * (select avg_gold_row_count from history),
          0,
          1
        )
      )
  - name: silver_duplicate_ratio_is_stable
    description: Duplicate-rate swings should stay within a reasonable recent band.
    query: |
      with ordered as (
        select
          safe_divide(silver_duplicate_row_count, silver_row_count) as duplicate_ratio,
          row_number() over (order by audit_run_at desc) as run_rank
        from gold.pipeline_run_metrics
      ),
      latest as (
        select duplicate_ratio
        from ordered
        where run_rank = 1
      ),
      history as (
        select avg(duplicate_ratio) as avg_duplicate_ratio
        from ordered
        where run_rank between 2 and 8
      )
      select if(
        (select avg_duplicate_ratio from history) is null,
        0,
        if(
          abs((select duplicate_ratio from latest) - (select avg_duplicate_ratio from history)) <= 0.1,
          0,
          1
        )
      )
  - name: complete_bronze_ingestion_low_volume_streak_is_below_limit
    description: Fail on the third consecutive unexpected low scheduled window using the same metric as publication.
    query: |
      select if(consecutive_complete_low_volume_run_count >= 3, 1, 0)
      from gold.pipeline_run_metrics
      order by audit_run_at desc
      limit 1
  - name: latest_complete_source_count_matches_bronze
    description: A complete live download must land every accepted record before publication.
    query: |
      with latest as (
        select ingestion_id, accepted_row_count, is_complete
        from bronze.gdelt_ingestion_attempts
        where not is_backfill
        order by latest_ingested_at desc, ingestion_id desc
        limit 1
      )
      select count(*) from latest
      where is_complete and accepted_row_count != (
        select count(*) from bronze.gdelt_news_raw
        where ingestion_id = (select ingestion_id from latest)
      )
  - name: latest_bronze_ingestion_malformed_ratio_is_low
    description: The latest Bronze ingestion malformed-row ratio should remain low.
    query: |
      with latest_ingestion as (
        select
          ingestion_id
        from bronze.gdelt_news_raw
        group by ingestion_id
        order by max(ingested_at) desc, ingestion_id desc
        limit 1
      ),
      latest_ratio as (
        select
          coalesce(
            max(bronze_run_malformed_ratio),
            0.0
          ) as malformed_ratio
        from bronze.gdelt_news_raw
        where ingestion_id = (select ingestion_id from latest_ingestion)
      )
      select if(
        (select malformed_ratio from latest_ratio) <= 0.02,
        0,
        1
      )
  - name: latest_gold_timestamp_in_metrics_is_recent
    description: The latest metrics snapshot should reflect fresh Gold data.
    query: |
      with ordered as (
        select
          gold_row_count,
          latest_gold_ingested_at,
          row_number() over (order by audit_run_at desc) as run_rank
        from gold.pipeline_run_metrics
      )
      select if(
        max(if(run_rank = 1, gold_row_count, null)) = 0,
        0,
        if(
          max(if(run_rank = 1, latest_gold_ingested_at, null)) >= timestamp_sub(current_timestamp(), interval 48 hour),
          0,
          1
        )
      )
      from ordered

columns:
  - name: audit_run_at
    type: timestamp
    checks:
      - name: not_null
  - name: bronze_row_count
    type: integer
    checks:
      - name: not_null
  - name: silver_row_count
    type: integer
    checks:
      - name: not_null
  - name: silver_canonical_row_count
    type: integer
    checks:
      - name: not_null
  - name: silver_duplicate_row_count
    type: integer
    checks:
      - name: not_null
  - name: latest_bronze_ingestion_accepted_row_count
    type: integer
  - name: latest_bronze_ingestion_malformed_ratio
    type: float
  - name: gold_row_count
    type: integer
    checks:
      - name: not_null
  - name: gold_min_happy_factor
    type: float
  - name: gold_avg_happy_factor
    type: float
  - name: gold_max_happy_factor
    type: float
  - name: latest_gold_ingested_at
    type: timestamp
  - name: latest_gold_published_at
    type: timestamp
  - name: latest_bronze_source_window_start
    type: timestamp
  - name: latest_bronze_source_window_end
    type: timestamp
  - name: latest_bronze_ingestion_expected_file_count
    type: integer
  - name: latest_bronze_ingestion_downloaded_file_count
    type: integer
  - name: latest_bronze_ingestion_missing_file_count
    type: integer
  - name: latest_bronze_ingestion_is_complete
    type: boolean
  - name: latest_bronze_ingestion_low_volume
    type: boolean
  - name: consecutive_complete_low_volume_run_count
    type: integer
  - name: latest_bronze_run_origin
    type: string
  - name: scheduled_volume_status
    type: string
  - name: scheduled_volume_basis
    type: string
  - name: scheduled_volume_threshold
    type: float
  - name: scheduled_volume_rows
    type: integer
@bruin */

with bronze_metrics as (
  select
    count(*) as bronze_row_count
  from bronze.gdelt_news_raw
),

landed_bronze_ingestion_rollup as (
  select
    ingestion_id,
    max(ingested_at) as latest_ingested_at,
    min(source_window_start) as source_window_start,
    max(source_window_end) as source_window_end,
    coalesce(
      max(bronze_run_accepted_row_count),
      count(*)
    ) as accepted_row_count,
    coalesce(
      max(bronze_run_malformed_ratio),
      0.0
    ) as malformed_ratio,
    coalesce(
      max(bronze_run_expected_file_count),
      4
    ) as expected_file_count,
    max(bronze_run_downloaded_file_count) as downloaded_file_count,
    coalesce(
      max(bronze_run_missing_file_count),
      greatest(4 - max(bronze_run_downloaded_file_count), 0)
    ) as missing_file_count,
    coalesce(
      logical_or(bronze_run_is_complete),
      max(bronze_run_downloaded_file_count) >= 4
    ) as is_complete,
    coalesce(logical_or(bronze_run_is_backfill), false) as is_backfill,
    logical_or(bronze_run_low_volume) as low_volume
  from bronze.gdelt_news_raw
  group by ingestion_id
),

bronze_ingestion_rollup as (
  -- Attempt records survive empty windows and later article replacements.
  select
    ingestion_id, latest_ingested_at, source_window_start, source_window_end,
    accepted_row_count, malformed_ratio, expected_file_count,
    downloaded_file_count, missing_file_count, is_complete, is_backfill, low_volume
  from bronze.gdelt_ingestion_attempts
  union all
  -- Preserve pre-ledger history without counting recorded attempts twice.
  select landed.*
  from landed_bronze_ingestion_rollup landed
  where not exists (
    select 1 from bronze.gdelt_ingestion_attempts attempt
    where attempt.ingestion_id = landed.ingestion_id
  )
),

latest_bronze_ingestion as (
  select ingestion_id
  from bronze_ingestion_rollup
  where not is_backfill
  order by latest_ingested_at desc, ingestion_id desc
  limit 1
),

latest_bronze_ingestion_metrics as (
  select
    ingestion_id,
    accepted_row_count as latest_bronze_ingestion_accepted_row_count,
    malformed_ratio as latest_bronze_ingestion_malformed_ratio,
    source_window_start as latest_bronze_source_window_start,
    source_window_end as latest_bronze_source_window_end,
    expected_file_count as latest_bronze_ingestion_expected_file_count,
    downloaded_file_count as latest_bronze_ingestion_downloaded_file_count,
    missing_file_count as latest_bronze_ingestion_missing_file_count,
    is_complete as latest_bronze_ingestion_is_complete,
    low_volume as latest_bronze_ingestion_low_volume
  from bronze_ingestion_rollup
  where ingestion_id = (select ingestion_id from latest_bronze_ingestion)
),

scheduled_windows as (
  select *,
    row_number() over (partition by source_window_start, source_window_end
                       order by latest_ingested_at desc, ingestion_id desc) as attempt_rank
  from bronze.gdelt_ingestion_attempts
  where run_origin = 'scheduled' and is_complete and not is_backfill
    and downloaded_file_count = expected_file_count
    and volume_status in ('normal', 'low', 'seasonal')
),

qualified_live_volume_runs as (
  select
    volume_status, volume_basis, volume_threshold, accepted_row_count,
    volume_status = 'low' as low_volume,
    row_number() over (order by source_window_start desc, ingestion_id desc) as run_rank
  from scheduled_windows
  where attempt_rank = 1
),

low_volume_streak as (
  select
    case
      when not coalesce(logical_or(run_rank = 1 and low_volume), false) then 0
      when countif(run_rank <= 2) < 2
        or not coalesce(logical_or(run_rank = 2 and low_volume), false) then 1
      when countif(run_rank <= 3) < 3
        or not coalesce(logical_or(run_rank = 3 and low_volume), false) then 2
      else 3
    end as consecutive_complete_low_volume_run_count
  from qualified_live_volume_runs
  where run_rank <= 3
),

silver_metrics as (
  select
    count(*) as silver_row_count,
    countif(is_duplicate = false) as silver_canonical_row_count,
    countif(is_duplicate = true) as silver_duplicate_row_count
  from silver.gdelt_news_refined
),

gold_metrics as (
  select
    count(*) as gold_row_count,
    min(happy_factor) as gold_min_happy_factor,
    round(avg(happy_factor), 2) as gold_avg_happy_factor,
    max(happy_factor) as gold_max_happy_factor,
    max(ingested_at) as latest_gold_ingested_at,
    max(published_at) as latest_gold_published_at
  from gold.positive_news_feed
)

select
  current_timestamp() as audit_run_at,
  bronze_metrics.bronze_row_count,
  silver_metrics.silver_row_count,
  silver_metrics.silver_canonical_row_count,
  silver_metrics.silver_duplicate_row_count,
  latest_bronze_ingestion_metrics.latest_bronze_ingestion_accepted_row_count,
  latest_bronze_ingestion_metrics.latest_bronze_ingestion_malformed_ratio,
  gold_metrics.gold_row_count,
  gold_metrics.gold_min_happy_factor,
  gold_metrics.gold_avg_happy_factor,
  gold_metrics.gold_max_happy_factor,
  gold_metrics.latest_gold_ingested_at,
  gold_metrics.latest_gold_published_at,
  latest_bronze_ingestion_metrics.latest_bronze_source_window_start,
  latest_bronze_ingestion_metrics.latest_bronze_source_window_end,
  latest_bronze_ingestion_metrics.latest_bronze_ingestion_expected_file_count,
  latest_bronze_ingestion_metrics.latest_bronze_ingestion_downloaded_file_count,
  latest_bronze_ingestion_metrics.latest_bronze_ingestion_missing_file_count,
  latest_bronze_ingestion_metrics.latest_bronze_ingestion_is_complete,
  latest_bronze_ingestion_metrics.latest_bronze_ingestion_low_volume,
  low_volume_streak.consecutive_complete_low_volume_run_count,
  attempt.run_origin as latest_bronze_run_origin,
  scheduled.volume_status as scheduled_volume_status,
  scheduled.volume_basis as scheduled_volume_basis,
  scheduled.volume_threshold as scheduled_volume_threshold,
  scheduled.accepted_row_count as scheduled_volume_rows
from bronze_metrics
cross join silver_metrics
left join latest_bronze_ingestion_metrics on true
left join bronze.gdelt_ingestion_attempts attempt
  on attempt.ingestion_id = latest_bronze_ingestion_metrics.ingestion_id
left join qualified_live_volume_runs scheduled on scheduled.run_rank = 1
cross join low_volume_streak
cross join gold_metrics
