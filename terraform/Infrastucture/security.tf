# infrastructure/security.tf

# ---------------------------------------------------------------------------------------------------------------------
# 1. IAM ROLE & INSTANCE PROFILE
# ---------------------------------------------------------------------------------------------------------------------

# IAM Role for EC2 instances to interact with AWS services
resource "aws_iam_role" "ec2_role" {
  name = "EC2AppRole"
  
  # Policy allowing EC2 service to assume this role
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

# IAM Policy Attachment: Security Best Practice
# Replaced 'AmazonS3FullAccess' with 'AmazonS3ReadOnlyAccess' to follow Least Privilege principle
resource "aws_iam_role_policy_attachment" "s3_access" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess" 
}

# Instance Profile used to attach the IAM Role to EC2 instances
resource "aws_iam_instance_profile" "ec2_profile" {
  name = "EC2-Profile-2026"
  role = aws_iam_role.ec2_role.name
}

# ---------------------------------------------------------------------------------------------------------------------
# 2. EC2 SECURITY GROUP
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_security_group" "ec2_sg" {
  name        = "ec2-application-sg"
  vpc_id      = aws_vpc.main.id
  description = "Security group for application EC2 instances managing SSH and outbound traffic"

  tags = {
    Name        = "ec2-app-sg"
    Environment = "Production"
  }
}

# Standalone rule for SSH Ingress
resource "aws_security_group_rule" "ec2_ssh_ingress" {
  type              = "ingress"
  description       = "Allow SSH access from restricted IPs provided by GitHub Actions"
  from_port         = 22
  to_port           = 22
  protocol          = "tcp"
  cidr_blocks       = var.allowed_ssh_ips
  security_group_id = aws_security_group.ec2_sg.id
}

# Standalone rule for Egress (Outbound)
resource "aws_security_group_rule" "ec2_egress" {
  type              = "egress"
  description       = "Allow outbound traffic only to specific destination CIDRs"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  cidr_blocks       = var.allowed_ssh_ips
  security_group_id = aws_security_group.ec2_sg.id
}

# ---------------------------------------------------------------------------------------------------------------------
# 3. RDS SECURITY GROUP
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_security_group" "rds_sg" {
  name        = "rds-database-sg"
  vpc_id      = aws_vpc.main.id
  description = "Security group for RDS database restricting access to the EC2 application layer"

  tags = {
    Name        = "rds-db-sg"
    Environment = "Production"
  }
}

# Standalone rule for Database Ingress
resource "aws_security_group_rule" "rds_mysql_ingress" {
  type                     = "ingress"
  description              = "Allow MySQL connection on port 3306 exclusively from the EC2 security group"
  from_port                = 3306
  to_port                  = 3306
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.ec2_sg.id # Linking to the EC2 SG ID
  security_group_id        = aws_security_group.rds_sg.id
}
# 1. IAM Role للنسخ الاحتياطي
resource "aws_iam_role" "replication" {
  name = "s3-replication-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = { Service = "s3.amazonaws.com" }
    }]
  })
}

# إضافة الـ Role اللازمة للنسخ
resource "aws_iam_role" "replication" {
  name = "tf-s3-replication-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = { Service = "s3.amazonaws.com" }
    }]
  })
}

# ربط الـ Policy بالـ Role (تأكد من تغيير الأسماء لتطابق باكتاتك)
resource "aws_iam_role_policy" "replication" {
  name = "tf-s3-replication-policy"
  role = aws_iam_role.replication.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action   = ["s3:GetReplicationConfiguration", "s3:ListBucket"]
        Effect   = "Allow"
        Resource = [aws_s3_bucket.terraform_state.arn]
      },
      {
        Action   = ["s3:GetObjectVersionForReplication", "s3:GetObjectVersionAcl"]
        Effect   = "Allow"
        Resource = ["${aws_s3_bucket.terraform_state.arn}/*"]
      },
      {
        Action   = ["s3:ReplicateObject", "s3:ReplicateDelete"]
        Effect   = "Allow"
        Resource = ["${aws_s3_bucket.terraform_state_replica.arn}/*"]
      }
    ]
  })
}

# تفعيل الإعداد على الباكيت الأساسي
resource "aws_s3_bucket_replication_configuration" "state_rep" {
  depends_on = [aws_s3_bucket_versioning.versioning]
  role       = aws_iam_role.replication.arn
  bucket     = aws_s3_bucket.terraform_state.id

  rule {
    id     = "replicate-all"
    status = "Enabled"
    destination {
      bucket        = aws_s3_bucket.terraform_state_replica.arn
      storage_class = "STANDARD"
    }
  }
}

resource "aws_iam_role_policy_attachment" "replication" {
  role       = aws_iam_role.replication.name
  policy_arn = aws_iam_policy.replication.arn
}

# 2. إعداد الـ Replication الفعلي
resource "aws_s3_bucket_replication_configuration" "replication" {
  depends_on = [aws_s3_bucket_versioning.versioning]

  role   = aws_iam_role.replication.arn
  bucket = aws_s3_bucket.terraform_state.id

  rule {
    id     = "state-replication-rule"
    status = "Enabled"

    destination {
      bucket        = aws_s3_bucket.terraform_state_replica.arn
      storage_class = "STANDARD"
    }
  }
}