#!/usr/bin/env python3
"""Highest 1-min rate per customer from the raw counter export, not from a recording rule.
usage: x1_maxrate.py <raw-dir> <T0> <T1>   -> prints a table, writes <raw-dir>/X1-max-rate-raw.csv
Method: customer bytes (tenant_plan: access in - IRB in + border out + border in) on the 10-s grid of
X1-counters-10s.csv; rate = (bytes(t + 60 s) - bytes(t)) * 8 / 60, t sliding in 10-s steps; max over the run."""
import collections, csv, pathlib, sys, time
sys.path.insert(0, str(pathlib.Path(__file__).parent / "obs"))
from tenant_plan import TENANTS
raw, T0, T1 = pathlib.Path(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3])
S = collections.defaultdict(dict)
for r in csv.DictReader(open(raw / "X1-counters-10s.csv")):
    S[(r["__name__"].split("_")[-2], r["source"], r["interface_name"], r["subinterface_index"])][int(r["unix"])] = float(r["value"])
def g(d, src, iface, sub, t):
    return sum(v[t] for k, v in S.items() if k[0] == d and k[1].startswith(src) and k[2] == iface and k[3] == sub)
def total(tn, t):
    port, vlan, sub = TENANTS[tn]
    return (g("in", "leaf", port, "0", t) - g("in", "leaf", "irb0", str(vlan), t)
            + g("out", "border1", "ethernet-1/1", str(sub), t) + g("in", "border1", "ethernet-1/1", str(sub), t))
rows = []
for tn in TENANTS:
    m, at = max(((total(tn, t + 60) - total(tn, t)) * 8 / 60 / 1e6, t) for t in range(T0, T1 - 59, 10))
    rows.append([tn, f"{m:.2f}", time.strftime("%H:%M:%S", time.gmtime(at)), time.strftime("%H:%M:%S", time.gmtime(at + 60))])
with open(raw / "X1-max-rate-raw.csv", "w", newline="") as f:
    w = csv.writer(f); w.writerow(["tenant", "max_mbit_1min", "window_start_utc", "window_end_utc"]); w.writerows(rows)
for r in rows: print(*r)
