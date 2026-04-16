"""
Commerce 파이프라인
==================
고객 구매 데이터 기반 상품 카테고리 추천 모델 + 고객 유사도 모델

Flow:
  generate_data → feast_materialize → train_category_model → register_category_model
                                    → train_similarity_model → register_similarity_model
"""

import os

from airflow import DAG
from airflow.operators.python import PythonOperator
from datetime import datetime, timedelta

default_args = {
    "owner": "mlops",
    "retries": 1,
    "retry_delay": timedelta(minutes=2),
}

POSTGRES_CONN = "postgresql+psycopg2://airflow:airflow@postgres/feast"
MLFLOW_TRACKING_URI = "http://mlflow:5000"
FEAST_REPO_PATH = "/feast"

CATEGORIES        = ["beauty", "books", "electronics", "fashion", "food", "home", "sports"]
GENDERS           = ["male", "female", "other"]
REGIONS           = ["seoul", "busan", "incheon", "daegu", "daejeon"]
MEMBERSHIP_LEVELS = ["bronze", "silver", "gold", "vip"]


# ─────────────────────────────────────────
# Task 1: 고객 데이터 생성 → PostgreSQL
# ─────────────────────────────────────────
def generate_commerce_data():
    import pandas as pd
    import numpy as np
    from sqlalchemy import create_engine
    from datetime import datetime as dt

    np.random.seed(42)
    n     = 300   # 기존 고객 (purchase history 있음)
    new_n = 50    # 신규 고객 (가입만 함, purchase history 없음)

    ages         = np.random.randint(18, 65, n)
    genders      = np.random.choice(GENDERS, n)
    regions      = np.random.choice(REGIONS, n)
    membership   = np.random.choice(MEMBERSHIP_LEVELS, n, p=[0.4, 0.3, 0.2, 0.1])
    purchase_cnt = np.random.randint(1, 100, n)
    total_amount = np.round(purchase_cnt * np.random.uniform(15000, 80000, n), 0)
    avg_order    = np.round(total_amount / purchase_cnt, 0)
    days_since   = np.random.randint(0, 365, n)

    def assign_category(age, gender, mbr, cnt, amount):
        score = np.zeros(7)
        score[0] = (1.5 if gender == "female" else 0.3) * (1.3 if 25 <= age <= 45 else 0.7)          # beauty
        score[1] = 1.0 * (1.2 if amount > 1_000_000 else 0.8)                                         # books
        score[2] = (1.4 if gender == "male" else 0.4) * (1.5 if age < 35 else 0.8)                    # electronics
        score[3] = (1.5 if gender == "female" else 0.3) * (1.3 if mbr in ["gold", "vip"] else 0.7)   # fashion
        score[4] = 1.0 * (1.5 if cnt > 50 else 0.8)                                                   # food
        score[5] = (1.4 if age > 40 else 0.6) * (1.5 if mbr == "vip" else 0.8)                       # home
        score[6] = (1.2 if gender == "male" else 0.6) * (1.4 if age < 40 else 0.6)                   # sports
        score /= score.sum()
        return np.random.choice(CATEGORIES, p=score)

    categories = [
        assign_category(ages[i], genders[i], membership[i], purchase_cnt[i], total_amount[i])
        for i in range(n)
    ]

    df = pd.DataFrame({
        "customer_id":              range(1, n + 1),
        "age":                      ages.astype(int),
        "gender":                   genders,
        "region":                   regions,
        "membership_level":         membership,
        "total_purchase_amount":    total_amount.astype(float),
        "purchase_count":           purchase_cnt.astype(int),
        "avg_order_value":          avg_order.astype(float),
        "days_since_last_purchase": days_since.astype(int),
        "favorite_category":        categories,
        "event_timestamp":          dt.now(),
    })

    engine = create_engine(POSTGRES_CONN)

    # ── customer_features: Feast 오프라인 스토어 (기존 고객 300명) ──────────────
    df.to_sql("customer_features", engine, if_exists="replace", index=False)
    print(f"customer_features: {n}건 저장 완료")
    print(df["favorite_category"].value_counts().to_string())

    # ── customer_meta: 회원 메타 테이블 (전체 고객 = 기존 300 + 신규 50) ────────
    # 기존 고객: 실제 구매 이력 포함
    meta_existing = df[[
        "customer_id", "age", "gender", "region", "membership_level",
        "total_purchase_amount", "purchase_count", "avg_order_value",
        "days_since_last_purchase",
    ]].copy()
    meta_existing["created_at"] = dt.now()

    # 신규 고객 (IDs 301~350): 가입 시 입력한 기본 프로필만 있음, 구매 이력 없음
    np.random.seed(99)
    new_ages       = np.random.randint(18, 65, new_n)
    new_genders    = np.random.choice(GENDERS, new_n)
    new_regions    = np.random.choice(REGIONS, new_n)
    new_membership = np.random.choice(MEMBERSHIP_LEVELS, new_n)

    meta_new = pd.DataFrame({
        "customer_id":              range(n + 1, n + new_n + 1),
        "age":                      new_ages.astype(int),
        "gender":                   new_genders,
        "region":                   new_regions,
        "membership_level":         new_membership,
        "total_purchase_amount":    0.0,   # 구매 이력 없음
        "purchase_count":           0,
        "avg_order_value":          0.0,
        "days_since_last_purchase": 9999,  # 구매 없음을 의미
        "created_at":               dt.now(),
    })

    meta_all = pd.concat([meta_existing, meta_new], ignore_index=True)
    meta_all.to_sql("customer_meta", engine, if_exists="replace", index=False)
    print(f"customer_meta: 기존 {n}명 + 신규 {new_n}명 = 총 {n + new_n}명 저장 완료")
    print(f"  - 기존 고객: customer_features + customer_meta 모두 존재 (데모 ID 1 ~ {n})")
    print(f"  - 신규 고객: customer_meta만 존재, customer_features 행 없음 (데모 ID {n+1} ~ {n+new_n})")
    print(f"  - 서빙 판별: customer_features에 행 없으면 신규 → KNN 유사 고객 경로")


# ─────────────────────────────────────────
# Task 2: Feast Materialize (PostgreSQL → Redis)
# ─────────────────────────────────────────
def feast_materialize():
    import subprocess
    from datetime import datetime as dt

    for cmd in [
        ["feast", "apply"],
        ["feast", "materialize-incremental", dt.now().strftime("%Y-%m-%dT%H:%M:%S")],
    ]:
        result = subprocess.run(cmd, cwd=FEAST_REPO_PATH, capture_output=True, text=True)
        print(result.stdout)
        if result.returncode != 0:
            raise RuntimeError(f"{' '.join(cmd)} 실패:\n{result.stderr}")


# ─────────────────────────────────────────
# Task 3: 카테고리 추천 모델 학습
# ─────────────────────────────────────────
def train_category_model():
    import pandas as pd
    import numpy as np
    from sklearn.ensemble import RandomForestClassifier
    from sklearn.preprocessing import LabelEncoder
    from sklearn.model_selection import train_test_split
    from sklearn.metrics import accuracy_score, classification_report
    from sqlalchemy import create_engine
    import mlflow
    import mlflow.sklearn

    engine = create_engine(POSTGRES_CONN)
    df = pd.read_sql("SELECT * FROM customer_features", engine)

    le_gender     = LabelEncoder()
    le_region     = LabelEncoder()
    le_membership = LabelEncoder()
    le_category   = LabelEncoder()

    df["gender_encoded"]     = le_gender.fit_transform(df["gender"])
    df["region_encoded"]     = le_region.fit_transform(df["region"])
    df["membership_encoded"] = le_membership.fit_transform(df["membership_level"])
    df["category_encoded"]   = le_category.fit_transform(df["favorite_category"])

    print(f"gender classes:     {list(le_gender.classes_)}")
    print(f"region classes:     {list(le_region.classes_)}")
    print(f"membership classes: {list(le_membership.classes_)}")
    print(f"category classes:   {list(le_category.classes_)}")

    feature_cols = [
        "age", "gender_encoded", "region_encoded", "membership_encoded",
        "total_purchase_amount", "purchase_count", "avg_order_value",
        "days_since_last_purchase",
    ]

    X = df[feature_cols]
    y = df["category_encoded"]
    X_train, X_test, y_train, y_test = train_test_split(X, y, test_size=0.2, random_state=42)

    mlflow.set_tracking_uri(MLFLOW_TRACKING_URI)
    mlflow.set_experiment("commerce")

    with mlflow.start_run() as run:
        mlflow.set_tags({
            "git_commit":         os.environ.get("CI_COMMIT_SHA", "local"),
            "git_branch":         os.environ.get("CI_COMMIT_BRANCH", "local"),
            "gitlab_pipeline_id": os.environ.get("CI_PIPELINE_ID", ""),
        })

        model = RandomForestClassifier(n_estimators=100, max_depth=10, random_state=42)
        model.fit(X_train, y_train)

        y_pred = model.predict(X_test)
        acc = accuracy_score(y_test, y_pred)

        mlflow.log_params({
            "n_estimators": 100,
            "max_depth":    10,
            "n_features":   len(feature_cols),
            "n_samples":    len(df),
        })
        mlflow.log_metric("accuracy", acc)

        mlflow.sklearn.log_model(
            model,
            artifact_path="model",
            registered_model_name="customer-category-classifier",
        )

        print(f"\n정확도: {acc:.4f}")
        print(f"\n{classification_report(y_test, y_pred, target_names=le_category.classes_)}")
        print(f"Run ID: {run.info.run_id}")


# ─────────────────────────────────────────
# Task 4: 카테고리 모델 Production 등록
# ─────────────────────────────────────────
def register_category_model():
    import mlflow
    from mlflow import MlflowClient

    mlflow.set_tracking_uri(MLFLOW_TRACKING_URI)
    client = MlflowClient()

    versions = client.get_latest_versions("customer-category-classifier", stages=["None"])
    if not versions:
        raise RuntimeError("등록된 모델 버전이 없습니다.")

    latest = versions[0]
    client.transition_model_version_stage(
        name="customer-category-classifier",
        version=latest.version,
        stage="Production",
        archive_existing_versions=True,
    )
    print(f"customer-category-classifier v{latest.version} → Production 등록 완료")


# ─────────────────────────────────────────
# Task 5: 고객 유사도 모델 학습 (KNN 기반 신규 고객 콜드 스타트)
#
# 신규 고객이 입력되면, 해당 고객과 가장 유사한 기존 고객을 찾아
# 그 고객의 Redis 피처를 사용해 추론합니다.
# ─────────────────────────────────────────
def train_similarity_model():
    import pandas as pd
    import numpy as np
    from sklearn.base import BaseEstimator
    from sklearn.neighbors import NearestNeighbors
    from sklearn.preprocessing import StandardScaler
    from sqlalchemy import create_engine
    import mlflow
    import mlflow.sklearn

    # ── 유사도 탐색기 ─────────────────────────
    class CustomerSimilarityFinder(BaseEstimator):
        """
        신규 고객 피처 벡터를 입력받아 가장 유사한 기존 customer_id를 반환합니다.

        fit(X_encoded_scaled, customer_ids):
            - X: 인코딩+정규화된 피처 행렬
            - customer_ids: 각 행에 대응하는 customer_id 배열
        predict(X) → customer_ids 배열
        """
        def __init__(self, n_neighbors=1):
            self.n_neighbors = n_neighbors

        def fit(self, X, customer_ids):
            self.customer_ids_ = np.array(customer_ids)
            self.scaler_       = StandardScaler()
            X_scaled           = self.scaler_.fit_transform(X)
            self.nn_           = NearestNeighbors(n_neighbors=self.n_neighbors, metric="euclidean")
            self.nn_.fit(X_scaled)
            return self

        def predict(self, X):
            X_scaled = self.scaler_.transform(np.array(X))
            _, indices = self.nn_.kneighbors(X_scaled)
            return self.customer_ids_[indices[:, 0]]

    # ── 데이터 로드 및 인코딩 ─────────────────
    GENDER_ENCODING     = {"female": 0, "male": 1, "other": 2}
    REGION_ENCODING     = {"busan": 0, "daegu": 1, "daejeon": 2, "incheon": 3, "seoul": 4}
    MEMBERSHIP_ENCODING = {"bronze": 0, "gold": 1, "silver": 2, "vip": 3}

    engine = create_engine(POSTGRES_CONN)
    df = pd.read_sql("SELECT * FROM customer_features", engine)

    df["gender_encoded"]     = df["gender"].map(GENDER_ENCODING)
    df["region_encoded"]     = df["region"].map(REGION_ENCODING)
    df["membership_encoded"] = df["membership_level"].map(MEMBERSHIP_ENCODING)

    feature_cols = [
        "age", "gender_encoded", "region_encoded", "membership_encoded",
        "total_purchase_amount", "purchase_count", "avg_order_value",
        "days_since_last_purchase",
    ]

    X            = df[feature_cols].values
    customer_ids = df["customer_id"].values

    # ── MLflow 기록 ───────────────────────────
    mlflow.set_tracking_uri(MLFLOW_TRACKING_URI)
    mlflow.set_experiment("commerce")

    with mlflow.start_run(run_name="similarity_model") as run:
        mlflow.set_tags({
            "git_commit":         os.environ.get("CI_COMMIT_SHA", "local"),
            "git_branch":         os.environ.get("CI_COMMIT_BRANCH", "local"),
            "gitlab_pipeline_id": os.environ.get("CI_PIPELINE_ID", ""),
        })

        finder = CustomerSimilarityFinder(n_neighbors=1)
        finder.fit(X, customer_ids)

        mlflow.log_params({
            "n_neighbors":  1,
            "metric":       "euclidean",
            "n_customers":  len(customer_ids),
            "scaler":       "StandardScaler",
        })

        # 자기 자신과 비교했을 때 정확도 (sanity check)
        preds = finder.predict(X)
        self_match = float(np.mean(preds == customer_ids))
        mlflow.log_metric("self_match_rate", self_match)
        print(f"유사도 모델 자기 매칭률: {self_match:.4f} (1.0이어야 정상)")

        mlflow.sklearn.log_model(
            finder,
            artifact_path="model",
            registered_model_name="customer-similarity-model",
        )

        print(f"고객 유사도 모델 학습 완료 (고객 수: {len(customer_ids)})")
        print(f"Run ID: {run.info.run_id}")


# ─────────────────────────────────────────
# Task 6: 유사도 모델 Production 등록
# ─────────────────────────────────────────
def register_similarity_model():
    import mlflow
    from mlflow import MlflowClient

    mlflow.set_tracking_uri(MLFLOW_TRACKING_URI)
    client = MlflowClient()

    versions = client.get_latest_versions("customer-similarity-model", stages=["None"])
    if not versions:
        raise RuntimeError("등록된 유사도 모델 버전이 없습니다.")

    latest = versions[0]
    client.transition_model_version_stage(
        name="customer-similarity-model",
        version=latest.version,
        stage="Production",
        archive_existing_versions=True,
    )
    print(f"customer-similarity-model v{latest.version} → Production 등록 완료")


# ─────────────────────────────────────────
# DAG 정의
# ─────────────────────────────────────────
with DAG(
    dag_id="commerce_pipeline",
    default_args=default_args,
    start_date=datetime(2024, 1, 1),
    schedule_interval=None,
    catchup=False,
    tags=["commerce", "mlops"],
    description="고객 구매 데이터 기반 카테고리 추천 + 유사도 모델 파이프라인",
) as dag:

    t1 = PythonOperator(task_id="generate_commerce_data",    python_callable=generate_commerce_data)
    t2 = PythonOperator(task_id="feast_materialize",         python_callable=feast_materialize)
    t3 = PythonOperator(task_id="train_category_model",      python_callable=train_category_model)
    t4 = PythonOperator(task_id="register_category_model",   python_callable=register_category_model)
    t5 = PythonOperator(task_id="train_similarity_model",    python_callable=train_similarity_model)
    t6 = PythonOperator(task_id="register_similarity_model", python_callable=register_similarity_model)

    # 데이터 생성 → Feast 동기화 → 카테고리 모델 학습/등록 → 유사도 모델 학습/등록
    t1 >> t2 >> t3 >> t4 >> t5 >> t6
