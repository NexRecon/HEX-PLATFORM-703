# Collection Layer

The five dark-web / OSINT sources from the architecture diagram, plus the
synthetic mock source, behind one contract.

```
TorBot ─┐
Ahmia  ─┤
RSS    ─┼─> Collector.fetch() ─> runner ─> ingestion.Gateway ─> MinIO ─> NiFi ─> storage
Paste  ─┤                          │
Telegram┘                          └─> Collector.derive() ─> IOC records
Mock   ─┘
```

## Every source ships disabled

`docs/security.md` requires it, so `enabled` defaults to **false** everywhere
except `mock` (synthetic, no egress). A collector with its switch on but no
sources configured collects nothing and says so — it never falls back to a
built-in target list.

```bash
COLLECTOR_RSS_ENABLED=true
COLLECTOR_RSS_FEEDS=https://example.org/feed.xml,https://another.test/rss
```

| name | data_type | what it retrieves | needs |
|---|---|---|---|
| `mock` | `IOC` | synthetic records, no network | — |
| `rss` | `RSS_ITEM` | forum / blog / leak-listing feeds | feed URLs |
| `ahmia` | `ONION_CONTENT` | dark-web search results (metadata only) | queries |
| `torbot` | `ONION_CONTENT` | .onion pages, passively | seeds + `--profile tor` |
| `paste` | `PASTE_ITEM` | paste / leak listings | source URLs |
| `telegram` | `TELEGRAM_MESSAGE` | posts in channels the bot joined | `TELEGRAM_BOT_TOKEN` |

## Content and indicators are separate records

A collector returns the item as it found it, and `derive()` hands back the
indicators found inside it as their own records. Both go through the gateway, so
the page keeps its full text under `raw_data` while each IOC gets its own
deterministic `event_id` and flows into `ti-observables` like any other.

Indicators are extracted with `framework/extract.py`, which refangs `hxxp://`
and `example[.]com` first, and skips a domain that is already inside a URL it
reported.

## Guards that are code, not convention

`framework/safety.py` applies to every collector:

- **Egress allowlist** — a request may only reach a host the operator listed,
  and never one resolving to a private or loopback address. A poisoned feed
  entry cannot turn a collector into a probe of the lab's own services.
- **Redaction before storage** — private keys, JWTs, AWS/GitHub/Slack tokens,
  card numbers and `user:password` lines are masked before a record is handed
  on. Paste and Telegram are why this exists: the rules forbid keeping real
  credentials even when the page was public. The original is not kept anywhere.
- **Rate limiting** — a minimum gap between requests per collector, so
  collection stays passive rather than becoming a crawl.
- **Size cap** — responses are truncated at 2 MB.

`torbot` adds its own limits: it fetches only the configured seeds, follows
links at most one level and never off the seed's own onion host, and dials a Tor
proxy that only exists when the `tor` compose profile is started.

## Running

```bash
docker compose up -d collectors                     # mock only, by default
docker compose --profile tor up -d tor collectors   # additionally allow .onion
```

```bash
python -m collectors.framework.runner --list          # what is enabled
python -m collectors.framework.runner --only rss --once
```

Each pass records a document in MongoDB `collector_runs` with counts, origin and
any error, so a source that is failing is visible without reading logs.

## Adding a source

Subclass `Collector`, implement `fetch()`, optionally `derive()`, and add one
line to `framework/registry.py`. Delivery, provenance, retries, dead-lettering
and deduplication come from the ingestion layer — do not re-implement them here.

## Legal note

Enabling any of these means collecting from live third-party services. Respect
their terms of service and local law, keep collection passive, and do not store
personal data. `torbot`, `paste` and `telegram` are the ones that can return
real personal information; the redaction guard reduces that risk but does not
remove the operator's responsibility for what is retrieved.
