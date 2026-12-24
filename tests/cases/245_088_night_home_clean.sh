#!/bin/bash
# TC-245 0.8.8：夜晚模式首页封面残缺/正文穿透修复（昼夜切换 full，夜间稳态 [partial]）
CASE_ID="245_088_night_home_clean"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-245 0.8.8 夜晚首页整屏清残影"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

rp = read("uikit/repaint")
for token in (
    "function M.home_transition_mode()",
    "if changed then return M.full_mode() end; return M.transition_mode()",
    "night = (s and s.night_mode) and true or false",
):
    assert token in rp, "repaint.lua 缺少夜间首页清残影契约: %s" % token

hv = read("home/home_view")
for token in (
    "local mode = Repaint.home_transition_mode()",
    "Repaint.setDirty(live_widget, Repaint.home_transition_mode())",
    "local show_mode = Repaint.home_transition_mode()",
    'UIManager:show(widget, show_mode, widget.dimen)',
):
    assert token in hv, "home_view.lua 缺少夜间首页 full 刷新契约: %s" % token
assert 'UIManager:show(widget, "ui"' not in hv, "首页上屏仍写死 ui，夜间无法清掉日间/正文残影"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/uikit/repaint.lua", "xread/home/home_view.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("088_night_home_clean_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.8 夜晚首页清残影静态契约未通过"

LUA_TEST="/tmp/xread_088_night_home_clean_test.lua"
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
local R = dofile(plugin_root .. "/xread/uikit/repaint.lua")
assert(type(R.home_transition_mode) == "function", "缺少 Repaint.home_transition_mode")
fake_eink = false
screen.night_mode = false
assert(R.home_transition_mode() == "ui", "非墨水屏应保持 ui，实际=" .. tostring(R.home_transition_mode()))
fake_eink = true
screen.night_mode = false
assert(R.home_transition_mode() == "[partial]", "日间墨水屏应保持非闪 [partial]，实际=" .. tostring(R.home_transition_mode()))
screen.night_mode = true
assert(R.home_transition_mode() == "full", "日→夜首次切换必须 full 换反色帧，实际=" .. tostring(R.home_transition_mode()))
assert(R.home_transition_mode() == "[partial]", "夜间稳态回首页应走非闪 [partial]，实际=" .. tostring(R.home_transition_mode()))
screen.night_mode = false
assert(R.home_transition_mode() == "full", "夜间→日间切换后的首次上屏必须 full 清残影，实际=" .. tostring(R.home_transition_mode()))
screen.night_mode = false
assert(R.home_transition_mode() == "[partial]", "日间无切换应恢复 [partial]，实际=" .. tostring(R.home_transition_mode()))
print("night_home_clean_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "夜晚首页整屏清残影纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish