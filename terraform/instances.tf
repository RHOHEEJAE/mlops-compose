# ─────────────────────────────────────────────────────────────────────────────
# EC2 Instances + EBS Volumes
#
# Public  Subnet: ⑤ mlops-api, ⑦ mlops-gitlab
# Private Subnet: ① mlops-airflow, ② mlops-db, ③ mlops-mlplatform,
#                 ④ mlops-feast
#
# 부팅 순서 (depends_on 으로 강제):
#   ② db  →  ③ mlplatform, ④ feast
#   ③ + ④ →  ⑤ api
#   ② + ③ + ④ + ⑤  →  ① airflow
#   ⑦ gitlab 은 독립적
#
# EBS 데이터 볼륨 별도 마운트:
#   ② mlops-db     → /dev/xvdf → /data/postgres  (gp3 50GB)
#   ⑦ mlops-gitlab → /dev/xvdf → /srv/gitlab     (gp3 100GB)
# ─────────────────────────────────────────────────────────────────────────────

# ─────────────────────────────────────────────────────────────────────────────
# ② mlops-db  |  t3.medium  |  Private
# PostgreSQL :5432
# 의존성 없음 — 가장 먼저 생성
# ─────────────────────────────────────────────────────────────────────────────
resource "aws_instance" "db" {
  ami                         = data.aws_ami.ubuntu_22_04.id
  instance_type               = "t3.medium"
  subnet_id                   = aws_subnet.private.id
  vpc_security_group_ids      = [aws_security_group.db.id]
  key_name                    = var.key_name
  iam_instance_profile        = aws_iam_instance_profile.ec2_profile.name

  user_data = templatefile("${path.module}/userdata/db.sh.tpl", {
    s3_bucket = aws_s3_bucket.mlops_assets.bucket
  })

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    encrypted             = true
    delete_on_termination = true
  }

  tags = merge(local.common_tags, { Name = "mlops-db" })
}

# ② 데이터 볼륨 → /data/postgres 마운트
resource "aws_ebs_volume" "db_data" {
  availability_zone = "${var.aws_region}a"
  type              = "gp3"
  size              = 50
  encrypted         = true

  tags = merge(local.common_tags, { Name = "mlops-db-data" })
}

resource "aws_volume_attachment" "db_data" {
  device_name  = "/dev/xvdf"
  volume_id    = aws_ebs_volume.db_data.id
  instance_id  = aws_instance.db.id
  force_detach = false
}

# ─────────────────────────────────────────────────────────────────────────────
# ③ mlops-mlplatform  |  t3.large  |  Private
# MLflow :5001 / MLflow Serving :5002 / MinIO :9000/:9001
# 의존성: ② db
# ─────────────────────────────────────────────────────────────────────────────
resource "aws_instance" "mlplatform" {
  ami                         = data.aws_ami.ubuntu_22_04.id
  instance_type               = "t3.large"
  subnet_id                   = aws_subnet.private.id
  vpc_security_group_ids      = [aws_security_group.mlplatform.id]
  key_name                    = var.key_name
  iam_instance_profile        = aws_iam_instance_profile.ec2_profile.name

  user_data = templatefile("${path.module}/userdata/mlplatform.sh.tpl", {
    s3_bucket = aws_s3_bucket.mlops_assets.bucket
    db_ip     = aws_instance.db.private_ip
  })

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 50
    encrypted             = true
    delete_on_termination = true
  }

  depends_on = [aws_instance.db]

  tags = merge(local.common_tags, { Name = "mlops-mlplatform" })
}

# ─────────────────────────────────────────────────────────────────────────────
# ④ mlops-feast  |  t3.medium  |  Private
# Feast :6566/:8888 / Redis :6379 / RedisInsight :5540
# 의존성: ② db
# ─────────────────────────────────────────────────────────────────────────────
resource "aws_instance" "feast" {
  ami                         = data.aws_ami.ubuntu_22_04.id
  instance_type               = "t3.medium"
  subnet_id                   = aws_subnet.private.id
  vpc_security_group_ids      = [aws_security_group.feast.id]
  key_name                    = var.key_name
  iam_instance_profile        = aws_iam_instance_profile.ec2_profile.name

  user_data = templatefile("${path.module}/userdata/feast.sh.tpl", {
    s3_bucket = aws_s3_bucket.mlops_assets.bucket
    db_ip     = aws_instance.db.private_ip
  })

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    encrypted             = true
    delete_on_termination = true
  }

  depends_on = [aws_instance.db]

  tags = merge(local.common_tags, { Name = "mlops-feast" })
}

