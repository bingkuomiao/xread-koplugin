#!/bin/bash
# TC-21 KOReader 菜单关闭后补整屏 full（0.6.191）
# 背景：ReaderMenu/FileManagerMenu 关闭时 UIManager:close 不带 refreshtype，
#       KOReader 兜底成 partial，e-ink 上会留下上一帧（插件遮罩+卡片）残影。
# 步骤：首页 → flow=menu_watch_unit 打开 KOReader 菜单，4s 后关闭
# 断言：出现 menu_close_repaint（说明观察器在菜单关闭后补了刷）
# 0.6.193：模拟器（SDL，非 e-ink）走 mode=ui，避免整屏 full 白闪盖住鼠标指针；
#          真机 e-ink 仍是 mode=full。两条都算通过，只要求模式出现且与屏幕类型一致。
CASE_ID="21_menu_close_repaint"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-21 菜单关闭补刷"

emu_start "home" "menu_watch_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=menu_watch_unit opened" 60
emu_wait_mark "menu_close_repaint" 40
assert_no_fatal

grep -q 'flow=menu_watch_unit closed=true' "$EMU_LOG" || fail "菜单没有被正常关闭（观察器没机会补刷）"
grep -q 'menu_close_repaint mode=ui' "$EMU_LOG" || fail "模拟器上应为 mode=ui（整屏 full 会白闪遮住指针）"
case_finish
emu_stop
