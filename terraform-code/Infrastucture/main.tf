# إنشاء مورد المفتاح داخل AWS
resource "aws_key_pair" "deployer" {
  key_name   = "my-automation-key"
  public_key = var.public_key
}

# الماكينة (EC2) مع ربط المفتاح
resource "aws_instance" "app" {
  ami                  = "ami-0faab6bdbac9486fb" # Ubuntu 24.04
  instance_type        = var.instance_type
  subnet_id            = aws_subnet.public.id
  iam_instance_profile = aws_iam_instance_profile.ec2_profile.name
  vpc_security_group_ids = [aws_security_group.ec2_sg.id]
  
  # هذا السطر هو الذي يربط المفتاح بالماكينة لتستطيع الدخول SSH
  key_name             = aws_key_pair.deployer.key_name

  tags = { Name = "AppServer-EC2" }
}

# قاعدة البيانات (RDS)
resource "aws_db_subnet_group" "rds_sub" {
  name       = "rds-group"
  subnet_ids = [aws_subnet.private_1.id, aws_subnet.private_2.id]
}

resource "aws_db_instance" "db" {
  allocated_storage      = 20
  engine                 = "mysql"
  instance_class         = "db.t3.micro"
  db_subnet_group_name   = aws_db_subnet_group.rds_sub.name
  vpc_security_group_ids = [aws_security_group.rds_sg.id]
  username               = "admin"
  password               = var.db_password
  skip_final_snapshot    = true
}