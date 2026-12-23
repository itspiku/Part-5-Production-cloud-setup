variable "region" {
  type = string
}

variable "environment" {
  type = string

  validation {
    condition     = contains(["production", "staging", "drill"], var.environment)
    error_message = "Use production, staging or drill."
  }
}

variable "web_image" {
  description = "The store app's image, pinned by digest so every environment runs identical bytes."
  type        = string

  validation {
    condition     = can(regex("@sha256:[0-9a-f]{64}$", var.web_image))
    error_message = "Pin the image by digest, ending in @sha256:…"
  }
}

variable "restore_snapshot" {
  description = "Create the database from this snapshot instead of empty. Only read when the database is first created."
  type        = string
  default     = null
}

variable "protect" {
  description = "Refuse to delete the database and load balancer, and take a final snapshot."
  type        = bool
}

variable "alerts" {
  description = "Send alarms by email, and check the site from outside AWS."
  type        = bool
}

variable "daily_backup" {
  description = "Tag the database so the daily backup plan copies it to the vault."
  type        = bool
}

variable "multi_az" {
  description = "Keep a standby database in a second zone. Doubles the database price."
  type        = bool
  default     = false
}

variable "web_tasks" {
  type    = number
  default = 1
}

variable "db_instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "point_in_time_days" {
  description = "How far back the database can be rewound."
  type        = number
}

variable "stripe" {
  description = "Turn on billing. First store the three keys, as docs/SETUP.md describes."
  type        = bool
  default     = false
}

variable "mail" {
  description = "Let the store app send email. First store the two settings, as docs/SETUP.md describes."
  type        = bool
  default     = false
}

variable "secrets_version" {
  description = "Raise by one to replace every generated password. Signs everyone out."
  type        = number
  default     = 1
}
