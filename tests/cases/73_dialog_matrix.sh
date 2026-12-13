#!/bin/bash
# TC-73 确认框关闭矩阵（0.6.210 回归）
# 背景：普通确认框点外应取消；删除书籍这类 sticky 框不能点外消失，必须点按钮。
# 断言：普通框点外关闭且回调 false；sticky 框点外仍在屏，右侧「移除」后关闭且回调 true；
#       所有确认框按钮顺序为「忽略在左、功能按钮在右」。
CASE_ID="73_dialog_matrix"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-73 确认框关闭矩阵"

emu_start "home" "dialog_matrix_unit"
emu_wait_mark "flow=dialog_matrix_unit done" 60
emu_settle 2
assert_no_fatal

grep -q 'dialog_matrix_normal_show=true' "$EMU_LOG" || fail "普通确认框没有显示"
grep -q 'dialog_matrix_normal_outside_closed=true' "$EMU_LOG" || fail "普通确认框点外没有关闭"
grep -q 'dialog_matrix_normal_cb=false' "$EMU_LOG" || fail "普通确认框点外没有回调 false"
grep -q 'dialog_matrix_sticky_show=true' "$EMU_LOG" || fail "sticky 确认框没有显示"
grep -q 'dialog_matrix_sticky_stays=true' "$EMU_LOG" || fail "sticky 确认框被点外错误关闭"
grep -q 'dialog_matrix_sticky_order=忽略|移除' "$EMU_LOG" || fail "sticky 确认框按钮顺序不是「忽略在左、移除在右」"
grep -q 'dialog_matrix_sticky_btn_closed=true' "$EMU_LOG" || fail "sticky 确认框点按钮后仍在屏"
grep -q 'dialog_matrix_sticky_cb=true' "$EMU_LOG" || fail "sticky 确认框按钮没有回调 true"

case_finish
emu_stop
