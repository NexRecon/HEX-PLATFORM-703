# Mock collector image. Build from project root:
#   docker build -t osint-mock-collector -f collectors/mock/Dockerfile .
# Compose builds it automatically when the image is missing.
FROM python:3.12-slim
WORKDIR /app
COPY pipeline/requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r requirements.txt
COPY ingestion/ /app/ingestion/
COPY collectors/mock/collector.py /app/collector.py
COPY pipeline/generate.py /app/generate.py
ENV PYTHONUNBUFFERED=1
CMD ["python", "collector.py"]
