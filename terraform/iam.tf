# ─────────────────────────────────────────────────────────────────────────────
# IAM
#
# EC2 인스턴스가 S3 프로젝트 파일 버킷을 읽을 수 있도록
# Role → Policy → Instance Profile 을 생성합니다.
#
# 모든 7개 인스턴스가 동일한 profile 을 사용합니다.
# ─────────────────────────────────────────────────────────────────────────────

resource "aws_iam_role" "ec2_role" {
  name = "mlops-ec2-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = merge(local.common_tags, { Name = "mlops-ec2-role" })
}

resource "aws_iam_role_policy" "ec2_s3_read" {
  name = "mlops-ec2-s3-read"
  role = aws_iam_role.ec2_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:ListBucket"
        ]
        Resource = [
          aws_s3_bucket.mlops_assets.arn,
          "${aws_s3_bucket.mlops_assets.arn}/*"
        ]
      }
    ]
  })
}

resource "aws_iam_instance_profile" "ec2_profile" {
  name = "mlops-ec2-profile"
  role = aws_iam_role.ec2_role.name
}
