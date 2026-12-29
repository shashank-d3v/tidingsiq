locals {
  report_archive_health     = var.enable_pipeline_reporting && var.enable_bronze_archive_automation && var.bronze_archive_delete_after_export && !var.bronze_archive_dry_run
  enable_notification_email = trimspace(var.notification_email_recipient) != ""
}

resource "google_service_account" "reporting" {
  count = var.enable_pipeline_reporting ? 1 : 0

  project      = var.project_id
  account_id   = "tidingsiq-reporting-${var.environment}"
  display_name = "TidingsIQ Reporting ${upper(var.environment)}"
  description  = "Runs the daily TidingsIQ warehouse summary reporting job."
}

resource "google_project_iam_member" "reporting_job_user" {
  count = var.enable_pipeline_reporting ? 1 : 0

  project = var.project_id
  role    = "roles/bigquery.jobUser"
  member  = "serviceAccount:${google_service_account.reporting[0].email}"
}

resource "google_bigquery_dataset_iam_member" "reporting_gold_viewer" {
  count = var.enable_pipeline_reporting ? 1 : 0

  dataset_id = google_bigquery_dataset.datasets["gold"].dataset_id
  role       = "roles/bigquery.dataViewer"
  member     = "serviceAccount:${google_service_account.reporting[0].email}"
}

resource "google_storage_bucket_iam_member" "reporting_archive_health" {
  count  = local.report_archive_health ? 1 : 0
  bucket = google_storage_bucket.bronze_archive.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.reporting[0].email}"

  condition {
    title      = "read_archive_health_only"
    expression = "resource.name == 'projects/_/buckets/${google_storage_bucket.bronze_archive.name}/objects/automated/health.json'"
  }
}

resource "google_cloud_run_v2_job" "reporting" {
  count = var.enable_pipeline_reporting ? 1 : 0

  project             = var.project_id
  location            = local.automation_region
  name                = var.reporting_job_name
  deletion_protection = false
  labels              = local.common_labels

  template {
    task_count  = 1
    parallelism = 1

    template {
      service_account = google_service_account.reporting[0].email
      max_retries     = 1
      timeout         = "600s"

      containers {
        image   = trimspace(var.reporting_container_image) != "" ? trimspace(var.reporting_container_image) : local.pipeline_container_image
        command = ["python3"]
        args    = ["scripts/daily_pipeline_report.py"]

        dynamic "env" {
          for_each = local.report_archive_health ? [1] : []
          content {
            name  = "TIDINGSIQ_ARCHIVE_PREFIX"
            value = "gs://${google_storage_bucket.bronze_archive.name}/automated"
          }
        }

        env {
          name  = "TIDINGSIQ_GCP_PROJECT"
          value = var.project_id
        }

        env {
          name  = "BRUIN_PROJECT_ID"
          value = var.project_id
        }

        env {
          name  = "GOOGLE_CLOUD_PROJECT"
          value = var.project_id
        }

        env {
          name  = "TIDINGSIQ_GOLD_FEED_TABLE"
          value = "${var.project_id}.gold.positive_news_feed"
        }

        env {
          name  = "TIDINGSIQ_GOLD_METRICS_TABLE"
          value = "${var.project_id}.gold.pipeline_run_metrics"
        }

        resources {
          limits = {
            cpu    = "1"
            memory = "512Mi"
          }
        }
      }
    }
  }

  depends_on = [
    google_artifact_registry_repository_iam_member.cloud_run_service_agent_reader,
    google_storage_bucket_iam_member.reporting_archive_health,
  ]
}

resource "google_service_account" "reporting_scheduler" {
  count = var.enable_pipeline_reporting ? 1 : 0

  project      = var.project_id
  account_id   = "tidingsiq-report-sched-${var.environment}"
  display_name = "TidingsIQ Reporting Scheduler ${upper(var.environment)}"
  description  = "Invokes the TidingsIQ daily reporting Cloud Run Job."
}

resource "google_cloud_run_v2_job_iam_member" "reporting_scheduler_invoker" {
  count = var.enable_pipeline_reporting ? 1 : 0

  project  = var.project_id
  location = google_cloud_run_v2_job.reporting[0].location
  name     = google_cloud_run_v2_job.reporting[0].name
  role     = "roles/run.invoker"
  member   = "serviceAccount:${google_service_account.reporting_scheduler[0].email}"
}

resource "google_cloud_scheduler_job" "reporting" {
  count = var.enable_pipeline_reporting ? 1 : 0

  project          = var.project_id
  region           = local.automation_region
  name             = var.reporting_scheduler_name
  description      = "Post-run summary execution for the TidingsIQ warehouse."
  schedule         = var.reporting_schedule
  time_zone        = var.reporting_schedule_time_zone
  paused           = var.reporting_schedule_paused
  attempt_deadline = "600s"

  retry_config {
    retry_count = 1
  }

  http_target {
    http_method = "POST"
    uri         = "https://run.googleapis.com/v2/projects/${var.project_id}/locations/${local.automation_region}/jobs/${var.reporting_job_name}:run"
    body        = base64encode("{}")

    headers = {
      "Content-Type" = "application/json"
    }

    oauth_token {
      service_account_email = google_service_account.reporting_scheduler[0].email
      scope                 = "https://www.googleapis.com/auth/cloud-platform"
    }
  }

  depends_on = [
    google_cloud_run_v2_job_iam_member.reporting_scheduler_invoker,
  ]
}

