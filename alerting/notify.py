"""Alert delivery to a Telegram chat through the Bot API (sendMessage).

Only alerts the pass has just created are sent, so each alert goes out once; a
re-read that finds an alert already stored sends nothing. Delivery never holds
back storage: a failed send is reported in the pass summary, and the alert stays
in ti-alerts either way.

The container has no route out of its own. Requests reach api.telegram.org only
through the egress proxy (HTTPS_PROXY), which allows that host and nothing else.
"""
import logging

import requests

log = logging.getLogger("alerting.notify")

SEVERITY_RANK = {"low": 0, "medium": 1, "high": 2, "critical": 3}
SEND_URL = "https://api.telegram.org/bot{token}/sendMessage"
MAX_TEXT = 4000          # Telegram refuses more than 4096 characters


class NotifyError(Exception):
    """The chat could not be reached this pass."""


class TelegramNotifier:
    def __init__(self, token, chat_id, *, min_severity="high", max_per_pass=10,
                 session=None, timeout=15):
        if min_severity not in SEVERITY_RANK:
            raise ValueError(f"min_severity must be one of {', '.join(SEVERITY_RANK)}")
        self.token, self.chat_id = token, str(chat_id)
        self.min_rank = SEVERITY_RANK[min_severity]
        self.max_per_pass = max_per_pass
        self.session = session or requests.Session()
        self.timeout = timeout

    def select(self, alerts):
        return [a for a in alerts if SEVERITY_RANK.get(a.get("severity"), 0) >= self.min_rank]

    @staticmethod
    def format(alert):
        lines = [f"[{str(alert.get('severity', '')).upper()}] {alert.get('rule')}",
                 str(alert.get("message", ""))]
        if alert.get("source"):
            lines.append(f"source: {alert['source']}")
        lines.append(f"alert: {alert.get('alert_id')}")
        return "\n".join(lines)[:MAX_TEXT]

    def messages(self, alerts):
        chosen = self.select(alerts)
        texts = [self.format(a) for a in chosen[:self.max_per_pass]]
        if len(chosen) > self.max_per_pass:
            texts.append(f"+{len(chosen) - self.max_per_pass} more alert(s) this pass "
                         "- see the Kibana \"TI Lab · Alerts\" dashboard")
        return texts

    def send(self, alerts):
        """Send what qualifies; returns how many messages Telegram accepted."""
        sent = 0
        for text in self.messages(alerts):
            try:
                resp = self.session.post(SEND_URL.format(token=self.token), timeout=self.timeout,
                                         json={"chat_id": self.chat_id, "text": text,
                                               "disable_web_page_preview": True})
                body = resp.json() if resp.content else {}
            except (requests.RequestException, ValueError) as e:
                # the token is part of the URL, and requests quotes the URL in its errors
                raise NotifyError(str(e).replace(self.token, "[REDACTED_TOKEN]")) from None
            if resp.status_code != 200 or not body.get("ok"):
                raise NotifyError(f"sendMessage: HTTP {resp.status_code}: "
                                  f"{body.get('description', '')}".replace(self.token, "[REDACTED_TOKEN]"))
            sent += 1
        return sent


def from_env(env):
    """A notifier when ALERT_TELEGRAM_ENABLED is on, else None."""
    if str(env.get("ALERT_TELEGRAM_ENABLED", "false")).lower() not in ("1", "true", "yes", "on"):
        return None
    token = (env.get("TELEGRAM_BOT_TOKEN") or "").strip()
    chat = (env.get("ALERT_TELEGRAM_CHAT_ID") or "").strip()
    if not token or not chat:
        raise ValueError("ALERT_TELEGRAM_ENABLED needs TELEGRAM_BOT_TOKEN and ALERT_TELEGRAM_CHAT_ID")
    return TelegramNotifier(token, chat,
                            min_severity=env.get("ALERT_TELEGRAM_MIN_SEVERITY", "high"),
                            max_per_pass=int(env.get("ALERT_TELEGRAM_MAX_PER_PASS", "10")))
