#!/bin/bash
# TC-329 0.8.113：夜间首页↔我的书架改 GC16 局部刷新，每 6 次周期性 full 清底；正文返回首页仍 full
CASE_ID="329_08113_home_shelf_gc16"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-329 0.8.113 首页书架夜间 GC16 局部刷新与周期 full"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
C = __import__("xread_contract")
def read(rel): return C.read_text(rel, root)

rp = read("uikit/repaint")
for token in (
    "function M.home_shelf_transition_mode()",
    "local HOME_SHELF_FULL_EVERY, _home_shelf_turns = 6, 0",
    'return "ui"',
    "if night or changed then return M.full_mode() end",
    "_home_full_once = false; _home_shelf_turns = 0;",
):
    assert token in rp, "repaint.lua 缺少首页书架 GC16 周期 full 契约: %s" % token

su = read("host/shelf_ui")
for token in (
    "refresh_mode = Repaint.home_shelf_transition_mode()",
    "Repaint.home_set_dirty(home, nil, Repaint.home_shelf_transition_mode())",
    "SHARED.services.home.showHome(self, self._home_shelf_page or 1, Repaint.home_shelf_transition_mode())",
):
    assert token in su, "shelf_ui.lua 缺少首页书架双向 GC16 契约: %s" % token
assert "refresh_mode = Repaint.home_transition_mode()" not in su, "书架展示仍走夜间 full 白闪路径"

hs = read("home/home_screen")
assert "api.showHome = function(self, page, refresh_mode)" in hs, "showHome 未支持首页书架显式刷新模式"
assert "refresh_mode = refresh_mode" in hs, "showHome 未把刷新模式透传到首页 opts"
hv = read("home/home_view")
assert "Repaint.home_show(widget, opts.refresh_mode, widget.dimen)" in hv, "HomeView.show 未消费显式刷新模式"

cl = read("quick/close")
assert "Repaint.home_set_dirty(view, nil, mode)" in cl, "正文返回首页仍应保留 home_transition_mode 真实 full"
tb = read("uikit/reader_toolbar")
assert "Repaint.home_transition_mode()" in tb, "正文工具栏直返首页未保留 home_transition_mode"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("uikit/repaint", "host/shelf_ui", "home/home_screen", "home/home_view"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("08113_home_shelf_gc16_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.113 首页书架 GC16 静态契约未通过"

LUA_TEST="/tmp/xread_08113_home_shelf_gc16_test.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local fake_eink = false
local screen = { night_mode = false }
package.preload["ui/uimanager"] = function() return { setDirty = function() end, _repaint = function() end } end
package.preload["xread.core.timer"] = function() return { after = function() return "t" end, cancel = function() end } end
package.preload["logger"] = function() return { info = function() end, dbg = function() end, warn = function() end } end
package.preload["ui/geometry"] = function() return { new = function(self, t) return t end } end
package.preload["xread.uikit.modal_geometry"] = function() return {} end
local function errsafe(m, op, ctx, fn, ...)
    if type(fn) ~= "function" then return false end
    local ok, a = pcall(fn, ...)
    if ok then return a end
    return false
end
local function scoped_safe(fn, ...)
    if type(fn) ~= "function" then return false end
    local ok, a = pcall(fn, ...)
    if ok then return true, a end
    return false
end
package.preload["xread.core.err"] = function()
    return {
        scope = function() return { safe = scoped_safe, probe = function(fn, ...) return pcall(fn, ...) end } end,
        probe = function(m, o, fn, ...) return pcall(fn, ...) end,
        safe = errsafe,
    }
end
package.preload["device"] = function()
    return { hasEinkScreen = function() return fake_eink end, screen = screen }
end
package.path = plugin_root .. "/?.lua;" .. package.path
local R = require("xread.uikit.repaint")
assert(type(R.home_shelf_transition_mode) == "function", "缺少 Repaint.home_shelf_transition_mode")

fake_eink = false
screen.night_mode = false
assert(R.home_shelf_transition_mode() == "ui", "非墨水屏应保持 ui")
fake_eink = true
screen.night_mode = false
assert(R.home_shelf_transition_mode() == "[partial]", "日间墨水屏应保持 [partial]")
screen.night_mode = true
for i = 1, 5 do
    assert(R.home_shelf_transition_mode() == "ui", "夜间首页书架第 " .. i .. " 次应为 GC16 局部 ui")
end
assert(R.home_shelf_transition_mode() == "full", "夜间首页书架第 6 次应周期 full 清底")
assert(R.home_shelf_transition_mode() == "ui", "周期 full 后计数应回到第 1 次 ui")
for i = 1, 4 do assert(R.home_shelf_transition_mode() == "ui") end
local captured
assert(R.arm_home_full("full") == true, "arm_home_full 夜间应放行一次 full")
R._night_refresh_dispatch({ _window_stack = {} }, function(self, mode, region, dither) captured = mode end, "full", nil, nil)
assert(captured == "full", "正文返回首页放行的 full 被降级: " .. tostring(captured))
assert(R.home_shelf_transition_mode() == "ui", "正文返回 full 后首页书架计数应清零")
for i = 1, 4 do assert(R.home_shelf_transition_mode() == "ui") end
assert(R.home_shelf_transition_mode() == "full", "清零后第 6 次仍应周期 full")
screen.night_mode = false
assert(R.home_shelf_transition_mode() == "[partial]", "日间应恢复非闪 partial")
print("08113_home_shelf_gc16_runtime=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "0.8.113 首页书架 GC16 运行态单元测试失败"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish
