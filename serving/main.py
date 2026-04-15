"""
FastAPI 서빙 서버
================
커머스 카테고리 추천 API

엔드포인트:
  POST /predict/commerce  - customer_id 하나만 입력
                            · 기존 고객 (PostgreSQL customer_features 행 존재) → Redis 피처 조회, 없으면 DB 행으로 폴백 → 추론
                            · 신규 고객 (customer_features 행 없음 + customer_meta 있음) → KNN 유사 고객 → 추론
  POST /model/reload      - MLflow 최신 모델 재로드
  GET  /health
"""

import logging
import os
import mlflow
import numpy as np
import requests
from fastapi import FastAPI, HTTPException, BackgroundTasks
from pydantic import BaseModel
from sqlalchemy import create_engine, text
from typing import Optional

app = FastAPI(title="커머스 카테고리 추천 API", version="2.0.0")
_log = logging.getLogger(__name__)

# ─────────────────────────────────────────
# 환경 변수
# ─────────────────────────────────────────
MLFLOW_TRACKING_URI = os.environ.get("MLFLOW_TRACKING_URI", "http://mlflow:5000")
FEAST_SERVER_URL    = os.environ.get("FEAST_SERVER_URL",    "http://feast-server:6566")
DATABASE_URL        = os.environ.get("DATABASE_URL",        "postgresql+psycopg2://airflow:airflow@postgres/feast")

# ─────────────────────────────────────────
# 인코딩 매핑 (LabelEncoder 알파벳 순)
# ─────────────────────────────────────────
GENDER_ENCODING     = {"female": 0, "male": 1, "other": 2}
REGION_ENCODING     = {"busan": 0, "daegu": 1, "daejeon": 2, "incheon": 3, "seoul": 4}
MEMBERSHIP_ENCODING = {"bronze": 0, "gold": 1, "silver": 2, "vip": 3}
CATEGORY_DECODING   = {
    0: "beauty", 1: "books", 2: "electronics", 3: "fashion",
    4: "food",   5: "home",  6: "sports",
}

# ─────────────────────────────────────────
# 모델 (startup 시 로드)
# ─────────────────────────────────────────
commerce_model   = None   # customer-category-classifier  (RandomForest)
similarity_model = None   # customer-similarity-model     (KNN 기반 유사 고객 탐색)


def load_model():
    global commerce_model, similarity_model
    mlflow.set_tracking_uri(MLFLOW_TRACKING_URI)

    try:
        commerce_model = mlflow.sklearn.load_model("models:/customer-category-classifier/Production")
        print("카테고리 추천 모델 로드 완료")
    except Exception as e:
        print(f"카테고리 모델 로드 실패 (commerce_pipeline DAG 실행 후 재시도): {e}")

    try:
        similarity_model = mlflow.sklearn.load_model("models:/customer-similarity-model/Production")
        print("고객 유사도 모델 로드 완료")
    except Exception as e:
        print(f"유사도 모델 로드 실패 (commerce_pipeline DAG 실행 후 재시도): {e}")


# ─────────────────────────────────────────
# inference_logs 테이블 초기화
# ─────────────────────────────────────────
def init_db():
    try:
        engine = create_engine(DATABASE_URL)
        with engine.begin() as conn:
            conn.execute(text("""
                CREATE TABLE IF NOT EXISTS inference_logs (
                    id                       SERIAL PRIMARY KEY,
                    customer_id              INTEGER,
                    age                      INTEGER,
                    gender                   VARCHAR,
                    region                   VARCHAR,
                    membership_level         VARCHAR,
                    total_purchase_amount    FLOAT,
                    purchase_count           INTEGER,
                    avg_order_value          FLOAT,
                    days_since_last_purchase INTEGER,
                    predicted_category       VARCHAR,
                    similar_customer_id      INTEGER,
                    created_at               TIMESTAMP DEFAULT NOW()
                )
            """))
            # 옛 스키마(컬럼 누락)로 남아 있는 DB는 CREATE IF NOT EXISTS가 건드리지 않으므로 컬럼만 보강
            for ddl in (
                "ALTER TABLE inference_logs ADD COLUMN IF NOT EXISTS customer_id INTEGER",
                "ALTER TABLE inference_logs ADD COLUMN IF NOT EXISTS similar_customer_id INTEGER",
            ):
                conn.execute(text(ddl))
        print("inference_logs 테이블 준비 완료")
    except Exception as e:
        print(f"DB 초기화 실패: {e}")


