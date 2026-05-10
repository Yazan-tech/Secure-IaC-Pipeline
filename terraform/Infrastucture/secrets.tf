data "aws_secretsmanager_secret" "db" {
  name = "rds-db-secret"
}

data "aws_secretsmanager_secret_version" "db_secret" {
  secret_id = data.aws_secretsmanager_secret.db.id
}

locals {
  db_credentials = jsondecode(
    data.aws_secretsmanager_secret_version.db_secret.secret_string
  )
}