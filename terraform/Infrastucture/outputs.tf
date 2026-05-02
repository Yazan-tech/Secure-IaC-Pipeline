output "server_ip" { value = aws_instance.app.public_ip }
output "db_host"   { value = aws_db_instance.db.endpoint }
output "db_private_ip" {
  description = "The private IP address of the RDS instance"
  value       = aws_db_instance.db.address
}