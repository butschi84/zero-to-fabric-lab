#!/usr/bin/env bash
# Phase 4b evidence: one VIP (10.9.200.10) announced by two HAProxy nodes (ECMP),
# distribution, health-check withdrawal, graceful drain, rehash, stickiness.
# Run after `make deploy PHASE=p4b-scaleout`. Writes evidence/p4b-scaleout/. ~6 min.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
LAB=ztf-p4b OUT="$HERE/../../evidence/p4b-scaleout"
source "$HERE/../../scripts/lib.sh"
rm -f "$OUT"/P4b-0[1-6]*.txt "$OUT"/P4b-0[1-6]*.png "$OUT"/scaleout_*.csv; rm -rf "$OUT/raw"; mkdir -p "$OUT/raw"
LEAFS="leaf1 leaf2 leaf3"
wait_srl spine1 spine2 $LEAFS
NB="show network-instance default protocols bgp neighbor"
evpn_up() { [ "$(srl "$1" "$NB" | grep -c 'established')" -ge 4 ]; }
for l in $LEAFS; do wait_for 240 evpn_up $l; done
VIP=10.9.200.10 URL=http://10.9.200.10/ HASH=http://10.9.200.10:81/
RTS="route-table ipv4-unicast prefix $VIP/32"
nh() { srl leaf1 "show network-instance corp $RTS" | grep -c '10.255.0.1[23]/32' || true; }
two_nh() { [ "$(nh)" = 2 ]; }
one_nh() { [ "$(nh)" = 1 ]; }
wait_for 240 two_nh
cl() { local n="$1"; shift; docker exec -i "$(c "$n")" python3 - "$@" < "$REPO_ROOT/tools/scaleout_probe.py"; }
rep() { python3 "$REPO_ROOT/tools/scaleout_report.py" "$@"; }
# run a command on a node and print the node's wall-clock time just before it (all
# lab containers share the Docker VM clock, so client, balancer and leaf times compare)
at_node() { local n="$1"; shift; docker exec "$(c "$n")" python3 -c 'import sys,time,subprocess;print(f"{time.time():.3f}",flush=True);subprocess.run(sys.argv[1:])' "$@"; }
vh_time() { hx "$1" awk -v e="$3" '$2==w && $1>=e {print $1; exit}' w="$2" /var/log/vip-health.log; }
# polled in a loop inside the node (one sr_cli call ~0.9 s): leaf1 = next hops of the VIP
# in VRF corp, spine1 = Type-5 routes for the VIP it holds (one per announcing leaf)
T5="show network-instance default protocols bgp routes evpn route-type 5 summary"
poll_loop() { docker exec -d "$(c "$1")" bash -c "rm -f /tmp/nh.log; end=\$((\$(date +%s)+$2)); while [ \$(date +%s) -lt \$end ]; do n=\$(sr_cli -d '$3' | grep -c '$4'); echo \"\$(date +%s.%N) \$n\" >> /tmp/nh.log; done"; }
poll_start() { poll_loop leaf1 "$1" "show network-instance corp $RTS" '10.255.0.1[23]/32'; poll_loop spine1 "$1" "$T5" "$VIP/32"; }
poll_get() { sleep 2; mkdir -p "$1"; docker exec "$(c leaf1)" cat /tmp/nh.log > "$1/leaf1.log"; docker exec "$(c spine1)" cat /tmp/nh.log > "$1/spine1.log"; }
restore_lb() { hx "$1" rm -f /run/drain; hx "$1" iptables -F OUTPUT; pgrep_h "$1" || hx "$1" haproxy -D -f /etc/haproxy/haproxy.cfg; wait_for 90 two_nh; sleep 3; }
pgrep_h() { hx "$1" pgrep -x haproxy >/dev/null; }

# P4b-01: the same /32 from two balancers in two racks; ECMP on leaf1, two Type-5 routes on the spine
vipt() { srlt "$1" "show network-instance $2 $RTS" "Prefix,Route Type,Route Owner,Active,Next-hop (Type)" | grep -vE '^$'; }
routes() {
  echo "leaf1# show network-instance corp $RTS   (ECMP: two VTEPs)"; vipt leaf1 corp
  echo; echo "spine1# show network-instance default protocols bgp routes evpn route-type 5 summary | grep $VIP"
  printf '  %-16s %-16s %s\n' "RD" "IP prefix" "next hop (leaf VTEP)"
  srl spine1 "show network-instance default protocols bgp routes evpn route-type 5 summary" | grep "$VIP" \
    | awk -F'|' '{gsub(/ /,"");printf "  %-16s %-16s %s\n", $3, $5, $7}'
  echo; echo "leaf2# show network-instance shared $RTS   (lb1 local, leaf3's copy inactive)"; vipt leaf2 shared
  for n in lb1 lb2; do
    echo; echo "$n# vtysh -c 'show bgp ipv4 unicast neighbors 10.9.1.1 advertised-routes'"
    vtysh $n "show bgp ipv4 unicast neighbors 10.9.1.1 advertised-routes" | grep -E "$VIP" | sed 's/^ */  /'
  done
}
shot P4b-01 vip-ecmp-routes leaf1 - routes

