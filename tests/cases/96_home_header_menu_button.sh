#!/bin/bash
# TC-96 从正文返回首页后点左上角「阅读X」必须真正打开系统菜单
# 现场：进书 -> 退出回首页 -> 点「阅读X / 插件管理」持续弹
#       「系统菜单暂时打不开，请稍后再试」，并伴随封面管线 BookFilter 崩溃。
# 0.6.219 根因：候选数组首项 Context.current(self) 为 nil，ipairs 直接停止，
#              后面的 FileManager.instance 等有效候选全部没遍历到。
# 验收：真实走工具栏「首页」直返，再调用 header 的「阅读X」回调；
#       菜单容器必须出现且在窗口栈中，日志出现 header_title menu_ok，
#       不得出现兜底 toast，不得有 fatal。
CASE_ID="96_home_header_menu_button"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-96 首页「阅读X」按钮菜单"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
home = (__import__("xread_contract").resolve_path("xread/feature/feature_home.lua", root)).read_text(encoding="utf-8")
flows = (root / "dev" / "autotest_flows.lua").read_text(encoding="utf-8")

# 候选数组必须是压缩后的 table，不能用带 nil 的 table 交给 ipairs。
assert "local candidates = {}" in home, "菜单候选仍是字面量数组"
assert "add_candidate(Context.current(self))" in home, "未把 Context.current 压缩进候选"
assert "add_candidate(fm_inst)" in home, "未把 FileManager.instance 压缩进候选"
assert "self._last_home_menu = menu" in home, "菜单成功后未记录对象，运行用例无法断言"
assert "skip off-stack ReaderUI" in home, "未筛除已退出窗口栈的 ReaderUI"
assert "FileManager:showFiles()" in home, "无 FileManager 实例时未补建菜单宿主"
# 运行流程必须真实覆盖「工具栏首页直返 -> 阅读X」。
assert 'flow == "home_btn_toolbar_menu"' in flows, "缺少首页直返后点阅读X的自动流程"
assert "tb:_activate(cb, \"首页\", true)" in flows, "未真实点击工具栏首页"
assert "SHARED.services.home.openReaderMenuFromHome(self)" in flows, "未调用阅读X按钮回调"
assert "flow=home_btn_toolbar_menu shown=" in flows, "缺少菜单显示状态标记"
print("home_header_menu_button=1")
PY
[ "$?" -eq 0 ] || fail "阅读X按钮契约未通过"

emu_start "open" "home_btn_toolbar_menu"
emu_wait_mark "mode=open done" 180
emu_wait_mark "flow=home_btn_toolbar_menu returned" 90
emu_wait_mark "flow=home_btn_toolbar_menu invoked" 60
emu_wait_mark "flow=home_btn_toolbar_menu shown=" 60
assert_no_fatal

line=$(grep -m1 'flow=home_btn_toolbar_menu shown=' "$EMU_LOG" 2>/dev/null)
[ -n "$line" ] || fail "未产生阅读X菜单结果标记"
log "  $line"
echo "$line" | grep -q 'shown=true' || fail "阅读X按钮没有打开菜单"
echo "$line" | grep -q 'in_stack=true' || fail "菜单容器不在窗口栈中"
echo "$line" | grep -q 'has_menu=true' || fail "没有拿到菜单对象"

grep -qF '[XRead][HomePaint]' "$EMU_LOG" || fail "首页最终没有上屏"
grep -q 'header_title menu_ok' "$EMU_LOG" || fail "未记录菜单打开成功（走了兜底分支）"
if grep -qF '系统菜单暂时打不开' "$EMU_LOG"; then
    fail "仍出现「系统菜单暂时打不开」兜底提示"
fi
emu_shot
assert_shot 20000

case_finish
emu_stop
