resource "aws_db_subnet_group" "main" {
  name       = local.name
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_db_parameter_group" "main" {
  name_prefix = "${local.name}-"
  family      = "postgres17"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }

  # Logs any query slower than a second.
  parameter {
    name  = "log_min_duration_statement"
    value = "1000"
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_db_instance" "main" {
  identifier = local.name

  engine         = "postgres"
  engine_version = "17"
  instance_class = var.db_instance_class
  multi_az       = var.multi_az

  storage_type          = "gp3"
  allocated_storage     = 20
  max_allocated_storage = 100
  storage_encrypted     = true

  # RDS creates and rotates the owner's password. Only the migration task can read it.
  db_name                     = "store"
  username                    = "platform_owner"
  manage_master_user_password = true

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.database.id]
  parameter_group_name   = aws_db_parameter_group.main.name
  publicly_accessible    = false

  backup_retention_period = var.point_in_time_days
  backup_window           = "03:30-04:00"
  maintenance_window      = "sun:04:30-sun:05:00"
  copy_tags_to_snapshot   = true
  snapshot_identifier     = var.restore_snapshot

  deletion_protection       = var.protect
  skip_final_snapshot       = !var.protect
  delete_automated_backups  = !var.protect
  final_snapshot_identifier = "${local.name}-final-${formatdate("YYYYMMDDhhmmss", timestamp())}"
  apply_immediately         = true

  enabled_cloudwatch_logs_exports = ["postgresql"]

  tags = var.daily_backup ? { Backup = "daily" } : {}

  lifecycle {
    # Both matter only at creation. Without this, dropping the restore setting after a recovery
    # would replace the recovered database with an empty one.
    ignore_changes = [snapshot_identifier, final_snapshot_identifier]
  }

  depends_on = [aws_cloudwatch_log_group.database]
}

# Created first, so RDS doesn't make one that is kept forever.
resource "aws_cloudwatch_log_group" "database" {
  name              = "/aws/rds/instance/${local.name}/postgresql"
  retention_in_days = 14
}
