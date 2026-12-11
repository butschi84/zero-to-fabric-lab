#!/usr/bin/env bash
# Experiment X1 evidence (dashboard "Pro Kunde"), run after a full `load/profile.sh start`
# run has ended (window = T0 .. T0 + RUN_S from load/run.env). Writes to
# evidence/p10-tenant-metering/: P10-01 (dashboard PNG), P10-02 (raw PromQL, counters at
# start and end, difference vs. the dashboard), X1-numbers.txt and raw/ (CSV + JSON).
# The PNG needs a Chrome with remote debugging on 127.0.0.1:9222 (separate, signed-out profile).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
LAB=ztf-p10 OUT="$HERE/../../evidence/p10-tenant-metering"
source "$HERE/../../scripts/lib.sh"
source "$HERE/load/run.env"
T1=$((T0 + RUN_S)); mkdir -p "$OUT/raw"
[ "$(date +%s)" -ge $((T1 + 20)) ] || { echo "run not over yet (ends $(date -u -r $T1 +%T 2>/dev/null || date -u -d @$T1 +%T) UTC)"; exit 1; }
cp "$HERE/load/run.env" "$OUT/raw/X1-run.env"; cp "$HERE/load/profiles.env" "$OUT/raw/X1-profiles.env"
rm -rf "$OUT/raw/X1-schedule"; cp -r "$HERE/load/.sched" "$OUT/raw/X1-schedule"   # what every flow was told to send, when
python3 "$HERE/x1_report.py" "$OUT" "$T0" "$T1" "$PROFILES"
python3 "$HERE/x1_maxrate.py" "$OUT/raw" "$T0" "$T1"   # cross-check of the max rate from the raw export
url="http://127.0.0.1:13000/d/ztf-pro-kunde/?from=$((T0 * 1000))&to=$((T1 * 1000))&timezone=utc&kiosk&theme=dark"
node "$REPO_ROOT/tools/cdp_shot.mjs" "$url" "$OUT/P10-01-dashboard-pro-kunde.png" 1920 1080 10
echo "$url" > "$OUT/P10-01-dashboard-pro-kunde.url.txt"
python3 "$REPO_ROOT/tools/render_term.py" "$OUT/P10-02-promql-and-counters.txt" >/dev/null
{ mem_table
  for n in gnmic prometheus grafana; do
    printf '%-22s %10d %8s\n' "obs-$n" "$(( $(docker exec "ztf-p10-$n" cat /sys/fs/cgroup/memory.current) / 1048576 ))" \
      "$(docker stats --no-stream --format '{{.CPUPerc}}' "ztf-p10-$n" | tr -d '%')"
  done; } > "$OUT/memory.txt"
echo "X1 evidence in $OUT"
