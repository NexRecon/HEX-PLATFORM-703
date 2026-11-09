# Mock Collector (Phase 1)

Safe, **synthetic-only** replacement for TorBot / Ahmia / RSS / Telegram.
It does **no** real scraping, no network egress to external sites, no auth bypass.

Implemented in `collector.py` as `MockCollector`, one of the sources registered
in the [collection framework](../README.md). Its `fetch()` reads
`data/synthetic/*.json` if an operator dropped files there, and otherwise
generates records locally with `pipeline/generate.py`.

Everything else is shared: the runner schedules it, groups records by the feed
each one names in its `source` field so provenance points at the simulated
origin, hands them to `ingestion.Gateway.emit()` and records the run in MongoDB
`collector_runs`. Envelopes, validation, retries and dead-lettering belong to
the ingestion layer — see [ingestion/README.md](../../ingestion/README.md).

## Configuration

| Variable | Default | Meaning |
|---|---|---|
| `COLLECTOR_MOCK_ENABLED` | `true` | the one source on by default — it never leaves the lab |
| `COLLECTOR_MOCK_INTERVAL_SECONDS` | `3600` | seconds between cycles; every cycle adds ~40 new IOCs, which also flow on into MISP and OpenCTI |
| `COLLECTOR_MOCK_BATCH_COUNT` | `40` | records generated when no files are present |
| `SYNTHETIC_DIR` | `/data/synthetic` | where input files are read from |

Scheduling, retries and run recording belong to the shared runner
([collectors/README.md](../README.md)); a single bad JSON file is skipped rather
than stopping the cycle.

## Verified

One cycle generated 46 records (40 plus the generator's intentional duplicates)
across 4 simulated feeds, all accepted. Through NiFi they became **40 new
documents** in `ti-observables` — the 6 duplicates collapsed onto the same
`event_id`, which is the deduplication working on real collector output.

The real collectors (`rss`, `ahmia`, `torbot`, `paste`, `telegram`) are
implemented but must remain OFF in Phase 1 per
[docs/security.md](../../docs/security.md).
