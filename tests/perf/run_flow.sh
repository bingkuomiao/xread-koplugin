#!/bin/bash
# 性能测试跑批：启动模拟器跑一个流程。
# 计时以插件自己打印的绝对高精度时间戳（autotest_now，epoch 秒.毫秒）为准，
# 不受管道缓冲影响；本脚本只保证按顺序跑完并归档原始日志。
# 用法: run_flow.sh <out_name> <XREAD_AUTOTEST> [flow] [seconds]
set -u
OUT_NAME="${1:-probe}"
MODE="${2:-opentime}"
FLOW="${3:-}"
SECS="${4:-70}"
REP=/mnt/d/WorkBuddy/2026-11-24-23-40-18/xread-koplugin/tests/reports/perf
RAW="$REP/$OUT_NAME.log"

pkill -9 -f '[X]vfb' 2>/dev/null
pkill -9 -f '[l]uajit' 2>/dev/null
sleep 1
rm -f /tmp/.X99-lock /tmp/.X11-unix/X99
rm -f /tmp/xread_autotest_once /tmp/xread_flow_once /root/.config/koreader/history.lua
sed -i '/\["lastfile"\]/d' /root/.config/koreader/settings.reader.lua 2>/dev/null

export DISPLAY=:99
Xvfb :99 -screen 0 1072x1448x24 -nolisten tcp >/tmp/xread-xvfb.log 2>&1 &
XVFB_PID=$!
sleep 2

cd /opt/koreader || exit 1
export EMULATE_READER_W=1072 EMULATE_READER_H=1448 EMULATE_READER_DPI=300
export LIBGL_ALWAYS_SOFTWARE=1 SDL_VIDEODRIVER=x11
export XREAD_AUTOTEST="$MODE" XREAD_AUTOTEST_ONCE=1
export XREAD_AUTOTEST_BOOK="${XREAD_AUTOTEST_BOOK:-老子是马超}"
export XREAD_PERF="${XREAD_PERF:-1}"
[ -n "$FLOW" ] && export XREAD_AUTOTEST_FLOW="$FLOW" || unset XREAD_AUTOTEST_FLOW

START_MS=$(date +%s%3N)
timeout "$SECS" ./lib/koreader/koreader.sh /root >"$RAW" 2>&1
RC=$?
END_MS=$(date +%s%3N)
pkill -9 -f '[l]uajit' 2>/dev/null
kill "$XVFB_PID" 2>/dev/null
pkill -9 -f '[X]vfb' 2>/dev/null
echo "OUT=$OUT_NAME rc=$RC wall_ms=$((END_MS-START_MS)) lines=$(wc -l < "$RAW")"
grep -a "\[XREAD_AUTOTEST\] opentime" "$RAW" | tail -6
