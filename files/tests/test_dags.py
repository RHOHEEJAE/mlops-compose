"""
DAG 검증 테스트
===============
GitLab CI test 스테이지에서 실행됩니다.

검사 항목:
  1. Python 문법 오류
  2. 필수 DAG 속성 존재 (dag_id, default_args, schedule_interval)
  3. 핵심 DAG 파일 존재 확인
  4. MLflow git 태깅 코드 포함 여부
  5. 태스크 의존 관계 선언 여부
"""

import ast
import os
import pytest

DAG_DIR = os.path.join(os.path.dirname(__file__), "../airflow/dags")
REQUIRED_DAGS = ["commerce_pipeline.py", "retrain_pipeline.py"]


def _dag_files():
    return [
        os.path.join(DAG_DIR, f)
        for f in os.listdir(DAG_DIR)
        if f.endswith(".py") and not f.startswith("_")
    ]


# ─────────────────────────────────────────
# 1. 핵심 DAG 파일 존재 확인
# ─────────────────────────────────────────
def test_required_dag_files_exist():
    existing = os.listdir(DAG_DIR)
    for dag in REQUIRED_DAGS:
        assert dag in existing, f"필수 DAG 파일 없음: {dag}"


# ─────────────────────────────────────────
# 2. Python 문법 검사
# ─────────────────────────────────────────
@pytest.mark.parametrize("dag_file", _dag_files())
def test_dag_syntax(dag_file):
    with open(dag_file, "r", encoding="utf-8") as f:
        source = f.read()
    try:
        ast.parse(source)
    except SyntaxError as e:
        pytest.fail(f"문법 오류 [{os.path.basename(dag_file)}]: {e}")


# ─────────────────────────────────────────
# 3. 필수 DAG 속성 존재 확인
# ─────────────────────────────────────────
@pytest.mark.parametrize("dag_file", _dag_files())
def test_dag_has_required_attributes(dag_file):
    with open(dag_file, "r", encoding="utf-8") as f:
        source = f.read()

    name = os.path.basename(dag_file)
    assert "dag_id" in source,          f"{name}: dag_id 정의 없음"
    assert "default_args" in source,    f"{name}: default_args 없음"
    assert "schedule_interval" in source, f"{name}: schedule_interval 없음"


# ─────────────────────────────────────────
# 4. MLflow git 태깅 코드 포함 여부
# ─────────────────────────────────────────
@pytest.mark.parametrize("dag_file", _dag_files())
def test_dag_mlflow_git_tagging(dag_file):
    """MLflow run에 CI_COMMIT_SHA 태깅 코드가 있어야 합니다."""
    with open(dag_file, "r", encoding="utf-8") as f:
        source = f.read()

    # mlflow를 사용하는 DAG만 검사
    if "mlflow.start_run" not in source:
        pytest.skip("mlflow.start_run 없음 - 검사 대상 아님")

    assert "CI_COMMIT_SHA" in source, (
        f"{os.path.basename(dag_file)}: MLflow run에 CI_COMMIT_SHA 태깅 없음. "
        "mlflow.set_tags({'git_commit': os.environ.get('CI_COMMIT_SHA', 'local'), ...}) 추가 필요"
    )


# ─────────────────────────────────────────
# 5. 태스크 의존 관계 선언 여부
# ─────────────────────────────────────────
@pytest.mark.parametrize("dag_file", _dag_files())
def test_dag_has_task_dependencies(dag_file):
    """>> 연산자로 태스크 의존 관계가 선언되어 있어야 합니다."""
    with open(dag_file, "r", encoding="utf-8") as f:
        source = f.read()
    assert ">>" in source, (
        f"{os.path.basename(dag_file)}: >> 태스크 의존 관계 없음"
    )


# ─────────────────────────────────────────
# 6. retrain_pipeline 전용: 최소 데이터 임계값 정의 확인
# ─────────────────────────────────────────
def test_retrain_pipeline_min_data_threshold():
    retrain_path = os.path.join(DAG_DIR, "retrain_pipeline.py")
    with open(retrain_path, "r", encoding="utf-8") as f:
        source = f.read()
    assert "MIN_NEW_DATA" in source, (
        "retrain_pipeline.py: MIN_NEW_DATA 임계값 정의 없음"
    )


# ─────────────────────────────────────────
# 7. commerce_pipeline 전용: 두 모델 등록 태스크 존재 확인
# ─────────────────────────────────────────
def test_commerce_pipeline_both_models_registered():
    commerce_path = os.path.join(DAG_DIR, "commerce_pipeline.py")
    with open(commerce_path, "r", encoding="utf-8") as f:
        source = f.read()
    assert "customer-category-classifier" in source, \
        "commerce_pipeline.py: customer-category-classifier 모델 등록 없음"
    assert "customer-similarity-model" in source, \
        "commerce_pipeline.py: customer-similarity-model 모델 등록 없음"
