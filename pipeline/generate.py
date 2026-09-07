"""Synthetic Threat Intelligence data generator (LAB ONLY).

Produces fabricated IOC records using RFC 5737 / RFC 2606 reserved ranges.
NO real infrastructure, PII, or credentials. Every record has lab=True and a
LAB-IOC-### id. Intentionally injects duplicates to exercise deduplication.
"""
import random
import string
from datetime import datetime, timedelta, timezone

DOMAIN_SUFFIXES = [".example", ".test", ".example.com"]
DOMAIN_WORDS = ["c2node", "payload", "exfil", "beacon", "update-server",
                "cdn-cache", "mail-relay", "login-portal", "panel", "gate",
                "sync-api", "telemetry", "mirror", "vault", "relay"]
IPV4_PREFIXES = ["192.0.2.", "198.51.100.", "203.0.113."]   # RFC 5737 (docs)
MALWARE = ["LAB-MALWARE-Xeno", "LAB-MALWARE-Grimoire", "LAB-MALWARE-Hollowfang",
           "LAB-MALWARE-Nightjar", "LAB-MALWARE-Saltmarsh"]
ACTORS = ["LAB-APT-01", "LAB-APT-02", "LAB-CRIME-07", "LAB-HACKTIVIST-03"]
CAMPAIGNS = ["LAB-CAMPAIGN-001", "LAB-CAMPAIGN-002", "LAB-CAMPAIGN-003"]
CVES = ["CVE-2024-0001", "CVE-2024-1337", "CVE-2023-9999", "CVE-2025-0042"]
MITRE = ["T1059", "T1566", "T1071", "T1105", "T1486", "T1547", "T1041", "T1090"]
SOURCES = ["lab-feed-alpha", "lab-paste-mock", "lab-rss-mock", "lab-tor-mock"]
SEVERITIES = ["low", "medium", "high", "critical"]
TAGS = ["c2", "phishing", "malware", "exfiltration", "persistence", "beaconing"]
IOC_TYPES = ["ipv4", "domain", "url", "sha256", "md5", "email"]


def _hex(n):
    return "".join(random.choice("0123456789abcdef") for _ in range(n))


def _word():
    return random.choice(DOMAIN_WORDS) + "-" + "".join(random.choice(string.ascii_lowercase) for _ in range(3))


def _domain():
    return _word() + random.choice(DOMAIN_SUFFIXES)


def _value(ioc_type):
    if ioc_type == "ipv4":
        return random.choice(IPV4_PREFIXES) + str(random.randint(1, 254))
    if ioc_type == "domain":
        return _domain()
    if ioc_type == "url":
        return "http://" + _domain() + "/" + random.choice(["update", "gate.php", "api/v1", "download", "c2"])
    if ioc_type == "sha256":
        return _hex(64)
    if ioc_type == "md5":
        return _hex(32)
    if ioc_type == "email":
        return _word() + "@" + _domain()
    raise ValueError(ioc_type)


def generate(count=120, dup_ratio=0.15, seed=None):
    """Return a list of raw synthetic IOC records (with intentional duplicates)."""
    if seed is not None:
        random.seed(seed)
    now = datetime.now(timezone.utc)
    records = []
    for i in range(1, count + 1):
        ioc_type = random.choice(IOC_TYPES)
        first_seen = now - timedelta(days=random.randint(0, 30),
                                     hours=random.randint(0, 23),
                                     minutes=random.randint(0, 59))
        records.append({
            "lab_id": f"LAB-IOC-{i:03d}",
            "ioc_type": ioc_type,
            "value": _value(ioc_type),
            "malware": random.choice(MALWARE),
            "threat_actor": random.choice(ACTORS),
            "campaign": random.choice(CAMPAIGNS),
            "cve": random.choice(CVES),
            "mitre_technique": random.choice(MITRE),
            "first_seen": first_seen.isoformat(),
            "source": random.choice(SOURCES),
            "confidence": random.randint(30, 100),
            "severity": random.choice(SEVERITIES),
            "tags": random.sample(TAGS, k=random.randint(1, 3)),
            "lab": True,
        })
    # Inject duplicates (same type+value) to exercise dedup downstream
    dup_count = int(count * dup_ratio)
    for _ in range(dup_count):
        src = random.choice(records[:count])
        clone = dict(src)
        clone["lab_id"] = f"LAB-IOC-DUP-{_hex(4)}"
        clone["source"] = random.choice(SOURCES)  # seen again from another source
        records.append(clone)
    random.shuffle(records)
    return records


if __name__ == "__main__":
    recs = generate()
    print(f"generated {len(recs)} records (incl. duplicates)")
    import json
    print(json.dumps(recs[0], indent=2))