def save_inference_log(customer_id: int, meta: dict, predicted_category: str, similar_customer_id: Optional[int]):
    """신규 고객 추론 이력을 백그라운드에서 저장 → retrain_pipeline 재학습에 활용"""
    # SQLAlchemy 2.x: engine.begin()으로 커밋 보장 (connect()+commit()만으로는 반영 안 되는 환경 방지)
    try:
        engine = create_engine(DATABASE_URL)
        payload = {
            "customer_id":              int(customer_id),
            "age":                      int(meta["age"]),
            "gender":                   str(meta["gender"]),
            "region":                   str(meta["region"]),
            "membership_level":         str(meta["membership_level"]),
            "total_purchase_amount":    float(meta["total_purchase_amount"]),
            "purchase_count":           int(meta["purchase_count"]),
            "avg_order_value":          float(meta["avg_order_value"]),
            "days_since_last_purchase": int(meta["days_since_last_purchase"]),
            "predicted_category":       str(predicted_category),
            "similar_customer_id":      int(similar_customer_id)
            if similar_customer_id is not None
            else None,
        }
        with engine.begin() as conn:
            conn.execute(
                text("""
                INSERT INTO inference_logs
                    (customer_id, age, gender, region, membership_level,
                     total_purchase_amount, purchase_count, avg_order_value,
                     days_since_last_purchase, predicted_category, similar_customer_id)
                VALUES
                    (:customer_id, :age, :gender, :region, :membership_level,
                     :total_purchase_amount, :purchase_count, :avg_order_value,
                     :days_since_last_purchase, :predicted_category, :similar_customer_id)
            """),
                payload,
            )
    except Exception:
        _log.exception("inference_log 저장 실패 (customer_id=%s)", customer_id)


@app.on_event("startup")
def startup():
    init_db()
    load_model()


# ─────────────────────────────────────────
# 데이터 조회 헬퍼
# ─────────────────────────────────────────
def get_redis_features(customer_id: int) -> Optional[dict]:
    """Feast Feature Server → Redis에서 고객 피처 조회. 없으면 None."""
    try:
        resp = requests.post(
            f"{FEAST_SERVER_URL}/get-online-features",
            json={
                "features": [
                    "customer_features:age",
                    "customer_features:gender",
                    "customer_features:region",
                    "customer_features:membership_level",
                    "customer_features:total_purchase_amount",
                    "customer_features:purchase_count",
                    "customer_features:avg_order_value",
                    "customer_features:days_since_last_purchase",
                ],
                "entities":           {"customer_id": [customer_id]},
                "full_feature_names": True,
            },
            timeout=10,
        )
    except requests.exceptions.ConnectionError:
        raise HTTPException(status_code=503, detail="Feast Feature Server에 연결할 수 없습니다.")

    if resp.status_code != 200:
        raise HTTPException(status_code=502, detail=f"Feast 서버 오류: {resp.text}")

    data          = resp.json()
    feature_names = data["metadata"]["feature_names"]
    fv = {}
    for i, name in enumerate(feature_names):
        values = data["results"][i]["values"]
        fv[name] = values[0] if values else None

    if fv.get("customer_features__age") is None:
        return None

    return {
        "age":                      fv["customer_features__age"],
        "gender":                   fv["customer_features__gender"],
        "region":                   fv["customer_features__region"],
        "membership_level":         fv["customer_features__membership_level"],
        "total_purchase_amount":    fv["customer_features__total_purchase_amount"],
        "purchase_count":           fv["customer_features__purchase_count"],
        "avg_order_value":          fv["customer_features__avg_order_value"],
        "days_since_last_purchase": fv["customer_features__days_since_last_purchase"],
    }


def customer_has_features_row(customer_id: int) -> bool:
    """
    feast DB의 customer_features에 해당 customer_id 행이 있으면 기존 고객(구매 이력 기반 피처 보유).
    행이 없으면 신규 고객으로 본다 (엔드포인트는 customer_id만 받으면 됨).
    """
    engine = create_engine(DATABASE_URL)
    with engine.connect() as conn:
        row = conn.execute(
            text("SELECT 1 FROM customer_features WHERE customer_id = :cid LIMIT 1"),
            {"cid": customer_id},
        ).fetchone()
    return row is not None


def get_customer_features_from_db(customer_id: int) -> Optional[dict]:
    """customer_features 테이블에서 피처 1건 조회 (Redis 폴백)."""
    try:
        engine = create_engine(DATABASE_URL)
        with engine.connect() as conn:
            row = conn.execute(
                text("""
                    SELECT age, gender, region, membership_level,
                           total_purchase_amount, purchase_count,
                           avg_order_value, days_since_last_purchase
                    FROM customer_features
                    WHERE customer_id = :cid
                """),
                {"cid": customer_id},
            ).fetchone()
        if row is None:
            return None
        return {
            "age":                      row[0],
            "gender":                   row[1],
            "region":                   row[2],
            "membership_level":         row[3],
            "total_purchase_amount":    float(row[4]),
            "purchase_count":           int(row[5]),
            "avg_order_value":          float(row[6]),
            "days_since_last_purchase": int(row[7]),
        }
    except Exception as e:
        print(f"customer_features DB 조회 실패: {e}")
        return None


