"""IOC extraction and source dates (collectors/framework/extract.py)."""
import unittest

from collectors.framework import extract_iocs, iso_timestamp


class IsoTimestamp(unittest.TestCase):
    """ti-observables accepts ISO 8601 only; anything else rejects the document."""

    def test_rss_pubdate(self):
        self.assertEqual(iso_timestamp("Mon, 21 Sep 2026 06:00:00 GMT"),
                         "2026-09-21T06:00:00+00:00")

    def test_rfc822_offset_is_converted_to_utc(self):
        self.assertEqual(iso_timestamp("Mon, 21 Sep 2026 09:00:00 +0300"),
                         "2026-09-21T06:00:00+00:00")

    def test_atom_z_suffix(self):
        self.assertEqual(iso_timestamp("2026-09-20T10:00:00Z"), "2026-09-20T10:00:00+00:00")

    def test_naive_iso_is_taken_as_utc(self):
        self.assertEqual(iso_timestamp("2026-09-20T10:00:00"), "2026-09-20T10:00:00+00:00")

    def test_telegram_unix_seconds(self):
        self.assertEqual(iso_timestamp(1789970400), "2026-09-21T06:00:00+00:00")

    def test_unparseable_gives_none(self):
        for value in (None, "", "yesterday-ish", "32 Foo 2026"):
            with self.subTest(value=value):
                self.assertIsNone(iso_timestamp(value))


class ExtractIocs(unittest.TestCase):

    def test_defanged_values_are_refanged(self):
        found = extract_iocs("C2 at hxxp://c2-panel[.]example/gate.php, mail ops[at]lab[.]test")
        self.assertIn({"ioc_type": "url", "value": "http://c2-panel.example/gate.php"}, found)
        self.assertIn({"ioc_type": "email", "value": "ops@lab.test"}, found)

    def test_domain_inside_a_url_or_email_is_not_repeated(self):
        found = extract_iocs("http://c2-panel.example/x and ops@lab.test")
        values = {i["value"] for i in found if i["ioc_type"] == "domain"}
        self.assertEqual(values, set())

    def test_hashes_and_addresses(self):
        md5, sha256 = "0" * 31 + "1", "a" * 63 + "b"
        found = extract_iocs(f"{md5} {sha256} 198.51.100.7")
        self.assertIn({"ioc_type": "md5", "value": md5}, found)
        self.assertIn({"ioc_type": "sha256", "value": sha256}, found)
        self.assertIn({"ioc_type": "ipv4", "value": "198.51.100.7"}, found)


if __name__ == "__main__":
    unittest.main()
