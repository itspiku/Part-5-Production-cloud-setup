# Alarms that email someone exist only where var.alerts is on. Each one links to its runbook entry.

locals {
  runbook        = "https://github.com/itspiku/Part-5-Production-cloud-setup/blob/main/docs/RUNBOOK.md"
  topic          = "arn:aws:sns:${var.region}:${data.aws_caller_identity.current.account_id}:storeops-alerts"
  topic_virginia = "arn:aws:sns:us-east-1:${data.aws_caller_identity.current.account_id}:storeops-alerts"
  alarm_topics   = var.alerts ? [local.topic] : []

  database_alarms = {
    storage = {
      metric      = "FreeStorageSpace", statistic = "Minimum", comparison = "LessThanThreshold"
      threshold   = 4 * 1024 * 1024 * 1024, periods = 1
      description = "Under 4 GB of database storage is free"
    }
    cpu = {
      metric      = "CPUUtilization", statistic = "Average", comparison = "GreaterThanThreshold"
      threshold   = 80, periods = 3
      description = "The database processor has been over 80% busy for 15 minutes"
    }
    connections = {
      metric      = "DatabaseConnections", statistic = "Maximum", comparison = "GreaterThanThreshold"
      threshold   = 60, periods = 2
      description = "Over 60 database connections are open. The smallest server allows roughly 80"
    }
  }
}

# --- Is the site up, seen from outside AWS? ---------------------------------------------------

resource "aws_route53_health_check" "site" {
  count = var.alerts ? 1 : 0

  type              = "HTTPS"
  fqdn              = module.web.domain_name
  port              = 443
  resource_path     = "/api/health"
  request_interval  = 30
  failure_threshold = 3

  tags = { Name = "${local.name}-web" }
}

resource "aws_cloudwatch_metric_alarm" "site_down" {
  count = var.alerts ? 1 : 0

  region              = "us-east-1" # Route 53 reports only here.
  alarm_name          = "${local.name}-site-down"
  alarm_description   = "The site can't be reached from outside AWS. See ${local.runbook}#site-down"
  namespace           = "AWS/Route53"
  metric_name         = "HealthCheckStatus"
  dimensions          = { HealthCheckId = aws_route53_health_check.site[0].id }
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 2
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching"
  alarm_actions       = [local.topic_virginia]
  ok_actions          = [local.topic_virginia]
}

# --- Database --------------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "database" {
  for_each = var.alerts ? local.database_alarms : {}

  alarm_name          = "${local.name}-database-${each.key}"
  alarm_description   = "${each.value.description}. See ${local.runbook}#database"
  namespace           = "AWS/RDS"
  metric_name         = each.value.metric
  dimensions          = { DBInstanceIdentifier = aws_db_instance.main.identifier }
  statistic           = each.value.statistic
  period              = 300
  evaluation_periods  = each.value.periods
  comparison_operator = each.value.comparison
  threshold           = each.value.threshold
  treat_missing_data  = "missing"
  alarm_actions       = local.alarm_topics
  ok_actions          = local.alarm_topics
}

# --- Failed releases -------------------------------------------------------------------------

resource "aws_cloudwatch_event_rule" "release_failed" {
  count = var.alerts ? 1 : 0

  name        = "${local.name}-release-failed"
  description = "A release failed or was rolled back. See ${local.runbook}#release-failed"
  event_pattern = jsonencode({
    source        = ["aws.ecs"]
    "detail-type" = ["ECS Deployment State Change"]
    resources     = [{ prefix = "arn:aws:ecs:${var.region}:${data.aws_caller_identity.current.account_id}:service/${local.name}/" }]
    detail        = { eventName = ["SERVICE_DEPLOYMENT_FAILED"] }
  })
}

resource "aws_cloudwatch_event_target" "release_failed" {
  count = var.alerts ? 1 : 0

  rule = aws_cloudwatch_event_rule.release_failed[0].name
  arn  = local.topic
}

# --- Dashboard -------------------------------------------------------------------------------

resource "aws_cloudwatch_dashboard" "main" {
  count = var.alerts ? 1 : 0

  dashboard_name = local.name
  dashboard_body = jsonencode({
    widgets = [
      for index, graph in [
        { title = "Requests a minute", stat = "Sum", metric = "RequestCount" },
        { title = "Server errors a minute", stat = "Sum", metric = "HTTPCode_Target_5XX_Count" },
        { title = "Response time, 95th percentile (seconds)", stat = "p95", metric = "TargetResponseTime" },
        { title = "Database processor (%)", stat = "Average", metric = "CPUUtilization" },
        { title = "Database connections", stat = "Maximum", metric = "DatabaseConnections" },
        { title = "Free database storage (bytes)", stat = "Minimum", metric = "FreeStorageSpace" },
        ] : {
        type   = "metric"
        x      = (index % 3) * 8
        y      = floor(index / 3) * 6
        width  = 8
        height = 6
        properties = {
          title  = graph.title
          region = var.region
          period = 60
          stat   = graph.stat
          metrics = [
            index < 3
            ? ["AWS/ApplicationELB", graph.metric, "LoadBalancer", aws_lb.main.arn_suffix]
            : ["AWS/RDS", graph.metric, "DBInstanceIdentifier", aws_db_instance.main.identifier]
          ]
        }
      }
    ]
  })
}
