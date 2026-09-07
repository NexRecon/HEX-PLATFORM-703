"""Seed + reference pipeline (LAB).

End-to-end flow that mirrors the target NiFi pipeline:
  generate -> MinIO(raw-data) -> [read back] -> parse/normalize/validate/IOC
  -> deduplicate -> enrich -> Elasticsearch(ti-indicators) + MongoDB + MinIO(normalized-data)

Runs INSIDE the docker `backend` network so it can reach storage services.
Safe to re-run: dedup + _id=dedup_hash make it idempotent.
"""
import io
import os
import sys
import glob
import json
import time
from datetime import datetime, timezone

from elasticsearch import Elasticsearch
from elasticsearch.helpers import bulk
from pymongo import MongoClient
from minio import Minio

import generate
import process

# ---------------- config ----------------
ES_HOST = os.environ.get("ES_HOST", "http://elasticsearch:9200")
ELASTIC_PASSWORD = os.environ["ELASTIC_PASSWORD"]
MONGO_USER = os.environ["MONGO_INITDB_ROOT_USERNAME"]
MONGO_PASS = os.environ["MONGO_INITDB_ROOT_PASSWORD"]
MONGO_DB = os.environ.get("MONGO_DB", "osint")
MINIO_ENDPOINT = os.environ.get("MINIO_ENDPOINT", "minio:9000")
MINIO_USER = os.environ["MINIO_ROOT_USER"]
MINIO_PASS = os.environ["MINIO_ROOT_PASSWORD"]
SEED_COUNT = int(os.environ.get("SEED_COUNT", "120"))
TEMPLATE_DIR = os.environ.get("TEMPLATE_DIR", "/templates")


def log(msg):
    print(f"[{datetime.now(timezone.utc).strftime('%H:%M:%S')}] {msg}", flush=True)


def wait_for(name, fn, tries=40, delay=3):
    for i in range(1, tries + 1):
        try:
            return fn()
        except Exception as e:  # noqa
            if i == tries:
                log(f"FATAL: {name} not reachable: {e}")
                raise
            log(f"waiting for {name} ({i}/{tries}) ...")
            time.sleep(delay)


def connect():
    es = Elasticsearch(ES_HOST, basic_auth=("elastic", ELASTIC_PASSWORD), request_timeout=30)
    wait_for("elasticsearch", lambda: es.info())
    mongo = MongoClient(f"mongodb://{MONGO_USER}:{MONGO_PASS}@mongodb:27017/?authSource=admin",
                        serverSelectionTimeoutMS=5000)
    wait_for("mongodb", lambda: mongo.admin.command("ping"))
    mc = Minio(MINIO_ENDPOINT, access_key=MINIO_USER, secret_key=MINIO_PASS, secure=False)
    wait_for("minio", lambda: mc.list_buckets())
    return es, mongo, mc


def apply_templates(es):
    files = sorted(glob.glob(os.path.join(TEMPLATE_DIR, "*.json")))
    for f in files:
        name = os.path.splitext(os.path.basename(f))[0]
        body = json.load(open(f))
        es.indices.put_index_template(
            name=name,
            index_patterns=body["index_patterns"],
            template=body["template"],
            meta=body.get("_meta"),
        )
        idx = name  # concrete index == template base name
        if not es.indices.exists(index=idx):
            es.indices.create(index=idx)
        log(f"template+index ready: {name}")


def upload_raw(mc, records):
    ts = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    key = f"lab/batch-{ts}.json"
    data = json.dumps(records).encode()
    mc.put_object("raw-data", key, io.BytesIO(data), length=len(data),
                  content_type="application/json")
    log(f"raw uploaded -> minio://raw-data/{key} ({len(records)} records, {len(data)} bytes)")
    return key


def read_raw(mc, key):
    obj = mc.get_object("raw-data", key)
    try:
        return json.loads(obj.read())
    finally:
        obj.close()
        obj.release_conn()


def run():
    log("=== OSINT lab seeder starting ===")
    es, mongo, mc = connect()
    db = mongo[MONGO_DB]

    apply_templates(es)

    # 1) generate (collection)
    raw = generate.generate(count=SEED_COUNT)
    log(f"generated {len(raw)} raw records (with duplicates)")

    # 2) collector output -> MinIO raw-data ; 3) read back (round-trip)
    key = upload_raw(mc, raw)
    raw = read_raw(mc, key)

    # 4) transform + dedup + enrich
    seen = set()
    docs, ledger_ops, invalid, dup = [], [], 0, 0
    for rec in raw:
        doc, dh, valid = process.process(rec)
        if not valid:
            invalid += 1
            continue
        if dh in seen or db.dedup_ledger.find_one({"_id": dh}):
            dup += 1
            continue
        seen.add(dh)
        docs.append(doc)
        ledger_ops.append(dh)

    # 5) load -> Elasticsearch (ti-indicators)
    actions = [{"_index": "ti-indicators", "_id": d["dedup_hash"], "_source": d} for d in docs]
    indexed = 0
    if actions:
        indexed, _ = bulk(es, actions, refresh=True)

    # 6) load -> MongoDB (indicators + dedup ledger)
    now = datetime.now(timezone.utc).isoformat()
    for d in docs:
        db.indicators.update_one({"_id": d["dedup_hash"]}, {"$set": d}, upsert=True)
    if ledger_ops:
        for dh in ledger_ops:
            db.dedup_ledger.update_one({"_id": dh}, {"$setOnInsert": {"first_ingested": now}}, upsert=True)

    # 7) load normalized batch -> MinIO normalized-data
    ndata = json.dumps(docs).encode()
    nkey = f"lab/normalized-{datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')}.json"
    mc.put_object("normalized-data", nkey, io.BytesIO(ndata), length=len(ndata),
                  content_type="application/json")

    es_count = es.count(index="ti-indicators")["count"]
    mongo_count = db.indicators.count_documents({})

    log("================ SUMMARY ================")
    log(f" raw records (incl dups)   : {len(raw)}")
    log(f" invalid (non-lab) dropped : {invalid}")
    log(f" duplicates removed        : {dup}")
    log(f" unique indexed this run   : {indexed}")
    log(f" ES ti-indicators total    : {es_count}")
    log(f" Mongo indicators total    : {mongo_count}")
    log(f" MinIO normalized object   : normalized-data/{nkey}")
    log("========================================")
    log("DONE")


if __name__ == "__main__":
    try:
        run()
    except Exception as e:  # noqa
        log(f"ERROR: {e}")
        sys.exit(1)
