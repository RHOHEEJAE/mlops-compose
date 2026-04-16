#!/bin/bash
# =================================================
# setup.sh
# Docker Compose MLOps 환경 초기 설정
# 실행: bash scripts/setup.sh
# =================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

echo "================================================="
echo "  MLOps Docker Compose 환경 설정 시작"
echo "================================================="

# -------------------------------------------------
# 1. Docker 설치 확인
# -------------------------------------------------
echo ""
echo "[1/4] Docker 설치 확인..."
if ! command -v docker &>/dev/null; then
  echo "  ❌ Docker가 설치되어 있지 않아요."
  echo "  Docker Desktop 설치: https://www.docker.com/products/docker-desktop"
  exit 1
fi

if ! command -v docker-compose &>/dev/null && ! docker compose version &>/dev/null; then
  echo "  ❌ Docker Compose가 설치되어 있지 않아요."
  exit 1
fi
echo "  ✅ Docker $(docker --version | awk '{print $3}') 확인"

# -------------------------------------------------
# 2. 필요 패키지 설치 확인
# -------------------------------------------------
echo ""
echo "[2/4] 필요 패키지 확인..."
if ! command -v pip &>/dev/null; then
  echo "  ❌ pip가 설치되어 있지 않아요."
  exit 1
fi

pip install "feast>=0.36.0" "mlflow>=3.11.1,<4" scikit-learn pandas pyarrow redis -q
echo "  ✅ Python 패키지 설치 완료"

# -------------------------------------------------
# 3. 환경변수 파일 생성
# -------------------------------------------------
echo ""
echo "[3/4] 환경변수 파일 생성..."
cat > "$ROOT_DIR/.env" <<EOF
AIRFLOW_UID=$(id -u)
MLFLOW_TRACKING_URI=http://localhost:5001
MLFLOW_S3_ENDPOINT_URL=http://localhost:9000
AWS_ACCESS_KEY_ID=minioadmin
AWS_SECRET_ACCESS_KEY=minioadmin
EOF
echo "  ✅ .env 파일 생성 완료"

# -------------------------------------------------
# 4. 데이터 폴더 권한 설정
# -------------------------------------------------
echo ""
echo "[4/4] 폴더 권한 설정..."
mkdir -p "$ROOT_DIR/airflow/logs"
mkdir -p "$ROOT_DIR/airflow/dags"
mkdir -p "$ROOT_DIR/airflow/plugins"
mkdir -p "$ROOT_DIR/data"
chmod -R 777 "$ROOT_DIR/airflow/logs"
echo "  ✅ 폴더 권한 설정 완료"

echo ""
echo "================================================="
echo "  ✅ 초기 설정 완료!"
echo "  다음 단계: bash scripts/start.sh"
echo "================================================="
