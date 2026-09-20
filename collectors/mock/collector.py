"""Mock collector (STEP 5) - the reference collector for the ingestion layer.

Synthetic only. It performs no network egress, no scraping and no auth of any
kind: records come from `data/synthetic/*.json` when files are present, and are
otherwise generated locally by `pipeline/generate.py`. The disabled real
collectors under `collectors/torbot|ahmia|rss` stay off (see docs/security.md).

It owns collection only. Everything after that - envelopes, provenance,
validation, retries, dead-lettering - belongs to `ingestion.Gateway`, which this
calls once per cycle.
"""
import glob
import json
import logging
import os
import time
from datetime import datetime, timezone

from ingestion import Gateway

logging.basicConfig(level=os.environ.get("LOG_LEVEL", "INFO"),
                    format="%(asctime)s [%(levelname)s] %(message)s")
log = logging.getLogger("collector.mock")

SYNTHETIC_DIR = os.environ.get("SYNTHETIC_DIR", "/data/synthetic")
INTERVAL = int(os.environ.get("MOCK_INTERVAL_SECONDS", "300"))
BATCH_COUNT = int(os.environ.get("MOCK_BATCH_COUNT", "40"))
COLLECTOR_NAME = "mock"
COLLECTOR_VERSION = "1.0"


def read_files():
    """Records from data/synthetic/*.json, if an operator dropped any there."""
    records = []
    for path in sorted(glob.glob(os.path.join(SYNTHETIC_DIR, "*.json"))):
        try:
            with open(path, encoding="utf-8") as fh:
                data = json.load(fh)
            items = data if isinstance(data, list) else [data]
            records.extend(items)
            log.info("read %d record(s) from %s", len(items), os.path.basename(path))
        except (OSError, json.JSONDecodeError) as e:
            # a bad file must not stop the cycle; the rest still gets collected
            log.error("skipping %s: %s", path, e)
    return records


def generate_records(count):
    from generate import generate
    return generate(count=count)


def collect():
    records = read_files()
    origin = f"file://{SYNTHETIC_DIR}"
    if not records:
        records = generate_records(BATCH_COUNT)
        origin = "lab://generator"
        log.info("no files in %s - generated %d synthetic record(s)",
                 SYNTHETIC_DIR, len(records))
    return records, origin


def run_cycle(gw):
    started = datetime.now(timezone.utc)
    gw.flush_spool()          # anything stranded by an earlier MinIO outage

    records, origin = collect()

    # Each synthetic record names the feed it pretends to come from, so group by
    # it: provenance then points at the real origin instead of a generic label.
    by_source = {}
    for rec in records:
        by_source.setdefault(rec.get("source") or "lab-mock", []).append(rec)

    totals = {"accepted": 0, "rejected": 0, "batches": 0}
    for source, items in sorted(by_source.items()):
        report = gw.emit(items, collector=COLLECTOR_NAME, source=source,
                         data_type="IOC", collector_version=COLLECTOR_VERSION,
                         source_ref=origin,
                         collection_timestamp=started.isoformat())
        totals["accepted"] += report["accepted"]
        totals["rejected"] += report["rejected"]
        totals["batches"] += len(report["batches"])
        log.info("%-16s accepted=%d rejected=%d batches=%d",
                 source, report["accepted"], report["rejected"], len(report["batches"]))

    coll = gw._mongo_coll("collector_runs")
    if coll is not None:
        coll.insert_one({
            "collector": COLLECTOR_NAME, "version": COLLECTOR_VERSION,
            "started_at": started.isoformat(),
            "finished_at": datetime.now(timezone.utc).isoformat(),
            "origin": origin, "collected": len(records), **totals,
        })
    log.info("cycle done: collected=%d accepted=%d rejected=%d",
             len(records), totals["accepted"], totals["rejected"])
    return totals


def main():
    gw = Gateway()
    once = os.environ.get("MOCK_RUN_ONCE", "").lower() in ("1", "true", "yes")
    log.info("mock collector starting (interval=%ss, run_once=%s)", INTERVAL, once)
    while True:
        try:
            run_cycle(gw)
        except Exception:                        # noqa: BLE001 - a bad cycle must not kill the loop
            log.exception("collection cycle failed")
        if once:
            return
        time.sleep(INTERVAL)


if __name__ == "__main__":
    main()
