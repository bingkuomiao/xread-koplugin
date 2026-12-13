#!/bin/bash
# TC-54 提示卡关闭（0.6.210 P5 回归）
# 背景：Overlay.show 调 dismissAll(nil) 时，新卡已在 Card:init 入册，会被自己关掉；
#       随后 UIManager 仍 show 这张 _closed=true 的卡，按钮/✕ 再 close 直接 return，
#       表现为「检查更新」弹窗永远无法关闭。
# 断言：点「知道了」后真的下屏；第二张 timeout 卡也自动下屏。
CASE_ID="54_msgbox_close"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-54 提示卡关闭"

emu_start "home" "msgbox_close"
emu_wait_mark "flow=msgbox_close done" 120
emu_settle 3
assert_no_fatal

grep -q 'msgbox_first_show=true' "$EMU_LOG" || fail "第一张提示卡没有正常显示"
grep -q 'msgbox_first_closed=true' "$EMU_LOG" || fail "点「知道了」后提示卡仍然留在屏上"
grep -q 'msgbox_second_show=true' "$EMU_LOG" || fail "关闭后无法再弹第二张提示卡"
grep -q 'msgbox_second_timeout=true' "$EMU_LOG" || fail "timeout 提示卡没有自动关闭"

case_finish
emu_stop
