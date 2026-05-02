resource "aws_iam_role" "ec2_role" {
  name = "EC2AppRole"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "s3_access" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonS3FullAccess"
}

resource "aws_iam_instance_profile" "ec2_profile" {
  name = "EC2-Profile-2026"
  role = aws_iam_role.ec2_role.name
}

resource "aws_security_group" "ec2_sg" {
  vpc_id = aws_vpc.main.id
  ingress {
    description = "Allow SSH ON SPECIFIC IP AND PORT"
    from_port = 22
    to_port = 22
    protocol = "tcp"
    cidr_blocks = var.allowed_ssh_ips # Reads the list provided by GitHub Actions
  }
  egress {
    description = "Allow Egress Connection "
    from_port = 0
    to_port = 0
    protocol = "-1"
    cidr_blocks = var.allowed_ssh_ips
  }
}

resource "aws_security_group" "rds_sg" {
  vpc_id = aws_vpc.main.id
  ingress {
    description = "Allow CONNECTION ON SPECIFIC PORT"
    from_port       = 3306
    to_port         = 3306
    protocol        = "tcp"
    security_groups = [aws_security_group.ec2_sg.id]
  }
}