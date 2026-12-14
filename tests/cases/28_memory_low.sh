#!/bin/bash
# TC-28 低内存档位（补上被 memory.lua 注释引用、却一直不存在的 28_memory_low）
# 背景：xread/xreadui/memory.lua 里写着「兼容 28_memory_low 的 cover_cache=false 断言」，
#       但 tests/cases 里没有这个用例。低内存路径（分段缓存 1 层、关闭封面缓存）
#       因此从来没有被自动验收过。
# 步骤：XREAD_MEM_TIER=low + 首页 mode=home + flow=memory_info
# 断言：tier=low、layers=1、cover_cache=false
CASE_ID="28_memory_low"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-28 低内存档位"

export XREAD_MEM_TIER=low
emu_start "home" "memory_info"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=memory_info" 120
emu_settle 3
assert_no_fatal

line=$(grep -m1 'flow=memory_info' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 flow=memory_info 标记"
else
    log "  $line"
    echo "$line" | grep -q 'tier=low'          || fail "XREAD_MEM_TIER=low 没有被采纳（tier 不是 low）"
    echo "$line" | grep -q 'layers=1'          || fail "低内存档位的分段缓存层数不是 1"
    echo "$line" | grep -q 'cover_cache=false' || fail "低内存档位没有关闭封面缓存"
fi

case_finish
emu_stop
