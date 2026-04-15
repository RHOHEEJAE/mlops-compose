from datetime import timedelta
from feast import Entity, FeatureView, Field
from feast.infra.offline_stores.contrib.postgres_offline_store.postgres_source import PostgreSQLSource
from feast.types import Float32, Int64, String

# ─────────────────────────────────────────
# Entity 정의
# ─────────────────────────────────────────
customer = Entity(
    name="customer_id",
    description="고객 ID",
)

# ─────────────────────────────────────────
# 데이터 소스 (PostgreSQL)
# ─────────────────────────────────────────
customer_source = PostgreSQLSource(
    name="customer_features_source",
    query="SELECT * FROM customer_features",
    timestamp_field="event_timestamp",
)

# ─────────────────────────────────────────
# Feature View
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
    source=customer_source,
    tags={"team": "mlops-commerce"},
)
