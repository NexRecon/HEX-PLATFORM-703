"""Seed OpenCTI with ONE complete worked threat example (LAB data only).

Builds the relationship graph the architecture calls for:
  Threat Actor -> Campaign -> Malware -> Infrastructure -> Indicators -> Attack Patterns (MITRE)

Runs on the docker `backend` network. Idempotent-ish (update=True upserts by name).
"""
import os
import sys
import time
from pycti import OpenCTIApiClient

URL = os.environ.get("OPENCTI_URL", "http://opencti:8080")
TOKEN = os.environ["OPENCTI_ADMIN_TOKEN"]


def log(m):
    print(f"[opencti-seed] {m}", flush=True)


def main():
    # wait for API
    client = None
    for i in range(1, 31):
        try:
            client = OpenCTIApiClient(URL, TOKEN, log_level="error")
            client.query("{ about { version } }")
            break
        except Exception as e:  # noqa
            log(f"waiting for OpenCTI API ({i}/30): {e}")
            time.sleep(5)
    if client is None:
        log("FATAL: OpenCTI API not reachable")
        sys.exit(1)

    def rel(a, b, rtype):
        r = client.stix_core_relationship.create(
            fromId=a["id"], toId=b["id"], relationship_type=rtype)
        log(f"  rel: {a.get('name', a['id'])} -[{rtype}]-> {b.get('name', b['id'])}")
        return r

    log("creating entities ...")
    actor = client.intrusion_set.create(
        name="LAB-APT-01",
        description="Synthetic lab threat actor. LAB DATA ONLY - not a real actor.",
        update=True)
    campaign = client.campaign.create(
        name="LAB-CAMPAIGN-001",
        description="Synthetic lab campaign (LAB).",
        update=True)
    malware = client.malware.create(
        name="LAB-MALWARE-Xeno", is_family=True,
        description="Synthetic lab malware family (LAB).",
        update=True)
    infra = client.infrastructure.create(
        name="LAB-C2-Node (203.0.113.10)",
        description="Synthetic C2 infrastructure (LAB, RFC5737 range).",
        update=True)
    ap1 = client.attack_pattern.create(
        name="Phishing", x_mitre_id="T1566", update=True)
    ap2 = client.attack_pattern.create(
        name="Command and Scripting Interpreter", x_mitre_id="T1059", update=True)

    log("creating indicators ...")
    indicators = []
    ioc_specs = [
        ("lab-c2.example", "[domain-name:value='lab-c2.example']", "Domain-Name"),
        ("203.0.113.10", "[ipv4-addr:value='203.0.113.10']", "IPv4-Addr"),
        ("payload-xeno.example", "[domain-name:value='payload-xeno.example']", "Domain-Name"),
        ("http://lab-c2.example/gate.php", "[url:value='http://lab-c2.example/gate.php']", "Url"),
    ]
    for name, pattern, otype in ioc_specs:
        ind = client.indicator.create(
            name=name, pattern_type="stix", pattern=pattern,
            x_opencti_main_observable_type=otype,
            description="Synthetic LAB indicator.",
            update=True)
        indicators.append(ind)

    log("creating relationships ...")
    rel(actor, malware, "uses")
    rel(actor, infra, "uses")
    rel(campaign, actor, "attributed-to")
    rel(campaign, malware, "uses")
    rel(malware, ap1, "uses")
    rel(malware, ap2, "uses")
    rel(malware, infra, "uses")
    for ind in indicators:
        rel(ind, malware, "indicates")

    log("DONE - worked example created:")
    log("  Threat Actor  : LAB-APT-01")
    log("  Campaign      : LAB-CAMPAIGN-001")
    log("  Malware       : LAB-MALWARE-Xeno")
    log("  Infrastructure: LAB-C2-Node (203.0.113.10)")
    log("  Attack Pattern: T1566 (Phishing), T1059 (Scripting)")
    log(f"  Indicators    : {len(indicators)}")


if __name__ == "__main__":
    try:
        main()
    except Exception as e:  # noqa
        log(f"ERROR: {e}")
        sys.exit(1)
