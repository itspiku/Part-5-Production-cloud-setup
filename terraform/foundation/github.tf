# GitHub Actions signs in with a short-lived token, so no AWS key is ever stored.

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

locals {
  repo_subject = {
    for key, repo in merge(var.app_repositories, { platform = var.platform_repository }) :
    key => "repo:${var.github_owner.name}@${var.github_owner.id}/${repo.name}@${repo.id}"
  }

  # Who may act on each environment. Only this repository runs drills.
  deploy_subjects = {
    for env in local.environments : env => [
      for key, subject in local.repo_subject : "${subject}:environment:${env}"
      if env != "drill" || key == "platform"
    ]
  }

  parameter_arn = "arn:aws:ssm:${var.region}:${local.account_id}:parameter"
  own_parameters = {
    for env in local.environments : env => [
      "${local.parameter_arn}/storeops/${env}/*",
      "${local.parameter_arn}/storeops-releases/${env}/*",
    ]
  }

  build_subjects = { for key, repo in var.app_repositories : key => "${local.repo_subject[key]}:ref:refs/heads/main" }
}

# --- Building images: one role per app, limited to its own image repository -------------------

resource "aws_iam_role" "build" {
  for_each = var.app_repositories

  name = "storeops-shared-build-${each.key}"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = local.build_subjects[each.key]
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "build" {
  for_each = var.app_repositories

  name = "push-image"
  role = aws_iam_role.build[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:CompleteLayerUpload",
          "ecr:DescribeImageScanFindings", "ecr:DescribeImages", "ecr:GetDownloadUrlForLayer",
          "ecr:InitiateLayerUpload", "ecr:PutImage", "ecr:UploadLayerPart",
        ]
        Resource = aws_ecr_repository.app[each.key].arn
      },
    ]
  })
}

# --- Deploying: one role per environment -----------------------------------------------------

resource "aws_iam_role" "deploy" {
  for_each = local.environments

  name                 = "storeops-shared-deploy-${each.key}"
  max_session_duration = 7200
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = local.deploy_subjects[each.key]
        }
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "deploy" {
  for_each = aws_iam_role.deploy

  role       = each.value.name
  policy_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
}

# PowerUserAccess leaves out IAM. This adds just enough to manage this environment's own roles,
# and only roles held inside the boundary below.
resource "aws_iam_role_policy" "deploy" {
  for_each = local.environments

  name = "environment"
  role = aws_iam_role.deploy[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      {
        Sid      = "CreateRolesInsideTheBoundary"
        Effect   = "Allow"
        Action   = ["iam:CreateRole", "iam:PutRolePermissionsBoundary", "iam:AttachRolePolicy", "iam:PutRolePolicy"]
        Resource = "arn:aws:iam::${local.account_id}:role/storeops-${each.key}-*"
        Condition = {
          StringEquals = { "iam:PermissionsBoundary" = aws_iam_policy.boundary.arn }
        }
      },
      {
        Sid    = "ManageOwnRoles"
        Effect = "Allow"
        Action = [
          "iam:DeleteRole", "iam:DeleteRolePolicy", "iam:DetachRolePolicy", "iam:GetRole", "iam:GetRolePolicy",
          "iam:ListAttachedRolePolicies", "iam:ListInstanceProfilesForRole", "iam:ListRolePolicies",
          "iam:PassRole", "iam:TagRole", "iam:UntagRole", "iam:UpdateAssumeRolePolicy", "iam:UpdateRole",
        ]
        Resource = "arn:aws:iam::${local.account_id}:role/storeops-${each.key}-*"
      },
      {
        Sid      = "ProtectBackups"
        Effect   = "Deny"
        Action   = ["backup:Delete*", "backup:PutBackupVault*", "backup:UpdateRecoveryPointLifecycle", "backup:DisassociateRecoveryPoint"]
        Resource = "*"
      },
      {
        Sid    = "OwnStateOnly"
        Effect = "Deny"
        Action = ["s3:*"]
        NotResource = [
          "arn:aws:s3:::${local.state_bucket}",
          "arn:aws:s3:::${local.state_bucket}/${each.key}.tfstate*",
        ]
      },
      {
        Sid    = "NothingADeployNeeds"
        Effect = "Deny"
        # Deploys set passwords but never read them back.
        Action   = ["secretsmanager:GetSecretValue", "ecr:DeleteRepository", "ecr:BatchDeleteImage", "ecr:PutImage"]
        Resource = "*"
      },
      {
        Sid      = "NoNewLogins"
        Effect   = "Deny"
        Action   = ["sso:*", "organizations:*", "account:*", "budgets:ModifyBudget"]
        Resource = "*"
      },
      ],
      # Staging and drill jobs can't change anything tagged as production or shared. A drill must
      # still be able to read a production backup and its tags.
      each.key == "production" ? [] : [{
        Sid    = "HandsOffOtherEnvironments"
        Effect = "Deny"
        NotAction = [
          "rds:RestoreDBInstanceFromDBSnapshot", "rds:Describe*", "rds:ListTagsForResource",
          "backup:List*", "backup:Describe*", "backup:Get*",
          "ecr:Describe*", "ecr:List*", "sns:GetTopicAttributes", "sns:ListTagsForResource",
          "iam:GetRole", "sts:*",
        ]
        Resource  = "*"
        Condition = { StringEquals = { "aws:ResourceTag/Environment" = ["production", "shared"] } }
      }],
      each.key == "production" ? [] : [
        {
          Sid    = "ReadOwnParametersOnly"
          Effect = "Deny"
          Action = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath", "ssm:GetParameterHistory"]
          NotResource = concat(
            local.own_parameters[each.key],
            # A drill runs whatever version production runs.
            each.key == "drill" ? ["${local.parameter_arn}/storeops-releases/production/*"] : [],
          )
        },
        {
          Sid         = "ChangeOwnParametersOnly"
          Effect      = "Deny"
          Action      = ["ssm:PutParameter", "ssm:DeleteParameter", "ssm:DeleteParameters"]
          NotResource = local.own_parameters[each.key]
        },
      ],
    )
  })
}

# The most any role made by a deploy can do, whatever its own policy says.
resource "aws_iam_policy" "boundary" {
  name = "storeops-shared-boundary"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetAuthorizationToken",
          "ecr:GetDownloadUrlForLayer", "ecs:RunTask", "ecs:TagResource", "elasticloadbalancing:*", "kms:Decrypt",
          "logs:CreateLogStream", "logs:PutLogEvents", "secretsmanager:GetSecretValue", "ssm:GetParameters",
        ]
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = "iam:PassRole"
        Resource = "arn:aws:iam::${local.account_id}:role/storeops-*"
      },
    ]
  })
}
