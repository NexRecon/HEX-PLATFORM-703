"""The daily report (alerting/report.py): when it is due, what it flags, what it says."""
import unittest
from datetime import datetime, timedelta, timezone

from alerting import report

NOW = datetime(2026, 10, 10, 6, 5, tzinfo=timezone.utc)


def facts(**over):
    base = {
        "since": NOW - timedelta(hours=24), "now": NOW,
        "sources": {
            "telegram": {"runs": 288, "failed": 0, "reason": "", "new_items": 3, "last_run": NOW},
            "rss": {"runs": 48, "failed": 0, "reason": "", "new_items": 2, "last_run": NOW},
        },
        "iocs": [("evil-test-domain.net", "telegram")], "filtered": 4, "refused": 0,
        "alerts": {"telegram-ioc": 1}, "alerts_known": True,
        "misp_last_run": (NOW - timedelta(minutes=5)).isoformat(), "misp_error": None,
    }
    base.update(over)
    return base


class Due(unittest.TestCase):

    def test_before_the_hour_nothing(self):
        self.assertEqual(report.due({}, NOW.replace(hour=5), 6), (False, False))

    def test_at_the_hour_once_a_day(self):
        self.assertEqual(report.due({}, NOW, 6), (True, False))
        self.assertEqual(report.due({report.STATE_FIELD: "2026-10-10"}, NOW, 6), (False, False))

    def test_after_the_hour_it_is_late(self):
        self.assertEqual(report.due({report.STATE_FIELD: "2026-10-09"}, NOW.replace(hour=9), 6),
                         (True, True))


class Problems(unittest.TestCase):

    def test_a_healthy_day_has_none(self):
        self.assertEqual(report.problems(facts()), [])

    def test_a_source_that_did_not_run(self):
        f = facts()
        f["sources"]["rss"].update(runs=0)
        (p,) = report.problems(f)
        self.assertIn(report.SOURCE_NAMES["rss"], p)

    def test_failures_carry_their_reason(self):
        f = facts()
        f["sources"]["telegram"].update(failed=87, reason="getUpdates failed: timeout")
        (p,) = report.problems(f)
        self.assertIn("87", p)
        self.assertIn("getUpdates failed: timeout", p)

    def test_misp_silent_for_hours(self):
        (p,) = report.problems(facts(misp_last_run=(NOW - timedelta(hours=30)).isoformat()))
        self.assertIn("30", p)

    def test_refused_data(self):
        (p,) = report.problems(facts(refused=2))
        self.assertIn("2", p)


class Render(unittest.TestCase):

    def test_numbers_and_values_reach_the_text(self):
        text = report.render(facts())
        for piece in ("288", "48", "evil-test-domain.net", report.RULE_NAMES["telegram-ioc"],
                      report.SOURCE_NAMES["telegram"]):
            self.assertIn(piece, text)

    def test_times_are_shown_in_the_viewers_offset(self):
        text = report.render(facts(), utc_offset_hours=3)
        self.assertIn("10-10 09:05", text)

    def test_a_late_report_says_so_and_problems_come_first(self):
        f = facts(refused=1)
        text = report.render(f, late=True)
        self.assertLess(text.index(report.problems(f)[0]), text.index(report.SOURCE_NAMES["rss"] + ":"))


class FakeChannel:
    def __init__(self, channel, fail=False):
        self.channel, self.fail, self.sent = channel, fail, []

    def send_report(self, text):
        if self.fail:
            raise OSError("unreachable")
        self.sent.append(text)


class Send(unittest.TestCase):

    def test_one_channel_failing_does_not_stop_the_others(self):
        good, bad = FakeChannel("telegram"), FakeChannel("email", fail=True)
        self.assertEqual(report.send([bad, good], "x"), {"email": "unreachable"})
        self.assertEqual(good.sent, ["x"])


if __name__ == "__main__":
    unittest.main()
