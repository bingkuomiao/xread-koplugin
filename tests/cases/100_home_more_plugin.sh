#!/bin/bash
# TC-100 退出书籍 → 我的首页 → 更多 → 插件管理
CASE_ID="100_home_more_plugin"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-100 首页更多→插件管理"

emu_start "open" "home_more_plugin"
emu_wait_mark "mode=open done" 180
emu_wait_mark "flow=home_more_plugin returned" 90
emu_wait_mark "flow=home_more_plugin invoked" 60
emu_wait_mark "flow=home_more_plugin shown=" 60
assert_no_fatal

line=$(grep -m1 'flow=home_more_plugin shown=' "$EMU_LOG" 2>/dev/null)
[ -n "$line" ] || fail "未产生首页更多→插件管理结果标记"
log "  $line"
echo "$line" | grep -q 'shown=true' || fail "首页更多→插件管理没有打开菜单"
echo "$line" | grep -q 'in_stack=true' || fail "菜单容器不在窗口栈中"
echo "$line" | grep -q 'has_menu=true' || fail "没有拿到菜单对象"
grep -q 'header_title menu_ok' "$EMU_LOG" || fail "未记录菜单打开成功（走了兜底分支）"
if grep -qF '系统菜单暂时打不开' "$EMU_LOG"; then
    fail "仍出现「系统菜单暂时打不开」兜底提示"
fi
emu_shot
assert_shot 20000

case_finish
emu_stop
