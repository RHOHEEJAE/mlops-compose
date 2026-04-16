# MLOps Docker Compose → AWS / Terraform 참조서

이 문서는 `mldocker-compose/docker-compose.yaml`에 정의된 **컨테이너·포트·의존 관계**를, 이미 확정된 **EC2 Name 태그 역할 분리**와 맞춰 AWS 담당자(보안 그룹, 라우팅, 변수 설계)가 Terraform에 반영하기 쉽게 정리한 것입니다. GitLab CE(`mlops-gitlab`)는 본 Compose에 포함되지 않으며, Airflow가 참조하는 CI 환경변수만 연계됩니다.

---

## 1. EC2 Name 태그 ↔ Compose 서비스 매핑

| # | Name 태그 (EC2) | Compose 서비스 (논리 그룹) | 비고 |
|---|-----------------|----------------------------|------|
| 1 | `mlops-airflow` | `airflow-webserver`, `airflow-scheduler`, `airflow-init` | init은 기동 시 1회성에 가깝게 동작 |
| 2 | `mlops-db` | `postgres` | DB: `airflow`, `mlflow`, `feast` (init 스크립트로 생성) |
| 3 | `mlops-mlplatform` | `minio`, `minio-init`, `mlflow`, `mlflow-serving` | S3 호환 스토어 + MLflow UI/서빙 |
| 4 | `mlops-feast` | `feast-server`, `feast-ui`, `redis`, `redisinsight` | Feast는 Postgres·Redis에 의존 |
| 5 | `mlops-api` | `fastapi-serving` | MLflow·Feast HTTP 엔드포인트 필요 |
| 6 | `mlops-monitoring` | `statsd-exporter`, `prometheus`, `grafana` | Compose `--profile monitoring` |
| 7 | `mlops-gitlab` | *(Compose 외부)* | Runner/Registry 등 별도 스택 |

단일 호스트에서 `docker compose up` 할 때는 **Docker 네트워크 DNS**(`postgres`, `mlflow`, `feast-server` 등)로 통신합니다. EC2 분리 시에는 동일 역할을 **사설 IP 또는 내부 DNS**로 치환하고, 아래 포트·방향을 보안 그룹으로 허용합니다.

---

## 2. 외부·내부 포트 요약 (보안 그룹 / NACL 설계)

### 2.1 사용자·운영자가 붙는 포트 (퍼블릭 또는 VPN 뒤)

| 포트 | 프로토콜 | 서비스 | EC2 (Name 태그) |
|------|----------|--------|------------------|
| 8080 | TCP | Airflow UI | `mlops-airflow` |
| 5432 | TCP | PostgreSQL | `mlops-db` *(가급적 퍼블릭 차단, 베스천/VPC 내부만)* |
| 5001 | TCP | MLflow UI (컨테이너 5000) | `mlops-mlplatform` |
| 5002 | TCP | MLflow 모델 서빙 `/invocations` | `mlops-mlplatform` |
| 9000 | HTTP | MinIO API | `mlops-mlplatform` |
| 9001 | HTTP | MinIO 콘솔 | `mlops-mlplatform` |
| 6566 | TCP | Feast Feature Server | `mlops-feast` |
| 8888 | TCP | Feast UI | `mlops-feast` |
| 6379 | TCP | Redis | `mlops-feast` *(퍼블릭 비권장)* |
| 5540 | TCP | RedisInsight | `mlops-feast` |
| 8000 | TCP | FastAPI 추론 API | `mlops-api` |
| 9090 | TCP | Prometheus | `mlops-monitoring` |
| 3000 | TCP | Grafana | `mlops-monitoring` |
| 9102 | TCP | StatsD Exporter 메트릭 웹 | `mlops-monitoring` |
| 8125 | **UDP** (및 TCP 수신) | StatsD 수집 | `mlops-monitoring` |
| 80/443/2222 등 | TCP | GitLab | `mlops-gitlab` |

