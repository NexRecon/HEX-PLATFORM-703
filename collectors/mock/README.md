# Mock Collector (Phase 1)

Safe, **synthetic-only** replacement for TorBot / Ahmia / RSS / Telegram.
It does **no** real scraping, no network egress to external sites, no auth bypass.

Implemented in `collector.py` (STEP 5). Each cycle it:

1. flushes anything the ingestion gateway spooled during a MinIO outage,
2. reads `data/synthetic/*.json` if an operator dropped files there, otherwise
   generates records locally with `pipeline/generate.py`,
3. groups records by the feed each one names in its `source` field, so
   provenance points at the simulated origin rather than a generic label,
4. hands each group to `ingestion.Gateway.emit()`,
5. records the run in MongoDB `collector_runs`.

The collector owns collection only. Envelopes, provenance, validation, retries
and dead-lettering belong to the ingestion layer — see
[ingestion/README.md](../../ingestion/README.md).

## Configuration

| Variable | Default | Meaning |
|---|---|---|
| `MOCK_INTERVAL_SECONDS` | `300` | seconds between cycles |
| `MOCK_BATCH_COUNT` | `40` | records generated when no files are present |
| `MOCK_RUN_ONCE` | unset | run a single cycle and exit (useful for testing) |
| `SYNTHETIC_DIR` | `/data/synthetic` | where input files are read from |

A cycle that throws is logged and the loop continues; a single bad JSON file is
skipped rather than stopping the cycle.

## Verified

One cycle generated 46 records (40 plus the generator's intentional duplicates)
across 4 simulated feeds, all accepted. Through NiFi they became **40 new
documents** in `ti-observables` — the 6 duplicates collapsed onto the same
`event_id`, which is the deduplication working on real collector output.

The disabled real collectors under `collectors/torbot|ahmia|rss` are placeholders
and must remain OFF in Phase 1 per [docs/security.md](../../docs/security.md).
