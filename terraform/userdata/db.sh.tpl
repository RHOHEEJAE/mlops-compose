#!/bin/bash
set -euo pipefail
exec > /var/log/user-data.log 2>&1

echo "[$(date '+%Y-%m-%d %H:%M:%S')] ② mlops-db user-data 시작"

# ── 패키지 설치 ────────────────────────────────────────────────────────────────
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y docker.io awscli curl

# Docker Compose v2 플러그인
mkdir -p /usr/local/lib/docker/cli-plugins
curl -fsSL "https://github.com/docker/compose/releases/download/v2.24.5/docker-compose-linux-x86_64" \
  -o /usr/local/lib/docker/cli-plugins/docker-compose
chmod +x /usr/local/lib/docker/cli-plugins/docker-compose

systemctl enable docker
systemctl start docker

# ── EBS 볼륨 마운트 (/dev/xvdf → /data/postgres) ───────────────────────────────
echo "[$(date '+%Y-%m-%d %H:%M:%S')] EBS 볼륨 대기 중..."
for i in {1..30}; do
  [ -e /dev/xvdf ] && break
  sleep 3
done

if ! blkid /dev/xvdf | grep -q ext4; then
  mkfs.ext4 /dev/xvdf
fi
mkdir -p /data/postgres
echo "/dev/xvdf /data/postgres ext4 defaults,nofail 0 2" >> /etc/fstab
mount -a

# ── S3에서 init 스크립트 다운로드 ───────────────────────────────────────────────
mkdir -p /opt/mlops/scripts
aws s3 cp s3://${s3_bucket}/scripts/init-db.sh /opt/mlops/scripts/init-db.sh
chmod +x /opt/mlops/scripts/init-db.sh

# ── docker-compose.yml 생성 ───────────────────────────────────────────────────
mkdir -p /opt/mlops
cat > /opt/mlops/docker-compose.yml << 'COMPOSE'
version: '3.8'

services:
  postgres:
    image: postgres:15
    container_name: mlops-postgres
    environment:
      POSTGRES_USER: airflow
      POSTGRES_PASSWORD: airflow
      POSTGRES_DB: airflow
      POSTGRES_MULTIPLE_DATABASES: mlflow,feast
    volumes:
      - /data/postgres:/var/lib/postgresql/data
      - /opt/mlops/scripts/init-db.sh:/docker-entrypoint-initdb.d/init-db.sh
    ports:
      - "5432:5432"
    healthcheck:
      test: ["CMD", "pg_isready", "-U", "airflow"]
      interval: 10s
      timeout: 5s
      retries: 10
    restart: unless-stopped
COMPOSE

cd /opt/mlops
docker compose up -d

echo "[$(date '+%Y-%m-%d %H:%M:%S')] ② mlops-db user-data 완료"
