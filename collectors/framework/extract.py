"""Pull IOCs out of free text.

Regex-only, no extra dependency. Values are defanged-tolerant (hxxp, [.]) since
that is how indicators are usually published, and are refanged before matching
so `example[.]com` and `example.com` produce the same IOC.

The ioc_type values match the rest of the platform exactly - domain, ipv4, url,
email, sha256, md5 - so extracted IOCs flow through the same envelope, gate and
index as the synthetic ones.

`iso_timestamp` does the same for the date an IOC is attributed to.
"""
import re
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime

_DEFANG = [
    (re.compile(r"\[\.\]|\(\.\)|\{\.\}"), "."),
    (re.compile(r"(?i)\bhxxp(s?)://"), r"http\1://"),
    (re.compile(r"(?i)\[:\]"), ":"),
    (re.compile(r"(?i)\[at\]|\(at\)"), "@"),
]

_PATTERNS = {
    "url": re.compile(r"\bhttps?://[^\s<>\"'()]{4,2000}", re.I),
    "email": re.compile(r"\b[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,255}\.[A-Za-z]{2,24}\b"),
    "ipv4": re.compile(r"\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)\b"),
    "sha256": re.compile(r"\b[A-Fa-f0-9]{64}\b"),
    "md5": re.compile(r"\b[A-Fa-f0-9]{32}\b"),
    "domain": re.compile(r"\b(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+"
                         r"(?:com|net|org|info|biz|io|co|ru|cn|top|xyz|onion|example|test)\b", re.I),
}

# types whose matches are already covered by a longer match
_SUBSUMED = {"domain": ("url", "email"), "ipv4": ("url",)}


def refang(text):
    out = text or ""
    for pattern, replacement in _DEFANG:
        out = pattern.sub(replacement, out)
    return out


def iso_timestamp(value):
    """ISO 8601 (UTC) form of a source timestamp, or None if it does not parse.

    Sources publish dates as RFC 822 (RSS pubDate), RFC 3339 (Atom) or Unix
    epoch seconds (Telegram). ti-observables accepts only the ISO form and
    rejects the whole document otherwise, so a derived IOC should carry this
    value as first_seen, or no first_seen at all - NiFi then uses the
    collection time.
    """
    if value is None or value == "":
        return None
    try:
        if isinstance(value, (int, float)):
            dt = datetime.fromtimestamp(value, tz=timezone.utc)
        else:
            text = str(value).strip()
            try:
                dt = datetime.fromisoformat(text)
            except ValueError:
                dt = parsedate_to_datetime(text)
    except (TypeError, ValueError, OverflowError, OSError):
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc).isoformat()


def extract_iocs(text, *, limit=200):
    """Return [{'ioc_type': ..., 'value': ...}] found in `text`.

    A value already inside a longer indicator is skipped: the domain inside a
    URL is not reported separately, which otherwise triples the IOC count for
    every page.
    """
    if not text:
        return []
    clean = refang(text)

    found = {}
    for ioc_type in ("url", "email", "sha256", "md5", "ipv4", "domain"):
        for match in _PATTERNS[ioc_type].finditer(clean):
            value = match.group(0).rstrip(".,;:)]}\"'")
            if ioc_type in _SUBSUMED:
                longer = found.get("url", ()) if "url" in _SUBSUMED[ioc_type] else ()
                if any(value in big for big in longer):
                    continue
                if "email" in _SUBSUMED[ioc_type] and any(
                        value == addr.split("@")[-1] for addr in found.get("email", ())):
                    continue
            found.setdefault(ioc_type, set()).add(value)

    records = []
    for ioc_type, values in found.items():
        for value in sorted(values):
            records.append({"ioc_type": ioc_type, "value": value})
            if len(records) >= limit:
                return records
    return records
