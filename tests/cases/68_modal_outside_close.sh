#!/bin/bash
# TC-68 模态面板统一关闭兜底（0.6.210 回归）
# 背景：Modal.onTap/onClose 旧实现只 pcall(on_close)，调用方漏写关闭时面板会卡在屏上。
# 断言：无 on_close 和空 on_close 两种面板，点空白/返回键都必须真正下屏。
CASE_ID="68_modal_outside_close"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-68 模态面板统一关闭兜底"

emu_start "home" "modal_close_unit"
emu_wait_mark "flow=modal_close_unit done" 60
emu_settle 2
assert_no_fatal

grep -q 'modal_no_close_show=true' "$EMU_LOG" || fail "无 on_close 面板没有显示"
grep -q 'modal_no_close_inside_tap_kept=true' "$EMU_LOG" || fail "点面板内部空白不应关闭浮层"
grep -q 'modal_no_close_tap_closed=true' "$EMU_LOG" || fail "无 on_close 面板点外部后仍在屏"
grep -q 'modal_empty_close_show=true' "$EMU_LOG" || fail "空 on_close 面板没有显示"
grep -q 'modal_empty_close_back_closed=true' "$EMU_LOG" || fail "空 on_close 面板返回键后仍在屏"

case_finish
emu_stop
