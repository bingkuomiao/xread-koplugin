#!/bin/bash
# TC-359 0.8.141 更多设置整行与关于本机「检查更新」按压黑底白字
CASE_ID="359_08141_row_press_feedback"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-359 更多设置/关于本机检查更新按压黑底白字"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

mp = read("panels/more_panel")
for token in (
    "function MoreRow:setPressed(pressed)",
    "self.frame.background = pressed and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE",
    "self.text_widget.fgcolor = fg",
    "w.invert = pressed",
    "self._screen_rect = Geom:new{ x = math.floor(x), y = math.floor(y),",
    'Repaint.debounce("more_row_press." .. tostring(self), 0.12, finish)',
    "if not self.callback or self._pressed or press_lock then return true end",
):
    assert token in mp, f"MoreRow 按压契约缺失: {token}"

ip = read("panels/info_panel")
assert "on_dirty = function(row)" in ip and "Repaint.setDirty(dialog, Repaint.panel_mode(), Repaint.region_of(row))" in ip, \
    "InfoPanel 行未接入按压局部刷新"

mb = read("panels/menu_builder")
for token in (
    "function ParamRow:setPressed(pressed)",
    "local active = row._pressed == true or row.selected == true",
    "local fg = active and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK",
    "frame.background = active and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE",
    "function ParamRow:onTap()",
    'Repaint.debounce("param_row_press." .. tostring(self), 0.12, finish)',
    "selected = opts.selected, on_dirty = opts.on_dirty,",
):
    assert token in mb, f"ParamRow 按压契约缺失: {token}"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("panels/more_panel", "panels/info_panel", "panels/menu_builder"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (key, p.stderr)
print("08141_row_press_contract=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.141 行按压静态契约未通过"

/opt/koreader/lib/koreader/luajit "$TESTS_DIR/lib/row_press_unit_test.lua" "$PLUGIN_SRC" \
    >"$RUN_DIR/359_row_press_unit.log" 2>&1
rc=$?
cat "$RUN_DIR/359_row_press_unit.log" >>"$EMU_LOG" 2>/dev/null || true
[ $rc -eq 0 ] || fail "ParamRow 按压瞬态单测未通过（见 359_row_press_unit.log）"
grep -q "ROW PRESS UNIT PASS" "$RUN_DIR/359_row_press_unit.log" || fail "ParamRow 单测未输出 ROW PRESS UNIT PASS"

case_finish