### 2.2 분리 배포 시 **서버 간** 허용이 필요한 통신 (요약)

| 출발 (역할) | 목적지 (역할) | 포트 | 용도 |
|-------------|---------------|------|------|
| Airflow | PostgreSQL | 5432 | 메타 DB |
| Airflow | MinIO | 9000 | S3 API (아티팩트·오프라인 스토어) |
| Airflow | MLflow | 5000 *(내부)* | 트래킹 URI (Compose에선 `mlflow:5000`) |
| MLflow / mlflow-serving | PostgreSQL | 5432 | 백엔드 스토어 |
| MLflow / mlflow-serving | MinIO | 9000 | 아티팩트 |
| Feast Server / UI | PostgreSQL | 5432 | 오프라인 스토어 |
| Feast Server | Redis | 6379 | 온라인 스토어 |
| FastAPI | MLflow | 5000 | 트래킹 |
| FastAPI | MinIO | 9000 | S3 |
| FastAPI | Feast Server | 6566 | 온라인 피처 |
| FastAPI | PostgreSQL | 5432 | `DATABASE_URL` → `feast` DB |
| Prometheus | StatsD Exporter | 9102 | 스크랩 (기본 구성 기준) |
| Grafana | Prometheus | 9090 | 데이터소스 |

실제 Terraform에서는 **소스 SG → 대상 SG** 규칙으로 위 매트릭스를 코드화하면 가독성이 좋습니다.

---

## 3. Compose 볼륨·데이터 (EBS / 백업 관점)

| 구분 | Compose | EC2 배치 시 권장 |
|------|---------|------------------|
| PostgreSQL 데이터 | `postgres-data` | `mlops-db`의 **데이터 볼륨** (`/data` 등) + 스냅샷 정책 |
| MinIO 객체 | `minio-data` | `mlops-mlplatform` EBS 또는 **S3로 대체** 시 엔드포인트·자격증명 변경 |
| Prometheus | `prometheus-data` | `mlops-monitoring` (보존 기간에 맞는 디스크) |
| Grafana | `grafana-data` | 동일 |
| Airflow | `./airflow/logs`, `./airflow/dags` 등 | `mlops-airflow` — DAG는 Git/아티팩트 배포 파이프라인과 연계 가능 |
| Feast | `./feast` 마운트, 레지스트리 `registry.db` | `mlops-feast` — 파이프라인에서 `feast apply` 후 갱신 |
| 공유 데이터 | `./data` | DAG/학습이 쓰는 경로; NFS/EFS 또는 객체 스토리지로 설계 결정 |

---

## 4. 환경변수·엔드포인트 치환 (단일 호스트 → 다중 EC2)

Compose의 `http://서비스명:포트` 는 분리 시 아래처럼 **고정 호스트명**(예: Route53 프라이빗 존) 또는 **Terraform output**으로 치환합니다.

| Compose 기본값 | 의미 | 분리 시 예시 키 |
|----------------|------|-----------------|
| `postgres` | DB 호스트 | `MLOPS_DB_HOST` |
| `minio:9000` | S3 API | `MLOPS_MINIO_ENDPOINT` (또는 실제 S3) |
| `mlflow:5000` | MLflow (컨테이너 내부 5000) | `MLOPS_MLFLOW_INTERNAL_URL` |
| `feast-server:6566` | Feast HTTP | `MLOPS_FEAST_SERVER_URL` |

**주의:** `mlflow` 서비스는 호스트에 **5001:5000** 으로 노출되어 있지만, **같은 Docker 네트워크 안**의 다른 컨테이너는 **`http://mlflow:5000`** 으로 붙습니다. EC2 간 통신 설계 시 혼동하지 않도록 **내부 리스닝 포트(5000)** 기준으로 SG를 맞추거나, 리버스 프록시로 일원화합니다.

---

## 5. 모니터링 프로파일 (`--profile monitoring`)

