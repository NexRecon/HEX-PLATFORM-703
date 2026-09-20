# Data Collection / Ingestion Layer

Receives what the collectors produce and delivers it into the platform pipeline.
**The collectors themselves are not modified** — they call `Gateway.emit()` with
their own output and everything else is handled here.

```
collector  ->  Gateway.emit()  ->  MinIO raw-data  ->  NiFi  ->  ES / Mongo / MinIO
                     |
                     +-- invalid records -> dead-letter/  -> replay
                     +-- MinIO down      -> local spool    -> flush-spool
```

## Why MinIO and not a message broker

The handoff is object storage, not Kafka/Redis/HTTP, because:

- `mock-collector` already has MinIO credentials and reaches the bucket, and
  `pipeline/seed.py` already writes batches there — the contract exists.
- A batch that lands is durable immediately, so **replay is free**: the raw
  object is still there after any downstream failure.
- NiFi ingests it with `ListS3` + `FetchS3Object`, which track their own state
  and give retry/backpressure without another moving part.
- RabbitMQ exists in this lab but belongs to OpenCTI; borrowing it would couple
  ingestion to the TI profile's lifecycle.

No ingestion port is opened, so there is no new listener to authenticate or
expose (credentials come from the environment, never from code).

## Event envelope

Raw collector output is stored verbatim under `raw_data` — normalization happens
later in NiFi, so the original is always recoverable.

```json
{
  "schema_version": "1.0",
  "event_id": "<uuid5 of dedup_key>",
  "dedup_key": "IOC|url|http://lab-c2.example/Gate.PHP",
  "source": "lab-rss-mock",
  "collector": "mock",
  "collection_timestamp": "...",
  "ingestion_timestamp": "...",
  "data_type": "IOC",
  "raw_data": { "...exactly what the collector produced..." },
  "metadata": {},
  "provenance": {
    "collector", "collector_version", "source", "source_ref",
    "batch_id", "raw_object", "transformations": []
  }
}
```

`data_type` is limited to what the platform has collectors for: `IOC`,
`WEB_CONTENT`, `ONION_CONTENT`, `RSS_ITEM`.

## Deduplication

`event_id` is a UUIDv5 over a per-type key, never over the whole document, so
re-ingesting the same item produces the same id and Elasticsearch upserts
instead of duplicating:

| data_type | key |
|---|---|
| `IOC` | `ioc_type` + canonical value (same rules as `pipeline/process.py:normalize`) |
| `WEB_CONTENT`, `ONION_CONTENT` | canonical URL + sha256(body) |
| `RSS_ITEM` | source + guid/link |
| otherwise | source + item id, else sha256 of the canonical JSON |

## Layout in MinIO

```
raw-data/raw/<collector>/<YYYY>/<MM>/<DD>/<batch_id>.json
raw-data/dead-letter/<collector>/<YYYY>/<MM>/<DD>/<batch_id>.json
```

## Failure handling

- **Retries** — every write retries 5 times with exponential backoff (0.5s → 8s).
- **Spool** — if MinIO stays unreachable the batch is written to
  `INGEST_SPOOL_DIR`, so the collector's work is never lost. `flush-spool`
  re-sends it.
- **Dead letter** — records failing structural validation are written with their
  reason and stage; they never enter the pipeline and are never discarded.
- **Registry** — `ingest_batches` in MongoDB records every batch. Mongo being
  down degrades the registry only, never delivery.

## CLI

```bash
python -m ingestion.cli emit --file batch.json --collector mock --source lab-rss-mock --type IOC
python -m ingestion.cli replay --key dead-letter/mock/2026/09/20/<batch>.json [--remove]
python -m ingestion.cli flush-spool
python -m ingestion.cli status
```

Environment: `MINIO_ENDPOINT`, `MINIO_ROOT_USER`, `MINIO_ROOT_PASSWORD`,
`MONGO_URI`, `MONGO_DB`, `INGEST_SPOOL_DIR`.
