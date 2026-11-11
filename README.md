# OSINT Threat Platform — Local Lab

> Open-Source **Dark Web Monitoring & Threat Intelligence** platform.
> Phase 1 = **Local Lab / Proof of Concept** on a single workstation.
> Phase 2 (later) = Team / Server production.

**Status:** `v0.1 — local-foundation` · **Data:** Synthetic / Lab only · **Exposure:** `127.0.0.1` only

---

## 1. Project Overview

A layered pipeline that collects open-source & (passive) dark-web threat signals,
processes them into normalized IOCs, stores them, enriches them with threat
intelligence context (OpenCTI + MISP + MITRE ATT&CK), and visualizes/monitors
everything (Kibana + Wazuh) — all locally, with **synthetic data** in Phase 1.

**Safety guarantees (Phase 1):** no real personal data, no real credentials, no
offensive scraping, no exploitation, no credential harvesting. Any Tor/dark-web
collection is passive and legally-sourced only; risky collectors ship **disabled**
and are replaced by a **Mock Collector**.

## 2. Architecture

```mermaid
flowchart LR
  subgraph COL[1 · Collection]
    MOCK[Mock Collector ✅]
    TOR[TorBot ⛔]
    AH[Ahmia ⛔]
    RSS[RSS/Feeds ⛔]
    PB[Paste/Leak ⛔]
    TG[Telegram ⛔]
  end
  subgraph PROC[2 · Processing]
    NIFI[Apache NiFi]
  end
  subgraph STORE[3 · Storage]
    ES[(Elasticsearch)]
    MG[(MongoDB)]
    MO[(MinIO)]
  end
  subgraph TI[4 · Threat Intel]
    OCTI[OpenCTI]
    MISP[MISP]
  end
  subgraph MON[5 · Monitoring]
    KB[Kibana]
    WZ[Wazuh]
  end
  MOCK --> NIFI --> ES & MG & MO
  MG --> MISP --> OCTI
  ES --> KB
  MON -.watches.-> STORE
```

Full details: [docs/architecture.md](docs/architecture.md).

## 3. Requirements

| | Minimum (Lite) | This lab machine |
|---|---|---|
| OS | Win10/11 + WSL2, or Linux | Windows 11 Pro ✅ |
| CPU | 4 cores | i7-14650HX (16C/24T) ✅ |
| RAM | **16 GB** (staged) / 32 GB (comfortable) | 16 GB ⚠️ staged only |
| Disk | 40 GB free | 390 GB ✅ |
| Docker | Engine + Compose v2 | 29.7.2 / Compose v5 ✅ |

> ⚠️ **16 GB cannot run the full stack.** Run `core` + **one** heavy profile at a time.
> See [docs/deployment.md](docs/deployment.md) for the profile matrix.

## 4. Installation

```powershell
git clone <your-repo> osint-threat-platform
cd osint-threat-platform
.\scripts\install.ps1        # generates .env with strong random secrets
```

## 5. Configuration

- Copy `.env.example` → `.env` (auto-done by `install.ps1`).
- Secrets live in `.env` / `secrets/` — **both git-ignored**.
- All UIs bind to `127.0.0.1` only (`BIND_ADDR`).

## 6. Starting the Lab

```powershell
.\scripts\start.ps1 core          # storage + NiFi + Kibana + mock collector
.\scripts\start.ps1 ti            # + OpenCTI   (one heavy stack at a time)
.\scripts\start.ps1 misp          # + MISP
.\scripts\start.ps1 sync          # MISP + OpenCTI + the MISP->OpenCTI connector
.\scripts\start.ps1 wazuh         # Wazuh (stops OpenCTI and MISP first)
.\scripts\wazuh_up.ps1 -KeepOthers  # Wazuh without stopping OpenCTI and MISP (32 GB host)
```

Every stack uses SeaweedFS as its object store (`compose/docker-compose.seaweed-store.yml`,
added by `scripts\stack-files.ps1`). On a 16 GB host, `sync` is the one profile that needs **both**
heavy stacks at once, so stop Wazuh before running it (`.\scripts\stop.ps1 wazuh`). The order
that was tested end to end is in [docs/deployment.md](docs/deployment.md#tested-startup-on-this-workstation-verified-2026-11-11).

After a host reboot only `core` comes back by itself. Details: [docs/deployment.md](docs/deployment.md).

## 7. Stopping the Lab

```powershell
.\scripts\stop.ps1 ti             # stop only OpenCTI (core keeps running)
.\scripts\stop.ps1 misp           # stop only MISP
.\scripts\stop.ps1 sync           # stop only the connector; MISP and OpenCTI stay up
.\scripts\stop.ps1 wazuh          # stop Wazuh
.\scripts\stop.ps1 all            # stop everything; nothing is deleted
.\scripts\stop.ps1 ti -DryRun     # show what would be stopped
```

## 8. Data Flow

```
collector -> ingestion gateway -> MinIO raw-data -> NiFi -> Elasticsearch + MongoDB
                                                      |                       |
                                                      +-> dead-letter/        +-> MISP -> OpenCTI -> Kibana / Wazuh
                                                      +-> parked/
```

All six collectors — mock, RSS, Ahmia, TorBot, Paste/Leak and Telegram — are
implemented behind one contract in [collectors/README.md](collectors/README.md).
Every source except `mock` is **disabled** until `COLLECTOR_<NAME>_ENABLED=true`
and its source list is filled in; `.onion` retrieval additionally needs
`docker compose --profile tor`. Even then nothing is fetched in Phase 1: the
`collection` network has no route to the internet, and adding one is a Phase 2
decision (see [No route out in Phase 1](collectors/README.md#no-route-out-in-phase-1)).

The collectors hand their output to the ingestion layer, which wraps it in an
event envelope (raw record kept verbatim) and writes it to MinIO. NiFi lists
that bucket, validates, routes by `data_type`, deduplicates on a deterministic
`event_id` and stores the result. Failures go to `dead-letter/` and are
replayable. See [ingestion/README.md](ingestion/README.md).

Deploy or rebuild the NiFi flow with:

```powershell
.\scripts\nifi_deploy.ps1
```

Run the tests with `.\scripts\test.ps1`; `-E2E` adds a run through the live
pipeline. `.\scripts\ci.ps1` runs every check CI runs: compose and script
syntax, the unit tests, the Wazuh rules, and a build and Trivy scan of the
lab's images. See [tests/README.md](tests/README.md).

## 9. Dashboards

| Service | URL (local) |
|---|---|
| Kibana | http://127.0.0.1:5601 |
| NiFi | https://127.0.0.1:8445/nifi |
| MinIO Console | http://127.0.0.1:9001 |
| OpenCTI | http://127.0.0.1:8080 |
| MISP | https://127.0.0.1:8443 |
| Wazuh | https://127.0.0.1:8444 |

Kibana has three dashboards, built by `.\scripts\build_dashboard.ps1`:

- **TI Lab · Live Pipeline** (`ti-observables`): what the collectors deliver
  through NiFi. It covers type, severity, collector, source, threat actor,
  malware, MITRE technique, a first-seen timeline and the top values.
  http://127.0.0.1:5601/app/dashboards#/view/ti-live-dashboard
- **TI Lab · Alerts** (`ti-alerts`): what the alerter raised, by rule, severity
  and time, and the latest alerts as a list. See [alerting/README.md](alerting/README.md).
  http://127.0.0.1:5601/app/dashboards#/view/ti-alerts-dashboard
- **TI Lab · Threat Indicators** (`ti-indicators`): the fixed reference set
  written by `.\scripts\seed_data.ps1`.

Severity, actor, malware and MITRE come from the record itself. Only the mock
collector's records carry them, so IOCs from the real sources appear in the type,
source and collector panels only.

The Wazuh dashboard watches the lab itself: containers that start unexpectedly,
fail or run out of memory, the Tor proxy starting, and changes to `.env`,
compose files and scripts. Filter on `rule.groups: osint_lab`. See
[wazuh/README.md](wazuh/README.md).

## 10. Threat Intelligence Workflow

Threat Actor → Campaign → Malware → Infrastructure → Indicator → Attack Pattern (ATT&CK).
Worked example is seeded in STEP 7. See [docs/architecture.md](docs/architecture.md).

### Pipeline → MISP

`misp-publisher` runs with the `misp` profile. Every 5 minutes it takes the IOCs
that NiFi has stored and that passed the safety gate, and publishes them to MISP
as one event per source and day. A record's threat names (`threat_actor`,
`malware`, `campaign`) become attribute tags, which the connector below uses to
link each indicator to the matching OpenCTI entities. Details and limits are in
[misp/README.md](misp/README.md).

Verified run: 414 pipeline IOCs became 11 MISP events and then 456 OpenCTI
indicators, as many as MISP had attributes. An indicator tagged `LAB-APT-01` and
`LAB-MALWARE-Xeno` got `indicates` relationships to the seeded intrusion set and
malware.

### MISP → OpenCTI sync

The `sync` profile runs the official `opencti/connector-misp`. Every 5 minutes it
polls MISP over the internal network (`https://misp-core`, self-signed cert, so
`MISP_SSL_VERIFY=false`) and pushes each event into OpenCTI as a **Report**, with
its attributes as **Indicators** + **Observables** and its MISP tags as labels.

Lab events are unpublished and use distribution 0 (org only), so the connector is
configured with `MISP_IMPORT_ONLY_PUBLISHED=false` and
`MISP_IMPORT_DISTRIBUTION_LEVELS=0,1,2,3` — with the defaults nothing is imported.

Verified run: the seeded `LAB-CAMPAIGN-001` event (7 attributes) produced 1 Report,
7 Indicators and 7 Observables (Domain-Name, IPv4-Addr, Url, StixFile ×2, Email-Addr).

## 11. Troubleshooting

See [docs/troubleshooting.md](docs/troubleshooting.md).

## 12. Backup / Restore

```powershell
.\scripts\backup.ps1 -Cold                           # consistent: stops lab containers, backs up, starts them again
.\scripts\backup.ps1                                 # hot: services keep running
.\scripts\restore.ps1 -From <folder> -Verify         # safe: extracts into temporary volumes and compares
.\scripts\restore.ps1 -From <folder> -Verify -Force  # verify first, then overwrite live volumes
```

- Every `osint-lab_*` and `wazuh-lab_*` volume is saved as `tar.gz`, with a sha256 per archive in `manifest.json`.
- The backup includes `.env` (use `-NoEnv` to leave it out) and the Wazuh TLS private keys. Keep it private; `backups/` is git-ignored.
- Wazuh's re-downloadable vulnerability feed cache is skipped.
- `tar: ... socket ignored` lines during a backup are expected: Unix sockets (gpg-agent, Wazuh runtime sockets) are recreated by the services and are not backed up.
- A hot backup of a running database can be inconsistent. Use `-Cold` for a backup you plan to restore from.
- `-Force` is destructive, but a damaged archive is refused before anything is touched.
- Tested: after a restore, a damaged volume matched the original exactly (content, sizes, owners), and a modified archive was refused.

## 13. Security Considerations

Non-root where possible · internal Docker networks · secrets out of git ·
loopback-only exposure · resource limits · health checks · TLS-ready.
See [docs/security.md](docs/security.md).

## 14. Future Team Deployment (Phase 2 — not now)

Reverse proxy + central auth + RBAC + TLS + remote collectors + centralized
logging + CI/CD + secrets management + VPS/VPN/HA. Design only; not implemented.

The design is in [docs/team-deployment.md](docs/team-deployment.md). It starts
with the decisions only the owner can make (real data, hosting, VPN, identity
provider, MinIO's replacement), then covers each part, the upgrades that come
first (MinIO is out of support; OpenCTI, RabbitMQ, NiFi and Elasticsearch/Kibana
were upgraded, to 7.260921.0, 4.3, 2.12.0 and 8.19.22)
and the order of work.

---

## Build Milestones

| Tag | Meaning |
|---|---|
| `v0.1-local-foundation` | structure + core storage |
| `v0.2-data-pipeline` | NiFi + synthetic data |
| `v0.3-threat-intelligence` | OpenCTI + MISP |
| `v0.4-monitoring` | Wazuh + dashboards + alerts |
| `v0.5-team-ready` | Phase-2 handoff |