# P4b-02: distribution, 100 requests per client (new TCP connection each), round robin on each node
for cl_ in corp1 corp2; do cl $cl_ dist $URL 100 > "$OUT/raw/p4b-02-$cl_.json"; done
python3 - "$OUT/raw/p4b-02-corp1.json" "$OUT/raw/p4b-02-corp2.json" > "$OUT/.dist" <<'PY'
import json, sys
for p, cl in zip(sys.argv[1:], ["corp1", "corp2"]):
    for k, n in json.load(open(p))["per_source"]["default"].items():
        lb, srv = k.split("|"); print(cl, lb, srv, n)
PY
{ echo "client,lb_node,server,answers_of_100"; awk '{print $1","$2","$3","$4}' "$OUT/.dist"; } > "$OUT/scaleout_distribution.csv"
dist() {
  echo "method: 100 HTTP requests per client to $VIP (new TCP connection each); X-LB header = balancer node,"
  echo "        body = backend. leaf1 hashes each flow (5-tuple) to leaf2/lb1 or leaf3/lb2; each node round robin"
  echo
  printf '%-8s %-6s %-6s %s\n' client node server answers
  awk '{printf "%-8s %-6s %-6s %s\n", $1, $2, $3, $4}' "$OUT/.dist"
  echo
  echo "per node:    $(awk '{a[$1" "$2]+=$4} END{for(k in a) print k"="a[k]}' "$OUT/.dist" | sort | paste -sd' ' -)"
  echo "per backend: $(awk '{a[$1" "$3]+=$4} END{for(k in a) print k"="a[k]}' "$OUT/.dist" | sort | paste -sd' ' -)"
}
shot P4b-02 distribution-100-requests corp1 - dist
rm -f "$OUT/.dist"

# P4b-03: HAProxy fails on lb1 -> /vip-health.sh withdraws the route -> everything on lb2.
# Variant A (3 runs): HAProxy process killed. Variant B (1 run): HAProxy up, but all its
# backends unreachable from lb1 (iptables REJECT) -> health checks fail -> /healthz 503.
echo "run,variant,requests,ok,failed,first_fail_s,last_fail_s,withdraw_after_s,spine1_one_type5_after_s,leaf1_one_next_hop_after_s" > "$OUT/scaleout_failover.csv"
fo_run() {  # $1 run, $2 variant, $3.. event command on lb1
  local run="$1" var="$2"; shift 2
  poll_start 22
  cl corp1 probe $URL 16 0.05 0.5 > "$OUT/raw/p4b-03-run$run-corp1.json" &
  cl corp2 probe $URL 16 0.05 0.5 > "$OUT/raw/p4b-03-run$run-corp2.json" &
  sleep 4; local ev; ev=$(at_node lb1 "$@" | head -1); wait
  poll_get "$OUT/raw/p4b-03-run$run-poll"
  local wd; wd=$(vh_time lb1 withdraw "$ev")
  rep events "$ev" "$OUT/raw/p4b-03-run$run-poll" 1 "withdraw=$wd" "$OUT/raw/p4b-03-run$run-corp1.json" "$OUT/raw/p4b-03-run$run-corp2.json" > "$OUT/raw/p4b-03-run$run.txt"
  echo "$run,$var,$(grep '^csv:' "$OUT/raw/p4b-03-run$run.txt" | cut -d: -f2)" >> "$OUT/scaleout_failover.csv"
  restore_lb lb1
}
for run in 1 2 3; do fo_run $run "haproxy killed" pkill -x haproxy; done
fo_run 4 "backends unreachable" iptables -A OUTPUT -p tcp -d 10.9.1.0/24 --dport 80 -j REJECT --reject-with tcp-reset
fo() {
  echo "method: corp1 and corp2 each open a new connection to $VIP every 50 ms (timeout 0.5 s),"
  echo "        event on lb1 at t=4 s; /vip-health.sh checks /healthz every 0.5 s, withdraws after 2 failures"
  echo; echo "A) pkill haproxy on lb1, run 1:"; grep -v '^csv:' "$OUT/raw/p4b-03-run1.txt" | sed 's/^/  /'
  echo; echo "B) lb1 cannot reach any backend (HAProxy runs, /healthz 503 once checks fail):"
  grep -v '^csv:' "$OUT/raw/p4b-03-run4.txt" | sed 's/^/  /'
  echo; echo "all runs (failed / withdraw after / last failure after, s):"
  awk -F, 'NR>1{printf "  run %s %-21s failed=%-3s withdraw=%-5s last_fail=%-5s spine1=%-5s leaf1=%s\n",$1,$2,$5,$8,$7,$9,$10}' "$OUT/scaleout_failover.csv"
  echo; echo "lb1# cat /var/log/vip-health.log | tail -4   (epoch, action)"; hx lb1 tail -4 /var/log/vip-health.log | sed 's/^/  /'
}
shot P4b-03 healthcheck-withdrawal lb1 - fo

