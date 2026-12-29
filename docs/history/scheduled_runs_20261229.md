# Scheduled run audit • December 29, 2026

**Result at 03:22 UTC.** Zero rows were due for export or deletion. The
December 26 recovery snapshot reconciled exactly. All six later attempts
landed every expected source ID with the correct multiplicity. The latest
scheduled ingestion was normal and the unexpected low-volume streak was zero.

This read-only check used the deployed TidingsIQ jobs in `asia-south1` and
local revision `464c11d`. Times below are UTC. No job was triggered, no data
was changed and no alert was suppressed.

## Scheduled executions and recovery

All four schedules were enabled. The following execution suffixes come from
Cloud Run execution records matched to Scheduler times and service accounts.
Each listed execution completed successfully. The pipeline ran all nine assets
and passed all 120 quality checks on each of the three days.

| December | Pipeline 00:30 | Report 00:50 | Publisher 01:00 | Reported archive rows pending |
|---|---|---|---|---:|
| 27 | wnh59 | twr7z | cbfn2 | 0 |
| 28 | 6w2jg | qktcb | b8bbw | 0 |
| 29 | rss4s | 52bnq | bmcpp | 89,649 |

On December 28 archive job `r4pfp` at 09:45 exported 4,796 rows and removed
20,000 verified rows, leaving 109,649. Job `clx9r` at 21:45 had nothing new
to export and removed another 20,000, leaving 89,649. Transaction IDs were
`9c3f4986-1835-4aac-933e-1e5d96d218e0` and
`ff7ce64c-6e1d-4b56-80cd-99f60cc81a35`. The scheduled report correctly
returned `archive_backlog`. A successful job alone does not establish an empty queue.

