terraform {
 
  backend "s3" {
    bucket         = "tf-state-secure-pipeline-2026-yazan-alsadeh"
    key            = "Infrastucture/terraform.tfstate"  
    region         = "eu-central-1"
    encrypt        = true
    dynamodb_table = "terraform-lock-table-yazan"
  
  }
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}