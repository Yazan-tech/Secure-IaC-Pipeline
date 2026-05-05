variable "aws_region" {
  default = "eu-central-1"
}

variable "instance_type" {
  default = "t2.micro"
}


variable "allowed_ssh_ips" {
  type        = list(string)
  description = "List of allowed IP addresses for SSH"
  default     = ["176.29.56.108/32"] # Your Personal Public IP
}