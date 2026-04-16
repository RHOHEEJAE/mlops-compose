# 커머스 카테고리 추천 MLOps 데모

Docker Compose 기반 로컬 MLOps 파이프라인 데모입니다.  
추천 API는 **`customer_id` 하나**만 넘기면 되고, 서버가 DB·Redis·모델을 조합해 **구매 성향에 맞는 상품 카테고리**를 확률과 함께 돌려줍니다.  
Airflow, Feast, MLflow, MinIO, Redis, FastAPI를 연동해 데이터 적재부터 모델 서빙·자동 재학습까지 전체 흐름을 담았습니다.

---

## 아키텍처

```
┌──────────────────────────────────────────────────────────────┐
│                      Airflow (8080)                          │
│    commerce_pipeline          retrain_pipeline               │
└──────────┬───────────────────────────┬───────────────────────┘
           │                           │
           ▼                           ▼
┌──────────────────┐        ┌──────────────────────────────────┐
│ PostgreSQL (5432)│        │          MLflow (5001)           │
│  DB feast:       │        │   실험 추적 / 모델 레지스트리    │
│  · customer_     │        │  · customer-category-classifier  │
│    features      │        │  · customer-similarity-model     │
│  · customer_meta │        └──────────────┬───────────────────┘
│  · inference_    │                       │ 모델 아티팩트
│    logs          │        ┌──────────────▼───────────────────┐
│  (+ DB airflow,  │        │    MinIO API 9000 / 콘솔 9001    │
│   mlflow 메타)   │        │      mlflow-artifacts 버킷       │
└────────┬─────────┘        └──────────────────────────────────┘
         │ feast
         │ materialize
         ▼
┌──────────────────┐
│   Redis (6379)   │
│  Feast 온라인    │
│  스토어          │
└──────────────────┘

클라이언트 ────────────► FastAPI Serving (8000)
                           (내부에서 Feast Server 6566 호출)
                           POST /predict/commerce
                           POST /model/reload
                           GET  /health
                                 │
                    ┌────────────┴────────────┐
                    │                         │
              기존 고객                    신규 고객
    (customer_features 행 있음)   (customer_features 행 없음)
                    │                         │
             Feast/Redis              KNN 유사도 모델
             피처 조회                 유사 고객 탐색
                    │                         │
                    └────────────┬────────────┘
                                 │
                    카테고리 추천 모델 (RandomForest)
                                 │
                    inference_logs 저장 (신규 고객만)
                                 │
                         retrain_pipeline DAG
```

---

## 추론 흐름

**엔드포인트는 하나**, `customer_id`만 전달하면 기존/신규 고객을 자동 판단합니다.

**판별 규칙:** PostgreSQL `feast` DB의 **`customer_features` 테이블에 해당 `customer_id` 행이 있으면 기존 고객**, 없으면 **신규 고객**으로 본다.  
(데모 데이터에서는 기존 300명만 `customer_features`에 있고, 가입만 한 50명은 `customer_meta`에만 있다.)

### 기존 고객 (`customer_features`에 행 있음)

```
POST /predict/commerce {"customer_id": 42}
        │
        ▼
PostgreSQL customer_features 에 customer_id=42 행 존재? → 예 (기존 고객)
        │
        ▼
Feast Feature Server → Redis
  → 실제 구매 이력 피처 조회 (없으면 동일 행을 DB에서 폴백)
        │
        ▼
카테고리 추천 모델 (RandomForest)
  → feature_source: "feast_redis" 또는 "postgres_customer_features"
```

### 신규 고객 (`customer_features`에 행 없음)

