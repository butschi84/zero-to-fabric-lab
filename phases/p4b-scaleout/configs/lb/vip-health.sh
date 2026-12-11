#!/bin/sh
# Announce the scale-out VIP only while this node's HAProxy is healthy.
# Every 0.5 s: GET http://10.9.200.10/healthz (HAProxy monitor-uri, 503 when
# no backend is up). 2 failures in a row -> withdraw (no network ...),
# 2 successes -> announce. /run/drain present -> withdraw (maintenance).
# Transitions are logged with a wall-clock timestamp to /var/log/vip-health.log.
# usage: /vip-health.sh start   (detaches)
VIP=10.9.200.10/32
[ "$1" = start ] && { setsid /vip-health.sh loop </dev/null >/dev/null 2>&1 & exit 0; }
ASN=$(awk '/^router bgp/{print $3}' /etc/frr/frr.conf)
now() { python3 -c 'import time;print(f"{time.time():.3f}")'; }
set_vip() {  # $1 = "" (announce) or "no " (withdraw)
  vtysh -c "configure terminal" -c "router bgp $ASN" -c "address-family ipv4 unicast" -c "${1}network $VIP" >/dev/null 2>&1
}
state=unknown ok=0 bad=0
while :; do
  if [ ! -f /run/drain ] && [ "$(curl -s -o /dev/null -m 0.4 -w '%{http_code}' http://10.9.200.10/healthz)" = 200 ]; then
    ok=$((ok + 1)); bad=0
  else
    bad=$((bad + 1)); ok=0
  fi
  reason=healthcheck; [ -f /run/drain ] && reason=drain
  if [ $ok -ge 2 ] && [ "$state" != up ]; then
    set_vip "" && { state=up; echo "$(now) announce $VIP" >> /var/log/vip-health.log; }
  elif { [ $bad -ge 2 ] || [ -f /run/drain ]; } && [ "$state" != down ]; then
    set_vip "no " && { state=down; echo "$(now) withdraw $VIP ($reason)" >> /var/log/vip-health.log; }
  fi
  sleep 0.5
done
