variable "aws_region" {
  default = "eu-central-1"
}

variable "instance_type" {
  default = "t2.micro"
}

variable "allowed_egress_cidr" {
  description = "Allowed egress CIDR block"
  type        = string
  default     = "10.0.1.0/24"

}