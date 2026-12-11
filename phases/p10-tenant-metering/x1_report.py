#!/usr/bin/env python3
"""X1 numbers and P10-02 from Prometheus and Grafana (called by x1.sh).
usage: x1_report.py <evidence-dir> <T0> <T1> <profiles-file-name>

Truth = the raw gNMI sub-interface counters in Prometheus, read at T0 and at T1.
The dashboard's numbers are fetched from Grafana itself (/api/ds/query, the panel
queries of dashboards/tenants.json over the same window) and compared byte for byte.
Writes P10-02-promql-and-counters.txt (<= 30 lines), X1-numbers.txt and raw/."""
import csv, json, pathlib, sys, time, urllib.parse, urllib.request

OUT, T0, T1, PROFILES = pathlib.Path(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
RAW = OUT / "raw"; RAW.mkdir(parents=True, exist_ok=True)
PROM, GRAF = "http://127.0.0.1:19090", "http://127.0.0.1:13000"
DASH = pathlib.Path(__file__).parent / "obs/grafana/dashboards/tenants.json"
sys.path.insert(0, str(pathlib.Path(__file__).parent / "obs"))
from tenant_plan import TENANTS as TEN, counters
iso = lambda t: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))


def prom(path, **q):
    with urllib.request.urlopen(f"{PROM}{path}?{urllib.parse.urlencode(q)}") as r:
        d = json.load(r)
    assert d["status"] == "success", d
    return d["data"]["result"]


