#!/bin/bash
# 性能测试统一入口：按场景起模拟器（XREAD_PERF=1），收集 [XREAD_PERF] / bench / stall 采样。
# 用法：bash tests/perf/run_perf.sh [重复次数，默认2]
set -u
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT_DIR="$(dirname "$TESTS_DIR")"
REPEAT="${1:-2}"
OUT="$TESTS_DIR/reports/perf-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"

run_one() {
    local tag="$1" mode="$2" flow="$3" mark="$4" settle="$5"
    local log="$OUT/${tag}.stdout.log"
    pkill -9 -f '[l]uajit' 2>/dev/null
    pkill -9 -f '[X]vfb' 2>/dev/null
    sleep 1
    rm -f /tmp/xread_autotest_once /tmp/xread_flow_once /root/.config/koreader/history.lua
    export DISPLAY=:99
    Xvfb :99 -screen 0 1072x1448x24 -nolisten tcp >/tmp/xread-xvfb.log 2>&1 &
    sleep 2
    cd /opt/koreader || return 1
    export EMULATE_READER_W=1072 EMULATE_READER_H=1448 EMULATE_READER_DPI=300
    export LIBGL_ALWAYS_SOFTWARE=1 SDL_VIDEODRIVER=x11
    export XREAD_AUTOTEST="$mode" XREAD_AUTOTEST_ONCE=1 XREAD_PERF=1
    if [ -n "$flow" ]; then export XREAD_AUTOTEST_FLOW="$flow"; else unset XREAD_AUTOTEST_FLOW; fi
    timeout 180 ./lib/koreader/koreader.sh /root >"$log" 2>&1 &
    local pid=$!
    local t=0
    while [ "$t" -lt 150 ]; do
        grep -qF "[XREAD_AUTOTEST] $mark" "$log" 2>/dev/null && break
        kill -0 "$pid" 2>/dev/null || break
        sleep 2; t=$((t+2))
    done
    sleep "${settle:-6}"
    pkill -9 -f '[l]uajit' 2>/dev/null
    pkill -9 -f '[X]vfb' 2>/dev/null
    echo "  $tag done ($(grep -c '[XREAD_PERF]' "$log" 2>/dev/null || echo 0) perf lines)"
}

SCEN=(
  "home|home||mode=home done|8"
  "shelf|shelf||mode=shelf done|8"
  "open|open||mode=open done|10"
  "catalog|open|catalog|flow=catalog done|8"
  "panel|open|panel|flow=panel done|8"
  "stats|open|stats|flow=stats done|8"
  "bench|home|perf_bench_unit|flow=perf_bench_unit done|6"
  "catalog3000|home|catalog_3000_unit|catalog_3000_unit|6"
)

for r in $(seq 1 "$REPEAT"); do
    for item in "${SCEN[@]}"; do
        IFS='|' read -r tag mode flow mark settle <<<"$item"
        run_one "${tag}_r${r}" "$mode" "$flow" "$mark" "$settle"
        cp "$OUT/${tag}_r${r}.stdout.log" "$OUT/${tag}_r${r}.log" 2>/dev/null
    done
done

python3 "$TESTS_DIR/perf/summarize_perf.py" "$OUT"
echo "PERF_DIR=$OUT"
