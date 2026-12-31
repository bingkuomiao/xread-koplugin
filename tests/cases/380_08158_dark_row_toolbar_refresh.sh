#!/bin/bash
# TC-380：选中行黑底白字 + 漫画工具栏/更多面板非闪单次刷新
CASE_ID="380_08158_dark_row_toolbar_refresh"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-380 选中行黑底白字与工具栏/更多面板非闪刷新"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

mb = read("panels/menu_builder")
for token in (
    "local active = row._pressed == true or row.selected == true",
    "local fg = active and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK",
    "frame.background = active and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE",
    "local fgcolor = selected and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK",
    "background = selected and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE,",
):
    assert token in mb, "ParamRow 选中黑底白字契约缺失: %s" % token
assert "COLOR_GRAY_D" not in mb.split("local ParamRow")[1].split("B.ParamRow")[0], "ParamRow 仍残留浅灰选中底"

rp = read("uikit/repaint")
assert "function M.soft_panel_mode()" in rp and 'if ok and eink then return "[ui]" end' in rp, "缺少非闪软面板模式"
assert "function M.resume_render(gen, mode_override, region)" in rp, "resume_render 未支持区域参数"
assert 'M.setDirty("all", mode, region)' in rp, "resume_render 未按区域刷新"

rtui = read("reader/reader_toolbar_ui")
assert 'Timer.fire("toolbar_ui", 0.45' not in rtui, "工具栏仍保留 fast 首帧后的二次精修"

rt = read("uikit/reader_toolbar")
for token in (
    'if label == "夜晚" or label == "更多" then direct = true end',
    "local rt = night_dark and Repaint.night_panel_mode() or Repaint.soft_panel_mode()",
    "repaint_mode = rt,",
    "resume_mode = Repaint.soft_panel_mode()",
    "Repaint.resume_render(freeze_gen, resume_mode, resume_region)",
):
    assert token in rt, "工具栏/更多单次非闪刷新契约缺失: %s" % token
assert 'opts.refresh or "fast"' not in rt, "工具栏白天仍使用 fast(DU) 波形"

mp = read("panels/more_panel")
assert "show_mode = flush and Repaint.soft_panel_mode and Repaint.soft_panel_mode() or nil," in mp, \
    "更多设置半屏面板未走非闪 UI 波形"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("panels/menu_builder", "uikit/repaint", "uikit/reader_toolbar", "reader/reader_toolbar_ui", "panels/more_panel"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("08158_dark_row_toolbar_static=1")
PY
[ "$?" -eq 0 ] || fail "TC-380 静态契约未通过"

LUA_TEST="/tmp/xread_08158_soft_panel_mode.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local fake_eink = false
package.preload["ui/uimanager"] = function() return { setDirty = function() end, _repaint = function() end } end
package.preload["xread.core.timer"] = function() return { after = function() return "t" end, after_global = function() return "t" end, cancel = function() end } end
package.preload["logger"] = function() return { info = function() end, dbg = function() end, warn = function() end } end
package.preload["ui/geometry"] = function() return { new = function(self, t) return t end } end
package.preload["xread.uikit.modal_geometry"] = function() return {} end
package.preload["xread.core.err"] = function()
    local function scoped_safe(fn, ...)
        if type(fn) ~= "function" then return false end
        local ok, a = pcall(fn, ...)
        if ok then return true, a end
        return false
    end
    return { scope = function() return { safe = scoped_safe, probe = function(fn, ...) return pcall(fn, ...) end } end,
        probe = function(m, o, fn, ...) return pcall(fn, ...) end,
        safe = function(m, op, ctx, fn, ...) if type(fn) ~= "function" then return false end local ok, a = pcall(fn, ...); if ok then return a end; return false end }
end
package.preload["device"] = function() return { hasEinkScreen = function() return fake_eink end } end
package.path = plugin_root .. "/?.lua;" .. package.path
local R = require("xread.uikit.repaint")
assert(R.soft_panel_mode() == "ui", "非墨水屏应为 ui")
fake_eink = true
assert(R.soft_panel_mode() == "[ui]", "墨水屏软面板应为非闪 [ui]")
print("soft_panel_mode_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "soft_panel_mode 纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish
