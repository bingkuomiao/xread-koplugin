#!/bin/bash
# TC-309 0.8.72：首页原生菜单/键盘 flashui 闪烁修复契约
# KOReader TouchMenu/InputDialog/VirtualKeyboard 会请求 flashui（PW3 全屏或区域闪烁刷新，
# 夜间先白后黑、日间先黑后白）。首页在窗口栈中时 Repaint 降级为 [partial] 非闪。
CASE_ID="309_0872_home_quiet_flashui"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-309 首页按钮/原生菜单不闪黑白帧契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
import xread_contract as C

plugin = Path(sys.argv[1])
rp = C.read_text("uikit/repaint", plugin)
assert "UIManager._xread_home_quiet" in rp, "缺少首页 flashui 降级包装"
assert 'name == "xread_home"' in rp, "未识别首页窗口"
assert 'mode = "[partial]"' in rp, "首页 flashui 未降级为 [partial]"
print("0872_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.72 静态契约未通过"

LUA_TEST="/tmp/xread_0872_home_flashui.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local recorded
local UIManager = {
    setDirty = function() end, _repaint = function() end,
    _window_stack = {},
    _refresh = function(_, mode) recorded = mode end,
    FULL_REFRESH_COUNT = 0, refresh_count = 0,
}
package.preload["ui/uimanager"] = function() return UIManager end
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
-- 0.8.93：夜间墨水屏已统一降级到 ui 非闪模式，此处验证日间首页 flashui→[partial] 的既有契约
package.preload["device"] = function() return { hasEinkScreen = function() return true end, screen = { night_mode = false } } end
package.path = plugin_root .. "/?.lua;" .. package.path
local R = require("xread.uikit.repaint")
assert(type(R.night_panel_mode) == "function")

UIManager._window_stack = { { widget = { name = "FileManager" } }, { widget = { name = "xread_home" } } }
UIManager:_refresh("flashui", nil, false)
assert(recorded == "[partial]", "首页 flashui 应降级为 [partial], got " .. tostring(recorded))
UIManager:_refresh("flashpartial", nil, false)
assert(recorded == "[partial]", "首页 flashpartial 应降级为 [partial], got " .. tostring(recorded))
UIManager:_refresh("full", nil, false)
assert(recorded == "full", "首页昼夜切换 full 不应被降级, got " .. tostring(recorded))
UIManager._window_stack = { { widget = { name = "xread_home" } }, { widget = { name = "ReaderUI" } } }
UIManager:_refresh("flashui", nil, false)
assert(recorded == "flashui", "阅读器内 flashui 不应被改动, got " .. tostring(recorded))
print("0872_home_quiet_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "首页 flashui 降级纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish