# bootstrap/main.tf

provider "aws" {
  region = "eu-central-1" # Primary Region
}

provider "aws" {
  alias  = "west"
  region = "eu-west-1"    # Secondary Region for Disaster Recovery
}

# ---------------------------------------------------------------------------------------------------------------------
# 1. ENCRYPTION & SECURITY (KMS)
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_kms_key" "terraform_kms_key" {
  description             = "KMS key for Terraform state encryption and locking"
  deletion_window_in_days = 10
  enable_key_rotation     = true # Security best practice to rotate keys automatically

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
# 2. REMOTE STATE STORAGE (S3 BUCKETS)
# ---------------------------------------------------------------------------------------------------------------------

# Primary S3 Bucket
resource "aws_s3_bucket" "terraform_state" {
  bucket        = "my-unique-terraform-state-bucket-2026"
  force_destroy = true # Allows deletion of the bucket even if it contains files (Use with caution)

  tags = {
    Name        = "Terraform State Storage"
    Environment = "Bootstrap"
  }
}
# 1. Dedicated Bucket to store Access Logs
resource "aws_s3_bucket" "log_bucket" {
  bucket        = "my-terraform-access-logs-2026"
  force_destroy = true

  tags = {
    Name        = "S3 Access Logs"
    Environment = "Bootstrap"
  }
}

# 2. Ownership Controls for the Log Bucket
resource "aws_s3_bucket_ownership_controls" "log_bucket_oc" {
  bucket = aws_s3_bucket.log_bucket.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# 3. Enable Access Logging for the Primary State Bucket
resource "aws_s3_bucket_logging" "state_bucket_logging" {
  # The bucket you want to monitor
  bucket = aws_s3_bucket.terraform_state.id

  # The bucket where logs will be stored
  target_bucket = aws_s3_bucket.log_bucket.id
  target_prefix = "state-bucket-access-logs/"
}


# Replica S3 Bucket (In a different region)
resource "aws_s3_bucket" "terraform_state_replica" {
  provider      = aws.west
  bucket        = "my-unique-terraform-state-bucket-2026-replica"
  force_destroy = true

  tags = {
    Name        = "Terraform State Replica"
    Environment = "Bootstrap"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 3. S3 CONFIGURATIONS (MODERN DECOUPLED RESOURCES)
# ---------------------------------------------------------------------------------------------------------------------

# Enable Versioning (Mandatory for Replication and State Recovery)
resource "aws_s3_bucket_versioning" "primary" {
  bucket = aws_s3_bucket.terraform_state.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_versioning" "replica" {
  provider = aws.west
  bucket   = aws_s3_bucket.terraform_state_replica.id
  versioning_configuration {
    status = "Enabled"
  }
}

# Cross-Region Replication Configuration
resource "aws_s3_bucket_replication_configuration" "state_rep" {
  # Must wait for versioning to be enabled on both buckets
  depends_on = [aws_s3_bucket_versioning.primary, aws_s3_bucket_versioning.replica]

  role   = aws_iam_role.replication.arn
  bucket = aws_s3_bucket.terraform_state.id

  rule {
    id     = "state-replication-rule"
    status = "Enabled"

    filter {
      prefix = "foo" # Replicates objects with this prefix; leave empty for all objects
    }

    destination {
      bucket        = aws_s3_bucket.terraform_state_replica.arn
      storage_class = "STANDARD"
    }
  }
}

# Ownership Controls (Disabling ACLs - Best Practice)
resource "aws_s3_bucket_ownership_controls" "state_bucket_oc" {
  bucket = aws_s3_bucket.terraform_state.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Server-Side Encryption (SSE)
resource "aws_s3_bucket_server_side_encryption_configuration" "state_crypto" {
  bucket = aws_s3_bucket.terraform_state.id

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.terraform_kms_key.arn
      sse_algorithm     = "aws:kms"
    }
  }
}

# Lifecycle Management for Cost Optimization and Cleanup
resource "aws_s3_bucket_lifecycle_configuration" "state_lifecycle" {
  bucket = aws_s3_bucket.terraform_state.id

  rule {
    id     = "log-management-and-cleanup"
    status = "Enabled"

    # Automatically clean up failed multipart uploads after 7 days
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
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
# 4. STATE LOCKING (DYNAMODB)
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_dynamodb_table" "terraform_locks" {
  name         = "terraform-lock-table"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  # Disaster Recovery: Continuous backups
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
# ---------------------------------------------------------------------------------------------------------------------
# 1. MONITORING & NOTIFICATIONS (SNS)
# ---------------------------------------------------------------------------------------------------------------------

# SNS Topic to receive notifications for S3 bucket events
resource "aws_sns_topic" "s3_event_alerts" {
  name              = "s3-bucket-event-alerts"
  

}

# Policy allowing S3 service to publish events to the SNS topic
resource "aws_sns_topic_policy" "s3_sns_policy" {
  arn = aws_sns_topic.s3_event_alerts.arn

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "s3.amazonaws.com"
        }
        Action   = "SNS:Publish"
        Resource = aws_sns_topic.s3_event_alerts.arn
        Condition = {
          ArnLike = {
            "aws:SourceArn" = aws_s3_bucket.terraform_state.arn
          }
        }
      }
    ]
  })
}

# ---------------------------------------------------------------------------------------------------------------------
# 2. S3 EVENT NOTIFICATION CONFIGURATION
# ---------------------------------------------------------------------------------------------------------------------

# Enabling notifications to satisfy CKV2_AWS_62 compliance
resource "aws_s3_bucket_notification" "state_bucket_notification" {
  bucket = aws_s3_bucket.terraform_state.id

  topic {
    topic_arn     = aws_sns_topic.s3_event_alerts.arn
    events        = ["s3:ObjectCreated:*", "s3:ObjectRemoved:*"]
    
    # Optional: Filter to monitor specific directories or file types
    # filter_prefix = "logs/" 
  }

  # Ensure policy is attached before S3 attempts to verify the notification destination
  depends_on = [aws_sns_topic_policy.s3_sns_policy]
}

# ---------------------------------------------------------------------------------------------------------------------
# 3. EMAIL SUBSCRIPTION
# ---------------------------------------------------------------------------------------------------------------------

# Alerting via email for real-time monitoring
resource "aws_sns_topic_subscription" "admin_alert_email" {
  topic_arn = aws_sns_topic.s3_event_alerts.arn
  protocol  = "email"
  endpoint  = "your-professional-email@example.com" # Replace with your actual email
}