- **활성화:** `docker compose --profile monitoring up -d`
- **StatsD:** Airflow에서 `AIRFLOW__METRICS__STATSD_ON: 'true'` 로 켠 경우에만 의미 있음(현재 yaml은 `'false'`).
- **UDP 8125:** 일부 네트워크 보안 장비에서 UDP가 막히면 메트릭이 누락될 수 있음.

---

## 6. PostgreSQL DB 목록 (init 스크립트와 정합)

`POSTGRES_DB=airflow`, `POSTGRES_MULTIPLE_DATABASES=mlflow,feast` 및 `./scripts/init-db.sh` 기준으로 최소 **3개 DB**가 필요합니다. Terraform으로 RDS를 쓸 경우 **동일 DB 이름** 생성 또는 애플리케이션 설정 변경이 필요합니다.

---

## 7. `mldocker-compose` 디렉터리 레이아웃 (Compose와의 대응)

`mldocker-compose/`에서 `docker compose up` 할 때 기준입니다.

| 경로 | 용도 |
|------|------|
| `./airflow/Dockerfile` | Airflow 커스텀 이미지 빌드 (`build.context: ./airflow`) |
| `./dags/` | DAG 마운트 → `/opt/airflow/dags` |
| `./airflow/logs`, `./airflow/plugins` | 로그·플러그인(기동 시 자동 생성 가능) |
| `./files/monitoring/` | `--profile monitoring` 시 Prometheus·Grafana 설정 |

`files/docker-compose.yaml`은 `files/` 기준으로 `./airflow/dags`, `./monitoring/` 을 쓰므로, **풀 스택은 `cd files`**, **경량 번들은 `cd mldocker-compose`** 로 구분합니다.

---

## 8. 한 페이지 의존 관계 (기동 순서 참고)

```mermaid
flowchart LR
  subgraph db["mlops-db"]
    PG[(postgres)]
  end
  subgraph platform["mlops-mlplatform"]
    MIN[minio]
    ML[mlflow]
    MLS[mlflow-serving]
  end
  subgraph feast_host["mlops-feast"]
    RD[redis]
    FS[feast-server]
    FUI[feast-ui]
    RI[redisinsight]
  end
  subgraph airflow_host["mlops-airflow"]
    INIT[airflow-init]
    WEB[airflow-webserver]
    SCH[airflow-scheduler]
  end
  subgraph api["mlops-api"]
    API[fastapi-serving]
  end
  PG --> INIT
  PG --> ML
  PG --> FS
  MIN --> ML
  ML --> MLS
  RD --> FS
  FS --> FUI
  ML --> API
  FS --> API
  PG --> API
  INIT --> WEB
  INIT --> SCH
```

---

## 9. Terraform 체크리스트 (요약)

- [ ] Name 태그별 SG: 위 **2.2** 매트릭스 반영  
- [ ] `mlops-db` 5432: Airflow / MLflow / Feast / FastAPI SG에서만 인바운드  
- [ ] `mlops-mlplatform` 9000: 객체 스토어 소비자만  
- [ ] `mlops-feast` 6379: Feast 서버 SG에서만 Redis 인바운드  
- [ ] `mlops-monitoring` 8125 **UDP**: Airflow SG → StatsD (메트릭 사용 시)  
- [ ] 퍼블릿 ALB는 `8000`(API), `8080`(Airflow), `5001`(MLflow) 등 **정책에 맞게 최소화**  
- [ ] 시크릿: `POSTGRES_PASSWORD`, MinIO 루트, Grafana admin 등은 **SSM/Secrets Manager** + 변수 주입  
- [ ] GitLab 연동: Airflow `CI_COMMIT_SHA` 등은 GitLab Runner 환경에서 주입 가능  

문서 버전: Compose `docker-compose.yaml` 기준 동기화. 변경 시 **포트·프로파일·볼륨**만 diff 검토하면 됩니다.
