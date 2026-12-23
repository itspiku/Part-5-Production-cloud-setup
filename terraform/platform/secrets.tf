# Passwords are made during an apply and sent straight to AWS. Because they are "ephemeral" and
# "write-only", they never appear in a plan, a log or the state file.

ephemeral "aws_secretsmanager_random_password" "generated" {
  for_each = toset(["tenant", "system", "auth", "demo"])

  password_length     = 48
  exclude_punctuation = true
}

locals {
  generated = { for key, item in ephemeral.aws_secretsmanager_random_password.generated : key => item.random_password }
  db_url    = "${aws_db_instance.main.endpoint}/${aws_db_instance.main.db_name}?sslmode=verify-full"

  # Names are listed apart from the values, because values can't be used as resource keys.
  web_secret_names = toset(["DATABASE_URL_TENANT", "DATABASE_URL_SYSTEM", "BETTER_AUTH_SECRET", "DEMO_PASSWORD"])

  # A person stores these. Terraform only points at them.
  provided_secrets = {
    for name in concat(
      var.stripe ? ["STRIPE_SECRET_KEY", "STRIPE_WEBHOOK_SECRET", "STRIPE_PRO_PRICE_ID"] : [],
      var.mail ? ["SMTP_URL", "MAIL_FROM"] : [],
    ) : name => "${local.parameter_arn}/web/${name}"
  }
  parameter_arn = "arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter/storeops/${var.environment}"
}

data "aws_caller_identity" "current" {}

resource "aws_ssm_parameter" "web" {
  for_each = local.web_secret_names

  name = "/storeops/${var.environment}/web/${each.key}"
  type = "SecureString"
  value_wo = {
    DATABASE_URL_TENANT = "postgres://app_tenant:${local.generated["tenant"]}@${local.db_url}"
    DATABASE_URL_SYSTEM = "postgres://app_system:${local.generated["system"]}@${local.db_url}"
    BETTER_AUTH_SECRET  = local.generated["auth"]
    DEMO_PASSWORD       = local.generated["demo"]
  }[each.key]
  value_wo_version = var.secrets_version
}
