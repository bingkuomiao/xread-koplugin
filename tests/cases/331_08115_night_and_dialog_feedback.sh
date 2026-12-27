#!/bin/bash
# TC-331 0.8.115 真机反馈：夜间正文周期清底、首页刷新不闪白、三段式弹窗统一尺寸与原地更新
CASE_ID="331_08115_night_and_dialog_feedback"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-331 0.8.115 夜间残影/刷新白闪与三段式弹窗契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
C = __import__("xread_contract")
def read(rel): return C.read_text(rel, root)

rp = read("uikit/repaint")
for token in (
    "local NIGHT_TEXT_CLEAR_EVERY = 6",
    "night_region_area(region)",
    "night text full",
    "function M.home_hero_dirty(target, region)",
    "home hero partial",
):
    assert token in rp, "repaint.lua 缺少夜间正文/首页刷新修复契约: %s" % token
assert "reader.comic" in rp and "reader.page" in rp, "夜间阅读目标未区分漫画与正文页"
assert "return night_call_base(orig, self, \"partial\", region, dither)\n            end" in rp, "首页 hero 夜间未走非闪 native partial"

hv = read("home/home_view_refresh")
assert 'elseif kind == "hero" then region = self._hero_dimen' in hv, "首页未提供 hero 独立刷新区域"
assert "Repaint.home_hero_dirty(self, region)" in hv, "首页刷新按钮未走非闪 hero 刷新"
assert 'self:_mark_dirty("hero", previous_hero)' in hv, "updateHero 仍刷新整块内容区"
ly = read("home/layout")
assert ly.count("self._hero_dimen = Geom:new{x = x, y = y, w = hero_w") >= 2, "横竖屏布局未记录 hero 区域"

dc = read("uikit/dialog_card")
for token in (
    "local CARD_H = 216",
    "function Card:_replaceBodyInPlace(new_body, new_body_h)",
    "function Card:_rebuildActionInPlace(action_h)",
    "Repaint.setDirty(self, \"ui\", region)",
    "function Card:setContent(opts)",
):
    assert token in dc, "dialog_card 缺少统一尺寸/原地更新契约: %s" % token
assert dc.count("color = C_LINE") >= 4, "三段式弹窗仍存在未改黑的分割线"
for line in (
    "body[#body + 1] = Divider:new{\n            width = inner_w, height = self.div_h, color = C_LINE,",
    "actions[#actions + 1] = Divider:new{\n        width = action_w, height = self.div_h, color = C_LINE,",
    "local vl = Divider:new{ width = self.div_h, height = action_h, color = C_LINE }",
):
    assert line in dc, "三段式弹窗横向/纵向分割线未显式改黑"
assert "CenterContainer:new{\n            dimen = Geom:new{ w = inner_w, h = math.max(1, body_area_h) }," in dc, \
    "正文未放入固定高度中间槽位做垂直居中"
