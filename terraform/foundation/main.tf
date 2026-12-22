# Applied once by a person, then rarely. Everything here outlives the environments:
# destroying production leaves its backups, images and login setup in place.

data "aws_caller_identity" "current" {}

locals {
  account_id   = data.aws_caller_identity.current.account_id
  environments = toset(["production", "staging", "drill"])
  # Health checks from outside AWS report in us-east-1, whatever the main region is.
  alert_regions = toset([var.region, "us-east-1"])
  state_bucket  = "storeops-state-${local.account_id}"
}

# --- Images ----------------------------------------------------------------------------------

resource "aws_ecr_repository" "app" {
  for_each = var.app_repositories

  name                 = "storeops/${each.key}"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_lifecycle_policy" "app" {
  for_each = aws_ecr_repository.app

  repository = each.value.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 50 images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 50 }
      action       = { type = "expire" }
    }]
  })
}

# --- Alerts and spending ---------------------------------------------------------------------

resource "aws_sns_topic" "alerts" {
  for_each = local.alert_regions

  region = each.key
  name   = "storeops-alerts"
}

resource "aws_sns_topic_policy" "alerts" {
  for_each = aws_sns_topic.alerts

  region = each.key
  arn    = each.value.arn
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = ["cloudwatch.amazonaws.com", "events.amazonaws.com"] }
      Action    = "sns:Publish"
      Resource  = each.value.arn
      Condition = { StringEquals = { "aws:SourceAccount" = local.account_id } }
    }]
  })
}

resource "aws_sns_topic_subscription" "email" {
  for_each = aws_sns_topic.alerts

  region    = each.key
  topic_arn = each.value.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

resource "aws_budgets_budget" "monthly" {
  name         = "storeops-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  # Count what credits hide, so the warning comes before they run out.
  cost_types {
    include_credit = false
    include_refund = false
  }

  dynamic "notification" {
    for_each = { half = [50, "ACTUAL"], most = [80, "ACTUAL"], forecast = [100, "FORECASTED"] }
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value[0]
      threshold_type             = "PERCENTAGE"
      notification_type          = notification.value[1]
      subscriber_email_addresses = [var.alert_email]
    }
  }
}

# --- Backups ---------------------------------------------------------------------------------

resource "aws_backup_vault" "main" {
  name = "storeops"
}

# Nobody without a special permission can delete a backup in its first week, or shorten its life.
resource "aws_backup_vault_lock_configuration" "main" {
  backup_vault_name  = aws_backup_vault.main.name
  min_retention_days = 7
}

resource "aws_iam_role" "backup" {
  name = "storeops-shared-backup"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "backup.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "backup" {
  role       = aws_iam_role.backup.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForBackup"
}

resource "aws_backup_plan" "daily" {
  name = "storeops-daily"

  rule {
    rule_name         = "daily"
    target_vault_name = aws_backup_vault.main.name
    schedule          = "cron(0 1 * * ? *)"
    start_window      = 60
    completion_window = 180

    lifecycle {
      delete_after = 35
    }
  }
}

# Any database tagged Backup=daily is covered, so a rebuilt one is picked up by itself.
resource "aws_backup_selection" "tagged" {
  name         = "tagged-daily"
  plan_id      = aws_backup_plan.daily.id
  iam_role_arn = aws_iam_role.backup.arn

  selection_tag {
    type  = "STRINGEQUALS"
    key   = "Backup"
    value = "daily"
  }
}

resource "aws_cloudwatch_event_rule" "backup_failed" {
  name        = "storeops-backup-failed"
  description = "A daily backup did not finish. See docs/RUNBOOK.md#backup-failed"
  event_pattern = jsonencode({
    source        = ["aws.backup"]
    "detail-type" = ["Backup Job State Change"]
    detail        = { state = ["FAILED", "ABORTED", "EXPIRED"] }
  })
}

resource "aws_cloudwatch_event_target" "backup_failed" {
  rule = aws_cloudwatch_event_rule.backup_failed.name
  arn  = aws_sns_topic.alerts[var.region].arn
}

# The drill reports each success here. Silence counts as failure.
resource "aws_cloudwatch_metric_alarm" "drill_missing" {
  alarm_name          = "storeops-restore-drill-missing"
  alarm_description   = "No restore drill has succeeded for 7 days. See docs/RUNBOOK.md#drill-failed"
  namespace           = "Storeops"
  metric_name         = "RestoreDrillSucceeded"
  statistic           = "Sum"
  period              = 86400
  evaluation_periods  = 7
  datapoints_to_alarm = 7
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts[var.region].arn]
  ok_actions          = [aws_sns_topic.alerts[var.region].arn]
}
