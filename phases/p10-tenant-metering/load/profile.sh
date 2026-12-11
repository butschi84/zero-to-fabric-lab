#!/usr/bin/env bash
# Customer load profiles for phase 10 (cust-a, cust-b, cust-c at the same time).
#   bash profile.sh start [profiles.env]   start all flows on a common clock (T0 = now + 15 s)
#   bash profile.sh stop | status
# Every flow is an iperf3 TCP client with paced streams (-b per stream), run as a
# sequence of segments from load/schedule.py (deterministic; the only randomness
# is cust-a's per-stream spread with the fixed SEED). Start time and T0 go to
# load/run.env, so evidence scripts know the run window.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; LAB=ztf-p10
c() { echo "clab-${LAB}-$1"; }
dstnode() { case "$1:$2" in a-vm1:10.0.0.20) echo a-vm2;; b-vm1:10.0.0.20) echo b-vm2;; c-vm1:10.0.0.20) echo c-vm2;; *:198.51.100.10) echo inet;; esac; }
SCHED=$HERE/.sched

start() {
  local envf="${1:-$HERE/profiles.env}"
  rm -rf "$SCHED"; python3 "$HERE/schedule.py" "$envf" "$SCHED"
  local t0=$(( $(docker exec "$(c a-vm1)" date +%s) + 15 ))
  while read -r name src dst port streams; do
    docker exec "$(c "$(dstnode "$src" "$dst")")" pkill -f "^iperf3 -s -p $port " || true
    docker exec "$(c "$(dstnode "$src" "$dst")")" iperf3 -s -p "$port" -D
    docker cp "$SCHED/$name.sched" "$(c "$src"):/tmp/$name.sched" >/dev/null
    docker exec -d "$(c "$src")" sh -c "echo \$\$ > /tmp/load-$name.pid; while read off dur rate; do
        w=\$(( $t0 + off - \$(date +%s) )); [ \$w -gt 0 ] && sleep \$w
        end=\$(( $t0 + off + dur )); left=\$(( end - \$(date +%s) ))
        while [ \$left -gt 1 ]; do
          iperf3 -c $dst -p $port -P $streams -b \${rate}M -t \$left --connect-timeout 2000 >/dev/null 2>&1 || sleep 1
          left=\$(( end - \$(date +%s) ))
        done
      done < /tmp/$name.sched"
  done < "$SCHED/flows.txt"
  { echo "T0=$t0"; echo "T0_UTC=$(date -u -r "$t0" +%FT%TZ 2>/dev/null || date -u -d @"$t0" +%FT%TZ)"
    echo "RUN_S=$(grep -E '^RUN_S=' "$envf" | cut -d= -f2 | awk '{print $1}')"; echo "PROFILES=$(basename "$envf")"; } > "$HERE/run.env"
  echo "load scheduled: $(wc -l < "$SCHED/flows.txt" | tr -d ' ') flows, T0 $(sed -n 2p "$HERE/run.env")"
}
stop() {
  [ -f "$SCHED/flows.txt" ] || { echo "nothing scheduled"; return; }
  while read -r name src dst port _; do
    docker exec "$(c "$src")" sh -c "kill \$(cat /tmp/load-$name.pid) 2>/dev/null; true" || true
    docker exec "$(c "$src")" pkill -f "^iperf3 -c $dst -p $port " || true
    docker exec "$(c "$(dstnode "$src" "$dst")")" pkill -f "^iperf3 -s -p $port " || true
  done < "$SCHED/flows.txt"; echo "load stopped"
}
status() {
  [ -f "$SCHED/flows.txt" ] || { echo "nothing scheduled"; return; }
  while read -r name src dst port _; do
    printf '%-8s %-6s -> %-13s %s\n' "$name" "$src" "$dst:$port" \
      "$(docker exec "$(c "$src")" sh -c "pgrep -f '^iperf3 -c $dst -p $port ' >/dev/null && echo running || echo idle")"
  done < "$SCHED/flows.txt"
}
case "${1:-start}" in start) start "${2:-}";; stop) stop;; status) status;; *) echo "usage: $0 start [env]|stop|status" >&2; exit 2;; esac
