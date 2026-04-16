#!/bin/bash
set -euo pipefail
exec > /var/log/user-data.log 2>&1

echo "[$(date '+%Y-%m-%d %H:%M:%S')] ① mlops-airflow user-data 시작"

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

# ── S3에서 소스 파일 다운로드 ────────────────────────────────────────────────────
mkdir -p /opt/mlops/airflow/dags
mkdir -p /opt/mlops/airflow/logs
mkdir -p /opt/mlops/airflow/plugins
mkdir -p /opt/mlops/feast
mkdir -p /opt/mlops/data

aws s3 cp s3://${s3_bucket}/airflow/Dockerfile              /opt/mlops/airflow/Dockerfile
aws s3 cp s3://${s3_bucket}/airflow/dags/commerce_pipeline.py /opt/mlops/airflow/dags/commerce_pipeline.py
aws s3 cp s3://${s3_bucket}/airflow/dags/retrain_pipeline.py  /opt/mlops/airflow/dags/retrain_pipeline.py
aws s3 cp s3://${s3_bucket}/feast/commerce_features.py        /opt/mlops/feast/commerce_features.py

# ── feature_store.yaml 생성 (Airflow에서 feast apply/materialize 실행용) ──────────
# db_ip: ${db_ip}, feast_ip: ${feast_ip}
cat > /opt/mlops/feast/feature_store.yaml << YAML
project: mlops_demo
provider: local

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
  connection_string: ${feast_ip}:6379

entity_key_serialization_version: 2
YAML

# ── Airflow Docker 이미지 빌드 ───────────────────────────────────────────────────
echo "[$(date '+%Y-%m-%d %H:%M:%S')] Airflow 이미지 빌드 시작 (수 분 소요)..."
docker build -t mlops-airflow:2.8.1 /opt/mlops/airflow/
echo "[$(date '+%Y-%m-%d %H:%M:%S')] Airflow 이미지 빌드 완료"

# ── docker-compose.yml 생성 ───────────────────────────────────────────────────
# db_ip: ${db_ip}, mlplatform_ip: ${mlplatform_ip}
# feast_ip: ${feast_ip}, api_ip: ${api_ip}
cat > /opt/mlops/docker-compose.yml << COMPOSE
version: '3.8'

x-airflow-common: &airflow-common
  image: mlops-airflow:2.8.1
  environment:
    AIRFLOW__CORE__EXECUTOR: LocalExecutor
    AIRFLOW__DATABASE__SQL_ALCHEMY_CONN: postgresql+psycopg2://airflow:airflow@${db_ip}/airflow
    AIRFLOW__CORE__FERNET_KEY: ''
    AIRFLOW__CORE__DAGS_ARE_PAUSED_AT_CREATION: 'true'
    AIRFLOW__CORE__LOAD_EXAMPLES: 'false'
    AIRFLOW__API__AUTH_BACKENDS: 'airflow.api.auth.backend.basic_auth'
    MLFLOW_TRACKING_URI: http://${mlplatform_ip}:5001
    MLFLOW_S3_ENDPOINT_URL: http://${mlplatform_ip}:9000
    AWS_ACCESS_KEY_ID: minioadmin
    AWS_SECRET_ACCESS_KEY: minioadmin
    FEAST_REGISTRY_PATH: /feast/registry.db
    AIRFLOW__METRICS__STATSD_ON: 'false'
    CI_COMMIT_SHA: local
    CI_COMMIT_BRANCH: local
    CI_PIPELINE_ID: ''
  volumes:
    - /opt/mlops/airflow/dags:/opt/airflow/dags
    - /opt/mlops/airflow/logs:/opt/airflow/logs
    - /opt/mlops/airflow/plugins:/opt/airflow/plugins
    - /opt/mlops/feast:/feast
    - /opt/mlops/data:/data

services:

  # ─── Airflow 초기화 ──────────────────────────────────────────────────────────
  airflow-init:
    <<: *airflow-common
    container_name: mlops-airflow-init
    command:
      - bash
      - -c
      - |
        airflow db migrate &&
        airflow users create \
          --username admin \
          --password admin \
          --firstname Admin \
          --lastname User \
          --role Admin \
          --email admin@example.com

  # ─── Airflow 웹서버 ──────────────────────────────────────────────────────────
  airflow-webserver:
    <<: *airflow-common
    container_name: mlops-airflow-webserver
    command: webserver
    ports:
      - "8080:8080"
    healthcheck:
      test: ["CMD", "curl", "--fail", "http://localhost:8080/health"]
      interval: 10s
      retries: 5
    depends_on:
      airflow-init:
        condition: service_completed_successfully
    restart: unless-stopped

  # ─── Airflow 스케줄러 ─────────────────────────────────────────────────────────
  airflow-scheduler:
    <<: *airflow-common
    container_name: mlops-airflow-scheduler
    command: scheduler
    depends_on:
      airflow-init:
        condition: service_completed_successfully
    restart: unless-stopped
COMPOSE

cd /opt/mlops
docker compose up airflow-init
docker compose up -d airflow-webserver airflow-scheduler

echo "[$(date '+%Y-%m-%d %H:%M:%S')] ① mlops-airflow user-data 완료"
