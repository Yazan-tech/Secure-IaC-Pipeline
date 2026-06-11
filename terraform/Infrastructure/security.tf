# ============================================================
# 1. IAM ROLE FOR EC2
# ============================================================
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

# ============================================================
# 2. IAM POLICY ATTACHMENTS
# ============================================================
resource "aws_iam_role_policy_attachment" "s3_readonly_access" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"
}

resource "aws_iam_role_policy_attachment" "ssm_policy" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "cloudwatch_policy" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

# ============================================================
# 3. IAM INSTANCE PROFILE
# ============================================================
resource "aws_iam_instance_profile" "ec2_profile" {
  name = "EC2-Profile-2026"
  role = aws_iam_role.ec2_role.name
}

# ============================================================
# 4. VPC ENDPOINTS (PrivateLink) للاتصال الآمن بين EC2 و RDS
# ============================================================

# VPC Endpoint for RDS (Interface)
resource "aws_vpc_endpoint" "rds" {
  vpc_id              = aws_vpc.main.id
  service_name          = "com.amazonaws.${var.aws_region}.rds"
  vpc_endpoint_type     = "Interface"
  subnet_ids            = [aws_subnet.private_1.id, aws_subnet.private_2.id]
  security_group_ids    = [aws_security_group.vpc_endpoint_sg.id]
  private_dns_enabled   = true

  tags = {
    Name = "rds-vpc-endpoint"
  }
}

# VPC Endpoint for SSM (للإدارة الآمنة)
resource "aws_vpc_endpoint" "ssm" {
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.aws_region}.ssm"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [aws_subnet.private_1.id, aws_subnet.private_2.id]
  security_group_ids  = [aws_security_group.vpc_endpoint_sg.id]
  private_dns_enabled = true

  tags = {
    Name = "ssm-vpc-endpoint"
  }
}

# VPC Endpoint for CloudWatch Logs
resource "aws_vpc_endpoint" "logs" {
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.aws_region}.logs"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [aws_subnet.private_1.id, aws_subnet.private_2.id]
  security_group_ids  = [aws_security_group.vpc_endpoint_sg.id]
  private_dns_enabled = true

  tags = {
    Name = "logs-vpc-endpoint"
  }
}

# VPC Endpoint for S3 (Gateway )
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id]

  tags = {
    Name = "s3-vpc-endpoint"
  }
}

# Security Group for VPC Endpoints
resource "aws_security_group" "vpc_endpoint_sg" {
  name        = "vpc-endpoints-sg"
  description = "Security group for VPC Endpoints"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "vpc-endpoints-sg"
  }
}

# VPC Endpoints Ingress: 
resource "aws_security_group_rule" "vpc_endpoint_ingress" {
  type                     = "ingress"
  description              = "Allow HTTPS from EC2 only"
  from_port                = 443
  to_port                  = 443
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.ec2_sg.id
  security_group_id        = aws_security_group.vpc_endpoint_sg.id
}

# VPC Endpoints Egress: لا يحتاج egress إذا كان Interface type
# لكن للأمان نضيف قاعدة محدودة
resource "aws_security_group_rule" "vpc_endpoint_egress" {
  type              = "egress"
  description       = "Allow HTTPS outbound"
  from_port         = 443
  to_port           = 443
  protocol          = "tcp"
  cidr_blocks       = [aws_vpc.main.cidr_block]
  security_group_id = aws_security_group.vpc_endpoint_sg.id
}

# ============================================================
# 5. EC2 SECURITY GROUP 
# ============================================================
resource "aws_security_group" "ec2_sg" {
  name        = "ec2-application-sg"
  description = "Security group for EC2 application servers"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name        = "ec2-app-sg"
    Environment = "Production"
  }
}

# ============================================================
# 6. EC2 SECURITY GROUP RULES
# ============================================================

# HTTP ingress 
resource "aws_security_group_rule" "ec2_http_ingress" {
  type              = "ingress"
  description       = "Allow HTTP traffic"
  from_port         = 80
  to_port           = 80
  protocol          = "tcp"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.ec2_sg.id
}

# HTTPS ingress for secure communication
resource "aws_security_group_rule" "ec2_https_ingress" {
  type              = "ingress"
  description       = "Allow HTTPS traffic"
  from_port         = 443
  to_port           = 443
  protocol          = "tcp"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.ec2_sg.id
}

# Egress  just for important connections from VPC Endpoints
resource "aws_security_group_rule" "ec2_egress_https" {
  type              = "egress"
  description       = "Allow HTTPS to VPC Endpoints"
  from_port         = 443
  to_port           = 443
  protocol          = "tcp"
  cidr_blocks       = [aws_vpc.main.cidr_block]
  security_group_id = aws_security_group.ec2_sg.id
}

# Egress for MySQL to RDS (through VPC Endpoint)
resource "aws_security_group_rule" "ec2_egress_mysql" {
  type                     = "egress"
  description              = "Allow MySQL to RDS"
  from_port                = 3306
  to_port                  = 3306
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.rds_sg.id
  security_group_id        = aws_security_group.ec2_sg.id
}

# Egress for S3 (Gateway Endpoint)
resource "aws_security_group_rule" "ec2_egress_s3" {
  type              = "egress"
  description       = "Allow HTTPS to S3"
  from_port         = 443
  to_port           = 443
  protocol          = "tcp"
  prefix_list_ids   = [aws_vpc_endpoint.s3.prefix_list_id]
  security_group_id = aws_security_group.ec2_sg.id
}

# ============================================================
# 7. RDS SECURITY GROUP
# ============================================================
resource "aws_security_group" "rds_sg" {
  name        = "rds-database-sg"
  description = "Security group for RDS database"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name        = "rds-db-sg"
    Environment = "Production"
  }
}

# MySQL Ingress just through EC2 SG (through VPC Endpoint)
resource "aws_security_group_rule" "rds_mysql_ingress" {
  type                     = "ingress"
  description              = "Allow MySQL access only from EC2 application layer via VPC Endpoint"
  from_port                = 3306
  to_port                  = 3306
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.ec2_sg.id
  security_group_id        = aws_security_group.rds_sg.id
}

# RDS Egress  just for important connections from VPC Endpoints
resource "aws_security_group_rule" "rds_egress" {
  type              = "egress"
  description       = "Allow outbound only within VPC"
  from_port         = 3306
  to_port           = 3306
  protocol          = "tcp"
  cidr_blocks       = [aws_vpc.main.cidr_block]
  security_group_id = aws_security_group.rds_sg.id
}

# ============================================================
# 8. IAM ROLE FOR RDS MONITORING
# ============================================================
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

resource "aws_iam_role_policy_attachment" "rds_monitoring_policy" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# ============================================================
# 9. KMS KEY FOR CLOUDWATCH LOGS (Account ID dynamic)
# ============================================================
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
          AWS = "arn:aws:iam::${local.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "AllowGithubActionsRole"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${local.account_id}:role/github-to-aws-ocid"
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

resource "aws_kms_alias" "cloudwatch_logs" {
  name          = "alias/cloudwatch-logs-new"
  target_key_id = aws_kms_key.cloudwatch_logs.key_id
}

# ============================================================
# 10. IAM POLICY FOR GITHUB ACTIONS (Account ID dynamic)
# ============================================================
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
        Resource = "arn:aws:kms:${var.aws_region}:${local.account_id}:key/*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "github_actions_kms" {
  role       = "github-to-aws-ocid"
  policy_arn = aws_iam_policy.github_actions_kms.arn
}