```
POST /predict/commerce {"customer_id": 310}
        │
        ▼
PostgreSQL customer_features 에 customer_id=310 행 없음 → 신규 고객
        │
        ▼
customer_meta 테이블 조회
  → 가입 시 등록한 기본 프로필 조회 (age, gender, region, membership_level ...)
        │
        ▼
KNN 유사도 모델 (customer-similarity-model)
  → 가장 유사한 기존 고객 ID 탐색
        │
        ▼
Feast Feature Server → Redis
  → 유사 고객의 구매 이력 피처 조회 (없으면 DB `customer_features` 폴백)
        │
        ▼
카테고리 추천 모델 (RandomForest)
  → feature_source: "similar_customer:{유사 고객 ID}" (유사 고객 피처를 못 가져오면 `customer_meta_direct`)
        │
        ▼
inference_logs 저장 (백그라운드) → retrain_pipeline 활용
```

### 고객 데이터 구조

| 테이블 | 고객 수 | 내용 | 용도 |
|--------|---------|------|------|
| `customer_meta` | 350명 (1~350) | 기본 프로필 (가입 시 수집) | **전체 등록 고객** 메타; 신규 경로에서 KNN 입력 |
| `customer_features` | 300명 (1~300) | 구매 이력 포함 학습·서빙 피처 | **행 유무 = 기존/신규 판별** + Feast 오프라인 스토어 |
| Redis (Feast 온라인) | 기존 고객분만 | 실시간 조회용 피처 캐시 | 기존 고객 추론(우선) |

---

## 서비스 목록

| 서비스 | 포트 | 설명 |
|--------|------|------|
| Airflow | 8080 | DAG 관리 UI (admin / admin) |
| MLflow | 5001 | 실험 추적 및 모델 레지스트리 |
| MLflow Serving | 5002 | RandomForest 직접 호출용 (POST /invocations). `commerce_pipeline` 후 Production 모델이 있어야 기동에 실패하지 않음 |
| FastAPI | 8000 | 카테고리 추천 API (Swagger: /docs) |
| Feast Feature Server | 6566 | 온라인 피처 HTTP API (`/get-online-features`) |
| **Feast Web UI** | **8888** | 레지스트리 기준 엔티티·피처 뷰·데이터 소스 브라우징 (`feast ui`) |
| MinIO | 9000 (S3 API), 9001 (웹 콘솔) | 아티팩트·버킷 (minioadmin / minioadmin) |
| PostgreSQL | 5432 | DB `feast`: 피처·메타·로그 / DB `airflow`·`mlflow`: 오케스트레이션·실험 메타 |
| Redis | 6379 | Feast 온라인 스토어 |
| RedisInsight | 5540 | Redis 데이터 시각화 UI |

### Feast Web UI (선택)

`docker compose up -d` 시 **`feast-ui`** 컨테이너가 같이 뜨면 브라우저에서 **http://localhost:8888** 로 접속합니다.

- **`commerce_pipeline`의 `feast apply` 이후**에 갱신된 **`registry.db`** 내용(엔티티, `customer_features` 피처 뷰 등)을 시각적으로 확인할 수 있습니다.
- UI 안 **Curl 생성기** 등에서 Feature Server를 부를 때는 브라우저 기준 **http://localhost:6566** 이 열려 있어야 합니다(기본값과 동일).

---

## 빠른 시작

### 1. 전체 서비스 기동

```bash
cd files
docker compose up -d
```

이미지를 다시 빌드할 때는 서비스 이름이 `airflow`가 아니라 **`airflow-webserver`**(또는 `airflow-scheduler`)입니다.  
`mlflow` / `mlflow-serving`은 **로컬 Dockerfile이 없고** `ghcr.io/mlflow/mlflow:…` 를 그대로 쓰므로 `docker compose build` 대상이 아닙니다. 버전을 바꾼 뒤에는 **pull** 하세요.

```bash
docker compose build --no-cache airflow-webserver fastapi-serving
docker compose pull mlflow mlflow-serving
```

### 2. commerce_pipeline DAG 실행

http://localhost:8080 (admin / admin) 접속 후 `commerce_pipeline` 트리거