# P4b-04: graceful drain of lb1: touch /run/drain (route withdrawn at once), HAProxy stopped 7 s later.
# Short requests (new connection each) and 10 keep-alive connections per client run across it.
poll_start 26
cl corp1 probe $URL 20 0.05 0.5 > "$OUT/raw/p4b-04-probe-corp1.json" &
cl corp2 probe $URL 20 0.05 0.5 > "$OUT/raw/p4b-04-probe-corp2.json" &
cl corp1 keepalive $URL 10 20 0.5 balanced > "$OUT/raw/p4b-04-ka-corp1.json" &
cl corp2 keepalive $URL 10 20 0.5 balanced > "$OUT/raw/p4b-04-ka-corp2.json" &
sleep 4; dev=$(at_node lb1 touch /run/drain | head -1)
sleep 7; sev=$(at_node lb1 pkill -x haproxy | head -1); wait
poll_get "$OUT/raw/p4b-04-poll"
dwd=$(vh_time lb1 withdraw "$dev")
rep events "$dev" "$OUT/raw/p4b-04-poll" 1 "withdraw=$dwd" "haproxy_stop=$sev" "$OUT/raw/p4b-04-probe-corp1.json" "$OUT/raw/p4b-04-probe-corp2.json" > "$OUT/raw/p4b-04-probe.txt"
rep ka "$dev" "$OUT/raw/p4b-04-ka-corp1.json" "$OUT/raw/p4b-04-ka-corp2.json" > "$OUT/raw/p4b-04-ka.txt"
restore_lb lb1
{ echo "test,requests_or_connections,failed_or_broken"
  echo "drain short requests,$(grep '^csv:' "$OUT/raw/p4b-04-probe.txt" | cut -d: -f2 | cut -d, -f1,3)"
  echo "drain keep-alive connections,$(grep '^csv:' "$OUT/raw/p4b-04-ka.txt" | cut -d: -f2)"; } > "$OUT/scaleout_drain_rehash.csv"
drain() {
  echo "method: t=4 s 'touch /run/drain' on lb1 (route withdrawn), t=11 s HAProxy on lb1 stopped. Meanwhile corp1+corp2:"
  echo "        a new connection every 50 ms each, plus 10 keep-alive connections each, 5 on lb1 + 5 on lb2 (1 request / 0.5 s)"
  echo; echo "short requests (times relative to the drain):"; grep -v '^csv:' "$OUT/raw/p4b-04-probe.txt" | sed 's/^/  /'
  echo; echo "keep-alive connections (opened before the drain, never reopened):"; grep -v '^csv:' "$OUT/raw/p4b-04-ka.txt" | sed 's/^/  /'
}
shot P4b-04 graceful-drain lb1 - drain

# P4b-05: rehash. lb2 drained, keep-alive connections all on lb1; lb2 re-announces at t=4 s
# -> leaf1's ECMP set grows from 1 to 2 VTEPs. Do existing connections survive? 3 runs.
for run in 1 2 3; do
  hx lb2 touch /run/drain; wait_for 60 one_nh; sleep 2
  poll_start 22
  cl corp1 keepalive $URL 10 16 0.5 > "$OUT/raw/p4b-05-run$run-ka-corp1.json" &
  cl corp2 keepalive $URL 10 16 0.5 > "$OUT/raw/p4b-05-run$run-ka-corp2.json" &
  cl corp1 probe $URL 16 0.05 0.5 > "$OUT/raw/p4b-05-run$run-probe-corp1.json" &
  sleep 4; rev=$(at_node lb2 rm -f /run/drain | head -1); wait
  poll_get "$OUT/raw/p4b-05-run$run-poll"
  ann=$(vh_time lb2 announce "$rev")
  rep ka "$rev" "$OUT/raw/p4b-05-run$run-ka-corp1.json" "$OUT/raw/p4b-05-run$run-ka-corp2.json" > "$OUT/raw/p4b-05-run$run-ka.txt"
  rep events "$rev" "$OUT/raw/p4b-05-run$run-poll" 2 "announce=$ann" "$OUT/raw/p4b-05-run$run-probe-corp1.json" > "$OUT/raw/p4b-05-run$run-probe.txt"
  echo "rehash run $run keep-alive connections,$(grep '^csv:' "$OUT/raw/p4b-05-run$run-ka.txt" | cut -d: -f2)" >> "$OUT/scaleout_drain_rehash.csv"
  wait_for 60 two_nh; sleep 3
