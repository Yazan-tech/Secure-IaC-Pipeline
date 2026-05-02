# bootstrap/main.tf

provider "aws" {
  region = "eu-central-1"
}

# 1. Encryption Key Resource (KMS Key)
# This key is used to encrypt Terraform State files, DynamoDB tables, and SNS topics.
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

# 2. Remote State Storage (S3 Bucket)
resource "aws_s3_bucket" "terraform_state" {
  bucket        = "my-unique-terraform-state-bucket-2026" # Ensure global uniqueness
  force_destroy = true 

  tags = {
    Name        = "Terraform State Storage"
    Environment = "Bootstrap"
  }
}

resource "aws_s3_bucket_versioning" "enabled" {
  bucket = aws_s3_bucket.terraform_state.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state_crypto" {
  bucket = aws_s3_bucket.terraform_state.id

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.terraform_kms_key.arn
      sse_algorithm     = "aws:kms"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "public_block" {
  bucket                  = aws_s3_bucket.terraform_state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# 3. State Locking Mechanism (DynamoDB Table)
resource "aws_dynamodb_table" "terraform_locks" {
  name         = "terraform-lock-table"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  # Enables continuous backups and point-in-time recovery for disaster recovery
  point_in_time_recovery {
    enabled = true
  }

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

# 4. Monitoring & Notifications (SNS)
resource "aws_sns_topic" "bucket_notifications" {
  name              = "s3-bucket-logging-notifications"
  kms_master_key_id = aws_kms_key.terraform_kms_key.id # Encrypting the SNS topic
}

# SNS Topic Policy to allow S3 to publish messages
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

# S3 Bucket Notification Configuration
resource "aws_s3_bucket_notification" "bucket_notification" {
  bucket = aws_s3_bucket.terraform_state.id

  topic {
    topic_arn     = aws_sns_topic.bucket_notifications.arn
    events        = ["s3:ObjectCreated:*"]
    filter_prefix = "logs/" 
  }

  depends_on = [aws_sns_topic_policy.default]
}

# 5. Email Subscription for Notifications
resource "aws_sns_topic_subscription" "email_target" {
  topic_arn = aws_sns_topic.bucket_notifications.arn
  protocol  = "email"
  endpoint  = "your-professional-email@example.com" # Replace with your email
}