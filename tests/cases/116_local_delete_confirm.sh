#!/bin/bash
# TC-116 本地书架删除确认框（0.6.229 回归）
# 背景：本地书架长按删除框缺少 sticky，长按抬手产生的 tap 会按「点弹窗外=取消」
#       把框瞬间关掉；「我的书架」删除框早已 sticky，所以只有本地书架异常。
# 断言：弹窗外点不消失；按钮「忽略」在左、「移除」在右；点忽略关闭后能立刻重开。
CASE_ID="116_local_delete_confirm"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-116 本地书架删除确认框"

emu_start "home" "local_delete_confirm"
emu_wait_mark "flow=local_delete_confirm done" 60
emu_settle 2
assert_no_fatal

grep -q 'local_delete_show=true' "$EMU_LOG" || fail "本地删除确认框没有显示"
grep -q 'local_delete_order=忽略|移除' "$EMU_LOG" || fail "本地删除确认框按钮顺序不是「忽略在左、移除在右」"
grep -q 'local_delete_stays=true' "$EMU_LOG" || fail "本地删除确认框被弹窗外点击关闭"
grep -q 'local_delete_ignore_closed=true' "$EMU_LOG" || fail "点「忽略」后本地删除确认框仍在屏"
grep -q 'local_delete_reopen=true' "$EMU_LOG" || fail "关闭本地删除框后无法立刻重开"

case_finish
emu_stop
