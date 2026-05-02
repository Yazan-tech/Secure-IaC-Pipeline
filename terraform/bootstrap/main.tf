# ---------------------------------------------------------------------------------------------------------------------
# PROVIDERS
# ---------------------------------------------------------------------------------------------------------------------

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

# Primary KMS Key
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

# Replica KMS Key (Required for regional compliance CKV_AWS_145)
resource "aws_kms_key" "replica_kms_key" {
  provider                = aws.west
  description             = "KMS key for Terraform replica state"
  deletion_window_in_days = 10
  enable_key_rotation     = true

  tags = {
    Name        = "terraform-state-key-replica"
    Environment = "Bootstrap"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 2. S3 BUCKETS (RESOURCES)
# ---------------------------------------------------------------------------------------------------------------------

# Primary S3 Bucket
resource "aws_s3_bucket" "terraform_state" {
  bucket        = "my-unique-terraform-state-bucket-2026"
  force_destroy = true 

  tags = {
    Name        = "Terraform State Storage"
    Environment = "Bootstrap"
  }
}

# Dedicated Bucket to store Access Logs
resource "aws_s3_bucket" "log_bucket" {
  bucket        = "my-terraform-access-logs-2026"
  force_destroy = true

  tags = {
    Name        = "S3 Access Logs"
    Environment = "Bootstrap"
  }
}

# Replica S3 Bucket (Disaster Recovery)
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
# 3. S3 CONFIGURATIONS (SECURITY & COMPLIANCE)
# ---------------------------------------------------------------------------------------------------------------------

# --- VERSIONING ---
resource "aws_s3_bucket_versioning" "primary" {
  bucket = aws_s3_bucket.terraform_state.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_versioning" "replica" {
  provider = aws.west
  bucket   = aws_s3_bucket.terraform_state_replica.id
  versioning_configuration { status = "Enabled" }
}

# --- ENCRYPTION (FIX FOR CKV_AWS_145) ---

# Primary Bucket Encryption
resource "aws_s3_bucket_server_side_encryption_configuration" "state_crypto" {
  bucket = aws_s3_bucket.terraform_state.id
  rule {
    bucket_key_enabled = true
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.terraform_kms_key.arn
      sse_algorithm     = "aws:kms"
    }
  }
}

# Log Bucket Encryption
resource "aws_s3_bucket_server_side_encryption_configuration" "log_bucket_crypto" {
  bucket = aws_s3_bucket.log_bucket.id
  rule {
    bucket_key_enabled = true
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.terraform_kms_key.arn
      sse_algorithm     = "aws:kms"
    }
  }
}

# Replica Bucket Encryption
resource "aws_s3_bucket_server_side_encryption_configuration" "replica_crypto" {
  provider = aws.west
  bucket   = aws_s3_bucket.terraform_state_replica.id
  rule {
    bucket_key_enabled = true
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.replica_kms_key.arn
      sse_algorithm     = "aws:kms"
    }
  }
}

# --- ACCESS CONTROL & LOGGING ---

resource "aws_s3_bucket_ownership_controls" "state_bucket_oc" {
  bucket = aws_s3_bucket.terraform_state.id
  rule { object_ownership = "BucketOwnerEnforced" }
}

resource "aws_s3_bucket_ownership_controls" "log_bucket_oc" {
  bucket = aws_s3_bucket.log_bucket.id
  rule { object_ownership = "BucketOwnerEnforced" }
}

resource "aws_s3_bucket_logging" "state_bucket_logging" {
  bucket        = aws_s3_bucket.terraform_state.id
  target_bucket = aws_s3_bucket.log_bucket.id
  target_prefix = "state-bucket-access-logs/"
}

# --- REPLICATION ---

resource "aws_s3_bucket_replication_configuration" "state_rep" {
  depends_on = [aws_s3_bucket_versioning.primary, aws_s3_bucket_versioning.replica]
  role       = aws_iam_role.replication.arn
  bucket     = aws_s3_bucket.terraform_state.id

  rule {
    id     = "state-replication-rule"
    status = "Enabled"
    filter { prefix = "" } # Replicate all objects

    destination {
      bucket        = aws_s3_bucket.terraform_state_replica.arn
      storage_class = "STANDARD"
      
      # Required for KMS-encrypted replication
      encryption_configuration {
        replica_kms_key_id = aws_kms_key.replica_kms_key.arn
      }
    }
  }
}

# --- LIFECYCLE ---

resource "aws_s3_bucket_lifecycle_configuration" "state_lifecycle" {
  bucket = aws_s3_bucket.terraform_state.id
  rule {
    id     = "log-management-and-cleanup"
    status = "Enabled"
    abort_incomplete_multipart_upload { days_after_initiation = 7 }
    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }
    expiration { days = 90 }
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 4. STATE LOCKING (DYNAMODB)
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_dynamodb_table" "terraform_locks" {
  name         = "terraform-lock-table"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  point_in_time_recovery { enabled = true }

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
# 5. MONITORING & NOTIFICATIONS
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_sns_topic" "s3_event_alerts" {
  name = "s3-bucket-event-alerts"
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

resource "aws_s3_bucket_notification" "state_bucket_notification" {
  bucket     = aws_s3_bucket.terraform_state.id
  depends_on = [aws_sns_topic_policy.s3_sns_policy]

  topic {
    topic_arn = aws_sns_topic.s3_event_alerts.arn
    events    = ["s3:ObjectCreated:*", "s3:ObjectRemoved:*"]
  }
}

resource "aws_sns_topic_subscription" "admin_alert_email" {
  topic_arn = aws_sns_topic.s3_event_alerts.arn
  protocol  = "email"
  endpoint  = "yazanalsadeh@outlook.com"
}

# ---------------------------------------------------------------------------------------------------------------------
# 6. IAM ROLE FOR REPLICATION
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_iam_role" "replication" {
  name = "terraform-s3-replication-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = { Service = "s3.amazonaws.com" }
    }]
  })
}

resource "aws_iam_policy" "replication" {
  name = "terraform-s3-replication-policy"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action   = ["s3:GetReplicationConfiguration", "s3:ListBucket"]
        Effect   = "Allow"
        Resource = [aws_s3_bucket.terraform_state.arn]
      },
      {
        Action   = ["s3:GetObjectVersionForReplication", "s3:GetObjectVersionAcl", "s3:GetObjectVersionTagging"]
        Effect   = "Allow"
        Resource = ["${aws_s3_bucket.terraform_state.arn}/*"]
      },
      {
        Action   = ["s3:ReplicateObject", "s3:ReplicateDelete", "s3:ReplicateTags"]
        Effect   = "Allow"
        Resource = ["${aws_s3_bucket.terraform_state_replica.arn}/*"]
      },
      {
        Action   = ["kms:Decrypt"]
        Effect   = "Allow"
        Resource = [aws_kms_key.terraform_kms_key.arn]
      },
      {
        Action   = ["kms:Encrypt"]
        Effect   = "Allow"
        Resource = [aws_kms_key.replica_kms_key.arn]
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "replication" {
  role       = aws_iam_role.replication.name
  policy_arn = aws_iam_policy.replication.arn
}