def get_customer_meta(customer_id: int) -> Optional[dict]:
    """customer_meta 테이블에서 고객 기본 프로필 조회. 없으면 None."""
    try:
        engine = create_engine(DATABASE_URL)
        with engine.connect() as conn:
            row = conn.execute(text("""
                SELECT age, gender, region, membership_level,
                       total_purchase_amount, purchase_count,
                       avg_order_value, days_since_last_purchase
                FROM customer_meta
                WHERE customer_id = :cid
            """), {"cid": customer_id}).fetchone()
        if row is None:
            return None
        return {
            "age":                      row[0],
            "gender":                   row[1],
            "region":                   row[2],
            "membership_level":         row[3],
            "total_purchase_amount":    float(row[4]),
            "purchase_count":           int(row[5]),
            "avg_order_value":          float(row[6]),
            "days_since_last_purchase": int(row[7]),
        }
    except Exception as e:
        print(f"customer_meta 조회 실패: {e}")
        return None


def encode_features(features: dict) -> np.ndarray:
    """피처 dict → 모델 입력 행렬 (인코딩 포함)"""
    gender_enc     = GENDER_ENCODING.get(features["gender"])
    region_enc     = REGION_ENCODING.get(features["region"])
    membership_enc = MEMBERSHIP_ENCODING.get(features["membership_level"])

    if gender_enc is None:
        raise HTTPException(status_code=422, detail=f"gender 값 오류: {features['gender']}")
    if region_enc is None:
        raise HTTPException(status_code=422, detail=f"region 값 오류: {features['region']}")
    if membership_enc is None:
        raise HTTPException(status_code=422, detail=f"membership_level 값 오류: {features['membership_level']}")

    return np.array([[
        features["age"], gender_enc, region_enc, membership_enc,
        features["total_purchase_amount"], features["purchase_count"],
        features["avg_order_value"], features["days_since_last_purchase"],
    ]])


def run_inference(features: dict):
    """features dict → (predicted_category, category_probs)"""
    X          = encode_features(features)
    prediction = int(commerce_model.predict(X)[0])
    probas     = commerce_model.predict_proba(X)[0]
    category_probs = {CATEGORY_DECODING[i]: round(float(p), 4) for i, p in enumerate(probas)}
    return CATEGORY_DECODING[prediction], category_probs


# ─────────────────────────────────────────
# 요청/응답 스키마
# ─────────────────────────────────────────
class CommerceRequest(BaseModel):
    """
    customer_id 하나만 입력하면 됩니다.
    - 기존 고객: PostgreSQL `customer_features`에 행이 있음 → Redis(또는 DB) 구매 이력 피처로 추론
    - 신규 고객: `customer_features`에 행이 없고 `customer_meta`에만 있음 → KNN 유사 고객 경로
    """
    customer_id: int

    class Config:
        json_schema_extra = {
            "example": {"customer_id": 42}
        }


class CommerceResponse(BaseModel):
    customer_id:             int
    recommended_category:    str
    category_probabilities:  dict
    features_used:           dict
    feature_source:          str           # "feast_redis" | "postgres_customer_features" | "similar_customer:{id}" | ...
    similar_customer_id:     Optional[int] # 신규 고객일 때 참조한 유사 고객 ID


