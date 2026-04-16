# AWS 인프라 구성 요청서

**프로젝트명:** 커머스 카테고리 추천 MLOps 파이프라인  
**목적:** Docker Compose 기반 로컬 MLOps 스택을 AWS EC2 인스턴스 환경으로 이관  
**요청 환경:** 테스트 및 기능 검증용 (Staging)

---

## 1. 인스턴스 구성 개요

단일 인스턴스에 모든 서비스를 올리지 않고, **서비스의 역할과 연계성**을 기준으로 7개 인스턴스로 분리합니다.  
같은 인스턴스에 묶인 서비스들은 내부 통신 빈도가 높거나 함께 배포·운영되어야 하는 목적 단위입니다.

| 인스턴스 | 역할 | 포함 서비스 |
|----------|------|------------|
| **①** | 오케스트레이션 | Airflow Webserver, Airflow Scheduler |
| **②** | 데이터베이스 | PostgreSQL |
| **③** | ML 플랫폼 | MLflow Server, MLflow Serving, MinIO |
| **④** | 피처 스토어 | Feast Feature Server, Feast Web UI, Redis, RedisInsight |
| **⑤** | 추론 API | FastAPI Serving |
| **⑥** | 모니터링 | Prometheus, Grafana, StatsD Exporter |
| **⑦** | DevOps 플랫폼 | GitLab CE, GitLab Runner, GitLab Container Registry |

---

## 2. 인스턴스별 서비스 구성 및 배치 근거

---

### ① 오케스트레이션 인스턴스 — Airflow

| 항목 | 내용 |
|------|------|
| 포함 서비스 | Airflow Webserver (8080), Airflow Scheduler |
| 인스턴스 유형 | **t3.large** (2 vCPU / 8 GB RAM) |
| 스토리지 | gp3 30 GB |

**배치 근거**  
Airflow Webserver와 Scheduler는 동일한 DAG 파일과 메타데이터 DB를 공유하며, 두 프로세스가 항상 함께 기동되어야 합니다.  
DAG 실행(학습, Feast Materialize 등) 시 일시적으로 CPU 사용률이 올라가므로 독립 인스턴스로 분리해 다른 서비스에 영향을 주지 않습니다.  
Scheduler는 PostgreSQL(②), MLflow(③), Feast(④), FastAPI(⑤)에 모두 아웃바운드 통신이 필요하므로 네트워크 접근 권한이 가장 넓은 인스턴스입니다.

---

### ② 데이터베이스 인스턴스 — PostgreSQL

| 항목 | 내용 |
|------|------|
| 포함 서비스 | PostgreSQL (5432) |
| 인스턴스 유형 | **t3.medium** (2 vCPU / 4 GB RAM) |
| 스토리지 | gp3 50 GB (데이터 볼륨 분리) |

**배치 근거**  
PostgreSQL은 Airflow 메타데이터 DB, MLflow 실험 기록 DB, Feast 오프라인 스토어(customer_features, customer_meta, inference_logs)를 모두 담당합니다.  
여러 인스턴스에서 동시에 접근하는 공유 자원이므로 독립 인스턴스로 분리해 I/O 경합을 방지하고, 백업·스냅샷 관리를 단순화합니다.  
추후 RDS 전환 시 이 인스턴스만 교체하면 됩니다.

---

### ③ ML 플랫폼 인스턴스 — MLflow + MinIO

| 항목 | 내용 |
|------|------|
| 포함 서비스 | MLflow Server (5001), MLflow Serving (5002), MinIO S3 API (9000), MinIO 콘솔 (9001) |
| 인스턴스 유형 | **t3.large** (2 vCPU / 8 GB RAM) |
| 스토리지 | gp3 50 GB (모델 아티팩트 저장) |

**배치 근거**  
MLflow는 모델 아티팩트를 MinIO(S3 호환)에 저장하고, MLflow Serving은 MLflow 레지스트리에서 모델을 로드한 뒤 MinIO에서 아티팩트를 읽어옵니다.  
세 서비스의 통신이 매우 빈번하고 아티팩트 파일 크기가 크기 때문에, 같은 인스턴스에 두어 네트워크 전송 비용과 지연을 제거합니다.  
MLflow Serving은 RandomForest 모델을 메모리에 적재하므로 RAM 여유가 필요합니다.

---

### ④ 피처 스토어 인스턴스 — Feast + Redis

