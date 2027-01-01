#!/bin/bash
# TC-274 0.8.36：目录深度微调 + 工具栏首页直返夜间清残影刷新 + 关于页 SHARED 捕获
CASE_ID="274_0836_home_resume_night"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-274 0.8.36 目录/首页返回修复"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta 不一致"

# 1) 目录样式：间隔 5，普通态与 0.8.31 对齐，底板加深；聚焦/失焦恢复正确
ul = read("uikit/layout")
seg = ul[ul.find("function M.catalog()"):]
seg = seg[:seg.find("function M.quick()")]
assert "local gap = scaled(4)" in seg, "目录项间距未收紧为 4"
cv = read("book/catalog_row")
for token in (
    "return Blitbuffer.COLOR_GRAY_5, Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_BLACK",
    "return Blitbuffer.COLOR_GRAY_9, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_3",
    "return Blitbuffer.COLOR_GRAY_7, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_2",
    "return Blitbuffer.COLOR_GRAY_B, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_7",
    "return Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_9",
    "self.frame.background = Blitbuffer.COLOR_GRAY_9",
    "local bg, _, border = self:colors()\n    self.frame.background = bg",
):
    assert token in cv, "目录行颜色/焦点契约缺失: %s" % token

# 2) 首页直返：resume_render 支持显式模式，工具栏首页传入 home_transition_mode
rp = read("uikit/repaint")
assert "function M.resume_render(gen, mode_override, region)" in rp, "resume_render 未支持显式刷新模式"
assert "local mode = mode_override or M.transition_mode()" in rp, "resume_render 未采用显式模式"
tb = read("uikit/reader_toolbar")
assert 'direct == true and label == "首页"' in tb, "工具栏首页直返未标记页面模式"
assert "Repaint.home_transition_mode()" in tb, "工具栏首页直返未沿用 home_transition_mode"
assert "Repaint.resume_render(freeze_gen, resume_mode, resume_region)" in tb, "resume_render 未接收首页刷新模式"

# 3) 关于页安装捕获 SHARED，避免 fetchAboutServerVersion 异步回调 nil 报错
up = read("menus/update")
seg = up[up.find("install_about = function(XRead, env)"):]
seg = seg[:seg.find("install_apply = function")]
assert "local SHARED = env.SHARED" in seg, "install_about 未捕获 SHARED"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("uikit/layout", "book/catalog_view", "book/catalog_row",
            "uikit/repaint", "uikit/reader_toolbar",
            "menus/update"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0836_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.8.36 契约未通过"

LUA_TEST="/tmp/xread_0836_resume_mode_test.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local last_mode
local screen = { night_mode = true }
local UM = {
    setDirty = function(_, target, mode) last_mode = mode end,
    _repaint = function() end,
    _refresh_stack = {},
}
package.preload["ui/uimanager"] = function() return UM end
package.preload["xread.core.timer"] = function()
    return { after = function() return "t" end, after_global = function() return "t" end, cancel = function() end }
end
package.preload["logger"] = function()
    return { info = function() end, dbg = function() end, warn = function() end }
end
package.preload["ui/geometry"] = function() return { new = function(self, t) return t end } end
package.preload["xread.uikit.modal_geometry"] = function() return {} end
package.preload["xread.core.err"] = function()
    local function noop() return true end
    return {
        scope = function() return { safe = function(fn, ...) local ok, a = pcall(fn, ...); if ok then return true, a end; return false, a end,
                                    probe = function(fn, ...) return pcall(fn, ...) end } end,
        probe = function(_, _, fn, ...) return pcall(fn, ...) end,
        safe = function(_, _, _, fn, ...) return pcall(fn, ...) end,
    }
end
package.preload["device"] = function()
    return { hasEinkScreen = function() return true end, screen = screen }
end
package.path = plugin_root .. "/?.lua;" .. package.path
local R = require("xread.uikit.repaint")
local g1 = R.suspend_render(1)
assert(R.resume_render(g1, R.home_transition_mode()) == true, "resume with home mode failed")
assert(last_mode == "full", "night home resume mode should be full, got " .. tostring(last_mode))
screen.night_mode = false
UM._refresh_stack = { { mode = "full" } }
local g3 = R.suspend_render(1)
assert(R.resume_render(g3, "[partial]") == true, "resume with pending full failed")
assert(last_mode == "full", "pending full must survive resume override, got " .. tostring(last_mode))
local g2 = R.suspend_render(1)
assert(R.resume_render(g2) == true, "resume without override failed")
assert(last_mode == "[partial]", "generic resume should keep [partial], got " .. tostring(last_mode))
print("0836_resume_mode=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "resume_render 夜间 [partial] 模式测试失败"

case_finish