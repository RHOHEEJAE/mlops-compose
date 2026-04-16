# ─────────────────────────────────────────────────────────────────────────────
# S3: 프로젝트 파일 배포 버킷
#
# EC2 user_data 스크립트에서 "aws s3 cp" 로 파일을 내려받아 서비스를 구성합니다.
# 버킷명은 globally unique 해야 하므로 random suffix 를 붙입니다.
# ─────────────────────────────────────────────────────────────────────────────

resource "random_id" "bucket_suffix" {
  byte_length = 4
}

resource "aws_s3_bucket" "mlops_assets" {
  bucket = "mlops-compose-assets-${random_id.bucket_suffix.hex}"
  tags   = merge(local.common_tags, { Name = "mlops-assets" })
}

resource "aws_s3_bucket_public_access_block" "mlops_assets" {
  bucket                  = aws_s3_bucket.mlops_assets.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ─────────────────────────────────────────────────────────────────────────────
# ① Airflow
# ─────────────────────────────────────────────────────────────────────────────

resource "aws_s3_object" "airflow_dockerfile" {
  bucket = aws_s3_bucket.mlops_assets.id
  key    = "airflow/Dockerfile"
  source = "${path.module}/../files/airflow/Dockerfile"
  etag   = filemd5("${path.module}/../files/airflow/Dockerfile")
}

resource "aws_s3_object" "airflow_dag_commerce" {
  bucket = aws_s3_bucket.mlops_assets.id
  key    = "airflow/dags/commerce_pipeline.py"
  source = "${path.module}/../files/airflow/dags/commerce_pipeline.py"
  etag   = filemd5("${path.module}/../files/airflow/dags/commerce_pipeline.py")
}

resource "aws_s3_object" "airflow_dag_retrain" {
  bucket = aws_s3_bucket.mlops_assets.id
  key    = "airflow/dags/retrain_pipeline.py"
  source = "${path.module}/../files/airflow/dags/retrain_pipeline.py"
  etag   = filemd5("${path.module}/../files/airflow/dags/retrain_pipeline.py")
}

# ─────────────────────────────────────────────────────────────────────────────
# ④ Feast
# ─────────────────────────────────────────────────────────────────────────────

resource "aws_s3_object" "feast_dockerfile" {
  bucket = aws_s3_bucket.mlops_assets.id
  key    = "feast/Dockerfile"
  source = "${path.module}/../files/feast/Dockerfile"
  etag   = filemd5("${path.module}/../files/feast/Dockerfile")
}

resource "aws_s3_object" "feast_commerce_features" {
  bucket = aws_s3_bucket.mlops_assets.id
  key    = "feast/commerce_features.py"
  source = "${path.module}/../files/feast/commerce_features.py"
  etag   = filemd5("${path.module}/../files/feast/commerce_features.py")
}

# ─────────────────────────────────────────────────────────────────────────────
# ⑤ FastAPI Serving
# ─────────────────────────────────────────────────────────────────────────────

resource "aws_s3_object" "serving_dockerfile" {
  bucket = aws_s3_bucket.mlops_assets.id
  key    = "serving/Dockerfile"
  source = "${path.module}/../files/serving/Dockerfile"
  etag   = filemd5("${path.module}/../files/serving/Dockerfile")
}

resource "aws_s3_object" "serving_main" {
  bucket = aws_s3_bucket.mlops_assets.id
  key    = "serving/main.py"
  source = "${path.module}/../files/serving/main.py"
  etag   = filemd5("${path.module}/../files/serving/main.py")
}

# ─────────────────────────────────────────────────────────────────────────────
# ② DB init script
# ─────────────────────────────────────────────────────────────────────────────

resource "aws_s3_object" "init_db_sh" {
  bucket = aws_s3_bucket.mlops_assets.id
  key    = "scripts/init-db.sh"
  source = "${path.module}/../files/scripts/init-db.sh"
  etag   = filemd5("${path.module}/../files/scripts/init-db.sh")
}

