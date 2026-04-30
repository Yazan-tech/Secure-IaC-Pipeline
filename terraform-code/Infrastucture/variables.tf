variable "aws_region" {
  default = "eu-central-1"
}

variable "instance_type" {
  default = "t2.micro"
}

variable "public_key" {
  description = "The public key generated on your local machine (my-ec2-key.pub)"
  type        = string
}

variable "db_password" {
  description = "RDS root password"
  type        = string
  sensitive   = true
  default     = "strongpassword123"
}