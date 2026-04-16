terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# ─────────────────────────────────────────
# Ubuntu 22.04 LTS AMI (Canonical 공식)
# ─────────────────────────────────────────
data "aws_ami" "ubuntu_22_04" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

# ─────────────────────────────────────────
# VPC
# ─────────────────────────────────────────
resource "aws_vpc" "mlops" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = merge(local.common_tags, { Name = "mlops-vpc" })
}

# ─────────────────────────────────────────
# Internet Gateway
# ─────────────────────────────────────────
resource "aws_internet_gateway" "mlops" {
  vpc_id = aws_vpc.mlops.id

  tags = merge(local.common_tags, { Name = "mlops-igw" })
}

# ─────────────────────────────────────────
# Subnet
# Public  : mlops-api (⑤), mlops-gitlab (⑦) — 외부 노출 인스턴스
# Private : 나머지 5개 인스턴스 — VPC 내부 통신 전용
# ─────────────────────────────────────────
resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.mlops.id
  cidr_block              = var.public_subnet_cidr
  availability_zone       = "${var.aws_region}a"
  map_public_ip_on_launch = true

  tags = merge(local.common_tags, { Name = "mlops-subnet-public" })
}

resource "aws_subnet" "private" {
  vpc_id            = aws_vpc.mlops.id
  cidr_block        = var.private_subnet_cidr
  availability_zone = "${var.aws_region}a"

  tags = merge(local.common_tags, { Name = "mlops-subnet-private" })
}

# ─────────────────────────────────────────
# NAT Gateway
# Private 인스턴스의 아웃바운드 인터넷 접근용
# (Docker 이미지 pull, 패키지 설치 등)
# ─────────────────────────────────────────
resource "aws_eip" "nat" {
  domain = "vpc"

  tags = merge(local.common_tags, { Name = "mlops-nat-eip" })
}

resource "aws_nat_gateway" "mlops" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public.id

  depends_on = [aws_internet_gateway.mlops]

  tags = merge(local.common_tags, { Name = "mlops-nat" })
}

# ─────────────────────────────────────────
# Route Tables
# ─────────────────────────────────────────
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.mlops.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.mlops.id
  }

  tags = merge(local.common_tags, { Name = "mlops-rt-public" })
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.mlops.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.mlops.id
  }

  tags = merge(local.common_tags, { Name = "mlops-rt-private" })
}

resource "aws_route_table_association" "private" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.private.id
}
