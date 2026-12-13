#!/bin/bash
# TC-97 现场时序：正文工具栏「首页」直返后 1s 内点「阅读X」
# 现场：退回首页瞬间点标题，ReaderUI 已退出窗口栈但 document 未释放，
#       0.6.221 仍把它当活菜单，onShowMenu 画不出容器 → 兜底弹窗。
# 验收：菜单容器出现且在窗口栈、header_title menu_ok、无兜底提示、无 fatal。
CASE_ID="97_home_menu_fast_tap"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-97 快速点阅读X（退出正文 1s 内）"

emu_start "open" "home_btn_toolbar_menu_fast"
emu_wait_mark "mode=open done" 180
emu_wait_mark "flow=home_btn_toolbar_menu_fast returned" 90
emu_wait_mark "flow=home_btn_toolbar_menu_fast invoked" 60
emu_wait_mark "flow=home_btn_toolbar_menu_fast shown=" 60
assert_no_fatal

line=$(grep -m1 'flow=home_btn_toolbar_menu_fast shown=' "$EMU_LOG" 2>/dev/null)
[ -n "$line" ] || fail "未产生快速点阅读X结果标记"
log "  $line"
echo "$line" | grep -q 'shown=true' || fail "快速点阅读X没有打开菜单"
echo "$line" | grep -q 'in_stack=true' || fail "菜单容器不在窗口栈中"
echo "$line" | grep -q 'has_menu=true' || fail "没有拿到菜单对象"

grep -qF '[MiuRead][HomePaint]' "$EMU_LOG" || fail "首页最终没有上屏"
grep -q 'header_title menu_ok' "$EMU_LOG" || fail "未记录菜单打开成功（走了兜底分支）"
if grep -qF '系统菜单暂时打不开' "$EMU_LOG"; then
    fail "仍出现「系统菜单暂时打不开」兜底提示"
fi
emu_shot
assert_shot 20000

case_finish
emu_stop
