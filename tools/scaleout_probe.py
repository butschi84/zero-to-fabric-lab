#!/usr/bin/env python3
"""HTTP client for the scale-out tests (phase 4b). Runs inside a lab client.
Every answer carries the balancer node (header X-LB, set by HAProxy) and the
backend (body: "<server> <MAC>"). Prints one JSON object.

usage: python3 - MODE ARGS... < scaleout_probe.py
  dist URL N [SRC,...]          N requests per source address, new TCP connection each
  probe URL DUR IVL TMO         a new connection every IVL s for DUR s; every request logged
                                with its wall-clock time (the containers share one clock)
  keepalive URL K DUR IVL [balanced]
                                K persistent connections, one request on each every IVL s;
                                a connection that fails is recorded once and not reopened.
                                balanced: keep opening until K/2 sit on each of lb1 and lb2
  sticky URL N                  first request without cookie, then N requests (new connection
                                each) sending the SERVERID cookie it got
"""
import http.client, json, sys, time, urllib.parse


def one(url, src=None, cookie=None, tmo=1.0):
    u = urllib.parse.urlsplit(url)
    c = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=tmo,
                                   source_address=(src, 0) if src else None)
    try:
        c.request("GET", u.path or "/", headers={"Cookie": cookie} if cookie else {})
        r = c.getresponse()
        body = r.read().decode().split()
        srv = (body[0] if body else None) if r.status == 200 else f"HTTP{r.status}"
        return r.getheader("X-LB"), srv, r.getheader("Set-Cookie")
    finally:
        c.close()


def count(rows):
    out = {}
    for k in rows:
        out[k] = out.get(k, 0) + 1
    return {f"{a}|{b}": n for (a, b), n in sorted(out.items(), key=lambda x: str(x[0]))}


mode, args = sys.argv[1], sys.argv[2:]
if mode == "dist":
    url, n = args[0], int(args[1])
    srcs = args[2].split(",") if len(args) > 2 else [None]
    res = {}
    for s in srcs:
        rows = []
        for _ in range(n):
            try:
                lb, srv, _ = one(url, s)
            except (OSError, http.client.HTTPException):
                lb, srv = "FAILED", "-"
            rows.append((lb, srv))
        res[s or "default"] = count(rows)
    print(json.dumps({"mode": mode, "url": url, "n": n, "per_source": res}))

elif mode == "probe":
    url, dur, ivl, tmo = args[0], float(args[1]), float(args[2]), float(args[3])
    t0 = time.time(); log = []
    while (now := time.time()) - t0 < dur:
        try:
            lb, srv, _ = one(url, tmo=tmo)
        except (OSError, http.client.HTTPException) as e:
            lb, srv = None, type(e).__name__
        log.append([round(now, 3), lb, srv])
        time.sleep(max(0.0, ivl - (time.time() - now)))
    print(json.dumps({"mode": mode, "url": url, "t0": t0, "log": log}))

elif mode == "keepalive":
    url, k, dur, ivl = args[0], int(args[1]), float(args[2]), float(args[3])
    u = urllib.parse.urlsplit(url)
    balanced = len(args) > 4 and args[4] == "balanced"
    conns, per, tries = [], {}, 0
    while len(conns) < k and tries < 20 * k:
        tries += 1
        c = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=1.0)
        s = {"c": c, "first_lb": None, "requests": 0, "broken_at": None, "error": None}
        if balanced:   # first request now, to learn which node the fabric hashed this connection to
            try:
                c.request("GET", "/"); r = c.getresponse(); r.read()
                s["first_lb"], s["requests"] = r.getheader("X-LB"), 1
            except (OSError, http.client.HTTPException):
                c.close(); continue
            if per.get(s["first_lb"], 0) >= k // 2:
                c.close(); continue
            per[s["first_lb"]] = per.get(s["first_lb"], 0) + 1
        conns.append(s)
    t0 = time.time()
    while (now := time.time()) - t0 < dur:
        for s in conns:
            if s["broken_at"]:
                continue
            try:
                s["c"].request("GET", "/")
                r = s["c"].getresponse(); r.read()
                lb = r.getheader("X-LB")
                if r.status != 200:
                    raise http.client.HTTPException(f"HTTP{r.status}")
                if s["first_lb"] is None:
                    s["first_lb"] = lb
                elif lb != s["first_lb"]:   # cannot happen on one TCP connection; recorded if it does
                    s["error"] = f"lb changed to {lb}"
                if r.getheader("Connection", "").lower() == "close":
                    s["broken_at"], s["error"] = round(time.time(), 3), "server sent Connection: close"
                s["requests"] += 1
            except (OSError, http.client.HTTPException) as e:
                s["broken_at"], s["error"] = round(time.time(), 3), str(e) if isinstance(e, http.client.HTTPException) and str(e) else type(e).__name__
        time.sleep(max(0.0, ivl - (time.time() - now)))
    print(json.dumps({"mode": mode, "url": url, "t0": t0, "t_end": time.time(), "attempts": tries,
                      "conns": [{k2: v for k2, v in s.items() if k2 != "c"} for s in conns]}))

elif mode == "sticky":
    url, n = args[0], int(args[1])
    lb0, srv0, setc = one(url)
    cookie = setc.split(";")[0] if setc else None
    rows = []
    for _ in range(n):
        try:
            lb, srv, _ = one(url, cookie=cookie)
        except (OSError, http.client.HTTPException):
            lb, srv = "FAILED", "-"
        rows.append((lb, srv))
    print(json.dumps({"mode": mode, "url": url, "first": [lb0, srv0], "cookie": cookie, "n": n, "counts": count(rows)}))
