locals {
  web_port     = 3000
  boundary_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/storeops-shared-boundary"
}

resource "aws_ecs_cluster" "main" {
  name = local.name
}

module "web" {
  source = "../modules/service"

  name              = "web"
  environment       = var.environment
  region            = var.region
  image             = var.web_image
  port              = local.web_port
  cpu               = 256
  memory            = 512
  tasks             = var.web_tasks
  health_path       = "/api/health"
  listener_priority = 10
  protect           = var.protect
  alarm_topics      = local.alarm_topics

  url_variable = "APP_URL"
  variables = {
    HOSTNAME           = "0.0.0.0" # Fargate sets this to the container's name otherwise.
    CLIENT_IP_HEADER   = "x-client-ip"
    DATABASE_POOL_SIZE = "5"
  }
  secrets = merge({ for name, item in aws_ssm_parameter.web : name => item.arn }, local.provided_secrets)

  migration = {
    command = ["node", "ops/bin/deploy-database.mjs"]
    variables = {
      ADMIN_DATABASE_HOST = aws_db_instance.main.endpoint
      ADMIN_DATABASE_NAME = aws_db_instance.main.db_name
      ADMIN_DATABASE_USER = aws_db_instance.main.username
    }
    owner_secret  = aws_db_instance.main.master_user_secret[0].secret_arn
    owner_setting = "ADMIN_DATABASE_PASSWORD"
    rerun_when    = [aws_db_instance.main.resource_id, tostring(var.secrets_version)]
  }

  network = {
    vpc_id            = aws_vpc.main.id
    subnet_ids        = aws_subnet.public[*].id
    security_group_id = aws_security_group.tasks.id
  }
  cluster = { arn = aws_ecs_cluster.main.arn, name = aws_ecs_cluster.main.name }
  edge = {
    listener_arn             = aws_lb_listener.http.arn
    load_balancer_dns_name   = aws_lb.main.dns_name
    load_balancer_arn_suffix = aws_lb.main.arn_suffix
    vpc_origin_id            = aws_cloudfront_vpc_origin.main.id
    client_ip_function_arn   = aws_cloudfront_function.client_ip.arn
    deploy_role_arn          = aws_iam_role.release.arn
  }

  # Without these, a new container starts before it can reach the internet or the database, or
  # ECS loses its permissions before the service is gone.
  wait_for = concat(aws_route_table_association.public[*].id, [
    aws_vpc_security_group_egress_rule.tasks_https.id,
    aws_vpc_security_group_egress_rule.tasks_database.id,
    aws_vpc_security_group_ingress_rule.database.id,
    aws_iam_role_policy_attachment.release.id,
  ])
}

# --- Daily demo reset ------------------------------------------------------------------------

resource "aws_scheduler_schedule" "reset_demo" {
  name                         = "${local.name}-reset-demo"
  description                  = "Puts the shared demo stores back to their starting data"
  schedule_expression          = "cron(0 3 * * ? *)"
  schedule_expression_timezone = "UTC"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_ecs_cluster.main.arn
    role_arn = aws_iam_role.scheduler.arn
    input = jsonencode({
      containerOverrides = [{ name = "web", command = ["node", "ops/bin/reset-demo.mjs"] }]
    })

    ecs_parameters {
      task_definition_arn = module.web.task_definition_arn
      launch_type         = "FARGATE"

      network_configuration {
        subnets          = aws_subnet.public[*].id
        security_groups  = [aws_security_group.tasks.id]
        assign_public_ip = true
      }
    }

    retry_policy {
      maximum_retry_attempts = 2
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name                 = "${local.name}-scheduler"
  permissions_boundary = local.boundary_arn
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "scheduler.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = { StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id } }
    }]
  })
}

resource "aws_iam_role_policy" "scheduler" {
  name = "run-task"
  role = aws_iam_role.scheduler.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Action    = "ecs:RunTask"
        Resource  = "${replace(module.web.task_definition_arn, "/:\\d+$/", "")}:*"
        Condition = { ArnEquals = { "ecs:cluster" = aws_ecs_cluster.main.arn } }
      },
      { Effect = "Allow", Action = "iam:PassRole", Resource = module.web.start_role_arn },
    ]
  })
}
