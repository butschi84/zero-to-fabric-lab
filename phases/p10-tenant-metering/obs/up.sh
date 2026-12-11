#!/usr/bin/env bash
# Phase 10 observability, started after the topology: gnmic (counters as a
# Prometheus endpoint), Prometheus (10 s scrape, tenant recording rules) and
# Grafana (dark, dashboard "Pro Kunde" as code), all on the management network:
#   .203 gnmic   .210 Prometheus   .211 Grafana
# Lab-only credentials (the SR Linux default from the README), published on 127.0.0.1 only.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; NET=ztf-mgmt
run() { local n="$1" ip="$2"; shift 2; docker rm -f "ztf-p10-$n" >/dev/null 2>&1 || true
  docker run -d --name "ztf-p10-$n" --hostname "$n" --network "$NET" --ip "172.30.30.$ip" --restart unless-stopped "$@" >/dev/null; }
python3 "$HERE/grafana/gen_tenants.py"
run gnmic 203 -v "$HERE/gnmic/gnmic.yaml:/gnmic.yaml:ro" ghcr.io/openconfig/gnmic:0.50.0 --config /gnmic.yaml subscribe
run prometheus 210 -p 127.0.0.1:19090:9090 -v "$HERE/prometheus:/etc/prometheus:ro" -v ztf-p10-prom:/prometheus prom/prometheus:v3.8.0 \
  --config.file=/etc/prometheus/prometheus.yml --storage.tsdb.retention.time=7d --web.enable-lifecycle
run grafana 211 -p 127.0.0.1:13000:3000 -e GF_AUTH_ANONYMOUS_ENABLED=true -e GF_AUTH_ANONYMOUS_ORG_ROLE=Viewer \
  -e GF_SECURITY_ADMIN_PASSWORD=ZeroToFabric-lab1 -e GF_USERS_DEFAULT_THEME=dark -e GF_ANALYTICS_REPORTING_ENABLED=false \
  -v "$HERE/grafana/provisioning:/etc/grafana/provisioning:ro" -v "$HERE/grafana/dashboards:/var/lib/grafana/dashboards:ro" grafana/grafana:12.3.0
echo "Grafana http://127.0.0.1:13000  Prometheus http://127.0.0.1:19090"
