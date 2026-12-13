#!/bin/bash
# TC-17 书架合并不覆盖（Q3）
# 背景：点「刷新」原来用后端书架整体覆盖本地，把「刚读的书排第一」的本地顺序
#       和本地较新的进度一起冲掉。改成 mergeShelf 后：本地顺序优先、新书追加、
#       进度取较新的一份。
# 步骤：首页 mode=home + flow=shelf_merge_unit
# 断言：order=C书,A书,B书（后端新书插最前、其余按本地顺序）；A 的进度仍是 300；verdict=PASS
CASE_ID="17_shelf_merge"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-17 书架合并不覆盖"

emu_start "home" "shelf_merge_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "shelf_merge_unit" 90
emu_settle 4
assert_no_fatal

line=$(grep -m1 'shelf_merge_unit' "$EMU_LOG" 2>/dev/null)
if [ -z "$line" ]; then
    fail "没有 shelf_merge_unit 标记"
else
    log "  $line"
    echo "$line" | grep -q 'order=C书,A书,B书' || fail "合并后的顺序不对（期望后端新书插最前、其余按本地顺序）"
    echo "$line" | grep -q 'persisted=C书,A书,B书' || fail "合并结果落盘后读回来的顺序不对"
    echo "$line" | grep -q 'a_idx=300' || fail "本地较新的进度被后端旧值覆盖（期望 a_idx=300）"
    echo "$line" | grep -q 'verdict=PASS' || fail "插件自判不是 PASS"
fi

case_finish
