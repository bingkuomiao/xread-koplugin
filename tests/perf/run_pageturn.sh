#!/bin/bash
# 翻页性能：开书后连续点右侧 6 次翻页，采集 page_chrome / setDirty 计数
set -u
REP=/mnt/d/WorkBuddy/2026-11-24-23-40-18/xread-koplugin/tests/reports/perf
RAW="$REP/${1:-pageturn}.log"
pkill -9 -f '[X]vfb' 2>/dev/null
pkill -9 -f '[l]uajit' 2>/dev/null
sleep 1
rm -f /tmp/.X99-lock /tmp/.X11-unix/X99
rm -f /tmp/xread_autotest_once /tmp/xread_flow_once /root/.config/koreader/history.lua
sed -i '/\["lastfile"\]/d' /root/.config/koreader/settings.reader.lua 2>/dev/null
export DISPLAY=:99
Xvfb :99 -screen 0 1072x1448x24 -nolisten tcp >/tmp/xread-xvfb.log 2>&1 &
sleep 2
cd /opt/koreader || exit 1
export EMULATE_READER_W=1072 EMULATE_READER_H=1448 EMULATE_READER_DPI=300
export LIBGL_ALWAYS_SOFTWARE=1 SDL_VIDEODRIVER=x11
export XREAD_AUTOTEST=open XREAD_AUTOTEST_ONCE=1 XREAD_PERF=1
export XREAD_AUTOTEST_BOOK="${XREAD_AUTOTEST_BOOK:-老子是马超}"
timeout 90 ./lib/koreader/koreader.sh /root >"$RAW" 2>&1 &
for _i in $(seq 1 40); do
    grep -qa "opening file .*xread_books" "$RAW" && break
    sleep 1
done
sleep 6
for n in 1 2 3 4 5 6; do
    echo "TAP $n $(date +%s.%3N)" >> "$RAW"
    xdotool mousemove 900 700
    sleep 0.2
    xdotool mousedown 1
    sleep 0.1
    xdotool mouseup 1
    sleep 2.5
done
pkill -9 -f '[l]uajit' 2>/dev/null
pkill -9 -f '[X]vfb' 2>/dev/null
grep -a "XREAD_PERF\|TAP " "$RAW"
