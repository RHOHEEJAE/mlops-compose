# MLOps 인프라 Terraform

커머스 카테고리 추천 MLOps 파이프라인의 AWS 인프라를 코드로 관리합니다.  
**리전:** ap-northeast-2 (서울) | **OS:** Ubuntu 22.04 LTS | **환경:** Staging

`terraform apply` 한 번으로 6개 EC2 인스턴스에 Docker 설치부터 각 서비스 기동까지 자동 완료됩니다.

---

## 파일 구조

```
terraform/
├── main.tf                  # Provider, VPC, Subnet, IGW, NAT Gateway, Route Table
├── variables.tf             # 변수 정의 및 공통 태그(locals)
├── iam.tf                   # EC2 → S3 읽기 권한 IAM Role + Instance Profile
├── s3.tf                    # 프로젝트 파일 배포용 S3 버킷 및 오브젝트 업로드
├── security_groups.tf       # 6개 보안 그룹 및 전체 인바운드/아웃바운드 규칙
├── instances.tf             # 6개 EC2 인스턴스 + EBS 데이터 볼륨
├── outputs.tf               # 적용 후 출력값 (IP, 볼륨 ID, SG ID, S3 버킷명)
├── terraform.tfvars.example # 변수값 예시 파일 (복사 후 수정)
├── userdata/                # 인스턴스별 부팅 자동화 스크립트 (templatefile)
│   ├── db.sh.tpl            # ② PostgreSQL
│   ├── mlplatform.sh.tpl    # ③ MinIO + MLflow
│   ├── feast.sh.tpl         # ④ Redis + Feast
│   ├── airflow.sh.tpl       # ① Airflow
│   ├── api.sh.tpl           # ⑤ FastAPI
│   └── gitlab.sh.tpl        # ⑦ GitLab CE
└── README.md
```

---

## 인프라 구성 요약

| # | Name 태그 | 유형 | 서브넷 | 포함 서비스 |
|---|-----------|------|--------|------------|
| ① | mlops-airflow | t3.large | Private | Airflow Webserver :8080, Scheduler |
| ② | mlops-db | t3.medium | Private | PostgreSQL :5432 |
| ③ | mlops-mlplatform | t3.large | Private | MLflow :5001/:5002, MinIO :9000/:9001 |
| ④ | mlops-feast | t3.medium | Private | Feast :6566/:8888, Redis :6379, RedisInsight :5540 |
| ⑤ | mlops-api | t3.small | **Public** | FastAPI :8000 |
| ⑦ | mlops-gitlab | t3.large | **Public** | GitLab CE :80/:443/:2222, Runner, Registry :5050 |

> **Public 서브넷:** ⑤ mlops-api, ⑦ mlops-gitlab 만 외부 접근 허용  
> **Private 서브넷:** 나머지 4개는 VPC 내부 통신 전용, NAT Gateway를 통해 아웃바운드 인터넷 접근

---

## 부팅 순서 및 서비스 자동 기동

각 인스턴스는 `user_data` 스크립트를 통해 부팅 시 자동으로 서비스가 설치 및 기동됩니다.  
`depends_on`으로 인스턴스 생성 순서를 강제하여 IP가 확정된 이후 다음 단계가 진행됩니다.

```
② db
  → ③ mlplatform   (MLflow backend DB URI에 db IP 주입)
  → ④ feast        (feature_store.yaml의 PostgreSQL host에 db IP 주입)
      ↓
  → ⑤ api          (FEAST_SERVER_URL, MLFLOW_TRACKING_URI 주입)
      ↓
  → ① airflow      (모든 서비스 IP 주입 후 이미지 빌드 및 기동)

⑦ gitlab           (독립 기동, 퍼블릭 IP는 EC2 메타데이터로 자동 취득)
```

### 인스턴스별 user_data 처리 내용

| 인스턴스 | 주요 작업 |
|----------|-----------|
| ② db | EBS 볼륨 포맷 및 마운트(`/data/postgres`), `init-db.sh` 실행 |
| ③ mlplatform | MinIO 버킷 초기화, MLflow 서버 기동 |
| ④ feast | Feast 이미지 빌드, `feature_store.yaml` 생성(SQL 레지스트리), Redis 기동 |
| ① airflow | Airflow 이미지 빌드, DB 마이그레이션, Webserver/Scheduler 기동 |
| ⑤ api | FastAPI 이미지 빌드 및 기동 |
| ⑦ gitlab | EBS 볼륨 마운트(`/srv/gitlab`), GitLab CE + Runner 기동 |

> **이미지 빌드 시간:** Airflow(apache/airflow:2.8.1-python3.10, MLflow 3.x) 약 10~15분, Feast/FastAPI 약 5분  
> 빌드 로그는 각 인스턴스의 `/var/log/user-data.log`에서 확인할 수 있습니다.

---

## 사전 요구 사항

### 1. 도구 설치

```bash
# Terraform 1.6 이상
terraform -version

# AWS CLI
aws --version
```

### 2. AWS 자격증명 설정

```bash
aws configure
# AWS Access Key ID     : 입력
# AWS Secret Access Key : 입력
# Default region name   : ap-northeast-2
# Default output format : json
```

### 3. EC2 Key Pair 준비

AWS 콘솔 → EC2 → Key Pairs에서 키 페어를 생성하거나 기존 키 이름을 확인합니다.

---

## 실행 방법

### Step 1. 변수 파일 준비

```bash
cp terraform.tfvars.example terraform.tfvars
```

`terraform.tfvars` 파일을 열어 아래 3개 항목을 반드시 수정합니다.

```hcl
admin_ip          = "X.X.X.X/32"      # 관리자 IP (SSH 및 내부 UI 접근)
developer_ip_cidr = "X.X.X.X/32"      # 개발자 IP 대역 (GitLab 접근)
key_name          = "your-key-name"    # AWS에 등록된 Key Pair 이름
```

> 관리자와 개발자가 같은 IP라면 두 변수에 동일한 값을 넣어도 됩니다.

### Step 2. 초기화

```bash
terraform init
```

AWS Provider 및 Random Provider 플러그인을 다운로드합니다. 최초 1회만 실행합니다.

### Step 3. 실행 계획 확인

```bash
terraform plan
```

실제로 생성될 리소스 목록을 미리 확인합니다.  
**적용 전 반드시 plan 출력을 검토하세요.**

### Step 4. 인프라 적용

```bash
terraform apply
```

확인 메시지가 나오면 `yes`를 입력합니다.  
EC2 인스턴스 생성까지 약 3~5분, 이후 각 서비스가 백그라운드에서 자동 기동됩니다.

- **GitLab CE:** 초기화에 약 5~10분 추가 소요
- **Airflow:** 이미지 빌드로 약 10~15분 추가 소요
- 모든 서비스 안정화까지 약 20~30분을 예상하세요

### Step 5. 출력값 확인

적용이 완료되면 각 인스턴스의 IP가 자동으로 출력됩니다.

```
airflow_private_ip     = "10.0.2.X"
db_private_ip          = "10.0.2.X"
mlplatform_private_ip  = "10.0.2.X"
feast_private_ip       = "10.0.2.X"
api_public_ip          = "X.X.X.X"    ← 외부 접근 가능
api_private_ip         = "10.0.1.X"
gitlab_public_ip       = "X.X.X.X"    ← 외부 접근 가능
gitlab_private_ip      = "10.0.1.X"
s3_assets_bucket       = "mlops-compose-assets-XXXXXXXX"
```

나중에 다시 확인하려면:

```bash
terraform output
```

### Step 6. 서비스 접속 확인

```bash
# FastAPI (퍼블릭)
curl http://<api_public_ip>:8000/health

# Airflow UI (SSH 터널 또는 관리자 IP에서 직접)
open http://<airflow_private_ip>:8080      # admin / admin

# MLflow UI
open http://<mlplatform_private_ip>:5001

# MinIO 콘솔
open http://<mlplatform_private_ip>:9001   # minioadmin / minioadmin

# Feast UI
open http://<feast_private_ip>:8888

# GitLab (퍼블릭)
open http://<gitlab_public_ip>            # root / mlopsAdmin2024!

# 서비스 기동 로그 확인 (각 인스턴스 SSH 접속 후)
tail -f /var/log/user-data.log
```

---

## 파일별 설명

### main.tf

**Provider, 네트워크 기반 인프라**를 정의합니다.

| 리소스 | 설명 |
|--------|------|
| `aws_ami` (data) | Ubuntu 22.04 LTS 최신 AMI를 Canonical 공식 계정에서 자동 조회 |
| `aws_vpc` | 전용 VPC 생성 (CIDR: 10.0.0.0/16) |
| `aws_internet_gateway` | 퍼블릭 서브넷의 인터넷 연결 게이트웨이 |
| `aws_subnet` (public) | ⑤ mlops-api, ⑦ mlops-gitlab 배치 |
| `aws_subnet` (private) | ①②③④ 인스턴스 배치 |
| `aws_eip` + `aws_nat_gateway` | Private 인스턴스의 아웃바운드 인터넷 접근 (Docker pull, 패키지 설치 등) |
| `aws_route_table` | Public → IGW, Private → NAT Gateway 라우팅 |

---

### iam.tf

**EC2 인스턴스가 S3 버킷에서 프로젝트 파일을 내려받을 수 있도록** IAM 역할과 프로파일을 생성합니다.  
6개 인스턴스 모두 동일한 인스턴스 프로파일(`mlops-ec2-profile`)을 사용합니다.

| 리소스 | 설명 |
|--------|------|
| `aws_iam_role` | EC2 서비스가 역할을 수임할 수 있도록 AssumeRole 정책 부여 |
| `aws_iam_role_policy` | S3 버킷에 대한 `GetObject`, `ListBucket` 권한 부여 |
| `aws_iam_instance_profile` | 역할을 EC2에 연결하는 프로파일 |

---

### s3.tf

**프로젝트 파일 배포용 S3 버킷**을 생성하고 소스 파일을 업로드합니다.  
버킷명은 전역 유니크 보장을 위해 `mlops-compose-assets-<random_hex>` 형태로 생성됩니다.  
각 EC2 인스턴스의 `user_data` 스크립트가 부팅 시 `aws s3 cp`로 필요한 파일을 내려받습니다.

| S3 경로 | 로컬 소스 | 사용 인스턴스 |
|---------|-----------|---------------|
| `airflow/Dockerfile` | `files/airflow/Dockerfile` | ① airflow |
| `airflow/dags/*.py` | `files/airflow/dags/` | ① airflow |
| `feast/Dockerfile` | `files/feast/Dockerfile` | ④ feast |
| `feast/commerce_features.py` | `files/feast/commerce_features.py` | ①④ |
| `serving/Dockerfile` | `files/serving/Dockerfile` | ⑤ api |
| `serving/main.py` | `files/serving/main.py` | ⑤ api |
| `scripts/init-db.sh` | `files/scripts/init-db.sh` | ② db |

---

### variables.tf

모든 변수와 공통 태그를 정의합니다.

| 변수 | 기본값 | 설명 |
|------|--------|------|
| `aws_region` | `ap-northeast-2` | AWS 리전 |
| `vpc_cidr` | `10.0.0.0/16` | VPC CIDR |
| `public_subnet_cidr` | `10.0.1.0/24` | 퍼블릭 서브넷 |
| `private_subnet_cidr` | `10.0.2.0/24` | 프라이빗 서브넷 |
| `admin_ip` | **필수 입력** | 관리자 IP CIDR |
| `developer_ip_cidr` | **필수 입력** | 개발자 IP 대역 CIDR |
| `key_name` | **필수 입력** | EC2 Key Pair 이름 |

`locals.common_tags`로 모든 리소스에 `Project`, `Environment`, `ManagedBy` 태그를 공통 적용합니다.

---

### security_groups.tf

**6개 보안 그룹과 전체 인바운드/아웃바운드 규칙**을 정의합니다.

```
설계 원칙:
  1. aws_security_group    — 규칙 없이 그룹만 먼저 생성
  2. aws_security_group_rule — 규칙을 별도 리소스로 추가
     → SG 간 순환 참조 문제를 방지하는 표준 패턴
```

주요 통신 흐름:

```
개발자 → ⑦ GitLab (:80/:443/:2222)
       → CI deploy → ① Airflow (:22, rsync DAG 배포)
       → Container Registry (:5050) → ①②③④⑤ 각 인스턴스

클라이언트 → ⑤ FastAPI (:8000)
           → ④ Feast (:6566) → 피처 반환
           → ③ MLflow (:5001) / MinIO (:9000) → 모델 로드

① Airflow → ② DB (:5432)
          → ③ MLflow (:5001), MinIO (:9000)
          → ④ Feast (:6566)
          → ⑤ FastAPI (:8000, /model/reload)
```

> **아웃바운드 기본값:** AWS는 보안 그룹 생성 시 allow-all egress를 자동 추가합니다.  
> Staging 환경이므로 기본 allow-all egress를 유지합니다.  
> 운영 환경 전환 시 각 SG의 egress를 명시적으로 제한하세요.

---

### instances.tf

**6개 EC2 인스턴스와 EBS 데이터 볼륨**을 정의합니다.

모든 인스턴스 공통 설정:
- AMI: `main.tf`의 data source에서 Ubuntu 22.04 LTS 자동 조회
- EBS 루트 볼륨: `encrypted = true`, `delete_on_termination = true`
- IAM Instance Profile: `mlops-ec2-profile` (S3 버킷 읽기 권한)
- `user_data`: `userdata/*.sh.tpl`을 `templatefile()`로 렌더링하여 주입

`templatefile()` 변수 치환 예시:

```hcl
# ① airflow 인스턴스 — 모든 서비스 IP를 user_data에 주입
user_data = templatefile("userdata/airflow.sh.tpl", {
  s3_bucket     = aws_s3_bucket.mlops_assets.bucket
  db_ip         = aws_instance.db.private_ip
  mlplatform_ip = aws_instance.mlplatform.private_ip
  feast_ip      = aws_instance.feast.private_ip
  api_ip        = aws_instance.api.private_ip
})
```

EBS 데이터 볼륨이 추가되는 인스턴스:

| 인스턴스 | 볼륨 크기 | 디바이스 | 마운트 경로 | 용도 |
|----------|-----------|----------|-------------|------|
| ② mlops-db | gp3 50GB | /dev/xvdf | /data/postgres | PostgreSQL 데이터 |
| ⑦ mlops-gitlab | gp3 100GB | /dev/xvdf | /srv/gitlab | 저장소, CI 아티팩트, 컨테이너 이미지 |

---

### outputs.tf

`terraform apply` 완료 후 접속에 필요한 값들을 출력합니다.

- 각 인스턴스의 Private IP (내부 서비스 연결 설정용)
- ⑤ mlops-api, ⑦ mlops-gitlab의 Public IP (외부 접근용)
- EBS 볼륨 ID (콘솔 확인용)
- S3 배포 버킷명
- 보안 그룹 ID 맵

---

### userdata/*.sh.tpl

인스턴스별 부팅 자동화 스크립트 템플릿입니다.  
Terraform `templatefile()` 함수가 `${변수명}` 자리에 실제 IP / 버킷명을 치환하여 `user_data`로 주입합니다.

공통 처리 항목:
1. Docker 설치 (`docker.io`)
2. Docker Compose v2 플러그인 설치
3. AWS CLI로 S3에서 소스 파일 다운로드
4. `docker build` 또는 `docker compose up -d` 실행

---

## Feast 레지스트리 — 분산 환경 대응

로컬 Docker Compose 환경의 `feature_store.yaml`은 파일 기반 레지스트리(`/feast/registry.db`)를 사용합니다.  
분산 환경에서는 Airflow 인스턴스와 Feast 서버 인스턴스가 동일한 피처 정의를 공유해야 하므로,  
**PostgreSQL 기반 SQL 레지스트리**로 변경됩니다.

```yaml
# ④ feast, ① airflow 인스턴스 모두 동일한 설정 사용
registry:
  registry_type: sql
  path: postgresql://airflow:airflow@<db_ip>:5432/feast
  cache_ttl_seconds: 60
```

> Airflow DAG에서 `feast apply` 실행 시 레지스트리가 PostgreSQL에 기록되고,  
> Feast 서버는 동일한 PostgreSQL에서 피처 정의를 읽어 온라인 서빙을 수행합니다.

---

## 인프라 삭제

**주의:** 삭제하면 모든 데이터가 사라집니다.

```bash
terraform destroy
```

S3 버킷은 오브젝트가 남아 있으면 삭제되지 않을 수 있습니다. 이 경우:

```bash
aws s3 rm s3://$(terraform output -raw s3_assets_bucket) --recursive
terraform destroy
```

---

## 자주 쓰는 명령어

```bash
# 특정 리소스만 재적용
terraform apply -target=aws_instance.api

# 현재 상태 확인
terraform show

# 리소스 목록 확인
terraform state list

# 출력값만 다시 확인
terraform output

# 포맷 정리
terraform fmt

# user_data 변경 후 인스턴스 재생성 (주의: 데이터 초기화)
terraform apply -replace=aws_instance.airflow
```

---

## 운영 환경 전환 시 체크리스트

- [ ] `terraform.tfvars`를 Git에 커밋하지 않도록 `.gitignore`에 추가
- [ ] Terraform state를 S3 + DynamoDB로 원격 관리 (backend 설정)
- [ ] 각 SG의 아웃바운드 규칙을 필요한 포트만 명시적으로 허용
- [ ] ⑤ mlops-api 앞에 ALB 추가 후 SG 규칙을 `0.0.0.0/0` → ALB SG로 교체
- [ ] ② mlops-db를 EC2 → RDS로 전환 고려
- [ ] EBS 볼륨 자동 스냅샷 정책 설정 (AWS Backup)
- [ ] GitLab initial_root_password 변경 (기본값: `mlopsAdmin2024!`)
- [ ] MLflow / MinIO 자격증명 변경 (기본값: `minioadmin`)
- [ ] Airflow Fernet Key 설정 (`AIRFLOW__CORE__FERNET_KEY`)
