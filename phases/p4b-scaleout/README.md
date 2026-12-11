# Phase 4b — scale-out of one VIP: two HAProxy nodes, BGP, ECMP

**Shows:** the advanced form of load balancing from phase 4. There, HAProxy
runs active/passive behind a VRRP VIP. Here **both** HAProxy nodes are active
for the **same** VIP `10.9.200.10`:

- `lb1` (leaf2, rack A) and `lb2` (leaf3, rack B) each hold `10.9.200.10/32`
  on `lo` and announce it by eBGP to the anycast gateway of their leaf
  (AS 65421 / 65422 to the leaf AS, VRF `shared`). The leafs export it as an
  EVPN Type-5 route, so leaf1 (clients) installs **two next hops** (leaf2 and
  leaf3) and hashes each flow to one of them (ECMP, 5-tuple).
- The route exists only while HAProxy is healthy: `/vip-health.sh` asks
  HAProxy's own `/healthz` (`monitor-uri`, 503 when no backend is up) every
  0.5 s and removes `network 10.9.200.10/32` after 2 failures, adds it back
  after 2 successes. `touch /run/drain` withdraws it on purpose (maintenance).
- Both nodes balance over the same three web servers `srv1` (leaf2), `srv2`,
  `srv3` (leaf3), with identical server lists: port 80 round robin with
  cookie persistence (`cookie SERVERID insert`), port 81 `balance source` +
  `hash-type consistent`. HAProxy adds `X-LB: <node>` to every answer and the
  server answers with its name, so each response shows both hops.

**BGP speaker: FRR.** It is already in the lab's `ztf-frr` image and is the
same daemon the anycast servers in phase 4 use, so no new image or language;
`vtysh` makes the health script a few lines of shell. ExaBGP (built-in health
checks) or BIRD would work as well; GoBGP adds a gRPC API we do not need here.

**Used by:** article 5, advanced section ("variant 1: scale-out"). Shots
P4b-01..P4b-06.

```
             spine1    spine2            (EVPN route reflectors)
           /    |    X    |    \
      leaf1         leaf2          leaf3
   corp1 corp2    srv1  lb1     srv2 srv3 lb2
                       \__ VLAN 901, VRF shared __/
          lb1 and lb2: 10.9.200.10/32 on lo, eBGP to their leaf, HAProxy
```

## Run

```sh
make deploy   PHASE=p4b-scaleout
make evidence PHASE=p4b-scaleout   # ~6 min; stops/drains lb1 and lb2 and restores them
make destroy  PHASE=p4b-scaleout
```

## Evidence (`evidence/p4b-scaleout/`, run 2026-12-11 11:58-12:03 UTC)

| Shot | Content |
|---|---|
| P4b-01 | the VIP on leaf1 with two VTEP next hops (ECMP), two Type-5 routes on spine1 (RD per leaf), leaf2: lb1's route active, leaf3's copy inactive, what lb1/lb2 advertise |
| P4b-02 | 100 requests per client: per node and per backend (`scaleout_distribution.csv`) |
| P4b-03 | HAProxy fails on lb1, route withdrawn by the health script: 3 runs "killed", 1 run "backends unreachable" (`scaleout_failover.csv`) |
| P4b-04 | graceful drain of lb1: short requests and keep-alive connections (`scaleout_drain_rehash.csv`) |
| P4b-05 | rehash: lb2 comes back while long connections run on lb1, 3 runs (`scaleout_drain_rehash.csv`) |
| P4b-06 | stickiness across nodes: cookie and consistent source hash (`scaleout_stickiness.csv`) |

`raw/` holds every probe as JSON (one row per request with wall-clock time,
node and backend) and the route polls of leaf1 and spine1 (`*-poll/`). All
times come from the lab containers, which share one clock (Docker VM). The
route polls call `sr_cli` in a loop, one sample every ~0.9-1 s, so those
times have about 1 s resolution. No topology graph PNG was taken for 4b
(`topology.clab.mermaid` / `.dot` are exported); the graph is the one of
phase 4 (P4-06) plus BGP sessions on lb1/lb2 instead of srv1-3.

## Results

**ECMP (P4b-01).** leaf1 installs `10.9.200.10/32` with next hops leaf2 and
leaf3; spine1 reflects two Type-5 routes (RD 10.255.0.12:9 and
10.255.0.13:9). leaf2 keeps leaf3's copy as an inactive backup route; that
backup matters below.

**Distribution (P4b-02).** Per backend it is even: every client got 32-34
answers per server (each node round-robins on its own). Per node it is
**not** even with 100 flows: corp1 29 lb1 / 71 lb2, corp2 55 / 45. The fabric
hashes each new TCP connection (5-tuple, source port changes); 100 flows are
a small sample. The two earlier runs of the same script during setup (same
day, not kept as evidence) gave corp1 49/51, corp2 14/86 and 36/64, 61/39. ECMP balances flows, not load, and needs
many flows to even out.

**Health-check withdrawal (P4b-03).** `pkill haproxy` on lb1, clients open a
new connection every 50 ms (corp1 and corp2 together ~40 per second):

| Run | Failed requests | Route withdrawn by lb1 after | Last failure after | spine1 down to 1 route | leaf1 down to 1 next hop |
|---|---|---|---|---|---|
| 1 | 24 of 556 (+1 timeout 2.9 s **before** the event, unrelated, host load) | 0.78 s | 0.78 s | 1.9 s | 8.0 s |
| 2 | 22 of 603 | 0.79 s | 0.81 s | 5.2 s | 5.7 s |
| 3 | 16 of 616 | 0.75 s | 0.77 s | 2.6 s | 8.6 s |
| B: backends unreachable | 18 of 528 (10 x HTTP 503, 8 timeouts) | 2.59 s | 2.62 s | 6.0 s | 10.6 s |

- Failures are "connection refused" for the flows hashed to lb1 (the VIP is
  still on its `lo`, HAProxy gone) and they **stop the moment lb1 withdraws**
  (~0.8 s = 2 failed checks, 0.5 s apart), not when leaf1 converges 5-9 s
  later. Our reading (from P4b-01 and these timings, not captured hop by
  hop): leaf2 loses its local route and its backup
  (leaf3's Type-5, P4b-01) becomes active, so traffic leaf1 still sends to
  leaf2 is routed on to leaf3 and lb2 (hairpin through the fabric). After the
  event every answer came from lb2.
- **Withdrawal time is set by the health check**, not by BGP: 2 x 0.5 s here.
  Variant B takes longer (2.6 s) because HAProxy first needs its own backend
  checks to fail (`inter 1s fall 2`) before `/healthz` returns 503.
- Fabric convergence (spine1 / leaf1 route gone) took 1.9-6.0 s and 5.7-10.6 s
  on a heavily loaded emulation host (load average 80-110 on the Mac when
  the session started).
  We did not decompose it further; on hardware expect far less. It did not
  cost requests here because of the leaf2 backup route.
- Not tested here: a hung node (`docker pause`), where the route goes only
  when the BGP hold time expires (9 s with FRR datacenter defaults). Phase 4
  measured that case for the anycast servers (P4-04 B: requests to the hung
  node failed for ~5 s); BFD would shorten it.
- On boot, the health script announced, withdrew 1.2 s later (HAProxy's
  backend checks failed until the web servers were up), and announced again
  once they were healthy. The route only exists when the node can serve.

**Graceful drain (P4b-04).** `touch /run/drain` on lb1 (route withdrawn after
0.30 s), HAProxy stopped 7.2 s later:

- Short requests (new connection each): **742 of 742 answered, 0 failed**,
  also across the HAProxy stop. 4 requests still reached lb1 after the drain
  flag, then all went to lb2.
- Keep-alive connections: of 10 open on lb1, **all 10 were reset** 0.38-0.83 s
  after the drain flag, i.e. as soon as leaf2 rerouted towards lb2 (lb2 owns
  the VIP but has no state for these TCP connections and answers RST). The 10
  on lb2 were untouched. So in a pure L3 ECMP design, "withdraw first, then
  stop" gives zero failures for short requests but does **not** let existing
  long connections finish on the drained node: withdrawing the route moves
  their packets. BGP graceful-shutdown (lower preference instead of withdraw)
  would have the same effect with ECMP, because the path leaves the ECMP set
  either way. Long-lived clients need to reconnect (or retry idempotent
  requests); HTTP keep-alive clients usually do so transparently on the next
  request, a WebSocket or a long download does not.
- The order still matters: stopping HAProxy first would have refused new
  connections for the ~0.8 s the health check needs (see P4b-03).

**Rehash (P4b-05).** lb2 drained, 20 keep-alive connections (10 per client)
all on lb1; then lb2 announces again (after 0.7-1.0 s) and leaf1's ECMP set
grows from 1 to 2:

| Run | Connections reset | When (after lb2's announcement) | leaf1 has 2 next hops after |
|---|---|---|---|
| 1 | 5 of 20 | 7.3 s | 8.1 s |
| 2 | 10 of 20 | 5.6 s | 6.5 s |
| 3 | 10 of 20 | 4.1 s | 5.0 s |

Adding a node **breaks existing connections**: every connection whose hash
now points to leaf3 lands on lb2, which has no state and resets it. That was
a quarter to a half of them, all at one instant, the moment leaf1 installed
the second next hop (the poll sees it up to ~1 s later). New connections are
fine and spread over both nodes. SR Linux was left at its default hashing; we
did not test resilient hashing (which keeps flows on removal of a next hop,
not on addition) or a stateful/consistent-hash L4 layer in front (Maglev-
style), which is what avoids this at larger scale.

**Stickiness across nodes (P4b-06).**

- Cookie (`cookie SERVERID insert`): corp1 got `SERVERID=s2` and then 40
  requests went 16 via lb1 and 24 via lb2, **all 40 to srv2**; corp2 likewise
  (26 lb1 / 14 lb2, all srv2). Works because both nodes use the same cookie
  values per server; no state is shared between the nodes.
- `balance source` + `hash-type consistent`, same server list and weights on
  both nodes: five source addresses, 20 requests each, every source always
  reached the same backend regardless of node (10.1.1.11 -> srv2 via lb1 8x and
  lb2 12x, 10.1.1.21 -> srv1, 10.1.1.22 -> srv3, 10.1.1.23 -> srv2, 10.1.1.12
  -> srv2). This holds only while both nodes see the same servers as up; if
  their health checks disagree, the mapping can differ for a while.

## Findings / deviations

- Same `preference ebgp 100` as phase 4 in VRF shared, so each leaf prefers
  its local balancer's route over the other leaf's Type-5 copy; the copy stays
  as backup (that is what absorbs the withdrawal on leaf2).
- The health script runs `curl` against the node's own VIP. It checks
  HAProxy and (via `monitor fail if { nbsrv(pool) lt 1 }`) that at least one
  backend is up, not the network path to the clients.
- RAM: 5 SR Linux nodes, ~6.7 GiB for all containers (`memory.txt`).
