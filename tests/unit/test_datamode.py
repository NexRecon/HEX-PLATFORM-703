"""DATA_MODE (ingestion/datamode.py): lab and real data never share a store."""
import unittest

from collectors.framework.registry import enabled_collectors
from ingestion import datamode


class Stores(unittest.TestCase):

    def test_lab_is_the_default(self):
        self.assertEqual(datamode.stores({"MONGO_DB": "osint"}), {
            "mode": "lab", "raw_bucket": "raw-data", "mongo_db": "osint",
            "observables_index": "ti-observables", "alerts_index": "ti-alerts",
            "reference_index": "ti-indicators"})

    def test_real_shares_no_store_with_lab(self):
        lab = datamode.stores({"MONGO_DB": "osint", "DATA_MODE": "lab"})
        real = datamode.stores({"MONGO_DB": "osint", "DATA_MODE": " REAL "})
        self.assertEqual(real["mode"], "real")
        for key in ("raw_bucket", "mongo_db", "observables_index", "alerts_index", "reference_index"):
            self.assertNotEqual(lab[key], real[key], key)

    def test_an_unknown_mode_is_refused(self):
        with self.assertRaises(ValueError):
            datamode.mode({"DATA_MODE": "prod"})


class SyntheticCollector(unittest.TestCase):

    def names(self, mode):
        return {c.name for c in enabled_collectors({"DATA_MODE": mode, "COLLECTOR_MOCK_ENABLED": "true"})}

    def test_mock_runs_in_the_lab(self):
        self.assertIn("mock", self.names("lab"))

    def test_mock_never_runs_with_real_data(self):
        self.assertNotIn("mock", self.names("real"))


if __name__ == "__main__":
    unittest.main()
