terraform {
  backend "s3" {
    bucket         = "tf-state-secure-pipeline-2026-yazan-alsadeh"
    key            = "bootstrap/terraform.tfstate"
    region         = "eu-central-1"
    encrypt        = true
    dynamodb_table = "terraform-lock-table-yazan"
  }
}