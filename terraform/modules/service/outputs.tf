output "url" {
  value = local.url
  # Not ready until the containers behind it are.
  depends_on = [aws_ecs_service.main]
}

output "domain_name" {
  value = aws_cloudfront_distribution.main.domain_name
}

output "task_definition_arn" {
  value = aws_ecs_task_definition.app.arn
}

output "start_role_arn" {
  value = aws_iam_role.start["app"].arn
}

output "target_groups" {
  value = local.groups
}

# For the tests, which check who can see the database owner's password.
output "app_container" {
  value = aws_ecs_task_definition.app.container_definitions
}

output "app_role_policy" {
  value = aws_iam_role_policy.start["app"].policy
}

output "migration_container" {
  value = aws_ecs_task_definition.migration.container_definitions
}
