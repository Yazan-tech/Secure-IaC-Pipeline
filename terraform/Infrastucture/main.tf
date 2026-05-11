resource "aws_instance" "app" {
  ami                  = "ami-0faab6bdbac9486fb" # Ubuntu 24.04
  instance_type        = var.instance_type
  subnet_id            = aws_subnet.public.id
  iam_instance_profile = aws_iam_instance_profile.ec2_profile.name
  vpc_security_group_ids = [aws_security_group.ec2_sg.id]
  ebs_optimized = true
  monitoring = true
  root_block_device {
       encrypted     = true
  }
  metadata_options {
      http_endpoint = "enabled"
      http_tokens   = "required"
 }
  
  #This line has the key connection
  key_name = "github-actions-key"

  tags = { Name = "AppServer-EC2" }
}

# (RDS)
resource "aws_db_subnet_group" "rds_sub" {
  name       = "rds-group"
  subnet_ids = [aws_subnet.private_1.id, aws_subnet.private_2.id]
}


resource "aws_db_instance" "db" {
  allocated_storage      = 20
  engine                 = "mysql"
  instance_class         = "db.t3.micro"
  db_subnet_group_name   = aws_db_subnet_group.rds_sub.name
  vpc_security_group_ids = [aws_security_group.rds_sg.id]
  username = local.db_credentials.username
  password = local.db_credentials.password
  skip_final_snapshot    = true

  auto_minor_version_upgrade = true
  monitoring_interval = 60
  monitoring_role_arn = aws_iam_role.rds_monitoring.arn
  storage_encrypted    = true
  multi_az             = true
  iam_database_authentication_enabled = true
  deletion_protection  = true
  enabled_cloudwatch_logs_exports = ["general", "error", "slowquery"]
  copy_tags_to_snapshot     = true
}