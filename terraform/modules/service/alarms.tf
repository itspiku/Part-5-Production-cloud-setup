# Traffic alternates between two target groups, so each alarm looks at both.

locals {
  runbook = "https://github.com/itspiku/Part-5-Production-cloud-setup/blob/main/docs/RUNBOOK.md"
  groups  = { for key, group in aws_lb_target_group.main : key => group.arn_suffix }
}

resource "aws_cloudwatch_metric_alarm" "errors" {
  alarm_name          = "${local.full_name}-errors"
  alarm_description   = "The app answered with server errors. A release in progress rolls back. See ${local.runbook}#errors"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 5
  evaluation_periods  = 2
  datapoints_to_alarm = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = var.alarm_topics
  ok_actions          = var.alarm_topics

  metric_query {
    id          = "errors"
    label       = "Server errors a minute"
    expression  = "FILL(a, 0) + FILL(b, 0)"
    return_data = true
  }

  dynamic "metric_query" {
    for_each = local.groups
    content {
      id = metric_query.key
      metric {
        namespace   = "AWS/ApplicationELB"
        metric_name = "HTTPCode_Target_5XX_Count"
        stat        = "Sum"
        period      = 60
        dimensions  = { LoadBalancer = var.edge.load_balancer_arn_suffix, TargetGroup = metric_query.value }
      }
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "no_containers" {
  count = length(var.alarm_topics) > 0 ? 1 : 0

  alarm_name          = "${local.full_name}-no-healthy-containers"
  alarm_description   = "No container is passing its health check. See ${local.runbook}#no-healthy-containers"
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  evaluation_periods  = 3
  treat_missing_data  = "breaching"
  alarm_actions       = var.alarm_topics
  ok_actions          = var.alarm_topics

  metric_query {
    id          = "healthy"
    label       = "Healthy containers"
    expression  = "FILL(a, 0) + FILL(b, 0)"
    return_data = true
  }

  dynamic "metric_query" {
    for_each = local.groups
    content {
      id = metric_query.key
      metric {
        namespace   = "AWS/ApplicationELB"
        metric_name = "HealthyHostCount"
        stat        = "Maximum"
        period      = 60
        dimensions  = { LoadBalancer = var.edge.load_balancer_arn_suffix, TargetGroup = metric_query.value }
      }
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "slow" {
  count = length(var.alarm_topics) > 0 ? 1 : 0

  alarm_name          = "${local.full_name}-slow"
  alarm_description   = "One request in twenty takes over 2 seconds. See ${local.runbook}#slow"
  comparison_operator = "GreaterThanThreshold"
  threshold           = 2
  evaluation_periods  = 3
  treat_missing_data  = "notBreaching"
  alarm_actions       = var.alarm_topics
  ok_actions          = var.alarm_topics

  metric_query {
    id          = "slowest"
    label       = "95th percentile, seconds"
    expression  = "MAX([FILL(a, 0), FILL(b, 0)])"
    return_data = true
  }

  dynamic "metric_query" {
    for_each = local.groups
    content {
      id = metric_query.key
      metric {
        namespace   = "AWS/ApplicationELB"
        metric_name = "TargetResponseTime"
        stat        = "p95"
        period      = 300
        dimensions  = { LoadBalancer = var.edge.load_balancer_arn_suffix, TargetGroup = metric_query.value }
      }
    }
  }
}
