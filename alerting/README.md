# Alerting

`alerter` watches what the pipeline has stored and writes alerts to the
`ti-alerts` index. You read them on the Kibana dashboard
**TI Lab · Alerts**:
http://127.0.0.1:5601/app/dashboards#/view/ti-alerts-dashboard

New alerts can also be sent to a Telegram chat (below). Email, webhooks and
Slack are not built.

## Telegram delivery

`alerting/notify.py` sends each alert the pass has just created, at or above
`ALERT_TELEGRAM_MIN_SEVERITY` (default `high`), to `ALERT_TELEGRAM_CHAT_ID` with the
Bot API's `sendMessage`. Every alert goes out once: a re-read that finds an alert
already stored sends nothing. At most `ALERT_TELEGRAM_MAX_PER_PASS` messages go out
per pass (default 10); the rest are counted in one closing line. If Telegram cannot
be reached, the alert is still stored and the pass summary records the error under
`errors.telegram`; that alert is not sent again later.

The alerter has no route out of its own. It reaches `api.telegram.org` only through
the egress proxy, so the proxy has to run:

1. Create a bot with @BotFather, and put its token in `.env` as `TELEGRAM_BOT_TOKEN`
   yourself (it is a secret; the collector uses the same bot).
2. Add the bot to the team's group or channel, and put the chat's id in
   `ALERT_TELEGRAM_CHAT_ID` (a group's id is negative).
3. Set `ALERT_TELEGRAM_ENABLED=true`, then
   `docker compose --profile egress up -d egress` and `docker compose up -d alerter`.

The alerter's log shows `telegram=on` at start.

## Rules

| rule | fires when | severity | reads |
|---|---|---|---|
| `watchlist` | the IOC's threat context names a watched threat | high | MongoDB `ingest_events` |
| `critical-ioc` | severity `critical` and confidence >= `ALERT_CRITICAL_MIN_CONFIDENCE` | critical | MongoDB `ingest_events` |
| `known-indicator` | the IOC equals an indicator in the reference intel set | high | `ingest_events` + ES `ti-indicators` |
| `collector-failure` | a collector pass failed (medium) or partly failed (low) | medium / low | MongoDB `collector_runs` |
| `dead-letter` | the pipeline refused to store something; high when Elasticsearch rejected a document MongoDB kept | medium / high | MinIO `raw-data/dead-letter/` |

IOC rules only see IOCs that passed the NiFi lab-safety gate, because
`ingest_events` receives nothing else. Values the gate refuses reach the
`dead-letter` rule instead.

### Watchlist syntax

`ALERT_WATCHLIST` is a comma-separated list of threats. `+` joins names that
must all appear on the same IOC:

```
LAB-APT-01+LAB-MALWARE-Xeno       the actor using that malware (default)
LAB-APT-01,LAB-MALWARE-Xeno       either one
```

The default is the threat modelled in OpenCTI (`scripts/opencti_seed.ps1`). It
is a pair because the mock collector attributes every IOC to one of four actors.
Watching either name alone matches about 40% of mock IOCs, around 16 alerts an
hour. The pair matches about 5%, around 2 an hour.

### Why "known" means the reference set, not MISP

MISP only runs on demand, and an alert rule should not depend on a heavy
profile being up. The reference set (`ti-indicators`, loaded by
`scripts/seed_data.ps1`) lives in the core Elasticsearch. Matching against MISP
as well is a later step.

## Raised once

Every alert has a deterministic id: rule plus what triggered it (the IOC's
`event_id`, the run's `_id`, the dead letter's event). It is written with
`op_type=create`. So a pass repeated after an outage, or NiFi re-reading
`raw/` after a redeploy, finds the alert already there and leaves it alone,
including its `status`. IOC rules fire on the first time the platform stores an
IOC; a later sighting from another source does not raise it again.

Each source has its own watermark in MongoDB `alerter_state`, and a source that
fails (MinIO down, say) does not hold back the others. On its very first pass
the alerter looks back only `ALERT_BACKFILL_HOURS`, so switching it on does not
raise an alert for the whole history. `alerter_state.raised` counts what each
rule has raised; `last_pass` shows the latest pass and any per-source error.

## Running

It runs in `core` as the `alerter` service, on the internal `backend` network
only.

```powershell
docker logs osint-lab-alerter-1       # every new alert is logged as a WARNING line
```

| Variable | Default | Meaning |
|---|---|---|
| `ALERT_WATCHLIST` | `LAB-APT-01+LAB-MALWARE-Xeno` | watched threats, syntax above |
| `ALERT_CRITICAL_MIN_CONFIDENCE` | `90` | confidence floor for `critical-ioc` (about 1.6 alerts an hour from the mock) |
| `ALERT_INTERVAL_SECONDS` | `60` | seconds between passes |
| `ALERT_BACKFILL_HOURS` | `1` | how far back the very first pass goes |

## Verified on 2026-09-21

- **First pass:** it looked back one hour and raised 10 alerts: 3 watchlist,
  3 critical-ioc and 4 dead-letter. The dead letters were three `.onion`
  addresses the gate refused and one document Elasticsearch rejected.
- **End-to-end:** `tests/e2e/test_alerts.py` pushes one IOC per rule through
  the real pipeline, plus one that must raise nothing, and a collector pass with
  every source down. Each rule fired. The quiet IOC raised nothing, and a
  second pass rewrote none of the alerts.

## Not in Phase 1

- **Delivery:** email, webhooks and Slack. (Telegram is built; see above.)
- **Workflow:** acknowledging or closing an alert. Every alert is `open`.
