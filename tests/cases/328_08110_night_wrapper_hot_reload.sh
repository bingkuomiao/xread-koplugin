#!/bin/bash
# TC-328 0.8.112：夜间刷新中继与 full 碰撞递归契约
# ① UIManager._refresh 固定中继动态调当前 repaint 模块；
# ② 旧版热更新遗留闭包从其 orig 上值恢复原始 _refresh；
# ③ full 与 ui 碰撞合并递归时保持 full，不再被夜间策略二次降级。
CASE_ID="328_08110_night_wrapper_hot_reload"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-328 0.8.112 夜间刷新中继与碰撞递归契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
import xread_contract as C

plugin = Path(sys.argv[1])
rp = C.read_text("uikit/repaint", plugin)
for token in (
    "function M._night_refresh_dispatch(self, orig, mode, region, dither)",
    "local function night_call_base(orig, self, mode, region, dither)",
    "local function night_call_full(orig, self, region, dither)",
    "if _night_full_depth > 0 then",
    "UIManager._xread_refresh_base",
    'local R = package.loaded["xread.uikit.repaint"]',
    'if name == "orig" and type(val) == "function" then base = val; break end',
):
    assert token in rp, "0.8.112 夜间刷新中继契约缺失: %s" % token
for gone in (
    "DISPATCH_VERSION",
    "_night_ui_refresh",
    "install_full_imp_monitor",
    "_xread_refresh_legacy",
    "_xread_refresh_dispatch_version",
    "arm_night_full_watch",
    "direct_full fallback=legacy_hot_reload",
    "full_check tag=",
    "queued=",
):
    assert gone not in rp, "0.8.112 猜测性刷新诊断/兜底未清理: %s" % gone
assert rp.index('local R = package.loaded["xread.uikit.repaint"]') < rp.index("return R._night_refresh_dispatch(self, base, mode, region, dither)"), "UIManager 中继未动态取当前模块"
print("08112_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.112 夜间刷新中继静态契约未通过"

LUA_TEST="/tmp/xread_08112_night_refresh_relay.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local screen = { night_mode = true, waveform_ui = 3, waveform_full = 2,
    refreshUIImp = function() end }
local Device = { hasEinkScreen = function() return true end, screen = screen }
package.preload["device"] = function() return Device end
package.preload["xread.core.timer"] = function()
    return { after = function() return "t" end, after_global = function() return "t" end, cancel = function() end }
end
package.preload["logger"] = function()
    return { info = function() end, dbg = function() end, warn = function() end }
end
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
package.path = plugin_root .. "/?.lua;" .. package.path

local function geom(x, y, w, h)
    return { x = x, y = y, w = w, h = h,
        openIntersectWith = function() return true end, combine = function(a) return a end }
end
local function make_ui()
    local U = { _repaint = function() end, _window_stack = {}, _refresh_stack = {},
        FULL_REFRESH_COUNT = 0, refresh_count = 0 }
    U._refresh = function(self, mode, region, dither)
        if not region then region = geom(0, 0, 1072, 1448) end
        if #self._refresh_stack > 0 then
            local prev = table.remove(self._refresh_stack)
            local rank = { ui = 3, partial = 4, full = 9 }
            if (rank[prev.mode] or 0) > (rank[mode] or 0) then mode = prev.mode end
            return self:_refresh(mode, prev.region, dither)
        end
        self._refresh_stack[#self._refresh_stack + 1] = { mode = mode, region = region }
    end
    U.setDirty = function(_, target, mode, region) U:_refresh(mode, region, false) end
    U.show = function(_, target, mode, region) U:_refresh(mode, region, false) end
    return U
end

-- ① 冷启动安装 + full 与 ui 碰撞递归保持 full
local U1 = make_ui()
package.preload["ui/uimanager"] = function() return U1 end
package.loaded["ui/uimanager"] = nil
package.loaded["xread.uikit.repaint"] = nil
local R1 = require("xread.uikit.repaint")
R1.disable_auto_full_refresh()
assert(type(U1._xread_refresh_base) == "function", "未保存原始 _refresh")
assert(U1._refresh ~= U1._xread_refresh_base, "未安装 UIManager._refresh 中继")
assert(R1.arm_home_full("full") == true, "首页 full 放行失败")
U1:setDirty("all", "full")
assert(U1._refresh_stack[1] and U1._refresh_stack[1].mode == "full", "初始 full 未入队")
U1:setDirty("all", "ui")
assert(#U1._refresh_stack == 1 and U1._refresh_stack[1].mode == "full",
    "full/ui 碰撞合并递归后被二次降级: " .. tostring(U1._refresh_stack[1] and U1._refresh_stack[1].mode))

-- 非 full 仍按夜间策略降级
U1._refresh_stack = {}
U1:setDirty("all", "partial")
assert(U1._refresh_stack[1].mode == "ui", "夜间 partial 应降级 ui")

-- ② 热更新后中继动态取新模块状态
U1._refresh_stack = {}
package.loaded["xread.uikit.repaint"] = nil
local R2 = require("xread.uikit.repaint")
assert(R2.arm_home_full("full") == true, "热更新后新模块 arm 失败")
U1:setDirty("all", "full")
assert(U1._refresh_stack[1].mode == "full", "热更新后中继未动态调用新模块状态")

-- ③ 旧版遗留闭包热更新：从 orig 上值恢复原始 _refresh，而不是继续套旧降级闭包
local raw_calls = {}
local orig
orig = function(_, mode, region, dither) raw_calls[#raw_calls + 1] = mode end
local old_wrapper = function(_, mode, region, dither)
    if mode == "full" or mode == "partial" then mode = "ui" end
    return orig(_, mode, region, dither)
end
local U3 = make_ui()
U3._refresh = old_wrapper
U3._xread_home_quiet = true
U3.setDirty = function(_, target, mode, region) U3:_refresh(mode, region, false) end
package.preload["ui/uimanager"] = function() return U3 end
package.loaded["ui/uimanager"] = nil
package.loaded["xread.uikit.repaint"] = nil
local R3 = require("xread.uikit.repaint")
R3.disable_auto_full_refresh()
assert(U3._xread_refresh_base == orig, "旧版闭包热更新未取回原始 _refresh")
assert(R3.arm_home_full("full") == true, "旧版闭包热更新后 arm 失败")
U3:setDirty("all", "full")
assert(raw_calls[#raw_calls] == "full", "旧版闭包热更新后 full 仍被旧闭包降级: " .. tostring(raw_calls[#raw_calls]))
print("08112_night_relay_runtime=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "0.8.112 夜间刷新中继运行态单元测试失败"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish
