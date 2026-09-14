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
.\scripts\start.ps1 wazuh         # Wazuh (stops OpenCTI and MISP first)
```

After a host reboot only `core` comes back by itself. Details: [docs/deployment.md](docs/deployment.md).

## 7. Stopping the Lab

```powershell
.\scripts\stop.ps1 ti             # stop only OpenCTI (core keeps running)
.\scripts\stop.ps1 misp           # stop only MISP
.\scripts\stop.ps1 wazuh          # stop Wazuh
.\scripts\stop.ps1 all            # stop everything; nothing is deleted
.\scripts\stop.ps1 ti -DryRun     # show what would be stopped
```

## 8. Data Flow

`Mock → MinIO(raw) → NiFi(parse→normalize→validate→IOC→dedup→enrich) → ES + Mongo + MinIO(normalized) → MISP → OpenCTI → Kibana/Wazuh`

## 9. Dashboards

| Service | URL (local) |
|---|---|
| Kibana | http://127.0.0.1:5601 |
| NiFi | https://127.0.0.1:8445/nifi |
| MinIO Console | http://127.0.0.1:9001 |
| OpenCTI | http://127.0.0.1:8080 |
| MISP | https://127.0.0.1:8443 |
| Wazuh | https://127.0.0.1:8444 |

## 10. Threat Intelligence Workflow

Threat Actor → Campaign → Malware → Infrastructure → Indicator → Attack Pattern (ATT&CK).
Worked example is seeded in STEP 7. See [docs/architecture.md](docs/architecture.md).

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

---

## Build Milestones

| Tag | Meaning |
|---|---|
| `v0.1-local-foundation` | structure + core storage |
| `v0.2-data-pipeline` | NiFi + synthetic data |
| `v0.3-threat-intelligence` | OpenCTI + MISP |
| `v0.4-monitoring` | Wazuh + dashboards + alerts |
| `v0.5-team-ready` | Phase-2 handoff |
