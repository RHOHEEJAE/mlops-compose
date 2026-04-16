# ─────────────────────────────────────────────────────────────────────────────
# Security Groups
#
# 주의: aws_security_group_rule 리소스를 사용해 SG 간 순환 참조를 방지합니다.
#       SG 생성 후 규칙을 별도로 추가하는 방식으로 작성되었습니다.
#
# 아웃바운드 기본값: AWS는 SG 생성 시 allow-all egress(0.0.0.0/0)를 자동 추가합니다.
#   Staging 환경이므로 기본 allow-all egress를 유지합니다.
#   운영 환경 전환 시 각 SG의 egress를 명시적으로 제한하세요.
# ─────────────────────────────────────────────────────────────────────────────

# ① mlops-airflow
resource "aws_security_group" "airflow" {
  name        = "mlops-airflow-sg"
  description = "Airflow Webserver + Scheduler"
  vpc_id      = aws_vpc.mlops.id

  tags = merge(local.common_tags, { Name = "mlops-airflow-sg" })
}

# ② mlops-db
resource "aws_security_group" "db" {
  name        = "mlops-db-sg"
  description = "PostgreSQL"
  vpc_id      = aws_vpc.mlops.id

  tags = merge(local.common_tags, { Name = "mlops-db-sg" })
}

# ③ mlops-mlplatform
resource "aws_security_group" "mlplatform" {
  name        = "mlops-mlplatform-sg"
  description = "MLflow Server + MLflow Serving + MinIO"
  vpc_id      = aws_vpc.mlops.id

  tags = merge(local.common_tags, { Name = "mlops-mlplatform-sg" })
}

# ④ mlops-feast
resource "aws_security_group" "feast" {
  name        = "mlops-feast-sg"
  description = "Feast Feature Server + Redis + RedisInsight"
  vpc_id      = aws_vpc.mlops.id

  tags = merge(local.common_tags, { Name = "mlops-feast-sg" })
}

# ⑤ mlops-api
resource "aws_security_group" "api" {
  name        = "mlops-api-sg"
  description = "FastAPI Serving (퍼블릭 엔드포인트)"
  vpc_id      = aws_vpc.mlops.id

  tags = merge(local.common_tags, { Name = "mlops-api-sg" })
}

# ⑥ mlops-gitlab
resource "aws_security_group" "gitlab" {
  name        = "mlops-gitlab-sg"
  description = "GitLab CE + Runner + Container Registry"
  vpc_id      = aws_vpc.mlops.id

  tags = merge(local.common_tags, { Name = "mlops-gitlab-sg" })
}


# =============================================================================
# ① mlops-airflow 규칙
# =============================================================================

resource "aws_security_group_rule" "airflow_in_ssh" {
  type              = "ingress"
  security_group_id = aws_security_group.airflow.id
  from_port         = 22
  to_port           = 22
  protocol          = "tcp"
  cidr_blocks       = [var.admin_ip]
  description       = "SSH 관리자"
}

resource "aws_security_group_rule" "airflow_in_ui" {
  type              = "ingress"
  security_group_id = aws_security_group.airflow.id
  from_port         = 8080
  to_port           = 8080
  protocol          = "tcp"
  cidr_blocks       = [var.admin_ip]
  description       = "Airflow Web UI"
}

resource "aws_security_group_rule" "airflow_out_db" {
  type                     = "egress"
  security_group_id        = aws_security_group.airflow.id
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.db.id
  description              = "PostgreSQL 메타DB"
}

resource "aws_security_group_rule" "airflow_out_mlflow" {
  type                     = "egress"
  security_group_id        = aws_security_group.airflow.id
  from_port                = 5001
  to_port                  = 5001
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.mlplatform.id
  description              = "MLflow 실험 기록"
}

resource "aws_security_group_rule" "airflow_out_minio" {
  type                     = "egress"
  security_group_id        = aws_security_group.airflow.id
  from_port                = 9000
  to_port                  = 9000
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.mlplatform.id
  description              = "MinIO 아티팩트 업로드"
}

resource "aws_security_group_rule" "airflow_out_feast" {
  type                     = "egress"
  security_group_id        = aws_security_group.airflow.id
  from_port                = 6566
  to_port                  = 6566
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.feast.id
  description              = "Feast Materialize"
}

resource "aws_security_group_rule" "airflow_out_api" {
  type                     = "egress"
  security_group_id        = aws_security_group.airflow.id
  from_port                = 8000
  to_port                  = 8000
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.api.id
  description              = "/model/reload"
}


# =============================================================================
# ② mlops-db 규칙
# =============================================================================

resource "aws_security_group_rule" "db_in_ssh" {
  type              = "ingress"
  security_group_id = aws_security_group.db.id
  from_port         = 22
  to_port           = 22
  protocol          = "tcp"
  cidr_blocks       = [var.admin_ip]
  description       = "SSH 관리자"
}

resource "aws_security_group_rule" "db_in_from_airflow" {
  type                     = "ingress"
  security_group_id        = aws_security_group.db.id
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.airflow.id
  description              = "Airflow 메타DB"
}

resource "aws_security_group_rule" "db_in_from_mlplatform" {
  type                     = "ingress"
  security_group_id        = aws_security_group.db.id
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.mlplatform.id
  description              = "MLflow 실험DB"
}

resource "aws_security_group_rule" "db_in_from_feast" {
  type                     = "ingress"
  security_group_id        = aws_security_group.db.id
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.feast.id
  description              = "Feast 오프라인 스토어"
}

resource "aws_security_group_rule" "db_in_from_api" {
  type                     = "ingress"
  security_group_id        = aws_security_group.db.id
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.api.id
  description              = "inference_logs, customer_meta"
}


# =============================================================================
# ③ mlops-mlplatform 규칙
# =============================================================================

resource "aws_security_group_rule" "mlplatform_in_ssh" {
  type              = "ingress"
  security_group_id = aws_security_group.mlplatform.id
  from_port         = 22
  to_port           = 22
  protocol          = "tcp"
  cidr_blocks       = [var.admin_ip]
  description       = "SSH 관리자"
}

resource "aws_security_group_rule" "mlplatform_in_mlflow_admin" {
  type              = "ingress"
  security_group_id = aws_security_group.mlplatform.id
  from_port         = 5001
  to_port           = 5001
  protocol          = "tcp"
  cidr_blocks       = [var.admin_ip]
  description       = "MLflow UI 관리자"
}

resource "aws_security_group_rule" "mlplatform_in_mlflow_from_airflow" {
  type                     = "ingress"
  security_group_id        = aws_security_group.mlplatform.id
  from_port                = 5001
  to_port                  = 5001
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.airflow.id
  description              = "MLflow API (Airflow DAG)"
}

resource "aws_security_group_rule" "mlplatform_in_serving_from_api" {
  type                     = "ingress"
  security_group_id        = aws_security_group.mlplatform.id
  from_port                = 5002
  to_port                  = 5002
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.api.id
  description              = "MLflow Serving 추론 (FastAPI)"
}

resource "aws_security_group_rule" "mlplatform_in_minio_from_airflow" {
  type                     = "ingress"
  security_group_id        = aws_security_group.mlplatform.id
  from_port                = 9000
  to_port                  = 9000
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.airflow.id
  description              = "MinIO S3 API (Airflow 아티팩트 업로드)"
}

resource "aws_security_group_rule" "mlplatform_in_minio_from_api" {
  type                     = "ingress"
  security_group_id        = aws_security_group.mlplatform.id
  from_port                = 9000
  to_port                  = 9000
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.api.id
  description              = "MinIO S3 API (FastAPI 모델 아티팩트)"
}

resource "aws_security_group_rule" "mlplatform_in_minio_console" {
  type              = "ingress"
  security_group_id = aws_security_group.mlplatform.id
  from_port         = 9001
  to_port           = 9001
  protocol          = "tcp"
  cidr_blocks       = [var.admin_ip]
  description       = "MinIO 웹 콘솔 관리자"
}

resource "aws_security_group_rule" "mlplatform_out_db" {
  type                     = "egress"
  security_group_id        = aws_security_group.mlplatform.id
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.db.id
  description              = "MLflow 실험DB"
}

# FastAPI → MLflow 트래킹 서버 접근 (누락된 ingress 규칙)
resource "aws_security_group_rule" "mlplatform_in_mlflow_from_api" {
  type                     = "ingress"
  security_group_id        = aws_security_group.mlplatform.id
  from_port                = 5001
  to_port                  = 5001
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.api.id
  description              = "MLflow 트래킹 API (FastAPI 모델 로드)"
}


# =============================================================================
# ④ mlops-feast 규칙
# =============================================================================

resource "aws_security_group_rule" "feast_in_ssh" {
  type              = "ingress"
  security_group_id = aws_security_group.feast.id
  from_port         = 22
  to_port           = 22
  protocol          = "tcp"
  cidr_blocks       = [var.admin_ip]
  description       = "SSH 관리자"
}

resource "aws_security_group_rule" "feast_in_server_from_airflow" {
  type                     = "ingress"
  security_group_id        = aws_security_group.feast.id
  from_port                = 6566
  to_port                  = 6566
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.airflow.id
  description              = "Feast Feature Server (Airflow Materialize)"
}

resource "aws_security_group_rule" "feast_in_server_from_api" {
  type                     = "ingress"
  security_group_id        = aws_security_group.feast.id
  from_port                = 6566
  to_port                  = 6566
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.api.id
  description              = "Feast Feature Server (FastAPI 피처 조회)"
}

resource "aws_security_group_rule" "feast_in_ui" {
  type              = "ingress"
  security_group_id = aws_security_group.feast.id
  from_port         = 8888
  to_port           = 8888
  protocol          = "tcp"
  cidr_blocks       = [var.admin_ip]
  description       = "Feast Web UI 관리자"
}

resource "aws_security_group_rule" "feast_in_redisinsight" {
  type              = "ingress"
  security_group_id = aws_security_group.feast.id
  from_port         = 5540
  to_port           = 5540
  protocol          = "tcp"
  cidr_blocks       = [var.admin_ip]
  description       = "RedisInsight 관리자"
}

