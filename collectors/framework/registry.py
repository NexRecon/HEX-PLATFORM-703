"""Which collectors exist. Adding a source = one import plus one list entry."""
import logging

from ingestion import datamode

log = logging.getLogger("collector.registry")

# (module path, class name) - imported lazily so a connector whose optional
# dependency is missing cannot stop the other collectors from running
_CONNECTORS = [
    ("collectors.mock.collector", "MockCollector"),
    ("collectors.rss.collector", "RssCollector"),
    ("collectors.ahmia.collector", "AhmiaCollector"),
    ("collectors.torbot.collector", "TorBotCollector"),
    ("collectors.paste.collector", "PasteCollector"),
    ("collectors.telegram.collector", "TelegramCollector"),
]


def all_collectors(env=None):
    built = []
    for module_path, class_name in _CONNECTORS:
        try:
            module = __import__(module_path, fromlist=[class_name])
            built.append(getattr(module, class_name)(env))
        except Exception as e:                    # noqa: BLE001
            log.error("collector %s unavailable: %s", class_name, e)
    return built


def enabled_collectors(env=None):
    real = datamode.mode(env) == "real"
    chosen = []
    for c in all_collectors(env):
        if not c.enabled:
            continue
        if real and getattr(c, "synthetic", False):
            # synthetic data must never reach the real stores, whatever the switch says
            log.warning("collector %s is synthetic: not run with DATA_MODE=real", c.name)
            continue
        chosen.append(c)
    return chosen
