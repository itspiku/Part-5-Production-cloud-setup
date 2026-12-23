# What each environment looks like. Runs without an AWS account.

mock_provider "aws" {
  override_during = plan

  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-east-1a", "us-east-1b", "us-east-1c"] }
  }
  mock_resource "aws_db_instance" {
    defaults = {
      arn                = "arn:aws:rds:us-east-1:111122223333:db:mock"
      endpoint           = "db.example.com:5432"
      resource_id        = "db-MOCK"
      master_user_secret = [{ secret_arn = "arn:aws:secretsmanager:us-east-1:111122223333:secret:owner" }]
    }
  }
  mock_resource "aws_ssm_parameter" {
    defaults = { arn = "arn:aws:ssm:us-east-1:111122223333:parameter/mock" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/mock" }
  }
  mock_resource "aws_lb" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-east-1:111122223333:loadbalancer/app/m/1", arn_suffix = "app/m/1", dns_name = "internal.example.com" }
  }
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-east-1:111122223333:listener/app/m/1/2" }
  }
  mock_resource "aws_lb_listener_rule" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-east-1:111122223333:listener-rule/app/m/1/2/3" }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-east-1:111122223333:targetgroup/m/1", arn_suffix = "targetgroup/m/1" }
  }
  mock_resource "aws_cloudfront_distribution" {
    defaults = { domain_name = "d111.cloudfront.net" }
  }
  mock_resource "aws_cloudfront_function" {
    defaults = { arn = "arn:aws:cloudfront::111122223333:function/m" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-east-1:111122223333:log-group:m" }
  }
  mock_resource "aws_ecs_cluster" {
    defaults = { arn = "arn:aws:ecs:us-east-1:111122223333:cluster/m" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:us-east-1:111122223333:task-definition/m:7" }
  }
}

variables {
  region             = "us-east-1"
  web_image          = "111122223333.dkr.ecr.us-east-1.amazonaws.com/storeops/web@sha256:0000000000000000000000000000000000000000000000000000000000000000"
  environment        = "production"
  protect            = true
  alerts             = true
  daily_backup       = true
  point_in_time_days = 7
}

run "production_is_protected" {
  command = plan

  assert {
    condition     = aws_db_instance.main.deletion_protection && !aws_db_instance.main.skip_final_snapshot && !aws_db_instance.main.delete_automated_backups && aws_lb.main.enable_deletion_protection
    error_message = "Production must be hard to delete, and leave backups behind."
  }
  assert {
    condition     = aws_db_instance.main.backup_retention_period >= 7 && aws_db_instance.main.tags["Backup"] == "daily"
    error_message = "Production must have point-in-time recovery and the daily backup."
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.site_down) == 1 && length(aws_cloudwatch_metric_alarm.database) == 3
    error_message = "Production must have its alarms."
  }
}

run "nothing_is_exposed" {
  command = plan

  assert {
    condition     = aws_lb.main.internal && !aws_db_instance.main.publicly_accessible && aws_db_instance.main.storage_encrypted
    error_message = "The load balancer and database must be private, and the database encrypted."
  }
  assert {
    condition = alltrue([
      for rule in [
        aws_vpc_security_group_ingress_rule.load_balancer,
        aws_vpc_security_group_ingress_rule.tasks,
        aws_vpc_security_group_ingress_rule.database,
      ] : rule.cidr_ipv4 == null && rule.cidr_ipv6 == null
    ])
    error_message = "Nothing may accept connections from an address range."
  }
  assert {
    condition     = length(aws_route_table.private.route) == 0
    error_message = "Private subnets must have no route out."
  }
}

run "owner_password_stays_with_migrations" {
  command = plan

  assert {
    condition     = !strcontains(module.web.app_container, "ADMIN_DATABASE") && !strcontains(module.web.app_role_policy, "secretsmanager")
    error_message = "The running app must not receive, or be able to read, the database owner's password."
  }
  assert {
    condition     = strcontains(module.web.migration_container, "secret:owner:password::")
    error_message = "The migration needs the owner's password."
  }
}

run "mail_is_off_by_default" {
  command = plan

  assert {
    condition     = length(aws_vpc_security_group_egress_rule.tasks_mail) == 0 && !strcontains(module.web.app_container, "SMTP_URL")
    error_message = "Without mail, the app must not get its settings or an open mail port. Drills hold real addresses."
  }
}

run "mail_can_be_turned_on" {
  command = plan

  variables {
    mail = true
  }

  assert {
    condition     = one(aws_vpc_security_group_egress_rule.tasks_mail[*].from_port) == 465
    error_message = "Mail needs the encrypted port."
  }
  assert {
    condition     = strcontains(module.web.app_container, "parameter/storeops/production/web/SMTP_URL") && strcontains(module.web.app_container, "parameter/storeops/production/web/MAIL_FROM")
    error_message = "The app needs both mail settings."
  }
}

run "staging_can_be_destroyed_nightly" {
  command = plan

  variables {
    environment        = "staging"
    protect            = false
    alerts             = false
    daily_backup       = false
    point_in_time_days = 1
  }

  assert {
    condition     = !aws_db_instance.main.deletion_protection && aws_db_instance.main.skip_final_snapshot && !aws_lb.main.enable_deletion_protection
    error_message = "Staging must be easy to destroy."
  }
  assert {
    condition     = length(aws_cloudwatch_metric_alarm.site_down) == 0 && length(aws_db_instance.main.tags) == 0
    error_message = "Staging must not send alerts or fill the backup vault."
  }
}

run "drill_starts_from_a_backup" {
  command = plan

  variables {
    environment        = "drill"
    protect            = false
    alerts             = false
    daily_backup       = false
    point_in_time_days = 0
    restore_snapshot   = "arn:aws:rds:us-east-1:111122223333:snapshot:awsbackup:job-1"
  }

  assert {
    condition     = aws_db_instance.main.snapshot_identifier == var.restore_snapshot
    error_message = "The drill must restore the backup it is given."
  }
}

run "images_must_be_pinned" {
  command = plan

  variables {
    web_image = "111122223333.dkr.ecr.us-east-1.amazonaws.com/storeops/web:latest"
  }

  expect_failures = [var.web_image]
}