```
generate_commerce_data
    → feast_materialize
        → train_category_model → register_category_model
                                    → train_similarity_model → register_similarity_model
```

완료까지 약 3~5분 소요됩니다.

### 3. FastAPI에 Production 모델 반영

DAG가 끝난 뒤 한 번 호출하면 서버가 MLflow에서 최신 `Production` 모델을 읽습니다. (이미 떠 있는 컨테이너는 자동으로 다시 빌드되지 않습니다.)

```bash
curl -X POST http://localhost:8000/model/reload
```

### 4. 추천 API 테스트

**기존 고객 (customer_id 조회)**
```bash
curl -X POST http://localhost:8000/predict/commerce \
  -H "Content-Type: application/json" \
  -d '{"customer_id": 42}'
```

**신규 고객 (`customer_features`에 행 없음 → `customer_meta` + KNN 경로, 역시 `customer_id`만)**

데모에서는 `customer_id` 301~350이 신규(가입만 한 프로필)입니다.

```bash
curl -X POST http://localhost:8000/predict/commerce \
  -H "Content-Type: application/json" \
  -d '{"customer_id": 349}'
```

**신규 고객 응답 예시:** (유사 고객 ID는 실행마다 달라질 수 있음)

```json
{
  "customer_id": 310,
  "recommended_category": "home",
  "category_probabilities": {
    "beauty": 0.19,
    "books": 0.12,
    "electronics": 0.06,
    "fashion": 0.04,
    "food": 0.21,
    "home": 0.35,
    "sports": 0.02
  },
  "features_used": {
    "age": 59,
    "gender": "other",
    "region": "daejeon",
    "membership_level": "gold",
    "total_purchase_amount": 566221.0,
    "purchase_count": 33,
    "avg_order_value": 17158.0,
    "days_since_last_purchase": 361
  },
  "feature_source": "similar_customer:145",
  "similar_customer_id": 145
}
```

`features_used`는 **유사 기존 고객의 구매 이력 피처**(Redis에서 조회한 값)이며, 신규 고객 본인의 가입 프로필은 서버 내부에서 KNN 입력으로만 씁니다.

**`inference_logs` 테이블:** 기존 고객(`customer_features`에 행 있음, 예: `42`) 호출만 반복하면 **로그가 쌓이지 않습니다.**  
`retrain_pipeline`은 신규 추론 결과를 재학습에 쓰기 위해, **신규 고객 경로**(예: `301`~`350`)에서만 응답 직후 백그라운드로 `INSERT` 합니다.  
옛날에 만든 DB에는 `customer_id` 컬럼이 없을 수 있는데, FastAPI 기동 시 `ALTER TABLE ... ADD COLUMN IF NOT EXISTS`로 맞춥니다. 적재가 안 되면 **서빙 컨테이너 재시작** 후 신규 ID로 다시 호출해 보세요.

Swagger UI: http://localhost:8000/docs

---

## 파이프라인 상세

### commerce_pipeline

고객 데이터를 생성하고 두 개의 모델을 학습합니다.

```
[Task 1] generate_commerce_data
  - 기존 고객 300명: 합성 구매 이력 + 카테고리 레이블 (특성과 상관)
  - PostgreSQL feast.customer_features 에 저장 (Feast 오프라인 소스)
  - 전체 350명(기존 300 + 신규 50) 프로필 → feast.customer_meta 저장

[Task 2] feast_materialize
  - feast apply              → 피처 정의 레지스트리 등록
  - feast materialize-incremental → PostgreSQL → Redis 동기화

[Task 3] train_category_model
  - 인코딩: gender     (female=0, male=1, other=2)
  - 인코딩: region     (busan=0, daegu=1, daejeon=2, incheon=3, seoul=4)
  - 인코딩: membership (bronze=0, gold=1, silver=2, vip=3)
  - 타겟:   beauty=0, books=1, electronics=2, fashion=3, food=4, home=5, sports=6
  - RandomForest(n_estimators=100, max_depth=10) 학습
  - MLflow 실험 기록: commerce

[Task 4] register_category_model
  - MLflow 모델명: customer-category-classifier → Production 등록

[Task 5] train_similarity_model
  - KNN(n_neighbors=1, metric=euclidean) + StandardScaler
  - 300명의 인코딩된 피처 벡터 학습
  - 신규 고객(`customer_meta` 프로필 벡터)에 대해 가장 유사한 기존 customer_id 반환
  - MLflow 실험 기록: commerce

[Task 6] register_similarity_model
  - MLflow 모델명: customer-similarity-model → Production 등록
```

### retrain_pipeline (자동 재학습)

매일 자정 자동 실행. 신규 고객 추론 로그가 쌓이면 카테고리 모델을 재학습합니다.

```
[Task 1] check_new_data
  - inference_logs 건수 확인
  - 30건 미만이면 SKIP

[Task 2] retrain_model
  - customer_features(기존 300건) + inference_logs(신규) 병합
  - 동일한 RandomForest로 재학습
  - MLflow 실험 기록: commerce-retrain

[Task 3] compare_and_register
  - 새 모델 accuracy >= 기존 Production accuracy → Production 교체
  - 성능 저하 시 SKIP (기존 모델 유지)

[Task 4] reload_serving
  - POST /model/reload → FastAPI 재시작 없이 최신 모델 적용
```

---

## MLflow 모델

| 모델 이름 | 알고리즘 | 용도 |
|-----------|---------|------|
| `customer-category-classifier` | RandomForest | 피처 → 추천 카테고리 분류 |
| `customer-similarity-model` | KNN + StandardScaler | 신규 고객 → 유사 기존 고객 탐색 (콜드 스타트 해결) |

---

## 입력값 가이드 (`POST /predict/commerce`)

| 필드 | 타입 | 설명 |
|------|------|------|
| `customer_id` | int | **유일한 입력.** 기존/신규는 서버가 `customer_features` 행 유무로 판단 |

신규 고객의 연령·성별·지역 등 **가입 프로필**은 요청 본문이 아니라, `commerce_pipeline`이 적재한 PostgreSQL `customer_meta`에서 읽습니다.  
운영 환경에서는 회원 가입/정보 변경 시 `customer_meta`를 갱신하면 동일한 단일 엔드포인트로 처리할 수 있습니다.

---

## FastAPI 엔드포인트

| 메서드 | 경로 | 설명 |
|--------|------|------|
| POST | /predict/commerce | 카테고리 추천 (기존/신규 고객 통합 엔드포인트) |
| POST | /model/reload | MLflow Production 모델 재로드 |
| GET | /health | 서비스 상태, 모델 로드 여부, DB 연결 시 inference_logs·customer_meta 건수 |

---

## MLflow Serving 직접 호출 (테스트용)

```bash
# 인코딩 값을 직접 입력 (feature_source: feast_redis 결과와 동일 형식)
curl -X POST http://localhost:5002/invocations \
  -H "Content-Type: application/json" \
  -d '{
    "dataframe_records": [{
      "age": 28,
      "gender_encoded": 0,
      "region_encoded": 4,
      "membership_encoded": 1,
      "total_purchase_amount": 350000,
      "purchase_count": 12,
      "avg_order_value": 29000,
      "days_since_last_purchase": 7
    }]
  }'

# 응답: {"predictions": [3]}  → 3 = fashion
```

**카테고리 디코딩:** 0=beauty / 1=books / 2=electronics / 3=fashion / 4=food / 5=home / 6=sports

---

## 모니터링 (선택)

```bash
# 모니터링 포함 기동 (Prometheus + Grafana + StatsD)
docker compose --profile monitoring up -d

# Grafana:    http://localhost:3000  (admin / admin)
# Prometheus: http://localhost:9090
```

---

