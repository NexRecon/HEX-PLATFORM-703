# Deployment (Phase 1 — Local Lab)

## Profile matrix (16 GB RAM constraint)

| Profile | Services | ~RAM | Run with |
|---|---|---|---|
| `core` | ES, Kibana, Mongo, MinIO, Redis, NiFi, Mock | 7–9 GB | always |
| `ti` | OpenCTI (+worker+connectors), RabbitMQ, MISP (+DB) | +9–12 GB | `core` only (stop `soc`) |
| `soc` | Wazuh indexer + manager + dashboard | +5–6 GB | `core` only (stop `ti`) |
| `full` | everything | 22 GB+ | ❌ server phase only |

**Rule on 16 GB:** `core` + **one** of {`ti`, `soc`} at a time.

## WSL2 memory limit (recommended)

Create `C:\Users\<you>\.wslconfig`:

```ini
[wsl2]
memory=12GB
processors=8
swap=8GB
```

Then `wsl --shutdown` and restart Docker Desktop. This caps the Linux VM so
Windows stays responsive.

## Bring-up order

1. `core` → verify health (STEP 4).
2. Seed synthetic data (STEP 6).
3. `ti` → connect MISP↔OpenCTI (STEP 7–8).
4. `soc` → Wazuh dashboards + alerts (STEP 9–11).

## Ports (all bound to 127.0.0.1)

| Service | Port |
|---|---|
| Elasticsearch | 9200 |
| Kibana | 5601 |
| MongoDB | 27017 |
| MinIO API / Console | 9000 / 9001 |
| NiFi | 8443 |
| OpenCTI | 8080 |
| MISP | 8443 |
| Wazuh Dashboard | 443 |

## Compose files

- `docker-compose.yml` — core.
- `compose/docker-compose.ti.yml` — OpenCTI + MISP override.
- `compose/docker-compose.soc.yml` — Wazuh override.

Validate without running: `docker compose config`.
