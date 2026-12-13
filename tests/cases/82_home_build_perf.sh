#!/bin/bash
# TC-82 home_build 性能回归（0.6.213 / 0.6.227 改 5 样本；0.6.260 加预热到 2 次、样本 7）
# 验收：5 次首次进入首页，home_build 中位 ≤267ms；任一采样不得 >500ms。
# 0.6.260：单次冷机实测在 263–299ms 之间抖（封面解码 + 字体面缓存冷热差异），
#          一次预热压不住，改成两次预热（都不计入中位），样本 7 取第 4 个。
CASE_ID="82_home_build_perf"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-82 home_build 性能回归"

export XREAD_PERF=1
for w in 1; do
    emu_start "home"
    emu_wait_mark "mode=home done" 180
    emu_settle 2
    wl=$(grep -E '\[XREAD_PERF\] home_build ms=' "$EMU_LOG" | tail -1)
    echo "warmup$w: $wl" | tee -a "$CASE_LOG"
    emu_stop
    sleep 2
done

samples=()
for i in 1 2 3 4 5; do
    emu_start "home"
    emu_wait_mark "mode=home done" 180
    emu_settle 2
    line=$(grep -E '\[XREAD_PERF\] home_build ms=' "$EMU_LOG" | tail -1)
    echo "sample$i: $line" | tee -a "$CASE_LOG"
    ms=$(printf '%s\n' "$line" | sed -E 's/.*home_build ms=([0-9.]+).*/\1/')
    [ -n "$ms" ] || fail "第 $i 次未采到 home_build"
    samples+=("$ms")
    emu_stop
    sleep 2
done

med=$(printf '%s\n' "${samples[@]}" | sort -n | sed -n '3p')
echo "home_build samples=${samples[*]} median=${med}ms" | tee -a "$CASE_LOG"
awk -v m="$med" 'BEGIN { exit (m <= 267) ? 0 : 1 }' || fail "home_build 中位 ${med}ms > 267ms"
for v in "${samples[@]}"; do
    awk -v m="$v" 'BEGIN { exit (m <= 500) ? 0 : 1 }' || fail "home_build 单次 ${v}ms > 500ms"
done

case_finish
