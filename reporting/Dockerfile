FROM python:3.12-slim
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
WORKDIR /app
COPY reporting/requirements.txt /app/requirements.txt
COPY build-wheels /wheels
ARG OFFLINE_BUILD=0
RUN if [ "$OFFLINE_BUILD" = "1" ]; then pip install --no-index --find-links=/wheels --no-cache-dir -r requirements.txt; else pip install --no-cache-dir -r requirements.txt; fi
COPY shared/platform_common /app/platform_common
COPY collectors/leakradar /app/leakradar
COPY reporting/server.py reporting/reports.py /app/
COPY reporting/verify_live.py /app/verify_live.py
# Runs here and not in the pipeline container because this is where the
# evidence key is mounted; it also needs LEAKRADAR_TOKEN, which this service
# already has for the single-event re-read in server.py.
COPY reporting/bulk_reread.py /app/bulk_reread.py
COPY geography /app/geography
COPY opencti-custom/countries.json /app/geography/countries.json
COPY reporting/templates /app/templates
COPY reporting/static /app/static
COPY reporting/fonts /app/fonts
RUN useradd --create-home --uid 10002 reporter && mkdir -p /var/lib/reporting && chown reporter:reporter /var/lib/reporting
USER reporter
HEALTHCHECK --interval=30s --timeout=8s --start-period=20s --retries=3 CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8090/health',timeout=5)"
CMD ["gunicorn", "--bind", "0.0.0.0:8090", "--workers", "1", "--threads", "4", "--timeout", "180", "server:create_app()"]
