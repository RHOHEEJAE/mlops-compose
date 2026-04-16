#!/bin/bash
set -euo pipefail
exec > /var/log/user-data.log 2>&1

echo "[$(date '+%Y-%m-%d %H:%M:%S')] ⑤ mlops-api user-data 시작"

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

# ── S3에서 FastAPI 소스 다운로드 ────────────────────────────────────────────────
mkdir -p /opt/mlops/serving
aws s3 cp s3://${s3_bucket}/serving/Dockerfile /opt/mlops/serving/Dockerfile
aws s3 cp s3://${s3_bucket}/serving/main.py    /opt/mlops/serving/main.py

# ── Docker 이미지 빌드 ────────────────────────────────────────────────────────
echo "[$(date '+%Y-%m-%d %H:%M:%S')] FastAPI 이미지 빌드 시작..."
docker build -t mlops-fastapi:latest /opt/mlops/serving/
echo "[$(date '+%Y-%m-%d %H:%M:%S')] FastAPI 이미지 빌드 완료"

# ── docker-compose.yml 생성 ───────────────────────────────────────────────────
# db_ip: ${db_ip}, mlplatform_ip: ${mlplatform_ip}, feast_ip: ${feast_ip}
mkdir -p /opt/mlops

cat > /opt/mlops/docker-compose.yml << COMPOSE
version: '3.8'

services:

  # ─── FastAPI Serving ─────────────────────────────────────────────────────────
  fastapi-serving:
    image: mlops-fastapi:latest
    container_name: mlops-fastapi-serving
    environment:
      MLFLOW_TRACKING_URI: http://${mlplatform_ip}:5001
      MLFLOW_S3_ENDPOINT_URL: http://${mlplatform_ip}:9000
      AWS_ACCESS_KEY_ID: minioadmin
      AWS_SECRET_ACCESS_KEY: minioadmin
      FEAST_SERVER_URL: http://${feast_ip}:6566
      DATABASE_URL: postgresql+psycopg2://airflow:airflow@${db_ip}/feast
    ports:
      - "8000:8000"
    restart: on-failure
COMPOSE

cd /opt/mlops
docker compose up -d

echo "[$(date '+%Y-%m-%d %H:%M:%S')] ⑤ mlops-api user-data 완료"