# ─────────────────────────────────────────────────────────────────────────────
# ⑤ mlops-api  |  t3.small  |  Public
# FastAPI Serving :8000 (외부 노출)
# 의존성: ② db, ③ mlplatform, ④ feast
# ─────────────────────────────────────────────────────────────────────────────
resource "aws_instance" "api" {
  ami                         = data.aws_ami.ubuntu_22_04.id
  instance_type               = "t3.small"
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.api.id]
  key_name                    = var.key_name
  iam_instance_profile        = aws_iam_instance_profile.ec2_profile.name

  user_data = templatefile("${path.module}/userdata/api.sh.tpl", {
    s3_bucket      = aws_s3_bucket.mlops_assets.bucket
    db_ip          = aws_instance.db.private_ip
    mlplatform_ip  = aws_instance.mlplatform.private_ip
    feast_ip       = aws_instance.feast.private_ip
  })

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    encrypted             = true
    delete_on_termination = true
  }

  depends_on = [
    aws_instance.db,
    aws_instance.mlplatform,
    aws_instance.feast,
  ]

  tags = merge(local.common_tags, { Name = "mlops-api" })
}

# ─────────────────────────────────────────────────────────────────────────────
# ① mlops-airflow  |  t3.large  |  Private
# Airflow Webserver :8080 / Scheduler
# 의존성: ② db, ③ mlplatform, ④ feast, ⑤ api
# ─────────────────────────────────────────────────────────────────────────────
resource "aws_instance" "airflow" {
  ami                         = data.aws_ami.ubuntu_22_04.id
  instance_type               = "t3.large"
  subnet_id                   = aws_subnet.private.id
  vpc_security_group_ids      = [aws_security_group.airflow.id]
  key_name                    = var.key_name
  iam_instance_profile        = aws_iam_instance_profile.ec2_profile.name

  user_data = templatefile("${path.module}/userdata/airflow.sh.tpl", {
    s3_bucket      = aws_s3_bucket.mlops_assets.bucket
    db_ip          = aws_instance.db.private_ip
    mlplatform_ip  = aws_instance.mlplatform.private_ip
    feast_ip       = aws_instance.feast.private_ip
    api_ip         = aws_instance.api.private_ip
  })

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 30
    encrypted             = true
    delete_on_termination = true
  }

  depends_on = [
    aws_instance.db,
    aws_instance.mlplatform,
    aws_instance.feast,
    aws_instance.api,
  ]

  tags = merge(local.common_tags, { Name = "mlops-airflow" })
}

# ─────────────────────────────────────────────────────────────────────────────
# ⑦ mlops-gitlab  |  t3.large  |  Public
# GitLab CE :80/:443/:2222 / Container Registry :5050
# 의존성 없음 — 독립 서비스
# ─────────────────────────────────────────────────────────────────────────────
resource "aws_instance" "gitlab" {
  ami                         = data.aws_ami.ubuntu_22_04.id
  instance_type               = "t3.large"
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.gitlab.id]
  key_name                    = var.key_name
  iam_instance_profile        = aws_iam_instance_profile.ec2_profile.name

  user_data = templatefile("${path.module}/userdata/gitlab.sh.tpl", {
    s3_bucket = aws_s3_bucket.mlops_assets.bucket
  })

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 30
    encrypted             = true
    delete_on_termination = true
  }

  tags = merge(local.common_tags, { Name = "mlops-gitlab" })
}

# ⑦ 데이터 볼륨 → /srv/gitlab 마운트
resource "aws_ebs_volume" "gitlab_data" {
  availability_zone = "${var.aws_region}a"
  type              = "gp3"
  size              = 100
  encrypted         = true

  tags = merge(local.common_tags, { Name = "mlops-gitlab-data" })
}

resource "aws_volume_attachment" "gitlab_data" {
  device_name  = "/dev/xvdf"
  volume_id    = aws_ebs_volume.gitlab_data.id
  instance_id  = aws_instance.gitlab.id
  force_detach = false
}
