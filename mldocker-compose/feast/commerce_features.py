"""
Feast 피처 정의
===============
공식 quickstart 기준 구조:
  Entity → FeatureView (online=True) → FeatureService

참고: https://docs.feast.dev/getting-started/quickstart
"""

from datetime import timedelta

from feast import Entity, FeatureService, FeatureView, Field
from feast.infra.offline_stores.contrib.postgres_offline_store.postgres_source import (
    PostgreSQLSource,
)
from feast.types import Float32, Int64, String

# ─────────────────────────────────────────
# Entity
# join_keys: 온라인 스토어(Redis) 조회 시 기준 키
# ─────────────────────────────────────────
customer = Entity(
    name="customer",
    join_keys=["customer_id"],
    description="고객 ID",
)

# ─────────────────────────────────────────
# 데이터 소스 (PostgreSQL 오프라인 스토어)
# ─────────────────────────────────────────
customer_source = PostgreSQLSource(
    name="customer_features_source",
    query="SELECT * FROM customer_features",
    timestamp_field="event_timestamp",
)

# ─────────────────────────────────────────
# Feature View
# online=True: feast materialize 시 Redis(온라인 스토어)에 동기화
# ─────────────────────────────────────────
customer_feature_view = FeatureView(
    name="customer_features",
    entities=[customer],
    ttl=timedelta(days=30),
    schema=[
        Field(name="age",                      dtype=Int64),
        Field(name="gender",                   dtype=String),
        Field(name="region",                   dtype=String),
        Field(name="membership_level",         dtype=String),
        Field(name="total_purchase_amount",    dtype=Float32),
        Field(name="purchase_count",           dtype=Int64),
        Field(name="avg_order_value",          dtype=Float32),
        Field(name="days_since_last_purchase", dtype=Int64),
    ],
    online=True,
    source=customer_source,
    tags={"team": "mlops-commerce"},
)

# ─────────────────────────────────────────
# Feature Service
# 모델이 사용하는 피처 묶음을 버전으로 관리
# serving/main.py 에서 feature_service 이름으로 호출
# ─────────────────────────────────────────
customer_feature_service = FeatureService(
    name="customer_feature_service",
    features=[customer_feature_view],
    tags={"model": "customer-category-classifier"},
)
