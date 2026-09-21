"""Base contract every collector implements.

A collector's only job is to return raw records from its source. It does not
build envelopes, validate, retry or deduplicate - that is the ingestion layer's
job (see ingestion/README.md), and keeping it out of here is what stops five
connectors from growing five slightly different delivery paths.

Every collector ships disabled. Phase 1 rules in docs/security.md require an
explicit opt-in per source, so `enabled` defaults to False and is read from
`COLLECTOR_<NAME>_ENABLED`.
"""
import logging
import os
from abc import ABC, abstractmethod

log = logging.getLogger("collector")


class CollectorError(Exception):
    """A collector failed in a way the runner should report but survive."""


class Collector(ABC):
    #: short id, used in env vars, provenance and MinIO prefixes
    name = "unnamed"
    #: ingestion data_type this collector produces
    data_type = "IOC"
    #: human description shown by `runner --list`
    description = ""
    #: True when the source needs network egress (blocked unless opted in)
    needs_network = True

    def __init__(self, env=None):
        self.env = env or os.environ
        self.config = self.load_config()

    # ------------------------------------------------------------- config

    def var(self, suffix, default=None):
        return self.env.get(f"COLLECTOR_{self.name.upper()}_{suffix}", default)

    def load_config(self):
        """Override to read extra settings. Called once at construction."""
        return {}

    @property
    def enabled(self):
        return str(self.var("ENABLED", "false")).strip().lower() in ("1", "true", "yes", "on")

    @property
    def interval(self):
        return int(self.var("INTERVAL_SECONDS", "900"))

    # ------------------------------------------------------------- collect

    @abstractmethod
    def fetch(self):
        """Return a list of raw record dicts, exactly as the source gave them.

        Raise CollectorError for an expected failure (source down, bad
        credentials). The runner logs it and moves to the next collector.
        """

    def derive(self, records):
        """Extra record sets derived from what was collected.

        Content collectors use this to hand back the IOCs found inside a page
        as their own records, so each indicator gets a real envelope with its
        own deterministic event_id while the page itself stays intact in its
        own record. Returns [(data_type, records), ...].
        """
        return []

    def source_for(self, record):
        """Which feed a record came from. Override when one collector covers many."""
        return record.get("source") or self.name

    def origin(self):
        """Human-readable reference stored in provenance.source_ref."""
        return f"collector://{self.name}"

    def __repr__(self):
        return f"<{type(self).__name__} name={self.name} enabled={self.enabled}>"