| 항목 | 내용 |
|------|------|
| 포함 서비스 | Feast Feature Server (6566), Feast Web UI (8888), Redis (6379), RedisInsight (5540) |
| 인스턴스 유형 | **t3.medium** (2 vCPU / 4 GB RAM) |
| 스토리지 | gp3 20 GB |

**배치 근거**  
Feast Feature Server는 추론 요청마다 Redis에서 고객 피처를 실시간 조회합니다.  
이 호출은 추론 경로의 **임계 지연 구간**이므로, Feast와 Redis를 동일 인스턴스에 배치해 루프백 통신으로 처리합니다.  
RedisInsight는 Redis와 항상 세트로 운영되는 관리 UI입니다.  
Feast Web UI는 레지스트리(registry.db)를 직접 읽으므로 Feast와 같은 인스턴스에 있어야 합니다.

---

### ⑤ 추론 API 인스턴스 — FastAPI

| 항목 | 내용 |
|------|------|
| 포함 서비스 | FastAPI Serving (8000) |
| 인스턴스 유형 | **t3.small** (2 vCPU / 2 GB RAM) |
| 스토리지 | gp3 20 GB |

**배치 근거**  
FastAPI는 외부 클라이언트로부터 직접 요청을 받는 유일한 퍼블릭 엔드포인트입니다.  
보안 경계를 명확히 하고 트래픽 증가 시 이 인스턴스만 독립적으로 Scale-out 할 수 있도록 분리합니다.  
내부적으로 Feast Feature Server(④)와 MLflow(③)에 아웃바운드 호출을 합니다.

---

### ⑥ 모니터링 인스턴스 — Prometheus + Grafana

| 항목 | 내용 |
|------|------|
| 포함 서비스 | Prometheus (9090), Grafana (3000), StatsD Exporter (9102 / UDP 8125) |
| 인스턴스 유형 | **t3.small** (2 vCPU / 2 GB RAM) |
| 스토리지 | gp3 20 GB |

**배치 근거**  
모니터링 스택은 다른 서비스와 목적이 완전히 분리된 횡단 관심사입니다.  
Prometheus + Grafana + StatsD는 항상 함께 배포되며, 모니터링 인스턴스에 장애가 발생해도 서비스 추론에는 영향이 없어야 합니다.  
Airflow는 StatsD Exporter(UDP 8125)로 DAG 메트릭을 전송하고, Prometheus가 이를 수집합니다.

---

### ⑦ DevOps 플랫폼 인스턴스 — GitLab

| 항목 | 내용 |
|------|------|
| 포함 서비스 | GitLab CE (80/443), GitLab Runner, GitLab Container Registry (5050) |
| 인스턴스 유형 | **t3.large** (2 vCPU / 8 GB RAM) |
| 스토리지 | gp3 100 GB (저장소 + CI 아티팩트 + 컨테이너 이미지) |

**배치 근거**  
GitLab CE는 자체적으로 Puma(웹), Sidekiq(백그라운드 작업), Gitaly(Git 저장소), 내부 PostgreSQL·Redis를 함께 구동하는 **무거운 단일 애플리케이션**입니다.  
공식 최소 사양이 4 GB RAM이고, CI 파이프라인(빌드·테스트·이미지 빌드)이 동시에 실행되므로 다른 서비스와 격리해 8 GB RAM 인스턴스에 단독 배치합니다.  
GitLab Runner도 같은 인스턴스에 두어 Runner ↔ GitLab API 통신을 로컬로 처리하고, CI 파이프라인 구동 시 외부 네트워크 의존을 최소화합니다.  
GitLab Container Registry는 GitLab CE에 내장 기능으로 활성화하며, CI 빌드 결과 Docker 이미지를 저장하고 배포 인스턴스에서 pull합니다.

---

## 3. 인스턴스별 보안 그룹(Security Group) 규칙

> **공통 규칙:** 모든 인스턴스에 SSH(22) 인바운드는 **관리자 IP 대역만** 허용합니다.  
> 인스턴스 간 통신은 **VPC 내부 Private IP**를 사용하며, 퍼블릭 노출은 최소화합니다.

---

### ① 오케스트레이션 (Airflow)

**인바운드**

| 포트 | 프로토콜 | 소스 | 용도 |
|------|----------|------|------|
| 22 | TCP | 관리자 IP | SSH |
| 8080 | TCP | 관리자 IP | Airflow Web UI |

**아웃바운드**

| 포트 | 프로토콜 | 대상 | 용도 |
|------|----------|------|------|
| 5432 | TCP | ② DB 인스턴스 SG | PostgreSQL (메타데이터 DB) |
| 5000 | TCP | ③ ML플랫폼 인스턴스 SG | MLflow 실험 기록 |
| 9000 | TCP | ③ ML플랫폼 인스턴스 SG | MinIO 아티팩트 업로드 |
| 6566 | TCP | ④ 피처스토어 인스턴스 SG | Feast materialize |
| 8000 | TCP | ⑤ 추론API 인스턴스 SG | /model/reload 호출 |

---

### ② 데이터베이스 (PostgreSQL)

**인바운드**

| 포트 | 프로토콜 | 소스 | 용도 |
|------|----------|------|------|
| 22 | TCP | 관리자 IP | SSH |
| 5432 | TCP | ① Airflow 인스턴스 SG | Airflow 메타데이터 |
| 5432 | TCP | ③ ML플랫폼 인스턴스 SG | MLflow 실험 DB |
| 5432 | TCP | ④ 피처스토어 인스턴스 SG | Feast 오프라인 스토어 |
| 5432 | TCP | ⑤ 추론API 인스턴스 SG | inference_logs, customer_meta |

**아웃바운드:** 없음

---

### ③ ML 플랫폼 (MLflow + MinIO)

**인바운드**

| 포트 | 프로토콜 | 소스 | 용도 |
|------|----------|------|------|
| 22 | TCP | 관리자 IP | SSH |
| 5001 | TCP | 관리자 IP, ① Airflow SG | MLflow UI / API |
| 5002 | TCP | ⑤ 추론API 인스턴스 SG | MLflow Serving 추론 |
| 9000 | TCP | ① Airflow SG | MinIO S3 API (아티팩트 업로드) |
| 9001 | TCP | 관리자 IP | MinIO 웹 콘솔 |

**아웃바운드**

| 포트 | 프로토콜 | 대상 | 용도 |
|------|----------|------|------|
| 5432 | TCP | ② DB 인스턴스 SG | MLflow 실험 DB |

---

### ④ 피처 스토어 (Feast + Redis)

**인바운드**

| 포트 | 프로토콜 | 소스 | 용도 |
|------|----------|------|------|
| 22 | TCP | 관리자 IP | SSH |
| 6566 | TCP | ① Airflow SG, ⑤ 추론API SG | Feast Feature Server |
| 8888 | TCP | 관리자 IP | Feast Web UI |
| 5540 | TCP | 관리자 IP | RedisInsight |
| 6379 | TCP | 인스턴스 내부(localhost) | Redis (Feast ↔ Redis 내부 통신) |

**아웃바운드**

| 포트 | 프로토콜 | 대상 | 용도 |
|------|----------|------|------|
| 5432 | TCP | ② DB 인스턴스 SG | Feast 오프라인 스토어 조회 |

---

### ⑤ 추론 API (FastAPI)

**인바운드**

| 포트 | 프로토콜 | 소스 | 용도 |
|------|----------|------|------|
| 22 | TCP | 관리자 IP | SSH |
| 8000 | TCP | 0.0.0.0/0 (또는 ALB SG) | 추론 API (외부 클라이언트) |

**아웃바운드**

| 포트 | 프로토콜 | 대상 | 용도 |
|------|----------|------|------|
| 6566 | TCP | ④ 피처스토어 인스턴스 SG | Feast 피처 조회 |
| 5001 | TCP | ③ ML플랫폼 인스턴스 SG | MLflow 모델 로드 |
| 9000 | TCP | ③ ML플랫폼 인스턴스 SG | MinIO 모델 아티팩트 |
| 5432 | TCP | ② DB 인스턴스 SG | customer_meta, inference_logs |

---

### ⑥ 모니터링 (Prometheus + Grafana)

**인바운드**

| 포트 | 프로토콜 | 소스 | 용도 |
|------|----------|------|------|
| 22 | TCP | 관리자 IP | SSH |
| 3000 | TCP | 관리자 IP | Grafana UI |
| 9090 | TCP | 관리자 IP | Prometheus UI |
| 9102 | TCP | ① Airflow SG | StatsD Exporter HTTP |
| 8125 | UDP | ① Airflow SG | StatsD 메트릭 수신 |

**아웃바운드**

| 포트 | 프로토콜 | 대상 | 용도 |
|------|----------|------|------|
| 9102 | TCP | 인스턴스 내부 | Prometheus → StatsD 스크래핑 |

---

### ⑦ DevOps 플랫폼 (GitLab)

**인바운드**

| 포트 | 프로토콜 | 소스 | 용도 |
|------|----------|------|------|
| 22 | TCP | 관리자 IP | 인스턴스 SSH |
| 80 | TCP | 개발자 IP 대역 | GitLab Web UI / Git HTTP (HTTPS 리다이렉트) |
| 443 | TCP | 개발자 IP 대역 | GitLab Web UI / Git HTTPS / API |
| 2222 | TCP | 개발자 IP 대역 | Git SSH (GitLab SSH, 인스턴스 SSH 22와 분리) |
| 5050 | TCP | ① Airflow SG, ③ ML플랫폼 SG, ④ 피처스토어 SG, ⑤ 추론API SG | GitLab Container Registry (이미지 pull) |

> Git SSH 포트를 2222로 분리하는 이유: 인스턴스 관리용 SSH(22)와 GitLab의 Git SSH를 구분해 보안 정책을 독립적으로 적용하기 위함입니다.

**아웃바운드**

| 포트 | 프로토콜 | 대상 | 용도 |
|------|----------|------|------|
| 22 | TCP | ① Airflow 인스턴스 SG | CI deploy 스테이지: rsync로 DAG 파일 배포 |
| 2376 | TCP | ① ~ ⑤ 각 인스턴스 SG (선택) | Docker-in-Docker 빌드 (Runner Shell executor 사용 시 불필요) |

---

## 4. 인스턴스 사양 요약

| # | 역할 | 유형 | vCPU | RAM | 스토리지 | 비고 |
|---|------|------|------|-----|----------|------|
| ① | 오케스트레이션 | t3.large | 2 | 8 GB | gp3 30 GB | DAG 실행 시 CPU 스파이크 |
| ② | 데이터베이스 | t3.medium | 2 | 4 GB | gp3 50 GB | 데이터 볼륨 별도 마운트 권장 |
| ③ | ML 플랫폼 | t3.large | 2 | 8 GB | gp3 50 GB | 모델 아티팩트 저장 |
| ④ | 피처 스토어 | t3.medium | 2 | 4 GB | gp3 20 GB | Redis 인메모리 |
| ⑤ | 추론 API | t3.small | 2 | 2 GB | gp3 20 GB | Scale-out 대상 |
| ⑥ | 모니터링 | t3.small | 2 | 2 GB | gp3 20 GB | 서비스 영향 없음 |
| ⑦ | DevOps 플랫폼 | t3.large | 2 | 8 GB | gp3 100 GB | GitLab 공식 최소 4GB, Runner 병행 고려 |

> **OS:** Ubuntu 22.04 LTS  
> **리전:** 협의 후 결정 (기본 ap-northeast-2 서울 리전 권장)  
> **VPC:** 신규 전용 VPC 생성 요청 또는 기존 VPC 사용 협의

---

## 5. 아키텍처 구조도

```
  개발자 PC
  │
  │  git push (HTTPS :443 / SSH :2222)
  ▼
  ┌──────────────────────────────────────────────────────────────────┐
  │  ⑦ DevOps 플랫폼   t3.large                                     │
  │                                                                  │
  │  GitLab CE  :443 / :2222                                        │
  │  GitLab Runner  (Shell executor)                                 │
  │  GitLab Container Registry  :5050                               │
  │                                                                  │
  │  CI Pipeline (.gitlab-ci.yml)                                   │
  │  ┌─────────┐   ┌─────────────────┐   ┌──────────────────────┐  │
  │  │  test   │ → │     build       │ → │       deploy         │  │
  │  │DAG 문법 │   │Docker 이미지 빌드│   │rsync DAG → ① Airflow │  │
  │  │구조 검사│   │→ Registry :5050 │   │SSH :22               │  │
  │  └─────────┘   └─────────────────┘   └──────────────────────┘  │
  └──────────┬───────────────────────────────────┬───────────────────┘
             │ 이미지 pull :5050                  │ rsync/SSH :22
             │                                    ▼
             │                   ┌────────────────────────────────────┐
             │                   │  AWS VPC  (Private Subnet)         │
             │                   │                                    │
             │         ┌─────────▼───────────────────────────────┐   │
             │         │  ① 오케스트레이션  t3.large              │   │
             │         │  Airflow Webserver  :8080               │   │
             │         │  Airflow Scheduler                      │   │
             │         └──────────────────┬──────────────────────┘   │
             │                            │ 아웃바운드                │
             │               ┌────────────┼──────────┬───────────┐   │
             │               ▼            ▼          ▼           ▼   │
             │  ┌────────────────┐  ┌──────────────────┐  ┌────────┐ │
             │  │  ② DB          │  │  ③ ML 플랫폼      │  │  ④    │ │
             │  │  t3.medium     │  │  t3.large         │  │피처    │ │
             │  │                │  │                   │  │스토어  │ │
             │  │  PostgreSQL    │  │  MLflow   :5001   │  │t3.med │ │
             │  │  :5432         │  │  MLflow   :5002   │  │ium    │ │
             │  │  · airflow DB  │  │  Serving          │  │       │ │
             │  │  · mlflow DB   │◄─│  MinIO    :9000   │  │Feast  │ │
             │  │  · feast DB    │  │  MinIO    :9001   │  │:6566  │ │
             │  │                │◄─┼───────────────────┼─►│       │ │
             └──┼────────────────┼──┘                   │  │Redis  │ │
                │                │  :5001 / :9000        │  │:6379  │ │
                │ :5432          │                       │  │       │ │
                │                ▼                       │  │Redis  │ │
                │  ┌─────────────────────────────────────┼► │Insgt  │ │
                │  │  ⑤ 추론 API   t3.small              │  │:5540  │ │
                │  │                                     │  └───┬───┘ │
                │  │  FastAPI Serving  :8000             │      │     │
                │  │  /predict/commerce ◄────────────────┘  6566│     │
                └─►│  /model/reload     ◄─────────────────────── │     │
                   │  /health                                     │     │
                   └───────────┬─────────────────────────────────┘     │
                               │                                        │
                               └─────────────────────────────────────  ┘
                               │ :8000
                               ▼
                        외부 클라이언트
                     POST /predict/commerce
                     {"customer_id": 42}


  ┌─────────────────────────────────────────────────────────────┐
  │  ⑥ 모니터링   t3.small                                      │
  │                                                             │
  │  StatsD Exporter  :9102 / UDP:8125  ◄── ① Airflow 메트릭  │
  │  Prometheus  :9090  (StatsD 스크래핑)                       │
  │  Grafana  :3000  ──────────────────────────► 관리자 IP      │
  └─────────────────────────────────────────────────────────────┘


  ──────────────────── 통신 흐름 요약 ────────────────────────

  코드 배포 경로 (CI/CD):
    개발자 push → ⑦ GitLab CI
      [test]  DAG 문법·구조 검사
      [build] Docker 이미지 빌드 → GitLab Container Registry(:5050)
      [deploy] rsync DAG 파일 → ① Airflow (:22 SSH)
               각 인스턴스: docker pull → Registry(:5050)

  추론 경로 (실시간):
    클라이언트 → ⑤ FastAPI(:8000) → ④ Feast/Redis(:6566) → 피처 반환
                                   → 카테고리 추천 모델 추론 → 응답

  학습 경로 (배치 / Airflow DAG):
    ① Airflow → ② PostgreSQL (데이터 조회)
              → ③ MLflow (실험 기록 + 모델 등록)
              → ③ MinIO (아티팩트 저장)
              → ④ Feast materialize (PostgreSQL → Redis 동기화)
              → ⑤ FastAPI /model/reload (학습 완료 후 모델 반영)

  메트릭 경로:
    ① Airflow → UDP:8125 → ⑥ StatsD → Prometheus → Grafana
```

---

## 6. 기타 요청 사항

- 인스턴스 간 통신은 모두 **VPC 내부 Private IP**로 처리해 주세요.
- ⑤ 추론 API 인스턴스(FastAPI :8000)와 ⑦ GitLab(:443, :2222)만 외부에서 접근하며, 추후 **ALB(Application Load Balancer)** 연결을 고려해 주세요.
- ② DB 인스턴스는 EBS 볼륨을 루트 볼륨과 분리해 `/data` 경로에 마운트 부탁드립니다.
- ⑦ GitLab 인스턴스도 EBS 볼륨을 분리해 `/var/opt/gitlab` 경로에 마운트 부탁드립니다. (저장소·CI 아티팩트·레지스트리 이미지 보관)
- 모든 인스턴스에 **IAM Role**을 부여해 S3 접근 없이 MinIO(③)만 사용하도록 구성합니다.
- ⑦ GitLab의 Git SSH는 **2222 포트**로 구성해 인스턴스 관리용 SSH(22)와 분리해 주세요.
- 인스턴스명 태그 규칙: `mlops-{역할}` (예: `mlops-airflow`, `mlops-db`, `mlops-mlplatform`, `mlops-gitlab`, ...)
