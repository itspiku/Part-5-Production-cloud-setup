# One web app: its public address, containers, migrations and release alarms.

terraform {
  required_providers {
    aws = { source = "hashicorp/aws" }
  }
}

locals {
  full_name = "storeops-${var.environment}-${var.name}"
  url       = "https://${aws_cloudfront_distribution.main.domain_name}"

  # Secrets reach the container as settings. Changing which version of them is current isn't
  # visible to ECS, so rerun_when is part of the definition and forces fresh containers.
  variables = merge(var.variables, {
    PORT               = tostring(var.port)
    (var.url_variable) = local.url
    RELEASE            = sha256(join("|", var.migration.rerun_when))
  })
  secrets = [for name in sort(keys(var.secrets)) : { name = name, valueFrom = var.secrets[name] }]

  log_options = {
    awslogs-group         = aws_cloudwatch_log_group.main.name
    awslogs-region        = var.region
    awslogs-stream-prefix = var.name
  }
}

resource "aws_cloudwatch_log_group" "main" {
  name              = "/storeops/${var.environment}/${var.name}"
  retention_in_days = 30
}

# --- Public address --------------------------------------------------------------------------

data "aws_cloudfront_cache_policy" "none" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_cache_policy" "static" {
  name = "Managed-CachingOptimized"
}

# Passes everything on, including the Host header. Next.js compares it with the page's address
# before it accepts a form.
data "aws_cloudfront_origin_request_policy" "all" {
  name = "Managed-AllViewer"
}

resource "aws_cloudfront_distribution" "main" {
  comment         = local.full_name
  enabled         = true
  is_ipv6_enabled = true
  http_version    = "http2and3"
  price_class     = "PriceClass_200"

  origin {
    origin_id   = "load-balancer"
    domain_name = var.edge.load_balancer_dns_name

    vpc_origin_config {
      vpc_origin_id       = var.edge.vpc_origin_id
      origin_read_timeout = 60
    }
  }

  # Pages are private to the person signed in, so nothing is cached by default.
  default_cache_behavior {
    target_origin_id         = "load-balancer"
    viewer_protocol_policy   = "redirect-to-https"
    allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods           = ["GET", "HEAD"]
    compress                 = true
    cache_policy_id          = data.aws_cloudfront_cache_policy.none.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all.id

    function_association {
      event_type   = "viewer-request"
      function_arn = var.edge.client_ip_function_arn
    }
  }

  # Build output. File names change with their contents, so these are safe to keep.
  ordered_cache_behavior {
    path_pattern             = "/_next/static/*"
    target_origin_id         = "load-balancer"
    viewer_protocol_policy   = "redirect-to-https"
    allowed_methods          = ["GET", "HEAD"]
    cached_methods           = ["GET", "HEAD"]
    compress                 = true
    cache_policy_id          = data.aws_cloudfront_cache_policy.static.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all.id
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}

# --- Load balancer: two target groups, so a new version can start beside the old one ----------

resource "aws_lb_target_group" "main" {
  for_each = toset(["a", "b"])

  name                 = "${local.full_name}-${each.key}"
  vpc_id               = var.network.vpc_id
  target_type          = "ip"
  protocol             = "HTTP"
  port                 = var.port
  deregistration_delay = 30

  health_check {
    path                = var.health_path
    matcher             = "200"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener_rule" "main" {
  listener_arn = var.edge.listener_arn
  priority     = var.listener_priority

  condition {
    host_header {
      values = [aws_cloudfront_distribution.main.domain_name]
    }
  }

  action {
    type = "forward"

    forward {
      target_group {
        arn    = aws_lb_target_group.main["a"].arn
        weight = 100
      }
      target_group {
        arn    = aws_lb_target_group.main["b"].arn
        weight = 0
      }
    }
  }

  lifecycle {
    # ECS moves traffic between the two during a release.
    ignore_changes = [action]
  }
}

# --- Containers ------------------------------------------------------------------------------

resource "aws_iam_role" "start" {
  for_each = { app = "start", migration = "migrate" }

  name                 = "${local.full_name}-${each.value}"
  permissions_boundary = local.boundary_arn
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

data "aws_caller_identity" "current" {}

locals {
  boundary_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/storeops-shared-boundary"
}

# Used by ECS to start a container: fetch the image, write logs, read its secrets. The app itself
# gets no AWS permissions. Only the migration's role can read the database owner's password.
resource "aws_iam_role_policy" "start" {
  for_each = aws_iam_role.start

  name = "start-container"
  role = each.value.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      { Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
        Resource = "arn:aws:ecr:${var.region}:${data.aws_caller_identity.current.account_id}:repository/storeops/${var.name}"
      },
      { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.main.arn}:*" },
      { Effect = "Allow", Action = "ssm:GetParameters", Resource = values(var.secrets) },
      ],
      each.key == "migration" ? [
        { Effect = "Allow", Action = "secretsmanager:GetSecretValue", Resource = var.migration.owner_secret }
      ] : [],
    )
  })
}

