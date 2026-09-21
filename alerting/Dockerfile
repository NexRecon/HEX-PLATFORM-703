# Alerter - rules over what the pipeline stored, written to ti-alerts.
# Build from project root:
#   docker build -t osint-alerter -f alerting/Dockerfile .
# Compose builds it automatically when the image is missing.
FROM python:3.12-slim
WORKDIR /app
COPY alerting/requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r requirements.txt \
    && useradd --create-home --uid 10003 alerter
COPY alerting/__init__.py alerting/alerter.py /app/alerting/
ENV PYTHONUNBUFFERED=1 PYTHONPATH=/app
USER alerter
CMD ["python", "-m", "alerting.alerter"]
