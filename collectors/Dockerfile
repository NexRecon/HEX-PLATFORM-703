# Collection layer image - the framework and every connector.
# Build from project root:
#   docker build -t osint-collectors -f collectors/Dockerfile .
# Compose builds it automatically when the image is missing.
FROM python:3.12-slim
WORKDIR /app
COPY collectors/requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r requirements.txt \
    && useradd --create-home --uid 10001 collector \
    && mkdir -p /var/spool/ingest && chown collector /var/spool/ingest
COPY ingestion/ /app/ingestion/
COPY collectors/ /app/collectors/
COPY pipeline/generate.py /app/generate.py
ENV PYTHONUNBUFFERED=1 PYTHONPATH=/app
USER collector
CMD ["python", "-m", "collectors.framework.runner"]
