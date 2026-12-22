# CloudFront is the only way in. It reaches the load balancer over a private connection.

resource "aws_lb" "main" {
  name                       = local.name
  internal                   = true
  load_balancer_type         = "application"
  subnets                    = aws_subnet.private[*].id
  security_groups            = [aws_security_group.load_balancer.id]
  drop_invalid_header_fields = true
  enable_deletion_protection = var.protect
  # Longer than CloudFront's own limit, so CloudFront decides when a request has taken too long.
  idle_timeout = 65
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  # Each service adds a rule for its own address. Anything else gets nothing.
  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      message_body = "Not found"
      status_code  = "404"
    }
  }
}

resource "aws_cloudfront_vpc_origin" "main" {
  vpc_origin_endpoint_config {
    name                   = local.name
    arn                    = aws_lb.main.arn
    http_port              = 80
    https_port             = 443
    origin_protocol_policy = "http-only"

    origin_ssl_protocols {
      items    = ["TLSv1.2"]
      quantity = 1
    }
  }

  depends_on = [aws_internet_gateway.main]
}

# Visitors can put anything in X-Forwarded-For. This header is overwritten here with the address
# CloudFront saw, so login limits can rely on it.
resource "aws_cloudfront_function" "client_ip" {
  name    = "${local.name}-client-ip"
  runtime = "cloudfront-js-2.0"
  code    = <<-JS
    function handler(event) {
      event.request.headers["x-client-ip"] = { value: event.viewer.ip };
      return event.request;
    }
  JS
}

# Lets ECS move traffic between versions during a release.
resource "aws_iam_role" "release" {
  name                 = "${local.name}-release"
  permissions_boundary = local.boundary_arn
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "release" {
  role       = aws_iam_role.release.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonECSInfrastructureRolePolicyForLoadBalancers"
}
