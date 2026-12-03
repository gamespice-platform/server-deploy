#!/bin/bash
# tools/web_bench_all.sh OUTDIR [web_bench.mjs flags]: tools/web_bench.mjs for every game in GAMES (default FC, ZZ, hungario,
# hide-n-seek, prop-hunt), one gpu.sh cdp-run each (staging/staging02 Chrome; never a local browser), retried while no box is free
# (exit 75) and once more when a run printed no BROWSER_BENCH. Logs: OUTDIR/<game>[-coi].log; OUTDIR/done when finished.
# --local DIR (see web_bench.mjs) belongs with GAMES=<that one game>. BENCH_COI=1 benches the threaded (cross-origin isolated) page. Run from anywhere; gpu.sh is the projects dir's.
set -u
OUT=${1:?usage: tools/web_bench_all.sh OUTDIR [web_bench.mjs flags]}; shift; mkdir -p "$OUT"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GPU_SH=${GPU_SH:-$HERE/../../gpu.sh}; [ -x "$GPU_SH" ] || GPU_SH=/home/gamedev/projects/godot/gpu.sh   # a ~/wt worktree has no gpu.sh beside it
export PLAYWRIGHT_CORE=${PLAYWRIGHT_CORE:-/home/gamedev/pwcore/node_modules/playwright-core/index.js}
SFX=${BENCH_COI:+-coi}
GAMES=${GAMES:-game-fatal-contact game-zombie-zone game-hungario game-hide-n-seek game-prop-hunt}
for g in $GAMES; do
  L="$OUT/$g$SFX.log"
  for t in 1 2; do
    : > "$L"
    for i in 1 2 3 4 5 6 7 8; do
      GPU_CDP_WAIT=600 timeout 1500 "$GPU_SH" cdp-run --port 9337 --serve 8431 -- node "$HERE/web_bench.mjs" "$g" "$@" >> "$L" 2>&1; rc=$?
      [ $rc != 75 ] && break
      sleep 15
    done
    echo "rc=$rc" >> "$L"
    grep -q BROWSER_BENCH "$L" && break
    cp "$L" "$OUT/$g$SFX.fail$t"
  done
done
echo done > "$OUT/done"
