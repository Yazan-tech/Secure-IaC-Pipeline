# infrastructure/outputs.tf

output "server_ip" {
  value = aws_instance.app.public_ip
}

output "ec2_public_ip" {  # ✅ أضف هاد
  description = "Public IP of EC2 instance"
  value       = aws_instance.app.public_ip
}

output "db_host" {
  value = aws_db_instance.db.endpoint
}

output "db_private_ip" {
  description = "The private IP address of the RDS instance"
  value       = aws_db_instance.db.address
}

output "instance_id" {
  description = "EC2 Instance ID"
  value       = aws_instance.app.id
}

