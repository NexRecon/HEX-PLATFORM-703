"""Mock collector - synthetic source, and the reference implementation.

Synthetic only: no network egress, no scraping, no auth. Records come from
`data/synthetic/*.json` when files are present, otherwise they are generated
locally by `pipeline/generate.py`. This is the one collector enabled by default,
because it is the only one that touches nothing outside the lab.
"""
import glob
import json
import logging
import os

from collectors.framework import Collector

log = logging.getLogger("collector.mock")


class MockCollector(Collector):
    name = "mock"
    data_type = "IOC"
    description = "synthetic IOCs (lab-only, no egress)"
    needs_network = False
    synthetic = True           # never runs with DATA_MODE=real

    def load_config(self):
        return {"dir": self.env.get("SYNTHETIC_DIR", "/data/synthetic"),
                "count": int(self.var("BATCH_COUNT", "40"))}

    @property
    def enabled(self):
        # the safe default: on unless explicitly turned off
        return str(self.var("ENABLED", "true")).strip().lower() in ("1", "true", "yes", "on")

    def origin(self):
        return self._origin

    def fetch(self):
        records = self._read_files()
        self._origin = f"file://{self.config['dir']}"
        if not records:
            records = self._generate()
            self._origin = "lab://generator"
            log.info("no files in %s - generated %d synthetic record(s)",
                     self.config["dir"], len(records))
        return records

    def _read_files(self):
        records = []
        for path in sorted(glob.glob(os.path.join(self.config["dir"], "*.json"))):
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

    def _generate(self):
        from generate import generate
        return generate(count=self.config["count"])

    _origin = "lab://generator"


if __name__ == "__main__":       # standalone single run, for debugging
    import sys
    from collectors.framework.runner import main
    sys.exit(main(["--only", "mock", "--once"]))
