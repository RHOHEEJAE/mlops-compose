FROM python:3.11-slim

WORKDIR /app

RUN pip install --no-cache-dir \
    fastapi==0.109.2 \
    uvicorn==0.27.1 \
    scikit-learn==1.3.2 \
    mlflow==3.11.1 \
    numpy==1.24.4 \
    boto3==1.34.14 \
    requests==2.31.0 \
    sqlalchemy==2.0.25 \
    psycopg2-binary==2.9.9

COPY main.py .

CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000"]
