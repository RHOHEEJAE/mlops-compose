locals {
  common_tags = {
    Project     = "mlops-commerce"
    Environment = "staging"
    ManagedBy   = "terraform"
  }
}

variable "aws_region" {
  description = "AWS 리전"
  type        = string
  default     = "ap-northeast-2"
}

variable "vpc_cidr" {
  description = "VPC CIDR 블록"
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidr" {
  description = "퍼블릭 서브넷 CIDR — mlops-api(⑤), mlops-gitlab(⑦)"
  type        = string
  default     = "10.0.1.0/24"
}

variable "private_subnet_cidr" {
  description = "프라이빗 서브넷 CIDR — 내부 서비스 (①②③④⑥)"
  type        = string
  default     = "10.0.2.0/24"
}

variable "admin_ip" {
  description = "관리자 IP CIDR (SSH 및 내부 UI 접근). 예: \"1.2.3.4/32\""
  type        = string
}

variable "developer_ip_cidr" {
  description = "개발자 IP 대역 CIDR (GitLab Web·Git SSH 접근). 예: \"10.10.0.0/16\""
  type        = string
}

variable "key_name" {
  description = "EC2 SSH Key Pair 이름 (사전에 AWS에 등록된 키)"
  type        = string
}
