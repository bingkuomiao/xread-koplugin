#!/bin/bash
# TC-307 0.8.69：夜间残影与目录返回白天闪现修复契约
# ① 夜间工具栏/目录改用非闪 [partial]：REAGL 映射 GL16_INV+FULL，非 REAGL(PW3) 映射 GC16 非闪更新，不产生白屏闪帧；
# ② dialog_transition.cancel_pending 同时撤销延迟 dialog.restore，且 skip_final 动作（目录全屏）不再先排旧区恢复；
# ③ 目录/工具栏返回正文不再用 full，避免夜间先显示白天帧。
CASE_ID="307_0869_night_flashpartial_cleanup"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-307 夜间非闪清残影与目录返回不闪白天帧契约"

python3 - "$PLUGIN_SRC" <<'PY'
import os, subprocess, sys
from pathlib import Path
import xread_contract as C

plugin = Path(sys.argv[1])
def read(rel): return C.read_text(rel, plugin)

rp = read("uikit/repaint")
assert "function M.night_panel_mode()" in rp, "缺少夜间非闪强清底模式"
assert 'and forced or "[partial]"' in rp, "night_panel_mode 未返回非闪 [partial]"
assert "flashpartial = 5" in rp, "Repaint.paint 未登记 flashpartial 合并优先级"
assert "then return M.night_panel_mode() end" in rp, "目录夜间未走 night_panel_mode"
assert 'then return "full" end' not in rp.split("function M.catalog_mode(dark)", 1)[1].split("end\nfunction", 1)[0], "目录夜间仍请求 full"

rt = read("uikit/reader_toolbar")
assert "Repaint.night_panel_mode()" in rt and "night_dark and Repaint.panel_mode()" not in rt, "夜间工具栏打开未走 night_panel_mode"
assert "self._night_dark and Repaint.night_panel_mode() or nil" in rt, "夜间工具栏关闭未走 night_panel_mode"

dt = read("uikit/dialog_transition")
assert 'Repaint.cancel_paint("dialog.restore")' in dt, "cancel_pending 未撤销挂起的 delay restore"
assert "if not skip_final then M.restore(old, mode) end" in dt, "全屏动作关闭前仍会向旧区域排 partial 恢复"

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("uikit/repaint", "uikit/reader_toolbar", "uikit/dialog_transition"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(key, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (key, p.stderr)
print("0869_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.69 夜间刷新静态契约未通过"

LUA_TEST="/tmp/xread_0869_night_mode.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local fake_eink, fake_night = false, false
package.preload["ui/uimanager"] = function() return { setDirty = function() end, _repaint = function() end } end
package.preload["xread.core.timer"] = function() return { after = function() return "t" end, cancel = function() end } end
package.preload["logger"] = function() return { info = function() end, dbg = function() end, warn = function() end } end
package.preload["ui/geometry"] = function() return { new = function(self, t) return t end } end
package.preload["xread.uikit.modal_geometry"] = function() return {} end
local function scoped_safe(fn, ...)
    if type(fn) ~= "function" then return false end
    local ok, a = pcall(fn, ...)
    if ok then return true, a end
    return false
end
package.preload["xread.core.err"] = function()
    return { scope = function() return { safe = scoped_safe, probe = function(fn, ...) return pcall(fn, ...) end } end,
        probe = function(m, o, fn, ...) return pcall(fn, ...) end,
        safe = function(m, op, ctx, fn, ...) if type(fn) ~= "function" then return false end local ok, a = pcall(fn, ...); if ok then return a end; return false end }
end
package.preload["device"] = function() return { hasEinkScreen = function() return fake_eink end, screen = { night_mode = fake_night } } end
package.path = plugin_root .. "/?.lua;" .. package.path
local R = dofile(plugin_root .. "/xread/uikit/repaint.lua")
assert(R.night_panel_mode() == "ui", "非墨水屏夜间面板模式应为 ui")
fake_eink = true
assert(R.night_panel_mode() == "[partial]", "墨水屏夜间面板模式应为非闪 [partial]")
fake_night = true
assert(R.catalog_mode(true) == "[partial]", "墨水屏夜间目录应为非闪 [partial]")
assert(R.panel_mode() == "[partial]", "管理面板普通 panel_mode 不应被改动")
print("0869_night_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "夜间模式纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish
