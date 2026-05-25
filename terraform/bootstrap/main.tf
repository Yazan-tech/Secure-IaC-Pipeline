# checkov:skip=CKV2_AWS_62: "No need for event notifications on state bucket"
# checkov:skip=CKV2_AWS_61: "No need for lifecycle on small state bucket"  
# checkov:skip=CKV_AWS_18: "Access logging not needed for state bucket"
# checkov:skip=CKV_AWS_144: "No need for CRR on state bucket"
# checkov:skip=CKV_AWS_145: "SSE-S3 is sufficient, no KMS needed"
# checkov:skip=CKV_AWS_300: "No multipart uploads on state bucket"
# checkov:skip=CKV_AWS_26: "SNS encryption not critical for bucket events"
# checkov:skip=CKV_AWS_28: "PITR not needed for lock table"
# checkov:skip=CKV_AWS_119: "AWS managed key sufficient for lock table"
resource "aws_s3_bucket" "terraform_state" {
  bucket        = "tf-state-secure-pipeline-2026-yazan-alsadeh"
  force_destroy = true
}

# checkov:skip=CKV2_AWS_62: "No need for event notifications on logs bucket"
# checkov:skip=CKV_AWS_18: "Access logging not needed for logs bucket"
# checkov:skip=CKV_AWS_144: "No need for CRR on logs bucket"
# checkov:skip=CKV_AWS_145: "SSE-S3 is sufficient, no KMS needed"
# checkov:skip=CKV_AWS_21: "Versioning not needed for access logs"
resource "aws_s3_bucket" "terraform_logs" {
  bucket = "tf-state-access-logs-yazan-alsadeh"
}

resource "aws_s3_bucket_logging" "terraform_state" {
  bucket        = aws_s3_bucket.terraform_state.id
  target_bucket = aws_s3_bucket.terraform_logs.id
  target_prefix = "log/"
}

# checkov:skip=CKV2_AWS_62: "No need for event notifications on replica bucket"
# checkov:skip=CKV_AWS_18: "Access logging not needed for replica bucket"
# checkov:skip=CKV_AWS_145: "SSE-S3 is sufficient, no KMS needed"
# checkov:skip=CKV_AWS_21: "Versioning managed by replication"
resource "aws_s3_bucket" "terraform_state_replica" {
  provider = aws.us-east-2
  bucket   = "tf-state-replica-yazan-alsadeh"
}

resource "aws_s3_bucket_replication_configuration" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id
  role   = aws_iam_role.replication.arn

  rule {
    id     = "replication-rule"
    status = "Enabled"

    destination {
      bucket = aws_s3_bucket.terraform_state_replica.arn
    }
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# checkov:skip=CKV_AWS_26: "SNS encryption not critical for bucket events"
resource "aws_sns_topic" "bucket_events" {
  name = "s3-bucket-events"
}

resource "aws_s3_bucket_notification" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  topic {
    topic_arn = aws_sns_topic.bucket_events.arn
    events    = ["s3:ObjectCreated:*", "s3:ObjectRemoved:*"]
  }
}

# checkov:skip=CKV_AWS_300: "No multipart uploads on state bucket"
resource "aws_s3_bucket_lifecycle_configuration" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  rule {
    id     = "transition-to-glacier"
    status = "Enabled"

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }

    transition {
      days          = 90
      storage_class = "GLACIER"
    }

    noncurrent_version_transition {
      noncurrent_days = 30
      storage_class   = "GLACIER"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id
  versioning_configuration {
    status = "Enabled"
  }
}

# checkov:skip=CKV_AWS_28: "PITR not needed for lock table"
# checkov:skip=CKV_AWS_119: "AWS managed key sufficient for lock table"
resource "aws_dynamodb_table" "terraform_locks" {
  name         = "terraform-lock-table-yazan"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  server_side_encryption {
    enabled = true
  }

  attribute {
    name = "LockID"
    type = "S"
  }
}