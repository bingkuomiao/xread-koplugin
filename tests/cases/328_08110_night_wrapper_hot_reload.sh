#!/bin/bash
# TC-328 0.8.110：夜间刷新包装热更新失联修复契约
# ① UIManager._refresh 中继必须动态转发到当前 package.loaded["xread.uikit.repaint"]，
#    热更新后新模块的 _home_full_once 状态仍能放行真实 full；
# ② 旧版遗留包装（模块局部闭包，已设 _xread_home_quiet）无法反解时，标记 legacy，
#    在 repaint 后核对 refreshFullImp 是否真的下发过整屏 full，缺失则由 after-paint 直接补发；
# ③ 监控 Screen.refreshFullImp 真实调用，防止 UIManager 侧 full 被静默降级/吞掉。
CASE_ID="328_08110_night_wrapper_hot_reload"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-328 0.8.110 夜间刷新包装热更新失联修复契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
import xread_contract as C

plugin = Path(sys.argv[1])
rp = C.read_text("uikit/repaint", plugin)
for token in (
    'local DISPATCH_VERSION = "',
    "function M._night_refresh_dispatch(self, orig, mode, region, dither)",
    "function M._night_ui_refresh(orig_ui, self, x, y, w, h, dither)",
    "local function install_full_imp_monitor()",
    "screen._xread_orig_full_imp",
    "UIManager._xread_refresh_base",
    "UIManager._xread_refresh_legacy = true",
    "UIManager._xread_refresh_dispatch_version = DISPATCH_VERSION",
    'local R = package.loaded["xread.uikit.repaint"]',
    "local function arm_night_full_watch(tag)",
    'direct_full fallback=legacy_hot_reload',
    'arm_night_full_watch("resume_render")',
):
    assert token in rp, "0.8.110 热更新包装契约缺失: %s" % token
