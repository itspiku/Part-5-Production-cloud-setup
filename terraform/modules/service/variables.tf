variable "name" {
  description = "Short app name, such as web."
  type        = string
}

variable "environment" { type = string }
variable "region" { type = string }
variable "image" { type = string }
variable "port" { type = number }
variable "tasks" { type = number }

variable "cpu" {
  description = "1024 is one processor."
  type        = number
}

variable "memory" {
  description = "In megabytes."
  type        = number
}

variable "health_path" { type = string }

variable "listener_priority" {
  description = "Different for each service."
  type        = number
}

variable "variables" {
  description = "Plain settings. URL_VARIABLE below is added to these."
  type        = map(string)
  default     = {}
}

variable "url_variable" {
  description = "Name of the setting that tells the app its own address."
  type        = string
}

variable "secrets" {
  description = "Setting name to the ARN of the parameter that holds it."
  type        = map(string)
}

variable "migration" {
  description = "One-off task that prepares the database before each new version gets traffic."
  type = object({
    command       = list(string)
    variables     = map(string)
    owner_secret  = string
    owner_setting = string
    rerun_when    = list(string)
  })
}

variable "network" {
  type = object({
    vpc_id            = string
    subnet_ids        = list(string)
    security_group_id = string
  })
}

variable "cluster" {
  type = object({ arn = string, name = string })
}

variable "edge" {
  type = object({
    listener_arn             = string
    load_balancer_dns_name   = string
    load_balancer_arn_suffix = string
    vpc_origin_id            = string
    client_ip_function_arn   = string
    deploy_role_arn          = string
  })
}

variable "alarm_topics" {
  description = "Where alarms go. Empty means they only guard releases."
  type        = list(string)
}

variable "protect" { type = bool }

variable "wait_for" {
  description = "IDs of things that must exist before the first container starts."
  type        = list(string)
}
