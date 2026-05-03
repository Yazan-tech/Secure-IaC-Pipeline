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
# 2. ENCRYPTION (KMS)
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_kms_key" "terraform_kms_key" {
  description              = "KMS key for Terraform state encryption"
  deletion_window_in_days  = 10
  enable_key_rotation      = true
  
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

# الباكيت الأساسي - تم تغيير الاسم لضمان التفرّد
resource "aws_s3_bucket" "terraform_state" {
  bucket        = "tf-state-secure-pipeline-2026-${data.aws_caller_identity.current.account_id}"
  force_destroy = true 
}

# باكيت السجلات للمنطقة الأساسية
resource "aws_s3_bucket" "log_bucket" {
  bucket        = "tf-logs-central-2026-${data.aws_caller_identity.current.account_id}"
  force_destroy = true
}

# الباكيت الاحتياطي (Replica) في منطقة West
resource "aws_s3_bucket" "terraform_state_replica" {
  provider      = aws.west
  bucket        = "tf-state-replica-west-2026-${data.aws_caller_identity.current.account_id}"
  force_destroy = true
}

# باكيت السجلات للمنطقة الثانية (حل مشكلة CrossLocationLogging)
resource "aws_s3_bucket" "log_bucket_west" {
  provider      = aws.west
  bucket        = "tf-logs-west-2026-${data.aws_caller_identity.current.account_id}"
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
  target_bucket = aws_s3_bucket.log_bucket_west.id # تم استخدامه هنا بعد تعريفه أعلاه
  target_prefix = "replica-logs/"
}

# ---------------------------------------------------------------------------------------------------------------------
# 5. DYNAMODB FOR LOCKING
# ---------------------------------------------------------------------------------------------------------------------
resource "aws_dynamodb_table" "terraform_locks" {
  name         = "terraform-lock-table-secure"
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
# 6. LOCALS FOR COMPLIANCE LOOPS
# ---------------------------------------------------------------------------------------------------------------------
locals {
  all_buckets = {
    primary      = aws_s3_bucket.terraform_state.id
    log_central  = aws_s3_bucket.log_bucket.id
    replica      = aws_s3_bucket.terraform_state_replica.id
    log_west     = aws_s3_bucket.log_bucket_west.id
  }
}

resource "aws_s3_bucket_public_access_block" "public_block" {
  for_each = local.all_buckets
  bucket   = each.value

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "versioning" {
  for_each = local.all_buckets
  bucket   = each.value
  versioning_configuration { status = "Enabled" }
}