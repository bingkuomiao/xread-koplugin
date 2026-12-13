#!/bin/bash
# TC-85 shelf_build 性能回归（0.6.213）
# 验收：5 次进入书架，shelf_build 中位 ≤235ms；任一采样 ≤500ms（208 无 >500ms 卡顿）。
# 前置：书架有本地缓存（首次安装无缓存时允许一次网络拉取）。
CASE_ID="85_shelf_build_perf"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-85 shelf_build 性能回归"

export XREAD_PERF=1
# 预热一次：排除进程冷启动/首帧字体与图片解码的一次性成本；不计入中位。
emu_start "shelf"
emu_wait_mark "mode=shelf done" 180
emu_settle 2
emu_stop
sleep 2

samples=()
for i in 1 2 3 4 5; do
    emu_start "shelf"
    emu_wait_mark "mode=shelf done" 180
    emu_settle 2
    line=$(grep -E '\[XREAD_PERF\] shelf_build ms=' "$EMU_LOG" | tail -1)
    echo "sample$i: $line" | tee -a "$CASE_LOG"
    ms=$(printf '%s\n' "$line" | sed -E 's/.*shelf_build ms=([0-9.]+).*/\1/')
    [ -n "$ms" ] || fail "第 $i 次未采到 shelf_build"
    samples+=("$ms")
    emu_stop
    sleep 2
done

med=$(printf '%s\n' "${samples[@]}" | sort -n | sed -n '3p')
echo "shelf_build samples=${samples[*]} median=${med}ms" | tee -a "$CASE_LOG"
awk -v m="$med" 'BEGIN { exit (m <= 235) ? 0 : 1 }' || fail "shelf_build 中位 ${med}ms > 235ms"
for v in "${samples[@]}"; do
    awk -v m="$v" 'BEGIN { exit (m <= 500) ? 0 : 1 }' || fail "shelf_build 单次 ${v}ms > 500ms"
done

case_finish
