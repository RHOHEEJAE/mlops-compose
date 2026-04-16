# ─────────────────────────────────────────────────────────────────────────────
# Outputs
# terraform apply 완료 후 각 인스턴스 접속 정보 출력
# ─────────────────────────────────────────────────────────────────────────────

output "vpc_id" {
  description = "MLOps VPC ID"
  value       = aws_vpc.mlops.id
}

output "public_subnet_id" {
  description = "퍼블릭 서브넷 ID"
  value       = aws_subnet.public.id
}

output "private_subnet_id" {
  description = "프라이빗 서브넷 ID"
  value       = aws_subnet.private.id
}

# ─── 인스턴스 IP ──────────────────────────────────────────────────────────────

output "airflow_private_ip" {
  description = "① mlops-airflow Private IP — Airflow UI: http://<ip>:8080"
  value       = aws_instance.airflow.private_ip
}

output "db_private_ip" {
  description = "② mlops-db Private IP — PostgreSQL: <ip>:5432"
  value       = aws_instance.db.private_ip
}

output "mlplatform_private_ip" {
  description = "③ mlops-mlplatform Private IP — MLflow: http://<ip>:5001 / MinIO: http://<ip>:9001"
  value       = aws_instance.mlplatform.private_ip
}

output "feast_private_ip" {
  description = "④ mlops-feast Private IP — Feast: http://<ip>:6566 / Feast UI: http://<ip>:8888"
  value       = aws_instance.feast.private_ip
}

output "api_public_ip" {
  description = "⑤ mlops-api Public IP — FastAPI: http://<ip>:8000/docs"
  value       = aws_instance.api.public_ip
}

output "api_private_ip" {
  description = "⑤ mlops-api Private IP"
  value       = aws_instance.api.private_ip
}

output "gitlab_public_ip" {
  description = "⑦ mlops-gitlab Public IP — GitLab: https://<ip> / Git SSH: ssh://git@<ip>:2222"
  value       = aws_instance.gitlab.public_ip
}

output "gitlab_private_ip" {
  description = "⑦ mlops-gitlab Private IP"
  value       = aws_instance.gitlab.private_ip
}

# ─── EBS 볼륨 ID ─────────────────────────────────────────────────────────────

output "db_data_volume_id" {
  description = "② mlops-db 데이터 볼륨 ID (/dev/xvdf → /data)"
  value       = aws_ebs_volume.db_data.id
}

output "gitlab_data_volume_id" {
  description = "⑦ mlops-gitlab 데이터 볼륨 ID (/dev/xvdf → /var/opt/gitlab)"
  value       = aws_ebs_volume.gitlab_data.id
}

# ─── 보안 그룹 ID ─────────────────────────────────────────────────────────────

output "s3_assets_bucket" {
  description = "프로젝트 파일 배포 S3 버킷명"
  value       = aws_s3_bucket.mlops_assets.bucket
}

output "security_group_ids" {
  description = "각 인스턴스 보안 그룹 ID 목록"
  value = {
    airflow    = aws_security_group.airflow.id
    db         = aws_security_group.db.id
    mlplatform = aws_security_group.mlplatform.id
    feast      = aws_security_group.feast.id
    api        = aws_security_group.api.id
    gitlab     = aws_security_group.gitlab.id
  }
}
