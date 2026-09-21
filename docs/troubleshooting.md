# Troubleshooting

## Elasticsearch won't start / exits 78
- Cause: `vm.max_map_count` too low in WSL2.
- Fix (in WSL): `wsl -d Ubuntu -u root sysctl -w vm.max_map_count=262144`
  Persist in `/etc/sysctl.conf`.

## Host freezes / high RAM
- You started too many profiles. Run `core` + one heavy profile only.
- Set `.wslconfig` memory cap (see deployment.md) and `wsl --shutdown`.

## "port is already allocated"
- Another service uses the port. Check: `docker ps` and `netstat -ano | findstr :<port>`.
- Change the `*_PORT` in `.env`.

## Kibana: "Kibana server is not ready yet"
- Give ES 60–120s to go green. Check: `docker logs osint-lab-elasticsearch-1`.

## NiFi: HTTPS cert warning
- Expected (self-signed). Accept in browser for the lab.

## docker compose config fails on missing var
- `.env` not created. Run `.\scripts\install.ps1` or `cp .env.example .env`.

## "pull access denied" / "not found" for minio/minio or minio/mc
- MinIO deleted both images from Docker Hub on 2026-09-11. Since 2026-09-21
  the lab pulls them from `quay.io/minio/...` (same digests), so update your
  checkout. An older `docker-compose.yml` only keeps working while the images
  are still cached locally, and `docker image prune -a` removes them.

## Verify a single service health
```powershell
docker inspect --format "{{.State.Health.Status}}" <container>
```

## Full reset (DESTROYS lab data)
```powershell
.\scripts\stop.ps1 all
docker volume ls | Select-String osint-lab
# remove volumes manually if you really want a clean slate
```
