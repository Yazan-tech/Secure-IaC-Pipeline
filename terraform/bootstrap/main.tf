# ---------------------------------------------------------------------------------------------------------------------
# 1. PROVIDERS & DATA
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
# 3. S3 BUCKETS & LOGGING
# ---------------------------------------------------------------------------------------------------------------------

# الباكيت الأساسي
resource "aws_s3_bucket" "terraform_state" {
  bucket        = "tf-state-secure-pipeline-2026-yazan-alsadeh"
  force_destroy = true 
}

# باكيت السجلات للمنطقة الأساسية (eu-central-1)
resource "aws_s3_bucket" "log_bucket" {
  bucket        = "tf-logs-central-2026-yazan-alsadeh"
  force_destroy = true
}

# الباكيت الاحتياطي في منطقة West
resource "aws_s3_bucket" "terraform_state_replica" {
  provider      = aws.west
  bucket        = "tf-state-replica-west-2026-yazan-alsadeh"
  force_destroy = true
}

# باكيت السجلات لمنطقة West (لحل مشكلة CrossLocationLoggingProhibitted)
resource "aws_s3_bucket" "log_bucket_west" {
  provider      = aws.west
  bucket        = "tf-logs-west-2026-yazan-alsadeh"
  force_destroy = true
}

# إعداد السجلات للباكيت الأساسي
resource "aws_s3_bucket_logging" "state_logging" {
  bucket        = aws_s3_bucket.terraform_state.id
  target_bucket = aws_s3_bucket.log_bucket.id
  target_prefix = "state-logs/"
}

# إعداد السجلات للباكيت الاحتياطي (يجب أن يكون الـ Target في نفس المنطقة)
resource "aws_s3_bucket_logging" "replica_logging" {
  provider      = aws.west
  bucket        = aws_s3_bucket.terraform_state_replica.id
  target_bucket = aws_s3_bucket.log_bucket_west.id
  target_prefix = "replica-logs/"
}

# ---------------------------------------------------------------------------------------------------------------------
# 4. S3 COMPLIANCE (Security & Encryption)
# ---------------------------------------------------------------------------------------------------------------------
locals {
  all_buckets_central = {
    primary = aws_s3_bucket.terraform_state.id
    log     = aws_s3_bucket.log_bucket.id
  }
  all_buckets_west = {
    replica  = aws_s3_bucket.terraform_state_replica.id
    log_west = aws_s3_bucket.log_bucket_west.id
  }
  # لعمليات الـ Block Access والـ Versioning
  merged_buckets = merge(local.all_buckets_central, local.all_buckets_west)
}

# منع الوصول العام (CKV2_AWS_6)
resource "aws_s3_bucket_public_access_block" "public_block" {
  for_each = local.merged_buckets
  bucket   = each.value

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# تفعيل الـ Versioning (CKV_AWS_21)
resource "aws_s3_bucket_versioning" "versioning" {
  for_each = local.merged_buckets
  bucket   = each.value
  versioning_configuration { status = "Enabled" }
}

# التشفير باستخدام KMS (CKV_AWS_145)
resource "aws_s3_bucket_server_side_encryption_configuration" "state_encryption" {
  for_each = local.all_buckets_central
  bucket   = each.value
  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.terraform_kms_key.arn
      sse_algorithm     = "aws:kms"
    }
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "replica_encryption" {
  provider = aws.west
  for_each = local.all_buckets_west
  bucket   = each.value
  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.replica_kms_key.arn
      sse_algorithm     = "aws:kms"
    }
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 5. MONITORING & STATE LOCKING
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_sns_topic" "s3_event_alerts" {
  name              = "s3-bucket-event-alerts"
  kms_master_key_id = aws_kms_key.terraform_kms_key.id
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

resource "aws_dynamodb_table" "terraform_locks" {
  name         = "terraform-lock-table"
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