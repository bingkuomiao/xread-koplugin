#!/bin/bash
# TC-36 缓存管理「清除」后占用必须刷新（0.6.203）
# 背景：缓存管理面板里「实际总占用」原来是一次性 IIFE 构造，外面不留引用；
#       两个「清除」按钮的 callback 只弹 toast、不刷新 → 清了缓存数字还是老的
#       （用户截图 2：共 46.0 MB 一动不动）。
# 修法（0.6.203）：取值/格式化抽成 usageNumbers()/usageTexts()，两个数字控件提到外层，
#       清除后 refreshUsage() 就地 setText + 局部重画。
# 步骤：home 模式 + flow=cache_usage_unit（塞 2MB 假文件 → 开面板 → 清除 → 比对）。
# 断言：verdict=PASS（屏上数字 == 重新扫盘的数字）；且 moved=true（数字确实动了）。
CASE_ID="36_cache_usage"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-36 缓存清除后占用刷新"

emu_start "home" "cache_usage_unit"
emu_wait_mark "flow=cache_usage_unit done" 240
emu_settle 2
emu_shot
assert_no_fatal

line=$(grep -m1 'cache_usage after ' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 cache_usage after 标记"
else
    log "  $line"
    echo "$line" | grep -q 'verdict=PASS' || fail "屏上占用与重新扫盘不一致（verdict != PASS）"
    echo "$line" | grep -q 'moved=true' || fail "清除后数字没变化（moved != true）"
fi

before=$(grep -m1 'cache_usage before ' "$EMU_LOG" 2>/dev/null)
[ -n "$before" ] && log "  $before"
freed=$(grep -m1 'cache_usage freed=' "$EMU_LOG" 2>/dev/null | sed 's/.*freed=//')
log "  清除释放 ${freed:-?} 字节"

case_finish
emu_stop