resource "aws_security_group_rule" "feast_out_db" {
  type                     = "egress"
  security_group_id        = aws_security_group.feast.id
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.db.id
  description              = "Feast 오프라인 스토어 (PostgreSQL)"
}


# =============================================================================
# ⑤ mlops-api 규칙
# =============================================================================

resource "aws_security_group_rule" "api_in_ssh" {
  type              = "ingress"
  security_group_id = aws_security_group.api.id
  from_port         = 22
  to_port           = 22
  protocol          = "tcp"
  cidr_blocks       = [var.admin_ip]
  description       = "SSH 관리자"
}

resource "aws_security_group_rule" "api_in_public" {
  type              = "ingress"
  security_group_id = aws_security_group.api.id
  from_port         = 8000
  to_port           = 8000
  protocol          = "tcp"
  cidr_blocks       = ["0.0.0.0/0"]
  description       = "추론 API 퍼블릭 (또는 ALB SG로 교체)"
}

resource "aws_security_group_rule" "api_out_feast" {
  type                     = "egress"
  security_group_id        = aws_security_group.api.id
  from_port                = 6566
  to_port                  = 6566
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.feast.id
  description              = "Feast 피처 조회"
}

resource "aws_security_group_rule" "api_out_mlflow" {
  type                     = "egress"
  security_group_id        = aws_security_group.api.id
  from_port                = 5001
  to_port                  = 5001
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.mlplatform.id
  description              = "MLflow 모델 로드"
}

resource "aws_security_group_rule" "api_out_minio" {
  type                     = "egress"
  security_group_id        = aws_security_group.api.id
  from_port                = 9000
  to_port                  = 9000
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.mlplatform.id
  description              = "MinIO 모델 아티팩트"
}

resource "aws_security_group_rule" "api_out_db" {
  type                     = "egress"
  security_group_id        = aws_security_group.api.id
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.db.id
  description              = "inference_logs, customer_meta"
}


# =============================================================================
# ⑥ mlops-gitlab 규칙
# =============================================================================

resource "aws_security_group_rule" "gitlab_in_ssh" {
  type              = "ingress"
  security_group_id = aws_security_group.gitlab.id
  from_port         = 22
  to_port           = 22
  protocol          = "tcp"
  cidr_blocks       = [var.admin_ip]
  description       = "인스턴스 SSH 관리자"
}

resource "aws_security_group_rule" "gitlab_in_http" {
  type              = "ingress"
  security_group_id = aws_security_group.gitlab.id
  from_port         = 80
  to_port           = 80
  protocol          = "tcp"
  cidr_blocks       = [var.developer_ip_cidr]
  description       = "GitLab Web HTTP (HTTPS redirect)"
}

resource "aws_security_group_rule" "gitlab_in_https" {
  type              = "ingress"
  security_group_id = aws_security_group.gitlab.id
  from_port         = 443
  to_port           = 443
  protocol          = "tcp"
  cidr_blocks       = [var.developer_ip_cidr]
  description       = "GitLab Web HTTPS / API"
}

resource "aws_security_group_rule" "gitlab_in_git_ssh" {
  type              = "ingress"
  security_group_id = aws_security_group.gitlab.id
  from_port         = 2222
  to_port           = 2222
  protocol          = "tcp"
  cidr_blocks       = [var.developer_ip_cidr]
  description       = "Git SSH (인스턴스 SSH :22와 분리)"
}

resource "aws_security_group_rule" "gitlab_in_registry_from_airflow" {
  type                     = "ingress"
  security_group_id        = aws_security_group.gitlab.id
  from_port                = 5050
  to_port                  = 5050
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.airflow.id
  description              = "Container Registry pull (Airflow)"
}

resource "aws_security_group_rule" "gitlab_in_registry_from_db" {
  type                     = "ingress"
  security_group_id        = aws_security_group.gitlab.id
  from_port                = 5050
  to_port                  = 5050
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.db.id
  description              = "Container Registry pull (DB)"
}

resource "aws_security_group_rule" "gitlab_in_registry_from_mlplatform" {
  type                     = "ingress"
  security_group_id        = aws_security_group.gitlab.id
  from_port                = 5050
  to_port                  = 5050
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.mlplatform.id
  description              = "Container Registry pull (ML Platform)"
}

resource "aws_security_group_rule" "gitlab_in_registry_from_feast" {
  type                     = "ingress"
  security_group_id        = aws_security_group.gitlab.id
  from_port                = 5050
  to_port                  = 5050
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.feast.id
  description              = "Container Registry pull (Feast)"
}

resource "aws_security_group_rule" "gitlab_in_registry_from_api" {
  type                     = "ingress"
  security_group_id        = aws_security_group.gitlab.id
  from_port                = 5050
  to_port                  = 5050
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.api.id
  description              = "Container Registry pull (API)"
}

resource "aws_security_group_rule" "gitlab_out_airflow_ssh" {
  type                     = "egress"
  security_group_id        = aws_security_group.gitlab.id
  from_port                = 22
  to_port                  = 22
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.airflow.id
  description              = "CI deploy: rsync DAG 파일 배포"
}