def graf(queries, instant, max_points=1500):
    body = {"from": str(T0 * 1000), "to": str(T1 * 1000),
            "queries": [dict(q, datasource={"uid": "prom", "type": "prometheus"}, instant=instant, range=not instant,
                             maxDataPoints=max_points, intervalMs=10000) for q in queries]}
    req = urllib.request.Request(f"{GRAF}/api/ds/query", json.dumps(body).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(req) as r:
        return json.load(r)


def frames(res):
    """{refId: [(labels, [times], [values])]} from a Grafana data-frame response"""
    out = {}
    for ref, r in res["results"].items():
        for f in r.get("frames", []):
            fl = f["schema"]["fields"]
            if len(fl) < 2:
                continue
            out.setdefault(ref, []).append((fl[1].get("labels", {}), f["data"]["values"][0], f["data"]["values"][1]))
    return out


# ---- 1. raw counters at T0 and T1 (the truth), every series
SEL = {(t, k): q for t in TEN for k, q in counters(t).items()}
val, rows = {}, []
for (t, k), sel in SEL.items():
    for at in (T0, T1):
        res = prom("/api/v1/query", query=sel, time=at)
        assert res, f"no data for {sel} at {iso(at)}"
        for r in res:
            m = r["metric"]
            rows.append([t, k, iso(at), m["source"], m["interface_name"], m["subinterface_index"], r["value"][1]])
        val[(t, k, at)] = sum(float(r["value"][1]) for r in res)
with open(RAW / "X1-counters-start-end.csv", "w", newline="") as f:
    w = csv.writer(f); w.writerow(["tenant", "counter", "time_utc", "source", "interface", "subinterface", "octets"]); w.writerows(rows)
d = {(t, k): val[(t, k, T1)] - val[(t, k, T0)] for (t, k) in SEL}
vol = {}
for t in TEN:
    ew, no, ni = d[(t, "access_in")] - d[(t, "irb_in")], d[(t, "ns_out")], d[(t, "ns_in")]
    vol[t] = dict(ew=ew, ns_out=no, ns_in=ni, ns=no + ni, total=ew + no + ni)
grand = sum(v["total"] for v in vol.values())

# ---- 2. 10-s raw series and 1-min bins
def series(expr, name):
    res = prom("/api/v1/query_range", query=expr, start=T0, end=T1, step=10)
    with open(RAW / name, "w", newline="") as f:
        w = csv.writer(f); keys = sorted({k for r in res for k in r["metric"]})
        w.writerow(["time_utc", "unix"] + keys + ["value"])
        for r in res:
            for ts, v in r["values"]:
                w.writerow([iso(int(ts)), int(ts)] + [r["metric"].get(k, "") for k in keys] + [v])
    return res
series('{__name__=~"srl_interface_subinterface_statistics_(in|out)_octets",source=~"leaf.|border1"}', "X1-counters-10s.csv")
tb = series("tenant_bytes_total", "X1-tenant-bytes-10s.csv")
with open(RAW / "X1-tenant-bytes-1min.csv", "w", newline="") as f:
    w = csv.writer(f); w.writerow(["minute_start_utc", "tenant", "scope", "direction", "bytes"])
    for r in tb:
        pts = {int(ts): float(v) for ts, v in r["values"]}
        for s in range(T0, T1, 60):
            if s in pts and s + 60 in pts:
                m = r["metric"]; w.writerow([iso(s), m["tenant"], m["scope"], m["direction"], int(pts[s + 60] - pts[s])])

# ---- 3. the dashboard's own numbers, from Grafana (panel queries as in tenants.json)
dash = json.loads(DASH.read_text()); panel = {p["type"]: p for p in dash["panels"]}
gres = {}
for typ in ("timeseries", "table", "bargauge"):
    p = panel[typ]; qs = [{"refId": q["refId"], "expr": q["expr"], "legendFormat": q.get("legendFormat", "")} for q in p["targets"]]
    gres[typ] = graf(qs, instant=(typ != "timeseries"))
    (RAW / f"X1-grafana-panel-{p['id']}-{typ}.json").write_text(json.dumps({"panel": p["title"], "window": [iso(T0), iso(T1)],
                                                                             "queries": qs, "response": gres[typ]}, indent=1))
rate = {lab["tenant"]: (ts, vs) for lab, ts, vs in frames(gres["timeseries"])["A"]}
tab = {ref: {lab["tenant"]: vs[0] for lab, _, vs in fr} for ref, fr in frames(gres["table"]).items()}
nsshare = {lab["tenant"]: vs[0] for lab, _, vs in frames(gres["bargauge"])["A"]}

# ---- 4. compare and report
def same(a, b):
    return abs(a - b) <= max(1e-9 * abs(b), 1e-6)
checks, summary = [], []
for t, v in vol.items():
    ok = same(tab["EW"][t] * 1e6, v["ew"]) and same(tab["NS"][t] * 1e6, v["ns"]) and same(tab["ALL"][t] * 1e6, v["total"])
    ok = ok and same(tab["SHARE"][t], 100 * v["total"] / grand) and same(nsshare[t], 100 * v["ns"] / v["total"])
    checks.append(ok)
    vs = [x for x in rate[t][1] if x is not None]
    summary.append(dict(tenant=t, ew_mb=v["ew"] / 1e6, ns_out_mb=v["ns_out"] / 1e6, ns_in_mb=v["ns_in"] / 1e6, ns_mb=v["ns"] / 1e6,
                        total_mb=v["total"] / 1e6, share_pct=100 * v["total"] / grand, ns_share_pct=100 * v["ns"] / v["total"],
                        mean_mbit=v["total"] * 8 / (T1 - T0) / 1e6, max_mbit_1min=max(vs),
                        dash_ew_mb=tab["EW"][t], dash_ns_mb=tab["NS"][t], dash_total_mb=tab["ALL"][t], match=ok))
with open(RAW / "X1-summary.csv", "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=list(summary[0])); w.writeheader()
    for s in summary:
        w.writerow({k: (f"{x:.6f}" if isinstance(x, float) else x) for k, x in s.items()})

L = [f"# P10-02 · prometheus · {iso(int(time.time()))}",
     f"window {iso(T0)} .. {iso(T1)} ({T1 - T0} s); gNMI sub-interface counters (frame bytes without FCS)",
     "raw PromQL, each read at T0 and at T1 (instant query); volume = end - start.  S = srl_interface_subinterface_statistics",
     '  NO = S_out_octets{source="border1",interface_name="ethernet-1/1",subinterface_index="<t>"}',
     '  NI = S_in_octets{source="border1",interface_name="ethernet-1/1",subinterface_index="<t>"}',
     '  AC = sum(S_in_octets{source=~"leaf.",interface_name="ethernet-1/<p>",subinterface_index="0"})',
     '  IR = sum(S_in_octets{source=~"leaf.",interface_name="irb0",subinterface_index="<vlan>"})',
     "  cust-a/b/c: t = 11/12/13, p = 1/2/3, vlan = 1101/1201/1301;  east-west = AC - IR,  north-south = NO + NI",
     f"{'customer':9}{'ctr':4}{'start (T0)':>17}{'end (T1)':>17}{'difference':>16}",]
for t in TEN:
    for k, lab in (("access_in", "AC"), ("irb_in", "IR"), ("ns_out", "NO"), ("ns_in", "NI")):
        L.append(f"{t:9}{lab:4}{val[(t, k, T0)]:17.0f}{val[(t, k, T1)]:17.0f}{d[(t, k)]:16.0f}")
L.append(f"{'customer':9}{'east-west MB':>14}{'dashboard':>11}{'north-south MB':>16}{'dashboard':>11}{'total MB':>11}{'dashboard':>11}  check")
for s in summary:
    L.append(f"{s['tenant']:9}{s['ew_mb']:14.3f}{s['dash_ew_mb']:11.3f}{s['ns_mb']:16.3f}{s['dash_ns_mb']:11.3f}"
             f"{s['total_mb']:11.3f}{s['dash_total_mb']:11.3f}  {'match' if s['match'] else 'MISMATCH'}")
L.append(f"dashboard = Grafana /api/ds/query of the panel queries over the same window; all {len(checks)} customers "
         + ("match to the byte" if all(checks) else "DO NOT match"))
(RAW / "X1-promql.txt").write_text("".join(f"{t} {k}: {q}\n" for (t, k), q in SEL.items()))
(OUT / "P10-02-promql-and-counters.txt").write_text("\n".join(L) + "\n")
assert len(L) <= 30 and max(map(len, L)) <= 120, (len(L), max(map(len, L)))

N = [f"X1 · counters per customer · {iso(T0)} .. {iso(T1)} ({(T1 - T0) // 60} min), profiles {PROFILES}",
     "method: gNMI sub-interface octet counters (10 s), volume = counter difference end - start, MB = 10^6 bytes;",
     "        rate = rate() of the raw counters [1m] (all scopes), mean = volume * 8 / window, max = highest 1-min rate",
     f"{'customer':9}{'EW MB':>10}{'NS out':>9}{'NS in':>8}{'NS MB':>9}{'total MB':>10}{'share':>8}{'NS share':>10}{'mean Mbit/s':>13}{'max Mbit/s':>12}"]
for s in summary:
    N.append(f"{s['tenant']:9}{s['ew_mb']:10.1f}{s['ns_out_mb']:9.1f}{s['ns_in_mb']:8.1f}{s['ns_mb']:9.1f}{s['total_mb']:10.1f}"
             f"{s['share_pct']:7.1f}%{s['ns_share_pct']:9.1f}%{s['mean_mbit']:13.2f}{s['max_mbit_1min']:12.2f}")
N.append(f"{'all':9}{sum(s['ew_mb'] for s in summary):10.1f}{'':17}{sum(s['ns_mb'] for s in summary):9.1f}{grand / 1e6:10.1f}")
N.append("counter difference = dashboard: " + ("yes, every value, to the byte" if all(checks) else "NO (see P10-02)"))
(OUT / "X1-numbers.txt").write_text("\n".join(N) + "\n")
print("\n".join(N))
