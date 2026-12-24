#!/bin/bash
# TC-305 0.8.66：书架返回首页二次闪屏 + 夜间工具栏/目录残影修复契约
CASE_ID="305_0866_home_return_night_ghost"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-305 0.8.66 首页返回与夜间残影修复契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

night = read("reader/reader_night")
assert "function M.visualNightOn(self) return M.globalNightOn() or M.bookNightOn(self) end" in night, "缺少夜间视觉统一判定"

rp = read("uikit/repaint")
assert "function M.catalog_mode(dark)" in rp and "function M.night_panel_mode()" in rp, "catalog_mode 未支持显式暗色参数"
assert "if dark == true or (screen and screen.night_mode) then return M.night_panel_mode() end" in rp, "目录夜间/暗色必须走非闪强清底"

rtui = read("reader/reader_toolbar_ui")
assert "opts.night_dark = Night.visualNightOn(self) == true" in rtui, "工具栏未传递夜间暗色标记"
assert "panel.closed or panel._night_dark then return end" in rtui, "夜间工具栏仍会叠加 0.45s ui 精修"

rt = read("uikit/reader_toolbar")
for token in (
    "local night_dark = (opts and opts.night_dark == true) or false",
    "toolbar._night_dark = night_dark",
    "local rt = night_dark and Repaint.night_panel_mode() or tostring((opts or {}).refresh or \"fast\")",
    "repaint_mode = night_dark and rt or nil,",
    "self._night_dark and Repaint.night_panel_mode() or nil",
):
    assert token in rt, "工具栏夜间非闪清残影契约缺失: %s" % token
assert "night_dark and Repaint.full_mode()" not in rt and "Repaint.panel_mode()" not in rt, "夜间工具栏不得再用 full/普通 [partial]"

cat = read("host/catalog")
assert "tb.visualNightOn" in cat and "Repaint.catalog_mode(dark)" in cat, "目录页未按当前阅读夜间状态选 full"

dt = read("uikit/dialog_transition")
assert "function M.after_close(region, action, label, mode, skip_final)" in dt, "after_close 未支持透传刷新模式/跳末端恢复"
assert "if not skip_final then M.restore(old, mode) end" in dt and "M.restore(Geometry.union(old, current_modal_frame()), mode)" in dt, "关闭恢复未跳过 full-screen 动作前的旧区恢复"

hs = read("home/home_screen")
assert "api.homeContentSig = function(self)" in hs and "self._home_content_sig = contentSig(" in hs, "首页缺少可见内容签名"
su = read("host/shelf_ui")
for token in (
    "Repaint.setDirty(home, Repaint.home_transition_mode())",
    "local sig_before = self._home_content_sig",
    "if ok_s and sig_now and sig_now == sig_before then return end",
):
    assert token in su, "书架返回首页未跳过无变化二次重建: %s" % token

lj = "/opt/koreader/lib/koreader/luajit"
for key in ("reader/reader_night", "uikit/repaint",
            "reader/reader_toolbar_ui", "uikit/reader_toolbar",
            "uikit/dialog_transition", "host/catalog",
            "home/home_screen", "host/shelf_ui"):
    path = C.resolve_path(key, plugin)
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % path],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (key, p.stderr)
print("0866_home_return_night_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.66 首页返回/夜间残影静态契约未通过"

LUA_TEST="/tmp/xread_0866_home_return_night.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local repaint_path = assert(arg[2])
local fake_eink = true
local screen = { night_mode = false }
package.preload["ui/uimanager"] = function() return { setDirty = function() end, _repaint = function() end } end
package.preload["xread.core.timer"] = function() return { after = function() return "t" end, after_global = function() return "t" end, cancel = function() end } end
package.preload["logger"] = function() return { info = function() end, dbg = function() end, warn = function() end } end
package.preload["ui/geometry"] = function() return { new = function(self, t) return t end } end
package.preload["xread.uikit.modal_geometry"] = function() return {} end
package.preload["xread.core.err"] = function()
    local function scoped_safe(fn, ...)
        if type(fn) ~= "function" then return false end
        local ok, a = pcall(fn, ...)
        if ok then return true, a end
        return false
    end
    return { scope = function() return { safe = scoped_safe, probe = function(fn, ...) return pcall(fn, ...) end } end,
        probe = function(m, o, fn, ...) return pcall(fn, ...) end,
        safe = function(m, op, ctx, fn, ...) if type(fn) ~= "function" then return false end local ok, a = pcall(fn, ...); if ok then return a end; return false end }
end
package.preload["device"] = function() return { hasEinkScreen = function() return fake_eink end, screen = screen } end
package.path = plugin_root .. "/?.lua;" .. package.path
local R = dofile(repaint_path)
assert(R.catalog_mode(false) == "[partial]", "日间目录应保持 [partial]")
assert(R.catalog_mode(true) == "flashpartial", "本书夜晚目录必须 flashpartial 清残影")
screen.night_mode = true
assert(R.catalog_mode(false) == "flashpartial", "全局夜晚目录必须 flashpartial 清残影")
print("catalog_night_mode_unit=1")
LUA
REPAINT_PATH="$(PLUGIN_SRC="$PLUGIN_SRC" python3 -c 'import os, xread_contract as C; print(C.resolve_path("uikit/repaint", os.environ["PLUGIN_SRC"]))')"
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" "$REPAINT_PATH" || fail "目录夜间刷新模式纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish