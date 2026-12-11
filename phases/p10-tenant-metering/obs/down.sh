#!/usr/bin/env bash
# Stop the phase 10 observability stack (before `make destroy PHASE=p10-tenant-metering`).
for c in $(docker ps -a --format '{{.Names}}' | grep '^ztf-p10-'); do docker rm -f "$c" >/dev/null; done
docker volume rm ztf-p10-prom >/dev/null 2>&1 || true
echo "observability stack removed"
