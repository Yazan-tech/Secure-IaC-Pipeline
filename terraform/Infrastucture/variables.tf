variable "aws_region" {
  default = "eu-central-1"
}

variable "instance_type" {
  default = "t2.micro"
}

variable "allowed_egress_cidr" {
  description = "Allowed egress CIDR block"
  type        = string
  default     = aws_subnet.public.id
    
}