## 디렉토리 구조

```
mlops-compose/
├── .gitlab-ci.yml                  # GitLab CI/CD 파이프라인 (test → build → deploy)
└── files/
    ├── docker-compose.yaml
    ├── README.md
    ├── MANUAL.md                       # 공통 MLOps 스택 매뉴얼 (선택)
    ├── airflow/
    │   ├── Dockerfile
    │   └── dags/
    │       ├── commerce_pipeline.py    # 커머스 학습 (데이터·Feast·두 모델·Production 등록)
    │       └── retrain_pipeline.py     # inference_logs 기반 재학습 + /model/reload
    ├── feast/
    │   ├── Dockerfile
    │   ├── feature_store.yaml
    │   └── commerce_features.py        # customer_features FeatureView
    ├── serving/
    │   ├── Dockerfile
    │   └── main.py                     # FastAPI ( /predict/commerce, /model/reload, /health )
    ├── tests/
    │   └── test_dags.py                # DAG 문법·구조 검증 (GitLab CI test 스테이지)
    ├── data/                           # 볼륨 마운트용 (필요 시)
    ├── monitoring/                     # --profile monitoring
    │   ├── prometheus/prometheus.yml
    │   └── grafana/provisioning/
    └── scripts/
        ├── init-db.sh                  # feast/mlflow DB 생성 (컨테이너 최초 기동 시)
        ├── setup.sh
        ├── start.sh
        ├── stop.sh
        └── demo.sh                     # Iris 데모용 (ml_pipeline DAG 있을 때)
```

---

## GitLab CI/CD

루트의 `.gitlab-ci.yml`이 코드 푸시 시 자동으로 실행됩니다.

### 파이프라인 구조

```
push / MR
    │
    ▼
[test]  test-dags
    │   · DAG 문법 오류 검사
    │   · 필수 속성 (dag_id, default_args, schedule_interval)
    │   · MLflow git 태깅 코드 포함 여부
    │   · 태스크 의존 관계 선언 여부
    │
    ▼  (main 브랜치만)
[build] build-airflow / build-fastapi / build-feast
    │   · Docker 이미지 빌드
    │   · GitLab Container Registry 푸시
    │     $CI_REGISTRY_IMAGE/<서비스>:<커밋SHA>
    │     $CI_REGISTRY_IMAGE/<서비스>:latest
    │
    ▼  (main 브랜치만)
[deploy] deploy-dags
        · rsync로 DAG + Feast 피처 정의를 배포 서버에 동기화
        · Airflow 스케줄러에 DAG 재직렬화 알림
```

### GitLab CI/CD Variables 설정

GitLab 프로젝트 → Settings → CI/CD → Variables에 아래 항목을 등록해야 deploy 스테이지가 동작합니다.

| 변수명 | 설명 | 예시 |
|--------|------|------|
| `SSH_PRIVATE_KEY` | 배포 서버 SSH 개인키 | `-----BEGIN OPENSSH...` |
| `DEPLOY_USER` | SSH 접속 계정 | `ubuntu` |
| `DEPLOY_HOST` | 배포 서버 IP 또는 호스트명 | `192.168.1.10` |
| `DEPLOY_PATH` | 서버 내 프로젝트 경로 | `/home/ubuntu/mlops-compose` |

### MLflow 모델-코드 추적

`commerce_pipeline`·`retrain_pipeline` DAG의 모든 MLflow run에 GitLab CI 정보가 자동으로 태깅됩니다.

```
MLflow UI → Runs → Tags
  git_commit:         abc1234f  (CI_COMMIT_SHA)
  git_branch:         main      (CI_COMMIT_BRANCH)
  gitlab_pipeline_id: 987654    (CI_PIPELINE_ID)
  trigger:            retrain_pipeline  (retrain 전용)
```

로컬에서 `docker compose up` 으로 실행하면 `git_commit: local`로 기록됩니다.
