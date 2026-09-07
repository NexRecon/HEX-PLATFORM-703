# Mock Collector (Phase 1)

Safe, **synthetic-only** replacement for TorBot / Ahmia / RSS / Telegram.
It does **no** real scraping, no network egress to external sites, no auth bypass.

- **STEP 5** adds the actual logic: read `data/synthetic/*.json`, push raw batches
  to MinIO `raw-data`, and register runs in MongoDB.
- Until then the container idles (`tail -f /dev/null`) so `core` stays lightweight.

The disabled real collectors under `collectors/torbot|ahmia|rss` are placeholders
and must remain OFF in Phase 1 per `docs/security.md`.
