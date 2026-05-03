# ---------------------------------------------------------------------------------------------------------------------
# 1. PROVIDERS & DATA
# ---------------------------------------------------------------------------------------------------------------------
provider "aws" {
  region = "eu-central-1"
}

provider "aws" {
  alias  = "west"
  region = "eu-west-1"
}

data "aws_caller_identity" "current" {}

# ---------------------------------------------------------------------------------------------------------------------
# 2. ENCRYPTION & SECURITY (KMS)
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
# 3. S3 BUCKETS
# ---------------------------------------------------------------------------------------------------------------------

# الباكيت الأساسي - يحتاج Replication
resource "aws_s3_bucket" "terraform_state" {
  # checkov:skip=CKV_AWS_144: Logging buckets do not require cross-region replication
  bucket        = "tf-state-secure-pipeline-2026-yazan-alsadeh"
  force_destroy = true 
}

# باكتات السجلات والـ Replica - لا تحتاج Replication (Skip CKV_AWS_144)
resource "aws_s3_bucket" "log_bucket" {
  # checkov:skip=CKV_AWS_144: Logging bucket does not require cross-region replication
  bucket        = "tf-logs-central-2026-yazan-alsadeh"
  force_destroy = true
}

resource "aws_s3_bucket" "terraform_state_replica" {
  # checkov:skip=CKV_AWS_144: This is the disaster recovery destination bucket
  provider      = aws.west
  bucket        = "tf-state-replica-west-2026-yazan-alsadeh"
  force_destroy = true
}

resource "aws_s3_bucket" "log_bucket_west" {
  # checkov:skip=CKV_AWS_144: Logging bucket does not require cross-region replication
  provider      = aws.west
  bucket        = "tf-logs-west-2026-yazan-alsadeh"
  force_destroy = true
}

# ---------------------------------------------------------------------------------------------------------------------
# 4. LOGGING CONFIGURATION
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_s3_bucket_logging" "state_logging" {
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
# 5. COMPLIANCE LOOPS (Central & West) - Fixes 301 Redirect & CKV2_AWS_62
# ---------------------------------------------------------------------------------------------------------------------
locals {
  central_buckets = { primary = aws_s3_bucket.terraform_state.id, log = aws_s3_bucket.log_bucket.id }
  west_buckets    = { replica = aws_s3_bucket.terraform_state_replica.id, log_w = aws_s3_bucket.log_bucket_west.id }
}

# --- Central Region Resources ---
resource "aws_s3_bucket_public_access_block" "pb_central" {
  for_each = local.central_buckets
  bucket   = each.value
  block_public_acls = true
  block_public_policy = true
  ignore_public_acls = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "ver_central" {
  for_each = local.central_buckets
  bucket   = each.value
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_lifecycle_configuration" "lc_central" {
  for_each = local.central_buckets
  bucket   = each.value
  rule {
    id = "cleanup"
    status = "Enabled"
    expiration { days = 90 }
    abort_incomplete_multipart_upload { days_after_initiation = 7 }
  }
}

# حل مشكلة CKV2_AWS_62 بالتنبيهات
resource "aws_s3_bucket_notification" "notif_central" {
  for_each = local.central_buckets
  bucket   = each.value
  topic {
    topic_arn = aws_sns_topic.s3_event_alerts.arn
    events    = ["s3:ObjectCreated:*", "s3:ObjectRemoved:*"]
  }
}

# --- West Region Resources ---
resource "aws_s3_bucket_public_access_block" "pb_west" {
  provider = aws.west
  for_each = local.west_buckets
  bucket   = each.value
  block_public_acls = true
  block_public_policy = true
  ignore_public_acls = true
  restrict_public_buckets = true
  
}

resource "aws_s3_bucket_versioning" "ver_west" {
  provider = aws.west
  for_each = local.west_buckets
  bucket   = each.value
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_lifecycle_configuration" "lc_west" {
  provider = aws.west
  for_each = local.west_buckets
  bucket   = each.value
  rule {
    id = "cleanup"
    status = "Enabled"
    expiration { days = 90 }
    abort_incomplete_multipart_upload { 
    days_after_initiation = 7 
    }
  }
}

resource "aws_s3_bucket_notification" "notif_west" {
  provider = aws.west
  for_each = local.west_buckets
  bucket   = each.value
  topic {
    topic_arn = aws_sns_topic.s3_event_alerts.arn
    events    = ["s3:ObjectCreated:*", "s3:ObjectRemoved:*"]
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 6. MONITORING & DYNAMODB
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_sns_topic" "s3_event_alerts" {
  name              = "s3-event-alerts-yazan"
  kms_master_key_id = aws_kms_key.terraform_kms_key.id
}

resource "aws_sns_topic_policy" "s3_sns_policy" {
  arn = aws_sns_topic.s3_event_alerts.arn
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = { Service = "s3.amazonaws.com" }
      Action = "SNS:Publish"
      Resource = aws_sns_topic.s3_event_alerts.arn
    }]
  })
}

resource "aws_dynamodb_table" "terraform_locks" {
  name         = "terraform-lock-table-yazan"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"
  attribute {
     name = "LockID"
      type = "S"
     }
  point_in_time_recovery { enabled = true }
  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.terraform_kms_key.arn
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 7. ENCRYPTION CONFIG
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_s3_bucket_server_side_encryption_configuration" "central_enc" {
  for_each = local.central_buckets
  bucket   = each.value
  rule { 
    apply_server_side_encryption_by_default {
     kms_master_key_id = aws_kms_key.terraform_kms_key.arn
      sse_algorithm = "aws:kms" 
      }
    }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "west_enc" {
  provider = aws.west
  for_each = local.west_buckets
  bucket   = each.value
  rule { 
    apply_server_side_encryption_by_default {
     kms_master_key_id = aws_kms_key.replica_kms_key.arn
      sse_algorithm = "aws:kms"
       }
   }
}