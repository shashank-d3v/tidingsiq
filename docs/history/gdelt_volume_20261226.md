# GDELT volume investigation and monitoring release • December 26, 2026

All source times are UTC. This audit covers the public GDELT 2.0 GKG
archives consumed by TidingsIQ. It does not measure all global news or
establish whether publishers or GDELT collection caused the seasonal drop.

## Source evidence

The scheduled 00:30 ingestion and a manual 06:25 archive verification run
both downloaded all four files on their first attempt. The latter used the
90-minute lag fallback after manifest validation returned a ValueError.
Neither reported malformed rows. Independently reading all eight ZIPs
and comparing the first tab-delimited field of every line with Bronze,
including repetitions, gave the following results.

| Batch date | UTC file times | Source rows by file | Bronze | Missing / extra |
|---|---|---|---:|---:|
| Dec 25 | 22:15, 22:30, 22:45, 23:00 | 412, 442, 369, 446 | 1,669 | 0 / 0 |
| Dec 26 | 04:00, 04:15, 04:30, 04:45 | 305, 392, 331, 372 | 1,400 | 0 / 0 |

Reproduce using [the read-only helper](../../scripts/audit_gdelt_window.py)
with start values `202612252215` and `202612260400` while the rows remain
in hot storage. BigQuery jobs `d0082d5c-9f04-4044-89d7-9f03b30216e5`
and `bd60cad2-9de5-4428-b165-051b0195726a` verified these counts.
The [GDELT data catalog](https://www.gdeltproject.org/data.html) describes
the public source. File URLs follow
`https://data.gdeltproject.org/gdeltv2/YYYYMMDDHHMMSS.gkg.csv.zip`.
Direct examples are the [first scheduled file](https://data.gdeltproject.org/gdeltv2/20261225221500.gkg.csv.zip)
and [first manual file](https://data.gdeltproject.org/gdeltv2/20261226040000.gkg.csv.zip).

| Source window start | Same slot one week earlier | Observed | Change |
|---|---:|---:|---:|
| 2025-12-24 22:15 | 6,556 | 3,737 | −43.0% |
| 2025-12-25 22:15 | 6,474 | 2,349 | −63.7% |
| 2025-12-26 04:00 | 3,841 | 1,845 | −52.0% |
| 2026-12-24 22:15 | 5,817 | 2,740 | −52.9% |
| 2026-12-25 22:15 | 4,755 | 1,669 | −64.9% |
| 2026-12-26 04:00 | 2,279 | 1,400 | −38.6% |

The 2026 scheduled sample on December 11 was 4,696 rows and on December
23 was 4,018. Source domains fell from 1,019 on December 18 to 461 on
December 25. The largest single-domain decline was 23 rows. The matching
drop across years supports seasonality. There was no evidence of a parser
or loading loss in the two investigated windows. Use `--source-only` for
comparison windows outside the warehouse sample.

## Why the warning fired

The original 50% rule averaged the last five complete live runs across
weekdays, weekends and hours. It flagged 1,669 against 1,797 and then
1,400 against 1,741.3. The second was an operator execution on the same
local day. It artificially advanced the streak to two. The previous Gold
check also recomputed history from mutable article rows, while the metrics
query used a separate attempt ledger.

## Revised policy

- The job reads its own execution creator through the Cloud Run API. Compare
  it to the configured scheduler service account. Direct manual runs and
  backfills cannot contribute to the baseline or streak. Forcing Scheduler
  to run uses its service account and is therefore a scheduled invocation.
  The worker refuses missing creator evidence in a configured runtime.
- Use the five most recent distinct earlier complete scheduled slots with
  matching UTC weekday, start time and file count. The lookup covers 120 days.
  Fallbacks use matching time first, then recent equal-width slots. Fewer
  than five available samples produce an explicit warm-up result. A query
  error stops the scheduled evaluation. Different attempts for one slot
  have one vote. The most recent qualifying attempt wins.
- Keep the 50% threshold. For weekday December 24 and 25 at 22:15 UTC only,
  multiply it by the corresponding audited 2025 holiday-to-previous-week
  ratio, bounded to [0.5, 1]. This applies to complete four-file windows
  with zero malformed rows. No extra adjustment applies on weekends,
  on other dates, in sparse fallback groups or under the strict override.
  A holiday can still fail. These are two versioned reference samples,
  not a general holiday calendar. Review fresh evidence before adding dates.
- For Christmas the Friday peers were 4,755, 4,696, 5,193, 2,992 and 4,961.
  Their mean was 4,519.4. The normal minimum was 2,259.7 and the bounded
  minimum was 1,129.85. The 1,669-row result qualifies as seasonal.
  The next Saturday peers were 2,229, 2,051, 2,090, 2,167 and 1,921.
- Record origin, execution, decision, basis, average and threshold in
  the source-attempt ledger. Keep raw flags and article schema intact.
  In Gold, report latest live completeness separately from the most recent
  evaluated scheduled slot. Only unexpected scheduled lows advance the
  streak. Complete normal or seasonal scheduled windows reset it.
  Manual, partial, backfill and warm-up windows leave the streak unchanged.
  The Gold check, report and publisher use the same capped count.
- Check archive layout, per-file emptiness, parser accounting, malformed
  ratio and accepted-to-landed counts independently of volume. The existing
  incomplete-window alerts and publication gates, freshness, Gold row,
  duplicate, URL and scoring checks remain in place. A third unexpected low
  blocks publication. Emergency immediate failure still uses the unadjusted
  scheduled threshold.

## Rollout evidence

The pipeline and reporting schedules were paused for the migration.
The archive and publisher schedules were left alone. BigQuery snapshot job
`bqjob_r41c3e34c57980480_000001a2b12edb5a_1` preserved
`bronze.volume_attempts_20261226` and `gold.volume_metrics_20261226` for
14 days. The [additive migration](../../scripts/migrations/20261226_gdelt_volume.sql)
ran in job `bqjob_r16288896bf766cdb_000001a2b12fac95_1`.

The [one-time replay](../../scripts/replay_gdelt_volume.py) matched all 90
ledger rows to unique execution intervals. Of these, 88 were scheduled and
two manual. The transaction `b75159a8-6230-47f3-85e1-83b6eeec5aa9` filled
only new fields. Jobs `bf223701-d4ea-4b9f-84fb-d3ffc7f66724` and
`25f83506-3171-4fae-9429-29ae5d48f819` compared full multisets excluding
new columns against the snapshots. Both had zero mismatches, including
all 312 historical Gold metrics rows.

The production metrics SELECT in `aeea1e78-6d25-433a-aa98-c062527ef4e0`
returned manual origin, seasonal scheduled result and zero unexpected lows.
Read-only BigQuery simulations confirmed that a third unexpected low
(`3f5c87be-3e72-4a70-9a1e-b8c13b8d6042`) and an altered landing count
(`cf1276fc-939c-4382-a4e8-69c507682acf`) both raised check failures.
The actual source count passed in `fe0d78fc-4bf8-43b3-b010-3adf135e9984`.

Cloud Build `d460cd21-d752-42c1-9e53-b768c1ad0749` layered the Bronze asset,
Gold metrics SQL and report script over the previously verified reporting image.
Terraform updated the two jobs and added a pipeline-only viewer binding for
the pipeline runtime. No resource was destroyed. The archive image was unchanged.

| Image | SHA-256 |
|---|---|
| New pipeline and report | `5585d242f744a7698d39fa4b045c89f364e76eb1021ac3dca4e250c23d81821e` |
| Previous pipeline | `2c30b9a37ed94baaa72776f8e8aa1485476c6a9097388a5842d744b53ceef15c` |
| Previous report and unchanged archive | `53f0432ecefa07a8fbfe60e076b2cdeb5e5074db04329382ca57ce8ed5dce922` |

## Validation and recovery

Bruin validated nine assets. All 189 local tests passed (92 pipeline,
60 operational scripts, 20 static Python and 17 JavaScript). Terraform
validation passed. No change to the static publisher, archive job, source
cadence, lag or article schema was needed.

The live manual canary `tidingsiq-pipeline-z4z5h` used a non-overlapping
05:00–05:45 UTC source window. The independent preflight counted 358,
332, 459 and 345 IDs. Attempt `20261226T071537Z_e13f2c45` accepted all
1,494 with no malformed rows. A comparison during ingestion saw the
ledger entry before the article merge committed. Repeat the audit after
commit, as job `8b57a50d-95a0-45d8-82e6-4df895959670` did. It matched all
1,494 IDs and multiplicities with zero missing or extra. Bronze held
515,589 rows with zero eligible retention backlog, Silver 391,233 and
Gold 386,634. The manual volume decision was `not_evaluated`. Gold retained
the scheduled `seasonal` result and a streak of zero.

In a rollback, pause the two affected schedules, wait for active writes,
and preserve the current source ledger and metrics before changing images.
Review the prior digests above, job settings and IAM binding. Keep new
nullable columns and original audit rows. Test append compatibility in
isolation before reverting an older SQL asset with a smaller projection.
If classification is disputed, compare the original fields with the
14-day snapshots and the named execution metadata. Correct only verified
metadata discrepancies. Never replace newer ingestions with a snapshot.
Keep the previous published manifest in service until all gates pass.
Resume after a verified pipeline, report and publisher cycle. Monitor
the next automatic invocation separately from direct job executions.

## Final checks

Cloud Run completed all nine assets and 120 quality checks. Report
`tidingsiq-pipeline-report-b86l4` reported 58,742 eligible articles,
`origin=manual`, `scheduled_volume=seasonal`, `bronze_low_volume_streak=0`,
`archive=healthy`, `archive_remaining=0` and `action=healthy`. All four
schedules were confirmed enabled after the migration.

A separate read-only local replay supplied the historical window and
execution name `tidingsiq-pipeline-tm2f7` to the deployed source code.
It retrieved actual creator metadata, history and all four public ZIPs.
With the ledger sink disabled, the materialized result contained 1,669
distinct IDs, zero malformed rows, mean 4,519.4, threshold 1,129.85 and
`seasonal`. A new automatic run and email delivery were not observed.

A follow-up Terraform plan showed no pending changes to the modified jobs,
job access or schedules. Existing frontend and publisher client/revision
metadata drift was left alone. A refresh-only apply synchronized observed
execution metadata, version tags and the pipeline image output. No Terraform
state, credentials, raw creator identities or article payloads belong in Git.

Publisher `tidingsiq-static-publisher-l885h` completed successfully. The
public manifest referenced the 07:15:37 ingestion. BigQuery comparison
`3d6b7f47-5628-43cc-b985-25fe995cebc0` matched all public article IDs,
dates, scores, titles and URLs against eligible Gold rows. Unique IDs,
story counts, file sizes and filename hash prefixes were verified.

| Window | Articles | Stories | SHA-256 prefix |
|---|---:|---:|---|
| 7 days | 4,039 | 2,729 | `e919ec3db67752c3` |
| 30 days | 19,480 | 13,764 | `f3be535aea93089c` |

A fresh browser session rendered 2,729 stories and updated to 13,764
after switching to 30 days, with zero console warnings or errors.
