# infrastructure/security.tf

# ---------------------------------------------------------------------------------------------------------------------
# 1. IAM ROLE FOR EC2
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_iam_role" "ec2_role" {
  name = "EC2AppRole"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
    }]
  })

  tags = {
    Name = "ec2-app-role"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 2. IAM POLICY ATTACHMENT (LEAST PRIVILEGE)
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_iam_role_policy_attachment" "s3_readonly_access" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"
}

# ---------------------------------------------------------------------------------------------------------------------
# 3. IAM INSTANCE PROFILE
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_iam_instance_profile" "ec2_profile" {
  name = "EC2-Profile-2026"
  role = aws_iam_role.ec2_role.name
}

# ---------------------------------------------------------------------------------------------------------------------
# 4. EC2 SECURITY GROUP
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_security_group" "ec2_sg" {
  name        = "ec2-application-sg"
  description = "Security group for EC2 application servers"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name        = "ec2-app-sg"
    Environment = "Production"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 6. HTTP INGRESS RULE
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_security_group_rule" "ec2_http_ingress" {
  #checkov:skip=CKV_AWS_260:Public HTTP access is intentionally allowed for web application access

  type              = "ingress"
  description       = "Allow HTTP traffic"
  from_port         = 80
  to_port           = 80
  protocol          = "tcp"

  cidr_blocks = ["0.0.0.0/0"]

  security_group_id = aws_security_group.ec2_sg.id
}

# ---------------------------------------------------------------------------------------------------------------------
# 7. HTTPS INGRESS RULE
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_security_group_rule" "ec2_https_ingress" {
  type              = "ingress"
  description       = "Allow HTTPS traffic"
  from_port         = 443
  to_port           = 443
  protocol          = "tcp"

  cidr_blocks = ["0.0.0.0/0"]

  security_group_id = aws_security_group.ec2_sg.id
}

# ---------------------------------------------------------------------------------------------------------------------
# 8. EGRESS RULE
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_security_group_rule" "ec2_egress" {
  #checkov:skip=CKV_AWS_382:Outbound internet access is required for EC2 updates and package downloads

  type              = "egress"
  description       = "Allow outbound internet access"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"

  cidr_blocks = ["0.0.0.0/0"]

  security_group_id = aws_security_group.ec2_sg.id
}
# ---------------------------------------------------------------------------------------------------------------------
#  SSH SECURITY GROUP
# ---------------------------------------------------------------------------------------------------------------------


resource "aws_security_group" "ec2_sg" {
  name = "ec2-ssh-security-group"
  description = "Security group for EC2 instances allowing SSH"
  vpc_id      = aws_vpc.main.id 
  ingress {
   from_port = 22
   to_port = 22
   protocol = "tcp"
   cidr_blocks = [var.runner_ip]
   description = "Allow SSH from GitHub Actions Runner"
  }
  egress {
  from_port = 0
  to_port = 0
  protocol = "-1"
  cidr_blocks = ["0.0.0.0/0"]
  description = "Allow all outbound traffic"
  }
  tags = {
    Name = "ec2-ssh-security-group"
   }
 }
# ---------------------------------------------------------------------------------------------------------------------
# 9. RDS SECURITY GROUP
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_security_group" "rds_sg" {
  name        = "rds-database-sg"
  description = "Security group for RDS database"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name        = "rds-db-sg"
    Environment = "Production"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 10. MYSQL INGRESS FROM EC2 ONLY
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_security_group_rule" "rds_mysql_ingress" {
  type                     = "ingress"
  description              = "Allow MySQL access only from EC2 application layer"
  from_port                = 3306
  to_port                  = 3306
  protocol                 = "tcp"

  source_security_group_id = aws_security_group.ec2_sg.id
  security_group_id        = aws_security_group.rds_sg.id
}

# ---------------------------------------------------------------------------------------------------------------------
# 11. OPTIONAL RDS EGRESS
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_security_group_rule" "rds_egress" {
  #checkov:skip=CKV_AWS_382:RDS outbound access is intentionally enabled

  type              = "egress"
  description       = "Allow outbound traffic from RDS"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"

  cidr_blocks = ["0.0.0.0/0"]

  security_group_id = aws_security_group.rds_sg.id
}

# ---------------------------------------------------------------------------------------------------------------------
# 12. IAM ROLE FOR RDS MONITORING
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_iam_role" "rds_monitoring" {
  name = "rds-monitoring-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "monitoring.rds.amazonaws.com"
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "rds-monitoring-role-2" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# ---------------------------------------------------------------------------------------------------------------------
# 13. KMS KEY FOR CLOUDWATCH LOGS (RENAMED TO AVOID CONFLICT)
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_kms_key" "cloudwatch_logs" {
  description             = "KMS key for CloudWatch Logs"
  deletion_window_in_days = 7
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [

      {
        Sid    = "AllowRootAccount"
        Effect = "Allow"

        Principal = {
          AWS = "arn:aws:iam::583067667495:root"
        }

        Action   = "kms:*"
        Resource = "*"
      },

      {
        Sid    = "AllowGithubActionsRole"
        Effect = "Allow"

        Principal = {
          AWS = "arn:aws:iam::583067667495:role/github-to-aws-ocid"
        }

        Action = [
          "kms:DescribeKey",
          "kms:GetKeyPolicy",
          "kms:PutKeyPolicy",
          "kms:GetKeyRotationStatus",
          "kms:EnableKeyRotation",
          "kms:DisableKeyRotation",
          "kms:CreateAlias",
          "kms:DeleteAlias",
          "kms:ScheduleKeyDeletion",
          "kms:CancelKeyDeletion",
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:GenerateDataKey*",
          "kms:ReEncrypt*"
        ]

        Resource = "*"
      }
    ]
  })
}

data "aws_caller_identity" "current" {}
resource "aws_iam_policy" "github_actions_kms" {
  name        = "github-actions-kms-access"
  description = "Allow GitHub Actions to manage KMS keys"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "kms:GetKeyRotationStatus",
          "kms:DescribeKey",
          "kms:ListResourceTags",
          "kms:GetKeyPolicy",
          "kms:PutKeyPolicy",
          "kms:EnableKeyRotation",
          "kms:DisableKeyRotation",
          "kms:CreateAlias",
          "kms:DeleteAlias",
          "kms:ScheduleKeyDeletion",
          "kms:CancelKeyDeletion",
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:GenerateDataKey*",
          "kms:ReEncrypt*"
        ]
        Resource = "arn:aws:kms:eu-central-1:583067667495:key/*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "github_actions_kms" {
  role       = "github-to-aws-ocid"
  policy_arn = aws_iam_policy.github_actions_kms.arn
}
resource "aws_kms_alias" "cloudwatch_logs" {
  name          = "alias/cloudwatch-logs-new"
  target_key_id = aws_kms_key.cloudwatch_logs.key_id
}