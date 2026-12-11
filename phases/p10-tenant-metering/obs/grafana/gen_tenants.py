#!/usr/bin/env python3
"""Dashboard "Pro Kunde" (dashboards/tenants.json), dashboard as code. Three panels for X1:
rate per customer, volume per customer with share, north-south share. One metric for every
source, tenant_bytes_total{tenant, direction, scope} (recording rules in obs/prometheus).
Customer colours = the article 6 graphics (customer A #4fb3ff, B #ffb347, from
zf_helpers.TEN, the series-wide tenant colours); customer C does not appear there and takes
the next colour of the same scheme, #7be0a6. Volumes are exact counter differences over the
dashboard range, read from the raw device counters (value now - value one range ago, see
obs/tenant_plan.py), not increase() and not the recording rules, so each one is exactly the
difference of two counter readings (P10-02 checks that byte for byte)."""
import json, pathlib, sys
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from tenant_plan import COLOURS as TENANT, volume, rate_mbit
PROM = {"type": "prometheus", "uid": "prom"}
VEW, VNS, VALL = volume("east_west"), volume("north_south"), volume()
ids = iter(range(1, 100))

def colours(by="name"):
    return [{"matcher": {"id": "byName", "options": t}, "properties": [{"id": "color", "value": {"mode": "fixed", "fixedColor": c}}]}
            for t, c in TENANT.items()]

def tgt(expr, legend="{{tenant}}", instant=False, ref="A", fmt="time_series"):
    return {"refId": ref, "expr": expr, "legendFormat": legend, "datasource": PROM, "instant": instant, "range": not instant, "format": fmt}

panels = [
 {"type": "timeseries", "id": next(ids), "title": "Rate per customer (all traffic, Mbit/s, 1-min rate of the raw switch counters)",
  "datasource": PROM, "gridPos": {"x": 0, "y": 0, "w": 24, "h": 14},
  "targets": [tgt(f"sum by (tenant) ({rate_mbit()})")],
  "fieldConfig": {"defaults": {"unit": "Mbits", "decimals": 1, "min": 0,
                               "custom": {"lineWidth": 2, "fillOpacity": 8, "showPoints": "never", "axisSoftMin": 0}},
                  "overrides": colours()},
  "options": {"legend": {"displayMode": "table", "placement": "right", "calcs": ["mean", "max"], "width": 330},
              "tooltip": {"mode": "multi", "sort": "desc"}}},
 {"type": "table", "id": next(ids), "title": "Volume per customer in the range (MB = 10^6 bytes, counter difference end - start)",
  "datasource": PROM, "gridPos": {"x": 0, "y": 14, "w": 14, "h": 12},
  "targets": [tgt(f'sum by (tenant) ({VEW}) / 1e6', instant=True, ref="EW", fmt="table"),
              tgt(f'sum by (tenant) ({VNS}) / 1e6', instant=True, ref="NS", fmt="table"),
              tgt(f'sum by (tenant) ({VALL}) / 1e6', instant=True, ref="ALL", fmt="table"),
              tgt(f'100 * sum by (tenant) ({VALL}) / scalar(sum({VALL}))', instant=True, ref="SHARE", fmt="table")],
  "transformations": [{"id": "merge"},
                      {"id": "organize", "options": {"excludeByName": {"Time": True},
                       "renameByName": {"tenant": "Customer", "Value #EW": "East-west MB", "Value #NS": "North-south MB",
                                        "Value #ALL": "Total MB", "Value #SHARE": "Share of all traffic"},
                       "indexByName": {"tenant": 0, "Value #EW": 1, "Value #NS": 2, "Value #ALL": 3, "Value #SHARE": 4}}}],
  "fieldConfig": {"defaults": {"decimals": 1, "custom": {"align": "right", "cellOptions": {"type": "auto"}}},
                  "overrides": [{"matcher": {"id": "byName", "options": "Customer"}, "properties": [
                                   {"id": "custom.cellOptions", "value": {"type": "color-text"}}, {"id": "custom.align", "value": "left"},
                                   {"id": "mappings", "value": [{"type": "value", "options": {t: {"color": c, "index": k}
                                                                for k, (t, c) in enumerate(TENANT.items())}}]}]},
                                {"matcher": {"id": "byName", "options": "Share of all traffic"}, "properties": [
                                   {"id": "unit", "value": "percent"}, {"id": "custom.cellOptions", "value": {"type": "gauge", "mode": "basic", "valueDisplayMode": "text"}},
                                   {"id": "min", "value": 0}, {"id": "max", "value": 100}, {"id": "color", "value": {"mode": "fixed", "fixedColor": "#8b979d"}}]}]},
  "options": {"showHeader": True, "cellHeight": "lg", "footer": {"show": False}, "sortBy": [{"displayName": "Customer", "desc": False}]}},
 {"type": "bargauge", "id": next(ids), "title": "North-south share per customer (bytes to/from the internet ÷ all bytes of the customer)",
  "datasource": PROM, "gridPos": {"x": 14, "y": 14, "w": 10, "h": 12},
  "targets": [tgt(f'100 * sum by (tenant) ({VNS}) / sum by (tenant) ({VALL})', instant=True)],
  "fieldConfig": {"defaults": {"unit": "percent", "decimals": 1, "min": 0, "max": 100}, "overrides": colours()},
  "options": {"orientation": "horizontal", "displayMode": "basic", "showUnfilled": True, "valueMode": "color",
              "namePlacement": "top", "sizing": "auto", "minVizHeight": 40, "reduceOptions": {"calcs": ["lastNotNull"], "values": False}}},
]
dash = {"uid": "ztf-pro-kunde", "title": "Zero to Fabric · Pro Kunde (per customer)", "tags": ["zero-to-fabric", "phase10"],
        "timezone": "utc", "schemaVersion": 41, "refresh": "", "graphTooltip": 1, "editable": False,
        "time": {"from": "now-60m", "to": "now"}, "panels": panels}
out = pathlib.Path(__file__).parent / "dashboards" / "tenants.json"
out.write_text(json.dumps(dash, indent=1) + "\n")
print(f"wrote {out.relative_to(out.parents[3])}")
