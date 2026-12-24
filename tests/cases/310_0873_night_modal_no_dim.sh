#!/bin/bash
# TC-310 0.8.73：夜间首页 Modal（账号管理/我的网络/地址管理）不因全屏压暗整屏闪白契约
# 夜间墨水屏上 Modal 的 alpha 全屏压暗会把整屏标脏并走整屏 [partial] 刷新，
# PW3 上出现整屏泛白中间帧；夜间应取消遮罩、只刷新面板矩形。
CASE_ID="310_0873_night_modal_no_dim"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-310 夜间弹窗取消全屏压暗契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
import xread_contract as C

plugin = Path(sys.argv[1])
rp = C.read_text("uikit/repaint", plugin)
assert "function M.night_modal_no_dim()" in rp, "缺少夜间弹窗压暗判定"
assert "screen.night_mode" in rp, "夜间判定未读取 screen.night_mode"
modal = C.read_text("uikit/modal", plugin)
assert "local dim_backdrop = opts.dim_backdrop ~= false" in modal, "Modal 压暗开关被破坏"
assert "if dim_backdrop and Repaint.night_modal_no_dim() then dim_backdrop = false end" in modal, \
    "Modal 夜间未取消全屏压暗"
assert "show_dimen = (not dim_backdrop) and d._xread_panel_rect or nil" in modal, \
    "Modal 夜间未改走面板矩形局部刷新"
print("0873_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.73 静态契约未通过"

LUA_TEST="/tmp/xread_0873_night_modal_dim.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local UIManager = {
    setDirty = function() end, _repaint = function() end,
    _window_stack = {}, _refresh = function() end,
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
local device_state = { eink = true, night = true }
package.preload["device"] = function()
    return { hasEinkScreen = function() return device_state.eink end,
        screen = setmetatable({}, { __index = function(_, k)
            if k == "night_mode" then return device_state.night end
        end }) }
end
package.path = plugin_root .. "/?.lua;" .. package.path
local R = dofile(plugin_root .. "/xread/uikit/repaint.lua")
assert(type(R.night_modal_no_dim) == "function", "夜间弹窗判定未导出")
assert(R.night_modal_no_dim() == true, "夜间墨水屏应返回 true")
device_state.night = false
assert(R.night_modal_no_dim() == false, "白天不应禁用压暗")
device_state.night = true
device_state.eink = false
assert(R.night_modal_no_dim() == false, "非墨水屏不应禁用压暗")
print("0873_night_modal_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "夜间弹窗压暗纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish