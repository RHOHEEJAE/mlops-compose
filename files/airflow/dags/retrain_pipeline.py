"""
재학습 파이프라인
================
FastAPI 추론 로그(inference_logs)가 쌓이면 자동으로 재학습

Flow: check_new_data → retrain_model → compare_and_register → reload_serving

조건:
  - inference_logs에 30건 이상 쌓여야 재학습 실행
  - 새 모델 정확도 >= 기존 Production 모델 정확도일 때만 교체
"""

import os

from airflow import DAG
from airflow.operators.python import PythonOperator
from airflow.exceptions import AirflowSkipException
from datetime import datetime, timedelta

default_args = {
    "owner": "mlops",
    "retries": 1,
    "retry_delay": timedelta(minutes=2),
}

POSTGRES_CONN        = "postgresql+psycopg2://airflow:airflow@postgres/feast"
MLFLOW_TRACKING_URI  = "http://mlflow:5000"
FASTAPI_URL          = "http://fastapi-serving:8000"
MIN_NEW_DATA         = 30   # 재학습 트리거 최소 데이터 수


# ─────────────────────────────────────────
# Task 1: 새 데이터 충분한지 확인
# ─────────────────────────────────────────
def check_new_data(**context):
    import pandas as pd
    from sqlalchemy import create_engine

    engine = create_engine(POSTGRES_CONN)
    count = pd.read_sql("SELECT COUNT(*) AS cnt FROM inference_logs", engine)["cnt"][0]

    print(f"inference_logs 누적 데이터: {count}건 (최소 {MIN_NEW_DATA}건 필요)")

    if count < MIN_NEW_DATA:
        raise AirflowSkipException(
            f"데이터 부족 ({count}/{MIN_NEW_DATA}건). 추론 요청이 더 쌓이면 자동 재학습됩니다."
        )

    context["ti"].xcom_push(key="new_data_count", value=int(count))


# ─────────────────────────────────────────
# Task 2: 기존 데이터 + 추론 로그 합쳐서 재학습
# ─────────────────────────────────────────
def retrain_model(**context):
    import pandas as pd
    import numpy as np
    from sklearn.ensemble import RandomForestClassifier
    from sklearn.preprocessing import LabelEncoder
    from sklearn.model_selection import train_test_split
    from sklearn.metrics import accuracy_score
    from sqlalchemy import create_engine
    import mlflow
    import mlflow.sklearn

    engine = create_engine(POSTGRES_CONN)

    # 기존 학습 데이터
    original = pd.read_sql("SELECT * FROM customer_features", engine)

    # 추론 로그 (predicted_category를 label로 사용)
    logs = pd.read_sql("SELECT * FROM inference_logs", engine)
    logs = logs.rename(columns={"predicted_category": "favorite_category"})
    logs["customer_id"]      = -1
    logs["event_timestamp"]  = logs["created_at"]

    # 공통 컬럼만 추출해서 합치기
    common_cols = [
        "age", "gender", "region", "membership_level",
        "total_purchase_amount", "purchase_count",
        "avg_order_value", "days_since_last_purchase", "favorite_category",
    ]
    combined = pd.concat(
        [original[common_cols], logs[common_cols]],
        ignore_index=True,
    )

    print(f"학습 데이터: 기존 {len(original)}건 + 신규 {len(logs)}건 = 총 {len(combined)}건")
    print(combined["favorite_category"].value_counts().to_string())

    # 인코딩
    le_gender     = LabelEncoder()
    le_region     = LabelEncoder()
    le_membership = LabelEncoder()
    le_category   = LabelEncoder()

    combined["gender_encoded"]     = le_gender.fit_transform(combined["gender"])
    combined["region_encoded"]     = le_region.fit_transform(combined["region"])
    combined["membership_encoded"] = le_membership.fit_transform(combined["membership_level"])
    combined["category_encoded"]   = le_category.fit_transform(combined["favorite_category"])

    feature_cols = [
        "age", "gender_encoded", "region_encoded", "membership_encoded",
        "total_purchase_amount", "purchase_count", "avg_order_value",
        "days_since_last_purchase",
    ]

    X = combined[feature_cols]
    y = combined["category_encoded"]
    X_train, X_test, y_train, y_test = train_test_split(X, y, test_size=0.2, random_state=42)

    mlflow.set_tracking_uri(MLFLOW_TRACKING_URI)
    mlflow.set_experiment("commerce-retrain")

    with mlflow.start_run() as run:
        mlflow.set_tags({
            "git_commit":         os.environ.get("CI_COMMIT_SHA", "local"),
            "git_branch":         os.environ.get("CI_COMMIT_BRANCH", "local"),
            "gitlab_pipeline_id": os.environ.get("CI_PIPELINE_ID", ""),
            "trigger":            "retrain_pipeline",
        })

        model = RandomForestClassifier(n_estimators=100, max_depth=10, random_state=42)
        model.fit(X_train, y_train)

        acc = accuracy_score(y_test, model.predict(X_test))

        mlflow.log_params({
            "n_estimators":   100,
            "max_depth":      10,
            "total_samples":  len(combined),
            "new_samples":    len(logs),
        })
        mlflow.log_metric("accuracy", acc)

        mlflow.sklearn.log_model(
            model,
            artifact_path="model",
            registered_model_name="customer-category-classifier",
        )

        print(f"새 모델 정확도: {acc:.4f}")
        context["ti"].xcom_push(key="new_accuracy",  value=float(acc))
        context["ti"].xcom_push(key="new_run_id",    value=run.info.run_id)


# ─────────────────────────────────────────
# Task 3: 기존 Production 모델과 비교 후 교체
# ─────────────────────────────────────────
def compare_and_register(**context):
    import mlflow
    from mlflow import MlflowClient

    mlflow.set_tracking_uri(MLFLOW_TRACKING_URI)
    client = MlflowClient()

    new_acc = context["ti"].xcom_pull(key="new_accuracy", task_ids="retrain_model")

    # 기존 Production 모델 정확도 조회
    prev_acc = 0.0
    try:
        prod_versions = client.get_latest_versions("customer-category-classifier", stages=["Production"])
        if prod_versions:
            prod_run = client.get_run(prod_versions[0].run_id)
            prev_acc = float(prod_run.data.metrics.get("accuracy", 0.0))
            print(f"기존 Production 정확도: {prev_acc:.4f}")
    except Exception as e:
        print(f"기존 모델 정확도 조회 실패 (처음 등록): {e}")

    print(f"새 모델 정확도: {new_acc:.4f}")

    if new_acc >= prev_acc:
        # 새 버전 Production 승격
        new_versions = client.get_latest_versions("customer-category-classifier", stages=["None"])
        if new_versions:
            client.transition_model_version_stage(
                name="customer-category-classifier",
                version=new_versions[0].version,
                stage="Production",
                archive_existing_versions=True,
            )
            print(f"v{new_versions[0].version} → Production 승격 (정확도 {prev_acc:.4f} → {new_acc:.4f})")
    else:
        raise AirflowSkipException(
            f"새 모델({new_acc:.4f})이 기존 모델({prev_acc:.4f})보다 성능이 낮아 교체하지 않습니다."
        )


# ─────────────────────────────────────────
# Task 4: FastAPI 모델 재로드
# ─────────────────────────────────────────
def reload_serving():
    import requests as req

    try:
        resp = req.post(f"{FASTAPI_URL}/model/reload", timeout=30)
        print(f"FastAPI 모델 재로드 완료: {resp.json()}")
    except Exception as e:
        print(f"FastAPI 재로드 실패 (수동으로 호출 필요): {e}")


# ─────────────────────────────────────────
# DAG 정의 (매일 자정 자동 실행)
# ─────────────────────────────────────────
with DAG(
    dag_id="retrain_pipeline",
    default_args=default_args,
    start_date=datetime(2024, 1, 1),
    schedule_interval="0 0 * * *",   # 매일 자정
    catchup=False,
    tags=["commerce", "retrain", "mlops"],
    description="inference_logs 기반 자동 재학습 파이프라인",
) as dag:

    t1 = PythonOperator(task_id="check_new_data",       python_callable=check_new_data,       provide_context=True)
    t2 = PythonOperator(task_id="retrain_model",        python_callable=retrain_model,        provide_context=True)
    t3 = PythonOperator(task_id="compare_and_register", python_callable=compare_and_register, provide_context=True)
    t4 = PythonOperator(task_id="reload_serving",       python_callable=reload_serving)

    t1 >> t2 >> t3 >> t4