assert "_rebuildActionInPlace" in dc[dc.index("function Card:setContent"):dc.index("function Card:setText")], \
    "setContent 未原地更新底部按钮"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("uikit/repaint", "home/home_view_refresh", "home/layout", "uikit/dialog_card", "dev/autotest_home_flow.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("08115_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.115 静态契约未通过"

LUA_TEST="/tmp/xread_08115_night_unit.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local recorded = {}
local UIManager = { _repaint = function() end, _window_stack = {} }
UIManager._refresh = function(self, mode, region, dither)
    recorded[#recorded + 1] = { mode = mode, region = region }
end
UIManager.setDirty = function(_, target, mode, region)
    UIManager:_refresh(mode, region, false)
end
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
local screen = {
    night_mode = true, waveform_ui = 3, waveform_full = 2,
    getWidth = function() return 1072 end, getHeight = function() return 1448 end,
    refreshUIImp = function() end,
}
package.preload["device"] = function()
    return { hasEinkScreen = function() return true end, screen = screen }
end
package.path = plugin_root .. "/?.lua;" .. package.path
local R = require("xread.uikit.repaint")

-- 首页刷新按钮：夜间仅 hero 区域走 native partial，不再触发大块 GC16/整屏 full
UIManager._window_stack = { { widget = { name = "xread_home" } } }
recorded = {}
local hregion = { x = 20, y = 120, w = 300, h = 260 }
assert(R.home_hero_dirty("all", hregion) == "partial", "首页 hero 夜间刷新模式应为 partial")
assert(#recorded == 1 and recorded[1].mode == "partial", "首页 hero 夜间未走 native partial: " .. tostring(recorded[1] and recorded[1].mode))
assert(recorded[1].region == hregion, "首页 hero 刷新区域不是局部 hero 区域")

-- 正文页：前 5 次翻页 ui，累计第 6 次大面积刷新触发 full 清底
local page = 1
local text = { name = "ReaderUI", document = {
    file = "/mnt/us/xread/小说.txt",
    getCurrentPage = function() return page end,
} }
UIManager._window_stack = { { widget = text } }
recorded = {}
for p = 1, 7 do
    page = p
    UIManager:_refresh("partial", nil, false)
end
local modes = {}
for i = 1, #recorded do modes[i] = recorded[i].mode end
assert(table.concat(modes, ",") == "ui,ui,ui,ui,ui,ui,full",
    "正文夜间周期清底序列不符: " .. table.concat(modes, ","))

-- 大面积工具栏/目录/设置浮层也累计，6 次后清底
local big = { x = 0, y = 100, w = 1000, h = 1000 }
recorded = {}
UIManager._window_stack = { { widget = { name = "ReaderUI", document = {
    file = "/mnt/us/xread/另一本.txt", getCurrentPage = function() return 30 end,
} } } }
for i = 1, 6 do UIManager:_refresh("[partial]", big, false) end
modes = {}
for i = 1, #recorded do modes[i] = recorded[i].mode end
assert(table.concat(modes, ",") == "[ui],[ui],[ui],[ui],[ui],full",
    "夜间大面积浮层周期清底序列不符: " .. table.concat(modes, ","))
print("08115_night_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "0.8.115 夜间刷新纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

emu_start "home" "dialog_unified_feedback"
emu_wait_mark "flow=dialog_unified_feedback done" 150
assert_no_fatal

python3 - "$EMU_LOG" <<'PY'
import re, sys
log = open(sys.argv[1], encoding="utf-8", errors="replace").read()
m = re.findall(r"dialog_unified h=(-?\d+)/(-?\d+)/(-?\d+) w=(-?\d+)/(-?\d+)/(-?\d+) y=(\S+)/(\S+)/(\S+) frame_reuse=(\w+) holder_reuse=(\w+) center=(-?\d+)/(-?\d+)/(-?\d+)", log)
if not m:
    print("FAIL missing dialog_unified line"); sys.exit(1)
h1, h2, h3, w1, w2, w3, y1, y2, y3, fr, hr, c1, c2, c3 = m[-1]
print("dialog_unified:", m[-1])
if not (int(h1) > 0 and h1 == h2 == h3):
    print(f"FAIL dialog heights differ: {h1}/{h2}/{h3}"); sys.exit(1)
if not (int(w1) > 0 and w1 == w2 == w3):
    print(f"FAIL dialog widths differ: {w1}/{w2}/{w3}"); sys.exit(1)
if not (y1 == y2 == y3):
    print(f"FAIL dialog positions differ: {y1}/{y2}/{y3}"); sys.exit(1)
if fr != "true" or hr != "true":
    print(f"FAIL setContent redrew popup frame/holder: frame={fr} holder={hr}"); sys.exit(1)
for c in (c1, c2, c3):
    if not (0 <= int(c) <= 1):
        print(f"FAIL body not vertically centered: center={c1}/{c2}/{c3}"); sys.exit(1)
print("verdict=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.115 三段式弹窗统一尺寸/原地更新运行验收未通过"

case_finish
emu_stop