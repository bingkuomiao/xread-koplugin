#!/bin/bash
# TC-17 书架合并不覆盖（Q3）
# 背景：点「刷新」原来用后端书架整体覆盖本地，把本地较新的进度冲掉。
#       0.7.51 起顺序以服务端返回顺序为准（多前端一致），本地只保留较新进度。
# 步骤：首页 mode=home + flow=shelf_merge_unit
# 断言：order=C书,B书,A书（严格跟随后端顺序）；A 的进度仍是 300；verdict=PASS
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
    echo "$line" | grep -q 'order=C书,B书,A书' || fail "合并后的顺序不对（期望严格跟随后端顺序 C,B,A）"
    echo "$line" | grep -q 'persisted=C书,B书,A书' || fail "合并结果落盘后读回来的顺序不对"
    echo "$line" | grep -q 'a_idx=300' || fail "本地较新的进度被后端旧值覆盖（期望 a_idx=300）"
    echo "$line" | grep -q 'dirty_order=B书,A书,C书' || fail "order_dirty 时未保留本地顺序并追加远端新书"
    echo "$line" | grep -q 'dirty_flag=true' || fail "putShelf 未保留 order_dirty 标记"
    echo "$line" | grep -q 'clear_flag=false' || fail "clearOrderDirty 后标记未清除"
    echo "$line" | grep -q 'verdict=PASS' || fail "插件自判不是 PASS"
fi

case_finish
