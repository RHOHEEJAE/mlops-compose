"""
MLflow 3 GenAI 트레이싱 데모
===========================
외부 LLM API 키 없이 `@mlflow.trace`로 CHAIN / CHAT_MODEL 스팬을 남깁니다.
MLflow UI → Experiments → `llm-trace-demo` → **Traces**(GenAI) 탭에서 그래프를 확인하세요.

실제 OpenAI 등과 연동하려면 `mlflow.openai.autolog()` 및 API 키가 필요합니다(별도 설정).
"""

import os

from airflow import DAG
from airflow.operators.python import PythonOperator
from datetime import datetime, timedelta

import mlflow
from mlflow.entities.span import SpanType

default_args = {
    "owner": "mlops",
    "retries": 0,
    "retry_delay": timedelta(minutes=1),
}

MLFLOW_TRACKING_URI = "http://mlflow:5000"


def run_synthetic_llm_trace():
    """합성 RAG 스타일 스팬: CHAIN → CHAT_MODEL (네트워크 호출 없음)."""
    mlflow.set_tracking_uri(MLFLOW_TRACKING_URI)
    mlflow.set_experiment("llm-trace-demo")

    @mlflow.trace(name="demo_chat_model", span_type=SpanType.CHAT_MODEL)
    def _mock_llm(messages: list) -> str:
        last = messages[-1]["content"] if messages else ""
        return f"[합성 응답] 입력 길이 {len(last)}자 — MLflow 3 트레이스 데모"

    @mlflow.trace(name="demo_rag_chain", span_type=SpanType.CHAIN)
    def _mock_chain(user_query: str) -> str:
        msgs = [{"role": "user", "content": user_query}]
        return _mock_llm(msgs)

    with mlflow.start_run(run_name="synthetic_llm_trace"):
        mlflow.set_tags(
            {
                "git_commit": os.environ.get("CI_COMMIT_SHA", "local"),
                "git_branch": os.environ.get("CI_COMMIT_BRANCH", "local"),
                "gitlab_pipeline_id": os.environ.get("CI_PIPELINE_ID", ""),
                "pipeline": "llm_trace_demo",
            }
        )
        mlflow.log_param("trace_kind", "synthetic_genai")
        out = _mock_chain("MLflow 3에서 GenAI Traces를 확인합니다.")
        mlflow.log_metric("response_length", len(out))


with DAG(
    dag_id="llm_trace_demo",
    default_args=default_args,
    start_date=datetime(2024, 1, 1),
    schedule_interval=None,
    catchup=False,
    tags=["mlflow", "genai", "tracing", "demo"],
    description="MLflow 3 합성 LLM 트레이스 기록 (API 키 불필요)",
) as dag:
    t_prepare = PythonOperator(
        task_id="ensure_mlflow_ready",
        python_callable=lambda: None,
    )
    t_trace = PythonOperator(
        task_id="log_synthetic_llm_trace",
        python_callable=run_synthetic_llm_trace,
    )
    t_prepare >> t_trace
