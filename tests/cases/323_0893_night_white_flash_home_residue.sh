#!/bin/bash
# TC-323 0.8.93/0.8.94：真机夜间白闪与首页弹窗残影修复契约
# ① 夜间墨水屏 full/partial/[partial]/flashui/flashpartial 上屏统一降级为 ui/[ui]，
#    并由 Screen.refreshUIImp 包装把夜间 ui 的波形临时换成 waveform_full(GC16)，走 GC16 PARTIAL 高保真非闪；
# ② 本地 CBZ 已就绪不显示全屏加载牌；夜间加载牌走 ui（GC16 PARTIAL），不再用 fast(DU)；
# ③ 首页模态标记为模态表面，刷新/关闭区域外扩一圈并在出现时撤销 trailing restore；
# ④ 休眠/合盖唤醒后首次 full 放行真实全屏重绘一次，并有 0.8s 兜底。
CASE_ID="323_0893_night_white_flash_home_residue"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-323 0.8.93 夜间白闪与首页弹窗残影修复契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
import xread_contract as C

plugin = Path(sys.argv[1])
rp = C.read_text("uikit/repaint", plugin)
assert "function M.night_eink()" in rp, "缺少夜间墨水屏统一判定"
assert "if M.night_eink() then" in rp, "UIManager._refresh 未接入夜间无闪降级"
assert 'if mode == "full" or mode == "partial" or mode == "flashui" or mode == "flashpartial" then' in rp, "夜间闪烁模式降级清单缺失"
assert 'elseif mode == "[partial]" then' in rp and 'mode = "[ui]"' in rp, "夜间 [partial] 未降级为 [ui]"
assert "mode = \"ui\"" in rp, "夜间未降级到 ui"
assert rp.index("function M.night_eink()") < rp.index("UIManager._refresh = function(self, mode, region, dither)"), "night_eink 定义晚于刷新包装"
for token in ("local function install_night_gc16_ui()", "screen.refreshUIImp = function(self, x, y, w, h, dither)",
              "self.waveform_ui = self.waveform_full", "self.waveform_ui = saved",
              "install_night_gc16_ui()", "function M.request_wake_cleanup()",
              "if _wake_cleanup and mode == \"full\" then"):
    assert token in rp, "0.8.94 GC16/唤醒清残影契约缺失: %s" % token
assert rp.index("if _wake_cleanup and mode == \"full\" then") < rp.index('if mode == "full" or mode == "partial"'), "唤醒 full 放行必须早于夜间降级"

ob = C.read_text("session/open_book", plugin)
assert "local function comicPackLocal(index)" in ob, "开书缺少本地漫画包就绪判断"
assert "not cached_first and not comicPackLocal(start)" in ob, "本地 CBZ 已就绪仍会显示加载牌"
assert 'D.bookCacheStem(book)' in ob and 'D.lfs.attributes(p, "size")' in ob, "本地 CBZ 判断口径不完整"

cp = C.read_text("reader/comic_plate", plugin)
assert "local function night_ui()" in cp and "Repaint.night_eink()" in cp, "加载牌未识别夜间"
assert 'UIManager:show(w, "ui")' in cp, "夜间加载牌未改走 ui(GC16 PARTIAL) 上屏"
assert 'Repaint.close(w, "ui")' in cp, "夜间加载牌关闭未改走 ui(GC16 PARTIAL)"
assert 'Repaint.setDirty(live, "ui")' in cp, "夜间加载牌文案更新未改走 ui(GC16 PARTIAL)"
assert 'UIManager:show(w, "fast")' not in cp and 'Repaint.close(w, "fast")' not in cp and 'Repaint.setDirty(live, "fast")' not in cp, "夜间加载牌仍残留 fast(DU) 路径"

