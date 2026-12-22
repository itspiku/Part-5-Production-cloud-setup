output "github_variables" {
  description = "Set these as repository variables in GitHub. None of them is secret."
  value       = { AWS_ACCOUNT_ID = local.account_id }
}

output "image_repositories" {
  value = { for key, repo in aws_ecr_repository.app : key => repo.repository_url }
}
