variable "aws_region" {
  default = "eu-central-1"
}

variable "instance_type" {
  default = "t2.micro"
}

variable "runner_ip" {
description = "The CIDR block for the GitHub Actions Runner IP."
type = string
}