The next UTC cutoff added 9,331 eligible rows. The
[documented recovery](review_20261229.md#release) cleared 98,980 in five
bounded executions. The repeat check `ssr5h` reported zero. Manual pipeline
`5r7mb`, report `2nq9l` and publisher `n8bfl` followed, with action `healthy`.
The scheduled pipeline and archive used image prefixes `5585d242f744` and
`53f0432ecefa`. The recovery and manual pipeline used `41d8939501d4`.
The first automatic executions on that build were still pending at audit time.
The next archive was due December 29 at 09:45 and the next pipeline December 30
at 00:30.

## Archive integrity

The health object generation `1798511116455677` reported healthy at 02:25:16
with zero remaining. There was no archive lock. The checkpoint generation
`1798510904034259` matched committed manifest
`bbb42b1c1ae0476f9e18c9f20f3c801e`. Its November 14 exclusive boundary matched
the 45-day export horizon. The 90-day deletion boundary was September 30
exclusive for both ingestion and effective publication. The oldest retained
ingestion was September 30 at 00:30:22.

| Independent BigQuery check | Result | Job ID |
|---|---|---|
| Live warehouse backlog | 0 export, 0 prune | `a3aba761-7954-40f4-9f6b-9cfc810cd514` |
| Original snapshot versus retained plus pruned | 373,715 + 184,647 = 558,362, zero differing groups | `49908992-c1ce-41d8-b10b-74313a3c1f0e` |
| August 26 through November 13 snapshot versus all 49 committed Parquet batches | 380,912 on each side, zero differing groups | `d4f577e0-6e48-4ae5-94cb-226a7905165d` |
| Six newer attempts by ingestion ID | 13,381 accepted and landed, 387,096 total hot rows | `176da707-4eca-446a-9625-a67f12c89331` |
| Next three ingestion dates, September 30 to October 2 | 5,635, 4,990 and 4,971 rows, each below the 20,000 cap | `4672ab61-af01-4a76-a89a-7ccaf2346247` |

The two full-row checks compared serialized values and duplicate counts in
both directions. Of the archived rows, 196,265 also remain hot. Counting
only pruned rows in the reconstruction avoids double counting that overlap.
The results cover the snapshot and subsequent windows audited here.

To reproduce the [read-only SQL](scheduled_runs_20261229.sql), read the pinned
manifest under `automated/manifests/<ID>.json` and use
[committed_uris](../../scripts/archive_bronze_incremental.py) from August 26
00:00 to the November 14 checkpoint. Supply those 49 URIs as the query-scoped
Parquet table `archived`. Run statements separately. The original
`bronze.retention_recovery_20261226` snapshot expires January 9, 2027 at
06:17:22. Historical Bronze and Gold reads require BigQuery time travel.
Do not use today's checkpoint or uncommitted bucket paths to reconstruct this audit.

## GDELT and monitoring

The [source audit](../../scripts/audit_gdelt_window.py) independently read
four GKG ZIPs per window and compared physical source IDs and multiplicities
with Bronze. Across 28 files and 15,050 records there were zero missing and
zero extra. The December 25 window was already in the snapshot. The other
six explain the full increase since recovery. All seven attempts downloaded
four of four files and recorded zero malformed ratio.

| Window start UTC | Origin | Source and Bronze | Threshold | Decision | BigQuery job |
|---|---|---:|---:|---|---|
| Dec 25 22:15 | Scheduled | 1,669 | 1,129.85 | Seasonal | `d085392e-91cd-46e1-b9ce-02e761818907` |
| Dec 26 04:00 | Manual | 1,400 | — | Excluded | `033ae61e-ca67-484f-a93c-109aaa7683a1` |
| Dec 26 05:00 | Manual | 1,494 | — | Excluded | `856adcf3-4640-49a6-a6fa-a5ef27fdb475` |
| Dec 26 22:15 | Scheduled | 1,909 | 1,045.80 | Normal | `171a1cc2-9525-4274-befe-0e7c7d2b6113` |
| Dec 27 22:15 | Scheduled | 1,802 | 1,088.30 | Normal | `31a4fd63-4142-47f4-8bbf-6633fdcde2fd` |
| Dec 28 22:15 | Scheduled | 3,579 | 2,506.00 | Normal | `413f8c54-e243-4018-a279-41ec56d19183` |
| Dec 29 00:00 | Manual | 3,197 | — | Excluded | `4b581def-1ea3-41e9-8833-21175bf16fdd` |

An independent calculation from 95 ledger entries in
`25e87746-52c7-4de0-a250-6456e80ed9ce` reproduced all five scheduled
decisions for December 24–28 source starts. The calculation used five distinct
prior complete scheduled weekday/time matches within 120 days and the
[bounded holiday policy](gdelt_volume_20261226.md#revised-policy).
December 24 was normal. December 25 was below the ordinary 2,259.70 threshold
and above the seasonal floor. The latest peers were 4,526, 5,414, 4,727,
5,185 and 5,208, averaging 5,012. All three manual attempts were
`not_evaluated` with no threshold. Gold metrics job
`632d1f6d-e403-47c5-8b90-5b38e7525c09` retained the 3,579-row scheduled
decision and zero streak after the 3,197-row manual attempt.

All eight Cloud Monitoring policies were enabled with a notification channel,
including incomplete-source, pipeline-failure and archive policies. The daily
summary mailbox thread confirmed delivery at 00:50:31 and 02:28:53.
The December 28 backlog notification uses a 24-hour window and can lag the
current queue. Its resolution was not confirmed. No failure was injected.
The 62 operational and 94 pipeline regression tests passed locally.

## Warehouse to dashboard

| Edition | Bronze | Silver | Duplicates | Canonical and Gold | Eligible |
|---|---:|---:|---:|---:|---:|
| Scheduled | 482,879 | 378,264 | 4,481 | 373,783 | 56,181 |
| After recovery and manual ingestion | 387,096 | 381,461 | 4,511 | 376,950 | 56,578 |

Live query `8b41cf85-0606-4785-99cb-d5771f720119` confirmed the latest
Silver and Gold totals with zero eligible rows missing titles, URLs or valid
scores. The scheduled metrics timestamp 00:32:06 fell within the 00:30:07
to 00:32:34 pipeline execution. The current manifest referenced the later
02:26:04 ingestion.

Compared the publisher's scheduled filenames against Gold as of 01:00:30
in job `fcc4d7c9-75e2-4e16-9ac4-bf5387e8001b` and the current manifest
against live Gold in `1594c16e-b30e-4099-8f1f-e403087a1272`. Both used
the [publisher's eligibility and date filters](../../scripts/publish_static_feed.py).
All 11 exported fields matched for every article ID. No duplicate, missing
or extra IDs were found. Compressed and plain lengths, distinct story counts
and SHA-256 filename prefixes matched the publication records.

| Edition | Days | Articles | Stories | SHA-256 prefix |
|---|---:|---:|---:|---|
| Scheduled | 7 | 3,530 | 2,493 | `c12b41a004d68d6b` |
| Scheduled | 30 | 19,241 | 13,512 | `5bc5da4d956c78ec` |
| Current | 7 | 3,930 | 2,767 | `94262597339238b0` |
| Current | 30 | 19,641 | 13,786 | `34373f252b3669b0` |

The dashboard and manifest returned HTTP 200. The browser displayed December 29
with 2,767 stories, then 13,786 after selecting 30 days. No console warnings
or errors appeared. The public `/healthz` returned HTTP 404, consistent with
the [earlier edge observation](../engagement_rollout_20261002.md#legacy-client).
The [runbook](../operations_runbook.md) now uses the actual public routes.
All five saved SQL statements passed individual BigQuery dry runs.
