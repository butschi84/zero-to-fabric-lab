#!/usr/bin/env python3
"""Turn profiles.env into one schedule per iperf3 flow: lines "offset duration mbit_per_stream".
usage: schedule.py profiles.env outdir   (writes <flow>.sched and flows.txt: flow src dst port streams)"""
import random, sys, pathlib
env = {}
for line in open(sys.argv[1]):
    line = line.split("#", 1)[0].strip()
    if "=" in line:
        k, v = line.split("=", 1); env[k] = v.strip().strip('"')
f = lambda k: float(env[k]); i = lambda k: int(env[k])
out = pathlib.Path(sys.argv[2]); out.mkdir(parents=True, exist_ok=True)
run = i("RUN_S"); rnd = random.Random(i("SEED"))
INET, flows = "198.51.100.10", []

def segments(base, burst, starts, length):
    """[(offset, duration, total_mbit)] covering 0..run, bursts at `starts`."""
    seg, t = [], 0
    for s in sorted(starts):
        if s > t: seg.append((t, s - t, base))
        seg.append((s, length, burst)); t = s + length
    if t < run: seg.append((t, run - t, base))
    return seg

def flow(name, src, dst, port, streams, seg):
    flows.append(f"{name} {src} {dst} {port} {streams}")
    (out / f"{name}.sched").write_text("".join(f"{o} {d} {r:.3f}\n" for o, d, r in seg))

# cust-a: one iperf3 per stream, so each stream keeps its own seeded rate
for k in range(i("A_EW_STREAMS") + i("A_NS_STREAMS")):
    ns = k >= i("A_EW_STREAMS")
    r = f("A_STREAM_MBIT") * (1 + rnd.uniform(-0.1, 0.1))
    flow(f"a-{'ns' if ns else 'ew'}{k:02d}", "a-vm1", INET if ns else "10.0.0.20", 5301 + k, 1, [(0, run, r)])
# cust-b
bs = [int(x) for x in env["B_BURSTS"].split()]
for part, pct, streams, dst, port in (("ew", 100 - f("B_NS_PCT"), i("B_EW_STREAMS"), "10.0.0.20", 5401), ("ns", f("B_NS_PCT"), 1, INET, 5402)):
    flow(f"b-{part}", "b-vm1", dst, port, streams,
         [(o, d, r * pct / 100 / streams) for o, d, r in segments(f("B_BASE_MBIT"), f("B_BURST_MBIT"), bs, i("B_BURST_S"))])
# cust-c
cs = list(range(i("C_BURST_FIRST_S"), run - i("C_BURST_S") + 1, i("C_BURST_EVERY_S")))
for part, pct, dst, port in (("ew", 100 - f("C_NS_PCT"), "10.0.0.20", 5501), ("ns", f("C_NS_PCT"), INET, 5502)):
    flow(f"c-{part}", "c-vm1", dst, port, 1,
         [(o, d, r * pct / 100) for o, d, r in segments(f("C_BASE_MBIT"), f("C_BURST_MBIT"), cs, i("C_BURST_S"))])
(out / "flows.txt").write_text("\n".join(flows) + "\n")