# ─────────────────────────────────────────
# 단일 추론 엔드포인트
# ─────────────────────────────────────────
@app.post("/predict/commerce", response_model=CommerceResponse, summary="카테고리 추천 (기존/신규 고객 통합)")
def predict_commerce(req: CommerceRequest, background_tasks: BackgroundTasks):
    """
    **customer_id 하나만 입력**하면 기존/신규 고객을 자동으로 판단합니다.

    판별 기준은 **PostgreSQL `customer_features` 테이블에 해당 customer_id 행이 있는지**입니다.

    ### 기존 고객 (`customer_features`에 행 있음)

    1. Feast Feature Server → Redis에서 피처 조회
    2. Redis에 없으면 같은 테이블에서 오프라인 행을 읽어 폴백 (materialize 지연 등)
    3. 카테고리 추천 모델 추론
    4. `feature_source: "feast_redis"` 또는 `"postgres_customer_features"`

    ### 신규 고객 (`customer_features`에 행 없음, `customer_meta`에만 있음)

    1. `customer_meta`에서 가입 시 프로필 조회
    2. KNN 유사도 모델로 가장 유사한 기존 고객 탐색
    3. 유사 고객 피처로 추론 (또는 메타 직접 폴백)
    4. `feature_source: "similar_customer:{유사 고객 ID}"` 등
    5. 추론 이력을 `inference_logs`에 저장 → retrain_pipeline 재학습에 활용
    """
    if commerce_model is None:
        load_model()
        if commerce_model is None:
            raise HTTPException(
                status_code=503,
                detail="카테고리 모델 미로드. commerce_pipeline DAG를 먼저 실행하세요."
            )

    # ── 경로 1: 기존 고객 (customer_features 테이블에 행 있음) ───────────────
    if customer_has_features_row(req.customer_id):
        redis_features = get_redis_features(req.customer_id)
        if redis_features is not None:
            predicted_category, category_probs = run_inference(redis_features)
            return CommerceResponse(
                customer_id=req.customer_id,
                recommended_category=predicted_category,
                category_probabilities=category_probs,
                features_used=redis_features,
                feature_source="feast_redis",
                similar_customer_id=None,
            )
        db_features = get_customer_features_from_db(req.customer_id)
        if db_features is not None:
            predicted_category, category_probs = run_inference(db_features)
            return CommerceResponse(
                customer_id=req.customer_id,
                recommended_category=predicted_category,
                category_probabilities=category_probs,
                features_used=db_features,
                feature_source="postgres_customer_features",
                similar_customer_id=None,
            )
        raise HTTPException(
            status_code=503,
            detail="customer_features 행은 있으나 피처를 불러올 수 없습니다. Feast materialize 상태를 확인하세요.",
        )

    # ── 경로 2: 신규 고객 (customer_features 행 없음 → customer_meta) ───────
    if similarity_model is None:
        load_model()
        if similarity_model is None:
            raise HTTPException(
                status_code=503,
                detail="유사도 모델 미로드. commerce_pipeline DAG를 먼저 실행하세요."
            )

    meta = get_customer_meta(req.customer_id)
    if meta is None:
        raise HTTPException(
            status_code=404,
            detail=(
                f"customer_id {req.customer_id}을(를) 찾을 수 없습니다. "
                f"customer_features에도 없고 customer_meta에도 등록되지 않은 고객입니다."
            )
        )

    # customer_meta 프로필로 KNN 유사 고객 탐색
    X_new      = encode_features(meta)
    similar_id = int(similarity_model.predict(X_new)[0])
    print(f"신규 고객 {req.customer_id} → 유사 고객 ID: {similar_id}")

    # 유사 고객의 Redis 피처로 추론
    similar_features = get_redis_features(similar_id)
    if similar_features is None:
        similar_features = get_customer_features_from_db(similar_id)
    if similar_features is None:
        # fallback: 유사 고객 피처를 못 가져오면 신규 고객 customer_meta 프로필로 직접 추론
        print(f"유사 고객 {similar_id}의 피처 없음 → customer_meta 프로필로 직접 추론")
        predicted_category, category_probs = run_inference(meta)
        feature_source   = "customer_meta_direct"
        features_for_log = meta
        similar_id       = None
    else:
        predicted_category, category_probs = run_inference(similar_features)
        feature_source   = f"similar_customer:{similar_id}"
        features_for_log = meta

    # 신규 고객 추론 이력 저장 (retrain_pipeline 활용)
    background_tasks.add_task(
        save_inference_log, req.customer_id, features_for_log, predicted_category, similar_id
    )

    return CommerceResponse(
        customer_id=req.customer_id,
        recommended_category=predicted_category,
        category_probabilities=category_probs,
        features_used=similar_features or meta,
        feature_source=feature_source,
        similar_customer_id=similar_id,
    )


# ─────────────────────────────────────────
# 모델 재로드
# ─────────────────────────────────────────
@app.post("/model/reload", summary="모델 재로드")
def reload_model():
    """retrain_pipeline 완료 후 자동 호출됩니다."""
    load_model()
    return {
        "status":                  "reloaded",
        "commerce_model_loaded":   commerce_model is not None,
        "similarity_model_loaded": similarity_model is not None,
    }


# ─────────────────────────────────────────
# 헬스체크
# ─────────────────────────────────────────
@app.get("/health", summary="헬스체크")
def health():
    try:
        engine = create_engine(DATABASE_URL)
        with engine.connect() as conn:
            log_count  = conn.execute(text("SELECT COUNT(*) FROM inference_logs")).scalar()
            meta_count = conn.execute(text("SELECT COUNT(*) FROM customer_meta")).scalar()
        db_status = f"connected (inference_logs: {log_count}건, customer_meta: {meta_count}명)"
    except Exception:
        db_status = "disconnected"

    return {
        "status":                  "ok",
        "commerce_model_loaded":   commerce_model is not None,
        "similarity_model_loaded": similarity_model is not None,
        "db":                      db_status,
    }
