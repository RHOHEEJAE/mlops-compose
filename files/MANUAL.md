# MLOps Docker Compose 환경 매뉴얼 (macOS)

---

## 전체 구성

```
mlops-compose/
  ├── docker-compose.yaml           ← 전체 서비스 정의
  ├── .env                          ← 환경변수 (setup.sh가 자동 생성)
  ├── airflow/
  │   └── dags/
  │       └── ml_pipeline.py        ← ML 파이프라인 DAG
  ├── feast/
  │   ├── feature_store.yaml        ← Feast 설정
  │   └── features.py               ← 피처 정의
  ├── data/
  │   └── item_features.parquet     ← 생성된 학습 데이터 (자동 생성)
  └── scripts/
      ├── setup.sh                  ← 초기 설정 (처음 한 번)
      ├── start.sh                  ← 서비스 시작
      ├── demo.sh                   ← 데모 파이프라인 실행
      └── stop.sh                   ← 서비스 종료
```

---

## 구성 서비스 및 역할

| 서비스 | 포트 | 역할 |
|---|---|---|
| PostgreSQL | 5432 | MLflow DB + Airflow 메타데이터 DB + Feast 오프라인 스토어 |
| MinIO | 9000/9001 | 로컬 S3. 모델 파일 + 피처 데이터 저장 |
| MLflow | 5001 | 실험 추적 + 모델 레지스트리 |
| Redis | 6379 | Feast 온라인 스토어. 실시간 피처 저지연 조회 |
| Airflow Webserver | 8080 | DAG 관리 및 모니터링 UI |
| Airflow Scheduler | - | DAG 스케줄링 및 태스크 실행 |

---

## 파이프라인 흐름

```
[generate_data]
  Iris 데이터 생성
  Feast 피처 컬럼 추가 (price, click_count, purchase_count)
  /data/item_features.parquet 저장
        ↓
[feast_materialize]
  feast apply   → 피처 정의를 Feast Registry에 등록
  feast materialize → 오프라인(Parquet) → 온라인(Redis) 동기화
        ↓
[train_model]
  Parquet에서 피처 로드
  RandomForest 학습
  MLflow에 파라미터/메트릭/모델 자동 기록
        ↓
[evaluate_model]
  accuracy >= 0.9 기준으로 자동 통과/실패 판단
  실패 시 파이프라인 자동 중단
        ↓
[register_model]
  MLflow Model Registry에 Staging으로 자동 등록
  버전 관리 시작
```

---

## 사전 준비

### Docker Desktop 설치 및 설정

```
Docker Desktop 설치: https://www.docker.com/products/docker-desktop

설치 후 Settings → Resources
  → Memory: 8GB 이상
  → CPU: 4 이상
  → Apply & Restart
```

설치 확인
```bash
docker --version
docker compose version
```

---

## 설치 및 실행

### 1. 초기 설정 (처음 한 번만)

> Python 패키지 설치, 환경변수 파일 생성, 폴더 권한 설정을 자동으로 처리한다.

```bash
cd ~/mlops-compose
bash scripts/setup.sh
```

---

### 2. 서비스 시작

> Docker Compose로 전체 서비스를 시작한다. 최초 실행 시 이미지 다운로드로 5~10분 소요된다.

```bash
bash scripts/start.sh
```

완료되면 아래 UI에 접속 가능하다.

| 서비스 | 주소 | ID | PW |
|---|---|---|---|
| MinIO | http://localhost:9001 | minioadmin | minioadmin |
| MLflow | http://localhost:5001 | - | - |
| Airflow | http://localhost:8080 | admin | admin |

---

### 3. 데모 파이프라인 실행

> Airflow DAG를 트리거하고 파이프라인 실행 상태를 모니터링한다.

```bash
bash scripts/demo.sh
```

---

### 4. 서비스 종료

```bash
bash scripts/stop.sh
```

데이터 완전 초기화 (볼륨까지 삭제)
```bash
docker compose down -v
```

