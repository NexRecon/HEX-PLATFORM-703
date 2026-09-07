# Seeder / reference-pipeline image.
# Build from project root:  docker build -t osint-seeder -f pipeline/Dockerfile .
FROM python:3.12-slim
WORKDIR /app
COPY pipeline/requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r requirements.txt
COPY pipeline/ /app/
COPY elasticsearch/templates/ /templates/
ENTRYPOINT ["python", "seed.py"]
