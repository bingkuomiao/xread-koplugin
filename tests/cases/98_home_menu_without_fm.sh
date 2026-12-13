#!/bin/bash
# TC-98 无 FileManager 宿主的现场：启动直接进我的首页，退回首页后点「阅读X」
# 现场：候选列表里只剩已关闭 ReaderUI，没有 FileManagerMenu → 兜底弹窗。
# 验收：即使 FM 实例不存在，也必须现场建出菜单宿主并打开菜单。
CASE_ID="98_home_menu_without_fm"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-98 无 FM 实例时点阅读X"

emu_start "open" "home_btn_toolbar_menu_nofm"
emu_wait_mark "mode=open done" 180
emu_wait_mark "flow=home_btn_toolbar_menu_nofm returned" 90
emu_wait_mark "flow=home_btn_toolbar_menu_nofm invoked" 60
emu_wait_mark "flow=home_btn_toolbar_menu_nofm shown=" 60
assert_no_fatal

line=$(grep -m1 'flow=home_btn_toolbar_menu_nofm shown=' "$EMU_LOG" 2>/dev/null)
[ -n "$line" ] || fail "未产生无 FM 场景结果标记"
log "  $line"
echo "$line" | grep -q 'shown=true' || fail "无 FM 时没有打开菜单"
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
