 # bootstrap/main.tf

provider "aws" {

  region = "eu-central-1"

}


# 1. مخزن الـ State

resource "aws_s3_bucket" "terraform_state" {

  bucket = "my-unique-terraform-state-bucket-2026" # اسم فريد عالمياً

  force_destroy = true

}


resource "aws_s3_bucket_versioning" "enabled" {

  bucket = aws_s3_bucket.terraform_state.id

  versioning_configuration { status = "Enabled" }

}


# 2. جدول القفل (Locking)

resource "aws_dynamodb_table" "terraform_locks" {

  name         = "terraform-lock-table"

  billing_mode = "PAY_PER_REQUEST"

  hash_key     = "LockID"


  attribute {

    name = "LockID"

    type = "S"

  }

} 