done
rehash() {
  echo "method: lb2 drained, so all 20 keep-alive connections (10 from corp1, 10 from corp2) start on lb1;"
  echo "        at t=4 s lb2 announces again (leaf1: 1 -> 2 VTEPs); one request per connection every 0.5 s"
  for run in 1 2 3; do
    echo; echo "run $run:"; grep -v '^csv:' "$OUT/raw/p4b-05-run$run-ka.txt" | sed 's/^/  /'
    grep -E '^announce|^seen|answered after' "$OUT/raw/p4b-05-run$run-probe.txt" | sed 's/^/  /'
  done
  echo; echo "SR Linux: no resilient hashing configured (default ECMP hash over the 5-tuple)"
}
shot P4b-05 rehash-long-connections leaf1 - rehash

# P4b-06: stickiness across nodes. Cookie (port 80) and source hash, consistent (port 81).
for a in 21 22 23; do hx corp1 ip addr add 10.1.1.$a/24 dev eth1 2>/dev/null || true; done
cl corp1 sticky $URL 40 > "$OUT/raw/p4b-06-cookie-corp1.json"
cl corp2 sticky $URL 40 > "$OUT/raw/p4b-06-cookie-corp2.json"
cl corp1 dist $HASH 20 10.1.1.11,10.1.1.21,10.1.1.22,10.1.1.23 > "$OUT/raw/p4b-06-hash-corp1.json"
cl corp2 dist $HASH 20 > "$OUT/raw/p4b-06-hash-corp2.json"
sticky() {
  echo "A) cookie SERVERID insert (port 80): first request without cookie, then 40 requests"
  echo "   (new connection each) with the cookie; ECMP spreads them over both nodes"
  python3 - "$OUT/raw/p4b-06-cookie-corp1.json" "$OUT/raw/p4b-06-cookie-corp2.json" <<'PY'
import json, sys
for p, cl in zip(sys.argv[1:], ["corp1", "corp2"]):
    d = json.load(open(p))
    c = "  ".join(f"{k.replace('|', ' -> ')}: {v}" for k, v in d["counts"].items())
    print(f"   {cl}: first answer {d['first'][1]} via {d['first'][0]}, cookie {d['cookie']} -> {c}")
PY
  echo
  echo "B) balance source + hash-type consistent (port 81), same server list on both nodes;"
  echo "   20 requests per source address (new connection each)"
  python3 - "$OUT/raw/p4b-06-hash-corp1.json" "$OUT/raw/p4b-06-hash-corp2.json" <<'PY'
import json, sys
for p in sys.argv[1:]:
    for src, c in json.load(open(p))["per_source"].items():
        src = "10.1.1.12" if src == "default" else src
        print(f"   {src:10} " + "  ".join(f"{k.replace('|', ' -> ')}: {v}" for k, v in c.items()))
PY
}
shot P4b-06 stickiness-across-nodes corp1 - sticky
{ echo "test,source,lb_node,server,answers"
  python3 - "$OUT/raw/p4b-06-cookie-corp1.json" "$OUT/raw/p4b-06-cookie-corp2.json" <<'PY'
import json, sys
for p, cl in zip(sys.argv[1:], ["corp1", "corp2"]):
    for k, v in json.load(open(p))["counts"].items():
        a, b = k.split("|"); print(f"cookie,{cl},{a},{b},{v}")
PY
  python3 - "$OUT/raw/p4b-06-hash-corp1.json" "$OUT/raw/p4b-06-hash-corp2.json" <<'PY'
import json, sys
for p in sys.argv[1:]:
    for src, c in json.load(open(p))["per_source"].items():
        src = "10.1.1.12" if src == "default" else src
        for k, v in c.items():
            a, b = k.split("|"); print(f"source-hash,{src},{a},{b},{v}")
PY
} > "$OUT/scaleout_stickiness.csv"

mem_table > "$OUT/memory.txt"
graph_export "$HERE/topology.clab.yml"
render_pngs
ls "$OUT"