md = C.read_text("uikit/modal", plugin)
assert "d._xread_modal_surface = true" in md, "首页模态未标记模态表面（首页刷新会穿透叠画）"
assert "local pad = Device.screen:scaleBySize(6)" in md, "弹窗刷新区域未外扩覆盖边框阴影"
assert 'd.frame_dimen = d._xread_panel_rect' in md, "弹窗未向 DialogTransition 暴露 frame_dimen"
assert 'require("xread.uikit.dialog_transition").cancel_pending()' in md, "新模态出现时未撤销 trailing restore"
assert "show_dimen = (not dim_backdrop) and d._xread_panel_rect or nil" in md, "夜间无遮罩弹窗未按面板矩形上屏"
print("0893_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.93 夜间无闪/残影静态契约未通过"

LUA_TEST="/tmp/xread_0893_night_no_flash.lua"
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
local ui_calls = {}
local device = { hasEinkScreen = function() return true end, screen = {
    night_mode = true, waveform_ui = 3, waveform_full = 2,
    refreshUIImp = function(self, x, y, w, h, dither) ui_calls[#ui_calls + 1] = self.waveform_ui end,
} }
package.preload["device"] = function() return device end
package.path = plugin_root .. "/?.lua;" .. package.path
local R = require("xread.uikit.repaint")
assert(R.night_eink() == true, "夜间墨水屏 night_eink 应为 true")
assert(type(device.screen.refreshUIImp) == "function" and device.screen._xread_night_gc16 == true, "夜间 GC16 UI 包装未安装")
device.screen:refreshUIImp(0, 0, 1, 1, false)
assert(ui_calls[1] == 2 and device.screen.waveform_ui == 3, "夜间 ui 未临时换 GC16(waveform_full) 或未恢复 waveform_ui")
for _, pair in ipairs({
    { "full", "ui" }, { "partial", "ui" }, { "[partial]", "[ui]" },
    { "flashui", "ui" }, { "flashpartial", "ui" }, { "fast", "fast" }, { "[ui]", "[ui]" },
}) do
    UIManager:_refresh(pair[1], nil, false)
    assert(recorded == pair[2], "夜间 " .. pair[1] .. " 应降级为 " .. pair[2] .. ", got " .. tostring(recorded))
end
-- 唤醒清理：夜间第一次 full 真实放行，第二次恢复降级；兜底定时器同样只放行一次
assert(R.request_wake_cleanup() == true, "夜间请求唤醒清屏应成功")
UIManager:_refresh("full", nil, false)
assert(recorded == "full", "唤醒后首次 full 应原样放行, got " .. tostring(recorded))
UIManager:_refresh("full", nil, false)
assert(recorded == "ui", "唤醒放行只应生效一次, got " .. tostring(recorded))
assert(R.request_wake_cleanup() == true, "再次请求唤醒清屏应成功")
assert(type(global_timers["repaint.wake_cleanup"]) == "function", "缺少唤醒清屏兜底定时器")
UIManager.setDirty = function(_, target, mode) UIManager:_refresh(mode, nil, false) end
global_timers["repaint.wake_cleanup"]()
assert(recorded == "full", "唤醒清屏兜底定时器未放行 full, got " .. tostring(recorded))
device.screen:refreshUIImp(0, 0, 1, 1, false)
assert(ui_calls[2] == 2, "兜底唤醒后仍应走 GC16")
device.screen.night_mode = false
assert(R.night_eink() == false, "日间 night_eink 应为 false")
assert(R.request_wake_cleanup() == false, "日间不应请求唤醒清屏")
device.screen:refreshUIImp(0, 0, 1, 1, false)
assert(ui_calls[3] == 3 and device.screen.waveform_ui == 3, "日间 ui 不应替换波形")
UIManager:_refresh("full", nil, false)
assert(recorded == "full", "日间 full 不应被夜间策略降级")
UIManager:_refresh("partial", nil, false)
assert(recorded == "partial", "日间 partial 不应被夜间策略降级")
UIManager._window_stack = { { widget = { name = "FileManager" } }, { widget = { name = "xread_home" } } }
UIManager:_refresh("flashui", nil, false)
assert(recorded == "[partial]", "日间首页 flashui 仍应降级为 [partial], got " .. tostring(recorded))
UIManager._window_stack = { { widget = { name = "ReaderUI" } } }
UIManager:_refresh("flashpartial", nil, false)
assert(recorded == "flashpartial", "日间阅读器 flashpartial 不应被改动, got " .. tostring(recorded))
device.hasEinkScreen = function() return false end
device.screen.night_mode = true
assert(R.night_eink() == false, "非墨水屏 night_eink 应为 false")
print("0893_night_no_flash_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "夜间无闪降级纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish