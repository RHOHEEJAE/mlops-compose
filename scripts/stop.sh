#!/bin/bash
# =================================================
# stop.sh
# Docker Compose 서비스 종료
# 실행: bash scripts/stop.sh
# =================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

cd "$ROOT_DIR"

echo "================================================="
echo "  MLOps Docker Compose 서비스 종료"
echo "================================================="
echo ""

# 데이터 보존하면서 종료
docker compose down

echo ""
echo "✅ 서비스 종료 완료"
echo ""
echo "데이터는 보존됩니다. 완전히 초기화하려면:"
echo "  docker compose down -v"
