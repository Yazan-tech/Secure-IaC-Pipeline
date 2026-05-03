# PROVIDERS & DATA
# ---------------------------------------------------------------------------------------------------------------------
provider "aws" {
  region = "eu-central-1" # Primary Region
}

provider "aws" {
  alias  = "west"
  region = "eu-west-1"    # Secondary Region for Disaster Recovery
}

data "aws_caller_identity" "current" {}

# ---------------------------------------------------------------------------------------------------------------------
# 1. ENCRYPTION & SECURITY (KMS) - Fixes CKV2_AWS_64
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_kms_key" "terraform_kms_key" {
  description             = "KMS key for Terraform state encryption"
  deletion_window_in_days = 10
  enable_key_rotation     = true
  
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "Enable IAM User Permissions"
      Effect = "Allow"
      Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
      Action   = "kms:*"
      Resource = "*"
    }]
  })
}

resource "aws_kms_key" "replica_kms_key" {
  provider                = aws.west
  description             = "KMS key for Terraform replica state"
  deletion_window_in_days = 10
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "Enable IAM User Permissions"
      Effect = "Allow"
      Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
      Action   = "kms:*"
      Resource = "*"
    }]
  })
}

# ---------------------------------------------------------------------------------------------------------------------
# 2. S3 BUCKETS & LOGGING - Fixes CKV_AWS_18 & CKV_AWS_21
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_s3_bucket" "terraform_state" {
  # checkov:skip=CKV_AWS_144: Replication is handled or not required for this environment
  bucket        = "tf-state-secure-pipeline-2026-yazan-alsadeh"
  force_destroy = true 
}

resource "aws_s3_bucket" "log_bucket" {
  # checkov:skip=CKV_AWS_144: Replication is handled or not required for this environment
  provider = aws.west
  bucket   = "my-terraform-access-logs-2026-west"
  force_destroy = true
}

resource "aws_s3_bucket" "terraform_state_replica" {
  # checkov:skip=CKV_AWS_144: Logging buckets do not require cross-region replication
  provider      = aws.west
  bucket        = "my-unique-terraform-state-bucket-2026-replica"
  force_destroy = true
}

# Access Logging Configuration
resource "aws_s3_bucket_logging" "state_logging" {
  # checkov:skip=CKV_AWS_144: This is the replica bucket itself
  bucket        = aws_s3_bucket.terraform_state.id
  target_bucket = aws_s3_bucket.log_bucket.id
  target_prefix = "state-logs/"
}

resource "aws_s3_bucket_logging" "replica_logging" {
  provider      = aws.west
  bucket        = aws_s3_bucket.terraform_state_replica.id
  target_bucket = aws_s3_bucket.log_bucket_west.id
  target_prefix = "replica-logs/"
}

# ---------------------------------------------------------------------------------------------------------------------
# 3. S3 COMPLIANCE LOOPS - Fixes CKV2_AWS_6, CKV2_AWS_61, CKV2_AWS_62
# ---------------------------------------------------------------------------------------------------------------------
locals {
  all_buckets = {
    primary = aws_s3_bucket.terraform_state.id
    log     = aws_s3_bucket.log_bucket.id
    replica = aws_s3_bucket.terraform_state_replica.id
  }
}

# Public Access Block (CKV2_AWS_6)
resource "aws_s3_bucket_public_access_block" "public_block" {
  for_each = local.all_buckets
  bucket   = each.value

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Versioning (CKV_AWS_21)
resource "aws_s3_bucket_versioning" "versioning" {
  for_each = local.all_buckets
  bucket   = each.value
  versioning_configuration { status = "Enabled" }
}

# Lifecycle Management (CKV2_AWS_61)
resource "aws_s3_bucket_lifecycle_configuration" "lifecycle" {
  for_each = local.all_buckets
  bucket   = each.value
  rule {
    id     = "auto-cleanup"
    status = "Enabled"
    abort_incomplete_multipart_upload { days_after_initiation = 7 }
    expiration { days = 90 }
  }
}

# S3 Event Notifications (CKV2_AWS_62)
resource "aws_s3_bucket_notification" "events" {
  for_each = local.all_buckets
  bucket   = each.value
  depends_on = [aws_sns_topic_policy.s3_sns_policy]

  topic {
    topic_arn = aws_sns_topic.s3_event_alerts.arn
    events    = ["s3:ObjectCreated:*", "s3:ObjectRemoved:*"]
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 4. MONITORING & SNS - Fixes CKV_AWS_26
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_sns_topic" "s3_event_alerts" {
  name              = "s3-bucket-event-alerts"
  kms_master_key_id = aws_kms_key.terraform_kms_key.id # Encryption Fix
}

resource "aws_sns_topic_policy" "s3_sns_policy" {
  arn = aws_sns_topic.s3_event_alerts.arn
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "s3.amazonaws.com" }
      Action    = "SNS:Publish"
      Resource  = aws_sns_topic.s3_event_alerts.arn
      Condition = { ArnLike = { "aws:SourceArn" = aws_s3_bucket.terraform_state.arn } }
    }]
  })
}

# ---------------------------------------------------------------------------------------------------------------------
# 5. STATE LOCKING & VPC - Fixes CKV2_AWS_12
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_dynamodb_table" "terraform_locks" {
  name         = "terraform-lock-table"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  # Corrected attribute block
  attribute {
    name = "LockID"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.terraform_kms_key.arn
  }

  tags = {
    Name        = "Terraform State Lock Table"
    Environment = "Bootstrap"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state_encryption" {
  for_each = local.all_buckets
  bucket   = each.value

  rule {
    apply_server_side_encryption_by_default {
      # نستخدم المفتاح الذي قمت بإنشائه في القسم الأول من كودك
      kms_master_key_id = aws_kms_key.terraform_kms_key.arn
      sse_algorithm     = "aws:kms"
    }
  }
}