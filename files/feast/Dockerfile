FROM python:3.10-slim

RUN pip install --no-cache-dir \
    "feast[redis,postgres]==0.36.0" \
    "dask[dataframe]<2023.5.0" \
    "pandas==1.5.3" \
    pyarrow==14.0.2

WORKDIR /feast

CMD ["feast", "serve", "--host", "0.0.0.0", "--port", "6566"]
