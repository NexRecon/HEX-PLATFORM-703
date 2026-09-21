"""Telegram collector - messages from channels the lab's bot has been added to.

Uses the official Bot API only. It cannot read a channel the operator has not
explicitly added the bot to, which is the boundary that keeps this passive
collection rather than scraping: there is no session hijacking, no MTProto
client, no membership scraping.

The offset is kept in MongoDB, so getUpdates resumes where it left off instead
of re-reading (Telegram drops acknowledged updates after ~24h).
"""
import logging

from collectors.framework import Collector, CollectorError, Fetcher, extract_iocs, iso_timestamp

log = logging.getLogger("collector.telegram")

API_HOST = "api.telegram.org"
API_URL = "https://api.telegram.org/bot{token}/getUpdates?offset={offset}&limit={limit}&timeout=0"


class TelegramCollector(Collector):
    name = "telegram"
    data_type = "TELEGRAM_MESSAGE"
    description = "open Telegram channels the lab bot was added to (Bot API)"

    def __init__(self, env=None):
        super().__init__(env)
        self._gateway = None          # injected by the runner for offset storage

    def load_config(self):
        return {"token": (self.env.get("TELEGRAM_BOT_TOKEN") or "").strip(),
                "limit": int(self.var("LIMIT", "100")),
                "min_interval": float(self.var("MIN_REQUEST_INTERVAL", "3"))}

    # offset persistence -----------------------------------------------------

    def _offset_store(self):
        from ingestion import Gateway
        if self._gateway is None:
            self._gateway = Gateway()
        return self._gateway._mongo_coll("collector_state")

    def _load_offset(self):
        store = self._offset_store()
        if store is None:
            return 0
        doc = store.find_one({"collector": self.name}) or {}
        return int(doc.get("offset", 0))

    def _save_offset(self, offset):
        store = self._offset_store()
        if store is not None:
            store.update_one({"collector": self.name},
                             {"$set": {"collector": self.name, "offset": offset}},
                             upsert=True)

    # ------------------------------------------------------------------------

    def fetch(self):
        if not self.config["token"]:
            raise CollectorError("TELEGRAM_BOT_TOKEN is not set")
        fetcher = Fetcher(allowed_hosts={API_HOST}, min_interval=self.config["min_interval"])
        offset = self._load_offset()
        try:
            payload = fetcher.get_json(API_URL.format(token=self.config["token"],
                                                      offset=offset, limit=self.config["limit"]))
        except Exception as e:                      # noqa: BLE001
            # the token is part of the URL, and requests quotes the URL in its
            # errors - unmasked it would land in collector_runs and the logs
            reason = str(e).replace(self.config["token"], "[REDACTED_TOKEN]")
            raise CollectorError(f"getUpdates failed: {reason}") from None

        if not payload.get("ok"):
            raise CollectorError(f"Telegram API error: {payload.get('description')}")

        updates = payload.get("result", [])
        records, highest = [], offset
        for update in updates:
            highest = max(highest, int(update.get("update_id", 0)) + 1)
            message = (update.get("channel_post") or update.get("message")
                       or update.get("edited_channel_post"))
            if not message:
                continue
            chat = message.get("chat", {})
            channel = chat.get("username") or str(chat.get("id", "unknown"))
            records.append({
                "id": f"{chat.get('id')}:{message.get('message_id')}",
                "channel": channel,
                "channel_title": chat.get("title", ""),
                "content": message.get("text") or message.get("caption") or "",
                "date": message.get("date"),
                "source": f"telegram:{channel}",
            })
        if highest > offset:
            self._save_offset(highest)
        return records

    def derive(self, records):
        iocs = []
        for record in records:
            seen = iso_timestamp(record.get("date"))    # Unix seconds from the Bot API
            for ioc in extract_iocs(record.get("content", "")):
                iocs.append({**ioc, "source": record["source"],
                             **({"first_seen": seen} if seen else {}),
                             "context_title": record.get("channel_title")})
        return [("IOC", iocs)] if iocs else []
