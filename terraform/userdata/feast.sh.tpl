#!/bin/bash
set -euo pipefail
exec > /var/log/user-data.log 2>&1

echo "[$(date '+%Y-%m-%d %H:%M:%S')] ④ mlops-feast user-data 시작"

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

# ── S3에서 Feast 소스 파일 다운로드 ───────────────────────────────────────────────
mkdir -p /opt/mlops/feast
aws s3 cp s3://${s3_bucket}/feast/Dockerfile         /opt/mlops/feast/Dockerfile
aws s3 cp s3://${s3_bucket}/feast/commerce_features.py /opt/mlops/feast/commerce_features.py

# ── feature_store.yaml 생성 (PostgreSQL 레지스트리 사용 — 분산 환경 호환) ──────────
# db_ip: ${db_ip}
cat > /opt/mlops/feast/feature_store.yaml << YAML
project: mlops_demo
provider: local

# SQL 기반 레지스트리: Airflow / Feast 서버 모두 동일한 정의 공유
registry:
  registry_type: sql
  path: postgresql://airflow:airflow@${db_ip}:5432/feast
  cache_ttl_seconds: 60

offline_store:
  type: postgres
  host: ${db_ip}
  port: 5432
  database: feast
  user: airflow
  password: airflow

online_store:
  type: redis
  connection_string: redis:6379

entity_key_serialization_version: 2
YAML

# ── Docker 이미지 빌드 ────────────────────────────────────────────────────────
docker build -t mlops-feast:latest /opt/mlops/feast/

# ── docker-compose.yml 생성 ───────────────────────────────────────────────────
cat > /opt/mlops/docker-compose.yml << 'COMPOSE'
version: '3.8'

services:

  # ─── Redis (Feast 온라인 스토어) ─────────────────────────────────────────────
  redis:
    image: redis:7-alpine
    container_name: mlops-redis
    ports:
      - "6379:6379"
    healthcheck:
      test: ["CMD", "redis-cli", "ping"]
      interval: 5s
      retries: 5
    restart: unless-stopped

  # ─── RedisInsight ─────────────────────────────────────────────────────────────
  redisinsight:
    image: redis/redisinsight:latest
    container_name: mlops-redisinsight
    ports:
      - "5540:5540"
    depends_on:
      redis:
        condition: service_healthy
    restart: unless-stopped

  # ─── Feast Feature Server ─────────────────────────────────────────────────────
  feast-server:
    image: mlops-feast:latest
    container_name: mlops-feast-server
    volumes:
      - /opt/mlops/feast:/feast
    ports:
      - "6566:6566"
    depends_on:
      redis:
        condition: service_healthy
    restart: on-failure

  # ─── Feast Web UI ─────────────────────────────────────────────────────────────
  feast-ui:
    image: mlops-feast:latest
    container_name: mlops-feast-ui
    working_dir: /feast
    command: ["feast", "ui", "--host", "0.0.0.0", "--port", "8888"]
    volumes:
      - /opt/mlops/feast:/feast
    ports:
      - "8888:8888"
    depends_on:
      - feast-server
    restart: on-failure
COMPOSE

cd /opt/mlops
docker compose up -d

echo "[$(date '+%Y-%m-%d %H:%M:%S')] ④ mlops-feast user-data 완료"
