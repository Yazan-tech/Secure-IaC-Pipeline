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

# الباكيت الأساسي
resource "aws_s3_bucket" "terraform_state" {
  bucket        = "tf-state-secure-pipeline-2026-yazan-alsadeh"
  force_destroy = true 
}

# باكيت السجلات للمنطقة الأساسية
resource "aws_s3_bucket" "log_bucket" {
  # checkov:skip=CKV_AWS_144: Logging bucket doesn't need replication
  bucket        = "tf-logs-central-2026-yazan-alsadeh"
  force_destroy = true
}

# الباكيت الاحتياطي (Replica)
resource "aws_s3_bucket" "terraform_state_replica" {
  # checkov:skip=CKV_AWS_144: This is the destination bucket for replication
  provider      = aws.west
  bucket        = "tf-state-replica-west-2026-yazan-alsadeh"
  force_destroy = true
}

# باكيت السجلات للمنطقة الثانية
resource "aws_s3_bucket" "log_bucket_west" {
  # checkov:skip=CKV_AWS_144: Logging bucket doesn't need replication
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
# 5. REPLICATION CONFIGURATION (حل CKV_AWS_144 للباكيت الأساسي)
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_iam_role" "replication_role" {
  name = "s3-replication-role-yazan"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{ Action = "sts:AssumeRole", Effect = "Allow", Principal = { Service = "s3.amazonaws.com" } }]
  })
}

resource "aws_iam_policy" "replication_policy" {
  name = "s3-replication-policy-yazan"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Action = ["s3:GetReplicationConfiguration", "s3:ListBucket"], Effect = "Allow", Resource = [aws_s3_bucket.terraform_state.arn] },
      { Action = ["s3:GetObjectVersionForReplication", "s3:GetObjectVersionAcl"], Effect = "Allow", Resource = ["${aws_s3_bucket.terraform_state.arn}/*"] },
      { Action = ["s3:ReplicateObject", "s3:ReplicateDelete"], Effect = "Allow", Resource = ["${aws_s3_bucket.terraform_state_replica.arn}/*"] }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "replication_attach" {
  role       = aws_iam_role.replication_role.name
  policy_arn = aws_iam_policy.replication_policy.arn
}

resource "aws_s3_bucket_replication_configuration" "state_rep" {
  depends_on = [aws_s3_bucket_versioning.versioning]
  role       = aws_iam_role.replication_role.arn
  bucket     = aws_s3_bucket.terraform_state.id
  rule {
    id = "replicate-all"
    status = "Enabled"
    destination {
      bucket        = aws_s3_bucket.terraform_state_replica.arn
      storage_class = "STANDARD"
    }
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 6. COMPLIANCE LOOPS (حلقات لضمان تطبيق القواعد على كل الباكتات)
# ---------------------------------------------------------------------------------------------------------------------
locals {
  central_buckets = { primary = aws_s3_bucket.terraform_state.id, log = aws_s3_bucket.log_bucket.id }
  west_buckets    = { replica = aws_s3_bucket.terraform_state_replica.id, log_w = aws_s3_bucket.log_bucket_west.id }
  all_buckets     = merge(local.central_buckets, local.west_buckets)
}

# Block Public Access
resource "aws_s3_bucket_public_access_block" "public_block" {
  for_each = local.all_buckets
  bucket   = each.value
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Versioning
resource "aws_s3_bucket_versioning" "versioning" {
  for_each = local.all_buckets
  bucket   = each.value
  versioning_configuration { status = "Enabled" }
}

# Lifecycle Configuration (حل CKV2_AWS_61)
# Lifecycle Configuration (Fixes CKV2_AWS_61 & CKV_AWS_300)
resource "aws_s3_bucket_lifecycle_configuration" "lifecycle" {
  for_each = local.all_buckets
  bucket   = each.value

  rule {
    id     = "auto-cleanup"
    status = "Enabled"

    # حذف الملفات بعد 90 يوم
    expiration {
      days = 90
    }

    # تنظيف أجزاء الملفات التي لم يكتمل رفعها بعد 7 أيام (حل مشكلة CKV_AWS_300)
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# Event Notifications (حل CKV2_AWS_62)
resource "aws_s3_bucket_notification" "events" {
  for_each = local.all_buckets
  bucket   = each.value
  topic {
    topic_arn = aws_sns_topic.s3_event_alerts.arn
    events    = ["s3:ObjectCreated:*", "s3:ObjectRemoved:*"]
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 7. MONITORING & DYNAMODB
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
      Effect = "Allow", Principal = { Service = "s3.amazonaws.com" }, Action = "SNS:Publish", Resource = aws_sns_topic.s3_event_alerts.arn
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
    enabled = true
     kms_key_arn = aws_kms_key.terraform_kms_key.arn 
     }
}

# ---------------------------------------------------------------------------------------------------------------------
# 8. ENCRYPTION CONFIG (حل نهائي للتشفير)
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_s3_bucket_server_side_encryption_configuration" "central_enc" {
  for_each = local.central_buckets
  bucket   = each.value

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.terraform_kms_key.arn
      sse_algorithm     = "aws:kms"
    }
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "west_enc1" {
  provider = aws.west
  for_each = local.west_buckets
  bucket   = each.value

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.replica_kms_key.arn
      sse_algorithm     = "aws:kms"
    }
  }
}