---

## 데모 시나리오

---

### 1. 전체 아키텍처 설명

```
[ 개발자 ]
    ↓ DAG 트리거
[ Airflow ]                  ← 파이프라인 오케스트레이션
    ↓
[ Feast ]                    ← Feature Store (피처 정의/저장/조회)
  ├── 오프라인: Parquet 파일
  └── 온라인: Redis
    ↓
[ MLflow ]                   ← 실험 추적 + 모델 레지스트리
    ↓ 모델 파일 저장
[ MinIO ]                    ← 로컬 S3 스토리지
    ↓
[ PostgreSQL ]               ← MLflow DB + Airflow 메타데이터
```

---

### 2. Airflow UI — 파이프라인 실행

```
브라우저 → http://localhost:8080
  ID: admin / PW: admin

→ DAGs 클릭
→ ml_pipeline 클릭
→ Graph 탭 클릭
→ Trigger DAG 버튼 클릭 (▶)

파이프라인 흐름 시각화:
  generate_data → feast_materialize → train_model → evaluate_model → register_model

각 태스크 클릭 → Logs 탭 → 실행 로그 확인
```

---

### 3. MLflow UI — 실험 결과 확인

```
브라우저 → http://localhost:5001

→ Experiments → mlops-compose-demo
→ airflow-pipeline-run 클릭

확인 포인트:
  Parameters → n_estimators, max_depth, features, dataset
  Metrics    → accuracy, f1_score
  Artifacts  → random-forest-model (MinIO에 저장)

→ Models 탭 → iris-random-forest 모델 등록 확인
  버전 관리: v1 → Staging
```

---

### 4. MinIO UI — 모델 파일 저장 확인

```
브라우저 → http://localhost:9001
  ID: minioadmin / PW: minioadmin

→ Buckets → mlflow-artifacts
→ 폴더 탐색
  mlflow-artifacts/
    └── [experiment_id]/
          └── [run_id]/
                └── artifacts/
                      └── random-forest-model/
                            └── model.pkl

→ Buckets → feast-offline
→ 피처 데이터 저장 확인
```

---

### 5. Feast Feature Store 확인

```bash
# Feast 피처 스토어 상태 확인
docker compose exec airflow-webserver bash -c "
  cd /feast && feast feature-views list
"
```

```bash
# 온라인 스토어(Redis)에서 피처 조회 확인
docker compose exec redis redis-cli keys "*"
```

---

## 트러블슈팅

### 서비스가 시작되지 않을 때

```bash
# 컨테이너 상태 확인
docker compose ps

# 특정 서비스 로그 확인
docker compose logs mlflow
docker compose logs airflow-webserver
docker compose logs postgres
```

### Airflow DAG가 보이지 않을 때

```bash
# DAG 파일 확인
docker compose exec airflow-webserver airflow dags list

# DAG 파싱 에러 확인
docker compose exec airflow-webserver airflow dags list-import-errors
```

### MLflow 연결 오류

```bash
# MLflow 상태 확인
curl http://localhost:5001/health

# MLflow 로그 확인
docker compose logs mlflow
```

### 전체 초기화

```bash
docker compose down -v
bash scripts/setup.sh
bash scripts/start.sh
```

---

## Kubernetes 버전과 비교

| 항목 | Docker Compose (지금) | Kubernetes (이전) |
|---|---|---|
| 난이도 | 낮음 | 높음 |
| 설치 시간 | 5~10분 | 30분+ |
| 리소스 | 적게 사용 | 많이 사용 |
| 파이프라인 | Airflow | Argo Workflows |
| 배포 자동화 | 없음 | Argo CD (GitOps) |
| 운영 환경 유사도 | 낮음 | 높음 |
| 데모/개발용 | ✅ 적합 | 가능하지만 무거움 |
| 운영 환경 전환 | ECS/EKS로 전환 필요 | EKS로 바로 전환 |
