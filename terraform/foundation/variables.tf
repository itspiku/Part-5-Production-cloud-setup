variable "region" {
  type = string
}

variable "alert_email" {
  description = "Receives alerts and budget warnings. AWS sends a link to confirm it."
  type        = string
}

variable "monthly_budget_usd" {
  type    = number
  default = 80
}

variable "github_owner" {
  type = object({ name = string, id = number })
}

variable "platform_repository" {
  description = "This repository. It runs infrastructure changes, the nightly shutdown and the restore drill."
  type        = object({ name = string, id = number })
}

variable "app_repositories" {
  description = "Repositories that may build and release a container image, by short app name."
  type        = map(object({ name = string, id = number }))
}
