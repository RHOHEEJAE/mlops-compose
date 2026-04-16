#!/bin/bash
# =================================================
# demo.sh
# 데모 파이프라인 실행 스크립트
# 실행: bash scripts/demo.sh
# =================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

echo "================================================="
echo "  MLOps 데모 파이프라인 실행"
echo "================================================="

# Airflow DAG 트리거
echo ""
echo "Airflow DAG 트리거 중..."
docker compose exec airflow-webserver \
  airflow dags trigger ml_pipeline

echo ""
echo "✅ 파이프라인 실행 시작!"
echo ""
echo "================================================="
echo "  파이프라인 흐름"
echo "================================================="
echo ""
echo "  1. generate_data      → Iris 데이터 생성 + Parquet 저장"
echo "  2. feast_materialize  → Feast Feature Store 피처 적재"
echo "  3. train_model        → RandomForest 학습 + MLflow 기록"
echo "  4. evaluate_model     → 성능 기준 통과 여부 판단"
echo "  5. register_model     → MLflow Model Registry 등록"
echo ""
echo "================================================="
echo "  실시간 확인 방법"
echo "================================================="
echo ""
echo "  Airflow UI  →  http://localhost:8080"
echo "              →  DAGs → ml_pipeline → Graph"
echo "              →  각 태스크 클릭 → Logs"
echo ""
echo "  MLflow UI   →  http://localhost:5001"
echo "              →  mlops-compose-demo 실험 확인"
echo ""
echo "  MinIO UI    →  http://localhost:9001"
echo "              →  mlflow-artifacts 버킷 확인"
echo ""

# 실행 상태 모니터링
echo "================================================="
echo "  파이프라인 상태 모니터링 (10초마다 갱신)"
echo "  종료: Ctrl+C"
echo "================================================="
echo ""

while true; do
  STATUS=$(docker compose exec -T airflow-webserver \
    airflow dags list-runs -d ml_pipeline --output json 2>/dev/null \
    | python3 -c "
import sys, json
try:
    data = json.load(sys.stdin)
    if data:
        print(data[0]['state'])
    else:
        print('waiting')
except:
    print('waiting')
  ")

  TIMESTAMP=$(date '+%H:%M:%S')
  echo "  [$TIMESTAMP] 상태: $STATUS"

  if [ "$STATUS" = "success" ]; then
    echo ""
    echo "================================================="
    echo "  ✅ 파이프라인 완료!"
    echo "================================================="
    echo ""
    echo "  결과 확인:"
    echo "  MLflow  →  http://localhost:5001"
    echo "          →  mlops-compose-demo → airflow-pipeline-run"
    echo "          →  파라미터, 메트릭, 모델 파일 확인"
    echo ""
    echo "  MinIO   →  http://localhost:9001"
    echo "          →  mlflow-artifacts 버킷 → 모델 파일 확인"
    break
  elif [ "$STATUS" = "failed" ]; then
    echo ""
    echo "  ❌ 파이프라인 실패"
    echo "  Airflow UI에서 로그 확인: http://localhost:8080"
    break
  fi

  sleep 10
done
