#!/bin/bash
set -euo pipefail
exec > /var/log/user-data.log 2>&1

echo "[$(date '+%Y-%m-%d %H:%M:%S')] ③ mlops-mlplatform user-data 시작"

# ── 패키지 설치 ────────────────────────────────────────────────────────────────
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y docker.io awscli curl

mkdir -p /usr/local/lib/docker/cli-plugins
curl -fsSL "https://github.com/docker/compose/releases/download/v2.24.5/docker-compose-linux-x86_64" \
  -o /usr/local/lib/docker/cli-plugins/docker-compose
chmod +x /usr/local/lib/docker/cli-plugins/docker-compose

systemctl enable docker
systemctl start docker

# ── docker-compose.yml 생성 ───────────────────────────────────────────────────
# db_ip: ${db_ip}  (Terraform에서 치환된 값)
mkdir -p /opt/mlops

cat > /opt/mlops/docker-compose.yml << COMPOSE
version: '3.8'

services:

  # ─── MinIO ───────────────────────────────────────────────────────────────────
  minio:
    image: minio/minio:latest
    container_name: mlops-minio
    command: server /data --console-address ":9001"
    environment:
      MINIO_ROOT_USER: minioadmin
      MINIO_ROOT_PASSWORD: minioadmin
    volumes:
      - minio-data:/data
    ports:
      - "9000:9000"
      - "9001:9001"
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost:9000/minio/health/live"]
      interval: 10s
      retries: 5
    restart: unless-stopped

  # ─── MinIO 버킷 초기화 ─────────────────────────────────────────────────────────
  minio-init:
    image: minio/mc:latest
    container_name: mlops-minio-init
    depends_on:
      minio:
        condition: service_healthy
    entrypoint: >
      /bin/sh -c "
      mc alias set local http://minio:9000 minioadmin minioadmin;
      mc mb --ignore-existing local/mlflow-artifacts;
      mc mb --ignore-existing local/feast-offline;
      echo '버킷 생성 완료';
      "

  # ─── MLflow 서버 ──────────────────────────────────────────────────────────────
  mlflow:
    image: ghcr.io/mlflow/mlflow:v3.11.1
    container_name: mlops-mlflow
    entrypoint: >
      /bin/sh -c "pip install psycopg2-binary boto3 -q &&
      mlflow server
      --host 0.0.0.0
      --port 5000
      --backend-store-uri postgresql+psycopg2://airflow:airflow@${db_ip}/mlflow
      --default-artifact-root s3://mlflow-artifacts/"
    environment:
      MLFLOW_SERVER_ALLOWED_HOSTS: "mlflow,mlflow:5000,localhost,127.0.0.1,localhost:5001,127.0.0.1:5001"
      MLFLOW_S3_ENDPOINT_URL: http://minio:9000
      AWS_ACCESS_KEY_ID: minioadmin
      AWS_SECRET_ACCESS_KEY: minioadmin
    ports:
      - "5001:5000"
    depends_on:
      minio-init:
        condition: service_completed_successfully
    restart: unless-stopped

  # ─── MLflow Serving ───────────────────────────────────────────────────────────
  # 모델이 Production 등록 후 정상 기동됨 (Airflow 파이프라인 실행 필요)
  mlflow-serving:
    image: ghcr.io/mlflow/mlflow:v3.11.1
    container_name: mlops-mlflow-serving
    entrypoint: >
      /bin/sh -c "pip install scikit-learn==1.3.2 boto3 psycopg2-binary -q &&
      mlflow models serve
      -m models:/customer-category-classifier/Production
      --host 0.0.0.0
      --port 5002
      --no-conda"
    environment:
      MLFLOW_TRACKING_URI: http://mlflow:5000
      MLFLOW_S3_ENDPOINT_URL: http://minio:9000
      AWS_ACCESS_KEY_ID: minioadmin
      AWS_SECRET_ACCESS_KEY: minioadmin
    ports:
      - "5002:5002"
    depends_on:
      - mlflow
    restart: on-failure

volumes:
  minio-data:
COMPOSE

cd /opt/mlops
docker compose up -d

echo "[$(date '+%Y-%m-%d %H:%M:%S')] ③ mlops-mlplatform user-data 완료"