assert "if UIManager._xread_home_quiet then" in rp, "未识别旧版遗留包装"
assert "if legacy and not whole then" in rp, "遗留包装未按真实 refreshFullImp 结果决定补刷"
assert "Screen:refreshFull(0, 0, Screen:getWidth(), Screen:getHeight())" in rp, "遗留包装补刷未走整屏硬件 full"
assert rp.index("local R = package.loaded[\"xread.uikit.repaint\"]") < rp.index("return R._night_refresh_dispatch(self, base, mode, region, dither)"), "UIManager 中继未动态取当前模块"
print("08110_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.110 热更新包装静态契约未通过"

LUA_TEST="/tmp/xread_08110_night_wrapper_hot_reload.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
-- ① 模拟旧版 v0.8.109 留下的 UIManager._refresh 闭包：状态在旧模块局部，无法再被新模块 arm。
local applied_modes = {}
local UIManager = {
    _repaint = function(self)
        local m = applied_modes[#applied_modes]
        if m == "full" then self._screen:refreshFull(0, 0, self._screen:getWidth(), self._screen:getHeight()) end
    end,
    _window_stack = {},
    FULL_REFRESH_COUNT = 0, refresh_count = 0,
}
local orig_full = function(self, x, y, w, h, d)
    self.full_calls = (self.full_calls or 0) + 1
    self.last_full = { x = x, y = y, w = w, h = h }
end
local orig_ui = function(self, x, y, w, h, d) self.ui_calls = (self.ui_calls or 0) + 1 end
local screen = {
    night_mode = true, waveform_ui = 3, waveform_full = 2,
    refreshFullImp = orig_full, refreshUIImp = orig_ui,
    getWidth = function() return 1072 end, getHeight = function() return 1448 end,
    refreshWaitForLast = function() end,
}
function screen:refreshFull(x, y, w, h, d) return self:refreshFullImp(x, y, w, h, d) end
UIManager._screen = screen
UIManager._refresh = function(_, mode, region, dither)
    -- 旧闭包：_home_full_once 永远改不到；夜间 full 一律降级 ui
    if mode == "full" or mode == "partial" or mode == "flashui" or mode == "flashpartial" then mode = "ui" end
    applied_modes[#applied_modes + 1] = mode
end
UIManager._xread_home_quiet = true
UIManager.setDirty = function(_, target, mode, region) UIManager:_refresh(mode, region, false) end
UIManager.show = function(_, target, mode, region) UIManager:_refresh(mode, region, false) end
package.preload["ui/uimanager"] = function() return UIManager end
package.preload["xread.core.timer"] = function() return {
    after = function() return "t" end, cancel = function() end,
    after_global = function(key, delay, fn) return key end,
} end
local logs = {}
package.preload["logger"] = function() return {
    info = function(...) logs[#logs + 1] = table.concat({ ... }, " ") end,
    dbg = function() end, warn = function() end,
} end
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
package.preload["device"] = function() return { hasEinkScreen = function() return true end, screen = screen } end
package.path = plugin_root .. "/?.lua;" .. package.path

local R = require("xread.uikit.repaint")
R.disable_auto_full_refresh()
assert(UIManager._xread_refresh_legacy == true, "旧版遗留包装应标记 legacy")
assert(type(screen.refreshFullImp) == "function" and screen.refreshFullImp ~= orig_full, "refreshFullImp 真实调用监控未安装")

local freeze_gen = R.suspend_render(3)
assert(freeze_gen, "suspend_render 应成功")
applied_modes = {}
assert(R.resume_render(freeze_gen, "full") == true, "resume_render 应成功")
assert(applied_modes[#applied_modes] == "ui", "旧闭包应把 full 降级为 ui（复现真机现场）")
assert((screen.full_calls or 0) == 0, "单靠旧闭包此时尚未触发真实 full")
UIManager:_repaint()
assert(screen.full_calls == 1, "repaint 后 must 补发一次真实硬件 full, got " .. tostring(screen.full_calls))
assert(screen.last_full.x == 0 and screen.last_full.y == 0 and screen.last_full.w == 1072 and screen.last_full.h == 1448,
    "补发 full 未覆盖整屏")
local hit = false
for _, line in ipairs(logs) do if line:find("direct_full fallback=legacy_hot_reload", 1, true) then hit = true end end
assert(hit, "缺少 direct_full fallback 诊断日志")

-- ② 新安装（冷启动）后热更新：中继应动态调用新模块状态，不再失联。
local UIManager2 = {
    _repaint = function() end, _window_stack = {}, FULL_REFRESH_COUNT = 0, refresh_count = 0,
    _xread_home_quiet = nil,
}
local base_calls = {}
UIManager2._refresh = function(_, mode, region, dither) base_calls[#base_calls + 1] = mode end
UIManager2.setDirty = function(_, target, mode, region) UIManager2:_refresh(mode, region, false) end
UIManager2.show = function(_, target, mode, region) UIManager2:_refresh(mode, region, false) end
package.preload["ui/uimanager"] = function() return UIManager2 end
package.loaded["ui/uimanager"] = nil
package.loaded["xread.uikit.repaint"] = nil
local R2 = require("xread.uikit.repaint")
R2.disable_auto_full_refresh()
assert(UIManager2._xread_refresh_base == UIManager2._refresh or type(UIManager2._xread_refresh_base) == "function", "未保存原始 _refresh")
assert(R2.arm_home_full("full") == true, "R2 arm 应成功")
UIManager2:setDirty("all", "full")
assert(base_calls[#base_calls] == "full", "新安装中继未放行真实 full, got " .. tostring(base_calls[#base_calls]))
-- 热更新：清掉旧模块，require 新模块并重新 setup；旧中继应转发到 R3 的 _home_full_once
package.loaded["xread.uikit.repaint"] = nil
local R3 = require("xread.uikit.repaint")
R3.disable_auto_full_refresh()
assert(type(UIManager2._xread_refresh_dispatch_version) == "string" and #UIManager2._xread_refresh_dispatch_version > 0, "热更新后未刷新中继版本")
assert(R3.arm_home_full("full") == true, "R3 arm 应成功")
UIManager2:setDirty("all", "full")
assert(base_calls[#base_calls] == "full", "热更新后新模块 full 放行未生效, got " .. tostring(base_calls[#base_calls]))
assert(R3.arm_home_full("full") == true, "R3 再次 arm 应成功")
UIManager2:setDirty("all", "full")
assert(base_calls[#base_calls] == "full", "第二次放行应来自 R3 新状态")
R3.arm_home_full("full")
UIManager2:setDirty("all", "partial")
assert(base_calls[#base_calls] == "ui", "非 full 仍应降级为 ui, got " .. tostring(base_calls[#base_calls]))

-- ③ 真机 14:44：resume 已入队 full，随后其他控件 setDirty(ui) 与 full 碰撞合并，递归 self:_refresh(full) 不得再被夜间策略降级成 ui。
local UIManager3 = { _repaint = function() end, _window_stack = {}, _refresh_stack = {}, _xread_home_quiet = nil, FULL_REFRESH_COUNT = 0, refresh_count = 0 }
local function geom3(x, y, w, h)
    return { x = x, y = y, w = w, h = h, openIntersectWith = function() return true end, combine = function(a) return a end }
end
UIManager3._refresh = function(self, mode, region, dither)
    if not region then region = geom3(0, 0, 1072, 1448) end
    if #self._refresh_stack > 0 then
        local prev = table.remove(self._refresh_stack)
        local rank = { ui = 3, partial = 4, full = 9 }
        if (rank[prev.mode] or 0) > (rank[mode] or 0) then mode = prev.mode end
        return self:_refresh(mode, prev.region, dither)
    end
    self._refresh_stack[#self._refresh_stack + 1] = { mode = mode, region = region }
end
UIManager3.setDirty = function(_, target, mode, region) UIManager3:_refresh(mode, region, false) end
UIManager3.show = function(_, target, mode, region) UIManager3:_refresh(mode, region, false) end
package.preload["ui/uimanager"] = function() return UIManager3 end
package.loaded["ui/uimanager"] = nil
package.loaded["xread.uikit.repaint"] = nil
local R4 = require("xread.uikit.repaint")
R4.disable_auto_full_refresh()
assert(R4.arm_home_full("full") == true, "R4 arm 应成功")
UIManager3:setDirty("all", "full")
assert(UIManager3._refresh_stack[1].mode == "full", "resume 初始未入队 full")
UIManager3:setDirty("all", "ui")
assert(#UIManager3._refresh_stack == 1 and UIManager3._refresh_stack[1].mode == "full", "full 与 ui 碰撞合并后被夜间策略二次降级, got " .. tostring(UIManager3._refresh_stack[1].mode))
print("08111_full_collision_runtime=1")
print("08110_hot_reload_runtime=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "0.8.110 热更新包装运行态单元测试失败"

case_finish