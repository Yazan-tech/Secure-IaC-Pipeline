# bootstrap/main.tf

provider "aws" {
  region = "eu-central-1"
}

# ---------------------------------------------------------------------------------------------------------------------
# 1. ENCRYPTION KEY (KMS)
# This key secures the S3 bucket, DynamoDB table, and SNS notifications.
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_kms_key" "terraform_kms_key" {
  description             = "KMS key for Terraform state encryption and locking"
  deletion_window_in_days = 10
  enable_key_rotation     = true # Security best practice

  tags = {
    Name        = "terraform-state-key"
    Environment = "Bootstrap"
  }
}

resource "aws_kms_alias" "key_alias" {
  name          = "alias/terraform-bucket-key"
  target_key_id = aws_kms_key.terraform_kms_key.key_id
}

# ---------------------------------------------------------------------------------------------------------------------
# 2. REMOTE STATE STORAGE (S3 BUCKET)
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_s3_bucket" "terraform_state" {
  bucket        = "my-unique-terraform-state-bucket-2026" # Must be globally unique
  force_destroy = true 

  tags = {
    Name        = "Terraform State Storage"
    Environment = "Bootstrap"
  }
}

# Ownership and Access Control (Modern AWS approach)
resource "aws_s3_bucket_ownership_controls" "state_bucket_oc" {
  bucket = aws_s3_bucket.terraform_state.id
  rule {
    object_ownership = "BucketOwnerPreferred"
  }
}

resource "aws_s3_bucket_acl" "state_bucket_acl" {
  depends_on = [aws_s3_bucket_ownership_controls.state_bucket_oc]
  bucket     = aws_s3_bucket.terraform_state.id
  acl        = "private"
}

# Versioning for state recovery
resource "aws_s3_bucket_versioning" "enabled" {
  bucket = aws_s3_bucket.terraform_state.id
  versioning_configuration {
    status = "Enabled"
  }
}

# Server-Side Encryption (SSE) Configuration
resource "aws_s3_bucket_server_side_encryption_configuration" "state_crypto" {
  bucket = aws_s3_bucket.terraform_state.id

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.terraform_kms_key.arn
      sse_algorithm     = "aws:kms"
    }
  }
}

# Public Access Block (Security Hardening)
resource "aws_s3_bucket_public_access_block" "public_block" {
  bucket                  = aws_s3_bucket.terraform_state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Lifecycle Management for logs and cost optimization
resource "aws_s3_bucket_lifecycle_configuration" "state_lifecycle" {
  bucket = aws_s3_bucket.terraform_state.id

  rule {
    id     = "log-management"
    status = "Enabled"

    filter {
      prefix = "logs/" 
    }

    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }

    expiration {
      days = 90
    }
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 3. STATE LOCKING (DYNAMODB)
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_dynamodb_table" "terraform_locks" {
  name         = "terraform-lock-table"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  # Disaster Recovery: Point-in-time recovery
  point_in_time_recovery {
    enabled = true
  }

  # Encryption using our KMS key
  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.terraform_kms_key.arn
  }

  attribute {
    name = "LockID"
    type = "S"
  }

  tags = {
    Name        = "Terraform State Lock Table"
    Environment = "Bootstrap"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 4. MONITORING & ALERTS (SNS)
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_sns_topic" "bucket_notifications" {
  name              = "s3-bucket-logging-notifications"
  kms_master_key_id = aws_kms_key.terraform_kms_key.id
}

resource "aws_sns_topic_policy" "default" {
  arn = aws_sns_topic.bucket_notifications.arn

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "s3.amazonaws.com"
        }
        Action   = "SNS:Publish"
        Resource = aws_sns_topic.bucket_notifications.arn
        Condition = {
          ArnLike = {
            "aws:SourceArn" = aws_s3_bucket.terraform_state.arn
          }
        }
      }
    ]
  })
}

resource "aws_s3_bucket_notification" "bucket_notification" {
  bucket = aws_s3_bucket.terraform_state.id

  topic {
    topic_arn     = aws_sns_topic.bucket_notifications.arn
    events        = ["s3:ObjectCreated:*"]
    filter_prefix = "logs/" 
  }

  depends_on = [aws_sns_topic_policy.default]
}

# Email alert subscription
resource "aws_sns_topic_subscription" "email_target" {
  topic_arn = aws_sns_topic.bucket_notifications.arn
  protocol  = "email"
  endpoint  = "yazanalsadeh@outlook.com" 
  }