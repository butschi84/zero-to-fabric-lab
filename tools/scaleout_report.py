#!/usr/bin/env python3
"""Summaries for the phase 4b scale-out evidence (reads tools/scaleout_probe.py JSON).
All times are wall-clock seconds from the lab containers, which share one clock.

  events  EVENT_T POLL_DIR WANT [MARK=T ...] PROBE.json...  failover/drain summary, one 'csv:' line;
          POLL_DIR has leaf1.log and spine1.log ('epoch count'); WANT = next-hop count to wait for
  ka      EVENT_T KA.json...                            keep-alive connections: per node, broken when
"""
import json, sys


def load(paths):
    return [json.load(open(p)) for p in paths]


def first_after(poll, t, want):
    """first leaf1 poll at/after t whose next-hop count == want (poll = 'epoch count' lines)."""
    for line in open(poll):
        ts, n = line.split()
        if float(ts) >= t and int(n) == want:
            return float(ts)
    return None


cmd = sys.argv[1]
if cmd == "events":
    ev, poll, want = float(sys.argv[2]), sys.argv[3], int(sys.argv[4])
    marks, files = {}, []
    for a in sys.argv[5:]:
        if "=" in a:
            k, v = a.split("="); marks[k] = float(v) if v else None
        else:
            files.append(a)
    log = [row for d in load(files) for row in d["log"]]
    log.sort(key=lambda r: r[0])
    fails = [t for t, lb, srv in log if not (srv or "").startswith("srv")]
    after = [(t, lb, srv) for t, lb, srv in log if t >= ev]
    def per_lb(rows):
        c = {}
        for t, lb, srv in rows:
            if (srv or "").startswith("srv"):
                c[lb] = c.get(lb, 0) + 1
        return " ".join(f"{k}={v}" for k, v in sorted(c.items())) or "-"
    kinds = {}
    for t, lb, srv in log:
        if not (srv or "").startswith("srv"):
            kinds[srv] = kinds.get(srv, 0) + 1
    one = first_after(f"{poll}/leaf1.log", ev, want)
    sp = first_after(f"{poll}/spine1.log", ev, want)
    rel = lambda t: f"{t - ev:.2f}" if t is not None else "n/a"
    m = " ".join(f"{k}_after_s={rel(v)}" for k, v in marks.items())
    print(f"requests={len(log)} ok={len(log) - len(fails)} failed={len(fails)} "
          f"first_fail_s={rel(fails[0]) if fails else '-'} last_fail_s={rel(fails[-1]) if fails else '-'}")
    print(f"{m}")
    print(f"seen with {want} route(s): spine1 (Type-5) after {rel(sp)} s, leaf1 (next hops) after {rel(one)} s (polled, ~1 s steps)")
    print(f"answered before event: {per_lb([r for r in log if r[0] < ev])}")
    print(f"answered after event:  {per_lb(after)}")
    print(f"failure kinds: {' '.join(f'{k}={v}' for k, v in sorted(kinds.items())) or '-'}")
    print(f"csv:{len(log)},{len(log) - len(fails)},{len(fails)},{rel(fails[0]) if fails else ''},"
          f"{rel(fails[-1]) if fails else ''},{','.join(rel(v) for v in marks.values())},{rel(sp)},{rel(one)}")

elif cmd == "ka":
    ev = float(sys.argv[2])
    conns = [c for d in load(sys.argv[3:]) for c in d["conns"]]
    by = {}
    for c in conns:
        b = by.setdefault(c["first_lb"], {"n": 0, "broken": [], "errors": {}})
        b["n"] += 1
        if c["broken_at"]:
            b["broken"].append(c["broken_at"] - ev)
            b["errors"][c["error"]] = b["errors"].get(c["error"], 0) + 1
    total_broken = sum(len(b["broken"]) for b in by.values())
    for lb, b in sorted(by.items(), key=lambda x: str(x[0])):
        when = f" at +{min(b['broken']):.2f}..+{max(b['broken']):.2f} s" if b["broken"] else ""
        errs = " ".join(f"{k}={v}" for k, v in b["errors"].items())
        print(f"connections on {lb}: {b['n']}, broken {len(b['broken'])}{when} {errs}".rstrip())
    print(f"csv:{len(conns)},{total_broken}")
