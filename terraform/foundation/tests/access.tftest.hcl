# Who can sign in to AWS from GitHub, and what they can touch. Runs without an AWS account.

mock_provider "aws" {
  override_during = plan

  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
  }
  mock_resource "aws_iam_openid_connect_provider" {
    defaults = { arn = "arn:aws:iam::111122223333:oidc-provider/token.actions.githubusercontent.com" }
  }
  mock_resource "aws_iam_policy" {
    defaults = { arn = "arn:aws:iam::111122223333:policy/storeops-shared-boundary" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/mock" }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:us-east-1:111122223333:storeops-alerts" }
  }
  mock_resource "aws_ecr_repository" {
    defaults = { arn = "arn:aws:ecr:us-east-1:111122223333:repository/storeops/web" }
  }
}

variables {
  region              = "us-east-1"
  alert_email         = "alerts@example.com"
  github_owner        = { name = "acme", id = 1 }
  platform_repository = { name = "platform", id = 2 }
  app_repositories    = { web = { name = "shop", id = 3 } }
}

run "logins" {
  command = plan

  assert {
    condition = jsondecode(aws_iam_role.deploy["production"].assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] == [
      "repo:acme@1/platform@2:environment:production", "repo:acme@1/shop@3:environment:production",
    ]
    error_message = "Production must accept only the two known repositories, by ID, through its GitHub environment."
  }
  assert {
    condition = jsondecode(aws_iam_role.deploy["drill"].assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] == [
      "repo:acme@1/platform@2:environment:drill",
    ]
    error_message = "Only the platform repository may run drills."
  }
  assert {
    condition     = jsondecode(aws_iam_role.build["web"].assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] == "repo:acme@1/shop@3:ref:refs/heads/main"
    error_message = "Images may be built only from the main branch."
  }
  assert {
    condition     = !strcontains(join("", [for role in aws_iam_role.deploy : role.assume_role_policy]), "*")
    error_message = "A login rule contains a wildcard."
  }
}

run "limits" {
  command = plan

  assert {
    condition = alltrue([
      for policy in aws_iam_role_policy.deploy :
      anytrue([for s in jsondecode(policy.policy).Statement : s.Effect == "Deny" && try(contains(s.Action, "backup:Delete*"), false)])
    ])
    error_message = "Every deploy role must be unable to delete backups."
  }
  assert {
    condition = alltrue([
      for env in ["staging", "drill"] : anytrue([
        for s in jsondecode(aws_iam_role_policy.deploy[env].policy).Statement :
        s.Effect == "Deny" && try(contains(s.Condition.StringEquals["aws:ResourceTag/Environment"], "production"), false)
      ])
    ])
    error_message = "Staging and drill must be denied changes to production."
  }
  assert {
    condition = alltrue([
      for env, policy in aws_iam_role_policy.deploy : alltrue([
        for s in jsondecode(policy.policy).Statement :
        try(s.Condition.StringEquals["iam:PermissionsBoundary"], null) == "arn:aws:iam::111122223333:policy/storeops-shared-boundary"
        if s.Effect == "Allow" && try(contains(s.Action, "iam:CreateRole") || contains(s.Action, "iam:AttachRolePolicy") || contains(s.Action, "iam:PutRolePolicy"), false)
      ])
    ])
    error_message = "Roles may be created or given permissions only inside the boundary."
  }
  assert {
    condition     = aws_backup_vault_lock_configuration.main.min_retention_days >= 7 && one(aws_backup_plan.daily.rule).lifecycle[0].delete_after == 35
    error_message = "Backups must be locked for a week and kept for 35 days."
  }
}

run "other_region" {
  command = plan

  variables {
    region = "ap-south-1"
  }

  assert {
    condition     = toset(keys(aws_sns_topic.alerts)) == toset(["ap-south-1", "us-east-1"])
    error_message = "Outside checks report in us-east-1, so that region always needs an alert topic."
  }
}
