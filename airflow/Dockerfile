FROM apache/airflow:2.8.1

USER airflow

RUN pip install --no-cache-dir \
    "pandas>=1.4.3,<2" \
    scikit-learn==1.3.2 \
    mlflow==2.10.2 \
    feast[redis,postgres]==0.36.0 \
    numpy==1.24.4 \
    boto3==1.34.14 \
    pyarrow==14.0.2