resource "aws_ecs_task_definition" "app" {
  family                   = local.full_name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.cpu
  memory                   = var.memory
  execution_role_arn       = aws_iam_role.start["app"].arn
  # Keep old versions, so a rollback always has something to return to.
  skip_destroy = var.protect

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  container_definitions = jsonencode([{
    name             = var.name
    image            = var.image
    essential        = true
    environment      = [for name in sort(keys(local.variables)) : { name = name, value = local.variables[name] }]
    secrets          = local.secrets
    portMappings     = [{ containerPort = var.port, protocol = "tcp" }]
    stopTimeout      = 30
    linuxParameters  = { initProcessEnabled = true }
    logConfiguration = { logDriver = "awslogs", options = local.log_options }
  }])
}

resource "aws_ecs_task_definition" "migration" {
  family                   = "${local.full_name}-migrate"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.cpu
  memory                   = var.memory
  execution_role_arn       = aws_iam_role.start["migration"].arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  container_definitions = jsonencode([{
    name      = "migrate"
    image     = var.image
    essential = true
    command   = var.migration.command
    environment = [
      for name, value in merge(local.variables, var.migration.variables) : { name = name, value = value }
    ]
    secrets = concat(local.secrets, [
      { name = var.migration.owner_setting, valueFrom = "${var.migration.owner_secret}:password::" }
    ])
    linuxParameters  = { initProcessEnabled = true }
    logConfiguration = { logDriver = "awslogs", options = merge(local.log_options, { awslogs-stream-prefix = "migrate" }) }
  }])
}

# Holds containers back until what they need exists. A depends_on for the whole module would also
# delay its data lookups and fill every plan with changes that aren't real.
resource "terraform_data" "ready" {
  input = var.wait_for
}

# Runs the migration and waits for it. If it fails, the release stops here and the old version
# keeps serving.
resource "terraform_data" "migration" {
  triggers_replace = concat([var.image], var.migration.rerun_when)

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = "bash \"$SCRIPT\""
    environment = {
      SCRIPT          = "${path.module}/run-task.sh"
      AWS_REGION      = var.region
      CLUSTER         = var.cluster.arn
      TASK_DEFINITION = aws_ecs_task_definition.migration.arn
      SUBNETS         = join(",", var.network.subnet_ids)
      SECURITY_GROUP  = var.network.security_group_id
      LOG_GROUP       = aws_cloudwatch_log_group.main.name
    }
  }

  depends_on = [terraform_data.ready, aws_iam_role_policy.start]
}

resource "aws_ecs_service" "main" {
  name            = var.name
  cluster         = var.cluster.arn
  task_definition = aws_ecs_task_definition.app.arn
  desired_count   = var.tasks
  launch_type     = "FARGATE"
  propagate_tags  = "SERVICE"
  force_delete    = !var.protect

  health_check_grace_period_seconds = 60
  wait_for_steady_state             = true

  # The new version starts beside the old one, takes all traffic once healthy, and is watched for
  # five minutes. Trouble in that time sends traffic back.
  deployment_configuration {
    strategy             = "BLUE_GREEN"
    bake_time_in_minutes = 5
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  alarms {
    enable      = true
    rollback    = true
    alarm_names = [aws_cloudwatch_metric_alarm.errors.alarm_name]
  }

  network_configuration {
    subnets          = var.network.subnet_ids
    security_groups  = [var.network.security_group_id]
    assign_public_ip = true
  }

  load_balancer {
    container_name   = var.name
    container_port   = var.port
    target_group_arn = aws_lb_target_group.main["a"].arn

    advanced_configuration {
      alternate_target_group_arn = aws_lb_target_group.main["b"].arn
      production_listener_rule   = aws_lb_listener_rule.main.arn
      role_arn                   = var.edge.deploy_role_arn
    }
  }

  lifecycle {
    # ECS swaps the two groups on every release.
    ignore_changes = [load_balancer]
  }

  depends_on = [terraform_data.ready, terraform_data.migration, aws_iam_role_policy.start]
}
