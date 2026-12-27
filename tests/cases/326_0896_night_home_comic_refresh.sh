#!/bin/bash
# TC-326 0.8.102：夜间首页整屏 full 递归合并保持 + 夜间漫画翻页残影修复契约
# ① 首页放行 full 时 orig._refresh 的冲突合并会递归调 self:_refresh；递归必须保持 full 不降级。
# ② 夜间漫画换页走原生 partial（GL16_INV 高保真），每 4 页放行一次 full 清底；
#    同页工具栏/弹窗刷新仍降级 ui，文字书与日间路径不受影响。
CASE_ID="326_0896_night_home_comic_refresh"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-326 0.8.102 夜间首页 full 递归与漫画翻页残影修复契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
import xread_contract as C

plugin = Path(sys.argv[1])
rp = C.read_text("uikit/repaint", plugin)
for token in (
    "local _night_full_depth = 0",
    "local NIGHT_COMIC_FULL_TURNS = 4",
    "if _night_full_depth > 0 then",
    "local function night_comic_target(self)",
    "local function night_call_base(orig, self, mode, region, dither)",
    "local function night_call_full(orig, self, region, dither)",
):
    assert token in rp, "0.8.102 刷新修复契约缺失: %s" % token
assert "return night_call_full(orig, self, region, dither)" in rp, "真实 full 未走递归深度放行封装"
assert 'return night_call_base(orig, self, "partial", region, dither)' in rp, "夜间漫画换页未走原生 partial"
assert "[XRead][Repaint] night comic full" in rp and "[XRead][Repaint] night comic partial" in rp, "夜间漫画刷新日志埋点缺失"
print("0896_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.102 刷新修复静态契约未通过"

LUA_TEST="/tmp/xread_0896_night_home_comic.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local recorded = {}
local recursive_once = false
local UIManager = {
    _repaint = function() end,
    _window_stack = {},
    FULL_REFRESH_COUNT = 0, refresh_count = 0,
}
UIManager._refresh = function(self, mode, region, dither)
    recorded[#recorded + 1] = mode
    if mode == "full" and not recursive_once then
        recursive_once = true
        return self:_refresh(mode, region, dither)
    end
end
UIManager.setDirty = function(_, target, mode, region)
    UIManager:_refresh(mode, region, false)
end
package.preload["ui/uimanager"] = function() return UIManager end
local global_timers = {}
package.preload["xread.core.timer"] = function() return {
    after = function() return "t" end, cancel = function() end,
    after_global = function(key, delay, fn) global_timers[key] = fn; return key end,
} end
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
local device = { hasEinkScreen = function() return true end, screen = {
    night_mode = true, waveform_ui = 3, waveform_full = 2,
    refreshUIImp = function(self, x, y, w, h, dither) end,
} }
package.preload["device"] = function() return device end
package.path = plugin_root .. "/?.lua;" .. package.path
local R = require("xread.uikit.repaint")

-- ① 首页 full 递归合并仍保持 full
assert(R.arm_home_full("full") == true, "首页 full 放行失败")
recorded = {}
recursive_once = false
UIManager:_refresh("full", nil, false)
assert(#recorded == 2 and recorded[1] == "full" and recorded[2] == "full",
    "首页 full 递归合并被降级: " .. table.concat(recorded, ","))

-- ② 夜间漫画翻页：首页 full 后首次换页 full，随后 3 页 partial，第 5 页再 full
local page = 1
local comic = { name = "ReaderUI", document = {
    file = "/mnt/us/xread/书.cbz",
    getCurrentPage = function() return page end,
} }
UIManager._window_stack = { { widget = comic } }
recorded = {}
for p = 1, 5 do
    page = p
    UIManager:_refresh(p == 1 and "full" or "partial", nil, false)
end
assert(table.concat(recorded, ",") == "full,partial,partial,partial,full",
    "夜间漫画换页模式序列不符: " .. table.concat(recorded, ","))

-- 同页刷新（工具栏/弹窗）仍走夜间无闪 ui
recorded = {}
UIManager:_refresh("full", nil, false)
assert(recorded[1] == "ui", "夜间漫画同页 full 未降级 ui: " .. tostring(recorded[1]))
recorded = {}
UIManager:_refresh("partial", nil, false)
assert(recorded[1] == "ui", "夜间漫画同页 partial 未降级 ui: " .. tostring(recorded[1]))

-- 文字书夜间 partial 仍降级 ui
comic.document.file = "/mnt/us/xread/小说.txt"
comic.document.getCurrentPage = function() return 12 end
recorded = {}
UIManager:_refresh("partial", nil, false)
assert(recorded[1] == "ui", "文字书夜间 partial 被误放行: " .. tostring(recorded[1]))

-- 日间漫画 partial 原样下发
comic.document.file = "/mnt/us/xread/书.cbz"
page = 6
device.screen.night_mode = false
recorded = {}
UIManager:_refresh("partial", nil, false)
assert(recorded[1] == "partial", "日间漫画 partial 不应被改动: " .. tostring(recorded[1]))
print("0896_night_home_comic_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "0.8.102 夜间首页/漫画刷新纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish