#!/bin/bash
# =================================================
# start.sh
# Docker Compose 서비스 시작
# 실행: bash scripts/start.sh
# =================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

echo "================================================="
echo "  MLOps Docker Compose 서비스 시작"
echo "================================================="

cd "$ROOT_DIR"

# 서비스 시작
echo ""
echo "서비스 시작 중... (최초 실행 시 이미지 다운로드로 5~10분 소요)"
docker compose up -d

# 서비스 상태 확인
echo ""
echo "서비스 상태 확인 중..."
sleep 10

echo ""
echo "컨테이너 상태:"
docker compose ps

# Airflow 준비 대기
echo ""
echo "Airflow 초기화 대기 중... (약 30초)"
for i in {1..12}; do
  if curl -s http://localhost:8080/health | grep -q "healthy"; then
    echo "  ✅ Airflow 준비 완료"
    break
  fi
  echo "  ⏳ 대기 중... ($i/12)"
  sleep 5
done

echo ""
echo "================================================="
echo "  접속 정보"
echo "================================================="
echo ""
echo "  MinIO    →  http://localhost:9001"
echo "           →  ID: minioadmin / PW: minioadmin"
echo ""
echo "  MLflow   →  http://localhost:5001"
echo ""
echo "  Airflow  →  http://localhost:8080"
echo "           →  ID: admin / PW: admin"
echo ""
echo "================================================="
echo ""
echo "다음 단계: bash scripts/demo.sh"
