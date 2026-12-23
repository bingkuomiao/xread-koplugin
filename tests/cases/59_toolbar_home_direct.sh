#!/bin/bash
# TC-59 工具栏「首页」直返（0.6.217）
# 背景：旧链路 Toolbar:_activate → _close → DialogTransition.after_close 两拍后
#       才执行 closeBookToHome，用户先看到面板收起、正文露出，再回首页。
# 验收：首页按钮以 direct=true 调用 _activate；冻结上屏→建首页→关 ReaderUI→一次提交；
#       onCloseWidget 跳过旧画面恢复；最终 home_return direct=true/skeleton=false。
CASE_ID="59_toolbar_home_direct"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-59 工具栏首页直返"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
ui = (__import__("xread_contract").resolve_path("xread/reader/reader_toolbar_ui.lua", root)).read_text(encoding="utf-8") + (__import__("xread_contract").resolve_path("xread/reader/quick_panel.lua", root)).read_text(encoding="utf-8")
# 0.7.0：视觉层 miui/ 改名 uikit/
tb = (__import__("xread_contract").resolve_path("xread/uikit/reader_toolbar.lua", root)).read_text(encoding="utf-8")
content = (__import__("xread_contract").resolve_path("xread/uikit/reader_toolbar_content.lua", root)).read_text(encoding="utf-8")

assert "SHARED.services.reader_close.closeBookToHome(self, true)" in ui, "首页回调未走 direct 分支"
assert "_xread_direct" not in ui and "_xread_direct" not in tb, "仍在使用函数字段标记（Lua function 不能索引）"
assert 'self:_activate(header.home_callback, "首页", true)' in (tb + content), "首页按钮未传 direct=true"
seg = tb[tb.find("function Toolbar:_activate"):]
seg = seg[:seg.find("function Toolbar:_activate_hold")]
assert "if direct == true" in seg, "_activate 未识别 direct"
assert 'Overlay.close(self, { channel = "toolbar", repaint = false })' in seg, "直返未以 repaint=false 摘面板"
assert "Repaint.suspend_render(3)" in seg, "直返未冻结中间帧"
assert "Repaint.resume_render(freeze_gen" in seg, "直返未统一恢复上屏"
assert "Repaint.home_transition_mode()" in seg, "首页直返未沿用夜间 full 刷新模式"
close = tb[tb.find("function Toolbar:onCloseWidget"):]
close = close[:close.find("local M = {}")]
assert "if self._xread_skip_transition then" in close, "onCloseWidget 未跳过 DialogTransition"
print("toolbar_home_direct=1")
PY
[ "$?" -eq 0 ] || fail "工具栏首页直返契约未通过"

emu_start "open" "home_btn_toolbar"
emu_wait_mark "mode=open done" 180
emu_wait_mark "flow=home_btn_toolbar done" 90
assert_no_fatal
sleep 4
line=$(grep -m1 'home_return before=' "$EMU_LOG" 2>/dev/null)
[ -n "$line" ] || fail "工具栏首页未触发 home_return"
log "  $line"
echo "$line" | grep -q 'ready=true' || fail "返回首页未同步建成"
echo "$line" | grep -q 'skeleton=false' || fail "返回首页仍出现骨架屏"
echo "$line" | grep -q 'close=onClose' || fail "关书未走 onClose"
echo "$line" | grep -q 'direct=true' || fail "工具栏首页未走直返分支"
line2=$(grep -m1 'home_return_after top_home=' "$EMU_LOG" 2>/dev/null)
[ -n "$line2" ] || fail "缺少 home_return_after"
log "  $line2"
echo "$line2" | grep -q 'top_home=true' || fail "首页未在栈顶"
echo "$line2" | grep -q 'fm_top=false' || fail "原生文件管理器在栈顶"
grep -qF '[XRead][HomePaint]' "$EMU_LOG" || fail "首页最终没有上屏"
grep -qF '[XRead][ReaderToolbar] build' "$EMU_LOG" || fail "工具栏未真正构建，测试未覆盖按钮路径"
emu_shot
assert_shot 20000

case_finish
emu_stop
