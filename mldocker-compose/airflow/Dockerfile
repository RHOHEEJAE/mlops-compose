FROM apache/airflow:2.8.1-python3.10

USER airflow

RUN pip install --no-cache-dir \
    "email-validator>=2.0.0" \
    "pandas>=1.4.3,<2" \
    scikit-learn==1.3.2 \
    mlflow==3.11.1 \
    feast[redis,postgres]==0.36.0 \
    numpy==1.24.4 \
    boto3==1.34.14 \
    pyarrow==14.0.2
