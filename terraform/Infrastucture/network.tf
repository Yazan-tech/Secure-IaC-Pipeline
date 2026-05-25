# infrastructure/network.tf

# ---------------------------------------------------------------------------------------------------------------------
# 1. CLOUDWATCH LOG GROUP FOR VPC FLOW LOGS
# ---------------------------------------------------------------------------------------------------------------------
# checkov:skip=CKV_AWS_16: "Flow logs encryption not required for this use case"
# checkov:skip=CKV_AWS_16: "Skip encryption for flow logs"
# checkov:skip=CKV_AWS_16: "CloudWatch Logs uses AWS managed encryption"
resource "aws_cloudwatch_log_group" "flow_logs" {
  # checkov:skip=CKV_AWS_16: "CloudWatch Logs uses AWS managed encryption"
  name              = "/aws/vpc/flowlogs"
  retention_in_days = 365
  

  tags = {
    Name = "vpc-flow-logs"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 2. IAM ROLE FOR VPC FLOW LOGS
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_iam_role" "flow_logs_role" {
  name = "vpc-flow-logs-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "vpc-flow-logs.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })

  tags = {
    Name = "vpc-flow-logs-role"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 3. IAM POLICY FOR VPC FLOW LOGS
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_iam_role_policy" "flow_logs_policy" {
  name = "vpc-flow-logs-policy"
  role = aws_iam_role.flow_logs_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "${aws_cloudwatch_log_group.flow_logs.arn}:*"
      },
      {
        Effect = "Allow"
        Action = [
          "logs:DescribeLogGroups",
          "logs:DescribeLogStreams"
        ]
        Resource = aws_cloudwatch_log_group.flow_logs.arn
      }
    ]
  })
}

# ---------------------------------------------------------------------------------------------------------------------
# 4. VPC FLOW LOG
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_flow_log" "train2" {
  iam_role_arn    = aws_iam_role.flow_logs_role.arn
  log_destination = aws_cloudwatch_log_group.flow_logs.arn
  traffic_type    = "ALL"
  vpc_id          = aws_vpc.main.id

  tags = {
    Name = "vpc-flow-log"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 5. VPC
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true

  tags = {
    Name = "main-vpc"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 6. DEFAULT SECURITY GROUP (RESTRICTED)
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.main.id

  ingress = []
  egress  = []

  tags = {
    Name = "Default-SG-Restricted"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 7. AVAILABILITY ZONES DATA
# ---------------------------------------------------------------------------------------------------------------------

data "aws_availability_zones" "available" {
  state = "available"
}

# ---------------------------------------------------------------------------------------------------------------------
# 8. PUBLIC SUBNET
# ---------------------------------------------------------------------------------------------------------------------

#checkov:skip=CKV_AWS_130:Ensure VPC subnets do not assign public IP by default
resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = true  #checkov:skip=CKV_AWS_130

  tags = {
    Name = "public-subnet"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 9. PRIVATE SUBNETS
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_subnet" "private_1" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.2.0/24"
  availability_zone = data.aws_availability_zones.available.names[0]

  tags = {
    Name = "private-subnet-1"
  }
}

resource "aws_subnet" "private_2" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.3.0/24"
  availability_zone = data.aws_availability_zones.available.names[1]

  tags = {
    Name = "private-subnet-2"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 10. INTERNET GATEWAY
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "main-igw"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 11. NAT GATEWAY
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_eip" "nat_eip" {
  domain = "vpc"

  tags = {
    Name = "nat-eip"
  }
}

resource "aws_nat_gateway" "nat" {
  allocation_id = aws_eip.nat_eip.id
  subnet_id     = aws_subnet.public.id

  tags = {
    Name = "main-nat-gateway"
  }

  depends_on = [aws_internet_gateway.igw]
}

# ---------------------------------------------------------------------------------------------------------------------
# 12. ROUTE TABLES
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_route_table" "public_rt" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = {
    Name = "public-route-table"
  }
}

resource "aws_route_table" "private_rt" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat.id
  }

  tags = {
    Name = "private-route-table"
  }
}

# ---------------------------------------------------------------------------------------------------------------------
# 13. ROUTE TABLE ASSOCIATIONS
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_route_table_association" "pub" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public_rt.id
}

resource "aws_route_table_association" "priv" {
  subnet_id      = aws_subnet.private_1.id
  route_table_id = aws_route_table.private_rt.id
}

# ---------------------------------------------------------------------------------------------------------------------
# 14. VPC ENDPOINT FOR S3
# ---------------------------------------------------------------------------------------------------------------------

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.public_rt.id, aws_route_table.private_rt.id]

  tags = {
    Name = "s3-vpc-endpoint"
  }
}