resource "google_monitoring_notification_channel" "pipeline_email" {
  count = local.enable_notification_email && (
    var.enable_pipeline_reporting
    || var.enable_bronze_archive_automation
  ) ? 1 : 0

  project      = var.project_id
  display_name = "TidingsIQ Pipeline Email"
  type         = "email"

  labels = {
    email_address = trimspace(var.notification_email_recipient)
  }

  user_labels = local.common_labels
}

resource "google_monitoring_alert_policy" "pipeline_failure" {
  count = var.enable_pipeline_reporting && local.enable_notification_email ? 1 : 0

  project               = var.project_id
  display_name          = "TidingsIQ Pipeline Failure"
  combiner              = "OR"
  enabled               = true
  notification_channels = [google_monitoring_notification_channel.pipeline_email[0].name]

  conditions {
    display_name = "Matched pipeline failure logs"

    condition_matched_log {
      filter = <<-EOT
resource.type="cloud_run_job"
resource.labels.job_name="${var.pipeline_job_name}"
(
  severity>=ERROR
  OR textPayload:"bruin run completed with failures"
  OR textPayload=~"^FAIL\\s"
)
EOT
    }
  }

  alert_strategy {
    auto_close = "1800s"

    notification_rate_limit {
      period = "300s"
    }
  }

  documentation {
    mime_type = "text/markdown"
    content   = "Matched a Cloud Run Job pipeline failure log for `${var.pipeline_job_name}` in `${local.automation_region}`."
  }
}

resource "google_logging_metric" "gdelt_incomplete_source_windows" {
  count = var.enable_pipeline_automation ? 1 : 0

  project     = var.project_id
  name        = "gdelt_incomplete_source_windows"
  description = "Count of partial or empty live GDELT ingestion windows accepted by the pipeline."
  filter      = <<-EOT
resource.type="cloud_run_job"
resource.labels.job_name="${var.pipeline_job_name}"
textPayload:"GDELT_INGESTION_SUMMARY"
textPayload:"mode=live"
(
  textPayload:"completeness=partial"
  OR textPayload:"completeness=empty"
)
EOT
}

resource "google_monitoring_alert_policy" "gdelt_incomplete_source_window" {
  count = var.enable_pipeline_automation && var.enable_pipeline_reporting && local.enable_notification_email ? 1 : 0

  project               = var.project_id
  display_name          = "TidingsIQ GDELT Incomplete Source Window"
  combiner              = "OR"
  enabled               = true
  notification_channels = [google_monitoring_notification_channel.pipeline_email[0].name]

  conditions {
    display_name = "At least one incomplete live GDELT window"

    condition_matched_log {
      filter = <<-EOT
resource.type="cloud_run_job"
resource.labels.job_name="${var.pipeline_job_name}"
textPayload:"GDELT_INGESTION_SUMMARY"
textPayload:"mode=live"
(
  textPayload:"completeness=partial"
  OR textPayload:"completeness=empty"
)
EOT

      label_extractors = {
        execution_name = "EXTRACT(labels.\"run.googleapis.com/execution_name\")"
      }
    }
  }

  alert_strategy {
    auto_close = "86400s"

    notification_rate_limit {
      period = "3600s"
    }
  }

  documentation {
    mime_type = "text/markdown"
    content   = <<-EOT
The `${var.pipeline_job_name}` Cloud Run Job accepted a partial or empty live GDELT source window.

Execution: `$${log.extracted_label.execution_name}`.

Investigation query: `resource.type="cloud_run_job" resource.labels.job_name="${var.pipeline_job_name}" labels."run.googleapis.com/execution_name"="$${log.extracted_label.execution_name}"`.

Inspect `GDELT_INGESTION_SUMMARY` and `GDELT_DOWNLOAD_ATTEMPT`, confirm the missing archive timestamps against GDELT, then run an explicit-interval Bronze-only backfill after the archives become available. Require a complete `4/4` summary before rebuilding downstream tables.
EOT
  }
}

resource "google_monitoring_alert_policy" "daily_summary" {
  count = var.enable_pipeline_reporting && local.enable_notification_email ? 1 : 0

  project               = var.project_id
  display_name          = "TidingsIQ Daily Pipeline Summary"
  combiner              = "OR"
  enabled               = true
  notification_channels = [google_monitoring_notification_channel.pipeline_email[0].name]

  conditions {
    display_name = "Matched daily summary logs"

    condition_matched_log {
      filter = <<-EOT
resource.type="cloud_run_job"
resource.labels.job_name="${var.reporting_job_name}"
textPayload:"DAILY_PIPELINE_SUMMARY"
EOT
    }
  }

  alert_strategy {
    auto_close = "7200s"

    notification_rate_limit {
      period = "3600s"
    }
  }

  documentation {
    mime_type = "text/markdown"
    content   = "Matched the daily pipeline summary log emitted by `${var.reporting_job_name}`."
  }
}
